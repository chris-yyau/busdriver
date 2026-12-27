# ADR 0072 — In unread text, a glob is evidence only if it spells part of a helper

**Status:** Accepted (2026-12-27, #1632).
**Relates:** ADR 0068 (when to extend the gates' command readers; the gates protect against accidents).

## Context

`marker_check.py` stops Claude from running two internal helpers directly: `lease_slot.py` and
`audit_append.py`. When it cannot read a command's structure (a function definition, `eval`, the word `hash`, a
heredoc it cannot parse, a pipe that may feed a shell), it searches the whole text instead. That search asked
of every word with a wildcard whether the shell could expand it onto a helper, and `*.py`, `./.git/*` and
`[a-z]*` all could.

#1632 counted 129 refusals in 21 days of local transcripts. About 127 were of commands that name no helper.
The block applies even when no review is pending.

Four earlier rules that tried to tell a vague pattern from an aimed one were each defeated in review by a
pattern built for the purpose, such as `[lm][ea][ai]*.py`. So only a bare `*` was released.

## Decision

In text the scan could not read, a word with a wildcard counts only if

- its fixed text has three characters in a row of a helper's name (`lease_slo?.py`, `*append*`), or
- it names the folder the helpers live in (`gate-scripts/lib/`).

What does not change: a helper spelled in full still blocks, a wildcard that is a real operand still blocks
(`python3 *.py` in that folder), and so do the fallbacks for bracket classes too deep to read.

**Accepted:** a pattern that matches a helper without spelling it passes in unread text. Nobody writes one by
accident, and evasion is not what these gates are for (ADR 0068). What gets through is small: run directly,
`lease_slot.py` can only use up a skip the operator already created, and log that use. Its age limits are
arguments, so a direct run can skip the 30-second floor, but it grants nothing: each gate makes its own claim
with its own limits and still refuses a skip file that is too new. `audit_append.py` writes no record from the
command line.

## Alternatives

- **Teach the scan to read more commands** (`-c` programs, regexes that contain `name()`, more pipe shapes).
  Each is a grammar of its own, and #1052 needed a design document for one of them.
- **Drop wildcards from the search altogether.** Simpler, but it would also release `lease_slo?.py` in an
  `eval`, which does name its target.
- **Leave it.** Costs about six refused commands a day on one machine.

## Consequences

- The tests now pin the crafted patterns as allowed in unread text and as blocked when they are a real
  operand.
- Tests that used `*.py` to show that something else was noticed (a function definition, `eval`, a fed pipe)
  use `lease_slo?.py`, because a vague pattern no longer proves anything.
- **Not measured:** how many of the 129 recorded commands this releases. It was checked on commands written
  after the kinds #1632 lists.
- **Still refused:** a wildcard operand behind a wrapper (`sudo -n du -sh /x/* | head`). #1632 counts about 33
  calls in that row. They go through the check for real operands, which this decision leaves alone.

## Revisit trigger

- A recorded command runs a helper through a wildcard that this rule released.
- One of the helpers gains an effect that matters when it is run directly.
