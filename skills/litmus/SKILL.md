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
1. Run `run-review-loop.sh` as a BLOCKING bash call (timeout=600000 covers the default
   review budget; for a longer pass raise `LITMUS_TIMEOUT` and the call's `timeout` together)
2. Wait for the result — NEVER proceed while it runs. Backgrounding to keep working is forbidden.
3. If FAIL with `terminal_status: review_findings`: fix issues silently, re-run — do NOT ask user between iterations (except `terminal_status: pr_branch_cap`: the branch's PR budget is spent — stop and report; and except a spent budget whose cycle "is owed its completion": finish it with `--run-backstop` / `--write-pr-marker` at the same HEAD, never a fix commit; and except `PR-mode review refused:` (including a finished cycle) — nothing was dispatched, so any findings still in the state are not this run's: follow the message, do not fix)
4. If PASS: proceed to tests and commit
5. NEVER use `--no-verify` or skip hooks to bypass review
</EXTREMELY-IMPORTANT>

## References

Each file below holds one part of this skill. Read it completely when its row applies, before you act. If a file you need cannot be read, stop and say so. After a compaction, Read it again: only this page is kept.

| When | Read |
|---|---|
| The review exits 2 (too large), or you are committing a merge | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/large-diffs.md` |
| The review exits 124 or was killed, may need more than 10 minutes, or init refuses because a loop is active | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/long-reviews.md` |
| `terminal_status` is `stall`, `max_iterations`, `infra_failure` or `setup_error` | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/not-converging.md` |
| The review exits 3 (no external reviewer) | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/builtin-fallback.md` |
| The pre-PR gate blocks `gh pr create` | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/pr-review-mode.md` |
| A refusal names a cycle, the lineage ledger, a missing branch key or an owed completion | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/cycle-ledger.md` |
| You need a `LITMUS_*` variable, or the short-circuit, SAST, context or metrics rules | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/configuration.md` |
| Something was committed or pushed without review, or you want the reasons behind these rules | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/background.md` |
| Any other error | `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/troubleshooting.md` |

The reference files write the plugin root as a variable, and a Bash call does not have it. Put this path in its place: `${CLAUDE_PLUGIN_ROOT}`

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

Use this only if pre-commit hooks aren't available. Stage the whole change first: a commit review sees only the index.

**1. Initialize:** `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh"`
   (Defaults to 10 max iterations)

   Use the plugin-root path INLINE and QUOTED. A shell variable set in one Bash
   call does not survive into the next, so a separate "set the path first" step
   silently expands to `/skills/...` and fails with exit 127; the quotes keep a
   plugin root containing whitespace from splitting.

**2. Run Review (BLOCKING - wait for result):**
```bash
Bash(
    command='/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/run-review-loop.sh"',
    timeout=600000  # covers the 540s default plus setup; for a longer pass raise it
                    # together with LITMUS_TIMEOUT (see ${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/long-reviews.md)
)
```

**3. Auto-Continue Loop (fully silent):**
- **PASS (exit 0, and the log does not say `Review loop is not active`)** → Proceed to step 4 (tests & commit)
- **FAIL (exit 1)** → If the run refused, follow its message. Otherwise read `terminal_status` in the state file: any value but `review_findings` → no fix round, go by the table above and the stops below. `review_findings` → **silently** fix all issues, stage, re-run step 2
  - Do NOT show user each iteration
  - Do NOT ask for permission between iterations
  - Do NOT use background tasks or polling
- **TOO LARGE (exit 2)** → Auto-split into smaller commits: Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/large-diffs.md`
- **TIMEOUT (exit 124)** → Raise `LITMUS_TIMEOUT` and the call's `timeout` together to a generous budget (e.g. `LITMUS_TIMEOUT=1800` with `timeout=1900000`) and re-run; split into smaller commits only if that still times out
- **Max iterations (10)** → Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/not-converging.md` — dispatch `/codex:rescue` once before surfacing to user
- **Branch PR budget spent (`pr_branch_cap`, #1259)** → stop. No rescue, no re-run; the operator's `.claude/skip-litmus.local` is the route past it. One exception the cap message names: when this cycle's own lower ceiling set the cap and the cycle has no attempts charged, a PR init with the earlier, higher ceiling restores the remaining budget instead
- **Budget spent, completion owed (#1259)** — the run refuses with "is owed its completion" and leaves `terminal_status` as it was. The lead already passed: do not fix or re-run. Finish the cycle while HEAD is unchanged: `--write-pr-marker`, after `--run-backstop` only if no passing backstop for this HEAD exists yet (the marker refuses without one); a fix commit changes HEAD and can strand the lead artifact. If that backstop FAILs and the run says the FAIL was recorded, the cycle is no longer owed: fix and commit through a plain commit-mode init (#1429), which works only while the lineage itself has attempts left (the retirement keeps them and the ceiling). If that is no longer possible, stop and report (the operator's skip file is the route)
- **Only talk to user when:** PASS, setup_error, pr_branch_cap, codex quota error, infra_failure (codex→builtin chain exhausted OR JSON/schema/timeout fault), or post-rescue still failing

**4. Run Tests & Commit:** Only after review passes, tests pass
```bash
npm test                    # Run test suite
git commit -m "Message"
```

## While a Review Runs

- NEVER PROCEED WHILE THE REVIEW IS RUNNING: no staging, committing or editing. Make one blocking call, with no background task, poll or `Monitor`.
- Initialize once before the first run of a commit, and not before a re-run after a FAIL. `run-review-loop.sh` takes `review_mode` from the state file over `$LITMUS_MODE`, so a leftover state file reviews the wrong diff (#363). That file is `<state-dir>/litmus-state.md` under the repository root; `<state-dir>` is `.claude`, as this page and its references write it, or the `BUSDRIVER_STATE_DIR` that the scripts accepted. If init refuses, do not run the review: Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/long-reviews.md`. For a PR review, check first that the state file shows `review_mode: "pr"`.
- Run the script directly, without `; echo` or a pipe after it, or the exit code is not the review's. Only exit 0 is success: a PASS line with another exit code is not. `Review loop is not active` also exits 0, but nothing was reviewed: if the state file has a `terminal_status`, Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/not-converging.md` before anything else; if it has none, initialize and run again. A call killed at its `timeout` is not a verdict.
- Talk to the user only on a PASS or on the stops listed in step 3.

**A settled FAIL changes mode with a plain init, without `--force`** (#847): a state file with a `cycle_id`, `review_status: "FAIL"` and `terminal_status: "review_findings"`, or a cycle whose newest ledger record is a `backstop` FAIL (#1429). For anything else about cycles, Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/cycle-ledger.md`: when init, the loop or the marker writer refuses over a cycle, the lineage ledger, a missing branch key or an owed completion; and before you remove `.claude/litmus-state.md`. If you cannot read that file, stop and report the refusal.

## PR Review Mode (Deep — Codex + enforced security backstop)

When the pre-PR gate blocks `gh pr create`, run the deep review: a **Codex deep multi-lens pass** (the lead reviewer, on the full `base...HEAD` diff) plus **ONE independent read-only Opus Security/Bugs backstop agent** (`pr-security-backstop`) for cross-model diversity on the two lenses that gate real harm. The gate is **machine-enforced**: the PR marker is refused unless BOTH a fresh PASS Codex-lead artifact AND a fresh PASS backstop verdict artifact exist, each bound to the current `base...HEAD` `diff_hash`. In PR mode a builtin/non-Codex lead is **fail-closed** (codex is pinned, so a failed Codex falls to builtin — which is rejected).

The backstop is dispatched as a **captured `claude -p` subprocess** by `run-review-loop.sh --run-backstop` — not via the Agent tool with the model retyping the verdict. That retype was indistinguishable from a fabricated verdict (the orchestrating model marking its own required check); capturing the subprocess stdout makes the backstop symmetric with the captured Codex lead (#350).

**Full PR deep-review procedure** — Fast Path, pre-commit-coverage detection (Step 0.5), Codex deep pass, scope-drift detection, the single captured Opus backstop dispatch (`--run-backstop`) + strict verdict artifact, gate decision, degraded states, and marker encoding: **Read `${CLAUDE_PLUGIN_ROOT}/skills/litmus/references/pr-review-mode.md`** when the pre-PR gate fires. It is not needed on the common commit path.

## User-Created Skip File

When the user wants to bypass litmus review (e.g., upstream-only syncs with no custom code), they create `.claude/skip-litmus.local` manually in their terminal.

**Litmus-specific behavior:**

| | Pre-commit | Pre-PR |
|---|---|---|
| Triggered by | `git commit` | `gh pr create` |
| On <30s rejection | gate **preserves** the file (still ages naturally — wait the remainder of 30s and retry) | gate **deletes** the file (user must `touch` again) |

Both gates use the same skip file (`.claude/skip-litmus.local`) and both enforce a 30-second timing heuristic against self-bypass.

**Full protocol** — verbatim message template (with `<GATE>` substitution), `Monitor`-based 35s wait pattern, and hard rules (NEVER create the skip file yourself, NEVER verify via Bash, etc.) — lives canonically in `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/skip-file-protocol.md`. The protocol is identical across all busdriver gates; only the per-gate variations in the table above differ.

---

**Remember:** This is a BLOCKING requirement. Code cannot be committed, pushed, or deployed without passing review.
