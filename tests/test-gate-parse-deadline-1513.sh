#!/usr/bin/env bash
# #1513: a gate whose parse outlives its hook timeout lets the command through, so the
# git and gh gates stop parsing after 4 s and block. The detectors are made slow in a
# copy of the gate directory, so the test does not depend on machine speed; the
# sleep first swallows an Exception, so a deadline that is one is caught here too.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
# OUT is exactly one JSON decision object that blocks; with "1513", its reason names #1513.
blocks() { printf '%s' "$OUT" | python3 -c 'import json,sys
d = json.load(sys.stdin)
sys.exit(0 if d.get("decision") == "block" and (sys.argv[1] == "any" or "#1513" in d.get("reason", "")) else 1)' "$1" 2>/dev/null; }
run_gate() {  # dir gate command -> output, and the seconds it took in ELAPSED
    local start=$SECONDS
    OUT=$(cd "$TMP/repo" && payload "$3" | timeout 25 bash "$1/$2" 2>/dev/null)
    RC=$?
    ELAPSED=$((SECONDS - start))
}
for case in "pre-commit-gate.sh|git commit -m x" "pre-pr-gate.sh|gh pr create --title x --body y" \
            "pre-merge-gate.sh|gh pr merge 1 --squash" "ref-ff-gate.sh|git merge feature"; do
    gate=${case%%|*}; cmd=${case#*|}
    run_gate "$TMP/gates" "$gate" "$cmd"
    if [ "$RC" -eq 0 ] && blocks 1513 && [ "$ELAPSED" -ge 3 ] && [ "$ELAPSED" -le 6 ]; then
        ok "$gate blocks a parse that outlives 4 s, at about 4 s (${ELAPSED}s)"
    else
        bad "$gate on a slow parse: ${ELAPSED}s, output: ${OUT:0:160}"
    fi
done

# The deadline can also land while a parser error is being handled, after every
# handler has been entered: it then escapes them all, and must still block.
cp -R "$ROOT/hooks/gate-scripts" "$TMP/late" || exit 1
cat >> "$TMP/late/lib/gitcmd_detect.py" <<'PY' || exit 1


def _fails_then_expires(fn):
    import builtins
    import __main__
    def wrapped(*a, **k):
        real = builtins.print
        def expiring_print(*pa, **pk):
            builtins.print = real
            raise __main__._Deadline
        builtins.print = expiring_print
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
    if [ "$RC" -eq 0 ] && blocks 1513; then
        ok "$gate blocks when the deadline lands inside its error handler"
    else
        bad "$gate with the deadline inside its error handler: rc=$RC, output: ${OUT:0:160}"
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
