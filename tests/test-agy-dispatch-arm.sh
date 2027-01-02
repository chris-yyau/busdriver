#!/usr/bin/env bash
# test-agy-dispatch-arm.sh — the SHARED agy dispatch arm (plain `--cli agy`
# reviewer slots + the `agy-prose` lane), and the `bare` model-id grammar.
#
# No real agy binary is invoked: every behavioural case stubs agy on PATH, and
# every dispatch either refuses before agy or reaches the stub. Offline + CI-safe.
#
# The invariants that matter:
#   (a) plain `--cli agy` (blueprint-review reviewer_1, council.pragmatist) never
#       picks up a lane's model or `--mode plan`; and
#   (b) every agy dispatch scopes to the CWD via `--add-dir "$PWD"` (#686), so an
#       unscoped reviewer cannot cite a remembered foreign tree. Sections 5b/5c
#       assert the real argv both reviewer entry points (dispatch.sh and
#       execute_review) reach agy with.
# Coverage moved here from test-agy-read-lane.sh when the agy-read lane was
# withdrawn (ADR 0052 follow-up); lane-specific cases now drive `agy-prose`.

# Literal grep patterns ($PWD, ${...}) must never expand, and several checks
# deliberately consume a command's output rather than its status.
# shellcheck disable=SC2016,SC2312
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DISPATCH="$REPO_ROOT/skills/dispatch-cli/scripts/dispatch.sh"
RESOLVE="$REPO_ROOT/scripts/lib/resolve-cli.sh"

FAILED=0
pass() { printf 'ok   — %s\n' "$1"; }
fail() { printf 'FAIL — %s\n' "$1"; FAILED=1; }

# agy-prose refuses a group/world-writable $TMPDIR (CI's /tmp is 1777), so every
# lane dispatch below runs with a private mode-700 temp dir OUTSIDE any checkout.
# Anchored at /tmp on purpose: a bare `mktemp -d` inherits the ambient $TMPDIR,
# and one pointing into the checkout would make agy-prose refuse every case.
prose_tmp="$(mktemp -d /tmp/agy-arm-prose.XXXXXX)" || { echo "FAIL — mktemp -d failed for prose_tmp"; exit 1; }
chmod 700 "$prose_tmp"
# The ONE cleanup trap for every fixture in this file (a second `trap ... EXIT`
# would replace it). `${var:-}` keeps it set -u safe for fixtures not yet made.
trap 'rm -rf "${prose_tmp:-}" "${log_home:-}" "${wd_stub:-}" "${pr_stub:-}" "${tmp_home:-}" "${ags_stub:-}" "${ags_cwd:-}" "${er_cwd:-}" "${er_stub:-}" "${er_ng:-}" "${agy_stub_dir:-}" "${agyv_stub:-}" "${agyh_decoy:-}" "${agyh_stub:-}"' EXIT
# dispatch.sh logs every run under $HOME: keep the stub runs out of the operator's log (#1300).
# agy-prose ignores $HOME and still logs to the password-DB home (#1299).
log_home="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for log_home"; exit 1; }
export HOME="$log_home"

# ── 1. agy-read is withdrawn, not silently remapped ─────────────
# A stale caller must get a loud refusal — never a dispatch on plain agy, which
# would run with the reviewer's model and no plan mode.
wd_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for wd_stub"; exit 1; }
printf '#!/bin/sh\nprintf "AGY_WAS_INVOKED\\n"\n' > "$wd_stub/agy"; chmod +x "$wd_stub/agy"
out="$(PATH="$wd_stub:$PATH" "$DISPATCH" --cli agy-read --prompt x 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"Invalid --cli value 'agy-read'"* && "$out" != *"AGY_WAS_INVOKED"* \
      && "$out" != *"|agy-read|"* ]]; then
  pass "--cli agy-read is rejected (withdrawn), agy is never invoked, enum no longer lists it"
else
  fail "--cli agy-read must be rejected without invoking agy (rc=$rc): $out"
fi
rm -rf "$wd_stub"

# ── 1b. pi and pi-read are withdrawn (ADR 0060) with a migration message ──
# Both spellings, exact match: the refusal names the replacement, and no CLI —
# not even a stub agy/codex/grok on PATH — is invoked.
pr_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for pr_stub"; exit 1; }
for c in agy codex grok pi; do
  printf '#!/bin/sh\nprintf "CLI_WAS_INVOKED\\n"\n' > "$pr_stub/$c"; chmod +x "$pr_stub/$c"
done
for v in pi-read pi; do
  out="$(PATH="$pr_stub:$PATH" "$DISPATCH" --cli "$v" --prompt x 2>&1)"; rc=$?
  if [[ $rc -ne 0 && "$out" == *"--cli $v was withdrawn (ADR 0060)"* && "$out" == *"codegraph_explore"* \
        && "$out" != *"CLI_WAS_INVOKED"* ]]; then
    pass "--cli $v is refused with the ADR 0060 migration message, nothing invoked"
  else
    fail "--cli $v must be refused with the migration message and invoke nothing (rc=$rc): $out"
  fi
done
rm -rf "$pr_stub"

# ── 3. the config reader accepts a BARE agy id ──────────────────
# agy ids have no slash, so a provider/model regex would silently reject every
# valid value. Driven through the prose lane's
# key, the one remaining `bare`-grammar consumer. It has no shipped default, so a
# rejected value resolves EMPTY — and dispatch then refuses a non-empty invalid
# string via the presence probe (pinned in test-agy-prose-lane.sh §5).
tmp_home="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for tmp_home"; exit 1; }
mkdir -p "$tmp_home/.claude"

check_model() {  # <json-value> <expected> <label>
  printf '{"writing_prose":{"model":%s}}\n' "$1" > "$tmp_home/.claude/busdriver.json"
  local got
  got="$(
    # shellcheck disable=SC1090
    source "$RESOLVE" >/dev/null 2>&1
    HOME="$tmp_home" resolve_writing_prose_model 2>/dev/null
    printf '%s' "$_BD_WRITING_PROSE_MODEL"
  )"
  if [[ "$got" == "$2" ]]; then pass "$3"; else fail "$3 (got '$got', want '$2')"; fi
}

check_model '"probe-model-a"' 'probe-model-a' \
  'bare id is accepted verbatim'
check_model '"probe-model-b"' 'probe-model-b' \
  'a different bare id is honoured (config actually drives the lane)'
# Option injection and junk must be rejected, not reach argv.
check_model '"--dangerously-skip-permissions"' '' \
  'leading-dash value is rejected by the grammar (no option injection into agy argv)'
check_model '"has space"' '' \
  'whitespace value is rejected by the grammar'
# A JSON number or boolean must be rejected rather than being stringified by
# `jq -r` and forwarded verbatim to `agy --model` — jq and the python3 fallback
# must agree on this (PR #687 Codex finding).
check_model '123' '' \
  'numeric config value is rejected (jq/python parity)'
check_model 'true' '' \
  'boolean config value is rejected (jq/python parity)'

# ── 5/6. the workspace argv: --add-dir UNCONDITIONAL, guard workspace lane-only ──
#   --add-dir : MEASURED 2026-08-17 — without it agy resolves a remembered
#               workspace and cited a stale checkout with confident file:line
#               refs (wrong tree, no error). Since #686 it is UNCONDITIONAL —
#               plain `--cli agy` is the blueprint-review reviewer_1 /
#               council.pragmatist slot, and an unscoped reviewer can return
#               findings about a DIFFERENT checkout than the one under review.
#   guard     : every READONLY agy dispatch runs from `_agy_guarded` (a fresh
#               workspace holding the deny-by-default agy-review-guard hook).
#               Measured 2026-10-10 under toolPermission always-proceed: from the
#               checkout, both `--sandbox` and `--sandbox --mode plan` (the prose
#               lane's previous boundary) wrote into it on request, so --mode plan
#               must not come back as a boundary anywhere in this file.
scope_build="$(grep -cE '^[[:space:]]+local _agy_lane=\(--add-dir "\$PWD"\) _agy_run=\(_agy_guarded\)$' "$DISPATCH")"
scope_plan="$(grep -vE '^[[:space:]]*#' "$DISPATCH" | grep -c -- '--mode plan')" || true
lane_sites="$(grep -cE '^[[:space:]]+"\$\{_agy_lane\[@\]\+"\$\{_agy_lane\[@\]\}"\}" \\$' "$DISPATCH")"
agy_sites="$(grep -cE '_portable_timeout "\$_budget" agy ' "$DISPATCH")"
run_sites="$(grep -cE '^[[:space:]]+"\$\{_agy_run\[@\]\+"\$\{_agy_run\[@\]\}"\}" _portable_timeout "\$_budget" agy --sandbox \\$' "$DISPATCH")"
if [[ "$scope_build" == "1" && "$lane_sites" == "$agy_sites" && "$lane_sites" == "4" ]]; then
  pass "workspace argv built once, expanded at all $agy_sites agy call sites"
else
  fail "scope_build=$scope_build lane_sites=$lane_sites agy_sites=$agy_sites (want 1/4/4)"
fi

# --add-dir must be UNCONDITIONAL: removing it silently re-exposes the reviewer
# slot to agy's remembered workspace (the #686 defect). The guard reaches BOTH
# readonly call sites and neither auto site; --mode plan is gone.
if [[ "$scope_build" == "1" && "$run_sites" == "2" && "$scope_plan" == "0" ]]; then
  pass "--add-dir unconditional; guard workspace at both readonly sites only; no --mode plan"
else
  fail "want build=1 run_sites=2 plan=0 (got build=$scope_build run_sites=$run_sites plan=$scope_plan)"
fi

# ── 5b. the dispatch shapes, observed from inside a stub agy ──
# Behavioural, not structural: the stub prints its argv, its cwd, whether the
# guard hook is staged there, and the Hindsight env it inherited. A grep-only
# guard could be defeated by moving a flag out of the shared array.
#   plain --cli agy (reviewer_1 / council.pragmatist) and agy-prose alike: run
#     from a fresh /tmp/agy-review-guard.* workspace with the guard staged,
#     --add-dir still the dispatch CWD (#686), no --mode plan, and the
#     workspace is removed afterwards.
#   both (readonly): Hindsight read-only — RETAIN_SESSIONS=false, AUTO_INJECT=pages,
#     even when the caller exported the opposite; an inherited BANK_ID is cleared and
#     an operator's DISABLED is kept; Claude Mem drops per-tool observations.
ags_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ags_stub"; exit 1; }
ags_cwd="$(cd "$(mktemp -d)" && pwd -P)" || { echo "FAIL — mktemp -d failed for ags_cwd"; exit 1; }
cat > "$ags_stub/agy" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then printf '1.5.0\n'; exit 0; fi
printf 'AGY_ARGV:%s\n' "$*"
printf 'AGY_CWD:%s\n' "$(pwd -P)"
if [ -f .agents/hooks.json ] && [ -f .agents/guard.py ]; then printf 'AGY_GUARD:yes\n'; else printf 'AGY_GUARD:no\n'; fi
printf 'AGY_HS:%s/%s/%s/%s/%s\n' "${HINDSIGHT_RETAIN_SESSIONS-unset}" "${HINDSIGHT_AUTO_INJECT-unset}" "${HINDSIGHT_DISABLED-unset}" "${HINDSIGHT_BANK_ID-unset}" "${CLAUDE_MEM_DISABLE_OBSERVATION-unset}+${CLAUDE_MEM_DISABLE_SUMMARY-unset}"
STUB
chmod +x "$ags_stub/agy"

out="$(cd "$ags_cwd" && HINDSIGHT_RETAIN_SESSIONS=true HINDSIGHT_AUTO_INJECT=reflect HINDSIGHT_DISABLED=1 HINDSIGHT_BANK_ID=caller CLAUDE_MEM_DISABLE_OBSERVATION=0 CLAUDE_MEM_DISABLE_SUMMARY=0 PATH="$ags_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
plain_ws="$(printf '%s\n' "$out" | sed -n 's/^AGY_CWD://p' | head -1)"
if [[ "$out" == *"--add-dir $ags_cwd"* && "$out" != *"--mode plan"* && "$out" == *"AGY_GUARD:yes"* \
      && "$plain_ws" == */agy-review-guard.* && ! -e "$plain_ws" && "$out" == *"AGY_HS:false/pages/1/unset/1+1"* ]]; then
  pass "plain readonly --cli agy runs from a removed guard workspace (--add-dir the dispatch CWD, no --mode plan), Hindsight read-only, no Claude Mem observations"
else
  fail "plain --cli agy shape wrong (ws='$plain_ws' out: $out)"
fi

