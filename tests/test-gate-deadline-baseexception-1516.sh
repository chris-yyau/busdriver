#!/usr/bin/env bash
# #1516: careful-guard and no-verify bound their scans with a SIGALRM deadline. It raised
# TimeoutError, an Exception, so a parser fallback that catches Exception swallowed it and the
# scan ran on until the hook was killed, which lets the command through. The parser is made
# slow in a copy of the gate directory: it sleeps, swallows an Exception, and sleeps again.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok    $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }
# The 10 s cut-off needs coreutils timeout(1), or gtimeout as Homebrew's coreutils names it on
# macOS. Without either the test fails here rather than hang or misreport: a stand-in that also
# kills a hung child's whole process tree is more machinery than this check needs.
TO=$(command -v timeout || command -v gtimeout) \
    || { echo "  FAIL  timeout(1) or gtimeout not found; one is required (brew install coreutils)"; exit 1; }
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
cp -R "$ROOT/hooks/gate-scripts" "$TMP/gates" || exit 1
cat >> "$TMP/gates/lib/gitcmd_detect.py" <<'PY' || exit 1


def _slow(fn):
    import time
    def wrapped(*a, **k):
        try:
            time.sleep(30)
        except Exception:  # noqa: BLE001 - what a parser fallback does
            time.sleep(30)
        return fn(*a, **k)
    return wrapped


chunks_and_truncation = _slow(chunks_and_truncation)
_all_chunks = _slow(_all_chunks)
PY
# Each run is cut off at the gate's own 10 s hook timeout (hooks/hooks.json), so a verdict that
# arrives after the harness would have killed the hook fails as rc 124, not as a pass.
run() {  # gate command -> OUT, RC, and the seconds it took in ELAPSED
    local start=$SECONDS p
    p=$(python3 -c 'import json,sys; print(json.dumps({"permission_mode":"bypassPermissions","tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$2") \
        || { OUT=; RC=99; ELAPSED=0; return; }
    OUT=$(printf '%s' "$p" | "$TO" 10 bash "$TMP/gates/$1" 2>/dev/null)
    RC=$?
    ELAPSED=$((SECONDS - start))
}

# careful-guard allows this command when its scan finishes; a scan cut short by its 3 s
# deadline must warn instead.
run careful-guard.sh 'rm -rf out'
# At least 2 s in: a parser fault also warns, but at once, without reaching the deadline.
if [[ "$RC" -eq 0 && "$OUT" == *'"permissionDecision":"ask"'* && "$ELAPSED" -ge 2 ]]; then
    ok "careful-guard warns when its deadline lands in a parser fallback (${ELAPSED}s)"
else
    bad "careful-guard on a slow parse: rc=$RC ${ELAPSED}s, output: ${OUT:0:160}"
fi

# no-verify blocks on its 8 s deadline, inside its 10 s hook timeout.
run no-verify-gate.sh 'git commit -m x'
# At least 7 s in: an import or start-up failure also blocks, but at once.
if [[ "$RC" -eq 0 && "$ELAPSED" -ge 7 ]] && printf '%s' "$OUT" | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin).get("decision") != "block")' 2>/dev/null; then
    ok "no-verify blocks when its deadline lands in a parser fallback (${ELAPSED}s)"
else
    bad "no-verify on a slow parse: rc=$RC ${ELAPSED}s, output: ${OUT:0:160}"
fi

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" -eq 0 ]]
