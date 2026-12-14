extends CanvasLayer

## Debug-build developer menu. Games register test switches at runtime (toggles, choices,
## sliders, actions and live readouts) instead of baking temporary code into screens.
##
## Open it with [kbd]`[/kbd] or [kbd]F12[/kbd], Back + Start on a controller, a three-finger tap,
## or five quick taps in the top-left corner. Release exports ignore every trigger, never read
## saved overrides, and answer [method value] with each command's default, so registration
## code can stay in shipping builds. Add the custom feature tag [code]dev_menu[/code] to an
## export preset to keep the menu in a release build sent to testers.
## [codeblock]
## func _ready() -> void:
##     DevMenu.toggle(&"pro", "Pro unlocked").in_section("Store") \
##         .on_change(func(_on: bool) -> void: pro_changed.emit(has_pro()))
##
## func has_pro() -> bool:
##     return _owns_pro or DevMenu.is_on(&"pro")
## [/codeblock]

## A value command changed, from the menu, a hotkey, [method set_value] or [method reset_all]
signal value_changed(id: StringName, value: Variant)
signal opened
signal closed

enum Kind { TOGGLE, CHOICE, SLIDER, ACTION, WATCH, FEED }

## Kept apart from the player's save so an override can never leak into it
const SAVE_PATH: String = "user://dev_menu.cfg"
const OPEN_KEYS: Array[Key] = [KEY_QUOTELEFT, KEY_F12]
const CORNER_SIZE: float = 64.0
const CORNER_TAPS: int = 5
const CORNER_WINDOW_MS: int = 2000
const DEFAULT_SECTION: String = "General"
## The template's own commands, always listed last
const STORE_SECTION: String = "Store & ads"
const CLOCK_SECTION: String = "Clock"
const ANALYTICS_SECTION: String = "Analytics"
const OVERLAY_SECTION: String = "Overlays"
const SYSTEM_SECTION: String = "System"
const BUILTIN_SECTIONS: Array = [STORE_SECTION, CLOCK_SECTION, ANALYTICS_SECTION, OVERLAY_SECTION, SYSTEM_SECTION]
const PURCHASES_ID: StringName = &"system.purchases"
const ADS_ID: StringName = &"system.rewarded_ads"
const CLOCK_ID: StringName = &"system.clock_offset"
const EVENTS_ID: StringName = &"system.analytics_events"
## Shown by [method PlatformServices.get_display_price] while purchases are simulated
const SIMULATED_PRICE: String = "$0.99"
const FAKE_AD_SECONDS: float = 3.0
## Feed lines shown at once; older ones are kept up to the feed's limit
const FEED_VISIBLE: int = 12
## Choices with more options than this get a stepper instead of a segmented control
const SEGMENT_LIMIT: int = 5
const BADGE_PARTS: int = 3

const ACCENT: Color = Color("5b8cff")
const TEXT: Color = Color("ededf0")
const MUTED: Color = Color("8a8f99")
const DANGER: Color = Color("ff6b6b")
const SHEET: Color = Color(0.067, 0.071, 0.082, 0.97)
const CARD: Color = Color(1, 1, 1, 0.045)
const LINE: Color = Color(1, 1, 1, 0.07)
const SWITCH_OFF: Color = Color(1, 1, 1, 0.14)
const ROW_HEIGHT: float = 46.0
const SANS: Array = ["Inter", "SF Pro Text", "SF Pro", "Helvetica Neue", "Roboto", "Segoe UI", "sans-serif"]
const MONO: Array = ["JetBrains Mono", "SF Mono", "Menlo", "Roboto Mono", "Consolas", "monospace"]

## False in release exports without the [code]dev_menu[/code] feature tag
var enabled: bool = OS.is_debug_build() or OS.has_feature("dev_menu")
## Pauses the game while the menu is open, restoring the previous pause state on close
var pause_while_open: bool = true
## Shows a small pill naming the active overrides while the menu is closed
var show_badge: bool = true:
	set(shown):
		show_badge = shown
		_update_badge()
var is_open: bool = false

var _commands: Dictionary = {} # StringName -> Command, in registration order
var _hotkeys: Dictionary = {} # Key -> StringName
var _store: ConfigFile
var _dirty: bool = false
var _widgets: Dictionary = {} # StringName -> Callable that redraws the row from its value
var _watches: Array = [] # [Command, Label]
var _next_watch_ms: int = 0
var _touches: Dictionary = {}
var _corner_taps: Array[int] = []
var _was_paused: bool = false
var _rebuild_queued: bool = false
var _insets: Vector2 = Vector2.ZERO # safe-area top, bottom
var _wide: bool = false
var _rest: Vector2 = Vector2.ZERO
var _tween: Tween
var _theme: Theme
var _root: Control
var _scrim: ColorRect
var _sheet: PanelContainer
var _handle: Panel
var _list: VBoxContainer
var _badge: Button
var _overlay: Overlay
var _fake_ad: Control
var _safe: Rect2 = Rect2() # safe area in viewport coordinates

## One registered entry. Every setter returns the command, so calls chain.
class Command extends RefCounted:
	var id: StringName
	var kind: int
	var label: String
	var section: String = DEFAULT_SECTION
	var default: Variant
	var value: Variant
	var options: Array = [] # [value, label] pairs
	var min_value: float = 0.0
	var max_value: float = 1.0
	var step: float = 0.0
	var callback: Callable = Callable()
	var keycode: Key = KEY_NONE
	var persist: bool = true
	var closes_menu: bool = false
	var menu # the DevMenu node; untyped so its private helpers can be called
	var restored: bool = false
	var in_badge: bool = true
	var needs_confirm: bool = false
	var formatter: Callable = Callable()
	var lines: Array = [] # [text, dim], newest first
	var max_lines: int = 50

	## Groups the command under [param name]; sections appear in registration order
	func in_section(name: String) -> Command:
		section = name
		menu._changed()
		return self

	## Runs [param fn] with each new value. A saved override is applied right away,
	## so state set up here survives restarts.
	func on_change(fn: Callable) -> Command:
		callback = fn
		if menu.enabled and holds_value() and not menu._same(value, default):
			fn.call(value)
		return self

	## Keyboard shortcut that works while the menu is closed: flips a toggle, steps a
	## choice to its next option, or runs an action
	func hotkey(key: Key) -> Command:
		menu._bind_key(self, key)
		return self

	## Removes the command when [param node] leaves the tree, for screen-specific cheats
	func owned_by(node: Node) -> Command:
		node.tree_exiting.connect(func() -> void: menu._drop(self), CONNECT_ONE_SHOT)
		return self

	## Keeps the value for this run only; restarting puts the default back
	func session_only() -> Command:
		persist = false
		if restored:
			value = default
			restored = false
		menu._forget(id)
		return self

	## Closes the menu after this action runs
	func then_close() -> Command:
		closes_menu = true
		return self

	## Shows a slider's value as [code]fn.call(value)[/code] instead of a plain number
	func formatted(fn: Callable) -> Command:
		formatter = fn
		menu._changed()
		return self

	## Leaves the value out of the override badge, for switches that are visible anyway
	func no_badge() -> Command:
		in_badge = false
		menu._update_badge()
		return self

	## Destructive action: the first tap arms it and a second tap within 3 s runs it
	func confirm() -> Command:
		needs_confirm = true
		menu._changed()
		return self

	func holds_value() -> bool:
		return kind == Kind.TOGGLE or kind == Kind.CHOICE or kind == Kind.SLIDER

## Pill switch drawn by hand so it stays crisp at any scale
class Switch extends Control:
	const SIZE: Vector2 = Vector2(40, 24)
	var _t: float = 0.0
	var _tween: Tween
	var _track: StyleBoxFlat = StyleBoxFlat.new()

	func _init(on: bool) -> void:
		custom_minimum_size = SIZE
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_t = 1.0 if on else 0.0
		_track.set_corner_radius_all(12)
		_track.anti_aliasing = true

	func set_on(on: bool) -> void:
		var target: float = 1.0 if on else 0.0
		if _tween:
			_tween.kill()
		if not is_inside_tree():
			_set_t(target)
			return
		_tween = create_tween().set_ignore_time_scale(true).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		_tween.tween_method(_set_t, _t, target, 0.18)

	func _set_t(t: float) -> void:
		_t = t
		queue_redraw()

	func _draw() -> void:
		var top: float = (size.y - SIZE.y) / 2.0
		_track.bg_color = SWITCH_OFF.lerp(ACCENT, _t)
		draw_style_box(_track, Rect2(Vector2(0, top), SIZE))
		var radius: float = SIZE.y / 2.0 - 3.0
		var center: Vector2 = Vector2(lerpf(radius + 3.0, SIZE.x - radius - 3.0, _t), top + SIZE.y / 2.0)
		draw_circle(center + Vector2(0, 1), radius, Color(0, 0, 0, 0.25), true, -1.0, true)
		draw_circle(center, radius, Color.WHITE, true, -1.0, true)

