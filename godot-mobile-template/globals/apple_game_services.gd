extends Node

## Game Center (sign-in, achievements, leaderboards, saved games) plus iCloud key-value
## sync of preferences, through GodotApplePlugins. The iOS counterpart of
## GooglePlayServices. Classes are looked up at runtime, so this compiles where the addon
## isn't present.

signal game_center_authenticated()
## Emitted for each Game Center saved game in [constant cloud_paths] once its data loads.
## Connect it to wherever that data is used.
signal saved_game_loaded(saved_game_name: String, data: PackedByteArray)

const ACHIEVEMENT_IDS: Dictionary = {} # example: PlatformServices.ACHIEVEMENT.100_PERCENT: "ACHIEVEMENT_ID_FROM_APP_STORE_CONNECT"
## Game Center tracks progress as a percentage, so incremental achievements need their
## total step count to turn increments into progress
const ACHIEVEMENT_STEPS: Dictionary = {} # example: PlatformServices.ACHIEVEMENT.WIN_100_GAMES: 100
const LEADERBOARD_IDS: Dictionary = {} # example: PlatformServices.LEADERBOARD.FASTEST_LEVEL: "LEADERBOARD_ID_FROM_APP_STORE_CONNECT"

## Game Center saved-game names for game data. Preferences sync through iCloud key-value
## storage instead, which needs no Game Center sign-in.
const cloud_paths: Dictionary = {} # Example: LEVELS_COMPLETED: "completed_levels"

## iCloud key-value key holding the synced preferences
const CLOUD_CONFIG_KEY: String = "user_config"
## NSUbiquitousKeyValueStore.ChangeReason values
const CLOUD_SERVER_CHANGE: int = 0
const CLOUD_INITIAL_SYNC_CHANGE: int = 1
const CLOUD_QUOTA_VIOLATION_CHANGE: int = 2

var config: ConfigFile = ConfigFile.new()
const config_path: String = "user://user_config.cfg"

var is_user_authenticated: bool = false
var _listening: bool = false

var game_center: Object
var local_player: Object
var cloud_store: Object

func _enter_tree() -> void:
	if not PlatformServices.is_ios():
		queue_free()

func _ready() -> void:
	if not PlatformServices.is_ios():
		return
	if not ClassDB.class_exists(&"GameCenterManager"):
		push_error("GodotApplePlugins is missing from this build. Run scripts/install_addons.py before exporting for iOS.")
		return
	game_center_authenticated.connect(PlatformServices.signed_in_success)
	# A first launch answers the age gate after this runs
	AdManager.age_gate_resolved.connect(func(_is_child: bool) -> void: _start_if_allowed())
	_start_if_allowed()

## Apple asks games to authenticate at launch, so this runs as soon as the session is
## known to be an adult one; [method sign_in] retries later.
func _start_if_allowed() -> void:
	if _initialize_if_allowed():
		_start_cloud_config()
		game_center.authenticate()

func _initialize_if_allowed() -> bool:
	if AdManager.is_child or not AdManager.age_verified:
		return false
	if game_center == null:
		game_center = ClassDB.instantiate(&"GameCenterManager")
		game_center.authentication_result.connect(_on_user_authenticated) # status: bool
		game_center.authentication_error.connect(_on_authentication_error) # message: String
		local_player = game_center.local_player
		local_player.conflicting_saved_games.connect(_on_conflicting_saved_games) # player, conflicting_saved_games: Array
		local_player.saved_game_modified.connect(_on_saved_game_modified) # player, saved_game: GKSavedGame
	return true

func _on_user_authenticated(is_authenticated: bool) -> void:
	is_user_authenticated = is_authenticated
	if is_authenticated:
		# Apple delivers saved-game events only to listeners registered after sign-in
		if not _listening:
			_listening = true
			local_player.register_listener()
		game_center_authenticated.emit()
		_load_saved_games()

