# Blueprint Review: Configuration

> Loaded on demand by `blueprint-review/SKILL.md` when you choose reviewer CLIs, or the ultra-oracle advisory is on.

## Configuration

Reviewer CLIs are configurable via `.claude/busdriver.json` using the `routes` object:

```json
{
  "routes": {
    "blueprint-review.reviewer_1": ["agy"],
    "blueprint-review.reviewer_2": ["codex"],
    "blueprint-review.reviewer_3": ["grok"]
  }
}
```

Each slot names one CLI. A missing grok resolves reviewer_3 to none. A missing reviewer_1/_2 CLI falls through to auto-detect (codex, then agy, then builtin) and typically collapses into DUPLICATE_MODE. A runtime failure is recorded runtime-failed. In each case coverage is DEGRADED and PASS is withheld (#355). reviewer_1/reviewer_2 collisions enter DUPLICATE_MODE, and reviewer_3 collisions skip that voice.

| Role | Route key | Default | Slot emphasis (`prompts/slot_emphasis_N.txt`) |
|------|-----------|---------|------|
| Reviewer 1 | `blueprint-review.reviewer_1` | agy | Simplification and alternatives |
| Reviewer 2 | `blueprint-review.reviewer_2` | codex | Adversarial failure paths, file:line citations |
| Reviewer 3 | `blueprint-review.reviewer_3` | grok (default: none if grok not installed) | Factual claims; at most five external lookups, public identifiers only in queries |
| Arbiter | (hardcoded) | claude — dispatched as a fresh subagent whose pin **tracks the calling session's model, clamped to an `opus` floor** (not otherwise configurable — the arbiter must be a Claude-family agent with codebase tools; see `arbiter-dispatch.md`). `opus` by default; **`fable` automatically when the calling session runs `fable`** (`driver_fable`, ADR 0025); `fable` also via the per-run **"ultimate arbiter"** trigger phrase when driving `opus` (ADR 0028 — no persistent config opt-in). Both fable triggers use a `model: fable` Agent subagent falling back to `opus` if unavailable (see Arbiter Dispatch Protocol) |

If reviewer_1 and reviewer_2 resolve to the same CLI, the system runs single-reviewer mode for that pair (one execution, output copied to both paths, logged as degradation). If reviewer_3 collides with reviewer_1 or reviewer_2, the reviewer_3 voice is skipped entirely (no duplicate copy — arbitration proceeds with two voices) to avoid combinatorial 3-way copying for an edge case.

See `.claude/busdriver.json` for per-role routing configuration.

**Per-reviewer retry (runtime, distinct from the route-array fallback above):** blueprint review is a gate of record, so the loop raises the per-reviewer retry budget to **5** — it exports `LITMUS_CODEX_RETRIES=5` (codex slot) and `BUSDRIVER_CLI_RETRIES=5` (agy/grok slots). Each reviewer retries up to 5 times on a transient failure (rate-limit, network, 5xx) or empty output before giving up; a timeout is never retried. Override with `LITMUS_CODEX_RETRIES` / `BUSDRIVER_CLI_RETRIES` in the parent shell. **Reasoning tier follows the codex CLI config:** the loop `unset`s `LITMUS_CODEX_EFFORT` rather than pinning one. The `unset` is load-bearing and is not the same as omitting the line — a parent-shell value is repo-injectable through a committed `settings.json` `env` block (#325 / ADR 0016), and the design document under review must not be able to weaken its own reviewer to `minimal`; unsetting neutralizes that and leaves the tier to `~/.codex/config.toml`, which is operator-owned and outside the repo. It used to pin `xhigh` on the argument that a gate of record should not inherit config drift; the pin became the drifting end itself once the operator config moved off xhigh (#864). Pin a tier again by editing the line — litmus PR mode mirrors this.

## Optional Ultra-Oracle Advisory (opt-in, auxiliary — NOT a reviewer)

When `ultraOracle.blueprintReview.enabled` is true in the operator's **USER config** `~/.claude/busdriver.json` (a repo-controlled project config CANNOT enable it — a branch must not be able to transmit the design to ChatGPT Pro without the reviewer's local opt-in), the loop dispatches a ChatGPT Pro "ultra-oracle" consult (through the operator's ego lite browser, ADR 0069) **in parallel** with Agy/Codex/Grok and injects its verdict into the arbiter prompt under a clearly labelled `OPTIONAL ULTRA-ORACLE ADVISORY` block.

- **NOT a coverage lens.** The reviewer count is always three. The advisory is auxiliary context only; the arbiter is instructed never to count it toward independent agreement or coverage.
- **Visible best-effort (not blocking).** Unlike the brainstorming surface, a failed/timed-out consult here does NOT block the gate — the loop converges on the three reviewers and renders a loud `WARNING: ULTRA-ORACLE ADVISORY FAILED [...]` banner (visible, never silent). Hard-blocking a gate that already has three reviewers on a flaky experimental browser consult is the wrong trade-off.
- **One consult, no automatic recovery (ADR 0069).** A consult that fails after its send names the ChatGPT conversation id in the hint, if it learned one; the chat is left unarchived and may still finish there. Nothing is ever sent again automatically.
- Default OFF. Operator escape: `.claude/skip-ultra-oracle.local`. It does NOT run in `--claude-only` mode.
- **Data boundary:** ultra-oracle transmits the plan/design to ChatGPT Pro through the operator's ego lite browser (ADR 0069). Do not enable on repos with sensitive code. On a known failure the `WARNING: ULTRA-ORACLE ADVISORY FAILED [...]` banner carries the operator sentence for it.