## Slider whose knob is drawn as an antialiased circle instead of a texture
class Knob extends HSlider:
	const GRABBER: float = 20.0

	func _draw() -> void:
		var center: Vector2 = Vector2(GRABBER / 2.0 + ratio * (size.x - GRABBER), size.y / 2.0)
		draw_circle(center + Vector2(0, 1), 8.5, Color(0, 0, 0, 0.3), true, -1.0, true)
		draw_circle(center, 8.0, Color.WHITE, true, -1.0, true)
		if has_focus():
			draw_circle(center, 11.5, ACCENT, false, 2.0, true)

## Debug overlays drawn above the game and the open menu: FPS, touches and the safe area
class Overlay extends Control:
	const SAMPLES: int = 90
	const PILL: Vector2 = Vector2(116, 44)
	const GOOD: Color = Color("4ade80")
	const SLOW: Color = Color("fbbf24")
	## Frame time that fills the sparkline: two frames at 60 Hz
	const GRAPH_MS: float = 33.3
	var show_fps: bool = false
	var show_touches: bool = false
	var show_safe_area: bool = false
	var safe_rect: Rect2 = Rect2()
	var _frames: PackedFloat32Array = PackedFloat32Array()
	var _last_usec: int = 0
	var _fps: int = 0
	var _ms: float = 0.0
	var _next_text_ms: int = 0
	var _touches: Dictionary = {} # index -> [position, strength, held]
	var _pill: StyleBoxFlat = StyleBoxFlat.new()

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_preset(Control.PRESET_FULL_RECT)
		_frames.resize(SAMPLES)
		_pill.bg_color = Color(0.07, 0.075, 0.085, 0.86)
		_pill.set_corner_radius_all(10)
		_pill.set_border_width_all(1)
		_pill.border_color = Color(1, 1, 1, 0.1)
		_pill.anti_aliasing = true
		refresh()

	func refresh() -> void:
		visible = show_fps or show_touches or show_safe_area
		set_process(show_fps or show_touches)
		_last_usec = 0
		if not show_touches:
			_touches.clear()
		queue_redraw()

	## Where the FPS pill sits, so the badge can keep clear of it
	func fps_rect() -> Rect2:
		return Rect2(Vector2(safe_rect.end.x - PILL.x - 8.0, safe_rect.position.y + 6.0), PILL)

	func track(event: InputEvent) -> void:
		if not show_touches:
			return
		if event is InputEventScreenTouch:
			if event.pressed:
				_touches[event.index] = [event.position, 1.0, true]
			elif _touches.has(event.index):
				_touches[event.index][2] = false
		elif event is InputEventScreenDrag and _touches.has(event.index):
			_touches[event.index][0] = event.position

	func _process(_delta: float) -> void:
		# Wall-clock frame time, so game speed doesn't skew it
		var now: int = Time.get_ticks_usec()
		var frame_ms: float = 0.0 if _last_usec == 0 else (now - _last_usec) / 1000.0
		_last_usec = now
		if show_fps and frame_ms > 0.0:
			_frames.remove_at(0)
			_frames.append(frame_ms)
			if Time.get_ticks_msec() >= _next_text_ms:
				_next_text_ms = Time.get_ticks_msec() + 250
				_fps = roundi(Engine.get_frames_per_second())
				var recent: float = 0.0
				for i: int in range(SAMPLES - 30, SAMPLES):
					recent += _frames[i]
				_ms = recent / 30.0
		for index: int in _touches.keys():
			var touch: Array = _touches[index]
			if not touch[2]:
				touch[1] -= frame_ms / 250.0
				if touch[1] <= 0.0:
					_touches.erase(index)
		queue_redraw()

	func _draw() -> void:
		if show_safe_area:
			_draw_safe_area()
		if show_touches:
			for touch: Array in _touches.values():
				var strength: float = touch[1]
				draw_circle(touch[0], 26.0, Color(1, 1, 1, 0.18 * strength), true, -1.0, true)
				draw_circle(touch[0], 26.0, Color(1, 1, 1, 0.8 * strength), false, 2.0, true)
		if show_fps:
			_draw_fps()

	func _draw_fps() -> void:
		var box: Rect2 = fps_rect()
		draw_style_box(_pill, box)
		var number_font: Font = get_theme_font(&"font", &"DevTitle")
		var mono: Font = get_theme_font(&"font", &"DevMono")
		var ink: Color = GOOD if _fps >= 55 else (SLOW if _fps >= 30 else DANGER)
		var baseline: Vector2 = box.position + Vector2(10, 19)
		var number: String = str(_fps)
		draw_string(number_font, baseline, number, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, ink)
		var number_width: float = number_font.get_string_size(number, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
		draw_string(mono, baseline + Vector2(number_width + 4, 0), "fps", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, MUTED)
		draw_string(mono, Vector2(box.position.x, baseline.y), "%.1f ms" % _ms, HORIZONTAL_ALIGNMENT_RIGHT, box.size.x - 10, 10, MUTED)
		var graph: Rect2 = Rect2(box.position + Vector2(10, 27), Vector2(box.size.x - 20, 10))
		var budget_y: float = graph.end.y - graph.size.y * (1000.0 / 60.0) / GRAPH_MS
		draw_line(Vector2(graph.position.x, budget_y), Vector2(graph.end.x, budget_y), Color(1, 1, 1, 0.12), 1.0)
		var points: PackedVector2Array = PackedVector2Array()
		for i: int in SAMPLES:
			var height: float = clampf(_frames[i] / GRAPH_MS, 0.0, 1.0)
			points.append(Vector2(graph.position.x + graph.size.x * i / float(SAMPLES - 1), graph.end.y - graph.size.y * height))
		draw_polyline(points, Color(ink, 0.9), 1.25, true)

	func _draw_safe_area() -> void:
		var safe: Rect2 = safe_rect
		var shade: Color = Color(DANGER, 0.16)
		draw_rect(Rect2(0, 0, size.x, safe.position.y), shade)
		draw_rect(Rect2(0, safe.end.y, size.x, size.y - safe.end.y), shade)
		draw_rect(Rect2(0, safe.position.y, safe.position.x, safe.size.y), shade)
		draw_rect(Rect2(safe.end.x, safe.position.y, size.x - safe.end.x, safe.size.y), shade)
		draw_rect(safe.grow(-1.0), Color(DANGER, 0.8), false, 2.0)
		var mono: Font = get_theme_font(&"font", &"DevMono")
		var text: String = "safe area  top %d  right %d  bottom %d  left %d" % [roundi(safe.position.y),
			roundi(size.x - safe.end.x), roundi(size.y - safe.end.y), roundi(safe.position.x)]
		var text_size: Vector2 = mono.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
		var tag: Rect2 = Rect2(Vector2(safe.position.x + 8.0, safe.end.y - text_size.y - 18.0), text_size + Vector2(16, 8))
		draw_style_box(_pill, tag)
		draw_string(mono, tag.position + Vector2(8, 4 + mono.get_ascent(10)), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, TEXT)

func _ready() -> void:
	layer = 128
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_process(false)
	if not enabled:
		set_process_input(false)
		return
	_build()
	# Every autoload exists before any _ready runs, so the template's services can be wired now
	_register_system_commands()

#region Registration

## An on/off switch. Read it with [method is_on].
func toggle(id: StringName, label: String, default: bool = false) -> Command:
	return _add(_make(id, Kind.TOGGLE, label, default))

## One value out of [param options]. Each option is a value, or a [code][value, label][/code]
## pair to show something other than the value's text.
func choice(id: StringName, label: String, options: Array, default: Variant) -> Command:
	var cmd: Command = _make(id, Kind.CHOICE, label, default)
	for option: Variant in options:
		cmd.options.append(option if option is Array and option.size() == 2 else [option, str(option)])
	return _add(cmd)

## A number dragged between [param min_value] and [param max_value]
func slider(id: StringName, label: String, min_value: float, max_value: float, step: float, default: float) -> Command:
	var cmd: Command = _make(id, Kind.SLIDER, label, default)
	cmd.min_value = min_value
	cmd.max_value = max_value
	cmd.step = step
	return _add(cmd)

## A button that runs [param run]. Registering the same label twice in one section replaces it.
func action(label: String, run: Callable) -> Command:
	var cmd: Command = _make(StringName("action/" + label), Kind.ACTION, label, null)
	cmd.callback = run
	return _add(cmd)

## A read-only line that shows [code]str(read.call())[/code], refreshed while the menu is open
func watch(label: String, read: Callable) -> Command:
	var cmd: Command = _make(StringName("watch/" + label), Kind.WATCH, label, null)
	cmd.callback = read
	return _add(cmd)

## A list of recent lines, newest first, such as an event log. Add lines with [method append].
func feed(id: StringName, label: String, max_lines: int = 50) -> Command:
	var cmd: Command = _make(id, Kind.FEED, label, null)
	cmd.max_lines = max_lines
	return _add(cmd)

## Adds [param text] to the top of feed [param id]; [param dim] greys it out
func append(id: StringName, text: String, dim: bool = false) -> void:
	var cmd: Command = _commands.get(id)
	if not enabled or cmd == null or cmd.kind != Kind.FEED:
		return
	cmd.lines.push_front([text, dim])
	if cmd.lines.size() > cmd.max_lines:
		cmd.lines.resize(cmd.max_lines)
	if _widgets.has(id):
		_widgets[id].call()

func clear_feed(id: StringName) -> void:
	var cmd: Command = _commands.get(id)
	if cmd and cmd.kind == Kind.FEED:
		cmd.lines.clear()
		if _widgets.has(id):
			_widgets[id].call()

func remove(id: StringName) -> void:
	var cmd: Command = _commands.get(id)
	if cmd == null:
		return
	if cmd.keycode != KEY_NONE and _hotkeys.get(cmd.keycode) == id:
		_hotkeys.erase(cmd.keycode)
	_commands.erase(id)
	_changed()

#endregion
#region Values

## The command's current value, or [param fallback] when nothing is registered under [param id].
## Release builds always get the default.
func value(id: StringName, fallback: Variant = null) -> Variant:
	var cmd: Command = _commands.get(id)
	return cmd.value if cmd else fallback

func is_on(id: StringName) -> bool:
	var current: Variant = value(id, false)
	return current is bool and current

func set_value(id: StringName, new_value: Variant) -> void:
	var cmd: Command = _commands.get(id)
	if enabled and cmd and cmd.holds_value():
		_apply(cmd, new_value)

## Puts every command back to its default and clears all saved overrides
func reset_all() -> void:
	if not enabled:
		return
	for cmd: Command in _commands.values():
		if cmd.holds_value():
			_apply(cmd, cmd.default, false)
	_saved().clear()
	_save()

#endregion
#region Template hooks

## Seconds since the Unix epoch, moved by the menu's clock offset. Read time through this
## for daily rewards, streaks and timers so they can be tested by jumping ahead; release
## builds get the real time.
func unix_time() -> float:
	return Time.get_unix_time_from_system() + float(value(CLOCK_ID, 0.0)) * 3600.0

## Whether [method PlatformServices.purchase] should come here instead of the store
func simulates_purchases() -> bool:
	return enabled and value(PURCHASES_ID, &"real") != &"real"

## Plays out a purchase as the menu's Purchases setting says, after a pause for the store
## sheet. A success goes through [method PlatformServices.grant_purchase], so it is saved
## like a real purchase; Refund all purchases takes it back.
func simulate_purchase(product_id: String) -> void:
	var outcome: StringName = value(PURCHASES_ID, &"real")
	await get_tree().create_timer(0.6, true, false, true).timeout
	match outcome:
		&"succeed":
			PlatformServices.grant_purchase(product_id)
		&"cancel":
			PlatformServices.purchase_cancelled.emit(product_id)
		&"pending":
			PlatformServices.purchase_pending.emit(product_id)
		_:
			PlatformServices.purchase_failed.emit(product_id)

## Whether [method AdManager.show_rewarded_ad] should come here instead of the ad network
func simulates_rewarded_ads() -> bool:
	return enabled and value(ADS_ID, &"real") != &"real"

func simulate_rewarded_ad(on_earned: Callable) -> void:
	match value(ADS_ID, &"real"):
		&"grant":
			on_earned.call()
		&"fake":
			_show_fake_ad(on_earned)
		_:
			AdManager.rewarded_ad_unavailable.emit()

#endregion
#region Open and close

func open(focus_first: bool = false) -> void:
	if not enabled or is_open:
		return
	is_open = true
	if pause_while_open:
		_was_paused = get_tree().paused
		get_tree().paused = true
	_rebuild()
	_layout()
	_root.visible = true
	_update_badge()
	_animate(true)
	_next_watch_ms = 0
	set_process(true)
	if focus_first:
		_focus_first.call_deferred()
	opened.emit()

func close() -> void:
	if not is_open:
		return
	is_open = false
	if pause_while_open:
		get_tree().paused = _was_paused
	if _dirty:
		_save()
	var focused: Control = get_viewport().gui_get_focus_owner()
	if focused and _root.is_ancestor_of(focused):
		focused.release_focus()
	_animate(false)
	set_process(false)
	_update_badge()
	closed.emit()

#endregion
#region Input

func _input(event: InputEvent) -> void:
	if _overlay:
		_overlay.track(event)
	if _is_open_gesture(event):
		get_viewport().set_input_as_handled()
		if is_open:
			close()
		else:
			open(not (event is InputEventScreenTouch))
		return
	if is_open:
		# ui_accept and ui_cancel ship without joypad bindings, so A and B are read here
		if event.is_action_pressed(&"ui_cancel") or _joy_pressed(event, JOY_BUTTON_B):
			get_viewport().set_input_as_handled()
			close()
		elif _joy_pressed(event, JOY_BUTTON_A):
			get_viewport().set_input_as_handled()
			_press_focused()
		return
	var key: InputEventKey = event as InputEventKey
	if key and key.pressed and not key.echo and _hotkeys.has(key.keycode):
		var cmd: Command = _commands.get(_hotkeys[key.keycode])
		if cmd:
			get_viewport().set_input_as_handled()
			_trigger(cmd)

func _notification(what: int) -> void:
	match what:
		NOTIFICATION_WM_GO_BACK_REQUEST:
			close()
		NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_CLOSE_REQUEST:
			if _dirty:
				_save()

func _is_open_gesture(event: InputEvent) -> bool:
	if event is InputEventKey:
		return event.pressed and not event.echo and event.physical_keycode in OPEN_KEYS
	if event is InputEventJoypadButton:
		if not event.pressed:
			return false
		if event.button_index == JOY_BUTTON_BACK:
			return Input.is_joy_button_pressed(event.device, JOY_BUTTON_START)
		if event.button_index == JOY_BUTTON_START:
			return Input.is_joy_button_pressed(event.device, JOY_BUTTON_BACK)
		return false
	if event is InputEventScreenTouch:
		if not event.pressed:
			_touches.erase(event.index)
			return false
		_touches[event.index] = true
		return _touches.size() == 3 or (event.index == 0 and _corner_tap(event.position))
	return false

func _corner_tap(at: Vector2) -> bool:
	if at.x > CORNER_SIZE or at.y > CORNER_SIZE + _insets.x:
		return false
	var now: int = Time.get_ticks_msec()
	_corner_taps.append(now)
	while now - _corner_taps[0] > CORNER_WINDOW_MS:
		_corner_taps.pop_front()
	if _corner_taps.size() < CORNER_TAPS:
		return false
	_corner_taps.clear()
	return true

func _joy_pressed(event: InputEvent, button: JoyButton) -> bool:
	return event is InputEventJoypadButton and event.pressed and event.button_index == button

func _press_focused() -> void:
	var focused: BaseButton = get_viewport().gui_get_focus_owner() as BaseButton
	if focused == null or not _root.is_ancestor_of(focused):
		_focus_first()
	elif focused.toggle_mode:
		focused.button_pressed = true
	else:
		focused.pressed.emit()

func _trigger(cmd: Command) -> void:
	match cmd.kind:
		Kind.TOGGLE:
			_apply(cmd, not cmd.value)
		Kind.CHOICE:
			_apply(cmd, cmd.options[(_option_index(cmd) + 1) % cmd.options.size()][0])
		Kind.ACTION:
			_run(cmd)

#endregion
#region Internals

func _make(id: StringName, kind: Kind, label: String, default: Variant) -> Command:
	var cmd: Command = Command.new()
	cmd.id = id
	cmd.kind = kind
	cmd.label = label
	cmd.default = default
	cmd.value = default
	cmd.menu = self
	return cmd

func _add(cmd: Command) -> Command:
	var previous: Command = _commands.get(cmd.id)
	if previous:
		# Re-registering, say when a screen comes back, keeps the value already in play
		if previous.kind == cmd.kind:
			cmd.value = _coerce(cmd, previous.value)
			cmd.lines = previous.lines
		remove(cmd.id)
	elif enabled and cmd.holds_value():
		cmd.value = _coerce(cmd, _saved().get_value("values", String(cmd.id), cmd.default))
		cmd.restored = not _same(cmd.value, cmd.default)
	_commands[cmd.id] = cmd
	_changed()
	return cmd

func _drop(cmd: Command) -> void:
	if _commands.get(cmd.id) == cmd:
		remove(cmd.id)

func _forget(id: StringName) -> void:
	if enabled and _saved().has_section_key("values", String(id)):
		_saved().erase_section_key("values", String(id))
		_save()

func _bind_key(cmd: Command, key: Key) -> void:
	if key in OPEN_KEYS:
		push_warning("DevMenu: %s opens the menu and can't trigger %s" % [OS.get_keycode_string(key), cmd.id])
		return
	if _hotkeys.has(key) and _hotkeys[key] != cmd.id:
		push_warning("DevMenu: %s moves from %s to %s" % [OS.get_keycode_string(key), _hotkeys[key], cmd.id])
	if cmd.keycode != KEY_NONE:
		_hotkeys.erase(cmd.keycode)
	cmd.keycode = key
	_hotkeys[key] = cmd.id
	_changed()

func _apply(cmd: Command, new_value: Variant, save_now: bool = true) -> void:
	new_value = _coerce(cmd, new_value)
	if _same(new_value, cmd.value):
		return
	cmd.value = new_value
	cmd.restored = false
	if cmd.persist:
		var key: String = String(cmd.id)
		if not _same(new_value, cmd.default):
			_saved().set_value("values", key, new_value)
		elif _saved().has_section_key("values", key):
			_saved().erase_section_key("values", key)
		if save_now:
			_save()
		else:
			_dirty = true
	if cmd.callback.is_valid():
		cmd.callback.call(new_value)
	value_changed.emit(cmd.id, new_value)
	if _widgets.has(cmd.id):
		_widgets[cmd.id].call()
	_update_badge()

func _run(cmd: Command) -> void:
	if cmd.callback.is_valid():
		cmd.callback.call()
	if cmd.closes_menu:
		close()
	elif is_open:
		_refresh_watches()

func _coerce(cmd: Command, candidate: Variant) -> Variant:
	match cmd.kind:
		Kind.TOGGLE:
			return candidate if candidate is bool else cmd.default
		Kind.CHOICE:
			for option: Array in cmd.options:
				if _same(option[0], candidate):
					return option[0]
			return cmd.default
		Kind.SLIDER:
			if not (candidate is float or candidate is int):
				return cmd.default
			var number: float = snappedf(candidate, cmd.step) if cmd.step > 0.0 else float(candidate)
			return clampf(number, cmd.min_value, cmd.max_value)
	return candidate

## Equality that never errors across types, and treats 2 and 2.0 alike
func _same(a: Variant, b: Variant) -> bool:
	var numbers: Array[int] = [TYPE_INT, TYPE_FLOAT]
	if typeof(a) in numbers and typeof(b) in numbers:
		return is_equal_approx(float(a), float(b))
	return typeof(a) == typeof(b) and a == b

func _option_index(cmd: Command) -> int:
	for i: int in cmd.options.size():
		if _same(cmd.options[i][0], cmd.value):
			return i
	return 0

func _describe(cmd: Command) -> String:
	match cmd.kind:
		Kind.TOGGLE:
			return cmd.label if cmd.value else cmd.label + " off"
		Kind.CHOICE:
			return "%s %s" % [cmd.label, cmd.options[_option_index(cmd)][1]]
		Kind.SLIDER:
			return "%s %s" % [cmd.label, _number(cmd)]
	return cmd.label

func _number(cmd: Command) -> String:
	if cmd.formatter.is_valid():
		return str(cmd.formatter.call(cmd.value))
	if cmd.step >= 1.0 or is_zero_approx(fmod(cmd.value, 1.0)):
		return str(roundi(cmd.value))
	return String.num(cmd.value, 2)

func _saved() -> ConfigFile:
	if _store == null:
		_store = ConfigFile.new()
		_store.load(SAVE_PATH)
	return _store

func _save() -> void:
	_dirty = false
	if _saved().get_sections().is_empty():
		if FileAccess.file_exists(SAVE_PATH):
			DirAccess.remove_absolute(SAVE_PATH)
		return
	_saved().save(SAVE_PATH)

func _changed() -> void:
	if is_open and not _rebuild_queued:
		_rebuild_queued = true
		_rebuild.call_deferred()
	_update_badge()

func _register_system_commands() -> void:
	choice(PURCHASES_ID, "Purchases", [[&"real", "Real"], [&"succeed", "Succeed"], [&"cancel", "Cancel"],
		[&"fail", "Fail"], [&"pending", "Pending"]], &"real").in_section(STORE_SECTION)
	action("Refund all purchases", func() -> void:
		for product_id: String in PlatformServices.PURCHASE_STRINGS.values():
			PlatformServices.revoke_purchase(product_id)).in_section(STORE_SECTION).confirm()
	choice(ADS_ID, "Rewarded ads", [[&"real", "Real"], [&"grant", "Grant"], [&"fake", "Fake ad"],
		[&"unavailable", "No fill"]], &"real").in_section(STORE_SECTION)

	slider(CLOCK_ID, "Clock offset", -168.0, 720.0, 1.0, 0.0).in_section(CLOCK_SECTION).formatted(_format_offset)
	action("+1 hour", _shift_clock.bind(1.0)).in_section(CLOCK_SECTION)
	action("+1 day", _shift_clock.bind(24.0)).in_section(CLOCK_SECTION)
	watch("Game time", func() -> String:
		var bias_minutes: int = Time.get_time_zone_from_system().get("bias", 0)
		return Time.get_datetime_string_from_unix_time(int(unix_time()) + bias_minutes * 60, true)).in_section(CLOCK_SECTION)

	watch("Status", _analytics_status).in_section(ANALYTICS_SECTION)
	feed(EVENTS_ID, "Events").in_section(ANALYTICS_SECTION)
	PostHog.event_captured.connect(_on_event_captured)

	toggle(&"system.show_fps", "Show FPS").in_section(OVERLAY_SECTION).hotkey(KEY_F3).no_badge() \
		.on_change(_set_overlay.bind(&"show_fps"))
	toggle(&"system.show_touches", "Show touches").in_section(OVERLAY_SECTION).no_badge() \
		.on_change(_set_overlay.bind(&"show_touches"))
	toggle(&"system.show_safe_area", "Show safe area").in_section(OVERLAY_SECTION).no_badge() \
		.on_change(_set_overlay.bind(&"show_safe_area"))

	choice(&"system.speed", "Game speed", [[0.25, "¼×"], [0.5, "½×"], [1.0, "1×"], [2.0, "2×"], [4.0, "4×"]], 1.0) \
		.in_section(SYSTEM_SECTION).hotkey(KEY_F2) \
		.on_change(func(speed: float) -> void: Engine.time_scale = speed)
	# The Master bus is free to use: AudioManager mutes through player volumes
	toggle(&"system.mute", "Mute all audio").in_section(SYSTEM_SECTION).hotkey(KEY_F4) \
		.on_change(func(on: bool) -> void: AudioServer.set_bus_mute(0, on))
	choice(&"system.age_group", "Age group", [[&"saved", "Saved"], [&"child", "Child"], [&"adult", "Adult"]], &"saved") \
		.in_section(SYSTEM_SECTION) \
		.on_change(func(group: StringName) -> void:
			var child: Variant = null
			if group != &"saved":
				child = group == &"child"
			# Deferred so a saved override lands after AdManager has loaded the real answer
			AdManager.set_child_override.call_deferred(child))
	watch("Screen", func() -> String: return str(ScreenSwitcher.SCREEN.find_key(ScreenSwitcher.current_screen_id)).capitalize()) \
		.in_section(SYSTEM_SECTION)
	watch("Device", func() -> String: return "%s · %s" % [OS.get_name(), OS.get_model_name()]).in_section(SYSTEM_SECTION)
	watch("Display", func() -> String:
		var window: Vector2i = DisplayServer.window_get_size()
		var view: Vector2 = get_viewport().get_visible_rect().size
		return "%d×%d px · %d×%d view" % [window.x, window.y, roundi(view.x), roundi(view.y)]).in_section(SYSTEM_SECTION)
	action("Erase all data and quit" if OS.has_feature("mobile") else "Erase all data and restart", _erase_user_data) \
		.in_section(SYSTEM_SECTION).confirm()

func _shift_clock(hours: float) -> void:
	var cmd: Command = _commands.get(CLOCK_ID)
	if cmd:
		_apply(cmd, cmd.value + hours)

func _format_offset(hours: Variant) -> String:
	var whole: int = roundi(hours)
	if whole == 0:
		return "0h"
	var total: int = absi(whole)
	var parts: PackedStringArray = []
	if total >= 24:
		parts.append("%dd" % floori(total / 24.0))
	if total % 24 != 0:
		parts.append("%dh" % (total % 24))
	return ("+" if whole > 0 else "−") + " ".join(parts)

func _analytics_status() -> String:
	if AdManager.is_child:
		return "Off · child"
	if not PostHog.enabled:
		return "Off · no consent"
	if PostHog.api_key.is_empty() or PostHog.capture_url.is_empty():
		return "Off · no API key"
	return "Sending"

func _on_event_captured(event_name: String, properties: Dictionary, sent: bool) -> void:
	var text: String = "%s  %s" % [Time.get_time_string_from_system(), event_name]
	if not properties.is_empty():
		text += "  " + JSON.stringify(properties)
	append(EVENTS_ID, text, not sent)

## A stand-in rewarded ad: watching to the end earns the reward, closing early doesn't.
## The game is paused underneath, as a real full-screen ad would leave it.
func _show_fake_ad(on_earned: Callable) -> void:
	if _fake_ad:
		return
	var was_paused: bool = get_tree().paused
	get_tree().paused = true
	_fake_ad = Control.new()
	_fake_ad.theme = _theme
	_fake_ad.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_fake_ad)
	move_child(_fake_ad, _overlay.get_index())
	var backdrop: ColorRect = ColorRect.new()
	backdrop.color = Color(0.035, 0.037, 0.043)
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_fake_ad.add_child(backdrop)
	var center: CenterContainer = CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_fake_ad.add_child(center)
	var column: VBoxContainer = _vbox(10)
	center.add_child(column)
	for line: Array in [["TEST AD", &"DevCaption"], ["Rewarded ad", &"DevHeadline"]]:
		var label: Label = _label(line[0], line[1])
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		column.add_child(label)
	var caption: Label = _label("Watch to the end to earn the reward", &"DevBody")
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(caption)
	var gap: Control = Control.new()
	gap.custom_minimum_size.y = 6
	column.add_child(gap)
	var track: Panel = Panel.new()
	track.theme_type_variation = &"DevAdTrack"
	track.custom_minimum_size = Vector2(220, 4)
	track.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(track)
	var fill: Panel = Panel.new()
	fill.theme_type_variation = &"DevAdFill"
	fill.size = Vector2(0, 4)
	track.add_child(fill)

	var tween: Tween = create_tween().set_ignore_time_scale(true)
	var finish: Callable = func(earned: bool) -> void:
		tween.kill()
		if _fake_ad == null:
			return
		_fake_ad.queue_free()
		_fake_ad = null
		get_tree().paused = was_paused
		if earned:
			on_earned.call()
	tween.tween_property(fill, "size:x", 220.0, FAKE_AD_SECONDS)
	tween.tween_callback(func() -> void: caption.text = "Reward earned")
	tween.tween_interval(0.6)
	tween.tween_callback(finish.bind(true))

	var bar: HBoxContainer = HBoxContainer.new()
	bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	bar.offset_top = 8.0 + _insets.x
	bar.offset_right = -8.0
	_fake_ad.add_child(bar)
	bar.add_child(_grow(Control.new()))
	bar.add_child(_button("Close", &"DevGhost", finish.bind(false)))

