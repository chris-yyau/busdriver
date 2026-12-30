#!/usr/bin/env bash
# tests/test-litmus-pr-ceiling-1259.sh — the PR-mode ceiling counts per branch, across the
# lineages that fix commits and --force open (#1259).
#
# Drives the real init-review-loop.sh and run-review-loop.sh in throwaway repos. Earlier PR
# lineages are seeded as ledger records shaped like the scripts' own; the run under test uses a
# mock codex that records each review dispatch and fails, so no provider is contacted.
#
# LITMUS_1259_SRC=<tree> runs the suite against another copy of the scripts (shows it fails
# before the fix).
#
# shellcheck disable=SC2016,SC2034,SC2119,SC2120  # check expressions are eval'd; locals are read there; RUN_* forward optional args
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${LITMUS_1259_SRC:-$REPO_ROOT}"
PASS=0; FAIL=0
ok()  { printf "  PASS  %s\n" "$1"; PASS=$((PASS + 1)); }
bad() { printf "  FAIL  %s\n" "$1"; FAIL=$((FAIL + 1)); [ -s "${S:-}/.mock/run.log" ] && tail -n 8 "$S/.mock/run.log" | sed 's/^/        | /'; return 0; }
check() { if eval "$2"; then ok "$1"; else bad "$1  [$2]"; fi; }

ROOT=$(mktemp -d) || exit 1
[ -d "$ROOT" ] || exit 1
trap 'cd /; rm -rf "$ROOT"' EXIT

