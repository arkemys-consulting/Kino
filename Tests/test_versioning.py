import sys
import subprocess
import tempfile
import shutil
import plistlib
import json
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
from versioning import bumped, validate, version, manifest, validate_manifest

class VersionTests(unittest.TestCase):
    def setUp(self): self.old = {"CFBundleShortVersionString": "1.1.0", "CFBundleVersion": "2", "Keep": "yes"}
    def test_patch(self): self.assertEqual(bumped(self.old, "patch")["CFBundleShortVersionString"], "1.1.1")
    def test_minor(self): self.assertEqual(bumped(self.old, "minor")["CFBundleShortVersionString"], "1.2.0")
    def test_major(self): self.assertEqual(bumped(self.old, "major")["CFBundleShortVersionString"], "2.0.0")
    def test_metadata(self): self.assertEqual(bumped(self.old, "minor"), {**self.old, "CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "3"})
    def test_same_version_rejected(self):
        with self.assertRaises(ValueError): validate({**self.old, "CFBundleVersion": "3"}, self.old)
    def test_build_must_increase(self):
        with self.assertRaises(ValueError): validate({**self.old, "CFBundleShortVersionString": "1.2.0"}, self.old)
    def test_downgrade_rejected(self):
        with self.assertRaises(ValueError): bumped(self.old, "1.0.9")
    def test_invalid_versions(self):
        for invalid in ["1.2", "v1.2.3", "1.02.3", "1.2.3-beta", "١.2.3", "-1.2.3"]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError): version(invalid)
    def test_manifest_matches_app(self):
        info = {**self.old, "CFBundleIdentifier": "fr.arkemys.kino", "LSMinimumSystemVersion": "13.0"}
        validate_manifest(manifest(info), info)
        self.assertEqual(manifest(info)["build"], "2")
    def test_stale_manifest_rejected(self):
        info = {**self.old, "CFBundleIdentifier": "fr.arkemys.kino", "LSMinimumSystemVersion": "13.0"}
        with self.assertRaises(ValueError): validate_manifest({**manifest(info), "version": "1.0.0"}, info)

class InitialVersionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="kino-version-guard-")
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name)
        (self.repo / "scripts").mkdir()
        (self.repo / "Resources").mkdir()
        shutil.copy(Path(__file__).resolve().parent.parent / "scripts/versioning.py", self.repo / "scripts")
        self.git("init", "-q")
        self.git("config", "user.name", "Version test")
        self.git("config", "user.email", "test@example.invalid")
        self.info = {"CFBundleShortVersionString": "1.14.6", "CFBundleVersion": "39", "CFBundleIdentifier": "fr.arkemys.kino", "LSMinimumSystemVersion": "13.0"}
        self.write()
    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo)
    def write(self):
        (self.repo / "Resources/Info.plist").write_bytes(plistlib.dumps(self.info))
        (self.repo / "VitalsUpdate.json").write_text(json.dumps(manifest(self.info)))
        self.git("add", ".")
    def check(self, *args):
        return subprocess.run([sys.executable, "scripts/versioning.py", "check", *args], cwd=self.repo, capture_output=True, text=True)
    def test_initial_tree_and_root_pass(self):
        self.assertEqual(self.check("--staged", "--base", "HEAD").returncode, 0)
        self.git("commit", "-qm", "Initial public version")
        self.assertEqual(self.check().returncode, 0)
    def test_subsequent_unchanged_version_fails(self):
        self.git("commit", "-qm", "Initial public version")
        self.git("commit", "--allow-empty", "-qm", "Missing bump")
        self.assertNotEqual(self.check().returncode, 0)
    def test_subsequent_increased_version_passes(self):
        self.git("commit", "-qm", "Initial public version")
        self.info = bumped(self.info, "patch")
        self.write()
        self.assertEqual(self.check("--staged", "--base", "HEAD").returncode, 0)
        self.git("commit", "-qm", "Next version")
        self.assertEqual(self.check().returncode, 0)
    def test_shallow_root_and_bad_baseline_fail(self):
        self.git("commit", "-qm", "Initial public version")
        self.assertNotEqual(self.check("--base", "missing").returncode, 0)
        (self.repo / ".git/shallow").write_bytes(self.git("rev-parse", "HEAD"))
        self.assertNotEqual(self.check().returncode, 0)
    def test_initial_invalid_build_and_manifest_fail(self):
        self.info["CFBundleVersion"] = "0"
        self.write()
        self.assertNotEqual(self.check("--staged", "--base", "HEAD").returncode, 0)
        self.info["CFBundleVersion"] = "39"
        self.write()
        (self.repo / "VitalsUpdate.json").write_text("{}")
        self.git("add", ".")
        self.assertNotEqual(self.check("--staged", "--base", "HEAD").returncode, 0)

if __name__ == "__main__": unittest.main()
