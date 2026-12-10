#!/usr/bin/env bash
# #1321: a fresh init-design-review.sh re-opens the document, so a PASS marker it
# already carries is downgraded to PENDING at init, not left standing until the first
# verdict. A document whose marker cannot be normalized gets no review state.
# shellcheck disable=SC2312  # $(tail ...) only feeds a failure message
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
REPO=$PWD
INIT="$REPO/skills/blueprint-review/scripts/init-design-review.sh"
MO="$REPO/hooks/gate-scripts/lib/marker_ops.py"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }

ROOT=$(mktemp -d) || exit 1
trap 'rm -rf "$ROOT"' EXIT
PASSED=0 FAILED=0
ok() { printf '  PASS  %s\n' "$1"; PASSED=$((PASSED + 1)); }
no() { printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); }

# fixture <name> <doc body (printf format)>: own repo, pinned environment; prints its path.
fixture() {
  local w="$ROOT/$1"
  mkdir -p "$w/home" "$w/spec" "$w/.claude" "$w/docs/reviews" || return 1
  git -C "$w" init -q . >/dev/null 2>&1 || return 1
  # shellcheck disable=SC2059
  printf "$2" > "$w/spec/demo.md"
  printf '%s' "$w"
}
run_init() {   # run_init <fixture> [design file, default spec/demo.md]
  ( cd "$1" && env HOME="$1/home" BUSDRIVER_STATE_DIR=.claude BUSDRIVER_PLUGIN_ROOT="$REPO" \
      CLAUDE_PLUGIN_ROOT="$REPO" BLUEPRINT_COVERAGE_PROVENANCE=0 \
      /bin/bash -p "$INIT" "${2:-spec/demo.md}" >"$1/init.log" 2>&1 )
}
honored() { python3 -I "$MO" reviewed "$1" >/dev/null 2>&1; }

# 1. LF document with an honored PASS: init succeeds and the doc reads PENDING.
W=$(fixture lf '# Demo\n\n<!-- design-reviewed: PASS -->\n\nBody.\n')
if honored "$W/spec/demo.md"; then ok "1 precondition: PASS is honored before init"; else no "1 precondition" "reader did not honor the fixture PASS"; fi
if run_init "$W"; then ok "1 init exits 0"; else no "1 init exits 0" "$(tail -n 3 "$W/init.log")"; fi
if honored "$W/spec/demo.md"; then no "1 PASS no longer honored" "still honored after init"; else ok "1 PASS no longer honored"; fi
if grep -qx '<!-- design-reviewed: PENDING -->' "$W/spec/demo.md"; then ok "1 marker reads PENDING"; else no "1 marker reads PENDING" "$(cat "$W/spec/demo.md")"; fi
if grep -q 'Body.' "$W/spec/demo.md"; then ok "1 rest of the document kept"; else no "1 rest of the document kept"; fi

# 2. CRLF document: the reader's line grammar, not a byte-level LF strip.
W=$(fixture crlf '# Demo\r\n<!-- design-reviewed: PASS -->\r\nBody.\r\n')
if run_init "$W"; then ok "2 init exits 0"; else no "2 init exits 0" "$(tail -n 3 "$W/init.log")"; fi
if honored "$W/spec/demo.md"; then no "2 CRLF PASS no longer honored" "still honored"; else ok "2 CRLF PASS no longer honored"; fi
printf '# Demo\r\n<!-- design-reviewed: PENDING -->\r\nBody.\r\n' > "$ROOT/crlf.want"
if cmp -s "$ROOT/crlf.want" "$W/spec/demo.md"; then ok "2 only the marker changed, CRLF kept"; else no "2 only the marker changed, CRLF kept" "$(od -c "$W/spec/demo.md" | head -n 4)"; fi

# 3. No marker: the document is byte-for-byte unchanged.
W=$(fixture none '# Demo\n\nNo marker.\n')
cp "$W/spec/demo.md" "$ROOT/none.orig"
if run_init "$W"; then ok "3 init exits 0"; else no "3 init exits 0" "$(tail -n 3 "$W/init.log")"; fi
if cmp -s "$ROOT/none.orig" "$W/spec/demo.md"; then ok "3 unmarked doc unchanged"; else no "3 unmarked doc unchanged"; fi

# 4. Downgrade refused (the document is a symlink, even to a file inside the checkout):
#    fail closed, no state. A symlink rather than chmod, so a privileged runner sees it too.
W=$(fixture ro '# Demo\n<!-- design-reviewed: PASS -->\n')
mv "$W/spec/demo.md" "$W/spec/real.md" && ln -s real.md "$W/spec/demo.md"
if run_init "$W"; then no "4 init refuses" "exited 0"; else ok "4 init refuses"; fi
if [[ ! -e "$W/docs/reviews/demo/state.md" ]]; then ok "4 no state.md written"; else no "4 no state.md written"; fi
if grep -q 'Could not downgrade' "$W/init.log"; then ok "4 refusal names the cause"; else no "4 refusal names the cause" "$(tail -n 3 "$W/init.log")"; fi
rm "$W/spec/demo.md" && cp "$W/spec/real.md" "$W/spec/demo.md"
if run_init "$W"; then ok "4 a later init succeeds once fixed (lock released)"; else no "4 later init" "$(tail -n 3 "$W/init.log")"; fi

