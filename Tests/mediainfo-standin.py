#!/usr/bin/env python3
"""Synthetic MediaInfo failures and cancellation, never decodes user media."""
from pathlib import Path
import sys
import time

base = Path(__file__).resolve().parent
mode = (base / "mode").read_text().strip()
if sys.argv[1:] == ["--Version"]:
    print("Another tool" if mode == "wrong-version" else "MediaInfo Command line\nMediaInfoLib - v26.10")
    sys.exit(0)
assert sys.argv[1:3] == ["--Output=TEXT", "--Language="]
(base / "started").write_text("yes")
if mode == "slow":
    while True:
        time.sleep(0.05)
if mode == "error":
    print("Synthetic read failure", file=sys.stderr)
    sys.exit(1)
if mode == "invalid":
    print("Not a report")
    sys.exit(0)
if mode == "oversized":
    print("General\nFormat : Matroska\n" + "x" * 8_100_000)
    sys.exit(0)
if mode == "changed":
    with Path(sys.argv[-1]).open("ab") as target:
        target.write(b"changed")
print("General\nComplete name : " + sys.argv[-1] + "\nFormat : Matroska\n\nVideo\nFormat : AVC\n")
