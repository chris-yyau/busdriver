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

# Runs the real SessionStart script; prints "<rc> <notice|none> <brief|no-brief>".
start() {
  local rc=0 out
  out=$(cd "$TMP" && printf '%s' "$1" | HOME="$TMP" CLAUDE_PLUGIN_ROOT="$ROOT" \
    bash "$ROOT/hooks/gate-scripts/load-orchestrator.sh" 2>"$TMP/err") || rc=$?
  printf '%s' "$out" | python3 -c '
import json, sys
c = json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]
print(sys.argv[1], "notice" if c.startswith("## The machine restarted") else "none",
      "brief" if "Orchestrator Session Brief" in c else "no-brief")' "$rc"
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
check "a value that is not a number: nothing" "0 none brief" "$(start "$(resume resume '"soon"')")"
check "a broken payload: the brief still loads" "0 none brief" "$(start '{"seconds_since_last_response":')"
# start runs in a subshell, but its stderr file is the last run's
check "and the failure is reported" 1 "$(grep -c 'restart_notice.py failed' "$TMP/err")"

exit "$fail"
