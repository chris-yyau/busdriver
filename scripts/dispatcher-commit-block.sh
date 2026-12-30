#!/bin/bash -p

# #576: exported shell functions must never be IMPORTED, because once they are, nothing
# in-script can undo it — in bash a function shadows a builtin, and `unset`, `set`,
# `builtin` and `exec` are all shadowable. Measured: with `sha256sum` and `unset`
# exported, a plain `bash script` ran the FORGED digest and `unset -f` silently did
# nothing. A forged hash utility emits one constant digest for every diff and defeats
# marker binding; a forged `od` makes the exclusion pin challenge predictable.
#
# So the fix is layered OUTSIDE-IN, and only the outer layers are authoritative:
#   1. The shebang, now `#!/bin/bash -p`. A direct execution therefore starts privileged,
#      so BASH_ENV and imported functions are never processed — the kernel applies a
#      shebang, and nothing in the environment can shadow it. Pinning /bin/bash is safe
#      here: this file and the libs it sources use no bash-4+ construct (checked), and
#      `/bin/bash -n` parses it clean. The gates reach the same place from the other
#      side — hooks.json execs contained-launch.sh (`#!/bin/bash -p`), which re-execs
#      through `env -i`, so nothing reaches them either.
#   2. Callers that run `bash <script>` bypass the shebang, so the re-exec below covers
#      them, using "$BASH" so the interpreter is preserved. Privileged mode makes bash
#      ignore
#      SHELLOPTS/BASHOPTS, skip BASH_ENV and ENV, and REFUSE to import functions from
#      the environment (same technique as hooks/gate-scripts/lib/contained-launch.sh,
#      #713). The kernel applies a shebang — nothing in the environment can shadow it.
#   2. Callers that run this as `bash <script>` bypass the shebang, so they pass -p
#      explicitly; skills/litmus/SKILL.md does. The GATES need neither: hooks.json execs
#      contained-launch.sh (itself `#!/bin/bash -p`), which re-execs through `env -i`,
#      so no BASH_FUNC_* survives to reach them.
#   3. The re-exec below is a LAST-RESORT fallback for a caller that did neither. It
#      calls `exec`, which is itself shadowable, so it closes the ordinary case and not
#      a hostile parent — a parent that can forge `exec` in this script's environment is
#      the process that launched it and could replace the script outright.
if [[ "$-" != *p* ]]; then
    # "$BASH", not /bin/bash. bash sets BASH to its own path at startup (overwriting any
    # inherited value), so this re-execs the SAME interpreter with -p added. Hardcoding
    # /bin/bash silently DOWNGRADED the shell — on macOS that is bash 3.2, where an empty
    # `"${arr[@]}"` under `set -u` is an unbound-variable error, and the review aborted
    # on exactly the path that clears REVIEW_EXCLUDE_ARGS. Measured, in the #252 fixture.
    exec "${BASH:-/bin/bash}" -p "$0" "$@"
fi
# scripts/dispatcher-commit-block.sh - orchestrated dispatcher commit block for
# the pr-grind commit-ownership inversion. Invoked once per fix-round.
#
# Inputs (required env vars; parent dispatcher injects):
#   WORKTREE_DIR            - absolute path to worktree (cwd inside script)
#   BUSDRIVER_PLUGIN_ROOT   - busdriver plugin root; falls back to CLAUDE_PLUGIN_ROOT
#   PR_NUMBER               - GitHub PR number
#   RESULT_STATUS           - "needs_more" | "clean" | "bail" (from worker)
#   RESULT_FIXES            - worker's intent statement (string)
#
# Inputs (optional env vars; default 0/empty):
#   NO_WORKTREE             - "1" no-worktree mode (worker shares parent repo index)
#   PRE_DISPATCH_BASELINE   - JSON array of paths staged before worker dispatch
#   BUSDRIVER_ALLOW_NO_COMMITLINT - "1" allows missing local commitlint
#   PRIOR_COMMIT_SHA        - the LAST FIX-ROUND's reported commit SHA
#                             (dispatcher state, default "none"; RETAINED
#                             across wait-rounds, which report "none" — see
#                             pr-grind SKILL.md "Update state"). Used by the
#                             wait-round landed-fix check (#668) to bind the
#                             reported SHA to THIS round: a clean-index
#                             invocation whose pinned HEAD equals
#                             PRIOR_COMMIT_SHA is sitting on a fix that was
#                             already counted and must report "none", not
#                             double-count it.
#   RESULT_REVIEWER_ACKS    - worker-computed ack ledger; passed through on
#                             clean-path (no recompute); required for the
#                             defensive clean-round routing path to return
#                             correct acks rather than the all-"none" fallback
#   RESULT_ACK_TIERS        - worker-computed ack-tier map (ADR 0001); passed
#                             through VERBATIM on the clean path so a valid D/E
#                             bodyless-ack exemption survives. Defaults to
#                             all-"none" (fail-CLOSED) when absent. The
#                             wait-round path ignores it and emits all-"none"
#                             because it refreshes acks (stale tier snapshot).
#   RESULT_CODEX_ACK        - worker-computed Codex Tier-F ack; passed through
#                             VERBATIM on the clean path; recomputed from the
#                             post-push fetch on fix-rounds and wait-rounds so
#                             the dispatcher's PRIOR_CODEX_ACK always reflects
#                             post-push state (closes the pre-push staleness gap
#                             identified by Cursor Bugbot). Defaults to "none"
#                             when absent (backward-compat with old workers).
#
# Outputs (stdout):
#   Exactly one structured JSON line, either:
#   - Success: {"status":"success","result_commit_sha":"<sha>","result_reviewer_acks":"login=value,...","result_ack_tiers":"login=tier,...","result_codex_ack":"<sha|stale|none>"}
#   - Bail:    {"bail_category":"judgment|env|budget|policy","bail_reason":"<string>"}
#
# Exit code:
#   0 on success envelope; 1 on bail envelope.

set -uo pipefail
# #576: neutralise `refs/replace` for EVERY git call in this process. A replacement
# object can substitute the commit or tree a diff resolves, so annotating only the
# canonical marker hash would leave merge-base resolution, the exclusion re-verify and
# the pinned-blob reads still honouring replacements. (The per-call
# `GIT_NO_REPLACE_OBJECTS=1` on the grind-trailer reads below predates this and is now
# redundant, but harmless — left in place rather than widening this diff.)
export GIT_NO_REPLACE_OBJECTS=1
# #576: put the system directories FIRST so security-critical tools resolve to the real
# binaries. Privileged mode stops exported FUNCTIONS from being imported, but it leaves
# PATH alone — and PATH is repo-injectable the same way env is (#325 / ADR 0016). A
# planted `git` earlier in PATH could emit benign reviewer-facing output while
# delegating the canonical hash to the real git, minting a marker the fixed-PATH gate
# then accepts for content nobody reviewed.
#
# Prepending rather than replacing is deliberate: the review CLI (codex/agy) and
# the SAST tools legitimately live elsewhere, and pinning PATH outright would break
# their resolution — including the PATH stubs the test fixtures rely on. Prepending is
# enough for the tools that matter here, because /usr/bin and /bin are the ones a
# planted git/sha256sum/od/stat/cat would have to beat.
PATH="/usr/bin:/bin:$PATH"
export PATH

# #576: drop INHERITED SHELL FUNCTIONS that could shadow the primitives this file's
# integrity checks are built on. Exported functions travel through the environment —
# the same repo-injectable channel #325 / ADR 0016 closed for env vars — and in bash a
# function beats both a builtin and a PATH binary. Measured: with `sha256sum` and
# `command` exported as functions, `command -v sha256sum` returned the forged function's
# output; after this unset it returned the real /sbin/sha256sum. A forged hash utility
# emits one constant digest for every diff and defeats marker binding outright; a forged
# `od` makes the exclusion pin challenge predictable. `command` is listed first because
# it is itself shadowable, which is why prefixing calls with it is not sufficient alone.
#
# BE PRECISE ABOUT WHAT THIS DOES NOT COVER. `unset` is a special builtin, but bash
# outside POSIX mode still resolves a function of that name first — measured: with
# `unset`, `set` and `builtin` all exported as functions, this line silently does
# nothing, and `set -o posix` / `builtin unset` are defeated the same way. So this is a
# first line of defence against the ordinary case, NOT a boundary.
#
# The boundary is the launcher. The gates run under hooks/gate-scripts/lib/
# contained-launch.sh, which re-execs through `/usr/bin/env -i` and documents this exact
# class (`BASH_FUNC_exec%%=() { … }` overriding the `exec` builtin) — an absolute path
# cannot be a function name, so that hop is unshadowable and strips every BASH_FUNC_*
# before the gate starts. A caller who can additionally forge `unset` in THIS script's
# environment is the process that launched it and could replace the script outright,
# which no in-script check can answer.
unset -f command git sha256sum shasum od tr cut wc cp mktemp readlink stat awk grep sed 2>/dev/null || true


emit_bootstrap_bail() {
    local category="${1:-judgment}"
    local reason="${2:-dispatcher-commit-block bootstrap failure}"

    jq -nc --arg c "$category" --arg r "$reason" \
        '{bail_category: $c, bail_reason: $r}'
    exit 1
}

# Required env var check must run before sourcing helpers from
# CLAUDE_PLUGIN_ROOT, because the missing-env contract itself is testable.
# Accept either BUSDRIVER_PLUGIN_ROOT or CLAUDE_PLUGIN_ROOT (the latter is the default)
_PLUGIN_ROOT="${BUSDRIVER_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-}}"
for var in WORKTREE_DIR PR_NUMBER RESULT_STATUS RESULT_FIXES; do
    if [ -z "${!var:-}" ]; then
        emit_bootstrap_bail "env" "dispatcher-commit-block: missing required env var $var"
    fi
done

if [ -z "$_PLUGIN_ROOT" ]; then
    emit_bootstrap_bail "env" "dispatcher-commit-block: missing PLUGIN_ROOT (set BUSDRIVER_PLUGIN_ROOT or CLAUDE_PLUGIN_ROOT)"
fi

# PR_NUMBER is interpolated into the Grind-PR: trailer (Step 7) that
# scripts/grind-pr-commits.sh later scans for with a BRE, so shape-check it here
# rather than only for non-emptiness. Leading zeros are rejected, not merely
# non-digits: "0617" would stamp a trailer that a later "617" scan silently
# misses - an under-count with no error, which is the inert-gate failure Rail A
# exists to end (ADR 0036).
case "$PR_NUMBER" in
    ''|*[!0-9]*|0*)
        emit_bootstrap_bail "env" "dispatcher-commit-block: PR_NUMBER must match ^[1-9][0-9]*\$, got '$PR_NUMBER'"
        ;;
esac

# Resolve script lib paths.
SCRIPT_LIB="${_PLUGIN_ROOT}/scripts/lib"
# shellcheck source=/dev/null
. "$SCRIPT_LIB/bail-envelope.sh" || \
    emit_bootstrap_bail "env" "dispatcher-commit-block: failed to source bail-envelope.sh"
# shellcheck source=/dev/null
. "$SCRIPT_LIB/staged-diff-hash.sh" || \
    emit_bail "env" "dispatcher-commit-block: failed to source staged-diff-hash.sh"

# shellcheck source=/dev/null
. "$SCRIPT_LIB/dispatcher-proc-state.sh" || \
    emit_bail "env" "dispatcher-commit-block: failed to source dispatcher-proc-state.sh"

# shellcheck source=/dev/null
. "$SCRIPT_LIB/exclusion-integrity.sh" || \
    emit_bail "env" "dispatcher-commit-block: failed to source exclusion-integrity.sh"

# shellcheck source=/dev/null
. "$SCRIPT_LIB/push-failure-classify.sh" || \
    emit_bail "env" "dispatcher-commit-block: failed to source push-failure-classify.sh"

# shellcheck source=/dev/null
. "$SCRIPT_LIB/push-dest-id.sh" || \
    emit_bail "env" "dispatcher-commit-block: failed to source push-dest-id.sh"

# #890: the ONE PR_HEAD_* validation site. Runs on every invocation (including the
# in-script clean-index / #668 branch), before routing, Litmus and any review-lock
# mutation. pin_repo_id is host/owner/name from GitHub's PR object (Step 0's
# pr-head-identity.sh), never origin config; nothing re-reads PR_HEAD_* later.
pin_repo_id=$(_bd890_pr_identity_from_env) || \
    emit_bail "env" "dispatcher-commit-block: missing/malformed PR_HEAD_HOST/OWNER/NAME"

FETCH_PR_STATE_SCRIPT="${_PLUGIN_ROOT}/scripts/fetch-pr-state.sh"
ACK_SCRIPT="${_PLUGIN_ROOT}/scripts/ack-ledger.sh"
LITMUS_SCRIPTS="${_PLUGIN_ROOT}/skills/litmus/scripts"

