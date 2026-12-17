#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = ["dmgbuild==1.6.7"]
# ///
"""Package the signed Xcode build and verify the read-only installation volume."""

import hashlib
import plistlib
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

from dmgbuild import build_dmg


SCRIPTS = Path(__file__).resolve().parent
DIST = SCRIPTS.parent / "dist"
APP = DIST / "FileLane.app"


def verify_image(image):
    subprocess.run(["hdiutil", "verify", image], check=True, stdout=subprocess.DEVNULL)
    # Let macOS choose an allowed, unique mount point even on external build drives.
    result = subprocess.check_output(
        ["hdiutil", "attach", "-plist", "-nobrowse", "-noautoopen", "-readonly", image]
    )
    entities = plistlib.loads(result)["system-entities"]
    mount = next(Path(e["mount-point"]) for e in entities if "mount-point" in e)
    try:
        if (mount / "Applications").readlink() != Path("/Applications"):
            raise ValueError("Incorrect Applications shortcut")
        subprocess.run([SCRIPTS / "verify-app.sh", mount / APP.name], check=True)
        subprocess.run(["diff", "-qr", APP, mount / APP.name], check=True)
    finally:
        subprocess.run(["hdiutil", "detach", mount], check=True)


def main():
    subprocess.run([SCRIPTS / "verify-app.sh", APP], check=True)
    with (APP / "Contents/Info.plist").open("rb") as f:
        version = plistlib.load(f)["CFBundleShortVersionString"]
    archs = subprocess.check_output(
        ["lipo", "-archs", APP / "Contents/MacOS/FileLane"], text=True
    ).split()
    arch = archs[0] if len(archs) == 1 else "universal"
    output = DIST / f"FileLane-{version}-{arch}.dmg"
    with TemporaryDirectory(prefix=".dmg-", dir=DIST) as directory:
        work = Path(directory)
        subprocess.run(["xcrun", "swift", SCRIPTS / "dmg-background.swift", work], check=True)
        image = work / output.name
        build_dmg(str(image), "FileLane", settings={
            "format": "UDZO",
            # Don't hide the extension. FinderInfo on the bundle breaks strict signing checks.
            "files": [str(APP)],
            "symlinks": {"Applications": "/Applications"},
            "icon": str(APP / "Contents/Resources/AppIcon.icns"),
            "background": str(work / "background.png"),
            "window_rect": ((220, 160), (660, 400)),
            "icon_locations": {APP.name: (156, 134), "Applications": (504, 134)},
            "icon_size": 120,
            "text_size": 14,
        })
        verify_image(image)
        digest = hashlib.sha256(image.read_bytes()).hexdigest()
        image.replace(output)
        output.with_suffix(".dmg.sha256").write_text(f"{digest}  {output.name}\n")
    print(output)


if __name__ == "__main__":
    main()
