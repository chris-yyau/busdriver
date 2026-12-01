#!/usr/bin/env bash
# tests/test-blueprint-slot-emphasis.sh — one emphasis per blueprint-review reviewer slot.
#
# Design: docs/specs/2026-12-01-blueprint-review-slot-emphasis-design.md
#   (1) the shipped emphasis files: present, non-blank, distinct, free of the
#       "Document to review:" line and of the loop's scope-deferral phrases
#   (2) the REAL _bp_canary_prompt frame: head canary, [agy checkout line + blank],
#       emphasis, blank, FULL_PROMPT, tail canary — whole output compared
#   (3) each call site passes its own REVIEWER_N_CLI and SLOT_EMPHASIS_N
#   (4) the loader runs before the stale-artifact cleanup and the UltraOracle dispatch
#   (5) the loader, on a temporary copy of the plugin: a missing / empty / blank file
#       stops the round (exit 1, reason logged, nothing dispatched, prior artifacts and
#       iteration untouched); a positive control with valid files reaches the reviewer
#
# Offline: a stub agy on PATH, BUSDRIVER_REVIEW_CLI=agy. No network, no model.
# Usage: bash tests/test-blueprint-slot-emphasis.sh [plugin-root]
# shellcheck disable=SC2015
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
. "$(dirname "$0")/lib/system-path-free-scripts.sh" || exit 1
DIR="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)" || exit 1
LOOP_SRC="$DIR/skills/blueprint-review/scripts/run-design-review-loop.sh"
PROMPTS="$DIR/skills/blueprint-review/prompts"
PASSN=0; FAILN=0
ok()  { echo "  PASS  $1"; PASSN=$((PASSN + 1)); }
bad() { echo "  FAIL  $1"; FAILN=$((FAILN + 1)); }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }

echo "── (1) shipped emphasis files ──────────────────────────────"
SCOPE_PHRASES=("OUT OF SCOPE" "follow-up PR" "deferred to follow-up" "post-merge" "inherited from parent")
# The loop's own list must still be the one checked here.
grep -qF 'SCOPE_EXPANSION_PATTERN="OUT OF SCOPE|follow-up PR|deferred to follow-up|post-merge|inherited from parent"' "$LOOP_SRC" \
  && ok  "scope-deferral phrase list matches the loop's SCOPE_EXPANSION_PATTERN" \
  || bad "scope-deferral phrase list drifted from the loop's SCOPE_EXPANSION_PATTERN"
for n in 1 2 3; do
  f="$PROMPTS/slot_emphasis_$n.txt"
  v=""; [[ -f "$f" ]] && v=$(<"$f")
  [[ "$v" == *[![:space:]]* ]] && ok "slot $n: file present and non-blank" || bad "slot $n: file missing or blank ($f)"
  grep -qx 'Document to review:' "$f" 2>/dev/null && bad "slot $n: contains the 'Document to review:' line" || ok "slot $n: no 'Document to review:' line"
  hit=""
  for p in "${SCOPE_PHRASES[@]}"; do grep -qF -- "$p" "$f" 2>/dev/null && hit="$p"; done
  [[ -z "$hit" ]] && ok "slot $n: no scope-deferral phrase" || bad "slot $n: contains scope-deferral phrase '$hit'"
done
if cmp -s "$PROMPTS/slot_emphasis_1.txt" "$PROMPTS/slot_emphasis_2.txt" \
   || cmp -s "$PROMPTS/slot_emphasis_1.txt" "$PROMPTS/slot_emphasis_3.txt" \
   || cmp -s "$PROMPTS/slot_emphasis_2.txt" "$PROMPTS/slot_emphasis_3.txt"; then
  bad "two slots ship the same emphasis"
else
  ok "the three emphasis files differ"
fi

