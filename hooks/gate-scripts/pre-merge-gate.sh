#!/usr/bin/env bash
# PreToolUse hook: gate `gh pr merge` on pr-grind completion
#
# Blocks PR merge until pr-grind has declared the PR clean.
# This ensures reviewer feedback is addressed before merge,
# regardless of which skill the agent loaded.
#
# Fail-CLOSED: errors block merge (user preference: stuck > skipped grind)
# Skip: $STATE_DIR/skip-pr-grind.local — a gitignored, operator-created file.
#       (The env-based SKIP_PR_GRIND escape was removed in issue #325 / ADR 0016:
#       a committed settings.json could inject it, so gate env is now sanitized.)

set -euo pipefail
# ── Harness-portable state resolution ──────────────────────────────────
# BUSDRIVER_STATE_DIR: state-dir override, defaults to .claude.
# Constrain to a safe relative name (reject absolute/traversal/unsafe chars) so
# repo-root joins resolve correctly and the value is safe to embed in messages.
STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
case "$STATE_DIR" in ""|/*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
# Re-export the sanitized value so sourced helpers / subprocesses read the
# constrained STATE_DIR rather than the raw env var.
export BUSDRIVER_STATE_DIR="$STATE_DIR"
trap 'printf "{\"decision\":\"block\",\"reason\":\"Pre-merge gate error — blocking as precaution. If stuck, create %s/skip-pr-grind.local in your terminal.\",\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"Pre-merge gate error — blocking as precaution. If stuck, create %s/skip-pr-grind.local in your terminal.\"}}\n" "${REPO_DIR:+$REPO_DIR/}$STATE_DIR" "${REPO_DIR:+$REPO_DIR/}$STATE_DIR"; exit 0' ERR

# ── Block emission helper ─────────────────────────────────────────────
block_emit() {
    if command -v jq &>/dev/null; then
        jq -n --arg r "$1" '{decision:"block", reason:$r, hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"deny", permissionDecisionReason:$r}}'
    elif command -v python3 &>/dev/null; then
        # python3 is a hard dependency of these gates; json.dumps escapes
        # backslashes, quotes, newlines and control chars that sed alone cannot.
        printf '%s' "$1" | python3 -I -c 'import json,sys; sys.stdout.write((lambda r: json.dumps({"decision":"block","reason":r,"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":r}}))(sys.stdin.read()))'
        printf '\n'
    else
        # Last resort (no jq, no python3 — must still emit a block or the gate
        # fails OPEN). Delete the two JSON-special bytes (" and \\) and turn every
        # control char into a space, so the surviving text needs no escaping at all.
        # Lossy but always valid JSON; this tier only serializes fixed gate
        # messages, which contain neither a quote nor a backslash.
        # Pure bash expansion, no external tool: under set -e a missing tr/sed
        # would abort the gate here with NO output — a silent fail-OPEN.
        local escaped="${1//[\"\\]/}"
        escaped="${escaped//[[:cntrl:]]/ }"
        printf '{"decision":"block","reason":"%s","hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$escaped" "$escaped"
    fi
}

# ── ADR 0024: non-gating missing-Codex advisory ──────────────────────
# Returns the operator-facing warning STRING on stdout when the repo is
# Codex-active-or-force-on AND Codex has not engaged on the PR; empty otherwise.
#
# NEVER propagates a failure to the gate's ERR trap (constraint 1): the entire
# detection runs in an ISOLATED subshell (ERR trap cleared, errexit/pipefail/
# nounset off) whose only stdout is the message, with a hard `|| true` backstop.
# Bounded by ONE outer `timeout` shared across BOTH network sub-checks — active
# detection and the engagement probe (constraint 2); if no bounding tool is
# present at runtime, stays silent (constraint 2 — verify, don't assume). Fails
# toward silence on every error/timeout/ambiguity (constraint 3). Read-only:
# delegates to read-only helpers, posts nothing (constraint 7).
codex_none_warning() {
    local repo_dir="$1" pr="$2" override="${3:-yes}" helper_dir
    # Kill switch: zero network, zero output (constraint 4).
    [ "${PR_GRIND_CODEX_RETRIGGER:-1}" = "0" ] && return 0
    # Repo/host override on the merge command → the origin-derived target may be
    # wrong, so stay silent rather than warn about the wrong repo (constraint 5).
    [ "$override" = "yes" ] && return 0
    case "$pr" in ''|*[!0-9]*) return 0 ;; esac
    # Resolve the TRUSTED plugin scripts dir from the gate's own location
    # ($CLAUDE_PLUGIN_ROOT/scripts), never a repo/worktree copy (constraint 10).
    helper_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/../../scripts" || return 0

    (
        trap - ERR
        set +eo pipefail 2>/dev/null || true
        set +u

        warn_script="$helper_dir/codex-premerge-warn.sh"
        [ -f "$warn_script" ] || exit 0

        # Resolve owner/repo from the BASE repo's origin (constraint 5). Fall to
        # silence if origin can't be confirmed a plain github.com owner/repo
        # (fork checkout, GHE host, > owner/repo) — querying the wrong repo would
        # yield a false none. Same canonicalization as codex-nudge-premerge.sh,
        # PLUS a userinfo strip (`s#^[^/@]*@##`) so credentialed HTTPS origins
        # (token-auth checkouts, e.g. `https://x-access-token:TOKEN@github.com/…`)
        # don't leave the token's `:` mistaken for the git@ scp-style separator —
        # without it, canon starts with the credential prefix instead of
        # `github.com/` and the match below silently exits, suppressing the
        # advisory on common CI/token-auth checkouts (Greptile #461).
        url=$(git -C "$repo_dir" remote get-url origin 2>/dev/null)
        canon=$(printf '%s' "$url" | sed -E 's#^git@#https://#; s#^https?://##; s#^[^/@]*@##; s#:#/#; s#\.git/?$##; s#/+$##')
        case "$canon" in github.com/*/*) : ;; *) exit 0 ;; esac
        case "$canon" in github.com/*/*/*) exit 0 ;; esac
        slug="${canon#github.com/}"
        owner="${slug%%/*}"; name="${slug#*/}"
        [ -n "$owner" ] && [ -n "$name" ] || exit 0
        printf '%s' "$owner$name" | LC_ALL=C grep -q '[^A-Za-z0-9._-]' && exit 0

        # Bounding tool — VERIFY present, do not assume (constraint 2). Homebrew
        # coreutils supplies gtimeout; GNU timeout elsewhere. Absent → silent.
        bound=$(command -v timeout 2>/dev/null || command -v gtimeout 2>/dev/null || true)
        [ -n "$bound" ] || exit 0

        # RESERVE the advisory budget inside the outer hook timeout (constraint 2).
        # The gate already did unbounded work before this point (notably a
        # check-read network call on the marker path), so a fixed budget could
        # still push total wall-time past the outer cap and let the harness kill an
        # AUTHORIZED merge. Instead, cap the advisory to whatever time remains:
        #   remaining = outer_cap - elapsed(SECONDS) - margin(kill-after + emit).
        # If too little remains, skip entirely (silent) — the advisory NEVER
        # extends the gate past the cap. SECONDS is whole-second elapsed since the
        # gate started; coarse but conservative (rounds elapsed down → smaller,
        # safer budget). hooks.json passes CODEX_WARN_OUTER_BUDGET explicitly,
        # co-located with its own "timeout" value on the same command line, so
        # the two numbers can't silently drift apart (CodeRabbit PR #461); the
        # :-20 fallback only covers direct/manual invocation outside the hook.
        outer=${CODEX_WARN_OUTER_BUDGET:-20}
        budget=${CODEX_WARN_BUDGET:-8}
        remaining=$(( outer - SECONDS - 4 ))
        [ "$remaining" -lt "$budget" ] && budget="$remaining"
        [ "$budget" -lt 2 ] && exit 0    # not enough headroom → silent

        # ONE budget over the entire predicate (active detection + probe).
        # --kill-after gives a hard stop; on timeout the child exits nonzero →
        # state stays empty → silent.
        state=$("$bound" -k 2 "$budget" bash "$warn_script" "$owner/$name" "$pr" "$repo_dir" 2>/dev/null | head -n1) || state=""
        [ "$state" = "warn" ] || exit 0

        # shellcheck disable=SC2016  # backticks are LITERAL message text, not a substitution
        printf '⚠️ Codex is ACTIVE on this repo but has not engaged on PR #%s — merging without Codex engagement. To wait for one: post `@codex review` and re-run /pr-grind.' "$pr"
    ) 2>/dev/null || true
}

