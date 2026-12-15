## Agent skills

### Issue tracker

Issues for this repo live in GitHub Issues; use `gh` from this checkout. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the five canonical labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: read the root `GLOSSARY.md` and `docs/adr/` when they exist. See `docs/agents/domain.md`.

For Sony partial reads and orientation, start at `docs/research/sony-ptpip-protocol.md`. Use `scripts/device-status.sh` for an Android snapshot and `scripts/capture-logs.sh` for continuous diagnostics.

### Build & toolchain

Use the shared Flutter SDK, pub cache, Gradle cache and Android SDK; do not reinstall per worktree. Source `scripts/dev.sh` (sets `JAVA_HOME` for Gradle, which `tool/flutterw` does not), then run `tool/flutterw --no-version-check <cmd>` for analyze/test/build.

After dependency setup, run `scripts/check.sh` for the four local CI checks. Full logs go to `output/logs/check-*.log`.