func _set_overlay(on: bool, layer_name: StringName) -> void:
	_overlay.set(layer_name, on)
	_overlay.refresh()
	_place_badge()

## A fresh install: empties user:// except dev overrides and logs, then restarts on desktop.
## Mobile apps can't relaunch themselves, so they quit instead.
func _erase_user_data() -> void:
	_erase_folder("user://")
	if not OS.has_feature("mobile"):
		OS.set_restart_on_exit(true, OS.get_cmdline_args())
	get_tree().quit()

func _erase_folder(path: String) -> void:
	var top: bool = path == "user://"
	for file: String in DirAccess.get_files_at(path):
		if not (top and file == SAVE_PATH.get_file()):
			DirAccess.remove_absolute(path.path_join(file))
	for folder: String in DirAccess.get_directories_at(path):
		if not (top and folder == "logs"):
			_erase_folder(path.path_join(folder))
			DirAccess.remove_absolute(path.path_join(folder))

#endregion
#region Interface

func _process(_delta: float) -> void:
	var now: int = Time.get_ticks_msec()
	if now >= _next_watch_ms:
		_next_watch_ms = now + 250
		_refresh_watches()

func _refresh_watches() -> void:
	for pair: Array in _watches:
		var cmd: Command = pair[0]
		if cmd.callback.is_valid():
			(pair[1] as Label).text = str(cmd.callback.call())

