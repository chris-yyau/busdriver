#!/usr/bin/env bash
# tests/test-pr-grind-skill-references.sh
#
# Claude Code puts skills/pr-grind/SKILL.md back after a compaction but cuts it near 60,000
# characters, so a longer page loses its tail: the bail rules, the envelope wrapper, Step 0 and the
# order to read completion.md before a merge. So the page has a size cap and the reasons and rare
# cases live in references/ (#1316). Pins the cap, that the page routes to each file, and that the
# rules next to the moved text stayed on the page.
# CEILING: a golden-grep over document text, not proof of what an agent does.
# shellcheck disable=SC2016  # literal Markdown searched for, not expansions
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PAGE="$ROOT/skills/pr-grind/SKILL.md"
REFS="$ROOT/skills/pr-grind/references"

pass=0; fail=0
check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS: $name"; pass=$((pass + 1)); else echo "FAIL: $name"; fail=$((fail + 1)); fi
}
has()   { grep -qF -- "$2" "$1" 2>/dev/null; }
lacks() { grep -nF -- "$2" "$1"; [ $? -eq 1 ]; }   # exactly 1 = no match; 2 = grep error
moved() { has "$REFS/$1" "$2" && ! has "$PAGE" "$2"; }

chars=$(python3 -I -c 'import sys; print(len(open(sys.argv[1], encoding="utf-8").read()))' "$PAGE")
check "page fits a compaction whole (at most 58000 characters, now ${chars:-?})" [ "${chars:-99999}" -le 58000 ]

