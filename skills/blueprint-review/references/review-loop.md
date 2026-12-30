# Blueprint Review: The Review Loop

> Loaded on demand by `blueprint-review/SKILL.md` when a round was killed, needs a different time budget, or for the steps of the loop.

## Workflow

```dot
digraph review {
    rankdir=TB;
    node [shape=box, style=rounded];

    init [label="1. Initialize\nbash init-design-review.sh"];
    parallel [label="2. Agy + Codex + Grok\n(parallel)"];
    claude [label="3. Claude Arbiter\n(fresh subagent,\ncodebase context)"];
    progress [label="4. Progress Analysis\n(severity breakdown)"];
    converged [label="No HIGH/MEDIUM?" shape=diamond];
    done [label="Design Approved" shape=doublecircle style=filled fillcolor=lightgreen];
    fix [label="5. Fix Issues"];
    iterate [label="6. Next Iteration"];

    init -> parallel;
    parallel -> claude;
    claude -> progress;
    progress -> converged;
    converged -> done [label="yes"];
    converged -> fix [label="no"];
    fix -> iterate;
    iterate -> parallel;
}
```

### 1. Initialize Review

```bash
cd /path/to/project
# CLAUDE_PLUGIN_ROOT is set by the plugin loader at session start
/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/scripts/init-design-review.sh" docs/plans/PLAN.md
```

**Creates state file** (`docs/reviews/<slug>/state.md`) tracking:
- Current iteration (1 to max_iterations, default 5)
- Review statuses (Agy, Codex, Grok, Claude)
- Progress model (high/medium/low issue counts)

The review **log** (via `log_info`, not the state file) prints a one-line **UltraOracle** status (#502) — `ran (N lines)` / `absent` / `FAILED -- <reason>` — so a run is no longer invisible in the log:

- **Silent when the surface is disabled.** The oracle is a default-OFF user opt-in, so a line on every review would be noise for everyone who never enabled it. Enabled-but-broken still warns — only *disabled* is silent.
- **It IS emitted on `--claude-only` resumes.** The oracle's outcome is not known until the Phase 3 advisory section is assembled, so its status line lives there rather than in the Phase 2 status block. On a resume it reports `absent — advisory not harvested before arbiter re-run`.

It never gates and carries the `AUXILIARY, not a reviewer` tag so it cannot be miscounted as a fourth lens.

### 2. Run Review Loop

```bash
/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/scripts/run-design-review-loop.sh"
```

> **Bash-tool timeout:** run this as a BLOCKING call (see the `<EXTREMELY-IMPORTANT>` block in `../SKILL.md` — while it blocks, the session *cannot* write `claude.json`, which is what stops a mid-flight verdict being built from partial artifacts) and **pass the tool's maximum `timeout` rather than computing one**. There is no correct number to compute: the phases are *(reviewers, per-slot timeout default 1200s via BLUEPRINT_REVIEWER_TIMEOUT (non-numeric/empty/0/negative → default 1200; values above 1800 or more than 7 significant digits clamp to the 1800 ceiling) ‖ the oracle dispatch)* → the residual oracle wait, bounded by `ultra_oracle_timeout_cap + 90` from **dispatch** — **990s at the default cap, higher if `ultraOracle.timeoutCapSeconds` is raised** (ceiling 3600 ⇒ 3690s). Net serial worst case ≈ `max(reviewer budget + 30, cap + 90)` (the 30s is the codex broker reap, codex slot only) — about 1230s at the default reviewer budget of 1200, **about 1830s at the `BLUEPRINT_REVIEWER_TIMEOUT` clamp of 1800**, and ~3690s once the oracle cap is at its 3600 ceiling, so size `BASH_MAX_TIMEOUT_MS` above the largest for your configuration (4200000 ms fits with headroom). Those are budgets, not bounds: the reviewer `wait`s are unbounded. (`_portable_timeout` itself now passes `-k 5` to `timeout`/`gtimeout`, and its perl fallback puts the child in its own process group and reaps it, so a hung child is no longer the residual it once was.) In practice a round is ~8 minutes. If the call exceeds the foreground ceiling the harness backgrounds it and it runs to completion — treat that as a fallback, not a plan: the run is finished only when its completion signal arrives, and you must not read reviewer artifacts or write `claude.json` before then. To shorten a round, lower `ultraOracle.timeoutCapSeconds` or use the `.claude/skip-ultra-oracle.local` opt-out. A kill during the oracle wait no longer loses the round (#547): the arbiter prompt is checkpointed before that wait, marked `ULTRA-ORACLE ADVISORY PENDING`, so dispatch the arbiter on it and re-run with `--claude-only`. That re-run rebuilds the prompt with the advisory if it has landed by then, but a `claude.json` already written from the checkpoint never saw it: re-dispatch the arbiter on the rebuilt prompt if the advisory should inform the verdict.

**Automated workflow:**
1. **Clean stale artifacts** from previous iteration
2. **Run Agy + Codex + Grok in parallel** (background processes, `wait` for all)
3. **Validate outputs** (JSON integrity + freshness contract)
4. **Claude validation** via fresh arbiter subagent (see `arbiter-dispatch.md`). A pre-written verdict is consumed only via `--claude-only`, and only if its `run_id` AND `spec_hash` match the current reviewer artifacts (ADR 0003 Decision 7) — full-loop iterations always clean `claude.json` and re-arbitrate
5. **Progress analysis** (severity breakdown from Claude's verdict)
6. **Convergence check** (no HIGH/MEDIUM with confidence >= 0.5 → PASS)

### 3. Address Issues & Iterate

Update your design document based on Claude's findings, then re-run:

```bash
# Edit design file
vim docs/plans/PLAN.md

# Run next iteration
/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/scripts/run-design-review-loop.sh"
```

**Iteration continues until:**
- Claude's verdict has no plan-blocking HIGH/MEDIUM issues (confidence >= 0.5)
- OR trajectory auto-stop fires (plan-blocking HIGH or MEDIUM didn't decrease from prior iteration, for whichever severity is currently blocking)
- OR max iterations reached (default: 5)
