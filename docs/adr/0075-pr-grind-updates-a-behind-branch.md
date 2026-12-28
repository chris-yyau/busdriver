# ADR 0075 — pr-grind updates a branch that is behind its base

**Status:** Accepted (2026-12-28, #1559, approved by the maintainer).
**Amends:** ADR 0054 (branch currency is now handled before the routing), ADR 0055 (its rejected alternative "pr-grind updates BEHIND branches and re-enters the loop",
kept rejected for #986) and ADR 0058 Decision 6 ("pr-grind does not post it automatically").

## Context

Branch protection here requires a PR branch to be up to date with `main`. When `main` moved during a
grind, pr-grind stopped and asked the operator to run `gh pr update-branch`, comment
`@kody review --force` and start again. On the Shipping route the kicker or the merge watch did the same.

ADR 0055 named a revisit trigger: "Base churn makes re-kicks common enough to cost real time." It fired:

- Dive-And-Dev/chrisyau.me#681 went through 6 such cycles in 20 hours (#1559).
- Sessions on one machine hold about 770 update commands across roughly 330 PRs in six weeks (a text
  search, so approximate).

The maintainer's standing rule already is "If the branch is behind, update it and re-grind", so every
session did it by hand.

## Decision

1. Completion gets one **branch-currency step**, `scripts/pr-grind-update-branch.sh`. It runs after the ack
   and check gates and before Shipping routing, so it serves the merge route and the Shipping route.
2. When the PR is `BEHIND`, the script asks GitHub to merge the base into the branch, pinned to the reviewed
   head. It fast-forwards the worktree, posts `@kody review --force`, and prints the new head and base. It
   never rebases, pushes or merges the PR.
3. The dispatcher then runs the loop again on the new head: every required check and every reviewer
   counts again. Nothing carries over from the old head.
4. At most **3 updates per PR**. The count is the number of merge commits in the PR's range, so a new run
   cannot reset it, and updates made by hand count. After that the operator is asked to update once more or
   to wait. The message no longer offers an admin merge: the step runs before Shipping routing, so that
   could have skipped Shipping.
5. A `BEHIND` refusal from the kicker, or `behind` from the merge watch, means the base moved after the step.
   The session runs `/pr-grind` again with the same flags and counters instead of asking the operator to.
   An agent-config PR keeps the operator-only ADR 0054 D4 escape.
6. `--no-merge` skips the step: it asks for a report, not for changes to the PR. The report says when the
   branch is behind.

ADR 0055 rejected this because it "needs loop re-entry, a recomputed BASE_SHA, worktree sync and probe
state, and it keyed on `baseRefOid`". The loop has had a re-entry since #1363. The script does the sync and
finds the new base itself, from the live base branch. There is no probe state: the count is in the PR's commits.

## Alternatives

- **GitHub merge queue.** Not available here: GitHub offers it for public repositories owned by an organization and
  for private ones on Enterprise Cloud. busdriver belongs to a personal account.
- **Turn off the up-to-date rule.** Rejected: a PR could then merge with checks that never ran on the result.
- **Skip the new round when the base only changed unrelated files** (#1559, option 2). Not taken: the checks and
  reviews of the new head are what makes the update safe.
- **A shared queue across sessions** (#1559, option 3). Not taken: more machinery than the problem shown so far.
- **A counter in the dispatcher.** Rejected: it starts at zero on every run, the fault ADR 0036 fixed elsewhere.

## Consequences

- The operator no longer has to act when `main` moves.
- **The wait stays.** Each update costs a full round, about 25 minutes, and a busy `main` can still win three
  times in a row. Five PRs that were updated often hold 4 to 8 merge commits, so each would have reached the
  limit.
- Each update makes one Kody review and one CI run, as the manual route did.
- GitHub can pin the head of an update but not its base. If someone gives the PR another base in the moment
  before the request, GitHub merges that base into the branch. The script sees it and stops; the PR is not merged.
- Accepted: the script checks that the worktree is on the PR branch and then runs `git merge --ff-only`. If
  another process switches that checkout to `main` in the instant between, local `main` moves to the update
  commit. Nothing is lost or pushed, and the error names the branch. The other ways to move the branch are
  worse: they leave the checkout detached, can drop a commit made meanwhile, or overwrite an ignored file.
- The update commit and the comment are made with the operator's GitHub account.
- **Revisit when** PRs often reach the limit: then a queue is worth its cost.
