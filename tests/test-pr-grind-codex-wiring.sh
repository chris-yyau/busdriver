#!/usr/bin/env bash
# tests/test-pr-grind-codex-wiring.sh — static drift/wiring guard for the Codex
# auto-detect + GC restructure in skills/pr-grind/SKILL.md (ADR 0013 rev, #320/#327).
#
# CEILING (named honestly): golden-grep proves WIRING and ordering, not runtime
# behavior (syntax / branch nesting / var scope). The behavioral weight is carried
# by the three mechanism scripts' unit tests (test-codex-active-repo.sh,
# test-codex-retrigger-gc.sh, test-codex-nudge-if-expected.sh) plus the existing
# pr-grind integration. This test exists to catch the specific regressions the
# blueprint review flagged: swallowed stderr, bare script paths, mis-anchored GC,
# the two distant merge blocks drifting, and the default block's <PR_NUMBER> token.

set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SKILL_CORE="$SCRIPT_DIR/skills/pr-grind/SKILL.md"
SKILL_COMPLETION_DOC="$SCRIPT_DIR/skills/pr-grind/references/completion.md"
ACK_REQUERY="$SCRIPT_DIR/scripts/completion-ack-requery.sh"
GAP_ADMIN="$SCRIPT_DIR/scripts/approver-gap-admin.sh"

passed=0; failed=0
ok()   { echo "OK:   $1"; passed=$((passed + 1)); }
fail() { echo "FAIL: $1"; failed=$((failed + 1)); }

# The COMPLETION section lives in references/completion.md to keep ~23k
# tokens of merge-path detail out of the dispatcher's per-round context. It is
# the TAIL of the document, so concatenating core+completion in that order
# reproduces the original reading order — which the awk ordering assertions
# below (nudge < BEHIND < approver-gap, pin < inv, hoist < fresh) depend on.
# Assert against the joined view, never against either half alone.
for _f in "$SKILL_CORE" "$SKILL_COMPLETION_DOC" "$ACK_REQUERY" "$GAP_ADMIN"; do
  [ -f "$_f" ] || { fail "missing $_f"; echo "Results: $passed passed, $failed failed"; exit 1; }
done
SKILL="$(mktemp -t pr-grind-skill.XXXXXX)"
SKILL_COMPLETION="$(mktemp -t pr-grind-completion.XXXXXX)"
MERGE_VIEW="$(mktemp -t pr-grind-merge.XXXXXX)"
trap 'rm -f "$SKILL" "$SKILL_COMPLETION" "$MERGE_VIEW"' EXIT
# #1078: COMPLETION's ack re-query moved from an inline fence into
# scripts/completion-ack-requery.sh. The assertions below read it where it runs, so the
# view expands the doc's ONE call line into the script body after its argument preamble
# (everything after the CLAUDE_PLUGIN_ROOT line), inside the same bash fence.
# #1167: run with self-resolve off, so the installed ledger classifies, as in the writer.
_calls=$(grep -c '^BUSDRIVER_DISABLE_ACK_SELF_RESOLVE=1 bash "${CLAUDE_PLUGIN_ROOT}/scripts/completion-ack-requery.sh" ' "$SKILL_COMPLETION_DOC" || true)
if [ "$_calls" != 1 ]; then
  fail "completion.md must call scripts/completion-ack-requery.sh exactly once (found ${_calls:-0})"
  echo "Results: $passed passed, $failed failed"; exit 1
