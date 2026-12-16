#!/usr/bin/env bash
# Tests for scripts/pr-grind-clean-marker.sh (#1167): the only writer of pr-grind-clean.local.
# A staged plugin tree holds the real writer, the real design-clear.sh and gate lib, and
# fixture siblings (completion-ack-requery.sh, kody-waiver.py); only gh is stubbed on PATH.
# Each check that fails must exit 1 with its one stderr line and leave NO marker behind,
# including a stale one seeded before the run.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }

T="$(mktemp -d)" && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
# chmod 000 denies nothing to root (DAC override): the permission cases run only where it does.
CAN_DENY=0; : >"$T/deny"; chmod 000 "$T/deny"; [ -r "$T/deny" ] || CAN_DENY=1; rm -f "$T/deny"
P="$T/plugin"
mkdir -p "$P/scripts" "$P/hooks/gate-scripts" "$T/bin"
cp "$ROOT/scripts/pr-grind-clean-marker.sh" "$ROOT/scripts/design-clear.sh" "$ROOT/scripts/pr-grind-drop-pending.sh" "$P/scripts/"
cp -R "$ROOT/hooks/gate-scripts/lib" "$P/hooks/gate-scripts/lib"
cat >"$P/scripts/completion-ack-requery.sh" <<'EOF'
#!/usr/bin/env bash
echo "requery state=${BUSDRIVER_STATE_DIR-unset} self_resolve_off=${BUSDRIVER_DISABLE_ACK_SELF_RESOLVE:-} args=$*" >>"$CALLS"
if [ -n "${FAKE_RQ_OUT2:-}" ] && [ "$(grep -c '^requery ' "$CALLS")" -ge 2 ]; then printf '%b' "$FAKE_RQ_OUT2"; exit 0; fi
if [ -n "${FAKE_RQ_RC2:-}" ] && [ "$(grep -c '^requery ' "$CALLS")" -ge 2 ]; then echo "❌ BLOCKED: AI reviewer(s) with stale ack at merge time: kody-ai"; exit "$FAKE_RQ_RC2"; fi
[ -n "${FAKE_PLANT:-}" ] && printf '%b' "${FAKE_PLANT_TEXT:-planted\n}" >"$FAKE_PLANT"
[ -n "${FAKE_TRACK:-}" ] && git -C "$FAKE_TRACK" add -f .claude/pr-grind-clean.local
printf '%b' "$FAKE_RQ_OUT"
exit "${FAKE_RQ_RC:-0}"
EOF
cat >"$P/scripts/kody-waiver.py" <<'EOF'
import os, sys
print(os.environ.get("FAKE_WAIVER", ""))
sys.exit(int(os.environ.get("FAKE_WAIVER_RC", "0")))
EOF
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ -z "${GH_REPO:-}" ] || { echo "GH_REPO leaked" >&2; exit 9; }
[ "${GH_HOST:-}" = github.com ] || { echo "GH_HOST not pinned" >&2; exit 9; }
case "$*" in
  "repo view --json url -q .url") echo "https://github.com/$FAKE_REPO" ;;
  "pr view "*" -R "*" --json headRefOid -q .headRefOid") echo "$FAKE_LIVE" ;;
  "pr view "*" -R "*" --json baseRefName -q .baseRefName") echo main ;;
  "api repos/"*"/git/ref/heads/main -q .object.sha")
    echo base >>"$CALLS.base"
    if [ -n "${FAKE_BASE2:-}" ] && [ "$(grep -c . "$CALLS.base")" -ge 2 ]; then echo "$FAKE_BASE2"; else echo "${FAKE_BASE:-1111111111111111111111111111111111111111}"; fi ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
EOF
cat >"$P/scripts/advisory-downgrade-optin.sh" <<'EOF'
echo "optin cwd=$(pwd) state=${BUSDRIVER_STATE_DIR-unset}" >>"$CALLS"
echo "${FAKE_OPTIN-1}"
exit "${FAKE_OPTIN_RC:-0}"
EOF
chmod +x "$T/bin/gh" "$P/scripts/"*.sh
export PATH="$T/bin:$PATH" CALLS="$T/calls"

G() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }
MAIN="$T/main repo"; G init -q "$MAIN"; G -C "$MAIN" commit -q --allow-empty -m init
WT="$T/wt"; G -C "$MAIN" worktree add -q "$WT" -b grind
OTHER="$T/other"; G init -q "$OTHER"; G -C "$OTHER" commit -q --allow-empty -m init
SHA=0123456789abcdef0123456789abcdef01234567
MK="$MAIN/.claude/pr-grind-clean.local"

reset() {
  unset FAKE_PLANT FAKE_PLANT_TEXT FAKE_TRACK FAKE_RQ_RC2 FAKE_RQ_OUT2 FAKE_BASE FAKE_BASE2 FAKE_OPTIN_RC   # never inherited
  export FAKE_REPO=O/R FAKE_LIVE=$SHA FAKE_RQ_RC=0 FAKE_RQ_OUT="ok\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"
  export FAKE_WAIVER=waived FAKE_WAIVER_RC=0 FAKE_OPTIN=1
  : >"$CALLS"; rm -f "$CALLS.base"; rm -rf "$MAIN/.claude"
}
run() { # [cwd] -- args...  -> sets RC OUT ERR
  local cwd="$MAIN"; [ "$1" != -- ] && { cwd="$1"; shift; }; shift
  OUT=$(cd "$cwd" && GH_REPO=evil/evil GH_HOST=ghe.example /bin/bash -p "$P/scripts/pr-grind-clean-marker.sh" "$@" 2>"$T/err"); RC=$?
  ERR=$(cat "$T/err")
}
std() { run -- 12 O R "$WT" "$SHA" "" ; }
seed() { mkdir -p "$MAIN/.claude"; printf '12 %s\n' "$SHA" >"$MK"; }
refused() { # <label> <check>
  if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: $2: "* ]] && [ "$(printf '%s\n' "$ERR" | wc -l | tr -d ' ')" = 1 ] \
     && [ ! -e "$MK" ] && [ ! -L "$MK" ]; then ok "$1"
  else no "$1" "rc=$RC err=$ERR marker=$(cat "$MK" 2>/dev/null)"; fi
}

