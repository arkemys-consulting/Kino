"""Exercise the SSH installer locally with signed fixtures and a mock SSH transport."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent

class TransportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="kino-vitals-transport-", dir=os.environ.get("TMPDIR"))
        cls.base = Path(cls.tmp.name)
        cls.repo = cls.base / "repo"
        cls.repo.mkdir()
        cls.manifest = json.loads((ROOT / "VitalsUpdate.json").read_text())
        (cls.repo / "VitalsUpdate.json").write_text(json.dumps(cls.manifest))
        subprocess.run(["git", "init", "-q", str(cls.repo)], check=True)
        subprocess.run(["git", "-C", str(cls.repo), "add", "VitalsUpdate.json"], check=True)
        subprocess.run(["git", "-C", str(cls.repo), "-c", "user.name=Kino test", "-c", "user.email=kino@example.invalid", "commit", "-qm", "fixture"], check=True)
        cls.commit = subprocess.check_output(["git", "-C", str(cls.repo), "rev-parse", "HEAD"], text=True).strip()
        cls.cache = cls.repo / "Livraison/releases" / cls.manifest["version"]
        cls.cache.mkdir(parents=True)
        cls.archive = cls.cache / ("Kino-" + cls.manifest["version"] + "-arm64.zip")
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(ROOT / "Livraison/Kino.app"), str(cls.archive)], check=True)
        cls.original = cls.archive.read_bytes()
        cls.receipt = {**cls.manifest, "commit": cls.commit, "archive": cls.archive.name, "size": len(cls.original), "sha256": hashlib.sha256(cls.original).hexdigest()}
        cls.mock = cls.base / "mock-ssh"
        cls.mock.write_text("#!/usr/bin/env python3\nimport os,subprocess,sys\nassert 'BatchMode=yes' in sys.argv and 'StrictHostKeyChecking=yes' in sys.argv\nif os.environ.get('KINO_TEST_SSH_FAIL'): sys.exit(255)\nsys.exit(subprocess.run(['/bin/bash','-c',sys.argv[-1]]).returncode)\n")
        cls.mock.chmod(0o755)
        cls.script = cls.base / "installer.sh"
        cls.source = (ROOT / "scripts/vitals-update.sh").read_text().replace("/usr/bin/ssh", str(cls.mock))
        cls.script.write_text(cls.source)
        cls.env = {**os.environ, "KINO_UPDATE_HOST": "existing-test-user@test-mini", "KINO_UPDATE_SOURCE": str(cls.repo), "TMPDIR": str(cls.base)}

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        self.archive.write_bytes(self.original)
        (self.cache / "VerifiedRelease.json").write_text(json.dumps(self.receipt))
        self.script.write_text(self.source)

    def run_installer(self, commit=None, verify=True, env=None):
        args = ["/bin/bash", str(self.script), "--expected-commit", commit or self.commit]
        if verify:
            args.append("--verify-only")
        return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", env=env or self.env, timeout=45)

    def test_verified_package_without_target_github_or_installation(self):
        result = self.run_installer()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("nothing installed", result.stdout)
        self.assertFalse(list(self.base.glob("kino-vitals.??????")))

    def test_pinned_commit_required(self):
        self.assertNotEqual(self.run_installer("0" * 40).returncode, 0)
        self.assertNotEqual(self.run_installer("main").returncode, 0)

    def test_unpublished_or_wrong_commit_rejected(self):
        value = {**self.receipt, "commit": "1" * 40}
        (self.cache / "VerifiedRelease.json").write_text(json.dumps(value))
        self.assertNotEqual(self.run_installer().returncode, 0)

    def test_changed_archive_rejected(self):
        self.archive.write_bytes(self.original + b"changed")
        self.assertNotEqual(self.run_installer().returncode, 0)

    def test_wrong_build_rejected(self):
        (self.cache / "VerifiedRelease.json").write_text(json.dumps({**self.receipt, "build": "999"}))
        self.assertNotEqual(self.run_installer().returncode, 0)

    def test_wrong_minimum_system_version_rejected(self):
        (self.cache / "VerifiedRelease.json").write_text(json.dumps({**self.receipt, "minimumSystemVersion": "99.0"}))
        self.assertNotEqual(self.run_installer().returncode, 0)

    def test_size_rejected_independently_of_hash(self):
        (self.cache / "VerifiedRelease.json").write_text(json.dumps({**self.receipt, "size": 1}))
        self.assertNotEqual(self.run_installer().returncode, 0)

    def test_ssh_failure_is_noninteractive(self):
        self.assertNotEqual(self.run_installer(env={**self.env, "KINO_TEST_SSH_FAIL": "1"}).returncode, 0)

    def test_helper_failure_is_reported_without_false_success(self):
        self.script.write_text(self.source.replace('"$KINO_UPDATE_HELPER" --install-from "$KINO_UPDATE_APP" < /dev/null', '/usr/bin/false # isolated simulated helper refusal'))
        result = self.run_installer(verify=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("update completed", result.stdout)
        self.assertFalse(list(self.base.glob("kino-vitals.??????")))

    def test_unconfigured_source_fails_before_transport(self):
        self.assertNotEqual(self.run_installer(env={**self.env, "KINO_UPDATE_SOURCE": ""}).returncode, 0)

if __name__ == "__main__":
    unittest.main()
