#!/usr/bin/env bash
# PreToolUse gate on Bash: block a git command that skips its hooks (#1439, #1435).
#
# The second check beside scripts/hooks/block-no-verify.js. That hook reads the raw text: after a
# quoted git word it could lose a real command, and it missed a flag next to a parenthesis, a
# backtick or a redirection. This gate reads the command as the other gates do (lib/no_verify.py on
# lib/gitcmd_detect.py). Either one blocks; this one never allows what the hook blocks.
#
# No skip file, like the hook: the flag is never the way through a gate.
# Fail closed: a payload cut short, or with a git word and no readable command, no python3, an error or the deadline in no_verify.py blocks.
set -uo pipefail

# Fixed text only, so nothing needs escaping.
block_unchecked() {
    local reason="BLOCKED: no-verify-gate could not check this command for skipped git hooks ($1). Simplify or split it."
    printf '{"decision":"block","reason":"%s","hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason" "$reason"
    exit 0
}

# The part that is missing from a payload cut short could hold a git command.
COMPLETE='^[[:space:]]*[{].*[}][[:space:]]*$'
HOOK_DATA=$(cat) && [[ "$HOOK_DATA" =~ $COMPLETE ]] || block_unchecked "empty or incomplete hook payload"

# Only a payload that can hold a git word reaches python3, which costs about 60 ms and checks its form.
# Without one there is no git command, so nothing for this gate to block, whatever the form. As in
# sanitized-node.sh for the hook: git in any letter case, or a backslash-u escape or dollar quote that can
# spell it. A git word split by quotes is #1440.
case "$HOOK_DATA" in
    *[gG][iI][tT]* | *'\u'* | *"$'"*) ;;
    *) exit 0 ;;
esac

command -v python3 >/dev/null 2>&1 || block_unchecked "python3 not found"

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
# -I: neither the working directory nor the environment can supply a module.
VERDICT=$(printf '%s' "$HOOK_DATA" | python3 -I -S "$LIB/no_verify.py" 2>/dev/null) \
    || block_unchecked "the check failed or ran past its deadline"
[[ -z "$VERDICT" ]] || printf '%s\n' "$VERDICT"
exit 0
