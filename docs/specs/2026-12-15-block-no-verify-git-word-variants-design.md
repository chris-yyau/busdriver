# block-no-verify: re-cased git command words (#1415)

## Problem

`scripts/hooks/block-no-verify.js` finds the program word with `input.indexOf('git', pos)` in `findGit`, so the word must be lowercase. macOS's default file system ignores case, so `GIT`, `Git` and `/usr/bin/GIT` all run git there and bypass the hook. Hook exit codes below are measured on c46b3fc8; "After" is the prototype of this design.

| Command (`NV` is the no-verify flag) | Today | After |
|---|---|---|
| `git commit NV` | 2 | 2 |
| `GIT commit NV`, `Git …`, `gIt …`, `/usr/bin/GIT …`, `GIT push NV` | 0 | 2 |
| `bash -c "GIT commit NV"`, `x=$(GIT commit NV -m a)`, `# it's fine<LF>GIT commit NV` | 0 | 2 (the lowercase spellings are 2 today) |
| `GIT -c core.hooksPath=/tmp commit`, `GIT -c core.HOOKSPATH=/x commit`, `GIT"-c" core.hooksPath=/tmp commit` | 0 | 2 (the lowercase spellings are 2 today) |
| `x=$(GIT commit NV)` (long flag glued to `)`) | 0 | 0, as lowercase today (#1435) |
| `echo "GIT push" && GIT commit NV` | 0 | 0, as lowercase today (#1439) |
| Split spellings: `g""it …`, `g\it …`, `gi''t …`, `"git" …`, `g"it" …`, `git\<LF> commit NV` | 0 | 0, out of scope (#1440) |

## Contract

Both rules are floors.

1. **If the plain spelling of a command is blocked today, the command is blocked.**
   - **Plain spelling** is the command with every run of the letters g, i, t, in any letter case, written `git`: `input.replace(/git/gi, 'git')`. The rule is syntactic. It counts every such run wherever it sits, inside quotes or not, and whether or not the shell would run it.
   - **Re-cased** means only the case of those letters differs. Quote and backslash splits (`g""it`, `g\it`) are not covered (#1440).
2. **Nothing blocked today becomes allowed.**

The hook blocks exactly the union of the two floors (section 1), so there is no block beyond them. The rules do not conflict:

- **A command blocked today stays blocked**, whatever its plain spelling does. For example, `echo "GIT push" && git commit NV` stays blocked.
- **A command whose plain spelling is allowed may stay allowed.** For example, `echo "GIT push" && GIT commit NV` stays allowed, as `echo "git push" && git commit NV` is today (#1439).

## Design

### 1. Hook: today's check, then the same check on the plain spelling

No existing line of detection changes. One function is added, and `run()` and the stdin fallback call it instead of `checkCommand`:

```js
// Every run of the letters g, i, t in any case (#1415). Non-unicode /i folds only ASCII here.
const GIT_WORD = /git/gi;

// Today's check first, unchanged, so nothing it blocks is ever allowed. Then the same check on
// the plain spelling (every git word lowercase): GIT, Git and /usr/bin/GIT run git on a
// case-insensitive file system (#1415). The copy has the same length, so offsets agree.
function checkCommandAll(input) {
  const result = checkCommand(input);
  if (result.blocked) return result;
  const plain = input.replace(GIT_WORD, 'git');
  return plain === input ? result : checkCommand(plain);
}
```

- **Rule 2 holds by construction.** The first call is today's code on the command itself, and a block returns before any new code runs.
- **Rule 1 holds by construction.** The second call is today's code on exactly the string the contract calls the plain spelling. Nothing has to be argued about which candidates a wider matcher sees.
- **The copy keeps every offset.** Each replacement swaps three ASCII letters for three ASCII letters. Without the `u` flag, `/i` does not fold a non-ASCII character to an ASCII letter (ECMAScript Canonicalize keeps the character when its upper case is ASCII and it is not), so `ı` (dotless i) and the Kelvin sign do not match. `.exe` needs nothing new, because `findGit` already compares it case-insensitively.
- **The second call runs only when the copy differs.** That includes names such as `GITHUB_TOKEN`, `GIT_DIR`, `DIGIT` and `LEGIT`, which pay a second check for nothing. A command whose g-i-t runs are all lowercase pays one regex replace more than today.
- **The stdin fallback.** Its `checkCommand(command)` call becomes `checkCommandAll(command)`. It keeps writing the raw input to stdout on allow. Oversized direct input is out of the contract: that path already allows a lowercase payload whose flag lies past `MAX_STDIN`, while the registered path (`run-with-flags.js` `enforceTruncation`) fails closed.

**Why not other shapes (decided).**

- **A case-insensitive `findGit` in place** changes which candidates today's check sees. A quoted decoy then moves the resume point and hides a later real commit: `echo "GIT push" && git commit NV` went from 2 to 0 in draft 1.
- **A second matcher over a wider word** (`/g["'\\]*i["'\\]*t/gi`, drafts 2 to 5, which also took quote and backslash splits) failed review. Text inside quoted data that only looks like a split word (`echo "g'it push"`) moved its resume point, so `echo "g'it push" && g''it commit -n` was allowed while its plain form is blocked. Each round found a new shape of this, because the hook keeps no quote state. Splits move to #1440, on a quote-aware parser.
- **The same pass with a case-insensitive word matcher** (`findGit` on `/git/gi` as a second pass) gives the same verdicts as the copy on the fuzz below. But its equivalence to the plain spelling has to be argued step by step (subcommand search, option parsing, `--git-dir`), while the copy is the plain spelling.
- **Rewriting the hook on `scripts/lib/shell-split.js`** is the right base for #1439 and #1440. It is a larger change to a security gate, and re-cased words do not need it.

**Measured on the prototype.** 100,000 commands generated from atoms that include the reviewers' attack shapes: quoted `#` strings, `&&` plus newline, quoted decoys (`echo "@ push" &&`, `echo "g'it push" &&`, `echo "g"it push" &&`, `echo "g\it push" &&`), glued quoted options (`"@""-c"`, `@"-c"`), `bash -c`, `x=$(…)`, `$(`, backticks, continuations, hooksPath overrides and commit messages that hold a git command. `@` is a placeholder for the git word. The plain command (every `@` spelled `git`) went through the old hook; a variant, with each `@` drawn from `git`, `GIT`, `Git`, `gIt` and `giT`, went through both hooks.

| Plain blocked | Rule 2 misses | Rule 1 misses | Blocks beyond both floors |
|---|---|---|---|
| 50,755 | 0 | 0 | 0 |

**Hand-checked.** Every command in the verdict-table test below gives its expected exit code on the prototype, and the old hook gives 0 on exactly the rows this change blocks.

**Blocks that do not run git (fail closed, required by rule 1).** These carry over today's quote-unaware matching to the re-cased forms:

- **On a case-sensitive file system** (Linux), `GIT` is not git, so `GIT commit NV` is blocked though it would fail with "command not found".
- **`GIT"-c" core.hooksPath=/tmp commit`.** Its program word is `GIT-c`. `git"-c" …` is blocked today.
- **`GIT.exe`.** It runs only where a `git.exe` exists.
- **`echo GIT commit NV`.** `echo git commit NV` is blocked today.

**Runs git; the flag is message text.** `"git" commit -m "docs: GIT commit NV is blocked"` goes from 0 to 2. Its plain spelling `"git" commit -m "docs: git commit NV is blocked"` is already 2 today: the quoted `"git"` yields no subcommand, so the check moves on to the command inside the message. After an unquoted `git`, the same message stays allowed (0 old and new).

### 2. Wrapper row: no change

`sanitized-node.sh` skips node for this hook only when the payload has no `[gG][iI][tT]`, its read completed, and it holds no `\u` escape. Every re-cased git word matches `[gG][iI][tT]`, raw or JSON-encoded, and a JSON `\u0047`-style spelling starts node through the `\u` rule. The existing differential in `__tests__/js-gate-skip-literals.test.ts` (the hook never blocks a payload the wrapper skips) covers the row against the new hook once the new ATOMS below are added.

### 3. Time in the hook

The second check costs what today's check costs on the plain spelling, so a command costs at most today's time on itself plus today's time on its plain spelling. The subcommand search is superlinear in repeated git words (#1437), so this matters for long crafted payloads. Measured on the prototype, `N` copies of `git status commit ` followed by `GIT commit NV` (timings vary about 2x between runs on a loaded machine):

| N | Plain form, today | Mixed form, today | Mixed form, new |
|---|---|---|---|
| 100 | 82 ms (blocked) | 65 ms (allowed) | 126 ms (blocked) |
| 200 | 426 ms | 436 ms | 927 ms |
| 400 | 4,034 ms | 4,767 ms | 7,409 ms |

- **Rule 1 holds within the hook deadline.** `hooks/hooks.json` sets no timeout on this entry, and a hook killed at the harness default lets the command through. A crafted mixed payload whose plain form takes more than about half the deadline today can therefore be killed and allowed. Its lowercase form already fails open the same way near the full deadline. #1437 (a fail-closed bound on the search) removes this for all spellings and is the next item after this one.
- **Allowed payloads with a non-lowercase g-i-t run** (`GITHUB_TOKEN=x ` plus 400 decoys) take about twice today's time. They stay allowed, so this is latency only.
- **Short commands** are unaffected: one regex replace over the command.

### 4. Docs

- **block-no-verify.js comment.** The comment above `findGit` (lines 304–309) says `run()` also checks the plain spelling (#1415), and keeps the note that a spelling without the letters g, i, t needs its `_need` row changed (#1440).
- **ADR 0016, #1314 amendment.** No change: the block-no-verify row stays `[gG][iI][tT]`.

## Tests

The "Blocked" rows below and the new stdin case fail without the change. The "Allowed" and gap rows pin today's behaviour, so a later fix or regression shows up.

- **New `__tests__/block-no-verify-git-word-1415.test.ts`.** A table of commands with their expected exit code, run through `run()`:
  - **Blocked (2):** every Problem-table row whose "After" is 2; `GIT push NV`; `GIT_DIR=x GIT commit -n`; `GIT.exe commit NV`; `GIT.EXE commit -n`; `GIT"-C" . commit NV`; `GIT"--no-pager" commit NV`; `echo GIT commit NV`; `echo "g'it push" && GIT commit -n`; `"git" commit -m "docs: GIT commit NV is blocked"`.
  - **Blocked, pinning rule 2 (today's decoy blocks):** `echo "GIT push" && git commit NV`, `echo 'GIT push' && git commit NV`, `echo "GIT push" && git -c core.hooksPath=/x commit`, `git"-c" core.hooksPath=/tmp commit`.
  - **Allowed (0):** `git status`, `GIT status`, `GIT_DIR=x git status`, `GITHUB_TOKEN=x gh pr list`, `echo digit commit NV`, `LEGIT commit NV`, `git-lfs commit NV`, `# GIT commit NV`, `GIT commit -m "NV"`, `git commit -m "docs: GIT commit NV is blocked"`, `GIT log NV`.
  - **Allowed, recording the remaining gaps:** `x=$(GIT commit NV)` (#1435); `GIT com""mit NV` (#1438); `echo "git push" && git commit NV` and `echo "GIT push" && GIT commit NV` (#1439); `g""it commit NV`, `g\it commit NV`, `"git" commit NV` and `git\<LF> commit NV` (#1440).
  - **Rule 1 as a property.** A seeded generator builds commands from the fuzz atoms above with each git word re-cased at random, and asserts that whenever `run(plain)` is 2, `run(variant)` is 2. 2,000 commands keep it fast.
- **`__tests__/js-gate-skip-literals.test.ts`.** New ATOMS `/usr/bin/GIT `, `gIt ` and `GIT.EXE ` (`GIT ` and `Git ` are already there), so the differential and the real-wrapper agreement test cover re-cased words against the new hook. A pin asserts the `GIT_WORD` source and that `run()` calls `checkCommandAll`.
- **`tests/test-js-gate-skip-node.sh`.** Through the real wrapper under each bash: `GIT commit NV` starts node and exits 2, as JSON and as plain text.
- **Direct stdin path.** One case runs `node scripts/hooks/block-no-verify.js` with `GIT commit NV` on stdin and expects exit 2, and one with `GIT status` expects exit 0 with the input echoed on stdout.
- **One-off differential.** The 100,000-command run above, rerun on the final code, with the numbers in the PR body.

## Out of scope (filed)

- **#1435.** The long no-verify flag glued to `)` or a backtick.
- **#1436.** `pre-bash-dev-server-block.js` has the same re-cased and split gap.
- **#1437.** The subcommand search is superlinear, which can lead to a fail-open by hook timeout (section 3).
- **#1438.** Split subcommands (`com""mit`) and expansion splits (`g$''it`, `g${x}it`).
- **#1439.** The resume point desyncs after a quoted decoy, as in `echo "git push" && git commit NV`.
- **#1440.** Quote and backslash splits of the git word (`g""it`, `g\it`, `gi''t`), unbalanced quotes around it (`"git"`, `g"it"`, `git""`), escaped quotes in a nested shell, and line continuations inside or after it. These need quote state, and the wrapper row must widen with them.
- **Not filed.** Re-cased subcommands on APFS (related to #1432).

## Verification

`npm run validate`, the three test files above, the related wrapper suites, `./scripts/gate-integrity.sh --update` then `--check`, and the full vitest run on UM.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
