#!/usr/bin/env bash
# A repository at ~/.claude gets the same review as any other (#1623, ADR 0073). The commit gate, the
# PR gate and the after-commit check each let its auto-generated files (memory/ and the like) past.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

GATES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hooks/gate-scripts"
export BUSDRIVER_STATE_DIR=.claude

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" && TMP="$(cd "$TMP" && pwd -P)" || TMP=""   # -P: the gates compared git's physical path
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
export HOME="$TMP"
R="$HOME/.claude"

PASS=0
FAIL=0
check() {   # check <name> <want> <got>
    if [[ "$3" = "$2" ]]; then PASS=$((PASS + 1)); echo "  ok    $1"
    else FAIL=$((FAIL + 1)); echo "  FAIL  $1 (want $2, got $3)"; fi
}
fire() {   # fire <hook> <command>
    python3 -I -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]},"tool_output":{"output":"[topic abc1234] x"}}))' "$R" "$2" \
        | (cd "$R" && bash "$GATES/$1" 2>/dev/null)
}
decision() {   # decision <hook> <command>: allow, block or crash
    local out
    out=$(fire "$@") || { echo crash; return; }
    case "$out" in
        "") echo allow ;;
        *'"permissionDecision"'*'"deny"'*) echo block ;;
        *) echo crash ;;
    esac
}
g() { git -C "$R" -c user.email=t@t -c user.name=t -c commit.gpgSign=false "$@"; }

{ git init -q "$R" && g symbolic-ref HEAD refs/heads/main && g commit -q --allow-empty -m base \
    && g update-ref refs/remotes/origin/main HEAD && g symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main \
    && g checkout -q -b topic && mkdir "$R/memory" && echo x > "$R/memory/a.md" && g add memory/a.md; } \
    || { echo "  FAIL  fixture repo"; exit 1; }

check "git commit of only memory/ files needs a review" block "$(decision pre-commit-gate.sh 'git commit -m x')"

g commit -qm x || { echo "  FAIL  fixture commit"; exit 1; }
check "gh pr create with only memory/ files needs a review" block "$(decision pre-pr-gate.sh 'gh pr create --fill')"

fire post-commit-consume-marker.sh 'git commit -m x' >/dev/null
check "a commit without a review is recorded" 1 \
    "$(grep -c "\"event\":\"unreviewed-commit\".*$(g rev-parse HEAD)" "$R/.claude/bypass-log.jsonl" 2>/dev/null)"

echo
echo "PASS: $PASS  FAIL: $FAIL"
[[ "$FAIL" -eq 0 ]]
