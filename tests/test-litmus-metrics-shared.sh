#!/usr/bin/env bash
# Litmus metrics must outlive the worktree that produced them (#1633).
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export LIB="$ROOT/skills/litmus/scripts/lib/log-metrics.sh"
unset LITMUS_METRICS_FILE BUSDRIVER_STATE_DIR

pass=0; fail=0
check() { # <name> <expected> <actual>
  if [[ "$2" == "$3" ]]; then echo "PASS: $1"; pass=$((pass + 1)); else echo "FAIL: $1 (want '$2', got '$3')"; fail=$((fail + 1)); fi
}

TMP=$(mktemp -d) && [[ -d "$TMP" ]] || { echo "FATAL: mktemp -d failed"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
MAIN="$TMP/main dir"
git init -q "$MAIN"
mkdir "$MAIN/sub"; : > "$MAIN/sub/f"; git -C "$MAIN" add .
git -C "$MAIN" -c user.email=t@t -c user.name=t commit -q -m init
git -C "$MAIN" worktree add -q -b feature "$TMP/wt"
FILE="$MAIN/.git/busdriver/review-metrics.jsonl"
mkdir "$TMP/plain"

# The callers run under set -e.
log_in() { (cd "$1" && bash -ec 'source "$LIB"; log_review_metrics PASS 0 1 commit test "{}"; echo went-on' 2>/dev/null); }

log_in "$TMP/wt" > /dev/null
check "a worktree's review is recorded in the shared git directory" feature "$(jq -r .branch "$FILE" 2>/dev/null)"
check "nothing is left in the worktree" no "$([[ -e "$TMP/wt/.claude" ]] && echo yes || echo no)"
log_in "$MAIN" > /dev/null; log_in "$MAIN/sub" > /dev/null
check "the report reads all of them from a worktree" "Total reviews: 3" \
  "$(cd "$TMP/wt" && bash "$ROOT/scripts/litmus-metrics-report.sh" 2>/dev/null | grep '^Total reviews')"
git -C "$MAIN" worktree remove "$TMP/wt"
check "the records outlive the worktree" "gone 3" "$([[ -e "$TMP/wt" ]] || echo gone) $(jq -s length "$FILE" 2>/dev/null)"

BUSDRIVER_STATE_DIR=.claude log_in "$MAIN" > /dev/null
check "the default state directory, named, is still the default" 4 "$(jq -s length "$FILE" 2>/dev/null)"
BUSDRIVER_STATE_DIR=state log_in "$MAIN" > /dev/null
check "another state directory keeps its own log" "1 4" "$(jq -s length "$MAIN/state/review-metrics.jsonl" 2>/dev/null) $(jq -s length "$FILE" 2>/dev/null)"
check "and the report reads that one" "Total reviews: 1" \
  "$(cd "$MAIN" && BUSDRIVER_STATE_DIR=state bash "$ROOT/scripts/litmus-metrics-report.sh" 2>/dev/null | grep '^Total reviews')"

check "a state directory the review refuses is the default for the report too" "Total reviews: 4" \
  "$(cd "$MAIN" && BUSDRIVER_STATE_DIR=/elsewhere bash "$ROOT/scripts/litmus-metrics-report.sh" 2>/dev/null | grep '^Total reviews')"
BUSDRIVER_STATE_DIR=./.claude/ log_in "$MAIN" > /dev/null
check "another spelling of the default is still the default" 5 "$(jq -s length "$FILE" 2>/dev/null)"
(cd "$MAIN" && bash -ec 'source "$LIB"; cd sub; log_review_metrics PASS 0 1 commit test "{}"' 2>/dev/null)
check "a directory change after sourcing does not move the log" 6 "$(jq -s length "$FILE" 2>/dev/null)"
git init -q "$TMP/other"
GIT_DIR="$TMP/other/.git" log_in "$MAIN" > /dev/null; GIT_COMMON_DIR="$TMP/other/.git" log_in "$MAIN" > /dev/null
check "an inherited git directory does not redirect the log" "8 no" \
  "$(jq -s length "$FILE" 2>/dev/null) $([[ -e "$TMP/other/.git/busdriver" ]] && echo yes || echo no)"

# Git before 2.31 prints an unknown --path-format back as text and still succeeds.
mkdir "$TMP/bin"; REAL_GIT=$(command -v git); export REAL_GIT
cat > "$TMP/bin/git" <<'EOF'
#!/usr/bin/env bash
args=()
for a in "$@"; do case "$a" in --path-format=*) printf '%s\n' "$a" ;; *) args+=("$a") ;; esac; done
exec "$REAL_GIT" "${args[@]}"
EOF
chmod +x "$TMP/bin/git"
PATH="$TMP/bin:$PATH" log_in "$MAIN/sub" > /dev/null
check "a git without --path-format records in the shared log too" 9 "$(jq -s length "$FILE" 2>/dev/null)"

# PR mode records the range the review pinned (#1677): run the loop's own call to the log.
CALL=$(grep '^log_review_metrics "$REVIEW_STATUS"' "$ROOT/skills/litmus/scripts/run-review-loop.sh"); export CALL
git init -q "$TMP/pr"
(cd "$TMP/pr" && git symbolic-ref HEAD refs/heads/master && git config user.email t@t && git config user.name t \
  && echo 1 > f && git add f && git commit -q -m base && printf '2\n3\n4\n' >> f && git commit -qa -m reviewed \
  && echo 5 >> f && git commit -qa -m later && echo 6 >> f && echo 7 >> f && git add f)
loop_call() { (cd "$TMP/pr" && REVIEW_MODE=$1 _PR_BASE_REF=$2 _PR_TIP=$3 bash -ec 'source "$LIB"; REVIEW_STATUS=PASS ISSUE_COUNT=0
  ITERATION=1 RESOLVED_CLI=test JSON_OUTPUT="{}" _MERGE_VIEW=""; eval "$CALL"' 2>/dev/null
  tail -n 1 .git/busdriver/review-metrics.jsonl | jq -r '"\(.mode) \(.diff_lines)"'); }
check "PR mode records the reviewed range, whatever the default branch is called" "pr 3" \
  "$(loop_call pr "$(git -C "$TMP/pr" rev-parse HEAD~2)" "$(git -C "$TMP/pr" rev-parse HEAD~1)")"
check "commit mode records the staged diff" "commit 2" "$(loop_call commit "" "")"

log_in "$TMP/plain" > /dev/null
check "outside a repository the state directory is used" 1 "$(jq -s length "$TMP/plain/.claude/review-metrics.jsonl" 2>/dev/null)"
rm -r "$MAIN/.git/busdriver"; : > "$MAIN/.git/busdriver"
check "a record that cannot be written does not end the review" went-on "$(log_in "$MAIN")"

echo ""
echo "Results: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
