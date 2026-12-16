"""Prepare and publish CamPort releases from explicit platform tags."""

import argparse
import hashlib
import json
import os
import re
import subprocess
import time
from pathlib import Path
from urllib.parse import quote


TAG_PATTERN = re.compile(
    r"^(?P<platform>android|ios)-v?"
    r"(?P<version>\d+\.\d+\.\d+)"
    r"(?:-(?P<channel>stable|release|test|beta|rc|alpha)"
    r"(?:\.(?P<channel_number>\d+))?)?$"
)
PRERELEASE_CHANNELS = {"test", "beta", "rc", "alpha"}
ANDROID_SPLIT_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")
ANDROID_RECOMMENDED_ABI = "arm64-v8a"
# Flutter adds up to 4000 to split APK version codes (x86_64).
MAX_BUILD_NUMBER = 2_100_000_000 - 4_000


def android_package_names(version):
    """Stable distribution file names for the universal and split APKs."""
    return [
        f"camport-{version}-android.apk",
        *(f"camport-{version}-{abi}.apk" for abi in ANDROID_SPLIT_ABIS),
    ]


def parse_tag(tag):
    match = TAG_PATTERN.fullmatch(tag)
    if not match:
        raise ValueError(
            "Tag must look like android-v1.2.3[-test], "
            "android-v1.2.3-release, or ios-v1.2.3"
        )
    platform = match.group("platform")
    version = match.group("version")
    raw_channel = match.group("channel")
    channel = "stable" if raw_channel in (None, "stable", "release") else raw_channel
    channel_number = match.group("channel_number")
    if channel_number and channel == "stable":
        raise ValueError("Stable tags do not accept a channel number")
    return {
        "tag": tag,
        "platform": platform,
        "version": version,
        "channel": channel,
        "channel_number": channel_number,
        "prerelease": channel in PRERELEASE_CHANNELS,
    }


