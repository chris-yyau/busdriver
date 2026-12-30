#!/usr/bin/env bash
# tests/test-bounded-run-1682.sh
#
# A tracing script put wrappers for cat, tail and rm first on PATH, the wrappers called those
# same names, and the machine had to be rebooted. Runs such a wrapper through
# scripts/bounded-run.sh: it must be stopped within the limit with no process left behind.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN="$ROOT/scripts/bounded-run.sh"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
fail=0
unset SEEN DEPTH BASH_ENV PERL5OPT PERL5LIB
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (expected '$2', got '$3')"; fail=1; fi; }
# left() must not pass on the group of an earlier run.
new_run() { : > "$TMP/groups"; }
# Every script records its process group, so left() also sees tools it started. Zombies are gone.
script() {
  printf '#!/bin/bash\n[ -n "${SEEN:-}" ] || { ps -o pgid= -p $$ >> "%s" || exit 99; export SEEN=1; }\n%s\n' "$TMP/groups" "$2" > "$TMP/$1"
  chmod +x "$TMP/$1"; new_run
}
left() {
  sleep 0.3
  ps -axo pgid=,stat= > "$TMP/ps" && [ -s "$TMP/ps" ] && [ -s "$TMP/groups" ] || { echo "ps failed"; return; }
  awk 'NR == FNR { g[$1]; next } ($1 in g) && $2 !~ /^Z/ { n++ } END { print n + 0 }' "$TMP/groups" "$TMP/ps"
}

rc=0; out=$(printf 'in' | /bin/bash -p "$RUN" 20 -- /bin/bash -c 'cat; echo " out"; exit 3') || rc=$?
check "output, input and exit status pass through" "3 in out" "$rc $out"

# The incident. The wrapper stops by itself at depth 7 (255 processes at most, after 10 s), so a
# broken bounded-run cannot hang the machine that runs this test, and cannot pass it either.
mkdir "$TMP/shims"
script shims/cat '[ -z "${DEPTH:-}" ] || : > "$0.again"
[ "${DEPTH:-0}" -ge 7 ] && exit 0
export DEPTH=$((${DEPTH:-0} + 1))
sleep 1.5
cat & cat & wait'
SECONDS=0; rc=0
PATH="$TMP/shims:$PATH" /bin/bash -p "$RUN" 4 -- "$TMP/shims/cat" 2>"$TMP/err" || rc=$?
check "a wrapper that calls itself is stopped at the limit" "124 1 again" "$rc $(grep -c 'stopped at the 4 s limit' "$TMP/err") $([ -e "$TMP/shims/cat.again" ] && echo again)"
check "within a few seconds of it" yes "$([ "$SECONDS" -le 8 ] && echo yes || echo "no, $SECONDS s")"
check "with no process left behind" 0 "$(left)"

# bash 3.2 gives up at the first refused fork, so the loop is a subshell and what waits needs no fork.
script spawn '(for i in $(seq 300); do "$0.child" "$i" & done; wait); exec -a "$0" sleep 30'
script spawn.child ': > "$0.$1"; exec -a "$0" sleep 30'
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP: the process cap does not bind root"
else
  # Wide margins: a busy machine starts and ends dozens of other processes meanwhile. The default cap
  # of 200 is over the upper one.
  rc=0; LC_ALL=C /bin/bash -p "$RUN" 3 --procs 60 -- "$TMP/spawn" 2>"$TMP/err" || rc=$?
  n=$(find "$TMP" -name 'spawn.child.*' | wc -l | tr -d ' ')
  check "the process cap lets some of 300 children start and refuses the rest" "124 yes refused" \
    "$rc $([ "$n" -gt 0 ] && [ "$n" -lt 180 ] && echo yes || echo "no, $n started") $(grep -q 'fork:.*Resource temporarily unavailable' "$TMP/err" && echo refused)"
  check "and none is left behind" 0 "$(left)"
fi

