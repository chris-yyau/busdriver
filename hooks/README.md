# Hook registrations

What each matcher group in [`hooks.json`](hooks.json) does. These notes live here, not in
the JSON, because Claude Code accepts only `matcher` and `hooks` on a matcher group and
warns about any other key (`hooks.json: unknown keys "description" ...`).
`scripts/ci/validate-hooks.js` rejects extra group keys, so keep notes in this file.

| Event | Matcher | Script | Purpose |
|-------|---------|--------|---------|
| SessionStart | `*` | `load-orchestrator.sh` | Load orchestrator skill + staleness checks + instincts |
| SessionStart | `*` | `session-start.js` | Load previous context and detect package manager on new session |
| PreToolUse | `Bash` | `careful-guard.sh` | [GUARD] Warn before destructive commands (rm -rf, force-push, DROP TABLE, git reset --hard) |
| PreToolUse | `Bash` | `pre-commit-gate.sh` | [GATE] Block git commit until codex + design review pass |
| PreToolUse | `Bash` | `pre-pr-gate.sh` | [GATE] Block gh pr create until codex review passes |
| PreToolUse | `Bash` | `pre-merge-gate.sh` | [GATE] Block gh pr merge until pr-grind declares PR clean |
| PreToolUse | `Bash` | `ref-ff-gate.sh` | [GATE] Block a fast-forward of the protected branch to unreviewed content (git merge / git pull) until an operator-written, oid-bound PASS-FF marker authorizes the exact commit on a git merge --ff-only; a pull on a protected branch has no route at all, because the commit it would land does not exist locally when the gate runs [#779] |
| PreToolUse | `Bash` | `codex-nudge-premerge.sh` | [NUDGE] Non-gating: fire @codex review on gh pr merge when Codex is none + repo active |
| PreToolUse | `Write\|Edit\|MultiEdit\|Bash` | `pre-implementation-gate.sh` | [GATE] Block impl code while design docs unreviewed |
| PreToolUse | `Bash` | `check-design-document.sh` | [STATE] Snapshot dirty design docs before a Bash call so the post half arms docs the call changed by effect, not by command spelling [#921] |
| PreToolUse | `Write\|Edit\|MultiEdit` | `freeze-guard.sh` | [GATE] Freeze/Guard — restrict edits to investigation scope during debugging |
| PreToolUse | `Bash` | `block-no-verify.js` | Block git hook-bypass flag to protect pre-commit hooks |
| PreToolUse | `Bash` | `no-verify-gate.sh` | [GATE] The same check on the commands the other gates' reader finds: after a quoted git command, in a substitution, next to a redirection [#1439] |
| PreToolUse | `Write\|Edit\|MultiEdit` | `gateguard-fact-force.js` | [GATE] GateGuard: force impact facts (importers, affected API) before editing. Contained under env -i like the wrapped gates (#616); consent is an out-of-tree marker under the operator's passwd home, not an env var. --fail-open because GateGuard guards no boundary — see skills/gateguard/SKILL.md. |
| PreToolUse | `Bash` | `gateguard-fact-force.js` | [GATE] GateGuard: force blast-radius + rollback facts before a destructive command. Contained under env -i like the wrapped gates (#616); consent is an out-of-tree marker under the operator's passwd home, not an env var. --fail-open because GateGuard guards no boundary — see skills/gateguard/SKILL.md. |
| PreToolUse | `Bash` | `pre-bash-dev-server-block.js` | Block unattended dev server launches outside tmux |
| PreToolUse | `Read` | `pre-read-size-advisory.js` | Advisory: surface when a wholesale Read targets a file verifiably over ~200 lines within a bounded probe (50 MiB cap, 1 MiB scan window) |
| PreToolUse | `Write\|Edit\|MultiEdit` | `config-protection.js` | Block modifications to linter/formatter config files |
| PreToolUse | `mcp__.*` | `mcp-health-check.js` | Check MCP server health before MCP tool execution |
| PreCompact | `*` | `pre-compact.js` | Save state before context compaction |
| PostToolUse | `Write\|Edit\|MultiEdit\|Bash` | `check-design-document.sh` | [STATE] Flag design docs for review gate |
| PostToolUse | `Write\|Edit\|MultiEdit` | `go-post-edit.sh` | gofmt/goimports/go vet on .go files |
| PostToolUse | `Bash` | `post-commit-consume-marker.sh` | [CLEANUP] Consume codex marker after successful commit |
| PostToolUse | `Bash` | `post-pr-consume-marker.sh` | [CLEANUP] Consume PR review marker after successful gh pr create |
| PostToolUse | `Bash` | `post-merge-confirm-bypass.sh` | [CLEANUP] Confirm or release pre-merge skip-pr-grind bypass after gh pr merge |
| PostToolUse | `Bash` | `codex-nudge-precreate.sh` | [NUDGE] Non-gating: fire @codex review on successful gh pr create so Codex gets its full pre-merge window (ADR 0024 revisit #1 / #473) |
| PostToolUse | `Bash` | `post-bash-pr-created.js` | Log PR URL and provide review command after PR creation |
| PostToolUse | `Edit` | `post-edit-format.js` | Auto-format JS/TS files after edits |
| PostToolUse | `Edit` | `post-edit-console-warn.js` | Warn about console.log statements after edits |
| PostToolUse | `mcp__plugin_claude-mem_mcp-search__.*` | `post-memory-recall-reminder.sh` | [REMINDER] Verify-before-assert nudge after claude-mem recall (stale-by-default LEAD, not ground truth) |
| PostToolUseFailure | `mcp__.*` | `mcp-health-check.js` | Track failed MCP tool calls, mark unhealthy servers |
| PostToolUseFailure | `Bash` | `check-design-document.sh` | [STATE] Flag design docs changed by a Bash call that exited non-zero (delivered to PostToolUseFailure, not PostToolUse) [#921] |
| Stop | `*` | `session-end.js` | Persist session state after each response |
| Stop | `*` | `cost-tracker.js` | Track token and cost metrics per session |
| Stop | `*` | `desktop-notify.js` | Native desktop notification when session ends |
| SessionEnd | `*` | `session-end-marker.js` | Session end lifecycle marker |

`observe.sh` (continuous-learning-v2 capture) is opt-in and not registered here: install its two hooks in `~/.claude/settings.json` as [`skills/continuous-learning-v2/SKILL.md`](../skills/continuous-learning-v2/SKILL.md) describes (#1315).

## Payload cwd (#912)

`pre-commit-gate.sh`, `pre-pr-gate.sh`, `pre-merge-gate.sh`, and `ref-ff-gate.sh` resolve the repo from the PreToolUse payload's `cwd` (`hooks/gate-scripts/lib/resolve-repo-dir.sh`). An empty or relative `cwd` is `block-unresolvable`. These gates do not fall back to the hook process directory: under cursor-agent that directory can be the plugin cache inside `~/.claude`, a different repo's markers. The host has to send the session directory as an absolute path.

Resolution runs only after the command matched, so a Bash call that is not `git commit`, `gh pr create`, or `gh pr merge` is unaffected by the first three. When it did match, the gate blocks and prefixes the resolver's reason (`the hook payload has no absolute cwd…`).

`ref-ff-gate.sh` is registered on every Bash call, so a missing cwd is deferred until the command is known to be a merge, a pull, or an unresolved word that might be one. `pwd`, and git builtins that cannot move a ref, still exit 0. A real `git merge` / `git pull` blocks, with the same reason unless an earlier operand check has already blocked it.

The two Codex nudge hooks call the same resolver and exit 0 unless it returns `proceed`. A missing cwd skips the nudge. It does not block the tool call.

## Launch form (#713 / ADR 0049)

Registrations that launch through `hooks/gate-scripts/lib/contained-launch.sh` use exec
form (command + args, no shell): a committed settings.json `env` block can no longer
silence them via the outer `/bin/sh`, and the first hop runs `#!/bin/bash -p`, which
ignores SHELLOPTS/BASHOPTS, skips BASH_ENV and ENV, and refuses to import shell functions.
The launcher exits 2 with no output when a client drops `args` (closes R7), and converts a
launch failure that never produced a decision into the registration's declared disposition
(closes R8 — first arg `closed` or `open`). A timeout, a kill or a missing launcher is out of
its reach, so every `closed` PreToolUse gate also carries `onFailure: "block"` (see below).
Remaining residual, tracked in #777: R3 (XDG_CONFIG_HOME and BUSDRIVER_ORIG_HOME are no longer
forwarded).

### A gate that cannot answer blocks (#1317)

With `onFailure: "block"`, Claude Code 2.1.295 or later refuses the tool call when the gate
times out, is killed, cannot start, or prints broken JSON. Older versions ignore the field and
let the call run. `scripts/ci/validate-hooks.js` requires the field on every `closed` PreToolUse
gate and refuses it anywhere else.

The refusal reads `timed out; blocking because onFailure is "block"` or `failed; blocking …`.
For a timeout, try again when the machine is less busy. If every call is refused because a file
is missing, the plugin folder was removed or replaced during the session: restart Claude Code.

### Per-gate notes

- **`pre-merge-gate.sh`** — also R9: PR_GRIND_CODEX_RETRIGGER is no longer forwarded, so
  this gate's non-gating missing-Codex advisory (codex_none_warning, read-only, posts
  nothing) no longer honours the kill switch: an operator with `=0` now gets its bounded
  `gh` read and its warning at merge time. Outbound `@codex review` comments stay
  suppressed — the two nudge registrations that post are deliberately left in shell form.
- **`codex-nudge-premerge.sh`, `codex-nudge-precreate.sh`** — DELIBERATELY LEFT IN SHELL
  FORM, not migrated. Exec form cannot forward `$PR_GRIND_CODEX_RETRIGGER`: `env -i` strips
  it, and these hooks run their delegate (codex-nudge-if-expected.sh → codex-retrigger.sh)
  as a CHILD of that sterile process, so under exec form `PR_GRIND_CODEX_RETRIGGER=0` would
  stop suppressing outbound `@codex review` comments. They are non-gating, so an
  outer-shell SHELLOPTS=noexec silencing them is not a gate bypass — it only skips a
  nudge. The exact command strings are pinned verbatim by `scripts/ci/validate-hooks.js`.

## Helper-scan ceiling (#1109)

`pre-implementation-gate.sh` runs `hooks/gate-scripts/lib/marker_check.py` on every Bash command, including when no design review is pending. The walk looks for `lease_slot.py` and `audit_append.py`. It walks a command of at most 32,768 characters in full (`_HELPER_SCAN_MAX`, the same bound as `cmdword._LEX_READING_MAX`). Before that, the gate refuses a Bash payload over 262,144 bytes (`_INPUT_CEILING`) with `Tool input too large to classify`. That limit counts the bytes of the JSON payload, not the characters of the decoded command, so a heavily escaped command can reach it first.

A longer command skips that walk. If the text contains `lease_slot` or `audit_append` (matched case-folded, so `LEASE_SLOT` counts, on any filesystem), the gate blocks it as a direct call to that helper. Otherwise the verdict is `BLOCK_UNSCANNABLE` and the tool call is refused with:

```text
BLOCKED: this command is too large or too deeply nested for the gate to determine whether it invokes a gate-state helper.
```

A scan that runs out of budget gets the same verdict, unless the text contains `lease_slot` or `audit_append`: then it is blocked as a direct call to that helper (`BLOCKED: Cannot call <helper> directly.`), even when the name appears only as data. Split the command, or write the long content to a file. The old walk of a 65,536-character command took longer than the 5 second hook deadline, and a hook that emits no decision is an allow (#553). The cap is what makes the gate decide instead.

`cmdword.is_file_mod` uses the same ceiling for a different check, and only while a design review is pending. Past 32,768 characters, a command that holds `#` or `$`, and any heredoc-shaped command, is classified as a write without finishing that reading. When `marker_check` already returned `BLOCK_UNSCANNABLE`, the operator sees the "too large" block first. That message is not the design-review block.

## `git worktree list` (#962)

While a design review is pending, `pre-implementation-gate.sh` asks `cmdword.is_file_mod` whether a Bash command writes. `git worktree` is not a read: `add`, `move`, `remove`, and `prune` write. Only `worktree list` is cleared, and only when every token after `list` is one of `--porcelain`, `-z`, `-v`, or `--verbose`. A positional, a bare `--`, an expansion, or any other option stays a write.

The subcommand token has to be the bare word `worktree`. Every token between `git` and that word has to be free of `$`, a backtick, `*`, `?`, `[`, and `{`, so `git -C /literal/path worktree list` can clear and `git -C "$repo" worktree list` cannot. Quoting is not visible to the classifier. `--help` or `--version` in front of `worktree list` does not clear: `--help` turns the line into `git help worktree`, which runs the configured help viewer, and `--version` runs `git version` instead. `stash list`, `stash show`, and `config --get` stay writes. If `cmdword.py` did not import, the fallback pattern treats every `git ` command as a write, including a clean `worktree list`.

## Removed in hook-runtime perf part 1a

Fourteen non-gate registrations were deleted to cut the per-call cost. A Bash call now launches 19 registrations instead of 27, and no Stop hook runs synchronously. No gate changed. Part 1d (#1315) then made the two `observe.sh` registrations opt-in, so a Bash call launches 17. Spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md`.

What an operator can notice:

- **pre-bash-tmux-reminder** (strict profile only): the two reminder lines "[Hook] Consider running in tmux for session persistence" and "[Hook] tmux new -s dev  |  tmux attach -t dev". They appeared outside tmux on non-Windows, before a command containing npm, pnpm or bun install/test, any `yarn ` command, cargo build, make, docker, pytest, vitest or playwright.
- **pre-bash-git-push-reminder** (strict profile only): the reminder before `git push`.
- **auto-tmux-dev**: none. It never emitted `updatedInput`, so it never changed a command.
- **governance-capture**: with `ECC_GOVERNANCE_CAPTURE=1`, the `[governance] {...}` stderr line. It never wrote the governance_events table.
- **session-activity-tracker**: rows in `~/.claude/metrics/tool-usage.jsonl`. It wrote them only when `ECC_SESSION_ID` or `CLAUDE_SESSION_ID` was set in the hook's environment, and nothing in busdriver reads that file.
- **post-bash-command-log**: none. As registered, it wrote neither log.
- **stop-format-typecheck + post-edit-accumulator**: at Stop, the batch formatter `--write` on JS/TS files edited this turn (with Biome, `biome check --write`: formatting plus safe lint fixes), and `tsc --noEmit` errors on stderr. Edit of JS/TS is still formatted (and, with Biome, lint-fixed) at once by post-edit-format. Write and MultiEdit of JS/TS are no longer formatted or lint-fixed, and nothing typechecks at Stop.
- **quality-gate**: depends on two settings.
  - Default: check-only runs whose output printed only with `ECC_QUALITY_GATE_STRICT=true`.
  - With `ECC_QUALITY_GATE_FIX=true`: `--write` on .json/.md (Biome or Prettier) and Prettier `--write` on JS/TS, after Edit, Write or MultiEdit; also `gofmt -w` (go-post-edit still does this) and ruff format on .py.
  - With strict on and fix off: `gofmt -l`, with its "[QualityGate] gofmt check failed for <path>" (or "[QualityGate] gofmt failed for <path>") stderr warning.
- **doc-file-warning**: the `additionalContext` warning on Write of ad-hoc doc names (NOTES, TODO, SCRATCH…).
- **design-quality-check**: the stderr hint after frontend edits.
- **check-console-log**: the Stop-time warning for console.log in tracked .js/.jsx/.ts/.tsx files that differ from HEAD. It skipped tests, config, scripts/, __tests__/ and __mocks__/. post-edit-console-warn still warns after Edit; after Write or MultiEdit nothing warns.
- **post-bash-build-complete**: the stderr notice after build commands.

The ECC upstream paths are recorded in `.upstream-sources.json` `rejected[]` (ADR 0062). The upstream sync still reports each one as a new candidate; that record is the answer to it.

**evaluate-session** (Stop) was withdrawn later by [ADR 0066](../docs/adr/0066-withdraw-evaluate-session.md). It counted the transcript's user lines on every turn and wrote two stderr lines that Claude never received. What an operator can notice: its `[ContinuousLearning]` lines (the message count and learned-skills path, or "Session too short" below the threshold) no longer appear in the transcript's hook records.
