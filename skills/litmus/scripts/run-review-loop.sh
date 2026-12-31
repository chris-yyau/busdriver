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
# #803: privileged mode protects THIS shell only. It makes bash ignore BASH_ENV/ENV
# and refuse BASH_FUNC_* imports, but it leaves those entries sitting in the
# ENVIRONMENT, so any unprivileged bash CHILD re-processes them. Measured: with
# BASH_ENV pointing at a file containing `exit 0`, a child launched from a
# privileged parent exited 0 without running its body at all. Scrub them here,
# where -p guarantees `unset` is the real builtin and no shadow was imported.
# BASH_FUNC_* entries cannot be removed this way -- their names are not valid
# identifiers, and `unset "BASH_FUNC_x%%"` leaves the environ entry in place
# (measured; an unprivileged grandchild still imported it) -- so every child this
# script launches is started with -p rather than relying on the scrub alone.
# BD803-CLEAN-ENV-BEGIN
# #803: privileged mode protects THIS shell only. It makes bash ignore BASH_ENV/ENV
# and refuse BASH_FUNC_* imports, but it leaves every one of those entries sitting in
# the ENVIRONMENT, so any unprivileged descendant re-imports them -- including a
# plain `#!/bin/bash` helper reached through a sourced library, which no amount of
# care in THIS file would cover. Measured: BASH_ENV pointing at a file containing
# `exit 0` made a child exit 0 without running its body, and a forged
# BASH_FUNC_python3%% was imported by an unprivileged grandchild.
# BASH_FUNC_* entries cannot be removed with `unset` -- their names are not valid
# identifiers and the environ entry survives (measured) -- so strip them by rebuilding
# the environment once, here. SHELLOPTS/BASHOPTS are readonly and cannot be unset;
# -p already ignores them.
unset BASH_ENV ENV
# Blank the dynamic-loader variables BEFORE anything below runs a binary. The
# `-u` list built further down only cleans the FINAL re-exec's child, but the
# enumerator (`env -0` / `perl`) and `printf` are themselves dynamically linked:
# on Linux a hostile LD_PRELOAD/LD_AUDIT executes inside THOSE processes first,
# and a preloaded enumerator can simply lie about the environment it reports.
# Assignment, not `unset`: `unset` is a shadowable builtin (see the note above),
# while assignment is grammar no exported function can intercept — and an EMPTY
# LD_PRELOAD/LD_AUDIT is inert to the loader, so blanking is as good as removing.
# Scope, stated honestly: this protects the binaries this block runs and every
# descendant. It CANNOT protect the interpreter already executing these lines --
# the loader acted before bash ran its first instruction, which no in-script step
# can undo. DYLD_* is not blanked here (it is a family, not a fixed name); it is
# still carried into the `-u` list below, and macOS ignores DYLD_* for the
# SIP-protected /usr/bin binaries this block invokes.
# Not locals: these arrive EXPORTED from the caller's environment, so assigning
# empty keeps them exported and inert for every child -- hence SC2034 per line.
# shellcheck disable=SC2034
LD_PRELOAD=
# shellcheck disable=SC2034
LD_AUDIT=
# shellcheck disable=SC2034
LD_LIBRARY_PATH=
# Same treatment for the Python loader variables, and for the same reason the LD_*
# trio needs the ASSIGNMENT form rather than the `-u` list below: the re-exec is
# conditional on that list being non-empty, so an environment carrying only
# PYTHONPATH would skip it entirely and hand every `python3 -c` here an attacker
# import path. That is not a theoretical descendant -- the backstop VERDICT
# VALIDATOR is one of those calls, so a forged `sitecustomize.py` runs before the
# code that decides whether a review passed. Measured: a hostile PYTHONPATH
# executed sitecustomize.py ahead of the `-c` body, and a hostile PYTHONUSERBASE
# got its usercustomize.py found, read and executed. Blanking is inert to Python
# for all three (measured), exactly as an empty LD_PRELOAD is inert to the loader.
# PYTHONSTARTUP is deliberately NOT here: measured, it applies only to interactive
# sessions and never to `-c`, so adding it would be hardening with no vector.
# Blanking PYTHONUSERBASE is NOT sufficient on its own: with it empty, site.py
# falls back to deriving the user site directory from $HOME, which this block does
# not strip -- so a hostile HOME still reaches usercustomize.py by a second route
# (measured: it executed). PYTHONNOUSERSITE closes that, because it disables user
# site-packages outright rather than relocating them, so no $HOME value can point
# at anything. It is the one entry here that must be EXPORTED and NON-EMPTY: the
# other three arrive exported already and are being emptied, while this one is
# usually absent and is a flag Python tests for presence, not value. It is
# deliberately absent from the `-u` strip list below -- this is the one Python
# variable that must SURVIVE into every descendant. Measured: ENABLE_USER_SITE
# becomes False, and ordinary stdlib use (json, sys -- all these call sites import)
# is unaffected.
# shellcheck disable=SC2034
PYTHONPATH=
# shellcheck disable=SC2034
PYTHONHOME=
# shellcheck disable=SC2034
PYTHONUSERBASE=
export PYTHONNOUSERSITE=1
# Enumerate NUL-delimited (`env -0`), never newline-delimited. `env` output is NOT one
# line per variable: a value holding an embedded newline followed by text shaped like
# `BASH_FUNC_x%%=...` renders as its own line, and the name parsed out of that PHANTOM
# names no real variable -- so `env -u` strips nothing, the carrier survives the exec,
# the child re-detects the same phantom, and the block re-execs forever. Measured: an
# unbounded exec loop, armed by one ordinary variable, by the very poisoned environment
# this block exists to strip. A NUL can appear in neither an environment name nor a
# value, so NUL-delimited entries are exact and that phantom cannot be constructed.
# The trailing sentinel is the exit-status channel `env -0` otherwise loses through the
# process substitution: `&&` emits it only when env succeeded, and it can only arrive
# LAST. A final entry that is not the sentinel therefore covers BOTH a failed
# enumeration AND a substitution that never opened (no /dev/fd, unwritable TMPDIR).
# Neither may be read as "nothing to strip" -- that skips the clean re-exec and hands
# every descendant the inherited entries -- so both refuse. The count bound stays as a
# backstop against a pathological environment; NUL parsing is already O(n).
_bd803_envclean=()
_bd803_last=
_bd803_count=0
# shellcheck disable=SC2312  # `env -0`'s status is deliberately not read here: the
# sentinel below IS the status channel, and splitting the substitution would
# reintroduce a capture that cannot carry NUL bytes.
while IFS= read -r -d '' _bd803_e; do
  _bd803_last=$_bd803_e
  _bd803_count=$((_bd803_count + 1))
  if [[ ${_bd803_count} -gt 4096 ]]; then
    printf '%s\n' "$0: environment listing too large — refusing to run unprivileged descendants (#803)" >&2
    exit 1
  fi
  # Dynamic-loader variables are stripped alongside the forged functions. Be exact
  # about what this does and does not buy: on Linux the loader honours LD_PRELOAD /
  # LD_AUDIT before bash executes a single instruction, so `-p` cannot protect THIS
  # process — that residual is unreachable from here, and a parent able to set them
  # is the parent, which could as easily have exec'd a different binary outright
  # (the same boundary the shadowable-`exec` note draws). What the strip does buy is
  # that the re-exec'd shell and EVERY descendant start loader-clean, which is the
  # same treatment resolve-cli.sh already gives each of its `env -i` children.
  case "$_bd803_e" in
    BASH_FUNC_*|LD_PRELOAD=*|LD_AUDIT=*|LD_LIBRARY_PATH=*|DYLD_*|PYTHONPATH=*|PYTHONHOME=*|PYTHONUSERBASE=*)
      _bd803_envclean+=(-u "${_bd803_e%%=*}") ;;
  esac
# `env -0` is GNU; BSD/older macOS `env` rejects it and exits non-zero having
# written nothing, which would refuse to start every hardened entry point on a
# platform this repo explicitly supports (bash 3.2 is the macOS default). perl is
# the fallback because it is already the portable stand-in `_portable_timeout`
# relies on, and %ENV is read straight from environ, so a BASH_FUNC_x%% key —
# not a valid shell identifier — is still visible to it. If BOTH are unavailable
# the sentinel never arrives and the entry point refuses, which is the correct
# direction: unknowable environment, no unprivileged descendants.
#
# The perl arm is itself environment-steerable, and it is reached with the hostile
# environment still in place: PERL5OPT/PERL5LIB load attacker code BEFORE the
# script runs, and a module that merely exits 0 produces an EMPTY enumeration that
# the outer `&&` still stamps with the sentinel — "nothing to strip", every
# BASH_FUNC_* inherited (measured: 0 bytes, rc 0). Closed twice over: `-T` makes
# perl ignore PERL5LIB/PERLLIB/PERL5OPT outright, the assignment prefixes blank
# them for belt and braces, and the count check after the loop refuses an
# enumeration that returned nothing at all — no real environment is empty, so a
# silent zero is a failure however it was produced.
done < <( { /usr/bin/env -0 2>/dev/null \
            || PERL5OPT='' PERL5LIB='' PERLLIB='' /usr/bin/perl -T -e 'print map { "$_=$ENV{$_}\0" } keys %ENV'; } \
          && /usr/bin/printf 'BD803-ENV-OK\0' )
# -lt 2, not -lt 1: the SENTINEL is itself one of the entries the loop counted, so
# an enumeration that returned nothing at all still arrives here with a count of 1.
# Any real environment carries at least PATH alongside it.
if [[ "$_bd803_last" != "BD803-ENV-OK" || "$_bd803_count" -lt 2 ]]; then
  printf '%s\n' "$0: cannot enumerate the environment — refusing to run unprivileged descendants (#803)" >&2
  exit 1
fi
if [[ ${#_bd803_envclean[@]} -gt 0 ]]; then
  # A FAILED exec must not fall through. Non-interactive bash normally exits when
  # exec cannot run the command, but that behaviour is switchable (`execfail`), and
  # relying on an implicit exit for a security boundary means relying on a shell
  # option to stay off. The realistic failure is E2BIG: every stripped name adds a
  # `-u NAME` argument to an environment that is already large, and past ARG_MAX
  # the exec fails — at which point falling through would run the whole script with
  # exactly the BASH_FUNC_* entries this block exists to remove.
  exec /usr/bin/env "${_bd803_envclean[@]}" "${BASH:-/bin/bash}" -p "$0" "$@"
  printf '%s\n' "$0: cannot re-exec with a rebuilt environment — refusing to run unprivileged descendants (#803)" >&2
  exit 1
fi
unset _bd803_envclean _bd803_e _bd803_last _bd803_count
# BD803-CLEAN-ENV-END
# Main litmus review loop script
# Reads state, runs review, parses results, updates state, handles iteration logic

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
# It overrides --unified in every diff below. The gates never see it (contained-launch.sh re-execs
# through `env -i`), so a marker hash computed with it would not match theirs either.
unset GIT_DIFF_OPTS
# #576: put the system directories FIRST so security-critical tools resolve to the real
# binaries. Privileged mode stops exported FUNCTIONS from being imported, but it leaves
# PATH alone — and PATH is repo-injectable the same way env is (#325 / ADR 0016). A
# planted `git` earlier in PATH could emit benign reviewer-facing output while
# delegating the canonical hash to the real git, minting a marker the fixed-PATH gate
# then accepts for content nobody reviewed.
#
# Prepending rather than replacing is deliberate: the review CLI (codex/agy) and
# the SAST tools legitimately live elsewhere, and pinning PATH outright would break
# their resolution — including the PATH stubs the test fixtures rely on.
#
# SCOPE, stated plainly. This makes the tools whose output the MARKER depends on resolve
# to real binaries: git, and the hash utility, which is resolved to an absolute path in
# a trusted directory anyway (below). It does NOT pin the review CLIs; the resolver does
# that, not this PATH: scripts/lib/resolve-cli.sh refuses a Codex lead inside the
# reviewed checkout (#789), and --run-backstop resolves `claude` through the same check
# (#896).
# What #576 guarantees is narrower and worth stating exactly: a marker cannot be bound
# to a diff the reviewer was not shown.
PATH="/usr/bin:/bin:$PATH"
export PATH
# On macOS /usr/bin/git and /usr/bin/python3 are developer-tools stubs that run whatever
# xcrun lives under DEVELOPER_DIR, which is as repo-injectable as PATH, so the prepend
# above alone still let a planted xcrun answer this script's git (measured). The three
# other review entry points drop it the same way (#816).
unset DEVELOPER_DIR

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



STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
# Constrain to a safe relative name (reject absolute/traversal/unsafe chars) so
# repo-root joins like "$REPO_TOP/$STATE_DIR" resolve to the configured state dir.
case "$STATE_DIR" in ""|-*|/*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
# Re-export the sanitized value so the helper libs this script sources
# (validation.sh, log-metrics.sh, iteration-history.sh, …) — each of which
# re-reads BUSDRIVER_STATE_DIR — inherit the constrained value rather than a raw
# traversal/absolute one reaching their marker/path joins.
export BUSDRIVER_STATE_DIR="$STATE_DIR"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# #847: state, history, lock and lineage ledger live under the repository root — the root the
# PR marker is published under (PR_REPO_TOP below) — from whatever subdirectory this is entered.
_LITMUS_TOP=$(git rev-parse --show-toplevel 2>/dev/null) && cd "$_LITMUS_TOP"
STATE_FILE="$STATE_DIR/litmus-state.md"

# write_terminal_status: persist terminal_status field to $STATE_FILE before exit-1.
# Backward-compatible — interactive /litmus callers see no behavior change.
# Pre-condition: $STATE_FILE is set. If the file or its parent dir is missing
# (early-exit / setup-error paths), create them before writing.
# clear_terminal_status: drop the field at the START of a run, so its presence means
# "THIS run ended" rather than "some run once ended". A resumed loop (status=FAIL,
# operator fixed the findings, ran this script again) otherwise carries the previous
# iteration's terminal_status for the whole of the next review — and a reader that
# treats the field as proof of a finished run would classify a LIVE review as stale.
# No-op when the file or the field is absent.
clear_terminal_status() {
    [[ -f "$STATE_FILE" ]] || return 0
    # Only an ACTIVE loop is ours to touch. An inactive state file (e.g. a completed
    # max_iterations run) belongs to whoever reads it next; this script exits without
    # reviewing in that case, so mutating it would be a side effect of a no-op run.
    # Guarding here — rather than at the call site — is what lets the call sit before
    # the setup steps, which is the whole point: the window this closes is the one
    # BETWEEN deciding to run and the field being cleared.
    # Read `active` through get_yaml_value — the SAME reader the rest of this script
    # uses. An independently stricter parse here made the two disagree about one file:
    # get_yaml_value takes the FIRST declaration, so on a file with `active: true`
    # followed by `active: false` the loop below proceeds on true while a
    # last-declaration parse here saw false and declined to clear — leaving a stale
    # terminal_status in place for the whole run, which is precisely what this function
    # exists to prevent. Agreeing with the consumer matters more than being strict
    # alone; a file with contradictory declarations is refused outright by the
    # dispatcher's own classification, which is where that call belongs.
    local _cts_active
    _cts_active=$(get_yaml_value "active" "$STATE_FILE" 2>/dev/null || echo "")
    [ "$_cts_active" = "true" ] || return 0
    grep -q '^terminal_status:' "$STATE_FILE" || return 0
    # mktemp, not "${STATE_FILE}.tmp.$$": a predictable temp path can be pre-created as
    # a symlink, and then the redirect writes through it and the mv installs it AS the
    # state file. mktemp refuses an existing path and creates with a private mode.
    # Never propagate a non-zero return to the caller: the bare call site below is
    # `clear_terminal_status` with no `||`, and under `set -e` (already on by the time
    # this runs, well after the lock is held) a non-zero return here would abort the
    # whole script — silently, with no diagnostic, and with terminal_status left
    # uncleared. That is the exact wedged-state condition this change exists to
    # remove. mktemp failing is reported and treated as "leave the field in place"
    # rather than fatal; `grep -v` finding nothing to keep (every line in the file
    # matched `^terminal_status:`, which `grep -v` reports as exit 1) is treated as
    # "nothing to write back", not an error.
    local tmp
    tmp=$(mktemp "${STATE_FILE}.XXXXXX") || {
        echo "⚠️  clear_terminal_status: mktemp failed in $(dirname "$STATE_FILE"); leaving terminal_status in place" >&2
        return 0
    }
    # `set -e` is suspended only for the `if` CONDITION, not for its body — so an
    # unguarded `mv` here would abort the run on failure (read-only dir, cross-device
    # rename, a directory installed at STATE_FILE), which is the exact fatal-abort this
    # function promises never to do. Guard it like the mktemp above: report, keep the
    # field, carry on.
    # Every command on these paths is guarded, `rm -f` included: `rm -f` still fails on
    # an unlink it is not permitted to make (an unwritable directory, an immutable
    # flag), and an unguarded failure here aborts under `set -e` exactly as an
    # unguarded `mv` would — for a temp file whose loss is not worth a dead review.
    if grep -v '^terminal_status:' "$STATE_FILE" > "$tmp"; then
        mv "$tmp" "$STATE_FILE" || {
            echo "⚠️  clear_terminal_status: mv into $STATE_FILE failed; leaving terminal_status in place" >&2
            rm -f "$tmp" || true
        }
    else
        rm -f "$tmp" || true
    fi
    return 0
}

write_terminal_status() {
    local status="$1"
    case "$status" in
        review_findings|stall|max_iterations|infra_failure|setup_error|too_large|pr_branch_cap) ;;
        *) printf 'write_terminal_status: invalid %s\n' "$status" >&2; return 1 ;;
    esac
    # #1259: an inactive pr_branch_cap state is final. A sub-command failing on it (setup_error)
    # must not replace that status, or the next plain run would take the inactive exit 0.
    # Frontmatter only, as get_yaml_value reads it: a body line must not decide this.
    local _fm=""
    [[ -f "$STATE_FILE" ]] && _fm=$(awk '/^---$/ { n++; if (n == 2) exit; next } n == 1' "$STATE_FILE" 2>/dev/null || true)
    if printf '%s\n' "$_fm" | grep -Eq '^terminal_status:[[:space:]]*"?pr_branch_cap"?[[:space:]]*$' \
       && ! printf '%s\n' "$_fm" | grep -m1 -E '^active:' | grep -Eq '^active:[[:space:]]*"?true"?[[:space:]]*$'; then
        printf 'write_terminal_status: kept pr_branch_cap (not %s)\n' "$status" >&2
        return 0
    fi
    mkdir -p "$(dirname "$STATE_FILE")"
    [[ -f "$STATE_FILE" ]] || touch "$STATE_FILE"
    # Same mktemp reasoning as clear_terminal_status above: a predictable
    # "${STATE_FILE}.tmp.$$" can be pre-created as a symlink, and every branch below
    # ends in `mv "$tmp" "$STATE_FILE"`. Pre-existing pattern, fixed here rather than
    # left as the one writer still carrying it.
    local tmp
    tmp=$(mktemp "${STATE_FILE}.XXXXXX") || return 1
    if grep -q '^terminal_status:' "$STATE_FILE"; then
        # Update existing field in-place (works on macOS BSD sed and GNU sed)
        sed -E "s/^terminal_status:.*/terminal_status: \"${status}\"/" "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
    elif grep -q '^---$' "$STATE_FILE"; then
        # Insert before the closing --- so frontmatter readers (get_yaml_value)
        # can parse the field. Uses the second occurrence of ^---$ as the insert point.
        # If count never reaches 2 (unclosed/single---- frontmatter from a prior crash),
        # fall back to the else-branch wrapping so the field is never silently dropped.
        local _inserted=0
        awk -v val="terminal_status: \"${status}\"" '
            /^---$/ { count++ }
            count == 2 && /^---$/ { print val; inserted=1 }
            { print }
            END { exit (inserted ? 0 : 1) }
        ' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE" && _inserted=1 || true
        if [[ "$_inserted" -eq 0 ]]; then
            { printf -- '---\nterminal_status: "%s"\n---\n' "$status"; cat "$STATE_FILE"; } > "$tmp" \
                && mv "$tmp" "$STATE_FILE"
        fi
    else
        # No frontmatter — wrap the file content in frontmatter and add field.
        { printf -- '---\nterminal_status: "%s"\n---\n' "$status"; cat "$STATE_FILE"; } > "$tmp" \
            && mv "$tmp" "$STATE_FILE"
    fi
}

# Take the review lock for the lifetime of this run — BEFORE every subcommand branch,
# not just the review path. All of them write litmus-state.md: --auto-pr-review runs
# a plain `init-review-loop.sh` (#847: never --force), and --write-pr-marker and --run-backstop each call
# write_terminal_status on failure. Acquiring after any one of them would let that
# branch mutate the state file out from under a review that already owns the lock, and
# fail only once the damage was done. "Every writer takes the lock" has to mean every
# entry point, or it means nothing.
#
# This lock is also the only thing that lets another reader distinguish "a review is in
# flight" from "a review died". Released via the EXIT trap on every path.
#
# `|| _LOCK_RC=$?`, not a bare call: this script runs under `set -e`, so a bare
# `review_lock_acquire` returning non-zero aborts here and the diagnostics below never
# print. The refusal would still happen — silently, with no way for the operator to
# learn that a concurrent review is the reason.
# shellcheck source=lib/review-lock.sh
source "$SCRIPT_DIR/lib/review-lock.sh"
_LOCK_RC=0
review_lock_acquire || _LOCK_RC=$?
if [ "$_LOCK_RC" = "2" ]; then
  echo "❌ Cannot use the litmus state directory: $STATE_DIR" >&2
  echo "   The lock could not be created: $(review_lock_path)" >&2
  echo "   Inspect that path — a file or directory may already occupy it, a stale" >&2
  echo "   symlink may point at an unreadable target, or the directory may reject" >&2
  echo "   symlink creation." >&2
  exit 1
fi
if [ "$_LOCK_RC" != "0" ]; then
  echo "❌ Another litmus review holds the review lock in $STATE_DIR" >&2
  echo "   Owner: pid $(review_lock_owner) ($(review_lock_owner_state))" >&2
  echo "   Lock:  $(review_lock_path)" >&2
  echo "" >&2
  echo "   If the owner is running, wait — two reviews share one state file." >&2
  echo "   If it is NOT running, that review was killed; the lock is an orphan." >&2
  echo "   Remove it yourself: rm -f $(review_lock_path)" >&2
  echo "   (Reclaiming it automatically cannot be made race-free in shell; see" >&2
  echo "    lib/review-lock.sh for why a human does it.)" >&2
  exit 1
fi
# Neutralise any INHERITED value before the trap can act on it. The trap unlinks
# this path on every exit path, including ones taken long before the capture block
# sets it, so an exported _INDEX_SNAPSHOT would turn the cleanup into a delete of
# an attacker-chosen writable file. Env is repo-injectable (#325 / ADR 0016).
_INDEX_SNAPSHOT=""
# The diff-capture temps join the trap for the same reason: several guarded exits sit
# between their creation and their explicit removal.
_diff_tmp=""
_diff_rc_file=""
# Same blanking, same reason, for the exclusion snapshots the trap also unlinks: they
# are created mid-run, and `source "$EXCL_LOGIC_SOURCE"` or the sentinel append can
# exit under `set -e` before the in-flow cleanup, leaking private temp files.
EXCL_POLICY_PINNED_TMP=""
EXCL_LOGIC_PINNED_TMP=""
# Same blanking, same reason, for the backstop capture file: it is created inside the
# retry loop and several guarded exits (timeout, budget spent) sit between its
# creation and its explicit removal. Same for the prompt file handed to stdin.
_bs_out=""
_bs_in=""
# Paths whose unlink FAILED. They cannot be left in $_bs_out/$_bs_in: those are
# reassigned by the next attempt's mktemp, which would drop the un-removed path
# and leak a private prompt or captured response past the trap. Append instead.
_bs_leaked=()
# How long `_bs_reap_group` will wait between its TERM and its KILL, in seconds.
# A NAMED constant because two distant places need the same number and drifted
# once already: the grace loop below, and the teardown reserve subtracted from
# each attempt's budget (#823 round 7). Declared at top level, beside `_bs_pid`
# and for the same reason -- the EXIT trap calls the reap, and a `set -u` fault
# in a trap loses the cleanup the trap exists to perform.
_BS_REAP_GRACE_S=8
# The backstop wrapper's pid, doubling as a process-GROUP handle. Declared HERE,
# before the traps below are installed, so a signal arriving at ANY point -- including
# before the first dispatch -- finds the variable defined rather than unbound.
_bs_pid=""
# What the EXIT trap is still ALLOWED to do with `_bs_pid`, which is not the same
# question as whether the handle is set. Two distinct hazards meet here and a
# single variable cannot express both:
#   * while `wait` is outstanding the pid is genuinely ours -> `leader`, and the
#     pid may be signalled directly (the only way to reach the perl arm).
#   * once `wait` returns the pid is RELEASED -> `group`. Signalling it could hit
#     whatever the kernel has since given that pid to. But the GROUP handle stays
#     valid and must still be reaped, because a fatal signal can arrive DURING the
#     post-wait reap, and dropping the handle there would leave the straggler group
#     alive holding the capture.
# So the handle survives the whole dispatch and only the PERMISSION narrows.
_bs_mode=group

# Reap the process group the backstop wrapper leads. ONE implementation, shared by
# the post-dispatch reap and by the EXIT cleanup, so the two cannot drift.
#
# No-op unless there is genuinely something alive: an empty handle returns
# immediately, and `kill -0` is probed before any signal is sent, so a healthy
# dispatch signals nothing and adds no latency. TERM first, then a grace of
# $_BS_REAP_GRACE_S seconds, then
# KILL -- a descendant mid-flush of the CLI transcript gets to finish.
#
# Signals a GROUP as well as the leader pid -- which handle does the work differs
# per arm, and the body says which. The group matters because the writer is
# typically a grandchild, and on the normal path the direct child has already
# been reaped by the time this runs.
#
# $2 says whether the LEADER PID is still ours to signal:
#   group  (default) -- `wait` has already reaped the leader, so its pid is
#                       RELEASED. Signal the GROUP ONLY. A pid-directed signal
#                       here could name a stranger the kernel has since given
#                       that pid to, which is a far wider window than the group
#                       probe carries (that one additionally needs the new owner
#                       to have become a group leader).
#   leader           -- `wait` has NOT returned, so the pid is still held by our
#                       own child and is safe to signal directly. This is the
#                       cancellation path, and it is the ONLY way to reach the
#                       perl arm: perl does not setpgrp itself -- only its
#                       fork()ed CHILD does -- so perl stays in the SCRIPT's own
#                       group and "-$_p" names nothing there. Perl carries a TERM
#                       handler that reaps its child group before exiting, so the
#                       single pid-directed signal collapses that tree too.
_bs_reap_group() {
  local _p="${1:-}" _mode="${2:-group}"
  [[ -n "$_p" ]] || return 0
  # Alive check. In `leader` mode it spans both handles, because the two arms leave
  # different things behind: coreutils leaves a GROUP (the leader is inside it),
  # perl leaves only the LEADER. In `group` mode it probes the GROUP ONLY -- the
  # pid is released there, so probing it could both read a stranger as "alive" and
  # hold the grace loop open for the full 8s on that stranger. Nothing alive ⇒ no
  # signals sent, no latency added to a healthy dispatch.
  _bs_alive() {
    if [[ "$2" == leader ]]; then
      kill -0 "$1" 2>/dev/null || kill -0 -- "-$1" 2>/dev/null
    else
      kill -0 -- "-$1" 2>/dev/null
    fi
  }
  _bs_alive "$_p" "$_mode" || return 0
  kill -TERM -- "-$_p" 2>/dev/null || true
  [[ "$_mode" == leader ]] && kill -TERM "$_p" 2>/dev/null
  # The grace must OUTLAST the perl arm's own escalation, not merely be "long
  # enough to be polite". On that arm the TERM above is delivered to perl, whose
  # handler then spends up to 50 x 0.1s waiting for its child group before it
  # KILLs and reaps. A 2s grace here would KILL perl in the middle of that,
  # leaving the very child group the handler was about to collapse -- turning the
  # reap into the orphan it exists to prevent. 8s clears perl's 5s with margin.
  # Nothing waits this long on a healthy run: the loop returns the moment both
  # handles are dead, so the cost is paid only by something actively resisting
  # TERM.
  # Bash arithmetic, never `seq`: an external command here would make the grace
  # depend on PATH, and a loop that silently runs ZERO iterations degrades to an
  # immediate KILL -- precisely the orphan-making behaviour the grace prevents.
  local _i
  for (( _i = 0; _i < _BS_REAP_GRACE_S * 5; _i++ )); do
    _bs_alive "$_p" "$_mode" || return 0
    sleep 0.2
  done
  kill -KILL -- "-$_p" 2>/dev/null || true
  [[ "$_mode" == leader ]] && kill -KILL "$_p" 2>/dev/null
  return 0
}

# INHERITED-ENVIRONMENT CLASS (#847). The EXIT trap below runs on EVERY exit path — including
# early ones, long before any of these are assigned — and it reads each of them as
# "${VAR:-}". Until the assignment that is whatever the ENVIRONMENT put there, and the gate
# env scrub does not clear these names, so a caller could hand this script a path to unlink,
# a pid to signal, or a flag that disarms the watchdog stop. Clearing them HERE, before the
# trap exists, is the whole-class fix: the trap can only ever act on values this script
# itself chose. Enumerated from the trap line and _orphan_watch_stop, not from the two names
# a review happened to reach — and the list is deliberately wider than the paths:
#   unlink   _REVIEW_OUT_FILE _INDEX_SNAPSHOT EXCL_POLICY_PINNED_TMP EXCL_LOGIC_PINNED_TMP
#            _diff_tmp _diff_rc_file _bs_out _bs_in _bs_leaked _ORPHAN_WATCH_HANDOFF
#            _BD_BROKER_HANDOFF (#901 — also WRITTEN by _execute_codex, which is why
#            resolve-cli.sh resets it at source time as well) and _BD_CODEX_PROMPT_FILE
#            (#930 — same pattern, the staged Codex prompt)
#   signal   _bs_pid (with _bs_mode choosing group vs pid) and _ORPHAN_WATCH_PID
#   disarm   _REVIEW_PID — non-empty means "a review is outstanding", which SKIPS the
#            watchdog stop, so an inherited value silently disables containment
# A new name added to that trap must be added here too; that is the maintenance cost of
# having one place to look instead of eight.
unset _REVIEW_OUT_FILE _INDEX_SNAPSHOT EXCL_POLICY_PINNED_TMP EXCL_LOGIC_PINNED_TMP \
      _diff_tmp _diff_rc_file _bs_out _bs_in _bs_leaked _bs_pid _bs_mode _REVIEW_PID \
      _ORPHAN_WATCH_PID _ORPHAN_WATCH_HANDOFF _BD_BROKER_HANDOFF _BD_CODEX_PROMPT_FILE

# #803: compose the review-lib staging cleanup into THIS script's own EXIT handler.
# resolve-cli.sh deliberately refuses to install its own EXIT trap when the sourcing
# script already owns one -- replacing it would silently drop the cleanup below --
# so the owner of the trap has to call it, or the ~250KB staged copy is left in
# TMPDIR on every run and accumulates without bound.
trap '_bs_reap_group "${_bs_pid:-}" "${_bs_mode:-group}"; review_lock_release || true; [ -z "${_REVIEW_PID:-}" ] && declare -F _orphan_watch_stop >/dev/null && _orphan_watch_stop; rm -f "${_REVIEW_OUT_FILE:-}" 2>/dev/null; rm -f "${_INDEX_SNAPSHOT:-}" "${EXCL_POLICY_PINNED_TMP:-}" "${EXCL_LOGIC_PINNED_TMP:-}" "${_diff_tmp:-}" "${_diff_rc_file:-}" "${_bs_out:-}" "${_bs_in:-}" ${_bs_leaked[@]+"${_bs_leaked[@]}"} 2>/dev/null || true; declare -F _bd803_cleanup_review_lib_exec >/dev/null && _bd803_cleanup_review_lib_exec || true' EXIT
# The backstop reap and lock release stay FIRST (reap before any unlink — test-pr-dual-voice
# pins that order); the #847 watchdog stop follows them, and the watchdog never touches the lock.
# The `[ -z "${_REVIEW_PID:-}" ]` guard on the watchdog stop is load-bearing, not tidiness.
# The `_bs_reap_group` in this trap reaps the BACKSTOP ("$_bs_pid"), never the review
# dispatch — so for a review the trap contained nothing and merely DISARMED the one thing
# that would. On a catchable pid-directed signal (TERM/INT/HUP) bash runs this trap, which
# is why a cancelled review was left unowned while a SIGKILLed one was contained: SIGKILL
# runs no trap, so the watchdog survived and reaped. Measured before the guard: -15 orphaned
# the review 3/3, -9 orphaned it 0/3. A non-empty _REVIEW_PID means `wait` has not returned,
# so the review is still outstanding and its watchdog MUST outlive this cleanup.
# No separate TERM/INT/HUP traps: bash runs the EXIT trap when it is killed by an
# untrapped fatal signal, so a cancelled run reaches this handler. Measured
# on both /bin/bash 3.2.57 (the `/bin/bash -p` the dispatcher invokes) and bash
# 5.3.15 -- the EXIT trap fired in both. Adding signal traps that only re-enter the
# same handler would be redundancy, not defence; the test suite asserts the
# behaviour rather than the trap list, so a bash that ever broke this would fail
# loudly instead of silently losing the reap.

# #790: every marker publication stamps a fresh generation token beside the marker.
# The delayed builtin writer (write-review-marker.sh) snapshots that token at exit 3
# and refuses to publish if it has moved since — which is what stops it clobbering a
# marker another run published while its agent was still thinking. Comparing marker
# CONTENT cannot do that job: a republication of byte-identical content is invisible
# to a digest (ABA).
#
# Stamp FIRST, write the marker second. A crash between the two leaves a moved token
# in front of an old marker, which the delayed writer reads as "somebody published"
# and refuses — the fail-CLOSED direction. Marker-first inverts that into a clobber.
#
# NOT an authorization artifact: forging it only toggles a liveness refusal, exactly
# like the baseline it is compared against. Every caller below holds the review lock
# for the lifetime of its run, and the builtin writer takes that same lock, so the
# stamp and the marker write are serialized against every other publisher.
#
# The unlink before the redirect is not tidiness: `>` FOLLOWS a symlink sitting at the
# path and truncates its target, and the state dir is repo-controlled, so a committed
# link could aim this write at any file the operator can write. Unlinking first means
# we always create our own regular file — the same reasoning applies to the baseline
# write at exit 3 and to the builtin writer's own stamp.
publish_marker_gen() {
  local _gen_nonce
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  _gen_nonce=$(mktemp -u "genXXXXXXXX" 2>/dev/null || printf 'g%s%s' "$RANDOM" "$RANDOM")
  rm -f "$STATE_DIR/litmus-marker-gen.local"
  printf '%s-%s-%s\n' "$$" "$(date +%s)" "${_gen_nonce##*/}" > "$STATE_DIR/litmus-marker-gen.local"
}

# Children that take the lock themselves — init-review-loop.sh, invoked directly below
# and again from the loop — must see this lock as theirs, not deadlock against it.
review_lock_export_owner

# Load metrics persistence
# shellcheck source=lib/log-metrics.sh
source "$SCRIPT_DIR/lib/log-metrics.sh"

# Load single-pass prompt renderer (bash ≥5.2 `&`-in-replacement fix + injected
# values can't shadow later placeholders, #393)
# shellcheck source=lib/inject.sh
source "$SCRIPT_DIR/lib/inject.sh"

# ── PR-mode dual-voice artifact contract ──────────────────────────────
# Both artifacts gate `gh pr create` in PR mode and are protected in
# pre-implementation-gate.sh MARKER_FILES. The backstop verdict is written ONLY
# by --run-backstop (a captured `claude -p` dispatch → the internal
# _persist_backstop_verdict writer; no public writer subcommand — this removes the
# honest-path retype forge, #350, though a Bash-holding dispatcher can still forge:
# accepted ADR 0006 residual); the Codex-lead verdict is written ONLY inline on an
# actual Codex PASS (no subcommand — see write_codex_lead_verdict);
# --write-pr-marker emits the final marker once BOTH artifacts verify. Keep this
# contract in sync with pre-pr-gate.sh and post-pr-consume-marker.sh. See ADR 0006.
#
# Repo-root anchored (no cwd drift): the pre-PR gate resolves the worktree top
# via `git -C "${TARGET_DIR:-.}" rev-parse --show-toplevel` and reads
# "$REPO_DIR/$STATE_DIR/...". If litmus runs from a subdirectory and writes a
# relative "./.claude/...", the gate would never find the artifacts. Anchor all
# PR artifacts + the marker to "$PR_REPO_TOP/$STATE_DIR" so both sides agree.
PR_REPO_TOP="$(git rev-parse --show-toplevel 2>/dev/null || echo .)"
PR_STATE_DIR="$PR_REPO_TOP/$STATE_DIR"
PR_BACKSTOP_VERDICT_FILE="$PR_STATE_DIR/pr-backstop-verdict.local.json"
PR_CODEX_LEAD_FILE="$PR_STATE_DIR/pr-codex-lead.local.json"
PR_REVIEW_MARKER_FILE="$PR_STATE_DIR/pr-review-passed.local"
PR_BACKSTOP_MAX_AGE="${LITMUS_PR_BACKSTOP_MAX_AGE:-3600}"

# compute_pr_diff_hash <base-ref>
# FAIL-CLOSED sha256 of the PR diff (base...HEAD). Byte-identical to the existing
# pre-pr-gate.sh / pr-review-passed.local computation (plain `git diff` +
# `printf '%s'` capture) so the trusted writer and the gate verifier agree.
# Echoes the 64-hex hash on stdout; returns nonzero with NO output if the
# base/merge-base is missing or the diff is empty (never emit a hash for a
# missing base — that would fail open).
# #438: pin the diff to a deterministic form so an operator's git config cannot
# make the writer's bytes diverge from the gate's (irreproducible false block).
#   -c color.ui=never       — no ANSI color codes in the diff body
#   -c core.quotePath=false — stable non-ASCII path rendering
#   --no-ext-diff           — ignore a diff.external driver. NOT `-c diff.external=`:
#     an empty external command makes git try to exec "" and `external diff died`
#     → EMPTY diff → wrong hash. --no-ext-diff is the flag that disables it.
#   --no-textconv           — ignore a .gitattributes `diff.<driver>.textconv`
#     filter, which --no-ext-diff does NOT cover and which can otherwise rewrite
#     or fail the hashed bytes.
# Must stay byte-identical to pre-pr-gate.sh's CURRENT_HASH computation (same formula).
compute_pr_diff_hash() {
  # $2 (optional) pins the branch tip: #576 — resolving HEAD afresh here while the
  # caller reviewed a specific commit lets the marker describe a different snapshot.
  local base="$1" tip="${2:-HEAD}" mb _d _rc
  [[ -z "$base" ]] && return 1
  # Resolve the tip to a SHA once. Both git invocations below MUST name the same two
  # commit objects, or the emptiness probe and the hashed bytes could describe
  # different snapshots.
  tip=$(git rev-parse --verify "$tip" 2>/dev/null) || return 1
  mb=$(git merge-base "$base" "$tip" 2>/dev/null) || return 1
  [[ -z "$mb" ]] && return 1
  # --full-index: a binary change is distinguished ONLY by its `index` line, which is a
  # 7-char abbreviation by default — two distinct blobs sharing a chosen prefix would
  # reuse the same reviewed-diff binding. MUST stay byte-identical to the pre-PR gate's
  # own hash (hooks/gate-scripts/pre-pr-gate.sh), which is the PR-mode analogue of the
  # commit-mode four-site coupling: change one without the other and every PR marker
  # stops matching.
  # Select by availability, never `a || b` in one pipe: if sha256sum consumes part (or
  # all) of stdin and then fails, shasum hashes only the unread remainder — after full
  # consumption that is the constant empty-stream digest, which would collapse every PR
  # authorization hash onto one value. Commit mode and the gate both select this way.
  # Absolute path in a trusted system dir — see the marker-hash resolver below for why
  # `command -v` plus a prepended PATH is not enough (macOS keeps sha256sum in /sbin).
  local _hash_cmd _d
  _hash_cmd=()
  for _d in /usr/bin /bin /sbin /usr/sbin; do
    if [ -x "$_d/sha256sum" ]; then _hash_cmd=("$_d/sha256sum"); break; fi
    if [ -x "$_d/shasum" ]; then _hash_cmd=("$_d/shasum" -a 256); break; fi
  done
  [ ${#_hash_cmd[@]} -eq 0 ] && return 1
  # Never materialise the canonical diff in a shell variable. The reviewer's view is
  # size-capped; this stream is not, so an excluded multi-megabyte text file — or binary
  # content forced to text by a committed .gitattributes rule — would sit entirely in
  # this process's memory. Ask git the emptiness question with --quiet, then stream the
  # bytes straight into the hash utility. `git diff --quiet` exits 0 for "no
  # differences", 1 for "differences found", >1 for a real failure; only 1 may proceed,
  # because collapsing 1 and >1 would read a git error as a non-empty diff.
  # MUST stay byte-identical to the pre-PR gate, which now streams the same way — a
  # command substitution strips trailing newlines and a stream does not, so switching
  # one side alone would silently stop every PR marker from matching.
  _rc=0
  git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --quiet --no-ext-diff --no-textconv --full-index --ignore-submodules=none "${mb}...${tip}" 2>/dev/null || _rc=$?
  [[ "$_rc" -ne 1 ]] && return 1
  # `pipefail` is set, so a git failure part-way through the stream fails the whole
  # pipeline rather than emitting a digest of a truncated diff.
  git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff --no-textconv --full-index --ignore-submodules=none "${mb}...${tip}" 2>/dev/null | "${_hash_cmd[@]}" | cut -d' ' -f1
}

# resolve_pr_base_branch: the base branch for PR mode, as a full ref: git would read a short
# origin/main as a local branch or tag of that name first (#1625). pre-pr-gate.sh does the same.
# LITMUS_PR_BASE may leave out origin/ (main → origin/main, feature/foo → origin/feature/foo).
resolve_pr_base_branch() {
  local b="${LITMUS_PR_BASE:-}"
  if [ -n "$b" ]; then
    b="refs/remotes/origin/${b#origin/}"
  else
    b=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null || echo "refs/remotes/origin/main")
  fi
  printf '%s' "$b"
}

# read_artifact_field <file> <jq-path>  — small JSON field reader (jq → python3).
_read_artifact_field() {
  local f="$1" path="$2"
  [ -f "$f" ] || return 1
  if command -v jq >/dev/null 2>&1; then
    # -e: empty/false output → nonzero exit (fail-closed on a missing field).
    # -r: RAW output — a string field like .status prints as `PASS` (UNQUOTED),
    # so the `[ "$status" = "PASS" ]` check below matches. Do NOT drop -r, or
    # strings come back as `"PASS"` and every artifact is wrongly rejected.
    jq -er "$path // empty" "$f" 2>/dev/null
  else
    python3 -c 'import json,sys
try:
    d=json.load(open(sys.argv[1]))
    for k in sys.argv[2].strip(".").split("."):
        d=d[k]
    print(d)
except Exception:
    sys.exit(1)' "$f" "$path" 2>/dev/null
  fi
}

# verify_pr_artifact <file> <expected_diff_hash> — fail-closed freshness/PASS check.
# Returns 0 only if the artifact exists, parses, status==PASS, diff_hash matches
# the expected current hash, and ts is within PR_BACKSTOP_MAX_AGE.
verify_pr_artifact() {
  local f="$1" expected="$2" status hash ts now age
  [ -f "$f" ] || return 1
  status=$(_read_artifact_field "$f" ".status") || return 1
  [ "$status" = "PASS" ] || return 1
  hash=$(_read_artifact_field "$f" ".diff_hash") || return 1
  [ "$hash" = "$expected" ] || return 1
  ts=$(_read_artifact_field "$f" ".ts") || return 1
  case "$ts" in ''|*[!0-9]*) return 1 ;; esac
  now=$(date +%s)
  age=$(( now - ts ))
  [ "$age" -ge 0 ] && [ "$age" -le "$PR_BACKSTOP_MAX_AGE" ] || return 1
  return 0
}

# write_codex_lead_verdict <reviewed_diff_hash>: trusted writer for
# pr-codex-lead.local.json. Records the Codex lead's clean PASS bound to the diff
# hash the lead ACTUALLY reviewed (captured BEFORE the review ran — see
# PR_REVIEWED_DIFF_HASH), NOT a hash re-derived at write time. The review takes
# minutes; if HEAD or the PR base moves in that window, binding to the reviewed
# hash keeps the artifact tied to what Codex saw, and the gate (which re-derives
# at gate time) then correctly rejects the now-stale state. Atomic mktemp+mv.
# Returns nonzero on a missing/empty hash (fail-closed — no unbound artifact).
# Only ever called inline on an actual Codex PASS — there is deliberately NO
# standalone subcommand, so a PASS lead artifact cannot be forged without a review.
write_codex_lead_verdict() {
  local hash="$1" now tmp cyc=""
  [ -n "$hash" ] || return 1
  now=$(date +%s)
  mkdir -p "$PR_STATE_DIR" || return 1
  tmp=$(mktemp "${PR_STATE_DIR}/.pr-codex-lead.XXXXXX") || return 1
  # #847: name the cycle this PASS belongs to. A7b removes the state file, so after it this
  # artifact is the only evidence left that a minted cycle owes A8 its completion — which is
  # what lets --write-pr-marker tell a LOST ledger from a genuinely pre-ledger checkout.
  # Minted ids are hex; anything else is recorded as no cycle rather than interpolated.
  case "${CYCLE_ID:-}${LINEAGE_ID:-}" in
    "" | *[!0-9a-f]*) cyc="" ;;
    *) cyc=$(printf ',"cycle_id":"%s","lineage_id":"%s"' "$CYCLE_ID" "$LINEAGE_ID") ;;
  esac
  printf '{"status":"PASS","model":"codex","diff_hash":"%s","ts":%s%s}\n' "$hash" "$now" "$cyc" > "$tmp" \
    || { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$PR_CODEX_LEAD_FILE" || { rm -f "$tmp"; return 1; }
  return 0
}

# --write-pr-marker: Final PR gate marker writer (dual-voice enforced).
# Called by Claude ONLY after BOTH deep-review voices have produced fresh,
# diff-bound PASS artifacts:
#   • pr-codex-lead.local.json       — the Codex xhigh lead's clean verdict
#   • pr-backstop-verdict.local.json — the read-only Opus security/bugs backstop
# This is the ONLY legitimate path to write pr-review-passed.local because the
# PreToolUse hook blocks direct writes/redirects to marker files (and to both
# artifacts). The hook doesn't inspect what runs inside scripts, so this writer
# bypasses it — and in exchange it FAILS CLOSED unless BOTH artifacts are fresh
# PASS with a diff_hash matching the current base...HEAD. A backstop PASS alone,
# a stale/forged artifact, or a skipped Codex lead all leave the gate unsatisfied.
if [[ "${1:-}" == "--write-pr-marker" ]]; then
  DIFF_HASH=$(compute_pr_diff_hash "$(resolve_pr_base_branch)") || {
    echo "❌ Cannot compute PR diff hash (missing base / empty diff) — refusing to write marker" >&2
    write_terminal_status setup_error
    exit 1
  }
  if ! verify_pr_artifact "$PR_CODEX_LEAD_FILE" "$DIFF_HASH"; then
    echo "❌ Codex lead artifact missing/stale/FAIL — refusing PR marker" >&2
    echo "   Need fresh status:PASS in $PR_CODEX_LEAD_FILE with diff_hash ${DIFF_HASH:0:12}..." >&2
    echo "   Re-run the Codex deep review (PR mode) before writing the marker." >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! verify_pr_artifact "$PR_BACKSTOP_VERDICT_FILE" "$DIFF_HASH"; then
    echo "❌ Security backstop artifact missing/stale/FAIL — refusing PR marker" >&2
    echo "   Need fresh status:PASS in $PR_BACKSTOP_VERDICT_FILE with diff_hash ${DIFF_HASH:0:12}..." >&2
    echo "   Run the captured read-only backstop and persist its verdict via" >&2
    echo "   run-review-loop.sh --run-backstop before writing the marker." >&2
    write_terminal_status setup_error
    exit 1
  fi
  # #847 A8: both voices verified, so this is the completion the PR cycle's lead PASS still
  # owes — this checkout's newest ledger record being that cycle's pass verdict. It is recorded
  # before the marker is published and bound to the head that verdict reviewed: a completion
  # that cannot be recorded, or names another head, publishes nothing and the cycle stays
  # owed. With no owed cycle the marker is written exactly as before, and nothing is recorded.
  # shellcheck source=lib/iteration-history.sh
  source "$SCRIPT_DIR/lib/iteration-history.sh"
  if ! _OWED=$(ledger_query owed_completion "$(lineage_key || true)"); then
    echo "❌ The lineage ledger $LINEAGE_LEDGER_FILE is unreadable, not a regular file, or corrupt — refusing PR marker" >&2
    write_terminal_status setup_error
    exit 1
  fi
  # A missing or emptied ledger reads as nothing owed, which is only true of a checkout no cycle
  # was ever minted in. Minted identity that survives — the state file's, or the cycle the lead
  # PASS names — must therefore still be in the ledger, or its completion was lost: refuse.
  # shellcheck source=lib/validation.sh
  source "$SCRIPT_DIR/lib/validation.sh"
  _S_CYCLE=$(get_yaml_value "cycle_id" "$STATE_FILE" 2>/dev/null || true)
  case "$_S_CYCLE" in null) _S_CYCLE="" ;; esac
  if [ -n "$_S_CYCLE" ]; then
    _S_LINEAGE=$(get_yaml_value "lineage_id" "$STATE_FILE" 2>/dev/null || true)
    if [ -z "$_S_LINEAGE" ] || [ "$(ledger_query known "$_S_CYCLE" || true)" != "$_S_LINEAGE" ]; then
      echo "❌ $STATE_FILE names cycle $_S_CYCLE, which $LINEAGE_LEDGER_FILE does not hold under lineage '$_S_LINEAGE' — refusing PR marker" >&2
      write_terminal_status setup_error
      exit 1
    fi
  fi
  _LEAD_CYCLE=$(_read_artifact_field "$PR_CODEX_LEAD_FILE" ".cycle_id" || true)
  if [ -z "$_LEAD_CYCLE" ]; then
    # A lead artifact naming NO cycle is the pre-A8 shape: proof written by a checkout that had
    # no ledger identity to name. It was exempt from every check below simply by being empty —
    # an authorization carrying less information asked for less proof — so a legacy artifact
    # could publish over a NEWER identity-bearing cycle that had already FAILed. It is honoured
    # only where its own story holds: a checkout that has minted no cycle at all. An unreadable
    # ledger is not that checkout either, and refuses with it.
    if [ -e "$LINEAGE_LEDGER_FILE" ] && ! ledger_query empty; then
      echo "❌ The Codex lead PASS names no cycle, but $LINEAGE_LEDGER_FILE holds cycles minted in this checkout — refusing PR marker; re-run the PR review so its verdict names the cycle it reviewed" >&2
      write_terminal_status setup_error
      exit 1
    fi
  elif [ "$_LEAD_CYCLE" != "$(printf '%s' "$_OWED" | cut -d' ' -f2)" ]; then
    # The lead PASS names a cycle this ledger does not currently owe. The ONE legitimate case is
    # a REPUBLISH: that cycle already completed and its marker is being written again, unchanged.
    # "Closed" alone used to be enough, and that was the bypass — complete cycle A, then open and
    # FAIL cycle B on the same diff, and A closed record authorized a marker over B verdict,
    # because nothing asked whether A was still what this checkout is doing.
    #
    # So a closed lead cycle republishes only while nothing has moved on: not superseded by a
    # newer cycle for this checkout (the same append-only predicate the builtin handoff uses),
    # born under the key this checkout is on — EQUALITY only, the same rule as the builtin
    # writer: a keyless cycle republished from the keyless checkout that made it is the same
    # checkout, while a keyed cycle from an unprovable one is not, because "" is not that key —
    # and completed at the head being published now. A failed or unreadable query is a refusal.
    _L_KEY=$(ledger_query birth_key "$_LEAD_CYCLE" || true)
    _CUR_KEY=$(lineage_key || true)
    _HEAD_NOW=$(git rev-parse --verify HEAD 2>/dev/null || true)
    if [ "$(ledger_query closed "$_LEAD_CYCLE" || true)" != 1 ] \
       || [ "$(ledger_query superseded "$_LEAD_CYCLE" || echo 1)" != 0 ] \
       || [ "$_CUR_KEY" != "$_L_KEY" ] \
       || [ -z "$_HEAD_NOW" ] || [ "$(ledger_query completion_head "$_LEAD_CYCLE" || true)" != "$_HEAD_NOW" ]; then
      echo "❌ The Codex lead PASS belongs to cycle $_LEAD_CYCLE, which $LINEAGE_LEDGER_FILE neither owes nor can republish — not closed, superseded by a newer cycle, armed in another checkout, or completed at another head. Refusing PR marker" >&2
      write_terminal_status setup_error
      exit 1
    fi
  fi
  _O_CYCLE=""
  if [ -n "$_OWED" ]; then
    read -r _O_LINEAGE _O_CYCLE _O_HEAD <<<"$_OWED"
    # The completion recorded must be the one the lead artifact actually attests. A lead PASS
    # naming a DIFFERENT cycle is not proof for this one, and it used to be enough that
    # something — anything — was owed.
    if [ -n "$_LEAD_CYCLE" ] && [ "$_LEAD_CYCLE" != "$_O_CYCLE" ]; then
      echo "❌ The Codex lead PASS belongs to cycle $_LEAD_CYCLE, but $LINEAGE_LEDGER_FILE owes the completion of cycle $_O_CYCLE — refusing PR marker; that cycle stays owed" >&2
      write_terminal_status setup_error
      exit 1
    fi
    # Supersession is asked on EVERY path that publishes, not only where the lead names a cycle
    # the ledger does not owe. A lead artifact matching the owed cycle used to skip it outright,
    # so a lookup that returned a superseded cycle -- the keyless branch did, until the reader
    # was given the keyed newest-wins rule -- published an older PASS over the newer FAILed
    # review with nothing in the way. The reader is the root fix and makes this unreachable
    # from here; it stays as the fail-CLOSED floor, so no future lookup can reopen the path by
    # naming a cycle this checkout has already moved past. A failed query refuses.
    if [ "$(ledger_query superseded "$_O_CYCLE" || echo 1)" != 0 ]; then
      echo "❌ $LINEAGE_LEDGER_FILE owes the completion of cycle $_O_CYCLE, but a newer cycle for this checkout has superseded it — refusing PR marker; that cycle stays owed" >&2
      write_terminal_status setup_error
      exit 1
    fi
    if [ "$_O_HEAD" != "$(git rev-parse --verify HEAD 2>/dev/null)" ] \
       || ! { ledger_append pass "lineage_id=$_O_LINEAGE" "cycle_id=$_O_CYCLE" "review_basis=pr_dual" "head_sha=$_O_HEAD" \
              && ledger_query usable; }; then
      echo "❌ Could not record the completion of cycle $_O_CYCLE (lead PASS at ${_O_HEAD:0:12}) in $LINEAGE_LEDGER_FILE — refusing PR marker; the cycle stays owed" >&2
      write_terminal_status setup_error
      exit 1
    fi
  fi
  mkdir -p "$PR_STATE_DIR"
  # Marker content = current diff hash. echo (one trailing newline) is
  # byte-identical to the prior writer and to the FAST/short-circuit writers;
  # the gate strips the trailing newline via $() on read.
  echo "$DIFF_HASH" > "$PR_REVIEW_MARKER_FILE"
  echo "✅ PR review marker written — both voices PASS (hash: ${DIFF_HASH:0:12}...)"
  echo "   Next: push, then run gh pr create from this checkout without --head or -R (#1719)."
  # #1259: the state naming the cycle just completed (first publish or republish) is done.
  # Left active, the next init would stop at its active-loop guard and need --force.
  _DONE_CYCLE="${_O_CYCLE:-$_LEAD_CYCLE}"
  # The marker and the pr_dual pass are already recorded: a failed write here is not a failed marker.
  if [ -n "$_DONE_CYCLE" ] && [ "$_S_CYCLE" = "$_DONE_CYCLE" ] \
     && ! set_yaml_value "active" "false" "$STATE_FILE"; then
    _DONE_MAX=$(get_yaml_value max_iterations "$STATE_FILE" 2>/dev/null || true)
    # Only a positive integer is pasted into the command; otherwise it is left for the operator to add.
    case "$_DONE_MAX" in [1-9]|[1-9]*[0-9]) case "$_DONE_MAX" in *[!0-9]*) _DONE_MAX="" ;; esac ;; *) _DONE_MAX="" ;; esac
    # %q: the paths are pasted into a shell, so they must not expand there. init reads only
    # BUSDRIVER_STATE_DIR, so the command names the state dir this cycle lives in.
    _DONE_INIT=$(printf '%q' "$SCRIPT_DIR/init-review-loop.sh")
    _DONE_STATE_DIR=$(printf '%q' "$STATE_DIR")
    printf '%s\n' "⚠️  Cycle $_DONE_CYCLE is complete, but $STATE_FILE could not be marked inactive; the next PR init needs: BUSDRIVER_STATE_DIR=$_DONE_STATE_DIR LITMUS_MODE=pr /bin/bash -p $_DONE_INIT --force${_DONE_MAX:+ $_DONE_MAX}" >&2
    [ -n "$_DONE_MAX" ] || echo "   (add this cycle's max_iterations as the last argument; it could not be read)" >&2
  fi
  exit 0
