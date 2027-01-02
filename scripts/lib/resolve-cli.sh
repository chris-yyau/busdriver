#!/bin/bash
# resolve-cli.sh — Plugin-wide shared CLI library
#
# Single source of truth for CLI availability and resolution.
# Sourced by litmus, blueprint-review, and council.
#
# Usage (sourced):
#   source "${CLAUDE_PLUGIN_ROOT}/scripts/lib/resolve-cli.sh"
#   is_cli_available codex && echo "codex is installed"
#   resolved=$(resolve_review_cli)
#
# Usage (direct, machine-readable):
#   bash resolve-cli.sh --json
#
# Env var: BUSDRIVER_REVIEW_CLI
# Values: auto (default) | codex | agy | grok | builtin | none

# Intentional pipeline patterns throughout: ls | sort | tail for semver
# ordering, tr | head for JSON sanitisation, etc. — masked return values
# from the inner command are not load-bearing here.
# shellcheck disable=SC2312

# Directory this library lives in — used to locate plugin-owned assets
# (agy-stream-review.py, agy-review-guard/) by absolute path, so a reviewed
# repo's CWD cannot substitute its own.
#
# ${BASH_SOURCE[0]} is EMPTY when this file is sourced from zsh (observed
# 2026-07-20 — the operator's login shell). A bare `dirname ""` yields `.`,
# silently resolving the asset against the CALLER'S CWD, i.e. the reviewed
# repo. That is fail-OPEN, not merely wrong: the reviewed repo would supply
# the guard that is meant to constrain its own review.
# So resolve best-effort here and have the dispatch arm ASSERT the asset
# exists; never trust this value on its own.
# NOTE the deliberate absence of a `$0` fallback. Under zsh $0 is `zsh`, so
# `dirname` yields `.` and this would resolve to the REVIEWED REPO's CWD — a
# reviewed repo's own plugin asset would then pass the arm's `-f` existence
# check. Empty is the correct failure value: the arm treats it as fail-closed
# and refuses.
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  # Use the BUILTIN `${var%/*}` to strip the filename — NOT external `dirname`,
  # which would resolve through a possibly repo-injected PATH at source time
  # (before any arm can pin PATH) and could run an attacker `dirname`. `cd`/`pwd`
  # are builtins too, so this whole computation touches no external command.
  _bd_lib_dir="$(cd "${BASH_SOURCE[0]%/*}" 2>/dev/null && pwd -P)" || _bd_lib_dir=""
else
  _bd_lib_dir=""
fi

# #914: the grok children below are found at CALL time via ${BASH_SOURCE[0]},
# which zsh never sets — the council Step 4 block sources this file from zsh, so
# the preflight refused and grok silently resolved to `none`. zsh's %x is the
# file being sourced (not $0, see above), so it names this same file; captured
# here, at source time, because inside a function it would not. :A makes it
# absolute now: a relative path would re-resolve against whatever CWD the caller
# later moves to, letting that directory supply the child. The eval keeps the
# zsh-only syntax away from bash's parser. Either shell's version variable can be
# inherited from the environment, so neither identifies the shell: a bash that got
# an exported ZSH_VERSION hits a bad substitution here, which `|| ...` keeps from
# aborting a `set -e` caller (the value stays empty, as before).
_bd_zsh_src=""
if [[ -n "${ZSH_VERSION:-}" ]]; then
  eval '_bd_zsh_src=${${(%):-%x}:A}' 2>/dev/null || _bd_zsh_src=""
fi
# This file's directory, for lookups made INSIDE functions. Not ${BASH_SOURCE[0]}
# at call time: bash 3.2 reports a function's source from the last PARSED
# definition of that name, so a caller's untaken fallback of the same name
# (dispatch.sh defines _portable_timeout and the grok_* helpers) relocates this
# file to the caller's directory — measured, it skipped the checkout pin.
_bd_self_dir="${_bd_lib_dir:-${_bd_zsh_src%/*}}"

# #803: minimal trusted-source latch helpers — latch runs immediately after these
# three definitions, before any other large function bodies are sourced.

_bd803_canonical_file_path() {
  _BCFP_ARG=${1-}
  _BCFP_OUT=
  # shellcheck disable=SC2016
  _BCFP_SCRIPT='
p=${1-}
[ -n "$p" ] || exit 1
case $p in *'"'"'
'"'"'*) exit 1 ;; esac
n=0
while [ -L "$p" ] && [ "$n" -lt 32 ]; do
  t=$(/usr/bin/readlink "$p"; /usr/bin/printf BD803_EOF) || exit 1
  t=${t%BD803_EOF}
  case $t in *'"'"'
'"'"'*) exit 1 ;; esac
  case $t in
    /*) p=$t ;;
    *) p=$(/usr/bin/dirname -- "$p")/$t ;;
  esac
  n=$((n + 1))
done
[ -L "$p" ] && exit 1
[ -f "$p" ] || exit 1
case $p in *'"'"'
'"'"'*) exit 1 ;; esac
d=$(CDPATH=; cd -- "$(/usr/bin/dirname -- "$p")" && pwd -P) || exit 1
[ -n "$d" ] || exit 1
case $d in *'"'"'
'"'"'*) exit 1 ;; esac
b=$(/usr/bin/basename -- "$p") || exit 1
case $b in *'"'"'
'"'"'*) exit 1 ;; esac
printf "%s/%s\n" "$d" "$b"
'
  _BCFP_OUT="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="/usr/bin:/bin" /bin/bash --noprofile --norc -c "${_BCFP_SCRIPT}" bash "${_BCFP_ARG}")" || _BCFP_OUT=
  case "${_BCFP_OUT}" in
    /*) ;;
    *) _BCFP_OUT= ;;
  esac
  case "${_BCFP_OUT}" in
    *$'\n'*) _BCFP_OUT= ;;
  esac
  [[ -n "${_BCFP_OUT}" ]] && /usr/bin/printf '%s\n' "${_BCFP_OUT}"
}

_bd803_file_sha256() {
  _BFS_PATH=${1-}
  # shellcheck disable=SC2016
  LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH=/usr/bin:/bin PERL5OPT= PERL5LIB= PERLLIB= /bin/bash --noprofile --norc -c 'p=$1; /usr/bin/shasum -a 256 "$p" 2>/dev/null | while IFS= read -r line; do printf "%s" "${line%% *}"; break; done' bash "$_BFS_PATH"
}

_bd803_cleanup_review_lib_exec() {
  if [[ -n "${_BD803_REVIEW_LIB_STAGED:-}" ]]; then
    /bin/rm -f "$_BD803_REVIEW_LIB_STAGED"
    _BD803_REVIEW_LIB_STAGED=
  fi
  _BD803_REVIEW_LIB_EXEC=
}

_bd803_latch_review_lib_pin() {
  _BRLP_PATH=${1-}
  case "$_BRLP_PATH" in
    /dev/fd/*) return 1 ;;
  esac
  [[ -n "$_BRLP_PATH" && -f "$_BRLP_PATH" ]] || return 1
  if [[ "${_BD803_REVIEW_LIB_PIN:-}" != "$_BRLP_PATH" ]]; then
    if [[ -n "${_BD803_REVIEW_LIB_STAGED:-}" ]]; then
      /bin/rm -f "$_BD803_REVIEW_LIB_STAGED"
    fi
    _BD803_REVIEW_LIB_STAGED=
    _BD803_REVIEW_LIB_EXEC=
    _BD803_REVIEW_LIB_SHA=
    # A DIFFERENT pin is a different library, so its first-adopted digest is retired
    # with the rest of the cache. Same pin, different bytes is the case the latch
    # below exists to refuse.
    _BD803_REVIEW_LIB_SHA0=
  fi
  _BD803_REVIEW_LIB_PIN="$_BRLP_PATH"
}

_bd803_ensure_staged_lib() {
  # TRUST BOUNDARY of this staging step, and of the two sibling lanes that share its
  # shape — state it once, because the shape invites a stronger reading.
  #
  # WHAT IS BOUND. The pin is opened ONCE and copied through that descriptor, the copy
  # is hashed, and every review child executes the copy — so the bytes hashed are the
  # bytes executed, and the first digest adopted for a pin is latched and never revised
  # (below). No later rename or replace of the pin can reach a child. An in-place write
  # racing the copy is NOT excluded — a descriptor stays attached to a mutable inode,
  # so a concurrent writer can still tear the bytes cp is reading. What that cannot do
  # is desynchronize hash from execution: whatever landed in the copy is what gets
  # hashed and what gets run.
  #
  # WHAT IS NOT BOUND, and cannot be at this layer. Bash sourced this file by PATHNAME
  # before any of the above ran, and there is no way to hash what the interpreter has
  # already parsed — so the PARENT's own copy of the library is authenticated by
  # nothing, and a writer who replaces the file between that source and this staging
  # gets the replacement hashed against itself for the children. The codex companion is
  # the same shape with no remedy at all: node reopens its pathname, and it is an ESM
  # entry point resolving imports relative to its real directory, so it cannot be
  # staged the way this file is (attempted; it breaks the module graph).
  #
  # WHO THAT ATTACKER IS. All three windows require WRITE ACCESS to the busdriver
  # installation or the operator's plugin cache — outside the reviewed checkout, which
  # is the whole trust anchor this file rests on. Anyone holding it can replace the
  # library, the companion, the gate scripts or the operator's shell rc outright, so
  # nothing here would still be standing to defend. #803's threat model is a poisoned
  # ENVIRONMENT and a hostile reviewed CHECKOUT, and both are closed. Residual,
  # owner-adjudicated, deliberately not papered over.
  #
  # #803: prove OUR state variables are writable before trusting anything in them.
  # A sourcing shell can arrive with them already set READONLY: BASH_ENV is honoured
  # for `bash script.sh`, so an env-injected prelude declares them before this file
  # is ever read, and NEITHER a plain assignment NOR `builtin unset` can clear a
  # readonly (both measured). The source-load reset is therefore not sufficient on
  # its own — without this guard the fast path below accepts any attacker-planted
  # file whose digest matches the attacker's own _SHA, and the clean children
  # execute it (measured end-to-end: the planted script ran).
  # The probe cannot be forged BY A READONLY: a readonly variable cannot accept our
  # fresh unpredictable value, so a mismatch means the variable is not ours. Values
  # are restored on success so the staging cache survives; on failure we refuse.
  #
  # SCOPE — do not read this as more than it is. It is NOT a defence against an
  # ambient DEBUG trap. `set -T` plus a DEBUG trap runs attacker code before every
  # simple command, so it can set these three to $_BESL_RW just before the
  # comparison and back to a planted path and matching digest just after (measured:
  # the planted script executed). No parent-shell check survives that, because the
  # attacker is executing in the parent between any two of our statements.
  # The authoritative boundary is the entry point, not this function: bash in
  # privileged mode ignores BASH_ENV, which is the only environment-reachable way to
  # install that trap or those readonlys, and it refuses BASH_FUNC_* imports too.
  # Every executable entry point that sources this library starts privileged --
  # `#!/bin/bash -p` or the `[[ "$-" != *p* ]]` re-exec -- and
  # tests/test-trusted-review-cli.sh asserts that for each of them. Verified: the
  # same DEBUG-trap and readonly preludes that win without -p both fail with it.
  # This probe is the residual guard for a caller that cannot re-exec.
  _BESL_RW="bd803-rw-$$-${RANDOM}${RANDOM}"
  _BESL_KEEP_PIN="${_BD803_REVIEW_LIB_PIN:-}"
  _BESL_KEEP_STAGED="${_BD803_REVIEW_LIB_STAGED:-}"
  _BESL_KEEP_SHA="${_BD803_REVIEW_LIB_SHA:-}"
  _BESL_KEEP_SHA0="${_BD803_REVIEW_LIB_SHA0:-}"
  _BD803_REVIEW_LIB_PIN="$_BESL_RW"
  _BD803_REVIEW_LIB_STAGED="$_BESL_RW"
  _BD803_REVIEW_LIB_SHA="$_BESL_RW"
  _BD803_REVIEW_LIB_SHA0="$_BESL_RW"
  if [[ "$_BD803_REVIEW_LIB_PIN" != "$_BESL_RW" \
     || "$_BD803_REVIEW_LIB_STAGED" != "$_BESL_RW" \
     || "$_BD803_REVIEW_LIB_SHA" != "$_BESL_RW" \
     || "$_BD803_REVIEW_LIB_SHA0" != "$_BESL_RW" ]]; then
    return 1
  fi
  _BD803_REVIEW_LIB_PIN="$_BESL_KEEP_PIN"
  _BD803_REVIEW_LIB_STAGED="$_BESL_KEEP_STAGED"
  _BD803_REVIEW_LIB_SHA="$_BESL_KEEP_SHA"
  _BD803_REVIEW_LIB_SHA0="$_BESL_KEEP_SHA0"
  if [[ -n "${_BD803_REVIEW_LIB_STAGED:-}" && -f "${_BD803_REVIEW_LIB_STAGED}" && -n "${_BD803_REVIEW_LIB_SHA:-}" ]]; then
    _BESL_NOW="$(_bd803_file_sha256 "$_BD803_REVIEW_LIB_STAGED")" || return 1
    [[ "$_BESL_NOW" == "$_BD803_REVIEW_LIB_SHA" ]] && return 0
    /bin/rm -f "$_BD803_REVIEW_LIB_STAGED"
    _BD803_REVIEW_LIB_STAGED=
    _BD803_REVIEW_LIB_EXEC=
    _BD803_REVIEW_LIB_SHA=
  fi
  [[ -n "${_BD803_REVIEW_LIB_PIN:-}" && -f "$_BD803_REVIEW_LIB_PIN" ]] || return 1
  case "$_BD803_REVIEW_LIB_PIN" in
    /dev/fd/*) return 1 ;;
  esac
  _BESL_OUT=$(
    # shellcheck disable=SC2016
    LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
      /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c '
pin=$1
case $pin in /dev/fd/*) exit 1 ;; esac
case $pin in *'"'"'
'"'"'*) exit 1 ;; esac
n=0
while [ -L "$pin" ] && [ "$n" -lt 32 ]; do
  t=$(/usr/bin/readlink "$pin"; /usr/bin/printf BD803_EOF) || exit 1
  t=${t%BD803_EOF}
  case $t in *'"'"'
'"'"'*) exit 1 ;; esac
  case $t in
    /*) pin=$t ;;
    *) pin=$(/usr/bin/dirname -- "$pin")/$t ;;
  esac
  n=$((n + 1))
done
[ -L "$pin" ] && exit 1
case $pin in *'"'"'
'"'"'*) exit 1 ;; esac
d=$(CDPATH=; cd -- "$(/usr/bin/dirname -- "$pin")" && pwd -P) || exit 1
[ -n "$d" ] || exit 1
case $d in *'"'"'
'"'"'*) exit 1 ;; esac
b=$(/usr/bin/basename -- "$pin") || exit 1
case $b in *'"'"'
'"'"'*) exit 1 ;; esac
pin="$d/$b"
staged=$(/usr/bin/mktemp -t bd803-lib.XXXXXX) || exit 1
# #803: group redirection, not `exec`. `builtin exec 3< f` redirects the
# `builtin` COMMAND, so fd 3 is closed again before the next line (measured,
# bash 3.2 / macOS) — the staging cp then failed and every review dispatch
# refused. A group redirect holds the descriptor for the whole block and uses
# no shadowable builtin word at all.
#
# TRUST BOUNDARY of this staging step — state it, because the shape invites a
# stronger reading than it earns:
#   BOUND: every LATER read of the review lib. The copy is taken from the held
#     fd 3, not from a second open of "$pin", and the regular-file check below
#     tests the OPENED descriptor rather than the pathname — so nothing between
#     here and the last retry minutes from now can re-point what was staged.
#   NOT BOUND: this first open itself, and be precise about what that means. The
#     parent goes on executing the inode bash already holds open, so a swap of
#     "$pin" AFTER sourcing does not change the parent — it makes the STAGED copy
#     diverge from the sourced bytes, and the env -i children would then run the
#     swapped code with a digest that matches itself. That divergence is real.
#     It is not closable from inside this file: bash exposes no descriptor for
#     the `source` that read it, so there is nothing to stage FROM but the
#     pathname. Closing it means the launcher stages the artifact first and
#     sources THAT — a change to every caller that sources this library, not to
#     this function. What does not change is the capability required: write
#     access to the pinned lib path. An attacker holding it a moment earlier
#     subverts the parent directly, which is strictly worse. So this is a blast
#     radius the staging does not shrink, not a new door it opens.
#     Owner-adjudicated 2026-09-02 as out of scope for #803, whose threat model
#     is the shadowable-builtin/poisoned-environment class, not same-uid write.
# `&&`, not `|| exit 1`: an exit inside the group leaves the mktemp file behind,
# because the outer cleanup handler never runs. Falling through to it removes it.
{ [ -f /dev/fd/3 ] && /bin/cp /dev/fd/3 "$staged"; } 3< "$pin" || { /bin/rm -f "$staged"; exit 1; }
/bin/chmod 500 "$staged" || { /bin/rm -f "$staged"; exit 1; }
sha=$(/usr/bin/shasum -a 256 "$staged" 2>/dev/null | while IFS= read -r line; do printf "%s" "${line%% *}"; break; done)
[ -n "$sha" ] || { /bin/rm -f "$staged"; exit 1; }
printf "%s\n%s\n%s\n" "$pin" "$staged" "$sha"
' bash "$_BD803_REVIEW_LIB_PIN"
  ) || return 1
  _BD803_REVIEW_LIB_PIN=$(/usr/bin/printf '%s\n' "$_BESL_OUT" | /usr/bin/sed -n '1p')
  _BD803_REVIEW_LIB_STAGED=$(/usr/bin/printf '%s\n' "$_BESL_OUT" | /usr/bin/sed -n '2p')
  _BD803_REVIEW_LIB_SHA=$(/usr/bin/printf '%s\n' "$_BESL_OUT" | /usr/bin/sed -n '3p')
  case "$_BD803_REVIEW_LIB_PIN" in *$'\n'*) return 1 ;; esac
  case "$_BD803_REVIEW_LIB_STAGED" in *$'\n'*) return 1 ;; esac
  case "$_BD803_REVIEW_LIB_SHA" in *$'\n'*) return 1 ;; esac
  # A missing or altered staged copy is a cache MISS, and the branch above clears the
  # cache and re-stages from the pin. Adopting whatever digest the pin now carries
  # would make _bd803_verify_review_lib_bytes verify the replacement against itself:
  # a writer who can replace the pin AND drop the staged copy would get the new bytes
  # executed by every later review child, with the byte check reporting success.
  # The first digest adopted for THIS pin is therefore latched and never revised --
  # same pin, different bytes refuses. A genuinely different pin retires the latch in
  # _bd803_latch_review_lib_pin, which is the only legitimate way to change libraries.
  if [[ -n "${_BD803_REVIEW_LIB_SHA0:-}" && "$_BD803_REVIEW_LIB_SHA" != "$_BD803_REVIEW_LIB_SHA0" ]]; then
    # Remove BEFORE clearing the variable: the copy was already written by the child
    # above, and dropping the only reference to it leaks an executable file into
    # TMPDIR on every refused attempt.
    [[ -n "${_BD803_REVIEW_LIB_STAGED:-}" ]] && /bin/rm -f "$_BD803_REVIEW_LIB_STAGED"
    _BD803_REVIEW_LIB_STAGED=
    _BD803_REVIEW_LIB_EXEC=
    _BD803_REVIEW_LIB_SHA=
    return 1
  fi
  _BD803_REVIEW_LIB_SHA0="$_BD803_REVIEW_LIB_SHA"
  _BD803_REVIEW_LIB_EXEC="$_BD803_REVIEW_LIB_STAGED"
  [[ -n "$_BD803_REVIEW_LIB_PIN" && -n "$_BD803_REVIEW_LIB_STAGED" && -f "$_BD803_REVIEW_LIB_STAGED" && -n "$_BD803_REVIEW_LIB_SHA" ]] || return 1
  # Trap only in the top-level shell. Command-substitution subshells inherit traps and
  # fire EXIT cleanup when they return, which deletes the staged copy before the caller
  # can use the path ($(_bd803_review_lib_exec) in _execute_codex).
  #
  # And only when the SOURCING script has no EXIT handler of its own. `trap ... EXIT`
  # replaces, it does not chain, so installing one here would silently drop a
  # caller's cleanup of its own temp files, locks or credential-bearing dirs. When
  # the caller owns EXIT we skip and leave the staged copy to TMPDIR reaping —
  # this trap is temp-file hygiene, never a trust boundary, so losing it costs a
  # file and never a decision. (That is also why `builtin trap` being shadowable
  # is not a fail-open here: a shadow means no trap, which leaks, not admits.)
  if [[ -z "${_bd803_review_lib_exec_trap_set:-}" && "${BASH_SUBSHELL:-0}" -eq 0 ]] \
     && [[ -z "$(builtin trap -p EXIT 2>/dev/null)" ]]; then
    _bd803_review_lib_exec_trap_set=1
    builtin trap '_bd803_cleanup_review_lib_exec' EXIT
  fi
}

# #803: latch canonical resolve-cli.sh once at trusted source load.
#
# Plain assignments, NOT `builtin unset`. `builtin` is itself shadowable — an
# imported `BASH_FUNC_builtin%%='() { :; }'` makes `builtin unset` a silent no-op
# (measured), so an attacker-supplied _BD803_REVIEW_LIB_STAGED / _SHA would survive
# this reset; _bd803_ensure_staged_lib then finds a staged file whose digest
# matches, never binds it to _BD803_REVIEW_LIB_PIN, and the clean children execute
# those bytes. Assignment is grammar rather than a command word, so no exported
# function can intercept it. Every reader here tests emptiness (-n/-z), so an empty
# value is equivalent to an unset one — and the same idiom is already used by
# _bd803_cleanup_review_lib_exec above.
#
# ACCEPTED RESIDUAL (raised in PR review, refused deliberately): re-sourcing this
# library in one shell drops the path to a previously staged copy WITHOUT deleting
# it, so each redundant source leaks ~250KB into TMPDIR until the OS reaps it. The
# obvious repair -- call _bd803_cleanup_review_lib_exec before clearing -- is worse
# than the leak: that function `/bin/rm -f`s whatever _BD803_REVIEW_LIB_STAGED
# holds, and the whole reason this reset exists is that the value may be
# ATTACKER-SUPPLIED from the environment. Honouring it would hand an injected
# variable an arbitrary-file-delete primitive to buy back a temp file. The other
# suggested repair -- preserve initialized staging state across a re-source -- is
# the same fail-open by a different route: it trusts exactly the state this reset
# is here to distrust. A bounded temp-file leak is the cheaper side of that trade.
_BD803_REVIEW_LIB_PIN=
_BD803_REVIEW_LIB_STAGED=
_BD803_REVIEW_LIB_EXEC=
_BD803_REVIEW_LIB_SHA=
_BD803_REVIEW_LIB_SHA0=
_bd803_pin_latched=
_bd803_review_lib_exec_trap_set=
_bd803_pin_src="${BASH_SOURCE[0]-}"
case "$_bd803_pin_src" in
  /dev/fd/*) ;;
  *)
    _bd803_pin_latched=1
    case "$_bd803_pin_src" in
      /*) ;;
      *) _bd803_pin_src="${PWD%/}/${_bd803_pin_src}" ;;
    esac
    case "$_bd803_pin_src" in *$'\n'*) _bd803_pin_src= ;; esac
    if [[ -n "$_bd803_pin_src" && -f "$_bd803_pin_src" ]]; then
      _BD803_REVIEW_LIB_PIN="$_bd803_pin_src"
    fi
    ;;
esac
if [[ "${BASH_SUBSHELL:-0}" -eq 0 && -n "${_BD803_REVIEW_LIB_PIN:-}" ]]; then
  # `|| :` is load-bearing. Every entry point sources this library under
  # `set -euo pipefail`, and a failing command as the last statement of an `if`
  # body is NOT exempt from `set -e` — so a benign staging failure here (no
  # mktemp, no shasum, unwritable TMPDIR, E2BIG) killed the sourcing script at
  # source time with no diagnostic at all: run-shell-tests.sh, dispatch.sh and
  # both review loops would die before printing a word. This is a warm-the-cache
  # latch, never a gate; every consumer re-checks staging and fails closed on its
  # own, so a miss here must degrade to "not staged yet", not to a silent abort.
  _bd803_ensure_staged_lib || :
fi



_bd803_review_lib_exec() {
  # Lazy staging must run in the caller shell — not inside $() — or the subshell EXIT
  # trap deletes the staged bytes before the returned path is usable.
  if [[ "${BASH_SUBSHELL:-0}" -eq 0 ]]; then
    _bd803_ensure_staged_lib || return 1
  fi
  if [[ -n "${_BD803_REVIEW_LIB_STAGED:-}" && -r "${_BD803_REVIEW_LIB_STAGED}" ]]; then
    /usr/bin/printf '%s' "$_BD803_REVIEW_LIB_STAGED"
  elif [[ -n "${_BD803_REVIEW_LIB_PIN:-}" && -f "$_BD803_REVIEW_LIB_PIN" ]]; then
    /usr/bin/printf '%s' "$_BD803_REVIEW_LIB_PIN"
  fi
}

_bd803_verify_review_lib_bytes() {
  _bd803_ensure_staged_lib || return 1
  [[ -n "${_BD803_REVIEW_LIB_STAGED:-}" && -f "${_BD803_REVIEW_LIB_STAGED}" && -n "${_BD803_REVIEW_LIB_SHA:-}" ]] || return 1
  _BRLV_NOW="$(_bd803_file_sha256 "$_BD803_REVIEW_LIB_STAGED")" || return 1
  [[ "$_BRLV_NOW" == "$_BD803_REVIEW_LIB_SHA" ]]
}

_bd803_bash_staged_lib() {
  _BSL_ARGS=("$@")
  # Consume the one-shot ambient-PATH flag BEFORE the staging call can bail out.
  # Reading it afterwards leaked it across a failed attempt: the NEXT call — one
  # that is supposed to run its clean child on the fixed PATH=/usr/bin:/bin, e.g.
  # --print-trusted-companion or --print-trusted-home — inherited the flag and
  # silently used the caller's ambient PATH instead. Assignment, not `builtin
  # unset`, for the usual shadow reason.
  _BSL_AMBIENT="${_BD803_STAGED_AMBIENT_PATH:-}"
  _BD803_STAGED_AMBIENT_PATH=
  _bd803_ensure_staged_lib || return 1
  _BSL_PATH=/usr/bin:/bin
  if [[ "$_BSL_AMBIENT" == 1 ]]; then
    _BSL_PATH="${PATH-}"
  fi
  LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
    /usr/bin/env -i PATH="${_BSL_PATH}" PWD="${PWD-}" BD803_STAGED_PATH="${_BD803_REVIEW_LIB_STAGED}" BD803_EXPECTED_SHA="${_BD803_REVIEW_LIB_SHA}" \
      /bin/bash --noprofile --norc -c "
staged=\${BD803_STAGED_PATH-}
expected=\${BD803_EXPECTED_SHA-}
[[ -n \"\${staged}\" && -f \"\${staged}\" && -n \"\${expected}\" ]] || exit 1
# #803: read the lib ONCE, then hash and execute those exact bytes. Hashing one
# descriptor and executing another (however the two are opened) always leaves a
# window in which the digest passes while different bytes run. Here the bytes live
# in \${src} from the single read onward: the digest is taken over \${src} and the
# process substitution feeds back \${src}, so what was verified is what executes.
# There is no second open and nothing on disk is consulted after the read.
# INVARIANT: \$(cat) strips trailing newlines and printf '%s\\n' restores exactly
# one, so this digest equals shasum(file) only while resolve-cli.sh ends in exactly
# one newline and holds no NUL. A violation fails closed — every dispatch refuses.
# The BUILTIN printf, not /usr/bin/printf: the library is ~248 KB and Linux caps a
# single exec argument at MAX_ARG_STRLEN (128 KB), so handing \${src} to an external
# printf is E2BIG on the CI runners even though macOS, which caps only the total,
# allows it. A builtin never execs, so no per-argument limit applies. Safe here
# because this whole child runs under env -i, where no BASH_FUNC_* shadow survives.
src=\$(/bin/cat -- \"\${staged}\") || exit 1
sha=\$(builtin printf '%s\n' \"\${src}\" | /usr/bin/shasum -a 256 2>/dev/null | /usr/bin/cut -d' ' -f1)
[[ -n \"\${sha}\" && \"\${sha}\" == \"\${expected}\" ]] || exit 1
/bin/bash --noprofile --norc <(builtin printf '%s\n' \"\${src}\") \"\$@\"
exit \$?
" bash "${_BSL_ARGS[@]}"
}
_bd803_bash_staged_lib_ambient() {
  _BD803_STAGED_AMBIENT_PATH=1
  _bd803_bash_staged_lib "$@"
}

# Review-mode _portable_timeout: fd-backed bash when _pt_lib is the staged copy.
_bd803_bash_pt_lib() {
  _BPL_ARGS=("$@")
  if [[ "${_pt_lib}" == "${_BD803_REVIEW_LIB_STAGED:-}" ]]; then
    _bd803_bash_staged_lib "${_BPL_ARGS[@]}"
  else
    LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
      /usr/bin/env -i PATH=/usr/bin:/bin PWD="${PWD-}" /bin/bash --noprofile --norc "${_pt_lib}" "${_BPL_ARGS[@]}"
  fi
}

_bd803_bash_pt_lib_ambient_path() {
  _BPL_ARGS=("$@")
  if [[ "${_pt_lib}" == "${_BD803_REVIEW_LIB_STAGED:-}" ]]; then
    _BD803_STAGED_AMBIENT_PATH=1
    _bd803_bash_staged_lib "${_BPL_ARGS[@]}"
  else
    LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
      /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc "${_pt_lib}" "${_BPL_ARGS[@]}"
  fi
}

# ── Low-level utilities (used by all three systems) ──────────────

# #789/#803: trusted review CLI resolve (env -i children; no shadowable parent builtins).
_trusted_cli_phys_dir() {
  _TCPD_ARG=${1-}
  # shellcheck disable=SC2016
  _TCPD_SCRIPT='
p=${1-}
[ -n "$p" ] || exit 1
cd -P -- "$p" 2>/dev/null || exit 1
out=$(pwd -P) || exit 1
[ -n "$out" ] || exit 1
case $out in
  /*) ;;
  *) exit 1 ;;
esac
# Colon refusal, same as the phys_dir copies: a physical directory whose name
# contains ":" becomes TWO entries when components are joined into a PATH, and
# the injected half can point back into the reviewed checkout. PATH has no
# quoting to escape with, so refuse. This copy is an embedded SCRIPT, not a
# function, so it exits rather than returns. (No apostrophes -- single-quoted.)
case $out in
  *:*) exit 1 ;;
esac
printf "%s\n" "$out"
'
  LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="/usr/bin:/bin" /bin/bash --noprofile --norc -c "${_TCPD_SCRIPT}" bash "${_TCPD_ARG}"
}

# True when $1 is INSIDE the reviewed checkout (env -i; fail-closed).
_trusted_cli_dir_in_checkout() {
  _TCDIC_ARG=${1-}
  # shellcheck disable=SC2016
  _TCDIC_SCRIPT='
p=${1-}
[ -n "$p" ] || exit 0
n=0
while [ -L "$p" ] && [ "$n" -lt 32 ]; do
  t=$(/usr/bin/readlink "$p") || exit 0
  case $t in
    /*) p=$t ;;
    *) p=$(/usr/bin/dirname -- "$p")/$t ;;
  esac
  n=$((n + 1))
done
[ -L "$p" ] && exit 0
if [ -d "$p" ]; then d=$p; else d=$(/usr/bin/dirname -- "$p"); fi
d=$(cd -P -- "$d" 2>/dev/null && pwd -P) || exit 0
[ -n "$d" ] || exit 0
root=$(pwd -P) || exit 0
while [ -n "$root" ] && [ "$root" != / ]; do
  [ -e "$root/.git" ] && break
  case $root in
    */*) root=${root%/*} ;;
    *) root=/ ;;
  esac
done
[ -n "$root" ] && [ "$root" != / ] && [ -e "$root/.git" ] || exit 0
walk=$d
while [ -n "$walk" ] && [ "$walk" != / ]; do
  [ "$walk" -ef "$root" ] && exit 0
  case $walk in
    */*) walk=${walk%/*} ;;
    *) walk=/ ;;
  esac
done
exit 1
'
  LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="/usr/bin:/bin" /bin/bash --noprofile --norc -c "${_TCDIC_SCRIPT}" bash "${_TCDIC_ARG}"
}


_resolve_trusted_cli_bin() {
  # Parent: keywords/assignments/abs paths only; PATH walk in env -i child.
  _RTCB_NAME=${1-}
  _RTCB_OUT=
  # Fixed script literal via assignment (not a heredoc inside $(...)).
  # shellcheck disable=SC2016
  _RTCB_SCRIPT='
cli_name=$1
[ -n "$cli_name" ] || exit 1
phys_dir() {
  target=$1
  [ -n "$target" ] || return 1
  out=$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c "cd -P -- \"\$1\" || exit 1; pwd -P" bash "$target") || return 1
  case $out in
    /*) ;;
    *) return 1 ;;
  esac
  # A physical directory whose name contains a colon cannot be represented in a
  # PATH at all: the components below are joined with ":", so one such directory
  # silently becomes TWO entries, and the injected half can point back into the
  # reviewed checkout and win a companion bare-command lookup. There is no
  # escaping to fall back on -- PATH has no quoting -- so refuse it. A symlink
  # can physicalize into exactly this shape, which is why the check is here, on
  # the resolved physical path, rather than on the input.
  case $out in
    *:*) return 1 ;;
  esac
  [ -n "$out" ] || return 1
  printf "%s\n" "$out"
}
checkout_root() {
  cwd=$(phys_dir .) || return 1
  out=$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c "
root=\$1
walk=\$root
while [ -n \"\$walk\" ] && [ \"\$walk\" != / ]; do
  if [ -e \"\$walk/.git\" ]; then
    printf \"%s\\n\" \"\$walk\"
    exit 0
  fi
  case \$walk in
    */*) walk=\${walk%/*} ;;
    *) walk=/ ;;
  esac
done
exit 1
" bash "$cwd") || return 1
  case $out in
    /*) ;;
    *) return 1 ;;
  esac
  # Same colon refusal as phys_dir: this walk builds its own path rather than
  # returning the one phys_dir produced, so it needs the guard independently.
  # (No apostrophes in this comment -- it lives inside a single-quoted script.)
  case $out in
    *:*) return 1 ;;
  esac
  [ -n "$out" ] || return 1
  printf "%s\n" "$out"
}
dir_in_checkout() {
  dir=$1
  root=$(checkout_root) || return 0
  [ "$dir" -ef "$root" ] && return 0
  walk=$dir
  while [ -n "$walk" ] && [ "$walk" != / ]; do
    [ "$walk" -ef "$root" ] && return 0
    walk=${walk%/*}
  done
  return 1
}
physical_path() {
  p=$1
  n=0
  while [ -L "$p" ] && [ "$n" -lt 32 ]; do
    t=$(/usr/bin/readlink "$p") || return 1
    case $t in
      /*) p=$t ;;
      *) p=$(/usr/bin/dirname -- "$p")/$t ;;
    esac
    n=$((n + 1))
  done
  [ -L "$p" ] && return 1
  [ -f "$p" ] && [ -x "$p" ] || return 1
  realdir=$(phys_dir "$(/usr/bin/dirname -- "$p")") || return 1
  base=$(/usr/bin/basename -- "$p")
  printf "%s\n" "${realdir}/${base}"
}
bin=
pathrest=${PATH}:
while [ -n "$pathrest" ]; do
  d=${pathrest%%:*}
  pathrest=${pathrest#*:}
  [ -n "$d" ] || d=.
  [ -f "$d/$cli_name" ] && [ -x "$d/$cli_name" ] || continue
  case $d/$cli_name in
    /*) bin=$d/$cli_name ;;
    *)
      launchdir=$(phys_dir "$d") || continue
      bin=${launchdir}/${cli_name}
      ;;
  esac
  break
done
case $bin in
  /*) ;;
  *) exit 1 ;;
esac
[ -n "$bin" ] || exit 1
launchdir=$(phys_dir "$(/usr/bin/dirname -- "$bin")") || exit 1
[ -n "$launchdir" ] || exit 1
target=$(physical_path "$bin") || exit 1
realdir=$(phys_dir "$(/usr/bin/dirname -- "$target")") || exit 1
dir_in_checkout "$realdir" && exit 1
dir_in_checkout "$launchdir" && exit 1
printf "%s\n" "$target"
exit 0
'
  # shellcheck disable=SC2269
  _RTCB_OUT="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc -c "${_RTCB_SCRIPT}" bash "${_RTCB_NAME}")" || _RTCB_OUT="${_RTCB_OUT}"
  [[ -n "${_RTCB_OUT}" && "${_RTCB_OUT}" == /* ]] && /usr/bin/printf '%s\n' "${_RTCB_OUT}"
}

# Usage: _review_dispatch_path <physical-bin> <cli-name> [require-node]
_review_dispatch_path() {
  # Loader blanks belong in env -i children / --review scrub only (#789 litmus).
  _RDP_BIN=${1-}
  _RDP_NAME=${2-}
  _RDP_MODE=${3-}
  _RDP_OUT=
  # shellcheck disable=SC2016
  _RDP_SCRIPT='
bin=$1
cli_name=$2
mode=$3
[ -n "$bin" ] && [ -n "$cli_name" ] || exit 1
case $bin in
  /*) ;;
  *) exit 1 ;;
esac
phys_dir() {
  target=$1
  [ -n "$target" ] || return 1
  out=$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c "cd -P -- \"\$1\" || exit 1; pwd -P" bash "$target") || return 1
  case $out in
    /*) ;;
    *) return 1 ;;
  esac
  # Colon refusal, same as the other phys_dir copies: a physical directory whose
  # name contains ":" becomes TWO entries when components are joined into a PATH,
  # and the injected half can point back into the reviewed checkout. PATH has no
  # quoting to escape with, so refuse. (No apostrophes -- some copies live inside
  # a single-quoted script.)
  case $out in
    *:*) return 1 ;;
  esac
  [ -n "$out" ] || return 1
  printf "%s\n" "$out"
}
checkout_root() {
  cwd=$(phys_dir .) || return 1
  out=$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c "
root=\$1
walk=\$root
while [ -n \"\$walk\" ] && [ \"\$walk\" != / ]; do
  if [ -e \"\$walk/.git\" ]; then
    printf \"%s\\n\" \"\$walk\"
    exit 0
  fi
  case \$walk in
    */*) walk=\${walk%/*} ;;
    *) walk=/ ;;
  esac
done
exit 1
" bash "$cwd") || return 1
  case $out in
    /*) ;;
    *) return 1 ;;
  esac
  [ -n "$out" ] || return 1
  printf "%s\n" "$out"
}
dir_in_checkout() {
  dir=$1
  root=$(checkout_root) || return 0
  [ "$dir" -ef "$root" ] && return 0
  walk=$dir
  while [ -n "$walk" ] && [ "$walk" != / ]; do
    [ "$walk" -ef "$root" ] && return 0
    walk=${walk%/*}
  done
  return 1
}
physical_path() {
  p=$1
  n=0
  while [ -L "$p" ] && [ "$n" -lt 32 ]; do
    t=$(/usr/bin/readlink "$p") || return 1
    case $t in
      /*) p=$t ;;
      *) p=$(/usr/bin/dirname -- "$p")/$t ;;
    esac
    n=$((n + 1))
  done
  [ -L "$p" ] && return 1
  [ -f "$p" ] && [ -x "$p" ] || return 1
  realdir=$(phys_dir "$(/usr/bin/dirname -- "$p")") || return 1
  base=$(/usr/bin/basename -- "$p")
  printf "%s\n" "${realdir}/${base}"
}
resolve_trusted() {
  name=$1
  [ -n "$name" ] || return 1
  found=
  pathrest=${PATH}:
  while [ -n "$pathrest" ]; do
    d=${pathrest%%:*}
    pathrest=${pathrest#*:}
    [ -n "$d" ] || d=.
    [ -f "$d/$name" ] && [ -x "$d/$name" ] || continue
    case $d/$name in
      /*) found=$d/$name ;;
      *)
        ld=$(phys_dir "$d") || continue
        found=${ld}/${name}
        ;;
    esac
    break
  done
  case $found in
    /*) ;;
    *) return 1 ;;
  esac
  [ -n "$found" ] || return 1
  ld=$(phys_dir "$(/usr/bin/dirname -- "$found")") || return 1
  [ -n "$ld" ] || return 1
  target=$(physical_path "$found") || return 1
  rd=$(phys_dir "$(/usr/bin/dirname -- "$target")") || return 1
  dir_in_checkout "$rd" && return 1
  dir_in_checkout "$ld" && return 1
  printf "%s\n" "$target"
}
launchdir_for() {
  want=$1
  name=$2
  pathrest=${PATH}:
  while [ -n "$pathrest" ]; do
    d=${pathrest%%:*}
    pathrest=${pathrest#*:}
    [ -n "$d" ] || d=.
    e=$d/$name
    [ -e "$e" ] || [ -L "$e" ] || continue
    [ -f "$e" ] && [ -x "$e" ] || continue
    ld=$(phys_dir "$d") || continue
    dir_in_checkout "$ld" && continue
    cand=$(physical_path "$e") || continue
    if [ "$cand" = "$want" ]; then
      printf "%s\n" "$ld"
      return 0
    fi
  done
  return 1
}
bindir=$(phys_dir "$(/usr/bin/dirname -- "$bin")") || exit 1
[ -n "$bindir" ] || exit 1
dir_in_checkout "$bindir" && exit 1
launchdir=
launchdir=$(launchdir_for "$bin" "$cli_name") || launchdir=
needs_node=0
if [ "$mode" = require-node ]; then
  needs_node=1
else
  if [ -f "$bin" ]; then shebang=$(/usr/bin/head -n 1 -- "$bin" 2>/dev/null | /usr/bin/tr -d "\\000") || shebang=; else shebang=; fi
  case $shebang in
    "#!/usr/bin/env node"|"#!/usr/bin/env node "*|\
    "#! /usr/bin/env node"|"#! /usr/bin/env node "*|\
    "#!/usr/bin/env -S node"|"#!/usr/bin/env -S node "*|\
    "#! /usr/bin/env -S node"|"#! /usr/bin/env -S node "*)
      needs_node=1
      ;;
  esac
fi
nodedir=
if [ "$needs_node" -eq 1 ]; then
  nodebin=$(resolve_trusted node) || exit 1
  [ -n "$nodebin" ] || exit 1
  nodedir=$(phys_dir "$(/usr/bin/dirname -- "$nodebin")") || exit 1
  [ -n "$nodedir" ] || exit 1
  dir_in_checkout "$nodedir" && exit 1
  if [ -n "$launchdir" ] && [ "$launchdir" != "$bindir" ]; then
    printf "%s\n" "${nodedir}:${launchdir}:${bindir}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
  else
    printf "%s\n" "${nodedir}:${bindir}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
  fi
else
  nodebin=$(resolve_trusted node) || nodebin=
  if [ -n "$nodebin" ]; then
    nodedir=$(phys_dir "$(/usr/bin/dirname -- "$nodebin")") || nodedir=
    if [ -n "$nodedir" ]; then
      dir_in_checkout "$nodedir" && nodedir=
    fi
  fi
  if [ -n "$launchdir" ] && [ "$launchdir" != "$bindir" ]; then
    if [ -n "$nodedir" ]; then
      printf "%s\n" "${launchdir}:${bindir}:${nodedir}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    else
      printf "%s\n" "${launchdir}:${bindir}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    fi
  else
    if [ -n "$nodedir" ]; then
      printf "%s\n" "${bindir}:${nodedir}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    else
      printf "%s\n" "${bindir}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    fi
  fi
fi
exit 0
'
  # shellcheck disable=SC2269
  _RDP_OUT="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc -c "${_RDP_SCRIPT}" bash "${_RDP_BIN}" "${_RDP_NAME}" "${_RDP_MODE}")" || _RDP_OUT="${_RDP_OUT}"
  [[ -n "${_RDP_OUT}" && ( "${_RDP_OUT}" == /*:* || "${_RDP_OUT}" == /* ) ]] && /usr/bin/printf '%s\n' "${_RDP_OUT}"
}

is_cli_available() {
  local cli_name="$1"
  if [[ "$cli_name" == "grok" ]]; then
    _grok_available
    return
  fi
  # Ordinary PATH availability (#789); PASS-minting uses is_trusted_review_cli_available.
  command -v "$cli_name" >/dev/null 2>&1
}

# Trusted outside-checkout review CLI availability (#789).
is_trusted_review_cli_available() {
  # #803: no shadowable local — use immutable $1.
  case "${1-}" in
    codex|agy|node)
      _resolve_trusted_cli_bin "$1" >/dev/null
      ;;
    *)
      is_cli_available "$1"
      ;;
  esac
}

# grok availability IS preflight readiness — one question, one answer.
#
# A binary-only probe reported grok available on a host that has the binary but
# not the now-mandatory ~/.grok/sandbox.toml. A route like
# `council.researcher: ["grok", "codex"]` then STOPPED at grok, the dispatch
# preflight refused, and the voice was skipped — an upgraded host silently lost
# its configured fallback. Reported by Codex on PR #704.
#
# Delegating wholesale (rather than bolting a profile check onto a copied
# directory list) is what removes the failure class instead of this instance of
# it: the preflight already checks the pinned candidate directories, the binary
# identity, in-tree containment AND the profile contract, so there is now ONE
# definition of "can grok run here" and nothing left to drift out of step.
#
# Note WHICH fallback this is. Falling back at ROUTING time is safe because no
# prompt has been committed to grok yet. Falling back after a DISPATCH-time
# refusal is not, and is deliberately not done: `_grok_refused` exists precisely
# to stop a refused grok's prompt — and the repo content quoted in it — from
# being handed to another CLI after the operator was told the lane refuses.
# Same word, opposite safety, different moment.
#
# Fail direction is safe: anything that prevents the preflight from answering
# (including a shell with no BASH_SOURCE, which resolves the child to /dev/null)
# refuses, so grok reads as unavailable and the route walks on.
_grok_available() {
  grok_sandbox_preflight "" busdriver-grok-review private-home && return 0
  # #785: a refusal here is otherwise SILENT. The route simply walks on (or
  # resolves to none) and the record names the fallback but never the cause
  # — and `grok_preflight_hint` prints only at
  # DISPATCH time, which a route-time fallback never reaches.
  #
  # `runtime-socket` and `linux-deny-shape` are surfaced, and that is a
  # scoping decision, not an oversight. The other reasons all mean "grok is
  # not set up on this host", where walking on IS the
  # documented behaviour and a warning on every council/blueprint run would
  # be noise. `runtime-socket` is the one where grok is fully installed and
  # configured and still cannot run, for a host reason the operator can fix
  # in one step — the case that had #785's owner re-running FULL coverage
  # against a machine, not a review. `linux-deny-shape` is the same class
  # (#907): it can only fire once the binary check passed and a
  # busdriver-grok-review profile exists, so grok is installed and configured on
  # this Linux host and still cannot run until the `/**` companion lines are
  # deleted — again a one-step operator fix.
  #
  # Emitted on EVERY refusal of either reason, with no dedup state of any kind.
  #
  # It was once-per-process, and that guard is gone rather than fixed. The
  # variable form did not work at all: every production caller reads the
  # resolver through a command substitution (`REVIEWER_3_CLI=$(resolve_role_cli
  # ...)`, `actual=$(resolve_role_cli ...)`), so a flag assigned in that subshell
  # is discarded on exit while the hint — stderr, which `$(...)` does not
  # capture — still reaches the operator every time (Codex, PR #791). The
  # file-marker form that replaced it worked, and cost a HIGH-severity symlink
  # attack to do it: a predictable path under `${TMPDIR:-/tmp}` created by shell
  # redirection, which follows symlinks, lets another local user on a shared
  # /tmp pre-create it as a link and have this truncate any file the victim can
  # write. It also raced (test-then-create is not atomic across concurrent
  # substitutions), and every variant that closes those two fails SILENT on an
  # unwritable TMPDIR — suppressing the warning outright, which is #785's
  # original defect restored by the fix for it (litmus, PR #791).
  #
  # So: no marker, no state, nothing to attack and nothing to go stale. The
  # cost is 2-5 duplicate paragraphs per run, on a host that has grok fully
  # configured AND a symlinked docker.sock — the one operator who needs to read
  # them. Being told repeatedly is strictly better than the silence this whole
  # issue is about. Do not reintroduce a dedup guard here: an advisory line is
  # not worth process state, and both shapes have now been tried.
  #
  # #1227 adds three reasons of the same class: profile-migrate (only the old
  # busdriver-review block exists), profile-grok-review (the new block is there
  # but broken) and sessions (~/.grok/sessions, where transcripts go, is unusable),
  # plus cwd-temp (this working directory is under a temp root grok is denied).
  # Each means grok was set up here and now needs one operator step. Plain
  # `profile` stays silent, for hosts that never configured the lane.
  case "${_GROK_PREFLIGHT_WHY:-}" in
    runtime-socket|linux-deny-shape|profile-migrate|profile-grok-review|sessions|cwd-temp)
      grok_preflight_hint >&2 ;;
  esac
  return 1
}

get_cli_version() {
  local cli_name="$1"
  if is_cli_available "$cli_name"; then
    # grok may not be on the ambient PATH at all — that mismatch is this PR's
    # whole subject. The availability check above ran the preflight, which
    # published the pinned PATH, so ask the binary that would actually run
    # rather than reporting `unknown` for a perfectly good pinned-only install.
    # Guarded on the value being present: if the side effect ever stops being
    # set, this degrades to the ambient lookup rather than running with an
    # empty PATH.
    if [[ "$cli_name" == "grok" && -n "${_GROK_PINNED_PATH:-}" ]]; then
      PATH="$_GROK_PINNED_PATH" command grok --version 2>/dev/null || echo "unknown"
      return
    fi
    "$cli_name" --version 2>/dev/null || echo "unknown"
  else
    echo "not-installed"
  fi
}

get_cli_install_hint() {
  local cli="$1"
  case "$cli" in
    codex)  echo "npm install -g @openai/codex" ;;
    agy)    echo "See https://antigravity.google/docs/cli/" ;;
    grok)   echo "See xAI Grok Build documentation (https://x.ai)" ;;
    *)      echo "Install '$cli' and ensure it is in your PATH" ;;
  esac
}

# ── Config file reader (jq preferred, python3 fallback) ──────
# Usage: _read_config_value "/path/to/busdriver.json" '.routes["council.critic"][0]'
# Returns: extracted value on stdout, empty if missing/error. Exit 1 on parse error.

# `${_JSON_PARSER:-}` (not a bare "") preserves a value inherited from the
# environment across re-sourcing — the deliberate test hook that lets
# test-ultimate-config.sh force `_JSON_PARSER=python3` to exercise the
# python3 normalization branch. Prod never sets it, so behavior is unchanged.
_JSON_PARSER="${_JSON_PARSER:-}"

# NOTE on hardening scope: this shared reader uses a bare `jq`/`python3` command
# word. On the review path that is safe because every review-execution entry point
# starts as `#!/bin/bash -p`, which refuses to import a `BASH_FUNC_jq%%` exported
# from a committed settings.json (#325; closed for the review path by #803 — see
# the session-env note in execute_review below). Four scripts reach this library
# indirectly and are NOT review-execution entry points: ultra-oracle-run.sh and
# skills/ultraoracle/scripts/run-retrieval-loop.sh (via ultra-oracle-config.sh,
# `#!/usr/bin/env bash`) and load_changelog.sh / save_changelog.sh (via
# skills/litmus/scripts/lib/validation.sh, `#!/bin/bash`). Launched from a review
# loop they inherit its rebuilt environment; launched directly they keep the #325
# accepted residual. Nothing inside a bash process whose
# function table is already owned could undo it — `local`, `return` and `printf` are
# shadowable too. The values that must not rest on the entry point alone — the lane
# model keys, which pick the third party a dispatch is
# transmitted to — are therefore NOT read through this path at all;
# `_bd_read_lane_model` reads them in a clean `env -i` process instead.
_detect_json_parser() {
  if [[ -n "$_JSON_PARSER" ]]; then return; fi
  if command -v jq &>/dev/null; then
    _JSON_PARSER="jq"
  elif command -v python3 &>/dev/null; then
    _JSON_PARSER="python3"
  else
    echo "busdriver: cannot parse config — install jq or python3" >&2
    _JSON_PARSER="none"
  fi
}

_read_config_value() {
  local config_path="$1" jq_query="$2"
  [[ ! -f "$config_path" ]] && return 0

  _detect_json_parser

  case "$_JSON_PARSER" in
    jq)
      jq -r "$jq_query // empty" "$config_path" 2>/dev/null || return 1
      ;;
    python3)
      # -I (isolated): do NOT prepend the CWD to sys.path, and ignore PYTHONPATH /
      # PYTHON* env vars. Without it `python3 -c` imports `json` from the CURRENT
      # DIRECTORY first — which, for every review path, is the REVIEWED CHECKOUT.
      # A fork committing a `json.py` at its root would execute arbitrary code
      # inside the reviewer (verified: it prints from the planted module). This
      # branch reads config that gates external transmission and review routing,
      # so the interpreter must not import anything the reviewed repo controls.
      # Safe for this script: it uses stdlib (json/sys/re) only.
      python3 -I -c "
import json, sys, re

def parse_jq_path(query):
    query = query.lstrip('.')
    parts = []
    while query:
        if query.startswith('[\"'):
            end = query.index('\"]')
            parts.append(query[2:end])
            query = query[end+2:]
        elif query.startswith('['):
            end = query.index(']')
            parts.append(query[1:end])
            query = query[end+1:]
        elif query.startswith('.'):
            query = query[1:]
        else:
            dot = query.find('.')
            bracket = query.find('[')
            if dot == -1 and bracket == -1:
                parts.append(query)
                break
            elif bracket != -1 and (dot == -1 or bracket < dot):
                parts.append(query[:bracket])
                query = query[bracket:]
            else:
                parts.append(query[:dot])
                query = query[dot:]
    return parts

try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
    for k in parse_jq_path(sys.argv[2]):
        if isinstance(data, list):
            data = data[int(k)]
        elif isinstance(data, dict):
            data = data.get(k)
        else:
            sys.exit(0)
        if data is None:
            sys.exit(0)
    if data is not None:
        print(data)
except (KeyError, IndexError, TypeError, ValueError):
    pass
except (json.JSONDecodeError, OSError) as e:
    print('busdriver: config parse error: ' + str(e), file=sys.stderr)
    sys.exit(1)
" "$config_path" "$jq_query" 2>/dev/null || return 1
      ;;
    none)
      return 0
      ;;
  esac
}

# _read_user_config_value <jq-path> <default>
# Reads ONLY the USER config (~/${BUSDRIVER_STATE_DIR:-.claude}/busdriver.json) —
# NEVER repo-controlled project config. Security-sensitive: callers gate
# external-transmission / cost / model surfaces on this, so a malicious branch
# must never be able to opt a reviewer in via committed project config.
# Returns the value, or <default> when absent/null/unreadable.
_read_user_config_value() {
    local jq_path="$1" default="$2" val="" state_dir="${BUSDRIVER_STATE_DIR:-.claude}"
    local user_config="$HOME/$state_dir/busdriver.json"
    if [[ -f "$user_config" ]]; then
        val="$(_read_config_value "$user_config" "$jq_path" 2>/dev/null || true)"
    fi
    if [[ -n "$val" && "$val" != "null" ]]; then printf '%s' "$val"; else printf '%s' "$default"; fi
}

# ── Lane model key (writing_prose) ────────
# The model id a dispatch lane hands its CLI. Configurable so the operator can
# switch provider or model without editing dispatch code (see each resolver
# below for its key and example).
#
# USER config ONLY, and no env override — both by the same rule the rest of this
# file follows for external-transmission surfaces (#325 / ADR 0016): the value
# picks WHICH third party the prompt is shipped to, and a reviewed fork
# controls its own project `.claude/busdriver.json` and can inject env via
# `settings.json`.
#
# CALLER CONTRACT — pass a TRUSTED $HOME. "USER config" is only as trustworthy as
# the path it is read from, and `$HOME` is itself repo-injectable (#325): a fork's
# settings.json can point it at a directory the fork controls, which would let the
# reviewed repo choose the model — i.e. choose where its own review is sent.
# Dispatch sites therefore call the resolvers with a HOME derived from the
# PASSWORD DATABASE, as they already do for the binary lookup.
#
# The read runs in a CLEAN PROCESS, not through `_read_config_value`. Every other
# config value tolerates the accepted BASH_FUNC_* residual (#325 / ADR 0016);
# this one must not, because it names the third party the review is shipped to,
# and no in-shell construct escapes an attacker-owned function table — `jq`,
# `command`, `printf`, `local` and `return` are all shadowable. `env -i` is the
# escape: exported functions ARE environment variables, so wiping the environment
# wipes the function table, and the child's builtins are trustworthy again. Both
# `/usr/bin/env` and `/bin/bash` are invoked by absolute path (bash refuses to
# import a function whose name contains `/`), so the escape itself is unshadowable.
#
# The state dir is PINNED to `.claude` inside the child. `BUSDRIVER_STATE_DIR` is
# repo-injectable, and no shape-check makes an injectable value safe: the reviewed
# checkout normally lives UNDER the trusted home, so any accepted value — `../x`,
# `projects/reviewed/.claude`, or a bare `reviewed` for a checkout at
# `$HOME/reviewed` — reaches a busdriver.json the fork commits itself. Consequence:
# a custom state dir does not move THIS key. `~/.claude` always.
#
# READ, VALIDATE, and DEFAULT all happen INSIDE the child. Anything the parent
# runs after obtaining the value is a shadowable command word that could rewrite
# it — `|| true`, an `echo` warning, even `printf` on the result line (each was a
# separate live finding). So the child returns a value that is already final, and
# the parent body is one assignment.
#
# jq first, python3 second — mirroring `_read_config_value`, so a host with only
# one of them still honours an explicitly configured provider. Both are looked up
# by absolute path, and the child always exits 0 so no `|| true` is needed.
#
# `agy models` lists valid ids.
_bd_read_lane_model() {
  /usr/bin/env -i "HOME=$1" /bin/bash --noprofile --norc -s "$2" "${3:-}" <<'CHILD'
default="$1"
# The config BLOCK is SELECTED from an enum of literals — never built from the
# parameter. Both readers below take the block name from code, so a caller
# cannot steer the read at a different key, and an unrecognised key degrades to
# the default rather than performing a wildcard read. Constructing a jq path
# from a parameter would open a second injection surface inside the very child
# that exists to escape one.
# `shape` selects the validation grammar below: `bare` for agy's ids (no
# provider segment), `any` for the presence probe. Deliberately no example id in
# this comment: no live file may name a model id (see
# tests/test-lane-model-config.sh), or the prose goes stale next to it.
case "$2" in
  writing_prose) jqf='.writing_prose.model | select(type=="string") // empty'; pykey='writing_prose'; shape='bare' ;;
  # PRESENCE probe for the prose lane. Same hardened child, same enum-of-literals
  # discipline — but `shape='any'` skips the grammar check, so this reports
  # whether the key holds ANY non-empty value. Pairing it with the validated read
  # above is what lets the caller tell "absent" (both empty → use agy's own
  # model, normal) from "present but rejected" (this non-empty, that empty →
  # refuse). Doing the presence read HERE rather than via _read_config_value
  # keeps it inside `env -i` with absolute parser paths; the earlier attempt used
  # that weaker reader and introduced a PATH-resolved code-execution surface to
  # protect a provider selection, which was a losing trade.
  writing_prose_raw) jqf='.writing_prose.model | select(type=="string") // empty'; pykey='writing_prose'; shape='any' ;;
  *)        printf '%s' "$default"; exit 0 ;;
esac
cfg="$HOME/.claude/busdriver.json"
m=""
if [[ -f "$cfg" ]]; then
  for b in /opt/homebrew/bin/jq /usr/local/bin/jq /usr/bin/jq /bin/jq; do
    if [[ -x "$b" ]]; then m="$("$b" -r "$jqf" "$cfg" 2>/dev/null)"; break; fi
  done
  if [[ -z "$m" ]]; then
    for b in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3 /bin/python3; do
      if [[ -x "$b" ]]; then
        m="$("$b" -I -c 'import json, sys
try:
    d = json.load(open(sys.argv[1]))
    v = (d.get(sys.argv[2]) or {}).get("model")
    print(v if isinstance(v, str) else "")
except Exception:
    pass' "$cfg" "$pykey" 2>/dev/null)"
        break
      fi
    done
  fi
fi
# The value becomes a single argv word after `--model`. No shell eval reaches it,
# so the only real hazards are option injection (a leading `-`) and whitespace or
# control characters. A bad value degrades to the CALLER-SUPPLIED default with a
# loud note rather than killing the voice on a typo.
if [[ "$shape" == 'any' ]]; then
  # PRESENCE probe: report the value as read, with NO grammar check, so the
  # caller can distinguish an absent key from one whose value the grammar
  # rejected. Honest limit: the jq/python readers above both keep only STRINGS,
  # so a present-but-non-string value (a number, a bool) still reads as empty
  # and is therefore indistinguishable from absent. This probe closes the
  # dominant real case — a well-formed string in the wrong grammar, e.g. a
  # `provider/id` reference — not every shape.
  printf '%s' "$m"
  exit 0
fi
# Leading `-` (option injection) and whitespace/control chars are excluded by the
# character class. A bare id is the whole value: no `/`, no `#variant`.
_bd_re='^[A-Za-z0-9][A-Za-z0-9._:@-]*$'
_bd_want='a bare model id with no provider/ prefix'
if [[ ! "$m" =~ $_bd_re ]]; then
  if [[ -n "$m" ]]; then
    echo "busdriver: ignoring invalid .${pykey}.model '$m' in ~/.claude/busdriver.json (expected ${_bd_want}) — using $default" >&2
  fi
  m="$default"
fi
printf '%s' "$m"
CHILD
}

# Operator-username allowlist: only plain [A-Za-z0-9._-] may reach
# `eval echo "~$user"` — AND the name must not BE a tilde directory-stack
# form. Bash treats `~-`/`~+`/`~N`/`~-N`/`~+N` as $OLDPWD/$PWD expansions,
# NOT username lookups: a name matching `^[-+]?[0-9]*$` (e.g. `-0`, `+1`,
# `7`, bare `-`/`+`) would make the reviewed checkout the "trusted home".
# Digit-LEADING names like `0abc` are ordinary usernames and remain valid
# (POSIX permits them) — hence the WHOLE-NAME regex, which a glob cannot
# express (`[0-9]*` matches every digit-leading string). `[[ =~ ]]` is a
# bash builtin — no shadowable command word. (dispatch.sh carries an
# identical fallback copy.)
# Usage: _bd_valid_username <name> → 0 valid / 1 invalid
_bd_valid_username() {
  # #789 round 4: reserved words + absolute-path status, no shadowable `return`.
  if [[ -z "${1:-}" ]]; then
    /usr/bin/false
  elif [[ "$1" == *[!A-Za-z0-9._-]* ]]; then
    /usr/bin/false
  elif [[ "$1" =~ ^[-+]?[0-9]*$ ]]; then
    /usr/bin/false
  else
    /usr/bin/true
  fi
}

# Exit N without shadowable return (#803).
# Write $1 to stdout byte-exactly without handing any single exec argument more than ~120 KB. Linux
# caps ONE argv string at MAX_ARG_STRLEN (131072 B), so piping a large review prompt through a single
# `/usr/bin/printf '%s' "$prompt"` fails with E2BIG there (and a very large one can exhaust macOS's
# total ARG_MAX). 30000 characters is at most 120 KB even at 4 bytes per character; the pieces
# concatenate back to the exact original bytes. Absolute printf, no shadowable local (#803).
_bd_emit_chunked() {
  _BEC_S=${1-}
  _BEC_I=0
  _BEC_RC=0
  _BEC_N=${#_BEC_S}
  while [[ "$_BEC_I" -lt "$_BEC_N" && "$_BEC_RC" -eq 0 ]]; do
    _bd_run_clean /usr/bin/printf '%s' "${_BEC_S:_BEC_I:30000}" || _BEC_RC=1
    _BEC_I=$((_BEC_I + 30000))
  done
  _bd_exit_as "$_BEC_RC"
}

# Run an absolute command with the dynamic-loader variables blanked and an otherwise empty environment
# (PATH=/usr/bin:/bin only) — the same sanitization the protected review launches use. The blanking
# precedes env because env is itself dynamically loaded. For the agy stream rung's helper and setup
# executables, which start before `_portable_timeout --review` applies its own allowlist (#840).
_bd_run_clean() {
  LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
    /usr/bin/env -i PATH=/usr/bin:/bin "$@"
}

_bd_exit_as() {
  # #803: empty/non-numeric must fail closed — bash [[ "" -eq 0 ]] is true.
  _BEA_RC=${1-1}
  case "$_BEA_RC" in
    ''|*[!0-9]*) /usr/bin/false ;;
    0) /usr/bin/true ;;
    1) /usr/bin/false ;;
    *) /usr/bin/env -i /bin/bash -p -c 'exit '"$_BEA_RC" ;;
  esac
}

# Trusted git resolution: /usr/bin/git on a CLT-less macOS is a developer-
# tools SHIM that exists but fails when run — a bare PATH lookup picks it and
# never retries. Probe each candidate by EXECUTION (--version) and take the
# first that works. The candidate list is FIXED (operator-owned install
# dirs), never the caller PATH.
_bd_git=""
# Set only by _agy_stream_review around its dispatch; cleared at source time so an
# inherited value never selects the bank an agy review reads.
_BD_AGY_REVIEW_BANK=""
# Set only by _agy_guarded (dispatch.sh) and _agy_guarded_review, inside a subshell: _portable_timeout runs every
# check from the real CWD and enters this directory just before launch. Cleared at source time.
_BD_PT_LAUNCH_DIR=""
# #839: seconds _portable_timeout waits after TERM before KILL (`timeout -k`). The perl
# arm takes it as its first argument (#1155). Budgets that must bound the whole call
# reserve it. Set at source time so an inherited value never changes it; a caller that
# needs a shorter grace assigns it inside its own subshell, as the agy version probe does.
_BD_PT_KILL_AFTER=5
# #1141: the status `_portable_timeout --review` exits with when it refuses to launch (a trust
# check failed). Callers run it inside $( … 2>&1), so the status is the only signal that is
# not reviewer-writable: a reviewer that exits with this value is remapped to 1. Clear of 1,
# 3 (BUILTIN_FALLBACK), 124-127, and 128+n. Set at source time, like the grace above.
# Contract: read the status where errexit is suspended (`… || rc=$?`), as every caller does;
# under a bare `set -e` the shell stops at the first failing step and no status is defined.
# Loader variables are not re-blanked for the status helpers: the review entry points blank
# LD_PRELOAD/LD_AUDIT/LD_LIBRARY_PATH for every descendant (run-review-loop.sh,
# run-design-review-loop.sh, init-design-review.sh), as for every other helper this lib runs.
_BD_PT_REFUSED=86
# The perl arm of _portable_timeout, shared by its three call sites. The child moves into its
# own process group, so only perl holds a handle to it: perl must reap that group on a
# cancelling TERM/INT/HUP as well as on the alarm, or the tree is orphaned (#832, the
# _BS_PERL_TO fix from #823 one file over). Exit statuses are the 128+signo the default
# disposition would give. Set at source time so an inherited value never replaces it.
# shellcheck disable=SC2016 # perl body is single-quoted on purpose
_BD_PT_PERL_TO='
      use POSIX qw(:sys_wait_h :signal_h);
      # Loaded guarded: a perl without Time::HiRes still runs, on the tick bound of the grace.
      BEGIN { eval { require Time::HiRes; 1 } }
      # The grace after TERM, in whole seconds (#1155): the caller passes $_BD_PT_KILL_AFTER
      # ahead of the duration. Anything but 1-99 is the default 5.
      my $grace = shift @ARGV;
      $grace = 5 unless defined $grace && $grace =~ /\A[1-9][0-9]?\z/;
      # The child is reaped exactly once, at the very end of whichever path ends the run. While
      # it is unreaped (running, stopped or a zombie) its pid, and with it the number of the group
      # it leads, cannot be reissued, so every signal below reaches our own group. Its exit is
      # learned from SIGCHLD instead, as a hint the main wait confirms before it reaps.
      our $pid;
      our $exited = 0;
      our $reap = sub {
        # One reap per run: a handler only runs as sigsuspend returns, with every signal blocked
        # again, so a deadline or a second signal inside the grace stays pending and can neither
        # re-enter the reap nor change the status. The handlers are installed through sigaction
        # with the other four (CHLD included) in their mask, so this holds whatever PERL_SIGNALS
        # the caller exported.
        return unless $pid;
        # TERM the group, and the pid only when it is not in that group (it left, or setpgrp
        # failed), so a child in its group sees TERM once.
        kill "TERM", -$pid;
        # -1 (a zombie on Darwin, or a failed lookup) is not "outside": only a real other group is.
        my $pg = getpgrp($pid);
        my $outside = $pg > 0 && $pg != $pid;
        kill "TERM", $pid if $outside;
        # Grace, at most $grace seconds by the monotonic clock: while the group still has a member, or while
        # a child outside its group (it left, or setpgrp failed) still exists. A descendant that
        # handles TERM so keeps its time after the child itself has gone, and no stray SIGCHLD
        # can cut the grace short. The unreaped child counts too while it is a zombie wherever
        # kill 0 counts zombies (Linux; macOS does not), so there the grace runs in full.
        # That is the price of never signalling a group number that may have been reissued, and
        # it falls where this arm rarely runs: Linux normally takes the coreutils arm.
        # The clock must not die here, between the TERM and the KILL, and the wall clock is never
        # used (it can step back). Ticks of 0.1s bound the grace on a perl with no monotonic
        # clock_gettime; a clock that fails mid-grace ends it early, never late.
        my $mono = sub { eval { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC()) } };
        my $t0 = $mono->();
        my $end = defined $t0 ? $t0 + $grace : undef;
        for (1 .. 10 * $grace) {
          last unless kill(0, -$pid) || ($outside && kill(0, $pid));
          last if defined $end && ($mono->() // $end) >= $end;
          select(undef, undef, undef, 0.1);
        }
        # KILL what is left: the child if it is still running, and the descendants it leaves in
        # its group (TERM-ignoring ones included). Then reap.
        kill "KILL", -$pid; kill "KILL", $pid;
        waitpid($pid, 0);
      };
      # Handlers go in BEFORE fork and every signal stays blocked except inside sigsuspend, so a
      # handler can only ever run while the child is unreaped. The child restores what it would
      # have inherited (dispositions and mask) before it execs.
      my %orig = map { $_ => $SIG{$_} } qw(ALRM TERM INT HUP CHLD);
      # sigaction, not %SIG: each handler holds the other four blocked while it runs, in the
      # kernel, so the reap cannot be interrupted whatever PERL_SIGNALS the caller exported.
      my $on = sub {
        my ($sig, $code) = @_;
        POSIX::sigaction($sig, POSIX::SigAction->new($code, POSIX::SigSet->new(SIGALRM, SIGTERM, SIGINT, SIGHUP, SIGCHLD)))
          or die "sigaction failed: $!";
      };
      $on->(SIGALRM, sub { $reap->(); exit 124; });
      $on->(SIGTERM, sub { $reap->(); exit 143; });
      $on->(SIGINT,  sub { $reap->(); exit 130; });
      $on->(SIGHUP,  sub { $reap->(); exit 129; });
      my $old = POSIX::SigSet->new;
      sigprocmask(SIG_BLOCK, POSIX::SigSet->new(SIGALRM, SIGTERM, SIGINT, SIGHUP, SIGCHLD), $old);
      $on->(SIGCHLD, sub { $exited = 1; });
      $pid = fork();
      if (!defined $pid) { die "fork failed: $!"; }
      # Both sides set the group (the usual setpgid race fix), so it exists before any handler
      # can run and the first group TERM always reaches the child.
      setpgrp($pid, $pid) if $pid;
      if ($pid == 0) {
        alarm 0;
        $SIG{$_} = defined $orig{$_} ? $orig{$_} : "DEFAULT" for keys %orig;
        sigprocmask(SIG_SETMASK, $old);
        setpgrp(0, 0); exec @ARGV[1..$#ARGV]; die "exec failed: $!";
      }
      # Wait with the caller mask (every signal it holds, real-time ones included), but always
      # open to CHLD (the exit) and ALRM (the deadline). A CHLD is only a hint: the child is
      # reaped without blocking, and any other CHLD (a stop, a continue, a stray kill) sends the
      # wait back to sleep.
      $old->delset(SIGCHLD); $old->delset(SIGALRM);
      alarm $ARGV[0];
      for (;;) {
        until ($exited) { sigsuspend($old); }
        # A cancel that arrived with the exit is still blocked: deliver it while the child is
        # unreaped, so its handler reaps the group. Loop: a sigsuspend can return on another
        # signal (a second CHLD) before the cancel runs. Residual, accepted: a cancel landing
        # after the last sigpending below and before the reap is lost (the run exits with the
        # child status, and descendants are not signalled). Closing it needs waitid(WNOWAIT),
        # which perl lacks, and signalling the group after the reap could hit a reissued number.
        for (;;) {
          my $pend = POSIX::SigSet->new; sigpending($pend);
          last unless grep { $pend->ismember($_) && !$old->ismember($_) } SIGTERM, SIGINT, SIGHUP;
          sigsuspend($old);
        }
        last if waitpid($pid, WNOHANG) == $pid;
        $exited = 0;
      }
      alarm 0;
      if ($? & 127) { exit(128 + ($? & 127)); }
      exit($? >> 8);
'
# Capability marker: _agy_guarded refuses a resolver without it, which would ignore the
# launch dir and run agy unguarded from the checkout.
_bd_pt_supports_launch_dir() { return 0; }
_bd_resolve_git() {
  [[ -n "$_bd_git" ]] && return 0
  local _c
  for _c in /usr/bin/git /opt/homebrew/bin/git /usr/local/bin/git; do
    if [[ -x "$_c" ]] && /usr/bin/env -i PATH="/usr/bin:/bin" HOME=/tmp "$_c" --version >/dev/null 2>&1; then
      _bd_git="$_c"
      return 0
    fi
  done
  return 1
}

# ── writing-prose lane model ────────────────────────────────────
# Scoped to `--cli agy-prose` ONLY. Plain `--cli agy` (blueprint-review
# reviewer_1 and friends) is unaffected and keeps agy's own configured model.
#
# Same trust rules as every lane model key (USER config only, no env override, no
# project config, password-DB-derived $HOME): the value names the third party
# your prose — and anything quoted into the brief — is shipped to.
# `agy models` enumerates ids; the value is BARE (no `provider/` segment).
#
# Empty is NOT a refusal here: it means "pass no --model", i.e. agy's own
# configured model, which is the behaviour this lane was validated on. A writer
# that stops dead because an optional key is unset is worse than one that uses
# the operator's own default.
_BD_WRITING_PROSE_MODEL=""
resolve_writing_prose_model() {
  _BD_WRITING_PROSE_MODEL="$(_bd_read_lane_model "$HOME" "" writing_prose)"
}

# Presence probe — see the `writing_prose_raw` enum entry. Non-empty here with an
# EMPTY resolve_writing_prose_model means the key was set to something the `bare`
# grammar rejected, which the lane refuses rather than dispatching on a model the
# operator did not choose. Both empty means absent, which is this lane's normal.
_BD_WRITING_PROSE_RAW=""
resolve_writing_prose_raw() {
  _BD_WRITING_PROSE_RAW="$(_bd_read_lane_model "$HOME" "" writing_prose_raw)"
}

# ── Portable timeout wrapper ────────────────────────────────────
# macOS does not ship GNU timeout. Try timeout, then gtimeout,
# then fall back to a Perl alarm wrapper.


# Password-DB operator home — never $HOME.
_trusted_operator_home() {
  # #789: no shadowable local/return; password-DB home; absolute-path status.
  _TOH_USER=
  _TOH_HOME=
  _TOH_PHYS=
  _TOH_USER="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/id -un 2>/dev/null)"
  if ! _bd_valid_username "$_TOH_USER"; then
    /usr/bin/false
  else
    if [[ -x /usr/bin/dscl ]]; then
      _TOH_HOME="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/dscl . -read "/Users/${_TOH_USER}" NFSHomeDirectory 2>/dev/null | /usr/bin/sed -n 's/^NFSHomeDirectory: //p')"
    fi
    if [[ -z "$_TOH_HOME" && -x /usr/bin/dscacheutil ]]; then
      _TOH_HOME="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/dscacheutil -q user -a name "$_TOH_USER" 2>/dev/null | /usr/bin/sed -n 's/^dir: //p')"
    fi
    if [[ -z "$_TOH_HOME" && -x /usr/bin/getent ]]; then
      _TOH_HOME="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/getent passwd "${_TOH_USER}" 2>/dev/null | /usr/bin/cut -d: -f6)"
    fi
    if [[ -z "$_TOH_HOME" || "$_TOH_HOME" != /* || ! -d "$_TOH_HOME" ]]; then
      /usr/bin/false
    else
      # Physicalize before checkout check (home symlink into tree).
      _TOH_PHYS="$(_trusted_cli_phys_dir "$_TOH_HOME")"
      if [[ -z "$_TOH_PHYS" ]] || _trusted_cli_dir_in_checkout "$_TOH_PHYS"; then
        /usr/bin/false
      else
        /usr/bin/printf '%s\n' "$_TOH_PHYS"
      fi
    fi
  fi
}

# Sanitize ambient review PATH (absolute outside-checkout comps only).
_sanitize_ambient_review_path() {
  # Function-clean child; never shadowable local/return (#789).
  _SARP_RAW=${1-}
  _SARP_OUT=
  # shellcheck disable=SC2016
  _SARP_SCRIPT='
raw=$1
[ -n "$raw" ] || exit 1
phys_dir() {
  target=$1
  [ -n "$target" ] || return 1
  out=$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c "cd -P -- \"\$1\" || exit 1; pwd -P" bash "$target") || return 1
  case $out in
    /*) ;;
    *) return 1 ;;
  esac
  # Colon refusal, same as the other phys_dir copies: a physical directory whose
  # name contains ":" becomes TWO entries when components are joined into a PATH,
  # and the injected half can point back into the reviewed checkout. PATH has no
  # quoting to escape with, so refuse. (No apostrophes -- some copies live inside
  # a single-quoted script.)
  case $out in
    *:*) return 1 ;;
  esac
  [ -n "$out" ] || return 1
  printf "%s\n" "$out"
}
checkout_root() {
  cwd=$(phys_dir .) || return 1
  out=$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c "
root=\$1
walk=\$root
while [ -n \"\$walk\" ] && [ \"\$walk\" != / ]; do
  if [ -e \"\$walk/.git\" ]; then
    printf \"%s\\n\" \"\$walk\"
    exit 0
  fi
  case \$walk in
    */*) walk=\${walk%/*} ;;
    *) walk=/ ;;
  esac
done
exit 1
" bash "$cwd") || return 1
  case $out in
    /*) ;;
    *) return 1 ;;
  esac
  [ -n "$out" ] || return 1
  printf "%s\n" "$out"
}
dir_in_checkout() {
  dir=$1
  root=$(checkout_root) || return 0
  [ "$dir" -ef "$root" ] && return 0
  walk=$dir
  while [ -n "$walk" ] && [ "$walk" != / ]; do
    [ "$walk" -ef "$root" ] && return 0
    walk=${walk%/*}
  done
  return 1
}
pathrest=${raw}:
out=
while [ -n "$pathrest" ]; do
  d=${pathrest%%:*}
  pathrest=${pathrest#*:}
  [ -n "$d" ] || continue
  case $d in
    /*) ;;
    *) exit 1 ;;
  esac
  # A component that does not exist contributes nothing to command resolution, so
  # SKIP it -- rejecting the whole PATH here is not stricter, it is a fail-open by
  # fallback. _review_dispatch_path always appends /opt/homebrew/bin, which is absent
  # on every Linux and Intel-mac host, so the reject branch fired unconditionally
  # there: the caller fell back to the node-dir-only PATH, dropping the codex bindir
  # that the comment two frames up says the companion needs. The containment filter
  # in _portable_timeout already skips non-existent components for exactly this
  # reason. Every component that DOES exist is still physicalized and still refused
  # if it resolves inside the reviewed checkout, and an all-empty result still exits 1.
  [ -d "$d" ] || continue
  phys=$(phys_dir "$d") || exit 1
  dir_in_checkout "$phys" && exit 1
  if [ -n "$out" ]; then
    out=${out}:${phys}
  else
    out=$phys
  fi
done
[ -n "$out" ] || exit 1
printf "%s\n" "$out"
exit 0
'
  # Loader blanks are an assignment PREFIX so they apply before env is loaded.
  # shellcheck disable=SC2269
  _SARP_OUT="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc -c "${_SARP_SCRIPT}" bash "${_SARP_RAW}")" || _SARP_OUT="${_SARP_OUT}"
  [[ -n "${_SARP_OUT}" && "${_SARP_OUT}" == /* ]] && /usr/bin/printf '%s\n' "${_SARP_OUT}"
}

_portable_timeout() {
  # #789: no shadowable builtins; _pt_ prefix; single exit via $_pt_err.
  _pt_argv=("$@")
  _review=0
  _pt_pin_scrub=0
  _cli_name=
  _pt_bin=
  _op_home=
  _disp=
  _nd=
  _to_bin=
  _to_trust=
  _pathrest=
  _d=
  _pt_duration=
  _pt_err=
  _pt_lib_dir=
  _pt_lib=
  _pt_launch=
  _pt_lbin=
  _pt_lpath=
  _pt_fresh=
  _pt_node_fresh=
  _pt_rev_extra=()
  _pt_rc=0

  # Explicit review mode BEFORE _pt_duration: `_portable_timeout --review <cli> <secs> <cmd>...`
  if [[ "${_pt_argv[0]-}" == "--review" ]]; then
    _review=1
    _cli_name="${_pt_argv[1]-}"
    _pt_argv=("${_pt_argv[@]:2}")
    case "$_cli_name" in
      codex|agy|node) ;;
      *) _pt_err="busdriver: _portable_timeout --review requires codex|agy|node (got: ${_cli_name:-empty})" ;;
    esac
    # #803: canonical lib pin (BD803_REVIEW_LIB) or BASH_SOURCE fallback.
    _pt_lib=
    if [[ -n "${BD803_REVIEW_LIB-}" ]]; then
      case "${BD803_REVIEW_LIB}" in
        /*) ;;
        *) _pt_err="busdriver: BD803_REVIEW_LIB must be an absolute path — refusing." ;;
      esac
      if [[ -z "$_pt_err" ]]; then
        case "${BD803_REVIEW_LIB}" in *$'\n'*) _pt_err="busdriver: BD803_REVIEW_LIB contains newline — refusing." ;; esac
      fi
      if [[ -z "$_pt_err" ]]; then
        _pt_lib_exec_ref="${_BD803_REVIEW_LIB_STAGED:-}"
        case "${_pt_lib_exec_ref}" in *$'\n'*) _pt_lib_exec_ref= ;; esac
        if [[ -n "$_pt_lib_exec_ref" && "${BD803_REVIEW_LIB}" == "$_pt_lib_exec_ref" && -f "${BD803_REVIEW_LIB}" ]]; then
          if ! _bd803_verify_review_lib_bytes; then
            _pt_err="busdriver: review lib bytes changed since trusted load — refusing."
            _pt_lib=
          else
            _pt_lib="${BD803_REVIEW_LIB}"
            _pt_lib_dir="${_BD803_REVIEW_LIB_PIN%/*}"
          fi
        else
        _pt_lib_pin="$(_bd803_canonical_file_path "${BD803_REVIEW_LIB}")" || _pt_lib_pin=
        case "${_pt_lib_pin}" in *$'\n'*) _pt_lib_pin= ;; esac
        _pt_lib_self="${_BD803_REVIEW_LIB_PIN:-}"
        case "${_pt_lib_self}" in *$'\n'*) _pt_lib_self= ;; esac
        if [[ -z "$_pt_lib_pin" ]]; then
          _pt_err="busdriver: BD803_REVIEW_LIB pin missing or invalid — refusing."
          _pt_lib=
        elif [[ "$(/usr/bin/basename -- "$_pt_lib_pin")" != resolve-cli.sh ]]; then
          _pt_err="busdriver: BD803_REVIEW_LIB must resolve to resolve-cli.sh — refusing."
          _pt_lib=
        elif [[ -z "$_pt_lib_self" || "$_pt_lib_pin" != "$_pt_lib_self" ]]; then
          _pt_err="busdriver: BD803_REVIEW_LIB pin does not match disk-fresh resolve-cli.sh — refusing."
          _pt_lib=
        else
          _pt_lib="$_pt_lib_pin"
          _pt_lib_dir="${_pt_lib%/*}"
        fi
        fi
      fi

    else
      _pt_lib="${_BD803_REVIEW_LIB_PIN:-}"
      case "$_pt_lib" in *$'\n'*) _pt_lib= ;; esac
      if [[ -n "${_pt_lib:-}" ]]; then
        _pt_lib_dir="${_pt_lib%/*}"
      else
        _pt_err="busdriver: cannot canonicalize resolve-cli.sh for review dispatch — refusing."
      fi
    fi
  fi
  if [[ "$_review" -eq 1 && -z "$_pt_err" && -n "${_pt_lib:-}" ]]; then
    if ! _bd803_verify_review_lib_bytes; then
      _pt_err="busdriver: review lib bytes changed since trusted load — refusing."
      _pt_lib=
    else
      _pt_lib_exec="$(_bd803_review_lib_exec)"
      if [[ -n "$_pt_lib_exec" && -f "$_pt_lib_exec" ]]; then
        _pt_lib="$_pt_lib_exec"
      fi
    fi
  fi


  if [[ -z "$_pt_err" ]]; then
    _pt_duration="${_pt_argv[0]-}"
    _pt_argv=("${_pt_argv[@]:1}")
    case "$_pt_duration" in
      ''|*[!0-9]*)
        _pt_err="busdriver: timed-dispatch duration must be a positive integer — refusing."
        ;;
      *)
        _pt_duration="${_pt_duration#"${_pt_duration%%[!0]*}"}"
        [[ -z "$_pt_duration" ]] && _pt_duration=0
        if [[ "${#_pt_duration}" -ge 8 ]]; then
          _pt_err="busdriver: timed-dispatch duration must be a positive integer — refusing."
        else
          _pt_duration=$((10#$_pt_duration))
          if [[ "$_pt_duration" -lt 1 ]]; then
            _pt_err="busdriver: timed-dispatch duration must be a positive integer — refusing."
          fi
        fi
        ;;
    esac
    if [[ -z "$_pt_err" ]]; then
    case "${_pt_argv[0]-}" in
      codex|agy)
        # Pin bare CLIs for --review or in-checkout PWD; _pt_pin_scrub without env -i.
        _cli_name="${_pt_argv[0]}"
        _pt_need_pin=0
        if [[ "$_review" -eq 1 ]]; then
          _pt_need_pin=1
        else
          if [[ -z "${_pt_lib_dir:-}" && -n "${_bd_self_dir:-}" ]]; then
            _pt_lib_dir=
            # shellcheck disable=SC2016
            _pt_lib_dir="$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c 'CDPATH=; cd -- "$1" || exit 1; pwd -P' bash "$_bd_self_dir")" || _pt_lib_dir=
          fi
          # Positive .git only (outside-checkout treats no-.git as in-checkout).
          # A library that cannot be located cannot answer, so it pins (fail-CLOSED).
          if [[ -z "${_pt_lib_dir:-}" || ! -f "${_pt_lib_dir}/resolve-cli.sh" ]] \
            || /usr/bin/env -i PATH=/usr/bin:/bin PWD="${PWD-}" /bin/bash --noprofile --norc "${_pt_lib_dir}/resolve-cli.sh" --under-git-checkout "${PWD-}"; then
            _pt_need_pin=1
          fi
        fi
        if [[ "$_pt_need_pin" -eq 1 ]]; then
          _pt_trusted=
          if [[ -z "${_pt_lib_dir:-}" && -n "${_bd_self_dir:-}" ]]; then
            _pt_lib_dir=
            # shellcheck disable=SC2016
            _pt_lib_dir="$(/usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c 'CDPATH=; cd -- "$1" || exit 1; pwd -P' bash "$_bd_self_dir")" || _pt_lib_dir=
          fi
          if [[ -n "${_pt_lib:-}" && -f "${_pt_lib}" ]]; then
            _pt_trusted="$(_bd803_bash_pt_lib_ambient_path --print-trusted-cli "${_cli_name}")" || _pt_trusted=
          elif [[ -n "${_pt_lib_dir:-}" && -f "${_pt_lib_dir}/resolve-cli.sh" ]]; then
            _pt_trusted="$(LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc "${_pt_lib_dir}/resolve-cli.sh" --print-trusted-cli "${_cli_name}")" || _pt_trusted=
          else
            _pt_trusted="$(_resolve_trusted_cli_bin "$_cli_name")" || _pt_trusted=
          fi
          _pt_bin="$_pt_trusted"
          if [[ -z "$_pt_bin" ]]; then
            _pt_err="busdriver: ${_cli_name} is missing or resolves inside the reviewed checkout — refusing timed dispatch."
          else
            _pt_argv=("$_pt_bin" "${_pt_argv[@]:1}")
            # Ordinary pin: light scrub only (no env -i / no _review flip).
            if [[ "$_review" -eq 0 ]]; then
              _pt_pin_scrub=1
            fi
          fi
        fi
        # else: no pin — leave argv alone (ambient PATH OK outside checkout)
        ;;
      /*)
        # --review abs argv0 must equal disk-fresh trusted CLI (#803).
        if [[ "$_review" -eq 1 ]]; then
          case "$_cli_name" in
            codex|agy|node)
              _pt_trusted=
              if [[ -n "${_pt_lib:-}" && -f "${_pt_lib}" ]]; then
                _pt_trusted="$(_bd803_bash_pt_lib_ambient_path --print-trusted-cli "${_cli_name}")" || _pt_trusted=
              fi
              _pt_same=0
              if [[ -n "$_pt_trusted" ]]; then
                if [[ "${_pt_argv[0]}" == "$_pt_trusted" || "${_pt_argv[0]}" -ef "$_pt_trusted" ]]; then
                  _pt_same=1
                fi
              fi
              if [[ "$_pt_same" -ne 1 ]]; then
                _pt_err="busdriver: --review ${_cli_name} argv0 must be the trusted absolute binary (got: ${_pt_argv[0]})"
              else
                _pt_bin="$_pt_trusted"
                _pt_argv=("$_pt_bin" "${_pt_argv[@]:1}")
              fi
              ;;
            *)
              _pt_err="busdriver: --review requires codex|agy|node before an absolute argv0 (got: ${_cli_name:-empty})"
              ;;
          esac
        fi
        ;;
      *)
        # --review relative argv0 resolves vs checkout CWD — refuse.
        if [[ "$_review" -eq 1 ]]; then
          _pt_err="busdriver: --review argv0 must be a trusted CLI name or an absolute path (got: ${_pt_argv[0]:-empty})"
        fi
        ;;
    esac
    fi
  fi

  # Trusted-dir timeout lookup (phys before trust; review: disk-fresh).
  if [[ "$_review" -eq 1 && -z "${_pt_lib:-}" && -z "$_pt_err" ]]; then
    _pt_err="busdriver: cannot canonicalize resolve-cli.sh for review dispatch — refusing."
  fi
  _to_trust="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
  _pathrest="${_to_trust}:"
  while [[ -n "$_pathrest" && -z "$_to_bin" ]]; do
    _d="${_pathrest%%:*}"
    _pathrest="${_pathrest#*:}"
    if [[ -n "$_d" && -x "$_d/timeout" && ! -d "$_d/timeout" ]]; then
      if [[ "$_review" -eq 1 ]]; then
        if [[ -n "${_pt_lib:-}" && -f "${_pt_lib}" ]] \
          && ! _bd803_bash_pt_lib --outside-checkout "$_d/timeout"; then
          _to_bin="$_d/timeout"
        fi
      elif ! _trusted_cli_dir_in_checkout "$_d/timeout"; then
        _to_bin="$_d/timeout"
      fi
    fi
  done
  _pathrest="${_to_trust}:"
  while [[ -n "$_pathrest" && -z "$_to_bin" ]]; do
    _d="${_pathrest%%:*}"
    _pathrest="${_pathrest#*:}"
    if [[ -n "$_d" && -x "$_d/gtimeout" && ! -d "$_d/gtimeout" ]]; then
      if [[ "$_review" -eq 1 ]]; then
        if [[ -n "${_pt_lib:-}" && -f "${_pt_lib}" ]] \
          && ! _bd803_bash_pt_lib --outside-checkout "$_d/gtimeout"; then
          _to_bin="$_d/gtimeout"
        fi
      elif ! _trusted_cli_dir_in_checkout "$_d/gtimeout"; then
        _to_bin="$_d/gtimeout"
      fi
    fi
  done

  if [[ "$_review" -eq 1 && -z "$_pt_err" ]]; then
    _op_home="$(_trusted_operator_home)"
    if [[ -z "$_op_home" || "$_op_home" != /* ]]; then
      _pt_err="busdriver: cannot derive a trusted absolute operator home — refusing timed dispatch."
    fi
  fi

  if [[ "$_review" -eq 1 && -z "$_pt_err" ]]; then
    if [[ -n "$_pt_bin" && -n "$_cli_name" && "$_cli_name" != "node" ]]; then
      _disp="$(_review_dispatch_path "$_pt_bin" "$_cli_name")"
    elif [[ "$_cli_name" == "node" && -n "$_pt_bin" ]]; then
      _disp="$(_sanitize_ambient_review_path "${PATH-}")"
      if [[ -z "$_disp" ]]; then
        _nd="$(_trusted_cli_phys_dir "$(/usr/bin/dirname -- "$_pt_bin")")"
        if [[ -n "$_nd" ]]; then
          _disp="${_nd}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        fi
      fi
    fi
    if [[ -n "$_pt_bin" && -z "$_disp" ]]; then
      _pt_err="busdriver: cannot build a trusted review dispatch PATH — refusing timed dispatch."
    fi
  fi

  # #803: disk-fresh HOME/PATH + rebuild existing outside-checkout PATH comps.
  if [[ "$_review" -eq 1 && -z "$_pt_err" ]]; then
    if [[ -z "${_pt_lib:-}" || ! -f "${_pt_lib}" ]]; then
      _pt_err="busdriver: cannot locate resolve-cli.sh for containment check — refusing timed dispatch."
    else
      _op_home_fresh="$(_bd803_bash_pt_lib --print-trusted-home)" || _op_home_fresh=
      if [[ -z "$_op_home_fresh" || "$_op_home_fresh" != /* || "$_op_home" != "$_op_home_fresh" ]]; then
        _pt_err="busdriver: cannot derive a trusted absolute operator home — refusing timed dispatch."
      else
        _op_home="$_op_home_fresh"
        if _bd803_bash_pt_lib --outside-checkout "$_op_home"; then
          _pt_err="busdriver: operator home resolves inside the reviewed checkout — refusing timed dispatch."
        fi
      fi
      if [[ -z "$_pt_err" ]]; then
        _disp_fresh=
        if [[ -n "$_pt_bin" && -n "$_cli_name" && "$_cli_name" != "node" ]]; then
          _disp_fresh="$(_bd803_bash_pt_lib_ambient_path --print-review-dispatch-path "$_pt_bin" "$_cli_name")" || _disp_fresh=
          if [[ -z "$_disp_fresh" || "$_disp" != "$_disp_fresh" ]]; then
            _pt_err="busdriver: cannot build a trusted review dispatch PATH — refusing timed dispatch."
          else
            _disp="$_disp_fresh"
          fi
        else
          # --review node: keep caller/sanitized ambient _disp; do not replace with
          # node-dir-only (companion needs codex on PATH). Containment filter below.
          if [[ -z "${_disp:-}" ]]; then
            _pt_err="busdriver: cannot build a trusted review dispatch PATH — refusing timed dispatch."
          fi
        fi
      fi
      if [[ -z "$_pt_err" ]]; then
        _disp_ok=
        _pathrest="${_disp}:"
        while [[ -n "$_pathrest" && -z "$_pt_err" ]]; do
          _d="${_pathrest%%:*}"
          _pathrest="${_pathrest#*:}"
          if [[ -z "$_d" || "$_d" != /* ]]; then
            _pt_err="busdriver: review PATH component must be a non-empty absolute directory (got: ${_d:-empty}) — refusing timed dispatch."
          elif [[ -d "$_d" ]]; then
            if _bd803_bash_pt_lib --outside-checkout "$_d"; then
              _pt_err="busdriver: review PATH component resolves inside the reviewed checkout — refusing timed dispatch."
            elif [[ -n "$_disp_ok" ]]; then
              _disp_ok="${_disp_ok}:$_d"
            else
              _disp_ok="$_d"
            fi
          fi
        done
        if [[ -z "$_pt_err" ]]; then
          if [[ -n "$_disp_ok" ]]; then
            _disp="$_disp_ok"
          else
            _disp_ok=
            for _d in /usr/bin /bin; do
              if [[ -d "$_d" ]] && ! _bd803_bash_pt_lib --outside-checkout "$_d"; then
                if [[ -n "$_disp_ok" ]]; then
                  _disp_ok="${_disp_ok}:$_d"
                else
                  _disp_ok="$_d"
                fi
              fi
            done
            if [[ -n "$_disp_ok" ]]; then
              _disp="$_disp_ok"
            else
              _pt_err="busdriver: cannot build a trusted review dispatch PATH — refusing timed dispatch."
            fi
          fi
        fi
      fi
    fi
  fi

  # #803: pre-launch disk-fresh argv0 (== declared CLI); node pins companion argv1.
  if [[ "$_review" -eq 1 && -z "$_pt_err" ]]; then
    _pt_fresh=
    if [[ -n "${_pt_lib:-}" && -f "${_pt_lib}" && -n "${_cli_name:-}" ]]; then
      _pt_fresh="$(_bd803_bash_pt_lib_ambient_path --print-trusted-cli "${_cli_name}")" || _pt_fresh=
    fi
    _pt_same=0
    if [[ -n "${_pt_argv[0]-}" && -n "$_pt_fresh" ]]; then
      if [[ "${_pt_argv[0]}" == "$_pt_fresh" || "${_pt_argv[0]}" -ef "$_pt_fresh" ]]; then
        _pt_same=1
      fi
    fi
    if [[ "$_pt_same" -ne 1 ]]; then
      _pt_err="busdriver: --review ${_cli_name:-} argv0 no longer matches trusted CLI — refusing timed dispatch."
    elif [[ "$_cli_name" == "node" ]]; then
      # Companion only when argv[1] present (bare node PATH-scrub has none).
      if [[ -n "${_pt_argv[1]-}" ]]; then
        _pt_cc=
        if [[ -n "${_pt_lib:-}" && -f "${_pt_lib}" ]]; then
          _pt_cc="$(_bd803_bash_pt_lib --print-trusted-companion)" || _pt_cc=
        fi
        if [[ -z "$_pt_cc" || "$_pt_cc" == "none" || "${_pt_argv[1]}" != "$_pt_cc" ]]; then
          _pt_err="busdriver: --review node companion argv must match trusted companion — refusing timed dispatch."
        else
          _pt_bin="${_pt_argv[0]}"
        fi
      else
        _pt_bin="${_pt_argv[0]}"
      fi
    else
      _pt_bin="${_pt_argv[0]}"
    fi
  fi

  # Only the launch moves: every containment check above ran against the real CWD.
  # (cd is a builtin; this is set only by dispatch.sh's _agy_guarded and _agy_guarded_review.)
  if [[ -z "$_pt_err" && -n "$_BD_PT_LAUNCH_DIR" ]]; then
    # After the cd, relative PATH entries (an empty one is ".") would point into the
    # launch dir: anchor every entry, and argv0, to the real CWD first.
    _pt_lpath=
    _pathrest="${PATH-}:"
    while [[ -n "$_pathrest" ]]; do
      _d="${_pathrest%%:*}"
      _pathrest="${_pathrest#*:}"
      [[ -n "$_d" ]] || _d=.
      if [[ "$_d" != /* ]]; then
        # PATH has no quoting: a ':' in the CWD would split the anchored entry in two.
        [[ "$PWD" != *:* ]] || _pt_err="busdriver: cannot anchor a relative PATH entry under a CWD containing ':' — refusing timed dispatch."
        _d="${PWD%/}/$_d"
      fi
      _pt_lpath="${_pt_lpath:+$_pt_lpath:}$_d"
    done
    _pt_lbin=
    if [[ -n "$_pt_err" ]]; then
      :
    elif [[ "${_pt_argv[0]-}" == /* ]]; then
      _pt_lbin="${_pt_argv[0]}"
    elif [[ "${_pt_argv[0]-}" == */* ]]; then
      _pt_lbin="${PWD%/}/${_pt_argv[0]}"
    elif [[ -n "${_pt_argv[0]-}" ]]; then
      _pathrest="${_pt_lpath}:"
      while [[ -n "$_pathrest" && -z "$_pt_lbin" ]]; do
        _d="${_pathrest%%:*}"
        _pathrest="${_pathrest#*:}"
        if [[ -f "$_d/${_pt_argv[0]}" && -x "$_d/${_pt_argv[0]}" ]]; then
          _pt_lbin="$_d/${_pt_argv[0]}"
        fi
      done
    fi
    if [[ -n "$_pt_err" ]]; then
      :
    elif [[ -z "$_pt_lbin" ]]; then
      _pt_err="busdriver: ${_pt_argv[0]-} not found on PATH — refusing timed dispatch."
    elif ! CDPATH='' cd -P -- "$_BD_PT_LAUNCH_DIR"; then
      _pt_err="busdriver: cannot enter the launch directory — refusing timed dispatch."
    else
      _pt_argv[0]="$_pt_lbin"
      PATH="$_pt_lpath"
    fi
  fi

  # SINGLE exit: absolute printf/false (unshadowable).
  if [[ -n "$_pt_err" ]]; then
    /usr/bin/printf '%s\n' "$_pt_err" >&2
    if [[ "$_review" -eq 1 ]]; then
      _bd_exit_as "$_BD_PT_REFUSED"
    else
      /usr/bin/false
    fi
  elif [[ "$_review" -eq 1 ]]; then
    # Review env -i allowlist; GIT_NO_REPLACE_OBJECTS=1; loader blanks prefix.
    _pt_rev_home="$_op_home"
    # Reviewers READ the project's Hindsight memory and never retain into it: retaining every
    # review transcript drained the Hindsight LLM quota (2026-10-09), and reflect (the default
    # injection) is an LLM call per prompt that timed out at 20s on live reviews. Measured
    # 2026-10-10 for codex, codex-companion and agy (pages from the right bank, retain_disabled).
    # The agy stream rung runs from a fresh /tmp/agy-review-guard.* workspace, and the Hindsight
    # hooks name the bank after the workspace, so every review used to mint a new, never-recalled
    # bank (237 in two days, 2026-10-04/05). That rung pins the checkout's bank in
    # _BD_AGY_REVIEW_BANK, or sets it to `off` when it cannot. Literals, never inherited.
    case "$_cli_name" in
      codex|node) _pt_rev_extra=(HINDSIGHT_RETAIN_SESSIONS=false HINDSIGHT_AUTO_INJECT=pages) ;;
      agy)
        case "$_BD_AGY_REVIEW_BANK" in
          '') _pt_rev_extra=(HINDSIGHT_RETAIN_SESSIONS=false HINDSIGHT_AUTO_INJECT=pages) ;;
          off) _pt_rev_extra=(HINDSIGHT_DISABLED=1) ;;
          *) _pt_rev_extra=(HINDSIGHT_BANK_ID="$_BD_AGY_REVIEW_BANK" HINDSIGHT_RETAIN_SESSIONS=false HINDSIGHT_AUTO_INJECT=pages) ;;
        esac ;;
    esac
    # Claude Mem: drop the per-tool observations (an observer LLM call each) and the
    # end-of-session summary, keep the session-start context read.
    _pt_rev_extra+=(CLAUDE_MEM_DISABLE_OBSERVATION=1 CLAUDE_MEM_DISABLE_SUMMARY=1)
    if [[ -n "$_to_bin" && "$_to_bin" == /* ]]; then
        LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' \
        DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' \
        DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' \
        DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
        /usr/bin/env -i \
          HOME="$_pt_rev_home" \
          PATH="${_disp:-/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin}" \
          GIT_NO_REPLACE_OBJECTS=1 \
          TERM="${TERM:-dumb}" \
          LANG="${LANG:-C}" \
          ${_pt_rev_extra[@]+"${_pt_rev_extra[@]}"} \
          "$_to_bin" -k "$_BD_PT_KILL_AFTER" "$_pt_duration" ${_pt_argv[@]+"${_pt_argv[@]}"} || _pt_rc=$?
    else
        LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' \
        DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' \
        DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' \
        DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
        /usr/bin/env -i \
          HOME="$_pt_rev_home" \
          PATH="${_disp:-/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin}" \
          GIT_NO_REPLACE_OBJECTS=1 \
          TERM="${TERM:-dumb}" \
          LANG="${LANG:-C}" \
          ${_pt_rev_extra[@]+"${_pt_rev_extra[@]}"} \
          /usr/bin/perl -e "$_BD_PT_PERL_TO" -- "$_BD_PT_KILL_AFTER" "$_pt_duration" ${_pt_argv[@]+"${_pt_argv[@]}"} || _pt_rc=$?
    fi
    # #1141: only the refusal above may report _BD_PT_REFUSED; a reviewer exiting with it is a failure.
    [[ "$_pt_rc" -ne "$_BD_PT_REFUSED" ]] || _pt_rc=1
    _bd_exit_as "$_pt_rc"
  else
    # Non-review: keep ambient PATH. Pin scrub blanks loader/shell inject vars
    # only — never replace PATH with the reduced review dispatch PATH (#803).
    _pt_launch_path="${PATH-}"
    if [[ -n "$_to_bin" && "$_to_bin" == /* ]]; then
      if [[ "${_pt_pin_scrub:-0}" -eq 1 ]]; then
        NODE_OPTIONS='' BASH_ENV='' ENV='' \
        LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' \
        DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' \
        DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' \
        DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
        PATH="$_pt_launch_path" \
        "$_to_bin" -k "$_BD_PT_KILL_AFTER" "$_pt_duration" ${_pt_argv[@]+"${_pt_argv[@]}"}
      else
        "$_to_bin" -k "$_BD_PT_KILL_AFTER" "$_pt_duration" ${_pt_argv[@]+"${_pt_argv[@]}"}
      fi
    else
      if [[ "${_pt_pin_scrub:-0}" -eq 1 ]]; then
        NODE_OPTIONS='' BASH_ENV='' ENV='' \
        LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' \
        DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' \
        DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' \
        DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
        PATH="$_pt_launch_path" \
        PERL5OPT='' PERL5LIB='' PERLLIB='' /usr/bin/perl -e "$_BD_PT_PERL_TO" -- "$_BD_PT_KILL_AFTER" "$_pt_duration" ${_pt_argv[@]+"${_pt_argv[@]}"}
      else
        PERL5OPT='' PERL5LIB='' PERLLIB='' /usr/bin/perl -e "$_BD_PT_PERL_TO" -- "$_BD_PT_KILL_AFTER" "$_pt_duration" ${_pt_argv[@]+"${_pt_argv[@]}"}
      fi
    fi
  fi
}

# ── Per-role CLI resolution with config + fallback chain ─────
# Usage: resolve_role_cli "council.critic"
# Precedence: env var > project config > user config > defaults > auto-detect
# Returns: CLI name, "builtin", "none", or "missing:<cli>"

_resolve_from_route_array() {
  local config_path="$1" role_key="$2"
  local i=0 cli
  local warned_deprecated_gemini=0
  local warned_deprecated_removed=0
  local last_rejected=""
  local saw_other_entry=0  # any non-rejected, non-resolving entry (missing binary, "auto" fallthrough, etc.)
  while true; do
    cli=$(_read_config_value "$config_path" ".routes[\"$role_key\"][$i]")
    [[ -z "$cli" ]] && break
    if [[ "$cli" == "gemini" ]]; then
      # Skip deprecated entries — config arrays support fallback, so the user's
      # ["gemini", "codex"] route gracefully degrades to codex instead of failing.
      # Warn once per call so a stale config gets visible feedback without spam.
      if [[ "$warned_deprecated_gemini" -eq 0 ]]; then
        echo "busdriver: config route '$role_key' references deprecated 'gemini'; use 'agy' (antigravity) instead — skipping" >&2
        warned_deprecated_gemini=1
      fi
      last_rejected="gemini"
    elif [[ "$cli" == "amp" || "$cli" == "claude" || "$cli" == "aider" || "$cli" == "opencode" || "$cli" == "droid" ]]; then
      # Removed in the 2026-05-21 dispatch-surface cleanup. Without this skip,
      # a stale ["codex", "amp", "agy"] route would resolve to amp if the
      # binary is still on PATH, then execute_review fails with "Unsupported
      # CLI" because the dispatch case was deleted. Treat as missing so the
      # route walker continues to the next entry.
      if [[ "$warned_deprecated_removed" -eq 0 ]]; then
        echo "busdriver: config route '$role_key' references unsupported '$cli'; use 'codex', 'agy', or 'grok' instead — skipping" >&2
        warned_deprecated_removed=1
        last_rejected="$cli"
      fi
    elif [[ "$cli" == "auto" ]]; then
      # grok is INTENTIONALLY excluded from the auto-detect cascade. Since
      # 2026-08-19 its containment is enforceable from code (--sandbox
      # busdriver-grok-review + --deny Bash/Edit/MCPTool + the vendor-hook
      # switches), so the
      # exclusion rests on scope, not on an unenforceable model: grok still
      # transmits externally and keeps its web tools, so silently picking it
      # via auto would extend its exposure surface to contexts whose threat
      # model wasn't reviewed. Grok must be explicitly named
      # (BUSDRIVER_REVIEW_CLI=grok, route array entry, or per-role default).
      for auto_cli in codex agy; do
        is_trusted_review_cli_available "$auto_cli" && /usr/bin/printf '%s\n' "$auto_cli" && return 0
      done
      saw_other_entry=1  # auto fell through — entry wasn't a removed CLI
    elif [[ "$cli" == "none" || "$cli" == "builtin" ]]; then
      /usr/bin/printf '%s\n' "$cli" && return 0
    elif is_trusted_review_cli_available "$cli"; then
      /usr/bin/printf '%s\n' "$cli" && return 0
    else
      saw_other_entry=1  # named CLI that just isn't installed (e.g., codex missing)
    fi
    i=$((i + 1))
  done
  # Route exhausted without resolution. Only emit the hard unsupported sentinel
  # if every entry was a rejected (deprecated/removed) CLI — e.g., a pure stale
  # ["amp"] or ["gemini", "claude"] route. If the route mixed rejected entries
  # with missing-binary ones (e.g., ["amp", "codex"] with codex not installed),
  # fall through to legacy defaults instead — the user clearly wanted something
  # working, and a missing codex shouldn't bake in unsupported:amp as the
  # answer just because amp came first in the array.
  if [[ -n "$last_rejected" && "$saw_other_entry" -eq 0 ]]; then
    echo "unsupported:$last_rejected"
    return 0
  fi
  return 1
}


resolve_role_cli() {
  local role_key="$1"
  _resolve_role_cli_impl "$role_key"
}

_resolve_role_cli_impl() {
  local role_key="$1"
  local env_cli="${BUSDRIVER_REVIEW_CLI:-}"
  # All function-scoped locals declared ONCE up front. Re-declaring `local`
  # for the same name within a function leaks `name=value` to stdout under
  # zsh (silent under bash). This file is sourced; macOS callers run zsh by
  # default, so any re-declaration corrupts the single-line return contract.
  # Never reintroduce `local` inside the if-blocks or for-loop below.
  local ver default_primary default_fallback project_config user_config
  local _git_root cfg cfg_last_rejected cfg_saw_other

  # Step 1: Env var override (hard-fail if unavailable)
  if [[ -n "$env_cli" && "$env_cli" != "auto" ]]; then
    # Reject deprecated CLI names — this is the hard-cutover migration point
    # (gemini → agy). A stale BUSDRIVER_REVIEW_CLI=gemini from before the
    # migration would otherwise resolve to "gemini" (if the binary is still
    # installed) and crash downstream with a cryptic "Unsupported CLI: gemini".
    # Surfacing it here gives the user a clear migration pointer.
    if [[ "$env_cli" == "gemini" ]]; then
      echo "busdriver: BUSDRIVER_REVIEW_CLI=gemini is deprecated; use 'agy' (antigravity) instead" >&2
      echo "unsupported:gemini"
      return
    fi
    case "$env_cli" in
      amp|claude|aider|opencode|droid)
        echo "busdriver: BUSDRIVER_REVIEW_CLI=$env_cli is no longer supported; use 'codex', 'agy', or 'grok' instead" >&2
        echo "unsupported:$env_cli"
        return ;;
    esac
    if [[ "$env_cli" == "none" || "$env_cli" == "builtin" ]]; then
      /usr/bin/printf '%s\n' "$env_cli" && return
    fi
    is_trusted_review_cli_available "$env_cli" && /usr/bin/printf '%s\n' "$env_cli" && return
    echo "missing:$env_cli" && return
  fi

  # Step 2: Project config routes
  _git_root=$(git rev-parse --show-toplevel 2>/dev/null || true)
  project_config="${_git_root:+$_git_root/${BUSDRIVER_STATE_DIR:-.claude}/busdriver.json}"
  [[ -z "$project_config" ]] && project_config=""  # empty _git_root → skip
  if [[ -f "$project_config" ]]; then
    ver=$(_read_config_value "$project_config" '.version')
    if [[ -n "$ver" && "$ver" != "1" ]]; then
      echo "busdriver: ignoring $project_config (version $ver != 1)" >&2
    else
      _resolve_from_route_array "$project_config" "$role_key" && return
    fi
  fi

  # Step 3: User config routes
  user_config="$HOME/${BUSDRIVER_STATE_DIR:-.claude}/busdriver.json"
  if [[ -f "$user_config" ]]; then
    ver=$(_read_config_value "$user_config" '.version')
    if [[ -n "$ver" && "$ver" != "1" ]]; then
      echo "busdriver: ignoring $user_config (version $ver != 1)" >&2
    else
      _resolve_from_route_array "$user_config" "$role_key" && return
    fi
  fi

  # Step 4: Defaults from project config, then user config
  #
  # Per-cfg "all rejected" tracking (mirrors _resolve_from_route_array): when
  # every entry in this cfg's defaults chain is a removed CLI (see the removed-CLI set
  # in Step 1) and none resolved, emit the unsupported sentinel so the
  # user's stale-but-explicit defaults aren't silently overridden by legacy
  # defaults / auto-detect. Mixed chains (some rejected + some missing-binary)
  # fall through normally — the user clearly intended a working reviewer.
  for cfg in "$project_config" "$user_config"; do
    [[ ! -f "$cfg" ]] && continue
    cfg_last_rejected=""
    cfg_saw_other=0
    default_primary=$(_read_config_value "$cfg" '.defaults.primary')
    if [[ -n "$default_primary" ]]; then
      if [[ "$default_primary" == "auto" ]]; then
        break
      elif [[ "$default_primary" == "gemini" ]]; then
        # Reject deprecated CLI in defaults path — same hard-cutover as Step 1
        echo "busdriver: defaults.primary=gemini is deprecated; use 'agy' (antigravity) instead" >&2
        echo "unsupported:gemini" && return
      elif [[ "$default_primary" == "amp" || "$default_primary" == "claude" || "$default_primary" == "aider" || "$default_primary" == "opencode" || "$default_primary" == "droid" ]]; then
        # Removed CLI in defaults.primary — warn and let execution fall through
        # to defaults.fallback below. Track for the all-rejected check.
        echo "busdriver: defaults.primary=$default_primary is no longer supported; use 'codex', 'agy', or 'grok' instead — trying defaults.fallback" >&2
        cfg_last_rejected="$default_primary"
      elif [[ "$default_primary" == "none" || "$default_primary" == "builtin" ]]; then
        /usr/bin/printf '%s\n' "$default_primary" && return
      elif is_trusted_review_cli_available "$default_primary"; then
        /usr/bin/printf '%s\n' "$default_primary" && return
      else
        cfg_saw_other=1  # named CLI not installed — valid intent, just unavailable
      fi
    fi
    # Fallback evaluation runs whether or not defaults.primary was set —
    # a config like {"defaults":{"fallback":"codex"}} (no primary) must
    # still honor the explicit fallback. Pre-fix this block was nested
    # inside `if -n primary`, which silently ignored fallback-only configs.
    default_fallback=$(_read_config_value "$cfg" '.defaults.fallback')
    if [[ "$default_fallback" == "auto" ]]; then
      # Explicit "auto" fallback — run auto-detect inline and return, bypassing
      # Step 4b legacy per-role defaults. "break" would fall into Step 4b first,
      # defeating the user's intent to let auto-detect handle resolution.
      # grok intentionally excluded — see Step 1 (config route "auto") for
      # the rationale: grok's safety model is documented but unenforceable
      # from code, so it must be explicitly named to opt in.
      for cli in codex agy; do
        is_trusted_review_cli_available "$cli" && /usr/bin/printf '%s\n' "$cli" && return 0
      done
      /usr/bin/printf '%s\n' "builtin" && return 0
    fi
    if [[ -n "$default_fallback" ]]; then
      if [[ "$default_fallback" == "gemini" ]]; then
        # Reject deprecated CLI in defaults path — same hard-cutover as Step 1
        echo "busdriver: defaults.fallback=gemini is deprecated; use 'agy' (antigravity) instead" >&2
        echo "unsupported:gemini" && return
      elif [[ "$default_fallback" == "amp" || "$default_fallback" == "claude" || "$default_fallback" == "aider" || "$default_fallback" == "opencode" || "$default_fallback" == "droid" ]]; then
        # Removed CLI in defaults.fallback — warn and continue.
        echo "busdriver: defaults.fallback=$default_fallback is no longer supported; use 'codex', 'agy', or 'grok' instead" >&2
        cfg_last_rejected="$default_fallback"
      elif [[ "$default_fallback" == "none" || "$default_fallback" == "builtin" ]]; then
        /usr/bin/printf '%s\n' "$default_fallback" && return
      elif is_trusted_review_cli_available "$default_fallback"; then
        /usr/bin/printf '%s\n' "$default_fallback" && return
      else
        cfg_saw_other=1
      fi
    fi
    # All-rejected detection: this cfg's defaults chain contained only
    # removed CLIs and nothing else. Emit unsupported so the user's
    # explicit (if stale) intent isn't silently bypassed.
    if [[ -n "$cfg_last_rejected" && "$cfg_saw_other" -eq 0 ]]; then
      echo "unsupported:$cfg_last_rejected"
      return 0
    fi
  done

  # Step 4b: Legacy per-role defaults (backward compat when no config exists)
  case "$role_key" in
    blueprint-review.reviewer_1) is_trusted_review_cli_available agy && /usr/bin/printf '%s\n' "agy" && return ;;
    blueprint-review.reviewer_2) is_trusted_review_cli_available codex && /usr/bin/printf '%s\n' "codex" && return ;;
    # reviewer_3 (grok) added 2026-05-26: adds xAI lineage to blueprint-review.
    # No fallback CLI (droid was withdrawn, ADR 0053): a missing grok resolves to
    # none and the slot is recorded unfulfilled — the coverage gate withholds PASS.
    # Coverage provenance labels that slot `explicit-none`; here it means grok is
    # not installed (or failed its preflight), not an operator opt-out.
    blueprint-review.reviewer_3) is_trusted_review_cli_available grok  && /usr/bin/printf '%s\n' "grok"  && return
                                 /usr/bin/printf '%s\n' "none" && return ;;
    blueprint-review.arbiter)    echo "builtin" && return ;;  # arbiter is always Claude
    # No fallback CLI (ADR 0053): when the role's CLI is missing the voice drops
    # and council records it (unavailable). Configure a route to pick another CLI.
    council.pragmatist)         is_trusted_review_cli_available agy   && /usr/bin/printf '%s\n' "agy"   && return
                                /usr/bin/printf '%s\n' "none" && return ;;
    council.critic)             is_trusted_review_cli_available codex && /usr/bin/printf '%s\n' "codex" && return
                                /usr/bin/printf '%s\n' "none" && return ;;
    # Grok was promoted to Researcher primary on 2026-05-26 (xAI lineage, cited
    # external evidence). No fallback CLI since ADR 0053.
    council.researcher)         is_trusted_review_cli_available grok  && /usr/bin/printf '%s\n' "grok"  && return
                                /usr/bin/printf '%s\n' "none" && return ;;
    # Brainstorming Step 2.6 roles: no fallback CLI, like council — a missing default drops the role.
    brainstorming.prior_art)    is_trusted_review_cli_available grok  && /usr/bin/printf '%s\n' "grok"  && return
                                /usr/bin/printf '%s\n' "none" && return ;;
    brainstorming.in_repo)      is_trusted_review_cli_available codex && /usr/bin/printf '%s\n' "codex" && return
                                /usr/bin/printf '%s\n' "none" && return ;;
    brainstorming.divergent)    is_trusted_review_cli_available agy   && /usr/bin/printf '%s\n' "agy"   && return
                                /usr/bin/printf '%s\n' "none" && return ;;
  esac

  # Step 5: Auto-detect — grok intentionally excluded. Not because its
  # containment is unenforceable (since 2026-08-19 it is: --sandbox
  # busdriver-grok-review + --deny Bash/Edit/MCPTool + the vendor-hook switches),
  # but because grok
  # still transmits externally
  # and keeps its web tools, so it must be explicitly named via
  # BUSDRIVER_REVIEW_CLI / route arrays / per-role defaults to opt in.
  # Auto-picking grok would extend its exposure surface to contexts whose
  # threat model wasn't reviewed.
  for cli in codex agy; do
    is_trusted_review_cli_available "$cli" && /usr/bin/printf '%s\n' "$cli" && return
  done

  # Step 6: Ultimate fallback
  /usr/bin/printf '%s\n' "builtin"
}

# ── Review CLI resolution: resolve to ONE cli based on env var ──

resolve_review_cli() {
  resolve_role_cli "litmus.reviewer"
}

# ── Coverage provenance (read-only; does NOT alter resolve_role_cli) ──
# describe_role_resolution <role_key>
# Emits ONE tab-separated line: "<requested>\t<actual>\t<resolution_reason>"
# requested = intended primary (env override, else first non-deprecated route
#   entry, else defaults.primary, else "auto"); actual = resolve_role_cli output.
# reason ∈ ok | builtin | missing-cli | unsupported-cli | explicit-none
# Used only by blueprint-review coverage tracking. resolve_role_cli's single-token
# stdout contract is untouched. zsh-safe: all locals declared ONCE up front
# (re-declaring `local` for a name leaks name=value to stdout under zsh).
describe_role_resolution() {
  local role_key="$1"
  local env_cli requested actual reason _git_root project_config user_config cfg i cli
  env_cli="${BUSDRIVER_REVIEW_CLI:-}"
  requested=""

  if [[ -n "$env_cli" && "$env_cli" != "auto" ]]; then
    requested="$env_cli"
  else
    _git_root=$(git rev-parse --show-toplevel 2>/dev/null || true)
    project_config="${_git_root:+$_git_root/${BUSDRIVER_STATE_DIR:-.claude}/busdriver.json}"
    user_config="$HOME/${BUSDRIVER_STATE_DIR:-.claude}/busdriver.json"
    for cfg in "$project_config" "$user_config"; do
      [[ -z "$cfg" || ! -f "$cfg" ]] && continue
      i=0
      while true; do
        cli=$(_read_config_value "$cfg" ".routes[\"$role_key\"][$i]")
        [[ -z "$cli" ]] && break
        case "$cli" in
          gemini|amp|claude|aider|opencode|droid) i=$((i + 1)); continue ;;
        esac
        requested="$cli"; break
      done
      [[ -n "$requested" ]] && break
      cli=$(_read_config_value "$cfg" ".defaults.primary")
      if [[ -n "$cli" ]]; then
        if [[ "$cli" != "opencode" && "$cli" != "droid" ]]; then
          requested="$cli"; break
        fi
        # A removed-and-skipped primary: mirror _resolve_role_cli_impl's Step 4,
        # which tries defaults.fallback next within the SAME cfg, and apply the
        # same skip to the fallback so provenance never names a rejected CLI.
        cli=$(_read_config_value "$cfg" ".defaults.fallback")
        if [[ -n "$cli" && "$cli" != "opencode" && "$cli" != "droid" ]]; then
          requested="$cli"; break
        fi
      fi
    done
    [[ -z "$requested" ]] && requested="auto"
  fi

  actual=$(resolve_role_cli "$role_key")

  case "$actual" in
    none)           reason="explicit-none" ;;
    builtin)        reason="builtin" ;;
    missing:*)      reason="missing-cli" ;;
    unsupported:*)  reason="unsupported-cli" ;;
    *)              reason="ok" ;;
  esac

  printf '%s\t%s\t%s\n' "$requested" "$actual" "$reason"
}

# ── Codex invocation: app-server (preferred) → CLI fallback ────
# The official codex-plugin-cc uses a JSON-RPC app-server protocol that is
# more reliable than piping to `codex exec` (which can hang on stdin).
# We prefer the plugin's companion script when installed; fall back to
# direct CLI invocation otherwise.

_CODEX_COMPANION=""
_resolve_codex_companion() {
  # #789: no shadowable local/return/break; always re-resolve _CODEX_COMPANION.
  _CODEX_COMPANION=""
  _RCC_USER=
    _RCC_HOME=
    _RCC_BASE=
    _RCC_LATEST=
    _RCC_CAND=
    _RCC_P=
    _RCC_T=
    _RCC_N=0
    _RCC_DIR=
    _RCC_BASE_PHYS=
    _RCC_OUT=none
    # Resolve under password-DB home — never $HOME (repo-injectable).
    _RCC_USER="$(/usr/bin/id -un 2>/dev/null)"
    if _bd_valid_username "$_RCC_USER"; then
      _RCC_HOME="$(_trusted_operator_home)"
      if [[ -n "$_RCC_HOME" ]]; then
        _RCC_BASE="${_RCC_HOME}/.claude/plugins/cache/openai-codex/codex"
        if [[ -d "$_RCC_BASE" ]]; then
          # Absolute ls/sort/tail only; portable semver sort (no GNU -V).
          _RCC_LATEST=$(/bin/ls -1 "$_RCC_BASE" 2>/dev/null | /usr/bin/sort -t. -k1,1n -k2,2n -k3,3n | /usr/bin/tail -1)
          # Version dirname must be a single path segment (no traversal).
          case "$_RCC_LATEST" in
            ""|*/*|*".."*) _RCC_LATEST="" ;;
          esac
          if [[ -n "$_RCC_LATEST" && -f "$_RCC_BASE/$_RCC_LATEST/scripts/codex-companion.mjs" ]]; then
            _RCC_CAND="$_RCC_BASE/$_RCC_LATEST/scripts/codex-companion.mjs"
          fi
          if [[ -n "$_RCC_CAND" ]]; then
            # Follow companion FILE symlinks (dirname-only would bless in-tree link).
            _RCC_P="$_RCC_CAND"
            while [[ -L "$_RCC_P" && "$_RCC_N" -lt 32 ]]; do
              _RCC_T="$(/usr/bin/readlink "$_RCC_P" 2>/dev/null)"
              if [[ -z "$_RCC_T" ]]; then
                _RCC_P=""
              elif [[ "$_RCC_T" == /* ]]; then
                _RCC_P="$_RCC_T"
              else
                _RCC_P="$(/usr/bin/dirname -- "$_RCC_P")/$_RCC_T"
              fi
              _RCC_N=$((_RCC_N + 1))
            done
            # Still symlinked = hop budget exhausted = unresolvable: refuse.
            if [[ -n "$_RCC_P" && ! -L "$_RCC_P" && -f "$_RCC_P" ]]; then
              _RCC_DIR="$(_trusted_cli_phys_dir "$(/usr/bin/dirname -- "$_RCC_P")")"
              _RCC_BASE_PHYS="$(_trusted_cli_phys_dir "$_RCC_BASE")"
              # Must stay under the password-DB plugin cache, not merely outside checkout.
              if [[ -n "$_RCC_DIR" && -n "$_RCC_BASE_PHYS" ]] \
                && ! _trusted_cli_dir_in_checkout "$_RCC_DIR" \
                && [[ "${_RCC_DIR%/}/" == "${_RCC_BASE_PHYS%/}/"* ]]; then
                _RCC_OUT="${_RCC_DIR}/$(/usr/bin/basename -- "$_RCC_P")"
              fi
            fi
          fi
        fi
      fi
    fi
  _CODEX_COMPANION="$_RCC_OUT"
}

_is_transient_cli_error() {
  /usr/bin/grep -qiE 'ECONNREFUSED|ECONNRESET|ETIMEDOUT|EPIPE|EAGAIN|socket hang up|fetch failed|rate.limit|overloaded|capacity|too many requests|(http|status|code|response)[^0-9]{0,6}(429|5[0-9][0-9])|internal server error|bad gateway|service unavailable|gateway time-?out|getaddrinfo'
}

# Strict transient signal — only unambiguous network/protocol/5xx error TOKENS
# that never occur in human review prose. This is DELIBERATELY narrower than
# _is_transient_cli_error: it drops the ambiguous words "rate.limit", "overloaded",
# and "capacity", which legitimately appear in review text ("capacity handling
# looks correct"). For the same reason the HTTP reason phrases (bad gateway,
# service unavailable, gateway timeout, internal server error, too many requests)
# match ONLY when adjacent to their numeric status code, in either word order
# ("502 Bad Gateway" or "Bad Gateway (502)") — a bare phrase in clean exit-0
# prose ("bad gateway handling looks correct") is a
# review, not a transient notice, and must not be retried/replaced away. Real
# wrapper notices carry the code; prose does not. Used ONLY to judge whether
# *clean-exit* output is a bare error notice; the broad predicate stays for
# non-zero-exit output, which is genuine error text rather than a possible review.
_is_hard_transient_signal() {
  /usr/bin/grep -qiE 'ECONNREFUSED|ECONNRESET|ETIMEDOUT|EPIPE|EAGAIN|socket hang up|fetch failed|getaddrinfo|(http|status|code|response)[^0-9]{0,6}(429|5[0-9][0-9])|(429|5[0-9][0-9])[^0-9a-z]{0,4}(too many requests|bad gateway|service unavailable|gateway time-?out|internal server error)|(too many requests|bad gateway|service unavailable|gateway time-?out|internal server error)[^0-9a-z]{0,4}(429|5[0-9][0-9])'
}

# Max size (chars) of a "bare error notice" — output from a CLI that exits 0
# while printing only a short transient-error message (some wrappers emit a
# network/5xx notice and still exit 0) instead of a real review. A genuine
# review is a substantial JSON/structured payload; this bound plus the JSON-brace
# check below separate the two so a review that merely *discusses* rate limits /
# 5xx (this repo's own reviews do) is never misread as a transient failure.
CLI_BARE_ERROR_MAX_CHARS="${CLI_BARE_ERROR_MAX_CHARS:-512}"

# True (0) when exit-0 output is a bare transient-error notice masquerading as a
# successful review: it is short AND carries a HARD transient signal (a machine
# error token — ECONNRESET, "fetch failed", a context-qualified 5xx, etc. — not a
# mere prose word). A genuine litmus review payload carries the review schema
# (top-level "status" + "issues") and is exempted up front: such a review may
# legitimately *discuss* a 5xx / network condition in a finding (e.g. an "HTTP
# 500 handler lacks tests" description) without being a transient notice. A bare
# error *envelope* like {"error":"ECONNRESET ..."} lacks that schema, so braces
# alone do not exempt it — it still retries. Reviews also typically exceed the
# size bound, a second backstop against misreading them as transient failures.
# True (0) when output reads like a code review *discussing* an error term rather
# than *being* a bare error notice. Freeform council prose (Pragmatist/Critic/
# Researcher) has no "status"/"issues" envelope to key off, so a terse but valid
# reply that names an HTTP/5xx code ("the HTTP 500 handler lacks tests", "503 retry
# path looks correct") would otherwise trip _is_hard_transient_signal and be retried
# away. Every term below is review-assessment vocabulary that does NOT appear in a
# genuine network/5xx error notice ("502 Bad Gateway", "ECONNRESET: socket hang up",
# "fetch failed"), so this guard cannot reclassify a true notice as a review — it
# only rescues prose that the bare-notice heuristic would misfire on.
_reads_as_review_prose() {
  /usr/bin/grep -qiE '\b(lacks?|looks (correct|good|fine|right|ok)|need(s|ed)? (a|an|to|more|tests?)|should (add|be|use|have|handle|return|check|verify|guard|consider)|consider|recommend|suggest|missing (a|an|tests?|guards?|checks?|coverage|handling)|edge case|refactor|rename|nit|LGTM|no issues|test coverage|docstring|assertion)\b'
}

_is_bare_transient_notice() {
  # #803: no shadowable local/return/printf/grep — assignment + absolute utilities only.
  _IBTN_OUT=${1-}
  if [[ "${#_IBTN_OUT}" -gt "${CLI_BARE_ERROR_MAX_CHARS:-512}" ]]; then
    /usr/bin/false
  elif /usr/bin/printf '%s' "$_IBTN_OUT" | /usr/bin/grep -qiE '"status"[[:space:]]*:' \
     && /usr/bin/printf '%s' "$_IBTN_OUT" | /usr/bin/grep -qiE '"issues"[[:space:]]*:'; then
    /usr/bin/false
  elif /usr/bin/printf '%s' "$_IBTN_OUT" | _reads_as_review_prose; then
    /usr/bin/false
  else
    /usr/bin/printf '%s' "$_IBTN_OUT" | _is_hard_transient_signal
  fi
}

# ── Shared duration validator (retry engines) ────────────────────
# $duration feeds `$(( ))` budget arithmetic in both retry engines below, and
# bash evaluates arithmetic operands RECURSIVELY — a numeric-prefixed string
# such as `1+x[$(cmd)]` would execute `cmd` during expansion. Callers derive
# it from repo-injectable env (#325 / ADR 0016), so validate BEFORE any
# arithmetic touches it — fail closed, not guess. Also strips leading zeros,
# since `$(( ))` reads a leading-zero operand as OCTAL (`0600` → 384s
# silently, `08` → "value too great for base"). One copy shared by
# `_run_review_with_retries` and `_execute_codex` so a future fix can't be
# applied to one call path and silently missed in the other (this exact
# arithmetic-injection guard is security-relevant).
# Prints the normalized duration on stdout and returns 0, or prints nothing
# and returns 1 with an error on stderr.
_validate_positive_duration() {
  _VPD_LABEL=${1-}
  _VPD_DURATION=${2-}
  case "$_VPD_DURATION" in
    ''|*[!0-9]*)
      /usr/bin/printf "%s\n" "busdriver: ${_VPD_LABEL} duration must be a non-negative integer (got: $_VPD_DURATION)" >&2
      /usr/bin/false
      ;;
    *)
  _VPD_DURATION="${_VPD_DURATION#"${_VPD_DURATION%%[!0]*}"}"
  [[ -z "$_VPD_DURATION" ]] && _VPD_DURATION=0
  if [[ "${#_VPD_DURATION}" -ge 8 ]]; then
    /usr/bin/printf "%s\n" "busdriver: ${_VPD_LABEL} duration is implausibly large (got: $_VPD_DURATION)" >&2
    /usr/bin/false
  else
  _VPD_DURATION=$((10#$_VPD_DURATION))
  if [[ "$_VPD_DURATION" -lt 1 ]]; then
    /usr/bin/printf "%s\n" "busdriver: ${_VPD_LABEL} duration must be >= 1 second" >&2
    /usr/bin/false
  else
  /usr/bin/printf '%s' "$_VPD_DURATION"
  fi
  fi
      ;;
  esac
}

# ── Retry wrapper for non-codex review CLIs (agy / grok) ────────
# Codex has its own richer retry loop in _execute_codex. agy and grok were
# single-shot until now, so one transient hiccup dropped the voice outright.
# This retries up to BUSDRIVER_CLI_RETRIES (default 3; blueprint-review
# exports 5) on a transient failure or an empty-but-clean exit, with short
# exponential backoff. It NEVER retries a timeout (124) — re-running the full
# window is too costly; the caller sees 124 and treats the voice as failed. Echoes the
# final output to stdout and returns the final exit code.
# Args: <label> <prompt> <duration> <cmd...>  (cmd reads the prompt from stdin)
_run_review_with_retries() {
  # $4 = STDIN MODE, an EXPLICIT argument: `pipe` (default, prompt on fd 0) or
  # `none` (prompt already in argv; hand the child /dev/null).
  #
  # It is an argument and NOT an ambient variable on purpose. Reading it from the
  # environment — even via bash dynamic scoping from a caller's `local` — means a
  # repo-controlled .claude/settings.json `env` block can set it (#325 / ADR 0016)
  # and starve EVERY stdin-mode reviewer: grok and agy 1.0.x would receive an
  # empty prompt, find nothing, and return a vacuous PASS, silently defeating the
  # review gate. Verified before this fix: an inherited `_RRWR_STDIN_MODE=none`
  # turned an 11-byte prompt into STDIN_BYTES=0. An argument cannot be injected.
  #
  # Unknown/empty values fall back to `pipe` — the mode that always delivers the
  # prompt, so a malformed caller degrades to "reviewer sees the prompt", never to
  # "reviewer sees nothing".
  # #803: no shadowable local/shift/builtin; cmd argv at $5 via "${@:5}".
  _RRWR_LABEL=${1-}
  _RRWR_PROMPT=$2
  _RRWR_DURATION=$3
  _RRWR_STDIN_MODE=${4:-pipe}
  _RRWR_REVIEW=0
  _RRWR_AGY_STREAM=0
  case "$_RRWR_STDIN_MODE" in
    pipe) ;;
    none) ;;
    pipe-review) _RRWR_STDIN_MODE=pipe; _RRWR_REVIEW=1 ;;
    pipe-agy-stream-review) _RRWR_STDIN_MODE=pipe; _RRWR_REVIEW=1; _RRWR_AGY_STREAM=1 ;;
    none-review) _RRWR_STDIN_MODE=none; _RRWR_REVIEW=1 ;;
    *) _RRWR_STDIN_MODE=pipe ;;
  esac
  _RRWR_MAX_RETRIES="${BUSDRIVER_CLI_RETRIES:-3}"
  _RRWR_RETRY_DELAY="${BUSDRIVER_CLI_RETRY_DELAY:-5}"
  case "$_RRWR_MAX_RETRIES" in ''|*[!0-9]*) _RRWR_MAX_RETRIES=3 ;; esac
  case "$_RRWR_RETRY_DELAY" in ''|*[!0-9]*) _RRWR_RETRY_DELAY=5 ;; esac
  if ! _RRWR_DURATION=$(_validate_positive_duration "${_RRWR_LABEL} review" "$_RRWR_DURATION"); then
    _bd_exit_as 1
  else
  # The WHOLE retry sequence — every attempt PLUS all backoff sleeps — is bounded
  # to ~"$duration" (the caller's total budget): each attempt's timeout is the
  # REMAINING budget (equals "$duration" on the first attempt), and each backoff
  # is capped to the remaining budget so the sleep itself can't overrun. Retries
  # therefore never multiply the wall-clock to (retries+1)× the timeout; once the
  # budget is spent we stop and report failure to the caller.
  #
  # #839: the stamp alone bounds only the attempt. `_portable_timeout` may run
  # $_BD_PT_KILL_AFTER seconds PAST it (TERM, grace, then KILL), and the last
  # attempt's grace is not absorbed by a later recompute, so it comes out of the
  # budget up front. Keyed on the CONFIGURED duration, never the remaining one
  # (the #827 lesson): a late retry with seconds left still gets the reserve
  # taken, goes to <= 0 and is refused by the guards below.
  # Small budgets: the stamp never drops below min(duration, grace), so a larger
  # timeout never yields a shorter attempt (6s must not stamp 1s when 5s stamps
  # 5s). Below 2x the grace the bound is therefore partial: a TERM-ignoring child
  # can still finish up to (2 x grace - duration) seconds late. That is forced,
  # not chosen: with a fixed grace, a strict bound at 6s means a 1s stamp, so 5s
  # could stamp at most 1s and anything at or under the grace could not run at
  # all. Real review budgets are hundreds of seconds, where the bound is strict.
  _RRWR_BUDGET=$(( _RRWR_DURATION - _BD_PT_KILL_AFTER ))
  if [[ "$_RRWR_BUDGET" -lt "$_BD_PT_KILL_AFTER" ]]; then
    _RRWR_BUDGET="$_BD_PT_KILL_AFTER"
    [[ "$_RRWR_DURATION" -lt "$_RRWR_BUDGET" ]] && _RRWR_BUDGET="$_RRWR_DURATION"
  fi
  _RRWR_ATTEMPT=0; _RRWR_EXIT_CODE=0; _RRWR_OUTPUT=""; _RRWR_START=0; _RRWR_NOW=0; _RRWR_REMAINING=0; _RRWR_CAP=0
  # #803: no break/continue; loop via _RRWR_DONE / _RRWR_RUN only.
  _RRWR_DONE=0
  _RRWR_START=$(/bin/date +%s)
  while [[ "$_RRWR_ATTEMPT" -le "$_RRWR_MAX_RETRIES" && "$_RRWR_DONE" -eq 0 ]]; do
    _RRWR_EXIT_CODE=0
    _RRWR_RUN=0
    if [[ "$_RRWR_ATTEMPT" -eq 0 ]]; then
      # The FIRST attempt always runs with the whole (reserved) budget — set it directly (not
      # via now-start) so a sub-second clock tick can never zero it out and skip
      # the only invocation. Only RETRIES are budget-gated below.
      _RRWR_REMAINING="$_RRWR_BUDGET"
      _RRWR_RUN=1
    else
      _RRWR_NOW=$(/bin/date +%s); _RRWR_REMAINING=$(( _RRWR_BUDGET - (_RRWR_NOW - _RRWR_START) ))
      # A retry needs budget for the backoff PLUS at least a 1s attempt; if the
      # remaining budget can't fund a 1s attempt, stop now instead of
      # sleeping the rest of the budget away for a retry that can't run.
      if [[ "$_RRWR_REMAINING" -le 1 ]]; then
        /usr/bin/printf '%s\n' "⟳ ${_RRWR_LABEL}: retry budget (${_RRWR_DURATION}s) spent — not retrying" >&2
        # Budget exhaustion is a CLI FAILURE, not a real timeout — use a generic
        # non-zero (1), never 124, so callers don't trip their timeout/split path.
        [[ "$_RRWR_EXIT_CODE" -eq 0 ]] && _RRWR_EXIT_CODE=1
        _RRWR_DONE=1
      else
        # Cap backoff to leave >= 1s for the attempt — never sleep the whole budget.
        _RRWR_CAP=$(( _RRWR_REMAINING - 1 ))
        [[ "$_RRWR_RETRY_DELAY" -gt "$_RRWR_CAP" ]] && _RRWR_RETRY_DELAY="$_RRWR_CAP"
        if [[ "$_RRWR_RETRY_DELAY" -gt 0 ]]; then
          /usr/bin/printf '%s\n' "⟳ ${_RRWR_LABEL} retry ${_RRWR_ATTEMPT}/${_RRWR_MAX_RETRIES} (waiting ${_RRWR_RETRY_DELAY}s)..." >&2
          /bin/sleep "$_RRWR_RETRY_DELAY"
        fi
        _RRWR_RETRY_DELAY=$((_RRWR_RETRY_DELAY * 2))
        _RRWR_NOW=$(/bin/date +%s); _RRWR_REMAINING=$(( _RRWR_BUDGET - (_RRWR_NOW - _RRWR_START) ))
        if [[ "$_RRWR_REMAINING" -le 0 ]]; then
          /usr/bin/printf '%s\n' "⟳ ${_RRWR_LABEL}: retry budget (${_RRWR_DURATION}s) spent — not retrying" >&2
          # Budget exhaust = CLI failure (exit 1), never 124.
          [[ "$_RRWR_EXIT_CODE" -eq 0 ]] && _RRWR_EXIT_CODE=1
          _RRWR_DONE=1
        else
          _RRWR_RUN=1
        fi
      fi
    fi
    if [[ "$_RRWR_DONE" -eq 0 && "$_RRWR_RUN" -eq 1 ]]; then
    # STDIN MODE. Most CLIs read the prompt from fd 0, so the default pipes it in.
    # A CLI that takes the prompt via ARGV (agy >=1.1, `--print "$prompt"`) never
    # drains fd 0 — and under `pipefail` the upstream `printf` then dies of SIGPIPE
    # as soon as the child exits, making the whole command substitution return 141
    # even though the CLI produced a perfectly good review. Callers read that as a
    # failure and drop the voice, silently losing the reviewer.
    # Only bites above the ~64 KB pipe buffer: a small prompt is absorbed and exits
    # 0, so this is invisible in light testing and fires on real 40-100 KB review
    # prompts. Verified: 1 KB → rc=0, 200 KB → rc=141 with valid output.
    # Reads the validated $4 argument — never the environment (see the signature).
    if [[ "$_RRWR_STDIN_MODE" == "none" ]]; then
      if [[ "$_RRWR_REVIEW" -eq 1 ]]; then
        case "$_RRWR_LABEL" in
          codex|agy)
            _RRWR_OUTPUT=$(_portable_timeout --review "$_RRWR_LABEL" "$_RRWR_REMAINING" "${@:5}" </dev/null 2>&1) || _RRWR_EXIT_CODE=$? ;;
          *)
            _RRWR_OUTPUT=$(_portable_timeout "$_RRWR_REMAINING" "${@:5}" </dev/null 2>&1) || _RRWR_EXIT_CODE=$? ;;
        esac
      else
        _RRWR_OUTPUT=$(_portable_timeout "$_RRWR_REMAINING" "${@:5}" </dev/null 2>&1) || _RRWR_EXIT_CODE=$?
      fi
    else
      if [[ "$_RRWR_REVIEW" -eq 1 ]]; then
        case "$_RRWR_LABEL" in
          codex|agy)
            _RRWR_OUTPUT=$(_bd_emit_chunked "$_RRWR_PROMPT" | _portable_timeout --review "$_RRWR_LABEL" "$_RRWR_REMAINING" "${@:5}" 2>&1) || _RRWR_EXIT_CODE=$? ;;
          *)
            _RRWR_OUTPUT=$(_bd_emit_chunked "$_RRWR_PROMPT" | _portable_timeout "$_RRWR_REMAINING" "${@:5}" 2>&1) || _RRWR_EXIT_CODE=$? ;;
        esac
      else
        _RRWR_OUTPUT=$(_bd_emit_chunked "$_RRWR_PROMPT" | _portable_timeout "$_RRWR_REMAINING" "${@:5}" 2>&1) || _RRWR_EXIT_CODE=$?
      fi
    fi
    # #840: an agy stream-json attempt that exited 0 is reduced HERE, so the classification below
    # judges the response (a bare 429 notice) or the rejection (an ERROR result carrying a 5xx), not
    # the JSON envelope around it — a large envelope would otherwise read as a substantive review and
    # skip the retry. A non-zero exit keeps its raw text and is classified exactly as before.
    if [[ "$_RRWR_AGY_STREAM" -eq 1 && "$_RRWR_EXIT_CODE" -eq 0 && -n "$_RRWR_OUTPUT" ]]; then
      _RRWR_OUTPUT="$(_bd_emit_chunked "$_RRWR_OUTPUT" | _bd_run_clean "$_AGY_STREAM_PY" -I "$_bd_lib_dir/agy-stream-review.py" reduce 0)" || _RRWR_EXIT_CODE=$?
    fi
    # #1141: `_portable_timeout --review` refused to launch (a trust check failed), so no
    # reviewer ran. Terminal — a refusal text that matches the transient regex (it can
    # quote a PATH component) must not be retried — and reported as this function's
    # ordinary failure (1). Only the --review arms can produce it; any other launch passes
    # a child's status through unchanged.
    if [[ "$_RRWR_REVIEW" -eq 1 && ( "$_RRWR_LABEL" == codex || "$_RRWR_LABEL" == agy ) \
          && "$_RRWR_EXIT_CODE" -eq "$_BD_PT_REFUSED" ]]; then
      _RRWR_EXIT_CODE=1
      _RRWR_DONE=1
    # Timeout → don't retry; the caller handles 124.
    elif [[ "$_RRWR_EXIT_CODE" -eq 124 ]]; then
      _RRWR_DONE=1
    # A clean exit with non-empty output is success — UNLESS it is a bare
    # transient notice the CLI emitted while still exiting 0 (a rate-limit/5xx
    # message in place of a review). Those fall through to the retry path
    # below; a real review payload — even one discussing rate limits / 5xx — is
    # accepted here because it carries a JSON object and/or is substantial.
    elif [[ "$_RRWR_EXIT_CODE" -eq 0 && -n "$_RRWR_OUTPUT" ]] && ! _is_bare_transient_notice "$_RRWR_OUTPUT"; then
      _RRWR_DONE=1
    # Retry if the attempt produced NO output (a CLI that died before writing a
    # review — empty is never a valid review, whatever the exit code) OR the
    # failure text looks transient. Otherwise bail (non-transient hard failure
    # that did produce output → the caller records the failure).
    elif [[ -z "$_RRWR_OUTPUT" ]] || _bd_emit_chunked "$_RRWR_OUTPUT" | _is_transient_cli_error; then
      _RRWR_ATTEMPT=$((_RRWR_ATTEMPT + 1))
    else
      _RRWR_DONE=1
    fi
    fi
  done
  # Exhausted retries while still empty OR while still emitting a bare transient
  # notice on a clean exit → report a FAILURE, not a silent success: neither an
  # empty review nor a rate-limit/5xx notice is a passing review, and callers key
  # fallback/error handling off this exit status (e.g. execute_review → blueprint
  # coverage gate / litmus error path). Without this, an always-empty or
  # always-rate-limited reviewer would return exit 0 and be treated as a clean run.
  if [[ "$_RRWR_EXIT_CODE" -eq 0 ]] && { [[ -z "$_RRWR_OUTPUT" ]] || _is_bare_transient_notice "$_RRWR_OUTPUT"; }; then
    _RRWR_EXIT_CODE=1
  fi
  _bd_emit_chunked "$_RRWR_OUTPUT"
  _bd_exit_as "$_RRWR_EXIT_CODE"
  fi
}

# #901: tear down the Codex app-server broker a companion review started.
#
# `codex-companion.mjs task` keeps its app-server in a DETACHED broker (its own
# session, so no process-group kill of the review reaches it) and registers it in
# `<state root>/<slug>-<sha256(realpath)>/broker.json`. The state root is
# $CLAUDE_PLUGIN_DATA/state when that is set, else os.tmpdir()/codex-companion —
# and the review runs under the #803 `env -i` allowlist, which carries neither
# CLAUDE_PLUGIN_DATA nor TMPDIR, so the broker lands in /tmp/codex-companion. The
# plugin's SessionEnd hook only looks under $CLAUDE_PLUGIN_DATA/state, and only for
# the session's own cwd, so it never finds these: they leaked forever (#901
# measured 7 brokers, 343 processes, 3.5 GiB).
#
# The fix resolves broker.json exactly as the companion did — the plugin's own
# state.mjs/workspace.mjs, run by the same trusted node, in the same cwd, under the
# same allowlist the review ran in — fingerprints it (sha256 of its bytes)
# before the first dispatch, and after the last one shuts down ONLY a broker whose
# registration appeared or changed in between, via the plugin's own path
# (broker/shutdown over its endpoint, then teardownBrokerSession, as handleSessionEnd
# does; broker.json is then removed like clearBrokerSession would, but only if it is
# still the registration that was proven). A registration that is unchanged was running before
# the review and may be serving another job: it is left alone. Deliberately NOT
# done: passing CLAUDE_PLUGIN_DATA through the allowlist (reopens what ADR 0016
# closed, and still misses worktrees), or reaping by ppid==1 / age (brokers are
# detached by design; a manual reap on that basis once killed a live one).
#
# Fail safe: a snapshot that cannot be taken means no teardown at all; a
# registration not in the exact shape ensureBrokerSession writes (regular file we
# own, endpoint unix:<sessionDir>/broker.sock, sessionDir a cxc-* child of
# os.tmpdir()) is left alone; and nothing at all — not even broker/shutdown — is
# sent unless `ps` shows the registered pid running as exactly the command
# ensureBrokerSession spawned for it (this node, the broker script beside this lib,
# its endpoint, THIS workspace, its pid file). A broker still running after
# broker/shutdown has its group SIGKILLed only on that proof taken again at that
# moment, and its registration is kept if anything in the group is still alive
# afterwards.
#
# A litmus runner SIGKILLed after its broker started: the orphan watchdog SIGKILLs the
# review subtree (run-review-loop.sh `_orphan_watch_start`), so no trap or post-loop
# code here runs. The snapshot therefore hands its four inputs to that watchdog through
# _BD_BROKER_HANDOFF — a private file the runner creates and names, never taken from the
# environment (reset below at source time) — and the watchdog runs the same reap. (A
# persisted per-workspace record was tried instead and rejected: a stale one would let
# a later review stop a broker some other task started — a kill without proof.)
#
# ACCEPTED RESIDUALS:
#   - Other callers of _execute_codex (blueprint-review, dispatch) have no such
#     watchdog: a caller killed mid-review there leaks its broker, which later reviews
#     treat as pre-existing.
#   - Concurrent env -i reviews in the SAME workspace. The snapshot/reap helpers are
#     serialized per workspace (the launcher lock, _BD_CODEX_BROKER_PL), so none reads
#     broker.json while another has it moved aside, and a sidecar left by a helper that
#     died mid-clear is restored by the next one. The REVIEWS are not serialized (that
#     would queue them under the review budget): one may shut down a broker the other
#     created inside its window — the broker has no idle query (every request but
#     broker/shutdown is forwarded to the app-server), so the cost is a failed attempt
#     on the other review, retried like any transient. A companion (not a helper)
#     writing broker.json in the microseconds between a clear's rename and its link
#     keeps its registration: link() never overwrites, and the one taken is kept under
#     broker.json.busdriver-reap-* and reported.
# Every remaining path leaves a broker registered or running — never a signal
# without proof.
# Only the litmus runner may name the watchdog hand-off, and it sets it AFTER sourcing
# this file: an inherited value (environment, settings.json `env`) would otherwise be a
# path _execute_codex writes to. A plain assignment, which no function can shadow.
_BD_BROKER_HANDOFF=
# Same ownership rule for the staged Codex prompt (#930): the litmus runner names it and
# its watchdog / _orphan_watch_stop unlink it, since an interrupted review never reaches
# _execute_codex's own removals and the file holds repository content. Only the
# companion arm writes it; the direct arm stages on an unlinked inode (#931) and leaves
# it empty.
_BD_CODEX_PROMPT_FILE=
# shellcheck disable=SC2016 # JS body is single-quoted on purpose
_BD_CODEX_BROKER_JS='
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const [libDir, mode, pre] = process.argv.slice(1);
const say = (m) => process.stderr.write(`busdriver: codex broker teardown: ${m}\n`);
const guard = setTimeout(() => { say("timed out"); process.exit(3); }, 25000);
guard.unref();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const load = (name) => import(pathToFileURL(path.join(libDir, name)).href);

const { resolveWorkspaceRoot } = await load("workspace.mjs");
const { resolveStateDir } = await load("state.mjs");
const life = await load("broker-lifecycle.mjs");

// The companion registers under resolveStateDir(resolveWorkspaceRoot(cwd)).
const cwd = resolveWorkspaceRoot(process.cwd());
const file = path.join(resolveStateDir(cwd), "broker.json");

// O_NONBLOCK: a FIFO planted as broker.json must not block the open (a synchronous
// open cannot be interrupted by the guard timer). Anything but a regular file throws.
function readReg(p = file) {
  let fd;
  try {
    fd = fs.openSync(p, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
  } catch (e) {
    if (e.code === "ENOENT") return { fp: "absent" };
    throw e;
  }
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile()) throw new Error(`${p} is not a regular file`);
    const raw = fs.readFileSync(fd);
    return {
      fp: crypto.createHash("sha256").update(raw).digest("hex"),
      raw,
      ours: st.uid === process.getuid()
    };
  } finally {
    fs.closeSync(fd);
  }
}

function shape(reg) {
  let s;
  try { s = JSON.parse(reg.raw.toString("utf8")); } catch { return null; }
  const sd = s?.sessionDir;
  if (!reg.ours || typeof sd !== "string" || path.dirname(sd) !== os.tmpdir()) return null;
  if (!/^cxc-[A-Za-z0-9]+$/.test(path.basename(sd))) return null;
  if (s.endpoint !== `unix:${path.join(sd, "broker.sock")}`) return null;
  if (s.pidFile !== path.join(sd, "broker.pid") || s.logFile !== path.join(sd, "broker.log")) return null;
  if (!Number.isInteger(s.pid) || s.pid <= 1) return null;
  try {
    const st = fs.lstatSync(sd);
    if (!st.isDirectory() || st.uid !== process.getuid()) return null;
  } catch { /* already gone: the pid and endpoint are still checked below */ }
  return s;
}

const signalOk = (target, sig) => {
  try { process.kill(target, sig); return true; } catch (e) { return e.code === "EPERM"; }
};
const alive = (pid) => signalOk(pid, 0);
const psBin = fs.existsSync("/bin/ps") ? "/bin/ps" : "/usr/bin/ps";
// Whether the broker, and any member of its process group (the broker is detached,
// so it leads its own group; its app-server and MCP servers are in it unless they
// moved out), is still RUNNING. Zombies do not count: an exited broker whose parent
// has not reaped it yet is gone, though kill(pid, 0) still succeeds on it. null when
// the scan fails.
function running(pid) {
  const r = spawnSync(psBin, ["-A", "-o", "pid=,pgid=,stat="], { encoding: "utf8", timeout: 5000 });
  if (r.status !== 0 || typeof r.stdout !== "string") return null;
  let leader = false;
  let group = false;
  for (const line of r.stdout.split("\n")) {
    const m = /^\s*(\d+)\s+(\d+)\s+(\S+)/.exec(line);
    if (!m || m[3].startsWith("Z")) continue;
    if (Number(m[1]) === pid) leader = true;
    if (Number(m[2]) === pid) group = true;
  }
  return { leader, group };
}

// Identity: the WHOLE command line must equal the one ensureBrokerSession spawned
// for this registration — this same node (the companion ran under it), the broker
// script beside this lib, `serve --endpoint <ep> --cwd <this workspace> --pid-file
// <its pid file>`, nothing before or after. A substring or suffix match would accept
// any process that merely carries those words in an argument.
function isThisBroker(s) {
  const r = spawnSync(psBin, ["-ww", "-o", "command=", "-p", String(s.pid)], { encoding: "utf8", timeout: 5000 });
  if (r.status !== 0 || typeof r.stdout !== "string") return false;
  const line = r.stdout.replace(/\n+$/, "");
  const args = `serve --endpoint ${s.endpoint} --cwd ${cwd} --pid-file ${s.pidFile}`;
  const scripts = new Set([path.join(path.dirname(libDir), "app-server-broker.mjs")]);
  try { scripts.add(path.join(path.dirname(fs.realpathSync(libDir)), "app-server-broker.mjs")); } catch { /* lexical only */ }
  for (const script of scripts) if (line === `${process.execPath} ${script} ${args}`) return true;
  return false;
}

async function waitGone(pid, group, ms) {
  const gone = () => {
    const r = running(pid);
    return r !== null && !r.leader && !(group && r.group);
  };
  const end = Date.now() + ms; // wall clock: each probe forks ps
  while (Date.now() < end) {
    if (gone()) return true;
    await sleep(100);
  }
  return gone();
}

// A clear interrupted between its rename and its unlink/link leaves the registration
// under broker.json.busdriver-reap-<random> (see the clear below). Every helper holds
// the per-workspace lock taken by its launcher, so any sidecar seen here belongs to a
// helper that died: put the newest back (link never overwrites a newer broker.json)
// before anything is read, so no registration is ever lost to an interrupted clear.
function restoreSidecar() {
  const dir = path.dirname(file);
  const prefix = `${path.basename(file)}.busdriver-reap-`;
  let names;
  try { names = fs.readdirSync(dir).filter((n) => n.startsWith(prefix)); } catch { return; }
  let best = null;
  for (const n of names) {
    try {
      const st = fs.lstatSync(path.join(dir, n));
      if (st.isFile() && st.uid === process.getuid() && (!best || st.mtimeMs > best.mtimeMs)) {
        best = { p: path.join(dir, n), mtimeMs: st.mtimeMs };
      }
    } catch { /* gone */ }
  }
  if (!best) return;
  try {
    fs.linkSync(best.p, file);
    fs.unlinkSync(best.p);
  } catch (e) {
    if (e.code !== "EEXIST") say(`could not restore ${best.p} (${e.code}); it is kept`);
  }
}
restoreSidecar();

let post;
try {
  post = readReg();
} catch (e) {
  // Unreadable is not "nothing to do": a reap reports failure, so its caller keeps the
  // watchdog hand-off for a later attempt instead of treating the broker as dealt with.
  say(`${e.message} — left alone`);
  process.exit(1);
}
if (mode === "snapshot") {
  process.stdout.write(`${post.fp}\n`);
  process.exit(0);
}
if (mode !== "reap" || !/^(absent|[0-9a-f]{64})$/.test(pre ?? "")) {
  say("bad invocation");
  process.exit(2);
}

if (post.fp === "absent" || post.fp === pre) process.exit(0);
const s = shape(post);
if (!s) {
  say(`${file} is not a broker registration this review can prove it made — left alone`);
  process.exit(0);
}

// Proven identity (checked while it is still running) licenses EVERYTHING that
// follows, the protocol request included: a well-shaped registration can still name
// the live broker of another workspace (same user, same /tmp), and broker/shutdown alone
// would stop it. Unproven means untouched — process, endpoint and files alike.
// Liveness is zombie-aware (running(), not kill(pid, 0)): an exited broker its parent
// has not reaped yet is gone, and must not read as a live broker that failed identity.
// A live group behind a dead leader still counts as running, so that case is reported.
const r0 = running(s.pid);
const live = r0 === null ? alive(s.pid) : (r0.leader || r0.group);
if (!live || !isThisBroker(s)) {
  say(`pid ${s.pid} is not running as the broker ${file} describes — left alone`);
  process.exit(live ? 1 : 0);
}
await Promise.race([life.sendBrokerShutdown(s.endpoint), sleep(5000)]);
let gone = await waitGone(s.pid, true, 5000);
// Still running after broker/shutdown: one SIGKILL to the whole group, sent only
// while its leader is STILL provably this broker (proven again right now — seconds
// have passed, and a freed pid can be reused). kill(-pgid) reaches every member at
// once, so no member ever has to be signalled on the strength of an old
// observation; there is deliberately no TERM-then-KILL ladder, whose second step
// would have to trust a leader that may be gone. broker/shutdown was the graceful
// path. A group that outlives its leader without that proof is left, registration
// kept.
if (!gone && alive(s.pid) && isThisBroker(s)) {
  signalOk(-s.pid, "SIGKILL");
  gone = await waitGone(s.pid, true, 3000);
}
if (!gone) {
  say(`broker pid ${s.pid} (or its process group) did not stop; its registration ${file} is kept`);
  process.exit(1);
}

life.teardownBrokerSession({
  endpoint: s.endpoint, pidFile: s.pidFile, logFile: s.logFile,
  sessionDir: s.sessionDir, pid: s.pid, killProcess: null
});
// Remove the registration only if it is still the one we proved — NOT the plugin
// clearBrokerSession, whose check-then-unlink would delete a replacement another
// review wrote in between and leave that broker unregistered for good. Rename is
// atomic, so what we inspect is exactly what we took; anything else goes back via
// link(), which never overwrites a registration written after the rename. A
// registration already changed when we get here is never taken at all (checked just
// before the rename). Other helpers cannot look in meanwhile — they wait on the
// launcher lock — and a sidecar this process leaves by dying is restored by the next.
// Random suffix: rename overwrites its destination, so the name must never be one a
// kept (unrestorable) registration from an earlier run could already hold.
const taken = `${file}.busdriver-reap-${crypto.randomBytes(12).toString("hex")}`;
let took = false;
let before;
try { before = readReg().fp; } catch { before = null; }
if (before === post.fp) {
  try { fs.renameSync(file, taken); took = true; } catch { took = false; }
}
if (took) {
  let same = false;
  try { same = readReg(taken).fp === post.fp; } catch { same = false; }
  let restored = same;
  if (!same) {
    try { fs.linkSync(taken, file); restored = true; } catch (e) {
      // Not proven ours and not put back: never delete it — leave it where it is.
      say(`${file} changed while being cleared and could not be restored (${e.code}); it is kept as ${taken}`);
    }
  }
  if (restored) fs.unlinkSync(taken);
}
process.exit(0);
'

# Launcher for the helper: arm the wall-clock alarm, then take this workspace's
# broker lock and exec node holding it. Every snapshot and reap in one workspace —
# the review's own, a concurrent review's, the orphan watchdog's — therefore runs one
# at a time, so none can look at broker.json while another has it moved aside. The
# lock is an flock on a file under the operator home (HOME is the password-DB home the
# allowlist sets — not /tmp, where another user could pre-create it); the kernel drops
# it when the holder exits, and the alarm armed first bounds both the wait for it and
# any holder, so a wedged helper frees it within its own 30s. The key is the realpath
# of the git toplevel (else the cwd), as the plugin keys its state.
# shellcheck disable=SC2016 # perl body is single-quoted on purpose
_BD_CODEX_BROKER_PL='
use strict;
use Fcntl qw(:DEFAULT :flock F_GETFD F_SETFD FD_CLOEXEC);
use Cwd qw(realpath getcwd);
use Digest::SHA qw(sha256_hex);
use File::Path qw(make_path);
alarm shift @ARGV;
my $top = `git rev-parse --show-toplevel 2>/dev/null`;
chomp $top;
$top = getcwd() unless $? == 0 && length $top;
my $key = sha256_hex(realpath($top) // $top);
my $dir = "$ENV{HOME}/.claude/busdriver-broker-locks";
make_path($dir, { mode => 0700 });
sysopen(my $fh, "$dir/$key.lock", O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0600) or exit 126;
my @st = stat($fh);
exit 126 unless @st && -f _ && $st[4] == $<;
flock($fh, LOCK_EX) or exit 126;
my $fl = fcntl($fh, F_GETFD, 0) or exit 126;
fcntl($fh, F_SETFD, $fl & ~FD_CLOEXEC) or exit 126;
exec { $ARGV[0] } @ARGV or exit 127;
'

# _bd_codex_broker_env <review-PATH> <cmd> [args...]
# Runs <cmd> under the SAME allowlist `_portable_timeout --review` gives the
# companion (HOME = password-DB operator home, PATH sanitized as for --review
# node, GIT_NO_REPLACE_OBJECTS, TERM, LANG — nothing else, so no TMPDIR and no
# CLAUDE_PLUGIN_DATA), in the caller's cwd. Keep the two in step: a divergence
# here resolves a different broker.json and the teardown silently finds nothing.
_bd_codex_broker_env() {
  _BCBE_HOME="$(_trusted_operator_home)" || _BCBE_HOME=
  _BCBE_PATH="$(_sanitize_ambient_review_path "${1-}")" || _BCBE_PATH=
  if [[ -z "$_BCBE_HOME" || "$_BCBE_HOME" != /* || -z "$_BCBE_PATH" || "${2-}" != /* ]]; then
    /usr/bin/printf '%s\n' "busdriver: codex broker teardown: cannot rebuild the review environment" >&2
    /usr/bin/false
  else
    LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' \
    DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' \
    DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' \
    DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' \
    /usr/bin/env -i \
      HOME="$_BCBE_HOME" \
      PATH="$_BCBE_PATH" \
      GIT_NO_REPLACE_OBJECTS=1 \
      TERM="${TERM:-dumb}" \
      LANG="${LANG:-C}" \
      "${@:2}"
  fi
}

# _bd_codex_broker <node-bin> <companion-path> <review-PATH> snapshot
# _bd_codex_broker <node-bin> <companion-path> <review-PATH> reap <fingerprint>
# snapshot prints `absent` or the sha256 of broker.json; reap shuts down the broker
# registered there iff its registration differs from <fingerprint> (see above).
_bd_codex_broker() {
  _BCB_LIB="${2%/*}/lib"
  if [[ "${1-}" != /* || "${2-}" != /* || ! -f "$_BCB_LIB/workspace.mjs" \
      || ! -f "$_BCB_LIB/state.mjs" || ! -f "$_BCB_LIB/broker-lifecycle.mjs" ]]; then
    /usr/bin/printf '%s\n' "busdriver: codex broker teardown: companion lib not found beside ${2-}" >&2
    /usr/bin/false
  else
    # Hard wall-clock bound: the JS guard timer cannot fire inside a synchronous call
    # (the plugin resolves the workspace with a blocking `git`), so arm SIGALRM before
    # exec — the pending alarm survives exec and its default action ends node. 30s, or
    # less when the caller sets _BD_CODEX_BROKER_ALARM (digits, 1-30) to fit a budget.
    _BCB_ALARM=30
    case "${_BD_CODEX_BROKER_ALARM:-}" in
      [1-9]|[12][0-9]|30) _BCB_ALARM="$_BD_CODEX_BROKER_ALARM" ;;
    esac
    # The alarm is armed only once perl runs, after the operator-home and PATH lookups
    # _bd_codex_broker_env does first. So the WHOLE helper runs as its own process group
    # under the same bound and is SIGKILLed as a group when it expires: nothing it waits
    # on can outlast the budget the caller gave it, or be left running after it. (Ticks,
    # not $SECONDS, whose whole-second steps could end a 1s bound almost at once.)
    (
      set -m
      _bd_codex_broker_env "${3-}" /usr/bin/perl -e "$_BD_CODEX_BROKER_PL" "$_BCB_ALARM" \
        "$1" --input-type=module -e "$_BD_CODEX_BROKER_JS" -- "$_BCB_LIB" "${@:4}" &
      _BCB_JOB=$!
      set +m
      _BCB_TICK=0
      while kill -0 -- "-$_BCB_JOB" 2>/dev/null && (( _BCB_TICK < _BCB_ALARM * 10 )); do
        /bin/sleep 0.1
        _BCB_TICK=$(( _BCB_TICK + 1 ))
      done
      if kill -0 -- "-$_BCB_JOB" 2>/dev/null; then
        kill -KILL -- "-$_BCB_JOB" 2>/dev/null || /usr/bin/true
      fi
      wait "$_BCB_JOB"
    )
  fi
}

_execute_codex() {
  # #803: no shadowable local; prompt stays in $1.
  _ECX_DURATION="${2:-1200}"
  # Defaults sized for codex rate-limit windows. At the default 3 retries the
  # backoff sequence is 30, 60, 120 seconds — ~3.5 min of waiting before
  # exhausting and falling back to builtin. From retry 2 onward (t≥90s) the
  # sequence clears OpenAI's per-minute (60s) window. The MOST IMPORTANT review
  # paths raise this to 5: blueprint-review and litmus PR mode both export
  # LITMUS_CODEX_RETRIES=5 (backoff 30,60,120,240,480) because those reviews are
  # the gate of record. Override via env vars for faster bail or longer patience.
  #
  # THE BACKOFF LADDER IS AN UPPER BOUND, NOT A SCHEDULE. Since the sequence is
  # budget-bounded (see the loop below), those sleeps only run while "$duration"
  # lasts — the 5-retry ladder cannot actually spend 15.5 min inside a 540s
  # LITMUS_TIMEOUT. That mostly preserves the intent it was sized for (#160):
  # rate-limited attempts FAIL FAST, so nearly the whole budget goes to sleeping
  # and 540s still outwaits the per-minute and per-5min windows. What it does cut
  # short is the pathological case — slow attempts that each burn most of the
  # timeout — which is precisely the case that used to overrun the caller's own
  # Bash `timeout` and get the whole call killed with no verdict. (That ceiling was
  # documented as a fixed 600s harness cap; it is not one — see #864.)
  # If a path genuinely needs to outwait an hourly quota, raise ITS duration
  # (LITMUS_TIMEOUT); raising retries alone can no longer buy wall-clock.
  _ECX_MAX_RETRIES="${LITMUS_CODEX_RETRIES:-3}"
  _ECX_RETRY_DELAY="${LITMUS_CODEX_RETRY_DELAY:-30}"
  # Reasoning effort. Unset (the default) = whatever the codex CLI's own config
  # says — deliberately NOT restated here, because a hardcoded claim about the
  # default drifts silently (#331). Set LITMUS_CODEX_EFFORT to pin a tier for a
  # run; it then applies to EVERY attempt, retries included. There is no effort
  # ladder: retries here fire on rate-limits/5xx/timeouts, which lowering
  # reasoning does not fix — it only makes the attempt that finally succeeds the
  # weakest one, on the gate-of-record review path.
  _ECX_CODEX_EFFORT="${LITMUS_CODEX_EFFORT:-}"

  # Validate env vars are non-negative integers
  # #803: single-exit latch
  _v=
  _ECX_RC=0
  # Globals in the caller's shell, which blueprint-review calls repeatedly: a stale 1
  # from an earlier direct-arm call would make a later companion PASS a write failure.
  _ECX_STAGE_FAILED=0
  _ECX_INTEGRITY_REFUSAL=0   # #815: a trust refusal in the loop — terminal, never BUILTIN_FALLBACK
  _ECX_STAGE_FILE=""
  for _v in "$_ECX_MAX_RETRIES" "$_ECX_RETRY_DELAY"; do
    case "$_v" in
      ''|*[!0-9]*)
        /usr/bin/printf '%s\n' "busdriver: LITMUS_CODEX_RETRIES and LITMUS_CODEX_RETRY_DELAY must be non-negative integers" >&2
        _ECX_RC=1
        ;;
    esac
  done

  # LITMUS_TIMEOUT is repo-injectable via a fork's settings.json `env` (#325),
  # so validate BEFORE any arithmetic touches it. See _validate_positive_duration
  # for the full rationale (shared with _run_review_with_retries).
  if [[ "$_ECX_RC" -eq 0 ]]; then
    if ! _ECX_DURATION=$(_validate_positive_duration "codex review" "$_ECX_DURATION"); then
      _ECX_RC=1
    fi
  fi

  case "$_ECX_CODEX_EFFORT" in
    ''|minimal|low|medium|high|xhigh) ;;
    *)
      /usr/bin/printf '%s\n' "busdriver: LITMUS_CODEX_EFFORT must be one of: minimal|low|medium|high|xhigh (got: $_ECX_CODEX_EFFORT)" >&2
      _ECX_RC=1
      ;;
  esac

  if [[ "$_ECX_RC" -ne 0 ]]; then
    _bd_exit_as "$_ECX_RC"
  else

  # #803: disk-fresh dual companion probe; ignore preexisting _CODEX_COMPANION.
  #
  # The refusal must DENY the next block its input, not merely print. `_bd_exit_as`
  # sets $? and nothing else (a bare `return` is shadowable), so this `if ... fi`
  # falls through to the code below it. The downstream `_bd803_verify_review_lib_bytes`
  # happens to catch every reachable case today, so this is not exploitable here as
  # written — but an inert refusal is one relaxed downstream check away from becoming
  # a dispatch, and a since-removed sibling arm had exactly that shape and WAS
  # exploitable. Route the staging status into _bd803_cc_lib so the existing guard
  # below refuses on its own terms.
  _bd803_stage_rc=0
  _bd803_ensure_staged_lib || _bd803_stage_rc=1
  if [[ "$_bd803_stage_rc" -ne 0 ]]; then
    /usr/bin/printf '%s\n' "busdriver: review lib pin unavailable — refusing codex dispatch." >&2
    _bd_exit_as 1
    _bd803_cc_lib=
  else
    _bd803_cc_lib="${_BD803_REVIEW_LIB_STAGED:-}"
  fi
  case "$_bd803_cc_lib" in *$'\n'*) _bd803_cc_lib= ;; esac
  if [[ -z "$_bd803_cc_lib" || ! -f "$_bd803_cc_lib" ]]; then
    /usr/bin/printf '%s\n' "busdriver: review lib pin unavailable — refusing codex dispatch." >&2
    _bd_exit_as 1
  elif ! _bd803_verify_review_lib_bytes; then
    /usr/bin/printf "%s\n" "busdriver: review lib bytes changed since trusted load — refusing codex dispatch." >&2
    _bd_exit_as 1
  else
  # #803: exec copy once — retries reuse this path (do not re-resolve BASH_SOURCE).
  #
  # TRUST BOUNDARY of the dual companion re-check — state it, because the shape
  # invites a stronger reading. What the two disk-fresh resolutions bind is the
  # PATHNAME's provenance: a poisoned parent `_CODEX_COMPANION` is never trusted,
  # the answer is recomputed in a clean child, and it must still land under the
  # password-DB operator home's plugin cache, physicalized and outside every git
  # checkout (see `_resolve_codex_companion`). What they do NOT bind is the BYTES:
  # node reopens that pathname later, so a writer who can swap the file in that
  # cache between the check and the open executes unverified JavaScript. That
  # writer is out of #803's threat model by construction — #803 is a poisoned
  # ENVIRONMENT and a hostile reviewed CHECKOUT, and anyone holding write access
  # to the operator's own plugin cache has already defeated every trusted-home
  # anchor in this file, the codex binary included. Byte-binding is not available
  # here either: the companion is an ESM entry point that resolves its imports
  # relative to its real directory, so staging a copy (the technique used for the
  # review lib) breaks the module graph. Residual, accepted, deliberately not
  # papered over.
  _bd803_cc_a=
  _bd803_cc_b=
  if [[ -n "${_bd803_cc_lib:-}" && -f "$_bd803_cc_lib" ]]; then
    _bd803_cc_a="$(_bd803_bash_staged_lib --print-trusted-companion)" || _bd803_cc_a=
    _bd803_cc_b="$(_bd803_bash_staged_lib --print-trusted-companion)" || _bd803_cc_b=
  fi
  if [[ -z "${_bd803_cc_a:-}" || "$_bd803_cc_a" == "none" || "$_bd803_cc_a" != /* \
      || -z "${_bd803_cc_b:-}" || "$_bd803_cc_a" != "$_bd803_cc_b" ]]; then
    _bd803_cc_a=
    _bd803_cc_b=
  fi
  # #789: pin reviewer binary once (no bare-name PATH re-walk).
  _bd_codex_bin=""
  if [[ -n "${_BD_CODEX_PINNED_BIN:-}" ]]; then
    _bd_codex_bin="$_BD_CODEX_PINNED_BIN"
  else
    _bd_codex_bin="$(_resolve_trusted_cli_bin codex)"
  fi
  if [[ -z "$_bd_codex_bin" ]]; then
               /usr/bin/printf '%s\n' "busdriver: codex is missing or resolves inside the reviewed checkout — refusing review dispatch." >&2
    # #803: no shadowable `return` after refusal — BASH_FUNC_return%% would reset status to 0.
    _bd_exit_as 1
  else

  # Companion arm only: pre-buffer the prompt to a NAMED file, completely, before any
  # reviewer starts. The companion reads it via --prompt-file instead of fd 0: its
  # stdin reader (lib/fs.mjs readStdinIfPiped → fs.readFileSync(0, ...)) throws
  # "EAGAIN: resource temporarily unavailable, read" when fd 0 has O_NONBLOCK set
  # — a stable condition under Claude Code's Bash tool that retry+backoff cannot
  # clear. The direct `codex exec -` arm never names its prompt: each attempt
  # stages it on an unlinked inode (see the direct branch in the loop), so an
  # interrupted review leaves nothing behind under any caller (#931).
  # #928: never hand the prompt to ONE exec argument — Linux caps a single argv
  # string at MAX_ARG_STRLEN (131072 B), so `/usr/bin/printf '%s' "$1"` died with
  # E2BIG on large diffs. _bd_emit_chunked fails on the first short write, so a
  # partial file is removed here and never dispatched. `>|` because mktemp already
  # created the file and a caller's `set -C` would refuse `>`.
  # A runner-owned path (see _BD_CODEX_PROMPT_FILE) is used only under the same guards
  # as the broker hand-off; otherwise mktemp, as before.
  # Reaching the loop with it non-empty means "staged by THIS call" (a failure here
  # never reaches the loop) — the arm-switch guards rely on that, so it is reset
  # even when the companion arm is not taken.
  _ECX_PROMPT_FILE=""
  if [[ -n "${_bd803_cc_a:-}" ]] && _resolve_trusted_cli_bin node >/dev/null; then
  if [[ -n "${_BD_CODEX_PROMPT_FILE:-}" && "$_BD_CODEX_PROMPT_FILE" == /* && -f "$_BD_CODEX_PROMPT_FILE" \
        && ! -L "$_BD_CODEX_PROMPT_FILE" && -O "$_BD_CODEX_PROMPT_FILE" ]]; then
    _ECX_PROMPT_FILE="$_BD_CODEX_PROMPT_FILE"
  else
    _ECX_PROMPT_FILE=$(/usr/bin/mktemp -t codex-prompt 2>/dev/null) || _ECX_PROMPT_FILE=$(/usr/bin/mktemp 2>/dev/null) || _ECX_PROMPT_FILE=""
  fi
  if [[ -z "$_ECX_PROMPT_FILE" || ! -f "$_ECX_PROMPT_FILE" ]]; then
    /usr/bin/printf '%s\n' "busdriver: failed to create temp file for codex prompt" >&2
    _ECX_RC=1
  elif ! _bd_emit_chunked "$1" >| "$_ECX_PROMPT_FILE"; then
    /bin/rm -f "$_ECX_PROMPT_FILE"
    /usr/bin/printf '%s\n' "busdriver: failed to write codex prompt to temp file" >&2
    _ECX_RC=1
  fi
  fi

  if [[ "$_ECX_RC" -ne 0 ]]; then
    _bd_exit_as "$_ECX_RC"
  else

  _ECX_ATTEMPT=0
  _ECX_EXIT_CODE=0
  _ECX_OUTPUT=""
  _ECX_TIMED_OUT=0           # a single full-duration timeout (not retried) exits 124
  _ECX_VIA_COMPANION=0       # the last attempt went through the companion (#1024 hang hint)
  # #901: broker.json fingerprint taken before the FIRST companion dispatch (once —
  # a retry that reuses the broker attempt 1 started must not see it as pre-existing),
  # plus the node/companion/PATH it was taken with, so the teardown after the loop
  # resolves the same registration.
  _ECX_BROKER_SNAP=0
  _ECX_BROKER_PRE=
  _ECX_BROKER_NODE=
  _ECX_BROKER_CC=
  _ECX_BROKER_DISP=
  _ECX_BROKER_T0=
  _BD_CODEX_BROKER_ALARM=
  _ECX_BROKER_DT=
  # The WHOLE retry sequence — every attempt PLUS all backoff sleeps — is bounded
  # to ~"$duration" plus the last attempt's kill grace ($_BD_PT_KILL_AFTER). Unlike
  # _run_review_with_retries (#839) it does not reserve that grace, because the
  # timeout classification below keys on _ECX_REMAINING == _ECX_DURATION. Each
  # attempt's timeout is the REMAINING budget (equal to "$duration" on the first),
  # and each backoff is capped to the _ECX_REMAINING budget so the sleep itself cannot
  # overrun. Before this, EVERY attempt got the full "$duration" — at the PR
  # path's 5 retries that is up to 6x the timeout of wall-clock, which overruns
  # whatever `timeout` the caller gave the Bash tool and gets the call killed with
  # no verdict. (Pre-#864 this comment named a fixed 600s harness cap, and a pinned
  # xhigh lead that lengthened every attempt; neither is in play now.)
  _ECX_START=; _ECX_NOW=; _ECX_REMAINING=; _ECX_CAP=; _ECX_STAGE_T0=; _ECX_STAGE_DT=
  _ECX_START=$(/bin/date +%s)

  _ECX_DONE=0
  while [[ "$_ECX_ATTEMPT" -le "$_ECX_MAX_RETRIES" && "$_ECX_DONE" -eq 0 ]]; do
    if [[ -n "${_bd803_cc_lib:-}" && -f "$_bd803_cc_lib" ]] && ! _bd803_verify_review_lib_bytes; then
      /usr/bin/printf '%s\n' "busdriver: review lib bytes changed since trusted load — refusing codex dispatch." >&2
      _ECX_EXIT_CODE=1
      _ECX_INTEGRITY_REFUSAL=1
      _ECX_DONE=1
      continue
    fi
    # Budget gate + backoff FIRST, before the per-attempt state resets below — the
    # bail-outs here must still see the PREVIOUS attempt's exit_code.
    if [[ "$_ECX_ATTEMPT" -eq 0 ]]; then
      # The FIRST attempt always runs with the full budget — set it directly (not
      # via _ECX_NOW-_ECX_START) so a sub-second clock tick can never zero it out and skip
      # the only invocation. Only RETRIES are budget-gated.
      _ECX_REMAINING="$_ECX_DURATION"
    else
      _ECX_NOW=$(/bin/date +%s); _ECX_REMAINING=$(( _ECX_DURATION - (_ECX_NOW - _ECX_START) ))
      # A retry needs budget for the backoff PLUS at least a 1s attempt; if the
      # _ECX_REMAINING budget can't fund a 1s attempt, escalate _ECX_NOW instead of
      # sleeping the rest of the budget away for a retry that can't run.
      if [[ "$_ECX_REMAINING" -le 1 ]]; then
        /usr/bin/printf '%s\n' "⟳ Codex: retry budget (${_ECX_DURATION}s) spent — falling back" >&2
        # Budget exhaustion is a CLI FAILURE, not a real timeout — use a generic
        # non-zero (1), never 124, so callers don't trip their timeout/split path.
        [[ "$_ECX_EXIT_CODE" -eq 0 ]] && _ECX_EXIT_CODE=1
        _ECX_DONE=1
      else
      # Cap backoff to leave >= 1s for the attempt — never sleep the whole budget.
      _ECX_CAP=$(( _ECX_REMAINING - 1 ))
      [[ "$_ECX_RETRY_DELAY" -gt "$_ECX_CAP" ]] && _ECX_RETRY_DELAY="$_ECX_CAP"
      if [[ "$_ECX_RETRY_DELAY" -gt 0 ]]; then
        /usr/bin/printf '%s\n' "⟳ Codex retry $_ECX_ATTEMPT/$_ECX_MAX_RETRIES (waiting ${_ECX_RETRY_DELAY}s)..." >&2
        /bin/sleep "$_ECX_RETRY_DELAY"
      fi
      # Exponential backoff: double delay each retry
      _ECX_RETRY_DELAY=$((_ECX_RETRY_DELAY * 2))
      _ECX_NOW=$(/bin/date +%s); _ECX_REMAINING=$(( _ECX_DURATION - (_ECX_NOW - _ECX_START) ))
      if [[ "$_ECX_REMAINING" -le 0 ]]; then
        /usr/bin/printf '%s\n' "⟳ Codex: retry budget (${_ECX_DURATION}s) spent — falling back" >&2
        [[ "$_ECX_EXIT_CODE" -eq 0 ]] && _ECX_EXIT_CODE=1
        _ECX_DONE=1
      fi
      fi
    fi

    if [[ "$_ECX_DONE" -eq 0 ]]; then
    _ECX_EXIT_CODE=0
    _ECX_OUTPUT=""
    _ECX_VIA_COMPANION=0
    _ECX_EFFORT_ARGS=()
    if [[ -n "$_ECX_CODEX_EFFORT" ]]; then
      _ECX_EFFORT_ARGS=(--effort "$_ECX_CODEX_EFFORT")
    fi

    if [[ -n "${_bd803_cc_a:-}" ]] && _resolve_trusted_cli_bin node >/dev/null; then
      # Use official plugin's app-server protocol via --prompt-file — see the
      # pre-loop comment for the EAGAIN background. Omit --json to get raw
      # review output (--json wraps in an envelope that breaks downstream
      # extract_review_json.py parsing).
      # ${_ECX_EFFORT_ARGS[@]+...} guards against "unbound variable" when array is
      # empty under set -u (macOS bash 3.2).
      _bd_node_bin=""
      if [[ -z "$_ECX_PROMPT_FILE" ]]; then
        # node appeared after the pre-loop block, so nothing was staged for the
        # companion. A staging failure (rc 1), never --prompt-file "" (which the
        # companion treats as absent and then reads inherited stdin).
        /usr/bin/printf "%s\n" "busdriver: no staged codex prompt file for companion dispatch (arm switched mid-review) — refusing companion dispatch." >&2
        _ECX_STAGE_FAILED=1
        _ECX_DONE=1
      else
      _bd_node_bin="$(_resolve_trusted_cli_bin node)" || _bd_node_bin=""
      if [[ -z "$_bd_node_bin" ]]; then
        /usr/bin/printf "%s\n" "busdriver: node is missing or resolves inside the reviewed checkout — refusing companion dispatch." >&2
        [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
        _ECX_EXIT_CODE=1
        _ECX_INTEGRITY_REFUSAL=1
        _ECX_DONE=1
      else
      # #803: dual disk-fresh companion pins; never parent _CODEX_COMPANION.
      # Binds the pathname's provenance, not the bytes node later opens — see the
      # TRUST BOUNDARY note at the first dual re-check above for the residual.
      _bd803_cc_a=
      _bd803_cc_b=
      if [[ -n "${_bd803_cc_lib:-}" && -f "$_bd803_cc_lib" ]]; then
        _bd803_cc_a="$(_bd803_bash_staged_lib --print-trusted-companion)" || _bd803_cc_a=
        _bd803_cc_b="$(_bd803_bash_staged_lib --print-trusted-companion)" || _bd803_cc_b=
      fi
      if [[ -z "${_bd803_cc_a:-}" || "$_bd803_cc_a" == "none" || "$_bd803_cc_a" != /* \
          || -z "${_bd803_cc_b:-}" || "$_bd803_cc_a" != "$_bd803_cc_b" ]]; then
        /usr/bin/printf "%s\n" "busdriver: codex companion unresolved after dual re-check — refusing companion dispatch." >&2
        [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
        _ECX_EXIT_CODE=1
        _ECX_INTEGRITY_REFUSAL=1
        _ECX_DONE=1
      else
      _bd803_cc_disp=
      if [[ -n "${_bd803_cc_lib:-}" && -f "$_bd803_cc_lib" && -n "${_bd_codex_bin:-}" ]]; then
        _bd803_cc_disp="$(_bd803_bash_staged_lib_ambient --print-review-dispatch-path "$_bd_codex_bin" codex)" || _bd803_cc_disp=
      fi
      if [[ -z "${_bd803_cc_disp:-}" ]]; then
        /usr/bin/printf "%s\n" "busdriver: cannot build disk-fresh companion dispatch PATH — refusing companion dispatch." >&2
        [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
        _ECX_EXIT_CODE=1
        _ECX_INTEGRITY_REFUSAL=1
        _ECX_DONE=1
      else
      if [[ "$_ECX_BROKER_SNAP" -eq 0 ]]; then
        # The snapshot (bounded at 30s, normally well under 1s) is charged to this
        # attempt's window, so the retry loop stays inside its duration.
        _ECX_BROKER_T0=$(/bin/date +%s)
        _ECX_BROKER_SNAP=1
        _ECX_BROKER_NODE="$_bd_node_bin"
        _ECX_BROKER_CC="$_bd803_cc_a"
        _ECX_BROKER_DISP="$_bd803_cc_disp"
        # Bounded by what is left of this attempt's window (leaving it at least 1s), so
        # a stalled snapshot can never push the loop past its duration; a window too
        # short to afford one means no snapshot, hence no teardown — never an overrun.
        _BD_CODEX_BROKER_ALARM=30
        if [[ "$_ECX_REMAINING" -le 30 ]]; then
          _BD_CODEX_BROKER_ALARM=$(( _ECX_REMAINING - 1 ))
        fi
        _ECX_BROKER_PRE=
        if [[ "$_BD_CODEX_BROKER_ALARM" -ge 1 ]]; then
          _ECX_BROKER_PRE="$(_bd_codex_broker "$_bd_node_bin" "$_bd803_cc_a" "$_bd803_cc_disp" snapshot)" || _ECX_BROKER_PRE=
        fi
        _BD_CODEX_BROKER_ALARM=
        [[ "$_ECX_BROKER_PRE" =~ ^(absent|[0-9a-f]{64})$ ]] || _ECX_BROKER_PRE=
        # Charge the snapshot to the budget. A 1s charge is date's whole-second
        # resolution (a sub-second snapshot straddling a tick), so it must not disturb
        # the full-window test below (_ECX_REMAINING == _ECX_DURATION means "this
        # attempt had the whole window"): the window and the attempt shrink by the same
        # second, and the start moves by it so a later retry does not count it twice.
        # A charge of 2s or more means the snapshot really ate into the window (e.g. it
        # waited on the workspace lock): only the attempt shrinks, so a timeout of that
        # truncated attempt is classified as budget exhaustion, never as a genuine
        # full-duration timeout.
        _ECX_BROKER_DT=$(( $(/bin/date +%s) - _ECX_BROKER_T0 ))
        if [[ "$_ECX_BROKER_DT" -gt 1 ]]; then
          _ECX_REMAINING=$(( _ECX_REMAINING - _ECX_BROKER_DT ))
          [[ "$_ECX_REMAINING" -ge 1 ]] || _ECX_REMAINING=1
        elif [[ "$_ECX_BROKER_DT" -gt 0 ]]; then
          _ECX_DURATION=$(( _ECX_DURATION - _ECX_BROKER_DT ))
          _ECX_REMAINING=$(( _ECX_REMAINING - _ECX_BROKER_DT ))
          _ECX_START=$(( _ECX_START + _ECX_BROKER_DT ))
          [[ "$_ECX_DURATION" -ge 1 ]] || _ECX_DURATION=1
          [[ "$_ECX_REMAINING" -ge 1 ]] || _ECX_REMAINING=1
        fi
        # Hand the reap's inputs to the litmus orphan watchdog, which outlives a
        # SIGKILLed runner (see _BD_BROKER_HANDOFF). Only into the private, empty,
        # regular file the runner created — never a path from anywhere else.
        if [[ -n "$_ECX_BROKER_PRE" && -n "${_BD_BROKER_HANDOFF:-}" && "$_BD_BROKER_HANDOFF" == /* \
            && -f "$_BD_BROKER_HANDOFF" && ! -L "$_BD_BROKER_HANDOFF" && -O "$_BD_BROKER_HANDOFF" \
            && ! -s "$_BD_BROKER_HANDOFF" ]]; then
          if ! /usr/bin/printf '%s\n' "$_bd_node_bin" "$_bd803_cc_a" "$_bd803_cc_disp" "$_ECX_BROKER_PRE" > "$_BD_BROKER_HANDOFF"; then
            /usr/bin/printf '%s\n' "busdriver: could not hand the broker teardown to the review watchdog" >&2
          fi
        fi
      fi
      _ECX_VIA_COMPANION=1
      _ECX_OUTPUT=$(BD803_REVIEW_LIB="${_bd803_cc_lib}" PATH="$_bd803_cc_disp" _portable_timeout --review node "$_ECX_REMAINING" "$_bd_node_bin" "$_bd803_cc_a" task --prompt-file "$_ECX_PROMPT_FILE" ${_ECX_EFFORT_ARGS[@]+"${_ECX_EFFORT_ARGS[@]}"} 2>&1) || _ECX_EXIT_CODE=$?
      fi
      fi
      fi
      fi
    else
      # Fallback: direct CLI invocation
      _ECX_CONFIG_ARGS=()
      if [[ -n "$_ECX_CODEX_EFFORT" ]]; then
        _ECX_CONFIG_ARGS=(-c "model_reasoning_effort=\"$_ECX_CODEX_EFFORT\"")
      fi
      # #931: the prompt never exists under a path name on this arm. Each attempt
      # stages it on a fresh inode whose name is unlinked BEFORE anything is written,
      # read back through a second fd (own offset, still 0) — so a killed review,
      # under any caller and any signal, leaves at most an EMPTY mktemp file, and only
      # in the instant between mktemp and the group's open. Any staging failure sets
      # the flag, dispatches nothing, and is never retried (the post-loop arm returns 1).
      _ECX_STAGE_FAILED=1
      _ECX_STAGE_FILE=""
      _ECX_STAGE_T0=$(/bin/date +%s)
      if [[ -n "$_ECX_PROMPT_FILE" ]]; then
        # node vanished after the companion was staged: never let a named prompt
        # coexist with a direct review. Cleared only once the name is proven gone.
        /bin/rm -f "$_ECX_PROMPT_FILE"
        [[ ! -e "$_ECX_PROMPT_FILE" && ! -L "$_ECX_PROMPT_FILE" ]] && _ECX_PROMPT_FILE=""
      fi
      if [[ -z "$_ECX_PROMPT_FILE" ]]; then
        _ECX_STAGE_FILE=$(/usr/bin/mktemp -t codex-prompt 2>/dev/null) || _ECX_STAGE_FILE=$(/usr/bin/mktemp 2>/dev/null) || _ECX_STAGE_FILE=""
      fi
      if [[ -n "$_ECX_STAGE_FILE" && -f "$_ECX_STAGE_FILE" ]]; then
        # Scoped fds, like the review-lib pin — but `|| :`, never that pin's `exit`:
        # the flag is the staging verdict and the dispatch records its own status.
        # shellcheck disable=SC2094 # fd 4 writes, fd 5 reads back the same inode: on purpose
        {
          /bin/rm -f "$_ECX_STAGE_FILE"
          if [[ ! -e "$_ECX_STAGE_FILE" && ! -L "$_ECX_STAGE_FILE" ]] && _bd_emit_chunked "$1" >&4; then
            _ECX_STAGE_FAILED=0
            # Charge the staging to the budget exactly as the broker snapshot does: a
            # 1s charge is date's resolution and moves the window with the attempt (so
            # the full-window timeout test still holds); 2s or more shrinks the attempt.
            _ECX_STAGE_DT=$(( $(/bin/date +%s) - _ECX_STAGE_T0 ))
            if [[ "$_ECX_STAGE_DT" -gt 1 ]]; then
              _ECX_REMAINING=$(( _ECX_REMAINING - _ECX_STAGE_DT ))
              [[ "$_ECX_REMAINING" -ge 1 ]] || _ECX_REMAINING=1
            elif [[ "$_ECX_STAGE_DT" -gt 0 ]]; then
              _ECX_DURATION=$(( _ECX_DURATION - _ECX_STAGE_DT ))
              _ECX_REMAINING=$(( _ECX_REMAINING - _ECX_STAGE_DT ))
              _ECX_START=$(( _ECX_START + _ECX_STAGE_DT ))
              [[ "$_ECX_DURATION" -ge 1 ]] || _ECX_DURATION=1
              [[ "$_ECX_REMAINING" -ge 1 ]] || _ECX_REMAINING=1
            fi
            _ECX_OUTPUT=$(BD803_REVIEW_LIB="${_bd803_cc_lib}" PATH="$(_review_dispatch_path "$_bd_codex_bin" codex)" _portable_timeout --review codex "$_ECX_REMAINING" "$_bd_codex_bin" exec -s read-only ${_ECX_CONFIG_ARGS[@]+"${_ECX_CONFIG_ARGS[@]}"} - <&5 4>&- 5<&- 2>&1) || _ECX_EXIT_CODE=$?
          fi
        } 5<"$_ECX_STAGE_FILE" 4>|"$_ECX_STAGE_FILE" || :
      fi
      # Covers a failed group open, where the body (and its unlink) never ran.
      [[ -n "$_ECX_STAGE_FILE" ]] && /bin/rm -f "$_ECX_STAGE_FILE"
      # Marked here, after the group: a failed open never runs the body.
      [[ "$_ECX_STAGE_FAILED" -eq 1 ]] && _ECX_DONE=1
    fi

    # #1141: the child launcher refused (`_portable_timeout --review`'s own trust checks), so
    # no reviewer ran. Same verdict as the in-loop refusals above (#815): terminal, never
    # BUILTIN_FALLBACK. Its reason was captured with the output; surface it here.
    if [[ "$_ECX_EXIT_CODE" -eq "$_BD_PT_REFUSED" ]]; then
      /usr/bin/printf '%s\n' "$_ECX_OUTPUT" >&2
      _ECX_EXIT_CODE=1
      _ECX_INTEGRITY_REFUSAL=1
      _ECX_DONE=1
    fi

    # Success — a clean exit WITH a real review payload. An exit-0 that is empty
    # or only a bare transient notice (a network/5xx envelope the companion
    # emitted while still exiting 0) is NOT a review; fall through to the
    # retry path, mirroring _run_review_with_retries and dispatch_one.
    if [[ "$_ECX_EXIT_CODE" -eq 0 && -n "$_ECX_OUTPUT" ]] && ! _is_bare_transient_notice "$_ECX_OUTPUT"; then
      _ECX_DONE=1
    fi

    # Timeout (124) — retrying burns the whole window again, so don't.
    #
    # Classify a 124 by the window the attempt was actually GRANTED, not by its
    # attempt index. An attempt that ran with the FULL "$duration" timed out
    # honestly — Codex couldn't finish in the configured window — so preserve
    # the timeout signal: the caller sees exit 124 and correctly reads "split the
    # diff". An
    # attempt granted only a TRUNCATED "$_ECX_REMAINING" (the budget is shared across
    # every attempt plus every backoff sleep) hit the shared budget, not a real
    # Codex limit: treat it as budget exhaustion — NOT _ECX_TIMED_OUT, so it
    # falls through to BUILTIN_FALLBACK
    # (return 3) rather than a misleading "genuine timeout" exit 124.
    #
    # Keying on `_ECX_REMAINING == duration` rather than `attempt == 0` matters at
    # the edges: with LITMUS_CODEX_RETRY_DELAY=0 and a first attempt that fails
    # fast, date's 1s resolution can leave a RETRY holding the full window — and
    # that retry's 124 is a genuine timeout, which an attempt-index test would
    # have downgraded and silently discarded.
    if [[ "$_ECX_EXIT_CODE" -eq 124 ]]; then
      if [[ "$_ECX_REMAINING" -eq "$_ECX_DURATION" ]]; then
        _ECX_TIMED_OUT=1
      else
        /usr/bin/printf '%s\n' "⟳ Codex: retry timed out on truncated _ECX_REMAINING budget (${_ECX_REMAINING}s of ${_ECX_DURATION}s) — treating as budget exhaustion, not a genuine timeout" >&2
        _ECX_EXIT_CODE=1
      fi
      _ECX_DONE=1
    fi

    # Only retry on transient Codex service errors (network, API, rate-limit)
    # AND on non-blocking I/O races (EAGAIN). Script bugs (unbound variable,
    # syntax error, command not found) should not be retried.
    #
    # EAGAIN history: the primary historical trigger was the codex-companion
    # reading stdin via fs.readFileSync(0) under Claude Code's Bash tool,
    # where fd 0 has O_NONBLOCK set. That path is _ECX_NOW bypassed by writing the
    # prompt to a temp file and passing --prompt-file (see pre-loop block).
    # EAGAIN remains in the retry regex as defense-in-depth in case a future
    # codex version or codepath regresses. We match only the `EAGAIN` token
    # (not the phrase "resource temporarily unavailable") to avoid false-
    # positives on unrelated fork/thread exhaustion errors that share the
    # same strerror text.
    # Retry on transient service errors, OR on a clean exit that produced no real
    # review (empty, or a bare transient notice) — a flake, not a verdict.
    # #803: skip if _ECX_DONE=1 (the classifier must not override a finished attempt).
    if [[ "$_ECX_DONE" -eq 0 ]]; then
    if { [[ "$_ECX_EXIT_CODE" -eq 0 ]] && { [[ -z "$_ECX_OUTPUT" ]] || _is_bare_transient_notice "$_ECX_OUTPUT"; }; } \
       || /usr/bin/printf '%s' "$_ECX_OUTPUT" | _is_transient_cli_error; then
      _ECX_ATTEMPT=$((_ECX_ATTEMPT + 1))
    else
      _ECX_DONE=1
      /usr/bin/printf "%s\n" "⚠️  Codex failed with non-transient error (exit $_ECX_EXIT_CODE) — not retrying" >&2
    fi
    fi
    fi
  done

  # #901: shut down the broker this review's companion started (see
  # _bd_codex_broker). stdout is discarded — this function's stdout IS the review
  # the caller parses — and nothing here touches the exit code or output.
  # The reap is bounded (30s alarm in _bd_codex_broker) and runs OUTSIDE the retry
  # budget above, in the caller's cleanup headroom — the same place every other
  # post-review step runs.
  if [[ "$_ECX_BROKER_SNAP" -eq 1 ]]; then
    if [[ -z "$_ECX_BROKER_PRE" ]]; then
      /usr/bin/printf '%s\n' "busdriver: codex broker teardown skipped — no pre-review snapshot, so no broker can be proven this review's" >&2
    elif ! _bd_codex_broker "$_ECX_BROKER_NODE" "$_ECX_BROKER_CC" "$_ECX_BROKER_DISP" reap "$_ECX_BROKER_PRE" >/dev/null; then
      /usr/bin/printf '%s\n' "busdriver: codex broker teardown did not complete (see above)" >&2
    else
      # Done: withdraw the watchdog hand-off — only now, after a COMPLETED reap, so a
      # runner killed during the reap, or after one that had to keep a live broker,
      # still leaves the watchdog something to finish.
      if [[ -n "${_BD_BROKER_HANDOFF:-}" && -f "$_BD_BROKER_HANDOFF" && ! -L "$_BD_BROKER_HANDOFF" && -O "$_BD_BROKER_HANDOFF" ]]; then
        /usr/bin/printf '' > "$_BD_BROKER_HANDOFF"
      fi
    fi
  fi

  # A clean exit that never yielded a real review (empty, or a bare transient
  # notice, through exhaustion) is not success — promote it to a transient
  # failure so the builtin fallback below engages instead of returning a
  # blank PASS. Mirrors _run_review_with_retries' exhaustion guard.
  if [[ "$_ECX_EXIT_CODE" -eq 0 ]] && { [[ -z "$_ECX_OUTPUT" ]] || _is_bare_transient_notice "$_ECX_OUTPUT"; }; then
    _ECX_EXIT_CODE=1
  fi

  # A per-attempt staging failure (#931) — mktemp, the group's open, the unlink check,
  # the write, or an arm switch with nothing staged. Tested FIRST and as part of this
  # chain: the promotion above has already turned its exit 0 into 1, and the fallback
  # arm below would report BUILTIN_FALLBACK (3) for a review that was never dispatched.
  if [[ "$_ECX_STAGE_FAILED" -eq 1 ]]; then
    [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
    /usr/bin/printf '%s\n' "busdriver: failed to write codex prompt to temp file" >&2
    _bd_exit_as 1
  # #815: a trust refusal above (lib bytes, node, companion, dispatch PATH) already
  # printed why. It is terminal, not "codex unavailable": exit 3 would hand the
  # review to the builtin reviewer, which in commit mode can still mint the marker.
  elif [[ "$_ECX_INTEGRITY_REFUSAL" -eq 1 ]]; then
    [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
    _bd_exit_as 1
  # All retries exhausted, non-transient error, or a timeout — fall back to
  # builtin (or preserve the timeout signal).
  elif [[ "$_ECX_EXIT_CODE" -ne 0 ]]; then
    _ECX_ATTEMPTS_RUN=$(( _ECX_ATTEMPT > _ECX_MAX_RETRIES ? _ECX_MAX_RETRIES + 1 : _ECX_ATTEMPT + 1 ))
    # Surface codex's captured stderr/stdout so callers writing 2>&1 to a raw
    # log can diagnose the failure. Without this, only the wrapper's own
    # messages survive and the underlying cause is unrecoverable.
    if [[ -n "$_ECX_OUTPUT" ]]; then
      /usr/bin/printf '%s\n%s\n%s\n' \
        "----- codex output (exit $_ECX_EXIT_CODE) -----" \
        "$_ECX_OUTPUT" \
        "----- end codex output -----" >&2
    fi

    [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
    # #803: _bd_exit_as only sets its own status; if/else keeps 124 from falling to 3.
    if [[ "$_ECX_TIMED_OUT" -eq 1 ]]; then
      # #1024: a wedged app-server looks exactly like a slow review, and timeouts are
      # never retried, so say which one to rule out before anyone re-runs the gate.
      if [[ "$_ECX_VIA_COMPANION" -eq 1 ]]; then
        /usr/bin/printf '%s\n' \
          "⚠️  The codex companion (app-server) used its whole ${_ECX_DURATION}s window without a verdict." \
          "   This is either a review too large for the window, or a hung app-server — no verdict either way." \
          "   To tell them apart, run a one-line prompt through 'codex exec': if that answers in seconds, the app-server path is" \
          "   stuck. Check ~/.codex/config.toml (a service_tier=\"fast\" hang was measured in #1024), then stop stale companion brokers." >&2
      fi
      /usr/bin/printf '%s' "$_ECX_OUTPUT"
      _bd_exit_as 124
    else
      /usr/bin/printf "%s\n" "⚠️  Codex failed after ${_ECX_ATTEMPTS_RUN} attempt(s) — falling back to built-in review" >&2
      /usr/bin/printf "%s\n" "BUILTIN_FALLBACK"
      _bd_exit_as 3
    fi
  else
    [[ -n "$_ECX_PROMPT_FILE" ]] && /bin/rm -f "$_ECX_PROMPT_FILE"
    /usr/bin/printf '%s' "$_ECX_OUTPUT"
    _bd_exit_as "$_ECX_EXIT_CODE"
  fi
  fi
  fi
  fi
  fi
}

# ── SECURITY TRADE-OFF: agy prompt travels in argv (accepted residual) ────────
# Delivering the prompt as `--print "$prompt"` puts the ENTIRE review prompt —
# repo content, the full diff, and anything embedded in it — into the process
# argument list. The old `--print /dev/stdin` form did not: fd 0 is not visible
# to `ps`, /proc/<pid>/cmdline, or command-line auditing.
#
# This is a REAL regression in exposure, accepted because there is no alternative
# that works: agy 1.1.4 has no file-input flag, bare `--print` errors with "flag
# needs an argument", and the stdin form is simply broken (it sends the literal
# string "/dev/stdin"). The choice is argv delivery or no agy reviewer at all.
#
# Exposure bounds: on Linux /proc/<pid>/cmdline is world-readable by default
# (mitigate with hidepid, or don't run reviews on a shared host); on macOS other
# users' full argv requires root. The content is the repo's own working tree,
# already readable by the same user — the marginal leak is to OTHER local users
# for the lifetime of the process.
#
# Revisit if: agy gains a file/stdin input flag, or these reviews ever run on a
# multi-tenant host. Do not "fix" by moving the prompt to an env var without
# checking agy supports it — /proc/<pid>/environ has its own exposure profile.
#
# ── agy argv size ceiling (shared by execute_review and dispatch.sh) ──────────
# agy 1.1.x takes the prompt as `--print`'s argv VALUE, so it is subject to the
# kernel's exec limits. TWO independent ceilings apply and they differ by OS:
#   - ARG_MAX          total argv+envp; getconf reports it (macOS 1 MB, Linux ~2 MB)
#   - MAX_ARG_STRLEN   per-ARGUMENT, LINUX ONLY, 32 pages - 1 = 131071 B. Not
#                      reported by getconf, not derived from ARG_MAX, and NOT
#                      present on macOS/BSD — where a single 500 KB argv element
#                      is fine as long as the ARG_MAX total holds.
# Applying the Linux figure unconditionally would reject prompts that macOS
# delivers happily, so it is gated on uname. Review prompts run ~40-100 KB, so on
# Linux the headroom is modest (~30% at the top end) — this is a live constraint,
# not a theoretical one.
_agy_argv_limit() {
    local total linux_strmax=131071
    total=$(( $(getconf ARG_MAX 2>/dev/null || echo 1048576) / 2 ))
    if [[ "$(uname -s 2>/dev/null)" == "Linux" ]] && [[ "$linux_strmax" -lt "$total" ]]; then
        printf '%s\n' "$linux_strmax"
    else
        printf '%s\n' "$total"
    fi
}

# BYTE length of $1 — NOT ${#var}, which counts CHARACTERS under a multibyte
# locale (LANG=*.UTF-8). MAX_ARG_STRLEN and ARG_MAX are byte limits, so a prompt
# of non-ASCII text (CJK review comments, em-dashes, box-drawing in a diff) can
# report far fewer characters than bytes and slip past a ${#var} guard straight
# into the E2BIG this check exists to prevent. LC_ALL=C forces byte semantics.
_agy_bytelen() {
    local LC_ALL=C
    printf '%s' "${1-}" | wc -c | tr -d '[:space:]'
}

# Does this agy read `--print`'s value as PROMPT TEXT (>=1.1) or as a PATH (1.0.x)?
# 1.0.x resolved the value as a file, which is why `--print /dev/stdin` worked
# there; 1.1.x sends it verbatim. Delivering argv unconditionally would break a
# 1.0.x install (it would treat the whole prompt as a filename), so probe once.
# Unknown/unparseable version => assume modern: every current release is >=1.1,
# and guessing "old" would reintroduce the /dev/stdin bug on a working install.
# Cached across calls: the probe spawns a process, and both call sites may run it
# more than once per dispatch. `_AGY_ARGV_PROMPT` holds 1 (argv) or 0 (stdin).
#
# NOT inherited from the environment (`=""`, never `="${_AGY_ARGV_PROMPT:-}"`).
# An inherited value would let anything that can set env — including a committed
# .claude/settings.json `env` block, the #325 / ADR 0016 gate-env threat — pin the
# delivery path: a forced "1" breaks agy 1.0.x by handing it the prompt as a
# filename, and any non-"1" value forces the stdin form that is broken on >=1.1.
# Detection is cheap (bounded, cached per process), so there is nothing to gain by
# letting it be overridden. Only the two assignments below ever populate it, and
# only with a literal 1 or 0.
_AGY_ARGV_PROMPT=""
# Companion to the above, recording WHETHER the probe actually learned the
# version (1) or fell back to the assume-modern default (0). Same
# never-inherited discipline and the same reason: an inherited "1" would forge
# "version confirmed" and re-enable the --model forwarding that
# `_agy_model_flag_supported` below exists to refuse.
_AGY_PROBE_CONCLUSIVE=""
_agy_wants_argv_prompt() {
    # #803: resolve probe first; reuse cache only when it matches the same binary.
    _AWAP_PROBE=${1-}
    if [[ -z "$_AWAP_PROBE" ]]; then
      _AWAP_PROBE="$(command -v agy 2>/dev/null)" || _AWAP_PROBE=""
    fi
    if [[ -n "$_AGY_ARGV_PROMPT" && "${_AGY_PROBED_BIN:-}" == "$_AWAP_PROBE" ]]; then
      case "$_AGY_ARGV_PROMPT" in
        1) /usr/bin/true ;;
        0) /usr/bin/false ;;
        *) /usr/bin/false ;;
      esac
    else
    _AWAP_V=
    _AWAP_MAJ=
    _AWAP_MIN=
    # BOUNDED at 2s: a stalled `agy --version` must not hang the caller before its
    # own bounded invocation begins — that would defeat the outer timeout contract.
    # This probe runs OUTSIDE the caller's review budget (#423), so its cap is added
    # to total wall-clock; capping it keeps that overshoot small (+2s, plus a 1s kill
    # grace rather than the default 5s, #1155; was +5s). 2s (not 1s) leaves headroom for a working-but-slow CLI cold-starting under
    # CPU/IO contention: a false timeout returns an empty version and routes to
    # "modern" (argv), which MIS-delivers the prompt to a legacy 1.0.x agy — 2s makes
    # that only fire when the CLI is genuinely broken, not merely momentarily slow.
    # (Even then it degrades safely: the mis-route yields no valid review and the
    # caller records the voice as failed — same safe direction as a real timeout.)
    # $1 = already trust-resolved review bin; else ordinary `command -v` (#789).
    # Never --review for version probes (env -i emptied 1.0.x output; t27).
    if [[ -z "$_AWAP_PROBE" ]]; then
      _AGY_PROBE_CONCLUSIVE=0; _AGY_ARGV_PROMPT=1; _AGY_PROBED_BIN=""; /usr/bin/true
    else
      # #803 review path ($1 set): refuse checkout-planted absolute bins; require a
      # non-empty trusted dispatch PATH. Still non--review timeout: --review env -i
      # emptied version on 1.0.x (#789/t27). Empty/failed probe → inconclusive (argv).
      if [[ -n "${1-}" && "$_AWAP_PROBE" == /* ]]; then
        _AWAP_DISP=""
        if _trusted_cli_dir_in_checkout "$_AWAP_PROBE"; then
          _AWAP_V=""
        else
          _AWAP_DISP=$(_review_dispatch_path "$_AWAP_PROBE" agy) || _AWAP_DISP=""
          if [[ -z "$_AWAP_DISP" ]]; then
            _AWAP_V=""
          else
            _AWAP_V="$(_BD_PT_KILL_AFTER=1; NODE_OPTIONS='' LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' DYLD_FRAMEWORK_PATH='' DYLD_FALLBACK_LIBRARY_PATH='' DYLD_FALLBACK_FRAMEWORK_PATH='' DYLD_VERSIONED_LIBRARY_PATH='' DYLD_VERSIONED_FRAMEWORK_PATH='' PATH="$_AWAP_DISP" _portable_timeout 2 "$_AWAP_PROBE" --version 2>/dev/null | /usr/bin/grep -oE '[0-9]+\.[0-9]+' | /usr/bin/head -1)"
          fi
        fi
      else
        _AWAP_V="$(_BD_PT_KILL_AFTER=1; _portable_timeout 2 "$_AWAP_PROBE" --version 2>/dev/null | /usr/bin/grep -oE '[0-9]+\.[0-9]+' | /usr/bin/head -1)"
      fi
      if [[ -z "$_AWAP_V" ]]; then
        _AGY_PROBE_CONCLUSIVE=0; _AGY_ARGV_PROMPT=1; _AGY_PROBED_BIN="$_AWAP_PROBE"; /usr/bin/true
      else
        _AGY_PROBE_CONCLUSIVE=1
        _AWAP_MAJ="${_AWAP_V%%.*}"; _AWAP_MIN="${_AWAP_V#*.}"
        if [[ "$_AWAP_MAJ" -gt 1 ]] || [[ "$_AWAP_MAJ" -eq 1 && "$_AWAP_MIN" -ge 1 ]]; then
          _AGY_ARGV_PROMPT=1; _AGY_PROBED_BIN="$_AWAP_PROBE"; /usr/bin/true
        else
          _AGY_ARGV_PROMPT=0; _AGY_PROBED_BIN="$_AWAP_PROBE"; /usr/bin/false
        fi
      fi
    fi
    fi
}

# True only when the probe PARSED a version and that version supports `--model`
# (>=1.1). Runs the probe itself, so callers need not order the two.
#
# The distinction that matters is between the probe's two "argv" outcomes, which
# `_agy_wants_argv_prompt` alone cannot tell apart (both return 0):
#
#   parsed >=1.1        → --model supported.
#   parsed 1.0.x        → not supported (no --model flag at all).
#   INCONCLUSIVE        → not supported *as far as we know*. Assume-modern is the
#     (timeout /          right default for prompt DELIVERY — every current
#      unparseable)       release is >=1.1, and guessing "old" would reintroduce
#                         the /dev/stdin bug on a working install — but it is a
#                         guess, and a guess is not evidence of flag support.
#
# Treating the guess as support is what PR #687 measured: a 1.0.x install whose
# `agy --version` takes longer than the 2s probe budget is classified modern, so
# `--model` is forwarded and the confirmed-1.0.x refusal is never reached. The
# read lane never re-sends a failed prompt to another provider (ADR 0040), so the
# rescue the assume-modern default originally leaned on is gone there, and the
# operator gets agy's raw option/path error instead of an actionable one.
# Refusing an inconclusive probe is the fail-CLOSED direction: it costs a false
# refusal on a merely-slow modern install, which says exactly what happened,
# rather than a confusing failure on a genuinely old one. Codex P2 on PR #687.
_agy_model_flag_supported() {
    _agy_wants_argv_prompt || return 1
    [[ "$_AGY_PROBE_CONCLUSIVE" == 1 ]]
}

# True only for a CONCLUSIVELY probed agy >=1.2 whose plugin-owned stream helper and guard sit beside
# this library OUTSIDE the reviewed checkout, with a working trusted python3. Anything else keeps the
# argv (1.1.x, oversize refusal) or /dev/stdin (1.0.x) rung exactly as before.
_AGY_STREAM_PY=""
_agy_stream_input_supported() {
    # #803: no shadowable local/return — one if/elif chain, status from absolute utilities only, so an
    # imported BASH_FUNC_return%% can never turn an early rejection into a fall-through admission.
    _AGY_STREAM_PY=""
    if ! _agy_wants_argv_prompt "${1-}"; then
      /usr/bin/false
    elif [[ "$_AGY_PROBE_CONCLUSIVE" != 1 ]]; then
      /usr/bin/false
    elif ! { [[ "$_AWAP_MAJ" -gt 1 ]] || [[ "$_AWAP_MAJ" -eq 1 && "$_AWAP_MIN" -ge 2 ]]; }; then
      /usr/bin/false
    elif ! [[ -n "$_bd_lib_dir" && -f "$_bd_lib_dir/agy-stream-review.py" \
      && -f "$_bd_lib_dir/agy-review-guard/hooks.json" && -f "$_bd_lib_dir/agy-review-guard/guard.py" ]]; then
      /usr/bin/false
    # A helper or guard the reviewed tree could have written is never used (fail-closed: exit 0 = inside).
    elif _trusted_cli_dir_in_checkout "$_bd_lib_dir"; then
      /usr/bin/false
    # /usr/bin/python3 only: the staged guard's hooks.json runs exactly that interpreter, and a guard
    # that cannot start returns no decision, which agy treats as allow. No working /usr/bin/python3
    # means no stream rung. Probed isolated (-I, scrubbed env).
    elif [[ -x /usr/bin/python3 ]] \
      && _bd_run_clean HOME=/tmp /usr/bin/python3 -I -c 'import sys' >/dev/null 2>&1; then
      _AGY_STREAM_PY=/usr/bin/python3
      /usr/bin/true
    else
      /usr/bin/false
    fi
}

# agy >=1.2 review over stream-json stdin (#840): no argv ceiling, so a large review prompt keeps the
# real agy lens instead of being refused. agy runs from a FRESH workspace outside
# the reviewed checkout (a checkout used as a workspace runs its own .agents/hooks.json as host
# commands — reproduced 2026-09-14) with the plugin-owned PreToolUse guard.
# KNOWN LIMITATION, accepted by the operator 2026-09-14: the guard is best-effort defense in depth, NOT
# enforced read-only containment — an empty hook reply lets a native write run under the operator's
# toolPermission always-proceed. BUSDRIVER_AGY_REVIEW_SKIP_PERMS is not forwarded on this rung.
# `--mode plan` is not passed (#1369): measured 2026-12-10 on agy 1.5.27 it wrote on request without
# the guard, and a guard deny does not surface as denied_actions with or without it.
# agy stays argv0 of `_portable_timeout --review agy` via _run_review_with_retries, so #803 trusted-
# binary admission and the retry/fallback contract are unchanged. stderr is merged into the captured
# stream, so the helper's strict reduce rejects a timeout partial (exit 0 + warning), an error, an
# empty or denied result and a truncated stream; those exit non-zero and the caller records the failure for
# them. A reduce exit 0 is transport completeness only, never a review PASS.
# $1 = trusted agy bin, $2 = prompt, $3 = duration.
_agy_stream_review() {
    # #803: no shadowable local; single exit via _bd_exit_as.
    _ASR_BIN=${1-}
    _ASR_RC=0
    _ASR_WS=""
    _ASR_DIR=""
    _ASR_OUT=""
    _ASR_PAYLOAD=""
    # agy runs from the empty guard workspace below, so relative references in the prompt would resolve
    # there. Name the real checkout (the same $PWD the argv rung passes as --add-dir) in the prompt
    # instead of widening --add-dir: the workspace isolation is the hook-safety control.
    # A caller may already carry that exact line as its prompt's first or second line (the
    # blueprint runner places it just under its head input canary, #840); send such a prompt
    # verbatim so nothing lands ahead of the caller's first line.
    _ASR_ROUTE="Reviewed checkout (absolute path; resolve relative file references against it, read-only): $PWD"
    # Matched as a whole-string PREFIX (at the start, or right after the first line), never
    # line by line: $PWD may itself contain a newline.
    _ASR_PROMPT="${2-}"
    if [[ "$_ASR_PROMPT" != "$_ASR_ROUTE"$'\n'* ]] \
       && { [[ "$_ASR_PROMPT" != *$'\n'* ]] || [[ "${_ASR_PROMPT#*$'\n'}" != "$_ASR_ROUTE"$'\n'* ]]; }; then
      _ASR_PROMPT="$_ASR_ROUTE"$'\n\n'"$_ASR_PROMPT"
    fi
    # Helper and setup executables run through _bd_run_clean: they start before the review dispatch
    # scrubs its environment, so caller loader variables must not reach them.
    if ! _ASR_PAYLOAD="$(_bd_emit_chunked "$_ASR_PROMPT" | _bd_run_clean "$_AGY_STREAM_PY" -I "$_bd_lib_dir/agy-stream-review.py" encode)"; then
      _ASR_RC=1
    elif ! _ASR_WS="$(_bd_run_clean /usr/bin/mktemp -d /tmp/agy-review-guard.XXXXXX)" || [[ "$_ASR_WS" != /tmp/agy-review-guard.* ]]; then
      /usr/bin/printf '%s\n' "agy: cannot create the review guard workspace — refusing." >&2
      _ASR_WS=""
      _ASR_RC=1
    elif ! _bd_resolve_git \
      || ! { _agy_review_project
             # Claude Mem files the agy session under the git root of agy's first workspace dir, which
             # here is the guard workspace: a checkout-named subdirectory keeps it in the reviewed repo's
             # project instead of a one-off agy-review-guard.* one (#932).
             _ASR_DIR="$_ASR_WS${_BD_AGY_REVIEW_PROJECT:+/$_BD_AGY_REVIEW_PROJECT}"
             _bd_run_clean /bin/mkdir -p "$_ASR_DIR/.agents"; } \
      || ! _bd_run_clean /bin/cp "$_bd_lib_dir/agy-review-guard/hooks.json" "$_bd_lib_dir/agy-review-guard/guard.py" "$_ASR_DIR/.agents/"; then
      /usr/bin/printf '%s\n' "agy: cannot stage the review guard — refusing." >&2
      _ASR_RC=1
    elif ! _bd_run_clean "$_bd_git" -C "$_ASR_DIR" init -q >/dev/null 2>&1 \
      || [[ ! -d "$_ASR_DIR/.git" ]]; then
      # The workspace must be its own checkout root, so
      # agy's customization walk stops there and the #803 trusted-CLI checks (which need a checkout
      # to place the binary outside of) accept the dispatch from inside it.
      /usr/bin/printf '%s\n' "agy: cannot git-init the review guard workspace — refusing." >&2
      _ASR_RC=1
    else
      # The dispatch PATH is resolved against the real checkout, before moving into the workspace.
      _ASR_DISP="$(_review_dispatch_path "$_ASR_BIN" agy)"
      _agy_pin_review_bank
      # The retry loop reduces each clean-exit attempt itself (pipe-agy-stream-review), so exit 0 here
      # is already a complete response that is not a bare transient notice.
      _ASR_OUT="$(cd "$_ASR_DIR" && PATH="$_ASR_DISP" _run_review_with_retries agy "${_ASR_PAYLOAD}"$'\n' "$3" pipe-agy-stream-review \
        "$_ASR_BIN" --input-format stream-json --output-format stream-json --sandbox \
        --add-dir "$_ASR_DIR" --print-timeout "${3}s")" || _ASR_RC=$?
      _BD_AGY_REVIEW_BANK=""
      # Anything else (a non-zero agy exit, spent retries on a notice or empty output) gets one rejection form.
      if [[ "$_ASR_RC" -ne 0 && "$_ASR_OUT" != "agy stream review rejected:"* ]]; then
        _ASR_OUT="$(_bd_emit_chunked "$_ASR_OUT" | _bd_run_clean "$_AGY_STREAM_PY" -I "$_bd_lib_dir/agy-stream-review.py" reduce "$_ASR_RC")" || _ASR_RC=$?
      fi
      _bd_emit_chunked "$_ASR_OUT"
    fi
    if [[ -n "$_ASR_WS" ]]; then
      _bd_run_clean /bin/rm -rf -- "$_ASR_WS"
    fi
    _bd_exit_as "$_ASR_RC"
}

# Hindsight would name the bank after a guard workspace; pin the checkout's bank instead (read by
# _portable_timeout --review). `off` when it cannot be derived keeps Hindsight out entirely.
# shortcut: hard-codes Hindsight's default bank template (coding-agent::<main worktree dir>); a
# custom template reads an empty bank, never writes — upgrade if Hindsight gains a project-dir override.
# Needs _bd_git resolved; run from the real CWD, before entering the workspace.
_agy_pin_review_bank() {
    _agy_review_project
    _BD_AGY_REVIEW_BANK=off
    if [[ -n "$_BD_AGY_REVIEW_PROJECT" ]]; then
      _BD_AGY_REVIEW_BANK="coding-agent::$_BD_AGY_REVIEW_PROJECT"
    fi
}

# The checkout's main worktree directory name in _BD_AGY_REVIEW_PROJECT, or empty when it cannot be
# derived. Needs _bd_git resolved; run from the real CWD.
_agy_review_project() {
    _BD_AGY_REVIEW_PROJECT=""
    if _APRB_GCD="$(_bd_run_clean "$_bd_git" -C "$PWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
       && [[ "$_APRB_GCD" == /*/.git ]]; then
      _APRB_GCD="${_APRB_GCD%/.git}"
      _BD_AGY_REVIEW_PROJECT="${_APRB_GCD##*/}"
    fi
}

# The argv (>=1.1) and stdin (1.0.x) review rungs launch agy from the same guard workspace the
# stream rung stages (keep in step with _agy_stream_review and dispatch.sh `_agy_guarded`): plain
# `--sandbox` from the checkout wrote into it (agy 1.3.2, 2026-10-10), and these rungs also serve a
# current agy whose version probe was inconclusive. Best-effort defense in depth, not containment.
# Every check still runs from the real CWD; only the launch enters the workspace (_BD_PT_LAUNCH_DIR),
# so `--add-dir "$PWD"` keeps naming the checkout. Refuses rather than running unguarded.
# $1 = trusted agy bin, "${@:2}" = _run_review_with_retries arguments.
_agy_guarded_review() {
    # #803: no shadowable local; single exit via _bd_exit_as.
    _AGR_RC=0
    _AGR_WS=""
    # Needs the guard pair and a working /usr/bin/python3 (a guard that cannot start returns no
    # decision, which agy treats as allow). Unlike the stream rung, a guard inside the reviewed checkout
    # is still used, as dispatch.sh's is: these rungs used to run from that checkout, executing its own
    # .agents/hooks.json, so a checkout-controlled guard is no wider than before.
    if ! [[ -n "$_bd_lib_dir" && -f "$_bd_lib_dir/agy-review-guard/hooks.json" \
         && -f "$_bd_lib_dir/agy-review-guard/guard.py" ]] \
       || ! [[ -x /usr/bin/python3 ]] \
       || ! _bd_run_clean HOME=/tmp /usr/bin/python3 -I -c 'import sys' >/dev/null 2>&1; then
      /usr/bin/printf '%s\n' "agy: read-only review guard unavailable — refusing an unguarded agy review." >&2
      _AGR_RC=1
    elif ! _AGR_WS="$(_bd_run_clean /usr/bin/mktemp -d /tmp/agy-review-guard.XXXXXX)" || [[ "$_AGR_WS" != /tmp/agy-review-guard.* ]]; then
      /usr/bin/printf '%s\n' "agy: cannot create the review guard workspace — refusing." >&2
      _AGR_WS=""
      _AGR_RC=1
    elif ! _bd_run_clean /bin/mkdir "$_AGR_WS/.agents" \
      || ! _bd_run_clean /bin/cp "$_bd_lib_dir/agy-review-guard/hooks.json" "$_bd_lib_dir/agy-review-guard/guard.py" "$_AGR_WS/.agents/" \
      || ! _bd_resolve_git \
      || ! _bd_run_clean "$_bd_git" -C "$_AGR_WS" init -q >/dev/null 2>&1 \
      || [[ ! -d "$_AGR_WS/.git" ]]; then
      /usr/bin/printf '%s\n' "agy: cannot stage the review guard workspace — refusing." >&2
      _AGR_RC=1
    else
      ( _BD_PT_LAUNCH_DIR="$_AGR_WS"
        _agy_pin_review_bank
        PATH="$(_review_dispatch_path "$1" agy)" _run_review_with_retries "${@:2}" ) || _AGR_RC=$?
    fi
    if [[ -n "$_AGR_WS" ]]; then
      _bd_run_clean /bin/rm -rf -- "$_AGR_WS"
    fi
    _bd_exit_as "$_AGR_RC"
}

# Returns 0 (true) when $1 bytes exceeds the agy argv ceiling. Callers fail loudly;
# the alternative is a raw E2BIG at exec, which surfaces as an empty/garbled reply
# and degrades to "Output was not valid JSON" — the silent failure this whole
# change exists to remove.
_agy_prompt_oversize() {
    # #803: no shadowable `local` — BASH_FUNC_local%% can overwrite caller pins.
    _APO_SIZE="${1:-0}"
    _APO_LIMIT=$(_agy_argv_limit)
    [[ "$_APO_SIZE" -gt "$_APO_LIMIT" ]]
}

# -- grok sandbox preflight -------------------------------------------------
# The grok lane runs under the CUSTOM sandbox profile `busdriver-grok-review`
# (`busdriver-review` before #1227), not a
# built-in one, because built-in profiles FAIL OPEN (grok warns and runs
# unconfined when the kernel policy cannot be applied) while an explicitly
# requested custom profile refuses to start. Verified 2026-08-19: naming a
# profile that does not exist prints "Refusing to start with its protections
# missing" and exits non-zero.
#
# That guarantee has one hole, and this check closes it. Custom profiles resolve
# from the operator's ~/.grok/sandbox.toml OR a project `.grok/sandbox.toml`;
# the user file wins when both define the name, but with NO user file the REPO's
# definition is what applies — a reviewed branch writing its own containment.
# So: refuse unless the operator's own file defines the profile.
#
# $HOME is not trusted for the lookup. An inherited HOME is repo-injectable via
# a committed settings.json env block (#325 / ADR 0016), which would let the
# reviewed tree aim this check at a sandbox.toml it controls. The home comes
# from the password database instead — the same derivation the agy-prose lane
# uses.
#
# Checking the right file is only half the job: grok reads its config directory
# from $GROK_HOME (default ~/.grok), so verifying the password-database copy
# while the child inherits a repo-set GROK_HOME would check one file and load
# another. On success this publishes the derived home in _GROK_TRUSTED_HOME, and
# BOTH call sites pin HOME to it and GROK_HOME to a private home made under it
# (grok_review_home_open, #1228), whose copy of the profile is validated again.
#
# $1 overrides the file path and exists ONLY for tests; production callers pass
# nothing and get the derived path.
# The PATH grok is executed under, and the one the preflight checks it against.
# Repo-injectable PATH entries are excluded by construction: only the operator's
# own home and the system prefixes are listed.
# ── grok sandbox preflight ────────────────────────────────────────────────
# Runs every check inside a FUNCTION-CLEAN CHILD: `/usr/bin/env -i /bin/bash -p`.
# That is the point, not a detail. This function is sourced by blueprint-review,
# whose shell has no `bash -p` boundary (dispatch.sh re-execs under one — see its
# header), so an exported BASH_FUNC_* can shadow any name the checks use. Trying
# to clean up from inside that shell is a regress with no bottom: `unset` can be
# shadowed, and so can the `builtin` that would un-shadow `unset`. `env -i` drops
# the exported functions along with the rest of the environment, `-p` stops bash
# re-importing them, and an ABSOLUTE path cannot be shadowed at all — a function
# name may not contain `/`.
#
# The child body avoids `case` on purpose: bash 3.2 (macOS /bin/bash) mis-parses
# a quoted heredoc inside `$( )` when the body contains case patterns, which is
# the #595 silent fail-open this repo has already been bitten by once.
#
# WHAT IT DEFENDS. The grok lane runs under the CUSTOM profile
# `busdriver-grok-review` because built-in profiles FAIL OPEN — grok warns and runs
# unconfined when the kernel policy cannot be applied — while an explicitly
# requested custom profile refuses to start ("Refusing to start with its
# protections missing", verified 2026-08-19). Custom profiles resolve from the
# operator's ~/.grok/sandbox.toml OR a project `.grok/sandbox.toml`; the user
# file wins when both define the name, but with NO user file the REPO's
# definition applies — the reviewed branch writing its own containment. So the
# case being defended against is a MISSING or MISCONFIGURED operator profile.
#
# WHAT IT DOES NOT. A maliciously crafted profile in the operator's own home is
# not in the threat model: an attacker who can write there has already won. The
# body checks below are conservative configuration checks — anything unusual
# (escapes, multiline strings, single-quoted deny entries) is refused rather
# than interpreted. If a legitimate profile ever needs one of those spellings,
# parse TOML properly rather than adding another regex here.
#
# The CALLERS matter as much as this function: both sites put the dispatch in
# the POSITIVE branch of an `if`, never after a `return`/`exit` in a failure
# branch. A shadowed `return` would fall through such a branch straight into the
# dispatch it was meant to stop; there is nothing to fall through into when the
# only path to the invocation is the branch where the check passed.
#
# $1 overrides the file path and exists ONLY for tests; production callers pass
# nothing and get the derived path.
grok_sandbox_preflight() {
  # NO shadowable command word runs in the parent — not even `local` or
  # `return`. Everything here is either a KEYWORD (`[[`, `&&`, `||`, `{`), which
  # bash resolves before functions and which cannot be defined as a function
  # name, a plain ASSIGNMENT, which is not a command lookup at all, or an
  # ABSOLUTE path, which no function name can spell. The function's exit status
  # is the status of its last command, so the `[[ ... ]] && { ... }` at the
  # bottom IS the return value: empty output from the child ⇒ non-zero ⇒ refuse.
  # That is why the variables below are unprefixed globals rather than `local`s.
  # The trailing `|| _GSP_OUT="${_GSP_OUT}"` is a deliberate no-op, not a
  # mistake: `VAR="$(cmd)"` keeps cmd's stdout even when cmd exits non-zero, so
  # the self-assignment preserves the child's WHY= line while neutralising
  # `set -e`. `|| _GSP_OUT=""` would throw the refusal reason away and every
  # failure would report the generic one.
  # The loader blanks apply to THIS exec too, not only to grok's: LD_PRELOAD &
  # friends are processed while /usr/bin/env is being loaded, so without them
  # injected code runs inside the very check that authorises the dispatch — and
  # could forge its HOME=/PATH= success output.
  #
  # They are STATEMENTS, not an assignment prefix on the command substitution:
  # macOS /bin/bash 3.2 mis-parses a prefixed heredoc inside `$( )` and the
  # error surfaces hundreds of lines later, at an unrelated `case` arm (#595,
  # and this file broke exactly that way once during review). Assigning to a
  # variable that was already exported updates the exported value, so the child
  # sees the blank; one that was never in the environment just stays a harmless
  # shell variable.
  # shellcheck disable=SC2034  # not unused: these are inherited EXPORTED vars,
  # and assigning to one keeps it exported with the new (empty) value
  # Clear the outputs FIRST. They are globals (the parent side may not use
  # `local` — see above), so a value inherited from the environment, or left
  # by an earlier dispatch, would otherwise still be sitting there if any
  # path returned success without setting them.
  _GROK_TRUSTED_HOME=''
  _GROK_PINNED_PATH=''
  _GROK_PREFLIGHT_WHY=''
  _GROK_PREFLIGHT_PROFILE=''
  # shellcheck disable=SC2034  # not unused: inherited EXPORTED vars, and
  # assigning to one keeps it exported with the new (empty) value
  LD_PRELOAD=''
  # shellcheck disable=SC2034
  LD_AUDIT=''
  # shellcheck disable=SC2034
  LD_LIBRARY_PATH=''
  # shellcheck disable=SC2034
  DYLD_INSERT_LIBRARIES=''
  # shellcheck disable=SC2034
  DYLD_LIBRARY_PATH=''
  # The child is a FILE beside this one, not a heredoc inside this `$( )`:
  # macOS /bin/bash 3.2 mis-parses a quoted heredoc in a command substitution
  # once the body carries enough quoting, and reports the error hundreds of
  # lines away at an unrelated `case` arm while bash 5 stays silent (#595).
  # `${BASH_SOURCE[0]%/*}` is parameter expansion, so no command lookup — and
  # it resolves under the installed plugin root, giving the child the same
  # trust as this file rather than the checkout's.
  _GSP_CHILD="${_bd_self_dir:+$_bd_self_dir/grok-preflight.sh}"
  [[ -f "$_GSP_CHILD" && ! -L "$_GSP_CHILD" ]] || _GSP_CHILD=/dev/null
  # #1227: $2 names the profile the CALLER will run, and this release validates
  # only busdriver-grok-review. A caller naming nothing — an older dispatch.sh
  # paired with this library through a repo-settable plugin root — is refused
  # before the child runs, so a profile it never checked is never launched. The
  # name is NOT forwarded: the child's $2 is the runtime-socket seam. Written as
  # a keyword test plus assignments, not an early return (parent-side rule).
  # #1228: $3 says the caller runs grok in a private home. One that does not say
  # so is older and would give the review every earlier grok conversation.
  _GSP_OUT='WHY=plugin-mismatch'
  # shellcheck disable=SC2269
  # A child that exits non-zero has not confirmed anything, whatever it printed:
  # keep its WHY= reason, and refuse any other (truncated) output as profile.
  [[ "${2:-}" == busdriver-grok-review && "${3:-}" == private-home ]] && { _GSP_OUT="$(/usr/bin/env -i /bin/bash -p "$_GSP_CHILD" "${1:-}")" || { [[ "$_GSP_OUT" == WHY=* ]] || _GSP_OUT='WHY=profile'; }; }

  # Publish what the child derived. Both are consumed on the `env` line of the
  # grok invocation, so the file that was checked and the file that is loaded
  # are the same one. A refusal prints `WHY=<reason>` instead, so the HOME=
  # prefix — not emptiness — is the success test, and this compound command is
  # the function's exit status.
  _GROK_PREFLIGHT_WHY="${_GSP_OUT#WHY=}"
  [[ "$_GROK_PREFLIGHT_WHY" == "$_GSP_OUT" ]] && _GROK_PREFLIGHT_WHY="profile"
  # The child prints HOME=, PROFILE=, PATH= in that order; PATH= is last because
  # everything after it is taken as the pinned PATH. Success also requires the
  # PROFILE= line to name the profile the call sites run, so a child that never
  # validated it cannot authorise the dispatch; dispatch.sh re-checks the
  # published value, because an OLDER copy of this function never sets it.
  # The output must be exactly those three lines, in that order, with HOME and
  # PATH non-empty (a blank one would launch grok with it blank): a reordered,
  # partial or trailing line refuses rather than leaking into the pinned PATH.
  [[ "$_GSP_OUT" == HOME=* ]] && {
    _GROK_TRUSTED_HOME="${_GSP_OUT#HOME=}"
    _GROK_TRUSTED_HOME="${_GROK_TRUSTED_HOME%%$'\n'*}"
    _GROK_PINNED_PATH="${_GSP_OUT#"HOME=$_GROK_TRUSTED_HOME"$'\n'PROFILE=busdriver-grok-review$'\n'PATH=}"
    [[ "$_GSP_OUT" == "HOME=$_GROK_TRUSTED_HOME"$'\n'PROFILE=busdriver-grok-review$'\n'PATH=* \
      && "$_GROK_PINNED_PATH" != *$'\n'* && -n "$_GROK_TRUSTED_HOME" && -n "$_GROK_PINNED_PATH" ]] \
      && _GROK_PREFLIGHT_PROFILE=busdriver-grok-review
    [[ -n "$_GROK_PREFLIGHT_PROFILE" ]] || { _GROK_TRUSTED_HOME=''; _GROK_PINNED_PATH=''; }
    [[ -n "$_GROK_PREFLIGHT_PROFILE" ]]
  }
}

# #882: will grok's login outlive a dispatch of $1 seconds? The sandbox denies
# ~/.grok, so grok cannot renew an expired token mid-review; the child renews an
# already-expired one outside the sandbox and refuses one that would expire
# mid-run. Call it only after grok_sandbox_preflight passed: it hands the child
# the home and PATH that preflight verified, and relies on the loader variables
# preflight already blanked. Same parent-side rules as the preflight (keywords,
# assignments and absolute paths only), and the last `[[ ]]` is the status.
grok_auth_ready() {
  # A bad duration is its own reason, not a login problem: same range as
  # _validate_positive_duration (1s to 7 digits, leading zeros allowed).
  if [[ "${1:-}" =~ ^0*[1-9][0-9]{0,6}$ ]]; then
  _GAR_CHILD="${_bd_self_dir:+$_bd_self_dir/grok-auth-ready.sh}"
  [[ -f "$_GAR_CHILD" && ! -L "$_GAR_CHILD" ]] || _GAR_CHILD=/dev/null
  # shellcheck disable=SC2269
  _GAR_OUT="$(/usr/bin/env -i /bin/bash -p "$_GAR_CHILD" "${_GROK_TRUSTED_HOME:-}" "${_GROK_PINNED_PATH:-}" "${1:-}")" || _GAR_OUT="${_GAR_OUT}"
  _GROK_PREFLIGHT_WHY="${_GAR_OUT#WHY=}"
  [[ "$_GROK_PREFLIGHT_WHY" == "$_GAR_OUT" ]] && _GROK_PREFLIGHT_WHY=auth
  [[ "$_GAR_OUT" == OK ]]
  else
  _GROK_PREFLIGHT_WHY=duration
  [[ -n "" ]]
  fi
}

# #1228: the private grok home a review of $1 seconds runs in, published as
# _GROK_REVIEW_HOME for the GROK_HOME and TMPDIR on grok's env line. Call it
# LAST in the condition that guards the dispatch, after the preflight and the
# auth check, so nothing after it can refuse and leave a home behind. Same
# parent-side rules as the preflight, and the last test is the status: only a
# path of the exact shape the child makes, under the verified home, passes.
grok_review_home_open() {
  _GROK_REVIEW_HOME=''
  _GRH_CHILD="${_bd_self_dir:+$_bd_self_dir/grok-review-home.sh}"
  [[ -f "$_GRH_CHILD" && ! -L "$_GRH_CHILD" ]] || _GRH_CHILD=/dev/null
  _GRH_OUT="$(/usr/bin/env -i /bin/bash -p "$_GRH_CHILD" open "${_GROK_TRUSTED_HOME:-}" "${1:-}")" || _GRH_OUT=''
  # The name is matched whole: a glob's * would let a path go on past it.
  _GRH_NAME="${_GRH_OUT#"DIR=${_GROK_TRUSTED_HOME:-}/.grok/busdriver-homes/run."}"
  [[ -n "${_GROK_TRUSTED_HOME:-}" && "$_GRH_NAME" != "$_GRH_OUT" && "$_GRH_NAME" =~ ^[1-9][0-9]{9}[.][A-Za-z0-9]{6}$ ]] \
    && _GROK_REVIEW_HOME="${_GRH_OUT#DIR=}"
  [[ -n "$_GROK_REVIEW_HOME" ]] || { _GROK_PREFLIGHT_WHY=review-home; [[ -n "" ]]; }
}

# Keep the transcript, delete the home. Always succeeds: dispatch.sh runs under
# `set -e`, and the review's own status is the one that counts.
grok_review_home_close() {
  /usr/bin/env -i /bin/bash -p "$_GRH_CHILD" close "$_GROK_TRUSTED_HOME" "$_GROK_REVIEW_HOME" \
    || /usr/bin/printf '%s\n' "busdriver: could not close the private grok home $_GROK_REVIEW_HOME (it holds the review's transcript and a link to your grok login); keep what you need from its sessions, then delete it" >&2 || _GROK_REVIEW_HOME=''
  _GROK_REVIEW_HOME=''
}

# The hint is chosen by the child's reason code, because "install the example
# profile" is wrong advice for six of the seven ways this refuses.
grok_preflight_hint() {
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == auth ]] && printf '%s\n' "Error: grok dispatch refused — the grok login in ~/.grok/auth.json is missing, malformed, or expired and was not renewed (an expired login gets one unsandboxed 'grok models' renewal first). The review sandbox cannot renew it itself because it denies ~/.grok (#882). Run 'grok login', then retry. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == duration ]] && printf '%s\n' "Error: grok dispatch refused — the review duration (LITMUS_TIMEOUT, or the caller's duration argument) must be a whole number of seconds from 1 to 9999999. Fix it and retry; the grok login was not checked." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == auth-expiring ]] && printf '%s\n' "Error: grok dispatch refused — grok's access token expires before this dispatch's time budget ends, and the review sandbox cannot renew it mid-run because it denies ~/.grok (#882), so grok would stall on 401s until the timeout. Retry once it has expired: the next dispatch renews it outside the sandbox first. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == identity ]] && printf '%s\n' "Error: grok dispatch refused — could not establish the operator identity or home directory from the password database (dscl/getent). Nothing to fix in the repo; use --cli codex/agy for this dispatch." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == runtime-socket ]] && printf '%s\n' "Error: grok dispatch refused — /var/run/docker.sock is a SYMLINK, and grok's built-in 'strict' base (which this profile extends) refuses to start when it cannot resolve that runtime-socket deny path (#785). Nothing in the sandbox profile can fix it. Remove the symlink, or turn off Docker Desktop's default-socket option that creates it, and retry. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == linux-deny-shape ]] && printf '%s\n' "Error: grok dispatch refused — on Linux the '<dir>/**' companion deny entries make grok's bubblewrap setup fail (Read-only file system) whenever the directory has files, because a bare directory entry is already bind-mounted over the whole tree (#907). In the [profiles.busdriver-grok-review] block of ~/.grok/sandbox.toml, delete the '**/.grok/**', '**/.claude/**', '**/.cursor/**', '<home>/.ssh/**', '<home>/.aws/**', '/tmp/**' and '/var/tmp/**' lines and keep the bare entries. Replace any '/private/...' temp entries (macOS paths, which do not exist here) with \"/tmp\", plus \"/var/tmp\" if that directory exists, and delete a \"/var/tmp\" entry if it does not. If /var/tmp is a symlink, grok cannot deny it: make it a real directory. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == profile-migrate ]] && printf '%s\n' "Error: grok dispatch refused — ~/.grok/sandbox.toml has the old [profiles.busdriver-review] block but no [profiles.busdriver-grok-review] block, which this plugin runs under (it also denies the temp roots, #1227). Back up ~/.grok/sandbox.toml, then append ONLY the [profiles.busdriver-grok-review] block from docs/examples/grok-sandbox.toml (never copy the whole example over your file: grok refuses every profile in a file it cannot parse), with /Users/YOU replaced by your home. Keep the old block for older plugin sessions. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == profile-grok-review ]] && printf '%s\n' "Error: grok dispatch refused — the [profiles.busdriver-grok-review] block in ~/.grok/sandbox.toml does not meet the contract: an entry is missing or malformed, or the name busdriver-grok-review appears anywhere else outside a comment (a path value counts) or in another spelling (only the bare header is accepted). Back up the file, repair the block in place against docs/examples/grok-sandbox.toml, and keep the old block. With no such block yet, the cause is elsewhere in the file (the name inside a value such as a deny path, a multiline string, or a unicode escape in a quoted string), so the preflight cannot prove the block absent and appending is not safe: back the file up and rebuild it from the example, carrying over every entry of your other profiles. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == sessions ]] && printf '%s\n' "Error: grok dispatch refused — ~/.grok/sessions, where the transcripts of grok reviews are kept, must be a real directory you own with mode 700. If it is missing: install -d -m 700 ~/.grok/sessions. If it is a link or a file, inspect it and move it aside first. If the mode is wrong: chmod 700 ~/.grok/sessions. If all of that holds, the cause is an ACL on it (remove it), a home under a temp root the profile denies, or, on Linux, a missing or failing /usr/bin/python3, which reads the ACLs. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == cwd-temp ]] && printf '%s\n' "Error: grok dispatch refused — the working directory is under a temp root (/tmp, /var/tmp, or /var/folders on macOS), which the busdriver-grok-review profile denies, and grok will not start there (#1227). Run the review from a checkout outside the temp roots. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == review-home ]] && printf '%s\n' "Error: grok dispatch refused — could not prepare the private grok home this review would run in (#1228). It is made under ~/.grok/busdriver-homes from ~/.grok/sandbox.toml, your grok settings and a hard link to ~/.grok/auth.json. That directory must be a real one you own, on a disk with free space that supports hard links; if it is a link or a file, inspect it and move it aside. sandbox.toml and auth.json must be regular files, not links. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == plugin-mismatch ]] && printf '%s\n' "Error: grok dispatch refused — dispatch.sh and resolve-cli.sh come from different busdriver releases, so the profile the caller runs was not the one validated. Unset BUSDRIVER_PLUGIN_ROOT, or restart Claude Code so both load from one plugin root. Use --cli codex/agy for this dispatch in the meantime." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == configdir ]] && printf '%s\n' "Error: grok dispatch refused — ~/.grok is missing, or is a symlink. A symlinked config directory can be pointed into the reviewed tree, which would hand the branch both the sandbox profile and the grok binary. Replace it with a real directory." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == containment ]] && printf '%s\n' "Error: grok dispatch refused — ~/.grok or ~/.local/bin sits INSIDE the checkout being reviewed, so the branch controls the profile and the binary. Run the review from a checkout that does not contain your home config." && return 0
  [[ "${_GROK_PREFLIGHT_WHY:-profile}" == binary ]] && printf '%s\n' "Error: grok dispatch refused — no grok executable on the pinned PATH (~/.grok/bin, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, /usr/bin, /bin), or the first one found resolves into the reviewed tree. Install grok in one of those, or remove the shadowing entry." && return 0
  printf '%s\n' "Error: grok dispatch refused — ~/.grok/sandbox.toml is missing, is not a regular file, or could not be checked. This lane runs under the CUSTOM profile 'busdriver-grok-review' because built-in profiles fail OPEN, and it must be defined in YOUR ~/.grok/sandbox.toml (a repo-local .grok/sandbox.toml would let the reviewed branch define its own containment). With no file yet, copy docs/examples/grok-sandbox.toml there, taken from the installed busdriver plugin, never from a checkout under review. A link is refused: replace it with a regular file built from that installed example plus the profiles you use, never a blind copy of the link's target (it may sit in a checkout under review), and retry. Do not append to an existing file on this message: that is safe only on a profile-migrate refusal. An existing file without the old [profiles.busdriver-review] block is outside that migration: back it up and rebuild it from the example. Use --cli codex/agy for this dispatch in the meantime."
}

# ── grok Hindsight prefetch ───────────────────────────────────────────────
# grok shows the model no SessionStart or UserPromptSubmit hook context
# (vectorize-io/hindsight#5467), and the busdriver-grok-review sandbox can neither
# run node nor read the Hindsight token. So the prompt-matched pages are
# fetched HERE, outside the sandbox, and passed on the grok `env` line as
# BUSDRIVER_GROK_HINDSIGHT; the operator's global PostToolUse hook
# (skills/dispatch-cli/grok-hooks/busdriver-memory.py) puts them in front of
# the model. Read-only: see grok-hindsight-prefetch.py. Empty on any failure,
# and the review runs without it.
#
# Call it only in the branch where grok_sandbox_preflight passed: it runs under
# the PATH and HOME the preflight derived, and relies on the loader variables
# the preflight already blanked. Same parent-side rules as the preflight —
# globals, no `local`/`return`, absolute paths only — and it always exits 0,
# because dispatch.sh runs under `set -e`. $1 is the query; only its head is used.
# An operator's HINDSIGHT_DISABLED skips it, with the values Hindsight itself
# reads as true: 1, true, yes or on, in any case.
grok_hindsight_prefetch() {
  _GROK_HINDSIGHT_CTX=''
  _GHP_CHILD="${_bd_self_dir:+$_bd_self_dir/grok-hindsight-prefetch.py}"
  # A blueprint review prompt opens with the ~2 KB static rubric, so query from
  # the document after run-design-review-loop.sh's "Document to review:" line.
  _GHP_QUERY="${1#*$'\nDocument to review:\n'}"
  _GHP_OFF="$(/usr/bin/printf '%s' "${HINDSIGHT_DISABLED:-}" | /usr/bin/tr -d '[:space:]' | /usr/bin/tr '[:upper:]' '[:lower:]')"
  case "$_GHP_OFF" in 1|true|yes|on) _GHP_OFF=1 ;; *) _GHP_OFF='' ;; esac
  [[ -z "$_GHP_OFF" && -f "$_GHP_CHILD" && ! -L "$_GHP_CHILD" && -n "${_GROK_TRUSTED_HOME:-}" ]] && {
    _GROK_HINDSIGHT_CTX="$(/usr/bin/env -i PATH="$_GROK_PINNED_PATH" HOME="$_GROK_TRUSTED_HOME" \
      /usr/bin/python3 -I "$_GHP_CHILD" <<<"${_GHP_QUERY:0:2000}")" || _GROK_HINDSIGHT_CTX=''
  }
  # shellcheck disable=SC2269  # a no-op assignment, so the function exits 0
  _GROK_HINDSIGHT_CTX="${_GROK_HINDSIGHT_CTX}"
}

