# Litmus: Large Diffs and Merges

> Loaded on demand by `litmus/SKILL.md` when a review exits 2, when a timeout remains with a generous budget, or when you commit a merge.

## Auto-Split on Large Diffs

When the review script exits with code **2** (TOO LARGE), or still exits **124** (TIMEOUT) with a generous budget, the staged diff is too large for a single review. The script outputs a suggested split plan grouping files by directory.

**What to do on exit code 2, or a 124 that a generous budget did not fix:**

1. Read the script output — it lists staged files with line counts and suggested groups
2. `git reset HEAD` — unstage all files
3. Group files into logical commits (same module/feature together, using the suggestions as a starting point)
4. For each group:
   a. `git add <files in group>`
   b. `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/init-review-loop.sh"`
   c. `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/run-review-loop.sh"` (review loop for this group)
   d. Fix issues if FAIL, re-run until PASS
   e. `git commit -m '<descriptive message for this group>'`
5. Repeat until all files are committed

**Why auto-split:**
- Each commit is logically coherent (not "batch 1 of 3")
- Smaller diffs = faster reviews that complete within timeout
- Better git history with meaningful commit messages
- Prevents crashes from oversized prompts

**Thresholds (commit mode only — PR mode skips size check):** Weighted lines use additions at 1x + deletions at 0.25x (deleted code needs minimal review). Triggers: >800 weighted lines (>2000 for single-file) OR >2000 total raw lines OR >8 staged files. Each of the three is an independent trigger with its own override: `LITMUS_MAX_WEIGHTED_LINES` (the >800 weighted-lines default; single-file diffs use `LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE` instead — raising the former alone does not clear a single-file diff), `LITMUS_MAX_TOTAL_LINES`, `LITMUS_MAX_STAGED_FILES`. A non-numeric value is rejected with a warning and the default is used.

**Merge commits (#514, #1365):** when you merge the remote's default branch into a feature branch and resolve conflicts, litmus reviews only what git did not merge by itself: the resolutions and any hand edit. It prints `Reviewing what git did not merge by itself`. When it cannot prove the conditions (ADR 0067), it prints `Reviewing the whole merge:` with the reason. Without conflicts, use `gh pr update-branch`, which makes no local commit. A whole-merge diff is everything the merge brings in, so "split into smaller commits" does not apply and raising `LITMUS_MAX_WEIGHTED_LINES` alone will not clear the independent raw-lines ceiling. Raise `LITMUS_MAX_TOTAL_LINES` instead of reaching for `.claude/skip-litmus.local` — the skip would also skip the conflict resolutions, which are the only genuinely new content in a merge. **If the merge exceeds BOTH thresholds** (e.g. 2,100 added lines is both >800 weighted and >2000 total), raising only `LITMUS_MAX_TOTAL_LINES` is not enough: `run-review-loop.sh` checks the weighted count first, so the gate still exits 2 on the untouched 800-line weighted default. Raise the weighted ceiling too — `LITMUS_MAX_WEIGHTED_LINES` (or `LITMUS_MAX_WEIGHTED_LINES_SINGLE_FILE` for a single-file diff) — alongside `LITMUS_MAX_TOTAL_LINES`.

**Example:**
```
Claude: "Review detected large diff (847 lines, 12 files). Auto-splitting..."
Claude: "Group 1: src/security/ (3 files, 230 lines)"
  → init → review → PASS → commit "feat: add path guard security module"
Claude: "Group 2: src/workers/ (2 files, 180 lines)"
  → init → review → PASS → commit "feat: add claude code worker"
Claude: "Group 3: src/utils/ (4 files, 290 lines)"
  → init → review → PASS → commit "feat: add utility modules"
Claude: "All groups committed successfully."
```

**State persists in:** `.claude/litmus-state.md`
