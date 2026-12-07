#!/usr/bin/env bash
# tests/test-fetch-pr-state-zsh.sh — scripts/fetch-pr-state.sh sourced from zsh (#1242)
#
# Under zsh BASH_SOURCE is empty, so the helper's own directory would resolve to the
# CWD, which for the pr-grinder worker is the checkout under review. The helper must
# refuse (FETCH_OK=0) and load nothing from there; dash and ksh must refuse too. Each
# shell case is skipped, and says so, where that shell is not installed.
# The single-quoted zsh programs expand inside zsh, not here.
# shellcheck disable=SC2016
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HELPER="$ROOT/scripts/fetch-pr-state.sh"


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
have_zsh=0; command -v zsh >/dev/null 2>&1 && have_zsh=1
out=""; out2=""
if [[ "$have_zsh" = 1 ]]; then
out="$(run_zsh '. "$1" 123; print -r -- "FETCH_OK=${FETCH_OK:-unset}"')"
# A caller-set BASH_SOURCE (with KSH_ARRAYS, subscript 0 reads it) must not pass.
out2="$(run_zsh 'setopt KSH_ARRAYS; BASH_SOURCE=("$1"); . "$1" 123; print -r -- "FETCH_OK=${FETCH_OK:-unset}"')"
fi
# dash (or sh) must reach the refusal too, before any bash-only syntax.
out3=""; out4=""
if command -v dash >/dev/null 2>&1; then
  out3="$(cd "$TMP/decoy" && PATH="$TMP/bin:$PATH" dash -c '. "$1" 123; echo "FETCH_OK=${FETCH_OK:-unset}"' _ "$HELPER" 2>&1)"
  # An exported BASH_VERSION must not get dash past the probe.
  out4="$(cd "$TMP/decoy" && PATH="$TMP/bin:$PATH" BASH_VERSION=5.2 dash -c '. "$1" 123; echo "FETCH_OK=${FETCH_OK:-unset}"' _ "$HELPER" 2>&1)"
fi
# ksh has [[ and arrays; a caller-set BASH_SOURCE must not get it past the probe.
out5=""
if command -v ksh >/dev/null 2>&1; then
  out5="$(cd "$TMP/decoy" && PATH="$TMP/bin:$PATH" ksh -c 'BASH_SOURCE=("$1"); . "$1" 123; echo "FETCH_OK=${FETCH_OK:-unset}"' _ "$HELPER" 2>&1)"
fi
ran="$(find "$TMP" -maxdepth 1 -name 'ran-*' -print)"

fail=0
if [[ "$have_zsh" = 0 ]]; then echo "  SKIP  zsh not installed"
else
  if [[ "$out" == *"FETCH_OK=0"* ]]; then echo "  PASS  sourced from zsh, the helper refuses (FETCH_OK=0)"; else echo "  FAIL  expected FETCH_OK=0, got: $out"; fail=1; fi
  if [[ "$out2" == *"FETCH_OK=0"* ]]; then echo "  PASS  a forged BASH_SOURCE under zsh still refuses"; else echo "  FAIL  forged BASH_SOURCE: $out2"; fail=1; fi
fi
if ! command -v dash >/dev/null 2>&1; then echo "  SKIP  dash not installed"
elif [[ "$out3" == "FETCH_OK=0" ]]; then echo "  PASS  sourced from dash, the helper returns to its caller with FETCH_OK=0"
else echo "  FAIL  dash: ${out3:-<no output: the helper ended the caller>}"; fail=1; fi
if command -v dash >/dev/null 2>&1; then
  if [[ "$out4" == "FETCH_OK=0" ]]; then echo "  PASS  dash with an inherited BASH_VERSION still refuses"; else echo "  FAIL  dash + BASH_VERSION: ${out4:-<no output: the helper ended the caller>}"; fail=1; fi
fi
if ! command -v ksh >/dev/null 2>&1; then echo "  SKIP  ksh not installed"
elif [[ "$out5" == "FETCH_OK=0" ]]; then echo "  PASS  ksh with a caller-set BASH_SOURCE refuses"
else echo "  FAIL  ksh: ${out5:-<no output: the helper ended the caller>}"; fail=1; fi
if [[ ! -e "$TMP/gh-called" ]]; then echo "  PASS  no GitHub fetch was started"; else echo "  FAIL  gh was called"; fail=1; fi
# Genuine bash with an inherited ZSH_VERSION must still pass the probe: it fetches
# (and, with the stub, fails) rather than refusing before any fetch. Runs after the
# no-fetch check above, which covers the refusing shells.
(cd "$TMP/decoy" && PATH="$TMP/bin:$PATH" ZSH_VERSION=5.9 bash -c '. "$1" 123' _ "$HELPER" >/dev/null 2>&1)
if [[ -e "$TMP/gh-called" ]]; then echo "  PASS  bash with an inherited ZSH_VERSION is still accepted"; else echo "  FAIL  bash with ZSH_VERSION was refused"; fail=1; fi
# Re-read after every run above, the bash one included.
ran="$(find "$TMP" -maxdepth 1 -name 'ran-*' -print)"
if [[ -z "$ran" ]]; then echo "  PASS  no decoy in the CWD was loaded"; else echo "  FAIL  decoys ran: $ran"; fail=1; fi
exit "$fail"
