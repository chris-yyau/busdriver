#!/bin/bash
# tests/test-ultra-oracle-ego-teardown.sh — how an ego lite consult ends when it is cancelled or a call is
# lost: what is closed, when the lock is kept, and that late work finds no permit
# (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md, "Teardown"). In-process, with a fake ego-browser.
# shellcheck disable=SC2034  # ST, ERR, HINT and SAID are read by chk (tests/lib/uora-test-env.sh)
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
. "$DIR/tests/lib/uora-test-env.sh"
uora_env; cd "$T" || exit 1
# shellcheck source=/dev/null
source "$DIR/scripts/lib/ultra-oracle.sh"
uora_inproc
uora_fast_clock
ID=6a1f0c2e-1111-4222-8333-0000000c0de0
# Everything else on the machine that ego-browser sessions share; no consult may end it.
( exec -a 'ego lite' /bin/sleep 600 ) & DECOY=$!

# kept <label>: the lock names this core and run, and the operator is told how
# to clear it. Clears it for the next case.
kept() {
  local lf pid tag tagl
  lf="$(uora_lock)"; tag="$(basename "$(uora_rd)")"; tag="${tag#run-}"
  read -r _ _ pid tagl <"$lf"
  if [ -n "$pid" ] && [ "$pid" = "$(cat "$F/core.pid")" ] && [ "$tagl" = "$tag" ]; then pass "$1: the lock names the core's pid and run"; else fail "$1: lock '$(cat "$lf")', core $(cat "$F/core.pid"), run $tag"; fi
  if [[ "$SAID" == *"kept its lock"* && "$SAID" == *"ps -p $pid"* && "$SAID" == *"rm -f '$lf'"* && "$HINT" == *"kept its lock"* ]]; then pass "$1: ...and the recovery line is printed"; else fail "$1: said $SAID; hint $HINT"; fi
  rm -f "$lf"
}
second() { sed -n 2p "$OUT.err"; }

# --- a lost call whose space closes, or whose result arrives after all: the lock is released
uora_run blocking 'upload=@lost'
chk "a lost upload, closed" error upload
uora_run blocking 'j-send=@lost' 'j-id*=+9 NOID'
chk "a lost send, closed" error submit-uncertain
uora_run blocking 'close=@lost'
chk "the second close works -> ok" ok ''
uora_run blocking 'open=@lost' 'close=ABSENT'
chk "a lost open that made no space" error child-died
[ -z "$(second)" ] && pass "...needs no cleanup notice" || fail "notice: $(second)"
uora_run blocking 'open=@lost' 'close*=@lost'
chk "a lost open that cannot be closed" error child-died 'could not be closed'
[ "$(second)" = tab-cleanup ] && [ "$(uora_count close)" = 2 ] && pass "...is reported after two tries" || fail "notice: $(second), closes $(uora_count close)"
uora_run blocking 'j-archive=@lost' 'close*=@lost'
chk "a lost archive that cannot be closed -> ok" ok archive 'could not be closed'
uora_run blocking 'j-id=HANDED' 'close=HANDED'
chk "control taken, nothing lost" error submit-uncertain 'could not be closed'
[ "$(uora_count close)" = 1 ] && pass "...ends the closes" || fail "closes: $(uora_count close)"
IFS=$'\n\t'; UORA_REAL_NAPS=1 uora_run blocking 'upload=@late 2 UPLOADED' 'close*=@lost'; IFS=$' \t\n'   # a caller's IFS changes nothing
chk "a lost upload that finishes in the teardown" error upload 'could not be closed'
[ "$(cat "$F/stopped" 2>/dev/null)" = upload ] && [ ! -e "$F/acted" ] && pass "...and finds no permit" || fail "late upload: stopped '$(cat "$F/stopped" 2>/dev/null)', acted '$(cat "$F/acted" 2>/dev/null)'"
uora_run blocking 'upload=@lost' 'close=@lost' 'close=@lost' 'close=CLOSED'
chk "a third close, after the wait, works" error upload

# --- a lost call that may still act: the lock is kept
uora_run blocking 'upload=@lost' 'close*=@lost'
chk "a lost upload that cannot be closed" error upload 'could not be closed' 1
[ "$(uora_count close)" = 4 ] && pass "...after four closes" || fail "closes: $(uora_count close)"
kept "a lost upload"
uora_run background 'j-send=@lost' 'j-id*=+9 NOID' 'close*=@lost'
chk "background: a lost send that cannot be closed" 'rc=1' submit-uncertain 'dispatch.err says how' 1
kept "background: a lost send"
uora_run blocking 'j-send=@lost' 'j-id*=+9 NOID' 'close=HANDED'
chk "a lost send while the operator has control" error submit-uncertain 'could not be closed' 1
[ "$(uora_count close)" = 1 ] && pass "...is closed once" || fail "closes: $(uora_count close)"
kept "a lost send under operator control"
uora_run blocking 'j-send=@lost' 'j-id*=+9 NOTICE' 'j-press=@late 0 PRESSED' 'close*=@lost'
chk "a lost send and a lost press, only the press answers" error submit-uncertain '' 1
[ "$(cat "$F/acted" 2>/dev/null)" = j-press ] || fail "the lost press never answered"
kept "only one of two lost calls answered"

