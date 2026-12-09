#!/usr/bin/env bash
# test-pr-grind-drop-pending.sh — scripts/pr-grind-drop-pending.sh removes the pending marker
# only when git proves the checkout does not track it (#1167, CHR-48).
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
_HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
S="$_HERE/../scripts/pr-grind-drop-pending.sh"
pass=0 fail=0
t() { if "${@:2}"; then echo "PASS: $1"; pass=$((pass + 1)); else echo "FAIL: $1"; fail=$((fail + 1)); fi; }
T=$(mktemp -d -t drop-pending.XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT
git init -q "$T/r" && mkdir "$T/r/.claude" || exit 1
P="$T/r/.claude/pr-pending-grind.local"
# shellcheck disable=SC2034  # out and rc are read by the eval checks below
run() { out=$(bash "$S" "$@"); rc=$?; }

run "$T/r"
t "no marker: exit 0" test "$rc" -eq 0

echo 187 >"$P"; run "$T/r"
t "untracked marker is removed" eval '[[ $rc -eq 0 && ! -e "$P" ]]'

echo 187 >"$P"; git -C "$T/r" add -f .claude/pr-pending-grind.local || exit 1
run "$T/r"
t "tracked marker is left in place with the reason" eval '[[ $rc -eq 1 && -e "$P" && $out == *"left $P in place"* ]]'

# An inherited GIT_DIR naming another repository does not decide for this one.
git init -q "$T/other" || exit 1
GIT_DIR="$T/other/.git" GIT_WORK_TREE="$T/other" run "$T/r"
t "inherited GIT_DIR is ignored: the tracked marker stays" eval '[[ $rc -eq 1 && -e "$P" ]]'

# A symlinked .claude: git sees an untracked lexical path, rm would follow the link.
git init -q "$T/s" && mkdir "$T/s/real" || exit 1
echo kept >"$T/s/real/pr-pending-grind.local"
ln -s real "$T/s/.claude"
run "$T/s"
t "symlinked .claude: nothing is removed" eval '[[ $rc -eq 1 && -e "$T/s/real/pr-pending-grind.local" ]]'
# ...and a link into a directory nobody can search is reported, not read as "no marker".
chmod 000 "$T/s/real"; run "$T/s"; chmod 755 "$T/s/real"
t "symlinked .claude into an unsearchable dir: exit 1" test "$rc" -eq 1

# An unsearchable checkout must not read as "no marker" either.
chmod 000 "$T/r"; run "$T/r"; chmod 755 "$T/r"
if [[ $(id -u) -eq 0 ]]; then echo "SKIP: unsearchable root (root can search it)"
else t "unsearchable checkout: reported, exit 1" eval '[[ $rc -eq 1 && $out == *"cannot search"* ]]'; fi

# An unsearchable .claude must not read as "no marker".
git init -q "$T/u" && mkdir "$T/u/.claude" && echo 187 >"$T/u/.claude/pr-pending-grind.local" || exit 1
chmod 000 "$T/u/.claude"
run "$T/u"
chmod 755 "$T/u/.claude"
if [[ $(id -u) -eq 0 ]]; then echo "SKIP: unsearchable .claude (root can search it)"
else t "unsearchable .claude: reported, exit 1" eval '[[ $rc -eq 1 && $out == *"cannot search"* ]]'; fi

# An exported CDPATH must not redirect the helper lookup for a relative script path.
mkdir -p "$T/a/p/scripts" "$T/a/p/hooks/gate-scripts/lib" "$T/cdp/p/scripts" || exit 1
cp "$S" "$T/a/p/scripts/" && cp "$_HERE/../hooks/gate-scripts/lib/resolve-repo-dir.sh" "$T/a/p/hooks/gate-scripts/lib/" || exit 1
git init -q "$T/c" && mkdir "$T/c/.claude" && echo 187 >"$T/c/.claude/pr-pending-grind.local" || exit 1
(cd "$T/a" && CDPATH="$T/cdp" bash p/scripts/pr-grind-drop-pending.sh "$T/c") >/dev/null; rc=$?
t "exported CDPATH: the untracked marker is still removed" eval '[[ $rc -eq 0 && ! -e "$T/c/.claude/pr-pending-grind.local" ]]'

# A regular .claude file cannot hold a marker: nothing to remove, exit 0.
git init -q "$T/f" && echo x >"$T/f/.claude" && chmod 600 "$T/f/.claude" || exit 1
run "$T/f"
t "regular .claude file: no marker, exit 0" eval '[[ $rc -eq 0 && -f "$T/f/.claude" ]]'

run
t "no argument: usage exit 2" test "$rc" -eq 2

echo
echo "passed=$pass failed=$fail"
[[ $fail -eq 0 ]]
