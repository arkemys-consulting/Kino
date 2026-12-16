#!/usr/bin/env python3
"""Include the checksum-pinned ARM64 slice of the official MediaInfo CLI."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parent.parent

def main():
    contents = Path(sys.argv[1]).resolve()
    third = ROOT / "ThirdParty"
    metadata = json.loads((third / "MediaInfo.json").read_text())
    archive = third / metadata["archive"]
    if hashlib.sha256(archive.read_bytes()).hexdigest() != metadata["archiveSHA256"]:
        raise ValueError("MediaInfo archive checksum mismatch")
    with tarfile.open(archive, "r:gz") as source:
        members = source.getmembers()
        if len(members) != 1 or members[0].name != "mediainfo" or not members[0].isfile():
            raise ValueError("Invalid MediaInfo payload")
        data = source.extractfile(members[0]).read()
    if hashlib.sha256(data).hexdigest() != metadata["executableSHA256"]:
        raise ValueError("MediaInfo executable checksum mismatch")
    helper = contents / "Helpers/mediainfo"
    helper.parent.mkdir(parents=True, exist_ok=True)
    helper.write_bytes(data)
    helper.chmod(0o755)
    if subprocess.check_output(["/usr/bin/lipo", "-archs", str(helper)], text=True).split() != ["arm64"]:
        raise ValueError("MediaInfo must contain only ARM64")
    dependencies = subprocess.check_output(["/usr/bin/otool", "-L", str(helper)], text=True).splitlines()[1:]
    if any(not line.strip().startswith(("/usr/lib/", "/System/Library/")) for line in dependencies):
        raise ValueError("MediaInfo has an external runtime dependency")
    if "MediaInfoLib - v" + metadata["version"] not in subprocess.check_output([str(helper), "--Version"], text=True):
        raise ValueError("MediaInfo version mismatch")
    print("Included MediaInfo " + metadata["version"] + " (ARM64)")

if __name__ == "__main__":
    main()
