# ADR 0078 — Withdraw the ECC installer and session tooling

**Status:** Accepted (2026-12-31).
**Relates:** [ADR 0062](0062-trim-agents-commands.md) (records of withdrawn upstream paths).

## Context

Imports from Everything Claude Code brought its installer (install plans, manifests, per-editor
targets, repair, uninstall) and its session tooling (session inspection, state store, worktree orchestration,
skill evaluation). Busdriver is installed as a Claude Code plugin, so nothing here ever needed them. Measured on
2026-12-31:

- No hook, skill, command, agent, workflow or test loads any of these files. Apart from `docs/`, the files themselves
  and their `.upstream-sources.json` rows, only two places named one: README.md (`scripts/doctor.js`) and
  `scripts/ci/validate-all.js` (`validate-install-manifests.js`).
- Much of it cannot run. The `manifests/` and `schemas/` files the installer reads are not in the repository, so
  that validator checked nothing, and `sessions-cli.js` needs `sql.js`, which is not a dependency.
- README said `doctor.js` shows the effective reviewer for each role. It reports install drift and knows nothing
  about reviewers.
- The recorded tool calls of about 120 days on the maintainer's main machine show no real run of any of them.

## Decision

1. Delete the 57 files: the 16 command scripts, their `scripts/lib/` modules and
   `scripts/ci/validate-install-manifests.js`.
2. Their 56 `.upstream-sources.json` rows become exact-path `rejected[]` records, so the upstream sync's
   new-candidate report carries the answer. `scripts/lib/session-adapters/codex-worktree.js` never had a row, but
   upstream still ships it, so it gets a record too.
3. Remove the two README mentions and the validator's entry. `scripts/lib/resolve-cli.sh` still decides the
   effective reviewer; there is no replacement diagnostic, because the old one never was one.

## Alternatives

- **Repair them:** restores a second way to install Busdriver that no user has asked for.
- **Move them to an archive folder:** git history already keeps them.
- **Rewrite `doctor.js` to show reviewers:** a new feature. Build it when someone asks.

## Consequences

- About 12,800 fewer lines to review, lint and sync.
- `npm run validate` runs 10 validators instead of 11.
- Anyone who ran these scripts by hand from a checkout loses them. Usage on other machines was not measured.

## Revisit trigger

Busdriver needs to install itself somewhere the plugin system does not reach. Start from that need, not from
these files.
