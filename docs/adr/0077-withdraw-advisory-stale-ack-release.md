# ADR 0077 — Withdraw the advisory stale-ack release from pr-grind

**Status:** Accepted (2026-12-29, issue #1183, CHR-40). Supersedes [ADR 0012](0012-advisory-bot-stale-timeout-downgrade.md).
**Relates:** [ADR 0005](0005-codex-auto-retrigger.md) (Codex re-trigger),
[ADR 0058](0058-kodus-replaces-cubic-coderabbit-greptile.md) (Kody is compulsory).

## Context

ADR 0012 let pr-grind treat a reviewer's stale ack as "no review" once `--max-wait` ran out, in a repository
whose operator had placed `.claude/pr-grind-advisory-downgrade.local`. It was written for several slow advisory
bots. Issue #1183 found that the opt-in could be written without the operator: the marker guard did not list the
file, because the shipped bulk enroller wrote it without naming it.

What the release did, measured on 2026-12-29 from the maintainer's own audit logs:

- 9 releases ever, all for bots that are no longer registered, the last on 2026-08-15.
- Since ADR 0058 (2026-10-19) only Codex can be released, because Kody never is.
- 285 clean merges since then in the two repositories that opted in, with 0 releases.
- Neither opt-in file had the text the bulk enroller writes, so the enroller placed neither of them.

ADR 0012's own revisit trigger says to drop the release for a bot that re-acks reliably. Codex now does: ADR 0005
asks it again up to three times per head.

## Decision

Remove the release completely: `advisory-stale-downgrade.sh`, `advisory-downgrade-revalidate.sh`,
`advisory-downgrade-optin.sh`, `enable-advisory-downgrade.py`, their tests, and the steps in the pr-grind skill.

`completion-ack-requery.sh` and `pr-grind-clean-marker.sh` lose their last argument, the list of released bots.
A call that still passes it is a usage error (exit 2), so an old caller stops instead of being half understood.

`github-server-now.sh` stays: the ack ledger, the Codex re-trigger and the re-query use it.

## Alternatives

- **Remove only the bulk enroller and add the file to the marker guard's list.** Rejected: it closes #1183 but keeps
  about 540 lines of release logic that has not run since August.
- **Keep the enroller and make it ask for a terminal confirmation.** Rejected: more code around a script with no
  evidence of use.

## Consequences

- A stale Codex review always stops pr-grind at `--max-wait`, in every repository. The operator can comment
  `@codex review` and grind again, or use the pr-grind skip file.
- A leftover `pr-grind-advisory-downgrade.local` does nothing and can be deleted.
- Older documents that describe the release, including the specs and plans, are history and were not edited.

## Revisit trigger

pr-grind stops at `--max-wait` on a stale Codex alone, with every other check green, three times in one month.
The removed code is at commit `596b9600`.
