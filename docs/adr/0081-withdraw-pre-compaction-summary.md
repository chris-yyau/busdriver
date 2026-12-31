# ADR 0081 — Withdraw the pre-compaction summary

**Status:** Accepted (2027-01-01).
**Relates:** [ADR 0046](0046-opus-only-claude-work-routes.md) (its route and timeout),
[ADR 0066](0066-withdraw-evaluate-session.md) (another hook whose output was not used).

## Context

A PreCompact hook asked `claude -p` (Opus) for a summary of the last 7,000 characters of the session and wrote it into
the session file, for the next session to load. Measured on the maintainer's main machine:

- 815 compactions in December 2026. 148 left a summary that can still be read (18%).
- 334 (41%) left only the fallback line, because the call failed, ran out of its 25 seconds, or had no transcript.
- The rest left nothing in the file. `session-end.js` writes the same block after the next reply, so it replaces a
  summary that was just paid for.
- When there is a transcript to read, compaction waits for the call, up to 25 seconds, and uses Opus quota.

Claude Code makes its own summary when it compacts, and the session continues from that one.

## Decision

Delete `scripts/hooks/pre-compact.js`, `scripts/lib/llm-summary.js` and the PreCompact registration.
`session-end.js` still records the tasks, files and tools of every session without a model call.
Both files get a `rejected[]` record in `.upstream-sources.json`.

## Alternatives

- **Stop session-end from overwriting it.** Rejected: the file then keeps an old summary of a session that went on, and
  four in ten compactions still leave only the fallback line.
- **Use a cheaper model or a longer timeout.** Rejected: both keep a call whose result is mostly replaced.
- **Make it opt-in.** Rejected: nobody has asked for it.

## Consequences

- Compaction no longer waits for Busdriver.
- A session file no longer carries decisions or open problems in prose. `/save-session` writes those when wanted.
- `ECC_LLM_SUMMARY_MODEL` and `ECC_LLM_SUMMARY_CONTEXT_THRESHOLD` do nothing, and nothing adds to
  `compaction-log.txt` in the session folder; it can be deleted.
- ADR 0046 and the older plans still mention the route. They are history and were not edited.

## Revisit trigger

Resumed sessions are missing decisions that Claude Code's own summary and `/save-session` did not keep.
The removed code is at commit `d986f666`.
