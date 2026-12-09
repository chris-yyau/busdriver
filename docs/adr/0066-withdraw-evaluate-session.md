# ADR 0066 — Withdraw the evaluate-session Stop hook

## Status

**Accepted (2026-12-09).** Issue #1336 (option 2). Changes the "Keep" row for `evaluate-session` in
`docs/specs/2026-12-06-hook-runtime-perf-design.md`; the other hooks in that row are unchanged.

## Context

`scripts/hooks/evaluate-session.js` (an ECC import, `status: sync`) ran after every assistant turn as
an async Stop hook. It counted the `"type":"user"` lines in the whole transcript and, past
`min_session_length`, wrote two lines to stderr: "Session has N messages - evaluate for extractable
patterns" and the learned-skills path.

- **Nobody read the output.** Claude Code records an async hook's stderr in the transcript as an
  `async_hook_response` attachment, but does not give it to Claude: this session's transcript holds
  43 such records from this hook, and none of them reached the model's context. So the prompt to
  "evaluate for extractable patterns" never prompted anything.
- **Its config is gone.** It read `skills/continuous-learning/config.json` (v1), which no longer
  exists, so it always ran on defaults. Continuous learning lives in `continuous-learning-v2`, which
  does not use this hook.
- **It cost CPU on every turn**, growing with the session: about 0.17 s per turn on an 82 MB
  transcript (#1336). #1345 made the other two transcript-reading Stop hooks incremental; this one
  had no output worth keeping incremental.

## Decision

1. Delete `scripts/hooks/evaluate-session.js` and its `stop:evaluate-session` registration.
2. Its `.upstream-sources.json` `files[]` entry becomes an exact-path `rejected[]` record (ADR 0062
   pattern), so the upstream sync's new-candidate report carries the answer.
3. `tests/test-nongate-hook-launch.sh` fails if the script or a registration comes back.

## Alternatives

- **Make it incremental** like #1345: keeps a scan whose output nobody receives.
- **Emit `systemMessage`/`additionalContext` JSON so Claude sees it:** a new behaviour (a learning
  nudge on every turn of every long session) that nobody asked for; continuous-learning-v2 already
  owns that job.

## Consequences

- One fewer node start and one fewer full transcript read per turn.
- The two `[ContinuousLearning]` lines disappear from transcript hook records.
- `~/.claude/skills/learned` is still created by session-start, which also reads it.

## Revisit trigger

Someone wants a per-turn learning nudge: build it on continuous-learning-v2 with output Claude
actually receives, not by restoring this hook.
