# Litmus: Background, Recovery and Principles

> Loaded on demand by `litmus/SKILL.md` when something was committed or pushed without review, or for the reasons behind the rules.

## Purpose

Enforce automated code quality gates before committing or deploying code. Review code for bugs, security issues, performance problems, and maintainability using OpenAI Codex CLI.

## Review Protocol

This skill uses the official **codex-plugin-cc** app-server protocol when installed (preferred), falling back to direct `codex exec` CLI invocation. The app-server protocol communicates via JSON-RPC. The prompt is passed via `--prompt-file <tempfile>` rather than stdin, avoiding an EAGAIN race in the companion's `fs.readFileSync(0, ...)` when fd 0 has `O_NONBLOCK` set under Claude Code's Bash tool (the retry+backoff machinery cannot clear the fd flag, so retries on this specific failure are wasted; --prompt-file reads via path and is unaffected). When codex exhausts retries on transient errors (rate-limit, network, 5xx), the review falls back to the builtin Claude agent.

**Complementary commands** (from the official codex plugin — use directly, not through this skill):
- `/codex:adversarial-review` — Steerable challenge review targeting design choices and risk areas
- `/codex:rescue` — Delegate investigation/fix tasks to Codex in background
- `/codex:review` — On-demand read-only Codex review (outside the gate pipeline)
- `/codex:status`, `/codex:result`, `/codex:cancel` — Manage background Codex jobs

## When to Use

**BLOCKING REQUIREMENT:** Invoke this skill BEFORE:
- `git commit`
- `git push`
- Deployment commands
- PR creation
- Any action finalizing code changes

**Trigger when thinking:**
- "Time to commit this code"
- "Let me write a commit message"
- "Ready to deploy/push/create PR"

## Red Flags - STOP and Run Review

These thoughts mean you're about to violate the requirement:

| Excuse | Reality |
|--------|---------|
| "This change is too simple to review" | Simple bugs exist. Review takes 30 seconds. |
| "I'll review after commit" | Defeats purpose. Review prevents bad commits. |
| "Already manually tested" | Manual ≠ automated review. Different issues found. |
| "User said it's urgent" | Bad code is slower than review. Quality > speed. |
| "Review takes too long" | Wasted debugging time > review time. |
| "Code is obviously correct" | Obvious bugs are the most common. |
| "This is just a typo fix" | Typos can break functionality. Review everything. |
| "I'll fix it in the next commit" | Then review the next commit. No exceptions. |

**All of these mean: STOP. Run litmus review. No exceptions.**

## Example: Silent Auto-Continue

```
Claude: "Running litmus review for commit 1 (database schema)..."
[Runs 3 iterations silently - user sees nothing]
Claude: "✅ Litmus review PASSED after 3 iterations. Committing..."
git commit -m "feat: Add notification database schema"
```

**Anti-pattern (DO NOT DO THIS):**
```
Claude: "Running review in background..."
Claude: "Still running... 20s"
Claude: "Still running... 40s"
Claude: "Review found 2 issues. Let me fix them..."
Claude: "Fixed! Re-running..."
Claude: "Still running... 20s"
[User falls asleep]
```

## Violation Recovery

**If already committed without review:**

```bash
# Uncommit (keep changes)
git reset --soft HEAD~1

# If using pre-commit hooks:
git commit -m "Your message"  # Hooks will enforce review

# If using manual approach:
LITMUS_SCRIPTS="${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts"
/bin/bash -p "$LITMUS_SCRIPTS/init-review-loop.sh" 10
/bin/bash -p "$LITMUS_SCRIPTS/run-review-loop.sh"
# Fix issues, iterate until PASS, then commit again
```

**If already pushed:**

```bash
git reset --soft HEAD~1
# Review, fix, iterate until PASS
git push --force-with-lease  # Use with caution
```

## Quick Reference

**With pre-commit hooks (recommended):**
```bash
git add -A              # Stage changes
git commit -m "Message" # Hooks automatically run review
git push                # Push after review passes
```

**Manual approach (if no hooks):**
```bash
git add -A                                                          # Stage changes
LITMUS="${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts"
/bin/bash -p "$LITMUS/init-review-loop.sh" 10                                # Initialize
/bin/bash -p "$LITMUS/run-review-loop.sh"                                    # Review (auto-loops)
# Fix if FAIL, run again until PASS
npm test                                                            # Tests
git commit -m "Message"                                             # Commit
```

## Key Principles

1. **Review before commit** - No exceptions
2. **Silent auto-continue** - Fix and re-review without talking to user
3. **Max iterations safety** - Stop at 10, ask user
4. **Blocking execution** - Run with a `timeout` that covers the pass (600000 for the default
   budget). Never PROCEED while the review runs.
5. **Structured output** - Parse JSON for status and issues
6. **Test after pass** - Run test suite before committing
7. **Split large commits** - If >800 weighted lines (override: `LITMUS_MAX_WEIGHTED_LINES`), split into logical commits FIRST. Merge commits can't be split — raise `LITMUS_MAX_TOTAL_LINES` (#514). PR mode skips size check.
8. **Staged-only scope** - Reviews only `git diff --cached`, not unstaged/untracked files
9. **Iteration memory** - Previous findings are injected into the next pass to prevent re-reporting
10. **All findings upfront** - Each review reports everything it finds, up to 10 issues, instead of holding findings back for later iterations
11. **Shell-aware review** - Prompt includes targeted checklists for shell scripting (portability, CWD safety, cleanup ordering, timeout fail-open, boolean normalization) and documentation accuracy (factual claims cross-referenced against code), added based on empirical coverage audit (19% baseline vs paid tools)
