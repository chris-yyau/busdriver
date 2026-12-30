<!-- Moved verbatim from SKILL.md (#1316). -->

# Dispatcher commit-block contract

What `scripts/dispatcher-commit-block.sh` takes and prints. The optional inputs a dispatcher sets, the bail envelope and the exit codes stay in `skills/pr-grind/SKILL.md`.

## Inputs

Inputs (env vars, required):
- `WORKTREE_DIR`, `CLAUDE_PLUGIN_ROOT`, `PR_NUMBER`, `RESULT_STATUS`, `RESULT_FIXES`.
- `PR_HEAD_HOST`, `PR_HEAD_OWNER`, `PR_HEAD_NAME` (#890) — the PR's home repository from Step 0's `pr-head-identity.sh`. Validated on every invocation before routing; missing or malformed → `env` bail. The fix-round push goes only to named `origin` whose single effective push URL is this repository, as `NEW_COMMIT_SHA:refs/heads/<branch>` (no upstream, `pushDefault` or `push.default` dependence). Every post-commit push bail carries a `[full_ref=… NEW_COMMIT_SHA=… pr_number=… push_dest_id=… push_repo_id=… pre_push_tip=… tip_lookup=…]` trailer for "Push bail recovery (manual only)".

Inputs (env vars, optional; the rest are listed on the page):
- `PRIOR_COMMIT_SHA` - the last FIX-round's reported commit SHA (dispatcher state, default `none`; retained across wait-rounds, which report `none`). The wait-round landed-fix check (#668) uses it to bind the reported SHA to THIS round: a clean-index invocation whose pinned HEAD equals `PRIOR_COMMIT_SHA` is sitting on an already-counted fix and must report `none`, never double-count it.

## Outputs

Every success envelope carries `result_ack_tiers` AND `result_codex_ack`, ALWAYS computed from the same ack-ledger pass as `result_reviewer_acks` (ADR 0001 core invariant — they are never desynced):
- Success (fix-round): `{"status":"success","result_commit_sha":"<sha>","result_reviewer_acks":"login=value,...","result_ack_tiers":"login=tier,...","result_codex_ack":"<sha|stale|none>"}` — post-push synthesis computes acks, tiers, AND codex_ack from one ack-ledger pass over the new HEAD. Degrades to all-`stale` acks + all-`none` tiers + `"stale"` codex_ack if the post-push GitHub-state fetch fails (stale-codex on degraded fetch prevents Invariant 1 from misclassifying as no-progress).
- Success (wait-round): `{"status":"success","result_commit_sha":"none","result_reviewer_acks":"login=value,...","result_ack_tiers":"login=tier,...","result_codex_ack":"<sha|stale|none>"}` — refreshes acks, tiers, AND codex_ack from one ack-ledger pass, so a bot that bodyless-acks HEAD (e.g. <bot>=<sha> tier=D) is exemptible even while slower bots stay stale. Codex ack reflects the current reaction state.
- Success (clean pass-through): `{"status":"success","result_commit_sha":"none","result_reviewer_acks":"login=value,...","result_ack_tiers":"<worker RESULT_ACK_TIERS verbatim>","result_codex_ack":"<worker RESULT_CODEX_ACK verbatim>"}` — passes the worker's acks, tiers, AND codex_ack through unchanged (one worker Step 6.5 pass). Falls back to all-`none` tiers / `"none"` codex_ack only if the caller omitted the respective tags (fail-CLOSED for tiers; `"none"` default for codex is safe on clean path since a stale Codex would block clean).
