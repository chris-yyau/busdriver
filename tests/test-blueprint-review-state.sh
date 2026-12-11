#!/usr/bin/env bash
# Regression tests for blueprint-review state management.
#
# Guards against the high_issues_history YAML serialization bug where
# jq's default pretty-print produced multi-line array output that
# update_state_field could only partially overwrite, leaving orphan
# YAML lines that broke the trajectory check.
#
# Usage: bash tests/test-blueprint-review-state.sh
# Exit:  0 if all pass, 1 if any fail.

set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$REPO_ROOT/skills/blueprint-review/scripts/lib/state_management.sh"

PASS=0
FAIL=0
TOTAL=0

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  TOTAL=$((TOTAL + 1))
  if [[ "$expected" == "$actual" ]]; then
    printf "  PASS  %s\n" "$name"
    PASS=$((PASS + 1))
  else
    printf "  FAIL  %s\n        expected: %q\n        actual:   %q\n" \
      "$name" "$expected" "$actual"
    FAIL=$((FAIL + 1))
  fi
}

assert_true() {
  local name="$1" condition="$2"
  TOTAL=$((TOTAL + 1))
  if [[ "$condition" == "true" ]]; then
    printf "  PASS  %s\n" "$name"
    PASS=$((PASS + 1))
  else
    printf "  FAIL  %s\n" "$name"
    FAIL=$((FAIL + 1))
  fi
}

# ── Sandbox setup ─────────────────────────────────────────────────────
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
cd "$SANDBOX"

mkdir -p .claude "docs/reviews/test-slug"
echo "test-slug" > .claude/current-design-review.local

STATE_FILE="docs/reviews/test-slug/state.md"

# shellcheck source=/dev/null
source "$LIB"

write_state() { cat > "$STATE_FILE"; }

# Read the raw YAML line for a field (preserves quoting, no quote-stripping).
read_field_raw() {
  awk -v f="$1" '
    /^---$/ { in_yaml = !in_yaml; next }
    in_yaml && $0 ~ "^" f ":" { print; exit }
  ' "$STATE_FILE"
}

# Count lines inside frontmatter that look like orphan continuation
# (don't start with a key, comment, blank, or ---).
count_orphan_lines() {
  awk '
    /^---$/ { yaml_count++; next }
    yaml_count == 1 {
      if ($0 == "" || $0 ~ /^#/ || $0 ~ /^[a-zA-Z_][a-zA-Z0-9_]*:/) next
      print
    }
  ' "$STATE_FILE" | wc -l | tr -d ' '
}

# ── append_high_history: single-line invariant ────────────────────────
echo "── append_high_history single-line invariant ────────────────"

write_state <<'EOF'
---
active: true
high_issues_history: "[]"
early_stopped: ""
---
body
EOF

append_high_history 1
assert_eq "first append produces single-line JSON-as-string" \
  'high_issues_history: "[1]"' "$(read_field_raw high_issues_history)"
assert_eq "no orphan lines after first append" "0" "$(count_orphan_lines)"

append_high_history 2
assert_eq "second append accumulates" \
  'high_issues_history: "[1,2]"' "$(read_field_raw high_issues_history)"

append_high_history 3
assert_eq "third append accumulates" \
  'high_issues_history: "[1,2,3]"' "$(read_field_raw high_issues_history)"
assert_eq "still single-line and no orphans" "0" "$(count_orphan_lines)"

# ── Pre-existing multi-line corruption: salvage what we can ───────────
echo "── multi-line corruption repair (salvageable prefix) ────────"

write_state <<'EOF'
---
active: true
high_issues_history: "[2]"
  1
]"
early_stopped: ""
---
body
EOF

# get_state_field returns "[2]" (parses), so we recover [2] and append 4 → [2,4].
append_high_history 4
assert_eq "corrupt state with parseable prefix recovers" \
  'high_issues_history: "[2,4]"' "$(read_field_raw high_issues_history)"
assert_eq "orphan tail is cleaned up" "0" "$(count_orphan_lines)"
assert_true "early_stopped field still present after repair" \
  "$([[ "$(read_field_raw early_stopped)" == 'early_stopped: ""' ]] && echo true || echo false)"

