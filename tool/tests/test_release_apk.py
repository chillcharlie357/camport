import tempfile
import unittest
import zipfile
from pathlib import Path

from tool.check_release_apk import find_diagnostics


class ReleaseApkTests(unittest.TestCase):
    def scan(self, entries):
        with tempfile.TemporaryDirectory() as temp:
            apk = Path(temp) / "app-release.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                for name, data in entries.items():
                    archive.writestr(name, data)
            return find_diagnostics(apk)

    def test_clean_aot_snapshot_passes(self):
        self.assertEqual(
            self.scan({"lib/arm64-v8a/libapp.so": b"\x00release payload"}),
            [],
        )

    def test_development_diagnostic_prefix_is_rejected(self):
        self.assertEqual(
            self.scan(
                {
                    "lib/arm64-v8a/libapp.so": (
                        b"\x00CamPort PTP: command response=0x2001"
                    )
                }
            ),
            [("lib/arm64-v8a/libapp.so", "CamPort PTP:")],
        )

    def test_structured_diagnostic_prefix_is_rejected(self):
        self.assertEqual(
            self.scan(
                {
                    "lib/arm64-v8a/libapp.so": (
                        b'\x00CAMPORT_EVENT {"event":"app.started"}'
                    )
                }
            ),
            [("lib/arm64-v8a/libapp.so", "CAMPORT_EVENT ")],
        )

    def test_missing_aot_snapshot_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "libapp.so"):
            self.scan({"classes.dex": b"dex"})


if __name__ == "__main__":
    unittest.main()
