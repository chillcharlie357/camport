## Agent skills

### Issue tracker

Issues for this repo live in GitHub Issues; use `gh` from this checkout. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the five canonical labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: read the root `GLOSSARY.md` and `docs/adr/` when they exist. See `docs/agents/domain.md`.

For Sony partial reads and orientation, start at `docs/research/sony-ptpip-protocol.md`. Use `scripts/device-acceptance.sh` for one-click Android diagnostics (device status, bounded log capture, summary); `scripts/device-status.sh` and `scripts/capture-logs.sh` remain available for snapshots and continuous capture.

### Documentation maintenance

Update documentation in the same change as the implementation. Any change to behavior, protocol findings, UI flows, diagnostics, tooling commands, validation status, or limitations must update the affected `README.md`, `README.zh-CN.md`, `docs/wiki/`, `docs/research/`, `docs/observability/`, and tool guides. Do not defer doc alignment to a follow-up commit; if an update is blocked, record why in the change and link the follow-up issue.

### Build & toolchain

Use the shared Flutter SDK, pub cache, Gradle cache and Android SDK; do not reinstall per worktree. The shared SDK lives at the repository root `.tools/flutter` (override with `FLUTTER_ROOT`) and is gitignored. Source `scripts/dev.sh` (sets `JAVA_HOME` for Gradle, which `tool/flutterw` does not), then run `tool/flutterw --no-version-check <cmd>` for analyze/test/build.

After dependency setup, run `scripts/check.sh` for the four local CI checks. Full logs go to `output/logs/check-*.log`.
