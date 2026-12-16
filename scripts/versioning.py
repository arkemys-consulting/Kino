#!/usr/bin/env python3
"""Require an increasing app version/build for each commit; bump them together."""
import argparse
import json
import plistlib
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INFO = "Resources/Info.plist"
MANIFEST = "VitalsUpdate.json"

def manifest(info):
    return {"schemaVersion": 1, "id": "kino", "bundleIdentifier": info["CFBundleIdentifier"],
            "version": info["CFBundleShortVersionString"], "build": str(info["CFBundleVersion"]),
            "minimumSystemVersion": info["LSMinimumSystemVersion"]}

def validate_manifest(value, info):
    if value != manifest(info):
        raise ValueError("VitalsUpdate.json must match the app identity, version, build and minimum system version.")

def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", value):
        raise ValueError(f"Invalid semantic version: {value!r}")
    return tuple(map(int, value.split(".")))

def validate(new, old):
    if version(new["CFBundleShortVersionString"]) <= version(old["CFBundleShortVersionString"]):
        raise ValueError("Increase CFBundleShortVersionString before every commit, including documentation changes.")
    if not str(new["CFBundleVersion"]).isdigit() or int(new["CFBundleVersion"]) <= int(old["CFBundleVersion"]):
        raise ValueError("Increase CFBundleVersion before every commit.")

def bumped(info, part):
    result = dict(info)
    parts = list(version(info["CFBundleShortVersionString"]))
    if part in {"patch", "minor", "major"}:
        index = {"major": 0, "minor": 1, "patch": 2}[part]
        parts[index] += 1
        for i in range(index + 1, 3): parts[i] = 0
    else:
        parts = list(version(part))
    result["CFBundleShortVersionString"] = ".".join(map(str, parts))
    result["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + 1)
    validate(result, info)
    return result

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    check = sub.add_parser("check")
    check.add_argument("--base", default="HEAD^")
    check.add_argument("--staged", action="store_true")
    bump = sub.add_parser("bump")
    bump.add_argument("part", nargs="?", default="patch")
    args = parser.parse_args()
    if args.command == "bump":
        new = bumped(plistlib.loads((ROOT / INFO).read_bytes()), args.part)
        (ROOT / INFO).write_bytes(plistlib.dumps(new, sort_keys=False))
        (ROOT / MANIFEST).write_text(json.dumps(manifest(new), indent=2) + "\n")
        print(f"Kino {new['CFBundleShortVersionString']} (build {new['CFBundleVersion']})")
        return
    previous = subprocess.run(["git", "show", f"{args.base}:{INFO}"], cwd=ROOT, capture_output=True)
    old = plistlib.loads(previous.stdout) if previous.returncode == 0 else None
    if old is None:
        # Only a genuine root commit (or its unborn staged tree) has no baseline.
        # A shallow checkout must never silently weaken the normal version guard.
        shallow = subprocess.check_output(["git", "rev-parse", "--is-shallow-repository"], cwd=ROOT, text=True).strip()
        head = subprocess.run(["git", "rev-list", "--parents", "-n", "1", "HEAD"], cwd=ROOT, capture_output=True, text=True)
        initial = shallow == "false" and ((args.staged and args.base == "HEAD" and head.returncode != 0)
                  or (not args.staged and args.base == "HEAD^" and head.returncode == 0 and len(head.stdout.split()) == 1))
        if not initial:
            raise ValueError("Missing version baseline; fetch the parent commit before checking versions.")
    raw = subprocess.check_output(["git", "show", f":{INFO}"], cwd=ROOT) if args.staged else (ROOT / INFO).read_bytes()
    new = plistlib.loads(raw)
    if old is not None:
        validate(new, old)
    else:
        version(new["CFBundleShortVersionString"])
        if not str(new["CFBundleVersion"]).isdigit() or int(new["CFBundleVersion"]) < 1:
            raise ValueError("Initial build must be a positive integer.")
    metadata = subprocess.check_output(["git", "show", f":{MANIFEST}"], cwd=ROOT) if args.staged else (ROOT / MANIFEST).read_bytes()
    validate_manifest(json.loads(metadata), new)
    if old is None:
        print(f"Initial public version: {new['CFBundleShortVersionString']} (build {new['CFBundleVersion']})")
    else:
        print(f"Version increased: {old['CFBundleShortVersionString']} → {new['CFBundleShortVersionString']}")

if __name__ == "__main__":
    try: main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as exc:
        raise SystemExit(f"Version check failed: {exc}\nRun: python3 scripts/versioning.py bump patch\nThen stage Resources/Info.plist with your changes.")