new_sandbox() {
    S=$(mktemp -d "$ROOT/sb.XXXXXX") || exit 1
    [ -d "$S" ] || exit 1
    cd "$S" || exit 1
    git init -q -b main .; git config user.email t@t.com; git config user.name t; git config commit.gpgsign false
    mkdir -p .claude .mock skills/litmus/scripts/lib skills/blueprint-review/scripts/lib scripts/lib
    cp -r "$SRC"/skills/litmus/scripts/. skills/litmus/scripts/
    cp -r "$SRC"/scripts/lib/. scripts/lib/
    cp "$SRC/skills/blueprint-review/scripts/lib/extract_review_json.py" skills/blueprint-review/scripts/lib/
    echo base > seed.txt; git add seed.txt; git commit -q -m seed
    echo "test content" > test_target.txt; git add test_target.txt; git commit -q -m target
    git update-ref refs/remotes/origin/main "$(git rev-parse HEAD~1)"
    git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
    mkdir -p "$S.bin"
    # Every review dispatch is recorded; version probes are not reviews.
    # The mocks find the sandbox from their own path ($S.bin/x), so no path is spliced into their source.
    printf '#!/bin/sh\necho "call $1" >> "${0%%.bin/*}/.mock/calls"\nexit 1\n' > "$S.bin/codex"
    printf '#!/bin/sh\ncat >/dev/null; echo "call $1" >> "${0%%.bin/*}/.mock/calls"\n[ "$1" = --version ] && exit 0\nprintf "%%s\\n" "{\\"status\\":\\"PASS\\",\\"issues\\":[]}"\n' > "$S.bin/agy"
    chmod +x "$S.bin/codex" "$S.bin/agy"
    # An in-tree node is refused as a runtime (#803), so the codex arm skips the operator's
    # companion and reaches the stub above: reviews() then counts real dispatches.
    printf '#!/bin/sh\nexit 127\n' > .mock/node; chmod +x .mock/node
}
INIT() { PATH="$S.bin:$PATH" bash "$S/skills/litmus/scripts/init-review-loop.sh" "$@"; }
RUN_PR() {
    PATH="$S/.mock:$S.bin:$PATH" BUSDRIVER_REVIEW_CLI=codex LITMUS_CODEX_RETRIES=1 CLAUDE_PLUGIN_ROOT="$S" LITMUS_SKIP_SAST=1 \
    LITMUS_SKIP_CONTEXT=1 LITMUS_SKIP_MARKDOWN=1 LITMUS_DOCS_CONTEXT=0 LITMUS_SHORTCIRCUIT_DISABLED=1 \
    bash "$S/skills/litmus/scripts/run-review-loop.sh" "$@" >> "$S/.mock/run.log" 2>&1
}
RUN_COMMIT() {
    PATH="$S.bin:$PATH" BUSDRIVER_REVIEW_CLI=agy CLAUDE_PLUGIN_ROOT="$S" LITMUS_SKIP_SAST=1 \
    LITMUS_SKIP_CONTEXT=1 LITMUS_SKIP_MARKDOWN=1 LITMUS_DOCS_CONTEXT=0 LITMUS_SHORTCIRCUIT_DISABLED=1 \
    bash "$S/skills/litmus/scripts/run-review-loop.sh" "$@" >> "$S/.mock/run.log" 2>&1
}
LIB() { bash -c 'source "$0"; "$@"' "$S/skills/litmus/scripts/lib/iteration-history.sh" "$@"; }
fm() { grep -E "^$1:" .claude/litmus-state.md 2>/dev/null | head -1 | sed -E "s/^$1:[[:space:]]*//; s/\"//g"; }
LEDGER=.claude/litmus-lineage.local.jsonl
# Byte-identity checks compare digests. A failed digest prints a value unique to that call, so two
# failures can never compare equal and pass a check vacuously.
if command -v shasum >/dev/null 2>&1; then _SHA() { shasum -a 256; }; else _SHA() { sha256sum; }; fi
# fsum [file]: a file that is missing or unreadable is a failed digest too.
fsum() {
    local d=""
    if [ "$#" = 0 ]; then d=$(_SHA 2>/dev/null | cut -d' ' -f1) || d=""
    elif [ -f "$1" ] && [ -r "$1" ]; then d=$(_SHA < "$1" 2>/dev/null | cut -d' ' -f1) || d=""
    fi
    [ "${#d}" = 64 ] || d="digest-failed-$RANDOM$RANDOM-$$-$(date +%s%N)"
    printf '%s\n' "$d"
}
LKEY() { printf '%s@%s\n' "$(git rev-list --max-parents=0 HEAD | sort | head -1)" "$(git symbolic-ref --short HEAD)"; }
# A review was dispatched for the cycle under test: the run charged it an attempt AND the reviewer ran.
dispatched() { [ "$(LIB ledger_query cycle_attempts "$CUR")" -ge 1 ] && [ "$(reviews)" -ge 1 ]; }
reviews() { local n; n=$(grep -vc -- ' --version$' .mock/calls 2>/dev/null) || true; echo "${n:-0}"; }
events() { local n; n=$(grep -c '"litmus-pr-branch-cap"' .claude/bypass-log.jsonl 2>/dev/null) || true; echo "${n:-0}"; }
# seed <key> <mode> <attempts> <ceiling> [close: commit|pr_dual|pr_fast|none] — one earlier lineage
# whose cycle FAILed <attempts> times. close=commit retires it into commit mode and completes that
# with a commit review (the fix-commit path); pr_dual/pr_fast complete it as a passed PR review.
seed() {
    python3 - "$@" <<'PY'
import json, secrets, sys
key, mode, n, ceil = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
close = sys.argv[5] if len(sys.argv) > 5 else "none"
L, C = secrets.token_hex(8), secrets.token_hex(16)
fp = "f" * 32
recs = [{"event": "open", "lineage_id": L, "cycle_id": C, "review_mode": mode, "max_iterations": ceil, "lineage_key": key}]
for i in range(1, n + 1):
    recs.append({"event": "attempt", "lineage_id": L, "cycle_id": C, "iteration": i})
    last = close in ("pr_dual", "pr_fast") and i == n
    recs.append({"event": "verdict", "lineage_id": L, "cycle_id": C, "status": "pass" if last else "fail",
                 "settles_seq": i, "fingerprint": fp, "review_mode": mode})
if close in ("pr_dual", "pr_fast"):
    recs.append({"event": "pass", "lineage_id": L, "cycle_id": C, "review_basis": close})
elif close == "commit":
    D = secrets.token_hex(16)
    recs.append({"event": "retire", "lineage_id": L, "cycle_id": C, "successor_cycle_id": D, "target_mode": "commit",
                 "max_iterations": ceil, "iteration": n + 1, "lineage_key": key, "reviewed_diff_hash": "unobtainable"})
    recs.append({"event": "attempt", "lineage_id": L, "cycle_id": D, "iteration": n + 1})
    recs.append({"event": "verdict", "lineage_id": L, "cycle_id": D, "status": "pass", "settles_seq": 1, "fingerprint": "empty", "review_mode": "commit"})
    recs.append({"event": "pass", "lineage_id": L, "cycle_id": D, "review_basis": "dispatched"})
with open(".claude/litmus-lineage.local.jsonl", "a") as fh:
    for r in recs:
        fh.write(json.dumps(r, sort_keys=True) + "\n")
PY
}

