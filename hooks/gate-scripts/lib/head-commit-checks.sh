# shellcheck shell=bash
# The checks of ONE commit, read from the commit object itself (#1384, #1406). Sourced by
# scripts/pr-grind-check-wait.sh, hooks/gate-scripts/pre-merge-gate.sh and pr-grind's
# completion step, so the three count the same rows.
# `gh pr checks` reads the PR's head at query time and its rows name no commit, so
# a head that moved A->B->A between two head checks could have B's results counted for A.
# The rows are read from the commit object instead, and keep the
# <name>\t<bucket>\t<elapsed>\t<link> shape relevant-check-status.sh reads. The state->bucket
# map is gh 2.107's (pkg/cmd/pr/checks/aggregate.go), read by node type: a CheckRun's own
# name, and its conclusion once COMPLETED (any other status is pending); a StatusContext's
# context and state, where only SUCCESS passes and ERROR or FAILURE fails. gh's de-duplication is not copied: the
# commit's rollup already holds only the latest attempt of each job (a re-run replaces the
# earlier attempt; seen on three re-run commits against the REST filter=all list), so every
# node counts, including same-named jobs and the same workflow run for two events. Two
# separate runs of one workflow for one commit and event are kept too (CodeQL's two dynamic
# runs on 8a109e21). They are not de-duplicated: workflow and event do not prove the newer
# run replaces the older one (two workflow_dispatch runs can take different inputs), so an
# older failure stays counted, which blocks rather than passes.
# Control characters in a name or link become spaces, so an app-chosen name cannot forge a
# row or carry a terminal escape, and a name holding one counts as failed, so it cannot pass as another
# name. Pages whose nodes do not add up to the connection's totalCount (the rollup changed
# between pages, or a page repeats), the same node id twice, a page cut short (hasNextPage left true), a later page with no rollup, a missing
# rollup field, a page without a node list, a page carrying GraphQL errors, or a node that is
# not a CheckRun or StatusContext with a name (and a string or null conclusion) is a parse failure; only a lone null rollup means the commit has no checks.
# Accepted residual (#1447): over 100 contexts, a rerun on the same commit between pages can
# leave an earlier result in the rows; no client read closes that, as a rerun just after any
# read shows.
# shellcheck disable=SC2016  # GraphQL variables, not shell
HEAD_CHECKS_QUERY='query($owner:String!,$name:String!,$oid:GitObjectID!,$endCursor:String){repository(owner:$owner,name:$name){object(oid:$oid){__typename ...on Commit{oid statusCheckRollup{contexts(first:100,after:$endCursor){totalCount nodes{__typename ...on StatusContext{id context state targetUrl} ...on CheckRun{id name status conclusion detailsUrl}} pageInfo{hasNextPage endCursor}}}}}}}'
# shellcheck disable=SC2016  # jq program, not shell
HEAD_CHECKS_JQ='
if type != "array" or length == 0 then error("no pages") else . end
| if any(.[]; type != "object" or ((.errors // []) | length) > 0) then error("a page carries GraphQL errors") else . end
| [.[].data.repository.object] as $o
| if all($o[]; type == "object" and .__typename == "Commit" and (.oid | type) == "string" and (.oid | ascii_downcase) == ($oid | ascii_downcase) and has("statusCheckRollup"))
  then . else error("not the commit asked for, or no statusCheckRollup field") end
| [$o[].statusCheckRollup] as $r
| if ($r | length) == 1 and $r[0] == null then []
  elif all($r[]; . != null and (.contexts.nodes | type) == "array"
          and (.contexts.pageInfo.hasNextPage | type) == "boolean")
       and all($r[:-1][]; .contexts.pageInfo.hasNextPage == true)
       and $r[-1].contexts.pageInfo.hasNextPage == false
       and all($r[]; .contexts.totalCount == $r[0].contexts.totalCount)
       and ([$r[].contexts.nodes[]] | length) == $r[0].contexts.totalCount
  then [$r[].contexts.nodes[]]
  else error("incomplete or malformed check pages") end
| if all(.[]; type == "object"
      and ((.__typename == "CheckRun" and (.name | type) == "string" and (.status | type) == "string"
            and has("conclusion") and (.conclusion == null or (.conclusion | type) == "string"))
        or (.__typename == "StatusContext" and (.context | type) == "string" and (.state | type) == "string"))
      and ((if .__typename == "CheckRun" then .name else .context end) | length) > 0)
  then . else error("a check node is not a CheckRun or StatusContext with a name") end
| if all(.[]; (.id | type) == "string" and (.id | length) > 0) and (map(.id) | unique | length) == length
  then . else error("check nodes without an id, or one node twice") end
| .[]
| (if .__typename == "CheckRun" then .name else .context end) as $n
| (if ($n | test("[[:cntrl:]]")) then "fail"
   elif .__typename == "StatusContext" then
     (if .state == "SUCCESS" then "pass"
      elif .state == "ERROR" or .state == "FAILURE" then "fail"
      else "pending" end)
   elif .status != "COMPLETED" then "pending"
   elif .conclusion == "SUCCESS" then "pass"
   elif .conclusion == "SKIPPED" or .conclusion == "NEUTRAL" then "skipping"
   elif .conclusion == "FAILURE" or .conclusion == "TIMED_OUT" or .conclusion == "ACTION_REQUIRED" then "fail"
   elif .conclusion == "CANCELLED" then "cancel"
   else "pending" end) as $b
| [ $n,
    $b,
    "",
    ((if .__typename == "CheckRun" then .detailsUrl else .targetUrl end) // "" | tostring) ]
| map(gsub("[[:cntrl:]]"; " ")) | join("\t")'
# head_commit_checks OID GH [GH-API-ARGS...]: print OID's check rows, one per line. GH runs gh
# from the right checkout (a command or a function); GH-API-ARGS name the repository: the
# owner and name GraphQL variables, and --hostname where the caller pins one. Returns non-zero
# when gh fails or its answer does not parse, and then prints nothing: the jq program checks
# every page before it prints a row.
head_commit_checks() {
  local oid="$1" gh="$2" pages
  shift 2
  pages=$("$gh" api graphql "$@" -f oid="$oid" -f query="$HEAD_CHECKS_QUERY") || return 1
  printf '%s' "$pages" | jq -rs --arg oid "$oid" "$HEAD_CHECKS_JQ"
}
