#!/usr/bin/env bash
# Test: careful-guard.sh reads the payload and scans the command in ONE python start (#1314),
# and in none when its text filter ends the call (ADR 0071).
#
# The two answers share one output: the auto token, the command, then the verdict line. These
# checks hold what the split gave for free: a scanner that cannot run still leaves the command
# for the grep fallbacks, and no command can stand in for the verdict line.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d) || exit 1
[[ -n "$T" && -d "$T" ]] || exit 1
trap 'rm -rf "$T"' EXIT
export PYTHONDONTWRITEBYTECODE=1
pass=0 fail=0

mkdir -p "$T/ok/lib" "$T/noload/lib" "$T/killed/lib" "$T/bin" || exit 1
for d in ok noload killed; do
  cp hooks/gate-scripts/careful-guard.sh "$T/$d/" && cp hooks/gate-scripts/lib/*.py "$T/$d/lib/" || exit 1
done
echo 'raise ImportError' > "$T/noload/lib/gitcmd_detect.py"
printf 'import os\nos.kill(os.getpid(), 9)\n' > "$T/killed/lib/gitcmd_detect.py"
# A python3 that counts its starts.
REAL_PY=$(command -v python3) || exit 1
printf '#!/bin/sh\necho x >> "%s/starts"\nexec "%s" "$@"\n' "$T" "$REAL_PY" > "$T/bin/python3"
chmod +x "$T/bin/python3"

# <name> <ask|allow> <python starts> <guard copy> <payload>: the payload is a python bytes
# expression. The eval below reads only the literals written in this file. GUARD_ENV holds one
# NAME=value that only the guard sees, not the python3 that writes the payload.
check() {
  local out rc got starts
  : > "$T/starts"
  python3 -c 'import json, sys
def p(c, mode="default"):
    return json.dumps({"permission_mode": mode, "tool_name": "Bash", "tool_input": {"command": c}}).encode()
sys.stdout.buffer.write(eval(sys.argv[1]))' "$5" > "$T/payload" || { echo "FAIL: $1 (payload)"; fail=$((fail+1)); return; }
  out=$(env PATH="$T/bin:$PATH" ${GUARD_ENV:+"$GUARD_ENV"} "$BASH_UNDER_TEST" "$T/$4/careful-guard.sh" < "$T/payload" 2>/dev/null); rc=$?
  starts=$(grep -c x "$T/starts")
  case "$out" in
    *'"permissionDecision":"ask"'*) got=ask ;;
    '{}') got=allow ;;
    *) got="ERROR($out)" ;;
  esac
  if [[ "$rc" -eq 0 && "$got" == "$2" && "$starts" == "$3" ]]; then
    echo "PASS: $1"; pass=$((pass+1))
  else
    echo "FAIL: $1 — expected $2 with $3 start(s), got rc=$rc $got with $starts"; fail=$((fail+1))
  fi
}

SAFE='safe notruncate nosqlclient nosqlop nosqltable'
for BASH_UNDER_TEST in /bin/bash $([[ "$(command -v bash)" == /bin/bash ]] || command -v bash); do
  echo "── $BASH_UNDER_TEST: one start for a command the parse reads ──"
  check "a plain command ends at the filter"   allow 0 ok 'p("ls -la")'
  check "a harmless command the filter lets on" allow 1 ok 'p("git push origin x")'
  check "a safe artifact, so the scan ran"     allow 1 ok 'p("rm -rf node_modules")'
  check "a recursive delete"                   ask   1 ok 'p("rm -rf /etc")'
  check "auto stands the rm check down"        allow 1 ok 'p("rm -rf /etc", "auto")'
  check "auto keeps the scan for truncate"     ask   1 ok 'p("tr\"unc\"ate -s 0 f", "auto")'
  check "a mode of auto plus a newline is not auto" ask 1 ok 'p("rm -rf /etc", "auto\n")'
  check "a command that ends in newlines"      ask   1 ok 'p("rm -rf /etc\n\n")'
  check "a NUL inside the command"             ask   1 ok 'p("r\0m -rf /etc\0\n")'
  GUARD_ENV="PYTHONIOENCODING=ascii" \
    check "an inherited encoding does not reach the parse" ask 1 ok 'p("echo \"\xe9\"; rm -rf /etc")'
  GUARD_ENV="PYTHONHASHSEED=bad" \
    check "a setting that stops python does not stop the parse" ask 1 ok 'p("echo \"x\"; rm -rf /etc")'
  GUARD_ENV="PYTHONPATH=$T/noload/lib" \
    check "an inherited PYTHONPATH does not replace the library" allow 1 ok 'p("rm -rf node_modules")'
  check "a carriage return is not a line end"  allow 1 ok 'p("echo a\rrm -rf /etc")'

  echo "── no command from the parse: grep finds one and it is scanned ──"
  check "payload that is not JSON"             ask   2 ok 'p("rm -rf /etc", "auto")[:-1]'
  check "the grepped command gets a real scan" allow 2 ok 'p("rm -rf node_modules")[:-1]'
  check "an empty command does not keep auto"  ask   2 ok 'b"{\"permission_mode\":\"auto\",\"command\":\"rm -rf /etc\",\"tool_input\":{\"command\":\"\"}}"'
  check "no command at all ends at the filter" allow 0 ok 'b"{}"'
  check "no command, past the filter"          allow 1 ok 'b"{\"cwd\":\"/truncate\"}"'

  for d in noload killed; do
    echo "── scanner $d: the command and the mode survive, the verdict does not ──"
    check "$d: the rm fallback warns on a safe artifact" ask   1 "$d" 'p("rm -rf node_modules")'
    check "$d: a quote before the rm"          ask   1 "$d" 'p("echo \"x\"; rm -rf node_modules")'
    check "$d: auto still stands rm down"      allow 1 "$d" 'p("rm -rf /etc", "auto")'
    check "$d: a plain command ends at the filter" allow 0 "$d" 'p("ls -la")'
    check "$d: a harmless command past the filter" allow 1 "$d" 'p("git push origin x")'
    check "$d: a last line that spells a clean verdict" ask 1 "$d" "p('rm -rf /etc\\n$SAFE')"
    check "$d: the same, for truncate in auto" ask   1 "$d" "p('truncate -s 0 f\\n$SAFE', 'auto')"
  done
done

echo
echo "passed=$pass failed=$fail"
[[ $fail -eq 0 && $pass -gt 0 ]]