# --- cancels. sig <sig> <scenario…> waits until the fake is waiting in a call, then signals the core.
until_ok() { local i=0; until "$@"; do i=$((i + 1)); [ "$i" -lt 200 ] || return 1; command sleep 0.1; done; }
uora_called() { grep -q "^$1 " "$F/calls" 2>/dev/null; }   # the fake logs a call before it acts
core() { cut -d' ' -f3 "$(uora_lock)" 2>/dev/null; }
finish() { # reads the consult's outcome after a cancel
  until_ok "$1" || fail "the cancelled consult did not end"
  ERR="$(head -1 "$OUT.err" 2>/dev/null)" HINT="$(cat "$OUT.hint" 2>/dev/null)" SAID="$(cat "$T/said" 2>/dev/null)"
}
start() { # <mode> [<key=VALUE>…]
  local mode="$1"; shift
  uora_scenario "$@"; UORA_N=$((UORA_N + 1)); OUT="$T/out/c$UORA_N.md"; : >"$T/said"; command rm -f "$T/st"
  if [ "$mode" = blocking ]; then
    ( _uora_consult --prompt-file "$T/prompt.txt" --out "$OUT" >"$T/st.tmp" 2>"$T/said"; command mv "$T/st.tmp" "$T/st" ) &
  else
    _uora_consult --prompt-file "$T/prompt.txt" --out "$OUT" --mode background >/dev/null
  fi
}
ended() { [ -s "$T/st" ]; }
rced() { [ -f "$OUT.rc" ]; }

for s in TERM HUP; do
  start blocking 'j-attached=~30 ATTACHED'
  until_ok test -e "$F/waiting"; kill -"$s" "$(core)"; finish ended; ST="$(cat "$T/st")"
  chk "blocking: $s before the send" error cancelled 'was stopped'
  [ "$(uora_count j-send)" = 0 ] && [[ "$HINT" != *'may have happened'* ]] && [[ "$SAID" == *'was stopped'* ]] && pass "...sends nothing and says so" || fail "$s: calls $(uora_calls), hint $HINT, said $SAID"
  pgrep -f "$T/bin/ego-browser" >/dev/null && fail "$s: the CLI survived the cancel" || pass "...and ends its CLI"
done
uora_order_on; start background 'j-attached=~30 ATTACHED'
until_ok test -e "$F/waiting"; kill -TERM "$(core)"; finish rced; ST="rc=$(cat "$OUT.rc")"; got="$(uora_order)"
[[ "$got" == *"OUT.err OUT.hint record unlock OUT.rc " ]] && pass "background: .rc comes last, after the unlock" || fail "background: order $got"
chk "background: TERM before the send" 'rc=1' cancelled 'was stopped'

start background 'j-attached=~30 ATTACHED'
until_ok test -e "$F/waiting" || fail "the background consult never reached j-attached"
g="$(ps -o pgid= -p "$(core)" | tr -dc 0-9)"
if [ -n "$g" ] && [ "$g" != "$(ps -o pgid= -p "$$" | tr -dc 0-9)" ]; then kill -TERM -- "-$g"; else fail "the background consult has no group of its own"; kill -TERM "$(core)"; fi
finish rced; ST="rc=$(cat "$OUT.rc")"
chk "background: TERM to the whole group still writes .rc" 'rc=1' cancelled 'was stopped'

# The whole group is signalled after the core is over, while the publisher reads the status.
eval "real_$(declare -f _uora_status_of)"; mine="$(ps -o pgid= -p "$$" | tr -dc 0-9)"
_uora_status_of() {
  local g; g="$(ps -o pgid= -p "$(cat "$F/core.pid")" | tr -dc 0-9)"; [ -n "$g" ] || g="$(ps -o pgid= -p "$(exec /bin/sh -c 'echo $PPID')" | tr -dc 0-9)"
  [ -z "$g" ] || [ "$g" = "$mine" ] || { : >"$T/latehit"; kill -TERM -- "-$g"; command sleep 0.3; }
  real__uora_status_of "$@"
}
rm -f "$T/latehit"; start background; finish rced; ST="rc=$(cat "$OUT.rc" 2>/dev/null)"
eval "$(declare -f real__uora_status_of | sed '1s/^real_//')"
[ -e "$T/latehit" ] || fail "the group was never signalled"
chk "background: TERM to the group while .rc is written -> still ok" 'rc=0' ''

