extends Node

## The game's progress. Every script variable here is saved through SaveManager, so adding
## progress is adding a variable. Variables starting with an underscore are not saved.
## Data that should survive starting over (lifetime stats, unlocks) can go in a second
## node registered with profile = true.
##
## A phone game has one save that is always live: it loads at boot and is written when the
## app is paused or closed, every SaveManager.AUTOSAVE_INTERVAL seconds after mark_dirty(),
## and whenever you call SaveManager.save_game().

# example: var best_score: int = 0
# example: var unlocked_levels: Array[int] = [1]

func _ready() -> void:
	SaveManager.register(self)
	if SaveManager.load_game() != OK:
		SaveManager.new_game()

func get_save_data() -> Dictionary:
	return SaveManager.capture_properties(self)

## Called with {} for a new game. Reset every variable here, then restore what was saved.
func load_save_data(data: Dictionary) -> void:
	# example: best_score = 0
	# example: unlocked_levels.assign([1])
	SaveManager.restore_properties(self, data)

## Example of changing progress: update the variable, then let SaveManager know
# func record_score(score: int) -> void:
# 	best_score = maxi(best_score, score)
# 	SaveManager.mark_dirty()