func _build() -> void:
	_theme = _make_theme()
	_root = Control.new()
	_root.name = "Menu"
	_root.theme = _theme
	_root.visible = false
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_root)

	_scrim = ColorRect.new()
	_scrim.color = Color(0, 0, 0, 0.5)
	_scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_scrim.gui_input.connect(_on_scrim_input)
	_root.add_child(_scrim)

	_sheet = PanelContainer.new()
	_sheet.theme_type_variation = &"DevSheet"
	_root.add_child(_sheet)
	var column: VBoxContainer = _vbox(12)
	_sheet.add_child(column)

	_handle = Panel.new()
	_handle.theme_type_variation = &"DevHandle"
	_handle.custom_minimum_size = Vector2(36, 4)
	_handle.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(_handle)

	var header: HBoxContainer = HBoxContainer.new()
	header.add_theme_constant_override("separation", 4)
	column.add_child(header)
	var titles: VBoxContainer = _vbox(1)
	titles.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	titles.add_child(_label("Developer", &"DevTitle"))
	var build: String = "v%s · %s · %s" % [ProjectSettings.get_setting("application/config/version", "0"),
		"debug" if OS.is_debug_build() else "release", OS.get_name().to_lower()]
	titles.add_child(_label(build, &"DevCaption"))
	header.add_child(titles)
	header.add_child(_button("Reset", &"DevGhost", reset_all))
	header.add_child(_button("Done", &"DevGhostAccent", close))

	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.follow_focus = true
	column.add_child(scroll)
	_list = _vbox(20)
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_list)

	_badge = Button.new()
	_badge.theme = _theme
	_badge.theme_type_variation = &"DevBadge"
	_badge.focus_mode = Control.FOCUS_NONE
	_badge.visible = false
	_badge.pressed.connect(open)
	add_child(_badge)

	# Last child, so it draws over the open menu too
	_overlay = Overlay.new()
	_overlay.theme = _theme
	add_child(_overlay)

	get_viewport().size_changed.connect(_layout)
	_layout()

