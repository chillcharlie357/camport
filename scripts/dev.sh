#!/usr/bin/env bash
# CamPort shared build environment. Source it from any worktree, then run the
# `tool/flutterw` wrapper (it already resolves the shared Flutter SDK, pub cache,
# Gradle cache and Android SDK). The one thing flutterw does NOT set is the JDK,
# which Gradle needs — that is what this script adds.
#
#   source scripts/dev.sh
#   ./tool/flutterw --no-version-check test
#   ./tool/flutterw --no-version-check build apk --debug
#
# Or run a single command under this environment:
#   scripts/dev.sh ./tool/flutterw --no-version-check test

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
repo="$(cd "$here/.." && pwd)"

# Gradle needs a JDK on PATH; override with your own JDK if it differs.
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}"

android="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$android" ]; then
    for sdk in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
        if [ -d "$sdk" ]; then
            android="$sdk"
            break
        fi
    done
fi
if [ -n "$android" ]; then
    export ANDROID_HOME="$android"
    export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$android}"
fi

export PATH="$JAVA_HOME/bin:$PATH"
[ -n "${ANDROID_HOME:-}" ] && export PATH="$ANDROID_HOME/platform-tools:$PATH"

if [ $# -gt 0 ]; then
    exec "$@"
fi
