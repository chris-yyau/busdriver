#!/bin/bash -p

# #576: exported shell functions must never be IMPORTED, because once they are, nothing
# in-script can undo it — in bash a function shadows a builtin, and `unset`, `set`,
# `builtin` and `exec` are all shadowable. Measured: with `sha256sum` and `unset`
# exported, a plain `bash script` ran the FORGED digest and `unset -f` silently did
# nothing. A forged hash utility emits one constant digest for every diff and defeats
# marker binding; a forged `od` makes the exclusion pin challenge predictable.
#
# So the fix is layered OUTSIDE-IN, and only the outer layers are authoritative:
#   1. The re-exec below, using "$BASH" so the interpreter is preserved. Privileged
#      mode makes bash ignore
#      SHELLOPTS/BASHOPTS, skip BASH_ENV and ENV, and REFUSE to import functions from
#      the environment (same technique as hooks/gate-scripts/lib/contained-launch.sh,
#      #713). The kernel applies a shebang — nothing in the environment can shadow it.
#   2. Callers that run this as `bash <script>` bypass the shebang, so they pass -p
#      explicitly; skills/litmus/SKILL.md does. The GATES need neither: hooks.json execs
#      contained-launch.sh (itself `#!/bin/bash -p`), which re-execs through `env -i`,
#      so no BASH_FUNC_* survives to reach them.
#   3. The re-exec below is a LAST-RESORT fallback for a caller that did neither. It
#      calls `exec`, which is itself shadowable, so it closes the ordinary case and not
#      a hostile parent — a parent that can forge `exec` in this script's environment is
#      the process that launched it and could replace the script outright.
if [[ "$-" != *p* ]]; then
    # "$BASH", not /bin/bash. bash sets BASH to its own path at startup (overwriting any
    # inherited value), so this re-execs the SAME interpreter with -p added. Hardcoding
    # /bin/bash silently DOWNGRADED the shell — on macOS that is bash 3.2, where an empty
    # `"${arr[@]}"` under `set -u` is an unbound-variable error, and the review aborted
    # on exactly the path that clears REVIEW_EXCLUDE_ARGS. Measured, in the #252 fixture.
    exec "${BASH:-/bin/bash}" -p "$0" "$@"
fi
# PreToolUse hook: gate `gh pr create` on codex review of full base..HEAD diff
#
# Blocks PR creation until litmus passes on the aggregate branch diff.
# This catches code that escaped per-commit review (worktree commits, existing
# branches, pre-existing commits from other sessions).
#
# Fail-CLOSED: errors block PR creation (user preference: stuck > skipped review)
# Skip: $STATE_DIR/skip-litmus.local — a gitignored, operator-created file.
#       (The env-based SKIP_LITMUS escape was removed in issue #325 / ADR 0016:
#       a committed settings.json could inject it, so gate env is now sanitized.)
#
# Council decision (2026-03-21): Gate `gh pr create` only, NOT `git push`.
# Gating push kills WIP pushes and destroys credibility of the gate system.

set -euo pipefail
# #576: neutralise `refs/replace` for EVERY git call in this process, not just the
# annotated ones. A replacement object can substitute the commit or tree that
# `git diff` resolves, so a crafted refs/replace entry could make the reviewer read
# fabricated history while the real content is what gets committed. Annotating call
# sites one at a time left merge-base resolution, name-only/numstat classification and
# the short-circuit path scan still honouring replacements — the env var covers them
# all, and the explicit --no-replace-objects on the canonical hash stays as
# documentation of the invariant.
export GIT_NO_REPLACE_OBJECTS=1
# #576: drop INHERITED SHELL FUNCTIONS that could shadow the primitives this file's
# integrity checks are built on. Exported functions travel through the environment —
# the same repo-injectable channel #325 / ADR 0016 closed for env vars — and in bash a
# function beats both a builtin and a PATH binary. Measured: with `sha256sum` and
# `command` exported as functions, `command -v sha256sum` returned the forged function's
# output; after this unset it returned the real /sbin/sha256sum. A forged hash utility
# emits one constant digest for every diff and defeats marker binding outright; a forged
# `od` makes the exclusion pin challenge predictable. `command` is listed first because
# it is itself shadowable, which is why prefixing calls with it is not sufficient alone.
#
# BE PRECISE ABOUT WHAT THIS DOES NOT COVER. `unset` is a special builtin, but bash
# outside POSIX mode still resolves a function of that name first — measured: with
# `unset`, `set` and `builtin` all exported as functions, this line silently does
# nothing, and `set -o posix` / `builtin unset` are defeated the same way. So this is a
# first line of defence against the ordinary case, NOT a boundary.
#
# The boundary is the launcher. The gates run under hooks/gate-scripts/lib/
# contained-launch.sh, which re-execs through `/usr/bin/env -i` and documents this exact
# class (`BASH_FUNC_exec%%=() { … }` overriding the `exec` builtin) — an absolute path
# cannot be a function name, so that hop is unshadowable and strips every BASH_FUNC_*
# before the gate starts. A caller who can additionally forge `unset` in THIS script's
# environment is the process that launched it and could replace the script outright,
# which no in-script check can answer.
unset -f command git sha256sum shasum od tr cut wc cp mktemp readlink stat awk grep sed 2>/dev/null || true


