#!/usr/bin/env bash
# pr-grind-check-wait.sh — pr-grinder Step 1: wait for checks, then count them (#1242).
#
# Usage: bash pr-grind-check-wait.sh <PR_NUMBER> <OWNER/REPO> <REPO_DIR>
#   Not executable on purpose: start it with a trusted bash from a trusted
#   directory (the worker runs it from /).
#   REPO_DIR (absolute) is the PR's checkout. gh runs there, as the inline Step 1
#   did, so it resolves the repository and host from the checkout's remote (GH_REPO
#   and GH_HOST are unset, as are BASH_ENV and ENV), and checks that this is OWNER/REPO before any PR query. Relative PATH entries are dropped and gh and timeout are looked up
#   from /, so no relative PATH entry can reach a checkout file. Absolute entries are
#   trusted, even one inside the checkout (#1277). relevant-check-status.sh
#   also runs from /.
#
# Exit 0 prints FAILED= PENDING= MODE= KEPT= ADVISORY_FAILED= WATCH_RC= lines, then one
# FAILED_ROW=<row> line per failing required check. The checks are read for the PR head
# commit itself, not for whatever the PR points at when they are read (#1384). Other exits:
#   2  bad arguments
#   10 the PR conflicts with its base (mergeable=CONFLICTING or mergeStateStatus=DIRTY)
#   11 gh repo view or gh pr view failed, or its merge state did not parse
#   12 the check query for the PR head commit failed or did not parse
#   13 required checks still pending after 5 retries
#   14 REPO_DIR is empty, not an accessible directory, or not a checkout of OWNER/REPO; or the
#      PR head's lock is not a regular file under a .github directory, is over 64 KiB, or
#      cannot be listed, read or copied to a temporary directory
#   15 relevant-check-status.sh failed
#   16 PATH has no absolute directory, or gh is not on it
#   17 REPO_DIR's HEAD is not the PR head, or the PR head moved while the checks were counted (#1278)
set -u
unset CDPATH   # a relative cd must not resolve against an inherited CDPATH

PR_NUMBER="${1:-}"
WANT_REPO="${2:-}"
REPO_DIR="${3:-}"
# Builtins only until we leave the caller's directory: no command lookup may run there.
_src="${BASH_SOURCE[0]}"
case "$_src" in /*) ;; *) _src="$PWD/$_src" ;; esac
RCS="${_src%/*}/relevant-check-status.sh"
cd / || exit 14
# Keep only absolute PATH entries (children inherit this PATH), and let nothing but
# the checkout's own remote pick the repository.
_p="" _rest="$PATH:"
while [ -n "$_rest" ]; do
  _d="${_rest%%:*}"; _rest="${_rest#*:}"
  case "$_d" in /*) _p="${_p:+$_p:}$_d" ;; esac
done
if [ -z "$_p" ]; then echo "❌ PATH has no absolute directory"; exit 16; fi
PATH="$_p"; export PATH
unset GH_REPO GH_HOST
# A startup file named by BASH_ENV/ENV must not run in the bash children (the classifier).
unset BASH_ENV ENV
# An inherited GIT_DIR / GIT_WORK_TREE / GIT_COMMON_DIR overrides -C and repo discovery.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
# The PR head's lock is read from the object store: refs/replace must not swap that commit.
GIT_NO_REPLACE_OBJECTS=1; export GIT_NO_REPLACE_OBJECTS

_usage() { echo "usage: bash pr-grind-check-wait.sh <PR_NUMBER> <OWNER/REPO> <REPO_DIR>" >&2; exit 2; }
case "$PR_NUMBER" in ''|*[!0-9]*) _usage ;; esac
[[ "$WANT_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || _usage
[ "$#" -ge 3 ] || _usage
if [ -z "$REPO_DIR" ]; then echo "pr-grind-check-wait: REPO_DIR is empty" >&2; exit 14; fi
case "$REPO_DIR" in /*) ;; *) _usage ;; esac
if [ ! -d "$REPO_DIR" ] || [ ! -x "$REPO_DIR" ]; then
  echo "pr-grind-check-wait: REPO_DIR is not an accessible directory: $REPO_DIR" >&2; exit 14
fi
GH_BIN=$(command -v gh) || { echo "❌ gh not found on PATH"; exit 16; }
TIMEOUT_BIN=$(command -v timeout) || TIMEOUT_BIN=""
_gh() { ( cd -- "$REPO_DIR" && "$GH_BIN" "$@" ); }
# gh picks the repository (and host) from the checkout's remotes; make sure that is
# the repository the dispatcher meant, then pin it with -R for every PR query.
# REPO_DIR must be the worktree root; the lock is read from its PR head commit (#1278).
_top=$(git -C "$REPO_DIR" rev-parse --show-toplevel 2>/dev/null) || _top=""
_real=$(cd -- "$REPO_DIR" && pwd -P) || _real=""
_topreal=$( [ -n "$_top" ] && cd -- "$_top" && pwd -P ) || _topreal=""
if [ -z "$_real" ] || [ "$_real" != "$_topreal" ]; then
  echo "❌ $REPO_DIR is not the root of a git worktree."; exit 14
fi
GOT=$(_gh repo view --json nameWithOwner,url -q '.nameWithOwner + " " + .url') || {
  echo "❌ gh repo view failed in $REPO_DIR"; exit 11; }
GOT_REPO="${GOT%% *}"; GOT_URL="${GOT#* }"
if ! ( shopt -s nocasematch; [[ "$GOT_REPO" == "$WANT_REPO" ]] ); then
  echo "❌ $REPO_DIR resolves to $GOT_REPO, not $WANT_REPO."; exit 14
fi
# gh's own canonical https URL names the host; pin every later query to it once.
case "$GOT_URL" in https://*/*) _host="${GOT_URL#https://}"; _host="${_host%%/*}" ;; *) _host="" ;; esac
if [ -z "$_host" ]; then echo "❌ gh repo view returned no https URL: $GOT_URL"; exit 11; fi
REPO_ID="$_host/$GOT_REPO"

