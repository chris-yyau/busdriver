# ADR 0012: Bounded Advisory-Bot Stale-Ack Timeout Downgrade in pr-grind

## Status

**Superseded by [ADR 0077](./0077-withdraw-advisory-stale-ack-release.md) (2026-12-29): the
downgrade, its opt-in and its scripts are removed.** Accepted (2026-07-07). Settled by an ultra-council review this session (5 voices
+ forced UltraOracle expert witness). Extends the `ever_approved=0` infra-error
downgrade in `scripts/ack-ledger.sh` and complements
[ADR 0004](./0004-content-identity-ack-carryforward.md) (content-identity
carry-forward) and [ADR 0005](./0005-codex-auto-retrigger.md) (Codex one-shot
re-trigger). Resolves issue #295.

**Amended (2026-10-19, ADR 0058).** `kody-ai`, the one registered bot, is never
downgraded: it is compulsory, and its "still reviewing" signal is a check-run
this downgrade cannot see. The release now applies only to Codex.

**Superseded in part (2026-07-20, issue #418).** The Context section below lists
`codescene-delta-analysis` among the registered advisory reviewer bots whose
`stale` ack blocks the clean marker. That description is stale:
`scripts/ack-ledger.sh` has no codescene branch, so codescene never reaches
`stale` and there is nothing for this ADR's downgrade path to release. The
mechanism-level decision (bounded, logged, fail-CLOSED timeout downgrade of
genuinely stale advisory acks) is otherwise unchanged. Authoritative current
behavior: `skills/pr-grind/SKILL.md` ("Asymmetry: ledger and ack registry are
not 1:1") — codescene is enumerated in the bot LEDGER for content but is NOT in
the ack REGISTRY, so it is structurally outside the downgrade `CANDIDATES` set.
Its review threads still gate the clean marker via the unresolved-actionable-
thread check (`agents/pr-grinder.md`) — a normal blocker with a clean exit, not
a downgrade candidate.

## Date

2026-07-07

## Context

pr-grind's clean-marker (Invariant 2, `skills/pr-grind/SKILL.md`) refuses to
write the `clean` (merge-ready) marker while ANY registered advisory reviewer bot
(`cubic-dev-ai`, `coderabbitai`, `greptile-apps`, plus Codex tracked separately
— `cursor`/Bugbot and `devin-ai-integration` were dropped from the registry by
ADR 0035; `cursor` was briefly re-added by ADR 0041 and dropped again by ADR 0047;
`codescene-delta-analysis` is ledger-only, enumerated for content but
with no `/reviews` entries so it never appears in this stale-gating set) is
`stale` in the ack ledger. `stale` means the bot's last review targets a
non-HEAD SHA.

The real merge authority is server-side and untouched by this decision: required
GitHub status checks (`.github/required-checks.lock`) + branch protection + the
separate `litmus` deep review (Codex lead + Opus backstop). Advisory acks are a
bounded-wait quality nicety, capped by `--max-wait`; on exhaustion pr-grind bails
to the operator.

**The friction:** Codex and Devin do not reliably re-ack a force-pushed / rebased
HEAD. They leave their last review on the old SHA (often with 0 findings) or post
a `COMMENTED` review without the clean 👍 the ledger keys on. The bot then stays
`stale` indefinitely, blocking the clean marker even though it found nothing and
every real gate is green. The only recourse today is a manual
`touch .claude/skip-pr-grind.local` each time — ~7–15 min wasted per PR for zero
safety benefit. Observed twice on 2026-07-07: PR #291 (Codex `COMMENTED`, never a
clean 👍) and PR #293 (Devin reviewed the pre-rebase SHA with 0 findings, did not
re-review HEAD). Both had 8/8 CI green, litmus PASS, 0 unresolved threads,
`mergeState=CLEAN`.

