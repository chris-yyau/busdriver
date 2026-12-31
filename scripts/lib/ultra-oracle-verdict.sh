#!/bin/bash
# ultra-oracle-verdict.sh — hints, acceptance and publication for the ego lite transport (ADR 0069,
# docs/specs/2026-12-26-ultraoracle-ego-transport-design.md). Sourced by ultra-oracle.sh. bash 3.2; jq only
# as $_UORA_JQ.

_UORA_ENGLISH="ChatGPT's UI must be in English (Attach files, Send, Remove <name>)."
_UORA_CHECK_CHAT="Check ChatGPT for an unarchived consult chat before retrying."

# ---- the operator sentences -------------------------------------------------------------------------
_uora_hint() { # <reason> [<detail>]
  case "$1" in
    input) printf 'The consult input was rejected: %s.' "${2:-see the error above}" ;;
    internal) printf 'The adapter could not run the consult (%s); re-run it.' "${2:-unknown cause}" ;;
    jq-missing) printf 'UltraOracle needs /usr/bin/jq, which macOS 15 or later ships.' ;;
    browser-unavailable) printf 'ego lite is missing, older than 0.6.5, or did not answer; open it and re-run the consult.' ;;
    signed-out) printf 'Sign in to ChatGPT in ego lite and select Pro.' ;;
    not-macos) printf "The ego lite transport runs only on the operator's Mac." ;;
    pro-unavailable) printf 'ChatGPT is not set to Pro; select Pro once in ego lite. %s' "$_UORA_ENGLISH" ;;
    upload) printf 'The prompt attachment could not be uploaded.' ;;
    draft) printf "ChatGPT's home page holds a draft, an attachment or an upload this consult did not leave, or more than one composer. Save any draft you want to keep, let uploads finish, leave one empty ChatGPT home composer, and re-run the consult." ;;
    send) printf 'The composer could not send the prompt; nothing was sent.' ;;
    handed) printf "You took control of the consult's ego lite space; close it and re-run the consult." ;;
    cancelled) printf 'The consult was stopped.' ;;
    run-cleanup) printf 'Private consult files could not be deleted and may hold the prompt or the answer; delete them: %s.' "${2:-?}" ;;
    tab-cleanup) printf 'The ego lite space "uora %s" could not be closed; close it there.' "${2:-?}" ;;
    gone) printf 'The consult conversation no longer exists.' ;;
    send-held) printf 'ChatGPT appears not to have taken the send; %s records what the page showed. %s' "${2:-record.json}" "$_UORA_CHECK_CHAT" ;;
    submit-uncertain) printf 'A send may have happened; %s records the steps. %s If there is none, a ChatGPT notice may have held the send: send one Pro message in ego lite, dismiss the notice, and re-run the consult.' "${2:-record.json}" "$_UORA_CHECK_CHAT" ;;
    child-died) printf 'ego lite stopped answering before an answer was captured; re-run the consult.' ;;
    binding|schema|origin) printf "ChatGPT's page or answer did not match this consult (wrong model, attachment or page)." ;;
    not-home) printf "ChatGPT's page did not show its home composer. %s" "$_UORA_ENGLISH" ;;
    fetch-timeout|network) printf 'ChatGPT could not be reached from the page.' ;;
    auth|rate|server) printf 'ChatGPT returned HTTP %s.' "${2:-?}" ;;
    hash-mismatch) printf 'The captured answer did not match its own size and hash.' ;;
    verdict-floor) printf 'The answer was empty or below the verdict floor.' ;;
    timeout) [ -z "${2:-}" ] || { printf 'This consult never got the browser lock, so nothing was sent. If another consult still holds it, %s says how to clear a stuck one.' "$2"; return; }   # $2: where the recovery line is
      printf "No answer within the cap; generation on ChatGPT's server is not cancelled." ;;
    archive) printf 'The consult chat could not be archived.' ;;
    *) printf 'The consult failed (%s).' "$1" ;;
  esac
}

