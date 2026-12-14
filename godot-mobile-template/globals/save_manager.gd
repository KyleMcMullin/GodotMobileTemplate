extends Node

## Game progress, kept apart from settings ([code]user_config.cfg[/code]) so wiping a save
## never resets volume or language, and changing a setting never touches progress.
##
## Nodes own their own data and register here; SaveManager gathers it into files:
## [br]- [b]Slot data[/b]: one file per slot ([code]user://saves/<slot>.save[/code]). New
## Game, Continue and Load swap all of it at once. A one-save game only ever uses
## [constant DEFAULT_SLOT]; a slot-based game passes its own names ("1", "2", "auto").
## [br]- [b]Profile data[/b]: one file shared by every slot, for things that outlive a
## playthrough: unlocks, read text, lifetime stats, achievement progress.
##
## A saveable node implements both of these, then calls [method register] in [code]_ready()[/code]:
## [codeblock]
## func get_save_data() -> Dictionary:
##     return {"coins": coins}
##
## func load_save_data(data: Dictionary) -> void:  # {} means start fresh
##     coins = data.get("coins", 0)
## [/codeblock]
## [method capture_properties] and [method restore_properties] save every script variable
## for nodes that would rather not list them. Values keep their types (ints, Vector2,
## Color, nested arrays and dictionaries), but never objects or resources: save paths or
## ids instead.

## Emitted after [param slot] is written
signal saved(slot: String)
## Emitted after [param slot] is loaded and every registered node has its data
signal loaded(slot: String)
## Emitted after [param slot] is deleted
signal deleted(slot: String)
signal profile_saved
## Emitted when a write fails, e.g. a full disk
signal save_failed(slot: String, error: Error)

const SAVE_DIR: String = "user://saves"
const EXTENSION: String = ".save"
const THUMBNAIL_EXTENSION: String = ".png"
## File name of the profile, which is not a slot and never appears in [method list_saves]
const PROFILE_NAME: String = "profile"
## Bump when saved data changes shape, then teach [method _migrate] the old shape
const SAVE_VERSION: int = 1
## The file layout itself, owned by SaveManager
const FORMAT: int = 1

const DEFAULT_SLOT: String = "main"
const AUTOSAVE_SLOT: String = "auto"
const QUICKSAVE_SLOT: String = "quick"
## Seconds between autosaves while a game has unsaved changes. 0 saves only on pause and quit.
const AUTOSAVE_INTERVAL: float = 30.0

## Slot the running game came from, or empty in menus. Autosaves write here unless
## [member autosave_slot] says otherwise.
var current_slot: String = ""
## Where autosaves go. Empty means [member current_slot]; a visual novel sets
## [constant AUTOSAVE_SLOT] so autosaving never overwrites a slot the player chose.
var autosave_slot: String = ""
## Whether autosaves run at all. Turn off for games that only save at checkpoints.
var autosave_enabled: bool = true
## Seconds played in the current slot, saved with it. Stops while the tree is paused.
var play_time: float = 0.0
## Returns a Dictionary merged into every save's meta, autosaves included, so save lists
## can always show where the player was: [code]func() -> Dictionary: return {"label": area_name}[/code]
var meta_provider: Callable = Callable()

## Last known data per save key for the current slot, including nodes that have left the
## tree, so a level's state survives until the next save even after leaving the level
var _slot_cache: Dictionary = {}
var _profile_cache: Dictionary = {}
var _registered: Dictionary = {} # save key -> node, slot data
var _registered_profile: Dictionary = {} # save key -> node, profile data
var _dirty: bool = false
var _profile_dirty: bool = false
var _since_autosave: float = 0.0

func _enter_tree() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	DirAccess.make_dir_recursive_absolute(SAVE_DIR)
	_profile_cache = _read_data(_path(PROFILE_NAME))

func _ready() -> void:
	# Mobile templates wipe everything from Settings > Privacy; storeless ones have no AdManager
	var ad_manager: Node = get_node_or_null("/root/AdManager")
	if ad_manager and ad_manager.has_signal("user_data_deleting"):
		ad_manager.connect("user_data_deleting", delete_all)

func _process(delta: float) -> void:
	if not is_in_game():
		return
	play_time += delta
	if autosave_enabled and AUTOSAVE_INTERVAL > 0.0 and _dirty:
		_since_autosave += delta
		if _since_autosave >= AUTOSAVE_INTERVAL:
			autosave()

