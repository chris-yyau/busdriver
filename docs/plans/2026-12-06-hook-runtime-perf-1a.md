# Hook Runtime Performance, Part 1a — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use busdriver:subagent-driven-development (recommended) or busdriver:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete the 14 non-gate hook registrations the spec approves (Bash: 27 → 19 registrations per call; Stop sync hooks 2 → 0), and ship the benchmark and one-shot checks that prove the saving and that no gate changed.

**Architecture:** Two stdlib-Python tools:
- `scripts/bench-hooks.py` replays tool-call payloads through a revision's `hooks/hooks.json` exactly as Claude Code launches them.
- `scripts/ci/check-perf-1a.py` compares two committed revisions against the approved deletion list.

Then one mechanical deletion commit:
- edits `hooks.json`;
- removes the 13 scripts;
- moves their ECC `files[]` records to `rejected[]` (ADR 0062);
- regenerates `.gate-integrity.lock`.

Neither tool runs in CI. The spec makes the benchmark a measurement tool and the structural check a one-shot pre-merge check, so later parts can change wrappers and gates. Their built-in self-tests run as plan steps, and the output goes into the PR as evidence.

**Tech Stack:** Python ≥ 3.9 standard library, git worktrees.

**Spec:** `docs/specs/2026-12-06-hook-runtime-perf-design.md` (commit a3ae87d4, blueprint PASS FULL 3/3).

**Global Constraints:**
- **Allowlisted changes only.** No edit under `hooks/gate-scripts/`, to `run-with-flags.js`, `run-with-flags-shell.sh`, `scripts/lib/`, `scripts/ci/validate-hooks.js`, or any kept hook script. The only changed paths are `ALLOWED` and `ALLOWED_PREFIXES` in `scripts/ci/check-perf-1a.py`, plus the 13 deletions.
- **Python tools** use only the standard library and run as `python3 -I`. They strip inherited `GIT_*` variables and disable git hooks, global config, the excludes file and signing for their own git calls.
- **Where things run.**
  - On UM through `um-run`: the full suites (`npm test`, `scripts/ci/run-shell-tests.sh`).
  - On the Mac: focused checks, the benchmark and the smoke check, because they measure the macOS launch path.
  - The benchmark executes the selected revisions' hook code with the operator's account. That is the same code Claude Code runs on every tool call once this PR merges, and Tasks 4–5 run the structural check before any candidate benchmark.
- **Commits.** Conventional commits with a scope, ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Commit with `git -C /Volumes/Work/Projects/bd-perf commit …` (the pre-commit gate refuses an unresolvable `cd`).
- **Markers.** Never create a `.local` skip or marker file.
- **Evidence** goes to `docs/reviews/hook-runtime-perf-1a/evidence/` (gitignored, survives the session).

