# blueprint-review: one emphasis per reviewer slot

Status: proposed, revised after blueprint-review round 1. The operator approved the direction in
conversation on 2026-12-01: keep the shared comprehensive prompt and give each reviewer slot its
own emphasis. A second change, brainstorming dispatching all three CLIs with distinct roles, is a
separate PR and out of scope.

## Context

blueprint-review sends the same prompt
(`skills/blueprint-review/prompts/comprehensive_review_prompt.txt`, built into `FULL_PROMPT` in
`skills/blueprint-review/scripts/run-design-review-loop.sh`) to all three reviewer slots. Each
slot gets it through `_bp_canary_prompt`, which adds the #840 head/tail canaries and, for an agy
CLI, the checkout line as line 2.

Measured over the last-iteration artifacts in the main checkout's gitignored `docs/reviews/`
(only the last iteration of each review survives; only slots with an independent PASS/FAIL
verdict counted). "Top categories" comes from each reviewer file's `issues[].category`;
"confirms / contradicts" comes from the arbiter's `validation_type` in `claude.json`:

| Slot (default CLI) | Valid reviews | Issues | Top categories | Arbiter confirms / contradicts |
|---|---|---|---|---|
| 1 (agy) | 23 | 87 | maintainability, implementation, clarity | 28 / 16 |
| 2 (codex) | 27 | 141 | completeness, technical-accuracy, maintainability | 93 / 3 |
| 3 (grok) | 21 | 149 | completeness, clarity, implementation | 73 / 11 |

With one prompt the three reviewers report much the same categories, and slot 1 contributes least.

## Decision

1. Keep `comprehensive_review_prompt.txt` unchanged and shared. Every slot still reviews
   everything, so the arbiter keeps independent agreement across models and losing one slot
   still leaves the whole document reviewed.
2. Add one emphasis file per slot: `skills/blueprint-review/prompts/slot_emphasis_1.txt`,
   `_2.txt` and `_3.txt`. The emphasis is tied to the **slot**, not the CLI, because routes are
   configurable (`blueprint-review.reviewer_N`) and a CLI can move between slots.
   - **Slot 1, simplification and alternatives:** a simpler design that meets the same goals,
     speculative parts, rebuilding something that already exists, approaches never considered.
     Filing rule: an alternative that does not make the design fail a goal it states is always
     severity low. A medium-or-higher alternative must name the stated goal it rescues and give a
     concrete fix in this design. The file names none of the loop's scope-deferral phrases.
   - **Slot 2, adversarial failure paths:** how each part fails, where a check fails open, trust
     boundaries, with file:line from the repository for claims about current behavior.
   - **Slot 3, factual claims:** as an internal step, inventory the design's load-bearing claims
     about external tools, APIs, versions and this repository, and check each against a primary
     source, verdict-changing claims first, at most five external lookups, always leaving enough turns
     to emit the JSON verdict. Only problems go into `issues[]`: a claim contradicted by a cited
     source is a normal finding. A claim left unchecked, for any reason, is skipped unless the
     design's reliance on it has a stated concrete consequence. **Query limit:** an external lookup may
     contain only public product names, version numbers and published API identifiers. Repository
     paths, internal names and text quoted from the design are checked locally only, never put in
     a search query.
     (Grok's open web tools and macOS egress are an existing, warned residual,
     `run-design-review-loop.sh` grok warning; the query limit narrows what this emphasis asks it
     to send, it is not a containment boundary.)
   Each file says the emphasis is not a restriction, and findings use the existing JSON schema
   and categories. No schema, coverage, or verdict change. No emphasis file contains the literal
   line `Document to review:` (`grok_hindsight_prefetch` keys on its first occurrence).