execute_review() {
  _ER_CLI="$1"
  # #803: PASS-minting dispatch uses positional $2 only.
  _ER_DURATION="${3:-1200}"

  _bd_review_pinned_bin=""
  _BD_CODEX_PINNED_BIN=""
  _ER_RC=0
  # #803: route resolution may pass an absolute pinned binary; match arms on basename.
  # Absolute pins into checkout refuse via single terminal exit — no fallthrough into main case.
  case "$_ER_CLI" in
    /*)
      if _trusted_cli_dir_in_checkout "$_ER_CLI"; then
        /usr/bin/printf '%s\n' "busdriver: review CLI path resolves inside the reviewed checkout — refusing." >&2
        _ER_RC=1
      else
        # #803: absolute pin must equal the trusted resolver hit for its enum name.
        _ER_PIN_BASE=$(/usr/bin/basename -- "$_ER_CLI")
        case "$_ER_PIN_BASE" in
          codex.js) _ER_PIN_BASE=codex ;;
        esac
        _ER_TRUSTED=$(_resolve_trusted_cli_bin "$_ER_PIN_BASE") || _ER_TRUSTED=""
        if [[ -z "$_ER_TRUSTED" || "$_ER_CLI" != "$_ER_TRUSTED" ]]; then
          /usr/bin/printf '%s\n' "busdriver: review CLI absolute path is not the trusted resolver hit for '$_ER_PIN_BASE' — refusing." >&2
          _ER_RC=1
        else
          _bd_review_pinned_bin="$_ER_CLI"
          _ER_CLI="$_ER_PIN_BASE"
        fi
      fi
      ;;
  esac

  if [[ "$_ER_RC" != 0 ]]; then
    _bd_exit_as "$_ER_RC"
  else

  # IMPORTANT: Caller MUST wrap this call to handle non-zero exits under set -e:
  #   execute_review ... || exit_code=$?
  #   case ${exit_code:-0} in 3) handle_builtin ;; 0) handle_pass ;; *) handle_fail ;; esac
  #
  # `none` is NOT handled here — caller intercepts before calling execute_review.
  # Codex uses the app-server protocol via _execute_codex() when the official
  # plugin is installed, falling back to direct CLI. Other CLIs use stdin piping.
  case "$_ER_CLI" in
    codex)
      if [[ -n "$_bd_review_pinned_bin" ]]; then
        _BD_CODEX_PINNED_BIN="$_bd_review_pinned_bin"
      fi
      _execute_codex "$2" "$_ER_DURATION" ;;
    # agy takes the prompt as `--print`'s ARGV VALUE. The former
    # (see _agy_argv_limit / _agy_prompt_oversize above for the size ceiling)
    # `--print /dev/stdin` idiom read fd 0 on agy v1.0.0, but 1.1.x treats the
    # value as literal prompt text: agy answers "It looks like you just sent
    # `/dev/stdin`" — prose, never JSON — so the reviewer slot failed as "Output
    # was not valid JSON", and silently degraded blueprint
    # coverage below FULL (which withholds the PASS marker entirely). 1.1.4 has no
    # file-input flag and bare `--print` errors with "flag needs an argument", so
    # argv is the only delivery path. SIZE CEILING: the binding limit is NOT the
    # ~1 MB ARG_MAX the old comment cited but Linux's per-argument MAX_ARG_STRLEN
    # (32 pages - 1 = 131071 B), which getconf does not report and which applies to
    # the prompt as a single argv element. Review prompts run ~40-100 KB, so the
    # headroom is real but modest — roughly 30% at the top end, not the 10x the old
    # comment implied. Exceeding it fails loudly (E2BIG at exec) rather than
    # silently truncating — and the agy branch below pre-flights the size via
    # _agy_bytelen/_agy_prompt_oversize, so an oversize prompt is refused with a
    # actionable message rather than reaching exec at all.
    # SAFETY MODEL (#424) — --sandbox always; --dangerously-skip-permissions is
    # OPT-IN PER CALLER, never a blanket default:
    #   --sandbox                       = the CONTAINMENT layer. "Terminal
    #     restrictions enabled": shell/writes/fetch are blocked at the sandbox
    #     layer regardless of permission approval. This is dispatch.sh's readonly
    #     posture, and dispatch.sh must DROP --sandbox to get a WRITE-capable agy
    #     (its skip-permissions write path omits --sandbox) — direct in-repo
    #     evidence that --sandbox contains terminal actions even when the
    #     permission layer approves them.
    #   --dangerously-skip-permissions  = removes the APPROVAL layer only. agy
    #     drives its review through the `command`/`read_file` tools; in headless
    #     `--print` mode agy cannot prompt for tool permission, so WITHOUT this
    #     flag every tool request auto-denies ("no output produced — a tool
    #     required the read_file/command permission that headless mode cannot
    #     prompt for") and the reviewer slot dies, silently degrading blueprint
    #     coverage below FULL (which withholds the PASS marker). agy 1.1.4 has no
    #     per-tool --allowed-tools flag and reads permission allow-rules only from
    #     the user-global ~/.pi/agent/settings.json (not a repo-local one), so a
    #     scoped allow-list is not shippable plugin config — the documented remedy
    #     is this flag.
    # WHY OPT-IN: execute_review is SHARED by every review flow (litmus commit/PR
    #   review of arbitrary, possibly-untrusted diffs also routes here when agy is
    #   the CLI). Auto-approving agy's tool requests on untrusted prompt content
    #   lets a prompt-injected diff induce reads of sensitive local files whose
    #   contents surface in the reviewer output (--sandbox blocks writes/network,
    #   not this read-then-report exfil). So the flag is gated on
    #   BUSDRIVER_AGY_REVIEW_SKIP_PERMS=1, set ONLY by callers whose trust model
    #   justifies it — blueprint-review, reviewing operator-authored design docs.
    #   Unset (the shared default), agy stays --sandbox-only and drops the voice
    #   if it can't read headless — exactly today's behavior, no widened surface.
    # Align --print-timeout with our outer duration so agy's internal 5m default
    # doesn't abort before _portable_timeout does.
    # `--add-dir "$PWD"` (#686): the reviewer must be scoped to the CWD — the
    # tree under review — because unscoped agy resolves its own remembered
    # workspace and can cite a DIFFERENT checkout with confident file:line
    # refs and no error. Same flag dispatch.sh's agy arm passes; execute_review
    # builds its own argv, so it must pass it itself.
    agy)     _bd_agy_bin=""
             if [[ -n "$_bd_review_pinned_bin" ]]; then
               _bd_agy_bin="$_bd_review_pinned_bin"
             else
               _bd_agy_bin="$(_resolve_trusted_cli_bin agy)"
             fi
             if [[ -z "$_bd_agy_bin" ]]; then
               /usr/bin/printf '%s\n' "busdriver: agy is missing or resolves inside the reviewed checkout — refusing review dispatch." >&2
               _bd_exit_as 1
             else
               _agy_perm=()
             if [[ "${BUSDRIVER_AGY_REVIEW_SKIP_PERMS:-0}" == "1" ]]; then
               _agy_perm=(--dangerously-skip-permissions)
             fi
             if _agy_stream_input_supported "$_bd_agy_bin"; then
               # agy >=1.2: stream-json stdin rung (#840) — see _agy_stream_review.
               _agy_stream_review "$_bd_agy_bin" "$2" "$_ER_DURATION"
             elif _agy_wants_argv_prompt "$_bd_agy_bin"; then
               # argv transport only: oversize is an argv-ceiling problem (>=1.1).
               # 1.0.x uses stdin and must not be rejected by this check (#803).
               if _agy_prompt_oversize "$(_agy_bytelen "$2")"; then
                 /usr/bin/printf '%s\n' "agy: review prompt is $(_agy_bytelen "$2")B, over the argv ceiling ($(_agy_argv_limit)B) — agy >=1.1 has no file-input flag. Split the diff or route this review to codex" >&2
                 _bd_exit_as 1
               else
               # argv transport: the child gets the prompt as an argument and never
               # reads fd 0, so piping it would SIGPIPE the writer under pipefail
               # (rc=141 on a >64 KB prompt despite a valid review). `none` is
               # passed as an ARGUMENT so no env can forge or clear it.
               _agy_guarded_review "$_bd_agy_bin" agy "$2" "$_ER_DURATION" none-review \
                 "$_bd_agy_bin" --sandbox --add-dir "$PWD" ${_agy_perm[@]+"${_agy_perm[@]}"} --print-timeout "${_ER_DURATION}s" --print "$2"
               fi
             else
               # agy 1.0.x resolves --print's value as a PATH, so fd 0 works and
               # the argv size ceiling and exposure do not apply on this rung.
               _agy_guarded_review "$_bd_agy_bin" agy "$2" "$_ER_DURATION" pipe-review \
                 "$_bd_agy_bin" --sandbox --add-dir "$PWD" ${_agy_perm[@]+"${_agy_perm[@]}"} --print-timeout "${_ER_DURATION}s" --print /dev/stdin
             fi
             fi ;;
    # Grok (xAI Grok Build) added 2026-05-26 for blueprint-review reviewer_3.
    #
    # SAFETY MODEL (must match dispatch.sh's grok case — single source of truth
    # for the threat model lives there; this is the mirrored summary. The two
    # argv lists are pinned together by tests/test-grok-sandbox-arm.sh so they
    # cannot drift):
    #   * --sandbox strict: kernel-enforced (Seatbelt/Landlock). Reads confined
    #     to CWD + system paths. Does NOT block CWD writes — its write set is
    #     CWD + ~/.grok/ + temp dirs.
    #   * --deny 'Bash(*)': shell exec denied by policy.
    #   * --deny 'Edit': write/edit tool class denied, inside the project root
    #     and outside it. Required because strict permits CWD writes and a Bash
    #     deny alone does not gate the write tool.
    #   * --deny 'MCPTool(*)': MCP is a separate permission class the Bash and
    #     Edit denies do not reach, and a write/exec-capable MCP server would
    #     bypass both under a CWD-writable strict profile. grok's own
    #     websearch/webfetch classes are unaffected.
    #   * HINDSIGHT_DISABLED=1: grok never shows SessionStart or
    #     UserPromptSubmit hook context to the model (vectorize-io/hindsight#5467),
    #     so a review read nothing and only retained its transcript. The pages
    #     come back through grok_hindsight_prefetch + BUSDRIVER_GROK_HINDSIGHT
    #     instead (see that function; off until #1732). Revisit when that issue is fixed.
    #   * GROK_CLAUDE_HOOKS_ENABLED=0 / GROK_CURSOR_HOOKS_ENABLED=0: hooks run
    #     outside the permission system, so no deny rule reaches them, and
    #     under strict anything grok spawns can write the CWD. Measured
    #     2026-08-19 (GROK_HOOK_DEBUG + GROK_HOOKS_LOG), grok loads NO project
    #     hook source here (`project_sources=0`), so this is defense-in-depth
    #     against a future version that does, not a live hole being plugged —
    #     see the dispatch.sh block for the full measurement and for why a
    #     marker file is not evidence. Set via `env` so an inherited value
    #     cannot re-enable them.
    #   * The grok USER-CONFIG is not part of the boundary. The pre-2026-08-19
    #     model claimed safety required "always approve" DISABLED; re-measured,
    #     shell exec and out-of-tree writes succeeded under that setting too.
    #   * Residuals, in full in the dispatch.sh block: a kernel fail-open
    #     degrades this to policy-only containment (the denies still hold, so
    #     it lands on the old `readonly` posture, not below it); strict permits
    #     CWD writes by SPAWNED processes, which matters only for hooks, and no
    #     project hook source loads here; /tmp stays writable; network egress
    #     is not blocked on macOS.
    #   * Threat surface here: blueprint-review feeds design-document content
    #     into this path, so a prompt-injected design doc is in scope. With the
    #     flags above it can no longer obtain shell or write actions; the
    #     residual is exfiltration of CWD-readable content via grok's own web
    #     tools (network egress is not blocked on macOS).
    #
    # The stderr warning below is captured by run-design-review-loop.sh into
    # the per-reviewer raw file (e.g. grok-raw.txt). It will not surface to
    # the operator in real time the way dispatch.sh's stderr does, but it
    # remains in the audit trail.
    #
    # --max-turns 150: grok counts every internal message; review prompts
    # often consume 50-100 turns; 150 is the safety margin (max_turns_exceeded
    # is destructive — whole output discarded — so err generous, not tight).
    # --prompt-file /dev/stdin: bypasses argv length limits (mirrors agy's
    # --print pattern).
    grok)    # The explicit "" is the no-override argument. The parameter exists
             # only so tests can point the check at a fixture; passing it
             # explicitly here says so at the call site, and keeps shellcheck
             # from reading a parameter no caller ever supplies (SC2119/SC2120)
             # as a sign the argument was forgotten.
             # The profile name is a literal, here and on the grok line, never a
             # variable (#1227). The wrapper lives in this file, so this call
             # site cannot be paired with an older one and needs no echo-back.
             if grok_sandbox_preflight "" busdriver-grok-review private-home && grok_auth_ready "$_ER_DURATION" && grok_review_home_open "$_ER_DURATION"; then
             /usr/bin/printf '%s\n' "Note: grok blueprint-review dispatch — containment is --sandbox busdriver-grok-review (custom kernel profile; refuses to start if unenforceable) + --deny Bash/Edit/MCPTool (dispatcher-side; the grok user-config is NOT part of the boundary). Residual: network egress is not blocked on macOS. See scripts/lib/resolve-cli.sh and skills/dispatch-cli/scripts/dispatch.sh grok-case comments for the full threat model." >&2
             # The loader blanks are an assignment PREFIX on the helper call,
             # not argv words: the helper execs "$@", where `LD_PRELOAD=` would
             # be taken as the command name. They must be in the environment
             # before /usr/bin/env is exec'd, because the dynamic loader acts on
             # them while loading env itself — too early for env's own `-i`.
             # GROK_AUTH_EARLY_INVALIDATION_SECS=0: grok would renew a login with under 5
             # minutes left, inside the private home, where the new one is lost.
             # grok_auth_ready has made sure that it outlives this run.
             # No prefetch until #1732: the private grok home leaves out the hook that
             # would show its pages, so the review would wait for nothing.
             _GROK_HINDSIGHT_CTX=''
             _GRH_RC=0
             # No CLAUDE_MEM_WORKER_PORT here: a repo can set it, so the memory hook
             # reads the port from the trusted home's ~/.claude-mem/settings.json.
             LD_PRELOAD='' LD_AUDIT='' LD_LIBRARY_PATH='' \
             DYLD_INSERT_LIBRARIES='' DYLD_LIBRARY_PATH='' \
             _run_review_with_retries grok "$2" "$_ER_DURATION" pipe \
               /usr/bin/env -i PATH="$_GROK_PINNED_PATH" \
               HOME="$_GROK_TRUSTED_HOME" GROK_HOME="$_GROK_REVIEW_HOME" \
               GROK_CLAUDE_HOOKS_ENABLED=0 GROK_CURSOR_HOOKS_ENABLED=0 HINDSIGHT_DISABLED=1 \
               GROK_AUTH_EARLY_INVALIDATION_SECS=0 \
               BUSDRIVER_GROK_HINDSIGHT="$_GROK_HINDSIGHT_CTX" \
               TMPDIR="$_GROK_REVIEW_HOME/sessions/tmp" \
               grok --prompt-file /dev/stdin --max-turns 150 --sandbox busdriver-grok-review --deny 'Bash(*)' --deny 'Edit' --deny 'MCPTool(*)' || _GRH_RC=$?
             # Deleting the home must not replace the review's status (124 included).
             grok_review_home_close
             _bd_exit_as "$_GRH_RC"
             else
               grok_preflight_hint >&2
               # `[[ -n "" ]]` and not `false` or `return 1`: a keyword cannot be
               # shadowed by an exported function, and this arm's status is what
               # the caller reads.
               [[ -n "" ]]
             fi ;;
    # Session-env injection (#570; closed by #803). A hostile repo's committed
    # settings.json can export BASH FUNCTIONS (BASH_FUNC_jq%%, BASH_FUNC_source%%,
    # …) that override even shell builtins and `command`, so no inline hardening in
    # an arm can defend against them. The boundary is the entry point instead:
    # every review-execution entry point (the litmus and blueprint loops, their
    # init scripts, dispatch.sh) starts as `#!/bin/bash -p`, so its own shell
    # imports nothing; the review loops rebuild their environment once
    # with `env -u` (the BD803-CLEAN-ENV block), so no descendant re-imports a
    # BASH_FUNC_*; and dispatch.sh starts every child under `env -i`.
    # tests/test-trusted-review-cli.sh pins all three behaviourally. The four
    # indirect, non-review sourcers named in the NOTE above _detect_json_parser
    # are outside this boundary.
    builtin) echo "BUILTIN_FALLBACK"; _bd_exit_as 3 ;;
    unsupported:*)
             # CLI was rejected upstream (deprecated/removed). Migration warning
             # was already emitted to stderr by resolve_role_cli; surface the
             # cause cleanly here instead of falling through to the wildcard
             # "Unsupported CLI: unsupported:amp" garbage.
             _ER_UNSUPPORTED_CLI="${_ER_CLI#unsupported:}"
             echo "busdriver: review CLI '$_ER_UNSUPPORTED_CLI' is no longer supported; use codex, agy, or grok" >&2
             _bd_exit_as 1 ;;
    missing:*)
             # CLI is configured but not installed. Same surface-clean intent as
             # unsupported:* above — let the caller see a recognizable failure
             # mode rather than a garbled wildcard match.
             _ER_MISSING_CLI="${_ER_CLI#missing:}"
             echo "busdriver: review CLI '$_ER_MISSING_CLI' is configured but not installed" >&2
             _bd_exit_as 1 ;;
    *)       echo "Unsupported CLI: $_ER_CLI" >&2; _bd_exit_as 1 ;;
  esac
  fi
}

# #803: disk-fresh --print-trusted-cli <name>.
if [[ "${BASH_SOURCE[0]-}" = "${0-}" && "${1:-}" = "--print-trusted-cli" ]]; then
  _resolve_trusted_cli_bin "${2-}"
  exit $?
fi

# #803: disk-fresh --print-trusted-companion.
if [[ "${BASH_SOURCE[0]-}" = "${0-}" && "${1:-}" = "--print-trusted-companion" ]]; then
  _resolve_codex_companion
  if [[ -n "${_CODEX_COMPANION:-}" && "$_CODEX_COMPANION" != "none" ]]; then
    /usr/bin/printf '%s\n' "$_CODEX_COMPANION"
    exit 0
  fi
  exit 1
fi

# #803: disk-fresh operator home / review PATH / outside-checkout gates.
if [[ "${BASH_SOURCE[0]-}" = "${0-}" && "${1:-}" = "--print-trusted-home" ]]; then
  _pth="$(_trusted_operator_home)" || _pth=
  if [[ -n "$_pth" && "$_pth" == /* ]]; then
    /usr/bin/printf '%s\n' "$_pth"
    exit 0
  fi
  exit 1
fi
if [[ "${BASH_SOURCE[0]-}" = "${0-}" && "${1:-}" = "--print-review-dispatch-path" ]]; then
  _prd="$(_review_dispatch_path "${2-}" "${3-}")" || _prd=
  if [[ -n "$_prd" ]]; then
    /usr/bin/printf '%s\n' "$_prd"
    exit 0
  fi
  exit 1
fi
if [[ "${BASH_SOURCE[0]-}" = "${0-}" && "${1:-}" = "--outside-checkout" ]]; then
  if _trusted_cli_dir_in_checkout "${2-}"; then exit 0; else exit 1; fi
fi

# #803: --under-git-checkout (exit 0 only with .git root; no-.git => 1).
if [[ "${BASH_SOURCE[0]-}" = "${0-}" && "${1:-}" = "--under-git-checkout" ]]; then
  # shellcheck disable=SC2016
  /usr/bin/env -i PATH=/usr/bin:/bin /bin/bash --noprofile --norc -c '
p=${1-}
[ -n "$p" ] || exit 1
d=$p
[ -d "$d" ] || d=$(/usr/bin/dirname -- "$d")
d=$(cd -P -- "$d" 2>/dev/null && pwd -P) || exit 1
[ -n "$d" ] || exit 1
root=$d
while [ -n "$root" ] && [ "$root" != / ]; do
  [ -e "$root/.git" ] && exit 0
  case $root in
    */*) root=${root%/*} ;;
    *) root=/ ;;
  esac
done
exit 1
' bash "${2-}"
  exit $?
fi

# ── Machine-readable interface (--json) ─────────────────────────
# Guard: only runs when executed directly, not when sourced
if [[ "${BASH_SOURCE[0]}" = "$0" ]] && [[ "${1:-}" = "--json" ]]; then
  configured="${BUSDRIVER_REVIEW_CLI:-auto}"
  resolved=$(resolve_review_cli)
  version=""
  case "$resolved" in
    codex|agy|grok) version=$(get_cli_version "$resolved") ;;
    builtin|none|missing:*|unsupported:*) version="n/a" ;;
  esac

  # Sanitize strings for JSON (strip quotes, backslashes, newlines)
  _json_safe() { tr -d '"\\\n' | head -1; }

  configured=$(echo "$configured" | _json_safe)
  resolved=$(echo "$resolved" | _json_safe)
  version=$(echo "$version" | _json_safe)

  # Report availability for all supported CLIs
  clis_json=""
  # grok included here for accurate availability metadata (not auto-detect);
  # downstream consumers inspecting `clis[resolved]` get an entry when the
  # resolved CLI is grok (e.g., via explicit BUSDRIVER_REVIEW_CLI=grok or the
  # blueprint-review.reviewer_3 route). It is not auto-detected — see Step 5's
  # exclusion comment.
  for cli in codex agy grok; do
    avail=$(is_cli_available "$cli" && echo true || echo false)
    ver=$(get_cli_version "$cli" | _json_safe)
    clis_json="${clis_json}\"${cli}\":{\"available\":${avail},\"version\":\"${ver}\"},"
  done
  clis_json="{${clis_json%,}}"

  printf '{"configured":"%s","resolved":"%s","version":"%s","clis":%s}\n' \
    "$configured" "$resolved" "$version" "$clis_json"
  exit 0
fi
