#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 0 ]]; then
  echo "Usage: scripts/check.sh" >&2
  exit 2
fi

cd "$(dirname "$0")/.."
source scripts/dev.sh
mkdir -p output/logs
log="output/logs/check-$(date +%Y%m%d-%H%M%S)-$$.log"
echo "Log: $PWD/$log"

run_check() {
  local name="$1" start status
  shift
  printf '\n== %s ==\n' "$*" >> "$log"
  start=$(wc -l < "$log")
  if "$@" >> "$log" 2>&1; then
    printf 'PASS  %s  ' "$name"
    tail -n "+$((start + 1))" "$log" | awk '
      /^Ran [0-9]+ tests? / {tests=$0}
      /^BUILD SUCCESSFUL/ {build=$0}
      NF {last=$0}
      END {print (tests ? tests : (build ? build : last))}
    '
  else
    status=$?
    echo "FAIL  $name (exit $status)" >&2
    tail -n "+$((start + 1))" "$log" | awk '
      /\[E\]|^FAIL: |^ERROR: |^Changed |^ *error |Exception: |Error: / {print; found=1}
      {recent[NR % 10]=$0}
      END {
        if (!found) for (line=NR-9; line<=NR; line++) if (line>0) print recent[line % 10]
      }
    ' | tail -n 12 >&2
    echo "Full log: $PWD/$log" >&2
    exit "$status"
  fi
}

run_check Format tool/flutterw --dart format --output=none --set-exit-if-changed lib test
run_check Analyze tool/flutterw --no-version-check analyze --no-pub
run_check Flutter tool/flutterw --no-version-check test --no-pub --reporter expanded
run_check Python python3 -m unittest discover -s tool/tests -v
run_check Android ./android/gradlew -p android :app:testDebugUnitTest --offline --console=plain
