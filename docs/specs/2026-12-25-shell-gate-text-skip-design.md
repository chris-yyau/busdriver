# Hook runtime perf, part 1c: shell gates end in the wrapper when their words are absent (#1314)

Parent spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md` (part 1c row). Pattern: `docs/specs/2026-12-12-js-gate-skip-node-design.md` (skip check A). Issue #1314. Linear CHR-24.

## Goal

Cut the CPU of five shell gates on a Bash call by ending in `sanitized-gate.sh` when the payload cannot contain the words the gate looks for. No command that a gate blocks today on its content may be allowed.

Issue #1314 names this step "one runner for all gates". Measurement does not support that. Gates already run in parallel, so one process could save at most about half of the CPU, could lengthen the wait, and one crash or timeout would decide every gate. What can be saved safely is the start of a second bash, and the work before each gate's own text filter.

## Measured cost

macOS, bash 3.2, plugin tree at `dee7b7e3`, payload `ls`, median of 11 runs per registration, two rounds, launched through the real registration. CPU in ms. "Skip" is a throwaway copy with the change below.

| Registration | Today | Skip |
|---|---|---|
| pre-commit-gate.sh | 23 | 7 |
| pre-pr-gate.sh | 22 | 7 |
| pre-merge-gate.sh | 20 | 7 |
| post-commit-consume-marker.sh | 14 | 7 |
| post-pr-consume-marker.sh | 14 | 7 |
| Sum of the five | 93 | 35 |
| All 18 Bash registrations | about 570 | about 510 |

So about 58 ms, or 10%, of the hook CPU of a plain command. Seven ms is the floor for this design: the launcher's bash, `env -i` and the wrapper's bash.

**How often it applies.** 395,468 real commands (187,714 Bash calls and 207,754 commands run from scripts, 21 days of local transcripts), rebuilt as whole hook payloads with the working directory, transcript path and tool output, and tested with the predicate below:

| Gate | Skipped |
|---|---|
| pre-commit | 97% |
| pre-pr | 97% |
| pre-merge | 98% |
| post-commit (86,778 calls with output) | 95% |
| post-pr (same) | 97% |

Weighted by these rates, the saving is about 55 ms per call.

**Other payloads** (CPU per gate, today and with the change): 14 KB without the words, 15–24 and 10. 1 MB without the words, 43–66 and 54–73, because bash reads 16 KB one byte at a time before it hands over. `git commit -m x`: no difference outside the noise for the gates that run.

## Change

Files:

- `hooks/gate-scripts/lib/sanitized-gate.sh`: the skip, in place of its last line `exec bash "$script"`.
- The five gate scripts: one comment each, next to the text filter. It names the wrapper's table and says that a new check above the line that reads stdin does not run on a skipped call. No code change.
- `docs/adr/0016-gate-env-containment.md`: an amendment (below).
- `.gate-integrity.lock`, and the tests under Tests.

`hooks.json`, `contained-launch.sh`, `sanitized-node.sh` and every other gate stay as they are. A gate that is not in the table is started exactly as today.

### Order in the wrapper

1. Trusted PATH, HOME, argument check, gate script exists (unchanged).
2. Look up the gate in the table. Not listed, or no `python3` on the trusted PATH: `exec bash "$script"`, as today. The `python3` test is there because the three review gates block every command when it is missing, and that must stay.
3. Read stdin with the same lines as `sanitized-node.sh`: `_READ_CAP=16384`, `_in=""; _read_rc=0`, and `LC_ALL=C IFS= read -r -d '' -n "$((_READ_CAP + 1))" _in || _read_rc=$?`. The initial 0 matters under `set -u`, because a read that stops at a NUL or at the cap succeeds and assigns nothing. The matching below runs in a function with `local LC_ALL=C`, so the gate's own locale is never touched.
4. Status above 1, or status 1 with nothing read: the input is empty or unreadable. Print a reason on stderr and exit 2.
5. Status 1 (end of input, at most 16,384 bytes, no NUL) and the skip condition holds: print nothing, exit 0.
6. Otherwise run the gate as a child and replay the bytes, with the pipeline from `sanitized-node.sh`: the bytes read, then one NUL if `read` stopped at a NUL, then `/bin/cat` for the rest. The pipeline runs under `set +e`, so both statuses can be read. The gate is started as `bash "$script"`, so its interpreter is the same as today. The wrapper exits with the gate's status, but an exit 0 counts only if the writer also ended with 0. Otherwise the wrapper prints one line with the writer's status on stderr and exits 2.

### Skip condition

All of these, on a payload that was read whole:

- It has no backslash followed by `u`, no `$'` and no `$\`. Those can spell a letter in another way. (`$\` is how JSON writes the start of a `$"` word.)
- At least one word group that the gate needs is absent:

| Gate | Needs all of |
|---|---|
| `pre-commit-gate.sh`, `post-commit-consume-marker.sh` | `git`, `commit` |
| `pre-pr-gate.sh`, `post-pr-consume-marker.sh` | `gh`, `pr`, and `create` or `new` |
| `pre-merge-gate.sh` | `gh`, `pr`, `merge` |

`git` and `gh` match in any letter case, the others exactly, as in the gates. Each word is tested on its own, so their order does not matter.

Each word is tested twice. First a plain glob (`*[gG][iI][tT]*`), which cannot fail: a word in one piece always starts the gate. Then a bash regular expression that allows any run of four characters between the letters: backslash, double quote, single quote and `n`. For `git`:

```bash
_q='[\"'"'"'n]*'
_git="[gG]${_q}[iI]${_q}[tT]"
_m=0; [[ "$_in" =~ $_git ]] || _m=$?
```

Status 0 means the word is there. Only status 1 means it is absent. Any other status (bash gives 2 for a bad pattern) starts the gate. All of this runs under `LC_ALL=C`: in a UTF-8 locale one invalid byte makes the match fail with status 1, and a `git commit` next to it would read as absent (reproduced on macOS). `env -i` already leaves the wrapper in the C locale; setting it here means the proof does not depend on the caller.

The first run in `new` leaves out `n`, because `n` is also the word's first letter and glibc is then quadratic. It matches the same strings: in any match, start at the last `n` before the `e`.

### Why this cannot allow something a gate would block on its content

Each listed gate already allows without parsing when its own filter finds a word missing (for a word in pieces, once its `sed` cleanup has run). The skip condition is stricter than each of those filters, so every skipped payload is one that the gate itself would have allowed:

- **Raw match.** Where the gate finds `git` as plain text, the expression finds it too, with empty runs.
- **Match after cleaning.** For `g''it`, `"g"it`, `g\it` and a word split by a backslash-newline, the gates remove the sequence backslash, backslash, backslash, `n` (an escaped backslash-newline in JSON), and then every remaining backslash and quote, and match again. If the cleaned text has `g`, `i`, `t` side by side, then in the original only removed characters lie between them, and each of those is one of the four characters in the run. Without `n` in the run, a word split by a backslash-newline would be missed.
- **Escapes.** The gates parse when they see backslash, `u00`, a digit 0–7 and a hex digit, or `$'` or `$\`. The skip refuses every backslash-`u`, and the same two dollar forms.
- **Payload shape.** The gates drop NUL bytes and trailing newlines when they read stdin. A payload with a NUL never skips, and newlines after the closing brace hold no word.
- **Tool name.** The skip ignores it. A payload that it skips is one the word filter allows, whatever the tool is.

### Rules for the code

- **No `${var//pattern/}` on the payload.** The first prototype removed quotes that way and took 12 s CPU on a 14 KB payload in bash 3.2. The hook timeouts are 5 s (the two PostToolUse hooks), 10 s, and 20 s for pre-merge. A PreToolUse gate that is killed on its timeout blocks the command, because its registration has `onFailure: "block"` (#1317); on Claude Code before 2.1.295 it lets the command through. Either way it must not happen. The regular expressions cost about 1 ms on 16 KB of the worst inputs tried, on macOS bash 3.2 and 5.3 and Linux bash 5.2: long runs of the first letters of each word, alone and followed by runs of `n` or backslashes. The one exception was `new` with `n` in its first run, 0.26 s on Linux, which is why that run leaves it out.
- **No text check before `env -i`.** See Alternatives, B.
- **A failure in the new code must block or start the gate.** A failed read or writer makes the wrapper exit 2. Any other non-zero end becomes 2 in the launcher, because all five registrations use the disposition `closed`; a test pins that. A failed match never counts as an absent word, as described above.
- **The read and replay are a second inline copy** of the block in `sanitized-node.sh`, because sourcing a shared file would cost time on every call. A parity test holds the read line and the NUL and `cat` replay equal in both files.

### Other caller

`scripts/dispatcher-commit-block.sh` also launches `pre-commit-gate.sh` through `contained-launch.sh closed` and this wrapper, and refuses the commit on any output or non-zero status. Its payload contains `git commit`, so it always takes the replay path.

### ADR 0016 amendment

The amendment of 2026-12-12 lets a JS gate allow without starting node. The new one extends it to the five shell gates above: the proof is the superset argument, the cost is a second copy of each gate's words, and the blocks given up are listed below. A PR that teaches one of these gates a new spelling must widen its row in the same PR.

## Intended behaviour changes

1. **A broken install.** The three review gates load `lib/resolve-repo-dir.sh` (pre-merge also `lib/head-commit-checks.sh`) before they read the payload, so a missing or corrupt library, or a syntax error in the gate script itself, blocks every Bash call today. After the change a call without the words is allowed by that gate, and a call with them still blocks. In the same way, a `sed` that fails no longer sends a payload without the words to the parser. The approved JS step gave up the same kind of block. Still blocked for every call: missing `python3`, missing gate script, missing wrapper.
2. **Empty or unreadable stdin, when `python3` is present.** The five gates allow an empty payload today. After the change it blocks (for the two PostToolUse hooks, exit 2 shows the reason and undoes nothing). The harness never sends an empty payload.

Nothing else changes: the gates print nothing on an allow today, and neither does the skip.

## Tests

New `tests/test-shell-gate-text-skip-1314.sh`. Through the launcher the wrapper always runs under `/bin/bash` (3.2 on macOS, 5.x on Linux CI). Cases 2 to 6 run a second time with the wrapper copy started directly by each other bash on the host, and the test prints the `BASH_VERSION` that ran. It uses a copy of the plugin tree in which each of the five gate scripts is wrapped by a shim that records its stdin and its start, and launches through `contained-launch.sh` with the arguments taken from `hooks.json`.

1. `ls`: exit 0, no output, **zero** gate starts, for each of the five. Fails on main. `no-verify-gate.sh` and every other unlisted gate: one start, as today.
2. For each row of the table, the full set of words, in both orders: one gate start. For the two PR gates that means `gh pr create` and `gh pr new`, each on its own. Zero starts when any one needed word is missing, and for the PR gates when both `create` and `new` are missing. A payload with both that loses only one of them still starts the gate.
3. Each word split by `''`, by `""`, by a backslash and by a backslash-newline, at each position, and `git` and `gh` in upper and mixed case: one start. The same words next to an invalid UTF-8 byte, with `LANG` and `LC_ALL` set to a UTF-8 locale and the wrapper run directly: one start.
4. A letter written as a backslash-`u` escape, a `$'` word and a `$"` word (in JSON, `$\"`): one start.
5. 16,384 bytes without the words skips; 16,385 bytes starts the gate. A NUL starts the gate. A pretty-printed payload, with newlines inside, skips.
6. Fidelity: for quotes, backslashes, `%`, non-ASCII text, trailing newlines, a NUL and more than 16 KB, the shim's stdin equals the bytes sent (`cmp`).
7. Gate status 0, 1 and 2 give launcher status 0, 2 and 2. A writer that dies after a prefix gives 2 and names the writer's status on stderr. Empty and unreadable stdin give 2 with a reason on stderr when `python3` is present.
8. No `python3`: the gate starts, and the three review gates block `ls` with their JSON decision and status 0, as today. The copy hides `python3`, and stubs `gh` where needed, by replacing the directory list in the wrapper's PATH loop, as `tests/test-passwd-home-trusted-path.sh` does. Missing gate script, missing wrapper: exit 2 on `ls`.
9. CPU time, for each gate: at 16,384 bytes, runs of every prefix of each of the gate's own words, alone and followed by runs of `n`, of backslashes and of `n` with a backslash, with the gate's other words present; and 1 MB. Each under 1 s.
10. All five registrations have the disposition `closed`, the three PreToolUse ones have `onFailure: "block"`, and the set of gates in the wrapper's table is exactly these five.
11. **Filter pin.** For each gate, everything the gate decides from the payload before its parser is pinned: the text from the line that reads stdin to the `esac` of its last text filter. That covers `_pf_all`, `_pf_create`, every `case` arm, and both filter blocks of `post-commit-consume-marker.sh`. The test compares that region with the text this design was proved against, and requires the expected number of filter blocks per gate (two for post-commit, one for the others). Any edit there fails until the wrapper's row is reviewed.
12. These parts equal those in `sanitized-node.sh`: the cap, the initial values, the read line, `_replay_nul` and the replay pipeline up to the program it feeds.

Mutation check, run by hand and recorded in the PR, each with the case that must fail:

| Mutation | Case |
|---|---|
| Drop the backslash-`u`, `$'` or `$\` test | 4 |
| Drop the read-status test | 5 |
| Drop `n`, a quote or the backslash from the run | 3 |
| Drop or add a word in the table | 2 |
| Drop `local LC_ALL=C` | 3 (invalid byte) |
| Treat status 2 of a match as absent, with an invalid pattern in one row | a word in pieces must start the gate |
| Replace the regular expression by one that never matches | a word in one piece must still start the gate, which proves the glob |
| Ignore the writer's status | 7 |
| Add a word to any gate's filter | 11 |

**Differential check**, `tests/test-shell-gate-text-skip-diff-1314.sh`. A fixed seed builds payloads from the gates' words, case variants, the four run characters, escapes, dollar forms, operators and filler. For each payload it evaluates the wrapper's skip condition and the gate's own filter (the region pinned by test 11), both taken from the shipped files and not retyped. The region runs in the harness with a marker after its end, so "allowed by the filter", "reached the parser" and "error" are three different results, and an error fails the test. For post-commit the harness replaces the one `source` line between the two filters with a no-op. Every skip must be a payload that the filter allows. The test needs a minimum count, per gate, of skips and of payloads that reach the parser, and for post-commit of payloads that each of the two filters allows, so it cannot pass on an empty corpus. Two fixed payloads, `git` alone and `git` in pieces, exercise the second filter. A generated sample also goes through the real registrations twice: with the shipped wrapper, and with a copy from the same checkout whose skip is removed. The two runs use the same absolute path, one after the other: a disposable repository that is restored from one snapshot in between, file times included, because the gates print the repository path in their messages. The payload's `cwd` and every command target lie inside it, and `gh` is stubbed. Status, stdout, stderr and the files under `.claude` must be equal after two clock values are normalized: `ts`, and `claimed_at` in the pre-merge claim. The sample must contain at least one denial that prints the path and one accepted skip claim. Every payload has a `tool_use_id`, because post-commit otherwise compares log times with the clock. Empty payloads are left out, since they differ on purpose.

Before the PR, two checks run by hand. The full comparison above runs with `main` as the other side. And the local transcript payloads go through the predicate-against-filter comparison **only**, which has no side effects. Raw transcript payloads never go through a registration: the PostToolUse hooks act on the payload's own `cwd`, so a replay could delete review markers in live repositories. The payloads are not committed, and only counts go into the PR.

Suites that must stay green: `test-gate-env-containment.sh`, `test-hook-exec-form-713.sh`, `test-validate-hooks-launch-form.sh`, `test-no-verify-gate-1439.sh`, `test-gate-prefilter-pieces-1287.sh`, `test-gate-prefilter-linear-1403.sh`, `test-gate-cmdword-fold-1284.sh`, `test-wrapper-home-1313.sh`, `test-passwd-home-trusted-path.sh`, `test-gate-interpreter-starts-1314.sh`, `test-dispatcher-commit-block.sh`, `test-gate-scan-ceiling-1109.sh`. An assertion that relies on a harmless command reaching one of the five gates gets a payload with the gate's words.

## Acceptance

- The tests pass on macOS bash 3.2 and on Linux.
- `python3 -I scripts/bench-hooks.py --base <main> --cand HEAD --out <file>` with 24 or more pairs, read from the report and not from the exit status. The bench demands a CPU saving on Edit and Write too, which this change cannot give, so exit 1 for that reason alone is expected. Required: for `bash_ls`, a median paired CPU saving of at least 40 ms and a confidence interval above zero; for `edit` and `write`, a CPU interval that is not wholly below zero (no regression); every wall verdict `pass`; and no validation failure of the candidate.
- `./scripts/gate-integrity.sh --check` and `npm run validate` pass.
- The PR lets five gates allow earlier, so it stops at green for the operator to merge.

## Alternatives

- **A. One group registration that starts only the gates a command needs.** It saves more, because it also drops the launches. It has to merge several gates' outputs and timeouts, so one fault reaches several gates. Not now.
- **B. The same check in `contained-launch.sh`, before `env -i`.** Measured at 3.3 ms per skipped gate instead of 7, about 18 ms more per call. Rejected as the default: all 21 contained registrations share that file, and it runs in the session's environment. `TMOUT`, which a committed settings file can set, gives `read` a timeout there. With `TMOUT=1` and a slow writer, bash 3.2 loses the bytes it had read and reports status 1, the same as an empty input. In a later prototype of B a mistake ended the launcher with status 1, which is not a block. The launcher is the last place that turns such a status into 2. In the wrapper the same mistake blocks.
- **C. One process or a daemon for every gate.** Rejected by the parent spec: one crash decides every gate, and a daemon adds a trust boundary.
- **The harness `if` filter.** Rejected by the parent spec for gates. Its documentation calls the filter best-effort.
- **A compiled launcher.** Needs builds per architecture and signing.
- **Enforcing in git hooks and GitHub rules instead.** Changes when and how a block appears, and needs setup on each host. A separate decision.
- **Moving each gate's own filter above its library load.** It keeps one copy of the words. But the two PostToolUse hooks already filter first and still cost 14 ms, so on its own it would save about 25 ms instead of 58. Adding a builtin read in place of `cat` and starting the gate with `bash -p` does better: a stub gate with only those steps cost 10 ms where the wrapper skip cost 5.7 and today's gate 18.8 (same run). So the best case is about half of this design's saving, for edits to five gates. It is the fallback if the second copy of the words proves hard to maintain.
- **Only removing the second bash start** (`bash -p` straight from the wrapper). Two of the gates re-start themselves with `-p`; this saves about 5 ms in total.

## Not in this step

- `no-verify-gate.sh`. The same skip would save about 5 ms per call after weighting (6 ms on 75–80% of calls). It also blocks incomplete payloads, so it would need a payload-shape check in the wrapper that no other gate needs. Not worth it.
- `post-merge-confirm-bypass.sh` (18 ms) also acts on a stale claim file when the command has no merge words, so words alone cannot decide it.
- `ref-ff-gate.sh` and `careful-guard.sh` (about 65 and 78 ms) start Python for every command. `ref-ff-gate.sh` states that a text filter was left out because a word can be split; the run expression covers splitting, but globs and variables in the command word need their own proof. This is the largest next candidate.
- `check-design-document.sh` and `pre-implementation-gate.sh` have no word to test for.
- The two `codex-nudge` hooks use another launch form. The JS gates already skip.

## Risks

- **A gate's words change and the table does not.** This would let the new spelling through. The filter pin (test 11) fails on any edit to a filter. The differential check alone would not notice a new word, because its payloads are built from today's words. The comments next to each filter name the table.
- **Read and replay are new in a shell gate.** They are the reviewed code from `sanitized-node.sh`. A failed read, a dying writer or any other failure blocks. A failed replay does not undo what a gate already did with the part it got, such as using up a skip file. Today the gates ignore the same read failure and allow.
- **The gate is now a child, not an `exec`.** When the harness kills a hook on its timeout, today's launcher already leaves the wrapper as a child, so the shape of that failure does not change. A gate that ends before reading its input can make the writer fail, which turns its allow into a block. All five read stdin before they allow.
- **Two gates time themselves from their own start.** pre-pr (7 s of 10) and the advisory Codex check in pre-merge (a 4 s margin of 20) do not count the launcher and the wrapper today, and will not count the prefix read. That read is at most 16 KB and costs under 5 ms once the harness has written the payload.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
