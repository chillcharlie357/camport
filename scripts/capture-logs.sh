#!/usr/bin/env bash
set -euo pipefail

serial=""
output=""

usage() {
  cat <<'EOF'
Capture CamPort structured diagnostics from an Android device.

Usage: scripts/capture-logs.sh [--serial SERIAL] [--output FILE]

Only lines containing "CAMPORT_EVENT " are kept. The default output is
output/logs/camport-<timestamp>.log. Ctrl-C stops capture normally.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--serial)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      serial="$2"
      shift 2
      ;;
    -o|--output)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      output="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
done

if ! command -v adb >/dev/null 2>&1; then
  echo "adb not found; install Android platform-tools or add it to PATH" >&2
  exit 2
fi

timestamp="$(date +%Y%m%d-%H%M%S)"
output="${output:-output/logs/camport-${timestamp}.log}"
mkdir -p "$(dirname "$output")"

adb_args=()
if [[ -n "$serial" ]]; then
  adb_args=(-s "$serial")
fi

trap 'exit 0' INT TERM
echo "Capturing CamPort diagnostics to $output" >&2
adb "${adb_args[@]}" logcat -v threadtime \
  | grep --line-buffered -F 'CAMPORT_EVENT ' \
  | tee "$output"