# ── Harness-portable state resolution ──────────────────────────────────
# BUSDRIVER_STATE_DIR: state-dir override, defaults to .claude.
# Constrain to a safe relative name (reject absolute/traversal/unsafe chars) so
# repo-root joins resolve correctly and the value is safe to embed in messages.
STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
case "$STATE_DIR" in ""|/*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
# Re-export the sanitized value so sourced helpers / subprocesses read the
# constrained STATE_DIR rather than the raw env var.
export BUSDRIVER_STATE_DIR="$STATE_DIR"
trap 'printf "{\"decision\":\"block\",\"reason\":\"Pre-PR gate error — blocking as precaution. If stuck, create %s/skip-litmus.local in your terminal.\",\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"Pre-PR gate error — blocking as precaution. If stuck, create %s/skip-litmus.local in your terminal.\"}}\n" "$STATE_DIR" "$STATE_DIR"; exit 0' ERR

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

# ── Shared repo-dir resolver ──────────────────────────────────────────
# shellcheck source=lib/resolve-repo-dir.sh disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/resolve-repo-dir.sh"

# ── python3 pre-check ─────────────────────────────────────────────────
if ! command -v python3 &>/dev/null; then
    block_emit "CRITICAL: python3 not found. PR gate requires python3 for JSON parsing. Install python3 to restore gate enforcement."
    exit 0
fi

# Consume stdin
HOOK_DATA=$(cat 2>/dev/null || true)
[ -z "$HOOK_DATA" ] && exit 0

# On a payload without these words the wrapper ends before this script starts: change its row
# in lib/sanitized-gate.sh together with this filter. No check above the stdin read runs then.
# Fast pre-filter: skip if hook data doesn't look like it could contain gh pr create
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

# Parse tool name and command, verify gh pr create, and extract target directory
_GATE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
PARSE_RESULT=$(printf '%s' "$HOOK_DATA" | PYTHONPATH="$_GATE_LIB" python3 -S -c "
import sys
# Drop CWD from sys.path (python3 -c prepends it ahead of PYTHONPATH) so a repo-
# controlled gitcmd_detect.py or shadowed stdlib (json.py) cannot run in the gate.
sys.path[:] = [p for p in sys.path if p not in ('', '.')]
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
    import json
    from gitcmd_detect import gh_pr, gh_pr_create_branches, gh_pr_create_has_company, gh_pr_repo_override
    d = json.load(sys.stdin)
    tool = d.get('tool_name', d.get('toolName', ''))
    if tool != 'Bash':
        sys.exit(0)
    cwd = d.get('cwd') or ''
    inp = d.get('tool_input', d.get('toolInput', {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    cmd = inp.get('command', '')
    deep = []
    is_create, target_dir, _pr, untrusted_cd = gh_pr(cmd, 'create', with_untrusted_cd=True, truncated=deep)
    # -R/--repo/GH_REPO=/GH_HOST= send the PR to a repository this checkout's marker
    # never reviewed (#1405), as gh_pr_repo_override reads it for the merge gate.
    override = 'yes' if is_create and gh_pr_repo_override(cmd, 'create') else 'no'
    branches = sorted(gh_pr_create_branches(cmd)) if is_create else []
    heads = [name for flag, name in branches if flag == 'H']
    # Two names, or one with a line break, make a line with a space in it, which is no branch.
    bases = ' '.join(name for flag, name in branches if flag == 'B').replace(chr(10), ' ').replace(chr(13), ' ')
    company = 'yes' if heads and gh_pr_create_has_company(cmd) else 'no'
    _disarm()
    if deep:
        # #1508: a reading stopped at the depth bound with more left to read.
        print('deep')
    elif is_create:
        # This hook frames its fields as LINES, so a NEWLINE in ANY emitted value
        # shifts every field after it. Directory names may legally contain one on
        # POSIX, so guarding only the cd operand was not enough: 'git -C' on a
        # crafted path forges the WHOLE frame -- a decoy target_dir, an attacker-
        # chosen HOOK_CWD anchor, and a BLANK untrusted_cd that erases this very
        # defense. No emitted field can legitimately contain a newline, so treat
        # it as unparseable and fail CLOSED rather than trying to re-frame.
        if any(not isinstance(v, str) or chr(10) in v or chr(13) in v for v in (target_dir, cwd, untrusted_cd, *heads)):
            raise ValueError('non-string or newline in an emitted field')
        print('yes')
        print(target_dir)
        print(cwd)
        print(untrusted_cd)
        print(override)
        print(company)
        print(bases)
        for head in heads:
            print(head)
except _Deadline:
    print('slow')
except Exception:
    _disarm()
    # Fail-CLOSED: fast pre-filter matched gh pr create but parser failed.
    print('error')
    print('')
    print('')
    print('')
" 2>/dev/null || true)

IS_GH_PR_CREATE=$(echo "$PARSE_RESULT" | head -1)
TARGET_DIR=$(echo "$PARSE_RESULT" | sed -n '2p')
HOOK_CWD=$(echo "$PARSE_RESULT" | sed -n '3p')
# The cd operand that did NOT '&&'-gate the create (see gitcmd_detect._untrusted_cd).
UNTRUSTED_CD=$(echo "$PARSE_RESULT" | sed -n '4p')
# 'yes' when the create names another repository or host (#1405); anything else blocks.
REPO_OVERRIDE=$(echo "$PARSE_RESULT" | sed -n '5p')
case "$REPO_OVERRIDE" in yes|no) ;; *) REPO_OVERRIDE=yes ;; esac
# Each branch that --head or -H names, one per line, and whether another command runs too (#1525).
CREATE_COMPANY=$(echo "$PARSE_RESULT" | sed -n '6p')
# The branch that --base or -B names, blank for none; two of them make no branch name (#1535).
PR_BASES=$(echo "$PARSE_RESULT" | sed -n '7p')
PR_HEADS=$(echo "$PARSE_RESULT" | sed -n '8,$p')
OVERRIDE_WHY="Pre-PR gate: gh pr create carries a repository or host selector (-R, --repo, GH_REPO= or GH_HOST=), or a wrapper such as timeout hides where one would sit, so the PR may be opened in a repository whose changes this checkout's review never covered (#1405). Drop the selector and run gh pr create from a checkout of the target repository. For a PR from a fork to its upstream, run gh repo set-default once in the fork's checkout; gh pr create then targets the upstream without a selector."

if [ "$IS_GH_PR_CREATE" = "slow" ]; then
    block_emit "Pre-PR gate: reading this command took longer than 4 seconds, so the gate stopped before its hook timeout, which would let the command through unchecked (#1513). Run gh pr create in a shorter command. Blocking as precaution (fail-closed)."
    exit 0
fi

# Fail-closed: parser error after fast pre-filter matched → block as precaution
if [ "$IS_GH_PR_CREATE" = "error" ]; then
    block_emit "Pre-PR gate: failed to parse tool input for command matching gh pr create pattern. Blocking as precaution (fail-closed). If stuck, create $STATE_DIR/skip-litmus.local in your terminal."
    exit 0
fi

if [ "$IS_GH_PR_CREATE" = "deep" ]; then
    block_emit "Pre-PR gate: this command nests command substitutions or shell programs (\$(...), bash -c, eval, here-documents) more than six levels deep. The gate reads six levels, so a gh pr create could be hidden below what it checked (#1508). Run it with fewer levels. Blocking as precaution (fail-closed)."
    exit 0
fi

[ "$IS_GH_PR_CREATE" != "yes" ] && exit 0

# Resolve REPO_DIR (cwd-anchored; cd target only as a safe refinement).
# Fail-CLOSED on command-substitution targets the gate cannot evaluate.
gate_resolve_repo_dir "$TARGET_DIR" "$HOOK_CWD" "$UNTRUSTED_CD"
if [ "$GATE_RESOLVE_STATUS" = "block-unresolvable" ]; then
    [ -n "$GATE_RESOLVE_WHY" ] && { block_emit "Pre-PR gate: $GATE_RESOLVE_WHY"; exit 0; }
    block_emit "Pre-PR gate: the command's cd target cannot be resolved statically. Either it uses a substitution or variable (cd \"\$(...)\", cd \$DIR, cd -, a glob), or it is a plain 'cd <dir>' that is NOT '&&'-joined to the gh pr create and resolves to a DIFFERENT repo than the session cwd -- so the gate cannot tell which repo receives it, and checking the wrong one would let an unreviewed change through. Run gh pr create from the repo root, join the cd with '&&' (cd /repo && gh pr create), or use cd \"\$(git rev-parse --show-toplevel)\" which the gate recognizes. Blocking as precaution (fail-closed)."
    exit 0
fi
# Genuinely not in a git repo → approve (gh pr create fails on its own), unless a
# selector names the repository: then it need not fail (#1405).
if [[ "$GATE_RESOLVE_STATUS" = "outside-repo" ]]; then
    [[ "$REPO_OVERRIDE" = "yes" ]] && block_emit "$OVERRIDE_WHY"
    exit 0
fi
REPO_DIR="$GATE_REPO_DIR"

# ── Skip overrides (shared with commit gate) ──────────────────────────
SKIP_FILE="$REPO_DIR/$STATE_DIR/skip-litmus.local"
if [ -f "$SKIP_FILE" ] \
   && ! gate_skip_file_repo_controlled "$REPO_DIR" "$STATE_DIR/skip-litmus.local"; then
    if ! _MTIME=$(gate_file_mtime "$SKIP_FILE"); then
        block_emit "BLOCKED: cannot read the modification time of ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/skip-litmus.local, so its age cannot be proven. The skip file is NOT honored (fail-closed, #946). Run /litmus instead."
        exit 0
    fi
    FILE_AGE=$(( $(date +%s) - _MTIME ))
    if [ "$FILE_AGE" -lt 30 ]; then
        rm -f "$SKIP_FILE"
        block_emit "BLOCKED: skip-litmus.local was created moments ago (likely self-bypass). Run /litmus instead."
        exit 0
    fi
    rm -f "$SKIP_FILE"
    mkdir -p "$REPO_DIR/$STATE_DIR"
    printf '{"ts":"%s","event":"skip-review-consumed","gate":"pre-pr"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$REPO_DIR/$STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
    exit 0
fi
# (env-based SKIP_LITMUS removed — issue #325; use the .local skip file. ADR 0016.)

# Below the operator skip, as in pre-merge-gate.sh: every allow path after this one
# reads REPO_DIR's diff and marker, which say nothing about another repository (#1405).
if [[ "$REPO_OVERRIDE" = "yes" ]]; then
    block_emit "$OVERRIDE_WHY"
    exit 0
fi

# The base that the review below is checked against: the default branch, as gh takes when no --base is
# there. LITMUS_PR_BASE is for the reviewer only; it does not change where gh opens the PR.
PR_BASE="$(git -C "$REPO_DIR" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/||' || echo "origin/main")"
# The PR holds the diff from ITS base, so --base may name no other branch (#1535). As written, so
# a variable or a second --base blocks too.
# ACCEPTED MISS: the branch.<name>.gh-merge-base git setting, which gh reads when no --base is there (#1606).
if [[ -n "$PR_BASES" && "origin/$PR_BASES" != "$PR_BASE" ]]; then
    block_emit "Pre-PR gate: gh pr create names a base (--base or -B) other than ${PR_BASE#origin/}, the one this gate checks the review against, so the PR could hold changes its review never covered (#1535). Write --base ${PR_BASE#origin/} with no variable, or leave --base out. A -B or --base in the text of a body can count too, as in \"\$(cat <<'EOF' … \"cmake -B build\" … )\": pass that body with --body-file - and a heredoc."
    exit 0
fi

# --head opens the PR for the branch as GitHub has it, not for this checkout (#1525). Every
# allow path below reads HEAD's diff, so ask GitHub whether each branch is at that commit: a
# local tracking ref can be stale. gh pr create reads a plain branch in the repository that
# gh repo set-default chose; gh api ignores that choice, so it is passed on. No answer blocks,
# and so does another command beside the create: it could move the branch after GitHub was asked.
HEAD_SHA=$(git -C "$REPO_DIR" rev-parse --verify HEAD 2>/dev/null || true)
# Asked just before each allow below, so nothing slow runs after the answer, and before the
# check that the checkout did not move, which then covers the time GitHub took.
check_heads() {
    [[ -n "$PR_HEADS" ]] || return 0
    # All calls together end 7 s after the gate started: a hook killed at its 10 s timeout
    # lets the command through. Python bounds them because macOS ships no timeout(1).
    # shellcheck disable=SC2016  # python3 -c program; $ and quotes are literal code, not shell expansion
    if [[ "$CREATE_COMPANY" != "no" ]] || ! printf '%s\n' "$PR_HEADS" | python3 -I -c '
import re, subprocess, sys, time
from urllib.parse import quote
repo_dir, tip, seconds = sys.argv[1], sys.argv[2], int(sys.argv[3])
end = time.monotonic() + seconds
def out(*argv):
    return subprocess.run(argv, cwd=repo_dir, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          timeout=max(end - time.monotonic(), 0), check=True).stdout.decode().strip()
repo = out("gh", "repo", "set-default", "--view") or "{owner}/{repo}"
if not tip or repo != "{owner}/{repo}" and not re.fullmatch(r"[\w.-]+/[\w.-]+", repo):
    sys.exit(1)
for head in sys.stdin.buffer.read().rstrip(b"\n").split(b"\n"):
    owner, colon, branch = head.rpartition(b":")
    # refs/heads/: a tag of the same name is not the branch. Quoted: {owner} stays literal.
    ref = quote(owner + colon + b"refs/heads/" + branch, safe="")
    # The shell expands $B, a backquote and {a,b}, which git allows in a branch name. GitHub reads
    # topic~1 and topic^ as a parent commit.
    if re.search(rb"[$`{~^]|[.][.]|(?:^|:)/", head) or out("gh", "api", f"repos/{repo}/compare/{tip}...{ref}", "--jq", ".status") != "identical":
        sys.exit(1)
' "$REPO_DIR" "$HEAD_SHA" "$((7 - SECONDS))" 2>/dev/null; then
        block_emit "Pre-PR gate: gh pr create names the branch $PR_HEADS (--head or -H), and GitHub did not confirm that it is at the commit checked out here, so the PR could hold changes its review never covered (#1525). Push the branch first, then run gh pr create from a checkout of it, in a command of its own: only cd and commands that just print may be beside it, a command that reads a file only in its pipeline (as | tail -1), and no file may be written: the create reads no file: pass the body with --body or a heredoc to --body-file -, not --body-file b.md or \"\$(cat b.md)\". A word the shell expands could name a branch unseen here: write the branch out, and quote a variable or leave it out. A value glued to a short flag with no text of its own, as in -t\"\$T\", may be empty and move the next word: write --title \"\$T\". If GitHub could not be reached in time, retry."
        exit 0
    fi
}

# ── ~/.claude repo: auto-generated file bypass ────────────────────────
# If all changes in the PR are auto-generated files, skip review. Listed from PR_BASE as the review
# is: a local main can hold commits that were never pushed (#1492). --no-renames lists both names of a move.
REPO_ROOT=$(git -C "$REPO_DIR" rev-parse --show-toplevel 2>/dev/null || echo "")
if [ "$REPO_ROOT" = "$HOME/.claude" ]; then
    AUTO_GEN_PATHS=(
        "homunculus/"
        "memory/"
        "metrics/"
        "plugins/blocklist.json"
        "plugins/config.json"
        "plugins/install-counts-cache.json"
        "plugins/installed_plugins.json"
        "plugins/known_marketplaces.json"
        "scripts/auto-backup.log"
        "session-aliases.json"
        ".claude/bypass-log.jsonl"
        "bypass-log.jsonl"
    )
    ALL_AUTO=true
    HAS_FILES=false
    while IFS= read -r changed_file; do
        [ -z "$changed_file" ] && continue
        HAS_FILES=true
        is_auto=false
        for pattern in "${AUTO_GEN_PATHS[@]}"; do
            case "$pattern" in
                */) case "$changed_file" in ${pattern}*) is_auto=true; break ;; esac ;;
                *)  [ "$changed_file" = "$pattern" ] && is_auto=true && break ;;
            esac
        done
        if [ "$is_auto" = false ]; then
            ALL_AUTO=false
            break
        fi
    done < <(git -C "$REPO_DIR" --no-replace-objects diff --ignore-submodules=none --no-renames --name-only "refs/remotes/${PR_BASE}...$HEAD_SHA" 2>/dev/null \
        || printf '\n%s\n' "git diff failed")  # a name no entry matches: the list may be short
    if [ "$HAS_FILES" = true ] && [ "$ALL_AUTO" = true ]; then
        check_heads
        # The checkout may have moved while GitHub was asked: then the review below decides.
        [[ "$(git -C "$REPO_DIR" rev-parse --verify HEAD 2>/dev/null)" = "$HEAD_SHA" ]] && exit 0
    fi
