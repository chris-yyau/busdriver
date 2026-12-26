#!/bin/bash
# ultra-oracle-ego.sh — the ego lite transport behind ultra_oracle_consult (ADR 0069,
# docs/specs/2026-12-26-ultraoracle-ego-transport-design.md). The core drives ChatGPT itself, one short
# "ego-browser nodejs" call per step; no model takes part. Sourced by ultra-oracle.sh after
# ultra-oracle-config.sh. bash 3.2 floor; jq only as /usr/bin/jq.
_UORA_JQ=/usr/bin/jq
_UORA_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
_UORA_PAGE_DIR="$_UORA_ROOT/scripts/hooks/ultra-oracle-page"
_UORA_MIN_EGO=0.6.5   # the oldest ego-browser this transport was measured with

# _uora_page_ok: every file a call is rendered from is a regular file.
_uora_page_ok() {
  local f
  for f in step j-home j-input j-attached j-send j-id j-press j-facts j-poll j-get j-archive; do
    [ -f "$_UORA_PAGE_DIR/$f.js" ] && [ ! -L "$_UORA_PAGE_DIR/$f.js" ] || return 1
  done
}

# ---- run dir, staging, record ----------------------------------------------------
_UORA_STAGE_MAX=10485760   # 10 MB, headers included

# Outside every repository on purpose: a consumer repo does not gitignore .claude/ultra-oracle/.
_uora_base() { printf '%s/.cache/busdriver/ultra-oracle' "$HOME"; }

_uora_new_run() {
  local base tag rd re='^[0-9a-f]{16}$'
  base="$(_uora_base)"
  ( umask 077; mkdir -p "$base" ) || return 1
  tag="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
  [[ "$tag" =~ $re ]] || return 1
  mkdir -m 700 "$base/run-$tag" || return 1
  rd="$(cd "$base/run-$tag" && pwd -P)" || return 1
  printf '%s\t%s' "$tag" "$rd"
}

_uora_input_ok() { [[ ! -L "$1" && -f "$1" && -r "$1" ]]; }

# Stage one text file: the prompt, then each context under "=== [<n>] <basename> ===" (basename
# only, by design), as one cumulative bounded copy. A FIFO or /dev/zero never gets this far:
# _uora_input_ok accepts regular files only. The `head -c` cap is what bounds a regular file that
# grows while it is read.
_uora_stage() {
  local dst="$1" ptext="$2" pfile="$3" g sz nul ctx=()
  shift 3
  if [[ -n "$pfile" ]]; then
    _uora_input_ok "$pfile" && [[ -s "$pfile" ]] \
      || { echo "ultra-oracle: prompt file '$pfile' is a symlink, not a regular non-empty file, or unreadable" >&2; return 1; }
    [[ "$pfile" == /* ]] || pfile="./$pfile"   # cat reads an operand '-' as stdin, even after --
  fi
  for g in "$@"; do
    _uora_input_ok "$g" || { echo "ultra-oracle: context '$g' is a symlink, not a regular file, or unreadable" >&2; return 1; }
    [[ "$g" == /* ]] && ctx+=("$g") || ctx+=("./$g")
  done
  set -- ${ctx[@]+"${ctx[@]}"}
  # Every read's status is recorded in $dst.rerr, because only head's status survives the pipe.
  # A read that dies of SIGPIPE (141) means head already holds cap+1 bytes, which the size check
  # below rejects anyway, so any recorded failure fails staging: a partial prompt never uploads.
  rm -f -- "$dst.rerr"
  ( umask 077; set +o pipefail
    { if [[ -n "$pfile" ]]; then cat -- "$pfile" || echo "$?" >> "$dst.rerr"; else printf '%s' "$ptext"; fi
      n=0
      for g in "$@"; do n=$((n + 1)); printf '\n=== [%d] %s ===\n' "$n" "${g##*/}"; cat -- "$g" || echo "$?" >> "$dst.rerr"; done
    } 2>/dev/null | head -c $((_UORA_STAGE_MAX + 1)) > "$dst" ) \
    || { rm -f -- "$dst.rerr"; echo "ultra-oracle: staging failed" >&2; return 1; }
  sz="$(wc -c < "$dst" | tr -dc '0-9')"
  [[ -n "$sz" ]] || { rm -f -- "$dst.rerr"; echo "ultra-oracle: cannot measure the staged prompt" >&2; return 1; }
  [ "$sz" -le "$_UORA_STAGE_MAX" ] || { rm -f -- "$dst.rerr"; echo "ultra-oracle: the staged prompt exceeds 10 MB" >&2; return 1; }
  if [ -e "$dst.rerr" ]; then
    rm -f -- "$dst.rerr"; echo "ultra-oracle: an input could not be read in full" >&2; return 1
  fi
  [ "$sz" -gt 0 ] || { echo "ultra-oracle: the staged prompt is empty" >&2; return 1; }
  nul="$(set -o pipefail; LC_ALL=C tr -cd '\000' < "$dst" | wc -c | tr -dc '0-9')" \
    || { echo "ultra-oracle: cannot check the staged prompt for NUL bytes" >&2; return 1; }
  [ "${nul:-1}" -eq 0 ] || { echo "ultra-oracle: an input holds a NUL byte (the upload is a text file)" >&2; return 1; }
}

_uora_sha256() {
  local h re='^[0-9a-f]{64}$'
  if command -v sha256sum >/dev/null 2>&1; then h="$(sha256sum < "$1")"; else h="$(shasum -a 256 < "$1")"; fi || return 1
  h="${h%% *}"
  [[ "$h" =~ $re ]] || return 1
  printf '%s' "$h"
}

# record.json holds no content: hashes, phase, conversation id, status, reason, the closed-set step list and,
# after a held send, J-facts' counts and filtered dialog title.
_uora_record() {
  local rd="$1"
  shift
  [ -f "$rd/record.json" ] || ( umask 077; printf '{}\n' > "$rd/record.json" ) || return 1
  $_UORA_JQ -c "$@" "$rd/record.json" > "$rd/record.json.tmp" && mv -f -- "$rd/record.json.tmp" "$rd/record.json"
}

