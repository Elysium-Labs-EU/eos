#!/usr/bin/env bash
# Change-scoped go-crap gate ("Change-Risk Analysis").
#
# go-crap has no native diff/baseline mode, so this wrapper runs a full CRAP
# scan (coverage needs the whole module) and then fails ONLY on functions whose
# own lines this change modified relative to the base ref. Pre-existing debt in
# untouched functions -- even in a file you edited elsewhere -- does not block.
#
#   GO_CRAP_BASE       base ref (default: origin/main); CI sets it to PR target
#   GO_CRAP_THRESHOLD  CRAP threshold (default: 20; go-crap's own default is 30)
#
# Pure bash + python3 (no gawk), so it runs the same on macOS and Linux CI.
set -euo pipefail

THRESHOLD="${GO_CRAP_THRESHOLD:-20}"
BASE="${GO_CRAP_BASE:-origin/main}"

command -v go-crap >/dev/null 2>&1 || {
  echo "go-crap not found. Run: go install github.com/padiazg/go-crap@latest" >&2
  exit 1
}

# CI checkouts are often shallow; make the base ref resolvable.
if ! git rev-parse --verify --quiet "$BASE" >/dev/null 2>&1; then
  git fetch --quiet origin "${BASE#origin/}" 2>/dev/null || true
fi
if git rev-parse --verify --quiet "$BASE" >/dev/null 2>&1; then
  DIFF_BASE="$(git merge-base "$BASE" HEAD 2>/dev/null || echo "$BASE")"
else
  echo "go-crap-gate: base ref '$BASE' unresolvable; nothing to compare against, passing." >&2
  exit 0
fi

CHANGED_GO="$(git diff --name-only "$DIFF_BASE" HEAD -- '*.go' | grep -v '_test\.go$' || true)"
if [[ -z "$CHANGED_GO" ]]; then
  echo "go-crap-gate: no non-test Go files changed vs $BASE; nothing to gate."
  exit 0
fi

TMP_JSON="$(mktemp -t gocrap.XXXXXX)"
trap 'rm -f "$TMP_JSON"' EXIT
# "./..." and not ".": go-crap treats "." as the root package only.
go-crap scan ./... --exclude '.*_test\.go' --format json -o "$TMP_JSON"

python3 - "$DIFF_BASE" "$THRESHOLD" "$TMP_JSON" <<'PY'
import json, os, re, subprocess, sys

diff_base = sys.argv[1]
threshold = float(sys.argv[2])
entries = json.load(open(sys.argv[3]))["entries"]

# go-crap may report absolute paths (or paths under a symlinked/mounted
# workspace, as in the CI container). Git diff paths are repo-relative, so
# normalize every entry to repo-relative form or nothing ever matches.
repo_root = os.path.realpath(subprocess.run(
    ["git", "rev-parse", "--show-toplevel"],
    capture_output=True, text=True, check=True,
).stdout.strip())
for e in entries:
    f = e["file"]
    if os.path.isabs(f):
        e["file"] = os.path.relpath(os.path.realpath(f), repo_root)
    elif f.startswith("./"):
        e["file"] = f[2:]

# Non-test Go files changed vs the base.
changed_files = [
    f for f in subprocess.run(
        ["git", "diff", "--name-only", diff_base, "HEAD", "--", "*.go"],
        capture_output=True, text=True, check=True,
    ).stdout.split()
    if not f.endswith("_test.go")
]

# New-side line numbers touched in each changed file (from -U0 hunk headers).
hunk_re = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
changed_lines = {}
for f in changed_files:
    out = subprocess.run(
        ["git", "diff", "-U0", diff_base, "HEAD", "--", f],
        capture_output=True, text=True, check=True,
    ).stdout
    touched = set()
    for line in out.splitlines():
        m = hunk_re.match(line)
        if not m:
            continue
        start = int(m.group(1))
        count = int(m.group(2)) if m.group(2) else 1
        for i in range(count):
            touched.add(start + i)
    if touched:
        changed_lines[f] = touched

# Per file, a function "owns" line L if it has the greatest start line <= L.
by_file = {}
for e in entries:
    by_file.setdefault(e["file"], []).append(e)