func _on_authentication_error(message: String) -> void:
	# A player who dismisses the sign-in sheet isn't asked again until the next launch
	print("Game Center authentication error: ", message)

func sign_in() -> void:
	if _initialize_if_allowed():
		game_center.authenticate()

func show_achievements() -> void:
	_show_game_center(&"ACHIEVEMENTS")

func show_leaderboards() -> void:
	_show_game_center(&"LEADERBOARDS")

## Shows or hides the floating Game Center access point, e.g. only on the main menu
func set_access_point_active(active: bool) -> void:
	if game_center and is_user_authenticated:
		game_center.access_point.active = active

func _show_game_center(state: StringName) -> void:
	if not is_user_authenticated:
		return
	ClassDB.class_call_static(&"GKGameCenterViewController", &"show_type",
		ClassDB.class_get_integer_constant(&"GKGameCenterViewController", state))

func unlock_achievement(achievement: PlatformServices.ACHIEVEMENT) -> void:
	_report_achievement(ACHIEVEMENT_IDS[achievement], 100.0)

func increment_achievement(achievement: PlatformServices.ACHIEVEMENT, value: int = 1) -> void:
	if not is_user_authenticated:
		return
	var steps: int = ACHIEVEMENT_STEPS.get(achievement, 0)
	if steps <= 0:
		push_warning("Add the step count for achievement %s to ACHIEVEMENT_STEPS" % achievement)
		return
	var achievement_id: String = ACHIEVEMENT_IDS[achievement]
	# Only achievements with reported progress come back, so a missing one is at zero
	ClassDB.class_call_static(&"GKAchievement", &"load_achievements", func(achievements: Array, error: Variant) -> void:
		if error:
			print("Game Center achievement load error: ", error)
			return
		var current: float = 0.0
		for reported: Object in achievements:
			if reported.identifier == achievement_id:
				current = reported.percent_complete
		_report_achievement(achievement_id, incremented_percent(current, value, steps))
	)

## The progress after [param value] more of [param steps] total, capped at complete
static func incremented_percent(current: float, value: int, steps: int) -> float:
	return minf(100.0, current + 100.0 * value / steps)

func _report_achievement(achievement_id: String, percent: float) -> void:
	if not is_user_authenticated:
		return
	var achievement: Object = ClassDB.class_call_static(&"GKAchievement", &"make", achievement_id)
	achievement.percent_complete = percent
	achievement.shows_completion_banner = true
	# Game Center keeps the highest progress reported, so a stale lower value is harmless
	ClassDB.class_call_static(&"GKAchievement", &"report_achievement", [achievement], func(error: Variant) -> void:
		if error:
			print("Game Center achievement report error: ", error)
	)

func add_score_to_leaderboard(leaderboard: PlatformServices.LEADERBOARD, number: int) -> void:
	if not is_user_authenticated:
		return
	ClassDB.class_call_static(&"GKLeaderboard", &"load_leaderboards", PackedStringArray([LEADERBOARD_IDS[leaderboard]]),
		func(boards: Array, error: Variant) -> void:
			if error:
				print("Game Center leaderboard load error: ", error)
				return
			for board: Object in boards:
				board.submit_score(number, 0, local_player, func(submit_error: Variant) -> void:
					if submit_error:
						print("Game Center score submit error: ", submit_error)
				)
	)


func _start_cloud_config() -> void:
	if cloud_store:
		return
	# Returns null off Apple platforms, where the addon is only a stub
	cloud_store = ClassDB.class_call_static(&"NSUbiquitousKeyValueStore", &"default_store")
	if cloud_store == null:
		return
	cloud_store.did_change_externally.connect(_on_cloud_changed)
	if not cloud_store.synchronize():
		push_warning("iCloud key-value sync could not start. Check the app's iCloud entitlement.")
	_update_config_from_cloud(cloud_store.dictionary_for_key(CLOUD_CONFIG_KEY))