fi

# ── Dual-voice PR review enforcement ──────────────────────────────────
# PR mode (litmus deep review) runs a Codex LEAD reviewer + ONE read-only Opus
# Security/Bugs BACKSTOP. Deliberately no tier claim here: the reasoning tier
# follows `~/.codex/config.toml` and a message that names one drifts the moment
# the config moves (#864 — that is how the retired xhigh pin got there). The gate honors a PR only when:
#   • $STATE_DIR/pr-review-passed.local = the current base...HEAD diff hash, AND
#   • BOTH diff-bound artifacts are fresh status:PASS for that same hash:
#       pr-codex-lead.local.json   (the lead voice)
#       pr-backstop-verdict.local.json (the backstop voice)
# The gate re-verifies the artifacts INDEPENDENTLY of the marker, so a bare
# marker hash alone, a missing/stale artifact, or a backstop PASS without the
# lead never authorizes a PR. The commit marker ($STATE_DIR/litmus-passed.local)
# is NOT accepted here — per-commit review does not prove the PR-level dual-voice
# deep review ran (closes the prior commit-marker PR bypass). See ADR 0006.
#
# The PR gate does NOT consume the marker on success — post-pr-consume-marker.sh
# consumes it (and the artifacts) only after `gh pr create` actually succeeds,
# so a gh failure (bad --base, auth, network) doesn't burn the review.
PR_MARKER="$REPO_DIR/$STATE_DIR/pr-review-passed.local"
CODEX_LEAD_ART="$REPO_DIR/$STATE_DIR/pr-codex-lead.local.json"
BACKSTOP_ART="$REPO_DIR/$STATE_DIR/pr-backstop-verdict.local.json"

