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
        if (
            args[0] == "api"
            and ("/releases/tags/" in path or "/git/ref/tags/" in path)
            and "(HTTP 404)" in result.stderr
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
        if release and {asset["name"] for asset in release.get("assets", [])} == expected:
            return release
        time.sleep(delay)
    release = gh("api", f"repos/{repo}/releases/{release_id}")
    present = {asset["name"] for asset in (release or {}).get("assets", [])}
    raise ValueError(
        f"Draft assets are incomplete: missing {sorted(expected - present)}"
    )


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
    for asset in release.get("assets", []):
        if asset.get("name") in names:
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


def publish(directory, tag, sha, repo, build_number=None, gh=gh_command):
    metadata = parse_tag(tag)
    if metadata["platform"] != "android":
        raise ValueError("Only Android tags publish release assets")
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Invalid commit SHA")
    if build_number is not None and (
        type(build_number) is not int or not 1 <= build_number <= 2_100_000_000
    ):
        raise ValueError("Invalid build number")

    package_names = {f"camport-{metadata['version']}-android.apk"}
    generated = {"SHA256SUMS.txt", "BUILD-INFO.json"}
    found = {path.name for path in directory.iterdir()}
    if not package_names <= found or found - package_names - generated:
        raise ValueError("Release requires exactly the Android package")
    if any(
        path.is_symlink() or not path.is_file() or path.stat().st_size == 0
        for path in directory.iterdir()
    ):
        raise ValueError("Release assets must be nonempty regular files")

    commit = tag_commit(repo, tag, gh)
    if commit is None:
        raise ValueError("Release tag does not exist")
    if commit != sha:
        raise ValueError("Existing tag points to a different commit")

    expected = package_names | generated
    release = find_release(repo, tag, gh)
    if release:
        if release["target_commitish"] != sha:
            raise ValueError("Existing release targets a different commit")
        if not release["draft"]:
            if {asset["name"] for asset in release["assets"]} != expected:
                raise ValueError(
                    "Published release is incomplete; refusing to overwrite it"
                )
            print(f"{tag} already published; assets unchanged")
            return

    (directory / "BUILD-INFO.json").write_text(
        json.dumps(
            {
                "tag": tag,
                "platform": metadata["platform"],
                "version": metadata["version"],
                "channel": metadata["channel"],
                "channel_number": metadata["channel_number"],
                "prerelease": metadata["prerelease"],
                "build_number": build_number,
                "commit": sha,
                "android": "release signed",
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
    checksummed = sorted(package_names | {"BUILD-INFO.json"})
    (directory / "SHA256SUMS.txt").write_text(
        "".join(
            f"{digest(directory / name)}  {name}\n"
            for name in checksummed
        ),
        encoding="utf-8",
    )

    if not release:
        release = create_release(repo, metadata, sha, build_number, gh=gh)
    replace_assets(repo, release, directory, expected, gh=gh)
    await_assets(repo, release["id"], expected, gh=gh)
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
    if not 1 <= run_number <= 2_100_000_000:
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
        publish(
            args.assets,
            os.environ["RELEASE_TAG"],
            os.environ["RELEASE_SHA"],
            os.environ["GITHUB_REPOSITORY"],
            int(build_number) if build_number else None,
        )
