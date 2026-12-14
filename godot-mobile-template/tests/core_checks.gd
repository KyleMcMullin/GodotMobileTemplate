extends Node

## Checks for the pieces every template shares: SaveManager, SafeFile and Localization.
## Kept identical across templates, so a fix here is copied as-is.

var failures: int = 0
var checks: int = 0

func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		push_error("FAIL: " + message)

func _ready() -> void:
	var expected: String = OS.get_environment("TEMPLATE_TEST_USER_DIR")
	if expected.is_empty() or OS.get_user_data_dir().simplify_path() != expected.simplify_path():
		push_error("FAIL: Tests require disposable user data: expected %s, got %s" % [expected, OS.get_user_data_dir()])
		get_tree().quit(1)
		return
	_run.call_deferred()

func _run() -> void:
	_test_safe_file()
	_test_save_round_trip()
	_test_slots_and_meta()
	_test_damaged_save_falls_back()
	_test_newer_save_refused()
	_test_profile_and_reset()
	_test_capture_properties()
	_test_localization()
	SaveManager.delete_all()
	print("Core checks: %d checks, %d failures" % [checks, failures])
	get_tree().quit(1 if failures else 0)

class Saveable extends Node:
	var coins: int = 0
	var position_saved: Vector2 = Vector2.ZERO
	var tags: Array[StringName] = []
	var _private_cache: int = 7

	func get_save_data() -> Dictionary:
		return SaveManager.capture_properties(self)

	func load_save_data(data: Dictionary) -> void:
		coins = 0
		position_saved = Vector2.ZERO
		tags.clear()
		SaveManager.restore_properties(self, data)

func _make_saveable(node_name: String, profile: bool = false) -> Saveable:
	var node: Saveable = Saveable.new()
	node.name = node_name
	add_child(node)
	SaveManager.register(node, profile)
	return node

func _test_safe_file() -> void:
	var path: String = "user://safe_file_test.txt"
	check(SafeFile.write_text(path, "one") == OK, "safe write succeeds")
	check(SafeFile.write_text(path, "two") == OK, "safe overwrite succeeds")
	check(FileAccess.get_file_as_string(path) == "two", "overwrite lands")
	check(FileAccess.get_file_as_string(path + SafeFile.BACKUP_SUFFIX) == "one", "previous copy kept as backup")
	check(not FileAccess.file_exists(path + SafeFile.TEMP_SUFFIX), "no temp file left behind")
	SafeFile.remove(path)
	check(not SafeFile.exists(path), "remove deletes every copy")

func _test_save_round_trip() -> void:
	SaveManager.delete_all()
	var node: Saveable = _make_saveable("RoundTrip")
	SaveManager.new_game()
	check(SaveManager.has_save(), "new game writes its save at once")
	node.coins = 42
	node.position_saved = Vector2(3.5, -1)
	node.tags.assign([&"met_guide", &"opened_gate"])
	check(SaveManager.save_game() == OK, "save succeeds")
	node.coins = 0
	node.tags.clear()
	check(SaveManager.load_game() == OK, "load succeeds")
	check(node.coins == 42 and typeof(node.coins) == TYPE_INT, "ints come back as ints")
	check(node.position_saved == Vector2(3.5, -1), "Vector2 survives a save")
	check(node.tags == [&"met_guide", &"opened_gate"], "typed arrays refill in place")
	SaveManager.new_game()
	check(node.coins == 0, "new game resets registered nodes")
	node.queue_free()

func _test_slots_and_meta() -> void:
	SaveManager.delete_all()
	var node: Saveable = _make_saveable("Slots")
	SaveManager.new_game("1")
	node.coins = 1
	SaveManager.save_game("1", {"label": "Chapter 1"})
	SaveManager.new_game("2")
	node.coins = 2
	SaveManager.save_game("2", {"label": "Chapter 2"})
	var saves: Array[Dictionary] = SaveManager.list_saves()
	check(saves.size() == 2, "two slots listed, got %d" % saves.size())
	check(SaveManager.read_meta("1").get("label") == "Chapter 1", "meta reads back without loading")
	check(saves[0].has("saved_at") and saves[0].has("play_time"), "meta carries time stamps")
	SaveManager.load_game("1")
	check(node.coins == 1 and SaveManager.current_slot == "1", "loading a slot switches to it")
	SaveManager.autosave_slot = SaveManager.AUTOSAVE_SLOT
	node.coins = 5
	SaveManager.autosave()
	SaveManager.autosave_slot = ""
	check(SaveManager.has_save(SaveManager.AUTOSAVE_SLOT), "autosave goes to the autosave slot")
	SaveManager.load_game("1")
	check(node.coins == 1, "autosaving never overwrote the loaded slot")
	check(SaveManager.latest_slot() == SaveManager.AUTOSAVE_SLOT, "latest slot is the newest write")
	SaveManager.delete_save("2")
	check(not SaveManager.has_save("2"), "delete removes a slot")
	SaveManager.end_game()
	check(not SaveManager.is_in_game(), "end_game leaves the game")
	node.queue_free()

