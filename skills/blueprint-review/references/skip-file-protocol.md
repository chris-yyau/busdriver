# User-Created Skip File

> Loaded on demand by `blueprint-review/SKILL.md` and the other gate skills, when a gate needs a user-created skip file.

## User-Created Skip File

This section is the **canonical protocol** for the user-created skip files across the four busdriver gates (which use three distinct files: `skip-design-review.local`, `skip-litmus.local` shared between pre-commit and pre-PR, and `skip-pr-grind.local`). The protocol (verbatim message template, Monitor wait pattern, hard rules) is identical across gates; only the file path, triggering command, and a few mechanical details differ. `litmus/SKILL.md` and `pr-grind/SKILL.md` both point here.

### Per-gate differences

| Gate | Skip file | Trigger | <30s rejection | Freshness | Tool-call fragility |
|------|-----------|---------|----------------|-----------|---------------------|
| **Pre-implementation (design review)** | `.claude/skip-design-review.local` | Write/Edit/MultiEdit/Bash while design unreviewed | gate deletes file, **and the rejected lease stays permanently poisoned** — a too-new file is never retroactively honored even once it ages past 30s | **30s..3600s** — a **LEASE** (#519 / ADR 0031), not unbounded: expires at 3600s, and only a genuinely gated call (not a read-only `ls`/`git status`/`test -f`, and not a write to an already-exempt path) spends one of its 20 uses | **Low, within the window** — the check runs *after* tool-type discrimination and every allowlist, so a read-only Bash call no longer destroys the file; **High during the <30s self-bypass window**, where any gated call still destroys it |
| **Pre-commit (litmus)** | `.claude/skip-litmus.local` | `git commit` | gate **preserves** file (ages naturally) | unbounded | Low — gate only fires on `git commit` |
| **Pre-PR (litmus)** | `.claude/skip-litmus.local` (same file as pre-commit) | `gh pr create` | gate deletes file (re-touch required) | unbounded | Low — gate only fires on `gh pr create` |
| **Pre-merge (pr-grind)** \* | `.claude/skip-pr-grind.local` | `gh pr merge` | gate deletes file | **30s..3600s** — files ≥1h old silently deleted | Low — gate only fires on `gh pr merge` |

\* The `<30s rejection` cell behaves as documented (eager delete). The **gate-pass (≥30s) path** is what differs: deletion is **deferred to PostToolUse confirmation** so a failed `gh pr merge` does NOT consume the bypass token. See the deferred-consumption note immediately below.

> **Pre-merge uses deferred consumption** (unique among the four gates). The PreToolUse gate records the claim in `.claude/.merge-bypass-pending.local` and leaves the skip file alone. The PostToolUse hook (`post-merge-confirm-bypass.sh`) deletes the skip file only on a merge confirmed against the GitHub API (`gh pr view <PR> --json state` = `MERGED`; the CLI success patterns are the offline fallback, since gh prints them only on a TTY and its exit code is unreliable with `--delete-branch` — #664). On a PR that is not merged, an unanswerable state query, tampered mtime, or cross-PR mismatch, the skip file is preserved so the operator can retry without a re-touch. An accepted `--auto` queue is the exception: GitHub will land it with no further hook event, so the token is spent there rather than left armed (#664). A merge carrying a repo/host selector is not queried at all — this checkout's same-numbered PR is a different pull request — so it spends the token instead of leaving it armed unverifiable. See `docs/observability.md` → "Event types written to `bypass-log.jsonl`" for the full event taxonomy (`skip-pr-grind-claimed`, `-consumed`, `-released`, `-released-auto-queued`, `-released-ambiguous`, `-released-tampered`, `-released-mismatch`, `-released-malformed`).

The remainder of this section (verbatim message template, Monitor wait, hard rules) applies to **all four gates** unless explicitly noted.

### Design-review specifics (this skill's gate)

When the user wants to bypass design review (e.g., plan already validated out-of-band, or the review is blocking legitimate exploration), they create `.claude/skip-design-review.local` manually in their terminal. The skip file is consumed by the **pre-implementation gate only** (it does not bypass the pre-commit or pre-PR gates). The gate has a **30-second timing heuristic** that rejects and deletes skip files created "moments ago" to prevent Claude from self-bypassing.

**How the skip-file check behaves while design review is pending** (a **LEASE** since #519 / ADR 0031 — it was single-use before):
1. If `.claude/skip-design-review.local` exists and is **<30s old** → gate deletes it and blocks (treated as self-bypass).
2. If it is **older than 3600s** → the lease has expired; gate deletes it and blocks.
3. If it is **≥30s old and within the window** → gate spends **one of 20 lease uses** and allows the blocked action through. One `touch` therefore covers a whole approved sub-plan's implementation (~10 gated writes), not one write.
4. When all 20 uses are spent → gate deletes the file and blocks, naming the exhaustion.
5. If no file → gate falls through to its normal allow/block rules (Write/Edit of implementation code → block; file-modifying Bash → block; SAFE tool uses → allow).

The lease is keyed to the file's mtime, so re-`touch`ing to extend one starts a fresh lease — and also resets the 30s clock, so an agent cannot self-extend. Every use appends to `.claude/bypass-log.jsonl` recording the slot it claimed and the ceiling, so lease state is observable from the log without spending a use to check it. (The slot number, not a "remaining" count — under concurrency a computed remaining would be wrong in a way the reader could not detect. Count the events for the live figure.)

**A use is spent only by a genuinely gated operation.** The check runs *after* tool-type discrimination and every allowlist (also #519 — it used to run before), so a read-only `ls`, a `git status`, or a write to an already-exempt path (a design doc, `docs/reviews/`, `.claude/`) no longer burns the hatch. During the **<30s window** the file is still destroyed by any gated call, so the "don't fire tool calls while waiting" rule below still holds for that window.

### Verbatim message template (required)

When Claude needs a skip file, it must emit this exact message, with three substitutions:
- `<PROJECT_ROOT>` → the absolute path of the current git repo root (from `git rev-parse --show-toplevel` — not the CWD of the Claude session, which may be a subdirectory or worktree).
- `<STATE_DIR>` → the gate's state directory: the value of `${BUSDRIVER_STATE_DIR:-.claude}` (default `.claude`). **Resolve it — NEVER hardcode `.claude`.** The gate also names this directory verbatim in its own block message, so when reacting to a gate block you can read it from there. Note this is the value as the GATE resolves it, read from its block message — not the value in your own shell: `hooks.json` launches the gate through `env -i`, which strips `BUSDRIVER_STATE_DIR`, so an override exported in a terminal does not reach it (pinned by `tests/test-gate-env-containment.sh`). That is exactly why operator-facing `touch` instructions elsewhere in this file name `.claude` literally.
- `<GATE>` → one of: `design-review`, `litmus`, `pr-grind` (matches the row in the per-gate-differences table above).

> I need a skip file to bypass the `<GATE>` gate. Please run this in **your terminal** (not in this session):
>
> ```
> touch <PROJECT_ROOT>/<STATE_DIR>/skip-<GATE>.local
> ```
>
> After you run it, I will wait ~35 seconds before retrying the blocked action. Please reply "done" once you've run the command. Do not expect an immediate response from me — the wait is required by the gate and is not a stall.

For pr-grind, also tell the user "the file must be touched within the last hour — the gate rejects ages of 3600s or more" so they don't sit on it indefinitely (other gates have unbounded freshness).

Do not give a relative path (`<STATE_DIR>/skip-<GATE>.local`) — gates check the state dir relative to the **blocked command's CWD**, which may differ from the user's terminal CWD, and users routinely run `touch` from a different pane. Always emit the resolved, absolute `<PROJECT_ROOT>/<STATE_DIR>/skip-<GATE>.local` path so the user can copy-paste it directly.

### After the user confirms ("done")

Wait ~35 seconds without executing any tool that touches the filesystem, then retry the originally blocked action directly.

```
Monitor(command: "sleep 35 && echo READY", timeout: 45)
# When Monitor emits READY (or completes), retry the blocked Edit/Write/Bash.
# Do NOT verify the skip file first — the verification itself consumes it.
```

`Monitor`'s subprocess sleeps atomically and does not re-enter the PreToolUse hook, so the skip file survives the wait. A direct `sleep 35` via Bash is blocked by the harness (long foreground sleeps are rejected), and polling loops that call `stat`/`test`/`ls` will destroy the file.

### Hard rules

- **NEVER create the skip file yourself** — the gate will detect self-bypass, delete the file, and log an audit event.
- **NEVER verify the skip file via Bash** (`test -f`, `ls`, `stat`, `cat`, `find`). The reasoning differs by gate, but the rule is the same in all cases:
   - **Pre-implementation (design-review)** — verification is **pointless, and no longer destructive** (#519 / ADR 0031). The lease is evaluated once, *after* tool classification and every allowlist, so a read-only `test -f`/`ls`/`stat` returns before the gate ever looks at the skip file: it neither spends a use nor trips the <30s floor. What still bites is a genuinely **gated** call during the window — a Write/Edit, or a Bash command classified as a file modification — which is refused as a suspected self-bypass and leaves that file **permanently dead** (a `<mtime>.poison` sentinel, so it cannot merely age into validity). So the rule stands, for the ordinary reason: verifying tells you nothing, and one mis-aimed tool call during the wait costs the user another `touch`.
   - **Pre-commit / Pre-PR (litmus) and Pre-merge (pr-grind)** — verification is **pointless** (not destructive). Those gates short-circuit unless the Bash command matches their trigger (`git commit`, `gh pr create`, `gh pr merge`), so `test -f` never reaches the skip-file logic — but it also tells you nothing useful and only wastes the wait budget.

   In all cases: don't verify, trust the user's "done" confirmation, and retry the originally blocked action directly.
- **NEVER ask the user to wait** — Claude does the wait via `Monitor`.
- **Use `Monitor(command: "sleep 35 && echo READY")`**, not `sleep 32` directly.
- **Leased, not single-use** (#519 / ADR 0031) — one `touch` authorizes **20 gated writes within 3600s**, so a whole approved sub-plan can be implemented without re-arming per write. Only a genuinely gated operation spends a use. When the lease exhausts or expires the gate deletes the file and says so; the user must `touch` it again (and Claude waits another 35s).
- **Audit trail** — every use is logged to `.claude/bypass-log.jsonl` with the slot it claimed. A use whose audit append fails is REFUSED, not granted silently.
- **Prefer the recorded release for a stuck token** — to clear ONE pending design-review token with a durable audit event instead of leaning on the hatch, run `scripts/design-clear.sh` (no args lists what is pending) — this path is root-relative and does not change with `BUSDRIVER_STATE_DIR`. The block message names it. The event records the doc's review-coverage marker, so a release under DEGRADED coverage says which lenses were absent. **For a doc with several tokens** — the normal state after a few review rounds, since every edit arms a fresh one — use `scripts/design-clear.sh --all-for-doc <doc-path>` (#665): the plain `<doc-path>` selector deliberately refuses a multi-token doc, and this releases the whole set behind ONE confirmation while still writing one `design-marker-cleared` event per token. It is still scoped to the one named doc, still refuses an index (an index cannot name a set), and aborts without releasing anything if the set contains an unvalidated OR non-token marker — including a legacy list-file marker naming the same doc, which can never be cleared this way because removing it would release every other doc listed in it. The emit budget is per-kind (#670): tokens cap at 20 in the gates' and the listing's view, legacy records get a far higher backstop (500), so an unrelated legacy backlog can never starve the token listing. A doc-path selector asks the classifier for that one doc's full token set instead (#868), so one `--all-for-doc` run drains the doc however many tokens it holds. If a budget does truncate a kind, the classifier says so explicitly (#671 / ADR 0039) and the helper acts on it: a cut TOKEN listing just means re-run, but a cut LEGACY listing refuses every by-name release (the same-document screen cannot refuse on a record it never saw) and leaves you index release plus the full listing — trim the legacy list file first if you can't use a terminal, since index release requires an interactive TTY and rejects `--yes` outright. The block message hints this form automatically once a doc holds more than one token.
- **If the file gets rejected-and-deleted** (e.g., Claude fat-fingered a tool call during the window), ask the user to `touch` it again and start the wait over.
