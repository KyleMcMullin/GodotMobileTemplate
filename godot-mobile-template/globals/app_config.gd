class_name AppConfig
extends RefCounted

## Replace these before shipping. Splash and privacy screens share the same links.
const PRIVACY_POLICY_URL: String = "https://example.com/privacy"
const TERMS_URL: String = "https://example.com/terms"

## Public RevenueCat SDK keys (safe to ship; never put the secret key here). Find them in
## the RevenueCat dashboard under Project settings > API keys. Purchases stay off until set.
const REVENUECAT_API_KEY_ANDROID: String = "" # goog_...
const REVENUECAT_API_KEY_IOS: String = "" # appl_...
