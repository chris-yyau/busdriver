#!/usr/bin/env bash
# Tests for pre-merge gate and post-PR-created hook.
#
# Validates:
#   1. Pre-merge gate blocks gh pr merge without pr-grind-clean marker
#   2. Pre-merge gate allows with fresh marker
#   3. Pre-merge gate allows with skip file
#   4. Pre-merge gate ignores non-merge commands
#   5. Pre-merge gate rejects stale markers (>2h)
#   6. Post-PR-created hook appends pr-grind instruction
#   7. Post-PR-created hook passes through non-PR commands
#   8. Gate is wired to scripts/relevant-check-status.sh (issue #154) and the
#      lock-aware allowlist + ADVISORY_PATTERN fallback behaves correctly when
#      driven through the gate-relative helper path (R1-R8 integration). Filter
#      edge-case units live in tests/test-relevant-check-status.sh.
#
# Usage: bash tests/test-pre-merge-gate.sh
# Exit: 0 if all pass, 1 if any fail.

set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.."

PASS=0
FAIL=0
TOTAL=0

GATE_SCRIPT="hooks/gate-scripts/pre-merge-gate.sh"
POST_HOOK_SCRIPT="hooks/gate-scripts/post-merge-confirm-bypass.sh"
HOOK_SCRIPT="scripts/hooks/post-bash-pr-created.js"

# Isolated state dir for the WHOLE suite (#667 addendum): pre-merge-gate.sh's
# new audit_authorized_merge() call means every "allow" path now performs a
# real filesystem write to $STATE_DIR/bypass-log.jsonl. Both gate scripts here
# read $BUSDRIVER_STATE_DIR (defaulting to ".claude"), so pointing it at a
# per-process scratch dir keeps every marker/audit-log read+write in this file
# off the operator's real ".claude/bypass-log.jsonl" — without this, every
# "allow" run_gate_test call below appended fake pr-grind-clean-merge /
# skip-pr-grind-claimed events for fixture PR 31/42/99 to that real, persistent
# log (Cursor Bugbot Medium + Codex P1, PR #718). Unset before the standalone
# post-merge-confirm-bypass block near the end, which builds its own isolated
# $tmp repo and expects the script's real ".claude" default relative to that.
ISO_STATE=".claude-test-667-$$"
MARKER_DIR="$ISO_STATE"
export BUSDRIVER_STATE_DIR="$MARKER_DIR"
CLEAN_MARKER="$MARKER_DIR/pr-grind-clean.local"
SKIP_FILE="$MARKER_DIR/skip-pr-grind.local"
PENDING_MARKER="$MARKER_DIR/pr-pending-grind.local"
BYPASS_PENDING="$MARKER_DIR/.merge-bypass-pending.local"

# ── Hermetic gh stub ──────────────────────────────────────────────────
# The pre-merge gate independently verifies CI via `gh pr checks <PR>`
# (pre-merge-gate.sh). A real gh call needs network + auth, which CI runners
# lack; the gate then fail-closes and the "allow with fresh marker" cases
# wrongly block. Shim gh so `gh pr checks` reports every required check (read
# from the lock in the gate's cwd, so it can't drift) as passing — making these
# tests hermetic (no network/auth dependency). Only `gh pr checks` is exercised
# by the gate; any other subcommand exits 0.
#
# The gate ALSO resolves the PR's live head OID (`gh pr view --json headRefOid`)
# to check it against the marker's SHA field (#505). The stub answers from
# GH_STUB_HEAD_OID so a test can simulate "HEAD moved" by changing that env var
# rather than by needing a real remote. Leaving it EMPTY simulates an
# unresolvable head, which the gate must fail-closed on.
# Contains hex letters (a-f) deliberately — test 2e1 below exercises the
# case-insensitive compare via `tr 'a-f' 'A-F'`, which is a no-op on an
# all-digit SHA and would silently skip testing the uppercase path (cubic
# review, PR #511).
GH_STUB_HEAD_OID_DEFAULT="deadbeef00112233445566778899aabbccddeeff"
export GH_STUB_HEAD_OID="$GH_STUB_HEAD_OID_DEFAULT"
GH_STUBDIR=$(mktemp -d)
cat > "$GH_STUBDIR/gh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = "pr" ] && [ "${2:-}" = "checks" ] && [ -n "${GH_STUB_CHECKS_LOG:-}" ] && echo checks >> "$GH_STUB_CHECKS_LOG"
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "checks" ] && [ -n "${GH_STUB_RENAME_FILE:-}" ]; then
  printf '%s\n' "$GH_STUB_RENAME_TO" > "$GH_STUB_RENAME_FILE"   # #1210: retarget to another branch, same tip
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "checks" ] && [ -n "${GH_STUB_RETARGET_FILE:-}" ]; then
  # #1210: the PR is retargeted exactly while its checks are read.
  printf '%s\n' "$GH_STUB_RETARGET_TO" > "$GH_STUB_RETARGET_FILE"
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "checks" ] && [ -n "${GH_STUB_CHECKS:-}" ]; then
  printf '%s\n' "$GH_STUB_CHECKS"   # #1210: a test-chosen check table
  exit 0