echo "── happy path ──"
reset; std
if [ "$RC" -eq 0 ] && [ "$OUT" = "kody: ack" ] && [ "$(cat "$MK")" = "12 $SHA" ]; then ok "writes '<PR> <head>' and prints kody: ack"
else no "writes '<PR> <head>' and prints kody: ack" "rc=$RC out=$OUT err=$ERR"; fi
grep -q 'requery state=.claude self_resolve_off=1 args=12 O R '"$WT"' $' "$CALLS" && ok "  ...ran the re-query with self-resolve off, from the plugin tree" || no "  ...ran the re-query" "$(cat "$CALLS")"
# The re-query reads the audit log from the dir the marker goes to, never a caller's override.
reset; BUSDRIVER_STATE_DIR=elsewhere std
grep -q '^requery state=.claude ' "$CALLS" && ok "  ...with the state dir pinned to .claude over a caller's BUSDRIVER_STATE_DIR" \
  || no "  ...state dir pinned for the re-query" "$(cat "$CALLS")"
reset; seed; std
[ "$RC" -eq 0 ] && grep -q '"skip-marker-cleared"' "$MAIN/.claude/bypass-log.jsonl" 2>/dev/null && ok "an existing marker is drained (audited) before the re-derivation" || no "drain before write" "rc=$RC err=$ERR"
reset; run -- 12 o r "$WT" "$(printf '%s' "$SHA" | tr a-f A-F)" "kody-ai[bot],chatgpt-codex-connector"
[ "$RC" -eq 0 ] && [ "$(cat "$MK")" = "12 $SHA" ] && ok "uppercase head and owner, bracketed/comma bot list accepted; head written lowercase" || no "case/bots" "rc=$RC err=$ERR"
grep -qx "optin cwd=$WT state=.claude" "$CALLS" && ok "  ...after the ADR 0012 opt-in resolver accepted WORKTREE_DIR's clone" || no "  ...opt-in resolver ran" "$(cat "$CALLS")"
reset; std
grep -q '^optin ' "$CALLS" && no "no downgraded bots: the opt-in resolver is not consulted" "$(cat "$CALLS")" || ok "no downgraded bots: the opt-in resolver is not consulted"