# ── Pre-existing corruption with unparseable prefix: reset cleanly ────
echo "── corruption with unparseable prefix → reset to [] ─────────"

write_state <<'EOF'
---
active: true
high_issues_history: "["
  1
]"
early_stopped: ""
---
body
EOF

# get_state_field returns "[" — invalid JSON. New code resets to [] and appends.
STDERR_FILE="$SANDBOX/stderr.log"
append_high_history 5 2> "$STDERR_FILE"
assert_eq "unparseable prefix resets to [] then appends" \
  'high_issues_history: "[5]"' "$(read_field_raw high_issues_history)"
assert_true "warning printed to stderr on corruption" \
  "$(grep -qi corrupt "$STDERR_FILE" && echo true || echo false)"
assert_eq "orphan tail cleaned up" "0" "$(count_orphan_lines)"

# ── check_no_progress: exit codes ─────────────────────────────────────
echo "── check_no_progress trajectory logic ───────────────────────"

run_check() {
  set +e
  check_no_progress "$1" "${2:-1}" 2>/dev/null
  local rc=$?
  set -e
  echo "$rc"
}

assert_eq "[1,2] (HIGH didn't decrease) → exit 0 (no progress)" "0" \
  "$(run_check '[1,2]')"
assert_eq "[2,1] (HIGH decreased) → exit 1 (progressing)" "1" \
  "$(run_check '[2,1]')"
assert_eq "[1] (insufficient data) → exit 1" "1" \
  "$(run_check '[1]')"
assert_eq "[] (empty) → exit 1" "1" \
  "$(run_check '[]')"

# ── check_no_progress: parse error fails loud ─────────────────────────
echo "── check_no_progress on corrupt input ───────────────────────"

set +e
STDERR=$(check_no_progress "[1," 1 2>&1 >/dev/null)
RC=$?
set -e
assert_eq "corrupt JSON → exit 2 (distinguishable from progress)" "2" "$RC"
assert_true "warning printed to stderr on corrupt JSON" \
  "$(echo "$STDERR" | grep -qi corrupt && echo true || echo false)"

# ── check_no_progress: python injection is neutralized ────────────────
echo "── check_no_progress python injection guard ────────────────"

# A historical-style state.md attack would embed python that closes the
# triple-single-quoted heredoc. Pre-fix, this would execute arbitrary code.
# Post-fix, the value is passed via env var and cannot escape the source.
INJECTION_FILE="$SANDBOX/injection-marker.txt"
rm -f "$INJECTION_FILE"
PAYLOAD="''' + __import__('os').system('touch ${INJECTION_FILE}') + '''"
set +e
STDERR=$(check_no_progress "$PAYLOAD" 1 2>&1 >/dev/null)
RC=$?
set -e
assert_eq "injection payload → treated as corrupt JSON (exit 2)" "2" "$RC"
assert_true "injection did not execute (no marker file)" \
  "$([[ ! -e "$INJECTION_FILE" ]] && echo true || echo false)"

# Non-numeric window must not reach python — guard fires early.
set +e
STDERR=$(check_no_progress "[1,2]" "1; import os" 2>&1 >/dev/null)
RC=$?
set -e
assert_eq "non-numeric window → exit 2, never reaches python" "2" "$RC"
assert_true "stderr warns about positive-integer window guard" \
  "$(echo "$STDERR" | grep -qiE 'positive|numeric' && echo true || echo false)"

# window=0 must be rejected — would otherwise produce a degenerate
# h[-1:] slice (single element compared to itself → always "no progress"),
# firing auto-stop on a single-iteration run.
set +e
STDERR=$(check_no_progress "[1,2,3]" "0" 2>&1 >/dev/null)
RC=$?
set -e
assert_eq "window=0 → exit 2 (rejected as non-positive)" "2" "$RC"

# ── check_existing_review: python injection is neutralized ────────────
echo "── check_existing_review python injection guard ─────────────"

