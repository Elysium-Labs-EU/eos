#!/usr/bin/env bash
# Runs the real scripts/check-adr-ids.sh against scratch directories.
#   A) unique ids: PASS
#   B) a new duplicate id: FAIL, and names both files
#   C) old sequential and new datetimestamp ids together: PASS
#   G) a name that is not <id>-<slug>.md: FAIL
#   H) a name without a numeric id: FAIL
#   D) the real docs/adr: PASS
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"
GATE="scripts/check-adr-ids.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

run_case() {
  local label="$1" expect="$2" dir="$3" out status=0
  out="$(ADR_DIR="$dir" bash "$GATE" 2>&1)" || status=$?
  if { [ "$expect" = pass ] && [ "$status" -eq 0 ]; } || { [ "$expect" = fail ] && [ "$status" -ne 0 ]; }; then
    echo "ok   $label"
  else
    echo "FAIL $label (expected $expect, exit $status)" >&2
    echo "$out" >&2
    fail=1
  fi
  LAST_OUT="$out"
}

mkdir "$tmp/a" && touch "$tmp/a/1111111111-one.md" "$tmp/a/1111111112-two.md"
run_case "A unique ids" pass "$tmp/a"

mkdir "$tmp/b" && touch "$tmp/b/1111111111-one.md" "$tmp/b/1111111111-two.md"
run_case "B duplicate id" fail "$tmp/b"
case "$LAST_OUT" in
  *one.md*two.md*) ;;
  *) echo "FAIL B output does not name both files" >&2; fail=1 ;;
esac

mkdir "$tmp/c" && touch "$tmp/c/0009-old.md" "$tmp/c/2612261120-new.md"
run_case "C sequential and datetimestamp ids together" pass "$tmp/c"

mkdir "$tmp/g" && touch "$tmp/g/2612261120.md"
run_case "G name without id-slug form" fail "$tmp/g"

mkdir "$tmp/h" && touch "$tmp/h/notes-on-adrs.md"
run_case "H name without numeric id" fail "$tmp/h"

run_case "D real docs/adr" pass "docs/adr"

exit "$fail"
