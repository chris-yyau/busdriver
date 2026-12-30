#!/usr/bin/env bash
# tests/test-reflect-skill.sh
#
# /reflect saved lessons only to ~/.claude/notes/, which nothing loads into a session, while
# calling them "always loaded". Pins that lessons now go to a file Claude Code does load, and
# that rules/install.sh, which replaces rules/common/, does not delete that file.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/reflect/SKILL.md"
pass=0; fail=0
check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS: $name"; pass=$((pass + 1)); else echo "FAIL: $name"; fail=$((fail + 1)); fi
}
has() { grep -qF -- "$2" "$1"; }
no_false_claim() { grep -nE 'notes/ \(high trust, always loaded\)|These are high-trust, always-loaded' "$SKILL"; [ $? -eq 1 ]; }

# The path as the skill names it, so moving it back under common/ fails the install check.
# shellcheck disable=SC2016  # literal backticks to match, not to expand
row_path="$(grep -oE 'Rows go in `~/[^`]+`' "$SKILL" | sed -E 's/.*`~\/([^`]+)`/\1/')"
# shellcheck disable=SC2329  # called through check
survives_install() {
  local home rc
  [ -n "$row_path" ] || return 1
  home="$(mktemp -d)" || return 1
  if ! { mkdir -p "$home/$(dirname "$row_path")" "$home/.claude/rules/common" \
      && echo row > "$home/$row_path" && echo old > "$home/.claude/rules/common/stale.md"; }; then
    echo "fixture setup failed"; rm -rf "$home"; return 1
  fi
  # stale.md must be gone, or the install did nothing and the check proves nothing
  HOME="$home" bash "$ROOT/rules/install.sh" >/dev/null 2>&1 \
    && [ "$(cat "$home/$row_path" 2>/dev/null)" = row ] && [ ! -e "$home/.claude/rules/common/stale.md" ]; rc=$?
  rm -rf "$home"
  return "$rc"
}

# shellcheck disable=SC2016  # literal strings searched for, not expansions
{
check "skill does not call notes always loaded" no_false_claim
check "skill says nothing loads the notes" has "$SKILL" 'Nothing loads `~/.claude/notes/` into a session'
check "skill proposes a mechanism for a detectable mistake" has "$SKILL" 'If the mistake can be detected, also propose a mechanism'
check "skill posts nothing before approval" has "$SKILL" 'Post nothing before the user approves it'
check "skill drafts every issue as if public" has "$SKILL" 'Write every draft as if the repository were public'
check "a missing NOTES.md skips only the index check" has "$SKILL" 'skip only this index check'
check "a similar note is not overwritten before approval" has "$SKILL" 'Change no file in this step'
check "saving again reuses the similar lesson's note" has "$SKILL" 'one note per lesson, in the file of the similar lesson when that file exists'
check "saving again leaves one pointer" has "$SKILL" 'has exactly one current pointer to that note'
check "refine-notes leaves a note alone while its row is kept" has "$ROOT/commands/refine-notes.md" 'in every phase, do not archive the note or change the row'
check "a row names its note" has "$SKILL" '| Rule | When | Enforced by | Note |'
check "the row template fills the Note column" has "$SKILL" '| [filename of its incident record, below] |'
check "rows live under ~/.claude/rules" test "${row_path#.claude/rules/}" != "$row_path"
check "rows survive rules/install.sh" survives_install
}

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
