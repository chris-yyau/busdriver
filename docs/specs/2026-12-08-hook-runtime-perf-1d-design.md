# Hook runtime performance, part 1d: make `observe.sh` opt-in

Issue: #1315. Parent spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md`, where part 1a landed in #1290. This document is both the spec and the plan for part 1d, because the change is one registration pair plus its documentation, a benchmark adjustment and a test.

## Problem

`hooks/hooks.json` registers `skills/continuous-learning-v2/hooks/observe.sh` twice, as async PreToolUse `*` and PostToolUse `*` hooks. The parent spec measured about 310 ms of hook CPU per tool call for the pair. That is about 18% of the 1.68 s a Bash call still costs after part 1a.

What the observations feed. Measured on one machine, the operator's Mac, on 2026-12-08:

- The data directory `~/.local/share/ecc-homunculus/` holds 504 MB of `observations.jsonl`.
- Nothing reads it. The observer daemon is the consumer that turns observations into instincts. It is disabled by the shipped `skills/continuous-learning-v2/config.json` (`observer.enabled: false`), and no override exists: no `config.json` in the data directory and no `CLV2_CONFIG`. The data directory contains 0 instinct files and 0 evolved files.
- The only other reader is `instinct-cli.py`. It counts lines for `/instinct-status`, `projects`, and the delete/gc warnings, and it copies raw lines into another project on `projects merge`. None of those create instincts.

Other installations may differ: a user could have enabled the observer through a `config.json` in the data directory or through `CLV2_CONFIG`. The upgrade note in Task 1 covers that case.

Issue #1315 proposed replacing `observe.sh` with capture from the transcript. That would rebuild a capture path that has no consumer. The operator approved making capture opt-in instead (2026-12-08). For part 1d, this document supersedes the parent spec's follow-up bullet and its "observe.sh: Keep, unchanged (part 1d)" disposition row. The parent is not edited, because an edit would re-arm the parent's design review.

## Decision

Remove both `observe.sh` registrations from `hooks/hooks.json`. Their two `"matcher": "*"` groups hold nothing else, so the groups go too.

Continuous learning becomes opt-in. A user who wants it adds the two hooks to `~/.claude/settings.json`, as `SKILL.md` will document, and enables the observer in `config.json`.

Kept unchanged:
- `observe.sh`, `observe_fast.py`, the observer, `instinct-cli.py`, and the instinct commands.
- Existing observation files. Deleting them is the operator's decision.
- Every gate. `observe.sh` is not a gate, it is async, and no gate reads its output.

The opt-in snippet keeps the plugin's own launch shape, so the hook IDs and profiles still apply (`ECC_DISABLED_HOOKS=pre:observe`, `ECC_HOOK_PROFILE=minimal`):

```
BUSDRIVER_PLUGIN_ROOT="$HOME/.claude/plugins/marketplaces/busdriver" bash "$HOME/.claude/plugins/marketplaces/busdriver/scripts/hooks/run-with-flags-shell.sh" "pre:observe" "skills/continuous-learning-v2/hooks/observe.sh" "standard,strict"
```

The `post:observe` command is the same with `post:observe`. Both carry `"async": true` and `"timeout": 10`, as the plugin registrations did.

- **Why the marketplace path.** Claude Code gives `${CLAUDE_PLUGIN_ROOT}` a value only for a plugin's own hooks (hooks reference), so a `settings.json` hook needs a literal path. The marketplace clone's path does not change between versions; the versioned cache path does.
- **What that implies.** The opted-in hook runs the marketplace checkout's `observe.sh`, not the installed cache copy. Claude Code updates both on a plugin update, but they can differ while an update is pending. `SKILL.md` states this.
- **How the root is found.** The command pins `BUSDRIVER_PLUGIN_ROOT` to the marketplace checkout. `run-with-flags-shell.sh` reads that variable first, so an inherited `BUSDRIVER_PLUGIN_ROOT` or `CLAUDE_PLUGIN_ROOT` cannot point it at another copy. Without the pin, a missing script there would make the runner exit 0 with only a stderr line, and capture would stop silently.
- **Two caveats in `SKILL.md`.** Merge the snippet into an existing `hooks` object rather than pasting over it. `ECC_DISABLED_HOOKS` works only while `node` is on the hook's PATH, because the runner treats a failed enablement check as enabled.
- **How the phase reaches `observe.sh`.** The runner passes it from the hook ID (`pre`/`post`). Without it, `observe.sh` would fall back to `CLAUDE_HOOK_EVENT_NAME`, which Claude Code does not set (ADR 0049), and would record every row as `tool_complete`.

