#!/usr/bin/env bash
# pr-grinder Step 6.5 (#1294), taken from agents/pr-grinder.md as a worker runs it.
#   A. With a design awaiting review, pre-implementation-gate.sh allows the block as written,
#      and still refuses it once a file write is added to it.
#   B. The block prints the acks the ledger gives, fails closed to stale, and nudges Codex only
#      on a wait-round where Codex is the sole stale ack.
#
# Usage: bash tests/test-pr-grinder-step65.sh
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064
unset CLAUDE_PLUGIN_ROOT BUSDRIVER_PLUGIN_ROOT
export BUSDRIVER_STATE_DIR=.claude

T=""
trap 'rm -rf ${T:+"$T"}' EXIT
T="$(mktemp -d)" || T=""
[[ -n "$T" && -d "$T" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
REAL="$(cd "$T" && pwd -P)" && [[ -n "$REAL" ]] || { echo "  FAIL  resolve $T"; exit 1; }
R="$REAL/repo"
PASS=0; FAIL=0
is() { # is <name> <got> <want>
    if [[ "$2" == "$3" ]]; then PASS=$((PASS + 1)); echo "  ok    $1"
    else FAIL=$((FAIL + 1)); echo "  FAIL  $1: got [$2], want [$3]"; fi
}

mkdir -p "$R/docs/plans" "$REAL/plugin/scripts" || exit 1
{
    git -C "$R" init -q -b main && echo a > "$R/f" && git -C "$R" add f &&
    git -C "$R" -c user.email=t@t -c user.name=t commit -qm init
} || { echo "  FAIL  fixture repo"; exit 1; }
HEAD_OID="$(git -C "$R" rev-parse HEAD)"

# block <plugin root>: the documented block with its literals filled in.
block() {
    awk '/^bash -s <<\047STEP_6_5\047$/ { f = 1 } f { print } /^STEP_6_5$/ { f = 0 }' "$ROOT/agents/pr-grinder.md" \
        | sed -e 's|<PR_NUMBER>|7|g' -e 's|<OWNER>|o|g' -e 's|<REPO>|r|g' -e "s|\${CLAUDE_PLUGIN_ROOT}|$1|g"
}
is "the block is found once" "$(block /p | grep -c '^bash -s <<')" 1

echo "=== A. the design-review gate ==="
hook() { # hook <script> <tool> <key> <value>: the gate's decision for one tool call in $R
    local out
    out="$(python3 -I -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[1], "cwd": sys.argv[4], "tool_input": {sys.argv[2]: sys.argv[3]}}))' "$2" "$3" "$4" "$R" \
        | (cd "$R" && bash "$ROOT/hooks/gate-scripts/$1" 2>/dev/null))" || { echo crash; return; }
    if [[ "$out" == *'"block"'* ]]; then echo block; elif [[ -z "$out" ]]; then echo allow; else echo other; fi
}
CMD="cd $R && $(block "$ROOT")"
WRITES="${CMD%STEP_6_5}echo x > src.js
STEP_6_5"
is "no design pending: allowed" "$(hook pre-implementation-gate.sh Bash command "$CMD")" allow
echo '# Design' > "$R/docs/plans/x-design.md"
hook check-design-document.sh Write file_path "$R/docs/plans/x-design.md" > /dev/null
is "the design is pending" "$(hook pre-implementation-gate.sh Bash command 'echo x > src.js')" block
is "design pending: Step 6.5 is allowed as written" "$(hook pre-implementation-gate.sh Bash command "$CMD")" allow
# Claude Code fills in the plugin root when it loads the agent; the bare variable must pass too.
# shellcheck disable=SC2016  # the literal text is what is tested
is "design pending: allowed with \${CLAUDE_PLUGIN_ROOT} left in" "$(hook pre-implementation-gate.sh Bash command "cd $R && $(block '${CLAUDE_PLUGIN_ROOT}')")" allow
is "design pending: Step 6.5 plus a file write is refused" "$(hook pre-implementation-gate.sh Bash command "$WRITES")" block

echo "=== B. what the block prints ==="
P="$REAL/plugin/scripts"
cat > "$P/fetch-pr-state.sh" <<'STUB'
FETCH_OK="$S_FETCH_OK"; FETCHED_REPO="$S_REPO"; HEAD_FULL_SHA="$S_HEAD"; HEAD_SHA="${S_HEAD:0:8}"
export FETCH_OK FETCHED_REPO HEAD_FULL_SHA HEAD_SHA
STUB
cat > "$P/ack-ledger.sh" <<'STUB'
[[ "$FETCH_OK" == 1 ]] || { echo stale; exit 0; }
case "$1" in kody-ai) v="$S_KODY" ;; *) v="$S_CODEX" ;; esac
[[ "$v" != fail ]] || exit 1
[[ "${ACK_EMIT_TIER:-}" == 1 ]] || v="${v%%:*}"
echo "$v"
STUB
# shellcheck disable=SC2016  # the stub expands these when it runs
echo 'echo "nudge $1 $2" >> "$S_NUDGES"' > "$P/codex-retrigger.sh"
export S_NUDGES="$REAL/nudges"
run() { # run <fetch ok> <repo> <head> <kody> <codex>: the three lines and the nudge, joined by |
    : > "$S_NUDGES"
    local out
    out="$(cd "$R" && S_FETCH_OK="$1" S_REPO="$2" S_HEAD="$3" S_KODY="$4" S_CODEX="$5" /bin/bash -c "$(block "$REAL/plugin")" 2>/dev/null)" || out="exit $?: $out"
    printf '%s|%s' "${out//$'\n'/|}" "$(cat "$S_NUDGES")"
}
is "both acked" "$(run 1 O/R "$HEAD_OID" abcd1234:K abcd1234:F)" "Ack ledger: kody-ai=abcd1234|Ack tiers: kody-ai=K|Codex ack: abcd1234|"
is "a waived Kody has no tier" "$(run 1 o/r "$HEAD_OID" skipped-unlicensed none)" "Ack ledger: kody-ai=skipped-unlicensed|Ack tiers: kody-ai=none|Codex ack: none|"
is "a ledger that fails reads stale" "$(run 1 o/r "$HEAD_OID" fail abcd1234:F)" "Ack ledger: kody-ai=stale|Ack tiers: kody-ai=none|Codex ack: abcd1234|"
is "a failed fetch reads stale" "$(run 0 o/r "$HEAD_OID" abcd1234:K abcd1234:F)" "Ack ledger: kody-ai=stale|Ack tiers: kody-ai=none|Codex ack: stale|"
is "another repository reads stale" "$(run 1 x/r "$HEAD_OID" abcd1234:K abcd1234:F)" "Ack ledger: kody-ai=stale|Ack tiers: kody-ai=none|Codex ack: stale|"
is "a head that moved reads stale" "$(run 1 o/r "${HEAD_OID//[0-9a-f]/0}" abcd1234:K abcd1234:F)" "Ack ledger: kody-ai=stale|Ack tiers: kody-ai=none|Codex ack: stale|"
is "Codex the sole stale ack: nudged" "$(run 1 o/r "$HEAD_OID" abcd1234:K stale)" "Ack ledger: kody-ai=abcd1234|Ack tiers: kody-ai=K|Codex ack: stale|nudge 7 $HEAD_OID"
is "Kody stale too: not nudged" "$(run 1 o/r "$HEAD_OID" stale stale)" "Ack ledger: kody-ai=stale|Ack tiers: kody-ai=none|Codex ack: stale|"
echo b > "$R/f"; echo n > "$R/untracked"
is "unstaged and untracked files do not stop the nudge" "$(run 1 o/r "$HEAD_OID" abcd1234:K stale)" "Ack ledger: kody-ai=abcd1234|Ack tiers: kody-ai=K|Codex ack: stale|nudge 7 $HEAD_OID"
git -C "$R" add f
is "a staged fix: not nudged" "$(run 1 o/r "$HEAD_OID" abcd1234:K stale)" "Ack ledger: kody-ai=abcd1234|Ack tiers: kody-ai=K|Codex ack: stale|"

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
