#!/usr/bin/env bash
STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
# Same constraint as run-review-loop.sh, so the report resolves the writer's file.
case "$STATE_DIR" in ""|-*|/*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
#
# log-metrics.sh — Append litmus review outcomes to a persistent JSONL log.
#
# Called from run-review-loop.sh after merge-findings determines the final verdict.
# Accumulates data over time so you can answer: "what's litmus's recall rate?"
#
# Usage (sourced):
#   source "$SCRIPT_DIR/lib/log-metrics.sh"
#   log_review_metrics "$status" "$issue_count" "$iteration" "$mode" "$cli" "$json_output" ["$lines"]
#   lines: the size to record, when the review did not read the whole staged diff
#
# Output: appends one JSON line to <git common dir>/busdriver/review-metrics.jsonl, or to
#         $STATE_DIR/review-metrics.jsonl when BUSDRIVER_STATE_DIR is customized or there is no repository
#

# Every worktree shares the git common dir, so a record outlives the worktree that made it (#1633).
# A state directory other than the default keeps its own log.
_metrics_dir=$STATE_DIR
# An inherited GIT_DIR or GIT_COMMON_DIR must not send the record to another repository.
if [[ "$STATE_DIR" =~ ^(\./)*\.claude/*$ ]] \
   && _git_dir=$(env -u GIT_DIR -u GIT_COMMON_DIR git rev-parse --git-common-dir 2>/dev/null) \
   && _git_dir=$(CDPATH='' cd -- "$_git_dir" && pwd -P); then  # not --path-format: it needs git 2.31
  _metrics_dir=$_git_dir/busdriver
fi
METRICS_FILE="${LITMUS_METRICS_FILE:-$_metrics_dir/review-metrics.jsonl}"

log_review_metrics() {
  local status="${1:-UNKNOWN}"
  local issue_count="${2:-0}"
  local iteration="${3:-1}"
  local mode="${4:-commit}"       # commit | pr
  local cli="${5:-unknown}"       # codex | claude | etc
  local json_output="${6:-"{}"}"
  local lines="${7:-}"

  mkdir -p "$(dirname "$METRICS_FILE")" || true  # a record that cannot be written must not end the review

  # Extract severity breakdown — litmus schema uses lowercase: high/medium/low
  local sev_high sev_medium sev_low
  sev_high=$(echo "$json_output" | jq '[.issues[]? | select(.severity == "high")] | length' 2>/dev/null || echo 0)
  sev_medium=$(echo "$json_output" | jq '[.issues[]? | select(.severity == "medium")] | length' 2>/dev/null || echo 0)
  sev_low=$(echo "$json_output" | jq '[.issues[]? | select(.severity == "low")] | length' 2>/dev/null || echo 0)

  # Get commit context
  local commit_sha branch_name
  commit_sha=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
  branch_name=$(git branch --show-current 2>/dev/null || echo "unknown")

  # Normalize PR base (match run-review-loop.sh normalization)
  local pr_base="${LITMUS_PR_BASE:-origin/main}"
  if [[ "$mode" == "pr" && -n "${LITMUS_PR_BASE:-}" && "$pr_base" != origin/* ]]; then
    pr_base="origin/${pr_base}"
  fi

  # Diff size (lines changed) — match both singular and plural forms from git stat
  # shellcheck disable=SC2312
  local diff_lines
  if [[ -n "$lines" ]]; then
    diff_lines=$lines
  elif [[ "$mode" == "pr" ]]; then
    diff_lines=$(git diff "refs/remotes/${pr_base}...HEAD" --stat 2>/dev/null | tail -1 | grep -oE '[0-9]+ insertion[s]?|[0-9]+ deletion[s]?' | grep -oE '[0-9]+' | paste -sd+ - | bc 2>/dev/null || echo 0)
  else
    diff_lines=$(git diff --cached --stat 2>/dev/null | tail -1 | grep -oE '[0-9]+ insertion[s]?|[0-9]+ deletion[s]?' | grep -oE '[0-9]+' | paste -sd+ - | bc 2>/dev/null || echo 0)
  fi

  # Use jq to build JSON safely (handles escaping of branch names, etc.)
  jq -n \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg status "$status" \
    --argjson issues "$issue_count" \
    --argjson iteration "$iteration" \
    --arg mode "$mode" \
    --arg cli "$cli" \
    --argjson sev_h "$sev_high" \
    --argjson sev_m "$sev_medium" \
    --argjson sev_l "$sev_low" \
    --arg commit "$commit_sha" \
    --arg branch "$branch_name" \
    --argjson diff_lines "${diff_lines:-0}" \
    -c '{ts:$ts,status:$status,issues:$issues,iteration:$iteration,mode:$mode,cli:$cli,severity:{high:$sev_h,medium:$sev_m,low:$sev_l},commit:$commit,branch:$branch,diff_lines:$diff_lines}' \
    >> "$METRICS_FILE" 2>/dev/null || true
}
