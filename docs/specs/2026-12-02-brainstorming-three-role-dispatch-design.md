# Brainstorming: three-role dispatch on every run

## Context

Brainstorming proposes approaches from Claude alone. Council and blueprint-review already reach agy, codex and grok, but brainstorming runs before either and never does. The operator asked that every brainstorming run consult all three, each in a role suited to it, because a brainstorming run means Claude thinks the work needs a plan.

## Decision

Add **Step 2.6** to `skills/brainstorming/SKILL.md`. It runs after the user confirms the Step 2.5 restatement and before Step 4 (classify, then propose), on every brainstorming run, with no opt-in.

| Role key | Default CLI | Asks for (cap) |
|---|---|---|
| `brainstorming.prior_art` | grok | External prior art: libraries, tools and published approaches, each with a link, its fit and its cost (at most 5) |
| `brainstorming.in_repo` | codex | Existing helpers, scripts, patterns and ADRs/specs in this repository that solve part of the problem, cited as file:line (at most 10), plus the smallest change that meets the goal by reusing them (at most 200 words) |
| `brainstorming.divergent` | agy | Approaches that differ substantially from the ones Claude already has in mind, including ones that reframe or avoid the problem (at most 3, at most 120 words each) |

**Briefs.**
- **Baseline first.** Before writing any prompt file, Claude states its own candidate approaches in the conversation. Claude does not change that list after reading the answers. It is the list `divergent` must differ from, and in Step 4 an option counts as coming from Step 2.6 only if it is not on it. This is the same anchoring guard as council Step 3, which forms its own position before dispatch.
- `in_repo` and `divergent` carry the confirmed goal and problem from Step 2.5, the constraints, the relevant paths, and that baseline list.
- `prior_art` carries the same goal, problem and constraints, restated in public terms with no repository paths or private names.
- All three templates contain this sentence verbatim, adapted from the query limit in blueprint-review slot 3. It limits only external searches and fetches. General technical terms are allowed, so prior_art can search the topic itself. in_repo can still read the repository, and the rule still holds if an operator routes any role to grok: "Query limit: an external search or fetch may contain only public product names, version numbers, published API identifiers and general technical terms. Check repository paths, internal names and other text quoted from this brief locally only; never put them in a search query."
- No brief contains secrets, credentials or `.env` contents.
- SKILL.md holds each template as a `text` fence under a `#### Template: <role>` heading, and the test extracts them by those headings.

**What this does not bound.** The brief limits what Claude *hands* each CLI, not what the CLI can *read*. grok runs under `--sandbox busdriver-review`, which confines its reads to its working directory but leaves egress and its web tools open. For prior_art that directory is empty (see below), so grok sees only the brief. If an operator routes in_repo or divergent to grok, it runs in the repository and can read it. `dispatch.sh` writes a warning saying so to stderr, unless `BUSDRIVER_GROK_QUIET_SANDBOX_WARN=1`, and the fence shows it under the role's header. Anything readable in the repository can therefore leave through grok. grok also receives prompt-matched Hindsight pages through `dispatch.sh`'s prefetch, so the fence sets `HINDSIGHT_DISABLED=1` for the prior_art dispatch only. prior_art needs no project memory, and the other roles keep the caller's setting. The operator's optional grok memory hook (`skills/dispatch-cli/grok-hooks/`) can still add the claude-mem timeline. That residual is accepted. This is the same residual council's Researcher and blueprint-review slot 3 already carry; it is not new. Running prior_art on every brainstorming run makes it a default exposure here.

**Two fences**, the council Step 4b shape, with brainstorming Step 5.6's zero-comment rule. The first Bash call is the prepare fence. It prints `suffix=` first and `dir=` second:

```bash
_d="$(mkdir -p "$HOME/.claude" && mktemp -d "$HOME/.claude/brainstorm.XXXXXX")" || exit 1
_s="${_d##*/brainstorm.}"
[[ "$_s" =~ ^[A-Za-z0-9]{6}$ ]] || { echo "brainstorming: refusing a malformed suffix" >&2; exit 1; }
printf 'suffix=%s\n' "$_s"
printf 'dir=%s\n' "$_d"
```

