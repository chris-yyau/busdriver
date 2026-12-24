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
# PreToolUse hook: gate git commit on review requirements
#
# Two mandatory gates before any git commit:
#   Gate 1: Design review — blocks if design docs written but not reviewed
#   Gate 2: Codex review  — blocks if no review-passed marker for current staged changes
#
# Fail-CLOSED: errors block commits (user preference: stuck > skipped review)
# Skip: $STATE_DIR/skip-litmus.local — a gitignored, operator-created file.
#       (The env-based SKIP_LITMUS escape was removed in issue #325 / ADR 0016:
#       a committed settings.json could inject it, so gate env is now sanitized.)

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
# Fail-CLOSED: errors block commits rather than silently approving.
# User preference: "a stuck session is better than a skipped review."
# Escape hatch: $STATE_DIR/skip-litmus.local (env-based skip removed — #325).
trap 'printf "{\"decision\":\"block\",\"reason\":\"Pre-commit gate error — blocking as precaution. If stuck, create '"$STATE_DIR"'/skip-litmus.local in your terminal.\",\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"Pre-commit gate error — blocking as precaution. If stuck, create '"$STATE_DIR"'/skip-litmus.local in your terminal.\"}}\n"; exit 0' ERR

# ── Block emission helper (F6 fix) ────────────────────────────────────
# jq → python3 (json.dumps) → pure-shell escape. jq is NOT guaranteed on the
# sanitized PATH, so the python3 tier does the real escaping (backslash, newline,
# control chars) that sed alone cannot. Block decisions always emit as valid JSON.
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

# ── Circuit-breaker-aware block helper (Gate 2 marker rejections) ───────
# Every marker-specific rejection in Gate 2 (DEGRADED, stale PASS-MERGE,
# stale PASS-EXCLUDED, mismatched BUILTIN/bare-hash, unrecognized content)
# used to block via a bare `block_emit "$REASON"; exit 0`, bypassing the
# stuck-gate circuit breaker entirely. A workflow that regenerates a stale
# or invalid marker on every retry would then never receive the documented
# "gate has blocked N times" warning (cubic P2, PR #577). Centralizing the
# counter here keeps every marker-rejection call site consistent. Requires
# REPO_DIR/STATE_DIR to already be resolved — only called from Gate 2
# onward, well after gate_resolve_repo_dir has run.
gate_record_block_and_emit() {
    local reason="$1"
    mkdir -p "$REPO_DIR/$STATE_DIR" 2>/dev/null || true
    local counter="$REPO_DIR/$STATE_DIR/.gate-block-count.local"
    local count=0
    if [[ -f "$counter" ]]; then
        count=$(cat "$counter" 2>/dev/null || echo "0")
    fi
    # Normalize BEFORE any arithmetic. The counter file is ordinary on-disk
    # state, so its contents are not guaranteed to be a number — a truncated
    # write, a stray edit, or a leftover from another tool can leave `bad` or
    # an empty string there. Bash does NOT run the ERR trap for an
    # arithmetic-expansion error, so a bare `$((count + 1))` on garbage would
    # abort this function BEFORE `block_emit` ever ran: the hook would exit
    # without emitting a decision, which the harness reads as "no objection".
    # That turns the circuit breaker — a control meant only to WARN — into a
    # way to silently defeat the gate it reports on. Anything that is not a
    # plain 1-9 digit run resets to 0, and `10#` forces decimal so a
    # zero-padded value like `09` can never be read as a bad octal literal.
    [[ "$count" =~ ^[0-9]{1,9}$ ]] || count=0
    count=$((10#$count + 1))
    echo "$count" > "$counter" 2>/dev/null || true
    if [[ "$count" -ge 10 ]]; then
        reason="$reason

WARNING: This gate has blocked $count consecutive commits this session.
If you believe the gate is stuck, the user can run: touch $REPO_DIR/$STATE_DIR/skip-litmus.local"
    fi
    block_emit "$reason"
}

# ── Shared repo-dir resolver ──────────────────────────────────────────
# shellcheck source=lib/resolve-repo-dir.sh disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/resolve-repo-dir.sh"

# ── python3 pre-check (F5 fix) ────────────────────────────────────────
# python3 is REQUIRED for git commit detection and all gate logic.
# If missing, block — fail-closed principle. The || true on the python3
# call below would otherwise silently allow ALL commits.
if ! command -v python3 &>/dev/null; then
    block_emit "CRITICAL: python3 not found. All review gates require python3 for JSON parsing and command detection. Install python3 to restore gate enforcement. Escape hatch: $STATE_DIR/skip-litmus.local"
    exit 0
fi

# Consume stdin
HOOK_DATA=$(cat 2>/dev/null || true)
[ -z "$HOOK_DATA" ] && exit 0

# On a payload without these words the wrapper ends before this script starts: change its row
# in lib/sanitized-gate.sh together with this filter. No check above the stdin read runs then.
# Fast pre-filter: skip if hook data doesn't look like it could contain a git commit.
# NOTE: We require "Bash" tool_name to avoid false positives when prompt text piped
# to other tools (agy, codex) contains "git commit" as prose.
# Matches git and commit as separate words, so `git -C <dir> commit` matches too.
# The Python parser handles precision — this pre-filter just rejects obvious non-matches.
# One single-star glob per word, in any order: linear, where a glob with two stars backtracks
# (26 s on 1 MB of tool output on bash 3.2, #1403). It over-matches; the parser decides.
_pf_all() { local s=$1 p; shift; for p; do case "$s" in *$p*) ;; *) return 1 ;; esac; done; }
# [Gg][Ii][Tt] / [Gg][Hh]: APFS runs GIT and GH as git and gh; subcommands stay exact (#1284).
case "$HOOK_DATA" in
    # An escape below \u0080 can spell an ASCII letter, quote, backslash or newline, in the
    # tool name too: the parser decides. Escaped non-ASCII text stays on the fast path.
    *\\u00[0-7][0-9A-Fa-f]*) ;;
    *\"Bash\"*)
        _pf_all "$HOOK_DATA" '[Gg][Ii][Tt]' commit || case "$HOOK_DATA" in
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
                    _pf_all "$_PF" '[Gg][Ii][Tt]' commit || exit 0
                fi ;;
            *) exit 0 ;;
        esac ;;
    *) exit 0 ;;
esac

