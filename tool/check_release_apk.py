#!/usr/bin/env python3
"""Reject release APKs that still contain development diagnostic logs."""

import argparse
import zipfile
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
)


def find_diagnostics(apk_path):
    """Return (archive entry, prefix) pairs for diagnostics in libapp.so."""
    apk = Path(apk_path)
    if not apk.is_file():
        raise ValueError(f"APK does not exist: {apk}")

    matches = []
    snapshots = 0
    with zipfile.ZipFile(apk) as archive:
        for name in archive.namelist():
            if not name.endswith("/libapp.so"):
                continue
            snapshots += 1
            data = archive.read(name)
            for prefix in FORBIDDEN_PREFIXES:
                if prefix in data:
                    matches.append((name, prefix.decode("ascii")))
    if snapshots == 0:
        raise ValueError("APK does not contain a libapp.so AOT snapshot")
    return matches


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    args = parser.parse_args()
    try:
        matches = find_diagnostics(args.apk)
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        parser.exit(2, f"release log check failed: {error}\n")
    if matches:
        for entry, prefix in matches:
            print(f"{args.apk}: {entry} contains {prefix!r}")
        parser.exit(1, "development diagnostic logs leaked into the release APK\n")
    print(f"{args.apk}: no development diagnostic log prefixes found")


if __name__ == "__main__":
    main()
