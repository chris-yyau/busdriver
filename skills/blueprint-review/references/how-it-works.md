# Blueprint Review: How It Works

> Loaded on demand by `blueprint-review/SKILL.md` for the reasons behind the design.

## Overview

Three-tier model with Claude as arbiter:
1. **Agy + Codex + Grok**: Run in parallel as independent comprehensive reviewers (Grok added 2026-05-26 to extend voice-lineage diversity into design review)
2. **Claude arbiter (fresh subagent)**: A freshly dispatched Claude subagent — pinned to the calling session's model, clamped to an `opus` floor (`opus` by default, `fable` when the driver runs `fable` or the operator types the "ultimate arbiter" trigger phrase; ADR 0025/ADR 0028) — validates their findings against the codebase. Never the plan-authoring session itself (v3.3; see Arbiter Dispatch Protocol)
3. **The arbiter's verdict**: The sole convergence signal

**Key features:**
- Author/arbiter separation (the session that wrote the plan never judges it — fresh subagent arbiter)
- Parallel execution (Agy + Codex + Grok run simultaneously)
- Run-scoped artifact isolation (stale outputs cleaned per iteration)
- Hard freshness contract (run_id + spec_hash in every output)
- Atomic writes (.pending → rename on success)
- Explicit progress model (severity breakdown, not binary FAIL/PASS)

## Architecture: Claude as Arbiter

### Why Not Mechanical Consensus?

The original system used Jaccard keyword similarity to match issues across reviewers.
It achieved **0% match rate** across 5 iterations because reviewers use different naming conventions.
Claude's manual cross-referencing was doing all the real consensus work.

**New model:** Claude IS the consensus mechanism. Agy and Codex provide independent perspectives;
Claude validates them against the codebase and renders a verdict.

### Why a Fresh Subagent (v3.3)?

Until v3.2 the arbiter was the calling session itself — the same Claude that wrote (or
commissioned) the plan. That is author-as-judge: the arbiter has investment in its own plan
passing, and the class-roll incident (2026-03-10, see the EXTREMELY-IMPORTANT block in `../SKILL.md`) showed
the bias is real, not theoretical. The prose prohibitions at the top of this skill suppressed
the bias with willpower; v3.3 removes it structurally. The arbiter is a freshly dispatched
Claude subagent that never saw the plan being written, carries none of the authoring session's
reasoning, and judges only what is in the prompt file plus the codebase. (Claude Code does copy
some of the user's typed messages into it; see the Context firewall step in `arbiter-dispatch.md`.)

The arbiter sharing a model family with the calling session is fine — cross-model diversity
is the reviewers' job (Agy/Codex/Grok); the arbiter's job is codebase validation, not
independent perspective.

No dispatch-contract changes were needed for the arbiter-identity move itself: the loop's
contract has always been "someone writes `claude.json`, then re-run `--claude-only`", and
v3.3 changes WHO writes it. The one script change in v3.3 is separate — the Decision 7
verdict-freshness re-key (see ADR 0003).