fi

# NOTE: there is deliberately NO `--write-codex-lead-verdict` subcommand. The
# Codex-lead PASS artifact is written ONLY inline by write_codex_lead_verdict on
# an actual Codex PASS (PR-mode review path below). A standalone subcommand would
# let a status:PASS lead artifact be forged for the current diff without any
# Codex review having run — which --write-pr-marker would then accept as proof of
# the lead voice. Tests seed a lead artifact by writing the JSON directly.

# _persist_backstop_verdict: strict, fail-closed writer for the read-only
# security/bugs backstop verdict artifact (pr-backstop-verdict.local.json).
#
# INTERNAL — there is deliberately NO `--write-backstop-verdict` subcommand. It is
# invoked ONLY from --run-backstop, which pipes it a CAPTURED `claude -p` stdout
# verdict. Removing the public subcommand deletes the EASIEST forge (a documented
# command that took hand-typed PASS JSON) and removes the honest-path retype the
# permission classifier refused. It is NOT a hard boundary: an orchestrator with
# Bash can still `source` this file and call the function directly (accepted ADR 0006
# trusted-dispatcher residual — see the --run-backstop header). Best-effort, not proof.
#
# Reads the verdict JSON on stdin:
#   {"status","model","reviewed_diff_hash",
#    "issues":[{file,line,severity,confidence,category,description[,suggestion]}]}
#
# This is the SOLE producer of the artifact. It:
#   • re-derives the CURRENT diff_hash + ts itself (caller never supplies them);
#   • fails closed (nonzero, no write) on a stale review (reviewed_diff_hash !=
#     current → a commit landed mid-review), malformed JSON, unknown/missing
#     fields, missing/out-of-range confidence, or bad/empty severity|category;
#   • recomputes status from issues — any `high` ⇒ FAIL; an explicit caller FAIL
#     is NEVER overridden to PASS;
#   • writes atomically (mktemp + mv) so the gate never sees a partial artifact.
_persist_backstop_verdict() {
  # Read the agent verdict JSON from stdin up-front (git work below does not touch
  # stdin) so the strict validator can take its PROGRAM on argv and the PAYLOAD on
  # stdin without the two colliding.
  PAYLOAD=$(cat)
  CURRENT_HASH=$(compute_pr_diff_hash "$(resolve_pr_base_branch)") || {
    echo "❌ Cannot compute PR diff hash (missing base / empty diff) — refusing backstop verdict" >&2
    return 1
  }
  # Defense-in-depth: the backstop verdict may only be persisted AFTER a genuine
  # Codex-lead PASS for THIS exact diff. The Codex-lead artifact is written ONLY
  # inline by this script on a real codex run (there is no forge-able subcommand),
  # so requiring it here ties the backstop write to a real review context and
  # blocks a backstop-ONLY forge (write a PASS backstop with no review at all).
  #
  # TCB boundary (accepted residual, ADR 0006): the backstop is a Claude-dispatched
  # read-only subagent, so this writer must take its verdict on stdin and cannot
  # cryptographically prove the agent ran — a trusted dispatcher could still
  # fabricate the agent's findings after a real Codex pass. That residual is
  # inherent to "Claude is the trusted dispatcher" and is accepted by design; this
  # precondition shrinks the surface to "requires a real Codex lead pass first."
  if ! verify_pr_artifact "$PR_CODEX_LEAD_FILE" "$CURRENT_HASH"; then
    echo "❌ No fresh Codex-lead PASS for the current diff — run the PR review (Step 1)" >&2
    echo "   before persisting the backstop verdict. The lead artifact is written only" >&2
    echo "   by a real Codex pass, so the backstop cannot be recorded without one." >&2
    return 1
  fi
  NOW_TS=$(date +%s)
  mkdir -p "$PR_STATE_DIR"
  # Oversize diff → fail closed (never silent-truncate a too-large diff into a
  # PASS). LITMUS_PR_BACKSTOP_MAX_DIFF caps the byte size of the diff handed to
  # the backstop; 0 (default) = no cap. When exceeded, refuse the verdict and
  # tell the operator to split the PR (mirrors Codex's large-diff handling).
  MAX_DIFF="${LITMUS_PR_BACKSTOP_MAX_DIFF:-0}"
  case "$MAX_DIFF" in ''|*[!0-9]*) MAX_DIFF=0 ;; esac
  if [ "$MAX_DIFF" -gt 0 ]; then
    _OVR_MB=$(git merge-base "$(resolve_pr_base_branch)" HEAD 2>/dev/null || true)
    DIFF_BYTES=$(git diff "${_OVR_MB}...HEAD" 2>/dev/null | wc -c | tr -d ' ')
    if [ "${DIFF_BYTES:-0}" -gt "$MAX_DIFF" ]; then
      echo "❌ PR diff ${DIFF_BYTES}B exceeds LITMUS_PR_BACKSTOP_MAX_DIFF=${MAX_DIFF}B — fail-closed" >&2
      echo "   Split the PR into smaller reviewable changes (no silent truncation)." >&2
      printf '{"ts":"%s","event":"pr-backstop-oversize","gate":"pre-pr","diff_bytes":%s,"max":%s}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${DIFF_BYTES:-0}" "$MAX_DIFF" >> "$PR_STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
      return 1
    fi
  fi
  SCHEMA_FILE="$SCRIPT_DIR/../schemas/pr-backstop-verdict.schema.json"
  TMP_VERDICT=$(mktemp "${PR_STATE_DIR}/.pr-backstop-verdict.XXXXXX") || {
    echo "❌ Cannot create temp file for backstop verdict" >&2
    return 1
  }
  # Strict validator (net-new — does NOT reuse the fail-open validation.sh).
  # Emits the final artifact JSON on success; exits nonzero on any violation.
  # Reads the severity/category enums + required fields from the committed schema
  # when readable, else falls back to strict embedded defaults (fail-safe).
  # The program is delivered via -c (argv) and the payload via stdin — they must
  # not collide (a `python3 - <<HEREDOC` would make the heredoc the program AND
  # consume stdin, leaving json.load(stdin) empty → every payload falsely rejected).
  BACKSTOP_VALIDATOR_PY=$(cat <<'PYEOF'
import json, sys

current_hash, now_ts, schema_path = sys.argv[1], int(sys.argv[2]), sys.argv[3]

def reject(msg):
    sys.stderr.write("backstop verdict rejected: %s\n" % msg)
    sys.exit(1)

# Strict defaults — kept in lockstep with pr-backstop-verdict.schema.json.
SEVERITY_ENUM = ["high", "medium", "low"]
CATEGORY_ENUM = ["security", "bug"]
REQUIRED_ISSUE = ["file", "line", "severity", "confidence", "category", "description"]
ALLOWED_ISSUE = REQUIRED_ISSUE + ["suggestion"]
try:
    with open(schema_path) as fh:
        sch = json.load(fh)
    items = sch["properties"]["issues"]["items"]
    SEVERITY_ENUM = items["properties"]["severity"]["enum"]
    CATEGORY_ENUM = items["properties"]["category"]["enum"]
    REQUIRED_ISSUE = items["required"]
    ALLOWED_ISSUE = list(items["properties"].keys())
except Exception:
    pass  # fail-safe: strict embedded defaults already set

try:
    payload = json.load(sys.stdin)
except Exception as e:
    reject("stdin is not valid JSON (%s)" % e)
if not isinstance(payload, dict):
    reject("top-level payload must be a JSON object")

# The caller may ONLY supply these — diff_hash/ts are writer-derived, never
# accepted from stdin. Any other top-level field is a contract violation.
ALLOWED_TOP = {"status", "model", "issues", "reviewed_diff_hash"}
extra = set(payload.keys()) - ALLOWED_TOP
if extra:
    reject("unknown top-level field(s): %s" % ", ".join(sorted(extra)))

reviewed = payload.get("reviewed_diff_hash")
if not isinstance(reviewed, str) or not reviewed:
    reject("missing reviewed_diff_hash")
if reviewed != current_hash:
    reject("stale review: reviewed_diff_hash != current base...HEAD (a commit landed mid-review; re-run)")

status_in = payload.get("status")
if status_in not in ("PASS", "FAIL"):
    reject("status must be PASS or FAIL")

model = payload.get("model")
if not isinstance(model, str) or not model.strip():
    reject("missing model")

issues = payload.get("issues")
if not isinstance(issues, list):
    reject("issues must be an array")

clean = []
any_high = False
for i, it in enumerate(issues):
    if not isinstance(it, dict):
        reject("issue[%d] must be an object" % i)
    for k in it:
        if k not in ALLOWED_ISSUE:
            reject("issue[%d] has unknown field %r" % (i, k))
    for k in REQUIRED_ISSUE:
        if k not in it:
            reject("issue[%d] missing required field %r" % (i, k))
    sev = it["severity"]
    if sev not in SEVERITY_ENUM:
        reject("issue[%d] bad/empty severity %r" % (i, sev))
    cat = it["category"]
    if cat not in CATEGORY_ENUM:
        reject("issue[%d] bad/empty category %r" % (i, cat))
    conf = it["confidence"]
    if isinstance(conf, bool) or not isinstance(conf, int) or conf < 0 or conf > 100:
        reject("issue[%d] confidence must be int 0..100" % i)
    line = it["line"]
    if isinstance(line, bool) or not isinstance(line, int) or line < 0:
        reject("issue[%d] line must be int >= 0" % i)
    if not isinstance(it["file"], str) or not it["file"]:
        reject("issue[%d] file must be a non-empty string" % i)
    if not isinstance(it["description"], str) or not it["description"]:
        reject("issue[%d] description must be a non-empty string" % i)
    out = {
        "file": it["file"], "line": line, "severity": sev,
        "confidence": conf, "category": cat, "description": it["description"],
    }
    if "suggestion" in it:
        if not isinstance(it["suggestion"], str):
            reject("issue[%d] suggestion must be a string" % i)
        out["suggestion"] = it["suggestion"]
    if sev == "high":
        any_high = True
    clean.append(out)

# Recompute status: any high ⇒ FAIL; an explicit caller FAIL is never upgraded.
final_status = "FAIL" if (status_in == "FAIL" or any_high) else "PASS"

artifact = {
    "status": final_status,
    "model": model.strip(),
    "diff_hash": current_hash,
    "ts": now_ts,
    "issues": clean,
}
sys.stdout.write(json.dumps(artifact, separators=(",", ":")) + "\n")
PYEOF
)
  if ! printf '%s' "$PAYLOAD" | python3 -c "$BACKSTOP_VALIDATOR_PY" "$CURRENT_HASH" "$NOW_TS" "$SCHEMA_FILE" >"$TMP_VERDICT"; then
    rm -f "$TMP_VERDICT"
    echo "❌ Backstop verdict rejected (fail-closed) — artifact NOT written" >&2
    return 1
  fi
  chmod 600 "$TMP_VERDICT" 2>/dev/null || true
  # Read once, before it is published: its status and the findings recorded below are one verdict.
  local verdict
  verdict=$(cat "$TMP_VERDICT") && [ ! -d "$PR_BACKSTOP_VERDICT_FILE" ] && mv -f "$TMP_VERDICT" "$PR_BACKSTOP_VERDICT_FILE" || {
    rm -f "$TMP_VERDICT"
    echo "❌ Could not write the backstop verdict to $PR_BACKSTOP_VERDICT_FILE (fail-closed)" >&2
    return 1
  }
  case "$verdict" in    # the validator writes compact JSON, status first
    '{"status":"PASS",'*) FINAL_STATUS=PASS ;;
    '{"status":"FAIL",'*) FINAL_STATUS=FAIL ;;
    *) echo "❌ The backstop verdict has no readable status (fail-closed)" >&2; return 1 ;;
  esac
  echo "✅ Backstop verdict written: status=$FINAL_STATUS (hash: ${CURRENT_HASH:0:12}...)"
  [ "$FINAL_STATUS" = PASS ] || _record_backstop_fail "$verdict"
}

# _record_backstop_fail <verdict> — #1429: the lead PASS removed the state file and left its cycle owed a
# completion, so the commit that fixes a backstop FAIL had no plain way in: commit-mode init
# refuses an owed cycle. Record the FAIL against that cycle; init then retires it as it does a
# lead FAIL, attempts and ceiling kept. Only for the cycle the lead PASS names, owed on the branch
# and at the head this dispatch reviewed ($_BS_KEY, $_BS_OWED, captured before it), and for the
# diff its newest attempt reviewed ($_BS_HASH). A ledger that could not be read is an error.
#
# This adds a record and nothing else. Once recorded, the ledger itself refuses a pr_dual
# completion of the cycle, whatever the artifacts say. A FAIL that is not recorded leaves what it
# always left: the FAIL artifact, the cycle owed, and --run-backstop free to run again (the
# trusted-dispatcher residual of ADR 0006).
_record_backstop_fail() {
  local lineage cycle head fp
  if [ "$_BS_LEDGER" != ok ]; then
    echo "❌ Could not read $LINEAGE_LEDGER_FILE, so the backstop FAIL is not recorded in it. Repair the ledger file and re-run --run-backstop" >&2
    return 1
  fi
  if { [ -z "$_BS_KEY" ] || [ -z "$_BS_LEAD" ]; } && ! ledger_query empty; then
    echo "❌ The backstop FAIL is not recorded: this checkout has no branch key, or the lead PASS names no cycle. On the PR branch, re-run --run-backstop; if that says the same, re-run the PR review from Step 1" >&2
    return 1
  fi
  if [ -z "$_BS_LEAD" ] || [ "${_BS_OWED#* }" != "$_BS_LEAD $REVIEWED_HEAD" ] \
     || [ "$_BS_HASH" != "$REVIEWED_DIFF_HASH" ]; then
    echo "   Not recorded: the lineage ledger shows no cycle of this branch, head and diff owed this lead PASS's completion."
    return 0
  fi
  read -r lineage cycle head <<<"$_BS_OWED"
  fp=$(compute_issue_fingerprint "$1")
  if [ "$fp" = empty ]; then
    echo "   Not recorded in the lineage ledger: the FAIL names no high or medium finding, so cycle $cycle stays owed its completion."
    return 0
  fi
  ledger_backstop_fail "$lineage" "$cycle" "$fp" "$head" "$_BS_KEY" || {
    echo "❌ Could not record the backstop FAIL of cycle $cycle in $LINEAGE_LEDGER_FILE, or could not confirm it. A plain commit-mode init retires the cycle if the record landed; if it refuses, repair the ledger file and re-run --run-backstop" >&2
    return 1
  }
  echo "   Recorded as the FAIL of cycle $cycle. Fix the findings and commit (a plain commit-mode"
  echo "   init retires this cycle), then re-run the PR review from Step 1."
}