# Pre-fix, '$last_ts' was bash-interpolated into a python heredoc; a value
# containing `'; <python> ; '` would execute on trajectory-check time.
# Post-fix, the value is passed via env var and python's strptime simply
# rejects it. The payload uses open(...).close() as its side-effect detector
# (not os.system) so the test stays free of dual-use attack syntax.
CER_INJECTION_FILE="$SANDBOX/cer-injection-marker.txt"
rm -f "$CER_INJECTION_FILE"

mkdir -p "docs/reviews/test-cer"
echo "test-cer" > .claude/current-design-review.local

cat > "docs/reviews/test-cer/state.md" <<EOF
---
active: true
last_review_timestamp: "'; open('${CER_INJECTION_FILE}','w').close(); '"
---
body
EOF

set +e
DESIGN_REVIEW_STALE_HOURS=1 check_existing_review
set -e
assert_true "check_existing_review injection payload did not execute" \
  "$([[ ! -e "$CER_INJECTION_FILE" ]] && echo true || echo false)"

# Non-numeric DESIGN_REVIEW_STALE_HOURS must not reach python.
cat > "docs/reviews/test-cer/state.md" <<'EOF'
---
active: true
last_review_timestamp: "2026-05-06T12:00:00Z"
---
body
EOF

set +e
STDERR=$(DESIGN_REVIEW_STALE_HOURS="2; <import>" check_existing_review 2>&1 >/dev/null)
RC=$?
set -e
assert_eq "non-numeric DESIGN_REVIEW_STALE_HOURS → return 1 (treat as fresh)" "1" "$RC"
assert_true "stderr warns about non-numeric DESIGN_REVIEW_STALE_HOURS" \
  "$(echo "$STDERR" | grep -qi numeric && echo true || echo false)"

# Restore the original review pointer so the summary block remains stable
# if anyone extends the test below this point. Also clean up the auxiliary
# test-cer review directory so the cwd (the mktemp sandbox) doesn't leak
# state into any later assertions added below.
rm -rf "docs/reviews/test-cer"
echo "test-slug" > .claude/current-design-review.local

# ── append_medium_history: single-line invariant (v3.2) ───────────────
echo "── append_medium_history single-line invariant ──────────────"

# Intermediate variables (instead of inline command-substitution in assert
# calls) avoid the extra-masked-returns warning under litmus's opt-in rule
# set. Functional equivalent of the inline pattern used in the high block.

write_state <<'EOF'
---
active: true
high_issues_history: "[]"
medium_issues_history: "[]"
early_stopped: ""
---
body
EOF

append_medium_history 3
MED_FIELD=$(read_field_raw medium_issues_history)
assert_eq "first medium append produces single-line JSON-as-string" \
  'medium_issues_history: "[3]"' "$MED_FIELD"
ORPHANS=$(count_orphan_lines)
assert_eq "no orphan lines after first medium append" "0" "$ORPHANS"

append_medium_history 2
append_medium_history 1
MED_FIELD=$(read_field_raw medium_issues_history)
assert_eq "medium history accumulates" \
  'medium_issues_history: "[3,2,1]"' "$MED_FIELD"

# Verify HIGH history is unaffected by MEDIUM writes (no cross-contamination).
HI_FIELD=$(read_field_raw high_issues_history)
assert_eq "high_issues_history untouched by append_medium_history" \
  'high_issues_history: "[]"' "$HI_FIELD"

# get_medium_history mirrors get_high_history: empty/missing → "[]".
MED_HIST=$(get_medium_history)
assert_eq "get_medium_history returns current array" "[3,2,1]" "$MED_HIST"

# Backward-compat: state files written before v3.2 lack the field entirely.
# get_medium_history must return "[]" instead of dying or leaking other state.
write_state <<'EOF'
---
active: true
high_issues_history: "[1,2]"
early_stopped: ""
---
body
EOF
MED_HIST=$(get_medium_history)
assert_eq "get_medium_history on pre-v3.2 state returns []" "[]" "$MED_HIST"

