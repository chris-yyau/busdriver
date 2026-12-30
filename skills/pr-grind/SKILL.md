---
name: pr-grind
description: >
  Post-PR feedback loop — reads CI failures and reviewer comments, fixes issues, pushes,
  and repeats until the PR is clean. Use after creating a PR or on any existing PR that
  needs attention.
origin: custom
---

# PR Grind — Iterative PR Feedback Resolution

## When to Use

- After `gh pr create` succeeds and you want to stay on it until merge-ready
- When CI is failing on an open PR
- When reviewer comments need addressing
- Manually: `/pr-grind` or `/pr-grind 123` or `/pr-grind https://github.com/owner/repo/pull/123`

**Announce at start:** "Grinding PR #N — will iterate until CI is green and comments are resolved, then merge, or stop at Ready for Shipping (posting one Cursor Shipping kick when eligible) if the repo opted in." (If `--no-merge`, drop "then merge" and the kick clause: `--no-merge` never posts a kick.)

## Authority Hierarchy

**Merge gate (authoritative — all must be satisfied):**
- Required status checks: green — per `.github/required-checks.lock` `required[]` when present (allowlist mode: only those names block); otherwise all checks except `ADVISORY_PATTERN`/CodeScene (advisory-fallback mode). The lock is the single source of truth for both the pre-merge gate and pr-grind, computed by `scripts/relevant-check-status.sh`. **In allowlist mode, "green" means every lock-required check REPORTED green** — a required check with no run on this HEAD counts as pending, not as absent (#515).
- Actionable findings on YOUR PR's changed lines: addressed (fix or justified reply)
- PR title/body: conventional commit + scope

**Bounded-wait advisory (best-effort, capped by `--max-wait`):**
- AI reviewer acks (Kody, compulsory via Tier K — ADR 0058; Codex)

**External policy gates (NOT something pr-grind can resolve — surfaces to the operator):**

GitHub branch-protection settings encode org policy that pr-grind has no automated recourse for. When this is the sole remaining blocker (CI green, bots ack HEAD, threads resolved), the dispatcher BAILs with `RESULT_BAIL_CATEGORY=policy` and surfaces operator-decision options (see "Approver-Gap Detection" later in this file). pr-grind NEVER auto-bypasses org policy; the `--admin-on-approver-gap` flag is the explicit opt-in for the narrow case where the operator has admin/maintain permission AND the repo carries an audit workflow.

**Best-effort (low priority, addressed if fix budget allows — counts against `--max-fix`, not `--max-wait`):**
- Style/nit findings: typically fixed because the effort is low

**Invariant:** required status checks are the merge authority. AI reviewer acks are bounded-wait advisory signals — apps rate-limit, freeze, or fail; `--max-wait` is the backstop. On exhaustion the loop **bails to the operator** (does NOT silently merge AND does NOT wait forever). Never wait indefinitely for any single reviewer app.

## Architecture: Dispatcher + Per-Round Worker

This skill is a **thin dispatcher**. The actual round work runs in a fresh `pr-grinder` subagent (opus, like every Claude route — ADR 0046), dispatched once per round.

**This file is dispatcher-only. The worker does not read it.**

**This page is all a normal round needs.** The other files are in
`${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/`. The merge path — everything from `RESULT_STATUS=clean`
through the `pr-grind-clean.local` marker and `gh pr merge` — lives in
`references/completion.md`, and is **mandatory reading before any merge-path
action**. Read it when the
loop exits clean — not before, and never skip it. The manual push recovery lives in
`references/push-bail-recovery.md`; read it only to help an operator recover a push bail.
`references/out-of-scope-dismissals.md` is for the worker, not for you.
`unusable-worker-output.md`, `solo-admin-opt-in.md` and `skip-pr-grind.md` are for the cases named where this page
points to them. `dispatcher-loop-notes.md` (the reasons behind these rules) and `commit-block-contract.md` are
not needed to run a grind: read them before you change this page or a script it calls.

## Anti-Patterns (DO NOT)

| Trap | Why it breaks the loop |
|------|----------------------|
| Looping rounds inside the subagent | Subagent contract is one round per dispatch. The dispatcher owns the loop. |
| Collecting feedback while checks are still pending | You'll miss reviewer findings, fix a partial set, push, and trigger a second review cycle unnecessarily |
| Declaring "Round complete" after push without waiting | The push triggers a new review cycle — you must wait for IT to finish before declaring done |
| Only waiting for CI (build/lint/test), ignoring reviewer bots | Kody's `Kody Code Review` is a check too — `gh pr checks` shows it as pending while Kody reviews |
| Fixing pre-existing issues flagged by automated reviewers | Scope creep — only fix issues in YOUR changed code |
| Enabling GitHub auto-merge before pr-grind completes | The PR merges as soon as CI passes — before reviewer comments are addressed. pr-grind merges by default after all checks pass and comments are addressed. |
| Giving compound "grind then merge" instructions | Agent optimizes for merge as terminal goal, skipping CI wait. Just invoke `/pr-grind` — merge is the default. |
| Declaring PR clean without verifying check results | Checks completing (pass/fail/skip) ≠ checks passing — always verify status before writing the clean marker |

## Safety Rails

- **Max iterations:** Two independent budgets — **fix-rounds** (default 5, override with `--max-fix N`) cap how many dispatcher-owned fix commits can be pushed; **wait-rounds** (default 8, override with `--max-wait N`) cap how many polling rounds spent waiting for slow bots to ack HEAD. A round is classified as a *fix round* when `RESULT_COMMIT_SHA != "none"` and as a *wait round* otherwise. Bail when EITHER counter exhausts its budget. The legacy `--max N` flag is accepted as a deprecated alias that sets both budgets to N (emits a deprecation warning).
- **Autonomous by default:** Grinds without pausing between rounds
- **Merges by default:** After grinding clean, pr-grind merges the PR. Pass `--no-merge` to skip the merge and just declare "Ready for merge". This is NOT GitHub auto-merge — pr-grind merges *after* all checks pass and all comments are addressed, inside its own control flow. **Exception — Shipping routing (ADR 0054, amended by ADR 0055):** in a repo whose base branch tip carries `.cursor/skills/verify-*/`, a PR that touches anything outside the built-in skip list stops at "Ready for Shipping" instead, even with `--no-merge`: no merge, no clean marker. pr-grind then posts one Cursor Shipping kick when the PR is eligible (`scripts/shipping-kick.py`), and the cloud agent lands it; pr-grind watches for that merge in the background and then offers the operator cleanup commands without running them (`scripts/shipping-merge-watch.sh`); with `--no-merge` it still removes the markers but posts no kick. See `scripts/needs-shipping.py`.
- **Branch updates (ADR 0075):** when a clean PR is only `BEHIND` its base, Completion updates the branch with a merge commit, asks Kody for a review and grinds the new head, at most 3 times per PR (counted in the PR's commits, so a new run does not reset it). Never with `--no-merge`, never by rebase or force-push.
- **Bail triggers:** Stop immediately and clean up worktree if:
  - A comment is a design/scope question (not a code fix)
  - CI fails on an unrelated flaky test 3 times in a row
  - The fix would require architectural changes
  - The fix would require rewriting published git history (force-push, `git commit --amend` on a pushed SHA, `git filter-branch`, interactive rebase on pushed commits)
  - Max fix-rounds reached (dispatcher pushed `MAX_FIX` fix commits without converging clean)
  - Max wait-rounds reached (slow bot(s) never acked HEAD within `MAX_WAIT` polling rounds)
  - Completion refused the same reviewed head twice (stale ack re-query, or the marker writer's `acks`/`head`), or refused it once with a round budget already spent → `env` (#1363; "Re-entry cap" in `references/completion.md`)
  - ADR 0064 waiver refused (`not-docs-only`/`incomplete`) → `policy`; waiver step error → `env`. Both remove any clean marker first; the merge decision is the operator's
  - External policy gap (branch protection requires `N >= 1` human APPROVED reviews the author cannot self-provide, org-level rule blocks merge, or similar non-resolvable structural blocker). Excluded from `MAX_FIX`/`MAX_WAIT` accounting — there is nothing to fix and nothing to wait for. Dispatcher emits `RESULT_BAIL_CATEGORY=policy`; the operator decides via the surfaced decision message (see "Approver-Gap Detection").
  - **On any bail:** if Step 0 created an ephemeral worktree, `cd "<original-worktree-path>"` and `git worktree remove "../pr-grind-<PR_NUMBER>" --force 2>/dev/null || true` before exiting. Skip when `NO_WORKTREE=1` — i.e. either `--no-worktree` was passed OR Step 0's auto-fallback engaged because the branch was already checked out. The `|| true` keeps cleanup idempotent if the worktree was already removed.
- **Out-of-scope-acknowledged discipline rails:** the worker can dismiss a finding on YOUR PR's changed lines with one of 6 enumerated reasons (`schema-refactor`, `external-research`, `follow-up-deferred`, `cross-cutting-style`, `pre-existing-on-touched-line`, `false-positive`) — see `agents/pr-grinder.md` Step 3. Three rails bound the carve-out: (a) worker per-round cap of ≤3 dismissals, self-enforced; (b) dispatcher cumulative cap of ≤5 dismissals across the whole grind (Invariant 4); (c) dispatcher cumulative cap of ≤3 follow-up issues spawned (Invariant 4). Hitting either dispatcher cap BAILs with `RESULT_BAIL_CATEGORY=judgment` regardless of round status. The default is FIX — dismissal is the carve-out.

## CWD Reset Across Bash Calls

**The Claude Code Bash tool does not reliably preserve CWD across tool calls.** Every NEW bash block added to this SKILL.md that touches the worktree MUST start with `cd "$WORKTREE_DIR"` (template-substituted to the literal absolute path resolved in Step 0).

**Shell state — environment variables, aliases, functions, shell options — does NOT persist across Bash tool calls.** `export FOO=1` in one block does NOT survive into the next, even back-to-back.

## The Dispatcher Loop

```text
START
  ├── Resolve PR # (arg, current branch, or ask user), and record HOW it was named (#890):
  │     - all-digit argument, or auto-detect → PR_NUMBER=<N>; no invocation URL.
  │     - any other argument is a URL: one containing `'` → BAIL "unrecognised PR
  │       argument"; otherwise PR_NUMBER = the digits of the FIRST `/pull/<digits>`
  │       segment (none → BAIL before any worktree) and PR_INVOCATION_URL = the
  │       argument VERBATIM (never normalized or dropped — pr-head-identity.sh is
  │       the only shape validator). Step 0 receives PR_INVOCATION_URL as its
  │       second argument only on a URL invocation.
  ├── Step 0: Create ephemeral worktree
  ├── Resolve budgets (with deprecation handling for legacy --max):
  │     If BOTH `--max` and either `--max-fix`/`--max-wait` were passed →
  │       BAIL with reason "conflicting flags: --max cannot be combined with --max-fix or --max-wait"
  │       (the alias contract is "set both to N"; combining with explicit budgets is ambiguous).
  │     If `--max N` was passed (and neither `--max-fix` nor `--max-wait`):
  │       MAX_FIX  = N
  │       MAX_WAIT = N
  │       emit "⚠️  --max is deprecated; use --max-fix and --max-wait. Note: legacy --max=N capped TOTAL rounds at N; the alias allows up to 2N rounds (N fix + N wait)."
  │     Otherwise:
  │       MAX_FIX  = --max-fix N value (default 5)
  │       MAX_WAIT = --max-wait N value (default 8)
  │     Validate budgets after resolution:
  │       If MAX_FIX < 1 or MAX_WAIT < 1 →
  │         BAIL with reason "invalid budget: --max-fix and --max-wait must be positive integers (>= 1)"
  ├── Resolve flag-to-state translations (consumed by downstream bash blocks):
  │     ADMIN_FLAG_PASSED       = 1 if `--admin-on-approver-gap` was passed, else 0
  │     NO_WORKTREE             = 1 if `--no-worktree`             was passed, else 0
  │     REVIEWED_HEAD           = the full 40-char HEAD_FULL_SHA captured in the
  │                               classification block (the `HEAD_FULL_SHA=` line
  │                               scripts/completion-ack-requery.sh prints on
  │                               success), carried forward to BOTH
  │                               Completion merge blocks as `--match-head-commit`
  │                               (#427) AND written as the second field of the
  │                               pr-grind-clean marker (#505). Remember the SHA the
  │                               acks were classified against — do NOT re-derive it
  │                               at merge time or at marker-write time; re-deriving
  │                               stamps a post-classification push as reviewed.
  │     ORIGINAL_WORKTREE_PATH  = the absolute repo root of the checkout Step 0 runs
  │                               in (`git rev-parse --show-toplevel` at the
  │                               session cwd, before Step 0). It is the
  │                               `<original-worktree-path>` placeholder in
  │                               references/completion.md and the bail cleanup.
  │                               Not used when
  │                               NO_WORKTREE=1 (#1209).
  │     # These are NOT exported as shell env vars — bash exports do NOT survive
  │     # across Claude Bash tool calls (each tool call gets a fresh shell). The
  │     # dispatcher (Claude) MUST remember each flag's resolved value in
  │     # conversation context and template-substitute the literal 0/1 into every
  │     # downstream Bash block that needs it.
  └── Initialize: PRIOR_COMMIT_SHA=none, PRIOR_ATTEMPTS=[],
                   fix_round=0, wait_round=0,
                   round_number=0,
                   # "Grinding again" (references/completion.md) says which of these values it keeps.
                   total_scope_skipped=0,
                   total_issues_spawned=0,
                   PRIOR_REVIEWER_ACKS="kody-ai=none",
                   COMPLETION_REENTRY_HEADS=[],
                   # COMPLETION_REENTRY_HEADS lists every head Completion has sent
                   # back into the loop (#1363). A second refusal of a listed head
                   # BAILs `env`: see "Re-entry cap" in references/completion.md.
                   # No round removes an entry.
                   PRIOR_CODEX_ACK="none"

LOOP (terminates when fix_round >= MAX_FIX OR wait_round >= MAX_WAIT):
  │
  ├── round_number += 1                  # pre-increment so ROUND=<N> is 1-indexed at dispatch time
  │
  ├── Derive durable grind provenance — BEFORE the Agent dispatch, EVERY round:
  │     # Substitute the literals remembered from Step 0 (<WORKTREE_DIR>,
  │     # <BASE_SHA>, which a branch update replaces, ADR 0075); shell state does not
  │     # survive across Bash tool calls.
  │     #
  │     HEAD_SHA=$(git -C <WORKTREE_DIR> rev-parse HEAD) \
  │       || { echo "GRIND_PROVENANCE_FAILED rev-parse"; exit 1; }
  │     BASH_ENV= ENV= command bash "${CLAUDE_PLUGIN_ROOT}/scripts/grind-pr-commits.sh" --context \
  │       -C <WORKTREE_DIR> <PR_NUMBER> <BASE_SHA> "$HEAD_SHA" \
  │       || { echo "GRIND_PROVENANCE_FAILED scan"; exit 1; }
  │     #
  │     # rc 0  → stdout is exactly THREE lines — `GRIND_SHAS=…`,
  │     #         `GRIND_SHAS_STATUS=ok` and `GRIND_HEAD_SHA=…`. Copy ALL THREE
  │     #         verbatim into the context block below. Do NOT re-resolve the
  │     #         head in a later block: shell state does not cross a Bash-tool
  │     #         boundary, and a re-resolved head would pair THIS set with a
  │     #         NEWER commit, which the consumer accepts — recreating the very
  │     #         bypass the binding closes. The scanner emits it so all three
  │     #         come from one scan.
  │     #         All THREE fields travel
  │     #         together or none do.
  │     # rc ≠ 0 → BAIL `env` BEFORE dispatching. The worker is never launched on
  │     #         an unverifiable set. Do NOT substitute
  │     #         `GRIND_SHAS_STATUS=unavailable` and dispatch anyway — that
  │     #         value exists only to make the worker-side contract explicit.
  │     #
  │     # Never pipe this call; never count its lines yourself.
  │
  ├── Write-block preflight (every round, BEFORE dispatch) — #625:
  │     # Optimization only; fail-OPEN. The PreToolUse gates stay fail-CLOSED;
  │     # the worker's `env` bail stays the mid-round backstop.
  │     bash "${CLAUDE_PLUGIN_ROOT}/scripts/pr-grind-write-block-preflight.sh" \
  │       -C <WORKTREE_DIR>
  │     # exit 0 → clear (or detector unreadable/unresolvable) → dispatch
  │     # exit 1 → definite block (pending design-review markers, or freeze-scope
  │     #         that excludes this worktree). Surface the script's stdout to the
  │     #         operator (it names the blocking doc / freeze path and the
  │     #         release path, including the "do not drain unless abandoned"
  │     #         caveat). BAIL `env` WITHOUT dispatching — do not spend a round.
  │     # exit 2 → usage error → fail OPEN (dispatch); do not invent a block
  │     # Never create/disarm the operator-only design-review skip file; never
  │     # invoke design-clear.sh from this path. Read-only observation of an
  │     # already-active lease (mtime + slots) is allowed; never claim a slot.
  │
  ├── Dispatch a round:
  │     Agent(subagent_type="pr-grinder", prompt=<context block>)
  │     ↳ Subagent does ONE round (Steps 1–6.5), returns RESULT_* tags
  │
  ├── Parse subagent output (extract tags only — control flow is sequential):
  │     The worker owns triage and staging only. The dispatcher owns commit
  │     composition, litmus, commitlint, push, and
  │     post-push ack synthesis through `scripts/dispatcher-commit-block.sh`.
  │     Invariants still run before any terminal clean/continue decision.
  │
  │     RESULT_STATUS=clean       → eventually: invariants pass, go to COMPLETION
  │     RESULT_STATUS=bail        → break loop, go to BAIL
  │     RESULT_STATUS=needs_more  → route as fix-round or wait-round below
  │
  ├── Update discipline-rail counters (runs on EVERY status, including bail/clean):
  │     scope_skipped_this_round = sum of every integer N matched by the
  │                                regex `scope-skipped:[a-z-]+:(\d+)` across
  │                                ALL bot-ledger entries this round.
  │                                Segments inside a single disposition are
  │                                `+`-joined; the entry split (which the
  │                                regex match honors implicitly) is `,`.
  │                                A disposition with no segments contributes 0.
  │     total_scope_skipped += scope_skipped_this_round
  │     issues_spawned_this_round = (RESULT_ISSUES_SPAWNED missing
  │                                   OR == "none") ? 0
  │                                  : count of comma-separated tokens.
  │     total_issues_spawned += issues_spawned_this_round
  │
  ├── Dispatcher commit/state-synthesis block (post-inversion):
  │     Evaluate guards first:
  │       1. RESULT_STATUS=needs_more AND staged changes AND RESULT_FIXES empty
  │          → BAIL judgment ("inconsistent worker state").
  │       2. RESULT_STATUS=clean AND staged changes
  │          → BAIL judgment ("orphaned staged changes on clean round").
  │
  │     Before routing (so the wait-round branch keeps them too), save the
  │     worker's own values, overwriting any from a previous round:
  │       WORKER_REVIEWER_ACKS=$RESULT_REVIEWER_ACKS and
  │       WORKER_CODEX_ACK=$RESULT_CODEX_ACK (Invariant 1 reads these —
  │       ADR 0058 Decision 3).
  │
  │     Routing:
  │       - RESULT_STATUS=needs_more + staged changes + RESULT_FIXES populated
  │         → Fix-round: invoke `scripts/dispatcher-commit-block.sh`.
  │       - RESULT_STATUS=needs_more + no staged changes
  │         → Wait-round: invoke the same script. It commits nothing and refreshes the acks.
  │       - RESULT_STATUS=clean + no staged changes
  │         → Merge path; worker-emitted acks are authoritative for clean path.
  │       - RESULT_STATUS=bail
  │         → BAIL.
  │       - Any other RESULT_STATUS
  │         → BAIL judgment with reason `unrecognized RESULT_STATUS=<value>`.
  │
  │       Delegation, fix-round or wait-round: run the "Dispatcher invocation (envelope wrapper)" bash block below
  │
  │     Parse the last stdout line as exactly one JSON envelope:
  │       - Success: set RESULT_COMMIT_SHA, RESULT_REVIEWER_ACKS,
  │         RESULT_ACK_TIERS, AND RESULT_CODEX_ACK from
  │         `result_commit_sha` / `result_reviewer_acks` / `result_ack_tiers` /
  │         `result_codex_ack`. Every success envelope carries all four, and
  │         result_ack_tiers is ALWAYS computed from the SAME ack-ledger pass as
  │         result_reviewer_acks (ADR 0001 core invariant): fix-rounds and
  │         wait-rounds compute both freshly from the post-push / refresh
  │         ACK_EMIT_TIER=1 pass; the clean pass-through carries the worker's
  │         acks and tiers verbatim (one worker Step 6.5 pass).
  │         Backward-compat: if `result_ack_tiers` is absent (legacy
  │         commit-block), reset RESULT_ACK_TIERS to the all-`none` default
  │         (fail-CLOSED — strict pre-ADR-0001 behavior).
  │         Backward-compat: if the
  │         `result_codex_ack` key is absent from the JSON envelope (legacy
  │         commit-block that predates Codex gating), the DISPATCHER preserves
  │         its stored RESULT_CODEX_ACK from the worker unchanged — old workers'
  │         Codex acks remain stale-until-next-round (same pre-fix behavior),
  │         not silently promoted to "none".
  │       - Bail: set RESULT_BAIL_CATEGORY / RESULT_BAIL_REASON from
  │         `bail_category` / `bail_reason`, then go to BAIL.
  │
  ├── Invariant checks (fail-CLOSED — both must hold):
  │     1. If RESULT_STATUS=needs_more AND RESULT_COMMIT_SHA=none AND
  │        WORKER_REVIEWER_ACKS contains no `stale` entries AND
  │        WORKER_CODEX_ACK is not `stale` →
  │        BAIL with reason "subagent emitted needs_more without a commit
  │        SHA and without any stale ack — neither a fix nor a wait-for-
  │        bots is justified, so the loop has no progress signal".
  │        **Evaluated on the WORKER's values (ADR 0058 Decision 3), not
  │        the refreshed ones.** The wait-round refresh runs after the
  │        worker and can legitimately find every ack settled — Kody's
  │        60 s settle window routinely ends between the two snapshots, and
  │        any bot finishing in that gap does the same. That is progress,
  │        not its absence: dispatch the next round normally; its worker's
  │        own Step 6.5 pass sees the acks and returns `clean`, and
  │        Invariants 2 and 3 judge that envelope as usual.
  │     2. If RESULT_STATUS=clean AND (any registered bot in
  │        RESULT_REVIEWER_ACKS has value `stale` OR RESULT_CODEX_ACK
  │        is `stale`) →
  │        BAIL with reason "subagent reported clean but reviewer ack
  │        ledger has stale entries: <list>" (include `chatgpt-codex-connector`
  │        in <list> when RESULT_CODEX_ACK=stale).
  │        If RESULT_STATUS=clean AND RESULT_REVIEWER_ACKS has `kody-ai=none` →
  │        BAIL judgment: Kody never reads `none`, so the worker's ledger was
  │        not refreshed (ADR 0058 Decision 7).
  │     3. Bot-ledger coverage gate (Bug 1 — prose-review enumeration):
  │        For every bot in the **intersection** of RESULT_REVIEWER_ACKS
  │        and RESULT_BOT_LEDGER whose ack value is a <short-sha>
  │        (acked HEAD) — i.e., the bot definitely reviewed something
  │        on this PR AND has an enumeration entry — that ledger entry
  │        MUST have `n_total >= 1`. Skip a bot whose WORKER_REVIEWER_ACKS value is
  │        `stale`: it acked after enumeration; the next round judges it.
  │
  │        **Asymmetry: ledger and ack registry are not 1:1.** For ledger entries
  │        whose login is NOT in RESULT_REVIEWER_ACKS, this invariant
  │        does not apply — codescene and chatgpt-codex-connector are
  │        enumerated for content but their coverage is gated through the
  │        default-ledger "always include codescene and
  │        chatgpt-codex-connector in the default ledger" rule, not through this
  │        invariant.
  │
  │        Parse RESULT_BOT_LEDGER as comma-separated entries of shape
  │        `<login>=<n_actionable>/<n_total>:<disposition>`.
  │
  │        **Defensive count check FIRST.** The known-bot set is fixed
  │        (3 bots: `kody-ai`, `codescene-delta-analysis`,
  │        `chatgpt-codex-connector` — ADR 0058).
  │        After comma-splitting, the number of entries MUST equal 3; if
  │        it doesn't, BAIL with reason "malformed bot ledger: expected 3
  │        entries, got <N> — possible disposition comma corruption (the
  │        worker contract requires dispositions to contain no commas
  │        because they would split into phantom entries and could hide
  │        a HEAD-acked bot's `0/0` from this gate)".
  │
  │        Then for each entry not skipped above whose RESULT_REVIEWER_ACKS
  │        value looks like a short SHA (regex `^[0-9a-f]{7,40}$`).
  │          - if n_total == 0:
  │              **Bodyless-ack exemption (ADR 0001).** Look up the bot's
  │              tier in RESULT_ACK_TIERS (worker tag; parse as
  │              comma-separated `<login>=<tier>`, tier ∈ {A,B,C,D,E,K,none}).
  │                - if the login is `kody-ai` → BAIL for every tier letter,
  │                  including D, E and K (ADR 0058: Kody always leaves an
  │                  artifact, and a worker-supplied tier letter must not
  │                  excuse it), with the reason below.
  │                - if tier is `D` or `E` and the login is not `kody-ai` → PASS.
  │                - otherwise (tier A/B/C/K, tier `none`, RESULT_ACK_TIERS
  │                  missing, OR the bot's tier missing/unknown —
  │                  **fail-CLOSED**) → BAIL with reason "worker did not
  │                  enumerate findings for <bot> despite ack on <short-sha>
  │                  (tier <tier-or-?>) — possible prose-review coverage gap;
  │                  manual review required".
  │          - if n_total >= 1 → pass (worker enumerated; disposition
  │            is its decision)
  │
  │        `stale` and `none` ack values do NOT trigger this gate —
  │        `stale` means bot hasn't re-reviewed yet (Invariant 2 already
  │        gates on this for clean status); `none` means bot never posted,
  │        or only posted infra-error markers, or only a non-actionable
  │        PR-overview summary on an older commit.
  │
  │     4. Discipline rails — cumulative caps for the out-of-scope-
  │        acknowledged flow (see agents/pr-grinder.md Step 3
  │        "Out-of-Scope-Acknowledged Workflow").
  │
  │        Runs on EVERY round status, including `clean` AND `bail`
  │        (Invariants 1-3 run on `needs_more`/`clean` only — see the
  │        "Parse subagent output" comment above; Invariant 4 is the
  │        explicit exception).
  │
  │        Both bails are dispatcher-emitted with category=`judgment`.
  │
  │        Caps are INCLUSIVE — 5 dismissals and 3 spawned issues are
  │        the maximum ALLOWED (worker can use the full budget); the
  │        6th dismissal / 4th spawn is what BAILs.
  │
  │        - If total_scope_skipped > 5 →
  │            BAIL with reason "out-of-scope dismissal count is
  │            <total_scope_skipped> across <round_number> rounds —
  │            exceeds discipline rail of 5; operator review required",
  │            RESULT_BAIL_CATEGORY=judgment.
  │
  │        - If total_issues_spawned > 3 →
  │            BAIL with reason "follow-up-issue spawn count is
  │            <total_issues_spawned> across <round_number> rounds —
  │            exceeds discipline rail of 3; PR scope is too narrow or
  │            worker is misclassifying", RESULT_BAIL_CATEGORY=judgment.
  │
  ├── Codex first-engagement nudge on the CLEAN path (bounded-N per HEAD, ADR 0005 #673) — issue #467.
  │     If RESULT_STATUS == clean AND RESULT_CODEX_ACK == "none" AND the Codex kill switch
  │        is off (`${PR_GRIND_CODEX_RETRIGGER:-1}` != "0"), run this block BEFORE
  │        proceeding to COMPLETION. Per the "CWD Reset Across Bash Calls" contract it
  │        MUST open with `cd "$WORKTREE_DIR"` (template-substituted Step 0 path; the repo
  │        root under --no-worktree) so the wrapper's CWD-derived force-on root and the
  │        delegated CWD-relative marker resolve against the PR's own repo. `$PR_NUMBER`
  │        is the Step 0 literal; HEAD is read inside the correct worktree after the cd.
  │        A committed settings.json `env` block can set GH_HOST / GH_REPO and redirect these
  │        credentialed calls (#470), so the subshell PINS the host and CLEARS the repo override before any `gh`
  │        runs (covering the wrapper's delegated codex-active-repo.sh / codex-retrigger `gh`
  │        calls too), exactly as codex-nudge-premerge.sh:85-102 does. Do NOT derive the repo
  │        from an ambient `gh repo view` — that call is itself routable by GH_REPO/GH_HOST;
  │        pass the dispatcher-resolved `<owner>/<repo>` PR metadata (same template values the
  │        context block and COMPLETION use). The subshell ABORTS on a bad worktree (`|| exit 0`); the outer
  │        `|| true` keeps a failed nudge from ever blocking the clean path:
  │          ( cd "$WORKTREE_DIR" || exit 0
  │            export GH_HOST=github.com; unset GH_REPO
  │            bash "${CLAUDE_PLUGIN_ROOT}/scripts/codex-nudge-if-expected.sh" "$PR_NUMBER" \
  │              "$(git rev-parse HEAD)" "<owner>/<repo>" || true )
  │
  ├── Classify round and increment the appropriate counter:
  │     # ONLY runs on RESULT_STATUS=needs_more — bail and clean rounds skip this
  │     # block via the earlier branch in "Parse subagent output".
  │     If RESULT_COMMIT_SHA != "none" → fix_round  += 1   # dispatcher pushed a fix
  │     If RESULT_COMMIT_SHA == "none" → wait_round += 1   # worker waiting for bots
  │
  │     # Codex sole-stale-blocker auto-re-trigger (bounded-N per HEAD, #673) — ADR 0005.
  │     # On this WAIT-round (RESULT_COMMIT_SHA == "none", so HEAD is unchanged)
  │     # where Codex is the SOLE stale ack — RESULT_CODEX_ACK == "stale" AND no
  │     # registered bot in RESULT_REVIEWER_ACKS reads the literal "stale" (acked HEAD,
  │     # or kody-ai's ADR 0064 waiver `skipped-unlicensed`, which is not an ack) —
  │     # Codex will never self-ack the unchanged HEAD (it posts COMMENTED reviews /
  │     # 0 reactions; its thread resolutions predate the push, Tier-A.2 fail-closed),
  │     # so the next wait-rounds would just burn --max-wait and BAIL. Post `@codex
  │     # review` so Codex re-reviews HEAD before the next round (→ fresh
  │     # 👍/Tier-F ack → converge, or new findings → worker triages). Opt out: PR_GRIND_CODEX_RETRIGGER=0;
  │     # phrase override (forks): PR_GRIND_CODEX_RETRIGGER_PHRASE.
  │     # #679 — post via the ordinary helper (skip-when-hot; no sleep — preserves
  │     # worker→dispatcher mirror dedupe). Then --await-cooldown with the INTEGER
  │     # remaining wait rounds AFTER this round (`MAX_WAIT - wait_round`, template-
  │     # substituted — these are dispatcher conversation counters, NOT shell
  │     # variables; `$(( MAX_WAIT - wait_round ))` in a fresh Bash would read as 0
  │     # and skip pacing).
  │     # Pass a Bash tool timeout of at least 540000ms on this invocation: the
  │     # await sleeps at most AWAIT_SLEEP_CAP (480s) plus a 60s margin, whatever
  │     # COOLDOWN is (#867; tests/test-codex-retrigger.sh case 21 reads this
  │     # figure).
  │     If RESULT_COMMIT_SHA == "none" AND RESULT_CODEX_ACK == "stale"
  │        AND RESULT_REVIEWER_ACKS has no `stale` entry, run this block. Per the
  │        "CWD Reset Across Bash Calls" contract it MUST open with `cd "$WORKTREE_DIR"`
  │        (template-substituted to the literal Step 0 path — do NOT rely on shell-var
  │        persistence or on the inherited CWD; `$PR_NUMBER` is likewise the Step 0
  │        literal, and HEAD is read inside the correct worktree after the cd). The
  │        cd runs in a subshell and ABORTS on failure (`|| exit 0`) so a bad
  │        WORKTREE_DIR never lets git/gh run in the wrong repo:
  │          ( cd "$WORKTREE_DIR" || exit 0
  │            _head="$(git rev-parse HEAD)"
  │            bash "${CLAUDE_PLUGIN_ROOT}/scripts/codex-retrigger.sh" "$PR_NUMBER" "$_head" || true
  │            bash "${CLAUDE_PLUGIN_ROOT}/scripts/codex-retrigger.sh" --await-cooldown "$PR_NUMBER" "$_head" "<MAX_WAIT - wait_round>" || true )
  │
  └── Update state:
        PRIOR_COMMIT_SHA    = RESULT_COMMIT_SHA if RESULT_COMMIT_SHA != "none"; retained otherwise
        PRIOR_REVIEWER_ACKS = RESULT_REVIEWER_ACKS
        PRIOR_CODEX_ACK     = RESULT_CODEX_ACK   # on fix/wait-rounds: overwrite with result_codex_ack from commit-block envelope (post-push); on clean path: use worker-emitted value.
        PRIOR_ATTEMPTS     += "Round N (fix=<fix_round>/<MAX_FIX>, wait=<wait_round>/<MAX_WAIT>): commit=<RESULT_COMMIT_SHA>; fixes=<RESULT_FIXES>; failures=<RESULT_REMAINING>; acks=<RESULT_REVIEWER_ACKS>; scope-skipped=<scope_skipped_this_round>; spawned=<issues_spawned_this_round>"
        # commit= is the per-round provenance record: the SHA this round pushed,
        # or the literal `none` on a wait-round. Emit the SHA verbatim; the worker attributes a finding by
        # blaming its LINE (`git blame -L`) and testing the resulting SHA against
        # these values — not by the summary text, and not by which files a commit
        # touched (a grind commit and an author finding can share a file).
        # failures= is required — subagent's flaky-check bail (3+ rounds)
        # reads it.

# Loop exits naturally when fix_round >= MAX_FIX OR wait_round >= MAX_WAIT
# without ever seeing RESULT_STATUS=clean → fail-CLOSED to BAIL, NOT to
# COMPLETION. The PR isn't clean; we just ran out of attempts. Writing the
# marker here would silently merge an unfinished PR. There is no exception: a
# bot still stale at --max-wait goes to the operator (ADR 0077).
ON_LOOP_EXHAUSTED — two flavors, branch on which counter overflowed.
                     Both flavors emit RESULT_BAIL_CATEGORY=budget — this is the
                     dispatcher-only enum value documented in agents/pr-grinder.md
                     "Bail Triggers" (workers never emit `budget`; only the dispatcher
                     knows about MAX_FIX/MAX_WAIT exhaustion).
  fix_round  >= MAX_FIX   → BAIL with reason "max-fix iterations (<MAX_FIX>) reached without clean status",
                          RESULT_BAIL_CATEGORY=budget
  wait_round >= MAX_WAIT  → derive STALE_AT_BAIL from PRIOR_REVIEWER_ACKS AND PRIOR_CODEX_ACK
                          (both persisted in the Update state block above): the comma-separated list of
                          registered bot logins whose ack value is the literal string `stale`, PLUS
                          `chatgpt-codex-connector` when PRIOR_CODEX_ACK is `stale` (Codex lives outside
                          PRIOR_REVIEWER_ACKS, so a Codex-only wait would otherwise produce an empty list
                          and read as a classification bug).

                          Then BAIL with reason
                          "max-wait iterations (<MAX_WAIT>) reached without all bots acking HEAD;
                          latest stale: <STALE_AT_BAIL>" (or "<none>" if neither any registered bot nor
                          Codex is stale — which would itself be diagnostic, since exhausting wait-rounds
                          without any stale acks suggests a bug in the round-classification logic, not
                          a slow bot), RESULT_BAIL_CATEGORY=budget. When `kody-ai` is in
                          STALE_AT_BAIL, append: "kody-ai stale: if HEAD is a merge-only commit,
                          comment `@kody review --force`; if an outdated Kody thread is still open,
                          check the finding is fixed, then comment `@kody review --force` or resolve
                          the thread; otherwise check the Kody check-run and the
                          Kodus dashboard (app installed, branch configured, file limit)" (ADR 0058
                          Decision 6 — a plain `@kody start-review` skips again on a merge-only HEAD).

COMPLETION:
  ├── Verify checks one more time (defense in depth)
  ├── Recompute ack ledger and assert all entries are <HEAD-SHA> or `none`
  │   (`kody-ai`: <HEAD-SHA> or the ADR 0064 waiver `skipped-unlicensed` only;
  │   the waiver is granted only by the waiver step below)
  │   A bot that is now `stale` blocks (it re-posted): back into the LOOP
  │   once per reviewed head while a budget remains, else BAIL `env` (#1363,
  │   "Re-entry cap" in references/completion.md).
  ├── ADR 0064 waiver step (only when kody-ai=skipped-unlicensed; scripts/kody-waiver.py):
  │   stdout `waived`/exit 0 → Kody did NOT review, documentation-only PR, continue;
  │   exit 10 (`not-docs-only`/`incomplete`) → rm both markers, BAIL policy; anything
  │   else → rm both markers, BAIL env. Both marker writes require `waived`.
  ├── Branch currency (scripts/pr-grind-update-branch.sh, ADR 0075; skipped with --no-merge):
  │   exit 0 → the branch was BEHIND and is updated: take the printed BASE_SHA, reset the
  │   wait budget and go back to the LOOP; exit 3 → not behind, continue; exit 4 → 3 updates
  │   used, BAIL policy; exit 2 → fix the arguments and re-run; anything else → BAIL env.
  ├── Shipping routing (scripts/needs-shipping.py, ADR 0054; runs even with --no-merge):
  │   stdout `merge`/exit 0 → continue below; exit 10 → rm both markers, post one
  │   Shipping kick unless --no-merge (scripts/shipping-kick.py, ADR 0055), report
  │   Ready for Shipping, STOP (or grind again when the kick finds it BEHIND); anything
  │   else → rm both markers, BAIL env. Never merge.
  ├── Write .claude/pr-grind-clean.local at repo root (exit 0 only), only through scripts/pr-grind-clean-marker.sh,
  │   which re-runs the ack re-query and the ADR 0064 waiver and checks the live head first (#1167).
  ├── default → gh pr merge --squash --delete-branch
  ├── --no-merge (exit 0 only) → run the writer at the original-worktree repo root when it differs, report ready
  └── Cleanup ephemeral worktree (skip if NO_WORKTREE=1)

BAIL:
  └── Cleanup ephemeral worktree (skip if NO_WORKTREE=1), surface RESULT_BAIL_REASON to user
      together with, VERBATIM, the ENVELOPE_FILE=, RECOVERY_GIT_COMMON_DIR=,
      RECOVERY_CLONE= and RECOVERY_LIB_ROOT= lines that call printed on stderr
      (#890: the operator's only route to "Push bail recovery (manual only)")
```

### Dispatcher invocation (envelope wrapper)

The dispatcher call for a fix-round or a wait-round. Every line runs in ONE Bash tool call. First set the other
variables it reads: `RESULT_*` from this round's worker tags, by quoted heredoc like `PR_BRANCH`.

- `PRIOR_COMMIT_SHA` (#668): the dispatcher's remembered LAST FIX-ROUND SHA —
  conversation state, so template-substitute the literal (shell vars do not survive
  Bash tool calls; `"${PRIOR_COMMIT_SHA:-none}"` would always expand to none and
  defeat the double-count guard). RETAINED across wait-rounds (a wait-round's
  `RESULT_COMMIT_SHA=none` must not reset it — see "Update state" above) and `none`
  only until the first fix-round reports a SHA.
- `PR_HEAD_HOST` / `PR_HEAD_OWNER` / `PR_HEAD_NAME` (#890): the literal values from
  Step 0's `pr-head-identity.sh` output. Keep the single quotes — an unsubstituted
  placeholder then reaches the dispatcher as text and fails its validation loudly
  instead of parsing as a shell redirection.
- `PR_BRANCH` (#890 review): the value Step 0 printed after `PR_BRANCH=`, verbatim, as the
  single line between the `BD890 PR BRANCH END` heredoc markers (the space keeps any
  valid branch name from ending the heredoc early).

```bash
# bd890-envelope-wrapper:begin
_bd890_env_file=""
if _bd890_gcd=$(git -C "$WORKTREE_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
   && [ "${_bd890_gcd#/}" != "$_bd890_gcd" ] \
   && [ -d "$_bd890_gcd" ] \
   && [ -n "$PR_NUMBER" ] && [ -z "${PR_NUMBER//[0-9]/}" ] && [ "${PR_NUMBER#0}" = "$PR_NUMBER" ]; then
  _bd890_env_file=$(umask 077; mktemp "$_bd890_gcd/pr-grind-bail-${PR_NUMBER}.XXXXXX") || _bd890_env_file=""
fi
if [ -z "$_bd890_env_file" ]; then
  printf '%s\n' '{"bail_category":"env","bail_reason":"pr-grind: cannot create durable envelope file in the git common dir; dispatcher not run"}'
  exit 1
fi
printf 'ENVELOPE_FILE=%s\n' "$_bd890_env_file" >&2
# Recovery coordinates (stderr, bash %q-quoted so they paste as inert words):
printf 'RECOVERY_GIT_COMMON_DIR=%q\n' "$_bd890_gcd" >&2
printf 'RECOVERY_CLONE=%q\n' "$(dirname -- "$_bd890_gcd")" >&2
_bd890_root=${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-}}   # the dispatcher's own plugin-root expression
if [ "${_bd890_root#/}" != "$_bd890_root" ]; then
  printf 'RECOVERY_LIB_ROOT=%q\n' "$_bd890_root/scripts/lib" >&2
else
  printf 'RECOVERY_LIB_ROOT=\n' >&2
fi
IFS= read -r _bd890_branch <<'BD890 PR BRANCH END' || _bd890_branch=""
<PR_BRANCH — the headRefName Step 0 resolved, verbatim>
BD890 PR BRANCH END
if [ "$(git -C "$WORKTREE_DIR" symbolic-ref -q HEAD)" != "refs/heads/$_bd890_branch" ]; then
  _bd890_bail='{"bail_category":"env","bail_reason":"pr-grind: WORKTREE_DIR is not on the PR head branch Step 0 resolved; dispatcher not run, nothing committed or pushed"}'
  printf '%s\n' "$_bd890_bail" >"$_bd890_env_file" || true   # stdout below still carries it
  printf '%s\n' "$_bd890_bail"
  exit 1
fi
_bd890_rc=0
BUSDRIVER_PLUGIN_ROOT="$_bd890_root" \
WORKTREE_DIR="$WORKTREE_DIR" \
CLAUDE_PLUGIN_ROOT="$CLAUDE_PLUGIN_ROOT" \
PR_NUMBER="$PR_NUMBER" \
RESULT_STATUS="$RESULT_STATUS" \
RESULT_FIXES="$RESULT_FIXES" \
RESULT_REVIEWER_ACKS="${RESULT_REVIEWER_ACKS:-}" \
RESULT_ACK_TIERS="${RESULT_ACK_TIERS:-}" \
NO_WORKTREE="${NO_WORKTREE:-0}" \
PRE_DISPATCH_BASELINE="${PRE_DISPATCH_BASELINE:-[]}" \
BUSDRIVER_ALLOW_NO_COMMITLINT="${BUSDRIVER_ALLOW_NO_COMMITLINT:-0}" \
PRIOR_COMMIT_SHA=<PRIOR_COMMIT_SHA — last fix-round SHA, literal, retained across wait-rounds; "none" until first fix-round> \
PR_HEAD_HOST='<PR_HEAD_HOST — literal from pr-head-identity.sh stdout>' \
PR_HEAD_OWNER='<PR_HEAD_OWNER — literal from pr-head-identity.sh stdout>' \
PR_HEAD_NAME='<PR_HEAD_NAME — literal from pr-head-identity.sh stdout>' \
bash "$_bd890_root/scripts/dispatcher-commit-block.sh" >"$_bd890_env_file" || _bd890_rc=$?
if ! cat "$_bd890_env_file"; then
  printf '%s\n' '{"bail_category":"env","bail_reason":"pr-grind: envelope file unreadable after dispatch; see ENVELOPE_FILE"}'
  [ "$_bd890_rc" -ne 0 ] || _bd890_rc=1
fi
exit "$_bd890_rc"
# bd890-envelope-wrapper:end
```

If the common directory cannot be resolved or `mktemp` fails, the
dispatcher never runs — no commit, no push — and the block's last stdout line is an
`env` bail.

## Step Details

### Step 0: Create Ephemeral Worktree

Create an isolated worktree so the user's main workspace stays free for their next task.

Step 0 is `scripts/pr-grind-step0.sh`. Run it as its own Bash call at the session cwd — no `cd` first; the `cd` into the worktree it makes lasts only for the script. Pass the URL argument only when START's "Resolve PR #" recorded a URL invocation, verbatim and inside the single quotes:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/pr-grind-step0.sh" <PR_NUMBER>
```

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/pr-grind-step0.sh" <PR_NUMBER> '<PR_INVOCATION_URL>'
```

- **Exit 0** — proceed. Shell state does not survive across Bash tool calls, so Claude MUST remember each record it printed as a literal and template-substitute it into every downstream block (never `$BASE_SHA` and the like in a later block — it resolves to empty in a fresh shell): `PR_BRANCH=` (the envelope wrapper's heredoc), `PR_BASE_BRANCH=` (the branch-currency step), the three `PR_HEAD_HOST=` / `PR_HEAD_OWNER=` / `PR_HEAD_NAME=` lines (the dispatcher invocation), `pr-grind-mode: no-worktree` when present (see below), the final `WORKTREE_DIR=`, and `BASE_SHA=` (the 40-hex grind-provenance floor).
- **Exit 1** — a hard BAIL: surface the printed reason and HALT pr-grind. Do not proceed to any later step. A non-trunk base (anything but main/master/develop) bails here unless the operator opted in — `touch .claude/skip-baseref-check.local` in their own terminal, or `export PR_GRIND_ALLOW_NON_MAIN_BASE=1` in the PARENT shell before launching claude (inline `PR_GRIND_ALLOW_NON_MAIN_BASE=1 claude` does not work, same rule as SKIP_LITMUS); never create the skip file yourself.
- **Exit 2** — bad arguments (nothing on stdout): fix the substitution and re-run.

**When the `pr-grind-mode: no-worktree` line appears, the dispatcher MUST treat the rest of the run as if `--no-worktree` was passed** — set `NO_WORKTREE=1` in every subsequent bash block, skip the worktree cleanup at COMPLETION and BAIL, and write `pr-grind-clean.local` to the current repo root rather than copying it across worktrees. The final `WORKTREE_DIR=` line is the resolved path the dispatcher should pass to the subagent context block.

### Dispatch a Round (default path)

Build the context block and dispatch the subagent. The block must include everything the subagent needs — it has no memory of prior rounds.

**Generate a unique `RESULT_FILE` path BEFORE dispatch** so the worker's belt-and-suspenders RESULT-block backup (per `agents/pr-grinder.md` "Output Format") is uniquely scoped to this dispatch attempt. Use `mktemp -t pr-grinder-result.XXXXXXXX` (preferred) or compose `/tmp/pr-grinder-result-${PR_NUMBER}-${ROUND}-$$-$(date +%s%N).txt`; either form prevents a stale leftover from a prior round / session / concurrent grind from being mis-parsed as the current round's output.

```text
Agent invocation:
  subagent_type: pr-grinder
  description: pr-grind round N
  prompt: |
    PR_NUMBER=<N>
    OWNER=<owner>
    REPO=<repo>
    WORKTREE_DIR=<absolute path>
    ROUND=<N> (fix=<fix_round>/<MAX_FIX>, wait=<wait_round>/<MAX_WAIT>)
    RESULT_FILE=<unique tmp path generated above>
    PRIOR_COMMIT_SHA=<sha or "none">
    GRIND_SHAS=<full-sha,full-sha,... or "none">        (verbatim from the pre-dispatch producer)
    GRIND_SHAS_STATUS=ok                                (verbatim; emitted together with GRIND_SHAS, always)
    GRIND_HEAD_SHA=<full OID>                           (verbatim; the HEAD the set was derived at)
    PRIOR_REVIEWER_ACKS=<login=value,login=value,...> (round 1: every registered bot = none)
    PRIOR_ATTEMPTS:
      - Round 1 (fix=<fix_round>/<MAX_FIX>, wait=<wait_round>/<MAX_WAIT>): commit=<sha or "none">; fixes=<summary>; failures=<failed-check-names or "none">; acks=<login=value,...>
      - Round 2 (fix=<fix_round>/<MAX_FIX>, wait=<wait_round>/<MAX_WAIT>): commit=<sha or "none">; fixes=<summary>; failures=<failed-check-names or "none">; acks=<login=value,...>
      ...

    Execute one round per agents/pr-grinder.md. Return RESULT_* tags.
```

After the subagent returns, **scan the response for lines matching `^RESULT_<NAME>: ` and extract each tag's value**. Don't rely on a fixed line count — `RESULT_BAIL_REASON` is only present on bail. Parsing by tag prefix is robust to additions/omissions. If the same tag appears multiple times (e.g., the subagent quotes a review comment that happens to contain `RESULT_STATUS:`), use the **last** occurrence — the canonical block is at the end of the response.

**Read `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/unusable-worker-output.md` before you bail on a worker's output, guess at it, or dispatch again**, when any of these holds:

- after that scan there is no `RESULT_STATUS`, or its value is not `clean`, `needs_more` or `bail`;
- `RESULT_COMMIT_SHA`, `RESULT_FIXES`, `RESULT_REMAINING`, `RESULT_REVIEWER_ACKS` or `RESULT_BOT_LEDGER` is missing, or a legacy tag (`RESULT_VERDICT`, `RESULT_HEAD_SHA`, `RESULT_ROUND_ACKS`) appears;
- the worker was killed, failed, or came back as `[Request interrupted by user]`: a stalled worker is not an operator stop (#558).

It holds the alias rules, the `RESULT_FILE` fallback, the missing-tag rule and the one re-dispatch a stalled round gets.

The full tag set:

```
RESULT_STATUS: clean | needs_more | bail              (always present)
RESULT_COMMIT_SHA: <sha or "none">                    (always present; dispatcher-synthesized on fix-round and wait-round paths; worker-advisory on clean path)
RESULT_FIXES: <one-line summary>                      (always present)
RESULT_REMAINING: <one-line or "none">                (always present)
RESULT_REVIEWER_ACKS: <login=value,login=value,...>   (always present; dispatcher-synthesized on fix-round and wait-round paths; worker-advisory on clean path; values: <short-sha> | none | stale, plus `skipped-unlicensed` for `kody-ai` only — the ADR 0064 waiver, not an ack; early-bail paths emit the all-`none` default initialized before Step 0)
RESULT_ACK_TIERS: <login=tier,login=tier,...>         (worker tag, additive/backward-compatible; tier ∈ {A,B,C,D,E,K,none} = the ack-ledger tier that produced each bot's HEAD-ack, or `none` when the bot is not HEAD-acked. MISSING TAG (old-contract worker) → Invariant 3 falls back to its strict pre-ADR-0001 behavior (n_total==0 on a HEAD-ack always bails); do NOT bail "subagent output unparseable" on a missing RESULT_ACK_TIERS — additive, not version-pinned.)
RESULT_CODEX_ACK: <short-sha | stale | none>          (Codex's ack, gated like a registered bot but tracked SEPARATELY from RESULT_REVIEWER_ACKS because none of its three ack tiers are the SHA-keyed structured acks the other bots use. Additive/backward-compatible: MISSING TAG (old-contract worker) → treat as empty (`!= stale`), so Invariant 1 falls back to its registered-bot-only behavior. Do NOT bail "subagent output unparseable" on a missing RESULT_CODEX_ACK — additive, not version-pinned.)
RESULT_BOT_LEDGER: <login=n_act/n_total:disp,...>     (always present; entries shape: `<login>=<n_actionable>/<n_total>:<disposition>`; early-bail paths emit the all-`0/0:none` default; gates Invariant 3 — see Dispatcher Loop. Disposition prose MUST NOT contain commas; entries are split on `,` and a comma inside a disposition would corrupt the parse. Disposition MAY carry `+`-joined `scope-skipped:<reason>:<count>` segments — Invariant 4 sums those counts across all bots/rounds against the ≤5 cumulative cap)
RESULT_ISSUES_SPAWNED: <issue,issue,... or "none">    (always present in the new contract; comma-separated GitHub issue numbers spawned this round via the out-of-scope-acknowledged workflow; gates Invariant 4 — cumulative count across rounds caps at 3. Backward compatibility: missing tag entirely → treat as "none" / zero contribution. Do NOT bail "subagent output unparseable" on a missing RESULT_ISSUES_SPAWNED — the protocol is additive, not version-pinned.)
RESULT_BAIL_REASON: <one-line free-form prose>        (present only when status=bail; for human consumption — NEVER substring-matched for control flow)
RESULT_BAIL_CATEGORY: judgment | env | budget | policy  (present only when status=bail; `budget` and `policy` are dispatcher-only — emitted when the loop exhausts or when an external org-policy gate blocks merge that pr-grind cannot resolve via fix-rounds or wait-rounds, e.g. required-approver gap)
```

### Dispatcher commit-block contract (`scripts/dispatcher-commit-block.sh`)

The required inputs are the ones the wrapper above sets. The success envelopes, key by key, are in `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/commit-block-contract.md`.

Inputs (env vars, optional; default 0/empty):
- `NO_WORKTREE` - `1` enables the pre-dispatch baseline check for no-worktree mode (worker runs in the repo root and shares the parent index).
- `PRE_DISPATCH_BASELINE` - JSON array of paths staged before worker dispatch; required when `NO_WORKTREE=1`.
- `BUSDRIVER_ALLOW_NO_COMMITLINT` - `1` allows a missing local commitlint binary.

Outputs (stdout, exactly one JSON object on the last line):
- Bail: `{"bail_category":"judgment|env|budget|policy","bail_reason":"<string>"}`

Exit code:
- `0` on success envelope.
- `1` on bail envelope.
- `2` on internal-error precondition failures.

### Push bail recovery (manual only)

After a fix-round bail the fix commit stays on the local branch, and the next grind's Step 0 stops on the SHA mismatch. Automation never retries, resets or forces. The only recovery is the procedure in `references/push-bail-recovery.md` (this skill's directory), which the operator runs by hand from the relayed `ENVELOPE_FILE=` and `RECOVERY_*` lines. On such a bail, give the operator that file's absolute path together with those lines. Read it only to help with a recovery, and never improvise a push, reset or rebase.

## Completion (post-loop, dispatcher only)

<CRITICAL>
STOP. The entire Completion path — the done-criteria gate, `FRESH_ACKS`, the
Branch-Currency, Approver-Gap Detection, the
`pr-grind-clean.local` marker write, and both merge blocks — lives in
`references/completion.md` (this skill's directory). It is NOT summarized here.

**Read `references/completion.md` in full before taking ANY merge-path action.**
Do not improvise the marker format, the merge flags, or the marker/merge call
split from memory — `--match-head-commit`, the marker's second field
(`<PR_NUMBER> <REVIEWED_HEAD>`, #505/ADR 0030), and the TOCTOU requirement that the
marker write and `gh pr merge` be SEPARATE Bash tool calls are all defined only
in that file.

Reaching this point without reading it is a bug, not a shortcut.
</CRITICAL>

Enter here when the loop returns `RESULT_STATUS=clean` and Invariants 1–4 pass.
On BAIL, go to BAIL — not here.

## Arguments

| Argument | Description | Default |
|----------|-------------|---------|
| `<PR>` | PR number or URL | Auto-detect from current branch |
| `--max-fix N` | Maximum **fix-rounds** (dispatcher pushed a commit; `RESULT_COMMIT_SHA != "none"`) before bail. Reflects engineering iteration budget. | 5 |
| `--max-wait N` | Maximum **wait-rounds** (worker did not push; `RESULT_COMMIT_SHA == "none"` — polling for slow bots to ack HEAD) before bail. Reflects bot-latency tolerance. | 8 |
| `--max N` | **Deprecated alias** that sets both `--max-fix` and `--max-wait` to N. Emits a `⚠️  --max is deprecated; use --max-fix and --max-wait` warning. Cannot be combined with `--max-fix` or `--max-wait` — combining bails with `conflicting flags`. | unset |
| `--no-worktree` | Skip worktree creation, work in current directory. Same behavior auto-engages without the flag if the branch is already checked out **in this repo**; if another worktree holds it, Step 0 BAILs instead of falling back (#421) — see Step 0 fallback. | Off (creates worktree) |
| `--no-merge` | Skip merge after grinding clean — just declare "Ready for merge". Reached only when Shipping routing returns `merge`; a Shipping-routed PR stops at Ready for Shipping with no marker regardless (ADR 0054); there `--no-merge` only stops pr-grind from posting the Shipping kick (ADR 0055) | Off (merges by default) |
| `--admin-on-approver-gap` | Opt-in auto-escalation when the approver gap is the sole remaining merge-gate blocker. Eligibility (ALL must hold): CI green, bots ack HEAD, all threads resolved, no failing required checks; author has `admin` or `maintain` repo permission; `.github/workflows/bypass-audit.yml` exists in the repo. **Fail-CLOSED when no audit workflow exists** — the flag is ignored without a trail and the dispatcher surfaces the operator-decision message instead. Off by default. **Per-repo opt-in:** `.claude/pr-grind-auto-admin-solo.local` in the MAIN repo makes the flag implicit when the operator is the only human who could approve. Only the operator creates it, in their own terminal. Its conditions are in `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/solo-admin-opt-in.md`; read it when that file exists or the user asks about it. | Off (surfaces decision message) |

## User-Created Skip File

When the user wants to bypass the pre-merge gate (e.g., pr-grind stuck in a loop, or PR ready-enough and the user accepts the risk), they create `.claude/skip-pr-grind.local` manually in their terminal.

**Pre-merge specifics (different from other busdriver gates):**

- Skip file: `.claude/skip-pr-grind.local`
- Trigger: `gh pr merge`
- Valid from 30s to under 3600s after the user's `touch`. NEVER create or verify it yourself.

**Read `${CLAUDE_PLUGIN_ROOT}/skills/pr-grind/references/skip-pr-grind.md` before you ask the user for this file and before you retry a merge with it.** It says what spends the file, what keeps it, and why the merge must name the PR number.

**Full protocol** — verbatim message template (with `<GATE>` substitution), `Monitor`-based 35s wait pattern, and hard rules — lives canonically in `${CLAUDE_PLUGIN_ROOT}/skills/blueprint-review/references/skip-file-protocol.md`. The protocol is identical across all busdriver gates; only the pre-merge specifics in the bullets above differ.

## Integration

- **Gate:** Litmus runs inside the dispatcher-owned commit block before each fix commit; pre-merge gate fires on `gh pr merge` (skip: `.claude/skip-pr-grind.local`)
- **Subagent:** `pr-grinder` (opus) — receives one-round dispatch, returns RESULT_* tags. See `agents/pr-grinder.md`.