The council (4/5) and the UltraOracle independently converged on the preferred
direction below. The Skeptic dissented (delete the advisory stale-gate entirely);
its risk — laundering a *genuine* silent bot failure into a false all-clear —
reshaped the trigger precondition (see Consequences).

## Decision

Add a **bounded, logged, precondition-gated auto-downgrade** of an advisory bot's
ack from `stale` → `none` (non-gating), **solo-repo opt-in** (mirrors the existing
`.claude/pr-grind-auto-admin-solo.local` affordance; a repo-controlled config
cannot enable it).

**Trigger — ALL of the following must hold** (fail closed if any is unprovable):

1. `--max-wait` is exhausted (this is a last-resort release, never a fast path).
2. The bot is advisory-only (not a required GitHub check).
3. The bot is `stale` solely because its last review targets a non-HEAD SHA.
4. The bot's own last review on that SHA had **0 unresolved findings** — the
   decisive precondition. This distinguishes "the bot signaled clean and simply
   didn't re-ack" from "the bot went silent / crashed / is rate-limited mid-review"
   (the Skeptic's laundering risk). A bot that never produced a clean signal is
   NOT downgraded.
5. Zero unresolved review threads attributable to the bot on HEAD (reuses the
   existing Source-2 unresolved-thread query, `ack-ledger.sh`).
6. Required status checks are green (per `required-checks.lock`).
7. `litmus` is green on the current HEAD (Codex lead + Opus backstop).
8. No bot-authored live blocking / changes-requested / security / must-fix signal
   on still-relevant diff content.

Downgrade emits `stale → none` (**never** `stale → approved`): the ledger records
"this advisory signal expired cleanly," not "the bot approved HEAD." Anti-laundering
lives in the **audit trail**, not the marker: the `pr-grind-clean.local` marker must
stay exactly `<PR_NUMBER> <HEAD_SHA>` (`pre-merge-gate.sh` reads field 1 as the PR
and treats any non-digit as corrupt; field 2 is the reviewed commit, checked against
the PR's live `headRefOid` — #505), so the released-bot list is recorded in
`bypass-log.jsonl` (one event per bot) and surfaced to the operator in the
completion message — `clean` is never silently equated with "all advisors approved
HEAD."

**Forensic logging:** one JSONL event per downgrade to `.claude/bypass-log.jsonl`,
distinct event `advisory_stale_timeout_downgrade`, carrying at least: `event`,
`repo`, `pr`, `bot`, `head_sha`, `stale_review_sha`, `last_state`,
`unresolved_bot_findings_on_head`, `unresolved_bot_threads`,
`required_checks_state`, `litmus_state`, `wait_rounds`, `policy_version`,
`operator`, `timestamp`.

**Amendment (2026-08-17, issue #682) — `head_sha` is a join key, not forensics.**
Two fields in that event are load-bearing at COMPLETION, not merely recorded:
`timestamp` (the re-engagement reference, already anchored to GitHub's clock by
\#302) and `head_sha`. `advisory-downgrade-revalidate.sh` will not suppress a bot
whose downgrade event it cannot match by `(bot, head_sha)` — so an unmatchable
event is a refused release.

That made the format of `head_sha` a contract, and it was never specified. The
producer documented it as "forensic context for the log" and wrote whatever the
caller passed; the consumer compared it for strict equality against COMPLETION's
`git rev-parse HEAD | cut -c1-8`. A dispatcher passing the full 40-char OID — the
natural reading of SKILL.md's unannotated `HEAD_SHA=<sha>`, since `REVIEWED_HEAD`
and `--match-head-commit` are both full-length on the same path — wrote an event
that could never join. The release then fired correctly and was silently refused
at merge, and because the whole path fails closed the refusal presented as
correct strictness rather than a defect. Hit live on PR #680.

The join now compares the two values over the **shorter of the two lengths, with an
8-char floor**, so either form works and events already written remain matchable;
the log keeps whatever the caller passed. Deliberately not a blanket truncation to
8 chars: comparing over `min(len)` leaves two *full* shas compared over all 40
characters, so tolerating the short form costs nothing when nobody used it, and
only the genuinely mixed-form pair degrades to a prefix. The floor makes an under-8
value join nothing at all rather than assert identity on 3 characters.

That strengthening is worth nothing unless a real caller supplies the full sha, and
COMPLETION derived its `HEAD_SHA` as `git rev-parse HEAD | cut -c1-8` — so every
production comparison would have been capped at 8 chars regardless. COMPLETION now
passes `HEAD_FULL_SHA` to the revalidator and SKILL.md step 4 directs the exhaustion
path to log the full sha too, making full-on-both-sides the normal case and the
40-char exactness real rather than theoretical. The short form remains accepted for
compatibility (that is the defect being fixed), and a short-form side genuinely
cannot distinguish two commits sharing an 8-char prefix — a ~2^32 collision scoped
to one bot in one PR's log, and the pre-existing property of `cut -c1-8`. The
difference is that this is now the fallback path rather than the only path.
The revalidator also names, on stderr, which branch dropped each bot, and
COMPLETION no longer discards that stderr — an empty result had been
indistinguishable from "the bot re-engaged," which is the half of this defect that
made it cost a live diagnosis instead of a glance.

## Alternatives

- **(2) Content-identity / message-only carry-forward extended to `/reviews`-based
  bots (Devin).** Rejected as the primary fix: review states and comments are
  messy and human-visible, so misclassification after a rebase is riskier than for
  check-runs (Codex Critic + Grok). May be added later for bots with stable review
  fingerprints.
- **(3) Per-repo drop of specific advisory bots from the clean-gating set.**
  Rejected as "too blunt" (UltraOracle): it discards the bot's signal wholesale
  rather than releasing only after the bounded, green-gated conditions.
- **(4) Devin re-trigger parity (mirror ADR 0005's Codex re-trigger).** Kept as an
  optional *pre-timeout* optimization, not the main fix — it is vendor-specific
  whack-a-mole and unproven (Devin may expose no re-review API), and Codex already
  has a re-trigger yet still stalled on #291. The bounded downgrade is the backstop
  that always terminates.
- **(Skeptic) Delete the advisory stale-gate entirely.** Rejected: the gate still
  protects the common case — a bot mid-review on HEAD, or one with live findings,
  or the slow-bot race where a fast bot acks seconds before a slower bot posts
  findings. The bounded downgrade preserves the gate for that case and releases
  only after `--max-wait` + green gates + a proven-clean bot signal.

## Consequences

- Eliminates the manual-skip tax on green PRs where an advisory bot merely failed
  to re-ack, without touching required-check or litmus merge authority.
- The precondition "bot's last review had 0 unresolved findings" (not merely "bot
  is stale") is load-bearing: it is what prevents laundering a silent/crashed bot
  into a false all-clear. A rate-limited or crashed bot that produced no clean
  signal stays `stale` and still bails to the operator.
- `clean` remains forensically honest — the downgraded-bot list travels with the
  marker and every downgrade is logged, so a future reader cannot mistake a
  timeout-released `clean` for "all advisors approved HEAD."
- Solo-repo opt-in keeps blast radius minimal; a multi-maintainer repo (where an
  advisory bot may encode team policy) must opt in explicitly.
- New surface to maintain in the pr-grind Completion block + a new ledger/marker
  interaction; covered by gate tests.

## Addendum (2026-07-09): server-time anchor for the revalidation ref (issue #302)

The COMPLETION-time revalidation (`scripts/advisory-downgrade-revalidate.sh`, added
in PR #300) decides "did this bot re-engage after its downgrade?" by comparing the
downgrade event's `timestamp` **lexically** against GitHub activity timestamps
(`created_at`/`submitted_at`/`createdAt`). The event `timestamp` was originally
stamped with the operator's **local** clock — a fail-**open** under clock skew: a
machine clock ahead of GitHub makes a genuine re-engagement carry a GitHub
`created_at` that sorts *before* the ref, so the revalidator reads the bot as
silent and suppresses a live review.

Fix (fix direction 1, "server-time anchor"): the downgrade event is now stamped
with GitHub's own clock via `scripts/github-server-now.sh` (the `Date` response
header of the quota-exempt `/rate_limit` endpoint, converted to ISO-8601 with a
portable awk month-map). `advisory-stale-downgrade.sh` takes this as a required
`SERVER_NOW` input, validated against the same ISO regex the revalidator enforces
on the ref, and **fails CLOSED** (no downgrade) when it is absent or malformed —
it never falls back to the local clock. The revalidator is unchanged: once the
logged ref is on GitHub's clock, its existing comparison is skew-correct.

Scope note: this closes the clock-skew gap in the issue body. The broader
timestamp-diff gap *class* raised in the issue comment (edited comments/reviews,
reaction churn — bots that mutate existing activity without a fresh `created_at`)
is deliberately deferred; the recommended holistic direction is to reuse the
ack-ledger staleness verdict directly rather than patch each timestamp source.

## Addendum (2026-07-10): opting in every repo — keep per-repo consent, no global switch

The opt-in is per-repo (`<repo>/.claude/pr-grind-advisory-downgrade.local`). A solo
operator who wants the affordance on every checkout drops the marker file into each repo's
`.claude/` as a plain, untracked regular file (the resolver rejects a symlinked or tracked
marker). A hardened bulk enroller that does this safely in one shot
(`scripts/enable-advisory-downgrade.py`) **shipped in issue #326** — see "Shipped" below.
Either way there is **no new global consent surface** to injection-harden.

**Why no global env var / global file (load-bearing).** A global switch — a file
(`$HOME/.claude/...`) or an env var (`BUSDRIVER_ADVISORY_DOWNGRADE=1`) — forces the
resolver to answer *"was this placed by the operator, or injected by the PR being
graded?"* A committed marker file is repo-injectable (defensible only via fragile
filesystem path-containment — an adversarial review drove it through ~10 rounds of
pathological path cases). An env var is **also** repo-injectable: Claude Code applies the
`env` block from a repo's *committed* `.claude/settings.json`, so a PR can set it. Either
lets the PR under review enable its OWN downgrade — the exact thing the invariant ("a
repo-controlled config cannot enable it") forbids. A 5-voice `busdriver:council` plus an
ultimate-council (both UltraOracle GPT-5.5-Pro runs + a Claude-Fable Mythos witness),
2026-07-10, were **unanimous**: keep consent operator-owned, drop the global switch,
deliver the convenience as a helper. Prior art agrees — git (`~/.gitconfig`), npm (user
`.npmrc`), GHA (admin secrets) all place operator consent *outside* the repo. A key
distinction settled it: busdriver's `SKIP_LITMUS` env var is an **escape hatch** (an overt
operator override to *skip* a gate) — a different trust class from *enabling* a
gate-relaxing feature from config the graded subject can set. (Meta-lesson: when
adversarial review exceeds ~3 rounds on a *convenience* feature, the mechanism is wrong —
redesign so the invariant holds *by construction*, as the per-repo file does, not by
hardening a leaky global.)

**Per-repo consent boundary (resolver `scripts/advisory-downgrade-optin.sh`).** The marker
is accepted only when it is a non-symlink REGULAR file, in a non-symlink / non-gitlink
state dir, NOT repo-controlled (present in neither the index nor HEAD's tree), with every
git query failing CLOSED on error and a queryable repo required. Blocks the `git add -f`,
commit-then-`git rm --cached`, symlink, and — via the state-dir gitlink (mode 160000)
check — submodule-embedded vectors, and rejects a repo-injected multi-component
`BUSDRIVER_STATE_DIR`. The main-repo root is derived from `git worktree list` (robust
across linked worktrees, submodules, and `--separate-git-dir`), never a repo-supplied
env var. Covered by `tests/test-advisory-downgrade-optin.sh` (9 cases; the gitlink branch
is exercised at the code level rather than a dedicated submodule fixture).

**Shipped (issue #326): the hardened one-shot enroller.** The first draft was
`enable-advisory-downgrade.sh`, but it grew an adversarial tail on *operator-machine-local*
vectors — forged `.git` gitfiles and an intermediate-directory symlink-swap TOCTOU that
portable bash cannot close (`O_NOFOLLOW` on each path component is unavailable). That is why
#314 deferred it. The follow direction the "Deferred" note flagged (*"ideally not in
bash"*) is what shipped: `scripts/enable-advisory-downgrade.py`. The marker is always written
under the operator's **explicit** path (realpath'd) — git is used only to VALIDATE that path
is a main worktree root, never to CHOOSE the write target, so no forged `.git` gitfile or
`worktree list` result can redirect the marker into a repo the operator did not name. Python's
`os.open(..., dir_fd=fd)` is `openat(2)`, so that explicit path is opened component-by-component
with `O_NOFOLLOW` (emulating `openat2(RESOLVE_NO_SYMLINKS)`): a symlink swapped in anywhere on
the path — root, `<STATE_DIR>`, or the marker under `O_CREAT|O_EXCL|O_NOFOLLOW` — fails closed.
It takes **explicit repo paths only** (no globbing/auto-discovery), is idempotent, has
`--dry-run`, fails CLOSED per target, runs git/the resolver under a strict env **allowlist**
(PATH + validated `BUSDRIVER_STATE_DIR`, dropping GIT_* / BASH_ENV / PYTHONPATH / … by
construction), and — crucially — **delegates acceptance back to the resolver** (runs it after
placing each marker and only reports `ENROLLED` when the resolver returns `1`), so there is no
second, divergent notion of consent. The resolver — the piece that actually runs on untrusted
PR content — remains the single source of truth and still holds *by construction*. Accepted
residuals are operator-machine-local only (a swap of the operator's OWN named path; PATH/
LD_PRELOAD/sitecustomize poisoning of the launching session — the ADR 0016 class). New repos
stay default-OFF until enrolled. Covered by `tests/test-enable-advisory-downgrade.sh`.

**Follow-up (out of scope here):** `SKIP_LITMUS` / `SKIP_PR_GRIND` are themselves settable
via a committed `.claude/settings.json` `env` block (verified: `pre-commit-gate.sh:310` /
`pre-pr-gate.sh:141` accept a bare env value) — a strictly more powerful injection than
this feature, worth hardening or an explicit ADR acceptance in its own change.

**Why this is safe.** The switch never opens the merge gate: `advisory-stale-downgrade.sh`
still re-checks CI green, litmus green, 0 findings, 0 unresolved threads, no live signal,
server-time anchored. It only releases a *stale-but-clean* advisory ack once the real
gates are already green.

## Revisit trigger

- A persistent, truly non-injectable *global* toggle becomes worth its cost — revisit
  an authenticated parent capability (an operator launch-wrapper passing an
  unforgeable token / non-inheritable descriptor, keyed to verified repo identity)
  rather than any repo-readable file or env var. The 2026-07-10 council judged this
  disproportionate for a solo operator (the per-repo file + enroller suffices); revisit
  only if per-repo enrollment becomes a real burden.
- A second approval-capable human joins the repo (the solo assumption breaks) —
  re-evaluate whether the opt-in should self-revoke like `pr-grind-auto-admin-solo`.
- Evidence that a downgraded bot later surfaced a real finding that the trigger's
  0-findings precondition missed — tighten the precondition or add a bot to a
  never-downgrade set.
- A registered bot gains a reliable force-push re-ack (making the downgrade
  unnecessary for it) — drop it from the downgrade-eligible set.
