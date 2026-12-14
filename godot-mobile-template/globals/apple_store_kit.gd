extends Node

## App Store purchases through StoreKit 2 (GodotApplePlugins). Its classes are looked up
## at runtime, so this compiles where the addon isn't present: Android builds, and clones
## that haven't run scripts/install_addons.py.

## Emitted when a purchase could not start or did not complete. Not emitted for a
## player who cancels, or for an Ask to Buy purchase still waiting on a parent.
signal purchase_failed(product_id: String)
## Emitted when a Restore Purchases request finishes
signal restore_finished(success: bool)
## Emitted once product details (localized names and prices) arrive from the App Store
signal products_loaded

## StoreKitManager.StoreKitStatus values
const STATUS_OK: int = 0
const STATUS_USER_CANCELLED: int = 4
const STATUS_PURCHASE_PENDING: int = 5

var store_kit: Object
## StoreProduct by product id. Buying needs the product object, not just its id.
var products: Dictionary[String, Object] = {}

## Transactions already granted this session. StoreKit re-sends a transaction until it is
## finished, so delivery must be idempotent.
var _delivered: Dictionary[int, bool] = {}
var _pending_purchase: String = ""
## Product requests not yet answered. Responses don't say which request they answer, so a
## queued purchase only fails once none is left that could still bring its product.
var _requests_in_flight: int = 0
## Product id of the sheet last opened, for failures StoreKit reports without a transaction
var _last_purchase: String = ""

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
	# Connect before start(): StoreKit replays unfinished transactions as soon as it starts
	store_kit.transaction_updated.connect(_on_transaction_updated) # transaction: StoreTransaction
	store_kit.unverified_transaction_updated.connect(_on_unverified_transaction_updated) # transaction, verification_error: int
	store_kit.purchase_completed.connect(_on_purchase_completed) # transaction, status: int, message: String
	store_kit.products_request_completed.connect(_on_products_request_completed) # products: Array[StoreProduct], status: int
	store_kit.current_entitlements_fetch_completed.connect(_on_current_entitlements_fetch_completed) # entitlements: Array[StoreTransaction]
	store_kit.restore_completed.connect(_on_restore_completed) # status: int, message: String
	store_kit.purchase_intent.connect(_on_purchase_intent) # product: StoreProduct
	store_kit.start()
	# Re-delivers non-consumables and subscriptions, e.g. ad free after a reinstall
	store_kit.fetch_current_entitlements()
	_request_products(PackedStringArray(PlatformServices.PURCHASE_STRINGS.values()))

## Starts the App Store purchase sheet for [param product_id]
func purchase(product_id: String) -> void:
	if store_kit == null:
		purchase_failed.emit(product_id)
		return
	_last_purchase = product_id
	if products.has(product_id):
		store_kit.purchase(products[product_id])
		return
	# Details haven't arrived yet (or failed at launch), so fetch them and buy on arrival.
	# Only one sheet can open, so a newer tap replaces an older queued one.
	if not _pending_purchase.is_empty() and _pending_purchase != product_id:
		purchase_failed.emit(_pending_purchase)
	_pending_purchase = product_id
	_request_products(PackedStringArray([product_id]))

## Syncs purchases made on other devices or before a reinstall. App Review requires a
## visible way to trigger this whenever the game sells non-consumables.
func restore_purchases() -> void:
	if store_kit == null:
		restore_finished.emit(false)
		return
	store_kit.restore_purchases()

## Asks StoreKit to show the rating prompt. Apple decides whether it actually appears and
## caps it at three times a year, so never tie it to a button.
func request_review() -> void:
	if store_kit:
		store_kit.request_review()

## The localized price for [param product_id], or empty until product details arrive
func get_display_price(product_id: String) -> String:
	return products[product_id].display_price if products.has(product_id) else ""

func _request_products(product_ids: PackedStringArray) -> void:
	if not product_ids.is_empty():
		_requests_in_flight += 1
		store_kit.request_products(product_ids)

func _on_products_request_completed(loaded: Array, status: int) -> void:
	_requests_in_flight = maxi(0, _requests_in_flight - 1)
	if status != STATUS_OK:
		print("App Store product request failed, status: ", status)
	for product: Object in loaded:
		products[product.product_id] = product
	products_loaded.emit()
	if _pending_purchase.is_empty():
		return
	var product_id: String = _pending_purchase
	if products.has(product_id):
		_pending_purchase = ""
		store_kit.purchase(products[product_id])
	elif _requests_in_flight == 0:
		_pending_purchase = ""
		print("App Store has no product with id ", product_id, "; check App Store Connect")
		purchase_failed.emit(product_id)

## A successful purchase arrives here rather than through transaction_updated
func _on_purchase_completed(transaction: Object, status: int, message: String) -> void:
	match status:
		STATUS_OK:
			_deliver(transaction)
		STATUS_USER_CANCELLED:
			PlatformServices.purchase_cancelled.emit(transaction.product_id if transaction else _last_purchase)
		STATUS_PURCHASE_PENDING:
			# Ask to Buy: the approved purchase arrives later through transaction_updated
			print("App Store purchase pending approval")
			PlatformServices.purchase_pending.emit(transaction.product_id if transaction else _last_purchase)
		_:
			print("App Store purchase failed, status: ", status, " message: ", message)
			purchase_failed.emit(transaction.product_id if transaction else _last_purchase)

## Renewals, refunds, Ask to Buy approvals, offer codes, purchases made outside the app
## and replays of unfinished transactions all arrive here
func _on_transaction_updated(transaction: Object) -> void:
	_deliver(transaction)

func _on_unverified_transaction_updated(transaction: Object, verification_error: int) -> void:
	# Never grant an unverified transaction; leaving it unfinished lets StoreKit retry
	push_warning("App Store transaction %s failed verification (error %d)" % [transaction.transaction_id, verification_error])

## Entitlements also flow through transaction_updated, so this only reports what was found
func _on_current_entitlements_fetch_completed(entitlements: Array) -> void:
	print("App Store entitlements: ", entitlements.map(func(transaction: Object) -> String: return transaction.product_id))

func _on_restore_completed(status: int, message: String) -> void:
	if status == STATUS_OK:
		store_kit.fetch_current_entitlements()
	else:
		print("App Store restore failed: ", message)
	restore_finished.emit(status == STATUS_OK)

## The player tapped one of the game's promoted in-app purchases on the App Store. If a
## purchase sheet would interrupt something, store the product and buy it later instead.
func _on_purchase_intent(product: Object) -> void:
	products[product.product_id] = product
	store_kit.purchase(product)

func _deliver(transaction: Object) -> void:
	var product_id: String = transaction.product_id
	if transaction.revocation_date > 0.0:
		_revoke_product(product_id)
	elif not _delivered.has(transaction.transaction_id):
		_delivered[transaction.transaction_id] = true
		_grant_product(product_id)
	# Finish only after granting, or StoreKit treats the purchase as delivered
	transaction.finish()

## Grant the purchased product. Consumables must be granted once per transaction, which
## [method _deliver] guarantees for the session; persist transaction ids if a consumable
## could be replayed across launches before it is finished.
func _grant_product(product_id: String) -> void:
	PlatformServices.grant_purchase(product_id)

## Apple refunded or revoked the purchase (including Family Sharing being turned off)
func _revoke_product(product_id: String) -> void:
	PlatformServices.revoke_purchase(product_id)