for lst in by_file.values():
    lst.sort(key=lambda e: e["line"])

def owner(f, line):
    found = None
    for e in by_file.get(f, []):
        if e["line"] <= line:
            found = e
        else:
            break
    return found

# Cobra command builders are CLI wiring, not gateable logic: a function whose
# body constructs a cobra.Command{...} literal is excluded from the gate.
def _is_cobra_builder(e):
    lst = by_file.get(e["file"], [])
    end = next((o["line"] for o in lst if o["line"] > e["line"]), None)
    try:
        src = open(e["file"], encoding="utf-8").read().splitlines()
    except OSError:
        return False
    body = "\n".join(src[e["line"]-1 : (end-1 if end else len(src))])
    return "cobra.Command{" in body

# True OS-integration: the function's whole point is exercising real
# syscalls/kernel state/process lifecycle, so mocking it away to hit coverage
# would defeat the test's purpose. Allowlisted by (file, function, line) so a
# rename or move forces a deliberate update here instead of silently keeping
# the exemption (or silently losing it).
#
# Keys use go-crap's dotted "Receiver.FuncName" form (e.g. "*daemon.wait"),
# not bare FuncName: go-crap's internal/merge/merge.go (Merge, ~line 127-129)
# builds `name = stat.Receiver + "." + stat.FuncName` before storing it as the
# entry's FuncName, and internal/report/json.go serializes that same field as
# the JSON "function" key (Receiver is emitted separately too, but "function"
# -- what this script actually reads -- is always the combined dotted form).
OS_INTEGRATION_EXEMPT = {
    ("internal/process/daemon.go", "*daemon.wait", 532),
    ("internal/procutil/procutil_linux.go", "platformCPUTime", 68),
    ("internal/monitor/health_monitor.go", "*HealthMonitor.isProcessAlive", 1017),
    ("internal/ownership/ownership.go", "Align", 83),
    ("cmd/system_update.go", "installUpdatedBinary", 406),
    ("internal/process/daemon.go", "StartStandaloneDaemon", 67),
    ("internal/process/daemon.go", "bootService", 136),
    ("internal/process/daemon.go", "newStandaloneDaemon", 355),
    ("internal/process/peercred_linux.go", "peerUID", 16),
    ("internal/process/peercred_darwin.go", "peerUID", 16),
    ("internal/process/peercred_other.go", "peerUID", 15),
    ("internal/manager/local_manager.go", "*LocalManager.pipeToLogFile", 578),
    ("internal/manager/local_manager.go", "*LocalManager.pipeToErrorLogFile", 624),
    ("cmd/daemon.go", "*systemdDaemonController.Stop", 253),
    ("internal/manager/sink_process.go", "*sinkProcess.runOnce", 155),
}

def _is_os_integration_exempt(e):
    return (e["file"], e["function"], e["line"]) in OS_INTEGRATION_EXEMPT

touched_funcs = {}
for f, lines in changed_lines.items():
    for L in lines:
        e = owner(f, L)
        if e:
            touched_funcs[(e["file"], e["function"], e["line"])] = e

if changed_lines and not touched_funcs:
    known = {e["file"] for e in entries}
    if not any(f in known for f in changed_lines):
        print(f"go-crap-gate: warning: {len(entries)} scanned function(s) but none in "
              f"the changed files {sorted(changed_lines)}; sample scanned paths: "
              f"{sorted(known)[:3]}", file=sys.stderr)

bad = [e for e in touched_funcs.values()
       if e["crap"] > threshold
       and not _is_cobra_builder(e)
       and not _is_os_integration_exempt(e)]
if bad:
    print(f"go-crap gate FAILED: {len(bad)} changed function(s) exceed CRAP {threshold:g}:")
    for e in sorted(bad, key=lambda x: -x["crap"]):
        print(f'  CRAP {e["crap"]:8.2f}  cov {e["coverage"]:5.1f}%  '
              f'{e["function"]}  ({e["file"]}:{e["line"]})')
    print("\nReduce complexity or add test coverage for these functions, or split them.")
    sys.exit(1)
print(f"go-crap gate OK: {len(touched_funcs)} changed function(s), none exceed CRAP {threshold:g}.")
PY