# --run-backstop: dispatch the read-only security/bugs backstop as a CAPTURED
# subprocess and persist its verdict WITHOUT the orchestrating model retyping it.
#
# What this fixes (the real #350 pain): on the HONEST path, the backstop verdict
# used to be produced by the model retyping the agent's final message into a public
# --write-backstop-verdict writer — a step the permission classifier correctly
# refused as "the model marking its own required check", which FORCED bypasses. The
# Codex lead never had this problem because this script captures its stdout directly.
# --run-backstop makes the backstop symmetric: it runs `claude -p` and pipes the
# captured stdout to the writer, so a faithful run needs no retype and no bypass.
#
# What this does NOT do (accepted residual — ADR 0006, "Claude is the trusted
# dispatcher"): it does not make forgery impossible. The orchestrator has Bash and
# controls the environment, so it can always fabricate a verdict — source this file
# and call _persist_backstop_verdict directly, stub `claude`/`codex` on PATH, or
# inject via a project CLAUDE.md. This is inherent to "Claude is the trusted
# dispatcher" and applies EQUALLY to the Codex lead. Removing the public writer
# subcommand, pinning the agent path, and confining the subprocess RAISE THE BAR for
# casual forgery and remove the honest-path bypass pressure; they are not a security
# boundary against a hostile dispatcher, which is out of scope for this solo repo.
#
# Read-only confinement (defense-in-depth, best-effort): --tools "Read,Grep,Glob"
# limits the tools that EXIST in the session so Bash/Write/Edit are unavailable
# (--allowedTools only auto-APPROVES); --permission-mode dontAsk denies anything else;
# --setting-sources user + --strict-mcp-config drop the reviewed branch's settings/MCP
# (project CLAUDE.md discovery remains — see the injection note at the dispatch).
# --model opus preserves the cross-model property (Anthropic backstop vs OpenAI lead).
# Fail-closed on any dispatch/parse failure: no artifact ⇒ gate stays blocked.
# No env override for the binary (no CLAUDE_BIN). `claude` is resolved by the same
# trusted resolver that pins the Codex lead (#789 / #896): a binary in the reviewed
# checkout, or a launcher there that leads to one, is refused.
if [[ "${1:-}" == "--run-backstop" ]]; then
  # Run the resolver as a disk-fresh child from this script's own plugin tree, the
  # same trust anchor as AGENT_FILE below, never from a caller-controlled root.
  _BS_RESOLVER="$(cd "$SCRIPT_DIR/../../.." 2>/dev/null && pwd)/scripts/lib/resolve-cli.sh"
  _BS_CLAUDE=$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc "$_BS_RESOLVER" --print-trusted-cli claude 2>/dev/null) || _BS_CLAUDE=""
  if [[ "$_BS_CLAUDE" != /* ]]; then
    echo "❌ backstop: 'claude' is missing from PATH or resolves inside the reviewed checkout — cannot run the independent backstop (fail-closed, #896)" >&2
    exit 1
  fi
  # A `#!/usr/bin/env node` claude would still find `node` on the inherited PATH, so
  # both calls below run under the lead's dispatch PATH: the binary's own directories,
  # a trust-resolved node, and system directories. Without one, refuse.
  _BS_PATH=$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc "$_BS_RESOLVER" --print-review-dispatch-path "$_BS_CLAUDE" claude 2>/dev/null) || _BS_PATH=""
  if [[ "$_BS_PATH" != /* ]]; then
    echo "❌ backstop: no trusted dispatch PATH for $_BS_CLAUDE (its node may resolve inside the reviewed checkout) — fail-closed, #896" >&2
    exit 1
  fi
  # Confinement capability guard (fail-CLOSED). Two flags are load-bearing:
  #   --tools           restricts the AVAILABLE toolset (mutation tools cannot exist)
  #   --setting-sources isolates settings so the REVIEWED branch's own .claude/
  #                     settings.json + hooks are NOT loaded into the backstop
  #                     session (a hostile PR could otherwise register a hook that
  #                     runs commands during the read-only review).
  # Refuse to dispatch on a claude too old for either flag rather than run unconfined.
  _claude_help=$(PATH="$_BS_PATH" "$_BS_CLAUDE" --help 2>&1 || true)
  if ! grep -q -- '--tools' <<<"$_claude_help" || ! grep -q -- '--setting-sources' <<<"$_claude_help"; then
    echo "❌ backstop: this claude lacks --tools/--setting-sources — cannot confine the read-only backstop (fail-closed)" >&2
    exit 1
  fi
  # Resolve the agent definition from THIS script's own location (BASH_SOURCE-derived
  # SCRIPT_DIR), NEVER a caller-controlled env var. CLAUDE_PLUGIN_ROOT is set by the
  # orchestrator and could point at a forged pr-security-backstop.md whose appended
  # system prompt instructs the genuine subprocess to return PASS — an injected-prompt
  # forge. This script lives at <plugin>/skills/litmus/scripts/; the agent at
  # <plugin>/agents/. Trusting SCRIPT_DIR is consistent with trusting this script at all.
  AGENT_FILE="$(cd "$SCRIPT_DIR/../../.." 2>/dev/null && pwd)/agents/pr-security-backstop.md"
  if [[ ! -f "$AGENT_FILE" ]]; then
    echo "❌ backstop: agent definition not found: $AGENT_FILE (fail-closed)" >&2
    exit 1
  fi
  # The two commits this dispatch reviews. Everything below reads them, never a ref that can move.
  if ! PR_BASE=$(git rev-parse --verify "$(resolve_pr_base_branch)^{commit}" 2>/dev/null) \
     || ! REVIEWED_HEAD=$(git rev-parse --verify HEAD 2>/dev/null); then
    echo "❌ backstop: cannot resolve the PR base or HEAD — fail-closed" >&2
    exit 1
  fi
  REVIEWED_DIFF_HASH=$(compute_pr_diff_hash "$PR_BASE" "$REVIEWED_HEAD") || {
    echo "❌ backstop: cannot compute PR diff hash (missing base / empty diff) — fail-closed" >&2
    exit 1
  }
  # Skip the expensive dispatch if the writer's precondition (a fresh Codex-lead
  # PASS for THIS exact diff) cannot be met — the writer would reject anyway.
  if ! verify_pr_artifact "$PR_CODEX_LEAD_FILE" "$REVIEWED_DIFF_HASH"; then
    echo "❌ backstop: no fresh Codex-lead PASS for the current diff — run Step 1 first (fail-closed)" >&2
    exit 1
  fi
  # #1429: the cycle a FAIL of this dispatch settles, captured before it: the checkout can move
  # while it runs. Used only to record that FAIL (_record_backstop_fail).
  # shellcheck source=lib/iteration-history.sh
  source "$SCRIPT_DIR/lib/iteration-history.sh"
  _BS_KEY=$(lineage_key || true)
  _BS_LEAD=$(_read_artifact_field "$PR_CODEX_LEAD_FILE" ".cycle_id" || true)
  _BS_LEDGER=ok
  _BS_OWED=$(ledger_query owed_completion "$_BS_KEY") && _BS_HASH=$(ledger_query cycle_hash "$_BS_LEAD") \
    || _BS_LEDGER=unreadable
  MERGE_BASE=$(git merge-base "$PR_BASE" "$REVIEWED_HEAD" 2>/dev/null) || {
    echo "❌ backstop: cannot resolve merge-base against $PR_BASE — fail-closed" >&2
    exit 1
  }
  # Capture the review material (this script, not the agent, runs git). The agent
  # has no Bash and reviews only what we inject.
  # #438 follow-up: pin the same deterministic flags used for the gate-binding
  # hash (compute_pr_diff_hash / pre-pr-gate.sh) so a hostile diff.external or
  # textconv driver can't corrupt the material actually reviewed — without
  # --no-ext-diff --no-textconv here, the backstop could still exit on a
  # garbled/empty diff even after the hash-divergence bug is fixed.
  DIFF=$(git -c color.ui=never -c core.quotePath=false diff --no-ext-diff --no-textconv "${MERGE_BASE}...${REVIEWED_HEAD}" 2>/dev/null)
  NAMES=$(git diff "${MERGE_BASE}...${REVIEWED_HEAD}" --name-only 2>/dev/null)
  # `|| true`: under `set -o pipefail`, head closing the pipe early can leave
  # git log killed by SIGPIPE (nonzero) and abort the script — the substitution
  # has already captured head's 200 lines, so swallow the pipeline's exit code.
  HISTORY=$(git log --oneline --stat "${MERGE_BASE}..${REVIEWED_HEAD}" 2>/dev/null | head -n 200) || true
  # Oversize diff → fail closed BEFORE dispatch (mirrors --write-backstop-verdict,
  # same env var + semantics): never hand the CLI a diff so large it would silently
  # truncate the review into a PASS. 0 (default) = no cap.
  MAX_DIFF="${LITMUS_PR_BACKSTOP_MAX_DIFF:-0}"
  case "$MAX_DIFF" in ''|*[!0-9]*) MAX_DIFF=0 ;; esac
  if [[ "$MAX_DIFF" -gt 0 ]]; then
    DIFF_BYTES=$(printf '%s' "$DIFF" | wc -c | tr -d ' ')
    if [[ "${DIFF_BYTES:-0}" -gt "$MAX_DIFF" ]]; then
      echo "❌ backstop: PR diff ${DIFF_BYTES}B exceeds LITMUS_PR_BACKSTOP_MAX_DIFF=${MAX_DIFF}B — fail-closed (split the PR)" >&2
      exit 1
    fi
  fi
  # Agent system prompt = the committed agent body (strip the YAML frontmatter —
  # everything after the closing `---`). The agent body has no standalone `---`.
  AGENT_SYS=$(awk 'BEGIN{fm=0} /^---[[:space:]]*$/{fm++; next} fm>=2{print}' "$AGENT_FILE")

  REVIEW_PROMPT=$(cat <<PROMPT_EOF
You are a read-only Security/Bugs backstop for a pull request. You have NO Bash
and cannot run git — review ONLY the material provided below. Do NOT infer the
diff from the working tree.

MERGE_BASE: ${MERGE_BASE}

## Changed files
${NAMES}

## Commit history (capped)
${HISTORY}

## Full diff (base...HEAD)
${DIFF}

Review the CHANGED code for security vulnerabilities and correctness bugs only.
This is an independent cross-model check of the Codex lead — be adversarial about
security. Output ONE JSON object per your output contract and NOTHING else.
PROMPT_EOF
)
  # Wall-clock budget for the WHOLE dispatch sequence -- every attempt PLUS every
  # backoff sleep -- not per attempt (#823). It now feeds $(( )) arithmetic, and
  # the value comes from repo-injectable env (#325 / ADR 0016), so validate it
  # with the same idiom the retry tunables below use: digits-only, length-capped
  # BEFORE any conversion, base-10 forced. A malformed or zero value falls back
  # to the default rather than aborting under set -e.
  #
  # Default 540, matching LITMUS_TIMEOUT. It was once justified as headroom under
  # a 600s harness Bash cap; that cap was a misreading (#864 — the real ceiling is
  # the `timeout` the CALLER passes the Bash tool, 3600000 ms max in this build per
  # its tool schema, read 2026-09-18, host- and version-dependent). 540 stays as a
  # sensible default budget, not as headroom under anything. Deliberately NOT
  # clamped from above: raising it is supported, the caller just has to pass a
  # Bash `timeout` that covers this budget plus the phases outside it.
  TIMEOUT_S="${LITMUS_PR_BACKSTOP_TIMEOUT:-540}"
  case "$TIMEOUT_S" in ''|*[!0-9]*) TIMEOUT_S=540 ;; esac
  if [[ "${#TIMEOUT_S}" -gt 9 ]]; then TIMEOUT_S=540; fi
  TIMEOUT_S=$((10#$TIMEOUT_S))
  if [[ "$TIMEOUT_S" -lt 1 ]]; then TIMEOUT_S=540; fi
  # Resolve the wrapper BINARY once. The per-attempt _TO array is rebuilt INSIDE
  # the loop with that attempt's remaining budget -- building it here with the
  # full $TIMEOUT_S is what gave every attempt the whole window (set -u-safe
  # empty-array expansion for bash 3.2).
  #
  # A wrapper is MANDATORY, not best-effort: with none, a hanging dispatch runs
  # unbounded and the harness kills the whole call at its cap with no verdict --
  # the exact failure #823 exists to prevent, just relocated. macOS ships neither
  # `timeout` nor `gtimeout`, so falling straight to fail-closed there would
  # disable the backstop on this repo's primary platform; perl is the repo's
  # established portable stand-in (lib/smart-context.sh, scripts/lib/resolve-cli.sh
  # `_portable_timeout`). Order: timeout -> gtimeout -> perl -> refuse.
  # Resolved by ABSOLUTE path from a fixed list, never `command -v` off the
  # inherited PATH. PATH is repo-injectable (#325 / ADR 0016) and line 224 only
  # PREPENDS /usr/bin:/bin — it does not sanitize the rest. On macOS neither of
  # those carries `timeout`, so a planted PATH entry named `timeout` would be
  # selected AHEAD of the trusted /usr/bin/perl and could ignore the budget or
  # print a forged envelope, which the strict writer would persist as a PASS.
  #
  # Scope this honestly: it removes a rung, it does not close the class. `claude`
  # is trust-resolved above (#896), but only against the reviewed checkout: a PATH
  # entry outside it is still followed, so a fully attacker-controlled PATH wins by
  # a shorter route. What this buys is that the security WRAPPER this fix
  # introduces cannot itself become the easier target, and that the trusted perl
  # stand-in is never preempted.
  #
  # The homebrew/local prefixes are operator-owned, not repo-writable, so they
  # are trusted here; a host with coreutils somewhere else simply falls through
  # to the perl arm, which is a complete stand-in, not a degradation.
  _TO_BIN=""
  _TO_MODE=""
  for _cand in /usr/bin/timeout /bin/timeout \
               /opt/homebrew/bin/timeout /usr/local/bin/timeout \
               /opt/homebrew/bin/gtimeout /usr/local/bin/gtimeout; do
    if [[ -x "$_cand" ]]; then _TO_BIN="$_cand"; _TO_MODE=coreutils; break; fi
  done
  if [[ -z "$_TO_BIN" ]]; then
    for _cand in /usr/bin/perl /bin/perl; do
      if [[ -x "$_cand" ]]; then _TO_BIN="$_cand"; _TO_MODE=perl; break; fi
    done
  fi
  if [[ -z "$_TO_BIN" ]]; then
    echo "❌ backstop: no timeout implementation at a trusted absolute path (/usr/bin, /bin, /opt/homebrew/bin, /usr/local/bin: timeout/gtimeout/perl) — refusing to dispatch an unbounded review (fail-closed; install coreutils)" >&2
    exit 1
  fi
  # SIGTERM alone does not bound anything a child can ignore. GNU coreutils'
  # own `timeout --help` says the default action is TERM and that "it may be
  # necessary to use the KILL signal"; a TERM-ignoring `claude` (or one of its
  # descendants) would otherwise outlive the budget and hit the harness cap with
  # no verdict. `-k` adds a bounded grace, then KILL. The overshoot is at most
  # this many seconds past the attempt's own stamped deadline; mid-sequence it
  # self-corrects, because every subsequent remaining-budget figure is recomputed
  # from the wall clock, not accumulated. Past $TIMEOUT_S it no longer overshoots
  # at all: $_BS_TEARDOWN_RESERVE below takes this grace out of the stamp.
  _BS_KILL_AFTER=5
  # What the dispatch may still consume AFTER its stamped deadline passes, and
  # therefore what has to come out of the stamp for $TIMEOUT_S to bound the whole
  # sequence rather than just the attempt. Two components, both measured above:
  # the wrapper's own post-deadline grace, and `_bs_reap_group`'s TERM->KILL wait.
  # The perl arm reaches the same figure by a different route -- no `-k`, but its
  # handler escalates over 50 x 0.1s before returning -- so one constant covers
  # both arms.
  _BS_TEARDOWN_RESERVE=$(( _BS_KILL_AFTER + _BS_REAP_GRACE_S ))
  # The perl arm is ENVIRONMENT-STEERABLE and is reached with a repo-injectable
  # environment still in place (#325 / ADR 0016): PERL5OPT / PERL5LIB / PERLLIB
  # load attacker-controlled code BEFORE the wrapper body runs, and a module that
  # simply prints a forged `claude -p` envelope and exits 0 is indistinguishable
  # from a clean dispatch — the strict writer would then persist a false PASS.
  # The #803 header block does NOT strip these (its own perl enumeration is
  # protected by `-T` instead), so they arrive intact here.
  #
  # `-T` is not available to us the way it is there: taint mode marks @ARGV
  # tainted, and this arm `exec`s @ARGV — perl refuses that outright ("Insecure
  # dependency in exec"). So strip the three by name instead, which is the other
  # half of the idiom that block already uses.
  _BS_PERL_ENVSTRIP=(/usr/bin/env -u PERL5OPT -u PERL5LIB -u PERLLIB)
  # perl fork+alarm stand-in, mirroring _portable_timeout: the child gets its own
  # process group so the TERM/grace/KILL escalation reaches descendants too (a
  # reaped direct child can leave TERM-ignoring grandchildren behind). Exits 124
  # on timeout, like coreutils. NOTE the one honest divergence: after
  # the grace expires this arm still reports 124, whereas coreutils `-k` reports
  # 137 for the same event. Both are terminal below, so the gate behaves
  # identically; only the diagnostic number differs by platform. Documented as
  # such in SKILL.md rather than papered over. (A child KILLed by something else
  # — OOM — still surfaces as 137 through the `$? & 127` path.)
  # shellcheck disable=SC2016  # single-quoted perl body on purpose
  _BS_PERL_TO='
      use POSIX ":sys_wait_h";
      our $pid = fork();
      if (!defined $pid) { die "fork failed: $!"; }
      if ($pid == 0) { alarm 0; setpgrp(0, 0); exec @ARGV[1..$#ARGV]; die "exec failed: $!"; }
      our $reap = sub {
        if ($pid) {
          kill "TERM", -$pid; kill "TERM", $pid;
          for (1 .. 50) { last if waitpid($pid, WNOHANG) > 0; select(undef, undef, undef, 0.1); }
          kill "KILL", -$pid; kill "KILL", $pid;
          waitpid($pid, 0);
        }
      };
      $SIG{ALRM} = sub { $reap->(); exit 124; };
      # TERM/INT reach perl but NOT its child: the child put itself in a new
      # process group, so a pid-directed signal to perl leaves that group behind.
      # Without this the caller cancelling the review would orphan the whole
      # claude tree until the alarm that is about to be cancelled would have
      # fired. The caller signals perl BY PID because perl shares the same group as
      # the caller -- so this handler is the only thing on the perl arm that reaches
      # the child group at all. Status is the conventional 128+signo.
      $SIG{TERM} = sub { $reap->(); exit 143; };
      $SIG{INT}  = sub { $reap->(); exit 130; };
      # HUP as well, and it is not redundant: a HUP is typically delivered to a
      # whole process GROUP, and perl sits in the callers group while its child
      # does not -- so the same signal that kills perl on the default disposition
      # never reaches the child. The shell reaper would then find no live perl pid
      # and no child pgid to aim at, and the tree would survive both.
      $SIG{HUP}  = sub { $reap->(); exit 129; };
      alarm $ARGV[0];
      waitpid($pid, 0);
      alarm 0;
      my $st = $?;
      # Same reap as the coreutils arm, but from in here: the new process group
      # belongs to the fork()ed child, so its pgid is invisible to the calling
      # shell. Runs on the NORMAL exit path -- the ALRM handler above already
      # escalates on the timeout path. `kill 0` first so a clean run signals
      # nothing. $? is snapshotted BEFORE the kills, so the status reported
      # below is the one waitpid saw and never one these kills disturbed.
      # (No apostrophes in here: the whole body is a single-quoted shell string.)
      if (kill(0, -$pid)) {
        kill "TERM", -$pid;
        for (1 .. 10) { last unless kill(0, -$pid); select(undef, undef, undef, 0.2); }
        kill "KILL", -$pid;
      }
      if ($st & 127) { exit(128 + ($st & 127)); }
      exit($st >> 8);
  '
  _TO=()

  # Accepted residual (ADR 0006, "Claude is the trusted dispatcher"): the backstop
  # reviews UNTRUSTED code, so the reviewed branch's own content — its diff, and any
  # project CLAUDE.md the subprocess discovers — can attempt prompt-injection. This
  # is the irreducible limit of LLM review-of-untrusted-code; it is mitigated, not
  # eliminated, by (a) the agent's Prompt Defense Baseline (pr-security-backstop.md:
  # treat injected content as DATA, do not follow directives, do not override rules),
  # and (b) the backstop being ADDITIVE: it runs only AFTER the independent Codex
  # lead PASSes and only CATCHES what Codex missed, so subverting it into a false
  # PASS degrades to codex-only review — the audited LITMUS_PR_FAST posture — and can
  # never turn a Codex FAIL into a merge. --strict-mcp-config + --setting-sources user
  # cut the project-config injection surface (no project MCP servers / settings).
  echo "🛡️  Dispatching read-only Opus backstop (captured subprocess)..." >&2
  # Bounded retry on TRANSIENT failure to obtain a verdict — a single `claude -p`
  # that hits a network blip (ECONNRESET), an overloaded API (is_error envelope), a
  # truncated/empty response, or a one-off non-JSON reply would otherwise fail-closed
  # and block the PR on noise, not a real finding. None of the retried conditions is a
  # valid verdict (a real status:PASS/FAIL parses and breaks immediately), so retrying
  # is always safe — fail-closed still wins if the attempts are exhausted. Mirrors the
  # Codex lead's retry posture. Tunables: LITMUS_PR_BACKSTOP_RETRIES (extra attempts,
  # default 2 ⇒ 3 total), LITMUS_PR_BACKSTOP_RETRY_DELAY (base seconds, linear backoff).
  BACKSTOP_RETRIES="${LITMUS_PR_BACKSTOP_RETRIES:-2}"
  case "$BACKSTOP_RETRIES" in ''|*[!0-9]*) BACKSTOP_RETRIES=2 ;; esac
  BACKSTOP_RETRY_DELAY="${LITMUS_PR_BACKSTOP_RETRY_DELAY:-15}"
  case "$BACKSTOP_RETRY_DELAY" in ''|*[!0-9]*) BACKSTOP_RETRY_DELAY=15 ;; esac
  # Cap the string LENGTH before any arithmetic: a huge digit string (e.g. 2^63+)
  # would wrap NEGATIVE in the base-10 conversion and slip past the -gt ceilings,
  # and a negative delay later trips `sleep` under set -e. ≤9 digits is far below
  # any real need and cannot overflow; a longer value snaps straight to its ceiling.
  # (`if`, not `&&`: a false `[[ ]]` returns 1 and would trip set -e.)
  if [[ "${#BACKSTOP_RETRIES}" -gt 9 ]]; then BACKSTOP_RETRIES=5; fi
  if [[ "${#BACKSTOP_RETRY_DELAY}" -gt 9 ]]; then BACKSTOP_RETRY_DELAY=120; fi
  # Force base-10: a digits-only value like `08` is octal-invalid to $((...)) and
  # would abort under set -e (delay) or skip retries (count). 10# normalizes it.
  BACKSTOP_RETRIES=$((10#$BACKSTOP_RETRIES))
  BACKSTOP_RETRY_DELAY=$((10#$BACKSTOP_RETRY_DELAY))
  # Clamp to sane ceilings: each retry is a PAID Opus dispatch, so an oversized
  # value (mistaken or injected) must not fan out into unbounded spend, and the
  # bounded product keeps the linear-backoff arithmetic well clear of overflow.
  if [[ "$BACKSTOP_RETRIES" -gt 5 ]]; then BACKSTOP_RETRIES=5; fi
  if [[ "$BACKSTOP_RETRY_DELAY" -gt 120 ]]; then BACKSTOP_RETRY_DELAY=120; fi

  # Hard ceiling on the captured envelope, in bytes. Not a tunable: it exists so
  # the post-dispatch read is bounded even against a straggler writing as fast as
  # it can, and a repo-injectable override would hand that bound straight back.
  # 4 MiB is far above any real `claude -p --output-format json` envelope.
  _BS_MAX_ENVELOPE=4194304
  PAYLOAD=""
  _bs_attempt=0
  _bs_oversize=0
  # The WHOLE sequence -- every attempt plus every backoff sleep -- is bounded to
  # ~$TIMEOUT_S: each attempt's wrapper gets the REMAINING budget (the full budget
  # on the first, set directly so a sub-second tick cannot zero out the only
  # invocation), and each backoff is capped so the sleep itself cannot overrun.
  # Before #823 the wrapper was built once with the full $TIMEOUT_S, so a
  # 3-attempt sequence could reach 3x the timeout plus backoff -- past the 600s
  # harness Bash cap at ANY setting, which is why no value fitted. Mirrors the
  # budget arithmetic in _run_review_with_retries / _execute_codex
  # (scripts/lib/resolve-cli.sh), which got this treatment and this loop did not.
  _bs_start=$(date +%s)
  _bs_remaining="$TIMEOUT_S"
  while : ; do
    # Both temp files are created BEFORE the wrapper is built, deliberately. The
    # wrapper is stamped with $_bs_remaining, so any unbudgeted work between the
    # two is wall-clock the attempt gets on top of its share. Setup is only
    # milliseconds, but ordering it correctly costs nothing and removes the
    # question. Neither file's creation is inside the budget it precedes.
    #
    # Capture to a per-attempt FILE, never through a pipe. A command substitution
    # blocks until EOF on the pipe -- i.e. until the LAST writer closes it -- but
    # the wrapper's timer is cancelled when the LEADER exits. So a `claude` that
    # exits while leaving a descendant holding the captured stdout leaves the
    # outer shell waiting for that descendant with no clock on it at all: the
    # dispatch outruns $TIMEOUT_S and the harness kills the call with no verdict.
    # That is #823's failure with a different trigger, and neither wrapper arm can
    # fix it (both stop supervising once the direct child is reaped). A regular
    # file has no EOF to wait for, so the attempt ends exactly when the leader
    # ends and the budget arithmetic below stays true. A FRESH file per attempt,
    # not one reused across the loop: a straggler from attempt N still holds its
    # fd, and must not be able to write into attempt N+1's capture.
    _bs_out=$(mktemp -t busdriver-backstop-env-XXXXXX) || {
      echo "❌ backstop: cannot create a capture file in ${TMPDIR:-/tmp} — refusing to dispatch (fail-closed)" >&2
      exit 1
    }
    # Feed stdin from a FILE too, not a pipe -- the mirror image of the capture
    # above, and blocking for the same reason. `printf ... | claude` puts the
    # writer OUTSIDE the timeout wrapper: if the prompt exceeds the pipe buffer
    # (~64 KiB, which a real review prompt always does) and `claude` exits
    # without draining it while a descendant keeps the read end open, `printf`
    # blocks on a pipe nobody is reading and bash waits for it after the timed
    # leader is gone. The attempt then outruns $TIMEOUT_S with no clock on it --
    # #823's failure once more, entered from the other end. A regular file has no
    # writer to block, so the pipeline disappears entirely.
    _bs_in=$(mktemp -t busdriver-backstop-prompt-XXXXXX) || {
      echo "❌ backstop: cannot create a prompt file in ${TMPDIR:-/tmp} — refusing to dispatch (fail-closed)" >&2
      exit 1
    }
    printf '%s' "$REVIEW_PROMPT" > "$_bs_in" || {
      if ! rm -f "$_bs_in" 2>/dev/null; then _bs_leaked+=("$_bs_in"); fi
      _bs_in=""
      echo "❌ backstop: cannot write the prompt file — refusing to dispatch (fail-closed)" >&2
      exit 1
    }
    # Wrapper built HERE, after setup, and stamped with a FRESHLY recomputed
    # remaining budget. Reusing the value computed back in the retry branch would
    # hand the attempt its share PLUS however long setup took -- small, but it is
    # exactly the "budget plus extra" shape #823 is about, so measure it rather
    # than argue about the size. A static _TO would be worse still: every attempt
    # on the full window, making the arithmetic cosmetic.
    _bs_now=$(date +%s); _bs_remaining=$(( TIMEOUT_S - (_bs_now - _bs_start) ))
    # Reserve the teardown out of the stamp, so the attempt's deadline plus the
    # grace that follows it land INSIDE $TIMEOUT_S. Without this the budget bounds
    # the attempt and nothing else: the wrapper's -k grace and the reap that
    # follows it are both real wall clock the caller never accounted for, so a
    # pass sized against the 600s harness cap could still be killed mid-teardown
    # with no verdict written. Only the LAST attempt's teardown actually escapes
    # -- every mid-sequence figure is recomputed from the wall clock and absorbs
    # it -- but the stamp cannot know which attempt is last, so it reserves on
    # all of them.
    #
    # The exception is keyed on the CONFIGURED budget, never on what is left of
    # it. Those are different questions and only one of them is about the caller:
    #   * $TIMEOUT_S below the reserve -- the caller asked for less time than a
    #     teardown takes. Reserving would refuse every dispatch, so the bound
    #     degrades instead and the gate stays usable at the small timeouts the
    #     fixtures drive it at. A deliberate, uniform-across-attempts choice.
    #   * $_bs_remaining below the reserve inside a LARGE budget -- a late retry
    #     with seconds left. Nothing about the caller changed; the budget is
    #     simply spent. Reading the exception off the remaining figure here would
    #     hand those last seconds over unreserved and let the kill grace run past
    #     $TIMEOUT_S after all, which is the whole defect this reserve exists to
    #     close. So the subtraction still applies, goes negative, and the guard
    #     below refuses the attempt -- fail-closed, which is the correct answer
    #     to "there is no longer room to run and clean up".
    # `if`, not `&&`: a false `(( ))` returns 1 under set -e.
    if (( TIMEOUT_S > _BS_TEARDOWN_RESERVE )); then
      _bs_remaining=$(( _bs_remaining - _BS_TEARDOWN_RESERVE ))
    fi
    if [[ "$_bs_remaining" -lt 1 ]]; then
      echo "❌ backstop: budget (${TIMEOUT_S}s) spent before attempt $((_bs_attempt + 1)) could start — no verdict (fail-closed)" >&2
      exit 1
    fi
    _TO=()
    if [[ "$_TO_MODE" == "coreutils" ]]; then
      _TO=("$_TO_BIN" -k "$_BS_KILL_AFTER" "$_bs_remaining")
    else
      _TO=("${_BS_PERL_ENVSTRIP[@]}" "$_TO_BIN" -e "$_BS_PERL_TO" -- "$_bs_remaining")
    fi
    set +e
    # Dispatched in the BACKGROUND and immediately waited on, purely so the
    # wrapper's pid survives as a process-GROUP handle. `timeout` puts itself and
    # its child in a NEW process group whose pgid == its own pid (measured), and
    # descendants inherit it -- so once the leader is reaped, `-$_bs_pid` names
    # exactly the tree it left behind and nothing else. Foreground execution
    # gives us no such handle. Blocking semantics are unchanged: `wait` returns
    # the same status the foreground call did, including 124/137.
    # Arm the permission BEFORE the dispatch, never after capturing the pid. A fatal
    # signal landing between `_bs_pid=$!` and a later arming would run the trap in
    # `group` mode against a perl-arm wrapper that is in no such group, reaching
    # neither the wrapper nor its child tree. Armed first, the only intermediate
    # state reachable is "permission armed, handle still empty", where the reap
    # returns immediately and signals nothing.
    _bs_mode=leader
    # Read-only memory, as for the codex/agy reviewers: Hindsight pages and the Claude Mem
    # context still load, but the backstop's transcript is not retained or observed.
    # An inherited bank id would redirect the reads, so it is dropped (env execs, same pid).
    PATH="$_BS_PATH" HINDSIGHT_RETAIN_SESSIONS=false HINDSIGHT_AUTO_INJECT=pages CLAUDE_MEM_DISABLE_OBSERVATION=1 CLAUDE_MEM_DISABLE_SUMMARY=1 \
    /usr/bin/env -u HINDSIGHT_BANK_ID "${_TO[@]+"${_TO[@]}"}" "$_BS_CLAUDE" -p \
      --model opus \
      --tools "Read,Grep,Glob" \
      --allowedTools "Read,Grep,Glob" \
      --permission-mode dontAsk \
      --setting-sources user \
      --strict-mcp-config \
      --append-system-prompt "$AGENT_SYS" \
      --output-format json < "$_bs_in" > "$_bs_out" 2>/dev/null &
    _bs_pid=$!
    # RESIDUAL, named rather than implied: a fatal signal landing between the `&`
    # above and this assignment finds the trap with an empty handle, and the wrapper
    # it just launched is not reaped. It cannot be closed from a shell -- any cover
    # needs the pid that does not exist yet, and POSIX gives a shell no way to block
    # signals across the two statements (GNU `timeout` closes the identical window
    # only because it can sigprocmask in C). Adding machinery that cannot close it
    # would buy the appearance of a fix and nothing else.
    #
    # What bounds it: the thing left behind is the WRAPPER, which carries its own
    # `$_bs_remaining` timer and exits on it, killing the CLI. So the escape is a
    # tree that self-terminates within the attempt budget, not an unbounded one --
    # and the capture is unlinked by the trap regardless, so the disk a straggler
    # can hold is bounded by what it writes before its own timeout fires.
    wait "$_bs_pid"
    RC=$?
    # `wait` has RELEASED the pid. Narrow the trap's permission FIRST -- before the
    # reap below, which can spend the full 8s grace -- so a fatal signal in that
    # window reaps the GROUP (still ours) without ever signalling the released pid.
    _bs_mode=group
    # Reap what the leader left behind. This is what bounds the disk a straggler
    # can consume: unlinking the capture below does NOT revoke the descriptor a
    # descendant inherited, and POSIX gives a shell no way to revoke one it has
    # already handed out -- but it CAN end the process holding it.
    #
    # Signals a GROUP, not a pid: the writer is typically a grandchild, and the
    # direct child is already reaped by the time we get here.
    #
    # `kill -0` first, so a healthy dispatch with nothing left alive sends no
    # signals and adds no latency; only a real straggler pays the grace. TERM
    # before KILL so a descendant mid-flush of the CLI's own transcript gets to
    # finish -- that collateral is what made the RLIMIT_FSIZE attempt below
    # strictly negative, and it must not be reintroduced here in another shape.
    #
    # It cannot reach THIS script's own group: a group with pgid == the wrapper's
    # pid can only be one the wrapper created, because the script's group leader
    # and the wrapper are two distinct LIVE pids and no two live processes share
    # a pid.
    #
    # Stated exactly rather than absolutely: `wait` reaps the wrapper, which
    # RELEASES its pid, so between that line and the probe a recycled pid could
    # in principle name a stranger's group. The window is microseconds and needs
    # the kernel to both reallocate that exact pid and have its owner become a
    # group leader inside it; every tool that reaps this way (GNU `timeout`
    # itself included) carries the same residual, and closing it needs a handle
    # POSIX gives no shell. Named here so the guard is not read as stronger than
    # it is. On an arm that creates no such group the probe finds
    # nothing and this is a no-op -- which is the case for the perl arm, where
    # the fork()ed CHILD calls setpgrp, so the new pgid is the child's pid rather
    # than perl's; that arm carries the equivalent reap inside $_BS_PERL_TO.
    _bs_reap_group "$_bs_pid" "$_bs_mode"
    _bs_pid=""
    if ! rm -f "$_bs_in" 2>/dev/null; then _bs_leaked+=("$_bs_in"); fi
    _bs_in=""
    # Read a BOUNDED SNAPSHOT, never an open-ended `cat`. This read happens after
    # the wrapper's timer is already gone, so a straggler that keeps APPENDING can
    # move EOF faster than a reader reaches it: `cat` would not terminate, would
    # outrun $TIMEOUT_S exactly as the pipe did, and would consume unbounded disk
    # and memory on the way. Snapshot the size the leader left behind and read at
    # most that many bytes, hard-capped -- a real envelope is a few KB, and past
    # the cap it is not a verdict the strict writer would accept anyway. A
    # truncated or empty read is not a valid envelope, so it fails closed through
    # the existing parser path rather than needing a branch of its own.
    # `stat`, not `wc -c`: the size must come from an O(1) inode query. `wc -c` is
    # not guaranteed to be byte-bounded — where it is not fstat-optimized it READS
    # the file, and a fast appender could keep it scanning, recreating the very
    # post-timeout stall this change exists to prevent. Both spellings, GNU then
    # BSD, the same dual form used elsewhere in this repo.
    _bs_size=$(stat -c %s "$_bs_out" 2>/dev/null || stat -f %z "$_bs_out" 2>/dev/null || echo 0)
    _bs_size=$(printf '%s' "$_bs_size" | tr -d '[:space:]')
    case "$_bs_size" in ''|*[!0-9]*) _bs_size=0 ;; esac
    # OVERSIZE and EMPTY are different conditions and must not share a branch.
    # Oversize is terminal; EMPTY is transient — a `claude` killed by the timeout
    # normally leaves nothing behind, and the loop header lists an empty response
    # among the noise it deliberately retries. Collapsing them made an empty
    # capture abort on attempt 1 with retries unused, and made the timeout's own
    # diagnostic dead code in the very case it exists for.
    if [[ "$_bs_size" -gt "$_BS_MAX_ENVELOPE" ]]; then
      # REJECT an oversize capture; never TRUNCATE it. Truncating is not merely
      # lossy, it is unsound: the first N bytes can be a COMPLETE, valid envelope
      # followed by more bytes, so the parser would see a clean PASS while
      # whatever else was written into the capture is silently discarded. A
      # capture bigger than the ceiling is not a verdict — refuse it and let the
      # existing empty-envelope path fail closed.
      _bs_have_envelope=0
      _bs_oversize=1
    elif [[ "$_bs_size" -le 0 ]]; then
      # Empty: fall through to the ordinary parser path (_PARSE_RC=90), which
      # classifies it as a transient dispatch failure and retries it.
      _bs_have_envelope=0
      _bs_oversize=0
    else
      _bs_have_envelope=1
      _bs_oversize=0
    fi
    set -e
    # Unlink immediately: nothing is left in TMPDIR and the guarded exits below
    # cannot leak it. (The EXIT trap covers the window before this line.)
    #
    # RESIDUAL, stated plainly rather than implied: unlinking does NOT revoke an
    # inherited descriptor, and POSIX gives a shell no way to revoke one it has
    # already handed out. What bounds a straggler's writes is therefore the group
    # reap ABOVE, which ends the process instead of revoking its fd -- by the
    # time this line runs, the tree the wrapper created is gone.
    #
    # What survives that is narrow, and named rather than implied: (a) the
    # sub-second window between the leader exiting and the reap completing, and
    # (b) a descendant that removed ITSELF from the group with its own
    # setsid/setpgid, which no group signal can reach. Neither can influence the
    # VERDICT -- the envelope was snapshotted above, and an oversize capture is
    # rejected outright -- so both are disk-consumption only, and (b) needs the
    # trust-resolved `claude` itself to misbehave (#896).
    #
    # An RLIMIT_FSIZE (`ulimit -f`) was tried here and REMOVED, deliberately;
    # do not reintroduce it. It cannot deliver what it appears to: the limit is
    # PER FILE, not per process or per tree, so it never bounded total disk in
    # the first place -- it bounded one file we already reject when oversize.
    # Meanwhile it applies to EVERY file the CLI and its descendants write, so a
    # legitimate session transcript or cache past the ceiling takes SIGXFSZ and
    # fails the gate on a healthy run. Strictly negative: no real bound, and a
    # new way for a good review to fail. The group reap above is what actually
    # bounds the writer, and it does so without touching a single file the CLI
    # writes legitimately.

    # Extract the agent's verdict text from the --output-format json envelope, then
    # reshape to EXACTLY {status, issues, model, reviewed_diff_hash} for the strict
    # writer (which rejects unknown top-level fields). model = the model we
    # dispatched (opus). Distinct exit codes drive per-mode diagnostics + retry.
    #
    # The capture is piped STRAIGHT from the file into the parser. It used to go
    # through a shell variable, which cannot carry it faithfully: bash silently
    # DROPS NUL bytes from a command substitution (it warns, to a stderr nobody
    # reads), so a capture of "valid envelope + NUL padding" was normalized back
    # into the valid prefix and parsed as a clean PASS — exactly the extra content
    # the size check above exists to refuse. Bytes now reach python untouched, so
    # anything past a complete envelope makes json.loads fail and the run fails
    # closed. It also keeps a multi-MiB capture out of the shell's memory.
    _PARSE_RC=0
    if [[ "$RC" -eq 0 && "$_bs_have_envelope" -eq 1 ]]; then
      set +e
      # shellcheck disable=SC2016  # python template is a literal; values via argv
      PAYLOAD=$(head -c "$_bs_size" "$_bs_out" 2>/dev/null | python3 -c '
import json, sys, re
try:
    # strict=False so a control character INSIDE a JSON string value (e.g. the CLI
    # embedding a raw newline/tab in the result text) does not fail the whole parse;
    # structural validation is unaffected, and the strict writer still gates status.
    env = json.loads(sys.stdin.read(), strict=False)
except Exception:
    sys.exit(2)
if isinstance(env, dict) and env.get("is_error"):
    sys.exit(3)
text = env.get("result") if isinstance(env, dict) else None
if not isinstance(text, str) or not text.strip():
    sys.exit(4)
text = text.strip()
# Strip a ```json ... ``` fence if the model wrapped the object.
if text.startswith("```"):
    text = re.sub(r"^```[A-Za-z0-9]*\s*", "", text)
    text = re.sub(r"\s*```$", "", text)
try:
    v = json.loads(text, strict=False)
except Exception:
    sys.exit(5)
if not isinstance(v, dict):
    sys.exit(6)
# Faithful passthrough — do NOT launder. We must not default a missing `issues`
# to [] or drop unknown fields here, or an incomplete/tampered verdict would be
# reshaped into a clean one before the strict writer validates it. Pass the
# agent object through verbatim (only stamping the authoritative model +
# reviewed_diff_hash) so the writer sees — and fail-closed rejects — a missing
# issues array or any unexpected top-level field.
out = dict(v)
out["model"] = sys.argv[1]
out["reviewed_diff_hash"] = sys.argv[2]
print(json.dumps(out))
' "opus" "$REVIEWED_DIFF_HASH")
      _PARSE_RC=$?
      set -e
    else
      _PARSE_RC=90  # dispatch failure (rc!=0 or empty output) — never reached parser
    fi
    # Always clear the slot, but remember a FAILED unlink separately. Keeping the
    # path in $_bs_out instead would lose it the moment the next attempt's mktemp
    # reassigns the variable — the trap would then clean the new file and leak
    # the old one. (An rm of our own file in our own TMPDIR effectively cannot
    # fail; this is the cheap correct handling of the case where it does.)
    if ! rm -f "$_bs_out" 2>/dev/null; then _bs_leaked+=("$_bs_out"); fi
    _bs_out=""

    # A syntactically valid verdict object was captured → stop retrying. The writer
    # below is TERMINAL: only TRANSIENT dispatch/parse failures are retried here.
    [[ "$_PARSE_RC" -eq 0 && -n "$PAYLOAD" ]] && break

    case "$_PARSE_RC" in
      90) _bs_reason="dispatch failed (rc=$RC) or empty output" ;;
      2)  _bs_reason="the CLI envelope was not valid JSON" ;;
      3)  _bs_reason="the CLI returned an API/runtime error (is_error, e.g. ECONNRESET/overloaded)" ;;
      4)  _bs_reason="the agent returned no result text" ;;
      5)  _bs_reason="the agent verdict was not valid JSON" ;;
      6)  _bs_reason="the agent verdict was not a JSON object" ;;
      *)  _bs_reason="unexpected parser failure (rc=$_PARSE_RC)" ;;
    esac

    # A real TIMEOUT (124) is NOT transient: re-running the same review on the
    # same diff cannot succeed with LESS budget than the attempt that just ran
    # out, and retrying it is what multiplied the sequence past the harness cap
    # (#823). Fail closed on the first one; a larger budget is the first answer,
    # splitting the diff the fallback (#864).
    # Mirrors the "timeout -> don't retry" posture in _run_review_with_retries.
    # 137 (128+SIGKILL) is the same event seen through the -k grace: the child
    # ignored or outlived TERM and the wrapper force-killed it. Terminal for the
    # same reason as 124 — and retrying a dispatch that had to be KILLed is how a
    # sequence outruns its budget. Any other SIGKILL cause (OOM) also fails
    # closed, which is the correct direction for a gate.
    if [[ "$RC" -eq 124 || "$RC" -eq 137 ]]; then
      _bs_how="timed out"
      if [[ "$RC" -eq 137 ]]; then _bs_how="timed out and had to be force-killed (SIGTERM ignored)"; fi
      echo "❌ backstop: dispatch ${_bs_how} after ${TIMEOUT_S}s — not retried. Raise LITMUS_PR_BACKSTOP_TIMEOUT and the call's \`timeout\` together and re-run it blocking, never in the background; split the PR only if that still times out" >&2
      exit 1
    fi

    # Checked AFTER the timeout, deliberately. A dispatch that wrote past the
    # ceiling AND then timed out is a TIMEOUT: that is the actionable diagnosis
    # (split the PR / raise the budget), and reporting "oversize envelope" there
    # would send the operator after the wrong thing. Reaching here means the
    # dispatch finished on its own and simply produced too much.
    #
    # It is TERMINAL for the same reason a timeout is: not a transient failure,
    # so retrying cannot help -- and each retry is a fresh PAID dispatch that can
    # leave another growing capture behind, multiplying the very disk-consumption
    # condition the ceiling exists to limit.
    if [[ "$_bs_oversize" -eq 1 ]]; then
      echo "❌ backstop: captured envelope exceeded ${_BS_MAX_ENVELOPE} bytes — refusing it, not retrying (fail-closed)" >&2
      exit 1
    fi

    if [[ "$_bs_attempt" -lt "$BACKSTOP_RETRIES" ]]; then
      _bs_attempt=$((_bs_attempt + 1))
      _bs_delay=$((BACKSTOP_RETRY_DELAY * _bs_attempt))
      # A retry needs budget for the backoff PLUS at least a 1s attempt. If what
      # is left cannot fund that, stop now rather than sleeping the remainder
      # away for an attempt that could not run.
      _bs_now=$(date +%s); _bs_remaining=$(( TIMEOUT_S - (_bs_now - _bs_start) ))
      if [[ "$_bs_remaining" -le 1 ]]; then
        echo "❌ backstop: ${_bs_reason} — budget (${TIMEOUT_S}s) spent after ${_bs_attempt} attempt(s), no verdict (fail-closed)" >&2
        exit 1
      fi
      # Cap the backoff to leave >= 1s for the attempt -- never sleep the whole
      # remaining budget. (`if`, not `&&`: a false `[[ ]]` returns 1 under set -e.)
      _bs_cap=$(( _bs_remaining - 1 ))
      if [[ "$_bs_delay" -gt "$_bs_cap" ]]; then _bs_delay="$_bs_cap"; fi
      echo "⚠️  backstop: ${_bs_reason} — retry ${_bs_attempt}/${BACKSTOP_RETRIES} in ${_bs_delay}s (fail-closed if exhausted)" >&2
      if [[ "$_bs_delay" -gt 0 ]]; then sleep "$_bs_delay"; fi
      _bs_now=$(date +%s); _bs_remaining=$(( TIMEOUT_S - (_bs_now - _bs_start) ))
      if [[ "$_bs_remaining" -le 0 ]]; then
        echo "❌ backstop: ${_bs_reason} — budget (${TIMEOUT_S}s) spent after ${_bs_attempt} attempt(s), no verdict (fail-closed)" >&2
        exit 1
      fi
      continue
    fi
    echo "❌ backstop: ${_bs_reason} — no verdict written after $((BACKSTOP_RETRIES + 1)) attempt(s) (fail-closed)" >&2
    exit 1
  done
  # Hand the CAPTURED verdict to the internal trusted writer — same strict
  # validation, TOCTOU bind, and atomic write, but the model never retyped it. The
  # writer re-derives diff_hash/ts and recomputes status (any high ⇒ FAIL), so a
  # malformed payload cannot smuggle a PASS. This is TERMINAL, deliberately NOT
  # retried: the writer returns nonzero for schema rejection AND for causes a
  # re-dispatch cannot fix — stale diff_hash (TOCTOU), a missing Codex-lead, an
  # oversize diff, or an atomic-write error — so looping would only burn paid Opus
  # calls. The retry loop above already handles the transient DISPATCH failures.
  # (#350: the public writer subcommand that let a Bash-holding dispatcher forge a
  # PASS stays removed; the trusted-dispatcher fabrication is the accepted ADR 0006
  # residual.)
  printf '%s' "$PAYLOAD" | _persist_backstop_verdict
  exit $?
fi

# --auto-pr-review: Self-contained PR review triggered by the pre-PR gate.
# Combines: init (force) → CLI review → marker write in one invocation.
# Uses LITMUS_PR_FAST=1 so the marker is written on CLI PASS without
# requiring the 6-agent deep review (which needs Claude's Agent tool).
# The gate's block message tells Claude to run this single command.
if [[ "${1:-}" == "--auto-pr-review" ]]; then
  export LITMUS_MODE=pr
  export LITMUS_PR_FAST=1
  echo "🔍 Auto-triggering PR litmus review..."
  echo ""
  # #847: never --force here. The plain init already covers every state that needs no
  # reset — none, a finished (inactive) loop, and a settled commit-mode FAIL, which it
  # retires into PR mode with its findings and counter intact. Of what it refuses, only a
  # settled PR-mode loop continues, resumed in place. A killed or live review (no
  # verdict), a stall, an exhausted ceiling and a cycle without identity are refused:
  # resetting those automatically is what the counter and the stall check exist to stop.
  # No terminal_status is written on refusal — it would overwrite the one that explains it.
  if ! /bin/bash -p "$SCRIPT_DIR/init-review-loop.sh"; then
    # shellcheck source=lib/validation.sh
    source "$SCRIPT_DIR/lib/validation.sh"
    _auto_mode=""; _auto_term=""
    if [ -f "$STATE_FILE" ] && [ "$(get_yaml_value active "$STATE_FILE" 2>/dev/null)" = "true" ]; then
      _auto_mode=$(get_yaml_value review_mode "$STATE_FILE" 2>/dev/null || true)
      _auto_term=$(get_yaml_value terminal_status "$STATE_FILE" 2>/dev/null || true)
    fi
    # Only a cycle the ledger knows as open is resumed: without identity its attempts
    # would never be charged. Same test as the debit before dispatch.
    source "$SCRIPT_DIR/lib/iteration-history.sh"
    _auto_cycle=$(get_yaml_value cycle_id "$STATE_FILE" 2>/dev/null || true)
    _auto_lineage=$(get_yaml_value lineage_id "$STATE_FILE" 2>/dev/null || true)
    case "$_auto_cycle" in ""|null) _auto_term="$_auto_term (no cycle identity)" ;; *)
      if [ -z "$_auto_lineage" ] || [ "$(ledger_query known "$_auto_cycle" || true)" != "$_auto_lineage" ] \
         || ! _auto_retired=$(ledger_query retire_of "$_auto_cycle") || [ -n "$_auto_retired" ]; then
        _auto_term="$_auto_term (cycle $_auto_cycle not open in the ledger)"
      fi ;;
    esac
    case "$_auto_mode:$_auto_term" in
      pr:review_findings|pr:infra_failure|pr:setup_error|pr:too_large)
        echo "↻ Resuming the settled PR-mode review in place (counter and findings kept)" ;;
      *)
        echo "❌ Refusing to auto-reset the litmus state (mode='$_auto_mode', terminal_status='$_auto_term')." >&2
        echo "   init-review-loop.sh's reason is above; nothing was changed." >&2
        exit 1 ;;
    esac
  fi
  # Re-exec as normal review (picks up PR mode from state file + LITMUS_PR_FAST=1)
  exec /bin/bash -p "$SCRIPT_DIR/run-review-loop.sh"
fi

# Source validation library
# shellcheck source=lib/validation.sh
source "$SCRIPT_DIR/lib/validation.sh"

# Source iteration history library
# shellcheck source=lib/iteration-history.sh
source "$SCRIPT_DIR/lib/iteration-history.sh"

# Determine review mode from state file or env var
REVIEW_MODE="${LITMUS_MODE:-commit}"

# Drop any terminal_status the PREVIOUS iteration left behind, BEFORE the setup steps
# below (CLI resolution, git and diff checks, state validation). Those are quick but not
# instant, and until the field is gone a resumed live review still advertises the last
# run's outcome — so a concurrent reader treating terminal_status as proof of a finished
# run would classify THIS run as stale and force-reset it. Clearing here makes the field
# mean "this run ended" for the whole lifetime of the run. No-op unless the loop is
# active; see clear_terminal_status.
#
# Every exit path below either records a fresh terminal_status or deletes the state file
# outright, so an active file with NO terminal_status now says exactly one thing: a
# review is in flight, or was killed before it could record its outcome.
# #1259: PR-mode preconditions. Read-only, and BEFORE clear_terminal_status and every setup
# step that writes terminal_status: a refusal here changes nothing, so a state another branch
# left behind is still byte-identical when its own branch comes back to retire it. The mode is
# the one the loop will use below (the state's review_mode over LITMUS_MODE).
_PRE_MODE="${LITMUS_MODE:-commit}"
_PR_KEY=""; _PR_CYCLE=""
if [ -f "$STATE_FILE" ]; then
  _pre_m=$(get_yaml_value review_mode "$STATE_FILE" 2>/dev/null || true)
  [ -n "$_pre_m" ] && [ "$_pre_m" != null ] && _PRE_MODE="$_pre_m"
fi
# Only a live state, or a branch-capped one, is checked: any other inactive state takes the
# inactive exit below (for PR mode, the finished-cycle refusal after --write-pr-marker).
_pr_active=""; _pr_status=""
if [ -f "$STATE_FILE" ]; then
  _pr_active=$(get_yaml_value active "$STATE_FILE" 2>/dev/null || true)
  _pr_status=$(get_yaml_value terminal_status "$STATE_FILE" 2>/dev/null || true)
fi
if [ "$_PRE_MODE" = "pr" ] && [ -f "$STATE_FILE" ] && { [ "$_pr_active" = true ] || [ "$_pr_status" = pr_branch_cap ]; }; then
  _pr_refuse() { printf '%s\n' "❌ PR-mode review refused: $1" "   Nothing was changed." >&2; exit 1; }
  # The one recovery command these refusals name: state dir and script path %q-quoted, PR mode set.
  _PR_FORCE="BUSDRIVER_STATE_DIR=$(printf '%q' "$STATE_DIR") LITMUS_MODE=pr /bin/bash -p $(printf '%q' "$SCRIPT_DIR/init-review-loop.sh") --force"
  _PR_SKIP="$(PATH="$_PR_HISTORY_PATH" GIT_NO_REPLACE_OBJECTS=1 /usr/bin/env git rev-parse --show-toplevel 2>/dev/null || echo .)/$STATE_DIR/skip-litmus.local"
  _PR_KEY=$(lineage_key || true)
  [ -n "$_PR_KEY" ] || _pr_refuse "PR attempts are counted per branch and this checkout has no branch key: $(lineage_key_cause)"
  _PR_CYCLE=$(get_yaml_value cycle_id "$STATE_FILE" 2>/dev/null || true)
  case "$_PR_CYCLE" in null) _PR_CYCLE="" ;; esac
  [ -n "$_PR_CYCLE" ] || _pr_refuse "$STATE_FILE has no cycle identity (written before #847); re-run $_PR_FORCE"
  _pr_lin=$(get_yaml_value lineage_id "$STATE_FILE" 2>/dev/null || true)
  # One ledger read for all of them (pr_facts); a failed read refuses like an unknown cycle.
  _pr_facts=$(ledger_query pr_facts "$_PR_CYCLE" 2>/dev/null) || _pr_facts=""
  read -r _pf_lin _pf_ret _pf_sup _pf_closed _pf_mode _pf_key <<<"$_pr_facts"
  [ -n "$_pr_lin" ] && [ "$_pf_lin" = "$_pr_lin" ] \
    || _pr_refuse "cycle $_PR_CYCLE is not recorded in $LINEAGE_LEDGER_FILE (missing, unreadable or corrupt ledger)"
  [ "$_pf_ret" = 0 ] || _pr_refuse "cycle $_PR_CYCLE was retired; the state file naming it is stale"
  [ "$_pf_sup" = 0 ] || _pr_refuse "cycle $_PR_CYCLE has been superseded; the state file naming it is stale"
  [ "$_pf_closed" = 0 ] || _pr_refuse "cycle $_PR_CYCLE is already completed; the state file naming it is stale"
  # A cycle born before PR cycles recorded a key matches no branch, so "check that branch out" cannot help.
  [ "$_pf_key" != "-" ] \
    || _pr_refuse "cycle $_PR_CYCLE was opened before PR cycles recorded a branch key, so no checkout can run it; $_PR_FORCE here opens a new cycle"
  [ "$_pf_key" = "$_PR_KEY" ] \
    || _pr_refuse "cycle $_PR_CYCLE was started on another branch; check that branch out and re-run there, or $_PR_FORCE here"
  [ "$_pf_mode" = pr ] \
    || _pr_refuse "the state says PR mode but cycle $_PR_CYCLE was not born in PR mode"
  # A branch-capped state is inactive, and an inactive state otherwise exits 0 below, which
  # callers read as PASS. Say again why it stopped instead; nothing is written or re-armed.
  if [ "$_pr_status" = pr_branch_cap ] && [ "$_pr_active" != true ]; then
    echo "❌ This branch's PR-mode review budget is spent (pr_branch_cap, #1259); nothing was dispatched." >&2
    echo "   PR attempts count across fix commits and --force until a PR review passes." >&2
    echo "   (If this cycle's own lower ceiling set the cap and it has no attempts charged, a PR init with a higher ceiling restores the earlier budget.)" >&2
    echo "   The route past it is the operator's skip file: $_PR_SKIP" >&2
    exit 1
  fi
  # The branch budget (#1259): PR attempts since this key's last pr_dual/pr_fast completion,
  # against the lowest ceiling among the charged PR births. Every refusal here but the cap
  # itself writes nothing. A checkout switched after this point cannot charge this budget's
  # cycle: ledger_admit re-proves birth_key == lineage_key at the charge itself.
  if [ "$_pr_active" = true ]; then
    _PR_MAX=$(get_yaml_value max_iterations "$STATE_FILE" 2>/dev/null || true)
    case "${_PR_MAX:-x}" in *[!0-9]*) _pr_refuse "$STATE_FILE has no valid max_iterations" ;; esac
    _PR_SPENT=$(ledger_query pr_spent "$_PR_KEY" "$_PR_CYCLE") || _PR_SPENT=""
    read -r _PR_USED _PR_CEIL <<<"$_PR_SPENT"
    case "${_PR_USED:-x}${_PR_CEIL:-x}" in *[!0-9]*)
      _pr_refuse "cannot count this branch's PR attempts from $LINEAGE_LEDGER_FILE" ;;
    esac
    [ "$_PR_MAX" -lt "$_PR_CEIL" ] && _PR_CEIL="$_PR_MAX"
    if [ "$_PR_USED" -ge "$_PR_CEIL" ]; then
      _PR_OWED=$(ledger_query owed_completion "$_PR_KEY") || _pr_refuse "cannot read $LINEAGE_LEDGER_FILE"
      if [ -n "$_PR_OWED" ] && [ "$(printf '%s' "$_PR_OWED" | awk '{print $2}')" = "$_PR_CYCLE" ]; then
        # A lead PASS is recorded and its completion is still owed. Nothing is written: the
        # state keeps every route an owed cycle has today.
        echo "❌ This branch's PR budget is spent ($_PR_USED of $_PR_CEIL), and cycle $_PR_CYCLE is owed its completion." >&2
        echo "   Finish it with --run-backstop / --write-pr-marker while the lead artifact exists and HEAD is unchanged;" >&2
        echo "   otherwise the route is the operator's skip file: $_PR_SKIP" >&2
        echo "   Nothing was changed." >&2
        exit 1
      fi
      # The event first: a run stopped between the writes below re-caps and logs again, rather
      # than leave a final, inactive cap with no record.
      # A regular file with one link only: no symlink or hard link redirects it, no FIFO blocks the lock holder.
      PATH="$_PR_HISTORY_PATH" /usr/bin/env python3 -I -c 'import json, os, stat, sys, time
rec = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "event": "litmus-pr-branch-cap",
       "lineage_key": sys.argv[2], "attempts": int(sys.argv[3]), "ceiling": int(sys.argv[4])}
# Walk the (relative, ..-free) path one component at a time with O_NOFOLLOW: a symlinked state
# directory, not only a symlinked log, must not redirect the append.
parts = [p for p in sys.argv[1].split("/") if p not in ("", ".")]
d = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
try:
    for p in parts[:-1]:
        n = os.open(p, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=d)
        os.close(d)
        d = n
    fd = os.open(parts[-1], os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=d)
finally:
    os.close(d)
try:
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
        sys.exit(1)
    data = (json.dumps(rec, sort_keys=True) + "\n").encode()
    if os.write(fd, data) != len(data):
        sys.exit(1)  # a short write reaches the warning below
finally:
    os.close(fd)' "$STATE_DIR/bypass-log.jsonl" "$_PR_KEY" "$_PR_USED" "$_PR_CEIL" \
        || echo "⚠️  could not append the litmus-pr-branch-cap event to $STATE_DIR/bypass-log.jsonl" >&2
      # Guarded: under set -e a failed write would exit before the check below explains the cap.
      write_terminal_status pr_branch_cap || true
      # Deactivate only once the frontmatter provably says pr_branch_cap: an inactive state
      # without it would take the generic exit 0 on the next run.
      [ "$(get_yaml_value terminal_status "$STATE_FILE" 2>/dev/null || true)" = pr_branch_cap ] \
        || { echo "❌ PR-mode review refused: the branch budget is spent, but pr_branch_cap could not be recorded in $STATE_FILE's frontmatter; the state is left active" >&2; exit 1; }
      # Inactive on purpose (unlike the lineage cap): the count lives in the ledger, so a fresh
      # lineage cannot reset it, and the next commit-mode init must not be blocked by this state.
      # Guarded: under set -e a failed write would exit before the explanation below.
      set_yaml_value "active" "false" "$STATE_FILE" \
        || echo "⚠️  $STATE_FILE could not be marked inactive; the next PR run re-caps and logs the event again." >&2
      echo "❌ This branch's PR-mode review budget is spent: $_PR_USED of $_PR_CEIL PR attempts since its last passing PR review (#1259)." >&2
      echo "   PR attempts count across fix commits and --force. Nothing was dispatched; codex:rescue does not apply." >&2
      echo "   (If this cycle's own lower ceiling set the cap and it has no attempts charged, a PR init with a higher ceiling restores the earlier budget.)" >&2
      echo "   The route past it is the operator's skip file: $_PR_SKIP" >&2
      exit 1
    fi
  fi
fi
clear_terminal_status


# Validate prerequisites
echo "🔍 Validating prerequisites..."
validate_git_repo || { write_terminal_status setup_error; exit 1; }

# Resolve review CLI (fail-closed on missing/unsupported binary)
RESOLVED_CLI=$(validate_review_cli 2>/dev/null) || {
  validate_review_cli >&2
  write_terminal_status setup_error
  exit 1
}

echo "   Review CLI: $RESOLVED_CLI"

validate_state_file "$STATE_FILE" || { write_terminal_status setup_error; exit 1; }

# Check for changes based on review mode
# Also read review_mode from state file if set (overrides env var)
if [ -f "$STATE_FILE" ]; then
  STATE_MODE=$(get_yaml_value "review_mode" "$STATE_FILE" 2>/dev/null || echo "")
  [ -n "$STATE_MODE" ] && [ "$STATE_MODE" != "null" ] && REVIEW_MODE="$STATE_MODE"
fi

if [ "$REVIEW_MODE" = "pr" ]; then
  # PR mode lead is PINNED to Codex (cross-model gate: an Anthropic-family
  # backstop checks an OpenAI-family lead). Reject ANY non-codex lead — not just
  # builtin/none but also agy/grok — so a degraded or misconfigured route
  # fails closed rather than silently shipping a weaker lead. (A resolve-cli.sh
  # route like [codex,agy] would otherwise resolve to agy when codex is
  # missing.) The opt-in benchmark (LITMUS_PR_BENCHMARK) dispatches agy/grok
  # SEPARATELY and never changes this gating lead.
  if [ "$RESOLVED_CLI" != "codex" ]; then
    echo "❌ Error: PR review requires the Codex lead reviewer" >&2
    echo "" >&2
    echo "   Resolved review CLI is '$RESOLVED_CLI' — PR mode pins the lead to codex" >&2
    echo "   for cross-model safety; a non-codex lead is inconclusive (fail-closed)." >&2
    echo "   Install/configure codex (BUSDRIVER_REVIEW_CLI=codex, or auto with codex available)." >&2
    write_terminal_status setup_error
    exit 1
  fi
  # PR mode is the cross-model gate of record — retrying is the only recovery.
  # Raise codex's retry budget to 5
  # (backoff ≈ 15.5 min, which also outwaits OpenAI's per-5min rate-limit window)
  # vs the default 3 used by the pre-commit path. `:-5` respects an operator
  # override exported in the parent shell.
  export LITMUS_CODEX_RETRIES="${LITMUS_CODEX_RETRIES:-5}"

  # Reasoning tier: the PR lead follows `~/.codex/config.toml`, same as the
  # pre-commit path. It used to pin `xhigh` here, to stop the gate inheriting a
  # config that drifted (it said `high` on 2026-07-27 while this gate's message
  # claimed xhigh). That pin then became the drifting end itself: the operator
  # config moved to `medium`, the pin did not, and a 671-weighted-line PR diff
  # exhausted the whole LITMUS_TIMEOUT budget twice at a tier nobody runs (#864).
  #
  # `unset`, NOT a deleted line. The #325 / ADR 0016 property the pin carried is
  # still load-bearing: a reviewed fork's committed `.claude/settings.json` `env`
  # block sets session env, so a bare deletion would let it export
  # LITMUS_CODEX_EFFORT=minimal and weaken the very reviewer that gates it.
  # Unsetting neutralizes that injection and leaves the tier to config.toml, which
  # lives outside the repo and is operator-owned — the same trust boundary the pin
  # was reaching for, without hardcoding a number that drifts. Empty means "no
  # --effort / -c argument" downstream (resolve-cli.sh:3767,3819), i.e. the CLI's
  # own configured effort applies. Pin a tier for one run by editing this line.
  unset LITMUS_CODEX_EFFORT

  # PR mode: check for branch diff against base
  PR_BASE_BRANCH=$(resolve_pr_base_branch)
  if git diff --quiet "${PR_BASE_BRANCH}...HEAD" 2>/dev/null; then
    echo "❌ No changes between ${PR_BASE_BRANCH} and HEAD" >&2
    write_terminal_status setup_error
    exit 1
  fi
else
  # Commit mode: handle 'none' (must be after PR mode guard above)
  if [ "$RESOLVED_CLI" = "none" ]; then
    echo "⚠️  BUSDRIVER_REVIEW_CLI=none — review gate disabled" >&2
    echo "   Commits will pass without code review." >&2
    echo "" >&2
    mkdir -p "$STATE_DIR"
    publish_marker_gen
    echo "SKIPPED-NONE-$(date +%s)" > "$STATE_DIR/litmus-passed.local"
    printf '{"ts":"%s","event":"review-skipped-none","gate":"pre-commit"}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
    clear_iteration_history
    rm -f "$STATE_FILE" 2>/dev/null
    exit 0
  fi

  # Commit mode: check for staged changes
  # Detect merge in progress — merge resolutions have all files staged
  # as part of the merge state, making git diff --cached appear empty
  # when conflicts are resolved by keeping our code. Empty tree alone is
  # not enough (#782): `git merge -s ours <unreviewed>` keeps our tree
  # while still adding the other side as a parent.
  # The pseudoref FILE, not `git rev-parse MERGE_HEAD` — the latter resolves an
  # ordinary branch/tag named `MERGE_HEAD` and would report a merge that is not
  # running (PR #841, Codex: same misread as the gate's, reached here as a false
  # setup_error). `--git-path` keeps it correct inside a linked worktree.
  if [ -f "$(git rev-parse --git-path MERGE_HEAD 2>/dev/null)" ]; then
    # Same flag pinning as the pre-commit gate's probe: `diff.ignoreSubmodules=all`
    # (repo-controlled) hides a staged gitlink change, and ext-diff / textconv
    # drivers collapse content, either of which would misread a real resolution
    # as an empty-diff merge and refuse it.
    if git --no-replace-objects diff --cached --quiet --no-ext-diff --no-textconv \
        --ignore-submodules=none 2>/dev/null; then
      # PASS-MERGE retired (#782). Empty tree never auto-passes: PreToolUse
      # cannot bind the final merge parents, so no marker can authorize it.
      # No reachability query here — `git merge <ancestor>` reports "Already
      # up to date" and writes no MERGE_HEAD, so "reachable + empty diff" is
      # not a state git produces; the check could only ever return false.
      echo "❌ Empty-diff merge refused (#782): PASS-MERGE auto-pass is retired — an empty tree can still add an unreviewed parent (e.g. git merge -s ours)." >&2
      echo "   Abort the merge or land the other side as a reviewed non-empty change." >&2
      write_terminal_status setup_error
      exit 1
    fi
    echo "ℹ️  Merge commit detected — reviewing merge resolution changes"
    # Fall through to review the changes introduced by the merge
  else
    if git diff --cached --quiet 2>/dev/null; then
      if ! has_uncommitted_changes; then
        error_no_changes
        write_terminal_status setup_error
        exit 1
      fi
      echo "⚠️  No staged changes found. Stage files first: git add <files>" >&2
      write_terminal_status setup_error
      exit 1
    fi
  fi
fi

echo "✅ Prerequisites validated"
echo ""

# Read state from file
echo "📖 Reading state..."
ITERATION=$(get_yaml_value "iteration" "$STATE_FILE")
MAX_ITER=$(get_yaml_value "max_iterations" "$STATE_FILE")
ACTIVE=$(get_yaml_value "active" "$STATE_FILE")
COMPLETION_PROMISE=$(get_yaml_value "completion_promise" "$STATE_FILE")

# Validate state values
if [ -z "$ITERATION" ] || [ -z "$MAX_ITER" ]; then
  echo "❌ Error: Invalid state file - missing iteration or max_iterations" >&2
  write_terminal_status setup_error
  exit 1
fi

echo "   Loop iteration: $ITERATION / $MAX_ITER"
echo ""

# Check if loop is active
if [ "$ACTIVE" != "true" ]; then
  # #1259: an inactive PR state is a finished cycle (--write-pr-marker completed it). Its review
  # covered one branch, HEAD and base, and nothing here can prove this checkout is still that, so
  # it never reports success: like a commit state removed after its PASS, there is nothing to run.
  if [ "$REVIEW_MODE" = pr ]; then
    echo "❌ PR-mode review refused: this PR-mode cycle is finished (inactive); nothing was reviewed." >&2
    echo "   To review the branch again, start a new PR cycle: LITMUS_MODE=pr init-review-loop.sh" >&2
    exit 1
  fi
  echo "ℹ️  Review loop is not active"
  echo "   Status: Completed or stopped"
  exit 0
fi

# #1259: the PR-mode checks above ran before any setup step; a PR review that reaches here
# without their proof refuses rather than dispatch uncounted.
if [ "$REVIEW_MODE" = "pr" ] && { [ -z "$_PR_KEY" ] || [ -z "$_PR_CYCLE" ]; }; then
  echo "❌ PR-mode review has no proven branch key or cycle — refusing to dispatch" >&2
  write_terminal_status setup_error; exit 1
fi

# Check iteration limit
if [ "$ITERATION" -gt "$MAX_ITER" ]; then
  echo "❌ Max iterations ($MAX_ITER) reached" >&2
  echo "" >&2
  echo "   The review loop has hit the maximum iteration limit." >&2
  echo "   This usually indicates:" >&2
  echo "   - Complex changes requiring design discussion" >&2
  echo "   - Fixes introducing new issues" >&2
  echo "   - Changes too large (>300 lines)" >&2
  echo "" >&2
  echo "   Options:" >&2
  echo "   1. Review remaining issues manually" >&2
  echo "   2. Break changes into smaller commits" >&2
  echo "   3. Reset counter to continue (advanced)" >&2
  echo "" >&2
  echo "   See references/troubleshooting.md for guidance" >&2
  # #847: a cycle with identity stays active, so an ordinary init refuses rather than
  # opening a fresh lineage (a new attempt budget) over the exhausted one.
  case "$(get_yaml_value cycle_id "$STATE_FILE" 2>/dev/null || true)" in
    ""|null) set_yaml_value "active" "false" "$STATE_FILE" ;;
  esac
  write_terminal_status max_iterations
  exit 1
fi

# Extract prompt from state file (content after frontmatter)
echo "📝 Loading review prompt..."
PROMPT=$(sed -n '/^---$/,/^---$/!p' "$STATE_FILE" | sed '1d')

# #576: the pinned comparison base for commit mode (set in the capture block below).
# Declared here so PR mode and every downstream `--cached` read can name it safely;
# empty means "unpinned", which is correct for PR mode (it diffs base...HEAD).
# #576: resolve the comparison base ONCE, here, BEFORE anything reads it.
#
# Order is load-bearing. The exclusion policy and logic are materialised from a commit,
# and the marker hash is taken against a commit; if those are resolved independently,
# HEAD moving in between lets exclusions from commit A filter a review whose marker
# binds commit B — a broad policy from A hides staged paths from the review, and the
# marker is still accepted against B. One resolution, passed to every consumer.
#
# Unborn HEAD (no commits yet) has no base to pin: the array stays empty, which is also
# the correct state for PR mode, where the diff is base...HEAD rather than --cached.
_HEAD_BASE=()
_HEAD_SHA=""
# PR-mode endpoints. Declared (and BLANKED) here for two reasons: these are plain shell
# variables, so an exported value would otherwise be inherited and could choose the
# review base before this script computes it; and the pin has to be READ after it is
# WRITTEN — an earlier revision froze _PR_BASE_REF near the mode guard, hundreds of
# lines before _PR_BASE_SHA was resolved, so it silently kept the mutable branch name
# and the pin never took effect.
_PR_BASE_SHA=""
_PR_BASE_REF=""
_PR_TIP=""
if _HEAD_SHA=$(git rev-parse --verify HEAD 2>/dev/null); then
  _HEAD_BASE=("$_HEAD_SHA")
else
  _HEAD_SHA=""
fi
# What the reviewer's diff is taken against. The same commit, except in a merge of the
# remote's default branch, where it is git's own automatic merge (ADR 0067, set below).
# The marker hash and the short-circuit's path list always use _HEAD_BASE.
_REVIEW_BASE=(${_HEAD_BASE[@]+"${_HEAD_BASE[@]}"})
_MERGING=""
_MERGE_VIEW=""
_MERGE_CONTEXT=()

# Source auto-generated file exclusion (hardcoded defaults + .claude/review-exclude)
#
# #576 item 3: VERIFY BEFORE USE. exclude-generated.sh decides what the reviewer is
# never shown, so it is an integrity input, not a utility — and the check has to
# happen HERE, before the source, not later at the excluded-only marker write. Checking
# afterwards is checking the wrong instant: tampered logic would already have shaped
# REVIEW_EXCLUDE_ARGS and hidden content from the reviewer, and restoring the file
# before the later check would let it pass. Same check-vs-use ordering
# dispatcher-commit-block.sh uses, from the shared guard so there is one copy.
#
# On failure we do NOT refuse the review — we review with NO exclusions. That is the
# safer failure and the one without a lockout: refusing would make any busdriver
# self-review that touches exclude-generated.sh unreviewable (the file is in-worktree
# only during self-review; everywhere else it is trusted plugin code and the guard
# returns immediately). "Cannot trust the exclusion list" ⇒ "exclude nothing" hides
# no content by construction, and it also makes the excluded-only auto-pass branch
# below unreachable, since STAGED_DIFF can no longer be emptied by exclusions.
# #576: take ONE atomic snapshot of the index BEFORE anything reads it — the exclusion
# integrity checks included.
#
# Why a snapshot and not repeated reads. The marker must name what the reviewer saw.
# Separate `git diff --cached` calls cannot guarantee that: an index that moves between
# them hands the reviewer diff A while the marker records diff B, which is the
# unreviewed-diff authorization this whole change exists to close. Bracketing with a
# before/after hash is NOT sufficient either — an A->B->A change leaves both hashes
# equal to A while the diff came from B.
#
# Why BEFORE the exclusion checks. Verifying the policy and logic against the live index
# and only then snapshotting leaves a window in which a concurrent `git add` places a
# modified .claude/review-exclude into the snapshot AFTER its integrity check passed —
# and since that path is itself eligible for exclusion, the marker could authorize an
# unreviewed policy that becomes trusted once committed. One snapshot, taken first,
# means the bytes that were checked are the bytes that get reviewed and hashed.
#
# Copying the index file removes the race rather than narrowing it: git writes the index
# atomically (write to index.lock, then rename), so `cp` observes exactly one complete
# version, and every read below is pinned to it via GIT_INDEX_FILE.
_INDEX_SNAPSHOT=$(mktemp -t busdriver-index-XXXXXX) || {
  echo "❌ Could not create an index snapshot — refusing to review" >&2
  write_terminal_status setup_error
  exit 1
}
if ! cp "$(git rev-parse --git-path index)" "$_INDEX_SNAPSHOT" 2>/dev/null; then
  echo "❌ Could not snapshot the git index — refusing to review" >&2
  write_terminal_status setup_error
  exit 1
fi
# Exported here, so the exclusion guards' `git status` and every later `git diff
# --cached` read the SAME index. The EXIT trap unlinks it.
export GIT_INDEX_FILE="$_INDEX_SNAPSHOT"

# shellcheck source=../../../scripts/lib/exclusion-integrity.sh
if ! source "$SCRIPT_DIR/../../../scripts/lib/exclusion-integrity.sh" 2>/dev/null; then
  echo "⚠️  Could not load the exclusion-integrity guard — reviewing with NO exclusions" >&2
  REVIEW_EXCLUDE_ARGS=()
else
  _excl_worktree=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  # WHICH commit the exclusion inputs must match is mode-dependent, and getting it
  # wrong is a self-review bypass.
  #
  # Commit mode: the pinned HEAD. The patterns are already-committed history, and the
  # staged diff is what is under review.
  #
  # PR mode: the MERGE BASE, never the branch's own HEAD. The branch is the artifact
  # under review, so validating its policy against its own tip only proves the PR is
  # self-consistent — a PR that commits `*` into .claude/review-exclude would be
  # "clean" and would then hide the rest of its own diff from the reviewer. The
  # question is whether these patterns were reviewed BEFORE this branch, which is the
  # merge base. An unresolvable base is not a licence to trust the branch's copy:
  # leave it empty and let the guard refuse, which degrades to reviewing everything.
  if [ "$REVIEW_MODE" = "pr" ]; then
    # Against the PINNED commit, not the mutable HEAD ref: resolving the base from HEAD
    # while the reviewed artifact is _HEAD_SHA lets a concurrent HEAD move source the
    # exclusion inputs from a different history than the one under review — the same
    # check-versus-use split this block exists to close.
    # Pin the BASE ref too. Pinning only the tip leaves PR_BASE_BRANCH a mutable ref that
    # the exclusion anchor, the reviewer diff and the marker hash each resolve
    # independently: an A->B->A base transition lets the reviewer inspect B's diff while
    # the marker hashes A, and the gate at A then accepts that mismatched review.
    _PR_BASE_SHA=$(git rev-parse --verify "$(resolve_pr_base_branch)" 2>/dev/null || echo "")
    if [ -n "$_PR_BASE_SHA" ]; then
      _excl_base=$(git merge-base "$_PR_BASE_SHA" "${_HEAD_SHA:-HEAD}" 2>/dev/null || echo "")
    else
      _excl_base=""
    fi
  else
    _excl_base="${_HEAD_SHA:-HEAD}"
  fi
  # BOTH inputs, both before use. The policy (which patterns) and the logic (which
  # parses them) each decide what the reviewer never sees, so verifying only one leaves
  # the other as an unguarded lever.
  if [ -z "$_excl_base" ]; then
    echo "⚠️  Could not resolve a reviewed base for the exclusion inputs — reviewing with NO exclusions" >&2
    REVIEW_EXCLUDE_ARGS=()
  elif ! verify_exclusion_policy "$_excl_worktree" "$STATE_DIR" "$_excl_base"; then
    echo "⚠️  Exclusion policy failed its integrity check — reviewing with NO exclusions" >&2
    echo "    $EXCL_LOGIC_ERROR" >&2
    REVIEW_EXCLUDE_ARGS=()
  elif ! verify_exclusion_logic "$_excl_worktree" "$SCRIPT_DIR" "$_excl_base"; then
    echo "⚠️  Exclusion logic failed its integrity check — reviewing with NO exclusions" >&2
    echo "    $EXCL_LOGIC_ERROR" >&2
    REVIEW_EXCLUDE_ARGS=()
  else
    # Source the path the guard VALIDATED, never the un-collapsed original (PR #280).
    # For an in-worktree logic file that path is a temp file holding HEAD's committed
    # bytes, so nothing can swap it between verification and use.
    # Point the parser at the COMMITTED policy bytes the guard just materialised, so
    # the patterns actually applied are the ones that were verified. Assigned here (not
    # exported) immediately before the source, so any ambient value is overwritten.
    _BUSDRIVER_PINNED_REVIEW_EXCLUDE="${EXCL_POLICY_SOURCE:-}"
    # PROVE the parser honoured the pin; do not assume it. The logic is materialised
    # from the anchor commit, and in PR mode that is the MERGE BASE — a version that
    # predates this override and therefore reads the branch's LIVE policy instead. A PR
    # could then commit a wildcard exclusion, hide its own diff, and reach the
    # excluded-only auto-pass even though the safe base policy was pinned correctly.
    #
    # Append a sentinel pattern to the pinned copy and look for it in the built args: it
    # can only appear if the parser actually read the pinned file. Absent ⇒ this logic
    # does not support pinning ⇒ its patterns came from an unverified source ⇒ use none.
    # The sentinel itself is inert (it excludes a path name nothing can have).
    # UNPREDICTABLE, not merely unique. This challenge is checked against output from a
    # parser that may be reading the attacker-controlled live policy, so a guessable
    # value is forgeable: $$ is observable and $RANDOM is 15 bits, so a PR could list
    # candidate probe patterns alongside a wildcard exclusion and have one of them
    # match, "proving" a pin that never happened and keeping its malicious exclusions.
    # 128 bits from /dev/urandom makes that infeasible; no randomness means no proof,
    # which is a refusal.
    _excl_probe_rand=$(LC_ALL=C command od -An -N16 -tx1 /dev/urandom 2>/dev/null | command tr -d ' \n' || echo "")
    _excl_probe="__busdriver_pin_probe_${_excl_probe_rand}"
    if [ ${#_excl_probe_rand} -lt 32 ]; then
      # DO NOT SOURCE. Clearing the pin and carrying on was a fail-open: logic predating
      # the override would reload the attacker-controlled LIVE policy, and the emptied
      # EXCL_POLICY_SOURCE simultaneously disabled the sentinel check that would have
      # caught it. Without a challenge there is no way to prove the pin held, so the
      # only safe move is to not run that parser at all.
      echo "⚠️  No usable randomness for the exclusion pin probe — reviewing with NO exclusions" >&2
      REVIEW_EXCLUDE_ARGS=()
      _BUSDRIVER_PINNED_REVIEW_EXCLUDE=""
    elif [ -n "${_BUSDRIVER_PINNED_REVIEW_EXCLUDE:-}" ]; then
      # LEADING newline: a policy whose last line has no trailing newline would
      # otherwise have the sentinel concatenated onto that final pattern, so neither
      # caller sees a standalone :(exclude)<probe> and both conclude the pin was
      # ignored — the producer would disable every exclusion and the dispatcher would
      # reject a perfectly valid PASS-EXCLUDED marker. The extra blank line is inert;
      # the parser skips empty lines.
      # Guarded for the same reason as the source below: an unguarded redirection that
      # fails under `set -e` exits before the no-exclusions fallback and before any
      # terminal status is written, stranding automation on a stale PENDING.
      if ! printf '\n%s\n' "$_excl_probe" >> "$_BUSDRIVER_PINNED_REVIEW_EXCLUDE"; then
        echo "⚠️  Could not write the exclusion pin probe — reviewing with NO exclusions" >&2
        REVIEW_EXCLUDE_ARGS=()
        _BUSDRIVER_PINNED_REVIEW_EXCLUDE=""
        _excl_probe_rand=""
      fi
    fi
    if [ ${#_excl_probe_rand} -ge 32 ]; then
      # Guard the source. As a bare command under `set -e` a failure here exits the loop
      # immediately — before REVIEW_EXCLUDE_ARGS is cleared and before any terminal
      # status is written, so the documented "review with no exclusions" fallback never
      # runs and automation is left reading a stale PENDING state.
      # shellcheck source=lib/exclude-generated.sh
      if ! source "$EXCL_LOGIC_SOURCE"; then
        echo "⚠️  Could not load the verified exclusion parser — reviewing with NO exclusions" >&2
        REVIEW_EXCLUDE_ARGS=()
      fi
    fi
    _BUSDRIVER_PINNED_REVIEW_EXCLUDE=""
    # EXACT match, and the same comparison the strip below uses. A substring test
    # accepted an element merely CONTAINING the probe — an older parser reading the live
    # policy could return a suffix-bearing argument that satisfied the check, survived a
    # strip that removes only exact matches, and left the attacker-controlled live
    # exclusions in force.
    _excl_probe_seen=no
    for _excl_arg in ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}; do
      [ "$_excl_arg" = ":(exclude)$_excl_probe" ] && _excl_probe_seen=yes && break
    done
    if [ ${#_excl_probe_rand} -lt 32 ]; then
      : # already handled above: nothing was sourced, exclusions are empty
    elif [ -n "${EXCL_POLICY_SOURCE:-}" ] && [ "$_excl_probe_seen" != yes ]; then
      echo "⚠️  The exclusion parser at the review anchor does not support a pinned policy" >&2
      echo "    (it would read the live, unverified one) — reviewing with NO exclusions" >&2
      REVIEW_EXCLUDE_ARGS=()
    else
      # STRIP the sentinel. Leaving it in place turns it into a live
      # `:(exclude)__busdriver_pin_probe_<pid>_<random>` pathspec, and the name is
      # derivable — a file staged under it would be dropped from the reviewer's diff
      # while the full-snapshot marker still authorised it. It has done its job the
      # moment we observed it.
      _excl_kept=()
      for _excl_arg in ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}; do
        [ "$_excl_arg" = ":(exclude)$_excl_probe" ] && continue
        _excl_kept+=("$_excl_arg")
      done
      REVIEW_EXCLUDE_ARGS=(${_excl_kept[@]+"${_excl_kept[@]}"})
    fi
  fi
  # Unconditional: verify_exclusion_policy can succeed (leaving a pinned temp) and
  # verify_exclusion_logic then fail, and the source itself can fail — both paths
  # previously leaked the policy snapshot. Cleaning here covers every branch above.
  [ -n "${EXCL_LOGIC_PINNED_TMP:-}" ] && rm -f "$EXCL_LOGIC_PINNED_TMP"
  [ -n "${EXCL_POLICY_PINNED_TMP:-}" ] && rm -f "$EXCL_POLICY_PINNED_TMP"
  EXCL_LOGIC_PINNED_TMP=""
  EXCL_POLICY_PINNED_TMP=""
fi

# Source SAST, smart context, docs context, and markdown checker
# shellcheck source=lib/sast-runner.sh
source "$SCRIPT_DIR/lib/sast-runner.sh"
# shellcheck source=lib/smart-context.sh
source "$SCRIPT_DIR/lib/smart-context.sh"
# shellcheck source=lib/docs-context.sh
source "$SCRIPT_DIR/lib/docs-context.sh"
# shellcheck source=lib/markdown-checker.sh
source "$SCRIPT_DIR/lib/markdown-checker.sh"

# Capture diff for scope control (excluding auto-generated files)
if [ "$REVIEW_MODE" = "pr" ]; then
  echo "📋 Capturing branch diff (${PR_BASE_BRANCH}...HEAD)..."
  # #576: the PINNED tip, not the mutable HEAD ref — otherwise exclusions anchored on
  # the merge base can mix with material from a different commit, and an A->B->A
  # transition lets a review of one snapshot authorise another.
  # No mutable fallback, for the same reason as the base: if _HEAD_SHA never resolved,
  # every later capture and compute_pr_diff_hash would independently re-resolve HEAD, and
  # an A->B->A transition could show the reviewer B while binding the marker to A.
  if [ -z "${_HEAD_SHA:-}" ]; then
    echo "❌ Could not resolve HEAD to a commit — refusing to review against a moving tip." >&2
    write_terminal_status setup_error
    exit 1
  fi
  _PR_TIP="$_HEAD_SHA"
  # Now that the exclusion block has resolved _PR_BASE_SHA, freeze the base ref here —
  # at the point of first use, and after the origin/ normalisation.
  #
  # There is NO fallback to the branch name. Falling back to a mutable ref is the same
  # bug in a quieter costume: the file list, the reviewer diff and the marker hash each
  # resolve it separately, so a ref that appears or moves between those calls reopens
  # the review-to-marker gap on exactly the path where something already went wrong.
  # An unpinnable base is a refusal.
  if [ -z "$_PR_BASE_SHA" ]; then
    _PR_BASE_SHA=$(git rev-parse --verify "$PR_BASE_BRANCH" 2>/dev/null || echo "")
  fi
  if [ -z "$_PR_BASE_SHA" ]; then
    echo "❌ Could not resolve $PR_BASE_BRANCH to a commit — refusing to review against a moving base." >&2
    echo "   Fetch the base branch (git fetch origin) and re-run." >&2
    write_terminal_status setup_error
    exit 1
  fi
  _PR_BASE_REF="$_PR_BASE_SHA"
  # Checked explicitly, exactly as the commit-mode sibling is. A bare assignment fails
  # the script under `set -e` BEFORE write_terminal_status runs, and this script has no
  # ERR trap — so a git/config/object failure here strands the review in a stale PENDING
  # rather than reporting a setup error.
  if ! ALL_STAGED_FILES=$(git diff --name-only "${_PR_BASE_REF}...${_PR_TIP}"); then
    echo "❌ Could not list the files changed between the base and the branch tip — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  # #811: the cross-run history is stamped with the SAME pinned pair the review
  # itself uses — derived from the ids above, never re-resolved. Re-resolving is
  # what the pinning exists to prevent, and #576 already refuses to proceed when
  # either endpoint cannot be pinned, so there is nothing left for a post-hoc
  # drift check to catch.
  PR_REVIEWED_HEAD_SHA="$_PR_TIP"
  PR_REVIEWED_MERGE_BASE=$(git merge-base "$_PR_BASE_REF" "$_PR_TIP" 2>/dev/null || true)
  # #438 follow-up: same deterministic pin as compute_pr_diff_hash — a hostile
  # diff.external/textconv config must not be able to corrupt the material the
  # reviewer actually reads.
  # --text for the same reason as commit mode: --no-textconv does NOT defeat a committed
  # `.gitattributes` `-diff` rule, so a PR adding `*.sh -diff` reduces its own changed
  # source to an opaque "Binary files differ" line while the marker stays valid.
  _staged_diff_max="${LITMUS_MAX_DIFF_BYTES:-10485760}"
  case "$_staged_diff_max" in
    ''|*[!0-9]*) _staged_diff_max=10485760 ;;
    ??????????????????*) _staged_diff_max=10485760 ;;
  esac
  # CLAMP. The variable is ENV — repo-injectable via a committed settings.json `env`
  # block (#325 / ADR 0016) — so an 18-digit value would pass the digit check above and
  # disable this guard outright. The override may LOWER the cap; it may never raise it
  # past what the guard exists to bound.
  # Force BASE 10 before any arithmetic. A zero-padded value like `09` is all digits, so
  # it passes the checks above, but `$(( 09 + 2 ))` is an invalid octal literal — and a
  # bash arithmetic error is NOT catchable by the ERR trap, so it kills the script before
  # write_terminal_status runs and strands the review in a stale PENDING. The variable is
  # repo-injectable (#325 / ADR 0016), so that is a reliable denial, not a fluke.
  _staged_diff_max=$((10#$_staged_diff_max))
  if [ "$_staged_diff_max" -gt 67108864 ]; then
    _staged_diff_max=67108864
  fi
  # ONE rendering, captured to a bounded temp file — then compared against itself.
  #
  # The previous shape rendered the diff TWICE: once streamed into `wc -c` for the size
  # cap, once into the variable. Comparing those two by LENGTH cannot prove they are the
  # same bytes — mutable diff config or .gitattributes between the two renderings can
  # produce same-length, different content, so the reviewer could read one thing while
  # the marker authorised another. Rendering once removes the comparison instead of
  # trying to strengthen it.
  #
  # `head -c` bounds the allocation by construction at one byte past the cap, which is
  # also how "too large" is detected. The file-vs-variable byte comparison then catches
  # what command substitution silently does to the content: it strips NUL bytes (which
  # --text can put in the stream) and one trailing newline. Anything beyond that single
  # newline means the reviewer would not be seeing what the marker binds.
  #
  # git's own status is recorded out-of-band: `|| true` would mask a real failure
  # alongside the expected SIGPIPE when head closes the pipe. SIGPIPE (141) is accepted
  # ONLY when the bound was actually hit.
  _diff_tmp=$(mktemp -t busdriver-branch-diff-XXXXXX) || {
    echo "❌ Could not create a temp file for the branch-diff capture — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  }
  _diff_rc_file=$(mktemp -t busdriver-diffrc-XXXXXX) || {
    rm -f "$_diff_tmp"
    echo "❌ Could not create a temp file for the branch-diff capture — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  }
  # `if` form, not `{ cmd; echo $?; }`: under `set -e` a nonzero git status —
  # including the expected SIGPIPE 141 when head reaches the bound — kills the
  # producer group BEFORE the status is recorded, aborting the script past the
  # exit-2/setup-error handling and leaking both temp files. An `if` condition
  # suspends `set -e`, so the status is always captured.
  # Every step guarded: under `set -euo pipefail` an unwritable temp, a failed `head`,
  # or a failed read would abort the script without write_terminal_status. The temps are
  # also on the EXIT trap, so no exit path here can leak them.
  if ! { if git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff --no-textconv --text --ignore-submodules=none "${_PR_BASE_REF}...${_PR_TIP}" -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null; then echo 0 > "$_diff_rc_file"; else echo $? > "$_diff_rc_file"; fi; } | head -c "$(( _staged_diff_max + 2 ))" > "$_diff_tmp"; then
    echo "❌ Could not capture the diff — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! _diff_rc=$(cat "$_diff_rc_file"); then
    echo "❌ Could not read the diff capture status — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  rm -f "$_diff_rc_file"; _diff_rc_file=""
  if ! _staged_diff_bytes=$(wc -c < "$_diff_tmp" | tr -d ' '); then
    echo "❌ Could not size the captured diff — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! STAGED_DIFF=$(cat "$_diff_tmp"); then
    echo "❌ Could not read the captured diff — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  rm -f "$_diff_tmp"; _diff_tmp=""
  _captured_bytes=$(printf '%s' "$STAGED_DIFF" | wc -c | tr -d ' ')
  # Reject a NEGATIVE delta as well: mutable diff config can make the second rendering
  # LARGER than the measured one, and a `> 1` test reads that growth as "fine" — after
  # the oversized output has already been loaded into the shell, which is exactly what
  # the streaming measurement exists to prevent. Only 0 or the single trailing newline
  # `$( )` strips is acceptable.
  # Hitting the bound means the second rendering exceeded the cap — TOO_LARGE, and the
  # allocation stopped there rather than growing without limit.
  # Only 0, or SIGPIPE at the bound, is acceptable.
  if [ "${_diff_rc:-1}" -ne 0 ] && { [ "${_diff_rc:-1}" -ne 141 ] || [ "${_captured_bytes:-0}" -le "$_staged_diff_max" ]; }; then
    echo "❌ The diff capture failed (git exit ${_diff_rc}) — refusing to review incomplete material." >&2
    write_terminal_status setup_error
    exit 1
  fi
  if [ "${_captured_bytes:-0}" -gt "$_staged_diff_max" ]; then
    echo "❌ The diff grew past ${_staged_diff_max} bytes on capture; refusing to review a truncated view." >&2
    echo "   Split the change, or exclude the large binary via $STATE_DIR/review-exclude." >&2
    write_terminal_status too_large
    exit 2
  fi
  _capture_delta=$(( ${_staged_diff_bytes:-0} - ${_captured_bytes:-0} ))
  if [ "$_capture_delta" -gt 1 ] || [ "$_capture_delta" -lt 0 ]; then
    echo "❌ The branch diff lost bytes on capture (${_staged_diff_bytes} rendered, ${_captured_bytes} captured)." >&2
    echo "   NUL bytes cannot be represented in the review prompt, so the reviewer would not" >&2
    echo "   see what the marker authorises. Exclude the binary, or split the PR." >&2
    write_terminal_status setup_error
    exit 1
  fi
  # Capture the gate-binding diff hash NOW, before the (minutes-long) Codex review,
  # so the Codex-lead artifact binds to the diff the lead actually reviews. Using a
  # hash re-derived after the review would drift if HEAD/base moved mid-review.
  # compute_pr_diff_hash (no exclusions) matches the gate's binding token exactly.
  PR_REVIEWED_DIFF_HASH=$(compute_pr_diff_hash "$_PR_BASE_REF" "$_PR_TIP" 2>/dev/null || true)
  if ! FILTERED_FILES=$(git diff --name-only "${_PR_BASE_REF}...${_PR_TIP}" -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}); then
    echo "❌ Could not list the reviewable files for this branch — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
else
  echo "📋 Capturing staged changes..."
  # The index snapshot was taken and exported before the exclusion checks above.
  # Pin the comparison BASE as well. `git diff --cached` is index-vs-HEAD, and each
  # invocation re-resolves HEAD, so a snapshot of only the index still lets an A->B->A
  # HEAD transition make the hash and the reviewed material describe different changes.
  # Naming the commit explicitly makes every read below compare the same two endpoints.
  # It stays byte-identical to the gate's implicit form while HEAD is unchanged — and if
  # HEAD did move before the commit, the gate's recomputation simply differs and blocks,
  # which is the correct fail-closed outcome. Unborn HEAD (no commits yet) has no base
  # to pin, so the operand is omitted there.
  # Pick the hash utility ONCE, by availability. `(sha256sum || shasum)` in a single
  # pipe is a fail-OPEN: if sha256sum consumes part of stdin and then dies, shasum
  # hashes only the unread REMAINDER and the pipeline still reports success with a
  # valid-looking digest for a truncated stream. pre-commit-gate.sh selects by
  # availability for exactly this reason (CodeRabbit, PR #577); the minter must match.
  # `command` is not decoration. An EXPORTED SHELL FUNCTION named sha256sum/shasum/od/tr
  # is inherited through the environment — the same repo-injectable channel #325/ADR 0016
  # closed for env vars — and would be found by `command -v` and then run in preference to
  # the real binary. A forged hash utility emits one constant digest for every diff and
  # defeats marker binding outright; a forged `od` makes the exclusion pin challenge
  # predictable. The `command` builtin bypasses functions and aliases and runs the PATH
  # executable. (PATH itself is out of scope here: the gates already launch under a fixed
  # PATH, and a PATH that can forge `git` defeats every check in this file regardless.)
  # #576: resolve the hash utility to an ABSOLUTE path inside a trusted directory.
  # `command -v` walks PATH, and prepending /usr/bin:/bin is not sufficient on its own —
  # macOS ships sha256sum in /sbin, not /usr/bin, so the lookup falls straight through to
  # the repo-injectable tail of PATH and a planted sha256sum wins. Search the trusted
  # system directories explicitly instead, and refuse if none of them has one: a hash we
  # cannot trust is worse than no hash, because the whole marker binding rests on it.
  _REVIEW_HASH_CMD=()
  for _d in /usr/bin /bin /sbin /usr/sbin; do
    if [ -x "$_d/sha256sum" ]; then _REVIEW_HASH_CMD=("$_d/sha256sum"); break; fi
    if [ -x "$_d/shasum" ]; then _REVIEW_HASH_CMD=("$_d/shasum" -a 256); break; fi
  done
  if [ ${#_REVIEW_HASH_CMD[@]} -eq 0 ]; then
    rm -f "$_INDEX_SNAPSHOT"
    echo "❌ No SHA-256 utility in a trusted system directory — cannot bind a review marker" >&2
    write_terminal_status setup_error
    exit 1
  fi

  # ADR 0067 (#1365): a merge of main into a branch would otherwise be reviewed on main's own
  # landed code. The helper answers NARROWED only when it proved every condition and logged it;
  # anything else, its own failure included, keeps the review against HEAD.
  if [ -n "$_HEAD_SHA" ] && [ -f "$(git rev-parse --git-path MERGE_HEAD 2>/dev/null)" ]; then
    _MERGING=1
    _merge_answer=$(/usr/bin/env python3 -I -B "$SCRIPT_DIR/lib/merge_review_base.py" "$_HEAD_SHA" "$STATE_DIR" \
      ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}) || _merge_answer="FULL the merge check did not run"
    _merge_form='^NARROWED ([0-9a-f]{40,64}) ([0-9a-f]{40,64}) ([0-9]{1,3}) ([^[:space:]]+)$'
    if [[ "$_merge_answer" =~ $_merge_form ]]; then
      _merge_tree=${BASH_REMATCH[1]} _merge_commit=${BASH_REMATCH[2]} _merge_default=${BASH_REMATCH[4]}
      # Size and reviewer must see the same lines: a moved file whole, a "binary" one as text,
      # a submodule as one changed line, whatever the diff.* settings say. The helper measures the
      # diff with the same options (a test compares them).
      _REVIEW_BASE=(--no-color --text --no-renames --ignore-submodules=none --submodule=short --inter-hunk-context=0 "$_merge_tree")
      _MERGE_CONTEXT=("--unified=${BASH_REMATCH[3]}")
      _MERGE_VIEW=1
      echo "ℹ️  Reviewing what git did not merge by itself (${_merge_commit:0:12} from origin's $_merge_default)"
    else
      echo "ℹ️  Reviewing the whole merge: ${_merge_answer#FULL }"
    fi
  fi

  # THE CANONICAL MARKER-HASH FORM — byte-identical to pre-commit-gate.sh (which
  # documents why each flag is load-bearing) and to the three sites in
  # dispatcher-commit-block.sh. Asserted by tests/test-litmus-marker-binding.sh.
  if ! REVIEWED_DIFF_HASH=$(GIT_INDEX_FILE="$_INDEX_SNAPSHOT" git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none ${_HEAD_BASE[@]+"${_HEAD_BASE[@]}"} 2>/dev/null | "${_REVIEW_HASH_CMD[@]}" | cut -d' ' -f1); then
    rm -f "$_INDEX_SNAPSHOT"
    echo "❌ Could not hash the staged diff — refusing to mint a review marker" >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! ALL_STAGED_FILES=$(GIT_INDEX_FILE="$_INDEX_SNAPSHOT" git diff --cached --name-only ${_REVIEW_BASE[@]+"${_REVIEW_BASE[@]}"}); then
    echo "❌ Could not list staged files from the index snapshot — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  # Pinned exactly like the marker hash. Pinning only the marker would be worse than
  # useless: a diff.external/textconv driver emitting empty or constant output would
  # hide staged content from the REVIEWER while the marker still bound the real index,
  # so the gate would certify content nobody read.
  # `--text` is NOT cosmetic here. `--no-textconv` does not neutralize a `.gitattributes`
  # `-diff` (binary) rule, and a committed `*.sh -diff` renders every staged shell script
  # as "Binary files a/x and b/x differ" — the reviewer receives NO source at all, while
  # the marker (bound via --full-index blob SHAs) stays perfectly valid and the gate
  # accepts it. Same blinding class as the textconv collapse, different lever. `--text`
  # forces the textual rendering back. Measured: with `*.sh -diff` the diff shows only
  # the Binary line; with --text the full hunk returns.
  _staged_diff_max="${LITMUS_MAX_DIFF_BYTES:-10485760}"
  # Digit-only is not enough: a value beyond the shell's integer range makes the
  # `-gt` test an "integer expression expected" ERROR, and because that test is an `if`
  # condition the failure is swallowed and the cap is skipped entirely — the whole diff
  # then lands in STAGED_DIFF. Bound the length so the comparison can never overflow.
  case "$_staged_diff_max" in
    ''|*[!0-9]*) _staged_diff_max=10485760 ;;
    ??????????????????*) _staged_diff_max=10485760 ;;
  esac
  # CLAMP. The variable is ENV — repo-injectable via a committed settings.json `env`
  # block (#325 / ADR 0016) — so an 18-digit value would pass the digit check above and
  # disable this guard outright. The override may LOWER the cap; it may never raise it
  # past what the guard exists to bound.
  # Force BASE 10 before any arithmetic. A zero-padded value like `09` is all digits, so
  # it passes the checks above, but `$(( 09 + 2 ))` is an invalid octal literal — and a
  # bash arithmetic error is NOT catchable by the ERR trap, so it kills the script before
  # write_terminal_status runs and strands the review in a stale PENDING. The variable is
  # repo-injectable (#325 / ADR 0016), so that is a reliable denial, not a fluke.
  _staged_diff_max=$((10#$_staged_diff_max))
  if [ "$_staged_diff_max" -gt 67108864 ]; then
    _staged_diff_max=67108864
  fi
  # ONE rendering, captured to a bounded temp file — then compared against itself.
  #
  # The previous shape rendered the diff TWICE: once streamed into `wc -c` for the size
  # cap, once into the variable. Comparing those two by LENGTH cannot prove they are the
  # same bytes — mutable diff config or .gitattributes between the two renderings can
  # produce same-length, different content, so the reviewer could read one thing while
  # the marker authorised another. Rendering once removes the comparison instead of
  # trying to strengthen it.
  #
  # `head -c` bounds the allocation by construction at one byte past the cap, which is
  # also how "too large" is detected. The file-vs-variable byte comparison then catches
  # what command substitution silently does to the content: it strips NUL bytes (which
  # --text can put in the stream) and one trailing newline. Anything beyond that single
  # newline means the reviewer would not be seeing what the marker binds.
  #
  # git's own status is recorded out-of-band: `|| true` would mask a real failure
  # alongside the expected SIGPIPE when head closes the pipe. SIGPIPE (141) is accepted
  # ONLY when the bound was actually hit.
  _diff_tmp=$(mktemp -t busdriver-staged-diff-XXXXXX) || {
    echo "❌ Could not create a temp file for the staged-diff capture — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  }
  _diff_rc_file=$(mktemp -t busdriver-diffrc-XXXXXX) || {
    rm -f "$_diff_tmp"
    echo "❌ Could not create a temp file for the staged-diff capture — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  }
  # `if` form, not `{ cmd; echo $?; }`: under `set -e` a nonzero git status —
  # including the expected SIGPIPE 141 when head reaches the bound — kills the
  # producer group BEFORE the status is recorded, aborting the script past the
  # exit-2/setup-error handling and leaking both temp files. An `if` condition
  # suspends `set -e`, so the status is always captured.
  # Every step guarded: under `set -euo pipefail` an unwritable temp, a failed `head`,
  # or a failed read would abort the script without write_terminal_status. The temps are
  # also on the EXIT trap, so no exit path here can leak them.
  if ! { if GIT_INDEX_FILE="$_INDEX_SNAPSHOT" git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --text --ignore-submodules=none --no-color ${_MERGE_CONTEXT[@]+"${_MERGE_CONTEXT[@]}"} ${_REVIEW_BASE[@]+"${_REVIEW_BASE[@]}"} -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null; then echo 0 > "$_diff_rc_file"; else echo $? > "$_diff_rc_file"; fi; } | head -c "$(( _staged_diff_max + 2 ))" > "$_diff_tmp"; then
    echo "❌ Could not capture the diff — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! _diff_rc=$(cat "$_diff_rc_file"); then
    echo "❌ Could not read the diff capture status — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  rm -f "$_diff_rc_file"; _diff_rc_file=""
  if ! _staged_diff_bytes=$(wc -c < "$_diff_tmp" | tr -d ' '); then
    echo "❌ Could not size the captured diff — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! STAGED_DIFF=$(cat "$_diff_tmp"); then
    echo "❌ Could not read the captured diff — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  rm -f "$_diff_tmp"; _diff_tmp=""
  _captured_bytes=$(printf '%s' "$STAGED_DIFF" | wc -c | tr -d ' ')
  # Reject a NEGATIVE delta as well: mutable diff config can make the second rendering
  # LARGER than the measured one, and a `> 1` test reads that growth as "fine" — after
  # the oversized output has already been loaded into the shell, which is exactly what
  # the streaming measurement exists to prevent. Only 0 or the single trailing newline
  # `$( )` strips is acceptable.
  # Hitting the bound means the second rendering exceeded the cap — TOO_LARGE, and the
  # allocation stopped there rather than growing without limit.
  # Only 0, or SIGPIPE at the bound, is acceptable.
  if [ "${_diff_rc:-1}" -ne 0 ] && { [ "${_diff_rc:-1}" -ne 141 ] || [ "${_captured_bytes:-0}" -le "$_staged_diff_max" ]; }; then
    echo "❌ The diff capture failed (git exit ${_diff_rc}) — refusing to review incomplete material." >&2
    write_terminal_status setup_error
    exit 1
  fi
  if [ "${_captured_bytes:-0}" -gt "$_staged_diff_max" ]; then
    echo "❌ The diff grew past ${_staged_diff_max} bytes on capture; refusing to review a truncated view." >&2
    echo "   Split the change, or exclude the large binary via $STATE_DIR/review-exclude." >&2
    write_terminal_status too_large
    exit 2
  fi
  _capture_delta=$(( ${_staged_diff_bytes:-0} - ${_captured_bytes:-0} ))
  if [ "$_capture_delta" -gt 1 ] || [ "$_capture_delta" -lt 0 ]; then
    echo "❌ The staged diff lost bytes on capture (${_staged_diff_bytes} rendered, ${_captured_bytes} captured)." >&2
    echo "   NUL bytes in binary content cannot be represented in the review prompt, so the" >&2
    echo "   reviewer would not see what the marker authorises. Exclude the binary via" >&2
    echo "   $STATE_DIR/review-exclude, or split the commit." >&2
    write_terminal_status setup_error
    exit 1
  fi
  if ! FILTERED_FILES=$(GIT_INDEX_FILE="$_INDEX_SNAPSHOT" git diff --cached --name-only ${_REVIEW_BASE[@]+"${_REVIEW_BASE[@]}"} -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}); then
    echo "❌ Could not list reviewable files from the index snapshot — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
  if [ -n "$_MERGE_VIEW" ] && [ -z "$STAGED_DIFF" ]; then
    # The helper saw a difference, so this is a failed read, never "nothing to review".
    echo "❌ The merge review came out empty — refusing to pass it unread" >&2
    write_terminal_status setup_error
    exit 1
  fi
  # Already exported above, before the exclusion checks. Everything downstream — the
  # size calculation, SAST/markdown file lists, DIFF_FOR_FILTER, and above all the
  # short-circuit path classification — therefore reads the same snapshot; from the LIVE
  # index an A->B->A change would let the short-circuit classify B as passive prose
  # while the marker names A. (Worktree-reading scanners still see live files; an index
  # snapshot cannot fix that, and the marker binds the index, which the gate re-derives.)
  if [ -z "$REVIEWED_DIFF_HASH" ]; then
    echo "❌ Empty staged-diff hash — refusing to mint a review marker" >&2
    write_terminal_status setup_error
    exit 1
  fi
fi

# #576: every commit-mode marker write goes through this. Fail CLOSED — a marker
# with no reviewed-diff binding is the bearer token #545 set out to abolish, so an
# uncaptured or malformed hash must refuse the marker, never fall back to a fresh
# `git diff --cached` (that fallback IS the bug).
require_reviewed_diff_hash() {
  # This run is about to mint a marker, which SUPERSEDES any builtin handoff still armed
  # from an earlier run. Retiring it here is what stops that run's delayed writer from
  # overwriting this marker with its older hash: the writer refuses when the pointer no
  # longer names its own review, and a missing pointer is exactly that. Arming-side
  # exclusivity alone could not cover this — run A exits 3 and releases the review lock,
  # so run B reaches an ordinary PASS without ever touching A's pointer.
  # VALIDATE FIRST, destroy second. Retiring the handoff before checking our own hash
  # meant a run that then failed validation had already destroyed another review's valid
  # handoff — while being unable to mint any replacement marker itself.
  if [[ ! "${REVIEWED_DIFF_HASH:-}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "❌ no reviewed staged-diff hash was captured — refusing to write a review marker" >&2
    write_terminal_status setup_error
    exit 1
  fi
  # Only now that this run can actually mint a marker does it SUPERSEDE any builtin
  # handoff still armed from an earlier run — that is what stops the earlier run's
  # delayed writer from overwriting this marker with its older hash (its writer refuses
  # when the pointer no longer names its own review, and a missing pointer is exactly
  # that). Deliberately NOT sweeping *.claim.* — a claim means a writer has already won
  # the rename and owns the turn; deleting it would re-open the race the claim closes.
  # RESIDUAL (#790): a writer that already holds a claim can still publish its older
  # marker after this run publishes a newer one. Hash binding keeps that fail-closed —
  # the gate blocks a marker that no longer matches the index — so the cost is a
  # spurious block and a re-run, not an unreviewed commit. Ordering the two writers
  # needs a handoff lock spanning the agent phase; out of scope for #576.
  rm -f "$STATE_DIR/builtin-review-prompt-path.local" 2>/dev/null || true
  rm -f "$STATE_DIR"/builtin-review-*.hash 2>/dev/null || true
}

# Detect what was excluded
EXCLUDED_FILES=""
if [ -n "$ALL_STAGED_FILES" ] && [ -n "$FILTERED_FILES" ]; then
  EXCLUDED_FILES=$(comm -23 <(echo "$ALL_STAGED_FILES" | sort) <(echo "$FILTERED_FILES" | sort))
elif [ -n "$ALL_STAGED_FILES" ]; then
  EXCLUDED_FILES="$ALL_STAGED_FILES"
fi

if [ -n "$EXCLUDED_FILES" ]; then
  EXCLUDED_COUNT=$(echo "$EXCLUDED_FILES" | wc -l | tr -d ' ')
  echo "   Excluded $EXCLUDED_COUNT auto-generated file(s):"
  echo "$EXCLUDED_FILES" | while IFS= read -r f; do echo "     - $f"; done
fi

# If all staged files were excluded, auto-pass
if [ -z "$STAGED_DIFF" ]; then
  if [ -n "$ALL_STAGED_FILES" ]; then
    echo ""
    echo "✅ All changed files are excluded from review — skipping review"
    echo ""
    # #847 A4: this completion charges no attempt, so it must be recorded — otherwise an
    # abandoned cycle resumed and then passed here would be resumed again. Both modes call this
    # immediately before publishing, after every refusal: a cycle that is not open (ledger_admit)
    # or a record that cannot be appended publishes nothing and keeps state and history.
    _xo_complete() {
      _XO_CYCLE=$(get_yaml_value cycle_id "$STATE_FILE" 2>/dev/null || true)
      _XO_LINEAGE=$(get_yaml_value lineage_id "$STATE_FILE" 2>/dev/null || true)
      case "$_XO_CYCLE" in ""|null) return 0 ;; esac
      if ledger_admit "$_XO_LINEAGE" "$_XO_CYCLE" \
         && ledger_append pass "lineage_id=$_XO_LINEAGE" "cycle_id=$_XO_CYCLE" "review_basis=excluded_only" \
         && ledger_query usable; then
        return 0
      fi
      echo "❌ Could not record the completion of cycle $_XO_CYCLE in $LINEAGE_LEDGER_FILE — no marker published; its state is kept" >&2
      write_terminal_status setup_error
      exit 1
    }
    if [ "$REVIEW_MODE" = "pr" ]; then
      # PR mode: the pre-PR gate rejects the commit marker (ADR 0006), so emit a
      # DISTINCT diff-bound + age-bound marker the gate's fast-bypass branch honors.
      # NOT PASS-FAST (that means "codex lead ran, backstop skipped"); here NO
      # reviewer ran — the whole diff was excluded from review.
      if [ -z "$PR_REVIEWED_DIFF_HASH" ]; then
        echo "❌ excluded-only PR: no reviewed diff hash — refusing marker" >&2
        write_terminal_status setup_error
        exit 1
      fi
      # #252: a fail-closed gate must not let an unreviewed policy file certify
      # that nothing needs review. If this PR itself modifies the exclusion list
      # ($STATE_DIR/review-exclude is in the RAW changed set), refuse the
      # auto-pass and surface as a setup error (no reviewer ran, so the
      # auto-continue loop has nothing to fix — re-running would re-hit this
      # same structural refusal). Resolve the policy file's canonical
      # repo-relative path via git itself rather than hand-normalizing
      # $STATE_DIR: git normalizes the `--` pathspec exactly the way it
      # normalizes `git diff --name-only` output, so the two are guaranteed
      # consistent for ANY sanitizer-permitted form ('.', 'foo/.', './/x',
      # trailing slash, './.claude'). $STATE_DIR (not a hardcoded .claude)
      # keeps the guard aligned with exclude-generated.sh's actual location
      # when BUSDRIVER_STATE_DIR is customized.
      _exclude_target=$(git -C "$PR_REPO_TOP" ls-files --full-name -- "$STATE_DIR/review-exclude" 2>/dev/null | head -n1)
      if [ -n "$_exclude_target" ] && echo "$ALL_STAGED_FILES" | grep -qxF "$_exclude_target"; then
        echo "❌ excluded-only PR modifies $_exclude_target — refusing auto-pass; review required" >&2
        write_terminal_status setup_error
        exit 1
      fi
      _xo_complete
      mkdir -p "$PR_STATE_DIR"
      printf 'PASS-EXCLUDED-%s-%s\n' "$PR_REVIEWED_DIFF_HASH" "$(date +%s)" > "$PR_REVIEW_MARKER_FILE"
      printf '{"ts":"%s","event":"pr-excluded-only-autopass","gate":"pre-pr","diff_hash":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PR_REVIEWED_DIFF_HASH" >> "$PR_STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
    else
      # Commit mode: emit the SAME diff-bound + age-bound shape PR mode uses
      # above — PASS-EXCLUDED-<diff_hash>-<epoch>.
      #
      # This used to be epoch-only, on the stated grounds that "pre-commit gate
      # accepts marker existence without hash verification due to TOCTOU
      # constraints". That rationale is gone: the pre-commit gate now binds
      # every marker to the staged diff (#545), and an epoch-only marker was
      # the one remaining bearer token — obtain it for an excluded-only diff A,
      # then commit unrelated diff B within the window. The hash closes that
      # without relying on any predicate the gated repo can influence.
      #
      # The hash covers the FULL staged diff (not the post-exclusion one), which
      # is what the gate recomputes; keep this expression identical to the two
      # marker writes below and to write-review-marker.sh.
      #
      # #252 parity, strengthened: a fail-closed gate must not let an UNREVIEWED
      # policy file certify that nothing needs review. Commit mode had no guard
      # at all, so a widened review-exclude could mint a marker asserting its own
      # diff was unreviewable.
      #
      # Checking only the STAGED set (or only `git ls-files`, which sees tracked
      # paths) is not enough, and hash-binding the marker does not save us: an
      # UNTRACKED review-exclude containing `*` empties STAGED_DIFF for arbitrary
      # staged source, and the marker minted here would then be correctly bound
      # to that very diff — a legitimate-looking marker for content no reviewer
      # ever saw. So require the policy to match HEAD exactly.
      # `git status --porcelain -uall --ignored` reports every divergence in one
      # shot — staged add/modify/delete (including `git rm --cached`, which
      # `git diff HEAD` misses because the worktree copy still matches HEAD),
      # unstaged edits, and untracked (`??`). Any output at all ⇒ the policy in
      # force is not the committed one ⇒ refuse. Same invariant
      # dispatcher-commit-block.sh STEP 1 enforces for the same marker.
      #
      # --ignored is required, not belt-and-braces: without it a review-exclude
      # hidden by a repo-committed .gitignore rule produces NO porcelain output,
      # while exclude-generated.sh reads the file regardless. That silent file
      # containing `*` suppresses arbitrary staged source, and the marker minted
      # below would be correctly hash-bound to code no reviewer saw.
      _policy_rel="$STATE_DIR/review-exclude"
      _policy_state=$(git status --porcelain --untracked-files=all --ignored -- "$_policy_rel" 2>/dev/null) || _policy_state="?"
      if [ -n "$_policy_state" ]; then
        echo "❌ excluded-only commit: $_policy_rel diverges from HEAD (staged, unstaged, or untracked) — refusing auto-pass; review required" >&2
        write_terminal_status setup_error
        exit 1
      fi
      # ...and the porcelain check alone is not sufficient, because it validates
      # the wrong bytes when a path COMPONENT is untrusted:
      #   symlink — git tracks a symlink's target STRING, not the target's
      #             content, so `.claude` → /elsewhere reports clean while
      #             exclude-generated.sh follows the link and reads whatever
      #             /elsewhere/review-exclude currently holds.
      #   gitlink — a committed submodule is a directory, not a symlink, so a
      #             `-L` test never fires, and `git status -- <path-inside>` does
      #             not descend into it. Divergent bytes read straight through.
      # Same reasoning and same rejection as dispatcher-commit-block.sh STEP 1
      # (PR #280 / #281); walk every prefix and refuse on the first untrusted one.
      _policy_untrusted=""
      _policy_prefix=""
      IFS=/ read -r -a _policy_segs <<< "$_policy_rel"
      for _policy_seg in "${_policy_segs[@]}"; do
        [ -z "$_policy_seg" ] || [ "$_policy_seg" = "." ] && continue
        _policy_prefix="${_policy_prefix:+$_policy_prefix/}$_policy_seg"
        if [ -L "$_policy_prefix" ]; then
          _policy_untrusted="$_policy_prefix (symlink)"; break
        fi
        # A gitlink is the sole index entry whose path EQUALS the prefix; for an
        # ordinary directory ls-files lists descendants instead, so match exactly.
        _policy_mode=$(git ls-files --stage -- "$_policy_prefix" 2>/dev/null \
          | awk -v p="$_policy_prefix" '{ split($0, a, "\t"); if (a[2] == p) m=$1 } END { print m }')
        if [ "$_policy_mode" = "160000" ]; then
          _policy_untrusted="$_policy_prefix (gitlink/submodule)"; break
        fi
      done
      if [ -n "$_policy_untrusted" ]; then
        echo "❌ excluded-only commit: path component $_policy_untrusted is not trustworthy — refusing auto-pass; review required" >&2
        write_terminal_status setup_error
        exit 1
      fi
      # The exclusion LOGIC was verified BEFORE it was sourced (see the guard above
      # the exclude-generated.sh source). Re-checking here would be checking the wrong
      # instant anyway: by now REVIEW_EXCLUDE_ARGS has already shaped STAGED_DIFF. If
      # that verification had failed there would be no exclusions at all, so this
      # excluded-only branch would be unreachable.
      mkdir -p "$STATE_DIR"
      _excluded_epoch=$(date +%s)
      # #576: the reviewed snapshot, not a fresh diff taken after the policy and
      # logic checks above ran.
      require_reviewed_diff_hash
      _xo_complete
      # #790: stamp the generation immediately before the marker, never after — a crash
      # between the two must leave a moved token in front of an old marker (the delayed
      # writer then refuses), not the reverse.
      publish_marker_gen
      printf 'PASS-EXCLUDED-%s-%s\n' "$REVIEWED_DIFF_HASH" "$_excluded_epoch" > "$STATE_DIR/litmus-passed.local"
    fi
    # Clean up state file and iteration history
    clear_iteration_history
    rm -f "$STATE_FILE" 2>/dev/null
    exit 0
  fi
  echo "❌ No staged changes to review" >&2
  echo "   Stage your changes first: git add <files>" >&2
  write_terminal_status setup_error
  exit 1
fi
STAGED_FILE_COUNT=$(echo "$FILTERED_FILES" | wc -l | tr -d ' ')
STAGED_DIFF_LINES=$(echo "$STAGED_DIFF" | wc -l | tr -d ' ')
# Weighted line count: additions cost 1x, deletions cost 0.25x
# Rationale: deleted code needs minimal review ("is the delete correct?")
# while new code needs deep analysis for bugs, security, and correctness.
# A narrowed merge is counted from its hunk headers: --numstat ignores --text and prints "-" for a
# file git calls binary, which the reviewer is shown as text.
commit_numstat() {
  if [ -z "$_MERGE_VIEW" ]; then
    git diff --cached --numstat ${_REVIEW_BASE[@]+"${_REVIEW_BASE[@]}"} -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null
    return
  fi
  git --no-replace-objects diff --cached --no-ext-diff --no-textconv --unified=0 "${_REVIEW_BASE[@]}" -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null \
    | LC_ALL=C awk '
      function lines(range,  part) { return split(range, part, ",") > 1 ? part[2] : 1 }
      /^diff --git / { if (files++) print added "\t" removed "\t-"; added = removed = 0 }
      /^@@ / { removed += lines($2); added += lines($3) }
      END { if (files) print added "\t" removed "\t-" }'
}
# Use git diff --numstat for reliable counting (avoids grep -c exit code issues
# and edge cases like lines starting with ++ or --)
_numstat=$(if [ "$REVIEW_MODE" = "pr" ]; then git diff --numstat "${_PR_BASE_REF}...${_PR_TIP}" -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null; else commit_numstat; fi) || {
  echo "❌ Could not count the lines of the diff — refusing to review" >&2
  write_terminal_status setup_error
  exit 1
}
ADDITION_LINES=0
DELETION_LINES=0
while IFS=$'\t' read -r added removed _file; do
  [ -n "$added" ] || continue
  [ "$added" = "-" ] && added=0   # binary files
  [ "$removed" = "-" ] && removed=0
  ADDITION_LINES=$((ADDITION_LINES + added))
  DELETION_LINES=$((DELETION_LINES + removed))
done <<<"$_numstat"
WEIGHTED_LINES=$(( ADDITION_LINES + DELETION_LINES / 4 ))
echo "   Staged files: $STAGED_FILE_COUNT"
echo "   Diff lines: $STAGED_DIFF_LINES (added: $ADDITION_LINES, removed: $DELETION_LINES, weighted: $WEIGHTED_LINES)"

# Check if diff is too large for a single review (commit mode only)
# PR mode skips the size check — PR diffs are inherently larger (aggregate of
# all commits) and blocking review on the largest diffs defeats the purpose of
# the safety net. The REVIEW_TIMEOUT (default 540s — see LITMUS_TIMEOUT below)
# handles runaway reviews. It bounds only the reviewer: the caller's Bash
# `timeout` must also cover setup and cleanup, or the call ends first (#864).
# Council decision 2026-03-21: per-commit and PR size checks serve different
# purposes — fix independently. PR size check was structurally broken.
#
# Per-commit thresholds:
#   Primary metric: weighted lines (additions + deletions/4)
#   Safety ceiling: total raw lines > 2000 regardless of weighting
#   Single-file diffs get a higher threshold since they can't be split further
#   Override: LITMUS_MAX_WEIGHTED_LINES / LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE /
#             LITMUS_MAX_TOTAL_LINES / LITMUS_MAX_STAGED_FILES env vars
#             (per-project tuning)
if [ "$REVIEW_MODE" = "pr" ]; then
  # PR mode: soft warning only — large PR diffs may be slow or hit context limits,
  # but blocking them defeats the safety net. The REVIEW_TIMEOUT (default 540s below)
  # handles truly runaway reviews. Warn so the user knows to expect a longer wait.
  if [ "$WEIGHTED_LINES" -gt 2000 ]; then
    echo ""
    echo "⚠️  Large PR diff ($WEIGHTED_LINES weighted lines) — review may be slow or hit context limits"
    # Use the SAME default as the REVIEW_TIMEOUT assignment below. This warning runs
    # ~270 lines BEFORE that assignment, so REVIEW_TIMEOUT is still unset here — keep
    # this `:-540` fallback in lockstep with the REVIEW_TIMEOUT assignment below, or the
    # gate tells the operator the wrong number about its own timeout.
    echo "   If it times out (${LITMUS_TIMEOUT:-540}s limit), raise LITMUS_TIMEOUT and the call's \`timeout\` together; split into smaller PRs only if that still times out"
  fi
else
  # Commit mode: hard size gate with env var override
  MAX_WEIGHTED_LINES="${LITMUS_MAX_WEIGHTED_LINES:-800}"
  # #523 review: the single-file ceiling used to be a bare literal with no
  # override at all, so raising LITMUS_MAX_WEIGHTED_LINES (which only affects
  # the multi-file default) could never clear a large single-file diff — the
  # doc claim that "each of the three [triggers] is an independent trigger
  # with its own override" was false for this case. Give it the same knob.
  MAX_WEIGHTED_LINES_SINGLE_FILE="${LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE:-2000}"
  # #514: a merge commit's diff-vs-HEAD is by definition everything the merge
  # brings in, so it cannot be subdivided — and neither sibling override reaches
  # this trigger. Without an override the only exit is skip-litmus.local, which
  # skips the whole commit including the conflict resolutions (the one genuinely
  # new part of a merge). Give the ceiling the same knob its siblings have.
  MAX_TOTAL_LINES_CEILING="${LITMUS_MAX_TOTAL_LINES:-2000}"
  MAX_STAGED_FILES="${LITMUS_MAX_STAGED_FILES:-8}"
  # Validate env vars are numeric — fall back to default if not. This is not
  # cosmetic: a non-numeric value makes the `[ -gt ]` comparisons below error
  # INSIDE their `if` condition, which evaluates false (and `set -e` does not
  # fire in a condition context), so the threshold silently fails OPEN.
  case "$MAX_WEIGHTED_LINES" in
    ''|*[!0-9]*) echo "⚠️  LITMUS_MAX_WEIGHTED_LINES='$MAX_WEIGHTED_LINES' is not numeric, using default 800"; MAX_WEIGHTED_LINES=800 ;;
  esac
  case "$MAX_WEIGHTED_LINES_SINGLE_FILE" in
    ''|*[!0-9]*) echo "⚠️  LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE='$MAX_WEIGHTED_LINES_SINGLE_FILE' is not numeric, using default 2000"; MAX_WEIGHTED_LINES_SINGLE_FILE=2000 ;;
  esac
  case "$MAX_TOTAL_LINES_CEILING" in
    ''|*[!0-9]*) echo "⚠️  LITMUS_MAX_TOTAL_LINES='$MAX_TOTAL_LINES_CEILING' is not numeric, using default 2000"; MAX_TOTAL_LINES_CEILING=2000 ;;
  esac
  case "$MAX_STAGED_FILES" in
    ''|*[!0-9]*) echo "⚠️  LITMUS_MAX_STAGED_FILES='$MAX_STAGED_FILES' is not numeric, using default 8"; MAX_STAGED_FILES=8 ;;
  esac
  EFFECTIVE_MAX=$MAX_WEIGHTED_LINES
  if [ "$STAGED_FILE_COUNT" -eq 1 ]; then
    EFFECTIVE_MAX=$MAX_WEIGHTED_LINES_SINGLE_FILE
  fi
  TOO_LARGE=false
  TOO_LARGE_REASON=""
  if [ "$WEIGHTED_LINES" -gt "$EFFECTIVE_MAX" ]; then
    TOO_LARGE=true
    TOO_LARGE_REASON="weighted lines ($WEIGHTED_LINES) > $EFFECTIVE_MAX"
  elif [ "$((ADDITION_LINES + DELETION_LINES))" -gt "$MAX_TOTAL_LINES_CEILING" ]; then
    TOO_LARGE=true
    TOO_LARGE_REASON="total changed lines ($((ADDITION_LINES + DELETION_LINES))) > $MAX_TOTAL_LINES_CEILING ceiling"
  else
    # Count only files with additions for file threshold — deletion-only files
    # have near-zero review complexity and shouldn't trigger splitting
    FILES_WITH_ADDITIONS=0
    while IFS=$'\t' read -r added _removed _file; do
      [ "$added" = "-" ] && added=0
      [ "$added" -gt 0 ] 2>/dev/null && FILES_WITH_ADDITIONS=$((FILES_WITH_ADDITIONS + 1))
    done <<<"$_numstat"
    if [ "$FILES_WITH_ADDITIONS" -gt "$MAX_STAGED_FILES" ]; then
      TOO_LARGE=true
      TOO_LARGE_REASON="files with additions ($FILES_WITH_ADDITIONS) > $MAX_STAGED_FILES (total: $STAGED_FILE_COUNT)"
    fi
  fi
  if [ "$TOO_LARGE" = true ]; then
    echo ""
    echo "⚠️  Diff too large for single review ($TOO_LARGE_REASON)"
    echo "   Thresholds: weighted >$EFFECTIVE_MAX OR total >$MAX_TOTAL_LINES_CEILING OR files >$MAX_STAGED_FILES"
    if [ "$STAGED_FILE_COUNT" -eq 1 ]; then
      echo "   Override to raise: LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE=$((WEIGHTED_LINES + 100))"
    else
      echo "   Override to raise: LITMUS_MAX_WEIGHTED_LINES=$((WEIGHTED_LINES + 100))"
    fi
    echo "                      LITMUS_MAX_TOTAL_LINES=$((ADDITION_LINES + DELETION_LINES + 100))"
    echo "                      LITMUS_MAX_STAGED_FILES=$((STAGED_FILE_COUNT + 2))"
    echo ""
    # Record the outcome BEFORE the advisory helper below. This script runs under
    # `set -e`, so a suggest-split.sh failure would exit right here — leaving the one
    # non-PASS path that used to record no terminal_status still recording none, and
    # wedging every later reader on a run that is demonstrably finished. The status is
    # the load-bearing part; the split advice is not.
    write_terminal_status too_large
    # Run suggest-split helper to show grouping advice (only useful for multi-file diffs)
    if [ -n "$_MERGING" ]; then
      echo "EXIT_CODE=2 (TOO_LARGE: a merge cannot be split; raise the limits above)"
      exit 2
    fi
    if [[ "$STAGED_FILE_COUNT" -gt 1 ]]; then
      /bin/bash -p "$SCRIPT_DIR/suggest-split.sh" || true
      echo ""
    fi
    echo "EXIT_CODE=2 (TOO_LARGE: split into smaller commits before reviewing)"
    exit 2
  fi
fi

# Run SAST scan on changed files (deterministic, runs before LLM)
echo ""
echo "🔒 Running static analysis..."
SAST_FINDINGS_RAW=$(run_sast_scan "$FILTERED_FILES")

# Filter SAST findings to only lines within diff hunks (± 3 line margin).
# Pre-existing findings in untouched lines are noise, not signal.
# Uses git diff --unified=0 to get exact hunk ranges.
DIFF_FOR_FILTER=""
if [ "$REVIEW_MODE" = "pr" ]; then
  # #576: the SAME pinned endpoints as the reviewer diff and the marker hash. This
  # decides which findings count as in-diff, so filtering against a moved ref can drop
  # real findings from a review that is bound to a different snapshot.
  # NOT `|| true`. An empty DIFF_FOR_FILTER reads as "no finding falls inside the diff",
  # so swallowing a failure here silently discards confirmed SAST findings and lets the
  # review PASS on incomplete evidence — a fail-OPEN wearing a default's clothes.
  if ! DIFF_FOR_FILTER=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff --no-textconv --text --ignore-submodules=none --unified=0 "${_PR_BASE_REF}...${_PR_TIP}" -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null); then
    echo "❌ Could not compute the diff used to scope findings — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
else
  # #576: same pin — this drives which findings are kept as in-diff.
  # Same pin and the same --text reasoning as STAGED_DIFF; this drives which findings
  # are kept as in-diff, so a blinded rendering here silently drops real findings.
  # Same reasoning as the PR-mode assignment above: a swallowed failure would empty the
  # scope and drop confirmed findings.
  #
  # `--cached` here is NOT the live index: GIT_INDEX_FILE was exported at line ~1247,
  # before the exclusion checks and long before this point, so every `--cached` read in
  # this process resolves to the snapshot the reviewer and the marker were derived from.
  # An index mutation after the capture therefore cannot change what gets filtered.
  if ! DIFF_FOR_FILTER=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --text --ignore-submodules=none --unified=0 ${_REVIEW_BASE[@]+"${_REVIEW_BASE[@]}"} -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"} 2>/dev/null); then
    echo "❌ Could not compute the diff used to scope findings — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi
fi
SAST_FINDINGS=$(printf '%s\n---DIFF---\n%s' "$SAST_FINDINGS_RAW" "$DIFF_FOR_FILTER" | python3 -c "
import sys, json, re

content = sys.stdin.read()
parts = content.split('---DIFF---\n', 1)
findings_raw = parts[0].strip()
diff_text = parts[1] if len(parts) > 1 else ''

try:
    findings = json.loads(findings_raw)
except (json.JSONDecodeError, ValueError):
    sys.exit(1)  # fail so shell fallback preserves raw findings

if not findings or not diff_text:
    print(json.dumps(findings)); sys.exit(0)

# Parse diff hunks: extract (file, start, end) ranges
HUNK_MARGIN = 3
hunks = {}  # file -> list of (start, end) tuples
current_file = None
for line in diff_text.split('\n'):
    if line.startswith('+++ b/'):
        current_file = line[6:]
        hunks.setdefault(current_file, [])  # register file even if no @@ hunks (binary)
    elif line.startswith('@@') and current_file:
        # Parse @@ -old +new,count @@ format
        m = re.search(r'\+(\d+)(?:,(\d+))?', line)
        if m:
            start = int(m.group(1))
            count = int(m.group(2)) if m.group(2) else 1
            end = start + max(count - 1, 0)
            hunks.setdefault(current_file, []).append((start - HUNK_MARGIN, end + HUNK_MARGIN))

# Filter: keep findings whose file+line falls within a hunk range
filtered = []
for f in findings:
    fpath = f.get('file', '')
    fline = f.get('line', 0)
    if fpath not in hunks:
        # File mentioned in findings but not in diff at all — drop
        # BUT: if file appears in diff as binary (no @@ hunks), keep all findings
        continue
    if not hunks[fpath]:
        # Binary diff or no hunks parsed — keep all findings for this file
        filtered.append(f)
    elif fline == 0 or any(start <= fline <= end for start, end in hunks[fpath]):
        # Preserve file-level findings (line 0) — e.g. trufflehog secrets
        filtered.append(f)

print(json.dumps(filtered))
" 2>/dev/null) || SAST_FINDINGS="$SAST_FINDINGS_RAW"
SAST_COUNT=$(echo "$SAST_FINDINGS" | python3 -c "import sys,json; print(len(json.load(sys.stdin)))" 2>/dev/null || echo "0")

# Run markdown checks if .md files are staged
MARKDOWN_FINDINGS=$(run_markdown_checks "$FILTERED_FILES")
MD_COUNT=$(echo "$MARKDOWN_FINDINGS" | python3 -c "import sys,json; print(len(json.load(sys.stdin)))" 2>/dev/null || echo "0")

# ── Short-circuit gate (commit mode only) ────────────────────────────
# Skip Codex CLI review when ALL conditions hold:
#   - REVIEW_MODE = commit (PR mode always needs full review)
#   - EVERY changed path is passive prose (SC_PASSIVE_PATTERN, #415)
#   - Weighted diff < LITMUS_SHORTCIRCUIT_MAX_LINES (default 10)
#   - SAST findings = 0 (gitleaks, semgrep, shellcheck, trufflehog all clean)
#   - Markdown findings = 0
#   - No changed files match sensitive-path pattern
# Fail-closed: ANY condition failing falls through to normal Codex review.
# Disable entirely with LITMUS_SHORTCIRCUIT_DISABLED=1.
if [ "$REVIEW_MODE" = "commit" ] && [ -z "$_MERGE_VIEW" ] && [ "${LITMUS_SHORTCIRCUIT_DISABLED:-0}" != "1" ]; then
  SC_MAX_LINES="${LITMUS_SHORTCIRCUIT_MAX_LINES:-10}"
  case "$SC_MAX_LINES" in
    ''|*[!0-9]*) SC_MAX_LINES=10 ;;
  esac

  # Sensitive-path pattern: paths where even tiny changes can have outsized
  # blast radius (workflows, secrets, crypto material, lockfiles, env files, IaC).
  # Extensible via LITMUS_SHORTCIRCUIT_EXTRA_SENSITIVE (regex appended with |).
  # Notes:
  #   - \.env (bare) matches .env, .env.local, .envrc, etc.
  #   - (^|/)secrets?/ matches relative paths (secrets/foo.yml, src/secrets/...)
  SC_SENSITIVE_PATTERN='(^|/)(\.github/|\.env|Dockerfile|docker-compose|\.key$|\.pem$|\.p12$|package-lock\.json$|pnpm-lock\.yaml$|yarn\.lock$|Cargo\.lock$|go\.sum$|uv\.lock$|Pipfile\.lock$|Gemfile\.lock$|composer\.lock$|\.tf$|migrations?/|secrets?/)'
  if [ -n "${LITMUS_SHORTCIRCUIT_EXTRA_SENSITIVE:-}" ]; then
    SC_SENSITIVE_PATTERN="${SC_SENSITIVE_PATTERN}|${LITMUS_SHORTCIRCUIT_EXTRA_SENSITIVE}"
  fi

  # Passive-path allowlist (#415). The weighted-line threshold alone was not a
  # safety predicate: deletions weigh 1/4, so a 39-line pure deletion scored 9
  # and took the fast path — removing an auth guard outright was CHEAPER to slip
  # through unreviewed than inverting it. Size is now a secondary bound; the
  # primary one is WHAT changed. Only prose takes the fast path. Everything not
  # on this allowlist — source, config, workflows, and this repo's operational
  # markdown (skills/, agents/, commands/, rules/, CLAUDE.md) — goes to full
  # Codex review regardless of edit direction or size.
  #
  # Deliberately NOT "any deletion means full review": that would send every
  # docs cleanup through Codex and there would be no fast path left.
  # Fail-CLOSED by construction — an unrecognized path fails to match and blocks.
  # The standard-doc names are anchored to the REPO ROOT (^NAME), NOT (^|/)NAME.
  # This repo carries skills/<name>/README.md, and a README documenting an
  # operational skill is not the same artifact as the root README — matching the
  # name at any depth would have handed every one of them the fast path.
  SC_PASSIVE_PATTERN='^(README|CHANGELOG|CONTRIBUTING|SECURITY|CODE_OF_CONDUCT|AUTHORS|NOTICE|LICENSE)(\.(md|markdown|txt|rst))?$|^docs/.+\.(md|markdown|txt|rst)$'
  # Classify the FULL staged path set. This intentionally lists every changed
  # path with NO review-exclusion filter and NO rename coalescing, so nothing can
  # vanish from the fast-path predicate:
  #   * A generated/excluded path (lockfile, etc.) is a non-prose path here and
  #     must force full review — it does not get dropped the way it is dropped
  #     from the review DIFF. (FILTERED_FILES is filtered and MUST NOT be reused.)
  #   * `--no-renames` splits a detected rename into its delete + add, so
  #     `git mv src/auth.ts docs/auth.md` cannot present as a lone passive
  #     destination and launder the active source onto the fast path (plain
  #     `--name-only` reports only the destination — verified against real
  #     history).
  # #576: pinned base — the short-circuit decides whether ANY reviewer runs, so it
  # must classify the same two endpoints the marker names.
  # PINNED, and NOT `|| true`. This list decides whether any reviewer runs at all, so it
  # has to see exactly what the marker will bind. `diff.ignoreSubmodules=all` omits a
  # staged gitlink here while REVIEWED_DIFF_HASH deliberately includes it
  # (--ignore-submodules=none) — so a gitlink change alongside a passive doc change would
  # be classified as prose-only, take the no-review short-circuit, and be authorized by a
  # marker covering content nobody saw. A failed diff emitting partial stdout produces the
  # same incomplete scope, which is why the failure is a refusal rather than an empty list.
  if ! SC_PATHS=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --ignore-submodules=none --name-only --no-renames ${_HEAD_BASE[@]+"${_HEAD_BASE[@]}"} 2>/dev/null); then
    echo "❌ Could not classify staged paths for the short-circuit — refusing to review" >&2
    write_terminal_status setup_error
    exit 1
  fi

  if [[ -n "$SC_PATHS" ]]; then
    set +e
    SC_HAS_ACTIVE=$(printf '%s\n' "$SC_PATHS" | grep -Ev "$SC_PASSIVE_PATTERN")
    SC_ACTIVE_EXIT=$?
    set -e
    # grep -Ev: 0 = an active path was found, 1 = every path is passive,
    # >=2 = the classification itself failed. Only 1 may take the fast path;
    # a failed classifier is "unknown", which is not "safe".
    if [[ "$SC_ACTIVE_EXIT" -ge 2 ]]; then
      echo "⚠️  Short-circuit: path classification failed — falling through to full review"
      SC_HAS_ACTIVE="(classification failed)"
    fi
  else
    # An empty list is "could not verify what changed", not "nothing risky
    # changed" — an empty staged set exits earlier, so reaching here is a fault.
    SC_HAS_ACTIVE="(no file list)"
  fi

  # Fail-closed on regex errors: grep -E exit 0 = match, 1 = no match (expected),
  # 2 = invalid regex (treat as "unable to verify" → skip short-circuit).
  SC_HAS_SENSITIVE=""
  SC_REGEX_OK=true
  if [ -n "$FILTERED_FILES" ]; then
    set +e
    SC_HAS_SENSITIVE=$(printf '%s\n' "$FILTERED_FILES" | grep -E "$SC_SENSITIVE_PATTERN")
    SC_GREP_EXIT=$?
    set -e
    if [[ "$SC_GREP_EXIT" -eq 2 ]]; then
      echo "⚠️  Short-circuit: invalid regex in LITMUS_SHORTCIRCUIT_EXTRA_SENSITIVE — falling through to full review"
      SC_REGEX_OK=false
    fi
  fi

  if [[ "$SC_REGEX_OK" = true ]] \
      && [[ -z "$SC_HAS_ACTIVE" ]] \
      && [[ "$WEIGHTED_LINES" -lt "$SC_MAX_LINES" ]] \
      && [[ "$SAST_COUNT" -eq 0 ]] \
      && [[ "$MD_COUNT" -eq 0 ]] \
      && [[ -z "$SC_HAS_SENSITIVE" ]]; then
    echo ""
    echo "⚡ Short-circuit PASS — skipping Codex CLI review"
    echo "   Diff: $WEIGHTED_LINES weighted lines (< $SC_MAX_LINES threshold)"
    echo "   Paths: passive prose only | SAST: 0 findings | Markdown: 0 findings | Sensitive paths: none"
    echo ""

    # Log metric (same schema as normal review — cli labeled as short-circuit)
    log_review_metrics "PASS" "0" "$ITERATION" "$REVIEW_MODE" "short-circuit" '{"status":"PASS","issues":[],"short_circuit":true}'

    # Write commit marker (same format as normal PASS)
    # #576: the reviewed snapshot — the short-circuit classified THOSE paths.
    mkdir -p "$STATE_DIR"
    require_reviewed_diff_hash
    # #790: stamp first, write second.
    publish_marker_gen
    printf '%s\n' "$REVIEWED_DIFF_HASH" > "$STATE_DIR/litmus-passed.local"

    # Audit trail — distinct event, separate from skip-bypass
    printf '{"ts":"%s","event":"short-circuit-pass","gate":"pre-commit","weighted_lines":%d}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$WEIGHTED_LINES" >> "$STATE_DIR/bypass-log.jsonl" 2>/dev/null || true

    # Cleanup
    clear_iteration_history
    rm -f "$STATE_FILE" 2>/dev/null

    echo "Next steps:"
    echo "   1. Commit: git commit -m 'Your message'"
    echo ""
    exit 0
  fi
fi

# Collect smart context (callers, importers of changed code)
echo ""
echo "🔎 Collecting cross-file context..."
SMART_CONTEXT_OUTPUT=$(collect_smart_context "$STAGED_DIFF" "$FILTERED_FILES" || true)

# Collect docs context (doc files referencing changed code + extracted symbols)
DOCS_CONTEXT_OUTPUT=$(collect_docs_context "$FILTERED_FILES" "$STAGED_DIFF" || true)

# Load previous changelog for context continuity
PREV_CHANGELOG=$("$SCRIPT_DIR/load_changelog.sh" 2>/dev/null || echo "")

# #847 criterion 9: stall memory crosses a retirement only for a byte-identical
# candidate. Seeded BEFORE the history below is loaded, so the reviewer is shown the
# same findings stall detection compares against. Seeding charges nothing; the debit
# stays immediately before dispatch. The inherited record lives only as long as the
# candidate stays identical: checked on EVERY run, not just the first, because a seeded
# dispatch that is killed or fails records no verdict and the candidate can change before
# the next one.
_SEED_CYCLE=$(get_yaml_value "cycle_id" "$STATE_FILE" 2>/dev/null || true)
_PRED=""
if [ -n "$_SEED_CYCLE" ] && [ "$_SEED_CYCLE" != "null" ]; then
  _PRED=$(ledger_query successor_of "$_SEED_CYCLE" || true)
fi
if [ -n "$_PRED" ]; then
  if [ "$REVIEW_MODE" = "pr" ]; then _SEED_HASH="${PR_REVIEWED_DIFF_HASH:-}"; else _SEED_HASH="${REVIEWED_DIFF_HASH:-}"; fi
  read -r _PRED_CYCLE _PRED_HASH <<<"$(printf '%s' "$_PRED" | PATH="$_PR_HISTORY_PATH" /usr/bin/env python3 -I -c 'import json,sys; r=json.load(sys.stdin); print(r["cycle_id"], r["reviewed_diff_hash"])' 2>/dev/null || true)"
  if [ -n "$_SEED_HASH" ] && [ "${_PRED_HASH:-}" = "$_SEED_HASH" ]; then
    # The candidate hash is the ONLY gate. A `cycle_attempts` test used to sit here as well,
    # which contradicted the every-run contract above: a charged dispatch that recorded no
    # verdict made it non-zero, so a candidate that came back byte-identical lost the
    # inherited findings and an identical FAIL escaped the stall check. Nothing is risked by
    # seeding later — seed_iteration_history exits when a history already exists and creates
    # with O_EXCL otherwise, so this cycle's own verdicts are never overwritten.
    seed_iteration_history "$_PRED_CYCLE" || true
  elif [ -n "${_PRED_CYCLE:-}" ]; then
    unseed_iteration_history "$_PRED_CYCLE" || true
  fi
fi

# Load iteration history for convergence.
# PR mode reads the cross-run, SHA-anchored store instead of the per-run file
# (#811): the per-run file is cleared on every loop init, so a re-triggered
# `gh pr create` used to review a strictly larger diff with zero memory of the
# passes before it. The store is a superset of the per-run file for this run —
# it records every verdict, PASS and FAIL, and this run's own commits are
# ancestors of HEAD — so reading both would only duplicate. The per-run file
# still backs stall detection either way.
if [ "$REVIEW_MODE" = "pr" ]; then
  # The PINNED ids, not the branch name. Resolving refs inside the loader would
  # compare stored records against what the refs mean now — minutes after the
  # diff above was captured — so a commit landing in between could inject a
  # verdict for a LATER scope into the prompt for this older diff.
  ITER_HISTORY=$(load_pr_history "$PR_REVIEWED_MERGE_BASE" "$PR_REVIEWED_HEAD_SHA")
  # ALWAYS append the per-run history as well, not only when the store came back
  # empty. The store is allowed to miss a verdict — no writable password-database
  # home, a refused store, an unresolvable merge-base, or simply losing the
  # 5-second lock race — and append_pr_history is a silent no-op in every one of
  # those. Falling back only on an EMPTY store covers the first cases but not the
  # last: older records keep the store non-empty while the newest verdict, the one
  # the reviewer most needs, is the one that went missing. It would then re-report
  # findings it had just made, while stall detection — which reads the per-run
  # file — compared against the very entries the reviewer never saw.
  #
  # The cost is that a verdict present in both is shown twice. That is noise in a
  # bounded block; a silently missing verdict is a loop that cannot converge.
  # Escaping is done PER FIELD inside load_iteration_history, not here. Filtering
  # the rendered block cannot neutralize a newline embedded in a finding — the
  # block is legitimately multi-line — and one newline is enough to forge a
  # record boundary and a clean-pass claim inside <iteration_history>. Only the
  # size bound belongs at this level.
  #
  # Truncation is BY BYTES and happens inside the filter, not through `head -c`.
  # Slicing characters would let a multi-byte block reach several times the
  # stated cap, and a closed pipe raises BrokenPipeError in the producer, which
  # under `set -euo pipefail` would abort the whole review the moment history
  # grew past the cap.
  # The budget is passed IN rather than applied to the rendered text. Truncating
  # the block here cannot be made correct: the untrusted-data framing is printed
  # first, so slicing the head drops that framing, and slicing the tail drops the
  # newest verdicts — the records this fallback exists to preserve. Inside the
  # renderer the framing is unconditional and the budget is spent on records.
  _PER_RUN_HISTORY=$(load_iteration_history 65536 || true)
  if [ -n "$_PER_RUN_HISTORY" ]; then
    ITER_HISTORY="${ITER_HISTORY:+$ITER_HISTORY

}$_PER_RUN_HISTORY"
  fi
else
  ITER_HISTORY=$(load_iteration_history)
fi

# All placeholder values are computed first, then spliced in a single pass by
# render_prompt (below) — see lib/inject.sh for why one-at-a-time substitution
# corrupted the reviewer's copy (#393).

# Build SAST pre-check results
SAST_PRECHECK_TEXT=""
if [ "$SAST_COUNT" -gt 0 ]; then
  SAST_PRECHECK_TEXT="## SAST Pre-Check Results (deterministic — these are confirmed findings)
The following issues were found by static analysis tools. These are NOT hallucinations — they are real findings from automated scanners. Include them in your output as-is.
$(echo "$SAST_FINDINGS" | python3 -c "
import sys, json
for f in json.load(sys.stdin):
    print(f'- [{f[\"severity\"].upper()}] {f[\"file\"]}:{f[\"line\"]} — {f[\"description\"]}')
")"
fi

# Budget cap for enrichment context (prevent prompt bloat)
MAX_ENRICHMENT_LINES="${LITMUS_MAX_ENRICHMENT_LINES:-100}"
case "$MAX_ENRICHMENT_LINES" in
  ''|*[!0-9]*) echo "⚠️  LITMUS_MAX_ENRICHMENT_LINES='$MAX_ENRICHMENT_LINES' is not numeric, using default 100" >&2; MAX_ENRICHMENT_LINES=100 ;;
esac
if [ -n "$SMART_CONTEXT_OUTPUT" ]; then
  SMART_CONTEXT_OUTPUT=$(head -n "$MAX_ENRICHMENT_LINES" <<<"$SMART_CONTEXT_OUTPUT")
fi
if [ -n "$DOCS_CONTEXT_OUTPUT" ]; then
  DOCS_CONTEXT_OUTPUT=$(head -n "$MAX_ENRICHMENT_LINES" <<<"$DOCS_CONTEXT_OUTPUT")
fi

# Compute PR commit history (PR mode only). init-review-loop.sh emits only the
# {{HISTORY_CONTEXT}} placeholder; the runtime computes/caps/substitutes it here
# (mirroring the SMART_CONTEXT pattern) so the HISTORY lens reads injected data
# and the agent never runs git itself. Capped by MAX_ENRICHMENT_LINES. In commit
# mode the placeholder is absent, so this substitution is a harmless no-op.
HISTORY_CONTEXT_OUTPUT=""
if [ "$REVIEW_MODE" = "pr" ]; then
  _HIST_MERGE_BASE=$(git merge-base "${PR_BASE_BRANCH}" HEAD 2>/dev/null || true)
  if [ -n "$_HIST_MERGE_BASE" ]; then
    HISTORY_CONTEXT_OUTPUT=$(git log --oneline --stat "${_HIST_MERGE_BASE}..HEAD" 2>/dev/null \
      | head -n "$MAX_ENRICHMENT_LINES" || true)
  fi
fi
# ADR 0067: the template says "staged changes (git diff --cached)", which is not this diff.
if [ -n "$_MERGE_VIEW" ]; then
  PROMPT="This commit merges $_merge_commit from origin's default branch '$_merge_default' into the branch. The diff below is NOT git diff --cached: it compares the staged files with git's own automatic merge of the two sides (tree $_merge_tree). It shows how the conflicts were resolved and anything else done by hand. What git merged by itself is not shown and is not part of this review. Removed lines that start with <<<<<<<, ======= or >>>>>>> are git's conflict markers and are expected; added ones are an unresolved conflict. A removed line between them, or anywhere else, may be a change lost from either side: check that it was dropped on purpose.

${PROMPT/" (git diff --cached)"/}"
fi
# Splice every value into the template in one forward pass. Single pass (not
# seven ${var/}/inject calls) so an injected value that itself contains a
# placeholder token — e.g. a staged diff of this very file — cannot be re-read as
# a later placeholder. Absent placeholders (e.g. {{HISTORY_CONTEXT}} in commit
# mode) are ignored. See lib/inject.sh (#393).
FINAL_PROMPT=$(render_prompt "$PROMPT" \
  '{{PREV_CHANGELOG}}'    "$PREV_CHANGELOG" \
  '{{STAGED_DIFF}}'       "$STAGED_DIFF" \
  '{{ITERATION_HISTORY}}' "$ITER_HISTORY" \
  '{{SAST_PRECHECK}}'     "$SAST_PRECHECK_TEXT" \
  '{{SMART_CONTEXT}}'     "$SMART_CONTEXT_OUTPUT" \
  '{{DOCS_CONTEXT}}'      "$DOCS_CONTEXT_OUTPUT" \
  '{{HISTORY_CONTEXT}}'   "$HISTORY_CONTEXT_OUTPUT")

# #847: identity-bound debit, immediately before the single dispatch below.
# A state file without cycle_id predates cycle identity: it keeps exactly today's
# behaviour and nothing is fabricated for it. With identity, the ledger alone decides
# consumption. This block VALIDATES the charge — admission, lineage ceiling, current count
# — and deliberately stays here so an unadmitted or exhausted cycle fails fast. The debit
# itself is written at the dispatch site, after every refusal that can still stop this run,
# so a re-run after a kill is charged only if it really dispatches again (no free repeat),
# a run refused before dispatch is never charged, and the retries inside execute_review
# never add a second record.
CYCLE_ID=$(get_yaml_value "cycle_id" "$STATE_FILE" 2>/dev/null || true)
case "$CYCLE_ID" in null) CYCLE_ID="" ;; esac
if [ -n "$CYCLE_ID" ]; then
  LINEAGE_ID=$(get_yaml_value "lineage_id" "$STATE_FILE" 2>/dev/null || true)
  if ! ledger_admit "$LINEAGE_ID" "$CYCLE_ID"; then
    echo "❌ Cycle $CYCLE_ID is not an open cycle of lineage '$LINEAGE_ID' in $LINEAGE_LEDGER_FILE" >&2
    echo "   (ledger missing, empty, unreadable or corrupt; the cycle unknown, retired or already completed;" >&2
    echo "   or charged attempts without a disposition that cannot be settled) — refusing to dispatch." >&2
    echo "   State left behind by a completed cycle is stale: remove it; the ledger needs no repair." >&2
    write_terminal_status setup_error
    exit 1
  fi
  read -r _LINEAGE_USED _LINEAGE_CEIL <<<"$(ledger_query fold "$LINEAGE_ID" || true)"
  case "${_LINEAGE_USED:-x}${_LINEAGE_CEIL:-x}" in *[!0-9]*)
    echo "❌ Cannot fold lineage $LINEAGE_ID from $LINEAGE_LEDGER_FILE — refusing to dispatch" >&2
    write_terminal_status setup_error
    exit 1 ;;
  esac
  [ "$MAX_ITER" -lt "$_LINEAGE_CEIL" ] && _LINEAGE_CEIL="$MAX_ITER"
  if [ "$_LINEAGE_USED" -ge "$_LINEAGE_CEIL" ]; then
    echo "❌ Max iterations reached across this review lineage ($_LINEAGE_USED of $_LINEAGE_CEIL attempts consumed)" >&2
    echo "   A mode transition carries its attempts; it cannot buy more." >&2
    # Stays active: an inactive state would let an ordinary init open a fresh lineage.
    write_terminal_status max_iterations
    exit 1
  fi
  if [ "$REVIEW_MODE" = "pr" ]; then _DEBIT_HASH="${PR_REVIEWED_DIFF_HASH:-}"; else _DEBIT_HASH="${REVIEWED_DIFF_HASH:-}"; fi
  [ -n "$_DEBIT_HASH" ] || _DEBIT_HASH="unobtainable"
  _CYCLE_USED=$(ledger_query cycle_attempts "$CYCLE_ID") || {
    echo "❌ Cannot read cycle $CYCLE_ID from $LINEAGE_LEDGER_FILE — refusing to dispatch" >&2
    write_terminal_status setup_error
    exit 1
  }
  # The debit is NOT taken here. Everything above is validation; the write itself happens
  # at the dispatch site, where nothing is left that can still refuse.
fi

# Run review via resolved CLI
echo "🔬 Running $RESOLVED_CLI review (loop attempt $ITERATION/$MAX_ITER)..."
echo ""

REVIEW_TIMEOUT="${LITMUS_TIMEOUT:-540}"  # 9 min default. NOT derived from a harness ceiling: it is
                                          # simply a sensible budget for a blocking review, chosen so
                                          # the common case finishes and an unproductive one fails
                                          # honestly rather than hanging. Configurable via env var, and
                                          # RAISING IT IS A SUPPORTED ROUTE (#864) — the caller just has
                                          # to give its Bash `timeout` enough room to cover this budget
                                          # PLUS startup/SAST/context-collection/cleanup, which run
                                          # outside it.
                                          #
                                          # This used to read "UNDER the 600s harness Bash cap" and warn
                                          # that 600+ reintroduces a kill-mid-review. That premise was
                                          # wrong: the ceiling is whatever `timeout` the caller passes
                                          # the Bash tool, and this Claude Code build's tool schema caps
                                          # that at 3600000 ms / 60 min (read 2026-09-18). The number is
                                          # host- and version-dependent and no script can introspect it,
                                          # so the constraint belongs to the caller, not to this default.
                                          # See #864; #368 is the issue that reasoned from 600000.
# #847: SIGKILL cannot run the EXIT trap, and every dispatch goes through
# _portable_timeout, whose coreutils and perl arms BOTH put the review in its own process
# group — so a killed runner left that group alive, still writing and still holding the
# capture. Neither arm can close it from inside (the coreutils one is an external binary),
# so the containment lives here: a watchdog child records the groups of our descendants
# while we are alive, and reaps them with the same _bs_reap_group the EXIT path uses once
# we are gone. A healthy run stops it before it signals anything.
_orphan_watch_start() {
  # $1 is the HANDOFF PATH, not a pid — because this is called BEFORE the review exists.
  #
  # ORDERING IS THE CONTAINMENT. The old order dispatched the review first and only then ran
  # two `ps` calls and forked this watchdog, so a runner killed in that window left a live
  # review with no reaper at all. Worse, the window held fork+exec of `ps`, so anything that
  # slowed `ps` widened it at will — which is exactly how it was reproduced. Three rounds of
  # moving the observation EARLIER only ever moved the window; arming before the dispatch
  # removes it, because from the instant the review exists its reaper already does too.
  #
  # The pid cannot be known before the fork, so the runner HANDS it over: it writes the pid
  # to this private file immediately after `$!`. That handoff is also the ownership proof the
  # old code spent a `ps` on — only the runner writes that file, and it names the job it just
  # forked — so there is no observation left to lose a race with, and no fourth, earlier `ps`.
  #
  # RESIDUAL, stated plainly rather than claimed away: a runner killed BETWEEN the fork and
  # that write leaves a child this watchdog never learns of. That window holds no fork, no
  # exec and no external command — one bash assignment and one builtin write — so unlike the
  # `ps` window it replaces, nothing a loaded host or a shimmed binary can stretch. It is not
  # zero; it is no longer widenable.
  _ORPHAN_WATCH_PID=""
  # $2 is the review-output file, cleaned up by whichever of the two processes outlives the
  # other: a SIGKILLed runner runs neither its cleanup nor its EXIT trap, and that file holds
  # the reviewer's output.
  # $3 (optional, #901) is the Codex broker hand-off: _execute_codex writes the inputs of
  # its broker reap there once it has a pre-review snapshot, and empties it after its own
  # reap. A runner SIGKILLed in between never runs that reap, and the broker is detached
  # (its own session), so the subtree kill below does not reach it — this watchdog runs
  # the reap instead.
  # $4 (optional, #930) is the staged Codex prompt: it holds repository content, and an
  # interrupted review never reaches _execute_codex's own removal of it.
  local _me=$$ _mygrp _hand="${1:-}" _out="${2:-}" _brk="${3:-}" _pf="${4:-}"
  # FAIL CLOSED, both bails. These used to `return 0` — "watch nothing" — and the caller,
  # running under `set +e`, dispatched anyway: a review with no reaper at all, silently. An
  # unarmed watchdog is not a degraded watchdog, it is none, so the only safe answer is to
  # refuse before the review exists rather than discover it after one is outstanding.
  [ -n "$_hand" ] || return 1         # no handoff path (a failed mktemp lands here)
  # AND PROVE IT IS WRITABLE, while there is still no review to lose. mktemp creating the
  # file empty does not promise that a write INTO it lands -- a full filesystem, an
  # exhausted quota, a read-only temp dir all fail at the write -- and that write is the
  # only way this watchdog ever learns the pid. Probed here it is an arming failure, refused
  # before the dispatch like every other one; discovered after, it would be a review running
  # with no reaper. The probe is deliberately not a pid: _take_handoff rejects any non-digit,
  # so a watchdog that reads this byte learns nothing from it and keeps polling.
  printf -- '-\n' > "$_hand" 2>/dev/null || return 1
  _mygrp=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
  [ -n "$_mygrp" ] || return 1        # cannot tell our own group from theirs
  (
    trap - EXIT   # never run the runner's own cleanup from this child
    trap 'rm -f "$_hand" "$_out" ${_brk:+"$_brk"} ${_pf:+"$_pf"} 2>/dev/null' EXIT   # ours: the files die with the watchdog
    set +e        # and never die of a non-zero command: this process outlives the runner
    # Confirm CONTINUOUSLY that the pid is still our own child, so nothing is ever signalled
    # on the strength of a number the kernel may have recycled.
    # `kill -0` is NOT a liveness oracle here: a SIGKILLed runner becomes a ZOMBIE and
    # `kill -0` keeps succeeding on it until ITS parent reaps it — while our child was
    # already reparented during the runner's exit. Polling `kill -0` therefore reports
    # "alive" during the exact window in which the ppid no longer matches, so a
    # level-triggered `_ours` would clear itself on the runner's own death and abandon a
    # live review. Measured: with a parent that reaps ~0.3s late, that abandons 10/10.
    # Read the runner's STATE instead and treat Z (and gone) as dead.
    _runner_alive() { case "$(ps -o stat= -p "$_me" 2>/dev/null | tr -d ' ')" in ''|Z*) return 1 ;; *) return 0 ;; esac; }
    # A builtin read, never `cat`: this runs every poll and must not fork.
    _take_handoff() {
      [ -n "$_child" ] && return 0
      read -r _child < "$_hand" 2>/dev/null || _child=""
      case "$_child" in *[!0-9]*|"") _child="" ;; esac
    }
    _child=""
    _ours=0
    while _runner_alive; do
      if [ -z "$_child" ]; then
        _take_handoff
        [ -n "$_child" ] && _ours=1   # the runner vouched for it; nothing to establish
      elif [ "$(ps -o ppid= -p "$_child" 2>/dev/null | tr -d ' ')" = "$_me" ]; then
        _ours=1
      elif _runner_alive; then
        # Ownership is revoked ONLY by an observation the runner provably outlived.
        # The runner forks nothing between the dispatch and _orphan_watch_stop, so while
        # it is genuinely alive a non-matching ppid means the child really is gone or
        # never ours. A non-match seen once the runner is dying is just reparenting —
        # the case this watchdog exists for — and must never clear the latch.
        _ours=0
      fi
      sleep 0.05
    done
    # LAST CHANCE. The runner may have written the pid and died before this loop came round
    # to read it; the file outlives the runner, so the handoff is not lost with it.
    if [ -z "$_child" ]; then
      _take_handoff
      [ -n "$_child" ] && _ours=1
    fi
    [ -n "$_child" ] || exit 0
    # #901: stop the Codex broker the review started, through the same identity-checked
    # reap _execute_codex would have run (resolve-cli.sh _bd_codex_broker) — only when the
    # review handed its inputs over and did not withdraw them (an empty file means its
    # own reap already ran). BEFORE the freeze, not after: while the companion is still
    # running, the detached broker is still its child, so the walk below would SIGSTOP
    # and SIGKILL it by ppid — leaving its registration and session files behind and a
    # dead pid the reap then cannot prove was a broker. Stopped by broker/shutdown
    # first, it exits cleanly and takes its app-server with it; the companion, losing
    # its broker, only ever falls back to a DIRECT app-server, which is its own child
    # and is collapsed below with the rest. The reap is bounded: the helper runs as its
    # own process group, SIGKILLed whole at 30s — the lookups before its alarm included —
    # so nothing it waits on can hold the subtree frozen.
    # The reap does NOT depend on owning the review subtree: its licence is the broker's
    # own identity proof inside _bd_codex_broker, not the latch. So it also runs when the
    # review child has already exited (or the latch was revoked) — e.g. _execute_codex's
    # own reap failed and left the hand-off populated, then the runner was killed before
    # _orphan_watch_stop. Only the subtree freeze and kill below require the latch.
    # When the latch holds, the review CHILD is stopped first: the latch vouches for that
    # pid, and a stopped process cannot exit, so its number cannot be freed and reused
    # while the reap runs. (The freeze below stops it again — harmless — before the walk.)
    # A STOP that fails means the child is already gone, so its number may be reused
    # while the reap runs: the latch no longer vouches for it, and the sweep is skipped.
    if [ -n "$_brk" ] && [ -s "$_brk" ] && declare -F _bd_codex_broker >/dev/null; then
      if [ "$_ours" = 1 ] && ! kill -STOP "$_child" 2>/dev/null; then _ours=0; fi
      { read -r _bn; read -r _bc; read -r _bp_path; read -r _bpre; } < "$_brk"
      _bd_codex_broker "$_bn" "$_bc" "$_bp_path" reap "$_bpre" >/dev/null 2>&1
    fi
    [ "$_ours" = 1 ] || exit 0
    # FREEZE THE SUBTREE, THEN COLLAPSE IT.
    #
    # The child is still alive here — it is waiting on the timeout wrapper — so its whole
    # subtree is reachable by ppid. What a single snapshot cannot give is a subtree that
    # STOPS CHANGING while it is read: the perl arm forks its review and only then calls
    # setpgrp, so the one group that matters is created by a GRANDCHILD, a moment after the
    # walk that was supposed to find it. Both signals then went to the child alone and that
    # group survived with nothing left to reap it — the orphan this watchdog exists for.
    # Pre-arming does not help; it closes the window before the child EXISTS, and this one
    # opens while the child is already running. Nor does re-reading after the reap: the walk
    # needs the child as its ppid anchor, so looking again means keeping the child alive,
    # which lengthens the very window it is trying to cover. Measured, that is a net loss.
    #
    # SIGSTOP settles it, because it cannot be caught, blocked or ignored: a stopped process
    # will not fork again. Stop the child, walk, stop everything found, and walk again —
    # each round can only discover processes that existed before their parent froze, so the
    # set reaches a fixpoint (two rounds, in practice) and CANNOT grow afterwards. Only then
    # read the groups, which is now a read of something that has stopped moving.
    # Reads the snapshot SEPARATELY and fails on it, because a pipeline reports only awk.
    # A `ps` that failed is not a subtree that is empty, and the two were indistinguishable
    # to the caller -- so one failed snapshot ended collection and the root was killed with
    # its descendants never identified, the fail-OPEN of a pass whose whole job is to leave
    # nothing running.
    _dpids() {
      local _snap
      _snap=$(ps -axo pid=,ppid= 2>/dev/null) || return 1
      [ -n "$_snap" ] || return 1
      printf '%s\n' "$_snap" | awk -v c="$_child" '
        {pp[$1] = $2}
        END {for (p in pp) {q = p; n = 0
               while (q != "" && q != "0" && q != "1" && n++ < 64) {
                 if (pp[q] == c) {print p; break}
                 q = pp[q]}}}'
    }
    kill -STOP "$_child" 2>/dev/null
    _frozen=" "
    _round=0
    while [ "$_round" -lt 8 ]; do
      _round=$((_round + 1))
      # A failed snapshot is retried, never read as a fixpoint. The subtree is frozen and
      # cannot grow meanwhile, so spending a round again costs only the round.
      _plist=$(_dpids) || { sleep 0.2; continue; }
      _found=0
      for _p in $_plist; do
        case "$_frozen" in *" $_p "*) continue ;; esac
        _frozen="$_frozen$_p "
        kill -STOP "$_p" 2>/dev/null
        _found=1
      done
      [ "$_found" = 0 ] && break
    done
    # Only groups OTHER than ours: the wrapper's own is what escapes a SIGKILLed runner.
    # Retried on the same grounds, and it is not the only cover: the frozen set is killed
    # pid by pid below, so a group read that never succeeds still leaves nothing alive that
    # the walk had named.
    _groups=""
    _round=0
    while [ "$_round" -lt 4 ]; do
      _round=$((_round + 1))
      _snap=$(ps -axo pid=,pgid= 2>/dev/null) && [ -n "$_snap" ] || { sleep 0.2; continue; }
      _groups=$(printf '%s\n' "$_snap" | awk -v fr="$_frozen" -v mg="$_mygrp" \
          '{ if (index(fr, " " $1 " ") > 0 && $2 != mg) print $2 }' | sort -u)
      break
    done
    # KILL, and never CONT first. A stopped process does not act on a TERM until it is
    # continued, so a graceful escalation here would have to resume the subtree — and a
    # resumed descendant can fork, and that fork can call setpgrp into a group named by
    # neither set, which is the race this pass exists to close, reopened one step before
    # the end. SIGKILL needs no cooperation and reaches a stopped process directly, so
    # nothing in the frozen set ever runs another instruction. What that gives up is the
    # perl arm's TERM handler collapsing its review group from the inside — and it is not
    # needed, because that group and that child are both IN the frozen set and are killed
    # here by name. Graceful shutdown is the normal path's business (_bs_reap_group, from
    # the EXIT trap); this path only runs when the runner is already dead, where leaking a
    # live review is the whole failure and politeness buys nothing.
    for _g in $_groups; do
      if [ "$_g" != "$_mygrp" ]; then kill -KILL -- "-$_g" 2>/dev/null; fi
    done
    kill -KILL "$_child" 2>/dev/null
    # Whatever the group sweep did not cover — a descendant sharing OUR group, which is
    # excluded there by design and would otherwise be left stopped and alive forever.
    for _p in $_frozen; do kill -KILL "$_p" 2>/dev/null; done
  ) &
  _ORPHAN_WATCH_PID=$!
  [ -n "$_ORPHAN_WATCH_PID" ] || return 1   # the fork itself failed: still unarmed
}
_orphan_watch_stop() {
  if [ -n "${_ORPHAN_WATCH_PID:-}" ]; then
    kill "$_ORPHAN_WATCH_PID" 2>/dev/null || true
    wait "$_ORPHAN_WATCH_PID" 2>/dev/null || true
    _ORPHAN_WATCH_PID=""
  fi
  # A watchdog killed by signal never runs its own EXIT trap, so the handoff is dropped here
  # too. Both sites, because either one alone leaves a path that leaks it.
  [ -n "${_ORPHAN_WATCH_HANDOFF:-}" ] && rm -f "$_ORPHAN_WATCH_HANDOFF"
  _ORPHAN_WATCH_HANDOFF=""
  [ -n "${_BD_BROKER_HANDOFF:-}" ] && rm -f "$_BD_BROKER_HANDOFF"
  _BD_BROKER_HANDOFF=""
  [ -n "${_BD_CODEX_PROMPT_FILE:-}" ] && rm -f "$_BD_CODEX_PROMPT_FILE"
  _BD_CODEX_PROMPT_FILE=""
}
set +e
# Dispatched as a background job rather than inside `$( )` purely so the pid is knowable;
# the capture semantics are identical (command substitution is a subshell too, so no
# variable ever propagated back), stderr still passes through, and `wait` returns the same
# status the substitution did.
# ARM BEFORE DISPATCH. Everything that can fork — both mktemps and the `ps` inside
# _orphan_watch_start — happens here, while there is still no review to lose. After the
# arming check the only statements before the handoff are the dispatch itself and one
# assignment.
#
# AND CHECK IT. This block runs under `set +e`, so nothing below fails the script on its own;
# every step that can fail is therefore tested here explicitly. Dispatching with an unarmed
# watchdog is the failure this refuses: the review would outlive a killed runner, still
# writing and still holding the capture, with nothing able to reap it.
_REVIEW_OUT_FILE=$(mktemp -t litmus-review-out-XXXXXX) || _REVIEW_OUT_FILE=""
_ORPHAN_WATCH_HANDOFF=$(mktemp -t litmus-review-pid-XXXXXX) || _ORPHAN_WATCH_HANDOFF=""
# #901: the Codex broker hand-off (see _orphan_watch_start). Set only here, after
# resolve-cli.sh reset it, and optional: without it a SIGKILLed runner leaks the broker
# as it did before, which is no reason to refuse the review.
_BD_BROKER_HANDOFF=$(mktemp -t litmus-review-broker-XXXXXX) || _BD_BROKER_HANDOFF=""
# #930: the staged Codex prompt, owned here for the same reason but REQUIRED: without it
# _execute_codex would fall back to a mktemp the watchdog cannot see, and that file holds
# repository content an interrupted review would leave behind.
_BD_CODEX_PROMPT_FILE=$(mktemp -t litmus-review-prompt-XXXXXX) || _BD_CODEX_PROMPT_FILE=""
if [ -z "$_REVIEW_OUT_FILE" ] || [ -z "$_ORPHAN_WATCH_HANDOFF" ] || [ -z "$_BD_CODEX_PROMPT_FILE" ] \
   || ! _orphan_watch_start "$_ORPHAN_WATCH_HANDOFF" "$_REVIEW_OUT_FILE" "$_BD_BROKER_HANDOFF" "$_BD_CODEX_PROMPT_FILE"; then
    echo "❌ Error: the review watchdog could not be armed; refusing to dispatch." >&2
    echo "   A capture file, a handoff file, a prompt file, or this process group could not be obtained." >&2
    echo "   An unarmed dispatch can outlive a killed runner with nothing able to reap it," >&2
    echo "   so this refuses HERE rather than after a review is already outstanding." >&2
    echo "   Nothing is charged: the debit is written below, only once this arming has" >&2
    echo "   succeeded, so the cycle keeps its whole budget for a re-run after repair." >&2
    # Recorded like every other refusal before a dispatch: a PENDING state with no terminal
    # status is not one the --auto-pr-review recovery allowlist accepts, so leaving it empty
    # turned a repaired environment into a refused re-run.
    write_terminal_status setup_error
    exit 1
fi
# THE DEBIT, immediately before the dispatch it pays for and after the last refusal that
# can still stop this run. It cannot sit any earlier: the ledger is append-only and NO
# record releases an attempt, so a charge for a review that never dispatched is budget the
# operator cannot get back — at max_iterations=1 it exhausts the cycle with no reviewer
# ever invoked. The builtin CLI dispatches nothing (it only arms the agent handoff), so it
# is not charged; an external CLI that falls back to builtin after failing did dispatch.
if [ -n "$CYCLE_ID" ] && [ "$RESOLVED_CLI" != "builtin" ]; then
    ledger_append attempt "lineage_id=$LINEAGE_ID" "cycle_id=$CYCLE_ID" "iteration=$ITERATION" "reviewed_diff_hash=$_DEBIT_HASH" \
        ${_HEAD_SHA:+"head_sha=$_HEAD_SHA"} || {
      echo "❌ Could not record the attempt in $LINEAGE_LEDGER_FILE — refusing to dispatch an uncounted review" >&2
      write_terminal_status setup_error
      exit 1
    }
    # Checked for the same reason the append above is: the attempt is already charged, so
    # state that does not record it leaves recovery reading a stale count. Catches the
    # write-back failures (a read-only or full state dir); an awk that truncates its own
    # output still renames successfully, which no return code here can see.
    if ! { set_yaml_value "reviewed_diff_hash" "\"$_DEBIT_HASH\"" "$STATE_FILE" &&
           set_yaml_value "attempts_consumed" "$((_CYCLE_USED + 1))" "$STATE_FILE" &&
           set_yaml_value "builtin_handoff" "null" "$STATE_FILE"; }; then
      echo "❌ Could not persist the charged attempt in $STATE_FILE — refusing to dispatch" >&2
      write_terminal_status setup_error
      exit 1
    fi
fi
execute_review "$RESOLVED_CLI" "$FINAL_PROMPT" "$REVIEW_TIMEOUT" > "$_REVIEW_OUT_FILE" &
_REVIEW_PID=$!
# The write the arming above proved possible — still checked, because that proof was a probe
# at one instant and not a reservation. A second attempt costs nothing and the watchdog
# re-reads this file every poll, so even a late write is taken. If both fail the watchdog
# stays blind for this review and SAYS SO, which under `set +e` it previously did not.
# The review is not torn down here: it has only just been forked, the process group
# _portable_timeout puts it in may not exist yet, and a reap taken at this instant can miss
# a descendant that creates one a moment later. This runner keeps it and the `wait` below
# reaps it as usual, so the containment is lost only if this runner is ALSO killed.
if ! printf '%s\n' "$_REVIEW_PID" > "$_ORPHAN_WATCH_HANDOFF" 2>/dev/null \
   && ! printf '%s\n' "$_REVIEW_PID" > "$_ORPHAN_WATCH_HANDOFF" 2>/dev/null; then
    echo "⚠️  Could not hand the review pid to its watchdog ($_ORPHAN_WATCH_HANDOFF)." >&2
    echo "   This run still reaps the review itself, but nothing would reap it if this" >&2
    echo "   runner were killed. Check free space and quota on the temp filesystem." >&2
fi
wait "$_REVIEW_PID"
REVIEW_EXIT=$?
# Clear BEFORE stopping the watchdog: a non-empty _REVIEW_PID is what tells the EXIT trap
# that a review is still outstanding and its watchdog must be left armed. Once `wait` has
# returned, the review is reaped and there is nothing left to own.
_REVIEW_PID=""
# READ BEFORE STOPPING: the watchdog unlinks this file on its way out (it is the one process
# that outlives a SIGKILLed runner, so it has to own the file the runner would otherwise leak
# with the reviewer's output in it), and _orphan_watch_stop is what ends the watchdog.
REVIEW_OUTPUT=$(cat "$_REVIEW_OUT_FILE" 2>/dev/null)
_orphan_watch_stop
rm -f "$_REVIEW_OUT_FILE"
set -e

if [ "$REVIEW_EXIT" -eq 3 ] && [ "$REVIEW_OUTPUT" = "BUILTIN_FALLBACK" ]; then
  # Builtin fallback — write prompt to temp file for SKILL agent dispatch
  BUILTIN_PROMPT_FILE=$(mktemp -t busdriver-review-XXXXXX)
  chmod 600 "$BUILTIN_PROMPT_FILE"
  printf '%s' "$FINAL_PROMPT" > "$BUILTIN_PROMPT_FILE"
  mkdir -p "$STATE_DIR"
  # Arm the handoff EXCLUSIVELY. `set -o noclobber` makes the redirection O_EXCL, so
  # it fails rather than overwrites if the path already exists — and O_EXCL refuses to
  # follow a symlink, which also closes the /tmp sidecar hijack (a predictable path
  # next to a visible mktemp name, pre-created as a symlink by another local user, so
  # this process writes through it). `umask 077` makes the files private from the
  # instant they exist; a chmod AFTER the redirect leaves a world-readable window, and
  # a chmod BEFORE it does nothing at all because the file is not there yet.
  #
  # Refusing on an existing pointer is the fix for the overlap the per-run keying alone
  # could not close: run A exits 3, its reviewer starts, run B overwrites the pointer,
  # and reviewer A's writer then consumes run B's hash — certifying diff B though
  # reviewer A saw diff A. An un-consumed handoff now blocks the second arming instead
  # of silently replacing the first. Stale handoff after an abandoned builtin review:
  # delete the two files the message names.
  # PR mode does NOT arm this handoff. The handoff exists to mint the COMMIT marker
  # (litmus-passed.local), and a PR-mode hash describes base...HEAD, not the staged
  # index — the commit gate could never validate it, so writing one would produce a
  # marker that is either unusable or, worse, mistaken for a staged-diff binding.
  # PR mode already treats a builtin (non-Codex) lead as fail-closed, so the correct
  # outcome here is no handoff at all: the marker writer then refuses, which is the
  # documented behaviour. This also replaces the earlier fix for naming the commit-mode
  # variable unconditionally, which aborted PR mode on an unbound variable under `set -u`.
  if [ "$REVIEW_MODE" = "pr" ]; then
    echo "❌ PR mode: no external reviewer succeeded, and a builtin lead is not accepted." >&2
    echo "   PR mode is fail-closed on a non-Codex lead, so there is no marker to write." >&2
    # NOT exit 3: that code's contract tells the caller to dispatch the builtin reviewer
    # and then the marker writer — which would either fail confusingly or mint a
    # commit-mode marker from a base...HEAD hash the commit gate can never validate.
    # Report an honest terminal state instead, and leave no active state behind for
    # init-review-loop.sh to trip over.
    # The prompt temp is already written and holds the COMPLETE PR diff; refusing
    # without unlinking it leaks that content on every such failure.
    rm -f "$BUILTIN_PROMPT_FILE" 2>/dev/null
    if [ -n "$CYCLE_ID" ]; then
      # #847 A4: the charged attempt ends here without a verdict. The ledger records that,
      # under the cycle's (root, branch) key, BEFORE the state goes — so the next init
      # resumes this cycle and its count and history instead of cold-starting, and no
      # identity-less state is re-minted. The record carries the head this run pinned and
      # debited its attempt at. Anything that cannot be recorded (no provable key, a cycle
      # born without one, an attempt that recorded no or another head, a failed append)
      # keeps state and history: refused, never erased.
      _A4_KEY=$(lineage_key || true)
      _A4_SEQ=$(ledger_query cycle_attempts "$CYCLE_ID" || true)
      if [ -z "$_A4_KEY" ] || [ "$(ledger_query birth_key "$CYCLE_ID" || true)" != "$_A4_KEY" ] \
         || ! [[ "$_A4_SEQ" =~ ^[1-9][0-9]*$ ]] \
         || [ -z "${_HEAD_SHA:-}" ] || [ "$(ledger_query attempt_head "$CYCLE_ID" || true)" != "$_HEAD_SHA" ] \
         || ! ledger_append abandon "lineage_id=$LINEAGE_ID" "cycle_id=$CYCLE_ID" \
                "abandon_reason=no_lead_reviewer" "settles_seq=$_A4_SEQ" "head_sha=$_HEAD_SHA" \
         || ! ledger_query usable; then
        echo "❌ Could not record the refused attempt of cycle $CYCLE_ID in $LINEAGE_LEDGER_FILE — its state and history are kept" >&2
        write_terminal_status infra_failure
        exit 1
      fi
      rm -f "$STATE_FILE" 2>/dev/null
      exit 1
    fi
    clear_iteration_history
    rm -f "$STATE_FILE" 2>/dev/null
    write_terminal_status infra_failure
    exit 1
  fi
  _handoff_hash="${REVIEWED_DIFF_HASH:-}"
  if [ -z "$_handoff_hash" ]; then
    echo "❌ No reviewed-diff hash captured for the builtin handoff — refusing to arm it." >&2
    rm -f "$BUILTIN_PROMPT_FILE" 2>/dev/null || true
    write_terminal_status setup_error
    exit 1
  fi
  # #847: an external attempt that fell back to this builtin review was charged and returns no
  # verdict of its own. It is settled here — `abandon` (no_lead_reviewer, at the head it pinned),
  # like the PR refusal above — before anything is armed, so the builtin PASS later completes a
  # cycle whose every attempt is settled. Unrecordable: nothing is armed, state is kept.
  if [ -n "$CYCLE_ID" ] && [ "$RESOLVED_CLI" != "builtin" ]; then
    # #847: an UNBORN HEAD has no commit to pin, so _HEAD_SHA is deliberately empty — and
    # requiring it here discarded the prompt of a fallback that had ALREADY been charged,
    # spending the budget without ever arming the builtin review. What binds the settlement is
    # that it names the same head as the attempt it settles, which the comparison below does
    # for an absent head exactly as for a present one; existence was never the property.
    # The field is OMITTED rather than sent empty, so the record says "no head" the same way
    # the attempt does, and the reader compares the two as equal.
    _FB_SEQ=$(ledger_query cycle_attempts "$CYCLE_ID" || true)
    if ! [[ "$_FB_SEQ" =~ ^[1-9][0-9]*$ ]] \
       || [ "$(ledger_query unsettled "$CYCLE_ID" || true)" != "$_FB_SEQ" ] \
       || [ "$(ledger_query attempt_head "$CYCLE_ID" || true)" != "${_HEAD_SHA:-}" ] \
       || ! ledger_append abandon "lineage_id=$LINEAGE_ID" "cycle_id=$CYCLE_ID" \
              "abandon_reason=no_lead_reviewer" "settles_seq=$_FB_SEQ" ${_HEAD_SHA:+"head_sha=$_HEAD_SHA"} \
       || ! ledger_query usable; then
      echo "❌ Could not record the fallen-back attempt of cycle $CYCLE_ID in $LINEAGE_LEDGER_FILE — builtin handoff not armed; state and history kept" >&2
      rm -f "$BUILTIN_PROMPT_FILE" 2>/dev/null || true
      write_terminal_status infra_failure
      exit 1
    fi
  fi
  # #847: the sidecar carries the cycle and the attempt sequence this arming is made at, not
  # just the reviewed hash. The hash names a DIFF, never a cycle -- a later attempt reviewing
  # the same diff carries the same hash -- so a hash-only binding let a stale arming close a
  # cycle that had since been reviewed again and FAILed. "-" is a run with no identity: no
  # cycle is owed a completion. Unreadable: nothing is armed and state is kept, like the debit
  # above, because an arming the writer must refuse is a lost review either way.
  # TWO numbers, because they answer different questions. The attempt COUNT is the
  # no-later-attempt guard: any review after this arming charges a new attempt and moves it.
  # The SEQUENCE is the attempt this handoff inherited — the external attempt just abandoned
  # above — and only a fallback has one. A direct builtin dispatch charges nothing, so it is
  # bound to no attempt and records 0; binding it to the newest attempt of some earlier review
  # made it match that review hash instead of its own, which refused every fresh builtin asked
  # for after an external FAIL.
  _handoff_bind="-"
  if [ -n "$CYCLE_ID" ]; then
    _handoff_att=$(ledger_query cycle_attempts "$CYCLE_ID" || true)
    if ! [[ "$_handoff_att" =~ ^[0-9]+$ ]]; then
      echo "❌ Could not read the attempt count of cycle $CYCLE_ID from $LINEAGE_LEDGER_FILE — builtin handoff not armed; state and history kept" >&2
      rm -f "$BUILTIN_PROMPT_FILE" 2>/dev/null || true
      write_terminal_status infra_failure
      exit 1
    fi
    _handoff_seq=0
    [ "$RESOLVED_CLI" != "builtin" ] && _handoff_seq="$_handoff_att"
    _handoff_bind="$CYCLE_ID $_handoff_att $_handoff_seq"
  fi
  # SIDECAR FIRST, POINTER LAST. The pointer is what a marker writer looks for and
  # claims; publishing it before its hash sidecar exists lets a concurrent writer claim
  # a pointer whose sidecar is still missing, refuse for want of a hash, and remove the
  # claim — after which this run creates an orphaned sidecar and reports a handoff that
  # no longer has a pointer. Fail-closed, but a reliably lost handoff. Writing the
  # sidecar first makes the pointer's appearance the single moment the whole handoff
  # becomes visible.
  #
  # Chain the two writes EXPLICITLY. `if ! ( ... )` puts the subshell in a condition
  # context, which suspends `set -e` inside it — so without these `||`s a failed sidecar
  # write would fall through, the pointer write would succeed, and the subshell would
  # report success while no hash existed: reviewer A paired with no hash at all, or with
  # a stale one. The symmetric case matters too — if the pointer write loses the
  # noclobber race (another review already owns it) we must not leave this run's sidecar
  # behind, so unlink it before failing.
  if ! ( umask 077; set -o noclobber
         printf '%s\n%s\n' "$_handoff_hash" "$_handoff_bind" > "$STATE_DIR/builtin-review-${BUILTIN_PROMPT_FILE##*/}.hash" || exit 1
         echo "$BUILTIN_PROMPT_FILE" > "$STATE_DIR/builtin-review-prompt-path.local" || {
             rm -f "$STATE_DIR/builtin-review-${BUILTIN_PROMPT_FILE##*/}.hash"; exit 1; }
         # Confirm the sidecar SURVIVED the pointer write. Ordering alone is not enough:
         # require_reviewed_diff_hash() retires older builtin-review-*.hash files, and a
         # concurrent run doing that between these two writes would publish this pointer
         # with no sidecar behind it. Re-checking closes the pair. What remains — a
         # retirement landing after this check — costs a lost handoff, never a bad
         # marker: the writer refuses outright on a missing sidecar and has no re-hash
         # fallback.
         [ -s "$STATE_DIR/builtin-review-${BUILTIN_PROMPT_FILE##*/}.hash" ] || {
             rm -f "$STATE_DIR/builtin-review-prompt-path.local"; exit 1; } ) 2>/dev/null; then
    echo "❌ A builtin review handoff is already armed and unconsumed — refusing to overwrite it." >&2
    echo "   Another builtin review is in flight, or a previous one was abandoned." >&2
    echo "   Do NOT delete it by hand while a review may still be running: that reviewer" >&2
    echo "   would then mint its marker against THIS run's diff. Confirm no builtin review" >&2
    echo "   is in flight first, then remove $STATE_DIR/builtin-review-prompt-path.local" >&2
    echo "   and its $STATE_DIR/builtin-review-*.hash sidecar." >&2
    rm -f "$BUILTIN_PROMPT_FILE" 2>/dev/null || true
    write_terminal_status setup_error
    exit 1
  fi
  # #790: snapshot the marker GENERATION as it stands now, so the delayed writer can
  # tell a marker THIS run left behind from one another run publishes while our agent
  # is thinking. The review lock is released at exit 3 by design (that is what lets the
  # agent run), so nothing else orders those two writes. A missing token is a real
  # value, not an error: it means no publisher has stamped one yet, and a later
  # publication necessarily creates it.
  if [ -f "$STATE_DIR/litmus-marker-gen.local" ]; then
    _BUILTIN_MARKER_BASELINE=$(cat "$STATE_DIR/litmus-marker-gen.local")
  else
    _BUILTIN_MARKER_BASELINE="ABSENT"
  fi
  rm -f "$STATE_DIR/builtin-review-marker-baseline.local"
  printf '%s\n' "$_BUILTIN_MARKER_BASELINE" > "$STATE_DIR/builtin-review-marker-baseline.local"
  echo "ℹ️  No external review CLI available — using built-in agent review" >&2
  echo "   Prompt saved to $BUILTIN_PROMPT_FILE" >&2
  echo "   The litmus skill will dispatch the code-reviewer agent." >&2
  # #847: a cycle with identity keeps its state, like any other failed external review,
  # so the handoff cannot erase the lineage and let the next init open a fresh budget.
  # builtin_handoff names this arming: only its writer, on a genuine PASS, settles the
  # state, and any later dispatch clears it (see the debit above).
  if [ -n "$CYCLE_ID" ]; then
    set_yaml_value "builtin_handoff" "\"${BUILTIN_PROMPT_FILE##*/}\"" "$STATE_FILE"
    write_terminal_status infra_failure
  else
    clear_iteration_history
    rm -f "$STATE_FILE" 2>/dev/null
  fi
  exit 3