**Deviations from the spec (verified by the spec's iteration-6 arbiter):**
- **No `CLAUDE_SESSION_ID`.** The benchmark does not set it. With it set, the baseline's session-activity-tracker does git and file-append work a normal launch never does (`session-activity-tracker.js:563–572`), which would inflate the measured saving. `TMPDIR` is still private, so the baseline accumulator (named from `sha1(cwd)` when the variable is unset) stays inside the leg.
- **Release-note wording.** The "expected differences" use the corrected wording in Task 4 Step 3.
- **Plain-text stdout.** A PostToolUse hook may legitimately print plain text (check-design-document does for a design doc), but none of the benchmark payloads triggers one. The "empty or one JSON value" stdout rule therefore holds for every benchmark sample; the smoke check validates that output by content.

---

## File Structure

| Path | Action | Responsibility |
|---|---|---|
| `scripts/bench-hooks.py` | Create | Benchmark (`--base/--cand`), self-check (`--self-check`), live smoke check (`--smoke REV`) |
| `scripts/ci/check-perf-1a.py` | Create | One-shot structural check (`--base/--cand` revisions) and its seeded-mutation self-test (`--self-test`) |
| `hooks/hooks.json` | Modify | Remove exactly the 14 approved registration occurrences |
| 13 scripts in `scripts/hooks/` (list below) | Delete | The deleted hooks |
| `.upstream-sources.json` | Modify | 13 `files[]` entries → `rejected[]` |
| `.gate-integrity.lock` | Regenerate | Drop the deleted scripts |
| `hooks/README.md` | Modify | Remove 14 table rows; add "Removed in hook-runtime perf part 1a" with the expected differences |
| `skills/orchestrator/references/hooks-reference.md` | Modify | Drop quality-gate and auto-tmux-dev from the inherited-hooks line |

The 13 scripts:
- `auto-tmux-dev.js`, `check-console-log.js`, `design-quality-check.js`
- `doc-file-warning.js`, `governance-capture.js`, `post-bash-build-complete.js`
- `post-bash-command-log.js`, `post-edit-accumulator.js`, `pre-bash-git-push-reminder.js`
- `pre-bash-tmux-reminder.js`, `quality-gate.js`, `session-activity-tracker.js`, `stop-format-typecheck.js`

No test in `tests/` or `__tests__/` references a deleted hook (`git grep` at 618c7a84), so no test is removed.

---

### Task 1: Benchmark (`scripts/bench-hooks.py`)

**Files:** Create `scripts/bench-hooks.py`.

**Interfaces:**
- Produces: CLI `bench-hooks.py --self-check | --smoke REV | --base REV --cand REV [--pairs N] [--warmup N] [--out FILE]`.
- Exit codes: 0 pass, 1 fail, 2 inconclusive, 3 invalid run (a baseline sample, warm-ups included, failed validation). `--pairs` must be ≥ 5.
- The report JSON holds `resolved` (both SHAs), `structural` (Bash/Edit/Write/MultiEdit/Read registration counts and Stop sync count per leg), `payloads` (per payload: CPU medians, `cpu_saving_median_paired`, `expected_saving_median`, `cpu_saving_ci` for bash_ls/edit/write, `pre_wall_worse_ci`/`post_wall_worse_ci`, and p50/p95 per leg), `verdicts` (`[payload, metric, pass|fail|inconclusive]`), and every attempt with its failures.

- [ ] **Step 1: Create `scripts/bench-hooks.py`.** The committed file is the reference; this plan no longer embeds a copy, because the tool was changed after the plan was written (72a92574, b09ae4bc) and a copy here goes stale. While this plan was written, an earlier version was run against 618c7a84 with these results:
  - self-check: 18/18 OK (25 checks in the committed version);
  - smoke: 5/5 OK;
  - a 5-pair A/A run: zero validation failures.


- [ ] **Step 2: Self-check passes, and fails when it should.** `mkdir -p docs/reviews/hook-runtime-perf-1a/evidence`, then:
  - Run `set -o pipefail; python3 -I scripts/bench-hooks.py --self-check | tee docs/reviews/hook-runtime-perf-1a/evidence/bench-self-check.txt`. Expected: 25 `OK:` lines, exit 0.
  - Temporarily change `CPU_LOOP`'s `0.2` to `0.02` and rerun. Expected: `FAIL: CPU-bound child moves CPU`, exit 1. Then restore `0.2`.

- [ ] **Step 3: Commit**

```bash
git -C /Volumes/Work/Projects/bd-perf add scripts/bench-hooks.py
git -C /Volumes/Work/Projects/bd-perf commit -m "perf(hooks): add a tool-call hook benchmark with self-check and smoke modes" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git -C /Volumes/Work/Projects/bd-perf rev-parse HEAD > docs/reviews/hook-runtime-perf-1a/evidence/task1.sha
```

### Task 2: Structural check (`scripts/ci/check-perf-1a.py`)

**Files:** Create `scripts/ci/check-perf-1a.py`.

**Interfaces:**
- Produces: CLI `check-perf-1a.py --self-test | --base REV --cand REV [--repo DIR]` (exit 0 pass, 1 problems).
- It compares committed trees (`git ls-tree`: path, mode, blob), so untracked files and a linked worktree's `.git` file never count.
- Module-level names Task 4 imports to apply the deletion:
  - `APPROVED`: 14 `(event, script)` pairs;
  - `DELETED`: 13 sorted paths;
  - `expected_candidate(hooks_json) -> (new_json, removed)`.

- [ ] **Step 1: Create `scripts/ci/check-perf-1a.py`.** The committed file is the reference; this plan no longer embeds a copy, because the checker was changed after the plan was written (b09ae4bc: approved registrations are matched by exact shape in `script_of`, not by substring). While this plan was written: self-test 13/13 OK (38 checks in the committed version), and against 618c7a84 its base roster matched `APPROVED` exactly.


- [ ] **Step 2: Self-test passes, and fails when it should.**
  - Run `set -o pipefail; python3 -I scripts/ci/check-perf-1a.py --self-test | tee docs/reviews/hook-runtime-perf-1a/evidence/check-self-test.txt`. Expected: 38 `OK:`, exit 0.
  - Temporarily delete the `if canon(want) != canon(hc):` block and rerun. Expected: `FAIL: extra row removed fails`, exit 1. Then restore it.

- [ ] **Step 3: Commit**

```bash
git -C /Volumes/Work/Projects/bd-perf add scripts/ci/check-perf-1a.py
git -C /Volumes/Work/Projects/bd-perf commit -m "test(hooks): add the one-shot part-1a structural check with seeded mutations" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git -C /Volumes/Work/Projects/bd-perf rev-parse HEAD > docs/reviews/hook-runtime-perf-1a/evidence/task2.sha
```

### Task 3: Baseline sanity runs (no commit)

- [ ] **Step 1:** Run `npm ci`. bd-perf has no node_modules, and `npm run validate` needs markdown-it.

- [ ] **Step 2: A/A run on the baseline** (both legs 618c7a84), from the repo root:
  - Run: `python3 -I scripts/bench-hooks.py --base 618c7a84 --cand 618c7a84 --out docs/reviews/hook-runtime-perf-1a/evidence/aa.json`
  - Expected: `"invalid": null`, and no attempt (warm-ups included) has a non-empty `fails` list.
  - The exit code is not the verdict here. An A/A run has no CPU saving, so its `cpu` verdicts read `fail`; read the `verdicts` list instead.
  - If any `pre_wall`/`post_wall` verdict is `fail` (an interval wholly above 5 ms on identical code), the machine is too noisy for the margin. Stop and report rather than tune it.

- [ ] **Step 3: Smoke check on the baseline**
  - Run: `set -o pipefail; python3 -I scripts/bench-hooks.py --smoke 618c7a84 | tee docs/reviews/hook-runtime-perf-1a/evidence/smoke-base.txt`
  - Expected: 5 `OK:` lines, exit 0.

### Task 4: Delete the approved registrations

**Files:** `hooks/hooks.json`, the 13 scripts, `.upstream-sources.json`, `.gate-integrity.lock`, `hooks/README.md`, `skills/orchestrator/references/hooks-reference.md`.

**Interfaces:** Consumes `expected_candidate`, `APPROVED` and `DELETED` from Task 2.

- [ ] **Step 0: Commit this plan** if it is not committed yet (`git -C /Volumes/Work/Projects/bd-perf add docs/plans/2026-12-06-hook-runtime-perf-1a.md` and commit it through litmus as `docs(plan): hook runtime performance part 1a`), so the clean-tree precondition below can hold.

- [ ] **Step 1: Apply the roster and bookkeeping edit** from the repo root (`/Volumes/Work/Projects/bd-perf`).
  - Precondition: `git status --porcelain` prints nothing.
  - Everything is validated before anything is written, each file is replaced atomically, and the shell stops at the first failure.

```bash
set -euo pipefail
st="$(git status --porcelain)"    # set -e stops here if git status itself fails
test -z "$st"
python3 -I - <<'EOF'
import importlib.util, json, os, tempfile
spec = importlib.util.spec_from_file_location("chk", "scripts/ci/check-perf-1a.py")
chk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chk)
with open("hooks/hooks.json") as fh:
    hooks = json.load(fh)
with open(".upstream-sources.json") as fh:
    ups = json.load(fh)
new, removed = chk.expected_candidate(hooks)
assert sorted(removed) == sorted(chk.APPROVED), removed
gone = [f for f in ups["files"] if f["path"] in chk.DELETED]
assert sorted(f["path"] for f in gone) == chk.DELETED, [f["path"] for f in gone]
ups["files"] = [f for f in ups["files"] if f["path"] not in chk.DELETED]
ups["rejected"] += [{"source": f["source"], "upstream_path": f["upstream_path"],
                     "reason": "hook-runtime perf part 1a: non-gate registration deleted (docs/specs/2026-12-06-hook-runtime-perf-design.md)",
                     "date": "2026-12-06"} for f in gone]
for path, text in (("hooks/hooks.json", json.dumps(new, indent=2, ensure_ascii=False) + "\n"),
                   (".upstream-sources.json", json.dumps(ups, indent=2) + "\n")):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".perf-1a-")   # fresh O_EXCL file, no symlink follow
    with os.fdopen(fd, "w") as fh:
        fh.write(text)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
EOF
git rm -q scripts/hooks/auto-tmux-dev.js scripts/hooks/check-console-log.js scripts/hooks/design-quality-check.js \
  scripts/hooks/doc-file-warning.js scripts/hooks/governance-capture.js scripts/hooks/post-bash-build-complete.js \
  scripts/hooks/post-bash-command-log.js scripts/hooks/post-edit-accumulator.js scripts/hooks/pre-bash-git-push-reminder.js \
  scripts/hooks/pre-bash-tmux-reminder.js scripts/hooks/quality-gate.js scripts/hooks/session-activity-tracker.js \
  scripts/hooks/stop-format-typecheck.js
./scripts/gate-integrity.sh --update
```

If the precondition fails, stop: nothing was changed, and the pending edits are someone else's to resolve. If a line **after** the precondition fails, restore exactly the paths this step touches, then retry:
`git checkout HEAD -- hooks/hooks.json .upstream-sources.json .gate-integrity.lock scripts/hooks/auto-tmux-dev.js scripts/hooks/check-console-log.js scripts/hooks/design-quality-check.js scripts/hooks/doc-file-warning.js scripts/hooks/governance-capture.js scripts/hooks/post-bash-build-complete.js scripts/hooks/post-bash-command-log.js scripts/hooks/post-edit-accumulator.js scripts/hooks/pre-bash-git-push-reminder.js scripts/hooks/pre-bash-tmux-reminder.js scripts/hooks/quality-gate.js scripts/hooks/session-activity-tracker.js scripts/hooks/stop-format-typecheck.js && rm -f hooks/.perf-1a-* .perf-1a-*`

Both JSON files round-trip byte-identically through `json.dumps(..., indent=2)` at 618c7a84, so `git diff` shows only the removals and the 13 new `rejected[]` objects.

- [ ] **Step 2: Remove the 14 rows from `hooks/README.md`'s table.** These are the rows whose Script cell is one of the 13 deleted file names; governance-capture.js has two rows. Leave every other row.

- [ ] **Step 3: Append the release notes to `hooks/README.md`.** First check each sentence below against the script at 618c7a84 (`git show 618c7a84:scripts/hooks/<name>.js`). Then append this section:

```markdown
## Removed in hook-runtime perf part 1a

Fourteen non-gate registrations were deleted to cut the per-call cost. A Bash call now launches 19 registrations instead of 27, and no Stop hook runs synchronously. No gate changed. Spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md`.

What an operator can notice:

- **pre-bash-tmux-reminder** (strict profile only): the two reminder lines "[Hook] Consider running in tmux for session persistence" and "[Hook] tmux new -s dev  |  tmux attach -t dev". They appeared outside tmux on non-Windows, before a command containing npm, pnpm or bun install/test, any `yarn ` command, cargo build, make, docker, pytest, vitest or playwright.
- **pre-bash-git-push-reminder** (strict profile only): the reminder before `git push`.
- **auto-tmux-dev**: none. It never emitted `updatedInput`, so it never changed a command.
- **governance-capture**: with `ECC_GOVERNANCE_CAPTURE=1`, the `[governance] {...}` stderr line. It never wrote the governance_events table.
- **session-activity-tracker**: rows in `~/.claude/metrics/tool-usage.jsonl`. It wrote them only when `ECC_SESSION_ID` or `CLAUDE_SESSION_ID` was set in the hook's environment, and nothing in busdriver reads that file.
- **post-bash-command-log**: none. As registered, it wrote neither log.
- **stop-format-typecheck + post-edit-accumulator**: at Stop, the batch formatter `--write` on JS/TS files edited this turn, and `tsc --noEmit` errors on stderr. Edit of JS/TS is still formatted at once by post-edit-format. Write and MultiEdit of JS/TS are no longer formatted, and nothing typechecks at Stop.
- **quality-gate**: depends on two settings.
  - Default: check-only runs whose output printed only with `ECC_QUALITY_GATE_STRICT=true`.
  - With `ECC_QUALITY_GATE_FIX=true`: `--write` on .json/.md (Biome or Prettier) and Prettier `--write` on JS/TS, after Edit, Write or MultiEdit; also `gofmt -w` (go-post-edit still does this) and ruff format on .py.
  - With strict on and fix off: `gofmt -l`, with its "[QualityGate] gofmt check failed for <path>" (or "[QualityGate] gofmt failed for <path>") stderr warning.
- **doc-file-warning**: the `additionalContext` warning on Write of ad-hoc doc names (NOTES, TODO, SCRATCH…).
- **design-quality-check**: the stderr hint after frontend edits.
- **check-console-log**: the Stop-time warning for console.log in tracked .js/.jsx/.ts/.tsx files that differ from HEAD. It skipped tests, config, scripts/, __tests__/ and __mocks__/. post-edit-console-warn still warns after Edit; after Write or MultiEdit nothing warns.
- **post-bash-build-complete**: the stderr notice after build commands.

The ECC upstream paths are recorded in `.upstream-sources.json` `rejected[]` (ADR 0062). The upstream sync still reports each one as a new candidate; that record is the answer to it.
```

If a sentence disagrees with the script, fix the sentence, not the script.

- [ ] **Step 4: Edit `skills/orchestrator/references/hooks-reference.md` line 19.**
  - From: `Inherited hooks (ECC upstream): quality-gate, cost-tracker, session persistence, post-edit format (JS/TS), block-no-verify, auto-tmux-dev, config-protection, mcp-health-check, observe.sh.`
  - To: `Inherited hooks (ECC upstream): cost-tracker, session persistence, post-edit format (JS/TS), block-no-verify, config-protection, mcp-health-check, observe.sh.`

- [ ] **Step 5: Focused checks** (Mac):

```bash
./scripts/gate-integrity.sh --check
npm run validate
bash tests/test-upstream-manifest.sh
```

Expected: `--check` clean, validate green, manifest invariants pass.

- [ ] **Step 6: Commit.** The commit body is the release-note record. Write `docs/reviews/hook-runtime-perf-1a/evidence/delete-msg.txt`:

```text
perf(hooks): delete 14 non-gate hook registrations (part 1a)

A Bash call now launches 19 hook registrations instead of 27, and Stop
no longer waits on any hook. No gate's launch path or logic changed.
Removed: auto-tmux-dev, pre-bash-tmux-reminder, pre-bash-git-push-reminder,
doc-file-warning, governance-capture (Pre and Post), post-bash-build-complete,
quality-gate, post-edit-accumulator, design-quality-check,
session-activity-tracker, post-bash-command-log, check-console-log,
stop-format-typecheck. Expected differences: hooks/README.md,
"Removed in hook-runtime perf part 1a". ECC paths moved to rejected[]
(ADR 0062).

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
```

Then:

```bash
git -C /Volumes/Work/Projects/bd-perf add -A hooks/hooks.json hooks/README.md skills/orchestrator/references/hooks-reference.md .upstream-sources.json .gate-integrity.lock scripts/hooks
git -C /Volumes/Work/Projects/bd-perf commit -F docs/reviews/hook-runtime-perf-1a/evidence/delete-msg.txt
```

- [ ] **Step 7: Structural check of the committed candidate.** It uses the checker as committed in Task 2, so the commit it certifies cannot have changed it.
  - Pin the candidate first: `git -C /Volumes/Work/Projects/bd-perf rev-parse HEAD > docs/reviews/hook-runtime-perf-1a/evidence/cand.sha`. From here on, this step and every step of Task 5 name the candidate by that SHA, never by HEAD, so a commit landing mid-run cannot be measured or smoke-tested without the structural check.
  - Run: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/task2.sha)":scripts/ci/check-perf-1a.py | python3 -I - --base 618c7a84 --cand "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" | tee docs/reviews/hook-runtime-perf-1a/evidence/check-perf-1a.txt`
  - Also run the checker as committed in the candidate, so a checker fix landed after Task 2 is applied too: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)":scripts/ci/check-perf-1a.py | python3 -I - --base 618c7a84 --cand "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" | tee docs/reviews/hook-runtime-perf-1a/evidence/check-perf-1a-cand.txt`
  - Expected: `PASS` from both.
  - On a FAIL: fix the named path, amend this unpushed commit, and rerun.