func _notification(what: int) -> void:
	# Phones kill paused apps without warning, so pausing is the last safe moment
	if what in [NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_CLOSE_REQUEST]:
		if autosave_enabled and is_in_game():
			autosave()
		if _profile_dirty:
			save_profile()

# --- Registration ---

## Adds [param node] to what gets saved, then hands it its saved data straight away (or
## [code]{}[/code] if there is none). [param profile] picks profile data over slot data.
## The key defaults to the node's path, which is stable for autoloads and scene-placed
## nodes; pass [param key] for nodes created at runtime.
func register(node: Node, profile: bool = false, key: String = "") -> void:
	if key.is_empty():
		key = String(node.get_path())
	var registry: Dictionary = _registered_profile if profile else _registered
	registry[key] = node
	if not node.tree_exiting.is_connected(_on_registered_exiting):
		node.tree_exiting.connect(_on_registered_exiting.bind(node))
	var cache: Dictionary = _profile_cache if profile else _slot_cache
	node.load_save_data(cache.get(key, {}))

func unregister(node: Node) -> void:
	for registry: Dictionary in [_registered, _registered_profile]:
		var key: Variant = registry.find_key(node)
		if key != null:
			registry.erase(key)
	if node.tree_exiting.is_connected(_on_registered_exiting):
		node.tree_exiting.disconnect(_on_registered_exiting)

## Call after slot data changes, so the next autosave writes it
func mark_dirty() -> void:
	_dirty = true

## Call after profile data changes; it's written on the next save, pause or quit
func mark_profile_dirty() -> void:
	_profile_dirty = true

# --- Playing ---

func is_in_game() -> bool:
	return not current_slot.is_empty()

## Starts over in [param slot], resetting every registered node, and writes the empty save
## at once so Continue never resumes the playthrough this replaced
func new_game(slot: String = DEFAULT_SLOT) -> void:
	current_slot = slot
	play_time = 0.0
	_slot_cache.clear()
	for node: Node in _registered.values():
		node.load_save_data({})
	save_game(slot)

## Loads the most recently written slot. False if there is no save to continue.
func continue_game() -> bool:
	var latest: String = latest_slot()
	return not latest.is_empty() and load_game(latest) == OK

## Loads [param slot] into every registered node
func load_game(slot: String = DEFAULT_SLOT) -> Error:
	var file: Dictionary = _read_file(_path(slot))
	if file.is_empty():
		return ERR_FILE_NOT_FOUND
	var version: int = file.get("version", 0)
	if version > SAVE_VERSION:
		# Written by a newer build; loading would silently drop what this one can't read
		push_warning("Save %s is from a newer version (%d > %d)" % [slot, version, SAVE_VERSION])
		return ERR_FILE_UNRECOGNIZED
	var data: Dictionary = file.get("data", {})
	if version < SAVE_VERSION:
		data = _migrate(data, version)
	_slot_cache = data
	current_slot = slot
	play_time = float(file.get("meta", {}).get("play_time", 0.0))
	_dirty = false
	_since_autosave = 0.0
	for key: String in _registered:
		_registered[key].load_save_data(_slot_cache.get(key, {}))
	loaded.emit(slot)
	return OK

## Writes the current game to [param slot]. [param meta] is shown in save lists (a chapter
## name, a level) and read back by [method read_meta]; [param thumbnail] is stored next to
## the save, see [method capture_thumbnail].
func save_game(slot: String = current_slot, meta: Dictionary = {}, thumbnail: Image = null) -> Error:
	if slot.is_empty():
		push_warning("save_game: no slot given and no game in progress")
		return ERR_UNCONFIGURED
	for key: String in _registered:
		_slot_cache[key] = _registered[key].get_save_data()
	var file_meta: Dictionary = meta_provider.call() if meta_provider.is_valid() else {}
	file_meta.merge(meta, true)
	file_meta["saved_at"] = Time.get_unix_time_from_system()
	file_meta["play_time"] = play_time
	file_meta["game_version"] = ProjectSettings.get_setting("application/config/version", "")
	var error: Error = _write_file(_path(slot), file_meta, _slot_cache)
	if error != OK:
		save_failed.emit(slot, error)
		return error
	if thumbnail:
		thumbnail.save_png(_thumbnail_path(slot))
	if slot == current_slot or slot == _autosave_target():
		_dirty = false
		_since_autosave = 0.0
	if _profile_dirty:
		save_profile()
	saved.emit(slot)
	return OK

