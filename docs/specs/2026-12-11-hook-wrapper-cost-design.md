# Hook runtime perf, part 1b: cheaper HOME derivation in the containment wrappers (#1313)

Parent spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md` (part 1b row). Issue #1313. Linear CHR-24.

## Goal

Cut the per-registration cost of the two containment wrappers, `hooks/gate-scripts/lib/sanitized-gate.sh` (shell gates) and `hooks/gate-scripts/lib/sanitized-node.sh` (JS gates), by deriving HOME without spawning a child shell and two external commands. The only value the change alters for a gate is HOME, and only on the hosts listed under "Intended behaviour changes". Everywhere else HOME, and so every gate decision, is unchanged.

## Scope

In: the HOME derivation in both wrappers.

Out, filed as a follow-up issue with its own design: removing the extra `node --check` start in sanitized-node.sh. Design review (iteration 2) found that inferring from a second process whether a failed run executed the runner can re-dispatch a gate on a consumed payload; that needs a positive execution signal from the runner, which is a runner change and a separate design.

## Measured cost

macOS, bash 3.2.57, 30 sequential runs each, wall time of each step run on its own:

| Step | Wall |
|---|---|
| passwd-HOME child today: `env -i bash -c` running `id -un`, then `getent` or `dscl` | 40 ms |
| Tilde expansion in a child (`env -i bash -c 'printf %s ~'`) | 8 ms |
| Tilde expansion in-process (this design) | no process |

hooks.json launches 16 contained registrations per Bash tool call (13 `sanitized-gate.sh`, 3 `sanitized-node.sh`), and each pays the child. The fast path below applies only to launches that start the wrapper with no HOME, which is every `contained-launch.sh` registration; the two Codex nudge registrations pass `HOME="$HOME"` and keep the child. Summing the standalone deltas over the 14 launches that can take the fast path gives an upper estimate of about 14 × 40 ms ≈ 0.56 s per Bash call (summed standalone wall time). Registrations run in parallel, so wall time per call falls by less. Acceptance comes from the bench run below, not from this estimate.

## Change: HOME from passwd by tilde expansion, in-process (both wrappers)

Today each wrapper derives HOME in a sterile child: `/usr/bin/env -i /bin/bash -c '…'` running `/usr/bin/id -un`, then `/usr/bin/getent passwd` (Linux) or `/usr/bin/dscl . -read /Users/<u> NFSHomeDirectory` (macOS, which has no getent), parsed with parameter expansion (#660). It exports HOME when the result is non-empty and a directory, else unsets it.

New code, in both wrappers at the same position (before anything that reads HOME). The existing sterile child and its export block stay as the fallback, with the same commands and comments, indented one level inside the `else` and bracketed by `# BEGIN legacy passwd-home lookup …` / `# END legacy passwd-home lookup` marker lines:

```bash
_home=""
if [[ -z "${HOME+x}" ]]; then
    _home=~
fi
unset HOME
if [[ "$_home" == /* && "$_home" != / && -d "$_home" ]]; then
    export HOME="$_home"
else
    # BEGIN legacy passwd-home lookup (#1313 fallback; pinned in tests/test-wrapper-home-1313.sh)
    <today's sterile env -i child and export block>
    # END legacy passwd-home lookup
fi
```

