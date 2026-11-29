# pr-grind-clean marker: a trusted writer that re-derives what it asserts (#1167)

Status: proposed (2026-11-28), revision 6. Tracks CHR-40's last open item.

## Context

The pre-merge gate (`hooks/gate-scripts/pre-merge-gate.sh`) accepts `.claude/pr-grind-clean.local`
(`<PR> <40-hex head>`, read from the gate's own REPO_DIR, honoured for up to 7200 s) as proof that
pr-grind's Completion ran. The gate itself re-checks the marker's PR against the merge's PR, its SHA
against the live `headRefOid` (#505), and required CI. It does not re-check the reviewer ack ledger,
which only Completion re-queries (`scripts/completion-ack-requery.sh`).

Nothing stops a session from writing the marker itself. It is not in `MARKER_FILES` in
`hooks/gate-scripts/lib/marker_check.py` (the only guarded-name list; the pre-implementation gate calls
it). Measured on 6.1.27: a Write of `pr-grind-clean.local` passes, the same Write of
`litmus-passed.local` blocks. A forged marker cannot merge red CI or another head; it can merge a green
head whose reviewers have not acked it.

Completion types every marker operation in Bash today (`skills/pr-grind/references/completion.md`):
`printf … >` (lines 198, 551), `cp` (556), `rm -f` (98 Shipping block, 499 failed merge), `read <` (509) and
the post-merge drain `design-clear.sh --skip pr-grind-clean.local --yes` (511). Listing the name alone
blocks the writes and removals.

## What the writer re-derives, and what it does not

| Completion item (completion.md:8-15) | Who checks it after this change |
|---|---|
| 2 required CI green | the pre-merge gate (unchanged) |
| 3 / 7 reviewer acks at HEAD, Kody and Codex | the writer, by running `completion-ack-requery.sh`, which builds its fresh verdict for `kody-ai` and `chatgpt-codex-connector` (lines 171, 480) under the installed ledger's current rules: Kody acks HEAD (Tier K, including its content-identical-predecessor rule) or is `skipped-unlicensed` and then waived; Codex acks HEAD or is `none` (non-gating), a fresh 👍 outranking outdated Codex threads, and a revalidated ADR 0012 downgrade can release a stale entry |
| 4 Kody and Codex review threads | the writer, through that same re-query: an unresolved Kody thread (outdated or not, ADR 0058) and an unresolved non-outdated Codex thread read `stale` unless a rule above outranks it |
| acks and threads of any other bot | worker judgment, unchanged (the re-query does not re-derive them) |
| ADR 0064 waiver, when Kody's run was skipped-unlicensed | the writer, by re-running `kody-waiver.py` |
| head = the commit the acks were classified against | the writer (live `headRefOid` == REVIEWED_HEAD == requery's `HEAD_FULL_SHA`), and the gate again at merge |
| 4 human threads and comments, 5 "no new comments after the last push", 6 advisory checks | worker judgment, unchanged. Not mechanical: the worker legitimately leaves a human thread open after answering it, or a pre-existing finding unresolved (agents/pr-grinder.md triage table), so no code predicate matches "actionable" |
| Shipping routing said `merge` (ADR 0054/0055) | not re-checked. It is a routing decision, not a review the marker attests; see Residuals |

So the marker certifies "the ack ledger and the waiver say clean at this head", not "everything is clean".

## Decision

1. **New script `scripts/pr-grind-clean-marker.sh`, the only writer.**
   `pr-grind-clean-marker.sh <PR> <OWNER> <REPO> <WORKTREE_DIR> <REVIEWED_HEAD> <DOWNGRADED_BOTS>`
   — six fixed positionals, `DOWNGRADED_BOTS` required and possibly empty (`""`); no flags. PR must
   match `[1-9][0-9]*`, OWNER/REPO `[A-Za-z0-9._-]+` (not `.`/`..`), WORKTREE_DIR absolute,
   REVIEWED_HEAD 40 hex (lowercased before use), DOWNGRADED_BOTS empty or matching the Bash ERE
   `re='^[][A-Za-z0-9_.,-]+$'` (a bracket expression that starts with `]`, so `kody-ai[bot]`,
   `chatgpt-codex-connector` and `a,b` pass and whitespace fails; tests cover all four).
   **Plugin root:** `ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || exit 2`, before any `cd`, as
   completion-ack-requery.sh:40 does; every sibling is called as `$ROOT/scripts/…` and the gate lib as
   `$ROOT/hooks/gate-scripts/lib`, never through PATH or an inherited `CLAUDE_PLUGIN_ROOT`.
   Exit 2 on bad arguments.
   **Environment.** The writer is launched as `/bin/bash -p` (so `BASH_ENV`, `SHELLOPTS` and imported
   functions are ignored in it, as hooks/gate-scripts/lib/contained-launch.sh documents). It unsets
   `GH_REPO`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, `GIT_INDEX_FILE` and `GIT_OBJECT_DIRECTORY` for
   itself AND every child, so the drain, gh and the re-query all see the repository the binding checked
   (a test points an inherited `GIT_DIR`/`GIT_WORK_TREE` at a second checkout holding a marker and
   asserts that marker survives). Helper bash children (design-clear, the re-query) run as
   `env -u BASH_ENV -u ENV -u SHELLOPTS -u BASHOPTS -u <each BASH_FUNC_*> bash …` — PATH bash, as Completion
   runs them, because macOS `/bin/bash` 3.2 cannot parse completion-ack-requery.sh; a test proves a
   caller's `BASH_ENV` is not sourced. The re-query also gets `BUSDRIVER_STATE_DIR=.claude`, the dir
   the marker goes to, so a caller's override cannot point its ADR 0012 audit-log read elsewhere. The repository binding (step 1) runs
   `gh repo view --json url -q .url` with no repository operand, from each checkout's
   cwd (as completion-ack-requery.sh:47 and approver-gap-admin.sh:57,68 do), and only step 5's `gh pr view`
   takes `-R <OWNER>/<REPO>`. Everything else in the caller's environment (`HOME`, `PATH`, git config,
   `PR_GRIND_CODEX_RETRIGGER`) reaches the children unchanged; a caller who poisons those can make them
   classify fake state, the same trust Completion already places in its environment (Residuals). `GH_HOST` is pinned to
   `github.com`. The exported-function list is built first (`env | LC_ALL=C sed` under `pipefail`) and a
   failure to list refuses `repo`, so no function is left in place silently.
   The destination is the caller cwd's toplevel (Completion runs the writer at the root the operator
   merges from). Steps, in order; any failure stops with no marker written:
   1. **Bind both checkouts to OWNER/REPO**, as `approver-gap-admin.sh:57-71` does: `<dest>` must be a git
      work tree (else `repo`), and `gh repo view --json url` from `<dest>` and from WORKTREE_DIR
      must each equal `https://github.com/OWNER/REPO`, case-folded (the URL names the host, so a same-named
      mirror elsewhere refuses). Both must also belong to one clone: each common dir is
      resolved with `git -C <dir> rev-parse --path-format=absolute --git-common-dir`, must start with `/`,
      and the two are compared after `cd -P … && pwd -P` (a linked worktree of the same clone passes; a
      separate clone does not). Both must answer `git -C <dir> rev-parse --is-inside-work-tree` with `true`; a missing
      WORKTREE_DIR or a non-work-tree `<dest>` is a `repo` refusal.
   1b. **Tracked marker:** `gate_skip_file_repo_controlled "<dest>" .claude/pr-grind-clean.local`
      (resolve-repo-dir.sh:286-318, the skip file's own #325 helper) must exit 1, the only status that proves
      the marker untracked (0, a missing function's 127 or any error counts as tracked); otherwise refuse `repo` before anything is drained, so tracked contents are
      never deleted. A test stages a marker, edits it, and asserts exit 1 `repo`, unchanged contents and
      no drain.
   2. **Drain.** A state dir that exists but cannot be searched refuses `drain` (absence cannot be read
      through it). The PR field is parsed as the gate parses it: the first 4097 bytes, every CR removed, then
      field 1 of line 1; a marker that cannot be read refuses `drain`, since it may be another PR's. A marker
      naming another PR (its own `--no-merge` run) is left until step 5b, so a refusal before 5b never
      revokes a different PR's authorization; once 5b has drained it, a failure to publish this PR's marker
      leaves neither, which fails closed (that PR's Completion re-runs its writer). If `<dest>/.claude/pr-grind-clean.local` names this PR and is a regular file, remove it through
      `design-clear.sh --skip pr-grind-clean.local --yes` run in `<dest>` (the audited drain; the name is
      already in its DRAINABLE list), then assert it is gone. If it exists as anything else (a symlink,
      a directory), design-clear refuses to unlink it by design (design-clear.sh:187-191, 257-259), and
      the writer refuses `drain` without touching it. Such an entry authorizes nothing, because the gate
      change in Decision 2 makes the gate refuse a non-regular marker.
   2b. **Downgrade consent:** when DOWNGRADED_BOTS is non-empty, run `scripts/advisory-downgrade-optin.sh`
      from WORKTREE_DIR (the clean env, `BUSDRIVER_STATE_DIR=.claude`) and require its stdout to be exactly
      `1`; anything else refuses `acks` with `downgraded bots given but ADR 0012 is not opted in here`. The
      release events the revalidator matches can be produced by `advisory-stale-downgrade.sh` from
      caller-asserted env alone, so without this a session could release Codex in a repo whose operator
      never placed the per-repo opt-in. The resolver is the same fail-closed one SKILL.md's downgrade step
      uses; it derives the repo from CWD, so it reads WORKTREE_DIR's main root, the clone step 1 bound.
      The writer runs it under `/bin/bash -p` with `BUSDRIVER_STATE_DIR=.claude`, and first refuses
      `acks` by name when the caller's `BUSDRIVER_STATE_DIR` is something else: the opt-in, the release log
      the re-query reads and the marker are all under `.claude` here, and a release recorded elsewhere
      would otherwise be half-read. This change also hardens the resolver itself, since it becomes
      consent here: it asks the shared `gate_skip_file_repo_controlled` (which folds case, where its own
      copy did not, so a committed `.Claude/PR-Grind-Advisory-Downgrade.local` counted on APFS), runs on
      `/usr/bin:/bin` (the bulk enroller's allowlist), refuses to run through a symlink, and SKILL.md
      calls it under `/bin/bash -p` so no exported function can stand in for git or python3.
   3. **Ack ledger:** run `completion-ack-requery.sh <PR> <OWNER> <REPO> <WORKTREE_DIR> <DOWNGRADED_BOTS>`
      with `BUSDRIVER_DISABLE_ACK_SELF_RESOLVE=1`, so on busdriver's own PRs the installed
      `ack-ledger.sh` classifies the acks, not the copy under review. Require exit 0, a last
      `HEAD_FULL_SHA=` line equal to REVIEWED_HEAD, and immediately before it the line
      `ACK_VERDICT=clean`, so exit 0 alone is never the only evidence. In the requery, the final verdict
      (`tr | awk` over `FRESH_ACKS`) runs under `pipefail` and a failure of any stage exits 1 with a
      `completion-ack-requery:` reason (today a child that cannot start, e.g. on an oversized exported
      environment, yields an empty stale list and exit 0); the awk also blocks when no `kody-ai` field is
      present at all; and `ACK_VERDICT=clean` is printed only after every block check has passed. The
      `ADR 0064:` line that tells the writer to run the waiver is derived from the same tokenization as
      that verdict (`tr ',' '\n' | awk -F=`, a `kody-ai` field equal to `skipped-unlicensed`), not from a
      second parse, so a ledger line the verdict accepts as `skipped-unlicensed` always triggers the
      waiver; a failure of that stage exits 1. A test feeds a value the old `case` over `,$FRESH_ACKS,`
      would miss and asserts the line is printed. A test
      makes the verdict stage fail and asserts exit 1, and the writer refuses `acks` when the line is
      missing. Same change: the requery reads `git rev-parse HEAD`
      ONCE and derives both the short SHA (used for check-runs, statuses and the Kody compare) and
      `HEAD_FULL_SHA` from it; today it reads HEAD twice (lines 58 and 102). A test advances HEAD between
      the two former read points.
   4. **Waiver:** if that run printed a line starting `ADR 0064:` (a test pins that the re-query's own
      echo still starts with exactly that prefix, so wording drift fails CI instead of skipping the waiver), run
      `cd <WORKTREE_DIR> && /usr/bin/python3 -I "$ROOT/scripts/kody-waiver.py" <OWNER>/<REPO> <PR> <REVIEWED_HEAD>`
      and require exit 0 with stdout exactly `waived`. It appends one more `kody-unlicensed-skip-waived`
      event; a second grant check recorded as such is honest. The live base tip (`refs/heads/<base>`, not the
      PR's cached `baseRefOid`) is read before the walk; the ack re-query (step 3) runs again after it,
      because the walk can take most of half an hour. If that fresh run no longer asks for the waiver, Kody
      acked meanwhile and the writer reports `kody: ack`; while it still does, the base tip must be unchanged
      (else `waiver` refuses, `error: the PR base moved`). A grep that cannot search the output refuses
      `waiver` rather than choosing an answer.
   5. **Head, last:** `gh pr view <PR> -R <OWNER>/<REPO> --json headRefOid -q .headRefOid`, lowercased and
      required to be 40 hex, must equal REVIEWED_HEAD, immediately before the write.
   5b. **Give way:** another PR's marker left at step 2 is drained now, once this run has earned its
      replacement; a marker for THIS PR that appeared during the checks refuses `write` (a concurrent run
      wrote it), and one that became tracked meanwhile refuses `repo`.
   6. **Write** `<PR> <REVIEWED_HEAD>\n` (the reviewed head, never the fetched oid) as
      `cd <dest> && /usr/bin/python3 -I -c …` with `sys.dont_write_bytecode = True` and
      `sys.path.insert(0, "$ROOT/hooks/gate-scripts/lib")`, matching design-clear.sh's skip_probe
      (lines 176-181), through the gate lib: `dfd = audit_append.open_state_dir(".claude")` (O_NOFOLLOW on every component), create a
      temp entry with `O_CREAT|O_EXCL|O_NOFOLLOW` relative to `dfd`, written in a loop until every byte is
      taken (a short write never publishes a partial record) (in its own `try`: a create that fails on
      an existing entry exits without unlinking it, since the entry is not the writer's), check
      `audit_append.state_dir_unchanged(dfd, ".claude")`, publish with `os.link(tmp, name, src_dir_fd=dfd,
      dst_dir_fd=dfd, follow_symlinks=False)` (a link, not a replace, so a marker that appeared meanwhile
      is never overwritten), check the published inode is the one this run wrote, unlink the temp entry,
      and check `state_dir_unchanged` again — the same bracket design-clear.sh:197-205 puts around its
      unlink. On any error unlink the temp entry through `dfd` and refuse `write`; after the link, the
      published name is withdrawn too, but only while it is still a link to this run's own inode or temp
      entry (never a replacement that took the name since). A test swaps the state dir between the temp
      create and the publish.
   On success stdout is exactly one line, `kody: ack` or `kody: waived`, which Completion uses for its
   report wording (completion.md:570), so a waiver granted only inside the writer is reported as one.
   **Exits:** 0 written; 1 refused, with exactly one stderr line
   `pr-grind-clean-marker: <check>: <reason>` where check is one of `repo`, `drain`, `acks`, `waiver`,
   `head`, `write`, `env` (the re-query could not run to a verdict). For `waiver` the reason starts with kody-waiver's own token: `not-docs-only`,
   `incomplete` (only for kody-waiver exit 10 with stdout exactly that token), or `error: …` (every
   other exit, traceback, or stdout; for an exit 1 the first 200 characters of kody-waiver's stdout follow). 2 bad arguments. The script writes nothing else and posts nothing
   except what `completion-ack-requery.sh` already posts (the bounded `@codex review` nudge). A writer
   killed by its timeout (or a `--no-merge` block killed around it) may already have published, so
   Completion routes a kill to its Shipping block, which drains the marker from both checkouts, and
   then BAILs `env` (the catch-all row of the exit table).

2. **Forge-guard the name.** Add `pr-grind-clean.local` to `MARKER_FILES` in
   `hooks/gate-scripts/lib/marker_check.py`. In `hooks/gate-scripts/pre-implementation-gate.sh` give it its
   own early-exit message beside the #1180 `_OPTIN` branch (not the generic one, which tells the reader to
   run /litmus and touch skip-litmus): it names scripts/pr-grind-clean-marker.sh as the only writer, at the
   end of /pr-grind; design-clear.sh --skip pr-grind-clean.local as the removal of an untracked one; and, for
   a tracked one, removal from the repository and from disk followed by a commit, never a drain. A session holding an
   older completion.md under newer hooks lands on this message.
   In `hooks/gate-scripts/pre-merge-gate.sh`: a symlinked marker leaf blocks with its own message naming
   design-clear; then the type, age and contents come from ONE read — `python3 -I` with
   `audit_append.open_state_dir` (no symlink on any component of the state dir), `os.open` of the marker
   with `O_RDONLY|O_NOFOLLOW|O_NONBLOCK` relative to that descriptor, `S_ISREG` on `fstat`, and the mtime and
   bytes from that same fd; any failure blocks ("could not be read as a regular file without following a
   symlink"). Also apply `gate_skip_file_repo_controlled` (resolve-repo-dir.sh:286-301)
   to the marker exactly as the gate already does for skip-pr-grind.local (pre-merge-gate.sh:454-456), so a
   marker tracked in the index or HEAD authorizes nothing, and reword the line-805 block message so it says "run /pr-grind; its Completion
   writes the marker through scripts/pr-grind-clean-marker.sh, as its own Bash call before the merge"
   instead of "if you just wrote … pr-grind-clean.local" — never "run the writer yourself", because the
   writer re-derives only the acks and the waiver, not what Completion leaves to judgment. It also says the
   writer always writes under `.claude`, so a `BUSDRIVER_STATE_DIR` naming another directory must be unset
   for the merge. The tracked-marker block says to remove the marker from the repository AND from disk and
   commit, since untracking it leaves a copy the gate honours. Both are in a locked directory, so the lock is regenerated.

3. **Completion edits** (`skills/pr-grind/references/completion.md`):
   - **Default merge:** the marker block (line 198) runs the writer once, at the ambient cwd.
   - **`--no-merge`:** the marker block still runs the writer at the ambient cwd, as today's `printf` does.
     In the `--no-merge` block:
     - NO_WORKTREE=1 branch: its `mkdir -p`, `REVIEWED_HEAD` re-check and `printf` (completion.md:540-551) are
       dropped — REPO_ROOT there is the ambient toplevel the marker block's writer call already certified —
       leaving the pending-marker removal. REPO_ROOT must resolve and share WORKTREE_DIR's `git-common-dir`
       (a cwd that moved to another clone refuses `repo`); both branches bind the session checkout that way.
     - other branch: the `REVIEWED_HEAD=<…>` template assignment and its 40-char check move to the top of
       that branch, and the `cp` becomes a second writer call `(cd "<original-worktree-path>" && /bin/bash -p …)`,
       run only when the original worktree's toplevel differs physically (`cd -P … && pwd -P`) from the
       ambient one, so both checkouts hold a marker as today.
     - **Second-call refusal (any non-zero exit, `acks` and `head` included):** the fence first removes the
       ambient root's marker with the probe-then-drain removal, skipping a marker the checkout tracks
       (`gate_skip_file_repo_controlled`; a branch switch can put one there meanwhile) (this Completion has just seen the second run
       refuse at the same SHA, so the first marker is not left armed; the ambient root was verified by call 1,
       so draining it is allowed even when call 2 refused `repo` or `drain` for the OTHER root). If the
       ambient marker survives that drain, the fence prints
       `pr-grind-clean-marker: drain: the session checkout's marker survived the rollback …` and exits 1, which
       routes as `drain`; otherwise it exits with the writer's status. Both happen BEFORE the `cd` and the
       worktree removal. The dispatcher then applies the exit-routing table below;
       a route that runs the Shipping block may still remove the worktree, as it does today.
       An extracted-fence test runs a two-root case where call 1 succeeds and call 2 fails (`acks`, then
       `write`) and asserts neither root holds a marker afterwards.
   - Call form, preserving the status:
     `/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/scripts/pr-grind-clean-marker.sh" <PR> "<owner>" "<repo>" "<WORKTREE_DIR>" "$REVIEWED_HEAD" "<DOWNGRADED_BOTS>"; rc=$?; [ "$rc" -eq 0 ] || exit "$rc"`,
     before the pending-marker removal. Bash timeout 3600000 ms for the marker block AND for the
     `--no-merge` block (which can run a second writer): the requery's worst case is about 600 s (its 480 s
     Codex grace plus fetches), the waiver's about 1560 s (the docs_only walk Completion budgets at
     1800000 ms, completion.md:29), and the re-query runs twice when the waiver is granted: about 2760 s, plus slack.
   - **Writer exit routing:**
     | exit / stderr check | Completion does |
     |---|---|
     | 0 | continue; report wording from stdout `kody: ack|waived` |
     | 1 `acks` or `head` | run the **marker withdrawal** fence, then re-enter the loop, exactly as for `completion-ack-requery.sh` exit 1 today. The writer drained only its own checkout, and an earlier `--no-merge` run may have left a marker for this same PR and head in the other one. The fence (its own Bash call at the ambient cwd, GIT_* unset) drains `.claude/pr-grind-clean.local` through `design-clear.sh --skip` in the session checkout and, unless `NO_WORKTREE=1`, the original worktree, and both count only when their `git-common-dir` matches WORKTREE_DIR's (the clone the re-query ran in). Per root it fails on an unsearchable state dir or an unreadable marker; it leaves a marker whose PR field (parsed as the gate does) is another PR's, tracked or not, which the gate never honours for this one; it then leaves, and fails on, a marker for this PR the repository tracks (only exit 1 from `gate_skip_file_repo_controlled` proves untracked); it fails if a drained marker is still present. It only ever removes an untracked marker, which revokes and never grants. Any failure is BAIL `env`. An extracted-fence test covers each case |
     | 1 `waiver` with `not-docs-only` or `incomplete` | run the Shipping block, then BAIL `policy` (completion.md:37-40, unchanged rule) |
     | 1 `waiver` with `error:` | run the Shipping block, then BAIL `env` |
     | 1 `repo`, `drain`, `write` or `env` | BAIL `env` WITHOUT the Shipping block: the refused root's identity or state dir is in doubt (a `write` refusal can be a symlinked state dir, which the Shipping block's removals would follow), so nothing further removes markers (the `--no-merge` rollback of the already-verified ambient root, above, is the one exception); the markers are kept for inspection, and the worktree goes with SKILL.md's ordinary bail cleanup |
     | 2 | fix the substitution and re-run; never treat as clean |
     | 1 with `ABORT: REVIEWED_HEAD is not a full 40-char SHA` (the fence's own check) | fix the substitution and re-run; never treat as clean |
     | 1 with `❌ BLOCKED: ADR 0064 waiver not granted for this HEAD` (the fence's own pre-check) | run the Shipping block, then BAIL `policy`, as the waiver step's refusal does |
     | anything else (a timeout kill, 126/127, a missing or unrecognised stderr line, exit 0 without a `kody:` line from a call that ran a writer (a `--no-merge` block that needed no second writer prints none and is a success), a failed `cd "<original-worktree-path>"`) | run the Shipping block, then BAIL `env`; never merge |
   - **Removals** (Shipping block line 98, failed-merge branch line 499, and `scripts/approver-gap-admin.sh:193`,
     the auto-admin failed-merge path): replace `rm -f <marker>` with a fenced removal. Every one first
     unsets `GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY` (as the writer does; in
     the default-merge and auto-admin fences `GH_REPO` too, BEFORE `gh pr merge` / `authorize`, so the merge,
     the state query and the marker root resolve from one repository) and sources `resolve-repo-dir.sh`, and
     NEVER drains a marker the checkout tracks
     (`gate_skip_file_repo_controlled`, so the repository's own contents are never deleted). The Shipping
     block, per root:
     `[ -n "$R" ]` and a non-symlinked `.claude` that can be searched, or `CLEAN_FAIL=1`; then the marker's PR
     field is read the gate's way (a read failure is `CLEAN_FAIL=1`); no marker → nothing to do; another
     PR's marker → left, tracked or not; this PR's marker → `CLEAN_FAIL=1` unless the provenance helper exits
     1, else drained through `design-clear.sh --skip` and verified gone; then the pending marker, removed only
     when proven untracked (completion.md's Shipping block is the reference text)
     — a symlinked state dir is refused rather than walked, and the session checkout and the original
     worktree are roots only when their `git-common-dir` matches WORKTREE_DIR's (a stale path now holding
     another clone is not ours).
     At 499 and in approver-gap-admin.sh, where there is one root, a tracked marker is left and a marker
     still present afterwards is reported, an unresolved `MARKER_REPO_ROOT` is reported as a failed removal,
     and the branch still exits 1, as today; a test makes `git rev-parse` fail.
     Probing first is required: `design-clear.sh --skip` exits 1 on an absent marker
     (design-clear.sh:251-256), the normal Shipping case, and it acts only on its cwd. A symlinked marker
     makes the removal report failure (design-clear refuses it), and the gate refuses it anyway.
     Every site reads the PR field the gate's way (first 4097 bytes, CRs removed, field 1 of line 1, under
     `pipefail`), treats an unsearchable state dir or an unreadable marker as a failure rather than an absent
     marker, and counts only exit 1 from the provenance helper as untracked. Their warnings never suggest a
     bare drain for a marker whose PR or provenance was not checked; they say to re-run /pr-grind.
     `rm -f …/pr-pending-grind.local` (not DRAINABLE, not forge-guarded) is kept, but only for a pending
     marker proven untracked (helper exit 1); a tracked one is left in place, failing the Shipping block
     and printing a warning elsewhere.
   - The `read <` (509) becomes the gate's parse above. The two post-merge success drains (completion.md:511,
     approver-gap-admin.sh:202) keep their same-PR condition and gain the same GIT_* unset and
     tracked-marker skip.

4. **Tests.**
   - `tests/test-premerge-state-forge.sh`: Write / Edit / MultiEdit / redirect / `cp` / `tee` / `rm` /
     `mv` of the marker block; `cat` / `test -e` / `read <` pass; the writer call, the probe-then-drain line
     and every fenced Completion block that names the marker pass the guard, with the blocks EXTRACTED from
     completion.md so drift fails the test; the new block message is pinned.
   - New `tests/test-pr-grind-clean-marker.sh` drives the script with stubbed `gh`, requery and waiver:
     each check failing → exit 1, the named stderr line, and no marker — including a pre-seeded stale
     marker, which must be gone after a refusal; all passing → `<PR> <sha>` written; symlinked state dir
     refused; repo mismatch at either checkout refused; argument validation → exit 2; a non-empty
     DOWNGRADED_BOTS with the opt-in resolver printing `0` refused before the re-query runs, and printing
     `1` passed through; the same bots under another BUSDRIVER_STATE_DIR refused. The opt-in suite adds
     index-only and HEAD-only case variants and a symlinked resolver, each printing `0`; the codex-wiring
     suite runs the extracted Codex `case` on empty, off-HEAD and tiered values and pins the
     `ACK_EMIT_TIER` unset ahead of the first ledger read.
   - Existing pins updated in `tests/test-pr-grind-codex-wiring.sh` (its MERGE_VIEW is completion.md plus
     approver-gap-admin.sh): TEMPLATE_COUNT for `REVIEWED_HEAD=<full 40-char SHA` (the hoisted --no-merge
     assignment), MARKER_RM_COUNT and MARKER_ORDER_OK become assertions that every `MERGE_STATE != MERGED`
     branch holds the probe-then-drain removal; DRAIN_COUNT and drain_order keep the two SUCCESS drains
     under the existing after-guard rule, with separate assertions for the failed-merge and Shipping drains;
     the k5c printf/cp count becomes a writer-call count (two: the marker block and the --no-merge second root). The writer adds no `(ALL_THREADS|_tmp)=$(gh api graphql`
     fetch (the k1/k1c checks, test-pr-grind-codex-wiring.sh:838-880). A new check runs every Completion fence
     that holds `gh pr merge` through the gate's own `gitcmd_detect.gh_pr_repo_override`, so a fence the
     pre-merge gate would read as a repo override (it did: a `2>/dev/null` inside a command substitution)
     fails CI instead of blocking the merge it guards.
   - `tests/test-needs-shipping.sh`: the literal two-file rm at 779-780 and the writes_marker regex (which
     guards both BLOCK_BASH and KICK_TEXT) follow the new removal and writer forms; the SKILL.md pins at
     864 and 866 follow the reworded diagram nodes; run_block gets CLAUDE_PLUGIN_ROOT and a stub `design-clear.sh`; the
     Shipping block runs with the marker present and absent.
   - `tests/test-pre-merge-gate.sh`: a live symlinked marker and a dangling one each block with the
     dedicated message; a symlinked state dir (the marker reached through a symlinked `.claude/`) blocks
     with the single-read message; a marker staged in the index or committed in HEAD is refused; a valid untracked
     regular marker still authorizes; the line-805 block message names scripts/pr-grind-clean-marker.sh.
   - `tests/test-pr-grind-completion-scripts.sh`: its design-clear stub (47-50) removes the fixture marker,
     and the failed-settle assertions (164-171) expect one drain instead of an `rm`.
   - Strategy: tests stage a temp plugin tree holding the writer and fixture siblings (requery, waiver,
     design-clear), the pattern of tests/test-pr-grind-completion-scripts.sh:39-54, and stub only `gh` on
     PATH; the gh stub asserts its cwd and argv (no operand on `repo view`, `-R` on `pr view`). Step 6
     stays inline in the writer, and the dir-swap race is driven by a fixture that renames the state dir
     between the temp create and the rename; Completion's call form
     (`/bin/bash -p`) is pinned in the extracted-fence test.
   - The extracted Completion fences run in a fresh shell with a stub writer exiting 0, 1 and 2, asserting
     the block's exit status matches, and the `--no-merge` NO_WORKTREE=0 fence runs to prove
     REVIEWED_HEAD is set there.

5. **Docs and lock.** `.gate-integrity.lock` regenerated. The lock covers the guard and the gate
   (`hooks/gate-scripts`, `scripts/hooks`), not `scripts/pr-grind-clean-marker.sh` or its children; changes to
   them show up in reviewed diffs like every other script, and extending the lock is out of scope. The marker sentences in
   `skills/pr-grind/SKILL.md` (~863, ~915 and the COMPLETION diagram), `agents/pr-grinder.md:932`, and the
   gate table row and drain paragraph in `.claude/CLAUDE.md` name the writer and the drain.

## Alternatives

- **List the name, leave the writes typed:** blocks Completion. Rejected.
- **A pass-through writer (`<PR> <SHA>` → file):** renames the forge; certifies nothing. Rejected.
- **The gate re-checks acks itself (issue option B):** a re-query with a 480 s Codex grace inside a hook
  that must stay well inside its timeout (ADR 0050). Rejected.
- **A code check for all unresolved threads:** contradicts the worker contract (it leaves answered human
  threads open), so a clean grind would be refused forever. Rejected; bot threads are already covered by
  the ledger, human threads stay judgment.
- **Re-running needs-shipping.py in the writer:** its answer can legitimately change between the two runs
  (it reads the live base tip), and it is a routing decision. Rejected; residual below.
- **An `--invalidate` subcommand or an rm exemption:** a second drain tool (.claude/CLAUDE.md forbids it).

## Consequences and residuals

- Completion runs the ack re-query twice on every path (once in Completion, once in the writer). The
  second run usually finds the acks the first saw and returns quickly; when Codex has not engaged, it can
  spend the 480 s grace again.
- A Bash-holding session can still run the writer, but it then writes only when the ledger and the waiver
  say clean at the live head. It can poison the environment the children run in (HOME, PATH, git config)
  so they classify fake state — the trust Completion already places in its environment. It can still fabricate by spellings the forge
  guard does not parse (the accepted ADR 0006 residual for every guarded marker), or by changing the
  checkout under the requery while it runs.
- Invalidation scope: a writer `acks` or `head` refusal runs the marker withdrawal, and so does an exit 1
  of Completion's FIRST requery (before the writer), so this PR's marker is gone from both checkouts before
  the loop re-enters (before this change, the first requery's refusal left an earlier `--no-merge` marker
  valid until it expired).
- Two concurrent Completions for one PR are not a supported flow; no lock is taken around drain..publish.
- A concurrent local process changing the checkout while a check runs is out of scope (operator decision,
  2026-11-29; a single-operator repo). Examples: a branch switch between the gate's read of the marker and
  its tracked-file check, or the worktree being moved and its path reused while the writer runs its
  long checks. Each check reads by path; closing this needs every check made through one directory handle
  opened at the start, which is a redesign. Such a process already holds the checkout, so it does not need
  the race to forge state. The same operator decision (2026-11-30) covers: another pr-grind run in the
  same clone replacing or draining the marker between Completion's Bash calls; a later Completion call
  running in a sibling worktree of the same clone (both bind to the grind's clone by `git-common-dir`,
  which every linked worktree shares); and worktrees deliberately given names that end in a newline, which
  `$(git rev-parse --show-toplevel)` cannot tell from a sibling. Each either leaves the gate refusing or
  needs a process that already changed the checkout.
- `DOWNGRADED_BOTS` is a caller input. `advisory-downgrade-revalidate.sh` checks each released login
  against a release event in the bypass log, matched on bot and head prefix but not repo and PR. That
  predates this design and is not widened by it; it is noted against #1183. Step 2b limits it to repos
  whose operator placed the ADR 0012 opt-in: there, a session that self-asserts the downgrade script's
  env can still release a silent Codex, as it could before this design.
- Shipping: in a repo that opted into Shipping, a session could still run the writer for a PR Shipping
  should land. The marker it gets still needs fresh acks and green CI, so this lets a reviewed PR merge by
  a different route; it does not skip a review.
- Freshness: the marker certifies a moment and the gate honours it for 7200 s; a thread opened later at
  the same head does not invalidate it, and neither does the PR being retargeted to another base after
  publication (the waiver's docs-only answer is about the base it read; operator decision 2026-11-30;
  Completion wrote the same two-field marker after the waiver before this change). Markers written before
  this change stay valid until they expire.
- A pending marker (`pr-pending-grind.local`) the repository tracks is left in place by every Completion
  removal; the Shipping block then fails (BAIL `env`), the others print a warning.
- Placeholders such as `<WORKTREE_DIR>` are substituted into the fences inside double quotes, as everywhere
  in the skill; a path holding `$` or a backtick would expand. Every such path is pr-grind-generated or the
  operator's own checkout, so hardening the convention skill-wide is a follow-up, not this change.
- The tracked-marker check is the skip file's own helper, the same one in the writer, the gate and every
  removal (its case-insensitive matching lands as its own commit in this change). It
  refuses whenever any gitlink sits under the state dir, so a repository with a submodule inside
  `.claude/` cannot get a clean marker (fail-closed, the same as `skip-pr-grind.local`). Narrowing it would
  also loosen the skip-file check; that belongs in its own change.
- Both bots in the verdict now have an exact contract. Kody is allow-listed (its head SHA or
  `skipped-unlicensed`); Codex is held to the grace path's `none`, `stale` or this HEAD on its first
  read too, anything else becoming `stale`. The re-query unsets an inherited `ACK_EMIT_TIER`, which would
  otherwise make a real ack `<sha>:<tier>` and so block it. The ledger read is the installed copy, so a
  wrong value there takes a bug in it, not a forged input.
- Not covered: `.pr-grind-solo-opt-in-snapshot-<PR>.local` and `pr-grind-advisory-downgrade.local` (#1183).

## Revisit trigger

Branch protection's `required_conversation_resolution` (or another server-side signal) becoming usable
for the human-thread item, or a Completion path that must write the marker without network access.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
