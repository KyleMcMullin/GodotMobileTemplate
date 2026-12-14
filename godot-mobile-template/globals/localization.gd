extends Node

## Picks the game's language: the player's choice from Settings, else the store's language
## (Steam requires honoring it), else the system's, else the source language. Only
## languages with a translation loaded in Project Settings > Localization are offered.
##
## Source text is written in English straight into scenes and [code]tr("...")[/code] calls;
## each [code]localization/<locale>.po[/code] maps it to another language, and anything
## untranslated falls back to English. Godot retranslates Controls by itself when the
## language changes; scripts that build text with [code]tr()[/code] should rebuild it on
## [constant Node.NOTIFICATION_TRANSLATION_CHANGED] or [signal locale_changed].

signal locale_changed(locale: String)

const CONFIG_PATH: String = "user://user_config.cfg"
## Language the scenes and tr() calls are written in
const SOURCE_LOCALE: String = "en"
## Shown in the language picker, each in its own language so players can find theirs
const NATIVE_NAMES: Dictionary = {
	"en": "English",
	"es": "Español",
	"fr": "Français",
	"de": "Deutsch",
	"it": "Italiano",
	"pt": "Português",
	"pt_BR": "Português (Brasil)",
	"ru": "Русский",
	"pl": "Polski",
	"tr": "Türkçe",
	"uk": "Українська",
	"ja": "日本語",
	"ko": "한국어",
	"zh_CN": "简体中文",
	"zh_TW": "繁體中文",
}

## The player's choice, or empty to follow the store and system
var preferred: String = ""
## The store's language, set by a store integration before or after boot (see SteamServices)
var _store_locale: String = ""

func _enter_tree() -> void:
	reload()

## Re-reads the saved choice, e.g. after a cloud sync replaced the config
func reload() -> void:
	var config: ConfigFile = ConfigFile.new()
	preferred = ""
	if config.load(CONFIG_PATH) == OK:
		preferred = config.get_value("locale", "language", "")
	_apply()

## Languages the game can show: the source language first, then every loaded translation
func available_locales() -> PackedStringArray:
	var locales: PackedStringArray = [SOURCE_LOCALE]
	var loaded: PackedStringArray = TranslationServer.get_loaded_locales()
	loaded.sort()
	for locale: String in loaded:
		if not locales.has(locale):
			locales.append(locale)
	return locales

## The language in use right now
func current_locale() -> String:
	return TranslationServer.get_locale()

## Switches to [param locale] and remembers it. Empty goes back to following the system.
func set_locale(locale: String) -> void:
	preferred = locale
	var config: ConfigFile = ConfigFile.new()
	var _err: Error = config.load(CONFIG_PATH)
	config.set_value("locale", "language", preferred)
	config.save(CONFIG_PATH)
	_apply()

## For store integrations: the language the store's client runs in. It only applies while
## the player hasn't picked one in Settings.
func set_store_locale(locale: String) -> void:
	_store_locale = locale
	_apply()

## [param locale]'s name in its own language, for pickers
func display_name(locale: String) -> String:
	if NATIVE_NAMES.has(locale):
		return NATIVE_NAMES[locale]
	return TranslationServer.get_locale_name(locale)

## The best available match for [param wanted], or empty if none shares its language
func closest_available(wanted: String) -> String:
	if wanted.is_empty():
		return ""
	var best: String = ""
	var best_score: int = 0
	for locale: String in available_locales():
		var score: int = TranslationServer.compare_locales(wanted, locale)
		if score > best_score:
			best = locale
			best_score = score
	return best

func _resolve() -> String:
	for wanted: String in [preferred, _store_locale, OS.get_locale()]:
		var match_found: String = closest_available(wanted)
		if not match_found.is_empty():
			return match_found
	return SOURCE_LOCALE

func _apply() -> void:
	var locale: String = _resolve()
	if locale == TranslationServer.get_locale():
		return
	TranslationServer.set_locale(locale)
	locale_changed.emit(locale)