3. **Load once, in the parent shell, before anything is dispatched.** At the start of a full
   (non-`--claude-only`) iteration, before the stale-artifact cleanup and the optional
   UltraOracle dispatch, the loop reads all three files, `"$SCRIPT_DIR/../prompts/slot_emphasis_${n}.txt"`
   (the same base the rubric is read from), into `SLOT_EMPHASIS_1..3`, regardless of which slots
   will dispatch. Each read is checked explicitly: `-f` and `-r` first so the log names the
   reason, then `v=$(<"$f") || fail`, then a non-whitespace test
   `[[ "$v" == *[![:space:]]* ]]`. Bash 3.2 does not carry `set -e` into a command
   substitution, so no step relies on it. Any failure logs the file and reason through
   `log_error` (the parent shell's stdout is the run log) and exits 1. Nothing has been cleaned or
   dispatched at that point: the previous round's artifacts stay on disk, the iteration counter
   (incremented only at the end of a round) is unchanged, the `EXIT` trap releases `.loop.pid`,
   no PASS is written and the design-review tokens stay armed. Fixing the file and re-running the
   loop runs the same iteration again. This fails closed whatever
   `BLUEPRINT_COVERAGE_PROVENANCE` says.
4. `_bp_canary_prompt` takes the emphasis **text** as a required fourth argument
   (`${4:?...}`, so an omitted argument fails with a message on stderr) and emits: head canary,
   the agy checkout line plus its blank line (agy only), the emphasis, a fixed blank line,
   `FULL_PROMPT`, tail canary. The head canary stays line 1 and the checkout line stays line 2,
   so the #840 receipt and the `_agy_stream_review` line-1/line-2 contract hold. The receipt
   already measures the exact prompt handed over, emphasis included. The three call sites pass
   `"$SLOT_EMPHASIS_1"`, `"$SLOT_EMPHASIS_2"` and `"$SLOT_EMPHASIS_3"`.
5. A collapsed slot contributes no emphasis: in DUPLICATE_MODE slot 2 does not run and slot 1's
   verdict is copied onto it, and a REVIEWER_3_DUPLICATE skip drops slot 3. The comment that justifies skipping duplicates as avoiding a
   "near-identical CLI+prompt" is updated to say so.

## Tests

New `tests/test-blueprint-slot-emphasis.sh`:
- the three shipped files exist, contain non-whitespace, differ from each other, and none
  contains the line `Document to review:`;
- the real `_bp_canary_prompt` (extracted from the loop, not stubbed), given the real
  `comprehensive_review_prompt.txt` plus a design sentinel as `FULL_PROMPT`, produces exactly the
  expected frame for each slot: head canary, the agy checkout line plus blank line (agy CLI only),
  that slot's emphasis, one blank line, `FULL_PROMPT` including the sentinel, tail canary. Whole
  output compared, so a dropped or misordered `FULL_PROMPT` fails;
- an omitted or empty fourth argument fails (checked in a subshell, since `${4:?}` exits the
  shell);
- each call site passes `"$REVIEWER_N_CLI"` as argument 3 and `"$SLOT_EMPHASIS_N"` as argument 4;
- the loader, run against a temporary copy of the plugin (never the checkout's own files), with a
  missing (slot 1), empty (slot 2) and whitespace-only (slot 3) emphasis file: exits 1, logs a
  line naming the file and the reason, invokes no reviewer CLI, and leaves a prior round's
  artifacts and the iteration counter unchanged. A positive control on the same copy with valid
  files reaches the reviewer stubs;
- in the loop source, the loader runs before the stale-artifact cleanup and before the optional
  UltraOracle dispatch;
- none of the three emphasis files contains the line `Document to review:` or any of the loop's
  scope-deferral phrases (`SCOPE_EXPANSION_PATTERN`).

Existing tests that must stay green: `tests/test-blueprint-receipt-e2e.sh` (head/tail canaries
and byte count), `tests/test-agy-stream-transport.sh` (line-1/line-2 contract),
`tests/test-blueprint-nonzero-salvage.sh` (stubs `_bp_canary_prompt`; it re-enables `set -u`
through `validation.sh`, so this change must preset `SLOT_EMPHASIS_1` next to
`FULL_PROMPT="design spec"` in `run_block`, or the block's prompt goes silently empty) and
`tests/test-reviewer-timeout.sh` (presets the per-lens prompt variables).

## Docs

`skills/blueprint-review/SKILL.md`: the Quick Reference Focus column and the Configuration role
table both name each slot's emphasis, plus a version-history entry.

## Alternatives

- **Fully separate role prompts per slot.** Rejected: losing a slot would leave a whole lens
  unreviewed, and the arbiter would lose cross-model agreement on the same issue.
- **Emphasis tied to the CLI.** Rejected: a route override would move the emphasis with the
  binary, so the same slot would review differently depending on configuration.
- **Load each file inside `_bp_canary_prompt`.** Rejected after round 1: it runs inside a command
  substitution, where its error log is swallowed and `set -e` is not active on bash 3.2.
- **Emphasis after the document.** Rejected: instructions after untrusted document text are
  easier for that text to imitate.

## Consequences

Prompts grow by about 150 words per slot. Reviewers may report somewhat fewer issues outside
their emphasis. A missing or blank emphasis file now stops the whole round before dispatch rather
than degrading one slot. Slot 3's lookups spend turns on the grok route (`--max-turns 150`); the
lookup cap exists so the verdict is not lost to `max_turns_exceeded`.

## Revisit trigger

After about ten reviews, re-run the Context measurement with the same instrument, recording which
CLI ran in each slot, plus two numbers per slot: the contradiction rate,
contradicts / (confirms + contradicts) from `validation_type`, and slot 3's completion rate
(`max_turns_exceeded` count). If the category spread per slot has not moved, a contradiction rate
rises, or slot 3 completes less often, revisit the emphasis texts. This measurement cannot show
whether the slots find *different* defects; it only shows whether their focus moved.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