setfm() {
    python3 - "$@" <<'PY'
import sys
p = ".claude/litmus-state.md"
lines = open(p).read().split("\n")
end = lines.index("---", 1)
for kv in sys.argv[1:]:
    k, _, v = kv.partition("=")
    for i in range(1, end):
        if lines[i].startswith(k + ":"):
            lines[i] = k + ": " + v
            break
    else:
        lines.insert(end, k + ": " + v)
        end += 1
open(p, "w").write("\n".join(lines))
PY
}
ledger_add() {
    python3 - "$@" <<'PY'
import json, sys
rec = {}
for kv in sys.argv[1:]:
    k, _, v = kv.partition("=")
    rec[k] = int(v) if v.isdigit() and k in ("iteration", "max_iterations") else v
open(".claude/litmus-lineage.local.jsonl", "a").write(json.dumps(rec, sort_keys=True) + "\n")
PY
}
HIST=.claude/litmus-iteration-history.local.jsonl
ISSUE='{"file":"test_target.txt","line":1,"severity":"high","category":"bug","description":"deterministic issue","suggestion":"none","confidence":95}'
HASH_NOW() { git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff --no-textconv --full-index --ignore-submodules=none "$(git merge-base origin/main HEAD)...$(git rev-parse HEAD)" | fsum | cut -d' ' -f1; }
lead_voice() { printf '{"status":"PASS","model":"codex","diff_hash":"%s","ts":%s,"cycle_id":"%s","lineage_id":"%s"}\n' "$(HASH_NOW)" "$(date +%s)" "$1" "$2" > .claude/pr-codex-lead.local.json; }
backstop_voice() { printf '{"status":"PASS","model":"opus","diff_hash":"%s","ts":%s}\n' "$(HASH_NOW)" "$(date +%s)" > .claude/pr-backstop-verdict.local.json; }
MARKER() { PATH="$S.bin:$PATH" bash "$S/skills/litmus/scripts/run-review-loop.sh" --write-pr-marker >> "$S/.mock/run.log" 2>&1; }
sums() { fsum .claude/litmus-state.md; fsum "$LEDGER"; }

echo "── 1. Fix commits do not buy PR attempts (the filed reproduction)"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 10 commit; seed "$K" pr 1 10 commit
LITMUS_MODE="pr" INIT 3 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "3 PR attempts across two closed lineages reach a ceiling of 3: refused" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ]'
check "nothing was dispatched or charged" '[ "$(reviews)" = 0 ] && [ "$(LIB ledger_query cycle_attempts "$(fm cycle_id)")" = 0 ]'
check "the capped state is inactive" '[ "$(fm active)" = false ]'
check "one branch-cap event, valid JSON naming the key" '[ "$(events)" = 1 ] && grep litmus-pr-branch-cap .claude/bypass-log.jsonl | python3 -c "import json,sys; r=json.loads(sys.stdin.read()); assert r[\"lineage_key\"]==sys.argv[1] and r[\"attempts\"]==3 and r[\"ceiling\"]==3" "$K"'
rc=0; RUN_PR || rc=$?
check "a second run of the capped state still refuses (never the inactive exit 0), with no new event" '[ "$rc" != 0 ] && [ "$(events)" = 1 ] && [ "$(fm active)" = false ] && [ "$(reviews)" = 0 ]'
echo "changed" >> test_target.txt; git add test_target.txt
rc=0; INIT 10 >/dev/null 2>&1 || rc=$?
check "commit mode is unaffected: a commit-mode init opens after the cap" '[ "$rc" = 0 ] && [ "$(fm review_mode)" = commit ]'
rc=0; RUN_COMMIT || rc=$?
check "...and its review dispatches" '[ "$(reviews)" -ge 1 ]'

