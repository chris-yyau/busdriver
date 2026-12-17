# ADR 0067 — On a merge of the remote's default branch, litmus reviews what git did not merge by itself

**Status:** Proposed (2026-12-17, #1365). Merge is held for the operator: this narrows what a
review gate reads.
**Amends:** nothing. Revisits the provenance argument of ADR 0050 for a different gate.

## Context

When a branch merges main, the merge commit's diff against `HEAD` is main's own landed code plus
any conflict resolution. Commit-mode litmus reviews exactly that diff, so a finding in main's code
blocks a commit that did not write it.

Measured from session logs, 7 to 17 December 2026: about 14 separate merge reviews in three
repositories. Six failed on findings and two were refused as too large. In at least four, the
session checked the findings and recorded that all of them were in main's code (#1262, #1366, the
#1400 branch, one PR in another repository). The way through was `skip-litmus.local`, which also
skips the conflict resolution: the only new content in the commit.

A branch without conflicts can be updated on GitHub (`gh pr update-branch`), which makes no local
commit. Merges with conflicts have to be made locally, and they are what this decision is for.

## Decision

In commit mode, while a merge is in progress, litmus asks git to redo the merge on its own, with
`git merge-tree --write-tree` on two fixed commit ids: the `HEAD` commit litmus already pins for the
marker, and the merged commit. That tree holds everything git could merge without help, with conflict
markers where two edits to a text file collided. The reviewer then reads the pinned index snapshot
**against that automatic merge** instead of against `HEAD`.

The reviewer sees every conflict with both sides and the chosen result, every change dropped from
either side, and anything else that was added by hand. Files under the exclusion policy stay hidden,
as they are today. The reviewer does not see what git merged by itself. Some conflicts leave no
markers (modify/delete, binary, rename). There git picks a version or a place, and accepting its pick
would not show up, so such a merge is not narrowed (condition 5).

This applies only if all of these hold. Otherwise the review is today's full one, and litmus prints
one line with the reason.

1. **One merged commit.** The `MERGE_HEAD` pseudoref file is a regular file holding exactly one full
   id of a commit. It is read once, and that id is used everywhere below. An octopus merge does not
   qualify.
2. **The remote vouches for it.** `git ls-remote --symref origin HEAD` names the default branch and
   its tip, and the merged commit is that tip or an ancestor of it. Local
   `refs/remotes/origin/*` and `LITMUS_PR_BASE` are never consulted.
3. **The receiving branch is a feature branch.** `HEAD` is a symbolic ref to a local branch. That
   branch resolves to the pinned commit, and is not the advertised default branch (compared as full
   ref names), `init.defaultBranch`, a conventional default name (the list in `ref-ff-gate.sh`), or
   a name in `ref-ff-protected.local` (one per line, no comments, as in that gate). A missing file
   adds no names. A file that exists but is not a readable, untracked regular file fails the
   condition. So does a remote named `upstream`: there `origin` is usually a fork, whose default
   branch is not the PR's base.
4. **Git merged with its own rules.** No custom merge driver (`merge.*.driver`) and no
   `merge.default` is configured, and `merge.renormalize` is not on. This is read before
   `merge-tree` runs, so no configured command is started. `merge-tree` reads settings and attributes
   as they are now, not as they were when the merge stopped, and some would settle a conflict without
   a trace. So `merge.renames`, `merge.renameLimit`, `merge.directoryRenames` and
   `merge.conflictStyle` are set to git's defaults for this one command, and a `merge=union`
   attribute on any file of the result fails. `merge-tree` then exits 0 or 1 with a tree id as its
   first record. Git older than 2.38 fails this, and so does any git command that prints more than
   32 MiB.
5. **Every conflict is visible.** The index has no unmerged path. `merge-tree -z --messages` reports
   each step it took and lists each conflicted path with its stage blobs. Every step must be
   `Auto-merging` or `CONFLICT (contents)`; any other kind fails. The stages of a conflicted path must
   share one file mode, the path must have a blob in the automatic merge that equals none of its
   stages, and the staged files (10 MiB in all) must hold none of the automatic merge's conflict
   markers. Those name the two sides by commit id, so markers left by a real merge differ from them
   and show up as added lines. The middle marker has no name, so a staged file with a line of only
   `=` fails too, even where that line is a heading underline. Exit 1 with no listed path fails.
6. **There is something to review.** The diff against the automatic merge, after the usual
   exclusions, is not empty. A merge without conflicts or hand edits fails this and gets the full
   review. If `merge-tree` found no conflict, the printed line names `gh pr update-branch`.
7. **It is recorded.** Once the rest hold, and before any base changes, a `merge-review-narrowed` line
   is appended to `bypass-log.jsonl` through `audit_append.py`, with `head`, `merged_commit`,
   `automatic_merge` (the tree), `remote_tip`, `default_branch` and `branch`. It records the decision,
   not the outcome of the review. If the append fails, the review is the full one.

If the tip is not in the local object store it is fetched by its commit id, with no destination and
with `--no-tags --no-write-fetch-head --refmap= --no-recurse-submodules`, so no ref is written. The
network commands have no terminal and no askpass program, so nothing can stop to ask. The whole proof
has one 30-second limit. Every git command in it ignores replacement refs and grafts, and the local
ones may use no transport, so a partial clone cannot fetch behind the proof's back. A failure, a timeout or an unexpected answer
means the full review.

The reviewer's diff gets enough context lines to span the longest conflict, so a side that was kept
whole is shown whole. It is taken without rename detection, which would show a conflicted file that
was moved only where it changed since. A conflict over 400 lines, or a diff over 1 MiB, gets the full
review instead.

**What changes base:** the reviewer's diff, the file lists made from it, the size gate, the hunk
ranges that filter static-analysis findings, and the recorded diff size. The prompt says so in place
of `git diff --cached`: the diff is against git's automatic merge of the branch and the named main
commit, removed conflict markers are expected, and a removed line may be a change lost from either
side. The advice to split a large commit is not printed for a merge, which cannot be split.

**What does not change:**

- The marker hash. It still binds the index against `HEAD`, in the form shared with the gate.
- The refusal of an empty-diff merge (#782), which runs first.
- The exclusion policy's anchor, which stays `HEAD`.
- The two passes that use no reviewer, for a merge that is not narrowed. A small prose-only or
  excluded-files-only merge can take them today and still can. A narrowed review takes neither: it
  always reaches a reviewer, so this is not a return of `PASS-MERGE`.

## Why this is acceptable when ADR 0050 refused provenance

ADR 0050 refused two things. A local remote-tracking ref can be overwritten by any fetch, so this
decision does not read one. `ls-remote` was refused there because it puts a network call in a
10-second hook; litmus is not a hook. But ADR 0050 also shows that no URL or transport setting in a
repository is out of the author's reach, and that stays true here. **A session that repoints
`origin` can still choose what counts as main.**

The difference is what comes after. ADR 0050 guards a move of main itself, with nothing behind it.
This guards a commit on a feature branch, and that branch's PR is compared with the real base on
GitHub, where code smuggled in through a false main would show up as part of the PR.

That later check is not equally strong everywhere. In this repository it is Kody, CI and the merge
gate, except that a PR changing gate files can merge on CI alone (the bootstrap exception in
`pre-merge-gate.sh`). Another repository may have only CI, or nothing. The residual is accepted on
the ground that it needs a false `origin` (a deliberate one, or a fork checkout without an `upstream`
remote), and that the control being replaced in practice is a skip file, which reviews nothing.

## Alternatives

- **Compare with the merged commit** (#1365's suggestion, and the first draft of this ADR). Hides a
  resolution that takes main's version and so drops the branch's change. It also restates the whole
  branch: 29 of 166 recent PRs here are over the per-commit size limits.
- **Show only files that differ from both parents.** Hides a change dropped from either side.
- **Show the full diff and downgrade findings on main's lines.** Needs the same proof, and the
  reviewer still spends its budget on landed code.
- **Trust local `origin/main`.** Refused by ADR 0050: any fetch can overwrite it.
- **Pass a conflict-free merge without review** (#1365's first acceptance point). That is
  `PASS-MERGE` again (#782).

## Consequences

- A merge can break code without a textual conflict, including where a `merge=union` attribute
  tells git to keep both sides. The narrowed review does not look for that. The full diff
  against `HEAD` shows only main's half of it. Tests, CI and the PR review cover it.
- A merge of an older main can carry content main has since reverted. As long as the commit keeps both
  parents, that content does not land again, because main's later revert wins.
- A long-lived branch that is not on the protected list, such as a release branch, is treated as a
  feature branch: main's landed code arrives there without a second review. Naming it in
  `ref-ff-protected.local` restores the full review.
- An offline merge, and a merge of any other branch, gets today's full review.
- Retrying after a failed full review can carry that review's findings into a narrowed one. The
  reviewer may repeat them; it cannot pass anything because of them.
- The conditions hold when the review runs, not when the commit is made. The marker binds the staged
  diff only. After a narrowed pass, `MERGE_HEAD` can be replaced (as today: #622, #782), `HEAD` can be
  pointed at another branch on the same commit, and `git merge --quit` can turn the merge into an
  ordinary commit with one parent. In that last case main's code lands as the branch's own change,
  including content main has reverted, and no local review has read it. The PR diff does show it.
  Closing this needs a marker that names the parents, at the commit gate; see the revisit trigger.

## Verification

`tests/test-litmus-merge-review-1365.sh`, under bash 3.2, with a stub reviewer that records its
prompt. Narrowed: a resolved conflict, a change dropped from each side, a smuggled file, a linked
worktree, an ancestor of the tip, a tip that has to be fetched, a prose-only resolution (which must
still reach the reviewer), one side of a long conflict kept whole. Full: a file with one of two
conflicts left unresolved, a setting or attribute changed since the merge stopped, an octopus merge, a
commit not on the remote, a forged local `origin/main`, an unreachable or stalled remote, the default branch, a
declared branch, a tracked declaration file, a detached `HEAD`, an `upstream` remote, a merge driver,
a grafted history, a merge without conflicts, a failed audit append, and, each beside a resolved text
conflict, a modify/delete, a binary and a directory-rename conflict kept as git left them.
Both: the marker equals the hash the commit gate computes. `skills/litmus/SKILL.md` (#514) and
`docs/observability.md` are updated with it.

## Revisit trigger

A narrowed review that let through a problem the full diff would have shown, or #622 landing a
commit hook that can bind the parents. The second closes the gap between review and commit above.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
