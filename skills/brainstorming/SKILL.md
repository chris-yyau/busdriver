---
name: brainstorming
description: "You MUST use this before any creative work - creating features, building components, adding functionality, or modifying behavior. Explores user intent, requirements and design before implementation."
---

# Brainstorming Ideas Into Designs

Help turn ideas into fully formed designs and specs through natural collaborative dialogue.

Start by understanding the current project context, then ask questions one at a time to refine the idea. Once you understand what you're building, present the design and get user approval.

<HARD-GATE>
Do NOT invoke any implementation skill, write any code, scaffold any project, or take any implementation action until you have presented a design and the user has approved it. This applies to EVERY project regardless of perceived simplicity.
</HARD-GATE>

## Anti-Pattern: "This Is Too Simple To Need A Design"

Every project goes through this process. A todo list, a single-function utility, a config change — all of them. "Simple" projects are where unexamined assumptions cause the most wasted work. The design can be short (a few sentences for truly simple projects), but you MUST present it and get approval.

## Beginner-Mode Loading

At the start of brainstorming (before Step 2 of the Checklist), check active auto-memory for `user`-type entries indicating the user is new to the current domain. The auto-memory protocol is documented in the user's global system prompt — read `MEMORY.md` in the per-project memory directory for the index, then Read referenced `user_*.md` files to detect knowledge-gap signals (descriptions referencing "new to", "learning", "unfamiliar with" combined with a domain keyword relevant to this brainstorming topic). If such an entry exists, OR if the user has used a beginner-mode trigger phrase ("I'm new", "explain like a beginner", "what does X mean", etc.), load `skills/supplements/beginner-mode.md` and apply its discipline through the rest of brainstorming AND any sub-skills it invokes (e.g. grill-me at Step 5.5). The supplement's "Auto-Memory Protocol" section is the canonical reference for read/write/off-ramp specifics — do not duplicate that logic here.

This supplement teaches: gloss domain terms on first use; accept "what does X mean?" interrupts at any time with gloss-and-resume; stop glossing on user request.

## Checklist

You MUST create a task for each of these items and complete them in order:

1. **Explore project context** — check files, docs, recent commits
   - **Step 1.5 (Beginner-mode load, conditional)** — at the start of brainstorming, before Step 2, check auto-memory for `user`-type knowledge-gap entries AND check the user's recent messages for trigger phrases ("I'm new", "explain like a beginner", "what does X mean", etc.). If either fires, load `skills/supplements/beginner-mode.md` and apply it through the rest of brainstorming AND any sub-skills it invokes (e.g. grill-me at Step 5.5). See the `## Beginner-Mode Loading` section below for the full activation protocol.
2. **Ask clarifying questions** — one at a time, understand purpose/constraints/success criteria
   - **Step 2.5 (Restate goal and problem)** — after the clarifying questions and before Step 2.6, restate in your own words, as two separate items, (a) what you believe the user's goal is and (b) the problem they are trying to solve. Wait for the user to confirm or correct; a correction returns to Step 2. Keep the two items separate: a restatement can get the goal right and the problem wrong. This one checkpoint is an explicit exception to the anti-sycophancy supplement's "don't summarize what the user said back to them" rule — that rule targets per-answer echoing during questioning, not this single confirmation.
   - **Step 2.6 (Three-role dispatch, every run)** — after the user confirms the restatement and before Step 4, dispatch grok (external prior art), codex (in-repo reuse and the minimal change) and agy (divergent options) in parallel, then read and filter their answers. Not a gate. See "Step 2.6: Three-Role Dispatch" below.
3. **During Step 2, offer the visual companion just-in-time — NOT upfront.** The first time a clarifying question would genuinely be clearer shown than described, offer it then (its own message, not combined with a question). This is interleaved with Step 2, not a separate phase after it — so a task-driven execution does not miss the first just-in-time moment. If no visual question ever arises, never offer it. See the Visual Companion section below.
4. **Classify decisions, then propose approaches** — classify each decision (reversibility × confidence; see "Exploring approaches" below); decide reversible implementation details yourself (any confidence) and recommend defaults for high-confidence low-reversibility decisions; surface only user-facing picks as 2-3 options with trade-offs and your recommendation
5. **Present design** — in sections scaled to their complexity, get user approval after each section
   - **Step 5.5 (Optional Grill, intensifier)** — after design is approved at Step 5 but before Step 6 writes the doc, evaluate signal triggers and offer the user a grill if any fire. See "Step 5.5: Optional Grill" section below.
   - **Step 5.6 (Optional ultra-oracle consult, blocking)** — after the grill (5.5) and before writing the doc (Step 6), if enabled, run a ChatGPT Pro design critique. See "Step 5.6: Ultra-Oracle Consult" section below.
6. **Write design doc** — save to `docs/specs/YYYY-MM-DD-<topic>-design.md`. **Do NOT commit yet** — commit happens at Step 8b after the hash is finalized. If a `<!-- GRILL-DECISIONS-BEGIN -->...<!-- GRILL-DECISIONS-END -->` block exists in the conversation, paste the **entire block** (including all four HTML comments — two boundary sentinels `<!-- GRILL-DECISIONS-BEGIN -->` and `<!-- GRILL-DECISIONS-END -->`, plus two metadata comments `<!-- design-hash: ... -->` and `<!-- grill-status: ... -->`) verbatim into the design doc as the "Key Decisions" section, following the block placement contract in `skills/grill-me/SKILL.md`'s Direct-on-disk Sub-case B (blank line before BEGIN, BEGIN on its own line, trailing newline after END). **Leave the `design-hash` line as `sha256:PENDING`** — hash finalization happens at Step 8b (after user review) so any post-paste edits don't leave the stored hash stale.
7. **Spec self-review** — quick inline check for placeholders, contradictions, ambiguity, scope (see below). Apply edits if needed; the design-hash placeholder is still `PENDING` so no recompute required yet.
8. **User reviews written spec** — ask user to review the spec file before proceeding. If user requests revisions, apply them; design-hash is still `PENDING`.
8b. **Finalize design-hash and commit** — if the design doc contains a Key Decisions block, compute the canonical sha256 NOW against the **final** doc body (post-self-review and post-user-review) using the algorithm in `skills/grill-me/SKILL.md`'s "Hash canonicalization algorithm" section — Read that file to get the exact reference Python one-liner and use it verbatim. Replace `sha256:PENDING` with `sha256:<hex>` in the `design-hash` line. Then `git add` + `git commit`. **Invariant:** if any further edit is made to the design doc body after 8b runs (e.g. user requests yet another revision after the commit), repeat 8b — recompute hash + replace + amend or new commit — before considering the design final. The hash MUST always be the last write before the commit it ships in. If no Key Decisions block exists in the doc, this step simplifies to `git add` + `git commit`.
9. **Transition to implementation** — invoke writing-plans skill to create implementation plan

## Process Flow

```dot
digraph brainstorming {
    "Explore project context" [shape=box];
    "Visual question arises?" [shape=diamond];
    "Offer Visual Companion\n(just-in-time, own message)" [shape=box];
    "Ask clarifying questions" [shape=box];
    "Restate goal + problem" [shape=box];
    "User confirms restatement?" [shape=diamond];
    "Step 2.6: three-role dispatch" [shape=box];
    "Classify decisions" [shape=box];
    "Propose 2-3 approaches" [shape=box];
    "Present design sections" [shape=box];
    "User approves design?" [shape=diamond];
    "Step 5.5: Offer grill?" [shape=diamond];
    "Invoke grill-me" [shape=box];
    "Step 5.6: ultra-oracle consult?" [shape=diamond];
    "Write design doc" [shape=box];
    "Spec self-review\n(fix inline)" [shape=box];
    "User reviews spec?" [shape=diamond];
    "Invoke writing-plans skill" [shape=doublecircle];

    "Explore project context" -> "Ask clarifying questions";
    "Ask clarifying questions" -> "Visual question arises?";
    "Visual question arises?" -> "Offer Visual Companion\n(just-in-time, own message)" [label="yes, first time"];
    "Offer Visual Companion\n(just-in-time, own message)" -> "Ask clarifying questions";
    "Visual question arises?" -> "Ask clarifying questions" [label="no"];
    "Visual question arises?" -> "Restate goal + problem" [label="done"];
    "Restate goal + problem" -> "User confirms restatement?";
    "User confirms restatement?" -> "Ask clarifying questions" [label="no, corrected"];
    "User confirms restatement?" -> "Step 2.6: three-role dispatch" [label="yes"];
    "Step 2.6: three-role dispatch" -> "Classify decisions";
    "Classify decisions" -> "Propose 2-3 approaches" [label="user-facing picks remain"];
    "Classify decisions" -> "Present design sections" [label="all decided internally"];
    "Propose 2-3 approaches" -> "Present design sections";
    "Present design sections" -> "User approves design?";
    "User approves design?" -> "Present design sections" [label="no, revise"];
    "User approves design?" -> "Step 5.5: Offer grill?" [label="yes"];
    "Step 5.5: Offer grill?" -> "Invoke grill-me" [label="user yes"];
    "Step 5.5: Offer grill?" -> "Step 5.6: ultra-oracle consult?" [label="user no"];
    "Invoke grill-me" -> "Present design sections" [label="material design change"];
    "Invoke grill-me" -> "Step 5.6: ultra-oracle consult?" [label="no material change"];
    "Step 5.6: ultra-oracle consult?" -> "Write design doc" [label="ok / skipped / disabled"];
    "Write design doc" -> "Spec self-review\n(fix inline)";
    "Spec self-review\n(fix inline)" -> "User reviews spec?";
    "User reviews spec?" -> "Write design doc" [label="changes requested"];
    "User reviews spec?" -> "Invoke writing-plans skill" [label="approved"];
}
```

