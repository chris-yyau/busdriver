---
name: reflect
description: >-
  Reflect on conversation mistakes, corrections, or lessons and add each one
  to the always-loaded ~/.claude/rules/lessons.md, propose a check for those that
  can be detected, and record the incident in ~/.claude/notes/. Triggers include
  reflect on that, remember this mistake, learn from that, what went wrong, or
  after a correction/failure in the session. Tool-use observation logs are handled
  by the ECC v2 observer.

---

# /reflect — Session Reflection

Analyze mistakes, corrections, and lessons from the current conversation and make each one hard to repeat. Nothing loads `~/.claude/notes/` into a session: a note is the record of the incident, not the fix. The fix is a row in `~/.claude/rules/lessons.md`, which Claude Code loads in every session, and a check wherever one can detect the mistake.

## When to Use

- After you made a mistake and the user corrected you
- After a failed approach that required a different solution
- When the user says "reflect", "remember this", "learn from that"
- After a productive session with lessons worth preserving
- When the user explicitly asks you to save something to memory

## When NOT to Use

- For analyzing tool-use observation logs → handled automatically by ECC v2 observer
- For saving user preferences or project context → use auto-memory directly (the persistent memory system in `~/.claude/projects/*/memory/`)
- For inferred behavioral patterns → handled automatically by ECC v2 observer (instincts)

## Process

### Step 1: Identify Lessons

Review the current conversation for:

1. **Corrections** — user rejected your approach and told you to do something differently
2. **Failed approaches** — something didn't work and you had to change strategy
3. **Surprising outcomes** — results you didn't expect that revealed a gap in understanding
4. **Explicit requests** — user said "remember this" or "don't do that again"

For each lesson, draft a feedback memory with:
- **Rule**: what to do (or not do) in the future
- **Why**: the reason behind it (the incident or correction)
- **How to apply**: when this lesson should kick in

### Step 2: Check for Duplicates

Before presenting to the user, check existing memories for overlap:
- Read `~/.claude/rules/lessons.md`, if it exists. A lesson with a row there is a repeat (Step 3).
- Read `~/.claude/notes/NOTES.md` index. If `NOTES.md` does not exist, skip only this index check (Step 5 will create it).
- If a similar lesson exists, propose updating its file instead of adding a new one. Change no file in this step: Step 5 makes the update once the user approves saving
- If the new lesson contradicts an existing memory, flag it to the user

### Step 3: Route Each Lesson

Every lesson gets a row in `~/.claude/rules/lessons.md`, so it takes effect in the next session.

If the mistake can be detected, also propose a mechanism, because a row only works when it is followed: remove the wrong path, or add a type, lint, hook, script or test whose error names the fix. Propose it as a GitHub issue in the repository that would hold it, naming the past mistake the check must fail on. Search the open issues first; if one covers it, propose a comment there instead.

For a repeat, keep the one row and do not just reword it: propose the mechanism, or say why nothing can detect the mistake.

This step only drafts. Post nothing before the user approves it in Step 4. Write every draft as if the repository were public: describe the mistake in general terms instead of quoting the conversation, and leave out credentials, customer data, and private names and paths. If the check makes no sense without them, propose no issue and say why.

### Step 4: Present for Confirmation

Show each proposed memory to the user before saving:

```
Proposed memory: [name]
  Rule: [what to do/not do]
  Why: [what happened]
  How to apply: [when this matters]
  Duplicate check: [none found | updating existing: <name>]
  Row: [new | replaces: <row>] [the lessons.md row]
  Mechanism: [new issue | comment on #N] in <repo>: <check, and the past mistake it must fail on> | none: <why nothing can detect it>
  Outgoing text: [the exact issue or comment, if any]

Save locally? [yes/skip/edit]   Post the issue or comment? [yes/no/edit]
```

The two answers are separate: saving a lesson does not approve posting it. This confirmation step prevents bad reflections from becoming permanent behavioral distortions. The user can approve, skip, or request edits.

### Step 5: Save Approved Memories

Post each issue or comment whose text was approved, whether or not its lesson is saved.

For each lesson approved for saving, add its row, or update the row it already has. Rows go in `~/.claude/rules/lessons.md` (create it if missing), never in `~/.claude/rules/common/`, which `rules/install.sh` replaces:

```markdown
# Lessons

| Rule | When | Enforced by | Note |
|------|------|-------------|------|
| [what to do, one line] | [trigger] | nothing yet \| [issue or check] | [filename of its incident record, below] |
```

Keep at most 20 rows, because every session pays for them. If the approved rows would pass 20, ask which rows to drop, any row the user picks, before adding any. Without asking, delete a row only when its check covers every place the rule applies; a check in one repository does not.

Then write its incident record: one note per lesson, in the file of the similar lesson when that file exists, otherwise in a new file:

```markdown
---
name: [slug]
description: [one-line — specific enough to judge relevance in future conversations]
type: feedback
last_validated: YYYY-MM-DD
---

[Rule statement]

**Why:** [the incident or correction that prompted this]
**How to apply:** [when/where this guidance kicks in]
```

**Path:** `~/.claude/notes/lesson-reflect-{YYYY-MM-DD}-{slug}.md`

> **Naming convention:** The `reflect` prefix distinguishes session reflections from other lesson types (`lesson-review-` for code reviews, `lesson-council-` for council sessions; legacy `lesson-roundtable-*.md` files exist from before the council rename and are still indexed in `NOTES.md`).

Then make sure `~/.claude/notes/NOTES.md` has exactly one current pointer to that note, adding or correcting it (if the file doesn't exist, create it with a `# Notes` header and a `## Reflections` section), in this format:
```
- [Title](./filename.md) — one-line description
```

### Step 6: Report

Show the user:
1. How many lessons identified
2. Which were saved (with names)
3. Which issues and comments were posted (with links)
4. Which were skipped and why
5. Any duplicates found and updated

## Quality Guidelines

- **<150 words per memory** — if you can't compress it, it's not a single lesson
- **Lead with the rule** — the first line should be actionable
- **Be specific** — "verify symlinks after creation" not "be more careful"
- **Include why** — without context, future-you can't judge edge cases
- **One lesson per file** — don't combine unrelated corrections

## What Does NOT Belong Here

- Code patterns or conventions (derivable from codebase)
- Git history details (use `git log`)
- Debugging solutions (the fix is in the code)
- Anything in CLAUDE.md already
- Ephemeral task details

## Related Commands

- `/instinct-status` — view active instincts with confidence scores

### Shell Utilities

- `ls ~/.claude/notes/` — see all saved notes