func _on_scrim_input(event: InputEvent) -> void:
	if (event is InputEventMouseButton or event is InputEventScreenTouch) and event.pressed:
		close()

func _layout() -> void:
	var viewport: Vector2 = get_viewport().get_visible_rect().size
	_safe = _safe_rect(viewport)
	_insets = Vector2(_safe.position.y, viewport.y - _safe.end.y)
	_overlay.safe_rect = _safe
	_overlay.queue_redraw()
	_wide = viewport.x > viewport.y
	var width: float = minf(viewport.x - 16.0, 440.0)
	var tallest: float = viewport.y - 32.0 - _insets.x - _insets.y
	var height: float = minf(tallest, 560.0 if _wide else viewport.y * 0.78)
	_sheet.size = Vector2(width, height)
	var top: float = (viewport.y - height) / 2.0 if _wide else viewport.y - height - 8.0 - _insets.y
	_rest = Vector2(roundf((viewport.x - width) / 2.0), roundf(top))
	_handle.visible = not _wide
	if is_open and not (_tween and _tween.is_running()):
		_sheet.position = _rest
	_place_badge()

func _safe_rect(viewport: Vector2) -> Rect2:
	var full: Rect2 = Rect2(Vector2.ZERO, viewport)
	if not OS.has_feature("mobile"):
		return full
	var screen: Vector2 = Vector2(DisplayServer.screen_get_size())
	if screen.y <= 0.0:
		return full
	var safe: Rect2 = Rect2(DisplayServer.get_display_safe_area())
	var scale: float = viewport.y / screen.y
	return Rect2(safe.position * scale, safe.size * scale).intersection(full)