func _test_damaged_save_falls_back() -> void:
	SaveManager.delete_all()
	var node: Saveable = _make_saveable("Damaged")
	SaveManager.new_game()
	node.coins = 10
	SaveManager.save_game()
	node.coins = 11
	SaveManager.save_game()
	var path: String = SaveManager._path(SaveManager.DEFAULT_SLOT)
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string("{ not json")
	file.close()
	check(SaveManager.load_game() == OK, "a damaged save loads from its backup")
	check(node.coins == 10, "backup holds the previous save")
	node.queue_free()

func _test_newer_save_refused() -> void:
	SaveManager.delete_all()
	var future: Dictionary = {"format": SaveManager.FORMAT, "version": SaveManager.SAVE_VERSION + 1, "meta": {}, "data": JSON.from_native({})}
	SafeFile.write_text(SaveManager._path("future"), JSON.stringify(future))
	check(SaveManager.load_game("future") == ERR_FILE_UNRECOGNIZED, "a save from a newer build is refused")
	SaveManager.delete_save("future")

func _test_profile_and_reset() -> void:
	SaveManager.delete_all()
	var profile: Saveable = _make_saveable("Profile", true)
	profile.coins = 3
	SaveManager.mark_profile_dirty()
	check(SaveManager.save_profile() == OK, "profile saves")
	SaveManager._profile_cache = SaveManager._read_data(SaveManager._path(SaveManager.PROFILE_NAME))
	profile.coins = 0
	SaveManager.unregister(profile)
	SaveManager.register(profile, true)
	check(profile.coins == 3, "profile data reaches a node as it registers")
	check(SaveManager.list_saves().is_empty(), "the profile is not a slot")
	SaveManager.delete_all()
	check(profile.coins == 0, "delete_all resets profile nodes")
	check(not SafeFile.exists(SaveManager._path(SaveManager.PROFILE_NAME)), "delete_all removes the profile")
	profile.queue_free()

func _test_capture_properties() -> void:
	var node: Saveable = Saveable.new()
	node.coins = 9
	var data: Dictionary = SaveManager.capture_properties(node, [&"tags"])
	check(data.get("coins") == 9, "script variables captured")
	check(not data.has("tags"), "excluded names skipped")
	check(not data.has("_private_cache"), "underscore names skipped")
	node.free()

func _test_localization() -> void:
	var locales: PackedStringArray = Localization.available_locales()
	check(locales[0] == Localization.SOURCE_LOCALE, "source language listed first")
	check(locales.size() > 1, "at least one translation is loaded")
	if locales.size() > 1:
		var other: String = locales[1]
		Localization.set_locale(other)
		check(TranslationServer.get_locale() == other, "picking a language applies it")
		check(tr("Settings") != "Settings", "%s translates the template's text" % other)
		var config: ConfigFile = ConfigFile.new()
		config.load(Localization.CONFIG_PATH)
		check(config.get_value("locale", "language", "") == other, "the choice is remembered")
	Localization.set_locale("")
	check(Localization.preferred.is_empty(), "system default can be restored")
	check(Localization.closest_available("es_MX") == ("es" if locales.has("es") else ""), "regional variants match their language")
	check(Localization.closest_available("xx").is_empty(), "unknown languages match nothing")
	Localization.set_store_locale(Localization.SOURCE_LOCALE)
	check(TranslationServer.get_locale() == Localization.SOURCE_LOCALE, "store language beats the system's")
	Localization.set_store_locale("")
