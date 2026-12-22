#!/usr/bin/env python3
"""Run against a fresh project copy and disposable user data, never real saves."""
import json
from contextlib import ExitStack
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


# Addon errors Godot 4.8 started reporting, matched by exact line and only while that addon is
# installed, so nothing else slips past. Delete an entry once its addon ships a 4.8 fix.
KNOWN_ADDON_ERRORS = {
    "GodotApplePluginsRuntime": [
        # build-a66f619: 4.8 won't let a GDExtension shadow Object.disconnect, so only
        # GKMatch.disconnect goes unbound. Nothing in this project uses GKMatch.
        r"^ERROR: Object 'GKMatch' already has member 'disconnect'\.$",
        # Its Linux stubs (CI) bind members after 4.8 locks a class, and report every class the
        # editor touches as Apple-only. Generic wording, so an install-time guard is all we have.
        r'^ERROR: Condition "init_state != InitState::MUTABLE" is true\.(?: Returning: false)?$',
        r"^ERROR: GodotApplePlugins stub: \w+ is only available on Apple platforms\. "
        r"This generated library only preserves the documented API surface\.$",
    ],
}


def main():
    repo = Path(__file__).resolve().parents[1]
    project = repo / os.environ.get("PROJECT_PATH", "godot-mobile-template")
    godot = os.environ.get("GODOT_BIN") or shutil.which("godot")
    # The project targets 4.8; a newer editor would upgrade it during the import step
    for app in ("Godot.app", "Godot 4.8.app"):
        if not godot and Path(f"/Applications/{app}/Contents/MacOS/Godot").exists():
            godot = f"/Applications/{app}/Contents/MacOS/Godot"
    if not godot:
        raise RuntimeError("Godot not found. Set GODOT_BIN=/path/to/godot")
    if not (project / "project.godot").is_file():
        raise RuntimeError(f"No project.godot in {project}")

    # Untranslated text falls back to English, so gaps warn rather than fail, unless
    # STRICT_TRANSLATIONS=1 (e.g. in a release pipeline)
    translations = subprocess.run([sys.executable, str(repo / "scripts" / "update_translations.py"), "--check"],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if translations.returncode:
        print("Translations have gaps (python3 scripts/update_translations.py --merge, then translate):")
        print(translations.stdout, end="", flush=True)
        if os.environ.get("STRICT_TRANSLATIONS") == "1":
            raise RuntimeError("Translations are incomplete")

    with tempfile.TemporaryDirectory(prefix="godot-template-tests-") as temporary, ExitStack() as cleanup:
        scratch = Path(temporary).resolve()
        clone = scratch / "project"
        def ignore(directory, names):
            excluded = {".godot", ".git", "reports", ".DS_Store"}
            if Path(directory) == project:
                excluded.update({"android", "build"})
            return excluded.intersection(names)

        shutil.copytree(project, clone, ignore=ignore)
        # Only the copy uses this directory. No real saves are moved or deleted.
        if sys.platform == "darwin":
            data_home = Path.home() / "Library/Application Support"
        elif sys.platform == "win32":
            data_home = Path(os.environ["APPDATA"])
        else:
            data_home = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share"))
        data_home.mkdir(parents=True, exist_ok=True)
        user_dir = Path(cleanup.enter_context(tempfile.TemporaryDirectory(
            prefix="godot-template-user-", dir=data_home))).resolve()
        custom_dir = user_dir.name
        (clone / "override.cfg").write_text(
            '[application]\nconfig/use_custom_user_dir=true\n'
            f'config/custom_user_dir_name={json.dumps(custom_dir)}\n'
        )
        environment = dict(os.environ, TEMPLATE_TEST_USER_DIR=str(user_dir))
        known_errors = [pattern for folder, patterns in KNOWN_ADDON_ERRORS.items()
                        if (clone / "addons" / folder).is_dir() for pattern in patterns]
        command = [godot, "--headless", "--path", str(clone),
                   "--log-file", str(scratch / "godot.log")]

        def run(arguments, timeout=120):
            result = subprocess.run(command + arguments, env=environment,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=timeout)
            # Godot can exit 0 on a script/resource error; treat those as failures.
            output = result.stdout
            for known in known_errors:
                output = re.sub(known, "", output, flags=re.M)
            if result.returncode or re.search(r"(?:SCRIPT ERROR:|ERROR:|FAIL:)", output):
                print(result.stdout, end="", flush=True)
                raise RuntimeError(f"Godot check failed (exit {result.returncode})")
            print("Fresh editor import passed." if "--editor" in arguments else result.stdout,
                  flush=True)

        run(["--editor", "--import", "--quit"])
        run(["--scene", "res://tests/template_smoke.tscn"])
        run(["--scene", "res://tests/core_checks.tscn"])
        if (clone / "addons/gdUnit4").is_dir():
            targets = sys.argv[1:] or ["res://tests/unit"]
            arguments = ["--script", "res://addons/gdUnit4/bin/GdUnitCmdTool.gd",
                         "--ignoreHeadlessMode"]
            for target in targets:
                arguments += ["--add", target]
            run(arguments, timeout=600)
        elif sys.argv[1:]:
            raise RuntimeError("Subset arguments require gdUnit4; template checks passed")
        print("Template checks passed using a fresh import and disposable user data.")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