echo "── each check refuses with no marker left ──"
reset; seed; ln -sf "$P/scripts/pr-grind-clean-marker.sh" "$T/writer-link.sh"
OUT=$(cd "$MAIN" && /bin/bash -p "$T/writer-link.sh" 12 O R "$WT" "$SHA" "" 2>"$T/err"); RC=$?; ERR=$(cat "$T/err")
[ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: repo: run the installed writer"* ]] && ok "a writer run through a symlink refuses (repo)" || no "symlinked writer" "rc=$RC err=$ERR"
reset; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; FAKE_WAIVER=$'waived\n'; std
refused "a waiver answer followed by an extra line refuses (waiver)" waiver
reset; seed; FAKE_OPTIN=0; run -- 12 O R "$WT" "$SHA" "chatgpt-codex-connector"
refused "downgraded bots without the ADR 0012 opt-in refuse (acks)" acks
grep -q '^requery ' "$CALLS" && no "  ...before the re-query runs" "$(cat "$CALLS")" || ok "  ...before the re-query runs"
reset; seed; export FAKE_OPTIN_RC=1; run -- 12 O R "$WT" "$SHA" "chatgpt-codex-connector"
refused "an opt-in resolver that prints 1 and then fails gives no consent (acks)" acks
reset; seed; BUSDRIVER_STATE_DIR=sd run -- 12 O R "$WT" "$SHA" "chatgpt-codex-connector"
refused "downgraded bots under another BUSDRIVER_STATE_DIR refuse (acks), as the release log is read under .claude" acks
reset; seed; FAKE_RQ_RC=1 FAKE_RQ_OUT="❌ BLOCKED: AI reviewer(s) with stale ack at merge time: kody-ai\n"; std; refused "a stale ack refuses (acks), the seeded marker is gone" acks
reset; seed; FAKE_RQ_RC=1 FAKE_RQ_OUT="completion-ack-requery: cannot read HEAD in x\n"; std; refused "a re-query that failed on its own (exit 1) refuses (env), not as an ack" env
reset; seed; FAKE_RQ_RC=1 FAKE_RQ_OUT="❌ BLOCKED: cannot resolve the repository of WORKTREE_DIR\n"; std; refused "  ...and so does its repository-lookup block (env)" env
reset; seed; FAKE_RQ_RC=1 FAKE_RQ_OUT="❌ BLOCKED: cannot resolve the repository: x\n❌ BLOCKED: AI reviewer(s) with stale ack at merge time: y\n"; std; refused "  ...even when its error text carries the stale-ack phrase (env)" env
reset; seed; FAKE_RQ_RC=2 FAKE_RQ_OUT=""; std; refused "a re-query that cannot run to a verdict refuses (env), not as an ack" env
reset; seed; FAKE_RQ_OUT="ACK_VERDICT=clean\nHEAD_FULL_SHA=ffffffffffffffffffffffffffffffffffffffff\n"; std; refused "a re-query of another head refuses (acks)" acks
reset; seed; FAKE_RQ_OUT="ok\nHEAD_FULL_SHA=$SHA\n"; std; refused "a re-query that exits 0 with no ACK_VERDICT=clean line refuses (env), not as an ack (#1209)" env
reset; seed; FAKE_RQ_OUT="ok\nACK_VERDICT=clean\n"; std; refused "a re-query that exits 0 with no HEAD_FULL_SHA line refuses (env) (#1209)" env
# A leading CR: the gate reads PR 41 from '\r 41 <sha>', so it is another PR's marker and stays.
reset; mkdir -p "$MAIN/.claude"; printf '\r 41 %s\n' "$SHA" >"$MK"; FAKE_RQ_RC=1 FAKE_RQ_OUT="❌ BLOCKED: AI reviewer(s) with stale ack at merge time: kody-ai\n"; std
if [ "$RC" -eq 1 ] && [ "$(od -An -c "$MK" | tr -d ' \n' | cut -c1-4)" = '\r41' ]; then ok "a CR-led marker for another PR is read as the gate reads it, and left"
else no "CR-led marker for another PR" "rc=$RC marker=$(od -c "$MK" | head -1)"; fi
# The gate strips CR before reading the PR field, so a '12\r' marker is this PR's and is drained.
reset; mkdir -p "$MAIN/.claude"; printf '12\r %s\n' "$SHA" >"$MK"; FAKE_RQ_RC=1 FAKE_RQ_OUT="❌ BLOCKED: AI reviewer(s) with stale ack at merge time: kody-ai\n"; std; refused "a CR-carrying marker for this PR is drained on a refusal (acks)" acks
# Another PR's marker survives a refusal, and gives way only once this run has earned its own.
reset; mkdir -p "$MAIN/.claude"; printf '41 %s\n' "$SHA" >"$MK"; FAKE_RQ_RC=1 FAKE_RQ_OUT="❌ BLOCKED: AI reviewer(s) with stale ack at merge time: kody-ai\n"; std
if [ "$RC" -eq 1 ] && [ "$(cat "$MK" 2>/dev/null)" = "41 $SHA" ]; then ok "a refusal leaves another PR's marker in place"
else no "a refusal leaves another PR's marker in place" "rc=$RC marker=$(cat "$MK" 2>/dev/null)"; fi
reset; mkdir -p "$MAIN/.claude"; printf '41 %s\n' "$SHA" >"$MK"; std
if [ "$RC" -eq 0 ] && [ "$(cat "$MK" 2>/dev/null)" = "12 $SHA" ]; then ok "a clean run replaces another PR's marker with its own"
else no "a clean run replaces another PR's marker with its own" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$ERR"; fi
# The deferred drain re-checks what holds the path: tracked meanwhile, or this PR's marker meanwhile.
reset; mkdir -p "$MAIN/.claude"; printf '41 %s\n' "$SHA" >"$MK"; FAKE_TRACK="$MAIN" std; unset FAKE_TRACK
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: repo: "* ]] && [ "$(cat "$MK" 2>/dev/null)" = "41 $SHA" ]; then
  ok "another PR's marker that became tracked during the checks is left, and the run refuses (repo)"
else no "deferred drain of a marker tracked meanwhile" "rc=$RC err=$ERR marker=$(cat "$MK" 2>/dev/null)"; fi
G -C "$MAIN" rm -q -f --cached .claude/pr-grind-clean.local 2>/dev/null
reset; mkdir -p "$MAIN/.claude"; printf '41 %s\n' "$SHA" >"$MK"; FAKE_PLANT="$MK" FAKE_PLANT_TEXT="12 x\n" std
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: write: "* ]] && [ "$(cat "$MK" 2>/dev/null)" = "12 x" ]; then
  ok "a marker for this PR that appeared during the checks is not drained, and the run refuses (write)"
else no "deferred drain of this PR's marker written meanwhile" "rc=$RC err=$ERR marker=$(cat "$MK" 2>/dev/null)"; fi
# Completion's first ack re-query refusal also runs the marker withdrawal.
grep -q 'Exit 1 with .❌ BLOCKED: AI reviewer(s) with stale ack at merge time.: run the \*\*Marker withdrawal\*\* below' "$ROOT/skills/pr-grind/references/completion.md" \
  && grep -q 'or any other non-zero exit but 2: run the same withdrawal, then BAIL .env.' "$ROOT/skills/pr-grind/references/completion.md" \
  && ok "a first re-query exit 1 routes through the marker withdrawal" \
  || no "a first re-query exit 1 routes through the marker withdrawal" ""
reset; seed; FAKE_LIVE=ffffffffffffffffffffffffffffffffffffffff; std; refused "a moved live head refuses (head)" head
reset; FAKE_LIVE=""; std; refused "an unreadable live head refuses (env): no evidence the head moved" env
reset; seed; FAKE_REPO=x/y; std
[ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: repo: "* ]] && [ -e "$MK" ] && ok "a repo mismatch refuses (repo) before touching the checkout" || no "repo mismatch" "rc=$RC err=$ERR"
reset; run -- 12 O R "$OTHER" "$SHA" ""; refused "a WORKTREE_DIR from another clone refuses (repo)" repo
reset; run -- 12 O R "$T/nope" "$SHA" ""; refused "a missing WORKTREE_DIR refuses (repo)" repo
reset; run "$T" -- 12 O R "$WT" "$SHA" ""; [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: repo: "* ]] && ok "a cwd outside any work tree refuses (repo)" || no "non-work-tree cwd" "rc=$RC err=$ERR"

echo "── ADR 0064 waiver ──"
reset; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; std
[ "$RC" -eq 0 ] && [ "$(grep -c '^requery ' "$CALLS")" = 2 ] && ok "a granted waiver re-runs the ack re-query after the walk" \
  || no "a granted waiver re-runs the ack re-query after the walk" "rc=$RC calls=$(cat "$CALLS")"
reset; seed; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; export FAKE_RQ_RC2=1; std; unset FAKE_RQ_RC2
refused "acks gone stale during the waiver walk refuse (acks)" acks
reset; seed; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; export FAKE_BASE2="2222222222222222222222222222222222222222"; std; unset FAKE_BASE2
refused "a live base tip that advanced during the waiver walk refuses (waiver)" waiver
reset; FAKE_RQ_OUT="ADR 0064: kody-ai skipped for licensing; run the waiver step before any clean marker.\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; std
[ "$RC" -eq 0 ] && [ "$OUT" = "kody: waived" ] && [ -e "$MK" ] && ok "a granted waiver writes and prints kody: waived" || no "waiver granted" "rc=$RC out=$OUT err=$ERR"
for w in not-docs-only incomplete; do
  reset; seed; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; FAKE_WAIVER=$w FAKE_WAIVER_RC=10; std
  refused "waiver $w refuses (waiver)" waiver
  [[ "$ERR" == *": waiver: $w" ]] && ok "  ...carrying the token $w" || no "  ...token" "$ERR"
done
reset; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; export FAKE_RQ_OUT2="ok\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; std; unset FAKE_RQ_OUT2
[ "$RC" -eq 0 ] && [ "$OUT" = "kody: ack" ] && ok "Kody acking during the waiver walk is reported as an ack, from the fresh re-query" \
  || no "Kody ack after the waiver walk" "rc=$RC out=$OUT err=$ERR"
reset; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; export FAKE_RQ_OUT2="ok\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n" FAKE_BASE2="2222222222222222222222222222222222222222"; std; unset FAKE_RQ_OUT2 FAKE_BASE2
[ "$RC" -eq 0 ] && [ "$OUT" = "kody: ack" ] && ok "  ...and a base that moved during the walk no longer refuses it" || no "Kody ack with a moved base" "rc=$RC out=$OUT err=$ERR"
reset; FAKE_RQ_OUT="ADR 0064: x\nACK_VERDICT=clean\nHEAD_FULL_SHA=$SHA\n"; FAKE_WAIVER=waived FAKE_WAIVER_RC=1; std
refused "a waiver error refuses as waiver: error" waiver
[[ "$ERR" == *": waiver: error: "* ]] && ok "  ...with the error: prefix" || no "  ...error prefix" "$ERR"

echo "── state dir containment ──"
if [ "$CAN_DENY" = 1 ]; then
reset; mkdir -p "$MAIN/.claude"; printf '41 %s\n' "$SHA" >"$MK"; chmod 000 "$MK"; std; chmod 644 "$MK"
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: drain: "*"cannot be read"* ]] && [ "$(cat "$MK")" = "41 $SHA" ]; then
  ok "an unreadable marker refuses (drain) and is not drained as this PR's"
else no "unreadable marker" "rc=$RC err=$ERR"; fi
else ok "skipped (chmod denies nothing to this user): an unreadable marker"; fi
if [ "$CAN_DENY" = 1 ]; then
reset; seed; chmod 000 "$MAIN/.claude"; std; chmod 755 "$MAIN/.claude"
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: drain: "*"cannot be searched"* ]] && [ "$(cat "$MK")" = "12 $SHA" ]; then
  ok "an unsearchable state dir refuses (drain) instead of reading the marker as absent"
else no "unsearchable state dir" "rc=$RC err=$ERR"; fi
else ok "skipped (chmod denies nothing to this user): an unsearchable state dir (writer)"; fi
reset; mkdir -p "$T/elsewhere"; printf '12 %s\n' "$SHA" >"$T/elsewhere/real"; mkdir -p "$MAIN/.claude"; ln -s "$T/elsewhere/real" "$MK"; std
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: drain: "* ]] && [ -L "$MK" ] && [ -e "$T/elsewhere/real" ]; then ok "a symlinked marker refuses (drain) and is left untouched"
else no "symlinked marker" "rc=$RC err=$ERR"; fi
reset; mkdir -p "$T/elsewhere-dir"; ln -s "$T/elsewhere-dir" "$MAIN/.claude"; std
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: write: "* ]] && [ ! -e "$T/elsewhere-dir/pr-grind-clean.local" ]; then ok "a symlinked state dir refuses (write) and writes nothing through it"
else no "symlinked state dir" "rc=$RC err=$ERR"; fi
rm -f "$MAIN/.claude"

echo "── inherited git overrides and temp collisions ──"
reset; G -C "$OTHER" commit -q --allow-empty -m two
mkdir -p "$OTHER/.claude"; printf '99 %s\n' "$SHA" >"$OTHER/.claude/pr-grind-clean.local"; seed
OUT=$(cd "$MAIN" && GIT_DIR="$OTHER/.git" GIT_WORK_TREE="$OTHER" /bin/bash -p "$P/scripts/pr-grind-clean-marker.sh" 12 O R "$WT" "$SHA" "" 2>"$T/err"); RC=$?
if [ "$RC" -eq 0 ] && [ -e "$OTHER/.claude/pr-grind-clean.local" ] && [ "$(cat "$MK")" = "12 $SHA" ]; then
  ok "an inherited GIT_DIR/GIT_WORK_TREE does not move the drain to another checkout"
else
  no "inherited GIT_* overrides" "rc=$RC err=$(cat "$T/err") other=$(cat "$OTHER/.claude/pr-grind-clean.local" 2>/dev/null)"
fi
rm -rf "$OTHER/.claude"
# A pre-existing entry under the temp name is not the writer's to unlink: the exclusive
# create sits in its own try, outside the scope whose handler removes the temp entry.
if awk '/fd = os.open\(tmp/ {o=NR} /^try:$/ {t[NR]=1} END {exit !(o && t[o-2])}' "$P/scripts/pr-grind-clean-marker.sh"; then
  ok "the exclusive temp create sits in its own try, outside the cleanup scope"
else
  no "the exclusive temp create sits in its own try" "$(grep -n 'os.open(tmp' "$P/scripts/pr-grind-clean-marker.sh")"
fi

# A marker the repository tracks is refused before the drain, and its contents are left alone.
reset; mkdir -p "$MAIN/.claude"; printf 'tracked\n' >"$MK"; G -C "$MAIN" add -f .claude/pr-grind-clean.local
printf 'edited\n' >"$MK"; std
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: repo: "* ]] && [ "$(cat "$MK")" = edited ] && [ ! -s "$CALLS" ]; then
  ok "a tracked marker refuses (repo) before the drain, contents untouched, nothing run"
else
  no "tracked marker" "rc=$RC err=$ERR content=$(cat "$MK" 2>/dev/null) calls=$(cat "$CALLS")"
fi
G -C "$MAIN" rm -q -f --cached .claude/pr-grind-clean.local; rm -f "$MK"
# A tracked case variant is the same file on APFS/NTFS: refused too, from the index and from HEAD.
_blob=$(printf 'tracked\n' | G -C "$MAIN" hash-object -w --stdin)
for where in index head; do
  reset; mkdir -p "$MAIN/.claude"; printf 'edited\n' >"$MK"
  G -C "$MAIN" update-index --add --cacheinfo "100644,$_blob,.Claude/PR-Grind-Clean.local"
  if [ "$where" = head ]; then
    G -C "$MAIN" commit -q -m case-variant; G -C "$MAIN" update-index --force-remove .Claude/PR-Grind-Clean.local
  fi
  std
  if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: repo: "* ]] && [ "$(cat "$MK")" = edited ] && [ ! -s "$CALLS" ]; then
    ok "a case-variant tracked marker ($where) refuses (repo), contents untouched"
  else
    no "case-variant tracked marker ($where)" "rc=$RC err=$ERR calls=$(cat "$CALLS")"
  fi
  [ "$where" = head ] && G -C "$MAIN" reset -q --soft HEAD~1
  G -C "$MAIN" update-index --force-remove .Claude/PR-Grind-Clean.local; rm -f "$MK"
done
# A caller's BASH_ENV and exported functions never reach the helper shells.
reset; printf 'echo SOURCED >>"%s"\n' "$CALLS" >"$T/bashenv"
OUT=$(cd "$MAIN" && BASH_ENV="$T/bashenv" ENV="$T/bashenv" /bin/bash -p -c 'cat() { echo EVIL; }; export -f cat; exec /bin/bash -p "$1" 12 O R "$2" "$3" ""' _ "$P/scripts/pr-grind-clean-marker.sh" "$WT" "$SHA" 2>"$T/err"); RC=$?
if [ "$RC" -eq 0 ] && ! grep -q SOURCED "$CALLS" && [ "$(cat "$MK")" = "12 $SHA" ]; then ok "BASH_ENV is not sourced by the helper shells"
else no "BASH_ENV" "rc=$RC err=$(cat "$T/err") calls=$(cat "$CALLS")"; fi

# A marker that appears while the checks run is not overwritten: the publish refuses.
reset; mkdir -p "$MAIN/.claude"; FAKE_PLANT="$MK" std; unset FAKE_PLANT
if [ "$RC" -eq 1 ] && [[ "$ERR" == "pr-grind-clean-marker: write: "* ]] && [ "$(cat "$MK")" = planted ] \
   && [ -z "$(find "$MAIN/.claude" -name '.pr-grind-clean.local.*.tmp')" ]; then
  ok "a marker planted during the checks is left alone (write) and no temp entry remains"
else
  no "planted marker" "rc=$RC err=$ERR content=$(cat "$MK" 2>/dev/null)"
fi
rm -f "$MK"

echo "── the writer fence, extracted from completion.md ──"
# Exit 0 alone certifies nothing: only an exact kody: verdict lets the pending marker go.
P4="$T/plugin4"; mkdir -p "$P4/scripts" "$P4/hooks/gate-scripts"; cp -R "$ROOT/hooks/gate-scripts/lib" "$P4/hooks/gate-scripts/lib"; cp "$ROOT/scripts/pr-grind-drop-pending.sh" "$P4/scripts/"
WF1=$(awk '/^\*\*Write the pr-grind-clean marker/ {on=1} on && /^```bash$/ {f=1; next} f && /^```$/ {exit} f' "$ROOT/skills/pr-grind/references/completion.md")
WF1=$(printf '%s\n' "$WF1" | sed -E -e 's/^KODY_WAIVER_REQUIRED=.*/KODY_WAIVER_REQUIRED=0/' -e 's/^WAIVER_GRANTED=.*/WAIVER_GRANTED=0/' \
  -e "s/^REVIEWED_HEAD=.*/REVIEWED_HEAD=$SHA/" -e 's/<PR_NUMBER>/12/g' -e 's/<owner>/O/g' -e 's/<repo>/R/g' \
  -e 's|<WORKTREE_DIR>|'"$WT"'|g' -e 's/<DOWNGRADED_BOTS>//g')
for _case in 'exit 0|1|kept' 'echo "kody: unknown"|1|kept' 'printf "kody: ack\\n\\n"|1|kept' 'echo "kody: ack"|0|gone'; do
  IFS='|' read -r _cmd _want_rc _want <<<"$_case"
  printf '#!/bin/bash\n%s\n' "$_cmd" >"$P4/scripts/pr-grind-clean-marker.sh"
  reset; mkdir -p "$MAIN/.claude"; : >"$MAIN/.claude/pr-pending-grind.local"
  ( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P4" bash -e -c "$WF1" ) >/dev/null 2>"$T/err"; RC=$?
  _st=kept; [ -e "$MAIN/.claude/pr-pending-grind.local" ] || _st=gone
  if [ -n "$WF1" ] && [ "$RC" -eq "$_want_rc" ] && [ "$_st" = "$_want" ]; then ok "writer fence with a writer that runs '$_cmd': exit $RC, pending marker $_st"
  else no "writer fence with '$_cmd'" "rc=$RC pending=$_st err=$(cat "$T/err")"; fi
done

echo "── the --no-merge fence, extracted from completion.md, under bash -e ──"
# A second root whose writer refuses: the session checkout's marker must be withdrawn and the
# refusal status kept, even with errexit on and GIT_* overrides inherited from the caller.
P2="$T/plugin2"; mkdir -p "$P2/scripts" "$P2/hooks/gate-scripts"
cp "$ROOT/scripts/design-clear.sh" "$P2/scripts/"; cp -R "$ROOT/hooks/gate-scripts/lib" "$P2/hooks/gate-scripts/lib"; cp "$ROOT/scripts/pr-grind-drop-pending.sh" "$P2/scripts/"
printf '#!/bin/bash\necho "pr-grind-clean-marker: acks: stale" >&2\nexit 1\n' >"$P2/scripts/pr-grind-clean-marker.sh"
WT2="$T/orig"; G -C "$MAIN" worktree add -q "$WT2" -b orig
FENCE=$(awk '/^\*\*If .--no-merge/ {on=1} on && /^```bash$/ {f=1; next} f && /^```$/ {exit} f' "$ROOT/skills/pr-grind/references/completion.md")
FENCE=$(printf '%s\n' "$FENCE" | sed -E \
  -e 's/^KODY_WAIVER_REQUIRED=.*/KODY_WAIVER_REQUIRED=0/' -e 's/^WAIVER_GRANTED=.*/WAIVER_GRANTED=0/' \
  -e 's/^NO_WORKTREE=.*/NO_WORKTREE=0/' -e "s/^  REVIEWED_HEAD=.*/  REVIEWED_HEAD=$SHA/" \
  -e 's|<original-worktree-path>|'"$WT2"'|g' -e 's/<PR_NUMBER>/12/g' -e 's/<owner>/O/g' -e 's/<repo>/R/g' \
  -e 's|<WORKTREE_DIR>|'"$WT"'|g' -e 's/<DOWNGRADED_BOTS>//g')
# The fence's cleanup target is ../pr-grind-12 beside the original checkout: it must survive a refusal.
G -C "$MAIN" worktree add -q "$T/pr-grind-12" -b pg12
reset; seed
( cd "$MAIN" && GIT_DIR="$WT2/.git" GIT_WORK_TREE="$WT2" CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ ! -e "$MK" ] && [ -d "$WT2" ] && [ -d "$T/pr-grind-12" ]; then
  ok "a refusing second writer: exit 1 kept, session marker withdrawn, worktree kept"
else
  no "--no-merge fence with a refusing second writer" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"
fi

# A second writer that exits 0 without its kody: line certified nothing: withdrawn the same way.
P3="$T/plugin3"; cp -R "$P2" "$P3"; printf '#!/bin/bash\nexit 0\n' >"$P3/scripts/pr-grind-clean-marker.sh"
reset; seed
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P3" bash -e -c "$FENCE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ ! -e "$MK" ] && [ -d "$T/pr-grind-12" ] && grep -qx 'the second writer exited 0 without a kody: ack or kody: waived line' "$T/err"; then
  ok "a second writer with exit 0 and no kody: line: refused, session marker withdrawn, worktree kept"
else
  no "--no-merge fence with a silent second writer" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"
fi

reset; seed; printf '#!/bin/bash\necho "kody: unknown"\n' >"$P3/scripts/pr-grind-clean-marker.sh"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P3" bash -e -c "$FENCE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ ! -e "$MK" ] && [ -d "$T/pr-grind-12" ]; then ok "  ...and so is one that prints an unknown kody: value"
else no "--no-merge fence with kody: unknown" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"; fi

reset; seed; printf '#!/bin/bash\necho "kody: ack"\necho "kody: waived"\n' >"$P3/scripts/pr-grind-clean-marker.sh"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P3" bash -e -c "$FENCE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ ! -e "$MK" ] && [ -d "$T/pr-grind-12" ]; then ok "  ...and so is one that prints two verdicts"
else no "--no-merge fence with two kody: lines" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"; fi

# A session that drifted to another clone: refused (repo) before any writer or rollback runs.
FENCE_CLONE=$(printf '%s\n' "$FENCE" | sed 's|common_dir "'"$WT"'"|common_dir "'"$OTHER"'"|')
reset; seed
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE_CLONE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ -f "$MK" ] && grep -q "repo: the session checkout is not a checkout of the grind's clone" "$T/err"; then
  ok "the --no-merge block refuses a session outside the grind's clone and drains nothing"
