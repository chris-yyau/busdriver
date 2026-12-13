# config-protection: allow without starting node when no protected name can match (#1314)

Status: proposed. Extends the #1314 step 1 design (`docs/specs/2026-12-12-js-gate-skip-node-design.md`, ADR 0016 amendment of 2026-12-12), which listed this as a follow-up.

## Problem

Every Edit, Write and MultiEdit call runs `config-protection` through `sanitized-node.sh`. The wrapper starts node twice (`node --check`, then the runner), about 100 ms CPU per call on a Mac. The hook blocks only an edit of an existing linter or formatter config, which almost no call is.

Measured on the last 300 sessions of local transcripts (12,331 Edit/Write/MultiEdit calls, payloads rebuilt with the harness's fields and raw UTF-8):

| Payload | Calls |
|---|---|
| Under 16 KB, none of the literals below, no backslash-u escape | 10,105 (82%) |
| Over the 16 KB read cap | 1,448 (12%) |
| Contains a literal | 651 (5%) |
| Contains a backslash-u escape | 127 (1%) |

If the harness escaped non-ASCII text as backslash-u, the first row would fall to 64%; those calls take the node path.

## Change

1. `_need` in `hooks/gate-scripts/lib/sanitized-node.sh` becomes a list of globs instead of one glob. It starts as `_need=()` at both places it is initialised today (the table and the no-node branch). The existing rows become one-element lists, `_need=('[gG][iI][tT]')` and `_need=('[dD][eE][vV]')`, so their behaviour does not change. Both step-1 sites that test `[[ -n "$_need" ]]` today, the read-and-skip block and the replay block, change to the same predicate, `(( ${#_need[@]} > 0 ))`, so a payload that was read is always the payload that is replayed, whatever the row holds (`${#_need[@]}` is allowed by bash 3.2 under `set -u`; the list is expanded only when non-empty). A call is skipped only if the read finished under the cap, the payload has no backslash-u, and no element matches: a loop runs `[[ "$_in" == *$_w* ]]` for each element and stops at the first match. Glob matching has no error status, so no row can turn into a skip by failing to compile; an empty element matches every payload and so sends every call to node.
2. A new row for `scripts/hooks/config-protection.js`: `_need=(eslint prettier biome.json ruff.toml .shellcheckrc .stylelintrc .markdownlint)`, lower case, matching the hook's case-sensitive comparison. Each element is a substring of every protected name of its tool (the `.` is literal in a glob), and the narrower last five make fewer ordinary paths take the node path. It applies only in the closed disposition, like the others; config-protection is registered closed in `hooks/hooks.json`.
3. `scripts/hooks/config-protection.js`: the stdin-reading block at the bottom (lines 163-191) is wrapped in `if (require.main === module)`, as `block-no-verify.js` and `pre-bash-dev-server-block.js` already do, so the test can load the module in-process; `PROTECTED_FILES` is exported next to `run`; and a one-line comment beside `PROTECTED_FILES` names the wrapper row that must cover every name. `run-with-flags.js` reads only `.run`, and running the file directly behaves as before.
4. `docs/adr/0016-gate-env-containment.md`: the 2026-12-12 amendment gains config-protection (see Accepted change). Its wording that the literal matches "in any letter case" and its "both closed gates" become per-row statements: the git and dev rows match in any letter case, the config-protection row in lower case only.
5. `.gate-integrity.lock` pins the wrapper and the hook; it is regenerated with `./scripts/gate-integrity.sh --update`.

Everything else is step 1 unchanged: the 16,384-byte read cap, the no-node check, the read-failure block, the backslash-u condition, and the replay of the read bytes when node does run.

Alternatives: the parent spec's Alternatives section (perl pre-filter, porting the gate) applies unchanged. Folding the check into an existing shell gate was not chosen: config-protection keeps its own registration and launch form, and one gate per concern keeps the ADR 0016 containment list unchanged. ERE was also considered and rejected: `[[ =~ ]]` returns 2 on a pattern that does not compile, which a negated test reads as a skip, and it adds a second pattern syntax for what is a list of fixed words.

## Why a skipped payload cannot be one the hook blocks

`run()` blocks in two places only:

- `options.truncated`: set by the runner for a payload over 1 MiB. Such a payload exceeds the read cap and takes the node path.
- `PROTECTED_FILES.has(path.basename(filePath))`, where `filePath` is `tool_input.file_path` or `tool_input.file`. The `Set` match is exact and case-sensitive. Every later block (the unresolvable relative path, the existing file) is behind this test.

Every name in `PROTECTED_FILES` contains one of the seven row elements (below, "the literals"), in lower case. The basename is a substring of a string the hook got from `JSON.parse` of the payload. JSON spells a letter either as itself or as a backslash-u escape; every other escape decodes to a quote, a slash, a backslash or a control character. So with no backslash-u escape, a run of letters in a decoded string is also a run of letters in the raw payload, and a payload with none of the literals cannot name a protected file.

Other payloads: `parseInput` returns `{}` for blank input or a JSON.parse failure, and the hook allows. Any other JSON value (null, an array, a number, a string) is returned unchanged and allows, because `tool_input` is read through optional chaining.

The one allow the proof does not cover is a crash: see Accepted change.

## Accepted change

The ADR 0016 amendment (#1314, 2026-12-12) gains config-protection, with the same split:

- **Blocks given up.** (a) A crash payload: the value `file_path || file` selects is a truthy non-string (a non-zero number, `true`, an object or an array) makes `path.basename` throw; the runner turns the throw into exit 2 under `--fail-closed`, so such a call blocks today. If the payload has none of the literals, it is now skipped and allowed. The harness's tool schema sends a string for both fields, so only a malformed payload reaches this, and such a payload names no file. (b) As for the other two rows, a broken node or runner no longer blocks a call that is skipped.
- **Blocks gained.** An empty or unreadable payload now blocks in config-protection. Today `parseInput('')` returns `{}` and the hook allows.
- **Unchanged.** With no executable `node`, no runner or no hook script, every call blocks. A payload over the cap, or with a literal or a backslash-u escape, runs the hook as today.

## Cost

A payload over 16 KB, or one that contains a literal or a backslash-u escape, still starts node and now also pays the bash read of up to 16,385 bytes plus the replay (`printf`, a subshell and `cat`). Step 1 measured about 5.7 ms CPU for a whole bash process reading 16 KB; that is the read alone, and the replay adds to it. That is 18% of calls by the table above; the 82% that skip each save about 95 ms. The 82% is an average over the measured projects: in a project whose path contains one of the literals (a checkout of eslint, prettier, biome or ruff), every payload carries the literal in `cwd` and `file_path`, so every call takes the node path and pays the read. That costs speed only; the proof does not change.

Benchmark acceptance is read from the `--out` report of `scripts/bench-hooks.py` (base = main, candidate = this branch, on this Mac), not from its exit status. The report must have no `invalid` key and no warm-up or candidate-validation failure, and every wall-time verdict must pass. The CPU verdicts for `bash_ls` and `write` are expected to fail and may (this change does not touch Bash calls, and `write` is over the cap); every other CPU verdict must pass. The statistic is the median, over non-warm-up attempts, of the paired base-minus-candidate difference of `per_reg['pre:config-protection.js']` CPU in ms: on the `edit` fixture it must be at least 50 ms (a saving); on `write` (about 40 KB) it must be at least -15 ms (a cost of at most 15 ms, a budget rather than a measured figure). The harness feeds stdin from a file, so the write figure is a lower bound for a piped payload. Other hooks must stay within run-to-run noise.

## Tests

- `__tests__/js-gate-skip-literals.test.ts`:
  - config-protection joins the gate list with its own generator. It builds Write, Edit and MultiEdit payloads whose `file_path` and `file` are assembled from pieces: every protected name, near misses (`eslintrc`, `.Eslintrc`, `prettier.config.ts`), directories, `..`, separators, quotes, backslashes, backslash-u spellings of letters, non-string values, and other text; some payloads are plain text, malformed JSON or empty.
  - The generator also spells every protected name in mixed case (`.ESLintrc.json`, `Biome.json`). On a case-insensitive file system this makes a later case fold in the hook show up as a skipped block; on a case-sensitive one (Linux CI) the source pin below is what catches it.
  - The payload `cwd` is a temporary directory in which every protected name exists as a file; the test asserts its path contains none of the seven literals. A block is defined as the hook's exit 2. The corpus must contain more than 500 blocks that come from an exact protected basename resolving to a planted file, and more than 500 skips. Every payload the wrapper's rule would skip must be an allow, except the crash payloads named under Accepted change, which the test lists and asserts separately. The temporary directory lives until the real-wrapper comparison has finished.
  - Pins: the test iterates the exported `PROTECTED_FILES` and fails if any name contains no element of the wrapper's config-protection row (parsed from `sanitized-node.sh`). A source pin matches `run()` from the `filePath` selection through the comparison (today's lines 124-129, ending `const basename = path.basename(filePath);` and `if (!PROTECTED_FILES.has(basename)) return { exitCode: 0 };`) as one regex, and asserts `run()` has exactly three `exitCode: 2` returns (the truncated guard, the unresolvable relative path, the existing file), so a change to the comparison or a new block fails it. The existing row-pinning regex is updated for list-valued rows.
  - The real-wrapper test runs a sample through the shipped wrapper and compares exit statuses with an oracle per class: an empty payload expects 2; a crash payload expects 0 when the wrapper's rule skips it and 2 otherwise, with `run()` called inside try/catch that accepts only a TypeError with `code === 'ERR_INVALID_ARG_TYPE'` on a crash payload and rethrows anything else (`0`, `false` and `null` are ordinary payloads); every other payload expects exactly the in-process verdict. The temporary directory lives until this comparison has finished.
- `tests/test-js-gate-skip-node.sh`:
  - Case 12: an Edit of an ordinary file starts no node; one spelled with a backslash-u escape starts node and blocks. Then one fixed case per `PROTECTED_FILES` name (read from the module export): the name is planted as an existing file in a temporary directory whose path holds no literal, and the payload names it through `file_path` for even-numbered names and `file` for odd ones, with no other literal and no backslash-u. Each case asserts node started, exit 2, and the shim's recorded stdin equal to the payload. This covers every element of the row, the last one included, so a loop that tests only the first element fails.
  - The "greedy" assertion that launches config-protection with `git status` (lines 165-169) would now skip. It is pointed at `mcp-health-check.js`, which is closed and has no row, so the direct-stdin branch stays covered; its label becomes "...nor from a hook without a skip row".
  - A variant whose config-protection row is `('')`: an ordinary Edit starts node, and an Edit of a planted `.eslintrc.json` exits 2 with the shim's recorded stdin equal to the payload (this fails if the read and replay predicates differ).
  - The no-node and directory-named-node loop covers config-protection as well as the two Bash gates, and the "hooks without a skip check" section is renamed to fit, with its existing `.eslintrc.json` case folded into case 12.
  - Run under `/bin/bash` 3.2 and bash 5.
- `npm run validate` and `./scripts/gate-integrity.sh --check`.
- The benchmark above.

## Out of scope

- #1389 (the `node --check` start on calls that still need node).
- Raising the 16 KB read cap.
- The case-insensitive file system gap: on APFS, `.ESLintrc.json` reaches the same file as `.eslintrc.json` and the hook allows it today. Filed as its own issue; if the comparison is made case-insensitive, the source pin above fails and the row must become case-insensitive with it.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