fi
awk -v body="$ACK_REQUERY" '
  /^BUSDRIVER_DISABLE_ACK_SELF_RESOLVE=1 bash "\$\{CLAUDE_PLUGIN_ROOT\}\/scripts\/completion-ack-requery\.sh" / {
    while ((getline l < body) > 0) { if (on) print l; else if (l ~ /^CLAUDE_PLUGIN_ROOT=\$\(cd /) on = 1 }
    next
  }
  { print }' "$SKILL_COMPLETION_DOC" > "$SKILL_COMPLETION"
grep -q '^STALE_BOTS=' "$SKILL_COMPLETION" || { fail "ack re-query body did not expand into the view"; echo "Results: $passed passed, $failed failed"; exit 1; }
cat "$SKILL_CORE" "$SKILL_COMPLETION" > "$SKILL"
# #1078: the auto-admin merge block's pre- and post-merge halves live in
# scripts/approver-gap-admin.sh (the typed `gh pr merge --admin` stays in the doc). The
# two-merge-block checks below read the doc and that script together.
cat "$SKILL" "$GAP_ADMIN" > "$MERGE_VIEW"

has()  { grep -qF "$1" "$SKILL"; }        # fixed-string presence
hasre(){ grep -qE "$1" "$SKILL"; }        # regex presence

# (a) CODEX_REGRACE initialized to CODEX_DONE (decouples warning from grace>0)
has 'CODEX_REGRACE="$CODEX_DONE"' && ok "CODEX_REGRACE init present" \
  || fail "missing CODEX_REGRACE=\"\$CODEX_DONE\" init"

# (b) grace guard keeps the `2>/dev/null` fail-soft redirect
has '[ "${CODEX_GRACE}" -gt 0 ] 2>/dev/null' && ok "grace guard retains 2>/dev/null" \
  || fail "grace guard dropped 2>/dev/null"

# (c) detector call discards STDOUT ONLY (stderr diagnostic must survive)
has 'scripts/codex-active-repo.sh" "$OWNER/$REPO" >/dev/null' \
  && ok "detector call redirects stdout only" \
  || fail "detector call missing / not stdout-only"
if grep -qE 'codex-active-repo\.sh" "\$OWNER/\$REPO" >/dev/null 2>&1' "$SKILL"; then
  fail "detector call swallows stderr (>/dev/null 2>&1) — diagnostic lost"
else
  ok "detector call does NOT swallow stderr"
fi

# (d) both scripts invoked via ${CLAUDE_PLUGIN_ROOT}/scripts/ — reject bare names
has '${CLAUDE_PLUGIN_ROOT}/scripts/codex-active-repo.sh' && ok "detector uses plugin-root path" \
  || fail "detector not invoked via \${CLAUDE_PLUGIN_ROOT}/scripts/"
has '${CLAUDE_PLUGIN_ROOT}/scripts/codex-nudge-if-expected.sh' && ok "nudge uses plugin-root path" \
  || fail "nudge not invoked via \${CLAUDE_PLUGIN_ROOT}/scripts/"
if grep -qE 'bash "?codex-(active-repo|nudge-if-expected|retrigger-gc)\.sh' "$SKILL"; then
  fail "a Codex script is invoked by BARE name (PATH not guaranteed)"
else
  ok "no bare-name Codex script invocations"
fi

# (e) nudge passes the active bit POSITIONALLY (arg after $OWNER/$REPO), not env
has 'codex-nudge-if-expected.sh" "$PR" "$HEAD_FULL_SHA" "$OWNER/$REPO" "$CODEX_REPO_ACTIVE"' \
  && ok "nudge receives \$CODEX_REPO_ACTIVE positionally" \
  || fail "nudge missing positional \$CODEX_REPO_ACTIVE arg"
if grep -qE 'CODEX_REPO_ACTIVE=.*bash "\$\{CLAUDE_PLUGIN_ROOT\}/scripts/codex-nudge' "$SKILL"; then
  fail "active bit passed as ENV to the nudge (injectable — see #325)"
else
  ok "active bit not passed as env to the nudge"
fi

# (f) warning gated on CODEX_REPO_ACTIVE==1 AND the kill switch; copy says "engaged"
has '[ "$CODEX_REGRACE" = "none" ] && [ "$CODEX_REPO_ACTIVE" = "1" ]' \
  && ok "warning gated on none + CODEX_REPO_ACTIVE=1" \
  || fail "warning gate condition missing/changed"
has '[ "${PR_GRIND_CODEX_RETRIGGER:-1}" != "0" ]' \
  && ok "kill-switch guard present on detection" \
  || fail "kill-switch guard missing"
has 'has engaged on recent PRs of this repo' && ok 'warning copy says "engaged" (not "reviewed")' \
  || fail "warning copy missing / not engagement-accurate"

# (f2) Clean-path hoist (#467): the `none`-nudge must fire the instant a round
# converges to clean, DECOUPLED from COMPLETION — so a dispatcher that front-runs a
# merge-state probe and skips COMPLETION wholesale can never drop the nudge. Assert
# (1) the hoisted call exists with its clean guard, (2) the wrapper call sits INSIDE
# that guarded block (between the guard and the next `├──` sibling — not merely present
# somewhere in the file), and (3) the block is ORDERED BEFORE the COMPLETION FRESH_ACKS
# re-query (else it's re-buried in COMPLETION).
if has 'If RESULT_STATUS == clean AND RESULT_CODEX_ACK == "none"'; then
  ok "clean-path Codex nudge guard present (#467)"
else
  fail "clean-path Codex nudge guard missing (#467 regression — nudge re-buried in COMPLETION)"
fi
# (2) the wrapper invocation must live BETWEEN the guard line and the next `├──` node,
# proving it is inside the guarded clean-path block rather than orphaned elsewhere.
# shellcheck disable=SC2016  # $PR_NUMBER is matched literally, not expanded
HOIST_IN_BLOCK=$(awk '
  /If RESULT_STATUS == clean AND RESULT_CODEX_ACK == "none"/ { inblk=1; next }
  inblk && /^  ├──/                                          { inblk=0 }
  inblk && /codex-nudge-if-expected\.sh" "\$PR_NUMBER"/      { found=1 }
  END { print found ? "OK" : "BAD" }' "$SKILL")
if [[ "$HOIST_IN_BLOCK" == OK ]]; then
  ok "clean-path hoist call is inside the guarded block, using \$PR_NUMBER (#467)"
else
  fail "clean-path hoist call not inside the guarded block (#467 — guard/call decoupled)"
fi
# (3) ordering: guard must precede the COMPLETION FRESH_ACKS re-query.
HOIST_ORDER=$(awk '
  /If RESULT_STATUS == clean AND RESULT_CODEX_ACK == "none"/ { if (!hoist) hoist=NR }
  /^FRESH_ACKS="kody-ai=/                                 { if (!fresh) fresh=NR }
  END { print (hoist && fresh && hoist < fresh) ? "OK" : "BAD" }' "$SKILL")
if [[ "$HOIST_ORDER" == OK ]]; then
  ok "clean-path hoist ordered before COMPLETION FRESH_ACKS (#467)"
else
  fail "clean-path hoist NOT before COMPLETION nudge — ordering regression (#467)"
fi
# (4) the hoisted guard must ALSO include the kill-switch check — otherwise the
# nudge would post while PR_GRIND_CODEX_RETRIGGER=0, violating the documented
# off-switch behavior (cubic finding, PR #470).
HOIST_KILLSWITCH=$(awk '
  /If RESULT_STATUS == clean AND RESULT_CODEX_ACK == "none"/ { inblk=1; next }
  inblk && /^  ├──/                                          { inblk=0 }
  inblk && /PR_GRIND_CODEX_RETRIGGER:-1.*!= "0"/              { found=1 }
  END { print found ? "OK" : "BAD" }' "$SKILL")
if [[ "$HOIST_KILLSWITCH" == OK ]]; then
  ok "clean-path hoist guard includes kill-switch check (#470)"
else
  fail "clean-path hoist guard missing kill-switch check — nudge could post while PR_GRIND_CODEX_RETRIGGER=0 (#470)"
fi

# (5) gh-routing containment (#470 P1 / #416): the hoisted subshell makes credentialed
# `gh` calls, so a repo-controlled GH_HOST/GH_REPO could redirect them to an attacker
# host/repo. The block MUST pin the host + clear the repo override, and MUST NOT derive
# the repo from an ambient `gh repo view` (itself routable). Scope both checks to the
# hoisted block so they can't be satisfied by an unrelated site elsewhere in the file.
HOIST_CONTAIN=$(awk '
  /If RESULT_STATUS == clean AND RESULT_CODEX_ACK == "none"/ { inblk=1; next }
  inblk && /^  ├──/                                          { inblk=0 }
  inblk && /export GH_HOST=github\.com/    && !pin { pin=NR }
  inblk && /unset GH_REPO/                 && !clr { clr=NR }
  inblk && /codex-nudge-if-expected\.sh/   && !inv { inv=NR }
  inblk && /\$\(gh repo view/                       { ambient=1 }
  # both guards must PRECEDE the credentialed wrapper invocation, not merely
  # appear somewhere in the block (Codex P2, PR #474): a reorder that drops the
  # pin/unset below the gh call would otherwise still pass while containment breaks.
  END { print (pin && clr && inv && pin<inv && clr<inv && !ambient) ? "OK" : "BAD" }' "$SKILL")
if [[ "$HOIST_CONTAIN" == OK ]]; then
  ok "clean-path hoist pins GH_HOST + clears GH_REPO, no ambient gh repo view (#470 P1)"
else
  fail "clean-path hoist missing gh-routing containment (GH_HOST pin / GH_REPO unset) or still uses ambient gh repo view (#470 P1 / #416)"
fi

# (g) GC wired into BOTH merge blocks after a MERGED guard; correct PR token per block
GC_COUNT=$(grep -c 'codex-retrigger-gc.sh' "$MERGE_VIEW" || true)
[ "$GC_COUNT" -eq 2 ] && ok "codex-retrigger-gc.sh wired exactly twice" \
  || fail "expected 2 gc call sites, found $GC_COUNT"
grep -qF 'codex-retrigger-gc.sh" "$PR"' "$GAP_ADMIN" && ok "auto-admin block GC uses \$PR" \
  || fail "auto-admin GC not using \$PR"
has 'codex-retrigger-gc.sh" "<PR_NUMBER>"' && ok "default block GC uses <PR_NUMBER> template literal" \
  || fail "default GC not using <PR_NUMBER>"
# ordering: every gc call must be preceded by a MERGE_STATE==MERGED guard
ORDER_OK=$(awk '
  /MERGE_STATE" != "MERGED"/ { seen=1 }
  /codex-retrigger-gc\.sh/   { if (!seen) { print "BAD"; exit } }
  END { print "OK" }' "$MERGE_VIEW")
[ "$ORDER_OK" = "OK" ] && ok "each GC call follows a MERGE_STATE==MERGED guard" \
  || fail "a GC call precedes its MERGED guard"

# (h) #427 head guard: BOTH executable merge invocations must pass
# --match-head-commit bound to the CLASSIFIED head SHA. Without it the merge is
# a non-atomic check-then-act — a push landing after classification merges an
# unreviewed head.
AA_BLOCK=$(awk '/approver-gap-admin\.sh" authorize / {on=1} on {print} on && /approver-gap-admin\.sh" settle / {exit}' "$SKILL_COMPLETION_DOC")
printf '%s\n' "$AA_BLOCK" | grep -qE '^  && \{ gh pr merge <PR_NUMBER> --squash --delete-branch --admin --match-head-commit <REVIEWED_HEAD> \|\| true; \\$' \
  && [ "$(printf '%s\n' "$AA_BLOCK" | grep -c .)" -eq 3 ] \
  && ok "auto-admin merge carries --match-head-commit, runs only after authorize, then settles" \
  || fail "auto-admin merge missing --match-head-commit (#427)"
has 'gh pr merge <PR_NUMBER> --squash --delete-branch --match-head-commit "$REVIEWED_HEAD"' \
  && ok "default merge carries --match-head-commit" \
  || fail "default merge missing --match-head-commit (#427)"
# REVIEWED_HEAD must be TEMPLATE-SUBSTITUTED with the classified SHA, never
# re-derived at merge time. Re-deriving blesses whatever local HEAD is current —
# including a commit that landed after classification — which shrinks the guard
# to remote-only pushes instead of closing the race.
# FOUR sites since #505: the two merge blocks (--match-head-commit, #427) plus the
# two pr-grind-clean marker writes (default + --no-worktree), which record the same
# classified SHA as the marker's second field. The marker sites carry the identical
# no-re-derive requirement — a fresh headRefOid query there would stamp a
# post-classification push as reviewed, which is the bug #505 exists to catch.
# Since #1078 the auto-admin merge takes the same SHA as the `<REVIEWED_HEAD>` token
# (pinned in (h) above), so three `REVIEWED_HEAD=<full ...` assignments remain.
TEMPLATE_COUNT=$(grep -c 'REVIEWED_HEAD=<full 40-char SHA' "$SKILL" || true)
[ "$TEMPLATE_COUNT" -eq 3 ] && ok "REVIEWED_HEAD template-substituted in the default merge block + both marker writes" \
  || fail "expected 3 REVIEWED_HEAD template placeholders, found $TEMPLATE_COUNT"
if grep -qF 'REVIEWED_HEAD=$(' "$SKILL"; then
  fail "REVIEWED_HEAD re-derived at merge time — defeats the #427 guard"
else
  ok "REVIEWED_HEAD never re-derived in a merge block"
fi
# Same trap in the operator-facing [admin] decision templates: they must carry
# the substituted <REVIEWED_HEAD> token, never a live rev-parse.
if grep -qF -- '--match-head-commit $(' "$SKILL"; then
  fail "an [admin] template re-derives the SHA inline — defeats the #427 guard"
else
  ok "no --match-head-commit site re-derives the SHA inline"
fi
TMPL_ADMIN=$(grep -c -- '--admin --match-head-commit <REVIEWED_HEAD>' "$SKILL" || true)
# 2 operator [admin] decision templates + the typed auto-admin merge (#1078).
[ "$TMPL_ADMIN" -eq 3 ] && ok "both [admin] decision templates and the auto-admin merge carry the head guard" \
  || fail "expected 3 guarded --admin sites (2 templates + auto-admin merge), found $TMPL_ADMIN"

# (i) #427 P1 gap (PR #429 review): on a --match-head-commit rejection (HEAD moved
# after classification, MERGE_STATE never reaches MERGED), the already-written
# pr-grind-clean.local marker must be invalidated in BOTH merge blocks — else a
# subsequent plain `gh pr merge` (no head guard) can sail through pre-merge-gate.sh
# on the stale marker and merge an unclassified head.
# Since #1167 the invalidation is the audited drain (a typed rm of the name is forge-guarded),
# probed first because design-clear.sh --skip exits 1 on an absent marker.
MARKER_RM_COUNT=$(grep -c '( cd "$MARKER_REPO_ROOT" && bash "${CLAUDE_PLUGIN_ROOT}/scripts/design-clear.sh" --skip pr-grind-clean.local --yes >/dev/null ) || true' "$MERGE_VIEW" || true)
[ "$MARKER_RM_COUNT" -eq 2 ] && ok "clean marker invalidated on merge-state mismatch in both blocks" \
  || fail "expected 2 marker-invalidation sites, found $MARKER_RM_COUNT (#427 P1 gap)"
# ordering: every marker-invalidation must be preceded (in the same failure branch)
# by a MERGE_STATE != MERGED guard, and appear before that branch's exit 1 — so it
# actually fires on the guard-rejection path rather than unconditionally.
MARKER_ORDER_OK=$(awk '
  /MERGE_STATE" != "MERGED"/ { in_branch=1 }
  in_branch && /design-clear\.sh" --skip pr-grind-clean\.local --yes >\/dev\/null \) \|\| true$/ { seen_rm=1 }
  in_branch && /exit 1/ {
    if (!seen_rm) { found_bad=1; exit }
    in_branch=0; seen_rm=0
  }
  END { print (found_bad ? "BAD" : "OK") }' "$MERGE_VIEW")
[ "$MARKER_ORDER_OK" = "OK" ] && ok "marker invalidation precedes exit 1 in its failure branch" \
  || fail "marker invalidation missing/misordered relative to exit 1"
# (j) #842: once GitHub reports MERGED, both merge blocks drain the spent marker
# through the audited design-clear.sh path. Pin the count and that each drain sits
# AFTER its MERGE_STATE guard's failure branch closes (so it runs only on success),
# inside the `[ "$MARKER_PR" = ... ]` scope so another PR's marker is never drained.
# The success drains are the ones continued by `|| echo`; the removal drains (#1167) are counted in (i).
DRAIN_COUNT=$(grep -c 'design-clear.sh" --skip pr-grind-clean.local --yes >/dev/null ) \\$' "$MERGE_VIEW" || true)
if [[ "$DRAIN_COUNT" -eq 2 ]]; then ok "spent clean marker drained post-merge in both blocks"
else fail "expected 2 post-merge marker drains, found $DRAIN_COUNT (#842 regression)"; fi
# The guard branch is closed by the `fi` AFTER its `exit 1`; a drain between the
# two would be unreachable, so only a drain after that `fi` counts.
drain_order() {
  awk '
    /MERGE_STATE" != "MERGED"/ { guard=1; exited=0; closed=0 }
    guard && /exit 1/ { exited=1 }
    guard && exited && /^fi$/ { closed=1 }
    # The drain must be the body of the MARKER_PR conditional: that `if` on the
    # line directly above, its `|| echo` continuation below, then that `fi`.
    want == 2 { want=1; if ($0 !~ /^    \|\| echo /) { bad=1; exit }; next }
    want == 1 { want=0; if ($0 !~ /^fi$/) { bad=1; exit }; next }
    /design-clear\.sh" --skip pr-grind-clean\.local --yes >\/dev\/null \) \\$/ {
      # The drain sits under its PR check and the provenance check (#1167) that continues it.
      if (!(guard && closed) || prev3 !~ /^if \[ "\$MARKER_PR" = / \
          || prev !~ /\{ gate_skip_file_repo_controlled "\$MARKER_REPO_ROOT" \.claude\/pr-grind-clean\.local; \[ \$\? -eq 1 \]; \} \); then$/) { bad=1; exit }
      guard=0; n++; want=2
    }
    { prev3=prev2; prev2=prev; prev=$0 }
    END { print ((bad || want || n != 2) ? "BAD" : "OK") }' "$1"
}
DRAIN_ORDER_OK=$(drain_order "$MERGE_VIEW")
if [[ "$DRAIN_ORDER_OK" = "OK" ]]; then ok "each marker drain follows its MERGE_STATE guard branch"
else fail "marker drain missing or not after its MERGE_STATE guard (#842)"; fi
# Negative control: move the first drain inside its guard branch (after exit 1,
# before fi) — the check must reject it.
DRAIN_MUT="$(mktemp -t pr-grind-drain-mut.XXXXXX)"
awk '
  /MERGE_STATE" != "MERGED"/ && !g { g=1 }
  /design-clear\.sh" --skip pr-grind-clean\.local --yes >\/dev\/null \) \\$/ && !moved_src { moved_src=1; next }
  { print }
  g && !moved && /exit 1/ { print "  ( cd x && bash \"y/design-clear.sh\" --skip pr-grind-clean.local --yes >/dev/null ) \\"; moved=1 }
' "$MERGE_VIEW" >"$DRAIN_MUT"
DRAIN_MUT_RESULT=$(drain_order "$DRAIN_MUT")
rm -f "$DRAIN_MUT"
if [[ "$DRAIN_MUT_RESULT" = "BAD" ]]; then ok "drain-order check rejects a drain inside the guard branch"
else fail "drain-order check accepted a drain before the guard branch's fi (#842)"; fi
# Negative control: unwrap the first drain from its MARKER_PR scope — must reject.
DRAIN_MUT="$(mktemp -t pr-grind-drain-mut.XXXXXX)"
awk '/^if \[ "\$MARKER_PR" = / && !u { u=1; next } { print }' "$MERGE_VIEW" >"$DRAIN_MUT"
DRAIN_MUT_RESULT=$(drain_order "$DRAIN_MUT")
rm -f "$DRAIN_MUT"
if [[ "$DRAIN_MUT_RESULT" = "BAD" ]]; then ok "drain-order check rejects a drain outside its MARKER_PR scope"
else fail "drain-order check accepted a drain not scoped to this PR's marker (#842)"; fi
# Negative control: close the MARKER_PR conditional before the first drain — must reject.
DRAIN_MUT="$(mktemp -t pr-grind-drain-mut.XXXXXX)"
awk '{ print } /^if \[ "\$MARKER_PR" = / && !c { c=1; print "fi" }' "$SKILL" >"$DRAIN_MUT"
DRAIN_MUT_RESULT=$(drain_order "$DRAIN_MUT")
rm -f "$DRAIN_MUT"
if [[ "$DRAIN_MUT_RESULT" = "BAD" ]]; then ok "drain-order check rejects a drain after its MARKER_PR conditional closes"
else fail "drain-order check accepted a drain outside a closed MARKER_PR conditional (#842)"; fi
# ── Codex first-engagement POLL loop (#420) ────────────────────────────
# WHY: the grace was a single blind `sleep 20`, but measured @codex-review →
# review latency on this repo is 3m37s–7m27s (PRs #412/#419/#409/#390). The
# re-poll always observed `none` and merged seconds before the review landed.
# These assert the blind sleep cannot come back.
hasre 'CODEX_GRACE="\$\{PR_GRIND_CODEX_GRACE_SECS:-480\}"' \
  && ok "grace deadline default is 480s (> measured Codex latency)" \
  || fail "CODEX_GRACE default is not 480 — a sub-minute default re-opens #420"
hasre 'CODEX_POLL="\$\{PR_GRIND_CODEX_POLL_SECS:-30\}"' \
  && ok "poll interval default 30s present" || fail "missing CODEX_POLL default"
has 'case "$CODEX_GRACE" in' && has 'case "$CODEX_POLL"' \
  && ok "both knobs sanitized against non-numeric input" \
  || fail "CODEX_GRACE/CODEX_POLL not sanitized"
has 'CODEX_DEADLINE=$(( $(date +%s) + CODEX_WAIT ))' \
  && ok "deadline computed once, before the loop" \
  || fail "deadline missing or recomputed inside the loop (wait could extend past CODEX_WAIT)"
has '_CODEX_REM=$(( CODEX_DEADLINE - $(date +%s) ))' \
  && ok "deadline tested at top of loop (never an unbounded hang)" || fail "missing deadline test"
# The long deadline must apply ONLY where Codex is expected. Without this, raising
# the default imposed an 8-minute wait on every Codex-LESS repo's merge.
has 'if [ "$CODEX_REPO_ACTIVE" != "1" ] && [ "$CODEX_EXPECTED" != "1" ]; then' \
  && ok "long wait gated on proven-active OR force-on" \
  || fail "wait not gated — Codex-less repos would pay the full deadline"
has 'pr-grind-codex-expected.local' \
  && ok "force-on opt-in resolved for the wait gate" || fail "force-on file not consulted"
# The force-on marker MUST resolve identically to codex-nudge-if-expected.sh:60-64
# (WORKTREE_DIR cwd, BUSDRIVER_MAIN_ROOT honored, LITERAL .claude) — a divergence
# lets the wrapper nudge while this gate caps the wait at 20s.
has '${_MR}/.claude/pr-grind-codex-expected.local' \
  && ok "force-on marker uses literal .claude (matches the wrapper)" \
  || fail "force-on marker path diverges from the wrapper's"
if grep -q 'BUSDRIVER_STATE_DIR:-.claude}/pr-grind-codex-expected' "$SKILL"; then
  fail "force-on marker honors BUSDRIVER_STATE_DIR but the wrapper does not — mismatch"
else
  ok "force-on marker does not diverge via BUSDRIVER_STATE_DIR"
fi
# After the wait, the FULL ledger must be recomputed -- not just the Codex entry.
# Re-folding Codex alone leaves 3 bots at pre-wait values across a 480s window, so a
# bot that posts CHANGES_REQUESTED during it would still read as passing.
# #606: the discriminator is `${CODEX_REGRACE}` — the pre-wait line ends
# `chatgpt-codex-connector=$(bash "$ACK_SCRIPT" ...)` and can never satisfy a pattern
# that requires that token. Kody is re-derived from ack-ledger on the two lines directly
# above (#1167: an assigned read with a `|| KODY_REGRACE=malformed` fallback, then its
# normalization), pinned by adjacency below, so it is never carried forward as a literal and a
# mid-wait CHANGES_REQUESTED cannot still read as passing. The ACK_SCRIPT argument is an EXACT
# shell field token, not a prefix (`kody-ai-shadow` is rejected), and a prefixed field name
# (`x-kody-ai=`) cannot satisfy the ledger pattern. The `^[[:space:]]*` start
# anchor requires an EXECUTABLE assignment — a commented-out `# FRESH_ACKS=...`
# line cannot match — and the closing `"$` anchors the complete assignment to the
# end of the line (CodeRabbit + litmus + cubic, PR #609).
# shellcheck disable=SC2016  # POSTWAIT_LEDGER is a single-quoted grep -E regex; the literal backslashes are the point
POSTWAIT_LEDGER='^[[:space:]]*FRESH_ACKS="kody-ai=\$\{KODY_REGRACE\},chatgpt-codex-connector=\$\{CODEX_REGRACE\}"$'
# shellcheck disable=SC2016  # single-quoted grep -E regexes
POSTWAIT_KODY_READ='^[[:space:]]*KODY_REGRACE=\$\(bash "\$ACK_SCRIPT" kody-ai 2>/dev/null\) \|\| KODY_REGRACE=malformed$'
# shellcheck disable=SC2016
POSTWAIT_KODY_NORM='^[[:space:]]*\[\[ \$KODY_REGRACE == none \|\| \$KODY_REGRACE == stale \|\| \$KODY_REGRACE == skipped-unlicensed \|\| -n \$HEAD_SHA && \$KODY_REGRACE == "\$HEAD_SHA" \]\] \|\| KODY_REGRACE=malformed$'
# shellcheck disable=SC2310  # hasre returns status by design; the harness counts failures instead of exiting
if hasre "$POSTWAIT_LEDGER"; then
  ok "full ledger (kody-ai + Codex) recomputed after the wait (post-wait line)"
else
  fail "post-wait ledger not fully recomputed — stale bot acks could authorize merge"
fi
# The pattern must match EXACTLY ONE line. Zero = the post-wait recomputation was
# deleted (guard vacuous — the #606 bug); two+ = the pre-wait line also satisfies it
# (guard ambiguous again). Both are fail.
POSTWAIT_LEDGER_COUNT=$(grep -cE "$POSTWAIT_LEDGER" "$SKILL" || true)
if [[ "$POSTWAIT_LEDGER_COUNT" -eq 1 ]]; then
  ok "post-wait ledger pattern matches exactly one line"
else
  fail "post-wait ledger pattern matches $POSTWAIT_LEDGER_COUNT lines — expected exactly 1 (pre-wait line must not satisfy it)"
fi
# #1167: the Kody read and its normalization are the two lines directly above the post-wait ledger.
_pm=$(grep -nE "$POSTWAIT_LEDGER" "$SKILL" | head -1 | cut -d: -f1 || true)
_pr=$(grep -nE "$POSTWAIT_KODY_READ" "$SKILL" | cut -d: -f1 || true)
_pn=$(grep -nE "$POSTWAIT_KODY_NORM" "$SKILL" | cut -d: -f1 || true)
if [[ -n "$_pm" && "$_pr" == "$((_pm - 2))" && "$_pn" == "$((_pm - 1))" ]]; then
  ok "post-wait Kody read and normalization sit directly above the post-wait ledger (#1167)"
else
  fail "post-wait Kody read/normalization not adjacent to the ledger: ledger=[$_pm] read=[$_pr] norm=[$_pn]"
fi
# Positional tie (Codex + cubic + CodeRabbit, PR #609): the discriminator
# `${CODEX_REGRACE}` could be carried by ANOTHER assignment — e.g. the pre-wait
# line mutated to end with it while the post-wait recomputation is deleted — and
# content alone cannot distinguish that compound regression. The matching line must
# therefore sit at its exact place in the post-wait shell flow:
#   anchor comment < normalization `esac` < match < HEAD-MOVED GUARD < STALE_BOTS
#   consumer < closing fence
# That ordering pins the refresh AFTER the Codex-verdict normalization (malformed
# output folded in un-normalized would bypass the literal-`stale` filter) and
# BEFORE the HEAD-moved invalidation (a refresh after it would overwrite the
# all-stale invalidation). No OTHER `FRESH_ACKS=` assignment may intervene between
# the refresh and its consumer — except the documented HEAD-moved all-stale
# invalidation — or STALE_BOTS would consume a partial ledger.
POSTWAIT_ANCHOR_LINE=$(grep -n '# Recompute the ENTIRE ledger on the post-wait sources' "$SKILL" | head -1 | cut -d: -f1 || true)
POSTWAIT_CASE_LINE=$(awk -v a="$POSTWAIT_ANCHOR_LINE" 'NR > a && /^[[:space:]]*case "\$CODEX_REGRACE" in/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_NORM_ESAC_LINE=$(awk -v c="$POSTWAIT_CASE_LINE" '
  NR < c { next }
  NR == c { depth = 1; next }
  /^[[:space:]]*case / { depth++ }
  /^[[:space:]]*esac([[:space:]]|;|$)/ { depth--; if (depth == 0) { print NR; exit } }' "$SKILL" || true)
POSTWAIT_GRACE_IF_LINE=$(grep -n "^[[:space:]]*if \[ \"\${CODEX_GRACE}\" -gt 0 \]" "$SKILL" | head -1 | cut -d: -f1 || true)
POSTWAIT_GRACE_IF_FI_LINE=$(awk -v h="$POSTWAIT_GRACE_IF_LINE" '
  NR < h { next }
  NR == h { depth = 1; next }
  /^[[:space:]]*if / { depth++ }
  /^[[:space:]]*fi([[:space:]]|;|$)/ { depth--; if (depth == 0) { print NR; exit } }' "$SKILL" || true)
POSTWAIT_HEAD_GUARD_LINE=$(awk -v a="$POSTWAIT_ANCHOR_LINE" 'NR > a && /^[[:space:]]*# HEAD-MOVED GUARD/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_CONSUMER_LINE=$(awk -v a="$POSTWAIT_ANCHOR_LINE" 'NR > a && /^[[:space:]]*STALE_BOTS=\$\(set -o pipefail; echo "\$FRESH_ACKS"/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_FENCE_CLOSE=$(awk -v a="$POSTWAIT_ANCHOR_LINE" 'NR > a && /^```$/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_MATCH_LINE=$(grep -nE "$POSTWAIT_LEDGER" "$SKILL" | head -1 | cut -d: -f1 || true)
POSTWAIT_HEAD_IF_LINE=$(awk -v a="$POSTWAIT_ANCHOR_LINE" 'NR > a && /^[[:space:]]*if \[ -z "\$CODEX_HEAD_NOW" \] \|\| \[ "\$CODEX_HEAD_NOW" != "\$HEAD_FULL_SHA" \]; then$/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_INVALIDATION_LINE=$(awk -v a="$POSTWAIT_ANCHOR_LINE" 'NR > a && /^[[:space:]]*FRESH_ACKS="kody-ai=stale,chatgpt-codex-connector=stale"$/ { print NR; exit }' "$SKILL" || true)
# The HEAD-divergence conditional's MATCHING `fi` (depth-aware: the first `fi`
# that returns the block to depth 0, not the first lexical `fi`), plus the
# nesting depth of the invalidation inside that block (must be 1 — directly in
# the divergence branch, not wrapped in an inner `if false`).
POSTWAIT_HEAD_IF_FI_LINE=$(awk -v h="$POSTWAIT_HEAD_IF_LINE" '
  NR < h { next }
  NR == h { depth = 1; next }
  /^[[:space:]]*if / { depth++ }
  /^[[:space:]]*fi([[:space:]]|;|$)/ { depth--; if (depth == 0) { print NR; exit } }' "$SKILL" || true)
# The invalidation must sit in the divergence conditional's `then` branch at the
# branch's own nesting level: an `else`/`elif` at depth 1, a nested case arm, a
# false loop, or a subshell `(` before it moves the invalidation off the
# moved-HEAD path or discards it (litmus, PR #609).
POSTWAIT_HEAD_IF_ELSE_BEFORE_INV=$(awk -v h="$POSTWAIT_HEAD_IF_LINE" -v i="$POSTWAIT_INVALIDATION_LINE" '
  NR < h { next }
  NR == h { depth = 1; next }
  NR == i { exit }
  depth == 1 && (/(^|[;])[[:space:]]*else([[:space:]]|$)/ || /(^|[;])[[:space:]]*elif([[:space:]]|$)/) { print NR; exit }
  /(^|[;])[[:space:]]*(if|case|while|for|until)[[:space:]]/ { depth++ }
  /(^|[;])[[:space:]]*(fi|esac|done)([[:space:]]|;|$)/ { depth-- }
  /^[[:space:]]*\(/ { depth++ }
  /^[[:space:]]*\)/ { depth-- }
  /^[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*\(\)[[:space:]]*\{/ { depth++ }
  /^[[:space:]]*\}/ { depth-- }' "$SKILL" || true)
POSTWAIT_HEAD_IF_DEPTH_AT_INV=$(awk -v h="$POSTWAIT_HEAD_IF_LINE" -v i="$POSTWAIT_INVALIDATION_LINE" '
  NR < h { next }
  NR == h { depth = 1; next }
  NR == i { print depth; exit }
  /(^|[;])[[:space:]]*(if|case|while|for|until)[[:space:]]/ { depth++ }
  /(^|[;])[[:space:]]*(fi|esac|done)([[:space:]]|;|$)/ { depth-- }
  /^[[:space:]]*\(/ { depth++ }
  /^[[:space:]]*\)/ { depth-- }
  /^[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*\(\)[[:space:]]*\{/ { depth++ }
  /^[[:space:]]*\}/ { depth-- }' "$SKILL" || true)
# Assignment-scope guard (litmus, PR #609): a subshell `( ... )` DISCARDS the
# assignment — the refresh or the invalidation wrapped in one updates nothing.
# Adjacent bare-paren lines around either line (or a `(` before the refresh)
# mean the assignment is trapped in a subshell and must fail the guard.
POSTWAIT_MATCH_PREV=$(awk -v m="$POSTWAIT_MATCH_LINE" 'NR == m-1 && (/^[[:space:]]*\(/ || /\\$/ || /<<[[:space:]]*'"'"'?[A-Za-z_]+'"'"'?/) { print NR; exit }' "$SKILL" || true)
POSTWAIT_MATCH_NEXT=$(awk -v m="$POSTWAIT_MATCH_LINE" 'NR == m+1 && /^[[:space:]]*\)/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_INV_PREV=$(awk -v i="$POSTWAIT_INVALIDATION_LINE" 'NR == i-1 && /^[[:space:]]*\(/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_INV_NEXT=$(awk -v i="$POSTWAIT_INVALIDATION_LINE" 'NR == i+1 && /^[[:space:]]*\)/ { print NR; exit }' "$SKILL" || true)
POSTWAIT_HEAD_LOOKUP_LINE=$(grep -n "^[[:space:]]*CODEX_HEAD_NOW=\$(gh pr view \"\$PR\" --json headRefOid --jq '.headRefOid' 2>/dev/null) || CODEX_HEAD_NOW=\"\"$" "$SKILL" | head -1 | cut -d: -f1 || true)
# shellcheck disable=SC2016  # OPENER_CLASS is an awk ERE fragment interpolated into the scans below
OPENER_CLASS='(^|[;])[[:space:]]*(if|case|while|for|until)[[:space:]]|(^|[;[:space:]])[[:space:]]*(else|elif)([[:space:]]|;|$)|^[[:space:]]*\(|^[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*\(\)[[:space:]]*\{|(^|[[:space:]]|;|&&)[[:space:]]*\{|\\$|<<[[:space:]]*'"'"'?[A-Za-z_]+'"'"'?'
# The normalization chain must sit at the block's own nesting level: a block opener
# between the anchor comment and the case would bury the whole recompute in a
# never-executed branch (litmus, PR #609).
BETWEEN_ANCHOR_AND_CASE_PROG='/^[[:space:]]*#/ { next }
NR <= ANCHOR_LINE || NR >= CASE_LINE { next }
term != "" && $0 ~ ("^[[:space:]]*" term "[[:space:]]*$") { term = ""; next }
term != "" { next }
/<<[[:space:]]*'"'"'?[A-Za-z_]+'"'"'?/ { term = $0; sub(/^.*<<[[:space:]]*'"'"'?/, "", term); sub(/'"'"'.*$/, "", term); next }
$0 ~ /'"$OPENER_CLASS"'/ { print NR; exit }
END { if (term != "") print "unterminated-heredoc" }'
POSTWAIT_BETWEEN_ANCHOR_AND_CASE=$(awk -v ANCHOR_LINE="$POSTWAIT_ANCHOR_LINE" -v CASE_LINE="$POSTWAIT_CASE_LINE" "$BETWEEN_ANCHOR_AND_CASE_PROG" "$SKILL" || true)
# Same-level proof for the head of the chain: between the wait-loop's closing
# `done` and the anchor comment nothing may OPEN a block — an opener there (e.g.
# `if false; then` before the anchor) would bury the whole recompute in a
# never-executed branch (litmus, PR #609). Depth tracking across the whole file is
# unreliable (single-line `case ... esac` and mid-line-closing subshells), so the
# bound is the last `done` BEFORE the anchor rather than an absolute depth.
# Nesting proof for the head of the chain (Codex, PR #609): the anchor must sit at
# nesting depth 1 inside the grace block — a wrapper (`while false; do`, `if false;
# then`) around the poll+refresh pushes it deeper. Same-line `if ... fi` and the
# mid-line-closing `( ... ) || true` subshell are handled so the count is exact.
POSTWAIT_PRE_GRACE_FN=$(awk -v g="$POSTWAIT_GRACE_IF_LINE" '
  NR < g && /^```/ { lastfence = NR; cand = ""; next }
  NR < g && /^[[:space:]]*(function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\{|function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{|[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{)/ { cand = NR }
  END { if (lastfence == "") print "no-fence"; else if (cand != "" && cand > lastfence) print cand }' "$SKILL" || true)
POSTWAIT_PRE_GRACE_OP=$(awk -v g="$POSTWAIT_GRACE_IF_LINE" '
  NR < g && /^[[:space:]]*(#|$)/ { next }
  NR < g { last = $0; lastnr = NR; next }
  NR == g && last ~ /(&&|\|\|)[[:space:]]*(#.*)?$/ { print lastnr; exit }
' "$SKILL" || true)
POSTWAIT_DEPTH_AT_ANCHOR=$(awk -v g="$POSTWAIT_GRACE_IF_LINE" -v a="$POSTWAIT_ANCHOR_LINE" '
  NR < g || NR >= a { next }
  /gh api graphql/ { in_gql = 1; next }
  in_gql && /\x27 -f owner=/ { in_gql = 0; next }
  in_gql { next }
  /(^|[;])[[:space:]]*(if|case|while|for|until)[[:space:]]/ { depth++ }
  /(^|[;])[[:space:]]*(fi|esac|done)([[:space:]]|;|$)/ { depth-- }
  /^[[:space:]]*\(/ { depth++ }
  /\)[[:space:]]*\|\| true/ { depth-- }
  /^[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*\(\)[[:space:]]*\{/ { depth++ }
  /(^|[[:space:]]|;|&&)[[:space:]]*\{/ { depth++ }
  /^[[:space:]]*\}/ { depth-- }
  END { print depth }' "$SKILL" || true)
# No block opener may sit between the refresh and the divergence conditional — a
# dead conditional there would let a differently formatted lookup seed
# CODEX_HEAD_NOW early (litmus, PR #609).
BETWEEN_MATCH_AND_HEADIF_PROG='/^[[:space:]]*#/ { next }
NR <= MATCH_LINE || NR >= HEAD_IF_LINE { next }
term != "" && $0 ~ ("^[[:space:]]*" term "[[:space:]]*$") { term = ""; next }
term != "" { next }
/<<[[:space:]]*'"'"'?[A-Za-z_]+'"'"'?/ { term = $0; sub(/^.*<<[[:space:]]*'"'"'?/, "", term); sub(/'"'"'.*$/, "", term); next }
$0 ~ /'"$OPENER_CLASS"'/ { print NR; exit }
END { if (term != "") print "unterminated-heredoc" }'
POSTWAIT_BETWEEN_MATCH_AND_HEADIF=$(awk -v MATCH_LINE="$POSTWAIT_MATCH_LINE" -v HEAD_IF_LINE="$POSTWAIT_HEAD_IF_LINE" "$BETWEEN_MATCH_AND_HEADIF_PROG" "$SKILL" || true)
# A `: || \` line-continuation immediately before the lookup joins it to a never-
# executed no-op, making the post-wait lookup unreachable while a differently
# formatted pre-wait lookup seeds the value (litmus, PR #609).
POSTWAIT_LOOKUP_PREV=$(awk -v l="$POSTWAIT_HEAD_LOOKUP_LINE" 'NR == l-1 && (/^[[:space:]]*: \|\|/ || /\\$/ || /<<'"'"'[A-Za-z_]+'"'"'/) { print NR; exit }' "$SKILL" || true)
# A heredoc opened before the lookup and terminated after it turns the matched
# assignment into inert heredoc body text; a heredoc opened AND closed before the
# lookup must leave no state behind (coderabbitai, PR #609).
POSTWAIT_LOOKUP_HEREDOC=$(awk -v l="$POSTWAIT_HEAD_LOOKUP_LINE" '
  NR < l && term == "" && /<<[[:space:]]*'"'"'?[A-Za-z_]+'"'"'?/ { term = $0; sub(/^.*<<[[:space:]]*'"'"'?/, "", term); sub(/'"'"'.*$/, "", term); next }
  NR < l && term != "" && $0 ~ ("^[[:space:]]*" term "[[:space:]]*$") { term = ""; next }
  NR == l && term != "" { print l; exit }
  NR > l && term != "" && $0 !~ ("^[[:space:]]*" term "[[:space:]]*$") { print NR; exit }
  NR > l && term != "" && $0 ~ ("^[[:space:]]*" term "[[:space:]]*$") { term = "" }
  END { if (term != "") print "unterminated" }' "$SKILL" || true)
# `unset FRESH_ACKS` between the refresh and its consumer empties the ledger
# STALE_BOTS derives (litmus, PR #609).
POSTWAIT_INTERVENING=$(awk -v a="$POSTWAIT_MATCH_LINE" -v c="$POSTWAIT_CONSUMER_LINE" -v i="$POSTWAIT_INVALIDATION_LINE" '
  NR > a && NR < c && (/FRESH_ACKS(=|\+=)/ || /(^|[;[:space:]])unset([[:space:]]+-v)?[[:space:]]+FRESH_ACKS/) && NR != i { print NR; exit }' "$SKILL" || true)
# The refresh must follow the normalization directly at the SAME nesting level: a
# block opener (if/case/while/for/until) or subshell `(` between the esac and the
# refresh would put the recompute inside an arm or subshell that other paths skip
# or discard (litmus, PR #609).
BETWEEN_NORM_AND_MATCH_PROG='/^[[:space:]]*#/ { next }
NR <= NORM_ESAC_LINE || NR >= MATCH_LINE { next }
term != "" && $0 ~ ("^[[:space:]]*" term "[[:space:]]*$") { term = ""; next }
term != "" { next }
/<<[[:space:]]*'"'"'?[A-Za-z_]+'"'"'?/ { term = $0; sub(/^.*<<[[:space:]]*'"'"'?/, "", term); sub(/'"'"'.*$/, "", term); next }
$0 ~ /'"$OPENER_CLASS"'/ { print NR; exit }
END { if (term != "") print "unterminated-heredoc" }'
POSTWAIT_BETWEEN_NORM_AND_MATCH=$(awk -v NORM_ESAC_LINE="$POSTWAIT_NORM_ESAC_LINE" -v MATCH_LINE="$POSTWAIT_MATCH_LINE" "$BETWEEN_NORM_AND_MATCH_PROG" "$SKILL" || true)
# The HEAD-moved all-stale invalidation is MANDATORY (the fail-closed response to a
# moved head), sits at nesting depth 1 of the HEAD-divergence conditional (directly
# in the branch — not wrapped in an inner `if false`), and precedes the consumer —
# otherwise STALE_BOTS consumes acks without invalidating them after a HEAD change.
# Diagnosability (#623): accumulate each failed condition with its own message so a
# missing scan result ("anchor comment not found") is not reported as an ordering
# violation. Behaviour-identical to the prior mega-if.
POSTWAIT_WHY=()
req_n() { [[ -n "$1" ]] || POSTWAIT_WHY+=("$2"); }
req_z() { [[ -z "$1" ]] || POSTWAIT_WHY+=("$2"); }
# Ordering helpers only fire when both sides are present — a missing scan is
# already named by req_n; do not also emit a misleading precede/follow message.
req_lt() {
  if [[ -n "$1" && -n "$2" ]]; then
    [[ "$1" -lt "$2" ]] || POSTWAIT_WHY+=("$3")
  fi
}
req_gt() {
  if [[ -n "$1" && -n "$2" ]]; then
    [[ "$1" -gt "$2" ]] || POSTWAIT_WHY+=("$3")
  fi
}
req_eq() {
  if [[ -n "$1" ]]; then
    [[ "$1" == "$2" ]] || POSTWAIT_WHY+=("$3")
  fi
}

req_n "$POSTWAIT_MATCH_LINE" "post-wait ledger match line not found"
req_n "$POSTWAIT_ANCHOR_LINE" "anchor comment not found — was it reworded?"
req_n "$POSTWAIT_CASE_LINE" "CODEX_REGRACE normalization case not found after the anchor"
req_n "$POSTWAIT_NORM_ESAC_LINE" "normalization esac not found after the case"
req_n "$POSTWAIT_GRACE_IF_LINE" "CODEX_GRACE if not found"
req_n "$POSTWAIT_GRACE_IF_FI_LINE" "CODEX_GRACE matching fi not found"
req_n "$POSTWAIT_HEAD_GUARD_LINE" "HEAD-MOVED GUARD comment not found after the anchor"
req_n "$POSTWAIT_HEAD_IF_LINE" "HEAD-divergence if not found after the anchor"
req_n "$POSTWAIT_HEAD_IF_FI_LINE" "HEAD-divergence matching fi not found"
req_n "$POSTWAIT_HEAD_LOOKUP_LINE" "CODEX_HEAD_NOW lookup not found"
req_n "$POSTWAIT_CONSUMER_LINE" "STALE_BOTS consumer not found after the anchor"
req_n "$POSTWAIT_FENCE_CLOSE" "closing fence not found after the anchor"
req_n "$POSTWAIT_INVALIDATION_LINE" "HEAD-moved all-stale invalidation line not found"
req_n "$POSTWAIT_HEAD_IF_DEPTH_AT_INV" "could not compute nesting depth at invalidation"
req_n "$POSTWAIT_DEPTH_AT_ANCHOR" "could not compute nesting depth at anchor"

# Scans below the anchor use `NR > $POSTWAIT_ANCHOR_LINE`. An empty anchor makes
# those awks return junk, which would look like ordering failures. Only evaluate
# positional/structure checks when every prerequisite scan found its line.
if [[ ${#POSTWAIT_WHY[@]} -eq 0 ]]; then
  req_z "$POSTWAIT_BETWEEN_ANCHOR_AND_CASE" "block opener between anchor and case (line ${POSTWAIT_BETWEEN_ANCHOR_AND_CASE:-?})"
  req_lt "$POSTWAIT_ANCHOR_LINE" "$POSTWAIT_CASE_LINE" "anchor must precede normalization case"
  req_lt "$POSTWAIT_CASE_LINE" "$POSTWAIT_NORM_ESAC_LINE" "case must precede its esac"
  req_gt "$POSTWAIT_MATCH_LINE" "$POSTWAIT_NORM_ESAC_LINE" "ledger refresh must follow normalization esac"
  req_lt "$POSTWAIT_MATCH_LINE" "$POSTWAIT_HEAD_GUARD_LINE" "ledger refresh must precede HEAD-MOVED GUARD"
  req_lt "$POSTWAIT_MATCH_LINE" "$POSTWAIT_HEAD_LOOKUP_LINE" "ledger refresh must precede CODEX_HEAD_NOW lookup"
  req_lt "$POSTWAIT_MATCH_LINE" "$POSTWAIT_HEAD_IF_LINE" "ledger refresh must precede HEAD-divergence if"
  req_lt "$POSTWAIT_HEAD_LOOKUP_LINE" "$POSTWAIT_HEAD_IF_LINE" "CODEX_HEAD_NOW lookup must precede HEAD-divergence if"
  req_lt "$POSTWAIT_HEAD_GUARD_LINE" "$POSTWAIT_CONSUMER_LINE" "HEAD-MOVED GUARD must precede STALE_BOTS consumer"
  req_lt "$POSTWAIT_GRACE_IF_FI_LINE" "$POSTWAIT_CONSUMER_LINE" "CODEX_GRACE fi must precede STALE_BOTS consumer"
  req_lt "$POSTWAIT_MATCH_LINE" "$POSTWAIT_CONSUMER_LINE" "ledger refresh must precede STALE_BOTS consumer"
  req_lt "$POSTWAIT_CONSUMER_LINE" "$POSTWAIT_FENCE_CLOSE" "STALE_BOTS consumer must precede closing fence"

  req_z "$POSTWAIT_HEAD_IF_ELSE_BEFORE_INV" "else/elif before invalidation moves it off the moved-HEAD path (line ${POSTWAIT_HEAD_IF_ELSE_BEFORE_INV:-?})"
  req_lt "$POSTWAIT_MATCH_LINE" "$POSTWAIT_INVALIDATION_LINE" "ledger refresh must precede all-stale invalidation"
  req_lt "$POSTWAIT_HEAD_GUARD_LINE" "$POSTWAIT_INVALIDATION_LINE" "HEAD-MOVED GUARD must precede all-stale invalidation"
  req_lt "$POSTWAIT_HEAD_IF_LINE" "$POSTWAIT_INVALIDATION_LINE" "HEAD-divergence if must precede all-stale invalidation"
  req_lt "$POSTWAIT_INVALIDATION_LINE" "$POSTWAIT_HEAD_IF_FI_LINE" "all-stale invalidation must precede HEAD-divergence fi"
  req_eq "$POSTWAIT_HEAD_IF_DEPTH_AT_INV" "1" "all-stale invalidation nesting depth must be 1 (got ${POSTWAIT_HEAD_IF_DEPTH_AT_INV:-empty})"
  req_lt "$POSTWAIT_INVALIDATION_LINE" "$POSTWAIT_CONSUMER_LINE" "all-stale invalidation must precede STALE_BOTS consumer"

  req_z "$POSTWAIT_PRE_GRACE_FN" "function definition between fence and CODEX_GRACE if (line ${POSTWAIT_PRE_GRACE_FN:-?})"
  req_z "$POSTWAIT_PRE_GRACE_OP" "line-continuation joins into CODEX_GRACE if (line ${POSTWAIT_PRE_GRACE_OP:-?})"
  req_z "$POSTWAIT_INTERVENING" "FRESH_ACKS mutate/unset between refresh and consumer (line ${POSTWAIT_INTERVENING:-?})"
  req_z "$POSTWAIT_BETWEEN_NORM_AND_MATCH" "block opener between normalization esac and refresh (line ${POSTWAIT_BETWEEN_NORM_AND_MATCH:-?})"
  req_eq "$POSTWAIT_DEPTH_AT_ANCHOR" "1" "anchor nesting depth must be 1 inside grace block (got ${POSTWAIT_DEPTH_AT_ANCHOR:-empty})"
  req_z "$POSTWAIT_BETWEEN_MATCH_AND_HEADIF" "block opener between refresh and HEAD-divergence if (line ${POSTWAIT_BETWEEN_MATCH_AND_HEADIF:-?})"
  req_z "$POSTWAIT_MATCH_PREV" "subshell/heredoc before ledger refresh (line ${POSTWAIT_MATCH_PREV:-?})"
  req_z "$POSTWAIT_MATCH_NEXT" "closing paren after ledger refresh (line ${POSTWAIT_MATCH_NEXT:-?})"
  req_z "$POSTWAIT_INV_PREV" "subshell open before all-stale invalidation (line ${POSTWAIT_INV_PREV:-?})"
  req_z "$POSTWAIT_INV_NEXT" "closing paren after all-stale invalidation (line ${POSTWAIT_INV_NEXT:-?})"
  req_z "$POSTWAIT_LOOKUP_PREV" "unreachable join before CODEX_HEAD_NOW lookup (line ${POSTWAIT_LOOKUP_PREV:-?})"
  req_z "$POSTWAIT_LOOKUP_HEREDOC" "heredoc wraps CODEX_HEAD_NOW lookup (line ${POSTWAIT_LOOKUP_HEREDOC:-?})"
fi

if [[ ${#POSTWAIT_WHY[@]} -eq 0 ]]; then
  ok "post-wait ledger line sits between normalization and HEAD guard, before its STALE_BOTS consumer"
else
  fail "post-wait ledger positional check: ${POSTWAIT_WHY[*]}"
fi
# Deletion proof (issue #606, fixed per cubic + Codex review on PR #609): strip the
# post-wait line by an INDEPENDENT selector — the `${CODEX_REGRACE}` discriminator
# field, which only the post-wait recomputation carries — never by the pattern under
# test (grep -v of the pattern itself would make the re-grep vacuously empty). The
# remaining file still holds the pre-wait line; the pattern must not match it.
POSTWAIT_GONE=$(mktemp)
grep -vE 'chatgpt-codex-connector=\$\{CODEX_REGRACE\}' "$SKILL" > "$POSTWAIT_GONE"
if grep -qE "$POSTWAIT_LEDGER" "$POSTWAIT_GONE"; then
  fail "post-wait ledger pattern still satisfied with the recomputation deleted — guard cannot fire (#606)"
else
  ok "post-wait ledger guard fires when the recomputation is deleted (#606)"
fi
rm -f "$POSTWAIT_GONE"
# Exact-field-token proof (CodeRabbit, PR #609): a bot arg that only PREFIXES a
# registered login must not satisfy the ledger. Mutate the post-wait line's
# `kody-ai` arg to `kody-ai-shadow`; the boundary class must reject it.
BOT_SHADOW=$(mktemp)
sed 's/kody-ai 2>\/dev\/null/kody-ai-shadow 2>\/dev\/null/' "$SKILL" > "$BOT_SHADOW"
if grep -qE "$POSTWAIT_KODY_READ" "$BOT_SHADOW"; then
  fail "post-wait ledger pattern accepts a shadowed bot arg (kody-ai-shadow) — ACK_SCRIPT args must be exact field tokens"
else
  ok "post-wait ledger pattern rejects shadowed bot args (exact field tokens)"
fi
rm -f "$BOT_SHADOW"
# Exact field-NAME boundaries (CodeRabbit + Codex, PR #609): a field whose name is
# only a PREFIX of a registered login (`x-kody-ai=`) must not satisfy the
# ledger — the field boundary is part of the pattern. Mutation: prefix the
# kody-ai field name on the post-wait line.
PREFIX_FIELD=$(mktemp)
sed 's/FRESH_ACKS="kody-ai=\${KODY_REGRACE}/FRESH_ACKS="x-kody-ai=\${KODY_REGRACE}/' "$SKILL" > "$PREFIX_FIELD"
grep -q 'FRESH_ACKS="x-kody-ai=' "$PREFIX_FIELD" || fail "prefix mutation did not apply (the post-wait ledger changed shape)"
if grep -qE "$POSTWAIT_LEDGER" "$PREFIX_FIELD"; then
  fail "post-wait ledger pattern accepts a prefixed field name (x-kody-ai=) — ledger fields must be exact"
else
  ok "post-wait ledger pattern rejects prefixed field names (exact field boundaries)"
fi
rm -f "$PREFIX_FIELD"
if grep -q 's/chatgpt-codex-connector=none/chatgpt-codex-connector=' "$SKILL"; then
  fail "Codex-only sed re-fold still present — the other 3 bots stay stale"
else
  ok "Codex-only sed re-fold removed"
fi
# HEAD must be re-verified after the wait: acks are classified against the PRE-wait
# HEAD_SHA while `gh pr merge` targets the live PR, so a push during the window
# would carry old acks onto a new head.
# The Codex verdict normalization must be fail-CLOSED. A `?*` arm matches every
# non-empty string and would accept arbitrary ack-ledger output.
if grep -qE 'none \| stale \| \?\*' "$SKILL"; then
  fail "verdict normalization has a ?* arm — fail-OPEN, accepts any non-empty value"
else
  ok "verdict normalization has no fail-open ?* arm"
fi
# A length check here would be a severe bug: ack-ledger emits the SHORT sha
# (SKILL.md: `git rev-parse HEAD | cut -c1-8`), so requiring 40 chars would stale
# every valid ack and block every merge where Codex engaged.
if grep -qE '\$\{#CODEX_REGRACE\}" -eq 40' "$SKILL"; then
  fail "verdict normalization length-checks for 40 chars — ack-ledger emits an 8-char sha"
else
  ok "verdict normalization does not length-check the sha"
fi
# ack-ledger's contract is exactly none | stale | the CURRENT HEAD_SHA, so the
# guard must test equality with HEAD_SHA -- not "looks like hex", which admits
# stray values like `f` or an unrelated SHA as successful acks.
has 'none | stale | "$HEAD_SHA") : ;;' \
  && ok "verdict matched against the ack-ledger contract (none|stale|HEAD_SHA)" \
  || fail "verdict not matched against \$HEAD_SHA — a stray value could read as an ack"
_norm() {  # mirrors the SKILL normalization; $2 = current HEAD_SHA
  local v="$1" HEAD_SHA="$2"
  case "$v" in
    none | stale | "$HEAD_SHA") : ;;
    *) v=stale ;;
  esac
  echo "$v"
}
[ "$(_norm none abc12345)" = "none" ] && [ "$(_norm stale abc12345)" = "stale" ] \
  && [ "$(_norm abc12345 abc12345)" = "abc12345" ] \
  && ok "normalization preserves valid verdicts (none/stale/current HEAD_SHA)" \
  || fail "normalization corrupted a valid verdict"
[ "$(_norm '' abc12345)" = "stale" ] && [ "$(_norm 'ERROR: boom' abc12345)" = "stale" ] \
  && [ "$(_norm deadbeef abc12345)" = "stale" ] && [ "$(_norm f abc12345)" = "stale" ] \
  && ok "normalization blocks empty / error / stray-hex / other-SHA (fail-CLOSED)" \
  || fail "normalization let a malformed verdict through"
has 'CODEX_HEAD_NOW=$(gh pr view "$PR" --json headRefOid' \
  && ok "HEAD re-verified after the wait" || fail "no post-wait HEAD re-verify — merge could target an unreviewed head"
has '[ -z "$CODEX_HEAD_NOW" ] || [ "$CODEX_HEAD_NOW" != "$HEAD_FULL_SHA" ]' \
  && ok "HEAD guard fails CLOSED on divergence AND on lookup failure" \
  || fail "HEAD guard not fail-closed"
# Tier-D carry-forward must survive the in-loop refresh that replaces ALL_CHECK_RUNS.
hasre '\[ -f "\$AUGMENT_SCRIPT" \] && \. "\$AUGMENT_SCRIPT"' \
  && ok "Tier-D augmentation re-applied after the refresh" \
  || fail "augment-equiv-acks not re-sourced — Tier-D acks lost on force-push"
# ...but ONCE, after the loop — the in-loop verdict is Codex-only (no Tier D), so
# per-interval re-sourcing would add a repo view + GraphQL call to all 16 rounds.
AUG_AFTER_DONE=$(awk '
  /^  done$/                              { done_seen = 1 }
  /\[ -f "\$AUGMENT_SCRIPT" \] && \. /    { print (done_seen ? "AFTER" : "BEFORE") }' "$SKILL" \
  | tail -1)
[ "$AUG_AFTER_DONE" = "AFTER" ] \
  && ok "augmentation re-sourced outside the loop (not per interval)" \
  || fail "augmentation re-sourced INSIDE the poll loop — dozens of wasted API calls"
# A fetch glitch must not be mistaken for engagement.
has '[ "$CODEX_REGRACE" != "none" ] && [ "$FETCH_OK" = "1" ] && break' \
  && ok "poll exits only on a verdict from a COMPLETE snapshot" \
  || fail "loop can exit on a transient fetch failure read as engagement"
has 'FETCH_OK=1' \
  && ok "FETCH_OK reset per poll (one bad round does not poison the rest)" \
  || fail "FETCH_OK not reset per iteration — sticky failure condemns every later poll"
# Leading zeros: `0480` passes an all-digits test but $(( )) reads it as octal.
has 'CODEX_GRACE=$((10#$CODEX_GRACE))' && has 'CODEX_POLL=$((10#$CODEX_POLL))' \
  && ok "both knobs canonicalized with 10# (no octal abort)" \
  || fail "missing 10# canonicalization — PR_GRIND_CODEX_GRACE_SECS=0480 aborts the shell"
# Prove the octal trap is real and the guard defuses it, both outcomes.
_octal_raw() { local v="$1"; case "$v" in ''|*[!0-9]*) v=480 ;; esac; echo $(( 100 + v )); }
_octal_fix() { local v="$1"; case "$v" in ''|*[!0-9]*) v=480 ;; esac; v=$((10#$v)); echo $(( 100 + v )); }
# Run in an explicit SUBSHELL: a fatal arithmetic error would otherwise be able to
# take down this test shell before the remaining checks run, depending on bash
# version. The subshell absorbs it and we judge on its exit status.
if ( _octal_raw 0480 ) >/dev/null 2>&1; then
  fail "expected bare arithmetic to reject 0480 as octal — trap assumption wrong"
else
  ok "unguarded arithmetic DOES abort on 0480 (the trap is real)"
fi
[ "$(_octal_fix 0480 2>/dev/null)" = "580" ] \
  && ok "10# canonicalization accepts 0480 as decimal 480" || fail "10# guard did not defuse 0480"
# Interval > deadline would overshoot on the very first sleep.
has '[ "$CODEX_POLL" -gt "$CODEX_WAIT" ] && CODEX_POLL="$CODEX_WAIT"' \
  && ok "poll interval clamped to the deadline" || fail "poll interval not clamped"
has 'if [ "$_CODEX_REM" -lt "$CODEX_POLL" ]; then sleep "$_CODEX_REM"; else sleep "$CODEX_POLL"; fi' \
  && ok "each sleep clamped to remaining time (no overrun)" || fail "sleep not clamped to remaining"
if grep -qE '^[[:space:]]*sleep "\$CODEX_GRACE"[[:space:]]*$' "$SKILL"; then
  fail "blind 'sleep \$CODEX_GRACE' still present — the #420 regression"
else
  ok "no blind full-grace sleep remains"
fi

# Behavioral check of the loop CONTROL FLOW — both outcomes, per "prove the guard
# fires". CEILING: this is a replica of the loop skeleton, not the SKILL prose
# itself (markdown prose is not sourceable); the greps above pin the real block to
# this shape. It proves the deadline math terminates and the early-exit works.
_loop() {  # $1=wait $2=poll $3=iterations-until-engagement (0 = never)
  local CODEX_WAIT="$1" CODEX_POLL="$2" want="$3" n=0 CODEX_REGRACE=none
  local CODEX_DEADLINE _CODEX_REM
  [ "$CODEX_POLL" -gt "$CODEX_WAIT" ] && CODEX_POLL="$CODEX_WAIT"
  CODEX_DEADLINE=$(( $(date +%s) + CODEX_WAIT ))
  while :; do
    _CODEX_REM=$(( CODEX_DEADLINE - $(date +%s) ))
    [ "$_CODEX_REM" -le 0 ] && break
    if [ "$_CODEX_REM" -lt "$CODEX_POLL" ]; then sleep "$_CODEX_REM"; else sleep "$CODEX_POLL"; fi
    n=$((n + 1))
    [ "$want" -gt 0 ] && [ "$n" -ge "$want" ] && CODEX_REGRACE=engaged
    [ "$CODEX_REGRACE" != "none" ] && break
  done
  echo "$CODEX_REGRACE:$n"
}
# PASS outcome: engages on poll 2 → breaks early, well inside the deadline.
[ "$(_loop 10 1 2)" = "engaged:2" ] \
  && ok "loop exits early on engagement" || fail "loop did not early-exit on engagement"
# FAIL outcome: never engages → terminates at the deadline rather than spinning.
_R=$(_loop 2 1 0)
case "$_R" in none:*) ok "loop terminates at deadline when Codex never engages" ;;
              *) fail "loop did not terminate at deadline (got $_R)" ;; esac
# Interval LARGER than the deadline must still respect the deadline, not the
# interval — the PR_GRIND_CODEX_POLL_SECS=3600 / deadline=480 case from review.
_T0=$(date +%s); _R=$(_loop 2 3600 0); _T1=$(date +%s)
[ $(( _T1 - _T0 )) -le 4 ] \
  && ok "poll > deadline still bounded by the deadline (took $(( _T1 - _T0 ))s)" \
  || fail "poll > deadline overshot: took $(( _T1 - _T0 ))s for a 2s deadline"

# (j) deadline last-good fallback must restore the PAYLOADS + FETCH_OK, not just
# the Codex verdict. The five non-Codex reviewers are recomputed after the poll
# loop from those same six variables; restoring the verdict alone leaves them on
# the incomplete snapshot and fails every one closed to `stale`, blocking a merge
# for the transient reason the fallback exists to absorb.
has 'CODEX_LG_OK=0' && ok "last-good payload snapshot flag initialized" \
  || fail "CODEX_LG_OK not initialized — payload fallback missing"
for v in CODEX_LG_REACTIONS CODEX_LG_REVIEWS CODEX_LG_COMMENTS CODEX_LG_CHECK_RUNS CODEX_LG_STATUSES CODEX_LG_THREADS; do
  has "$v=" && ok "payload snapshot var $v present" || fail "missing payload snapshot var $v"
done
has '[ "$FETCH_OK" != "1" ] && [ "$CODEX_LG_OK" = "1" ]' \
  && ok "deadline restore gated on a COMPLETE snapshot having been seen" \
  || fail "deadline restore not gated on CODEX_LG_OK — could restore garbage or fail open"
# The restore must clear FETCH_OK, else the post-loop recompute still fails closed.
# Bound the search to the restore block itself (stop at its closing `fi`).
# Unbounded, this matched the per-iteration `FETCH_OK=1` reset further down the
# loop and passed even when the restore had none — a vacuous assertion.
if awk '/\[ "\$FETCH_OK" != "1" \] && \[ "\$CODEX_LG_OK" = "1" \]/ { r=1; next }
        r && /^ *fi *$/ { r=0 }
        r && /^ *FETCH_OK=1 *$/ { found=1 }
        END { exit !found }' "$SKILL"; then
  ok "deadline restore resets FETCH_OK=1"
else
  fail "deadline restore does not reset FETCH_OK — other reviewers still fail closed"
fi

# ---------------------------------------------------------------------------
# ADR 0058 (Kodus, Tier K) wiring anchors.
# ---------------------------------------------------------------------------
GRINDER="$SCRIPT_DIR/agents/pr-grinder.md"

# (k1) Every reviewThreads fetch that feeds ALL_THREADS is stamped: the nearest
# preceding non-comment line assigns THREADS_FETCHED_AT. Enumerated, not listed,
# so a new fetch site without the stamp fails here.
K1_SITES=0; K1_BAD=""
while IFS= read -r _f; do
  _bad=$(awk '
    /^[[:space:]]*(ALL_THREADS|_tmp)=\$\(gh api graphql/ {
      n++
      if (prev !~ /^[[:space:]]*THREADS_FETCHED_AT=/) printf "%s:%d ", FILENAME, NR
    }
    !/^[[:space:]]*#/ { prev = $0 }
    END { printf "|%d", n }' "$_f")
  K1_SITES=$((K1_SITES + ${_bad##*|}))
  K1_BAD="$K1_BAD${_bad%|*}"
done < <(grep -rlE '(ALL_THREADS|_tmp)=\$\(gh api graphql' "$SCRIPT_DIR/scripts" "$SCRIPT_DIR/agents" "$SCRIPT_DIR/skills")
if [[ "$K1_SITES" -ge 3 && -z "$K1_BAD" ]]; then
  ok "every ALL_THREADS fetch ($K1_SITES sites) is stamped with THREADS_FETCHED_AT just before it"
else
  fail "ALL_THREADS fetch without a THREADS_FETCHED_AT stamp right before it (sites=$K1_SITES; bad: ${K1_BAD:-none})"
fi
# (k1c) ADR 0064: every ALL_THREADS fetch selects the PR number and the GraphQL
# author the unlicensed-Cursor waiver reads. A block runs from the fetch line to
# the first line closing the command substitution (`2>/dev/null)`), so a site
# whose query lacks the selection — or a fifth site — fails here.
K1C_BLOCKS=0; K1C_BAD=""
while IFS= read -r _f; do
  _out=$(awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*(ALL_THREADS|_tmp)=\$\(gh api graphql/ { on = 1; has = 0; start = NR; n++ }
    on && index($0, "number author{__typename login resourcePath}") { has = 1 }
    on && /2>\/dev\/null\)/ { if (!has) printf "%s:%d ", FILENAME, start; on = 0 }
    END { printf "|%d", n }' "$_f")
  K1C_BLOCKS=$((K1C_BLOCKS + ${_out##*|}))
  K1C_BAD="$K1C_BAD${_out%|*}"
done < <(grep -rlE '(ALL_THREADS|_tmp)=\$\(gh api graphql' "$SCRIPT_DIR/scripts" "$SCRIPT_DIR/agents" "$SCRIPT_DIR/skills")
# D11: the inline fragment pushed completion's first fence past marker_check's budget.
K1C_FRAG=$(grep -rlF 'on Bot{databaseId}' "$SCRIPT_DIR/scripts" "$SCRIPT_DIR/agents" "$SCRIPT_DIR/skills" || true)
[[ -z "$K1C_FRAG" ]] || K1C_BAD="$K1C_BAD fragment-in:$(printf '%s' "$K1C_FRAG" | tr '\n' ' ')"
if [[ "$K1C_BLOCKS" -eq 3 && -z "$K1C_BAD" ]]; then
  ok "every ALL_THREADS fetch (3 blocks) selects pullRequest number+author for the ADR 0064 waiver"
else
  fail "ALL_THREADS fetch missing 'number author{__typename login resourcePath}', a leftover Bot fragment, or unexpected block count (blocks=$K1C_BLOCKS; bad: ${K1C_BAD:-none})"
fi
# (k1d) ADR 0064: the waiver needs HEAD_FULL_SHA, so every `export FETCH_OK
# ALL_THREADS ...` statement (continuation-folded; three are indented) names it.
K1D_BAD=""
for _spec in "scripts/completion-ack-requery.sh:1" \
             "scripts/fetch-pr-state.sh:1" "scripts/dispatcher-commit-block.sh:2"; do
  _file="${_spec%:*}"; _want="${_spec##*:}"
  _stmts=$(awk '/\\$/ { sub(/\\$/, ""); printf "%s", $0; next } { print }' "$SCRIPT_DIR/$_file" \
    | grep -E '^[[:space:]]*export FETCH_OK ALL_THREADS' || true)
  _n=$(printf '%s' "$_stmts" | grep -c . || true)
  _with=$(printf '%s\n' "$_stmts" | grep -cwE 'HEAD_FULL_SHA' || true)
  [[ "$_n" -eq "$_want" && "$_with" -eq "$_want" ]] || K1D_BAD="$K1D_BAD $_file($_with/$_n of $_want)"
done
if [[ -z "$K1D_BAD" ]]; then
  ok "every ledger export statement carries HEAD_FULL_SHA (ADR 0064)"
else
  fail "ledger export statement without HEAD_FULL_SHA or unexpected count:$K1D_BAD"
fi
# (k1e) #1242: the worker fetches the ack sources through scripts/fetch-pr-state.sh
# (the dispatcher's post-push fetch), never an inline copy that could drift from it.
# It runs under bash (a quoted heredoc), never the Bash tool's shell, which can be
# zsh, where the helper would resolve its own directory to the checkout under review.
# The source line must start the line (a commented-out copy does not count).
# shellcheck disable=SC2016  # ${CLAUDE_PLUGIN_ROOT} is the literal text searched for
if awk '/^bash -s <<\047STEP_6_5\047$/ { inb = 1; seen = 0; head = 0; repo = 0; reject = 0; early = 0; after = 0; next }
           inb && /^STEP_6_5$/ { inb = 0; if (seen && early && head && after && repo && reject) found = 1; next }
           inb && /^[[:space:]]*#/ { next }
           inb && index($0, "\"${HEAD_FULL_SHA:-}\" != \"$_reviewed_head\"") { head = 1 }
           inb && $0 == "  FETCH_OK=0; export FETCH_OK" { reject = 1 }
           inb && !seen && index($0, "_reviewed_head=$(git rev-parse HEAD)") == 1 { early = 1 }
           inb && index($0, "\"$(git rev-parse HEAD)\" != \"$_reviewed_head\"") { after = 1 }
           inb && index($0, "\"$_got\" != \"$_want\"") { repo = 1 }
           inb && index($0, ". \"${CLAUDE_PLUGIN_ROOT}/scripts/fetch-pr-state.sh\" <PR_NUMBER>") == 1 { seen = 1 }
           END { exit !found }' "$GRINDER" \
   && ! grep -qE '^[[:space:]]*(ALL_THREADS|ALL_REVIEWS|ALL_COMMENTS|ALL_CHECK_RUNS|ALL_STATUSES|ALL_REACTIONS)=\$\(gh ' "$GRINDER"; then
  ok "pr-grinder Step 6.5 sources fetch-pr-state.sh and keeps no inline ack fetch"
else
  fail "pr-grinder Step 6.5 must source fetch-pr-state.sh and keep no inline ack fetch"
fi
# (k1b) busdriver#1059: Tier K reads Kody's unposted-findings comment from
# ALL_COMMENTS and trusts it as of THREADS_FETCHED_AT, so every comments fetch
# must come after a stamp, with a fresh stamp between two comments fetches.
K1B_SITES=0; K1B_BAD=""
while IFS= read -r _f; do
  _bad=$(awk '
    /^[[:space:]]*THREADS_FETCHED_AT=\$\(/ { armed = 1 }
    /^[[:space:]]*(ALL_COMMENTS|_tmp)=\$\(gh pr view .*--json comments/ {
      n++
      if (!armed) printf "%s:%d ", FILENAME, NR
      armed = 0
    }
    END { printf "|%d", n }' "$_f")
  K1B_SITES=$((K1B_SITES + ${_bad##*|}))
  K1B_BAD="$K1B_BAD${_bad%|*}"
done < <(grep -rlE '(ALL_COMMENTS|_tmp)=\$\(gh pr view .*--json comments' "$SCRIPT_DIR/scripts" "$SCRIPT_DIR/agents" "$SCRIPT_DIR/skills")
if [[ "$K1B_SITES" -ge 3 && -z "$K1B_BAD" ]]; then
  ok "every ALL_COMMENTS fetch ($K1B_SITES sites) follows a THREADS_FETCHED_AT stamp"
else
  fail "ALL_COMMENTS fetch not preceded by a fresh THREADS_FETCHED_AT stamp (sites=$K1B_SITES; bad: ${K1B_BAD:-none})"
fi
# (k2) Codex-grace snapshot save/restore carries the stamp with the threads.
K2_BAD=$(grep -nE 'CODEX_LG_THREADS="\$ALL_THREADS"|ALL_THREADS="\$CODEX_LG_THREADS"' "$SKILL_COMPLETION" | grep -v 'THREADS_FETCHED_AT' || true)
K2_N=$(grep -cE 'CODEX_LG_THREADS="\$ALL_THREADS"|ALL_THREADS="\$CODEX_LG_THREADS"' "$SKILL_COMPLETION" || true)
if [[ "$K2_N" -ge 3 && -z "$K2_BAD" ]]; then
  ok "every CODEX_LG_THREADS save/restore ($K2_N) carries THREADS_FETCHED_AT"
else
  fail "CODEX_LG_THREADS save/restore without THREADS_FETCHED_AT (n=$K2_N): $K2_BAD"
fi
# (k3) Invariant 1 is judged on the worker's own values (ADR 0058 Decision 3).
# Both line numbers must exist: an empty operand in [[ -lt ]] reads as 0 and would pass vacuously.
K3_CAP=$(grep -nF 'WORKER_REVIEWER_ACKS=$RESULT_REVIEWER_ACKS' "$SKILL_CORE" | head -1 | cut -d: -f1 || true)
K3_ROUTE=$(grep -nF 'Routing:' "$SKILL_CORE" | head -1 | cut -d: -f1 || true)
if has "WORKER_REVIEWER_ACKS contains no \`stale\` entries AND" && has "WORKER_CODEX_ACK is not \`stale\`" \
   && has "WORKER_REVIEWER_ACKS=\$RESULT_REVIEWER_ACKS" && has "WORKER_CODEX_ACK=\$RESULT_CODEX_ACK" \
   && [[ -n "$K3_CAP" && -n "$K3_ROUTE" && "$K3_CAP" -lt "$K3_ROUTE" ]]; then
  ok "Invariant 1 reads WORKER_REVIEWER_ACKS / WORKER_CODEX_ACK, captured before routing (so wait-rounds keep them)"
else
  fail "Invariant 1 does not read the worker's pre-refresh acks (ADR 0058 Decision 3)"
fi
# (k4) Merge-only recovery is `@kody review --force` in the max-wait BAIL and in
# the [update-merge] option.
K4_COPIES=$(grep -c '`@kody review --force` on the PR (a plain' "$SKILL_COMPLETION" || true)
if grep -qF 'kody-ai stale: if HEAD is a merge-only commit,' "$SKILL_CORE" \
   && grep -qF 'comment `@kody review --force`; if an outdated Kody thread is still open,' "$SKILL_CORE" \
   && [[ "$K4_COPIES" -eq 1 ]] \
   && ! grep -qF 'makes the stranded' "$SKILL_COMPLETION"; then
  ok "max-wait BAIL and the [update-merge] option carry @kody review --force"
else
  fail "@kody review --force wiring incomplete (update-merge copies=$K4_COPIES) or the stranded-bot text is back"
fi
# ADR 0075 (#1559): a branch that is behind its base is updated before Shipping routing, and the old
# head's results and base do not carry over to the next round.
BC_GREEN=$(grep -nF '**Verify checks are green' "$SKILL_COMPLETION_DOC" | head -1 | cut -d: -f1 || true)
BC_STEP=$(grep -nF '**Branch currency (ADR 0075;' "$SKILL_COMPLETION_DOC" | head -1 | cut -d: -f1 || true)
BC_ROUTE=$(grep -nF '**Shipping routing (REQUIRED' "$SKILL_COMPLETION_DOC" | head -1 | cut -d: -f1 || true)
BC_MISSING=""
if [[ -n "$BC_GREEN" && -n "$BC_STEP" && -n "$BC_ROUTE" && "$BC_GREEN" -lt "$BC_STEP" && "$BC_STEP" -lt "$BC_ROUTE" ]]; then
  BC_TEXT=$(sed -n "${BC_STEP},${BC_ROUTE}p" "$SKILL_COMPLETION_DOC")
  # shellcheck disable=SC2016  # literal backticks being searched for
  for _w in '/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/scripts/pr-grind-update-branch.sh" <PR_NUMBER> "<owner>/<repo>" "<WORKTREE_DIR>" "<full 40-char HEAD_FULL_SHA from the classification block>"' \
            "'<PR_BASE_BRANCH>'" \
            'skipped only with `--no-merge`' 'run NOTHING below this step' \
            '`BASE_SHA` = the printed `base`' '`wait_round` = 0'; do
    grep -qF -- "$_w" <<<"$BC_TEXT" || BC_MISSING="$BC_MISSING [$_w]"
  done
else
  BC_MISSING=" order: checks=$BC_GREEN step=$BC_STEP routing=$BC_ROUTE"
fi
for _w in '**Before the auto-admin merge, run the branch-currency step again**' 'Grind again at most once per' 'on exit 3, BAIL `env`' 'When the line says `is not open`, the PR was merged or closed meanwhile: say so and suggest no re-run' \
          "keep this step's category and its message or quoted line" 'In either worktree mode, they re-run' \
          'the branch is behind its base and GitHub may refuse the merge'; do
  grep -qF -- "$_w" "$SKILL_COMPLETION_DOC" || BC_MISSING="$BC_MISSING [$_w]"
done
[[ -z "$BC_MISSING" ]] && ok "the branch-currency step runs between the check gate and Shipping routing, and resets the round state" \
  || fail "branch-currency step (ADR 0075):$BC_MISSING"
# #1167: every Completion fence that runs `gh pr merge` must not look like a repo/host override to
# the pre-merge gate (gitcmd_detect.gh_pr_repo_override), or the gate blocks the merge it guards.
_ovr=$(python3 -I - "$SCRIPT_DIR/hooks/gate-scripts/lib" "$SKILL_COMPLETION_DOC" <<'PY'
import re, sys
sys.path.insert(0, sys.argv[1])
from gitcmd_detect import gh_pr_repo_override
src = open(sys.argv[2]).read()
bad = [str(i) for i, f in enumerate(re.findall(r"^```bash\n(.*?)^```$", src, re.S | re.M))
       if "gh pr merge" in f and gh_pr_repo_override(re.sub(r"<[A-Za-z0-9][^<>]*>", "42", f), "merge")]
print(" ".join(bad) if bad else "none")
PY
)
[ "$_ovr" = none ] && ok "Completion's merge fences do not read as a repo override to the pre-merge gate" \
  || fail "Completion merge fences read as a repo override (fence index: $_ovr)"
# (k5) STALE_BOTS blocks kody-ai=none (ADR 0058 Decision 7) — run the real awk.
# Since #1167 the verdict runs under pipefail and its failure exits 1: the program ends at
# `') || {`, and the awk blocks a ledger with no kody-ai field at all.
K5_PROG=$(awk '/^STALE_BOTS=\$\(set -o pipefail; echo "\$FRESH_ACKS"/ {on=1; next} on && /^'"'"'\) \|\| \{/ {exit} on {print}' "$SKILL_COMPLETION")
k5_run() { printf '%s' "$1" | tr ',' '\n' | awk -F= -v head="${2-abc12345}" "$K5_PROG"; }
if [[ -n "$K5_PROG" ]] \
   && [[ "$(k5_run 'kody-ai=none,chatgpt-codex-connector=abc12345')" == "kody-ai" ]] \
   && [[ "$(k5_run 'kody-ai=stale,chatgpt-codex-connector=stale')" == $'kody-ai\nchatgpt-codex-connector' ]] \
   && [[ -z "$(k5_run 'kody-ai=abc12345,chatgpt-codex-connector=none')" ]]; then
  ok "STALE_BOTS blocks kody-ai=none and stale, passes a Codex none"
else
  fail "STALE_BOTS awk does not block kody-ai=none (prog found: ${K5_PROG:+yes})"
fi
# (k5a) ADR 0064: kody-ai is an exact allow-list — the current HEAD or the
# waiver token, nothing else (two fields, string compares only).
K5A_BAD=""
_cn=',chatgpt-codex-connector=none'
for _row in "kody-ai=skipped-unlicensed$_cn|abc12345|" "kody-ai=abc12345$_cn|abc12345|" \
            "kody-ai=deadbeef$_cn|abc12345|kody-ai" "kody-ai=garbage$_cn|abc12345|kody-ai" \
            "kody-ai=$_cn|abc12345|kody-ai" "kody-ai=skipped-unlicensed=x$_cn|abc12345|kody-ai" \
            "kody-ai=012345678$_cn|12345678|kody-ai" "kody-ai=none$_cn|abc12345|kody-ai" \
            "kody-ai=stale$_cn|abc12345|kody-ai" "kody-ai=abc12345$_cn||kody-ai" \
            "kody-ai=SKIPPED-UNLICENSED$_cn|abc12345|kody-ai" \
            'kody-ai=abc12345|abc12345|chatgpt-codex-connector' \
            'kody-ai=abc12345,chatgpt-codex-connector=deadbeef|abc12345|chatgpt-codex-connector' \
            'kody-ai=abc12345,chatgpt-codex-connector=stale|abc12345|chatgpt-codex-connector' \
            'chatgpt-codex-connector=none|abc12345|kody-ai'; do
  IFS='|' read -r _acks _head _want <<<"$_row"
  [[ "$(k5_run "$_acks" "$_head")" == "$_want" ]] || K5A_BAD="$K5A_BAD [$_row]"
done
# ADR 0077: nothing releases a stale Codex, and the withdrawn argument that did is refused, not ignored.
[[ "$(printf 'kody-ai=abc12345\nchatgpt-codex-connector=stale\n' | awk -F= -v downgraded=chatgpt-codex-connector -v head=abc12345 "$K5_PROG")" == chatgpt-codex-connector ]] \
  || K5A_BAD="$K5A_BAD [a stale Codex named as released passed]"
_rc=0; _err=$(bash "$ACK_REQUERY" 1 o r /nonexistent chatgpt-codex-connector 2>&1) || _rc=$?
[[ "$_rc" -eq 2 && "$_err" == usage:* ]] || K5A_BAD="$K5A_BAD [fifth argument: rc=$_rc $_err]"
_rc=0; _left=$(git -C "$SCRIPT_DIR" grep -lE 'DOWNGRADED_BOTS|advisory-(stale-)?downgrade' -- scripts skills agents commands hooks 2>&1) || _rc=$?
[[ "$_rc" -eq 1 ]] || K5A_BAD="$K5A_BAD [the withdrawn release is still named, or the search failed: rc=$_rc $_left]"   # 1 = no match
grep -q '^echo "ACK_VERDICT=clean"$' "$ACK_REQUERY" || K5A_BAD="$K5A_BAD [no ACK_VERDICT=clean line]"
# The clean-marker writer reads this exact phrase as the stale-ack verdict (#1167): keep them in step.
grep -qF '❌ BLOCKED: AI reviewer(s) with stale ack at merge time' "$ACK_REQUERY" && grep -qF '❌ BLOCKED: AI reviewer(s) with stale ack at merge time' "$SCRIPT_DIR/scripts/pr-grind-clean-marker.sh" \
  || K5A_BAD="$K5A_BAD [stale-ack phrase differs between the re-query and the writer]"
# (k5b) #1167: a verdict stage that cannot run fails CLOSED (exit 1), never an empty stale list.
K5B_BLOCK=$(awk '/^STALE_BOTS=\$\(set -o pipefail; echo "\$FRESH_ACKS"/ {on=1} on {print} on && /^'"'"'\) \|\| \{/ {exit}' "$ACK_REQUERY")
K5B_BIN=$(mktemp -d); printf '#!/bin/sh\nexit 1\n' >"$K5B_BIN/tr"; chmod +x "$K5B_BIN/tr"
_rc=0; _err=$(FRESH_ACKS='kody-ai=abc12345' PATH="$K5B_BIN:$PATH" bash -c "HEAD_SHA=abc12345; $K5B_BLOCK"$'\n''echo reached' 2>&1) || _rc=$?
[[ -n "$K5B_BLOCK" && "$_rc" -eq 1 && "$_err" == *"cannot classify the acks"* && "$_err" != *reached* ]] \
  || K5A_BAD="$K5A_BAD [failing verdict stage: rc=$_rc]"
_out=$(FRESH_ACKS='kody-ai=abc12345,chatgpt-codex-connector=none' bash -c "HEAD_SHA=abc12345; $K5B_BLOCK"$'\n''echo "reached:$STALE_BOTS"' 2>&1)
[[ "$_out" == "reached:" ]] || K5A_BAD="$K5A_BAD [working verdict stage: $_out]"
rm -rf "$K5B_BIN"
if [[ -n "$K5_PROG" && -z "$K5A_BAD" ]]; then
  ok "STALE_BOTS allow-lists kody-ai to HEAD or skipped-unlicensed exactly (ADR 0064)"
else
  fail "STALE_BOTS kody-ai allow-list wrong for:${K5A_BAD:- (prog missing)}"
fi
# (k5c) ADR 0064 (2026-11-14 amendment): the waiver is recorded by
# scripts/kody-waiver.py, run as its own step, and the completion text around it
# is wired. The step must pass the helper guard as written; the in-fence audit
# block it replaced could not (marker_check blocked it), and is gone.
mc_verdict() { # <command> -> marker_check's ACTION|TARGET line
  python3 -I -c 'import json,sys;print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1" \
    | python3 -I -B "$SCRIPT_DIR/hooks/gate-scripts/lib/marker_check.py" 2>/dev/null | head -1
}
K5C_BAD=""
K5C_CMD=$(awk '/^\*\*ADR 0064 waiver step/ {on=1} on && /^```bash$/ {getline; print; exit}' "$SKILL_COMPLETION")
[[ "$K5C_CMD" == *'scripts/kody-waiver.py'* ]] || K5C_BAD="$K5C_BAD [step command not found]"
K5C_CMD=${K5C_CMD//<WORKTREE_DIR>//tmp/pr-grind-462}
K5C_CMD=${K5C_CMD//<owner>\/<repo>/Dive-And-Dev/chrisyau.me}
K5C_CMD=${K5C_CMD//<PR_NUMBER>/462}
K5C_CMD=${K5C_CMD//<full 40-char HEAD_FULL_SHA from the classification block>/3fe501d075a49d7aa6cdd463783e986024c0dcc6}
[[ "$K5C_CMD" != *'<'* ]] || K5C_BAD="$K5C_BAD [unfilled placeholder: $K5C_CMD]"
_v=$(mc_verdict "$K5C_CMD"); [[ "$_v" == "OK|"* ]] || K5C_BAD="$K5C_BAD [waiver step verdict: $_v]"
_v=$(mc_verdict 'python3 "${CLAUDE_PLUGIN_ROOT}/hooks/gate-scripts/lib/audit_append.py"')
[[ "$_v" == 'BLOCK_MARKER_SCRIPT|audit_append.py' ]] || K5C_BAD="$K5C_BAD [direct audit_append control: $_v]"
# The first fence, as the dispatcher pastes it: since #1078 it is one script call, and the
# helper guard must let it run (inline, its case patterns were refused).
K5C_FENCE=$(awk '/^```bash$/ {on=1; buf=""; next} on && /^```$/ {if (buf ~ /completion-ack-requery\.sh/) {printf "%s", buf; exit} on=0; next} on {buf = buf $0 "\n"}' "$SKILL_COMPLETION_DOC")
[[ -n "$K5C_FENCE" ]] || K5C_BAD="$K5C_BAD [first fence not found]"
_v=$(mc_verdict "$K5C_FENCE"); [[ "$_v" == "OK|" ]] || K5C_BAD="$K5C_BAD [first fence verdict: ${_v:-none}]"
# ...and the ADR 0064 line the waiver step keys on still comes from that script.
grep -qF 'ADR 0064: kody-ai skipped for licensing' "$ACK_REQUERY" || K5C_BAD="$K5C_BAD [ADR 0064 line missing from the re-query script]"
# No bash fence in completion names the hook-internal writer.
_n=$(awk '/^```bash$/ {on=1; next} /^```$/ {on=0} on && /audit_append/ {n++} END {print n+0}' "$SKILL_COMPLETION")
[[ "$_n" -eq 0 ]] || K5C_BAD="$K5C_BAD [audit_append in $_n fence line(s)]"
# Order: first fence's ADR 0064 line < waiver step < "Verify checks are green".
_l1=$(grep -nF 'ADR 0064: kody-ai skipped for licensing' "$SKILL_COMPLETION" | head -1 | cut -d: -f1)
_l2=$(grep -nF '**ADR 0064 waiver step' "$SKILL_COMPLETION" | head -1 | cut -d: -f1)
_l3=$(grep -nF '**Verify checks are green' "$SKILL_COMPLETION" | head -1 | cut -d: -f1)
[[ -n "$_l1" && -n "$_l2" && -n "$_l3" && "$_l1" -lt "$_l2" && "$_l2" -lt "$_l3" ]] || K5C_BAD="$K5C_BAD [step order $_l1/$_l2/$_l3]"
# Both failure branches run the Shipping block before their BAIL.
grep -qE '^- \*\*exit 10\*\* \(`not-docs-only` or `incomplete`\): run the Shipping block below.*RESULT_BAIL_CATEGORY=policy' "$SKILL_COMPLETION" \
  || K5C_BAD="$K5C_BAD [exit-10 branch]"
grep -qE '^- \*\*anything else\*\* \(exit 1 `error: <reason>`.*run the same Shipping block, then BAIL with `RESULT_BAIL_CATEGORY=env`' "$SKILL_COMPLETION" \
  || K5C_BAD="$K5C_BAD [error branch]"
# Every clean-marker write sits inside a fence that checked the waiver first.
_bad=$(awk '
  /^```bash$/ {on=1; armed=0; next} /^```$/ {on=0; next}
  on && index($0, "[ \"$KODY_WAIVER_REQUIRED\" = 0 ] || [ \"$WAIVER_GRANTED\" = 1 ]") {armed=1; pre++}
  on && /scripts\/pr-grind-clean-marker\.sh"/ {w++; if (!armed) printf "%d ", NR}
  on && (/> *"[^"]*pr-grind-clean\.local"/ || /^ *cp .*pr-grind-clean\.local/) {typed++; printf "typed:%d ", NR}
  END {printf "|%d|%d", pre, w}' "$SKILL_COMPLETION")
# Since #1167 the marker is written only by the writer: the marker block, and the --no-merge
# block's second root. A typed write would be forge-guarded, so none may remain.
[[ "$_bad" == "|2|2" ]] || K5C_BAD="$K5C_BAD [marker writes without the waiver precondition: $_bad]"
if [[ -z "$K5C_BAD" ]]; then
  ok "ADR 0064 waiver step passes the helper guard; first fence scannable; markers gated on waived; both failures run Shipping"
else
  fail "ADR 0064 completion wiring:$K5C_BAD"
fi
# (k5d) #1167: the ADR 0064 line comes from the verdict's own tokenization (tr then awk -F=), so a
# value the verdict reads as skipped-unlicensed always asks for the waiver. The old case over
# ",$FRESH_ACKS," missed a value followed by a newline.
K5D_SRC=$(awk '/^KODY_SKIP=/ {on=1} on {print} on && /^fi$/ {exit}' "$ACK_REQUERY")
K5D_ON=$(FRESH_ACKS=$'kody-ai=skipped-unlicensed\nx' bash -c "$K5D_SRC" 2>&1)
K5D_OFF=$(FRESH_ACKS='kody-ai=abc,chatgpt-codex-connector=skipped-unlicensed' bash -c "$K5D_SRC" 2>&1)
if [ -n "$K5D_SRC" ] && [ "$K5D_ON" = "ADR 0064: kody-ai skipped for licensing; run the waiver step before any clean marker." ] && [ -z "$K5D_OFF" ]; then
  ok "the ADR 0064 line is derived from the verdict's tokenization (#1167)"
else
  fail "ADR 0064 line tokenization: src=[$K5D_SRC] on=[$K5D_ON] off=[$K5D_OFF]"
fi
# (k5f) #1167: a record with no bot=value split blocks. A ledger that prints a value and
# then fails leaves `|| echo stale` on its own line, which the verdict used to skip.
K5F_SRC=$(awk '/^STALE_BOTS=/ {on=1} on {print} on && /^'"'"'\) \|\| \{/ {exit}' "$ACK_REQUERY")
K5F_BAD=""
_k5f() { FRESH_ACKS=$1 HEAD_SHA=abcd1234 bash -c "$K5F_SRC"$'\n''printf %s "$STALE_BOTS"' 2>&1; }
[ -n "$(_k5f $'kody-ai=abcd1234\nstale,chatgpt-codex-connector=none')" ] || K5F_BAD="$K5F_BAD [a bare stale line passed]"
[ -n "$(_k5f $'kody-ai=abcd1234\ndetail=partial,chatgpt-codex-connector=none')" ] || K5F_BAD="$K5F_BAD [a stray bot=value line passed]"
[ -n "$(_k5f $'kody-ai=abcd1234\nchatgpt-codex-connector=partial,chatgpt-codex-connector=none')" ] || K5F_BAD="$K5F_BAD [a second record for one bot passed]"
[ -z "$(_k5f 'kody-ai=abcd1234,chatgpt-codex-connector=none')" ] || K5F_BAD="$K5F_BAD [a clean ledger blocked]"
if [ -n "$K5F_SRC" ] && [ -z "$K5F_BAD" ]; then
  ok "the verdict blocks a record with no bot=value split (#1167)"
else
  fail "verdict record shape: src=[$K5F_SRC]$K5F_BAD"
fi
# (k5e) #1167: the first Codex read keeps the grace path's contract (none, stale or this HEAD).
K5E_SRC=$(awk '/^case "\$CODEX_ACK" in$/ {on=1} on {print} on && /^esac$/ {exit}' "$ACK_REQUERY")
K5E_BAD=""
for _p in 'none:none' 'stale:stale' 'abcd1234:abcd1234' ':malformed' 'deadbeef:malformed' 'abcd1234:tier:malformed'; do
  _in=${_p%:*}; _want=${_p##*:}
  _got=$(CODEX_ACK=$_in HEAD_SHA=abcd1234 bash -c "$K5E_SRC"$'\n''printf %s "$CODEX_ACK"')
  [ "$_got" = "$_want" ] || K5E_BAD="$K5E_BAD [$_in -> $_got, want $_want]"
done
_u=$(grep -n '^unset ACK_EMIT_TIER$' "$ACK_REQUERY" | head -1 | cut -d: -f1)
_a=$(grep -n 'bash "$ACK_SCRIPT"' "$ACK_REQUERY" | head -1 | cut -d: -f1)
{ [ -n "$_u" ] && [ -n "$_a" ] && [ "$_u" -lt "$_a" ]; } || K5E_BAD="$K5E_BAD [ACK_EMIT_TIER not unset before the first ack-ledger read]"
grep -q '^unset GH_REPO GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY$' "$ACK_REQUERY" \
  || K5E_BAD="$K5E_BAD [the re-query keeps an inherited GH_REPO or GIT_* override]"
grep -qF 'chatgpt-codex-connector 2>/dev/null) || CODEX_ACK=malformed' "$ACK_REQUERY" \
  && grep -qF 'chatgpt-codex-connector 2>/dev/null) || CODEX_REGRACE=malformed' "$ACK_REQUERY" \
  && ! grep -qE 'chatgpt-codex-connector 2>/dev/null.*(echo stale|=stale)' "$ACK_REQUERY" \
  || K5E_BAD="$K5E_BAD [a failed Codex ledger read is not malformed on both reads]"
grep -qxF 'KODY_ACK=$(bash "$ACK_SCRIPT" kody-ai 2>/dev/null) || KODY_ACK=malformed' "$ACK_REQUERY" \
  && [ "$(grep -c 'kody-ai 2>/dev/null' "$ACK_REQUERY")" = 2 ] \
  && ! grep -qE 'kody-ai 2>/dev/null \|\| echo' "$ACK_REQUERY" \
  || K5E_BAD="$K5E_BAD [a failed Kody ledger read is not malformed on both reads]"
grep -q '^export GH_HOST=github.com$' "$ACK_REQUERY" || K5E_BAD="$K5E_BAD [GH_HOST not pinned to github.com]"
# One exit, at the verdict, covers both Codex reads (the positional pins keep the post-wait block intact).
[ "$(grep -c 'completion-ack-requery: the Kody or Codex ack ledger gave no verdict' "$ACK_REQUERY")" = 1 ] \
  && grep -qF "grep -qxE '(kody-ai|chatgpt-codex-connector)=malformed'" "$ACK_REQUERY" \
  || K5E_BAD="$K5E_BAD [a malformed Kody or Codex read does not exit as the script's own failure]"
if [ -n "$K5E_SRC" ] && [ -z "$K5E_BAD" ]; then
  ok "the first Codex read becomes malformed unless it is none, stale or this HEAD (#1167)"
else
  fail "first Codex read normalization: src=[$K5E_SRC]$K5E_BAD"
fi
# (k5g) #1167: the first Kody read is assigned, then normalized: a failed read (whatever it printed)
# or an off-contract value becomes malformed; none, stale, the ADR 0064 token and this HEAD pass.
K5G_SRC=$(grep -A1 -xF 'KODY_ACK=$(bash "$ACK_SCRIPT" kody-ai 2>/dev/null) || KODY_ACK=malformed' "$ACK_REQUERY" || true)
K5G_BAD=""
K5G_FAKE=$(mktemp)
printf '%s\n' '#!/bin/bash' 'printf "%s" "$FAKE_OUT"; exit "$FAKE_RC"' > "$K5G_FAKE"
for _p in 'abcd1234|0|abcd1234' 'none|0|none' 'stale|0|stale' 'skipped-unlicensed|0|skipped-unlicensed' \
          'partial|0|malformed' 'deadbeef|0|malformed' 'stale|1|malformed' 'partial|1|malformed' '|1|malformed' '|0|malformed'; do
  IFS='|' read -r _o _c _w <<< "$_p"
  _got=$(FAKE_OUT=$_o FAKE_RC=$_c ACK_SCRIPT=$K5G_FAKE HEAD_SHA=abcd1234 bash -c "$K5G_SRC"$'\n''printf %s "$KODY_ACK"')
  [ "$_got" = "$_w" ] || K5G_BAD="$K5G_BAD [$_o/rc$_c -> $_got, want $_w]"
done
rm -f "$K5G_FAKE"
if [ -n "$K5G_SRC" ] && [ -z "$K5G_BAD" ]; then
  ok "a failed or off-contract Kody read becomes malformed (#1167)"
else
  fail "first Kody read normalization: src=[$K5G_SRC]$K5G_BAD"
fi
# (k5h) #1167: a malformed read exits as the script's own failure even after a failed post-wait head
# lookup has rewritten FRESH_ACKS as all stale (a moved head too: a broken ledger takes precedence),
# and a later successful Kody read supersedes the first.
K5H_SRC=$(awk '/^STALE_BOTS=/ {on=1} on {print} on && /ack ledger gave no verdict/ {getline; print; getline; print; exit}' "$ACK_REQUERY")
K5H_BAD=""
_k5h() { env "$@" HEAD_SHA=abcd1234 HEAD_FULL_SHA=abcd1234abcd1234abcd1234abcd1234abcd1234 bash -c "$K5H_SRC"$'\n''echo reached' 2>&1; echo "rc=$?"; }
_K5H_EXIT=$'completion-ack-requery: the Kody or Codex ack ledger gave no verdict\nrc=1'
[ "$(_k5h FRESH_ACKS=kody-ai=stale,chatgpt-codex-connector=stale KODY_ACK=abcd1234 KODY_REGRACE=malformed CODEX_REGRACE=none)" = "$_K5H_EXIT" ] \
  || K5H_BAD="$K5H_BAD [post-wait Kody failure after a failed head lookup]"
[ "$(_k5h FRESH_ACKS=kody-ai=stale,chatgpt-codex-connector=stale KODY_ACK=abcd1234 CODEX_ACK=none CODEX_REGRACE=malformed)" = "$_K5H_EXIT" ] \
  || K5H_BAD="$K5H_BAD [post-wait Codex failure after a failed head lookup]"
[ "$(_k5h FRESH_ACKS=kody-ai=abcd1234,chatgpt-codex-connector=none KODY_ACK=malformed KODY_REGRACE=abcd1234 CODEX_REGRACE=none)" = $'reached\nrc=0' ] \
  || K5H_BAD="$K5H_BAD [a successful post-wait Kody read did not supersede the first]"
[ "$(_k5h FRESH_ACKS=kody-ai=stale,chatgpt-codex-connector=stale KODY_ACK=abcd1234 KODY_REGRACE=malformed CODEX_REGRACE=none CODEX_HEAD_NOW=ffffffffffffffffffffffffffffffffffffffff)" = "$_K5H_EXIT" ] \
  || K5H_BAD="$K5H_BAD [a moved head hid a malformed read]"
if [ -n "$K5H_SRC" ] && [ -z "$K5H_BAD" ]; then
  ok "a malformed read exits as the re-query's own failure, a moved head included (#1167)"
else
  fail "malformed exit on the reads' own values: src=[$K5H_SRC]$K5H_BAD"
fi
# (k5i) #1167: a post-wait head lookup that failed exits as the script's own failure, on the line
# right after the lookup, before the head guard reports a move; a readable head falls through.
K5I_SRC=$(grep -A2 -F "CODEX_HEAD_NOW=\$(gh pr view" "$ACK_REQUERY" | tail -1 || true)
K5I_BAD=""
_k5i() { env CODEX_HEAD_NOW="$1" bash -c "$K5I_SRC"$'\n''echo reached' 2>&1; echo "rc=$?"; }
[ "$(_k5i '')" = $'completion-ack-requery: cannot read the PR head after the Codex grace\nrc=1' ] || K5I_BAD="$K5I_BAD [an empty lookup passed]"
[ "$(_k5i 'not json')" = $'completion-ack-requery: cannot read the PR head after the Codex grace\nrc=1' ] || K5I_BAD="$K5I_BAD [a garbled lookup passed]"
[ "$(_k5i ffffffffffffffffffffffffffffffffffffffff)" = $'reached\nrc=0' ] || K5I_BAD="$K5I_BAD [a readable head stopped]"
if [[ $K5I_SRC == *'CODEX_HEAD_NOW =~'* ]] && [ -z "$K5I_BAD" ]; then
  ok "a failed post-wait head lookup exits as the re-query's own failure (#1167)"
else
  fail "post-wait head lookup failure: src=[$K5I_SRC]$K5I_BAD"
fi
# (k5j) #1209: the lookup's exit status counts. A gh that prints a head and then fails is not a
# lookup, so the head reads empty and the line after it exits as the script's own failure.
K5J_SRC=$(grep -F "CODEX_HEAD_NOW=\$(gh pr view" "$ACK_REQUERY" | head -1 || true)
_k5j() { env GH_RC="$1" bash -c 'gh() { echo ffffffffffffffffffffffffffffffffffffffff; return "$GH_RC"; }; PR=1; '"$K5J_SRC"'; printf "%s" "$CODEX_HEAD_NOW"'; }
if [ -n "$K5J_SRC" ] && [ "$(_k5j 1)" = "" ] && [ "$(_k5j 0)" = "ffffffffffffffffffffffffffffffffffffffff" ]; then
  ok "a post-wait head lookup whose gh fails reads as no head, even when gh printed one (#1209)"
else
  fail "post-wait head lookup ignores gh's exit status: src=[$K5J_SRC] failed=[$(_k5j 1)]"
fi
# (#1209) <original-worktree-path> is a placeholder completion.md substitutes; SKILL.md START must
# define it, and the definition must match where scripts/resolve-pr-worktree.sh puts the worktree.
if grep -qF '<original-worktree-path>' "$SCRIPT_DIR/skills/pr-grind/references/completion.md" \
   && grep -qF 'ORIGINAL_WORKTREE_PATH  = the absolute repo root of the checkout Step 0 runs' "$SCRIPT_DIR/skills/pr-grind/SKILL.md" \
   && grep -qF 'created an ephemeral worktree, `cd "<original-worktree-path>"` and' "$SCRIPT_DIR/skills/pr-grind/SKILL.md" \
   && grep -qF 'WORKTREE_DIR="$(dirname "$REPO_ROOT")/pr-grind-${PR_NUMBER}"' "$SCRIPT_DIR/scripts/resolve-pr-worktree.sh"; then
  ok "<original-worktree-path> is defined in SKILL.md START, beside which Step 0 creates pr-grind-<N> (#1209)"
else
  fail "<original-worktree-path> used by completion.md but not defined in SKILL.md START, or the resolver moved the worktree"
fi
# (k6) Worker Source 3 /reviews fetch (Step 2) paginates — anchored on its comment.
if awk '/^# Source 3: Review-level comments/ {on=1} on && /gh api/ { found = ($0 ~ /--paginate/); exit } END { exit !found }' "$GRINDER"; then
  ok "worker Step 2 Source 3 /reviews fetch uses --paginate"
else
  fail "worker Step 2 Source 3 /reviews fetch lacks --paginate (Kody posts one review per finding)"
fi

# (k7) Worker Source 2 keeps unresolved OUTDATED kody-ai threads and projects the
# fields that locate them (ADR 0058 Decision 4): thread originalLine, the first
# comment's diffHunk and body. Run the real --jq program on a fixture.
K7_FETCH=$(awk '/^# Source 2: Inline review threads/ {on=1} on && /--jq/ {exit} on {print}' "$GRINDER")
K7_PROG=$(awk '/^# Source 2: Inline review threads/ {on=1} on && /--jq/ {p=1; sub(/.*--jq '"'"'/, "")} p {print} p && /'"'"'$/ {exit}' "$GRINDER" | sed '$ s/'"'"'$//')
K7_IN='{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[
 {"id":"T1","isResolved":false,"isOutdated":true,"path":"a.sh","line":null,"originalLine":7,
  "comments":{"nodes":[{"body":"kody finding","url":"u1","author":{"login":"kody-ai"},"createdAt":"t","diffHunk":"@@ -5,3 +5,3 @@\n ctx"},
                       {"body":"pr-grind reply","url":"u2","author":{"login":"me"},"createdAt":"t","diffHunk":"x"}]}},
 {"id":"T2","isResolved":true,"isOutdated":false,"path":"a.sh","line":3,"originalLine":3,
  "comments":{"nodes":[{"body":"done","url":"u","author":{"login":"kody-ai"},"createdAt":"t","diffHunk":""}]}},
 {"id":"T3","isResolved":false,"isOutdated":true,"path":"a.sh","line":null,"originalLine":2,
  "comments":{"nodes":[{"body":"other","url":"u","author":{"login":"someone"},"createdAt":"t","diffHunk":""}]}}]}}}}}'
K7_OUT=$(printf '%s' "$K7_IN" | jq -c "$K7_PROG" 2>/dev/null || true)
if printf '%s' "$K7_FETCH" | grep -qE '^[[:space:]]+originalLine$' \
   && printf '%s' "$K7_FETCH" | grep -qE 'nodes \{ body url author \{ login \} createdAt diffHunk \}' \
   && [[ "$(printf '%s' "$K7_OUT" | jq -sc '[.[] | [.threadId, .line, .originalLine, .diffHunk, .finding, .body]]')" \
         == '[["T1",null,7,"@@ -5,3 +5,3 @@\n ctx","kody finding","pr-grind reply"]]' ]]; then
  ok "worker Source 2 keeps an outdated Kody thread and projects originalLine, diffHunk, finding and last-comment body"
else
  fail "worker Source 2 selection/projection wrong for outdated Kody threads (got: ${K7_OUT:-<empty>})"
fi
# (k8) Invariant 3 never grants kody-ai the D/E bodyless exemption (ADR 0058 Decision 2).
if grep -qF -e '- if the login is `kody-ai` → BAIL for every tier letter,' "$SKILL_CORE" \
   && grep -qF -e '- if tier is `D` or `E` and the login is not `kody-ai` → PASS.' "$SKILL_CORE"; then
  ok "Invariant 3 excludes kody-ai from the D/E bodyless exemption"
else
  fail "Invariant 3 D/E arm still applies to kody-ai"
fi

echo "Results: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
