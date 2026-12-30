#!/usr/bin/env bash
# tests/test-blueprint-review-skill-references.sh
#
# skills/blueprint-review/SKILL.md loads for every design review and again after every
# compaction, so it is one page and the rest lives in references/ (#1316). Pins that the page
# keeps the rules that stop a false PASS, routes to every reference, and has not grown back.
# CEILING: a golden-grep over document text, not proof of what an agent does.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/blueprint-review/SKILL.md"
REFS="$ROOT/skills/blueprint-review/references"

pass=0; fail=0
check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS: $name"; pass=$((pass + 1)); else echo "FAIL: $name"; fail=$((fail + 1)); fi
}
has()   { grep -qF -- "$2" "$1" 2>/dev/null; }
moved() { has "$2" "$1" && ! has "$SKILL" "$1"; }  # moved <phrase> <reference>

check "skill stays one page (at most 8000 bytes)" [ "$(wc -c < "$SKILL")" -le 8000 ]
# shellcheck disable=SC2016  # literal strings searched for, not expansions
{
routed=$(sed -n 's#^| .* | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/\([a-z-]*\.md\)` |$#\1#p' "$SKILL" | sort)
check "the table routes to every reference, and only to those" [ "$routed" = "$(cd "$REFS" && ls)" ]
check "the skill gives the real plugin root for the references" \
  has "$SKILL" 'Put this path in its place: `${CLAUDE_PLUGIN_ROOT}`'

for phrase in 'YOU MUST WAIT FOR ALL THREE REVIEWERS BEFORE MARKING PASS.' \
              'the session that authored the plan must NOT write claude.json itself' \
              'When the loop pauses, Read `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/arbiter-dispatch.md`' \
              '`awaiting_claude_validation`: exit 2, or exit 1 with `--auto`' \
              'never add conversation context to the dispatch prompt' \
              'Never background it by choice.' \
              "| The arbiter's verdict has a HIGH or MEDIUM finding" \
              '| `parked_no_progress`, `degraded_coverage` | **NOT a pass.**' \
              '| `status: passed`, and the loop exits 0 | PASS.' \
              'Run this and every loop call from the repository root' \
              'init-design-review.sh --continue <design_file>' \
              'A ceiling stop also needs `--max-iterations N`' \
              'Only the user creates `.claude/skip-design-review.local`'; do
  check "skill keeps: $phrase" has "$SKILL" "$phrase"
done

check "arbiter-dispatch.md holds the dispatch template" \
  moved '> You are the design-review arbiter.' "$REFS/arbiter-dispatch.md"
check "arbiter-dispatch.md holds the stop on a failed dispatch" \
  moved '**STOP and report to the user**' "$REFS/arbiter-dispatch.md"
check "convergence.md holds the parking rules" moved '**Parking is NOT approval (#656).**' "$REFS/convergence.md"
check "skip-file-protocol.md holds the hard rules" \
  moved '**NEVER create the skip file yourself**' "$REFS/skip-file-protocol.md"
}

# Every other gate sends its reader to the one protocol file, never back to this page. The path
# names the plugin root, because a relative one does not resolve in the reviewed repo.
# shellcheck disable=SC2016  # literal string searched for, not an expansion
for doc in agents/pr-grinder.md skills/pr-grind/SKILL.md skills/litmus/SKILL.md \
           skills/litmus/references/pr-review-mode.md skills/orchestrator/references/gate-recovery.md; do
  check "$doc points at the skip-file protocol" \
    has "$ROOT/$doc" '${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/skip-file-protocol.md'
done

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
