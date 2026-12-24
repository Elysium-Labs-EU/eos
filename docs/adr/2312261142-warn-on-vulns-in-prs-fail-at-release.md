# 2312261142. Warn on vulnerabilities in PRs, fail them at release

Date: 2026-12-23
Status: Accepted

## Context

- `task ci` ran `govulncheck`, so the `CI` check and the merge queue failed on
  any reachable finding.
- A newly published CVE turned every PR red at once, including PRs that did
  not touch the affected code (issue #375).
- `release.yml` had no vulnerability scan.

## Decision

- `task ci` no longer runs `lint:govulncheck`. `ci.yml` runs it in a separate
  step that reports a warning and a job summary.
- `osv-scan.yml` warns on pull requests. It still fails on push, schedule and
  manual runs. `OSV Scanner` is not a required check.
- `release.yml` fails on findings: `govulncheck` for linux and darwin, and
  `osv-scan.yml` called as a reusable workflow.

## Rejected

- **Keep the hard gate on PRs**: blocks unrelated work until someone bumps the
  dependency or toolchain.
- **`continue-on-error` on the step**: hides the outcome behind a green step
  with no readable message. The step writes its own warning instead.

## Consequences

- A PR that introduces a vulnerable dependency can merge. The warning, the
  weekly OSV run and Dependabot surface it.
- A release is blocked until findings are fixed, including ones published
  after the last merge.
- A passing local `task ci` says nothing about vulnerabilities. Run
  `task lint:govulncheck` for that.
