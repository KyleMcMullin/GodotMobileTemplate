extends Node

## Google Play and App Store purchases through RevenueCat, using the godotx RevenueCat
## plugin (addons/godotx_revenue_cat). The plugin is reached through
## [method Engine.get_singleton], so this compiles everywhere and frees itself off mobile.
##
## Non-consumables and subscriptions are granted from RevenueCat entitlements
## ([member PlatformServices.PURCHASE_ENTITLEMENTS]), so a restore, a reinstall or a purchase
## made on another device grants them too. Consumables have no entitlement and are granted
## once for each successful purchase.

## Emitted once for each [method restore_purchases]
signal restore_finished(success: bool)
## Emitted once localized prices arrive from the store
signal prices_loaded

const SINGLETON: StringName = &"GodotxRevenueCat"

## Product id by RevenueCat entitlement id, from [member PlatformServices.PURCHASE_ENTITLEMENTS]
var entitlement_products: Dictionary[String, String] = {}

var _rc: Object
## Localized price by product id
var _prices: Dictionary[String, String] = {}
## Products already granted this session. RevenueCat reports customer info at launch, after
## every purchase and restore, and on every renewal, so grants must not repeat.
var _granted: Dictionary[String, bool] = {}

func _enter_tree() -> void:
	if not (PlatformServices.is_android() or PlatformServices.is_ios()):
		queue_free()

func _ready() -> void:
	if not (PlatformServices.is_android() or PlatformServices.is_ios()):
		return
	entitlement_products = map_entitlements(PlatformServices.PURCHASE_STRINGS, PlatformServices.PURCHASE_ENTITLEMENTS)
	# A refund (or the dev menu's Refund all purchases) lets the next report grant it again
	PlatformServices.purchase_revoked.connect(func(product_id: String) -> void: _granted.erase(product_id))
	var api_key: String = AppConfig.REVENUECAT_API_KEY_IOS if PlatformServices.is_ios() else AppConfig.REVENUECAT_API_KEY_ANDROID
	if api_key.is_empty():
		push_warning("RevenueCat API key is not set in AppConfig; purchases are disabled")
		return
	if not Engine.has_singleton(SINGLETON):
		push_error("RevenueCat plugin is missing from this build; purchases are disabled. iOS builds need scripts/install_addons.py.")
		return
	_rc = Engine.get_singleton(SINGLETON)
	_rc.purchase_result.connect(_on_purchase_result)
	_rc.customer_info.connect(_on_customer_info)
	# Renewals, refunds and purchases made on another device or outside the app
	_rc.customer_info_changed.connect(_on_customer_info)
	_rc.restore_finished.connect(_on_restore_finished)
	_rc.products.connect(_on_products)
	_rc.initialize(api_key, "", OS.is_debug_build())
	_rc.get_customer_info()
	var product_ids: PackedStringArray = PackedStringArray(PlatformServices.PURCHASE_STRINGS.values())
	if not product_ids.is_empty():
		_rc.fetch_products(product_ids)

## Starts the store's purchase sheet for [param product_id]
func purchase(product_id: String) -> void:
	if _rc == null:
		PlatformServices.purchase_failed.emit(product_id)
		return
	_rc.purchase(product_id)

## Syncs purchases made on other devices or before a reinstall. App Review requires a
## visible way to trigger this whenever the game sells non-consumables.
func restore_purchases() -> void:
	if _rc == null:
		restore_finished.emit(false)
		return
	_rc.restore_purchases()

## The localized price for [param product_id], or empty until prices arrive
func get_display_price(product_id: String) -> String:
	return _prices.get(product_id, "")

## Turns PURCHASE -> product id and PURCHASE -> entitlement id into entitlement id -> product id
static func map_entitlements(product_ids: Dictionary, entitlements: Dictionary) -> Dictionary[String, String]:
	var mapped: Dictionary[String, String] = {}
	for item: Variant in entitlements:
		mapped[str(entitlements[item])] = str(product_ids[item])
	return mapped

func _on_purchase_result(data: Dictionary) -> void:
	var product_id: String = str(data.get("product_id", ""))
	var error: String = str(data.get("error", ""))
	if error.is_empty():
		# A consumable has no entitlement to report it, so it is granted here, once
		if not product_id in entitlement_products.values():
			PlatformServices.grant_purchase(product_id)
		# Entitlements arrive with the refreshed customer info
		if _rc:
			_rc.get_customer_info()
	elif data.get("cancelled", false):
		PlatformServices.purchase_cancelled.emit(product_id)
	elif "pending" in error.to_lower():
		# Ask to Buy or a slow payment method: the grant arrives later through customer info
		PlatformServices.purchase_pending.emit(product_id)
	else:
		push_warning("RevenueCat purchase of %s failed: %s" % [product_id, error])
		PlatformServices.purchase_failed.emit(product_id)

## Grants only, never revokes: RevenueCat reports a failed or offline fetch the same way
## as no entitlement, so revoking here would take a paid unlock from a player who opened
## the game offline. The local save is the offline record of what was bought.
func _on_customer_info(data: Dictionary) -> void:
	if data.has("error"):
		print("RevenueCat customer info failed: ", data.error)
		return
	for entitlement: String in data.get("active_ids", PackedStringArray()):
		var product_id: String = entitlement_products.get(entitlement, "")
		if not product_id.is_empty() and not _granted.has(product_id):
			_granted[product_id] = true
			PlatformServices.grant_purchase(product_id)

func _on_restore_finished(data: Dictionary) -> void:
	var success: bool = data.get("success", false)
	if success:
		if _rc:
			_rc.get_customer_info()
	else:
		push_warning("RevenueCat restore failed: " + str(data.get("error", "")))
	restore_finished.emit(success)

func _on_products(data: Dictionary) -> void:
	if not str(data.get("error", "")).is_empty():
		print("RevenueCat product request failed: ", data.error)
		return
	for product: Dictionary in as_array(data.get("products")):
		_prices[str(product.get("id", ""))] = str(product.get("price", ""))
	prices_loaded.emit()

## The plugin returns lists as an Array on iOS and as a Java ArrayList on Android
static func as_array(raw: Variant) -> Array:
	if raw is Array:
		return raw
	var items: Array = []
	if raw is JavaObject:
		var java_list: JavaObject = raw
		for i: int in int(java_list.call("size")):
			items.append(java_list.call("get", i))
	return items