# Phase 0 (#515): a CONFLICTING/DIRTY PR runs no CI, so no check covers this
# HEAD; ask merge state before the 900s --watch. `mergeable` and
# `mergeStateStatus` are distinct fields (CONFLICTING is only a `mergeable`
# value). A `gh` failure is a loud env bail, never an empty string.
if ! MERGE_JSON=$(_gh pr view "$PR_NUMBER" -R "$REPO_ID" --json mergeable,mergeStateStatus,headRefOid); then
  # gh's own error goes to stderr, which is not redirected: it lands just above this line.
  echo "❌ Unable to determine PR #$PR_NUMBER merge state (gh pr view failed; its error is on stderr)${MERGE_JSON:+: $MERGE_JSON}"
  exit 11
fi
# jq classifies exactly one JSON object; its exit status catches a missing jq or bad input.
# Either conflict signal alone is enough; otherwise each field must hold one of its own values.
if ! _disp=$(printf '%s' "$MERGE_JSON" | jq -rs '
    if length != 1 or (.[0] | type) != "object" then error("not one object") else .[0] end
    | if .mergeable == "CONFLICTING" or .mergeStateStatus == "DIRTY" then "conflict"
      elif (.mergeable as $m | ["MERGEABLE", "UNKNOWN"] | map(. == $m) | any)
        and (.mergeStateStatus as $s | ["BEHIND", "BLOCKED", "CLEAN", "DRAFT", "HAS_HOOKS", "UNKNOWN", "UNSTABLE"] | map(. == $s) | any) then "ok"
      else "incomplete" end' 2>/dev/null); then
  echo "❌ Unable to parse PR #$PR_NUMBER merge state (is jq installed?): $MERGE_JSON"
  exit 11
fi
case "$_disp" in
  conflict)
    echo "❌ PR #$PR_NUMBER conflicts with its base (mergeable=CONFLICTING or mergeStateStatus=DIRTY): $MERGE_JSON"
    echo "   GitHub will not run CI in this state; any green check is from an older HEAD."
    exit 10 ;;
  ok) ;;
  *) echo "❌ PR #$PR_NUMBER merge state is incomplete: $MERGE_JSON"; exit 11 ;;