for f in "$REFS"/*.md; do
  check "page names $(basename "$f")" has "$PAGE" "$(basename "$f")"
done
check "page gives the references' real path" has "$PAGE" '`${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/`'

# Each on-demand file is named with its trigger.
check "trigger: unusable worker output" \
  has "$PAGE" '**Read `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/unusable-worker-output.md` before you bail on a worker'
check "trigger: no usable status" has "$PAGE" 'there is no `RESULT_STATUS`, or its value is not `clean`, `needs_more` or `bail`'
check "trigger: missing required tag" \
  has "$PAGE" '`RESULT_COMMIT_SHA`, `RESULT_FIXES`, `RESULT_REMAINING`, `RESULT_REVIEWER_ACKS` or `RESULT_BOT_LEDGER` is missing'
check "trigger: legacy tags" has "$PAGE" 'or a legacy tag (`RESULT_VERDICT`, `RESULT_HEAD_SHA`, `RESULT_ROUND_ACKS`) appears'
check "trigger: skip file" \
  has "$PAGE" '**Read `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/skip-pr-grind.md` before you ask the user for this file and before you retry'
check "trigger: solo opt-in" has "$PAGE" 'references/solo-admin-opt-in.md`; read it when that file exists'

check "unusable-worker-output.md holds the alias order" moved unusable-worker-output.md '**Resolution order (matters):**'
check "unusable-worker-output.md holds the file fallback" moved unusable-worker-output.md 'The fallback fires on EITHER missing OR invalid `RESULT_STATUS`'
check "unusable-worker-output.md: the file of the same outcome replaces stdout whole (#1701)" \
  has "$REFS/unusable-worker-output.md" 'When its `RESULT_STATUS` is the one you are using and it holds all five of these tags and every additive tag stdout has, use that file'"'"'s whole tag set in place of stdout'"'"'s'
check "unusable-worker-output.md: a tag missing from both bails (#1701)" \
  has "$REFS/unusable-worker-output.md" 'Otherwise bail "subagent output unparseable" and name the tag; never fill in a default'
check "unusable-worker-output.md: a worker's own bail is kept (#1701)" \
  has "$REFS/unusable-worker-output.md" 'when `RESULT_STATUS` is `bail`, keep the worker'"'"'s bail and its reason'
check "page no longer skips the script on a wait-round (#1698)" lacks "$PAGE" 'skip commit-block'
check "skip-pr-grind.md holds the deferred consumption" moved skip-pr-grind.md '**Deferred consumption**'
check "skip-pr-grind.md holds the explicit-PR rule" moved skip-pr-grind.md '**Explicit-PR requirement when using the bypass**'
check "solo-admin-opt-in.md holds the snapshot conditions" moved solo-admin-opt-in.md '**Anti-self-bypass (snapshot-anchored, three conditions):**'
check "commit-block-contract.md holds the success envelopes" moved commit-block-contract.md '- Success (fix-round):'
check "dispatcher-loop-notes.md holds the reasons" moved dispatcher-loop-notes.md 'The thresholds are deliberate: 5 dismissals'

# A reference is opened with Read, which does not fill the variable in.
for f in commit-block-contract dispatcher-loop-notes skip-pr-grind solo-admin-opt-in unusable-worker-output; do
  check "$f.md has no unfilled plugin-root variable" lacks "$REFS/$f.md" '${CLAUDE_PLUGIN_ROOT}'
  # Read resolves a relative path in the session cwd, which can be the checkout under review.
  check "$f.md names no skill file by a relative path" \
    bash -c 'grep -nE -- "$1" "$2"; [ $? -eq 1 ]' _ '(^|[^[:alnum:]_./-])(\.\.?/)*(skills|references)/' "$REFS/$f.md"
done

# Rules whose explanation moved. The rule itself is needed in every round. Each is pinned with its
# operative clause, so match against the page with its line wraps (and their │ and # prefixes) joined.
FLAT="$(python3 -I -c 'import re, sys; print(re.sub(r"\n[ │#]*", " ", open(sys.argv[1], encoding="utf-8").read()))' "$PAGE")"
flat_has() { grep -qF -- "$1" <<<"$FLAT"; }
for rule in 'Never pipe this call; never count its lines yourself.' \
            'RESULT_STATUS=needs_more + no staged changes → Wait-round: invoke the same script. It commits nothing and refreshes the acks.' \
            'First set the other variables it reads: `RESULT_*` from this round'"'"'s worker tags, by quoted heredoc like `PR_BRANCH`.' \
            'Skip a bot whose WORKER_REVIEWER_ACKS value is `stale`: it acked after enumeration; the next round judges it.' \
            'Copy ALL THREE verbatim into the context block below. Do NOT re-resolve the head in a later block' \
            '**Evaluated on the WORKER'"'"'s values (ADR 0058 Decision 3), not the refreshed ones.**' \
            'If RESULT_STATUS=clean AND RESULT_REVIEWER_ACKS has `kody-ai=none` → BAIL judgment' \
            'For ledger entries whose login is NOT in RESULT_REVIEWER_ACKS, this invariant does not apply' \
            'the number of entries MUST equal 3; if it doesn'"'"'t, BAIL with reason "malformed bot ledger' \
            'Caps are INCLUSIVE — 5 dismissals and 3 spawned issues are the maximum ALLOWED (worker can use the full budget); the 6th dismissal / 4th spawn is what BAILs.' \
            'can set GH_HOST / GH_REPO and redirect these credentialed calls (#470), so the subshell PINS the host and CLEARS the repo override before any `gh` runs' \
            'Do NOT derive the repo from an ambient `gh repo view` — that call is itself routable by GH_REPO/GH_HOST; pass the dispatcher-resolved `<owner>/<repo>` PR metadata' \
            'Emit the SHA verbatim; the worker attributes a finding by blaming its LINE' \
            'RETAINED across wait-rounds (a wait-round'"'"'s `RESULT_COMMIT_SHA=none` must not reset it' \
            'without ever seeing RESULT_STATUS=clean → fail-CLOSED to BAIL, NOT to COMPLETION.' \
            'never create the skip file yourself' \
            'set `NO_WORKTREE=1` in every subsequent bash block, skip the worktree cleanup at COMPLETION and BAIL, and write `pr-grind-clean.local` to the current repo root' \
            '- Valid from 30s to under 3600s after the user'"'"'s `touch`. NEVER create or verify it yourself.' \
            '**Read `references/completion.md` in full before taking ANY merge-path action.**'; do
  check "page keeps: $rule" flat_has "$rule"
done

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
