# Litmus: count PR-mode attempts across fix commits (#1259)

Status: proposed · Issue: #1259 (Linear CHR-52) · Date: 2026-12-07

## Context

The litmus iteration ceiling (`max_iterations`, default 10) is enforced per lineage in `run-review-loop.sh`, using the ledger op `fold`: the attempts recorded for the lineage, against the lowest ceiling among the lineage's birth records.

A PR-mode FAIL is fixed in a new commit, so the lineage never reaches the ceiling:

1. The commit-mode init retires the PR cycle into a commit cycle of the same lineage.
2. The commit-mode PASS closes that lineage.
3. The next `LITMUS_MODE=pr` init opens a new lineage with nothing charged.

`init-review-loop.sh --force` opens a new lineage too, so it resets the count the same way.

Evidence:
- #1259: on one branch, 19 lineages under one `lineage_key` held about 18 PR-mode FAILs in total, with at most 3 in any one lineage.
- PR #1286: 11 PR-mode FAILs across fix commits and `--force` re-inits. The cap never fired, and neither did the `max_iterations` escalation.

Commit-mode lineages resetting per commit is correct: each commit is a different diff. The PR diff is one diff that grows.

## Decision

Count PR-mode attempts per branch, not per lineage. This is a read-side count over the existing ledger: no new record type and no new fields.

### The `pr_spent <lineage_key> <cycle>` op (`iteration-history.sh`)

- **Arguments.** `<cycle>` is the current cycle. A missing or empty argument exits non-zero.
- **PR-mode birth.** An `open` with `review_mode: pr`, or a `retire` with `target_mode: pr`, whose `lineage_key` equals the argument.
- **Reset watermark.** The newest `pass` with `review_basis` `pr_dual` or `pr_fast` on a cycle born under the key (ledger order). With no such pass, the watermark is the start of the ledger.
- **Ceiling set.** The PR-mode births after the watermark. The current cycle is always among them, since `init` appended its birth before the run.
  - `ceiling` is the lowest `max_iterations` in the set, so a later `init 50` cannot raise it (the same rule `fold` uses).
  - One rule: a PR birth after the watermark contributes its `max_iterations` if and only if it has at least one attempt or it is `<cycle>`. On a branch's first PR run, or the first run after a reset, the set holds the current cycle alone.
- **Count.** `attempts` is the number of `attempt` records, after the watermark, whose cycle is one of those births.
  - Attempts later settled by `abandon` still count, `interrupted` and `no_lead_reviewer` alike, for parity with `fold`. Otherwise killing a run, or making the lead reviewer unavailable, would dodge the cap.
- **Birth to cycle.** An `open` births its `cycle_id`; a `retire` births its `successor_cycle_id`.
- **Why not every birth, as `fold` does:** an abandoned `init 1` would pin the branch to 1 for good.
- **Output.** `<attempts> <ceiling>`. With zero attempts it prints `0 <ceiling>`. An empty ceiling set (no PR birth under the key) exits 5, as `fold` does.
- **Failure.** A ledger it cannot read exits non-zero, like every other op. Callers refuse.
- **Helpers.** `key_of` and a cycle-mode helper (open → `review_mode`, retire → `target_mode`) move above the op dispatch, and `pr_spent`, `cycle_mode` and the multi-op branch share them.

### Enforcement (`run-review-loop.sh`)

**Mode.** The checks use the mode the loop will use: the state file's `review_mode` when present, else `LITMUS_MODE`. A resume that omits `LITMUS_MODE=pr` (the resume command init prints) is still checked as PR.

**Where.** All five checks are read-only and sit before `clear_terminal_status`, so before every setup step that writes `terminal_status` (`validate_git_repo`, CLI resolution, the PR lead check, the empty-diff check, the iteration fields). Checks 1 to 4 run whenever PR-mode state exists; check 5 runs only on an active state (an inactive one takes the existing exits). Every refusal except the branch-cap refusal itself prints to stderr, exits 1 and writes nothing: no `terminal_status`, no ledger record, no event. A state left by another branch therefore stays byte-identical, and back on its own branch it can still retire. Running before the existing `ITERATION > MAX_ITER` guard, the branch cap takes precedence over the lineage guard for PR cycles. Nothing is dispatched or charged before all five pass.

