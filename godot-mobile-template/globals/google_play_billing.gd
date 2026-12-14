extends Node

var billing_client: BillingClient
## Product id of the flow last launched; Play's failure responses don't name it
var _last_purchase: String = ""

func _enter_tree() -> void:
	if !PlatformServices.is_android():
		queue_free()


func _ready() -> void:
	if not PlatformServices.is_android():
		return
	billing_client = BillingClient.new()
	add_child(billing_client)
	billing_client.connected.connect(_on_connected) # No params
	billing_client.disconnected.connect(_on_disconnected) # No params
	billing_client.connect_error.connect(_on_connect_error) # response_code: int, debug_message: String
	billing_client.query_product_details_response.connect(_on_query_product_details_response) # response: Dictionary
	billing_client.query_purchases_response.connect(_on_query_purchases_response) # response: Dictionary
	billing_client.on_purchase_updated.connect(_on_purchase_updated) # response: Dictionary
	billing_client.consume_purchase_response.connect(_on_consume_purchase_response) # response: Dictionary
	billing_client.acknowledge_purchase_response.connect(_on_acknowledge_purchase_response) # response: Dictionary

	billing_client.start_connection()

	
func _on_connected() -> void:
	print("Google Play Billing Client Connected")
	# This fetches the product details for ad_free on launch, if this is your only product can be useful, or customize as needed
	#BillingClient.query_product_details([PlatformServices.PURCHASE_STRINGS[PlatformServices.PURCHASE.AD_FREE]], BillingClient.ProductType.INAPP)
	_query_purchases() # get any purchases that have been made
	
	
func _on_disconnected() -> void:
	pass
	
func _on_connect_error(response_code: int, debug_message: String) -> void:
	print("Error connecting to Google Play Billing Client")
	print("Error code " + str(response_code))
	print(debug_message)
	
# Returns the product details for your app
func _on_query_product_details_response(query_result: Dictionary) -> void:
	if query_result.response_code == BillingClient.BillingResponseCode.OK:
		print("Product details query success")
		@warning_ignore("untyped_declaration")
		# Think this is a dictionary or string, but not 100% sure, ignoring for now
		for available_product in query_result.product_details:
			print(available_product)
	else:
		print("Product details query failed")
		print("response_code: ", query_result.response_code, "debug_message: ", query_result.debug_message)
	
## Things that have been purchased will arrive here to be processed
## Helpful for if the purchase was not acknowledged/provided, or for things like reinstating ad_free on reinstall
func _on_query_purchases_response(query_result: Dictionary) -> void:
	if query_result.response_code == BillingClient.BillingResponseCode.OK:
		print("Purchase query success")
		for purchase_result: Dictionary in query_result.get("purchases", []):
			_process_purchase(purchase_result)
	else:
		print("Purchase query failed")
		print("response_code: ", query_result.response_code, "debug_message: ", query_result.debug_message)
	
func _on_purchase_updated(result: Dictionary) -> void:
	if result.response_code == BillingClient.BillingResponseCode.OK:
		print("Purchase update received")
		for purchase_result: Dictionary in result.get("purchases", []):
			_process_purchase(purchase_result)
	elif result.response_code == BillingClient.BillingResponseCode.USER_CANCELED:
		PlatformServices.purchase_cancelled.emit(_last_purchase)
	else:
		print("Purchase update error")
		print("response_code: ", result.response_code, "debug_message: ", result.debug_message)
		PlatformServices.purchase_failed.emit(_last_purchase)
	
func _on_consume_purchase_response(_result: Dictionary) -> void:
	pass
	
## After acknowledging the purchase pass it to handle purchase token to grant product
func _on_acknowledge_purchase_response(result: Dictionary) -> void:
	if result.response_code == BillingClient.BillingResponseCode.OK:
		print("Acknowledge purchase success")
		_handle_purchase_token(result.token, true)
	else:
		print("Acknowledge purchase failed")
		print("response_code: ", result.response_code, "debug_message: ", result.debug_message, "purchase_token: ", result.token)
	
## Get purchases that have been made of the INAPP variety
func _query_purchases() -> void:
	billing_client.query_purchases(BillingClient.ProductType.INAPP)

## Re-sends owned purchases to [method _process_purchase]
func restore_purchases() -> void:
	if billing_client:
		_query_purchases()
	
## Starts purchase flow for the provided item
func purchase(item: String) -> void:
	_last_purchase = item
	var result: Dictionary = billing_client.purchase(item)
	# Empty when the plugin's Android singleton is missing
	if result.get("response_code", -1) == BillingClient.BillingResponseCode.OK:
		print("Billing flow launch success")
	else:
		print("Billing flow launch failed")
		print("response_code: ", result.get("response_code"), "debug_message: ", result.get("debug_message"))
		PlatformServices.purchase_failed.emit(item)

## Check the product id for the purchase,
## If it is not acknolwedged then acknowledge it
func _process_purchase(_incoming_purchase: Dictionary) -> void:
	pass
	# Ad free example, see documentation for other purchases
	#if PlatformServices.PURCHASE_STRINGS[PlatformServices.PURCHASE.AD_FREE] in incoming_purchase.product_ids and \
			#incoming_purchase.purchase_state == BillingClient.PurchaseState.PURCHASED:
		#if not incoming_purchase.is_acknowledged:
			#billing_client.acknowledge_purchase(incoming_purchase.purchase_token)
		## This code may be good to rip out and just let the token section handle, leaving as I haven't tested without this
		## You definitely would want to be careful with this code on products that can be bought multiple times
		## like currencies. It is currently primarily targeted towards one-time purchases
		#elif incoming_purchase.is_acknowledged:
			#PlatformServices.grant_purchase(PlatformServices.PURCHASE_STRINGS[PlatformServices.PURCHASE.AD_FREE])
	
## Grant the reward on successful purchase
func _handle_purchase_token(purchase_token: String, purchase_successful: bool) -> void:
	print("purchase_token: ", purchase_token)
	print("purchase_successful: ", purchase_successful)
	# purchase_token here is a bit of an unknown, I think this is how it works but haven't verified this snippet
	#if purchase_successful and purchase_token == PlatformServices.PURCHASE_STRINGS[PlatformServices.PURCHASE.AD_FREE]:
		#PlatformServices.grant_purchase(PlatformServices.PURCHASE_STRINGS[PlatformServices.PURCHASE.AD_FREE])
