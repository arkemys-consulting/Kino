import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
from release_notes import release_notes


class ReleaseNotesTests(unittest.TestCase):
    changelog = """# Kino 1.2.0

- Add chapter editing.

---

# Kino 1.1.0

- Keep selected audio tracks.

---

# Kino 1.0.0

- Initial release.
"""

    def test_latest_release_does_not_include_old_versions(self):
        self.assertEqual(release_notes(self.changelog, "1.2.0"), "- Add chapter editing.\n")

    def test_historical_release_uses_only_its_own_notes(self):
        self.assertEqual(release_notes(self.changelog, "1.1.0"), "- Keep selected audio tracks.\n")

    def test_first_release_ends_at_end_of_file(self):
        self.assertEqual(release_notes(self.changelog, "1.0.0"), "- Initial release.\n")

    def test_unknown_version_is_rejected(self):
        with self.assertRaises(ValueError):
            release_notes(self.changelog, "2.0.0")

    def test_duplicate_version_is_rejected(self):
        with self.assertRaises(ValueError):
            release_notes(self.changelog + "\n# Kino 1.1.0\n\n- Duplicate.\n", "1.1.0")

    def test_empty_notes_are_rejected(self):
        with self.assertRaises(ValueError):
            release_notes("# Kino 1.2.0\n\n---\n\n# Kino 1.0.0\n\n- First.\n", "1.2.0")

    def test_invalid_version_is_rejected(self):
        with self.assertRaises(ValueError):
            release_notes(self.changelog, "v1.2.0")


if __name__ == "__main__":
    unittest.main()
