extends Node

var failures: int = 0
var checks: int = 0

## Every file in licenses/ that must ship. Add one for each font, plugin, SDK or asset pack.
const LICENSE_FILES: Array[String] = [
	"GODOT_COPYRIGHT.txt",
	"AdMob-LICENSE.txt",
	"NotoSansSC-OFL.txt",
	"GodotxRevenueCat-LICENSE.txt",
	"RevenueCat-LICENSE.txt",
	"GodotPlayGameServices-LICENSE.txt",
	"PostHog-LICENSE.txt",
	"GodotApplePlugins-LICENSE.txt",
	"Kenney-Godot-SplashScreens-LICENSE.txt",
]

func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		push_error("FAIL: " + message)

func _ready() -> void:
	# Stop before test writes if the runner did not isolate user:// correctly.
	var expected: String = OS.get_environment("TEMPLATE_TEST_USER_DIR")
	if expected.is_empty() or OS.get_user_data_dir().simplify_path() != expected.simplify_path():
		push_error("FAIL: Tests require disposable user data: expected %s, got %s" % [expected, OS.get_user_data_dir()])
		get_tree().quit(1)
		return
	_run.call_deferred()

func _run() -> void:
	_test_license_files()
	check(not PostHog.enabled, "analytics default off")
	check(PostHog.distinct_id.is_empty(), "no identifier before consent")
	check(not FileAccess.file_exists(PostHog.USER_FILE_PATH), "no identifier on disk")
	check(not AdManager.age_verified, "fresh install requires age gate")
	check(not AdManager.is_development, "test ad bypass defaults off")
	_test_data_wipe()
	_test_analytics_child_guard()
	_test_cloud_config()
	_test_apple_services()
	await _test_analytics_requests()
	_test_reward_callbacks()
	await _test_dev_menu()
	await _test_audio()
	await _test_startup()
	await _test_navigation()
	print("Template smoke: %d checks, %d failures" % [checks, failures])
	get_tree().quit(1 if failures else 0)

func _test_data_wipe() -> void:
	var config: ConfigFile = ConfigFile.new()
	config.set_value("policies", "has_accepted_policies", true)
	config.set_value("analytics", "PostHog", true)
	config.set_value("progress", "level", 99)
	config.set_value("audio", "play_music", false)
	config.save(AdManager.config_path)
	AdManager._load_config_file()
	AdManager.has_ad_free = true
	AdManager.age_verified = true
	AdManager.is_child = true
	AdManager._wipe_config_preserving_purchase_and_age_gate()
	config.clear()
	config.load(AdManager.config_path)
	check(config.get_value("ads", "ad_free", false), "wipe preserves purchase")
	check(config.get_value("child_safety", "is_child", false), "wipe preserves child flag")
	check(config.get_value("child_safety", "age_verified", false), "wipe preserves age verification")
	for section: String in ["policies", "analytics", "progress", "audio"]:
		check(not config.has_section(section), "wipe removes " + section)
	AdManager.has_ad_free = false
	AdManager.age_verified = false
	AdManager.is_child = false
	AdManager._wipe_config_preserving_purchase_and_age_gate()
	check(not FileAccess.file_exists(AdManager.config_path), "empty wipe leaves no config")

func _test_analytics_child_guard() -> void:
	AdManager.is_child = true
	AdManager.age_verified = true
	PostHog.enable()
	PostHog.capture("must_not_send")
	check(not PostHog.enabled, "child cannot opt in")
	check(PostHog.distinct_id.is_empty(), "child gets no analytics identifier")
	check(PostHog.get_child_count() == 0, "child creates no analytics requests")
	AdManager.is_child = false
	AdManager.age_verified = false

func _test_reward_callbacks() -> void:
	var rewards: Array[int] = [0]
	AdManager._on_rewarded_earned = func() -> void: rewards[0] += 1
	AdManager._on_user_earned_reward(null)
	AdManager._on_user_earned_reward(null)
	check(rewards[0] == 1, "duplicate reward callbacks grant once")
	AdManager._rewarded_in_flight = true
	AdManager._on_rewarded_earned = func() -> void: rewards[0] += 1
	AdManager._destroy_rewarded_ad()
	AdManager._on_user_earned_reward(null)
	check(rewards[0] == 1, "dismissed ad leaves no pending reward")
	check(not AdManager._rewarded_in_flight, "dismissal unlocks next ad")

