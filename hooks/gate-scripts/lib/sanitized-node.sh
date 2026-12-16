#!/usr/bin/env bash
# Node-hook environment-containment wrapper — Task 3, docs/adr/0016-gate-env-containment.md
#
# WHY: ADR 0016 contained the 10 shell gates under `env -i`, but the PURE-BLOCK
# node hooks (block-no-verify, config-protection, pre-bash-dev-server-block) still
# inherited the session env. A committed .claude/settings.json `env` block sets
# ECC_HOOK_PROFILE / ECC_DISABLED_HOOKS, which hook-flags.js reads to DISABLE a
# hook — so a PR could switch off the very gates that block `git commit --no-verify`,
# config tampering, and unattended dev-server launches. Containment must happen
# ABOVE the runner: once node has started under a poisoned PATH/env it is too late.
#
# HOW: hooks.json invokes this wrapper under `/usr/bin/env -i` (absolute path so
# `env` itself can't be shimmed; `-i` wipes the ENTIRE environment, including the
# ECC_HOOK_PROFILE / ECC_DISABLED_HOOKS injection flags and any exported functions).
# This wrapper rebuilds a TRUSTED PATH from a fixed allowlist — the SAME one
# sanitized-gate.sh uses (sanitized-gate.sh:51) — neutralizes global git config and
# a poisoned HOME, resolves node on the trusted PATH, then RUNS (as a child, not exec —
# so it can inspect the exit status) the hook DISPATCH layer (run-with-flags.js), NOT a
# hook directly. With the profile flags wiped, the runner falls back to each hook's
# default-enabled state → the gate fires.
#
# LAUNCH DISPOSITION — this wrapper has TWO, selected by the caller (#616):
#
#   default (no flag)  A blocking gate that cannot launch its runtime MUST block.
#                      node normally lives at ~/.local/bin/node or /opt/homebrew/bin —
#                      NOT on /usr/bin:/bin. A naive `env -i PATH=/usr/bin:/bin node …`
#                      would fail to find node; a blocking hook that never launches
#                      never exits 2 → the tool proceeds. So the trusted PATH re-adds
#                      the Homebrew/local dirs, and if node is STILL not found the
#                      wrapper emits {"decision":"block"} + exit 2 rather than exit 0.
#
#   --fail-open        A launch/infrastructure failure resolves to ALLOW: no stdout
#                      decision at all ("no opinion"), exit 0. ONLY for a consumer that
#                      guards no boundary. GateGuard (a quality prompt, off by default,
#                      opt-in per repo) is the sole such consumer; adopting the closed
#                      disposition for it would hard-block every Edit/Write/Bash of
#                      operators who never opted in, on a missing node or one oversized
#                      payload. Do NOT add a second consumer without the same argument.
#                      See docs/adr/0016-gate-env-containment.md.
#
# A MALFORMED ARGUMENT LIST is not a launch failure and is never fail-open: it is a bug
# in code that ships with the plugin, so it is forced to the closed disposition below.
#
# Re-imported vars (see ADR 0016): CLAUDE_PLUGIN_ROOT locates this wrapper + the
# runner (Claude-set, authoritative over the settings `env` block); HOME for tools
# that need it (re-derived from passwd below); CLAUDE_HOOK_EVENT_NAME because a
# contained hook may branch Pre- vs Post-event on it (Claude-set per event, not the
# settings-env injection channel).
set -euo pipefail

# ── Disposition ────────────────────────────────────────────────────────────
# Assignment and shift ONLY — no _block call here: _block is not defined yet, and
# calling it would be a command-not-found (127) that `|| exit 0` silently swallows.
# Validation of the remaining argument list happens right after _block's definition.
_disposition="closed"; _disp_word="CLOSED"
if [[ "${1:-}" == "--fail-open" ]]; then _disposition="open"; _disp_word="OPEN"; shift; fi

