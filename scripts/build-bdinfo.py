#!/usr/bin/env python3
"""Build the included ARM64 bdinfo-rs from pinned, offline source."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parent.parent

def main():
    build, contents = map(lambda p: Path(p).resolve(), sys.argv[1:])
    third = ROOT / "ThirdParty"
    metadata = json.loads((third / "BDInfo.json").read_text())
    archive = third / metadata["sourceArchive"]
    if hashlib.sha256(archive.read_bytes()).hexdigest() != metadata["sourceArchiveSHA256"]:
        raise ValueError("bdinfo-rs source archive checksum mismatch")
    workspace = build / "bdinfo-source"
    stamp = workspace / "source-sha256"
    if not stamp.exists() or stamp.read_text() != metadata["sourceArchiveSHA256"]:
        if workspace.exists():
            shutil.rmtree(workspace)
        workspace.mkdir(parents=True)
        with tarfile.open(archive, "r:gz") as source:
            for item in source.getmembers():
                path = Path(item.name)
                if path.is_absolute() or ".." in path.parts or not (item.isdir() or item.isfile()):
                    raise ValueError("Unexpected source archive entry")
            source.extractall(workspace, **({"filter": "data"} if hasattr(tarfile, "data_filter") else {}))
        stamp.write_text(metadata["sourceArchiveSHA256"])
    source = workspace / ("bdinfo-rs-" + metadata["version"])
    env = dict(os.environ, MACOSX_DEPLOYMENT_TARGET="13.0", CARGO_TARGET_DIR=str(build / "bdinfo-target"))
    env.pop("RUSTFLAGS", None)
    env.pop("CARGO_ENCODED_RUSTFLAGS", None)
    subprocess.run(["cargo", "+" + metadata["rustToolchain"], "build", "--offline", "--locked", "--release", "--target", metadata["target"]], cwd=source, env=env, check=True)
    executable = build / "bdinfo-target" / metadata["target"] / "release/bdinfo-rs"
    if subprocess.check_output(["/usr/bin/lipo", "-archs", str(executable)], text=True).split() != ["arm64"]:
        raise ValueError("bdinfo-rs must contain only ARM64")
    helpers = contents / "Helpers"
    helpers.mkdir(parents=True, exist_ok=True)
    shutil.copy2(executable, helpers / "bdinfo-rs")
    resources = contents / "Resources/ThirdParty"
    if resources.exists():
        shutil.rmtree(resources)
    shutil.copytree(third, resources)
    print("Included bdinfo-rs " + metadata["version"] + " (ARM64), sources and notices")

if __name__ == "__main__":
    main()