func _test_cloud_config() -> void:
	var config: ConfigFile = ConfigFile.new()
	config.set_value("child_safety", "is_child", true)
	config.set_value("analytics", "PostHog", false)
	config.set_value("ads", "ad_free", true)
	config.save(AdManager.config_path)
	var remote: ConfigFile = ConfigFile.new()
	remote.set_value("child_safety", "is_child", false)
	remote.set_value("analytics", "PostHog", true)
	remote.set_value("ads", "ad_free", false)
	remote.set_value("audio", "play_music", false)
	var snapshot: PlayGamesSnapshot = PlayGamesSnapshot.new({"content": remote.encode_to_text().to_utf8_buffer()})
	# No native plugin is needed to exercise the config merge.
	var services: Node = load("res://globals/google_play_services.gd").new()
	services._update_config_from_snapshot(snapshot)
	services.free()
	config.clear()
	config.load(AdManager.config_path)
	check(config.get_value("child_safety", "is_child", false), "cloud restore preserves local child flag")
	check(not config.get_value("analytics", "PostHog", true), "cloud restore preserves local consent")
	check(config.get_value("ads", "ad_free", false), "cloud restore preserves purchase")
	check(not AudioManager.play_music, "cloud restore applies audio preferences")
	DirAccess.remove_absolute(AdManager.config_path)

func _test_apple_services() -> void:
	for service: Node in [AppleStoreKit, AppleGameServices]:
		check(not is_instance_valid(service) or service.is_queued_for_deletion(), "Apple services leave non-iOS builds")
	check(not is_instance_valid(RevenueCat) or RevenueCat.is_queued_for_deletion(), "RevenueCat leaves non-mobile builds")
	check(not PlatformServices.can_restore_purchases(), "no restore control off mobile")
	var config: ConfigFile = ConfigFile.new()
	config.set_value("child_safety", "is_child", true)
	config.set_value("ads", "ad_free", true)
	config.save(AdManager.config_path)
	var services: Node = load("res://globals/apple_game_services.gd").new()
	services._update_config_from_cloud({"audio": {"play_music": false}, "ads": {"ad_free": false}, "child_safety": {"is_child": false}})
	services._update_config_from_cloud({"audio": "not a dictionary"})
	services.free()
	config.clear()
	config.load(AdManager.config_path)
	check(not config.get_value("audio", "play_music", true), "iCloud restore applies audio preferences")
	check(config.get_value("child_safety", "is_child", false), "iCloud restore preserves local child flag")
	check(config.get_value("ads", "ad_free", false), "iCloud restore preserves purchase")
	DirAccess.remove_absolute(AdManager.config_path)
	AudioManager._load_config_file()

	var game_services: GDScript = load("res://globals/apple_game_services.gd")
	check(is_equal_approx(game_services.incremented_percent(50.0, 1, 4), 75.0), "increment converts steps to percent")
	check(game_services.incremented_percent(90.0, 5, 10) == 100.0, "increment caps at complete")
	var saved_game: GDScript = GDScript.new()
	saved_game.source_code = "extends RefCounted\nvar modification_date: float\n"
	saved_game.reload()
	var saves: Array = []
	for date: float in [10.0, 30.0, 20.0]:
		var save: RefCounted = saved_game.new()
		save.modification_date = date
		saves.append(save)
	check(game_services.newest_saved_game(saves) == saves[1], "conflicts keep the newest save")

	var export_plugin: GDScript = load("res://addons/app_store_export/export_plugin.gd")
	check(export_plugin.plist_content("Ads & <you>") == "<key>NSUserTrackingUsageDescription</key><string>Ads &amp; &lt;you&gt;</string>\n", "plist escapes the tracking description")
	check(export_plugin.plist_content("").is_empty(), "empty tracking text adds no plist entry")

	AdManager.has_ad_free = true
	AdManager.revoke_ad_free()
	config.clear()
	config.load(AdManager.config_path)
	check(not AdManager.has_ad_free and not config.get_value("ads", "ad_free", true), "refund revokes and saves ad free")
	DirAccess.remove_absolute(AdManager.config_path)

	_test_revenue_cat()

	# Installed copies must load; a clone without them still passes the checks above
	if DirAccess.dir_exists_absolute("res://addons/GodotApplePluginsStoreKit"):
		for apple_class: StringName in [&"StoreKitManager", &"GameCenterManager", &"NSUbiquitousKeyValueStore"]:
			check(ClassDB.class_exists(apple_class), "GodotApplePlugins provides " + apple_class)