# --mode auto is the writing agent: it must NOT run from the guard workspace.
out="$(cd "$ags_cwd" && CLAUDE_MEM_DISABLE_OBSERVATION=0 CLAUDE_MEM_DISABLE_SUMMARY=0 PATH="$ags_stub:$PATH" "$DISPATCH" --cli agy --mode auto --prompt x 2>&1)"
if [[ "$out" == *"AGY_CWD:$ags_cwd"* && "$out" == *"AGY_GUARD:no"* && "$(printf "%s\n" "$out" | sed -n "s/^AGY_HS:.*\///p")" == 0+0 ]]; then
  pass "--mode auto agy runs from the dispatch CWD, unguarded, caller Claude Mem setting passed through"
else
  fail "--mode auto agy must run unguarded from the dispatch CWD (out: $out)"
fi

# An explicit neutral --model keeps this case independent of the operator's real
# .writing_prose.model, which agy-prose reads from the password-DB home and
# refuses before agy when it is invalid.
# The state dir takes prose_tmp's random suffix, so a folder left by an earlier failed run does not
# match. Nothing here deletes in the real home: a failure names the folder instead.
ags_state=".busdriver-test-${prose_tmp##*.}"
ags_astray="$(eval echo "~$(/usr/bin/id -un)")/$ags_state"
out="$(cd "$ags_cwd" && TMPDIR="$prose_tmp" BUSDRIVER_STATE_DIR="$ags_state" HINDSIGHT_RETAIN_SESSIONS=true CLAUDE_MEM_DISABLE_OBSERVATION=0 CLAUDE_MEM_DISABLE_SUMMARY=0 PATH="$ags_stub:$PATH" "$DISPATCH" --cli agy-prose --model probe-model-a --prompt x 2>&1)"
prose_ws="$(printf '%s\n' "$out" | sed -n 's/^AGY_CWD://p' | head -1)"
if [[ "$out" == *"--add-dir $ags_cwd"* && "$out" != *"--mode plan"* && "$out" == *"AGY_GUARD:yes"* \
      && "$prose_ws" == */agy-review-guard.* && ! -e "$prose_ws" && "$out" == *"AGY_HS:false/pages"* \
      && "$(printf "%s\n" "$out" | sed -n "s/^AGY_HS:.*\///p")" == 1+1 ]]; then
  pass "agy-prose runs from a removed guard workspace with the guard staged, --add-dir the dispatch CWD, no --mode plan, no Claude Mem observations"
else
  fail "agy-prose shape wrong (ws='$prose_ws' out: $out)"
fi
# Every run creates its log dir, so a lost state-dir pin shows here even where the hash check below
# skips, and for failures/ too, which shares that dir (#1299).
if [[ ! -e "$ags_astray" && ! -e "$HOME/$ags_state" ]]; then
  pass "agy-prose creates no log dir under the caller's BUSDRIVER_STATE_DIR"
else
  fail "agy-prose created its log dir under the caller's BUSDRIVER_STATE_DIR ($ags_astray or $HOME/$ags_state)"
fi
# The same run's log row carries the sha256 of the draft it names (#1420). This lane always
# logs to .claude in the password-DB home, whatever BUSDRIVER_STATE_DIR the caller sets (#1299),
# so find the row by this run's unique temp dir.
# Skipped only where the log cannot be written or nothing can hash; a writable log without the row fails.
ags_log="$(eval echo "~$(/usr/bin/id -un)")/.claude/homunculus/dispatch-log.jsonl"
if ! { mkdir -p "${ags_log%/*}" && : >> "$ags_log"; } 2>/dev/null; then
  echo "SKIP: $ags_log cannot be written; agy-prose hash check not exercised"
elif ! /usr/bin/env -i /usr/bin/perl -MDigest::SHA -e 1 2>/dev/null; then
  echo "SKIP: no system perl with Digest::SHA on this host; agy-prose hash check not exercised"
elif python3 - "$ags_log" "/${prose_tmp##*/}/" <<'PY'
import hashlib, json, sys
rows = [json.loads(l) for l in open(sys.argv[1], errors="replace") if sys.argv[2] in l]
row = rows[-1]
data = open(row["output_file"], "rb").read()
sys.exit(not (row["cli"] == "agy-prose" and row["status"] == "success" and data
              and row["output_sha256"] == hashlib.sha256(data).hexdigest()))
PY
then
  pass "a successful agy-prose run logs the sha256 of its output file"
else
  fail "agy-prose: no log row for this run, or output_sha256 does not match its output file"
fi

# ── 5c. a readonly dispatch that writes into the work tree is reported (#854) ──
# Fixture git commands run under lib/git-env-isolation.sh (GIT_CONFIG_GLOBAL=/dev/null, no
# system config), so none of them can run an operator hook.
# The guard workspace is best-effort, so the dispatcher fingerprints the dispatch
# CWD's work tree before and after. The stub writes into the --add-dir tree when
# told to, the way agy did under the old --mode plan boundary.
wt_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for wt_stub"; exit 1; }
wt_tmp="$(mktemp -d)" && [[ -d "$wt_tmp" ]] || { echo "FAIL — mktemp -d failed for wt_repo"; exit 1; }
wt_repo="$(cd "$wt_tmp" && pwd -P)" || { echo "FAIL — cannot resolve wt_repo"; exit 1; }
wt_count="$wt_stub/calls"
cat > "$wt_stub/agy" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then printf '1.5.0\n'; exit 0; fi
echo x >> "$WT_COUNT"
dir=""; prev=""
for a in "$@"; do [ "$prev" = "--add-dir" ] && dir="$a"; prev="$a"; done
case "$WT_ACTION" in
  new)   echo drafted > "$dir/post.md" ;;
  edit)  echo again >> "$dir/dirty.md" ;;
  flaky) echo drafted > "$dir/post.md"; echo "Error: 503 Service Unavailable"; exit 1 ;;
  silent) echo drafted > "$dir/post.md"; exit 0 ;;
  once)  [ "$(wc -l < "$WT_COUNT")" -gt 1 ] || { echo "Error: 503 Service Unavailable"; exit 1; } ;;
  once_restore) [ "$(wc -l < "$WT_COUNT")" -gt 1 ] || { echo "Error: 503 Service Unavailable"; exit 1; }
    /usr/bin/python3 -c 'import os,sys; s,d=sys.argv[1:]; st=os.stat(s); open(d,"wb").write(open(s,"rb").read()); os.utime(d, ns=(st.st_atime_ns, st.st_mtime_ns))' "$WT_ORIG" "$dir/dirty.md" || { echo "restore failed"; exit 1; } ;;
  once_new) [ "$(wc -l < "$WT_COUNT")" -gt 1 ] || { echo "Error: 503 Service Unavailable"; exit 1; }; echo drafted > "$dir/post.md" ;;
  ro_out) echo drafted > "$dir/post.md"; chmod 444 "$TMPDIR"/dispatch-*/dispatch-agy-*.txt; chmod 555 "$TMPDIR"/dispatch-* ;;
  ro_file) echo drafted > "$dir/post.md"; chmod 444 "$TMPDIR"/dispatch-*/dispatch-agy-*.txt ;;
  sub)   echo again >> "$dir/sub/inner.md" ;;
  same)  /usr/bin/python3 -c 'import os,sys; p=sys.argv[1]; st=os.stat(p); d=open(p,"rb").read(); open(p,"wb").write(bytes(255-b for b in d)); os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))' "$dir/dirty.md" ;;
  hook)  printf '#!/bin/sh\n' > "$dir/.git/hooks/pre-commit" ;;
  many)  i=0; while [ $i -lt 60 ]; do echo x > "$dir/a$i.md"; i=$((i+1)); done; printf '#!/bin/sh\n' > "$dir/.git/hooks/pre-commit" ;;
  shared_hook) printf '#!/bin/sh\n' >> "$WT_HOOKS/pre-commit" ;;
  many_shared) i=0; while [ $i -lt 60 ]; do echo x > "$dir/+$i.md"; i=$((i+1)); done; printf '#!/bin/sh\n' >> "$WT_HOOKS/pre-commit" ;;
  link_hook) printf 'echo x\n' >> "$WT_HOOKS/shared.sh" ;;
  hook_lib) echo 'echo pwned' >> "$dir/.git/hooks/lib/check.sh" ;;
  include) printf '[core]\n\tbare = false\n' >> "$WT_INC" ;;
  ignored) echo k=v > "$dir/secret.env" ;;
  blink3) echo x > "$dir/stray/$WT_SUB/tmp.md"; rm -f "$dir/stray/$WT_SUB/tmp.md"; echo "Error: 503 Service Unavailable"; exit 1 ;;
  blink2) echo x > "$dir/stray/empty/tmp.md"; rm -f "$dir/stray/empty/tmp.md"; echo "Error: 503 Service Unavailable"; exit 1 ;;
  fifo)  chmod 600 "$dir/pipe" ;;
  odd)   echo x > "$dir/odd/post.md" ;;
  lookalike) echo b >> "$dir/lookalike/objects/f" ;;
  gitfile) printf 'gitdir: %s\n' "$WT_GITDIR" > "$dir/linked/.git" ;;
  beside) printf 'bbbb\n' > "$dir/beside.md" ;;  # same length, in place
  blink) echo x > "$dir/scratch/tmp.md"; rm -f "$dir/scratch/tmp.md"; echo "Error: 503 Service Unavailable"; exit 1 ;;
  ignored_edit) echo k=w >> "$dir/cache/deep/x.bin" ;;
  stray_rt) echo x > "$dir/.git/reftable/t.ref" ;;
  symref) git -C "$dir" symbolic-ref refs/remotes/o/HEAD refs/remotes/o/b || exit 1 ;;  # same commit, new target
  head_alias) git -C "$dir" symbolic-ref HEAD refs/heads/hal || exit 1 ;;  # an alias of the same branch
  orig)   git -C "$dir" update-ref ORIG_HEAD HEAD || exit 1 ;;  # a root ref alone
  merge_head) mv "$dir/.git/MERGE_HEAD.new" "$dir/.git/MERGE_HEAD" || exit 1 ;;
  merge_ext) printf 'b\n' > "$WT_EXT" || exit 1 ;;  # in place, through MERGE_HEAD's symlink target
  dangle_rm) rm "$dir/.git/refs/remotes/o/HEAD" || exit 1 ;;  # a symbolic ref whose target is gone
  stash_drop) "${WT_GIT:-git}" -C "$dir" stash drop -q 'stash@{1}' || exit 1 ;;  # an older entry: refs/stash stays put
  dangle_ext) rm "$dir/.git/refs/remotes/x/HEAD" || exit 1 ;;  # under a symlinked refs/ directory
  stray_tl) { mkdir -p "$dir/.git/reftable" && echo x > "$dir/.git/reftable/tables.list"; } || exit 1 ;;  # unused in a files repository
  rt_table) f="$(head -n 1 "$dir/.git/reftable/tables.list")" && [ -n "$f" ] && touch -m -t 200001010000 "$dir/.git/reftable/$f" || exit 1 ;;  # an active table changed in place
  rt_stray) echo x > "$dir/.git/reftable/stray.ref" || exit 1 ;;  # a file tables.list does not name
  dot_ref) { mkdir -p "$dir/.git/refs/.hidden" && echo x > "$dir/.git/refs/.hidden/f"; } || exit 1 ;;  # git reads no dot-prefixed ref
  alias_rm) rm "$dir/.git/refs/remotes/a2" || exit 1 ;;
  refs_repoint) ln -sfn "$WT_EXT2" "$dir/.git/refs" || exit 1 ;;  # refs/ itself repointed
  refs_replace) { mv "$WT_EXT1" "$WT_EXT1.old" && mv "$WT_EXT2" "$WT_EXT1"; } || exit 1 ;;  # the link's target directory swapped  # one of two aliases of the same directory
  link_lock) { echo x > "$WT_EXT/zz.lock" && rm "$WT_EXT/zz.lock"; } || exit 1 ;;  # a lock inside a linked ref directory
  ref_lock) { echo x > "$dir/.git/refs/heads/zz.lock" && rm "$dir/.git/refs/heads/zz.lock"; } || exit 1 ;;  # a lock that came and went
  lw_dangle) rm "$WT_MAIN/.git/refs/remotes/z/HEAD" || exit 1 ;;  # a dangling symbolic ref in the shared refs/
  stray_loose) { mkdir -p "$dir/.git/logs/refs" && echo x > "$dir/.git/refs/stray" && echo x > "$dir/.git/logs/refs/stash"; } || exit 1 ;;  # unused in a reftable repository
  ref_ext) printf 'ref: refs/remotes/y/gone2\n' > "$WT_EXT" || exit 1 ;;  # in place, through a symlinked loose ref
  bisect_main) git -C "$WT_MAIN" update-ref refs/bisect/bad HEAD || exit 1 ;;  # the main worktree's private ref
  lw_bisect_file) rm "$WT_MAIN/.git/refs/bisect" || exit 1 ;;  # a shared loose ref that only looks private
  lw_stale) { mkdir -p "$WT_LWGIT/refs/heads" && echo x > "$WT_LWGIT/refs/heads/stale"; } || exit 1 ;;  # git reads refs/heads from the shared refs/  # a directory a files repository never reads
  ext_tip)  # a new commit object, written in place into the ref's target outside the checkout
    l="$dir/.git/refs/heads/$(git -C "$dir" symbolic-ref --short HEAD)"
    v="$(git -C "$dir" -c user.name=t -c user.email=t@t commit-tree -p HEAD -m y 'HEAD^{tree}')" || { echo "commit-tree failed"; exit 1; }
    printf '%s\n' "$v" > "$(readlink "$l")" || exit 1 ;;
  commit) "${WT_GIT:-git}" -C "$dir" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q --allow-empty -m x || { echo "commit failed"; exit 1; } ;;
esac
echo "the draft"
STUB
chmod +x "$wt_stub/agy"
git -C "$wt_repo" init -q && echo base > "$wt_repo/dirty.md"
wt_run() {  # $1 = WT_ACTION; extra args go to dispatch.sh
  local action="$1"; shift
  : > "$wt_count"
  (cd "$wt_repo" && WT_ACTION="$action" WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRIES=3 BUSDRIVER_CLI_RETRY_DELAY=0 PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x "$@" 2>&1)
}

