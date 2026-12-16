#!/usr/bin/env python3
"""Verify release APK manifests, ABI versionCode offsets, and signer identity."""

import argparse
import os
import re
import subprocess
from pathlib import Path

try:
    from tool.check_release_apk import collect_apks
except ImportError:
    from check_release_apk import collect_apks


EXPECTED_PACKAGE = "com.example.camport"
MAX_BUILD_NUMBER = 2_100_000_000 - 4_000
ABI_VERSION_OFFSETS = {
    "android": 0,
    "armeabi-v7a": 1_000,
    "arm64-v8a": 2_000,
    "x86_64": 4_000,
}
PACKAGE_PATTERN = re.compile(
    r"package:\s+name='([^']+)'\s+versionCode='(\d+)'\s+versionName='([^']*)'"
)
SIGNER_COUNT_PATTERN = re.compile(r"^Number of signers:\s*(\d+)\s*$")
SIGNER_DIGEST_PATTERN = re.compile(
    r"^(?P<label>.+?) certificate SHA-256 digest:\s*"
    r"(?P<digest>[0-9a-fA-F]{64})\s*$"
)


def _version_key(path):
    numbers = tuple(int(part) for part in re.findall(r"\d+", path.parent.name))
    return (numbers, path.parent.name)


def find_build_tool(name, android_home=None, environment=None):
    """Pick the newest installed build-tools binary deterministically."""
    environment = environment if environment is not None else os.environ
    override = environment.get(name.upper())
    if override:
        path = Path(override)
        if not path.is_file() or not os.access(path, os.X_OK):
            raise ValueError(f"{name.upper()} override is not executable: {path}")
        return path
    sdk = android_home or environment.get("ANDROID_HOME") or environment.get(
        "ANDROID_SDK_ROOT"
    )
    candidates = []
    roots = [
        Path(sdk) if sdk else None,
        Path.home() / "Library/Android/sdk",
        Path.home() / "Android/Sdk",
        Path("/usr/local/lib/android/sdk"),
        Path("/opt/android-sdk"),
    ]
    if sdk:
        roots.append(Path(sdk))
    for root in roots:
        if root is None:
            continue
        build_tools = root / "build-tools"
        if not build_tools.is_dir():
            continue
        for directory in build_tools.iterdir():
            tool = directory / name
            if directory.is_dir() and tool.is_file() and os.access(tool, os.X_OK):
                candidates.append(tool)
        if candidates:
            break
    if not candidates:
        raise ValueError(
            f"Could not find {name} under ANDROID_HOME/build-tools; set "
            f"{name.upper()} to an explicit executable"
        )
    return max(candidates, key=_version_key)


def expected_apk_layout(version, build_number, *, validation=False):
    if type(build_number) is not int or not 1 <= build_number <= MAX_BUILD_NUMBER:
        raise ValueError(
            f"Build number must be between 1 and {MAX_BUILD_NUMBER}"
        )
    suffix = "-validation" if validation else ""
    expected = {}
    for label, offset in ABI_VERSION_OFFSETS.items():
        name = f"camport-{version}-{label}{suffix}.apk"
        expected[name] = build_number + offset
    return expected