### Task 5: Full verification and measurement

- [ ] **Step 1: Full suites on UM**
  - Run: `um-run test -- bash -lc 'npm ci || exit 1; rc=0; npm run validate || rc=1; npm test || rc=1; bash scripts/ci/run-shell-tests.sh || rc=1; exit $rc'`. Each suite runs whatever the others do.
  - Expected: evidence JSON with `verified: true`, `cleanup_confirmed: true` and exit 0. Save it as `docs/reviews/hook-runtime-perf-1a/evidence/um.json`.
  - If the only failures need a git checkout (UM's snapshot is not one), rerun each such test file locally, not its directory, and record both results. The UM exit then stays non-zero, and the PR's own CI, which runs every suite on a real checkout, is the deciding evidence for those files.

- [ ] **Step 2: Smoke check on the candidate**
  - Run: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)":scripts/bench-hooks.py | python3 -I - --smoke "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" | tee docs/reviews/hook-runtime-perf-1a/evidence/smoke-cand.txt`. Steps 2 and 3 run the harness as committed in the pinned candidate, never the working tree, so the evidence names the harness that produced it.
  - Expected: 5 `OK:`, exit 0.

- [ ] **Step 3: Comparison run**
  - Run: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)":scripts/bench-hooks.py | python3 -I - --base 618c7a84 --cand "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" --out docs/reviews/hook-runtime-perf-1a/evidence/ab.json`
  - Expected:
    - `structural` base → cand: Bash 27 → 19, Edit 16 → 10, Write 15 → 8, MultiEdit 14 → 8, Read 4 → 3;
    - `stop_sync` 2 → 0;
    - `"invalid": null`;
    - exit 0.
  - Exit 2 (inconclusive): rerun once with `--pairs 60 --out docs/reviews/hook-runtime-perf-1a/evidence/ab-60.json`, keeping the 30-pair report. A second exit 2 is a fail. The deciding report is the last one run.
  - Exit 1, or a fail after the rerun: report with the per-payload intervals. Do not widen `WALL_MARGIN` or drop a payload.

