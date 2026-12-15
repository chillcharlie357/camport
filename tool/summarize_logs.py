#!/usr/bin/env python3
"""Validate and summarize CamPort structured diagnostic logs."""

import argparse
import json
import math
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SCHEMA = ROOT / "docs" / "observability" / "log-schema.json"
CORRELATION_KEYS = ("op_id", "session_id", "scan_id", "job_id")


def load_schema(path=DEFAULT_SCHEMA):
    schema = json.loads(Path(path).read_text(encoding="utf-8"))
    required = {"version", "prefix", "max_record_bytes", "required", "levels",
                "statuses", "events", "fields"}
    missing = required - schema.keys()
    if missing:
        raise ValueError(f"diagnostic schema is missing: {sorted(missing)}")
    return schema


def _percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    index = max(0, math.ceil(fraction * len(ordered)) - 1)
    return ordered[index]


def _duration_summary(records):
    values = [
        value
        for record in records
        if (value := _record_timing(record)) is not None
    ]
    if not values:
        return {"count": 0, "min": None, "p50": None,
                "p95": None, "max": None}
    return {
        "count": len(values),
        "min": min(values),
        "p50": _percentile(values, 0.50),
        "p95": _percentile(values, 0.95),
        "max": max(values),
        "mean": round(statistics.fmean(values), 1),
    }


def _record_timing(record):
    duration = record.get("duration_ms")
    if isinstance(duration, (int, float)):
        return duration
    fields = record.get("fields")
    if not isinstance(fields, dict):
        return None
    for key in ("total_ms", "elapsed_ms", "local_ms", "remote_ms",
                "thumbnail_ms", "range_ms"):
        value = fields.get(key)
        if isinstance(value, (int, float)):
            return value
    return None


def _event_counts(records):
    return dict(sorted(Counter(record["event"] for record in records).items()))


def _performance_summary(records):
    by_stage = defaultdict(list)
    for record in records:
        value = _record_timing(record)
        if value is None:
            continue
        fields = record.get("fields")
        stage = fields.get("stage") if isinstance(fields, dict) else None
        by_stage[(record["event"], stage or "-")].append(value)
    summary = []
    for (event, stage), values in by_stage.items():
        summary.append({
            "event": event,
            "stage": stage,
            **_duration_summary([
                {"duration_ms": value} for value in values
            ]),
        })
    summary.sort(key=lambda item: (
        -(item["p95"] or 0),
        item["event"],
        item["stage"],
    ))
    return summary


def _slow_events(records):
    slow = []
    for record in records:
        fields = record.get("fields")
        if not isinstance(fields, dict) or fields.get("slow") is not True:
            continue
        threshold_count = fields.get("threshold_count")
        slow.append({
            "seq": record.get("seq"),
            "event": record.get("event"),
            "stage": fields.get("stage"),
            "metric_ms": _record_timing(record),
            "threshold_ms": fields.get("threshold_ms"),
            "metric_count": (
                fields.get("queued_count")
                if threshold_count is not None
                else None
            ),
            "threshold_count": threshold_count,
            "op_id": record.get("op_id"),
            "session_id": record.get("session_id"),
            "scan_id": record.get("scan_id"),
            "job_id": record.get("job_id"),
        })
    slow.sort(key=lambda item: (
        -(item["metric_ms"] or 0),
        -(item["metric_count"] or 0),
        item["seq"] or 0,
    ))
    return slow


def _thumbnail_summary(records):
    thumbnails = [
        record
        for record in records
        if record.get("event") in {
            "thumbnail.loaded",
            "thumbnail.unavailable",
            "thumbnail.failed",
            "thumbnail.viewport",
        }
    ]
    loaded = [r for r in thumbnails if r["event"] == "thumbnail.loaded"]
    unavailable = [
        r for r in thumbnails if r["event"] == "thumbnail.unavailable"
    ]
    failed = [r for r in thumbnails if r["event"] == "thumbnail.failed"]

    def reasons(items):
        counts = Counter()
        for item in items:
            fields = item.get("fields")
            if isinstance(fields, dict) and isinstance(fields.get("reason"), str):
                counts[fields["reason"]] += 1
        return dict(sorted(counts.items()))

    def stages(items):
        counts = Counter()
        for item in items:
            fields = item.get("fields")
            if isinstance(fields, dict):
                counts[fields.get("stage", "-")] += 1
        return dict(sorted(counts.items()))

    return {
        "loaded": len(loaded),
        "unavailable": len(unavailable),
        "failed": len(failed),
        "failure_reasons": reasons(failed),
        "unavailable_reasons": reasons(unavailable),
        "viewports_all_failed": sum(
            1
            for record in thumbnails
            if record["event"] == "thumbnail.viewport"
            and isinstance(record.get("fields"), dict)
            and record["fields"].get("all_failed") is True
        ),
        "stages": {
            "loaded": stages(loaded),
            "unavailable": stages(unavailable),
            "failed": stages(failed),
        },
        "no_success": bool(failed) and not loaded,
    }