# ---- seams, clock, resolver, probe --------------------------------------------------------------
# Assigned unconditionally at source time, never read from the environment. In-process tests
# reassign them AFTER sourcing; that is the only override path.
_ULTRA_ORACLE_PLATFORM="$(uname -s 2>/dev/null)"
_ULTRA_ORACLE_PGREP_CMD=(pgrep -x "ego lite")
_ULTRA_ORACLE_OPEN_CMD=(open -g -a "ego lite")
_ULTRA_ORACLE_EGO_BIN=""   # empty: resolve through the trusted resolver
# The one clock. A failed or non-numeric read is rc 1, never an empty "now" that compares false.
_uora_now() { local n; n="$(date +%s 2>/dev/null)" || return 1; case "$n" in ''|*[!0-9]*) return 1 ;; esac; echo "$n"; }

# The whole environment of ego-browser: HOME USER LOGNAME TMPDIR LANG, plus PATH at each call.
_uora_env_init() {
  _UORA_ENV=(HOME="$HOME" USER="${USER-}" LOGNAME="${LOGNAME-}" TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}")
}

# Every loader variable is UNSET (not blanked) in the subshell that runs timeout and env: env -i
# clears the child, but timeout and env themselves would still load with the caller's settings.
_uora_noloader() {
  unset LD_PRELOAD LD_AUDIT LD_LIBRARY_PATH DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH \
    DYLD_FALLBACK_LIBRARY_PATH DYLD_FALLBACK_FRAMEWORK_PATH DYLD_VERSIONED_LIBRARY_PATH DYLD_VERSIONED_FRAMEWORK_PATH
}