**Re-run of a capped state.** A state whose `terminal_status` is `pr_branch_cap`, that is inactive, and whose cycle was born under the current key reprints the branch-budget message and exits 1, before any setup step can overwrite that status. There is no new event and no reactivation. Otherwise the inactive state would take the "completed or stopped" exit 0, which SKILL.md tells agents to read as PASS. A capped state left by another branch is refused by check 3 instead, so the operator is not pointed at a skip file this branch does not need.

1. **The key must be provable.** `lineage_key` must succeed. Otherwise the run refuses, with recovery text for each cause:
   - detached HEAD → check out the PR branch, then re-run. Checks 1 to 4 write nothing, and state and ledger live under the repository top, not on the branch, so a plain re-run on the cycle's branch is admitted. `--force` would append a replacing open that supersedes an in-progress review or an owed lead PASS. It is the remedy only for a cycle that is itself keyless (born before the upgrade) or has no identity, and check 2 and check 3 name it in those cases;
   - unborn branch → commit first;
   - shallow clone → `git fetch --unshallow`, then re-run.

   A shallow clone on a named branch can open a PR today, so this is a new refusal. It is deliberate: counting keyless would make `git fetch --depth` a bypass.
2. **The state must carry identity.** PR-mode state with no `cycle_id` refuses with a re-init instruction. Legacy commit-mode state behaves as it does today.
3. **The cycle must be this branch's and live.** This is the read-only half of `ledger_admit`: the cycle is known, not retired, not superseded and not closed, and its birth key equals the current key. On a mismatch the run refuses. A PR state file left behind by another branch therefore never spends this branch's budget.
4. **Modes must agree.** `ledger_query cycle_mode <cycle>` must be `pr`. A state whose mode disagrees with its birth record refuses before any charge.
5. **The branch budget must remain.** `MAX_ITER` is read from the state here; a missing or non-numeric value refuses.
   - **`pr_spent` fails** (non-zero exit or malformed output): refuse, nothing written.
   - **Attempts below `min(ceiling, MAX_ITER)`:** continue as today, owed or not.
   - **At the cap**, the run reads `ledger_query owed_completion <key>`. A failed read refuses, never "not owed": treating it as not owed would deactivate an owed cycle, and the next init would supersede it.
   - **At the cap, and the current cycle is owed a PR completion** (the read names it: a lead PASS is recorded and the marker is not yet written): refuse with exit 1 and write nothing. The state stays exactly as it was, so the owed cycle keeps every route it has today, and no new state shape reaches `dispatcher-commit-block.sh` or a later run. The message says to finish it with `--run-backstop` / `--write-pr-marker` while the lead artifact exists and HEAD is still the owed head; those record `pr_dual`, which resets the count. Today `--write-pr-marker` leaves the state active after closing its cycle, so the next init stops at its active-loop guard and needs `--force`. It now sets `active: false` when the cycle it completed is the one the state names; the next PR init then opens normally, with the reset budget. A state naming any other cycle is left alone. When the artifact is missing, or HEAD has moved, those refuse, and the route is the operator's skip file.
   - **At the cap otherwise: a branch-cap refusal**, the one refusal that writes.
   - It writes `terminal_status: pr_branch_cap` (a new value), then `active: false`, in that order. `pr_branch_cap` therefore only ever appears on an inactive state. A distinct status lets callers tell a branch cap from a lineage cap. Unlike the lineage check, the state is left inactive on purpose. The count comes from the ledger, so a fresh lineage cannot reset it, and an inactive state lets the next commit-mode init proceed as usual.
   - It appends one JSON line to `bypass-log.jsonl` in the run's sanitized `STATE_DIR` (the directory the PR gate reads): `{"ts", "event": "litmus-pr-branch-cap", "lineage_key", "attempts", "ceiling"}`, where `ceiling` is the effective `min(ceiling, MAX_ITER)`. The append is best-effort telemetry, like the existing bypass-log writers: a failure warns and does not change the refusal. It is encoded with `python3 -I` `json.dumps`, since a branch name may contain `"`.
   - It prints a message naming the branch budget and the skip path `<repo>/<STATE_DIR>/skip-litmus.local` (built from the same `STATE_DIR`), then exits 1.
   - It does **not** route to `codex:rescue`. That is a change from SKILL.md, whose table says `max_iterations` → rescue "Yes — once": the `pr_branch_cap` row says "No". Rescue ends in a confirming re-run, and a re-run is exactly what the spent branch budget forbids.
   - **What stays capped.** The binding limit is the lowest ceiling among charged births, so `attempts >= that` is permanent: apart from an owed completion finishing, no new `pr_dual` or `pr_fast` pass can be recorded on the branch, and the count cannot move. A cap set only by the current cycle's own lower, still-uncharged request (`init 3` after 3 charged attempts under ceiling 10) is that request's limit and nothing more. The next `init 10` drops the uncharged birth and sees 3 of 10, the same budget it had before. No charged attempt is forgiven. Past a permanent cap, each `gh pr create` needs the operator's skip file. Deleting the ledger also resets it, as it resets every lineage ceiling today (see residuals). The busdriver CLAUDE.md forbids deleting `.local` state to get past a gate, but no gate enforces that for the ledger, and this design adds none.
   - **The capped status survives the sub-commands.** `write_terminal_status` leaves an inactive state's `pr_branch_cap` in place: it reports what it would have written and changes nothing. Otherwise a `--write-pr-marker` or `--run-backstop` that fails with `setup_error` on a capped state would replace it, and the next plain run would take the generic inactive exit 0. A new init rewrites the whole state file and is not affected.
   - **Order with the excluded-only auto-pass.** Check 5 runs before the PR excluded-only auto-pass, so an all-excluded diff at the cap gets `pr_branch_cap`, not `PASS-EXCLUDED`. Intended: it fails closed, and the skip file covers it.

