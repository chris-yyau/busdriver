# Litmus: Long, Killed and Blocked Reviews

> Loaded on demand by `litmus/SKILL.md` when a review exits 124, was killed, may need more than 10 minutes, or init refuses because a loop is active.

## Auto-Continue Loop (Default Behavior)

**This is the default workflow** - fully automated, silent iteration:

1. Run review (BLOCKING, timeout=600000) → get result
2. If PASS → done, proceed to tests & commit
3. If FAIL → **silently** fix issues, stage, re-run step 1 (not on `pr_branch_cap`: stop and report; not on an owed completion at the budget: finish it with `--run-backstop` / `--write-pr-marker`; not on `PR-mode review refused:`: nothing was reviewed, follow the message)
4. If TOO LARGE (exit 2), or still TIMEOUT (exit 124) with a generous budget → auto-split (see `large-diffs.md`)
5. Repeat until PASS, max iterations (10), or a spent branch PR budget (`pr_branch_cap`)

**CRITICAL RULES:**
- **NEVER proceed while the review is running** — this is the rule. A commit-mode pass
  fits well inside `timeout=600000`, so run it blocking and wait for the result.
- **A pass that needs longer** gets a bigger budget, never the background: raise
  `LITMUS_TIMEOUT` and the call's `timeout` together (see the `<CRITICAL>` block below), and
  split the change only when even a generous budget will not do. A call killed mid-review leaves
  `review_status: PENDING` and no verdict, and there is **no verified mechanism that holds
  the gate across it** (see Execution Pattern B). If you background it anyway, YOU are
  responsible for confirming the process actually EXITED before you act — a wait returning
  is not proof.
- **NO polling/sleep loops** - just make one blocking call whose `timeout` covers the pass
- **NO user interaction** between iterations - fix silently
- **NO verbose progress** - don't narrate each step
- **ONLY talk to user when:** PASS, setup_error, pr_branch_cap, infra_failure (when the codex→builtin chain itself has exhausted or returned infra_failure for JSON-extraction/schema/timeout reasons), or post-rescue still failing (see `not-converging.md` — stall/max-iterations auto-dispatch the `codex:rescue` skill first)

<CRITICAL>
<!-- advisory: the real gate is the PreToolUse hook in pre-commit-gate.sh -->
NEVER PROCEED WHILE THE REVIEW IS RUNNING. That is the rule this section enforces.

If you are about to set `run_in_background=True` and then keep working — staging, committing, editing — STOP. That defeats the entire gate: you would commit while review is still running.