func _animate(showing: bool) -> void:
	if _tween:
		_tween.kill()
	var away: Vector2 = _rest + Vector2(0, 16) if _wide else Vector2(_rest.x, get_viewport().get_visible_rect().size.y + 24.0)
	_tween = create_tween().set_parallel().set_ignore_time_scale(true).set_trans(Tween.TRANS_CUBIC)
	if showing:
		_scrim.modulate.a = 0.0
		_sheet.position = away
		_sheet.modulate.a = 0.0 if _wide else 1.0
		_tween.set_ease(Tween.EASE_OUT)
		_tween.tween_property(_scrim, "modulate:a", 1.0, 0.2)
		_tween.tween_property(_sheet, "position", _rest, 0.28)
		_tween.tween_property(_sheet, "modulate:a", 1.0, 0.18)
	else:
		_tween.set_ease(Tween.EASE_IN)
		_tween.tween_property(_scrim, "modulate:a", 0.0, 0.16)
		_tween.tween_property(_sheet, "position", away, 0.18)
		if _wide:
			_tween.tween_property(_sheet, "modulate:a", 0.0, 0.16)
		_tween.chain().tween_callback(func() -> void: _root.visible = is_open)

func _focus_first() -> void:
	for control: Control in _list.find_children("*", "BaseButton", true, false) + _list.find_children("*", "Slider", true, false):
		if control.focus_mode != Control.FOCUS_NONE and control.is_visible_in_tree():
			control.grab_focus()
			return

func _update_badge() -> void:
	if _badge == null:
		return
	var parts: PackedStringArray = []
	for cmd: Command in _commands.values():
		if cmd.holds_value() and cmd.in_badge and not _same(cmd.value, cmd.default):
			parts.append(_describe(cmd))
	if parts.size() > BADGE_PARTS:
		var extra: int = parts.size() - BADGE_PARTS
		parts.resize(BADGE_PARTS)
		parts.append("+%d" % extra)
	_badge.text = "  ·  ".join(PackedStringArray(["DEV"]) + parts)
	_badge.visible = show_badge and not is_open and not parts.is_empty()
	_place_badge()

func _place_badge() -> void:
	if _badge == null or not _badge.visible:
		return
	_badge.reset_size()
	var viewport: Vector2 = get_viewport().get_visible_rect().size
	var at: Vector2 = Vector2(roundf((viewport.x - _badge.size.x) / 2.0), 6.0 + _insets.x)
	if _overlay.show_fps and Rect2(at, _badge.size).intersects(_overlay.fps_rect()):
		at.y = _overlay.fps_rect().end.y + 6.0
	_badge.position = at

func _rebuild() -> void:
	_rebuild_queued = false
	for child: Node in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_widgets.clear()
	_watches.clear()
	var sections: Dictionary = {}
	for cmd: Command in _commands.values():
		if not sections.has(cmd.section):
			sections[cmd.section] = []
		sections[cmd.section].append(cmd)
	var names: Array = sections.keys()
	for builtin: String in BUILTIN_SECTIONS:
		if names.has(builtin):
			names.erase(builtin)
			names.append(builtin)
	for section: String in names:
		var group: VBoxContainer = _vbox(8)
		group.add_child(_label(section.to_upper(), &"DevSection"))
		var card: PanelContainer = PanelContainer.new()
		card.theme_type_variation = &"DevCard"
		var rows: VBoxContainer = _vbox(0)
		card.add_child(rows)
		var commands: Array = sections[section]
		for i: int in commands.size():
			if i > 0:
				rows.add_child(_hairline())
			rows.add_child(_row(commands[i]))
		group.add_child(card)
		_list.add_child(group)
	_refresh_watches()

func _row(cmd: Command) -> Control:
	match cmd.kind:
		Kind.TOGGLE:
			return _toggle_row(cmd)
		Kind.CHOICE:
			return _segment_row(cmd) if cmd.options.size() <= SEGMENT_LIMIT else _stepper_row(cmd)
		Kind.SLIDER:
			return _slider_row(cmd)
		Kind.ACTION:
			return _action_row(cmd)
		Kind.FEED:
			return _feed_row(cmd)
	return _watch_row(cmd)

func _toggle_row(cmd: Command) -> Control:
	var row: Button = _row_button()
	var line: HBoxContainer = _row_line(row)
	line.add_child(_grow(_label(cmd.label)))
	_add_keycap(line, cmd)
	var switch: Switch = Switch.new(cmd.value)
	line.add_child(switch)
	row.pressed.connect(func() -> void: _apply(cmd, not cmd.value))
	_widgets[cmd.id] = func() -> void: switch.set_on(cmd.value)
	return row

func _action_row(cmd: Command) -> Control:
	var row: Button = _row_button()
	var line: HBoxContainer = _row_line(row)
	var title: Label = _grow(_label(cmd.label, &"DevDanger" if cmd.needs_confirm else &"DevAction")) as Label
	line.add_child(title)
	_add_keycap(line, cmd)
	if not cmd.needs_confirm:
		row.pressed.connect(_run.bind(cmd))
		return row
	var armed: Array[bool] = [false]
	row.pressed.connect(func() -> void:
		if armed[0]:
			_run(cmd)
			return
		armed[0] = true
		title.text = "Tap again to confirm"
		await get_tree().create_timer(3.0, true, false, true).timeout
		if is_instance_valid(title):
			armed[0] = false
			title.text = cmd.label)
	return row

func _watch_row(cmd: Command) -> Control:
	var row: PanelContainer = _plain_row()
	row.custom_minimum_size.y = ROW_HEIGHT
	var line: HBoxContainer = HBoxContainer.new()
	row.add_child(line)
	line.add_child(_grow(_label(cmd.label)))
	var reading: Label = _label("", &"DevMono")
	line.add_child(reading)
	_watches.append([cmd, reading])
	return row