esac
# #1278: the required checks come from the PR head's lock, so REPO_DIR must hold that commit.
# A stale checkout's lock could omit a required check that now fails.
_pr_head=$(printf '%s' "$MERGE_JSON" | jq -r '.headRefOid // empty' 2>/dev/null) || _pr_head=""
if ! [[ "$_pr_head" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
  echo "❌ PR #$PR_NUMBER has no usable headRefOid: $MERGE_JSON"; exit 11
fi
_wt_head=$(git -C "$REPO_DIR" rev-parse --verify -q HEAD) || _wt_head=""
if [ "$_wt_head" != "$_pr_head" ]; then
  echo "❌ $REPO_DIR is at ${_wt_head:-no commit}, not PR #$PR_NUMBER's head $_pr_head; its required-checks.lock may be stale."
  exit 17
fi
# The classifier reads the lock from that commit's object, never from the checkout's files,
# so an edit, an ignored or assume-unchanged file, or a checkout switch during the wait
# cannot change which checks are required.
# We run from /, so a relative TMPDIR would resolve there rather than in the caller's directory.
case "${TMPDIR:-}" in /*) ;; *) TMPDIR=/tmp ;; esac
umask 077   # an inherited umask (e.g. 0400) must not leave the copied lock unreadable
LOCK_DIR=$(mktemp -d) || { echo "❌ mktemp failed"; exit 14; }
trap 'rm -rf "$LOCK_DIR"' EXIT
# .github itself must be a directory (or absent): through a committed symlink, ls-tree below
# would find no lock and the classifier would fall back to counting every check.
_gh_dir=$(git -C "$REPO_DIR" ls-tree "$_pr_head" -- .github) || {
  echo "❌ cannot list .github at $_pr_head"; exit 14; }
case "$_gh_dir" in
  ""|"040000 tree "*) ;;
  *) echo "❌ .github at $_pr_head is not a directory: $_gh_dir"; exit 14 ;;
esac
_lock_in=$(git -C "$REPO_DIR" ls-tree "$_pr_head" -- .github/required-checks.lock) || {
  echo "❌ cannot list .github/required-checks.lock at $_pr_head"; exit 14; }
if [ -n "$_lock_in" ]; then
  # Only a regular file: a committed symlink would hand the classifier its target's path.
  case "$_lock_in" in
    "100644 blob "*|"100755 blob "*) ;;
    *) echo "❌ .github/required-checks.lock at $_pr_head is not a regular file: $_lock_in"; exit 14 ;;
  esac
  # The blob is PR-controlled: cap it before copying it out.
  _lock_size=$(git -C "$REPO_DIR" cat-file -s "$_pr_head:.github/required-checks.lock") || _lock_size=""
  if ! [[ "$_lock_size" =~ ^[0-9]{1,9}$ ]] || [ "$_lock_size" -gt 65536 ]; then
    echo "❌ .github/required-checks.lock at $_pr_head is over 64 KiB or unreadable (size ${_lock_size:-?})"; exit 14
  fi
  if ! mkdir "$LOCK_DIR/.github" \
     || ! git -C "$REPO_DIR" show "$_pr_head:.github/required-checks.lock" > "$LOCK_DIR/.github/required-checks.lock"; then
    echo "❌ cannot read .github/required-checks.lock at $_pr_head"; exit 14
  fi
fi

# Phase 1: Wait for all GitHub-registered checks (CI + automated reviewers).
# --watch waits for the FULL check set; lock-aware filtering applies to the
# decision below, not this wait. The wait is best effort: required checks are
# judged by Phase 2, reviewers by the worker's ack ledger. WATCH_RC= reports how
# it ended, raw (an exit 1 can be failing checks or an API error), or "skipped"
# without timeout(1), so the caller can say the full check set was not confirmed.
WATCH_RC=skipped
if [ -n "$TIMEOUT_BIN" ]; then
  WATCH_RC=0
  ( cd -- "$REPO_DIR" && "$TIMEOUT_BIN" 900 "$GH_BIN" pr checks "$PR_NUMBER" -R "$REPO_ID" --watch ) >&2 2>&1 || WATCH_RC=$?
fi

# Phase 2: Verify no REQUIRED checks are still pending (lock-aware; defensive).
# #1384: `gh pr checks` reads the PR's head at query time and its rows name no commit, so
# a head that moved A->B->A between two head checks could have B's results counted for A.
# The rows are read from the commit object $_pr_head instead, and keep the
# <name>\t<bucket>\t<elapsed>\t<link> shape relevant-check-status.sh reads. The state->bucket
# map is gh 2.107's (pkg/cmd/pr/checks/aggregate.go), read by node type: a CheckRun's own
# name, and its conclusion once COMPLETED (any other status is pending); a StatusContext's
# context and state, where only SUCCESS passes and ERROR or FAILURE fails. gh's de-duplication is not copied: the
# commit's rollup already holds only the latest attempt of each job (a re-run replaces the
# earlier attempt; seen on three re-run commits against the REST filter=all list), so every
# node counts, including same-named jobs and the same workflow run for two events. Two
# separate runs of one workflow for one commit and event are kept too (CodeQL's two dynamic
# runs on 8a109e21). They are not de-duplicated: workflow and event do not prove the newer
# run replaces the older one (two workflow_dispatch runs can take different inputs), so an
# older failure stays counted, which blocks rather than passes.
# Control characters in a name or link become spaces, so an app-chosen name cannot forge a
# row or carry a terminal escape, and a name holding one counts as failed, so it cannot pass as another
# name. Pages whose nodes do not add up to the connection's totalCount (the rollup changed
# between pages, or a page repeats), the same node id twice, a page cut short (hasNextPage left true), a later page with no rollup, a missing
# rollup field, a page without a node list, a page carrying GraphQL errors, or a node that is
# not a CheckRun or StatusContext with a name (and a string or null conclusion) is a parse failure; only a lone null rollup means the commit has no checks.
# Any gh or parse failure is exit 12: the helper counts a required check with no row as
# pending (#515), so a failed read must never look like an empty table (#522). A failed read
# is retried once first, since a rollup that changed between pages reads fine a moment later.
# shellcheck disable=SC2016  # GraphQL variables, not shell
CHECKS_QUERY='query($owner:String!,$name:String!,$oid:GitObjectID!,$endCursor:String){repository(owner:$owner,name:$name){object(oid:$oid){__typename ...on Commit{oid statusCheckRollup{contexts(first:100,after:$endCursor){totalCount nodes{__typename ...on StatusContext{id context state targetUrl} ...on CheckRun{id name status conclusion detailsUrl}} pageInfo{hasNextPage endCursor}}}}}}}'
# shellcheck disable=SC2016  # jq program, not shell
CHECKS_JQ='
if type != "array" or length == 0 then error("no pages") else . end
| if any(.[]; type != "object" or ((.errors // []) | length) > 0) then error("a page carries GraphQL errors") else . end
| [.[].data.repository.object] as $o
| if all($o[]; type == "object" and .oid == $oid and has("statusCheckRollup"))
  then . else error("not the commit asked for, or no statusCheckRollup field") end
| [$o[].statusCheckRollup] as $r
| if ($r | length) == 1 and $r[0] == null then []
  elif all($r[]; . != null and (.contexts.nodes | type) == "array"
          and (.contexts.pageInfo.hasNextPage | type) == "boolean")
       and all($r[:-1][]; .contexts.pageInfo.hasNextPage == true)
       and $r[-1].contexts.pageInfo.hasNextPage == false
       and all($r[]; .contexts.totalCount == $r[0].contexts.totalCount)
       and ([$r[].contexts.nodes[]] | length) == $r[0].contexts.totalCount
  then [$r[].contexts.nodes[]]
  else error("incomplete or malformed check pages") end
| if all(.[]; type == "object"
      and ((.__typename == "CheckRun" and (.name | type) == "string" and (.status | type) == "string"
            and has("conclusion") and (.conclusion == null or (.conclusion | type) == "string"))
        or (.__typename == "StatusContext" and (.context | type) == "string" and (.state | type) == "string"))
      and ((if .__typename == "CheckRun" then .name else .context end) | length) > 0)
  then . else error("a check node is not a CheckRun or StatusContext with a name") end
| if all(.[]; (.id | type) == "string") and (map(.id) | unique | length) == length
  then . else error("check nodes without an id, or one node twice") end
| .[]
| (if .__typename == "CheckRun" then .name else .context end) as $n
| (if ($n | test("[[:cntrl:]]")) then "fail"
   elif .__typename == "StatusContext" then
     (if .state == "SUCCESS" then "pass"
      elif .state == "ERROR" or .state == "FAILURE" then "fail"
      else "pending" end)
   elif .status != "COMPLETED" then "pending"
   elif .conclusion == "SUCCESS" then "pass"
   elif .conclusion == "SKIPPED" or .conclusion == "NEUTRAL" then "skipping"
   elif .conclusion == "FAILURE" or .conclusion == "TIMED_OUT" or .conclusion == "ACTION_REQUIRED" then "fail"
   elif .conclusion == "CANCELLED" then "cancel"
   else "pending" end) as $b
| [ $n,
    $b,
    "",
    ((if .__typename == "CheckRun" then .detailsUrl else .targetUrl end) // "" | tostring) ]
| map(gsub("[[:cntrl:]]"; " ")) | join("\t")'
_read_checks() {
  local pages
  pages=$(_gh api graphql --hostname "$_host" --paginate -f owner="${GOT_REPO%%/*}" -f name="${GOT_REPO#*/}" \
    -f oid="$_pr_head" -f query="$CHECKS_QUERY") || return 1
  printf '%s' "$pages" | jq -rs --arg oid "$_pr_head" "$CHECKS_JQ"
}
# A helper failure prints "helper-error" (exit 15), never its partial output. The
# self-resolver is off: it would re-exec the PR checkout's copy. "1 0 all 0" is the
# helper's own reserved failure line (failed > kept cannot happen).
_counts() {
  local out
  if out=$(printf '%s\n' "$1" | BUSDRIVER_DISABLE_RELEVANT_CHECK_SELF_RESOLVE=1 /bin/bash -p "$RCS" "$LOCK_DIR") \
     && [ "$out" != "1 0 all 0" ]; then
    printf '%s\n' "$out"
  else
    printf 'helper-error\n'
  fi
}
# The rows are $_pr_head's and are counted against its lock, so the PR must still be at that
# head. Checked before every wait (a moved head makes the rest of the wait pointless) and after the loop.
_check_head() {
  local now
  now=$(_gh pr view "$PR_NUMBER" -R "$REPO_ID" --json headRefOid -q .headRefOid) || {
    echo "❌ gh pr view failed re-reading PR #$PR_NUMBER's head"; exit 11; }
  if ! [[ "$now" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
    echo "❌ PR #$PR_NUMBER has no usable headRefOid on re-read: ${now:-empty}"; exit 11
  fi
  if [ "$now" != "$_pr_head" ]; then
    echo "❌ PR #$PR_NUMBER moved from $_pr_head to $now while its checks were counted."
    exit 17
  fi
}
# Six queries, five 60 s waits between them.
for i in 1 2 3 4 5 6; do
  if ! CHECKS_RAW=$(_read_checks) && ! CHECKS_RAW=$(_read_checks); then
    # gh's or jq's own error is on stderr, which is not redirected.
    echo "❌ cannot read the checks of PR #$PR_NUMBER's head $_pr_head (gh api graphql failed or its answer did not parse)"
    exit 12
  fi
  COUNTS=$(_counts "$CHECKS_RAW")
  # The header must be "<failed> <pending> <required|all> <kept>"; anything else is a helper failure.
  _hdr="${COUNTS%%$'\n'*}"
  if [ "$COUNTS" = helper-error ] || ! [[ "$_hdr" =~ ^[0-9]{1,9}\ [0-9]{1,9}\ (required|all)\ [0-9]{1,9}$ ]]; then
    echo "❌ relevant-check-status.sh failed: $RCS"; exit 15
  fi
  read -r _F PENDING _M _K <<<"$COUNTS"
  [ "${PENDING:-1}" -eq 0 ] && break
  [ "$i" -eq 6 ] && break
  _check_head
  echo "⏳ $PENDING required checks still pending — waiting 60s (attempt $i/5)..." >&2
  sleep 60
done
_check_head
if [ "${PENDING:-1}" -gt 0 ]; then
  echo "❌ $PENDING required checks still pending after 5 retries. Cannot proceed."
  exit 13
fi

# Phase 2.5: Verify all REQUIRED checks PASSED (advisory checks like CodeScene are
# non-blocking). Reuse the snapshot that showed no pending check, so a re-queued
# check cannot slip in between two queries.
read -r FAILED PENDING MODE KEPT <<<"$COUNTS"
if [ -z "${MODE:-}" ] || [ -z "${FAILED:-}" ] || [ -z "${KEPT:-}" ]; then FAILED=1; fi
# No relevant-check evidence (KEPT=0 — e.g. a required check never posted) must
# NOT read as clean; mirror the gate's KEPT>0 bootstrap guard.
if [ "${KEPT:-0}" -eq 0 ]; then FAILED=1; fi
# Advisory (cosmetic, mode-independent): CodeScene failing is non-blocking.
ADVISORY_FAILED=$(printf '%s\n' "$CHECKS_RAW" | grep -iE "CodeScene" | grep -cE "fail" || true)

printf 'FAILED=%s\nPENDING=%s\nMODE=%s\nKEPT=%s\nADVISORY_FAILED=%s\nWATCH_RC=%s\n' \
  "$FAILED" "${PENDING:-}" "${MODE:-}" "${KEPT:-}" "$ADVISORY_FAILED" "$WATCH_RC"
printf '%s\n' "$COUNTS" | tail -n +2 | sed '/^$/d; s/^/FAILED_ROW=/'