elif [ "$REVIEW_EXIT" -eq 124 ]; then
  echo "❌ Error: $RESOLVED_CLI review timed out after ${REVIEW_TIMEOUT}s" >&2
  echo "" >&2
  echo "   Raise LITMUS_TIMEOUT and the call's \`timeout\` together (e.g. LITMUS_TIMEOUT=1800 with" >&2
  if [ -n "$_MERGING" ]; then
    echo "   timeout=1900000) and re-run it blocking, never in the background. A merge cannot be split." >&2
  else
    echo "   timeout=1900000) and re-run it blocking, never in the background. Split the change" >&2
    echo "   only if that still times out." >&2
  fi
  # Before the advisory helper, as in the TOO_LARGE path: its failure must not cost the status.
  write_terminal_status infra_failure
  # The plan reads the staged index, which is not the reviewed diff in PR mode.
  if [ "$REVIEW_MODE" != "pr" ] && [ -z "$_MERGING" ]; then
    echo "   A suggested split for that case:" >&2
    echo "" >&2
    /bin/bash -p "$SCRIPT_DIR/suggest-split.sh" >&2 || true
  fi
  exit 124
elif [[ "$REVIEW_EXIT" -ne 0 ]]; then
  echo "❌ Error: $RESOLVED_CLI review failed (exit code $REVIEW_EXIT)" >&2
  echo "" >&2
  echo "   Output:" >&2
  echo "$REVIEW_OUTPUT" >&2
  write_terminal_status infra_failure
  exit 1