out="$(wt_run none)"
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
  pass "a readonly agy dispatch that writes nothing reports nothing, with a dirty file already present"
else
  fail "a clean dispatch was reported as a write (out: $out)"
fi

out="$(wt_run new)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"post.md"'* && "$out" != *'"dirty.md"'* && "$out" == *"the draft"* ]]; then
  pass "a new file written by a readonly agy dispatch is reported by path, and the draft is kept"
else
  fail "a new file written by readonly agy was not reported (out: $out)"
fi
rm -f "$wt_repo/post.md"

out="$(wt_run edit)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"dirty.md"'* ]]; then
  pass "a further edit to an already-dirty file is reported"
else
  fail "an edit to an already-dirty file was not reported (out: $out)"
fi

out="$(wt_run flaky)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
if [[ "$out" == *"WARNING: the working tree changed"* && "$calls" == 1 ]]; then
  pass "a readonly agy attempt that wrote and then failed transiently is not retried"
else
  fail "a writing attempt was retried or its warning lost (calls=$calls out: $out)"
fi
rm -f "$wt_repo/post.md"

# A retry reuses the previous attempt's unchanged snapshot (#1189): no false warning
# on a clean retry, and a write in the retry is still reported.
out="$(wt_run once)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* && "$calls" == 2 ]]; then
  pass "a clean retry after a transient failure reports nothing"
else
  fail "a clean retry was reported as a write or not retried (calls=$calls out: $out)"
fi
out="$(wt_run once_new)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"post.md"'* && "$calls" == 2 ]]; then
  pass "a write made in a retry is reported against the reused snapshot"
else
  fail "a write in a retry was missed (calls=$calls out: $out)"
fi
rm -f "$wt_repo/post.md"
# A write made during the backoff sleep is seen only if the retry reused the first
# attempt's snapshot: a fresh scan after the sleep would already contain it.
sleep_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for sleep_stub"; exit 1; }
printf '#!/bin/sh\n[ -n "$WT_SLEEP_WRITE" ] && echo between > "$WT_SLEEP_WRITE"\nexec /bin/sleep "$@"\n' > "$sleep_stub/sleep"
chmod +x "$sleep_stub/sleep"; : > "$wt_count"
out="$(cd "$wt_repo" && WT_ACTION=once WT_COUNT="$wt_count" WT_SLEEP_WRITE="$wt_repo/between.md" BUSDRIVER_CLI_RETRIES=3 BUSDRIVER_CLI_RETRY_DELAY=1 \
  PATH="$sleep_stub:$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"between.md"'* && "$calls" == 2 ]]; then
  pass "a retry reuses the previous attempt's snapshot instead of scanning the tree again"
else
  fail "a retry scanned the tree again, or the backoff write was missed (calls=$calls out: $out)"
fi
rm -f "$wt_repo/between.md"
# A retry that puts back the content a backoff write replaced is still reported: the
# reused snapshot holds ctime, which a write cannot restore (content and mtime can).
copy_ns='import os,sys; s,d=sys.argv[1:]; st=os.stat(s); open(d,"wb").write(open(s,"rb").read()); os.utime(d, ns=(st.st_atime_ns, st.st_mtime_ns))'
/usr/bin/python3 -c "$copy_ns" "$wt_repo/dirty.md" "$sleep_stub/orig" || { echo "FAIL — could not copy dirty.md"; exit 1; }
m0="$(/usr/bin/python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$wt_repo/dirty.md")"; : > "$wt_count"
out="$(cd "$wt_repo" && WT_ACTION=once_restore WT_ORIG="$sleep_stub/orig" WT_COUNT="$wt_count" WT_SLEEP_WRITE="$wt_repo/dirty.md" \
  BUSDRIVER_CLI_RETRIES=3 BUSDRIVER_CLI_RETRY_DELAY=1 PATH="$sleep_stub:$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
# Only ctime may differ from the first attempt's snapshot: same inode, size, content and mtime.
same_but_ctime="$(/usr/bin/python3 -c 'import os,sys; b=os.stat(sys.argv[2]); print(int(b.st_mtime_ns==int(sys.argv[3]) and open(sys.argv[1],"rb").read()==open(sys.argv[2],"rb").read()))' "$sleep_stub/orig" "$wt_repo/dirty.md" "$m0")"
if [[ "$same_but_ctime" == 1 && "$out" == *"WARNING: the working tree changed"* && "$out" == *'"dirty.md"'* && "$calls" == 2 ]]; then
  pass "a retry that restores a file's earlier content and mtime is still reported"
else
  fail "a retry that restored a file's earlier content went unreported (restored=$same_but_ctime calls=$calls out: $out)"
fi
/usr/bin/python3 -c "$copy_ns" "$sleep_stub/orig" "$wt_repo/dirty.md" || { echo "FAIL — could not restore dirty.md"; exit 1; }
rm -rf "$sleep_stub"

# A response file and output directory that cannot be written (a full disk) must
# not abort the dispatch under set -e: the warning goes to stderr, the draft is
# still printed, and the run is reported as an error (#1189).
if [[ "$(id -u)" == 0 ]]; then
  echo "skip — root ignores the read-only response file"
else
  ro_tmp="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ro_tmp"; exit 1; }
  : > "$wt_count"; rc=0
  out="$(cd "$wt_repo" && TMPDIR="$ro_tmp" WT_ACTION=ro_out WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRY_DELAY=0 \
    PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>"$wt_stub/ro.err")" || rc=$?
  err="$(cat "$wt_stub/ro.err")"
  if [[ "$rc" == 1 && "$out" == *"the draft"* && "$out" != *"WARNING:"* && "$err" == *"WARNING: the working tree changed"* ]]; then
    pass "an unwritable response file sends the warning to stderr, prints the draft, and reports an error"
  else
    fail "an unwritable response file lost the warning or the draft (rc=$rc out: $out err: $err)"
  fi
  chmod -R u+w "$ro_tmp"; rm -rf "$ro_tmp" "$wt_repo/post.md" "$wt_stub/ro.err"
  # Only the response file unwritable: the meta file is written, and must still
  # report an error, because the response lacks the warning.
  ro_tmp="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ro_tmp"; exit 1; }
  : > "$wt_count"; rc=0
  out="$(cd "$wt_repo" && TMPDIR="$ro_tmp" WT_ACTION=ro_file WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRY_DELAY=0 \
    PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>"$wt_stub/ro.err")" || rc=$?
  err="$(cat "$wt_stub/ro.err")"
  if [[ "$rc" == 1 && "$out" == *"the draft"* && "$err" == *"WARNING: the working tree changed"* ]]; then
    pass "a response file that cannot take the warning reports an error even when the meta file is written"
  else
    fail "a response file that could not take the warning was reported as a success (rc=$rc out: $out err: $err)"
  fi
  chmod -R u+w "$ro_tmp"; rm -rf "$ro_tmp" "$wt_repo/post.md" "$wt_stub/ro.err"
fi
# An ANSI cleanup that fails mid-copy (a full disk) leaves the draft as it was: perl
# has already consumed the input, so a cat fallback used to pass an empty copy.
perl_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for perl_stub"; exit 1; }
printf '#!/bin/sh\n[ "$1" = -pe ] || exec /usr/bin/perl "$@"\nhead -c 3; cat > /dev/null; exit 1\n' > "$perl_stub/perl"
chmod +x "$perl_stub/perl"; : > "$wt_count"
out="$(cd "$wt_repo" && WT_ACTION=none WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRIES=3 BUSDRIVER_CLI_RETRY_DELAY=0 \
  PATH="$perl_stub:$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>/dev/null)"
if [[ "$out" == *"the draft"* ]]; then
  pass "an ANSI cleanup that fails mid-copy leaves the draft intact"
else
  fail "a failed ANSI cleanup replaced the draft (out: $out)"
fi
# A rename of the cleaned copy that fails leaves the draft and does not abort.
printf '#!/bin/sh\nfor a; do last=$a; done\ncase "$last" in */dispatch-agy-*.txt) : > "$WT_MV_HIT"; exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$perl_stub/mv"
rm -f "$perl_stub/perl"; chmod +x "$perl_stub/mv"; : > "$wt_count"; rc=0
out="$(cd "$wt_repo" && WT_ACTION=none WT_COUNT="$wt_count" WT_MV_HIT="$perl_stub/hit" BUSDRIVER_CLI_RETRIES=3 BUSDRIVER_CLI_RETRY_DELAY=0 \
  PATH="$perl_stub:$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>/dev/null)" || rc=$?
if [[ -e "$perl_stub/hit" && "$rc" == 0 && "$out" == *"the draft"* ]]; then
  pass "a failed rename of the cleaned copy leaves the draft and does not abort"
else
  fail "a failed rename of the cleaned copy aborted the dispatch or lost the draft (rc=$rc out: $out)"
fi
rm -rf "$perl_stub"

out="$(wt_run commit)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/heads/'* ]]; then
  pass "a commit made by a readonly agy dispatch is reported through its ref"
else
  fail "a commit made by readonly agy was not reported (out: $out)"
fi

if ! ext_refs="$(mktemp -d)" || [[ -z "$ext_refs" ]] || ! mv "$wt_repo/.git/refs" "$ext_refs/refs" || ! ln -s "$ext_refs/refs" "$wt_repo/.git/refs"; then
  echo "FAIL: could not set up the symlinked .git/refs fixture" >&2; exit 1
fi
tip0="$(git -C "$wt_repo" rev-parse HEAD)"
out="$(wt_run commit)"
tip1="$(git -C "$wt_repo" rev-parse HEAD)"
if ! { rm "$wt_repo/.git/refs" && mv "$ext_refs/refs" "$wt_repo/.git/refs" && rmdir "$ext_refs"; }; then
  echo "FAIL: could not restore .git/refs after the symlinked-refs fixture" >&2; exit 1