script leaves '"$0.child" & for i in $(seq 50); do [ ! -e "$0.up" ] || exit 0; sleep 0.1; done; exit 1'
script leaves.child ': > "${0%.child}.up"; exec -a "$0" sleep 30'
rc=0; /bin/bash -p "$RUN" 20 -- "$TMP/leaves" || rc=$?
check "a background child does not outlive the command" "0 0" "$rc $(left)"

# It ends by itself after a minute, so a broken bounded-run leaves nothing for good.
script stubborn 'trap "" TERM INT HUP; for i in $(seq 300); do sleep 0.2; done'
new_run
SECONDS=0; rc=0; /bin/bash -p "$RUN" 1 -- "$TMP/stubborn" 2>/dev/null || rc=$?
check "a command that ignores signals is killed" "124 0 yes" "$rc $(left) $([ "$SECONDS" -le 6 ] && echo yes || echo "no, $SECONDS s")"

SECONDS=0; rc=0
/bin/bash -p "$RUN" 1 -- /usr/bin/perl -MPOSIX -e 'setsid() == $$ && open(F, ">", shift) && print(F $$) && close F or exit 3; sleep 30' "$TMP/own" 2>"$TMP/err" || rc=$?
check "a command that leaves the group is killed" "124 1 yes gone" \
  "$rc $(grep -c 'stopped at' "$TMP/err") $([ "$SECONDS" -le 5 ] && echo yes || echo "no, $SECONDS s") $([ -s "$TMP/own" ] && ! kill -0 "$(cat "$TMP/own")" 2>/dev/null && echo gone)"

# Its group is recorded once the command runs.
started() { for i in $(seq 100); do [ ! -s "$TMP/groups" ] || return 0; sleep 0.1; done; echo "FAIL: the command did not start"; exit 1; }
new_run
/bin/bash -p "$RUN" 20 -- "$TMP/stubborn" & pid=$!
started; SECONDS=0; kill -TERM "$pid"; rc=0; wait "$pid" || rc=$?
check "stopping bounded-run stops the command at once" "143 0 yes" "$rc $(left) $([ "$SECONDS" -le 6 ] && echo yes || echo "no, $SECONDS s")"

new_run
/bin/bash -p "$RUN" 20 -- "$TMP/stubborn" & pid=$!
started; before=$(left); kill -KILL "$pid"; rc=0; wait "$pid" 2>/dev/null || rc=$?; sleep 1
check "killing bounded-run outright still ends the command" "137 yes 0" "$rc $([ "$before" -gt 0 ] && echo yes || echo no) $(left)"

SECONDS=0
( trap '' PIPE; i=0; while [ "$i" -lt 20000 ]; do echo xxxxxxxxxxxxxxxxxxxx || break; i=$((i + 1)); done; : > "$TMP/fed" ) 2>/dev/null \
  | /bin/bash -p "$RUN" 20 -- /bin/bash -c 'exec < /dev/null; for i in $(seq 90); do [ ! -e "$0" ] || exit 0; sleep 0.2; done; exit 1' "$TMP/fed"; rc=$?
check "a command that closes its input lets the producer finish" "0 yes" "$rc $([ "$SECONDS" -le 12 ] && echo yes || echo "no, $SECONDS s")"

SECONDS=0
/bin/bash -p "$RUN" 20 -- /bin/bash -c 'exec > /dev/null 3>&-; for i in $(seq 90); do [ ! -e "$0" ] || exit 0; sleep 0.2; done; exit 1' "$TMP/read" 3>&1 \
  | { cat; : > "$TMP/read"; }; rc=${PIPESTATUS[0]}
check "a command that closes its output lets the consumer finish" "0 yes" "$rc $([ "$SECONDS" -le 12 ] && echo yes || echo "no, $SECONDS s")"