# Freshness window (shared with the writer). Integer seconds; default 3600.
MAX_AGE="${LITMUS_PR_BACKSTOP_MAX_AGE:-3600}"
case "$MAX_AGE" in ''|*[!0-9]*) MAX_AGE=3600 ;; esac

# verify_pr_artifact_gate <file> <expected_hash> <max_age> → 0 iff the artifact
# exists, parses, status==PASS, diff_hash==expected, and 0<=now-ts<=max_age.
verify_pr_artifact_gate() {
    local f="$1" expected="$2" max_age="$3"
    [ -f "$f" ] || return 1
    python3 - "$f" "$expected" "$max_age" <<'PYV' 2>/dev/null
import json, sys, time
f, expected, max_age = sys.argv[1], sys.argv[2], int(sys.argv[3])
try:
    d = json.load(open(f))
except Exception:
    sys.exit(1)
if not isinstance(d, dict):
    sys.exit(1)
if d.get("status") != "PASS":
    sys.exit(1)
if d.get("diff_hash") != expected:
    sys.exit(1)
ts = d.get("ts")
if not isinstance(ts, int) or isinstance(ts, bool):
    sys.exit(1)
age = int(time.time()) - ts
if age < 0 or age > max_age:
    sys.exit(1)
sys.exit(0)
PYV
}