def _is_error(record):
    return record.get("status") in {"error", "timeout"} or "error" in record


def summarize_records(records, issues, sources):
    groups = []
    for id_type in CORRELATION_KEYS:
        by_id = defaultdict(list)
        for record in records:
            value = record.get(id_type)
            if isinstance(value, str) and value:
                by_id[value].append(record)
        for value, members in by_id.items():
            groups.append({
                "id_type": id_type,
                "id": value,
                "records": len(members),
                "errors": sum(1 for record in members if _is_error(record)),
                "duration_ms": _duration_summary(members),
                "events": _event_counts(members),
            })
    groups.sort(key=lambda group: (
        -group["errors"],
        -(group["duration_ms"]["p95"] or 0),
        group["id_type"],
        group["id"],
    ))

    errors = [record for record in records if _is_error(record)]
    errors.sort(key=lambda record: (
        0 if record.get("status") == "error" else 1,
        -(record.get("duration_ms") or 0),
        record.get("seq", 0),
    ))
    return {
        "sources": sources,
        "records": len(records),
        "issues": issues,
        "event_counts": _event_counts(records),
        "error_counts": dict(sorted(Counter(
            error.get("event", "unknown") for error in errors).items())),
        "duration_ms": _duration_summary(records),
        "performance": _performance_summary(records),
        "slow_events": _slow_events(records),
        "thumbnails": _thumbnail_summary(records),
        "groups": groups,
        "errors": [
            {
                "seq": error.get("seq"),
                "event": error.get("event"),
                "status": error.get("status"),
                "duration_ms": error.get("duration_ms"),
                "op_id": error.get("op_id"),
                "session_id": error.get("session_id"),
                "scan_id": error.get("scan_id"),
                "job_id": error.get("job_id"),
                "error": error.get("error"),
            }
            for error in errors
        ],
    }


def parse_lines(lines, schema, source="<stdin>"):
    required = set(schema["required"])
    levels = set(schema["levels"])
    statuses = set(schema["statuses"])
    events = set(schema["events"])
    fields = set(schema["fields"])
    prefix = schema["prefix"]
    records = []
    issues = []

    for line_number, line in enumerate(lines, 1):
        start = line.find(prefix)
        if start < 0:
            continue
        payload = line[start + len(prefix):].strip()
        try:
            record = json.loads(payload)
        except json.JSONDecodeError as error:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"invalid JSON: {error.msg}",
            })
            continue
        if not isinstance(record, dict):
            issues.append({
                "source": source,
                "line": line_number,
                "problem": "event record is not an object",
            })
            continue

        missing = required - record.keys()
        if missing:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"missing required fields: {sorted(missing)}",
            })
            continue
        if record.get("v") != schema["version"]:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"unsupported schema version: {record.get('v')!r}",
            })
            continue
        if not isinstance(record.get("seq"), int):
            issues.append({
                "source": source,
                "line": line_number,
                "problem": "seq is not an integer",
            })
            continue
        if record.get("level") not in levels:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"unknown level: {record.get('level')!r}",
            })
            continue
        if record.get("status") not in statuses:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"unknown status: {record.get('status')!r}",
            })
            continue
        if record.get("event") not in events:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"unknown event: {record.get('event')!r}",
            })
            continue
        record_fields = record.get("fields", {})
        if not isinstance(record_fields, dict):
            issues.append({
                "source": source,
                "line": line_number,
                "problem": "fields is not an object",
            })
            continue
        unknown_fields = set(record_fields) - fields
        if unknown_fields:
            issues.append({
                "source": source,
                "line": line_number,
                "problem": f"unknown fields: {sorted(unknown_fields)}",
            })
            continue
        for key in ("ts",):
            if not isinstance(record.get(key), str):
                issues.append({
                    "source": source,
                    "line": line_number,
                    "problem": f"{key} is not a string",
                })
                break
        else:
            records.append(record)
    return records, issues


def _print_duration(label, duration):
    if duration["count"] == 0:
        print(f"{label}: no timed events")
        return
    print(
        f"{label}: n={duration['count']} "
        f"p50={duration['p50']}ms p95={duration['p95']}ms "
        f"max={duration['max']}ms"
    )


