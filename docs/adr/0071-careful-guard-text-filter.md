# ADR 0071 — careful-guard ends before Python when its text is absent

**Status:** Accepted (2026-12-27, #1314, approved by the maintainer).
**Relates:** ADR 0050 amendment of 2026-12-26 (the same shape in `ref-ff-gate.sh`), ADR 0068 (the readers
serve ordinary commands).
**Design:** `docs/specs/2026-12-27-careful-guard-text-skip-design.md`.

## Context

`careful-guard.sh` warns before a recursive delete, a truncate, SQL DROP or TRUNCATE and four git
commands. It started Python on every Bash command, which cost about 51 ms of CPU.

On 244,926 real Bash calls the scanner raised a truncate or SQL warning on 309. Only 3 of those calls
hold the word `truncate`. The rest are ordinary text that the scanner cannot read as a command name, such
as `log-$(basename x)`. In auto mode these warnings take effect (Claude Code 2.1.358), so each one
interrupts the operator or, in an unattended run, denies the command.

## Decision

A text filter at the top of the guard reads the raw payload. When none of the guard's text is there, it
prints `{}` and exits before Python starts. The rows are in the design and in `_text_may_matter`.

A command that holds `truncate`, or `rm` as a word, still reaches the scanner, also when quotes,
backslashes or a line continuation split the word. So does one that the DROP or git checks can match.

**What is given up.** For a name that is not written out, a warning is kept only if a prefix of it stands
directly before a glob, brace, substitution or similar, or a suffix directly after one. These warned before
and are silent now, unless something else in the payload matches:

- No letters at all: `/bin/* -rf /etc`, or `docs/*` as a command.
- Letters only inside brackets: `/usr/bin/[t][r][u][n][c][a][t][e] -s 0 f`.
- A construct at both ends: `/usr/bin/?runcat? -s 0 f`.
- Both halves inside constructs: `{r,x}{m,y} -rf /etc`, `[r]$@m -rf /etc`.
- `find` supplies the program: `find /usr/bin -type f -exec {} -s 0 f \;`.
- Extended globs with no letter beside them: `!(foo) -rf /etc`.
- Ordinary words joined to a substitution: `log-$(basename x)`.
- A launcher under another name: `hash -p /usr/bin/env e; e echo hi`, `eval "sudo ls"`.
- Text the scanner cannot finish: substitutions more than six deep, more than 256 brace forms, a parser
  error, the 3 s limit, or a library that does not load.
- With a `python3` that exists but cannot start: words that only contain `rm`, such as `confirm -rf x`.

On the real commands 222 of 3,320 calls that warned are silent now. None of those commands deletes anything.

## Alternatives

- **The filter in `sanitized-gate.sh`.** 4 ms cheaper. Rejected: it changes a wrapper that all shell gates
  share, and a failed read would block on a guard that allows on errors.
- **Only the written-out words.** Rejected: `r?` and `tr*cate` would go silent too.
- **Give up nothing.** Rejected: every glob, brace and substitution would start Python, and the false
  warnings would stay.

## Consequences

- About 11 ms instead of 51 on 94% of Bash calls, measured on one Mac.
- A new check in the guard never runs for a command that the filter ends. The new check needs a row in the
  same change. `tests/test-careful-guard-text-filter-1314.sh` pins everything after the filter by hash, so
  any change there fails until someone looks.
- The warnings given up are pinned as silent in the same test.

## Revisit trigger

- A real command that deletes or empties something goes unwarned because of the filter.
- Auto mode stops honoring a hook's `ask`.
