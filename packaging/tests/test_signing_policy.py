import sys
import tempfile
import unittest
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PACKAGING))

from validate_signing_policy import signer_entries, validate  # noqa: E402


class SigningPolicyTests(unittest.TestCase):
    def write_allowlist(self, directory: str, contents: str) -> Path:
        path = Path(directory) / "RELEASE_SIGNERS"
        path.write_text(contents, encoding="utf-8")
        return path

    def test_pending_status_is_explicit_but_blocks_production(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = self.write_allowlist(directory, "status: pending\n")
            self.assertEqual(signer_entries(path), ([], True))
            self.assertEqual(validate(require_enrolled=False, path=path), 0)
            self.assertEqual(validate(require_enrolled=True, path=path), 1)

    def test_fingerprints_are_normalized_and_duplicate_checked(self) -> None:
        fingerprint = "0123456789abcdef0123456789abcdef01234567"
        with tempfile.TemporaryDirectory() as directory:
            path = self.write_allowlist(directory, f"fingerprint:{fingerprint}\n")
            self.assertEqual(signer_entries(path), ([fingerprint.upper()], False))
            self.assertEqual(validate(require_enrolled=True, path=path), 0)

            duplicate = self.write_allowlist(
                directory,
                f"fingerprint:{fingerprint}\nfingerprint:{fingerprint.upper()}\n",
            )
            with self.assertRaisesRegex(ValueError, "unique"):
                signer_entries(duplicate)

    def test_email_wildcard_empty_and_mixed_entries_are_rejected(self) -> None:
        invalid_contents = (
            "email:release@example.test\n",
            "fingerprint:*\n",
            "\n# no identity\n",
            "status: pending\nfingerprint:0123456789abcdef0123456789abcdef01234567\n",
        )
        for contents in invalid_contents:
            with self.subTest(contents=contents), tempfile.TemporaryDirectory() as directory:
                path = self.write_allowlist(directory, contents)
                with self.assertRaises(ValueError):
                    signer_entries(path)


if __name__ == "__main__":
    unittest.main()