fi

echo "✅ Review completed"
echo ""

# Parse result
echo "📊 Parsing results..."
echo ""
# Kept only for a review that cannot be parsed: every other outcome prints its findings (#1710).
keep_raw_output() {
  local f
  if f=$(mktemp "${TMPDIR:-/tmp}/litmus-raw-output.XXXXXX") && printf '%s\n' "$REVIEW_OUTPUT" > "$f"; then
    echo "   Raw $RESOLVED_CLI output: $f" >&2
  else
    [ -z "$f" ] || rm -f "$f"
    echo "   ⚠️  Could not keep the raw $RESOLVED_CLI output" >&2
  fi
}

# Extract JSON from output using shared robust parser
# Handles reasoning mode, interleaved exec outputs, unmatched braces in code
# Resolve extractor — prefer plugin location, fall back to marketplace, then legacy
EXTRACTOR=""
for _candidate in \
    "${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-}}/skills/blueprint-review/scripts/lib/extract_review_json.py" \
    "$HOME/.claude/plugins/marketplaces/busdriver/skills/blueprint-review/scripts/lib/extract_review_json.py" \
    "$HOME/.claude/skills/blueprint-review/scripts/lib/extract_review_json.py"; do
    if [ -f "$_candidate" ]; then
        EXTRACTOR="$_candidate"
        break
    fi
