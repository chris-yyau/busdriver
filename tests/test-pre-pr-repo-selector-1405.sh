#!/usr/bin/env bash
# Regression tests for #1405 -- pre-pr-gate.sh never read the repository selector of a
# gh pr create (-R, --repo, GH_REPO=, GH_HOST=). It checked the review marker of the
# checkout the command ran in, whatever repository the PR was opened in, and approved
# outright outside every repository. A create carrying a selector now blocks, as a
# merge carrying one already does (pre-merge-gate.sh, gh_pr_repo_override).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/hooks/gate-scripts/pre-pr-gate.sh"
export BUSDRIVER_STATE_DIR=.claude

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
R="$TMP/repo"
PLAIN="$TMP/plain"   # outside every repository
mkdir -p "$R/.claude" "$PLAIN" || { echo "  FAIL  mkdir"; exit 1; }

# A checkout whose PR review is valid, built as tests/test-pre-pr-gate.sh builds it:
# origin/main at the first commit, one more commit, marker and both artifacts bound
# to the base...HEAD diff hash.
{
    git -C "$R" init -q &&
    printf 'a\n' > "$R/f" && git -C "$R" add f &&
    git -C "$R" -c user.email=t@t -c user.name=t commit -qm init &&
    git -C "$R" update-ref refs/remotes/origin/main HEAD &&
    git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main &&
    printf 'a\nb\n' > "$R/f" && git -C "$R" add f &&
    git -C "$R" -c user.email=t@t -c user.name=t commit -qm change
} || { echo "  FAIL  fixture repo"; exit 1; }
MB=$(git -C "$R" merge-base origin/main HEAD)
TIP=$(git -C "$R" rev-parse --verify HEAD)
H=$(git -C "$R" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff \
        --no-textconv --full-index --ignore-submodules=none "$MB...$TIP" \
    | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)
NOW=$(date +%s)
printf '%s' "$H" > "$R/.claude/pr-review-passed.local"
printf '{"status":"PASS","model":"codex","diff_hash":"%s","ts":%s}\n' "$H" "$NOW" > "$R/.claude/pr-codex-lead.local.json"
printf '{"status":"PASS","model":"opus","diff_hash":"%s","ts":%s,"issues":[]}\n' "$H" "$NOW" > "$R/.claude/pr-backstop-verdict.local.json"

PASS=0
FAIL=0
SELECTOR="carries a repository or host selector"

# allow | block:selector | block:other | crash: the hook's JSON decision, not its text.
decide() {
    local payload out
    payload=$(python3 -I -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2") \
        || { echo crash; return; }
    out=$(printf '%s' "$payload" | (cd "$1" && bash "$GATE" 2>/dev/null)) || { echo crash; return; }
    [[ -z "$out" ]] && { echo allow; return; }
    python3 -I -c '
import json, sys
try:
    d = json.loads(sys.argv[1])
except ValueError:
    print("crash"); sys.exit()
deny = d.get("hookSpecificOutput", {}).get("permissionDecision") == "deny"
if d.get("decision") != "block" or not deny:
    print("crash")
else:
    print("block:selector" if sys.argv[2] in d.get("reason", "") else "block:other")
' "$out" "$SELECTOR" || echo crash
}

expect() {   # expect <want> <cwd> <command>
    local got
    got=$(decide "$2" "$3")
    if [[ "$got" = "$1" ]]; then
        PASS=$((PASS + 1)); echo "  ok    $1  $3"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL  want $1, got $got  $3"
    fi
}

echo "=== A. baseline: a create without a selector, in the reviewed checkout ==="
expect allow "$R" "gh pr create --fill"
expect allow "$R" "cd $R && gh pr create --fill"
expect allow "$R" "gh pr new --fill -mRelease"
# A selector on a sibling gh command does not move the create.
expect allow "$R" "gh -R o/other pr view 5; gh pr create --fill"
expect allow "$R" "gh pr create --fill --body 'pass --repo o/r to gh'"
# Read with create's own value flags: -B takes "Release", --title takes the URL.
expect allow "$R" "gh pr create --fill -mRelease"
expect allow "$R" "gh pr create --fill -m -R"
expect allow "$R" "gh pr create --fill --title https://example.org"

echo "=== B. a selector on the create blocks (main allowed every one) ==="
# The last one carries none: timeout's operand hides where one would sit, so it blocks
# as gh pr merge does behind timeout (#641).
for c in \
    "gh --repo o/other pr create --fill" \
    "gh -R o/other pr create --fill" \
    "gh pr new --fill -R o/other" \
    "gh pr create --fill -R o/other" \
    "gh pr create --fill -Ro/other" \
    "gh pr create -dfR o/other" \
    "gh pr create -f=t -R o/other" \
    "gh pr create -Hme:topic -R o/other" \
    "gh pr create --fill --repo=o/other" \
    "GH_REPO=o/other gh pr create --fill" \
    "GH_HOST=git.example.com gh pr create --fill" \
    "env GH_REPO=o/other gh pr create --fill" \
    "export GH_REPO=o/other; gh pr create --fill" \
    "gh --repo o/self pr create --fill; gh --repo o/other pr create --fill" \
    "GH pr create --fill -R o/other" \
    "bash -c 'gh pr create --fill -R o/other'" \
    "timeout 5 env GH_REPO=o/other gh pr create --fill" \
    "timeout 5 gh pr create --fill"; do
    expect block:selector "$R" "$c"
done

echo "=== B2. a launcher that may run the create in another directory blocks (#1381) ==="
for c in "env -C /o gh pr create --fill" "sudo -D /o gh pr create --fill" "env -C /o bash -c 'gh pr create --fill'"; do
    expect block:other "$R" "$c"
done
expect allow "$R" "env -u FOO gh pr create --fill"

echo "=== C. outside every repository: a selector makes the create real, so it blocks ==="
expect allow "$PLAIN" "gh pr create --fill"
expect block:selector "$PLAIN" "gh --repo o/other pr create --fill --head o:topic"

echo "=== D. the operator's skip file still applies, as in pre-merge-gate.sh ==="
SKIP="$R/.claude/skip-litmus.local"
: > "$SKIP"
python3 -I -c 'import os,sys,time; t=time.time()-120; os.utime(sys.argv[1],(t,t))' "$SKIP"
expect allow "$R" "gh --repo o/other pr create --fill"
if [[ -e "$SKIP" ]]; then
    FAIL=$((FAIL + 1)); echo "  FAIL  the skip file was not consumed"
else
    PASS=$((PASS + 1)); echo "  ok    the skip file was consumed"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