else no "--no-merge block with the session in another clone" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"; fi
# Another PR's marker in the session checkout is not this rollback's to remove: left, writer status kept.
reset; mkdir -p "$MAIN/.claude"; printf '99 %s\n' "$SHA" >"$MK"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ "$(cat "$MK" 2>/dev/null)" = "99 $SHA" ] && ! grep -q 'pr-grind-clean-marker: drain:' "$T/err"; then
  ok "the rollback leaves another PR's marker in place and keeps the writer's status"
else
  no "rollback with another PR's marker" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"
fi
rm -f "$MK"
# A certified second writer: the original checkout's untracked pending marker is removed (CHR-48).
# The worktree cleanup is stubbed out so the later cases keep ../pr-grind-12.
P5="$T/plugin5"; cp -R "$P2" "$P5"; printf '#!/bin/bash\necho "kody: ack"\n' >"$P5/scripts/pr-grind-clean-marker.sh"
FENCE_OK=$(printf '%s\n' "$FENCE" | sed 's|^  git worktree remove .*|  :|')
reset; seed; mkdir -p "$WT2/.claude"; : >"$WT2/.claude/pr-pending-grind.local"
[ -e "$WT2/.claude/pr-pending-grind.local" ] || { echo "FAIL: could not seed the pending marker"; exit 1; }
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P5" bash -e -c "$FENCE_OK" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 0 ] && [ ! -e "$WT2/.claude/pr-pending-grind.local" ] && [ -d "$T/pr-grind-12" ]; then
  ok "--no-merge with a certified second writer removes the original checkout's pending marker"