# Parse tool name and command, verify git commit, and extract target directory
# from `cd <dir> &&` prefix or `git -C <dir>` flag.
# Fix: marker written by litmus in target repo was invisible to gate
# when committing to repos outside the session CWD (worktrees, temp clones).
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
    import json, bisect
    from gitcmd_detect import git_commit, split_segments, _tokenize, _is_exe, _raw_tokens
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
    is_commit, target_dir, is_amend, untrusted_cd = git_commit(cmd, with_untrusted_cd=True, truncated=deep)
    if deep:
        # #1508: a reading stopped at the depth bound with more left to read.
        _disarm()
        print('deep')
    elif is_commit:
        # This hook frames its fields as LINES, so a NEWLINE in ANY emitted value
        # shifts every field after it. Directory names may legally contain one on
        # POSIX, so guarding only the cd operand was not enough: 'git -C' on a
        # crafted path forges the WHOLE frame -- a decoy target_dir, an attacker-
        # chosen HOOK_CWD anchor, and a BLANK untrusted_cd that erases this very
        # defense. No emitted field can legitimately contain a newline, so treat
        # it as unparseable and fail CLOSED rather than trying to re-frame.
        if any(not isinstance(v, str) or chr(10) in v or chr(13) in v for v in (target_dir, cwd, untrusted_cd)):
            raise ValueError('non-string or newline in an emitted field')
        # #887: does the same call also run the review loop? Contract: scanning each
        # segment left to right (grouping punctuation stripped), a word naming
        # run-review-loop.sh counts, unless a word named git came first (the rest is
        # git's arguments; env/command/VAR= prefixes are covered). A word holding
        # whitespace that does not itself name the script (a bash -c string, say) is
        # scanned again as a command line. Shell options are
        # deliberately NOT interpreted, so bash -n / bash -s / command -v on the script
        # count too. Neither error direction is a bypass: an over-match costs one split
        # Bash call and a clear message, and a miss (a path behind a variable or a
        # substitution) only reproduces the old lost PASS.
        # A heredoc body is skipped only when it is pure data: its delimiter is quoted
        # (so the shell expands nothing in it) AND the segment matches the closed
        # whitelist below (git [-C dir] commit -F -, plus -q/-s only). Anything else,
        # -c config included, keeps the body in the scan. An
        # unquoted body can run command substitutions, and any other reader (bash, eval, xargs) may run
        # it, so both stay in the scan. The operator is found on quote-preserving raw
        # tokens, so a << inside a quoted argument is not one, and nothing after a #
        # comment counts. Unmatched shapes are
        # scanned, which at worst over-matches. Lines are split before quotes are read,
        # so a quoted multi-line argument that itself looks like a git heredoc opener can
        # hide the lines up to its delimiter: a miss, i.e. the old lost PASS, never an
        # approval.
        def drop_git_heredoc_bodies(c):
            lines = c.split(chr(10))
            # Terminator lookup tables, built once: each opener finds its delimiter by
            # bisect, so crafted unmatched openers cannot make this quadratic against
            # the hook's time budget.
            exact, tabbed = {}, {}
            for n, l in enumerate(lines):
                exact.setdefault(l, []).append(n)
                tabbed.setdefault(l.lstrip(chr(9)), []).append(n)
            out, i = [], 0
            while i < len(lines):
                out.append(lines[i])
                i += 1
                for _op, seg in split_segments(out[-1]):
                    raw = _raw_tokens(seg)
                    # Unalignable tokens (escapes) or a # comment end this line: what
                    # follows is not read as an opener, so nothing more is skipped.
                    if raw is None:
                        break
                    done = False
                    for k, t in enumerate(raw):
                        if t.startswith('#'):
                            done = True
                            break
                        if not t.startswith('<<') or t.startswith('<<<'):
                            continue
                        strip_tabs = t.startswith('<<-')
                        spec = t[3:] if strip_tabs else t[2:]
                        if not spec and k + 1 < len(raw):
                            spec = raw[k + 1]
                        # One plainly quoted word only; concatenated quoting (E''OF) is scanned.
                        quoted = (len(spec) >= 2 and spec[0] == spec[-1] and spec[0] in (chr(39), chr(34))
                                  and not any(q in spec[1:-1] for q in (chr(39), chr(34), chr(92))))
                        # Closed whitelist, not an option parser: the whole segment must be
                        # git [-C dir] commit, then only -q/-s and exactly one -F - (git reads
                        # the message from stdin to EOF, so no editor or hook is left anything
                        # to read), then the heredoc and nothing after it. Any other word, a
                        # clustered option or -- included, keeps the body in the scan.
                        head = raw[3:] if raw[1:2] == ['-C'] and len(raw) > 3 else raw[1:]
                        rest = raw[k + (1 if t[3 if strip_tabs else 2:] else 2):]
                        args, n, stdin = head[1:k - (len(raw) - len(head))], 0, 0
                        plain = head[:1] == ['commit'] and not rest
                        while plain and n < len(args):
                            if args[n] in ('-F-', '--file=-'):
                                stdin, n = stdin + 1, n + 1
                            elif args[n] in ('-F', '--file') and args[n + 1:n + 2] == ['-']:
                                stdin, n = stdin + 1, n + 2
                            elif args[n] in ('-q', '--quiet', '-s', '--signoff'):
                                n += 1
                            else:
                                plain = False
                        if quoted and raw[0].rsplit('/', 1)[-1] == 'git' and plain and stdin == 1:
                            ends = (tabbed if strip_tabs else exact).get(spec[1:-1], [])
                            e = bisect.bisect_left(ends, i)
                            if e < len(ends):
                                i = ends[e] + 1
                        done = True
                        break
                    if done:
                        break
            return chr(10).join(out)
        def runs_review_loop(c, depth=0):
            c = drop_git_heredoc_bodies(c)
            for _op, seg in split_segments(c):
                for w in _tokenize(seg):
                    w = w.strip('(){}')
                    # Exact, unlike the detectors (#1284): stopping early at GIT would skip a
                    # later run-review-loop.sh, and the heredoc exemption above stays exact too.
                    # The cost is an over-block: GIT commit -m run-review-loop.sh is refused.
                    if w.rsplit('/', 1)[-1] == 'git':
                        break
                    if _is_exe(w, 'run-review-loop.sh'):
                        return True
                    if any(ch.isspace() for ch in w) and depth < 3 and runs_review_loop(w, depth + 1):
                        return True
            return False
        # Decided before anything is printed: a raise here must reach the 'error'
        # frame below, not land 'error' on line 6 after five good fields.
        runs_rrl = runs_review_loop(cmd)
        _disarm()
        print('yes')
        print(target_dir)
        print('1' if is_amend else '0')
        print(cwd)
        print(untrusted_cd)
        print('1' if runs_rrl else '0')
except _Deadline:
    print('slow')
except Exception:
    _disarm()
    # Fail-CLOSED: fast pre-filter matched git commit pattern but parser
    # failed. Print sentinel so bash can block rather than silently approve.
    print('error')
    print('')
    print('')
    print('')
    print('')
    print('')
" 2>/dev/null || true)

IS_GIT_COMMIT=$(echo "$PARSE_RESULT" | sed -n '1p')
TARGET_DIR=$(echo "$PARSE_RESULT" | sed -n '2p')
IS_AMEND=$(echo "$PARSE_RESULT" | sed -n '3p')
HOOK_CWD=$(echo "$PARSE_RESULT" | sed -n '4p')
# The cd operand that did NOT '&&'-gate the commit (see gitcmd_detect._untrusted_cd).
UNTRUSTED_CD=$(echo "$PARSE_RESULT" | sed -n '5p')
RUNS_REVIEW_LOOP=$(echo "$PARSE_RESULT" | sed -n '6p')

if [ "$IS_GIT_COMMIT" = "slow" ]; then
    block_emit "Pre-commit gate: reading this command took longer than 4 seconds, so the gate stopped before its hook timeout, which would let the command through unchecked (#1513). Run git commit in a shorter command. Blocking as precaution (fail-closed)."
    exit 0
fi

# Fail-closed: parser error after fast pre-filter matched → block as precaution
if [ "$IS_GIT_COMMIT" = "error" ]; then
    block_emit "Pre-commit gate: failed to parse tool input for command matching git commit pattern. Blocking as precaution (fail-closed). If stuck, create $STATE_DIR/skip-litmus.local in your terminal."
    exit 0
fi

if [ "$IS_GIT_COMMIT" = "deep" ]; then
    block_emit "Pre-commit gate: this command nests command substitutions or shell programs (\$(...), bash -c, eval, here-documents) more than six levels deep. The gate reads six levels, so a git commit could be hidden below what it checked (#1508). Run it with fewer levels. Blocking as precaution (fail-closed)."
    exit 0
fi

[ "$IS_GIT_COMMIT" != "yes" ] && exit 0

# Resolve REPO_DIR (cwd-anchored; cd/-C target only as a safe refinement).
# Fail-CLOSED on command-substitution targets the gate cannot evaluate.
gate_resolve_repo_dir "$TARGET_DIR" "$HOOK_CWD" "$UNTRUSTED_CD"
if [ "$GATE_RESOLVE_STATUS" = "block-unresolvable" ]; then
    [ -n "$GATE_RESOLVE_WHY" ] && { block_emit "Pre-commit gate: $GATE_RESOLVE_WHY"; exit 0; }
    block_emit "Pre-commit gate: the command's cd target cannot be resolved statically. Either it uses a substitution or variable (cd \"\$(...)\", cd \$DIR, cd -, a glob), or it is a plain 'cd <dir>' that is NOT '&&'-joined to the git commit and resolves to a DIFFERENT repo than the session cwd -- so the gate cannot tell which repo receives it, and checking the wrong one would let an unreviewed change through. Commit from the repo root, join the cd with '&&' (cd /repo && git commit), use git -C /repo, or use cd \"\$(git rev-parse --show-toplevel)\" which the gate recognizes. Blocking as precaution (fail-closed)."
    exit 0
fi
# Genuinely not in a git repo → nothing to review (git commit fails on its own).
[ "$GATE_RESOLVE_STATUS" = "outside-repo" ] && exit 0
REPO_DIR="$GATE_REPO_DIR"

# #1147: before this commit's own `git add` can run, hide gate state from it.
# Hygiene only: a missing lib must not trip the ERR trap and block every commit.
# shellcheck source=lib/exclude-state.sh disable=SC1091
if source "$_GATE_LIB/exclude-state.sh" \
    && declare -F gate_exclude_state >/dev/null; then
    gate_exclude_state "$REPO_DIR" "$STATE_DIR" || true
else
    echo "busdriver: exclude-state.sh unavailable; .local state files here stay stageable (#1147)" >&2
fi

# ── #887: commit and review loop in one Bash call ─────────────────────
# post-commit-consume-marker.sh runs after the WHOLE call and spends the marker it
# finds there. When the call also runs the review loop, that marker can be a fresh
# PASS for the NEXT staged change, which is then lost (and the commit recorded as
# reviewed by it). The post hook cannot tell that marker from one a pathspec commit
# left matching the index, so keeping it there would make every marker replayable.
# Refusing the shape here keeps the PASS the operator holds and costs one split call.
# A missed detection only reproduces the old lost PASS; it never approves anything.
if [ "$RUNS_REVIEW_LOOP" = "1" ]; then
    # block_emit, not gate_record_block_and_emit: this runs before the skip-litmus
    # handler, so the circuit breaker's skip-file advice could not clear it.
    block_emit "Pre-commit gate: this Bash call runs git commit AND run-review-loop.sh. The post-commit hook spends the review marker after the whole call, so a PASS written by that review would be consumed by this commit (#887). Commit in its own Bash call, then run the review in the next one. Nothing has run, so the marker you hold is unchanged."
    exit 0
fi