def gh_command(*args):
    result = subprocess.run(
        ["gh", *map(str, args)],
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode:
        path = next(
            (value for value in args[1:] if str(value).startswith("repos/")),
            "",
        )
        if args[0] == "api" and "(HTTP 404)" in result.stderr:
            if (
                "/releases/tags/" in path
                or "/git/ref/tags/" in path
                or "/commits/" in path
            ):
                return None
            if "/releases/assets/" in path:
                method_index = next(
                    (
                        index
                        for index, value in enumerate(args)
                        if value == "--method"
                    ),
                    None,
                )
                if (
                    method_index is not None
                    and method_index + 1 < len(args)
                    and str(args[method_index + 1]).upper() == "DELETE"
                ):
                    return None
        raise RuntimeError(result.stderr.strip() or "gh command failed")
    if args[0] == "api":
        output = result.stdout.strip()
        return json.loads(output) if output else None
    return result.stdout


def digest(path):
    hasher = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            hasher.update(chunk)
    return hasher.hexdigest()


def tag_commit(repo, tag, gh):
    ref = gh("api", f"repos/{repo}/git/ref/tags/{tag}")
    if not ref:
        return None
    obj = ref["object"]
    for _ in range(10):
        if obj["type"] == "commit":
            return obj["sha"]
        if obj["type"] != "tag":
            raise ValueError("Release tag does not reference a commit")
        obj = gh("api", f"repos/{repo}/git/tags/{obj['sha']}")["object"]
    raise ValueError("Too many nested annotated tags")


def commitish_commit(repo, commitish, gh):
    if not isinstance(commitish, str) or not commitish:
        return None
    if re.fullmatch(r"[0-9a-f]{40}", commitish):
        return commitish
    commit = gh("api", f"repos/{repo}/commits/{quote(commitish, safe='')}")
    if not isinstance(commit, dict):
        return None
    sha = commit.get("sha")
    if isinstance(sha, str) and re.fullmatch(r"[0-9a-f]{40}", sha):
        return sha
    return None


def find_release(repo, tag, gh=gh_command):
    """Return a published or draft release for ``tag``, if one exists."""
    published = gh("api", f"repos/{repo}/releases/tags/{tag}")
    if published:
        return published
    page = 1
    while True:
        batch = gh(
            "api",
            f"repos/{repo}/releases?per_page=100&page={page}",
        ) or []
        for candidate in batch:
            if candidate.get("tag_name") == tag:
                return candidate
        if len(batch) < 100:
            return None
        page += 1


def await_assets(repo, release_id, expected, gh=gh_command, attempts=12, delay=5):
    """Wait until uploaded release assets are visible on the release id."""
    for _ in range(attempts):
        release = gh("api", f"repos/{repo}/releases/{release_id}")
        assets = (release or {}).get("assets", [])
        names = [asset.get("name") for asset in assets]
        present = set(names)
        metadata_ready = all(
            type(asset.get("size")) is int
            and asset["size"] > 0
            and isinstance(asset.get("digest"), str)
            and re.fullmatch(r"sha256:[0-9a-f]{64}", asset["digest"])
            for asset in assets
        )
        if (
            release
            and present == expected
            and len(names) == len(expected)
            and metadata_ready
        ):
            return release
        time.sleep(delay)
    release = gh("api", f"repos/{repo}/releases/{release_id}")
    assets = (release or {}).get("assets", [])
    names = [asset.get("name") for asset in assets]
    present = set(names)
    missing = sorted(expected - present)
    unexpected = sorted(present - expected)
    metadata_ready = all(
        type(asset.get("size")) is int
        and asset["size"] > 0
        and isinstance(asset.get("digest"), str)
        and re.fullmatch(r"sha256:[0-9a-f]{64}", asset["digest"])
        for asset in assets
    )
    if (
        not release
        or missing
        or unexpected
        or len(assets) != len(expected)
        or not metadata_ready
    ):
        raise ValueError(
            "Draft assets do not match the expected release set: "
            f"missing {missing}, unexpected {unexpected}"
        )
    return release


def release_title(metadata):
    title = f"CamPort {metadata['version']} · {metadata['platform'].capitalize()}"
    if metadata["channel"] != "stable":
        channel = metadata["channel"]
        if metadata["channel_number"]:
            channel += f".{metadata['channel_number']}"
        title += f" ({channel})"
    return title


def release_body(metadata, sha, build_number):
    channel = "stable" if not metadata["prerelease"] else "pre-release"
    version = metadata["version"]
    recommended = f"camport-{version}-{ANDROID_RECOMMENDED_ABI}.apk"
    universal = f"camport-{version}-android.apk"
    if metadata["prerelease"]:
        distribution = (
            "Android test/pre-release APK signed with the project release key. "
            "It is marked as a GitHub pre-release and will not become Latest."
        )
    else:
        distribution = "Android stable APK signed with the project release key."
    return (
        f"Tag: `{metadata['tag']}`\n\n"
        f"Commit: `{sha}`\n\n"
        f"Build number: `{build_number}`\n\n"
        f"Channel: `{metadata['channel']}` ({channel})\n\n"
        f"{distribution}\n\n"
        f"Recommended download for most Android phones: `{recommended}` "
        f"(`{ANDROID_RECOMMENDED_ABI}`).\n\n"
        f"Compatibility fallback: `{universal}` (universal APK with all ABIs).\n\n"
        "The split APKs use Flutter's ABI-specific versionCode offset; install "
        "one APK per device and keep the same signing key when upgrading.\n\n"
        "Automated builds verify packaging and signing; they do not by "
        "themselves constitute camera compatibility or hardware acceptance."
    )


def create_release(repo, metadata, sha, build_number, gh=gh_command):
    release = gh(
        "api",
        "--method",
        "POST",
        f"repos/{repo}/releases",
        "-f",
        f"tag_name={metadata['tag']}",
        "-f",
        f"target_commitish={sha}",
        "-f",
        f"name={release_title(metadata)}",
        "-f",
        f"body={release_body(metadata, sha, build_number)}",
        "-F",
        "draft=true",
        "-F",
        f"prerelease={str(metadata['prerelease']).lower()}",
    )
    if not isinstance(release, dict) or release.get("id") is None:
        raise RuntimeError("GitHub did not return a release id")
    return release


def replace_assets(repo, release, directory, names, gh=gh_command):
    # Only drafts (or newly created releases) reach this function. Delete every
    # existing attachment, including unexpected leftovers, before reuploading.
    for asset in release.get("assets", []):
        gh(
            "api",
            "--method",
            "DELETE",
            f"repos/{repo}/releases/assets/{asset['id']}",
        )
    for name in sorted(names):
        gh(
            "api",
            "--method",
            "POST",
            "-H",
            "Content-Type: application/octet-stream",
            "--input",
            str(directory / name),
            f"https://uploads.github.com/repos/{repo}/releases/{release['id']}/assets?name={quote(name)}",
        )


def build_release_metadata(directory, metadata, sha, build_number):
    """Build release metadata without mutating the local asset directory."""
    info = {
        "tag": metadata["tag"],
        "platform": metadata["platform"],
        "version": metadata["version"],
        "channel": metadata["channel"],
        "channel_number": metadata["channel_number"],
        "prerelease": metadata["prerelease"],
        "build_number": build_number,
        "commit": sha,
        "android": "release signed",
        "android_abi_splits": {
            "recommended": ANDROID_RECOMMENDED_ABI,
            "universal": f"camport-{metadata['version']}-android.apk",
            "splits": {
                abi: f"camport-{metadata['version']}-{abi}.apk"
                for abi in ANDROID_SPLIT_ABIS
            },
        },
    }
    info_bytes = (json.dumps(info, indent=2) + "\n").encode("utf-8")
    checksummed = sorted(
        set(android_package_names(metadata["version"])) | {"BUILD-INFO.json"}
    )
    lines = []
    for name in checksummed:
        if name == "BUILD-INFO.json":
            value = hashlib.sha256(info_bytes).hexdigest()
        else:
            value = digest(directory / name)
        lines.append(f"{value}  {name}\n")
    return {
        "BUILD-INFO.json": info_bytes,
        "SHA256SUMS.txt": "".join(lines).encode("utf-8"),
    }


def validate_release_assets(
    release, directory, expected, *, published, generated=None
):
    """Refuse to advertise assets that do not match the local files."""
    state = "Published" if published else "Uploaded"
    assets = release.get("assets", [])
    generated = generated or {}
    names = [asset.get("name") for asset in assets]
    if len(names) != len(set(names)) or set(names) != expected:
        raise ValueError(
            f"{state} release is incomplete or has unexpected assets; "
            "refusing to publish it"
        )
    for asset in assets:
        name = asset["name"]
        if name in generated:
            local_bytes = generated[name]
            local_size = len(local_bytes)
            local_digest = f"sha256:{hashlib.sha256(local_bytes).hexdigest()}"
        else:
            local = directory / name
            if not local.is_file():
                raise ValueError(f"Missing local asset for verification: {name}")
            local_size = local.stat().st_size
            local_digest = f"sha256:{digest(local)}"
        size = asset.get("size")
        if type(size) is not int or size <= 0:
            raise ValueError(
                f"{state} release asset {name} must have a positive integer size"
            )
        if size != local_size:
            raise ValueError(
                f"{state} release asset {name} size differs from the local file"
            )
        digest_value = asset.get("digest")
        if not isinstance(digest_value, str) or not re.fullmatch(
            r"sha256:[0-9a-f]{64}", digest_value
        ):
            raise ValueError(
                f"{state} release asset {name} must include a valid SHA-256 digest"
            )
        if digest_value != local_digest:
            raise ValueError(
                f"{state} release asset {name} SHA-256 digest differs from the local file"
            )


def publish(directory, tag, sha, repo, build_number=None, gh=gh_command):
    metadata = parse_tag(tag)
    if metadata["platform"] != "android":
        raise ValueError("Only Android tags publish release assets")
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Invalid commit SHA")
    if type(build_number) is not int or not 1 <= build_number <= MAX_BUILD_NUMBER:
        raise ValueError("Invalid build number")
    if not directory.is_dir():
        raise ValueError(f"Release directory does not exist: {directory}")

    package_names = set(android_package_names(metadata["version"]))
    generated = {"SHA256SUMS.txt", "BUILD-INFO.json"}
    entries = sorted(directory.iterdir(), key=lambda path: path.name)
    names = [path.name for path in entries]
    if len({name.casefold() for name in names}) != len(names):
        raise ValueError("Release assets contain duplicate file names")
    found = set(names)
    missing = package_names - found
    unexpected = found - package_names - generated
    if missing or unexpected:
        details = []
        if missing:
            details.append(f"missing {sorted(missing)}")
        if unexpected:
            details.append(f"unexpected {sorted(unexpected)}")
        raise ValueError(
            "Release requires the universal and three split APKs: "
            + "; ".join(details)
        )
    bad = sorted(
        path.name
        for path in entries
        if path.is_symlink()
        or not path.is_file()
        or path.stat().st_size == 0
    )
    if bad:
        raise ValueError(f"Release assets must be nonempty regular files: {bad}")

    commit = tag_commit(repo, tag, gh)
    if commit is None:
        raise ValueError("Release tag does not exist")
    if commit != sha:
        raise ValueError("Existing tag points to a different commit")

    expected = package_names | generated
    release = find_release(repo, tag, gh)
    generated_files = build_release_metadata(
        directory, metadata, sha, build_number
    )
    generated_files = {name: generated_files[name] for name in generated}
    if release:
        target_commitish = release.get("target_commitish")
        if (
            target_commitish != sha
            and commitish_commit(repo, target_commitish, gh) != sha
        ):
            raise ValueError("Existing release targets a different commit")
        if not release["draft"]:
            validate_release_assets(
                release,
                directory,
                expected,
                published=True,
                generated=generated_files,
            )
            print(f"{tag} already published; assets unchanged")
            return

    for name, payload in generated_files.items():
        (directory / name).write_bytes(payload)
    if not release:
        release = create_release(repo, metadata, sha, build_number, gh=gh)
    replace_assets(repo, release, directory, expected, gh=gh)
    uploaded = await_assets(repo, release["id"], expected, gh=gh)
    validate_release_assets(
        uploaded,
        directory,
        expected,
        published=False,
        generated=generated_files,
    )
    current_commit = tag_commit(repo, tag, gh)
    if current_commit is None:
        raise ValueError("Release tag disappeared before publication")
    if current_commit != sha:
        raise ValueError("Release tag moved before publication")
    make_latest = "false" if metadata["prerelease"] else "legacy"
    gh(
        "api",
        "--method",
        "PATCH",
        f"repos/{repo}/releases/{release['id']}",
        "-F",
        "draft=false",
        "-F",
        f"prerelease={str(metadata['prerelease']).lower()}",
        "-f",
        f"make_latest={make_latest}",
    )


def prepare():
    event_path = os.environ.get("GITHUB_EVENT_PATH")
    event = json.loads(Path(event_path).read_text()) if event_path else {}
    if event.get("deleted") or event.get("forced"):
        raise ValueError("Release preparation requires a created tag push")
    ref = event.get("ref") or os.environ.get("GITHUB_REF", "")
    if not ref.startswith("refs/tags/"):
        raise ValueError("Release preparation requires a tag push")
    tag = ref.removeprefix("refs/tags/")
    metadata = parse_tag(tag)
    sha = os.environ["GITHUB_SHA"]
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Invalid commit SHA")
    run_number = int(os.environ["GITHUB_RUN_NUMBER"])
    if not 1 <= run_number <= MAX_BUILD_NUMBER:
        raise ValueError("Invalid release run number")

    outputs = {
        "publish": "true" if metadata["platform"] == "android" else "false",
        "platform": metadata["platform"],
        "version": metadata["version"],
        "channel": metadata["channel"],
        "prerelease": str(metadata["prerelease"]).lower(),
        "build_number": str(run_number),
        "sha": sha,
        "tag": tag,
    }
    output_path = os.environ.get("GITHUB_OUTPUT")
    if output_path:
        with Path(output_path).open("a") as target:
            for key, value in outputs.items():
                target.write(f"{key}={value}\n")
    print(json.dumps(outputs))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("prepare", "publish"))
    parser.add_argument("--assets", type=Path, default=Path("dist"))
    args = parser.parse_args()
    if args.command == "prepare":
        prepare()
    else:
        build_number = os.environ.get("RELEASE_BUILD_NUMBER")
        if not build_number or not build_number.isdigit():
            parser.error("RELEASE_BUILD_NUMBER must be a positive integer")
        publish(
            args.assets,
            os.environ["RELEASE_TAG"],
            os.environ["RELEASE_SHA"],
            os.environ["GITHUB_REPOSITORY"],
            int(build_number),
        )
