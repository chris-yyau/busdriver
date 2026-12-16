---
name: litmus
description: >
  Use before git commits, deployments, or PR creation. Trigger when about to:
  commit code, push changes, deploy to production, create pull requests, or
  finalize any code changes. Required before all code deployment actions.
---

# Litmus

<EXTREMELY-IMPORTANT>
YOU MUST RUN THE LITMUS REVIEW LOOP BEFORE EVERY COMMIT. NO EXCEPTIONS.

This is a BLOCKING, MANDATORY gate. Code CANNOT be committed without a PASS from the review loop.

DO NOT rationalize skipping review. These thoughts are violations:
- "This change is too simple to review"
- "I already manually reviewed the code"
- "The user said it's urgent, I'll review later"
- "It's just a config/typo/docs change"
- "I'll fix it in the next commit"
- "The tests pass, so it must be fine"
- "I already ran the review on a similar change"
- "The diff is too small to matter"

EVERY commit MUST:
1. Run `run-review-loop.sh` as a BLOCKING bash call (timeout=600000 — the harness cap;
   a pass that needs longer is the unsolved case in CRITICAL RULES / #368)
2. Wait for the result — NEVER proceed while it runs. (A pass that CANNOT fit the
   600000ms Bash cap has no verified blocking mechanism — see CRITICAL RULES and #368;
   prefer shrinking the pass so blocking works. Backgrounding to keep working is forbidden.)
3. If FAIL: fix issues silently, re-run — do NOT ask user between iterations (except `terminal_status: pr_branch_cap`: the branch's PR budget is spent — stop and report; and except a spent budget whose cycle "is owed its completion": finish it with `--run-backstop` / `--write-pr-marker` at the same HEAD, never a fix commit; and except `PR-mode review refused:` (including a finished cycle) — nothing was dispatched, so any findings still in the state are not this run's: follow the message, do not fix)
4. If PASS: proceed to tests and commit
5. NEVER use `--no-verify` or skip hooks to bypass review
</EXTREMELY-IMPORTANT>

## Purpose

Enforce automated code quality gates before committing or deploying code. Review code for bugs, security issues, performance problems, and maintainability using OpenAI Codex CLI.

## Review Protocol

This skill uses the official **codex-plugin-cc** app-server protocol when installed (preferred), falling back to direct `codex exec` CLI invocation. The app-server protocol communicates via JSON-RPC. The prompt is passed via `--prompt-file <tempfile>` rather than stdin, avoiding an EAGAIN race in the companion's `fs.readFileSync(0, ...)` when fd 0 has `O_NONBLOCK` set under Claude Code's Bash tool (the retry+backoff machinery cannot clear the fd flag, so retries on this specific failure are wasted; --prompt-file reads via path and is unaffected). When codex exhausts retries on transient errors (rate-limit, network, 5xx), the review falls back to the builtin Claude agent.

**Complementary commands** (from the official codex plugin — use directly, not through this skill):
- `/codex:adversarial-review` — Steerable challenge review targeting design choices and risk areas
- `/codex:rescue` — Delegate investigation/fix tasks to Codex in background
- `/codex:review` — On-demand read-only Codex review (outside the gate pipeline)
- `/codex:status`, `/codex:result`, `/codex:cancel` — Manage background Codex jobs

## When to Use

**BLOCKING REQUIREMENT:** Invoke this skill BEFORE:
- `git commit`
- `git push`
- Deployment commands
- PR creation
- Any action finalizing code changes

**Trigger when thinking:**
- "Time to commit this code"
- "Let me write a commit message"
- "Ready to deploy/push/create PR"

## Red Flags - STOP and Run Review

These thoughts mean you're about to violate the requirement:

| Excuse | Reality |
|--------|---------|
| "This change is too simple to review" | Simple bugs exist. Review takes 30 seconds. |
| "I'll review after commit" | Defeats purpose. Review prevents bad commits. |
| "Already manually tested" | Manual ≠ automated review. Different issues found. |
| "User said it's urgent" | Bad code is slower than review. Quality > speed. |
| "Review takes too long" | Wasted debugging time > review time. |
| "Code is obviously correct" | Obvious bugs are the most common. |
| "This is just a typo fix" | Typos can break functionality. Review everything. |
| "I'll fix it in the next commit" | Then review the next commit. No exceptions. |

**All of these mean: STOP. Run litmus review. No exceptions.**

## Core Workflow

### Recommended: Use Pre-Commit Hooks (Automatic)

**Best approach:** Projects with pre-commit hooks handle review automatically.

1. **Check for hooks:** `ls -la .git/hooks/pre-commit`
2. **If hooks exist:** Just commit normally - review runs automatically
   ```bash
   git add -A
   git commit -m "Your message"
   # Hook automatically runs review before committing
   ```
3. **If hooks don't exist:** See "Manual Workflow" below

### Manual Workflow (4 Steps)

Use this only if pre-commit hooks aren't available:

**1. Initialize:** `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh"`
   (Defaults to 10 max iterations)

   Use the plugin-root path INLINE and QUOTED. A shell variable set in one Bash
   call does not survive into the next, so a separate "set the path first" step
   silently expands to `/skills/...` and fails with exit 127; the quotes keep a
   plugin root containing whitespace from splitting.

**2. Run Review (BLOCKING - wait for result):**
```bash
# Run as BLOCKING call - just wait for the result
Bash(
    command='/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/run-review-loop.sh"',
    timeout=600000  # 10 min — the harness Bash tool CAPS timeout here; larger values
                    # do not extend it, they are silently clamped and the call is
                    # killed at 10 min. A pass that needs longer is the unsolved case
                    # in CRITICAL RULES / #368 — raising this number does nothing.
)
```

**3. Auto-Continue Loop (fully silent):**
- **PASS (exit 0)** → Proceed to step 4 (tests & commit)
- **FAIL (exit 1)** → **Silently** fix all issues, stage, re-run step 2
  - Do NOT show user each iteration
  - Do NOT ask for permission between iterations
  - Do NOT use background tasks or polling
  - Just fix → stage → re-run in a tight loop
- **TOO LARGE (exit 2)** → Auto-split into smaller commits (see below)
- **TIMEOUT (exit 124)** → Split into smaller commits and retry each group
- **Max iterations (10)** → see "Auto-Escalation on Logical Failure" — dispatch `/codex:rescue` once before surfacing to user
- **Branch PR budget spent (`pr_branch_cap`, #1259)** → stop. No rescue, no re-run; the operator's `.claude/skip-litmus.local` is the route past it. One exception the cap message names: when this cycle's own lower ceiling set the cap and the cycle has no attempts charged, a PR init with the earlier, higher ceiling restores the remaining budget instead
- **Budget spent, completion owed (#1259)** — the run refuses with "is owed its completion" and leaves `terminal_status` as it was. The lead already passed: do not fix or re-run. Finish the cycle while HEAD is unchanged: `--write-pr-marker`, after `--run-backstop` only if no passing backstop for this HEAD exists yet (the marker refuses without one); a fix commit changes HEAD and can strand the lead artifact. If that backstop FAILs and the run says the FAIL was recorded, the cycle is no longer owed: fix and commit through a plain commit-mode init (#1429), which works only while the lineage itself has attempts left (the retirement keeps them and the ceiling). If that is no longer possible, stop and report (the operator's skip file is the route)
- **Only talk to user when:** PASS, setup_error, pr_branch_cap, codex quota error, infra_failure (codex→builtin chain exhausted OR JSON/schema/timeout fault), or post-rescue still failing

**4. Run Tests & Commit:** Only after review passes, tests pass
```bash
npm test                    # Run test suite
git commit -m "Message"
```

## Auto-Continue Loop (Default Behavior)

**This is the default workflow** - fully automated, silent iteration:

1. Run review (BLOCKING, timeout=600000 — the harness cap) → get result
2. If PASS → done, proceed to tests & commit
3. If FAIL → **silently** fix issues, stage, re-run step 1 (not on `pr_branch_cap`: stop and report; not on an owed completion at the budget: finish it with `--run-backstop` / `--write-pr-marker`; not on `PR-mode review refused:`: nothing was reviewed, follow the message)
4. If TOO LARGE (exit 2) or TIMEOUT (exit 124) → auto-split (see below)
5. Repeat until PASS, max iterations (10), or a spent branch PR budget (`pr_branch_cap`)

**CRITICAL RULES:**
- **NEVER proceed while the review is running** — this is the rule. A commit-mode pass
  fits well inside the cap, so run it blocking and wait for the result.
- **A pass that cannot fit in 10 min** is an UNSOLVED case, not a licence to background
  and carry on. The Bash tool CAPS `timeout` at 600000ms, so a longer blocking call is
  killed mid-review and leaves `review_status: PENDING` and no verdict — and there is
  currently **no verified mechanism that holds the gate across it** (`run_in_background`
  returns immediately; the completion notification is a message, not a block;
  `TaskOutput` can return with the task still running). See #368 and the Execution
  Pattern section. The default `LITMUS_TIMEOUT` is now **540s — under the cap** (#368),
  leaving ~60s of headroom for startup/SAST/context/cleanup, so the review normally
  terminates inside the cap and this rule is satisfiable as written. The tension returns
  if `LITMUS_TIMEOUT` is RAISED to 600s or above, or if those setup phases eat the 60s headroom
  on a very large diff (the reviewer timer starts only after them). The codex path no longer
  widens this window on its own: `_execute_codex` is budget-bounded — each retry gets the
  REMAINING budget rather than a fresh full `LITMUS_TIMEOUT`, so the whole attempt + backoff
  sequence stays within the caller's duration (see the `<CRITICAL>` block below). Then make
  the pass FIT — split the change, or lower the timeout. If you background it anyway, YOU are
  responsible for confirming the process actually EXITED before you act — a wait
  returning is not proof.
- **NO polling/sleep loops** - just use timeout=600000 (the cap); see #368 for the rest
- **NO user interaction** between iterations - fix silently
- **NO verbose progress** - don't narrate each step
- **ONLY talk to user when:** PASS, setup_error, pr_branch_cap, infra_failure (when the codex→builtin chain itself has exhausted or returned infra_failure for JSON-extraction/schema/timeout reasons), or post-rescue still failing (see "Auto-Escalation on Logical Failure" — stall/max-iterations auto-dispatch the `codex:rescue` skill first)

## Auto-Split on Large Diffs

When the review script exits with code **2** (TOO LARGE) or **124** (TIMEOUT), the staged diff is too large for a single review. The script outputs a suggested split plan grouping files by directory.

**What to do on exit code 2 or 124:**

1. Read the script output — it lists staged files with line counts and suggested groups
2. `git reset HEAD` — unstage all files
3. Group files into logical commits (same module/feature together, using the suggestions as a starting point)
4. For each group:
   a. `git add <files in group>`
   b. `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh"`
   c. `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/run-review-loop.sh"` (review loop for this group)
   d. Fix issues if FAIL, re-run until PASS
   e. `git commit -m '<descriptive message for this group>'`
5. Repeat until all files are committed

**Why auto-split:**
- Each commit is logically coherent (not "batch 1 of 3")
- Smaller diffs = faster reviews that complete within timeout
- Better git history with meaningful commit messages
- Prevents crashes from oversized prompts

**Thresholds (commit mode only — PR mode skips size check):** Weighted lines use additions at 1x + deletions at 0.25x (deleted code needs minimal review). Triggers: >800 weighted lines (>2000 for single-file) OR >2000 total raw lines OR >8 staged files. Each of the three is an independent trigger with its own override: `LITMUS_MAX_WEIGHTED_LINES` (the >800 weighted-lines default; single-file diffs use `LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE` instead — raising the former alone does not clear a single-file diff), `LITMUS_MAX_TOTAL_LINES`, `LITMUS_MAX_STAGED_FILES`. A non-numeric value is rejected with a warning and the default is used.

**Merge commits (#514):** a merge's diff-vs-HEAD is everything the merge brings in, so "split into smaller commits" does not apply and raising `LITMUS_MAX_WEIGHTED_LINES` alone will not clear the independent raw-lines ceiling. Raise `LITMUS_MAX_TOTAL_LINES` instead of reaching for `.claude/skip-litmus.local` — the skip would also skip the conflict resolutions, which are the only genuinely new content in a merge. **If the merge exceeds BOTH thresholds** (e.g. 2,100 added lines is both >800 weighted and >2000 total), raising only `LITMUS_MAX_TOTAL_LINES` is not enough: `run-review-loop.sh` checks the weighted count first, so the gate still exits 2 on the untouched 800-line weighted default. Raise the weighted ceiling too — `LITMUS_MAX_WEIGHTED_LINES` (or `LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE` for a single-file diff) — alongside `LITMUS_MAX_TOTAL_LINES`.

**Example:**
```
Claude: "Review detected large diff (847 lines, 12 files). Auto-splitting..."
Claude: "Group 1: src/security/ (3 files, 230 lines)"
  → init → review → PASS → commit "feat: add path guard security module"
Claude: "Group 2: src/workers/ (2 files, 180 lines)"
  → init → review → PASS → commit "feat: add claude code worker"
Claude: "Group 3: src/utils/ (4 files, 290 lines)"
  → init → review → PASS → commit "feat: add utility modules"
Claude: "All groups committed successfully."
```

**State persists in:** `.claude/litmus-state.md`

## Example: Silent Auto-Continue

```
Claude: "Running litmus review for commit 1 (database schema)..."
[Runs 3 iterations silently - user sees nothing]
Claude: "✅ Litmus review PASSED after 3 iterations. Committing..."
git commit -m "feat: Add notification database schema"
```

**Anti-pattern (DO NOT DO THIS):**
```
Claude: "Running review in background..."
Claude: "Still running... 20s"
Claude: "Still running... 40s"
Claude: "Review found 2 issues. Let me fix them..."
Claude: "Fixed! Re-running..."
Claude: "Still running... 20s"
[User falls asleep]
```

<CRITICAL>
<!-- advisory: the real gate is the PreToolUse hook in pre-commit-gate.sh -->
NEVER PROCEED WHILE THE REVIEW IS RUNNING. That is the rule this section enforces.

If you are about to set `run_in_background=True` and then keep working — staging, committing, editing — STOP. That defeats the entire gate: you would commit while review is still running.

**There is no fixed 10-minute wall (#864).** The ceiling is the `timeout` the CALLER passes the Bash tool — **3600000 ms / 60 min** in this Claude Code build per its own tool schema (read 2026-09-18), host- and version-dependent, and no script can introspect it — so *check your own harness rather than trusting this number*. A pass is killed mid-review (leaving `review_status: PENDING` and no verdict) when it exceeds **the `timeout` you actually passed**, which is a budget you control, not a ceiling you are stuck under. The remedy is therefore to give the blocking call a `timeout` that covers `LITMUS_TIMEOUT` *plus* startup/SAST/context-collection/cleanup — and only to split the change when even a generous budget will not do. Backgrounding remains forbidden regardless of budget, because nothing here reliably holds the gate until the process EXITS (`run_in_background` returns at once; the notification is a message; `TaskOutput` can return with the task still running). #368's "no verified compliant path" was reasoned from a `timeout=600000` ceiling this harness does not have; the *invariant* it protects survives, its premise does not.

**Budget the CALLER's `timeout`, not just the reviewer's.** `run-review-loop.sh` gives the reviewer `LITMUS_TIMEOUT` seconds (default **540 = 9 min** — a sensible default budget, not headroom under a cap; see #864). `LITMUS_TIMEOUT` bounds only the reviewer, not the whole script: startup, SAST, context collection and terminal-state cleanup run outside it. So the Bash `timeout` you pass must exceed `LITMUS_TIMEOUT` **plus** those phases, or the script is killed before it writes its terminal status. Raising `LITMUS_TIMEOUT` is supported — raise the call's `timeout` with it. **The codex path no longer widens that window.** `_execute_codex` (`scripts/lib/resolve-cli.sh`) used to give every retry the FULL `LITMUS_TIMEOUT` rather than a remaining/shared budget, so a fast transient failure + backoff + another near-full attempt could exceed 600s of real wall time even though each individual attempt stayed under `LITMUS_TIMEOUT` — and PR mode's `LITMUS_CODEX_RETRIES=5` widened it further (up to ~6x). It is now budget-bounded like the other retry loops: each attempt gets the REMAINING budget, and each backoff is capped so the sleep cannot overrun, so the whole sequence stays within `LITMUS_TIMEOUT`. Consequence to know: **the backoff ladder is an upper bound, not a schedule** — raising `LITMUS_CODEX_RETRIES` alone can no longer buy wall-clock beyond the timeout. Rate-limited attempts fail fast, so the budget still goes almost entirely to sleeping and 540s continues to outwait the per-minute and per-5min windows; to outwait anything longer, raise `LITMUS_TIMEOUT` itself (and raise the caller's Bash `timeout` to match). **The PR-mode Opus backstop is now bounded the same way (#823).** `--run-backstop`'s retry loop had the pre-fix shape exactly: it built the `timeout` wrapper ONCE with the full `LITMUS_PR_BACKSTOP_TIMEOUT` and re-dispatched on rc=124, so three attempts meant three full windows. It now rebuilds the wrapper per attempt with the REMAINING budget, caps each backoff, and treats a real timeout as terminal. **The capture is a file, not a pipe**, for a related reason: a command substitution blocks until the last writer closes the pipe, but the wrapper's timer is cancelled the moment the LEADER is reaped — so a `claude` that exits leaving a descendant on the captured stdout left the caller waiting for that descendant with no clock on it at all, which is the same failure with a different trigger. Neither wrapper arm can cover it (both stop supervising a reaped child); a regular file has no EOF to wait for, so the attempt ends exactly when the leader does. Note what this does **not** fix: nothing reaps an orphaned `claude -p` if the whole script is killed at its `timeout` anyway — probed 2026-09-04 **against the then-assumed 600s ceiling** (retained as a historical measurement, not a current claim about where the ceiling is — #864), the harness **backgrounds** an over-budget Bash call rather than signalling it, so no trap can fire, and `timeout` puts the child in its own process group (verified: shell pgid 36446, child 36456) where a group-directed kill would not reach it either. The budget fix removes the trigger; the residual is the same posture `LITMUS_TIMEOUT` already accepts.

- **Commit mode** — finishes quickly (small diffs; a tiny diff short-circuits before the CLI runs at all). Run it blocking with `timeout=600000`, which comfortably covers the 540s default plus setup. Default.
- **PR mode (deep pass)** — runs at the same 540s default. If a large diff needs more, raise `LITMUS_TIMEOUT` **and** the call's `timeout` together (e.g. `LITMUS_TIMEOUT=1800` with `timeout=1900000`); codex retries no longer widen the window on their own, since each retry is bounded to the REMAINING budget, not a fresh full duration (see above). Splitting the diff is a fallback for when no reasonable budget suffices — it is no longer the first answer (#864). Backgrounding is still not an option at any budget.
- **Timed out at 540s** (review's own timeout fires → `exit 124` → `terminal_status: infra_failure`, gate blocks fail-CLOSED) — that is an HONEST terminal state, not the old silent kill. First ask whether the budget was simply too small — raise `LITMUS_TIMEOUT` and the call's `timeout` together before splitting the change (#864). Because the reviewer's timeout normally fires inside the call's own budget, the script reaches its handler and leaves no stale `PENDING` — but if startup/cleanup overran that margin, or a codex retry sequence pushed real wall time past the call's `timeout`, and it was killed there, discard the stale state FIRST (`init-review-loop.sh --force`, carrying `LITMUS_MODE`).

Never treat a killed-at-the-cap call as a verdict, and never read `$?` for the result — a wrapper such as `run-review-loop.sh > log; echo done` reports the *echo's* status, not the review's. Read the log.
</CRITICAL>

## Execution Pattern

### A. Commit mode — blocking (the default)

```bash
# 0. Initialize first — same reason as pattern B: run-review-loop.sh takes review_mode
#    from the state file OVER $LITMUS_MODE, so a leftover pr-mode state file makes this
#    "commit review" review the BRANCH diff instead of your staged changes (#363).
Bash(command='/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh" 10')

# ✅ CORRECT - blocking, silent
Bash(
    command='/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/run-review-loop.sh"',
    timeout=600000  # 10 min — the harness Bash tool CAPS timeout here; larger values
                    # do not extend it, they are silently clamped and the call is
                    # killed at 10 min. If the pass needs longer, use pattern B —
                    # do NOT raise this number, it has no effect.
)
# Read the LOG for the verdict. The exit code is 0=PASS, 1=FAIL, 2=TOO_LARGE, 124=TIMEOUT,
# but ONLY when you invoke the script directly: a wrapper like `run-review-loop.sh > log;
# echo done` reports the echo's status (0) even on a FAIL.
```

### B. A pass that may exceed your Bash `timeout` — do NOT background it

> **RESOLVED for the case that motivated it — see #864. Do not treat what follows as a
> recipe.** This section was written for "a pass that exceeds the 10-minute cap", and
> there is no such cap: the ceiling is the `timeout` the CALLER passes the Bash tool — **3600000 ms / 60 min** in this Claude Code build per its own tool schema (read 2026-09-18), host- and version-dependent, and no script can introspect it. So the answer to a long deep pass is to RAISE the
> call's `timeout` (and `LITMUS_TIMEOUT` with it) — blocking then suffices, which is what
> the invariant wanted all along. The codex path no longer widens the window on its own
> either: each retry is bounded to the REMAINING budget, not a fresh full
> `LITMUS_TIMEOUT`, so the whole attempt + backoff sequence stays within the caller's
> duration.
>
> What does **not** change: there is still **no verified way to hold the gate across a
> pass that outlives its call**. `run_in_background` returns immediately, the completion
> notification is a message rather than a block, and `TaskOutput` can return with the task
> still running. Every scaffold tried unblocked early — the anti-pattern table below is
> that list, and it cost ten review rounds to compile. Its conclusions stand; only its
> premise (that some passes cannot be given enough budget) was wrong.

The **invariant** is what binds, not a recipe:

1. **Initialize the mode FIRST, and verify it.** `run-review-loop.sh` reads `review_mode`
   from the state file and it **OVERRIDES** `$LITMUS_MODE`. So `LITMUS_MODE=pr` on the
   *run* call alone does nothing if a commit-mode state file exists — your "deep PR
   review" silently reviews `git diff --cached` and the PR gate is bypassed. That is this
   very issue (#363).
   ```bash
   LITMUS_MODE=pr /bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh" 10
   grep review_mode .claude/litmus-state.md    # MUST show: review_mode: "pr"
   ```
   If init REFUSES, read its message before acting — it distinguishes three cases, and
   only one of them is `--force`. A refusal does NOT prove the loop is dead: `active: true`
   cannot tell a killed run from a live one, so `--force`-ing a RUNNING review erases its
   state mid-flight and creates the concurrent-writer race the guard exists to prevent.
   Check whether a reviewer is actually running first; `--force` only the killed case
   (`status=PENDING`, nothing running), and carry the mode when you do:
   `LITMUS_MODE=pr … init-review-loop.sh --force 10`. `--force` does not reset the branch's
    PR budget: PR attempts count per branch until a PR review passes (#1259).
2. **Do not PROCEED while the review runs.** Whatever mechanism you use, you must
   confirm the process actually EXITED — not merely that a wait returned.
3. **Judge on the log AND the exit code** (both — see below), never on a wait returning.

**Reading the verdict — two traps, opposite directions:**

- **A `PASS - No issues` line is NOT success.** The script prints it and THEN writes the diff-bound artifacts; if `write_codex_lead_verdict` or the marker write fails it prints `❌ Could not record…` and exits **1**. Require exit 0 *and* the log.
- **The exit code is only trustworthy when the command is redirect-only**, as above (`… > log 2>&1`). Add anything after it — `; echo done` — and the reported status is the *echo's* `0`, even on a FAIL. That wrapper form is what makes "the deep pass exits 0 on FAIL" look like a script bug when it is the caller's.

**Do not build a poll/sentinel/`Monitor` around this.** Each was tried here and is wrong:

| tempting | why it defeats the gate |
|---|---|
| `Monitor` grepping for a verdict string (or a bare `❌`) | matches mid-run output → returns while the reviewer is still working |
| an `echo SENTINEL=$?` appended after the script, grepped for | the reviewed DIFF can contain that literal, so it can appear in the log before exit |
| any `Monitor timeout_ms` | must exceed `LITMUS_TIMEOUT` (default 540s; more if you raised it) **plus** startup/cleanup, or it unblocks on a live review |
| `LOG=$(mktemp)` in one call, `"$LOG"` in the next | shell variables do NOT persist across tool calls — `$LOG` is empty and the redirect goes nowhere |
| the completion notification alone | it is a message, not a block — nothing prevents you acting before it arrives |

This obeys the `<CRITICAL>` rule: you never PROCEED while the review runs. What the rule forbids is backgrounding **and continuing to work** — staging, committing, editing — which is what actually defeats the gate.

```bash
# ❌ WRONG - background and keep working
Bash(command="...", run_in_background=True)
Edit(...)          # ← the violation: the gate is now bypassed
Bash("git commit") #   you are committing while review is still running

# ❌ WRONG - raising the timeout past the cap
Bash(command="...", timeout=1260000)  # clamped to 600000, killed at 10 min,
                                      # leaves review_status: PENDING and no verdict
```

**If a run IS killed at the cap** it leaves an active state file behind. `init-review-loop.sh` will then refuse (it cannot tell a killed loop from a live one) and — this is the trap — `run-review-loop.sh` reads `review_mode` from that file and it OVERRIDES `$LITMUS_MODE`, so re-running silently reviews the *previous* mode's diff. Discard the stale state, carrying the mode you want:

```bash
LITMUS_MODE=pr /bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh" --force 10
```

**A SETTLED FAIL changes mode without `--force` (#847).** When the state file shows `review_status: "FAIL"` with `terminal_status: "review_findings"` (or its cycle's newest ledger record is a `backstop` FAIL, #1429) and you init the *other* mode, init retires that cycle instead of refusing: the findings history is renamed to `litmus-iteration-history.local.jsonl.<cycle_id>.retired` (never deleted), `iteration` carries over, and the successor keeps the lowest `max_iterations` the lineage has seen. `--auto-pr-review` and the pr-grind commit block take this route automatically. Everything else still refuses — any other PENDING (a killed or live run), `stall`, `max_iterations`, the aborts — and so does a state file written before cycle identity existed (no `cycle_id`): `--force` stays the audited route for those.

State fields this adds: `cycle_id` and `lineage_id` (minted at init, never derived from the tree), `reviewed_diff_hash` (the diff hash captured before each review, FAIL included) and `attempts_consumed` (written at dispatch). Consumption is recorded in `.claude/litmus-lineage.local.jsonl`: one `attempt` per actual dispatch (a re-run after a kill that dispatches again is charged, a run refused before dispatch is not), plus `open`/`retire` records. It is read whole and fail-closed — a missing, empty, symlinked or corrupt ledger for a state that has an identity refuses rather than starting uncounted. The ceiling is enforced across the lineage, so a mode change cannot buy attempts. **PR-mode attempts are also counted per branch** (`<root commit>@<branch>`), across the lineages that fix commits and `--force` open, until a PR review passes (`pr_dual` or `pr_fast`), against the lowest ceiling among the charged PR births: at that budget the run refuses before dispatch with `terminal_status: pr_branch_cap`, leaves the state inactive and logs `litmus-pr-branch-cap` (#1259). A checkout with no branch key (detached HEAD, shallow clone, unborn branch) cannot open or run a PR cycle; stall memory crosses a retirement only when the retired `reviewed_diff_hash` equals the new one, and the inherited record is dropped again once the candidate changes (the cycle's own verdicts are kept). A builtin handoff parks an identity cycle as `infra_failure` with `builtin_handoff` naming its prompt; the writer's PASS for that same prompt completes the cycle like a native PASS, while `--discard` or any later dispatch leaves it for the next review.

Every charged attempt that returns a review is settled in the ledger by one `verdict` record (`status` pass|fail, `settles_seq` = the attempt it settles, the findings `fingerprint`, the cycle's `review_mode`, and the `head_sha` the attempt recorded), appended before any outcome is acted on: stall, FAIL, PASS and completion promise alike. If it cannot be appended, nothing is published: the run exits 1 as `setup_error` with state, iteration and history untouched. The reader refuses the whole ledger (exit 4) on a second settlement of one attempt, a settlement of anything but the cycle's latest attempt, a head other than the attempt's, a mode other than the cycle's, an unknown cycle, any record but an `open` (a `retire` included, for the cycle it retires) for a cycle the ledger never created or under another lineage than its cycle's, or any settlement or `pass` while an earlier charged attempt is unsettled. **An attempt whose run is gone** (killed mid-review, lock orphaned) is never given a verdict: the next run holding the review lock records it as `abandon` (`abandon_reason: interrupted`, at the head it recorded, its debit kept) before charging or completing anything, and two unsettled attempts refuse. An external attempt that falls back to the builtin reviewer is settled as `abandon` (`no_lead_reviewer`) before the handoff is armed, and the writer's builtin PASS records `pass` (`builtin`) before its marker; the excluded-only auto-pass records `pass` (`excluded_only`) before its marker too. One admission check (`ledger_admit`: born under this lineage, not retired, not already closed) guards dispatch and the excluded-only and builtin completions, and a cross-mode init never retires a closed cycle, so state left behind by a crash after a completion is refused — never charged or completed twice; remove that state, the ledger needs no repair. The loop and init resolve state, history, lock and ledger under the repository root the PR marker is published under, whichever subdirectory they are entered from.

**A lead PASS is not a completed PR review.** A cycle whose newest verdict passed is *owed its completion* until a `pass` record closes it, and only these write that `pass`, each before its marker is published: a commit PASS (`review_basis: dispatched`), `--write-pr-marker` once both the Codex-lead and backstop artifacts verify (`pr_dual`, bound to the head the lead verdict reviewed), and the audited `LITMUS_PR_FAST=1` marker (`pr_fast`). A PR lead PASS itself, a missing or stale backstop, or a marker run at a head the lead verdict did not review writes none, so the cycle stays owed; a failed `pass` append publishes no marker. **A backstop FAIL ends the owing (#1429)**: `--run-backstop` appends one `backstop` record (`settles_seq` and `head_sha` of the lead PASS it overrules, the findings `fingerprint`). From there the attempt counts as a FAIL: the reader refuses any `pr_dual` for it, and the fix goes through a plain commit-mode init (next paragraph). It is recorded only for the cycle the lead PASS names, owed on the branch and at the head the backstop reviewed and for the same diff, and only with a high or medium finding; otherwise the run says so and the ledger is left as it was. The reader refuses a review `pass` unless every attempt is settled and the newest verdict passed, in a mode that basis completes, at that verdict's head, once. `--write-pr-marker` with no owed cycle for this checkout writes its marker as before and records nothing — unless minted identity outlived its ledger: a state file naming a cycle the ledger does not hold, or a Codex lead PASS (which names its cycle) whose cycle the ledger neither owes nor has closed, refuses, since a lost or emptied ledger is not a pre-ledger checkout. A `pass` closes a cycle; it discharges nothing.

**With no state file, init finds an unresolved cycle by this checkout's `<root commit>@<branch>` key**, never through state: one whose newest record is a charged `attempt` with no outcome (a killed run), an `abandon`, a `verdict` of either status, or a `backstop` FAIL. Same mode resumes it — no second `open`, count and history kept, so a resumed stall stalls again and an exhausted cycle is refused again (after a verdict the iteration moves on; an unsettled or abandoned attempt is dispatched again at its own). **The other mode refuses at exit 14 and opens nothing: a cycle whose state file is gone is not retired**, so deleting the state of a stall, `max_iterations`, an abort or a killed run cannot turn it into a retirable FAIL. The one exception is a cycle whose newest record is a `backstop` FAIL (#1429): its lead PASS removed the state by design, so init retires it on that record, as it retires a lead FAIL, with `iteration`, attempts and ceiling kept. Every other retirement is the state-present route above. **A PR attempt that finds no lead reviewer (A4)** is charged and settled by `abandon` (`no_lead_reviewer`, same head binding) before its state file is removed, and only for a cycle whose `open`/`retire` carries that key; when it cannot be written, state and history are kept and the run ends `infra_failure`.

**A retirement binds the FAIL it retires on**: when the cycle holds settling records, `retire` carries `retired_from`, that verdict's `fingerprint`, and the `reviewed_diff_hash` and `reviewed_head_sha` of the attempt that FAIL settled — not a later attempt's, not the state file's — while `iteration` and the lineage debits carry every attempt charged since; `max_iterations` is the lower of the request and the lineage ceiling. A cycle whose attempts predate settling records keeps the state-based retirement and is never given a fabricated binding. A retirement journalled with nothing after it is installed again on the next init for its target mode. A checkout with no provable key cannot cold-start past an unresolved cycle; `--force` still opens a new one.

Deferred from the expanded design by the scoped #847 approval, stated so they are not assumed:
- Obligation inheritance and discharge (§6.3): a carried lineage is not proof an obligation was discharged, and no `pass` carries `discharges`, `base_sha` or `review_mode`.
- Reservations and foreign-owner fencing (exit 17), killed-run evidence, and the signed/declared approval envelope (§5.4.6).
- Stall/abort abandon forms and an operator stall discharge: a stall or abort is refused a mode change, resumed only in its own mode, or `--force`d.
- An `open` tail whose state was removed (nothing charged) still cold-starts; the state-present owed-completion resume after a post-verdict `setup_error`.
- The completion-promise exit (A6) writes no `completion_promise` pass and still exits 0 on a non-PASS verdict; A1/A3 zero-dispatch exits write no `pass`.

**Note:** If project has pre-commit hooks, just use `git commit` normally.

## Review Output

JSON format: `{"status": "PASS"|"FAIL", "issues": [{file, line, severity, category, description, suggestion}, ...]}`

- **PASS:** No issues or only low-severity
- **FAIL:** One or more high/medium severity issues

## Terminal status (machine-readable, additive contract)

In addition to the exit-code contract, `run-review-loop.sh` writes a
`terminal_status` field to `.claude/litmus-state.md` immediately before
failure exits (`exit 1` and `exit 124`); `exit 2` (TOO_LARGE) does not set it. Values:

| terminal_status   | Meaning                                                       |
|-------------------|---------------------------------------------------------------|
| `review_findings` | Reviewer produced actionable issues (FAIL path)               |
| `stall`           | Same blocking issues two iterations in a row                  |
| `max_iterations`  | Inner iteration cap reached                                   |
| `infra_failure`   | CLI crash, JSON validation failure, timeout, stderr error    |
| `setup_error`     | Env validation / state-file load failed before main loop     |
| `pr_branch_cap`   | PR mode: the branch's PR attempts since its last passing PR review reached the lowest charged ceiling (#1259). State left inactive; a re-run refuses again |

Automated callers SHOULD prefer this field over stdout marker-matching.
Interactive `/litmus` users see no behavior change.

## Auto-Escalation on Logical Failure (codex-rescue)

When `terminal_status` indicates Claude could not converge — **not** when codex itself crashed — auto-dispatch `/codex:rescue` for a fresh diagnostic pass BEFORE surfacing to the user. This is distinct from the runtime `codex → builtin` chain (which handles *transient* codex errors); this handles *logical* failure where review succeeded but Claude can't act on the findings.

| `terminal_status` | Auto-dispatch `/codex:rescue`? | Rationale |
|---|---|---|
| `stall` | **Yes — once** | Same blocking issues two iters in a row = Claude is stuck. Highest-ROI moment for a second opinion. |
| `max_iterations` | **Yes — once** | 10 iters burned. Rescue is cheaper than dropping back to the user. |
| `infra_failure` | No — surface to user | Codex itself failed (runtime escalation handles transient cases; an `infra_failure` reaching this point means the codex→builtin chain exhausted OR a JSON-extraction/schema/timeout fault occurred — not a code problem rescue could fix). |
| `setup_error` | No — surface to user | Not a code problem. |
| `pr_branch_cap` | No — surface to user | The branch's PR budget is spent. Rescue ends in a confirming re-run, which is what the cap forbids; the operator's skip file is the route. |
| `review_findings` (normal FAIL) | No — let the auto-continue loop fix it | Rescuing routine FAILs burns codex tokens on lint-tier work. |

**Protocol on `stall` / `max_iterations`:**

1. Read the failing issues from `.claude/litmus-state.md` and the iteration history (`.claude/litmus-iteration-history.local.jsonl`)
2. Dispatch the `codex:codex-rescue` subagent via the **Agent tool** (NOT the `/codex:rescue` slash command — slash commands require user input; NOT `Skill(codex:rescue)` either — that re-enters the slash command and can hang). The codex plugin exposes rescue as an agent for programmatic dispatch. Pass: the issues, the staged diff (`git diff --cached`), and prior iteration history as context in the agent prompt.
3. Apply codex's recommended fix
4. Re-run `run-review-loop.sh` **exactly once** — confirm PASS or surface to user
5. **Hard cap: one rescue dispatch per litmus session.** No rescue-then-rescue loops. If the post-rescue run still fails, surface to user with both the original findings and codex's diagnosis. This is a within-session Claude instruction — no file marker is needed; Claude tracks whether it has already dispatched rescue in the current litmus session.

**Anti-patterns:**
- Auto-rescuing on every FAIL — defeats the cost-savings goal; the auto-continue loop already handles routine fixes cheaply
- Rescue-then-rescue chains — caps the cost ceiling at one rescue, no recursion
- Dispatching rescue when codex itself was the failure (`infra_failure`) — rescue can't fix infrastructure issues, and the codex→builtin chain already handled the transient case before infra_failure was emitted

## Violation Recovery

**If already committed without review:**

```bash
# Uncommit (keep changes)
git reset --soft HEAD~1

# If using pre-commit hooks:
git commit -m "Your message"  # Hooks will enforce review

# If using manual approach:
LITMUS_SCRIPTS="${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts"
/bin/bash -p "$LITMUS_SCRIPTS/init-review-loop.sh" 10
/bin/bash -p "$LITMUS_SCRIPTS/run-review-loop.sh"
# Fix issues, iterate until PASS, then commit again
```

**If already pushed:**

```bash
git reset --soft HEAD~1
# Review, fix, iterate until PASS
git push --force-with-lease  # Use with caution
```

## Quick Reference

**With pre-commit hooks (recommended):**
```bash
git add -A              # Stage changes
git commit -m "Message" # Hooks automatically run review
git push                # Push after review passes
```

**Manual approach (if no hooks):**
```bash
git add -A                                                          # Stage changes
LITMUS="${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts"
/bin/bash -p "$LITMUS/init-review-loop.sh" 10                                # Initialize
/bin/bash -p "$LITMUS/run-review-loop.sh"                                    # Review (auto-loops)
# Fix if FAIL, run again until PASS
npm test                                                            # Tests
git commit -m "Message"                                             # Commit
```

## PR Review Mode (Deep — Codex + enforced security backstop)

When the pre-PR gate blocks `gh pr create`, run the deep review: a **Codex deep multi-lens pass** (the lead reviewer, on the full `base...HEAD` diff) plus **ONE independent read-only Opus Security/Bugs backstop agent** (`pr-security-backstop`) for cross-model diversity on the two lenses that gate real harm. The gate is **machine-enforced**: the PR marker is refused unless BOTH a fresh PASS Codex-lead artifact AND a fresh PASS backstop verdict artifact exist, each bound to the current `base...HEAD` `diff_hash`. In PR mode a builtin/non-Codex lead is **fail-closed** (codex is pinned, so a failed Codex falls to builtin — which is rejected).

The backstop is dispatched as a **captured `claude -p` subprocess** by `run-review-loop.sh --run-backstop` — not via the Agent tool with the model retyping the verdict. That retype was indistinguishable from a fabricated verdict (the orchestrating model marking its own required check); capturing the subprocess stdout makes the backstop symmetric with the captured Codex lead (#350).

**Full PR deep-review procedure** — Fast Path, pre-commit-coverage detection (Step 0.5), Codex deep pass, scope-drift detection, the single captured Opus backstop dispatch (`--run-backstop`) + strict verdict artifact, gate decision, degraded states, and marker encoding: **Read `references/pr-review-mode.md`** when the pre-PR gate fires. It is not needed on the common commit path.

## Configuration (Environment Variables)

These govern both commit and PR review modes:
- `BUSDRIVER_REVIEW_CLI=auto` — choose review backend (auto/codex/agy/builtin/none). Per-role routing: `.claude/busdriver.json`
- `LITMUS_MODE=pr` — switches to PR deep review mode
- `LITMUS_PR_BASE=main` — override base branch (auto-prefixed to `origin/<branch>` if no `origin/` prefix; defaults to `origin/HEAD` or `origin/main`)
- `LITMUS_PR_FAST=1` — skip the independent Claude Security/Bugs backstop (codex-only). Audited bypass: writes a distinct `PASS-FAST-<diff_hash>-<epoch>` marker logged as `pr-fast-bypass`; the gate honors it only via its explicit fast-bypass branch, never the normal backstop-gated path.
- **`PASS-EXCLUDED-<diff_hash>-<epoch>` marker (automatic, not an env var):** written by `run-review-loop.sh` when the entire `base...HEAD` diff is excluded from review (lockfile/rules/manifest-only PRs) — **no** reviewer ran because there was nothing reviewable. Logged `pr-excluded-only-autopass`. Accepted only via the same fast-bypass gate branch (diff_hash == current **and** within max-age), never the dual-artifact path. Distinct from `PASS-FAST`, which means the Codex lead ran but the backstop was skipped. Unblocks `gh pr create` for excluded-only branches (#226).
- `LITMUS_PR_BENCHMARK` — **planned follow-up, NOT yet wired** (deferred in ADR 0006; setting it currently has no effect). When built, it would be opt-in and strictly NON-GATING: `1` (= `agy,grok`) or a comma list to run those CLIs as benchmark observers, logging to `.claude/pr-review-benchmark.jsonl` to measure net-new true positives vs the Codex+Opus pair, never affecting the gate. See `references/pr-review-mode.md` → "Benchmark Mode" for the spec.
- `LITMUS_PR_BACKSTOP_MAX_AGE=3600` — freshness window (seconds) for the backstop verdict artifact; older artifacts are rejected (fail-closed).
- `LITMUS_PR_BACKSTOP_MAX_DIFF` — max diff size (bytes) fed to the backstop prompt; an oversize diff fails closed (split the PR) rather than silently truncating to a PASS.
- `LITMUS_PR_BACKSTOP_TIMEOUT=540` — wall-clock budget (seconds) for the WHOLE `--run-backstop` dispatch sequence: every `claude -p` attempt PLUS every backoff sleep. A wrapper is **mandatory**, not best-effort: `timeout` → `gtimeout` → a perl `fork`+`alarm` stand-in (macOS ships neither GNU binary), and if none of the three is on PATH the dispatch is **refused** rather than run unbounded. The wrapper escalates TERM → 5s grace → KILL (`-k`, and the equivalent in the perl arm), because a dispatch that ignores SIGTERM would otherwise outlive the budget and run until the caller's own `timeout` kills the whole call with no verdict; a force-kill surfaces as `137` on the coreutils arm and as `124` on the perl arm — both terminal, so the gate behaves identically and only the diagnostic number is platform-dependent. The perl arm additionally runs with `PERL5OPT`/`PERL5LIB`/`PERLLIB` stripped: they are repo-injectable and would otherwise load attacker code that could forge a clean dispatch envelope (#325 / ADR 0016). After the dispatch returns — on the normal path as well as the timeout one — the wrapper's process GROUP is reaped (TERM, 2s grace, KILL), because a descendant that outlives `claude` still holds the captured stdout and can keep writing to an inode the unlink cannot reclaim; a healthy dispatch leaves nothing alive, so the probe sends no signals and costs no time. A timeout is fail-closed (no artifact, gate stays blocked) and is **never retried** — re-running the same review on the same diff cannot succeed with less budget than the attempt that just ran out. **It used to bound one attempt**, so the sequence could reach `(LITMUS_PR_BACKSTOP_RETRIES + 1) × TIMEOUT` plus backoff — which overruns the caller's Bash `timeout` at *any* setting, since the multiplier does not shrink as the budget grows (#823). The default is 540, matching `LITMUS_TIMEOUT`; it was once justified as headroom under a 600s harness cap, which was a misreading — the ceiling is the `timeout` the CALLER passes the Bash tool — **3600000 ms / 60 min** in this Claude Code build per its own tool schema (read 2026-09-18), host- and version-dependent, and no script can introspect it (#864). It is deliberately **not** clamped from above: raise it if a deep pass needs more, and raise the call's `timeout` to cover it plus the startup/diff/context phases that run before the dispatch. A malformed value (non-digits, `0`, or absurdly long) degrades to the default rather than aborting; it feeds `$(( ))` arithmetic and arrives from repo-injectable env, so it is validated digits-only first (#325 / ADR 0016).
- `LITMUS_CODEX_RETRIES=3` — maximum retry attempts before falling back to builtin. Default: `3` (backoff 30, 60, 120 seconds ≈ 3.5 min, which clears OpenAI's per-minute window). **All of these ladders are upper bounds:** the whole sequence — attempts plus sleeps — is capped at the duration its caller passes, so more retries buy more *chances*, not more wall-clock (see the timeout section above). That cap is `LITMUS_TIMEOUT` on the litmus path (`run-review-loop.sh` passes it explicitly); blueprint-review calls `execute_review` without a duration and so rides its **1200s default** instead. **The most important review paths raise this to 5:** blueprint-review and litmus PR mode both export `LITMUS_CODEX_RETRIES=5` (backoff 30, 60, 120, 240, 480 — nominally ≈ 15.5 min, in practice truncated to the caller's duration: `LITMUS_TIMEOUT` for litmus PR mode, `execute_review`'s 1200s default for blueprint-review; rate-limited attempts fail fast so the budget still goes almost entirely to sleeping and outwaits the per-5min window) because those reviews are the gate of record and have no second provider. Raise for longer patience; lower for faster bail (e.g., `export LITMUS_CODEX_RETRIES=2`). Retries fire on genuine network / rate-limit / 5xx transients (the original EAGAIN failure mode is now bypassed via `--prompt-file` — see Review Protocol above); a timeout is never retried.
- `LITMUS_CODEX_RETRY_DELAY=30` — base retry delay in seconds; each retry doubles it (exponential backoff). Default: `30`. At the default 3 retries the sequence is 30, 60, 120 seconds; on the 5-retry paths (blueprint / PR mode) it extends to 30, 60, 120, 240, 480. From retry 2 onward (t≥90s) the sequence clears OpenAI's per-minute window; by retry 4 (t≥450s, 5-retry paths) it clears the per-5min window. Lower for faster feedback in low-latency environments (e.g., `export LITMUS_CODEX_RETRY_DELAY=5`).
- `LITMUS_CODEX_EFFORT` — reasoning effort for the codex review (`minimal|low|medium|high|xhigh`). **Unset by default**, meaning the codex CLI's own configured effort applies; this skill deliberately does not restate what that default is, because a hardcoded claim about it drifts silently (#331 — check `~/.codex/config.toml` if you need to know). Set it to pin a tier for a run (e.g., `export LITMUS_CODEX_EFFORT=xhigh`); it then applies to **every** attempt, retries included. **PR mode and blueprint-review `unset` it** (`run-review-loop.sh`, `run-design-review-loop.sh`), so those paths follow the CLI config exactly as the pre-commit path does. That is an `unset`, not a deleted line, and the distinction is the whole point: an ambient value is repo-injectable via a committed `settings.json` `env` block (#325 / ADR 0016), so simply not setting it would let a reviewed fork export `minimal` and weaken the reviewer that gates it. Unsetting neutralizes the injection and leaves the tier to `~/.codex/config.toml`, which is operator-owned and outside the repo. **These two paths used to pin `xhigh`** on the argument that a gate of record should not inherit config drift; the pin then became the drifting end itself once the operator config moved off xhigh, and a 671-weighted-line PR diff burned the whole `LITMUS_TIMEOUT` budget twice at a tier nobody runs (#864). Pin a tier again by editing that line; the variable remains a normal override everywhere else (commit mode, ad-hoc runs). Replaces the retired `LITMUS_CODEX_HIGH_FROM` effort ladder, which downgraded reasoning on later retries — retries fire on rate-limits/5xx/timeouts, which less reasoning does not fix, so the ladder only weakened the attempt that finally succeeded.

## Builtin Fallback (Exit Code 3)

When `run-review-loop.sh` exits with code 3, external review paths were exhausted for this run — e.g., no CLI is available, codex failed (transient or non-transient). Handle as follows:

1. Read the prompt path from `<state-dir>/builtin-review-prompt-path.local`, where `<state-dir>` is the same normalized `BUSDRIVER_STATE_DIR` that `run-review-loop.sh` and `write-review-marker.sh` resolve (default `.claude`; an unset or rejected value falls back to `.claude`). Under a customized state dir the default `.claude` path holds no handoff — or a stale one — and the path Step 5 then passes is refused by the writer. `run-review-loop.sh` also echoes the saved prompt path on stderr as it arms the handoff.
2. Read the review prompt from that path
3. Dispatch the `code-reviewer` agent via the Agent tool with the prompt as context. **The agent prompt MUST include:**
   - **Read-only mode:** "Do NOT modify any files. Report only. Do not use the Fix-First pass. Do not use Write or Edit tools."
   - **JSON output format:** "Output your review as a JSON array of issues: `[{\"severity\": \"high|medium|low\", \"file\": \"path\", \"line\": 0, \"description\": \"...\"}]`. If no issues found, output: `[]`"
4. Parse the agent's JSON output for blocking issues: severity must be a string in the exact lowercase enum `high|medium|low`. Every other value (including `LOW` and `LoW`) fails closed and blocks. An issue blocks unless severity is exactly `low`. If parsing fails or the output is not a JSON array of issues, treat as FAIL.
5. If no blocking issues: write the marker via `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/write-review-marker.sh" "<the prompt path from step 1>"` — the `-p` is the **authoritative** hop and must not be dropped to a plain `bash` (#576). The script re-execs itself under `-p`, but that is only a fallback for other callers: by the time it runs, bash has already processed `BASH_ENV` and imported exported functions, either of which can run repo-controlled startup code or shadow the very `exec` that was meant to fix it. This script mints the commit marker, so it is an authorization component (NOT via Write tool — the pre-implementation gate blocks Write to marker files). The path argument is **required** for two reasons, not one. It says which handoff this review belongs to, so a delayed write cannot claim a handoff a later review armed (#790); and the marker is bound to the diff hash captured when *your* review was armed (#576), which is looked up by that prompt file's basename — so without the argument there is no reviewed hash to mint from and the writer refuses rather than re-hashing whatever is staged now. The writer also exits non-zero without writing if another litmus run published a marker while this review was in flight — that marker stands; do not retry the review, re-run `/litmus` only if the commit is actually blocked. A third non-zero case is lock contention (another review in flight). The writer WAITS for that lock — up to `BUSDRIVER_REVIEW_LOCK_WAIT` seconds, default 90 — and publishes if the other run ended without publishing a marker (#794); only if the wait runs out does it exit non-zero, and then nothing is consumed and the handoff stays armed, so re-run the writer with the same prompt path once that run finishes rather than re-reviewing. Raising the env var past ~110s means raising the Bash call's own timeout to match, or the tool kills the writer mid-wait.
6. If blocking issues: report FAIL with issues, fix and re-run — and **disarm this arming** as in Step 7, because nothing else will: the writer is never invoked on this path, so the handoff would otherwise stay armed indefinitely.
7. Clean up: always remove the temp prompt file. Then the handoff path file and its `builtin-review-marker-baseline.local` snapshot, which are **one pair — never delete one without the other**:
   - **The review FAILED (Step 6), or you are abandoning it without calling the writer** — retire the pair with `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/write-review-marker.sh" --discard "<the prompt path from step 1>"` — the `-p` for the same reason as Step 5, and it matters at least as much here: this invocation decides whether a FAILED review stays able to mint a marker, so startup code reached through a plain `bash` could drop the `--discard` and take the ordinary write path instead. Do **not** delete the two files yourself: your own read-then-delete is not atomic against a concurrent exit 3 re-arming them, so it can destroy a newer review's state; `--discard` takes the review lock and refuses if the handoff no longer names your path. `--discard` waits for a contended lock exactly like the write path does (#794). **If the wait runs out it still retires the reviewed-diff hash, so the arming can no longer mint a marker** — but the pair itself survives and nothing else retires it, so re-run the same `--discard` once that run finishes or it blocks the next review from arming its own. Re-run `/litmus` to arm a fresh one.
   - **You called the writer (Step 5)** — leave the pair alone whatever it exited: `write-review-marker.sh` owns their lifecycle from that point. It consumes them itself on a write and on a superseded-marker refusal, and deliberately preserves them in the cases where deleting would break a later run — when the contention wait runs out the handoff stays armed so the write can be retried; when a newer review has re-armed the handoff it consumes nothing because the pair belongs to that run's agent; and when the cycle's ledger completion cannot be recorded (missing, unreadable or failed append) or the marker cannot be written, the whole arming (pair and reviewed-diff hash) stays so the write can be retried with the same prompt path once that is repaired. The arming is spent only after the marker is published, and a retry over a cycle the same arming already closed publishes without recording a second completion.

## Enhanced Review Features

### Short-Circuit Gate (Commit Mode Only)

Small, low-risk commits can skip the Codex CLI review when ALL conditions hold:

- Weighted diff lines < `LITMUS_SHORTCIRCUIT_MAX_LINES` (default **10**)
- SAST findings = 0 (gitleaks, semgrep, shellcheck, trufflehog all clean)
- Markdown findings = 0
- No changed files match the sensitive-path pattern (workflows, secrets, crypto material, lockfiles, env files, IaC)

When all conditions pass, litmus emits `⚡ Short-circuit PASS`, logs the event to `.claude/review-metrics.jsonl` + `.claude/bypass-log.jsonl` (as a distinct `short-circuit-pass` event, NOT a bypass), writes the commit marker, and exits 0 without dispatching Codex.

**Fail-closed:** Any condition failing falls through to normal review.

**Sensitive-path pattern** (hardcoded baseline, extensible):
- `.github/`, `.env*`, `Dockerfile*`, `docker-compose*`
- `*.key`, `*.pem`, `*.p12`
- Lockfiles: `package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `Cargo.lock`, `go.sum`, `uv.lock`, `Pipfile.lock`, `Gemfile.lock`, `composer.lock`
- `*.tf`, `migrations/`, `secrets/`

**Environment variables:**
- `LITMUS_SHORTCIRCUIT_DISABLED=1` — disable short-circuit entirely, always run Codex
- `LITMUS_SHORTCIRCUIT_MAX_LINES=10` — weighted-lines threshold (override for tighter/looser gate)
- `LITMUS_SHORTCIRCUIT_EXTRA_SENSITIVE=<regex>` — append project-specific sensitive paths (e.g., `auth/|db/|billing/`)

**When to tighten:** If you see false short-circuits on important small changes, lower the threshold to 5 or add paths to the sensitive pattern. **When to disable:** Compliance environments where every commit must have LLM review regardless of size.

### SAST Integration (Deterministic)

The review loop automatically runs available static analysis tools before the LLM review:

| Tool | What it catches | Install |
|------|----------------|---------|
| **Semgrep** | Security vulnerabilities, code patterns | `pip install semgrep` |
| **ShellCheck** | Shell script bugs, quoting issues | `brew install shellcheck` |
| **TruffleHog** | Leaked secrets and credentials | `brew install trufflehog` |

SAST findings are deterministic (not LLM-generated) and merge with LLM findings in the final output. Missing tools are skipped gracefully.

**Environment variables:**
- `LITMUS_SKIP_SAST=1` — skip all SAST scanning
- `LITMUS_SAST_TIMEOUT=30` — per-tool timeout in seconds (default: 30)
- `LITMUS_SHELLCHECK_ENABLE=check-extra-masked-returns,check-set-e-suppressed,quote-safe-variables,require-double-brackets` — ShellCheck optional checks to enable (default: curated list targeting audit gaps). Set to `all` to enable everything, or narrow to specific checks

### Smart Context (Cross-File)

The review loop automatically collects cross-file context:
- Extracts function names from changed hunks
- Finds callers of changed functions across the repo
- Traces importers of changed files
- Injects this context into the review prompt

This enables the LLM to catch broken contracts, renamed parameters, and cross-file bugs.

**Environment variables:**
- `LITMUS_SKIP_CONTEXT=1` — skip smart context collection
- `LITMUS_MAX_CONTEXT_LINES=50` — max context lines per function (validated numeric)
- `LITMUS_MAX_FUNCTIONS=10` — max functions to trace (validated numeric)
- `LITMUS_MAX_CONTEXT_DIFF_BYTES=262144` — skip enrichment (extraction + caller/importer grep) when the diff exceeds this many bytes (default: 256 KiB). Guards against the regex extractor stalling on huge single-file data diffs (minified JSON, NDJSON, lockfiles)
- `LITMUS_MAX_CONTEXT_LINE_BYTES=4000` — skip enrichment when any diff line is longer than this (default: 4000; long minified/data lines trigger pathological regex backtracking)
- `LITMUS_CONTEXT_TIMEOUT=15` — per-operation timeout (s) for extraction and caller/importer grep; fails open to empty context (default: 15)

### Docs Consistency

The review loop checks for doc/code mismatches:
- Finds README/docs files that reference changed code
- Injects relevant doc snippets into the review prompt
- LLM flags stale docs, wrong examples, missing documentation
- PR deep review includes a dedicated docs-consistency agent (6th agent)

**Environment variables:**
- `LITMUS_DOCS_CONTEXT=1` — enable docs context collection (default: off)
- `LITMUS_MAX_DOC_SNIPPETS=5` — max doc file snippets to include (validated numeric)
- `LITMUS_MAX_ENRICHMENT_LINES=100` — max lines of smart-context and docs-context injected into prompt (validated numeric)

### Metrics Persistence

Every litmus review automatically logs its outcome to `.claude/review-metrics.jsonl`:

- Status (PASS/FAIL), issue count, severity breakdown (`high`/`medium`/`low`)
- Iteration number, review CLI used, review mode (commit/pr)
- Commit SHA, branch name, diff size

**Report dashboard:** `bash scripts/litmus-metrics-report.sh`

```bash
# View recent reviews
bash scripts/litmus-metrics-report.sh --recent 10

# Full dashboard (pass rate, severity distribution, avg iterations)
bash scripts/litmus-metrics-report.sh

# Raw JSONL data
bash scripts/litmus-metrics-report.sh --raw
```

**Environment variables:**
- `LITMUS_METRICS_FILE=path` — override metrics file location (default: `.claude/review-metrics.jsonl`)

### Markdown Validation

When `.md` files are staged, the review loop runs:
- **markdownlint** (if installed) — lint violations
- **URL validation** (opt-in) — broken links

**Environment variables:**
- `LITMUS_SKIP_MARKDOWN=1` — skip markdown checks
- `LITMUS_CHECK_URLS=1` — enable URL validation (disabled by default — slow)

## User-Created Skip File

When the user wants to bypass litmus review (e.g., upstream-only syncs with no custom code), they create `.claude/skip-litmus.local` manually in their terminal.

**Litmus-specific behavior:**

| | Pre-commit | Pre-PR |
|---|---|---|
| Triggered by | `git commit` | `gh pr create` |
| On <30s rejection | gate **preserves** the file (still ages naturally — wait the remainder of 30s and retry) | gate **deletes** the file (user must `touch` again) |

Both gates use the same skip file (`.claude/skip-litmus.local`) and both enforce a 30-second timing heuristic against self-bypass.

**Full protocol** — verbatim message template (with `<GATE>` substitution), `Monitor`-based 35s wait pattern, and hard rules (NEVER create the skip file yourself, NEVER verify via Bash, etc.) — lives canonically in `skills/blueprint-review/SKILL.md` → "User-Created Skip File". The protocol is identical across all busdriver gates; only the per-gate variations in the table above differ.

## Key Principles

1. **Review before commit** - No exceptions
2. **Silent auto-continue** - Fix and re-review without talking to user
3. **Max iterations safety** - Stop at 10, ask user
4. **Blocking execution** - Run with timeout=600000 (the harness cap). Never PROCEED while
   the review runs; a pass that exceeds the cap is unsolved — see CRITICAL RULES / #368
5. **Structured output** - Parse JSON for status and issues
6. **Test after pass** - Run test suite before committing
7. **Split large commits** - If >800 weighted lines (override: `LITMUS_MAX_WEIGHTED_LINES`), split into logical commits FIRST. Merge commits can't be split — raise `LITMUS_MAX_TOTAL_LINES` (#514). PR mode skips size check.
8. **Staged-only scope** - Reviews only `git diff --cached`, not unstaged/untracked files
9. **Iteration memory** - Previous findings are injected into the next pass to prevent re-reporting
10. **Convergence cap** - Max 3 new issues per iteration to ensure the loop converges
11. **Shell-aware review** - Prompt includes targeted checklists for shell scripting (portability, CWD safety, cleanup ordering, timeout fail-open, boolean normalization) and documentation accuracy (factual claims cross-referenced against code), added based on empirical coverage audit (19% baseline vs paid tools)

## Convergence System

The review loop uses three mechanisms to ensure convergence:

**Scope control:** The prompt includes the staged diff (`git diff --cached`) explicitly, so the LLM reviews exactly what will be committed — not unstaged work or untracked files.

**Iteration history:** After each FAIL, the issues found are saved to `.claude/litmus-iteration-history.local.jsonl`. On the next iteration, this history is injected into the prompt so the LLM knows what was already reported and can focus on verifying fixes. This file is per-loop-run — `init-review-loop.sh` clears it on init and a PASS clears it too, except that retiring a settled FAIL into the other mode archives it by rename instead (see the #847 note above). Each record carries the `cycle_id` that wrote it, because one history file serves the whole state dir while recovery matches a cycle by (root commit, branch): a resume keeps the findings only when the newest record is provably its own, a retirement archives them only then too, and otherwise the file is discarded rather than inherited from — or archived under — another branch's cycle. Admission refuses the cycle itself on the same grounds: a cycle born on one (root commit, branch) is never charged from another.

**Cross-run PR history (#811):** per-run history is right for commit mode (the staged diff is gone after the commit) but wrong for PR mode, where the diff is `base...HEAD` and every re-triggered `gh pr create` reviews a strictly larger superset. PR mode therefore records each verdict — PASS and FAIL — stamped with BOTH ends of the diff it reviewed (the commit and the merge-base), and injects that store instead of the per-run file. An entry is shown only while its commit is still an ancestor of `HEAD` **and** its recorded merge-base still equals the current one, so a rebase, force-push, retarget, or merged PR drops it and the next pass starts cold — the pre-#811 behaviour. **It does not narrow what PR mode reads:** the reviewer still gets the full `base...HEAD` diff every pass. Cap the injected entries with `LITMUS_PR_HISTORY_MAX` (default 20) and their lifetime with `LITMUS_PR_HISTORY_MAX_AGE` seconds (default 604800 — one week). The age cap is a containment control, not housekeeping: the ancestry and merge-base filters bind a record to a *scope*, never to a lifetime, so a verdict whose wording was shaped by a particular diff hunk stays valid to them long after that hunk is deleted. Stored findings are reviewer prose *about* a diff and can echo it verbatim, so they are injected as explicitly untrusted data with control characters stripped, angle brackets escaped (a finding must not be able to close the element it sits in), and each field length-clamped.

The store lives **outside the repository** — `<password-db home>/.claude/litmus-pr-history/<root-commit>.jsonl`, not `$STATE_DIR` — and that location is the security design, not a detail. Unlike a gate marker (read as a token) or the per-run history (cleared before every load), this store persists by design and its contents are injected into the reviewer's prompt under trusted framing; in-tree it would be a prompt-injection channel the reviewed branch owns. Every in-tree variant leaks: gitignore is not a trust boundary (`git add -f`), a pathname check misses a differently-cased entry on a case-insensitive filesystem, a listing scoped to `$STATE_DIR` misses a committed symlink, and even an inode scan over every tracked file misses a gitlink. The home comes from the password database rather than `$HOME`, which a committed `settings.json` `env` block can set (#325 / ADR 0016). It is **not** a gate marker and is deliberately not wired into `design-clear.sh --skip`; deleting it costs one cold review.

**Convergence rules in prompt:**
- Do NOT re-report fixed issues from previous iterations
- Only report NEW issues not seen in any previous iteration
- Maximum 3 new issues per iteration
- If all previous issues are fixed and no new issues found, return PASS

History is cleared on PASS or on `init-review-loop.sh` (fresh start).

## Additional Resources

- **`references/troubleshooting.md`** - Read when you hit an error or unexpected behavior

---

**Remember:** This is a BLOCKING requirement. Code cannot be committed, pushed, or deployed without passing review.
