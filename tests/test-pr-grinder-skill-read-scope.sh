#!/usr/bin/env bash
# tests/test-pr-grinder-skill-read-scope.sh
#
# The pr-grinder worker contract is self-contained for Steps 1-6.5. It used to
# open with a MANDATORY wholesale `Read skills/pr-grind/SKILL.md`, ordered on
# the claim that "the full Step 1-6 protocol" lived there. It does not — that
# protocol is inline in agents/pr-grinder.md, and SKILL.md is dispatcher
# control flow. The order cost ~25k tokens of the worker's context budget on every
# dispatched round (4-5 rounds is a normal grind) and returned nothing the worker lacked.
#
# This test pins BOTH halves of that, because prose alone would survive
# exactly until the next edit that "helpfully" restores the read:
#   (1) the contract does not order a wholesale read, and
#   (2) the premise still holds — SKILL.md really has no worker step protocol.
# Assertion (2) is the load-bearing one: if someone moves worker steps back
# into SKILL.md, the worker would once again need it, and this test fails
# rather than letting the contract silently go stale in the other direction.
#
# CEILING (named honestly): this is a golden-grep over document text. It proves
# what the contract SAYS, not what a dispatched worker DOES. A worker that
# reads SKILL.md unprompted is not caught here.

set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKER="$SCRIPT_DIR/agents/pr-grinder.md"
SKILL="$SCRIPT_DIR/skills/pr-grind/SKILL.md"

passed=0; failed=0
ok()   { echo "OK:   $1"; passed=$((passed + 1)); }
fail() { echo "FAIL: $1"; failed=$((failed + 1)); }

for _f in "$WORKER" "$SKILL"; do
  [[ -f "$_f" ]] || { fail "missing $_f"; echo "Results: $passed passed, $failed failed"; exit 1; }
done

