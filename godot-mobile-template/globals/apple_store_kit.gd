extends Node

## The App Store rating prompt, through GodotApplePlugins' StoreKit addon. Purchases go
## through RevenueCat, so this never calls StoreKitManager.start(): a second transaction
## listener would finish transactions before RevenueCat could record them. Its classes are
## looked up at runtime, so this compiles where the addon isn't present: Android builds, and
## clones that haven't run scripts/install_addons.py.

var store_kit: Object

func _enter_tree() -> void:
	if !PlatformServices.is_ios():
		queue_free()

func _ready() -> void:
	if not PlatformServices.is_ios():
		return
	if not ClassDB.class_exists(&"StoreKitManager"):
		push_error("GodotApplePlugins is missing from this build. Run scripts/install_addons.py before exporting for iOS.")
		return
	store_kit = ClassDB.instantiate(&"StoreKitManager")

## Asks StoreKit to show the rating prompt. Apple decides whether it actually appears and
## caps it at three times a year, so never tie it to a button.
func request_review() -> void:
	if store_kit:
		store_kit.request_review()
