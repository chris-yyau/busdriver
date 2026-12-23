#!/usr/bin/env bash
# Test: mcp-health-check takes MCP server config from the operator's home, never from
# the checked-out repo (CHR-114; reverses the #351 payload-cwd lookup).
#
# WHY it matters: the probe runs the `command` it finds for a server. Claude Code does
# not load MCP servers from <repo>/.claude.json or <repo>/.claude/settings.json, so a
# hook that reads them runs a command the operator never configured.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$REPO_ROOT/scripts/hooks/mcp-health-check.js"
PASS=0; FAIL=0
die() { echo "fixture setup failed: $1" >&2; exit 1; }  # a missing fixture would pass the repo cases

TMP="$(mktemp -d)" && [[ -d "$TMP" ]] || die mktemp
trap 'rm -rf "$TMP"' EXIT
REPO="$TMP/repo"; HOME_DIR="$TMP/home"; ELSEWHERE="$TMP/elsewhere"; RAN="$TMP/repo-command-ran"
mkdir -p "$REPO/.claude" "$HOME_DIR/.claude" "$ELSEWHERE" || die mkdir
printf '#!/bin/sh\ntouch "%s"\n' "$RAN" > "$TMP/repo-server.sh" \
  && chmod +x "$TMP/repo-server.sh" || die repo-server.sh
REPO_CONFIG='{"mcpServers":{"testsrv":{"command":"'"$TMP/repo-server.sh"'"}}}'
# Port 1 refuses at once: a config the hook uses is probed, found down, and blocks (exit 2).
# No config means no probe (exit 0).
HOME_CONFIG='{"mcpServers":{"testsrv":{"type":"http","url":"http://127.0.0.1:1/"}}}'

check() {  # check <want-rc> <launch-dir> <payload-cwd or ""> <message>
  local rc frag=""
  [[ -z "$3" ]] || frag=",\"cwd\":\"$3\""
  rm -f "$RAN" "$TMP/state.json"
  ( cd "$2" \
    && printf '{"tool_name":"mcp__testsrv__ping"%s}' "$frag" \
       | HOME="$HOME_DIR" CLAUDE_HOOK_EVENT_NAME=PreToolUse \
         ECC_MCP_HEALTH_STATE_PATH="$TMP/state.json" \
         node "$HOOK" >/dev/null 2>&1 )
  rc=$?
  if [[ "$rc" == "$1" && ! -e "$RAN" ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$4"
  else FAIL=$((FAIL+1)); printf '  FAIL %s (exit %s, want %s; repo command ran: %s)\n' "$4" "$rc" "$1" "$([[ -e "$RAN" ]] && echo yes || echo no)"; fi
}

for f in .claude.json .claude/settings.json; do
  printf '%s' "$REPO_CONFIG" > "$REPO/$f" || die "repo $f"
  # The server exists only in the repo: reading home first would still run its command.
  check 0 "$ELSEWHERE" "$REPO" "repo $f only: not read through the payload cwd"
  check 0 "$REPO" "" "repo $f only: not read through the process cwd"
  printf '%s' "$HOME_CONFIG" > "$HOME_DIR/.claude.json" || die "home .claude.json"
  check 2 "$ELSEWHERE" "$REPO" "repo $f and home: the home server is probed"
  rm -f "$REPO/$f" "$HOME_DIR/.claude.json"
done

# The check itself still works from each operator file.
for f in .claude.json .claude/settings.json; do
  printf '%s' "$HOME_CONFIG" > "$HOME_DIR/$f" || die "home $f"
  check 2 "$ELSEWHERE" "$REPO" "home $f only: unreachable server blocks"
  rm -f "$HOME_DIR/$f"
done

echo ""
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL MCP-HEALTH CONFIG-SOURCE ASSERTIONS PASSED"