# (1) No wholesale read order. Matching only `Read` + path would miss a
# paraphrase ("read the whole file at .../SKILL.md"); matching the word
# anywhere on the line false-positives on long lines that say "read budget
# pressure" or "Edit/Read/Write tool calls" and only cite the path at the end.
# So: anchor the verb to the path — look for a read verb in a 60-character
# window on EITHER side of the path mention (a wholesale-read order can be
# phrased before the path, "Read .../SKILL.md", or after it, ".../SKILL.md —
# read it fully"; checking only the PRECEDING window misses the latter), after
# dropping lines whose whole point is to scope or forbid the read. Legitimate
# cross-references ("see .../SKILL.md Safety Rails for the rationale") carry
# no read verb in either window and correctly stay unflagged.
UNSCOPED=$(awk '
  index($0, "skills/pr-grind/SKILL.md") == 0 { next }
  /named section|[Dd]o NOT read|wholesale "for context"/ { next }
  {
    idx = index($0, "skills/pr-grind/SKILL.md")
    pathlen = length("skills/pr-grind/SKILL.md")
    pre = substr($0, 1, idx - 1)
    if (length(pre) > 60) pre = substr(pre, length(pre) - 59)
    post = substr($0, idx + pathlen)
    if (length(post) > 60) post = substr(post, 1, 60)
    if (tolower(pre) ~ /read/ || tolower(post) ~ /read/) printf "%d: %s\n", NR, substr($0, 1, 150)
  }' "$WORKER")
if [[ -n "$UNSCOPED" ]]; then
  fail "worker contract carries an unscoped read of SKILL.md (~25k tokens/round of dispatcher control flow):"
  echo "$UNSCOPED" | sed 's/^/        /' | cut -c1-160
else
  ok "no unscoped read of skills/pr-grind/SKILL.md in the worker contract"
fi

# (1b) Companion guard for (1): the UNSCOPED check above passes vacuously if
# the literal path is ever renamed or reworded in the worker — every line
# would fail the `index(...) == 0` prefilter, UNSCOPED stays empty, and (1)
# reports OK without having checked anything. Assert the literal is still
# referenced at all, so a path rename can't silently disable half the guard.
if grep -q "skills/pr-grind/SKILL.md" "$WORKER"; then
  ok "worker contract still references the skills/pr-grind/SKILL.md literal (assertion 1's prefilter has something to check)"
else
  fail "worker contract no longer references 'skills/pr-grind/SKILL.md' at all — assertion 1 passed vacuously; update the literal in this test if the path was intentionally renamed"
fi

# (2) No bail/anti-pattern row punishing a read that is no longer ordered —
# a guard that cannot fire certifies a check it never runs.
if grep -qi 'Skipped.*mandatory Read of SKILL\.md\|skipped pre-flight Read' "$WORKER"; then
  fail "worker contract still bails on skipping a Read it no longer orders (guard cannot fire)"
else
  ok "no unfirable 'skipped the mandatory Read' bail trigger"
fi

# (3) The premise: SKILL.md carries no worker step protocol. Step 0 is the
# DISPATCHER's ephemeral-worktree creation and is expected to stay.
STRAY_STEPS=$(grep -cE '^#+ +Step [1-6]' "$SKILL" || true)
if [[ "$STRAY_STEPS" -eq 0 ]]; then
  ok "SKILL.md declares no worker Step 1-6 headings (premise holds)"
else
  fail "SKILL.md now declares $STRAY_STEPS worker Step 1-6 heading(s) — the worker may need it again; re-check the contract"
fi

if grep -q 'Phase 2\.5' "$SKILL"; then
  fail "SKILL.md contains a Phase 2.5 check-verification block — worker protocol has drifted back in"
else
  ok "SKILL.md contains no Phase 2.5 block (premise holds)"
fi

# (4) The worker still has a reachable path to the gate-block protocol, which
# is the one thing the dropped read could plausibly have supplied. The worker
# does Write/Edit, so the design-review gate and the freeze guard can fire on
# IT (careful-guard is Bash-only and cannot). Require the
# ${CLAUDE_PLUGIN_ROOT}-qualified form specifically — a bare
# 'skip-file-protocol.md' match would pass vacuously even if the worker
# reverted to an unqualified relative path, which only resolves when the
# targeted repo IS busdriver itself (see agents/pr-grinder.md's own note on
# why both on-demand reads must resolve against the plugin install root).
# shellcheck disable=SC2016  # the literal string ${CLAUDE_PLUGIN_ROOT} is the
# thing being searched for in the worker contract — expanding it here would
# search for this test process's own plugin root and never match.
if grep -qF '**NEVER create the skip file yourself**' "$SCRIPT_DIR/skills/blueprint-review/references/skip-file-protocol.md" \
   && grep -q '\${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/skip-file-protocol\.md' "$WORKER"; then
  ok "worker retains an on-demand, plugin-root-qualified pointer to the canonical skip-file protocol"
else
  fail "worker has no \${CLAUDE_PLUGIN_ROOT}-qualified route to the gate-block/skip-file protocol — dropped read left a real gap, or the path regressed to an unqualified relative form"
fi

# (5) Never create a skip file: this must survive any rewrite of Step 0.
if grep -qi 'never create a skip file' "$WORKER"; then
  ok "worker contract retains the never-self-create-a-skip-file rule"
else
  fail "worker contract lost the never-self-create-a-skip-file rule"
fi

# (6) The dismissal commands live in a reference that about one round in five needs (#1316).
# The worker must be told to read it before dismissing, keep the injection rule in its own
# contract, and fail closed when the file cannot be read. The reference must hold both blocks.
DISMISS="$SCRIPT_DIR/skills/pr-grind/references/out-of-scope-dismissals.md"
# shellcheck disable=SC2016  # literal strings searched for, not expansions
if grep -qF 'Before your first dismissal this round, Read `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/out-of-scope-dismissals.md`' "$WORKER" \
   && grep -qF 'NEVER paste finding text into a command' "$WORKER" \
   && grep -qF 'If you cannot read that file, do not dismiss' "$WORKER" \
   && ! grep -qF 'resolveReviewThread(input:' "$WORKER"; then
  ok "worker is sent to the dismissal reference, keeps the injection rule, and does not inline the commands"
else
  fail "worker must point at references/out-of-scope-dismissals.md, keep the injection rule, and not inline the commands"
fi
if [[ "$(grep -cF 'resolveReviewThread(input:' "$DISMISS" 2>/dev/null)" == 2 ]] \
   && [[ "$(grep -cF 'addPullRequestReviewThreadReply(input:' "$DISMISS" 2>/dev/null)" == 2 ]] \
   && grep -qF 'Safe interpolation (READ FIRST' "$DISMISS" && grep -qF -- '--body-file -' "$DISMISS"; then
  ok "the dismissal reference holds the spawn and audit-only blocks and the interpolation rule"
else
  fail "references/out-of-scope-dismissals.md is missing a dismissal block or the interpolation rule"
fi

# Run the spawn block against a stub gh that, like the real one, has no --json on
# "issue create" and prints the issue URL. The block must end with the bare number.
# shellcheck disable=SC2016  # expanded by the inner bash, not here
spawned=$(PR_NUMBER=1 finding='{"threadId":"T","body":"b","permalink":"p","summary":"s"}' bash -c '
  gh() {
    [ "$1 $2" = "issue create" ] || return 0
    case " $* " in *" --json "*) echo "unknown flag: --json" >&2; return 1 ;; esac
    cat >/dev/null; echo "https://github.com/o/r/issues/42"
  }
  SPAWNED_ISSUES=()
  eval "$1"
  echo "$ISSUE_NUMBER/${SPAWNED_ISSUES[*]}"
' _ "$(awk '/^```bash$/ {on=1; next} /^```$/ {if (on) exit} on' "$DISMISS")" 2>/dev/null) || spawned=""
if [[ "$spawned" == "42/42" ]]; then
  ok "the spawn block records the issue number from the URL gh prints"
else
  fail "the spawn block did not record the issue number (got '$spawned')"
fi

# (7) Step 6 forbids the worker to commit or push, so no other line may say it did (#1465).
PUSH_CLAIMS=$(grep -niE 'you (have )?(just )?(pushed|committed)|your push|fixes, commits and pushes|local commitlint check|skip the commit|any commit( or |/)push|pre-push HEAD' "$WORKER" | cut -c1-160)
# shellcheck disable=SC2016  # literal strings searched for, not expansions
if [[ -z "$PUSH_CLAIMS" ]] \
   && grep -qF 'Do NOT call `git commit`' "$WORKER" && grep -qF 'Do NOT call `git push`' "$WORKER" \
   && grep -qF 'The dispatcher owns commit, push, litmus' "$WORKER"; then
  ok "no line says the worker commits or pushes, and Step 6 still forbids it"
else
  fail "worker contract says the worker commits or pushes, or Step 6 lost the rule:"
  printf '        %s\n' "$PUSH_CLAIMS"
fi

# (8) The dispatcher bails on staged changes with an empty RESULT_FIXES, so the worker must also
# report edits a stalled attempt left staged (#558).
# shellcheck disable=SC2016  # literal strings searched for, not expansions
if grep -q '^RESULT_FIXES: <.*including any already staged when the round began' "$WORKER" \
   && grep -qF 'populate `RESULT_FIXES` with every staged change' "$WORKER" \
   && grep -qF 'a fix is staged and named in `RESULT_FIXES`' "$WORKER"; then
  ok "RESULT_FIXES covers changes that were staged before the round began"
else
  fail "RESULT_FIXES does not cover changes that were staged before the round began"
fi

echo "Results: $passed passed, $failed failed"
[[ "$failed" -eq 0 ]]
