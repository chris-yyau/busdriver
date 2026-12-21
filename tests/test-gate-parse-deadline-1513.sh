#!/usr/bin/env bash
# #1513: a gate whose parse outlives its hook timeout lets the command through, so the
# git and gh gates stop parsing after 4 s and block. The detectors are made slow in a
# copy of the gate directory, so the test does not depend on machine speed; the
# sleep first swallows an Exception, so a deadline that is one is caught here too.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The 25 s cut-off needs coreutils timeout(1), or gtimeout as Homebrew's coreutils names it on
# macOS (#1531). Without either the test fails here instead of every gate run exiting 127.
TO=$(type -P timeout || type -P gtimeout) \
    || { echo "  FAIL  timeout(1) or gtimeout not found; one is required (brew install coreutils)"; exit 1; }
[[ $TO == /* ]] || TO="$PWD/$TO"   # type -P skips functions; a relative PATH entry still needs this
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok    $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
cp -R "$ROOT/hooks/gate-scripts" "$TMP/gates" || exit 1
cat >> "$TMP/gates/lib/gitcmd_detect.py" <<'PY' || exit 1


def _slow(fn):
    import time
    def wrapped(*a, **k):
        try:
            time.sleep(30)
        except Exception:  # noqa: BLE001 - what a parser's handler would do
            time.sleep(30)
        return fn(*a, **k)
    return wrapped


git_commit = _slow(git_commit)
gh_pr = _slow(gh_pr)
gh_pr_count = _slow(gh_pr_count)
git_ref_op = _slow(git_ref_op)
PY
git init -q "$TMP/repo" || exit 1
payload() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]},"cwd":sys.argv[2]}))' "$1" "$TMP/repo"; }
# OUT is exactly one JSON decision object that blocks, and its reason holds $1 ("any": any reason).
blocks() { printf '%s' "$OUT" | python3 -c 'import json,sys
d = json.load(sys.stdin)
sys.exit(0 if d.get("decision") == "block" and (sys.argv[1] == "any" or sys.argv[1] in d.get("reason", "")) else 1)' "$1" 2>/dev/null; }
run_gate() {  # dir gate command -> output, and the seconds it took in ELAPSED
    local start=$SECONDS
    local p
    p=$(payload "$3") || { OUT=; RC=99; ELAPSED=0; return; }
    OUT=$(cd "$TMP/repo" && printf '%s' "$p" | "$TO" 25 bash "$1/$2" 2>/dev/null)
    RC=$?
    ELAPSED=$((SECONDS - start))
}
for case in "pre-commit-gate.sh|git commit -m x" "pre-pr-gate.sh|gh pr create --title x --body y" \
            "pre-merge-gate.sh|gh pr merge 1 --squash" "ref-ff-gate.sh|git merge feature"; do
    gate=${case%%|*}; cmd=${case#*|}
    run_gate "$TMP/gates" "$gate" "$cmd"
    if [ "$RC" -eq 0 ] && blocks '#1513' && [ "$ELAPSED" -ge 3 ] && [ "$ELAPSED" -le 7 ]; then
        ok "$gate blocks a parse that outlives 4 s, at about 4 s (${ELAPSED}s)"
    else
        bad "$gate on a slow parse: ${ELAPSED}s, output: ${OUT:0:160}"
    fi
done

# The deadline can also land while a parser error is being handled: here at the
# handler's first line, before it turns the timer off. It then escapes every
# handler, and must still block.
cp -R "$ROOT/hooks/gate-scripts" "$TMP/late" || exit 1
cat >> "$TMP/late/lib/gitcmd_detect.py" <<'PY' || exit 1


def _fails_then_expires(fn):
    import __main__
    def wrapped(*a, **k):
        def expiring_disarm():
            raise __main__._Deadline
        __main__._disarm = expiring_disarm
        raise ValueError('a parser error')
    return wrapped


git_commit = _fails_then_expires(git_commit)
gh_pr = _fails_then_expires(gh_pr)
gh_pr_count = _fails_then_expires(gh_pr_count)
git_ref_op = _fails_then_expires(git_ref_op)
PY
for case in "pre-commit-gate.sh|git commit -m x" "pre-pr-gate.sh|gh pr create --title x --body y" \
            "pre-merge-gate.sh|gh pr merge 1 --squash" "ref-ff-gate.sh|git merge feature"; do
    gate=${case%%|*}; cmd=${case#*|}
    run_gate "$TMP/late" "$gate" "$cmd"
    if [ "$RC" -eq 0 ] && blocks '#1513'; then
        ok "$gate blocks when the deadline lands inside its error handler"
    else
        bad "$gate with the deadline inside its error handler: rc=$RC, output: ${OUT:0:160}"
    fi
done

# Nor can it land halfway through printing the error frame: a timer still armed
# there would write 'error' and then a second sentinel on the same line.
cp -R "$ROOT/hooks/gate-scripts" "$TMP/torn" || exit 1
cat >> "$TMP/torn/lib/gitcmd_detect.py" <<'PY' || exit 1


def _fails_while_armed(fn):
    import builtins
    import signal
    import sys
    import __main__
    def wrapped(*a, **k):
        real = builtins.print
        def torn_print(*pa, **pk):
            if signal.getitimer(signal.ITIMER_REAL)[0] > 0:
                builtins.print = real
                sys.stdout.write(str(pa[0]) if pa else '')
                raise __main__._Deadline
            return real(*pa, **pk)
        builtins.print = torn_print
        raise ValueError('a parser error')
    return wrapped


git_commit = _fails_while_armed(git_commit)
gh_pr = _fails_while_armed(gh_pr)
gh_pr_count = _fails_while_armed(gh_pr_count)
git_ref_op = _fails_while_armed(git_ref_op)
PY
for case in "pre-commit-gate.sh|git commit -m x" "pre-pr-gate.sh|gh pr create --title x --body y" \
            "pre-merge-gate.sh|gh pr merge 1 --squash" "ref-ff-gate.sh|git merge feature"; do
    gate=${case%%|*}; cmd=${case#*|}
    run_gate "$TMP/torn" "$gate" "$cmd"
    if [ "$RC" -eq 0 ] && blocks any; then
        ok "$gate prints its error frame whole, with the timer off"
    else
        bad "$gate with the timer armed during its error frame: rc=$RC, output: ${OUT:0:160}"
    fi
done

# A timer that cannot be turned off blocks rather than print with the deadline live.
cp -R "$ROOT/hooks/gate-scripts" "$TMP/stuck" || exit 1
cat >> "$TMP/stuck/lib/gitcmd_detect.py" <<'PY' || exit 1


import signal as _signal  # the gate armed its timer before importing this module
_real_setitimer = _signal.setitimer


def _stuck_setitimer(which, seconds, *rest):
    if seconds == 0:
        raise OSError('cannot turn the timer off')
    return _real_setitimer(which, seconds, *rest)


_signal.setitimer = _stuck_setitimer

# ...and the still-running deadline lands on the first write of the error frame.
import os as _os
import __main__ as _main
_real_write = _os.write


def _expiring_write(fd, data):
    _os.write = _real_write
    raise _main._Deadline


_os.write = _expiring_write
PY
for case in "pre-commit-gate.sh|git commit -m x" "pre-pr-gate.sh|gh pr create --title x --body y" \
            "pre-merge-gate.sh|gh pr merge 1 --squash" "ref-ff-gate.sh|git merge feature"; do
    gate=${case%%|*}; cmd=${case#*|}
    run_gate "$TMP/stuck" "$gate" "$cmd"
    if [ "$RC" -eq 0 ] && blocks '#1513'; then
        ok "$gate blocks when its timer cannot be turned off and then expires"
    else
        bad "$gate with a timer that cannot be turned off: rc=$RC, output: ${OUT:0:160}"
    fi
done

# A real crafted shape: a double-quoted apostrophe and an unclosed <(, repeated, is
# read slowly (13 s on this 36 KB command before #1513).
crafted=$(python3 -c 'print("gh pr merge 1 " + (chr(34) + chr(39) + chr(34) + " <(") * 6000)')
# A faster parser may finish it in time; either way the gate must decide well inside
# its 20 s hook timeout, and this shape is refused.
run_gate "$ROOT/hooks/gate-scripts" pre-merge-gate.sh "$crafted"
if [ "$RC" -eq 0 ] && blocks any && [ "$ELAPSED" -lt 10 ]; then
    ok "pre-merge-gate.sh refuses the crafted 36 KB shape within its deadline (${ELAPSED}s)"
else
    bad "pre-merge-gate.sh on the crafted shape: ${ELAPSED}s, output: ${OUT:0:160}"
fi

# Ordinary commands that pass each gate's pre-filter are read in time and allowed.
for case in "pre-commit-gate.sh|git log --grep commit" "pre-pr-gate.sh|gh pr list --search create" \
            "pre-merge-gate.sh|gh pr view 1 --json mergeable" "ref-ff-gate.sh|git status"; do
    gate=${case%%|*}; cmd=${case#*|}
    run_gate "$ROOT/hooks/gate-scripts" "$gate" "$cmd"
    if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$ELAPSED" -lt 4 ]; then
        ok "$gate reads and allows '$cmd'"
    else
        bad "$gate on '$cmd': rc=$RC ${ELAPSED}s, output: ${OUT:0:160}"
    fi
done

echo "${PASS} passed, ${FAIL} failed"
[ "$FAIL" -eq 0 ]
