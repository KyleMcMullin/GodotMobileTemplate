#!/usr/bin/env python3
"""Collect translatable text into localization/messages.pot and report gaps in each .po.

Godot can generate a POT from the editor (Project Settings > Localization > POT
Generation), but not headless. This does the same from the command line so CI can check
that every language covers every string:

    python3 scripts/update_translations.py           # rewrite the .pot, list gaps
    python3 scripts/update_translations.py --merge   # also append missing entries to each .po
    python3 scripts/update_translations.py --check   # exit 1 if any .po has gaps (CI)

Collected: text, placeholder_text, tooltip_text and title in .tscn/.tres files; string
literals passed to tr(), atr() and tr_n() in .gd files; and, when .dialogue files exist,
their lines and responses (Dialogue Manager uses the text itself as the key). Anything
under addons/ is skipped. A Control with auto_translate_mode = 2 (disabled) is skipped.
"""
import argparse
import os
import re
import sys
from collections import OrderedDict
from pathlib import Path

SCENE_PROPERTIES = ("text", "placeholder_text", "tooltip_text", "title")
SKIP_DIRS = {"addons", ".godot", ".git", "build", "android", "tests"}


def project_dir():
    repo = Path(__file__).resolve().parents[1]
    override = os.environ.get("PROJECT_PATH")
    if override:
        return repo / override
    for child in sorted(repo.iterdir()):
        if (child / "project.godot").is_file():
            return child
    raise SystemExit("No Godot project found next to scripts/")


def read_godot_string(source, start):
    """Parses a "..." literal starting at source[start] == '"'. Returns (value, end)."""
    out = []
    i = start + 1
    while i < len(source):
        char = source[i]
        if char == "\\" and i + 1 < len(source):
            nxt = source[i + 1]
            out.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}.get(nxt, "\\" + nxt))
            i += 2
            continue
        if char == '"':
            return "".join(out), i + 1
        out.append(char)
        i += 1
    raise ValueError("unterminated string")


def worth_translating(text):
    return bool(re.search(r"[A-Za-z]", text))


def scan_scene(path, relative, add):
    source = path.read_text(encoding="utf-8")
    # Split into [node ...] sections so a disabled auto_translate_mode skips its node
    for section in re.split(r"(?m)^(?=\[)", source):
        if re.search(r"(?m)^auto_translate_mode\s*=\s*2\s*$", section):
            continue
        for prop in SCENE_PROPERTIES:
            for found in re.finditer(r'(?m)^%s\s*=\s*"' % prop, section):
                value, _ = read_godot_string(section, found.end() - 1)
                if worth_translating(value):
                    add(value, relative)


TR_CALL = re.compile(r'\b(?:tr|atr|tr_n|atr_n)\(\s*"')


def scan_script(path, relative, add):
    source = path.read_text(encoding="utf-8")
    for found in TR_CALL.finditer(source):
        value, end = read_godot_string(source, found.end() - 1)
        if worth_translating(value):
            add(value, relative)
        # tr_n("one", "many", n): the plural is its own msgid here, kept simple
        rest = re.match(r'\s*,\s*"', source[end:])
        if found.group(0).startswith(("tr_n", "atr_n")) and rest:
            plural, _ = read_godot_string(source, end + rest.end() - 1)
            if worth_translating(plural):
                add(plural, relative)


DIALOGUE_SKIP = re.compile(r"^(~|=>|=><|do |set |if |elif |else|while |match |when |import |using |#)")


def strip_dialogue_markup(text):
    text = re.sub(r"\[ID:[^\]]*\]", "", text)
    text = re.sub(r"\[#[^\]]*\]", "", text)
    text = re.sub(r"\s+\[if [^\]]*\]$", "", text)
    text = re.sub(r"\s*=>.*$", "", text)
    return text.strip()


# Calls in dialogue whose first string argument is shown to players, e.g. a visual novel's
# do chapter("Arrival"). The game translates these itself when it shows them.
DIALOGUE_TEXT_CALLS = re.compile(r'\b(?:tr|chapter)\(\s*"((?:[^"\\]|\\.)*)"')


