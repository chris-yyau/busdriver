#!/bin/bash
# State management for blueprint-review
# Uses YAML frontmatter pattern from litmus

# Intentional pipeline patterns: command-substitution-in-pipeline is used
# throughout for log/yaml inspection where the inner command's exit code
# is not load-bearing. Disabling SC2312 keeps the noise out of CI without
# masking real signal (we still want SC2155, SC2034, etc.).
# shellcheck disable=SC2312

set -euo pipefail

STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"

# Derive a slug from the design file name for namespacing review outputs
# e.g. "docs/plans/2026-03-10-analytics-redesign.md" → "analytics-redesign"
get_review_slug() {
  local design_file="$1"
  local base
  base=$(basename "$design_file" .md)
  # Strip leading date prefix (YYYY-MM-DD-). Uses sed because bash parameter
  # expansion patterns can't express bounded-count quantifiers cleanly without
  # extglob and an over-broad glob; sed regex is more legible here.
  # shellcheck disable=SC2001
  echo "$base" | sed 's/^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}-//'
}

# Get the review output directory for the current review
# Reads the slug from the pointer file written by init
# unless the loop has pinned its directory (#948); an inherited value never counts.
unset _DR_REVIEW_DIR_PIN
get_review_dir() {
  if [[ -n "${_DR_REVIEW_DIR_PIN:-}" ]]; then
    echo "$_DR_REVIEW_DIR_PIN"
    return
  fi
  local pointer_file="$STATE_DIR/current-design-review.local"
  if [[ -f "$pointer_file" ]]; then
    local slug
    slug=$(cat "$pointer_file" 2>/dev/null)
    if [[ -n "$slug" ]]; then
      echo "docs/reviews/$slug"
      return
    fi
  fi
  # Fallback: flat directory (backward compat)
  echo "docs/reviews"
}

# Get a review output file path (e.g. get_review_file "agy.json")
get_review_file() {
  local name="$1"
  echo "$(get_review_dir)/$name"
}

# Get the state file path
get_state_file() {
  echo "$(get_review_dir)/state.md"
}

# _publish_file <path>: write stdin to a temporary file beside <path>, then rename it into
# place (#1378). The file is built the way an in-place write would leave it: a new one is
# created exclusively by the redirection (umask and default ACLs apply as before), and an
# existing one is copied with cp -p (mode, owner, ACLs) before it is rewritten, so a
# read-only state.md still refuses the write.
_publish_file() {
  local dest="$1" tmp=""
  if [[ -f "$dest" ]]; then
    # A rename needs no write access to <path>; refuse what an in-place write would have.
    [[ -O "$dest" && -w "$dest" ]] || return 1
    # mktemp's file is read-only under umask 0222, so cp could not open it. GNU/uutils
    # cp -p drops extended attributes; BSD cp has no --preserve but -p keeps them.
    tmp=$(mktemp "$(dirname -- "$dest")/.$(basename -- "$dest").XXXXXX") && chmod u+w "$tmp" \
      && { cp --preserve=all -- "$dest" "$tmp" 2>/dev/null || cp -p -- "$dest" "$tmp"; } \
      && cat > "$tmp" && mv -f -- "$tmp" "$dest" && return 0
  else
    tmp="$(dirname -- "$dest")/.$(basename -- "$dest").$$.$RANDOM"
    [[ ! -e "$tmp" && ! -L "$tmp" ]] || return 1
    # set -C opens with O_EXCL, so a file or symlink planted at that name is refused.
    if (set -C; cat > "$tmp") && mv -f -- "$tmp" "$dest"; then return 0; fi
    # Refused names were not ours to remove.
    [[ -f "$tmp" && ! -L "$tmp" && -O "$tmp" ]] || tmp=""
  fi
  [[ -z "$tmp" ]] || rm -f -- "$tmp"
  return 1
}

