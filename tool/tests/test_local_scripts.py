import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class LocalScriptsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)
        self.env = dict(os.environ, ANDROID_HOME=str(self.work), ANDROID_SERIAL="")

    def executable(self, path, body):
        target = self.work / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("#!/usr/bin/env bash\nset -eu\n" + body)
        target.chmod(0o755)

    def status(self, devices, *args):
        self.executable("platform-tools/adb", r'''
if [[ "$*" == "devices -l" ]]; then
    printf 'List of devices attached\n%s\n' "$DEVICES"
    exit 0
fi
[[ "$1" == "-s" && "$2" == "phone" ]] || exit 90
shift 2
case "$*" in
    "shell dumpsys package com.example.camport")
        printf 'versionCode=7\nversionName=1.2\nlastUpdateTime=2026-12-14\n' ;;
    "shell dumpsys window") echo 'mCurrentFocus=Window{u0 com.example.camport/.MainActivity}' ;;
    "exec-out screencap -p") printf '\211PNG\r\n\032\nexample' ;;
    "logcat -d -v raw")
        echo 'CAMPORT_EVENT old'
        echo 'CAMPORT_EVENT {"v":1,"seq":2,"ts":"2026-12-14T00:00:00Z","event":"network.joined","level":"info","status":"ok"}'
        echo 'unrelated log' ;;
    *) exit 91 ;;
esac
''')
        return subprocess.run(
            [ROOT / "scripts/device-status.sh", *args],
            cwd=self.work, env=dict(self.env, DEVICES=devices),
            capture_output=True, text=True, timeout=10,
        )

    def test_requires_one_authorized_device(self):
        for devices, message in (
            ("", "No Android device"),
            ("phone unauthorized", "authorize USB"),
            ("phone offline", "offline"),
            ("phone device\nother device", "--serial"),
        ):
            with self.subTest(devices=devices):
                result = self.status(devices)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_selected_device_and_filtered_event_summary(self):
        result = self.status(
            "other device\nphone device product:example",
            "--serial", "phone", "--events", "1", "--summary",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        for value in ("versionName=1.2", "lastUpdateTime=", ".MainActivity",
                      "network.joined", "Records: 1"):
            self.assertIn(value, result.stdout)
        self.assertNotIn("unrelated log", result.stdout)
        self.assertNotIn("CAMPORT_EVENT old", result.stdout)
        self.assertNotIn("Screenshot:", result.stdout)

    def test_screenshot_preserves_existing_files(self):
        path = self.work / "output" / "device screen.png"
        result = self.status("phone device", "--screenshot", path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(path.read_bytes(), b"\x89PNG\r\n\x1a\nexample")
        path.write_bytes(b"existing")
        result = self.status("phone device", "--screenshot", path)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(path.read_bytes(), b"existing")

    def test_check_keeps_failure_and_exit_code_without_flooding_console(self):
        for path in ("scripts/dev.sh", "scripts/check.sh", "tool/flutterw"):
            target = self.work / path
            target.parent.mkdir(exist_ok=True)
            shutil.copy2(ROOT / path, target)
        self.executable("bin/dart", 'echo "Format $*"\n')
        self.executable("bin/flutter", '''
if [[ " $* " == *" test "* ]]; then
    echo "portrait regression [E]"
    for line in {1..100}; do echo "verbose detail $line"; done
    exit 17
fi
echo "Analyze $*"
''')
        result = subprocess.run(
            [self.work / "scripts/check.sh"], cwd=self.work,
            env=dict(self.env, FLUTTER_ROOT=str(self.work)),
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 17, result.stderr)
        self.assertIn("portrait regression", result.stderr)
        self.assertNotIn("verbose detail", result.stderr)
        log, = (self.work / "output/logs").glob("check-*.log")
        self.assertIn(str(log), result.stderr)
        self.assertIn("verbose detail 100", log.read_text())
