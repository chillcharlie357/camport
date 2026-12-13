# Issue tracker: GitHub

Issues and specs for this repo live in GitHub Issues. The repository is `chillcharlie357/camport`; use the `gh` CLI for all operations.

## Conventions

- **Create an issue**: `gh issue create --title "..." --body "..."`. Use a heredoc for multi-line bodies.
- **Read an issue**: `gh issue view <number> --json number,title,body,labels,comments`.
- **List issues**: `gh issue list --state open --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'` with appropriate `--label` and `--state` filters.
- **Make an issue a sub-issue of a parent**: `gh issue create --parent <parent> ...`, or `gh issue edit <parent> --add-sub-issue <child>` (`gh` 2.94+). Older `gh`: `gh api --method POST repos/<owner>/<repo>/issues/<parent>/sub_issues -F sub_issue_id=<child-db-id>` (database id, as in **Blocking** below). Without sub-issues, put `Part of #<parent>` at the top of the child body.
- **Blocking**: GitHub's native issue dependencies are canonical. Add an edge with `gh issue create --blocked-by <n>,<n> ...` or `gh issue edit <child> --add-blocked-by <blocker>` (`gh` 2.94+). Older `gh`: `gh api --method POST repos/<owner>/<repo>/issues/<child>/dependencies/blocked_by -F issue_id=<blocker-db-id>`, where `<blocker-db-id>` is the blocker's numeric database id, not the `#number` or `node_id`. Where dependencies aren't available, put `Blocked by: #<n>, #<n>` at the top of the child body. A ticket is unblocked when every blocker is closed.
- **Count open blockers**: `gh api repos/<owner>/<repo>/issues/<n> --jq .issue_dependencies_summary.blocked_by` (open blockers only; 0 means startable). `gh issue view <n> --json blockedBy` also lists closed blockers, so filter it: `--jq '[.blockedBy.nodes[] | select(.state == "OPEN")] | length'`.
- **Comment on an issue**: `gh issue comment <number> --body "..."`.
- **Apply / remove labels**: `gh issue edit <number> --add-label "..."` / `--remove-label "..."`.
- **Close**: post the explanation with `gh issue comment <number> --body "..."`, then `gh issue close <number>`. On an already-closed issue, `gh issue close --comment` drops the comment and still exits 0.

Infer the repo from `git remote -v`; `gh` does this automatically inside a clone. Before the first issue creation of a session, confirm `gh repo view --json nameWithOwner` reports `chillcharlie357/camport`. File issues only into the user's own repo, never the skills source repository.

## Pull requests as a triage surface

**PRs as a request surface: no.** External pull requests are not treated as feature requests by triage.

When enabled later, PRs can use the corresponding `gh pr` operations. GitHub shares one number space across issues and PRs; resolve an ambiguous `#N` with `gh pr view N` and fall back to `gh issue view N`.

## When a skill says "publish to the issue tracker"

Create a GitHub issue.

## When a skill says "fetch the relevant ticket"

Read it with `gh issue view <number>` as above.

## Wayfinding operations

Used by `/wayfinder`. The map is a single issue labelled `wayfinder:map`, with child issues as tickets.

- **Map**: create an issue labelled `wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: link it to the map as a GitHub sub-issue. If sub-issues aren't enabled, add it to a task list in the map body and put `Part of #<map>` at the top of the child body. Use `wayfinder:<type>` labels (`research` / `prototype` / `grilling` / `task`). Once claimed, assign it to the driving developer.
- **Blocking**: use native GitHub issue dependencies as described above.
- **Frontier query**: list the map's open children, then drop any with an open blocker or assignee; first in map order wins.
- **Claim**: `gh issue edit <n> --add-assignee @me`; this is the session's first write to the issue.
- **Resolve**: comment with the answer, close the issue, then append a context pointer (gist + link) to the map's Decisions-so-far.
