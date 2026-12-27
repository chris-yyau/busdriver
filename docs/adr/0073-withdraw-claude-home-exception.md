# ADR 0073 — Withdraw the review exception for a repository at `~/.claude`

**Status:** Accepted (2026-12-28, #1623).
**Relates:** #1492 (the same exception listed the wrong files in the PR gate, fixed in v7.1.4).

## Context

Three gate scripts treated a git repository whose top directory is `~/.claude` differently, the first two
since the first commit (`82bb3cf8`):

- `pre-commit-gate.sh` let a commit past when every staged file was on a list of auto-generated files
  (`memory/`, `homunculus/`, `metrics/`, some `plugins/*.json`).
- `pre-pr-gate.sh` did the same for the files of a PR.
- `post-commit-consume-marker.sh` never recorded an unreviewed commit there, whatever its files.

The commit gate read the list before the command ran. With one `memory/` file staged,
`git commit -am x`, `git commit -m x hooks/g.sh` and `git add hooks/g.sh && git commit -m x` all
committed code without a review, and the after-commit check then recorded nothing.

Nobody was found to use the exception. No reachable machine of the maintainer has a repository at
`~/.claude` (one machine did not answer), and about 45,000 git commands in past sessions hold no commit
or PR made in one.

## Decision

Remove the exception from all three scripts. A repository at `~/.claude` gets the same review as any other.
`tests/test-claude-home-reviewed-1623.sh` checks it.

## Alternatives

- **Read what the commit will really hold.** Rejected: it needs the reach of `git commit` (`-a`,
  pathspecs, `--include`, a `git add` in the same command) for a case nobody has.

## Consequences

- Someone who does keep `~/.claude` in git now needs a review for commits and PRs of only generated files.
  A small one passes without a reviewer through the litmus short-circuit.
- **Revisit when** someone reports that this gets in their way.