echo ""
echo "── (2) the real _bp_canary_prompt frame ────────────────────"
fn=$(sed -n '/^_bp_canary_prompt() {/,/^}/p' "$LOOP_SRC")
[[ -n "$fn" ]] && ok "extracted _bp_canary_prompt from the loop" || bad "could not extract _bp_canary_prompt"
FRAME_OUT="$(mktemp)" || exit 1
(
  eval "$fn"
  SENT="SENTINEL-$$-design-body"
  FULL_PROMPT="$(cat "$PROMPTS/comprehensive_review_prompt.txt")

Document to review:
---
$SENT
---"
  for n in 1 2 3; do
    emph=$(<"$PROMPTS/slot_emphasis_$n.txt")
    for cli in codex /opt/bin/agy; do
      out=$(_bp_canary_prompt HEADNONCE TAILNONCE "$cli" "$emph")
      first=${out%%$'\n'*}; last=${out##*$'\n'}
      body=${out#*$'\n'}; body=${body%$'\n'*}
      want="$emph"$'\n\n'"$FULL_PROMPT"
      [[ "$cli" == */agy ]] && want="Reviewed checkout (absolute path; resolve relative file references against it, read-only): $PWD"$'\n\n'"$want"
      if [[ "$first" == "INPUT CANARY (start): HEADNONCE "* && "$last" == "INPUT CANARY (end): TAILNONCE "* && "$body" == "$want" && "$body" == *"$SENT"* ]]; then
        echo "OK slot $n ${cli##*/}: canary, [checkout], emphasis, blank, FULL_PROMPT (with sentinel), canary"
      else
        echo "BAD slot $n ${cli##*/}: frame differs"
      fi
      for m in 1 2 3; do
        [[ "$m" == "$n" ]] && continue
        other=$(head -n 1 "$PROMPTS/slot_emphasis_$m.txt")
        [[ "$out" == *"$other"* ]] && echo "BAD slot $n ${cli##*/}: carries slot $m's emphasis"
      done
    done
  done
  if ( _bp_canary_prompt H T codex ) >/dev/null 2>&1; then echo "BAD omitted emphasis argument accepted"; else echo "OK omitted emphasis argument fails"; fi
  if ( _bp_canary_prompt H T codex "" ) >/dev/null 2>&1; then echo "BAD empty emphasis argument accepted"; else echo "OK empty emphasis argument fails"; fi
) > "$FRAME_OUT" 2>&1
frame_rc=$?
[[ "$frame_rc" == 0 ]] && ok "frame checks ran to completion (rc=0)" || bad "frame-check subshell exited rc=$frame_rc"
frame_ok=$(grep -c '^OK ' "$FRAME_OUT")
# 3 slots x 2 CLIs + the two required-argument checks
[[ "$frame_ok" == 8 ]] && ok "all 8 frame checks reported" || bad "only $frame_ok of 8 frame checks reported"
while IFS= read -r line; do
  case "$line" in OK\ *) ok "${line#OK }" ;; BAD\ *) bad "${line#BAD }" ;; *) bad "unexpected output: $line" ;; esac
done < "$FRAME_OUT"
rm -f "$FRAME_OUT"

echo ""
echo "── (3) call sites ──────────────────────────────────────────"
for pair in 'AGY:1' 'CODEX:2' 'GROK:3'; do
  v="${pair%%:*}" n="${pair#*:}"
  grep -qF "${v}_PROMPT=\$(_bp_canary_prompt \"\$${v}_CANARY_HEAD\" \"\$${v}_CANARY\" \"\$REVIEWER_${n}_CLI\" \"\$SLOT_EMPHASIS_${n}\")" "$LOOP_SRC" \
    && ok "slot $n call site passes REVIEWER_${n}_CLI and SLOT_EMPHASIS_${n}" \
    || bad "slot $n call site does not pass REVIEWER_${n}_CLI then SLOT_EMPHASIS_${n}"
done

echo ""
echo "── (4) loader position ─────────────────────────────────────"
ln_loader=$(grep -n '^  for _se_n in 1 2 3; do$' "$LOOP_SRC" | head -n 1 | cut -d: -f1)
ln_clean=$(grep -n 'log_info "Cleaning stale artifacts..."' "$LOOP_SRC" | head -n 1 | cut -d: -f1)
ln_oracle=$(grep -nF 'ULTRA_ORACLE_DISPATCH_STATUS="$(ultra_oracle_consult' "$LOOP_SRC" | head -n 1 | cut -d: -f1)
[[ -n "$ln_loader" && -n "$ln_clean" && -n "$ln_oracle" && "$ln_loader" -lt "$ln_clean" && "$ln_loader" -lt "$ln_oracle" ]] \
  && ok "the loader (line $ln_loader) runs before the cleanup ($ln_clean) and the UltraOracle dispatch ($ln_oracle)" \
  || bad "loader position — loader=$ln_loader cleanup=$ln_clean oracle=$ln_oracle"

echo ""
echo "── (5) loader behavior on a temporary plugin copy ──────────"
T="$(mktemp -d)" || exit 1
[[ -n "$T" && -d "$T" ]] || { echo "mktemp -d produced no directory"; exit 1; }
trap 'rm -rf "$T"' EXIT INT TERM
export HOME="$T/home"; mkdir -p "$HOME/.claude" "$T/bin"
for c in jq git python3 perl timeout gtimeout shasum sha256sum; do
  p="$(command -v "$c" 2>/dev/null)" && ln -s "$p" "$T/bin/$c"
done
export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export BUSDRIVER_REVIEW_CLI=agy BLUEPRINT_COVERAGE_PROVENANCE=0
export BUSDRIVER_PLUGIN_ROOT="$DIR" CLAUDE_PLUGIN_ROOT="$DIR" BUSDRIVER_STATE_DIR=".claude"
system_path_free_scripts "$DIR" "$T/copy"
LOOP="$T/copy/scripts/run-design-review-loop.sh"
INIT="$T/copy/scripts/init-design-review.sh"

