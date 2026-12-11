#!/usr/bin/env bash
# Test: in-process HOME derivation in the containment wrappers — issue #1313.
#
# Both wrappers (sanitized-gate.sh, sanitized-node.sh) used to spawn a sterile
# `/usr/bin/env -i /bin/bash -c` child running id/getent/dscl on every launch (~40 ms).
# When HOME is absent on entry they read `~`, which bash fills from getpwuid(3) with
# no process and no PATH lookup. The fast path accepts only an absolute, existing
# directory other than `/`; anything else runs the legacy child, unchanged.
# A HOME present on entry always takes the legacy child: bash 5.3 answers `~` from
# the HOME it started with even after `unset HOME`.
# Every leg runs under each distinct bash on this host (/bin/bash and PATH's bash).
#
# 1. No process on the fast path (trace check, with a control proving it can fire);
#    a HOME present on entry runs the legacy child.
# 2. An inherited HOME is never trusted, under every bash.
# 3. The fast path exports an accepted home intact (a path with a space).
# 4. Each fast-path guard is necessary: inputs built to pass every clause but one
#    get the legacy result, never the injected value.
# 5. The legacy block between the markers is byte-identical (after the one level of
#    indentation the else adds) to this file's pinned copy of the base-commit block.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0
FAIL=0
assert() {
    if [[ "$1" -eq 0 ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$2"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$2"; fi
}

# The oracle is passwd itself, never $HOME (the variable under test) and never the
# wrappers' own getent/dscl ladder.
# Only a uid with no passwd entry (exit 3) skips; any other oracle failure is an error.
REAL_HOME="$(/usr/bin/env python3 -c '
import os, pwd, sys
try:
    print(pwd.getpwuid(os.getuid()).pw_dir)
except KeyError:
    sys.exit(3)
')"
case $? in
    0) ;;
    3) REAL_HOME="" ;;
    *) echo "cannot resolve passwd home (python3 oracle failed)" >&2; exit 1 ;;
