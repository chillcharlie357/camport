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
    print_text,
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

    def test_performance_is_grouped_by_event_and_stage_with_slow_events(self):
        records, issues = parse_lines(
            [
                record(
                    "thumbnail.loaded",
                    seq=1,
                    op_id="preview-1",
                    fields={
                        "stage": "repository",
                        "total_ms": 400,
                    },
                ),
                record(
                    "thumbnail.loaded",
                    seq=2,
                    op_id="preview-1",
                    level="warning",
                    fields={
                        "stage": "repository",
                        "total_ms": 600,
                    },
                ),
                record(
                    "thumbnail.loaded",
                    seq=3,
                    op_id="preview-1",
                    level="warning",
                    fields={
                        "stage": "repository",
                        "total_ms": 1800,
                        "slow": True,
                        "threshold_ms": 1500,
                    },
                ),
                record(
                    "preview.stage",
                    seq=4,
                    op_id="preview-1",
                    fields={
                        "stage": "remote_method",
                        "elapsed_ms": 900,
                    },
                ),
                record(
                    "thumbnail.viewport",
                    seq=5,
                    level="warning",
                    fields={
                        "visible_count": 8,
                        "prefetch_count": 4,
                        "queued_count": 12,
                        "in_flight": 2,
                        "slow": True,
                        "threshold_count": 8,
                    },
                ),
            ],
            self.schema,
        )
        summary = summarize_records(records, issues, ["test.log"])

        self.assertEqual(issues, [])
        repository = next(
            item for item in summary["performance"]
            if item["event"] == "thumbnail.loaded"
        )
        self.assertEqual(repository["count"], 3)
        self.assertEqual(repository["p50"], 600)
        self.assertEqual(repository["p95"], 1800)
        self.assertEqual(repository["max"], 1800)
        self.assertEqual(len(summary["slow_events"]), 2)
        timed = next(
            item for item in summary["slow_events"]
            if item["event"] == "thumbnail.loaded"
        )
        self.assertEqual(timed["metric_ms"], 1800)
        self.assertEqual(timed["threshold_ms"], 1500)
        self.assertEqual(timed["op_id"], "preview-1")
        viewport = next(
            item for item in summary["slow_events"]
            if item["event"] == "thumbnail.viewport"
        )
        self.assertEqual(viewport["metric_count"], 12)
        self.assertEqual(viewport["threshold_count"], 8)
        self.assertIsNone(viewport["metric_ms"])
        output = io.StringIO()
        with redirect_stdout(output):
            print_text(summary)
        self.assertIn(
            "thumbnail.viewport metric=12 count threshold=8 count",
            output.getvalue(),
        )
        self.assertNotIn("threshold=8ms", output.getvalue())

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

    def test_thumbnail_outcomes_and_failure_reasons_are_summarized(self):
        records, issues = parse_lines(
            [
                record(
                    "thumbnail.loaded",
                    seq=1,
                    fields={"stage": "repository", "file_id": "a"},
                ),
                record(
                    "thumbnail.loaded",
                    seq=2,
                    fields={"stage": "adapter", "file_id": "a"},
                ),
                record(
                    "thumbnail.unavailable",
                    seq=3,
                    fields={
                        "stage": "repository",
                        "file_id": "b",
                        "reason": "too_large",
                    },
                ),
                record(
                    "thumbnail.failed",
                    seq=4,
                    fields={
                        "stage": "repository",
                        "file_id": "c",
                        "reason": "version_changed",
                    },
                ),
                record(
                    "thumbnail.viewport",
                    seq=5,
                    fields={"visible_count": 4, "all_failed": True},
                ),
            ],
            self.schema,
        )
        summary = summarize_records(records, issues, ["test.log"])

        self.assertEqual(issues, [])
        thumbnails = summary["thumbnails"]
        self.assertEqual(thumbnails["loaded"], 2)
        self.assertEqual(thumbnails["unavailable"], 1)
        self.assertEqual(thumbnails["failed"], 1)
        self.assertEqual(
            thumbnails["failure_reasons"],
            {"version_changed": 1},
        )
        self.assertEqual(
            thumbnails["unavailable_reasons"],
            {"too_large": 1},
        )
        self.assertEqual(thumbnails["viewports_all_failed"], 1)
        self.assertFalse(thumbnails["no_success"])
        output = io.StringIO()
        with redirect_stdout(output):
            print_text(summary)
        self.assertIn(
            "Thumbnails: loaded=2 unavailable=1 failed=1",
            output.getvalue(),
        )
        self.assertIn(
            "failure reasons: version_changed=1",
            output.getvalue(),
        )
        self.assertIn(
            "viewports with no ready visible item: 1",
            output.getvalue(),
        )

    def test_thumbnail_summary_flags_logs_with_no_successes(self):
        records, issues = parse_lines(
            [
                record(
                    "thumbnail.failed",
                    seq=1,
                    fields={
                        "stage": "repository",
                        "file_id": "a",
                        "reason": "session_changed",
                    },
                ),
            ],
            self.schema,
        )
        summary = summarize_records(records, issues, ["test.log"])

        self.assertEqual(issues, [])
        self.assertTrue(summary["thumbnails"]["no_success"])
        output = io.StringIO()
        with redirect_stdout(output):
            print_text(summary)
        self.assertIn(
            "detection: no successful thumbnail requests in this log",
            output.getvalue(),
        )


if __name__ == "__main__":
    unittest.main()
