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
check "trigger: legacy tags" has "$PAGE" 'or a legacy tag (`RESULT_VERDICT`, `RESULT_HEAD_SHA`, `RESULT_ROUND_ACKS`) appears'
check "trigger: skip file" \
  has "$PAGE" '**Read `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/skip-pr-grind.md` before you ask the user for this file and before you retry'
check "trigger: solo opt-in" has "$PAGE" 'references/solo-admin-opt-in.md`; read it when that file exists'

check "unusable-worker-output.md holds the alias order" moved unusable-worker-output.md '**Resolution order (matters):**'
check "unusable-worker-output.md holds the file fallback" moved unusable-worker-output.md 'The fallback fires on EITHER missing OR invalid `RESULT_STATUS`'
check "skip-pr-grind.md holds the deferred consumption" moved skip-pr-grind.md '**Deferred consumption**'
check "skip-pr-grind.md holds the explicit-PR rule" moved skip-pr-grind.md '**Explicit-PR requirement when using the bypass**'
check "solo-admin-opt-in.md holds the snapshot conditions" moved solo-admin-opt-in.md '**Anti-self-bypass (snapshot-anchored, three conditions):**'
check "commit-block-contract.md holds the success envelopes" moved commit-block-contract.md '- Success (fix-round):'
check "dispatcher-loop-notes.md holds the reasons" moved dispatcher-loop-notes.md 'The thresholds are deliberate: 5 dismissals'

# A reference is opened with Read, which does not fill the variable in.
for f in commit-block-contract dispatcher-loop-notes skip-pr-grind solo-admin-opt-in unusable-worker-output; do
  check "$f.md has no unfilled plugin-root variable" lacks "$REFS/$f.md" '${CLAUDE_PLUGIN_ROOT}'
done

# Rules whose explanation moved. The rule itself is needed in every round.
for rule in 'Never pipe this call; never count its lines yourself.' \
            'Do NOT re-resolve the' \
            '**Evaluated on the WORKER' \
            'For ledger entries' \
            '**Defensive count check FIRST.**' \
            'Caps are INCLUSIVE' \
            'can set GH_HOST / GH_REPO and redirect these' \
            'Do NOT derive the repo' \
            'Emit the SHA verbatim' \
            'RETAINED across wait-rounds' \
            'fail-CLOSED to BAIL, NOT to' \
            'never create the skip file yourself' \
            'set `NO_WORKTREE=1` in every subsequent bash block' \
            '- Valid from 30s to under 3600s after the user' \
            'NEVER create or verify it yourself' \
            '**Read `references/completion.md` in full before taking ANY merge-path action.**'; do
  check "page keeps: $rule" has "$PAGE" "$rule"
done

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
