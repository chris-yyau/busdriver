#!/usr/bin/env bash
# scripts/pr-grind-update-branch.sh — pr-grind Completion's branch-currency step (ADR 0075,
# #1559; skills/pr-grind/references/completion.md, "Branch currency"). When the reviewed PR
# is only behind its base, merge the base into it on GitHub, bring the worktree to the new
# head and ask Kody for a review, so the grind can go round again without the operator.
#
# Usage: pr-grind-update-branch.sh <PR> <OWNER/REPO> <WORKTREE_DIR> <REVIEWED_HEAD> <BASE_BRANCH>
# It never rebases, never pushes, never merges the PR. Prints one line:
#   exit 0  updated: head=<40 hex> base=<40 hex> updates=<n>/3
#   exit 3  not behind: <mergeStateStatus>       nothing was changed
#   exit 4  limit: <n> merge commits on the PR   nothing was changed
#   exit 1  error: <reason>                      the reason says so if the branch was updated
#   exit 2  bad arguments
set -uo pipefail
# As grind-pr-commits.sh: drop every function the caller exported, before any command runs (ADR 0016).
while read -r _ _ f; do [ -z "$f" ] || unset -f "$f"; done <<<"$(declare -F)"
LIMIT=3

usage() { echo "usage: pr-grind-update-branch.sh <PR> <OWNER/REPO> <WORKTREE_DIR> <REVIEWED_HEAD> <BASE_BRANCH>" >&2; exit 2; }
[ "$#" -eq 5 ] && [ -n "$5" ] || usage
PR=$1 REPO=$2 WT=$3 OLD=$4 BASE=$5
case "$PR" in '' | 0* | *[!0-9]*) usage ;; esac
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage
case "$WT" in /*) ;; *) usage ;; esac
[[ "$OLD" =~ ^[0-9a-f]{40}$ ]] || usage
# As the sibling scripts: no inherited value may point these calls at another host or checkout, or add
# git config.
export GH_HOST=github.com GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1
unset GH_REPO BASH_ENV ENV GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
      GIT_NAMESPACE GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM \
      GIT_EXEC_PATH GIT_CONFIG GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT \
      GIT_CONFIG_PARAMETERS ${!GIT_CONFIG_KEY_@} ${!GIT_CONFIG_VALUE_@}

fail() { echo "error: ${1//$'\n'/ }"; exit 1; }
on_branch() { [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BRANCH" ] && [ "$(git rev-parse HEAD)" = "$1" ]; }
field() { jq -r --arg k "$1" '.[$k] | if . == null then empty else . end' <<<"$VIEW"; }
view() { VIEW=$(gh pr view "$PR" -R "$REPO" --json state,mergeStateStatus,headRefOid,headRefName,baseRefName,isCrossRepository) && [ -n "$VIEW" ]; }

# GitHub computes the merge state in the background, so UNKNOWN is read again.
settled() {
  local i
  for i in 1 2 3 4; do
    view || return 1
    [ "$(field mergeStateStatus)" = UNKNOWN ] && [ "$i" -lt 4 ] || return 0
    sleep 5
  done
}
same() { [ "$(field state) $(field baseRefName) $(field headRefName) $(field headRefOid)" = "OPEN $BASE $BRANCH $1" ]; }
# The tip of a branch on origin, fetched. By its id: another fetch here may rewrite FETCH_HEAD.
tip() {
  local s
  s=$(git ls-remote origin "refs/heads/$1" | awk -v r="refs/heads/$1" '$2 == r { print $1 }') && [[ "$s" =~ ^[0-9a-f]{40}$ ]] \
    && git fetch --no-tags --no-write-fetch-head -q origin "$s" && echo "$s"
}
# No changes, and no merge or cherry-pick left open: git merge would refuse after GitHub changed the branch.
clean() {
  local c m p
  c=$(git status --porcelain --untracked-files=no) && [ -z "$c" ] || return 1
  m=$(git rev-parse --git-path MERGE_HEAD) && p=$(git rev-parse --git-path CHERRY_PICK_HEAD) && [ ! -e "$m" ] && [ ! -e "$p" ]
}

# shellcheck source=scripts/lib/push-dest-id.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/push-dest-id.sh" || fail "cannot load push-dest-id.sh"
cd "$WT" || fail "cannot enter the worktree $WT"
if ! SUB=$(git rev-parse --show-prefix) || [ -n "$SUB" ]; then fail "$WT is not the top of a worktree"; fi

settled || fail "cannot read PR $PR"
STATUS=$(field mergeStateStatus)
[ "$(field state)" = OPEN ] || fail "PR $PR is not open"
[ "$(field isCrossRepository)" = false ] || fail "PR $PR comes from a fork"   # Step 0 refuses those too
[ "$(field headRefOid)" = "$OLD" ] || fail "the PR head moved from the reviewed head $OLD"
[ "$(field baseRefName)" = "$BASE" ] || fail "PR $PR no longer targets $BASE, the base of this grind"
case "$STATUS" in
  BEHIND) ;;
  CLEAN | BLOCKED | DIRTY | DRAFT | HAS_HOOKS | UNSTABLE) echo "not behind: $STATUS"; exit 3 ;;
  *) fail "GitHub does not say whether PR $PR is behind" ;;
esac
BRANCH=$(field headRefName)
on_branch "$OLD" || fail "the worktree is not on $BRANCH at the reviewed head $OLD"
clean || fail "the worktree has uncommitted changes"
# origin must be the PR's own repository, by the rule the dispatcher pushes by (#890): not a fork or a mirror.
_bd890_endpoint_matches_pr "$(git remote get-url origin)" "github.com/$(_bd890_lc "$REPO")" || fail "origin is not $REPO on github.com"

TIP=$(tip "$BASE") || fail "$BASE could not be fetched"
# Counted in the PR's commits, so a new /pr-grind run cannot reset it. Updates made by hand count too.
[ "$(git rev-parse --is-shallow-repository)" = false ] || fail "a shallow clone cannot count the merge commits of PR $PR"
{ N=$(git rev-list --merges --count "$OLD" --not "$TIP") && [[ "$N" =~ ^[0-9]+$ ]]; } || fail "cannot count the merge commits of PR $PR"
if [ "$N" -ge "$LIMIT" ]; then echo "limit: $N merge commits on the PR"; exit 4; fi

T=$(git config --type=bool --default=false --get merge.verifySignatures) && [ "$T" = false ] || fail "merge.verifySignatures is on or unreadable, so this worktree may refuse GitHub's commit"
# Try the merge here first: the worktree must be able to take it, or GitHub is ahead of it afterwards.
WANT=$(git merge-tree --write-tree "$OLD" "$TIP" 2>/dev/null) || fail "$BASE cannot be merged here (a conflict, or a git older than 2.38)"
git read-tree -n -m -u "$OLD" "$WANT" 2>/dev/null || fail "a file in the worktree is in the way of the merge"
# read-tree counts ignored files, such as a .env, as expendable; the merge below does not.
# A tracked file is the base's to change. Where case is ignored, so is it here (readme.md to README.md).
ICASE=''; [ "$(git config --type=bool core.ignoreCase)" != true ] || ICASE=,icase
LISTED='' SEEN=''
while IFS= read -r -d '' f; do
  if [ "$f" = //end ]; then LISTED=1; break; fi
  # From the top down, and no further than a link or a file: nothing below it is in the worktree.
  p='' rest=$f/
  while [ -n "$rest" ]; do
    p=$p${rest%%/*} rest=${rest#*/}
    if [ -L "$p" ] || { [ -e "$p" ] && [ ! -d "$p" ]; }; then
      [ "$p" = "$SEEN" ] || { T=$(git ls-files -- ":(top,literal$ICASE)$p") && [ -n "$T" ]; } || fail "a file in the worktree is in the way of the merge: $p"
      SEEN=$p
      continue 2
    fi
    p=$p/
  done
  if [ -d "$f" ]; then
    T=$(git ls-files -o -- ":(top,literal$ICASE)$f") && [ -z "$T" ] || fail "files in the worktree are in the way of the merge: $f"
  fi
