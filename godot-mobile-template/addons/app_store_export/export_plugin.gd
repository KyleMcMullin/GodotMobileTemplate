@tool
extends EditorExportPlugin

## Fills the gaps between a plain Godot iOS export and one App Review accepts: the
## entitlements and minimum OS GodotApplePlugins needs, the RevenueCat iOS plugin, the
## tracking prompt text AdMob's consent flow needs, and a hard check that the native
## addons were installed.

const IOS_MIN_VERSION: String = "17.0"
## GodotApplePlugins folders the template's iOS code calls into
const APPLE_ADDONS: PackedStringArray = [
	"GodotApplePluginsRuntime", "GodotApplePluginsStoreKit",
	"GodotApplePluginsGameCenter", "GodotApplePluginsFoundation",
]
## The RevenueCat iOS plugin (ios/plugins/revenue_cat), named by its .gdip file
const REVENUECAT_PLUGIN: String = "GodotxRevenueCat"
const REVENUECAT_FRAMEWORKS: PackedStringArray = ["RevenueCat.xcframework", "RevenueCatUI.xcframework"]
const KVS_ENTITLEMENT: String = "com.apple.developer.ubiquity-kvstore-identifier"

const TRACKING_SETTING: String = "app_store/ios/tracking_usage_description"
const ICLOUD_SETTING: String = "app_store/ios/icloud_key_value_sync"

## Godot's own Info.plist already declares ITSAppUsesNonExemptEncryption, and AdMob's iOS
## package adds Google's SKAdNetwork list, so neither is repeated here.
const SETTINGS: Array[Dictionary] = [
	# Shown by the App Tracking Transparency prompt that AdMob's UMP consent flow can raise.
	# Without it iOS terminates the app the moment the prompt is requested.
	{"name": TRACKING_SETTING, "type": TYPE_STRING,
		"default": "This identifier will be used to deliver personalized ads to you."},
	{"name": ICLOUD_SETTING, "type": TYPE_BOOL, "default": true},
]

func _get_name() -> String:
	return "AppStoreExport"

func _supports_platform(platform: EditorExportPlatform) -> bool:
	return platform.get_os_name() == "iOS"

## Fixed so a regenerated preset can't silently drop them
func _get_export_options_overrides(platform: EditorExportPlatform) -> Dictionary:
	if platform.get_os_name() != "iOS":
		return {}
	return {
		"entitlements/game_center": true,
		"application/min_ios_version": IOS_MIN_VERSION,
		"plugins/" + REVENUECAT_PLUGIN: true,
	}

func _get_export_option_warning(platform: EditorExportPlatform, option: String) -> String:
	if platform.get_os_name() != "iOS" or option != "entitlements/additional":
		return ""
	if _setting(ICLOUD_SETTING) and not KVS_ENTITLEMENT in str(get_option(option)):
		return "iCloud preference sync needs %s here. See README > iOS." % KVS_ENTITLEMENT
	return ""

func _export_begin(features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	if not features.has("ios"):
		return
	var missing: PackedStringArray = []
	for addon: String in APPLE_ADDONS:
		if not DirAccess.dir_exists_absolute("res://addons/".path_join(addon)):
			missing.append(addon)
	for framework: String in REVENUECAT_FRAMEWORKS:
		if not DirAccess.dir_exists_absolute("res://ios/plugins/revenue_cat".path_join(framework)):
			missing.append(framework)
	if not missing.is_empty():
		# Without these the build still exports, then ships with no purchases or Game Center
		push_error("App Store export: missing %s. Run scripts/install_addons.py and export again." % ", ".join(missing))
	_add_plist(plist_content(_setting(TRACKING_SETTING)))

static func plist_content(tracking_description: String) -> String:
	if tracking_description.is_empty():
		return ""
	return "<key>NSUserTrackingUsageDescription</key><string>%s</string>\n" % tracking_description.xml_escape()

func _setting(setting_name: String) -> Variant:
	for setting: Dictionary in SETTINGS:
		if setting.name == setting_name:
			return ProjectSettings.get_setting(setting_name, setting.default)
	return null

func _add_plist(content: String) -> void:
	if content.is_empty():
		return
	if has_method("add_apple_embedded_platform_plist_content"):
		call("add_apple_embedded_platform_plist_content", content)
	else:
		call("add_ios_plist_content", content)