The existing `fold` check stays as it is, after these.

Check 3 repeats the read-only half of `ledger_admit` through the existing `ledger_query` ops, because `ledger_admit` appends an `abandon` for an unsettled attempt and its caller writes `setup_error`; neither may happen before the branch is proved. That is a few extra ledger parses per PR run.

### `init-review-loop.sh`

- **PR open.** A PR-mode `open` refuses before it is appended when `_LK` is empty.
- **Retire to PR.** Immediately before the retire is appended (the retire path computes its own key `_T_LK`; `_LK` is not yet set there):
  - it refuses when `_T_LK` is empty;
  - it refuses when the retired cycle's `birth_key` is not `_T_LK`. Today a settled commit FAIL left by branch A is retired by a PR init on branch B into a B-keyed PR cycle carrying A's lineage, iteration and ceiling. The recovery is to check out the cycle's branch and re-run the init there, or `init --force` here to discard it.
- **Adoption.** A pending keyless retire with `target_mode: pr` (journalled before the upgrade) refuses at adoption on both routes into `_t_adopt` (state file present and absent), and, for a PR-mode request only, the already-installed shortcut no longer accepts an empty key on both sides. Commit-mode requests keep today's shortcut, so keyless commit mode is unchanged. The recovery is `init --force` from a branch.
- In each case nothing is changed. That keeps new keyless PR cycles out of the ledger entirely.
- **Inherited ceiling.** A retire's `max_iterations` is already `min(request, fold ceiling of the retired lineage)`. A retire into PR mode is a PR birth, so a low ceiling chosen for the commit lineage it retires also lowers the branch's PR ceiling. That is the "lowest wins" rule, applied as written, and like every charged ceiling it is permanent once one attempt is charged against it: a capped branch cannot record the `pr_dual` or `pr_fast` pass that would move the watermark, so the exit is the skip file. Accepted: the default is 10 in both modes, so it bites only when someone chose a low commit ceiling, and that choice is visible in the ledger.
- **Diagnosis.** One helper in `iteration-history.sh`, `lineage_key_cause`, classifies why a key cannot be proved: not a repository, shallow, unborn or detached. It runs under the same pinned PATH, and every refusal site prints its recovery text. Its detached-HEAD remedy is the same at every site: "check out the PR branch, then re-run", never `--force`, which would discard the FAIL that a plain init on the branch retires or the review a plain run resumes.

### `lineage_key`

The branch half is read with `git symbolic-ref --quiet HEAD` and the `refs/heads/` prefix stripped, not with `--short`. Per git's documented ref shortening (not probed here: the design gate blocks a scratch repository), `--short` returns an unambiguous abbreviation, so a local tag with the branch's name would turn `feature` into `heads/feature`: a new key, and a fresh PR budget, from one `git tag`. Reading the full ref is correct whether or not that holds, and test 23 checks it. For every unambiguous branch name the output is unchanged, so those ledgers keep their keys. A ledger written while a same-named tag existed holds `heads/<name>` keys that the new reader does not match: a one-time reset of that branch's PR count, in a rare configuration. A HEAD that points outside `refs/heads/` yields no key.

