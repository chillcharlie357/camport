import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tool.release import build_version, eligible_pr, prepare, publish, tag_commit
import json


SHA = "a" * 40


class FakeGh:
    """Stateful GitHub fake modelling the release publish flow.

    A draft release has no git tag yet, so `releases/tags/{tag}` is not used;
    releases are looked up through the list endpoint and their numeric id.
    """

    def __init__(self, releases=(), tag=None, upload_error=None):
        self.calls = []
        self.releases = {r["tag_name"]: dict(r) for r in releases}
        self._next_id = max((r.get("id", 0) for r in releases), default=0)
        self.tag = tag
        self.upload_error = upload_error
        self.stale_asset_polls = 0

    def __call__(self, *args):
        self.calls.append(args)
        if args[0] == "api":
            return self._api(args)
        if args[:2] == ("release", "create"):
            return self._create(args)
        if args[:2] == ("release", "upload"):
            return self._upload(args)
        return {}

    def _api(self, args):
        path = args[1]
        if "/git/ref/tags/" in path:
            return self.tag
        if "/releases/tags/" in path:
            return self.releases.get(path.rsplit("/", 1)[-1])
        clean = path.split("?")[0]
        if clean.endswith("/releases"):
            return list(self.releases.values())
        if "/releases/" in clean:
            rid = int(clean.rsplit("/", 1)[-1])
            release = next((r for r in self.releases.values()
                            if r.get("id") == rid), None)
            if release is not None and self.stale_asset_polls > 0:
                self.stale_asset_polls -= 1
                return {**release, "assets": []}
            return release
        return {}

    def _create(self, args):
        tag = args[2]
        self._next_id += 1
        release = {"id": self._next_id, "tag_name": tag, "draft": True,
                   "target_commitish": None, "assets": []}
        if "--target" in args:
            release["target_commitish"] = args[args.index("--target") + 1]
        self.releases[tag] = release
        return f"https://github.com/owner/repo/releases/tag/{tag}"

    def _upload(self, args):
        if self.upload_error is not None:
            raise self.upload_error
        tag = args[2]
        start = args.index("--clobber") + 1
        names = {a.rsplit("/", 1)[-1] for a in args[start:]}
        self.releases[tag]["assets"] = [{"name": n} for n in sorted(names)]
        return ""