def verify_manifests(
    apks,
    version,
    build_number,
    aapt2,
    *,
    validation=False,
    run=subprocess.run,
):
    """Check package id, versionName, and ABI-offset versionCodes."""
    expected = expected_apk_layout(
        version, build_number, validation=validation
    )
    by_name = {}
    for raw in apks:
        apk = Path(raw)
        if apk.name in by_name:
            raise ValueError(f"Duplicate APK for manifest check: {apk.name}")
        by_name[apk.name] = apk
    if set(by_name) != set(expected):
        missing = sorted(set(expected) - set(by_name))
        unexpected = sorted(set(by_name) - set(expected))
        raise ValueError(
            "APK set does not match the release layout: "
            f"missing {missing}, unexpected {unexpected}"
        )
    results = {}
    for name, expected_code in sorted(expected.items()):
        apk = by_name[name]
        result = run(
            [str(aapt2), "dump", "badging", str(apk)],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode != 0:
            detail = (result.stderr or result.stdout or "").strip()
            raise ValueError(
                f"{name}: aapt2 could not read manifest: {detail}"
            )
        package = None
        for line in result.stdout.splitlines():
            match = PACKAGE_PATTERN.search(line)
            if match:
                package = match
                break
        if package is None:
            raise ValueError(f"{name}: aapt2 badging did not report package")
        package_name, version_code, version_name = package.groups()
        if package_name != EXPECTED_PACKAGE:
            raise ValueError(
                f"{name}: expected package {EXPECTED_PACKAGE}, found {package_name}"
            )
        if version_name != version:
            raise ValueError(
                f"{name}: expected versionName {version}, found {version_name}"
            )
        if int(version_code) != expected_code:
            raise ValueError(
                f"{name}: expected versionCode {expected_code}, "
                f"found {version_code}"
            )
        results[name] = {
            "package": package_name,
            "versionName": version_name,
            "versionCode": int(version_code),
        }
    return results


def verify_signers(apks, apksigner, expected_digest=None, *, run=subprocess.run):
    """Require one signer per APK, identical digests, and an optional pin."""
    expected = None
    if expected_digest is not None:
        expected = expected_digest.strip().lower()
        if not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ValueError("Expected signer digest must be 64 hex characters")
    common = None
    results = {}
    for raw in apks:
        apk = Path(raw)
        result = run(
            [
                str(apksigner),
                "verify",
                "--verbose",
                "--print-certs",
                str(apk),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode != 0:
            detail = (result.stderr or result.stdout or "").strip()
            raise ValueError(
                f"{apk.name}: apksigner verification failed: {detail}"
            )
        declared_count = None
        signer_digests = set()
        for line in result.stdout.splitlines():
            stripped = line.strip()
            count_match = SIGNER_COUNT_PATTERN.match(stripped)
            if count_match:
                declared_count = int(count_match.group(1))
                continue
            digest_match = SIGNER_DIGEST_PATTERN.match(stripped)
            if digest_match:
                label = digest_match.group("label").casefold()
                if "source stamp" in label:
                    continue
                signer_digests.add(digest_match.group("digest").lower())
        if declared_count is not None and declared_count != 1:
            raise ValueError(
                f"{apk.name}: expected exactly one signer, found {declared_count}"
            )
        if not signer_digests:
            sample = " | ".join(result.stdout.strip().splitlines()[:12])
            raise ValueError(
                f"{apk.name}: no signer certificate SHA-256 digest found in "
                f"apksigner output: {sample or '<empty>'}"
            )
        if len(signer_digests) != 1:
            raise ValueError(
                f"{apk.name}: expected exactly one signer certificate, found "
                f"{len(signer_digests)} distinct certificates"
            )
        digest = next(iter(signer_digests))
        if expected is not None and digest != expected:
            raise ValueError(
                f"{apk.name}: signer digest {digest} does not match "
                f"expected {expected}"
            )
        if common is None:
            common = digest
        elif digest != common:
            raise ValueError(
                f"{apk.name}: signer digest {digest} differs from {common}"
            )
        results[apk.name] = digest
    if common is None:
        raise ValueError("No APK files to verify")
    return common, results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "apks",
        nargs="+",
        help="APK files, directories of APKs, or glob patterns",
    )
    parser.add_argument("--version", required=True)
    parser.add_argument("--build-number", required=True, type=int)
    parser.add_argument(
        "--validation",
        action="store_true",
        help="Expect the -validation suffix used by unsigned CI builds",
    )
    parser.add_argument(
        "--expected-signer-digest",
        help="Pin all APKs to this certificate SHA-256 digest",
    )
    parser.add_argument("--aapt2")
    parser.add_argument("--apksigner")
    parser.add_argument("--android-home")
    args = parser.parse_args()
    try:
        apks = collect_apks(args.apks)
        aapt2 = (
            Path(args.aapt2)
            if args.aapt2
            else find_build_tool("aapt2", android_home=args.android_home)
        )
        apksigner = (
            Path(args.apksigner)
            if args.apksigner
            else find_build_tool("apksigner", android_home=args.android_home)
        )
        manifests = verify_manifests(
            apks,
            args.version,
            args.build_number,
            aapt2,
            validation=args.validation,
        )
        digest, signers = verify_signers(
            apks,
            apksigner,
            expected_digest=args.expected_signer_digest,
        )
    except (OSError, ValueError) as error:
        parser.exit(1, f"release APK verification failed: {error}\n")
    for name, info in sorted(manifests.items()):
        print(
            f"{name}: {info['package']} {info['versionName']} "
            f"({info['versionCode']}), signer {signers[name]}"
        )
    print(f"All 4 APKs match; signer SHA-256 {digest}")


if __name__ == "__main__":
    main()