func _test_revenue_cat() -> void:
	var script: GDScript = load("res://globals/revenue_cat.gd")
	check(script.map_entitlements({0: "pro_pack", 1: "coins"}, {0: "pro"}) == {"pro": "pro_pack"}, "entitlements map to their products")
	check(script.as_array(["a"]) == ["a"] and script.as_array(null).is_empty(), "plugin lists read as arrays")

	var events: Array = []
	var on_granted: Callable = func(id: String) -> void: events.append(["granted", id])
	var on_cancelled: Callable = func(id: String) -> void: events.append(["cancelled", id])
	var on_pending: Callable = func(id: String) -> void: events.append(["pending", id])
	var on_failed: Callable = func(id: String) -> void: events.append(["failed", id])
	PlatformServices.purchase_granted.connect(on_granted)
	PlatformServices.purchase_cancelled.connect(on_cancelled)
	PlatformServices.purchase_pending.connect(on_pending)
	PlatformServices.purchase_failed.connect(on_failed)
	var store: Node = script.new()
	store.entitlement_products.assign({"pro": "pro_pack"})
	store._on_customer_info({"active_entitlements": 2, "active_ids": PackedStringArray(["pro", "unmapped"])})
	store._on_customer_info({"active_entitlements": 1, "active_ids": PackedStringArray(["pro"])})
	store._on_customer_info({"error": "offline"})
	store._on_customer_info({"active_entitlements": 0, "active_ids": PackedStringArray()})
	# An entitlement product waits for customer info; a consumable is granted on purchase
	store._on_purchase_result({"cancelled": false, "error": "", "product_id": "pro_pack"})
	store._on_purchase_result({"cancelled": false, "error": "", "product_id": "coins"})
	store._on_purchase_result({"cancelled": true, "error": "Purchase was cancelled.", "product_id": "coins"})
	store._on_purchase_result({"cancelled": false, "error": "The payment is pending.", "product_id": "coins"})
	store._on_purchase_result({"cancelled": false, "error": "not_found", "product_id": "coins"})
	store._on_products({"error": "", "products": [{"id": "coins", "price": "$0.99"}]})
	check(store.get_display_price("coins") == "$0.99" and store.get_display_price("pro_pack").is_empty(), "store prices are cached by product")
	store.free()
	for pair: Array in [[PlatformServices.purchase_granted, on_granted], [PlatformServices.purchase_cancelled, on_cancelled],
			[PlatformServices.purchase_pending, on_pending], [PlatformServices.purchase_failed, on_failed]]:
		(pair[0] as Signal).disconnect(pair[1])
	check(events == [["granted", "pro_pack"], ["granted", "coins"], ["cancelled", "coins"], ["pending", "coins"], ["failed", "coins"]],
		"RevenueCat grants each entitlement once and reports purchase outcomes")

func _test_analytics_requests() -> void:
	var request: HTTPRequest = HTTPRequest.new()
	PostHog.add_child(request)
	PostHog._http_request_completed(0, 200, [], "{}".to_utf8_buffer(), request)
	await get_tree().process_frame
	check(not is_instance_valid(request), "completed analytics request freed")
	request = HTTPRequest.new()
	PostHog.add_child(request)
	PostHog.disable()
	await get_tree().process_frame
	check(not is_instance_valid(request), "opting out clears pending requests")
	check(PostHog.consent_answered, "opting out records an answer")
	PostHog.consent_answered = false
	DirAccess.remove_absolute(AdManager.config_path)

func _test_audio() -> void:
	AudioManager.adjust_music_mute(false)
	await get_tree().create_timer(0.6).timeout
	check(AudioManager.music_stream_player.volume_db < -70.0, "music mutes")
	AudioManager.adjust_music_mute(true)
	await get_tree().create_timer(0.6).timeout
	check(AudioManager.music_stream_player.volume_db > -1.0, "music resumes on unmute")
	DirAccess.remove_absolute(AdManager.config_path)