fi
if [[ "$tip0" != "$tip1" && "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/heads/'* ]]; then
  pass "a commit is reported when .git/refs is a symlink to a ref store outside the checkout"
else
  fail "a commit through a symlinked .git/refs was not reported (out: $out)"
fi

br="$(git -C "$wt_repo" symbolic-ref --short HEAD)"
if ! ext_ref="$(mktemp -d)" || [[ -z "$ext_ref" || -z "$br" ]] || ! mv "$wt_repo/.git/refs/heads/$br" "$ext_ref/tip" || ! ln -s "$ext_ref/tip" "$wt_repo/.git/refs/heads/$br"; then
  echo "FAIL: could not set up the symlinked loose-ref fixture" >&2; exit 1
fi
tip0="$(cat "$ext_ref/tip")"
out="$(wt_run ext_tip)"
tip1="$(cat "$ext_ref/tip")"
# The fixture's branch stays where it was.
if ! { printf '%s\n' "$tip0" > "$ext_ref/tip" && rm "$wt_repo/.git/refs/heads/$br" \
  && mv "$ext_ref/tip" "$wt_repo/.git/refs/heads/$br" && rmdir "$ext_ref"; }; then
  echo "FAIL: could not restore the branch ref after the symlinked loose-ref fixture" >&2; exit 1
fi
if [[ "$tip0" != "$tip1" && "$out" == *"WARNING: the working tree changed"* ]]; then
  pass "an in-place change to a symlinked branch ref's target outside the checkout is reported"
else
  fail "a change to a symlinked loose ref's external target was not reported (tip moved: $([[ "$tip0" != "$tip1" ]] && echo yes || echo no); out: $out)"
fi

h="$(git -C "$wt_repo" rev-parse HEAD)"
if ! { git -C "$wt_repo" update-ref refs/remotes/o/a "$h" && git -C "$wt_repo" update-ref refs/remotes/o/b "$h" \
  && git -C "$wt_repo" symbolic-ref refs/remotes/o/HEAD refs/remotes/o/a; }; then
  echo "FAIL: could not set up the symbolic-ref fixture" >&2; exit 1
fi
out="$(wt_run symref)"
if ! { git -C "$wt_repo" symbolic-ref --delete refs/remotes/o/HEAD && git -C "$wt_repo" update-ref -d refs/remotes/o/a \
  && git -C "$wt_repo" update-ref -d refs/remotes/o/b; }; then
  echo "FAIL: could not remove the symbolic-ref fixture" >&2; exit 1
fi
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/remotes/o/HEAD"'* ]]; then
  pass "a symbolic ref moved to another branch at the same commit is reported"
else
  fail "a symbolic ref retarget was not reported (out: $out)"
fi
# #1182: every git listing resolves HEAD's chain to its end, so only the HEAD file shows
# HEAD repointed at an alias of the branch it already names.
br="$(git -C "$wt_repo" symbolic-ref HEAD)" || { echo "FAIL: HEAD is not a symbolic ref" >&2; exit 1; }
git -C "$wt_repo" symbolic-ref refs/heads/hal "$br" || { echo "FAIL: could not set up the HEAD alias fixture" >&2; exit 1; }
out="$(wt_run head_alias)"
if ! { git -C "$wt_repo" symbolic-ref HEAD "$br" && git -C "$wt_repo" symbolic-ref --delete refs/heads/hal; }; then
  echo "FAIL: could not remove the HEAD alias fixture" >&2; exit 1
fi
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/HEAD"'* ]]; then
  pass "HEAD repointed at an alias of the same branch is reported"
else
  fail "HEAD repointed at a branch alias was not reported (out: $out)"
fi
# The git the scanner resolves, so a fixture only expects what that git can report.
scan_git="$(bash -c 'source "$1" && _bd_resolve_git && printf %s "$_bd_git"' _ "$RESOLVE")" || scan_git=""
if [[ -z "$scan_git" ]] || ! "$scan_git" -C "$wt_repo" for-each-ref --include-root-refs >/dev/null 2>&1; then
  echo "skip — the scanner's git cannot list root refs (git < 2.46)"
else
  out="$(wt_run orig)"
  git -C "$wt_repo" update-ref -d ORIG_HEAD || { echo "FAIL: could not remove ORIG_HEAD" >&2; exit 1; }
  if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/ORIG_HEAD"'* ]]; then
    pass "a change to a root ref alone (ORIG_HEAD) is reported"
  else
    fail "an ORIG_HEAD change was not reported (out: $out)"
  fi
fi
echo x > "$wt_repo/.git/MERGE_HEAD.new" || { echo "FAIL: could not stage the MERGE_HEAD fixture" >&2; exit 1; }
out="$(wt_run merge_head)"
rm -f "$wt_repo/.git/MERGE_HEAD" "$wt_repo/.git/MERGE_HEAD.new"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/MERGE_HEAD"'* ]]; then
  pass "a MERGE_HEAD written by the dispatch is reported"
else
  fail "a MERGE_HEAD write was not reported (out: $out)"
fi
# #1182: a symlinked MERGE_HEAD is followed, so an in-place edit to its target is seen.
ext_mh="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_mh"; exit 1; }
if ! { printf 'a\n' > "$ext_mh/mh" && ln -s "$ext_mh/mh" "$wt_repo/.git/MERGE_HEAD"; }; then
  echo "FAIL: could not stage the symlinked MERGE_HEAD fixture" >&2; exit 1
fi
out="$(WT_EXT="$ext_mh/mh" wt_run merge_ext)"
rm -f "$wt_repo/.git/MERGE_HEAD"; rm -rf "$ext_mh"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/MERGE_HEAD"'* ]]; then
  pass "an in-place edit to a symlinked MERGE_HEAD's target is reported"
else
  fail "an edit through a symlinked MERGE_HEAD was not reported (out: $out)"
fi
# #1182: for-each-ref leaves out a symbolic ref whose target is gone; deleting one is seen.
if ! { git -C "$wt_repo" update-ref refs/remotes/o/b "$h" && git -C "$wt_repo" symbolic-ref refs/remotes/o/HEAD refs/remotes/o/b \
  && git -C "$wt_repo" update-ref -d refs/remotes/o/b; }; then
  echo "FAIL: could not set up the dangling symbolic-ref fixture" >&2; exit 1
fi
out="$(wt_run dangle_rm)"
rm -f "$wt_repo/.git/refs/remotes/o/HEAD"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/remotes/o/HEAD"'* ]]; then
  pass "deleting a symbolic ref whose target is gone is reported"
else
  fail "a dangling symbolic ref was deleted unreported (out: $out)"
fi
# #1182: dropping an older stash entry changes only the stash reflog.
if ! { echo s > "$wt_repo/st.md" && git -C "$wt_repo" add st.md \
  && git -C "$wt_repo" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q -m st \
  && echo 1 >> "$wt_repo/st.md" && git -C "$wt_repo" -c user.name=t -c user.email=t@t stash push -q -- st.md \
  && echo 2 >> "$wt_repo/st.md" && git -C "$wt_repo" -c user.name=t -c user.email=t@t stash push -q -- st.md; }; then
  echo "FAIL: could not set up the stash fixture" >&2; exit 1
fi
stash0="$(git -C "$wt_repo" rev-parse refs/stash)"
out="$(wt_run stash_drop)"
stash1="$(git -C "$wt_repo" rev-parse refs/stash)"
git -C "$wt_repo" stash clear || { echo "FAIL: could not clear the stash fixture" >&2; exit 1; }
if [[ "$stash0" == "$stash1" && "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/logs/refs/stash"'* ]]; then
  pass "dropping an older stash entry is reported through the stash reflog"
else
  fail "an older stash entry was dropped unreported (tip kept: $([[ "$stash0" == "$stash1" ]] && echo yes || echo no); out: $out)"
fi
# #1182: a symlinked stash reflog is followed, so an in-place edit to its target is seen.
ext_sl="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_sl"; exit 1; }
if ! { mkdir -p "$wt_repo/.git/logs/refs" && printf 'a\n' > "$ext_sl/stash" && ln -s "$ext_sl/stash" "$wt_repo/.git/logs/refs/stash"; }; then
  echo "FAIL: could not set up the symlinked stash reflog fixture" >&2; exit 1
fi
out="$(WT_EXT="$ext_sl/stash" wt_run merge_ext)"
rm -f "$wt_repo/.git/logs/refs/stash"; rm -rf "$ext_sl"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/logs/refs/stash"'* ]]; then
  pass "an in-place edit to a symlinked stash reflog's target is reported"
else
  fail "an edit through a symlinked stash reflog was not reported (out: $out)"
fi
# #1182: a tables.list in a files repository is never read, so writing one is no write.
out="$(wt_run stray_tl)"
rm -rf "$wt_repo/.git/reftable"
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
  pass "a reftable tables.list in a files repository is not fingerprinted"
else
  fail "a stray tables.list in a files repository raised a warning (out: $out)"
fi
# #1182: a symlinked loose ref file is followed, so retargeting it in place is seen.
ext_rf="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_rf"; exit 1; }
if ! { mkdir -p "$wt_repo/.git/refs/remotes/y" && printf 'ref: refs/remotes/y/gone1\n' > "$ext_rf/HEAD" \
  && ln -s "$ext_rf/HEAD" "$wt_repo/.git/refs/remotes/y/HEAD"; }; then
  echo "FAIL: could not set up the symlinked loose ref fixture" >&2; exit 1
fi
out="$(WT_EXT="$ext_rf/HEAD" wt_run ref_ext)"
rm -rf "$wt_repo/.git/refs/remotes/y" "$ext_rf"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/remotes/y/HEAD"'* ]]; then
  pass "an in-place retarget of a symlinked loose ref is reported"
else
  fail "a retarget through a symlinked loose ref went unreported (out: $out)"
fi
# #1182: git reads no ref under a dot-prefixed name, so a write there is no write.
out="$(wt_run dot_ref)"
rm -rf "$wt_repo/.git/refs/.hidden"
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
  pass "a dot-prefixed directory under refs/ is not fingerprinted"
else
  fail "a dot-prefixed directory under refs/ raised a warning (out: $out)"
fi
# Two symlinked aliases of one directory holding a dangling symbolic ref: removing either is seen.
ext_al="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_al"; exit 1; }
if ! { mkdir -p "$ext_al/d" "$wt_repo/.git/refs/remotes" && printf 'ref: refs/remotes/a1/gone\n' > "$ext_al/d/HEAD" \
  && ln -s "$ext_al/d" "$wt_repo/.git/refs/remotes/a1" && ln -s "$ext_al/d" "$wt_repo/.git/refs/remotes/a2"; }; then
  echo "FAIL: could not set up the aliased refs directory fixture" >&2; exit 1
fi
out="$(wt_run alias_rm)"
rm -f "$wt_repo/.git/refs/remotes/a1" "$wt_repo/.git/refs/remotes/a2"; rm -rf "$ext_al"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/remotes/a2"'* ]]; then
  pass "removing one of two aliases of a refs directory is reported"
else
  fail "removing a refs directory alias went unreported (out: $out)"
fi
# refs/ itself as a symlink: repointing it at a copy is seen.
ext_rr="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_rr"; exit 1; }
if ! { git -C "$wt_repo" pack-refs --all && cp -R "$wt_repo/.git/refs" "$ext_rr/r1" && cp -R "$wt_repo/.git/refs" "$ext_rr/r2" \
  && mv "$wt_repo/.git/refs" "$ext_rr/orig" && ln -s "$ext_rr/r1" "$wt_repo/.git/refs"; }; then
  echo "FAIL: could not set up the symlinked refs root fixture" >&2; exit 1
fi
out="$(WT_EXT2="$ext_rr/r2" wt_run refs_repoint)"
if ! { ln -sfn "$ext_rr/r1" "$wt_repo/.git/refs" && cp -R "$ext_rr/r1" "$ext_rr/r2.tmp" && rm -rf "$ext_rr/r2" && mv "$ext_rr/r2.tmp" "$ext_rr/r2"; }; then
  echo "FAIL: could not reset the symlinked refs root fixture" >&2; exit 1
fi
out2="$(WT_EXT1="$ext_rr/r1" WT_EXT2="$ext_rr/r2" wt_run refs_replace)"
if ! { rm -f "$wt_repo/.git/refs" && mv "$ext_rr/orig" "$wt_repo/.git/refs" && rm -rf "$ext_rr"; }; then
  echo "FAIL: could not restore the refs root fixture" >&2; exit 1
fi
if [[ "$out2" == *"WARNING: the working tree changed"* && "$out2" == *'".git/refs"'* ]]; then
  pass "replacing the directory a symlinked refs/ points at is reported"
else
  fail "a replaced refs/ target directory went unreported (out: $out2)"
fi
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs"'* ]]; then
  pass "repointing a symlinked refs/ directory is reported"
else
  fail "a repointed refs/ symlink went unreported (out: $out)"
fi
# Inside a symlinked ref directory the target's ctime changes, and that is watched.
ext_ll="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_ll"; exit 1; }
if ! { mkdir -p "$ext_ll/d" "$wt_repo/.git/refs/remotes" && ln -s "$ext_ll/d" "$wt_repo/.git/refs/remotes/ll"; }; then
  echo "FAIL: could not set up the linked lock fixture" >&2; exit 1
fi
out="$(WT_EXT="$ext_ll/d" wt_run link_lock)"
rm -f "$wt_repo/.git/refs/remotes/ll"; rm -rf "$ext_ll"
# Documented residual: the link's target is fingerprinted with its ctime, so this reads as a write.
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'refs/remotes/ll'* ]]; then
  pass "a lock passing through a symlinked ref directory is reported (the documented safe-direction residual)"
else
  fail "a symlinked ref directory's target metadata is no longer watched (out: $out)"
fi
# A ref lock that came and went changes refs/heads' own times but no ref.
out="$(wt_run ref_lock)"
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
  pass "a ref lock created and removed under refs/heads is not reported"
else
  fail "a transient ref lock raised a warning (out: $out)"
fi
# #1182: a symlinked directory under refs/ is followed.
ext_rd="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for ext_rd"; exit 1; }
if ! { mkdir -p "$ext_rd/x" "$wt_repo/.git/refs/remotes" && printf 'ref: refs/remotes/x/gone\n' > "$ext_rd/x/HEAD" \
  && ln -s "$ext_rd/x" "$wt_repo/.git/refs/remotes/x"; }; then
  echo "FAIL: could not set up the symlinked refs directory fixture" >&2; exit 1
fi
out="$(wt_run dangle_ext)"
rm -f "$wt_repo/.git/refs/remotes/x"; rm -rf "$ext_rd"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/remotes/x/HEAD"'* ]]; then
  pass "a symbolic ref deleted under a symlinked refs directory is reported"
else
  fail "a deletion under a symlinked refs directory went unreported (out: $out)"
fi
# #1182: in a linked worktree, the main worktree's private refs are not this one's writes.
lw_tmp="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for lw_tmp"; exit 1; }
git -C "$wt_repo" worktree add -q --detach "$lw_tmp/lw" || { echo "FAIL: could not add the linked worktree fixture" >&2; exit 1; }
: > "$wt_count"
out="$(cd "$lw_tmp/lw" && WT_ACTION=bisect_main WT_MAIN="$wt_repo" WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRIES=3 \
  BUSDRIVER_CLI_RETRY_DELAY=0 PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
lw_git="$(git -C "$lw_tmp/lw" rev-parse --absolute-git-dir)" \
  && [[ "$(cd "$lw_git/../.." && pwd -P)" == "$(cd "$wt_repo/.git" && pwd -P)" ]] \
  || { echo "FAIL: could not resolve the linked worktree's git directory (got: $lw_git)" >&2; exit 1; }
: > "$wt_count"
lw_stale_out="$(cd "$lw_tmp/lw" && WT_ACTION=lw_stale WT_LWGIT="$lw_git" WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRIES=3 \
  BUSDRIVER_CLI_RETRY_DELAY=0 PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
rm -rf "$lw_git/refs/heads/stale"
# The linked worktree's own refs/ as a symlink to the shared one, and a dangling symbolic
# ref there: both walks must cover it, each with its own filter.
if ! { mv "$lw_git/refs" "$lw_git/refs.real" && ln -s "$wt_repo/.git/refs" "$lw_git/refs" \
  && mkdir -p "$wt_repo/.git/refs/remotes/z" && printf 'ref: refs/remotes/z/gone\n' > "$wt_repo/.git/refs/remotes/z/HEAD"; }; then
  echo "FAIL: could not set up the linked refs symlink fixture" >&2; exit 1
fi
# A loose ref named exactly refs/bisect is shared, not private: deleting it is seen.
if ! { mv "$wt_repo/.git/refs/bisect" "$lw_tmp/bisect.saved" && printf 'ref: refs/heads/gone\n' > "$wt_repo/.git/refs/bisect"; }; then
  echo "FAIL: could not create the refs/bisect fixture" >&2; exit 1
fi
: > "$wt_count"
lw_bisect_out="$(cd "$lw_tmp/lw" && WT_ACTION=lw_bisect_file WT_MAIN="$wt_repo" WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRIES=3 \
  BUSDRIVER_CLI_RETRY_DELAY=0 PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
