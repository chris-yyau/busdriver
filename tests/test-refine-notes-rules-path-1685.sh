#!/usr/bin/env bash
# tests/test-refine-notes-rules-path-1685.sh
#
# /refine-notes wrote distilled rules to ~/.claude/rules/common/, which rules/install.sh
# replaces, so the next install deleted them. Writes a rule where the command says to, runs
# the installer in a temporary home, and expects the rule to still be there.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CMD="$ROOT/commands/refine-notes.md"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (expected '$2', got '$3')"; fail=1; fi; }

# The directory as Phase 4 step 1 names it, so moving it back under common/ fails below.
# shellcheck disable=SC2016  # literal backticks to match, not to expand
dir="$(sed -nE 's/^1\. Create or update rule files [^~]*~\/([^`]+)`.*/\1/p' "$CMD")"
case "$dir" in
  .claude/rules/ | .claude/rules/common/) ;;   # common/ is what this test must see fail below
  *) echo "FAIL: Phase 4 step 1 names '$dir', not ~/.claude/rules/"; exit 1 ;;
esac

mkdir -p "$TMP/$dir" "$TMP/.claude/rules/common" || exit 1
echo rule > "$TMP/$dir/distilled.md" || exit 1
echo old > "$TMP/.claude/rules/common/stale.md" || exit 1
rc=0; HOME="$TMP" bash "$ROOT/rules/install.sh" >/dev/null 2>&1 || rc=$?
check "the installer ran and replaced common/" "0 gone" "$rc $([ -e "$TMP/.claude/rules/common/stale.md" ] && echo kept || echo gone)"
check "a distilled rule survives rules/install.sh" rule "$(cat "$TMP/$dir/distilled.md" 2>/dev/null)"

exit "$fail"
