# ADR 0074 — gates may run cached bytecode that hooks do not verify

**Status:** Accepted (2026-12-28, #1640, approved by the maintainer).
**Relates:** #1314 (the cost of gates on plain commands), #797 (`gate-integrity.sh --check` compares cached
code with the source).

## Context

The gates import `shell_lex`, `cmdword`, `gitcmd_detect` and `marker_ops` as ordinary Python modules, so
Python runs their cached code from `hooks/gate-scripts/lib/__pycache__`. At hook time nothing compares that
code with the source beyond Python's own check of the source's mtime and size. In a temporary copy of main,
replacing the code in the `shell_lex` cache and keeping its header made `marker_check.py` answer `OK` to a
command it otherwise blocks.

`marker_check.py` itself was run as a script. Python never caches the file it is asked to run, so more than
7,000 lines were compiled on every Bash, Write and Edit call, about 17 ms of CPU. #1314 runs it from a cache
as well. The review of that change refused it because the cached code is not authenticated.

## Decision

Accept cached code for the gates' library modules and for `marker_check.py`.

Changing a cache needs write access to the installed plugin directory. Whoever has that can edit the `.py`
and `.sh` files of the gates too, so the cache is not a new way in.

`marker_check.py` accepts only a cache that names the hash of the source it just read. That catches an edit
with the same size and mtime, and a cache that does not load is rewritten. It protects against stale and
damaged files, not against someone who writes a matching header over other code.

**What is given up.** A changed cache is quieter than a changed source file: it is not in git, and only
`gate-integrity.sh --check` reports it. Hooks do not run that check. A cache whose code is damaged but still
loads can also give a wrong answer.

`design_effect.py` runs from its cache on the same terms as the other library modules (#1314). If that cache
does not load, `check-design-document.sh` runs the source.

## Alternatives

- **A checksum stored beside the cache.** Rejected: whoever can rewrite the cache can rewrite the checksum.
- **No cached code in the gates.** Rejected: every gate would compile its modules on each call.
  `gitcmd_detect` alone is over 11,000 lines, so this costs more than #1314 has saved.
- **Leave only `marker_check.py` uncached.** Rejected: it costs 17 ms on each call and protects nothing,
  because the modules it imports are cached.

## Consequences

- `pre-implementation-gate.sh` takes about 83 ms of CPU on a plain command instead of 99, measured on one Mac.
- Apple's Python 3.9 writes no bytecode, so nothing changes there.
- `tests/test-gate-classifier-fail-closed.sh` pins the stale, unchecked and damaged cache cases.

## Revisit trigger

- The plugin directory becomes writable by someone who cannot edit the gate scripts.
- The gates move to one process or a native launcher that no longer needs a Python cache.