fi
if [ "${1:-}" = "api" ] && [ "${2:-}" = "graphql" ] && [[ "$*" == *statusCheckRollup* ]]; then
  # #1406: the gate reads the checks of one commit. Answer with the rows `pr checks` prints
  # (so every fixture in this file applies), as one GraphQL page for the commit asked for.
  # GH_STUB_ROLLUP_LOG records each commit asked for; GH_STUB_ROLLUP_FAIL names a commit
  # whose own checks also hold a failing "shellcheck"; GH_STUB_ROLLUP=ERR fails the read.
  oid=""; for a in "$@"; do case "$a" in oid=*) oid=${a#oid=} ;; esac; done
  [ -n "${GH_STUB_ROLLUP_LOG:-}" ] && printf '%s\n' "$oid" >> "$GH_STUB_ROLLUP_LOG"
  # GH_STUB_MOVE_FILE: the PR's head moves to GH_STUB_MOVED_TO while its checks are read.
  [ -n "${GH_STUB_MOVE_FILE:-}" ] && printf '%s\n' "$GH_STUB_MOVED_TO" > "$GH_STUB_MOVE_FILE"
  [ "${GH_STUB_ROLLUP:-}" = ERR ] && { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
  rows=$("$0" pr checks)
  if [ -n "${GH_STUB_ROLLUP_FAIL:-}" ] && [ "$oid" = "$GH_STUB_ROLLUP_FAIL" ]; then
    rows=$(printf '%s\nshellcheck\tfail\t1s\thttps://x' "$rows")
  fi
  # GitHub answers with the lowercase oid, whatever case was asked.
  printf '%s\n' "$rows" | OID="$(printf '%s' "$oid" | tr 'A-F' 'a-f')" python3 -c '
import json, os, sys
st = {"pass": ("COMPLETED", "SUCCESS"), "fail": ("COMPLETED", "FAILURE"),
      "skipping": ("COMPLETED", "SKIPPED"), "cancel": ("COMPLETED", "CANCELLED")}
nodes = []
for i, ln in enumerate(l for l in sys.stdin.read().splitlines() if l.strip()):
    f = ln.split("\t")
    s, c = st.get(f[1].strip() if len(f) > 1 else "", ("IN_PROGRESS", None))
    nodes.append({"__typename": "CheckRun", "id": "n%d" % i, "name": f[0], "status": s,
                  "conclusion": c, "detailsUrl": f[3] if len(f) > 3 else ""})
print(json.dumps({"data": {"repository": {"object": {"__typename": "Commit", "oid": os.environ["OID"],
    "statusCheckRollup": {"contexts": {"totalCount": len(nodes), "nodes": nodes,
    "pageInfo": {"hasNextPage": False, "endCursor": None}}}}}}}))'
  exit $?
fi
if [ "${1:-}" = "api" ] && [[ "${2:-}" == */compare/* ]]; then
  # #1406: the files the head commit changes against the base tip (the gate's diff read).
  # GH_STUB_COMPARE_DIFF, when set (even empty), differs from the PR-relative `pr diff`.
  [ -n "${GH_STUB_RETARGET_ON_DIFF:-}" ] && printf '%s\n' "$GH_STUB_RETARGET_TO" > "$GH_STUB_RETARGET_ON_DIFF"   # #1210
  [ -n "${GH_STUB_MOVE_ON_DIFF:-}" ] && printf '%s\n' "$GH_STUB_MOVED_TO" > "$GH_STUB_MOVE_ON_DIFF"   # #1406
  [ -n "${GH_STUB_COMPARE_LOG:-}" ] && printf '%s\n' "$2" >> "$GH_STUB_COMPARE_LOG"
  # The answer goes through the gate's own --jq filter. GH_STUB_COMPARE_JSON is a raw answer.
  q=""; prev=""; for a in "$@"; do [ "$prev" = "--jq" ] && q=$a; prev=$a; done
  [ "${GH_STUB_COMPARE_JSON:-}" = ERR ] && { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
  if [ -n "${GH_STUB_COMPARE_JSON:-}" ]; then j=$GH_STUB_COMPARE_JSON
  else j=$(printf '%s' "${GH_STUB_COMPARE_DIFF-${GH_STUB_DIFF:-}}" | "${STUB_JQ:-jq}" -Rsc '{files: [split("\n")[] | select(length > 0) | {filename: .}]}'); fi
  printf '%s\n' "$j" | "${STUB_JQ:-jq}" -r "$q"
  exit $?
fi
if [ "${1:-}" = "api" ] && [ "${2:-}" = "graphql" ]; then
  # #1210: the PR's CURRENT base branch and its live tip, answered together; after
  # a retarget (see `pr checks` / the compare read), the new tip, or a new branch name.
  if [ -n "${GH_STUB_RETARGET_FILE:-}" ] && [ -f "$GH_STUB_RETARGET_FILE" ]; then
    oid=$(cat "$GH_STUB_RETARGET_FILE")
  elif [ -n "${GH_STUB_RETARGET_ON_DIFF:-}" ] && [ -f "$GH_STUB_RETARGET_ON_DIFF" ]; then
    oid=$(cat "$GH_STUB_RETARGET_ON_DIFF")
  else
    oid=${GH_STUB_BASE_REF-0123456789abcdef0123456789abcdef01234567}
  fi
  if [ -n "${GH_STUB_RENAME_FILE:-}" ] && [ -f "$GH_STUB_RENAME_FILE" ]; then
    name=$(cat "$GH_STUB_RENAME_FILE")
  else
    name=${GH_STUB_BASE_NAME-main}
  fi
  printf '%s %s\n' "$oid" "$name"; exit 0
fi
if [ "${1:-}" = "api" ]; then
  # #1210: the gate reads the lock from the PR's base branch through the contents
  # API. GH_STUB_BASE_LOCK names a file to serve, or 404 / 404-noaccess / ERR;
  # unset serves this
  # checkout's own lock (404 when absent), so fixtures written before #1210 see
  # the same lock as before. A request for any ref but the PR's base commit
  # (GH_STUB_BASE_REF, answered as the base branch tip) is a server error.
  case "$*" in
    *"contents/.github/required-checks.lock -f ref=${GH_STUB_BASE_REF-0123456789abcdef0123456789abcdef01234567}") ;;
    *"contents/.github/required-checks.lock -f ref=${GH_STUB_RETARGET_TO:-none}") ;;
    *"/contents -f ref=${GH_STUB_BASE_REF-0123456789abcdef0123456789abcdef01234567} --jq type")
      # Root listing of the base ref: readable unless the test says otherwise.
      [ "${GH_STUB_BASE_LOCK:-}" = 404-noaccess ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
      [ "${GH_STUB_BASE_LOCK:-}" = 404-listfail ] && { echo array; exit 1; }
      echo array; exit 0 ;;
    *) echo "gh: Server Error (HTTP 500)" >&2; exit 1 ;;
  esac
  case "${GH_STUB_BASE_LOCK:-}" in
    404|404-noaccess|404-listfail) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    ERR) echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1 ;;
    '') [ -f .github/required-checks.lock ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
        cat .github/required-checks.lock || exit 1 ;;
    *) cat "$GH_STUB_BASE_LOCK" || exit 1 ;;
  esac
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "checks" ]; then
  python3 - <<'PY' 2>/dev/null || printf 'shellcheck\tpass\t1s\thttps://x\n'
import json
try:
    names = [c["name"] for c in json.load(open(".github/required-checks.lock")).get("required", [])]
except Exception:
    names = []
for n in (names or ["shellcheck"]):
    print(f"{n}\tpass\t1s\thttps://x")
PY
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "diff" ]; then
  # #719: GH_STUB_DIFF names a changed gate file; unset keeps today's empty diff.
  [ -n "${GH_STUB_DIFF:-}" ] && printf '%s\n' "$GH_STUB_DIFF"
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
  # Only two projections are exercised: headRefOid by the pre-merge gate, and
  # `--json state` by post-merge-confirm-bypass.sh's authoritative merge-state
  # check (#664). Both answer from an env var so a test can simulate any remote
  # state without a network. GH_STUB_PR_STATE defaults to EMPTY = "GitHub did
  # not answer", which is what every fixture written before #664 assumes.
  case "$*" in
    *headRefOid*)
      if [ -n "${GH_STUB_MOVE_FILE:-}" ] && [ -f "$GH_STUB_MOVE_FILE" ]; then cat "$GH_STUB_MOVE_FILE"
      elif [ -n "${GH_STUB_MOVE_ON_DIFF:-}" ] && [ -f "$GH_STUB_MOVE_ON_DIFF" ]; then cat "$GH_STUB_MOVE_ON_DIFF"
      else printf '%s\n' "${GH_STUB_HEAD_OID:-}"; fi ;;
    *"--json state"*)
      # -R <repo> present → answer from GH_STUB_PR_STATE_NAMED, so a test can
      # prove WHICH repo the hook asked about, not merely that it asked.
      case "$*" in
        *" -R "*) [ -n "${GH_STUB_PR_STATE_NAMED:-}" ] && printf '%s\n' "$GH_STUB_PR_STATE_NAMED" ;;
        *) [ -n "${GH_STUB_PR_STATE:-}" ] && printf '%s\n' "$GH_STUB_PR_STATE" ;;
      esac ;;
  esac
  exit 0
fi
exit 0
STUB
chmod +x "$GH_STUBDIR/gh"
export PATH="$GH_STUBDIR:$PATH"
# Inherited GH_STUB_DIFF would make every `gh pr diff` report a gate-file
# change, so earlier no-marker cases would take the bootstrap allow path.
unset GH_STUB_DIFF

# Write a marker in the current `<PR_NUMBER> <HEAD_SHA>` contract (#505).
# Second arg overrides the SHA (to simulate a marker written for another commit).
write_marker() {
    printf '%s %s\n' "$1" "${2:-$GH_STUB_HEAD_OID_DEFAULT}" > "$CLEAN_MARKER"
}

# ── Helpers ───────────────────────────────────────────────────────────

run_gate_test() {
    local name="$1" expected="$2" input="$3"
    TOTAL=$((TOTAL + 1))
    local output exit_code
    # Claude Code always sends an absolute cwd; the gate blocks without one (#912).
    input=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$input")
    output=$(printf '%s' "$input" | bash "$GATE_SCRIPT" 2>/dev/null) && exit_code=0 || exit_code=$?

    local got="allow"
    if [[ "$exit_code" -ne 0 ]] && [[ -z "$output" ]]; then
        got="crash"
    elif echo "$output" | grep -q '"block"' 2>/dev/null; then
        got="block"
    fi

    if [[ "$got" == "$expected" ]]; then
        printf "  PASS  %s\n" "$name"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (expected=%s got=%s)\n" "$name" "$expected" "$got"
        FAIL=$((FAIL + 1))
    fi
}

run_hook_test() {
    local name="$1" expected_pattern="$2" input="$3"
    TOTAL=$((TOTAL + 1))
    local output
    output=$(CLAUDE_PLUGIN_ROOT="$(pwd)" node -e "
        const m = require('./$HOOK_SCRIPT');
        const r = m.run(process.argv[1]);
        if (typeof r === 'string') process.stdout.write(r);
        else if (r && r.stdout) process.stdout.write(r.stdout);
    " "$input" 2>/dev/null) || true

    if echo "$output" | grep -q "$expected_pattern" 2>/dev/null; then
        printf "  PASS  %s\n" "$name"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (pattern '%s' not found)\n" "$name" "$expected_pattern"
        FAIL=$((FAIL + 1))
    fi
}

# ── Setup ─────────────────────────────────────────────────────────────
mkdir -p "$MARKER_DIR"

# Save and restore any existing markers (track existence, not just content)
HAD_CLEAN=false ; HAD_SKIP=false ; HAD_PENDING=false ; HAD_BYPASS=false
PREV_CLEAN="" ; PREV_SKIP="" ; PREV_PENDING="" ; PREV_BYPASS=""
[ -f "$CLEAN_MARKER" ]    && HAD_CLEAN=true    && PREV_CLEAN=$(cat "$CLEAN_MARKER")
[ -f "$SKIP_FILE" ]       && HAD_SKIP=true     && PREV_SKIP=$(cat "$SKIP_FILE")
[ -f "$PENDING_MARKER" ]  && HAD_PENDING=true  && PREV_PENDING=$(cat "$PENDING_MARKER")
[ -f "$BYPASS_PENDING" ]  && HAD_BYPASS=true   && PREV_BYPASS=$(cat "$BYPASS_PENDING")

# ISO_STATE/MARKER_DIR/BUSDRIVER_STATE_DIR are set once at the top of this
# file (see the #667 addendum comment there) so the WHOLE suite, not only the
# #667 assertions below, runs against the isolated dir. Restoring a snapshot
# of the real log was tried and rejected: the restore would clobber any event
# another session appended while the suite was running.

cleanup() {
    rm -rf "$GH_STUBDIR" "$ISO_STATE" "$ISO_STATE-real" 2>/dev/null || true
    rm -f "$ISO_STATE" 2>/dev/null || true
    rm -f "$CLEAN_MARKER" "$SKIP_FILE" "$PENDING_MARKER" "$BYPASS_PENDING"
    [ "$HAD_CLEAN" = true ]   && printf '%s' "$PREV_CLEAN"   > "$CLEAN_MARKER"   || true
    [ "$HAD_SKIP" = true ]    && printf '%s' "$PREV_SKIP"    > "$SKIP_FILE"      || true
    [ "$HAD_PENDING" = true ] && printf '%s' "$PREV_PENDING" > "$PENDING_MARKER" || true
    [ "$HAD_BYPASS" = true ]  && printf '%s' "$PREV_BYPASS"  > "$BYPASS_PENDING" || true
}
trap cleanup EXIT

# Start clean
rm -f "$CLEAN_MARKER" "$SKIP_FILE" "$PENDING_MARKER" "$BYPASS_PENDING"

# ═══════════════════════════════════════════════════════════════════════
# PRE-MERGE GATE TESTS
# ═══════════════════════════════════════════════════════════════════════
MERGE_INPUT='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"gh pr merge 31 --squash"}}'
NON_MERGE_INPUT='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"npm install"}}'
MERGE_WITH_CD='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"cd /tmp/repo && gh pr merge 42 --squash --delete-branch"}}'
MULTI_MERGE_INPUT='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"gh pr merge 42 --squash && gh pr merge 99 --squash"}}'
WRAPPED_BASH_C='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"bash -c \"gh pr merge 42 --squash && gh pr merge 99 --squash\""}}'
WRAPPED_SUBSHELL='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"(gh pr merge 42 --squash; gh pr merge 99 --squash)"}}'
# Claude Code always sends an absolute cwd; the gate blocks without one (#912).
for _v in MERGE_INPUT NON_MERGE_INPUT MERGE_WITH_CD MULTI_MERGE_INPUT WRAPPED_BASH_C WRAPPED_SUBSHELL; do
    printf -v "$_v" '%s' "$(jq -c --arg c "$PWD" '.cwd = $c' <<<"${!_v}")"
done

echo "── pre-merge-gate ──────────────────────────────────────────"

# 1. Block without marker
run_gate_test "blocks gh pr merge without marker" "block" "$MERGE_INPUT"

# 2. Allow with fresh marker
write_marker 31
run_gate_test "allows gh pr merge with fresh marker" "allow" "$MERGE_INPUT"
rm -f "$CLEAN_MARKER"

# 2.1 #1167: the marker is honoured only as a regular file the repo does not carry.
gate_reason() { # <input> -> the block reason, or empty
    # A reason counts only on a real deny: both decision fields must say so.
    printf '%s' "$1" | bash "$GATE_SCRIPT" 2>/dev/null \
      | jq -r 'select(.decision == "block" and .hookSpecificOutput.permissionDecision == "deny") | .reason // empty' 2>/dev/null
}
expect_reason() { # <name> <input> <substring>
    TOTAL=$((TOTAL + 1))
    local r; r=$(gate_reason "$2")
    if [[ "$r" == *"$3"* ]]; then printf "  PASS  %s\n" "$1"; PASS=$((PASS + 1))
    else printf "  FAIL  %s (reason: %s)\n" "$1" "${r:0:200}"; FAIL=$((FAIL + 1)); fi
}
LINK_TARGET="$(mktemp)"
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$LINK_TARGET"
ln -s "$LINK_TARGET" "$CLEAN_MARKER"
run_gate_test "blocks a symlinked marker even when its target is valid (#1167)" "block" "$MERGE_INPUT"
expect_reason "  ...with the symlink message" "$MERGE_INPUT" "is a symlink"
rm -f "$CLEAN_MARKER" "$LINK_TARGET"
ln -s "$MARKER_DIR/no-such-target" "$CLEAN_MARKER"
expect_reason "blocks a dangling symlinked marker with the symlink message (#1167)" "$MERGE_INPUT" "is a symlink"
rm -f "$CLEAN_MARKER"
# The marker reached through a symlinked state dir: the leaf is a regular file, the dir is not.
SDIR_REAL="$(mktemp -d)"
mv "$MARKER_DIR" "$MARKER_DIR.real-$$" 2>/dev/null || true
ln -s "$SDIR_REAL" "$MARKER_DIR"
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$SDIR_REAL/pr-grind-clean.local"
expect_reason "blocks a marker reached through a symlinked state dir (#1167)" "$MERGE_INPUT" "without following a symlink"
rm -f "$MARKER_DIR"; rm -rf "$SDIR_REAL"
mv "$MARKER_DIR.real-$$" "$MARKER_DIR" 2>/dev/null || mkdir -p "$MARKER_DIR"
expect_reason "the no-marker block names the writer, not a hand write (#1167)" "$MERGE_INPUT" "scripts/pr-grind-clean-marker.sh"
# A valid first line followed by more than 4096 bytes is not a marker (never parsed from a prefix).
{ printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT"; head -c 4200 /dev/zero | tr '\0' x; } > "$CLEAN_MARKER"
expect_reason "blocks a marker longer than 4096 bytes (#1167)" "$MERGE_INPUT" "could not be read as a regular file"
rm -f "$CLEAN_MARKER"
# A marker the repository itself carries: committed in a scratch repo, then the gate run there.
TRK="$(mktemp -d)"
git -C "$TRK" -c init.defaultBranch=main init -q
mkdir -p "$TRK/$MARKER_DIR"
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$TRK/$MARKER_DIR/pr-grind-clean.local"
git -C "$TRK" add -f "$MARKER_DIR/pr-grind-clean.local"
git -C "$TRK" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm marker
TRK_INPUT=$(jq -c --arg c "$TRK" '.cwd = $c' <<<"$MERGE_INPUT")
expect_reason "blocks a marker committed in the repository (#1167)" "$TRK_INPUT" "tracked by the repository"
rm -rf "$TRK"
# An UNTRACKED marker: passes the provenance check, until a submodule appears under the state dir.
TRK="$(mktemp -d)"
git -C "$TRK" -c init.defaultBranch=main init -q
git -C "$TRK" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
mkdir -p "$TRK/$MARKER_DIR"
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$TRK/$MARKER_DIR/pr-grind-clean.local"
TRK_INPUT=$(jq -c --arg c "$TRK" '.cwd = $c' <<<"$MERGE_INPUT")
run_gate_test "an untracked marker with no submodule is honoured (#1167)" "allow" "$TRK_INPUT"
git -C "$TRK" update-index --add --cacheinfo "160000,$(git -C "$TRK" rev-parse HEAD),$MARKER_DIR/vendor"
expect_reason "the same untracked marker is refused once its state dir holds a submodule (#1167)" "$TRK_INPUT" "holds a submodule"
rm -rf "$TRK"

# ── 2a. #667: an AUTHORIZED merge must leave a post-hoc record ──────────
# The whole point: a merge the gate authorized and a merge the gate never saw
# (run from a shell outside the harness, where no PreToolUse hook fires) used to
# be equally traceless on the normal marker+CI path. All three allow paths now
# record, which is what makes the ABSENCE of a record evidence.
#
# Run against an ISOLATED state dir so these assertions neither read nor append
# to the operator real audit log.
ISO_LOG="$ISO_STATE/bypass-log.jsonl"
rm -rf "$ISO_STATE"; mkdir -p "$ISO_STATE"
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$ISO_STATE/pr-grind-clean.local"

TOTAL=$((TOTAL + 1))
BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" >/dev/null 2>&1 || true
ISO_RECORDS=$(grep -c '"event":"pr-grind-clean-merge"' "$ISO_LOG" 2>/dev/null) || ISO_RECORDS=0
ISO_LINE=$(cat "$ISO_LOG" 2>/dev/null || true)
if [[ "$ISO_RECORDS" -eq 1 ]] \
   && printf '%s' "$ISO_LINE" | grep -q '"pr":"31"' \
   && printf '%s' "$ISO_LINE" | grep -q "\"head\":\"$GH_STUB_HEAD_OID_DEFAULT\""; then
    printf "  PASS  logs pr-grind-clean-merge with PR + reviewed head on an authorized merge (#667)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  logs pr-grind-clean-merge with PR + reviewed head on an authorized merge (#667) (got: %s)\n" "$ISO_LINE"
    FAIL=$((FAIL + 1))
fi

# 2a-neg. A BLOCKED merge must write nothing — otherwise a record would prove
# only that a merge was attempted, not that it was authorized. Assert the
# block decision itself, not just the unchanged line count — an unchanged
# count alone also passes if the gate wrongly ALLOWED and wrote nothing,
# which is the failure mode this PR exists to remove (CodeRabbit, PR #718).
TOTAL=$((TOTAL + 1))
rm -f "$ISO_STATE/pr-grind-clean.local"
ISO_LINES_BEFORE=$(wc -l < "$ISO_LOG" 2>/dev/null || echo 0)
NEG_OUT=$(BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" 2>/dev/null || true)
ISO_LINES_AFTER=$(wc -l < "$ISO_LOG" 2>/dev/null || echo 0)
if [[ "$ISO_LINES_AFTER" -eq "$ISO_LINES_BEFORE" ]] \
   && printf '%s' "$NEG_OUT" | grep -q '"block"'; then
    printf "  PASS  writes no record when the merge is blocked (#667)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  writes no record when the merge is blocked (#667)\n"
    FAIL=$((FAIL + 1))
fi

# 2a-fc. The record IS the authorization evidence, so an unrecordable
# authorization must BLOCK rather than merge unlogged — otherwise one swallowed
# write makes an absent record meaningless on every path.
#
# chmod cannot create an unwritable directory for root (DAC override), so under
# root this arm would "pass" without ever exercising the failure. Announce the
# skip rather than bank a vacuous PASS. The symlink arm below needs no
# permission trick and runs either way.
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$ISO_STATE/pr-grind-clean.local"
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    printf "  SKIP  blocks when the authorization record cannot be written (#667) — running as root, chmod cannot make the dir unwritable\n"
else
    TOTAL=$((TOTAL + 1))
    rm -f "$ISO_LOG"
    chmod 0555 "$ISO_STATE"
    FC_OUT=$(BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" 2>/dev/null || true)
    chmod 0755 "$ISO_STATE"
    if printf '%s' "$FC_OUT" | grep -q '"block"' \
       && printf '%s' "$FC_OUT" | grep -q 'could not be durably recorded'; then
        printf "  PASS  blocks when the authorization record cannot be written (#667 fail-closed)\n"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  blocks when the authorization record cannot be written (#667 fail-closed) (got: %s)\n" "$FC_OUT"
        FAIL=$((FAIL + 1))
    fi
fi

# 2a-sym. A symlinked audit log is the general defeat of the whole invariant:
# `>>` follows it, so a link to /dev/null makes every write "succeed" while
# recording nothing. `.claude/` is only gitignored, so a TRACKED symlink at that
# path materializes on checkout — the gated party controlling the gate's input.
TOTAL=$((TOTAL + 1))
rm -f "$ISO_LOG"
ln -s /dev/null "$ISO_LOG"
SYM_OUT=$(BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" 2>/dev/null || true)
rm -f "$ISO_LOG"
if printf '%s' "$SYM_OUT" | grep -q '"block"' \
   && printf '%s' "$SYM_OUT" | grep -q 'could not be durably recorded'; then
    printf "  PASS  blocks when the audit log is a symlink (#667 fail-closed)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  blocks when the audit log is a symlink (#667 fail-closed) (got: %s)\n" "$SYM_OUT"
    FAIL=$((FAIL + 1))
fi

# 2a-symdir. The case a shell `-L` test on the LEAF could never catch: the state
# DIRECTORY itself is a symlink, so a plain redirect would follow it and land the
# record outside the named dir. The hardened writer walks every component with
# O_NOFOLLOW.
TOTAL=$((TOTAL + 1))
rm -rf "$ISO_STATE" "$ISO_STATE-real"
mkdir -p "$ISO_STATE-real"
ln -s "$ISO_STATE-real" "$ISO_STATE"
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$ISO_STATE/pr-grind-clean.local"
SYMDIR_OUT=$(BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" 2>/dev/null || true)
# Since #1167 the marker read itself refuses a symlinked state dir, earlier than the audit
# append, so either fail-closed message is the expected block.
if printf '%s' "$SYMDIR_OUT" | grep -q '"block"' \
   && printf '%s' "$SYMDIR_OUT" | grep -qE 'could not be durably recorded|without following a symlink'; then
    printf "  PASS  blocks when the state dir itself is a symlink (#667 fail-closed)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  blocks when the state dir itself is a symlink (#667 fail-closed) (got: %s)\n" "$SYMDIR_OUT"
    FAIL=$((FAIL + 1))
fi
rm -f "$ISO_STATE"
rm -rf "$ISO_STATE" "$ISO_STATE-real"
# ISO_STATE doubles as MARKER_DIR for the rest of the suite (see the #667
# addendum at the top of this file) — recreate it so the write_marker calls
# below don't fail against a directory the symlink arm just removed.
mkdir -p "$MARKER_DIR"

# 2a-skip. #719: skip allow path must leave a skip-pr-grind-claimed record.
rm -f "$ISO_STATE/pr-grind-clean.local" "$ISO_STATE/.merge-bypass-pending.local" "$ISO_LOG"
touch "$ISO_STATE/skip-pr-grind.local"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$ISO_STATE/skip-pr-grind.local" 2>/dev/null \
    || touch -d "2 minutes ago" "$ISO_STATE/skip-pr-grind.local" 2>/dev/null \
    || true
TOTAL=$((TOTAL + 1))
SKIP_EC=0
SKIP_OUT=$(BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" 2>/dev/null) && SKIP_EC=0 || SKIP_EC=$?
SKIP_RECORDS=$(grep -c '"event":"skip-pr-grind-claimed"' "$ISO_LOG" 2>/dev/null) || SKIP_RECORDS=0
SKIP_LINE=$(grep '"event":"skip-pr-grind-claimed"' "$ISO_LOG" 2>/dev/null || true)
if [[ "$SKIP_RECORDS" -eq 1 ]] \
   && [[ "$SKIP_EC" -eq 0 ]] \
   && printf '%s' "$SKIP_LINE" | grep -q '"pr":"31"}' \
   && ! printf '%s' "$SKIP_OUT" | grep -q '"block"'; then
    printf "  PASS  logs skip-pr-grind-claimed with PR on an authorized skip-path merge (#719)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  logs skip-pr-grind-claimed with PR on an authorized skip-path merge (#719) (got: %s)\n" "$SKIP_LINE"
    FAIL=$((FAIL + 1))
fi
rm -f "$ISO_STATE/skip-pr-grind.local" "$ISO_STATE/.merge-bypass-pending.local" "$ISO_LOG"

# 2a-boot. #719: bootstrap allow path must leave a bootstrap-merge record.
# GH_STUB_DIFF names one hooks/gate-scripts/ file; the existing pr-checks stub already passes.
TOTAL=$((TOTAL + 1))
BOOT_EC=0
BOOT_OUT=$(GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" \
    BUSDRIVER_STATE_DIR="$ISO_STATE" bash "$GATE_SCRIPT" <<<"$MERGE_INPUT" 2>/dev/null) && BOOT_EC=0 || BOOT_EC=$?
BOOT_RECORDS=$(grep -c '"event":"bootstrap-merge"' "$ISO_LOG" 2>/dev/null) || BOOT_RECORDS=0
BOOT_LINE=$(grep '"event":"bootstrap-merge"' "$ISO_LOG" 2>/dev/null || true)
if [[ "$BOOT_RECORDS" -eq 1 ]] \
   && [[ "$BOOT_EC" -eq 0 ]] \
   && printf '%s' "$BOOT_LINE" | grep -q '"pr":"31","' \
   && printf '%s' "$BOOT_LINE" | grep -q '"gate_files":1}' \
   && ! printf '%s' "$BOOT_OUT" | grep -q '"block"'; then
    printf "  PASS  logs bootstrap-merge with PR + gate_files on an authorized bootstrap merge (#719)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  logs bootstrap-merge with PR + gate_files on an authorized bootstrap merge (#719) (got: %s)\n" "$BOOT_LINE"
    FAIL=$((FAIL + 1))
fi
rm -f "$ISO_LOG" "$ISO_STATE/skip-pr-grind.local" "$ISO_STATE/.merge-bypass-pending.local"

# ── 2a-1406. The checks counted are the marker commit's own (#1406) ───
# `gh pr checks` rows name no commit, so a head that moved A->B->A between the head read
# and the checks read could have B's results counted for A. The gate reads the checks of
# the marker's commit. GH_STUB_ROLLUP_FAIL adds a failure to that commit's own checks only,
# which the PR-relative `pr checks` rows (green) do not show.
R1406=$(mktemp -d) || R1406=""
if [[ -z "$R1406" || ! -d "$R1406" ]]; then echo "mktemp failed" >&2; exit 1; fi
write_marker 31
GH_STUB_ROLLUP_LOG="$R1406/asked" run_gate_test "allows when the marker commit's own checks pass (#1406)" "allow" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ "$(cat "$R1406/asked" 2>/dev/null)" = "$GH_STUB_HEAD_OID_DEFAULT" ]; then
    PASS=$((PASS + 1)); printf "  PASS  reads the checks of the marker's commit, once (#1406)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  reads the checks of the marker's commit, once (#1406) (asked: %s)\n" "$(tr '\n' ' ' < "$R1406/asked" 2>/dev/null)"
fi
write_marker 31
GH_STUB_ROLLUP_FAIL="$GH_STUB_HEAD_OID_DEFAULT" \
    run_gate_test "blocks when the marker commit's own check fails though the PR view is green (#1406)" "block" "$MERGE_INPUT"
write_marker 31
GH_STUB_ROLLUP=ERR run_gate_test "blocks when the marker commit's checks cannot be read (#1406)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ -f "$CLEAN_MARKER" ]; then
    PASS=$((PASS + 1)); printf "  PASS  keeps the marker when the checks cannot be read (#1406)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  keeps the marker when the checks cannot be read (#1406)\n"
fi
# Bootstrap path (no marker in ISO_STATE): the live head's own checks decide.
# The read-error case above keeps its marker, which would send these through the marker path.
rm -f "$CLEAN_MARKER"
: > "$R1406/asked"
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" \
GH_STUB_ROLLUP_LOG="$R1406/asked" GH_STUB_ROLLUP_FAIL="$GH_STUB_HEAD_OID_DEFAULT" GH_STUB_COMPARE_LOG="$R1406/compare" \
    run_gate_test "bootstrap path: the head commit's own failing check blocks (#1406)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ "$(cat "$R1406/compare" 2>/dev/null)" = "repos/{owner}/{repo}/compare/0123456789abcdef0123456789abcdef01234567...$GH_STUB_HEAD_OID_DEFAULT" ]; then
    PASS=$((PASS + 1)); printf "  PASS  bootstrap path compares the base tip with the head commit (#1406)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  bootstrap path compares the base tip with the head commit (#1406) (asked: %s)\n" "$(tr '\n' ' ' < "$R1406/compare" 2>/dev/null)"
fi
TOTAL=$((TOTAL + 1))
if [ "$(cat "$R1406/asked" 2>/dev/null)" = "$GH_STUB_HEAD_OID_DEFAULT" ]; then
    PASS=$((PASS + 1)); printf "  PASS  bootstrap path reads the checks of the PR's head commit (#1406)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  bootstrap path reads the checks of the PR's head commit (#1406) (asked: %s)\n" "$(tr '\n' ' ' < "$R1406/asked" 2>/dev/null)"
fi
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_ROLLUP=ERR \
    run_gate_test "bootstrap path: an unreadable check read blocks (#1406)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
_rl_out=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
    | BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_ROLLUP=ERR bash "$GATE_SCRIPT" 2>/dev/null || true)
if grep -q 'could not be read, or the head moved' <<<"$_rl_out"; then
    PASS=$((PASS + 1)); printf "  PASS  bootstrap path: an unreadable check read names the read (#1406)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  bootstrap path: an unreadable check read names the read (#1406) (got: %s)\n" "$_rl_out"
fi
# The head-check read needs jq, which main's gate did not: a host without it gets a block
# that names jq, on both allow paths. NOJQ holds every command on PATH except jq.
NOJQ="$R1406/nojq"; mkdir -p "$NOJQ"
# One process for the links: a PATH can hold thousands of commands.
python3 - "$NOJQ" <<'PY' || { echo "could not build the no-jq PATH" >&2; exit 1; }
import os, sys
dst = sys.argv[1]
for d in os.environ.get("PATH", "").split(os.pathsep):
    try:
        names = os.listdir(d)
    except OSError:
        continue
    for n in names:
        p = os.path.join(d, n)
        if n == "jq" or os.path.lexists(os.path.join(dst, n)) or not (os.path.isfile(p) and os.access(p, os.X_OK)):
            continue
        os.symlink(p, os.path.join(dst, n))
PY
_JQ=$(command -v jq)
nojq_check() { # <name> [VAR=value ...]: the gate, without jq, must block naming jq
    local name=$1 r; shift
    TOTAL=$((TOTAL + 1))
    r=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
        | env "$@" STUB_JQ="$_JQ" PATH="$NOJQ" bash "$GATE_SCRIPT" 2>/dev/null \
        | jq -r 'select(.decision == "block") | .reason // empty' 2>/dev/null)
    if [[ "$r" == *"jq is not installed"* ]]; then PASS=$((PASS + 1)); printf "  PASS  %s\n" "$name"
    else FAIL=$((FAIL + 1)); printf "  FAIL  %s (reason: %s)\n" "$name" "${r:0:200}"; fi
}
write_marker 31
nojq_check "marker path: no jq blocks and names jq (#1406)"
rm -f "$CLEAN_MARKER"
nojq_check "bootstrap path: no jq blocks and names jq (#1406)" BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh"
# A push lands while the checks are read: the head is no longer the commit whose checks
# passed, so neither path may authorize the merge on them.
write_marker 31
GH_STUB_MOVE_FILE="$R1406/moved" GH_STUB_MOVED_TO="9999999999888888888877777777776666666666" \
    run_gate_test "blocks when the head moves while the marker commit's checks are read (#1406)" "block" "$MERGE_INPUT"
rm -f "$R1406/moved" "$CLEAN_MARKER"
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" \
GH_STUB_MOVE_FILE="$R1406/moved" GH_STUB_MOVED_TO="9999999999888888888877777777776666666666" \
    run_gate_test "bootstrap path: blocks when the head moves while its checks are read (#1406)" "block" "$MERGE_INPUT"
rm -f "$R1406/moved"
# The head moves while the diff is read: the diff then belongs to the old head, so the
# checks must too, and the head read after them no longer matches (#1406).
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" \
GH_STUB_MOVE_ON_DIFF="$R1406/moved-on-diff" GH_STUB_MOVED_TO="9999999999888888888877777777776666666666" \
    run_gate_test "bootstrap path: blocks when the head moves after the diff is read (#1406)" "block" "$MERGE_INPUT"
# The PR-relative diff names a gate file, but the head commit's own changes do not.
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_COMPARE_DIFF="" \
    run_gate_test "bootstrap path: eligibility comes from the head commit's own changes (#1406)" "block" "$MERGE_INPUT"
# A filename holding a newline does not pass for a gate file.
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_COMPARE_JSON='{"files":[{"filename":"docs/a\nhooks/gate-scripts/x.sh"}]}' \
    run_gate_test "bootstrap path: a filename with a newline is not a gate file (#1406)" "block" "$MERGE_INPUT"
# Only hooks/hooks.json itself counts, not a name that starts with it.
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/hooks.json.bak" \
    run_gate_test "bootstrap path: hooks/hooks.json.bak is not a gate file (#1406)" "block" "$MERGE_INPUT"
# A head read split over two lines is not a head commit.
BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" \
GH_STUB_HEAD_OID=$'deadbeef00112233445566778899\naabbccddeeff' \
    run_gate_test "bootstrap path: a head read split over two lines blocks (#1406)" "block" "$MERGE_INPUT"
# A files field that is not a list of named files is an unreadable compare, named as such.
for _fo_json in '{"files":{"x":{"filename":"hooks/gate-scripts/x.sh"}}}' '{"files":[{"filename":"hooks/gate-scripts/x.sh"},{}]}' \
    '{"files":[{"filename":"hooks/gate-scripts/x.sh"},{"filename":""}]}'; do
    TOTAL=$((TOTAL + 1))
    _fo_out=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
        | BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_COMPARE_JSON="$_fo_json" bash "$GATE_SCRIPT" 2>/dev/null || true)
    if grep -q '"decision": *"block"' <<<"$_fo_out" && grep -q 'could not be read from GitHub' <<<"$_fo_out"; then
        PASS=$((PASS + 1)); printf "  PASS  bootstrap path: %s is an unreadable compare (#1406)\n" "$_fo_json"
    else
        FAIL=$((FAIL + 1)); printf "  FAIL  bootstrap path: %s is an unreadable compare (#1406) (got: %s)\n" "$_fo_json" "$_fo_out"
    fi
done
# The head commit's changes cannot be read: block, and say so.
TOTAL=$((TOTAL + 1))
_cmp_out=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
    | BUSDRIVER_STATE_DIR="$ISO_STATE" GH_STUB_COMPARE_JSON=ERR bash "$GATE_SCRIPT" 2>/dev/null || true)
if grep -q '"decision": *"block"' <<<"$_cmp_out" && grep -q 'could not be read from GitHub' <<<"$_cmp_out"; then
    PASS=$((PASS + 1)); printf "  PASS  bootstrap path: an unreadable compare blocks and names the read (#1406)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  bootstrap path: an unreadable compare blocks and names the read (#1406) (got: %s)\n" "$_cmp_out"
fi
rm -rf "$R1406"; rm -f "$ISO_LOG" "$ISO_STATE/skip-pr-grind.local" "$ISO_STATE/.merge-bypass-pending.local"

# ── 2b-2e. Marker must authorize the COMMIT, not just the PR (#505) ──────
# Regression: a marker written when the grind converged stayed valid for 2h, so a
# push landing after convergence let `gh pr merge <same PR>` merge a commit no
# reviewer ack had covered (chrisyau.me#181 merged 5 unresolved bot threads that
# were posted on a HEAD pushed 6 min AFTER the grind's last validated commit).
# All four arms below must BLOCK; test 2 above is the matching-SHA allow arm, so
# the guard is pinned in both directions.

# 2b. Marker SHA is for a different commit than the PR's current HEAD.
write_marker 31 "9999999999888888888877777777776666666666"
run_gate_test "blocks when PR HEAD moved since grind (marker SHA != live HEAD)" "block" "$MERGE_INPUT"
# ...and the now-worthless marker must be removed, not left to authorize a retry.
TOTAL=$((TOTAL + 1))
if [ ! -f "$CLEAN_MARKER" ]; then
    PASS=$((PASS + 1)); printf "  PASS  removes marker whose SHA no longer matches HEAD\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  removes marker whose SHA no longer matches HEAD\n"
fi
rm -f "$CLEAN_MARKER"

# 2c. Pre-#505 marker (bare PR number, no SHA) cannot prove which commit was
#     reviewed → fail-closed rather than grandfathered in.
echo "31" > "$CLEAN_MARKER"
run_gate_test "blocks legacy bare-PR-number marker (no head SHA)" "block" "$MERGE_INPUT"
rm -f "$CLEAN_MARKER"

# 2d. Truncated/short SHA is not accepted as a commit identity.
write_marker 31 "10090de5"
run_gate_test "blocks marker with abbreviated (non-40-char) head SHA" "block" "$MERGE_INPUT"
rm -f "$CLEAN_MARKER"

# 2e1. Hex is accepted case-insensitively, so it must COMPARE case-insensitively —
#      an uppercase marker must not read as "HEAD moved" and delete a valid marker.
printf '31 %s\n' "$(printf '%s' "$GH_STUB_HEAD_OID_DEFAULT" | tr 'a-f' 'A-F')" > "$CLEAN_MARKER"
run_gate_test "allows an uppercase-hex marker matching the same head" "allow" "$MERGE_INPUT"
rm -f "$CLEAN_MARKER"

# 2e2. A truncated-but-hex live OID is a VERIFICATION failure, not a staleness
#      verdict. It must not reach the authoritative comparison, which would delete
#      a perfectly valid marker on a bogus "HEAD moved".
GH_STUB_HEAD_OID="1111111" write_marker 31
GH_STUB_HEAD_OID="1111111" run_gate_test "blocks on a truncated (non-40-char) live head OID" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ -f "$CLEAN_MARKER" ]; then
    PASS=$((PASS + 1)); printf "  PASS  preserves marker when live OID is truncated (verification failure)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  preserves marker when live OID is truncated\n"
fi
rm -f "$CLEAN_MARKER"

# 2e. Head OID unresolvable (auth/network failure) → block, and PRESERVE the
#     marker: the grind was valid, only the verification call failed.
GH_STUB_HEAD_OID="" write_marker 31
GH_STUB_HEAD_OID="" run_gate_test "blocks when PR head SHA cannot be resolved" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ -f "$CLEAN_MARKER" ]; then
    PASS=$((PASS + 1)); printf "  PASS  preserves marker when head-SHA lookup fails (verification error, not staleness)\n"
else
    FAIL=$((FAIL + 1)); printf "  FAIL  preserves marker when head-SHA lookup fails\n"
fi
rm -f "$CLEAN_MARKER"

# ── 2i. #1210: which checks count comes from the BASE branch's lock on GitHub ──
# The local checkout's lock is whatever is checked out (an unmerged edit, another
# branch); the base branch's copy is reviewed code. Each case proves the gate read
# the base copy by giving the two copies different verdicts.
LOCK_FIX=$(mktemp -d)
_req_rows() {  # every name this checkout's lock requires, passing
    python3 -c 'import json; [print(c["name"]+"\tpass\t1s\thttps://x") for c in json.load(open(".github/required-checks.lock"))["required"]]'
}
printf '%s' '{"required":[{"name":"shellcheck"},{"name":"extra-base-check"}]}' > "$LOCK_FIX/extra.lock"
printf '%s' '{"required":[{"name":"shellcheck"}]}' > "$LOCK_FIX/narrow.lock"
ALL_LOCAL_PASS=$(_req_rows)

# 2i-1. The base requires a check the local lock does not list, and it fails:
# the local allowlist would ignore it; the base one blocks.
write_marker 31
GH_STUB_BASE_LOCK="$LOCK_FIX/extra.lock" \
GH_STUB_CHECKS="$ALL_LOCAL_PASS"$'\n'"extra-base-check"$'\t'"fail"$'\t'"1s"$'\t'"https://x" \
    run_gate_test "base lock's extra required check failing → block (#1210)" "block" "$MERGE_INPUT"
# 2i-2. Reverse direction: a check only the LOCAL lock requires fails while every
# check the base requires passes → allow, because the base decides.
write_marker 31
GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" \
GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x\ncommitlint\tfail\t1s\thttps://x' \
    run_gate_test "check only the local lock requires failing → allow (#1210)" "allow" "$MERGE_INPUT"
# 2i-3. The base lock cannot be read → block, marker preserved.
write_marker 31
GH_STUB_BASE_LOCK=ERR run_gate_test "base lock unreadable → block (#1210)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ -f "$CLEAN_MARKER" ]; then
    printf "  PASS  base lock unreadable preserves the marker (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  base lock unreadable removed the marker (#1210)\n"; FAIL=$((FAIL + 1))
fi
# 2i-4. No lock on the base (404) → `all` mode: any non-advisory failure blocks,
# including one no lock names; all passing allows.
write_marker 31
GH_STUB_BASE_LOCK=404 GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x\nunlisted\tfail\t1s\thttps://x' \
    run_gate_test "no base lock, unlisted check failing → block (#1210)" "block" "$MERGE_INPUT"
write_marker 31
GH_STUB_BASE_LOCK=404 GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x\nCodeScene Code Health Review\tfail\t1s\thttps://x' \
    run_gate_test "no base lock, only advisory failing → allow (#1210)" "allow" "$MERGE_INPUT"
# 2i-4b. A 404 that a listing of the same ref cannot confirm (a token that cannot
# read contents also gets 404) is not "no lock" → block.
write_marker 31
GH_STUB_BASE_LOCK=404-noaccess GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' \
    run_gate_test "unconfirmed 404 for the base lock → block (#1210)" "block" "$MERGE_INPUT"
write_marker 31
GH_STUB_BASE_LOCK=404-listfail GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' \
    run_gate_test "404 whose listing printed array but failed → block (#1210)" "block" "$MERGE_INPUT"
# 2i-4c. A relative TMPDIR still reads the lock into the right directory, even
# when the hook process runs outside the repository it names in `cwd`.
write_marker 31
TOTAL=$((TOTAL + 1))
case "$GATE_SCRIPT" in /*) _gate_abs=$GATE_SCRIPT ;; *) _gate_abs=$PWD/$GATE_SCRIPT ;; esac
_in=$(jq -c --arg c "$PWD" '.cwd = $c' <<<"$MERGE_INPUT")
mkdir -p "$LOCK_FIX/rel"
_out=$(cd "$LOCK_FIX" && TMPDIR=rel GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" \
    GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x\ncommitlint\tfail\t1s\thttps://x' \
    bash "$_gate_abs" <<<"$_in" 2>/dev/null) && _rc=0 || _rc=$?
if [[ "$_rc" -eq 0 ]] && ! grep -q '"block"' <<<"$_out"; then
    printf "  PASS  relative TMPDIR outside the repo still reads the base lock (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  relative TMPDIR outside the repo (#1210) (got: %s)\n" "$_out"; FAIL=$((FAIL + 1))
fi
# 2i-4d. No lock directory outlives the hook, on allow or on block.
_tw="$LOCK_FIX/tmpwatch"; mkdir -p "$_tw"
write_marker 31
TMPDIR="$_tw" GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' \
    run_gate_test "lock dir run (allow) (#1210)" "allow" "$MERGE_INPUT"
write_marker 31
TMPDIR="$_tw" GH_STUB_BASE_LOCK="$LOCK_FIX/extra.lock" \
GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x\nextra-base-check\tfail\t1s\thttps://x' \
    run_gate_test "lock dir run (block) (#1210)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ -z "$(ls -A "$_tw")" ]; then
    printf "  PASS  no lock directory left behind (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  lock directory left behind (#1210): %s\n" "$(ls -A "$_tw")"; FAIL=$((FAIL + 1))
fi
# 2i-5. A base commit that is not a full OID, or none at all → block.
for _bad in '0123456' 'g123456789abcdef0123456789abcdef01234567' 'main'; do
    write_marker 31
    GH_STUB_BASE_REF="$_bad" run_gate_test "base OID '$_bad' refused → block (#1210)" "block" "$MERGE_INPUT"
done
write_marker 31
rm -f "$LOCK_FIX/checks.log"
GH_STUB_CHECKS_LOG="$LOCK_FIX/checks.log" GH_STUB_BASE_REF="" \
    run_gate_test "empty base OID refused → block (#1210)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
if [ ! -s "$LOCK_FIX/checks.log" ]; then
    printf "  PASS  an unreadable base OID blocks before reading the checks (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  an unreadable base OID still read the checks (#1210)\n"; FAIL=$((FAIL + 1))
fi
# 2i-5b. The base advances (or the PR is retargeted) while the gate reads its checks → block. Both
# bases serve a lock, so only a base read BEFORE the checks, confirmed AFTER the
# lock, catches it: reading both after the checks would see one consistent base.
write_marker 31
_rt="$LOCK_FIX/retarget"; rm -f "$_rt"
GH_STUB_RETARGET_FILE="$_rt" GH_STUB_RETARGET_TO="fedcba9876543210fedcba9876543210fedcba98" \
GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' \
    run_gate_test "base retargeted during the check read → block (#1210)" "block" "$MERGE_INPUT"
rm -f "$_rt"
# A TMPDIR that cannot hold the lock blocks and says so, not "GitHub failed".
write_marker 31
TOTAL=$((TOTAL + 1))
_td_out=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
    | TMPDIR="$LOCK_FIX/no-such-dir" GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" \
      GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' bash "$GATE_SCRIPT" 2>/dev/null || true)
if grep -q '"block"' <<<"$_td_out" && grep -q 'temporary directory' <<<"$_td_out"; then
    printf "  PASS  unusable TMPDIR blocks with a TMPDIR message (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  unusable TMPDIR message (#1210) (got: %s)\n" "$_td_out"; FAIL=$((FAIL + 1))
fi
# 2i-5c. Retargeted to ANOTHER branch that sits at the same commit, while the
# checks are read → block: the base is named by branch and tip together.
write_marker 31
_rn="$LOCK_FIX/rename"; rm -f "$_rn"
GH_STUB_RENAME_FILE="$_rn" GH_STUB_RENAME_TO="release/x" \
GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' \
    run_gate_test "base retargeted to another branch at the same tip → block (#1210)" "block" "$MERGE_INPUT"
rm -f "$_rn"
# 2i-5d. Any branch name git allows is accepted, not just main.
for _bn in 'release/2.0+hotfix' 'feat/a#b' 'develop'; do
    write_marker 31
    GH_STUB_BASE_NAME="$_bn" GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" GH_STUB_CHECKS=$'shellcheck\tpass\t1s\thttps://x' \
        run_gate_test "base branch '$_bn' resolves (#1210)" "allow" "$MERGE_INPUT"
done
write_marker 31
GH_STUB_BASE_NAME="" run_gate_test "empty base branch name → block (#1210)" "block" "$MERGE_INPUT"
# 2i-6. Both lock requests name the PR's base COMMIT, so they read one snapshot.
write_marker 31
GH_STUB_BASE_REF="fedcba9876543210fedcba9876543210fedcba98" \
    run_gate_test "lock read at the PR's own base commit → allow (#1210)" "allow" "$MERGE_INPUT"
# 2i-7. The gate pins its own helper copy (no working-tree self-resolve): run it
# from a busdriver-shaped checkout whose helper would allow everything, with a
# check the base lock requires failing. Self-resolve would exec that copy.
write_marker 31
TOTAL=$((TOTAL + 1))
_fk="$LOCK_FIX/fake-checkout"; _fks="$_fk/$(basename "$MARKER_DIR")"; mkdir -p "$_fk/scripts" "$_fks"
# The fake checkout is the merge target too (hook cwd and marker), so neither
# checkout-resolution path can reach the real helper.
printf '%s %s\n' 31 "$GH_STUB_HEAD_OID_DEFAULT" > "$_fks/pr-grind-clean.local"
git -C "$_fk" init -q || { echo "fixture: git init failed" >&2; exit 1; }
git -C "$_fk" remote add origin https://github.com/chris-yyau/busdriver.git || { echo "fixture: remote add failed" >&2; exit 1; }
# Literal source: the sentinel sits beside scripts/, found from the helper's own path.
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/bash' 'touch "$(dirname "$0")/../ran"' 'echo "0 0 all 1"' > "$_fk/scripts/relevant-check-status.sh"
_in=$(jq -c --arg c "$_fk" '.cwd = $c' <<<"$MERGE_INPUT")
# The variable is set to 0 here so only the gate's own pin can disable self-resolve.
_out=$(cd "$_fk" && BUSDRIVER_DISABLE_RELEVANT_CHECK_SELF_RESOLVE=0 \
    GH_STUB_BASE_LOCK="$LOCK_FIX/narrow.lock" GH_STUB_CHECKS=$'shellcheck\tfail\t1s\thttps://x' \
    bash "$_gate_abs" <<<"$_in" 2>/dev/null) && _rc=0 || _rc=$?
# The block must be the failing required check, returned cleanly, not an earlier failure.
if [[ -e "$_fk/ran" ]]; then
    printf "  FAIL  gate ran the checkout's working-tree helper (#1210)\n"; FAIL=$((FAIL + 1))
elif [[ "$_rc" -eq 0 ]] && jq -e '.decision == "block" and (.reason | contains("required CI checks (per .github/required-checks.lock) are FAILING"))' <<<"$_out" >/dev/null 2>&1; then
    printf "  PASS  gate never runs the checkout's working-tree helper (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  self-resolve fixture: expected the failing-check block with exit 0 (#1210) (rc=%s got: %s)\n" "$_rc" "$_out"; FAIL=$((FAIL + 1))
fi
# 2i-8. Bootstrap path (a gate-file PR, no marker): an unreadable base lock no
# longer lets the CI-green bootstrap allow through.
rm -f "$CLEAN_MARKER"
GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_BASE_LOCK=ERR \
    run_gate_test "bootstrap path, base lock unreadable → block (#1210)" "block" "$MERGE_INPUT"
TOTAL=$((TOTAL + 1))
_bs_out=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
    | GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_BASE_LOCK=ERR bash "$GATE_SCRIPT" 2>/dev/null || true)
if grep -q 'could not be read from its base branch' <<<"$_bs_out"; then
    printf "  PASS  bootstrap lock failure names the lock read, not a missing grind (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  bootstrap lock failure message (#1210) (got: %s)\n" "$_bs_out"; FAIL=$((FAIL + 1))
fi
GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" \
    run_gate_test "bootstrap path, base lock readable and CI green → allow (#1210)" "allow" "$MERGE_INPUT"
# A retarget during the diff that qualified the PR is caught too: the base is
# read before the diff and confirmed after the lock (both bases serve a lock).
_rtd="$LOCK_FIX/retarget-diff"; rm -f "$_rtd"
GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_RETARGET_ON_DIFF="$_rtd" \
GH_STUB_RETARGET_TO="fedcba9876543210fedcba9876543210fedcba98" \
    run_gate_test "bootstrap path, base retargeted during the diff → block (#1210)" "block" "$MERGE_INPUT"
rm -f "$_rtd"
_rn="$LOCK_FIX/rename"; rm -f "$_rn"
GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" GH_STUB_RENAME_FILE="$_rn" GH_STUB_RENAME_TO="release/x" \
    run_gate_test "bootstrap path, base retargeted to another branch → block (#1210)" "block" "$MERGE_INPUT"
rm -f "$_rn"
rm -f "$CLEAN_MARKER"
_td_out=$(jq -c --arg c "$PWD" '.cwd //= $c' <<<"$MERGE_INPUT" \
    | TMPDIR="$LOCK_FIX/no-such-dir" GH_STUB_DIFF="hooks/gate-scripts/pre-merge-gate.sh" bash "$GATE_SCRIPT" 2>/dev/null || true)
TOTAL=$((TOTAL + 1))
if grep -q '"block"' <<<"$_td_out" && grep -q 'temporary directory' <<<"$_td_out"; then
    printf "  PASS  bootstrap path, unusable TMPDIR blocks with a TMPDIR message (#1210)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  bootstrap path, unusable TMPDIR message (#1210) (got: %s)\n" "$_td_out"; FAIL=$((FAIL + 1))
fi
rm -rf "$LOCK_FIX"
rm -f "$CLEAN_MARKER"

# ── 2f. Cross-repo guard is MERGE-SCOPED (#505) ──────────────────────────
# A repo/host selector on the merge itself means "PR #31" may be a different
# repo's PR, which none of this checkout's evidence (marker SHA, `gh pr checks`,
# `gh pr diff`) covers. One shape per branch of gh_pr_repo_override(): separate
# and attached -R, separate and = forms of --repo, a gh GLOBAL flag placed before
# `pr` (which really does retarget), and an env-assignment prefix.
# The marker is PRESERVED — this is a targeting refusal, not marker staleness.
for xrepo_shape in \
    'gh pr merge 31 --squash -R other/repo' \
    'gh pr merge 31 --squash -Rother/repo' \
    'gh pr merge 31 -s=t -R other/repo' \
    'gh pr merge 31 --squash --repo other/repo' \
    'gh pr merge 31 --squash --repo=other/repo' \
    'gh -R other/repo pr merge 31 --squash' \
    'GH_REPO=other/repo gh pr merge 31 --squash'
do
    write_marker 31
    run_gate_test "blocks cross-repo merge: $xrepo_shape" "block" \
        "{\"tool_name\":\"Bash\",\"toolName\":\"Bash\",\"tool_input\":{\"command\":\"$xrepo_shape\"}}"
    TOTAL=$((TOTAL + 1))
    if [ -f "$CLEAN_MARKER" ]; then
        PASS=$((PASS + 1))
        printf "  PASS  preserves marker on cross-repo refusal (%s)\n" "$xrepo_shape"
    else
        FAIL=$((FAIL + 1))
        printf "  FAIL  preserves marker on cross-repo refusal (%s)\n" "$xrepo_shape"
    fi
    rm -f "$CLEAN_MARKER"
done

# 2f2. ...and the guard must stay scoped to the MERGE's own argv. pr-grind's
#      auto-admin block runs `gh -R "$OWNER/$REPO" pr view` and `gh pr merge`
#      inside ONE fenced Bash call (skills/pr-grind/SKILL.md). ADR 0024's
#      whole-command substring test matched that sibling `-R` and rejected the
#      entire call, so pr-grind could never merge — the regression this case pins.
AUTO_ADMIN_SHAPE='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"gh -R \"$OWNER/$REPO\" pr view 31 --json mergeStateStatus -q .mergeStateStatus && gh pr merge 31 --squash --delete-branch --admin"}}'
write_marker 31
run_gate_test "allows pr-grind auto-admin shape (sibling gh -R pr view, unselected merge)" "allow" \
    "$AUTO_ADMIN_SHAPE"
rm -f "$CLEAN_MARKER"
# ...and that allow must be an authorization, not a failure to SEE the merge: the
# gate exits 0 when it recognizes no merge at all, so without the marker the very
# same command must block. Otherwise the case above passes for the wrong reason.
run_gate_test "recognizes the merge inside the auto-admin shape (blocks with no marker)" "block" \
    "$AUTO_ADMIN_SHAPE"

# 2g. The MERGE_PARSE block is a double-quoted shell string, so an unescaped
#     backtick pair inside it is COMMAND SUBSTITUTION, not prose. A comment
#     mentioning `gh -R ... pr view` really did run a stray credentialed gh on every
#     merge-gate invocation. Assert the gate never calls gh with that literal.
TOTAL=$((TOTAL + 1))
_SPYDIR=$(mktemp -d)
printf '#!/bin/sh\necho "$*" >> %s/hits\nexit 0\n' "$_SPYDIR" > "$_SPYDIR/gh"
chmod +x "$_SPYDIR/gh"
write_marker 31
printf '%s' "$MERGE_INPUT" | PATH="$_SPYDIR:$PATH" bash "$GATE_SCRIPT" >/dev/null 2>&1 || true
if grep -q -- '-R \.\.\.' "$_SPYDIR/hits" 2>/dev/null; then
    FAIL=$((FAIL + 1))
    printf "  FAIL  no stray gh call from an unescaped backtick in MERGE_PARSE\n"
else
    PASS=$((PASS + 1))
    printf "  PASS  no stray gh call from an unescaped backtick in MERGE_PARSE\n"
fi
rm -rf "$_SPYDIR"
rm -f "$CLEAN_MARKER"

# ── 2h. Auto-merge queuing guard is MERGE-SCOPED (Codex #511) ────────────
# `--auto` queues the merge for whenever GitHub's required checks/protections
# clear rather than merging immediately, so the marker's head-SHA check can be
# minutes/hours stale by the time GitHub actually merges. Block on presence,
# regardless of a valid marker. The marker is PRESERVED — this is a queuing
# refusal, not marker staleness.
for auto_shape in \
    'gh pr merge 31 --squash --auto' \
    'gh pr merge 31 -s=t --auto' \
    'gh pr merge 31 --auto --delete-branch' \
    'gh pr merge 31 --admin --auto'
do
    write_marker 31
    run_gate_test "blocks auto-merge queuing: $auto_shape" "block" \
        "{\"tool_name\":\"Bash\",\"toolName\":\"Bash\",\"tool_input\":{\"command\":\"$auto_shape\"}}"
    TOTAL=$((TOTAL + 1))
    if [ -f "$CLEAN_MARKER" ]; then
        PASS=$((PASS + 1))
        printf "  PASS  preserves marker on auto-merge refusal (%s)\n" "$auto_shape"
    else
        FAIL=$((FAIL + 1))
        printf "  FAIL  preserves marker on auto-merge refusal (%s)\n" "$auto_shape"
    fi
    rm -f "$CLEAN_MARKER"
done

# 2h2. `--disable-auto` is a DIFFERENT pflag flag name (cancels a previously
#      queued auto-merge), not a prefix/substring of `--auto` — it must NOT
#      trip the guard. A matching marker should allow normally.
write_marker 31
run_gate_test "does not block --disable-auto (distinct flag, not --auto)" "allow" \
    "{\"tool_name\":\"Bash\",\"toolName\":\"Bash\",\"tool_input\":{\"command\":\"gh pr merge 31 --squash --disable-auto\"}}"
rm -f "$CLEAN_MARKER"

# 2h3. `--auto` on a SIBLING command (not the merge itself) must not false-block —
#      same scoping requirement as the 2f2 auto-admin case above.
AUTO_SIBLING_SHAPE='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"gh pr view 31 --json title -q .title --auto && gh pr merge 31 --squash"}}'
write_marker 31
run_gate_test "allows merge when --auto sits on a sibling gh command, not the merge" "allow" \
    "$AUTO_SIBLING_SHAPE"
rm -f "$CLEAN_MARKER"

# 2h4. Same backtick-safety regression as 2g, for the new auto-merge comment
#      block: assert no stray gh call fires from an unescaped backtick.
TOTAL=$((TOTAL + 1))
_SPYDIR=$(mktemp -d)
printf '#!/bin/sh\necho "$*" >> %s/hits\nexit 0\n' "$_SPYDIR" > "$_SPYDIR/gh"
chmod +x "$_SPYDIR/gh"
write_marker 31
printf '%s' "$MERGE_INPUT" | PATH="$_SPYDIR:$PATH" bash "$GATE_SCRIPT" >/dev/null 2>&1 || true
if grep -q -- '--auto' "$_SPYDIR/hits" 2>/dev/null; then
    FAIL=$((FAIL + 1))
    printf "  FAIL  no stray gh call from an unescaped backtick in the auto-merge comment\n"
else
    PASS=$((PASS + 1))
    printf "  PASS  no stray gh call from an unescaped backtick in the auto-merge comment\n"
fi
rm -rf "$_SPYDIR"
rm -f "$CLEAN_MARKER"

# 3. Allow with skip file (must be > 30s old to pass anti-self-bypass).
#    Bug B deferred-consumption: gate should ALSO leave skip file in place
#    and write .merge-bypass-pending.local so PostToolUse can consume only on
#    confirmed merge-success.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null \
    || true
rm -f "$BYPASS_PENDING"
run_gate_test "allows gh pr merge with skip file" "allow" "$MERGE_INPUT"

# 3a. Deferred-consumption: skip file MUST still exist after gate-pass
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ]; then
    printf "  PASS  defers skip-pr-grind.local consumption (still exists post-gate)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  defers skip-pr-grind.local consumption (skip file was deleted)\n"
    FAIL=$((FAIL + 1))
fi

# 3b. Deferred-consumption: pending claim MUST be written
TOTAL=$((TOTAL + 1))
if [ -f "$BYPASS_PENDING" ]; then
    printf "  PASS  writes .merge-bypass-pending.local on gate-pass\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  writes .merge-bypass-pending.local on gate-pass\n"
    FAIL=$((FAIL + 1))
fi

# 3c. Pending claim records the merge PR number for audit
TOTAL=$((TOTAL + 1))
if [ -f "$BYPASS_PENDING" ] && grep -q '^merge_pr=31$' "$BYPASS_PENDING" 2>/dev/null; then
    printf "  PASS  pending claim records merge_pr=31\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  pending claim records merge_pr=31 (content: %s)\n" \
        "$(cat "$BYPASS_PENDING" 2>/dev/null || echo MISSING)"
    FAIL=$((FAIL + 1))
fi

rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# 4. Ignore non-merge commands
run_gate_test "ignores non-merge commands" "allow" "$NON_MERGE_INPUT"

# 5. Block with merge + cd prefix (no marker)
run_gate_test "blocks cd + gh pr merge without marker" "block" "$MERGE_WITH_CD"

# 5b. A LEADING LF embedded in an UNTRUSTED (loose-parsed) cd operand must fail
# closed even with a fresh, valid marker present. `pushd` (unlike `cd`) is only
# ever seen by the LOOSE cd parser (_cd_target_loose) feeding the untrusted_cd
# channel -- _cd_target's strict _reject_crlf guard never runs on it.
# untrusted_cd is the LAST field this hook prints, so an embedded LF cannot
# shift a LATER field, but it still SPLITS the field's own `print()` into two
# lines: `sed -n '8p'` then captures only the text BEFORE the first LF. A LF
# at the very START of the operand truncates UNTRUSTED_CD to the EMPTY STRING
# -- and gate_resolve_repo_dir treats an empty untrusted_cd exactly like "no
# untrusted cd happened at all" ([ -n "$untrusted_cd" ] guards every check),
# so the untrusted-cd defense is SILENTLY SKIPPED while bash really did `pushd`
# into an attacker-chosen directory. Verified this is a real bypass, not just
# defense-in-depth: with the untrusted_cd LF/CR guard reverted, this exact
# input flips from block to ALLOW with a fresh marker present. Zero test
# coverage for this existed prior to #511's merge with #509 (which introduced
# the untrusted_cd field and its LF-only `chr(10)` emission guard).
MERGE_WITH_LEADING_LF=$(printf '%s' '{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"pushd \"' && printf '\\n' && printf '%s' 'Q\"; gh pr merge 42 --squash --delete-branch"}}')
write_marker 42
run_gate_test "blocks leading-LF untrusted (pushd) cd operand even with fresh marker" "block" "$MERGE_WITH_LEADING_LF"
rm -f "$CLEAN_MARKER"

# 6. Non-Bash tool name → allow (not our concern)
run_gate_test "ignores non-Bash tool" "allow" \
    '{"tool_name":"Write","tool_input":{"file_path":"test.js"}}'

# 7. Stale marker (simulate by touching with old timestamp)
write_marker 31
# Touch with timestamp 3 hours ago (macOS or GNU)
TOUCH_OK=false
touch -t "$(date -v-3H '+%Y%m%d%H%M.%S')" "$CLEAN_MARKER" 2>/dev/null && TOUCH_OK=true
[ "$TOUCH_OK" = false ] && touch -d "3 hours ago" "$CLEAN_MARKER" 2>/dev/null && TOUCH_OK=true
if [ "$TOUCH_OK" = true ]; then
    run_gate_test "blocks with stale marker (>2h old)" "block" "$MERGE_INPUT"
else
    TOTAL=$((TOTAL + 1))
    printf "  SKIP  blocks with stale marker (>2h old) — touch timestamp not supported\n"
    PASS=$((PASS + 1))  # Don't fail the suite on platform limitation
fi
rm -f "$CLEAN_MARKER"

# 7c. Multi-merge guard: refuse Bash commands chaining more than one
#     gh pr merge invocation, regardless of marker/skip state.
write_marker 42  # marker WOULD authorize PR 42, but multi-merge blocks anyway
run_gate_test "blocks chained gh pr merge (multi-merge guard)" "block" "$MULTI_MERGE_INPUT"
rm -f "$CLEAN_MARKER"

# 7d. Multi-merge guard MUST also catch wrapper bypasses (bash -c, sh -c,
#     eval, subshell). Substring-count over the whole cmd, not per-segment.
write_marker 42
run_gate_test "blocks bash -c wrapped chained merges" "block" "$WRAPPED_BASH_C"
rm -f "$CLEAN_MARKER"

# 7e. Subshell-wrapped chained merges.
write_marker 42
run_gate_test "blocks (...)-subshell chained merges" "block" "$WRAPPED_SUBSHELL"
rm -f "$CLEAN_MARKER"

# 7e2. Issue #426 — writing ABOUT the gate must not trip it. The merge command
#      quoted as PROSE (an issue comment, a --body, a quoted heredoc table, a
#      test fixture's input string) is DATA the shell never executes, so the
#      gate must stay silent. Verified against real bash before pinning: a
#      SINGLE-quoted / quoted-heredoc body expands nothing (0 commands run),
#      while a double-quoted backtick genuinely does run the merge — so only
#      the inert forms belong here. No marker present, so any block these
#      produce is unambiguously the false positive, not a missing marker.
rm -f "$CLEAN_MARKER"

# Build a Bash-tool payload from a raw command string. Assigning the
# substitution to a variable first (rather than inlining it into the
# run_gate_test call) keeps its exit status visible — shellcheck SC2312.
bash_payload() {
    local _json
    _json=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1") || return 1
    printf '%s' "$_json"
}

PROSE_CASES=(
    "gh issue close 426 --comment 'registered as a PreToolUse hook on \`gh pr merge\`'"
    "gh pr comment 5 --body 'run gh pr merge then gh pr merge again'"
    "gh pr view 5 --json title"
)
for _p in "${PROSE_CASES[@]}"; do
    PAYLOAD=$(bash_payload "$_p")
    run_gate_test "ignores merge quoted as prose: ${_p:0:44}..." "allow" "$PAYLOAD"
done

# 7e3. Issue #426 — a QUOTED heredoc body (the four-row evidence table that hit
#      this three times in one session) is inert data; the gate must ignore it.
PAYLOAD=$(bash_payload "gh issue comment 426 --body-file - <<'EOF'
| gh pr merge | env gh pr merge |
| /usr/bin/gh pr merge | gh  pr  merge |
EOF")
run_gate_test "ignores merge rows in a quoted heredoc body" "allow" "$PAYLOAD"

# 7e4. The exemption must NOT become a bypass: a heredoc fed to an interpreter
#      really executes its body (verified against real bash), so it must still
#      block — including behind a leading command, which reads the consumer from
#      the owning segment rather than the whole physical line.
write_marker 42
PAYLOAD=$(bash_payload "bash <<'EOF'
gh pr merge 1
gh pr merge 2
EOF")
run_gate_test "still blocks merges inside an interpreter heredoc" "block" "$PAYLOAD"
PAYLOAD=$(bash_payload "true; bash <<'EOF'
gh pr merge 1
EOF")
run_gate_test "still blocks interpreter heredoc behind a leading command" "block" "$PAYLOAD"

# 7e5. Compound-command keywords must not hide a merge (fail-OPEN regression
#      caught in review — all of these really run the merge).
# shellcheck disable=SC2016  # $x must stay literal — it is the command under test
for _c in 'if true; then gh pr merge 1; fi' 'for x in 1; do gh pr merge "$x"; done'; do
    PAYLOAD=$(bash_payload "$_c")
    run_gate_test "still blocks merge behind a shell keyword: ${_c:0:30}..." "block" "$PAYLOAD"
done
rm -f "$CLEAN_MARKER"

# 7a. Bug A: marker for PR X must NOT authorize merging PR Y. Marker holds
#     a different PR number than the one being merged → gate blocks.
write_marker 99
run_gate_test "blocks when marker PR != merge PR (cross-PR mismatch)" "block" "$MERGE_INPUT"
rm -f "$CLEAN_MARKER"

# 7b. Bug A: when the mismatch fires, the stale marker is removed so the
#     next attempt does not silently re-authorize.
write_marker 99
printf '%s' "$MERGE_INPUT" | bash "$GATE_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ ! -f "$CLEAN_MARKER" ]; then
    printf "  PASS  removes mismatched pr-grind-clean marker (no silent re-auth)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  removes mismatched pr-grind-clean marker\n"
    FAIL=$((FAIL + 1))
fi
rm -f "$CLEAN_MARKER"

# 7f. cwd-anchored resolution: the recognized $(git rev-parse --show-toplevel)
#     idiom resolves via cwd instead of a junk path, so a fresh marker
#     authorizes the merge (previously this spurious-blocked). Shares the
#     gh-availability precondition with case 2 above.
SUBST_MERGE='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"cd \"$(git rev-parse --show-toplevel)\" && gh pr merge 31 --squash"}}'
write_marker 31
run_gate_test "allows toplevel-idiom cd prefix with fresh marker" "allow" "$SUBST_MERGE"
rm -f "$CLEAN_MARKER"

# 7g. Unresolvable command substitution in the cd target → fail-CLOSED block,
#     even with a marker that would otherwise authorize the merge (the block
#     fires during resolution, before the marker check).
UNRESOLV_MERGE='{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"cd \"$(echo /x)\" && gh pr merge 31 --squash"}}'
write_marker 31
run_gate_test "blocks unresolvable cd substitution target" "block" "$UNRESOLV_MERGE"
rm -f "$CLEAN_MARKER"

# 7h. #1381: a launcher that may run the merge in another directory blocks, marker or not.
write_marker 31
expect_reason "blocks a merge behind env -C, naming the launcher (#1381)" \
    "$(jq -nc --arg c "$PWD" '{tool_name:"Bash",cwd:$c,tool_input:{command:"env -C /o gh pr merge 31 --squash"}}')" "a launcher in front of the command"
write_marker 31
run_gate_test "allows a merge behind env -u (#1381)" "allow" \
    '{"tool_name":"Bash","toolName":"Bash","tool_input":{"command":"env -u FOO gh pr merge 31 --squash"}}'
rm -f "$CLEAN_MARKER"

# ═══════════════════════════════════════════════════════════════════════
# POST-MERGE BYPASS CONFIRMATION HOOK TESTS (Bug B)
# ═══════════════════════════════════════════════════════════════════════
echo ""
echo "── post-merge-confirm-bypass ──────────────────────────────"

# B1. Success path: merge succeeded → consume skip file + clear pending.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
SUCCESS_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --delete-branch"},"tool_output":{"output":"✓ Squashed and merged pull request #42","exit_code":0}}'
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  success → skip + pending consumed\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  success path: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B2. Failure path: merge failed → leave skip file, clear pending.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
FAIL_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --delete-branch"},"tool_output":{"output":"X Pull request is not mergeable: the head branch is not up to date with the base branch.","exit_code":1}}'
printf '%s' "$FAIL_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  failure → skip preserved, pending released\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  failure path: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B3. No pending claim → hook is a no-op (does not touch skip file).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ]; then
    printf "  PASS  no pending claim → skip file untouched\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  no pending claim → skip file was incorrectly deleted\n"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B4. Non-merge bash call does not touch pending claim.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=0\nmerge_pr=42\nclaimed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
NON_MERGE_BASH='{"tool_name":"Bash","tool_input":{"command":"gh pr view 42"},"tool_output":{"output":"PR title\n","exit_code":0}}'
printf '%s' "$NON_MERGE_BASH" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ -f "$BYPASS_PENDING" ]; then
    printf "  PASS  non-merge bash leaves pending claim intact\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  non-merge bash touched pending claim or skip file\n"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B5. Ambiguous output (no clear success/failure signal) → fail-safe: leave skip.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
AMBIG_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash"},"tool_output":{"output":"some unfamiliar output that matches neither pattern"}}'
printf '%s' "$AMBIG_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  ambiguous → fail-safe (skip preserved, pending released)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  ambiguous: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B6. Tamper detection: skip file mtime changed between claim and confirm.
#     Pending file records the OLD mtime; current file has a NEWER mtime.
#     Should refuse to consume + preserve skip (release-tampered).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
ORIGINAL_MTIME=$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$ORIGINAL_MTIME" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
# Simulate tamper: re-touch skip file to update its mtime (claim's mtime now stale)
touch "$SKIP_FILE"
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  tamper detected (skip mtime changed) → released, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  tamper detection: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B7. Tamper detection: skip file deleted between claim and confirm.
#     Pending file claims an mtime but the skip file is gone. Should release
#     pending (nothing left to consume).
printf 'skip_mtime=12345\nmerge_pr=42\nclaimed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
# No skip file — pre-existing or post-gate deletion
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  skip file missing → released-tampered (nothing to consume)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  missing-skip case: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B8. Tamper detection: skip file is too young (<30s) at confirm time.
#     Re-applies the anti-self-bypass check at consumption — defense
#     against a Claude self-touch between claim and confirm.
touch "$SKIP_FILE"  # fresh mtime → age = 0s
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  skip <30s at confirm → released-tampered, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  young-skip case: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B9. Cross-PR mismatch: claim is for PR 42 but bash cmd is gh pr merge 99.
#     Should release pending without consuming skip (released-mismatch).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
MISMATCH_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 99 --squash"},"tool_output":{"output":"✓ Squashed and merged pull request #99","exit_code":0}}'
printf '%s' "$MISMATCH_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  claim/cmd PR mismatch → released-mismatch, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  PR mismatch: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B10. Auto-merge enabled (gh pr merge --auto) → PR not actually merged yet.
#      Should release pending and preserve skip so retry doesn't need a
#      re-touch when the real merge eventually fires (or fails).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
AUTO_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --auto"},"tool_output":{"output":"✓ Pull request #42 will be automatically merged via squash when all requirements are met","exit_code":0}}'
printf '%s' "$AUTO_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
# #664: GitHub ACCEPTED the merge and will land it with no further hook event,
# so the token is spent here — preserving it left a spent bypass armed for a
# second merge. (Was: released-auto-queued, skip preserved.)
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  --auto accepted → token spent, not left armed\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  --auto case: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B11. Malformed pending file (non-numeric mtime / corrupt content) →
#      released-malformed without consuming the skip file.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=not-a-number\nmerge_pr=DROP TABLE users;\nclaimed_at=%s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$BYPASS_PENDING"
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  malformed pending → released-malformed, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  malformed case: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B12. Stale-cleanup ordering: a >5min-old pending claim must NOT be
#      cleaned up when the current Bash call IS gh pr merge — the merge
#      processing must take priority. (Cleanup is for crash-recovery on
#      unrelated bash calls only.)
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
# Make pending file >5min old (10 min)
touch -t "$(date -v-10M '+%Y%m%d%H%M.%S')" "$BYPASS_PENDING" 2>/dev/null \
    || touch -d "10 minutes ago" "$BYPASS_PENDING" 2>/dev/null || true
# Run hook with gh pr merge → cleanup must NOT fire here; the success path
# must process the merge normally (skip + pending consumed).
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  stale pending on gh-pr-merge call → merge processed (not cleaned)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  stale ordering: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B14. Stricter PR equality: claim with merge_pr=unknown must NOT
#      authorize consumption even on a success-pattern merge. The
#      auto-detect path is rejected to prevent cross-PR token reuse via
#      branch-switching between claim and confirm.
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=unknown\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  unknown-PR claim + success → released-mismatch, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  unknown-PR case: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B15a. Log-injection defense via merge_pr (round-3 fix): if a forged
#       pending file contains a malformed merge_pr (non-numeric/non-unknown)
#       with embedded JSON-fragment text, the malformed branch must also
#       suppress merge_pr in the log (mirroring the claimed_at fix).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42","event":"INJECTED-VIA-PR\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$BYPASS_PENDING"
LOG_LINES_BEFORE_B15A=$(wc -l < "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || echo 0)
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  log-injection in merge_pr → released-malformed, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  merge_pr injection: skip=%s pending=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
LOG_LINES_AFTER_B15A=$(wc -l < "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || echo 0)
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
TOTAL=$((TOTAL + 1))
if [ "$LOG_LINES_AFTER_B15A" -gt "$LOG_LINES_BEFORE_B15A" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'released-malformed' \
    && ! printf '%s' "$LAST_LOG" | grep -q '"event":"INJECTED-VIA-PR"'; then
    printf "  PASS  log line preserves framing on merge_pr injection\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  merge_pr injection escaped into log (lines before=%s after=%s): %s\n" \
        "$LOG_LINES_BEFORE_B15A" "$LOG_LINES_AFTER_B15A" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B15. Log-injection defense: claimed_at containing JSON-fragment text
#      must be rejected as malformed (preserves bypass-log.jsonl integrity).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=2026-05-20T02:00:00Z","event":"INJECTED\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    > "$BYPASS_PENDING"
LOG_LINES_BEFORE_B15=$(wc -l < "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || echo 0)
printf '%s' "$SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  log-injection in claimed_at → released-malformed, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  log-injection case: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
# Verify the bypass-log line for this injection attempt does NOT contain
# the injected fragment in a JSON-key position. Assert a new line was
# appended first, then validate the last line content.
LOG_LINES_AFTER_B15=$(wc -l < "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || echo 0)
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
TOTAL=$((TOTAL + 1))
if [ "$LOG_LINES_AFTER_B15" -gt "$LOG_LINES_BEFORE_B15" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'released-malformed' \
    && ! printf '%s' "$LAST_LOG" | grep -q '"event":"INJECTED"'; then
    printf "  PASS  log line preserves JSONL framing (no injected event key)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  log injection detected (lines before=%s after=%s): %s\n" \
        "$LOG_LINES_BEFORE_B15" "$LOG_LINES_AFTER_B15" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B13. Stale-cleanup correctness: a >5min-old pending claim IS cleaned up
#      when the current Bash call is unrelated (not gh pr merge). Skip
#      file is preserved (cleanup only releases the claim, not the skip).
touch "$SKIP_FILE"
touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
    || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
printf 'skip_mtime=%s\nmerge_pr=42\nclaimed_at=%s\n' \
    "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    > "$BYPASS_PENDING"
touch -t "$(date -v-10M '+%Y%m%d%H%M.%S')" "$BYPASS_PENDING" 2>/dev/null \
    || touch -d "10 minutes ago" "$BYPASS_PENDING" 2>/dev/null || true
UNRELATED_BASH='{"tool_name":"Bash","tool_input":{"command":"ls -la"},"tool_output":{"output":"total 8\n","exit_code":0}}'
printf '%s' "$UNRELATED_BASH" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  stale pending on unrelated bash → force-cleaned, skip preserved\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  stale cleanup: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# ── #664: consume on an API-confirmed merge, not on CLI chatter ────────
# `gh pr merge` prints "✓ Squashed and merged pull request #N" only on a TTY,
# and under the Claude Code Bash tool stdout never is — so a SUCCESSFUL
# agent-driven merge produced no output at all and classified as `ambiguous`,
# leaving the spent skip file armed for the rest of its 3600s window. These
# fixtures drive the exact shape the harness produces (exit 0, empty output).
arm_skip_and_claim() {
    # Args: claimed_pr. Arms a 2-minute-old skip file + a matching claim.
    touch "$SKIP_FILE"
    touch -t "$(date -v-2M '+%Y%m%d%H%M.%S')" "$SKIP_FILE" 2>/dev/null \
        || touch -d "2 minutes ago" "$SKIP_FILE" 2>/dev/null || true
    printf 'skip_mtime=%s\nmerge_pr=%s\nclaimed_at=%s\n' \
        "$(stat -c %Y "$SKIP_FILE" 2>/dev/null || stat -f %m "$SKIP_FILE" 2>/dev/null)" \
        "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        > "$BYPASS_PENDING"
}

# Exit 0, ZERO output — the real non-TTY success shape from issue #664.
SILENT_SUCCESS_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --delete-branch"},"tool_output":{"output":"","exit_code":0}}'
# Exit 1, unmatched output — `--delete-branch` hit a post-merge worktree
# checkout conflict AFTER the remote already merged (empirical, PR #98).
DELETE_BRANCH_CONFLICT_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --delete-branch"},"tool_output":{"output":"failed to delete local branch fix/x: worktree is checked out","exit_code":1}}'

# B16. THE REGRESSION: silent success + GitHub says MERGED → must consume.
#      Fails if a successful merge leaves the skip file armed.
arm_skip_and_claim 42
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
printf '%s' "$SILENT_SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'skip-pr-grind-consumed' \
    && printf '%s' "$LAST_LOG" | grep -q 'github-api-state-merged'; then
    printf "  PASS  #664 silent success + API MERGED → skip consumed\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 silent success left skip armed: skip exists=%s pending exists=%s log=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B17. Boundary: same silent output, but the PR is NOT merged (still OPEN)
#      → the API must NOT promote it. Skip preserved, fail-safe intact.
arm_skip_and_claim 42
GH_STUB_PR_STATE=OPEN
export GH_STUB_PR_STATE
printf '%s' "$SILENT_SUCCESS_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  #664 silent output + API OPEN → skip preserved (fail-safe)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 OPEN case wrongly consumed: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B18. Sibling path: gh exited NON-ZERO (--delete-branch worktree conflict)
#      but the remote merged → the exit code must not keep the token armed.
arm_skip_and_claim 42
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
printf '%s' "$DELETE_BRANCH_CONFLICT_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  #664 non-zero exit + API MERGED → skip consumed\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 delete-branch-conflict left skip armed: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B19. Cross-PR reuse stays refused: the API answer for the CLAIMED PR must
#      never rescue a command that merged a DIFFERENT PR.
arm_skip_and_claim 42
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
OTHER_PR_SILENT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 99 --squash"},"tool_output":{"output":"","exit_code":0}}'
printf '%s' "$OTHER_PR_SILENT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  #664 API check refuses cross-PR promotion\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 cross-PR: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B20. --auto with the PR still OPEN — the queue has NOT landed yet and nothing
#      later will report it (no second PostToolUse event fires when GitHub
#      merges). The token must be spent now rather than left armed, and the
#      reason must say it was the queue, never a confirmed merge.
arm_skip_and_claim 42
GH_STUB_PR_STATE=OPEN
export GH_STUB_PR_STATE
printf '%s' "$AUTO_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'auto-merge-accepted-token-spent'; then
    printf "  PASS  #664 --auto accepted while PR still OPEN → token spent\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 auto-queued left skip armed: skip exists=%s pending exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B21. Cross-repo merge (literal selector): the operator skip path is
#      deliberately NOT covered by the gate's cross-repo guard, so a claimed
#      merge can target another repo — where PR 42 is a different pull request.
#      This checkout's PR 42 must not decide the outcome in EITHER direction —
#      local state says MERGED here and must be ignored. The authorization was
#      spent somewhere this hook cannot see, so the token is SPENT rather than
#      left armed for the rest of the hour, and the reason must say so instead
#      of claiming a confirmed merge.
for _xrepo in \
    "gh pr merge 42 --squash -R other/repo" \
    "gh pr merge 42 --squash --repo=other/repo" \
    "GH_REPO=other/repo gh pr merge 42 --squash"; do
arm_skip_and_claim 42
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
_INPUT=$(python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','tool_input':{'command':sys.argv[1]},'tool_output':{'output':'','exit_code':0}}))" "$_xrepo")
printf '%s' "$_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'cross-repo-merge-unverifiable-token-spent'; then
    printf "  PASS  #664 cross-repo merge → token spent, not left armed: %s\n" "$_xrepo"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 cross-repo merge ('%s'): skip exists=%s log=%s\n" \
        "$_xrepo" "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"
done

# B23. The override precondition must not swallow ordinary same-repo commands.
#      Slash-bearing text is everywhere — a cd prefix, a redirect target, a
#      sibling command — and a coarse owner/repo-SHAPE test (tried, reverted)
#      spent the token on genuinely FAILED merges because of it. These shapes
#      must still reach the authoritative query (API says OPEN → skip preserved,
#      the retry reprieve deferred consumption exists for).
for _cmd in \
    "gh pr merge 42 --squash --delete-branch" \
    "cd owner/repo && gh pr merge 42 --squash" \
    "gh pr merge 42 --squash 2>logs/merge.err" \
    "gh pr merge 42 --squash || echo owner/repo"; do
arm_skip_and_claim 42
GH_STUB_PR_STATE=OPEN
export GH_STUB_PR_STATE
_INPUT=$(python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','tool_input':{'command':sys.argv[1]},'tool_output':{'output':'','exit_code':0}}))" "$_cmd")
printf '%s' "$_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
# Assert only what this case is about — the skip file survives and no override
# path fired. Pending-claim placement varies with cd-prefix repo resolution,
# which tests/test-pre-merge-gate.sh covers separately.
if [ -f "$SKIP_FILE" ] \
    && ! printf '%s' "$LAST_LOG" | grep -q 'cross-repo-merge-unverifiable-token-spent'; then
    printf "  PASS  #664 ordinary shape keeps the retry reprieve: %s\n" "$_cmd"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #664 override supplement over-triggered on '%s': skip exists=%s log=%s\n" \
        "$_cmd" "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"
done

# ── #672: the ambiguous fail-safe must say WHICH evidence path failed ──
# The reported occurrences (PR #670, and chrisyau.me #272 below) were real
# successful merges whose "Squashed and merged" confirmation gh prints only to a
# TTY: stdout carried nothing but the --delete-branch local fast-forward
# housekeeping. #664/#709 made those consume via the API. What stayed broken is
# the audit trail: every ambiguous release logged one string, so "GitHub says it
# did not merge" (nothing to do) and "nobody could answer, so a possibly-spent
# token is still armed on disk" (delete it by hand) were indistinguishable.
#
# Verbatim stdout from the second occurrence in the issue.
FF_ONLY_TEXT=$(cat <<'FFEOF'
From https://github.com/Dive-And-Dev/chrisyau.me
 * branch            main       -> FETCH_HEAD
   60ddcb2..53968e7  main       -> origin/main
Updating 60ddcb2..53968e7
Fast-forward
 .github/lighthouse.baseline.json | 14 +++++++-------
 1 file changed, 7 insertions(+), 7 deletions(-)
FFEOF
)
FF_ONLY_INPUT=$(printf '%s' "$FF_ONLY_TEXT" | python3 -c "
import json, sys
print(json.dumps({
    'tool_name': 'Bash',
    'tool_input': {'command': 'gh pr merge 42 --squash --delete-branch --match-head-commit ed5be327ffe2fc4c49b570a9835b853c03ae73b7'},
    'tool_output': {'output': sys.stdin.read(), 'exit_code': 0},
}))")

# B24. The exact shape from the issue, merge confirmed by the API → consumed.
arm_skip_and_claim 42
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
printf '%s' "$FF_ONLY_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
if [ ! -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ]; then
    printf "  PASS  #672 fast-forward-only output + API MERGED → skip consumed\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #672 fast-forward-only output left skip armed: skip exists=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B25-B27. Same shape, no confirmation available → skip preserved (the fail-safe
# is unchanged), but the reason must name the evidence path that failed.
for _case in \
    ":github-api-unreachable-merge-state-unknown" \
    "OPEN:github-api-says-not-merged" \
    "WEIRD:github-api-answer-unrecognized"; do
_state="${_case%%:*}"
_want="${_case#*:}"
arm_skip_and_claim 42
GH_STUB_PR_STATE="$_state"
export GH_STUB_PR_STATE
printf '%s' "$FF_ONLY_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'skip-pr-grind-released-ambiguous' \
    && printf '%s' "$LAST_LOG" | grep -q "\"reason\":\"$_want\""; then
    printf "  PASS  #672 ambiguous release names its cause: %s\n" "$_want"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #672 expected reason %s, got: %s\n" "$_want" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"
done

# B28. No explicit PR on the command → the query never runs, and the reason must
#      say so rather than blame the output patterns.
arm_skip_and_claim unknown
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
NO_PR_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge --squash --delete-branch"},"tool_output":{"output":"","exit_code":0}}'
printf '%s' "$NO_PR_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'github-api-not-queried-pr-not-explicitly-known'; then
    printf "  PASS  #672 unqueryable claim names the missing precondition\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #672 unqueryable claim: skip exists=%s pending exists=%s log=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# B29. Both sides name a concrete PR but they DIFFER, with no evidence path
#      reached (no explicit -R/--repo override, PR mismatch caught before the
#      query runs) → must be distinguished from B28's "neither side known"
#      case, not folded into the same reason string (#672 follow-up, Codex +
#      Cursor Bugbot review on PR #717).
arm_skip_and_claim 42
GH_STUB_PR_STATE=MERGED
export GH_STUB_PR_STATE
MISMATCH_INPUT='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 99 --squash --delete-branch"},"tool_output":{"output":"random unmatched text","exit_code":0}}'
printf '%s' "$MISMATCH_INPUT" | bash "$POST_HOOK_SCRIPT" 2>/dev/null || true
unset GH_STUB_PR_STATE
TOTAL=$((TOTAL + 1))
LAST_LOG=$(tail -1 "$MARKER_DIR/bypass-log.jsonl" 2>/dev/null || true)
if [ -f "$SKIP_FILE" ] && [ ! -f "$BYPASS_PENDING" ] \
    && printf '%s' "$LAST_LOG" | grep -q 'github-api-not-queried-pr-mismatch-claimed-42-parsed-99'; then
    printf "  PASS  #672 claimed-vs-parsed PR mismatch names both PRs, not a missing-PR reason\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  #672 mismatch reason: skip exists=%s pending exists=%s log=%s\n" \
        "$([ -f "$SKIP_FILE" ] && echo yes || echo no)" \
        "$([ -f "$BYPASS_PENDING" ] && echo yes || echo no)" "$LAST_LOG"
    FAIL=$((FAIL + 1))
fi
rm -f "$SKIP_FILE" "$BYPASS_PENDING"

# ═══════════════════════════════════════════════════════════════════════
# POST-PR-CREATED HOOK TESTS
# ═══════════════════════════════════════════════════════════════════════
echo ""
echo "── post-bash-pr-created ────────────────────────────────────"

# 8. Appends instruction on PR creation
run_hook_test "appends pr-grind instruction on PR creation" "PR Grind Required" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create --title test"},"tool_output":{"output":"https://github.com/owner/repo/pull/42\n"}}'

# 9. Passes through non-PR commands
run_hook_test "passes through non-PR commands" "npm install" \
    '{"tool_name":"Bash","tool_input":{"command":"npm install"},"tool_output":{"output":"added 5 packages\n"}}'

# 10. Passes through failed PR creation (no URL in output)
run_hook_test "passes through failed PR creation" "error creating" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create --title test"},"tool_output":{"output":"error creating pull request\n"}}'

# 11. Writes no pending marker (#1335: no gate reads it, and stdout cannot attribute a URL)
rm -f "$PENDING_MARKER"
CLAUDE_PLUGIN_ROOT="$(pwd)" node -e "
    const m = require('./$HOOK_SCRIPT');
    m.run(JSON.stringify({tool_name:'Bash',tool_input:{command:'gh pr create --title test'},tool_output:{output:'https://github.com/owner/repo/pull/99\n'}}));
" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ ! -e "$PENDING_MARKER" ]; then
    printf "  PASS  writes no pr-pending-grind.local on PR creation\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  writes no pr-pending-grind.local on PR creation\n"
    FAIL=$((FAIL + 1))
fi
rm -f "$PENDING_MARKER"

# 12. Invalidates stale clean marker on new PR creation
echo "old-pr" > "$CLEAN_MARKER"
CLAUDE_PLUGIN_ROOT="$(pwd)" node -e "
    const m = require('./$HOOK_SCRIPT');
    m.run(JSON.stringify({tool_name:'Bash',tool_input:{command:'gh pr create --title test'},tool_output:{output:'https://github.com/owner/repo/pull/99\n'}}));
" 2>/dev/null || true
TOTAL=$((TOTAL + 1))
if [ ! -f "$CLEAN_MARKER" ]; then
    printf "  PASS  invalidates stale pr-grind-clean.local on new PR\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  invalidates stale pr-grind-clean.local on new PR\n"
    FAIL=$((FAIL + 1))
fi
rm -f "$CLEAN_MARKER" "$PENDING_MARKER"

# #1335: Claude Code's PostToolUse payload carries the Bash result as tool_response
# {stdout, stderr, interrupted}, and a hook reaches Claude only through
# hookSpecificOutput.additionalContext. The tests above use the legacy tool_output shape.
REAL_PAYLOAD='{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"gh pr create --title t --body b"},"tool_response":{"stdout":"https://github.com/owner/repo/pull/77\n","stderr":"","interrupted":false,"isImage":false}}'
echo "old-pr" > "$CLEAN_MARKER"; rm -f "$PENDING_MARKER"
REAL_OUT=$(CLAUDE_PLUGIN_ROOT="$(pwd)" node -e "
    const m = require('./$HOOK_SCRIPT');
    const r = m.run(process.argv[1]);
    process.stdout.write(typeof r === 'string' ? r : (r && r.stdout) || '');
" "$REAL_PAYLOAD" 2>/dev/null) || true
TOTAL=$((TOTAL + 1))
if [ ! -e "$PENDING_MARKER" ]; then
    printf "  PASS  real payload (tool_response.stdout): writes no pr-pending-grind.local\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  real payload (tool_response.stdout): writes no pr-pending-grind.local\n"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))
if [ ! -f "$CLEAN_MARKER" ]; then
    printf "  PASS  real payload: invalidates a stale pr-grind-clean.local\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  real payload: invalidates a stale pr-grind-clean.local\n"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))
if printf '%s' "$REAL_OUT" | node -e "
    let s = ''; process.stdin.on('data', d => s += d).on('end', () => {
      const o = JSON.parse(s).hookSpecificOutput || {};
      const ok = o.hookEventName === 'PostToolUse'
        && /PR Grind Required/.test(o.additionalContext || '')
        && /pull\/77/.test(o.additionalContext || '');
      process.exit(ok ? 0 : 1);
    });" 2>/dev/null; then
    printf "  PASS  real payload: the instruction reaches Claude as PostToolUse additionalContext\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  real payload: the instruction reaches Claude as PostToolUse additionalContext\n"
    FAIL=$((FAIL + 1))
fi
rm -f "$CLEAN_MARKER" "$PENDING_MARKER"
# Payloads that name no created PR: an existing PR's URL on stderr, a URL split across fields,
# and the string form of tool_response (which does name one).
pr_created_case() {
    # want: none (no instruction, clean marker kept), multi (clean marker cleared, every URL listed),
    # or the one URL the instruction must list. The pending marker is never touched.
    local name="$1" payload="$2" want="$3" out rc
    echo "old-pr" > "$CLEAN_MARKER"; echo "https://github.com/owner/repo/pull/4" > "$PENDING_MARKER"
    out=$(CLAUDE_PLUGIN_ROOT="$(pwd)" node -e "const r = require('./$HOOK_SCRIPT').run(process.argv[1]); process.stdout.write(typeof r === 'string' ? '' : r.stdout)" "$payload" 2>/dev/null)
    rc=$?
    TOTAL=$((TOTAL + 1))
    local got=none
    [ -f "$PENDING_MARKER" ] && got=$(cat "$PENDING_MARKER")
    if [ "$rc" -eq 0 ] && {
         { [ "$want" = none ] && [ "$got" = https://github.com/owner/repo/pull/4 ] && [ -f "$CLEAN_MARKER" ] && [ -z "$out" ]; } \
      || { [ "$want" = multi ] && [ "$got" = https://github.com/owner/repo/pull/4 ] && [ ! -f "$CLEAN_MARKER" ] \
           && printf '%s' "$out" | grep -q 'printed: https://[^ ]* https://'; } \
      || { [ "$want" != none ] && [ "$want" != multi ] && [ "$got" = https://github.com/owner/repo/pull/4 ] && [ ! -f "$CLEAN_MARKER" ] \
           && printf '%s' "$out" | grep -q "printed: $want"; }
       }; then
        printf "  PASS  %s\n" "$name"; PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (rc=%s pending=%s)\n" "$name" "$rc" "$got"; FAIL=$((FAIL + 1))
    fi
    rm -f "$CLEAN_MARKER" "$PENDING_MARKER"
}
pr_created_case "an existing PR's URL on stderr is not a created PR" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"","stderr":"a pull request for branch \"x\" into branch \"main\" already exists:\nhttps://github.com/owner/repo/pull/5\n"}}' none
pr_created_case "a URL split across stdout and stderr is not assembled" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"see https://github.com/owner/repo","stderr":"/pull/77\n"}}' none
pr_created_case "a URL split across lines of one field is not matched" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"https://github.com/owner\n/repo/pull/77\n"}}' none
pr_created_case "a string tool_response carrying gh's already-exists error is not a created PR" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":"a pull request for branch \"x\" into branch \"main\" already exists:\nhttps://github.com/owner/repo/pull/5\n"}' none
pr_created_case "a legacy merged tool_output carrying the already-exists error is not a created PR" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_output":{"output":"a pull request for branch \"x\" into branch \"main\" already exists:\nhttps://github.com/owner/repo/pull/5\n"}}' none
pr_created_case "an unrelated 'already exists' line does not hide a printed PR" \
    '{"tool_name":"Bash","tool_input":{"command":"mkdir -p x; gh pr create"},"tool_response":{"stdout":"cache already exists\nhttps://github.com/owner/repo/pull/79\n","stderr":""}}' https://github.com/owner/repo/pull/79
pr_created_case "an already-exists error beside another URL leaves only that URL" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create -B a; gh pr create -B b"},"tool_output":{"output":"a pull request for branch \"x\" into branch \"a\" already exists:\nhttps://github.com/owner/repo/pull/5\nhttps://github.com/owner/repo/pull/80\n"}}' https://github.com/owner/repo/pull/80
pr_created_case "a CRLF already-exists error is cut out too" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_output":{"output":"a pull request for branch \"x\" into branch \"main\" already exists:\r\nhttps://github.com/owner/repo/pull/5\r\n"}}' none
pr_created_case "a listed URL before gh pr create is listed too, and no pending marker is guessed" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr list --json url && gh pr create"},"tool_response":{"stdout":"[{\"url\":\"https://github.com/owner/repo/pull/5\"}]\nhttps://github.com/owner/repo/pull/80\n","stderr":""}}' multi
pr_created_case "a listed URL after gh pr create is listed too, and no pending marker is guessed" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create && gh pr list --json url"},"tool_response":{"stdout":"https://github.com/owner/repo/pull/80\n[{\"url\":\"https://github.com/owner/repo/pull/5\"}]\n","stderr":""}}' multi
TWO_PR='{"tool_name":"Bash","tool_input":{"command":"gh pr create -B a; gh pr create -B b"},"tool_response":{"stdout":"https://github.com/owner/repo/pull/81\nhttps://github.com/owner/repo/pull/82\n","stderr":""}}'
echo "old-pr" > "$CLEAN_MARKER"; echo "https://github.com/owner/repo/pull/5" > "$PENDING_MARKER"
TWO_OUT=$(CLAUDE_PLUGIN_ROOT="$(pwd)" node -e "const r = require('./$HOOK_SCRIPT').run(process.argv[1]); process.stdout.write((r && r.stdout) || '')" "$TWO_PR" 2>/dev/null) || true
TOTAL=$((TOTAL + 1))
if [ "$(cat "$PENDING_MARKER")" = https://github.com/owner/repo/pull/5 ] && [ ! -f "$CLEAN_MARKER" ] \
   && printf '%s' "$TWO_OUT" | grep -q 'pull/81' && printf '%s' "$TWO_OUT" | grep -q 'pull/82' \
   && printf '%s' "$TWO_OUT" | grep -q 'For each PR this command created'; then
    printf "  PASS  two PR URLs: clean marker cleared, both listed, pending marker untouched\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  two PR URLs: clean marker cleared, both listed, pending marker untouched\n"; FAIL=$((FAIL + 1))
fi
rm -f "$CLEAN_MARKER" "$PENDING_MARKER"
pr_created_case "gh pr create || gh pr view: the printed URL is listed, not called created" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create || gh pr view --json url --jq .url"},"tool_response":{"stdout":"https://github.com/owner/repo/pull/5\n","stderr":""}}' https://github.com/owner/repo/pull/5
pr_created_case "a labeled URL from a captured gh pr create still clears the clean marker" \
    '{"tool_name":"Bash","tool_input":{"command":"url=$(gh pr create) && printf \"Created PR: %s\\n\" \"$url\""},"tool_response":{"stdout":"Created PR: https://github.com/owner/repo/pull/83\n","stderr":""}}' https://github.com/owner/repo/pull/83
pr_created_case "a real-shaped create (cd, scoped title, heredoc body) lists its PR" \
    '{"tool_name":"Bash","tool_input":{"command":"cd /w && gh pr create --base main --title \"fix(hooks): x (#1335)\" --body \"$(cat <<'"'"'EOF'"'"'\nbody\nEOF\n)\""},"tool_response":{"stdout":"https://github.com/owner/repo/pull/90\n","stderr":""}}' https://github.com/owner/repo/pull/90
pr_created_case "already-exists text in structured stdout does not hide the next line's PR" \
    '{"tool_name":"Bash","tool_input":{"command":"cat log; gh pr create"},"tool_response":{"stdout":"a pull request for branch \"x\" into branch \"main\" already exists:\nhttps://github.com/owner/repo/pull/91\n","stderr":""}}' https://github.com/owner/repo/pull/91
pr_created_case "an empty canonical stdout is not overridden by a legacy copy" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"","stderr":""},"tool_output":{"output":"https://github.com/owner/repo/pull/92\n"}}' none
pr_created_case "a URL-like string with shell characters in owner or repo is not a PR URL" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":{"stdout":"https://github.com/o`x`/r;id/pull/93\n","stderr":""}}' none
pr_created_case "a string tool_response naming a PR is read" \
    '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_response":"https://github.com/owner/repo/pull/78\n"}' https://github.com/owner/repo/pull/78

# ═══════════════════════════════════════════════════════════════════════
# REQUIRED-CHECKS ALLOWLIST TESTS
# ═══════════════════════════════════════════════════════════════════════
# Exercises _relevant_check_counts directly with synthetic gh pr checks
# text + synthetic .github/required-checks.lock files in tmpdirs. The
# helper drives both fail-counting sites in the gate, so unit-testing it
# covers the marker-path and bootstrap paths equivalently.
echo ""
echo "── required-checks allowlist ───────────────────────────────"

# The filter logic now lives in scripts/relevant-check-status.sh (issue #154);
# its full edge-case unit coverage is in tests/test-relevant-check-status.sh.
# Here we drive it through the SAME gate-relative path the gate's wrapper uses,
# so R1-R8 double as gate↔helper integration tests (path resolution + argument
# passing + line-1 parse). No more sed/eval of the gate's function body — that
# body is now a thin wrapper, and eval'ing it here would mis-resolve
# ${BASH_SOURCE[0]} to this test file instead of the gate.
export BUSDRIVER_DISABLE_RELEVANT_CHECK_SELF_RESOLVE=1  # test the working copy deterministically
HELPER="$(cd "$(dirname "$GATE_SCRIPT")" && pwd -P)/../../scripts/relevant-check-status.sh"
TOTAL=$((TOTAL + 1))
# Read non-comment lines into a var first, then match via a here-string. Piping
# `grep -vE … | grep -q …` is fragile under `set -o pipefail`: `grep -q`
# short-circuits on the first match and SIGPIPEs the upstream grep (exit 141),
# which pipefail surfaces as a whole-pipeline failure (seen only on GNU grep,
# where the short-circuit wins the race). A here-string has no upstream to break.
GATE_BODY=$(grep -vE '^\s*#' "$GATE_SCRIPT" || true)
if [ -f "$HELPER" ] \
    && grep -q 'relevant-check-status\.sh' <<< "$GATE_BODY" \
    && ! grep -q 'import sys, os, json, re' "$GATE_SCRIPT"; then
    printf "  PASS  gate wired to relevant-check-status.sh (inline python removed)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  gate not wired to helper, or inline python still present\n"
    FAIL=$((FAIL + 1))
fi
# Local wrapper mirrors the gate's _relevant_check_counts() invocation: it calls
# $HELPER (the same script the gate delegates to) with the same args the gate
# passes. `head -n1` keeps only the count line (the helper appends failing rows
# on lines 2..N, which the gate's `read <<<` ignores).
# Note: sourcing the full gate script to call its wrapper is not feasible here
# because the gate's main body runs at source time. Since _relevant_check_counts
# in the gate is a thin wrapper that just calls $HELPER, calling $HELPER directly
# is equivalent and avoids side-effects.
_relevant_check_counts() { bash "$HELPER" "$1" "CodeScene" 2>/dev/null | head -n1; }

# Synthetic CI output mirrors gh pr checks text: tab-separated columns,
# first column = check name. Same shape regardless of pass/fail mix.
SYNTH_CHECKS=$(printf 'shellcheck\tpass\t5s\thttps://x\ncommitlint\tfail\t3s\thttps://x\nCodeScene\tfail\t10s\thttps://x\nbuild\tpending\t1m\thttps://x\n')

# R1. Lock present + required[] includes only "shellcheck" → commitlint fail
#     is NOT counted (not in required), build pending NOT counted, CodeScene
#     fail NOT counted. Expected: 0 fail, 0 pending, mode=required.
REPO_R1=$(mktemp -d)
mkdir -p "$REPO_R1/.github"
printf '%s' '{"required":[{"name":"shellcheck"}]}' > "$REPO_R1/.github/required-checks.lock"
OUT=$(printf '%s' "$SYNTH_CHECKS" | _relevant_check_counts "$REPO_R1")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "0 0 required 1" ]]; then
    printf "  PASS  allowlist filters out non-required failures\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  allowlist non-required filter (got '%s', want '0 0 required 1')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R1"

# R2. Lock present + required[] includes "commitlint" → commitlint fail
#     IS counted. Expected: 1 fail, 0 pending, mode=required.
REPO_R2=$(mktemp -d)
mkdir -p "$REPO_R2/.github"
printf '%s' '{"required":[{"name":"commitlint"}]}' > "$REPO_R2/.github/required-checks.lock"
OUT=$(printf '%s' "$SYNTH_CHECKS" | _relevant_check_counts "$REPO_R2")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "1 0 required 1" ]]; then
    printf "  PASS  allowlist counts required failures\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  allowlist counts required failures (got '%s', want '1 0 required 1')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R2"

# R3. Lock present + required[] includes "build" (pending) → 0 fail, 1 pending.
REPO_R3=$(mktemp -d)
mkdir -p "$REPO_R3/.github"
printf '%s' '{"required":[{"name":"build"}]}' > "$REPO_R3/.github/required-checks.lock"
OUT=$(printf '%s' "$SYNTH_CHECKS" | _relevant_check_counts "$REPO_R3")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "0 1 required 1" ]]; then
    printf "  PASS  allowlist counts required pending checks\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  allowlist required pending (got '%s', want '0 1 required 1')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R3"

# R4. Lock missing → fallback to ADVISORY_PATTERN filter. CodeScene fail
#     is dropped, commitlint fail counted, build pending counted.
#     Expected: 1 fail, 1 pending, mode=all.
REPO_R4=$(mktemp -d)
OUT=$(printf '%s' "$SYNTH_CHECKS" | _relevant_check_counts "$REPO_R4")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "1 1 all 3" ]]; then
    printf "  PASS  no lock file → ADVISORY_PATTERN fallback\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  no-lock fallback (got '%s', want '1 1 all 3')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R4"

# R5. Malformed lock (invalid JSON) → fallback to ADVISORY_PATTERN.
REPO_R5=$(mktemp -d)
mkdir -p "$REPO_R5/.github"
printf '%s' 'not valid json{' > "$REPO_R5/.github/required-checks.lock"
OUT=$(printf '%s' "$SYNTH_CHECKS" | _relevant_check_counts "$REPO_R5")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "1 1 all 3" ]]; then
    printf "  PASS  malformed lock → ADVISORY_PATTERN fallback\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  malformed-lock fallback (got '%s', want '1 1 all 3')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R5"

# R6. Empty required[] → fallback (no allowlist means "no opinion", not
#     "allow everything"). Same as R4 expectation.
REPO_R6=$(mktemp -d)
mkdir -p "$REPO_R6/.github"
printf '%s' '{"required":[]}' > "$REPO_R6/.github/required-checks.lock"
OUT=$(printf '%s' "$SYNTH_CHECKS" | _relevant_check_counts "$REPO_R6")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "1 1 all 3" ]]; then
    printf "  PASS  empty required[] → ADVISORY_PATTERN fallback\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  empty-required fallback (got '%s', want '1 1 all 3')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R6"

# R7a. Whitespace-padded names in required[] still match. Lock files
#      written by hand or pasted from CI logs can carry stray spaces;
#      without normalization the allowlist silently misses the real
#      failure → fail-open. (Regression test for the .strip() inside
#      the python helper.)
REPO_R7A=$(mktemp -d)
mkdir -p "$REPO_R7A/.github"
printf '%s' '{"required":[{"name":"  shellcheck  "}]}' > "$REPO_R7A/.github/required-checks.lock"
OUT=$(printf 'shellcheck\tfail\t5s\thttps://x\n' | _relevant_check_counts "$REPO_R7A")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "1 0 required 1" ]]; then
    printf "  PASS  required[] names with padding strip-match\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  whitespace-padded name match (got '%s', want '1 0 required 1')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R7A"

# R7b. Status column parsing — a passing check whose URL contains "fail"
#      (e.g. /actions/runs/.../fail-handler) must NOT be miscounted as
#      failed. Pre-fix the helper substring-scanned the whole line.
REPO_R7B=$(mktemp -d)
mkdir -p "$REPO_R7B/.github"
printf '%s' '{"required":[{"name":"shellcheck"}]}' > "$REPO_R7B/.github/required-checks.lock"
URL_TRAP=$(printf 'shellcheck\tpass\t5s\thttps://github.com/owner/repo/actions/runs/12345/job/fail-handler\n')
OUT=$(printf '%s' "$URL_TRAP" | _relevant_check_counts "$REPO_R7B")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "0 0 required 1" ]]; then
    printf "  PASS  status column parsing ignores 'fail' in URL column\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  URL substring false-positive (got '%s', want '0 0 required 1')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R7B"

# R7c. Lock has multi-word check name ("Actions security") → exact-match
#      against first tab-separated column handles spaces correctly.
REPO_R7C=$(mktemp -d)
mkdir -p "$REPO_R7C/.github"
printf '%s' '{"required":[{"name":"Actions security"}]}' > "$REPO_R7C/.github/required-checks.lock"
MULTI_CHECKS=$(printf 'Actions security\tfail\t8s\thttps://x\nshellcheck\tpass\t5s\thttps://x\n')
OUT=$(printf '%s' "$MULTI_CHECKS" | _relevant_check_counts "$REPO_R7C")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "1 0 required 1" ]]; then
    printf "  PASS  allowlist matches multi-word check names\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  multi-word match (got '%s', want '1 0 required 1')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R7C"

# R8. Empty stdin → kept count is 0. Bootstrap path uses this to refuse a
#     bootstrap-merge when no relevant checks ran at all (defends against
#     a gate-modifying PR that also disables CI).
#     pending=1 (not 0) since #515: the lock's one required check reported no
#     row, and a non-reporting required check is unarrived evidence. kept=0 —
#     the signal this case actually asserts — is unchanged.
REPO_R8=$(mktemp -d)
mkdir -p "$REPO_R8/.github"
printf '%s' '{"required":[{"name":"shellcheck"}]}' > "$REPO_R8/.github/required-checks.lock"
OUT=$(printf '' | _relevant_check_counts "$REPO_R8")
TOTAL=$((TOTAL + 1))
if [[ "$OUT" = "0 1 required 0" ]]; then
    printf "  PASS  empty stdin → kept=0 (bootstrap fail-safe signal)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  empty-stdin kept count (got '%s', want '0 1 required 0')\n" "$OUT"
    FAIL=$((FAIL + 1))
fi
rm -rf "$REPO_R8"

# ═══════════════════════════════════════════════════════════════════════
# MATCHER HARDENING: whitespace/prefix bypass regression (Task 1)
# ═══════════════════════════════════════════════════════════════════════
echo ""
echo "── pre-merge-gate whitespace/prefix bypass ─────────────────"
rm -f "$CLEAN_MARKER" "$SKIP_FILE" "$PENDING_MARKER" "$BYPASS_PENDING"

# Double space defeated the literal-single-space pre-filter (*gh\ pr\ merge*),
# skipping the parser entirely → early exit 0 (allow). Now *gh*pr*merge*.
run_gate_test "blocks 'gh  pr  merge' (double-space pre-filter bypass)" "block" \
    '{"tool_name":"Bash","tool_input":{"command":"gh  pr  merge 31 --squash"}}'
# Wrapper prefix: the parser already used whole-command re.findall, so this was
# blocked pre-fix too — asserted here to lock in cross-gate detection parity.
run_gate_test "blocks 'command gh pr merge' (wrapper prefix)" "block" \
    '{"tool_name":"Bash","tool_input":{"command":"command gh pr merge 31 --squash"}}'

# ═══════════════════════════════════════════════════════════════════════
# POST-MERGE-CONFIRM detection: prose must NOT be treated as a merge (Task 1)
# ═══════════════════════════════════════════════════════════════════════
# This block builds its OWN isolated repo per case (below, via $tmp + a `cwd`
# field) and expects the script's real ".claude" default relative to that
# $tmp, not the suite-wide isolated dir set at the top of this file — unset it
# so it doesn't leak into these subshells.
unset BUSDRIVER_STATE_DIR
echo ""
echo "── post-merge-confirm-bypass prose vs command ──────────────"
PMCB="hooks/gate-scripts/post-merge-confirm-bypass.sh"
# Setup a scratch repo with a STALE pending file, run the post-merge hook on it,
# and report whether stale-cleanup fired. Stale-cleanup only runs when detection
# says NOT-a-merge, so it is a clean proxy for the is_merge decision against the
# real script: prose → cleanup fires; real command-word merge → cleanup skipped.
pmcb_stale_cleanup_fired() {
    local cmd="$1" tmp input
    tmp=$(mktemp -d)
    git -C "$tmp" init -q
    mkdir -p "$tmp/.claude"
    echo "merge_pr=5" > "$tmp/.claude/.merge-bypass-pending.local"
    touch -t "$(date -v-10M '+%Y%m%d%H%M.%S' 2>/dev/null || date -d '10 minutes ago' '+%Y%m%d%H%M.%S')" \
        "$tmp/.claude/.merge-bypass-pending.local" 2>/dev/null || true
    input=$(python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','tool_input':{'command':sys.argv[1]},'cwd':sys.argv[2]}))" "$cmd" "$tmp")
    printf '%s' "$input" | bash "$PMCB" >/dev/null 2>&1 || true
    if grep -q 'merge-bypass-stale-cleanup' "$tmp/.claude/bypass-log.jsonl" 2>/dev/null; then echo yes; else echo no; fi
    rm -rf "$tmp"
}
_pmcb_prose=$(pmcb_stale_cleanup_fired 'echo gh pr merge 5')
TOTAL=$((TOTAL + 1))
if [[ "$_pmcb_prose" == "yes" ]]; then
    printf "  PASS  prose 'echo gh pr merge 5' not treated as merge\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  prose treated as merge (stale-cleanup did not fire, got=%s)\n" "$_pmcb_prose"; FAIL=$((FAIL + 1))
fi
_pmcb_real=$(pmcb_stale_cleanup_fired 'command gh pr merge 5')
TOTAL=$((TOTAL + 1))
if [[ "$_pmcb_real" == "no" ]]; then
    printf "  PASS  'command gh pr merge 5' recognized as merge\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  command-prefixed merge not recognized (got=%s)\n" "$_pmcb_real"; FAIL=$((FAIL + 1))
fi

# #1273: with the shell left in the design-token directory, a state directory made there read as a
# broken token and blocked every session. Without a waiting claim the hook has nothing to write.
echo ""
echo "── post-merge-confirm-bypass creates no state directory (#1273) ──"
_pmcb_tmp=$(mktemp -d)
git init -q "$_pmcb_tmp"
_pmcb_tokens="$_pmcb_tmp/.git/busdriver/design-review-needed.local.d"
mkdir -p "$_pmcb_tokens"
for _pmcb_cmd in 'gh pr merge 5' 'echo gh pr merge 5'; do
    TOTAL=$((TOTAL + 1))
    _pmcb_rc=0
    jq -n --arg c "$_pmcb_cmd" --arg d "$_pmcb_tokens" \
        '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}, tool_response: {stdout: "", stderr: ""}}' \
        | env -u BUSDRIVER_STATE_DIR bash "$PMCB" >/dev/null 2>&1 || _pmcb_rc=$?
    if [[ "$_pmcb_rc" == 0 && -z "$(ls -A "$_pmcb_tokens")" ]]; then
        printf "  PASS  '%s' leaves the token directory empty\n" "$_pmcb_cmd"; PASS=$((PASS + 1))
    else
        printf "  FAIL  '%s' (rc=%s) left: %s\n" "$_pmcb_cmd" "$_pmcb_rc" "$(ls -A "$_pmcb_tokens")"; FAIL=$((FAIL + 1))
    fi
done
rm -rf "$_pmcb_tmp"

# ═══════════════════════════════════════════════════════════════════════
# RESULTS
# ═══════════════════════════════════════════════════════════════════════
echo ""
echo "── Results: $PASS/$TOTAL passed ────────────────────────────"
if [[ "$FAIL" -gt 0 ]]; then
    echo "   $FAIL FAILED"
    exit 1
fi
echo "   All passed."
exit 0
