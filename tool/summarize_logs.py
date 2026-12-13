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
    values = [record["duration_ms"] for record in records
              if isinstance(record.get("duration_ms"), (int, float))]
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


def _event_counts(records):
    return dict(sorted(Counter(record["event"] for record in records).items()))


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