**There is no fixed 10-minute wall (#864).** The ceiling is the `timeout` the CALLER passes the Bash tool — **3600000 ms / 60 min** in this Claude Code build per its own tool schema (read 2026-09-18), host- and version-dependent, and no script can introspect it — so *check your own harness rather than trusting this number*. A pass is killed mid-review (leaving `review_status: PENDING` and no verdict) when it exceeds **the `timeout` you actually passed**, which is a budget you control, not a ceiling you are stuck under. The remedy is therefore to give the blocking call a `timeout` that covers `LITMUS_TIMEOUT` *plus* startup/SAST/context-collection/cleanup — and only to split the change when even a generous budget will not do. Backgrounding remains forbidden regardless of budget, because nothing here reliably holds the gate until the process EXITS (`run_in_background` returns at once; the notification is a message; `TaskOutput` can return with the task still running).

**Budget the CALLER's `timeout`, not just the reviewer's.** `run-review-loop.sh` gives the reviewer `LITMUS_TIMEOUT` seconds (default **540 = 9 min** — a sensible default budget, not headroom under a cap; see #864). `LITMUS_TIMEOUT` bounds only the reviewer, not the whole script: startup, SAST, context collection and terminal-state cleanup run outside it. So the Bash `timeout` you pass must exceed `LITMUS_TIMEOUT` **plus** those phases, or the script is killed before it writes its terminal status. Raising `LITMUS_TIMEOUT` is supported — raise the call's `timeout` with it. **The codex path no longer widens that window.** `_execute_codex` (`scripts/lib/resolve-cli.sh`) used to give every retry the FULL `LITMUS_TIMEOUT` rather than a remaining/shared budget, so a fast transient failure + backoff + another near-full attempt could exceed 600s of real wall time even though each individual attempt stayed under `LITMUS_TIMEOUT` — and PR mode's `LITMUS_CODEX_RETRIES=5` widened it further (up to ~6x). It is now budget-bounded like the other retry loops: each attempt gets the REMAINING budget, and each backoff is capped so the sleep cannot overrun, so the whole sequence stays within `LITMUS_TIMEOUT`. Consequence to know: **the backoff ladder is an upper bound, not a schedule** — raising `LITMUS_CODEX_RETRIES` alone can no longer buy wall-clock beyond the timeout. Rate-limited attempts fail fast, so the budget still goes almost entirely to sleeping and 540s continues to outwait the per-minute and per-5min windows; to outwait anything longer, raise `LITMUS_TIMEOUT` itself (and raise the caller's Bash `timeout` to match). **The PR-mode Opus backstop is now bounded the same way (#823).** `--run-backstop`'s retry loop had the pre-fix shape exactly: it built the `timeout` wrapper ONCE with the full `LITMUS_PR_BACKSTOP_TIMEOUT` and re-dispatched on rc=124, so three attempts meant three full windows. It now rebuilds the wrapper per attempt with the REMAINING budget, caps each backoff, and treats a real timeout as terminal. **The capture is a file, not a pipe**, for a related reason: a command substitution blocks until the last writer closes the pipe, but the wrapper's timer is cancelled the moment the LEADER is reaped — so a `claude` that exits leaving a descendant on the captured stdout left the caller waiting for that descendant with no clock on it at all, which is the same failure with a different trigger. Neither wrapper arm can cover it (both stop supervising a reaped child); a regular file has no EOF to wait for, so the attempt ends exactly when the leader does. Note what this does **not** fix: nothing reaps an orphaned `claude -p` if the whole script is killed at its `timeout` anyway — probed 2026-09-04 **against the then-assumed 600s ceiling** (retained as a historical measurement, not a current claim about where the ceiling is — #864), the harness **backgrounds** an over-budget Bash call rather than signalling it, so no trap can fire, and `timeout` puts the child in its own process group (verified: shell pgid 36446, child 36456) where a group-directed kill would not reach it either. The budget fix removes the trigger; the residual is the same posture `LITMUS_TIMEOUT` already accepts.

- **Commit mode** — finishes quickly (small diffs; a tiny diff short-circuits before the CLI runs at all). Run it blocking with `timeout=600000`, which comfortably covers the 540s default plus setup. Default.
- **PR mode (deep pass)** — runs at the same 540s default. If a large diff needs more, raise `LITMUS_TIMEOUT` **and** the call's `timeout` together (e.g. `LITMUS_TIMEOUT=1800` with `timeout=1900000`); codex retries no longer widen the window on their own, since each retry is bounded to the REMAINING budget, not a fresh full duration (see above). Splitting the diff is a fallback for when no reasonable budget suffices — it is no longer the first answer (#864). Backgrounding is still not an option at any budget.
- **Timed out at 540s** (review's own timeout fires → `exit 124` → `terminal_status: infra_failure`, gate blocks fail-CLOSED) — that is an HONEST terminal state, not the old silent kill. First ask whether the budget was simply too small — raise `LITMUS_TIMEOUT` and the call's `timeout` together before splitting the change (#864). Because the reviewer's timeout normally fires inside the call's own budget, the script reaches its handler and leaves no stale `PENDING` — but if startup/cleanup overran that margin, or a codex retry sequence pushed real wall time past the call's `timeout`, and it was killed there, discard the stale state FIRST (`init-review-loop.sh --force`, carrying `LITMUS_MODE`).

Never treat a call killed at its `timeout` as a verdict, and never read `$?` for the result — a wrapper such as `run-review-loop.sh > log; echo done` reports the *echo's* status, not the review's. Read the log.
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
    timeout=600000  # covers the 540s default plus setup; raise it together with
                    # LITMUS_TIMEOUT for a longer pass (pattern B)
)
# Read the LOG for the verdict. The exit code is 0=PASS, 1=FAIL, 2=TOO_LARGE, 124=TIMEOUT,
# but ONLY when you invoke the script directly: a wrapper like `run-review-loop.sh > log;
# echo done` reports the echo's status (0) even on a FAIL.
```

### B. A pass that may exceed your Bash `timeout` — do NOT background it

> **Raise the call's `timeout`, and `LITMUS_TIMEOUT` with it** (#864, see the `<CRITICAL>`
> block above) — blocking then suffices.
>
> There is still **no verified way to hold the gate across a pass that outlives its call**.
> `run_in_background` returns immediately, the completion notification is a message rather
> than a block, and `TaskOutput` can return with the task still running. Every scaffold
> tried unblocked early — the anti-pattern table below is that list.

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

- **A `PASS - No blocking issues` line is NOT success.** The script prints it and THEN writes the diff-bound artifacts; if `write_codex_lead_verdict` or the marker write fails it prints `❌ Could not record…` and exits **1**. Require exit 0 *and* the log.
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
```

**If a run IS killed at its `timeout`** it leaves an active state file behind. `init-review-loop.sh` will then refuse (it cannot tell a killed loop from a live one) and — this is the trap — `run-review-loop.sh` reads `review_mode` from that file and it OVERRIDES `$LITMUS_MODE`, so re-running silently reviews the *previous* mode's diff. Discard the stale state, carrying the mode you want:

```bash
LITMUS_MODE=pr /bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh" --force 10
```

**A settled FAIL changes mode with a plain init, without `--force`:** see `../SKILL.md`.

**Note:** If project has pre-commit hooks, just use `git commit` normally.