# 5. A stale review exists and the downgrade fails: the stale review is not cleaned up.
W=$(fixture stale '# Demo\n<!-- design-reviewed: PASS -->\n')
mkdir -p "$W/plan2" && printf '# Other\n' > "$W/plan2/other.md"
if run_init "$W" plan2/other.md; then ok "5 setup: first review initialised"; else no "5 setup" "$(tail -n 3 "$W/init.log")"; fi
mv "$W/spec/demo.md" "$W/spec/real.md" && ln -s real.md "$W/spec/demo.md"
if run_init "$W"; then no "5 init refuses" "exited 0"; else ok "5 init refuses"; fi
if [[ "$(cat "$W/.claude/current-design-review.local" 2>/dev/null)" == other ]]; then ok "5 pointer still names the stale review"; else no "5 pointer kept"; fi
if grep -q '^active: true' "$W/docs/reviews/other/state.md"; then ok "5 stale review not abandoned"; else no "5 stale review not abandoned" "$(head -n 8 "$W/docs/reviews/other/state.md")"; fi

# 6. An active review blocks init: the document keeps its PASS (init changed nothing).
W=$(fixture active '# Demo\n<!-- design-reviewed: PASS -->\n')
mkdir -p "$W/docs/reviews/other"
printf 'other' > "$W/.claude/current-design-review.local"
printf -- '---\nactive: true\niteration: 1\nmax_iterations: 5\ndesign_file: "plan2/other.md"\nlast_review_timestamp: "%s"\n---\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$W/docs/reviews/other/state.md"
if run_init "$W"; then no "6 init refuses an active review" "exited 0"; else ok "6 init refuses an active review"; fi
if grep -q 'Active review loop already exists' "$W/init.log"; then ok "6 refused for the active review"; else no "6 refused for the active review" "$(tail -n 3 "$W/init.log")"; fi
if honored "$W/spec/demo.md"; then ok "6 PASS untouched on refusal"; else no "6 PASS untouched on refusal"; fi

# 7. The review state cannot be created (docs/reviews/demo is a file): refused before the doc changes.
W=$(fixture nostate '# Demo\n<!-- design-reviewed: PASS -->\n')
printf 'x' > "$W/docs/reviews/demo"
if run_init "$W"; then no "7 init refuses" "exited 0"; else ok "7 init refuses"; fi
if honored "$W/spec/demo.md"; then ok "7 PASS untouched on refusal"; else no "7 PASS untouched on refusal"; fi

# 9. A missing marker engine is reported as such, not as a document problem.
W=$(fixture noengine '# Demo\n<!-- design-reviewed: PASS -->\n')
if ( cd "$W" && env HOME="$W/home" BUSDRIVER_STATE_DIR=.claude BUSDRIVER_PLUGIN_ROOT="$ROOT/nowhere" \
      CLAUDE_PLUGIN_ROOT="$ROOT/nowhere" BLUEPRINT_COVERAGE_PROVENANCE=0 \
      /bin/bash -p "$INIT" spec/demo.md >"$W/init.log" 2>&1 ); then no "9 init refuses" "exited 0"; else ok "9 init refuses"; fi
if grep -q 'marker engine is missing' "$W/init.log"; then ok "9 refusal names the missing engine"; else no "9 refusal names the missing engine" "$(tail -n 3 "$W/init.log")"; fi
if honored "$W/spec/demo.md"; then ok "9 PASS untouched"; else no "9 PASS untouched"; fi

# 10. #1371: the review state cannot be written (read-only docs/reviews/demo): init fails,
#     says so, and leaves no state and no pointer. Root ignores the mode, so skip there.
if [[ "$(id -u)" -ne 0 ]]; then
  W=$(fixture rostate '# Demo\n\nBody.\n')
  mkdir -p "$W/docs/reviews/demo" && chmod 555 "$W/docs/reviews/demo"
  if run_init "$W"; then no "10 init fails" "exited 0"; else ok "10 init fails"; fi
  chmod 755 "$W/docs/reviews/demo"
  if [[ ! -e "$W/docs/reviews/.continue.lock" ]]; then ok "10 lock released"; else no "10 lock released"; fi
  if grep -q 'Could not write the review state' "$W/init.log"; then ok "10 failure names the cause"; else no "10 failure names the cause" "$(tail -n 3 "$W/init.log")"; fi
  if [[ ! -e "$W/docs/reviews/demo/state.md" ]]; then ok "10 no state.md"; else no "10 no state.md"; fi
  if [[ ! -e "$W/.claude/current-design-review.local" ]]; then ok "10 no pointer"; else no "10 no pointer" "$(cat "$W/.claude/current-design-review.local")"; fi
  if run_init "$W"; then ok "10 a later init succeeds once fixed"; else no "10 later init" "$(tail -n 3 "$W/init.log")"; fi
else
  echo "  SKIP  10: running as root"
fi

echo ""
echo "Results: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