**The terminal state is invoking writing-plans.** Do NOT invoke frontend-design, mcp-builder, or any other implementation skill. The ONLY skill you invoke after brainstorming is writing-plans.

## The Process

**Understanding the idea:**

- Check out the current project state first (files, docs, recent commits)
- Before asking detailed questions, assess scope: if the request describes multiple independent subsystems (e.g., "build a platform with chat, file storage, billing, and analytics"), flag this immediately. Don't spend questions refining details of a project that needs to be decomposed first.
- If the project is too large for a single spec, help the user decompose into sub-projects: what are the independent pieces, how do they relate, what order should they be built? Then brainstorm the first sub-project through the normal design flow. Each sub-project gets its own spec → plan → implementation cycle.
- For appropriately-scoped projects, ask questions one at a time to refine the idea
- Prefer multiple choice questions when possible, but open-ended is fine too
- Only one question per message - if a topic needs more exploration, break it into multiple questions
- Focus on understanding: purpose, constraints, success criteria

**Exploring approaches — classify, then propose:**

This phase has two steps. First classify each decision; then propose options *only* for the ones that survive as user-facing picks.

**Step 1 — Classify each decision** (use this exact table; reversibility × confidence determines the route):

| Case | Action |
|---|---|
| **Reversible implementation detail** (any confidence) | Decide yourself. State your pick in the proposal as "decided: X, because Y". Reversibility absorbs confidence risk — cost-to-undo is low, so even a 30% confident pick is fine if documented. Do NOT forward as a user-facing question. |
| **Product / risk-appetite decision** (any confidence) | Surface to user as a recommendation-first pick. This is what the user owns. |
| **Low-reversibility decision** (schema / concurrency / security), **confidence <50%** | Invoke `busdriver:council` if available; otherwise propose a small spike (read code, docs lookup). Do NOT force a blind pick. |
| **Low-reversibility decision, confidence 50–70%** | Propose a small spike before deciding. |
| **Low-reversibility decision, confidence ≥70%** | Recommend ONE default with rationale. Flag the risk dimensions (data integrity, migration burden, security, etc.) so the user can veto if their risk appetite differs. Do NOT enumerate raw options — recommend, then accept override. |

**Precedence for mixed-type decisions:** A single decision can match multiple rows (e.g., "which auth provider" is both a product preference AND a low-reversibility security decision). Resolve the technical-risk row FIRST (council/spike/recommend-default per its confidence band), THEN surface the surviving product axis to the user. The low-reversibility rows override the product row when schema/concurrency/security dimensions are present.

User's job: product intent + risk appetite. Your job: reversible technical details + default architecture patterns + recommended-default high-confidence picks on low-reversibility decisions.

**Step 2 — Propose options for the surviving user-facing decisions:**

- Propose 2-3 different approaches with trade-offs, drawing on the Step 2.6 results; tag each option that came from them `<role> (<cli>)`, and print the Step 2.6 report line first (on every exit from this phase, including "all decided internally" and a council or spike escalation)
- Present options conversationally with your recommendation and reasoning
- Lead with your recommended option and explain why

**Presenting the design:**

- Once you believe you understand what you're building, present the design
- Scale each section to its complexity: a few sentences if straightforward, up to 200-300 words if nuanced
- Ask after each section whether it looks right so far
- Cover: architecture, components, data flow, error handling, testing
- Be ready to go back and clarify if something doesn't make sense

**Design for isolation and clarity:**

- Break the system into smaller units that each have one clear purpose, communicate through well-defined interfaces, and can be understood and tested independently
- For each unit, you should be able to answer: what does it do, how do you use it, and what does it depend on?
- Can someone understand what a unit does without reading its internals? Can you change the internals without breaking consumers? If not, the boundaries need work.
- Smaller, well-bounded units are also easier for you to work with - you reason better about code you can hold in context at once, and your edits are more reliable when files are focused. When a file grows large, that's often a signal that it's doing too much.

**Working in existing codebases:**