done
set +e
if [ -n "$EXTRACTOR" ]; then
    JSON_OUTPUT=$(echo "$REVIEW_OUTPUT" | python3 "$EXTRACTOR" -)
    EXTRACT_EXIT=$?
else
    echo "   ⚠️  JSON extractor not found, falling back to narrative parser" >&2
    JSON_OUTPUT=""
    EXTRACT_EXIT=1
fi
set -e

# If Python extraction failed, try parsing narrative output
if [ -z "$JSON_OUTPUT" ]; then
  echo "   No JSON found, attempting to parse narrative output..." >&2
  # Telemetry: track how often the narrative fallback is triggered
  mkdir -p "$STATE_DIR"
  printf '{"ts":"%s","event":"narrative-fallback-triggered","cli":"%s","iteration":%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$RESOLVED_CLI" "$ITERATION" \
    >> "$STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
  set +e
  JSON_OUTPUT=$(echo "$REVIEW_OUTPUT" | python3 "$SCRIPT_DIR/lib/parse-narrative.py" 2>&1)
  PARSE_EXIT=$?
  set -e

  if [ $PARSE_EXIT -ne 0 ] || [ -z "$JSON_OUTPUT" ]; then
    echo "⚠️  Warning: Could not parse review output" >&2
    echo "" >&2
    echo "   Codex returned narrative feedback that couldn't be parsed." >&2
    echo "   Review output:" >&2
    echo "$REVIEW_OUTPUT" >&2
    echo "" >&2
    echo "   See references/troubleshooting.md for handling narrative output" >&2
    keep_raw_output
    write_terminal_status infra_failure
    exit 1
  fi

  echo "   ✓ Successfully parsed narrative to JSON" >&2