## Saves to the autosave destination, if a game is running
func autosave(meta: Dictionary = {}) -> Error:
	if not is_in_game():
		return ERR_UNCONFIGURED
	return save_game(_autosave_target(), meta)

## Saves and leaves the game, e.g. when quitting to the main menu
func end_game() -> void:
	if is_in_game() and autosave_enabled:
		autosave()
	if _profile_dirty:
		save_profile()
	current_slot = ""
	_slot_cache.clear()

func save_profile() -> Error:
	for key: String in _registered_profile:
		_profile_cache[key] = _registered_profile[key].get_save_data()
	var error: Error = _write_file(_path(PROFILE_NAME), {"saved_at": Time.get_unix_time_from_system()}, _profile_cache)
	if error != OK:
		save_failed.emit(PROFILE_NAME, error)
		return error
	_profile_dirty = false
	profile_saved.emit()
	return OK

# --- Slots ---

func has_save(slot: String = DEFAULT_SLOT) -> bool:
	return SafeFile.exists(_path(slot))

## Whether any slot holds a save, e.g. to enable a Continue button
func has_any_save() -> bool:
	return not list_saves().is_empty()

## The slot written most recently, or empty
func latest_slot() -> String:
	var saves: Array[Dictionary] = list_saves()
	return "" if saves.is_empty() else saves[0]["slot"]

## Every slot's metadata, newest first. Each entry holds "slot", "saved_at" (unix
## seconds), "play_time" (seconds), "game_version", plus the meta passed to [method save_game].
func list_saves() -> Array[Dictionary]:
	var saves: Array[Dictionary] = []
	for file_name: String in DirAccess.get_files_at(SAVE_DIR):
		var slot: String = _slot_from_file_name(file_name)
		if slot.is_empty() or slot == PROFILE_NAME:
			continue
		var meta: Dictionary = read_meta(slot)
		if not meta.is_empty():
			saves.append(meta)
	saves.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.get("saved_at", 0.0) > b.get("saved_at", 0.0))
	return saves

## [param slot]'s metadata (see [method list_saves]) without loading it, or empty
func read_meta(slot: String) -> Dictionary:
	var file: Dictionary = _read_file(_path(slot))
	if file.is_empty():
		return {}
	var meta: Dictionary = file.get("meta", {}).duplicate()
	meta["slot"] = slot
	return meta

## [param slot]'s thumbnail, or null
func load_thumbnail(slot: String) -> Texture2D:
	var path: String = _thumbnail_path(slot)
	if not FileAccess.file_exists(path):
		return null
	var image: Image = Image.load_from_file(path)
	return ImageTexture.create_from_image(image) if image else null

## A screenshot of the game, [param width] pixels wide, for [method save_game]. Take it
## before opening a pause or save menu so the menu isn't in the picture. Null headless.
func capture_thumbnail(width: int = 320) -> Image:
	# The headless renderer has no viewport pixels and logs an error when asked for them
	if DisplayServer.get_name() == "headless":
		return null
	var texture: ViewportTexture = get_viewport().get_texture()
	var image: Image = texture.get_image() if texture else null
	if image == null or image.is_empty():
		return null
	var height: int = maxi(1, roundi(width * float(image.get_height()) / image.get_width()))
	image.resize(width, height, Image.INTERPOLATE_BILINEAR)
	return image

func delete_save(slot: String) -> void:
	SafeFile.remove(_path(slot))
	if FileAccess.file_exists(_thumbnail_path(slot)):
		DirAccess.remove_absolute(_thumbnail_path(slot))
	if slot == current_slot:
		current_slot = ""
	deleted.emit(slot)

## Deletes every slot and the profile, and resets registered nodes. Settings are untouched.
func delete_all() -> void:
	# Every file in the folder, not just slots that parse, so damaged saves go too
	for file_name: String in DirAccess.get_files_at(SAVE_DIR):
		DirAccess.remove_absolute(SAVE_DIR.path_join(file_name))
		var slot: String = _slot_from_file_name(file_name)
		if not slot.is_empty() and slot != PROFILE_NAME:
			deleted.emit(slot)
	current_slot = ""
	play_time = 0.0
	_slot_cache.clear()
	_profile_cache.clear()
	_dirty = false
	_profile_dirty = false
	for node: Node in _registered.values():
		node.load_save_data({})
	for node: Node in _registered_profile.values():
		node.load_save_data({})

