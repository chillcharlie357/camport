import contextlib
import io
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tool.verify_release_apks import (
    expected_apk_layout,
    find_build_tool,
    main,
    verify_manifests,
    verify_signers,
)


DIGEST = "a" * 64
OTHER_DIGEST = "b" * 64


def badging(package="com.example.camport", code=42, version="0.1.8"):
    return (
        f"package: name='{package}' versionCode='{code}' "
        f"versionName='{version}' platformBuildVersionName='16'\n"
    )


def signer_output(digest=DIGEST, count=1, signers=None):
    if signers is None:
        signers = [digest] if count == 1 else [digest, OTHER_DIGEST][:count]
    lines = [
        "Verifies",
        "Verified using v2 scheme (APK Signature Scheme v2): true",
    ]
    if count is not None:
        lines.append(f"Number of signers: {count}")
    for index, value in enumerate(signers, start=1):
        lines.append(f"Signer #{index} certificate DN: CN=Test")
        lines.append(f"Signer #{index} certificate SHA-256 digest: {value}")
    return "\n".join(lines) + "\n"


def completed(stdout="", returncode=0, stderr=""):
    return subprocess.CompletedProcess([], returncode, stdout, stderr)


class VerifyReleaseApksTests(unittest.TestCase):
    def version_codes(self):
        return {
            "camport-0.1.8-android.apk": 42,
            "camport-0.1.8-armeabi-v7a.apk": 1042,
            "camport-0.1.8-arm64-v8a.apk": 2042,
            "camport-0.1.8-x86_64.apk": 4042,
        }

    def test_layout_uses_flutter_abi_offsets_and_validation_suffix(self):
        self.assertEqual(expected_apk_layout("0.1.8", 42), self.version_codes())
        validation = expected_apk_layout("0.1.8", 42, validation=True)
        self.assertEqual(
            validation["camport-0.1.8-arm64-v8a-validation.apk"], 2042
        )
        with self.assertRaises(ValueError):
            expected_apk_layout("0.1.8", 2_099_996_001)

    def test_manifests_match_package_version_and_offsets(self):
        codes = self.version_codes()
        apks = [Path(name) for name in sorted(codes)]

        def run(command, **kwargs):
            apk = Path(command[-1])
            return completed(badging(code=codes[apk.name]))

        result = verify_manifests(apks, "0.1.8", 42, "/bin/aapt2", run=run)
        self.assertEqual(
            result["camport-0.1.8-x86_64.apk"]["versionCode"], 4042
        )

    def test_manifests_reject_wrong_identity_or_set(self):
        codes = self.version_codes()
        apks = [Path(name) for name in sorted(codes)]
        cases = (
            ("package", lambda code: badging(package="com.other", code=code)),
            ("versionName", lambda code: badging(code=code, version="9.9.9")),
            ("versionCode", lambda code: badging(code=code + 1)),
        )
        for expected_message, formatter in cases:
            with (
                self.subTest(message=expected_message),
                self.assertRaisesRegex(ValueError, expected_message),
            ):
                verify_manifests(
                    apks,
                    "0.1.8",
                    42,
                    "/bin/aapt2",
                    run=lambda command, **kwargs: completed(
                        formatter(codes[Path(command[-1]).name])
                    ),
                )
        with self.assertRaisesRegex(ValueError, "missing"):
            verify_manifests(
                apks[:-1],
                "0.1.8",
                42,
                "/bin/aapt2",
                run=lambda command, **kwargs: completed(badging(code=42)),
            )
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            verify_manifests(
                [*apks, apks[0]],
                "0.1.8",
                42,
                "/bin/aapt2",
                run=lambda command, **kwargs: completed(badging(code=42)),
            )

    def test_signers_require_one_signer_consistent_and_pinned(self):
        apks = [Path("a.apk"), Path("b.apk")]
        common, results = verify_signers(
            apks,
            "/bin/apksigner",
            run=lambda command, **kwargs: completed(signer_output()),
        )
        self.assertEqual(common, DIGEST)
        self.assertEqual(set(results), {"a.apk", "b.apk"})
        verify_signers(
            apks,
            "/bin/apksigner",
            expected_digest=DIGEST,
            run=lambda command, **kwargs: completed(signer_output()),
        )

    def test_signers_accept_varied_labels_case_and_repeated_certificate(self):
        output = "\n".join(
            (
                "Verifies",
                "Number of signers: 1",
                "Signer (minSdkVersion=24, maxSdkVersion=35) "
                "certificate SHA-256 digest: " + DIGEST.upper(),
                "Signer (minSdkVersion=24, maxSdkVersion=35) "
                "certificate SHA-256 digest: " + DIGEST,
                "Source Stamp Signer certificate SHA-256 digest: " + OTHER_DIGEST,
            )
        )
        common, results = verify_signers(
            [Path("a.apk")],
            "/bin/apksigner",
            expected_digest=DIGEST,
            run=lambda command, **kwargs: completed(output + "\n"),
        )
        self.assertEqual(common, DIGEST)
        self.assertEqual(results, {"a.apk": DIGEST})

    def test_signers_reject_multiple_mismatched_or_missing_signer(self):
        apk = [Path("a.apk")]
        cases = (
            ("one signer", signer_output(count=2, signers=[DIGEST, OTHER_DIGEST])),
            ("one signer", signer_output(count=2, signers=[DIGEST])),
            ("one signer", signer_output(count=0, signers=[])),
            (
                "one signer",
                signer_output(count=1, signers=[DIGEST, OTHER_DIGEST]),
            ),
            (
                "no signer certificate",
                "Verifies\nNumber of signers: 1\nSigner #1 certificate DN: CN=Test\n",
            ),
        )
        for message, output in cases:
            with (
                self.subTest(message=message, output=output),
                self.assertRaisesRegex(ValueError, message),
            ):
                verify_signers(
                    apk,
                    "/bin/apksigner",
                    run=lambda command, **kwargs: completed(output),
                )
        with self.assertRaisesRegex(ValueError, "expected"):
            verify_signers(
                apk,
                "/bin/apksigner",
                expected_digest=OTHER_DIGEST,
                run=lambda command, **kwargs: completed(signer_output()),
            )

        def varied(command, **kwargs):
            digest = DIGEST if command[-1].endswith("a.apk") else OTHER_DIGEST
            return completed(signer_output(digest=digest))

        with self.assertRaisesRegex(ValueError, "differs"):
            verify_signers(
                [Path("a.apk"), Path("b.apk")],
                "/bin/apksigner",
                run=varied,
            )
        with self.assertRaisesRegex(ValueError, "failed"):
            verify_signers(
                apk,
                "/bin/apksigner",
                run=lambda command, **kwargs: completed(
                    "", returncode=1, stderr="bad signature"
                ),
            )

    def test_find_build_tool_selects_newest_numeric_version(self):
        with tempfile.TemporaryDirectory() as temp:
            sdk = Path(temp)
            for version in ("9.0.0", "36.0.0", "100.0.1"):
                directory = sdk / "build-tools" / version
                directory.mkdir(parents=True)
                tool = directory / "aapt2"
                tool.write_text("#!/bin/sh\n")
                tool.chmod(0o755)
            found = find_build_tool(
                "aapt2", android_home=str(sdk), environment={}
            )
            self.assertEqual(found.parent.name, "100.0.1")

    def test_cli_verifies_four_apks_with_fake_build_tools(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            apks = []
            for name in self.version_codes():
                apk = directory / name
                apk.write_bytes(b"apk")
                apks.append(apk)
            aapt2 = directory / "aapt2"
            aapt2.write_text(
                """#!/bin/sh
case "$3" in
  *-android.apk) code=42 ;;
  *-armeabi-v7a.apk) code=1042 ;;
  *-arm64-v8a.apk) code=2042 ;;
  *) code=4042 ;;
esac
echo "package: name='com.example.camport' versionCode='$code' versionName='0.1.8'"
"""
            )
            aapt2.chmod(0o755)
            apksigner = directory / "apksigner"
            apksigner.write_text(
                "#!/bin/sh\n"
                "printf 'Number of signers: 1\\n'\n"
                f"printf 'Signer #1 certificate SHA-256 digest: {DIGEST}\\n'\n"
            )
            apksigner.chmod(0o755)
            stdout = io.StringIO()
            arguments = [
                "verify_release_apks.py",
                "--version",
                "0.1.8",
                "--build-number",
                "42",
                "--aapt2",
                str(aapt2),
                "--apksigner",
                str(apksigner),
                "--expected-signer-digest",
                DIGEST,
                *map(str, apks),
            ]
            with (
                patch("sys.argv", arguments),
                contextlib.redirect_stdout(stdout),
            ):
                main()
            self.assertIn("All 4 APKs match", stdout.getvalue())


if __name__ == "__main__":
    unittest.main()