# Initialize state file
init_state_file() {
  local design_file="$1"
  local max_iterations="${2:-5}"

  # Derive slug and create namespaced directory
  local slug
  slug=$(get_review_slug "$design_file")
  local review_dir="docs/reviews/$slug"
  local state_file="$review_dir/state.md"
  # The pointer lets other scripts find the current review.
  local pointer_file="$STATE_DIR/current-design-review.local"
  # #1371/#1378: each file is written beside itself and renamed into place, state.md
  # first, so a failed or killed init never truncates either one and the pointer never
  # names a state that is not there yet. If the pointer cannot be published, an older
  # state.md is put back from a link taken before the rename. The caller
  # (init-design-review.sh) holds docs/reviews/.continue.lock, which the loop also takes.
  local f
  for f in "$state_file" "$pointer_file"; do
    if [[ -L "$f" || ( -e "$f" && ! -f "$f" ) ]]; then
      echo "Error: $f is not a regular file" >&2; return 1
    fi
  done
  mkdir -p "$review_dir" "$STATE_DIR" || { echo "Error: could not create $review_dir or $STATE_DIR" >&2; return 1; }
  local backup=""
  if [[ -e "$state_file" ]]; then
    backup=$(mktemp "$review_dir/.state.md.old.XXXXXX") \
      && { ln -f -- "$state_file" "$backup" 2>/dev/null || cp -p -- "$state_file" "$backup"; } \
      || { [[ -z "$backup" ]] || rm -f -- "$backup"; echo "Error: could not keep a copy of $state_file" >&2; return 1; }
  fi

  if ! _publish_file "$state_file" <<EOF
---
active: true
iteration: 1
max_iterations: $max_iterations
started_at: "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
design_file: "$design_file"
status: "IN_PROGRESS"
last_review_timestamp: ""

# Review results
agy_status: ""
codex_status: ""
grok_status: ""
claude_status: ""

# Progress model (replaces binary FAIL/PASS)
progress_status: ""
high_issues: 0
medium_issues: 0
low_issues: 0

# Category-aware blocking counts (excludes TDD-discoverable + scope-expansion findings)
plan_blocking_high: 0
plan_blocking_medium: 0
deferred_issues: 0

# Trajectory of plan_blocking_high across iterations — used for early-stop check
high_issues_history: "[]"
# Trajectory of plan_blocking_medium across iterations — used for early-stop check
# when state is medium_issues_remaining (HIGH already resolved but MEDIUMs persist)
medium_issues_history: "[]"

# Coverage provenance (reviewer fulfillment honesty — see DESIGN-blueprint-review-coverage-provenance)
coverage_status: ""
fulfilled_lens_count: 0
reviewer_1_requested: ""
reviewer_1_actual: ""
reviewer_1_fulfilled: ""
reviewer_1_reason: ""
reviewer_2_requested: ""
reviewer_2_actual: ""
reviewer_2_fulfilled: ""
reviewer_2_reason: ""
reviewer_3_requested: ""
reviewer_3_actual: ""
reviewer_3_fulfilled: ""
reviewer_3_reason: ""
coverage_history: "[]"
early_stopped: ""
pre_park_progress_status: ""
pre_park_recorded: false
---

# Design Review State

Claude is the arbiter. Convergence = Claude's verdict.

## Current Status

Waiting for first review iteration...
EOF
  then
    [[ -z "$backup" ]] || rm -f -- "$backup"
    echo "Error: could not write $state_file" >&2
    return 1
  fi
  if ! printf '%s\n' "$slug" | _publish_file "$pointer_file"; then
    if [[ -n "$backup" ]]; then
      mv -f -- "$backup" "$state_file" || echo "Error: could not put back $state_file; the old one is at $backup" >&2
    else
      rm -f -- "$state_file"
    fi
    echo "Error: could not write $pointer_file" >&2
    return 1
  fi
  [[ -z "$backup" ]] || rm -f -- "$backup"

  echo "$state_file"
}

