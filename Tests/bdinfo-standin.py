#!/usr/bin/env python3
"""Synthetic CLI contract fixture. Does not analyse media or decrypt anything."""
import json
from pathlib import Path
import sys
import time

mode = Path(sys.argv[0]).name
args = sys.argv[1:]
if args == ["--version"]:
    print("0.8.0.0" if mode == "classic" else "bdinfo-rs 5.0.0")
    sys.exit(0)
if args == ["--help"]:
    print("Unrelated program" if mode == "incompatible" else "Usage: bdinfo-rs [OPTIONS] <BD_PATH> [REPORT_DEST]\n--mpls --whole --show-short-playlists --show-looping-playlists")
    sys.exit(255 if mode == "bad-help" else 0)
if mode == "fail":
    print("Synthetic source read error", file=sys.stderr)
    sys.exit(7)
if mode == "slow":
    print("Scanning fixture…", flush=True)
    time.sleep(30)
source, output = Path(args[-2]), Path(args[-1])
if mode == "empty":
    sys.exit(0)
report = output / "BDINFO.Fixture.txt"
if mode == "symlink":
    report.symlink_to(source / "sentinel.txt")
elif mode == "invalid":
    report.write_text("unrelated text")
elif mode == "oversize":
    with report.open("wb") as stream:
        stream.truncate(8_000_001)
else:
    report.write_text("Disc Size: 123 bytes\nPLAYLIST REPORT:\nVIDEO:\nAUDIO:\nSUBTITLES:\n" + json.dumps(args, ensure_ascii=False) + ("\nWARNING: Synthetic read warning" if mode == "warning" else ""), encoding="utf-8")
print("Synthetic analysis finished", flush=True)
sys.exit(3 if mode == "warning" else 0)