echo "── 2. --force does not buy PR attempts"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 10 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1; CUR=$(fm cycle_id)
ln -s "$ROOT/elsewhere.jsonl" .claude/bypass-log.jsonl
rc=0; RUN_PR || rc=$?
check "the cap event never follows a symlinked bypass log" '[ -L .claude/bypass-log.jsonl ] && [ ! -e "$ROOT/elsewhere.jsonl" ]'
check "...and an event that cannot be logged only warns: the cap still holds (#1342)" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && [ "$(fm active)" = false ] && [ "$(reviews)" = 0 ] && grep -q "could not append the litmus-pr-branch-cap event" "$S/.mock/run.log"'
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
: > "$ROOT/other.txt"; ln "$ROOT/other.txt" .claude/bypass-log.jsonl
rc=0; RUN_PR || rc=$?
check "...nor a hard-linked one" '[ "$rc" != 0 ] && [ ! -s "$ROOT/other.txt" ] && [ "$(fm terminal_status)" = pr_branch_cap ]'
check "a forced PR re-init after 2 attempts at ceiling 2: refused" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && [ "$(reviews)" = 0 ]'
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
mv .claude "$ROOT/realstate.$$"; ln -s "$ROOT/realstate.$$" .claude
rc=0; RUN_PR || rc=$?
check "...nor through a symlinked state directory (the cap itself still lands)" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && [ ! -e "$ROOT/realstate.$$/bypass-log.jsonl" ]'

echo "── 3. Under the budget, and what resets it"
new_sandbox; K=$(LKEY)
seed "$K" pr 1 10 commit
LITMUS_MODE="pr" INIT 3 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "1 of 3 spent: the review dispatches" 'dispatched && [ "$(fm terminal_status)" != pr_branch_cap ]'
for basis in pr_dual pr_fast; do
    new_sandbox; K=$(LKEY)
    seed "$K" pr 3 10 commit; seed "$K" pr 1 10 "$basis"
    LITMUS_MODE="pr" INIT 3 >/dev/null 2>&1; CUR=$(fm cycle_id)
    rc=0; RUN_PR || rc=$?
    check "a passed PR review ($basis) resets the count" 'dispatched && [ "$(fm terminal_status)" != pr_branch_cap ]'
done
new_sandbox; K=$(LKEY)
seed "other0000000000000000000000000000000000@main" pr 5 10 none
LITMUS_MODE="pr" INIT 3 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "another branch's PR attempts are not counted" 'dispatched'
new_sandbox; K=$(LKEY)
seed "${K%@*}@sibling" pr 5 10 none
LITMUS_MODE="pr" INIT 3 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "a sibling branch of the same repository is not counted" 'dispatched'

echo "── 4. The ceiling cannot be raised, and an uncharged birth does not pin it"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 50 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "an earlier charged ceiling of 2 wins over init 50" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ]'
new_sandbox; K=$(LKEY)
seed "$K" pr 0 1 none
LITMUS_MODE="pr" INIT --force 10 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "an abandoned, uncharged init 1 does not pin the branch" 'dispatched'
check "pr_spent refuses a missing cycle argument" '! LIB ledger_query pr_spent "$K" >/dev/null'
check "pr_spent refuses an empty key" '! LIB ledger_query pr_spent "" "$(fm cycle_id)" >/dev/null'

echo "── 5. Keyless and foreign state"
new_sandbox
git checkout -q --detach
before=$(cat "$LEDGER" 2>/dev/null | wc -l)
rc=0; out=$(LITMUS_MODE="pr" INIT 10 2>&1) || rc=$?
check "a detached checkout cannot open a PR-mode cycle, and says why" '[ "$rc" != 0 ] && [ "$(cat "$LEDGER" 2>/dev/null | wc -l)" = "$before" ] && printf "%s" "$out" | grep -q "detached HEAD"'
rc=0; INIT 10 >/dev/null 2>&1 || rc=$?
check "keyless commit mode is unchanged" '[ "$rc" = 0 ] && [ "$(fm review_mode)" = commit ]'
new_sandbox
LITMUS_MODE="pr" INIT 10 >/dev/null 2>&1
sum=$(fsum .claude/litmus-state.md)
git checkout -q -b other
rc=0; RUN_PR || rc=$?
check "branch A's PR state run on branch B: refused, state byte-identical, nothing dispatched" '[ "$rc" != 0 ] && [ "$(fsum .claude/litmus-state.md)" = "$sum" ] && [ "$(reviews)" = 0 ] && [ "$(events)" = 0 ]'
new_sandbox
LITMUS_MODE="pr" INIT 10 >/dev/null 2>&1
python3 -c 'import json,sys; p=sys.argv[1]; rs=[json.loads(l) for l in open(p)]; [r.pop("lineage_key", None) for r in rs if r.get("event") == "open"]; open(p,"w").write("".join(json.dumps(r, sort_keys=True)+"\n" for r in rs))' "$LEDGER"
: > "$S/.mock/run.log"
rc=0; RUN_PR || rc=$?
check "a cycle born with no branch key says so, not 'check that branch out', and dispatches nothing" '[ "$rc" != 0 ] && [ "$(reviews)" = 0 ] && grep -q "before PR cycles recorded a branch key" "$S/.mock/run.log" && grep -qF "BUSDRIVER_STATE_DIR=.claude LITMUS_MODE=pr /bin/bash -p $(printf "%q" "$S/skills/litmus/scripts/init-review-loop.sh") --force here" "$S/.mock/run.log" && ! grep -q "started on another branch" "$S/.mock/run.log"'