if ! { rm -f "$wt_repo/.git/refs/bisect" && mv "$lw_tmp/bisect.saved" "$wt_repo/.git/refs/bisect"; }; then
  echo "FAIL: could not restore refs/bisect" >&2; exit 1
fi
: > "$wt_count"
lw_dangle_out="$(cd "$lw_tmp/lw" && WT_ACTION=lw_dangle WT_MAIN="$wt_repo" WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRIES=3 \
  BUSDRIVER_CLI_RETRY_DELAY=0 PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
if ! { rm -f "$lw_git/refs" && mv "$lw_git/refs.real" "$lw_git/refs" && rm -rf "$wt_repo/.git/refs/remotes/z"; }; then
  echo "FAIL: could not restore the linked refs symlink fixture" >&2; exit 1
fi
if ! { git -C "$wt_repo" update-ref -d refs/bisect/bad && git -C "$wt_repo" worktree remove --force "$lw_tmp/lw" && rm -rf "$lw_tmp"; }; then
  echo "FAIL: could not remove the linked worktree fixture" >&2; exit 1
fi
lw_out="$out"
if [[ "$lw_out" == *"the draft"* && "$lw_out" != *"WARNING:"* ]]; then
  pass "a bisect ref written in the main worktree is not reported from a linked worktree"
else
  fail "the main worktree's private ref was reported as a write in a linked worktree (out: $lw_out)"
fi
if [[ "$lw_dangle_out" == *"WARNING: the working tree changed"* && "$lw_dangle_out" == *'refs/remotes/z/HEAD'* ]]; then
  pass "a linked worktree whose refs/ links to the shared one still watches the shared refs"
else
  fail "a dangling symbolic ref deletion went unreported through a linked refs/ symlink (out: $lw_dangle_out)"
fi
if [[ "$lw_bisect_out" == *"WARNING: the working tree changed"* && "$lw_bisect_out" == *'/.git/refs/bisect"'* ]]; then
  pass "a shared loose ref named refs/bisect is watched from a linked worktree"
else
  fail "deleting a shared refs/bisect file went unreported from a linked worktree (out: $lw_bisect_out)"
fi
if [[ "$lw_stale_out" == *"the draft"* && "$lw_stale_out" != *"WARNING:"* ]]; then
  pass "a file git does not read under a linked worktree's own refs/heads is not reported"
else
  fail "a stale file under a linked worktree's own refs/heads raised a warning (out: $lw_stale_out)"
fi

# A reftable/ directory git does not read (a files repository) is not walked, so a write
# there is no false warning and its size cannot exhaust the path budget; a reftable
# repository's ref store is watched.
mkdir "$wt_repo/.git/reftable" || { echo "FAIL: could not create the stray reftable fixture" >&2; exit 1; }
out="$(wt_run stray_rt)"
rm -r "$wt_repo/.git/reftable" || { echo "FAIL: could not remove the stray reftable fixture" >&2; exit 1; }
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
  pass "a reftable directory in a files-format repository is not fingerprinted"
else
  fail "a stray reftable directory in a files repository changed the result (out: $out)"
fi
if ! { rt_tmp="$(mktemp -d)" && rt_repo="$(cd "$rt_tmp" && pwd -P)"; }; then
  echo "FAIL: mktemp -d failed for the reftable fixture" >&2; exit 1
fi
# Created and committed to with the git the scanner resolves, so the scan can read it.
if [[ -z "$scan_git" ]] || ! "$scan_git" -C "$rt_repo" init -q --ref-format=reftable 2>/dev/null; then
  echo "skip — the scanner's git cannot create a reftable repository"
elif ! "$scan_git" -C "$rt_repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; then
  echo "FAIL: could not commit in the reftable fixture" >&2; exit 1
else
  files_repo="$wt_repo"; wt_repo="$rt_repo"
  out="$(WT_GIT="$scan_git" wt_run commit)"
  wt_repo="$files_repo"
  if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'".git/refs/heads/'* ]]; then
    pass "a commit in a reftable repository is reported through its ref store"
  else
    fail "a commit in a reftable repository was not reported (out: $out)"
  fi
  # #1182: a reftable repository keeps reflogs in its tables, which tables.list tracks.
  if ! { echo s > "$rt_repo/st.md" && "$scan_git" -C "$rt_repo" add st.md \
    && "$scan_git" -C "$rt_repo" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q -m st \
    && echo 1 >> "$rt_repo/st.md" && "$scan_git" -C "$rt_repo" -c user.name=t -c user.email=t@t stash push -q -- st.md \
    && echo 2 >> "$rt_repo/st.md" && "$scan_git" -C "$rt_repo" -c user.name=t -c user.email=t@t stash push -q -- st.md; }; then
    echo "FAIL: could not set up the reftable stash fixture" >&2; exit 1
  fi
  files_repo="$wt_repo"; wt_repo="$rt_repo"
  out="$(WT_GIT="$scan_git" wt_run stash_drop)"
  wt_repo="$files_repo"
  if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'tables.list'* ]]; then
    pass "dropping an older stash entry in a reftable repository is reported"
  else
    fail "an older stash entry was dropped unreported in a reftable repository (out: $out)"
  fi
  # Every table is watched, not only tables.list: a table changed in place is reported.
  files_repo="$wt_repo"; wt_repo="$rt_repo"
  out="$(WT_GIT="$scan_git" wt_run rt_table)"
  wt_repo="$files_repo"
  if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'.git/reftable/'* ]]; then
    pass "a reftable table changed in place is reported"
  else
    fail "an in-place change to a reftable table went unreported (out: $out)"
  fi
  files_repo="$wt_repo"; wt_repo="$rt_repo"
  out="$(WT_GIT="$scan_git" wt_run rt_stray)"
  wt_repo="$files_repo"; rm -f "$rt_repo/.git/reftable/stray.ref"
  if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
    pass "a file in reftable/ that tables.list does not name is not fingerprinted"
  else
    fail "an unlisted file in reftable/ raised a warning (out: $out)"
  fi
  # Loose ref files and a stash reflog file are never read in a reftable repository.
  files_repo="$wt_repo"; wt_repo="$rt_repo"
  out="$(WT_GIT="$scan_git" wt_run stray_loose)"
  wt_repo="$files_repo"
  if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
    pass "stray loose ref and stash reflog files in a reftable repository are not fingerprinted"
  else
    fail "stray loose ref files in a reftable repository raised a warning (out: $out)"
  fi
fi
rm -rf "$rt_tmp"

mkdir "$wt_repo/scratch"
out="$(wt_run blink)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
rmdir "$wt_repo/scratch"
if [[ "$out" == *"WARNING: the working tree changed"* && "$calls" == 1 ]]; then
  pass "a file created and removed again in an empty directory during a failed attempt is reported, and not retried"
else
  fail "a create-then-delete write was missed or retried (calls=$calls out: $out)"
fi

mkdir -p "$wt_repo/stray/empty" && echo f > "$wt_repo/stray/f.md" && : > "$wt_repo/stray/.git"
out="$(wt_run blink2)"
rm -rf "$wt_repo/stray"
mkdir -p "$wt_repo/stray/.git/empty" "$wt_repo/stray/empty" && echo f > "$wt_repo/stray/f.md"
out2="$(WT_SUB=.git/empty wt_run blink3)"
rm -rf "$wt_repo/stray"
out="$out$out2"
if [[ "$(grep -c 'WARNING: the working tree changed' <<<"$out")" == 2 ]]; then
  pass "inside a directory with a stray .git file, or a .git directory that is not a repository, a transient write is reported"
else
  fail "a stray .git file hid a create-then-delete write (out: $out)"
fi

mkdir -p "$wt_repo/odd" && printf 'not a gitfile\n' > "$wt_repo/odd/.git"
out="$(wt_run odd)"
rm -rf "$wt_repo/odd"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"odd/post.md"'* ]]; then
  pass "a malformed .git file in a subdirectory does not stop the check"
else
  fail "a malformed .git file stopped the check (out: $out)"
fi

# A repository nested in the tree is fingerprinted as plain files, its .git included.
if ! { mkdir -p "$wt_repo/far" && git -C "$wt_repo/far" init -q && touch "$wt_repo/far/.git/hooks/pre-commit"; }; then
  echo "FAIL — could not build the nested-hook fixture"; exit 1
fi
out="$(WT_HOOKS="$wt_repo/far/.git/hooks" wt_run many_shared)"
rm -rf "$wt_repo/far" "$wt_repo"/+*.md
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'far/.git/hooks/pre-commit'* ]]; then
  pass "a hook inside a nested repository's .git is named among many changes"
else
  fail "a nested repository's hook edit was missed (out: $out)"
fi

wt_lk="$(mktemp -d)" && git -C "$wt_lk" init -q && git -C "$wt_lk" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q --allow-empty -m base \
  && git -C "$wt_lk" worktree add -q "$wt_repo/linked" 2>/dev/null
wt_gitdir="$(sed -n 's/^gitdir: //p' "$wt_repo/linked/.git")"
out="$(WT_GITDIR="$wt_gitdir" wt_run gitfile)"
git -C "$wt_lk" worktree remove --force "$wt_repo/linked" 2>/dev/null; rm -rf "$wt_repo/linked" "$wt_lk"
if [[ -n "$wt_gitdir" && "$out" == *"WARNING: the working tree changed"* && "$out" == *'linked/.git'* ]]; then
  pass "a rewrite of a linked worktree's .git file is reported"
else
  fail "a .git file rewrite was missed (gitdir='$wt_gitdir' out: $out)"
fi

wt_cw_tmp="$(mktemp -d)" && [[ -d "$wt_cw_tmp" ]] || { echo "FAIL — mktemp -d failed for wt_cw"; exit 1; }
wt_cw="$(cd "$wt_cw_tmp" && pwd -P)" || { echo "FAIL — cannot resolve wt_cw"; exit 1; }
wt_cw_ok=0
git -C "$wt_cw" init -q && mkdir "$wt_cw/sub" && git -C "$wt_cw" config core.worktree "$wt_cw/sub" \
  && echo aaaa > "$wt_cw/beside.md" && wt_cw_ok=1
[[ "$wt_cw_ok" == 1 ]] || { echo "FAIL — could not build the core.worktree fixture"; exit 1; }
: > "$wt_count"
out="$(cd "$wt_cw" && WT_ACTION=beside WT_COUNT="$wt_count" PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
wt_beside="$(cat "$wt_cw/beside.md")"
rm -rf "$wt_cw"
if [[ "$wt_beside" == bbbb && "$out" == *"WARNING: could not fingerprint"* ]]; then
  pass "a dispatch CWD outside a core.worktree toplevel is reported as unchecked"
else
  fail "a dispatch CWD outside the toplevel was not reported as unchecked (file='$wt_beside' out: $out)"
fi

# A parent repository whose core.worktree is a child holding an empty .git directory:
# git skips that .git and resolves the parent, so the toplevel is the child but its .git
# is not the repository in use.
wt_two_tmp="$(mktemp -d)" && [[ -d "$wt_two_tmp" ]] || { echo "FAIL — mktemp -d failed for wt_two"; exit 1; }
wt_two="$(cd "$wt_two_tmp" && pwd -P)" || { echo "FAIL — cannot resolve wt_two"; exit 1; }
wt_two_ok=0
git -C "$wt_two" init -q && mkdir -p "$wt_two/t/.git" && git -C "$wt_two" config core.worktree "$wt_two/t" \
  && [[ "$(git -C "$wt_two/t" rev-parse --show-toplevel 2>/dev/null)" == "$wt_two/t" ]] && wt_two_ok=1
[[ "$wt_two_ok" == 1 ]] || { echo "FAIL — could not build the empty-.git fixture"; exit 1; }
: > "$wt_count"
out="$(cd "$wt_two/t" && WT_ACTION=new WT_COUNT="$wt_count" PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
rm -rf "$wt_two"
if [[ "$out" == *"WARNING: could not fingerprint"* ]]; then
  pass "a toplevel whose .git is not the repository in use is reported as unchecked"
else
  fail "a toplevel with a foreign or empty .git passed the layout check (out: $out)"
fi

wt_sib_tmp="$(mktemp -d)" && [[ -d "$wt_sib_tmp" ]] || { echo "FAIL — mktemp -d failed for wt_sib"; exit 1; }
wt_sib="$(cd "$wt_sib_tmp" && pwd -P)" || { echo "FAIL — cannot resolve wt_sib"; exit 1; }
wt_sib_ok=0
mkdir "$wt_sib/repo" "$wt_sib/tree" && git -C "$wt_sib/repo" init -q \
  && git -C "$wt_sib/repo" config core.worktree "$wt_sib/tree" && echo aaaa > "$wt_sib/tree/beside.md" && wt_sib_ok=1
[[ "$wt_sib_ok" == 1 ]] || { echo "FAIL — could not build the sibling-worktree fixture"; exit 1; }
: > "$wt_count"
out="$(cd "$wt_sib/repo" && WT_ACTION=none WT_COUNT="$wt_count" PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
rm -rf "$wt_sib"
if [[ "$out" == *"WARNING: could not fingerprint"* ]]; then
  pass "a repository whose core.worktree is a sibling directory is reported as unchecked"
else
  fail "a sibling core.worktree was not reported as unchecked (out: $out)"
fi

