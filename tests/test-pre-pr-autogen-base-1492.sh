#!/usr/bin/env bash
# Regression tests for #1492 -- in the ~/.claude repository pre-pr-gate.sh skips the PR review when
# every changed file is auto-generated. It listed the changes since the LOCAL default branch, so a
# commit not pushed from there was in the PR but not in the list.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/hooks/gate-scripts/pre-pr-gate.sh"
export BUSDRIVER_STATE_DIR=.claude

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" && TMP="$(cd "$TMP" && pwd -P)" || TMP=""   # -P: the gate compares git's physical path
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }

PASS=0
FAIL=0

commit() {   # commit <file>: one commit that adds a line to it
    mkdir -p "$R/$(dirname "$1")" && echo x >> "$R/$1" && git -C "$R" add -- "$1" \
        && git -C "$R" -c user.email=t@t -c user.name=t -c commit.gpgSign=false commit -qm "$1"
}
# A ~/.claude checkout on main, with origin/main at its one commit. Sets HOME and R.
fresh() {
    HOME="$(mktemp -d "$TMP/home.XXXXXX")" && export HOME && R="$HOME/.claude" \
        && git init -q "$R" && git -C "$R" symbolic-ref HEAD refs/heads/main \
        && commit hooks/gate.sh && pushed \
        && git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main \
        || { echo "  FAIL  fixture repo"; exit 1; }
}
pushed() { git -C "$R" update-ref refs/remotes/origin/main HEAD; }
topic()  { git -C "$R" checkout -q -b topic; }
setup()  { "$@" || { echo "  FAIL  setup: $*"; exit 1; }; }

expect() {   # expect <allow|block> <name>: the gate's decision on a plain gh pr create
    local out got=crash
    if out=$(python3 -I -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":"gh pr create --fill"}}))' "$R" \
             | (cd "$R" && bash "$GATE" 2>/dev/null)); then
        case "$out" in
            "") got=allow ;;
            *'"permissionDecision"'*'"deny"'*) got=block ;;
        esac
    fi
    if [[ "$got" = "$1" ]]; then PASS=$((PASS + 1)); echo "  ok    $2"
    else FAIL=$((FAIL + 1)); echo "  FAIL  $2 (want $1, got $got)"; fi
}

fresh; setup topic; setup commit memory/a.md
expect allow "only auto-generated files: no review needed"

fresh; setup topic; setup commit memory/a.md; setup commit hooks/gate.sh
expect block "a code file on the branch: review needed"

fresh; setup commit hooks/gate.sh; setup topic; setup commit memory/a.md
expect block "a code commit on local main that was never pushed: review needed"

fresh; setup topic; setup commit hooks/gate.sh; setup pushed; setup commit memory/a.md
expect allow "local main behind origin: the pushed commit is not in the PR"

fresh; setup topic; setup commit memory/a.md
setup git -C "$R" update-ref -d refs/remotes/origin/main
expect block "origin/main cannot be resolved: review needed"

fresh; setup topic; setup commit memory/a.md
setup git -C "$R" symbolic-ref -d refs/remotes/origin/HEAD; setup git -C "$R" update-ref -d refs/remotes/origin/main
expect block "neither origin/HEAD nor origin/main: review needed"

fresh; setup topic; setup mkdir -p "$R/memory"; setup git -C "$R" mv hooks/gate.sh memory/gate.sh
setup git -C "$R" -c user.email=t@t -c user.name=t -c commit.gpgSign=false commit -qm move
expect block "a code file moved into memory/: its removal needs review"

# git reads a bare origin/main as the local branch of that name before the remote one.
fresh; setup topic; setup commit hooks/gate.sh; setup git -C "$R" update-ref refs/heads/origin/main HEAD
setup commit memory/a.md
expect block "a local branch named origin/main holds a code commit: review needed"

# A submodule marked ignore = all: git diff leaves its new commit out unless told otherwise.
fresh
setup git -C "$R" config -f "$R/.gitmodules" submodule.sub.path sub
setup git -C "$R" config -f "$R/.gitmodules" submodule.sub.url ./sub
setup git -C "$R" config -f "$R/.gitmodules" submodule.sub.ignore all
bump() { git -C "$R" update-index --add --cacheinfo "160000,$1,sub"; }
setup bump 1111111111111111111111111111111111111111; setup commit .gitmodules; setup pushed; setup topic
setup bump 2222222222222222222222222222222222222222; setup commit memory/a.md
expect block "a new submodule commit that .gitmodules hides: review needed"

# A git that fails part-way through the list: the code file never gets printed.
fresh; setup topic; setup commit memory/a.md; setup commit hooks/gate.sh
setup mkdir "$TMP/bin"
cat > "$TMP/bin/git" <<EOF
#!/bin/bash
case " \$* " in *" diff "*" --name-only "*) echo memory/a.md; exit 1 ;; esac
exec "$(command -v git)" "\$@"
EOF
setup chmod +x "$TMP/bin/git"
PATH="$TMP/bin:$PATH" expect block "git diff fails after printing part of the list: review needed"

echo
echo "PASS: $PASS  FAIL: $FAIL"
[[ "$FAIL" -eq 0 ]]
