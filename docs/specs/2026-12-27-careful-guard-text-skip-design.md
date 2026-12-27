# careful-guard ends before Python when its words are absent (#1314, step 2)

Related: `docs/specs/2026-12-25-shell-gate-text-skip-design.md` (the same idea for five other gates), ADR 0050 amendment 2026-12-26 (the same shape inside `ref-ff-gate.sh`). Issue #1314. Linear CHR-24.

**This loosens a warning.** The operator decides whether to build it. This document changes no gate.

## Goal

Do not start Python for a Bash command that holds none of the text `careful-guard.sh` looks for. Some warnings are given up. They are listed below.

## Measured

macOS, bash 3.2, tree at `f7faef99`. "Real commands" are the 162,883 distinct Bash commands (244,926 calls) in this machine's local transcripts. Only counts are recorded here.

**CPU per call** in ms, whole registration, median of 40 runs in random order, auto mode. "Gate" is a throwaway copy with the change below. "Wrapper" is the same filter in `sanitized-gate.sh`.

| Command | Today | Gate | Wrapper |
|---|---|---|---|
| `ls -la src` | 51 | 11 | 7 |
| `git status && git log` | 51 | 11 | 7 |
| short Python here-document | 53 | 11 | 7 |
| `rm -rf node_modules` (not skipped) | 52 | 49 | 53 |

**How often it applies:** 94.1% of 20,000 calls drawn from the real commands and rebuilt as hook payloads. That is about 38 ms saved per average Bash call.

**Most truncate and SQL warnings name no `truncate`.** The scanner raises one on 309 calls. Only 3 of those calls hold the word, whole or split. The rest come from ordinary text that the scanner cannot read as a command name, such as `log-$(basename x)` or a lone `*`, and it then warns to be safe.

**In auto mode the warning takes effect.** Lines 28 to 39 of `careful-guard.sh` record that auto mode discarded a hook's `ask` (July 2026). That is no longer so. Probe on Claude Code 2.1.358, 2026-12-27, two fresh `claude -p --permission-mode auto` sessions: `echo 'probe only: drop table …'` was denied with this guard's reason, and the same `echo` without the phrase ran. A `-p` run has nobody to ask, so an `ask` that counts ends as a denial. The hooks reference agrees: an `ask` in auto mode "normally sends the tool call to the permission prompt". 99.7% of the calls whose mode the transcripts record ran in auto mode. The counts above are warnings raised, not prompts seen.

## Change

Files: `hooks/gate-scripts/careful-guard.sh`, `.gate-integrity.lock`, a new ADR for this guard, tests. The wrapper, `hooks.json` and the scanner do not change.

At the top of the guard, in place of `INPUT=$(cat)`:

1. Read at most 16,385 bytes with the `read` builtin, as `sanitized-gate.sh` does.
2. If the read reached the end of input (status 1) with at least one byte, the payload is whole. When `python3` exists and no row below matches, print `{}` and exit 0. Otherwise go on as today with the bytes read.
3. If the payload is not whole, append the rest with `$(cat)` and go on as today. That covers a payload over 16 KB, one with a NUL, and an empty one.

The `read` line and its initial values (`INPUT=""`, `_read_rc=0`) are copied from the wrapper. The values are needed because a read that stops at a NUL or at the limit sets no status. Its replay code is not needed, because the guard keeps the payload in a variable. Without `python3` there is no filter, so the grep fallbacks see every command as today.

The guard goes on when the raw payload matches **any** row:

