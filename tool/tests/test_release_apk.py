import contextlib
import io
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from tool.check_release_apk import (
    collect_apks,
    find_diagnostics,
    main,
    verify_abi_layout,
)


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

    def test_development_prefix_in_dex_is_rejected(self):
        self.assertEqual(
            self.scan(
                {
                    "lib/arm64-v8a/libapp.so": b"\x00release payload",
                    "classes.dex": b"dex\x01CamPort runtime: leaked",
                }
            ),
            [("classes.dex", "CamPort runtime:")],
        )

    def make_apk(self, path, entries=None):
        if entries is None:
            entries = {"lib/arm64-v8a/libapp.so": b"\x00release payload"}
        with zipfile.ZipFile(path, "w") as archive:
            for name, data in entries.items():
                archive.writestr(name, data)

    def test_empty_and_corrupt_apks_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            empty = Path(temp) / "empty.apk"
            empty.write_bytes(b"")
            with self.assertRaisesRegex(ValueError, "empty"):
                find_diagnostics(empty)
            corrupt = Path(temp) / "corrupt.apk"
            corrupt.write_bytes(b"not a zip archive")
            with self.assertRaisesRegex(ValueError, "archive"):
                find_diagnostics(corrupt)

    def test_collect_apks_supports_files_directories_and_globs(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            first = directory / "one.apk"
            second = directory / "two.apk"
            self.make_apk(first)
            self.make_apk(second)
            self.assertEqual(
                [path.resolve() for path in collect_apks([directory])],
                [first.resolve(), second.resolve()],
            )
            self.assertEqual(
                [path.resolve() for path in collect_apks([str(directory / "*.apk")])],
                [first.resolve(), second.resolve()],
            )
            self.assertEqual(
                [path.resolve() for path in collect_apks([first, str(directory), first])],
                [first.resolve(), second.resolve()],
            )
            with self.assertRaises(ValueError):
                collect_apks([directory / "missing.apk"])

    def run_cli(self, arguments):
        stdout = io.StringIO()
        stderr = io.StringIO()
        with (
            patch("sys.argv", ["check_release_apk.py", *arguments]),
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            try:
                main()
            except SystemExit as exit_value:
                return exit_value.code, stdout.getvalue(), stderr.getvalue()
        return 0, stdout.getvalue(), stderr.getvalue()

    def test_cli_checks_multiple_apks_and_fails_if_any_leaks(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            clean = directory / "clean.apk"
            dirty = directory / "dirty.apk"
            self.make_apk(clean)
            self.make_apk(
                dirty,
                {
                    "lib/arm64-v8a/libapp.so": b"\x00release payload",
                    "classes.dex": b"dex\x00CAMPORT_EVENT {\"event\":\"x\"}",
                },
            )
            code, stdout, stderr = self.run_cli([str(clean), str(dirty)])
            self.assertEqual(code, 1)
            self.assertIn("clean.apk", stdout)
            self.assertIn("dirty.apk", stdout)
            self.assertIn("CAMPORT_EVENT", stdout)
            self.assertIn("failed for 1 of 2", stderr)

    def test_cli_passes_all_clean_multiple_apks(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            first = directory / "a.apk"
            second = directory / "b.apk"
            self.make_apk(first)
            self.make_apk(second)
            code, stdout, _ = self.run_cli([str(directory)])
            self.assertEqual(code, 0)
            self.assertIn("a.apk: no development diagnostic log prefixes found", stdout)
            self.assertIn("b.apk: no development diagnostic log prefixes found", stdout)

    def test_abi_layout_accepts_universal_and_split_names(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            universal = directory / "camport-0.1.8-android-validation.apk"
            self.make_apk(
                universal,
                {
                    f"lib/{abi}/{library}": b"payload"
                    for abi in ("armeabi-v7a", "arm64-v8a", "x86_64")
                    for library in ("libapp.so", "libflutter.so")
                },
            )
            self.assertEqual(
                verify_abi_layout(universal),
                ["arm64-v8a", "armeabi-v7a", "x86_64"],
            )
            split = directory / "camport-0.1.8-arm64-v8a.apk"
            self.make_apk(
                split,
                {
                    "lib/arm64-v8a/libapp.so": b"payload",
                    "lib/arm64-v8a/libflutter.so": b"payload",
                },
            )
            self.assertEqual(verify_abi_layout(split), ["arm64-v8a"])

    def test_abi_layout_rejects_missing_or_extra_abi(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            missing = directory / "camport-0.1.8-arm64-v8a.apk"
            self.make_apk(
                missing,
                {
                    "lib/arm64-v8a/libapp.so": b"payload",
                    "lib/arm64-v8a/libflutter.so": b"payload",
                    "lib/x86_64/libapp.so": b"payload",
                    "lib/x86_64/libflutter.so": b"payload",
                },
            )
            with self.assertRaisesRegex(ValueError, "expected ABIs"):
                verify_abi_layout(missing)
            universal = directory / "camport-0.1.8-android.apk"
            self.make_apk(
                universal,
                {
                    "lib/arm64-v8a/libapp.so": b"payload",
                    "lib/arm64-v8a/libflutter.so": b"payload",
                },
            )
            with self.assertRaisesRegex(ValueError, "expected ABIs"):
                verify_abi_layout(universal)
            unknown = directory / "mystery.apk"
            self.make_apk(unknown)
            with self.assertRaisesRegex(ValueError, "infer"):
                verify_abi_layout(unknown)

    def test_abi_layout_rejects_missing_flutter_engine_library(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            split = directory / "camport-0.1.8-arm64-v8a.apk"
            self.make_apk(split, {"lib/arm64-v8a/libapp.so": b"payload"})
            with self.assertRaisesRegex(ValueError, "libflutter.so"):
                verify_abi_layout(split)

            universal = directory / "camport-0.1.8-android.apk"
            entries = {
                f"lib/{abi}/{library}": b"payload"
                for abi in ("armeabi-v7a", "arm64-v8a", "x86_64")
                for library in ("libapp.so", "libflutter.so")
            }
            entries.pop("lib/arm64-v8a/libflutter.so")
            self.make_apk(universal, entries)
            with self.assertRaisesRegex(ValueError, "libflutter.so"):
                verify_abi_layout(universal)

    def test_abi_layout_rejects_unknown_abi_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            split = directory / "camport-0.1.8-arm64-v8a.apk"
            self.make_apk(
                split,
                {
                    "lib/arm64-v8a/libapp.so": b"payload",
                    "lib/arm64-v8a/libflutter.so": b"payload",
                    "lib/riscv64/libapp.so": b"payload",
                    "lib/riscv64/libflutter.so": b"payload",
                },
            )
            with self.assertRaisesRegex(ValueError, "expected ABIs"):
                verify_abi_layout(split)

    def test_collect_apks_rejects_symlink_directory_and_nonregular_entries(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            real = directory / "real"
            real.mkdir()
            self.make_apk(real / "one.apk")
            link = directory / "linked"
            link.symlink_to(real, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "symlink"):
                collect_apks([link])
            bad = directory / "bad"
            bad.mkdir()
            (bad / "broken.apk").symlink_to(directory / "missing.apk")
            with self.assertRaisesRegex(ValueError, "regular file"):
                collect_apks([bad])

    def test_collect_apks_prefers_literal_existing_path_with_glob_chars(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            literal = directory / "cam[1].apk"
            self.make_apk(literal)
            self.assertEqual(
                [path.resolve() for path in collect_apks([literal])],
                [literal.resolve()],
            )

    def test_corrupt_deflate_stream_is_reported_and_other_apks_continue(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            clean = directory / "clean.apk"
            self.make_apk(clean)
            broken = directory / "broken.apk"
            with zipfile.ZipFile(broken, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                archive.writestr(
                    "lib/arm64-v8a/libapp.so",
                    b"\x00release payload" * 4096,
                )
            with zipfile.ZipFile(broken) as archive:
                info = archive.infolist()[0]
            data_offset = (
                info.header_offset
                + 30
                + len(info.filename.encode("utf-8"))
                + len(info.extra)
            )
            with broken.open("r+b") as stream:
                stream.seek(data_offset)
                stream.write(b"\xff\xff\xff\xff")
            with self.assertRaisesRegex(ValueError, "archive"):
                find_diagnostics(broken)
            code, stdout, stderr = self.run_cli([str(clean), str(broken)])
            self.assertEqual(code, 1)
            self.assertIn("clean.apk: no development diagnostic log prefixes found", stdout)
            self.assertIn("broken.apk", stdout)
            self.assertIn("failed for 1 of 2", stderr)

    def test_native_release_log_fragments_are_rejected(self):
        self.assertEqual(
            self.scan(
                {
                    "lib/arm64-v8a/libapp.so": b"\x00release payload",
                    "classes.dex": b"dex\x00Camera route released reason=",
                }
            ),
            [("classes.dex", "Camera route released reason=")],
        )


if __name__ == "__main__":
    unittest.main()
