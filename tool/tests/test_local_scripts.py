import json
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

    def acceptance(self, devices, *args):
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
    "shell pidof com.example.camport") echo '4242' ;;
    "shell dumpsys activity services com.example.camport")
        echo 'ServiceRecord{abc u0 com.example.camport/.TransferService}'
        echo '  isForeground=true'
        echo '  foregroundId=77'
        echo '  full dump marker' ;;
    "shell dumpsys power")
        echo '  mWakefulness=Awake'
        echo '  mStayOn=true'
        echo '  Wake Locks: size=1'
        echo "  PARTIAL_WAKE_LOCK 'camport:transfer'"
        echo '  full dump marker' ;;
    "logcat -d -v raw"|"logcat -d -v threadtime")
        echo 'CAMPORT_EVENT old'
        echo '12-14 00:00:00.000  100  100 I flutter : CAMPORT_EVENT {"v":1,"seq":2,"ts":"2026-12-14T00:00:00Z","event":"network.joined","level":"info","status":"ok"}'
        echo '12-14 00:00:01.000  200  200 I PowerManagerService: greeze wake lock'
        echo '12-14 00:00:01.500  202  202 I ActivityManager: unrelated log'
        echo '12-14 00:00:02.000  201  201 I ActivityManager: unrelated system log' ;;
    "logcat -v threadtime")
        echo 'CAMPORT_EVENT {"v":1,"seq":2,"ts":"2026-12-14T00:00:00Z","event":"network.joined","level":"info","status":"ok"}' ;;
    *) exit 91 ;;
esac
''')
        return subprocess.run(
            [ROOT / "scripts/device-acceptance.sh", *args],
            cwd=self.work, env=dict(self.env, DEVICES=devices),
            capture_output=True, text=True, timeout=10,
        )

    def test_device_acceptance_captures_log_and_json_summary(self):
        output = self.work / "logs" / "accept.log"
        result = self.acceptance(
            "phone device", "--serial", "phone", "--events", "1",
            "--output", str(output), "--json",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        captured = output.read_text()
        self.assertIn("network.joined", captured)
        self.assertNotIn("CAMPORT_EVENT old", captured)
        self.assertNotIn("unrelated log", captured)
        summary = json.loads(output.with_suffix(".json").read_text())
        self.assertEqual(summary["records"], 1)
        for value in ("versionName=1.2", "mCurrentFocus", "Records: 1",
                      "JSON summary:"):
            self.assertIn(value, result.stdout)
        self.assertNotIn("unrelated log", result.stdout)

    def test_device_acceptance_system_context_is_trimmed_and_windowed(self):
        output = self.work / "logs" / "accept.log"
        result = self.acceptance(
            "phone device", "--serial", "phone", "--events", "1",
            "--output", str(output), "--system-context",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("System context:", result.stdout)
        context = output.with_suffix(".system.log").read_text()
        for value in (
            "4242", "isForeground=true", "foregroundId=77",
            "mWakefulness=Awake", "mStayOn=true",
            "PARTIAL_WAKE_LOCK 'camport:transfer'",
            "PowerManagerService:", "greeze",
        ):
            self.assertIn(value, context)
        for value in (
            "unrelated log", "unrelated system log", "full dump marker",
        ):
            self.assertNotIn(value, context)

    def test_device_acceptance_without_system_context_has_no_sidecar(self):
        output = self.work / "logs" / "accept.log"
        result = self.acceptance(
            "phone device", "--serial", "phone", "--events", "1",
            "--output", str(output),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(output.with_suffix(".system.log").exists())

    def test_device_acceptance_follow_summarizes_captured_log(self):
        output = self.work / "logs" / "follow.log"
        result = self.acceptance(
            "phone device", "--serial", "phone", "--follow",
            "--output", str(output),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("network.joined", result.stdout)
        self.assertIn("Log:", result.stdout)

    def test_device_acceptance_validates_device_and_events(self):
        output = self.work / "logs" / "accept.log"
        result = self.acceptance("", "--output", str(output))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No Android device", result.stderr)

        result = self.acceptance(
            "phone device", "--serial", "phone", "--events", "abc",
            "--output", str(output),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--events", result.stderr)

    def test_device_acceptance_help(self):
        result = subprocess.run(
            [ROOT / "scripts/device-acceptance.sh", "--help"],
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0)
        for value in (
            "--events", "--follow", "--json", "--output", "--system-context",
        ):
            self.assertIn(value, result.stdout)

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

    def test_check_runs_and_reports_android_unit_tests(self):
        for path in ("scripts/dev.sh", "scripts/check.sh", "tool/flutterw"):
            target = self.work / path
            target.parent.mkdir(exist_ok=True)
            shutil.copy2(ROOT / path, target)
        self.executable("bin/dart", 'echo "Format $*"\n')
        self.executable("bin/flutter", '''
if [[ " $* " == *" test "* ]]; then
    echo "All tests passed!"
else
    echo "Analyze $*"
fi
''')
        self.executable(
            "android/gradlew",
            'if [[ "$*" == *":app:testDebugUnitTest"* ]]; then\n'
            '  echo "Android native tests passed"\n'
            '  exit 0\n'
            'fi\nexit 92\n',
        )
        self.executable(
            "bin/python3",
            'printf "Ran 1 test in 0.001s\\n\\nOK\\n"\n',
        )
        result = subprocess.run(
            [self.work / "scripts/check.sh"], cwd=self.work,
            env=dict(
                self.env,
                FLUTTER_ROOT=str(self.work),
                PATH=f"{self.work / 'bin'}:{os.environ['PATH']}",
            ),
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS  Android", result.stdout)
        log, = (self.work / "output/logs").glob("check-*.log")
        self.assertIn(":app:testDebugUnitTest", log.read_text())