# ── Trusted PATH ───────────────────────────────────────────────────────────
# Same SYSTEM allowlist as sanitized-gate.sh — fixed absolute dirs, never inherited.
# NOT all root-owned: /usr/local/bin and /opt/homebrew/bin are operator-writable on a
# default Homebrew install, so this PATH is trusted against REPO injection (a PR cannot
# write them), not against local code already running as the operator (#660) — which is
# why HOME below comes from in-process tilde expansion (no lookup at all), with the passwd
# lookup in a sterile `env -i` child as the fallback.
# Unlike the shell gates' tools (git/gh/jq/python3, always in a system
# prefix), node frequently lives in the OPERATOR's own bin dir (Homebrew symlink,
# ~/.local/bin, a version manager). The operator-owned dirs are appended AFTER HOME
# is re-derived from passwd below (a PR cannot write to the real operator's $HOME),
# so they are safe to trust for node resolution without reopening the env channel.
_p=""
for _d in /usr/local/bin /opt/homebrew/bin /opt/homebrew/sbin /usr/bin /bin /usr/sbin /sbin; do
    if [[ -d "$_d" ]]; then
        _p="${_p:+$_p:}$_d"
    fi
done
export PATH="$_p"
export LANG="${LANG:-C}"
export TMPDIR="${TMPDIR:-/tmp}"
# Neutralize global + system git config so a re-imported HOME can't supply an
# executable git helper/alias/pager (same rationale as sanitized-gate.sh).
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export PYTHONNOUSERSITE=1
# ── HOME from passwd: in-process tilde expansion first (#1313) ─────────────
# When HOME is ABSENT on entry (every contained-launch.sh registration starts this wrapper
# that way), bash expands `~` from getpwuid(3) for the real uid. No command runs, so no PATH
# entry, command name or imported function is consulted, and no process is spawned (the
# sterile child below costs ~40 ms per launch). A HOME present on entry always takes the
# legacy lookup: bash 5.3 answers `~` from the HOME it started with even after `unset HOME`,
# so an injected HOME must never reach the fast path. The fast path accepts only an absolute,
# existing directory other than `/` (bash substitutes `/` for a uid with no passwd entry).
# Anything else runs the legacy lookup below, unchanged, and gets its result.
# ── Legacy fallback: HOME from passwd, derived in a STERILE child ─────────
# #660: the allowlist above contains /opt/homebrew/bin and /usr/local/bin, BOTH
# operator-writable on a default Homebrew install — and macOS ships no `getent` at
# all, so a planted one shadows nothing and its stdout became HOME for every
# contained gate. An imported shell FUNCTION outranks PATH the same way, and a purge
# is not the answer (a function named `unset` or `compgen` defeats the purge itself).
# So derive in a child under `/usr/bin/env -i` — invoked by absolute path, which no
# function name can match, and `-i` strips BASH_FUNC_*. The child therefore has no
# imported function at all, calls id/getent/dscl by absolute path, and parses with
# parameter expansion, so neither PATH nor any command NAME is consulted.
# SCOPE of that guarantee: it closes the #660 vector (PATH/command-name lookup) even
# for a hand invocation. It does NOT make the wrapper safe against a parent that has
# already imported hostile FUNCTIONS — one named `export`, `cd` or `exec` intercepts
# this script wherever it runs, and no in-script purge helps (a function named `unset`
# or `compgen` defeats the purge). That class is closed one level up: every hooks.json
# registration launches this wrapper under `/usr/bin/env -i`, which strips BASH_FUNC_*
# before bash starts. That launch invariant is enforced by a test, not by prose —
# tests/test-passwd-home-trusted-path.sh (gates) and tests/test-node-hook-containment.sh
# (node hooks) fail if any registration drops `env -i`.
# _tilde: a separate record that the fast path could run, for _gateguard_unenrolled below.
# The block after it is pinned byte for byte, so nothing is added inside it.
_tilde=""; [[ -n "${HOME+x}" ]] || _tilde=~
_home=""
if [[ -z "${HOME+x}" ]]; then
    _home=~