Fast path: HOME absent when the wrapper starts, and `~` gives an absolute, existing home other than `/`, read in-process. Anything else (a HOME present on entry, bash's no-entry fallback `/`, a real `/` home, a relative or missing home) runs today's lookup and gets today's result.

Why this is safe:

- Bash versions differ on where `~` comes from once HOME is unset, which is why the fast path requires HOME to be **absent at startup**, not merely unset. Measured with `/usr/bin/env -i HOME=/tmp <bash> -c 'unset HOME; printf %s ~'`: macOS `/bin/bash` 3.2.57 and Linux bash 5.2.21 (UM) print the passwd home, but Homebrew bash 5.3.20 prints `/tmp`: it answers from the HOME it started with. With HOME absent at startup, all three print the passwd home (getpwuid(3) for the real uid). Two separate facts follow. While HOME is set, `~` is `$HOME` on every bash, so the entry guard is required on 3.2 as well. And unset-then-expand returns the startup HOME on 5.3, which is why the design reads `${HOME+x}` instead of unsetting first. So a HOME present on entry, whatever its value, always takes the legacy lookup; an injected HOME can only push a launch onto the slower, unchanged path, never supply the fast path's value. `${HOME+x}` is read before anything in the wrapper sets HOME. A bash build that sets HOME itself at startup also takes the legacy lookup (safe; no saving there).
- #660 was a PATH lookup of `getent` that a planted binary in an operator-writable allowlisted dir could answer. Tilde expansion runs no command, so nothing is looked up on PATH. The sterile child existed to keep that lookup free of PATH and of imported shell functions; with no command left, it protects nothing. Imported functions (one named `unset`, say) stay closed one level up, as today: registrations reach the wrapper through `contained-launch.sh` (which runs `/usr/bin/env -i`) or, for the two Codex nudges, directly under `/usr/bin/env -i`; both strip BASH_FUNC_*, and tests/test-passwd-home-trusted-path.sh and tests/test-node-hook-containment.sh enforce that launch shape.
- No passwd entry for the uid: bash substitutes `/` (Apple bash 3.2 shell.c `get_current_user_info`). The fast path refuses `/`, so the fallback runs today's lookup and gets today's result (HOME unset when `id -un` fails; HOME=/ for a real `/` home).
- Paths with spaces travel through an assignment and quoted expansions only, never word-split.

Intended behaviour change (HOME only), for launches that start with HOME absent: HOME now follows getpwuid(3) for the real uid whenever that gives an absolute, existing directory other than `/`; otherwise today's lookup runs unchanged and gives today's result. Launches that start with HOME set behave exactly as today. Where today's lookup already returned the passwd home (a local account with an ordinary home, the common case), nothing changes. HOME differs from today wherever today's lookup did not return the passwd home. Known cases:

1. **A home path containing a space (macOS).** The dscl branch keeps only the last space-separated field (`h=${out##* }`). That is usually a nonexistent path (HOME unset today) and can be a path that exists relative to the hook's cwd (HOME relative today).
2. **macOS directory accounts with no local record.** `dscl .` reads only the local node; getpwuid follows the full Open Directory search policy.
3. **Linux hosts without `/usr/bin/getent` or `/usr/bin/id`**, where today's lookup yields nothing.
4. **All-digit login names on Linux.** `getent passwd <name>` reads an all-digit name as a uid and can return another account's entry.
5. **getent or dscl output that today's parser misreads.**

In each case contained gates now see the passwd home, the HOME the user's own login session gets: sanitized-node.sh adds that user's `~/.local/bin` and nvm node candidates, and gates that read HOME (gh auth, the `$HOME/.claude` paths in pre-commit-gate.sh, pre-pr-gate.sh and post-commit-consume-marker.sh) use it.

## Not changed

`contained-launch.sh`, `run-with-flags.js`, the hooks.json registrations, the trusted PATH allowlist, the node candidate list and `node --check`, `cd /`, both dispositions, and every `_block` message.

## Tests

New `tests/test-wrapper-home-1313.sh`, self-contained, using the stub-runner and stub-gate pattern of tests/test-passwd-home-trusted-path.sh. Each wrapper (sanitized-gate.sh and sanitized-node.sh) is driven end to end through `/usr/bin/env -i`, and the stub prints the HOME it sees. Where a case needs a different tilde result than the host provides, the test runs a temp copy of the wrapper with the single line `    _home=~` replaced and the entry guard line opened (the test fails if either line is absent or appears more than once). The legacy lookup carries begin/end marker comments so the test can locate it.

Every leg runs under each distinct bash on the host: `/bin/bash`, plus the `bash` found on PATH when that is a different binary (Homebrew bash 5.3 on this Mac). The whole file first requires the passwd home to be an absolute existing directory other than `/`, and exits with a clear message otherwise.

1. **No process on the fast path (fails on the old code).** With HOME absent on entry, run with `bash -x`: no trace line, anchored after the PS4 prefix, starts an `env`, `id`, `getent` or `dscl` command, and the stub sees the passwd home. A control run that forces the legacy path shows the same detector firing. With HOME empty or set to a decoy on entry, the legacy child runs and the stub sees the legacy lookup's result, computed from the test's pinned copy (Test 5) in the same cwd and sterile environment; the passwd home is the oracle only for the fast-path case. On a bash that set HOME itself at startup (none observed: macOS 3.2, Homebrew 5.3 and Linux 5.2 all start without one), the HOME-absent case would expect the legacy child and its result instead.
2. **Inherited HOME is never trusted.** The parent passes HOME set to an existing temp directory (and, separately, empty): the stub sees the legacy lookup's result and never the temp directory. Measured mutations: dropping the entry guard while HOME is still set leaks the decoy on every bash; unsetting HOME before reading `~` leaks it on bash 5.3 (this leg fails) and on 3.2 is caught by Test 1's trace leg (the legacy child no longer runs). That second case is why the legs run under every bash on the host.
3. **Fast path accepts and exports intact (fails on the old code).** With `_home=~` replaced by an existing temp directory whose name contains a space, the stub sees exactly that directory.
4. **Each fast-path guard is necessary (fails if any guard clause is removed).** The test runs from a temp cwd and injects, in turn, inputs built to pass every clause but one: `rel` (a directory that exists relative to that cwd), a literal `~` (a directory of that name also exists there), `/`, and an absolute path that does not exist. For each, the stub must not see the injected value; it must see the result of the legacy lookup.
5. **The fallback is today's lookup, unchanged.** The test pins one copy per wrapper of today's legacy block, taken from the base commit at column 0 (the two differ: sanitized-gate.sh carries a 3-line comment sanitized-node.sh lacks). It strips exactly four leading spaces from each non-empty line between that wrapper's markers (failing on any line without them) and fails unless the result is byte-identical to that wrapper's pinned copy. Test 4's expected value is computed by running the test's copy, not the wrapper's, under `/usr/bin/env -i`. Together these pin the fallback's #660 properties (absolute-path commands in a sterile child); tests/test-passwd-home-trusted-path.sh keeps exercising them, since its legs pass a decoy HOME on entry and so take the legacy lookup.

The comments above the HOME block in both wrappers, the trusted-PATH header lines that justify the sterile child, and both passages of docs/adr/0016-gate-env-containment.md that describe the passwd lookup are updated to describe the fast path, its entry guard and the fallback. The ADR's residual sentence is corrected: a failed derivation unsets HOME, it does not keep the passed value. Existing suites stay green unchanged: test-passwd-home-trusted-path, test-gate-env-containment, test-node-hook-containment, test-gateguard-containment, test-nongate-hook-launch. `.gate-integrity.lock` is regenerated. The PR records, for this host and UM, the legacy lookup's HOME next to the fast path's.

Launch paths: most registrations reach the wrapper through `contained-launch.sh`, whose exec-form args carry no HOME; the two Codex nudge registrations launch it directly under `/usr/bin/env -i` with `HOME="$HOME"`, so they keep the legacy lookup (dropping that HOME is a separate follow-up, out of scope here). Both paths strip BASH_FUNC_*, so no imported function can stand in for `unset` on either.

## Measurement

`scripts/bench-hooks.py` paired A/B, base vs candidate. Acceptance: every `cpu` verdict is `pass` and no verdict is `fail`. On exit 2 (an inconclusive wall verdict) rerun once with `--pairs 60` and treat a second inconclusive as a failure (parent spec rule). Exit 3 is an invalid baseline: rerun, not a candidate failure.

The parent spec's "re-execs" item stays with part 1c; this part removes only the HOME child.

The bench runs only when the legacy lookup and the fast path give the same HOME on the bench host (bench-hooks.py reads the design snapshot under the passwd home), so an exit 3 under that precondition gets one rerun. It runs with `--base <the PR's base commit>` (the origin/main commit the branch was cut from), never an older default, so no earlier part's savings are credited to this one.

Enrolled GateGuard: not measured in this part. This change runs before the runner, so its saving is identical whether a repository is enrolled or not, and the enrolled path's own cost is GateGuard's hook logic, which this part does not touch. The enrolled-path measurement the parent spec assigned to part 1b (parent spec line 149) moves to part 1c with the other gate-logic profiling; this spec supersedes that line, and #1313 records it.

## Rollback

One revert commit; no state, no schema, no migration.




<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
