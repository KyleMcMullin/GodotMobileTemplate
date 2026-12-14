class_name SafeFile
extends RefCounted

## Crash-safe file writes. Each write goes to a temp copy that is renamed over the real
## file, and the previous good copy is kept as a backup, so an app killed mid-write (or a
## save that later fails to parse) never costs the player their progress.
##
## Readers should try [method candidates] in order and keep the first one that parses.

const TEMP_SUFFIX: String = ".tmp"
const BACKUP_SUFFIX: String = ".bak"

## Writes [param text] to [param path] atomically
static func write_text(path: String, text: String) -> Error:
	var file: FileAccess = FileAccess.open(path + TEMP_SUFFIX, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(text)
	# Closing flushes it; Windows also can't rename an open file
	file.close()
	return _swap_in(path)

## Writes [param data] to [param path] atomically
static func write_bytes(path: String, data: PackedByteArray) -> Error:
	var file: FileAccess = FileAccess.open(path + TEMP_SUFFIX, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_buffer(data)
	file.close()
	return _swap_in(path)

## Saves [param config] to [param path] atomically
static func save_config(config: ConfigFile, path: String) -> Error:
	var error: Error = config.save(path + TEMP_SUFFIX)
	if error != OK:
		return error
	return _swap_in(path)

## Loads [param path] into [param config], falling back to the temp or backup copy when the
## main file is missing or unreadable
static func load_config(config: ConfigFile, path: String) -> Error:
	var error: Error = ERR_FILE_NOT_FOUND
	for candidate: String in candidates(path):
		error = config.load(candidate)
		if error == OK:
			return OK
	return error

## Files that may hold [param path]'s data, best first: the file itself, the temp copy
## (only when a swap was cut short after the old file was removed, since Windows replaces
## in two steps), then the previous good copy
static func candidates(path: String) -> PackedStringArray:
	var found: PackedStringArray = []
	if FileAccess.file_exists(path):
		found.append(path)
	elif FileAccess.file_exists(path + TEMP_SUFFIX):
		found.append(path + TEMP_SUFFIX)
	if FileAccess.file_exists(path + BACKUP_SUFFIX):
		found.append(path + BACKUP_SUFFIX)
	return found

## Whether [param path] or any copy of it exists
static func exists(path: String) -> bool:
	return not candidates(path).is_empty()

## Deletes the file and its temp and backup copies
static func remove(path: String) -> void:
	for file: String in [path, path + TEMP_SUFFIX, path + BACKUP_SUFFIX]:
		if FileAccess.file_exists(file):
			DirAccess.remove_absolute(file)

static func _swap_in(path: String) -> Error:
	if FileAccess.file_exists(path):
		# Copy rather than move, so the real file is never missing
		var _err: Error = DirAccess.copy_absolute(path, path + BACKUP_SUFFIX)
	return DirAccess.rename_absolute(path + TEMP_SUFFIX, path)