func _feed_row(cmd: Command) -> Control:
	var row: PanelContainer = _plain_row()
	var column: VBoxContainer = _vbox(6)
	row.add_child(column)
	var top: HBoxContainer = HBoxContainer.new()
	top.add_theme_constant_override("separation", 4)
	top.add_child(_grow(_label(cmd.label)))
	var count: Label = _label("", &"DevMono")
	top.add_child(count)
	top.add_child(_button("Clear", &"DevGhost", clear_feed.bind(cmd.id)))
	column.add_child(top)
	var lines: VBoxContainer = _vbox(3)
	column.add_child(lines)
	var refresh: Callable = func() -> void:
		count.text = str(cmd.lines.size())
		for child: Node in lines.get_children():
			lines.remove_child(child)
			child.queue_free()
		if cmd.lines.is_empty():
			lines.add_child(_label("Nothing yet", &"DevFeedDim"))
		for i: int in mini(cmd.lines.size(), FEED_VISIBLE):
			lines.add_child(_feed_line(cmd.lines[i]))
	refresh.call()
	_widgets[cmd.id] = refresh
	return row

## One line, clipped; tap it to wrap and read the whole thing
func _feed_line(entry: Array) -> Label:
	var line: Label = _label(entry[0], &"DevFeedDim" if entry[1] else &"DevFeed")
	line.clip_text = true
	line.mouse_filter = Control.MOUSE_FILTER_PASS
	line.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			line.clip_text = not line.clip_text
			line.autowrap_mode = TextServer.AUTOWRAP_OFF if line.clip_text else TextServer.AUTOWRAP_ARBITRARY)
	return line

func _segment_row(cmd: Command) -> Control:
	var row: PanelContainer = _plain_row()
	var column: VBoxContainer = _vbox(8)
	row.add_child(column)
	var top: HBoxContainer = HBoxContainer.new()
	top.add_child(_grow(_label(cmd.label)))
	_add_keycap(top, cmd)
	column.add_child(top)
	var track: PanelContainer = PanelContainer.new()
	track.theme_type_variation = &"DevSegmentTrack"
	column.add_child(track)
	var segments: HBoxContainer = HBoxContainer.new()
	segments.add_theme_constant_override("separation", 2)
	track.add_child(segments)
	var group: ButtonGroup = ButtonGroup.new()
	var buttons: Array[Button] = []
	for option: Array in cmd.options:
		var segment: Button = Button.new()
		segment.theme_type_variation = &"DevSegment"
		segment.text = option[1]
		segment.toggle_mode = true
		segment.button_group = group
		segment.clip_text = true
		segment.custom_minimum_size.y = 30
		segment.mouse_filter = Control.MOUSE_FILTER_PASS
		segment.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		segment.set_pressed_no_signal(_same(option[0], cmd.value))
		var chosen: Variant = option[0]
		segment.toggled.connect(func(on: bool) -> void:
			if on:
				_apply(cmd, chosen))
		segments.add_child(segment)
		buttons.append(segment)
	_widgets[cmd.id] = func() -> void:
		for i: int in buttons.size():
			buttons[i].set_pressed_no_signal(_same(cmd.options[i][0], cmd.value))
	return row

func _stepper_row(cmd: Command) -> Control:
	var row: PanelContainer = _plain_row()
	row.custom_minimum_size.y = ROW_HEIGHT
	var line: HBoxContainer = HBoxContainer.new()
	line.add_theme_constant_override("separation", 2)
	row.add_child(line)
	line.add_child(_grow(_label(cmd.label)))
	_add_keycap(line, cmd)
	var shown: Label = _label("", &"DevMono")
	shown.custom_minimum_size.x = 72
	shown.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var step: Callable = func(by: int) -> void:
		var count: int = cmd.options.size()
		_apply(cmd, cmd.options[(_option_index(cmd) + by + count) % count][0])
	line.add_child(_button("‹", &"DevGhost", step.bind(-1)))
	line.add_child(shown)
	line.add_child(_button("›", &"DevGhost", step.bind(1)))
	var refresh: Callable = func() -> void: shown.text = cmd.options[_option_index(cmd)][1]
	refresh.call()
	_widgets[cmd.id] = refresh
	return row

func _slider_row(cmd: Command) -> Control:
	var row: PanelContainer = _plain_row()
	var column: VBoxContainer = _vbox(4)
	row.add_child(column)
	var top: HBoxContainer = HBoxContainer.new()
	top.add_child(_grow(_label(cmd.label)))
	var reset: Button = _button("", &"DevValue", func() -> void: _apply(cmd, cmd.default))
	reset.tooltip_text = "Reset to %s" % str(cmd.default)
	top.add_child(reset)
	column.add_child(top)
	var knob: Knob = Knob.new()
	knob.theme_type_variation = &"DevSlider"
	knob.min_value = cmd.min_value
	knob.max_value = cmd.max_value
	knob.step = cmd.step
	knob.value = cmd.value
	knob.custom_minimum_size.y = 24
	knob.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(knob)
	var refresh: Callable = func() -> void:
		knob.set_value_no_signal(cmd.value)
		knob.queue_redraw()
		reset.text = _number(cmd)
		var ink: Color = MUTED if _same(cmd.value, cmd.default) else ACCENT
		for state: StringName in [&"font_color", &"font_hover_color", &"font_pressed_color", &"font_focus_color"]:
			reset.add_theme_color_override(state, ink)
	refresh.call()
	# Live while dragging, written to disk once the drag ends
	knob.value_changed.connect(func(dragged: float) -> void: _apply(cmd, dragged, false))
	knob.drag_ended.connect(func(_changed: bool) -> void:
		if _dirty:
			_save())
	_widgets[cmd.id] = refresh
	return row

func _row_button() -> Button:
	var row: Button = Button.new()
	row.theme_type_variation = &"DevRow"
	row.custom_minimum_size.y = ROW_HEIGHT
	# Lets a drag that starts on a row still scroll the list on touch screens
	row.mouse_filter = Control.MOUSE_FILTER_PASS
	return row

func _row_line(row: Button) -> HBoxContainer:
	var margin: MarginContainer = MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 12)
	row.add_child(margin)
	var line: HBoxContainer = HBoxContainer.new()
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_theme_constant_override("separation", 10)
	margin.add_child(line)
	return line

func _plain_row() -> PanelContainer:
	var row: PanelContainer = PanelContainer.new()
	row.theme_type_variation = &"DevRowPlain"
	row.mouse_filter = Control.MOUSE_FILTER_PASS
	return row

func _add_keycap(line: HBoxContainer, cmd: Command) -> void:
	if cmd.keycode == KEY_NONE:
		return
	var cap: Label = _label(OS.get_keycode_string(cmd.keycode), &"DevKeycap")
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(cap)

func _hairline() -> Control:
	var inset: MarginContainer = MarginContainer.new()
	inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
	inset.add_theme_constant_override("margin_left", 14)
	var line: ColorRect = ColorRect.new()
	line.color = LINE
	line.custom_minimum_size.y = 1
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	inset.add_child(line)
	return inset

func _label(text: String, variation: StringName = &"") -> Label:
	var label: Label = Label.new()
	label.text = text
	label.theme_type_variation = variation
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label

func _button(text: String, variation: StringName, run: Callable) -> Button:
	var button: Button = Button.new()
	button.text = text
	button.theme_type_variation = variation
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	button.pressed.connect(run)
	return button

func _vbox(separation: int) -> VBoxContainer:
	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", separation)
	return box

func _grow(control: Control) -> Control:
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if control is Label:
		(control as Label).clip_text = true
	return control

#endregion
#region Theme