def print_text(summary):
    print("Sources: " + ", ".join(summary["sources"]))
    print(f"Records: {summary['records']}")
    print(f"Invalid records: {len(summary['issues'])}")
    _print_duration("Duration", summary["duration_ms"])

    print("Events:")
    if summary["event_counts"]:
        for event, count in summary["event_counts"].items():
            print(f"  {event}: {count}")
    else:
        print("  (none)")

    print("Errors:")
    if summary["errors"]:
        for error in summary["errors"]:
            detail = error["error"] or {}
            code = detail.get("error_code", "unknown")
            stage = detail.get("stage", "unknown")
            message = detail.get("message")
            suffix = f" message={message}" if message else ""
            ids = " ".join(
                f"{key}={error[key]}"
                for key in CORRELATION_KEYS
                if error.get(key)
            )
            print(
                f"  seq={error['seq']} {error['event']} "
                f"status={error['status']} stage={stage} code={code}"
                f"{f' {ids}' if ids else ''}{suffix}"
            )
    else:
        print("  (none)")

    print("Performance by event and stage:")
    if summary["performance"]:
        for item in summary["performance"]:
            print(
                f"  {item['event']} stage={item['stage']} "
                f"n={item['count']} p50={item['p50']}ms "
                f"p95={item['p95']}ms max={item['max']}ms"
            )
    else:
        print("  (none)")

    print("Slow events:")
    if summary["slow_events"]:
        for item in summary["slow_events"]:
            ids = " ".join(
                f"{key}={item[key]}"
                for key in CORRELATION_KEYS
                if item.get(key)
            )
            stage = f" stage={item['stage']}" if item.get("stage") else ""
            if item.get("threshold_count") is not None:
                metric = (
                    f"metric={item['metric_count']} count "
                    f"threshold={item['threshold_count']} count"
                )
            else:
                metric = (
                    f"metric={item['metric_ms']}ms "
                    f"threshold={item['threshold_ms']}ms"
                )
            print(
                f"  seq={item['seq']} {item['event']}{stage} {metric}"
                f"{f' {ids}' if ids else ''}"
            )
    else:
        print("  (none)")

    thumbnails = summary["thumbnails"]
    print(
        "Thumbnails: "
        f"loaded={thumbnails['loaded']} "
        f"unavailable={thumbnails['unavailable']} "
        f"failed={thumbnails['failed']}"
    )
    if thumbnails["failure_reasons"]:
        print(
            "  failure reasons: "
            + ", ".join(
                f"{reason}={count}"
                for reason, count in thumbnails["failure_reasons"].items()
            )
        )
    if thumbnails["unavailable_reasons"]:
        print(
            "  unavailable reasons: "
            + ", ".join(
                f"{reason}={count}"
                for reason, count
                in thumbnails["unavailable_reasons"].items()
            )
        )
    if thumbnails["viewports_all_failed"]:
        print(
            "  viewports with no ready visible item: "
            f"{thumbnails['viewports_all_failed']}"
        )
    if thumbnails["no_success"]:
        print("  detection: no successful thumbnail requests in this log")

    print("Correlated operations:")
    if summary["groups"]:
        for group in summary["groups"]:
            duration = group["duration_ms"]
            timing = (
                f" p95={duration['p95']}ms"
                if duration["p95"] is not None
                else ""
            )
            print(
                f"  {group['id_type']}={group['id']} "
                f"records={group['records']} errors={group['errors']}{timing}"
            )
            print(
                "    "
                + ", ".join(
                    f"{event}={count}"
                    for event, count in group["events"].items()
                )
            )
    else:
        print("  (none)")

    if summary["issues"]:
        print("Contract issues:")
        for issue in summary["issues"]:
            print(
                f"  {issue['source']}:{issue['line']}: {issue['problem']}"
            )


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "paths",
        nargs="*",
        default=["-"],
        help="log files to read; use - or omit for stdin",
    )
    parser.add_argument("--json", action="store_true", help="emit JSON")
    parser.add_argument("--schema", type=Path, default=DEFAULT_SCHEMA)
    args = parser.parse_args(argv)

    try:
        schema = load_schema(args.schema)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        parser.exit(2, f"cannot load diagnostic schema: {error}\n")

    records = []
    issues = []
    sources = []
    try:
        for path in args.paths:
            if path == "-":
                source = "<stdin>"
                lines = sys.stdin
            else:
                source = path
                lines = Path(path).open(encoding="utf-8", errors="replace")
            sources.append(source)
            with lines if path != "-" else _null_context(lines):
                parsed, problems = parse_lines(lines, schema, source)
            records.extend(parsed)
            issues.extend(problems)
    except OSError as error:
        parser.exit(2, f"cannot read diagnostic log: {error}\n")

    summary = summarize_records(records, issues, sources)
    if args.json:
        print(json.dumps(summary, indent=2, ensure_ascii=False))
    else:
        print_text(summary)
    return 1 if issues else 0


class _null_context:
    def __init__(self, value):
        self.value = value

    def __enter__(self):
        return self.value

    def __exit__(self, *args):
        return False


if __name__ == "__main__":
    raise SystemExit(main())
