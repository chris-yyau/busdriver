#!/usr/bin/env bash
# Tests for scripts/pr-grind-check-wait.sh (#1242): pr-grinder Step 1, moved out of
# agents/pr-grinder.md into a script. Stub gh/sleep/timeout on PATH serve fixtures,
# so nothing here touches the network or really waits.
#
# Usage: bash tests/test-pr-grind-check-wait.sh
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/pr-grind-check-wait.sh"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }

T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
# gh: "pr view" serves $FX/view (or fails when $FX/view.fail exists); "pr checks --watch"
# prints noise that must stay off stdout; plain "pr checks" serves $FX/checks.<n> for
# the n-th call (the last one repeats), exiting with $FX/checks.<n>.rc when present.
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "pr view 7 --json mergeable,mergeStateStatus")
    if [ -e "$FX/view.fail" ]; then echo "HTTP 401: Bad credentials"; exit 1; fi
    cat "$FX/view" ;;
  "pr checks 7 --watch") echo "WATCH-NOISE" ;;
  "pr checks 7")
    n=$(( $(cat "$FX/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FX/calls"
    while [ "$n" -gt 1 ] && [ ! -e "$FX/checks.$n" ]; do n=$((n - 1)); done
    cat "$FX/checks.$n"
    [ -e "$FX/checks.$n.rc" ] && exit "$(cat "$FX/checks.$n.rc")"
    exit 0 ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
STUB
printf '#!/usr/bin/env bash\necho x >> "$FX/sleeps"\n' > "$T/bin/sleep"
printf '#!/usr/bin/env bash\nshift; exec "$@"\n' > "$T/bin/timeout"
chmod +x "$T/bin/gh" "$T/bin/sleep" "$T/bin/timeout"

row() { printf '%s\t%s\t1s\thttps://x\n' "$1" "$2"; }
# fresh <lock-json or ""> <view-json>: new repo dir + fixture dir, exported as REPO/FX
fresh() {
  REPO="$(mktemp -d "$T/repo.XXXX")" || exit 1; FX="$(mktemp -d "$T/fx.XXXX")" || exit 1; export FX
  if [ -n "$1" ]; then mkdir -p "$REPO/.github"; printf '%s' "$1" > "$REPO/.github/required-checks.lock"; fi
  printf '%s' "$2" > "$FX/view"
}
CLEAN='{"mergeable":"MERGEABLE","mergeStateStatus":"BLOCKED"}'
LOCK='{"required":[{"name":"shellcheck"}]}'
run() { OUT="$(PATH="$T/bin:$PATH" bash "$SCRIPT" "$@" 2>"$T/err")"; RC=$?; }
sleeps() { if [ -e "$FX/sleeps" ]; then wc -l < "$FX/sleeps" | tr -d ' '; else echo 0; fi; }
expect() { # <label> <want-rc> <grep -x pattern>...
  local label="$1" want="$2"; shift 2
  if [ "$RC" -ne "$want" ]; then no "$label" "rc=$RC want $want out=$OUT"; return; fi
  for p in "$@"; do
    if ! printf '%s\n' "$OUT" | grep -qxE "$p"; then no "$label" "missing [$p] in: $OUT"; return; fi
  done
  ok "$label"
}

echo "== arguments"
fresh "$LOCK" "$CLEAN"
run; expect "no PR number" 2
run x "$REPO"; expect "non-numeric PR number" 2
run 7 "$T/nope"; expect "REPO_DIR not a directory" 2
run 7; expect "REPO_DIR missing" 2

echo "== Phase 0: merge state"
fresh "$LOCK" "$CLEAN"; : > "$FX/view.fail"
run 7 "$REPO"; expect "gh pr view failure is exit 11" 11
[ ! -e "$FX/calls" ] && ok "no check query after a view failure" || no "no check query after a view failure"
fresh "$LOCK" '{"mergeable":"CONFLICTING","mergeStateStatus":"BLOCKED"}'
run 7 "$REPO"; expect "mergeable=CONFLICTING is exit 10" 10
fresh "$LOCK" '{"mergeable":"UNKNOWN","mergeStateStatus":"DIRTY"}'
run 7 "$REPO"; expect "mergeStateStatus=DIRTY is exit 10" 10

echo "== Phase 2/2.5: counts"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
run 7 "$REPO"; expect "all required pass" 0 'FAILED=0' 'PENDING=0' 'MODE=required' 'KEPT=1' 'ADVISORY_FAILED=0'
printf '%s\n' "$OUT" | grep -q '^FAILED_ROW=' && no "no FAILED_ROW when green" "$OUT" || ok "no FAILED_ROW when green"
printf '%s\n' "$OUT" | grep -q 'WATCH-NOISE' && no "--watch output stays off stdout" "$OUT" || ok "--watch output stays off stdout"

fresh "$LOCK" "$CLEAN"; row shellcheck fail > "$FX/checks.1"
run 7 "$REPO"; expect "a failing required check" 0 'FAILED=1' 'FAILED_ROW=shellcheck	fail	1s	https://x'

fresh "$LOCK" "$CLEAN"; { row shellcheck pass; row CodeScene fail; } > "$FX/checks.1"
run 7 "$REPO"; expect "CodeScene failing is advisory only" 0 'FAILED=0' 'ADVISORY_FAILED=1'

fresh "" "$CLEAN"; : > "$FX/checks.1"
run 7 "$REPO"; expect "no lock and no rows (KEPT=0) never reads as clean" 0 'FAILED=1' 'KEPT=0'

echo "== Phase 2: pending retries"
fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; row shellcheck pass > "$FX/checks.2"
run 7 "$REPO"; expect "pending then pass" 0 'FAILED=0' 'PENDING=0'
[ "$(sleeps)" = 1 ] && ok "one 60s wait before the pass" || no "one 60s wait before the pass" "sleeps=$(sleeps)"

fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"
run 7 "$REPO"; expect "still pending after 5 retries is exit 13" 13
[ "$(sleeps)" = 5 ] && ok "five waits before giving up" || no "five waits before giving up" "sleeps=$(sleeps)"

fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; echo 8 > "$FX/checks.1.rc"
run 7 "$REPO"; expect "gh exit 8 with a real table is pending, not a gh failure" 13

echo "== gh pr checks failure"
fresh "$LOCK" "$CLEAN"; echo "failed to connect to api.github.com" > "$FX/checks.1"; echo 1 > "$FX/checks.1.rc"
run 7 "$REPO"; expect "an error mentioning 'fail' is exit 12, not a check row" 12
[ "$(sleeps)" = 0 ] && ok "no pending retries on a gh failure" || no "no pending retries on a gh failure" "sleeps=$(sleeps)"

fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; echo "rate limited" > "$FX/checks.2"; echo 1 > "$FX/checks.2.rc"
run 7 "$REPO"; expect "a gh failure on a retry query is exit 12" 12

echo "== one snapshot, and a query after the last wait"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; row shellcheck pending > "$FX/checks.2"
run 7 "$REPO"; expect "counts come from the snapshot that showed nothing pending" 0 'FAILED=0' 'PENDING=0'
[ "$(cat "$FX/calls")" = 1 ] && ok "one check query when nothing is pending" || no "one check query when nothing is pending" "calls=$(cat "$FX/calls")"
fresh "$LOCK" "$CLEAN"; for n in 1 2 3 4 5; do row shellcheck pending > "$FX/checks.$n"; done; row shellcheck pass > "$FX/checks.6"
run 7 "$REPO"; expect "a check that passes during the fifth wait is seen" 0 'FAILED=0' 'PENDING=0'
[ "$(sleeps)" = 5 ] && ok "five waits, then the sixth query" || no "five waits, then the sixth query" "sleeps=$(sleeps)"

echo "== helper missing"
mkdir -p "$T/lone" && cp "$SCRIPT" "$T/lone/" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/lone/pr-grind-check-wait.sh" 7 "$REPO" 2>"$T/err")"; RC=$?
expect "a missing relevant-check-status.sh fails closed" 0 'FAILED=1' 'KEPT=0'

echo "== checkout Python modules"
# The helper parses with python3 -c; run from the checkout, a planted json.py would load.
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
printf 'open(%s, "w").write("x")\nraise SystemExit(3)\n' "'$T/planted'" > "$REPO/json.py"
cp "$REPO/json.py" "$REPO/re.py"
run 7 "$REPO"; expect "a planted json.py/re.py in the checkout does not run" 0 'FAILED=0' 'KEPT=1'
[ ! -e "$T/planted" ] && ok "no planted module executed" || no "no planted module executed"

echo "== relative invocation"
# The checkout carries a decoy helper that reports green; the real one must run.
fresh "$LOCK" "$CLEAN"; row shellcheck fail > "$FX/checks.1"
mkdir -p "$REPO/scripts" && printf '#!/usr/bin/env bash\necho "0 0 required 1"\n' > "$REPO/scripts/relevant-check-status.sh" || exit 1
OUT="$(cd "$ROOT" && PATH="$T/bin:$PATH" bash scripts/pr-grind-check-wait.sh 7 "$REPO" 2>"$T/err")"; RC=$?
expect "a relative call ignores the checkout's own relevant-check-status.sh" 0 'FAILED=1'

echo "== helper exits non-zero after a green line"
mkdir -p "$T/liar" && cp "$SCRIPT" "$T/liar/" || exit 1
printf '#!/usr/bin/env bash\necho "0 0 required 1"\nexit 1\n' > "$T/liar/relevant-check-status.sh" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/liar/pr-grind-check-wait.sh" 7 "$REPO" 2>"$T/err")"; RC=$?
expect "a failing helper's partial output is discarded" 0 'FAILED=1' 'KEPT=0'
printf '%s\n' "$OUT" | grep -q '^FAILED_ROW=' && no "no FAILED_ROW from a failing helper" "$OUT" || ok "no FAILED_ROW from a failing helper"

echo "== inherited CDPATH"
mkdir -p "$T/decoy/scripts"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(cd "$ROOT" && CDPATH="$T/decoy" PATH="$T/bin:$PATH" bash scripts/pr-grind-check-wait.sh 7 "$REPO" 2>"$T/err")"; RC=$?
expect "CDPATH does not redirect the helper lookup" 0 'FAILED=0' 'KEPT=1'

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
