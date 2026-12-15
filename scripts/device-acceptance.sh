#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Run Android device acceptance diagnostics and summarize the captured log.

Usage: scripts/device-acceptance.sh [--serial SERIAL] [--events N]
                                    [--screenshot FILE] [--output FILE]
                                    [--json] [--follow]

Prints the device, CamPort package and foreground activity through
scripts/device-status.sh, saves the last N CAMPORT_EVENT records from logcat,
and summarizes that file with tool/summarize_logs.py. N defaults to 50; use 0
for the full current logcat buffer.

Options:
  -s, --serial SERIAL   Select a device. Defaults to ANDROID_SERIAL or the
                        single attached device.
      --events N        Number of recent CAMPORT_EVENT records to capture
                        (default: 50; 0 means the whole current buffer).
      --screenshot FILE Save the current screen via scripts/device-status.sh.
  -o, --output FILE     Write the captured log to FILE instead of
                        output/logs/device-acceptance-<timestamp>.log.
      --json            Also write a JSON summary beside the log file.
      --follow          Stream through scripts/capture-logs.sh until Ctrl-C,
                        then summarize the captured file.
  -h, --help            Show this help.
EOF
}

serial="${ANDROID_SERIAL:-}"
count=50
output=""
screenshot=""
follow=false
json=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --follow) follow=true; shift ;;
    --json) json=true; shift ;;
    -s|--serial|--events|--screenshot|-o|--output)
      [[ -n "${2:-}" && "$2" != -* ]] || { usage >&2; exit 2; }
      case "$1" in
        -s|--serial) serial="$2" ;;
        --events) count="$2" ;;
        --screenshot) screenshot="$2" ;;
        -o|--output) output="$2" ;;
      esac
      shift 2
      ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ ! "$count" =~ ^[0-9]+$ ]]; then
  echo "--events must be a non-negative integer." >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_dir="$(cd "$script_dir/.." && pwd)"
source "$script_dir/dev.sh"
if ! command -v adb >/dev/null 2>&1; then
  echo "adb not found. Set ANDROID_HOME or add platform-tools to PATH." >&2
  exit 2
fi

if [[ -z "$serial" ]]; then
  devices=$(adb devices -l)
  case "$(awk 'NR > 1 && NF >= 2 {n++} END {print n+0}' <<< "$devices")" in
    0) echo "No Android device attached. Connect USB and enable USB debugging." >&2; exit 1 ;;
    1) serial=$(awk 'NR > 1 && NF >= 2 {print $1}' <<< "$devices") ;;
    *) echo "Multiple devices attached. Select one with --serial SERIAL." >&2; exit 2 ;;
  esac
fi

status_args=(--serial "$serial" --events 5)
if [[ -n "$screenshot" ]]; then
  status_args+=(--screenshot "$screenshot")
fi
"$script_dir/device-status.sh" "${status_args[@]}"

if [[ -z "$output" ]]; then
  timestamp="$(date +%Y%m%d-%H%M%S)"
  output="output/logs/device-acceptance-${timestamp}.log"
fi
mkdir -p "$(dirname "$output")"

if [[ "$follow" == true ]]; then
  trap 'true' INT TERM
  "$script_dir/capture-logs.sh" --serial "$serial" --output "$output" || true
  trap - INT TERM
else
  adb_args=(-s "$serial" logcat -d -v threadtime)
  if [[ "$count" -eq 0 ]]; then
    adb "${adb_args[@]}" | LC_ALL=C awk '/CAMPORT_EVENT /' > "$output"
  else
    adb "${adb_args[@]}" | LC_ALL=C awk '/CAMPORT_EVENT /' | tail -n "$count" > "$output"
  fi
  if [[ ! -s "$output" ]]; then
    echo "No CAMPORT_EVENT records captured. Check the build and reproduce in Debug or Profile." >&2
  fi
fi

if [[ ! -f "$output" ]]; then
  echo "Log file was not created: $output" >&2
  exit 1
fi

echo "Log: $output"
summary_status=0
python3 "$repo_dir/tool/summarize_logs.py" "$output" || summary_status=$?
if [[ "$json" == true ]]; then
  json_output="${output%.log}.json"
  python3 "$repo_dir/tool/summarize_logs.py" --json "$output" > "$json_output" || summary_status=$?
  echo "JSON summary: $json_output"
fi
exit "$summary_status"
