#!/usr/bin/env bash
# #1363 -- Completion sent the dispatcher back into the loop whenever the ack re-query or
# the clean-marker writer refused a head the loop had called clean. A clean round spends
# neither budget, so nothing ended the cycle. The published text must allow one re-entry per
# reviewed head and then BAIL env, at BOTH places that re-enter. Static: the dispatcher
# follows this text, there is no script to run.
# shellcheck disable=SC2016  # the backticks are Markdown, matched literally
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
C="$ROOT/skills/pr-grind/references/completion.md"
S="$ROOT/skills/pr-grind/SKILL.md"
PASS=0
FAIL=0

has() {   # has <label> <text> <fixed string>
    if [[ "$2" == *"$3"* ]]; then PASS=$((PASS + 1)); echo "  ok    $1"
    else FAIL=$((FAIL + 1)); echo "  FAIL  $1 :: lacks [$3]"; fi
}
lacks() {
    if [[ -n "$2" && "$2" != *"$3"* ]]; then PASS=$((PASS + 1)); echo "  ok    $1"
    else FAIL=$((FAIL + 1)); echo "  FAIL  $1 :: empty, or has [$3]"; fi
}

# The rule: its heading line up to the next bold paragraph.
CAP=$(awk '/^\*\*Re-entry cap \(#1363\)\.\*\*/{on=1; print; next} on && /^\*\*/{exit} on' "$C")
FIRST=$(grep -F -- '- **That SHA is not in `COMPLETION_REENTRY_HEADS` and the loop can still dispatch**' <<<"$CAP")
SECOND=$(grep -F -- '- **Otherwise** (the SHA is already in `COMPLETION_REENTRY_HEADS`, or a budget is spent' <<<"$CAP")
REQUERY=$(grep -F 'The re-query lives in `scripts/completion-ack-requery.sh`' "$C")
WRITER=$(grep -F '| 1 `acks` or `head` |' "$C")

echo "=== the rule ==="
has "one allowance is shared by both call sites" "$CAP" "share ONE re-entry per reviewed head"
has "it is keyed on the head the round ran at" "$CAP" 'full 40-char `GRIND_HEAD_SHA`'
has "it applies only after a successful withdrawal" "$CAP" "marker withdrawal has exited 0"
has "the first refusal records the head" "$FIRST" 'add the SHA to `COMPLETION_REENTRY_HEADS`, then re-run the loop'
has "a re-entry needs both budgets" "$FIRST" '(`fix_round < MAX_FIX` and `wait_round < MAX_WAIT`)'
has "the second refusal dispatches nothing" "$SECOND" "do NOT dispatch another round"
has "a spent budget is one of the two limits" "$SECOND" "or a budget is spent): do NOT dispatch another round"
has "the second refusal bails env" "$SECOND" 'BAIL with `RESULT_BAIL_CATEGORY=env`'
has "the second refusal quotes its reason" "$SECOND" "quote the refusal verbatim"
has "another head in between (A, B, A) buys nothing" "$CAP" "no later round removes an entry"

echo "=== both places that re-enter use it ==="
has "ack re-query" "$REQUERY" "then apply the **Re-entry cap**"
has "marker writer" "$WRITER" "then apply the **Re-entry cap**"
lacks "ack re-query has no uncapped re-entry" "$REQUERY" "re-run the loop"
lacks "marker writer has no uncapped re-entry" "$WRITER" "re-run the loop"
N=$(grep -cF "re-run the loop" "$C")
has "the rule is the only text that re-runs the loop" "count=$N." "count=1."

echo "=== SKILL.md carries the state ==="
INIT=$(awk '/Initialize: PRIOR_COMMIT_SHA=none/{on=1} /^LOOP /{exit} on' "$S")
has "START initializes it" "$INIT" "COMPLETION_REENTRY_HEADS=[]"
BAILS=$(awk '/^- \*\*Bail triggers:\*\*/{on=1; next} on && /^- /{exit} on' "$S")
has "the bail triggers list it" "$BAILS" "Completion refused the same reviewed head twice"

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
