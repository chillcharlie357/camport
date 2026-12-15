#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/device-status.sh [--serial SERIAL] [--events N] [--summary] [--screenshot FILE]
Show Android devices, CamPort version, foreground activity and the last N
CAMPORT_EVENT records (default 5). --summary also analyzes these records.
Select a device with --serial or ANDROID_SERIAL. Screenshots never overwrite files.
EOF
}

serial="${ANDROID_SERIAL:-}"
count=5
summary=false
screenshot=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --summary) summary=true; shift ;;
    -s|--serial|--events|--screenshot)
      [[ -n "${2:-}" && "$2" != -* ]] || { usage >&2; exit 2; }
      case "$1" in
        -s|--serial) serial="$2" ;;
        --events) count="$2" ;;
        --screenshot) screenshot="$2" ;;
      esac
      shift 2
      ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ ! "$count" =~ ^[1-9][0-9]*$ ]]; then
  echo "--events must be a positive integer." >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
source "$script_dir/dev.sh"
if ! command -v adb >/dev/null 2>&1; then
  echo "adb not found. Set ANDROID_HOME or add platform-tools to PATH." >&2
  exit 2
fi

devices=$(adb devices -l)
printf '%s\n' "$devices"
if [[ -z "$serial" ]]; then
  case "$(awk 'NR > 1 && NF >= 2 {n++} END {print n+0}' <<< "$devices")" in
    0) echo "No Android device attached. Connect USB and enable USB debugging." >&2; exit 1 ;;
    1) serial=$(awk 'NR > 1 && NF >= 2 {print $1}' <<< "$devices") ;;
    *) echo "Multiple devices attached. Select one with --serial SERIAL." >&2; exit 2 ;;
  esac
fi
state=$(awk -v serial="$serial" 'NR > 1 && $1 == serial {print $2}' <<< "$devices")
case "$state" in
  device) ;;
  unauthorized) echo "Unlock $serial and authorize USB debugging." >&2; exit 1 ;;
  offline) echo "$serial is offline. Reconnect the device." >&2; exit 1 ;;
  *) echo "Device $serial unavailable (${state:-not listed})." >&2; exit 1 ;;
esac

device=(adb -s "$serial")
package=com.example.camport
echo "Device: $serial  Package: $package"
"${device[@]}" shell dumpsys package "$package" | awk '
  /versionName=|versionCode=|lastUpdateTime=/ {sub(/^[ \t]+/, ""); print; found=1}
  END {if (!found) print "Package not installed or version unavailable."}
'
"${device[@]}" shell dumpsys window | awk '
  /mCurrentFocus=.*\// {focus=$0}
  /mFocusedApp=.*\// {app=$0}
  END {print "Foreground:", (focus ? focus : (app ? app : "unknown"))}
'

if [[ -n "$screenshot" ]]; then
  umask 077
  mkdir -p "$(dirname "$screenshot")"
  [[ ! -e "$screenshot" && ! -L "$screenshot" ]] || { echo "Path exists: $screenshot" >&2; exit 1; }
  temporary=$(mktemp "${screenshot}.XXXXXX")
  trap 'rm -f "$temporary"' EXIT
  "${device[@]}" exec-out screencap -p > "$temporary"
  if [[ "$(od -An -tx1 -N8 "$temporary" | tr -d '[:space:]')" != 89504e470d0a1a0a ]]; then
    echo "Invalid screenshot from adb." >&2
    exit 1
  fi
  ln "$temporary" "$screenshot"
  echo "Screenshot: $screenshot"
fi

events=$("${device[@]}" logcat -d -v raw | LC_ALL=C awk '/CAMPORT_EVENT /' | tail -n "$count")
if [[ -z "$events" ]]; then
  echo "No CAMPORT_EVENT records in logcat. Check the build and reproduce in Debug or Profile."
else
  printf '%s\n' "$events"
  if [[ "$summary" == true ]]; then
    python3 "$script_dir/../tool/summarize_logs.py" <<< "$events"
  fi
fi
