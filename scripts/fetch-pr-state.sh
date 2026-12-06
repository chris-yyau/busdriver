# shellcheck shell=bash
# shellcheck disable=SC2034  # ALL_THREADS/ALL_REVIEWS/ALL_CHECK_RUNS/ALL_STATUSES/ALL_REACTIONS/HEAD_COMMITTED_DATE/HEAD_PUSH_DATE/HEAD_CHECKS_DATE/THREADS_FETCHED_AT exported to parent via `source`
# scripts/fetch-pr-state.sh — sourced helper; populates parent-shell env vars.
#
# CRITICAL: source this file (`. fetch-pr-state.sh <pr_number>`); do NOT execute
# it (`bash fetch-pr-state.sh`). A child bash cannot export env back to parent.
# See Known Residual #1 of inversion design spec.
#
# Why a function wrapper (vs top-level statements):
#   The caller may invoke under `set -euo pipefail`. Top-level `local` is invalid
#   Bash; only valid inside a function. Function-wrap also gives us a clean
#   early-return path on bad input without aborting the parent shell.
#
# Variables set in parent shell on success:
#   FETCH_OK=1
#   ALL_THREADS, ALL_REVIEWS, ALL_COMMENTS, ALL_CHECK_RUNS, ALL_STATUSES,
#   ALL_REACTIONS                                          (JSON blobs;
#                                                           shapes match
#                                                           scripts/ack-ledger.sh
#                                                           jq selectors)
#   THREADS_FETCHED_AT   (GitHub server time read just before the ALL_THREADS
#                         query; empty when it cannot be read — Tier K then
#                         reads kody-ai as stale, ADR 0058)
#   FETCHED_REPO         (owner/name the fetches targeted, from gh's default repo;
#                         unlike the other outputs, set to empty whenever FETCH_OK
#                         ends 0, so it never labels a partial or refused snapshot)
#   HEAD_SHA             (8-char prefix of HEAD)
#   HEAD_COMMITTED_DATE  (ISO-8601 committer date of HEAD)
#   HEAD_PUSH_DATE       (ISO-8601 push-event timestamp of HEAD; best-effort,
#                         empty when the events API has no matching PushEvent)
#   HEAD_CHECKS_DATE     (#269 ISO-8601 earliest check-SUITE created_at for HEAD SHA
#                         ALONE — SHA-bound; the jq filter does NOT check head_branch
#                         (#271, GitHub emits one check_suite per SHA globally). Gated
#                         on `_pr_branch` being known (fail-closed guard, PR #280) before
#                         this fallback runs at all — that gate is a pre-condition, not a
#                         filter criterion, so "branch+SHA-bound" was inaccurate.
#                         GitHub-server-stamped fallback anchor populated ONLY when
#                         HEAD_PUSH_DATE is empty; ack-ledger prefers HEAD_PUSH_DATE)
#
# Shapes (as scripts/ack-ledger.sh reads them; agents/pr-grinder.md Step 6.5 and
# scripts/dispatcher-commit-block.sh both source this file):
#   ALL_REVIEWS    : output of `gh api --paginate repos/{owner}/{repo}/pulls/{n}/reviews`
#                    (array of {user:{login}, commit_id, ...})
#   ALL_COMMENTS   : output of `gh pr view {n} --json comments`
#                    (object {comments: [{author:{login}, body}, ...]})
#   ALL_CHECK_RUNS : output of `gh api --paginate repos/.../commits/{sha}/check-runs`
#                    (stream of pages, each {check_runs: [{app:{slug}, conclusion, head_sha}, ...]})
#   ALL_STATUSES   : output of `gh api --paginate repos/.../commits/{sha}/statuses`
#                    (stream of pages, each an array of {context, state, created_at, ...});
#                    consumed by Tier E for legacy commit-statuses bots (CodeRabbit
#                    free-tier on private repos)
#   ALL_THREADS    : output of `gh api graphql --paginate` reviewThreads query
#                    (stream of pages, each {data:{...reviewThreads:{nodes:[...]}}};
#                     each thread carries resolvedBy{login}, first comment
#                     author{login}+createdAt, and resolutionComments
#                     (last:10 author{login}+createdAt). ack-ledger.sh Tier A's
#                     Codex resolved-non-outdated ack requires the thread's LAST
#                     comment to be resolver-authored and newer than HEAD_PUSH_DATE,
#                     failing CLOSED when the push date is absent (#186/#187)
#   ALL_REACTIONS  : output of `gh api --paginate repos/.../issues/{n}/reactions`
#                    (stream of pages, each an array of {content, user:{login},
#                     created_at, ...}); consumed by Tier F for Codex's 👍 ack
#
# Fail-CLOSED: any subcommand failure → FETCH_OK=0; remaining vars stay at
# their pre-call values (empty if first invocation).