# ---- acceptance ----------------------------------------------------------------------------------------
# _uora_accept <file> <tag> <SAVED line> <conversation id> <text file>: prints ok, with the answer text in
# <text file>, or the reason it was rejected. The text stays in the run dir, which the sweep covers, until
# _uora_finish publishes it.
_uora_accept() {
  local f="$1" tag="$2" uid="$4" out="$5" bytes sha why
  bytes="${3#SAVED }"; sha="${bytes#* }"; bytes="${bytes%% *}"
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(wc -c <"$f" | tr -dc '0-9')" = "$bytes" ] && [ "$(_uora_sha256 "$f")" = "$sha" ] \
    || { printf 'hash-mismatch'; return 0; }
  # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
  why="$($_UORA_JQ -r --arg tag "$tag" --arg id "$uid" '
    def str: type == "string";
    if type != "object"
       or (keys != ["assistant_message_id","attachment","content_type","effort","end_turn","id","model","role","status","tag","text","user_message_id"])
       or ([.tag, .id, .user_message_id, .assistant_message_id, .role, .content_type, .status, .model, .effort, .attachment, .text] | all(str) | not)
       or ((.end_turn | type) != "boolean")
    then "schema"
    elif .tag != $tag or .id != $id or .role != "assistant" or .content_type != "text"
       or .status != "finished_successfully" or .end_turn != true
       or ((.model | test("\\Agpt-[0-9]+([.-][0-9]+)*-pro\\z"))
           or ((.model | test("\\Agpt-[0-9][a-z0-9.-]*\\z")) and .effort == "ultra") | not)
       or .attachment != ("uora-" + $tag + ".txt")
    then "binding" else "ok" end' "$f" 2>/dev/null)" || why=schema
  [ "$why" = ok ] || { printf '%s' "${why:-schema}"; return 0; }
  # ChatGPT's entity markup (U+E200 name U+E202 payload U+E201, e.g. a web-search citation) is
  # cut from the published text only, after the hash check.
  ( umask 077; $_UORA_JQ -j '.text | gsub("\ue200[^\ue201]*\ue201"; "")' "$f" > "$out" ) || { printf 'schema'; return 0; }
  _ultra_oracle_verdict_ok "$out" || { printf 'verdict-floor'; return 0; }
  printf 'ok'
}

