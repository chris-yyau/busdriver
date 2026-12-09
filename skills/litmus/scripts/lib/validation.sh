#!/bin/bash
# Shared validation functions for litmus scripts
# Provides centralized error handling and validation

# Source shared CLI resolution library
_VALIDATION_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
# Constrain to a safe relative name (reject absolute/traversal/unsafe chars).
# This is the canonical definition every litmus/blueprint script inherits when
# it sources validation.sh, so normalizing here protects all consumers against a
# traversal/absolute BUSDRIVER_STATE_DIR reaching their mkdir/path joins.
case "$STATE_DIR" in ""|/*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
_PLUGIN_ROOT="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-$(cd "$_VALIDATION_SCRIPT_DIR/../../../.." && pwd)}}"
# shellcheck source=../../../../scripts/lib/resolve-cli.sh
source "$_PLUGIN_ROOT/scripts/lib/resolve-cli.sh"

# Validate we're in a git repository
validate_git_repo() {
  if ! git rev-parse --git-dir > /dev/null 2>&1; then
    echo "❌ Error: Not a git repository" >&2
    echo "" >&2
    echo "   Expected: A valid git repository" >&2
    echo "   Location: $(pwd)" >&2
    echo "" >&2
    echo "   To initialize a git repository:" >&2
    echo "   1. Run: git init" >&2
    echo "   2. Add files: git add ." >&2
    echo "   3. Create initial commit: git commit -m 'Initial commit'" >&2
    return 1
  fi
  return 0
}

# Validate review CLI is available (replaces validate_codex_installed)
# Outputs the resolved CLI name on success, error message on failure
validate_review_cli() {
  # All locals declared once. Re-declaring `local` for the same name within
  # a function leaks `name=value` to stdout under zsh (silent under bash).
  # See scripts/lib/resolve-cli.sh resolve_role_cli for the same pattern fix.
  local resolved cli_name hint
  resolved=$(resolve_review_cli)

  if [[ "$resolved" == missing:* ]]; then
    cli_name="${resolved#missing:}"
    hint=$(get_cli_install_hint "$cli_name")
    echo "❌ Error: review CLI '$cli_name' not found" >&2
    echo "" >&2
    echo "   BUSDRIVER_REVIEW_CLI is set to '$cli_name' but it is not installed." >&2
    echo "   Install: $hint" >&2
    echo "" >&2
    echo "   Or set BUSDRIVER_REVIEW_CLI=auto to auto-detect, or =builtin for agent review." >&2
    return 1
  fi

  if [[ "$resolved" == unsupported:* ]]; then
    cli_name="${resolved#unsupported:}"
    echo "❌ Error: unsupported review CLI '$cli_name'" >&2
    echo "" >&2
    echo "   Supported values: auto, codex, agy, grok, builtin, none" >&2
    return 1
  fi

  echo "$resolved"
  return 0
}

# Backward compatibility alias
validate_codex_installed() {
  validate_review_cli "$@"
}

# Validate state file exists
validate_state_file() {
  local state_file="${1:-$STATE_DIR/litmus-state.md}"

  if [ ! -f "$state_file" ]; then
    echo "❌ Error: State file not found" >&2
    echo "" >&2
    echo "   Expected: $state_file" >&2
    echo "   Location: $(pwd)" >&2
    echo "" >&2
    echo "   To initialize the review loop:" >&2
    echo "   1. Run: /bin/bash -p scripts/init-review-loop.sh" >&2
    echo "   2. This will create the state file" >&2
    echo "   3. Then run: /bin/bash -p scripts/run-review-loop.sh" >&2
    return 1
  fi
  return 0
}

# Validate JSON is well-formed
validate_json() {
  local json="$1"

  if ! echo "$json" | jq . > /dev/null 2>&1; then
    echo "❌ Error: Invalid JSON output from codex" >&2
    echo "" >&2
    echo "   Expected: Valid JSON with {\"status\": \"PASS\" or \"FAIL\", \"issues\": [...]}" >&2
    echo "   Received: $json" >&2
    echo "" >&2
    echo "   Troubleshooting:" >&2
    echo "   1. Check if output contains non-JSON text" >&2
    echo "   2. Look for markdown code blocks (\`\`\`json)" >&2
    echo "   3. Verify codex is returning properly formatted JSON" >&2
    echo "   4. See references/troubleshooting.md for JSON parsing issues" >&2
    return 1
  fi
  return 0
}

# Validate review JSON conforms to expected schema structure
# Checks required fields and enum values; logs violations but does not block
# (fail-open on schema mismatch to avoid breaking existing CLIs)
validate_review_schema() {
  local json="$1"

  echo "$json" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    errors = []
    if 'status' not in d:
        errors.append('missing status field')
    elif d['status'] not in ('PASS', 'FAIL'):
        errors.append(f'status must be PASS or FAIL, got: {d[\"status\"]}')
    if 'issues' not in d:
        errors.append('missing issues field')
    elif not isinstance(d['issues'], list):
        errors.append('issues must be an array')
    else:
        for i, issue in enumerate(d['issues']):
            if not isinstance(issue, dict):
                errors.append(f'issues[{i}] is not an object')
                continue
            for field in ('file', 'severity', 'category', 'description'):
                if field not in issue:
                    errors.append(f'issues[{i}] missing {field}')
            sev = issue.get('severity', '')
            if sev and sev not in ('high', 'medium', 'low'):
                errors.append(f'issues[{i}] invalid severity: {sev}')
            cat = issue.get('category', '')
            if cat and cat not in ('security', 'bug', 'performance', 'maintainability'):
                errors.append(f'issues[{i}] invalid category: {cat}')
    if errors:
        for e in errors:
            print(f'schema-warn: {e}', file=sys.stderr)
        sys.exit(1)
except Exception as e:
    print(f'schema-warn: validation error: {e}', file=sys.stderr)
    sys.exit(1)
" 2>&1

  local exit_code=$?
  if [ $exit_code -ne 0 ]; then
    echo "   ⚠️  Review output has schema violations (non-blocking)" >&2
    # Log to telemetry for tracking
    mkdir -p "$STATE_DIR"
    printf '{"ts":"%s","event":"schema-violation","cli":"%s"}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${RESOLVED_CLI:-unknown}" \
      >> "$STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
  fi
  # Always return 0 — schema validation is advisory, not blocking
  return 0
}

# Extract YAML value from frontmatter
# Usage: get_yaml_value "key" "file.md"
get_yaml_value() {
  local key="$1"
  local file="$2"

  # Extract value between --- markers
  # This is a simple implementation - for complex YAML, consider using yq
  sed -n '/^---$/,/^---$/p' "$file" | \
    grep "^${key}:" | \
    sed "s/^${key}:[[:space:]]*//" | \
    tr -d '"' | \
    head -1
}

