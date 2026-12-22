extends SceneTree
## Writes licenses/GODOT_COPYRIGHT.txt from the running engine: Godot's MIT notice, then every
## component it's built from with its licence, as Godot's own COPYRIGHT.txt does.
## Rerun after a Godot update; game_smoke fails while the file is stale:
##   godot --headless --path <project> --script res://utils/godot_copyright.gd

const PATH: String = "res://licenses/GODOT_COPYRIGHT.txt"

func _init() -> void:
	var file: FileAccess = FileAccess.open(PATH, FileAccess.WRITE)
	file.store_string(text())
	file.close()
	print("Wrote ", PATH)
	quit()

static func text() -> String:
	var sections := PackedStringArray(["Godot Engine (%s)\n\n%s" % [Engine.get_version_info()["string"], Engine.get_license_text()]])
	for component: Dictionary in Engine.get_copyright_info():
		if component["name"] == "Godot Engine":
			continue
		var lines := PackedStringArray([component["name"]])
		for part: Dictionary in component["parts"]:
			for holder: String in part["copyright"]:
				lines.append("Copyright: " + holder)
			lines.append("License: " + part["license"])
		sections.append("\n".join(lines))
	var licenses: Dictionary = Engine.get_license_info()
	for license: String in licenses:
		sections.append("License: %s\n\n%s" % [license, licenses[license]])
	return "\n\n-----\n\n".join(sections) + "\n"
