#!/usr/bin/env bash
# PostToolUse hook: consume PR review marker after a successful `gh pr create`
#
# Deferred consumption: PreToolUse (pre-pr-gate.sh) validates the PR review
# marker ($STATE_DIR/pr-review-passed.local) against the current base..HEAD diff
# and approves PR creation, but does NOT delete it on the hash-match path.
# This hook runs AFTER `gh pr create` completes and consumes the marker only
# if a PR was actually created.
#
# Why: If consumed in PreToolUse and `gh pr create` then fails (missing
# --body-file, network blip, bad --base, auth expiry), the marker is lost —
# forcing a full 6-agent re-review of unchanged code. This mirrors the
# deferred-consumption pattern already used by post-commit-consume-marker.sh
# for the commit gate.
#
# Success detection (positive-only, biased toward preserving the marker):
#   - require a PR URL in the output (host-agnostic — github.com or GHES)
#   - require NO known failure signature, honored even when exit code is 0
#     (a compound command like `gh pr create --fill || true` exits 0 even when
#     gh failed and only printed the "already exists: <url>" diagnostic, so the
#     exit code alone cannot be trusted — the failure signature still must clear)
#   - require exit code 0 when the harness reports one
# A failed `gh pr create` can still print a URL — notably the "already exists"
# diagnostic echoes the existing PR's URL on its own line — so a URL alone is
# never treated as proof of success. When success is not confirmed the marker
# is preserved, which is the safe direction: the marker is the SHA-256 of the
# reviewed diff and only ever re-authorizes that identical diff, and any new
# commit changes the hash and invalidates it on the next gate check.

