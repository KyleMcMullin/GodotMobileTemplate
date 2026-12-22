extends "res://menus/components/menu_screen.gd"

## Godot's MIT terms: the notice its licence asks every game to carry. The full text, with every
## component Godot is built from, ships in licenses/GODOT_COPYRIGHT.txt.
const GODOT_LICENSE_URL: String = "https://godotengine.org/license/"

func _on_godot_license_pressed() -> void:
	OS.shell_open(GODOT_LICENSE_URL)