echo "── 6. An owed completion at the cap: nothing written, and the marker finishes it"
new_sandbox
LITMUS_MODE="pr" INIT 1 >/dev/null 2>&1; C=$(fm cycle_id); L=$(fm lineage_id); H=$(git rev-parse HEAD)
ledger_add event=attempt "lineage_id=$L" "cycle_id=$C" iteration=1 "reviewed_diff_hash=$(HASH_NOW)" "head_sha=$H"
LIB ledger_verdict "$L" "$C" PASS empty pr "$H"
lead_voice "$C" "$L"; backstop_voice
rm -f .claude/litmus-state.md "$HIST"
rc=0; LITMUS_MODE="pr" INIT 1 >/dev/null 2>&1 || rc=$?
check "state removed after a lead PASS: a PR init resumes the owed cycle" '[ "$rc" = 0 ] && [ "$(fm cycle_id)" = "$C" ]'
before=$(sums)
rc=0; RUN_PR || rc=$?
check "at the cap, the owed cycle's run refuses and writes nothing" '[ "$rc" != 0 ] && [ "$(sums)" = "$before" ] && [ "$(reviews)" = 0 ] && [ "$(events)" = 0 ]'
rc=0; MARKER || rc=$?
check "--write-pr-marker completes it (pr_dual) and deactivates its state" '[ "$rc" = 0 ] && [ -s .claude/pr-review-passed.local ] && tail -1 "$LEDGER" | grep -q "\"review_basis\": \"pr_dual\"" && [ "$(fm active)" = false ]'
rc=0; RUN_PR || rc=$?
check "after the marker, a plain run refuses (finished cycle) and dispatches nothing" '[ "$rc" != 0 ] && [ "$(reviews)" = 0 ] && grep -q "cycle is finished" "$S/.mock/run.log"'
rc=0; LITMUS_MODE="pr" INIT 1 >/dev/null 2>&1 || rc=$?
check "the next PR init opens a fresh cycle, no --force" '[ "$rc" = 0 ] && [ "$(fm cycle_id)" != "$C" ] && [ "$(fm active)" = true ]'

echo "── 7. The capped status survives failing sub-commands and setup"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "capped" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ]'
rc=0; MARKER || rc=$?
check "a failing --write-pr-marker does not replace pr_branch_cap" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ]'
printf '\nactive: true\n' >> .claude/litmus-state.md   # body text, not frontmatter
rc=0; MARKER || rc=$?
check "...nor does a body line reading active: true" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ]'
mv "$S.bin/codex" "$S.bin/codex.off"
rc=0; RUN_PR || rc=$?
check "with no reviewer CLI, a re-run still refuses as capped (never exit 0)" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && [ "$(events)" = 1 ]'

