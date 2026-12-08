# Hook runtime performance, part 1a — measurement and safe deletions

Status: design approved in brainstorming 2026-12-06; rescoped after blueprint review iterations 1–6; review pending.

## Goal and decomposition

The operator asked to make the whole plugin "100x" faster in every aspect — speed, efficiency and performance — **while maintaining quality**. "100x" is the ambition; each axis gets a measured target, and quality is enforced by tests, not argued.

Five review rounds showed that every change touching a gate's launch path or logic needs its own equivalence harness before it can ship safely. So the work is split, each part with its own spec and review:

| Part | Scope | Expected effect |
|---|---|---|
| **1a (this spec)** | A committed benchmark, and deletion of non-gate hooks the operator approved | Measures everything; removes ~190 ms CPU per Bash call and most per-Edit advisory spawns |
| 1b | Containment wrapper cost (passwd-HOME child, `node --check`, re-execs), with a wrapper-equivalence harness | Largest per-registration overhead (~80–120 ms CPU per JS gate) |
| 1c | Consolidated runner or native launcher replacing per-gate processes, with a registration-differential harness | The path toward the 100x end state |
| 1d | Transcript-based capture replacing observe.sh (~310 ms CPU per call) | |
| 2 | Context tokens: SessionStart injection, skill and agent descriptions, with skill-triggering evals | |

Operator decisions (2026-12-06): our optimization overrides ECC (vendored ECC hooks may be rewritten, merged or deleted and stop syncing from upstream); the hook disposition below is approved, including the deletions.

## Measured baseline (2026-12-06, macOS, Claude Code 2.1.337)

One Bash tool call (payload `ls -la`, every hook exits 0, median of 5, each registration launched exactly as hooks.json launches it):

| Hook | Event | Mode | Wall ms | CPU ms |
|---|---|---|---|---|
| careful-guard.sh | Pre | sync | 170 | 100 |
| pre-commit-gate.sh | Pre | sync | 70 | 20 |
| pre-pr-gate.sh | Pre | sync | 70 | 20 |
| pre-merge-gate.sh | Pre | sync | 60 | 20 |
| ref-ff-gate.sh | Pre | sync | 160 | 120 |
| codex-nudge-premerge.sh | Pre | sync | 50 | 10 |
| pre-implementation-gate.sh | Pre | sync | 220 | 160 |
| check-design-document.sh | Pre | sync | 220 | 160 |
| block-no-verify.js | Pre | sync | 170 | 140 |
| auto-tmux-dev.js | Pre | sync | 40 | 30 |
| pre-bash-tmux-reminder.js | Pre | sync | 30 | 20 |
| pre-bash-git-push-reminder.js | Pre | sync | 30 | 20 |
| gateguard-fact-force.js | Pre | sync | 140 | 120 |
| pre-bash-dev-server-block.js | Pre | sync | 250 | 200 |
| governance-capture.js | Pre | sync | 40 | 30 |
| observe.sh | Pre | async | 170 | 150 |
| check-design-document.sh | Post | sync | 130 | 90 |
| post-commit-consume-marker.sh | Post | sync | 40 | 0 |
| post-pr-consume-marker.sh | Post | sync | 40 | 10 |
| post-merge-confirm-bypass.sh | Post | sync | 90 | 60 |
| codex-nudge-precreate.sh | Post | sync | 40 | 0 |
| post-bash-pr-created.js | Post | sync | 30 | 20 |
| post-bash-build-complete.js | Post | async | 30 | 20 |
| governance-capture.js | Post | sync | 30 | 20 |
| observe.sh | Post | async | 180 | 160 |
| session-activity-tracker.js | Post | async | 40 | 30 |
| post-bash-command-log.js | Post | async | 30 | 20 |

Totals: ~1.75 s CPU across 27 hook registrations; felt wait ~0.5 s end to end. Part 1a re-measures this properly (below).

## Where the cost is

The containment wrappers, not the gate logic, set the floor for most registrations:

| Measurement (same payload) | Wall ms | CPU ms |
|---|---|---|
| block-no-verify through its registration (contained-launch → sanitized-node.sh → run-with-flags.js) | 120 | 100 |
| block-no-verify via `node run-with-flags.js` directly | 30 | 20 |
| `node -e 0` | 20 | 10 |
| pre-commit-gate through its registration (contained-launch → sanitized-gate.sh), which exits at its raw pre-filter on `ls` | 50–70 | 20 |

`sanitized-node.sh` does, on every call: a nested `/usr/bin/env -i /bin/bash -c` child running `id -un` plus `getent`/`dscl` to derive HOME from passwd; then `"$cand/node" --check "$runner"` — a full extra node start — to choose a node that can parse the runner; then the real node run. Measured twice, that is roughly 80–120 ms CPU of overhead per JS gate (the baseline table's block-no-verify row and this table come from separate runs; part 1a's benchmark re-measures), paid by three contained JS gates on every Bash call (block-no-verify, dev-server-block, GateGuard), about 240–360 ms. pre-bash-dev-server-block.js also exports no `run()`, so run-with-flags.js falls back to spawning yet another node process for it (run-with-flags.js:268), which is why it is the slowest registration. `sanitized-gate.sh` pays the same passwd-HOME child. The remaining heavy registrations (careful-guard, ref-ff, pre-implementation, check-design-document, observe.sh) spend their time in gate logic and Python calls; part 1c profiles them per step.

Other findings:
- Hooks whose ECC profile is off still pay a node start (run-with-flags.js checks `isHookEnabled` after starting). tmux-reminder and git-push-reminder are `strict`-only and never run under the default `standard` profile.
- governance-capture.js returns immediately unless `ECC_GOVERNANCE_CAPTURE=1` (line 255) and, when enabled, only writes `[governance] {...}` to stderr; it never calls insertGovernanceEvent.

## What part 1a changes

1. **Benchmark** (`scripts/bench-hooks.py`, new).
2. **Deletions** of non-gate registrations and their files (table below), plus their consumers.
3. **ECC bookkeeping**, following ADR 0062's convention: in `.upstream-sources.json`, each deleted ECC path's `files[]` entry is dropped in the same commit (tests/test-upstream-manifest.sh invariant 6) and an exact-path `rejected[]` object `{source, upstream_path, reason, date}` is added, which records the decision for the next maintainer sync review.

Nothing in a gate's launch path or logic changes: no edit to hooks/gate-scripts/, sanitized-gate.sh, sanitized-node.sh, contained-launch.sh, run-with-flags.js or any contained registration. A test asserts that (below).

## Hook disposition (approved)