# Only bash derives BASH_SOURCE from the sourced file. Sourced from zsh (where a
# caller can set BASH_SOURCE, or leave it empty so dirname resolves to the CWD,
# the checkout under review) or any non-bash shell, refuse rather than load
# helpers from an untrusted directory.
# Probe in a subshell with POSIX syntax around it: zsh, dash, sh or ksh fail the probe
# there and only the subshell dies. `type -t` reporting `shopt` as a builtin is bash
# alone (zsh and ksh have [[ and arrays; an inherited BASH_VERSION or ZSH_VERSION
# proves nothing either way).
# shellcheck disable=SC2016  # the probe is evaluated, not expanded here
if ! ( eval '[ "$(type -t shopt)" = builtin ] && [[ -n "${BASH_SOURCE[0]:-}" ]]' ) 2>/dev/null; then
    FETCH_OK=0; FETCHED_REPO=""; export FETCH_OK FETCHED_REPO
    return 0
fi
_fetch_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/head-push-date.sh disable=SC1091
. "$_fetch_lib_dir/lib/head-push-date.sh"

_fetch_pr_state() {
    local pr_number="${1:-}"
    # Cleared up front so every early return below leaves it empty (see FETCHED_REPO above).
    FETCHED_REPO=""; export FETCHED_REPO
    if [[ -z "$pr_number" ]]; then
        FETCH_OK=0
        # Export immediately so child processes always see FETCH_OK even on
        # early-return paths (Cubic P2: export must not be deferred to
        # success-only path at end of function).
        export FETCH_OK
        return 0
    fi

    FETCH_OK=1

    local nwo owner name
    nwo=$(gh repo view --json nameWithOwner -q '.nameWithOwner' 2>/dev/null) || { FETCH_OK=0; export FETCH_OK; return 0; }
    owner="${nwo%/*}"
    name="${nwo#*/}"

    # Use temporary locals so a gh failure does not clobber the parent-shell
    # exported vars with empty strings (documented contract: "remaining vars
    # stay at their pre-call values" on failure).
    local _tmp

    # THREADS_FETCHED_AT: GitHub's clock taken right BEFORE the threads query, so
    # Tier K (ADR 0058) can prove the snapshot is >= 60 s after Kody completed.
    THREADS_FETCHED_AT=$(bash "$_fetch_lib_dir/github-server-now.sh" 2>/dev/null) || THREADS_FETCHED_AT=""
    # shellcheck disable=SC2016  # gh GraphQL needs literal $var refs, not shell expansion
    _tmp=$(gh api graphql --paginate \
        -F number="$pr_number" -F owner="$owner" -F name="$name" \
        -f query='query($number:Int!,$owner:String!,$name:String!,$endCursor:String){
            repository(owner:$owner,name:$name){
              pullRequest(number:$number){
                number author{__typename login resourcePath}
                reviewThreads(first:100,after:$endCursor){
                  nodes{id isResolved isOutdated path line resolvedBy{login}
                        comments(first:1){nodes{author{login} createdAt}}
                        resolutionComments: comments(last:10){nodes{author{login} createdAt}}}
                  pageInfo{hasNextPage endCursor}
                }
              }
            }
          }' 2>/dev/null) && ALL_THREADS="$_tmp" || FETCH_OK=0

    _tmp=$(gh api --paginate "repos/$owner/$name/pulls/$pr_number/reviews" 2>/dev/null) \
        && ALL_REVIEWS="$_tmp" || FETCH_OK=0
    _tmp=$(gh pr view "$pr_number" --json comments 2>/dev/null) \
        && ALL_COMMENTS="$_tmp" || FETCH_OK=0
    # Source 7: issue-level reactions — Codex's clean-review signal is a 👍
    # reaction (ack-ledger.sh Tier F), not a SHA-keyed structured ack.
    # --paginate so the reaction isn't missed behind >30 human PR-body reactions.
    _tmp=$(gh api --paginate "repos/$owner/$name/issues/$pr_number/reactions" 2>/dev/null) \
        && ALL_REACTIONS="$_tmp" || FETCH_OK=0

    # HEAD_SHA pipeline: cut always exits 0, so pipefail cannot catch gh failure
    # here. Capture into a temp var and treat empty output as failure.
    # Capture the FULL head OID: HEAD_SHA is the 8-char prefix used for the
    # commit endpoints, but HEAD_PUSH_DATE matches against PushEvent.payload.head
    # which is a 40-char SHA, so the events lookup needs the untruncated value.
    # Also capture headRefName in the same call for branch-scoped PushEvent lookup
    # (Cubic P2: branch-agnostic payload.head match can pick up the wrong PushEvent
    # if two branches share the same tip SHA; filtering by payload.ref = refs/heads/<branch>
    # eliminates the ambiguity).
    local _full_sha _sha _pr_json _pr_branch _pr_cross_repo _suites_json
    _pr_json=$(gh pr view "$pr_number" --json headRefOid,headRefName,isCrossRepository 2>/dev/null) || true
    _full_sha=$(printf '%s' "$_pr_json" | jq -r '.headRefOid // empty' 2>/dev/null) || true
    _pr_branch=$(printf '%s' "$_pr_json" | jq -r '.headRefName // empty' 2>/dev/null) || true
    # Fork PRs: owner/name above are the BASE repo, whose events feed can never witness
    # a branch living in the fork. Fail-closing them would stale every fork PR forever
    # (#271-class). Unknown/unparseable ⇒ 0, i.e. the STRICT same-repo path.
    _pr_cross_repo=$(printf '%s' "$_pr_json" | jq -r 'if .isCrossRepository == true then "1" else "0" end' 2>/dev/null || echo "0")
    _sha=$(printf '%s' "$_full_sha" | cut -c1-8)
    if [[ -n "$_sha" ]]; then
        HEAD_SHA="$_sha"
        _tmp=$(gh api --paginate "repos/$owner/$name/commits/$HEAD_SHA/check-runs" 2>/dev/null) \
            && ALL_CHECK_RUNS="$_tmp" || FETCH_OK=0
        _tmp=$(gh api --paginate "repos/$owner/$name/commits/$HEAD_SHA/statuses" 2>/dev/null) \
            && ALL_STATUSES="$_tmp" || FETCH_OK=0
        # HEAD_COMMITTED_DATE is retained in the export contract but is NO LONGER a
        # Tier-F freshness anchor: the +1 path is push-anchored as of #189 and the
        # resolved-thread path was already push-anchored (#186). Nothing consumes it,
        # so a fetch failure must NOT trip FETCH_OK (that would stale every bot over an
        # unread value). Best-effort; empty on failure.
        HEAD_COMMITTED_DATE=$(gh api "repos/$owner/$name/commits/$HEAD_SHA" --jq '.commit.committer.date' 2>/dev/null || echo "")
        # HEAD_PUSH_DATE is best-effort; bounded to one events page (#624). An empty
        # result makes Tier F fail CLOSED to stale (no committer fallback, #189) and
        # must NOT trip FETCH_OK. Match on the full OID since payload.head is 40-char.
        # Branch filter prevents picking up a PushEvent from a different branch that
        # shares the same tip SHA. Shared resolver: scripts/lib/head-push-date.sh.
        HEAD_PUSH_CHECKS_FALLBACK_OK=0
        resolve_head_push_date_with_fallback_gate "$owner" "$name" "$_full_sha" "$_pr_branch" "$_pr_cross_repo"
        HEAD_PUSH_DATE="${HEAD_PUSH_DATE:-}"
        # BRANCH+SHA-bound fallback freshness anchor (#269): HEAD_PUSH_DATE (PushEvent) is
        # preferred, but it is empty for a brand-new branch whose FIRST push CREATED the ref
        # (GitHub emits a CreateEvent, not a PushEvent) — a genuine fresh Codex 👍 then
        # fail-closes to stale forever. Fall back to the earliest check-SUITE created_at stamped
        # for THIS HEAD SHA. The endpoint is already SHA-scoped (/commits/<sha>/check-suites), so
        # do NOT also filter on head_branch (#271): GitHub emits ONE check_suite per commit SHA
        # GLOBALLY (docs: "usually only one check_suite event per commit SHA, even if you push the
        # SHA to more than one branch"), so the suite's head_branch is whatever branch the SHA was
        # FIRST pushed to — which may differ from this PR branch, or be null (forks / not detected).
        # Filtering head_branch==branch would drop the only suite and fail-close a genuinely-fresh
        # ack to stale forever. Anchoring on the SHA alone stays safe: created_at is content-bound
        # (when CI first saw THIS SHA's content) and the EARLIEST is the most conservative choice
        # (older = fail-closed toward stale). Unlike a check-RUN started_at or the git committer
        # date, the suite created_at is NOT app/client-settable (preserves #186/#189). The
        # head_sha==$sha guard is retained as belt-and-suspenders against a payload the endpoint
        # scope wouldn't. No suite (no CI yet, fork namespace, or not created) → empty → ack-ledger
        # fails closed to stale. Fetched only when HEAD_PUSH_DATE is empty. Best-effort (never
        # trips FETCH_OK).
        HEAD_CHECKS_DATE=""
        # Fail-CLOSED (litmus, PR #280): require _pr_branch known before using this
        # fallback, EVEN THOUGH the jq filter is SHA-only. GitHub emits per-(SHA,ref)
        # check-suites (a `refs/pull/N/head` suite can carry an older created_at than
        # the real PR-head push), so a SHA-only lookup run with the branch UNKNOWN could
        # anchor Codex-ack freshness on a backdated suite and accept a stale 👍 / resolved
        # thread as fresh. When _pr_branch is empty (transient `gh pr view` failure,
        # deleted/fork branch) we cannot confirm the suite belongs to this PR — fail
        # closed to stale (one extra wait-round / codex-retrigger) rather than risk a
        # backdated ack. The guard is deliberate, not dead code.
        if [[ -z "$HEAD_PUSH_DATE" && "${HEAD_PUSH_CHECKS_FALLBACK_OK:-0}" = "1" && -n "${_pr_branch:-}" && -n "${_full_sha:-}" ]]; then
            # Use the FULL 40-char OID for both the API path and the jq head_sha filter
            # (HEAD_SHA is the 8-char prefix; a short SHA can be ambiguous / unresolved).
            # shellcheck disable=SC2312  # gh failure is intentionally masked → best-effort (|| echo "")
            _suites_json=$(gh api --paginate "repos/$owner/$name/commits/$_full_sha/check-suites" 2>/dev/null || echo "")
            HEAD_CHECKS_DATE=$(printf '%s' "$_suites_json" \
                | jq -rs --arg sha "$_full_sha" \
                    '[.[].check_suites[]? | select(.head_sha==$sha) | .created_at] | map(select(. != null and . != "")) | sort | .[0] // empty' \
                2>/dev/null || echo "")
            # Drop a suite predating this branch's creation (#624 R2). Shared helpers so
            # the three consumers cannot drift; no-op when either date is empty.
            apply_head_checks_floor
            # ...but do not lose a VALID post-creation suite with it (#743 Codex P2):
            # re-select the earliest suite AT/AFTER the floor from the same response.
            if [[ -z "$HEAD_CHECKS_DATE" && -n "${HEAD_PUSH_CREATE_DATE:-}" ]]; then
                HEAD_CHECKS_DATE=$(head_checks_date_after_floor_from_suites_json \
                    "$_suites_json" "$_full_sha" "$HEAD_PUSH_CREATE_DATE")
            fi
        fi
    else
        FETCH_OK=0  # gh pr view --json headRefOid failed or returned empty
    fi

    # Full HEAD OID for content-identity proofs (ack-ledger.sh acks_head anchors on
    # it so the proof never hinges on 8-char-prefix uniqueness); empty if unresolved.
    HEAD_FULL_SHA="$_full_sha"

    # Tier D carry-forward across message-only force-pushes: check-runs are
    # HEAD-scoped, so a bot's check-run on the PRE-amend SHA is invisible. Widen
    # ALL_CHECK_RUNS with any content-identical predecessor's check-runs (additive,
    # best-effort, git-proven; no-op under ACK_CONTENT_IDENTITY=0). Keep in sync with
    # the two scripts/completion-ack-requery.sh mirrors.
    # PR_NUMBER lets augment consult the force-push timeline (best-effort).
    # Guard: only source augment when fetch succeeded (FETCH_OK=1); sourcing on a
    # failed fetch could mutate ALL_CHECK_RUNS with stale data from prior
    # invocations, breaking fail-closed state guarantees (Cubic P2).
    if [ "${FETCH_OK:-0}" = "1" ]; then
        PR_NUMBER="$pr_number"
        local _augment_script
        _augment_script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/augment-equiv-acks.sh"
        # shellcheck source=scripts/augment-equiv-acks.sh disable=SC1091
        if [ -f "$_augment_script" ]; then . "$_augment_script"; fi
    fi

    # The repository the fetches above targeted, so a caller can check it is the one
    # it meant (agents/pr-grinder.md Step 6.5) without a second lookup. Set only for a
    # complete snapshot: after a failed fetch it is empty, so it never labels a mix
    # of old and new data.
    if [[ "${FETCH_OK:-0}" = "1" ]]; then FETCHED_REPO="$nwo"; else FETCHED_REPO=""; fi

    # Export so child processes (e.g. scripts/ack-ledger.sh run as bash child)
    # can read these without the caller needing a separate export step.
    export FETCH_OK ALL_THREADS ALL_REVIEWS ALL_COMMENTS ALL_CHECK_RUNS ALL_STATUSES \
        ALL_REACTIONS HEAD_COMMITTED_DATE HEAD_PUSH_DATE HEAD_CHECKS_DATE HEAD_PUSH_CHECKS_FALLBACK_OK \
        HEAD_PUSH_CREATE_DATE HEAD_SHA HEAD_FULL_SHA THREADS_FETCHED_AT FETCHED_REPO

    return 0
}

# Call the function with positional arg passed at source time.
# (The `source FILE arg1 arg2` form makes $1, $2 available inside FILE.)
_fetch_pr_state "${1:-}"