echo "── 8. A FAIL left by another branch is that branch's to retire"
new_sandbox
INIT 10 >/dev/null 2>&1; C=$(fm cycle_id); L=$(fm lineage_id)
ledger_add event=attempt "lineage_id=$L" "cycle_id=$C" iteration=1 "reviewed_diff_hash=deadbeef"
setfm iteration=2 'review_status="FAIL"' 'terminal_status="review_findings"' 'reviewed_diff_hash="deadbeef"' attempts_consumed=1
printf '{"cycle_id": "%s", "iteration": 1, "status": "FAIL", "issues": [%s]}\n' "$C" "$ISSUE" > "$HIST"
git checkout -q -b other
before=$(sums)
rc=0; LITMUS_MODE="pr" INIT 10 >/dev/null 2>&1 || rc=$?
check "branch main's commit FAIL is not retired into a PR cycle on branch other" '[ "$rc" != 0 ] && [ "$(sums)" = "$before" ] && [ -s "$HIST" ]'
git checkout -q main
rc=0; LITMUS_MODE="pr" INIT 10 >/dev/null 2>&1 || rc=$?
check "back on main, the PR init retires it" '[ "$rc" = 0 ] && [ "$(fm review_mode)" = pr ] && [ "$(fm cycle_id)" != "$C" ]'
new_sandbox
git checkout -q --detach
INIT 10 >/dev/null 2>&1; C=$(fm cycle_id); L=$(fm lineage_id)
ledger_add event=attempt "lineage_id=$L" "cycle_id=$C" iteration=1 "reviewed_diff_hash=deadbeef"
setfm iteration=2 'review_status="FAIL"' 'terminal_status="review_findings"' 'reviewed_diff_hash="deadbeef"' attempts_consumed=1
printf '{"cycle_id": "%s", "iteration": 1, "status": "FAIL", "issues": [%s]}\n' "$C" "$ISSUE" > "$HIST"
git checkout -q main
before=$(sums)
rc=0; out=$(LITMUS_MODE="pr" INIT 10 2>&1) || rc=$?
check "a commit FAIL started detached: the PR init says no branch owns it, not 'check that branch out'" '[ "$rc" != 0 ] && [ "$(sums)" = "$before" ] && printf "%s" "$out" | grep -q "no branch key" && ! printf "%s" "$out" | grep -q "another branch"'

echo "── 9. A cap set by an uncharged lower request lifts with it"
new_sandbox; K=$(LKEY)
seed "$K" pr 3 10 none
LITMUS_MODE="pr" INIT --force 3 >/dev/null 2>&1
rc=0; RUN_PR || rc=$?
check "init 3 after 3 charged attempts under 10: capped" '[ "$(fm terminal_status)" = pr_branch_cap ]'
LITMUS_MODE="pr" INIT 10 >/dev/null 2>&1; CUR=$(fm cycle_id)
rc=0; RUN_PR || rc=$?
check "init 10 sees 3 of 10 and dispatches" 'dispatched'

echo "── 10. Shallow, corrupt ledger, non-default STATE_DIR"
new_sandbox
git rev-parse HEAD~1 > .git/shallow
before=$(cat "$LEDGER" 2>/dev/null | wc -l)
rc=0; out=$(LITMUS_MODE="pr" INIT 10 2>&1) || rc=$?
check "a shallow clone on a named branch cannot open a PR-mode cycle, and names git fetch --unshallow" '[ "$rc" != 0 ] && [ "$(cat "$LEDGER" 2>/dev/null | wc -l)" = "$before" ] && printf "%s" "$out" | grep -q "git fetch --unshallow"'
new_sandbox
irc=0; LITMUS_MODE="pr" INIT 10 >/dev/null 2>&1 || irc=$?
check "control: the PR init before corrupting the ledger succeeds" '[ "$irc" = 0 ] && [ "$(fm review_mode)" = pr ] && [ "$(fm active)" = true ]'
echo '{not json' >> "$LEDGER"
: > "$S/.mock/run.log"
rc=0; RUN_PR || rc=$?
check "a corrupt ledger refuses the PR run (fail closed), says so, and dispatches nothing" '[ "$rc" != 0 ] && [ "$(reviews)" = 0 ] && [ "$(events)" = 0 ] && grep -q "corrupt ledger" "$S/.mock/run.log"'
new_sandbox
git checkout -q -b 'q"uote'; K=$(LKEY)
seed "$K" pr 2 2 none
mkdir -p .alt; mv "$LEDGER" .alt/
BUSDRIVER_STATE_DIR=.alt LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
rc=0; BUSDRIVER_STATE_DIR=.alt RUN_PR || rc=$?
check "the cap event lands in a non-default STATE_DIR and parses with a branch name holding a quote" '[ "$(git symbolic-ref --short HEAD)" = "q\"uote" ] && [ "${K##*@}" = "q\"uote" ] && [ "$rc" != 0 ] && [ ! -e .claude/bypass-log.jsonl ] && grep litmus-pr-branch-cap .alt/bypass-log.jsonl | python3 -c "import json,sys; r=json.loads(sys.stdin.read()); assert r[\"lineage_key\"]==sys.argv[1]" "$K"'

