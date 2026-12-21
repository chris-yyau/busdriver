#!/usr/bin/env bash
# test-careful-guard-heredoc-quote-1530.sh
# #1530: a lone quote where the readers do not expect one - an apostrophe in the text of an
# unquoted here-document, in a comment, or in a string in a substitution in a string - made
# careful-guard read the rest of the command as quoted text, so a later `rm -rf` or
# `truncate` ran without a prompt. The commit, PR and merge gates read such a command again
# with those hidden (#1456, #1498); careful-guard now takes the same readings.
set -uo pipefail
# shellcheck disable=SC1091  # sourced by path at run time
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
_HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
cd "$_HERE/.." || exit 1

# shellcheck disable=SC2034  # read by the sourced harness below
GUARD="hooks/gate-scripts/careful-guard.sh"

pass=0 fail=0

# shellcheck source=tests/lib/careful-guard-harness.sh
# shellcheck disable=SC1091  # the source= path above needs `shellcheck -x`
. "$_HERE/lib/careful-guard-harness.sh" || exit 1

Q="'"
echo "--- a quote in text the shell does not run hides nothing (must warn) ---"
check "here-document without a quote"    ask   $'cat <<E\nits\nE\nrm -rf /tmp/zz'
check "here-document with an apostrophe" ask   "cat <<E"$'\n'"it${Q}s"$'\nE\nrm -rf /tmp/zz'
check "string in a substitution"         ask   "echo \"\$(echo \"it${Q}s\")\"; rm -rf /tmp/zz"
check "comment with an apostrophe"       ask   "echo hi # it${Q}s"$'\nrm -rf /tmp/zz'
check "here-document in bash -c"         ask   "bash -c \"cat <<E"$'\n'"it${Q}s"$'\nE\nrm -rf /tmp/zz"'
check "here-document in a substitution"  ask   "x=\$(cat <<E"$'\n'"it${Q}s"$'\nE\n); rm -rf /tmp/zz'
check "truncate after the here-document" ask   "cat <<E"$'\n'"it${Q}s"$'\nE\ntruncate -s 0 f'

echo "--- the same shapes with nothing destructive (must stay silent) ---"
check "safe artifact after it"           allow "cat <<E"$'\n'"it${Q}s"$'\nE\nrm -rf node_modules'
check "comment, then ls"                 allow "echo hi # it${Q}s"$'\nls'
check "commit message here-document"     allow "git commit -F - <<E"$'\n'"it${Q}s fine"$'\nE'
check "substitution, then ls"            allow "echo \"\$(echo \"it${Q}s\")\"; ls"

echo
echo "passed=$pass failed=$fail"
[[ $fail -eq 0 ]]
