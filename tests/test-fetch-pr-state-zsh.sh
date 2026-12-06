#!/usr/bin/env bash
# tests/test-fetch-pr-state-zsh.sh — scripts/fetch-pr-state.sh sourced from zsh (#1242)
#
# Under zsh BASH_SOURCE is empty, so the helper's own directory would resolve to the
# CWD, which for the pr-grinder worker is the checkout under review. The helper must
# refuse (FETCH_OK=0) and load nothing from there. Skips where zsh is not installed.
# The single-quoted zsh programs expand inside zsh, not here.
# shellcheck disable=SC2016
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HELPER="$ROOT/scripts/fetch-pr-state.sh"

if ! command -v zsh >/dev/null 2>&1; then
  echo "SKIP: zsh not installed"
  exit 0
fi

TMP="$(mktemp -d)" && [[ -d "$TMP" ]] || { echo "FAIL: mktemp -d"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/decoy/lib" "$TMP/bin"
# Decoys named like the helper's dependencies: each records that it ran.
for f in lib/head-push-date.sh github-server-now.sh augment-equiv-acks.sh; do
  printf 'touch "%s/ran-%s"\n' "$TMP" "${f//\//-}" > "$TMP/decoy/$f"
done
# No network: a gh stub that records every call, so a fetch the helper should
# never have started is visible even though it would also fail.
printf '#!/bin/sh\ntouch "%s/gh-called"\nexit 1\n' "$TMP" > "$TMP/bin/gh"; chmod +x "$TMP/bin/gh"

run_zsh() { (cd "$TMP/decoy" && PATH="$TMP/bin:$PATH" zsh -fc "$1" _ "$HELPER" 2>&1); }
out="$(run_zsh '. "$1" 123; print -r -- "FETCH_OK=${FETCH_OK:-unset}"')"
# A caller-set BASH_SOURCE (with KSH_ARRAYS, subscript 0 reads it) must not pass.
out2="$(run_zsh 'setopt KSH_ARRAYS; BASH_SOURCE=("$1"); . "$1" 123; print -r -- "FETCH_OK=${FETCH_OK:-unset}"')"
# dash (or sh) must reach the refusal too, before any bash-only syntax.
out3=""
if command -v dash >/dev/null 2>&1; then
  out3="$(cd "$TMP/decoy" && PATH="$TMP/bin:$PATH" dash -c '. "$1" 123; echo "FETCH_OK=${FETCH_OK:-unset}"' _ "$HELPER" 2>&1)"
fi
ran="$(find "$TMP" -maxdepth 1 -name 'ran-*' -print)"

fail=0
if [[ "$out" == *"FETCH_OK=0"* ]]; then echo "  PASS  sourced from zsh, the helper refuses (FETCH_OK=0)"; else echo "  FAIL  expected FETCH_OK=0, got: $out"; fail=1; fi
if [[ "$out2" == *"FETCH_OK=0"* ]]; then echo "  PASS  a forged BASH_SOURCE under zsh still refuses"; else echo "  FAIL  forged BASH_SOURCE: $out2"; fail=1; fi
if ! command -v dash >/dev/null 2>&1; then echo "  SKIP  dash not installed"
elif [[ "$out3" == "FETCH_OK=0" ]]; then echo "  PASS  sourced from dash, the helper returns to its caller with FETCH_OK=0"
else echo "  FAIL  dash: ${out3:-<no output: the helper ended the caller>}"; fail=1; fi
if [[ ! -e "$TMP/gh-called" ]]; then echo "  PASS  no GitHub fetch was started"; else echo "  FAIL  gh was called"; fail=1; fi
if [[ -z "$ran" ]]; then echo "  PASS  no decoy in the CWD was loaded"; else echo "  FAIL  decoys ran: $ran"; fail=1; fi
exit "$fail"