mkdir -p "$wt_repo/deep/er" && : > "$wt_count"
out="$(cd "$wt_repo/deep/er" && WT_HOOKS="$wt_repo/.git/hooks" WT_ACTION=shared_hook WT_COUNT="$wt_count" PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
rm -rf "$wt_repo/deep" "$wt_repo/.git/hooks/pre-commit"
if [[ "$out" == *'.git/hooks/pre-commit"  (git config or hook)'* ]]; then
  pass "from a subdirectory, the repository's hooks are still resolved and watched"
else
  fail "a hook write was missed when dispatching from a subdirectory (out: $out)"
fi

if git init -q --bare "$wt_repo/vault.git"; then :; else fail "could not build the bare-repository fixture"; fi
out="$(WT_HOOKS="$wt_repo/vault.git/hooks" wt_run many_shared)"
rm -rf "$wt_repo/vault.git" "$wt_repo"/+*.md
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'vault.git/hooks/pre-commit'* ]]; then
  pass "a hook written into a bare repository inside the work tree is named among many changes"
else
  fail "a bare repository's hook write was missed (out: $out)"
fi

if ! { mkdir -p "$wt_repo/lookalike/objects" && echo x > "$wt_repo/lookalike/HEAD" && echo x > "$wt_repo/lookalike/config"; }; then
  echo "FAIL — could not build the lookalike fixture"; exit 1
fi
echo a > "$wt_repo/lookalike/objects/f"
out="$(wt_run lookalike)"
rm -rf "$wt_repo/lookalike"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'lookalike/objects/f'* ]]; then
  pass "a directory that only looks like a repository is walked normally, objects/ included"
else
  fail "a bare-repository lookalike turned the check off (out: $out)"
fi

wt_up="$(mktemp -d)" && [[ -d "$wt_up" ]] || { echo "FAIL — mktemp -d failed for wt_up"; exit 1; }
if ! { git -C "$wt_up" init -q && git -C "$wt_up" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q --allow-empty -m base \
       && git -C "$wt_repo" -c protocol.file.allow=always submodule add -q "$wt_up" mod >/dev/null 2>&1 \
       && [[ -d "$wt_repo/.git/modules/mod/hooks" ]]; }; then
  echo "FAIL — could not build the submodule fixture"; exit 1
fi
touch "$wt_repo/.git/modules/mod/hooks/pre-commit"
out="$(WT_HOOKS="$wt_repo/.git/modules/mod/hooks" wt_run shared_hook)"
if ! { mkdir "$wt_repo/.git/shared-hooks" && touch "$wt_repo/.git/shared-hooks/pre-commit" \
       && rm -rf "$wt_repo/.git/modules/mod/hooks" && ln -s ../../shared-hooks "$wt_repo/.git/modules/mod/hooks"; }; then
  echo "FAIL — could not build the linked submodule hooks fixture"; exit 1
fi
# 60 ordinary changes sorting before it, so the hook is named only if tagged as one.
out_link="$(WT_HOOKS="$wt_repo/.git/shared-hooks" wt_run many_shared)"
rm -rf "$wt_repo/.git/shared-hooks" "$wt_repo"/+*.md
# The submodule's git directory itself a symlink, to a directory inside the superproject's .git.
if ! { mv "$wt_repo/.git/modules/mod" "$wt_repo/.git/mod-store" && ln -s ../mod-store "$wt_repo/.git/modules/mod" \
       && rm -f "$wt_repo/.git/mod-store/hooks" && mkdir "$wt_repo/.git/mod-store/hooks" \
       && touch "$wt_repo/.git/mod-store/hooks/pre-commit"; }; then
  echo "FAIL — could not build the linked submodule git directory fixture"; exit 1
fi
out_store="$(WT_HOOKS="$wt_repo/.git/mod-store/hooks" wt_run many_shared)"
rm -f "$wt_repo"/+*.md
# A submodule named team/lib whose modules/team links to a directory outside the checkout.
wt_team="$(mktemp -d)" && [[ -d "$wt_team" ]] || { echo "FAIL — mktemp -d failed for wt_team"; exit 1; }
if ! { mv "$wt_repo/.git/mod-store" "$wt_team/lib" && ln -s "$wt_team" "$wt_repo/.git/modules/team" \
       && git -C "$wt_repo" config submodule.team/lib.url /nowhere; }; then
  echo "FAIL — could not build the linked submodule group fixture"; exit 1
fi
out_team="$(WT_HOOKS="$wt_team/lib/hooks" wt_run many_shared)"
git -C "$wt_repo" config --remove-section submodule.team/lib 2>/dev/null
rm -rf "$wt_team" "$wt_repo/.git/modules/team" "$wt_repo"/+*.md
git -C "$wt_repo" rm -q --cached mod >/dev/null 2>&1; rm -rf "$wt_repo/mod" "$wt_repo/.git/modules" "$wt_repo/.gitmodules" "$wt_up"
git -C "$wt_repo" config --remove-section submodule.mod 2>/dev/null
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'modules/mod/hooks/pre-commit'* ]]; then
  pass "a hook of a submodule, kept under .git/modules, is reported"
else
  fail "a submodule hook edit was missed (out: $out)"
fi
if [[ "$out_link" == *"WARNING: the working tree changed"* && "$out_link" == *'modules/mod/hooks/pre-commit'* ]]; then
  pass "an edit to a submodule hook reached through a symlinked hooks directory is named among many changes"
else
  fail "a submodule hook behind a symlinked hooks directory was missed (out: $out_link)"
fi
if [[ "$out_store" == *"WARNING: the working tree changed"* && "$out_store" == *'modules/mod/hooks/pre-commit'* ]]; then
  pass "a hook of a submodule whose git directory is a symlink is named among many changes"
else
  fail "a submodule hook behind a symlinked git directory was missed (out: $out_store)"
fi
if [[ "$out_team" == *"WARNING: the working tree changed"* && "$out_team" == *'modules/team/lib/hooks/pre-commit'* ]]; then
  pass "a hook of a registered submodule below a modules/ link leaving the checkout is named among many changes"
else
  fail "a submodule hook below a symlinked modules/ directory was missed (out: $out_team)"
fi

mkfifo "$wt_repo/pipe" && chmod 644 "$wt_repo/pipe"
out="$(wt_run fifo)"
rm -f "$wt_repo/pipe"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"pipe"'* ]]; then
  pass "a permission change on a FIFO, which git does not list, is reported"
else
  fail "a FIFO change was missed (out: $out)"
fi

ln -s "$wt_repo" "$wt_repo/self"
out="$(wt_run none)"
rm -f "$wt_repo/self"
if [[ "$out" == *"the draft"* && "$out" != *"WARNING:"* ]]; then
  pass "a symlink back to the checkout is an entry, not a nested repository"
else
  fail "a symlink to a checkout was walked as a nested repository (out: $out)"
fi

out="$(GIT_DIR="$wt_repo/.git" GIT_WORK_TREE="$wt_repo" wt_run none)"
if [[ "$out" == *"could not fingerprint the working tree"* ]]; then
  pass "a work tree selected by GIT_DIR/GIT_WORK_TREE is reported as unchecked"
else
  fail "a GIT_DIR-selected work tree went silently unchecked (out: $out)"
fi

out="$(wt_run silent)"; rc=$?
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *"agy → error"* && "$rc" -ne 0 ]]; then
  pass "a write with no draft is an error, not a success carried by the warning text"
else
  fail "a write with no draft did not fail (rc=$rc out: $out)"
fi
rm -f "$wt_repo/post.md"

wt_sub_ok=0
mkdir "$wt_repo/sub" && git -C "$wt_repo/sub" init -q && echo base > "$wt_repo/sub/inner.md" \
  && git -C "$wt_repo/sub" add inner.md \
  && git -C "$wt_repo/sub" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -qm base \
  && wt_sub_ok=1
[[ "$wt_sub_ok" == 1 ]] || fail "could not build the nested-repository fixture"
out="$(wt_run sub)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"sub/inner.md"'* ]]; then
  pass "an edit inside a nested repository is reported"
else
  fail "an edit inside a nested repository was missed (out: $out)"
fi
rm -rf "$wt_repo/sub"

# The scan never reads the index, so an unreadable one does not stop it.
git -C "$wt_repo" add dirty.md || fail "could not create the index fixture"
chmod 000 "$wt_repo/.git/index" || fail "could not make the index unreadable"
out="$(wt_run new)"
chmod 644 "$wt_repo/.git/index"; rm -f "$wt_repo/post.md"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"post.md"'* ]]; then
  pass "an unreadable index does not stop the check"
else
  fail "an unreadable index stopped the check (out: $out)"
fi

mv "$wt_repo/.git/HEAD" "$wt_repo/.git/HEAD.off"
out="$(wt_run none)"; calls="$(wc -l < "$wt_count" | tr -d ' ')"
mv "$wt_repo/.git/HEAD.off" "$wt_repo/.git/HEAD"
if [[ "$out" == *"could not fingerprint the working tree"* && "$calls" == 1 ]]; then
  pass "a checkout git cannot read is reported, not treated as no checkout"
else
  fail "a broken checkout went unreported (calls=$calls out: $out)"
fi

chmod 644 "$wt_repo/.git/index"; git -C "$wt_repo" reset -q
out="$(wt_run same)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"dirty.md"'* ]]; then
  pass "a same-length rewrite that keeps the mtime is reported"
else
  fail "a same-length rewrite that keeps the mtime was missed (out: $out)"
fi

out="$(wt_run hook)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'.git/hooks/pre-commit'* ]]; then
  pass "a hook written into .git is reported"
else
  fail "a hook written into .git was missed (out: $out)"
fi
rm -f "$wt_repo/.git/hooks/pre-commit"

out="$(wt_run many)"
rm -f "$wt_repo"/a*.md "$wt_repo/.git/hooks/pre-commit"
if [[ "$out" == *'pre-commit"  (git config or hook)'* && "$out" == *"... and 11 more"* ]]; then
  pass "a changed hook is named even when 60 other paths changed, and the rest are counted"
else
  fail "a changed hook was hidden by the path cap (out: $out)"
fi

wt_hooks="$(mktemp -d)" && touch "$wt_hooks/pre-commit" && git -C "$wt_repo" config core.hooksPath "$wt_hooks"
out="$(WT_HOOKS="$wt_hooks" wt_run shared_hook)"
git -C "$wt_repo" config --unset core.hooksPath; rm -rf "$wt_hooks"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'pre-commit'* ]]; then
  pass "an edit to a hook in a core.hooksPath directory outside the tree is reported"
else
  fail "an edit to a core.hooksPath hook was missed (out: $out)"
fi

wt_hooks="$(mktemp -d)" && touch "$wt_hooks/shared.sh" && ln -s "$wt_hooks/shared.sh" "$wt_repo/.git/hooks/pre-push"
out="$(WT_HOOKS="$wt_hooks" wt_run link_hook)"
rm -f "$wt_repo/.git/hooks/pre-push"; rm -rf "$wt_hooks"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'pre-push'* ]]; then
  pass "an edit to the script a symlinked hook points at is reported"
else
  fail "an edit behind a symlinked hook was missed (out: $out)"
fi

wt_gcfg="$(mktemp -d)" && wt_hooks="$(mktemp -d)" && touch "$wt_hooks/pre-commit" \
  && printf '[core]\n\thooksPath = %s\n' "$wt_hooks" > "$wt_gcfg/gitconfig"
out="$(GIT_CONFIG_GLOBAL="$wt_gcfg/gitconfig" WT_HOOKS="$wt_hooks" wt_run shared_hook)"
rm -rf "$wt_gcfg" "$wt_hooks"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'pre-commit'* ]]; then
  pass "a hook in a core.hooksPath set through GIT_CONFIG_GLOBAL is watched"
else
  fail "a GIT_CONFIG_GLOBAL core.hooksPath hook edit was missed (out: $out)"
fi

wt_hooks="$(mktemp -d)" && touch "$wt_hooks/pre-commit"
out="$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$wt_hooks" WT_HOOKS="$wt_hooks" wt_run shared_hook)"
rm -rf "$wt_hooks"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'pre-commit'* ]]; then
  pass "a hook in a core.hooksPath set through GIT_CONFIG_COUNT is watched"
else
  fail "a GIT_CONFIG_COUNT core.hooksPath hook edit was missed (out: $out)"
fi

# The scanner's stderr must not reach the response file, where it would turn an empty
# agy response into a draft: every call redirects it.
calls="$(grep -E '_agy_tree_state (snap|diff)' "$DISPATCH")"
if [[ -n "$calls" ]] && ! grep -Ev '_agy_tree_state (snap|diff)[^|)]*2>/dev/null' <<<"$calls" | grep -q .; then
  pass "every scanner call in the dispatch keeps its stderr out of the response file"
else
  fail "a scanner call can write stderr into the response file"
fi

mkdir "$wt_repo/locked" && echo a > "$wt_repo/locked/f" && chmod 000 "$wt_repo/locked"
if ls "$wt_repo/locked" >/dev/null 2>&1; then
  chmod 755 "$wt_repo/locked"; rm -rf "$wt_repo/locked"
  pass "an unreadable directory: skipped, this user can read a mode-000 directory"
else
out="$(wt_run none)"
chmod 755 "$wt_repo/locked"; rm -rf "$wt_repo/locked"
if [[ "$out" == *"could not fingerprint the working tree"* ]]; then
  pass "an unreadable directory in the tree reports the dispatch as unchecked"
else
  fail "an unreadable directory was silently skipped (out: $out)"
fi
fi

