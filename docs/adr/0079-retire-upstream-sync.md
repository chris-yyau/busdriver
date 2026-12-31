# ADR 0079 — Retire the upstream sync

**Status:** Accepted (2026-12-31).
**Amends:** [ADR 0048](0048-pipeline-only-skill-set.md) decision 6 (which kept the sync) and
[ADR 0014](0014-provenance-guard.md) (whose guard fed it).

## Context

`sync-upstream`, a script on the maintainer's machine, copied files from Everything Claude Code and Superpowers
into this repository. README said it kept them current. Measured on 2026-12-31:

- The last sync landed on 2026-07-07. The script's clones of the upstream repositories no longer exist.
- 601 upstream commits have touched the tracked files since then. None was synced.
- Of the 161 files that came from an upstream, 21 are still identical to it. The rest were changed here, there or on
  both sides, or no longer exist upstream.
- One missed upstream fix mattered: the `verification-loop` security scan printed the secrets it found. It is
  fixed in the same pull request as this ADR.
- The repository carried no copy of the upstream copyright notices, which the MIT License requires.

## Decision

1. Stop syncing. An upstream is a reference: read it when working on a file that came from it, and take a change by
   hand through the normal review.
2. Keep `.upstream-sources.json` and both of its tests. It records where each file came from, and the notices rest
   on it. A file that is changed here moves from `sync` to `custom`.
3. Add `THIRD_PARTY_NOTICES.md` with the copyright notices. `tests/test-upstream-manifest.sh` fails when an
   upstream that supplies files is missing from it.
4. Delete nine upstream files that nothing loads: `scripts/ci/catalog.js`, four `scripts/lib/*.d.ts` files,
   `scripts/orchestrate-codex-worker.sh`, two reviewer prompts and
   `skills/security-review/cloud-infrastructure-security.md`. Each gets a `rejected[]` record.

## Alternatives

- **Resume the sync:** most tracked files have diverged, so nearly every file would need a manual merge.
- **Drop the manifest too:** the origin of each file, which the notices need, would be lost.

## Consequences

- Upstream fixes no longer arrive by themselves. Only a few of the 601 commits were read, so other useful fixes may
  be among them.
- `sync` in the manifest now means "came from upstream and not deliberately changed here", not "kept current".
- The maintainer's own copy of the script is outside this repository and is not changed.

## Revisit trigger

A second missed upstream fix that affects users of this plugin, or a new upstream whose files are taken unchanged.
