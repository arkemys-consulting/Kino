#!/usr/bin/env python3
"""Synthetic package manager: writes only inside its isolated test directory."""
import json
import os
from pathlib import Path
import sys
import time

mode = Path(sys.argv[0]).name
root = Path(sys.argv[0]).parent.parent
args = sys.argv[1:]
with (root / "calls.jsonl").open("a") as log:
    log.write(json.dumps({"args": args, "env": {k: os.environ.get(k) for k in ["HOMEBREW_NO_AUTO_UPDATE", "HOMEBREW_NO_ANALYTICS", "HOMEBREW_NO_INSTALL_CLEANUP", "NONINTERACTIVE"]}}) + "\n")
prefix = root / "Package é ' $()"
if args == ["--version"]:
    print("Unrelated program" if mode == "incompatible" else "Homebrew 5.0.0")
elif args == ["install", "--formula", "mkvtoolnix"]:
    if mode == "fail":
        print("Synthetic permission error", file=sys.stderr)
        sys.exit(7)
    if mode == "slow":
        time.sleep(1)
    (prefix / "bin").mkdir(parents=True, exist_ok=True)
    for name in ["mkvmerge", "mkvextract"]:
        file = prefix / "bin" / name
        if mode == "missing" and name == "mkvextract":
            file.unlink(missing_ok=True)
            continue
        text = "Wrong executable" if mode == "invalid" else name + " v104.0 (synthetic fixture)"
        file.write_text("#!/usr/bin/env python3\nprint(" + repr(text) + ")\n")
        file.chmod(0o755)
    print("Synthetic MKVToolNix package installed")
elif args == ["--prefix", "mkvtoolnix"]:
    print("relative/path" if mode == "bad-prefix" else prefix)
else:
    sys.exit(2)