new_run
SECONDS=0
rc=$( { /bin/bash -p "$RUN" 1 -- "$TMP/stubborn"; echo $? > "$TMP/rc"; } 2>&1 | true; sleep 3; cat "$TMP/rc")
check "a closed stderr does not stop the cleanup" "124 0 yes" "$rc $(left) $([ "$SECONDS" -le 9 ] && echo yes || echo "no, $SECONDS s")"

rc=0; out=$(/bin/bash -p "$RUN" 20 -- /bin/bash -c 'sleep 0.5; cat || exit 3; echo err >&2 || exit 4; echo out' 0<&- 2>&-) || rc=$?
check "closed input and stderr" "0 out" "$rc $out"

rc=0; /bin/bash -p "$RUN" 20 -- /bin/bash -c '[ /dev/stdin -ef /dev/null ] && [ /dev/stdout -ef /dev/null ]' 0<&- 1>&- || rc=$?
check "closed input and output become /dev/null" 0 "$rc"

rc=0; out=$(/bin/bash -p "$RUN" 2>&1) || rc=$?
check "bad usage says how to call it" "2 1" "$rc $(printf '%s\n' "$out" | grep -c '^bounded-run: usage: ')"

rc=0; out=$(PERL5OPT=-Mnosuchmodule cap=mine /bin/bash -p "$RUN" 20 -- /bin/bash -c 'echo "$PERL5OPT $cap"' 2>&1) || rc=$?
check "the caller's settings reach the command and not bounded-run" "0 -Mnosuchmodule mine" "$rc $out"

# bash -p has lost the caller's options by then; its own, -p among them, must not take their place.
rc=0; out=$(env SHELLOPTS=noglob BASHOPTS=extglob /bin/bash -p "$RUN" 20 -- /bin/bash -c 'case "$-" in (*p*) echo privileged ;; (*) echo plain ;; esac; ! env | grep -E "^(SHELL|BASH)OPTS="') || rc=$?
check "the runner's shell options do not reach the command" "0 plain" "$rc $out"

echo 'echo started >> "$STARTS"' > "$TMP/startup"
rc=0; STARTS="$TMP/starts" BASH_ENV="$TMP/startup" "$RUN" 20 -- /bin/bash -c : || rc=$?
check "a BASH_ENV startup file runs for the command only" "0 1" "$rc $(grep -c started "$TMP/starts")"

rc=0; /bin/bash -p "$RUN" 20 -- /bin/bash -c 'exit 124' 2>"$TMP/err" || rc=$?
check "a command's own 124 is not called a time limit" "124 0" "$rc $(grep -c 'stopped at' "$TMP/err")"

rc=0; /bin/bash -p "$RUN" 5 -- "$TMP/missing" 2>/dev/null || rc=$?
# bash 3.2 (macOS) says 126 for a missing path, newer ones 127
check "a command that does not exist" yes "$(case "$rc" in (126 | 127) echo yes ;; (*) echo "no, $rc" ;; esac)"
for bad in "5 -- git status" "5 -- /usr/bin/GIT status" "5 -- gh --version" "5 -- env git status" "5 --procs 9 -- sudo -n /usr/bin/gh pr" "0 -- true" "5" "5 true" "5 --" "5 --procs x -- true" "-- true" ""; do
  rc=0
  # shellcheck disable=SC2086  # split on purpose
  /bin/bash -p "$RUN" $bad 2>/dev/null || rc=$?
  check "bad usage is refused: '$bad'" 2 "$rc"
done

# Claude hears about it at session start, with a path that works.
ctx=$(cd "$TMP" && HOME="$TMP" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$ROOT/hooks/gate-scripts/load-orchestrator.sh" </dev/null 2>/dev/null \
  | python3 -c 'import json, sys; print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])')
path=$(printf '%s\n' "$ctx" | sed -nE 's/.*`\/bin\/bash -p "([^"]*bounded-run\.sh)".*/\1/p')
check "session start names the script by its real path" "$RUN" "$path"

exit "$fail"