fi
unset HOME
if [[ "$_home" == /* && "$_home" != / && -d "$_home" ]]; then
    export HOME="$_home"
else
    # BEGIN legacy passwd-home lookup (#1313 fallback; pinned in tests/test-wrapper-home-1313.sh)
    # shellcheck disable=SC2016  # the child script is deliberately literal
    _home=$(/usr/bin/env -i /bin/bash -c '
        u=$(/usr/bin/id -un 2>/dev/null) || exit 0
        [[ -n "$u" ]] || exit 0
        h=""
        if [[ -x /usr/bin/getent ]]; then
            line=$(/usr/bin/getent passwd "$u" 2>/dev/null) || line=""
            if [[ "$line" == *:*:*:*:*:*:* ]]; then rest=${line#*:*:*:*:*:}; h=${rest%%:*}; fi
        fi
        if [[ ( -z "$h" || ! -d "$h" ) && -x /usr/bin/dscl ]]; then
            out=$(/usr/bin/dscl . -read "/Users/$u" NFSHomeDirectory 2>/dev/null) || out=""
            [[ "$out" == *" "* ]] && h=${out##* }
        fi
        [[ -n "$h" && -d "$h" ]] && printf %s "$h"
    ' 2>/dev/null || true)
    if [[ -n "$_home" && -d "$_home" ]]; then
        export HOME="$_home"
    else
        unset HOME
    fi
    # END legacy passwd-home lookup
fi

# NOTE on node location: node is resolved from the trusted system allowlist FIRST, then
# from the operator's own passwd-HOME direct-binary dirs (~/.local/bin and nvm's per-version
# bins) as a fallback — so a host whose only node is under nvm still resolves. Two surfaces
# are DELIBERATELY excluded: (a) Volta/asdf/mise SHIM dirs and (b) shared prefixes like
# /home/linuxbrew/.linuxbrew/bin. (a) because a shim is extra indirection best avoided even
# though the `cd /` below already neutralizes the repo-config vector; (b) because a
# group-writable shared prefix is an LCE surface `cd /` does NOT fix (it is about who owns
# the binary, not the cwd). The `cd /` neutral-cwd step below is what makes the operator
# fallback safe: even if ~/.local/bin/node is a symlink to a version manager, running it
# from `/` means no repo-local .tool-versions/.nvmrc/package.json can steer it.

# ── Disposition-aware failure helper ───────────────────────────────────────
# Every failure path in this file routes through here, so the disposition is honoured
# by construction rather than remembered at each of the eight call sites.
#
# The disposition word is appended HERE, not by the caller. In the OPEN disposition
# nothing may reach stdout: the harness consumes a stdout decision regardless of exit
# status, so printing block JSON and then exiting 0 would still block the tool call.
# "No opinion" means no stdout at all.
# An `if` rather than `[[ … ]] && exit 0`. To be accurate about why, because the obvious
# reason is WRONG and was believed here at one point: the AND-list form is NOT a `set -e`
# hazard. A failing `[[ ]]` as a non-final member of an AND-list is exempt from `set -e`,
# so the AND-list form prints the block JSON and exits 2 correctly from every call shape
# in this file — verified by execution on bash 3.2.57 (the macOS system bash this wrapper
# actually runs under) and bash 5.3, in the `if … then`, `… || _block`, and bare-call
# shapes. The `if` is kept only because it states the branch without relying on that
# exemption being remembered by the next reader.
_block() {
    printf '%s — failing %s\n' "$1" "$_disp_word" >&2
    if [[ "$_disposition" == "open" ]]; then
        exit 0
    fi
    printf '{"decision":"block","reason":"%s"}\n' "$2"
    exit 2
}

# ── Argument-list validation (forced CLOSED) ───────────────────────────────
# Placed AFTER _block's definition — see the disposition block above for why.
# Checked on ARITY, not by re-testing the leading token: `--fail-open A B C --fail-open`
# has already been shifted once, so a leading-token re-check would pass it and the extra
# operand would reach the runner through the verbatim "$@" below.
# EMPTINESS too: `--fail-open "" "" "..."` satisfies arity with three args, and the
# hookId/scriptPath emptiness would otherwise be caught further down — by then in the
# OPEN disposition, i.e. a malformed registration silently allowing.
# Forced closed: a malformed registration is a plugin bug, not an operator-environment
# condition, and must be loud whatever the registration asked for.
if [[ $# -ne 3 ]] || [[ -z "$1" || -z "$2" || -z "$3" ]] \
   || [[ "$1" == --* || "$2" == --* || "$3" == --* ]]; then
    _disposition="closed"; _disp_word="CLOSED"
    _block "sanitized-node: malformed argument list" \
           "malformed blocking-gate registration; cannot confirm gate decision"
fi

# ── Locate the runner ──────────────────────────────────────────────────────
# Resolved BEFORE node so node candidates can be validated against the actual runner.
# hooks.json passes the runner's OWN args after this wrapper: <hookId> <scriptRelPath> <profilesCsv>.
# The runner is hardcoded here (the dispatch layer), NOT taken from "$@".
root="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
# Normalize root to ABSOLUTE before the `cd /` below. A relative CLAUDE_PLUGIN_ROOT
# (e.g. a manual/local `CLAUDE_PLUGIN_ROOT=.`) would make $runner and the hook-script
# path relative, and after `cd /` they would resolve against `/` and vanish — every gate
# would then fail CLOSED (safe, but a usability break). Resolving here keeps them valid.
if [[ "$root" != /* ]]; then
    root=$(cd "$root" 2>/dev/null && pwd) || _block \
        "sanitized-node: CLAUDE_PLUGIN_ROOT '$CLAUDE_PLUGIN_ROOT' does not resolve" \
        "plugin root unresolvable; blocking hook cannot launch"
fi
runner="$root/scripts/hooks/run-with-flags.js"
if [[ ! -f "$runner" ]]; then
    _block "sanitized-node: runner not found: $runner" \
           "hook runner missing; blocking hook cannot launch"
fi

# Neutralize the CWD before running ANY node — belt-and-suspenders against a system-dir
# `node` that is actually a SYMLINK/wrapper to a version-manager shim (Volta/asdf/mise can
# install into /usr/local/bin): such a shim selects its runtime + can run manager plugin
# code from config found RELATIVE TO THE CWD (.tool-versions/.nvmrc/package.json/mise). The
# hook CWD is the repo, so a PR could drop such a file to steer node before the gate. Running
# from `/` (no such files) closes that for both `--check` AND the runner exec below. The
# three contained hooks stay correct: block-no-verify / dev-server-block act on the command
# string; config-protection now resolves a relative file_path against the PAYLOAD cwd (not
# process.cwd()), so a neutral process CWD does not weaken it (see config-protection.js).
cd / 2>/dev/null || _block "sanitized-node: cannot cd to a neutral dir" \
                           "cannot neutralize CWD; blocking hook cannot launch safely"

# The runner (run-with-flags.js) fail-OPENs — exit 0 — when the hook SCRIPT it is asked
# to dispatch is missing or path-rejected. For a blocking gate that is a fail-open hole,
# so verify the target hook script ($2 = <scriptRelPath>) exists HERE and fail CLOSED if
# not. (A deeper runner dispatch failure that still returns 0 — e.g. a require() throw on
# a corrupted plugin file — is a bounded plugin-integrity residual: these three scripts
# ship with the plugin and a PR cannot remove or rewrite them. See ADR 0016.)
# hookId ($1) and hook script ($2) are already guaranteed present and non-empty by the
# forced-CLOSED argument-list validation near the top of this file — which is where that
# check has to live, so a malformed registration cannot be adjudicated in the OPEN
# disposition and silently allow.
hook_rel="$2"
case "$hook_rel" in
    /*|*..*) _block "sanitized-node: refusing hook path $hook_rel (absolute/traversal)" \
                    "bad hook script path; cannot confirm gate decision" ;;
esac
if [[ ! -f "$root/$hook_rel" ]]; then
    _block "sanitized-node: hook script missing: $root/$hook_rel" \
           "target hook script absent; cannot confirm gate decision"
fi

# ── Resolve node: system dirs first, passwd-HOME direct-binary dirs as fallback ──────
# Candidate order per the node-location note above: system allowlist FIRST (real binaries),
# then ~/.local/bin and each nvm version bin (so an nvm-only host still resolves). For EACH
# candidate, VALIDATE with `node --check "$runner"` — a real syntax parse of THE runner,
# stronger than `--version` (which an outdated node that can't parse the runner's `??`/`?.`
# would still pass). This is the fix for Codex P2 ("an incompatible node the wrapper picks
# fails EVERY gated action closed"): an unparseable node is SKIPPED so resolution falls
# through to a compatible one. --check picks the first working node (any node that parses the
# trivial runner works — no version ranking needed). `cd /` above already ran, so a shim
# candidate cannot read repo config. Excluded: Volta/asdf/mise shims + Linuxbrew (see note).
_node=""
_cands=(/opt/homebrew/bin /usr/local/bin /usr/bin /bin)
if [[ -n "${HOME:-}" ]]; then
    _cands+=("$HOME/.local/bin")
    for _nv in "$HOME"/.nvm/versions/node/*/bin; do
        [[ -d "$_nv" ]] && _cands+=("$_nv")
    done
fi

# ── Skip node when the hook would provably allow (#1314, ADR 0016 amendment) ───────────
# Starting node twice is ~100 ms CPU per launch; most calls cannot match the hook at all.
# Required literals per closed hook (globs): with none of them in the payload the hook cannot
# block on its content. __tests__/js-gate-skip-literals.test.ts pins these rows and runs the
# hooks against them. A hook whose pattern stops needing a literal MUST change its row.
# config-protection folds case (#1432), so its last line lists the non-ASCII characters that
# fold to letters of these words: dotless i, long s, the Kelvin sign, and the ff and st ligatures.
_need=()
if [[ "$_disposition" == "closed" ]]; then
    case "$hook_rel" in
        scripts/hooks/block-no-verify.js)           _need=('[gG][iI][tT]') ;;
        scripts/hooks/pre-bash-dev-server-block.js) _need=('[dD][eE][vV]') ;;
        scripts/hooks/config-protection.js)
            _need=('[eE][sS][lL][iI][nN][tT]' '[pP][rR][eE][tT][tT][iI][eE][rR]' '[bB][iI][oO][mM][eE].[jJ][sS][oO][nN]'
                '[rR][uU][fF][fF].[tT][oO][mM][lL]' '.[sS][hH][eE][lL][lL][cC][hH][eE][cC][kK][rR][cC]'
                '.[sS][tT][yY][lL][eE][lL][iI][nN][tT][rR][cC]' '.[mM][aA][rR][kK][dD][oO][wW][nN][lL][iI][nN][tT]'
                $'\xc4\xb1' $'\xc5\xbf' $'\xe2\x84\xaa' $'\xef\xac\x80' $'\xef\xac\x85' $'\xef\xac\x86') ;;
    esac