### Task 6: Pull request

- [ ] **Step 1: File the issue and open the PR.** File the GitHub issue "perf(hooks): part 1a — delete non-gate hook registrations", linking the spec. Then push `perf/hook-runtime` and open the PR through the normal pre-PR litmus gate. The PR body holds:
  - the release-note section;
  - from the deciding report, per payload:
    - CPU median, base → cand;
    - `cpu_saving_median_paired` and `expected_saving_median`;
    - `cpu_saving_ci` for bash_ls, edit and write;
    - `pre_wall_worse_ci` and `post_wall_worse_ci`;
    - sync-wall p50/p95;
    - the `verdicts` list;
  - when Task 5 reran, the 30-pair report's verdicts too;
  - the A/A summary from `aa.json`;
  - both smoke outputs and both self-test outputs;
  - the `check-perf-1a.py` PASS;
  - the UM evidence;
  - `Fixes #<issue>`.

- [ ] **Step 2: Grind, verify the head, then merge.**
  - Run `/pr-grind --no-merge` to green.
  - Compare the PR head SHA with `resolved.cand` in the deciding report.
  - If they differ, rerun these on the new head and update the PR body:
    - Task 4 Step 7, with the checker taken from the Task 2 commit (`task2.sha`);
    - Task 5 Steps 1–3;
    - and, if `scripts/bench-hooks.py` changed, Task 1 Step 2 and Task 3 Steps 2–3 too, so every piece of evidence comes from one harness version.
  - Merge that exact head, never a later one: `gh pr merge <PR> --squash --match-head-commit <resolved.cand>`. The pre-merge gate requires the clean marker that `/pr-grind --no-merge` wrote for that same head. If the grind pushed a fix, that fix is the new head: rerun the evidence above on it first.
  - If the PR has fallen behind main, rebase onto `origin/main` and rerun every step above. Pass `--base $(git merge-base HEAD origin/main)` to Task 4 Step 7 and Task 5 Step 3, and rerun Task 3 Steps 2–3 with that merge base in place of 618c7a84, so the A/A and smoke controls come from the same baseline as the A/B run. The checker still proves that base holds exactly the 14 approved occurrences.

- [ ] **Step 3: File the follow-up issues the spec lists:**
  - parts 1b, 1c, 1d and 2;
  - `onFailure: "block"`;
  - the mcp-health-check failure-handler fix;
  - the kept non-gate hook optimizations;
  - the comment cleanup in kept files;
  - a blueprint-review issue to strip stale PASS markers when a passed doc re-enters review.

<!-- design-review-coverage: DEGRADED 2/3 reviewer_3=runtime-failed -->

<!-- design-reviewed: PENDING -->

