import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from tool.summarize_logs import (
    DEFAULT_SCHEMA,
    load_schema,
    main,
    parse_lines,
    summarize_records,
)


def record(event, **values):
    payload = {
        "v": 1,
        "seq": values.pop("seq", 1),
        "ts": "2026-12-13T12:00:00.000Z",
        "level": values.pop("level", "info"),
        "event": event,
        "status": values.pop("status", "ok"),
        **values,
    }
    return "12-13 20:00:00.000 I/flutter: CAMPORT_EVENT " + json.dumps(payload)


class SummarizeLogsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.schema = load_schema(DEFAULT_SCHEMA)

    def test_valid_records_are_grouped_and_timed(self):
        lines = [
            record(
                "gallery.scan.started",
                seq=1,
                scan_id="scan-1",
                fields={"page_size": 20},
            ),
            record(
                "gallery.scan.first_image",
                seq=2,
                scan_id="scan-1",
                duration_ms=120,
            ),
            "unrelated adb line\n",
        ]
        records, issues = parse_lines(lines, self.schema)
        summary = summarize_records(records, issues, ["test.log"])

        self.assertEqual(issues, [])
        self.assertEqual(summary["records"], 2)
        self.assertEqual(summary["groups"][0]["id"], "scan-1")
        self.assertEqual(summary["groups"][0]["duration_ms"]["p50"], 120)
        self.assertEqual(
            summary["event_counts"]["gallery.scan.started"],
            1,
        )

    def test_invalid_json_and_unknown_events_are_reported(self):
        lines = [
            "CAMPORT_EVENT {not-json",
            record("unknown.event", seq=2),
            record(
                "app.started",
                seq=3,
                fields={"unsafe_field": True},
            ),
        ]
        records, issues = parse_lines(lines, self.schema)

        self.assertEqual(records, [])
        self.assertEqual(len(issues), 3)
        self.assertIn("invalid JSON", issues[0]["problem"])
        self.assertIn("unknown event", issues[1]["problem"])
        self.assertIn("unknown fields", issues[2]["problem"])

    def test_errors_are_prioritized_over_successful_groups(self):
        records, issues = parse_lines(
            [
                record(
                    "gallery.page.loaded",
                    seq=1,
                    scan_id="success",
                    duration_ms=5,
                ),
                record(
                    "gallery.page.failed",
                    seq=2,
                    scan_id="failure",
                    status="error",
                    duration_ms=50,
                    error={
                        "stage": "gallery_first_page",
                        "error_type": "StateError",
                        "error_code": "state",
                        "retryable": False,
                    },
                ),
            ],
            self.schema,
        )
        summary = summarize_records(records, issues, ["test.log"])

        self.assertEqual(issues, [])
        self.assertEqual(summary["groups"][0]["id"], "failure")
        self.assertEqual(summary["groups"][0]["errors"], 1)
        self.assertEqual(
            summary["errors"][0]["error"]["error_code"],
            "state",
        )

    def test_json_output_and_failure_exit_code(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "camport.log"
            path.write_text(
                record("app.started", seq=1) + "\n",
                encoding="utf-8",
            )
            output = io.StringIO()
            with redirect_stdout(output):
                status = main(["--json", str(path)])
            self.assertEqual(status, 0)
            summary = json.loads(output.getvalue())
            self.assertEqual(summary["records"], 1)
            self.assertEqual(summary["issues"], [])

            path.write_text("CAMPORT_EVENT {bad\n", encoding="utf-8")
            output = io.StringIO()
            with redirect_stdout(output):
                status = main(["--json", str(path)])
            self.assertEqual(status, 1)
            self.assertEqual(len(json.loads(output.getvalue())["issues"]), 1)


if __name__ == "__main__":
    unittest.main()