- Explore the current structure before proposing changes. Follow existing patterns.
- Where existing code has problems that affect the work (e.g., a file that's grown too large, unclear boundaries, tangled responsibilities), include targeted improvements as part of the design - the way a good developer improves code they're working in.
- Don't propose unrelated refactoring. Stay focused on what serves the current goal.

## Step 2.6: Three-Role Dispatch (every run)

After the user confirms the Step 2.5 restatement and before Step 4, consult three external CLIs in parallel, each in its own role. This runs on **every** brainstorming run — entering brainstorming already means the work needs a plan. It is **not a gate for brainstorming**: a role that is unavailable, fails or times out never blocks it, and you go on to Step 4. The one thing Step 2.6 can stop is your own git commands, under the stop before git in "Reading the results" below.

| Role key | Default CLI | Asks for (cap) |
|---|---|---|
| `brainstorming.prior_art` | grok | External prior art: libraries, tools and published approaches, each with a link, its fit and its cost (at most 5) |
| `brainstorming.in_repo` | codex | Existing helpers, scripts, patterns and ADRs/specs in this repository that solve part of the problem, as file:line (at most 10), plus the smallest change that meets the goal by reusing them (at most 200 words) |
| `brainstorming.divergent` | agy | Approaches that differ substantially from the ones you already have in mind, including ones that reframe or avoid the problem (at most 3, at most 120 words each) |

Routing follows the usual precedence (`BUSDRIVER_REVIEW_CLI`, project routes, user routes, a concrete `defaults` entry, then these legacy defaults). Each key resolves to `none` when its default CLI is missing; there is no fallback CLI.

**Baseline first.** Before writing any prompt file, state your own candidate approaches in the conversation, and do not change that list after reading the answers. `divergent` must differ from it, and in Step 4 an option counts as coming from Step 2.6 only if it is not on it — the same anchoring guard as council Step 3, which forms its own position before dispatch.

**Briefs.** Build one brief per role and substitute it for `<BRIEF>` in the role's template:
- `in_repo` and `divergent`: the confirmed goal and problem from Step 2.5, the constraints, the relevant paths, and that baseline list.
- `prior_art`: the same goal, problem and constraints restated in **public terms** — no repository paths or private names.
- Never secrets, credentials or `.env` contents.

**What this does not bound.** The brief limits what you *hand* each CLI, not what it can *read*. grok runs under `--sandbox busdriver-grok-review`, which lets it read only its working directory, `~/.grok` and system paths, denies the temp roots, where `dispatch.sh` saves every answer under the default `TMPDIR` (#1227), and leaves egress and its web tools open. For prior_art that directory is empty (see the dispatch fence notes), so grok sees no repository file, only the brief. It can still read `~/.grok`, and `~/.grok/sessions` holds earlier grok review prompts; that residual is tracked in #1228 and is not new here. If an operator routes in_repo or divergent to grok, it runs in the repository and can read it. `dispatch.sh` writes a warning saying so to stderr (unless `BUSDRIVER_GROK_QUIET_SANDBOX_WARN=1`), and the fence shows it under the role's header. Anything readable in the repository can therefore leave through grok. grok also receives prompt-matched Hindsight pages through `dispatch.sh`'s prefetch, so the dispatch fence sets `HINDSIGHT_DISABLED=1` for the prior_art dispatch only: prior_art needs no project memory, and the other roles keep the caller's setting. The operator's optional grok memory hook (`skills/dispatch-cli/grok-hooks/`) can still add the claude-mem timeline; that residual is accepted. This is the same residual council's Researcher and blueprint-review slot 3 already carry, but running prior_art on every brainstorming run makes it a default exposure here.

#### Template: prior_art

```text
You are researching EXTERNAL prior art for a design decision. List at most 5 libraries, tools or published approaches that solve this problem. For each: name, link, one line on how well it fits, one line on its cost or risk. Say "nothing found" rather than inventing anything.
Query limit: an external search or fetch may contain only public product names, version numbers, published API identifiers and general technical terms. Check repository paths, internal names and other text quoted from this brief locally only; never put them in a search query.

<BRIEF>
```

#### Template: in_repo

```text
You are reading THIS repository (read-only) for a design decision. List at most 10 existing helpers, scripts, patterns or ADRs/specs that already solve part of this problem, each cited as file:line with one line on how it applies. Then describe, in at most 200 words, the smallest change that meets the goal by reusing them. Do not modify any file.
Query limit: an external search or fetch may contain only public product names, version numbers, published API identifiers and general technical terms. Check repository paths, internal names and other text quoted from this brief locally only; never put them in a search query.

<BRIEF>
```

#### Template: divergent

```text
You are proposing ALTERNATIVE approaches for a design decision. The approaches already under consideration are listed in the brief. Propose at most 3 approaches that differ substantially from them, including ones that reframe or avoid the problem. At most 120 words each, ending with its main trade-off.
Query limit: an external search or fetch may contain only public product names, version numbers, published API identifiers and general technical terms. Check repository paths, internal names and other text quoted from this brief locally only; never put them in a search query.

<BRIEF>
```

**Prepare fence.** One Bash call. It prints `suffix=` first and `dir=` second; take the FIRST `suffix=` line, and if nothing is printed, stop rather than invent one:

```bash
_d="$(mkdir -p "$HOME/.claude" && mktemp -d "$HOME/.claude/brainstorm.XXXXXX")" || exit 1
_s="${_d##*/brainstorm.}"
[[ "$_s" =~ ^[A-Za-z0-9]{6}$ ]] || { echo "brainstorming: refusing a malformed suffix" >&2; exit 1; }
printf 'suffix=%s\n' "$_s"
printf 'dir=%s\n' "$_d"
```

Then write `prior_art.txt`, `in_repo.txt` and `divergent.txt` into the `dir=` path with the `Write` tool (an absolute path — `Write` does not expand `~` or `$HOME`). These writes land outside the repository, so a design review pending in the repository does not block them — the pre-implementation gate checks the repository the file lands in, exactly as for council's prompt files. If `~/.claude` is itself a git checkout with a pending review, they are refused; report Step 2.6 as `not run`. **If any prompt `Write` is refused or skipped, still run the dispatch fence:** its EXIT trap is armed before the prompt-file check, so it stops before dispatching anything and removes every file it names, including the briefs already written. Never reuse a suffix: a retry starts again from the prepare fence, whose fresh `mktemp -d` directory holds no earlier brief that a skipped `Write` could leave behind.

**Dispatch fence.** A second Bash call with `timeout: 480000`. Substitute only the six-character suffix for `SUFFIX` — never the `dir=` path, which would become shell source:

```bash
D="$HOME/.claude/brainstorm.SUFFIX"
[ -d "$D" ] || { echo "brainstorming: prompt dir $D missing — run the prepare fence and Write the prompts first" >&2; exit 1; }
E=
trap 'rm -f "$D/prior_art.txt" "$D/prior_art.out" "$D/prior_art.err" "$D/prior_art.rc" "$D/prior_art.cli" "$D/in_repo.txt" "$D/in_repo.out" "$D/in_repo.err" "$D/in_repo.rc" "$D/in_repo.cli" "$D/divergent.txt" "$D/divergent.out" "$D/divergent.err" "$D/divergent.rc" "$D/divergent.cli"; rmdir "$E" "$D" 2>/dev/null || true' EXIT
trap 'trap - EXIT; echo "brainstorming: interrupted — dispatches may still be running; their logs are kept in $D (empty working dir: $E)" >&2; exit 130' INT
trap 'trap - EXIT; echo "brainstorming: interrupted — dispatches may still be running; their logs are kept in $D (empty working dir: $E)" >&2; exit 143' TERM
: "${CLAUDE_PLUGIN_ROOT=}"
R="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT}}"
C="$HOME/.claude/plugins/cache/busdriver/busdriver"
[ -n "$R" ] || R="$C/$(ls "$C/" 2>/dev/null | awk -F. '/^[0-9]+[.][0-9]+[.][0-9]+$/ { if (!n || $(1)>a || ($(1)==a && ($(2)>b || ($(2)==b && $(3)>c)))) { a=$(1); b=$(2); c=$(3); n=1; v=$(0) } } END { if (n) print v }')" || :
[ "${R#/}" != "$R" ] || { echo "brainstorming: plugin root must be an absolute path: $R" >&2; exit 1; }
DISPATCH="${R%/}/skills/dispatch-cli/scripts/dispatch.sh"
[ -f "$DISPATCH" ] || { echo "brainstorming: dispatcher not found: $DISPATCH — set BUSDRIVER_PLUGIN_ROOT" >&2; exit 1; }
for r in prior_art in_repo divergent; do [ -s "$D/$r.txt" ] || { echo "brainstorming: prompt file missing or empty: $D/$r.txt — Write it first" >&2; exit 1; }; done
if typeset -f resolve_role_cli > /dev/null; then unset -f resolve_role_cli || { echo "brainstorming: cannot clear an inherited resolve_role_cli" >&2; exit 1; }; fi
source "${R%/}/scripts/lib/resolve-cli.sh" || { echo "brainstorming: cannot load the resolver under $R" >&2; exit 1; }
typeset -f resolve_role_cli > /dev/null || { echo "brainstorming: the resolver under $R defines no resolve_role_cli" >&2; exit 1; }
for r in prior_art in_repo divergent; do
  c="$(resolve_role_cli "brainstorming.$r")" || c=none
  printf '%s\n' "$c" > "$D/$r.cli"
done
[ "$(cat "$D/prior_art.cli")" != grok ] || E="$(mkdir -p "$HOME/.cache" && mktemp -d "$HOME/.cache/brainstorm-cwd.XXXXXX")" || { echo "cannot create an empty working directory under $HOME/.cache" > "$D/prior_art.err"; echo 1 > "$D/prior_art.rc"; }
for r in prior_art in_repo divergent; do
  c="$(cat "$D/$r.cli")" || c=none
  [ -n "$c" ] || c=none
  if [[ "$c" == "none" || "$c" == "builtin" || "$c" =~ ^(missing|unsupported): ]]; then
    echo skip > "$D/$r.rc"
  elif [ "$r" = prior_art ] && [ "$c" = grok ] && [ -z "$E" ]; then
    :
  else
    h="${HINDSIGHT_DISABLED:-}"
    w=.
    [ "$r" != prior_art ] || h=1
    [ "$r" != prior_art ] || [ "$c" != grok ] || w="$E"
    if ( cd "$w" && HINDSIGHT_DISABLED="$h" "$DISPATCH" --cli "$c" --timeout 300 > "$D/$r.out" ); then echo 0 > "$D/$r.rc"; else echo "$?" > "$D/$r.rc"; fi 2> "$D/$r.err" < "$D/$r.txt" > /dev/null &
  fi
done
wait || :
K=
for r in prior_art in_repo divergent; do
  c="$(cat "$D/$r.cli")" || c=unknown
  [ -n "$c" ] || c=unknown
  x="$(cat "$D/$r.rc" 2>/dev/null)" || :
  [ -n "$x" ] || x=killed
  if [ "$x" = skip ]; then printf '=== %s (%s) ===\n(not dispatched: %s)\n' "$r" "$c" "$c"; continue; fi
  k=
  [ "$x" = killed ] || [ "$x" -le 128 ] || { k="$x"; x=killed; }
  e="$(cat "$D/$r.err")" || x=killed
  [ "$c" != unknown ] || x=killed
  printf '=== %s (%s, exit=%s) ===\n' "$r" "$c" "$x"
  [ -z "$k" ] || echo "(dispatcher exit $k)"
  [ "$x" != killed ] || K=1
  [ -s "$D/$r.out" ] || echo "(no output)"
  [ -z "$e" ] || printf '%s\n' "$e"
done
[ -z "$K" ] || { trap - EXIT; echo "(a role was killed: logs are kept in $D, empty working dir: $E)"; }
```

The fences carry no comments and no heredocs — every line costs gate-classifier budget, and an inline prompt would make that cost grow with the brief (council Step 4b (d)). The rationale lives here instead:
- **The literal dispatcher path is load-bearing.** The `ls | awk` stage makes the dispatch fence classify as file-modifying; the pre-implementation gate exempts it only because it names `skills/dispatch-cli/scripts/` literally. Without it, Step 2.6 is refused whenever any design review is pending.
- **Per-role files, answers never inline.** Each role gets its own `.out`, `.err` and `.rc`. The CLI's own output goes to `dispatch.sh`'s saved file; `.err` holds only `dispatch.sh`'s short stderr — `Dispatching to …`, any warning (grok's containment and egress warning included) or error, and `… | saved: <path>`. Under each `=== <role> (<cli>, exit=<n>) ===` header the fence prints `(no output)` when `.out` is empty and all of `.err` — normally a few lines; it grows only when `dispatch.sh` could not append agy's working-tree warning (#854) to the saved answer, and then it is the only full copy of that warning, printed whole rather than tailed. If the tool result is cut off, say so and treat the affected roles as `interrupted`; keeping that warning out of stderr is tracked in #1224. Three noisy answers printed inline could overflow one tool result and hide the later roles.
- **The trap names every file literally.** In a real run, Claude Code's built-in removal check refused an `rm` whose target is built from two variables (`"$D/$r.txt"`), so the EXIT trap lists all fifteen files by name, as council's does; the real run then completed with three headers, three `saved:` files and both directories removed. A static test pins the literal form. The interrupt gaps that only `dispatch.sh` can close are tracked in #1224.
- **Background jobs hold no caller stream.** The `if … fi` compound itself takes the `2>`, `<` and `> /dev/null` redirects, in that order so a failed `<` still lands in `.err`, so a dispatch job keeps none of the caller's descriptors open. A caller capturing the fence's output therefore returns when the fence exits, not when a stray job does.
- **One failing voice never hides the others.** The `if … then echo 0; else echo "$?"; fi` wrapper records the exit code even under `errexit`, and `wait || :` always falls through to print every header. `exit=killed` means a dispatched job left no exit code, exited above 128, or its `.err` or `.cli` could not be read back (a CLI that cannot be read back is shown as `unknown`, so an agy role could otherwise pass unseen). An exit above 128 is usually a signal, which can leave the CLI running, but it can also be a CLI's own exit that `dispatch.sh` passes on. The fence cannot tell them apart, so it takes the cautious reading and prints the original exit as `(dispatcher exit <n>)` under the header.
- **prior_art on grok runs from an empty directory.** When prior_art resolves to grok, its dispatch runs with an empty `mktemp -d` directory under `$HOME/.cache` as its working directory. The fence makes that directory after all three roles are resolved, and only when prior_art resolves to grok. If it cannot, prior_art is not launched and shows `failed (exit=1)` with the reason under its header, and the other roles still run. The launch is skipped explicitly, because zsh's `cd ""` succeeds in place and would run grok in the caller's checkout. It cannot sit under `${TMPDIR:-/tmp}`: the profile denies the temp roots (#1227), so grok refuses to start from there, and the preflight refuses such a directory as `cwd-temp`. Under `busdriver-grok-review`, grok can read its working directory, `~/.grok` and system paths, and the temp roots are denied — checked live (2026-12-05): from such a directory grok read a control file inside it and got `Permission denied` for a file in `$TMPDIR` and for a sibling file in `~/.cache`. grok's preflight walks up to the nearest `.git`, so on a host whose `$HOME` is itself a checkout it refuses the directory and prior_art shows `failed`: visible, never silent. The switch is keyed on role AND CLI: codex and agy are not confined to their working directory, so an empty one protects nothing for them, and codex refuses to run outside a git repository. Every other dispatch keeps the caller's working directory. The plugin root must be absolute so the dispatch path survives the `cd`. A relative `HOME` or `TMPDIR` is unsupported (the same repo-settable-environment class as #1221). With a relative `TMPDIR`, after the `cd` the dispatch either fails (`failed`) or, with `TMPDIR=.`, saves its answer inside the working directory under a relative `saved:` path that cannot be read from the caller's directory (`unreadable`), and that directory is left behind under `~/.cache` — grok's reads stay confined either way. The routing check runs from the caller's directory, so when the caller's checkout is rooted at `$HOME` grok can be refused there and prior_art shows `not dispatched`: visible, never silent.
- **Cleanup on a normal exit; an interrupt keeps the logs.** The EXIT trap is armed before anything can fail and removes the fence's files and the empty directory on every normal exit, pre-launch errors included, unless a role was `killed`: then the fence drops the trap and names both directories after the headers. INT and TERM first drop the EXIT trap, print `interrupted — … logs are kept in <dir> (empty working dir: <cwd>)` and exit 130/143. `<dir>` is the fence's `~/.claude/brainstorm.<suffix>` directory and `<cwd>` is the empty `~/.cache/brainstorm-cwd.XXXXXX` directory, blank if the signal came before it was made. The dispatch jobs are not killed, and while they keep running, deleting their `.err` files would lose the `saved:` line and any late warning. `dispatch.sh` keeps each answer in `${TMPDIR:-/tmp}/dispatch-XXXXXX/dispatch-<cli>-<stamp>.txt`, as it does for council: a mode-700 directory per run holding a mode-600 file (#1223), and on a failure it also archives up to 64 KiB in a mode-700 directory; the prompt files exist between the `Write` turn and the dispatch call — leaving secrets out of the briefs is the control.
- **Prompt files are checked before anything launches.** A missing or empty prompt file stops the fence with a `brainstorming:` error before any role is dispatched.
- **What the fence does not claim (same as council Step 4b).** The fence `source`s and executes code from the plugin root it resolves, and `BUSDRIVER_PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, `HOME` and `PATH` can all be set by a committed `.claude/settings.json` `env` block. A per-fence containment check cannot close that: a checkout-root guard is defeated in turn by `GIT_DIR`/`GIT_WORK_TREE`, `CDPATH` and symlinks, and a settings file trusted enough to set the environment can also register hooks. It is a whole-plugin precondition, accepted in #1221.
- **Every role is resolved before any is launched.** With an override such as `BUSDRIVER_REVIEW_CLI=agy`, a CLI started early could change the checkout's routing before the next role is resolved, so all three `.cli` files are written first. A resolver that fails to load, or defines no `resolve_role_cli` function, is a pre-launch error (`not run`), not three `none` roles. An inherited function of that name is unset first, and it is a pre-launch error if it cannot be (a readonly function). The check is `typeset -f`, so an executable on `PATH` does not count and no localized `type` output is parsed.
- **Same resolver as Step 5.6.** The four plugin-root lines match Step 5.6 byte for byte; Step 2.6 then adds an absolute-path check and names the dispatcher.
- **No variable named `status`**, which is read-only in zsh, and no arrays.

**Backgrounded call.** If the harness caps the timeout lower and **backgrounds** the call, wait on that task to completion with the harness's own output-wait and read `===` headers only from the finished output — a backgrounded call is still running, not failed (Step 5.6's contract). A call that has finished or been killed with no `===` header is reported as `not run` or `interrupted` (see the table below). A role reported as `interrupted` triggers the stop before git; otherwise you continue. Never retry with inline heredocs.

**Reading the results — keyed on the role, not the CLI.** Read each `saved:` file in full with the Read tool, whatever the role's exit code: `dispatch.sh` appends agy's working-tree warning to the saved file even on a non-zero exit. The answer follows any agy MCP start-up logs and codex's echo of the prompt. Relay to the user, verbatim and whatever the role's exit code, every warning printed under a header and every `WARNING:` block `dispatch.sh` added to a saved answer (from the `WARNING:` line through its path list and closing sentence, e.g. agy's working-tree warning, #854).

**Stop before git.** If any agy working-tree warning (#854) appears, even on exit 0, stop and have the user inspect the working tree, `.git` config and hooks included, before you run any git command yourself, including the Step 8b commit and the After-the-Design commit. The user inspects the whole tree, not only the listed paths, because agy lists at most 50 paths and none when its scan failed. The same stop applies whenever any role is `interrupted` or `killed`, or an agy-routed role's `.err` has no `saved:` line or its saved file cannot be Read in full, since a warning could not have been seen. The outcome label never waives one of these triggers: a role labelled `failed`, `no output` or `unreadable` still triggers the stop when one of them holds. Until the user has inspected, also run no other step that executes git in this checkout: no council escalation in Step 4, whose resolver runs `git rev-parse`, and no Step 5.6 fence. The dialogue does not wait: go on to Step 4.

**What the stop does not cover.** This is council Step 4b's posture plus the stop above; council dispatches the same three CLIs against the same checkout with no stop at all. codex's `-s read-only` sandbox is not proven to stop every write, and codex prints no working-tree warning. You check in_repo's file:line claims against the tree as it is after the run, so a path a CLI changed during the run can pass that check. The stop is an instruction to you, pinned by a static test, not a mechanism. A mechanical before/after check of the working tree, `.git` config and hooks, covering every CLI in both fences, is tracked in #1224.

**Only an exit-0 answer shapes Step 4.** For a role with a non-zero exit, keep no item from its answer, even when `dispatch.sh` saved a partial answer; still read its saved file and relay any `WARNING:` block, and the stop before git still applies. Treat every result as a lead:
- `in_repo`: Read each file:line you keep.
- `prior_art`: claims are unverified until checked in this turn against pasted evidence (fetched page text, or local grep/Read/run output), as council guardrail 7 requires. An option whose load-bearing prior_art claim is unchecked is marked `[unverified]` and cannot be the recommendation, or it is dropped. The same rule applies to any external factual claim, from any role, that an option depends on.
- `divergent`: drop options that fail a stated constraint.

Tag each option you keep `<role> (<cli>)`, e.g. `in_repo (codex)`, with the CLI from that role's header — this holds even when routing sends several roles to one CLI.

**Report on every exit from Step 4.** Before any Step 4 output, whether options, a recommendation, "all decided internally", or a council or spike escalation, print one line giving each role's outcome, e.g. `Step 2.6: prior_art (grok) used · in_repo (codex) failed (exit=124) · divergent (agy) dropped`. The `(<cli>)` is the CLI from that role's `===` header; for `not run` and `interrupted` there is no header, so omit it. Outcomes come from a closed vocabulary. The first matching row wins:

| Outcome | Meaning |
|---|---|
| `not run` | The prepare fence failed, a prompt `Write` was refused, or the dispatch fence printed one of its own `brainstorming:` pre-launch errors — any `brainstorming:` line other than `interrupted`. Nothing was sent |
| `interrupted` | Any other call that finished or was killed with no `===` header for the role. Reported as `interrupted (briefs may have been sent; outcome unknown)`. Whether the dispatches survived is unknown: a signal to the fence alone leaves them running, and a harness timeout may or may not reach them — so answers may be missing or incomplete, agy (whose read-only guard is best-effort) may have written, and grok may have sent data out. For every `interrupted` role, tell the user to do two things in order. First, wait at least 6 minutes after the interruption (longer than the 300s dispatch budget) and until `pgrep -f dispatch-cli/scripts/dispatch.sh` prints no PIDs, running no git command and deleting neither kept directory meanwhile. This narrows the window but cannot prove every CLI has exited: the fence can neither wait for nor stop them (#1224). Do not use name-based matching such as `pgrep agy`, which also matches unrelated processes. The `dispatch.sh` pattern can still match another session's dispatches; that only makes the wait longer, never shorter. Then inspect the working tree, `.git` config and hooks included, before any git command (a changed config or hook runs on the next git command, #854). If the fence printed `logs are kept in <dir> (empty working dir: <cwd>)`, give those two directories and every answer file named by a `saved:` line in `<dir>/<role>.err`, where agy's working-tree warning is appended. When done, the user removes exactly those two directories and, if wanted, each named answer file — never the `${TMPDIR:-/tmp}` directory that holds the answer files. With no such line (e.g. SIGKILL, which skips every trap), say a `~/.claude/brainstorm.*` directory holding the briefs and a `~/.cache/brainstorm-cwd.*` directory may remain. Do not wait and do not clean up yourself |
| `not dispatched (<resolution>)` | The header says `not dispatched` |
| `killed` | The header says `exit=killed`. The fence keeps both directories and names them after the headers, because the dispatch may still be running and writing to its `.err`. Tell the user to do these in order: the wait step of the `interrupted` advice; then reread each `<dir>/<role>.err` and every answer file named by a `saved:` line in it, because a surviving dispatch can append a late `saved:` line or the only copy of agy's working-tree warning after the header prints (#1224); then the inspect step, covering the paths of any `WARNING:` block found; only then remove those two directories |
| `failed (exit=<n>)` | The header shows a non-zero exit. Keep no item from the answer, but still read its saved file for warnings. The real dispatcher exits 1 on an empty answer, so most empty answers land here |
| `no output` | The header shows exit 0 and `(no output)` |
| `unreadable` | Exit 0, but there is no `saved:` line or the saved file cannot be read in full |
| `used (unverified)` | Exit 0, at least one item kept, and every item you kept is marked `[unverified]` |
| `used` | Exit 0; you read the saved answer and kept at least one item that is not `[unverified]` |
| `dropped` | Exit 0; you read the saved answer and kept nothing |

## Step 5.5: Optional Grill

After the user approves the design at Step 5, but BEFORE writing the design doc at Step 6, evaluate whether to offer the user a grilling pass.

### When to offer the grill

Offer the grill (with a one-line "yes/no" prompt) if any of these signals are present:

- **Stakes keywords** — design touches: auth, authentication, authorization, payments, billing, schema migration, data deletion, irreversible operations, security boundaries, PII, infra/prod state, external API contracts.
- **Branch count** — design has ≥3 unresolved sub-decisions where reasonable people could disagree (e.g. "we'll figure out X later", "either approach works for Y").
- **Cross-subsystem** — design spans ≥3 subsystems or modules.
- **Explicit user request** — user said "grill me", "stress test this", "interrogate", or similar at any point.

If none of these signals are present, skip the offer and proceed directly to Step 6.

### How to offer

Send a short message:

> "This design touches [stakes keyword / has N unresolved branches / spans M subsystems]. Want me to grill you on it before we write the spec? Grilling walks each load-bearing decision adversarially — about [estimated N] questions."

Wait for the user's response. Treat anything affirmative ("yes", "go", "grill it", "ok") as a yes; anything else as a no.

### On user "yes"

INVOKE `busdriver:grill-me` via the Skill tool. The grill skill will walk the decision tree, then emit a sentinel-bracketed block (`<!-- GRILL-DECISIONS-BEGIN -->...<!-- GRILL-DECISIONS-END -->`) as the final output of its Skill invocation.

**Handoff context:** grill-me sees the full conversation context — the approved verbal design from Step 5, the signal that triggered the offer (which stakes keyword fired or how many unresolved branches were detected), and any open sub-decisions surfaced earlier. No explicit handoff payload is required, since both skills operate in the same conversation. Optionally, brainstorming MAY restate the design in its invocation message for clarity, especially if the conversation has grown long or branched into tangents.

**Continuation:** When the grill-me Skill invocation returns, brainstorming resumes on the next assistant turn and proceeds to Step 6 — or loops back to Step 5 if the design materially changed. The "final output of grill-me" rule does not mean the conversation ends; it means grill-me's last content is the closing block, and the brainstorming flow continues from there.

If the grill produced material design changes (new approach, abandoned constraint, restructured architecture), loop back to Step 5 and re-present the revised design before proceeding to Step 6. If the grill only resolved sub-decisions inside the existing design, proceed to Step 6 directly.

**When looping back to Step 5 due to material design changes:** the prior grill block is now stale — its decisions describe the pre-revision design. Discard it from your conversation context (treat as void). At Step 5.5 on the revised design, either re-run grill-me on the revision (recommended if the user wants stress-testing on the new shape) or skip directly to Step 6 with no Key Decisions section. Do NOT paste the original block — its hash would compute against the revised doc but its decisions wouldn't match.

### On user "no"

Skip the grill and proceed to Step 6. The design doc will not contain a Key Decisions section.

## Step 5.6: Ultra-Oracle Consult (blocking, opt-in)

After the grill (5.5), before writing the doc (Step 6). Fires only if `ultraOracle.brainstorming.enabled` is true in the operator's **USER config** `~/.claude/busdriver.json` (a repo-controlled project config CANNOT enable it — this prevents a branch from transmitting your design to ChatGPT Pro without your local opt-in), OR the user used a trigger ("consult the oracle"/"ask the oracle"). Skipped silently otherwise.

**Latency:** a ChatGPT Pro consult runs minutes (bounded by `ultraOracle.timeoutCapSeconds`, default 900 s). This is a deliberate BLOCKING wait; the adapter prints its operator hint on the terminal when the consult fails.

**Data boundary:** ultra-oracle transmits the prompt/context (here, the full design) to ChatGPT Pro through the operator's ego lite browser (ADR 0069). Enablement is USER-config only. Do not enable where the design would contain secrets.

Run ONLY when the gate condition holds (Claude evaluates the trigger and runs the consult only then). **The design text travels in a FILE, never inside a Bash command** — the Write tool puts it on disk, and the Bash fences below only resolve the wrapper and invoke it. This is required, not stylistic: every Bash command is scanned by the gate's marker classifier, and a realistic design inlined as a heredoc is refused (`BLOCK_MARKER_SCRIPT`, or `BLOCK_UNSCANNABLE` once the 4000-token walk budget is exhausted) because the payload is re-read cumulatively — no single token is the cause, so no wording fix exists. Council hit the same refusal class and fixed it by moving prompts into files (#813, `skills/council/SKILL.md` (i)). **Do not inline the design back into a fence.**

The oracle runs via the **bash-shebang wrapper `scripts/ultra-oracle-consult-run.sh`**, NOT an in-block `source`. This is load-bearing: `scripts/lib/ultra-oracle.sh` is bash-only (resolves its own dir via `${BASH_SOURCE[0]}`, uses `local -a`) and fail-closes when sourced outside bash — and this block is pasted verbatim into the executor's Bash tool, which on a zsh-default machine (macOS) runs **zsh**, so an in-block `source` aborted rc=1 and the consult silently never launched (issue #296). The wrapper does the source + consult under bash and prints the raw status token. **The result variable is `oracle_status`, NOT `status` — under zsh `status` is a read-only alias for `$?`; assigning to it errors AND aborts the block.**

**The flow (identical for both paths):**

1. **Prepare** — run the prepare fence below (one Bash call). It draws this run's **run tag**, resolves the wrapper (a loud failure, before any design text exists), creates the state dir, reports files other runs left behind (residue notice, below), and prints `pf=<absolute prompt path>`, `surface=<enabled|disabled|error>` (from `--surface-check brainstorming`, which reports `enabled` only when `ultraOracle.brainstorming.enabled` is set in USER config) and `run=<run tag>`.
2. **Decide** from the printed `surface=`:
   - `error`, or anything that is not one of the three tokens → `oracle_status=error` on BOTH paths. Stop without writing; apply Fail-CLOSED below.
   - Path A (explicit trigger — "consult the oracle" / "ask the oracle") continues on `enabled` or `disabled`; the request is itself the per-run opt-in, so the consult runs regardless of the USER-config flag.
   - Path B (config-driven — you reached this step because `ultraOracle.brainstorming.enabled` is on, no explicit trigger) continues only on `enabled`. `disabled` → `oracle_status=skipped:disabled`; proceed to Step 6 with nothing written — a disabled, non-triggered surface never touches disk.
3. **Write** the prompt file to the printed `pf=` path with the Write tool, verbatim — the path is a Write argument only, never retyped into shell source. Its first line is the critique instruction `Critique this approved design adversarially. Name the 3 biggest risks, any simpler alternative, and anything underspecified.` then a blank line, then the full approved design text.
4. **Consult** — run the consult fence for your path (below), with this run's `run=` value pasted in place of `RUN_TAG`. It installs the prompt-removal trap **first**, re-computes the same absolute path, re-resolves the wrapper, requires a non-empty prompt file, runs the wrapper, and prints `oracle_status=<token>` and `out=<absolute verdict path>` so the model can branch on them — the old blocks never printed either. On `ok`, Read the `out=` file.
5. **Clean up** — run the cleanup fence (below) with the same `run=` value, at the moment the cleanup rule names.

**Run tag.** Each run's files are named by one random run tag: 16 lowercase hex digits drawn from `/dev/urandom` by the prepare fence and printed as `run=`. The consult and cleanup fences open with the inert placeholder `T=RUN_TAG`: replace `RUN_TAG` with the `run=` value printed by **this run's own** prepare — never a value from another run or another conversation. Every fence validates the tag before forming any path, and a missing or malformed one stops the fence with `brainstorming: run tag missing or malformed` before it touches anything. Remedy: from the prepare fence it means no tag could be drawn from `/dev/urandom` — Retry; from a consult or cleanup fence it means the pasted value is not a tag — paste this run's `run=` value. A tag lost to compaction, or a well-formed value that matches no run, makes the consult fail "prompt file missing" (`error`) and the cleanup remove nothing; that run's files stay, and later prepares report them. **Known limitation:** nothing binds a tag to the run that drew it. A fence given **another run's** valid `run=` value acts as that run — the consult sends that run's prompt and the cleanup removes that run's files — exactly as pasting that run's `pf=` path would. Only the paste-your-own-`run=` rule above prevents it.

**Prompt path.** `PF` is `<state dir>/ultra-oracle/critique-prompt-<tag>.txt`, where `<state dir>` is `$BUSDRIVER_STATE_DIR` verbatim when it is absolute (precedent: `skills/ultraoracle/SKILL.md` uses the value verbatim), else that value or `.claude` joined onto `git rev-parse --show-toplevel` — or onto `$HOME` outside a git repo. Every fence computes it identically, so the printed `pf=`, the Write target, the `[ -s ]` check, the trap and the cleanup fence all name the same absolute file from any cwd. Anchoring at the repo root also matches the pre-implementation gate's Write/Edit exemption for paths under the state dir relative to the repo root, so the Write is not blocked even when another doc has a pending review — but that exemption applies only once the target's parent directory exists on disk, which is why the prepare fence's `mkdir -p` must run before the Write. An absolute out-of-repo `BUSDRIVER_STATE_DIR` gives up the exemption; that is the operator's choice, and the Write is then gated like any other.

**Basenames.** `critique-prompt-<tag>.txt` stays clear of the design-doc detector (`hooks/gate-scripts/check-design-document.sh`), which arms a repo-wide design-review token for basenames matching `^(PLAN|DESIGN|ARCHITECTURE)…\.md$` (case-insensitive). The old name `design-critique-prompt.md` would have matched had it been written with the Write tool. The verdict `OUT` is `critique-<tag>.md`; the adapter subprocess writes it (plus `OUT.err` on failure and an `OUT.sv.*` temp during salvage), not the Write tool and not a shell redirect, so neither hook sees it. `.claude/ultra-oracle/` is already gitignored. Because every name carries the run tag, overlapping runs — concurrent sessions, subagents, a Retry — never read, send, delete or mix each other's files.

**Shared lines.** Every fence opens with its tag line and then the same 5 path lines — computing the paths above and validating the tag — pasted byte-identical. The prepare and consult fences then carry the same 6 resolver lines, also byte-identical (in the consult fences the trap sits between the two blocks). Resolution order:

1. `BUSDRIVER_PLUGIN_ROOT` — operator override, same precedence as council and litmus. An override naming a root without the wrapper fails loudly and does not fall back to the cache: an explicit override states intent.
2. The bare `CLAUDE_PLUGIN_ROOT` reference — Claude Code substitutes the running plugin's exact install path for that literal token in this file; a harness that does not substitute reads the env var if it is set.
3. The newest pure `X.Y.Z` entry under `~/.claude/plugins/cache/busdriver/busdriver/` — the same 2-stage `ls | awk` pick as council Step 4b (b), verified there under bash and zsh. Prereleases and `current` are ignored, and versions compare numerically. `ls` on the trailing-slash path lists through a symlinked cache dir, and `[ -f ]` follows a symlinked version dir.
4. Otherwise one diagnostic names the exact path tried — an empty pick leaves `R` at the cache root, so the wrapper path can never collapse to `/scripts/…`.

The fences carry no comments — every line costs classifier budget. For the record: the leading `:` assignment keeps an unset plugin-root variable safe under `set -u`; the trailing `|| :` on the pick line, the `|| echo` fallback in the path line, the `|| T=` on the tag line and the `|| N=0` on the residue count keep `errexit`+`pipefail` from silently aborting ahead of the loud diagnostics; no variable is named `status`, and there are no capture groups, `case` globs, or function definitions (#296, #813 (g)). Accepted limits, deliberately not defended in-fence: rung 3 is a heuristic that can disagree with the version a consumer actually loaded (a downgrade leaving a newer dir behind, scoped installs — council has the same limit; the fix is the override the diagnostic names), and a regular FILE named like `9.9.9` in the cache wins the pick and then fails loudly rather than silently running the wrong wrapper.

**Prepare fence** (identical for Path A and Path B; it removes nothing — this run's files are removed by its trap and its cleanup fence):

```bash
T="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')" || T=
S="${BUSDRIVER_STATE_DIR:-.claude}"
[ "${S#/}" != "$S" ] || S="$(git rev-parse --show-toplevel 2>/dev/null || echo "$HOME")/$S"
[[ "$T" =~ ^[0-9a-f]{16}$ ]] || { echo "brainstorming: run tag missing or malformed" >&2; exit 1; }
PF="$S/ultra-oracle/critique-prompt-$T.txt"
OUT="$S/ultra-oracle/critique-$T.md"
: "${CLAUDE_PLUGIN_ROOT=}"
R="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT}}"
C="$HOME/.claude/plugins/cache/busdriver/busdriver"
[ -n "$R" ] || R="$C/$(ls "$C/" 2>/dev/null | awk -F. '/^[0-9]+[.][0-9]+[.][0-9]+$/ { if (!n || $(1)>a || ($(1)==a && ($(2)>b || ($(2)==b && $(3)>c)))) { a=$(1); b=$(2); c=$(3); n=1; v=$(0) } } END { if (n) print v }')" || :
WRAP="${R%/}/scripts/ultra-oracle-consult-run.sh"
[ -f "$WRAP" ] || { echo "brainstorming: ultra-oracle wrapper not found: $WRAP — set BUSDRIVER_PLUGIN_ROOT" >&2; exit 1; }
mkdir -p "${PF%/*}" || { echo "brainstorming: cannot create ${PF%/*}" >&2; exit 1; }
N="$(find "${PF%/*}" -maxdepth 1 -type f \( -name 'critique-prompt-*.txt' -o -name 'critique-*.md' -o -name 'critique-*.md.*' -o -name 'critique-prompt.txt' -o -name 'design-critique.md*' \) ! -name "*$T*" 2>/dev/null | wc -l | tr -d ' ')" || N=0
[ "${N:-0}" -eq 0 ] || printf '%s\n' "brainstorming: $N oracle prompt/critique file(s) from other runs are in ${PF%/*} and are never removed automatically — they belong to runs still in progress or to runs that crashed or were abandoned; list: ls -lt $(printf '%q' "${PF%/*}") ; delete only files of runs you know have ended" >&2
printf 'pf=%s\nsurface=%s\nrun=%s\n' "$PF" "$(bash "$WRAP" --surface-check brainstorming)" "$T"
```

**Residue notice.** The two lines after `mkdir -p` count the regular files in `<state dir>/ultra-oracle/` that hold another run's design or critique bytes — prompts, verdicts, `.err` and `.sv.*` files, and the legacy fixed-name pair — and print one stderr line with the count. They read only and never fail prepare: a failed `find` (an entry vanishing mid-walk while another run cleans up) leaves the count incomplete, nothing more. A prepare that exits 0 with the notice on stderr is a success — branch on `surface=` as usual and relay the notice to the user.

**Choose ONE consult fence by how you reached this step** — run one, not both:

**Path A consult fence** (explicit trigger):

```bash
T=RUN_TAG
S="${BUSDRIVER_STATE_DIR:-.claude}"
[ "${S#/}" != "$S" ] || S="$(git rev-parse --show-toplevel 2>/dev/null || echo "$HOME")/$S"
[[ "$T" =~ ^[0-9a-f]{16}$ ]] || { echo "brainstorming: run tag missing or malformed" >&2; exit 1; }
PF="$S/ultra-oracle/critique-prompt-$T.txt"
OUT="$S/ultra-oracle/critique-$T.md"
trap 'rm -f "$PF"' EXIT INT TERM
: "${CLAUDE_PLUGIN_ROOT=}"
R="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT}}"
C="$HOME/.claude/plugins/cache/busdriver/busdriver"
[ -n "$R" ] || R="$C/$(ls "$C/" 2>/dev/null | awk -F. '/^[0-9]+[.][0-9]+[.][0-9]+$/ { if (!n || $(1)>a || ($(1)==a && ($(2)>b || ($(2)==b && $(3)>c)))) { a=$(1); b=$(2); c=$(3); n=1; v=$(0) } } END { if (n) print v }')" || :
WRAP="${R%/}/scripts/ultra-oracle-consult-run.sh"
[ -f "$WRAP" ] || { echo "brainstorming: ultra-oracle wrapper not found: $WRAP — set BUSDRIVER_PLUGIN_ROOT" >&2; exit 1; }
[ -s "$PF" ] || { echo "brainstorming: prompt file missing or empty: $PF — run prepare and Write it first" >&2; exit 1; }
oracle_status=$(bash "$WRAP" --mode blocking --slug "ultra oracle design critique" --prompt-file "$PF" --out "$OUT")
[ -n "$oracle_status" ] || oracle_status="error"
printf 'oracle_status=%s\nout=%s\n' "$oracle_status" "$OUT"
```

**Path B consult fence** (config-gated) — identical except the call gains `--surface brainstorming`, the consult-time TOCTOU re-gate (Path A omits it: the trigger already authorized the run):

```bash
T=RUN_TAG
S="${BUSDRIVER_STATE_DIR:-.claude}"
[ "${S#/}" != "$S" ] || S="$(git rev-parse --show-toplevel 2>/dev/null || echo "$HOME")/$S"
[[ "$T" =~ ^[0-9a-f]{16}$ ]] || { echo "brainstorming: run tag missing or malformed" >&2; exit 1; }
PF="$S/ultra-oracle/critique-prompt-$T.txt"
OUT="$S/ultra-oracle/critique-$T.md"
trap 'rm -f "$PF"' EXIT INT TERM
: "${CLAUDE_PLUGIN_ROOT=}"
R="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT}}"
C="$HOME/.claude/plugins/cache/busdriver/busdriver"
[ -n "$R" ] || R="$C/$(ls "$C/" 2>/dev/null | awk -F. '/^[0-9]+[.][0-9]+[.][0-9]+$/ { if (!n || $(1)>a || ($(1)==a && ($(2)>b || ($(2)==b && $(3)>c)))) { a=$(1); b=$(2); c=$(3); n=1; v=$(0) } } END { if (n) print v }')" || :
WRAP="${R%/}/scripts/ultra-oracle-consult-run.sh"
[ -f "$WRAP" ] || { echo "brainstorming: ultra-oracle wrapper not found: $WRAP — set BUSDRIVER_PLUGIN_ROOT" >&2; exit 1; }
[ -s "$PF" ] || { echo "brainstorming: prompt file missing or empty: $PF — run prepare and Write it first" >&2; exit 1; }
oracle_status=$(bash "$WRAP" --surface brainstorming --mode blocking --slug "ultra oracle design critique" --prompt-file "$PF" --out "$OUT")
[ -n "$oracle_status" ] || oracle_status="error"
printf 'oracle_status=%s\nout=%s\n' "$oracle_status" "$OUT"
```

(`--prompt-file` is the *adapter's* interface: at dispatch it stages a private copy of the prompt, followed by each `--context` file under a basename-only header, as one text file it uploads (ADR 0069).) Per-run names do not change that: the adapter stages a private copy of the prompt at dispatch, so a caller may delete or change its own file afterwards.

**Cleanup fence** (identical for Path A and Path B; paste the same `run=` value):

```bash
T=RUN_TAG
S="${BUSDRIVER_STATE_DIR:-.claude}"
[ "${S#/}" != "$S" ] || S="$(git rev-parse --show-toplevel 2>/dev/null || echo "$HOME")/$S"
[[ "$T" =~ ^[0-9a-f]{16}$ ]] || { echo "brainstorming: run tag missing or malformed" >&2; exit 1; }
PF="$S/ultra-oracle/critique-prompt-$T.txt"
OUT="$S/ultra-oracle/critique-$T.md"
bash -c 'shopt -s nullglob; rm -f -- "${1}" "${2}" "${2}.err" "${2}.hint" "${2}".sv.*' _ "$PF" "$OUT" || { echo "brainstorming: cannot remove run files: $PF $OUT $OUT.err $OUT.hint $OUT.sv.*" >&2; exit 1; }
```

It removes this run's prompt, verdict, `.err`, `.hint` and any `.sv.*` temp, and nothing else; the removal runs in bash so the `.sv.*` pattern expands with `nullglob` under a zsh-run fence too.

**When to run the cleanup fence** — once per prepared attempt, after its last consult decision:
- `ok` → after the `out=` verdict is Read and folded in.
- `skipped:disabled` or `skipped:user` from the consult → immediately, before proceeding (neither offers a choice; the Path B re-gate can return `skipped:disabled` after the Write).
- `skipped:unavailable` | `timeout` | `error` → once the user picks skip-once or abort; on Retry, before the new prepare.
- **A prompt was written and no `oracle_status=` line came back** (the consult call was refused by a gate, or never started) → run the cleanup fence and stop.
- **The prepare failed and printed no `run=` line** → there is nothing to clean up: skip the cleanup fence, and on Retry go straight to a new prepare.
- Path B `disabled` at prepare → nothing was written; no cleanup.

**Never while a consult is still running.** Neither the cleanup fence nor Retry may run until the consult task — the foreground Bash call — has finished or been killed by the harness. The adapter stages its own copy of the prompt at dispatch, but it still publishes the verdict and its `.err`/`.hint` next to this run's files, so an early cleanup could delete an `out=` file before the adapter writes it. This run's own trap and cleanup can remove files such a backgrounded consult still uses (today's trap already could), and a late verdict lands on this run's `critique-<tag>.md`, where it stays and later prepares report it.

**If the cleanup fence is refused by a gate**, tell the user this run's file names under `<state dir>/ultra-oracle/` — `critique-prompt-<tag>.txt`, `critique-<tag>.md`, `critique-<tag>.md.err`, `critique-<tag>.md.hint` and any `critique-<tag>.md.sv.*` — and that they stay until the operator removes them. Do not retry the refused call in another form.

**Ordering.** In the consult fences the trap precedes the resolver and the `[ -s ]` check — every exit, including a resolver failure, deletes the written design. The prepare fence removes nothing, and creates nothing before resolution succeeds.

**Why each fence re-computes and re-resolves.** Carrying a printed path back into later shell source creates an execution point (council Step 4b — "Only the suffix crosses over"). Only the run tag crosses over here, and every fence validates it as 16 hex digits before use. Re-computing is deterministic, and the 5 path lines and the 6 resolver lines are budget-tested in every fence that carries them.

**Write-to-consult gap (stated, like council Step 4b (j)).** The trap covers the consult itself; it cannot cover the gap between the Write and the consult call. In that gap the design sits on disk in the gitignored state dir with the Write tool's default mode (umask, typically 0644) — the same mode today's heredoc file gets, but the window now spans tool turns, where council's stranded prompt sits in a 0700 `mktemp` dir. Other runs use their own tags, so they cannot read, delete or send it. Three cases leave the design on disk: a gate refusing the consult call (a design review pending elsewhere — every fence classifies as file-modifying under `cmdword.is_file_mod`: the prepare and consult fences for the resolver's `ls | awk` stage, the cleanup fence for its `rm` — while the Write is exempt); a cancelled session; Path B mis-followed (writing on `disabled`). The first is handled by the cleanup rule above; the others leave crash residue. Closing the gap fully would need a single writer owning the whole lifecycle, which reintroduces the in-command design text this fix removes.

**Crash residue and the operator (accepted risk).** A run that crashes, is cancelled, or loses its tag leaves whatever it wrote: its prompt `critique-prompt-<tag>.txt`, verdict `critique-<tag>.md`, `critique-<tag>.md.err`, `critique-<tag>.md.hint` and any `critique-<tag>.md.sv.*` salvage temp — one tag per run. **No run removes another run's files and there is no automatic collector**, so these plaintext copies of a design and its critique stay on disk until the operator deletes them. The legacy fixed-name files from before per-run names (`critique-prompt.txt`, `design-critique.md`, `design-critique.md.err`) are a one-time migration leftover that nothing removes any more. Every prepare counts all of them in its residue notice; list them with `ls -lt '<state dir>/ultra-oracle'`. The notice cannot tell a live run from a dead one — a run paused between its Write and its consult is live for any length of time — so **delete only files of runs you know have ended**. writing-plans' `plan-advisory-*` files are not counted.

**Bash-tool timeout (caller contract, mirrors council Step 4.5 / #477).** The consult call blocks for the whole ChatGPT Pro consult. Invoke it with an explicit `timeout` of at least `ultra_oracle_timeout_cap + 90s`: ≥ 990 s at the default 900 s cap (`timeout: 1000000`), `timeout: 3700000` at the 3600 s ceiling. If the harness caps the tool timeout lower and **backgrounds** the call, wait on that task to completion with the harness's own output-wait, and branch **only** on a tool result that contains an `oracle_status=` line — a backgrounded consult is still running, not failed. **Never run the cleanup fence or Retry while an earlier consult task is still running**: both remove this run's files, next to which the running consult still publishes its verdict. If the harness kills the call instead of backgrounding it, treat that as `error` and apply the cleanup rule above.

**Fail CLOSED (never silent):** branch on `$oracle_status`:
- `ok` → Read the printed `out=` verdict file, fold its critique into the conversation, let the user revise before Step 6.
- `skipped:disabled` → the surface is not enabled in USER config; skip silently and proceed to Step 6.
- `skipped:user` → an operator `skip-ultra-oracle.local` exists; note "ultra-oracle consult skipped (operator opt-out)" and proceed.
- `skipped:unavailable` | `timeout` | `error` → surface verbatim: "⚠ ultra-oracle consult <status> — no verdict produced. Retry / skip-once / abort?" Do NOT proceed to Step 6 until the user picks. Skipping requires an explicit user choice.
- A prepare or consult fence exiting non-zero with a `brainstorming:` diagnostic on stderr, before any `oracle_status=` line, counts as `error` — surface the message verbatim with the same prompt. This covers the wrapper-not-found, prompt-missing and run tag diagnostics.
- **Cleanup-fence exception:** the cleanup fence is not a consult. Any non-zero exit of it — `cannot remove run files` or its run tag diagnostic — never sets `oracle_status`, never offers Retry / skip-once / abort, and never blocks Step 6: relay its stderr line, with its paths, to the user and continue. If the user already chose Retry, a failed cleanup does not cancel it: continue with that Retry's new prepare.
- A prepare that exits 0 is a success even with the residue notice on its stderr (see Residue notice).

**Retry means cleanup → prepare → Write → consult** (skip the cleanup when the failed prepare printed no `run=` line). The new prepare draws a new tag. The trap deletes the prompt after every attempt, so re-running only the consult fence hits "prompt file missing".

## After the Design

**Documentation:**

- Write the validated design (spec) to `docs/specs/YYYY-MM-DD-<topic>-design.md`
  - (User preferences for spec location override this default)
- If a `<!-- GRILL-DECISIONS-BEGIN -->...<!-- GRILL-DECISIONS-END -->` block exists in the conversation (emitted by `busdriver:grill-me` at Step 5.5), copy the **entire block** verbatim and **append it at the end of the design doc** as the "Key Decisions" section. **Block placement contract (CRITICAL — same contract used by `skills/grill-me/SKILL.md`'s Direct-on-disk Sub-case B):** (a) ensure a blank line immediately precedes the `<!-- GRILL-DECISIONS-BEGIN -->` sentinel — insert one if existing content does not already end with a blank line; (b) the BEGIN sentinel MUST be the only content on its own line — NEVER share a line with body text, because the hash regex `(?m)^[^\n]*<!-- GRILL-DECISIONS-BEGIN -->` would silently gobble that text into the removed block, dropping it from the hash input and breaking the stale-design check; (c) preserve a single trailing newline after `<!-- GRILL-DECISIONS-END -->`. The pasted region MUST include all four HTML comments (two boundary sentinels `<!-- GRILL-DECISIONS-BEGIN -->` and `<!-- GRILL-DECISIONS-END -->`, plus two metadata comments `<!-- design-hash: ... -->` and `<!-- grill-status: ... -->`) — without them, future grill-me invocations cannot find the block. Find the block in the conversation by exact-string match on `<!-- GRILL-DECISIONS-BEGIN -->` ... `<!-- GRILL-DECISIONS-END -->` — do not synthesize or summarize. **Leave the `design-hash` line as `sha256:PENDING`** — DO NOT compute the hash here. Hash finalization happens at Checklist Step 8b (after user review) so post-paste edits don't leave the stored hash stale. If no block exists in the conversation, omit the Key Decisions section entirely.
- Use elements-of-style:writing-clearly-and-concisely skill if available
- Commit the design document to git — if a Key Decisions block is present, do NOT commit here; hash finalization and commit happen at Checklist Step 8b. If no Key Decisions block exists, `git add` + `git commit` now.

**Spec Self-Review:**
After writing the spec document, look at it with fresh eyes:

1. **Placeholder scan:** Any "TBD", "TODO", incomplete sections, or vague requirements? Fix them.
2. **Internal consistency:** Do any sections contradict each other? Does the architecture match the feature descriptions?
3. **Scope check:** Is this focused enough for a single implementation plan, or does it need decomposition?
4. **Ambiguity check:** Could any requirement be interpreted two different ways? If so, pick one and make it explicit.

Fix any issues inline. No need to re-review — just fix and move on.

**User Review Gate:**
After the spec review loop passes, ask the user to review the written spec before proceeding:

> "Spec written and committed to `<path>`. Please review it and let me know if you want to make any changes before we start writing out the implementation plan."

Wait for the user's response. If they request changes, make them and re-run the spec review loop. Only proceed once the user approves.

**Implementation:**

- Invoke the writing-plans skill to create a detailed implementation plan
- Do NOT invoke any other skill. writing-plans is the next step.

## Key Principles

- **One question at a time** - Don't overwhelm with multiple questions
- **Multiple choice preferred** - Easier to answer than open-ended when possible
- **YAGNI ruthlessly** - Remove unnecessary features from all designs
- **Explore alternatives** - Always propose 2-3 approaches before settling
- **Incremental validation** - Present design, get approval before moving on
- **Be flexible** - Go back and clarify when something doesn't make sense

## Visual Companion

A browser-based companion for showing mockups, diagrams, and visual options during brainstorming. Available as a tool — not a mode. Accepting the companion means it's available for questions that benefit from visual treatment; it does NOT mean every question goes through the browser.

**Offering the companion (just-in-time):** Do NOT offer upfront. The first time a clarifying question would genuinely be clearer shown than described (a mockup, layout, or diagram would land better than prose), offer it then — once, for consent:
> "Some of what we're working on might be easier to explain if I can show it to you in a web browser. I can put together mockups, diagrams, comparisons, and other visuals as we go. This feature is still new and can be token-intensive. Want to try it? (Requires opening a local URL)"

**This offer MUST be its own message.** Do not combine it with clarifying questions, context summaries, or any other content. The message should contain ONLY the offer above and nothing else. Wait for the user's response before continuing. If they decline, proceed with text-only brainstorming.

**Per-question decision:** Even after the user accepts, decide FOR EACH QUESTION whether to use the browser or the terminal. The test: **would the user understand this better by seeing it than reading it?**

- **Use the browser** for content that IS visual — mockups, wireframes, layout comparisons, architecture diagrams, side-by-side visual designs
- **Use the terminal** for content that is text — requirements questions, conceptual choices, tradeoff lists, A/B/C/D text options, scope decisions

A question about a UI topic is not automatically a visual question. "What does personality mean in this context?" is a conceptual question — use the terminal. "Which wizard layout works better?" is a visual question — use the browser.

If they agree to the companion, read the detailed guide before proceeding:
`skills/brainstorming/visual-companion.md`
