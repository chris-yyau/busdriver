# ADR 0069 — UltraOracle over ego lite; withdraw the Chrome child

## Status

**Accepted (2026-12-26, #1610).** Supersedes [ADR 0061](./0061-ultraoracle-chrome-extension-transport.md).
Keeps [ADR 0007](./0007-ultraoracle-expert-witness-and-ultra-council.md) as amended by it. Spec:
`docs/specs/2026-12-26-ultraoracle-ego-transport-design.md` (F1–F15 are its evidence).

## Context

From 19 to 25 December 2026, 18 of 18 background consults ended `submit-uncertain`: the send was
made, no conversation appeared (F1). ChatGPT's one-time "Pro consumes usage faster" notice is the
likely cause. It was not seen, so this is not proven.

The Chrome transport was also expensive to keep. A model (a `claude -p --chrome` child) carried out
fixed steps, so a hook had to guard every call, an audit had to replay the stream, and nine suites
tested those two. The operator proposed ego lite. Five trial consults through `ego-browser` were all
answered by Pro (F2).

## Decision

The bash core drives ChatGPT itself, in the operator's ego lite, with one short
`ego-browser nodejs` call per step (`scripts/lib/ultra-oracle-ego.sh`, page scripts in
`scripts/hooks/ultra-oracle-page/`, pinned by `.gate-integrity.lock`). `ultra_oracle_consult` keeps
its flags, tokens, return codes and output files.

- **No model in the transport**, so the guard, the audit and the extension are gone. Page text can
  reach only the answer, which was always untrusted advice, and a filtered dialog title in
  `record.json`.
- **No Chrome fallback.** A fallback after an unclear send could send twice.
- **One permit file per run.** Killing the CLI does not stop its script (F4), so every call that
  changes something checks for the permit first, and the teardown removes it first.
- **The lock is kept in one case:** an upload, send or notice press got no result, and the consult's
  space could not be closed. That call may still act on the draft all ChatGPT home pages share.
- **The usage notice is answered,** once, and only if it has the measured text and both measured
  buttons. The operator approved this.
- **ego lite and its Node helper are never signalled.** All sessions share them.

## Alternatives

- **Fix the Chrome path.** The cause of F1 is unproven, and all the machinery would stay.
- **One script per consult.** The first two review rounds designed it. Most findings came from
  stopping it and from telling its state from outside.
- **`ego-browser --session`,** where killing the CLI does stop the script. A page evaluation already
  under way still took effect in a test, so the permit and the kept lock would stay. The final review
  raised this as a medium finding, and it was deferred, not resolved: #1611.

## Consequences

- Breaking: a consult needs ego lite 0.6.5 or later, signed in to ChatGPT with Pro selected and an
  English UI. Without ego lite or the sign-in the token is `skipped:unavailable`; without Pro or an
  English UI it is `error` with a hint, as before. Every caller handles both. macOS only, as before.
- The browser lock has a new key (`ego-lite`). During the upgrade a session on an older version can
  run a Chrome consult beside an ego lite one. They are two independent consults.
- A page script runs with the operator's rights in their browser. `step.js` is as sensitive as a hook.
- Accepted, as before: the lock is per `HOME`, so two sessions of one user with different `HOME`s are not
  serialized. They cannot send each other's prompt. An attachment does not outlive its tab (F14), and
  J-send sends only when every attachment in the composer is its own. One of them can end `draft` or
  `send`.
- To cancel a consult, signal its core, or the process group of a background one. As a backstop, which the Chrome transport did not
  have, a blocking consult whose caller was killed alone ends itself: it checks the shell that runs it and the
  one above before each call and after each wait (1 s for the lock, up to 15 s between polls, 60 s after a rate
  error). Accepted: a shell further up is not watched, and
  a caller that dies in the milliseconds around a launch, or that its own parent has not reaped by then, is
  seen only at the next check, which can be after the send.
- Accepted: SIGKILL of the shell that runs the consult, or a signal in the milliseconds between the copy of the
  input and the core's traps, leaves the prompt in the run dir (mode 0700) until a later consult sweeps it.
- The operator can end a consult by taking control of its space (`handed`).
- Rollback is a revert.

## Deviations from the spec

- A cancel is published like any other failure: `.err` and `.hint` in both modes, and in blocking mode
  the hint on stderr too.
- `record.json`'s step list is written when the step or its result changes and at the end, not after
  every call.
- A run dir that cannot be emptied is a second `.err` word, `run-cleanup`, with a hint. So the cleanup runs
  after the answer is published and before the notices, not after them.
- The lock body is `nonce deadline pid tag`.
- The sweep leaves a run alone until its recorded deadline has passed: a consult waiting for the lock
  already has its prompt and permit on disk.
- A call that starts inside its step's time gets at least 5 s, bounded by the cutoff. Cut to the last
  second, the final J-id was always lost, and a held send was never recognised.
- The cutoff is checked before every call, and a call it cuts short is a `timeout`. A step's own error
  stands even if it arrives past the cutoff, because it tells the operator more.
- The one planned suite is two: `test-ultra-oracle-ego-flow.sh` and `test-ultra-oracle-ego-teardown.sh`.

## Revisit trigger

`submit-uncertain` or `send-held` still occurs in ordinary use; a kept lock occurs at all without the
operator having taken control; #1611 shows that `--session` stops a page evaluation; or ego lite
changes `nodejs`, task spaces or `page.evaluate`.