class ReleaseTests(unittest.TestCase):
    def test_main_push_waits_for_merged_pr_and_emits_one_version(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            event = directory / 'event.json'
            output = directory / 'output'
            pubspec = directory / 'pubspec.yaml'
            pubspec.write_text('version: 0.1.0+1\n')
            event.write_text(json.dumps({'ref': 'refs/heads/main'}))
            pr = {'number': 12, 'merged_at': '2026-11-10T10:00:00Z',
                  'merge_commit_sha': SHA,
                  'base': {'ref': 'main', 'repo': {'full_name': 'owner/repo'}}}
            environment = {'GITHUB_EVENT_PATH': str(event), 'GITHUB_OUTPUT': str(output),
                           'GITHUB_REPOSITORY': 'owner/repo', 'GITHUB_SHA': SHA,
                           'GITHUB_RUN_NUMBER': '3'}
            with patch.dict('os.environ', environment), \
                    patch('tool.release.gh_command', side_effect=[[], [pr]]), \
                    patch('tool.release.time.sleep') as sleep:
                prepare(pubspec)
            self.assertIn('version=0.1.3\n', output.read_text())
            self.assertIn(f'sha={SHA}\n', output.read_text())
            self.assertIn('publish=true\n', output.read_text())
            sleep.assert_called_once()

    def test_direct_main_push_has_no_release_outputs(self):
        with tempfile.TemporaryDirectory() as temp:
            event = Path(temp) / 'event.json'
            output = Path(temp) / 'output'
            event.write_text('{"ref":"refs/heads/main"}')
            with patch.dict('os.environ', {'GITHUB_EVENT_PATH': str(event),
                            'GITHUB_OUTPUT': str(output), 'GITHUB_REPOSITORY': 'owner/repo',
                            'GITHUB_SHA': SHA}), \
                    patch('tool.release.gh_command', return_value=[]), \
                    patch('tool.release.time.sleep'):
                prepare()
            self.assertEqual(output.read_text(), 'publish=false\n')

    def test_non_main_push_cannot_prepare_release(self):
        with tempfile.TemporaryDirectory() as temp:
            event = Path(temp) / 'event.json'
            event.write_text('{"ref":"refs/heads/develop"}')
            with patch.dict('os.environ', {'GITHUB_EVENT_PATH': str(event),
                            'GITHUB_REPOSITORY': 'owner/repo', 'GITHUB_SHA': SHA}):
                with self.assertRaises(ValueError):
                    prepare()

    def test_only_merged_main_pr_matching_push_is_eligible(self):
        valid = {"number": 12, "merged_at": "2026-11-10T10:00:00Z",
                 "base": {"ref": "main"}, "merge_commit_sha": SHA}
        self.assertEqual(eligible_pr([valid], SHA), 12)
        for change in ({"merged_at": None}, {"base": {"ref": "develop"}},
                       {"merge_commit_sha": "b" * 40}):
            self.assertIsNone(eligible_pr([{**valid, **change}], SHA))
        self.assertIsNone(eligible_pr([], SHA))

    def test_versions_are_deterministic_and_accept_gaps(self):
        self.assertEqual(build_version("version: 0.1.0+1\n", 1), "0.1.1")
        self.assertEqual(build_version("version: 1.2.3+4\n", 9), "1.2.12")
        self.assertEqual(build_version("version: 1.2.3+4\n", 9), "1.2.12")
        for run in (0, -1, 2_100_000_001):
            with self.assertRaises(ValueError):
                build_version("version: 0.1.0+1", run)
        for content in ("", "version: invalid", "version: 1.0.0-dev.1",
                        "version: 1.2.3\nversion: 1.2.4"):
            with self.assertRaises(ValueError):
                build_version(content, 1)

    def assets(self, directory):
        names = [f"camport-0.1.1-{platform}" for platform in
                 ("android.apk", "macos.zip", "windows-x64.zip")]
        for name in names:
            (directory / name).write_bytes(name.encode())
        return set(names) | {"SHA256SUMS.txt", "BUILD-INFO.json"}

    def test_missing_platform_prevents_release_creation(self):
        with tempfile.TemporaryDirectory() as temp:
            calls = []
            with self.assertRaises(ValueError):
                publish(Path(temp), "0.1.1", SHA, "owner/repo", 12,
                        gh=lambda *args: calls.append(args))
            self.assertEqual(calls, [])

    def test_all_assets_upload_to_draft_before_publication(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh()
            publish(directory, "0.1.1", SHA, "owner/repo", 12, gh=gh)
            create = next(c for c in gh.calls if c[:2] == ("release", "create"))
            self.assertIn("--draft", create)
            self.assertTrue(any(c[:2] == ("release", "upload") for c in gh.calls))
            patch_call = gh.calls[-1]
            self.assertIn("--method", patch_call)
            self.assertIn("draft=false", patch_call)
            self.assertIn("make_latest=legacy", patch_call)
            self.assertTrue((directory / "SHA256SUMS.txt").is_file())

    def test_tag_collision_and_incomplete_published_release_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            with self.assertRaises(ValueError):
                publish(directory, "0.1.1", SHA, "owner/repo", 12,
                        gh=FakeGh(tag={"object": {"type": "commit", "sha": "b" * 40}}))
            published = {"id": 1, "tag_name": "v0.1.1", "draft": False,
                         "target_commitish": SHA, "assets": []}
            with self.assertRaises(ValueError):
                publish(directory, "0.1.1", SHA, "owner/repo", 12,
                        gh=FakeGh(releases=[published],
                                  tag={"object": {"type": "commit", "sha": SHA}}))

    def test_completed_rerun_is_read_only(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            names = self.assets(directory)
            published = {"id": 1, "tag_name": "v0.1.1", "draft": False,
                         "target_commitish": SHA,
                         "assets": [{"name": n} for n in names]}
            gh = FakeGh(releases=[published],
                        tag={"object": {"type": "commit", "sha": SHA}})
            publish(directory, "0.1.1", SHA, "owner/repo", 12, gh=gh)
            self.assertTrue(all(c[0] == "api" for c in gh.calls))
            self.assertFalse(any(c[:2] == ("release", "upload") for c in gh.calls))

    def test_failed_upload_leaves_release_as_draft(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh(upload_error=RuntimeError('network interruption'))
            with self.assertRaises(RuntimeError):
                publish(directory, '0.1.1', SHA, 'owner/repo', 12, gh=gh)
            self.assertFalse(any('--method' in c for c in gh.calls))

    def test_draft_rerun_resumes_without_creating_another_release(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            expected = self.assets(directory)
            draft = {"id": 1, "tag_name": "v0.1.1", "draft": True,
                     "target_commitish": SHA,
                     "assets": [{"name": n} for n in expected]}
            gh = FakeGh(releases=[draft])
            publish(directory, '0.1.1', SHA, 'owner/repo', 12, gh=gh)
            self.assertFalse(any(c[:2] == ('release', 'create') for c in gh.calls))
            self.assertTrue(any(c[:2] == ('release', 'upload') for c in gh.calls))
            self.assertIn('draft=false', gh.calls[-1])

    def test_publish_awaits_eventually_consistent_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            self.assets(directory)
            gh = FakeGh()
            gh.stale_asset_polls = 2
            with patch('tool.release.time.sleep') as sleep:
                publish(directory, '0.1.1', SHA, 'owner/repo', 12, gh=gh)
            self.assertIn('draft=false', gh.calls[-1])
            sleep.assert_called()

    def test_annotated_tag_is_peeled_using_tag_namespace(self):
        calls = []
        def gh(*args):
            calls.append(args)
            if '/git/ref/tags/' in args[1]:
                return {'object': {'type': 'tag', 'sha': 'c' * 40}}
            return {'object': {'type': 'commit', 'sha': SHA}}
        self.assertEqual(tag_commit('owner/repo', 'v0.1.1', gh), SHA)
        self.assertIn('/git/ref/tags/v0.1.1', calls[0][1])
        self.assertIn('/git/tags/', calls[1][1])


if __name__ == "__main__":
    unittest.main()