UORA_REAL_NAPS=1; start blocking 'j-send=@outlive 3 SENT' 'close*=@lost'
until_ok test -e "$F/outliving"; kill -TERM "$(core)"; finish ended; ST="$(cat "$T/st")"; UORA_REAL_NAPS=""
chk "TERM during a send that outlives its CLI" error cancelled 'A send may have happened'
[ "$(cat "$F/stopped" 2>/dev/null)" = j-send ] && [ ! -e "$F/acted" ] && pass "...which then finds no permit" || fail "late send: stopped '$(cat "$F/stopped" 2>/dev/null)', acted '$(cat "$F/acted" 2>/dev/null)'"

start blocking 'j-attached=~30 ATTACHED' 'close=~2 CLOSED'
until_ok test -e "$F/waiting"; p="$(core)"; rm -f "$F/waiting"; kill -TERM "$p"
until_ok test -e "$F/waiting"; kill -TERM "$p"; kill -HUP "$p"; finish ended; ST="$(cat "$T/st")"
chk "more signals during the teardown" error cancelled

start background 'close=~2 CLOSED'
until_ok test -e "$F/waiting"; p="$(core)"; kill -TERM "$p"; kill -HUP "$p"; finish rced; ST="rc=$(cat "$OUT.rc")"
chk "signals during the teardown of an answered consult -> still ok" 'rc=0' ''
[ -s "$OUT" ] && [ "$(uora_count close)" = 1 ] && pass "...which runs once" || fail "teardown ran twice: $(uora_calls)"

_UORA_RATE_SECS=60; start background 'j-poll=ERR rate 429'
until_ok uora_called j-poll; command sleep 0.5; s=$SECONDS; kill -TERM "$(core)"; finish rced; ST="rc=$(cat "$OUT.rc")"; _UORA_RATE_SECS=0
chk "TERM during the 60 s wait after a rate error" 'rc=1' cancelled "$ID"
[ $((SECONDS - s)) -le 10 ] && pass "...ends at once" || fail "took $((SECONDS - s)) s"

# A caller that has closed its end of stderr: the hint cannot be written, the teardown still ends.
uora_scenario 'j-home=ERR pro'; OUT="$T/out/pipe.md"
{ _uora_consult --prompt-file "$T/prompt.txt" --out "$OUT" 3>&1 >"$T/st" 2>&3; } | :
ST="$(cat "$T/st")" ERR="$(head -1 "$OUT.err")" HINT="$(cat "$OUT.hint")"
chk "stderr closed by the caller" error pro-unavailable

# A cleanup that fails is said, and the lock still goes. Apple's find then still reports success.
find() { case "$*" in *record.json\ -delete) return 0 ;; esac; command find "$@"; }
for m in blocking background; do
  uora_run "$m"
  case "$ST" in ok|rc=0) ;; *) fail "$m: a failed cleanup changed the status: $ST" ;; esac
  [ "$ERR" = run-cleanup ] && [ -z "$(uora_lock)" ] && [[ "$HINT" == *"could not be deleted"*"$(uora_rd)"* ]] && pass "$m: a failed cleanup is in the hint, with the run dir" || fail "$m: failed cleanup: $ERR, lock '$(uora_lock)', hint $HINT"
  rm -rf "$(uora_rd)"
done
printf 'x\0' >"$T/nul.txt"; uora_scenario; OUT="$T/out/earlyclean.md"
ST="$(_uora_consult --prompt-file "$T/nul.txt" --out "$OUT" 2>/dev/null)"; unset -f find
[ "$ST $(tr '\n' ' ' <"$OUT.err")" = "error input run-cleanup " ] && grep -q "$(uora_rd)" "$OUT.hint" && pass "...also before the core starts" || fail "early cleanup: $ST, $(cat "$OUT.err" "$OUT.hint")"
rm -rf "$(uora_rd)"

# The answer stays in the private run dir until the space is closed.
start background 'j-archive=~2 ARCHIVED'
until_ok test -e "$F/waiting"; [ -s "$(uora_rd)/answer.txt" ] && [ ! -e "$OUT.tmp" ] && pass "an accepted answer waits in the run dir" || fail "answer: $(ls "$(uora_rd)" "$OUT"*)"
finish rced; ST="rc=$(cat "$OUT.rc")"
chk "...and is then published" 'rc=0' ''
[ -s "$OUT" ] && [ ! -e "$OUT.tmp" ] || fail "published: $(ls "$OUT"*)"