else
  no "--no-merge pending marker in the original checkout" "rc=$RC err=$(cat "$T/err")"
fi
rm -f "$WT2/.claude/pr-pending-grind.local" "$MK"
# --no-worktree: the session checkout must resolve before the pending marker is removed.
FENCE_NW=$(printf '%s\n' "$FENCE" | sed 's/^NO_WORKTREE=0/NO_WORKTREE=1/')
reset; seed; : >"$MAIN/.claude/pr-pending-grind.local"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE_NW" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 0 ] && [ -f "$MK" ] && [ ! -e "$MAIN/.claude/pr-pending-grind.local" ]; then ok "--no-worktree: this head's marker is reported ready"
else no "--no-worktree with this head's marker" "rc=$RC err=$(cat "$T/err")"; fi
rm -f "$MK"
# A pending marker the checkout tracks is left in place (rm would delete repository contents).
reset; seed; : >"$MAIN/.claude/pr-pending-grind.local"; G -C "$MAIN" add -f .claude/pr-pending-grind.local
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE_NW" ) >"$T/out" 2>"$T/err"; RC=$?
if [ "$RC" -eq 0 ] && [ -e "$MAIN/.claude/pr-pending-grind.local" ] && grep -q 'repository tracks it' "$T/out"; then
  ok "--no-worktree leaves a tracked pending marker in place and says so"