# Read YAML frontmatter field
get_state_field() {
  local field="$1"
  local state_file
  state_file=$(get_state_file)

  if [[ ! -f "$state_file" ]]; then
    echo ""
    return 1
  fi

  # Extract YAML frontmatter and parse field
  awk -v field="$field" '
    /^---$/ { in_yaml = !in_yaml; next }
    in_yaml && $0 ~ "^" field ":" {
      sub("^" field ": *", "")
      gsub(/"/, "")
      print
      exit
    }
  ' "$state_file"
}

# Update YAML frontmatter field
update_state_field() {
  local field="$1"
  local value="$2"
  local state_file
  state_file=$(get_state_file)

  if [[ ! -f "$state_file" ]]; then
    echo "Error: State file not found: $state_file" >&2
    return 1
  fi

  # Create temp file
  local temp_file="${state_file}.tmp"

  # Update field in YAML frontmatter
  # NOTE: Uses ENVIRON for 'value' because awk -v interprets C escape sequences
  # (\n, \t, \\), which breaks when values contain JSON with literal backslashes.
  #
  # `skipping` consumes orphan continuation lines left over from a prior
  # multi-line value (e.g. pre-fix pretty-printed JSON). It resets at the next
  # frontmatter delimiter, key, blank line, or comment.
  _AWK_VALUE="$value" awk -v field="$field" '
    BEGIN { value = ENVIRON["_AWK_VALUE"] }
    /^---$/ {
      yaml_count++
      skipping = 0
      print
      next
    }
    yaml_count == 1 && $0 ~ "^" field ":" {
      print field ": " value
      skipping = 1
      next
    }
    yaml_count == 1 && skipping {
      if ($0 == "" || $0 ~ /^#/ || $0 ~ /^[a-zA-Z_][a-zA-Z0-9_]*:/) {
        skipping = 0
        print
        next
      }
      next
    }
    { print }
  ' "$state_file" > "$temp_file"

  mv "$temp_file" "$state_file"
}

# Increment iteration counter
increment_iteration() {
  local current
  current=$(get_state_field "iteration")
  local next=$((current + 1))
  update_state_field "iteration" "$next"
  update_state_field "last_review_timestamp" "\"$(date -u +"%Y-%m-%dT%H:%M:%SZ")\""
}

# Check if max iterations reached
is_max_iterations_reached() {
  local current max
  current=$(get_state_field "iteration")
  max=$(get_state_field "max_iterations")

  [[ $current -ge $max ]]
}

# Ensure grok_status field exists in the YAML frontmatter.
# Required because update_state_field cannot insert missing keys — it only
# rewrites lines that already match `^field:`. State files written before
# grok was added as reviewer_3 (2026-05-26) lack this field; without
# insertion, update_review_statuses would silently no-op on grok_status
# for any resumed review started before the upgrade. Inserted before
# `claude_status:` which has existed in every state.md version.
_ensure_grok_status_field() {
  local state_file
  state_file=$(get_state_file)
  if [[ ! -f "$state_file" ]]; then
    return 0
  fi
  if grep -q '^grok_status:' "$state_file"; then
    return 0
  fi
  local temp_file="${state_file}.tmp"
  awk '
    /^---$/ { yaml_count++ }
    yaml_count == 1 && !inserted && /^claude_status:/ {
      print "grok_status: \"\""
      inserted = 1
    }
    { print }
  ' "$state_file" > "$temp_file"
  mv "$temp_file" "$state_file"
}

# Update review statuses
update_review_statuses() {
  local agy_status="$1"
  local codex_status="$2"
  local claude_status="$3"
  # grok_status added 2026-05-26 as 4th positional arg for blueprint-review
  # reviewer_3. Default empty (state field not written) for backward compat
  # with callers that haven't migrated; the loop passes "unavailable" when
  # grok is not configured/installed.
  local grok_status="${4:-}"

  _ensure_grok_status_field
  update_state_field "agy_status" "\"$agy_status\""
  update_state_field "codex_status" "\"$codex_status\""
  update_state_field "claude_status" "\"$claude_status\""
  [[ -n "$grok_status" ]] && update_state_field "grok_status" "\"$grok_status\""
}

# Check convergence — Claude is the arbiter (Critic #4)
# PASS = progress_status is "passed" or "low_issues_only"
check_convergence() {
  local progress
  progress=$(get_state_field "progress_status")
  [[ "$progress" == "passed" || "$progress" == "low_issues_only" ]]
}

# Check if an active review exists and whether it's stale
# Returns 0 if stale (safe to clean), 1 if active with progress, 2 if no active review
#
# F10 fix: also checks time-based staleness. A review with progress that hasn't
# been touched in DESIGN_REVIEW_STALE_HOURS (default: 2) is considered stale.
# This prevents previous-session reviews from blocking new reviews indefinitely.
check_existing_review() {
  local pointer_file="$STATE_DIR/current-design-review.local"
  if [[ ! -f "$pointer_file" ]]; then
    return 2  # No active review
  fi

  local slug
  slug=$(cat "$pointer_file" 2>/dev/null)
  if [[ -z "$slug" ]]; then
    return 2
  fi

  local state_file="docs/reviews/$slug/state.md"
  if [[ ! -f "$state_file" ]]; then
    # Pointer exists but state file is gone — orphaned pointer
    return 0
  fi

  local active
  active=$(awk '/^---$/ { in_yaml = !in_yaml; next } in_yaml && /^active:/ { sub("^active: *", ""); gsub(/"/, ""); print; exit }' "$state_file")
  if [[ "$active" != "true" ]]; then
    return 2  # Review already completed
  fi

  local last_ts
  last_ts=$(awk '/^---$/ { in_yaml = !in_yaml; next } in_yaml && /^last_review_timestamp:/ { sub("^last_review_timestamp: *", ""); gsub(/"/, ""); print; exit }' "$state_file")
  if [[ -z "$last_ts" ]]; then
    return 0  # Never completed an iteration — stale
  fi

  # F10: Time-based staleness check — a review from a previous session
  # (older than DESIGN_REVIEW_STALE_HOURS) is stale even if it has progress.
  #
  # last_ts and stale_hours are passed via env vars — NOT interpolated into
  # the python source string — so a state.md value containing `'` or python
  # fragments cannot escape the python -c body and execute arbitrary code.
  local stale_hours="${DESIGN_REVIEW_STALE_HOURS:-2}"
  # Accept what python float() would parse: signed decimals (including the
  # bare-leading-dot form `.5` and bare-trailing-dot form `2.`) and
  # scientific notation. Pre-fix this validator did not exist and the value
  # flowed straight into a python -c source string — a literal `import os; …`
  # payload would have executed. Rejecting only "definitely-not-a-number"
  # keeps the injection door shut without breaking unusual-but-valid configs
  # (`+2`, `.5`, `2.`, `1e2`, etc.).
  if ! [[ "$stale_hours" =~ ^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$ ]]; then
    # Bad config — return 1 = "active with progress". Caller treats this as
    # "do not clean", which is the safe path: a misconfigured environment
    # variable should never cause cleanup logic to clobber an in-progress
    # review. The user sees the warning on stderr and fixes the config.
    echo "warning: DESIGN_REVIEW_STALE_HOURS must be numeric (got: $stale_hours); skipping staleness check" >&2
    return 1
  fi
  if command -v python3 &>/dev/null; then
    local is_time_stale
    is_time_stale=$(_CER_LAST_TS="$last_ts" _CER_STALE_HOURS="$stale_hours" python3 -c '
from datetime import datetime, timezone, timedelta
import os
try:
    ts = os.environ["_CER_LAST_TS"]
    stale_hours = float(os.environ["_CER_STALE_HOURS"])
    for fmt in ("%Y-%m-%dT%H:%M:%SZ", "%Y-%m-%dT%H:%M:%S%z", "%Y-%m-%d"):
        try:
            dt = datetime.strptime(ts, fmt)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            break
        except ValueError:
            continue
    else:
        print("FRESH")
        exit()
    age = datetime.now(timezone.utc) - dt
    print("STALE" if age > timedelta(hours=stale_hours) else "FRESH")
except Exception:
    print("FRESH")
' 2>/dev/null || echo "FRESH")
    if [[ "$is_time_stale" == "STALE" ]]; then
      return 0  # Stale by time — safe to clean
    fi
  fi

  return 1  # Active with progress
}

# Clean up stale review state
cleanup_stale_review() {
  local pointer_file="$STATE_DIR/current-design-review.local"
  if [[ ! -f "$pointer_file" ]]; then
    return
  fi

  local slug
  slug=$(cat "$pointer_file" 2>/dev/null)

  # Mark state as inactive if it exists. A stopped review (park or ceiling) keeps its
  # terminal status (#948): --continue classifies the stop by it.
  local state_file="docs/reviews/$slug/state.md"
  if [[ -f "$state_file" ]] \
     && ! [[ "$(_sf_get "$state_file" status || true)" =~ ^(parked_no_progress|uncountable_claude_output|max_iterations_exceeded)$ ]]; then
    local temp_file="${state_file}.tmp"
    awk '/^---$/ { yaml_count++ } yaml_count == 1 && /^active:/ { print "active: false"; next } yaml_count == 1 && /^status:/ { print "status: \"ABANDONED\""; next } { print }' "$state_file" > "$temp_file"
    mv "$temp_file" "$state_file"
  fi

  rm -f "$pointer_file"
}

# Mark review as complete
mark_review_complete() {
  local final_status="$1"  # PASS or FAIL
  local state_file tmp
  state_file=$(get_state_file)
  if [[ ! -f "$state_file" ]]; then
    echo "Error: State file not found: $state_file" >&2
    return 1
  fi
  # status and active in ONE write (#948): at a park or ceiling it is the loop's last
  # state write, and init (active) and --continue (status) each read it.
  tmp="${state_file}.complete.tmp"
  cp -p "$state_file" "$tmp"
  _sf_set "$tmp" "status" "\"$final_status\""
  _sf_set "$tmp" "active" "false"
  mv "$tmp" "$state_file"
}

# Append to state file body
append_to_state() {
  local content="$1"
  local state_file
  state_file=$(get_state_file)

  echo -e "\n$content" >> "$state_file"
}

# Get current iteration
get_current_iteration() {
  get_state_field "iteration"
}

# Get max iterations
get_max_iterations() {
  get_state_field "max_iterations"
}

# Get design file path
get_design_file() {
  get_state_field "design_file"
}

# Append a plan-blocking-high count to the trajectory history (JSON array stored as YAML string).
# Used by trajectory-aware early-stop logic to detect unconverging loops.
#
# NOTE: The state field is named `high_issues_history` (not `plan_blocking_high_history`)
# for backward compat with already-initialized state.md files. The values stored are
# plan-blocking HIGH counts, NOT raw HIGH counts — see Phase 4 in run-design-review-loop.sh.
append_high_history() {
  local count="$1"
  local current
  current=$(get_state_field "high_issues_history")
  # Reset to [] for empty, missing, or unparseable values. get_state_field strips
  # quotes via gsub, so a healthy field comes back as a bare JSON array (e.g. `[1,2]`).
  # A corrupt field may come back truncated (e.g. `[` from a multi-line value);
  # validate before passing to jq so we recover instead of silently losing history.
  if [[ -z "$current" || "$current" == '""' ]]; then
    current="[]"
  elif command -v jq &>/dev/null && ! echo "$current" | jq -e 'type == "array"' >/dev/null 2>&1; then
    echo "warning: high_issues_history was corrupt ($current); resetting to []" >&2
    current="[]"
  fi
  local updated
  if command -v jq &>/dev/null; then
    # -c (compact) is REQUIRED — jq pretty-prints by default, which would emit
    # a multi-line array. update_state_field is line-based and can't safely write
    # multi-line values, so the result must be single-line.
    updated=$(echo "$current" | jq -c --argjson c "$count" '. + [$c]' 2>/dev/null || echo "[$count]")
  else
    # Fallback: simple string concatenation (jq absent on this host).
    # Without jq we can't fully validate JSON, so apply a minimal well-formedness
    # guard — must start with [ AND end with ] — and reset to [] otherwise.
    # Without this, a truncated value like "[" (the corruption this PR repairs)
    # would yield "[, $count]" via ${current%]} (no-op when no trailing ]),
    # which is invalid JSON and gets written back to state.md.
    if [[ "$current" == "[]" ]]; then
      updated="[$count]"
    elif [[ "$current" =~ ^\[.*\]$ ]]; then
      updated="${current%]}, $count]"
    else
      echo "warning: high_issues_history was corrupt ($current); resetting to []" >&2
      updated="[$count]"
    fi
  fi
  # Belt-and-suspenders: collapse any stray newlines so the YAML write stays
  # single-line even if a future change reintroduces pretty-printed input.
  updated="${updated//$'\n'/}"
  # Wrap in quotes so YAML parses it as a string, not a sequence
  update_state_field "high_issues_history" "\"$updated\""
}

# Get the plan-blocking-high trajectory history as JSON array.
get_high_history() {
  local hist
  hist=$(get_state_field "high_issues_history")
  if [[ -z "$hist" || "$hist" == '""' ]]; then
    echo "[]"
  else
    echo "$hist"
  fi
}

# Ensure medium_issues_history field exists in the YAML frontmatter.
# Required because update_state_field cannot insert missing keys — it only
# rewrites lines that already match `^field:`. State files written before
# v3.2 lack this field; without insertion, append_medium_history would
# silently no-op on mid-flight pre-upgrade reviews and the MEDIUM trajectory
# early-stop would never activate. Inserted before `early_stopped:` (a
# sibling that has existed in every state.md version).
_ensure_medium_history_field() {
  local state_file
  state_file=$(get_state_file)
  if [[ ! -f "$state_file" ]]; then
    return 0
  fi
  if grep -q '^medium_issues_history:' "$state_file"; then
    return 0
  fi
  local temp_file="${state_file}.tmp"
  awk '
    /^---$/ { yaml_count++ }
    yaml_count == 1 && !inserted && /^early_stopped:/ {
      print "medium_issues_history: \"[]\""
      inserted = 1
    }
    { print }
  ' "$state_file" > "$temp_file"
  mv "$temp_file" "$state_file"
}

# Append a plan-blocking-medium count to the trajectory history (JSON array stored as YAML string).
# Used by trajectory-aware early-stop logic when HIGH is resolved but MEDIUMs persist
# (progress_status == medium_issues_remaining). Mirrors append_high_history.
append_medium_history() {
  local count="$1"
  _ensure_medium_history_field
  local current
  current=$(get_state_field "medium_issues_history")
  if [[ -z "$current" || "$current" == '""' ]]; then
    current="[]"
  elif command -v jq &>/dev/null && ! echo "$current" | jq -e 'type == "array"' >/dev/null 2>&1; then
    echo "warning: medium_issues_history was corrupt ($current); resetting to []" >&2
    current="[]"
  fi
  local updated
  if command -v jq &>/dev/null; then
    updated=$(echo "$current" | jq -c --argjson c "$count" '. + [$c]' 2>/dev/null || echo "[$count]")
  else
    if [[ "$current" == "[]" ]]; then
      updated="[$count]"
    elif [[ "$current" =~ ^\[.*\]$ ]]; then
      updated="${current%]}, $count]"
    else
      echo "warning: medium_issues_history was corrupt ($current); resetting to []" >&2
      updated="[$count]"
    fi
  fi
  updated="${updated//$'\n'/}"
  update_state_field "medium_issues_history" "\"$updated\""
}

# Get the plan-blocking-medium trajectory history as JSON array.
get_medium_history() {
  local hist
  hist=$(get_state_field "medium_issues_history")
  if [[ -z "$hist" || "$hist" == '""' ]]; then
    echo "[]"
  else
    echo "$hist"
  fi
}

# ── Coverage provenance (reviewer fulfillment honesty) ──────────
# Lazily insert the coverage block into a (possibly legacy) state.md.
# Idempotent; sentinel = coverage_status. Mirrors _ensure_medium_history_field.
_ensure_coverage_fields() {
  local state_file
  state_file=$(get_state_file)
  if [[ ! -f "$state_file" ]]; then
    return 0
  fi
  if grep -q '^coverage_status:' "$state_file"; then
    return 0
  fi
  local temp_file="${state_file}.tmp"
  awk '
    /^---$/ { yaml_count++ }
    yaml_count == 1 && !inserted && /^early_stopped:/ {
      print "coverage_status: \"\""
      print "fulfilled_lens_count: 0"
      print "reviewer_1_requested: \"\""
      print "reviewer_1_actual: \"\""
      print "reviewer_1_fulfilled: \"\""
      print "reviewer_1_reason: \"\""
      print "reviewer_2_requested: \"\""
      print "reviewer_2_actual: \"\""
      print "reviewer_2_fulfilled: \"\""
      print "reviewer_2_reason: \"\""
      print "reviewer_3_requested: \"\""
      print "reviewer_3_actual: \"\""
      print "reviewer_3_fulfilled: \"\""
      print "reviewer_3_reason: \"\""
      print "coverage_history: \"[]\""
      inserted = 1
    }
    { print }
  ' "$state_file" > "$temp_file"
  mv "$temp_file" "$state_file"
}

# update_coverage_slot <n> <requested> <actual> <fulfilled> <reason>
# Persist one reviewer slot's provenance. At dispatch time only requested/actual/
# resolve-reason are known (fulfilled left ""); the derivation step calls again
# with the finalized fulfilled/reason.
update_coverage_slot() {
  local n="$1" requested="$2" actual="$3" fulfilled="$4" reason="$5"
  _ensure_coverage_fields
  update_state_field "reviewer_${n}_requested" "\"$requested\""
  update_state_field "reviewer_${n}_actual" "\"$actual\""
  update_state_field "reviewer_${n}_fulfilled" "\"$fulfilled\""
  update_state_field "reviewer_${n}_reason" "\"$reason\""
}

# Recompute fulfilled_lens_count + coverage_status from the three fulfilled fields.
recompute_coverage_status() {
  _ensure_coverage_fields
  local n count=0 f
  for n in 1 2 3; do
    f=$(get_state_field "reviewer_${n}_fulfilled")
    [[ "$f" == "true" ]] && count=$((count + 1))
  done
  update_state_field "fulfilled_lens_count" "$count"
  if [[ "$count" -eq 3 ]]; then
    update_state_field "coverage_status" "\"FULL\""
  else
    update_state_field "coverage_status" "\"DEGRADED\""
  fi
}

# append_coverage_history <count> — per-ITERATION fulfilled_lens_count within this
# review (mirrors append_medium_history serialization discipline). Cross-review
# history is the trend file (append_coverage_trend), NOT this field.
append_coverage_history() {
  local count="$1"
  _ensure_coverage_fields
  local current
  current=$(get_state_field "coverage_history")
  if [[ -z "$current" || "$current" == '""' ]]; then
    current="[]"
  elif command -v jq &>/dev/null && ! echo "$current" | jq -e 'type == "array"' >/dev/null 2>&1; then
    echo "warning: coverage_history was corrupt ($current); resetting to []" >&2
    current="[]"
  fi
  local updated
  if command -v jq &>/dev/null; then
    updated=$(echo "$current" | jq -c --argjson c "$count" '. + [$c]' 2>/dev/null || echo "[$count]")
  else
    if [[ "$current" == "[]" ]]; then
      updated="[$count]"
    elif [[ "$current" =~ ^\[.*\]$ ]]; then
      updated="${current%]}, $count]"
    else
      echo "warning: coverage_history was corrupt ($current); resetting to []" >&2
      updated="[$count]"
    fi
  fi
  updated="${updated//$'\n'/}"
  update_state_field "coverage_history" "\"$updated\""
}

# append_coverage_trend <slug> <fulfilled_lens_count>
# ONE JSONL line per COMPLETED review → .claude/blueprint-coverage-trend.local
# (gitignored). Cross-review history for the chronic-degradation check.
append_coverage_trend() {
  local slug="$1" count="$2"
  local trend_file="$STATE_DIR/blueprint-coverage-trend.local"
  mkdir -p "$STATE_DIR"
  local ts
  ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  # Build the JSONL line with python3 so a slug containing quotes/backslashes/
  # newlines cannot corrupt the trend file. Values passed via env (not argv) to
  # avoid any shell-quoting concerns. count is coerced to int (default 0).
  if ! _CT_TS="$ts" _CT_SLUG="$slug" _CT_COUNT="$count" python3 -c '
import json, os
print(json.dumps({
    "ts": os.environ["_CT_TS"],
    "slug": os.environ["_CT_SLUG"],
    "fulfilled_lens_count": int(os.environ.get("_CT_COUNT") or 0),
}, separators=(",", ":")))
' >> "$trend_file" 2>/dev/null; then
    # Fallback if python3 is unavailable: strip characters that would break JSONL.
    local safe_slug
    safe_slug=$(printf '%s' "$slug" | tr -d '"\\\n\r')
    printf '{"ts":"%s","slug":"%s","fulfilled_lens_count":%s}\n' "$ts" "$safe_slug" "$count" >> "$trend_file"
  fi
}

# Trajectory check.
# Exit codes:
#   0 — no progress (auto-stop is safe to fire)
#   1 — still progressing OR not enough data yet
#   2 — corrupt history (could not parse JSON); warning emitted to stderr
# The caller (`&& check_no_progress`) treats any non-zero as "don't auto-stop",
# so exit 2 is fail-safe but distinguishable when looking at logs.
#
# History and window are passed via environment variables — NOT interpolated
# into the python source — so a state.md value containing `'''` or python
# fragments cannot escape the heredoc and execute arbitrary code.
check_no_progress() {
  local history="$1"
  local window="${2:-1}"
  # Reject 0 and non-numerics. window=0 would produce a degenerate slice
  # (h[-1:] — single element compared to itself, always "no progress"),
  # firing auto-stop on a single iteration.
  if ! [[ "$window" =~ ^[1-9][0-9]*$ ]]; then
    echo "warning: check_no_progress window must be a positive integer (got: $window)" >&2
    return 2
  fi
  _CNP_HISTORY="$history" _CNP_WINDOW="$window" python3 -c '
import json, os, sys
window = int(os.environ["_CNP_WINDOW"])
try:
    h = json.loads(os.environ["_CNP_HISTORY"])
except (ValueError, json.JSONDecodeError) as e:
    sys.stderr.write("warning: issues_history is corrupt (" + str(e) + "); skipping trajectory check\n")
    sys.exit(2)
if not isinstance(h, list) or len(h) < window + 1:
    sys.exit(1)
recent = h[-(window + 1):]
if recent[-1] < recent[0]:
    sys.exit(1)
sys.exit(0)
'
}

# ── Accountable continuation (#948) ─────────────────────────────
# Park-site twin of _ensure_medium_history_field: update_state_field cannot insert
# a missing key, so a state written before #948 would silently drop the pre-park
# write. Inserts whichever of the two keys is missing, before the closing `---`.
_ensure_pre_park_fields() {
  local state_file
  state_file=$(get_state_file)
  if [[ ! -f "$state_file" ]]; then
    return 0
  fi
  local need_status=1 need_marker=1
  grep -q '^pre_park_progress_status:' "$state_file" && need_status=0
  grep -q '^pre_park_recorded:' "$state_file" && need_marker=0
  if [[ "$need_status" -eq 0 && "$need_marker" -eq 0 ]]; then
    return 0
  fi
  local temp_file="${state_file}.tmp"
  awk -v s="$need_status" -v m="$need_marker" '
    /^---$/ {
      yaml_count++
      if (yaml_count == 2) {
        if (s) print "pre_park_progress_status: \"\""
        if (m) print "pre_park_recorded: false"
      }
    }
    { print }
  ' "$state_file" > "$temp_file"
  mv "$temp_file" "$state_file"
}

# record_pre_park <status> — persist the blocker a park leaves behind, so
# `init-design-review.sh --continue` never has to reconstruct it (#948 D5 part 1).
# Filtered to the only values --continue accepts; the marker is written LAST, so a
# lost value write leaves no marker and --continue falls back to the legacy rules.
record_pre_park() {
  local value="$1"
  case "$value" in
    blocked_by_high_issues|medium_issues_remaining) ;;
    *) value="" ;;
  esac
  _ensure_pre_park_fields
  update_state_field "pre_park_progress_status" "\"$value\""
  update_state_field "pre_park_recorded" "true"
}