# Records the prompt it was handed and echoes its canaries; 1.1 keeps dispatch on the argv rung.
cat > "$T/bin/agy" <<EOF
#!/bin/bash
[ "\$1" = --version ] && { echo "agy 1.1.0"; exit 0; }
p=""
while [ \$# -gt 0 ]; do case "\$1" in --print) p="\$2"; shift 2;; *) shift;; esac; done
printf '%s' "\$p" > "$T/seen.txt"
h=\$(printf '%s\n' "\$p" | sed -n '1s/^INPUT CANARY (start): \([0-9a-f]\{32\}\) .*/\1/p')
t=\$(printf '%s\n' "\$p" | sed -n '\$s/^INPUT CANARY (end): \([0-9a-f]\{32\}\) .*/\1/p')
printf '{"status": "FAIL", "reviewer_id": "agy", "issues": [], "metadata": {"input_canary_head": "%s", "input_canary": "%s"}}\n' "\$h" "\$t"
EOF
chmod +x "$T/bin/agy"
[[ "$(command -v agy)" == "$T/bin/agy" ]] || { echo "FAIL: agy resolves to $(command -v agy), not the stub"; exit 1; }

RD=docs/reviews/plan
run_case() {  # <name> <slot> <missing|empty|blank|none>
  rm -rf "$T/copy/prompts"; cp -R "$PROMPTS" "$T/copy/prompts" || exit 1
  local f="$T/copy/prompts/slot_emphasis_$2.txt"
  case "$3" in
    missing) rm -f "$f" ;;
    empty)   : > "$f" ;;
    blank)   printf ' \n\t\n  ' > "$f" ;;
  esac
  rm -f "$T/seen.txt"
  mkdir -p "$T/$1/.claude"; cd "$T/$1" || exit 1; git init -q || exit 1
  printf '# Plan\n\nStep 1: do a thing.\n' > plan.md
  PLAN_BEFORE=$(cat plan.md)
  bash "$INIT" plan.md 3 >/dev/null 2>&1
  printf 'prior-round-artifact\n' > "$RD/agy.json"
  ITER_BEFORE=$(grep -m1 '^iteration:' "$RD/state.md")
  bash "$LOOP" </dev/null >"$T/$1.log" 2>&1; RC=$?
  ITER_AFTER=$(grep -m1 '^iteration:' "$RD/state.md")
}

for spec in "missing:1:missing" "empty:2:empty" "blank:3:blank"; do
  name="${spec%%:*}"; rest="${spec#*:}"; slot="${rest%%:*}"; how="${rest#*:}"
  case "$how" in missing) why="missing" ;; *) why="empty or whitespace-only" ;; esac
  run_case "$name" "$slot" "$how"
  [[ "$RC" == 1 ]] && ok "$name (slot $slot): the round exits 1" || bad "$name (slot $slot): rc=$RC, want 1"
  grep -qF "slot_emphasis_$slot.txt: $why" "$T/$name.log" \
    && ok "$name (slot $slot): the log names the file and the reason" \
    || bad "$name (slot $slot): no log line naming slot_emphasis_$slot.txt and '$why'"
  [[ ! -e "$T/seen.txt" ]] && ok "$name (slot $slot): no reviewer CLI dispatched" || bad "$name (slot $slot): a reviewer CLI was dispatched"
  [[ "$(cat "$RD/agy.json" 2>/dev/null)" == prior-round-artifact ]] \
    && ok "$name (slot $slot): the prior round's artifact is untouched" \
    || bad "$name (slot $slot): the prior round's artifact was changed or removed"
  [[ -n "$ITER_BEFORE" && "$ITER_BEFORE" == "$ITER_AFTER" ]] \
    && ok "$name (slot $slot): iteration unchanged ($ITER_AFTER)" \
    || bad "$name (slot $slot): iteration '$ITER_BEFORE' -> '$ITER_AFTER'"
  [[ ! -e "$RD/.loop.pid" ]] && ok "$name (slot $slot): .loop.pid released" || bad "$name (slot $slot): .loop.pid left behind"
  [[ -f plan.md && "$(cat plan.md)" == "$PLAN_BEFORE" ]] \
    && ok "$name (slot $slot): plan.md is unchanged" \
    || bad "$name (slot $slot): plan.md was changed or removed"
  python3 -I "$DIR/hooks/gate-scripts/lib/marker_ops.py" reviewed plan.md; mrc=$?
  [[ "$mrc" == 1 ]] && ok "$name (slot $slot): marker_ops reads plan.md as not reviewed (rc=1)" \
    || bad "$name (slot $slot): marker_ops reviewed rc=$mrc, want 1 (not reviewed)"
done

run_case control 1 none
[[ "$RC" == 2 && -s "$T/seen.txt" ]] \
  && ok "control: valid files reach the reviewer stub and stop for the arbiter (rc=2)" \
  || bad "control: rc=$RC, stub ran=$([[ -s "$T/seen.txt" ]] && echo yes || echo no)"
grep -qF "$(head -n 1 "$PROMPTS/slot_emphasis_1.txt")" "$T/seen.txt" 2>/dev/null \
  && ok "control: the slot-1 reviewer received slot 1's emphasis" \
  || bad "control: the slot-1 reviewer did not receive slot 1's emphasis"

echo ""
echo "── Results: $PASSN/$((PASSN + FAILN)) passed ──"
[[ "$FAILN" -eq 0 ]] || exit 1
