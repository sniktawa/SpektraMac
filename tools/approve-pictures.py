#!/usr/bin/env python3
"""Approves the pictures the picture tests (AppTests/PictureTests.swift) attached as new to a run's result bundle:
tools/approve-pictures.py <the Logs folder tools/test.sh printed>/Fast.xcresult

Each becomes AppTests/Approved/<its name>.png, in place of the one there. Look at them first: the result bundle holds
each one's approved picture and difference too, and Xcode shows them in its test report.
"""
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

if len(sys.argv) != 2:
    sys.exit("usage: tools/approve-pictures.py <the Logs folder tools/test.sh printed>/Fast.xcresult")
approved = Path(__file__).resolve().parent.parent / "AppTests/Approved"
approved.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory() as exported:
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", sys.argv[1], "--output-path", exported],
                   check=True, capture_output=True)
    names = []
    for test in json.loads((Path(exported) / "manifest.json").read_text()):
        for attachment in test["attachments"]:
            # "new photo-dark", as Swift Testing names it in the bundle: "new photo-dark_0_<UUID>.png".
            if match := re.fullmatch(r"new (.+)_\d+_[0-9A-F-]+\.png", attachment["suggestedHumanReadableName"]):
                shutil.copyfile(Path(exported) / attachment["exportedFileName"], approved / f"{match[1]}.png")
                names.append(match[1])
print(f"Approved {len(names)} pictures in {approved}: {', '.join(sorted(names)) or 'none'}")
