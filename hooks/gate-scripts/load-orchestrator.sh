#!/usr/bin/env bash
# SessionStart hook: inject orchestrator skill into Claude's context
# Mirrors the superpowers session-start.sh hookSpecificOutput pattern
# Also: gate dependency health check, memory staleness enforcement, instinct loading

set -euo pipefail

# ── Ensure common tool paths are available (non-login shell fallback) ─────
# Hook commands may run in non-login shells where homebrew/nix paths are absent.
for _dir in /opt/homebrew/bin /usr/local/bin /opt/pkg/env/active/bin; do
    if [ -d "$_dir" ] && [[ ":$PATH:" != *":$_dir:"* ]]; then
        export PATH="$_dir:$PATH"
    fi
done

# ── Skip for internal observer sessions ───────────────────────────────────
# The ECC observer spawns `claude` subprocesses for analysis. Those subprocesses
# trigger SessionStart hooks including this one. Loading the full orchestrator
# context into an observer subprocess is wasteful and can cause the model to
# attempt starting another observer (recursion). observer-loop.sh sets
# CLAUDE_HOMUNCULUS_INTERNAL=1 on that spawn so this guard actually fires.
if [ "${CLAUDE_HOMUNCULUS_INTERNAL:-}" = "1" ]; then
    exit 0
fi

# ── Gate dependency health check ──────────────────────────────────────────
# Gate hooks now fail-CLOSED when python3 is missing (block_emit via printf).
# jq is optional — block_emit falls back to printf when jq is absent.
# This check runs once at session start and warns if deps are absent.
GATE_HEALTH_WARNINGS=""
if ! command -v python3 &>/dev/null; then
    # python3 is missing — this script itself depends on python3 for JSON output,
    # so we must emit the warning as raw hookSpecificOutput JSON using printf.
    # Note: gate hooks fail-CLOSED (block via printf) when python3 is missing,
    # so gates are NOT silently disabled — they block ALL gated actions.
    # shellcheck disable=SC2016 # Intentional: literal \n escape sequences, not shell expansions
    printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"## CRITICAL: python3 not found\\n\\nAll review gates (litmus, blueprint-review, pre-implementation, pre-commit) will BLOCK every gated action because gate hooks fail-CLOSED without python3. Gates cannot parse tool input to determine if the action is actually a commit — so they block everything as a precaution.\\n\\n**Install python3 immediately to restore normal gate operation.** Until then, use `.claude/skip-litmus.local` or `.claude/skip-design-review.local` to bypass individual blocked actions."}}\n'
    exit 0
fi
if ! command -v jq &>/dev/null; then
    GATE_HEALTH_WARNINGS="${GATE_HEALTH_WARNINGS}\n**WARNING: jq not found.** Gate hooks use a printf fallback to emit block decisions — enforcement still works but JSON output may be less robust with special characters. Install jq for reliable gate output.\n\n\`brew install jq\` or \`apt-get install jq\`"
fi
if ! command -v codex &>/dev/null; then
    GATE_HEALTH_WARNINGS="${GATE_HEALTH_WARNINGS}\n**WARNING: codex CLI not found.** Litmus will run in DEGRADED mode (marker-only, no automated review). Install codex CLI for full code review enforcement.\n\n\`npm install -g @openai/codex\`"
fi

# ── Design review state cleanup (F10 fix, updated F11) ────────────────────
# Check for stale design-review-needed.local.md from previous sessions.
# Validates entries (removes resolved ones) but does NOT auto-expire stale state.
# Stale reviews persist until explicitly completed or manually skipped.
DESIGN_CLEANUP_MSG=""
HOOK_LIB_DIR="$(cd "$(dirname "$0")" && pwd)/lib"

# #1681: tell a resumed session that the machine restarted since its last response. Only a
# resumed session's payload has the field, and only from Claude Code 2.1.251 on.
RESTART_MSG=""
HOOK_PAYLOAD=""
# read, not $(cat): with stdin closed, cat gets its own output pipe as stdin and hangs.
[ -t 0 ] || IFS= read -r -d '' HOOK_PAYLOAD || true   # read returns 1 at end of input
case "$HOOK_PAYLOAD" in
    *'"seconds_since_last_response"'*)
        RESTART_MSG=$(printf '%s' "$HOOK_PAYLOAD" | python3 "$HOOK_LIB_DIR/restart_notice.py") \
            || echo "[load-orchestrator] restart_notice.py failed" >&2 ;;