echo "── 11. set_yaml_value keeps the file when awk fails, even with errexit off"
new_sandbox
printf -- '---\nactive: true\n---\nbody\n' > st.md; sum=$(fsum st.md)
mkdir -p .mock/awkfail; printf '#!/bin/sh\nexit 2\n' > .mock/awkfail/awk; chmod +x .mock/awkfail/awk
SYV='source "$1" || exit 5; declare -F set_yaml_value >/dev/null || exit 4; if ! set_yaml_value active false st.md; then exit 3; fi'
rc=0; PATH="$S/.mock/awkfail:$PATH" bash -c "$SYV" _ "$S/skills/litmus/scripts/lib/validation.sh" 2>/dev/null || rc=$?
check "a failing awk returns non-zero and leaves the state file byte-identical, no temp left" '[ "$rc" = 3 ] && [ "$(fsum st.md)" = "$sum" ] && [ -z "$(ls st.md.* 2>/dev/null)" ]'
rc=0; bash -c "$SYV" _ "$S/skills/litmus/scripts/lib/validation.sh" 2>/dev/null || rc=$?
check "control: with a working awk the same call succeeds and writes the value" '[ "$rc" = 0 ] && grep -qx "active: false" st.md'
printf -- '---\nactive: true\n---\nbody\n' > st.md; sum=$(fsum st.md)
mkdir -p .mock/mvfail; printf '#!/bin/sh\nexit 1\n' > .mock/mvfail/mv; chmod +x .mock/mvfail/mv
rc=0; PATH="$S/.mock/mvfail:$PATH" bash -c "$SYV" _ "$S/skills/litmus/scripts/lib/validation.sh" 2>/dev/null || rc=$?
check "a failing mv returns non-zero, keeps the state file, and leaves no temp" '[ "$rc" = 3 ] && [ "$(fsum st.md)" = "$sum" ] && [ -z "$(ls st.md.* 2>/dev/null)" ]'

echo "── 12. A failed deactivation at the branch cap still explains the cap"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 50 >/dev/null 2>&1
# Only the cap's "active" write fails; every other set_yaml_value call is the real one.
printf '%s\n' 'eval "_real_$(declare -f set_yaml_value)"' 'set_yaml_value() { [ "$1" = active ] && return 1; _real_set_yaml_value "$@"; }' >> skills/litmus/scripts/lib/validation.sh
: > "$S/.mock/run.log"
rc=0; RUN_PR || rc=$?
check "the cap still exits non-zero, records pr_branch_cap, warns, and prints the budget message" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && grep -q "could not be marked inactive" "$S/.mock/run.log" && grep -q "PR-mode review budget is spent" "$S/.mock/run.log"'

echo "── 13. A pinned git that cannot run refuses with a reason, never a silent exit"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
# The pinned PATH keeps every tool the run uses there except git (git found elsewhere, e.g. Nix).
mkdir -p .mock/pinned
for t in python3 tail rm cat mv mkdir; do p=$(command -v "$t") && ln -s "$p" ".mock/pinned/$t"; done
printf '_PR_HISTORY_PATH="%s"\n' "$S/.mock/pinned" >> skills/litmus/scripts/lib/iteration-history.sh
: > "$S/.mock/run.log"
rc=0; RUN_PR || rc=$?
check "the run refuses, names why, and dispatches nothing" '[ "$rc" != 0 ] && grep -q "PR-mode review refused" "$S/.mock/run.log" && [ "$(reviews)" = 0 ]'