# ── #1148: record what a reviewed commit will be built from ──────────
# post-commit-consume-marker.sh runs after the call, when HEAD may already hold
# another session's commit, so its reviewed stamp needs proof that HEAD is the
# commit this call's review covered. An empty claim file named by a digest of
# this call's tool_use_id, the current HEAD (empty when unborn) and the staged
# tree is that proof: a commit whose first parent and tree match is the one the
# validated marker named. Written only where a marker the post hook stamps
# (a review PASS, PASS-EXCLUDED) has just matched the staged diff, never on a
# skip or a carve-out. Those values are in the name, not the content, so the
# audited command (which is not given its tool_use_id) can delete a claim but
# not point it at another commit. Pruned after a day; write-tree stores the
# index's tree objects, as the commit would. A commit whose tree is not the
# staged one (-a, a pathspec) gets no stamp.
_write_commit_claim() {
    local id base tree from gitdir live idx hash d hcmd=()
    mkdir -p "$REPO_DIR/$STATE_DIR" 2>/dev/null || true
    find -E "$REPO_DIR/$STATE_DIR" -maxdepth 1 -type f -mmin +1440 \
        -regex '.*/commit-base-claim-[0-9a-f]{64}\.local' -delete 2>/dev/null \
        || find "$REPO_DIR/$STATE_DIR" -maxdepth 1 -type f -mmin +1440 -regextype posix-extended \
            -regex '.*/commit-base-claim-[0-9a-f]{64}\.local' -delete 2>/dev/null || true
    # No claim can be named without an id: a payload without a usable one
    # costs nothing more here.
    id=$(printf '%s' "$HOOK_DATA" | python3 -I -c '
import json, re, sys
d = json.load(sys.stdin)
v = d.get("tool_use_id") if isinstance(d, dict) else None
if isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", v):
    print(v)
' 2>/dev/null) || id=""
    [ -n "$id" ] || return 0
    # The base is empty only for a symbolic HEAD that does not resolve (unborn);
    # any other failed lookup writes none.
    if ! base=$(git -C "$REPO_DIR" rev-parse --verify -q HEAD 2>/dev/null); then
        git -C "$REPO_DIR" symbolic-ref -q HEAD >/dev/null 2>&1 || return 0
        base=""
    fi
    # The index or HEAD can change after the marker matched, so the claim is
    # taken from a copy of the index (git replaces it by rename, so a copy is one
    # whole version): its tree (write-tree; an unmerged index has none) and the
    # canonical staged-diff command _bd852_canonical_staged_hash runs, against
    # that base, must hash to the reviewed diff. User diff config (say
    # diff.mnemonicPrefix) shapes both sides alike; an unborn base is named as
    # the empty tree so the diff never re-reads HEAD. The hash tool is chosen as
    # that function chooses it, whose choice stays in the subshell that computed
    # $STAGED_HASH. The copy lives in the git dir, by absolute path.
    for d in /usr/bin /bin /sbin /usr/sbin; do
        if [ -x "$d/sha256sum" ]; then hcmd=("$d/sha256sum"); break; fi
        if [ -x "$d/shasum" ]; then hcmd=("$d/shasum" -a 256); break; fi
    done
    [ ${#hcmd[@]} -gt 0 ] || return 0
    from=${base:-$(git -C "$REPO_DIR" hash-object -t tree /dev/null 2>/dev/null)} || return 0
    [ -n "$from" ] || return 0
    gitdir=$(git -C "$REPO_DIR" rev-parse --path-format=absolute --git-dir 2>/dev/null) || return 0
    live=$(git -C "$REPO_DIR" rev-parse --path-format=absolute --git-path index 2>/dev/null) || return 0
    idx=$(mktemp "$gitdir/bd1148-index.XXXXXX" 2>/dev/null) || return 0
    hash=""
    if cp "$live" "$idx" 2>/dev/null \
        && tree=$(GIT_INDEX_FILE="$idx" git -C "$REPO_DIR" write-tree 2>/dev/null); then
        hash=$(GIT_INDEX_FILE="$idx" git -C "$REPO_DIR" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none "$from" 2>/dev/null \
            | "${hcmd[@]}" | cut -d' ' -f1) || hash=""
    fi
    rm -f "$idx"
    [ -n "$hash" ] && [ "$hash" = "$STAGED_HASH" ] || return 0
    CLAIM_ID="$id" CLAIM_DIR="$REPO_DIR/$STATE_DIR" BASE="$base" TREE="$tree" python3 -I -c '
import hashlib, os
e = os.environ
key = hashlib.sha256(("%s\n%s\n%s" % (e["CLAIM_ID"], e["BASE"], e["TREE"])).encode()).hexdigest()
try:
    os.close(os.open(os.path.join(e["CLAIM_DIR"], "commit-base-claim-%s.local" % key),
                     os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
except FileExistsError:
    pass  # a repeated PreToolUse for the same call
' 2>/dev/null || true
}

# ── Is a merge actually in progress? ──────────────────────────────────
# NOT `git rev-parse MERGE_HEAD`: that is revision-name resolution, and it
# happily resolves an ordinary branch or tag NAMED `MERGE_HEAD` when no merge
# is running (reproduced: exit 0 on a repo with `git branch MERGE_HEAD`).
# Both reviewers on PR #841 caught the same misread — Codex reproduced an
# ordinary `git commit --allow-empty` being refused as a merge despite a valid
# marker, and the amend auto-pass below being disabled outright. Test the
# pseudoref FILE instead. `--git-path` is what makes this worktree-correct: it
# resolves to `.git/worktrees/<name>/MERGE_HEAD` in a linked worktree, where a
# hardcoded `.git/MERGE_HEAD` would look in the wrong place. The subshell `cd`
# is load-bearing too — `--git-path` returns a path relative to the repo in a
# plain checkout and an absolute one in a worktree, and cd'ing first makes both
# resolve correctly.
gate_merge_in_progress() {
    ( cd "$1" 2>/dev/null && [ -f "$(git rev-parse --git-path MERGE_HEAD 2>/dev/null)" ] )
}

# ── --amend with no staged changes auto-pass ──────────────────────────
# A `git commit --amend` with no staged changes is a commit-message-only
# rewrite — the resulting commit has the same tree as HEAD, which already
# passed review to land. There's nothing new to review; allow.
#
# Empirical motivation: PR #96 grind hit commitlint footer-max-line-length
# on a pushed commit body. The fix required force-push amend. Litmus
# refused to run on empty staged diff ("No uncommitted changes detected"),
# but this gate still required litmus pass — deadlock. The user had to
# create \`$STATE_DIR/skip-litmus.local\` manually. This auto-pass eliminates
# the skip-file dance for commit-message-only amends.
#
# Safety: empty staged diff means the amend rewrites only metadata/message —
# the tree matches HEAD, which already passed review. Empty-diff merges are
# refused separately (#782); the MERGE_HEAD guard on the condition below is
# what keeps that true. Without it this auto-pass runs FIRST and returns
# allow, so `git commit --amend --no-edit || git commit -m merge` during an
# empty-diff merge launders the unreviewed parent: the amend fails at
# execution time because a merge is active, and the `||` fallback then
# commits it unreviewed. An amend cannot conclude a merge anyway (git
# refuses it while MERGE_HEAD exists), so excluding merge state costs the
# auto-pass nothing it could legitimately have done.
# `git diff --cached` against HEAD means the commit introduces no new
# content vs. an already-reviewed HEAD, so no new review is needed.
# Amends WITH staged changes still go through the normal review gates
# (staged content IS new and must be reviewed). The narrow precondition
# `IS_AMEND=1 AND git diff --cached --quiet` is what keeps this bypass
# tight.
#
# #1175: IS_AMEND alone is not enough. It is set by any `--amend` token, so
# an option value (`--shallow-file --amend`, `-m --amend`), a pathspec
# (`--amend f`), `-a`, another index or repo (`--git-dir`, `GIT_INDEX_FILE=`,
# `env`, `-c core.indexfile=`), or shell around it (`$MSG`, `;`, `&&`) all
# committed content this empty-diff check never saw. The auto-pass now also
# needs commit_scope.py to certify the WHOLE call is one literal
# `git commit --amend` with only --no-edit, -q and -m/--message words.
# Anything else, `cd x && git commit --amend --no-edit` included, is reviewed.
# Re-implementing git's option parser to accept more shapes is what #1172
# tried for six rounds; do not widen the allowlist without the same tests.
_amend_is_message_only() {
    printf '%s' "$HOOK_DATA" | python3 -I "$_GATE_LIB/commit_scope.py" --amend 2>/dev/null
}
# SC2310: every failure of the helper means "no auto-pass", the safe side.
# shellcheck disable=SC2310
if [ "$IS_AMEND" = "1" ] && ! gate_merge_in_progress "$REPO_DIR" && _amend_is_message_only; then
    if git -C "$REPO_DIR" diff --cached --quiet 2>/dev/null; then
        # --amend with empty staged diff → commit-message-only rewrite
        # No new content to review; allow.
        exit 0
    fi
fi

# ── ~/.claude repo: scoped auto-generated file bypass ──────────────────────
# Skip review gates ONLY when ALL staged files are auto-generated artifacts.
# Hooks and skills that affect all projects still require review.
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
    while IFS= read -r staged_file; do
        [ -z "$staged_file" ] && continue
        HAS_FILES=true
        is_auto=false
        for pattern in "${AUTO_GEN_PATHS[@]}"; do
            case "$pattern" in
                */) case "$staged_file" in ${pattern}*) is_auto=true; break ;; esac ;;
                *)  [ "$staged_file" = "$pattern" ] && is_auto=true && break ;;
            esac
        done
        if [ "$is_auto" = false ]; then
            ALL_AUTO=false
            break
        fi
    done < <(git -C "$REPO_DIR" diff --cached --name-only 2>/dev/null)
    if [ "$HAS_FILES" = true ] && [ "$ALL_AUTO" = true ]; then
        exit 0  # All staged files are auto-generated → skip review
    fi
    # Otherwise fall through to normal review gates
fi

# ── ACCEPTED RISK: TOCTOU gap for chained `git add && git commit` ─────
# When Claude chains `git add && git commit` in one Bash call, PreToolUse
# runs BEFORE `git add` executes, so `git diff --cached` is empty.
#
# Impact: We cannot verify that the reviewed changes match the staged changes.
# Hash verification was removed because of this — marker existence is the sole check.
#
# Mitigations:
#   1. Marker consumed after successful commit via PostToolUse hook, preventing reuse
#   2. Pre-implementation gate blocks file writes during design review
#   3. DEGRADED markers are rejected (fail-closed when codex CLI missing)
#   4. CI/branch protection provides secondary enforcement
#
# Residual risk: MODERATE — if review passes on clean code, then malicious code
# is added in the same chained command, the gate accepts it. Mitigated by (1).
#
# Recommendation to Claude: Prefer separate `git add` and `git commit` calls
# over chaining them. This allows the hook to see actual staged changes.
#
# Audit trail: H4 finding, Sprint 1 (2026-03-19). Council rated HIGH (accepted).
#
# The amend auto-pass no longer shares this gap: it requires one literal
# message-only `git commit --amend` (#1175), so a pathspec or a chained
# `git add` sends the amend through review.
# ─────────────────────────────────────────────────────────────────────────

# Skip overrides
# All marker/state files are scoped to $REPO_DIR (the cwd-anchored target repo),
# consistent with the litmus marker below and the sibling pre-pr/pre-merge gates,
# so a commit targeting a repo other than the hook process CWD reads the right
# $STATE_DIR/ directory.
if [ -f "$REPO_DIR/$STATE_DIR/skip-litmus.local" ] \
   && ! gate_skip_file_repo_controlled "$REPO_DIR" "$STATE_DIR/skip-litmus.local"; then
    # Reject skip files created within the last 30 seconds — likely Claude self-bypass.
    # A human-created skip file (via terminal) will typically be older.
    if ! _MTIME=$(gate_file_mtime "$REPO_DIR/$STATE_DIR/skip-litmus.local"); then
        block_emit "BLOCKED: cannot read the modification time of ${REPO_DIR:+$REPO_DIR/}$STATE_DIR/skip-litmus.local, so its age cannot be proven. The skip file is NOT honored (fail-closed, #946). Run /litmus instead."
        exit 0
    fi
    FILE_AGE=$(( $(date +%s) - _MTIME ))
    if [ "$FILE_AGE" -lt 30 ]; then
        WAIT_SECS=$(( 30 - FILE_AGE ))
        REASON="BLOCKED: skip-litmus.local is only ${FILE_AGE}s old (must be ≥30s to prevent self-bypass).

If the USER just created this file: wait ${WAIT_SECS} more seconds, then retry the commit.
If YOU created this file: STOP. Do NOT create skip files yourself. Run /litmus instead."
        block_emit "$REASON"
        exit 0
    fi
    # Single-use: consume the skip file after allowing one commit.
    # This prevents stale skip files from permanently disabling review gates.
    rm -f "$REPO_DIR/$STATE_DIR/skip-litmus.local"
    rm -f "$REPO_DIR/$STATE_DIR/.gate-block-count.local" 2>/dev/null || true  # Reset circuit breaker
    # ── Bypass telemetry ──────────────────────────────────────────────
    # Log skip-file consumption so there's an auditable record of bypasses.
    # `"skip":"litmus"` marks THIS as the sanctioned litmus skip: it is the only
    # skip-review-consumed record post-commit-consume-marker.sh accepts as a
    # reason to suppress its markerless-commit audit. The Gate 1 design-lease
    # claim logs the same event name without it and must not suppress (#895).
    #
    # #898: the harness gives this PreToolUse call and its PostToolUse the same
    # tool_use_id, so a claim file named by it tells post-commit that THIS
    # commit's skip was sanctioned, with no log order or time window involved.
    # A payload that has a tool_use_id key logs "skip":"litmus-claim" instead, so
    # post-commit's id-less fallback (another harness) can never borrow its
    # record. O_EXCL never follows a planted symlink. Claims are kept, so a
    # repeated PostToolUse delivery still finds one, and pruned after a day; ids
    # never repeat.
    mkdir -p "$REPO_DIR/$STATE_DIR"
    find -E "$REPO_DIR/$STATE_DIR" -maxdepth 1 -type f -mmin +1440 \
        -regex '.*/litmus-skip-claim-[0-9a-f]{64}\.local' -delete 2>/dev/null \
        || find "$REPO_DIR/$STATE_DIR" -maxdepth 1 -type f -mmin +1440 -regextype posix-extended \
            -regex '.*/litmus-skip-claim-[0-9a-f]{64}\.local' -delete 2>/dev/null || true
    _SKIP_KIND=$(printf '%s' "$HOOK_DATA" | CLAIM_DIR="$REPO_DIR/$STATE_DIR" python3 -I -c '
import hashlib, json, os, re, sys
d = json.load(sys.stdin)
if isinstance(d, dict) and "tool_use_id" not in d:
    print("litmus")
    sys.exit(0)
v = d.get("tool_use_id") if isinstance(d, dict) else None
if isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", v):
    # Named by a digest of the id: a case-insensitive filesystem must not let
    # two ids that differ only in case share one claim.
    name = "litmus-skip-claim-%s.local" % hashlib.sha256(v.encode()).hexdigest()
    try:
        os.close(os.open(os.path.join(os.environ["CLAIM_DIR"], name),
                         os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
    except FileExistsError:
        pass  # a repeated PreToolUse for the same call
# Any payload with an id key logs litmus-claim, even if the claim could not be
# written: that fails toward logging the commit unreviewed, never toward letting
# the id-less fallback borrow the record.
print("litmus-claim")
' 2>/dev/null || true)
    [ "$_SKIP_KIND" = "litmus" ] || _SKIP_KIND="litmus-claim"
    printf '{"ts":"%s","event":"skip-review-consumed","gate":"pre-commit","skip":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_SKIP_KIND" >> "$REPO_DIR/$STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
    exit 0
fi
# (env-based SKIP_LITMUS removed — issue #325; use the .local skip file. ADR 0016.)

# ── #685 · Docs-only carve-out for Gate 1 ────────────────────────────────
# Gate 1 exists to stop IMPLEMENTATION racing ahead of an unreviewed plan. A
# commit that carries nothing but the design documents themselves is not that
# race — and on a documentation PR it is the ONLY possible remediation of the
# very review the token demands: every fix a reviewer asks for is an edit to the
# doc, that edit re-arms a token, and the token then blocked the commit that
# would land the fix. The loop had no exit that did not route through an
# operator `touch` or an audited self-bypass (#685; measured at 9 touches and
# ~20 tokens on one PR).
#
# Two independent conditions, both fail-CLOSED:
#   1. commit_scope.py must certify the command is a BARE, SINGLE-SEGMENT
#      `git commit -m …` and hand back the staged set, read from git — never
#      derived from the command. It refuses anything chained (so nothing can
#      stage between the check and the commit), `-a`, a pathspec, `--amend`,
#      `--no-verify`, a bare `git commit` (it opens core.editor), `git -C`,
#      an aliasable `git commit-x`, substitution, unquoted expansion, and a
#      repository carrying any git hook. Staging is a SEPARATE tool call —
#      `git add` is not a commit and never reaches this gate. Refusal → no
#      carve-out → today's block.
#   2. EVERY path in that set must satisfy gate_design_doc_exempt — the SAME
#      canonical predicate the pre-implementation gate uses to decide a write is
#      a design doc, applied to both the lexical and the realpath-resolved
#      repo-relative form, so a symlinked `docs/plans/x.md -> ../src/impl.sh`
#      is not a design doc here either. Deliberately NOT gate_design_pass_honored:
#      the doc is unreviewed BY CONSTRUCTION — that is what armed the token — so
#      requiring a PASS would restore the deadlock exactly.
#
# ACCEPTED RESIDUAL — TOCTOU, structural to PreToolUse. This hook samples the
# index before bash runs, so between the decision and git constructing the commit
# another process could stage an implementation file. That is a property of every
# gate in this directory (the design token, the litmus marker, and the pr-grind
# clean marker are all sampled at dispatch time — it is why the marker write and
# `gh pr merge` are required to be separate tool calls), not something this
# carve-out introduces. It is narrowed as far as a PreToolUse hook can narrow it:
# the command must be ONE segment, so nothing in it stages; and the repository
# must carry no git hook, so nothing during the commit stages. What remains is a
# concurrent writer in the same repo, which this architecture has never been able
# to see. The one mechanism that COULD close it is a git pre-commit hook — the
# very thing condition 1 refuses, because an existing one could stage anything.
#
# One implementation file in the set and the block returns in full. The carve-out
# does NOT exit: it falls through to Gate 2, so litmus still reviews the commit
# (it short-circuits cheaply on prose). It also does not touch the token
# lifecycle — the repo-wide impl-write block persists until blueprint-review PASS
# or design-clear.sh. That is #644, not this.
# SC2310: this function IS invoked in an `if` condition, deliberately. Its every
# failure path means "no carve-out", which is the gate's behaviour without it — so
# `set -e` being disabled here cannot turn a failure into an allow.
# shellcheck disable=SC2310
_gate1_commit_is_docs_only() {
    local scope f seen=0
    scope="$(printf '%s' "$HOOK_DATA" \
        | python3 -I "$_GATE_LIB/commit_scope.py" "$REPO_DIR" "$HOOK_CWD" "$STATE_DIR" 2>/dev/null)" || return 1
    [[ -n "$scope" ]] || return 1
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        seen=1
        # rc 0 = design doc; 1 = not; 2 = helper error. Only 0 keeps the carve-out.
        gate_design_doc_exempt "$REPO_DIR/$f" "$STATE_DIR" || return 1
    done <<< "$scope"
    [[ "$seen" = 1 ]]
}

# ── Gate 1: Design review (ADR-A/C — existence-keyed tokens) ──────────────
# Anchor on the cwd-resolved target repo; all linked worktrees share one marker
# dir. Pure-shell fast reject first, then the authoritative classifier only for
# the maybe-pending case. Readers NEVER mutate (ADR-C removes the whole-file rm).
#
# #852 — after the #685 docs-only carve-out, a still-pending design review may
# spend ONE use of the native authorized design lease (skip-design-review.local /
# lease_slot.py / _skip_lease_consume). Grant skips Gate 1 ONLY and falls through
# to Gate 2; Litmus of this commit's own diff stays mandatory. Stale / unbound
# leases keep Gate 1 blocking. This path must NOT exit 0, must NOT consume
# skip-litmus.local, and must NOT reset .gate-block-count.local.
# #852 — ONE definition of the canonical staged-diff hash, shared by the Gate 1 pin and
# by Gate 2's marker binding below. Two independent computations would be a silent
# fail-open: a pin bound to a different byte-stream than the review validates would
# authorize committing a diff nobody reviewed. Prints the hash on stdout; a non-zero
# return means "could not compute", and EVERY caller must fail CLOSED on it.
#
# The hash utility is resolved to an absolute path inside a trusted system directory for
# the reason spelled out at the Gate 2 call site: `command -v` walks PATH, on macOS
# sha256sum lives in /sbin, and a planted one earlier in PATH could return a single
# constant digest for every diff, defeating binding outright. `pipefail` (set at the top
# of this file) is load-bearing here: without it a failing `git` yields an empty stream
# and this would return the hash of nothing — a valid-looking digest for an empty diff.
_bd852_canonical_staged_hash() {
    local _d
    HASH_CMD=()
    for _d in /usr/bin /bin /sbin /usr/sbin; do
        if [ -x "$_d/sha256sum" ]; then HASH_CMD=("$_d/sha256sum"); break; fi
        if [ -x "$_d/shasum" ]; then HASH_CMD=("$_d/shasum" -a 256); break; fi
    done
    if [ ${#HASH_CMD[@]} -eq 0 ]; then return 1; fi
    # ONE line on purpose: tests/test-litmus-marker-binding.sh's flag-parity check greps
    # for the canonical form verbatim, so wrapping it hides the expression from that check.
    git -C "$REPO_DIR" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none 2>/dev/null | "${HASH_CMD[@]}" | cut -d' ' -f1
}

# Always derived from this script's own location — never honor an inherited
# _GATE_LIBDIR: it selects the file sourced below, so an env value could swap in a
# library that exits 0 before Gate 1 or Gate 2 decides (#895).
_GATE_LIBDIR="$_GATE_LIB"
# #852 pin — pre-commit ONLY. pre-implementation-gate.sh leaves this unset, so its
# content-free lease (#519 / ADR 0031) keeps working exactly as before. This is
# deliberately not a universal policy change.
# shellcheck disable=SC2034
_LEASE_BINDING_REQUIRED=1
# Consumed by sourced skip_lease_consume.sh (shellcheck cannot see cross-file use).
# shellcheck disable=SC2034
LEASE_MAX_USES=20
# shellcheck disable=SC2034
LEASE_MAX_AGE=3600
# shellcheck disable=SC2034
_SKIP_FILE="$STATE_DIR/skip-design-review.local"
# shellcheck disable=SC2034
_LEASE_DIR="$STATE_DIR/.skip-design-review-lease.d"
_LEASE_REFUSAL=""
_LEASE_HELPER_UNAVAILABLE=0
# shellcheck source=lib/skip_lease_consume.sh disable=SC1091
source "$_GATE_LIBDIR/skip_lease_consume.sh"

if ! gate_marker_pending_pureshell "$REPO_DIR"; then
    _MK_RECS="$(mktemp 2>/dev/null)" || _MK_RECS=""
    _MK_CODE=0
    if [ -n "$_MK_RECS" ]; then
        gate_marker_pending "$REPO_DIR" >"$_MK_RECS" 2>/dev/null || _MK_CODE=$?
    else
        # mktemp failed — never redirect to a predictable path (symlink-clobber
        # risk). Take the decision without records.
        gate_marker_pending "$REPO_DIR" >/dev/null 2>&1 || _MK_CODE=$?
    fi
    # SC2310: `set -e` off inside this condition is intentional — every failure
    # path of the helper means "no carve-out", i.e. the pre-#685 behaviour.
    # shellcheck disable=SC2310
    # `= 1` (pending), NEVER `!= 0`: gate_marker_pending returns 2 when it could
    # not enumerate, and that is the fail-CLOSED case the whole gate exists for.
    # Letting a docs-only command convert an enumeration FAILURE into success
    # would widen the carve-out into the one state where nothing is known.
    if [[ "$_MK_CODE" = "1" ]] && _gate1_commit_is_docs_only; then
        # #685 — docs-only commit: the pending review does not block landing the
        # documents it is a review OF. Announced, never silent: a gate that widens
        # without saying so is unauditable.
        printf 'NOTE: design review is pending, but this commit carries only design documents — Gate 1 skipped (#685). Implementation writes stay blocked until the review completes.\n' >&2
        _MK_CODE=0
    fi
    # #852 — native design lease: only when still pending (=1). Enumeration
    # failure (=2) stays fail-CLOSED (same as docs-only). Lease paths are
    # CWD-relative (match pre-implementation); commit target may differ from
    # hook CWD, so consume under REPO_DIR and restore.
    if [[ "$_MK_CODE" = "1" ]]; then
        _LEASE_REFUSAL=""
        _LEASE_HELPER_UNAVAILABLE=0
        _LEASE_RC=1
        _GATE1_SAVE_PWD=$PWD
        if cd "$REPO_DIR" 2>/dev/null; then
            _LEASE_RC=0
            # SC2310: non-zero is a normal lease outcome, not a trap-worthy error.
            # shellcheck disable=SC2310
            _skip_lease_consume || _LEASE_RC=$?
            cd "$_GATE1_SAVE_PWD" 2>/dev/null || true
        fi
        case "$_LEASE_RC" in
            0)
                printf 'NOTE: design-review skip lease granted one use — Gate 1 skipped (#852). Litmus (Gate 2) of this commit'\''s own diff is still required.\n' >&2
                _MK_CODE=0
                ;;
            2)
                # too-new / expired / exhausted — block already on stdout.
                rm -f "$_MK_RECS"
                exit 0
                ;;
            # 1 = unbound / unrecordable → fall through to the normal Gate 1 block
        esac
    fi
    if [[ "$_MK_CODE" != "0" ]]; then
        UNREVIEWED=""
        if [[ "$_MK_CODE" = "2" ]] || [[ -z "$_MK_RECS" ]]; then
            UNREVIEWED="  - (design review pending — run /blueprint-review to see the specific documents)\n"
        else
            # Shared renderer (resolve-repo-dir.sh) — annotates each doc with the
            # worktree that armed it when it isn't THIS commit's worktree (#356
            # cross-worktree visibility). REPO_DIR is the committing worktree.
            UNREVIEWED="$(gate_render_pending_records "$_MK_RECS" "$REPO_DIR")"
        fi
        rm -f "$_MK_RECS"
        # Gate 1 hatch: operator skip-design-review.local (lease; Gate 1 only, then
        # Litmus). Whole-hook hatch remains skip-litmus.local (above; exits 0).
        # Do not confuse the two — a design-token block must not consume skip-litmus.
        _LEASE_LEAD=""
        if [[ -n "${_LEASE_REFUSAL:-}" ]]; then
            _LEASE_LEAD=$(printf '%s\n\n' "$_LEASE_REFUSAL")
        fi
        # Print the line the lease must CONTAIN, not just the file to create. Telling an
        # operator to `touch` the file and meet the age/use limits describes a file that
        # the binding check then refuses — the required contents were only discovered by
        # failing a second time (#852, PR review round 1). Both halves are computed here,
        # never accepted from the caller; if either is unavailable, describe the shape
        # rather than print a line that would not work.
        _BIND_HINT=""
        _BH_ID=$(git -C "$REPO_DIR" rev-parse --absolute-git-dir 2>/dev/null) || _BH_ID=""
        _BH_HASH=$(_bd852_canonical_staged_hash) || _BH_HASH=""
        if [[ -n "$_BH_ID" ]] && [[ -n "$_BH_HASH" ]]; then
            _BIND_HINT=$(printf 'Its FIRST LINE must be exactly:\n  PASS-DESIGN %s %s\n(an empty file is refused: the grant is bound to this worktree and this staged diff, so re-staging a different candidate invalidates it.)\n\n' "$_BH_ID" "$_BH_HASH")
        else
            _BIND_HINT=$(printf 'Its FIRST LINE must be exactly "PASS-DESIGN <absolute-git-dir> <canonical-staged-sha256>" — an empty file is refused.\n\n')
        fi
        REASON=$(printf "%sDesign review required before committing.\n\nUnreviewed documents:\n%b\nRun /blueprint-review to review these documents, then try committing again.\n\nIf this commit carries ONLY design documents, it does not need the review to finish (#685) — but the gate has to be able to see the whole file set, so stage and commit in SEPARATE calls:\n  1. git add <the docs>\n  2. git commit -m \"...\"       (on its own: no chained add, no -a, no pathspec)\nA docs-only staged commit then passes Gate 1 through to the normal litmus review.\n\nTo skip Gate 1 only (Litmus still required): the user can create %s/%s/skip-design-review.local in their terminal (≥30s old, not expired, uses remaining) — Gate 1 consumes that native design lease (#852).\n%sTo bypass the whole pre-commit hook (including Litmus): touch %s/%s/skip-litmus.local. Do NOT create either file yourself." "$_LEASE_LEAD" "$UNREVIEWED" "$REPO_DIR" "$STATE_DIR" "$_BIND_HINT" "$REPO_DIR" "$STATE_DIR")
        block_emit "$REASON"
        exit 0
    fi
    rm -f "$_MK_RECS"
fi

# ── Merge commit: empty tree is not enough (#782) ─────────────────────
# An empty staged diff vs HEAD only proves the *tree* is unchanged.
# `git merge -s ours <unreviewed>` keeps our tree while still making the
# other side a parent. PreToolUse only sees the pre-command MERGE_HEAD, so
# NO marker (PASS-MERGE, empty-hash, or otherwise) can authorize an empty
# staged merge: a nested `bash -c` / command-substitution can replace
# MERGE_HEAD after the gate clears. Block every empty-diff MERGE_HEAD commit
# unconditionally — do not run ancestry queries here (they are unbounded and
# the hook protocol treats timeout/no-output as allow).
#
# Scope, so the residual is not mistaken for closed: this fires only for a
# command the gate already classifies as `git commit`. A merge that creates
# its own commit — `git merge -s ours <unreviewed>`, or `git merge --continue`
# on a merge already in progress — never reaches here, because the fast
# pre-filter matches on a `commit` token the command does not carry. That is
# #622 (a conflict-free `git merge` commits without litmus ever firing), a
# whole-command-surface gap that predates this block and is tracked there.
# The emptiness probe carries the same flags as the marker-hash command
# above, for the same reason: repo-controlled config decides what "empty"
# means otherwise. Measured — `diff.ignoreSubmodules=all` makes a staged
# gitlink change read as no change (rc 0), so a real submodule-only merge
# resolution would be refused here AND have its valid marker deleted;
# ext-diff / textconv drivers collapse content the same way. Two commands
# that disagree about "the staged diff" is exactly the #576 shape.
#
# --no-replace-objects is belt-and-braces here, matching the canonical hash
# below: the real control is the process-wide GIT_NO_REPLACE_OBJECTS=1 export
# at the top of this file (#576), which already covers every git call. Carry
# the flag anyway so the two commands read identically — #576 happened
# because a comment asking for that agreement was not itself enforcement.
if gate_merge_in_progress "$REPO_DIR"; then
    if git -C "$REPO_DIR" --no-replace-objects diff --cached --quiet --no-ext-diff \
        --no-textconv --ignore-submodules=none HEAD 2>/dev/null; then
        rm -f "$REPO_DIR/$STATE_DIR/litmus-passed.local" 2>/dev/null || true
        REASON="Empty-diff merge commit refused (#782): an empty staged tree does not mean the merge adds no history (e.g. git merge -s ours of unreviewed commits), and PreToolUse cannot vouch for final MERGE_HEAD parents. PASS-MERGE auto-pass is retired. Abort the merge, or land a non-empty reviewed resolution."
        gate_record_block_and_emit "$REASON"
        exit 0
    fi
fi

# ── Design-reviewed bypass: skip codex gate for spec-only commits ────────
# When ALL staged files are design-reviewed specs (plans/specs .md with PASS
# marker), codex review is redundant — the 3-tier blueprint review (Agy +
# Codex + Claude) already covered them. Skip Gate 2 to avoid wrong ordering
# where litmus runs on specs before blueprint-review.
ALL_DESIGN_REVIEWED=true
HAS_STAGED=false
while IFS= read -r staged_file; do
    [ -z "$staged_file" ] && continue
    HAS_STAGED=true
    FULL_PATH="$REPO_DIR/$staged_file"
    # Check if file is a design/spec doc with PASS marker
    IS_REVIEWED_SPEC=false
    if echo "$staged_file" | grep -qE '\.md$'; then
        # Match design doc patterns: basename starts with PLAN/DESIGN/ARCHITECTURE,
        # or file is in a plans/ or specs/ directory under $STATE_DIR/ or docs/
        if echo "$staged_file" | grep -qiE '(^|/)(PLAN|DESIGN|ARCHITECTURE)[^/]*\.md$' || \
           echo "$staged_file" | grep -qE "(\\.${STATE_DIR#.}|docs)/([^/]+/)*(plans|specs)/.*\\.md\$"; then
            if gate_design_pass_honored "$FULL_PATH"; then
                IS_REVIEWED_SPEC=true
            fi
        fi
    fi
    if [ "$IS_REVIEWED_SPEC" = false ]; then
        ALL_DESIGN_REVIEWED=false
        break
    fi
done < <(git -C "$REPO_DIR" diff --cached --name-only 2>/dev/null)

if [ "$HAS_STAGED" = true ] && [ "$ALL_DESIGN_REVIEWED" = true ]; then
    exit 0  # All staged files are design-reviewed specs → codex review redundant
fi

# ── TOCTOU fallback for design-reviewed bypass ───────────────────────────
# When `git add && git commit` is chained, PreToolUse fires before `git add`
# executes, so `git diff --cached` is empty (HAS_STAGED=false). Extract
# explicit file paths from the `git add` portion of the command and check
# those files for design-reviewed markers.
# Fail-closed: reject flags (-A, -u, -p), globs (*?[{), or any parse failure.
if [ "$HAS_STAGED" = false ]; then
    mkdir -p "$REPO_DIR/$STATE_DIR" 2>/dev/null || true
    TOCTOU_FILES=$(printf '%s' "$HOOK_DATA" | python3 -c "
import sys, json, re
try:
    d = json.load(sys.stdin)
    inp = d.get('tool_input', d.get('toolInput', {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    cmd = inp.get('command', '')
    segments = re.split(r'&&|\|\||[;\n]', cmd)
    files = []
    for seg in segments:
        seg = seg.strip()
        if not re.match(r'git\s+add\b', seg):
            continue
        words = seg.split()
        reject = False
        args = []
        past_sep = False
        for w in words[2:]:
            if w == '--':
                past_sep = True
                continue
            if not past_sep and w.startswith('-'):
                reject = True
                break
            if w == '.' or w.startswith('/') or '..' in w.split('/') or any(c in w for c in '*?[{'):
                reject = True
                break
            args.append(w)
        if reject or not args:
            files = []
            break
        files.extend(args)
    for f in files:
        print(f)
except Exception as e:
    import sys
    sys.stderr.write('toctou-parse-error: ' + repr(e) + '\n')
" 2>>"${REPO_DIR}/${STATE_DIR}/toctou-parse.log" || true)

    if [ -n "$TOCTOU_FILES" ]; then
        TOCTOU_ALL_SPECS=true
        TOCTOU_COUNT=0
        while IFS= read -r toctou_file; do
            [ -z "$toctou_file" ] && continue
            TOCTOU_COUNT=$((TOCTOU_COUNT + 1))
            FULL_PATH="$REPO_DIR/$toctou_file"
            IS_SPEC=false
            if echo "$toctou_file" | grep -qE '\.md$'; then
                if echo "$toctou_file" | grep -qiE '(^|/)(PLAN|DESIGN|ARCHITECTURE)[^/]*\.md$' || \
                   echo "$toctou_file" | grep -qiE "(\\.${STATE_DIR#.}|docs)/([^/]+/)*(plans|specs)/.*\\.md\$"; then
                    if [[ ! -L "$FULL_PATH" ]] && gate_design_pass_honored "$FULL_PATH"; then
                        IS_SPEC=true
                    fi
                fi
            fi
            if [ "$IS_SPEC" = false ]; then
                TOCTOU_ALL_SPECS=false
                break
            fi
        done <<< "$TOCTOU_FILES"

        if [ "$TOCTOU_ALL_SPECS" = true ] && [ "$TOCTOU_COUNT" -gt 0 ]; then
            exit 0  # TOCTOU bypass: all git-add files are design-reviewed specs
        fi
    fi
fi

# ── Gate 2: Codex review ─────────────────────────────────────────────────
MARKER="$REPO_DIR/$STATE_DIR/litmus-passed.local"
if [ -f "$MARKER" ]; then
    # Marker exists — verify it represents an actual review, not degraded mode.
    # DEGRADED markers (written when codex CLI is missing) must NOT pass the gate.
    # This prevents silent bypass of code review when codex is unavailable.
    MARKER_CONTENT=$(cat "$MARKER" 2>/dev/null || echo "")

    # The staged diff this commit would actually create. Every hash-bearing
    # marker format is bound to it below (#545): the marker is written on review
    # PASS and consumed only POST-commit, so between those two points an
    # unbound marker is a bearer token for whatever happens to be staged. A
    # marker minted for diff A must not authorize committing diff B — observed
    # live on 2026-08-01, where a marker hours old would have authorized a diff
    # whose own review had returned structured FAIL.
    #
    # THE CANONICAL MARKER-HASH FORM (#576). Byte-identical to the producer
    # (run-review-loop.sh's REVIEWED_DIFF_HASH capture) AND to the three sites in
    # dispatcher-commit-block.sh, whose own comment pins the same coupling.
    # Three files must agree; any one of them changing a flag makes every marker
    # stop matching and blocks every commit. `tests/test-litmus-marker-binding.sh`
    # (flag-parity case) asserts the agreement mechanically — a comment saying
    # "keep these identical" demonstrably did not hold, which is how #576 happened.
    #
    # Each flag earns its place; none is cosmetic:
    #   --no-ext-diff   GIT_EXTERNAL_DIFF / diff.external are reachable from
    #                   repo-controlled config, and a driver emitting CONSTANT
    #                   output collapses every distinct diff onto one hash —
    #                   dissolving the #545 binding this comparison exists for.
    #   --no-textconv   same collapse, via per-path textconv drivers named by a
    #                   committed .gitattributes.
    #   --full-index    40-hex blob SHAs on every `index` line, INCLUDING binary
    #                   paths (measured, git 2.55.0) — a binary change renders as
    #                   "Binary files a/x and b/x differ" and is distinguished
    #                   ONLY by that index line, which is a 7-char abbreviation
    #                   without this flag. `--binary` would also work but base85-
    #                   encodes the whole blob into the hashed stream on every
    #                   commit and every gate check; --full-index is the exact
    #                   binding at none of that cost.
    #   --ignore-submodules=none
    #                   `diff.ignoreSubmodules=all` is repo-controlled config, and with
    #                   it set git OMITS staged gitlink changes from the diff entirely.
    #                   A marker reviewed with submodule pointer A would stay valid after
    #                   swapping it for B — the change is simply not in the hashed
    #                   stream. Same omission blinds the reviewer-facing diffs, so they
    #                   carry it too.
    #   -c color.ui=never -c core.quotePath=false
    #                   determinism, mirroring compute_pr_diff_hash (the PR-mode
    #                   equivalent, run-review-loop.sh:227) so both modes render
    #                   colour and non-ASCII paths alike.
    #
    # SCOPE — be precise about what "bound to the diff" means here. This runs in
    # PreToolUse, BEFORE the command executes, so it binds the marker to the
    # index as it stands at DISPATCH time, not to what the command ultimately
    # commits. Two shapes still slip past and are NOT closed by this change:
    #   git add B && git commit …   the marker for A matches at hook time; B is
    #                               staged afterwards and committed unreviewed.
    #   git commit -a               stages tracked modifications at commit time,
    #                               likewise after this check has passed.
    # Both were equally unreviewed before (the gate accepted ANY marker), so this
    # is pre-existing exposure rather than a regression — but the binding must
    # not be read as more than it is. Closing them needs the command's own shape
    # to gate acceptance (refuse `-a`, refuse a compound that stages first);
    # tracked in #576.
    #
    # Known residual, NOT fixed here: porcelain `git diff` honors
    # GIT_EXTERNAL_DIFF and per-path textconv drivers, both reachable from
    # repo-controlled config, so a driver emitting constant output could collapse
    # two different diffs to one hash. PR mode already pins --no-ext-diff
    # --no-textconv (run-review-loop.sh:942); commit mode cannot adopt them
    # unilaterally — it is a coordinated change across all four sites and is
    # tracked separately. This is pre-existing exposure that the binding above
    # does not worsen.
    #
    # NOT computed here (Codex P2, PR #577): the two unconditional opt-outs
    # below (DEGRADED, SKIPPED-NONE) must always succeed even when `git diff
    # --cached` itself cannot run cleanly (a broken GIT_EXTERNAL_DIFF/textconv
    # driver, or neither sha256sum nor shasum present) — under `set -euo
    # pipefail` a failing pipeline here fires the script's ERR trap and blocks
    # BEFORE either opt-out is honored, defeating the documented
    # BUSDRIVER_REVIEW_CLI=none escape hatch. STAGED_HASH is computed lazily,
    # right after those two opt-outs, only for the branches that actually
    # bind to it.
    if echo "$MARKER_CONTENT" | grep -q "^DEGRADED"; then
        rm -f "$MARKER"
        REASON="Code review ran in DEGRADED mode (no review CLI installed). No actual code review was performed. Install a review CLI or create $STATE_DIR/skip-litmus.local to bypass."
        gate_record_block_and_emit "$REASON"
        exit 0
    elif [[ "$MARKER_CONTENT" =~ ^SKIPPED-NONE-[0-9]+$ ]]; then
        # BUSDRIVER_REVIEW_CLI=none — user explicitly opted out of review.
        # Accept unconditionally. See design spec §4 for risk analysis.
        # Carries no hash by construction: no review ran, so there is nothing
        # to bind it to. The opt-out is the operator's, and it is logged.
        #
        # `[[ =~ ]]` (not `grep -qE`) deliberately: bash's `=~` anchors `^`/`$`
        # against the WHOLE subject string, so a multi-line MARKER_CONTENT
        # whose first line merely starts with SKIPPED-NONE, or trailing
        # garbage after the epoch, fails the match. `grep` anchors per LINE,
        # so `grep -qE '^SKIPPED-NONE-[0-9]+$'` would still honor a marker
        # like "SKIPPED-NONE-123\nrm -rf /" because line 1 alone satisfies
        # the pattern. The hash arms below are safe from this because they
        # follow up with an exact `[ "$MARKER_CONTENT" = "$HASH" ]` compare;
        # this arm has no such follow-up (it's an unconditional exit), so the
        # anchor itself must be airtight.
        exit 0
    fi

    # Reached only for marker shapes that are not one of the two unconditional
    # opt-outs above (DEGRADED, SKIPPED-NONE).
    #
    # PASS-MERGE is RETIRED (#782) — this arm rejects it unconditionally.
    # It is NOT a supported bypass: nothing mints the token any more, and an
    # empty-diff merge is already blocked earlier, so a token reaching here is
    # stale or forged either way. Do not reintroduce an acceptance branch.
    #
    # It stays ahead of the hash-utility selection below (Codex P2, PR #577
    # round 5) because it needs no STAGED_HASH to decide. That ordering used
    # to keep a host with neither sha256sum nor shasum from failing to
    # validate the token; it now keeps such a host from failing to REJECT it.
    if [[ "$MARKER_CONTENT" =~ ^PASS-MERGE-[0-9]+$ ]]; then
        # PASS-MERGE retired (#782). Empty-diff merges are blocked above; a
        # leftover marker must never authorize anything else.
        rm -f "$MARKER"
        REASON="PASS-MERGE review markers are retired (#782). Empty-diff merges cannot be auto-authorized at PreToolUse. Abort the merge or land a reviewed non-empty resolution."
        gate_record_block_and_emit "$REASON"
        exit 0
    fi

    # Select the hash utility BEFORE running the pipeline (CodeRabbit finding,
    # PR #577). The prior `sha256sum 2>/dev/null || shasum -a 256` form let
    # sha256sum consume part of stdin and then fail (e.g. mid-stream I/O
    # error) — the `||` fallback would then run shasum on only the
    # UNCONSUMED remainder of the pipe, silently hashing a truncated stream
    # while the pipeline as a whole still reported success. Choosing the
    # command by availability (not by runtime failure) means the diff is
    # piped through exactly one hasher, once, so a failure downstream is a
    # real failure, not a partial-consumption artifact.
    #
    # Reached only for marker shapes that DO bind to a hash (PASS-EXCLUDED,
    # BUILTIN, bare-hash) — PASS-MERGE returned above without needing one.
    #
    # Fail-CLOSED, but through the circuit-breaker helper (cubic P1, PR #577):
    # under `set -euo pipefail`, letting this assignment fail bare would fire
    # the script's ERR trap (line 28) instead of `gate_record_block_and_emit`,
    # so a broken external diff driver (or a host with neither sha256sum nor
    # shasum) would block every commit WITHOUT ever incrementing the stuck-gate
    # counter or emitting its escape-hatch warning. Disabling `set -e` for the
    # single assignment (via `if ! STAGED_HASH=$(...); then`) lets a failure
    # reach the helper explicitly while still blocking — same fail-closed
    # outcome, but through the counted path.
    #
    # The marker is deliberately NOT deleted here. A broken diff driver or a
    # host missing both hashing tools says nothing about whether the marker is
    # valid — it only means we cannot check it right now. Deleting it would
    # turn a transient environment fault into a destroyed review: once the
    # driver is repaired the still-good marker is gone and the whole review has
    # to be re-run. Every OTHER rejection arm below deletes the marker because
    # it has PROVEN the marker wrong (mismatched hash, expired epoch,
    # unrecognized shape); this arm has proven nothing. Blocking without
    # deleting is the fail-closed outcome either way.
    # An EXPORTED SHELL FUNCTION named sha256sum/shasum is inherited through the
    # environment — the same repo-injectable channel #325/ADR 0016 closed for env vars —
    # and would be found by a PATH search and run in preference to the real binary. A
    # forged hash utility emits one constant digest for every diff and defeats marker
    # binding outright. That is why _bd852_canonical_staged_hash resolves an absolute
    # path inside a trusted system directory rather than searching PATH. (PATH itself is
    # out of scope: the gates launch under a fixed PATH, and a PATH that can forge `git`
    # defeats every check in this file regardless.)
    #
    # #852 — ONE definition, shared with the Gate 1 pin above. A second inline
    # computation here would let the pin and the marker bind to different bytes, which
    # is exactly the silent fail-open the shared function exists to prevent.
    if ! STAGED_HASH=$(_bd852_canonical_staged_hash); then
        REASON="Could not compute the staged-diff hash (external diff driver or hashing tool failed, or no hash utility is installed). Blocking rather than assuming a pass; the review marker is preserved so a retry can validate it once the environment is repaired. Run /litmus, or create $STATE_DIR/skip-litmus.local to bypass."
        gate_record_block_and_emit "$REASON"
        exit 0
    fi

    if [[ "$MARKER_CONTENT" =~ ^PASS-EXCLUDED-[a-f0-9]{64}-[0-9]{1,15}$ ]]; then
        # Whole staged diff was excluded from review (lockfiles, minified
        # bundles, sourcemaps): no reviewer ran because there was nothing
        # reviewable. Diff-bound AND age-bound, the same shape pre-pr-gate.sh
        # already honors for PR mode.
        #
        # `[[ =~ ]]` (not `grep -qE`), same reasoning as SKIPPED-NONE/PASS-MERGE
        # above (Codex + cubic finding, PR #577 round 6): a per-line `grep`
        # match only requires ONE line of a multi-line MARKER_CONTENT to match
        # — a valid "PASS-EXCLUDED-<hash>-<epoch>" first line followed by any
        # extra garbage line still entered this branch under the old `grep`
        # form. The sed extractions below then carried that trailing garbage
        # through as extra lines in EXCLUDED_HASH/EXCLUDED_EPOCH (sed only
        # rewrites matching lines; a non-matching second line passes through
        # unchanged), so `EXCLUDED_EPOCH=$((10#$EXCLUDED_EPOCH))` received a
        # multi-line value and errored out during arithmetic expansion —
        # which bash's ERR trap does NOT catch (documented elsewhere in this
        # file) — before `gate_record_block_and_emit` ever ran. A no-decision
        # exit reads as "no objection" in this hook protocol, so a malformed
        # marker could fail OPEN instead of being rejected. `[[ =~ ]]` anchors
        # `^`/`$` against the WHOLE string, so trailing content after a valid
        # epoch now fails the match here and falls through to the
        # unrecognized-marker arm below instead of ever reaching the
        # arithmetic (the sed extraction two lines down is safe as a result —
        # its input is now guaranteed single-line and well-formed).
        #
        # Commit mode used to write this epoch-only, on the grounds that the
        # pre-commit gate "accepts marker existence without hash verification".
        # That is no longer true, so run-review-loop.sh now emits the hash here
        # too and the epoch-only form is retired — it falls to the unrecognized
        # arm below rather than being honored, because it is precisely the
        # bearer token the rest of this change removes.
        #
        # Binding on the hash also avoids re-deriving the exclusion pathspec in
        # the gate. That was the tempting check — "is the staged diff still
        # all-excluded?" — and it is the wrong one: exclude-generated.sh merges
        # $STATE_DIR/review-exclude, which the working tree controls, so an
        # UNSTAGED widening of that file (adding `*`) neutralizes the check
        # while the marker stays valid. A hash over the staged diff cannot be
        # widened by editing a policy file.
        EXCLUDED_HASH=$(printf '%s' "$MARKER_CONTENT" | sed -E 's/^PASS-EXCLUDED-([a-f0-9]{64})-[0-9]{1,15}$/\1/')
        EXCLUDED_EPOCH=$(printf '%s' "$MARKER_CONTENT" | sed -E 's/^PASS-EXCLUDED-[a-f0-9]{64}-([0-9]{1,15})$/\1/')
        # `10#` forces base 10. A zero-padded epoch is all digits, so it passes
        # the pattern above, but bash reads a leading zero as OCTAL and aborts
        # on the digits 8 and 9 with "value too great for base". Measured, that
        # still BLOCKS today — the ERR trap catches it — so this is not a live
        # fail-open. Canonicalized anyway so the safety rests on an explicit
        # conversion rather than on a trap firing: move this line inside any
        # conditional (where `set -e` is suspended) and the accidental
        # protection silently disappears.
        #
        # The `{1,10}` bound above (cubic P1 finding) closes a SEPARATE overflow
        # path: bash's `$(( ))` does NOT error on 64-bit signed overflow for a
        # plain decimal/`10#` literal, it silently WRAPS (measured:
        # `$((10#18446744073709551616))` → 0). An unbounded `[0-9]+` epoch
        # therefore let an attacker who can write the marker file choose an
        # epoch of the form `real_target + k*2^64` that wraps to land inside
        # the current 1h freshness window, forging a "fresh" marker regardless
        # of its literal digit value. Ten digits caps the epoch at
        # 9999999999 (year 2286), 16 orders of magnitude below the 2^63
        # wraparound boundary, so the value reaching the arithmetic below is
        # never large enough to overflow.
        EXCLUDED_EPOCH=$((10#$EXCLUDED_EPOCH))
        EXCLUDED_AGE=$(( $(date +%s) - EXCLUDED_EPOCH ))
        if [ -n "$STAGED_HASH" ] && [ "$EXCLUDED_HASH" = "$STAGED_HASH" ] \
            && [ "$EXCLUDED_AGE" -ge 0 ] && [ "$EXCLUDED_AGE" -le 3600 ]; then
            _write_commit_claim
            exit 0
        fi
        rm -f "$MARKER"
        REASON="Excluded-only review marker is stale (over 1h old) or names a different diff than the one staged. That marker only certifies a diff with nothing reviewable in it. Run /litmus."
        gate_record_block_and_emit "$REASON"
        exit 0
    elif echo "$MARKER_CONTENT" | grep -qE '^BUILTIN-[a-f0-9]{64}$'; then
        # Built-in agent review — accept for the commit gate, but only for the
        # diff it reviewed. Post-commit hook excludes it from
        # reviewed-commits.local (a PR still requires the deep review).
        BUILTIN_HASH=${MARKER_CONTENT#BUILTIN-}
        if [ -n "$STAGED_HASH" ] && [ "$BUILTIN_HASH" = "$STAGED_HASH" ]; then
            exit 0
        fi
        rm -f "$MARKER"
        REASON="Builtin review marker is for a different diff than the one staged. Re-run /litmus so the review covers what you are committing."
        gate_record_block_and_emit "$REASON"
        exit 0
    elif echo "$MARKER_CONTENT" | grep -qE '^[a-f0-9]{64}$'; then
        # Genuine external review pass. Approve only when the marker names the
        # staged diff, and do NOT consume the marker — consumption is deferred
        # to PostToolUse (post-commit-consume-marker.sh), which verifies the
        # commit actually succeeded before deleting.
        #
        # Why defer: PreToolUse runs BEFORE git commit executes. If consumed
        # here and the commit then fails (git hooks, conflicts, errors), the
        # marker is lost — forcing a full re-review of unchanged code.
        if [ -n "$STAGED_HASH" ] && [ "$MARKER_CONTENT" = "$STAGED_HASH" ]; then
            _write_commit_claim
            exit 0
        fi
        rm -f "$MARKER"
        REASON="Review marker is for a different diff than the one staged (marker ${MARKER_CONTENT:0:12}..., staged ${STAGED_HASH:0:12}...). A review of one diff cannot authorize committing another. Run /litmus."
        gate_record_block_and_emit "$REASON"
        exit 0
    else
        # Unrecognized marker content — reject, matching pre-pr-gate.sh:321.
        # A gate that cannot prove the safe condition must block; "I do not
        # recognize this" is the failure case, not the happy path. This arm is
        # what closes the fail-open: every format the writers actually emit is
        # enumerated above, so anything reaching here is stale, hand-written,
        # or forged.
        rm -f "$MARKER"
        REASON="Review marker content not recognized: ${MARKER_CONTENT:0:30}... Rejecting rather than assuming a pass. Run /litmus."
        gate_record_block_and_emit "$REASON"
        exit 0
    fi
fi

# No valid review marker → block commit. Routed through the same
# gate_record_block_and_emit helper as every Gate 2 marker rejection above
# (single source of truth for the stuck-gate circuit breaker + escape hint —
# cubic P2, PR #577).
REASON="Code review required before committing.

Run /litmus to review your staged changes. The review must pass before git commit is allowed.

IMPORTANT: Do NOT create the skip file yourself. That is a user-only escape hatch. You MUST run litmus instead.
If the user wants to skip: touch $REPO_DIR/$STATE_DIR/skip-litmus.local
After the user creates the skip file, WAIT 30 SECONDS before retrying the commit (the gate rejects files newer than 30s to prevent self-bypass)."
gate_record_block_and_emit "$REASON"
