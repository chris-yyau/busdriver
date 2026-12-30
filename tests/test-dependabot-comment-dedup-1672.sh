#!/usr/bin/env bash
# tests/test-dependabot-comment-dedup-1672.sh — one manual-review comment per PR (#1672).
#
# The step compared the comment author with "github-actions[bot]", but
# `gh pr view --json comments` returns "github-actions", so it never found its own
# comment and posted again on every push (77 times on #1514).
#
# Runs the step's own text from the workflow with a stub `gh` that applies the step's
# own --jq filter to comments in the shape the real API returns.

set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMPROOT="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
[[ -n "$TMPROOT" && -d "$TMPROOT" ]] || { echo "FAIL: TMPROOT invalid" >&2; exit 1; }
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
STEP="$TMPROOT/step.sh"
awk '/^      - name: Comment — manual review or manual merge required/ { on = 1; next }
     on && /^      - / { exit }
     on && body { sub(/^          /, ""); print }
     on && /^        run: \|$/ { body = 1 }' "$REPO_ROOT/.github/workflows/dependabot-auto-merge.yml" > "$STEP"
grep -q '^gh pr comment ' "$STEP" \
  || { echo "FAIL: the comment step was not found in dependabot-auto-merge.yml"; exit 1; }

mkdir "$TMPROOT/bin"
cat > "$TMPROOT/bin/gh" <<'EOF'
#!/bin/bash
case "$1 $2" in
  "pr view")
    while [ $# -gt 0 ]; do [ "$1" = --jq ] && exec jq -r "$2" "$COMMENTS"; shift; done
    exit 98 ;;
  "pr comment") printf 'posted\n' >> "$POSTED"; exit 0 ;;
esac
exit 99
EOF
chmod +x "$TMPROOT/bin/gh"
# Without the stub the step would post with the developer's real gh.
[[ "$(PATH="$TMPROOT/bin:$PATH" command -v gh)" == "$TMPROOT/bin/gh" ]] \
  || { echo "FAIL: the gh stub is not in place" >&2; exit 1; }

MANUAL='<!-- dependabot-auto-merge: manual-review-required -->'

# row <name> <want: number of comments posted> <author of the earlier comment> <its body>
row() {
  local rc got
  jq -n --arg a "$3" --arg b "$4" '{comments: [{author: {login: $a}, body: $b}]}' > "$TMPROOT/comments.json"
  : > "$TMPROOT/posted"
  PATH="$TMPROOT/bin:$PATH" COMMENTS="$TMPROOT/comments.json" POSTED="$TMPROOT/posted" \
    PR_URL=https://github.com/o/r/pull/1 POLICY_SAFE=false UPDATE_TYPE=version-update:semver-major \
    DEPENDENCY_TYPE=direct:development PACKAGE_ECOSYSTEM=npm DEPENDENCY_NAMES=x \
    /bin/bash -e "$STEP" > "$TMPROOT/out" 2>&1; rc=$?
  got=$(grep -c posted "$TMPROOT/posted")
  if [[ "$rc" -eq 0 && "$got" -eq "$2" ]]; then PASS=$((PASS + 1)); echo "  ok    $1"
  else FAIL=$((FAIL + 1)); echo "  FAIL  $1 (rc=$rc, posted $got, want $2)"; cat "$TMPROOT/out"; fi
}

row "its own earlier comment is found"        0 github-actions "$MANUAL"$'\n\nMajor version bump detected'
row "no earlier marker: it posts"             1 github-actions "another workflow's comment"
row "a person quoting the marker: it posts"   1 someone        "$MANUAL"

echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 && "$PASS" -eq 3 ]]
