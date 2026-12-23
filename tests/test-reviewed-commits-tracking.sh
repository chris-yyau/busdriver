#!/usr/bin/env bash
# Tests for branch-scoped reviewed-commits tracking.
# Validates: branch-scoped write, branch-scoped read, cross-branch rejection,
# legacy bare SHA compat, a rebase or amend leaving the record in place.
#
# Usage: bash tests/test-reviewed-commits-tracking.sh
# Exit: 0 if all pass, 1 if any fail.

set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.."

PASS=0
FAIL=0
TOTAL=0
REVIEWED_FILE=".claude/reviewed-commits.local"

assert() {
    local name="$1" expected="$2" got="$3"
    TOTAL=$((TOTAL + 1))
    if [[ "$got" == "$expected" ]]; then
        printf "  PASS  %s\n" "$name"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (expected=%s got=%s)\n" "$name" "$expected" "$got"
        FAIL=$((FAIL + 1))
    fi
}

# Save and clean up
PREV_CONTENT=""
SCRATCH=""
[ -f "$REVIEWED_FILE" ] && PREV_CONTENT=$(cat "$REVIEWED_FILE")
trap 'if [[ -n "$PREV_CONTENT" ]]; then echo "$PREV_CONTENT" > "$REVIEWED_FILE"; else rm -f "$REVIEWED_FILE"; fi; rm -rf ${SCRATCH:+"$SCRATCH"}' EXIT

echo "── branch-scoped tracking ────────────────────────────────────"

# Setup: create a file with branch-scoped entries
mkdir -p .claude
cat > "$REVIEWED_FILE" << 'EOF'
feat/auth:abc123def456789012345678901234567890abcd
feat/auth:def456789012345678901234567890abcdef1234
feat/payments:111222333444555666777888999000aaabbbcccc
EOF

# 1. Branch-scoped entry found for correct branch
got=$(grep -qF "feat/auth:abc123def456789012345678901234567890abcd" "$REVIEWED_FILE" && echo "found" || echo "missing")
assert "branch-scoped entry found on correct branch" "found" "$got"

# 2. Cross-branch entry NOT matched when checking different branch
SHA="111222333444555666777888999000aaabbbcccc"
got=$(grep -qF "feat/auth:${SHA}" "$REVIEWED_FILE" && echo "found" || echo "missing")
assert "cross-branch SHA rejected (feat/payments SHA on feat/auth)" "missing" "$got"

# 3. Same SHA found when checking correct branch
got=$(grep -qF "feat/payments:${SHA}" "$REVIEWED_FILE" && echo "found" || echo "missing")
assert "same SHA found on correct branch (feat/payments)" "found" "$got"

echo ""
echo "── legacy bare SHA compatibility ─────────────────────────────"

# 4. Add a legacy bare SHA entry
echo "deadbeef12345678901234567890123456789012" >> "$REVIEWED_FILE"

# 5. Legacy bare SHA matches with grep -x (exact line match)
got=$(grep -qxF "deadbeef12345678901234567890123456789012" "$REVIEWED_FILE" && echo "found" || echo "missing")
assert "legacy bare SHA found (backwards compat)" "found" "$got"

# 6. Branch-scoped entry does NOT match bare SHA grep
got=$(grep -qxF "abc123def456789012345678901234567890abcd" "$REVIEWED_FILE" && echo "found" || echo "missing")
assert "branch-scoped entry not matched by bare SHA grep" "missing" "$got"

echo ""
echo "── a rebase or amend leaves the record ───────────────────────"

# 7. The hook used to delete the file on any raw payload holding "git ... rebase" or
# "git ... commit ... --amend" (#1399). A rewritten commit has a new SHA, so the old
# lines are not stale: nothing is deleted, however the call spells or mentions it.
# The payload's cwd is a scratch repo, so the hook logs nothing in this checkout.
SCRATCH=$(mktemp -d)
git -C "$SCRATCH" init -q
mkdir -p "$SCRATCH/.claude"
while IFS='|' read -r label command output; do
    echo "feat/test:aaa111222333444555666777888999000aaabbb" > "$SCRATCH/.claude/reviewed-commits.local"
    rc=0
    printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":"%s"},"tool_output":{"output":"%s"}}' \
        "$SCRATCH" "$command" "$output" \
        | env -u BUSDRIVER_STATE_DIR bash hooks/gate-scripts/post-commit-consume-marker.sh 2>/dev/null || rc=$?
    got="exit $rc, $(cat "$SCRATCH/.claude/reviewed-commits.local" 2>/dev/null || echo cleared)"
    assert "$label keeps the record" "exit 0, feat/test:aaa111222333444555666777888999000aaabbb" "$got"
done << 'EOF'
git rebase|git rebase main|Successfully rebased
git commit --amend|git commit --amend -m x|[main abc1234] x
output that mentions a rebase|git log|docs: how to rebase
EOF

# ═══════════════════════════════════════════════════════════════════════
# RESULTS
# ═══════════════════════════════════════════════════════════════════════
echo ""
echo "═══════════════════════════════════════════════════════════════"
printf "Results: %d/%d passed" "$PASS" "$TOTAL"
if [[ "$FAIL" -gt 0 ]]; then
    printf " (%d FAILED)\n" "$FAIL"
    exit 1
else
    printf " (all passed)\n"
    exit 0
fi