esac
# The fast path can only answer when the passwd home is an absolute existing directory
# other than /. Elsewhere (no passwd entry, a / or relative or missing home) every leg
# still runs, and a HOME-absent launch is expected to take the legacy child instead.
FAST_OK=1
if [[ "$REAL_HOME" != /* || "$REAL_HOME" == / || ! -d "$REAL_HOME" ]]; then
    FAST_OK=0
    echo "NOTE: passwd home [$REAL_HOME] cannot take the fast path; expecting the legacy child throughout"
fi
# The real binary behind any version-manager shim: the wrappers run it with an empty env.
NODE_BIN="$(node -p process.execPath)" && [[ -x "$NODE_BIN" ]] || { echo "node not found" >&2; exit 1; }

TMP="$(mktemp -d)"
[[ -n "$TMP" && -d "$TMP" ]] || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

ROOT="$TMP/root"
CWD="$TMP/cwd"
DECOY="$TMP/decoy_home"
SPACED="$TMP/sp ace/home dir"
NODE_DIR="$TMP/node bin"
mkdir -p "$ROOT/hooks/gate-scripts" "$ROOT/scripts/hooks" "$CWD/rel" "$CWD/~" "$DECOY" "$SPACED" "$NODE_DIR"
# The node wrapper's copies look for node only here (see make_copy), so every launch runs
# the probe and reports HOME, whatever node layout the host or the derived home has.
ln -s "$NODE_BIN" "$NODE_DIR/node"
# shellcheck disable=SC2016  # the probe expands HOME when it runs, not here
printf '%s\n' 'echo "HOME=[${HOME-<unset>}]"' > "$ROOT/hooks/gate-scripts/_probe.sh"
printf '%s\n' 'console.log("HOME=[" + (process.env.HOME === undefined ? "<unset>" : process.env.HOME) + "]");' \
    > "$ROOT/scripts/hooks/run-with-flags.js"
: > "$ROOT/scripts/hooks/probe.js"
# in_process <trace>: 0 when the HOME block, from the `_home=""` reset to its closing HOME
# operation (the export, or the fallback's second `unset HOME`), shows no trace line deeper
# than depth 1 (no command substitution); 1 when it does; 2 when the trace does not show
# that whole block. A fork xtrace does not deepen, such as
# `( : )`, is caught instead by leg 5's pin of the fast-path source.
in_process() {
    awk '/^\+ _home=$/ { on = 1; seen = 1 }
        on && /^\+\+/ { bad = 1 }
        on && /^\+ export (\$?'"'"')?HOME=/ { done = 1; exit }
        on && /^\+ unset HOME$/ && ++unsets == 2 { done = 1; exit }
        END { if (!seen || !done) exit 2; exit bad ? 1 : 0 }' <<<"$1"
}
# ended_with <output> <home>: the probe saw HOME=<home> (empty: unset) and the wrapper
# exited 0.
ended_with() {
    [[ "$1" == *"HOME=[${2:-<unset>}]"* && "$1" == *"RC=0" ]]
}

GATE_SRC="$REPO_ROOT/hooks/gate-scripts/lib/sanitized-gate.sh"
NODE_SRC="$REPO_ROOT/hooks/gate-scripts/lib/sanitized-node.sh"
NODE_ARGS=("pre:probe" "scripts/hooks/probe.js" "standard,strict")

# shellcheck disable=SC2016  # the wrapper's guard line, matched literally
GUARD_LINE='if [[ -z "${HOME+x}" ]]; then'
# shellcheck disable=SC2016  # the node wrapper's candidate line, matched literally
CANDS_LINE='_cands=(/opt/homebrew/bin /usr/local/bin /usr/bin /bin)'
# make_copy <src> <dest> [forced _home value]: with a value, the entry guard is opened
# and the tilde line replaced, so legs 3-4 exercise the acceptance clauses on any bash.
# The node wrapper's system candidate list becomes NODE_DIR alone.
make_copy() {
    local n_tilde n_guard n_cands=1 force=0 val=""
    rm -f "$2"
    n_tilde="$(grep -c '^    _home=~$' "$1")" || return 1
    n_guard="$(grep -cxF "$GUARD_LINE" "$1")" || return 1
    [[ "$1" == "$NODE_SRC" ]] && { n_cands="$(grep -cxF "$CANDS_LINE" "$1")" || return 1; }
    [[ "$n_tilde" -eq 1 && "$n_guard" -eq 1 && "$n_cands" -eq 1 ]] || return 1
    [[ $# -ge 3 ]] && { force=1; val="$3"; }
    FORCE="$force" REPL="$val" G="$GUARD_LINE" C="$CANDS_LINE" ND="$(printf '%q' "$NODE_DIR")" awk '
        ENVIRON["FORCE"] == 1 && $0 == "    _home=~" { print "    _home=" ENVIRON["REPL"]; next }
        ENVIRON["FORCE"] == 1 && $0 == ENVIRON["G"] { print "if true; then"; next }
        $0 == ENVIRON["C"] { print "_cands=(" ENVIRON["ND"] ")"; next }
        { print }' "$1" > "$2"
}
# launch <kind> <copy> <bash-flags or ""> [env assignments...]: run the wrapper under
# /usr/bin/env -i from the temp cwd, stdout+stderr combined, then a final RC=<status>
# line: every probe assertion also requires RC=0, so a wrapper that prints the right
# HOME and then blocks still fails.
launch() {
    local kind="$1" copy="$2" flags="$3"; shift 3
    local args=(_probe.sh)
    [[ "$kind" == node ]] && args=("${NODE_ARGS[@]}")
    # shellcheck disable=SC2086  # flags is empty or a single option word
    (cd "$CWD" && /usr/bin/env -i PATH=/usr/bin:/bin "$@" CLAUDE_PLUGIN_ROOT="$ROOT" \
        CLAUDE_HOOK_EVENT_NAME=PreToolUse "$BASH_BIN" $flags "$copy" "${args[@]}" 2>&1; echo "RC=$?")
}
# Commands the old derivation ran; a trace line starting one of them proves the legacy
# child ran.
SPAWN_RE='^\++ (/usr/bin/)?(env|id|getent|dscl)( |$)'
# The fast-path check is wider: none of those, and no shell started at any depth, with
# or without exec. The one exemption is an exec at depth 1: the gate's final handoff.
PROC_RE='^\++ ([^ ]*/)?(env|id|getent|dscl|bash|sh)( |$)|^\+\++ exec ([^ ]*/)?(env|id|getent|dscl|bash|sh)( |$)'

# ── Pinned legacy blocks (base commit 6ac730dc, column 0) ──────────────────
cat > "$TMP/legacy-gate.txt" <<'LEGACY_GATE'
# shellcheck disable=SC2016  # the child script is deliberately literal
_home=$(/usr/bin/env -i /bin/bash -c '
    u=$(/usr/bin/id -un 2>/dev/null) || exit 0
    [[ -n "$u" ]] || exit 0
    h=""
    if [[ -x /usr/bin/getent ]]; then
        line=$(/usr/bin/getent passwd "$u" 2>/dev/null) || line=""
        if [[ "$line" == *:*:*:*:*:*:* ]]; then rest=${line#*:*:*:*:*:}; h=${rest%%:*}; fi
    fi
    if [[ ( -z "$h" || ! -d "$h" ) && -x /usr/bin/dscl ]]; then
        out=$(/usr/bin/dscl . -read "/Users/$u" NFSHomeDirectory 2>/dev/null) || out=""
        [[ "$out" == *" "* ]] && h=${out##* }
    fi
    [[ -n "$h" && -d "$h" ]] && printf %s "$h"
' 2>/dev/null || true)
if [[ -n "$_home" && -d "$_home" ]]; then
    export HOME="$_home"
else
    # Could not derive a trusted home → FAIL CLOSED: drop the env-supplied (possibly
    # poisoned) HOME rather than trusting it. Tools that getpwuid-fall-back still find the
    # real home; a gh-using gate without HOME fails closed (blocks), never bypasses.
    unset HOME
fi
LEGACY_GATE
cat > "$TMP/legacy-node.txt" <<'LEGACY_NODE'
# shellcheck disable=SC2016  # the child script is deliberately literal
_home=$(/usr/bin/env -i /bin/bash -c '
    u=$(/usr/bin/id -un 2>/dev/null) || exit 0
    [[ -n "$u" ]] || exit 0
    h=""
    if [[ -x /usr/bin/getent ]]; then
        line=$(/usr/bin/getent passwd "$u" 2>/dev/null) || line=""
        if [[ "$line" == *:*:*:*:*:*:* ]]; then rest=${line#*:*:*:*:*:}; h=${rest%%:*}; fi
    fi
    if [[ ( -z "$h" || ! -d "$h" ) && -x /usr/bin/dscl ]]; then
        out=$(/usr/bin/dscl . -read "/Users/$u" NFSHomeDirectory 2>/dev/null) || out=""
        [[ "$out" == *" "* ]] && h=${out##* }
    fi
    [[ -n "$h" && -d "$h" ]] && printf %s "$h"
' 2>/dev/null || true)
if [[ -n "$_home" && -d "$_home" ]]; then
    export HOME="$_home"
else
    unset HOME
fi
LEGACY_NODE

# The fast-path source, from the reset to the else that opens the fallback, identical in
# both wrappers. Pinned so any change to it, a fork xtrace cannot see included, fails.
cat > "$TMP/fast.txt" <<'FAST'
_home=""
if [[ -z "${HOME+x}" ]]; then
    _home=~
fi
unset HOME
if [[ "$_home" == /* && "$_home" != / && -d "$_home" ]]; then
    export HOME="$_home"
else
FAST

# legacy_expected <pinned-copy>: today's lookup, run from the pinned copy (not the
# wrapper's) in the same cwd and sterile env the wrapper sees.
legacy_expected() {
    # shellcheck disable=SC2016  # written into the script, expanded when it runs
    { printf 'unset HOME\n'; cat "$1"; printf '%s\n' 'echo "HOME=[${HOME-<unset>}]"'; } > "$TMP/legacy-run.sh"
    (cd "$CWD" && /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash "$TMP/legacy-run.sh" 2>&1)
}

BASHES=(/bin/bash)
_pb="$(command -v bash)" || _pb=""
if [[ -n "$_pb" ]]; then
    _pb_real="$(cd "$(dirname "$_pb")" && pwd -P)/$(basename "$_pb")" || _pb_real=""
    _bin_real="$(cd /bin && pwd -P)/bash" || _bin_real=""
    [[ -n "$_pb_real" && "$_pb_real" != "$_bin_real" ]] && BASHES+=("$_pb")
fi

for BASH_BIN in "${BASHES[@]}"; do
# A bash build that set HOME itself at startup would never open the entry guard and
# would take the legacy child on every launch (safe, slower). None observed so far:
# macOS /bin/bash 3.2, Homebrew bash 5.3 and Linux bash 5.2 all start without one.
# shellcheck disable=SC2016  # expanded by the bash under test, not here
if /usr/bin/env -i "$BASH_BIN" -c '[[ -z "${HOME+x}" ]]'; then KEEPS_ABSENT=1; else KEEPS_ABSENT=0; fi
# shellcheck disable=SC2016  # expanded by the bash under test, not here
_ver="$("$BASH_BIN" -c 'echo $BASH_VERSION')" || _ver="?"
echo "== $BASH_BIN ($_ver; HOME absent at startup: $KEEPS_ABSENT)"
for kind in gate node; do
    if [[ "$kind" == gate ]]; then src="$GATE_SRC"; pinned="$TMP/legacy-gate.txt"
    else src="$NODE_SRC"; pinned="$TMP/legacy-node.txt"; fi
    name="$(basename "$src") [$BASH_BIN]"
    echo "── $name"
    copy="$TMP/$kind-plain.sh"
    make_copy "$src" "$copy"
    assert $? "$name: exactly one '_home=~' line"

    # Legacy-path legs expect today's lookup result, computed from the pinned block.
    expected="$(legacy_expected "$pinned")"
    rc=1; [[ "$expected" == "HOME=["*"]" ]] && rc=0
    assert "$rc" "$name: legacy oracle produced a value ($expected)"
    exp_home="${expected#HOME=[}"; exp_home="${exp_home%]}"
    [[ "$exp_home" == "<unset>" ]] && exp_home=""

    # Leg 1: no process on the fast path; a HOME present on entry runs the legacy child.
    trace="$(launch "$kind" "$copy" -x)"
    if [[ "$KEEPS_ABSENT" -eq 1 && "$FAST_OK" -eq 1 ]]; then
        ! grep -Eq "$PROC_RE" <<<"$trace" && in_process "$trace" && ended_with "$trace" "$REAL_HOME"
        assert $? "$name: HOME absent — no lookup process or child shell, wrapper runs with the passwd home"
    else
        grep -Eq "$SPAWN_RE" <<<"$trace" && ended_with "$trace" "$exp_home"
        assert $? "$name: HOME absent but fast path unavailable — legacy child runs, wrapper uses its result"
    fi
    trace="$(launch "$kind" "$copy" -x HOME=)"
    grep -Eq "$SPAWN_RE" <<<"$trace" && ended_with "$trace" "$exp_home"
    assert $? "$name: HOME empty on entry — legacy child runs, wrapper uses its result"
    trace="$(launch "$kind" "$copy" -x HOME="$DECOY")"
    grep -Eq "$SPAWN_RE" <<<"$trace" && ended_with "$trace" "$exp_home"
    assert $? "$name: HOME decoy on entry — legacy child runs, wrapper uses its result"
    # Control: the same detector fires when the legacy child runs.
    make_copy "$src" "$TMP/$kind-forced.sh" / &&
        trace="$(launch "$kind" "$TMP/$kind-forced.sh" -x)" &&
        grep -Eq "$SPAWN_RE" <<<"$trace" && grep -Eq "$PROC_RE" <<<"$trace" &&
        { in_process "$trace"; [[ $? -eq 1 ]]; } && ended_with "$trace" "$exp_home"
    assert $? "$name: control — all three trace detectors see the legacy child when it runs"

    # Leg 2: an inherited HOME is never trusted.
    out="$(launch "$kind" "$copy" "" HOME="$DECOY")"
    rc=1; ended_with "$out" "$exp_home" && [[ "$out" != *"HOME=[$DECOY]"* ]] && rc=0
    assert "$rc" "$name: inherited HOME=<existing decoy> ignored ($out)"
    out="$(launch "$kind" "$copy" "" HOME=)"
    rc=1; ended_with "$out" "$exp_home" && rc=0
    assert "$rc" "$name: inherited empty HOME ignored ($out)"

    # Leg 3: an accepted home is exported intact.
    rc=1
    make_copy "$src" "$TMP/$kind-spaced.sh" "$(printf '%q' "$SPACED")" &&
        out="$(launch "$kind" "$TMP/$kind-spaced.sh" "")" && ended_with "$out" "$SPACED" && rc=0
    assert "$rc" "$name: accepted home with spaces exported intact ($out)"

    # Leg 4: each guard is necessary.
    for inj in rel "'~'" / /nonexistent-1313-home; do
        injv="${inj//\'/}"
        rc=1
        make_copy "$src" "$TMP/$kind-inj.sh" "$inj" || { assert 1 "$name: copy with injected [$injv] generated"; continue; }
        out="$(launch "$kind" "$TMP/$kind-inj.sh" -x)"
        # Refused means the legacy child ran (trace) and its result reached the probe,
        # which holds even when today's lookup happens to return the injected value.
        grep -Eq "$SPAWN_RE" <<<"$out" && ended_with "$out" "$exp_home" && rc=0
        assert "$rc" "$name: injected [$injv] refused, legacy child ran"
    done

    # Leg 5: the fallback is the pinned legacy block, unchanged.
    python3 - "$src" > "$TMP/extracted.txt" <<'PY'
import sys
lines = open(sys.argv[1], newline="").read().split("\n")
b = [i for i, l in enumerate(lines) if l.startswith("    # BEGIN legacy passwd-home lookup")]
e = [i for i, l in enumerate(lines) if l == "    # END legacy passwd-home lookup"]
if len(b) != 1 or len(e) != 1 or b[0] >= e[0]:
    sys.exit("markers missing or duplicated")
out = []
for l in lines[b[0] + 1:e[0]]:
    if l and not l.startswith("    "):
        sys.exit("line outside the else indentation: %r" % l)
    out.append(l[4:])
sys.stdout.write("\n".join(out) + "\n")
PY
    rc=$?
    [[ $rc -eq 0 ]] && diff "$TMP/extracted.txt" "$pinned" >/dev/null
    assert $? "$name: legacy block between markers is byte-identical to the pinned copy"
    # Leg 5b: the fast path is the pinned source, and the fallback's if closes right after
    # the end marker.
    python3 - "$src" > "$TMP/fast-extracted.txt" <<'PY'
import sys
lines = open(sys.argv[1], newline="").read().split("\n")
s = [i for i, l in enumerate(lines) if l == '_home=""']
b = [i for i, l in enumerate(lines) if l.startswith("    # BEGIN legacy passwd-home lookup")]
e = [i for i, l in enumerate(lines) if l == "    # END legacy passwd-home lookup"]
if len(s) != 1 or len(b) != 1 or len(e) != 1 or not s[0] < b[0] < e[0]:
    sys.exit("reset line or markers missing or duplicated")
if e[0] + 1 >= len(lines) or lines[e[0] + 1] != "fi":
    sys.exit("fallback does not close right after the end marker")
sys.stdout.write("\n".join(lines[s[0]:b[0]]) + "\n")
PY
    rc=$?
    [[ $rc -eq 0 ]] && diff "$TMP/fast-extracted.txt" "$TMP/fast.txt" >/dev/null
    assert $? "$name: fast-path block is byte-identical to the pinned copy"
done
done

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" -eq 0 ]]