else no "--no-worktree with a tracked pending marker" "rc=$RC out=$(cat "$T/out") err=$(cat "$T/err")"; fi
G -C "$MAIN" rm -q -f --cached .claude/pr-pending-grind.local; rm -f "$MK" "$MAIN/.claude/pr-pending-grind.local"
# A call whose cwd moved to another clone is refused (repo) and clears nothing there.
reset; mkdir -p "$OTHER/.claude"; : >"$OTHER/.claude/pr-pending-grind.local"
( cd "$OTHER" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE_NW" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ -e "$OTHER/.claude/pr-pending-grind.local" ] && grep -q "repo: the session checkout is not a checkout of the grind's clone" "$T/err"; then
  ok "--no-worktree refuses a cwd in another clone and clears nothing there"
else no "--no-worktree from another clone" "rc=$RC err=$(cat "$T/err")"; fi
rm -rf "$OTHER/.claude" "$MK"
# Every drain of the clean marker is guarded: a same-PR check (OTHER, or MARKER_PR on the
# success drains) within the 12 lines before it, in completion.md and approver-gap-admin.sh.
_unguarded=$(awk 'FNR == 1 {n = 0} {h[++n] = $0}
  /design-clear\.sh" --skip pr-grind-clean\.local/ {g = 0; for (i = n - 12; i < n; i++) if (i > 0 && h[i] ~ /OTHER|MARKER_PR/) g = 1; if (!g) printf "%s:%d ", FILENAME, FNR}' \
  "$ROOT/skills/pr-grind/references/completion.md" "$ROOT/scripts/approver-gap-admin.sh")
if [ -z "$_unguarded" ]; then ok "every clean-marker drain in completion.md and approver-gap-admin.sh checks the PR field"
else no "every clean-marker drain checks the PR field" "unguarded: $_unguarded"; fi
# A session marker the checkout tracks is not drained by the rollback; it is reported (drain).
reset; seed; G -C "$MAIN" add -f .claude/pr-grind-clean.local
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ -f "$MK" ] && grep -q 'pr-grind-clean-marker: drain:' "$T/err"; then
  ok "the rollback leaves a tracked session marker in place and reports drain (exit 1)"
else
  no "rollback with a tracked session marker" "rc=$RC err=$(cat "$T/err")"
fi
G -C "$MAIN" rm -q -f --cached .claude/pr-grind-clean.local

# The original worktree vanished between the two steps: the session marker is still withdrawn.
FENCE_GONE=$(printf '%s\n' "$FENCE" | sed 's|"'"$WT2"'"|"'"$T"'/gone"|g')
reset; seed
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$FENCE_GONE" ) >/dev/null 2>"$T/err"; RC=$?
if [ "$RC" -eq 1 ] && [ ! -e "$MK" ] && grep -q 'repo: cannot resolve the original worktree' "$T/err"; then
  ok "an unresolvable original worktree still withdraws the session marker (exit 1, repo)"
else
  no "vanished original worktree" "rc=$RC marker=$(cat "$MK" 2>/dev/null) err=$(cat "$T/err")"
fi

# The marker withdrawal fence (writer acks/head refusal) drains both checkouts, keeps worktrees.
WDF=$(awk '/^\*\*Marker withdrawal\*\*/ {on=1} on && /^```bash$/ {f=1; next} f && /^```$/ {exit} f' "$ROOT/skills/pr-grind/references/completion.md")
WDF=$(printf '%s\n' "$WDF" | sed -E -e 's/^NO_WORKTREE=.*/NO_WORKTREE=0/' -e 's/<PR_NUMBER>/12/g' -e 's|<original-worktree-path>|'"$WT2"'|g' -e 's|<WORKTREE_DIR>|'"$WT"'|g')
# A re-query worktree of another clone: neither root is this grind's to drain.
WDF_CLONE=$(printf '%s\n' "$WDF" | sed 's|common_dir "'"$WT"'"|common_dir "'"$OTHER"'"|')
reset; seed
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF_CLONE" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 1 ] && [ -f "$MK" ]; then ok "the withdrawal drains nothing when the re-query ran in another clone (exit 1)"
else no "withdrawal with a re-query worktree of another clone" "rc=$RC marker=$(cat "$MK" 2>/dev/null)"; fi
# Another PR's marker in the original checkout survives a withdrawal for this PR.
reset; seed; mkdir -p "$WT2/.claude"; printf '99 %s\n' "$SHA" >"$WT2/.claude/pr-grind-clean.local"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 0 ] && [ ! -e "$MK" ] && [ "$(cat "$WT2/.claude/pr-grind-clean.local")" = "99 $SHA" ]; then
  ok "the withdrawal leaves another PR's marker in place and still withdraws this PR's"
