#!/usr/bin/env bash
# pr-grind-check-wait.sh — pr-grinder Step 1: wait for checks, then count them (#1242).
#
# Usage: pr-grind-check-wait.sh <PR_NUMBER> <REPO_DIR>
#   REPO_DIR is the PR's checkout: gh resolves the repo from it, and
#   relevant-check-status.sh reads its .github/required-checks.lock.
#
# Exit 0 prints FAILED= PENDING= MODE= KEPT= ADVISORY_FAILED= lines, then one
# FAILED_ROW=<row> line per failing required check. Other exits:
#   2  bad arguments
#   10 the PR conflicts with its base (mergeable=CONFLICTING or mergeStateStatus=DIRTY)
#   11 gh pr view failed
#   12 gh pr checks failed
#   13 required checks still pending after 5 retries
set -u
unset CDPATH   # a relative cd must not resolve against an inherited CDPATH

PR_NUMBER="${1:-}"
REPO_DIR="${2:-}"
case "$PR_NUMBER" in ''|*[!0-9]*) echo "usage: pr-grind-check-wait.sh <PR_NUMBER> <REPO_DIR>" >&2; exit 2 ;; esac
# Resolve the helper before entering the checkout: a relative BASH_SOURCE would
# otherwise pick up the checkout's own scripts/relevant-check-status.sh.
RCS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/relevant-check-status.sh"
if [ -z "$REPO_DIR" ] || ! cd -- "$REPO_DIR" 2>/dev/null; then
  echo "pr-grind-check-wait: REPO_DIR is not a directory: $REPO_DIR" >&2; exit 2
fi
REPO_DIR=$(pwd)

# Phase 0 (#515): a CONFLICTING/DIRTY PR runs no CI, so no check covers this
# HEAD; ask merge state before the 900s --watch. `mergeable` and
# `mergeStateStatus` are distinct fields (CONFLICTING is only a `mergeable`
# value). A `gh` failure is a loud env bail, never an empty string.
if ! MERGE_JSON=$(gh pr view "$PR_NUMBER" --json mergeable,mergeStateStatus 2>&1); then
  echo "❌ Unable to determine PR #$PR_NUMBER merge state (gh pr view failed): $MERGE_JSON"
  exit 11
fi
MERGEABLE=$(printf '%s' "$MERGE_JSON" | jq -r '.mergeable // ""' 2>/dev/null)
MERGE_STATE=$(printf '%s' "$MERGE_JSON" | jq -r '.mergeStateStatus // ""' 2>/dev/null)
if [ "$MERGEABLE" = "CONFLICTING" ] || [ "$MERGE_STATE" = "DIRTY" ]; then
  echo "❌ PR #$PR_NUMBER is mergeable=$MERGEABLE / mergeStateStatus=$MERGE_STATE — the branch conflicts with its base."
  echo "   GitHub will not run CI in this state; any green check is from an older HEAD."
  exit 10
fi

# Phase 1: Wait for all GitHub-registered checks (CI + automated reviewers).
# --watch waits for the FULL check set; lock-aware filtering applies to the
# decision below, not this wait.
timeout 900 gh pr checks "$PR_NUMBER" --watch >&2 2>&1 || true

# Phase 2: Verify no REQUIRED checks are still pending (lock-aware; defensive).
# The helper counts a required check with no row as pending (#515), so a failed
# `gh pr checks` (empty output) would read as five rounds of "pending". Bail at
# once unless the output has a real status column: the token must be a whole
# tab-separated field, so an error like "failed to connect" never counts (#522).
_looks_like_check_table() {
  printf '%s\n' "$1" | awk -F'\t' 'NF>=2 { s=tolower($2); gsub(/^[ \t]+|[ \t]+$/,"",s); if (s ~ /^(pass|fail|failure|pending|queued|in_progress|expected|cancel|cancelled|skipping|neutral)$/) f=1 } END{exit !f}'
}
# Fail-CLOSED: any helper error reads as the blocking "1 0 all 0". The self-resolver
# is off: it would re-exec the PR checkout's copy, which the PR author controls.
_counts() {
  # Run from / so the helper's python3 -c cannot import modules from the checkout.
  # On a helper failure print only the blocking line, never its partial output.
  local out
  if out=$(cd / && printf '%s\n' "$1" | BUSDRIVER_DISABLE_RELEVANT_CHECK_SELF_RESOLVE=1 bash "$RCS" "$REPO_DIR" 2>/dev/null); then
    printf '%s\n' "$out"
  else
    printf '1 0 all 0\n'
  fi
}
# Six queries, five 60 s waits between them.
for i in 1 2 3 4 5 6; do
  GH_EXIT=0
  CHECKS_RAW=$(gh pr checks "$PR_NUMBER" 2>&1) || GH_EXIT=$?
  if [ "$GH_EXIT" -ne 0 ] && ! _looks_like_check_table "$CHECKS_RAW"; then
    echo "❌ gh pr checks failed (exit $GH_EXIT) — cannot verify check status: $CHECKS_RAW"
    exit 12
  fi
  COUNTS=$(_counts "$CHECKS_RAW")
  read -r _F PENDING _M _K <<<"$COUNTS"
  [ "${PENDING:-1}" -eq 0 ] && break
  [ "$i" -eq 6 ] && break
  echo "⏳ $PENDING required checks still pending — waiting 60s (attempt $i/5)..." >&2
  sleep 60
done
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

printf 'FAILED=%s\nPENDING=%s\nMODE=%s\nKEPT=%s\nADVISORY_FAILED=%s\n' \
  "$FAILED" "${PENDING:-}" "${MODE:-}" "${KEPT:-}" "$ADVISORY_FAILED"
printf '%s\n' "$COUNTS" | tail -n +2 | sed '/^$/d; s/^/FAILED_ROW=/'
