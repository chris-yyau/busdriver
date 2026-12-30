#!/usr/bin/env bash
# tests/test-litmus-skill-references.sh
#
# skills/litmus/SKILL.md loads before every commit and again after every compaction, so it is
# one page and the rest lives in references/ (#1316). Pins that the page still routes to them,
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
check "not-converging.md points at the PR history section" has "$REFS/not-converging.md" 'See `pr-review-mode.md` → "Cross-Run PR History".'
check "pr-review-mode.md has the PR history section" has "$REFS/pr-review-mode.md" '## Cross-Run PR History'
check "pr-review-mode.md holds the PR history limits" moved 'LITMUS_PR_HISTORY_MAX_AGE' "$REFS/pr-review-mode.md"

for doc in "$REFS"/*.md "$ROOT"/skills/blueprint-review/references/*.md; do
  # shellcheck disable=SC2016  # a literal backtick, not an expansion
  check "$(basename "$doc") names its siblings without references/" lacks "$doc" '`(references/[a-z-]+|SKILL)\.md`'
done

# A bare name resolves against the reviewed repo, not the plugin.
for doc in "$SKILL" "$ROOT/skills/blueprint-review/SKILL.md"; do
  check "$(basename "$(dirname "$doc")") page names references by plugin-root path" \
    lacks "$doc" '`(references/)?[a-z-]+\.md`|([Rr]ead|[Ss]ee) (references/)?[a-z-]+\.md'
done
check "skill keeps: an inactive loop's exit 0 is not a PASS" \
  has "$SKILL" '`Review loop is not active` also exits 0, but nothing was reviewed'
check "skill stages the whole change before a manual review" \
  has "$SKILL" 'Stage the whole change first: a commit review sees only the index.'
check "skill names the configured state dir for the state file" \
  has "$SKILL" 'That file is `<state-dir>/litmus-state.md` under the repository root'
check "skill reads terminal_status before a fix round" \
  has "$SKILL" 'any value but `review_findings` → no fix round'
check "skill checks why an inactive loop stopped before a new init" \
  has "$SKILL" 'if the state file has a `terminal_status`, Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/not-converging.md`'

check "not-converging.md says how to confirm a rescue over an inactive loop" \
  has "$REFS/not-converging.md" 'run a plain init once, then make that one confirming run'
check "not-converging.md makes no confirming run when no attempt is left" \
  has "$REFS/not-converging.md" 'After `max_iterations` with a `cycle_id` in the state file, skip this step'

# #1473: the skill said both "600000 ms is a hard cap" and "there is no cap" (#864).
for doc in "$SKILL" "$REFS"/*.md; do
  check "$(basename "$doc") claims no 10-minute cap" \
    lacks "$doc" 'harness caps?([^a-z]|$)|CAPS .?timeout|(Bash|10-minute) cap|(^|[^a-z])(past|exceeds|fit|inside|under|at) the cap|clamped (to|,)|clamped, not|silently clamped|killed at 10 min|cannot fit in 10 min|has no effect\.'
done
check "long-reviews.md states the real limit once" [ "$(grep -oF '3600000 ms' "$REFS/long-reviews.md" | wc -l)" -eq 1 ]
check "long-reviews.md says there is no 10-minute wall" moved 'There is no fixed 10-minute wall (#864)' "$REFS/long-reviews.md"
check "skill keeps: never proceed during a review" has "$SKILL" 'NEVER PROCEED WHILE THE REVIEW IS RUNNING'
check "never background at any budget" moved 'Backgrounding remains forbidden regardless of budget' "$REFS/long-reviews.md"
check "nothing holds the gate past the call" moved 'no verified way to hold the gate across a pass that outlives its call' "$REFS/long-reviews.md"
check "skill keeps: verify the mode before a PR review" has "$SKILL" 'check first that the state file shows `review_mode: "pr"`'
check "skill keeps: a refused init stops the review" has "$SKILL" 'If init refuses, do not run the review'
check "skill keeps: no background task" has "$SKILL" 'with no background task, poll or `Monitor`'
check "large-diffs.md holds the split steps" moved '**What to do on exit code 2' "$REFS/large-diffs.md"
check "not-converging.md holds the one-rescue cap" moved '**Hard cap: one rescue dispatch per litmus session.**' "$REFS/not-converging.md"
check "builtin-fallback.md holds the exit-3 steps" moved '## Builtin Fallback (Exit Code 3)' "$REFS/builtin-fallback.md"
check "configuration.md holds the variables" moved '`LITMUS_CODEX_RETRIES=3`' "$REFS/configuration.md"
check "background.md holds the violation recovery" moved '## Violation Recovery' "$REFS/background.md"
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

# The harness puts this file back after every compaction, for the rest of the session.
check "skill stays one page (at most 12000 bytes)" [ "$(wc -c < "$SKILL")" -le 12000 ]

# The table is the only way to a reference: each file has one row, and each row a file. A row
# spells the plugin-root path, because a relative one does not resolve in the reviewed repo.
# shellcheck disable=SC2016  # literal strings searched for, not expansions
routed=$(sed -n 's#^| .* | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/\([a-z-]*\.md\)` |$#\1#p' "$SKILL" | sort)
check "the table routes to every reference, and only to those" [ "$routed" = "$(cd "$REFS" && ls)" ]
check "the skill gives the real plugin root for the references" \
  has "$SKILL" 'Put this path in its place: `${CLAUDE_PLUGIN_ROOT}`'

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