func _make_theme() -> Theme:
	var theme: Theme = Theme.new()
	var regular: SystemFont = _font(400)
	var medium: SystemFont = _font(500)
	var semibold: SystemFont = _font(600)
	var mono: SystemFont = _font(400, true)
	theme.default_font = regular
	theme.default_font_size = 14
	theme.set_color(&"font_color", &"Label", TEXT)

	var sheet: StyleBoxFlat = _flat(SHEET, 20, 16, 10, 16, 14)
	sheet.set_border_width_all(1)
	sheet.border_color = LINE
	sheet.shadow_color = Color(0, 0, 0, 0.5)
	sheet.shadow_size = 28
	sheet.shadow_offset = Vector2(0, 10)
	_panel(theme, &"DevSheet", &"PanelContainer", sheet)
	_panel(theme, &"DevCard", &"PanelContainer", _flat(CARD, 14))
	_panel(theme, &"DevRowPlain", &"PanelContainer", _empty(14, 10, 14, 10))
	_panel(theme, &"DevSegmentTrack", &"PanelContainer", _flat(Color(1, 1, 1, 0.06), 9, 2, 2, 2, 2))
	_panel(theme, &"DevHandle", &"Panel", _flat(Color(1, 1, 1, 0.16), 2))

	var hover: StyleBoxFlat = _flat(Color(1, 1, 1, 0.035), 10)
	var press: StyleBoxFlat = _flat(Color(1, 1, 1, 0.07), 10)
	for inset: StyleBoxFlat in [hover, press]:
		inset.set_expand_margin_all(-3)
	_button_type(theme, &"DevRow", _empty(), hover, press, _ring(10, -3), regular, 14, TEXT, TEXT)

	var chosen: StyleBoxFlat = _flat(Color("2b2e36"), 7, 6, 4, 6, 4)
	chosen.shadow_color = Color(0, 0, 0, 0.25)
	chosen.shadow_size = 3
	_button_type(theme, &"DevSegment", _empty(6, 4, 6, 4), _flat(Color(1, 1, 1, 0.04), 7, 6, 4, 6, 4),
		chosen, _ring(7), medium, 13, MUTED, TEXT)

	_button_type(theme, &"DevGhost", _empty(10, 6, 10, 6), _flat(Color(1, 1, 1, 0.06), 8, 10, 6, 10, 6),
		_flat(Color(1, 1, 1, 0.1), 8, 10, 6, 10, 6), _ring(8), medium, 14, MUTED, TEXT)
	_button_type(theme, &"DevGhostAccent", _empty(10, 6, 10, 6), _flat(Color(ACCENT, 0.1), 8, 10, 6, 10, 6),
		_flat(Color(ACCENT, 0.16), 8, 10, 6, 10, 6), _ring(8), semibold, 14, ACCENT, ACCENT)
	_button_type(theme, &"DevValue", _empty(6, 2, 0, 2), _empty(6, 2, 0, 2), _empty(6, 2, 0, 2), _ring(6),
		mono, 12, MUTED, TEXT)

	var badge: StyleBoxFlat = _flat(Color(0.07, 0.075, 0.085, 0.86), 999, 12, 5, 12, 5)
	badge.set_border_width_all(1)
	badge.border_color = Color(1, 1, 1, 0.1)
	var badge_hover: StyleBoxFlat = badge.duplicate() as StyleBoxFlat
	badge_hover.bg_color = Color(0.11, 0.115, 0.13, 0.92)
	_button_type(theme, &"DevBadge", badge, badge_hover, badge_hover, _empty(), mono, 11, TEXT, TEXT)

	_label_type(theme, &"DevTitle", semibold, 17, TEXT)
	_label_type(theme, &"DevCaption", mono, 11, MUTED)
	_label_type(theme, &"DevSection", medium, 11, MUTED)
	theme.set_stylebox(&"normal", &"DevSection", _empty(14, 0, 0, 0))
	_label_type(theme, &"DevAction", medium, 14, ACCENT)
	_label_type(theme, &"DevDanger", medium, 14, DANGER)
	_label_type(theme, &"DevFeed", mono, 11, TEXT)
	_label_type(theme, &"DevFeedDim", mono, 11, MUTED)
	_label_type(theme, &"DevHeadline", semibold, 26, TEXT)
	_label_type(theme, &"DevBody", regular, 14, MUTED)
	_panel(theme, &"DevAdTrack", &"Panel", _flat(Color(1, 1, 1, 0.1), 2))
	_panel(theme, &"DevAdFill", &"Panel", _flat(ACCENT, 2))
	_label_type(theme, &"DevMono", mono, 13, MUTED)
	_label_type(theme, &"DevKeycap", mono, 10, MUTED)
	var cap: StyleBoxFlat = _flat(Color(0, 0, 0, 0), 5, 5, 1, 5, 1)
	cap.draw_center = false
	cap.set_border_width_all(1)
	cap.border_color = Color(1, 1, 1, 0.14)
	theme.set_stylebox(&"normal", &"DevKeycap", cap)

	theme.set_type_variation(&"DevSlider", &"HSlider")
	var track: StyleBoxFlat = _flat(Color(1, 1, 1, 0.1), 2, 0, 2, 0, 2)
	var fill: StyleBoxFlat = _flat(ACCENT, 2, 0, 2, 0, 2)
	theme.set_stylebox(&"slider", &"DevSlider", track)
	theme.set_stylebox(&"grabber_area", &"DevSlider", fill)
	theme.set_stylebox(&"grabber_area_highlight", &"DevSlider", fill)
	theme.set_stylebox(&"focus", &"DevSlider", _empty())
	# Sized but invisible: Knob draws the real grabber
	var blank: ImageTexture = ImageTexture.create_from_image(
		Image.create_empty(int(Knob.GRABBER), int(Knob.GRABBER), false, Image.FORMAT_RGBA8))
	for icon: StringName in [&"grabber", &"grabber_highlight", &"grabber_disabled"]:
		theme.set_icon(icon, &"DevSlider", blank)

	theme.set_stylebox(&"panel", &"ScrollContainer", _empty())
	theme.set_stylebox(&"scroll", &"VScrollBar", _empty(4, 0, 0, 0))
	for state: Array in [[&"grabber", 0.14], [&"grabber_highlight", 0.22], [&"grabber_pressed", 0.3]]:
		theme.set_stylebox(state[0], &"VScrollBar", _flat(Color(1, 1, 1, state[1]), 2, 2, 0, 2, 0))
	return theme

func _font(weight: int, monospace: bool = false) -> SystemFont:
	var font: SystemFont = SystemFont.new()
	font.font_names = PackedStringArray(MONO if monospace else SANS)
	font.font_weight = weight
	font.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	font.hinting = TextServer.HINTING_LIGHT
	font.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	return font

func _flat(color: Color, radius: int, left: float = 0, top: float = 0, right: float = 0, bottom: float = 0) -> StyleBoxFlat:
	var box: StyleBoxFlat = StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(radius)
	box.anti_aliasing = true
	box.content_margin_left = left
	box.content_margin_top = top
	box.content_margin_right = right
	box.content_margin_bottom = bottom
	return box

func _empty(left: float = 0, top: float = 0, right: float = 0, bottom: float = 0) -> StyleBoxEmpty:
	var box: StyleBoxEmpty = StyleBoxEmpty.new()
	box.content_margin_left = left
	box.content_margin_top = top
	box.content_margin_right = right
	box.content_margin_bottom = bottom
	return box

## Focus outline, only seen when driving the menu with a keyboard or controller
func _ring(radius: int, expand: float = 0.0) -> StyleBoxFlat:
	var ring: StyleBoxFlat = _flat(Color(0, 0, 0, 0), radius)
	ring.draw_center = false
	ring.set_border_width_all(2)
	ring.border_color = ACCENT
	ring.set_expand_margin_all(expand)
	return ring

func _panel(theme: Theme, variation: StringName, base: StringName, box: StyleBox) -> void:
	theme.set_type_variation(variation, base)
	theme.set_stylebox(&"panel", variation, box)

func _button_type(theme: Theme, variation: StringName, normal: StyleBox, hover: StyleBox, pressed: StyleBox,
		focus: StyleBox, font: Font, font_size: int, ink: Color, active_ink: Color) -> void:
	theme.set_type_variation(variation, &"Button")
	for state: Array in [[&"normal", normal], [&"hover", hover], [&"pressed", pressed], [&"hover_pressed", pressed],
			[&"disabled", normal], [&"focus", focus]]:
		theme.set_stylebox(state[0], variation, state[1])
	theme.set_font(&"font", variation, font)
	theme.set_font_size(&"font_size", variation, font_size)
	theme.set_color(&"font_color", variation, ink)
	theme.set_color(&"font_focus_color", variation, active_ink)
	theme.set_color(&"font_hover_color", variation, active_ink)
	theme.set_color(&"font_pressed_color", variation, active_ink)
	theme.set_color(&"font_hover_pressed_color", variation, active_ink)

func _label_type(theme: Theme, variation: StringName, font: Font, font_size: int, ink: Color) -> void:
	theme.set_type_variation(variation, &"Label")
	theme.set_font(&"font", variation, font)
	theme.set_font_size(&"font_size", variation, font_size)
	theme.set_color(&"font_color", variation, ink)

#endregion
