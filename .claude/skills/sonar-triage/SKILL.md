---
name: sonar-triage
description: Triage SonarQube Cloud findings for eos (project Elysium-Labs-EU_eos). Use when a Sonar check fails, the user asks about Sonar issues, hotspots, quality gate, or coverage on new code. Pulls findings through the REST API, verifies each against source, then sorts into fix, false positive, or accept.
---

# Sonar triage

Project key `Elysium-Labs-EU_eos`, org `elysium-labs-eu`, host `https://sonarcloud.io`.

## Step 0: separate scan failure from findings

A red `SonarQube Scan` job can mean the scan never ran. Read the job log first.
`HTTP 403 Forbidden ... Please check ... SONAR_TOKEN` means the token is bad.
Stop there: no findings exist to triage. Tell the user to rotate the `SONAR_TOKEN` repo secret.
A skipped scan (Dependabot PR) shows green but analysed nothing; do not read it as clean.

## Step 1: check the token locally

Needs `SONAR_TOKEN` in the shell (a SonarQube Cloud user token). Never print it.
```bash
curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $SONAR_TOKEN" \
  https://sonarcloud.io/api/authentication/validate
```
Use the bearer header, never `?token=` in the URL.
Network calls need the sandbox off (`dangerouslyDisableSandbox`); the user has approved this for sonarcloud.io.

## Step 2: pull findings

Scope with `pullRequest=<n>` or `branch=<name>`. Omit both for the default branch.
```bash
B='https://sonarcloud.io/api'; P='Elysium-Labs-EU_eos'; A="Authorization: Bearer $SONAR_TOKEN"
curl -s -H "$A" "$B/qualitygates/project_status?projectKey=$P&pullRequest=N"
curl -s -H "$A" "$B/issues/search?organization=elysium-labs-eu&componentKeys=$P&pullRequest=N&resolved=false&ps=100"
curl -s -H "$A" "$B/hotspots/search?projectKey=$P&pullRequest=N&status=TO_REVIEW"
curl -s -H "$A" "$B/measures/component?component=$P&pullRequest=N&metricKeys=new_coverage,new_duplicated_lines_density"
```
Parse with `jq`: keep rule, severity, component, line, message.

## Step 3: verify, then classify

Read the flagged source at each `component:line`. Do not trust the message.
- **Fix**: real defect. Fix in code, run `task ci`.
- **False positive**: Sonar misreads the code. Suppress in `sonar-project.properties` with a `sonar.issue.ignore.multicriteria` entry scoped to rule plus file, and a comment explaining why. Sonar ignores `#nosec`. See the `go:S2077` entry for the pattern.
- **Accept**: real but deliberate. Mark with `api/issues/do_transition` (`transition=accept` or `falsepositive`) only after the user agrees.
- **Coverage on new code**: gate failures here are not issues. Shell scripts are excluded via `sonar.coverage.exclusions`.

Hotspots are not issues: review each (`SAFE` or `FIXED`) against source, never bulk-close.

## Rules

- Verify before claiming a defect, same as `eos-diagnose`.
- Never change issue status or suppress a rule without the user's go-ahead.
- Report counts by severity, then each finding as `rule file:line verdict`.