esac
# Task 2 (Step 4): the pending state now lives in the shared git-common-dir, not a
# CWD-relative file. Drop the old `[ -f .claude/design-review-needed.local.md ]`
# pre-check (it missed the shared location) and always run the warn-only cleanup,
# which resolves the marker dir itself.
DESIGN_CLEANUP_MSG=$(python3 "$HOOK_LIB_DIR/design_cleanup.py" 2>/dev/null || true)

# #1147: hide busdriver's state files in this session's repo from `git add`.
# Hygiene only: a missing lib must not abort this hook under `set -e`.
# The contained gates run with a wiped env, so they always write to .claude, and
# some write CWD-relative, so a session started in a subdirectory gets its own rules
# (taken literally: a directory name is not a state dir, so no gate fallback).
_GX_WARN=""
# shellcheck source=lib/exclude-state.sh disable=SC1091
if source "$HOOK_LIB_DIR/exclude-state.sh" && declare -F gate_exclude_state >/dev/null; then
    gate_exclude_state . .claude || true
    # #1158: repos this session never enters. Its report also goes into the context,
    # so Claude knows other repos' state files stay stageable.
    _GX_WARN=$(gate_exclude_state_global 2>&1 >/dev/null) || true
    if [[ -n "$_GX_WARN" ]]; then printf '%s\n' "$_GX_WARN" >&2; fi
    # The helper ignores a state dir that is not dot-named (this can be repo-set).
    if [[ -n "${BUSDRIVER_STATE_DIR:-}" ]]; then
        gate_exclude_state . "$BUSDRIVER_STATE_DIR" || true
    fi
    _GX_PREFIX=$(env -u GIT_DIR -u GIT_COMMON_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE \
        git rev-parse --show-prefix 2>/dev/null) || _GX_PREFIX=""
    if [[ -n "$_GX_PREFIX" ]]; then
        gate_exclude_state . "${_GX_PREFIX}.claude" literal || true
    fi
else
    echo "busdriver: exclude-state.sh unavailable; .local state files here stay stageable (#1147)" >&2
fi

# Resolve orchestrator SKILL.md — prefer plugin location, fall back to legacy
if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && [ -f "${CLAUDE_PLUGIN_ROOT}/skills/orchestrator/SKILL.md" ]; then
    SKILL_FILE="${CLAUDE_PLUGIN_ROOT}/skills/orchestrator/SKILL.md"
elif [ -f "${HOME}/.claude/skills/orchestrator/SKILL.md" ]; then
    SKILL_FILE="${HOME}/.claude/skills/orchestrator/SKILL.md"
else
    SKILL_FILE="${CLAUDE_PLUGIN_ROOT:-${HOME}/.claude}/skills/orchestrator/SKILL.md"
fi

# Prefer the condensed session brief; fall back to the full SKILL.md if it is
# absent (never inject nothing — the pipeline directive is load-bearing).
BRIEF_FILE="${SKILL_FILE%/SKILL.md}/session-brief.md"
[ -f "$BRIEF_FILE" ] && SKILL_FILE="$BRIEF_FILE"

# Read orchestrator content
content=$(cat "$SKILL_FILE" 2>&1 || echo "Error: orchestrator SKILL.md not found at ${SKILL_FILE}")

# #1682: a script an agent wrote to trace hook cost called itself until the machine hung
if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
    content="${content}

