extends Node

signal signed_in
## A product was granted: a new purchase, a restore, or a simulated purchase from the dev menu
signal purchase_granted(product_id: String)
## A store refunded or revoked a product
signal purchase_revoked(product_id: String)
signal purchase_failed(product_id: String)
signal purchase_cancelled(product_id: String)
## Waiting on approval, such as Ask to Buy; the grant arrives later
signal purchase_pending(product_id: String)

enum ACHIEVEMENT {} # example: 100_PERCENT
enum LEADERBOARD {} # example: FASTEST_LEVEL

enum PLATFORM {
	ANDROID,
	IOS,
	OTHER
}

enum PURCHASE {} # example: AD_FREE

## Each purchase's store product id, the same in Play Console, App Store Connect and RevenueCat
const PURCHASE_STRINGS: Dictionary = {} # example: PURCHASE.AD_FREE: "ad_free"
## The RevenueCat entitlement each non-consumable or subscription unlocks. Ownership comes
## from these, so restores and purchases made on another device grant the product too.
## Leave consumables out: each successful purchase of one grants it once.
const PURCHASE_ENTITLEMENTS: Dictionary = {} # example: PURCHASE.AD_FREE: "ad_free"

const ios_platforms: Array = ["ios"] # maybe in the future add "web_ios" "macos" "web_macos"
const android_platforms: Array = ["android"] #consider adding "web_android"
# if you are going to support any other platforms, add them here

var config: ConfigFile = ConfigFile.new()
const config_path: String = "user://user_config.cfg"

var platform: PLATFORM = PLATFORM.OTHER
var is_user_authenticated: bool = false

func _enter_tree() -> void:
	for test_platform: String in ios_platforms:
		if OS.has_feature(test_platform):
			platform = PLATFORM.IOS
			return
	for test_platform: String in android_platforms:
		if OS.has_feature(test_platform):
			platform = PLATFORM.ANDROID
			return

func _ready() -> void:
	#_load_config_file()
	pass
	
## Load/Save any achievement related data from the config
## IE. If you have an achievement of DO X things Y times, you would save how many times they did it
## Load that value on startup, and then when they do it again + 1 to the value, save it, check if they got the achievement
	
#func _save_config_file() -> void:
	#var _err: Error = config.load(config_path)
	#config.set_value("achievements", "EXAMPLE", true)
	#config.save(config_path)
	#cloud_save_config()
		

#func _load_config_file() -> bool:
	#var err: Error = config.load(config_path)
	#if err != OK:
		#return false
	#return true
		
## Example function, this is where you would check conditions for an achievement in the game
## If they've earned it, then call unlock achievement
#func test_achievement() -> void:
	#const example_achievement_100_percent = false
	#if example_achievement_100_percent:
		#unlock_achievement(ACHIEVEMENT.100_PERCENT)
	# OPTIONAL: this part is to save the data so you don't have to recalculate this everytime. Ie. Save completion as 85%
	# _save_config_file()

	
func unlock_achievement(achievement: ACHIEVEMENT) -> void:
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.unlock_achievement(achievement)
	elif platform == PLATFORM.IOS:
		AppleGameServices.unlock_achievement(achievement)

func show_achievements() -> void:
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.show_achievements()
	elif platform == PLATFORM.IOS:
		AppleGameServices.show_achievements()
		
func add_score_to_leaderboard(leaderboard: LEADERBOARD, number: int) -> void:
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.add_score_to_leaderboard(leaderboard, number)
	elif platform == PLATFORM.IOS:
		AppleGameServices.add_score_to_leaderboard(leaderboard, number)
		
func show_leaderboard() -> void:
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.show_leaderboards()
	elif platform == PLATFORM.IOS:
		AppleGameServices.show_leaderboards()
		
func increment_achievement(achievement: ACHIEVEMENT, value: int = 1) -> void:
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.increment_achievement(achievement, value)
	elif platform == PLATFORM.IOS:
		AppleGameServices.increment_achievement(achievement, value)
		
func cloud_save_config() -> void:
	if AdManager.is_child:
		return
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.cloud_save_config()
	elif platform == PLATFORM.IOS:
		AppleGameServices.cloud_save_config()

func delete_save_data() -> void:
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.delete_save_data()
	elif platform == PLATFORM.IOS:
		AppleGameServices.delete_save_data()

func signed_in_success() -> void:
	if platform == PLATFORM.ANDROID:
		is_user_authenticated = GooglePlayServices.is_user_authenticated
	elif platform == PLATFORM.IOS:
		is_user_authenticated = AppleGameServices.is_user_authenticated
	else:
		is_user_authenticated = false
	signed_in.emit()

func purchase(item: PURCHASE) -> void:
	if DevMenu.simulates_purchases():
		DevMenu.simulate_purchase(PURCHASE_STRINGS[item])
		return
	if is_android() or is_ios():
		RevenueCat.purchase(PURCHASE_STRINGS[item])
	else:
		purchase_failed.emit(PURCHASE_STRINGS[item])

## The one place products are granted. Purchases, restores and the dev menu's simulated
## purchases all arrive here, so put each product's reward in this function. A
## non-consumable is granted again at every launch, so make its reward idempotent.
func grant_purchase(product_id: String) -> void:
	# Ad free example
	#if product_id == PURCHASE_STRINGS[PURCHASE.AD_FREE]:
		#AdManager.get_ad_free()
	purchase_granted.emit(product_id)

## Take back what [method grant_purchase] gave. RevenueCat never calls this, since it can't
## tell a refund from an offline launch; the dev menu's Refund all purchases does.
func revoke_purchase(product_id: String) -> void:
	#if product_id == PURCHASE_STRINGS[PURCHASE.AD_FREE]:
		#AdManager.revoke_ad_free()
	purchase_revoked.emit(product_id)

## The store's localized price, or empty until it loads ([signal RevenueCat.prices_loaded]).
## While the dev menu simulates purchases this is a placeholder.
func get_display_price(item: PURCHASE) -> String:
	if DevMenu.simulates_purchases():
		return DevMenu.SIMULATED_PRICE
	if is_android() or is_ios():
		return RevenueCat.get_display_price(PURCHASE_STRINGS[item])
	return ""

## Whether to offer a Restore Purchases control. App Review rejects iOS games that sell
## non-consumables without one.
func can_restore_purchases() -> bool:
	return not PURCHASE_STRINGS.is_empty() and (is_android() or is_ios())

## Re-delivers past purchases through [method grant_purchase];
## [signal RevenueCat.restore_finished] reports the outcome
func restore_purchases() -> void:
	if is_android() or is_ios():
		RevenueCat.restore_purchases()

## Asks the store to show its rating prompt. The store decides whether it appears.
func request_review() -> void:
	if platform == PLATFORM.IOS:
		AppleStoreKit.request_review()

## This template only starts account services for age-verified non-child sessions.
func sign_in() -> void:
	if AdManager.is_child or not AdManager.age_verified:
		return
	if platform == PLATFORM.ANDROID:
		GooglePlayServices.sign_in()
	elif platform == PLATFORM.IOS:
		AppleGameServices.sign_in()
		
func is_android() -> bool:
	return platform == PLATFORM.ANDROID
	
func is_ios() -> bool:
	return platform == PLATFORM.IOS
