import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, unquote, urlparse

from tool.release import (
    android_package_names,
    digest,
    gh_command,
    parse_tag,
    prepare,
    publish,
    tag_commit,
)


SHA = "a" * 40
_UNSET = object()


class FakeGh:
    """Stateful GitHub REST fake for the release flow."""

    def __init__(
        self,
        releases=(),
        tag=_UNSET,
        upload_error=None,
        list_hides_created=False,
        upload_digest=None,
        upload_size_delta=0,
        stale_metadata_polls=0,
    ):
        self.calls = []
        self.releases = {release["tag_name"]: dict(release) for release in releases}
        self._next_id = max(
            (release.get("id", 0) for release in releases),
            default=0,
        )
        self._next_asset_id = 100
        self.tag = (
            {"object": {"type": "commit", "sha": SHA}}
            if tag is _UNSET
            else tag
        )
        self.upload_error = upload_error
        self.stale_asset_polls = 0
        self.stale_metadata_polls = stale_metadata_polls
        self.list_hides_created = list_hides_created
        self.commits = {"main": SHA}
        self.upload_digest = upload_digest
        self.upload_size_delta = upload_size_delta

    def __call__(self, *args):
        self.calls.append(args)
        return self._api(args)

    @staticmethod
    def _flag(args, name):
        try:
            return args[args.index(name) + 1]
        except (ValueError, IndexError):
            return None

    @staticmethod
    def _boolean(value):
        return value == "true"

    @staticmethod
    def _value_for(args, flag, key):
        for index, arg in enumerate(args):
            if arg == flag and args[index + 1].startswith(f"{key}="):
                return args[index + 1].split("=", 1)[1]
        return None

    def _release_by_id(self, release_id):
        return next(
            (
                release
                for release in self.releases.values()
                if release.get("id") == release_id
            ),
            None,
        )

    def _api(self, args):
        endpoint = next(
            (
                str(arg)
                for arg in args[1:]
                if str(arg).startswith("repos/")
                or str(arg).startswith("https://uploads.github.com/repos/")
            ),
            "",
        )
        parsed = urlparse(endpoint)
        path = parsed.path
        query = parse_qs(parsed.query)
        method = (self._flag(args, "--method") or "GET").upper()

        if "/git/ref/tags/" in path:
            return self.tag
        if "/releases/tags/" in path:
            tag = path.rsplit("/", 1)[-1]
            release = self.releases.get(tag)
            if release is None or release.get("draft"):
                return None
            return release
        if "/commits/" in path:
            commitish = unquote(path.split("/commits/", 1)[1])
            return (
                {"sha": self.commits[commitish]}
                if commitish in self.commits
                else None
            )
        if path.endswith("/releases") and method == "GET":
            if self.list_hides_created:
                return []
            return list(self.releases.values())
        if path.endswith("/releases") and method == "POST":
            self._next_id += 1
            release = {
                "id": self._next_id,
                "tag_name": self._value_for(args, "-f", "tag_name"),
                "draft": True,
                "prerelease": False,
                "target_commitish": None,
                "name": None,
                "body": None,
                "assets": [],
            }
            for key in ("tag_name", "target_commitish", "name", "body"):
                release[key] = self._value_for(args, "-f", key)
            for key in ("draft", "prerelease"):
                value = self._value_for(args, "-F", key)
                if value is not None:
                    release[key] = self._boolean(value)
            if not release["tag_name"]:
                raise AssertionError(f"tag_name flag missing in {args}")
            self.releases[release["tag_name"]] = release
            return dict(release)
        if "/releases/assets/" in path and method == "DELETE":
            asset_id = int(path.rsplit("/", 1)[-1])
            for release in self.releases.values():
                release["assets"] = [
                    asset
                    for asset in release.get("assets", [])
                    if asset.get("id") != asset_id
                ]
            return None
        if "/assets" in path and method == "POST":
            if self.upload_error is not None:
                raise self.upload_error
            release_id = int(path.split("/releases/", 1)[1].split("/", 1)[0])
            release = self._release_by_id(release_id)
            name = query["name"][0]
            upload = Path(self._flag(args, "--input")).read_bytes()
            self._next_asset_id += 1
            asset = {
                "id": self._next_asset_id,
                "name": name,
                "size": len(upload) + self.upload_size_delta,
                "digest": self.upload_digest
                or f"sha256:{hashlib.sha256(upload).hexdigest()}",
            }
            release["assets"].append(asset)
            return asset
        if "/releases/" in path:
            release_id = int(path.rsplit("/", 1)[-1])
            release = self._release_by_id(release_id)
            if method == "PATCH":
                for key in ("draft", "prerelease"):
                    value = self._value_for(args, "-F", key)
                    if value is not None:
                        release[key] = self._boolean(value)
                release["make_latest"] = self._value_for(
                    args, "-f", "make_latest"
                )
                return dict(release)
            if release is not None and self.stale_asset_polls > 0:
                self.stale_asset_polls -= 1
                return {**release, "assets": []}
            if release is not None and self.stale_metadata_polls > 0:
                self.stale_metadata_polls -= 1
                return {
                    **release,
                    "assets": [
                        {"id": asset["id"], "name": asset["name"]}
                        for asset in release.get("assets", [])
                    ],
                }
            return release
        return {}


