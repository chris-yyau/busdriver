<!-- Moved verbatim from SKILL.md (#1316). A normal grind does not need this file. -->

# Why the pr-grind page says what it says

Reasons, history and accepted limits behind the rules in `skills/pr-grind/SKILL.md`. Read the matching section before you change a rule there or a script it calls. "Above" and "below" mean the place in that page the text came from. Where the two disagree, the page wins.

## Required checks

Non-reporting is the normal state of a `CONFLICTING` PR (GitHub stops firing `pull_request` workflows), and counting only the checks that did report let one still-posting app check certify a PR whose CI had never run. Consequence to know about: a required check that is legitimately never posted (a `paths`-filtered workflow with no dummy job) now blocks pr-grind rather than being ignored — which is what branch protection does anyway.

## External policy gates

Required `required_approving_review_count` is the canonical axis: the rules API can demand `N >= 1` human APPROVED reviews on the PR before merge, and a solo author cannot self-approve their own PR.

The fix-rounds budget (`--max-fix`) and wait-rounds budget (`--max-wait`) are both irrelevant — there is nothing to fix and nothing to wait for; the gap is structural.

## Authority: why the waits are bounded

The infra-error downgrade in `scripts/ack-ledger.sh` (`ever_approved=0` defense) handles the specific case of a frozen review that the bot can't self-recover from; `--max-wait` is the broader safety net for slow-bot scenarios outside that pattern.

**Why:** helmet PR #35 stuck for a full session because a frozen Copilot review couldn't be classified by the pre-v1.30.1 ack ledger (introduced v1.29.1, PR #70). v1.30.1 added the body-text infra-error downgrade with the `ever_approved=0` admin-bypass guard (PR #77, three sub-commits); v1.31 extracted the algorithm into `scripts/ack-ledger.sh` for single-source maintenance + added a fail-CLOSED `|| echo stale` guard at the new call sites (PR #79); v1.33 added the `--max-wait` budget (PR #84). Codifying the principle prevents regression — a future "tighten the gate" PR must not reintroduce unbounded waits, must not silently merge past stale acks, and must not treat reviewer acks as co-equal with required checks.

## Why a worker per round

The split survives the model unification because neither of its reasons was price:

- Flattens conversation context — each round starts with O(1) tokens instead of O(N) accumulation across rounds
- Separates author from reviewer: the dispatcher keeps triage of subagent results, bail handling, merge decisions, and the skip-file protocol out of the worker's context

## The worker does not read SKILL.md

`agents/pr-grinder.md`
is self-contained for Steps 1–6.5 — the 3-phase check verification, the four feedback
sources, the triage table, the ack ledger, and the bail table are all inline there.
This file holds no worker step protocol at all (no Step 1, no Phase 0/1/2 block, no
ack-ledger function). A worker contract that ordered a wholesale Read of this file was
paying ~25k tokens per round for dispatcher control flow it never executes; that order
was removed. Do not restore it — if the worker needs the dispatcher's side of a contract
it emits into, it reads the *named section*.

## Why completion.md is separate

`references/completion.md` is split out because it is ~48% of the document and is consulted
exactly once per grind, at the end; keeping it inline made every fix and wait
round re-read ~23k tokens of merge machinery it never uses.

## Two budgets

Both `--max-fix` and `--max-wait` must be `>= 1` — there is no "zero means unlimited" or "zero disables this class" form; if you want a larger budget, pass a larger number.

The split exists because under the old unified `--max`, every wait-round consumed a fix slot — so a PR with 3 fix iterations + 4 slow-bot polls would exhaust at MAX=5 even though only 3 fixes happened.

The lower bound is 1, not 0. A grind with budget 0 has no useful
semantics: the dispatcher would either bail before doing any work
(if zero meant "no rounds") or run forever (if zero meant "unlimited"),
neither of which a sensible operator wants. Reject at the boundary.

## Shipping routing: what the skip list holds

(docs, root `*.md`, tests; agent-config paths, and files an agent-config file imports with `@path`, are never skipped; a JSON, JSONC, TOML or YAML file in an agent directory or any `.mcp.json` (`.cursor/environment.json` exempt), a `hooks`, `mcpServers`, `lspServers`, `monitors` or `settings` key or unreadable frontmatter in agent Markdown, a `!` command in a skill or command body, or a `!` or backtick in a skill or command path, makes every path agent config (#950))

## Out-of-scope discipline rails

The rails exist precisely so workers can't relabel tedious-but-real findings as out-of-scope to "ship faster," leaving real bugs tracked-but-unaddressed in spawned follow-up issues.

Out-of-scope-acknowledged accumulator. The worker may have dismissed
findings even on rounds it ultimately bails or marks clean; those
dismissals count toward the cumulative cap regardless of round
status. Updating here (before the bail/recovery branch and before
invariant checks) ensures Invariant 4 sees a fresh total.

Missing-tag handling matters for the in-flight upgrade case: a
worker on the old contract never emitted RESULT_ISSUES_SPAWNED,
and the dispatcher must treat that as zero contribution rather
than bailing "subagent output unparseable". The protocol is
ADDITIVE — old workers operate under old semantics for the rest
of their grind (Invariant 4 simply doesn't enforce, bounded by
the worker's per-round cap of ≤3); new workers opt into
Invariant 4 by emitting the new tags. Same reasoning applies to
`scope-skipped:*:*` segments — old workers never produced them,
so the regex match returns 0 contributions, which is correct.
The two contributions ARE related (every spawn is also a skip
under one of the spawn-eligible reasons), but tracked separately
because skips and spawns have different caps (5 vs 3) and the
worker decides per-finding whether to spawn. The dispatcher does
not infer one from the other.

## Why CWD is reset in every Bash call

CWD inheritance can break on intervening Edit/Write/Read calls (verified empirically — interleaving non-Bash tool calls between Bash blocks can reset CWD to the session launch directory), subagent dispatches (each starts in whatever CWD the SDK chose, NOT necessarily the worktree), session boundaries (`/save-session` + `/resume-session` does not preserve CWD), and dispatcher↔worker handoffs (the dispatcher-owned commit block runs as its own fresh Bash process). Even when CWD happens to carry over between two back-to-back Bash calls, relying on it is fragile because the next intervening tool call breaks the chain silently. The failure mode is silent state corruption — commits land in the wrong repo, `gh` queries the wrong PR, file-writes land in the wrong location — not a loud error, which is the most expensive class of bug.

See "Resolve flag-to-state translations" in START for the template-substitution convention this SKILL.md uses for boolean flags (`ADMIN_FLAG_PASSED`, `NO_WORKTREE`) — Claude template-substitutes the literal 0/1 into each block before the bash executes.

**The rule (forward-looking):** every NEW bash tool call added to this SKILL.md that calls `git`, `gh`, or touches a worktree-relative path opens with `cd "$WORKTREE_DIR"`. The rule applies at Bash-tool-call boundaries, not to every embedded code-fence within a larger template. Pre-existing bash blocks in this SKILL.md predate this rule and rely on context-level CWD established by their parent dispatcher flow; they are not retroactively required to update.

## START state

Step 0 creates `pr-grind-<PR_NUMBER>` beside this
root (scripts/resolve-pr-worktree.sh), which is why
the cleanup runs `git worktree remove
"../pr-grind-<PR_NUMBER>"` from it.

Concretely:
  - Completion's approver-gap caller block emits
    `ADMIN_FLAG_PASSED=<0|1 from above>` (literal value, NOT
    `${ADMIN_FLAG_PASSED:-0}` which always resolves to 0 in a fresh shell).
  - Step 0's auto-fallback and BAIL/COMPLETION cleanup branches read
    NO_WORKTREE from this state, NOT from `${NO_WORKTREE:-0}` env-fallback.

Same substitution convention as `<PR_NUMBER>` / `<owner>` / `<repo>`
template values used throughout this SKILL.md — Claude substitutes the
literal value at run time before executing the bash.

round_number is pre-incremented at the TOP of each loop
iteration (before dispatch), so the first dispatch receives
ROUND=1, the second ROUND=2, etc. It is the N in
"ROUND=<N>" and "Round N" in PRIOR_ATTEMPTS template strings.

total_scope_skipped accumulates this-round contributions
parsed out of every `scope-skipped:<reason>:<count>`
segment in RESULT_BOT_LEDGER (segments are `+`-joined
within a disposition; outer entry split is `,`).
total_issues_spawned accumulates the comma-count of
RESULT_ISSUES_SPAWNED ("none" → 0). Both gate Invariant 4
(discipline rails — cumulative caps of 5 dismissals and
3 spawned issues per grind). Reset on each invocation,
never persisted across invocations or surfaced in
PRIOR_ATTEMPTS — the worker doesn't need to see them.

PRIOR_CODEX_ACK persists Codex's RESULT_CODEX_ACK across
rounds (parallel to PRIOR_REVIEWER_ACKS), so the max-wait
bail's STALE_AT_BAIL can name Codex when a Codex-only wait
exhausts the budget. Reset per invocation.

## Grind provenance before dispatch

Rail A / ADR 0036. This is what makes #620's proportionality gate fire
across invocations instead of only within one.

It must sit HERE, pre-dispatch. `scripts/dispatcher-commit-block.sh` is
a subprocess invoked AFTER the worker returns and only on fix-rounds,
so a call placed there could never populate a wait-round or the round-1
re-invocation this exists to fix — which is #620's defect repeating.

`BASH_ENV= ENV= command bash` closes two specific cheap vectors that
the helper cannot close from inside itself: an inherited `bash`
FUNCTION (`command` bypasses function lookup) and a startup file
sourced into the helper's own shell before its first line runs.

It is NOT an environment-sanitization boundary, and must not be read
as one. PATH is still whatever the caller had, inherited BASH_FUNC_*
entries still reach the child, and a PATH shim can forge
`GRIND_SHAS=none` / `STATUS=ok` outright.

Do NOT reach for `env -i` here, and do NOT cite ADR 0016: that
wrapper protects auto-firing GATES and explicitly does not transfer
to dispatcher prose, which runs in the operator session's ambient
environment. **ADR 0026 settled this as an accepted residual** for
every credentialed call on this path (issue #475, closed as
documented, deliberately not wrapped) — a plugin cannot sanitize the
session it runs inside, and a dispatcher-wide wrapper would be false
assurance. Rail A inherits that bound rather than reopening it; the
two prefixes above are cheap defense-in-depth within it, nothing more.

The certified set is a
        SNAPSHOT: pr-grind supports concurrent runs, so another
        invocation can advance the shared worktree between this scan
        and the worker's blame, and its new commit would be in neither
        GRIND_SHAS nor this invocation's PRIOR_ATTEMPTS. Binding the
        set to the HEAD it was derived at turns that into a visible
        BAIL instead of a silently inert gate.

Use `--context`, not a bare call: it is what makes "an empty set renders
`none`" executable rather than a rule in the caller's head. `helper |
wc -l` returns 1 on empty output, and a pipeline would mask the
helper's exit 3 as rc 0 — fail-open on the exact property Rail A rests
on.

Re-derived every round, not cached per invocation: one rev-list pair is
cheap, and re-deriving removes any need to reason about whether this
invocation's own pushes are already reflected. They are, by construction.

## The commit-block envelope

Because the two
are same-pass, the dispatcher uses RESULT_ACK_TIERS directly — no
reset, no fail-closed crutch. Invariant 3's bodyless-ack exemption
then fires iff a registered bot acked the CURRENT HEAD via tier D
(check-run) or E (commit-status) with n_total==0 — including on a
fix/wait round where a check-run-only bot's check registers
before slower bots (<bot>=<sha> tier=D exempts; the others stay
stale).

result_codex_ack is ALWAYS recomputed from the same post-push /
refresh fetch pass as the registered bots (fix-rounds and
wait-rounds) or passed through from the worker (clean path). This
closes the fix-round staleness gap: without recomputing here, the
dispatcher's PRIOR_CODEX_ACK would be the worker's pre-commit
value, which predates the push.

Distinct from the commit-block
input fallback in the "Outputs" section of `commit-block-contract.md`, which describes what
the script itself emits when the caller omits the RESULT_CODEX_ACK
env var (a different layer: script output vs. dispatcher state).

## Invariant 1

The invariant
exists to catch a WORKER that emitted `needs_more` with no reason
to wait, and only the worker's values show that.

Legitimate `needs_more` rounds always have either a new commit
SHA (dispatcher pushed a fix) OR at least one `stale` ack — a
registered bot in RESULT_REVIEWER_ACKS, OR Codex via
RESULT_CODEX_ACK=stale (Codex is gated but tracked outside
RESULT_REVIEWER_ACKS, so a Codex-only wait-round — every
registered bot acked HEAD but Codex is still reviewing — is
legitimate and must NOT be misread as no-progress). A round with
none of these is broken — re-dispatching would loop forever on no
progress. (Backward-compat: a worker that omits RESULT_CODEX_ACK
leaves it empty, which is `!= stale`, so the check reduces to its
prior registered-bot-only behavior.)
Note: a bot whose review was downgraded to `none` by the
infra-error path (see scripts/ack-ledger.sh) will not appear as
`stale`. If that downgraded bot was the ONLY reason the worker
considered the round incomplete, the worker should return
`clean` (or `bail`), not `needs_more` with all-`none` acks —
the invariant correctly catches that misuse.

## Invariant 2

Slow-reviewer
race protection — clean cannot ship while a registered bot OR
Codex hasn't acked HEAD. Codex is checked here even though it lives
outside RESULT_REVIEWER_ACKS (its clean signal is a Tier-F reaction,
not a SHA-keyed structured ack — see RESULT_CODEX_ACK in the tag set).
Backward-compat: a worker that omits RESULT_CODEX_ACK leaves it empty
(`!= stale`), reducing this to its prior registered-bot-only behavior.

## Invariant 3

A `0/0` ledger entry for a
HEAD-acked bot means the worker didn't enumerate the bot's
body; merging would risk a Codex-style prose coverage gap
(PR with buried actionable findings the worker silently
skipped).

The
ledger includes `codescene-delta-analysis` (it posts findings
as Source 2 review threads) while the ack registry does not
(codescene has no /reviews entries, so its HEAD-ack signal
doesn't go through scripts/ack-ledger.sh).

The intersection rule keeps Invariant 3 strictly
scoped to the registered ack-bots that the worker can
cross-correlate.

This count check
is what makes "MUST NOT contain commas" enforceable instead
of a soft hope.

(`kody-ai=skipped-unlicensed`, the ADR 0064 waiver, is not SHA-shaped,
so this invariant does not apply to it: Kody reviewed nothing, so
there is nothing to enumerate, and its ledger entry is normally
`kody-ai=0/0:none`.)

The HEAD-ack came from a
bodyless structured signal (D=check-run, E=commit-status)
with no enumerable Source 2/3/4 body — e.g., a
clean-only check-run bot. By ack-ledger's tier order (A→E,
first hit wins), reaching D/E proves the bot has zero
live Source-2 inline threads, so this exemption cannot
mask an inline finding. See agents/pr-grinder.md Step 2.6
"Bodyless check-run/status acks".

A body-bearing tier (A/B/C) with n_total==0 is a genuine
enumeration gap. Tier `none` (or a missing tier map) on a
HEAD-acked bot should NOT happen under same-pass computation
— acks and tiers always come from one ack-ledger pass, so a
HEAD-sha ack is always paired with a D/E (or A/B/C) tier. It
can only arise from a legacy commit-block that emits no
`result_ack_tiers` (dispatcher defaults to all-`none`) or a
degraded post-push fetch (all-`stale` acks + all-`none`
tiers — but then the ack is `stale`, not a HEAD-sha, so this
branch isn't reached). In every one of these cases the
strict pre-ADR-0001 behavior (always bail) is the safe
default.

The
matching ledger shapes are `<bot>=0/0:none` for bots that posted
nothing, OR `<bot>=0/N:no-findings` for bots whose N>=1 artifacts
were Case-1/2 downgraded with zero actionable findings (per
the n_actionable/n_total contract at pr-grinder.md:200). Only
HEAD-acked bots
prove a body exists that should have been enumerated.

## Invariant 4

Accumulated breaches block ship even
when this round's classification is clean, AND surface
operator-visible context when the worker over-dismisses
findings and then bails — a worker that dismisses 5+
findings must still surface to the operator regardless of
whether it ultimately declared clean or bailed.

This
widens the dispatcher emit set from `{budget}` to
`{budget, judgment}` — see agents/pr-grinder.md "Bail Triggers"
category enum doc.

The conditions below
use strict-greater-than so the cap value itself remains a
legal grind state. The natural-language wording ("≤5", "≤3")
in Safety Rails and agents/pr-grinder.md reflects
this inclusive reading; the pseudocode's `>` (not `>=`) is
what makes that wording true. Earlier drafts had `>=` which
BAILed the legal 5th/3rd — fixed in review.

The thresholds are deliberate: 5 dismissals = roughly one per
round at MAX_FIX=5, well above the per-round cap of 3 the
worker self-enforces (so honest workers won't trip it); 3
spawned issues = the point at which "this PR has scope creep
worth deferring" tips into "this PR's scope is wrong, replan."
Tightening the caps without operator data risks bailing
legitimate grinds; loosening them silently allows the
relabel-as-out-of-scope failure mode the rails exist to catch.

## Codex nudge on the clean path

Fire the `none`-case nudge the INSTANT a round converges to clean, decoupled
from the COMPLETION merge machinery. Be precise about the gap this closes:
within a faithful top-to-bottom COMPLETION run the nudge ALREADY precedes the
branch-currency step and the Approver-Gap bail (in references/completion.md,
document order: nudge < branch currency < approver-gap), so ordering-within-COMPLETION is not the
bug. The bug is that COMPLETION can be SKIPPED WHOLESALE: a dispatcher that
front-runs a cheap read-only merge-state probe (`gh pr view --json
mergeStateStatus` + relevant-check-status.sh) to pick the merge path, sees
BEHIND / approver-gap, and surfaces that decision WITHOUT ever entering
COMPLETION — so COMPLETION's nudge never runs and a never-engaged Codex is
silently skipped on exactly the PRs that end in an operator bail. Firing here,
before any merge-path branching, makes the nudge independent of that shortcut;
the bounded grace POLL stays in COMPLETION (it only matters right before merge).
Safe against the COMPLETION re-nudge: codex-retrigger.sh's per-(PR,HEAD) attempt
markers plus its cooldown bound the POST, so the two call sites cannot compound —
at most PR_GRIND_CODEX_RETRIGGER_MAX (default 3) `@codex review` posts per HEAD,
spaced by PR_GRIND_CODEX_RETRIGGER_COOLDOWN (default 180s). Pre-#673 this was a
hard one-shot; that made a single dropped nudge terminal for the PR (see ADR 0005).
COST (stated honestly, per the #467 review): on a clean `none` round this block runs
the wrapper's detection (`gh repo view` + the Codex-active GraphQL probe) ONCE, and
COMPLETION later re-derives active-ness independently — so a Codex-active / force-on
repo pays ONE extra codex-active probe per clean-none merge vs. pre-#467. This is a
deliberate, bounded tradeoff: the attempt markers + cooldown bound the POST (at most
PR_GRIND_CODEX_RETRIGGER_MAX per HEAD, never unbounded), but NOT the detection, because
COMPLETION needs genuine active-ness for its
"engaged on recent PRs" warning + full-grace wait and a nudge-marker cannot supply
that (it conflates force-on/kill-switched with historical activity). A detection-result
breadcrumb WOULD remove the extra probe but is not worth another per-HEAD state
artifact + arg plumbing on an already network-heavy merge path (codex-rescue concurred).
The kill-switch gate below zeros BOTH probes for a Codex-less repo that sets
PR_GRIND_CODEX_RETRIGGER=0 (Codex integration off) — the same switch gates COMPLETION's
detection. Force-on repos under the kill switch are still covered by COMPLETION's
force-on path when it is reached.
Guard uses the worker-emitted RESULT_CODEX_ACK: on the clean path Invariant 2
already proved it is not `stale`, so it is a <short-sha> (Codex engaged — no
nudge) or `none` (never engaged — nudge). Empty (legacy worker) is `!= none`,
so old-contract workers no-op exactly as before.

CONTAIN gh routing FIRST (issue #470 P1 / #416): a committed .claude/settings.json
`env` block is repo-controlled, and GH_HOST / GH_REPO steer OUTBOUND credentialed
`gh` calls — GH_HOST sends them to an arbitrary host, GH_REPO re-points the target
repo.

This routing pin is
deliberately scoped to the nudge, NOT extended dispatcher-wide: the dispatcher runs
in the operator session's ambient env, which a poisoned settings.json compromises
wholesale (PATH/BASH_ENV, every Bash call), so a broad env wrapper would be false
assurance — accepted residual, ADR 0026 (#475).

owner/repo is passed so codex-active-repo.sh can
auto-detect — an empty repo arg is treated as inactive, silently dropping auto-detect
to force-on-only.

## Counting rounds

This is
intentional: bail terminates the loop (no future round to budget for)
and clean ships the PR (same — no future round). Only needs_more
rounds consume budget because only they cause another dispatch.

Classification reads RESULT_COMMIT_SHA, not the alias RESULT_HEAD_SHA —
the dispatcher's tag-resolution step already canonicalized aliases
before this point (see "Resolution order" in `unusable-worker-output.md`).

## Codex re-trigger on a wait-round

The helper is
deduped by attempt markers + cooldown (at most PR_GRIND_CODEX_RETRIGGER_MAX
posts per (PR,HEAD)) so this is safe even though the
worker's Step 6.5 mirrors the same call.

`|| true` keeps a
failed post from ever staling the gate. Distinct from the COMPLETION
first-engagement grace, which only RE-POLLS a `none` Codex (never a `stale`).

If the marker is still hot and further rounds remain,
SLEEP out the cooldown in the dispatcher loop so the next wait-round can
spend attempt 2..N.

The post call also returns without posting while Codex's
summary shows a review still running on HEAD, and the await then paces that
review instead of letting wait-rounds run back to back (#830). A killed await leaves attempts
2..N unreachable — the #679 defect. Same class as COMPLETION's 480s Codex
grace block: the long wait lives in a dispatcher-owned Bash call with an
explicit raised timeout, never in the worker.

## Update state

PRIOR_COMMIT_SHA is the last FIX-ROUND's reported SHA and is RETAINED
on wait-rounds: RESULT_COMMIT_SHA is "none" there, and overwriting
would reset the #668 double-count guard — a later clean round sitting
on the same Grind-PR commit would pass PRIOR_COMMIT_SHA=none and
count the already-counted fix again.

Backward-compat: if result_codex_ack absent from envelope (legacy commit-block), retain worker RESULT_CODEX_ACK unchanged — do NOT default to "none" (that would lose a stale signal from the worker).

Without it the worker has only
free-form `fixes=` prose plus PRIOR_COMMIT_SHA (the LATEST push), so it
cannot map a finding back to the round that wrote the line — the Step 3
proportionality gate's authorship discriminator then falls through to
its uncertainty branch every time and can never fire (Codex + CodeRabbit,
PR #620).

Dropping it makes that bail unreachable and the loop
will grind to MAX rounds instead of stopping early on a flaky
check.

acks= is preserved for diagnostics / human review of the loop
transcript; the worker does NOT bail on stale-ack streaks (every
commit-round emits all-stale by design, so a streak is the
healthy case). Genuinely stuck bots fall out via MAX_WAIT.
The fix=/wait= prefix in the round summary lets the worker (which
gets PRIOR_ATTEMPTS in its context block) see budget pressure
without needing the dispatcher to pass MAX_FIX/MAX_WAIT separately.
scope-skipped= and spawned= record this-round contributions to
Invariant 4's cumulative counters — visibility for the operator
reading PRIOR_ATTEMPTS at bail time. Per-thread permalinks and
spawn-issue numbers live in the spawned issues themselves
(filter via `gh issue list --label scope-deferred`); duplicating
them in PRIOR_ATTEMPTS would balloon the worker's context block
for marginal clarity.

## Loop exhaustion

If both counters happen to overflow on the same round (impossible by
construction — only one increments per round — but defensive), prefer
the fix-round message since fix-rounds represent active engineering
progress that the operator likely cares about more.
NOTE on persistence: STALE_AT_BAIL is derived from PRIOR_REVIEWER_ACKS and
PRIOR_CODEX_ACK, NOT from Step 6.5's transient $STALE_BOTS bash variable —
that variable lives only inside the bash invocation that runs the ledger
snippet and does not survive into the dispatcher's bail handler. Both
PRIOR_REVIEWER_ACKS and PRIOR_CODEX_ACK ARE persisted across rounds (updated
in the Update state block above on every needs_more round), so parsing their
`stale` entries at bail time gives a reliable answer.

## Completion

(defense in depth — invariant check 2 already gated this, but the
bot may have re-posted between subagent return and merge time).

⚠ The marker MUST stay exactly
TWO whitespace-separated fields — `<PR_NUMBER> <REVIEWED_HEAD>` (#505). `pre-merge-gate.sh`
reads field 1 as the PR (any non-digit ⇒ corrupt: marker deleted, merge blocked) and
field 2 as the 40-hex commit the grind actually validated, which it compares against
the PR's live `headRefOid` (mismatch or missing ⇒ blocked). Adding a third field is
harmless to the parser but the SHA must never move off field 2.

It is split
out solely to keep ~23k tokens of merge-path detail out of every fix/wait round
— it is not optional, and nothing above replaces it.

## Envelope wrapper

The wrapper
persists the dispatcher's raw stdout byte for byte to a fresh 0600 file in the git
common directory (shared by every worktree, so it survives the ephemeral worktree's
removal on bail), relays those bytes to stdout unchanged — "parse the last stdout
line" above is unaffected — and prints the recovery coordinates on **stderr**, so
they can never become the last stdout line.

The dispatcher pins
`full_ref` from HEAD, so the wrapper first requires HEAD to still be that branch —
a worker that switched branches mid-round bails `env` before anything is committed
or pushed. The quoted heredoc keeps the name out of shell parsing; an unsubstituted
placeholder never matches, so it bails too.

- `PR_NUMBER` is checked with `[ ]` tests, not `printf | grep` (#935): a pipe inside the `if`
  makes the pre-implementation gate treat every later command as a possible pipe
  receiver, which is correct fail-closed behaviour under `lastpipe`, and it blocked
  the whole wrapper. Keep this check pipe-free. The branch-check bail writes its
  envelope and its stdout copy as two writes, not `| tee`, for the same reason (#889);
  stdout still gets the bail if the file write fails.
- No `case` statement anywhere in the wrapper (#1075). The worker's `RESULT_FIXES` and
  the PR branch are free text pasted into this block. The word `hash` in either makes
  the gate treat the block as possibly re-pointed, after which it cannot resolve a
  `case /*)` arm and refuses the whole wrapper. Prefix tests (`${x#/}`) do the same job;
  `tests/test-marker-glob-specificity.sh` section G pins it.

The file is never deleted automatically (one small untracked 0600 file per
dispatch, invisible to `git status`, never pushed, read by no gate); remove it after
recovery.

## Step 0

Step 0 lives in `scripts/pr-grind-step0.sh` (#1078: inline, its `case` patterns made the helper guard refuse it): the withdrawal of this PR's clean marker from an earlier `--no-merge` run, in this checkout and in every other one `git worktree list` names (#1670; the listing needs git 2.36 or newer; it does not name a main checkout made with `--separate-git-dir`, whose own grinds withdraw its marker: whatever this run ends with, only its own clean verdict may authorize a merge), the base-branch guard, the one contained `gh pr view` (github.com only, #890), the fork refusal, the PR home repository (`pr-head-identity.sh`, #890), worktree resolution (`resolve-pr-worktree.sh`, #421), the grind-provenance base floor (ADR 0036) and the solo-admin opt-in snapshot.

**Why a worktree:** pr-grind is a different operational mode from the pipeline. Pre-PR phases optimize for local delivery; post-PR grind optimizes for async iteration. An ephemeral worktree gives pr-grind its own branch ownership without hijacking the main workspace.

**Skip with `--no-worktree`:** Optional explicit opt-in to in-place mode. The auto-fallback below handles the common case (branch already checked out *here*), so passing this flag is rarely required — use it when you want to suppress the info-level fallback message or skip the worktree-add attempt entirely.

**Auto-fallback to in-place mode:** `scripts/resolve-pr-worktree.sh` splits `git worktree add`'s `already used by worktree at` failure three ways (#421):

| Branch is… | Resolver does | Emits |
|---|---|---|
| free | creates `pr-grind-<PR_NUMBER>` beside the repo root | `WORKTREE_DIR=<new worktree>` |
| checked out in **this** repo | falls back in-place | `ℹ️` info line, `pr-grind-mode: no-worktree`, `WORKTREE_DIR=<repo-root>` |
| checked out in **another** worktree | **BAILs**, naming the holder | nothing on stdout; exit 1 |

The third row is the fail-CLOSED fix. Previously *any* `already used by worktree at` fell back to the repo root, so a branch held by another worktree pointed the whole grind at whatever the repo root was on — usually `main` — which read the wrong HEAD for the ack ledger and pushed fix commits straight onto `main`, bypassing the PR. An unusable worktree is the failure case, not the happy path.

Whichever row is taken, the resolver **asserts unconditionally**, before it exits 0, that the resolved directory is on `$PR_BRANCH` **AND** at `$PR_HEAD_SHA`. That assertion, not the split, is the load-bearing guard: it catches this bug class even if a fourth case ever appears.

**Both halves are required — do not document or implement only the name check.** Branch-name equality alone is insufficient: `headRefName` is not globally unique, so a stale or wholly unrelated local branch that merely shares the PR head's name satisfies it. That is routine for fork PRs and for a local branch that never fetched the PR's latest push. The SHA equality is what makes "this is the revision the PR is actually at" true rather than merely plausible.

This state has to be carried by Claude across bash invocations because shell variables don't persist; treat the printed marker as the source of truth and propagate it explicitly.

**Marker-anchor caveat:** whenever `WORKTREE_DIR` (Step 0's resolved dir) is not the Claude session's cwd — e.g. the resolver ran from, or fell back in-place to, a linked worktree while `/pr-grind` was invoked from a different checkout — the pre-merge gate still anchors on the **session cwd**, not on `WORKTREE_DIR`. The COMPLETION marker-write block must therefore run at the ambient session cwd and must NOT `cd "$WORKTREE_DIR"` first, so `git rev-parse --show-toplevel` resolves to the gate's actual anchor (see "Write the pr-grind-clean marker").

## Write-block preflight

**Write-block preflight before every worker dispatch (#625).** A sibling worktree (or this one) can arm a design-review marker or freeze mid-grind; Step 0 does not catch that. Before each `Agent(subagent_type="pr-grinder", …)` call, run the preflight call the page's loop shows:

- **exit 0** — clear, or detector state absent/unreadable/unresolvable (**fail OPEN**). Dispatch.
- **exit 1** — definite write block. Print the script's stdout (blocking doc + `design-clear.sh` release path, or freeze file + `rm .claude/freeze-scope.local`). BAIL `env` without launching the worker. Do not create the operator-only design-review skip file; do not drain a live sibling marker unless abandoned.
- **exit 2** — malformed CLI usage only (missing/empty `-C` or unknown arguments). Treat as **fail OPEN**: dispatch. A missing, non-directory, or unresolvable `-C` target returns **exit 0** and also fails open — never invent a block from a malformed or unusable probe target.
- This check is read-only: it may observe an already-active operator skip lease (mtime + remaining slots) so a definite-block decision stays accurate, but it must not claim/consume a lease slot. The worker's PreToolUse → `env` bail path in `agents/pr-grinder.md` is unchanged.

## Worker tags

Invariant 3 reads it ONLY to exempt a HEAD-acked bot with n_total==0 when its tier is D (check-run) or E (commit-status) — bodyless structured acks, see ADR 0001 — and the login is not `kody-ai` (ADR 0058: a HEAD-acked `kody-ai` entry with n_total==0 always bails; a stale or none ack skips this gate (stale waits; `kody-ai=none` on the clean path is an unrefreshed default and bails, Decision 7)).

A `kody-ai` waived under ADR 0064 (`skipped-unlicensed`) is tier `none`; the token is never a tier letter.

`stale` blocks `clean` AND counts as a legitimate wait-round in the no-progress invariant (Invariant 1 — a Codex-only wait-round must not be misread as no-progress); `<short-sha>` = acked HEAD via ANY of: a 👍 reaction newer than the last push (Tier F, timestamp-keyed — the freshness check is specific to this tier), a clean-verdict issue comment naming HEAD (Tier G, #690, SHA-keyed — no freshness window, the SHA equality IS the proof), or a resolved-and-current-head inline thread (Tier A, resolution-state-keyed). Codex findings (unresolved/outdated threads, COMMENTED /reviews) resolve to `stale`, never a SHA; `none` = not on this PR, non-gating.

n_actionable and n_total are different units — findings (decided per-finding) vs artifacts (review/comment entries examined); a single artifact can contain multiple findings, so n_actionable > n_total (e.g., `<bot>=2/1:fixed both`) is legitimate, not a typo. Invariant 3 only requires n_total >= 1 for HEAD-acked bots; it does NOT enforce n_actionable <= n_total. See `agents/pr-grinder.md` Step 3 worked examples.

Old-contract workers (pre-out-of-scope-flow) never emitted this tag and operate under pre-Invariant-4 semantics for the rest of their grind; new-contract workers always emit it.

## How pr-grind fits the pipeline

- **Pairs with:** `finishing-a-development-branch` (Phase 6 creates the PR and cleans up its worktree, then `/pr-grind` creates its own ephemeral worktree for the feedback loop)
- **Worktree lifecycle:** pr-grind owns its worktree from creation to cleanup — independent of the pipeline's Phase 3 worktree.
