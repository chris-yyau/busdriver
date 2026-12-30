# Blueprint Review: Troubleshooting and State Files

> Loaded on demand by `blueprint-review/SKILL.md` on an error, a stale output, or a question about a state file.

## Common Mistakes

| Mistake | Fix |
|---------|-----|
| Show partial results before all reviews complete | Wait for all three outputs, then proceed |
| Skip Claude validation | Claude is the arbiter — skipping it removes the convergence signal |
| Arbitrate inline in the plan-authoring session | Dispatch a fresh arbiter subagent — author-as-judge bias is the class-roll failure mode |
| Paste conversation context into the arbiter dispatch prompt | Two paths only (prompt file + output file) — the prompt file is self-contained by design |
| Trust external reviews blindly | Claude validates claims against the codebase |
| Ignore iteration limits | Max 5 iterations prevents infinite loops |
| Accept error JSON as valid review | Validate `status` field; `error` key → synthetic FAIL |
| Read stale outputs from previous run | Script cleans artifacts at iteration start + validates run_id |

## Troubleshooting

**Issue: Agy or Codex CLI not found**

```bash
which agy
which codex
```

If not installed, the workflow uses error fallback. Install CLIs for full review coverage.

**Issue: Claude validation is slow**

The arbiter subagent needs codebase access for validation. In auto mode, the calling skill dispatches the arbiter subagent and must wait for it to write `claude.json` before re-running with `--claude-only`.

**Issue: Iteration loop doesn't converge**

- Check progress in state file: `cat docs/reviews/<slug>/state.md` — look at `high_issues_history` and `medium_issues_history` for the trajectories.
- If the trajectory for the currently-blocking severity is flat or oscillating, the auto-stop fires after iteration 2 and **parks** (`parked_no_progress`, exit 1) — it does not approve. Fix the findings, then continue it with `init-design-review.sh --continue <design_file>` (a plain re-run is refused, #948), or proceed knowingly via `skip-design-review.local`.
- If `early_stopped: "no_improvement_trajectory"` appears in state, the loop exited early because adding detail to the plan was creating new findings (asymptote chasing).
- Check `follow-up-issues.md` — many findings may have been deferred there, leaving fewer plan-blocking issues than the raw HIGH/MEDIUM totals suggest.
- If stuck despite all that, break design into smaller pieces.
- Max iterations (default: 5) prevents infinite loops.

**Issue: Stale output detected**

The script validates `run_id` on every output. If you see "STALE OUTPUT DETECTED", a file from a previous run was not cleaned up. The script handles this automatically by replacing with an error JSON.

## State Files

Each design file gets its own review directory: `docs/reviews/<slug>/`

Active review tracked by pointer file: `.claude/current-design-review.local`

- `docs/reviews/<slug>/state.md` - YAML frontmatter tracking iteration + progress
- `docs/reviews/<slug>/agy.json` - Agy review output (with freshness metadata)
- `docs/reviews/<slug>/codex.json` - Codex review output (with freshness metadata)
- `docs/reviews/<slug>/grok.json` - Reviewer_3 output (with freshness metadata; absent only when reviewer_3 is intentionally skipped, e.g., duplicate-collision skip or explicit `none`; present with error-status JSON when grok is unavailable)
- `docs/reviews/<slug>/claude.json` - Claude arbiter output (with freshness metadata)
- `docs/reviews/<slug>/claude-validation-prompt.txt` - Generated prompt for Claude
- `docs/reviews/<slug>/attempts/<NNN>-<run_id>/` - One archive per `--continue` (#948): every top-level file of the stopped round, byte-identical, plus `MANIFEST.sha256`
- `docs/reviews/<slug>/continuations.jsonl` - One ledger line per completed `--continue`: the stop, the before/after iteration and ceiling, the carried histories, the derived blocker and its source, and the archive. The append follows the commit, so a failed append leaves the continuation committed with no line, and `.continue.lock` in place for inspection
- `docs/reviews/<slug>/.continue.lock` - Held while `--continue` runs; one left behind (a killed run, or a failed ledger append) makes the loop and `--continue` refuse until it is inspected
- `docs/reviews/.continue.lock` - Cross-review lock held by every `--continue` and fresh init (pointer check through pointer write) and briefly by the loop at start; one left by a killed run refuses every init, `--continue` and loop start until the operator removes it
- `docs/reviews/<slug>/.loop.pid` - The running loop's PID (line 1) plus one line per reviewer job it starts, held for its whole run; `--continue`, stale cleanup and a fresh init refuse while any listed process is alive (dead or zombie PIDs are a killed loop's)
- New `state.md` fields: `fresh_round_required` (refuses `--claude-only` until a full round clears it), `continuation_count`, `last_stop_reason`, `last_stop_run_id`, and `pre_park_progress_status` / `pre_park_recorded` (the blocker a park leaves for `--continue`)

**Clean up after completion:**

```bash
rm -rf docs/reviews/<slug>/
```