# Constrain BUSDRIVER_STATE_DIR to a safe relative name with the SAME rule
# run-review-loop.sh applies to it (see its header). This is not defence in depth — it
# is agreement. If the two normalize differently, an absolute or traversal value makes
# this script classify and initialize one state file while the reviewer it invokes
# consumes another, and a leftover PR-mode state in the real `.claude` would then be
# resumed to review base...HEAD instead of the staged diff. Re-export so every path
# derived below, here and in the children, is built from the same value.
BUSDRIVER_STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
case "$BUSDRIVER_STATE_DIR" in ""|-*|/*|*..*|*[!a-zA-Z0-9._/-]*) BUSDRIVER_STATE_DIR=".claude" ;; esac
export BUSDRIVER_STATE_DIR
LITMUS_STATE_FILE="${BUSDRIVER_STATE_DIR}/litmus-state.md"

cd "$WORKTREE_DIR" || \
    emit_bail "env" "dispatcher-commit-block: cd to WORKTREE_DIR ($WORKTREE_DIR) failed"

# Single authoritative list of bots whose ack-ledger entries the dispatcher gates on.
# Referenced by both the wait-round path and the post-push synthesis (Step 12).
# cursor (Bugbot) and devin-ai-integration are DROPPED from the registry
# (ADR 0035; cursor half restored by ADR 0047 after ADR 0041's Ultra every-push
# premise was withdrawn): Bugbot is disabled on the Cursor dashboard so Auto can
# keep the shared usage pool, and busdriver Aug 2026 measurement showed ~80% of
# Bugbot findings already same-file with Codex when Codex posted. Without
# every-push re-review, gating it again would reintroduce stranded clean acks
# (ADR 0027). The Case-4 whitelist stays deleted. ADR 0058 replaces Cubic,
# CodeRabbit and Greptile with Kodus (kody-ai, ack Tier K, compulsory — it never
# reads `none`; the ADR 0064 unlicensed-Cursor waiver reads `skipped-unlicensed`);
# Kody + Codex are the gated load.
REGISTERED_ACK_BOTS=(kody-ai)

# Pre-dispatch baseline guard (NO_WORKTREE mode only).
# Parent dispatcher must ensure `git diff --cached --quiet` before worker
# dispatch. This defense-in-depth check rejects any known pre-dispatch staged
# paths because the shared index cannot attribute them to worker intent.
if [ "${NO_WORKTREE:-0}" = "1" ]; then
    if [ -n "${PRE_DISPATCH_BASELINE:-}" ]; then
        baseline_count=$(printf '%s' "$PRE_DISPATCH_BASELINE" | jq -r 'length' 2>/dev/null || echo invalid)
        case "$baseline_count" in
            ''|*[!0-9]*)
                emit_bail "judgment" "no-worktree mode received invalid PRE_DISPATCH_BASELINE JSON"
                ;;
        esac

        if [ "$baseline_count" -gt 0 ]; then
            emit_bail "judgment" "no-worktree mode requires clean index before worker dispatch; baseline had $baseline_count staged paths"
        fi
    fi
fi

# --- Routing: RESULT_STATUS validation + non-fix-round shortcuts ---
# Known Residual #4 — the script is the single defensive entry point.
# SKILL.md routes fix-rounds and wait-rounds (needs_more) here, but the
# script must self-validate: bail on unknown statuses, pass-through on
# clean (worker acks authoritative, no recompute), refresh acks only on
# wait-rounds (needs_more + clean index).
emit_success_no_commit() {
    # $1 = acks ledger, $2 = ack-tier map, $3 = codex ack, $4 = commit SHA to
    # report (default "none" — the wait-round/clean contract). Callers pass all
    # explicitly.
    # The CLEAN pass-through caller passes the worker's RESULT_ACK_TIERS verbatim
    # so a valid bodyless-ack exemption (e.g. codescene-delta-analysis=D) survives to
    # the dispatcher's Invariant 3. The WAIT-ROUND caller passes the all-`none`
    # default because it REFRESHES acks via the ack-ledger and the worker's tier
    # snapshot would be stale against those refreshed acks (fail-CLOSED). Erasing
    # tiers on the clean path would fail-closed-bail Invariant 3 on a legitimate
    # bodyless ack — the regression this split fixes. See ADR 0001.
    # $3 = codex ack: WAIT-ROUND callers pass freshly-computed value; CLEAN
    # pass-through passes RESULT_CODEX_ACK from the worker (worker is authoritative
    # on the clean path). Defaults to "none" when absent (backward-compat).
    # $4 = commit SHA (#668): the WAIT-ROUND caller passes the real SHA when the
    # round's fix already landed before this invocation (see the needs_more
    # branch); everything else defaults to "none".
    local _acks="$1"
    local _tiers="$2"
    local _codex_ack="${3:-none}"
    local _sha="${4:-none}"
    jq -nc --arg sha "$_sha" --arg acks "$_acks" --arg tiers "$_tiers" --arg codex_ack "$_codex_ack" \
        '{status:"success", result_commit_sha:$sha, result_reviewer_acks:$acks, result_ack_tiers:$tiers, result_codex_ack:$codex_ack}' || \
        emit_bail "env" "dispatcher-commit-block: emit_success_no_commit jq call failed (jq binary missing or OOM)"
    exit 0
}

case "$RESULT_STATUS" in
    clean)
        # Guard #2 from SKILL.md: clean + staged changes → BAIL judgment
        # ("orphaned staged changes on clean round"). A worker that declared
        # clean while leaving staged files would silently drop those changes
        # if we proceeded to merge without committing them.
        if ! git diff --cached --quiet 2>/dev/null; then
            emit_bail "judgment" "worker declared clean but staged changes exist (orphaned staged changes on clean round); dispatcher cannot merge with uncommitted work"
        fi
        # Fail-closed: require the worker to provide acks on the clean path.
        # Synthesising all-"none" defaults here would bypass stale-ack
        # protection — a worker that omitted RESULT_REVIEWER_ACKS while
        # declaring clean would appear to have no stale bots.
        if [ -z "${RESULT_REVIEWER_ACKS:-}" ]; then
            emit_bail "judgment" "RESULT_STATUS=clean requires RESULT_REVIEWER_ACKS from worker; worker omitted the tag"
        fi
        # ADR 0058 Decision 7: Tier K never emits `none`, so kody-ai=none on a
        # clean envelope can only be the worker's unrefreshed default. The ADR 0064
        # waiver token `kody-ai=skipped-unlicensed` passes through unchanged here:
        # completion re-runs the ledger itself and is the authority on it.
        case ",${RESULT_REVIEWER_ACKS}," in
            *,kody-ai=none,*)
                emit_bail "judgment" "RESULT_STATUS=clean but RESULT_REVIEWER_ACKS carries kody-ai=none; Kody is compulsory and never reads none, so the worker's ledger was not refreshed" ;;
        esac
        # Clean pass-through: preserve the worker's RESULT_ACK_TIERS and
        # RESULT_CODEX_ACK (acks are the worker's, never refreshed here, so the
        # tier map and codex ack are consistent with them — a valid D/E exemption
        # must survive). Fall back to all-`none` tiers / "none" codex only when
        # the worker omitted the tags (fail-CLOSED, pre-ADR-0001 strict).
        emit_success_no_commit "$RESULT_REVIEWER_ACKS" \
            "${RESULT_ACK_TIERS:-kody-ai=none}" \
            "${RESULT_CODEX_ACK:-none}"
        ;;
    needs_more)
        _cached_exit=0
        git diff --cached --quiet 2>/dev/null || _cached_exit=$?
        if [ "$_cached_exit" -gt 1 ]; then
            emit_bail "env" "git diff --cached failed (exit $_cached_exit); cannot determine staged-index state"
        fi
        if [ "$_cached_exit" -ne 0 ]; then
            # Guard #1 from SKILL.md: needs_more + staged + RESULT_FIXES empty
            # → BAIL judgment ("inconsistent worker state"). The "none" sentinel
            # is the documented absence marker; treat it and whitespace-only as
            # empty rather than later committing a body with literal text "none".
            _fixes_stripped=$(printf '%s' "${RESULT_FIXES:-}" | tr -d '[:space:]')
            if [ "$_fixes_stripped" = "none" ] || [ -z "$_fixes_stripped" ]; then
                emit_bail "judgment" "needs_more with staged changes but RESULT_FIXES is empty or 'none' (inconsistent worker state)"
            fi
        fi
        if [ "$_cached_exit" -eq 0 ]; then
            # shellcheck disable=SC1090
            if ! . "$FETCH_PR_STATE_SCRIPT" "$PR_NUMBER" 2>/dev/null \
                || [[ "${FETCH_OK:-0}" != "1" ]]; then
                # A named fix may already have landed (#668 below), and only the fetch can
                # tell. A plain wait-round just reads stale, as a fix-round does after its push.
                _fixes_stripped=$(printf '%s' "${RESULT_FIXES:-}" | tr -d '[:space:]')
                if [[ -n "$_fixes_stripped" && "$_fixes_stripped" != "none" ]]; then
                    emit_bail "env" "wait-round: post-push GitHub-state fetch failed; cannot tell whether the named fix landed"
                fi
                printf 'warning: wait-round GitHub-state fetch failed; degrading to stale acks\n' >&2
                FETCH_OK=0
            fi
            # Acks count only for the local HEAD (a push can land meanwhile, or gh can
            # point at another repository): FETCH_OK=0 makes ack-ledger.sh read stale.
            _local_head=$(git rev-parse HEAD 2>/dev/null) || _local_head=""
            if [[ -z "$_local_head" || "${HEAD_FULL_SHA:-}" != "$_local_head" ]]; then FETCH_OK=0; fi
            export FETCH_OK ALL_THREADS ALL_REVIEWS ALL_COMMENTS ALL_CHECK_RUNS ALL_STATUSES \
                ALL_REACTIONS HEAD_COMMITTED_DATE HEAD_PUSH_DATE HEAD_CHECKS_DATE HEAD_SHA HEAD_FULL_SHA THREADS_FETCHED_AT
            wait_entries=()
            tier_entries=()
            for bot in "${REGISTERED_ACK_BOTS[@]}"; do
                # ACK_EMIT_TIER=1: HEAD-ack returns "<sha>:<tier>"; none/stale unchanged.
                # Compute tiers from the SAME ack-ledger pass as the acks so they are
                # consistent — a Tier-D cubic ack is immediately paired with tier=D,
                # allowing Invariant 3's bodyless-ack exemption on wait-rounds where
                # cubic has no Source-2/3/4 body to enumerate (cubic=0/0:none ledger).
                raw=$(ACK_EMIT_TIER=1 bash "$ACK_SCRIPT" "$bot" 2>/dev/null || echo "stale")
                ack="${raw%%:*}"
                case "$raw" in
                    *:*) tier="${raw##*:}" ;;
                    *)   tier="none"       ;;
                esac
                wait_entries+=("${bot}=${ack}")
                tier_entries+=("${bot}=${tier}")
            done
            # Codex ack (Tier F) — computed from the same fetch pass so it reflects
            # the post-push state. ack-ledger.sh reads ALL_REACTIONS / HEAD_COMMITTED_DATE /
            # HEAD_PUSH_DATE which fetch-pr-state.sh already exported above.
            # Fail-CLOSED to `stale` (not `none`) on ack-ledger failure: a helper-
            # resolution or runtime error must not masquerade as a non-gating Codex
            # state, which would let `clean` ship past an unverified Codex signal.
            # Matches the registered-bot `|| echo "stale"` fallback above.
            wait_codex_raw=$(bash "$ACK_SCRIPT" chatgpt-codex-connector 2>/dev/null || echo "stale")
            wait_codex_ack="${wait_codex_raw%%:*}"
            # #668: a clean index is a wait-round, for which the worker reports
            # RESULT_FIXES as "none". With a fix named there and the checks below
            # met, it means the round's fix ALREADY LANDED before
            # this invocation — the lost-envelope re-invocation shape, where a
            # first invocation committed and pushed the fix (Grind-PR trailer
            # stamped) but its envelope was never parsed, so the dispatcher
            # re-invoked and found the index consumed. Reporting "none" then
            # mislabels the round as a wait-round, and the dispatcher classifies
            # rounds by result_commit_sha: fix_round stays 0 and the --max-fix
            # budget can never exhaust. So when RESULT_FIXES names a fix and
            # HEAD carries the Grind-PR trailer for this PR, report the LANDED
            # SHA instead of "none". (Fail-closed direction: a false positive
            # here over-counts fix_round and bails earlier, never later.)
            _report_sha="none"
            _fixes_stripped=$(printf '%s' "${RESULT_FIXES:-}" | tr -d '[:space:]')
            if [[ -n "$_fixes_stripped" && "$_fixes_stripped" != "none" ]]; then
                # #668: a re-invoked fix-round (index consumed by the landed
                # fix) must report the pushed commit, not "none" — the
                # dispatcher classifies rounds by result_commit_sha, so "none"
                # here starves the --max-fix budget. The predicate mirrors
                # Step 10a's FULL trailer validation (rev-list prefilter AND
                # the parsed-trailer block check, byte-for-byte the reader's
                # contract) so a hook-mangled trailer is never treated as
                # landed, and requires HEAD == origin/<branch> so a local-only
                # commit (Step-11 push failure) never counts as pushed. Git
                # read failures bail fail-closed: emitting "none" on a read
                # error would recreate the under-count this guards against.
                _landed_sha="none"
                _grind_rc=0
                _grind_match=""
                # Pin HEAD ONCE: the three predicates below (message prefilter,
                # parsed-trailer block, pushed-state comparison) must all refer
                # to the SAME commit — independent rev-parse calls could each
                # resolve a different HEAD if another process advances it
                # mid-check, attributing the wrong commit to this round.
                _round_head=""
                _round_head=$(git rev-parse HEAD 2>/dev/null) || _grind_rc=$?
                if [[ "$_grind_rc" != "0" ]]; then
                    emit_bail "env" "wait-round: git rev-parse HEAD failed (rc=$_grind_rc) while checking whether the fix landed; refusing to classify the round"
                fi
                _grind_match=$(GIT_NO_REPLACE_OBJECTS=1 git rev-list --no-walk --grep="^Grind-PR: ${PR_NUMBER}\$" "$_round_head" 2>/dev/null) || _grind_rc=$?
                if [[ "$_grind_rc" != "0" ]]; then
                    emit_bail "env" "wait-round: git rev-list failed (rc=$_grind_rc) while checking whether the fix landed; refusing to classify the round"
                fi
                if [[ -n "$_grind_match" ]]; then
                    _grind_block=""
                    _grind_block=$(GIT_NO_REPLACE_OBJECTS=1 git -c trailer.separators=':' log -1 --format='%(trailers)' "$_round_head" 2>/dev/null) || _grind_rc=$?
                    if [[ "$_grind_rc" != "0" ]]; then
                        emit_bail "env" "wait-round: git trailer read failed (rc=$_grind_rc) while checking whether the fix landed; refusing to classify the round"
                    fi
                    case $'\n'"$_grind_block"$'\n' in
                        *$'\n'"Grind-PR: ${PR_NUMBER}"$'\n'*)
                            # Pushed check against the PR's ACTUAL head on
                            # GitHub — HEAD_FULL_SHA (full OID, from the fetch
                            # above) is the authoritative pushed state, immune
                            # to remote.pushDefault / push.default config that
                            # can make a bare `git push` target somewhere other
                            # than @{u} or origin/<branch>. Full-OID compare:
                            # an 8-char prefix could collide with an unrelated
                            # local-only commit.
                            # Round binding: the landed commit must NOT be the
                            # PRIOR_COMMIT_SHA the dispatcher already recorded
                            # for the last round — if it is, this is a LATER
                            # clean round still sitting on the previous fix,
                            # and reporting it again would double-count
                            # fix_round and exhaust --max-fix prematurely.
                            # (The re-invoked round's fix is by construction a
                            # different commit than the last reported one.)
                            if [[ -n "$HEAD_FULL_SHA" \
                                  && "$_round_head" = "$HEAD_FULL_SHA" \
                                  && "$_round_head" != "${PRIOR_COMMIT_SHA:-none}" ]]; then
                                _landed_sha="$_round_head"
                            fi
                            ;;
                    esac
                fi
                _report_sha="$_landed_sha"
            fi
            # Wait-round: acks, tiers, and codex_ack are all FRESHLY computed from the same
            # ack-ledger pass, so they are mutually consistent. Pass the fresh
            # tiers so Invariant 3's D/E bodyless-ack exemption can fire on
            # wait-rounds (e.g. cubic acks via check-run while other bots are
            # still stale). The worker's old tier and codex snapshots are discarded.
            emit_success_no_commit "$(IFS=,; echo "${wait_entries[*]}")" \
                "$(IFS=,; echo "${tier_entries[*]}")" \
                "$wait_codex_ack" "$_report_sha"
        fi
        ;;
    bail)
        emit_bail "judgment" "worker bail status routed through commit-block; SKILL.md should route bail directly"
        ;;
    *)
        emit_bail "judgment" "unrecognized RESULT_STATUS=${RESULT_STATUS}"
        ;;
esac

# --- #890: Pin push destination before Litmus / mutation ---
# Fail closed on detached or non-branch HEAD before Litmus init.
full_ref=$(git symbolic-ref -q HEAD) || \
    emit_bail "env" "dispatcher-commit-block: not on a branch (detached HEAD)"

case "$full_ref" in
    refs/heads/*) ;;
    *) emit_bail "env" "dispatcher-commit-block: ref '$full_ref' is not a branch" ;;
esac

git check-ref-format "$full_ref" || \
    emit_bail "env" "dispatcher-commit-block: ref '$full_ref' invalid"

# Pin ONE effective push URL. get-url is a local config read (no network, no helper,
# no URL on argv) and reports insteadOf/pushInsteadOf from every scope, inherited
# command-scope config included. Never first-of-many, never fetch-URL substitution.
# Existing transport config is neither overridden nor unset (trust assumption).
unset push_dest_id PUSH_URL   # never inherit a repo-injectable value (ADR 0016)
_rd=0; _bd890_read_one_push_url || _rd=$?
case $_rd in
    0) ;;
    1) emit_bail "env" "dispatcher-commit-block: cannot resolve origin push URL(s) (git exit $_BD890_GIT_RC) [full_ref=$full_ref]" ;;
    *) emit_bail "env" "dispatcher-commit-block: need exactly one non-blank effective push URL record (none, blank, whitespace or several); multi-dest unsupported [full_ref=$full_ref]" ;;
esac
PUSH_URL=$_BD890_ONE_URL   # never logged, never on argv
unset _rd _BD890_ONE_URL _BD890_GIT_RC
_bd890_transport_cred_ok "$PUSH_URL" || \
    emit_bail "env" "dispatcher-commit-block: origin push URL is credential-bearing or http://; use helpers/SSH agent [full_ref=$full_ref]"
_bd890_endpoint_matches_pr "$PUSH_URL" "$pin_repo_id" || \
    emit_bail "env" "dispatcher-commit-block: effective push URL is not the PR repository [full_ref=$full_ref]"
push_dest_id=$(_bd890_dest_id "$PUSH_URL") || \
    emit_bail "env" "dispatcher-commit-block: cannot derive a credential-safe push_dest_id [full_ref=$full_ref]"
push_repo_id=$pin_repo_id
case "$push_dest_id" in   # backstop glob; '@' before ':' (scp leftover user) or ':' before '@'
    *'?'*|*'#'*|*://*@*|*'@'*':'*|*':'*'@'*)
        emit_bail "env" "dispatcher-commit-block: push_dest_id still looks credential-bearing; refusing" ;;
esac
if [ -z "$push_dest_id" ] || [ -z "$push_repo_id" ]; then
    emit_bail "env" "dispatcher-commit-block: empty credential-safe push_dest_id or push_repo_id"
fi
# PUSH_URL lives until the Step 11 byte-compare.

# Run dir for per-invocation artifacts (litmus output capture, etc.).
RUN_DIR=$(mktemp -d -t dispatcher-XXXXXX) || \
    emit_bail "env" "dispatcher-commit-block: mktemp failed"
# #576: the exclusion snapshots are unlinked here too. emit_bail exits, so every bail
# taken between creating them and the explicit cleanup would otherwise leave private
# busdriver-excl-* files behind in the temp dir.
trap 'rm -rf "$RUN_DIR"; rm -f "${EXCL_POLICY_PINNED_TMP:-}" "${EXCL_LOGIC_PINNED_TMP:-}" 2>/dev/null || true' EXIT

# --- Step 1: Read RESULT_FIXES (worker's intent) ---
# RESULT_FIXES is injected by the parent dispatcher.

# --- Step 2: Snapshot worker's staged content for litmus-auto-fix detection ---
# Match the marker writer's hash form exactly (#576): the CANONICAL form, pinned
# against repo-controlled diff drivers. pre-commit-gate.sh documents why each flag
# is load-bearing; run-review-loop.sh mints with the identical expression. The
# litmus marker is validated later by re-running the same form, so all three files
# must agree — tests/test-litmus-marker-binding.sh asserts that mechanically.
PRE_LITMUS_DIFF_SHA=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none | hash_stdin) || \
    emit_bail "env" "failed to hash pre-litmus staged diff"
PRE_LITMUS_PATHS=$(git diff --cached --name-only | sort) || \
    emit_bail "env" "failed to list pre-litmus staged paths"

# --- Step 3: Initialize litmus loop ---
# run-review-loop.sh deletes litmus-state.md ONLY on PASS. Every other terminal
# status (review_findings, stall, infra_failure, setup_error) leaves the file behind
# with `active: true` — and init-review-loop.sh then refuses for EVERY active state,
# because `active: true` alone cannot tell a KILLED or PAUSED loop from a LIVE one
# (see the guard's own comment block). So a single non-PASS review wedged this script
# for every LATER invocation: the observed "litmus init-review-loop.sh failed" bail
# was never an infra failure, it was the previous round's state never being cleared
# (#569). The same leak crosses the `gh pr create` → pr-grind boundary, where the
# pre-PR gate leaves a pr-MODE file — and run-review-loop.sh lets a state-file
# review_mode OVERRIDE $LITMUS_MODE, so resuming that would silently review
# base...HEAD instead of this round's staged diff.
#
# Supply the discriminator the guard lacks: `terminal_status`. run-review-loop.sh
# deletes the state file on PASS, records a terminal_status on every non-PASS exit, and
# CLEARS the field when a run starts — so its PRESENCE proves the most recent run
# reached its end, the exact fact `active: true` cannot express. (The clear is what
# makes it trustworthy: without it a resumed loop carries the previous iteration's
# terminal_status for the whole of the next review, and a live review reads as
# finished.) Forcing on that proof is sound for this caller
# specifically: the block owns one self-contained review per invocation against a fresh
# staged diff, and a litmus FAIL ends the grind, so no iteration history is ever worth
# carrying forward.
#
# Scope note — this is a STALENESS fix, not a concurrency fix. Nothing here serializes
# against a reviewer running in the same state dir, and nothing did before either: two
# invocations that both find no state file have always both initialized. That is
# unchanged, unobserved in practice (pr-grind reviews inside its own ephemeral
# worktree, so the state dir has one writer by construction), and genuinely unclosable
# from this side — an interactive /litmus takes no lock, so real mutual exclusion needs
# run-review-loop.sh itself to participate. An earlier draft carried a pid lock and a
# pgrep probe for it; both were removed as speculative guards whose failure modes cost
# more than the race they chased. See the ADR.
#
# Rationale and the alternatives weighed: docs/adr/0033-commit-block-stale-litmus-state.md

# --- Step 3a: hold the review lock across classify-and-init ---
# Classifying the state and then acting on it is check-then-act; nothing about reading
# `terminal_status` more carefully makes the answer survive to the next line. The lock
# is what does: run-review-loop.sh takes the same one for the lifetime of a run, so
# while we hold it no review can start, resume, or clear the status we just read.
# shellcheck source=/dev/null
. "$LITMUS_SCRIPTS/lib/review-lock.sh" || \
    emit_bail "env" "dispatcher-commit-block: failed to source review-lock.sh"
# `|| LITMUS_LOCK_RC=$?`, not a bare call. errexit is off here (line 1 sets only
# `-uo pipefail`) but this script TOGGLES it mid-file, so a bare non-zero call is a
# latent hazard: move that `set -e` earlier and this acquire would abort the script
# before either bail below could emit its envelope — a silent exit where the contract
# promises JSON. The `||` form is correct under either setting.
LITMUS_LOCK_RC=0
review_lock_acquire || LITMUS_LOCK_RC=$?
if [ "$LITMUS_LOCK_RC" = "2" ]; then
    emit_bail "env" "dispatcher-commit-block: cannot use the litmus state directory $BUSDRIVER_STATE_DIR — the lock could not be created: $(review_lock_path). Inspect that path — a file or directory may already occupy it, a stale symlink may point at an unreadable target, or the directory may reject symlink creation."
fi
if [ "$LITMUS_LOCK_RC" != "0" ]; then
    emit_bail "env" "dispatcher-commit-block: the litmus review lock $(review_lock_path) is held by pid $(review_lock_owner) ($(review_lock_owner_state)). If it is running, wait; if not, that review was killed and the lock is an orphan a human must remove (reclaiming it automatically cannot be made race-free in shell — see lib/review-lock.sh)."
fi
# init-review-loop.sh takes the lock too. Export our ownership so it inherits rather
# than deadlocking against us.
review_lock_export_owner
# Extend the RUN_DIR trap rather than replacing it. review_lock_release is a no-op
# unless we still own the lock, so this cannot unlink a successor's.
# The release is CONDITIONAL: a signal path that could not prove the child group is
# gone sets LITMUS_LOCK_UNSAFE_TO_RELEASE, and an orphan a human removes beats handing
# the next invocation a lock over a file something may still be writing.
LITMUS_LOCK_UNSAFE_TO_RELEASE=0
trap 'if [ "$LITMUS_LOCK_UNSAFE_TO_RELEASE" != "1" ]; then review_lock_release; fi; rm -rf "$RUN_DIR"' EXIT

# Every child that mutates litmus-state.md — both init calls and the reviewer — runs
# through here, backgrounded and waited on. A FOREGROUND child cannot honour the lock's
# lifetime guarantee under a signal: TERM/INT/HUP reaching this process alone fires the
# EXIT trap, dropping the lock while the child keeps writing, and the next invocation
# then acquires a lock that guards nothing. Backgrounding lets bash service the traps
# below immediately (it does so while in `wait`), so the child is stopped BEFORE the
# lock is released. Installed here, before the first such child, because covering only
# the reviewer would leave the same race open across the two init calls.
LITMUS_CHILD_PID=""
LITMUS_CHILD_PGID=""
run_locked_child() {
    local rc=0
    # `set -m` makes the child lead its OWN process group, which is what lets the
    # handler signal the whole tree. Without it, a background job in a non-interactive
    # shell shares our group, `kill -PID` reaches only the immediate shell, and its
    # descendants — codex, git, the review CLI — keep running and keep writing state
    # after the lock is gone.
    set -m
    # Close the launch/capture window with a RECORDING trap, never `trap '' SIG`.
    # An ignored signal is SIG_IGN, and SIG_IGN is INHERITED across fork+exec — the
    # child would start with TERM ignored, so the handler's kill below would do nothing
    # and the child would run to natural completion while we blocked waiting for it.
    # A trap bound to a COMMAND is reset to SIG_DFL in the child, so the child stays
    # killable; the flag then lets us react the moment the pid is known.
    LITMUS_PENDING_SIGNAL=""
    trap 'LITMUS_PENDING_SIGNAL=TERM' TERM
    trap 'LITMUS_PENDING_SIGNAL=INT' INT
    trap 'LITMUS_PENDING_SIGNAL=HUP' HUP
    "$@" &
    LITMUS_CHILD_PID=$!
    # `set -m` USUALLY makes the child a process-group leader, but verify rather than
    # assume: where it does not, every group-based operation below degrades to a no-op
    # that looks like success. Empty means "no group — use the bare pid".
    #
    # Residual, stated rather than papered over: on the bare-pid path we can stop the
    # direct child but cannot reach its descendants, so a grandchild may outlive the
    # dispatcher. That path is now reached ONLY when the kernel says no such group
    # exists — not when a helper binary happens to be missing — so it is as narrow as
    # this layer can make it. It is untestable here because this platform always does
    # give the child its own group, so it is documented rather than covered.
    # Probe with the SAME primitive the handler will use, not with `ps`. Asking `ps`
    # adds a dependency that can be absent or denied in a container — and when it is,
    # the answer degrades to "no group", silently dropping back to a bare-pid kill that
    # cannot reach descendants. `kill -0 -PID` asks the kernel the exact question that
    # matters: does a process group with this id exist and may we signal it? Signal 0
    # checks existence and permission without delivering anything.
    if kill -0 -"$LITMUS_CHILD_PID" 2>/dev/null; then
        LITMUS_CHILD_PGID="$LITMUS_CHILD_PID"
    else
        LITMUS_CHILD_PGID=""
    fi
    trap '_dispatcher_signal_exit TERM' TERM
    trap '_dispatcher_signal_exit INT' INT
    trap '_dispatcher_signal_exit HUP' HUP
    set +m
    if [ -n "$LITMUS_PENDING_SIGNAL" ]; then
        _dispatcher_signal_exit "$LITMUS_PENDING_SIGNAL"
    fi
    wait "$LITMUS_CHILD_PID" || rc=$?
    LITMUS_CHILD_PID=""
    return "$rc"
}
# Poll a direct child until it exits or becomes a zombie we can reap. Uses wait only
# once the child is provably not running — blocking wait on a TERM-ignoring child would
# wedge the lock forever.
_dispatcher_await_child_dead() {
    local _limit="$1" _i=0
    while [ -n "${LITMUS_CHILD_PID:-}" ]; do
        if ! _dispatcher_pid_alive "$LITMUS_CHILD_PID"; then
            wait "$LITMUS_CHILD_PID" 2>/dev/null || true
            return 0
        fi
        _i=$((_i + 1))
        [ "$_i" -ge "$_limit" ] && return 1
        sleep 0.1
    done
    return 0
}

# Poll a process-group target ("-pgid") until the kernel reports it gone. Reap the
# known direct child once it is exited/zombie so zombie-only groups can drain.
# Returns 1 if the group still exists after $2 tenth-of-a-second ticks.
_dispatcher_await_dead() {
    local _target="$1" _limit="$2" _i=0
    while kill -0 "$_target" 2>/dev/null; do
        if [ -n "${LITMUS_CHILD_PID:-}" ] && ! _dispatcher_pid_alive "$LITMUS_CHILD_PID"; then
            wait "$LITMUS_CHILD_PID" 2>/dev/null || true
            LITMUS_CHILD_PID=""
        fi
        _i=$((_i + 1))
        [ "$_i" -ge "$_limit" ] && return 1
        sleep 0.1
    done
    return 0
}

_dispatcher_signal_exit() {
    # Conventional 128+signo, not a blanket 143: reporting Ctrl-C and HUP as SIGTERM
    # misleads whoever reads the exit status.
    local _sig="${1:-TERM}" _target _child_was_alive=0
    if [ -n "$LITMUS_CHILD_PID" ]; then
        # Snapshot liveness BEFORE signalling: afterwards every child looks dead, and
        # "was there anything to lose" is the question the no-group branch below needs
        # answered.
        # Deliberately `kill -0`, NOT _dispatcher_pid_alive. This snapshot does not ask
        # "can we reap the child" — it asks "was there a tree that could still be
        # writing", which is what the no-group branch below decides the lock on. A
        # zombie child is exactly the dangerous answer there: the child is gone, so its
        # descendants are orphaned AND unreachable without a group, yet may still be
        # writing litmus-state.md. Zombie-awareness is only sound for the reap decision;
        # applying it here would drop the lock on that case and fail OPEN.
        kill -0 "$LITMUS_CHILD_PID" 2>/dev/null && _child_was_alive=1
        # Signal the whole group when we actually HAVE one. LITMUS_CHILD_PGID is set
        # only after confirming `set -m` gave the child its own group — assuming it did
        # is how both the kill and the liveness poll become silent no-ops: `kill -0
        # -PID` against a non-group fails instantly, which reads as "already dead".
        if [ -n "$LITMUS_CHILD_PGID" ]; then
            _target="-$LITMUS_CHILD_PGID"
        else
            _target="$LITMUS_CHILD_PID"
        fi
        kill -TERM "$_target" 2>/dev/null || true
        if [ -n "$LITMUS_CHILD_PGID" ]; then
            if ! _dispatcher_await_dead "$_target" 20; then
                # kill(2) only QUEUES a signal; a descendant can still be completing a
                # state-file write, which is exactly what the lock excludes.
                kill -KILL "$_target" 2>/dev/null || true
                if ! _dispatcher_await_dead "$_target" 50; then
                    # Unkillable (uninterruptible sleep, or a pid we cannot signal). We
                    # cannot prove nothing is writing, so do NOT drop the lock: an orphan a
                    # human removes is the fail-CLOSED outcome, and the block message
                    # already names that remedy.
                    LITMUS_LOCK_UNSAFE_TO_RELEASE=1
                fi
            fi
        elif ! _dispatcher_await_child_dead 20; then
            kill -KILL "$_target" 2>/dev/null || true
            if ! _dispatcher_await_child_dead 50; then
                LITMUS_LOCK_UNSAFE_TO_RELEASE=1
            fi
        fi
        if [ -z "$LITMUS_CHILD_PGID" ] && [ "$_child_was_alive" = "1" ]; then
            # No group AND the child was still running when the signal landed: we can
            # stop the child, but its descendants are unreachable from here and may
            # still be writing litmus-state.md — the concurrent-writer race the lock
            # exists to exclude. Hold the lock and let a human clear it; proving the
            # child dead is NOT proving the tree dead.
            #
            # The liveness half matters as much as the group half. An empty PGID also
            # means "the child had already exited when we probed", and flagging THAT
            # would strand a permanent orphan lock over a run that finished cleanly —
            # turning a successful round into a wedge.
            LITMUS_LOCK_UNSAFE_TO_RELEASE=1
        fi
        # Reap ONLY once it is provably gone (exited or zombie). `wait` on a live
        # TERM-ignoring child blocks forever, and the dispatcher would then hold the
        # lock indefinitely — a worse failure than the race this handler exists to
        # prevent.
        if [ -n "$LITMUS_CHILD_PID" ] && ! _dispatcher_pid_alive "$LITMUS_CHILD_PID"; then
            wait "$LITMUS_CHILD_PID" 2>/dev/null || true
        fi
    fi
    # The EXIT trap fires after this — and frees the lock unless the group could not be
    # confirmed dead, which is the one case where holding it is correct.
    case "$_sig" in
        INT) exit 130 ;;
        HUP) exit 129 ;;
        *)   exit 143 ;;
    esac
}
trap '_dispatcher_signal_exit TERM' TERM
trap '_dispatcher_signal_exit INT' INT
trap '_dispatcher_signal_exit HUP' HUP

# --- Step 3b: try the ORDINARY init first ---
# --force is only ever needed to get past init-review-loop.sh's active-state guard, so
# reach for it only once that guard has actually fired. With no state file, or a
# completed one, the plain call succeeds and this round never carries the force's
# overwrite risk at all. That keeps the widened window — where --force overrides a
# refusal the plain call would have honoured — off the common path entirely.
# shellcheck disable=SC2310  # set -e suspension is intended: the else branch below
# handles the failure explicitly, which is the whole point of testing the call here.
if run_locked_child /bin/bash -p "$LITMUS_SCRIPTS/init-review-loop.sh" >"$RUN_DIR/init.out" 2>&1; then
    LITMUS_INIT_DONE=1
else
    LITMUS_INIT_DONE=0
fi

# --- Step 3c: force only against a state file that PROVES a run reached its end ---
# An absent terminal_status means one of three things, all of which must NOT be forced:
# a review running right now, an interactive /litmus that has run init-review-loop.sh
# and not yet started the loop, or a run killed before it could record its outcome.
# They are indistinguishable without a clock, and forcing would erase a review somebody
# is running or is about to — a regression, since refusing on `active: true` did protect
# those, however bluntly. So refuse too, but say which remedy applies. The
# FAIL → terminal_status: review_findings case — every occurrence observed in #569 —
# stays fully automatic.
if [ "$LITMUS_INIT_DONE" != "1" ]; then
    STATE_ACTIVE=""
    STATE_TERMINAL=""
    if [ -f "$LITMUS_STATE_FILE" ]; then
        # Anchor the value to the END of the line. The previous expressions ended in
        # `.*$`, which SWALLOWED trailing content: `terminal_status: "review_findings"x`
        # parsed as the recognized value `review_findings`, and `active: "true"x` as
        # `true` — malformed state authorizing --force, the exact opposite of the
        # fail-closed rule this classification exists to enforce. `sed -n …p` emits
        # nothing when the line does not match exactly, so garbage now yields an empty
        # value, which no allowlist accepts and no active check reads as true.
        # Two BALANCED alternatives per field — quoted or bare — never `"?…"?`, whose
        # independently optional quotes accept `active: "true` and
        # `terminal_status: review_findings"`. Those are malformed by construction, and
        # a parser that resolves them to `true` / `review_findings` authorizes --force
        # on exactly the input the fail-closed rule exists to reject.
        # Select the last DECLARATION, then validate it — not the last line that
        # happens to validate. `sed -n …p` emits only matches, so filtering first and
        # taking the tail silently skips a malformed duplicate and resurrects an
        # earlier valid value: given `active: true` followed by `active: "true"JUNK`,
        # the garbage line is the one in effect under last-key-wins, yet the old order
        # returned `true` and authorized --force. Pick the line by KEY, validate that
        # one, and let a malformed final declaration resolve to empty.
        #
        # KNOWN DISAGREEMENT (tracked, not fixed here — see the linked issue): this
        # last-key-wins + strict-validate read can disagree with
        # validation.sh's get_yaml_value(), which init-review-loop.sh calls to decide
        # whether to refuse — get_yaml_value takes the FIRST `^active:` match with NO
        # format validation (naive `tr -d '"'` quote-stripping). Given a duplicated
        # `active: true` followed by a later, differently-valued `active: false`, or a
        # first line malformed in a way get_yaml_value's lenient stripping still
        # resolves to "true"/"false", the two readers can reach different verdicts
        # about whether the prior run was active — and this classifier's bail message
        # can then misdescribe why init-review-loop.sh actually refused. Reconciling
        # the two exactly requires either hardening get_yaml_value with the same
        # strict validation this block applies (a shared-library change touching every
        # get_yaml_value caller) or teaching this block to replicate get_yaml_value's
        # specific leniency — both larger than a one-line parity fix, and getting it
        # wrong risks the opposite regression (test_aj_trailing_garbage_is_not_valid_state
        # exists specifically to pin the last-key-wins + strict-validate contract).
        STATE_ACTIVE_LINE=$(grep -E '^active:' "$LITMUS_STATE_FILE" 2>/dev/null | tail -n 1 || true)
        STATE_TERMINAL_LINE=$(grep -E '^terminal_status:' "$LITMUS_STATE_FILE" 2>/dev/null | tail -n 1 || true)
        STATE_ACTIVE=$(printf '%s\n' "$STATE_ACTIVE_LINE" | sed -nE \
            -e 's/^active:[[:space:]]*(true|false)[[:space:]]*$/\1/p' \
            -e 's/^active:[[:space:]]*"(true|false)"[[:space:]]*$/\1/p' || true)
        STATE_TERMINAL=$(printf '%s\n' "$STATE_TERMINAL_LINE" | sed -nE \
            -e 's/^terminal_status:[[:space:]]*([a-z_]+)[[:space:]]*$/\1/p' \
            -e 's/^terminal_status:[[:space:]]*"([a-z_]+)"[[:space:]]*$/\1/p' || true)
        # #847: same strict read for the mode. No review_mode line is a commit-mode state
        # (the runner's default); a present but malformed one resolves to empty.
        # A DUPLICATED declaration is refused outright rather than resolved: init reads the
        # FIRST (get_yaml_value is head -1) and this block the LAST, so `pr` then `commit`
        # would let init refuse retirement while this authorized a force that discards the
        # PR cycle's findings and counter. Not fixed by switching this read to head -1 —
        # that diverges from the sibling active/terminal reads whose last-key-wins contract
        # test_aj pins. Empty is the not-commit value, so the guard below refuses.
        STATE_MODE_LINE=$(grep -E '^review_mode:' "$LITMUS_STATE_FILE" 2>/dev/null | tail -n 1 || true)
        STATE_MODE_COUNT=$(grep -cE '^review_mode:' "$LITMUS_STATE_FILE" 2>/dev/null || true)
        STATE_MODE=commit
        if [ "${STATE_MODE_COUNT:-0}" -gt 1 ]; then
            STATE_MODE=""
        elif [ -n "$STATE_MODE_LINE" ]; then
            STATE_MODE=$(printf '%s\n' "$STATE_MODE_LINE" | sed -nE \
                -e 's/^review_mode:[[:space:]]*(pr|commit)[[:space:]]*$/\1/p' \
                -e 's/^review_mode:[[:space:]]*"(pr|commit)"[[:space:]]*$/\1/p' || true)
        fi
    fi
    # Match the VALUE against run-review-loop.sh's own allowlist, not merely the
    # presence of a `terminal_status:` line. An empty, null, unknown, or malformed
    # value is not evidence a run finished — treating any such line as proof would let
    # corrupted state authorize a force, which is a fail-OPEN on the one check standing
    # between this script and overwriting a live review.
    case "$STATE_TERMINAL" in
        review_findings|stall|max_iterations|infra_failure|setup_error|too_large|pr_branch_cap)
            STATE_FINISHED=1
            ;;
        *)
            STATE_FINISHED=0
            ;;
    esac
    # Force ONLY on the one refusal --force is the documented answer to: an active
    # state that provably finished. Every other reason the plain init can fail — not a
    # git repo, bad arguments, an unwritable state dir, an inactive or unreadable file
    # — has nothing to do with the active-state guard, and forcing there would paper
    # over the real error with an unrelated remedy. Bail and say what the state looked
    # like instead.
    # #847: a settled state of ANOTHER mode is init-review-loop.sh's to retire, and it
    # just declined (stall, max_iterations, no identity, ...). Forcing would discard that
    # cycle's findings and counter — the reset the retirement exists to replace — so
    # bail with init's own reason. Same-mode force (#569) is unchanged.
    if [[ "$STATE_ACTIVE" == "true" && "$STATE_FINISHED" == "1" && "${STATE_MODE:-}" != "commit" ]]; then
        # A ❌ is init's own retirement refusal (review_findings only), which carries its
        # own remedy (remove the state); prescribing --force there would discard history.
        INIT_REASON=$(grep -m 1 '❌' "$RUN_DIR/init.out" 2>/dev/null || true)
        if [ -n "$INIT_REASON" ]; then
            emit_bail "judgment" "litmus state is a settled review_mode '${STATE_MODE:-}' review (terminal_status '${STATE_TERMINAL}') that init-review-loop.sh did not retire into commit mode; refusing to force-reset it. init: ${INIT_REASON:0:400}"
        fi
        # Otherwise init refused with its active-state guard, a ⚠️ line with no ❌.
        INIT_REASON=$(grep -m 1 '⚠️' "$RUN_DIR/init.out" 2>/dev/null || true)
        # #928: name the operator's recovery, in prose. --force alone leaves an active,
        # never-started commit cycle the next plain init refuses, and removing the state alone
        # is refused by the ledger; both steps together let the next round commit (test_am).
        # No new capability: init's own refusal already prints a bare --force line.
        emit_bail "judgment" "litmus state is a settled review_mode '${STATE_MODE:-}' review (terminal_status '${STATE_TERMINAL}') that init-review-loop.sh did not retire into commit mode; refusing to force-reset it. To recover (operator, only while nothing else is reviewing in ${WORKTREE_DIR}; forcing discards that cycle's findings history and counter): in ${WORKTREE_DIR}, run /bin/bash -p ${LITMUS_SCRIPTS}/init-review-loop.sh --force in commit mode (LITMUS_MODE unset, BUSDRIVER_STATE_DIR=${BUSDRIVER_STATE_DIR}), THEN remove ${WORKTREE_DIR}/${BUSDRIVER_STATE_DIR}/litmus-state.md — --force alone leaves a cycle the next round refuses — then re-run the round. init: ${INIT_REASON:0:400}"
    elif [[ "$STATE_ACTIVE" == "true" && "$STATE_FINISHED" == "1" ]]; then
        # shellcheck disable=SC2310  # intended: the `||` arm emits the bail explicitly.
        run_locked_child /bin/bash -p "$LITMUS_SCRIPTS/init-review-loop.sh" --force >/dev/null 2>&1 || \
            emit_bail "judgment" "litmus init-review-loop.sh --force failed on a state that reported terminal_status '${STATE_TERMINAL}'"
    elif [[ "$STATE_ACTIVE" == "true" ]]; then
        emit_bail "judgment" "litmus state is active with no recognized terminal_status (saw '${STATE_TERMINAL}') — a review running now, one initialized and not yet started, or one killed before it could record its outcome. Refusing to force-reset it; resolve with 'init-review-loop.sh --force' if it is genuinely dead."
    else
        emit_bail "judgment" "litmus init-review-loop.sh failed for a reason the state file does not explain (active='${STATE_ACTIVE}', terminal_status='${STATE_TERMINAL}'). --force answers only the active-state guard, so forcing here would mask the real failure."
    fi
fi

# --- Step 4: Invoke litmus (capture stdout + exit code) ---
# Litmus's inner loop owns review iteration. The dispatcher invokes it once per
# fix-round and bails on any non-PASS terminal status.
LITMUS_OUT="$RUN_DIR/litmus.out"

# LITMUS_SHORTCIRCUIT_DISABLED=1 is load-bearing for the pr-grind commit path:
# small staged diffs must still receive external review rather than the local
# hash-only short-circuit used by interactive litmus flows.
# Keep holding the lock through the review. run-review-loop.sh inherits it via the
# exported owner rather than acquiring its own, so classify → init → review is ONE
# uninterrupted transaction with no handover gap for a third party to win. (An earlier
# draft released here and let the reviewer re-acquire; that left a window in which
# another invocation could take the lock and replace the state we had just
# initialized.) The child will not release what it did not take, and our EXIT trap
# frees it once the review returns.
# Run the reviewer in the BACKGROUND and `wait`, rather than as a foreground command.
# The lock's guarantee is "held for the lifetime of the review", and a foreground
# invocation cannot honour that under a signal: if TERM/INT/HUP reaches this process
# alone, the EXIT trap releases the lock while the child is still writing
# litmus-state.md — and the next invocation acquires a lock that guards nothing.
# Backgrounding lets the signal traps below run immediately (bash services traps while
# in `wait`), so the reviewer is stopped BEFORE the lock is dropped.
# Copy the review output somewhere that outlives $RUN_DIR: a fresh 0600 mktemp file in the
# git common dir, beside the bail envelopes, and kept on the same terms as they are — one
# per bail, never deleted automatically, removed by the operator after diagnosis. Only a
# bail that reached no verdict calls this, so it is rare. Deliberately no automatic
# cleanup: concurrent dispatchers share the common dir, so any glob-and-delete can remove
# the copy another bail just named. Prints "; litmus output kept at <path>", or nothing
# when the copy cannot be made — a diagnostic must never turn a bail into a crash.
keep_litmus_out() {
    local _gcd _dst
    _gcd=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
    [ -d "$_gcd" ] || return 0
    _dst=$(umask 077; mktemp "$_gcd/pr-grind-litmus-${PR_NUMBER}.XXXXXX" 2>/dev/null) || return 0
    cat "$LITMUS_OUT" > "$_dst" 2>/dev/null || { rm -f "$_dst"; return 0; }
    printf '; litmus output kept at %s' "$_dst"
}
LITMUS_EXIT=0
set +e
# /usr/bin/env, not bare `env`: it is the command word here, so a bare name is
# resolved through the ambient PATH BEFORE the pinned /bin/bash -p ever starts —
# a PATH-injected `env` would intercept the review launch and could fabricate the
# captured output this block then trusts.
run_locked_child /usr/bin/env LITMUS_SHORTCIRCUIT_DISABLED=1 \
    /bin/bash -p "$LITMUS_SCRIPTS/run-review-loop.sh" > "$LITMUS_OUT" 2>&1
LITMUS_EXIT=$?
set -e

# --- Step 5: Litmus disambiguation + marker validation ---
# Branch on exit code first. Exit 1 is the multi-mode FAIL family and needs
# terminal_status/stdout disambiguation.
case "$LITMUS_EXIT" in
    0)
        # PASS - proceed to marker validation below.
        ;;
    2)
        emit_bail "judgment" "litmus exit 2: review budget exceeded (TOO LARGE); worker's diff is unreviewable"
        ;;
    3)
        emit_bail "judgment" "litmus exit 3: review infrastructure unavailable (BUILTIN fallback only); dispatcher requires external CLI"
        ;;
    124)
        emit_bail "judgment" "litmus exit 124: timeout (21-min cap reached); diff convergence not achieved within time budget"
        ;;
    1)
        LITMUS_STATUS=""
        if [ -f "$LITMUS_STATE_FILE" ]; then
            LITMUS_STATUS=$(grep -E '^terminal_status:' "$LITMUS_STATE_FILE" 2>/dev/null \
                | sed -E 's/^terminal_status:[[:space:]]*"?([^"]+)"?.*$/\1/' \
                | tail -n 1 || true)
        fi

        # Fallback to stdout marker matching if the structured field is absent.
        if [ -z "$LITMUS_STATUS" ]; then
            if grep -q "STALL DETECTED" "$LITMUS_OUT"; then
                LITMUS_STATUS="stall"
            elif grep -q "Max iterations" "$LITMUS_OUT"; then
                LITMUS_STATUS="max_iterations"
            elif grep -q "FAIL - Issues found" "$LITMUS_OUT"; then
                LITMUS_STATUS="review_findings"
            else
                LITMUS_STATUS="infra_failure"
            fi
        fi

        # Lift the blocking findings into the bail reason. Without this the envelope
        # named a status and nothing else, and there was nowhere to go read the
        # detail: litmus only writes /tmp/litmus-raw-output.* when it CANNOT parse
        # the reviewer, so a parseable FAIL left an older, unrelated raw file as the
        # newest on disk — actively misleading. The state file's own `last_result` is
        # no better: it is a JSON document stored as a YAML double-quoted scalar and
        # is not round-trip-safe (a suggestion containing \" terminates the scalar
        # early, so a parser fails on it). Litmus's stdout, which we already captured,
        # renders each blocking issue as `  [severity] file:line - description` on both
        # the FAIL and the STALL path — parse that instead of the lossy stored copy.
        # Bounded on both axes (10 findings, 1500 chars) so one verbose review cannot
        # produce an envelope the dispatcher chokes on.
        #
        # NO length-slice is safe on its own. `cut -c1-1500` counts BYTES in a
        # non-UTF-8 locale, and so does `${var:0:1500}` — bash counts characters only
        # when the locale says the encoding is multibyte, so under the `LC_ALL=C` this
        # gate runs with, the 1500-byte boundary can still land inside a multibyte
        # sequence. Litmus findings are model-generated text and routinely contain
        # non-ASCII characters. Measured, not assumed: under `LC_ALL=C`, slicing
        # "abc\xC3\xA9xyz" at 4 leaves a dangling \xC3, and `emit_bail`'s `jq --arg`
        # accepts it — substituting U+FFFD — rather than failing (jq 1.7, exit 0). So
        # the cost is a corrupted character in the one diagnostic the operator has,
        # NOT a lost envelope; other jq builds may be stricter.
        # So slice first, then REPAIR: `iconv -c` drops any byte that is not part of a
        # valid sequence, which is exactly the dangling head the slice can leave. Where
        # iconv is absent, fall back to dropping every non-ASCII byte — lossier for the
        # diagnostic text, but it cannot emit an invalid sequence either. Both branches
        # only ever remove bytes, so neither can grow the string past the bound.
        LITMUS_FINDINGS=$(grep -E '^[[:space:]]+\[(high|medium|low)\] ' "$LITMUS_OUT" 2>/dev/null \
            | head -n 10 \
            | sed -e 's/^[[:space:]]*//' -e 's/$/;/' \
            | tr '\n' ' ' || true)
        LITMUS_FINDINGS="${LITMUS_FINDINGS:0:1500}"
        if command -v iconv >/dev/null 2>&1; then
            LITMUS_FINDINGS=$(printf '%s' "$LITMUS_FINDINGS" | iconv -c -f UTF-8 -t UTF-8 2>/dev/null || true)
        else
            LITMUS_FINDINGS=$(printf '%s' "$LITMUS_FINDINGS" | LC_ALL=C tr -d '\200-\377' || true)
        fi
        [ -n "$LITMUS_FINDINGS" ] || LITMUS_FINDINGS="(none parsed from litmus stdout)"

        case "$LITMUS_STATUS" in
            review_findings)
                emit_bail "judgment" "litmus review_findings - dispatcher-side fix loop not yet implemented; operator must address them manually. Findings: ${LITMUS_FINDINGS}"
                ;;
            stall|max_iterations)
                emit_bail "judgment" "litmus exit 1 (${LITMUS_STATUS}). Findings: ${LITMUS_FINDINGS}"
                ;;
            pr_branch_cap)
                # #1259: the branch's PR-mode budget is spent. No fix round helps; the operator's
                # skip file is the route past it.
                # The run refused before dispatch, so there are no findings to carry.
                emit_bail "judgment" "litmus exit 1 (pr_branch_cap): this branch's PR-mode review budget is spent and nothing was reviewed; operator decision (skip-litmus.local)$(keep_litmus_out)"
                ;;
            infra_failure|setup_error)
                # No verdict reached: keep the output, as for an unrecognized exit (#831).
                emit_bail "judgment" "litmus exit 1 (${LITMUS_STATUS}). Findings: ${LITMUS_FINDINGS}$(keep_litmus_out)"
                ;;
            *)
                emit_bail "judgment" "litmus exit 1: unrecognized terminal_status '$LITMUS_STATUS'$(keep_litmus_out)"
                ;;
        esac
        ;;
    *)
        # No verdict either way, and $LITMUS_OUT dies with $RUN_DIR on exit: keep it
        # so the operator has something to read (#831).
        LITMUS_KEPT=$(keep_litmus_out)
        # 128+N is the shell's status for a child killed by signal N (143 = TERM). Which N
        # exist is per-host, so ask this shell: `kill -l` names a status only for a signal
        # the host defines. A status alone cannot prove a kill (a script may `exit 143`),
        # so the reason says only what the status means; either way no verdict was
        # reached, which is an infrastructure failure, not a review judgment (#831).
        if [ "$LITMUS_EXIT" -gt 128 ] && LITMUS_SIG=$(kill -l "$LITMUS_EXIT" 2>/dev/null); then
            emit_bail "env" "litmus exited $LITMUS_EXIT (128+$((LITMUS_EXIT - 128)) = SIG${LITMUS_SIG}, the status of a signal kill) before a verdict; infrastructure, not a review result${LITMUS_KEPT}"
        fi
        emit_bail "judgment" "litmus unrecognized exit code: $LITMUS_EXIT${LITMUS_KEPT}"
        ;;