set -euo pipefail
# ── Harness-portable root/state resolution ─────────────────────────────
# BUSDRIVER_PLUGIN_ROOT: plugin-root override; falls back to CLAUDE_PLUGIN_ROOT.
# Falls back to relative path from this script's location.
# BUSDRIVER_STATE_DIR: state-dir override, defaults to .claude.
# shellcheck disable=SC2034  # PLUGIN_ROOT used in env-var fallback chains
PLUGIN_ROOT="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}}"
STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
# Constrain to a safe relative name (reject absolute/traversal/unsafe chars) and
# re-export so every gate writes/consumes markers from the same state dir.
case "$STATE_DIR" in ""|/*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
export BUSDRIVER_STATE_DIR="$STATE_DIR"
trap 'exit 0' ERR

HOOK_DATA=$(cat 2>/dev/null || true)
[ -z "$HOOK_DATA" ] && exit 0

# On a payload without these words the wrapper ends before this script starts: change its row
# in lib/sanitized-gate.sh together with this filter. No check above the stdin read runs then.
# Fast pre-filter: skip if the hook data can't contain a Bash gh pr create call
# One single-star glob per word, in any order: linear, where a glob with two stars backtracks
# (26 s on 1 MB of tool output on bash 3.2, #1403). It over-matches; the parser decides.
_pf_all() { local s=$1 p; shift; for p; do case "$s" in *$p*) ;; *) return 1 ;; esac; done; }
# gh pr new is gh's alias of gh pr create (#1544).
_pf_create() { _pf_all "$1" '[Gg][Hh]' pr && case "$1" in *create*|*new*) ;; *) return 1 ;; esac; }
# [Gg][Ii][Tt] / [Gg][Hh]: APFS runs GIT and GH as git and gh; subcommands stay exact (#1284).
case "$HOOK_DATA" in
    # An escape below \u0080 can spell an ASCII letter, quote, backslash or newline, in the
    # tool name too: the parser decides. Escaped non-ASCII text stays on the fast path.
    *\\u00[0-7][0-9A-Fa-f]*) ;;
    *\"Bash\"*)
        _pf_create "$HOOK_DATA" || case "$HOOK_DATA" in
            # A $'…' or $"…" word can spell the command in escapes ($'\x67it' commit): the
            # parser decodes it (#1400).
            *\$[\'\\]*) ;;
            *[\\\']*)
                # The shell joins a word from pieces the parser reads (g''it, "g"it, g\it,
                # a backslash-newline), so match again with quotes, backslashes and
                # escaped newlines removed (#1287): over-match, never under-match. sed,
                # because bash 3.2's ${var//pattern/} takes seconds on a 10 KB payload.
                # A failed sed falls through to the parser.
                if _PF=$(printf '%s' "$HOOK_DATA" | LC_ALL=C sed -e 's/\\\\\\n//g' -e "s/[\\\\\"']//g"); then
                    _pf_create "$_PF" || exit 0
                fi ;;
            *) exit 0 ;;
        esac ;;
    *) exit 0 ;;
esac

# Shared repo-dir resolver — keep marker lookup cwd-anchored, consistent with
# the pre-PR gate, so the toplevel form cd "$(git rev-parse --show-toplevel)"
# consumes its marker in the real repo instead of a junk literal path.
# shellcheck source=lib/resolve-repo-dir.sh disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/resolve-repo-dir.sh"

# Parse command, confirm gh pr create, detect PR-URL success in the output,
# and extract the target directory for worktree-aware marker lookup.
_GATE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
PARSE_RESULT=$(printf '%s' "$HOOK_DATA" | PYTHONPATH="$_GATE_LIB" python3 -S -c "
import sys
# Drop CWD from sys.path (python3 -c prepends it ahead of PYTHONPATH) so a repo-
# controlled gitcmd_detect.py or shadowed stdlib (json.py) cannot run in the gate.
sys.path[:] = [p for p in sys.path if p not in ('', '.')]
try:
    import json, re
    from gitcmd_detect import gh_pr
    d = json.load(sys.stdin)
    tool = d.get('tool_name', d.get('toolName', ''))
    if tool != 'Bash':
        sys.exit(0)
    cwd = d.get('cwd') or ''
    inp = d.get('tool_input', d.get('toolInput', {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    cmd = inp.get('command', '')

    # Extract tool output text. Claude Code sends the Bash result as tool_response
    # {stdout, stderr}; tool_output is the legacy shape (#1608). gh prints the new PR's URL on
    # stdout; a URL on stderr belongs to a diagnostic, so stderr counts only as failure text.
    out = next((d[k] for k in ('tool_response', 'toolResponse', 'tool_output', 'toolOutput')
                if d.get(k) is not None), {})
    if isinstance(out, dict):
        url_text = next((out[k] for k in ('stdout', 'output') if isinstance(out.get(k), str)), '')
        output_text = '\n'.join(out[k] for k in ('stdout', 'output', 'stderr') if isinstance(out.get(k), str))
    elif isinstance(out, str):
        url_text = output_text = out
    else:
        url_text = output_text = ''

    # Confirm a real gh pr create via the shared command-word detector.
    is_pr_create, target_dir, _pr = gh_pr(cmd, 'create')

    if not is_pr_create:
        sys.exit(0)

    # Extract the exit code if the harness provided one (authoritative). It and the
    # interrupted flag may sit in a container other than the one the text came from, so
    # check them all, that one first.
    exit_code = None
    interrupted = False
    for c in (out, d.get('tool_output'), d.get('toolOutput')):
        if isinstance(c, dict) and c.get('interrupted') not in (None, False, 'false'):
            interrupted = True
        if isinstance(c, dict) and exit_code is None:
            exit_code = next((c[k] for k in ('exit_code', 'exitCode', 'returncode', 'returnCode', 'code')
                              if c.get(k) is not None), None)

    # PR URL — host-agnostic (github.com OR GitHub Enterprise / custom hosts),
    # so a successful PR creation on GHES is not misclassified and left
    # unconsumed by a hardcoded github.com match.
    pr_url = r'https?://[^/\s]+/[^/\s]+/[^/\s]+/pull/\d+'
    has_pr_url = bool(re.search(pr_url, url_text))
    # Failure signatures are honored UNCONDITIONALLY — including when exit code
    # is 0 — because a compound command can mask gh's real exit status (e.g.
    # 'gh pr create --fill || true' exits 0 even when gh failed and only printed
    # the 'already exists: <url>' diagnostic). Without this, exit 0 + URL would
    # wrongly consume the marker. PR URLs are cut first: a host, owner or repo
    # named graphql is not a failure.
    failure_sig = bool(re.search(
        r'already exists|could not|failed to|create failed|GraphQL|HTTP [45][0-9][0-9]|must first be pushed|no commits between|^error:|^fatal:',
        re.sub(pr_url, '', output_text), re.IGNORECASE | re.MULTILINE))
    # Exit code, when the harness reports one, must be 0; unknown/unparseable
    # falls back to the URL + failure-signature signals above.
    if exit_code is not None:
        try:
            exit_ok = int(exit_code) == 0
        except (TypeError, ValueError):
            exit_ok = True
    else:
        exit_ok = True
    succeeded = has_pr_url and exit_ok and not failure_sig and not interrupted

    print('yes' if succeeded else 'no')
    print(target_dir)
    print(cwd)
except Exception:
    pass
" 2>/dev/null || true)

PR_CREATED=$(echo "$PARSE_RESULT" | head -1)
TARGET_DIR=$(echo "$PARSE_RESULT" | sed -n '2p')
HOOK_CWD=$(echo "$PARSE_RESULT" | sed -n '3p')

# Only consume if a PR was actually created
[ "$PR_CREATED" != "yes" ] && exit 0

# Resolve to git repo root (cwd-anchored, consistent with the pre-PR gate so the
# toplevel cd "$(git rev-parse --show-toplevel)" form consumes the marker in the
# real repo, not a junk literal path; handles worktrees, subdirs).
REPO_DIR=$(gate_repo_dir_lenient "$TARGET_DIR" "$HOOK_CWD")

# Consume the PR review marker — PR creation confirmed successful.
# Also remove the two diff-bound dual-voice artifacts so a later PR on a changed
# diff cannot be authorized by a leftover PASS (max-age guards them too, but
# eager cleanup keeps the state dir honest). Only runs after `gh pr create`
# succeeded; a failed gh leaves all three in place for a retry.
PR_MARKER="$REPO_DIR/$STATE_DIR/pr-review-passed.local"
[ -f "$PR_MARKER" ] && rm -f "$PR_MARKER"
rm -f "$REPO_DIR/$STATE_DIR/pr-codex-lead.local.json" \
      "$REPO_DIR/$STATE_DIR/pr-backstop-verdict.local.json" 2>/dev/null || true

exit 0