# ego-browser and its PATH come from the trusted resolver run under env -i with no loader variable.
_uora_resolve_ego() {
  local bin p r="$_UORA_ROOT/scripts/lib/resolve-cli.sh"
  if [[ -n "$_ULTRA_ORACLE_EGO_BIN" ]]; then
    [[ "$_ULTRA_ORACLE_EGO_BIN" == /* ]] || return 1
    printf '%s\t%s' "$_ULTRA_ORACLE_EGO_BIN" "/usr/bin:/bin"; return 0
  fi
  bin="$(_uora_noloader; /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc "$r" --print-trusted-cli ego-browser 2>/dev/null)" || bin=""
  [[ "$bin" == /* ]] || return 1
  p="$(_uora_noloader; /usr/bin/env -i PATH="${PATH-}" PWD="${PWD-}" /bin/bash --noprofile --norc "$r" --print-review-dispatch-path "$bin" ego-browser 2>/dev/null)" || p=""
  [[ "$p" == /* ]] || return 1
  printf '%s\t%s' "$bin" "$p"
}

# The version, read under the call environment within 15 s. An unparseable or older one fails closed.
_uora_probe() { # <bin> <path>
  local ver rc=0 nl=$'\n' re
  re="${nl}ego-browser ([0-9]+)[.]([0-9]+)[.]([0-9]+)([.][0-9]+)*([[:space:]]|$)"
  ver="$(_uora_noloader; _portable_timeout 15 /usr/bin/env -i "${_UORA_ENV[@]}" PATH="$2" "$1" --version 2>&1)" || rc=$?   # it prints the version on stderr
  [ "$rc" = 0 ] || return 1
  # Its own line only: the output also names Chromium's and Node's versions.
  [[ "$nl$ver" =~ $re ]] || return 1
  _uora_ver_ge "${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}" "$_UORA_MIN_EGO"
}

# _uora_ver_ge <a> <b>: a >= b for dotted x.y.z, numeric per field (bash 3.2: no sort -V needed).
_uora_ver_ge() {
  local IFS=. a b i
  read -r -a a <<< "$1"; read -r -a b <<< "$2"
  for i in 0 1 2; do
    case "${a[$i]:-}${b[$i]:-}" in ''|*[!0-9]*) return 1 ;; esac
    [ "${a[$i]}" -gt "${b[$i]}" ] && return 0
    [ "${a[$i]}" -lt "${b[$i]}" ] && return 1
  done
  return 0
}

# ---- cleanup, sweep -------------------------------------------------------------------------------
# Every exit path: the run dir keeps only record.json. find, not a glob: it also runs in the caller's shell. Its
# -path is a pattern, so the dir's own name is never in it.
_uora_cleanup() { # <rd>
  local left
  [[ -d "$1" && ! -L "$1" ]] || return 0
  # Out of a late call's reach first: it writes by path, so nothing can land in c while find empties it.
  [ ! -d "$1/c" ] || mv -- "$1/c" "$1/gone"
  # Looked at again: Apple's find reports success when it could not delete.
  left="$(cd -- "$1" && { find . -mindepth 1 ! -path ./record.json -delete 2>/dev/null; find . -mindepth 1 ! -path ./record.json; })" \
    && [ -z "$left" ] \
    || { echo "ultra-oracle: the run dir could not be emptied and may hold the prompt or the answer; delete it: $1" >&2; return 1; }
}

# With the mutex held: what a run left goes once its recorded deadline has passed and it is over two hours old. A
# run that still waits for the mutex already has its prompt and permit on disk, whatever its cap. "files" runs
# before the browser starts; "dirs", the empty run dirs, after "open", which closes a leftover space only while
# its run dir exists, and touches the dir, never the files in it, if the space will not close.
_uora_sweep() { # <files|dirs>
  local f d end now
  if [ "$1" = dirs ]; then
    find "$(_uora_base)" -mindepth 1 -maxdepth 1 -type d -name 'run-*' -empty -mmin +120 -delete 2>/dev/null
    return 0
  fi
  now="$(_uora_now)" || return 0
  find "$(_uora_base)"/run-* -mindepth 1 -maxdepth 1 -mmin +120 -print0 2>/dev/null | while IFS= read -r -d '' f; do
    d="${f%/*}" end=0
    if [ -f "$d/record.json" ]; then
      end="$($_UORA_JQ -r '.deadline // 0' "$d/record.json" 2>/dev/null)" || continue   # unreadable: the run may still wait
    fi
    case "$end" in ''|*[!0-9]*) end=0 ;; esac
    [ "$now" -le "$end" ] || rm -rf -- "$f"
  done
  return 0
}

# ---- waiting and calls ----------------------------------------------------------------------------
_UORA_FLOOR=120      # a cap under 120 s would leave the 60 s reserve no browser time
_UORA_RESERVE=60     # the final 60 s are the teardown's: close, publish, clean up, unlock
_UORA_POLL_SECS=15 _UORA_RATE_SECS=60

# _uora_until <epoch>: whole seconds left, 0 when it has passed or the clock cannot be read.
_uora_until() {
  local n
  n="$(_uora_now)" || { echo 0; return 0; }
  if [ "$1" -gt "$n" ]; then echo $(( $1 - n )); else echo 0; fi
}

# _uora_nap <secs>: a sleep in the background, because bash 3.2 defers a trap until a FOREGROUND command
# returns while "wait" is interrupted at once. Cut to the cutoff, or to the teardown's own budget.
_uora_nap() {
  local s="$1" lim="${_UORA_TD_END:-${_UORA_CUTOFF:-}}" left
  if [ -n "$lim" ]; then left="$(_uora_until "$lim")"; [ "$s" -le "$left" ] || s="$left"; fi
  [ "$s" -gt 0 ] || return 0
  sleep "$s" >/dev/null 2>&1 &
  _UORA_NAP=$!
  wait "$_UORA_NAP" 2>/dev/null
  _UORA_NAP=""
  _uora_orphan   # also while another consult holds the lock
}

# _uora_bg <limit-secs> <stdin-file> <cmd…>: runs cmd as its own process group ("set -m" makes the job a
# group leader, measured under /bin/bash 3.2), waits for it, and KILLs the group at the limit.
_uora_bg() {
  local lim="$1" in="$2" rc
  shift 2
  # A signal between a fork and its "=$!" would leave the teardown without that pid: it then reads $! itself,
  # and _UORA_PREV tells it whether $! is new.
  _UORA_PREV="${!:-none}"
  # The braces hide "child setpgid": parent and child both set the group, and under load the child can be second.
  set -m
  { "$@" <"$in" >/dev/null 2>&1 & } 2>/dev/null
  _UORA_JOB=$!
  { ( set +m; sleep "$lim"; kill -KILL -- "-$_UORA_JOB" ) >/dev/null 2>&1 </dev/null & } 2>/dev/null
  _UORA_DOG=$!
  _UORA_PREV=""
  set +m
  wait "$_UORA_JOB" 2>/dev/null; rc=$?
  _UORA_JOB=""
  { kill -KILL -- "-$_UORA_DOG"; wait "$_UORA_DOG"; } 2>/dev/null
  _UORA_DOG=""
  return "$rc"
}

# _uora_known <key> <line>: is this one of the results that step can give? Anything else is a lost call.
_uora_known() {
  local re err='ERR (archive|auth|binding|draft|focus|gone|network|not-home|origin|pro|rate|schema|send|server|signed-out|timeout|upload)( [0-9]{3})?'
  case "$1" in
    ping) re='PONG' ;;
    open) re='PAGE p[0-9]+|STOPPED' ;;
    close) re='CLOSED|ABSENT|HANDED' ;;
    upload) re="UPLOADED|NOREF|STOPPED|HANDED|$err" ;;
    get) re="SAVED [0-9]+ [0-9a-f]{64}|HANDED|$err" ;;
    j-home) re="READY|HANDED|$err" ;;
    j-attached) re="ATTACHED|PENDING|HANDED|$err" ;;
    j-send) re="SENT|STOPPED|HANDED|$err" ;;
    j-id) re="UORA_ID [0-9a-f-]{36}|NOTICE|HELD|NOID|HANDED|$err" ;;
    j-press) re="PRESSED|NOPRESS|STOPPED|HANDED|$err" ;;
    j-poll) re="DONE|PENDING|HANDED|$err" ;;
    j-archive) re="ARCHIVED|STOPPED|HANDED|$err" ;;
    j-facts) $_UORA_JQ -e 'type == "object" and keys == ["chips","dialogs","sentence","title"]
        and (.chips | type == "number") and (.dialogs | type == "number") and (.sentence | type == "boolean")
        and (.title | type == "string" and test("\\A[A-Za-z0-9 ,.\\x27?!-]{0,80}\\z"))' >/dev/null 2>&1 <<<"$2"; return ;;
    *) return 1 ;;
  esac
  [[ "$2" =~ ^($re)$ ]]
}

# _uora_parent <pid>: its parent's pid, or nothing when it cannot be read.
_uora_parent() { ps -o ppid= -p "$1" 2>/dev/null | tr -dc '0-9'; }

# _uora_orphan [quick]: ends a blocking consult whose caller was killed alone and could not pass the signal on. When
# the shell that runs the consult, or the one above that waits in "$( )", dies, the child gets another parent.
# "quick" forks nothing, for the moment before a launch; it cannot tell a dead caller nobody has reaped yet.
_uora_orphan() {
  [ "${_UORA_MODE:-background}" = blocking ] && [ -z "$_UORA_TD_END" ] || return 0
  if [ "${1:-}" = quick ]; then
    kill -0 "${_UORA_UP%% *}" 2>/dev/null && kill -0 "$_UORA_UP2" 2>/dev/null && return 0
  else
    [ "$(_uora_parent "$_UORA_PID") $(_uora_parent "${_UORA_UP%% *}")" = "$_UORA_UP" ] && return 0
  fi
  _uora_abort 143
}

# _uora_result <n> <key>: call n's result line in _UORA_R; rc 1, with _UORA_R empty, when the call is lost.
_uora_result() {
  local f="$_UORA_RD/c/r.$1" line=""
  _UORA_R=""
  [ -f "$f" ] && [ ! -L "$f" ] && IFS= read -r line <"$f" && _uora_known "$2" "$line" || return 1
  _UORA_R="$line"
}

# _uora_log <key> <word>: the step list in record.json; a repeated result is one entry with a count. Only
# closed-set words get here: never an id, a hash or page text.
_uora_log() {
  if [ "$1 $2" = "$_UORA_LOG_LAST" ]; then _UORA_LOG_N=$((_UORA_LOG_N + 1)); return 0; fi
  _uora_log_flush
  _UORA_LOG_LAST="$1 $2" _UORA_LOG_N=1
}
_uora_log_flush() {
  [ -n "$_UORA_LOG_LAST" ] || return 0
  # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
  _uora_record "$_UORA_RD" --arg s "${_UORA_LOG_LAST%% *}" --arg r "${_UORA_LOG_LAST#* }" --argjson n "$_UORA_LOG_N" \
    '.steps = ((.steps // []) + [{step: $s, result: $r, n: $n}])' \
    || echo "ultra-oracle: record.json is missing the step $_UORA_LOG_LAST (x$_UORA_LOG_N)" >&2
  _UORA_LOG_LAST=""
}

# _uora_render <n> <op> <snippet>: c/call.js, the whole script of one call. The prompt text is never in it.
_uora_render() {
  local src=/dev/null
  [ -z "$3" ] || src="$_UORA_PAGE_DIR/$3.js"
  ( umask 077
    # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
    { $_UORA_JQ -n -r --argjson n "$1" --arg op "$2" --arg snip "$3" --rawfile js "$src" --arg tag "$_UORA_TAG" \
        --arg rd "$_UORA_RD" --arg page "$_UORA_PAGE" --arg id "$_UORA_UID" '
        {op: $op, n: $n, tag: $tag, rd: $rd, page: $page, snippet: $snip, staged: ($rd + "/uora-" + $tag + ".txt"),
         js: ($js | gsub("__UORA_TAG__"; $tag) | gsub("__UORA_ID__"; $id))} | "const cfg = \(tojson);"' \
        && cat "$_UORA_PAGE_DIR/step.js" \
        && printf '%s\n' 'await uoraStep(cfg, { fs: await import("node:fs"), createTaskSpace, useTaskSpace, listTaskSpaces });'
    } >"$_UORA_RD/c/call.js" )
}

# _uora_call <limit-secs> <op> [<snippet>]: one ego-browser call. rc 9: the cutoff was reached (a call it cut short is lost), rc 8: the
# step's own time is up; no call was made. rc 0: _UORA_R holds the result, or is empty when the call is lost,
# which means it may have taken effect. The CLI's own exit code and output (page titles) decide nothing.
_uora_call() {
  local lim="$1" op="$2" snip="${3:-}" key left left2 n rendered=1
  key="${snip:-$op}"; _UORA_R=""
  case "$op" in upload) snip=j-input ;; get) snip=j-get ;; esac
  n=$((_UORA_N + 1)); _UORA_N="$n"
  # Rendered before the clock is read, so nothing slow lies between that check and the launch.
  _uora_render "$n" "$op" "$snip" || rendered=0
  _uora_orphan   # after the slow part
  if [ -n "$_UORA_TD_END" ]; then
    left="$(_uora_until "$_UORA_TD_END")"; [ "$left" -gt 0 ] || return 8
  else
    left="$(_uora_until "$_UORA_CUTOFF")"; [ "$left" -gt 0 ] || return 9
    if [ -n "$_UORA_STEP_END" ]; then
      left2="$(_uora_until "$_UORA_STEP_END")"; [ "$left2" -gt 0 ] || return 8
      # A call started inside its step gets at least 5 s: cut to the last second, the final J-id would always
      # be lost, and a held send never recognised.
      [ "$left2" -ge 5 ] || left2=5
      [ "$left2" -ge "$left" ] || left="$left2"
    fi
  fi
  [ "$lim" -le "$left" ] || lim="$left"
  [ "$rendered" = 1 ] || { _uora_log "$key" unrendered; _UORA_R=STOPPED; return 0; }   # no call was made
  _uora_orphan quick   # the clock reads above took time too
  _UORA_PREV="${!:-none}"   # until _uora_bg has forked, a cancel finds $! unchanged: nothing was launched
  # Counted as lost until its result is read, so a cancel in the middle finds it here. Only these three
  # calls touch the composer that all ChatGPT home pages share.
  case "$key" in
    upload|j-press) _UORA_LOST=" $n:$key$_UORA_LOST" ;;
    j-send) _UORA_LOST=" $n:$key$_UORA_LOST"; _UORA_SENT=lost ;;
    open) _UORA_OPENED=1 ;;
  esac
  _uora_bg "$lim" "$_UORA_RD/c/call.js" /usr/bin/env -i "${_UORA_ENV[@]}" PATH="$_UORA_CPATH" "$_UORA_BIN" nodejs
  if _uora_result "$n" "$key"; then
    _UORA_LOST="${_UORA_LOST/ $n:$key/}"
    case "$_UORA_R" in
      "ERR "*) _uora_log "$key" "$_UORA_R" ;;
      "{"*) _uora_log "$key" facts ;;
      *) _uora_log "$key" "${_UORA_R%% *}" ;;
    esac
  else
    _uora_log "$key" lost
    # Ended by the cutoff, not by its own limit: that is a timeout. A result that did arrive stands, however
    # late: "Pro is not selected" tells the operator more than "timeout" (ADR 0069).
    # What it may have done stays in the globals.
    [ -n "$_UORA_TD_END" ] || [ "$(_uora_until "$_UORA_CUTOFF")" -gt 0 ] || return 9
  fi
  return 0
}

# _uora_settled: rc 0 when every lost upload, J-send and J-press has a result after all. A call writes its
# result last, so a valid one means that call is over.
_uora_settled() {
  local e
  for e in $_UORA_LOST; do
    _uora_result "${e%%:*}" "${e#*:}" && _UORA_LOST="${_UORA_LOST/ $e/}"
  done
  [ -z "$_UORA_LOST" ]
}

# ---- the steps (the spec's "Sequence") ----------------------------------------------------------------
_uora_end() { _UORA_ST="$1" _UORA_WHY="$2" _UORA_HTTP="${3:-}"; }
_uora_cut() { _uora_end timeout timeout; }
# _uora_err <ERR line>: ends the run with the page's own reason and HTTP code.
_uora_err() {
  local code="${1#ERR }" http=""
  case "$code" in *" "*) http="${code#* }" code="${code%% *}" ;; esac
  case "$code" in
    pro) _uora_end error pro-unavailable ;;
    signed-out) _uora_end unavailable signed-out ;;
    timeout) _uora_end error fetch-timeout ;;
    *) _uora_end error "$code" "$http" ;;
  esac
}
# _uora_home_err: J-home and the upload's check share one table; nothing has been uploaded yet.
_uora_home_err() {
  case "$_UORA_R" in
    HANDED) _uora_end error handed ;;
    "ERR signed-out"|"ERR pro"|"ERR draft"|"ERR not-home"|"ERR origin"|"ERR schema") _uora_err "$_UORA_R" ;;
    *) _uora_end error child-died ;;
  esac
}
# _uora_step_end <secs>: the running step's own end; an unreadable clock ends it at once.
_uora_step_end() { local n; n="$(_uora_now)" || n=0; _UORA_STEP_END=$((n + $1)); }

# Step 3: ego lite answers within 45 s, started first when it is not running.
_uora_browser() {
  local left
  _uora_step_end 45
  if ! "${_ULTRA_ORACLE_PGREP_CMD[@]}" >/dev/null 2>&1; then
    left="$(_uora_until "$_UORA_CUTOFF")"; [ "$left" -le 45 ] || left=45
    [ "$left" -gt 0 ] || { _uora_cut; return 1; }
    if ! _uora_bg "$left" /dev/null "${_ULTRA_ORACLE_OPEN_CMD[@]}"; then
      if [ "$(_uora_until "$_UORA_CUTOFF")" = 0 ]; then _uora_cut; else _uora_end unavailable browser-unavailable; fi
      return 1
    fi
  fi
  while :; do
    _uora_call 10 ping
    case $? in 9) _uora_cut; return 1 ;; 8) _uora_end unavailable browser-unavailable; return 1 ;; esac
    [ "$_UORA_R" != PONG ] || { _UORA_STEP_END=""; return 0; }
    _uora_nap 1
  done
}

# Step 7: the upload's chip is ready within 60 s. A failed upload shows as PENDING for ever.
_uora_attached() {
  _uora_step_end 60
  while :; do
    _uora_call 45 eval j-attached
    case $? in 9) _uora_cut; return 1 ;; 8) _uora_end error upload; return 1 ;; esac
    case "$_UORA_R" in
      ATTACHED) _UORA_STEP_END=""; return 0 ;;
      PENDING) _uora_nap 1 ;;
      HANDED) _uora_end error handed; return 1 ;;
      *) _uora_end error upload; return 1 ;;
    esac
  done
}

# Step 9: the conversation id, within 60 s of the send. The usage notice is answered once, never twice.
_uora_id() {
  local last="" pressed=0
  _uora_step_end 60
  while :; do
    _uora_call 45 eval j-id
    case $? in 9) _uora_cut; return 1 ;; 8) break ;; esac
    last="$_UORA_R"
    case "$last" in
      "UORA_ID "*) _UORA_UID="${last#UORA_ID }"; _UORA_STEP_END=""; return 0 ;;
      HANDED|"ERR "*) break ;;
      NOTICE)
        if [ "$pressed" = 0 ]; then
          pressed=1   # set before the call: a lost press may still have pressed
          [ "$(_uora_until "$_UORA_STEP_END")" -ge 10 ] || _uora_step_end 10
          _uora_call 45 eval j-press || { _uora_cut; return 1; }
          case "$_UORA_R" in '') pressed=lost ;; HANDED|"ERR "*) last="$_UORA_R"; break ;; esac
          last=""   # what the page showed before the press proves nothing after it
          [ "$(_uora_until "$_UORA_STEP_END")" -ge 10 ] || _uora_step_end 10
        fi ;;
    esac
    _uora_nap 1
  done
  _UORA_STEP_END=""
  _uora_end error submit-uncertain
  if [ "$_UORA_SENT" = yes ] && [ "$pressed" != lost ]; then
    case "$last" in HELD|NOTICE) _uora_end error send-held ;; esac
  fi
  # What the page shows, for the next diagnosis. It never changes the status decided above, and is not asked
  # of a page the operator has taken over.
  if [ "$last" != HANDED ] && _uora_call 45 eval j-facts && [[ "$_UORA_R" == "{"* ]]; then
    # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
    _uora_record "$_UORA_RD" --argjson f "$_UORA_R" '.held = $f'
  fi
  return 1
}

# Step 10: every 15 s until the answer is finished. Ten rate, server, network or lost results in a row end it.
_uora_poll() {
  local errs=0 wait="$_UORA_POLL_SECS"
  while :; do
    _uora_nap "$wait"; wait="$_UORA_POLL_SECS"
    _uora_call 45 eval j-poll || { _uora_cut; return 1; }
    case "$_UORA_R" in
      DONE) return 0 ;;
      PENDING|"ERR timeout"*) errs=0; continue ;;   # a slow fetch while the answer is generating is no failure (live r1)
      HANDED) _uora_end error handed; return 1 ;;
      "ERR rate"*) wait="$_UORA_RATE_SECS"; _uora_err "$_UORA_R" ;;
      "ERR server"*|"ERR network"*) _uora_err "$_UORA_R" ;;
      "ERR "*) _uora_err "$_UORA_R"; return 1 ;;
      *) _uora_end error child-died ;;
    esac
    errs=$((errs + 1))
    [ "$errs" -lt 10 ] || return 1
  done
}

# Steps 11 and 12: fetch the answer, at most three times, and accept it.
_uora_fetch() {
  local try=0 wait why
  while :; do
    try=$((try + 1)); wait="$_UORA_POLL_SECS"
    _uora_call 45 get || { _uora_cut; return 1; }
    case "$_UORA_R" in
      "SAVED "*)
        why="$(_uora_accept "$_UORA_RD/c/answer.$_UORA_N.json" "$_UORA_TAG" "$_UORA_R" "$_UORA_UID" "$_UORA_RD/answer.txt")"
        if [ "$why" = ok ]; then _uora_end ok -; return 0; fi
        _uora_end error "${why:-internal}"; return 1 ;;
      HANDED) _uora_end error handed; return 1 ;;
      "ERR rate"*) wait="$_UORA_RATE_SECS"; _uora_err "$_UORA_R" ;;
      "ERR server"*|"ERR network"*|"ERR timeout"*) _uora_err "$_UORA_R" ;;
      "ERR "*) _uora_err "$_UORA_R"; return 1 ;;
      *) _uora_end error child-died ;;
    esac
    [ "$try" -lt 3 ] || return 1
    _uora_nap "$wait"
  done
}

# Everything between the lock and the teardown. It leaves its outcome in _UORA_ST and _UORA_WHY.
_uora_flow() {
  local rc=0
  _ultra_oracle_browser_lock ego-lite "$_UORA_CAP" "$_UORA_CAP" "$_UORA_CUTOFF" "$_UORA_PID" "$_UORA_TAG" || rc=$?
  case "$rc" in
    0) ;;
    2) _uora_end error internal; _UORA_DET="the lock dir cannot support atomic locking"; return ;;
    *) _uora_cut; return ;;
  esac
  _uora_orphan
  _uora_sweep files
  _uora_browser || return
  _uora_call 45 open || { _uora_cut; return; }
  case "$_UORA_R" in "PAGE "*) _UORA_PAGE="${_UORA_R#PAGE }" ;; *) _uora_end error child-died; return ;; esac
  _uora_sweep dirs
  _uora_call 45 eval j-home || { _uora_cut; return; }
  [ "$_UORA_R" = READY ] || { _uora_home_err; return; }
  _uora_record "$_UORA_RD" '.phase = "submitting"' \
    || { _uora_end error internal; _UORA_DET="record.json could not be written"; return; }
  _uora_call 45 upload || { _uora_cut; return; }
  case "$_UORA_R" in
    UPLOADED) ;;
    HANDED|"ERR "*) _uora_home_err; return ;;
    NOREF) _uora_end error upload; _UORA_NOREF=1; return ;;
    *) _uora_end error upload; return ;;
  esac
  _uora_attached || return
  _uora_call 45 eval j-send || { _uora_cut; return; }
  case "$_UORA_R" in
    SENT) _UORA_SENT=yes ;;
    '') ;;   # lost: the send may have worked, so J-id still looks for the conversation
    HANDED) _UORA_SENT=""; _uora_end error handed; return ;;
    *) _UORA_SENT=""; _uora_end error send; return ;;
  esac
  _uora_id || return
  # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
  _uora_record "$_UORA_RD" --arg id "$_UORA_UID" '.phase = "generating" | .uora_id = $id'
  _uora_poll || return
  _uora_fetch || return
  _uora_call 45 eval j-archive && [ "$_UORA_R" = ARCHIVED ] && _UORA_ARCHIVED=1
}

# ---- teardown ---------------------------------------------------------------------------------------
_uora_close() { # two tries; rc 0 when the space is confirmed closed
  local i
  for i in 1 2; do
    _uora_call 10 close || return 1
    case "$_UORA_R" in CLOSED|ABSENT) return 0 ;; HANDED) return 1 ;; esac
  done
  return 1
}

# One order for every exit, normal, failed or cancelled. Signals are ignored from the start: under bash 3.2
# a second one would skip the unlock. The browser part shares 50 s; publish, clean up and unlock always run.
_uora_teardown() {
  local handed end n p last="${!:-none}"
  trap '' INT TERM HUP
  if [ -n "$_UORA_PREV" ] && [ "$last" = "$_UORA_PREV" ]; then   # cancelled before the launch: that call is not lost
    case "$_UORA_LOST" in
      " $_UORA_N:"*) p="${_UORA_LOST# }"; p="${p%% *}"; _UORA_LOST="${_UORA_LOST/ $p/}"; [ "${p#*:}" != j-send ] || _UORA_SENT="" ;;
    esac
  fi
  [ -n "$_UORA_PREV" ] && [ "$last" != "$_UORA_PREV" ] || last=""
  rm -f -- "$_UORA_RD/permit"   # a call that starts late now does nothing
  [ -z "$_UORA_NAP" ] || kill "$_UORA_NAP" 2>/dev/null
  # Only the CLI's group, on a cancel. Never ego lite or its Node helper: every ego-browser session shares them.
  for p in $_UORA_JOB $_UORA_DOG $last; do kill -KILL -- "-$p" 2>/dev/null; done
  n="$(_uora_now)" || n=0
  _UORA_TD_END=$((n + 50)) _UORA_STEP_END="" _UORA_CLOSED=1
  if [ "$_UORA_OPENED" = 1 ]; then
    _uora_close || _UORA_CLOSED=0
    handed="$_UORA_R"
    if [ "$_UORA_CLOSED" = 0 ] && ! _uora_settled; then
      n="$(_uora_now)" || n=0
      end=$((n + 20)); [ "$end" -le "$_UORA_TD_END" ] || end="$_UORA_TD_END"
      while ! _uora_settled && [ "$(_uora_until "$end")" -gt 0 ]; do _uora_nap 1; done
      if [ "$handed" != HANDED ]; then _uora_close && _UORA_CLOSED=1; fi
    fi
  fi
  _UORA_KEEP=0
  if [ "$_UORA_CLOSED" = 0 ] && ! _uora_settled; then _UORA_KEEP=1; fi
  _uora_finish   # publishes, cleans up the run dir, records the status
  if [ "$_UORA_KEEP" = 1 ]; then
    _ultra_oracle_lock_recovery_line "${_UORA_LOCK_HANDLE%%$'\t'*}" "a lost call may still act in ChatGPT, so this consult kept its lock"
  else
    _ultra_oracle_browser_unlock "$_UORA_LOCK_HANDLE"
  fi
}

# ---- the consult --------------------------------------------------------------------------------------
# _uora_early <out> <reason> [<detail>] [<run dir>]: empties the run dir, then .err and .hint, for a consult that
# ends before its core starts.
_uora_early() {
  local h e="$2"
  h="$(_uora_hint "$2" "${3:-}")"
  [ -z "${4:-}" ] || _uora_cleanup "$4" 2>/dev/null || { e="$e"$'\n'run-cleanup; h="$h $(_uora_hint run-cleanup "$4")"; }
  h="$h${_UORA_NOTE_HINT:+ $_UORA_NOTE_HINT}"
  printf '%s\n' "$e" > "$1.err" 2>/dev/null
  printf '%s\n' "$h" > "$1.hint" 2>/dev/null
  echo "ultra-oracle: $h" >&2
}

# _uora_core <mode> <out> <rd> <tag> <cap> <deadline> <bin> <path> <callers>: everything after dispatch. A subshell
# function in BOTH modes, so its traps never land in the caller's shell. The caller's shell options and IFS are
# reset: a core that errexit or nounset ends before its teardown keeps the lock, and noglob, noclobber or
# another IFS would break it quietly. It publishes and records the status; the caller reads it back and, in background mode, writes .rc.
_uora_core() (
  set +eufC
  IFS=$' \t\n'
  _uora_noloader
  _UORA_MODE="$1" _UORA_OUT="$2" _UORA_RD="$3" _UORA_TAG="$4" _UORA_CAP="$5" _UORA_BIN="$7" _UORA_CPATH="$8" _UORA_UP="$9" _UORA_UP2="${9#* }"
  kill -0 "$_UORA_UP2" 2>/dev/null || _UORA_UP2="${9%% *}"   # another user's, such as login: only ps can watch it
  _UORA_CUTOFF=$(( $6 - _UORA_RESERVE )) _UORA_STEP_END="" _UORA_TD_END=""
  _UORA_LOCK_HANDLE="" _UORA_NAP="" _UORA_JOB="" _UORA_DOG="" _UORA_PREV="" _UORA_N=0 _UORA_LOST="" _UORA_OPENED=0 _UORA_CLOSED=1 _UORA_KEEP=0
  _UORA_R="" _UORA_PAGE="" _UORA_UID="" _UORA_SENT="" _UORA_ARCHIVED=0 _UORA_NOREF=0 _UORA_HTTP="" _UORA_DET=""
  _UORA_LOG_LAST="" _UORA_LOG_N=0 _UORA_ST=error _UORA_WHY=internal
  # A cancelled consult must not go on to upload or send, and must release the lock. An async subshell starts
  # with INT ignored, so in background mode only TERM and HUP can reach this shell.
  # shellcheck disable=SC2329  # invoked by the signal traps set below.
  _uora_abort() { _uora_end error cancelled; _uora_teardown; exit "$1"; }
  trap '_uora_abort 130' INT; trap '_uora_abort 143' TERM; trap '_uora_abort 129' HUP
  trap '' PIPE   # a caller that closed stderr must not end the teardown at its first message
  # This subshell's own pid: bash 3.2 has no $BASHPID, and a direct child's $PPID is this shell.
  # shellcheck disable=SC2016  # expanded by the child shell
  /bin/sh -c 'echo "$PPID"' >"$_UORA_RD/core.pid"
  _UORA_PID="$(cat "$_UORA_RD/core.pid" 2>/dev/null)"
  if ! { [ -n "$_UORA_PID" ] && mkdir -m 700 "$_UORA_RD/c" && : >"$_UORA_RD/permit"; }; then
    _UORA_DET="the run dir could not be prepared"; _uora_teardown; exit 0
  fi
  _uora_flow
  _uora_teardown
)

# _uora_consult: ultra_oracle_consult's contract. Prints exactly one of ok | skipped:unavailable |
# skipped:user | timeout | error | dispatched. Everything before "dispatched" runs synchronously and
# returns its token directly.
_uora_consult() {
  local prompt="" prompt_file="" mode="blocking" out="" cap="" t0 deadline ceil run tag rd rb bin cpath st why
  local p up re='^ *([0-9]+) +([0-9]+) *$'
  local state_dir git_root skip
  local -a ctx_arr=()
  # This shell and the one above it, read before anything is copied. $$ would not do: it names the script, not a
  # subshell of it. With exec, sh is this shell's own child.
  up="$(exec /bin/sh -c 'ps -o pid=,ppid= -p "$PPID"' 2>/dev/null)" || up=""
  [[ "$up" =~ $re ]] && up="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}" || up=""
  t0="$(_uora_now)"   # the deadline's one anchor, before any wait
  _UORA_NOTE_HINT="$(_ultra_oracle_legacy_keys_notice)"   # appended to every .hint
  [ -n "$_UORA_NOTE_HINT" ] && echo "ultra-oracle: $_UORA_NOTE_HINT" >&2
  while [ $# -gt 0 ]; do
    case "$1" in
      --prompt|--prompt-file|--context|--mode|--out|--slug|--timeout-cap-seconds)
        [ $# -ge 2 ] || { printf 'error'; return 1; } ;;
    esac
    case "$1" in
      --prompt) prompt="$2"; shift 2 ;;
      --prompt-file) prompt_file="$2"; shift 2 ;;
      --context) ctx_arr+=("$2"); shift 2 ;;
      --mode) mode="$2"; shift 2 ;;
      --out) out="$2"; shift 2 ;;
      --slug) shift 2 ;;   # oracle's session name; accepted so callers need no change
      --timeout-cap-seconds) cap="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$out" ]] || { printf 'error'; return 1; }
  [[ -n "$prompt" || -n "$prompt_file" ]] || { printf 'error'; return 1; }
  [[ -n "$prompt_file" ]] && prompt=""
  [[ -n "$cap" ]] || cap="$(ultra_oracle_timeout_cap)"
  case "$cap" in *[!0-9]*) : ;; *) cap="${cap#"${cap%%[!0]*}"}" ;; esac
  case "$cap" in ''|*[!0-9]*|0)
    echo "ultra-oracle: invalid timeout cap '$cap' — using config/default" >&2
    cap="$(ultra_oracle_timeout_cap)" ;;
  esac
  ceil="$(_ultra_oracle_sanitize_ceiling "${ULTRA_ORACLE_CAP_CEILING:-3600}")"
  if [ "${#cap}" -ge 19 ] || [ "$cap" -gt "$ceil" ]; then
    echo "ultra-oracle: timeout cap $cap exceeds ceiling $ceil — clamping" >&2
    cap="$ceil"
  fi
  mkdir -p "$(dirname "$out")" 2>/dev/null || { printf 'error'; return 1; }
  rm -f -- "$out" "$out.tmp" "$out.rc" "$out.rc.partial" "$out.err" "$out.hint" || {
    echo "ultra-oracle: cannot clear stale output '$out' — failing closed" >&2
    printf 'error'; return 1
  }
  if [ "$cap" -lt "$_UORA_FLOOR" ]; then
    _uora_early "$out" input "the timeout cap ${cap}s is under the transport's ${_UORA_FLOOR}s floor"
    printf 'error'; return 1
  fi
  state_dir="${BUSDRIVER_STATE_DIR:-.claude}"
  git_root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  case "$state_dir" in /*) ;; *) state_dir="${git_root:+$git_root/}$state_dir" ;; esac
  skip="$state_dir/skip-ultra-oracle.local"
  if [[ -f "$skip" ]]; then printf 'skipped:user'; return 0; fi
  if [ "$_ULTRA_ORACLE_PLATFORM" != Darwin ]; then _uora_early "$out" not-macos; printf 'skipped:unavailable'; return 3; fi
  if [ ! -x "$_UORA_JQ" ]; then _uora_early "$out" jq-missing; printf 'skipped:unavailable'; return 3; fi
  _uora_env_init
  rb="$(_uora_resolve_ego)" || { _uora_early "$out" browser-unavailable; printf 'skipped:unavailable'; return 3; }
  bin="${rb%%$'\t'*}" cpath="${rb#*$'\t'}"
  _uora_page_ok || { _uora_early "$out" internal "a file of scripts/hooks/ultra-oracle-page is missing"; printf 'error'; return 1; }
  _uora_probe "$bin" "$cpath" || { _uora_early "$out" browser-unavailable; printf 'skipped:unavailable'; return 3; }
  [ -n "$up" ] || { _uora_early "$out" internal "ps could not name the calling shell"; printf 'error'; return 1; }
  # Already launchd's child: the caller that waited for this blocking consult died before its first line.
  [ "$mode" = background ] || [ "${up#* }" != 1 ] || { _uora_early "$out" cancelled; printf 'error'; return 1; }
  run="$(_uora_new_run)" || { _uora_early "$out" internal "the run dir could not be created"; printf 'error'; return 1; }
  tag="${run%%$'\t'*}" rd="${run#*$'\t'}"
  deadline=$(( t0 + cap )) st=0
  # In a subshell with a trap of its own, never the caller's: the core's traps are not set yet, and a cancel
  # while the input is copied must not leave a prompt behind.
  # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
  ( trap '_uora_cleanup "$rd"; exit 3' INT TERM HUP
    st=0; _uora_stage "$rd/uora-$tag.txt" "$prompt" "$prompt_file" ${ctx_arr[@]+"${ctx_arr[@]}"} 2>"$rd/stage.err" || st=1
    [ "$st" != 0 ] || _uora_record "$rd" --arg h "$(_uora_sha256 "$rd/uora-$tag.txt")" --argjson d "$deadline" --argjson c "$cap" \
      '. + {staged_sha256: $h, deadline: $d, cap: $c, phase: "setup"}' || st=2
    # Killed alone, the shell that would start the core leaves this one with another parent.
    p="$(exec /bin/sh -c 'ps -o ppid= -p "$PPID"' 2>/dev/null)"
    [ "${p//[!0-9]/}" = "${up%% *}" ] || { _uora_cleanup "$rd"; st=3; }
    exit "$st" ) || st=$?
  if [ "$st" != 0 ]; then
    why="$(sed -n '1s/^ultra-oracle: //p' "$rd/stage.err" 2>/dev/null)"
    case "$st" in
      1) _uora_early "$out" input "$why" "$rd" ;;
      3) _uora_early "$out" cancelled "" "$rd" ;;
      *) _uora_early "$out" internal "record.json could not be written" "$rd" ;;
    esac
    printf 'error'; return 1
  fi

  if [[ "$mode" == background ]]; then
    # The existing disowned launcher (ultra-oracle.sh's background branch), unchanged in shape: fd 9 is
    # $out.dispatch.err, `set -m` gives the consult its own process group, and the inner subshell is
    # the publisher that writes .rc last.
    if ! ( exec 9>|"$out.dispatch.err" || exit 1
      set -m 2>/dev/null || true
      ( set +e
        trap : TERM HUP   # a signal to the whole group ends the core; this shell still has to write .rc
        _uora_core background "$out" "$rd" "$tag" "$cap" "$deadline" "$bin" "$cpath" "$up"
        case "$(_uora_status_of "$rd")" in ok) st=0 ;; timeout) st=124 ;; unavailable) st=3 ;; *) st=1 ;; esac
        printf '%s' "$st" > "$out.rc.partial" && mv -f "$out.rc.partial" "$out.rc" ) </dev/null >/dev/null 2>&9 &
      disown 2>/dev/null || true
      exit 0
    ) >/dev/null; then
      _uora_early "$out" internal "the background consult could not be started" "$rd"; printf 'error'; return 1
    fi
    printf 'dispatched'; return 0
  fi
  _uora_core blocking "$out" "$rd" "$tag" "$cap" "$deadline" "$bin" "$cpath" "$up" </dev/null || :
  case "$(_uora_status_of "$rd")" in
    ok) printf 'ok'; return 0 ;;
    timeout) printf 'timeout'; return 124 ;;
    unavailable) printf 'skipped:unavailable'; return 3 ;;
    *) printf 'error'; return 1 ;;
  esac
}