# Critical: append_medium_history on pre-v3.2 state must inject the missing
# field, NOT silently no-op. Otherwise mid-flight upgrades never activate the
# new trajectory check. (Flagged by litmus PR #149 review — medium-severity.)
append_medium_history 4
MED_FIELD=$(read_field_raw medium_issues_history)
assert_eq "append_medium_history inserts field on pre-v3.2 state" \
  'medium_issues_history: "[4]"' "$MED_FIELD"
append_medium_history 3
MED_FIELD=$(read_field_raw medium_issues_history)
assert_eq "append_medium_history accumulates after insertion" \
  'medium_issues_history: "[4,3]"' "$MED_FIELD"
ES_FIELD=$(read_field_raw early_stopped)
assert_eq "early_stopped field still present after insertion" \
  'early_stopped: ""' "$ES_FIELD"

# ── init_state_file populates medium_issues_history (v3.2) ────────────
echo "── init_state_file emits medium_issues_history ──────────────"

rm -rf "docs/reviews/init-test" .claude/current-design-review.local
mkdir -p "docs/plans"
cat > "docs/plans/2026-05-25-init-test.md" <<'EOF'
# Test plan
EOF
INIT_STATE_FILE=$(init_state_file "docs/plans/2026-05-25-init-test.md" 5)
INIT_EXISTS=false
[[ -f "$INIT_STATE_FILE" ]] && INIT_EXISTS=true
assert_true "init_state_file created state file" "$INIT_EXISTS"

INIT_HAS_MED=false
grep -q '^medium_issues_history: "\[\]"' "$INIT_STATE_FILE" && INIT_HAS_MED=true
assert_true "init state.md contains medium_issues_history: \"[]\"" "$INIT_HAS_MED"

INIT_HAS_HI=false
grep -q '^high_issues_history: "\[\]"' "$INIT_STATE_FILE" && INIT_HAS_HI=true
assert_true "init state.md contains high_issues_history: \"[]\"" "$INIT_HAS_HI"

INIT_MAX_ITER=false
grep -q '^max_iterations: 5$' "$INIT_STATE_FILE" && INIT_MAX_ITER=true
assert_true "init state.md respects max_iterations argument" "$INIT_MAX_ITER"

# Restore the sandbox pointer for any future test additions.
rm -rf "docs/reviews/init-test" "docs/plans"
echo "test-slug" > .claude/current-design-review.local

# ── Coverage provenance: lib helpers ──────────────────────────────────
echo "── coverage provenance helpers ──────────────────────────────"

# Operate on the existing test-slug state (pointer stays test-slug) so
# read_field_raw / count_orphan_lines target the same file the helpers write.
write_state <<'EOF'
---
active: true
medium_issues_history: "[]"
early_stopped: ""
---
body
EOF
_ensure_coverage_fields

update_coverage_slot 1 agy agy true ok
update_coverage_slot 2 codex codex true ok
update_coverage_slot 3 grok none false explicit-none
recompute_coverage_status
assert_eq "two fulfilled + one explicit-none → DEGRADED" "DEGRADED" "$(get_state_field coverage_status)"
assert_eq "fulfilled_lens_count = 2" "2" "$(get_state_field fulfilled_lens_count)"
assert_eq "reviewer_3 reason persisted" "explicit-none" "$(get_state_field reviewer_3_reason)"

update_coverage_slot 3 grok grok true ok
recompute_coverage_status
assert_eq "all three fulfilled → FULL" "FULL" "$(get_state_field coverage_status)"
assert_eq "fulfilled_lens_count = 3" "3" "$(get_state_field fulfilled_lens_count)"

append_coverage_history 2
append_coverage_history 3
assert_eq "coverage_history single-line accumulates" \
  'coverage_history: "[2,3]"' "$(read_field_raw coverage_history)"
assert_eq "coverage history adds no orphan lines" "0" "$(count_orphan_lines)"