func _test_startup() -> void:
	var splash_scene: PackedScene = load("res://menus/screens/splash_screen.tscn")
	var splash: Control = splash_scene.instantiate()
	add_child(splash)
	check(splash.age_gate_container.visible, "fresh startup shows age gate")
	splash.age_input.text = "121"
	splash._on_age_submit_pressed()
	check(splash.invalid_age_label.visible, "invalid age rejected")
	splash.queue_free()
	await get_tree().process_frame
	var config: ConfigFile = ConfigFile.new()
	config.set_value("policies", "has_accepted_policies", true)
	config.save(AdManager.config_path)
	AdManager.age_verified = true
	splash = splash_scene.instantiate()
	add_child(splash)
	await get_tree().process_frame
	check(splash.analytics_container.visible, "interrupted consent prompt returns next launch")
	splash.queue_free()
	await get_tree().process_frame
	AdManager.age_verified = false

func _test_navigation() -> void:
	# The harness is a Node rather than a Control, matching the startup edge case.
	ScreenSwitcher.current_screen = null
	ScreenSwitcher.switch_screen(ScreenSwitcher.SCREEN.MAIN_MENU)
	await get_tree().process_frame
	check(ScreenSwitcher.current_screen != null, "switcher handles non-Control boot scene")
	ScreenSwitcher.current_screen.free()
	var boot: Control = load("res://menus/screens/splash_screen.tscn").instantiate()
	get_tree().root.add_child(boot)
	get_tree().current_scene = boot
	ScreenSwitcher.current_screen = null
	ScreenSwitcher.switch_screen(ScreenSwitcher.SCREEN.MAIN_MENU)
	await get_tree().process_frame
	check(not is_instance_valid(boot), "real boot splash is replaced, not left behind")
	for screen: ScreenSwitcher.SCREEN in [ScreenSwitcher.SCREEN.SETTINGS,
		ScreenSwitcher.SCREEN.PRIVACY, ScreenSwitcher.SCREEN.ANALYTICS_CONSENT,
		ScreenSwitcher.SCREEN.DELETE_DATA_CONFIRMATION, ScreenSwitcher.SCREEN.CREDITS]:
		ScreenSwitcher.switch_screen(screen)
		await get_tree().process_frame
		check(ScreenSwitcher.current_screen != null, "menu screen loads: " + str(screen))
	ScreenSwitcher.go_back()
	await get_tree().process_frame
	check(ScreenSwitcher.current_screen_id == ScreenSwitcher.SCREEN.DELETE_DATA_CONFIRMATION, "back returns to caller")
	ScreenSwitcher.switch_screen(ScreenSwitcher.SCREEN.MAIN_MENU)
	await get_tree().process_frame
	check(ScreenSwitcher._history.is_empty(), "root clears history")
	ScreenSwitcher.switch_screen_transition(ScreenSwitcher.SCREEN.SETTINGS)
	ScreenSwitcher.switch_screen_transition(ScreenSwitcher.SCREEN.PRIVACY)
	await get_tree().create_timer(1.0).timeout
	check(ScreenSwitcher.current_screen_id == ScreenSwitcher.SCREEN.SETTINGS, "rapid taps do not stack transitions")
	check(not ScreenSwitcher._is_switching, "transition completes and unlocks navigation")

