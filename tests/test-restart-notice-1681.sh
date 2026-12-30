#!/usr/bin/env bash
# tests/test-restart-notice-1681.sh
#
# A session whose own script hung the machine went on after the reboot without saying so.
# SessionStart now tells a resumed session that the machine restarted since its last response.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (expected '$2', got '$3')"; fail=1; fi; }

# Prints "<rc> <notice|none> <brief|no-brief>" for an exit code and the hook's output.
verdict() {
  printf '%s' "$2" | python3 -c '
import json, sys
c = json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]
print(sys.argv[1], "notice" if c.startswith("## The machine restarted") else "none",
      "brief" if "Orchestrator Session Brief" in c else "no-brief")' "$1"
}
# Runs the real SessionStart script on a payload.
start() {
  local rc=0 out
  out=$(cd "$TMP" && printf '%s' "$1" | HOME="$TMP" CLAUDE_PLUGIN_ROOT="$ROOT" \
    bash "$ROOT/hooks/gate-scripts/load-orchestrator.sh" 2>"$TMP/err") || rc=$?
  verdict "$rc" "$out"
}
resume() { printf '{"hook_event_name":"SessionStart","source":"%s","seconds_since_last_response":%s}' "$1" "$2"; }

# Read apart from the code under test.
if [ -r /proc/uptime ]; then
  up=$(cut -d. -f1 /proc/uptime)
else
  up=$(( $(date +%s) - $(/usr/sbin/sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+).*/\1/') ))
fi

check "last response before the boot: notice" "0 notice brief" "$(start "$(resume resume $((up + 300)))")"
check "a forked session gets it too" "0 notice brief" "$(start "$(resume fork $((up + 300)))")"
check "last response just now: nothing" "0 none brief" "$(start "$(resume resume 0)")"
if [ "$up" -gt 120 ]; then
  check "last response a minute after the boot: nothing" "0 none brief" "$(start "$(resume resume $((up - 60)))")"
fi
check "a new session (no such field): nothing" "0 none brief" "$(start '{"hook_event_name":"SessionStart","source":"startup"}')"
check "no payload: nothing" "0 none brief" "$(start '')"
for bad in '"soon"' NaN Infinity 1e308; do
  check "since=$bad: nothing" "0 none brief" "$(start "$(resume resume "$bad")")"
  check "since=$bad: no error" 0 "$(grep -c 'restart_notice.py failed' "$TMP/err")"
done
check "a broken payload: the brief still loads" "0 none brief" "$(start '{"seconds_since_last_response":')"
# start runs in a subshell, but its stderr file is the last run's
check "and the failure is reported" 1 "$(grep -c 'restart_notice.py failed' "$TMP/err")"

# A machine without /proc whose sysctl fails: no boot time, and the reason on stderr.
out=$(cd "$ROOT/hooks/gate-scripts/lib" && python3 -B -c '
import subprocess
from unittest import mock
import restart_notice
for err in (subprocess.TimeoutExpired("sysctl", 2), subprocess.CalledProcessError(1, "sysctl"), FileNotFoundError("sysctl")):
    with mock.patch("builtins.open", side_effect=FileNotFoundError), mock.patch("subprocess.run", side_effect=err):
        print(restart_notice.boot_time())' 2>"$TMP/err" | tr '\n' ' ')
check "sysctl times out, exits non-zero or is missing: no boot time" "None None None " "$out"
check "and each failure is reported" 3 "$(grep -c '^restart_notice: no boot time' "$TMP/err")"

# Stdin that cannot be read. With it closed, the hook once waited on itself, so end the group on a hang.
for redirect in '<&-' '</'; do
  out=$(cd "$TMP" && HOME="$TMP" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -c '
import os, signal, subprocess, sys
p = subprocess.Popen(["bash", "-c", "exec bash \"$1\" " + sys.argv[2], "_", sys.argv[1]], start_new_session=True)
try:
    sys.exit(p.wait(60))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    sys.exit(124)' "$ROOT/hooks/gate-scripts/load-orchestrator.sh" "$redirect" 2>/dev/null)
  check "stdin $redirect: the brief still loads" "0 none brief" "$(verdict $? "$out")"
done

exit "$fail"
