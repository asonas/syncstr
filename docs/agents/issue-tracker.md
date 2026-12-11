# Issue tracker: GitHub

Issues and specs for this repo live in GitHub Issues on this repository. Use `gh` for issue operations.

## Conventions

- **Create**: `gh issue create` with a title and description.
- **Read**: `gh issue view <number> --comments` before acting; also check linked pull requests and sub-issues.
- **List**: `gh issue list` filtered by state and label; raise `--limit` when the default may truncate the result.
- **Comment**: add findings and verification results with `gh issue comment`.
- **Labels**: use the mapping in [triage-labels.md](triage-labels.md). Add or remove one label at a time with `gh issue edit --add-label` or `--remove-label` so unrelated labels are kept. Create a mapped label with `gh label create` the first time it is needed.
- **Resolve**: close with `gh issue close`, using `--reason completed` or `--reason "not planned"`. Link the pull request or verification result in a comment.
- **References**: use `#<number>` or the issue URL. Earlier Linear identifiers such as `ASO-48` remain historical references; do not create Linear issues or migrate them without a separate request.

## When a skill says "publish to the issue tracker"

Create a GitHub issue in this repository.

## When a skill says "fetch the relevant ticket"

Read the GitHub issue, including its comments, linked pull requests and sub-issues.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a single issue with **child** issues as tickets, all in this repository.

- **Map**: an issue labeled `wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: a sub-issue of the map, labeled `wayfinder:<type>` (`research`/`prototype`/`grilling`/`task`). Keep ticket order explicit in the map body.
- **Blocking**: record blockers in the ticket body as `Blocked by #<number>`. Check each blocker's current state before treating a ticket as unblocked; closing as not planned does not by itself prove a prerequisite was satisfied.
- **Frontier query**: list the map's open children, exclude assigned tickets and tickets with open blockers, then choose the first eligible ticket in map order.
- **Claim**: assign the ticket to the driving developer as the session's first write.
- **Resolve**: comment with the answer and verification results, close the ticket, and append a summary and ticket link to the map's Decisions-so-far.

**PRs as a request surface: no.**
