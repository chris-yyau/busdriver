# Litmus: Output, Terminal Status and Escalation

> Loaded on demand by `litmus/SKILL.md` when `terminal_status` is `stall`, `max_iterations`, `infra_failure` or `setup_error`.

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
4. Re-run `run-review-loop.sh` **exactly once** — confirm PASS or surface to user. If it says `Review loop is not active`, nothing was reviewed (a stopped state file with no `cycle_id`): run a plain init once, then make that one confirming run. After `max_iterations` with a `cycle_id` in the state file, skip this step: no attempt is left, so the loop and a plain init both refuse. Stop and give the user the findings, codex's diagnosis and the fix you applied; a new cycle (`--force`) is their decision
5. **Hard cap: one rescue dispatch per litmus session.** No rescue-then-rescue loops. If the post-rescue run still fails, surface to user with both the original findings and codex's diagnosis. This is a within-session Claude instruction — no file marker is needed; Claude tracks whether it has already dispatched rescue in the current litmus session.

**Anti-patterns:**
- Auto-rescuing on every FAIL — defeats the cost-savings goal; the auto-continue loop already handles routine fixes cheaply
- Rescue-then-rescue chains — caps the cost ceiling at one rescue, no recursion
- Dispatching rescue when codex itself was the failure (`infra_failure`) — rescue can't fix infrastructure issues, and the codex→builtin chain already handled the transient case before infra_failure was emitted

## Convergence System

The review loop uses three mechanisms to ensure convergence:

**Scope control:** The prompt includes the staged diff (`git diff --cached`) explicitly, so the LLM reviews exactly what will be committed — not unstaged work or untracked files.

**Iteration history:** After each FAIL, the issues found are saved to `.claude/litmus-iteration-history.local.jsonl`. On the next iteration, this history is injected into the prompt so the LLM knows what was already reported and can focus on verifying fixes. This file is per-loop-run — `init-review-loop.sh` clears it on init and a PASS clears it too, except that retiring a settled FAIL into the other mode archives it by rename instead (see `cycle-ledger.md`). Each record carries the `cycle_id` that wrote it, because one history file serves the whole state dir while recovery matches a cycle by (root commit, branch): a resume keeps the findings only when the newest record is provably its own, a retirement archives them only then too, and otherwise the file is discarded rather than inherited from — or archived under — another branch's cycle. Admission refuses the cycle itself on the same grounds: a cycle born on one (root commit, branch) is never charged from another.

**Cross-run PR history (#811):** PR mode injects its own store of earlier verdicts instead of this file. See `pr-review-mode.md` → "Cross-Run PR History".

**Convergence rules in prompt:**
- Do NOT re-report fixed issues from previous iterations
- Only report NEW issues not seen in any previous iteration
- Report all issues upfront, at most 10 per review
- If all previous issues are fixed and no new issues found, return PASS

History is cleared on PASS or on `init-review-loop.sh` (fresh start).