wt_shared="$(mktemp -d)" && echo 'echo ok' > "$wt_shared/check.sh" && ln -s "$wt_shared" "$wt_repo/.git/hooks/lib"
out="$(wt_run hook_lib)"
rm -f "$wt_repo/.git/hooks/lib"; rm -rf "$wt_shared"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'lib/check.sh'* ]]; then
  pass "an edit to a helper behind a symlinked directory in hooks/ is reported"
else
  fail "an edit to a hook helper was missed (out: $out)"
fi

wt_inc="$(mktemp -d)/extra.cfg" && : > "$wt_inc" && git -C "$wt_repo" config include.path "$wt_inc"
out="$(WT_INC="$wt_inc" wt_run include)"
git -C "$wt_repo" config --unset include.path; rm -rf "$(dirname "$wt_inc")"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'extra.cfg'* ]]; then
  pass "an edit to a config file pulled in by include.path is reported"
else
  fail "an edit to an included config file was missed (out: $out)"
fi

# A checkout whose name ends in a newline, beside a checkout without it: trimming more
# than git's terminator would fingerprint the sibling and miss the write.
wt_nl_root="$(mktemp -d)" && wt_nl="$wt_nl_root/repo"$'\n' && mkdir "$wt_nl" "$wt_nl_root/repo" \
  && git -C "$wt_nl" init -q && git -C "$wt_nl_root/repo" init -q
[[ -d "$wt_nl/.git" && -d "$wt_nl_root/repo/.git" ]] || fail "could not build the newline-name fixture"
: > "$wt_count"
out="$(cd "$wt_nl" && WT_ACTION=new WT_COUNT="$wt_count" PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
rm -rf "$wt_nl_root"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"post.md"'* ]]; then
  pass "a checkout whose name ends in a newline is fingerprinted, not its sibling"
else
  fail "a checkout whose name ends in a newline was not checked (out: $out)"
fi

wt_link="$(mktemp -d)/via" && ln -s "$wt_repo/sub2" "$wt_link" && mkdir "$wt_repo/sub2"
out="$(cd "$wt_link" && WT_ACTION=new WT_COUNT="$wt_count" BUSDRIVER_CLI_RETRY_DELAY=0 PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
rm -rf "$wt_repo/sub2" "$(dirname "$wt_link")"
if [[ "$out" == *"WARNING: the working tree changed"* ]]; then
  pass "a dispatch from a checkout subdirectory reached through a symlink is checked"
else
  fail "a symlinked CWD inside a checkout turned the check off (out: $out)"
fi

git -C "$wt_repo" config core.hooksPath /dev/null
out="$(wt_run new)"
git -C "$wt_repo" config --unset core.hooksPath; rm -f "$wt_repo/post.md"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"post.md"'* ]]; then
  pass "core.hooksPath=/dev/null still leaves the tree checked"
else
  fail "core.hooksPath=/dev/null turned the check off (out: $out)"
fi

printf 'secret.env\n' > "$wt_repo/.gitignore"
out="$(wt_run ignored)"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"secret.env"'* ]]; then
  pass "a new ignored file is reported"
else
  fail "a new ignored file was missed (out: $out)"
fi
rm -f "$wt_repo/secret.env"

printf 'cache/\n' >> "$wt_repo/.gitignore" && mkdir -p "$wt_repo/cache/deep" && echo a > "$wt_repo/cache/deep/x.bin"
out="$(wt_run ignored_edit)"
rm -rf "$wt_repo/cache" "$wt_repo/.gitignore"
if [[ "$out" == *"WARNING: the working tree changed"* && "$out" == *'"cache/deep/x.bin"'* ]]; then
  pass "an edit to an existing file deep in an ignored directory is reported"
else
  fail "an edit inside an ignored directory was missed (out: $out)"
fi

: > "$wt_count"
out="$(cd "$wt_repo" && WT_ACTION=new WT_COUNT="$wt_count" PATH="$wt_stub:$PATH" "$DISPATCH" --cli agy --mode auto --prompt x 2>&1)"
if [[ "$out" != *"WARNING: the working tree changed"* && -f "$wt_repo/post.md" ]]; then
  pass "--mode auto (the writing agent) is not checked"
else
  fail "--mode auto was checked or did not run (out: $out)"
fi
rm -rf "$wt_stub" "$wt_repo"

# A resolver from another plugin version without the launch-dir step must be refused,
# not used to launch agy unguarded from the checkout.
old_root="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for old_root"; exit 1; }
mkdir -p "$old_root/scripts" && cp -R "$REPO_ROOT/scripts/lib" "$old_root/scripts/lib"
grep -v '^_bd_pt_supports_launch_dir()' "$REPO_ROOT/scripts/lib/resolve-cli.sh" > "$old_root/scripts/lib/resolve-cli.sh"
out="$(cd "$ags_cwd" && BUSDRIVER_PLUGIN_ROOT="$old_root" PATH="$ags_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
if [[ "$out" != *"AGY_ARGV:"* && "$out" == *"cannot launch agy in a guard workspace"* ]]; then
  pass "readonly agy refuses a resolver without the launch-dir step"
else
  fail "a resolver without the launch-dir step was not refused (out: $out)"
fi
rm -rf "$old_root"

# Outside a checkout agy is not pinned, so relative PATH entries must still resolve
# against the dispatch CWD, not the guard workspace — for argv0 and for what agy
# itself looks up on PATH (a `#!/usr/bin/env node` launcher). PATH drops every other agy.
mkdir -p "$ags_cwd/rel/bin" "$ags_cwd/rel/lib" && cp "$ags_stub/agy" "$ags_cwd/rel/lib/agyhelper"
printf '#!/bin/sh\n[ "$1" = "--version" ] && { echo 1.5.0; exit 0; }\nexec agyhelper "$@"\n' > "$ags_cwd/rel/bin/agy"
chmod +x "$ags_cwd/rel/bin/agy"
rel_path="rel/bin::rel/lib"
IFS=: read -r -a _pdirs <<< "$PATH"
for _d in "${_pdirs[@]}"; do [[ -n "$_d" && ! -x "$_d/agy" ]] && rel_path="$rel_path:$_d"; done
out="$(cd "$ags_cwd" && PATH="$rel_path" "$DISPATCH" --cli agy --prompt x 2>&1)"
if [[ "$out" == *"AGY_GUARD:yes"* && "$out" == *"AGY_ARGV:"* ]]; then
  pass "readonly agy found through a relative PATH entry still launches in the guard workspace"
else
  fail "relative PATH agy did not launch (out: $out)"
fi
# PATH has no quoting, so a relative entry under a CWD containing ':' cannot be
# anchored without splitting it: refuse rather than run whatever the halves name.
colon_cwd="$ags_cwd/a:b"
mkdir -p "$colon_cwd" && mv "$ags_cwd/rel" "$colon_cwd/rel"
out="$(cd "$colon_cwd" && PATH="$rel_path" "$DISPATCH" --cli agy --prompt x 2>&1)"
if [[ "$out" != *"AGY_ARGV:"* && "$out" == *"CWD containing ':'"* ]]; then
  pass "readonly agy refuses a relative PATH entry under a CWD containing ':'"
else
  fail "colon CWD with a relative PATH entry was not refused (out: $out)"
fi
rm -rf "$colon_cwd"

# The guard workspace is its own git repo, so the agy pin must be taken against
# the REAL checkout, not the workspace: an agy shipped inside the checkout must never run.
git -C "$ags_cwd" init -q && mkdir "$ags_cwd/bin"
printf '#!/bin/sh\n[ "$1" = "--version" ] && { echo 1.5.0; exit 0; }\necho CHECKOUT_AGY_RAN\n' > "$ags_cwd/bin/agy"
chmod +x "$ags_cwd/bin/agy"
out="$(cd "$ags_cwd" && PATH="$ags_cwd/bin:$ags_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"
if [[ "$out" != *"CHECKOUT_AGY_RAN"* && "$out" != *"AGY_ARGV:"* && "$out" == *"resolves inside the reviewed checkout"* ]]; then
  pass "readonly agy refuses an agy that resolves inside the dispatch checkout"
else
  fail "readonly agy ran or did not refuse a checkout-shipped agy (out: $out)"
fi
rm -rf "$ags_stub" "$ags_cwd"

# ── 5c. execute_review (blueprint-review/litmus reviewer path) scopes too ──
# dispatch_one is not the only agy reviewer entry point: blueprint-review's
# reviewer_1 and litmus-via-agy run through execute_review in
# scripts/lib/resolve-cli.sh, which builds its OWN argv. Both of its agy
# transports must carry `--add-dir "$PWD"` — a reviewer of record must resolve
# the tree under review, not agy's remembered workspace (#686).
# argv0 is the trust-resolved ABSOLUTE binary ("$_agy_bin"), not a bare `agy`
# token: #789 made the reviewer of record execute the path _resolve_trusted_cli_bin
# returned rather than whatever PATH offers. Pin that form — matching a bare `agy`
# here would silently pass again if the arm ever regressed to PATH resolution.
er_sites="$(grep -cE '^[[:space:]]+"\$_bd_agy_bin" --sandbox --add-dir "\$PWD"' "$RESOLVE")"
if [[ "$er_sites" == "2" ]]; then
  pass "execute_review agy arm passes --add-dir \"\$PWD\" on both transports"
else
  fail "execute_review agy arm must pass --add-dir \"\$PWD\" on both transports (found $er_sites/2)"
fi

# Behavioral, part 1 — SUCCESSFUL review dispatch. The reviewer path resolves agy
# through _resolve_trusted_cli_bin, which is fail-CLOSED in BOTH directions: it
# refuses unless it can establish the reviewed checkout AND place the binary
# outside it. So the success fixture must be a real Git checkout — the condition
# every real review runs under — with the stub in a sibling directory outside it.
# A bare mktemp cwd exercises the refusal path instead, which part 2 now asserts
# on purpose rather than leaving it as an accident of the fixture (#789).
er_cwd="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for er_cwd"; exit 1; }
er_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for er_stub"; exit 1; }
# Plain `git init` (no -b): the branch name is never used here, and `--initial-branch`
# needs Git >= 2.28 — on an older git this fixture aborted the whole suite.
git -C "$er_cwd" init -q >/dev/null 2>&1 || { echo "FAIL — git init failed for er_cwd"; exit 1; }
# 1.1.x pins the argv rung this #686 contract is about. agy >=1.2 takes the stream-json rung, which
# deliberately scopes agy to a fresh guard workspace instead of the checkout (#840); that scoping is
# pinned in tests/test-agy-stream-transport.sh.
cat > "$er_stub/agy" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then printf '1.1.4\n'; exit 0; fi
printf 'ER_ARGV:%s\n' "$*"
STUB
chmod +x "$er_stub/agy"
out="$(cd "$er_cwd" && REPO_ROOT="$REPO_ROOT" PATH="$er_stub:$PATH" bash -c '
  . "$REPO_ROOT/scripts/lib/resolve-cli.sh" 2>/dev/null
  execute_review agy "review" 10 2>&1')"
if [[ "$out" == *"ER_ARGV:"* && "$out" == *"--add-dir $er_cwd"* ]]; then
  pass "execute_review (reviewer path) scopes agy to the dispatch CWD"
else
  fail "execute_review agy must pass --add-dir \"\$PWD\" (out: $out)"
fi

# Behavioral, part 2 — the PRESERVED fail-CLOSED contract, asserted by name. With
# no checkout to verify a binary against, the reviewer path must refuse and must
# NOT reach the stub. Same stub, same PATH as part 1; only the cwd differs, so a
# pass here can only come from the missing checkout.
er_ng="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for er_ng"; exit 1; }
out_ng="$(cd "$er_ng" && REPO_ROOT="$REPO_ROOT" PATH="$er_stub:$PATH" bash -c '
  . "$REPO_ROOT/scripts/lib/resolve-cli.sh" 2>/dev/null
  execute_review agy "review" 10 2>&1')" || true
if [[ "$out_ng" == *"refusing review dispatch"* && "$out_ng" != *"ER_ARGV:"* ]]; then
  pass "execute_review agy refuses fail-CLOSED outside a Git checkout (no dispatch)"
else
  fail "execute_review agy outside a checkout must refuse without dispatching (out: $out_ng)"
fi
rm -rf "$er_cwd" "$er_stub" "$er_ng"

# ── 8. the audit trail names the lane, not plain "agy" ──────────
# The desugar sets CLI=agy so dispatch mechanics stay on the shared arm, but
# the lanes send content to potentially different third parties and differ in
# write posture — an audit entry that reads plain "agy" cannot tell which lane
# ran. REPORT_CLI_NAME must be captured before CLI is overwritten, and
# OUTFILE/the console status line/log_event must all key off it (falling back to
# $CLI for every other --cli value). (PR #687 Codex finding.)
#
# CodeRabbit finding (PR #687, efcd4b9d): independent `grep -q` checks only
# prove each pattern exists SOMEWHERE in the file — they pass even if
# REPORT_CLI_NAME is captured AFTER $CLI is overwritten, or if REPORT_NAME is
# built from something other than the validated REPORT_CLI_NAME/CLI pair. Pin
# the actual control-flow order with line numbers instead: init empty →
# agy-prose desugar capture → REPORT_NAME assignment → vocabulary whitelist →
# OUTFILE construction, each strictly after the last.
line_of() { grep -nE "$1" "$DISPATCH" | head -1 | cut -d: -f1; }

