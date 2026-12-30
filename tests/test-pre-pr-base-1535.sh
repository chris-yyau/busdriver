#!/usr/bin/env bash
# Regression tests for #1535 -- pre-pr-gate.sh never read --base of a gh pr create. It checked the
# review of origin/HEAD...HEAD and allowed a PR against any other branch, whose diff is another one.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/hooks/gate-scripts/pre-pr-gate.sh"
export BUSDRIVER_STATE_DIR=.claude
export LITMUS_PR_BASE=release-1     # what the reviewer reads: it must not change what the gate checks

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
R="$TMP/repo"
mkdir -p "$R/.claude" || { echo "  FAIL  mkdir"; exit 1; }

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
SELECTOR="names a base"

# allow | block:base | block:other | crash: the hook's JSON decision, not its text.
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
    print("block:base" if sys.argv[2] in d.get("reason", "") else "block:other")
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

# GitHub, as a stub gh, has topic at the reviewed commit.
mkdir "$TMP/bin" || { echo "  FAIL  mkdir"; exit 1; }
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
[[ "$*" = "repo set-default --view" ]] && exit 0
[[ "$2" = repos/*/compare/*...refs%2Fheads%2Ftopic ]] && echo identical
STUB
chmod +x "$TMP/bin/gh" || { echo "  FAIL  chmod"; exit 1; }
export PATH="$TMP/bin:$PATH"

echo "=== A. no base, or the reviewed one, in every spelling gh takes ==="
# shellcheck disable=SC2016  # the dollar signs are for the gate to read
for c in \
    "gh pr create --fill" \
    "gh pr create --fill --base main" \
    "gh pr create --fill --base=main" \
    "gh pr create --fill -B main" \
    "gh pr create --fill -Bmain" \
    "gh pr create -dfB=main" \
    "gh pr create --fill --base 'main'" \
    "gh pr create --fill --base main --base main" \
    "gh pr create --fill --base main --head topic" \
    'gh pr create --title "$T" --body "$B" --base main' \
    "gh pr create --base main --title 'use --base other' --body 'or -B other'" \
    "gh pr create --title --base --body main" \
    "gh pr create --base main --title t --body \"\$(cat <<'EOF'
Run gh pr create --draft, then cmake -B build.
EOF
)\"" \
    "gh pr create --base main --title t --body-file - <<'EOF'
Run \"cmake -B build\" or --base other.
EOF" \
    "git switch -C other; cmake -B build; gh pr create --fill"; do
    expect allow "$R" "$c"
done

echo "=== B. any other base blocks (main allowed every one) ==="
# shellcheck disable=SC2016  # the dollar signs are for the gate to read
for c in \
    "gh pr create --fill --base release-1" \
    "gh pr create --fill --base=release-1" \
    "gh pr create --fill -B release-1" \
    "gh pr create --fill -Brelease-1" \
    "gh pr create -dfB=release-1" \
    "gh --base release-1 pr create --fill" \
    "gh pr create --fill --base main --base release-1" \
    "gh pr create --fill --base release-1 --base main" \
    "gh pr create --fill --base main && gh pr create --fill --base release-1" \
    "gh pr create --fill --base origin/main" \
    "gh pr create --fill --base MAIN" \
    "gh pr create --fill --base 'main '" \
    'gh pr create --fill --base "$B"' \
    'gh pr create --fill --base "$(git branch --show-current)"' \
    "gh pr create --fill --base {main,release-1}" \
    "gh pr create --fill --base release-1 --head topic" \
    "gh pr create --fill 2>&1 --base release-1" \
    "gh pr create --fill \\
  --base release-1" \
    "gh pr create --fill --ba'se' release-1" \
    "bash -c 'gh pr create --fill --base release-1'" \
    "nice -n 5 gh pr create --fill --base release-1" \
    "gh pr create --fill --base $'main\\n'" \
    "gh pr create --title t --body \"\$(cat <<'EOF'
text
EOF
)\" --base release-1"; do
    expect block:base "$R" "$c"
done

echo "=== C. a word that may be a --base once the shell expanded it blocks, as for --head ==="
# shellcheck disable=SC2016  # the dollar signs are for the gate to read
for c in \
    'gh pr create --fill $BASE_ARGS' \
    'gh pr create -t"$T" --body --base=release-1' \
    'gh pr create --fill --ba"$SE"=release-1'; do
    expect block:other "$R" "$c"
done

echo "=== D. accepted: a -B between quotes in a body from \$(...) counts too; --body-file - clears it (A) ==="
expect block:base "$R" "gh pr create --title t --body \"\$(cat <<'EOF'
Run \"cmake -B build\" first.
EOF
)\""

echo "=== E. the reviewed base is the one origin/HEAD names ==="
git -C "$R" update-ref refs/remotes/origin/trunk refs/remotes/origin/main || { echo "  FAIL  update-ref"; exit 1; }
git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk || { echo "  FAIL  symbolic-ref"; exit 1; }
expect allow "$R" "gh pr create --fill --base trunk"
expect block:base "$R" "gh pr create --fill --base main"

echo "=== F. the operator's skip file still applies ==="
SKIP="$R/.claude/skip-litmus.local"
: > "$SKIP"
python3 -I -c 'import os,sys,time; t=time.time()-120; os.utime(sys.argv[1],(t,t))' "$SKIP"
expect allow "$R" "gh pr create --fill --head other"
if [[ -e "$SKIP" ]]; then
    FAIL=$((FAIL + 1)); echo "  FAIL  the skip file was not consumed"
else
    PASS=$((PASS + 1)); echo "  ok    the skip file was consumed"
fi

echo "=== G. a local branch named origin/main is not the base (#1625) ==="
# The real base is two commits back. The branch hides the first one, and the review covers only the second.
{
    git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main &&
    git -C "$R" update-ref refs/heads/origin/main HEAD &&
    printf 'a\nb\nc\n' > "$R/f" && git -C "$R" add f &&
    git -C "$R" -c user.email=t@t -c user.name=t commit -qm unreviewed-base
} || { echo "  FAIL  fixture G"; exit 1; }
review_from() {   # review_from <base commit>: a complete, passing review of <base>...HEAD
    H=$(git -C "$R" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff \
            --no-textconv --full-index --ignore-submodules=none "$1...$(git -C "$R" rev-parse HEAD)" \
        | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)
    NOW=$(date +%s)
    printf '%s' "$H" > "$R/.claude/pr-review-passed.local"
    printf '{"status":"PASS","model":"codex","diff_hash":"%s","ts":%s}\n' "$H" "$NOW" > "$R/.claude/pr-codex-lead.local.json"
    printf '{"status":"PASS","model":"opus","diff_hash":"%s","ts":%s,"issues":[]}\n' "$H" "$NOW" > "$R/.claude/pr-backstop-verdict.local.json"
}
review_from "$(git -C "$R" rev-parse refs/heads/origin/main)"
expect block:other "$R" "gh pr create --fill"
review_from "$(git -C "$R" rev-parse refs/remotes/origin/main)"
expect allow "$R" "gh pr create --fill --base main"

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
