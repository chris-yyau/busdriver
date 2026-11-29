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
| PreToolUse | `Bash` | `auto-tmux-dev.js` | Auto-start dev servers in tmux with directory-based session names |
| PreToolUse | `Bash` | `pre-bash-tmux-reminder.js` | Reminder to use tmux for long-running commands |
| PreToolUse | `Bash` | `pre-bash-git-push-reminder.js` | Reminder before git push to review changes |
| PreToolUse | `Write\|Edit\|MultiEdit` | `gateguard-fact-force.js` | [GATE] GateGuard: force impact facts (importers, affected API) before editing. Contained under env -i like the wrapped gates (#616); consent is an out-of-tree marker under the operator's passwd home, not an env var. --fail-open because GateGuard guards no boundary — see skills/gateguard/SKILL.md. |
| PreToolUse | `Bash` | `gateguard-fact-force.js` | [GATE] GateGuard: force blast-radius + rollback facts before a destructive command. Contained under env -i like the wrapped gates (#616); consent is an out-of-tree marker under the operator's passwd home, not an env var. --fail-open because GateGuard guards no boundary — see skills/gateguard/SKILL.md. |
| PreToolUse | `Bash` | `pre-bash-dev-server-block.js` | Block unattended dev server launches outside tmux |
| PreToolUse | `Write` | `doc-file-warning.js` | Doc file warning: warn about non-standard documentation files |
| PreToolUse | `Read` | `pre-read-size-advisory.js` | Advisory: surface when a wholesale Read targets a file verifiably over ~200 lines within a bounded probe (50 MiB cap, 1 MiB scan window) |
| PreToolUse | `Write\|Edit\|MultiEdit` | `config-protection.js` | Block modifications to linter/formatter config files |
| PreToolUse | `mcp__.*` | `mcp-health-check.js` | Check MCP server health before MCP tool execution |
| PreToolUse | `Bash\|Write\|Edit\|MultiEdit` | `governance-capture.js` | Capture governance events. Enable with ECC_GOVERNANCE_CAPTURE=1 |
| PreToolUse | `*` | `observe.sh` | Capture tool use observations for continuous learning |
| PreCompact | `*` | `pre-compact.js` | Save state before context compaction |
| PostToolUse | `Write\|Edit\|MultiEdit\|Bash` | `check-design-document.sh` | [STATE] Flag design docs for review gate |
| PostToolUse | `Write\|Edit\|MultiEdit` | `go-post-edit.sh` | gofmt/goimports/go vet on .go files |
| PostToolUse | `Bash` | `post-commit-consume-marker.sh` | [CLEANUP] Consume codex marker after successful commit |
| PostToolUse | `Bash` | `post-pr-consume-marker.sh` | [CLEANUP] Consume PR review marker after successful gh pr create |
| PostToolUse | `Bash` | `post-merge-confirm-bypass.sh` | [CLEANUP] Confirm or release pre-merge skip-pr-grind bypass after gh pr merge |
| PostToolUse | `Bash` | `codex-nudge-precreate.sh` | [NUDGE] Non-gating: fire @codex review on successful gh pr create so Codex gets its full pre-merge window (ADR 0024 revisit #1 / #473) |
| PostToolUse | `Bash` | `post-bash-pr-created.js` | Log PR URL and provide review command after PR creation |
| PostToolUse | `Bash` | `post-bash-build-complete.js` | Async hook for build analysis |
| PostToolUse | `Edit\|Write\|MultiEdit` | `quality-gate.js` | Run quality gate checks after file edits |
| PostToolUse | `Edit` | `post-edit-format.js` | Auto-format JS/TS files after edits |
| PostToolUse | `Edit` | `post-edit-console-warn.js` | Warn about console.log statements after edits |
| PostToolUse | `Bash\|Write\|Edit\|MultiEdit` | `governance-capture.js` | Capture governance events from tool outputs. Enable with ECC_GOVERNANCE_CAPTURE=1 |
| PostToolUse | `Edit\|Write\|MultiEdit` | `post-edit-accumulator.js` | Accumulate edited JS/TS file paths for batch format/typecheck at Stop |
| PostToolUse | `Edit\|Write\|MultiEdit` | `design-quality-check.js` | Frontend design quality hints after editing UI files |
| PostToolUse | `*` | `observe.sh` | Capture tool use results for continuous learning |
| PostToolUse | `*` | `session-activity-tracker.js` | Record sanitized tool activity metrics to ~/.claude/metrics/ |
| PostToolUse | `mcp__plugin_claude-mem_mcp-search__.*` | `post-memory-recall-reminder.sh` | [REMINDER] Verify-before-assert nudge after claude-mem recall (stale-by-default LEAD, not ground truth) |
| PostToolUse | `Bash` | `post-bash-command-log.js` | Audit log bash commands to ~/.claude/bash-commands.log |
| PostToolUseFailure | `mcp__.*` | `mcp-health-check.js` | Track failed MCP tool calls, mark unhealthy servers |
| PostToolUseFailure | `Bash` | `check-design-document.sh` | [STATE] Flag design docs changed by a Bash call that exited non-zero (delivered to PostToolUseFailure, not PostToolUse) [#921] |
| Stop | `*` | `check-console-log.js` | Check for console.log in modified files |
| Stop | `*` | `session-end.js` | Persist session state after each response |
| Stop | `*` | `cost-tracker.js` | Track token and cost metrics per session |
| Stop | `*` | `stop-format-typecheck.js` | Batch format + typecheck all JS/TS files edited this session |
| Stop | `*` | `desktop-notify.js` | Native desktop notification when session ends |
| Stop | `*` | `evaluate-session.js` | Evaluate session for extractable patterns (continuous learning) |
| SessionEnd | `*` | `session-end-marker.js` | Session end lifecycle marker |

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
(closes R8 — first arg `closed` or `open`). Remaining residual, tracked in #777: R3
(XDG_CONFIG_HOME and BUSDRIVER_ORIG_HOME are no longer forwarded).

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

## Gate state and git exclude (#1147, #1158)

The gates write `<repo>/<state-dir>/` before the command they gate runs. In a repo whose `.gitignore` does not list those files, `git add -A && git commit` stages them. `hooks/gate-scripts/lib/exclude-state.sh` hides the untracked copies. It never blocks and never fails its caller. A failure is one line on stderr, and the files stay stageable.

The block, for a state directory `<sd>` the caller already sanitized:

```
# busdriver gate state: /<sd>/ (#1147, added automatically)
/<sd>/*.local
/<sd>/*.local.*
/<sd>/litmus-state.md
/<sd>/litmus-review.lock
/<sd>/litmus-review.lock.probe.*
/<sd>/bypass-log.jsonl
/<sd>/review-metrics.jsonl
/<sd>/*.log
/<sd>/_backstop/
/<sd>/ultra-oracle/
/<sd>/oracle-max/
/<sd>/builtin-review-*.hash
```

An exclude rule hides untracked paths. A tracked skip file stays visible to `resolve-repo-dir.sh`. A re-include that should win belongs in `.gitignore`, which outranks `info/exclude`. The helper appends missing lines and does not rewrite the file. A block it just appended is last, so those rules outrank an earlier `!` line in the same file. A `!` the operator adds afterwards stays after the block and re-includes that path: the rule is already present, so the helper does not append it again. Two hooks can append the same line twice, which is harmless.

**This repo.** SessionStart (`load-orchestrator.sh`) appends the `.claude` block to the session repo's `info/exclude`, the git common dir, shared by every linked worktree. When `BUSDRIVER_STATE_DIR` is set it appends that directory too. When the session started in a subdirectory it also appends a literal block for `<prefix>.claude`, the path `git rev-parse --show-prefix` reports, with `*`, `?`, `[`, and `\` escaped. The pre-commit gate appends the block for the state directory it resolved, and only after the command matched `git commit` and the repo resolved. A repo neither writer has seen gets no per-repo rules. `git -C <other> add -A` from such a session is what the global file below covers, and only for `.claude`.

The non-literal state directory has to be one dot-named directory at the repo root (`.claude`, `.bd`). Empty, absolute, a `..` component, or a character outside `[A-Za-z0-9._/-]` falls back to `.claude` before that test. `src/`, `.config/src/`, and a state directory at the repo root add nothing: a root rule such as `/*.log` would hide the user's own files. The literal subdirectory form skips that fallback and accepts any relative name without a `..` component or a control character.

The path is `<git-common-dir>/info/exclude`. The lookup unsets `GIT_DIR`, `GIT_COMMON_DIR`, `GIT_WORK_TREE`, and `GIT_INDEX_FILE`, so an inherited `GIT_DIR` cannot name a different repo. The helper appends only when the path is absent or is a regular file with one hard link, and neither it nor its parent is a symlink. Otherwise stderr is `busdriver: <path> is not a regular file; .local state files there stay stageable (#1147)`. A file it cannot read, or an append that fails, says the files stay stageable and returns. A directory that is not a git repo returns with no output.

**Every repo.** SessionStart also appends the `.claude` block, and only that block, to `~/.config/git/ignore` of the account home from the password database. A custom `BUSDRIVER_STATE_DIR` is absent from this file. The write runs only while git reads that exact path: `core.excludesFile`, from system and global config read at `/` (so `include.path` counts), is unset or names it. A repo-local `core.excludesFile` still replaces the global file inside that repo. The per-repo `info/exclude` rules above still apply there.

The global write does not run, and stderr says `.local state files in other repos stay stageable (#1158)`, when any of these hold:

- `$HOME` is not the password-database home, `XDG_CONFIG_HOME` is set to something other than `$HOME/.config`, or any of `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM`, and `GIT_CONFIG_NOSYSTEM` is set. A project `settings.json` `env` block can supply those, and the helper would otherwise append to the file they point at.
- `core.excludesFile` is empty, names another file, or cannot be read.
- `~/.config` or `~/.config/git` is reached through a symlink, or `ignore` is not a regular file this account owns, with one link, opened without following a symlink.

Same precedence as `info/exclude`: a block just appended is last, and a later `!` the operator adds is left where they put it. When the global write refuses, SessionStart also puts that stderr line in the session context under the heading `Git State Exclusion (SessionStart)`.

## Design-review lease and another repository (#1081)

`skip-design-review.local` is a lease on the repository whose working directory the pre-implementation gate is in. `$STATE_DIR` is relative, so the lease covers a gated write into that repository, or into a linked worktree that shares its marker directory. A write that lands under another repository's pending design review is outside that lease.

The gate also anchors, best-effort, on literal absolute redirect targets, `tee` targets, and `git -C <absolute>` when that git invocation itself modifies files (`write_anchors` in `hooks/gate-scripts/lib/gitcmd_detect.py`, called from `pre-implementation-gate.sh`). Every pending repository the command reaches is weighed. A pending review in the session repo cannot vouch for another one. The block then names the other repository.

These spellings stay on the payload-cwd anchor, the reading from before #1081: `$VAR`, `~`, `{a,b}`, a relative path, `..`, `git --git-dir` / `--work-tree`, `cp` / `mv` / `sed -i` and other verb operands, and an interpreter that opens the file itself. A lease in the session repo still carries that write.

A scan that does not finish is not a block of its own. The hook's timeout expiry is an allow, so the extra-repo scan runs in its own process group and is killed at its deadline, and a command longer than 65536 characters contributes no extra anchors. The scan probes at most 16 other marker directories. When a review is already pending, that incomplete scan refuses the lease. When nothing is pending, the command is allowed, and a repository the scan did not reach stays unchecked.

`[[ $a > /other/repo/x ]]` is anchored on `/other/repo` even though the shell reads `>` as a comparison. That anchor can block only when `/other/repo` has a pending review.

When the lease was not used, the block leads with one of these lines. The pending review still blocks the write. The line only says why the skip file did not authorize it.

- `Not every repository this command writes into could be checked in time, so a skip lease in <state-dir> here was not used: it covers only this repository, and the command may reach another.` The scan was cut short.
- `The design review this write is held to belongs to <anchor>, not to the repository this hook runs in (<cwd>). A skip lease in <state-dir> here covers only that repository, so it was not used.` The pending review is the other repository's.

## A python-shaped wrapper operand and the helper guard (#1184)

The helper guard in `hooks/gate-scripts/lib/marker_check.py` runs on every Bash tool call. The operator's own terminal is outside the hook. It blocks a command that invokes `lease_slot.py` or `audit_append.py` (a glob or a stem that reaches either name counts, so `list_lease_slots.py` counts). The block text is:

```
BLOCKED: Cannot call <helper> directly.
This script is internal to the review loop and should only be invoked by run-review-loop.sh after a genuine review pass.
Run /litmus instead.
```

That text matches a direct call. It is the wrong recovery for the over-block below. The guard is unconditional, and no skip file lifts it.

Behind a wrapper (`_starts_with_wrapper`), the guard used to take the first word whose basename starts with `python` as the interpreter. A wrapper option or operand spelled that way took the slot, and the real interpreter was then read as its script, so the helper beside it was allowed:

```
env -u python3 python3 …/lease_slot.py
timeout -s python3 5 python3 …/lease_slot.py
flock -w 1 /tmp/python-lock python3 …/lease_slot.py
```

Telling the operand from the interpreter needs each flag's arity, which this file does not carry. The ambiguous shape is refused the way an unresolved command word is (#553). All three have to hold: some word at or before the first `python*` candidate is a flag (`-…`) or one of `flock`, `chroot`, `su`, `runuser`, `script`, `timeout`; a later word is a python interpreter name (`python`, `python3`, `python3.13t`, matching `python(?:[0-9]+(?:\.[0-9]+)*t?)?`); a helper name anywhere in that segment blocks.

A read of that shape that only mentions a helper is blocked too:

```
env grep -e python -e python3 …/lease_slot.py
env -i python3 safe.py python3 …/lease_slot.py
```

So is `<helper> --self-check` behind the same shape. `/litmus` does not clear a mention. Run that read in the operator's own terminal.
