#!/usr/bin/env python3
"""Install the pinned native addons listed in scripts/native_addons.json.

Native SDKs run to hundreds of megabytes, so they stay out of git and are fetched
from their upstream releases at an exact version and checksum. Archives are cached
under ~/.cache/godot-native-addons, so reinstalling (or CI with a warm cache) needs
no network. Each entry copies `folders` from the archive's `root` into the project's
`dest` folder, which defaults to addons/ (iOS plugins go to ios/plugins/ instead).

    python3 scripts/install_addons.py          # install anything missing or outdated
    python3 scripts/install_addons.py --check  # exit 1 unless everything is installed
    python3 scripts/install_addons.py --force  # reinstall everything
"""
import argparse
import fnmatch
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import sys
import tempfile
import urllib.request
import zipfile

REPO = Path(__file__).resolve().parents[1]
MANIFEST = REPO / "scripts" / "native_addons.json"
CACHE = Path(os.environ.get("GODOT_ADDON_CACHE", Path.home() / ".cache" / "godot-native-addons"))
# Written into each installed folder so --check can tell a stale install from a current one
STAMP = ".native-addon"


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def fetch(addon):
    """Returns the cached archive for addon, downloading it on a cache miss."""
    CACHE.mkdir(parents=True, exist_ok=True)
    archive = CACHE / f"{addon['sha256']}.zip"
    if archive.is_file() and sha256(archive) == addon["sha256"]:
        return archive
    print(f"Downloading {addon['name']} {addon['version']}...", flush=True)
    partial = archive.with_suffix(".part")
    request = urllib.request.Request(addon["url"], headers={"User-Agent": "godot-native-addons"})
    with urllib.request.urlopen(request, timeout=300) as response, open(partial, "wb") as handle:
        shutil.copyfileobj(response, handle)
    actual = sha256(partial)
    if actual != addon["sha256"]:
        partial.unlink()
        raise RuntimeError(f"{addon['name']}: checksum mismatch (got {actual}). "
                           "Refusing to install; update native_addons.json deliberately.")
    partial.replace(archive)
    return archive


def stamp_for(addon):
    return json.dumps({"name": addon["name"], "version": addon["version"], "sha256": addon["sha256"]},
                      sort_keys=True)


def destination(addon, project):
    """The project folder an addon's folders are copied into."""
    return project / addon.get("dest", "addons")


def installed(addon, project):
    for folder in addon["folders"]:
        stamp = destination(addon, project) / folder / STAMP
        if not stamp.is_file() or stamp.read_text().strip() != stamp_for(addon):
            return False
    return True


def inside(path, root):
    """Whether path, with every symlink already on disk resolved, stays under root."""
    return os.path.realpath(path) == root or os.path.realpath(path).startswith(root + os.sep)


def extract(archive, destination):
    root = os.path.realpath(destination)
    with zipfile.ZipFile(archive) as bundle:
        for member in bundle.infolist():
            # Never trust archive paths to stay inside the destination
            parts = PurePosixPath(member.filename).parts
            if member.filename.startswith("/") or ".." in parts:
                raise RuntimeError(f"Unsafe path in archive: {member.filename}")
            target = destination / member.filename
            # Checked on disk, since an earlier member may be a symlink this path runs through
            if not inside(target.parent, root):
                raise RuntimeError(f"Archive path escapes through a symlink: {member.filename}")
            if member.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            mode = member.external_attr >> 16
            if (mode & 0o170000) == 0o120000:
                # Apple frameworks rely on symlinks (Versions/Current); keep them relative and inside
                link = bundle.read(member).decode()
                if link.startswith("/") or not inside(target.parent / link, root):
                    raise RuntimeError(f"Unsafe symlink in archive: {member.filename} -> {link}")
                if target.exists() or target.is_symlink():
                    target.unlink()
                os.symlink(link, target)
                continue
            with bundle.open(member) as source, open(target, "wb") as handle:
                shutil.copyfileobj(source, handle)
            if mode & 0o111:
                target.chmod(0o755)


def prune(folder, patterns):
    """Deletes files and directories under folder whose names match any pattern."""
    for path in sorted(folder.rglob("*"), key=lambda p: len(p.parts), reverse=True):
        if (path.exists() or path.is_symlink()) and any(fnmatch.fnmatch(path.name, p) for p in patterns):
            if path.is_dir() and not path.is_symlink():
                shutil.rmtree(path)
            else:
                path.unlink()


def install(addon, project):
    archive = fetch(addon)
    with tempfile.TemporaryDirectory(prefix="native-addon-") as scratch:
        scratch = Path(scratch)
        extract(archive, scratch)
        root = scratch / addon.get("root", "addons")
        for folder in addon["folders"]:
            source = root / folder
            if not source.is_dir():
                raise RuntimeError(f"{addon['name']}: {folder} is not in the archive")
            prune(source, addon.get("exclude", []))
            target = destination(addon, project) / folder
            if target.exists():
                shutil.rmtree(target)
            shutil.copytree(source, target, symlinks=True)
            for patch in addon.get("patches", []):
                if not patch["file"].startswith(folder + "/"):
                    continue
                path = destination(addon, project) / patch["file"]
                text = path.read_text()
                if patch["find"] not in text:
                    raise RuntimeError(f"{addon['name']}: patch target missing in {patch['file']}; "
                                       "the upstream release changed, so recheck the patch")
                path.write_text(text.replace(patch["find"], patch["replace"]))
            (target / STAMP).write_text(stamp_for(addon) + "\n")
    print(f"Installed {addon['name']} {addon['version']}: {', '.join(addon['folders'])}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="only verify the installed versions")
    parser.add_argument("--force", action="store_true", help="reinstall even when current")
    arguments = parser.parse_args()

    manifest = json.loads(MANIFEST.read_text())
    project = REPO / manifest["project"]
    missing = [addon for addon in manifest["addons"] if arguments.force or not installed(addon, project)]
    if arguments.check:
        for addon in missing:
            print(f"Missing or outdated: {addon['name']} {addon['version']}", file=sys.stderr)
        if missing:
            print("Run: python3 scripts/install_addons.py", file=sys.stderr)
        return 1 if missing else 0
    for addon in missing:
        install(addon, project)
    if not missing:
        print("Native addons are up to date.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
