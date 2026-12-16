# Out-of-scope dismissals: the commands

The `pr-grinder` worker reads this before its first dismissal in a round. The reasons, the caps and the ledger format are in `agents/pr-grinder.md` Step 3, "Out-of-Scope-Acknowledged Workflow"; "the table above" below means the reason table there. This file holds only the commands.

**Safe interpolation (READ FIRST — both paths below depend on this).** The bot's verbatim rationale is attacker-controllable text — a finding body can contain `$(...)`, backticks, embedded quotes, or `--`-prefixed strings that look like CLI flags. NEVER paste finding text directly into a `gh issue create --body "...<rationale>..."` template literal at compose time; the worker's bash interpreter will execute `$(...)` / backticks at parse time before gh ever runs. Mirror the PR #86 RECOVERY_INLINE defense: bind every attacker-controlled field to a shell variable FIRST, then pass it via `"$VAR"` (where bash's one-pass expansion treats the value as literal data) or `--body-file -` via a heredoc-fed stdin. The snippets below assume the worker iterates Step 2's Source 2 stream (the `{threadId, path, line, body, permalink, summary, comments: [...]}` projection from the GraphQL query — note the top-level `body`/`permalink`/`summary` derived from the LAST comment in the thread, which is the most recent bot post) one finding at a time, binding each JSON object to a per-finding `$finding` shell variable — that's the producer for `$THREAD_ID`, `$BOT_RATIONALE`, `$THREAD_PERMALINK`, and `$SUMMARY`. `$REASON` is set by the worker's classification step (one of the 6 enumerated reasons in the table above), not extracted from `$finding`. The audit-only block additionally needs `$RATIONALE` (worker-composed substantive reply prose, NOT the bot's verbatim text — that's why it's named differently from the spawn block's `$BOT_RATIONALE`).

**For spawn reasons** (`schema-refactor`, `external-research`, `follow-up-deferred`, and *material* `cross-cutting-style`):

```bash
# Bind attacker-controllable fields to shell vars FIRST. $finding is the
# per-finding JSON object the worker iterates from Step 2's Source 2
# stream (one node per actionable thread). The Step 2 query exposes
# `threadId`, `body`, `permalink`, and `summary` at the top level of each
# projected node — `body` is the LAST comment's body (most recent bot
# post in the thread), `permalink` is that comment's URL, `summary` is
# the same body whitespace-collapsed and head-truncated to 80 chars.
# Extract them here per-finding. The trailing `tr -d` re-sanitizes
# SUMMARY for shell-active chars not stripped by the GraphQL gsub
# (backticks, $, ", \) — defense in depth before the value lands in a
# `--title` flag. $REASON is the worker's classification (one of the 6
# enumerated reasons in the table above), not extracted from $finding.
THREAD_ID=$(jq -r '.threadId' <<<"$finding")
BOT_RATIONALE=$(jq -r '.body' <<<"$finding")
THREAD_PERMALINK=$(jq -r '.permalink' <<<"$finding")
SUMMARY=$(jq -r '.summary' <<<"$finding" \
  | tr -d '\n`$"\\' | head -c 80)
REASON="<one of: schema-refactor | external-research | follow-up-deferred | cross-cutting-style>"

# 1. Spawn the follow-up issue. Compose the body via heredoc bound to a
#    variable — heredoc expansion is one-pass over $VAR contents and
#    does NOT re-evaluate $(...)/backticks inside the expanded value.
#    Pass via --body-file - so gh reads from stdin (no second shell pass).
#    --json number --jq .number returns the issue number directly,
#    avoiding regex parsing of the human-formatted URL output.
BODY=$(cat <<EOF
Spawned from $THREAD_PERMALINK.

<bot>'s rationale (verbatim):

> $BOT_RATIONALE

Worker classification: $REASON.
EOF
)