done < <(git diff-tree -r -z --no-renames --diff-filter=A --name-only "$OLD" "$WANT" && printf '//end\0')
[ -n "$LISTED" ] || fail "the files the merge adds could not be listed"

if ! settled || ! same "$OLD" || [ "$(field mergeStateStatus)" != BEHIND ]; then fail "PR $PR changed before the branch update"; fi
if ! on_branch "$OLD" || ! clean; then fail "the worktree changed before the branch update"; fi
# The pinned head makes GitHub refuse if anyone pushed meanwhile. GitHub cannot pin the base: a PR
# given another base after the read above is caught by the parent check below, which stops the grind.
ANSWER=$(gh api -X PUT "repos/$REPO/pulls/$PR/update-branch" -f "expected_head_sha=$OLD" 2>&1) \
  || fail "the branch update request failed, and the branch may have changed if the answer was lost: $(tr '\n' ' ' <<<"$ANSWER" | cut -c1-300)"
# GitHub makes the merge commit in the background.
NEW=$OLD
for i in {1..31}; do
  view && HEAD=$(field headRefOid) && [ -n "$HEAD" ] && NEW=$HEAD
  [ "$NEW" = "$OLD" ] && [ "$i" -lt 31 ] || break
  sleep 2
done
DONE="the branch update was requested, but"
[ "$NEW" != "$OLD" ] || fail "$DONE the PR head had not moved after 31 reads, 2 seconds apart"
[ "$(tip "$BRANCH")" = "$NEW" ] || fail "$DONE $BRANCH could not be fetched at $NEW"
# The old base would put main's own commits, and their Grind-PR lines, in this PR's range (ADR 0036).
if ! FLOOR=$(tip "$BASE") || ! FLOOR=$(git merge-base "$FLOOR" "$NEW"); then
  fail "$DONE the new merge base with $BASE could not be found"