| Hook (event / matcher) | Disposition | Evidence |
|---|---|---|
| Contained shell gates: careful-guard, pre-commit, pre-pr, pre-merge, ref-ff, pre-implementation, check-design-document (Pre Bash; Post Write/Edit/MultiEdit/Bash; PostToolUseFailure Bash), freeze-guard, post-commit/post-pr consume-marker, post-merge-confirm-bypass | Keep, unchanged (wrapper cost: part 1b; logic: part 1c) | ADR 0016, 0049; validate-hooks.js EXPECTED_ROSTER |
| codex-nudge-premerge, codex-nudge-precreate | Keep, unchanged, in pinned shell form (they forward the operator's retrigger switch, limit and cooldown, which exec form under env -i would drop) | ADR 0049 "deliberately NOT migrated"; validate-hooks.js SHELL_FORM_EXEMPT |
| Contained JS gates: block-no-verify, pre-bash-dev-server-block, config-protection (closed); gateguard-fact-force (open, `--fail-open`) | Keep, unchanged (part 1b) | sanitized-node.sh, run-with-flags.js |
| mcp-health-check (Pre mcp__.*, PostToolUseFailure mcp__.*) | Keep, unchanged | ADR 0016/0049 |
| post-bash-pr-created | Keep (writes pr-pending-grind.local) | pr-grind pipeline |
| pre-read-size-advisory, post-memory-recall-reminder, post-edit-console-warn, post-edit-format, go-post-edit | Keep, unchanged | busdriver-native or user-visible |
| observe.sh (Pre/Post *) | Keep, unchanged (part 1d) | observations.jsonl feeds continuous-learning-v2; eligibility guards and observer wake-up live in observe.sh |
| cost-tracker, session-end, evaluate-session, session-end-marker, pre-compact, desktop-notify | Keep (once per turn or session, off the tool path) | /cost-report, /sessions, resume |
| SessionStart: load-orchestrator.sh, session-start.js | Keep, unchanged (context size: part 2) | hooks/README.md |
| pre-bash-tmux-reminder, pre-bash-git-push-reminder | Delete (strict-only; never run under the default profile, yet pay a node start). Expected differences under `ECC_HOOK_PROFILE=strict`: the `additionalContext` line "Consider running in tmux for session persistence", printed outside tmux on non-Windows when the command matches pre-bash-tmux-reminder.js's install/test/build pattern (npm, pnpm, yarn, bun install or test; cargo build; make; docker; pytest; vitest; playwright), and the reminder before `git push` | hook-flags.js default profile = standard |
| auto-tmux-dev (shell-form node, Pre Bash) | Delete as an inert registration: it never emits `hookSpecificOutput.updatedInput` (it prints the hook input with a rewritten top-level `tool_input.command`, auto-tmux-dev.js:73–79, or the original input), so the Bash command is never changed. dev-server-block is not an equivalent (different matcher: it blocks `yarn run dev`, which auto-tmux-dev does not match; auto-tmux-dev matches hyphenated scripts such as `npm run dev-server`, which dev-server-block does not; it never blocks on win32). Expected difference: none to the command; one fewer node start | auto-tmux-dev.js:39–85; pre-bash-dev-server-block.js:168, 213–221 |
| governance-capture (Pre/Post) | Delete (off unless ECC_GOVERNANCE_CAPTURE=1; when on it only writes `[governance] {...}` to stderr and never calls insertGovernanceEvent, so the governance_events table scripts/status.js reads is unaffected). Expected difference: that stderr line disappears when the flag is on | governance-capture.js:132–134, 255 |
| session-activity-tracker | Delete (no in-repo reader of tool-usage.jsonl; its header names an external "ECC2 metric sync" that busdriver does not ship or configure — under the ECC override that sink is dropped, recorded in the release notes) | grep; session-activity-tracker.js:1–5 |
| post-bash-command-log | Delete a no-op launch: as registered, run-with-flags.js passes an options object as `run`'s second argument (run-with-flags.js:250–255), which the logger reads as a mode key it does not recognize, so it writes neither bash-commands.log nor cost-tracker.log today | post-bash-command-log.js; run-with-flags.js:250–255 |
| stop-format-typecheck + post-edit-accumulator | Delete (operator approved; neither litmus nor CI runs tsc, Biome or Prettier, so this is a real loss, listed in the release notes). Expected differences, default settings: at Stop, the batch formatter `--write` on JS/TS files edited this turn by Edit, Write or MultiEdit, and `tsc --noEmit` errors on stderr, stop; Edit of JS/TS is still formatted immediately by post-edit-format; Write and MultiEdit of JS/TS are no longer formatted, and nothing typechecks at Stop | operator approved |
| quality-gate | Delete. Expected differences: default settings — check-only runs (Biome/Prettier on .json/.md, Prettier on JS/TS, ruff on .py) that print only with `ECC_QUALITY_GATE_STRICT=true`; with `ECC_QUALITY_GATE_FIX=true` — `--write` on .json/.md (Biome or Prettier) after Edit, Write and MultiEdit, Prettier `--write` on JS/TS after Write and MultiEdit, gofmt `-w` (go-post-edit still does this), ruff format on .py; with `ECC_QUALITY_GATE_STRICT=true` and fix off — `gofmt -l` on .go and its `[QualityGate] gofmt check failed` stderr warning (go-post-edit's `gofmt -w` stays but prints nothing) | operator approved |
| doc-file-warning, design-quality-check, check-console-log, post-bash-build-complete | Delete (advisory reminders). Expected differences: doc-file-warning's `additionalContext` on Write of ad-hoc doc names (NOTES, TODO, SCRATCH…); design-quality-check's stderr warning on frontend edits; check-console-log's Stop-time stderr warning for console.log in files modified this turn (post-edit-console-warn still warns after Edit, but nothing warns after Write or MultiEdit); post-bash-build-complete's stderr notice after build commands | operator approved |

Every deleted hook is a non-contained registration (none is in validate-hooks.js's EXPECTED_ROSTER). Before deleting, its consumers are re-grepped (tests, docs, skills, `.gate-integrity.lock`, `hooks/README.md`, the orchestrator hooks reference, `scripts/ci/validate-hooks.js`) and updated in the same change. The expected differences listed above go into the release notes.

## Benchmark

`scripts/bench-hooks.py` (new, Python standard library only; bash 3.2 has no per-child rusage or JSON parsing) is a measurement tool, not a CI gate. It runs on the operator's Mac, because it measures the macOS launch path. It replays fixed payloads through the registrations in a given revision's hooks.json exactly as Claude Code launches them (exec or shell form, with `${CLAUDE_PLUGIN_ROOT}` in command and args substituted as ADR 0049 records), each registration with its own copy of the payload on stdin and `hook_event_name` set to the event under test, and collects each registration's rusage with `os.wait4`.

- **Scope:** tool-call events only (PreToolUse and PostToolUse). No Stop, SessionStart or other once-per-turn event is replayed: they run off the tool path, and the one Stop claim in Targets is structural (from the parsed hooks.json). This also keeps every Stop side effect (session files, cost rows, desktop notifications, the pending-edits batch) out of the benchmark.
- **Revisions:** baseline (`origin/main` at 618c7a84) and candidate each run from their own detached worktree.
- **Child environment:** built from an allowlist, never inherited: `PATH`, `HOME`, `USER`, `LOGNAME`, `SHELL`, `LANG`, plus, per leg, `CLAUDE_PLUGIN_ROOT` and `BUSDRIVER_PLUGIN_ROOT` bound to that leg's worktree, a fresh synthetic `CLAUDE_SESSION_ID`, `TMPDIR` and `ECC_AGENT_DATA_HOME` set to private directories, `CLAUDE_CODE_ENTRYPOINT=cli`, and `CLV2_HOMUNCULUS_DIR` set to a private absolute directory (homunculus-dir.sh:10–13) whose config leaves observe.sh eligible to record but does not enable the observer daemon. No other `CLAUDE_*`, `ECC_*` or `CLV2_*` variable reaches a child. The resolved environment, roots and revisions are recorded in the report.
- **Fixtures:** one fresh harness-created scratch repository per leg (its own Git common dir, no remotes, nothing staged). It is both the process cwd and the payload `cwd`, and every payload `file_path` is absolute inside it. `src/bench-fixture.txt` is committed with fixed contents: 500 lines of 79 ASCII characters plus a newline, so a whole-file Read crosses pre-read-size-advisory's 200-line threshold and a ranged Read does not. Payloads are pinned: Bash `ls`; Edit, Write and Read (whole file, and ranged with offset and limit) on that file, never a design, plan, config or docs path, so no design-review marker is armed. Each sample runs PreToolUse then PostToolUse with one `(session_id, tool_use_id)`, unique across samples.
- **Effects on the operator account:** only what an ordinary tool call in a scratch repository does (the check-design-document snapshot under `~/.claude/busdriver/design-effect.d`, created by PreToolUse and removed by PostToolUse). Every Bash PreToolUse also prunes snapshots older than 24 hours in that directory (design_effect.py cmd_snap), as each of the operator's own Bash calls already does; the benchmark adds no other kind of deletion there, and a sample interrupted between PreToolUse and PostToolUse can leave its own snapshot behind until that prune. No payload has an external effect (no MCP call, no commit, no merge, no Stop).
- **Measurement:** per event, all registrations are dispatched concurrently. Sync wall runs from dispatch to the exit of the last registration without `async: true` (named in the report; 0 when the event has none). The harness then waits for every registration, async ones included, before validating or starting the next event. Plugin CPU for a call is the sum, over its registrations, of `ru_utime + ru_stime` from `os.wait4`; that includes descendants a registration waited for and excludes work it detached, and the report says so. Each registration has a deadline (its hooks.json timeout, or 60 s where none is set); one still running then is killed with its process group, and the attempt fails. Each registration's stdout and stderr go to regular files, not pipes, so a descendant that outlives its registration and keeps them open cannot stall the harness. Each payload gets 3 discarded warm-up calls per leg, then 30 measured pairs; pair order alternates (baseline first, then candidate first) so a first-versus-second effect cancels.
- **Validation** of every sample, outside the timed interval: every registration launched and exited 0 before its deadline; its stdout is empty or parses as one JSON value, and that value carries no block or deny decision; unparseable stdout fails; stderr has no runner diagnostic (for example "hook script missing"). Observable work: on Bash, the check-design-document snapshot for that sample exists after PreToolUse with a non-null `files` record for the scratch root, is gone after PostToolUse, and neither half printed a design-gate warning (a skipped comparison fails the sample); observe.sh added one observation for the PreToolUse and one for the PostToolUse to the private observations file; on the whole-file Read, pre-read-size-advisory emitted its advisory, and on the ranged Read it emitted none.
- **Failures:** every attempt is kept in the report with its registration and reason. A run whose baseline leg has any failed attempt is invalid and is not compared. A candidate failure the baseline does not show fails acceptance.
- **Self-check** before use, each with its expected outcome: a CPU-bound child of about 200 ms raises plugin CPU by 150–250 ms; a 200 ms sleep raises sync wall by at least 180 ms and plugin CPU by under 20 ms; a registration that waits for a CPU-bound grandchild has the grandchild's CPU counted; a registration that exits while a sleeping descendant keeps its stdout open does not stall the run; a seeded exit-0 deny, a truncated-JSON stdout, a missing script, a non-zero exit and a hang past its deadline each fail validation.

## Targets (part 1a)

Against the pinned baseline, same machine, same interleaved run. For each payload, sample i pairs baseline call i with candidate call i.

| Metric | Target |
|---|---|
| Hook registrations launched by Claude Code on a Bash call | 27 → 19, exact |
| Registrations launched on Edit / Write / Read | baseline minus the deleted rows, exact |
| Stop: registrations without `async: true` | 2 → 0, exact (structural, from the parsed hooks.json: the turn no longer waits on a Stop hook) |
| Bash `ls`, Edit, Write: plugin CPU per call | the 95% bootstrap interval (10,000 resamples, fixed seed) of the median paired difference, baseline minus candidate, lies above 0 |
| Every measured event: sync wall | the upper bound of the 95% bootstrap interval of the median paired difference, candidate minus baseline, is at most 5 ms; an interval wholly above 5 ms fails; an interval that straddles 5 ms is inconclusive, and the run is repeated once with 60 pairs; still inconclusive after that fails |

The report also gives, per payload, the median over baseline samples of the per-sample sum of the deleted registrations' CPU (the expected saving), the median paired CPU difference, sync wall p50 and p95 per leg, and the raw per-sample values. These numbers are the starting point for parts 1b–1d.

## Quality bar (no regression)

Part 1a changes no gate, so gate behaviour is held by the existing suites plus one-shot structural checks. Items 1, 2 and the bookkeeping check are one script under scripts/ci/, run manually as a pre-merge check of this PR against 618c7a84, with its output attached to the PR. It is not added to CI, so later parts can change wrappers and gates. Before use it is run against seeded mutations (a contained row's args changed, an extra row removed, a byte changed in a kept file under scripts/lib/, a `rejected[]` entry missing), each of which must fail; those outputs are attached too.

1. **No gate launch or logic change**: every contained registration in hooks.json is byte-identical between baseline and candidate (event, matcher, command, args, timeout, order among contained rows). Every path the PR changes is on an allowlist: hooks/hooks.json, the deleted hook files and their tests, `.upstream-sources.json`, `.gate-integrity.lock`, the new benchmark and check scripts and their tests, docs and release notes, and the consumer text edits the plan lists. Any other change under hooks/, scripts/ or skills/*/hooks/ fails. validate-hooks.js's EXPECTED_ROSTER, EXPECTED_CONTAINED and EXPECTED_EXEC_FORM are unchanged and pass.
2. **Roster delta exactly as approved**: the expected candidate hooks.json is built by removing exactly the approved occurrences from the baseline's parsed hooks.json, and the whole parsed candidate (events, matchers, multiplicity, order, async flags, timeouts, commands, args) must equal it.
   **Deleted files**: every deleted hook script is absent from the candidate tree and from `.gate-integrity.lock`.
   **Bookkeeping**: for each deleted ECC path, its baseline `(source, upstream_path)` is absent from `files[]` and present exactly once in `rejected[]` with a reason and date.
3. **Existing suites pass unchanged**: `npm run validate`, all tests/test-*.sh and __tests__/ suites for gates and kept hooks, `./scripts/gate-integrity.sh --check` (with `.gate-integrity.lock` regenerated only for the deleted files), and tests/test-upstream-manifest.sh for the bookkeeping.
4. **Deleted-hook tests** are removed together with their hooks; no kept hook's test is removed or loosened.
5. **Smoke check** after the change, live in a scratch repository (three payloads; the gates' own suites already cover their logic): with a change staged, `git commit` without a litmus pass is blocked by the litmus pre-commit gate (its block message is matched); a Write of implementation code while a design review is pending is blocked by the pre-implementation gate (its block message is matched); `ls` is allowed.
6. **Kept advisories**: post-edit-format, post-edit-console-warn, pre-read-size-advisory, post-memory-recall-reminder and go-post-edit are not modified, and their existing tests pass.

Comments in kept files that name deleted hooks (go-post-edit.sh, freeze-guard.sh and check-design-document.sh mention post-edit-accumulator; post-edit-format.js and scripts/lib/resolve-formatter.js mention quality-gate.js) are left as they are in part 1a, because item 1 forbids touching those files; a follow-up issue tracks the comment cleanup.

GateGuard is measured only in an unenrolled scratch repository, its default state; its enrolled-path cost is measured in part 1b.

## Rollout

One PR: benchmark first commit (run on the baseline, numbers attached), deletions and bookkeeping in the next commits, benchmark re-run on the candidate. Release notes list every expected difference.

## Alternatives considered

- Doing parts 1a–1c in one spec (earlier revisions of this document): rejected after five review rounds; each security-boundary change needs its own harness, and bundling them kept the design from converging.
- Session-scoped gate daemon, native launcher, two-lane runner, git/gh shims, Claude Code mods for gates: weighed in part 1c; mods and `if` command-text filters are rejected for gates (fail-open).

## Risks

- Operators relying on the deleted reminders or on quality-gate/stop-format-typecheck formatting lose them (operator approved; listed in the release notes).
- tool-usage.jsonl stops being written; an external "ECC2 metric sync" that reads it, if any operator runs one, gets no new rows (release notes).

## Follow-ups (each its own issue)

- Parts 1b, 1c, 1d and 2 above, with the review findings recorded in docs/reviews/hook-runtime-perf-design/ (wrapper equivalence cases incl. home paths with spaces, the open-disposition stdout buffering, the macOS lookup that can yield a relative HOME; registration-differential requirements incl. private /tmp per leg, trusted-path gh stub, locally sanitized transcript payloads, synchronized concurrency fixtures).
- `onFailure: "block"` on blocking PreToolUse gates (fail-closed hardening, not performance).
- mcp-health-check's PostToolUseFailure handler is unreachable: the hook picks its handler from `CLAUDE_HOOK_EVENT_NAME` (mcp-health-check.js:720), which Claude Code does not set (ADR 0049), so it always takes the PreToolUse path. The fix branches on stdin `hook_event_name` or an explicit argv event name.
- Kept non-gate hooks off the containment boundary: a native `if` filter (or a fast shell check) so post-bash-pr-created stops starting node on non-PR Bash calls; a `run()` export for post-edit-console-warn, session-end, cost-tracker and evaluate-session so run-with-flags stops spawning them separately.
- #1255 raw pre-filters.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