# Current base...HEAD diff hash (byte-identical to the writer: $()-captured diff
# fed via printf '%s', no trailing newline). PR_BASE was read above, for the --base check.
# Compute the merge-base explicitly and diff from it, using the SAME expression
# as the writer's compute_pr_diff_hash (run-review-loop.sh): `git diff "${MB}...HEAD"`.
# `git diff A...HEAD` already means `git diff $(git merge-base A HEAD) HEAD`, so this
# is behaviorally identical to the old `${PR_BASE}...HEAD` form — but pinning the
# gate and the writer to the SAME formula keeps a single source of truth and removes
# any chance the two drift if one side is later edited.
# #438: deterministic diff flags — MUST stay byte-identical to the writer's
# compute_pr_diff_hash (run-review-loop.sh). --no-ext-diff (not `-c diff.external=`)
# disables an operator diff.external driver without breaking the diff; --no-textconv
# disables a .gitattributes textconv filter (which --no-ext-diff does NOT cover);
# color/quotePath pinned so operator git config cannot make writer/gate hashes diverge.
# HEAD_SHA, the tip, was pinned above, before the --head check that has to name the same
# commit. Derive the merge-base from the pin: resolving `HEAD` here and again below let the two describe different commits: the merge-base
# could be computed against commit A while the diff was taken against B, so the hash
# would not name either snapshot honestly.
MERGE_BASE=""
[ -n "$HEAD_SHA" ] && MERGE_BASE=$(git -C "$REPO_DIR" merge-base "${PR_BASE}" "$HEAD_SHA" 2>/dev/null || true)
# #576: --full-index, byte-identical to compute_pr_diff_hash in run-review-loop.sh.
# A binary change is distinguished only by its `index` line, and the default 7-char
# abbreviation lets two chosen blobs share one reviewed-diff binding. This pair is the
# PR-mode analogue of the commit-mode hash coupling: change one side only and every PR
# marker stops matching.
# The canonical diff is NEVER held in a shell variable. The reviewer's view is
# size-capped; this stream is not, so an excluded multi-megabyte text file — or binary
# content forced to text by a committed .gitattributes rule — would sit entirely in
# gate memory. Ask git the emptiness question with --quiet, then stream the bytes
# straight into the hash utility, so peak memory here is one digest.
#
# Both invocations MUST name the same two commit objects, or the emptiness answer and
# the hashed bytes could describe different snapshots. MERGE_BASE is already a SHA; pin
# the tip too rather than letting HEAD resolve twice.
DIFF_FAILED=0
DIFF_EMPTY=1
if [ -z "$MERGE_BASE" ] || [ -z "$HEAD_SHA" ]; then
    DIFF_FAILED=1