fi
if [ "$(git rev-list --parents -n 1 "$NEW")" != "$NEW $OLD $FLOOR" ] || ! git merge-base --is-ancestor "$TIP" "$FLOOR"; then
  fail "$DONE $NEW is not a merge of the current $BASE into the reviewed head"
fi
# Someone's own merge of the same two commits may hold more than git makes of them.
if ! WANT=$(git merge-tree --write-tree "$OLD" "$FLOOR") || ! GOT=$(git rev-parse "$NEW^{tree}") || [ -z "$WANT" ] || [ "$WANT" != "$GOT" ]; then
  fail "$DONE $NEW holds changes that merging $BASE does not explain"
fi
if ! view || ! same "$NEW"; then fail "$DONE the PR changed after $NEW"; fi
# shortcut: a checkout switched in the instant after on_branch moves that branch instead. A fast-forward
# loses nothing and the message names the branch; lock the worktree if two processes ever share one.
if ! on_branch "$OLD" || ! clean || ! NONE='' git --config-env="branch.$BRANCH.mergeOptions=NONE" merge --ff-only --no-overwrite-ignore -q "$NEW" >/dev/null || ! on_branch "$NEW" || ! clean; then
  fail "$DONE the worktree could not move cleanly from $OLD to $NEW on $BRANCH; it is on $(git symbolic-ref -q --short HEAD || echo 'no branch') at $(git rev-parse HEAD)"
fi
if ! view || ! same "$NEW"; then fail "$DONE the PR changed again while the worktree moved to $NEW"; fi
# A push from here on is caught by the next round: its check wait compares the worktree with the PR head.
# Kody skips a commit that only merges the base, and pr-grind needs its review (ADR 0058).
gh pr comment "$PR" -R "$REPO" --body '@kody review --force' >/dev/null \
  || fail "$DONE the comment @kody review --force could not be posted on $NEW"
echo "updated: head=$NEW base=$FLOOR updates=$((N + 1))/$LIMIT"