# ── ADR 0024: single allow epilogue ──────────────────────────────────
# The ONE terminal all three substantive allow sites route through (operator
# skip, pr-grind-clean marker + CI, bootstrap bypass). Emits the non-gating
# missing-Codex advisory as a top-level `systemMessage` — operator-visible and
# carrying NO decision/permissionDecision, so it never gates (constraint 8) —
# then runs the pre-existing approve (bare exit 0). When silent, stdout is empty:
# byte-for-byte identical to the old bare `exit 0` on every allow path. Deny
# paths never reach here, so they never emit the advisory and never run any
# Codex command.
allow_merge() {
    # $1 = reason label (readability/telemetry only; not emitted).
    local _msg=""
    _msg=$(codex_none_warning "${REPO_DIR:-}" "${MERGE_PR_NUM:-}" "${REPO_OVERRIDE:-yes}") || _msg=""
    if [ -n "$_msg" ]; then
        if command -v jq &>/dev/null; then
            jq -n --arg m "$_msg" '{systemMessage:$m}' 2>/dev/null || true
        elif command -v python3 &>/dev/null; then
            { printf '%s' "$_msg" | python3 -I -c 'import json,sys; sys.stdout.write(json.dumps({"systemMessage": sys.stdin.read()}))'; printf '\n'; } 2>/dev/null || true
        fi
        # No lossy last-resort tier: the gate already hard-requires python3, so a
        # jq-and-python3-less host is unreachable. A garbled systemMessage would
        # be worse than none for an advisory — stay silent instead.
    fi
    exit 0
}

# ── #667: audit-record helper (fail-CLOSED) ──────────────────────────
# Records ONE audit line for a merge this gate is about to authorize, and
# BLOCKS if it cannot be durably recorded.
#
# Why fail-closed rather than the old `|| true`: the value of these records is
# that a merged PR carrying NONE of them was merged around the gate (from a
# shell outside the harness, where no PreToolUse hook fires by design). That
# inference is only sound if EVERY allow path is guaranteed to have recorded.
# One swallowed write on any path and an absent record stops meaning anything
# on all of them. Callers pass a pre-formatted JSON object as the only argument.
audit_authorized_merge() {
    local _record="$1" _lib
    _lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
    # Delegate the write to lib/audit_append.py rather than `>>`. A shell
    # redirect follows symlinks at EVERY path component, so a repo-writable
    # bypass-log.jsonl -> /dev/null, or a symlinked $STATE_DIR, makes the
    # write "succeed" while retaining nothing — and a shell `-L` pre-check
    # tests only the FINAL name and leaves a TOCTOU window before the open.
    # The path is attacker-influenced ($STATE_DIR is repo-relative and
    # `.claude/` is only gitignored, so a TRACKED symlink there materializes on
    # checkout). audit_append walks every component with dir_fd + O_NOFOLLOW,
    # takes the lock, and refuses a torn trailing line. It is the same writer
    # the #519 skip-lease path already trusts for this exact log.
    #
    # Imported, not shelled out to: audit_append deliberately exposes NO writing
    # CLI (a generic one would let any caller forge a `skip-review-consumed`
    # line that post-commit-consume-marker.sh reads as proof of a sanctioned
    # bypass). Importing it from the gate's own trusted lib dir adds no such
    # entry point. Same `-S` + sys.path scrub as the merge parser above, because
    # cwd here is the repo.
    if ! (cd "$REPO_DIR" 2>/dev/null && PYTHONPATH="$_lib" python3 -S -c "
import sys
_gatelib = [q for q in sys.path if q.endswith('gate-scripts/lib')]
sys.path[:] = [q for q in sys.path
               if q not in ('', '.') and q not in _gatelib] + _gatelib
from audit_append import append
raise SystemExit(0 if append(sys.argv[1], sys.argv[2]) else 1)
" "$STATE_DIR" "$_record" 2>/dev/null); then
        block_emit "Pre-merge gate: PR #${MERGE_PR_NUM:-<unknown>} passed every check, but the merge-authorization record could not be durably recorded in ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/bypass-log.jsonl. Blocking as precaution: an authorized merge that leaves no record is indistinguishable afterwards from one the gate never saw. The write is refused when any path component is a symlink or not a directory, when the log is not a plain writable file, or when it ends in a torn line. Repair it and retry."
        exit 0
    fi
}

# ── Shared repo-dir resolver ──────────────────────────────────────────
# shellcheck source=lib/resolve-repo-dir.sh disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/resolve-repo-dir.sh"
# shellcheck source=lib/head-commit-checks.sh disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/head-commit-checks.sh"

# ── Required-checks allowlist (with advisory-pattern fallback) ───────
# When the PR base branch's .github/required-checks.lock (read from GitHub by
# _base_lock_fetch, #1210 — not the local checkout's copy) exists and declares
# `required[].name`, only failures of those checks block this gate.
# This is the helmet drift-detector's source-of-truth registry and
# matches what GitHub branch protection actually enforces — advisory
# failures still get surfaced through pr-grind feedback but do not
# block merge. Without this filter the gate was strictly stronger
# than branch protection itself, blocking on checks GitHub would
# happily ignore (e.g. commitlint failures on commits the squash
# would discard).
#
# Fallback (no lock file or empty `required[]`): strip names matching
# ADVISORY_PATTERN, then count FAIL/PENDING on the remainder. This
# preserves pre-fix behavior for repos that haven't adopted the lock.
ADVISORY_PATTERN="CodeScene"

# #1406: the check rows of commit $2, PR $1's head, in REPO_DIR's repository. They are read
# from the commit object (lib/head-commit-checks.sh), not `gh pr checks`, whose rows name no
# commit: a head that moved A->B->A between two reads could have B's results counted for A.
# The PR's head is then read again and must still be $2, so a push during the read is not
# merged on the checks of the commit it replaced. Non-zero when gh fails, the answer does not
# parse (that also needs jq), or the head moved; nothing is printed then.
# shellcheck disable=SC2329  # invoked indirectly, by head_commit_checks.
_gh_in_repo() { (cd "$REPO_DIR" && gh "$@"); }
_head_checks() {
    local rows now
    # shellcheck disable=SC2016  # gh placeholders, not shell
    rows=$(head_commit_checks "$2" _gh_in_repo --paginate -F owner='{owner}' -F name='{repo}') || return 1
    now=$(cd "$REPO_DIR" && gh pr view "$1" --json headRefOid -q .headRefOid 2>/dev/null | tr 'A-F' 'a-f') || return 1
    [[ -n "$now" && "$now" == "$(printf '%s' "$2" | tr 'A-F' 'a-f')" ]] || return 1
    [[ -z "$rows" ]] || printf '%s\n' "$rows"
}

_relevant_check_counts() {
    # filter logic: see scripts/relevant-check-status.sh (single source of truth
    # across this gate, skills/pr-grind/SKILL.md, and agents/pr-grinder.md —
    # issue #154). Reads `gh pr checks`-shaped rows on stdin; the helper emits
    # "<failed> <pending> <mode> <kept>" on line 1 (mode ∈ required|all) and may
    # append the failing rows on lines 2..N — the gate's `read -r FAILED PENDING
    # MODE KEPT <<<"$COUNTS"` consumes only line 1, so the rows are ignored here.
    # Fail-CLOSED: the helper always exits 0 with the conservative blocking line
    # "1 0 all 0" on any internal error; this wrapper adds a second guard.
    local repo_dir="$1" _hd
    _hd=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)
    # #1210: run this plugin's helper, never the checkout's working-tree copy.
    BUSDRIVER_DISABLE_RELEVANT_CHECK_SELF_RESOLVE=1 \
        bash "$_hd/../../scripts/relevant-check-status.sh" "$repo_dir" "$ADVISORY_PATTERN" 2>/dev/null \
        || printf '1 0 all 0\n'
}

# #1210: which checks count comes from the lock on the PR's BASE branch on GitHub,
# i.e. reviewed code, never from the local checkout (an unmerged edit, or another
# branch entirely). _base_oid names that base by its branch and that branch's
# live tip (baseRef; baseRefOid is frozen and misses a lock added to the base
# since). Callers read it BEFORE the checks,
# and _base_lock_fetch confirms it is still the base tip after reading the lock,
# so a PR retargeted, or a base advanced, while the gate collects its checks
# cannot pair those checks with another lock. Either blocks; the merge is retried.
# No second read: it would double the GitHub calls inside the hook's deadline.
_base_oid() {
    local got sha
    # One GraphQL request returns the PR's CURRENT base branch and its live tip
    # together: no window between reading the name and resolving it. The name
    # travels with the tip, so the confirmation after the lock read also catches
    # a retarget to another branch that sits at the same commit.
    # shellcheck disable=SC2016  # $owner etc. are GraphQL variables, not shell
    got=$(cd "$1" && gh api graphql -F owner='{owner}' -F repo='{repo}' -F pr="$2" \
        -f query='query($owner:String!,$repo:String!,$pr:Int!){repository(owner:$owner,name:$repo){pullRequest(number:$pr){baseRef{name target{oid}}}}}' \
        --jq '.data.repository.pullRequest.baseRef | "\(.target.oid) \(.name)"' 2>/dev/null) || return 1
    sha=${got%% *}
    [[ "$sha" =~ ^[0-9a-fA-F]{40}$ && "$got" == "$sha "?* ]] || return 1
    printf '%s\n' "$got"
}

