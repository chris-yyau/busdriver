# Busdriver

[![CI](https://github.com/chris-yyau/busdriver/actions/workflows/tests.yml/badge.svg)](https://github.com/chris-yyau/busdriver/actions/workflows/tests.yml)
[![Security](https://github.com/chris-yyau/busdriver/actions/workflows/security.yml/badge.svg)](https://github.com/chris-yyau/busdriver/actions/workflows/security.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/chris-yyau/busdriver/badge)](https://scorecard.dev/viewer/?uri=github.com/chris-yyau/busdriver)

The adult supervision your AI coding agent didn't ask for but desperately needs.

Busdriver is a [Claude Code plugin](https://docs.anthropic.com/en/docs/claude-code/plugins) that turns process into enforcement. It carries a 6-phase development pipeline, the review and dispatch orchestration around it, and a set of hook-backed gates that block the tool call itself. Claude literally cannot talk its way out of it.

Think of it as the designated driver for your codebase — it won't let Claude leave the bar until the code review passes.

## What it does

| Phase | What happens |
|-------|-------------|
| **1. Brainstorming** | Explore intent, requirements, and design before writing code |
| **2. Planning** | Produce task lists with file paths, commands, expected output |
| **3. Worktree** | Create isolated git worktree, verify baseline tests pass |
| **4. Execution** | Tests (TDD ordering advisory, opt-in via `/tdd`), code review, reviewer dispatch |
| **5. Verification** | Build + lint + tests, security scan, specialist review agents |
| **6. Finishing** | Commit (litmus-reviewed), PR or merge, worktree cleanup |

Small, specific tasks (bug fix, typo, config tweak) skip straight to Phase 4. Everything else goes through the full pipeline.

## Gates

Eight hook-enforced gates. Most run as PreToolUse hooks, so a block rejects the tool call itself rather than asking Claude to comply — it cannot rationalize its way past one. Blueprint review is the exception: it runs after a plan is written and never blocks that write — it arms the pre-implementation gate, which refuses the next implementation write instead.

Careful guard is advisory and raises a confirmation prompt instead of refusing. The refusing gates are built to fail closed, but the exact disposition of each — what happens when a hook errors, and which paths arm a gate in the first place — is a per-gate detail that belongs with the gate rather than here. Read [docs/observability.md](docs/observability.md) and `docs/adr/` before relying on a specific failure mode.

| Gate | Trigger | What it blocks |
|------|---------|---------------|
| **Litmus (commit)** | `git commit` | Blocks the commit until code review passes |
| **Litmus (PR)** | `gh pr create` | Blocks the PR until a Codex deep multi-lens pass **and** an independent read-only Opus Security/Bugs backstop both pass. The PR marker is refused without a fresh PASS backstop artifact matching `base...HEAD` |
| **Blueprint review** | Plan/design doc written | Blocks implementation code while plans are unreviewed |
| **Pre-implementation** | `Write`/`Edit` of code files | Blocks writes while design docs lack `<!-- design-reviewed: PASS -->` |
| **Pre-merge** | `gh pr merge` | Blocks the merge until pr-grind declares the PR clean at its live HEAD |
| **Ref fast-forward** | `git merge` / `git pull` on a protected branch | Blocks a fast-forward of that branch. A fast-forward creates no commit object, so the commit and PR gates never see it. One way past: an operator marker naming the exact commit, spent by `git merge --ff-only <oid>`. `git pull` there is refused outright — the commit it would land does not exist locally yet, so nothing can authorize it |
| **Careful guard** | Destructive Bash (`rm -rf`, `git reset --hard`, …) | Raises a confirmation prompt |
| **Freeze guard** | `.claude/freeze-scope.local` present | Restricts edits to the investigation scope during debugging |

pr-grind's fix commit does not pass through a PreToolUse hook. `scripts/dispatcher-commit-block.sh` runs `git commit` in its own process, and before that commit it launches the same pre-commit gate `hooks.json` launches (`contained-launch.sh` with disposition `closed`, then `sanitized-gate.sh` `pre-commit-gate.sh`). The payload describes the command as `git commit -m pr-grind`, the form `commit_scope.py` certifies, so a docs-only staged set still takes the [ADR 0044](docs/adr/0044-docs-only-commit-carve-out.md) carve-out. The gate allows only by exiting 0 and printing nothing. Any other result is an `env` bail and the staged index is left untouched. That launch passes only a fixed `PATH=/usr/bin:/bin` and `CLAUDE_PLUGIN_ROOT`. `BUSDRIVER_STATE_DIR` is not visible to it, so the gate reads the default state directory, and a split override blocks rather than allows (#1065, ADR 0016). Neither the dispatcher nor `contained-launch.sh` sets a deadline on this launch. The 10-second `timeout` in `hooks.json` belongs to the hook runner, and when it expires the runner lets the command proceed. Here a gate that never exits stalls the fix round instead, and nothing is committed.

A message-only amend skips that same commit litmus when `hooks/gate-scripts/pre-commit-gate.sh` sees three things together: no merge in progress, an empty index (`git diff --cached --quiet`), and `hooks/gate-scripts/lib/commit_scope.py --amend` accepting the whole hook payload as one `git commit --amend`. Besides `--amend` exactly once, the other words may only be `-q` / `--quiet` and a message source: `--no-edit`, or `-m` / `--message` with its operand, or `--message=…` / `-m…`. A `$`, backtick, or newline inside the message has to sit in single quotes (`'it'\\''s'`, `'Use $ for end of line'`), and a `#` that starts a word is a comment, so it has to be quoted or attached (`'fix #12'`, `fix#12`). A pathspec, `-a`, `--amend` with no message source, a second command, `cd`, or an assignment is a normal commit and needs a review. Staged content on an amend needs a review too (#1175).

The pre-merge allow is `.claude/pr-grind-clean.local`, written by `/pr-grind` Completion through `scripts/pr-grind-clean-marker.sh` as its own Bash call before `gh pr merge`. The merge command has to name the PR (`gh pr merge 181 --squash`); a bare `gh pr merge` cannot tell which PR the marker is for, and the file is left in place. The marker's first line is `<PR number> <40-hex reviewed head>`, it is an untracked regular file, and the gate honours it for 7200 seconds from its mtime, then re-checks CI. Which checks count is `.github/required-checks.lock` on the live tip of the PR's base branch, read from GitHub and confirmed still that tip after the read (#1210). A base with no such file, or an empty `required` list, counts every check except names matching `CodeScene`. The checkout's copy, and the copy on the PR head, are not that lock. The marker is always under `.claude`: a `BUSDRIVER_STATE_DIR` that names another directory is invisible to this gate. A symlink, a copy the repository tracks, or the writer and the merge in one Bash call does not get through — the hook runs before bash, so the call cannot see a marker it has not written yet (#1167).

### Escape hatches

The three review gates take a skip file. Each is gitignored and meant to be created by the operator, in their own terminal:

```bash
touch .claude/skip-litmus.local          # commit + PR review — single-use
touch .claude/skip-design-review.local   # pre-implementation — lease: 20 writes / 1h
touch .claude/skip-pr-grind.local        # pre-merge — deferred; see docs/observability.md
```

Consumption is logged to `.claude/bypass-log.jsonl`. Treat that log as a record of skip-file and merge-authorization activity, not as a complete audit of every gate execution — what each gate does and does not record varies (the litmus skip paths log best-effort: a failed write does not stop the bypass, so absence of a skip-consumption event is not proof that no litmus bypass occurred), and the event taxonomy in [docs/observability.md](docs/observability.md) is the source of truth.

A file younger than 30 seconds is rejected. Treat that as a **timing heuristic, not an authentication boundary**: it raises the cost of an agent arming its own bypass inside a single turn, but nothing here establishes that a human created the file. Detection, not prevention.

The old environment-variable bypasses (`SKIP_LITMUS`, …) were removed in [#325](https://github.com/chris-yyau/busdriver/pull/325) / ADR 0016: a committed `settings.json` `env` block is merged into the session, which made env-based skips a PR-injectable bypass lever. Gate env is now sanitized.

That closed the `env` lever, not the settings file. A committed `.claude/settings.json` can still switch the gates off wholesale: `disableAllHooks: true` is honoured from repository-controlled settings and silences every hook, exec-form registrations included (measured — see the probe table in [ADR 0049](docs/adr/0049-hook-exec-form-launch-boundary.md), where it is recorded as residual **R1**). No plugin can close it, because no hook runs to do the closing. Treat it as a **platform limit**: the mitigations are all out-of-repo — a global `core.hooksPath`, branch protection's required checks, and reading a PR's settings diff before checking the branch out. `tests/test-disable-all-hooks-r1.sh` pins busdriver's own tree clean of the key; that protects this repository, not yours.

Full consumption semantics, the audit event taxonomy, and the per-repo opt-in files are in **[docs/observability.md](docs/observability.md)**.

## Reviewers and agents

7 agents and 37 skills ship with the plugin. Language pattern libraries, framework guides and per-language reviewers do not — the model covers those (ADR 0048, ADR 0062). Every diff gets the same reviewers whatever the language:

| Change | Reviewer |
|--------|----------|
| Any code change | `code-reviewer` |
| Security-sensitive changes | `security-reviewer`, in addition |

Build failures go to `busdriver:systematic-debugging`. Plus architect, planner, TDD guide, the `pr-grinder` and `pr-security-backstop` workers behind pr-grind and litmus, and a 5-voice council for ambiguous decisions. See `agents/` and `skills/` for the full inventory.

## Install

```bash
claude plugin marketplace add github:chris-yyau/busdriver
claude plugin install busdriver@busdriver
```

**Requires [Claude Code](https://docs.anthropic.com/en/docs/claude-code)** as the host harness. OpenCode is *not* supported — the `opencode/` port was removed in [#251](https://github.com/chris-yyau/busdriver/pull/251) and must not be restored.

## Review CLI

Set `BUSDRIVER_REVIEW_CLI` to choose your review backend:

| Value | Behavior |
|-------|----------|
| `auto` (default) | Detects: codex > agy > built-in agent fallback |
| `codex` | OpenAI Codex CLI (`npm install -g @openai/codex`) |
| `agy` | Google Antigravity (`agy`) CLI — successor to the Gemini CLI |
| `builtin` | Built-in code-reviewer agent (always available, less independent) |
| `none` | Disable the review gate (logs a warning on every commit) |

**Without any external CLI:** auto-detection falls back to the built-in code-reviewer agent. Commits are still reviewed, but by the same model that wrote the code — less independent. Run `node scripts/doctor.js` to see your effective reviewer.

### Optional CLIs

| CLI | Used by | Install |
|-----|---------|---------|
| **[Codex](https://github.com/openai/codex)** | Review gate (default), blueprint review, council, brainstorming in-repo reuse (default) | `npm install -g @openai/codex` |
| **[Antigravity (agy)](https://antigravity.google/docs/cli/)** | Blueprint review, council, code review, `agy-prose`, brainstorming divergent options (default) | See the linked docs |
| **Grok (xAI Grok Build)** | Council Researcher, blueprint review reviewer 3, brainstorming prior art (defaults) | See xAI Grok Build docs. Review also needs the sandbox profile below |

### Per-role routing (optional)

By default every feature shares one CLI. For per-role control, create `.claude/busdriver.json`:

```json
{
  "version": 1,
  "defaults": { "primary": "auto", "fallback": "builtin" },
  "routes": {
    "blueprint-review.reviewer_1": ["agy"],
    "blueprint-review.reviewer_2": ["codex"],
    "council.pragmatist": ["agy"],
    "council.critic": ["codex"],
    "council.researcher": ["grok"],
    "brainstorming.prior_art": ["grok"],
    "brainstorming.in_repo": ["codex"],
    "brainstorming.divergent": ["agy"]
  }
}
```

Each route is an ordered fallback chain — first element primary, later elements tried if the primary is missing. Roles not listed inherit from `defaults`. User-level defaults go in `~/.claude/busdriver.json`.

**Precedence:** env var > project config > user config > defaults > auto-detect

| Feature | Role | Config key | Default |
|---------|------|-----------|---------|
| Code review | Reviewer | `litmus.reviewer` | auto |
| Blueprint review | Reviewer 1 | `blueprint-review.reviewer_1` | agy |
| Blueprint review | Reviewer 2 | `blueprint-review.reviewer_2` | codex |
| Council | Pragmatist | `council.pragmatist` | agy |
| Council | Critic | `council.critic` | codex |
| Council | Researcher | `council.researcher` | grok |
| Brainstorming | Prior art (Step 2.6) | `brainstorming.prior_art` | grok |
| Brainstorming | In-repo reuse (Step 2.6) | `brainstorming.in_repo` | codex |
| Brainstorming | Divergent options (Step 2.6) | `brainstorming.divergent` | agy |

Council architect, skeptic, and the design-review arbiter are not configurable — they use Claude's Agent tool.

A missing route CLI does not by itself drop the voice: resolution moves on to the route's next entry, then `defaults`, then the role's default CLI from the table above. A council voice drops — recorded as (unavailable) — only when resolution ends at `none`, which is what a council role resolves to when its default CLI is missing too. Brainstorming's Step 2.6 roles work the same way: a role that ends at `none` is reported as `not dispatched` and brainstorming continues without it. Append `"none"` as the terminal entry — `["agy", "none"]` — to stop there, keep the lens pure, and let the voice drop. Architect always runs in-context and Skeptic usually runs, so the council normally convenes with two or more voices even with no external CLIs installed — the second voice is guaranteed only when the Skeptic dispatch succeeds. The core commit pipeline always works.

> **Migration note:** `roundtable.pragmatist` / `roundtable.critic` were renamed to `council.*`. Old keys are silently ignored.

Grok review starts only when `~/.grok/sandbox.toml` defines `[profiles.busdriver-grok-review]`. With no file yet, copy `docs/examples/grok-sandbox.toml` there from the installed plugin. When a dispatch refuses with `profile-migrate`, back the file up and append only the new profile block. Any other refusal that names an existing file means back it up and rebuild it from that example: grok refuses every profile in a file it cannot parse, so leave the file in place until you know which refusal you have. The profile denies `/tmp`, `/var/tmp`, and `/var/folders` on macOS, so a working directory under one of those is refused as `cwd-temp` and grok does not start (`scripts/lib/resolve-cli.sh`). `~/.grok/sessions` has to be a real directory you own, mode 700. Token renewal runs outside that sandbox ([ADR 0056](docs/adr/0056-grok-auth-renewal-outside-sandbox.md)).

Each `skills/dispatch-cli/scripts/dispatch.sh` run writes its answers into a new directory `${TMPDIR:-/tmp}/dispatch-XXXXXX` (mode 0700). Each answer file is mode 0600. The run prints that directory on stderr and leaves it there. When the directory cannot be created, the dispatch exits 1 and sends nothing (#1223).

## Utility scripts

| Script | Purpose |
|--------|---------|
| `node scripts/doctor.js` | Diagnose CLI availability and the effective reviewer for each role |
| `scripts/design-clear.sh` | Release a pending design-review token with a durable audit event |
| `scripts/litmus-metrics-report.sh` | Dashboard for litmus outcomes (pass rate, severity, trends) |
| `scripts/release.sh VERSION` | Bump version across manifests, commit, tag, push (changelog is a separate step) |
| `scripts/bump-version.sh --check` | Version drift detection (also runs in CI) |
| `scripts/generate-changelog.sh` | Generate CHANGELOG.md from conventional commits |
| `scripts/post-ship-doc-check.sh` | Flag stale docs after code changes |

## Learning system

- **Instincts** — patterns observed from sessions, promoted after human review
- **Council** — 5-voice analysis (Architect, Skeptic, Pragmatist, Critic, Researcher)
- **Lesson capture** — when review finds HIGH+ issues the plan missed, the lesson is saved automatically
- **Reflection** — `/reflect` for capturing corrections by hand

## Credits

Busdriver is built on two upstream projects, and still carries their code directly — 319 files at last count, tracked file-by-file in `.upstream-sources.json` and kept current by the `sync-upstream` tooling:

- **[Superpowers](https://github.com/obra/superpowers)** (MIT) by Jesse Vincent — the pipeline backbone: brainstorming, planning, systematic debugging, worktrees, verification, skill authoring
- **[Everything Claude Code](https://github.com/affaan-m/everything-claude-code)** (MIT) by Affaan Mustafa — agents, commands, hooks, session and install tooling

Smaller borrowings are credited where they land: `skills/grill-me/` comes from [mattpocock/skills](https://github.com/mattpocock/skills) (MIT) and is tracked in the same manifest; `careful-guard.sh` names its gstack ([garrytan/gstack](https://github.com/garrytan/gstack), MIT) origin in its header, and each supplement in `skills/supplements/` records its source in frontmatter.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Security

See [SECURITY.md](SECURITY.md).

## License

MIT — see [LICENSE](LICENSE).
