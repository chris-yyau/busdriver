# ADR 0070 — Report commits that git merge, pull, cherry-pick and revert make on their own

**Status:** Accepted (2026-12-27, #622).
**Relates:** ADR 0050 (fast-forwards), ADR 0067 (what a merge review shows), ADR 0068 (when to extend the
gates' command readers), ADR 0006 (the gates protect against accidents).

## Context

The commit gate reads the staged diff before `git commit` runs. A `git merge` without conflicts, a
`git merge --continue`, a `git cherry-pick` and a `git revert` make their commit without that command, so
litmus never saw it and nothing said so.

What it costs today, from the 480 pull requests opened since 13 August 2026 (2,748 commits):

- 113 merge commits were made locally. 53 had conflicts that were resolved by hand.
- The tree of 59 others is exactly what git builds from the two parents, so they hold no new content. One
  more had an extra edit.
- No commit carries the marks of a revert or of `cherry-pick -x`. Plain cherry-picks leave none, so they
  were not counted.
- Whether the 53 ended with `git commit` (reviewed) or `--continue` (not) is not recorded anywhere. How many
  of the 59 were reviewed with `--no-commit` is not either.

An unreviewed commit still meets the pre-PR gate, which reviews the whole branch diff. What remains is a
commit pushed to a pull request that is already open: only the review bots and CI see that one.

## Decision

After a call that runs one of these, `post-commit-consume-marker.sh` reads HEAD's newest reflog entry. If it
is recent, says a merge, pull, cherry-pick or `--continue` made a commit, or a revert did, and no
`git commit` call left that commit, the hook writes an `unreviewed-commit` record to the bypass
log with the reflog's word (`by`) and tells Claude how to get it reviewed. It blocks nothing: the commit
exists by then. The commit gate does not change.

It says that no review is on record, not that this call made the commit: a hook that runs afterwards
cannot prove that.

## Alternatives

- **Treat these commands as `git commit` in the gate.** Rejected: the review marker is bound to the staged
  diff, and here the result does not exist until the command has run. A marker for the old index would
  approve content nobody reviewed.
- **Refuse them and require `--no-commit`.** Rejected for now: it would have stopped 59 merges that added
  nothing new. The log now shows how often the commands bring real content.
- **A native `reference-transaction` git hook.** This was the plan after 28 August (#783). The unmerged branch
  grew to 6,386 lines, and its design reviews stopped twice on serious findings: the hook is an installed
  copy that every gate edit breaks, in a directory all worktrees share. Not chosen for a gap of this size.

## Consequences

- Claude is told about a conflict-free merge of `main` too, about once every two days at the rate above.
- Missed, by command: `git rebase`, `git pull --rebase` and `git am` (#783); `git revert --continue`, whose
  reflog entry looks like any commit; a subcommand spelled with quotes, escapes or a tab before it; a
  command inside a script file; a merge in the same call as a `git commit`; a second repository in the same
  call; a call that fails, runs in the background or sets `GIT_COMMITTER_DATE`.
- Missed, by repository: one without a reflog; one whose path in the command has `commit` in it, or one of
  the four words standing alone (`git -C "my merge repo" …`); a picked commit titled `fast-forward`.
- Also missed: a commit the same call then moves away from (`git merge topic && git switch other`). Only
  HEAD's newest reflog entry is read, so of several commits at most the last one is named. The review
  Claude is pointed to covers the whole branch.
- With two processes in one worktree, a commit the other one made in the same few seconds is reported when
  a merge call follows it.
- A merge committed with `git commit --quiet` under a skip or the docs-only rule may be reported by the next
  merge call. That is true: litmus has no review of it.
- In a harness that sends no `tool_use_id`, a reviewed merge committed with `git commit --quiet` may be reported
  by the next merge call too: nothing ties the commit to the call.
- A call holding "git" and one of the words after a space costs about 60 ms more. How many calls that is was
  not measured.

## Revisit trigger

- The log shows `unreviewed-commit` records with `by` `commit`, `cherry-pick` or `revert` reaching open pull requests:
  refuse those commands and name the `--no-commit` form.
