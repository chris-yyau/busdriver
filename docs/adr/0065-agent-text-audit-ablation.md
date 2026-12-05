# ADR 0065: Agent-text audit and ablation eval

**Status:** Accepted (2026-12-05)

## Context

Agent-facing text (root `.claude/CLAUDE.md`, skills, agents, commands, the session brief, `docs/`) had grown to about 1.6 MB. Much of it restated code, documented withdrawn tools, or stated rules that a check could enforce. We wanted evidence, not taste, for what to keep.

## What we did

1. **Inventory.** We split all loadable text into 1,676 sections and classified each one as: restates code, mechanically enforceable, irreducible judgment, or history. Restated code and history made up most of the bytes in every group.
2. **Prune and enforce first.**
   - We deleted 16 dead files and blueprint-review's 22 KB version history. The upstream-sourced files among the deletions are recorded under `rejected[]` in `.upstream-sources.json`.
3. **Blinded ablation eval.**
   - **Tasks.** Two real bugs whose fixes had shipped: T1, the JS git value-option lists (the #1173 fix); T2, the pre-commit amend auto-pass (#1175). Each fix was reverted in a scratch tree, and its held-out test and changelog lines were removed.
   - **Conditions.** Three replicates each, run as Opus in an isolated `claude -p`: sandboxed, no network, no user settings or memory, denied reads outside the run dir.
     - **A:** full text plus the busdriver plugin (session brief, skills).
     - **B:** root `CLAUDE.md` only, without `docs/`, agents, commands, rules or skill markdown.
     - **C:** B with a 9-line root `CLAUDE.md`.
   - **Grading.** A pre-registered automated rubric worth 8 points: hidden core and stress probes, existing suites, lock in step, and a shipped test that fails on the base. A blinded Fable judge saw only the diffs and was worth 2 points.

## Pre-registered rule

A condition's score is the mean over tasks of the median of its 3 runs. Compare B with C, then A with the winner. A larger text set is kept only if it wins by at least 2.0 points; ties go to the smaller set.

## Result

| Condition | T1 median | T2 median | Score | Spend (6 runs) |
|---|---|---|---|---|
| A (full) | 6.4 | 9.03 | 7.71 | $5.67 |
| B (root only) | 6.4 | 8.47 | 7.43 | $4.01 |
| C (minimal root) | 6.2 | 8.93 | 7.57 | $4.39 |

C wins: B does not beat it, and A beats it by 0.15, far short of 2.0.

**Where the extra text helped.** All three A runs on T1 updated the gate lock; no C run on T1 did. Every C run ran `npm run validate`, saw the lock failure, and left the update "for you to review". That is partly an artifact of the ablation: validate was already red in B and C because their skill markdown was stripped. The lock-check message now tells the agent to check every listed file and record its own edit.

We then ran three more T1 replicates on the configuration we ship: the full repo with the plugin, the 9-line root file, the new message, and a lock check inside `npm run validate`. All three updated the lock and shipped a failing-first test, scoring 6/8 automated, the best T1 result of any condition. These runs were not pre-registered and not judged, and because they changed the setup and the message together they do not isolate the effect of the message.

The lock check inside `npm run validate` did not ship. It has to run the bytecode check under the same python3 as the gates, which on a Homebrew Mac means the Homebrew PATH, and review rejected that PATH for the check that decides the lock verdict; under the system PATH it fails after every gate run. The lock stays enforced by CI's required fail-fast step and `tests/test-gate-integrity.sh`, and an agent sees the improved message there.

**Where it did not help.** None of the six A runs, the only ones that had `docs/`, skills and agents available, opened a doc, invoked a skill or dispatched an agent. (Five of six C runs looked for `docs/adr`, which C did not have.) The A runs cost about 30% more than B or C for the same score.

## Decisions

- Root `.claude/CLAUDE.md` shrinks from 28.9 KB to the 9-line file C tested. The removed material restated code (structure, CI and version-sync tables), restated hook block messages (the gate table, design-clear), or lives in ADRs.
- **Deviation from the pre-registration: `docs/` is not deleted.** The rule covered only text the tasks could exercise. No A run opened `docs/`, and none of it is loaded into context. `docs/adr` is what the new root file points at (5 of 6 C runs looked for it). `docs/plans` and `docs/specs` are reported as never opened.
- **Deviation: the session brief is kept.** `load-orchestrator.sh` falls back to the full orchestrator `SKILL.md` when the brief is missing, so deleting the brief would add context. It is trimmed by the claim audit only.
- Hook-coupled skills (litmus, pr-grind, blueprint-review) were outside what these tasks exercise and are trimmed by the claim audit only.

## Caveats

- The core probes scored 1.0 in all 18 runs, and T1 stress scored 0 in all nine, so the automated rubric barely separates the conditions. The judge also penalised missing locks and tests, so those count twice.
- Conditions were staged index snapshots, not commits: the litmus gate blocks commits in the scratch repo, and we did not bypass it.
- Some Bash calls were denied in `dontAsk` mode in every condition (A 16, B 10, C 14).
- One T2 run wrote "#1173" into a new file. The number is not in its prompt or its tree; the run most likely guessed the next number after the newest PR (#1172) seen in history. No run read the real fix.

## Revisit trigger

If a task class appears where agents read the docs or skills during in-repo work (for example a gate-recovery or release task), rerun the same harness on it before re-adding root prose. A failure mode that recurs becomes a check or a message in the failing tool, not a paragraph here.
