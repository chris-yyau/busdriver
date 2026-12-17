#!/usr/bin/env bash
# tests/test-litmus-skill-references.sh
#
# skills/litmus/SKILL.md loads before every commit, so the rules only a refused cycle or a
# PR review needs live in references/ (#1316). Pins that the skill still routes to them,
# that they hold the rules, and that the text has not drifted back inline.
# CEILING: a golden-grep over document text, not proof of what an agent does.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/litmus/SKILL.md"
REFS="$ROOT/skills/litmus/references"

pass=0; fail=0
check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS: $name"; pass=$((pass + 1)); else echo "FAIL: $name"; fail=$((fail + 1)); fi
}
has()   { grep -qF -- "$2" "$1" 2>/dev/null; }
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
}

# Match the whole path, so another skill's references/ file is not looked up under litmus.
named=$(grep -oE '[[:alnum:]_./{}$-]*references/[a-z-]+\.md' "$SKILL" | sed 's#^.*skills/litmus/##; s#^\./##' | grep '^references/' | sort -u)
count=$(printf '%s\n' "$named" | grep -c .) || count=0
check "skill names at least three references" [ "$count" -ge 3 ]
for ref in $named; do check "$ref exists" test -f "$ROOT/skills/litmus/$ref"; done

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