# Path-explicit helpers for `--continue`. That path must never resolve a state file
# through the pointer (get_state_file re-reads it on every call), so it reads and
# writes an explicit path or its own temporary copy with these.

# _sf_get <state_file> <field> — the same parse as get_state_field.
_sf_get() {
  local file="$1" field="$2"
  [[ -f "$file" ]] || return 1
  awk -v field="$field" '
    /^---$/ { in_yaml = !in_yaml; next }
    in_yaml && $0 ~ "^" field ":" {
      sub("^" field ": *", "")
      gsub(/"/, "")
      print
      exit
    }
  ' "$file"
}

# _sf_set <state_file> <field> <value> — the same transform as update_state_field,
# except that a missing key is inserted before the closing `---`.
_sf_set() {
  local file="$1" field="$2" value="$3"
  local temp_file="${file}.tmp"
  _AWK_VALUE="$value" awk -v field="$field" '
    BEGIN { value = ENVIRON["_AWK_VALUE"] }
    /^---$/ {
      yaml_count++
      skipping = 0
      if (yaml_count == 2 && !done) { print field ": " value; done = 1 }
      print
      next
    }
    yaml_count == 1 && $0 ~ "^" field ":" {
      if (!done) { print field ": " value; done = 1 }
      skipping = 1
      next
    }
    yaml_count == 1 && skipping {
      if ($0 == "" || $0 ~ /^#/ || $0 ~ /^[a-zA-Z_][a-zA-Z0-9_]*:/) {
        skipping = 0
        print
        next
      }
      next
    }
    { print }
  ' "$file" > "$temp_file"
  mv "$temp_file" "$file"
}

# state_file_is_stale <state_file> — check_existing_review's staleness test on an
# explicit path, read-only. 0 = stale; 1 = not stale, including on a bad
# DESIGN_REVIEW_STALE_HOURS or a missing python3 (fail closed: "not stale" refuses).
# loop_alive <review dir> (#948): a loop holds <dir>/.loop.pid for its whole run: its
# PID, then one line per reviewer job it starts, which outlive a SIGKILLed loop. Alive
# while any of them is. A file that is empty, unreadable or unparsable, a symlink, or a
# reused PID, reads as alive: that refuses rather than admits.
loop_alive() {
  local f="$1/.loop.pid"
  [[ -e "$f" || -L "$f" ]] || return 1
  [[ -L "$f" || ! -f "$f" || ! -r "$f" ]] && return 0  # never open a FIFO or device
  _pids_alive "$f" && return 0
  # Every PID read was dead, the loop's (line 1) included, so nothing appends any more:
  # read the now-final file once more for a job appended while the first read ran.
  _pids_alive "$f"
}
_pids_alive() {  # <file>: true if any PID listed is alive, or the file is empty or unparsable
  local pid n=0
  while IFS= read -r pid || [[ -n "$pid" ]]; do
    n=$((n + 1))
    [[ "$pid" =~ ^[0-9]+$ ]] || return 0
    if kill -0 "$pid" 2>/dev/null || ps -p "$pid" >/dev/null 2>&1; then
      # A zombie (killed, not yet reaped) appends nothing; any other or unknown state is alive.
      [[ "$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')" == Z* ]] || return 0
    fi
  done < "$1"
  [[ $n -eq 0 ]]
}

state_file_is_stale() {
  local file="$1" last_ts
  last_ts=$(_sf_get "$file" "last_review_timestamp") || return 1
  [[ -z "$last_ts" ]] && return 0
  local stale_hours="${DESIGN_REVIEW_STALE_HOURS:-2}"
  [[ "$stale_hours" =~ ^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$ ]] || return 1
  command -v python3 &>/dev/null || return 1
  local verdict
  verdict=$(_CER_LAST_TS="$last_ts" _CER_STALE_HOURS="$stale_hours" python3 -c '
from datetime import datetime, timezone, timedelta
import os
try:
    ts = os.environ["_CER_LAST_TS"]
    stale_hours = float(os.environ["_CER_STALE_HOURS"])
    for fmt in ("%Y-%m-%dT%H:%M:%SZ", "%Y-%m-%dT%H:%M:%S%z", "%Y-%m-%d"):
        try:
            dt = datetime.strptime(ts, fmt)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            break
        except ValueError:
            continue
    else:
        print("FRESH")
        exit()
    age = datetime.now(timezone.utc) - dt
    print("STALE" if age > timedelta(hours=stale_hours) else "FRESH")
except Exception:
    print("FRESH")
' 2>/dev/null || echo "FRESH")
  [[ "$verdict" == "STALE" ]]
}

# state_file_quiet_for <state_file> <seconds> — 0 when the file has not been
# modified for at least <seconds>. A parking or ceiling-stopped loop writes its
# stop signal BEFORE its last few state writes (each an mv), so a state that shows
# the signal but changed a moment ago may still have a loop finishing on it.
state_file_quiet_for() {
  local file="$1" secs="$2" now mtime
  now=$(date +%s)
  mtime=$(stat -c %Y "$file" 2>/dev/null || stat -f %m "$file" 2>/dev/null) || return 1
  [[ "$mtime" =~ ^[0-9]+$ ]] || return 1
  [[ $((now - mtime)) -ge "$secs" ]]
}