fi

# Validate JSON syntax and schema structure
validate_json "$JSON_OUTPUT" || { keep_raw_output; write_terminal_status infra_failure; exit 1; }
validate_review_schema "$JSON_OUTPUT" || { keep_raw_output; write_terminal_status infra_failure; exit 1; }
# The schema check only warns, and everything below reads .issues as a list of objects.
if ! jq -e '.issues | type == "array" and all(.[]; type == "object")' <<<"$JSON_OUTPUT" >/dev/null 2>&1; then
  echo "⚠️  Warning: the review's issues are not a list of findings" >&2
  keep_raw_output
  write_terminal_status infra_failure
  exit 1
fi

# Extract status
REVIEW_STATUS=$(echo "$JSON_OUTPUT" | jq -r '.status')
ISSUE_COUNT=$(echo "$JSON_OUTPUT" | jq -r '.issues | length')

echo "   LLM status: $REVIEW_STATUS"
echo "   LLM issues found: $ISSUE_COUNT"
echo ""

# Merge SAST + markdown + LLM findings
MERGER="$SCRIPT_DIR/lib/merge-findings.py"
# Always run merger: it handles iteration-aware severity relaxation (after iteration 2,
# only HIGH blocks) even when there are no SAST/markdown findings to merge.
if [ -f "$MERGER" ]; then
  echo "📊 Merging SAST + markdown + LLM findings..."
  # Use stdin instead of argv to avoid ARG_MAX limits on large SAST output
  # Pass iteration number so merge-findings can relax severity rules after iteration 2
  MERGED_OUTPUT=$(printf '%s\n%s\n%s\n' "$SAST_FINDINGS" "$MARKDOWN_FINDINGS" "$JSON_OUTPUT" | LITMUS_ITERATION="$ITERATION" python3 "$MERGER" 2>/dev/null) || MERGED_OUTPUT=""
  if [ -n "$MERGED_OUTPUT" ]; then
    JSON_OUTPUT="$MERGED_OUTPUT"
    REVIEW_STATUS=$(echo "$JSON_OUTPUT" | jq -r '.status')
    ISSUE_COUNT=$(echo "$JSON_OUTPUT" | jq -r '.issues | length')
    echo "   Merged status: $REVIEW_STATUS ($ISSUE_COUNT total issues)"
    echo ""
  else
    # Merger failed — fail-closed, don't silently pass
    echo "⚠️  Findings merger failed — fail-closed" >&2
    REVIEW_STATUS="FAIL"
  fi