func _test_dev_menu() -> void:
	check(DevMenu.enabled, "dev menu is on in debug builds")
	check(not FileAccess.file_exists(DevMenu.SAVE_PATH), "no dev overrides on a fresh install")
	check(DevMenu.value(&"system.speed") == 1.0, "system commands register at startup")
	DevMenu.set_value(&"system.show_fps", true)
	DevMenu.set_value(&"system.show_safe_area", true)
	check(DevMenu._overlay.visible and DevMenu._overlay.show_fps, "FPS toggle shows the overlay")
	check(not DevMenu._badge.visible, "overlay toggles stay out of the override badge")
	await get_tree().process_frame
	await get_tree().process_frame
	check(DevMenu._overlay._frames[-1] > 0.0, "FPS overlay samples frame times")
	DevMenu.set_value(&"system.show_fps", false)
	DevMenu.set_value(&"system.show_safe_area", false)
	check(not DevMenu._overlay.visible, "overlay hides with every layer off")
	DevMenu.set_value(&"system.mute", true)
	check(AudioServer.is_bus_mute(0), "mute toggle silences the master bus")
	DevMenu.set_value(&"system.mute", false)
	check(not AudioServer.is_bus_mute(0), "unmuting restores the master bus")
	var applied: Array = []
	DevMenu.toggle(&"test.pro", "Pro").in_section("Store").on_change(func(on: bool) -> void: applied.append(on))
	check(not DevMenu.is_on(&"test.pro") and applied.is_empty(), "a default toggle applies nothing")
	DevMenu.set_value(&"test.pro", true)
	check(DevMenu.is_on(&"test.pro") and applied == [true], "set_value runs the change callback")
	check(not FileAccess.file_exists(AdManager.config_path), "overrides stay out of the player's save")
	DevMenu.remove(&"test.pro")
	DevMenu._store = null
	DevMenu.toggle(&"test.pro", "Pro").on_change(func(on: bool) -> void: applied.append(on))
	check(DevMenu.is_on(&"test.pro") and applied == [true, true], "a saved override reapplies on registration")
	DevMenu.toggle(&"test.session", "Session", false).session_only()
	DevMenu.set_value(&"test.session", true)
	DevMenu._store = null
	check(not DevMenu._saved().has_section_key("values", "test.session"), "session-only values are not saved")

	DevMenu.choice(&"test.mode", "Mode", [&"easy", [&"hard", "Hard"]], &"easy")
	DevMenu.set_value(&"test.mode", "not an option")
	check(DevMenu.value(&"test.mode") == &"easy", "choices reject unknown values")
	DevMenu.slider(&"test.gold", "Gold", 0.0, 100.0, 5.0, 10.0)
	DevMenu.set_value(&"test.gold", 512.0)
	check(DevMenu.value(&"test.gold") == 100.0, "sliders clamp")
	check(DevMenu.value(&"test.missing", 7) == 7, "unregistered ids return the fallback")

	var scoped: Node = Node.new()
	add_child(scoped)
	var runs: Array[int] = [0]
	DevMenu.action("Grant", func() -> void: runs[0] += 1).owned_by(scoped).hotkey(KEY_F9)
	var key: InputEventKey = InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_F9
	DevMenu._input(key)
	check(runs[0] == 1, "hotkeys run actions")
	scoped.queue_free()
	await get_tree().process_frame
	check(DevMenu.value(&"action/Grant", null) == null and not DevMenu._hotkeys.has(KEY_F9), "owned commands leave with their node")
	key.keycode = KEY_F2
	DevMenu._input(key)
	check(is_equal_approx(Engine.time_scale, 2.0), "speed hotkey steps to the next option")

	DevMenu.open()
	check(DevMenu.is_open and get_tree().paused, "opening pauses the game")
	check(DevMenu._list.get_child_count() >= 2, "menu lists each section")
	check(DevMenu._badge.visible == false, "badge hides while the menu is open")
	DevMenu.close()
	check(not DevMenu.is_open and not get_tree().paused, "closing restores the pause state")
	check(DevMenu._badge.visible and DevMenu._badge.text.contains("Pro"), "badge names active overrides")

	await _test_dev_menu_hooks()

	DevMenu.reset_all()
	check(not DevMenu.is_on(&"test.pro") and is_equal_approx(Engine.time_scale, 1.0), "reset restores defaults")
	check(not FileAccess.file_exists(DevMenu.SAVE_PATH), "reset clears saved overrides")
	for id: StringName in [&"test.pro", &"test.session", &"test.mode", &"test.gold"]:
		DevMenu.remove(id)
	check(not DevMenu._badge.visible, "badge hides with no overrides")

