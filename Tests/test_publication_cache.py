"""Verify publication gating with a fake GitHub service and real signed app assets."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent

class PublicationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="kino-cache-tests-", dir=os.environ.get("TMPDIR"))
        cls.base = Path(cls.tmp.name)
        cls.repo = cls.base / "repo"
        (cls.repo / "scripts").mkdir(parents=True)
        (cls.repo / "Resources").mkdir()
        for file in ("VitalsUpdate.json", "Resources/Info.plist", "scripts/cache-release.py", "scripts/versioning.py"):
            shutil.copyfile(ROOT / file, cls.repo / file)
        cls.manifest = json.loads((cls.repo / "VitalsUpdate.json").read_text())
        cls.version = cls.manifest["version"]
        subprocess.run(["git", "init", "-q", str(cls.repo)], check=True)
        subprocess.run(["git", "-C", str(cls.repo), "add", "."], check=True)
        cls.git_commit("fixture")
        cls.commit = cls.git("rev-parse", "HEAD").stdout.strip()
        cls.assets = cls.base / "assets"
        cls.assets.mkdir()
        cls.zip_name = f"Kino-{cls.version}-arm64.zip"
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(ROOT / "Livraison/Kino.app"), str(cls.assets / cls.zip_name)], check=True)
        (cls.assets / f"Kino-{cls.version}-arm64.dmg").write_bytes(b"isolated DMG asset fixture")
        shutil.copyfile(cls.assets / cls.zip_name, cls.assets / f"Kino-{cls.version}-universal.zip")
        for file in list(cls.assets.iterdir()):
            (cls.assets / (file.name + ".sha256")).write_text(hashlib.sha256(file.read_bytes()).hexdigest() + "  " + file.name + "\n")
        cls.original = {p.name: p.read_bytes() for p in cls.assets.iterdir()}
        cls.mock = cls.base / "gh"
        cls.config = cls.base / "service.json"
        cls.mock.write_text("""#!/usr/bin/env python3
import json,os,pathlib,shutil,sys
c=json.loads(pathlib.Path(os.environ['KINO_TEST_SERVICE']).read_text()); a=sys.argv[1:]
if a[:2]==['release','view']: value=c['release']
elif a[0]=='api': value={'object':{'type':'commit','sha':c['tagCommit']}}
elif a[:2]==['run','list']: value=c['runs']
elif a[:2]==['release','download']:
 target=pathlib.Path(a[a.index('--dir')+1])
 for file in pathlib.Path(c['assets']).iterdir(): shutil.copyfile(file,target/file.name)
 sys.exit(0)
else: sys.exit(2)
print(json.dumps(value))
""")
        cls.mock.chmod(0o755)
        cls.env = {**os.environ, "PATH": str(cls.base) + ":" + os.environ["PATH"], "KINO_TEST_SERVICE": str(cls.config), "PYTHONDONTWRITEBYTECODE": "1"}

    @classmethod
    def git(cls, *args):
        return subprocess.run(["git", "-C", str(cls.repo), *args], check=True, capture_output=True, text=True)

    @classmethod
    def git_commit(cls, message):
        cls.git("-c", "user.name=Kino test", "-c", "user.email=kino@example.invalid", "commit", "--allow-empty", "-qm", message)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        self.git("update-ref", "-d", "refs/kino/published")
        shutil.rmtree(self.repo / "Livraison", ignore_errors=True)
        for name, data in self.original.items():
            (self.assets / name).write_bytes(data)
        self.service = {"assets": str(self.assets), "tagCommit": self.commit,
                        "release": {"tagName": "v" + self.version, "isDraft": False, "isPrerelease": False, "url": "https://example.invalid/release", "assets": []},
                        "runs": [{"databaseId": 123, "headSha": self.commit, "headBranch": "main", "event": "push", "status": "completed", "conclusion": "success", "workflowName": "Build macOS app"}]}
        self.update_asset_metadata()

    def update_asset_metadata(self):
        self.service["release"]["assets"] = [{"name": p.name, "size": p.stat().st_size, "digest": "sha256:" + hashlib.sha256(p.read_bytes()).hexdigest()} for p in self.assets.iterdir()]

    def publish(self):
        self.config.write_text(json.dumps(self.service))
        return subprocess.run(["python3", str(self.repo / "scripts/cache-release.py"), "--commit", self.commit], capture_output=True, text=True, env=self.env, timeout=45)

    def ref_exists(self):
        return subprocess.run(["git", "-C", str(self.repo), "rev-parse", "--verify", "refs/kino/published"], capture_output=True).returncode == 0

    def test_success_then_idempotent_reverification(self):
        first = self.publish()
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        self.assertEqual(self.git("show", "refs/kino/published:VitalsUpdate.json").stdout.strip(), (self.repo / "VitalsUpdate.json").read_text().strip())
        receipt = json.loads((self.repo / f"Livraison/releases/{self.version}/VerifiedRelease.json").read_text())
        self.assertEqual(receipt["commit"], self.commit)
        self.assertEqual(self.publish().returncode, 0)

    def test_draft_never_advances_ref(self):
        self.service["release"]["isDraft"] = True
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_legacy_alias_cannot_hold_a_different_payload(self):
        name = f"Kino-{self.version}-universal.zip"
        data = b"a different payload for an old updater"
        (self.assets / name).write_bytes(data)
        (self.assets / (name + ".sha256")).write_text(hashlib.sha256(data).hexdigest() + "  " + name + "\n")
        self.update_asset_metadata()
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_wrong_tag_commit_never_advances_ref(self):
        self.service["tagCommit"] = "0" * 40
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_incomplete_ci_never_advances_ref(self):
        self.service["runs"][0]["status"] = "in_progress"
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_wrong_github_digest_never_advances_ref(self):
        self.service["release"]["assets"][0]["digest"] = "sha256:" + "0" * 64
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_invalid_archive_with_matching_service_hash_still_rejected(self):
        (self.assets / self.zip_name).write_bytes(b"invalid ZIP")
        (self.assets / (self.zip_name + ".sha256")).write_text(hashlib.sha256(b"invalid ZIP").hexdigest() + "  " + self.zip_name + "\n")
        self.update_asset_metadata()
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_changed_cached_archive_blocks_publication(self):
        self.assertEqual(self.publish().returncode, 0)
        self.git("update-ref", "-d", "refs/kino/published")
        (self.repo / f"Livraison/releases/{self.version}" / self.zip_name).write_bytes(b"changed cached archive")
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertFalse(self.ref_exists())

    def test_ref_cannot_move_backwards(self):
        self.git_commit("later commit")
        later = self.git("rev-parse", "HEAD").stdout.strip()
        self.git("update-ref", "refs/kino/published", later)
        self.assertNotEqual(self.publish().returncode, 0)
        self.assertEqual(self.git("rev-parse", "refs/kino/published").stdout.strip(), later)

if __name__ == "__main__":
    unittest.main()