else
  no "withdrawal with another PR's marker" "rc=$RC session=$(cat "$MK" 2>/dev/null) orig=$(cat "$WT2/.claude/pr-grind-clean.local" 2>/dev/null)"
fi
rm -f "$WT2/.claude/pr-grind-clean.local"
# An unreadable marker is a withdrawal failure, never drained as this PR's.
if [ "$CAN_DENY" = 1 ]; then
reset; seed; chmod 000 "$MK"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?; chmod 644 "$MK"
if [ "$RC" -eq 1 ] && [ -f "$MK" ]; then ok "the withdrawal fails (exit 1) on an unreadable marker and leaves it"
else no "withdrawal with an unreadable marker" "rc=$RC"; fi
else ok "skipped (chmod denies nothing to this user): the withdrawal on an unreadable marker"; fi
# Another PR's tracked marker is left and does not fail the withdrawal.
reset; mkdir -p "$MAIN/.claude"; printf '41 %s\n' "$SHA" >"$MK"; G -C "$MAIN" add -f .claude/pr-grind-clean.local
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 0 ] && [ "$(cat "$MK")" = "41 $SHA" ]; then ok "the withdrawal leaves another PR's tracked marker and exits 0"
else no "withdrawal with another PR's tracked marker" "rc=$RC"; fi
G -C "$MAIN" rm -q -f --cached .claude/pr-grind-clean.local; rm -f "$MK"
# A provenance helper that cannot run (exit 127, not 1) is never read as "untracked".
P3="$T/plugin3"; cp -R "$P2" "$P3"; : >"$P3/hooks/gate-scripts/lib/resolve-repo-dir.sh"
reset; seed
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P3" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 1 ] && [ -f "$MK" ]; then ok "the withdrawal does not drain when the provenance helper cannot run"
else no "withdrawal with a missing provenance helper" "rc=$RC marker=$(cat "$MK" 2>/dev/null)"; fi
# An unsearchable state dir is a withdrawal failure, never an absent marker.
if [ "$CAN_DENY" = 1 ]; then
reset; seed; chmod 000 "$MAIN/.claude"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?; chmod 755 "$MAIN/.claude"
if [ "$RC" -eq 1 ] && [ -f "$MK" ]; then ok "the withdrawal fails (exit 1) on an unsearchable state dir"
else no "withdrawal with an unsearchable state dir" "rc=$RC"; fi
else ok "skipped (chmod denies nothing to this user): the withdrawal on an unsearchable state dir"; fi
# The gate strips CR before reading the PR field: a '12\r' marker is this PR's, and is withdrawn.
reset; mkdir -p "$MAIN/.claude"; printf '12\r %s\n' "$SHA" >"$MK"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 0 ] && [ ! -e "$MK" ]; then ok "the withdrawal removes a CR-carrying marker for this PR"
else no "withdrawal of a CR-carrying marker" "rc=$RC marker=$(od -c "$MK" 2>/dev/null | head -1)"; fi
# A root with a submodule under .claude but no marker has nothing to withdraw: not a failure.
reset; seed; G -C "$WT2" update-index --add --cacheinfo "160000,$(G -C "$WT2" rev-parse HEAD),.claude/vendor"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
G -C "$WT2" update-index --force-remove .claude/vendor
if [ "$RC" -eq 0 ] && [ ! -e "$MK" ]; then ok "the withdrawal passes a root with a submodule under .claude and no marker"
else no "withdrawal with a submodule and no marker" "rc=$RC"; fi
reset; seed; mkdir -p "$WT2/.claude"; printf '12 %s\n' "$SHA" >"$WT2/.claude/pr-grind-clean.local"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ -n "$WDF" ] && [ "$RC" -eq 0 ] && [ ! -e "$MK" ] && [ ! -e "$WT2/.claude/pr-grind-clean.local" ] && [ -d "$WT2" ]; then
  ok "the marker withdrawal drains both checkouts and keeps the worktrees"