# Update YAML value in frontmatter
# Usage: set_yaml_value "key" "value" "file.md"
set_yaml_value() {
  local key="$1"
  local value="$2"
  local file="$3"

  # Create temp file. mktemp, not a predictable "${file}.tmp": a pre-created symlink there would
  # have the redirect below truncate its target (same fix as write_terminal_status).
  local temp_file
  temp_file=$(mktemp "${file}.XXXXXX") || return 1

  # Extract frontmatter, update value, write back
  # NOTE: Uses ENVIRON instead of -v for 'value' because awk -v interprets
  # C escape sequences (\n, \t, \\). JSON from litmus reviewer often contains
  # literal \n in descriptions, which awk -v converts to real newlines,
  # causing "newline in string" errors and exit code 2.
  _AWK_VALUE="$value" awk -v key="$key" '
    BEGIN { in_fm = 0; updated = 0; value = ENVIRON["_AWK_VALUE"] }
    /^---$/ {
      in_fm++;
      print;
      next
    }
    in_fm == 1 && $0 ~ "^" key ":" {
      print key ": " value;
      updated = 1;
      next
    }
    { print }
    END { if (updated == 0 && in_fm > 0) print key ": " value }
  ' "$file" > "$temp_file" || { rm -f "$temp_file"; return 1; }  # explicit: callers under ! or || run with errexit off

  # Replace original with updated; a failed mv must not leave the uniquely named temp behind
  mv "$temp_file" "$file" || { rm -f "$temp_file"; return 1; }
}

# Check if there are uncommitted changes
has_uncommitted_changes() {
  # Check if there are any staged or unstaged changes
  if ! git diff --quiet HEAD 2>/dev/null; then
    return 0  # Has changes
  fi
  return 1  # No changes
}

# Display helpful error message for no changes
error_no_changes() {
  echo "❌ Error: No uncommitted changes detected" >&2
  echo "" >&2
  echo "   Expected: Staged or unstaged changes in git" >&2
  echo "" >&2
  echo "   To stage changes:" >&2
  echo "   1. View changes: git status" >&2
  echo "   2. Stage all: git add -A" >&2
  echo "   3. Or stage specific files: git add <file>" >&2
  echo "" >&2
  echo "   Current status:" >&2
  git status --short >&2
  return 1
}

# Get normalized project path for changelog storage
# Converts /Volumes/Work/Projects/my-app → Volumes-Work-Projects-my-app
get_normalized_project_path() {
  local project_root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  echo "$project_root" | sed 's|^/||' | tr '/' '-'
}
