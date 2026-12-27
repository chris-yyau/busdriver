#!/bin/bash
# ultra-oracle.sh — the ONLY surface that consults ChatGPT Pro (Layer-2), through the operator's
# signed-in ego lite browser (ADR 0069).
# Fails CLOSED: prints ONE typed status token; callers MUST surface it, never
# silently skip. Reuses resolve-cli.sh _portable_timeout + is_cli_available.
# Harness-neutral; no bash-4-isms (no associative arrays / mapfile).
# Conditional style: [[ ]] for string/file tests; POSIX [ ] for integer -gt/-ge
# comparisons. `[ ]` does base-10 strtol with NO arithmetic evaluation, which
# avoids [[ ]]'s octal-parse of leading-zero values (e.g. "09999") AND its
# command-substitution-in-arithmetic injection surface (e.g. RHS "a[$(cmd)]").
# Portable dir resolution. BASH_SOURCE is unset under zsh (and other non-bash shells), where
# `dirname "${BASH_SOURCE[0]}"` silently collapses to "." and mis-sources the sibling libs from
# the CWD — functions end up undefined with no error. Guard loudly: this lib is bash-only, so
# fail closed rather than half-load.
if [ -z "${BASH_SOURCE:-}" ]; then
  echo "ultra-oracle.sh: ERROR — must be sourced under bash (BASH_SOURCE unset; zsh/other shells mis-resolve the script dir and half-load)" >&2
  # shellcheck disable=SC2317  # reached when sourced under a non-bash shell
  return 1 2>/dev/null || exit 1
fi
_ULTRA_ORACLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_ULTRA_ORACLE_DIR}/ultra-oracle-config.sh"   # also transitively sources resolve-cli.sh
# shellcheck source=/dev/null
source "${_ULTRA_ORACLE_DIR}/ultra-oracle-ego.sh"   # the ego lite transport (ADR 0069)
# shellcheck source=/dev/null
source "${_ULTRA_ORACLE_DIR}/ultra-oracle-verdict.sh"   # hints, acceptance and publication

# _ultra_oracle_verdict_ok <file> -> 0 if the file holds a usable verdict.
# A usable verdict must be more than a degenerate token. The oracle browser engine can
# exit 0 yet write a near-empty body (observed live: a 2-byte "I\n" when extraction
# races the response stream or the ChatGPT session is stale). A bare `-s` (non-empty)
# check accepts that and renders junk as a successful verdict (false-ok). Require a
# minimum count of NON-WHITESPACE bytes so single-token captures ("I", "ok", "n/a")
# fail closed while any real one-sentence advisory passes. Tunable via
# ULTRA_ORACLE_MIN_VERDICT_BYTES (default 8; invalid/empty/zero falls back to 8).
# Note: wc -c counts bytes, not Unicode characters — multibyte chars count more than
# one toward the floor. ASCII verdicts dominate in practice; the byte floor is the
# correct primitive here (we're guarding against near-empty captures, not charset issues).
_ultra_oracle_verdict_ok() {
  local f="$1" min nonws
  min="${ULTRA_ORACLE_MIN_VERDICT_BYTES:-8}"
  case "$min" in ''|*[!0-9]*|0) min=8;; esac
  [[ -s "$f" ]] || return 1
  nonws="$(tr -d '[:space:]' < "$f" 2>/dev/null | wc -c | tr -dc '0-9')"
  [[ -n "$nonws" ]] || return 1
  [ "$nonws" -ge "$min" ]
}

# _ultra_oracle_diagnose_hint <err-file> -> the operator sentence for the first reason in a
# consult's .err. Prints nothing for an unreadable or empty file.
_ultra_oracle_diagnose_hint() {
  local r
  [[ -r "$1" ]] || return 0
  r="$(head -1 "$1" 2>/dev/null)"
  [[ -n "$r" ]] && _uora_hint "$r"
  return 0
}