else
  no "marker withdrawal" "rc=$RC fence=${WDF:0:60}"
fi
# A tracked marker is left alone by the withdrawal (the gate refuses it; its contents are the repo's).
reset; mkdir -p "$WT2/.claude"; printf '12 tracked\n' >"$WT2/.claude/pr-grind-clean.local"
G -C "$WT2" add -f .claude/pr-grind-clean.local
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 1 ] && [ "$(cat "$WT2/.claude/pr-grind-clean.local")" = "12 tracked" ]; then ok "the withdrawal leaves a tracked marker untouched and fails (exit 1)"
else no "withdrawal with a tracked marker" "rc=$RC"; fi
G -C "$WT2" rm -q -f --cached .claude/pr-grind-clean.local; rm -f "$WT2/.claude/pr-grind-clean.local"
# A stale original path that now holds another clone is not drained.
reset; OTHER="$T/other-clone"; rm -rf "$OTHER"; G init -q "$OTHER"; mkdir -p "$OTHER/.claude"
printf '42 x\n' >"$OTHER/.claude/pr-grind-clean.local"
WDF_OTHER=$(printf '%s\n' "$WDF" | sed 's|"'"$WT2"'"|"'"$OTHER"'"|g')
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF_OTHER" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 1 ] && [ -f "$OTHER/.claude/pr-grind-clean.local" ]; then ok "the withdrawal refuses an original path holding another repository (exit 1, untouched)"
else no "withdrawal with a foreign original path" "rc=$RC"; fi
rm -rf "$OTHER"
# A marker still in HEAD but removed from the index (an edited copy kept) is left alone too.
reset; mkdir -p "$WT2/.claude"; printf '12 tracked\n' >"$WT2/.claude/pr-grind-clean.local"
G -C "$WT2" add -f .claude/pr-grind-clean.local; G -C "$WT2" commit -q -m tracked-marker
G -C "$WT2" rm -q --cached .claude/pr-grind-clean.local; printf '12 edited\n' >"$WT2/.claude/pr-grind-clean.local"
( cd "$MAIN" && CLAUDE_PLUGIN_ROOT="$P2" bash -e -c "$WDF" ) >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 1 ] && [ "$(cat "$WT2/.claude/pr-grind-clean.local")" = "12 edited" ]; then ok "the withdrawal leaves a HEAD-tracked marker with an index removal untouched and fails"
else no "withdrawal with a HEAD-tracked marker" "rc=$RC"; fi
G -C "$WT2" reset -q --soft HEAD~1; G -C "$WT2" rm -q -f --cached .claude/pr-grind-clean.local 2>/dev/null; rm -f "$WT2/.claude/pr-grind-clean.local"
# After a successful link, a later failure withdraws the published marker (only its own inode).
# The withdrawal compares the name against this run's inodes, never a re-stat of the name itself.
if grep -q 'if os.stat(name, dir_fd=dfd, follow_symlinks=False).st_ino in mine:' "$ROOT/scripts/pr-grind-clean-marker.sh" \
   && ! grep -q 'pub_ino is None' "$ROOT/scripts/pr-grind-clean-marker.sh" \
   && awk '/os.link\(tmp, name/ {l=NR} /published = True/ {p=NR} /pub_ino = os.stat\(name/ {s=NR} /if pub_ino != ino:/ {c=NR} /os.unlink\(tmp, dir_fd=dfd\)$/ && !u {u=NR} END {exit !(l && p == l + 1 && s == p + 1 && c == s + 1 && u > c)}' "$ROOT/scripts/pr-grind-clean-marker.sh"; then
  ok "a failure after the publish withdraws the marker it published"
else
  no "a failure after the publish withdraws the marker it published" ""
fi

echo "── bad arguments exit 2 ──"
reset
badargs() { run -- "$@"; [ "$RC" -eq 2 ] && [ ! -e "$MK" ] && ok "exit 2: $*" || no "exit 2: $*" "rc=$RC err=$ERR"; }
badargs 12 O R "$WT" abc123 ""
badargs 0 O R "$WT" "$SHA" ""
badargs 12 O R relative "$SHA" ""
badargs 12 .. R "$WT" "$SHA" ""
badargs 12 O R "$WT" "$SHA" "a b"
badargs 12 O R "$WT" "$SHA"
[ ! -s "$CALLS" ] && ok "  ...and nothing was run for any of them" || no "  ...nothing run" "$(cat "$CALLS")"

echo "── the writer's interpreter and the re-query's waiver line ──"
# PATH bash, as Completion runs them: macOS /bin/bash is 3.2 and cannot parse the re-query.
for s in completion-ack-requery.sh design-clear.sh; do
  if bash -n "$ROOT/scripts/$s" 2>/dev/null; then ok "PATH bash parses scripts/$s"; else no "PATH bash parses scripts/$s" ""; fi
done
if grep -qE '/bin/bash "\$ROOT/scripts/(completion-ack-requery|design-clear)\.sh"' "$ROOT/scripts/pr-grind-clean-marker.sh"; then
  no "the writer does not pin /bin/bash for the helpers" "pinned"
else ok "the writer does not pin /bin/bash for the helpers"; fi
# The writer keys the waiver on a line starting "ADR 0064:"; drift in the producer must fail here.
if grep -qE '^[[:space:]]*echo "ADR 0064: ' "$ROOT/scripts/completion-ack-requery.sh" \
   && grep -qF "grep -q '^ADR 0064:'" "$ROOT/scripts/pr-grind-clean-marker.sh"; then
  ok "the re-query's waiver line starts with the prefix the writer matches"
else
  no "the re-query's waiver line starts with the prefix the writer matches" "$(grep -n 'ADR 0064:' "$ROOT/scripts/completion-ack-requery.sh" | head -3)"
fi

echo "── the re-query reads HEAD once (#1167) ──"
RQ="$ROOT/scripts/completion-ack-requery.sh"
if [ "$(grep -c 'git rev-parse HEAD)' "$RQ")" = 1 ] && grep -q 'HEAD_SHA=$(printf .%s. "$HEAD_FULL_SHA" | cut -c1-8)' "$RQ"; then
  ok "completion-ack-requery.sh reads HEAD once and derives the short SHA from it"
else
  no "completion-ack-requery.sh reads HEAD once" "$(grep -n 'rev-parse HEAD' "$RQ")"
fi

printf '\n════ pr-grind-clean-marker: %d passed, %d failed ════\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