append_coverage_trend cov-slug 2
append_coverage_trend cov-slug 3
TREND_LINES=$(wc -l < .claude/blueprint-coverage-trend.local | tr -d ' ')
assert_eq "trend appends one JSONL line per call" "2" "$TREND_LINES"
TREND_LAST_OK=false
tail -n1 .claude/blueprint-coverage-trend.local | grep -q '"fulfilled_lens_count":3' && TREND_LAST_OK=true
assert_true "trend JSONL carries fulfilled_lens_count" "$TREND_LAST_OK"

rm -f ".claude/blueprint-coverage-trend.local"

# ── Coverage provenance: _ensure_coverage_fields migration ────────────
echo "── coverage migration on legacy state.md ────────────────────"

write_state <<'EOF'
---
active: true
medium_issues_history: "[]"
early_stopped: ""
---
body
EOF
COV_BEFORE=$(grep -c '^coverage_status:' "$STATE_FILE" || true)
assert_eq "legacy state.md lacks coverage block" "0" "$COV_BEFORE"
_ensure_coverage_fields
_ensure_coverage_fields  # idempotent
COV_AFTER=$(grep -c '^coverage_status:' "$STATE_FILE" || true)
assert_eq "migration inserts coverage block once (idempotent)" "1" "$COV_AFTER"
COV_R3=$(grep -c '^reviewer_3_reason:' "$STATE_FILE" || true)
assert_eq "migration inserts full per-slot block" "1" "$COV_R3"
assert_true "early_stopped still present after migration" \
  "$([[ "$(read_field_raw early_stopped)" == 'early_stopped: ""' ]] && echo true || echo false)"

# ── Coverage provenance: derive_coverage fulfillment logic ────────────
echo "── derive_coverage fulfillment logic ────────────────────────"

# derive_coverage lives in run-design-review-loop.sh (not the state lib). Extract
# its coverage functions + source the resolver to test the fulfillment rules —
# especially the empty-issues=PASS=fulfilled regression (the iter-1 review HIGH).
RESOLVE_LIB="$REPO_ROOT/scripts/lib/resolve-cli.sh"
LOOP="$REPO_ROOT/skills/blueprint-review/scripts/run-design-review-loop.sh"
COVFNS="$SANDBOX/covfns.sh"
awk '/^# ── Coverage provenance helpers/{p=1} /^# Main iteration loop/{p=0} p' "$LOOP" > "$COVFNS"
# shellcheck source=/dev/null
source "$RESOLVE_LIB"
# shellcheck source=/dev/null
source "$COVFNS"

init_state_file "docs/plans/DERIVE.md" >/dev/null
export RUN_ID="RID1"
AGY_OUTPUT_FILE="$(get_review_dir)/agy.json"
CODEX_OUTPUT_FILE="$(get_review_dir)/codex.json"
GROK_OUTPUT_FILE="$(get_review_dir)/grok.json"

update_coverage_slot 1 agy agy "" ok
update_coverage_slot 2 codex codex "" ok
update_coverage_slot 3 grok none "" explicit-none
printf '%s' '{"status":"PASS","issues":[],"metadata":{"run_id":"RID1"}}' > "$AGY_OUTPUT_FILE"
printf '%s' '{"status":"FAIL","issues":[{"severity":"high"}],"metadata":{"run_id":"RID1"}}' > "$CODEX_OUTPUT_FILE"
printf '%s' '{"status":"PASS","issues":[],"metadata":{"run_id":"RID1"}}' > "$GROK_OUTPUT_FILE"
derive_coverage
assert_eq "empty issues + PASS → FULFILLED (regression guard)" "true" "$(get_state_field reviewer_1_fulfilled)"
assert_eq "reviewer_1 reason ok" "ok" "$(get_state_field reviewer_1_reason)"
assert_eq "explicit-none slot → not fulfilled" "false" "$(get_state_field reviewer_3_fulfilled)"
assert_eq "explicit-none reason preserved" "explicit-none" "$(get_state_field reviewer_3_reason)"
assert_eq "derive → DEGRADED" "DEGRADED" "$(get_state_field coverage_status)"

