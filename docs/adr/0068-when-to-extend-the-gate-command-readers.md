# ADR 0068 — Extend the gates' command readers only for ordinary commands

**Status:** Accepted (2026-12-25, #1592, approved by the maintainer).
**Relates:** ADR 0006, 0021 and 0022 (the gates protect against accidents, not against someone who is
trying), ADR 0032 (an unlisted launcher is a stated residual).

## Context

The commit, PR, merge, ref and design gates read a shell command as text to find out what it runs.
Shell has no end of spellings, so reviews and scans keep finding one more that a reader misses.

- Between 26 November and 25 December 2026, 58 of the 175 commits on main (releases left out) fixed
  these readers. `gitcmd_detect.py` grew from 7,185 to 11,343 lines in December.
- The spellings do not turn up in use. None of 59,623 recorded git and gh commands had a shape from
  #1588, and none of 125,869 recorded commands had one from #1436.
- The larger readers needed fixes of their own, for time limits and false blocks (#1513, #1594, #1358).
- No reader can be complete: a script file hides any command from all of them.

## Decision

Extend a reader only when one of these is true:

1. A recorded command hits the gap, or the usual documented way to use a common tool does.
2. A recent change of ours caused it.
3. An ordinary, harmless command is blocked, crashes the gate or runs out of time.

Anything else is a known limit. It gets no fix, and an issue for it is closed as not planned with a link
here. A review finding of that kind is answered the same way. This covers how a command is **spelled**.
A gate that checks the wrong thing for an ordinary command is a defect.

When several gaps qualify, merges come first. A missed commit is still in the branch diff that the pre-PR
gate reviews, and a missed PR create still meets the pre-merge gate. A missed merge has only GitHub's
required checks behind it, and those do not confirm that review comments were handled.

## Alternatives

- **Fix every reported spelling.** Rejected: that is what the figures above describe.
- **Block every command a reader cannot fully read.** Rejected: ordinary commands would be blocked, and
  a gate that often blocks good work gets skipped.
- **Remove the readers and rely on GitHub.** Rejected: GitHub does not run the local reviews.

## Consequences

- 27 open issues were closed as not planned. The list is in #1592.
- Those gaps stay open. A merge written in one of those spellings skips the pre-merge gate.
- #1584 is the first change under this rule: it adds the everyday runners (`uv run`, `npx` and others)
  and leaves out the sandbox, namespace and scheduling launchers. It leaves out `pipx run` too, which
  downloads what it runs and never runs the installed git.

## Revisit trigger

- A recorded command hits a closed gap: reopen that one.
- Someone other than the maintainer gets write access, or the gates must hold against a deliberate evader.