class ReleaseTests(unittest.TestCase):
    def test_parse_tag_supports_platform_version_and_channel(self):
        stable = parse_tag("android-v0.1.8")
        self.assertEqual(
            stable,
            {
                "tag": "android-v0.1.8",
                "platform": "android",
                "version": "0.1.8",
                "channel": "stable",
                "channel_number": None,
                "prerelease": False,
            },
        )
        self.assertEqual(parse_tag("android-0.1.8-release")["channel"], "stable")
        self.assertEqual(parse_tag("android-v0.1.8-stable")["channel"], "stable")
        for channel in ("test", "beta", "rc", "alpha"):
            metadata = parse_tag(f"android-v0.1.8-{channel}")
            self.assertEqual(metadata["channel"], channel)
            self.assertTrue(metadata["prerelease"])
        beta = parse_tag("android-v0.1.8-beta.2")
        self.assertEqual(beta["channel"], "beta")
        self.assertEqual(beta["channel_number"], "2")
        ios = parse_tag("ios-v1.2.3")
        self.assertEqual(ios["platform"], "ios")
        self.assertFalse(ios["prerelease"])

    def test_parse_tag_rejects_ambiguous_or_unknown_names(self):
        for tag in (
            "v0.1.8",
            "android-v0.1",
            "android-v0.1.8-prod",
            "android-v0.1.8-stable.1",
            "android-v0.1.8.1",
            "macos-v0.1.8",
        ):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                parse_tag(tag)

    def test_prepare_reads_android_tag(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            event = directory / "event.json"
            output = directory / "output"
            event.write_text(
                json.dumps({"ref": "refs/tags/android-v0.1.8-test"})
            )
            environment = {
                "GITHUB_EVENT_PATH": str(event),
                "GITHUB_OUTPUT": str(output),
                "GITHUB_SHA": SHA,
                "GITHUB_RUN_NUMBER": "42",
            }
            with patch.dict("os.environ", environment):
                prepare()
            text = output.read_text()
            self.assertIn("publish=true\n", text)
            self.assertIn("platform=android\n", text)
            self.assertIn("version=0.1.8\n", text)
            self.assertIn("channel=test\n", text)
            self.assertIn("prerelease=true\n", text)
            self.assertIn("build_number=42\n", text)
            self.assertIn(f"sha={SHA}\n", text)
            self.assertIn("tag=android-v0.1.8-test\n", text)

    def test_prepare_ios_tag_runs_compile_only(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            event = directory / "event.json"
            output = directory / "output"
            event.write_text(json.dumps({"ref": "refs/tags/ios-v0.1.8"}))
            environment = {
                "GITHUB_EVENT_PATH": str(event),
                "GITHUB_OUTPUT": str(output),
                "GITHUB_SHA": SHA,
                "GITHUB_RUN_NUMBER": "7",
            }
            with patch.dict("os.environ", environment):
                prepare()
            text = output.read_text()
            self.assertIn("publish=false\n", text)
            self.assertIn("platform=ios\n", text)
            self.assertIn("prerelease=false\n", text)

    def test_prepare_rejects_branch_or_deleted_tag_events(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            event = directory / "event.json"
            output = directory / "output"
            environment = {
                "GITHUB_EVENT_PATH": str(event),
                "GITHUB_OUTPUT": str(output),
                "GITHUB_SHA": SHA,
                "GITHUB_RUN_NUMBER": "1",
            }
            for payload in (
                {"ref": "refs/heads/main"},
                {"ref": "refs/tags/android-v0.1.8", "deleted": True},
                {"ref": "refs/tags/android-v0.1.8", "forced": True},
            ):
                event.write_text(json.dumps(payload))
                with self.subTest(payload=payload), patch.dict(
                    "os.environ", environment
                ):
                    with self.assertRaises(ValueError):
                        prepare()

    def assets(self, directory, version="0.1.8"):
        names = android_package_names(version)
        for name in names:
            (directory / name).write_bytes(name.encode())
        return set(names) | {"SHA256SUMS.txt", "BUILD-INFO.json"}

    def test_missing_platform_prevents_release_creation(self):
        with tempfile.TemporaryDirectory() as temp:
            calls = []
            with self.assertRaises(ValueError):
                publish(
                    Path(temp),
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=lambda *args: calls.append(args),
                )
            self.assertEqual(calls, [])

    def test_package_names_include_universal_and_all_abis(self):
        self.assertEqual(
            android_package_names("0.1.8"),
            [
                "camport-0.1.8-android.apk",
                "camport-0.1.8-arm64-v8a.apk",
                "camport-0.1.8-armeabi-v7a.apk",
                "camport-0.1.8-x86_64.apk",
            ],
        )

    def test_gh_command_treats_missing_asset_delete_as_idempotent(self):
        not_found = subprocess.CompletedProcess(
            [], 1, "", "gh: Not Found (HTTP 404)\n"
        )
        with patch(
            "tool.release.subprocess.run", return_value=not_found
        ) as run:
            result = gh_command(
                "api",
                "--method",
                "DELETE",
                "repos/owner/repo/releases/assets/9",
            )
        self.assertIsNone(result)
        run.assert_called_once()
        with patch("tool.release.subprocess.run", return_value=not_found):
            with self.assertRaisesRegex(RuntimeError, "404"):
                gh_command(
                    "api",
                    "--method",
                    "DELETE",
                    "repos/owner/repo/releases/9",
                )

    def test_missing_split_unknown_and_empty_assets_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            (directory / "camport-0.1.8-arm64-v8a.apk").unlink()
            with self.assertRaisesRegex(ValueError, "missing"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(),
                )
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            (directory / "unexpected.txt").write_text("extra")
            with self.assertRaisesRegex(ValueError, "unexpected"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(),
                )
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            (directory / "camport-0.1.8-x86_64.apk").write_bytes(b"")
            with self.assertRaisesRegex(ValueError, "nonempty"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(),
                )

    def test_ios_tag_does_not_publish_release_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            with self.assertRaises(ValueError):
                publish(
                    directory,
                    "ios-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(),
                )

    def test_rest_create_uses_returned_id_for_upload_and_publication(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh()
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            create = next(
                call
                for call in gh.calls
                if "--method" in call
                and call[call.index("--method") + 1] == "POST"
                and next(
                    (arg for arg in call if str(arg).startswith("repos/")),
                    "",
                ).endswith("/releases")
            )
            self.assertIn("tag_name=android-v0.1.8", create)
            self.assertIn(f"target_commitish={SHA}", create)
            self.assertIn("prerelease=false", create)
            uploads = [
                call
                for call in gh.calls
                if any("/releases/1/assets?name=" in str(arg) for arg in call)
            ]
            self.assertEqual(len(uploads), 6)
            uploaded_names = set()
            for upload in uploads:
                endpoint = next(
                    arg
                    for arg in upload
                    if "/releases/1/assets?name=" in str(arg)
                )
                uploaded_names.add(
                    parse_qs(urlparse(endpoint).query)["name"][0]
                )
                self.assertTrue(
                    endpoint.startswith(
                        "https://uploads.github.com/repos/owner/repo/"
                        "releases/1/assets?name="
                    )
                )
            self.assertEqual(
                uploaded_names,
                {
                    *android_package_names("0.1.8"),
                    "BUILD-INFO.json",
                    "SHA256SUMS.txt",
                },
            )
            patch_call = gh.calls[-1]
            self.assertIn("repos/owner/repo/releases/1", patch_call)
            self.assertIn("draft=false", patch_call)
            self.assertIn("prerelease=false", patch_call)
            self.assertIn("make_latest=legacy", patch_call)
            info = json.loads((directory / "BUILD-INFO.json").read_text())
            self.assertEqual(info["tag"], "android-v0.1.8")
            self.assertEqual(info["channel"], "stable")
            self.assertEqual(info["build_number"], 42)
            self.assertEqual(info["android"], "release signed")
            splits = info["android_abi_splits"]
            self.assertEqual(splits["recommended"], "arm64-v8a")
            self.assertEqual(
                splits["universal"], "camport-0.1.8-android.apk"
            )
            self.assertEqual(
                splits["splits"],
                {
                    "arm64-v8a": "camport-0.1.8-arm64-v8a.apk",
                    "armeabi-v7a": "camport-0.1.8-armeabi-v7a.apk",
                    "x86_64": "camport-0.1.8-x86_64.apk",
                },
            )
            checksums = (directory / "SHA256SUMS.txt").read_text()
            checksum_names = sorted(
                {*android_package_names("0.1.8"), "BUILD-INFO.json"}
            )
            self.assertEqual(
                checksums,
                "".join(
                    f"{hashlib.sha256((directory / name).read_bytes()).hexdigest()}"
                    f"  {name}\n"
                    for name in checksum_names
                ),
            )
            self.assertIn("SHA256SUMS.txt", uploaded_names)

    def test_created_release_id_does_not_depend_on_list_consistency(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh(list_hides_created=True)
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            create_index = next(
                index
                for index, call in enumerate(gh.calls)
                if "--method" in call
                and call[call.index("--method") + 1] == "POST"
                and next(
                    (arg for arg in call if str(arg).startswith("repos/")),
                    "",
                ).endswith("/releases")
            )
            self.assertFalse(
                any(
                    any(
                        str(arg).startswith(
                            "repos/owner/repo/releases?per_page="
                        )
                        for arg in call
                    )
                    for call in gh.calls[create_index + 1:]
                )
            )
            self.assertTrue(gh.releases["android-v0.1.8"]["draft"] is False)

    def test_test_channel_marks_release_prerelease_and_not_latest(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh()
            publish(
                directory,
                "android-v0.1.8-beta.1",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            release = gh.releases["android-v0.1.8-beta.1"]
            self.assertTrue(release["prerelease"])
            self.assertEqual(release["make_latest"], "false")
            self.assertIn("(beta.1)", release["name"])

    def test_tag_collision_and_incomplete_published_release_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            with self.assertRaises(ValueError):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(
                        tag={"object": {"type": "commit", "sha": "b" * 40}}
                    ),
                )
            published = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": False,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [],
            }
            with self.assertRaises(ValueError):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(releases=[published]),
                )

    def test_completed_rerun_is_read_only(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=FakeGh(),
            )
            names = self.assets(directory)
            published = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": False,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {
                        "id": index,
                        "name": name,
                        "size": (directory / name).stat().st_size,
                        "digest": f"sha256:{digest(directory / name)}",
                    }
                    for index, name in enumerate(sorted(names), start=1)
                ],
            }
            gh = FakeGh(releases=[published])
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            self.assertTrue(all(call[0] == "api" for call in gh.calls))
            self.assertFalse(
                any(
                    "--method" in call
                    and call[call.index("--method") + 1] in ("POST", "PATCH")
                    for call in gh.calls
                )
            )

    def test_completed_rerun_rejects_missing_asset_size_or_digest(self):
        for field in ("size", "digest"):
            for value in (None, _UNSET):
                with (
                    self.subTest(field=field, value=value),
                    tempfile.TemporaryDirectory() as temp,
                ):
                    directory = Path(temp)
                    self.assets(directory)
                    publish(
                        directory,
                        "android-v0.1.8",
                        SHA,
                        "owner/repo",
                        42,
                        gh=FakeGh(),
                    )
                    names = self.assets(directory)
                    assets = []
                    for index, name in enumerate(sorted(names), start=1):
                        asset = {
                            "id": index,
                            "name": name,
                            "size": (directory / name).stat().st_size,
                            "digest": f"sha256:{digest(directory / name)}",
                        }
                        if value is _UNSET:
                            asset.pop(field)
                        else:
                            asset[field] = value
                        assets.append(asset)
                    published = {
                        "id": 1,
                        "tag_name": "android-v0.1.8",
                        "draft": False,
                        "prerelease": False,
                        "target_commitish": SHA,
                        "assets": assets,
                    }
                    with self.assertRaisesRegex(ValueError, field):
                        publish(
                            directory,
                            "android-v0.1.8",
                            SHA,
                            "owner/repo",
                            42,
                            gh=FakeGh(releases=[published]),
                        )

    def test_completed_rerun_rejects_mismatched_asset_size(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=FakeGh(),
            )
            names = self.assets(directory)
            apk = "camport-0.1.8-arm64-v8a.apk"
            published = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": False,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {
                        "id": index,
                        "name": name,
                        "size": (
                            (directory / name).stat().st_size + 1
                            if name == apk
                            else (directory / name).stat().st_size
                        ),
                        "digest": f"sha256:{digest(directory / name)}",
                    }
                    for index, name in enumerate(sorted(names), start=1)
                ],
            }
            with self.assertRaisesRegex(ValueError, "size differs"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(releases=[published]),
                )

    def test_completed_rerun_rejects_mismatched_asset_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            # Recreate deterministic generated files with the values publish uses.
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=FakeGh(),
            )
            names = self.assets(directory)
            apk = "camport-0.1.8-arm64-v8a.apk"
            published = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": False,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {
                        "id": index,
                        "name": name,
                        "size": (directory / name).stat().st_size,
                        "digest": (
                            "sha256:" + "0" * 64
                            if name == apk
                            else f"sha256:{digest(directory / name)}"
                        ),
                    }
                    for index, name in enumerate(sorted(names), start=1)
                ],
            }
            with self.assertRaisesRegex(ValueError, "differs"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=FakeGh(releases=[published]),
                )

    def test_completed_rerun_verifies_matching_asset_digests(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=FakeGh(),
            )
            names = self.assets(directory)
            published = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": False,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {
                        "id": index,
                        "name": name,
                        "size": (directory / name).stat().st_size,
                        "digest": f"sha256:{digest(directory / name)}",
                    }
                    for index, name in enumerate(sorted(names), start=1)
                ],
            }
            gh = FakeGh(releases=[published])
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            self.assertFalse(
                any(
                    "--method" in call
                    and call[call.index("--method") + 1] in ("POST", "PATCH")
                    for call in gh.calls
                )
            )

    def test_failed_upload_leaves_release_as_draft(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh(upload_error=RuntimeError("network interruption"))
            with self.assertRaises(RuntimeError):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=gh,
                )
            self.assertTrue(gh.releases["android-v0.1.8"]["draft"])
            self.assertFalse(
                any(
                    "draft=false" in str(arg)
                    for call in gh.calls
                    for arg in call
                )
            )

    def test_draft_rerun_resumes_and_replaces_existing_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            expected = self.assets(directory)
            draft = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": True,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {"id": 9, "name": "camport-0.1.8-android.apk"},
                    {"id": 10, "name": "camport-0.1.8-arm64-v8a.apk"},
                ],
            }
            gh = FakeGh(releases=[draft])
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            self.assertFalse(
                any(
                    "--method" in call
                    and call[call.index("--method") + 1] == "POST"
                    and next(
                        (arg for arg in call if str(arg).startswith("repos/")),
                        "",
                    ).endswith("/releases")
                    for call in gh.calls
                )
            )
            self.assertTrue(
                any(
                    any("releases/assets/9" in str(arg) for arg in call)
                    for call in gh.calls
                )
            )
            self.assertTrue(
                any(
                    any("releases/assets/10" in str(arg) for arg in call)
                    for call in gh.calls
                )
            )
            self.assertTrue(
                all(
                    asset["name"] in expected
                    for asset in gh.releases["android-v0.1.8"]["assets"]
                )
            )
            self.assertEqual(
                {asset["name"] for asset in gh.releases["android-v0.1.8"]["assets"]},
                expected,
            )
            self.assertFalse(gh.releases["android-v0.1.8"]["draft"])

    def test_draft_rerun_resolves_branch_target_commitish(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            draft = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": True,
                "prerelease": False,
                "target_commitish": "main",
                "assets": [],
            }
            gh = FakeGh(releases=[draft])
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            self.assertFalse(gh.releases["android-v0.1.8"]["draft"])
            self.assertTrue(
                any("/commits/main" in str(arg) for call in gh.calls for arg in call)
            )

    def test_existing_release_with_different_target_commitish_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            draft = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": True,
                "prerelease": False,
                "target_commitish": "main",
                "assets": [],
            }
            gh = FakeGh(releases=[draft])
            gh.commits["main"] = "b" * 40
            with self.assertRaisesRegex(ValueError, "different commit"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=gh,
                )
            self.assertTrue(gh.releases["android-v0.1.8"]["draft"])

    def test_tag_move_during_upload_prevents_publication(self):
        class MovingTagGh(FakeGh):
            def __call__(self, *args):
                result = super().__call__(*args)
                if any(
                    str(arg).startswith("https://uploads.github.com/")
                    for arg in args
                ):
                    self.tag = {"object": {"type": "commit", "sha": "b" * 40}}
                return result

        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = MovingTagGh()
            with self.assertRaisesRegex(ValueError, "moved before publication"):
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=gh,
                )
            self.assertTrue(gh.releases["android-v0.1.8"]["draft"])
            self.assertFalse(
                any(
                    "draft=false" in str(arg)
                    for call in gh.calls
                    for arg in call
                )
            )

    def test_publish_awaits_eventually_consistent_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh()
            gh.stale_asset_polls = 2
            with patch("tool.release.time.sleep") as sleep:
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=gh,
                )
            self.assertIn("draft=false", gh.calls[-1])
            sleep.assert_called()

    def test_publish_awaits_uploaded_asset_metadata(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh(stale_metadata_polls=2)
            with patch("tool.release.time.sleep") as sleep:
                publish(
                    directory,
                    "android-v0.1.8",
                    SHA,
                    "owner/repo",
                    42,
                    gh=gh,
                )
            self.assertIn("draft=false", gh.calls[-1])
            self.assertEqual(sleep.call_count, 2)

    def test_mismatched_uploaded_asset_prevents_publication(self):
        cases = (
            (
                "digest",
                {"upload_digest": "sha256:" + "0" * 64},
            ),
            (
                "size differs",
                {"upload_size_delta": 1},
            ),
        )
        for message, options in cases:
            with (
                self.subTest(message=message),
                tempfile.TemporaryDirectory() as temp,
                patch("tool.release.time.sleep"),
            ):
                directory = Path(temp)
                self.assets(directory)
                gh = FakeGh(**options)
                with self.assertRaisesRegex(ValueError, message):
                    publish(
                        directory,
                        "android-v0.1.8",
                        SHA,
                        "owner/repo",
                        42,
                        gh=gh,
                    )
                self.assertTrue(gh.releases["android-v0.1.8"]["draft"])
                self.assertFalse(
                    any(
                        "draft=false" in str(arg)
                        for call in gh.calls
                        for arg in call
                    )
                )

    def test_annotated_tag_is_peeled_using_tag_namespace(self):
        calls = []

        def gh(*args):
            calls.append(args)
            if "/git/ref/tags/" in args[1]:
                return {"object": {"type": "tag", "sha": "c" * 40}}
            return {"object": {"type": "commit", "sha": SHA}}

        self.assertEqual(tag_commit("owner/repo", "android-v0.1.8", gh), SHA)
        self.assertIn("/git/ref/tags/android-v0.1.8", calls[0][1])
        self.assertIn("/git/tags/", calls[1][1])

    def test_build_number_reserves_abi_version_code_offsets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            for invalid in (None, 0, 2_099_996_001):
                with (
                    self.subTest(build_number=invalid),
                    self.assertRaisesRegex(ValueError, "Invalid build number"),
                ):
                    publish(
                        directory,
                        "android-v0.1.8",
                        SHA,
                        "owner/repo",
                        invalid,
                        gh=FakeGh(),
                    )
            gh = FakeGh()
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                2_099_996_000,
                gh=gh,
            )
            self.assertFalse(gh.releases["android-v0.1.8"]["draft"])

    def test_published_rerun_does_not_write_generated_files(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=FakeGh(),
            )
            names = self.assets(directory)
            published = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": False,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {
                        "id": index,
                        "name": name,
                        "size": (directory / name).stat().st_size,
                        "digest": f"sha256:{digest(directory / name)}",
                    }
                    for index, name in enumerate(sorted(names), start=1)
                ],
            }
            (directory / "BUILD-INFO.json").unlink()
            (directory / "SHA256SUMS.txt").unlink()
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=FakeGh(releases=[published]),
            )
            self.assertFalse((directory / "BUILD-INFO.json").exists())
            self.assertFalse((directory / "SHA256SUMS.txt").exists())

    def test_draft_rerun_removes_unexpected_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            expected = self.assets(directory)
            draft = {
                "id": 1,
                "tag_name": "android-v0.1.8",
                "draft": True,
                "prerelease": False,
                "target_commitish": SHA,
                "assets": [
                    {"id": 8, "name": "unexpected.bin"},
                    {"id": 9, "name": "camport-0.1.8-android.apk"},
                ],
            }
            gh = FakeGh(releases=[draft])
            publish(
                directory,
                "android-v0.1.8",
                SHA,
                "owner/repo",
                42,
                gh=gh,
            )
            self.assertTrue(
                any(
                    any("releases/assets/8" in str(arg) for arg in call)
                    for call in gh.calls
                )
            )
            self.assertEqual(
                {asset["name"] for asset in gh.releases["android-v0.1.8"]["assets"]},
                expected,
            )
            self.assertFalse(gh.releases["android-v0.1.8"]["draft"])


if __name__ == "__main__":
    unittest.main()