echo "── 14. A failed deactivation after the PR marker prints a runnable recovery command"
new_sandbox
LITMUS_MODE="pr" INIT 1 >/dev/null 2>&1; C=$(fm cycle_id); L=$(fm lineage_id); H=$(git rev-parse HEAD)
ledger_add event=attempt "lineage_id=$L" "cycle_id=$C" iteration=1 "reviewed_diff_hash=$(HASH_NOW)" "head_sha=$H"
LIB ledger_verdict "$L" "$C" PASS empty pr "$H"
lead_voice "$C" "$L"; backstop_voice
printf '%s\n' 'eval "_real_$(declare -f set_yaml_value)"' 'set_yaml_value() { [ "$1" = active ] && return 1; _real_set_yaml_value "$@"; }' >> skills/litmus/scripts/lib/validation.sh
: > "$S/.mock/run.log"
rc=0; MARKER || rc=$?
check "the marker is written and the warning names init-review-loop.sh by its full path" '[ "$rc" = 0 ] && [ -s .claude/pr-review-passed.local ] && grep -qF "BUSDRIVER_STATE_DIR=.claude LITMUS_MODE=pr /bin/bash -p $(printf "%q" "$S/skills/litmus/scripts/init-review-loop.sh") --force 1" "$S/.mock/run.log"'

echo "── 15. A failed repo-root lookup names a cwd-relative skip file, never one at /"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
# The pinned git answers everything except --show-toplevel, so the run still reaches the cap.
mkdir -p .mock/gitwrap
# No path is spliced into sourced code: the real git is %q-quoted, the wrapper dir is found from the lib's own location.
printf '#!/bin/bash\nfor a; do [ "$a" = --show-toplevel ] && exit 128; done\nexec %q "$@"\n' "$(command -v git)" > .mock/gitwrap/git; chmod +x .mock/gitwrap/git
printf '%s\n' '_PR_HISTORY_PATH="$(cd "${BASH_SOURCE[0]%/*}/../../../.." && pwd)/.mock/gitwrap:$_PR_HISTORY_PATH"' >> skills/litmus/scripts/lib/iteration-history.sh
: > "$S/.mock/run.log"
rc=0; RUN_PR || rc=$?
check "the cap names ./.claude/skip-litmus.local, not /.claude/skip-litmus.local" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && grep -qF "skip file: ./.claude/skip-litmus.local" "$S/.mock/run.log"'

echo "── 16. A failed cap-status write still explains the cap and leaves the state active"
new_sandbox; K=$(LKEY)
seed "$K" pr 2 2 none
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
# Only the pr_branch_cap write fails (validation.sh is sourced after the real definition).
printf '%s\n' 'eval "_real_$(declare -f write_terminal_status)"' 'write_terminal_status() { [ "$1" = pr_branch_cap ] && return 1; _real_write_terminal_status "$@"; }' >> skills/litmus/scripts/lib/validation.sh
: > "$S/.mock/run.log"
rc=0; RUN_PR || rc=$?
check "the run refuses, names the spent budget, leaves the state active, and dispatches nothing" '[ "$rc" != 0 ] && grep -q "branch budget is spent, but pr_branch_cap could not be recorded" "$S/.mock/run.log" && [ "$(fm active)" = true ] && [ "$(reviews)" = 0 ]'

echo "── 17. A tag named like the branch does not change its key (#1333)"
new_sandbox
git checkout -q -b feature; K=$(LKEY)
seed "$K" pr 2 2 none
git update-ref refs/tags/feature HEAD
check "the key is still <root>@feature" '[ "${K##*@}" = feature ] && [ "$(LIB lineage_key)" = "$K" ]'
LITMUS_MODE="pr" INIT --force 2 >/dev/null 2>&1
rc=0; RUN_PR || rc=$?
check "the attempts spent before the tag still count: refused, nothing dispatched" '[ "$rc" != 0 ] && [ "$(fm terminal_status)" = pr_branch_cap ] && [ "$(reviews)" = 0 ]'
for b in heads/feature refs/heads/feature; do
    git update-ref "refs/heads/$b" HEAD; git symbolic-ref HEAD "refs/heads/$b"
    check "a branch named $b does not take a key old records could give feature" '[ "$(LIB lineage_key)" = "${K%@*}@:$b" ]'
done
git update-ref refs/other/x HEAD; git symbolic-ref HEAD refs/other/x
check "a HEAD outside refs/heads/ has no key" '[ "$(git symbolic-ref HEAD)" = refs/other/x ] && ! LIB lineage_key'

echo "── 18. A local branch named origin/main is not the PR base (#1625)"
new_sandbox
git update-ref refs/heads/origin/main HEAD
LITMUS_MODE="pr" INIT 3 >/dev/null 2>&1; CUR=$(fm cycle_id)
RUN_PR || true
check "the diff from the real base is reviewed, not an empty one" 'dispatched'

echo ""
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