# A signal between the fork of a call, or of its watchdog, and the line that records its pid.
eval "fast_$(declare -f sleep)"
sleep() { [ "$1" != 45 ] || exec -a "$T/watchdog" /bin/sleep 45; fast_sleep "$@"; }   # findable by its name
for v in _UORA_JOB _UORA_DOG; do
  set -T
  # shellcheck disable=SC2064  # $v is meant to expand now
  trap "[ \"\$BASH_COMMAND\" != '$v=\$!' ] || [ \"\$_UORA_N\" != 5 ] || { echo $v >>'$T/raced'; kill -TERM \"\$_UORA_PID\"; }" DEBUG
  start background 'j-attached=~30 ATTACHED'
  trap - DEBUG; set +T
  finish rced; ST="rc=$(cat "$OUT.rc")"
  chk "TERM before $v is recorded" 'rc=1' cancelled
  pgrep -f "$T/bin/ego-browser" >/dev/null && fail "$v: the CLI survived" || pass "...ends the CLI"
  pgrep -f "$T/watchdog" >/dev/null && fail "$v: the watchdog survived" || pass "...and its watchdog"
done
[ "$(uniq "$T/raced" | tr '\n' ' ')" = "_UORA_JOB _UORA_DOG " ] || fail "the race was not hit: $(cat "$T/raced")"

# A signal just before J-send is launched: that call is not lost, so the lock goes even if the space stays open.
set -T; rm -f "$T/raced"
# shellcheck disable=SC2064  # $T is meant to expand now
trap "[ \"\$BASH_COMMAND\" != 'set -m' ] || [ \"\$_UORA_N\" != 6 ] || [ -e '$T/raced' ] || { : >'$T/raced'; kill -TERM \"\$_UORA_PID\"; }" DEBUG
start background 'close*=HANDED'
trap - DEBUG; set +T
finish rced; ST="rc=$(cat "$OUT.rc")"
[ -e "$T/raced" ] || fail "the launch window was not hit"
chk "TERM just before J-send is launched" 'rc=1' cancelled 'could not be closed'
[ "$(uora_count j-send)" = 0 ] && [[ "$HINT" != *'may have happened'* ]] && pass "...is not taken for a send" || fail "calls $(uora_calls), hint $HINT"

# A signal between the lock's ln and the function's return.
ln() { command ln "$@" || return; case "$2" in *.lock) kill -TERM "$(cut -d' ' -f3 "$2")" ;; esac; }
start background; finish rced; ST="rc=$(cat "$OUT.rc")"; unset -f ln
chk "TERM during the lock's ln" 'rc=1' cancelled
[ -z "$(uora_calls)" ] && pass "...makes no call" || fail "calls: $(uora_calls)"

# --- waiting for another consult's lock
LF="$(_ultra_oracle_lock_file ego-lite)"
echo "beef 1 4242 00112233445566aa" >"$LF"
UORA_CAP=120 uora_run background
chk "a lock held past the cutoff" 'rc=124' timeout "never got the browser lock, so nothing was sent: gave up waiting for the consult lock: $LF (pid 4242, run 00112233445566aa)" 1
[[ "$HINT" == *"rm -f '$LF'" ]] && pass "...the hint says how to clear it" || fail "hint: $HINT"
[[ "$SAID" == *"pid 4242, run 00112233445566aa"* ]] && [ -z "$(uora_calls)" ] && [ "$(cat "$LF")" = "beef 1 4242 00112233445566aa" ] && pass "...is left alone and named" || fail "said $SAID, calls $(uora_calls)"
UORA_CAP=120 uora_run blocking
chk "...in blocking mode" timeout timeout "so nothing was sent: gave up waiting for the consult lock: $LF" 1
start background; command sleep 1; rm -f "$LF"; finish rced; ST="rc=$(cat "$OUT.rc")"
chk "a lock released in time -> ok" 'rc=0' ''
eval "real$(declare -f _ultra_oracle_browser_lock)"
_ultra_oracle_browser_lock() { return 1; }   # the time ran out with no lock there
uora_run blocking
chk "no lock is there, but the time is up" timeout timeout 'so nothing was sent: its time ran out first'
eval "$(declare -f real_ultra_oracle_browser_lock | sed '1s/^real//')"

kill -0 "$DECOY" 2>/dev/null && pass "no consult signalled the shared browser" || fail "the shared browser was signalled"
kill "$DECOY"
exit "$FAIL"