ISSUE_NUMBER=$(printf '%s' "$BODY" | gh issue create \
  --title "<bot> finding from PR #${PR_NUMBER}: ${SUMMARY}" \
  --body-file - \
  --label "from-pr-grind,scope-deferred" \
  --json number --jq '.number' 2>/dev/null) || {
    echo "❌ gh issue create failed for thread $THREAD_ID" >&2
    exit 1
}
[[ "$ISSUE_NUMBER" =~ ^[0-9]+$ ]] || {
    echo "❌ unexpected gh issue create output: '$ISSUE_NUMBER'" >&2
    exit 1
}

# 2. Reply on the original thread, linking the spawned issue.
#    `gh api graphql -f` treats the value as literal (no shell pass), so
#    REPLY_BODY's content is safe even with attacker-controlled text.
REPLY_BODY="pr-grind: out-of-scope ($REASON) — tracked as #${ISSUE_NUMBER}"
gh api graphql -f query='
  mutation($threadId: ID!, $body: String!) {
    addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $threadId, body: $body}) {
      comment { id }
    }
  }
' -f threadId="$THREAD_ID" -f body="$REPLY_BODY" >/dev/null || {
    echo "❌ thread-reply mutation failed for $THREAD_ID" >&2
    exit 1
}

# 3. Resolve the thread. The bot's stale signal clears via
#    scripts/ack-ledger.sh tier A (resolved threads count toward HEAD-ack
#    same as outdated threads) — or, for kody-ai, Tier K, where an outdated
#    thread does not count until it is resolved.
gh api graphql -f query='
  mutation($threadId: ID!) {
    resolveReviewThread(input: {threadId: $threadId}) {
      thread { isResolved }
    }
  }
' -f threadId="$THREAD_ID" >/dev/null || {
    echo "❌ resolveReviewThread failed for $THREAD_ID" >&2
    exit 1
}

# 4. Track the spawned issue. Validated numeric only — empty or
#    malformed values would corrupt RESULT_ISSUES_SPAWNED's
#    comma-separated parse (an empty token inflates the dispatcher's
#    Invariant-4 spawn counter and could trip the cap prematurely).
SPAWNED_ISSUES+=("$ISSUE_NUMBER")
```

**For audit-only reasons** (`pre-existing-on-touched-line`, `false-positive`, and non-material `cross-cutting-style`):

```bash
# Bind THREAD_ID + REASON + RATIONALE per the safe-interpolation pattern
# above. $finding is the per-finding JSON iterand from Step 2's Source 2
# stream (same as the spawn block). RATIONALE is worker-composed text
# (NOT the bot's verbatim — that's why it's named differently from the
# spawn block's $BOT_RATIONALE); it must be a single line and SHOULD
# cite specific code (false-positive especially — "I disagree" is not
# enough; the dispatcher anti-pattern table calls this out as a misuse
# signal). $REASON is the worker's classification.
THREAD_ID=$(jq -r '.threadId' <<<"$finding")
REASON="<one of: cross-cutting-style | pre-existing-on-touched-line | false-positive>"
RATIONALE=$(printf '%s' "<one-sentence rationale citing the code or the PR's scope>" \
  | tr -d '\n')

# 1. Reply on the thread with a substantive rationale.
REPLY_BODY="pr-grind: out-of-scope ($REASON) — $RATIONALE"
gh api graphql -f query='
  mutation($threadId: ID!, $body: String!) {
    addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $threadId, body: $body}) {
      comment { id }
    }
  }
' -f threadId="$THREAD_ID" -f body="$REPLY_BODY" >/dev/null || {
    echo "❌ thread-reply mutation failed for $THREAD_ID" >&2
    exit 1
}

# 2. Resolve the thread.
gh api graphql -f query='
  mutation($threadId: ID!) {
    resolveReviewThread(input: {threadId: $threadId}) {
      thread { isResolved }
    }
  }
' -f threadId="$THREAD_ID" >/dev/null || {
    echo "❌ resolveReviewThread failed for $THREAD_ID" >&2
    exit 1
}
```
