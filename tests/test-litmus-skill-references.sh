#!/usr/bin/env bash
# tests/test-litmus-skill-references.sh
#
# skills/litmus/SKILL.md loads before every commit, so the rules only a refused cycle or a
# PR review needs live in references/ (#1316). Pins that the skill still routes to them,
# that they hold the rules, and that the text has not drifted back inline. Also pins one
# answer on the Bash timeout: raise it, never background the review (#1473).
# CEILING: a golden-grep over document text, not proof of what an agent does.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/litmus/SKILL.md"
RL="$ROOT/skills/litmus/scripts/run-review-loop.sh"
REFS="$ROOT/skills/litmus/references"

pass=0; fail=0
check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS: $name"; pass=$((pass + 1)); else echo "FAIL: $name"; fail=$((fail + 1)); fi
}
has()   { grep -qF -- "$2" "$1" 2>/dev/null; }
lacks() { grep -nE -- "$2" "$1"; [ $? -eq 1 ]; }  # exactly 1 = no match; 2 = grep error
moved() { has "$2" "$1" && ! has "$SKILL" "$1"; }  # moved <phrase> <reference>

# shellcheck disable=SC2016  # literal strings searched for, not expansions
{
check "skill sends a refused cycle to the ledger reference" \
  has "$SKILL" 'Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/cycle-ledger.md`'
check "skill stops when the ledger reference cannot be read" \
  has "$SKILL" 'If you cannot read that file, stop and report the refusal.'
check "skill keeps the settled-FAIL rule inline" \
  has "$SKILL" 'A settled FAIL changes mode with a plain init, without `--force`'
check "skill keeps the owed-completion rule inline" has "$SKILL" 'Budget spent, completion owed (#1259)'

for phrase in 'A SETTLED FAIL changes mode without `--force` (#847).' \
              'A lead PASS is not a completed PR review.' \
              'With no state file, init finds an unresolved cycle' \
              'A retirement binds the FAIL it retires on' \
              'remove that state, the ledger needs no repair'; do
  check "cycle-ledger.md holds: $phrase" moved "$phrase" "$REFS/cycle-ledger.md"
done
check "skill points at the PR history section" has "$SKILL" 'See `references/pr-review-mode.md` → "Cross-Run PR History".'
check "pr-review-mode.md has the PR history section" has "$REFS/pr-review-mode.md" '## Cross-Run PR History'
check "pr-review-mode.md holds the PR history limits" moved 'LITMUS_PR_HISTORY_MAX_AGE' "$REFS/pr-review-mode.md"

# #1473: the skill said both "600000 ms is a hard cap" and "there is no cap" (#864).
for doc in "$SKILL" "$REFS/troubleshooting.md"; do
  check "$(basename "$doc") claims no 10-minute cap" \
    lacks "$doc" 'harness caps?([^a-z]|$)|CAPS .?timeout|(Bash|10-minute) cap|(^|[^a-z])(past|exceeds|fit|inside|under|at) the cap|clamped (to|,)|clamped, not|silently clamped|killed at 10 min|cannot fit in 10 min|has no effect\.'
done
check "skill states the real limit once" [ "$(grep -oF '3600000 ms' "$SKILL" | wc -l)" -eq 1 ]
check "skill says there is no 10-minute wall" has "$SKILL" 'There is no fixed 10-minute wall (#864)'
check "skill keeps: never proceed during a review" has "$SKILL" 'NEVER PROCEED WHILE THE REVIEW IS RUNNING'
check "skill keeps: never background at any budget" has "$SKILL" 'Backgrounding remains forbidden regardless of budget'
check "skill keeps: nothing holds the gate past the call" has "$SKILL" 'no verified way to hold the gate across a pass that outlives its call'
check "a timeout raises the budget before splitting" has "$SKILL" 'split into smaller commits only if that still times out'
# #1486: the messages the script prints must give the same answer.
check "script never advises a detached pass or a split first" \
  lacks "$RL" 'run the pass detached|Try splitting into smaller|Consider splitting into smaller'
check "script claims no 600s cap over its default budget" \
  lacks "$RL" '(is|now) (under|UNDER) the (600s )?harness'
check "script's exit-124 message raises the budget first" \
  has "$RL" 'echo "   Raise LITMUS_TIMEOUT and the call'
check "script's split plan is offered only as the fallback" \
  has "$RL" 'A suggested split for that case:'
}

# Run the real exit-124 branch: the split plan reads the staged index, which in PR mode is
# not the reviewed diff, so only commit mode may print it.
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
# The stub fails: under `set -e` that must not cost the terminal status or the exit code.
echo 'echo SPLIT-PLAN; exit 1' > "$TMP/suggest-split.sh"
{ echo 'write_terminal_status() { echo "STATUS=$1"; }; if false; then :'
  awk '/^elif \[ "\$REVIEW_EXIT" -eq 124 \]/ { on=1; print; next } on && /^elif / { exit } on' "$RL"
  echo 'fi'; } > "$TMP/branch.sh"
run124() { _MERGING="${2:-}" REVIEW_MODE="$1" REVIEW_EXIT=124 RESOLVED_CLI=codex REVIEW_TIMEOUT=540 SCRIPT_DIR="$TMP" /bin/bash -eu "$TMP/branch.sh" > "$TMP/$1.out" 2>&1; }
run124 commit; check "exit-124 branch exits 124 in commit mode" [ "$?" -eq 124 ]
check "commit mode prints the split plan" has "$TMP/commit.out" 'SPLIT-PLAN'
cp "$TMP/commit.out" "$TMP/plain.out"; run124 commit 1; check "a merge is told it cannot be split" has "$TMP/commit.out" 'A merge cannot be split.'
check "a merge gets no split advice" lacks "$TMP/commit.out" 'SPLIT-PLAN|Split the change'
cp "$TMP/plain.out" "$TMP/commit.out"
check "a failing split plan keeps the terminal status" has "$TMP/commit.out" 'STATUS=infra_failure'
run124 pr; check "exit-124 branch exits 124 in PR mode" [ "$?" -eq 124 ]
check "PR mode still advises the larger budget" has "$TMP/pr.out" 'Raise LITMUS_TIMEOUT'
check "PR mode prints no staged-index split plan" lacks "$TMP/pr.out" 'SPLIT-PLAN|suggested split'

# Match the whole path, so another skill's references/ file is not looked up under litmus.
named=$(grep -oE '[[:alnum:]_./{}$-]*references/[a-z-]+\.md' "$SKILL" | sed 's#^.*skills/litmus/##; s#^\./##' | grep '^references/' | sort -u)
count=$(printf '%s\n' "$named" | grep -c .) || count=0
check "skill names at least three references" [ "$count" -ge 3 ]
for ref in $named; do check "$ref exists" test -f "$ROOT/skills/litmus/$ref"; done

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