else
    # `git diff --quiet` exits 0 for "no differences", 1 for "differences found", and
    # >1 for a real failure. Collapsing 1 and >1 would read a git error as a non-empty
    # diff. A failed probe means "cannot verify", which must leave CURRENT_HASH empty
    # and take the fail-closed path below — the same reason the old `|| true` on the
    # capture was a fail-OPEN: it turned a non-zero `git diff` into success while
    # KEEPING whatever partial stdout had already been emitted, so a diff that produced
    # the previously reviewed portion and then failed on a later object could hash that
    # partial stream and match an older authorization.
    DIFF_RC=0
    git -C "$REPO_DIR" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --quiet --no-ext-diff --no-textconv --full-index --ignore-submodules=none "${MERGE_BASE}...${HEAD_SHA}" 2>/dev/null || DIFF_RC=$?
    if [ "$DIFF_RC" -eq 0 ]; then
        DIFF_EMPTY=1
    elif [ "$DIFF_RC" -eq 1 ]; then
        DIFF_EMPTY=0
    else
        DIFF_FAILED=1
    fi
fi
# Select by availability, matching compute_pr_diff_hash: a `sha256sum || shasum` pipe
# lets a partially-consuming failure hash only the remainder — the empty-stream digest
# after full consumption — collapsing distinct diffs onto one hash.
# Absolute path inside a trusted system directory — see pre-commit-gate.sh for why a
# PATH lookup is not enough (macOS keeps sha256sum in /sbin).
PR_HASH_CMD=()
for _hash_dir in /usr/bin /bin /sbin /usr/sbin; do
    if [ -x "$_hash_dir/sha256sum" ]; then PR_HASH_CMD=("$_hash_dir/sha256sum"); break; fi
    if [ -x "$_hash_dir/shasum" ]; then PR_HASH_CMD=("$_hash_dir/shasum" -a 256); break; fi