# ---- concurrent-consult browser mutex (issue #477 Cause 2) --------------------------------
# The transport drives ONE shared browser: the operator's ego lite (ADR 0069), whose ChatGPT home pages
# share one draft. Two consults at once — e.g. a
# council in one session and a plan-review in another, on the SAME machine — drive that same browser
# concurrently; one hangs or harvests the other's tab. Serialize them with a portable, $HOME-anchored
# file mutex (macOS ships no flock(1)). This serializes SAME-MACHINE consults, which is #477's scope
# (a solo operator's overlapping council/plan-review); a serve shared across machines/accounts is a
# KNOWN limitation the local lock can't cover (so are sessions with different $HOMEs; ADR 0069) — cross-client serialization is the serve's job (see the
# remoteHost branch). The lock is published ATOMICALLY WITH its
# metadata via ln(1) — a hardlink from a fully-written temp file, which fails if the target exists
# (O_EXCL) — so a visible lock ALWAYS carries valid holder metadata; there is no create-then-write
# window that could wedge it. Acquire is a plain atomic `ln`; a dir that cannot support it is an
# ERROR (a consult never runs unlocked). ONLY the
# owner ever removes its lock, and it does so nonce-checked — there is DELIBERATELY no auto-reclaim.
# Why: no portable, suspension-safe liveness signal exists here. bash 3.2 exposes no $BASHPID, so a
# disowned consult's real pid is unknowable ($$ is the parent wrapper's); and "the deadline passed" is
# equally true of a merely SUSPENDED holder, so any age/deadline-based reclaim (even one behind an
# exclusive reclaim-right) can remove a lock a stopped holder still owns and later have it resume and
# delete a successor — concurrent drive (#477 review, rounds 3-8). With no reclaimer, no party can
# mutate a held lock, so both acquire and release are race-free under arbitrary suspension. The one
# cost is a CRASHED holder's lock persists: contenders wait, surface a manual `rm -f`
# pointer when they give up, then fail closed — a stuck advisory consult (non-gating), never a silent double-drive. The
# recorded deadline is used only to label that diagnostic. Best-effort serialization, not a security
# gate — the shared browser is a soft resource; this hardens the unlocked status quo without ever
# trading safety for automatic crash recovery that portable shell cannot provide correctly.
_ultra_oracle_lock_file() {
  # Deterministic PER-USER lock path for <key>, anchored at $HOME — NOT $TMPDIR, which varies per
  # process (two sessions sharing one browser could get $TMPDIR vs /tmp and never meet, bypassing
  # serialization). Consults sharing an attached browser share $HOME. cksum is POSIX; hashing keeps
  # odd characters (profile paths, hostnames) out of the filename.
  local root h
  root="${HOME:-/tmp}/.cache/busdriver"; mkdir -p "$root" 2>/dev/null
  h="$(printf '%s' "$1" | cksum 2>/dev/null | tr -dc '0-9')"; [[ -n "$h" ]] || h=0
  printf '%s/ultra-oracle.%s.lock' "$root" "$h"
}
_ultra_oracle_lock_recovery_line() { # <lockfile> [<why it is shown>]
  local pid="" tag="" re='^[0-9a-f]{16}$'
  [ -f "$1" ] && { read -r _ _ pid tag <"$1"; } 2>/dev/null   # a FIFO there would block the read
  case "$pid" in ''|*[!0-9]*) pid='?' ;; esac
  [[ "$tag" =~ $re ]] || tag='?'
  echo "ultra-oracle: ${2:-gave up waiting for the consult lock}: $1 (pid $pid, run $tag). Its age proves nothing. To clear it: check that 'ps -p $pid' shows no process, delete $(_uora_base)/run-$tag/permit if it is there, close any 'uora $tag' space in ego lite, and then, ONLY if the lock still names pid $pid and run $tag, rm -f '$1'" >&2
}
_ultra_oracle_browser_lock() {
  # <key> <wait-secs> <holder-cap> [<give-up-epoch>] [<core pid>] [<run tag>] -> rc 0 with
  # "<lockfile>\t<nonce>" in _UORA_LOCK_HANDLE; rc 1 when not acquired in time (a waiter that gives up on a
  # HELD lock prints the recovery line). It runs in the caller's own shell, never in $( ), so a signal
  # interrupts its wait, and it sets the handle BEFORE its ln, so a signal between the two cannot strand
  # the lock (the unlock checks the nonce, so a handle for a lock never taken is harmless);
  # rc 2 when the lock dir cannot support atomic locking. <holder-cap> sizes the recorded deadline.
  local key="$1" wait="$2" hcap="$3" giveup="${4:-}" lf now waited=0 tmp nonce deadline
  _UORA_LOCK_HANDLE=""
  case "$wait" in ''|*[!0-9]*) wait=600 ;; esac
  case "$hcap" in ''|*[!0-9]*|0) hcap=600 ;; esac
  case "$giveup" in *[!0-9]*) giveup="" ;; esac
  lf="$(_ultra_oracle_lock_file "$key")"
  printf -v nonce '%04x%04x%04x' "$RANDOM" "$RANDOM" "$RANDOM"
  tmp="$(mktemp "${lf}.XXXXXX" 2>/dev/null)" || tmp=""
  if [[ -z "$tmp" ]] || ! ln "$tmp" "${tmp}.lnk" 2>/dev/null; then
    [[ -n "$tmp" ]] && rm -f "$tmp" "${tmp}.lnk" 2>/dev/null
    echo "ultra-oracle: the lock dir cannot support atomic locking — failing closed (a consult never runs unlocked)" >&2
    return 2
  fi
  rm -f "$tmp" "${tmp}.lnk" 2>/dev/null
  while :; do
    now="$(_uora_now)" || { echo "ultra-oracle: cannot read the clock — failing closed" >&2; return 2; }
    # The give-up time bounds the acquire itself, not only the wait: a waiter that wakes past it,
    # or a caller already past it, never takes the lock.
    if [ -n "$giveup" ] && [ "$now" -ge "$giveup" ]; then
      [[ -e "$lf" ]] && _ultra_oracle_lock_recovery_line "$lf"
      return 1
    fi
    deadline=$(( now + hcap + 120 ))
    tmp="$(mktemp "${lf}.XXXXXX" 2>/dev/null)" \
      || { echo "ultra-oracle: the lock dir became unwritable — failing closed" >&2; return 2; }
    _UORA_LOCK_HANDLE="$lf"$'\t'"$nonce"
    if printf '%s %s %s %s\n' "$nonce" "$deadline" "${5:-}" "${6:-}" > "$tmp" 2>/dev/null && [[ -s "$tmp" ]] \
       && [[ ! -d "$lf" ]] && ln "$tmp" "$lf" 2>/dev/null; then   # into a directory, ln would always succeed
      rm -f "$tmp" 2>/dev/null
      return 0
    fi
    _UORA_LOCK_HANDLE=""
    rm -f "$tmp" 2>/dev/null
    if [ "$waited" -ge "$wait" ]; then
      [[ -e "$lf" ]] && _ultra_oracle_lock_recovery_line "$lf"
      return 1
    fi
    _uora_nap 1; waited=$(( waited + 1 ))
  done
}
_ultra_oracle_browser_unlock() {
  # "<lockfile>\t<nonce>" -> release the lock IF it still records OUR nonce. Race-free with NO
  # coordination primitive precisely because there is NO reclaimer: only the owner ever removes its
  # lock, so no other party can mutate $lf between our read and our rm, and a holder suspended for any
  # length of time simply removes its own still-present lock on resume (nothing could have replaced
  # it). No-op on an empty/degraded handle.
  local h="${1:-}" lf nonce cur
  lf="${h%%$'\t'*}"; nonce="${h#*$'\t'}"
  [[ -n "$lf" && "$nonce" != "$h" ]] || return 0     # no TAB -> empty/degraded handle -> nothing to do
  [[ -f "$lf" && ! -L "$lf" ]] || return 0           # never ours, and a FIFO there would block the read
  cur="$(cat "$lf" 2>/dev/null)"; cur="${cur%% *}"
  [[ "$cur" == "$nonce" ]] && rm -f "$lf" 2>/dev/null
  return 0
}

# ultra_oracle_consult --prompt <t> | --prompt-file <p>  [--context <file>]... \
#   --out <path> [--mode blocking|background] [--timeout-cap-seconds <n>] [--slug <words>]
# Prints exactly one of: ok | skipped:unavailable | skipped:user | timeout | error | dispatched
#
# Every --context file is staged with the prompt into one private text file, under a basename-only
# header, and uploaded as one attachment. --slug is accepted and ignored.
ultra_oracle_consult() { _uora_consult "$@"; }
