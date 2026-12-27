#!/bin/bash
# tests/lib/fake-ego-browser.sh — a stand-in ego-browser for the adapter suites. It reads the op from the
# rendered call on stdin, answers from $HOME/.uora-fake/scenario, and writes the result file as step.js does.
# The adapter runs it under env -i, so everything it reads lives under $HOME. bash 3.2.
set -u
JQ=/usr/bin/jq
F="$HOME/.uora-fake"
ID=6a1f0c2e-1111-4222-8333-0000000c0de0

case "$*" in
  --version)
    case "$(cat "$F/version" 2>/dev/null)" in hang) while :; do sleep 1; done ;; '') echo 'ego-browser 0.6.5.39' >&2 ;; *) cat "$F/version" >&2 ;; esac   # on stderr, as the real one
    exit 0 ;;
  nodejs) ;;
  *) printf '%s\n' "$*" >>"$F/bad-argv"; exit 64 ;;   # the adapter uses no other form
esac

N=1; while ! mkdir "$F/call.$N" 2>/dev/null; do N=$((N + 1)); [ "$N" -lt 1000 ] || exit 70; done
S="$F/call.$N/call.js"
cat >"$S"
env | LC_ALL=C sort >"$F/call.$N/env"
grep -q '__UORA_' "$S" && echo "$N" >>"$F/placeholder"
CFG="$(sed -n '1s/^const cfg = \(.*\);$/\1/p' "$S")"
cfg() { $JQ -r "$1" <<<"$CFG"; }
n="$(cfg .n)" tag="$(cfg .tag)" rd="$(cfg .rd)" key="$(cfg 'if .op == "eval" then .snippet else .op end')"
grep -qF "uora-$tag.txt" "$S" || echo "$N" >>"$F/placeholder"   # every call names the real staged file
cp "$rd/core.pid" "$F/core.pid" 2>/dev/null

put() { ( umask 077; printf '%s\n' "$2" >"$rd/c/$1.tmp" ) 2>/dev/null && mv -f "$rd/c/$1.tmp" "$rd/c/$1"; }
answer() { # get: the answer file, then its SAVED line
  local a="$F/call.$N/answer.json" sha
  $JQ -cj --arg t "$tag" --arg id "$ID" '.tag = $t | .id = $id | .attachment = "uora-" + $t + ".txt"' "$F/${1:-answer-ok}.json" >"$a"
  if [ -f "$F/mutate" ]; then $JQ -cj "$(cat "$F/mutate")" "$a" >"$a.2" && mv "$a.2" "$a"; fi
  if command -v sha256sum >/dev/null 2>&1; then sha="$(sha256sum <"$a")"; else sha="$(shasum -a 256 <"$a")"; fi
  R="SAVED $(wc -c <"$a" | tr -dc 0-9) ${sha%% *}"
  case "${2:-}" in
    hash) LC_ALL=C tr Q q <"$a" >"$a.2" && mv "$a.2" "$a" ;;   # the same size, other bytes
    size) printf ' ' >>"$a" ;;
  esac
  ( umask 077; cat "$a" >"$rd/c/answer.$n.json" )
}
# The next scripted answer for this step: "key=VALUE" lines are used once, in order; "key*=VALUE" for ever.
next() {
  local i
  i="$(cat "$F/used.$key" 2>/dev/null || echo 0)"; i=$((i + 1)); echo "$i" >"$F/used.$key"
  sed -n "s/^$key=//p" "$F/scenario" | sed -n "${i}p" | grep . && return
  sed -n "s/^$key\*=//p" "$F/scenario" | head -1 | grep . && return
  case "$key" in
    ping) echo PONG ;; open) echo 'PAGE p2' ;; close) echo CLOSED ;; upload) echo UPLOADED ;; get) echo @answer ;;
    j-home) echo READY ;; j-attached) echo ATTACHED ;; j-send) echo SENT ;; j-id) echo "UORA_ID $ID" ;; j-press) echo PRESSED ;;
    j-poll) echo DONE ;; j-archive) echo ARCHIVED ;; j-facts) echo '{"chips":1,"dialogs":1,"sentence":true,"title":"Some notice"}' ;;
  esac
}
R="$(next)"
# "+SECS VALUE" moves the fake clock first; "~SECS VALUE" really waits before answering.
while :; do
  case "$R" in
    +*) s="${R%% *}"; R="${R#* }"; echo $(( $(cat "$F/skew" 2>/dev/null || echo 0) + ${s#+} )) >"$F/skew" ;;
    '~'*) s="${R%% *}"; R="${R#* }"; echo "$key" >"$F/waiting"; sleep "${s#\~}" ;;
    *) break ;;
  esac
done
# As step.js: a changing call does nothing without the permit.
case "$key" in open|upload|j-send|j-press|j-archive) [ -e "$rd/permit" ] || R=STOPPED ;; esac
printf '%s %s\n' "$key" "$R" >>"$F/calls"
case "$R" in
  @lost) exit 1 ;;                              # no result file
  @hang) while :; do sleep 1; done ;;           # until the adapter's limit kills it
  # The script outlives its CLI (F4): SECS later it does its work, if there is still a permit, and answers.
  # @outlive keeps the CLI waiting, as a call the adapter has to end; @late lets it exit at once.
  @outlive*|@late*) s="${R#* }"; v="${s#* }"; s="${s%% *}"
    set -m
    ( sleep "$s"; if [ -e "$rd/permit" ]; then echo "$key" >>"$F/acted"; put "r.$n" "$v"; else echo "$key" >>"$F/stopped"; put "r.$n" STOPPED; fi ) </dev/null >/dev/null 2>&1 &
    : >"$F/outliving"
    case "$R" in @late*) exit 1 ;; esac
    while :; do sleep 1; done ;;
  @answer) answer ;;
  @cjk) answer answer-cjk ;;
  @badhash) answer answer-ok hash ;;
  @badsize) answer answer-ok size ;;
esac
put "r.$n" "$R"
echo '[1 "https://chatgpt.com/ a page title"]'   # the CLI's last line names pages; the adapter must drop it
