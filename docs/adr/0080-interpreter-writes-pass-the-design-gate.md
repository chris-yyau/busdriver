# ADR 0080 — Files written by a program in another language pass the design gate

**Status:** Accepted (2026-12-31, #568 and #862, approved by the maintainer).
**Relates:** ADR 0006 (the gates protect against accidents), ADR 0032 (the piped-producer scan), ADR 0068
(when to extend the gates' command readers).

## Context

While a design review is pending, the pre-implementation gate blocks Bash commands that write files. It reads
the command as shell text: a write verb such as `sed -i` or `tee`, or a redirect to a file. A program in another
language says it differently, so these are allowed:

- `python3 edit.py docs/plan.md`, and the same with `node`, `perl` or `ruby` (#862).
- `python3 -c "open('docs/plan.md','w')…"` (#862).
- `python3 - <<'EOF'` or `printf … | node` with a program that writes (#568).

Such a write takes no slot of a skip lease and leaves no record in the bypass log. The guard for the review helper
scripts has the same limit: a program can build a helper's name out of pieces (#568).

Two such writes were noticed, on 2026-09-17 and 2026-10-13. Both were authorized work.

Measured in the session logs of one Mac, 35 days to 2026-12-31, 273,396 Bash calls:

- 22,024 calls name `python`, `node`, `perl` or `ruby`.
- 598 of the calls that ran hold the text of a write call (such as `open(…, 'w')`). Not all of them write: the text
  can also be data or a check that the function exists.
- 9 of those came within 30 minutes after the gate had blocked something in the same session. Eight only print
  whether a write function exists, and one uses a scratch path. None changed a project file.

A write done inside a script file does not show in the command, so these figures do not count it.

## Decision

Accept this as a known limit of the design gate and of the helper guard. No reader is added for programs in other
languages, and a review finding of this kind is answered with a link here.

The design gate is there so that work does not start by accident before the design is reviewed. A change to a
project file still meets the commit review, which reads the staged diff however the file was written, and the
pre-PR review.

## Alternatives

- **Block every such program.** Rejected: 8% of all Bash calls name one of these languages, and most only read or
  compute.
- **Block them only while a design review is pending.** Rejected for now: reading and measuring is what a session
  does while a review is pending, and the sample above holds no project write it would have stopped.
- **Look for write calls in each language.** Rejected: a second list to keep complete, in several languages, that a
  script file hides from anyway.

## Consequences

- A session can change project files this way while a design review is pending, and the bypass log does not record it.
- A write outside the repository, or one that is never committed, meets no review.
- `tests/test-design-marker-cd-prearm.sh` pins the accepted form for a write into another repository. No test pins
  it for the repository the session is in.

## Revisit trigger

A session changes a project file this way while a design review is pending, without being told to.