# The lock directory is made by the gate's own shell, not a command substitution,
# so its EXIT trap (set before the directory exists, and the only remover) can
# remove it whichever verdict the hook reaches. A hook killed by a signal is the
# launcher's case, not this gate's (ADR 0050); it may leave a copy of the
# repository's own lock for the OS temp sweep. Sets LOCK_DIR (absolute: a
# relative TMPDIR would name another directory once gh runs from the repo).
# Returns 1 when no directory can be made.
_new_lock_dir() {
    LOCK_DIR=""
    trap 'rm -rf "$LOCK_DIR"' EXIT
    # An explicit template, so every mktemp honours TMPDIR the same way.
    LOCK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pr-grind-lock.XXXXXX" 2>/dev/null) || { LOCK_DIR=""; return 1; }
    case "$LOCK_DIR" in /*) ;; *) LOCK_DIR="$PWD/$LOCK_DIR" ;; esac
    mkdir "$LOCK_DIR/.github" 2>/dev/null
}

# Fills $LOCK_DIR for _relevant_check_counts: the lock at the base commit named in
# $3 (_base_oid's "<commit> <branch>"), or
# nothing when that commit has none (→ `all` mode). A 404 is read as "no lock"
# only after a listing of the same commit succeeds: the contents API also answers
# 404 to a token that cannot read repository contents. Returns 1 when the lock
# cannot be read, or the PR's base (branch or tip) is no longer $3: the caller
# blocks.
_base_lock_fetch() {
    local repo_dir="$1" pr="$2" base="$3" lock="$LOCK_DIR/.github/required-checks.lock" err listing now commit
    commit=${base%% *}   # $3 is _base_oid's "<commit> <branch>"
    [[ "$commit" =~ ^[0-9a-fA-F]{40}$ && -d "$LOCK_DIR/.github" ]] || return 1
    if ! err=$(cd "$repo_dir" && gh api -X GET -H 'Accept: application/vnd.github.raw' \
            "repos/{owner}/{repo}/contents/.github/required-checks.lock" -f "ref=$commit" \
            2>&1 >"$lock"); then
        # gh writes the error body to stdout, so the file must go before "no lock".
        rm -f "$lock" && [[ ! -e "$lock" ]] || return 1
        [[ "$err" == *"HTTP 404"* ]] || return 1
        listing=$(cd "$repo_dir" && gh api -X GET "repos/{owner}/{repo}/contents" -f "ref=$commit" --jq type 2>/dev/null) || return 1
        [[ "$listing" == array ]] || return 1
    fi
    now=$(_base_oid "$repo_dir" "$pr") || return 1
    [[ "$now" == "$base" ]]
}

# ── python3 pre-check ─────────────────────────────────────────────────
if ! command -v python3 &>/dev/null; then
    block_emit "CRITICAL: python3 not found. Pre-merge gate requires python3 for JSON parsing. Install python3 to restore gate enforcement."
    exit 0
fi

# Consume stdin
HOOK_DATA=$(cat 2>/dev/null || true)
[ -z "$HOOK_DATA" ] && exit 0

# On a payload without these words the wrapper ends before this script starts: change its row
# in lib/sanitized-gate.sh together with this filter. No check above the stdin read runs then.
# Fast pre-filter: skip if hook data doesn't look like it could contain gh pr merge
# One single-star glob per word, in any order: linear, where a glob with two stars backtracks
# (26 s on 1 MB of tool output on bash 3.2, #1403). It over-matches; the parser decides.
_pf_all() { local s=$1 p; shift; for p; do case "$s" in *$p*) ;; *) return 1 ;; esac; done; }
# [Gg][Ii][Tt] / [Gg][Hh]: APFS runs GIT and GH as git and gh; subcommands stay exact (#1284).
case "$HOOK_DATA" in
    # An escape below \u0080 can spell an ASCII letter, quote, backslash or newline, in the
    # tool name too: the parser decides. Escaped non-ASCII text stays on the fast path.
    *\\u00[0-7][0-9A-Fa-f]*) ;;
    *\"Bash\"*)
        _pf_all "$HOOK_DATA" '[Gg][Hh]' pr merge || case "$HOOK_DATA" in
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
                    _pf_all "$_PF" '[Gg][Hh]' pr merge || exit 0
                fi ;;
            *) exit 0 ;;
        esac ;;
    *) exit 0 ;;
esac

# Parse tool name and command, verify gh pr merge, extract PR number AND target dir.
# target_dir mirrors pre-pr-gate.sh: parse `cd <dir> && gh pr merge` so the gate
# reads marker files from the user's intended repo, not Claude's CWD.
_GATE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
MERGE_PARSE=$(printf '%s' "$HOOK_DATA" | PYTHONPATH="$_GATE_LIB" python3 -S -c "
import sys
# Drop CWD from sys.path (python3 -c prepends it ahead of PYTHONPATH) + -S skips
# site so a repo-planted sitecustomize.py, a shadowed gitcmd_detect.py, or a
# shadowed stdlib (json.py) cannot run in the gate. Scrub BEFORE any import.
# Also move the PYTHONPATH-injected gate lib to the END so a file named json.py
# beside the detector cannot shadow the stdlib json (sys.path order is otherwise
# interpreter-dependent). The detector is still importable from the tail entry.
_gatelib = [p for p in sys.path if p.endswith('gate-scripts/lib')]
sys.path[:] = [p for p in sys.path
               if p not in ('', '.') and p not in _gatelib] + _gatelib
import os
class _Deadline(BaseException):
    # Not an Exception, so no except-Exception inside the parsers can swallow it (#1513).
    pass
def _expired(*_):
    raise _Deadline
def _disarm():
    # Before any frame is printed, so the deadline cannot cut one short (#1513).
    try:
        import signal
        signal.setitimer(signal.ITIMER_REAL, 0)
    except Exception:
        # A timer that cannot be turned off could still cut the frame: block instead.
        # One os.write: a signal handler runs between calls, never inside one.
        os.write(1, b'error' + bytes([10]))
        os._exit(0)
def _uncaught(kind, *_):
    # An exception that escapes every handler (the deadline inside one) still blocks,
    # and exits 0 so a caller that drops a failed parse still reads the frame.
    os.write(1, (b'slow' if kind is _Deadline else b'error') + bytes([10]))
    os._exit(0)
sys.excepthook = _uncaught
try:
    # A parse still running when the hook times out lets the command through, so stop
    # it well inside the timeout and block instead (#1513). Real commands take under
    # 1.2 s. Inside the try: a timer that cannot be set lands in the blocking branch.
    import signal
    signal.signal(signal.SIGALRM, _expired)
    signal.setitimer(signal.ITIMER_REAL, 4)
    # Imports inside the try: a missing/broken gitcmd_detect must land in the
    # 'error' branch (which BLOCKS) rather than crash to empty output, which the
    # caller's \`[ -z ... ] && exit 0\` would read as 'not a merge' — fail-OPEN.
    import json
    from gitcmd_detect import gh_pr, gh_pr_count, gh_pr_repo_override, gh_pr_auto_merge
    d = json.load(sys.stdin)
    tool = d.get('tool_name', d.get('toolName', ''))
    if tool != 'Bash':
        sys.exit(0)
    cwd = d.get('cwd') or ''
    inp = d.get('tool_input', d.get('toolInput', {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    cmd = inp.get('command', '')
    # Count merges by COMMAND WORD via the shared detector — the same parser the
    # sibling gates and post-merge-confirm-bypass.sh use, so 'what is a merge'
    # cannot drift between the claim and its confirmation. It still sees inside
    # \`bash -c\`, \`sh -c\`, \`eval\`, \`\$(...)\`, backticks and subshells (each is a
    # scanned chunk), so the multi-merge guard keeps its coverage — but prose
    # that merely QUOTES the merge command (an issue comment, a --body, a test
    # fixture's input string) no longer counts as a merge (issue #426).
    merge_count = gh_pr_count(cmd, 'merge')
    _present, target_dir, pr_num, untrusted_cd = gh_pr(cmd, 'merge', with_untrusted_cd=True)
    # ADR 0024 constraint 5: a per-command repo/host override means the merge may
    # target a DIFFERENT repo than the checkout's origin, so the origin-derived
    # missing-Codex advisory would name the wrong repo. Surface its presence so
    # the allow epilogue falls to SILENT (never a wrong-repo warning). Advisory-
    # only — it does NOT gate. gitcmd_detect.gh_pr value-skips -R/--repo, so it is
    # detected here from the raw command (same override set the nudge rejects).
    # Coarse, fail-safe-SILENT override detection (constraint 5). Err toward
    # silence: any repo/host selector suppresses the advisory. First strip the
    # three shell quote/escape chars (chr(34)=doublequote, chr(39)=singlequote,
    # chr(92)=backslash -- referenced by code point so no literal quote/backslash
    # lands in this bash-wrapped python) so quote/backslash-split forms collapse
    # back to a plain -R substring before the test. Then a substring test covers
    # detached (-R other), attached (-Rother), quoted, and long (--repo) forms,
    # AND inline GH_REPO=/GH_HOST= assignments -- all four checked against the
    # NORMALIZED command so a split GH_\REPO= evades none. Over-broad
    # ONLY toward silence (a legit advisory skipped), never toward a wrong-repo
    # warning. Real gh pr merge flags (--squash/--rebase/--admin/
    # --match-head-commit) contain no -R substring. Truly exotic obfuscation
    # (ANSI-C quoting, variable indirection) stays out of scope per ADR 0024 --
    # the advisory is non-gating, so the residual is at worst a misleading warning.
    _cmd_norm = cmd.replace(chr(34), '').replace(chr(39), '').replace(chr(92), '')
    repo_override = 'yes' if ('-R' in _cmd_norm or '--repo' in _cmd_norm
                              or 'GH_REPO=' in _cmd_norm or 'GH_HOST=' in _cmd_norm) else 'no'
    # #505: the same question, but scoped to the MERGE invocation's own argv. The
    # whole-command value above stays as-is for ADR 0024's non-gating advisory; only
    # this narrower one gates, because the coarse test also matches a sibling
    # \`gh -R ... pr view\` in the same call and would block pr-grind's auto-admin
    # merge. (Backticks MUST stay escaped: this block is a double-quoted shell string,
    # so a bare backtick pair is command substitution — an unescaped one here really
    # did run a stray \`gh\` on every merge-gate invocation.)
    merge_repo_override = 'yes' if gh_pr_repo_override(cmd, 'merge') else 'no'
    # Codex (#511): \`--auto\` queues the merge for whenever GitHub's required
    # checks/protections clear instead of merging immediately, so the head-SHA
    # / CI verification this gate performs at hook time can be stale by minutes
    # or hours when GitHub actually merges -- far past the few-second window
    # ADR 0030 Residual risk item 2 accepts. Scoped to the merge invocation's
    # own argv, same reasoning as merge_repo_override above.
    # (Backticks MUST stay escaped here too -- see the note above this block.)
    merge_auto = 'yes' if gh_pr_auto_merge(cmd, 'merge') else 'no'
    _disarm()
    # cubic review (#511): the fields below are emitted one per line and read back
    # by the caller via \`sed -n 'Np'\` — a positional line protocol. pr_num,
    # target_dir, cwd, and untrusted_cd are the only fields whose content is not a
    # fixed literal ('yes'/'no'/an int), so they are the only ones that could
    # smuggle an embedded CR/LF (a CR/LF-bearing target_dir from a crafted \`cd\`
    # argument, an unusual hook-supplied cwd, or a CR/LF-bearing untrusted-cd
    # operand recorded by the loose-cd tracker -- #509) and shift every later
    # line — including merge_repo_override on line 7 and untrusted_cd on line 8,
    # the guards this PR and #509 each added. Reject any embedded CR/LF in those
    # fields by routing into the SAME except-Exception fail-closed branch as a
    # genuine parse error, rather than printing a field that could desynchronize
    # the line protocol. untrusted_cd is validated separately below, in the
    # merge_count>=1 branch, since it is only ever printed there.
    for _f in (pr_num, target_dir, cwd):
        if '\n' in _f or '\r' in _f:
            raise ValueError('embedded CR/LF in emitted hook field')
    # NOTE (#505): an earlier revision also tried to REQUIRE a head-pin flag here,
    # to close the preflight-to-merge window for a hand-typed merge. It was removed.
    # Deciding whether a flag is really on the merge argv means parsing a command
    # this hook never executes, and review found a fresh evasion every round: prose,
    # comments, redirect targets, heredoc delimiters, fd-name redirections, and a SHA
    # supplied by an unrelated assignment while the real operand was a command
    # substitution. That is the documented anti-pattern -- a regex over an un-run
    # command is not a security boundary -- and each patch added complexity to
    # something that could never become one. The window is handled where it can be:
    # pr-grind own merges pass the pin from a template-substituted REVIEWED_HEAD
    # (#427, no parsing), and the marker-vs-live-HEAD check below reads authoritative
    # GitHub state rather than the command string. See ADR 0030 Residual risk.
    if merge_count >= 1:
        # This hook frames its fields as LINES, so a NEWLINE in ANY emitted value
        # shifts every field after it. Directory names may legally contain one on
        # POSIX, so guarding only the cd operand was not enough: 'git -C' on a
        # crafted path forges the WHOLE frame -- a decoy target_dir, an attacker-
        # chosen HOOK_CWD anchor, and a BLANK untrusted_cd that erases this very
        # defense. No emitted field can legitimately contain a CR or LF, so treat
        # one as unparseable and fail CLOSED rather than trying to re-frame.
        # untrusted_cd is populated unconditionally by gh_pr() above but only ever
        # printed here, so it is validated here rather than in the earlier loop
        # (which runs even when merge_count == 0 and nothing is printed).
        if not isinstance(untrusted_cd, str) or '\n' in untrusted_cd or '\r' in untrusted_cd:
            raise ValueError('non-string or embedded CR/LF in untrusted_cd')
        # Use newline separator: target_dir may contain '|' on weird paths
        print('yes' if merge_count == 1 else 'multi')
        print(pr_num)
        print(target_dir)
        print(merge_count)
        print(cwd)
        print(repo_override)
        print(merge_repo_override)
        print(untrusted_cd)
        print(merge_auto)
except _Deadline:
    print('slow')
except Exception:
    _disarm()
    print('error')
    print('')
    print('')
    print('0')
    print('')
    print('yes')
    print('yes')
    print('')
    print('yes')
" 2>/dev/null || true)

IS_GH_PR_MERGE=$(echo "$MERGE_PARSE" | sed -n '1p')
MERGE_PR_NUM=$(echo "$MERGE_PARSE" | sed -n '2p')
TARGET_DIR=$(echo "$MERGE_PARSE" | sed -n '3p')
MERGE_COUNT=$(echo "$MERGE_PARSE" | sed -n '4p')
HOOK_CWD=$(echo "$MERGE_PARSE" | sed -n '5p')
# ADR 0024: 'yes' → suppress the missing-Codex advisory (constraint 5). Defaults
# to 'yes' (silent) on any parse anomaly — fail toward silence.
REPO_OVERRIDE=$(echo "$MERGE_PARSE" | sed -n '6p')
# #505 merge-scoped override (gates); fail-safe 'yes' on any parse anomaly.
MERGE_REPO_OVERRIDE=$(echo "$MERGE_PARSE" | sed -n '7p')
case "$MERGE_REPO_OVERRIDE" in yes|no) ;; *) MERGE_REPO_OVERRIDE=yes ;; esac
case "$REPO_OVERRIDE" in yes|no) ;; *) REPO_OVERRIDE=yes ;; esac
# The cd operand that did NOT '&&'-gate the merge (see gitcmd_detect._untrusted_cd).
UNTRUSTED_CD=$(echo "$MERGE_PARSE" | sed -n '8p')
# Codex (#511): 'yes' -> the merge invocation carries --auto. Fail-safe 'yes'
# (blocks) on any parse anomaly, same posture as MERGE_REPO_OVERRIDE.
MERGE_AUTO_FLAG=$(echo "$MERGE_PARSE" | sed -n '9p')
case "$MERGE_AUTO_FLAG" in yes|no) ;; *) MERGE_AUTO_FLAG=yes ;; esac

[ -z "$IS_GH_PR_MERGE" ] && exit 0

# Multi-merge guard: refuse a Bash call that chains more than one
# 'gh pr merge' invocation. The gate authorizes a single merge per call;
# chained merges defeat per-PR gating, the cross-PR marker mismatch check,
# and the deferred-consumption claim flow (claim is filed for one PR but
# the second merge runs unauthorized). Block at PreToolUse and ask the
# operator to run them one-at-a-time so each goes through its own gate.
if [ "$IS_GH_PR_MERGE" = "multi" ]; then
    block_emit "Pre-merge gate: command chains ${MERGE_COUNT:-multiple} \`gh pr merge\` invocations in one Bash call. Only one merge per call is authorized — chained merges bypass per-PR gating and the deferred-consumption claim flow. Run each merge in its own Bash call so each goes through PreToolUse separately."
    exit 0
fi

if [ "$IS_GH_PR_MERGE" = "slow" ]; then
    block_emit "Pre-merge gate: reading this command took longer than 4 seconds, so the gate stopped before its hook timeout, which would let the command through unchecked (#1513). Run gh pr merge in a shorter command. Blocking as precaution (fail-closed)."
    exit 0
fi

# Fail-closed: parser error after fast pre-filter matched → block as precaution
if [ "$IS_GH_PR_MERGE" = "error" ]; then
    block_emit "Pre-merge gate: failed to parse tool input for command matching gh pr merge pattern. Blocking as precaution (fail-closed). If stuck, create ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/skip-pr-grind.local in your terminal."
    exit 0
fi

[ "$IS_GH_PR_MERGE" != "yes" ] && exit 0

# Resolve REPO_DIR (cwd-anchored; cd target only as a safe refinement).
# Fail-CLOSED on command-substitution targets the gate cannot evaluate.
# NOTE: unlike pre-commit/pre-pr there is no `outside-repo -> approve` escape:
# `gh pr merge` supports `-R owner/repo` and can operate from a non-repo cwd,
# so an unresolved anchor falls through to the existing marker-not-found block
# rather than approving.
gate_resolve_repo_dir "$TARGET_DIR" "$HOOK_CWD" "$UNTRUSTED_CD"
if [ "$GATE_RESOLVE_STATUS" = "block-unresolvable" ]; then
    [ -n "$GATE_RESOLVE_WHY" ] && { block_emit "Pre-merge gate: $GATE_RESOLVE_WHY"; exit 0; }
    block_emit "Pre-merge gate: the command's cd target cannot be resolved statically. Either it uses a substitution or variable (cd \"\$(...)\", cd \$DIR, cd -, a glob), or it is a plain 'cd <dir>' that is NOT '&&'-joined to the gh pr merge and resolves to a DIFFERENT repo than the session cwd -- so the gate cannot tell which repo receives it, and checking the wrong one would let an unreviewed change through. Merge from the repo root, join the cd with '&&' (cd /repo && gh pr merge), or use cd \"\$(git rev-parse --show-toplevel)\" which the gate recognizes. Blocking as precaution (fail-closed)."
    exit 0
fi
REPO_DIR="$GATE_REPO_DIR"

# ── Skip overrides ────────────────────────────────────────────────────
# (env-based SKIP_PR_GRIND removed — issue #325; use the .local skip file. ADR 0016.)

# File-based skip (anti-self-bypass pattern from pre-commit gate)
SKIP_FILE="$REPO_DIR/$STATE_DIR/skip-pr-grind.local"
if [ -f "$SKIP_FILE" ] \
   && ! gate_skip_file_repo_controlled "$REPO_DIR" "$STATE_DIR/skip-pr-grind.local"; then
    if ! _MTIME=$(gate_file_mtime "$SKIP_FILE"); then
        block_emit "BLOCKED: cannot read the modification time of ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/skip-pr-grind.local, so its age cannot be proven. The skip file is NOT honored (fail-closed, #946). Run /pr-grind instead."
        exit 0
    fi
    FILE_AGE=$(( $(date +%s) - _MTIME ))

    # Reject skip files created within last 30 seconds — likely Claude self-bypass
    if [ "$FILE_AGE" -lt 30 ]; then
        rm -f "$SKIP_FILE"
        block_emit "BLOCKED: skip-pr-grind.local was created moments ago (likely self-bypass). Do NOT create ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/skip-pr-grind.local yourself. Run /pr-grind instead. If the user wants to skip, they should create the file manually in their terminal."
        exit 0
    fi

    if [ "$FILE_AGE" -lt 3600 ]; then
        # Deferred consumption: the skip file is NOT deleted here. We write a
        # "pending bypass" claim that the PostToolUse hook
        # (post-merge-confirm-bypass.sh) consumes only after gh pr merge
        # actually succeeds. If the merge fails downstream (e.g. GitHub
        # branch-protection refusal), the skip file remains valid so the
        # operator does not need to re-touch it. This closes the
        # consume-on-gate-pass-but-command-fail gap.
        mkdir -p "$REPO_DIR/$STATE_DIR"
        # Pre-claim telemetry (final consumption logged by PostToolUse hook).
        # Fail-CLOSED (#667). Recorded BEFORE the pending claim is written, so a
        # refused record has nothing to undo: an earlier revision passed the
        # claim path in for rollback, but `rm -f` on a path whose $STATE_DIR
        # component is repo-controlled can unlink through a symlinked parent —
        # the exact traversal the helper otherwise refuses. Ordering removes the
        # unlink instead of trying to make it safe. Cost of this order: if the
        # claim write below then fails, the log carries a `claimed` event for a
        # merge that was blocked. That over-records a visibly blocked attempt,
        # which is the harmless direction; the reverse leaves an unlogged one.
        _NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        audit_authorized_merge \
            "$(printf '{"ts":"%s","event":"skip-pr-grind-claimed","gate":"pre-merge","pr":"%s"}' \
                "$_NOW" "${MERGE_PR_NUM:-unknown}")"
        if ! printf 'skip_mtime=%s\nmerge_pr=%s\nclaimed_at=%s\n' \
            "${_MTIME:-0}" "${MERGE_PR_NUM:-unknown}" "$_NOW" \
            > "$REPO_DIR/$STATE_DIR/.merge-bypass-pending.local" 2>/dev/null; then
            block_emit "Pre-merge gate: failed to write bypass-pending claim to $REPO_DIR/$STATE_DIR/.merge-bypass-pending.local. Cannot proceed safely (PostToolUse hook cannot confirm consumption). Check filesystem permissions."
            exit 0
        fi
        allow_merge "skip-pr-grind"
    else
        rm -f "$SKIP_FILE"
    fi
fi

# ── Cross-repo guard (covers BOTH evidence-based allow paths) ────────
# Every check the allow paths below perform — the marker's head SHA, the head's checks,
# and the bootstrap path's compare read — resolves against REPO_DIR's origin. A
# repo/host selector on the MERGE makes it target a different repo, where "PR #N" is
# an unrelated pull request none of that evidence covers.
#
# Gates on gitcmd_detect.gh_pr_repo_override, not ADR 0024's whole-command substring.
# That function scopes the FLAG form (-R/--repo) to the merge's own argv and the ENV
# form (GH_REPO=/GH_HOST=) to the whole command — a flag cannot reach a sibling, an
# assignment can (it survives quoting, grouping and `bash -c` wrapping). ADR 0024's
# coarse form matches a sibling `gh -R ... pr view` in the same Bash call, which
# blocked pr-grind's OWN auto-admin merge (that block runs the view and the merge in
# one fenced call) — verified in-tree before this was scoped.
#
# Placed ABOVE both branches deliberately: guarding only the marker path would leave
# the bootstrap path able to authorize `gh pr merge N -R other/repo` off this
# checkout's diff and CI. Sibling gates get unified, never special-cased. The operator
# skip path is intentionally NOT covered — it exits earlier and is an explicit human
# bypass, not an evidence-based authorization.
#
# Defense-in-depth, NOT a boundary: a selector built by shell expansion, or an
# exported GH_REPO, is invisible to a hook that never runs the command. Safe here
# because a miss just returns to the PRE-EXISTING behaviour (before #505 this path
# already validated `gh pr checks` against REPO_DIR with no repo guard at all), while
# a hit blocks. See ADR 0030 Residual risk.
if [ "$MERGE_REPO_OVERRIDE" = "yes" ]; then
    block_emit "Pre-merge gate: the merge command carries a repo/host override (-R/--repo/GH_REPO=/GH_HOST=), so PR #${MERGE_PR_NUM:-?} may not be the PR verified in this checkout — the marker, CI results and diff all come from ${REPO_DIR:-this repo}'s origin. Run \`/pr-grind\` in a checkout of the target repo and merge from there, or drop the override. Marker (if any) preserved."
    exit 0
fi

# ── Auto-merge queuing guard (Codex #511) ─────────────────────────────
# `gh pr merge --auto` does not merge immediately — GitHub QUEUES it and
# merges automatically once required checks/protections clear, which can be
# minutes to hours later, not the few-second window ADR 0030 Residual risk
# item 2 accepts ("A push landing between the head-SHA check and GitHub
# processing a hand-typed `gh pr merge`... Scale: the window is the seconds
# between hook and API call"). Both evidence-based allow paths below (marker
# and bootstrap) verify the CURRENT head SHA / CI state at HOOK time; a
# `--auto` queue defers the actual merge past that verification with no
# re-check, so a push landing in the (now unbounded) gap is queued through
# unreviewed. Placed above both branches, same as MERGE_REPO_OVERRIDE above —
# unify sibling gates, don't special-case one allow path.
#
# This is NOT the reverted "require --match-head-commit on the merge argv"
# fight: that required PROVING a flag's presence, so a parser miss failed
# OPEN (an unpinned merge looked identical to a compliant one). This detects
# --auto's PRESENCE and blocks, so a parser miss fails safe — the merge just
# proceeds exactly as it would have before this guard existed, never worse.
# The operator re-runs a normal (non-queued) `gh pr merge` once checks are
# green, which they already must be for either allow path to authorize.
if [ "$MERGE_AUTO_FLAG" = "yes" ]; then
    block_emit "Pre-merge gate: \`gh pr merge --auto\` queues the merge for whenever GitHub's required checks/protections clear rather than merging immediately, so the head-SHA / CI verification this gate performs right now can be minutes or hours stale by the time GitHub actually merges — a push landing in that window would be queued through unreviewed. Re-run \`gh pr merge ${MERGE_PR_NUM:-<PR_NUMBER>}\` (with --squash/--rebase/--admin as appropriate) WITHOUT --auto once checks are green. Marker (if any) preserved."
    exit 0
fi

# ── Check for pr-grind-clean marker ──────────────────────────────────
# pr-grind writes $STATE_DIR/pr-grind-clean.local when it declares a PR clean.
# Marker expires after 2 hours (stale marker from a different PR session).
MARKER_FILE="$REPO_DIR/$STATE_DIR/pr-grind-clean.local"
# #1167: the marker is honoured only as a regular file the repository does not carry. A symlink
# is refused rather than followed (design-clear.sh will not unlink one either, so a refusal
# could otherwise leave it armed), and a marker the repo itself carries in its index or HEAD
# is refused like the skip file above: a checkout must not be able to supply it.
if [ -L "$MARKER_FILE" ]; then
    block_emit "Pre-merge gate: ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/pr-grind-clean.local is a symlink, which the gate does not honour. Inspect it and remove it in your terminal (design-clear.sh refuses to unlink a symlink), then run \`/pr-grind ${MERGE_PR_NUM:-<PR_NUMBER>}\`."
    exit 0
fi
if [ -f "$MARKER_FILE" ]; then
    # #1167: type, age and contents come from ONE open of the marker — no symlink on any
    # component, relative to the descriptor-contained state dir — so the file whose age and
    # type were checked is the file whose PR and SHA are read. Line 1 is the mtime.
    _MREAD=$(cd "$REPO_DIR" 2>/dev/null && STATE="$STATE_DIR" LIB="$_GATE_LIB" python3 -I -c '
import os, stat, sys
sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["LIB"])
import audit_append
dfd = audit_append.open_state_dir(os.environ["STATE"])
if dfd is None:
    sys.exit(3)
try:
    fd = os.open("pr-grind-clean.local", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
except OSError:
    sys.exit(3)
st = os.fstat(fd)
if not stat.S_ISREG(st.st_mode):
    sys.exit(3)
sys.stdout.write("%d\n" % int(st.st_mtime))
data = b""
while len(data) <= 4096:            # a marker is one short line; more than 4096 bytes is not one
    chunk = os.read(fd, 4097 - len(data))
    if not chunk:
        break
    data += chunk
if len(data) > 4096:
    sys.exit(3)
sys.stdout.write(data.decode("utf-8", "replace"))
' 2>/dev/null) || {
        block_emit "Pre-merge gate: ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/pr-grind-clean.local could not be read as a regular file without following a symlink. Run \`/pr-grind ${MERGE_PR_NUM:-<PR_NUMBER>}\` before merging."
        exit 0
    }
    # Provenance AFTER the read, so a tracked marker a checkout restores mid-check is still seen.
    # A concurrent local process switching branch between the read and this check is out of scope
    # (operator decision 2026-11-29, single-operator repo; design doc Residuals): it already holds
    # the checkout, so it does not need the race.
    # Only exit 1 proves untracked; anything else (0 tracked, 127 a missing helper) blocks.
    _prc=0; gate_skip_file_repo_controlled "$REPO_DIR" "$STATE_DIR/pr-grind-clean.local" || _prc=$?
    if [ "$_prc" -gt 1 ]; then
        block_emit "Pre-merge gate: the provenance check for ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/pr-grind-clean.local could not run (status $_prc), so the marker cannot be honoured. Leave the marker; reinstall or repair the busdriver plugin (hooks/gate-scripts/lib/resolve-repo-dir.sh), then retry the merge."
        exit 0
    fi
    if [ "$_prc" -ne 1 ]; then
        block_emit "Pre-merge gate: ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/pr-grind-clean.local is tracked by the repository (in its index or HEAD), or its state dir holds a submodule, or git could not read the index or HEAD, so it cannot prove that pr-grind ran here (fail-closed, as for skip-pr-grind.local). Remove it from the repository AND from disk, then commit (git rm -f; if only HEAD still has it, rm the file and commit the staged deletion): untracking it leaves a copy this gate would honour, move the submodule out of $STATE_DIR, or repair the repository, then run \`/pr-grind ${MERGE_PR_NUM:-<PR_NUMBER>}\`."
        exit 0
    fi
    MARKER_AGE=99999
    _MTIME=$(printf '%s\n' "$_MREAD" | head -n 1)
    case "$_MTIME" in ''|*[!0-9]*) _MTIME="" ;; esac
    [ -n "$_MTIME" ] && MARKER_AGE=$(( $(date +%s) - _MTIME ))

    if [ "$MARKER_AGE" -lt 7200 ]; then
        # Marker is fresh — pr-grind completed recently.
        # But verify CI checks actually passed (don't trust marker alone).
        #
        # Marker contract: `<PR_NUMBER> <HEAD_FULL_SHA>` on line 1. The SHA field
        # is what makes the marker an assertion about a SPECIFIC COMMIT rather
        # than about a PR number for the next 2 hours. Do NOT collapse this back
        # to `tr -d '[:space:]'` over the whole file: that concatenated the two
        # fields into one non-digit blob.
        MARKER_RAW=$(printf '%s\n' "$_MREAD" | sed 1d | tr -d '\r')
        PR_NUM=$(printf '%s\n' "$MARKER_RAW" | awk 'NR==1{print $1}')
        MARKER_SHA=$(printf '%s\n' "$MARKER_RAW" | awk 'NR==1{print $2}')
        case "$PR_NUM" in
            ''|*[!0-9]*)
                rm -f "$MARKER_FILE"
                block_emit "Pre-merge gate: pr-grind marker is empty or corrupt. Run \`/pr-grind\` again before merging."
                exit 0
                ;;
        esac
        # Marker is per-PR (pr-grind writes PR_NUM to the marker on clean
        # convergence). Refuse to authorize merging PR X based on a marker
        # written for PR Y — that allows a fresh-but-unrelated grind on one PR
        # to unlock the merge of any other open PR. Treat the mismatch as
        # stale-for-this-merge: delete and require a fresh grind for the
        # actual PR being merged.
        if [ -z "${MERGE_PR_NUM:-}" ]; then
            # Auto-detect merge (no explicit PR number): cannot confirm the
            # marker authorizes THIS PR. Fail-closed — require the operator
            # to supply an explicit PR number so the per-PR check can run.
            # Preserve the marker so the operator can retry with explicit PR
            # number without needing a fresh grind.
            block_emit "Pre-merge gate: pr-grind-clean marker is for PR #$PR_NUM but the merge command did not include an explicit PR number. Supply the PR number explicitly (e.g. \`gh pr merge $PR_NUM --squash\`) so the per-PR marker check can authorize this merge."
            exit 0
        fi
        if [ "$PR_NUM" != "$MERGE_PR_NUM" ]; then
            rm -f "$MARKER_FILE"
            block_emit "Pre-merge gate: pr-grind-clean marker is for PR #$PR_NUM but the merge targets PR #$MERGE_PR_NUM. Marker removed (per-PR, cannot cross-authorize). Run \`/pr-grind\` for PR #$MERGE_PR_NUM before merging."
            exit 0
        fi
        # ── Marker must authorize the COMMIT being merged, not just the PR ──
        # The marker is per-PR AND fresh-for-2-hours, but until #505 it carried no
        # commit identity. A push landing AFTER pr-grind converged left the marker
        # valid, so `gh pr merge <same-PR>` merged a HEAD no reviewer had cleared.
        # Observed (chrisyau.me#181): grind converged on 866eb7d4 → operator pushed
        # 10090de5 at 09:11:56Z → Codex posted 3 P2s at 09:17:21Z and Greptile 2 P1s
        # at 09:21:10Z on that new HEAD → merged 09:56:27Z with all five unresolved.
        # The wrap-up's "all threads on the prior HEAD resolved" was true of the SHA
        # the grind actually validated, which is precisely the bug: the ack ledger
        # (scripts/ack-ledger.sh Tier A returns `stale` on unresolved non-outdated
        # threads) had never seen the merged commit at all.
        #
        # Fail-CLOSED throughout: a marker with no/!40-hex SHA (pre-#505 writer), a
        # missing `gh`, or an unresolvable head OID all BLOCK. Unresolvable commit
        # identity is the failure case, not the happy path.
        case "$MARKER_SHA" in
            *[!0-9a-fA-F]*|'')
                rm -f "$MARKER_FILE"
                block_emit "Pre-merge gate: pr-grind-clean marker carries no valid head SHA (it must be \`<PR_NUMBER> <HEAD_SHA>\`). Marker removed — it cannot prove which commit was reviewed. Run \`/pr-grind $MERGE_PR_NUM\` before merging."
                exit 0
                ;;
        esac
        if [ "${#MARKER_SHA}" -ne 40 ]; then
            rm -f "$MARKER_FILE"
            block_emit "Pre-merge gate: pr-grind-clean marker head SHA is not a full 40-char OID (got '${MARKER_SHA}'). Marker removed. Run \`/pr-grind $MERGE_PR_NUM\` before merging."
            exit 0
        fi
        if ! command -v gh &>/dev/null; then
            block_emit "Pre-merge gate: \`gh\` is unavailable, so the pr-grind marker's head SHA cannot be checked against PR #$PR_NUM's current HEAD. Blocking as precaution (fail-closed)."
            exit 0
        fi
        # `|| LIVE_HEAD_OID=""` is load-bearing under `set -euo pipefail`: without it a
        # failing gh (auth/network/unknown PR) makes the assignment non-zero and fires
        # the ERR trap, emitting the GENERIC gate-error block instead of the tailored
        # "unable to resolve ... Marker preserved" message below — i.e. the branch this
        # diff adds would be unreachable for the most common real failure.
        LIVE_HEAD_OID=$(cd "$REPO_DIR" && gh pr view "$PR_NUM" --json headRefOid -q .headRefOid 2>/dev/null | tr -d '[:space:]') || LIVE_HEAD_OID=""
        # Require a FULL 40-char hex OID, not merely "hex or empty". A truncated but
        # all-hex value (partial read, an abbreviated id) would otherwise pass this
        # check and then be compared as authoritative below, deleting a perfectly
        # valid marker on a bogus "HEAD moved". Anything short of a full OID is a
        # VERIFICATION failure — which preserves the marker — not a staleness verdict.
        LIVE_OID_OK=1
        [ "${#LIVE_HEAD_OID}" -eq 40 ] || LIVE_OID_OK=0
        case "$LIVE_HEAD_OID" in *[!0-9a-fA-F]*|'') LIVE_OID_OK=0 ;; esac
        if [ "$LIVE_OID_OK" -eq 0 ]; then
            block_emit "Pre-merge gate: unable to resolve PR #$PR_NUM's current head SHA as a full 40-char OID (\`gh pr view --json headRefOid\` returned '${LIVE_HEAD_OID:-<empty>}'). Resolve GitHub CLI/auth/network issues and retry. Marker preserved."
            exit 0
        fi
        # Both sides are validated as case-INsensitive hex, so compare case-insensitively
        # too: an uppercase marker would otherwise read as "HEAD moved" and delete a
        # valid marker for a commit that never changed.
        MARKER_SHA=$(printf '%s' "$MARKER_SHA" | tr 'A-F' 'a-f')
        LIVE_HEAD_OID=$(printf '%s' "$LIVE_HEAD_OID" | tr 'A-F' 'a-f')
        # SCOPE (ADR 0030, Residual risk item 2 — accepted, do not "fix" here): this
        # is a PreToolUse hook, so the comparison is a PREFLIGHT. It cannot pin a
        # hand-typed merge, and a push landing between here and GitHub processing the
        # merge is still possible. pr-grind's OWN merges are unaffected — they carry
        # --match-head-commit "$REVIEWED_HEAD" (#427) by template substitution, so
        # GitHub itself refuses a moved head. REQUIRING that flag on arbitrary
        # operator commands was implemented and REVERTED: it means parsing a command
        # this hook never executes, and review defeated every version of that parse.
        # Closing this window belongs SERVER-side (branch protection), not here.
        # Scale: seconds, against the ~45 min the unpinned 2-hour marker allowed.
        if [ "$LIVE_HEAD_OID" != "$MARKER_SHA" ]; then
            rm -f "$MARKER_FILE"
            block_emit "Pre-merge gate: PR #$PR_NUM HEAD moved since pr-grind declared it clean — marker cleared ${MARKER_SHA:0:9}, current HEAD is ${LIVE_HEAD_OID:0:9}. The new commit has not been through the reviewer-ack ledger, and bots may have posted findings on it that no round ever triaged. Marker removed. Run \`/pr-grind $MERGE_PR_NUM\` on the current HEAD before merging."
            exit 0
        fi
        # The comparison above is a PREFLIGHT: this hook fires before the command
        # runs, so a push landing between here and GitHub processing the merge is
        # still possible. Requiring the merge itself to carry --match-head-commit was
        # tried and REVERTED (see the NOTE in the parse block above and ADR 0030):
        # proving a flag is on the merge argv means parsing a command this hook never
        # executes. pr-grind's own merges pin via a template-substituted REVIEWED_HEAD
        # (#427), and closing the window for hand-typed merges belongs server-side.
        if command -v gh &>/dev/null; then
            BASE_OID=$(_base_oid "$REPO_DIR" "$PR_NUM") || BASE_OID=""
            if [[ -z "$BASE_OID" ]]; then
                block_emit "Pre-merge gate: unable to read the tip of PR #$PR_NUM's base branch on GitHub, so which checks are required cannot be taken from reviewed code (#1210). Resolve GitHub CLI/auth/network issues and retry. Marker preserved."
                exit 0
            fi
            # The checks of the marker's commit, which the comparison above found to be
            # the PR's head and which must still be its head after they are read (#1406).
            # That read parses with jq, which main's gate did not need: name it when absent.
            if ! command -v jq &>/dev/null; then
                block_emit "Pre-merge gate: jq is not installed, and the CI checks of PR #$PR_NUM's head commit are read with it (#1406). Install jq (\`brew install jq\` or \`apt-get install jq\`) and retry. Marker preserved."
                exit 0
            fi
            if ! CHECKS_OUTPUT=$(_head_checks "$PR_NUM" "$MARKER_SHA" 2>/dev/null); then
                block_emit "Pre-merge gate: unable to read the CI checks of PR #$PR_NUM's head commit ${MARKER_SHA:0:9}, or the head moved while they were read (\`gh api graphql\` failed, its answer did not parse, or \`gh pr view\` no longer names that commit; the read also needs \`jq\`). Resolve GitHub CLI/auth/network issues and retry; if the head moved, run \`/pr-grind $MERGE_PR_NUM\` on it first. Marker preserved."
                exit 0
            fi
            if ! _new_lock_dir; then
                block_emit "Pre-merge gate: could not create a temporary directory under ${TMPDIR:-/tmp} to hold PR #$PR_NUM's base lock (#1210). Fix TMPDIR (it must name a writable directory) and retry. Marker preserved."
                exit 0
            fi
            if ! _base_lock_fetch "$REPO_DIR" "$PR_NUM" "$BASE_OID"; then
                block_emit "Pre-merge gate: unable to read .github/required-checks.lock from PR #$PR_NUM's base commit on GitHub, or the base changed while the checks were read, so which checks are required cannot be taken from reviewed code (#1210). Resolve GitHub CLI/auth/network issues and retry. Marker preserved."
                exit 0
            fi
            COUNTS=$(printf '%s\n' "$CHECKS_OUTPUT" | _relevant_check_counts "$LOCK_DIR")
            read -r FAILED PENDING MODE KEPT <<<"$COUNTS"
            # Fail-CLOSED: an empty/malformed helper output (python crash,
            # missing fields) would leave MODE unset and let `${FAILED:-0}`
            # default to 0 → gate passes silently. Block instead.
            if [[ -z "${MODE:-}" || -z "${FAILED:-}" || -z "${PENDING:-}" || -z "${KEPT:-}" ]]; then
                block_emit "Pre-merge gate: CI-check parser produced unexpected output (got '$COUNTS'). Blocking as precaution (fail-closed)."
                exit 0
            fi
            if [[ "$MODE" = "required" ]]; then
                CHECK_DESC="required CI checks (per .github/required-checks.lock)"
            else
                CHECK_DESC="CI checks"
            fi
            # Mirror the bootstrap-path KEPT > 0 guard for ALL modes. "0 FAILED
            # + 0 PENDING" alone is insufficient evidence — in required mode the
            # lock could list checks that never ran (cancelled/skipped), in
            # fallback mode every line could be filtered as advisory leaving no
            # real signal. Either way, "no failures because nothing relevant
            # appeared" is a fail-open we explicitly close here.
            if [[ "${KEPT:-0}" -eq 0 ]]; then
                block_emit "Pre-merge gate: pr-grind marker exists but 0 relevant $CHECK_DESC appeared among the head commit's checks — they may have been cancelled, skipped, or never triggered. Blocking as precaution (fail-closed)."
                exit 0
            fi
            if [[ "${FAILED:-0}" -gt 0 ]]; then
                block_emit "Pre-merge gate: pr-grind marker exists but $FAILED $CHECK_DESC are FAILING. Fix failures before merging. Run \`/pr-grind\` to resume."
                exit 0
            fi
            if [[ "${PENDING:-0}" -gt 0 ]]; then
                block_emit "Pre-merge gate: pr-grind marker exists but $PENDING $CHECK_DESC still PENDING. Wait for all checks to complete before merging."
                exit 0
            fi
        fi
        # ── #667: post-hoc record of a GATED merge ───────────────────
        # The skip path and the bootstrap path already log to bypass-log.jsonl;
        # this — the NORMAL path, and the one nearly every merge takes — did
        # not, so a gated merge and a merge the gate never saw were equally
        # traceless afterwards. Now every merge the gate authorizes leaves a
        # record, which is what makes the ABSENCE of one meaningful.
        # DETECTION, not prevention: a merge run from a shell outside the
        # harness fires no PreToolUse hook by design and cannot be observed
        # here. Attempt-time, like both siblings: it records that the gate
        # authorized the merge, not that GitHub completed it.
        #
        _NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        audit_authorized_merge \
            "$(printf '{"ts":"%s","event":"pr-grind-clean-merge","gate":"pre-merge","pr":"%s","head":"%s"}' \
                "$_NOW" "${MERGE_PR_NUM:-unknown}" "$MARKER_SHA")"
        allow_merge "pr-grind-clean+ci"
    else
        # Stale marker — remove and require fresh grind
        rm -f "$MARKER_FILE"
    fi
fi

# ── Bootstrap detection: PR modifies gate infrastructure ─────────────
# When a PR modifies gate scripts or hook configs, the locally cached (old)
# gate code runs and blocks the merge of its own fix — a deadlock. CI checks
# run the NEW code from the PR branch, so they are the right authority for
# gate-modifying PRs. If CI all passes, allow the merge with telemetry.
if [ -n "$MERGE_PR_NUM" ] && command -v gh &>/dev/null; then
    # Scope the bootstrap bypass to the busdriver plugin repo itself. A gate-
    # modifying PR is only meaningful here; any OTHER repo that happens to have
    # hooks/gate-scripts/ or hooks/hooks.json paths must NOT inherit this
    # pr-grind bypass. Fail CLOSED — if the busdriver plugin manifest can't be
    # confirmed at $REPO_DIR, fall through to the normal block below.
    IS_BUSDRIVER_REPO=false
    if [[ -f "$REPO_DIR/.claude-plugin/plugin.json" ]] && \
       grep -q '"name"[[:space:]]*:[[:space:]]*"busdriver"' "$REPO_DIR/.claude-plugin/plugin.json" 2>/dev/null; then
        IS_BUSDRIVER_REPO=true
    fi
    # #1210: read the base BEFORE the diff that decides eligibility, so the
    # confirmation after the lock read also covers a retarget during the diff.
    # Only here, where the exception can apply: other repos never use it.
    BASE_OID=""
    HEAD_OID=""
    if [[ "$IS_BUSDRIVER_REPO" == true ]]; then
        BASE_OID=$(_base_oid "$REPO_DIR" "$MERGE_PR_NUM") || BASE_OID=""
        # #1406: the head commit whose own changes (the compare below) and own checks
        # decide the exception; _head_checks confirms it is still the head after them.
        HEAD_OID=$(cd "$REPO_DIR" && gh pr view "$MERGE_PR_NUM" --json headRefOid -q .headRefOid 2>/dev/null) || HEAD_OID=""
    fi
    # #1406: the files the head commit itself changes against the base tip, so the
    # gate-file test, the checks and _head_checks' head re-read all concern one commit
    # (`gh pr diff` is PR-relative and cannot be pinned). Without both OIDs nothing is
    # read and the exception cannot apply. A list cut at GitHub's 300-file cap can only
    # miss a gate file, which blocks. jq counts whole filenames, so a name holding a
    # newline cannot pass for a gate file. A read that fails blocks here, by name.
    GATE_FILES_CHANGED=0
    if [[ "$IS_BUSDRIVER_REPO" == true ]]; then
        # _base_oid answers "<tip> <branch>" with a checked 40-hex tip.
        if ! { [[ -n "$BASE_OID" && "$HEAD_OID" =~ ^[0-9a-fA-F]{40}$ ]] \
            && GATE_FILES_CHANGED=$(cd "$REPO_DIR" && gh api "repos/{owner}/{repo}/compare/${BASE_OID%% *}...$HEAD_OID" \
                --jq 'if (.files | type) != "array" or any(.files[]; (.filename | type) != "string" or .filename == "") then error("no file list") else [.files[].filename | select(startswith("hooks/gate-scripts/") or . == "hooks/hooks.json")] | length end' 2>/dev/null) \
            && [[ "$GATE_FILES_CHANGED" =~ ^[0-9]+$ ]]; }; then
            block_emit "Pre-merge gate: pr-grind has not declared PR #$MERGE_PR_NUM clean, and its base tip, head commit or the files that commit changes could not be read from GitHub, so whether it may use the gate-file bootstrap exception cannot be decided (#1210, #1406). Resolve GitHub CLI/auth/network issues and retry, or run \`/pr-grind $MERGE_PR_NUM\` first."
            exit 0
        fi
    fi
    if [[ "$GATE_FILES_CHANGED" -gt 0 ]] && [[ "$IS_BUSDRIVER_REPO" == true ]]; then
        # #1406: the checks of the head read above, by that commit; the read needs jq.
        if ! command -v jq &>/dev/null; then
            block_emit "Pre-merge gate: PR #$MERGE_PR_NUM changes gate files, but jq is not installed, and the CI checks of its head commit are read with it (#1406). Install jq (\`brew install jq\` or \`apt-get install jq\`) and retry."
            exit 0
        fi
        CHECKS_OK=0
        if [[ "$HEAD_OID" =~ ^[0-9a-fA-F]{40}$ ]] && CHECKS_OUTPUT=$(_head_checks "$MERGE_PR_NUM" "$HEAD_OID" 2>/dev/null); then
            CHECKS_OK=1
        fi
        if [ "$CHECKS_OK" -ne 1 ]; then
            block_emit "Pre-merge gate: PR #$MERGE_PR_NUM changes gate files, but the CI checks of its head commit ${HEAD_OID:0:9} could not be read, or the head moved while they were read (#1406). Resolve GitHub CLI/auth/network issues and retry; if the head moved, run \`/pr-grind $MERGE_PR_NUM\` on it first."
            exit 0
        elif ! _new_lock_dir; then
            block_emit "Pre-merge gate: PR #$MERGE_PR_NUM changes gate files, but no temporary directory could be created under ${TMPDIR:-/tmp} to hold its base lock (#1210). Fix TMPDIR (it must name a writable directory) and retry."
            exit 0
        elif ! _base_lock_fetch "$REPO_DIR" "$MERGE_PR_NUM" "$BASE_OID"; then
            block_emit "Pre-merge gate: PR #$MERGE_PR_NUM changes gate files, but .github/required-checks.lock could not be read from its base branch on GitHub (or the base changed while the checks were read), so which checks are required cannot be taken from reviewed code (#1210). Resolve GitHub CLI/auth/network access (the token must be able to read repository contents) and retry."
            exit 0
        else
            COUNTS=$(printf '%s\n' "$CHECKS_OUTPUT" | _relevant_check_counts "$LOCK_DIR")
            read -r FAILED PENDING MODE KEPT <<<"$COUNTS"
            # Fail-CLOSED on empty/malformed helper output (see comment at
            # the marker-path site). Bootstrap path additionally requires
            # KEPT > 0 — "no failures, no pendings" is necessary but not
            # sufficient. Without positive evidence that any relevant check
            # actually ran, a PR with zero CI could silently bootstrap-merge
            # gate-script changes through this branch.
            if [ -z "${MODE:-}" ] || [ -z "${FAILED:-}" ] || [ -z "${PENDING:-}" ] || [ -z "${KEPT:-}" ]; then
                : # fall through to the BLOCK below
            elif [[ "${FAILED:-0}" -eq 0 && "${PENDING:-0}" -eq 0 && "${KEPT:-0}" -gt 0 ]]; then
                mkdir -p "$REPO_DIR/$STATE_DIR"
                _NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
                audit_authorized_merge \
                    "$(printf '{"ts":"%s","event":"bootstrap-merge","gate":"pre-merge","pr":"%s","gate_files":%s}' \
                        "$_NOW" "${MERGE_PR_NUM:-unknown}" "${GATE_FILES_CHANGED:-0}")"
                allow_merge "bootstrap-merge"
            fi
        fi
    fi
fi

# ── BLOCK: no pr-grind-clean marker found ────────────────────────────
block_emit "Pre-merge gate: pr-grind has not declared this PR clean. FIRST wait for all CI checks to complete (\`gh pr checks ${MERGE_PR_NUM:-<PR_NUMBER>} --watch\`), THEN run \`/pr-grind\` to address reviewer feedback before merging. Do NOT skip the CI wait. The marker (${REPO_DIR:+$REPO_DIR/}$STATE_DIR/pr-grind-clean.local) is written only by /pr-grind, always under .claude: if BUSDRIVER_STATE_DIR names another directory, unset it for the merge, since this gate would never see the marker otherwise; its Completion runs scripts/pr-grind-clean-marker.sh as its own Bash call before \`gh pr merge\`; run /pr-grind, not the writer by itself — this hook fires BEFORE bash runs, so a combined write+merge call cannot see its own marker (TOCTOU). See skills/pr-grind/references/completion.md. Escape hatch: create ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/skip-pr-grind.local in your terminal."
exit 0