func _on_cloud_changed(reason: int, changed_keys: PackedStringArray) -> void:
	match reason:
		CLOUD_SERVER_CHANGE, CLOUD_INITIAL_SYNC_CHANGE:
			if changed_keys.has(CLOUD_CONFIG_KEY):
				_update_config_from_cloud(cloud_store.dictionary_for_key(CLOUD_CONFIG_KEY))
		CLOUD_QUOTA_VIOLATION_CHANGE:
			push_warning("The iCloud key-value store is full.")
		# An iCloud account change keeps the local preferences rather than uploading them
		# to the new account

## Preferences may roam; consent, age and purchase entitlements stay local
func _update_config_from_cloud(remote: Dictionary) -> void:
	var audio: Variant = remote.get("audio")
	if not audio is Dictionary:
		return
	config.load(config_path)
	for key: String in audio:
		config.set_value("audio", key, audio[key])
	config.save(config_path)
	AudioManager._load_config_file()

func cloud_save_config() -> void:
	if cloud_store == null or AdManager.is_child: return
	var _err: Error = config.load(config_path)
	var preferences: Dictionary = {}
	if config.has_section("audio"):
		for key: String in config.get_section_keys("audio"):
			preferences[key] = config.get_value("audio", key)
	cloud_store.set_dictionary({"audio": preferences}, CLOUD_CONFIG_KEY)


## Saves game data to iCloud through Game Center. [param saved_game_name] should be one
## of [constant cloud_paths]; the app also needs the iCloud Documents capability.
func save_game_data(saved_game_name: String, data: PackedByteArray) -> void:
	if not is_user_authenticated or AdManager.is_child: return
	local_player.save_game_data(data, saved_game_name, func(_saved_game: Variant, error: Variant) -> void:
		if error:
			print("Game Center save error: ", error)
	)

func _load_saved_games() -> void:
	if cloud_paths.is_empty():
		return
	local_player.fetch_saved_games(func(saved_games: Array, error: Variant) -> void:
		if error:
			print("Game Center saved games load error: ", error)
			return
		for saved_game: Object in saved_games:
			_load_saved_game(saved_game)
	)

func _load_saved_game(saved_game: Object) -> void:
	if not saved_game.name in cloud_paths.values():
		return
	var saved_game_name: String = saved_game.name
	saved_game.load_data(func(data: PackedByteArray, error: Variant) -> void:
		if error:
			print("Game Center saved game load error: ", error)
			return
		saved_game_loaded.emit(saved_game_name, data)
	)

func _on_saved_game_modified(_player: Object, saved_game: Object) -> void:
	_load_saved_game(saved_game)

## Two devices saved under the same name. Keeps the newest copy; replace this with a
## merge if your save data can combine.
func _on_conflicting_saved_games(_player: Object, conflicts: Array) -> void:
	var newest: Object = newest_saved_game(conflicts)
	if newest == null:
		return
	newest.load_data(func(data: PackedByteArray, error: Variant) -> void:
		if error:
			print("Game Center conflict load error: ", error)
			return
		local_player.resolve_conflicting_saved_games(conflicts, data, func(resolved: Array, resolve_error: Variant) -> void:
			if resolve_error:
				print("Game Center conflict resolve error: ", resolve_error)
				return
			for saved_game: Object in resolved:
				_load_saved_game(saved_game)
		)
	)

static func newest_saved_game(saved_games: Array) -> Object:
	var newest: Object = null
	for saved_game: Object in saved_games:
		if newest == null or saved_game.modification_date > newest.modification_date:
			newest = saved_game
	return newest

## Game Center progress and scores belong to the player's Apple Account and can't be
## erased by the app; this removes what the app itself stored.
func delete_save_data() -> void:
	if cloud_store:
		cloud_store.remove_object_for_key(CLOUD_CONFIG_KEY)
	if not is_user_authenticated: return
	for saved_game_name: String in cloud_paths.values():
		local_player.delete_saved_games(saved_game_name, func(error: Variant) -> void:
			if error:
				print("Game Center saved game delete error: ", error)
		)