Next, Claude writes `prior_art.txt`, `in_repo.txt` and `divergent.txt` into `dir=` with the Write tool, using the absolute path, since Write expands neither `~` nor `$HOME`. Claude takes the first `suffix=` line and stops if there is none. These writes land outside the repository, and the pre-implementation gate checks the repository the file lands in, as it does for council's prompt files. So a review pending in this repository does not block them. If `~/.claude` is itself a checkout with a pending review, the writes are refused and Step 2.6 is reported as `not run`. If any prompt Write is refused or skipped, Claude still runs the dispatch fence. Its EXIT trap is armed before the prompt-file check, so the fence stops before dispatching anything and removes every file it names, including the briefs that were written. Then a second Bash call runs the dispatch fence with `timeout` 480000 ms. Only the suffix is substituted into `SUFFIX`:

```bash
D="$HOME/.claude/brainstorm.SUFFIX"
[ -d "$D" ] || { echo "brainstorming: prompt dir $D missing — run the prepare fence and Write the prompts first" >&2; exit 1; }
E=
trap 'rm -f "$D/prior_art.txt" "$D/prior_art.out" "$D/prior_art.err" "$D/prior_art.rc" "$D/prior_art.cli" "$D/in_repo.txt" "$D/in_repo.out" "$D/in_repo.err" "$D/in_repo.rc" "$D/in_repo.cli" "$D/divergent.txt" "$D/divergent.out" "$D/divergent.err" "$D/divergent.rc" "$D/divergent.cli"; rmdir "$E" "$D" 2>/dev/null || true' EXIT
trap 'trap - EXIT; echo "brainstorming: interrupted — dispatches may still be running; their logs are kept in $D (empty working dir: $E)" >&2; exit 130' INT
trap 'trap - EXIT; echo "brainstorming: interrupted — dispatches may still be running; their logs are kept in $D (empty working dir: $E)" >&2; exit 143' TERM
E="$(mktemp -d "${TMPDIR:-/tmp}/brainstorm-cwd.XXXXXX")" || { echo "brainstorming: cannot create an empty working directory under ${TMPDIR:-/tmp}" >&2; exit 1; }
: "${CLAUDE_PLUGIN_ROOT=}"
R="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT}}"
C="$HOME/.claude/plugins/cache/busdriver/busdriver"
[ -n "$R" ] || R="$C/$(ls "$C/" 2>/dev/null | awk -F. '/^[0-9]+[.][0-9]+[.][0-9]+$/ { if (!n || $1>a || ($1==a && ($2>b || ($2==b && $3>c)))) { a=$1; b=$2; c=$3; n=1; v=$0 } } END { if (n) print v }')" || :
[ "${R#/}" != "$R" ] || { echo "brainstorming: plugin root must be an absolute path: $R" >&2; exit 1; }
DISPATCH="${R%/}/skills/dispatch-cli/scripts/dispatch.sh"
[ -f "$DISPATCH" ] || { echo "brainstorming: dispatcher not found: $DISPATCH — set BUSDRIVER_PLUGIN_ROOT" >&2; exit 1; }
for r in prior_art in_repo divergent; do [ -s "$D/$r.txt" ] || { echo "brainstorming: prompt file missing or empty: $D/$r.txt — Write it first" >&2; exit 1; }; done
source "${R%/}/scripts/lib/resolve-cli.sh"
for r in prior_art in_repo divergent; do
  c="$(resolve_role_cli "brainstorming.$r")" || c=none
  printf '%s\n' "$c" > "$D/$r.cli"
  if [[ "$c" == "none" || "$c" == "builtin" || "$c" =~ ^(missing|unsupported): ]]; then
    echo skip > "$D/$r.rc"
  else
    h="${HINDSIGHT_DISABLED:-}"
    w=.
    [ "$r" != prior_art ] || h=1
    [ "$r" != prior_art ] || [ "$c" != grok ] || w="$E"
    if ( cd "$w" && HINDSIGHT_DISABLED="$h" "$DISPATCH" --cli "$c" --timeout 300 > "$D/$r.out" ); then echo 0 > "$D/$r.rc"; else echo "$?" > "$D/$r.rc"; fi 2> "$D/$r.err" < "$D/$r.txt" > /dev/null &
  fi
done
wait || :
for r in prior_art in_repo divergent; do
  c="$(cat "$D/$r.cli")"
  x="$(cat "$D/$r.rc" 2>/dev/null)" || :
  [ -n "$x" ] || x=killed
  if [ "$x" = skip ]; then printf '=== %s (%s) ===\n(not dispatched: %s)\n' "$r" "$c" "$c"; continue; fi
  printf '=== %s (%s, exit=%s) ===\n' "$r" "$c" "$x"
  [ -s "$D/$r.out" ] || echo "(no output)"
  cat "$D/$r.err" 2>/dev/null || :
done
```