# ---- publication ---------------------------------------------------------------------------------------
# _uora_finish: publishes the outcome the core left in its _UORA_ globals: the answer or .err and .hint, then
# record.json's final status, which the caller reads back.
_uora_finish() {
  # shellcheck disable=SC2153  # not misspelled: _uora_core in ultra-oracle-ego.sh assigns the _UORA_ globals.
  local mode="$_UORA_MODE" out="$_UORA_OUT" rd="$_UORA_RD" st="$_UORA_ST" why="$_UORA_WHY" det="$_UORA_DET" errs="" hints="" h shown
  # rm, then a noclobber write: a symlink planted at the .tmp path is never written through.
  if [ "$st" = ok ] && ! { rm -f -- "$out.tmp" && ( umask 077; set -C; cat -- "$rd/answer.txt" > "$out.tmp" ) \
      && mv -f -- "$out.tmp" "$out"; }; then st=error why=internal det="the answer could not be published"; fi
  if [ "$st" != ok ]; then
    rm -f -- "$out.tmp"
    case "$why" in
      auth|rate|server) det="$_UORA_HTTP" ;;
      send-held|submit-uncertain) det="$rd/record.json" ;;
    esac
    h="$(_uora_hint "$why" "$det")"
    [ ! -e "$out.tmp" ] || h="$h $(_uora_hint run-cleanup "$out.tmp")"
    [ "$why" = upload ] && [ "$_UORA_NOREF" = 1 ] && h="$h $_UORA_ENGLISH"
    if [ -n "$_UORA_UID" ] && [ "$_UORA_ARCHIVED" = 1 ]; then
      h="$h The consult chat $_UORA_UID was answered and is in ChatGPT's archive."
    elif [ -n "$_UORA_UID" ]; then
      h="$h The consult chat $_UORA_UID was not confirmed archived and may still finish in ChatGPT; re-run the consult."
    elif [ -n "$_UORA_SENT" ]; then
      case "$why" in timeout|cancelled) h="$h A send may have happened. $_UORA_CHECK_CHAT" ;; esac
    fi
    errs="$why" hints="$h"
  elif [ "$_UORA_ARCHIVED" != 1 ]; then
    errs=archive hints="$(_uora_hint archive)"
  fi
  if [ "$_UORA_CLOSED" != 1 ]; then
    errs="${errs:+$errs$'\n'}tab-cleanup" hints="${hints:+$hints }$(_uora_hint tab-cleanup "$_UORA_TAG")"
    if [ "$_UORA_KEEP" = 1 ]; then
      hints="$hints This consult kept its lock, so the next one will wait until you clear it"
      if [ "$mode" = background ]; then hints="$hints; $out.dispatch.err says how."; else hints="$hints; the line below says how."; fi
    fi
  fi
  # Before the notices, so a failure is one of them; the answer is out by now, and record.json stays.
  _uora_cleanup "$rd" 2>/dev/null || errs="${errs:+$errs$'\n'}run-cleanup" hints="${hints:+$hints }$(_uora_hint run-cleanup "$rd")"
  shown="$hints"   # the legacy-keys notice is already on stderr from the consult's start (once)
  [ -n "${_UORA_NOTE_HINT:-}" ] && hints="${hints:+$hints }$_UORA_NOTE_HINT"   # the legacy-keys notice
  # Notices are published before the completion marker (record.json's status). A notice that cannot
  # be written must not vanish behind an `ok`: the run becomes `error internal`, and the notices go
  # to stderr in both modes so the operator still sees them.
  local pub=1
  if [ -n "$errs" ]; then
    # rm, then a noclobber write: a symlink planted at the .partial path is never written through.
    { rm -f -- "$out.err.partial" && ( set -C; printf '%s\n' "$errs" > "$out.err.partial" ) \
        && mv -f -- "$out.err.partial" "$out.err"; } 2>/dev/null || pub=0
  fi
  if [ -n "$hints" ]; then
    { rm -f -- "$out.hint.partial" && ( set -C; printf '%s\n' "$hints" > "$out.hint.partial" ) \
        && mv -f -- "$out.hint.partial" "$out.hint"; } 2>/dev/null || pub=0
  fi
  if [ "$pub" = 0 ]; then
    rm -f -- "$out.err.partial" "$out.hint.partial"
    echo "ultra-oracle: the consult's notices could not be written next to $out: ${hints:-$errs}" >&2
    [ "$st" = ok ] && st=error why=internal
  elif [ "$mode" = blocking ] && [ -n "$shown" ]; then
    echo "ultra-oracle: $shown" >&2
  fi
  _uora_log_flush
  # shellcheck disable=SC2016  # single-quoted jq program: $names are jq variables, not shell ones.
  _uora_record "$rd" --arg s "$st" --arg r "$why" --arg id "$_UORA_UID" --argjson c "$_UORA_CLOSED" --argjson e "$(_uora_now || echo null)" \
    '. + {status: $s, reason: $r, phase: (if $s == "ok" then "captured" else .phase end),
          uora_id: (if $id == "" then null else $id end), closed: ($c == 1), finished: $e}' \
    || { echo "ultra-oracle: record.json could not be written; the consult reports error" >&2; return 1; }
}

# A missing or unreadable record.json, or one with no status, reads as "error", so a failed
# completion write can never surface as "ok" (.rc 0).
_uora_status_of() { $_UORA_JQ -r '.status // "error"' "$1/record.json" 2>/dev/null || printf 'error'; }
