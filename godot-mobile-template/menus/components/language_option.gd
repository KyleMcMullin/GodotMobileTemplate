extends OptionButton

## Language picker: "System default" plus every language the game ships, each named in its
## own language. Picking one applies it at once through [code]Localization[/code].

func _ready() -> void:
	# Names stay in their own language; "System default" is translated by hand below
	auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	_fill()
	item_selected.connect(_on_item_selected)

func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_node_ready():
		_fill()

func _fill() -> void:
	clear()
	add_item(tr("System default"))
	set_item_metadata(0, "")
	for locale: String in Localization.available_locales():
		add_item(Localization.display_name(locale))
		set_item_metadata(item_count - 1, locale)
	for index: int in item_count:
		if get_item_metadata(index) == Localization.preferred:
			select(index)
	# Only one language means there is nothing to choose
	disabled = item_count <= 2

func _on_item_selected(index: int) -> void:
	Localization.set_locale(get_item_metadata(index))
