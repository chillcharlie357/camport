#!/usr/bin/env python3
"""Reject release APKs that are incomplete or contain development diagnostic logs."""

import argparse
import glob
import zipfile
import zlib
from pathlib import Path


FORBIDDEN_PREFIXES = (
    b"CAMPORT_EVENT ",
    b"CamPort PTP/IP:",
    b"CamPort PTP:",
    b"CamPort discovery:",
    b"CamPort runtime:",
    b"CamPort flow:",
    b"CamPort scan:",
    b"CamPort gallery:",
    b"CamPort SSDP:",
    b"CamPort meta:",
    b"CamPort orient:",
    b"Camera runtime cleanup failed",
    b"Camera route released reason=",
    b"Camera route restore failed reason=",
    b"Starting camera Wi-Fi network request",
    b"Requesting Wi-Fi permissions count=",
    b"Wi-Fi permissions denied count=",
    b"Wi-Fi permissions granted but location service is disabled",
    b"Could not release Wi-Fi lock",
    b"Could not release wake lock",
    b" relative=",
)
SUPPORTED_ABIS = ("armeabi-v7a", "arm64-v8a", "x86_64")
SCANNED_SUFFIXES = (".so", ".dex")


def collect_apks(inputs):
    """Expand files, directories and glob patterns into unique APK paths."""
    collected = []
    seen = set()
    for raw in inputs:
        text = str(raw)
        path = Path(text)
        if path.is_symlink():
            raise ValueError(f"APK path must not be a symlink: {path}")
        if path.exists() and path.is_dir():
            matches = sorted(
                (
                    candidate
                    for candidate in path.iterdir()
                    if candidate.suffix.lower() == ".apk"
                ),
                key=lambda candidate: candidate.name,
            )
            if not matches:
                raise ValueError(f"No APK files found in directory: {path}")
        elif path.exists():
            matches = [path]
        elif any(character in text for character in "*?["):
            matches = sorted(Path(match) for match in glob.glob(text))
            if not matches:
                raise ValueError(f"No APK files matched pattern: {text}")
        else:
            matches = [path]
        for candidate in matches:
            if candidate.is_symlink() or not candidate.is_file():
                raise ValueError(f"APK is not a regular file: {candidate}")
            key = candidate.resolve()
            if key in seen:
                continue
            seen.add(key)
            collected.append(candidate)
    if not collected:
        raise ValueError("No APK files to check")
    return collected


def expected_abis_for(apk_path):
    """Infer the expected ABI layout from CamPort's stable APK naming."""
    stem = Path(apk_path).stem.lower()
    for abi in SUPPORTED_ABIS:
        if stem.endswith(f"-{abi}") or stem.endswith(f"-{abi}-validation"):
            return {abi}
    if stem.endswith("-android") or stem.endswith("-android-validation"):
        return set(SUPPORTED_ABIS)
    return None


def verify_abi_layout(apk_path):
    """Verify the APK carries exactly the ABI native libraries its name promises."""
    apk = Path(apk_path)
    expected = expected_abis_for(apk)
    if expected is None:
        raise ValueError(f"Cannot infer expected ABIs from APK name: {apk.name}")
    present = set()
    aot_abis = set()
    engine_abis = set()
    with zipfile.ZipFile(apk) as archive:
        for name in archive.namelist():
            parts = name.split("/")
            if len(parts) >= 3 and parts[0] == "lib":
                present.add(parts[1])
                if parts[-1] == "libapp.so":
                    aot_abis.add(parts[1])
                elif parts[-1] == "libflutter.so":
                    engine_abis.add(parts[1])
    if present != expected:
        raise ValueError(
            f"{apk.name}: expected ABIs {sorted(expected)}, found {sorted(present)}"
        )
    if aot_abis != expected:
        raise ValueError(
            f"{apk.name}: expected libapp.so for {sorted(expected)}, "
            f"found {sorted(aot_abis)}"
        )
    if engine_abis != expected:
        raise ValueError(
            f"{apk.name}: expected libflutter.so for {sorted(expected)}, "
            f"found {sorted(engine_abis)}"
        )
    return sorted(present)


def find_diagnostics(apk_path):
    """Return (archive entry, prefix) pairs for diagnostics in native/dex code."""
    apk = Path(apk_path)
    if apk.is_symlink() or not apk.is_file():
        raise ValueError(f"APK does not exist: {apk}")
    if apk.stat().st_size == 0:
        raise ValueError(f"APK is empty: {apk}")

    matches = []
    snapshots = 0
    try:
        with zipfile.ZipFile(apk) as archive:
            corrupt = archive.testzip()
            if corrupt is not None:
                raise ValueError(f"APK archive is corrupt at {corrupt}")
            for name in archive.namelist():
                if not name.endswith("/libapp.so"):
                    if not name.endswith(SCANNED_SUFFIXES):
                        continue
                else:
                    snapshots += 1
                data = archive.read(name)
                for prefix in FORBIDDEN_PREFIXES:
                    if prefix in data:
                        matches.append((name, prefix.decode("ascii")))
    except ValueError:
        raise
    except (
        zipfile.BadZipFile,
        zlib.error,
        EOFError,
        RuntimeError,
        NotImplementedError,
    ) as error:
        raise ValueError(f"APK archive is unreadable: {error}") from error
    if snapshots == 0:
        raise ValueError("APK does not contain a libapp.so AOT snapshot")
    return matches


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "apks",
        nargs="+",
        help="APK files, directories of APKs, or glob patterns",
    )
    parser.add_argument(
        "--abi-layout",
        action="store_true",
        help="Verify each APK's lib/ ABI set matches its CamPort file name",
    )
    args = parser.parse_args()
    try:
        apks = collect_apks(args.apks)
    except (OSError, ValueError) as error:
        parser.exit(2, f"release log check failed: {error}\n")
    failures = 0
    for apk in apks:
        try:
            matches = find_diagnostics(apk)
            abis = verify_abi_layout(apk) if args.abi_layout else None
        except (OSError, ValueError, zipfile.BadZipFile, zlib.error) as error:
            print(f"{apk}: {error}")
            failures += 1
            continue
        if matches:
            for entry, prefix in matches:
                print(f"{apk}: {entry} contains {prefix!r}")
            failures += 1
            continue
        suffix = f" (ABIs: {', '.join(abis)})" if abis else ""
        print(f"{apk}: no development diagnostic log prefixes found{suffix}")
    if failures:
        parser.exit(1, f"release APK check failed for {failures} of {len(apks)} file(s)\n")


if __name__ == "__main__":
    main()