done
if [ ${#PR_HASH_CMD[@]} -eq 0 ] || [ "$DIFF_FAILED" -eq 1 ] || [ "$DIFF_EMPTY" -eq 1 ]; then
    CURRENT_HASH=""
else
    # Guarded: under `set -euo pipefail` an installed-but-failing hash utility would
    # abort the gate here, BEFORE it can set an empty hash and take its explicit
    # fail-closed block path — losing the decision, the cleanup and the telemetry, and
    # leaving runners that treat a hook error differently from an emitted block to fail
    # open. A hash we could not compute is simply an empty hash.
    # `pipefail` is set, so a git failure part-way through the stream fails the whole
    # pipeline and leaves CURRENT_HASH empty rather than hashing a truncated diff.
    if ! CURRENT_HASH=$(git -C "$REPO_DIR" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff --no-textconv --full-index --ignore-submodules=none "${MERGE_BASE}...${HEAD_SHA}" 2>/dev/null | "${PR_HASH_CMD[@]}" | cut -d' ' -f1); then
        CURRENT_HASH=""
    fi
fi

# Every accept below authorizes the diff between $MERGE_BASE and $HEAD_SHA. BOTH ends
# have to still hold: the tip can move, and so can the merge-base, because it is derived
# from $PR_BASE — a mutable ref that a force-update can relocate while HEAD sits
# perfectly still. Checking only the tip would leave that second half unpinned, which is
# the producer's own invariant (it pins both endpoints) violated on the gate side. Either
# one moving means `gh pr create` would open a PR over a diff this gate never hashed.
#
# This narrows the window rather than closing it: either end can still move between this
# check and `gh pr create` itself, which is the verification-versus-use gap #793 tracks
# and is not closable from a PreToolUse hook.
require_diff_endpoints_unmoved() {
    local _live_head _live_base
    _live_head=$(git -C "$REPO_DIR" rev-parse --verify HEAD 2>/dev/null || true)
    [ -n "$_live_head" ] && [ "$_live_head" = "$HEAD_SHA" ] || return 1
    _live_base=$(git -C "$REPO_DIR" merge-base "${PR_BASE}" "$HEAD_SHA" 2>/dev/null || true)
    [ -n "$_live_base" ] && [ "$_live_base" = "$MERGE_BASE" ]
}

# Fail-closed cleanup: if a marker exists but we could NOT compute a verifiable
# base...HEAD diff (empty merge-base, or an empty diff — e.g. a transient git
# failure, or a base ref that briefly disappeared), clear the marker AND both
# artifacts. Leaving them lets a later base restoration silently reuse stale
# review state instead of requiring a fresh review for the resolved diff.
if [ -f "$PR_MARKER" ] && { [ -z "$MERGE_BASE" ] || [ "$DIFF_FAILED" -eq 1 ] || [ "$DIFF_EMPTY" -eq 1 ]; }; then
    echo "[pre-pr-gate] Cannot compute a verifiable base...HEAD diff; clearing stale PR marker + artifacts (fail-closed)." >&2
    rm -f "$PR_MARKER" "$CODEX_LEAD_ART" "$BACKSTOP_ART"
fi

# Only honor a marker when we resolved a REAL base...HEAD diff. A failed/empty
# merge-base (missing or unrelated base ref) and an empty diff BOTH collapse to
# the empty-string SHA (e3b0c442...); honoring a marker that carries that hash
# would authorize a PR with no verified diff. Fail closed: skip all marker
# acceptance and fall through to the block below when there is nothing to gate.
if [ -n "$MERGE_BASE" ] && [ "$DIFF_FAILED" -eq 0 ] && [ "$DIFF_EMPTY" -eq 0 ] && [ -f "$PR_MARKER" ]; then
    PR_MARKER_CONTENT=$(cat "$PR_MARKER" 2>/dev/null || echo "")
    if echo "$PR_MARKER_CONTENT" | grep -qE '^(DEGRADED|SKIPPED-NONE|BUILTIN-)'; then
        rm -f "$PR_MARKER"
    elif echo "$PR_MARKER_CONTENT" | grep -qE '^[a-f0-9]{64}$'; then
        # Dual-voice deep-review marker: require hash match AND both fresh PASS artifacts.
        if [ "$PR_MARKER_CONTENT" = "$CURRENT_HASH" ] \
            && verify_pr_artifact_gate "$CODEX_LEAD_ART" "$CURRENT_HASH" "$MAX_AGE" \
            && verify_pr_artifact_gate "$BACKSTOP_ART" "$CURRENT_HASH" "$MAX_AGE" \
            && check_heads && require_diff_endpoints_unmoved; then
            exit 0  # defer consumption to post-pr-consume-marker.sh
        else
            echo "[pre-pr-gate] PR marker present but dual-voice artifacts missing/stale/mismatched, or a diff endpoint moved mid-check — re-run litmus PR review." >&2
            rm -f "$PR_MARKER"
        fi
    elif echo "$PR_MARKER_CONTENT" | grep -qE '^PASS-(FAST|EXCLUDED)-[a-f0-9]{64}-[0-9]+$'; then
        # Diff-bound bypass markers, both honored ONLY here (never the dual-artifact
        # path):
        #   PASS-FAST     — audited LITMUS_PR_FAST bypass: Codex lead ran, backstop skipped.
        #   PASS-EXCLUDED — the entire diff was excluded from review (lockfile/rules/
        #                   manifest-only PR): NO reviewer ran, nothing to review.
        # Accept ONLY if the embedded diff_hash matches the current diff AND it is
        # within max-age. A preserved marker (failed gh keeps markers) cannot
        # authorize a CHANGED diff. The (FAST|EXCLUDED) alternation is group 1, so
        # the hash/epoch captures shift to \2.
        FAST_HASH=$(printf '%s' "$PR_MARKER_CONTENT" | sed -E 's/^PASS-(FAST|EXCLUDED)-([a-f0-9]{64})-[0-9]+$/\2/')
        FAST_EPOCH=$(printf '%s' "$PR_MARKER_CONTENT" | sed -E 's/^PASS-(FAST|EXCLUDED)-[a-f0-9]{64}-([0-9]+)$/\2/')
        FAST_AGE=$(( $(date +%s) - FAST_EPOCH ))
        if [ "$FAST_HASH" = "$CURRENT_HASH" ] && [ "$FAST_AGE" -ge 0 ] && [ "$FAST_AGE" -le "$MAX_AGE" ] \
            && check_heads && require_diff_endpoints_unmoved; then
            exit 0  # defer consumption to post-pr-consume-marker.sh
        else
            echo "[pre-pr-gate] Bypass marker stale or for a different diff — re-run litmus PR review." >&2
            rm -f "$PR_MARKER"
        fi
    else
        # Unrecognized PR marker format — reject (no blanket allow).
        echo "[pre-pr-gate] PR marker content not recognized — rejecting: ${PR_MARKER_CONTENT:0:30}..." >&2
        rm -f "$PR_MARKER"
    fi
fi

# NOTE: $STATE_DIR/litmus-passed.local (the commit marker) is intentionally NOT
# accepted for PR creation. Closing that path is the core fix in ADR 0006.

# No valid dual-voice review → block PR creation.
# The Codex lead runs on EVERY PR (no agents-only skip) — the lead must resolve
# to codex or the run is inconclusive/fail-closed (see run-review-loop.sh).
REASON="Code review required before creating a PR (litmus PR mode — deep review).

PR mode runs a Codex LEAD reviewer + ONE read-only Opus
Security/Bugs BACKSTOP. BOTH must PASS on the current base...HEAD diff, and the
gate verifies both diff-bound artifacts before honoring the marker.

  1. Run the Codex lead pass:
       LITMUS_MODE=pr /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/init-review-loop.sh\" \\
         && LITMUS_MODE=pr /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/run-review-loop.sh\"
  2. On Codex PASS, run the captured read-only backstop (dispatches claude -p
     itself and persists the verdict — you never retype it; #350):
       /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/run-review-loop.sh\" --run-backstop
  3. (see skills/litmus/references/pr-review-mode.md for details / tunables)
  4. Write the gate marker (requires BOTH voices PASS):
       /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/run-review-loop.sh\" --write-pr-marker
  5. Retry gh pr create

IMPORTANT: Do NOT create the skip file yourself. That is a user-only escape hatch. You MUST run the reviewer instead.
If the user wants to skip: touch $REPO_DIR/$STATE_DIR/skip-litmus.local"
block_emit "$REASON"
