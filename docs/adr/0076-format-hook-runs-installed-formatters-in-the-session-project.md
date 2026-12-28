# ADR 0076 — The format hook runs only installed formatters, only in the session's project

**Status:** Accepted (2026-12-28, CHR-131).
**Relates:** [ADR 0016](0016-gate-env-containment.md) and
[ADR 0026](0026-pr-grind-dispatcher-credentialed-calls-ambient-env.md) (which repositories a session trusts).

## Context

After each Edit of a JS/TS file, `post-edit-format.js` ran the Prettier or Biome of the checkout that holds
the file. A formatter and its config are code, so this ran code from that checkout with no permission prompt:

- for a file anywhere on disk, not only in the project the session was opened in;
- when no formatter was installed, through `npx` (or `pnpm dlx`, `yarn dlx`, `bunx`), which without a terminal
  downloads the package without asking, unpinned and with the checkout's own npm settings.

Of the maintainer's local repositories, one has a formatter the hook can run. Another has a Prettier config and
nothing installed, so each edit there took the download path.

## Decision

- Run a formatter only when the file and the project root found for it are both inside `CLAUDE_PROJECT_DIR`, with
  symlinks resolved. Claude Code sets it to the folder the session was opened in, which the operator chose to
  trust. If it is unset, do not format.
- Run only the project's own `node_modules/.bin` binary. Never download one.

## Alternatives

- **Only a formatter the operator installed, at a pinned path.** Rejected: it would format with another version
  than the project's own, and Prettier still loads the project's config and plugins as code.
- **Remove the hook.** Rejected: one repository uses it, and inside a trusted project it adds nothing that
  `npm test` there does not.
- **Also trust other worktrees of the same repository.** Rejected: a worktree can hold somebody else's pull request.

## Consequences

- Files in a sibling worktree, or in a second repository edited from the same session, are no longer formatted.
- A workspace package whose formatter is installed only at the monorepo root is no longer formatted when its
  config is in the package itself; `npx` used to find that one.
- Accepted residual: inside the session's project the hook still runs that project's formatter and config. Do not
  open a session in a checkout you do not trust.
- `go-post-edit.sh` is unchanged. `gofmt`, `goimports` and `go vet` are the operator's own tools and do not run
  the checkout's code.
- **Revisit when** someone misses formatting in one of the first two cases.