func _test_dev_menu_hooks() -> void:
	DevMenu.set_value(DevMenu.CLOCK_ID, 26.0)
	check(absf(DevMenu.unix_time() - Time.get_unix_time_from_system() - 26.0 * 3600.0) < 2.0, "clock offset moves game time")
	check(DevMenu._format_offset(26.0) == "+1d 2h" and DevMenu._format_offset(-3.0) == "−3h", "clock offset reads as days and hours")
	DevMenu.set_value(DevMenu.CLOCK_ID, 0.0)

	check(not DevMenu.simulates_purchases(), "purchases use the real store by default")
	var outcomes: Array = []
	PlatformServices.purchase_granted.connect(func(id: String) -> void: outcomes.append(["granted", id]))
	PlatformServices.purchase_cancelled.connect(func(id: String) -> void: outcomes.append(["cancelled", id]))
	DevMenu.set_value(DevMenu.PURCHASES_ID, &"succeed")
	await DevMenu.simulate_purchase("test_item")
	DevMenu.set_value(DevMenu.PURCHASES_ID, &"cancel")
	await DevMenu.simulate_purchase("test_item")
	check(outcomes == [["granted", "test_item"], ["cancelled", "test_item"]], "simulated purchases report each outcome")
	DevMenu.set_value(DevMenu.PURCHASES_ID, &"real")

	var rewards: Array[int] = [0]
	var unavailable: Array[int] = [0]
	var earn: Callable = func() -> void: rewards[0] += 1
	AdManager.rewarded_ad_unavailable.connect(func() -> void: unavailable[0] += 1)
	DevMenu.set_value(DevMenu.ADS_ID, &"unavailable")
	AdManager.call("show_rewarded_ad", 0, earn)
	check(unavailable[0] == 1 and rewards[0] == 0, "simulated no-fill reports the ad unavailable")
	DevMenu.set_value(DevMenu.ADS_ID, &"fake")
	AdManager.call("show_rewarded_ad", 0, earn)
	check(DevMenu._fake_ad != null and get_tree().paused, "fake ad covers and pauses the game")
	(DevMenu._fake_ad.find_children("*", "Button", true, false)[0] as Button).pressed.emit()
	check(DevMenu._fake_ad == null and not get_tree().paused and rewards[0] == 0, "closing a fake ad early grants nothing")
	AdManager.call("show_rewarded_ad", 0, earn)
	# Real seconds: the speed check above leaves the game at 2x
	await get_tree().create_timer(DevMenu.FAKE_AD_SECONDS + 1.0, true, false, true).timeout
	check(rewards[0] == 1 and DevMenu._fake_ad == null, "watching a fake ad to the end grants the reward")
	DevMenu.set_value(DevMenu.ADS_ID, &"real")

	DevMenu.set_value(&"system.age_group", &"child")
	await get_tree().process_frame
	check(AdManager.is_child, "age override makes the session a child's")
	AdManager._save_config_file()
	var config: ConfigFile = ConfigFile.new()
	config.load(AdManager.config_path)
	check(not config.get_value("child_safety", "is_child", true), "age override never reaches the save")
	DevMenu.set_value(&"system.age_group", &"saved")
	await get_tree().process_frame
	check(not AdManager.is_child, "clearing the override restores the saved answer")
	DirAccess.remove_absolute(AdManager.config_path)

	PostHog.capture("dev_menu_check", {"level": 3})
	var latest: Array = DevMenu._commands[DevMenu.EVENTS_ID].lines[0]
	check((latest[0] as String).contains("dev_menu_check") and latest[1], "analytics log lists unsent events, dimmed")

## Third-party notices ship as text files in the build, so each must exist and be exported.
## Add a file to licenses/ and to this list for every font, plugin, SDK or asset pack you add.
func _test_license_files() -> void:
	var files: PackedStringArray = DirAccess.get_files_at("res://licenses")
	for name: String in LICENSE_FILES:
		check(files.has(name) and not FileAccess.get_file_as_string("res://licenses/" + name).is_empty(), "licenses/%s ships" % name)
	var presets := ConfigFile.new()
	presets.load("res://export_presets.cfg")
	for section: String in presets.get_sections():
		if section.ends_with(".options") or not presets.has_section_key(section, "include_filter"):
			continue
		check(String(presets.get_value(section, "include_filter")).contains("licenses/*.txt"),
			"%s export includes the licenses folder" % presets.get_value(section, "name"))
	var copyright: String = FileAccess.get_file_as_string("res://licenses/GODOT_COPYRIGHT.txt")
	check(copyright == load("res://utils/godot_copyright.gd").text(),
		"GODOT_COPYRIGHT.txt matches this Godot; rerun utils/godot_copyright.gd")