### Reset and residuals

- **Reset only on `pr_dual` or `pr_fast`.** A PR-mode `excluded_only` completion does **not** reset the count: otherwise trimming a branch back to excluded files would buy a fresh budget. Commit-mode passes (`dispatched`, `builtin`, `excluded_only`) never reset it; that reset is the bug. The reader accepts `none` and `short_circuit`, but no script writes them.
- **`--force` does not reset it.** It only opens a lineage. Past the cap, the route is the existing operator one: `.claude/skip-litmus.local` for the `gh pr create`.
- **Accepted residuals.** Each of these is visible in git history or on disk, and deleting the ledger already resets everything:
  - **Branch rename**, or merging an unrelated history whose root commit sorts first. Either changes `lineage_key`. Commit-mode lineages have the same property today.
  - **Per-checkout accounting.** The ledger is `$STATE_DIR/litmus-lineage.local.jsonl`, local to a checkout, so a new worktree or clone of the branch starts empty.
  - **A branch name reused after an abandoned PR** inherits the old count. The operator skip file covers it.
- **Retroactive effect.** Ledgers already hold PR attempts. A branch with ceiling-many PR attempts since its last `pr_dual`/`pr_fast` completion is capped at its next PR run after the upgrade. That is the intended behaviour for an unconverging branch.
- **PR base.** #1259 suggests keying on the base too. The ledger does not record a base, and a merge-base key would move on `gh pr update-branch`, which would be a free reset. Dropped.
- **A pass against a nearer `LITMUS_PR_BASE`** moves the watermark: a clean review of a smaller diff resets the count. Accepted residual: it takes a real passing PR review, it is visible in the review log, and recording the base ref on pass records is a schema change for a rare case.
- **A PR lineage that exhausts its own ceiling** still strands the commit-mode fix, as it does today. The PR-to-commit carry is out of scope.

## Alternatives rejected

- **The new `open` inherits the previous PR cycle's debit** (#1259's second direction). That needs a new field on `open`, crash-journal semantics for it and schema validation, and `--force` would have to carry it too. The read-side count gets the same result without them.
- **A separate per-branch PR budget file.** A second source of truth beside the ledger, with its own locking.
- **Count per lineage but forbid `--force` in PR mode.** That still leaves the plain fix-commit path, which is the one #1259 measured.

## Changes

- `skills/litmus/scripts/lib/iteration-history.sh`:
  - the `pr_spent` op and the hoisted helpers;
  - `lineage_key_cause`;
  - `lineage_key` reading the full ref;
  - the "Counting rule" comment.
- `skills/litmus/scripts/run-review-loop.sh`:
  - the mode read and checks 1 to 5, before `clear_terminal_status`;
  - `pr_branch_cap` added to `write_terminal_status`'s accepted values, and kept in place on an inactive state;
  - `--write-pr-marker` deactivating the state whose own cycle it completed;
  - the branch-cap refusal, its bypass-log event, and the capped re-run exit.
- `skills/litmus/scripts/init-review-loop.sh`: the keyless PR `open`, `retire` and adoption refusals, and the cross-branch retire-to-PR refusal.
- `scripts/dispatcher-commit-block.sh`:
  - the finished-state allowlist gains `pr_branch_cap`;
  - the bail classification gains its own arm: `judgment`, naming the spent branch budget and the operator skip file, instead of falling to "unrecognized".
- `docs/observability.md`: the `litmus-pr-branch-cap` event and its fields.
- `skills/litmus/SKILL.md`:
  - the ceiling description: PR-mode attempts accumulate per branch until a PR review passes;
  - the `--force` passages: PR budget survives `--force`;
  - every silent-retry instruction excepts `pr_branch_cap`, so an agent stops instead of re-running a capped branch: the mandatory-steps list ("If FAIL: fix issues silently, re-run"), the auto-continue loop ("FAIL (exit 1) → silently fix", "Repeat until PASS or max iterations"), and both "Only talk to user when" lists;
  - the status table and the stall/max_iterations protocol: `pr_branch_cap` goes to the operator, not `codex:rescue`.