## Scripts You Write To Trace, Time Or Load Something
Run them through \`/bin/bash -p \"${CLAUDE_PLUGIN_ROOT}/scripts/bounded-run.sh\" 60 -- <command>\`. It kills the script and its child processes at the time limit (here 60 s) and limits how many processes it can add; its header lists what it does not cover. Run heavy load tests on another machine."
fi

# First, so it is read before anything else
if [ -n "$RESTART_MSG" ]; then
    content="${RESTART_MSG}

${content}"
fi

# Append design review cleanup message if any
if [ -n "$DESIGN_CLEANUP_MSG" ]; then
    content="${content}

<!-- BEGIN DESIGN REVIEW CLEANUP -->
## Design Review State (SessionStart)
${DESIGN_CLEANUP_MSG}
<!-- END DESIGN REVIEW CLEANUP -->"
fi

if [ -n "${_GX_WARN:-}" ]; then
    content="${content}

## Git State Exclusion (SessionStart)
${_GX_WARN}"
fi

# Append gate health warnings if any dependencies are missing
if [ -n "$GATE_HEALTH_WARNINGS" ]; then
    content="${content}

<!-- BEGIN GATE HEALTH CHECK -->
## Gate Health Check (SessionStart)
$(printf '%b' "$GATE_HEALTH_WARNINGS")

**Action required:** Install missing dependencies before proceeding. Without them, review gates provide NO enforcement — commits and implementation bypass all quality checks.
<!-- END GATE HEALTH CHECK -->"
fi

# ── Notes staleness + Instinct loading (parallelized) ─────────────────────
# Run both python3 scripts in parallel to reduce SessionStart latency.
# notes_staleness.py: scans ~/.claude/notes/ for stale last_validated dates.
# load_instincts.py: loads reflection system instincts.
NOTES_TMP=$(mktemp) || NOTES_TMP=""
INSTINCT_TMP=$(mktemp) || INSTINCT_TMP=""
# shellcheck disable=SC2064 # Intentional: expand paths now, not at trap time
trap "rm -f '$NOTES_TMP' '$INSTINCT_TMP'" EXIT

MEMORY_DIR="${HOME}/.claude/notes"
# Portable timeout: macOS lacks GNU timeout; fall back to bare python3
_run_with_timeout() {
    if command -v timeout &>/dev/null; then
        timeout "$@"
    else
        # Drop the timeout arg, run the command directly
        shift
        "$@"
    fi
}

if [ -d "$MEMORY_DIR" ] && [ -n "$NOTES_TMP" ]; then
    MEMORY_DIR_PY="$MEMORY_DIR" _run_with_timeout 5 python3 "$HOOK_LIB_DIR/notes_staleness.py" > "$NOTES_TMP" 2>/dev/null &
    NOTES_PID=$!
else
    NOTES_PID=""
fi

if [ -n "$INSTINCT_TMP" ]; then
    _run_with_timeout 5 python3 "$HOOK_LIB_DIR/load_instincts.py" > "$INSTINCT_TMP" 2>/dev/null &
    INSTINCT_PID=$!
else
    INSTINCT_PID=""
fi

# Wait for background processes — log failures but don't abort (set -e safe)
if [ -n "$NOTES_PID" ]; then
    if ! wait "$NOTES_PID" 2>/dev/null; then
        echo "[load-orchestrator] notes_staleness.py failed or timed out" >&2
    fi
fi
if [ -n "$INSTINCT_PID" ]; then
    if ! wait "$INSTINCT_PID" 2>/dev/null; then
        echo "[load-orchestrator] load_instincts.py failed or timed out" >&2
    fi
fi

staleness_output=""
[ -n "$NOTES_TMP" ] && [ -s "$NOTES_TMP" ] && staleness_output=$(cat "$NOTES_TMP")
instinct_output=""
[ -n "$INSTINCT_TMP" ] && [ -s "$INSTINCT_TMP" ] && instinct_output=$(cat "$INSTINCT_TMP")

if [ -n "$staleness_output" ]; then
    content="${content}

<!-- BEGIN NOTES STALENESS -->
${staleness_output}
<!-- END NOTES STALENESS -->"
fi

if [ -n "$instinct_output" ]; then
    content="${content}

<!-- BEGIN INSTINCTS -->
${instinct_output}
<!-- END INSTINCTS -->"
fi

# Output context injection as JSON — use python3 json.dumps for safe escaping
printf '%s' "$content" | python3 -c "
import sys, json
content = sys.stdin.read()
output = {
    'hookSpecificOutput': {
        'hookEventName': 'SessionStart',
        'additionalContext': content
    }
}
print(json.dumps(output))
"

exit 0
