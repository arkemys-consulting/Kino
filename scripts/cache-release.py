#!/usr/bin/env python3
"""Cache a verified published release, then advance the local Vitals publication ref."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
REPO = "arkemys-consulting/Kino"

def run(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True)

def gh(*args):
    return json.loads(run("gh", *args))

def sha256(file):
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", required=True)
    args = parser.parse_args()
    commit = args.commit
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Use the exact full commit SHA")
    manifest = json.loads(run("git", "show", f"{commit}:VitalsUpdate.json"))
    info = plistlib.loads(subprocess.check_output(["git", "show", f"{commit}:Resources/Info.plist"], cwd=ROOT))
    from versioning import validate_manifest
    validate_manifest(manifest, info)
    version = manifest["version"]
    tag = "v" + version
    release = gh("release", "view", tag, "--repo", REPO, "--json", "tagName,isDraft,isPrerelease,assets,url")
    if release["isDraft"] or release["isPrerelease"] or release["tagName"] != tag:
        raise ValueError("The matching stable release is not published")
    ref = gh("api", f"repos/{REPO}/git/ref/tags/{tag}")["object"]
    while ref["type"] == "tag":
        ref = gh("api", f"repos/{REPO}/git/tags/{ref['sha']}")["object"]
    if ref["type"] != "commit" or ref["sha"] != commit:
        raise ValueError("Release tag does not identify the requested commit")
    runs = gh("run", "list", "--repo", REPO, "--commit", commit, "--limit", "30", "--json", "databaseId,headSha,headBranch,event,status,conclusion,workflowName")
    verified = [r for r in runs if r["headSha"] == commit and r["headBranch"] == "main" and r["event"] == "push" and r["workflowName"] == "Build macOS app" and r["status"] == "completed" and r["conclusion"] == "success"]
    if not verified:
        raise ValueError("The main-branch release workflow has not completed successfully")
    cache = ROOT / "Livraison" / "releases"
    cache.mkdir(parents=True, exist_ok=True)
    target = cache / version
    archive = f"Kino-{version}-arm64.zip"
    names = {f"Kino-{version}-arm64.{ext}{suffix}" for ext in ("zip", "dmg") for suffix in ("", ".sha256")}
    legacy_archive = f"Kino-{version}-universal.zip"
    names |= {legacy_archive, legacy_archive + ".sha256"}
    with tempfile.TemporaryDirectory(prefix=".kino-release-", dir=cache) as tmp:
        stage = Path(tmp)
        run("gh", "release", "download", tag, "--repo", REPO, "--dir", str(stage))
        assets = {a["name"]: a for a in release["assets"]}
        if set(assets) != names:
            raise ValueError("Release must contain four ARM64 assets and two legacy updater aliases")
        for name in sorted(names):
            file = stage / name
            digest = sha256(file)
            asset = assets[name]
            if file.stat().st_size != asset["size"] or asset.get("digest") != "sha256:" + digest:
                raise ValueError("GitHub asset size/digest mismatch: " + name)
            if not name.endswith(".sha256"):
                if (stage / (name + ".sha256")).read_text().split() != [digest, name]:
                    raise ValueError("Checksum sidecar mismatch: " + name)
        if sha256(stage / legacy_archive) != sha256(stage / archive):
            raise ValueError("Legacy updater alias must have the identical ARM64 payload")
        run("/usr/bin/ditto", "-x", "-k", str(stage / archive), str(stage / "unpacked"))
        app = stage / "unpacked/Kino.app"
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
        built = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        validate_manifest(manifest, built)
        if built.get("CFBundleExecutable") != "Kino":
            raise ValueError("Wrong app executable")
        helper = app / "Contents/MacOS/maj-kino"
        signature = subprocess.run(["/usr/bin/codesign", "--display", "--verbose=2", str(helper)], check=True, text=True, capture_output=True)
        if "Identifier=fr.arkemys.kino.updater" not in (signature.stdout + signature.stderr).splitlines():
            raise ValueError("Wrong helper signing identifier")
        if json.loads((app / "Contents/Resources/VitalsUpdate.json").read_text()) != manifest:
            raise ValueError("Embedded manifest mismatch")
        for binary in ("MacOS/Kino", "MacOS/maj-kino", "Helpers/bdinfo-rs", "Helpers/kino-bluray", "Helpers/mediainfo"):
            if run("/usr/bin/lipo", "-archs", str(app / "Contents" / binary)).split() != ["arm64"]:
                raise ValueError("Executable must contain only ARM64: " + binary)
        if run(str(app / "Contents/Helpers/kino-bluray"), "--version").strip() != "Kino Blu-ray worker 1":
            raise ValueError("Included Blu-ray worker mismatch")
        bundled = app / "Contents/Resources/ThirdParty"
        media = json.loads((bundled / "MediaInfo.json").read_text())
        if sha256(bundled / media["archive"]) != media["archiveSHA256"]:
            raise ValueError("Included MediaInfo archive mismatch")
        if "MediaInfoLib - v" + media["version"] not in run(str(app / "Contents/Helpers/mediainfo"), "--Version"):
            raise ValueError("Included MediaInfo version mismatch")
        metadata = json.loads((bundled / "BDInfo.json").read_text())
        if sha256(bundled / metadata["sourceArchive"]) != metadata["sourceArchiveSHA256"]:
            raise ValueError("Included bdinfo-rs source archive mismatch")
        if run(str(app / "Contents/Helpers/bdinfo-rs"), "--version").strip() != "bdinfo-rs " + metadata["version"]:
            raise ValueError("Included bdinfo-rs version mismatch")
        receipt = {**manifest, "commit": commit, "archive": archive, "sha256": sha256(stage / archive), "size": (stage / archive).stat().st_size,
                   "release": release["url"], "workflowRun": verified[0]["databaseId"], "verifiedAt": datetime.datetime.now(datetime.timezone.utc).isoformat()}
        (stage / "VerifiedRelease.json").write_text(json.dumps(receipt, indent=2) + "\n")
        if target.exists():
            existing = json.loads((target / "VerifiedRelease.json").read_text())
            if any(existing.get(k) != receipt[k] for k in set(manifest) | {"commit", "sha256", "size", "archive", "release"}):
                raise ValueError("An incompatible cache already occupies this version")
            # Reverify all existing assets before exposing an existing cache again.
            for name in names:
                if sha256(target / name) != sha256(stage / name):
                    raise ValueError("Existing cache was modified: " + name)
        else:
            os.rename(stage, target)
            # TemporaryDirectory's old path no longer exists; target is the immutable cache.
        previous = subprocess.run(["git", "rev-parse", "--verify", "refs/kino/published"], cwd=ROOT, text=True, capture_output=True)
        if previous.returncode == 0:
            old = previous.stdout.strip()
            if subprocess.run(["git", "merge-base", "--is-ancestor", old, commit], cwd=ROOT).returncode != 0:
                raise ValueError("Publication ref cannot move backwards or to a different history")
            run("git", "update-ref", "refs/kino/published", commit, old)
        else:
            run("git", "update-ref", "refs/kino/published", commit, "0" * 40)
        print(f"Kino {version}: verified cache ready at {target}; refs/kino/published = {commit}")

if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as exc:
        raise SystemExit(f"Kino publication cache failed: {exc}")