- `skills/litmus/references/pr-review-mode.md`:
  - the branch-budget wording;
  - the sentence claiming `--auto-pr-review` force-inits is corrected: it runs a plain init (#847), and the budget survives both;
  - "If Codex FAILs → fix and re-run" excepts `pr_branch_cap`.
- `skills/litmus/scripts/run-review-loop.sh`'s comment that says `--auto-pr-review` force-inits gets the same correction.
- `tests/test-litmus-mode-transition.sh`: sections that need a keyless PR cycle (detached HEAD) get it from a `keyless_pr_init` helper. It runs a commit-mode init and relabels that open record and the state as PR, which is what a pre-upgrade PR init wrote.
- `tests/test-litmus-pr-ceiling-1259.sh` (new). It uses the `test-litmus-mode-transition.sh` harness, including its codex-mocked PR sections.

## Tests (B = fails before the fix)

1. A PR FAIL, then a commit PASS, then a PR init, run up to the ceiling: branch-cap refusal (`pr_branch_cap`), no reviewer call, state inactive, one bypass-log event that parses as JSON and names its fields (B).
2. The same with `--force` re-inits (B).
3. A fresh branch with ceiling 1 dispatches once, then refuses with `pr_branch_cap` (not the lineage guard), and the state is inactive.
4. A `pr_dual` pass resets the count, and the first run after the reset uses the post-reset ceiling.
5. A `pr_fast` pass through `--auto-pr-review` resets the count.
6. Neither a PR-mode `excluded_only` pass nor a commit-mode pass resets it.
7. Another branch's PR attempts are not counted.
8. After a branch-cap refusal, a commit-mode init and run proceed and dispatch.
9. An earlier, lower ceiling wins over a later `init 50`.
10. A retire-born PR cycle (`target_mode: pr`) is counted.
11. An interrupted final attempt and a `no_lead_reviewer` abandon are both counted, with the exact spend and the reviewer call count asserted.
12. `--auto-pr-review` at the cap refuses.
13. Keyless:
    - a detached PR init refuses;
    - a detached PR run with an all-excluded diff refuses with exit 1 and writes no `PASS-EXCLUDED` marker;
    - a shallow clone on a named branch refuses and names `git fetch --unshallow`;
    - keyless commit mode is unchanged.
14. Identity-less PR state refuses; a state whose mode disagrees with its `cycle_mode` refuses with no charge.
15. A corrupt ledger and an empty key argument both refuse (fail closed).
16. A retained, active branch-A PR FAIL on branch B refuses with exit 1, run both with and without `LITMUS_MODE=pr`. The state stays byte-identical, and there is no event. Back on A, a commit-mode init retires it.
17. With ceiling 1: a lead PASS, then the state removed. A PR init resumes the owed cycle (exit 0, as today). The run refuses with exit 1, with the state and ledger byte-identical. `--write-pr-marker` appends `pr_dual` and deactivates the state, and the next PR init opens a fresh cycle with the reset budget, no `--force`. With budget left, an owed cycle resumes normally.
18. A second run of a capped state exits 1, the state stays inactive, and there is exactly one event. The same holds when a setup step would fail (no reviewer CLI on PATH), and after a failing `--write-pr-marker`: the status stays `pr_branch_cap`.
19. A detached, settled commit FAIL retiring into PR mode leaves the ledger, the state and the history unchanged.
20. A settled commit FAIL from branch A, with a PR init on branch B: refused, nothing changed. Back on A, the PR init retires it.
21. A non-default `STATE_DIR` and a branch name containing `"`: the event lands in that directory and parses.
22. An abandoned `init 1` birth with no attempts does not pin a later cycle's ceiling, and an uncharged `init 3` capped after 3 charged attempts under ceiling 10 lifts on `init 10` to 3 of 10.
23. A local tag named like the branch does not change `lineage_key`, so the count carries.
24. `dispatcher-commit-block.sh`'s exit-1 arm classifies `pr_branch_cap` with its own message, not "unrecognized", and an inactive capped state lets its next commit round init and run.

## Revisit trigger

Revisit when distinct `lineage_key` values among the `litmus-pr-branch-cap` events grow close to the number of `skip-litmus` consumptions in the same period: the skip events carry no key, so this is a rate comparison, not a join. Count distinct keys, not events, because each capped init and run repeats the event. Also revisit if the ledger starts recording a PR base.

<!-- design-review-coverage: DEGRADED 2/3 reviewer_1=runtime-failed -->