## Alternatives

- **Keep the registrations and exit early when the observer is disabled** (the runner-up). Every call would still start `run-with-flags-shell.sh`, bash and a config read, so it saves less. It would also stop capture for anyone who reads observations by hand.
- **Transcript-based capture** (#1315 as filed). Build work with no consumer, rejected under validate-before-building. If the observer is ever turned on by default, revisit this then.
- **Delete continuous-learning-v2.** Out of scope. Nobody asked for it, and the opt-in keeps the feature usable.

## Consequences

- A tool call no longer pays for the two `observe.sh` spawns. They are async, so wall time should not change; the saving is CPU and power.
- New observations stop for everyone who has not opted in. Nothing consumed them on the measured machine (see Problem). Users who had enabled the observer must add the two settings registrations after upgrading. The upgrade note says so.
- Retention changes. `observe_fast.py` purges observation archives older than 30 days, but only when it runs. Without the hooks, old archives stay until the operator removes them. The upgrade note says this too; no new cleanup job is added.
- `scripts/bench-hooks.py` validates observation rows only for an event whose roster includes `observe.sh`, so the base can still be compared with the candidate. That the candidate no longer registers it is asserted by `tests/test-observe-opt-in.sh`, not by the benchmark.
- Revisit trigger: the observer becomes enabled by default, or a user reports missing instincts.

## Tasks

### Task 1: Registrations and docs

Files:
- `hooks/hooks.json`: delete the PreToolUse group (`"matcher": "*"`, `pre:observe`) and the PostToolUse group (`"matcher": "*"`, `post:observe`). Touch nothing else.
- `hooks/README.md`: delete the two `observe.sh` rows (lines 28 and 39). Add one sentence under the table saying that `observe.sh` is opt-in, pointing to `skills/continuous-learning-v2/SKILL.md`.
- `hooks/README.md:85` (the part 1a registration count): add that part 1d leaves a Bash call with 17 registrations.
- `skills/orchestrator/references/hooks-reference.md:19`: drop `observe.sh` from the inherited-hooks list and add "(`observe.sh` is opt-in; see continuous-learning-v2)".
- `skills/continuous-learning-v2/SKILL.md`:
  - "1. Enable Observation Hooks": replace the plugin paragraph with the opt-in instructions. The JSON settings snippet goes between `<!-- observe-opt-in:begin -->` and `<!-- observe-opt-in:end -->`, as a fenced `json` block, so the test can extract it. It holds the two commands from Decision, each the only hook in a PreToolUse or PostToolUse group with `"matcher": "*"`, with `"async": true` and `"timeout": 10`.
  - Below the snippet, add three notes:
    - `config.json` must also set `observer.enabled: true` for instincts to be produced.
    - The hook runs the marketplace checkout's copy (see Decision).
    - An **upgrade note**: users who had the observer enabled must add these registrations, because the plugin no longer registers capture. Archives are no longer purged after 30 days unless capture runs.
  - Keep the manual-install snippet, adding the phase argument (`pre` / `post`) to its two commands.
  - Line 41 (v2 table), line 86 (diagram) and "Why Hooks vs Skills for Observation?" (around lines 328–335): say that capture runs once the opt-in hooks are installed. Replace "100% of tool calls" with "every tool call, once installed".
- `skills/continuous-learning-v2/hooks/observe.sh` header, lines 10–11: "Registered via plugin hooks/hooks.json" becomes "Opt-in: register it in ~/.claude/settings.json (see SKILL.md)". This is a comment only; the file is outside `hooks/gate-scripts/` and `scripts/hooks/`, so no gate-integrity update is needed.

Not touched: `hooks/gate-scripts/lib/resolve-repo-dir.sh` and `scripts/hooks/run-with-flags-shell.sh`. They mention `observe.sh` only in comments, and changing them would need a gate-integrity relock. That is follow-up #1320.

### Task 2: Benchmark validation follows the roster

`scripts/bench-hooks.py`, `one_call`:
- Add `observes(regs)`, which returns `any(r["label"] == "observe.sh" for r in regs)` over the registrations `run_event` dispatched for the event.
- For each event, run the existing `recorded(...)` check only when `observes(e["regs"])`. An event without `observe.sh` gets no observation check.
- **What the benchmark does not check.** The benchmark does not check that an event without `observe.sh` wrote nothing. Whether the candidate still registers `observe.sh` is a structural fact, asserted by `tests/test-observe-opt-in.sh` assertion 1. Repeating it as a filesystem snapshot of the fixture added no coverage, and each snapshot design drew new findings in review (content hashing, metadata-only, presence-only and per-phase size maps; operator decision, 2026-12-08).
- Add one `self_check` case: `observes` is true for a regs list containing an `observe.sh` label and false without one.
- Run `python3 -I scripts/bench-hooks.py --self-check`. Expected: exit 0, 26 checks (25 + 1).

### Task 3: Test `tests/test-observe-opt-in.sh`

The test is Bash 3.2-safe and uses `python3 -I` for JSON. It fails on the base, because assertion 1 asserts that the registration is absent.

Every hook command runs under `env -i` with an allowlisted environment and nothing inherited:
- `PATH` holds only `/usr/bin:/bin` plus the directories of `python3` and `node`.
- `HOME` is a temporary directory, in which `.claude/plugins/marketplaces/busdriver` is a symlink to the checkout under test.
- `CLV2_HOMUNCULUS_DIR` is a temporary data directory.
- `CLV2_CONFIG` points at a fixture `config.json` with `observer.enabled: false`.
- Nothing else: in particular no `CLAUDE_HOOK_EVENT_NAME`, `ECC_SKIP_OBSERVE`, `ECC_HOOK_PROFILE`, `CLAUDE_PLUGIN_ROOT` or `BUSDRIVER_PLUGIN_ROOT`.

Assertions:
1. No `hooks/hooks.json` registration, in any event, has a command or args that mention `observe.sh`.
2. `SKILL.md` has exactly one fenced `json` block between the opt-in markers. It parses, and it has exactly one PreToolUse and one PostToolUse group with `"matcher": "*"`. Each group holds exactly one hook with `type` `command`, `async` `true` and `timeout` `10`.
3. Each documented command, with `$HOME` expanded by the shell, records exactly one `tool_start` row (pre) or `tool_complete` row (post) for a unique session id. This proves the snippet works as written.
4. With `CLAUDE_PLUGIN_ROOT` and `BUSDRIVER_PLUGIN_ROOT` both set to a nonexistent directory in the environment, the documented pre command still records one `tool_start` row: the pin wins.
5. With `ECC_DISABLED_HOOKS=pre:observe` added, the pre command records nothing and the post command still records one row. The disable control survives the move.
6. Negative control: `observe.sh` run directly with no phase argument, and with `CLAUDE_HOOK_EVENT_NAME` unset, records `tool_complete` for a PreToolUse payload. This shows that assertion 3 can fail.

Run: `bash tests/test-observe-opt-in.sh`, then `bash tests/test-observe-parity.sh`, `npm run validate`, and `bash tests/test-validate-hooks-launch-form.sh` (which reads `hooks.json`).

### Task 4: Evidence

Evidence goes in `docs/reviews/hook-runtime-perf-1d/evidence/` (gitignored). The base is the merge base with `origin/main`; the candidate is the PR head.
- Run the candidate's benchmark from the main checkout, pinned to the candidate's copy of the script. `--base` and `--cand` are revisions, not paths; the harness creates its own worktrees:
  `mkdir -p docs/reviews/hook-runtime-perf-1d/evidence; set -o pipefail; git show <cand-sha>:scripts/bench-hooks.py | python3 -I - --base <merge-base-sha> --cand <cand-sha> --pairs 30 --out docs/reviews/hook-runtime-perf-1d/evidence/ab.json`
- Acceptance is exit 0:
  - Exit 0: every verdict passed. These are the CPU-saving verdicts for `bash_ls`, `edit` and `write` (lower bound of the 95% CI of the median paired saving above 0) and the wall verdicts for all five payloads (WALL_MARGIN stays 5 ms; no payload dropped).
  - Exit 2 (inconclusive): rerun once with `--pairs 60` and `--out .../ab-60.json`. That run decides. A second exit 2, or any exit 1, means the performance criterion is unmet, and the work stops for the operator.
- Read CPU is report-only: the harness scores no CPU verdict for `read_whole` and `read_ranged`. The PR reports their paired median CPU, base and candidate, from the same JSON.
- Wait for load below 6 before starting, and record the load.
- If the PR head changes before merge, rerun on the new head.

## Quality bar

- Gate behavior is unchanged. The diff touches no file under `hooks/gate-scripts/` and no registration other than the two removed.
- The full suite runs on UM; CI is the deciding run.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