update_coverage_slot 1 agy agy "" ok
update_coverage_slot 3 grok grok "" ok
printf '%s' '{"status":"PASS","issues":[],"metadata":{"run_id":"OLD"}}' > "$AGY_OUTPUT_FILE"
rm -f "$CODEX_OUTPUT_FILE"
printf '%s' '{"status":"ERROR","issues":[]}' > "$GROK_OUTPUT_FILE"
derive_coverage
assert_eq "stale run_id → stale" "stale" "$(get_state_field reviewer_1_reason)"
assert_eq "missing file → missing-output" "missing-output" "$(get_state_field reviewer_2_reason)"
assert_eq "ERROR status → runtime-failed" "runtime-failed" "$(get_state_field reviewer_3_reason)"
assert_eq "all unfulfilled → 0/3" "0" "$(get_state_field fulfilled_lens_count)"

# ADR 0053 legacy-artifact guard: a fresh-run_id PASS that carries
# runtime_escalated_from was not produced by its own reviewer this run, so it
# must never count as coverage.
update_coverage_slot 1 agy agy "" ok
update_coverage_slot 2 codex codex "" ok
update_coverage_slot 3 grok grok "" ok
printf '%s' '{"status":"PASS","issues":[],"metadata":{"run_id":"RID1"}}' > "$AGY_OUTPUT_FILE"
printf '%s' '{"status":"PASS","issues":[],"metadata":{"run_id":"RID1"}}' > "$CODEX_OUTPUT_FILE"
printf '%s' '{"status":"PASS","issues":[],"metadata":{"run_id":"RID1","runtime_escalated_from":"grok"}}' > "$GROK_OUTPUT_FILE"
derive_coverage
assert_eq "runtime_escalated_from on a fresh PASS → runtime-failed" "runtime-failed" "$(get_state_field reviewer_3_reason)"
assert_eq "runtime_escalated_from slot → not fulfilled" "false" "$(get_state_field reviewer_3_fulfilled)"
assert_eq "clean slots beside it still fulfilled" "true" "$(get_state_field reviewer_1_fulfilled)"
assert_eq "legacy-artifact guard → DEGRADED" "DEGRADED" "$(get_state_field coverage_status)"

COV_STATUS_BEFORE=$(get_state_field coverage_status)
BLUEPRINT_COVERAGE_PROVENANCE=0 derive_coverage
assert_eq "flag off → derive_coverage is a no-op" "$COV_STATUS_BEFORE" "$(get_state_field coverage_status)"

rm -rf "docs/reviews/derive" "docs/plans"
echo "test-slug" > .claude/current-design-review.local

# ── init_state_file reports failed writes (#1371) ─────────────────
echo "── init_state_file reports failed writes (#1371) ────────────"
rw_exists() { [[ -e "$1" ]] && echo true || echo false; }

# Opening a directory for output fails for root too, so this case runs everywhere.
rm -rf docs/reviews/rw-test
echo "prior-slug" > .claude/current-design-review.local
mkdir -p docs/reviews/rw-test/state.md
RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
assert_eq "state.md is a directory → init_state_file fails" "1" "$RW_RC"
assert_eq "state.md is a directory → pointer unchanged" "prior-slug" "$(cat .claude/current-design-review.local || true)"
assert_eq "state.md is a directory → nothing written inside it" "" "$(find docs/reviews/rw-test/state.md -type f)"
rm -rf docs/reviews/rw-test

# A state write that fails after the file was opened leaves no partial state.md behind.
rm -f .claude/current-design-review.local
RW_RC=0
( cat() { printf 'partial'; return 1; }; init_state_file "docs/plans/rw-test.md" ) >/dev/null 2>&1 || RW_RC=$?
assert_eq "state write fails mid-way → init_state_file fails" "1" "$RW_RC"
assert_eq "state write fails mid-way → no partial state.md" "false" "$(rw_exists docs/reviews/rw-test/state.md)"
assert_eq "state write fails mid-way → no pointer left" "false" "$(rw_exists .claude/current-design-review.local)"
rm -rf docs/reviews/rw-test

