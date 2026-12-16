#!/usr/bin/env python3
"""Extract one version's release notes from Kino's cumulative changelog."""
import argparse
from pathlib import Path
import re

from versioning import version as validate_version

ROOT = Path(__file__).resolve().parent.parent


def release_notes(changelog, version):
    validate_version(version)
    headings = list(re.finditer(r"(?m)^# Kino ([0-9]+\.[0-9]+\.[0-9]+)[ \t]*$", changelog))
    matches = [i for i, heading in enumerate(headings) if heading[1] == version]
    if len(matches) != 1:
        raise ValueError(f"Expected exactly one changelog section for Kino {version}")
    index = matches[0]
    end = headings[index + 1].start() if index + 1 < len(headings) else len(changelog)
    lines = changelog[headings[index].end():end].strip().splitlines()
    while lines and (not lines[-1].strip() or lines[-1].strip() == "---"):
        lines.pop()
    notes = "\n".join(lines).strip()
    if not notes:
        raise ValueError(f"The changelog section for Kino {version} is empty")
    return notes + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    args = parser.parse_args()
    print(release_notes((ROOT / "CHANGELOG.md").read_text(), args.version), end="")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as exc:
        raise SystemExit(f"Release notes failed: {exc}")