def scan_dialogue(path, relative, add):
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith(("do ", "set ")):
            for found in DIALOGUE_TEXT_CALLS.finditer(line):
                add_if(found.group(1), relative, add)
        if not line or DIALOGUE_SKIP.match(line):
            continue
        if line.startswith("- "):
            add_if(strip_dialogue_markup(line[2:]), relative, add)
            continue
        speaker = re.match(r"^([^:{}\[\]]+):\s*(.+)$", line)
        if speaker:
            add_if(speaker.group(1).strip(), relative, add)
            add_if(strip_dialogue_markup(speaker.group(2)), relative, add)
        else:
            add_if(strip_dialogue_markup(line), relative, add)


def add_if(text, relative, add):
    if text and worth_translating(text):
        add(text, relative)


def collect(project):
    strings = OrderedDict()

    def add(text, relative):
        strings.setdefault(text, [])
        if relative not in strings[text]:
            strings[text].append(relative)

    for path in sorted(project.rglob("*")):
        parts = set(path.relative_to(project).parts[:-1])
        if parts & SKIP_DIRS or not path.is_file():
            continue
        relative = "res://" + path.relative_to(project).as_posix()
        if path.suffix in (".tscn", ".tres"):
            scan_scene(path, relative, add)
        elif path.suffix == ".gd":
            scan_script(path, relative, add)
        elif path.suffix == ".dialogue":
            scan_dialogue(path, relative, add)
    return strings


def po_escape(text):
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")


def po_quote(text):
    if "\n" in text.rstrip("\n"):
        lines = text.split("\n")
        chunks = [po_escape(line + "\n") for line in lines[:-1]] + ([po_escape(lines[-1])] if lines[-1] else [])
        return '""\n' + "\n".join('"%s"' % chunk for chunk in chunks)
    return '"%s"' % po_escape(text)


def write_pot(path, strings):
    lines = [
        'msgid ""',
        'msgstr ""',
        '"Content-Type: text/plain; charset=UTF-8\\n"',
        '"Content-Transfer-Encoding: 8-bit\\n"',
        "",
    ]
    for text, references in strings.items():
        for reference in references:
            lines.append("#: " + reference)
        lines.append("msgid " + po_quote(text))
        lines.append('msgstr ""')
        lines.append("")
    path.write_text("\n".join(lines), encoding="utf-8")


def unquote_po(chunks):
    value = "".join(chunks)
    return re.sub(r'\\(.)', lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), value)


def read_po(path):
    """Returns {msgid: msgstr} for every entry in a .po file."""
    entries = {}
    msgid, msgstr, current = None, None, None
    for raw in path.read_text(encoding="utf-8").splitlines() + [""]:
        line = raw.strip()
        if line.startswith("msgid "):
            if msgid is not None:
                entries[unquote_po(msgid)] = unquote_po(msgstr or [])
            msgid, msgstr, current = [line[7:-1]], None, "id"
        elif line.startswith("msgstr "):
            msgstr, current = [line[8:-1]], "str"
        elif line.startswith('"') and current:
            (msgid if current == "id" else msgstr).append(line[1:-1])
        elif not line or line.startswith("#"):
            current = None if not line else current
    if msgid is not None:
        entries[unquote_po(msgid)] = unquote_po(msgstr or [])
    entries.pop("", None)
    return entries


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--merge", action="store_true", help="append missing entries to each .po")
    parser.add_argument("--check", action="store_true", help="exit 1 if a .po misses strings; writes nothing")
    args = parser.parse_args()

    project = project_dir()
    folder = project / "localization"
    folder.mkdir(exist_ok=True)
    strings = collect(project)
    if not args.check:
        write_pot(folder / "messages.pot", strings)
        print("Wrote %d strings to %s" % (len(strings), (folder / "messages.pot").relative_to(project.parent)))

    gaps = 0
    for po in sorted(folder.glob("*.po")):
        existing = read_po(po)
        missing = [text for text in strings if not existing.get(text)]
        untranslated_new = [text for text in strings if text not in existing]
        gaps += len(missing)
        status = "complete" if not missing else "%d missing" % len(missing)
        print("  %s: %s" % (po.name, status))
        for text in missing[:20]:
            print("    - " + text.replace("\n", "\\n")[:80])
        if len(missing) > 20:
            print("    ... and %d more" % (len(missing) - 20))
        if args.merge and untranslated_new:
            with po.open("a", encoding="utf-8") as handle:
                for text in untranslated_new:
                    handle.write("\n#: %s\nmsgid %s\nmsgstr \"\"\n" % (strings[text][0], po_quote(text)))
    if args.check and gaps:
        sys.exit(1)


if __name__ == "__main__":
    main()
