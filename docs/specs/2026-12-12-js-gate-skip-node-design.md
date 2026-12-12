# Hook runtime perf, part 1c step 1: JS gates skip node when the verdict is already known (#1314)

Parent spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md` (part 1c row). Issue #1314. Linear CHR-24.

## Goal

Cut the CPU and wait time of the three contained JS gates on a Bash call, and of GateGuard on Edit, Write and MultiEdit, by not starting node when the wrapper can already prove the hook would allow. No command that a gate blocks today on its content may be allowed.

Part 1c was framed as one runner for all gates. Measurement changed that: launching a gate is cheap (10–25 ms CPU); the cost is interpreter starts inside the gates. So 1c is done in steps, each its own PR. This is step 1.

## Measured cost

macOS, `scripts/bench-hooks.py --base 618c7a84 --cand c5855b35`, 15 pairs, exit 0, payload `ls`. Median hook CPU per call is 1.17 s for Bash, 0.53 s for Edit, 0.48 s for Write. Per registration on the candidate:

| Registration | CPU per call |
|---|---|
| block-no-verify.js (Pre Bash, closed) | 111 ms |
| pre-bash-dev-server-block.js (Pre Bash, closed) | 112 ms |
| gateguard-fact-force.js (Pre Bash, open) | 112 ms |
| gateguard-fact-force.js (Pre Edit/Write/MultiEdit, open) | 104–108 ms |

Each starts node twice: `node --check` on the runner, then the runner. One node start costs about 50 ms CPU.

A throwaway copy of the wrapper with an earlier form of the change below (same predicates, stdin read with `cat`), launched through `contained-launch.sh`, 21 runs each: the skipped launches take 8–10 ms CPU and 11–15 ms wall, against 96–112 ms CPU and 103–130 ms wall today. Payloads that a gate blocks still exit 2 and cost the same as today.

How often it applies: of 45,993 Bash calls in the 150 most recent transcripts on the operator's Mac, rebuilt as hook payloads, 81% contain no `git` and 91% contain no `dev`. GateGuard is opt-in per repository; with no enrolment on the host, every call qualifies. The payload includes the working directory and the transcript path, so a project kept under a path that contains `git` or `dev` never skips the matching gate.

## Change

Files:

- `hooks/gate-scripts/lib/sanitized-node.sh`: the skip checks.
- `scripts/hooks/block-no-verify.js` and `scripts/hooks/pre-bash-dev-server-block.js`: one comment each, next to the pattern, naming the wrapper's table. No code change.
- `docs/adr/0016-gate-env-containment.md`: an amendment (below).
- `.gate-integrity.lock`, and the tests listed under Tests.

Registrations, `contained-launch.sh` and the runner do not change.

Order in the wrapper after the change (existing steps keep their code):

1. Disposition, trusted PATH, HOME, argument validation, runner exists, `cd /` (unchanged).
2. Hook path check and hook script exists (moved up from after node resolution, text unchanged).
3. Build the candidate list (unchanged). Require at least one candidate whose `node` is both a regular file (`-f`, which follows symlinks) and executable (`-x`), without running it. If none qualifies, go straight to step 5, which fails per disposition exactly as today.
4. **New: skip checks.** If one proves an allow, print nothing and exit 0.
5. Candidate loop with `node --check`, now with `</dev/null` so a candidate cannot consume input that check A still has to replay. Then run the runner (unchanged, except for how stdin is supplied after check A read it).

### Skip check A: required literal absent (closed gates)

A fixed table in the wrapper, keyed by the hook script path:

| Hook script | Required literal, in any letter case |
|---|---|
| `scripts/hooks/block-no-verify.js` | `git` |
| `scripts/hooks/pre-bash-dev-server-block.js` | `dev` |

For a hook in the table, and only in the closed disposition, the wrapper reads stdin with the bash builtin, following `pre-implementation-gate.sh:129-149`:

```bash
_in=""; _rc=0
LC_ALL=C IFS= read -r -d '' -n 16385 _in || _rc=$?
```

- **Status 1, `_in` not empty:** end of input was reached with no NUL byte and at most 16,384 bytes. `_in` holds the payload byte for byte, trailing newlines included.
- **Status 1 with `_in` empty, or any status above 1:** stdin was empty or the read failed. bash reports an empty input and a failed read the same way, and on a failed read the bytes it consumed are lost (seen on bash 3.2, 5.2 and 5.3 with a nonblocking pipe that held data and whose writer was still open). So a partial read cannot look complete. The wrapper calls `_block`: it could not read the input, and a real hook payload is never empty.
- **Status zero:** the read stopped early, at a NUL byte or at 16,385 bytes. The payload is not fully known.

Checked by running it on bash 3.2.57, 5.2 and 5.3, including multi-byte text, where `-n` counts bytes under `LC_ALL=C`.

The wrapper skips node only when all of these hold: the status is 1, `_in` is not empty, `_in` does not contain the required literal in any letter case, and `_in` does not contain a backslash followed by `u`.

The hooks match the literals in lower case only. Ignoring case costs almost nothing (81.1% to 81.0% of real payloads lack `git`, 91.1% to 90.4% lack `dev`) and leaves room for the hooks to learn re-cased spellings. Quoted spellings (`g""it`, #1415) are not covered: the hook allows them today, and the change that teaches it must widen this check. Removing quotes with a bash `${x//…/}` expansion is not an option: on bash 3.2 it took 172 s CPU at 16 KB.

Otherwise node runs, and the runner must receive the original bytes. A pipeline supplies them, and the wrapper reads both statuses. It sits in the existing `set +e` region, so a failure reaches the verdict below instead of ending the wrapper:

```bash
set +e
{ printf '%s' "$_in" && { [[ "$_rc" -ne 0 ]] || { _replay_nul && /bin/cat; }; }; } \
  | "$_node" "$runner" "$@" --fail-closed
_ps=("${PIPESTATUS[@]}")
set -e
```

`_replay_nul` writes one NUL byte when the read stopped before 16,385 bytes (length taken under `LC_ALL=C`), because `read` consumed that byte as its delimiter. At 16,385 bytes it writes nothing and still returns 0. `/bin/cat` then passes on the rest of stdin, which the wrapper has not read.

Verdict: runner status 2 exits 2. Runner status 0 with writer status 0 exits 0. Anything else goes to `_block`, which exits 2 (after a partial allow, its JSON follows the echoed text on stdout; the exit status is what blocks). So a writer that dies after a partial write becomes a block, not an allow computed from half a payload.

**Cost of the read.** bash reads a pipe one byte at a time. A whole `env -i bash` process that reads the payload costs 2.4 ms CPU at 500 bytes, 5.7 ms at 16 KB and 71 ms at 256 KB, which is why the cap is 16,384. Of the Bash payloads in the transcripts above, 99.9% are under about 4 KB. A larger payload costs a few milliseconds more than today and takes the node path.

A hook that is not in the table keeps its stdin untouched and behaves as today. That covers config-protection and mcp-health-check.

**Why this cannot allow something the hook would block on its content.** The check only fires on a payload the wrapper holds complete and unmodified. Both hooks read either that raw text or a string decoded from it by `JSON.parse`. JSON escapes decode to letters only through a backslash-`u` escape; the other escapes decode to quotes, slashes and control characters. So with no such escape, every letter run in a decoded string is also in the raw payload.

- block-no-verify blocks only after `findGit`, which needs `input.indexOf('git')` to match (`findGit`). No `git` means `checkCommand` returns not blocked.
- dev-server-block blocks on its pattern only when `DEV_PATTERN` matches a segment, and every alternative of that pattern contains `dev`. Every segment from `splitShellSegments`, and every body from the substitution and subshell extractors, is a slice of the command with its quotes and backslashes kept (a trailing backslash may be doubled, which adds no letter), and the pattern runs on that slice. So a match needs `dev` in the command.
- The runner turns an allow into a block for a payload over 1 MiB (`enforceTruncation`). Such a payload, whether it is long text or a short JSON document padded with newlines, stops the read at the cap and takes the node path with its bytes intact.

### Skip check B: GateGuard has no enrolment on this host (open gate)

For `scripts/hooks/gateguard-fact-force.js`, and only in the open disposition, the hook allows without reading or writing state when `anyMarkerPresent()` returns `absent` (`scripts/lib/gateguard-consent.js`). The wrapper skips node when HOME came from the in-process `~` fast path of #1313, `$HOME` has no `..` segment (the consent module normalizes one as text, bash resolves it through symlinks), `$HOME` is searchable (`-x`), and one of these holds:

- `$HOME/.gateguard` does not exist and is not a symlink; or
- `$HOME/.gateguard` is a directory, not a symlink, searchable, and `$HOME/.gateguard/enabled` does not exist and is not a symlink.

Before it exits, the wrapper drains stdin with `/bin/cat >/dev/null 2>&1 || :`, so the client never writes to a closed pipe. A failed drain is ignored: the verdict does not depend on the payload.

**Knowing that the fast path ran.** `tests/test-wrapper-home-1313.sh` pins the HOME block byte for byte, so nothing is added inside it. Before that block, when HOME is absent on entry, the wrapper stores a separate `~` expansion in `_tilde`; when HOME is present, `_tilde` is empty:

```bash
_tilde=""; [[ -n "${HOME+x}" ]] || _tilde=~
```

That spelling is deliberate: the same suite requires its own `if [[ -z "${HOME+x}" ]]; then` line to appear exactly once. After the block, the fast path is taken to have run only if `_tilde` passes the same three tests the block applies (absolute, not `/`, an existing directory) and equals `$HOME`.

This matters because `gateguard-consent.js` takes the home from `os.userInfo()`, which is getpwuid, the same source as bash's `~`. The legacy lookup parses `dscl` or `getent` text and can name another directory on the hosts listed in the part 1b spec. Skipping there could miss a real enrolment, so the legacy path always runs node.

An enrolment made while a launch is running may be missed by that launch, as it may be today.

Every other state (an `enabled` directory exists, even an empty one; a symlink; an unsearchable home or root) runs node, which keeps today's diagnostics. One exception: if the lookup of a path under a searchable home fails for another reason (an I/O error, a stale mount), bash reports it as absent, and the "consent could not be resolved" line on stderr is lost. The verdict is an allow either way.

### ADR 0016 amendment

ADR 0016 records that every node candidate is validated by parsing the runner and that a node or runner failure becomes a block. The amendment states which two closed gates may allow without starting node, the proof each relies on, and the blocks given up (the list below).

## Intended behaviour changes

1. **Stdout on an allow.** The runner echoes the payload on an allow. A skipped launch prints nothing. Neither form carries a decision. The shell gates already print nothing on an allow.
2. **A gate that cannot load.** Today, when node cannot parse the runner, the runner crashes, or a closed hook or a module it requires cannot load, every call that reaches that gate is blocked. After the change, a Bash call without the required literal is allowed by that one gate, because the failure is never reached. Still blocked for every call: no executable `node` on any candidate, a missing runner file, and a missing hook script.
3. **dev-server-block deadline.** A command that takes the parser over 5 s, or makes it throw, is blocked today even without `dev` in it. After the change it is allowed when its payload is within the cap, because the pattern cannot match.

4. **Empty or unreadable stdin.** Today an empty stdin is allowed by both closed gates. After the change it is blocked.

Changes 2 and 3 remove blocks that were not about the command's content. They still make a closed gate allow calls it blocked before, so the PR needs the maintainer's explicit approval to merge.

## Tests

New `tests/test-js-gate-skip-node.sh`. It launches the wrapper from a copy of the plugin tree under `env -i`. The copy's candidate list points only at a shim named `node` that logs its arguments and then runs the real node, and the copy's HOME is an empty temporary directory, so neither `~/.local/bin` nor nvm adds a candidate. The log therefore shows both the `--check` start and the run. The wrapper never takes HOME from the environment, so the copy rewrites three lines: `_home=~`, `_tilde=~` and the `_cands=` list.

1. No `git`: block-no-verify exits 0, empty stdout, **zero** shim starts. The same for dev-server-block without `dev`. These fail on main, which starts node twice.
2. `git commit --no-verify` and `npm run dev` exit 2, with the same stderr as running the hook directly, and exactly one `--check` and one run.
3. The same two commands with one letter of the literal written as a backslash-`u` escape exit 2.
4. Size: a payload of 16,384 bytes without the literal skips; 16,385 bytes starts node. Both again with trailing newlines as the last bytes.
5. Over 1 MiB without the literal exits 2, both as long text and as a short JSON document followed by more than 1 MiB of newlines.
6. NUL: `{"tool_input":{"command":"ls"},"note":"git commit --no-verify "}` followed by a raw NUL exits 2 from block-no-verify, and so does the plain text `git commit -m<NUL> --no-verify`. A payload with a NUL and no literal starts node.
7. Fidelity: for payloads with quotes, backslashes, `%`, non-ASCII text, trailing newlines, a NUL, and more than 16 KB, the bytes the shim receives on stdin equal the bytes sent (`cmp`).
8. Writer failure: in a copy whose writer emits a prefix and exits non-zero, the dev-server gate exits 2.
9. No usable node, with HOME absent on entry: with no `node`, and with a directory named `node`, every call exits 2.
10. Broken module: with `scripts/lib/shell-split.js` corrupted in the copy, a call without `dev` is allowed and a call with it exits 2.
11. GateGuard: zero starts with no root and with a root lacking `enabled`, and a 1 MB payload is drained. Node starts when `enabled` exists, when either path is a symlink, when HOME has a `..` segment, when the root or HOME is not searchable (skipped when the test runs as root), and when HOME is present on entry. These cases assert start counts only: once node runs, consent comes from the real passwd home.
12. config-protection starts node and still blocks a protected file.
13. Unreadable input: a nonblocking pipe that holds part of a payload, harmless or not, with the writer still open, exits 2. So do an empty stdin and a directory. Run on bash 3.2 and 5 where both exist.
14. A candidate that reads stdin during `--check`, followed by a working one: the runner still receives every byte.

Every case runs under each bash on the host. Removing any one condition of either check makes a case fail (17 mutants, all caught).

New `__tests__/js-gate-skip-literals.test.ts`, a differential test in node. It generates 20,000 payloads from a fixed seed, from pieces that include both literals, upper-case variants, split and quoted spellings, operators, substitutions and backslash-`u` escapes; some payloads are plain text or malformed JSON. For each it runs both hooks' `run()`. Every payload that meets the skip condition must be an allow; a block that only says the hook could not classify the command is not counted, since change 3 gives those up. The test also requires at least 500 blocks per hook, so it cannot pass on a corpus that never blocks: the first version of this check, run by hand, had zero `git` blocks and proved nothing. One test pins the rows of the wrapper's table. A second fails when a hook's pattern gains an alternative without its literal. A third sends a sample, including malformed and plain-text payloads, through the real wrapper and compares its exit status with the hook's verdict.

`tests/test-gateguard-containment.sh`: its first `NODE_OPTIONS` sentinel check follows a call that, with check B, starts no node whenever `enabled` is absent. There it prints that the probe was not checked instead of passing. The enrolled rows in full mode, which CI runs, exercise it for both registrations.

Evidence from the same check run by hand, with the shipped predicate: 400,000 generated payloads, 344,170 of them distinct, with 39,738 and 34,895 blocks; no blocked payload met the skip condition. An earlier run claimed 400,000 too, but its random generator overflowed into a short cycle and only 2,595 were distinct; the test now requires at least 15,000 distinct payloads out of its 20,000. The 45,993 real payloads above also had no blocked one that met the condition.

Existing suites that must stay green: `test-gate-env-containment.sh`, `test-gateguard-containment.sh`, `test-node-hook-containment.sh`, `test-hook-exec-form-713.sh`, `test-nongate-hook-launch.sh`, `test-wrapper-home-1313.sh`, `test-run-with-flags-blocking.sh`. An assertion that relies on a harmless command starting node gets a payload that contains the literal. `test-wrapper-home-1313.sh` must pass unedited.

## Acceptance

- The tests above pass on macOS bash 3.2 and on Linux.
- `python3 -I scripts/bench-hooks.py --base <main> --cand HEAD` exits 0 with a CPU saving on bash_ls, edit and write, and no wall regression past the bench margin. Expected from the spike: about 0.28 s less CPU on `ls -la`, and about 0.09 s less on Edit and Write. Each skipped registration must save at least 70 ms, which a version that still runs `node --check` cannot reach. The bench does not enforce that floor, so it is read from `per_reg` in the `--out` report. The host must have no `~/.gateguard/enabled`.
- `./scripts/gate-integrity.sh --check` passes with the updated lock, and `npm run validate` passes.

## Alternatives

- **One runner process per event.** The largest saving, but one crash or timeout then decides every gate, and a killed hook lets the command through. Not needed for this step.
- **A gate daemon.** Closest to 100x. It adds long-lived state and a new trust boundary. Rejected for now.
- **Allowlisting harmless commands.** Only 0.9% of real Bash calls are a plain read-only command.
- **Declaring the literal in hooks.json.** It would put a gate's skip condition in the registration, away from the code that proves it. The table stays in the wrapper.
- **Folding the two closed JS checks into an existing shell gate.** It would also drop two registrations, but it rewrites both parsers in another language, which needs its own equivalence proof.
- **Doing #1389 first.** It saves one node start per launch on every call, but it needs a trusted "dispatched" signal from the runner. After this step it matters only for the calls that still need node.
- **The harness `if` filter, or a perl pre-filter.** The parent spec rejected both: a filter that fails skips the gate. Here a read that is short, cut or failed runs node or blocks.
- **A compiled gate binary.** It needs per-architecture builds, signing and a port of the shell parsers.

## Follow-ups, each its own PR

- #1389: remove the `node --check` start on the calls that still need node (including config-protection).
- config-protection: the same check with the few substrings its protected file names share. It would save about 95 ms more on Edit and Write, but those payloads are larger and need their own measurement.
- Shell gates: merge the Python starts inside pre-implementation-gate (4), check-design-document (2 and 3) and careful-guard (2), and replace ref-ff-gate's 13 `sed` calls. Measured on the same call, these four gates cost about 600 ms CPU.

## Risks

- **A hook's pattern changes and the table does not.** The differential test fails when a generated block meets the skip condition. A new pattern built on words the generator does not know fails the test that pins the patterns to their literals, and each hook has a comment next to its pattern naming the table.
- **The read and replay are new code in a closed gate.** A failed read, a dying writer and any other failure block. Cases 4 to 8, 13 and 14 cover them.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