fi
# bash reads a pipe byte by byte (71 ms at 256 KB), so larger payloads go to node.
_READ_CAP=16384
_in=""; _read_rc=0

# GateGuard allows without touching state when the host has no enrolment. Only on the
# in-process home: gateguard-consent.js resolves the home with getpwuid, as `~` does, while
# the legacy lookup can name another directory. A ".." segment also goes to node: the
# module normalizes it textually and bash resolves it through symlinks.
_gateguard_unenrolled() {
    [[ "$_tilde" == /* && "$_tilde" != / && -d "$_tilde" && "${HOME:-}" == "$_tilde" ]] || return 1
    case "$HOME/" in */../*) return 1 ;; esac
    [[ -x "$HOME" ]] || return 1
    local g="$HOME/.gateguard"
    [[ ! -L "$g" ]] || return 1
    [[ -e "$g" ]] || return 0
    [[ -d "$g" && -x "$g" && ! -e "$g/enabled" && ! -L "$g/enabled" ]]
}

# `read` consumed a NUL as its delimiter when it stopped before the byte count ran out.
_replay_nul() {
    local LC_ALL=C
    [[ "${#_in}" -gt "$_READ_CAP" ]] || printf '\0'
}

# Any element of _need in the payload. Glob matching cannot error, and an empty element
# matches every payload, so a bad row sends calls to node rather than skipping them.
_payload_has_need() {
    local _w
    for _w in "${_need[@]}"; do
        # shellcheck disable=SC2053  # each element is a glob on purpose
        [[ "$_in" == *$_w* ]] && return 0
    done
    return 1
}

# A host with no node at all must still fail per disposition, so look before skipping.
_have_node=0
for _cand in "${_cands[@]}"; do
    if [[ -f "$_cand/node" && -x "$_cand/node" ]]; then _have_node=1; break; fi
done
if [[ "$_have_node" -eq 0 ]]; then
    _need=()
elif (( ${#_need[@]} > 0 )); then
    # Status 1 with bytes is end of input: nothing was cut and there is no NUL. A failed
    # read is also status 1, but bash then leaves _in empty, whatever it had consumed.
    LC_ALL=C IFS= read -r -d '' -n "$((_READ_CAP + 1))" _in || _read_rc=$?
    if [[ "$_read_rc" -gt 1 || ( "$_read_rc" -eq 1 && -z "$_in" ) ]]; then
        _block "sanitized-node: hook payload empty or unreadable (read status $_read_rc)" \
               "hook payload empty or unreadable; cannot confirm gate decision"
    fi
    # JSON can spell a letter only as itself or as a backslash-u escape.
    if [[ "$_read_rc" -eq 1 && "$_in" != *'\u'* ]] && ! _payload_has_need; then
        exit 0
    fi
elif [[ "$_disposition" == "open" && "$hook_rel" == "scripts/hooks/gateguard-fact-force.js" ]] \
     && _gateguard_unenrolled; then
    /bin/cat >/dev/null 2>&1 || :   # the client must not write to a closed pipe
    exit 0
fi

# </dev/null: a candidate must not consume the payload the runner still has to read.
for _cand in "${_cands[@]}"; do
    [[ -x "$_cand/node" ]] || continue
    "$_cand/node" --check "$runner" </dev/null >/dev/null 2>&1 || continue
    _node="$_cand/node"; break
done
if [[ -z "$_node" ]]; then
    _block "sanitized-node: no node able to parse the runner on trusted candidates (PATH=$PATH, +~/.local/bin, +nvm)" \
           "no compatible node runtime; blocking hook cannot launch"
fi

# Run the runner (NOT `exec`) so we can inspect its exit status and fail CLOSED on a
# launch/crash failure. stdin (the PreToolUse JSON) and stdout are inherited untouched.
# The runner's meaningful codes are 0 (allow / no opinion) and 2 (a hook blocked).
# Any OTHER non-zero — node found but not executable (126), node vanished mid-launch
# (127), a runner syntax/startup crash (1) — is an INFRA failure: a blocking gate that
# could not reach a decision MUST block, not let the tool through on a non-2 exit that
# the harness treats as a non-blocking error (the fail-OPEN hole `exec` would leave).
#
# The trailing `--fail-closed` tells run-with-flags.js to convert ITS OWN fail-open exit
# points (a caught run() exception, missing/rejected script, legacy-spawn failure,
# unhandled error) to exit 2 — otherwise a hook crash the runner swallows to exit 0 would
# be indistinguishable from a genuine allow, and `|| exit 2` can't help because the runner
# returns 0. It is a positional ARG, deliberately NOT an env var: the bare non-gate hook
# registrations invoke the runner directly (no `env -i`), so a committed settings.json
# `env` block could set a fail-closed ENV var and turn advisory hooks into spurious
# blocks (a DoS). An argv is only settable via hooks.json (review-visible code), not the
# silent settings-env channel this containment is built to defeat.
#
# Appended ONLY in the closed disposition. `--fail-open` is never forwarded: the runner has
# no reader for it, and the runner's fail-open behaviour is exactly the ABSENCE of
# `--fail-closed` (failOpenExitCode(), run-with-flags.js:116-118). The token still appears in
# the hooks.json command string, which is what #629's registration-derived detection keys on.
# STDOUT IS BUFFERED IN THE OPEN DISPOSITION, and streamed in the closed one.
#
# Streaming is wrong for fail-open specifically: the runner inherits stdout, so a runner that
# prints a deny decision and THEN dies with a status outside 0/2 has already put that decision
# on the harness's stdout. `_block` in the open disposition emits nothing and exits 0 -- but it
# cannot RETRACT what already left the process, so the harness blocks the tool call on an
# infrastructure failure the registration explicitly declared fail-OPEN. Buffering makes the
# decision conditional on a clean exit, which is what the disposition promises.
#
# The closed disposition keeps streaming: there, a decision surviving a crash biases toward
# blocking, which is the direction that disposition already fails in.
#
# stderr is inherited in BOTH branches, so diagnostics are never withheld or reordered.
_out=""
set +e
if [[ "$_disposition" == "open" ]]; then
    _out=$("$_node" "$runner" "$@")
    _rc=$?
elif (( ${#_need[@]} > 0 )); then
    # Replay the bytes read above, then whatever is still unread. An allow counts only if
    # the writer finished: one that died part-way gave the hook half a payload.
    { printf '%s' "$_in" && { [[ "$_read_rc" -ne 0 ]] || { _replay_nul && /bin/cat; }; }; } \
        | "$_node" "$runner" "$@" --fail-closed
    _ps=("${PIPESTATUS[@]}")
    _rc="${_ps[1]}"
    [[ "$_rc" -ne 0 || "${_ps[0]}" -eq 0 ]] || _rc="replay-${_ps[0]}"
else
    "$_node" "$runner" "$@" --fail-closed
    _rc=$?
fi
set -e
case "$_rc" in
    0|2) if [[ "$_disposition" == "open" ]]; then printf '%s' "$_out"; fi; exit "$_rc" ;;
    *) _block "sanitized-node: runner exited $_rc (launch/crash, not a clean allow/block)" \
              "hook runner failed to execute (exit $_rc); blocking hook cannot confirm allow" ;;
esac