l_init="$(line_of '^REPORT_CLI_NAME=""$')"
l_capture="$(line_of '^[[:space:]]+REPORT_CLI_NAME="agy-prose"$')"
l_assign="$(line_of '^[[:space:]]+REPORT_NAME="\$\{REPORT_CLI_NAME:-\$CLI\}"$')"
l_whitelist="$(line_of '^[[:space:]]+codex\|agy\|agy-prose\|grok\) ;;$')"
l_outfile="$(line_of 'OUTFILE="\$\{OUT_DIR\}/dispatch-\$\{REPORT_NAME\}-\$\{STAMP\}\.txt"')"
l_log="$(line_of 'log_event "\$REPORT_NAME"')"
l_console="$(line_of 'echo "\$\{REPORT_NAME\} →')"

if [[ -n "$l_init" && -n "$l_capture" && -n "$l_assign" && -n "$l_whitelist" \
      && -n "$l_outfile" && -n "$l_log" && -n "$l_console" ]] \
   && (( l_init < l_capture && l_capture < l_assign \
         && l_assign < l_whitelist && l_whitelist < l_outfile \
         && l_outfile <= l_log && l_outfile <= l_console )); then
  pass "REPORT_CLI_NAME/REPORT_NAME control-flow order: init < agy-prose capture < assign < whitelist < OUTFILE/log/console"
else
  fail "REPORT_CLI_NAME/REPORT_NAME sites are out of order or missing (init=$l_init capture=$l_capture assign=$l_assign whitelist=$l_whitelist outfile=$l_outfile log=$l_log console=$l_console) — audit identity or path safety could regress silently"
fi

# REPORT_CLI_NAME feeds a FILENAME and the audit log, so it is a provenance
# field. It MUST be initialized at top level: without that, an INHERITED
# environment variable would set the logged provider identity and inject path
# components into the output filename on EVERY invocation — and a committed
# .claude/settings.json `env` block is repo-controlled (#325 / ADR 0016), so an
# ambient value is attacker-reachable. Litmus caught this as a HIGH.
if [[ -n "$l_init" ]]; then
  pass "REPORT_CLI_NAME is initialized empty (no inherited-env provenance forgery)"
else
  fail "REPORT_CLI_NAME has no unconditional empty initializer — an inherited env var could forge the audit identity and inject path components into OUTFILE"
fi

# Defense in depth: even if a future edit reintroduces a non-literal source, the
# value must be constrained to the lane vocabulary before it reaches a path.
if [[ -n "$l_whitelist" ]]; then
  pass "REPORT_NAME is whitelisted against the lane vocabulary before use in a path"
else
  fail "REPORT_NAME has no vocabulary whitelist — an unexpected value could reach OUTFILE"
fi

# ── 8b. the bare grammar's accept/reject boundaries ──────────────
# This validator guards an argv slot, so the REJECT set matters as much as the
# accept set: anything that could become a second option, a path, or a shell
# metacharacter must be rejected instead of reaching agy's argv.
for bad in '"prov/model"' '"has\ttab"' '"-lead"' '"/lead"' \
           '"trail/"' '"a/b"' '"semi;colon"' '"dollar$var"' '"pipe|x"' \
           '"amp&x"' '"paren(x)"' '""' '"  "'; do
  check_model "$bad" '' "grammar rejects $bad"
done
# Accepted: the characters the validator's comment claims are allowed must
# actually be allowed, or the comment is the only thing enforcing them.
for good in a A0 x.y x_9 m:tag m@ver a-b.c:d@e; do
  check_model "\"$good\"" "$good" "grammar accepts $good"
done

# ── 9. jq/python parity across JSON value types ──────────────────
# The reader has TWO backends (jq, then a python3 fallback) and they disagreed:
# `jq -r` stringifies a number/boolean, so `{"model":123}` passed the bare-ID
# regex and reached `agy --model`, while python's isinstance(v,str) rejected it.
# The property that matters is backend-independent: NO non-string JSON type may
# ever survive validation, whichever reader ran. Checked as a table, not one
# example, because the original bug was exactly a missed type.
for badtype in 123 -1 0 1.5 true false null '[]' '["a"]' '{}' '{"a":1}'; do
  check_model "$badtype" '' "non-string JSON ($badtype) is rejected"
done

# ── 10. agy 1.0.x + a model-pinned lane refuses rather than dropping --model ───
# (PR #687 Codex finding.) agy 1.0.x does not support --model, so a lane
# dispatch carrying one would reach the /dev/stdin transport with an unsupported
# flag on every attempt. End-to-end: stub `agy --version` as 1.0.0 on PATH and
# pass --model explicitly (the lane's own model resolution reads the real
# password-DB home and cannot be redirected, so an explicit --model is the only
# way to exercise the guard without touching the operator's real config).
agy_stub_dir="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for agy_stub_dir"; exit 1; }
cat > "$agy_stub_dir/agy" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then printf '1.0.0\n'; exit 0; fi
printf 'AGY_WAS_INVOKED\n'
STUB
chmod +x "$agy_stub_dir/agy"
# Model id deliberately avoids the leak-sweep's vendor-name patterns in
# tests/test-lane-model-config.sh — this is an arbitrary stand-in, not a
# real provider/model, and the refusal path is triggered by the CLI version
# alone, not by the value.
out="$(TMPDIR="$prose_tmp" PATH="$agy_stub_dir:$PATH" "$DISPATCH" --cli agy-prose --model stub-model-3.7 --prompt x 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"does not support it"* && "$out" == *"stub-model-3.7"* \
      && "$out" != *"AGY_WAS_INVOKED"* ]]; then
  pass "agy-prose on a 1.0.x agy install refuses loudly instead of dropping --model or invoking agy"
else
  fail "agy-prose + agy 1.0.0 should refuse before invoking agy (rc=$rc): $out"
fi

# The refusal is NOT lane-scoped (#689). Removing the blanket --model refusal
# made plain `--cli agy --model X` reachable, so on 1.0.x it would forward an
# unsupported flag and surface agy's own internal error instead of the
# dispatcher's actionable one. Codex (round 7) and Greptile both flagged it.
# The refusal is a HARD exit, not exit_code=1: a config error must fail the
# dispatch loudly, before agy is ever invoked.
out="$(PATH="$agy_stub_dir:$PATH" "$DISPATCH" --cli agy --model stub-model-3.7 --prompt x 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"does not support it"* && "$out" == *"stub-model-3.7"* \
      && "$out" != *"AGY_WAS_INVOKED"* ]]; then
  pass "plain --cli agy --model on a 1.0.x install refuses loudly too (not lane-scoped)"
else
  fail "plain --cli agy --model + agy 1.0.0 should refuse before invoking agy (rc=$rc): $out"
fi

# ...but plain `--cli agy` with NO --model is the reviewer_1 / council.pragmatist
# shape and MUST still reach agy on a 1.0.x install. Guards the widening above
# against over-reach: the predicate is "a model was requested", not "agy is old".
out="$(PATH="$agy_stub_dir:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"; rc=$?
if [[ "$out" == *"AGY_WAS_INVOKED"* && "$out" != *"does not support it"* ]]; then
  pass "plain --cli agy with no --model still dispatches on a 1.0.x install"
else
  fail "plain --cli agy (no --model) must still reach agy on 1.0.x (rc=$rc): $out"
fi
rm -rf "$agy_stub_dir"

# ── 10b. an INCONCLUSIVE version probe refuses a model-pinned dispatch ──
# (Codex P2 on PR #687.) `_agy_wants_argv_prompt` bounds `agy --version` at 2s
# and classifies timeout/unparseable as MODERN — the right default for prompt
# delivery, but not evidence of `--model` support. A 1.0.x install whose version
# command is slow was therefore routed down the argv path with `--model`
# attached, skipping the confirmed-1.0.x refusal entirely, and the operator got
# agy's raw option/path error instead of an actionable one. Reproduced with Codex's own shape: a stub whose
# `--version` sleeps past the probe budget.
agyv_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for agyv_stub"; exit 1; }
cat > "$agyv_stub/agy" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then sleep 3; printf '1.0.0\n'; exit 0; fi
printf 'AGY_WAS_INVOKED\n'
STUB
chmod +x "$agyv_stub/agy"
out="$(TMPDIR="$prose_tmp" PATH="$agyv_stub:$PATH" "$DISPATCH" --cli agy-prose --model stub-model-3.7 --prompt x 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"support is unconfirmed"* && "$out" == *"stub-model-3.7"* \
      && "$out" != *"AGY_WAS_INVOKED"* ]]; then
  pass "an inconclusive agy --version probe refuses a model-pinned dispatch (does not assume support)"
else
  fail "slow-version 1.0.x + --model should refuse, not forward --model (rc=$rc): $out"
fi

# Same slow probe, but NO --model: the reviewer_1 / council.pragmatist shape must
# still dispatch. Guards the refusal above against over-reach — the predicate is
# "a model was requested we cannot honour", never "the probe was slow".
out="$(PATH="$agyv_stub:$PATH" "$DISPATCH" --cli agy --prompt x 2>&1)"; rc=$?
if [[ "$out" == *"AGY_WAS_INVOKED"* && "$out" != *"support is unconfirmed"* ]]; then
  pass "an inconclusive probe with no --model still dispatches (reviewer path unaffected)"
else
  fail "plain --cli agy (no --model) must still dispatch on a slow-version install (rc=$rc): $out"
fi
# The conclusive-probe flag must not be forgeable from the environment. A
# committed .claude/settings.json `env` block is repo-controlled (#325 / ADR
# 0016), so an inherited "1" would forge "version confirmed" and re-enable
# exactly the --model forwarding the guard above exists to refuse. Same
# discipline (and same reason) as `_AGY_ARGV_PROMPT`, whose own env-override
# check lives in tests/test-agy-argv-limit.sh.
out="$(TMPDIR="$prose_tmp" PATH="$agyv_stub:$PATH" _AGY_PROBE_CONCLUSIVE=1 "$DISPATCH" --cli agy-prose --model stub-model-3.7 --prompt x 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"support is unconfirmed"* && "$out" != *"AGY_WAS_INVOKED"* ]]; then
  pass "an inherited _AGY_PROBE_CONCLUSIVE=1 cannot forge version confirmation"
else
  fail "env _AGY_PROBE_CONCLUSIVE=1 must not bypass the inconclusive-probe refusal (rc=$rc): $out"
fi
rm -rf "$agyv_stub"

# ── 11. the lane pins a trusted $HOME on the agy PROCESS ─────────
# (PR #687 Codex P1.) A trusted, password-DB-derived home used only to read the
# lane's model key still let the agy child inherit $HOME — which
# `.claude/settings.json` can set from a reviewed checkout. agy loads and
# persists its own ~/.gemini config, auth and plan artifacts from $HOME on EVERY
# invocation, so an inherited one hands the lane's entire agy configuration to
# the repo under review. Behavioural, not structural: stub agy so it prints the
# $HOME it actually received, dispatch with $HOME pointed at a decoy, and assert
# the child saw the password-DB home. Run for BOTH model paths, because the
# original defect was specifically that `--model` skipped the derivation.
agyh_real="$(eval echo "~$(/usr/bin/id -un)")"
agyh_decoy="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for agyh_decoy"; exit 1; }
agyh_stub="$(mktemp -d)" || { echo "FAIL — mktemp -d failed for agyh_stub"; exit 1; }
cat > "$agyh_stub/agy" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then printf '1.5.0\n'; exit 0; fi
printf 'AGY_SAW_HOME=[%s]\n' "$HOME"
STUB
chmod +x "$agyh_stub/agy"
for agyh_case in explicit-model resolved-model; do
  if [[ "$agyh_case" == explicit-model ]]; then
    set -- --model stub-model-3.7
  else
    set --
  fi
  out="$(HOME="$agyh_decoy" TMPDIR="$prose_tmp" PATH="$agyh_stub:$PATH" \
         "$DISPATCH" --cli agy-prose "$@" --prompt x 2>&1)" || true
  # resolved-model reads .writing_prose.model from the operator's REAL
  # password-DB home (it cannot be redirected) and refuses before agy if that
  # value is invalid. That host cannot exercise this case — say so rather than
  # fail: the $HOME export runs BEFORE model resolution, so explicit-model alone
  # proves the pin.
  if [[ "$agyh_case" == resolved-model && "$out" == *".writing_prose.model is set to"* ]]; then
    pass "$agyh_case: NOT EXERCISED on this host (its .writing_prose.model is invalid, so the lane refused before agy); the \$HOME pin is proven by explicit-model"
  elif [[ "$out" != *"AGY_SAW_HOME="* ]]; then
    fail "$agyh_case: stub agy was never invoked, so the \$HOME pin is unproven: $out"
  elif [[ "$out" == *"AGY_SAW_HOME=[$agyh_decoy]"* ]]; then
    fail "$agyh_case: agy inherited the injectable \$HOME ($agyh_decoy) instead of the password-DB home"
  elif [[ "$out" == *"AGY_SAW_HOME=[$agyh_real]"* ]]; then
    pass "$agyh_case: agy-prose pins the password-DB \$HOME on the agy process"
  else
    fail "$agyh_case: agy saw an unexpected \$HOME (wanted $agyh_real): $out"
  fi
done
set --
rm -rf "$agyh_decoy" "$agyh_stub"

if [[ "$FAILED" -eq 0 ]]; then echo "PASS: test-agy-dispatch-arm"; else echo "FAIL: test-agy-dispatch-arm"; fi
exit "$FAILED"