esac

# The dispatcher must recompute and verify the marker hash itself; the
# pre-commit gate is defense-in-depth, not the only verifier.
LITMUS_MARKER="${BUSDRIVER_STATE_DIR:-.claude}/litmus-passed.local"
if [ ! -f "$LITMUS_MARKER" ]; then
    emit_bail "judgment" "litmus PASS but marker file $LITMUS_MARKER missing"
fi
MARKER_CONTENT=$(head -n 1 "$LITMUS_MARKER")

case "$MARKER_CONTENT" in
    SKIPPED-NONE*|DEGRADED*|BUILTIN-*)
        emit_bail "judgment" "external review marker rejected ($MARKER_CONTENT); pr-grind requires real external-CLI review-PASS"
        ;;
esac

if [[ "$MARKER_CONTENT" == PASS-EXCLUDED-* ]]; then
    # #278: litmus commit-mode writes PASS-EXCLUDED-<epoch> when the ENTIRE
    # staged diff is review-excluded (all paths under .claude/review-exclude or
    # the hardcoded defaults). There is no reviewer and no 64-hex diff hash to
    # bind to, so instead of demanding one we re-verify the claim ourselves,
    # fail-closed.
    #
    # STEP 1 (BEFORE trusting any worktree exclusion pattern): prove the policy
    # that certifies "nothing needs review" is the COMMITTED policy.
    # build_exclude_args reads $STATE_DIR/review-exclude from the WORKTREE, so an
    # unstaged, staged, or UNTRACKED review-exclude could over-exclude real source,
    # empty NON_EXCLUDED_DIFF, and let an excluded-only marker commit unreviewed
    # content. Require the policy to match HEAD with no uncommitted divergence
    # FIRST — `git diff HEAD` catches any staged/unstaged modification or deletion,
    # and ls-files --others catches an untracked policy file — so the filtering
    # below can only ever use a committed, reviewed policy. (This also subsumes
    # the #252 staged-policy-change guard.)
    # git status --porcelain reports ALL divergence for the path in one shot —
    # staged modification/deletion (incl. `git rm --cached`, which git diff HEAD
    # misses because the worktree copy still matches HEAD), unstaged modification,
    # and untracked (`??`). Any non-empty output ⇒ the policy is not the committed
    # one ⇒ bail.
    # Sanitize STATE_DIR EXACTLY as exclude-generated.sh does (reject empty /
    # absolute / traversal / unsafe chars → .claude) so the divergence check and the
    # actual policy read anchor on an IDENTICAL path — otherwise an unsafe
    # operator-set BUSDRIVER_STATE_DIR could make the two target different files.
    _policy_state_dir="${BUSDRIVER_STATE_DIR:-.claude}"
    case "$_policy_state_dir" in ""|/*|*..*|*[!a-zA-Z0-9._/-]*) _policy_state_dir=".claude" ;; esac
    _policy_rel="$_policy_state_dir/review-exclude"
    # #576: the whole policy guard — untrusted path components (committed symlink or
    # gitlink), the committed-clean status probe, and materialising HEAD's committed
    # bytes — now lives in scripts/lib/exclusion-integrity.sh so the producer enforces
    # the IDENTICAL rule instead of a second copy that drifts. It reports through
    # EXCL_LOGIC_ERROR* rather than bailing, so map that onto emit_bail here.
    #
    # The pinning matters as much as the check: verifying the live path and then letting
    # exclude-generated.sh re-read that same live path leaves a clean -> malicious ->
    # clean window in which widened patterns hide staged content from this re-verify.
    # EXCL_POLICY_SOURCE is HEAD's bytes, and STEP 2 points the parser at it.
    # Resolve the base ONCE and hand it to both guards. Letting each resolve the mutable
    # HEAD ref independently means an A->B->A transition can combine a policy from one
    # commit with logic from another, while the canonical hash below describes A again —
    # exactly the check-versus-use split these guards exist to close.
    if ! _excl_base=$(git -C "$WORKTREE_DIR" rev-parse --verify HEAD 2>/dev/null); then
        emit_bail "env" "could not resolve HEAD to anchor the exclusion-integrity checks"
    fi
    verify_exclusion_policy "$WORKTREE_DIR" "$_policy_state_dir" "$_excl_base" || \
        emit_bail "$EXCL_LOGIC_ERROR_KIND" "$EXCL_LOGIC_ERROR"
    # The exclusion LOGIC (exclude-generated.sh) is the OTHER input to the filter:
    # sourcing it runs its code AND its hardcoded defaults + review-exclude parse
    # decide what counts as excluded. It is normally trusted plugin code OUTSIDE
    # the reviewed worktree (the plugin cache), but when the plugin root IS the
    # worktree (busdriver self-review) a tampered copy could redefine
    # REVIEW_EXCLUDE_ARGS (or run arbitrary code) to over-exclude real source.
    #
    # #576: the whole guard — lexical collapse, in-worktree vs trusted-external
    # classification, the symlinked-plugin-root physical cross-check, the component
    # walk and the committed-clean status probe — moved verbatim into
    # scripts/lib/exclusion-integrity.sh so run-review-loop.sh enforces the IDENTICAL
    # rule before it mints an excluded-only marker. It previously guarded only the
    # policy file, which left the logic file as an unguarded integrity input on the
    # producer side. EXCL_LOGIC_SOURCE is the validated, collapsed path; sourcing
    # anything else would break the check-vs-use pinning from PR #280.
    verify_exclusion_logic "$WORKTREE_DIR" "$LITMUS_SCRIPTS" "$_excl_base" || {
        [[ -n "${EXCL_POLICY_PINNED_TMP:-}" ]] && rm -f "$EXCL_POLICY_PINNED_TMP"
        emit_bail "$EXCL_LOGIC_ERROR_KIND" "$EXCL_LOGIC_ERROR"
    }
    _excl_logic_source="$EXCL_LOGIC_SOURCE"
    # STEP 2 (policy + logic now proven committed): the staged diff filtered through
    # the SAME exclusion logic the producer used must be empty. Any non-excluded
    # staged content ⇒ stale or mismatched marker ⇒ bail.
    # shellcheck source=/dev/null
    _BUSDRIVER_PINNED_REVIEW_EXCLUDE="${EXCL_POLICY_SOURCE:-}"
    # Same sentinel probe as the producer: the logic is sourced from the anchor commit,
    # and a version predating the pin override would silently read the live policy.
    # Unpredictable, same reasoning as the producer: a guessable challenge can be
    # pre-seeded into the attacker-controlled live policy to fake a pin that never
    # happened.
    _excl_probe_rand=$(LC_ALL=C command od -An -N16 -tx1 /dev/urandom 2>/dev/null | command tr -d ' \n' || echo "")
    if [[ ${#_excl_probe_rand} -lt 32 ]]; then
        emit_bail "env" "no usable randomness for the exclusion pin probe; cannot prove the pinned policy was honoured, refusing fail-closed"
    fi
    _excl_probe="__busdriver_pin_probe_${_excl_probe_rand}"
    if [[ -n "${_BUSDRIVER_PINNED_REVIEW_EXCLUDE:-}" ]]; then
        # Leading newline: a policy without a trailing newline would concatenate the
        # sentinel onto its last pattern, and this bail would fire on a valid marker.
        printf '\n%s\n' "$_excl_probe" >> "$_BUSDRIVER_PINNED_REVIEW_EXCLUDE" || \
            emit_bail "env" "could not write the exclusion pin probe; cannot prove the pinned policy was honoured, refusing fail-closed"
    fi
    # shellcheck source=/dev/null
    . "$_excl_logic_source" || \
        emit_bail "env" "failed to source exclude-generated.sh for excluded-only marker re-verify"
    _excl_probe_seen=no
    for _excl_arg in ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}; do
        [[ "$_excl_arg" == ":(exclude)$_excl_probe" ]] && _excl_probe_seen=yes && break
    done
    if [[ -n "${EXCL_POLICY_SOURCE:-}" ]] && [[ "$_excl_probe_seen" != yes ]]; then
        emit_bail "judgment" "the exclusion logic at the review anchor does not honour a pinned policy, so its patterns would come from the live, unverified review-exclude; refusing the excluded-only marker"
    fi
    # Strip the sentinel: left in place it is a live exclude pathspec, and this
    # re-verify decides whether the staged diff is genuinely excluded-only.
    _excl_kept=()
    for _excl_arg in ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}; do
        [[ "$_excl_arg" == ":(exclude)$_excl_probe" ]] && continue
        _excl_kept+=("$_excl_arg")
    done
    REVIEW_EXCLUDE_ARGS=(${_excl_kept[@]+"${_excl_kept[@]}"})
    _BUSDRIVER_PINNED_REVIEW_EXCLUDE=""
    # (the EXIT trap also removes these; this is the prompt cleanup on the happy path)
    [[ -n "${EXCL_POLICY_PINNED_TMP:-}" ]] && rm -f "$EXCL_POLICY_PINNED_TMP"
    # For an in-worktree logic file the guard hands back a temp file holding HEAD's
    # committed bytes (so nothing can swap it between check and use); drop it now.
    [[ -n "${EXCL_LOGIC_PINNED_TMP:-}" ]] && rm -f "$EXCL_LOGIC_PINNED_TMP"
    # #576: PINNED like every other diff whose OUTPUT decides an authorization. This
    # predicate is what says "nothing non-excluded is staged"; a constant/empty-output
    # external or textconv driver, or an ignored gitlink, could make real staged content
    # look absent and hand the excluded-only path an authorization it never earned.
    NON_EXCLUDED_DIFF=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --ignore-submodules=none --no-color -- :/ ${REVIEW_EXCLUDE_ARGS[@]+"${REVIEW_EXCLUDE_ARGS[@]}"}) || \
        emit_bail "env" "failed to compute non-excluded staged diff for excluded-only marker re-verify"
    if [[ -n "$NON_EXCLUDED_DIFF" ]]; then
        emit_bail "judgment" "excluded-only marker ($MARKER_CONTENT) but staged diff contains non-excluded content; marker is stale or the staged diff was mutated post-PASS — review required"
    fi
    # Verified excluded-only auto-pass — no reviewed diff to hash-bind against.
else
    if ! [[ "$MARKER_CONTENT" =~ ^[0-9a-f]{64}$ ]]; then
        emit_bail "judgment" "marker is not a valid 64-char SHA-256 hex string: '$MARKER_CONTENT'"
    fi

    # #576 canonical form — must equal the minting expression in run-review-loop.sh.
    EXPECTED_HASH=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none | hash_stdin) || \
        emit_bail "env" "failed to hash post-litmus staged diff"
    if [[ "$MARKER_CONTENT" != "$EXPECTED_HASH" ]]; then
        emit_bail "judgment" "marker/staged-diff hash mismatch (marker=$MARKER_CONTENT vs computed=$EXPECTED_HASH); marker may be stale or the staged diff was mutated post-PASS"
    fi
fi

# --- Step 6: Commit message composition + commit-type derivation ---
# #576 canonical form — compared against PRE_LITMUS_DIFF_SHA, which uses it too.
POST_LITMUS_DIFF_SHA=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none | hash_stdin) || \
    emit_bail "env" "failed to hash post-litmus staged diff for commit message"
POST_LITMUS_PATHS=$(git diff --cached --name-only | sort) || \
    emit_bail "env" "failed to list post-litmus staged paths"

# All dispatcher-owned PR-feedback commits use type "fix": every commit in this
# path is by definition addressing review feedback on the PR, which is fix
# semantics. Inferring type from free-form RESULT_FIXES prose via unanchored
# substring patterns produces a high rate of mislabeled commits (e.g.,
# "fix the comment-parsing bug" → "docs"; "fix version comparison" → "chore").
RESULT_COMMIT_TYPE="fix"

# --- Step 7: Compose the commit message ---
COMMIT_MSG=$({
    printf '%s: address PR #%s feedback\n' "$RESULT_COMMIT_TYPE" "$PR_NUMBER"
    # Wrap at commitlint's default body-max-line-length (#888): the Step 8 pre-flight
    # is skipped in repos whose commitlint runs only in CI, and fixing a rejected
    # pushed commit needs an amend + force-push that pr-grind may not do. Counted in
    # BYTES (LC_ALL=C), never display width: a UTF-8 byte count is never below the
    # UTF-16 length commitlint measures, while fold's column count lets combining
    # characters through. Words break on spaces and tabs; a word over 100 bytes is
    # hard-broken (a long URL can never pass unbroken), backing off continuation
    # bytes (0x80-0xBF) so each piece stays valid UTF-8.
    printf '\n'
    printf '%s\n' "$RESULT_FIXES" | LC_ALL=C awk '{
        # A line that already fits is kept verbatim, so its spacing survives.
        if (length($0) <= 100) { print; next }
        line = ""; n = split($0, w, /[ \t]+/)
        for (i = 1; i <= n; i++) {
            if (w[i] == "") continue
            while (length(w[i]) > 100) {
                if (line != "") { print line; line = "" }
                cut = 100
                while (cut > 1 && substr(w[i], cut + 1, 1) >= "\200" && substr(w[i], cut + 1, 1) < "\300") cut--
                print substr(w[i], 1, cut); w[i] = substr(w[i], cut + 1)
            }
            if (line == "") line = w[i]
            else if (length(line) + 1 + length(w[i]) <= 100) line = line " " w[i]
            else { print line; line = w[i] }
        }
        print line
    }'
    if [ "$POST_LITMUS_DIFF_SHA" != "$PRE_LITMUS_DIFF_SHA" ]; then
        # One Litmus-Auto-Fix: line per added path: a space-joined list overruns the
        # 100-byte body line limit (#888) once a few paths are added.
        added_paths=$(comm -13 \
            <(printf '%s\n' "$PRE_LITMUS_PATHS") \
            <(printf '%s\n' "$POST_LITMUS_PATHS") \
            | sed '/^$/d')
        printf '\n'
        printf '%s\n' "${added_paths:-content-only-edits}" | sed 's/^/Litmus-Auto-Fix: /'
    fi
    # Durable grind provenance (Rail A / ADR 0036). This is the sole commit path,
    # so this is the only place the marker can be stamped.
    #
    # The leading newline is load-bearing: Litmus-Auto-Fix: gets its own blank
    # separator only on the litmus path, so an unconditional bare append would,
    # on the no-litmus path, glue Grind-PR: onto the body's last paragraph -
    # where git's trailer-ratio rule makes recognition shape-dependent on
    # RESULT_FIXES. Emitting the newline here puts exactly one blank line before
    # it in both shapes.
    printf '\nGrind-PR: %s\n' "$PR_NUMBER"
})

# --- Step 8: Local commitlint pre-flight (BEFORE commit; fail-CLOSED before
# any state mutation). Validates the composed message with a trailing newline
# restored so commitlint sees the same byte stream `git commit -F -` would
# normalize to (command substitution above strips trailing newlines). If this
# bails, no commit has happened — the staged index is preserved for the
# operator's next attempt. Closes #114 (orphaned-local-commit-on-env-bail bug).
if command -v npx >/dev/null 2>&1 && npx --no-install commitlint --version >/dev/null 2>&1; then
    if ! printf '%s\n' "$COMMIT_MSG" | npx --no-install commitlint; then
        emit_bail "judgment" "commitlint pre-flight failed on composed message; staged index preserved, fix RESULT_FIXES content and re-grind"
    fi
else
    if [ "${BUSDRIVER_ALLOW_NO_COMMITLINT:-0}" != "1" ]; then
        emit_bail "env" "local commitlint unavailable; install as devDep or set BUSDRIVER_ALLOW_NO_COMMITLINT=1 to proceed"
    fi
fi

# --- Step 8b: The pre-commit gate's own decision (#1065) ---
# The commit below runs inside this process, so no PreToolUse hook sees it, and git
# runs no busdriver hook of its own. Without this step a pr-grind fix commit skipped
# Gate 1: under a content-free design lease it landed implementation that a direct
# `git commit` refuses until the operator writes the PASS-DESIGN line bound to this
# staged diff (#852). Run the real gate, launched exactly as hooks.json launches it,
# rather than a copy of its logic. The gate allows by printing nothing, so a non-zero
# exit or ANY output stops the commit; a parseable block only contributes its reason.
# Like every hooks.json gate, it reads the default state dir: the launch drops
# BUSDRIVER_STATE_DIR (#325 / ADR 0016), so a split override blocks rather than allows.
# No deadline here, by design: the commit waits for the gate to exit, so a hung gate
# stalls the round and never commits. The deadline belongs to the launcher (ADR 0050).
# The command is described as `-m`, not the `-F -` Step 9 runs: both are a bare,
# single-segment commit of the index as staged, but commit_scope.py certifies only
# the `-m` form, and `-F -` would deny a docs-only round the #685 carve-out.
_gate_payload=$(jq -cn --arg cwd "$WORKTREE_DIR" \
    '{hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$cwd,tool_input:{command:"git commit -m pr-grind"}}') || \
    emit_bail "env" "dispatcher-commit-block: could not compose the pre-commit gate payload"
_gate_rc=0
# A file, not $( ): command substitution drops NUL bytes and trailing newlines, so
# output made only of those would read as empty.
_gate_out="$RUN_DIR/pre-commit-gate.out"
# Kept so a refusal says why: contained-launch.sh explains itself only on stderr.
_gate_err="$RUN_DIR/pre-commit-gate.err"
# A byte slice under LC_ALL=C can end inside a multibyte sequence; drop the
# dangling bytes the same way the LITMUS_FINDINGS repair above does.
_gate_utf8() {
    if command -v iconv >/dev/null 2>&1; then
        iconv -c -f UTF-8 -t UTF-8 2>/dev/null || true
    else
        LC_ALL=C tr -d '\200-\377' || true
    fi
}
printf '%s' "$_gate_payload" | "$_PLUGIN_ROOT/hooks/gate-scripts/lib/contained-launch.sh" \
    closed PATH=/usr/bin:/bin "CLAUDE_PLUGIN_ROOT=$_PLUGIN_ROOT" \
    /bin/bash "$_PLUGIN_ROOT/hooks/gate-scripts/lib/sanitized-gate.sh" pre-commit-gate.sh \
    >"$_gate_out" 2>"$_gate_err" || _gate_rc=$?
if [ "$_gate_rc" -ne 0 ]; then
    _gate_diag=$(tail -c 800 "$_gate_err" 2>/dev/null | _gate_utf8) || _gate_diag=""
    emit_bail "env" "dispatcher-commit-block: the pre-commit gate refused or failed to run (exit $_gate_rc); staged index preserved. ${_gate_diag}"
fi
if [ ! -f "$_gate_out" ] || [ -s "$_gate_out" ]; then
    _gate_reason=$(jq -rs <"$_gate_out" \
        'if length == 1 and (.[0] | type) == "object" and .[0].decision == "block" then .[0].reason // empty else empty end' 2>/dev/null) || _gate_reason=""
    _gate_reason=${_gate_reason:-The gate printed output that is not a single block decision.}
    _gate_reason=$(printf '%s' "${_gate_reason:0:1500}" | _gate_utf8)
    emit_bail "env" "dispatcher-commit-block: the pre-commit gate blocked this commit; staged index preserved. $_gate_reason"
fi

# --- Step 9: Commit (only after pre-flight passes) ---
# Step 8b ran the pre-commit gate; git itself runs no busdriver hook here.
# #890: snapshot the pinned branch BEFORE commit, so a pre-commit HEAD switch
# cannot label the old oid as the fix.
pre_commit_tip=$(git rev-parse --verify "$full_ref") || \
    emit_bail "env" "dispatcher-commit-block: cannot snapshot full_ref before commit [full_ref=$full_ref pr_number=$PR_NUMBER push_dest_id=$push_dest_id push_repo_id=$push_repo_id]"
set +e
printf '%s' "$COMMIT_MSG" | git commit -F - >/dev/null 2>&1
GIT_COMMIT_EXIT=$?
set -e

if [ "$GIT_COMMIT_EXIT" != "0" ]; then
    emit_bail "judgment" "git commit failed (exit $GIT_COMMIT_EXIT)"
fi

# --- Step 10: Immutable SHA capture from the pinned branch tip, NOT HEAD ---
# A post-commit checkout to another branch cannot poison it; never recaptured.
# sha1 → 40 hex, sha256 → 64 hex.
NEW_COMMIT_SHA=$(git rev-parse --verify "$full_ref") || \
    emit_bail "env" "dispatcher-commit-block: cannot resolve pinned full_ref after commit [full_ref=$full_ref pr_number=$PR_NUMBER push_dest_id=$push_dest_id push_repo_id=$push_repo_id]"
printf '%s' "$NEW_COMMIT_SHA" | grep -Eq '^[0-9a-f]{40}$|^[0-9a-f]{64}$' || \
    emit_bail "env" "dispatcher-commit-block: NEW_COMMIT_SHA not object-format hex after commit [full_ref=$full_ref pr_number=$PR_NUMBER push_dest_id=$push_dest_id push_repo_id=$push_repo_id]"
if [ "$NEW_COMMIT_SHA" = "$pre_commit_tip" ]; then
    # A hook that switched HEAD lands the commit elsewhere; report where, so the
    # commit can be recovered after the worktree is removed.
    actual_head=$(git rev-parse --verify -q HEAD 2>/dev/null || echo unknown)
    actual_ref=$(git symbolic-ref -q HEAD 2>/dev/null || echo detached)
    emit_bail "env" "dispatcher-commit-block: pinned full_ref did not advance at commit (pre=$pre_commit_tip; HEAD=$actual_head on $actual_ref) [full_ref=$full_ref pr_number=$PR_NUMBER push_dest_id=$push_dest_id push_repo_id=$push_repo_id]"
fi
unset pre_commit_tip
RESULT_COMMIT_SHA="$NEW_COMMIT_SHA"
# Durable identity tokens for every later bail (PR_NUMBER is validated at bootstrap).
_dur="full_ref=$full_ref NEW_COMMIT_SHA=$NEW_COMMIT_SHA pr_number=$PR_NUMBER push_dest_id=$push_dest_id push_repo_id=$push_repo_id"

# --- Step 10a: Verify the Grind-PR: trailer actually landed (Rail A / ADR 0036) ---
# Step 9 commits through the repository's normal hooks, deliberately. A
# commit-msg hook that rewrites or drops trailers would therefore defeat Rail A
# silently, on the one property it exists to guarantee. --no-verify is not the
# answer (it would bypass the gates the dispatcher is required to commit
# through), so verify after the fact instead, fail-CLOSED.
#
# Errexit is ARMED here: :984 does a bare `set -e` rather than restoring the
# original state, and the next `set +e` is in Step 11. So both checks are
# written capture-first with an explicit `|| emit_bail`. A bare
# `git log … | grep -q …` returning 1 would terminate the script instantly -
# no envelope on stdout - and the dispatcher, which parses the last stdout line
# as exactly one JSON envelope, would see a silent exit instead of a typed BAIL.
#
# #890: no HEAD-relative reset advice. Step 10a runs before the branch-drift check,
# so HEAD may be on another branch, and SKILL.md removes $WORKTREE_DIR on bail. The
# recovery is the full_ref-scoped compare-and-swap discard (recovery step 5). The
# mismatch arms use _grind_bail_ctx (it keeps the SHA, UNPUSHED and commit-msg words
# test_grind_f asserts); the read-failure arms do not claim a hook cause. Neither
# carries pr_number=/push_*=/pre_push_tip=/tip_lookup=, so recovery can only reach
# step 5, which never pushes.
_grind_bail_ctx="commit $NEW_COMMIT_SHA is LOCAL and UNPUSHED on full_ref; a commit-msg hook altered the Grind-PR: trailer. Do NOT push this commit; no HEAD-relative reset. Fix the hook, then follow step 5 (discard) of skills/pr-grind/SKILL.md section Push bail recovery in the clone that still holds the branch, and re-grind [full_ref=$full_ref NEW_COMMIT_SHA=$NEW_COMMIT_SHA]"
_grind_verify_ctx="cannot verify the Grind-PR: trailer; commit $NEW_COMMIT_SHA is LOCAL and UNPUSHED on full_ref. Do NOT push this commit; no HEAD-relative reset. Follow step 5 (discard) of skills/pr-grind/SKILL.md section Push bail recovery in the clone that still holds the branch, and re-grind [full_ref=$full_ref NEW_COMMIT_SHA=$NEW_COMMIT_SHA]"

# ONE predicate, and it is byte-for-byte the reader's: the exact line
# `Grind-PR: <N>` must appear in the PARSED TRAILER BLOCK. That is exactly what
# scripts/grind-pr-commits.sh requires, down to the pinned
# `trailer.separators=':'`, so writer and reader enforce a single contract.
#
# An earlier version checked two things separately - the exact bytes anywhere in
# %B, plus a case-insensitive parsed key - and that pair validated two DIFFERENT
# occurrences. A commit-msg hook could move `Grind-PR: N` into the body and
# append `grind-pr:N` as the real trailer: both checks passed, the commit was
# pushed, and the scanner then matched it zero times. Under-counting was masked
# only by the transitional subject arm, which ADR 0036 schedules for removal.
#
# Capture-first throughout: errexit is armed here (:984 arms a bare `set -e`),
# so a bare pipeline returning 1 would kill the script with no bail envelope on
# stdout, and the dispatcher would see a silent exit instead of a typed BAIL.
# The reader runs TWO steps - a `rev-list --grep` prefilter over the raw
# message, then the exact-line check against the parsed block - so the writer
# runs both, in the same order. Mirroring the whole predicate rather than its
# second half means no assumption about how `%(trailers)` renders can put the
# two ends out of agreement.
#
# (Measured, git 2.55.0: `%(trailers)` DOES preserve the raw bytes - `Grind-PR:1`
# stays `Grind-PR:1`, `grind-pr:1` stays `grind-pr:1` - so the block check alone
# is already correct. The prefilter is here so correctness does not rest on that
# observation holding across git versions.)
# GIT_NO_REPLACE_OBJECTS=1 on both reads, matching grind-pr-commits.sh. Without
# it a post-commit hook could install a refs/replace entry whose object carries
# the expected trailer: verification would read the replacement and pass, while
# the push sends the ORIGINAL, unattributable commit — replacement refs are not
# pushed. Verification must see the object that will actually travel.
_grind_selected=$(GIT_NO_REPLACE_OBJECTS=1 git rev-list --no-walk --grep="^Grind-PR: ${PR_NUMBER}\$" "$NEW_COMMIT_SHA") || \
    emit_bail "env" "failed to re-scan the commit message for verification; $_grind_verify_ctx"
[ "$_grind_selected" = "$NEW_COMMIT_SHA" ] || \
    emit_bail "env" "Grind-PR: line is not the exact byte sequence the scanner matches; $_grind_bail_ctx"

_grind_block=$(GIT_NO_REPLACE_OBJECTS=1 git -c trailer.separators=':' log -1 \
    --format='%(trailers)' "$NEW_COMMIT_SHA") || \
    emit_bail "env" "failed to parse trailers for verification; $_grind_verify_ctx"

case $'\n'"$_grind_block"$'\n' in
    *$'\n'"Grind-PR: $PR_NUMBER"$'\n'*) : ;;
    *)
        emit_bail "env" "Grind-PR: is not an exact trailer on the commit (trailer block: $(printf '%s' "$_grind_block" | tr '\n' ';')); $_grind_bail_ctx"
        ;;
esac

# --- Step 11: Checked push (explicit destination; #890) ---
# ONE branch-identity check (nothing between Step 10a and here moves HEAD).
# Detached/switched → durable tokens, no pre_push_tip= (push not attempted).
current_ref=$(git symbolic-ref -q HEAD) || \
    emit_bail "env" "dispatcher-commit-block: detached HEAD before push [$_dur]"
if [ "$current_ref" != "$full_ref" ]; then
    emit_bail "env" "dispatcher-commit-block: branch changed before push ('$current_ref' != '$full_ref') [$_dur]"
fi
unset current_ref

# Tip-lookup eligibility — the ONLY place it is decided. `ls-remote origin` uses the
# EFFECTIVE fetch URL (insteadOf applied; a distinct pushurl is ignored). Skip only
# when the fetch URL is unresolvable, fails the PR tuple or fails the credential
# check; never on dest-id inequality, and never bail on the fetch URL alone.
_tip_dest_mismatch=0
_fetch_url=$(git remote get-url origin 2>/dev/null) || { _fetch_url=""; _tip_dest_mismatch=1; }
_bd890_endpoint_matches_pr "$_fetch_url" "$pin_repo_id" || _tip_dest_mismatch=1
_bd890_transport_cred_ok "$_fetch_url" || _tip_dest_mismatch=1
unset _fetch_url

# Optional pre_push_tip — named remote only, bounded by low-speed limits plus a
# wall-clock wrapper that can escalate past SIGTERM. No `-k` wrapper → skip; there
# is never an unbounded ls-remote.
_tip_wrap=()
_skip_tip=0
if [ "$_tip_dest_mismatch" -ne 0 ]; then
    _skip_tip=1
else
    _bd890_select_tip_wrapper || _skip_tip=1
fi
pre_push_tip=""
if [ "$_skip_tip" -eq 0 ]; then
    pre_push_tip=$(
        set -o pipefail
        GIT_HTTP_LOW_SPEED_LIMIT=1024 GIT_HTTP_LOW_SPEED_TIME=10 \
            ${_tip_wrap[@]+"${_tip_wrap[@]}"} git ls-remote --refs origin "$full_ref" 2>/dev/null \
            | awk -v ref="$full_ref" '$2 == ref { print $1; n++; if (n > 1) exit 2 } END { exit (n != 1) }'
    ) || pre_push_tip=""
    printf '%s\n' "$pre_push_tip" | grep -Eq '^[0-9a-f]{40}$|^[0-9a-f]{64}$' || pre_push_tip=""
fi
if [ "$_skip_tip" -eq 1 ]; then TIP_LOOKUP=skipped
elif [ -n "$pre_push_tip" ]; then TIP_LOOKUP=observed
else TIP_LOOKUP=failed; fi
unset _tip_wrap _skip_tip _tip_dest_mismatch

# Destination revalidation — AFTER the lookup window, immediately before push
# (Litmus, commit and hooks may rewrite pushurl, add a URL or add a rewrite). Both
# predicates are pure functions of the string, so byte-equality with the pin means
# the pushed-to endpoint is the checked one.
_rd=0; _bd890_read_one_push_url || _rd=$?
case $_rd in
    0) ;;
    1) emit_bail "env" "dispatcher-commit-block: cannot re-resolve origin push URL(s) (git exit $_BD890_GIT_RC) [$_dur]" ;;
    *) emit_bail "env" "dispatcher-commit-block: push destination changed after pin [$_dur]" ;;
esac
if [ "$_BD890_ONE_URL" != "$PUSH_URL" ]; then
    emit_bail "env" "dispatcher-commit-block: push destination changed after pin [$_dur]"
fi
unset _rd _BD890_ONE_URL _BD890_GIT_RC PUSH_URL

# Push the verified object (not mutable HEAD) via NAMED origin + one refspec.
# -c remote.origin.mirror=false: a mirror=true remote would otherwise make bare
# `git push` act as --mirror; with an explicit refspec the combination is fatal.
# -c push.followTags=false: followTags would still publish reachable annotated
# tags alongside the explicit SHA:ref update (#890 single-ref promise).
# -c push.recurseSubmodules=no: `only` would push submodules instead of the
# superproject, and `on-demand` would publish them too.
set +e
push_output=$(LC_ALL=C git -c remote.origin.mirror=false \
    -c push.followTags=false \
    -c push.recurseSubmodules=no \
    -c advice.pushUpdateRejected=false \
    push origin "${NEW_COMMIT_SHA}:$full_ref" 2>&1)
push_exit=$?
set -e

if [ "$push_exit" != "0" ]; then
    # The classifier owns classify → winning-arm diag → redaction → byte cap; the
    # dispatcher only appends the trusted trailer.
    push_failure_classify "$push_output"
    emit_bail "$PUSH_BAIL_CATEGORY" \
        "$PUSH_BAIL_PREFIX: $PUSH_DIAG [$_dur pre_push_tip=${pre_push_tip:-} tip_lookup=$TIP_LOOKUP]"
fi
# emit_bail exits 1; this unset is success-path hygiene only.
unset -f _bd890_dest_id _bd890_transport_cred_ok _bd890_endpoint_identity _bd890_endpoint_matches_pr \
    _bd890_pr_identity_from_env _bd890_pr_identity_valid _bd890_select_tip_wrapper \
    _bd890_read_one_push_url _bd890_one_record 2>/dev/null || true

# --- Step 12: Post-push GitHub state synthesis ---
# Post-push: the commit is already on the remote. Failures here must NOT bail —
# doing so would emit a bail envelope after a successful push, breaking the
# "exactly one JSON line" invariant. Instead, degrade gracefully to all-stale
# acks and emit a success envelope. The dispatcher's next round will recompute.
_fetch_ok=0
# shellcheck disable=SC1090
if . "$FETCH_PR_STATE_SCRIPT" "$PR_NUMBER" 2>/dev/null; then
    # As on a wait-round, acks count only for our own commit, here the one just pushed.
    if [ "${FETCH_OK:-0}" != "1" ]; then
        printf 'warning: post-push GitHub-state fetch completed but FETCH_OK!=1; degrading to stale acks\n' >&2
    elif [ "${HEAD_FULL_SHA:-}" != "$NEW_COMMIT_SHA" ]; then
        printf 'warning: fetched PR head is not the pushed commit; degrading to stale acks\n' >&2
    else
        _fetch_ok=1
    fi
else
    printf 'warning: post-push GitHub-state helper failed; degrading to stale acks\n' >&2
fi

reviewer_ack_entries=()
tier_entries=()
if [ "$_fetch_ok" = "1" ]; then
    export FETCH_OK ALL_THREADS ALL_REVIEWS ALL_COMMENTS ALL_CHECK_RUNS ALL_STATUSES \
        ALL_REACTIONS HEAD_COMMITTED_DATE HEAD_PUSH_DATE HEAD_CHECKS_DATE HEAD_SHA HEAD_FULL_SHA THREADS_FETCHED_AT
    for bot in "${REGISTERED_ACK_BOTS[@]}"; do
        # ACK_EMIT_TIER=1: HEAD-ack returns "<sha>:<tier>"; none/stale unchanged.
        # Compute acks AND tiers from the SAME ack-ledger pass so they are mutually
        # consistent (the core ADR 0001 invariant). A bot that bodyless-acks the
        # post-push HEAD (e.g. cubic's check-run registers fast) is paired with
        # its real D/E tier, so Invariant 3's exemption fires correctly instead of
        # fail-closed-bailing — no stale-snapshot pairing is possible.
        raw=$(ACK_EMIT_TIER=1 bash "$ACK_SCRIPT" "$bot" 2>/dev/null || echo "stale")
        ack="${raw%%:*}"
        case "$raw" in
            *:*) tier="${raw##*:}" ;;
            *)   tier="none"       ;;
        esac
        reviewer_ack_entries+=("${bot}=${ack}")
        tier_entries+=("${bot}=${tier}")
    done
    # Codex ack (Tier F) — computed from the same post-push fetch pass so it reflects
    # the new HEAD. ack-ledger.sh reads ALL_REACTIONS / HEAD_COMMITTED_DATE /
    # HEAD_PUSH_DATE which fetch-pr-state.sh exported above.
    # Fail-CLOSED to `stale` (not `none`) on ack-ledger failure so a real Codex
    # gating signal is never suppressed into a non-gating state after a successful
    # push. Matches the registered-bot `|| echo "stale"` fallback above.
    codex_raw=$(bash "$ACK_SCRIPT" chatgpt-codex-connector 2>/dev/null || echo "stale")
    RESULT_CODEX_ACK_OUT="${codex_raw%%:*}"
else
    # Degrade to all-stale acks + all-none tiers: the dispatcher retries next round.
    for bot in "${REGISTERED_ACK_BOTS[@]}"; do
        reviewer_ack_entries+=("${bot}=stale")
        tier_entries+=("${bot}=none")
    done
    # Degrade codex to stale so the dispatcher's Invariant 1 treats this as a
    # wait-round rather than a no-progress bail.
    RESULT_CODEX_ACK_OUT="stale"
fi
RESULT_REVIEWER_ACKS=$(IFS=,; echo "${reviewer_ack_entries[*]}")
RESULT_ACK_TIERS_OUT=$(IFS=,; echo "${tier_entries[*]}")

# Uniform contract: every success envelope carries result_ack_tiers and
# result_codex_ack, all computed from the SAME post-push ack-ledger pass so
# they are mutually consistent (ADR 0001). Invariant 3's bodyless-ack exemption
# fires iff a registered bot acked the post-push HEAD via tier D/E with n_total==0.
jq -nc \
    --arg sha "$RESULT_COMMIT_SHA" \
    --arg acks "$RESULT_REVIEWER_ACKS" \
    --arg tiers "$RESULT_ACK_TIERS_OUT" \
    --arg codex_ack "$RESULT_CODEX_ACK_OUT" \
    '{status:"success", result_commit_sha:$sha, result_reviewer_acks:$acks, result_ack_tiers:$tiers, result_codex_ack:$codex_ack}' || \
    emit_bail "env" "dispatcher-commit-block: final success-envelope jq call failed (jq binary missing or OOM)"