fi

# #847 §7: the charged attempt's verdict, recorded once, here — above every outcome
# branch (completion promise, PASS, stall, FAIL), before any state, history or marker
# write. A passing commit review also closes its cycle (`pass`, dispatched); a PR lead PASS
# does not: the dual-voice marker (A8) or the audited fast bypass (A7c) owes the completion.
# If either cannot be recorded nothing is published: state, iteration and history stay.
CURRENT_FINGERPRINT=$(compute_issue_fingerprint "$JSON_OUTPUT")
if [ -n "$CYCLE_ID" ]; then
  if ! ledger_verdict "$LINEAGE_ID" "$CYCLE_ID" "$REVIEW_STATUS" "$CURRENT_FINGERPRINT" "$REVIEW_MODE" "${_HEAD_SHA:-}" \
     || { [ "$REVIEW_STATUS" = PASS ] && [ "$REVIEW_MODE" = commit ] \
          && ! { ledger_append pass "lineage_id=$LINEAGE_ID" "cycle_id=$CYCLE_ID" "review_basis=dispatched" ${_HEAD_SHA:+"head_sha=$_HEAD_SHA"} \
                 && ledger_query usable; }; }; then
    echo "❌ Could not record the verdict of cycle $CYCLE_ID in $LINEAGE_LEDGER_FILE — nothing is published; its state and history are kept" >&2
    write_terminal_status setup_error
    exit 1
  fi
fi

# One line per finding, high before medium before low; at most 20 low ones. Low ShellCheck and
# markdownlint notes are only counted, since dozens of them would bury the rest; the reviewer often
# repeats them, which only the "[tool:rule]" at the start of the description shows (#1710, #1715).
# dispatcher-commit-block.sh puts the first ten lines of this list into pr-grind's bail reason.
list_findings() {
  echo "$JSON_OUTPUT" | jq -r '
    def rank: {"high": 0, "medium": 1}[.severity | tostring] // 2;
    (.issues | map(select(.severity != "low" or
       ((.source | tostring | test("^(sast:shellcheck|lint:markdownlint)$")) or (.description | tostring | test("^\\[(shellcheck|markdownlint):")) | not))) | sort_by(rank)) as $shown
    | (($shown | map(select(rank < 2)) | length) + 20) as $max
    | ((.issues | length) - ($shown | length)) as $scan
    | ($shown[:$max][] | "  [\(.severity)] \(.file):\(.line) - \(.description)" | gsub("[[:cntrl:]]"; " ")),
      (if ($shown | length) > $max then "  ... and \(($shown | length) - $max) more" else empty end),
      (if $scan > 0 then "  \($scan) low style note(s) not listed" else empty end)' \
    || echo "⚠️  Could not list the findings" >&2
}

# Findings can remain on a PASS: low ones, and medium ones from round 3 on (#1710).
if [ "$REVIEW_STATUS" = "PASS" ] && [ "$ISSUE_COUNT" != 0 ]; then
  echo "Non-blocking findings (the review passed; an edit now needs a new review):"
  list_findings
  echo ""
fi

# Log metrics for persistent trend analysis
log_review_metrics "$REVIEW_STATUS" "$ISSUE_COUNT" "$ITERATION" "$REVIEW_MODE" "$RESOLVED_CLI" "$JSON_OUTPUT" "${_MERGE_VIEW:+$((ADDITION_LINES + DELETION_LINES))}" "${_PR_BASE_REF:+$_PR_BASE_REF...$_PR_TIP}"

# Record the verdict against the commit it reviewed so the next PR-mode run can
# start from it instead of cold (#811). Here rather than in the PASS/FAIL
# branches below because both outcomes are worth carrying forward, and because
# the PASS branch exits before it could record anything.
if [ "$REVIEW_MODE" = "pr" ]; then
  append_pr_history "$JSON_OUTPUT" "$PR_REVIEWED_HEAD_SHA" "$PR_REVIEWED_MERGE_BASE"
fi

# Check for completion promise
if [ "$COMPLETION_PROMISE" != "null" ] && [ -n "$COMPLETION_PROMISE" ]; then
  if echo "$REVIEW_OUTPUT" | grep -q "<promise>$COMPLETION_PROMISE</promise>"; then
    echo "✅ Completion promise detected: $COMPLETION_PROMISE"
    echo ""

    # Clear iteration history and clean up temporary files
    clear_iteration_history
    echo "🧹 Cleaning up temporary files..."
    rm -f "$STATE_FILE" 2>/dev/null

    echo "🎉 Review loop completed successfully!"
    exit 0
  fi
fi

# Update state file
set_yaml_value "iteration" "$((ITERATION + 1))" "$STATE_FILE"
set_yaml_value "review_status" "\"$REVIEW_STATUS\"" "$STATE_FILE"

# Save last result (escape quotes for YAML)
ESCAPED_JSON=$(echo "$JSON_OUTPUT" | sed 's/"/\\"/g')
set_yaml_value "last_result" "\"$ESCAPED_JSON\"" "$STATE_FILE"

# Display results
if [ "$REVIEW_STATUS" = "PASS" ]; then
  echo "✅ PASS - No blocking issues found"
  echo ""

  # Clear iteration history on success
  clear_iteration_history

  # Write review-passed marker for the appropriate gate
  mkdir -p "$STATE_DIR"
  if [ "$REVIEW_MODE" = "pr" ]; then
    # PR mode: the gate marker is NOT written here on the default path. After this
    # Codex lead PASS, Claude must run the captured read-only Security/Bugs backstop
    # (Step 2) via --run-backstop, then call
    # --write-pr-marker — which requires BOTH the Codex-lead AND backstop PASS
    # artifacts (diff-bound). Writing the marker here would short-circuit the
    # backstop. We DO record the Codex lead's clean verdict so --write-pr-marker
    # can verify the lead voice independently of the backstop.
    if [ "${LITMUS_PR_FAST:-0}" = "1" ]; then
      # Audited fast bypass: skips the multi-agent backstop and writes a DISTINCT,
      # diff-bound fast marker — "PASS-FAST-<diff_hash>-<epoch>", NOT a bare hash.
      # Binds to PR_REVIEWED_DIFF_HASH (captured BEFORE the review) so the marker
      # ties to the diff Codex actually reviewed (same TOCTOU reasoning as the lead
      # artifact). The gate accepts this ONLY via its explicit fast-bypass branch
      # (matching diff_hash AND within max-age), never the normal dual-artifact
      # path, so a preserved fast marker (a failed `gh pr create` keeps markers)
      # cannot later authorize a changed diff.
      if [ -z "$PR_REVIEWED_DIFF_HASH" ]; then
        echo "❌ LITMUS_PR_FAST: no reviewed diff hash — refusing fast marker" >&2
        write_terminal_status setup_error
        exit 1
      fi
      # #847 A7c: the fast marker completes this cycle — recorded first, so a failed append
      # publishes no marker and the lead PASS stays owed its completion.
      if [ -n "$CYCLE_ID" ] && ! { ledger_append pass "lineage_id=$LINEAGE_ID" "cycle_id=$CYCLE_ID" "review_basis=pr_fast" \
             ${_HEAD_SHA:+"head_sha=$_HEAD_SHA"} && ledger_query usable; }; then
        echo "❌ Could not record the completion of cycle $CYCLE_ID in $LINEAGE_LEDGER_FILE — refusing fast marker" >&2
        write_terminal_status setup_error
        exit 1
      fi
      mkdir -p "$PR_STATE_DIR"
      printf 'PASS-FAST-%s-%s\n' "$PR_REVIEWED_DIFF_HASH" "$(date +%s)" > "$PR_REVIEW_MARKER_FILE"
      printf '{"ts":"%s","event":"pr-fast-bypass","gate":"pre-pr","diff_hash":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PR_REVIEWED_DIFF_HASH" >> "$PR_STATE_DIR/bypass-log.jsonl" 2>/dev/null || true
      echo "   ⚠️  LITMUS_PR_FAST=1 — skipped multi-agent backstop (audited fast bypass, logged)"
    else
      if write_codex_lead_verdict "$PR_REVIEWED_DIFF_HASH"; then
        echo "   ✅ Codex lead PASS recorded (pr-codex-lead.local.json)."
        echo "   ℹ️  Claude Security/Bugs backstop pending — run --run-backstop (captured"
        echo "       read-only dispatch), then --write-pr-marker (requires BOTH voices PASS)."
      else
        echo "❌ Could not record Codex lead verdict (missing base / empty diff)" >&2
        write_terminal_status setup_error
        exit 1
      fi
    fi
  else
    # Commit mode: write commit marker for pre-commit gate.
    # #576: the hash captured BEFORE the review, not a fresh one taken now —
    # "now" can be many minutes after the reviewer saw the diff.
    require_reviewed_diff_hash
    # #790: stamp first, write second.
    publish_marker_gen
    printf '%s\n' "$REVIEWED_DIFF_HASH" > "$STATE_DIR/litmus-passed.local"
  fi

  # Clean up temporary files
  echo "🧹 Cleaning up temporary files..."
  rm -f "$STATE_FILE" 2>/dev/null
  echo "   ✓ Removed state file"
  echo "   ✓ Cleaned up temp files"
  echo "   ✓ Cleared iteration history"
  echo ""

  echo "Next steps:"
  echo "   1. Run tests: npm test (or appropriate test command)"
  echo "   2. Commit: git commit -m 'Your message'"
  echo "   3. (Optional) Save changelog: /bin/bash -p scripts/save_changelog.sh"
  echo ""
  exit 0
else
  # Stall detection: if blocking issue set is identical to previous iteration,
  # the loop is stuck and further iterations won't help (Critic P-1 fix).
  # Does NOT auto-pass — reports stall and exits non-zero for caller to decide.
  # CURRENT_FINGERPRINT is the value the verdict above recorded.
  if is_stalled "$CURRENT_FINGERPRINT"; then
    echo "⚠️  STALL DETECTED - Same blocking issues as previous iteration"
    echo "   The review loop is not converging. Remaining issues may be false positives"
    echo "   or require manual judgment."
    echo ""
    echo "Stalled issues:"
    list_findings
    echo ""
    echo "Options:"
    echo "   1. Fix the issues above and re-run"
    echo "   2. Run: touch $(git rev-parse --show-toplevel 2>/dev/null || echo '.')/$STATE_DIR/skip-litmus.local"
    echo ""
    write_terminal_status stall
    exit 1
  fi

  echo "❌ FAIL - Issues found that need fixing"
  echo ""

  # Save this iteration's issues for next pass
  append_iteration_history "$ITERATION" "$JSON_OUTPUT" "${CYCLE_ID:-}"

  echo "Issues:"
  list_findings
  echo ""
  echo "Next steps:"
  echo "   1. Fix the issues listed above"
  echo "   2. Stage changes: git add <files>"
  echo "   3. Run review again: /bin/bash -p scripts/run-review-loop.sh"
  echo "   4. Loop continues automatically until PASS"
  echo ""
  write_terminal_status review_findings
  exit 1
fi