# --- Helpers for saveable nodes ---

## Every script variable of [param object] except [param exclude], for get_save_data().
## Variables whose names start with an underscore are skipped as private.
static func capture_properties(object: Object, exclude: Array[StringName] = []) -> Dictionary:
	var data: Dictionary = {}
	for property: Dictionary in object.get_property_list():
		var property_name: StringName = property["name"]
		if not property["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE:
			continue
		if exclude.has(property_name) or String(property_name).begins_with("_"):
			continue
		var value: Variant = object.get(property_name)
		if typeof(value) == TYPE_OBJECT:
			continue
		data[property_name] = value.duplicate(true) if value is Array or value is Dictionary else value
	return data

## Sets back what [method capture_properties] saved. Variables missing from [param data]
## (new since the save) keep their current value, so call this on a freshly reset object.
## Typed arrays and dictionaries are refilled in place to keep their element types.
static func restore_properties(object: Object, data: Dictionary) -> void:
	for property_name: Variant in data:
		if not property_name in object:
			continue
		var current: Variant = object.get(property_name)
		var value: Variant = data[property_name]
		if current is Array and value is Array:
			(current as Array).assign(value)
		elif current is Dictionary and value is Dictionary:
			(current as Dictionary).assign(value)
		else:
			object.set(property_name, value)

# --- Files ---

## Upgrades [param data] written by save version [param from_version]. Add a step for each
## bump of [constant SAVE_VERSION], oldest first:
## [codeblock]
## if from_version < 2:
##     data["/root/GameState"]["gems"] = data["/root/GameState"].get("coins", 0) / 10
## [/codeblock]
func _migrate(data: Dictionary, _from_version: int) -> Dictionary:
	return data

func _autosave_target() -> String:
	return autosave_slot if not autosave_slot.is_empty() else current_slot

func _path(slot: String) -> String:
	return SAVE_DIR.path_join(slot.validate_filename() + EXTENSION)

func _thumbnail_path(slot: String) -> String:
	return SAVE_DIR.path_join(slot.validate_filename() + THUMBNAIL_EXTENSION)

func _slot_from_file_name(file_name: String) -> String:
	return file_name.trim_suffix(EXTENSION) if file_name.ends_with(EXTENSION) else ""

func _write_file(path: String, meta: Dictionary, data: Dictionary) -> Error:
	# Meta stays plain JSON so save lists stay cheap to read and easy to inspect. Data goes
	# through from_native, which keeps Godot types exact and never decodes objects on load.
	var file: Dictionary = {"format": FORMAT, "version": SAVE_VERSION, "meta": meta, "data": JSON.from_native(data)}
	return SafeFile.write_text(path, JSON.stringify(file, "\t"))

## The parsed file with "data" decoded, or empty. Falls back to the backup copy when the
## main file is damaged.
func _read_file(path: String) -> Dictionary:
	for candidate: String in SafeFile.candidates(path):
		# A JSON instance reports damage quietly; JSON.parse_string would log an error
		var json: JSON = JSON.new()
		if json.parse(FileAccess.get_file_as_string(candidate)) != OK:
			continue
		var parsed: Variant = json.data
		if not parsed is Dictionary or not parsed.has("data"):
			continue
		var data: Variant = JSON.to_native(parsed["data"])
		if not data is Dictionary:
			continue
		parsed["data"] = data
		if not parsed.get("meta") is Dictionary:
			parsed["meta"] = {}
		parsed["version"] = int(parsed.get("version", 0))
		return parsed
	return {}

func _read_data(path: String) -> Dictionary:
	return _read_file(path).get("data", {})

func _on_registered_exiting(node: Node) -> void:
	# Remember what it had, so leaving a level doesn't lose it before the next save
	var key: Variant = _registered_profile.find_key(node)
	if key != null:
		_profile_cache[key] = node.get_save_data()
		_registered_profile.erase(key)
	key = _registered.find_key(node)
	if key != null:
		if is_in_game():
			_slot_cache[key] = node.get_save_data()
		_registered.erase(key)
	node.tree_exiting.disconnect(_on_registered_exiting)