# Re-initializing over an existing review never truncates it (#1378). Only the write from
# stdin fails; reading a file still works.
mkdir -p docs/reviews/rw-test
echo "prior history" > docs/reviews/rw-test/state.md
echo "prior-slug" > .claude/current-design-review.local
RW_RC=0
( cat() { if [[ $# -eq 0 ]]; then printf 'partial'; return 1; fi; command cat "$@"; }
  init_state_file "docs/plans/rw-test.md" ) >/dev/null 2>&1 || RW_RC=$?
assert_eq "re-init write fails mid-way → init_state_file fails" "1" "$RW_RC"
assert_eq "re-init write fails mid-way → old state.md intact" "prior history" "$(cat docs/reviews/rw-test/state.md || true)"
assert_eq "re-init write fails mid-way → pointer unchanged" "prior-slug" "$(cat .claude/current-design-review.local || true)"
assert_eq "re-init write fails mid-way → no temporary files left" "" "$(find docs/reviews/rw-test .claude -maxdepth 1 -name '.*.*' -type f)"
rm -rf docs/reviews/rw-test

# A read-only old state.md still refuses the re-init, as an in-place write did.
mkdir -p docs/reviews/rw-test
echo "stale state" > docs/reviews/rw-test/state.md
chmod 444 docs/reviews/rw-test/state.md
echo "prior-slug" > .claude/current-design-review.local
RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
chmod 644 docs/reviews/rw-test/state.md
if [[ "$(id -u || true)" -ne 0 ]]; then
  assert_eq "read-only old state.md → init_state_file fails" "1" "$RW_RC"
  assert_eq "read-only old state.md → old state kept" "stale state" "$(cat docs/reviews/rw-test/state.md || true)"
  assert_eq "read-only old state.md → pointer unchanged" "prior-slug" "$(cat .claude/current-design-review.local || true)"
fi
rm -rf docs/reviews/rw-test

# A fresh init under a umask that makes new files read-only still writes them (the
# directories already exist and are writable).
rm -rf docs/reviews/rw-test; rm -f .claude/current-design-review.local; mkdir -p docs/reviews/rw-test
RW_RC=0; RW_OUT=$( umask 0222; init_state_file "docs/plans/rw-test.md" 2>/dev/null ) || RW_RC=$?
assert_eq "umask 0222 → fresh init succeeds" "0" "$RW_RC"
assert_eq "umask 0222 → state.md written read-only" "-r--r--r--" "$(ls -l docs/reviews/rw-test/state.md | cut -c1-10)"
chmod 644 docs/reviews/rw-test/state.md .claude/current-design-review.local 2>/dev/null
rm -rf docs/reviews/rw-test

# A successful re-init keeps the old state.md's mode and publishes the pointer.
mkdir -p docs/reviews/rw-test
echo "prior history" > docs/reviews/rw-test/state.md
chmod 640 docs/reviews/rw-test/state.md
RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
assert_eq "re-init → succeeds" "0" "$RW_RC"
assert_eq "re-init → pointer names the slug" "rw-test" "$(cat .claude/current-design-review.local || true)"
assert_eq "re-init → state.md keeps its mode" "-rw-r-----" "$(ls -l docs/reviews/rw-test/state.md | cut -c1-10)"
assert_eq "re-init → fresh state written" "true" "$(grep -q '^iteration: 1$' docs/reviews/rw-test/state.md && echo true || echo false)"
rm -rf docs/reviews/rw-test

# A re-init under umask 0222 still replaces an existing writable state.md, as an in-place
# write did (mktemp's staging file would otherwise be read-only).
mkdir -p docs/reviews/rw-test
echo "prior history" > docs/reviews/rw-test/state.md
RW_RC=0; RW_OUT=$( umask 0222; init_state_file "docs/plans/rw-test.md" 2>/dev/null ) || RW_RC=$?
assert_eq "umask 0222 → re-init succeeds" "0" "$RW_RC"
assert_eq "umask 0222 → re-init writes fresh state" "true" "$(grep -q '^iteration: 1$' docs/reviews/rw-test/state.md && echo true || echo false)"
chmod 644 .claude/current-design-review.local 2>/dev/null
rm -rf docs/reviews/rw-test

# A re-init keeps the old state.md's extended attributes, as an in-place write did.
mkdir -p docs/reviews/rw-test
echo "prior history" > docs/reviews/rw-test/state.md
if xattr -w user.bd.test kept docs/reviews/rw-test/state.md 2>/dev/null; then
  XA_GET() { xattr -p user.bd.test "$1" 2>/dev/null || true; }
elif setfattr -n user.bd.test -v kept docs/reviews/rw-test/state.md 2>/dev/null; then
  XA_GET() { getfattr --only-values -n user.bd.test "$1" 2>/dev/null || true; }
fi
if [[ "$(type -t XA_GET || true)" == function ]]; then
  RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
  assert_eq "re-init → succeeds with xattrs" "0" "$RW_RC"
  assert_eq "re-init → state.md keeps its extended attributes" "kept" "$(XA_GET docs/reviews/rw-test/state.md)"
  unset -f XA_GET
else
  echo "  SKIP  no user extended attributes on this filesystem"
fi
rm -rf docs/reviews/rw-test
if [[ "$(id -u || true)" -eq 0 ]]; then
  echo "  SKIP  running as root: read-only directories do not refuse writes"
else
  rm -rf docs/reviews/rw-test
  echo "prior-slug" > .claude/current-design-review.local

  mkdir -p docs/reviews/rw-test
  chmod 555 docs/reviews/rw-test
  RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
  chmod 755 docs/reviews/rw-test
  assert_eq "read-only review dir → init_state_file fails" "1" "$RW_RC"
  assert_eq "read-only review dir → no state path printed" "" "$RW_OUT"
  assert_eq "read-only review dir → pointer unchanged" "prior-slug" "$(cat .claude/current-design-review.local || true)"
  assert_eq "read-only review dir → no state.md" "false" "$(rw_exists docs/reviews/rw-test/state.md)"

  # The pointer cannot be published: no state.md is left, and the pointer is untouched.
  rm -rf docs/reviews/rw-test
  chmod 555 .claude
  RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
  chmod 755 .claude
  assert_eq "pointer not publishable → init_state_file fails" "1" "$RW_RC"
  assert_eq "pointer not publishable → pointer unchanged" "prior-slug" "$(cat .claude/current-design-review.local || true)"
  assert_eq "pointer not publishable → no state.md written" "false" "$(rw_exists docs/reviews/rw-test/state.md)"

  # The same with an older state.md: it is put back as it was (#1378).
  mkdir -p docs/reviews/rw-test
  echo "stale state" > docs/reviews/rw-test/state.md
  chmod 555 .claude
  RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
  chmod 755 .claude
  assert_eq "pointer not publishable, old state.md → init_state_file fails" "1" "$RW_RC"
  assert_eq "pointer not publishable, old state.md → old state put back" "stale state" "$(cat docs/reviews/rw-test/state.md || true)"
  assert_eq "pointer not publishable, old state.md → pointer unchanged" "prior-slug" "$(cat .claude/current-design-review.local || true)"
  assert_eq "pointer not publishable, old state.md → no temporary files left" "" "$(find docs/reviews/rw-test .claude -maxdepth 1 -name '.*.*' -type f)"

  rm -rf docs/reviews/rw-test
  rm -f .claude/current-design-review.local
  mkdir -p docs/reviews/rw-test
  chmod 555 docs/reviews/rw-test
  RW_RC=0; RW_OUT=$(init_state_file "docs/plans/rw-test.md" 2>/dev/null) || RW_RC=$?
  chmod 755 docs/reviews/rw-test
  assert_eq "no prior pointer, state write fails → init_state_file fails" "1" "$RW_RC"
  assert_eq "no prior pointer, state write fails → no pointer left" "false" "$(rw_exists .claude/current-design-review.local)"

  rm -rf docs/reviews/rw-test
fi

# ── Summary ───────────────────────────────────────────────────────────
echo ""
echo "── Summary ──────────────────────────────────────────────────"
echo "Total: $TOTAL  Pass: $PASS  Fail: $FAIL"
[[ $FAIL -eq 0 ]]