| # | Text | Why |
|---|---|---|
| 1 | backslash-`u`, `$'`, `$\` | a letter can be written another way. `$\` is how JSON writes the start of `$"…"` |
| 2 | `truncate`, anywhere | coreutils and SQL |
| 3 | `rm` as a word | recursive delete |
| 4 | at the start of a word, `r` or the first 1 to 7 letters of `truncate`, then an opening character | `r?`, `tr*`, `r$@m`, `t$(x)e` |
| 5 | a closing character, then `m` or the last 1 to 7 letters of `truncate` at the end of a word | `?m`, `{x,r}m`, `*cate` |
| 6 | `drop`, and `table` or `database` | SQL DROP |
| 7 | `git`, and `push`, `reset`, `checkout`, `restore` or `clean` | the four git patterns |

- **Opening characters:** dollar, backtick, star, question mark, `[`, `{`, `@`, `+`, `!`. **Closing characters:** star, question mark, `]`, `)`, `}`, backtick. A backslash is in neither set.
- **Split:** in rows 2 to 5, any run of backslash, either quote, `n` and `N` may stand between two letters, and between a letter and the opening or closing character. The `n` is there for a line continuation, which JSON writes as three backslashes and `n`. The capital is there so that `TRU`, a line continuation and `NCATE` match. The run directly before the letter `n` leaves out `n` and `N`, as in `ref-ff-gate.sh`. It matches the same text, because the letter itself takes the first `n` of a run and the next run takes the others.
- **A word starts** at the start of the text, after a character that is not a letter, digit or underscore, after a JSON escape (`\n`, `\r`, `\t`, `\b`, `\f`), after dollar and one digit, after backslash and underscore (a separator inside `env -S`), or after a capital `S` (`env -Srm`).
- **A word ends** at the end of the text, or before a character that is not a letter, digit or underscore.
- **Case:** rows 2 to 6 ignore it. Row 7 is lower case, like the greps it stands for.
- Rows 1, 6 and 7 are plain globs. Rows 2 to 5 are one regular expression. All run under `LC_ALL=C`. Only match status 1 means "absent". A pattern error goes on to the scanner.

## What stays the same

- A command that holds `truncate`, or `rm` as a word, plain or split by quotes, backslashes or a line continuation, reaches the scanner.
- A command that the DROP or git patterns can match reaches them: their greps need the literal words of rows 6 and 7.
- The guard still allows on its own errors and still prints `{}` when it allows.

## What is given up

**The rule:** a command goes silent when none of rows 1 to 7 matches. For a name that is not written out, a warning is kept only if a prefix of it stands directly before an opening character, or a suffix directly after a closing one. These warn today and would not:

- **No letters at all:** `/bin/* -rf /etc`, or `docs/*` as a command.
- **Letters only inside brackets:** `/usr/bin/[t][r][u][n][c][a][t][e] -s 0 f`.
- **A construct at both ends:** `/usr/bin/?runcat? -s 0 f`, `psql -c "?RUNCAT? users"`.
- **Both halves inside constructs:** `{r,x}{m,y} -rf /etc`, `[r]$@m -rf /etc`.
- **`find` supplies the program:** `find /usr/bin -type f -exec {} -s 0 f \;`.
- **Substitutions more than six deep**, which warn because the scanner stops reading, and other text it cannot read: more than 256 brace forms, a parser error, the 3 s limit, or a library that fails to load. All only when no row matches.
- **Extended globs with no letter beside them:** `!(foo) -rf /etc`.
- **Ordinary words joined to a substitution:** `log-$(basename x)`. This is the common false warning.
- **A launcher under another name:** `hash -p /usr/bin/env e; e echo hi`, `eval "sudo ls"`.
- **A `python3` that exists but cannot start:** the fallback grep then warns on words that only contain `rm`, such as `confirm -rf x`.

The rows read the whole payload, so a working directory named `truncate` keeps every warning. The examples assume that nothing else in the payload matches.

A name held in a variable (`$x -rf /etc`) or decoded at run time is mostly not caught today either.

**Evidence**

- **Existing tests:** 12 expected warnings go silent in the prototype. In `test-careful-guard-truncate-context.sh`: bare glob at command position, unquoted glob at command position, case pattern split by newline, character class spells a name, computed find operator, name inside an earlier action, wrapper in front of find, find -regex beside a -name, find with no name predicate, find comma operator. In `test-careful-guard-truncation.sh`: the two deep substitution cases.
- **Real commands:** 222 of the 3,320 calls that warn go silent (188 distinct commands): 221 with a truncate or SQL warning, and 1 with an `rm` warning, which is a read-only search over ssh. None holds `truncate`, or `rm` as a word, whole or split. All 188 were searched by script for other ways to delete (`-delete`, `--delete`, `unlink`, `mv`, `dd`, `shred`, `clean` and others) and for the files they write. None deletes anything. The only `--delete` is an `rsync` dry run. The writes go to scratch and temporary files.

The guard protects against a mistake, not against someone hiding a command. Nobody writes these forms by mistake.

## Alternatives

- **The same filter in `sanitized-gate.sh`.** 4 ms cheaper. It changes a wrapper that all shell gates share, keeps the words in a second file, needs the "exactly five gates skip" tests changed, and makes a failed read block (exit 2) on a guard that allows on errors. Rejected.
- **Inside Python, after the parse.** Saves 8 ms instead of 40. Rejected.
- **Without rows 4 and 5.** Simpler, and would skip a little more. But 72 existing test warnings go silent instead of 12, among them `r?` and `tr*cate`. Rejected.
- **No warning given up.** Every glob, brace and substitution would start the scanner. That skips 70% and keeps every false warning.
- **Make the scanner itself less eager.** This could remove most of the truncate and SQL warnings that remain: 70 of the 291 calls that have no `rm` warning. It saves no CPU and changes the scanner. Not in this step.
- **The `if` condition of a Claude Code hook.** It takes permission rules, which cannot say "this word anywhere, split or not". The parent design rejected it as best effort.
- **End early in auto mode.** Would be right only if `ask` were discarded there. The probe says it is not. Rejected.

## Tests

- **Rows:** each row starts Python, and plain commands do not. For rows 2 to 5: plain, split by each kind of run, lower and mixed case, on a second line, after dollar and a digit, after `-S`, and after `\_` for `rm`, `r?` and `tr*`. A line continuation on both sides of the `n` of `truncate`, in both cases. `$"r"$"m" -rf /etc`, in both forms of `tool_input`. Word ends: `rm` followed by a tab, by `>`, by `""` and by `)`.
- **Given up:** the 12 cases above and one example per bullet are pinned as silent, by name. They use the strict `verdict` of `tests/lib/careful-guard-harness.sh` (exit 0 and exactly `{}`) and assert zero Python starts. The helper in `test-careful-guard-truncation.sh` reads a crash as "allow", so its two cases move or change helper. All other cases in the careful-guard suites keep their expected answer. They call the guard directly, so they run through the filter.
- **Python starts:** `test-careful-guard-one-start-1314.sh` expects one start for a plain command and for an empty one. Its three "a plain command" cases and "no command at all" (`{}`) become zero starts. `test-gate-interpreter-starts-1314.sh` expects one start for `ls -la`, which becomes zero. The first suite gains a benign command that matches a row and still starts Python once.
- **Control for new patterns:** a hash pins everything after the filter to the end of the file, without comments and blank lines: the embedded scanner and all the bash that follows. A change there fails until someone checks the rows and updates the hash. The test proves that a changed fallback pattern fails it. The command splitter in `gitcmd_detect.py` is not pinned. The fixtures cover it.
- **Differential:** the careful-guard suites call the guard directly, so each fixture's expected answer already runs through the filter. A seeded generator also splits `rm` and `truncate` at every position, in mixed case, by quotes, backslashes, line continuations and empty `$""`, and writes DROP and the git commands with varied spaces. None of 24,000 may be skipped.
- **Input shapes:** a benign payload of 16,384 bytes skips and a matching one scans. 16,385 bytes, a raw NUL, an invalid UTF-8 byte beside `rm`, empty input and a pattern error all go on as today. With no `python3` on the PATH, `confirm -rf x` still warns.
- **Worst case at 16 KB:** long runs of `n`, of `N`, of backslashes and of quotes, and repeated prefixes and suffixes. Under 1 s for the filter, with the shell start, on macOS bash 3.2 and on Linux bash. The prototype's slowest was 32 ms on macOS, with the shell start.

## Acceptance

- `ls` through the real registration costs at most 15 ms CPU on this machine.
- Replay of the real commands: no silenced command holds `truncate`, or `rm` as a word, whole or split. Lost warnings are counted and their causes listed.
- The careful-guard suites pass, with only the changes named under Tests.
- The worst-case test passes on Linux.
- `./scripts/gate-integrity.sh --check` and `npm run validate` pass.
- The new ADR records the rule and the list of what is given up.
- The header of `careful-guard.sh` marks the July table as history, with its date, and states the December result with its version. Its conclusion that asking and standing down are the same in auto mode is removed, and so is the sentence after it, which says the stand-down skips the scanner.

## Risks

- **A new pattern without a row never runs.** The hash pin is the control. It says that something changed, not what to do.
- **Numbers from one machine and one operator.** Another user's commands may skip less often. That changes the saving, not what is given up.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