Properties the fence is built to have:
- **Per-role status, not inline answers.** Each role has its own `.out`, `.err` and `.rc` files.
  - The CLI's own output goes to `dispatch.sh`'s saved file. `.err` holds only `dispatch.sh`'s short stderr: the `Dispatching to …` line, any warning (including grok's containment and egress warning), any error, and the `… | saved: <path>` line.
  - Under each header the fence prints the exit code, `(no output)` when `.out` is empty, and all of `.err`. It is normally a few lines. It grows only when `dispatch.sh` could not append agy's working-tree warning (#854) to the saved answer, and then it is the only full copy of that warning.
  - Claude then reads each saved file in full with the Read tool.
  - The answer follows any agy MCP start-up logs and codex's echo of the prompt, as council Step 5 notes.
  - Claude relays to the user, verbatim and whatever the role's exit code, every warning printed under a header and every `WARNING:` block `dispatch.sh` added to a saved answer. A block runs from the `WARNING:` line through its path list and closing sentence, as in agy's working-tree warning (#854).
  - If any agy working-tree warning (#854) appears, even on exit 0, Claude stops and has the user inspect the listed paths before Claude runs any git command itself, including the Step 8b commit. The same stop applies, until the user confirms the inspection, whenever any role is `interrupted` or `killed`, or an agy-routed role's `.err` has no `saved:` line. In those cases a warning could not have been captured.
  - Answers are never printed inline, because three noisy answers could overflow one tool result and hide the later roles.
- **The trap names every file literally.** In a real run, Claude Code's built-in removal check refused an `rm` whose target is built from two variables (`"$D/$r.txt"`). So the EXIT trap lists all fifteen files by name, the way council's trap does, and the real run then completed: three headers, three `saved:` files, and both directories removed. A static test pins the literal form. The interrupt gaps that only `dispatch.sh` can close are tracked in #1222.
- **Background jobs hold no caller stream.** The `if … fi` compound itself takes the `2>`, `<` and `> /dev/null` redirects, in that order so a failed `<` is still captured in `.err`, so a dispatch job keeps none of the caller's descriptors open. A caller capturing the fence's output therefore returns when the fence exits, not when a stray job does.
- **One failing voice never hides the others.** The `if … then echo 0; else echo "$?"; fi` wrapper records the exit code even under `errexit`, and `wait || :` always falls through to print every header.
- **prior_art on grok runs from an empty directory.** When prior_art resolves to grok, its dispatch runs with an empty `mktemp -d` directory under `${TMPDIR:-/tmp}` as its working directory, not under `$HOME`. grok's preflight walks up to the nearest `.git`, so a directory under a `$HOME` that is itself a checkout would fail. grok's sandbox confines its reads to the working directory. A live check from such a directory confirmed this: grok reported both the repository README and `~/.claude/busdriver.json` as blocked. The switch is keyed on role and CLI together. codex and agy are not confined to their working directory, so an empty one protects nothing for them, and codex refuses to run outside a git repository. Every other dispatch keeps the caller's working directory. The plugin root must be absolute, because the dispatch path has to survive the `cd`.
- **Cleanup runs on a normal exit; an interrupt keeps the logs.** The EXIT trap removes the fence's files and the empty directory on every normal exit, including the pre-launch errors. INT and TERM first remove the EXIT trap, then print `interrupted — … logs are kept in <dir>` and exit 130/143. The dispatch jobs are not killed, and while they keep running, deleting their `.err` files would lose the `saved:` line and any late warning. `killed` means a dispatched job left no exit code.
- **Same resolver as Step 5.6.** The plugin-root lines match Step 5.6 byte for byte.
- **Prompt files are checked before anything launches.** A missing or empty prompt file stops the fence with a `brainstorming:` error before any role is dispatched.
- **What the fence does not claim (same as council Step 4b).** The fence `source`s and executes code from the plugin root it resolves, and `BUSDRIVER_PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, `HOME` and `PATH` can all be set by a committed `.claude/settings.json` `env` block. A per-fence containment check cannot close that: litmus review showed that a checkout-root guard is defeated in turn by `GIT_DIR`/`GIT_WORK_TREE`, `CDPATH` and symlinks. A settings file trusted enough to set the environment can also register hooks, which run arbitrary commands directly, so this is a whole-plugin precondition, not something Step 2.6 adds. It is tracked in #1221, which covers council Step 4b, brainstorming Step 5.6 and Step 2.6 together.
- **Gate exemption.** The dispatcher is named through the literal `skills/dispatch-cli/scripts/` path. That literal is load-bearing: the `ls | awk` stage makes the fence classify as file-modifying, and the pre-implementation gate exempts it only because of the literal (`hooks/gate-scripts/lib/delib_gate.py` `_DISPATCHER`). Without it, Step 2.6 would be refused whenever any design review is pending.
- **No variable named `status`**, which is read-only in zsh, and no arrays.

**The 480000 ms timeout** leaves room over the 300s dispatch budget. If the harness caps the timeout lower and **backgrounds** the call, Claude waits for that task to finish using the harness's own output-wait. It reads `===` headers only from the finished output, because a backgrounded call is still running, not failed. This is Step 5.6's contract. A call that has finished or been killed with no `===` header is reported as `not run` or `interrupted` (see the table), after which Claude continues. It never retries with inline heredocs.

**Not a gate.** A role that is `not dispatched`, returns a non-zero exit, gets `killed` or prints `(no output)` never blocks brainstorming.

**Filtering is keyed on the role, not the CLI.** Claude treats every result as a lead:
- `in_repo`: Claude reads each file:line it keeps.
- `prior_art`: claims are unverified until checked in this turn against pasted evidence (fetched page text, or local grep/Read/run output), as council guardrail 7 requires. An option whose load-bearing prior_art claim is unchecked is marked `[unverified]` and cannot be the recommendation, or it is dropped. The same rule applies to any external factual claim from any role that an option depends on.
- `divergent`: Claude drops options that fail a stated constraint.

Each option Claude keeps is tagged `<role> (<cli>)`, e.g. `in_repo (codex)`. This still holds when routing sends several roles to one CLI.

**Reporting on every exit from Step 4.** Before options, a recommendation, or "all decided internally", Claude prints one line giving each role's outcome, e.g. `Step 2.6: prior_art (grok) used · in_repo (codex) failed (exit=124) · divergent (agy) dropped`. The `(<cli>)` is the CLI named in that role's `===` header, not the default. For `not run` and `interrupted` there is no header, so the line omits `(<cli>)` for those roles. Outcomes come from a closed vocabulary. The first row that matches a role wins:

| Outcome | Meaning |
|---|---|
| `not run` | The prepare fence failed, a prompt `Write` was refused, or the dispatch fence printed one of its own `brainstorming:` pre-launch errors, meaning any `brainstorming:` line other than `interrupted`. Nothing was sent |
| `interrupted` | Any other call that finished or was killed with no `===` header for the role. Reported as `interrupted (briefs may have been sent; outcome unknown)`. Whether the dispatches survived is unknown. A signal to the fence alone leaves them running. A harness timeout signals the whole process group and usually kills them before `dispatch.sh` writes its `saved:` line. So answers may be missing or incomplete, agy may have written (its read-only guard is best-effort), and grok may have sent data out. For every `interrupted` role, Claude tells the user to do two things in order. First, wait at least 6 minutes after the interruption, which is longer than the 300s dispatch budget, and until `pgrep -f dispatch-cli/scripts/dispatch.sh` prints no PIDs. Do not run any git command or delete the kept directories during the wait. This narrows the window but cannot prove that every CLI has exited: the fence can neither wait for nor stop them (#1222). Name-based matching such as `pgrep agy` is not used, because it also matches unrelated processes. Then inspect the working tree, `.git` config and hooks included, before any git command, because a changed config or hook runs on the next git command (#854). If the fence printed `logs are kept in <dir>`, Claude also gives both paths: any `saved:` line in `<dir>/<role>.err` names an answer file, where agy's working-tree warning is appended. The user deletes both directories when done. With no such line (e.g. SIGKILL), Claude says a `~/.claude/brainstorm.*` directory holding the briefs may remain. Claude neither waits nor cleans up |
| `not dispatched (<resolution>)` | The header says `not dispatched` |
| `killed` | The header says `exit=killed`. Claude gives the same wait-then-inspect advice as for `interrupted` |
| `failed (exit=<n>)` | The header shows a non-zero exit. The real dispatcher exits 1 on an empty answer, so most empty answers land here |
| `no output` | The header shows exit 0 and `(no output)` |
| `unreadable` | Exit 0, but there is no `saved:` line or the saved file cannot be read |
| `used (unverified)` | Exit 0, and every item Claude kept is marked `[unverified]` |
| `used` | Exit 0. Claude read the saved answer and kept at least one item that is not `[unverified]` |
| `dropped` | Exit 0. Claude read the saved answer and kept nothing |

The Step 2.5 checklist wording changes from "before Step 4" to "before Step 2.6".

**Routing.** Precedence is unchanged:
1. `BUSDRIVER_REVIEW_CLI`, which sends all three roles to one CLI, as it does for council.
2. Project routes.
3. User routes.
4. A concrete `defaults.primary` or `defaults.fallback`. `defaults.primary: "auto"` falls through to step 5. `defaults.fallback: "auto"` auto-detects codex, then agy, then builtin, and never reaches step 5, as it already does for council.
5. The new legacy per-role defaults in `scripts/lib/resolve-cli.sh`.

Like the council roles, the new keys have no fallback CLI, so a missing default CLI resolves to `none`. The operator's configs have routes and no `defaults` block, so the new keys reach step 5. Running grok on every brainstorming run turns its egress on by default here. That is the operator's decision, and it is opted in the way `council.researcher` is: through an explicit per-role default.

## Alternatives

- **Reuse the council role keys.** Rejected: rerouting a council voice would silently move a brainstorming voice.
- **Dispatch only when Claude judges it useful.** Rejected by the operator: entering brainstorming already is that judgment.
- **Codex runs a pre-mortem on Claude's options.** Rejected: codex's advantage is reading the repository, and a pre-mortem duplicates Step 4 and blueprint-review.

## Consequences

- Every brainstorming run waits for the dispatch call and sends its briefs to three external CLIs.
- The trap removes this fence's files. `dispatch.sh` itself keeps each answer in `${TMPDIR:-/tmp}/dispatch-<cli>-<stamp>.txt`, as it does for council, and the prompt files exist between the Write turn and the dispatch call. Leaving secrets out of the briefs is the control.

## Files touched

- `skills/brainstorming/SKILL.md`: the checklist, a `Step 2.6: three-role dispatch` node in the dot graph between the restatement and Classify, a new Step 2.6 section with both fences and the three templates, and the Step 4 report line and tags.
- `scripts/lib/resolve-cli.sh`: three legacy-default cases.
- `README.md`:
  - the Optional CLIs table (grok is no longer only the council Researcher)
  - the routes JSON
  - the role table
  - the `none`-resolution paragraph
- `.claude/busdriver.json` and `docs/examples/busdriver.json`: the three explicit routes.
- `tests/test-brainstorming-three-roles.sh`: new.

## Tests

`tests/test-brainstorming-three-roles.sh` extracts both fences and the three templates from the live SKILL.md.

- **Static.**
  - Each fence classifies OK with the gate classifier, as written and with 20 padding comment lines.
  - Neither fence has a heredoc or a comment.
  - The dispatch fence is file-modifying and delib-exempt. The prepare fence is not file-modifying.
  - Mutation: the dispatch fence with its dispatcher path rewritten is not exempt.
  - All three templates contain the query sentence verbatim.
  - The design doc's dispatch fence equals the SKILL.md fence, so they cannot drift.
- **Run.**
  - Setup: a fake plugin root holds stub `resolve-cli.sh` and `dispatch.sh`, and HOME is a temporary directory. The dispatch fence runs under `bash -euo pipefail` and under zsh, each run wrapped in a timeout, so a leftover stub job fails the test rather than hanging it.
  - Cases:
    - all ok
    - one stub exits 124
    - one role resolves to `none`
    - one stub prints nothing
    - all three routed to one CLI
    - SIGTERM sent while the stubs sleep
  - Assertions:
    - every header prints with its role and either its exit code or `not dispatched`
    - each role's `saved:` line is printed and no answer text is printed inline
    - `(no output)` appears when expected
    - the directory is gone after exit
    - SIGTERM gives a non-zero exit, prints no headers, returns while the stubs still sleep, and keeps the directory with a `logs are kept in` message; the test kills the stubs and removes the directory
    - with prior_art on grok, its stub runs in an empty temporary directory and the other stubs run in the caller's directory; with prior_art on codex, it runs in the caller's directory
    - a relative plugin root is refused before anything launches
    - a missing prompt file stops the fence before any role launches
    - the prior_art stub sees `HINDSIGHT_DISABLED=1`; the other stubs see the caller's value
- **Resolver.**
  - Setup: the real `resolve-cli.sh` in a fresh `git init` directory, with an isolated HOME and `is_trusted_review_cli_available` overridden in-shell.
  - The defaults are grok, codex and agy.
  - Each key resolves to `none` when its CLI is unavailable.
  - `BUSDRIVER_REVIEW_CLI=codex` sends all three to codex.
  - A concrete `defaults.primary` wins over the legacy default.

<!-- design-review-coverage: FULL 3/3  -->



<!-- design-reviewed: PASS -->
