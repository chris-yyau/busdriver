---
name: blueprint-review
description: >
  Use after writing implementation plans, architecture documents, or design specs,
  before implementation begins. Required for validating strategic and technical soundness.
  Trigger on "design review", "review plan", "review design", "blueprint review",
  "design-reviewer", or when design docs are flagged by the PostToolUse hook.
---

# Blueprint Review (Three-Tier, Claude Arbiter)

AI-powered design review using Agy + Codex + Grok (parallel) with a **fresh Claude subagent** as the arbiter (never the plan-authoring session — see `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/arbiter-dispatch.md`).

<EXTREMELY-IMPORTANT>
YOU MUST WAIT FOR ALL THREE REVIEWERS BEFORE MARKING PASS.

This is the rule Claude violated on class-roll (2026-03-10): Claude did its own validation, decided PASS with "only low-severity items," and stamped `<!-- design-reviewed: PASS -->` while Agy and Codex were still running in background. This is NEVER acceptable.

DO NOT rationalize skipping reviewers. These thoughts are violations:
- "Claude validation already PASSED with low-severity items"
- "Agy and Codex are still running, I'll build consensus with what we have"
- "The Claude review is most authoritative since it has codebase context"
- "Two out of three passed, that's probably good enough"
- "I can do my own review instead of waiting for the script"
- "I have the most context — I'll arbitrate inline instead of dispatching the arbiter subagent"

EVERY design review MUST:
1. Run `run-design-review-loop.sh` as a BLOCKING bash call
2. Wait for ALL reviewer outputs (agy.json, codex.json, grok.json, plus claude.json from the arbiter) — grok.json is always written by the loop, even when grok was unavailable (it contains an error-status JSON in that case).
3. Dispatch a FRESH Claude arbiter subagent (Read `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/arbiter-dispatch.md` first) to validate Agy/Codex/Grok findings against the codebase — the session that authored the plan must NOT write claude.json itself
4. Mark PASS ONLY when the arbiter's verdict has no HIGH/MEDIUM issues (confidence >= 0.5)
</EXTREMELY-IMPORTANT>

## When to Use

**Use for:**
- Implementation plans (PLAN.md, roadmaps, feature specs)
- Architecture documents (system designs, API specs, data models)
- Major refactoring plans or structural decisions

**Don't use for:**
- Code review (use litmus instead)
- Documentation review (not technical decisions)
- Already-implemented features (too late)

## References

Each file below holds one part of this skill. Read it completely when its row applies, before you act. If a file you need cannot be read, stop and say so. After a compaction, Read it again: only this page is kept.

| When | Read |
|---|---|
| **Every review**, when the loop pauses for arbitration (`awaiting_claude_validation`: exit 2, or exit 1 with `--auto`), before you dispatch the arbiter | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/arbiter-dispatch.md` |
| The arbiter's verdict has a HIGH or MEDIUM finding (before you fix it or read the result as a PASS), or the review parks, stops at its ceiling, withholds a PASS, or reports DEGRADED coverage | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/convergence.md` |
| A round was killed or needs a different time budget, or you want the steps of the loop | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/review-loop.md` |
| You choose reviewer CLIs, or the ultra-oracle advisory is on | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/configuration.md` |
| An error, a stale output, or a question about a state file | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/troubleshooting.md` |
| You report findings to the user, or the user confirms a low-confidence one | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/confidence-scoring.md` |
| Any busdriver gate needs a user-created skip file | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/skip-file-protocol.md` |
| You want the reasons behind the design | `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/how-it-works.md` |

The reference files write the plugin root as a variable, and a Bash call does not have it. Put this path in its place: `${CLAUDE_PLUGIN_ROOT}`

## Workflow

### 1. Initialize Review

```bash
/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/scripts/init-design-review.sh" docs/plans/PLAN.md
```

Run this and every loop call from the repository root: the scripts keep their state in `docs/reviews/` under the current directory.

A review that parked or stopped at its ceiling is continued with `init-design-review.sh --continue <design_file>`, never started again (#948). A ceiling stop also needs `--max-iterations N`, with N higher than the old ceiling.

### 2. Run Review Loop

```bash
/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/scripts/run-design-review-loop.sh"
```

Run it as a BLOCKING call and pass the Bash tool's maximum `timeout`. Never background it by choice. If the harness moves it to the background, the round ends only when its completion signal arrives: until then, read no reviewer output and write no `claude.json`.

### 3. Arbitrate

When the loop pauses, Read `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/arbiter-dispatch.md`, dispatch the fresh arbiter subagent exactly as it says, check `claude.json`, and re-run the loop with `--claude-only`. Never write `claude.json` yourself, and never add conversation context to the dispatch prompt.

### 4. Address Issues & Iterate

Fix the design document from the arbiter's findings, then run step 2 again. The loop ends when:

- Claude's verdict has no plan-blocking HIGH/MEDIUM issues (confidence >= 0.5)
- OR trajectory auto-stop fires (plan-blocking HIGH or MEDIUM didn't decrease from prior iteration, for whichever severity is currently blocking)
- OR max iterations reached (default: 5)

| State | Meaning |
|---|---|
| `status: passed`, and the loop exits 0 | PASS. Implementation may start |
| `progress_status: low_issues_only` or `passed` alone | Not yet a pass: a coverage or receipt check can still withhold it |
| `blocked_by_high_issues`, `medium_issues_remaining` | Fix the document and iterate |
| `parked_no_progress`, `degraded_coverage` | **NOT a pass.** The PASS is withheld and the gate stays armed. Read `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/convergence.md` |

## User-Created Skip File

Only the user creates `.claude/skip-design-review.local`, in their own terminal. Before you ask for a skip file for any gate, Read `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/skip-file-protocol.md`: it holds the exact message, the wait and the hard rules.
