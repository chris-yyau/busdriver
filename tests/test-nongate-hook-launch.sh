#!/usr/bin/env bash
# #1319: non-gate hooks stay off node when they have nothing to do.
# - post-bash-pr-created: a perl pre-filter starts node only when the payload contains
#   "create" or "pr new" (a superset of the hook's own /\bgh\s+pr\s+(?:create|new)\b/ test
#   on the command).
# - Every run-with-flags registration on the tool path exports run(), so the runner never
#   falls back to spawning a second node process for it; so do the Stop hooks session-end and
#   cost-tracker, which must behave the same in-process as from their direct CLI.
set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"
fail() { echo "FAIL: $*"; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nd=$(command -v node) || fail "node not on PATH"
command -v jq >/dev/null || fail "jq not on PATH"
# Without perl the registration falls back to always starting node, so the two checks that
# assert node stays off are skipped there; the fallback itself is tested either way.
have_perl=$([ -x /usr/bin/perl ] && echo 1 || true)
[ -n "$have_perl" ] || echo "  SKIP  no /usr/bin/perl: the filter's node-off checks do not apply"
pass=0
ok() { pass=$((pass + 1)); echo "  PASS  $1"; }

cmd=$(jq -r '.hooks.PostToolUse[].hooks[].command | select(contains("post-bash-pr-created.js"))' hooks/hooks.json)
[ "$(printf '%s\n' "$cmd" | grep -c .)" -eq 1 ] || fail "expected exactly one post-bash-pr-created registration"

# A node on PATH that records each start, then runs the real one.
mkdir -p "$tmp/bin"
# With STUB_CAPTURE set it saves the stdin it was handed instead of running node.
printf '#!/bin/sh\necho x >> "%s/node-calls"\nif [ -n "$STUB_CAPTURE" ]; then cat > "%s/stdin"; exit 0; fi\nexec "%s" "$@"\n' "$tmp" "$tmp" "$nd" > "$tmp/bin/node"
chmod +x "$tmp/bin/node"

# run_reg PAYLOAD|@FILE [ENV=VAL...]: run the registration exactly as written, from a scratch project.
run_reg() {
  local payload=$1; shift
  rm -rf "$tmp/proj"; mkdir -p "$tmp/proj/.claude"; : > "$tmp/node-calls"
  (cd "$tmp/proj" && case $payload in @*) cat "${payload#@}" ;; *) printf '%s' "$payload" ;; esac \
    | env -u BUSDRIVER_STATE_DIR -u ECC_HOOK_PROFILE -u ECC_DRY_RUN -u ECC_DISABLED_HOOKS "PATH=$tmp/bin:$PATH" "CLAUDE_PLUGIN_ROOT=$repo_root" "$@" /bin/sh -c "$cmd" > "$tmp/out" 2> "$tmp/err")
}
payload() {  # COMMAND OUTPUT
  jq -cn --arg c "$1" --arg o "$2" '{tool_name:"Bash",tool_input:{command:$c},tool_output:{output:$o}}'
}
url=$'https://github.com/o/r/pull/7\n'
starts() { grep -c . "$tmp/node-calls" || true; }

for c in 'gh pr create --title t' 'cd x && gh  pr create' $'gh\tpr\tcreate' $'gh pr\ncreate -f' 'gh pr new -f' $'gh\tpr\tnew'; do
  run_reg "$(payload "$c" "$url")" || fail "registration exited non-zero for: $c"
  grep -q 'PR Grind Required' "$tmp/out" || fail "no pr-grind instruction for: $(printf %q "$c")"
done
# A JSON \u escape inside the command decodes to the same command; the filter must not miss it.
esc='{"tool_name":"Bash","tool_input":{"command":"gh pr cr\u0065\u0061te"},"tool_output":{"output":"https://github.com/o/r/pull/7\n"}}'
run_reg "$esc" || fail "registration exited non-zero for the escaped payload"
grep -q 'PR Grind Required' "$tmp/out" || fail "no pr-grind instruction for an escaped create"
for c in 'gh pr\u0020new -f' 'gh pr\u0009new' 'gh pr \u006Eew' 'gh pr n\u0065\u0077' 'gh \u0070r new'; do
  run_reg '{"tool_name":"Bash","tool_input":{"command":"'"$c"'"},"tool_output":{"output":"https://github.com/o/r/pull/7"}}' || fail "registration exited non-zero for: $c"
  grep -q 'PR Grind Required' "$tmp/out" || fail "no pr-grind instruction for: $c"
done
# perl's own startup variables (perlrun ENVIRONMENT) are cleared, so a bad inherited one cannot stop it.
run_reg "$(payload 'gh pr create' "$url")" PERL_UNICODE=bogus PERL5OPT=-Mnonexistent::module || fail "an inherited perl variable broke the filter"
grep -q 'PR Grind Required' "$tmp/out" || fail "an inherited perl variable lost the pr-grind instruction"
ok "gh pr create (spacing, tab, newline, compound, JSON escapes) still emits the instruction"

if [ -n "$have_perl" ]; then
  # Past the runner's 1 MiB cap the registration must hand over 1 MiB + 1 bytes, even when that
  # last byte is a newline, so the runner still sees the payload as truncated.
  { printf '{"tool_input":{"command":"gh pr create"},"x":"'; head -c $((1048577 - 48)) /dev/zero | tr '\0' a; printf '"\n,"y":1}'; } > "$tmp/nl"
  [ "$(head -c 1048577 "$tmp/nl" | tail -c 1 | od -An -c | tr -d ' ')" = '\n' ] || fail "fixture: byte 1048577 is not a newline"
  run_reg "@$tmp/nl" STUB_CAPTURE=1 || fail "registration exited non-zero for the capped payload"
  head -c 1048577 "$tmp/nl" > "$tmp/want"
  cmp -s "$tmp/want" "$tmp/stdin" || fail "registration handed the runner $(wc -c < "$tmp/stdin" | tr -d ' ') bytes that are not the event's first 1048577 (cap + 1)"
  ok "a capped payload keeps its cap + 1 byte, trailing newline included"
fi

# A raw NUL makes the event invalid JSON; the filter must hand it over byte for byte, not repair it.
{ printf '{"tool_name":"Bash","tool_input":{"command":"gh pr create"},"tool_output":{"output":"https://github.com/o/r/pull/7"}}'; printf '\000'; } > "$tmp/nul"
run_reg "@$tmp/nul" || fail "registration exited non-zero for the NUL payload"
! grep -q 'PR Grind Required' "$tmp/out" || fail "a payload with a raw NUL was repaired into a valid event"
run_reg "@$tmp/nul" STUB_CAPTURE=1 || fail "registration exited non-zero for the NUL payload (capture)"
cmp -s "$tmp/nul" "$tmp/stdin" || fail "the NUL payload changed on the way to the runner"
ok "a payload with a raw NUL reaches the runner byte for byte"

run_reg "$(payload 'ls' 'a b')" ECC_DRY_RUN=1 || fail "dry-run registration exited non-zero"
[ "$(starts)" -eq 1 ] && grep -q '\[DryRun\]' "$tmp/err" || fail "ECC_DRY_RUN=1 did not reach the runner's preview"
ok "ECC_DRY_RUN=1 still reaches the runner for every Bash call"

# Without /usr/bin/perl the registration falls back to the direct launch (simulated by
# pointing the registration at a perl that does not exist).
full_cmd=$cmd; cmd=${cmd//\/usr\/bin\/perl//nonexistent/no-perl}
[ "$cmd" != "$full_cmd" ] || fail "the registration no longer names /usr/bin/perl"
run_reg "$(payload 'gh pr create' "$url")" || { cmd=$full_cmd; fail "the no-perl fallback exited non-zero"; }
cmd=$full_cmd
grep -q 'PR Grind Required' "$tmp/out" || fail "the no-perl fallback lost the pr-grind instruction"
ok "without perl the registration falls back to the direct launch"

run_reg "$(payload 'gh pr create' "$url")" ECC_DISABLED_HOOKS=post:bash:pr-created || fail "disabled run exited non-zero"
! grep -q 'PR Grind Required' "$tmp/out" || fail "ECC_DISABLED_HOOKS did not disable the hook"
ok "a matching payload still goes through run-with-flags (ECC_DISABLED_HOOKS applies)"

if [ -n "$have_perl" ]; then
  mkdir -p "$tmp/evil"
# A perl or env found on PATH exits 97, which run_reg reports as a failure.
for t in perl env; do printf '#!/bin/sh\nexit 97\n' > "$tmp/evil/$t"; chmod +x "$tmp/evil/$t"; done
for c in 'ls -la' 'gh pr view 7' 'git status'; do
    run_reg "$(payload "$c" 'a b')" PERL5OPT=-Mnonexistent::module PERL_UNICODE=bogus PATH="$tmp/evil:$tmp/bin:/usr/bin:/bin" || fail "registration exited non-zero for: $c"
    [ "$(starts)" -eq 0 ] || fail "node started for a non-PR command: $c"
    [ ! -s "$tmp/out" ] || fail "unexpected stdout for: $c"
  done
  head -c 3000000 /dev/zero | tr '\0' a > "$tmp/big"
  big=$(jq -cn --rawfile o "$tmp/big" '{tool_name:"Bash",tool_input:{command:"ls"},tool_output:{output:$o}}')
  [ "${#big}" -gt 3000000 ] || fail "could not build the 3 MB payload"
  run_reg "$big" || fail "registration exited non-zero for a 3 MB payload"
  [ "$(starts)" -eq 0 ] || fail "node started for a 3 MB non-PR payload"
  ok "non-PR Bash calls (including a 3 MB one, drained) start no node and print nothing"
fi

# Every sync run-with-flags registration on the tool path names a script that exports run().
scripts=$(jq -r '.hooks | (.PreToolUse + .PostToolUse)[].hooks[] | select(.async != true) | .command
  | capture("run-with-flags\\.js\" \"[^\"]+\" \"(?<s>scripts/hooks/[^\"]+)\"")? | .s' hooks/hooks.json | sort -u)
[ -n "$scripts" ] || fail "found no run-with-flags registrations on the tool path"
for s in $scripts; do
  [ "$("$nd" -e 'process.stdout.write(typeof require(process.argv[1]).run)' "$repo_root/$s" < /dev/null)" = function ] \
    || fail "$s does not export run(): run-with-flags would spawn a second node for it"
done
ok "tool-path run-with-flags scripts export run(): $(printf '%s\n' "$scripts" | grep -c .)"

f="$tmp/a.js"; printf 'const a = 1;\nconsole.log(a);\n' > "$f"
ep=$(jq -cn --arg f "$f" '{tool_name:"Edit",tool_input:{file_path:$f}}')
out=$(printf '%s' "$ep" | env -u ECC_HOOK_PROFILE -u ECC_DRY_RUN -u ECC_DISABLED_HOOKS CLAUDE_PLUGIN_ROOT="$repo_root" "$nd" scripts/hooks/run-with-flags.js post:edit:console-warn scripts/hooks/post-edit-console-warn.js standard,strict 2> "$tmp/err")
[ "$out" = "$ep" ] || fail "console-warn did not pass the payload through"
grep -q '2: console.log(a);' "$tmp/err" || fail "console-warn did not warn: $(cat "$tmp/err")"
ok "console-warn still warns and passes the payload through"

# run() is in-process now, outside the legacy spawn's timeout: a FIFO at the edited path must not block it.
mkfifo "$tmp/p.js"
jq -cn --arg f "$tmp/p.js" '{tool_name:"Edit",tool_input:{file_path:$f}}' > "$tmp/fp.json"
fifo_rc=0
# node's spawnSync owns the deadline: it SIGKILLs its own unreaped child after 5 s, so no
# PID can be reused before it is signalled, and nothing beyond node is needed.
# shellcheck disable=SC2016  # node source: ${...} are JavaScript's, not the shell's
"$nd" -e '
  const { spawnSync } = require("child_process"); const fs = require("fs");
  const [root, out, err, input] = process.argv.slice(1);
  const env = { ...process.env, CLAUDE_PLUGIN_ROOT: root }; for (const k of ["ECC_HOOK_PROFILE", "ECC_DRY_RUN", "ECC_DISABLED_HOOKS"]) delete env[k];
  const r = spawnSync(process.execPath, [root + "/scripts/hooks/run-with-flags.js", "post:edit:console-warn", "scripts/hooks/post-edit-console-warn.js", "standard,strict"],
    { input: fs.readFileSync(input), env, timeout: 5000, killSignal: "SIGKILL" });
  fs.writeFileSync(out, r.stdout || ""); fs.writeFileSync(err, r.stderr || "");
  process.exit(r.error && r.error.code === "ETIMEDOUT" ? 142 : r.status === null ? 1 : r.status);
' "$repo_root" "$tmp/fifo-out" "$tmp/fifo-err" "$tmp/fp.json" || fifo_rc=$?
[ "$fifo_rc" -ne 142 ] || fail "console-warn blocked on a FIFO at the edited path"
[ "$fifo_rc" -eq 0 ] || fail "console-warn exited $fifo_rc on a FIFO: $(cat "$tmp/fifo-err")"
[ "$(cat "$tmp/fifo-out")" = "$(cat "$tmp/fp.json")" ] || fail "console-warn did not pass the FIFO event through"
[ ! -s "$tmp/fifo-err" ] || fail "console-warn reported an error on a FIFO: $(cat "$tmp/fifo-err")"
ok "console-warn does not block on a FIFO at the edited path"

out=$(printf '%s' "$ep" | "$nd" scripts/hooks/post-edit-console-warn.js 2> "$tmp/err")
[ "$out" = "$ep" ] && grep -q '2: console.log(a);' "$tmp/err" || fail "console-warn's direct CLI changed"
head -c 2000000 /dev/zero | tr '\0' a > "$tmp/cw-big"
[ "$("$nd" scripts/hooks/post-edit-console-warn.js < "$tmp/cw-big" | wc -c | tr -d ' ')" = 1048576 ] \
  || fail "console-warn's direct CLI no longer caps a large event at its old 1,048,576 characters"
ok "console-warn's direct CLI keeps its pre-#1319 contract (warn, pass through, same cap)"

# dev-server-block's run() decides on the same first 1,048,576 characters as its CLI (#1339): past
# the cap this event is no longer JSON, so both pass the capped text through instead of blocking.
dsb="$repo_root/scripts/hooks/pre-bash-dev-server-block.js"
jq -cn '{tool_input:{command:"npm run dev"},pad:("a" * 1100000)}' > "$tmp/dsb-big.json"
[ "$("$nd" -e 'const r = require(process.argv[1]).run(require("fs").readFileSync(process.argv[2], "utf8"));
  process.stdout.write(typeof r === "string" ? String(r.length) : "blocked")' "$dsb" "$tmp/dsb-big.json")" = 1048576 ] \
  || fail "dev-server-block's run() does not cap its input like the CLI"
[ "$("$nd" "$dsb" < "$tmp/dsb-big.json" | wc -c | tr -d ' ')" = 1048576 ] || fail "dev-server-block's CLI cap changed"
ok "dev-server-block's run() and CLI cap the event at the same 1,048,576 characters"

# In-process there is no spawnSync timeout, so a parse that never finishes (deep nesting is
# super-linear: 1,000 levels runs for minutes) must end on run()'s own 5000 ms deadline instead of
# hanging the hook (#1339); the message names the deadline, so raising it fails here. A parse that
# throws blocks rather than passes. Both probes stub the parser (to spin, or to throw), so neither
# depends on host speed or stack depth. The 12 s SIGKILL bound fails, not hangs, the suite. Every
# probe must exit 0. run() skips classification on win32 by design, so the probe does too.
if [ "$("$nd" -p process.platform)" = win32 ]; then
  ok "dev-server-block deadline probe skipped on win32 (run() does not classify there)"
else
dsb_rc=0
dsb_out=$("$nd" -e '
  const { spawnSync } = require("child_process");
  const code = "const lib = require(process.argv[4]);"
    + "if (process.argv[3] === \"spin\") lib.extractCommandSubstitutions = () => { for (;;) {} };"
    + "if (process.argv[3] === \"throw\") lib.extractCommandSubstitutions = () => { throw new RangeError(\"stub\"); };"
    + "const r = require(process.argv[1]).run(process.argv[2]);"
    + "process.stdout.write(typeof r === \"string\" ? \"pass\" : r.exitCode + \" \" + r.stderr)";
  const lib = require("path").join(require("path").dirname(process.argv[1]), "../lib/shell-substitution.js");
  const verdict = (c, mode) => {
    const r = spawnSync(process.execPath, ["-e", code, process.argv[1], JSON.stringify({ tool_input: { command: c } }), mode || "", lib],
      { encoding: "utf8", timeout: 12000, killSignal: "SIGKILL" });
    if (r.error && r.error.code !== "ETIMEDOUT") return "spawn-error " + r.error.code;
    if (r.status === null) return r.signal === "SIGKILL" ? "killed" : "signal " + r.signal;
    return r.status === 0 ? r.stdout : "exit " + r.status;
  };
  console.log([verdict("echo $(date)", "spin"), verdict("echo $(date)", "throw"), verdict("echo $(npm run dev)"), verdict("echo $(echo $(echo $(date)))")].join("|"));
' "$dsb") || dsb_rc=$?
[ "$dsb_rc" -eq 0 ] || fail "could not run the dev-server-block deadline probe (exit $dsb_rc)"
want='2 [Hook] BLOCKED: dev-server-block could not classify this command within 5000 ms; simplify or split it'
want="$want|2 [Hook] BLOCKED: dev-server-block could not classify this command: its parse failed; simplify or split it"
want="$want|2 [Hook] BLOCKED: Dev server must run in tmux for log access
[Hook] Use: tmux new-session -d -s dev \"npm run dev\"
[Hook] Then: tmux attach -t dev|pass"
[ "$dsb_out" = "$want" ] \
  || fail "dev-server-block's run() did not end a deep parse on its 5000 ms deadline, block a failed parse, and decide ordinary commands: $dsb_out"
ok "dev-server-block's run() ends a too-nested command on its 5000 ms deadline, blocks a failed parse, and still decides ordinary ones"
fi

# ADR 0066 withdrew evaluate-session: its stderr never reached Claude. Nothing registers it again.
es=$(jq '[.. | strings | select(contains("evaluate-session"))] | length' hooks/hooks.json) \
  || fail "cannot read hooks/hooks.json to check that evaluate-session stays withdrawn"
[ "$es" = 0 ] && [ ! -e scripts/hooks/evaluate-session.js ] \
  || fail "evaluate-session is registered or present again (withdrawn by ADR 0066)"
ok "evaluate-session stays withdrawn (ADR 0066)"

# ADR 0081 withdrew the pre-compaction summary: a model call per compaction that few sessions kept.
[ "$(jq '.hooks | has("PreCompact")' hooks/hooks.json)" = false ] \
  && [ ! -e scripts/hooks/pre-compact.js ] && [ ! -e scripts/lib/llm-summary.js ] \
  || fail "a PreCompact hook or the summary code is present again (withdrawn by ADR 0081)"
ok "pre-compact stays withdrawn (ADR 0081)"

# Every run-with-flags registration, on any event, names a script that exports run(). The
# exceptions are listed here so a new one is caught: session-start runs at most
# once per session; mcp-health-check runs only on MCP tool calls, and its own crash path exits 0,
# which an in-process run() would turn into a block on its fail-closed registration.
no_run='scripts/hooks/session-start.js scripts/hooks/mcp-health-check.js'
# Every mention of run-with-flags.js in a command (shell or perl list form, but not a [ -f ... ]
# existence test) must parse; one that does not prints "!unparsed", which no script path can
# equal, and fails the check. Gate registrations reach the runner through sanitized-node.sh, as
# a contained-launch.sh argument list (#1339): after sanitized-node.sh and its one optional --fail-open, ID SCRIPT PROFILES.
all=$(jq -r '.hooks[][].hooks[]
  | ((.command | select(contains("run-with-flags.js"))
      | [scan("run-with-flags\\.js\"(?: |, )\"[^\"]+\"(?: |, )\"(scripts/hooks/[^\"]+)\"")[0]] as $s
      | if ($s | length) == ([scan("run-with-flags\\.js(?!\" \\])")] | length) then $s[] else "!unparsed" end),
     (select(.command | contains("sanitized-node.sh")) | "!unparsed"),
     ((.args // []) | select(any(.[]; tostring | test("sanitized-node\\.sh|run-with-flags\\.js"))) | map(tostring) as $a
      | [range($a | length) | select($a[.] | endswith("/sanitized-node.sh"))] as $i
      | if ($i | length) != 1 then "!unparsed" else
          ($a[$i[0] + 1:] | if .[0] == "--fail-open" then .[1:] else . end) as $r
          | if ($r | length) == 3 and ($r[1] | startswith("scripts/hooks/")) and ($r[0] | startswith("scripts/") | not)
            then $r[1] else "!unparsed" end end))' hooks/hooks.json | sort -u)
! printf '%s\n' "$all" | grep -qx '!unparsed' \
  || fail "a run-with-flags registration does not parse as: run-with-flags.js \"ID\" \"scripts/hooks/...\", or as sanitized-node.sh args naming one scripts/hooks/ script"
[ -n "$all" ] || fail "found no run-with-flags registrations"
n=0
for s in $all; do
  case " $no_run " in *" $s "*) continue ;; esac
  [ "$("$nd" -e 'process.stdout.write(typeof require(process.argv[1]).run)' "$repo_root/$s" < /dev/null)" = function ] \
    || fail "$s does not export run(): run-with-flags would spawn a second node for it"
  n=$((n + 1))
done
ok "run-with-flags scripts export run() on every event: $n (exempt: $no_run)"

# session-end and cost-tracker give the same result through the runner (in-process) as their direct CLI.
mkdir -p "$tmp/tr"; tr_file="$tmp/tr/0123abcd-0000-4000-8000-00000000beef.jsonl"
{ jq -cn '{type:"user",message:{role:"user",content:"fix the flaky test"}}'
  jq -cn '{type:"assistant",message:{model:"claude-opus-5-5",usage:{input_tokens:1000,output_tokens:2000,cache_creation_input_tokens:0,cache_read_input_tokens:0},content:[{type:"tool_use",name:"Edit",input:{file_path:"/x/a.js"}}]}}'
} > "$tr_file"
sp=$(jq -cn --arg t "$tr_file" '{session_id:"s1319",transcript_path:$t,hook_event_name:"Stop"}')
# The runner is called with the hook id and profiles of the one Stop registration naming the
# script, which must be async: a second registration, sync or not, would double its work.
stop_reg() {  # SCRIPT -> "ID PROFILES"
  jq -r --arg s "$1" '[.hooks.Stop[].hooks[] | select(.command | contains($s))] | if length == 1 and .[0].async == true then . else [] end
    | [.[].command | capture("^node \"[$][{]CLAUDE_PLUGIN_ROOT[}]/scripts/hooks/run-with-flags\\.js\" \"(?<id>[^\"]+)\" \"(?<s>[^\"]+)\" \"(?<p>[^\"]+)\"$")?
    | select(.s == $s)] | if length == 1 then .[0] | "\(.id) \(.p)" else empty end' hooks/hooks.json
}
stop_hook() {  # MODE(runner|cli) SCRIPT HOME [HARNESS_COST_JSON]
  local h=$3 reg; rm -rf "$h"; mkdir -p "$h/tmp"
  [ -z "${4:-}" ] || printf '%s' "$4" > "$h/tmp/harness-cost-s1319.json"
  if [ "$1" = runner ]; then
    reg=$(stop_reg "$2"); [ -n "$reg" ] || fail "$2 is not named by exactly one Stop registration, an async run-with-flags one"
    set -- "$repo_root/scripts/hooks/run-with-flags.js" "${reg% *}" "$2" "${reg#* }"
  else set -- "$repo_root/$2"; fi
  # TMPDIR too: cost-tracker prefers a harness-cost file in os.tmpdir() over the transcript sum.
  # The preload records every node process start, the runner's and any child it spawns.
  : > "$h.starts"
  printf '%s' "$sp" | (cd "$tmp/tr" && env -u ECC_HOOK_PROFILE -u ECC_DRY_RUN -u ECC_DISABLED_HOOKS -u CLAUDE_TRANSCRIPT_PATH \
    HOME="$h" TMPDIR="$h/tmp" ECC_AGENT_DATA_HOME="$h/.claude" CLAUDE_PLUGIN_ROOT="$repo_root" \
    NODE_OPTIONS='--require ./count-start.js' STARTS_FILE="$h.starts" "$nd" "$@") > "$h.out" 2> "$h.err"
}
# Relative to the hooks' cwd ($tmp/tr), so NODE_OPTIONS never has to carry the temp path.
printf '%s\n' 'require("fs").appendFileSync(process.env.STARTS_FILE, "x\n");' > "$tmp/tr/count-start.js"
for m in runner cli; do
  stop_hook $m scripts/hooks/session-end.js "$tmp/se-$m" || fail "session-end ($m) exited non-zero: $(cat "$tmp/se-$m.err")"
  f=$(ls "$tmp/se-$m/.claude/session-data/"*-0000beef-session.tmp 2>/dev/null) || fail "session-end ($m) wrote no session file"
  grep -q '^- fix the flaky test$' "$f" && grep -q '^- /x/a.js$' "$f" && grep -q '^Edit$' "$f" \
    || fail "session-end ($m) summary is missing the task, file or tool: $(cat "$f")"
  stop_hook $m scripts/hooks/cost-tracker.js "$tmp/ct-$m" || fail "cost-tracker ($m) exited non-zero: $(cat "$tmp/ct-$m.err")"
  for x in se ct; do [ "$(grep -c . "$tmp/$x-$m.starts")" -eq 1 ] || fail "$x ($m) started $(grep -c . "$tmp/$x-$m.starts") node processes, not 1"; done
  [ "$(cat "$tmp/ct-$m.out")" = "$sp" ] || fail "cost-tracker ($m) did not pass the event through"
  jq -c 'del(.timestamp)' "$tmp/ct-$m/.claude/metrics/costs.jsonl" > "$tmp/ct-$m.row" || fail "cost-tracker ($m) wrote no row"
  [ "$(grep -c . "$tmp/ct-$m.row")" -eq 1 ] || fail "cost-tracker ($m) did not append exactly one row: $(cat "$tmp/ct-$m.row")"
done
[ "$(cat "$tmp/se-runner.out")" = "$sp" ] || fail "session-end through the runner did not pass the event through"
[ ! -s "$tmp/se-cli.out" ] || fail "session-end's direct CLI started printing to stdout"
cmp -s "$tmp/ct-runner.row" "$tmp/ct-cli.row" || fail "cost-tracker rows differ: $(cat "$tmp/ct-runner.row") vs $(cat "$tmp/ct-cli.row")"
jq -e '.session_id == "s1319" and .model == "claude-opus-5-5" and .output_tokens == 2000 and .estimated_cost_usd == 0.044' "$tmp/ct-runner.row" > /dev/null \
  || fail "cost-tracker row is wrong: $(cat "$tmp/ct-runner.row")"
ok "session-end and cost-tracker run in the runner's own node and write what their CLI writes"

# A fresh regular harness-cost cache still overrides the transcript estimate (0.044) in-process.
stop_hook runner scripts/hooks/cost-tracker.js "$tmp/ct-hc" "{\"ts\":$(date +%s),\"cost_usd\":1.2345}" \
  || fail "cost-tracker exited non-zero with a harness-cost cache: $(cat "$tmp/ct-hc.err")"
jq -e '.estimated_cost_usd == 1.2345' "$tmp/ct-hc/.claude/metrics/costs.jsonl" > /dev/null \
  || fail "cost-tracker ignored the harness-cost cache: $(cat "$tmp/ct-hc/.claude/metrics/costs.jsonl")"
ok "cost-tracker prefers a fresh harness-cost cache over the transcript estimate"

# Rows are cumulative, so a named transcript that cannot be read (here: missing) writes no zeroed
# row, unless a fresh harness-cost cache still gives the session's billed total.
sp_ok=$sp
sp=$(jq -cn --arg t "$tmp/tr/missing.jsonl" '{session_id:"s1319",transcript_path:$t,hook_event_name:"Stop"}')
stop_hook runner scripts/hooks/cost-tracker.js "$tmp/ct-miss" || fail "cost-tracker exited non-zero on a missing transcript"
[ ! -s "$tmp/ct-miss/.claude/metrics/costs.jsonl" ] \
  || fail "cost-tracker wrote a zeroed row for a missing transcript: $(cat "$tmp/ct-miss/.claude/metrics/costs.jsonl")"
stop_hook runner scripts/hooks/cost-tracker.js "$tmp/ct-misshc" "{\"ts\":$(date +%s),\"cost_usd\":2.5}" \
  || fail "cost-tracker exited non-zero on a missing transcript with a harness-cost cache"
[ "$(grep -c . "$tmp/ct-misshc/.claude/metrics/costs.jsonl" 2>/dev/null)" = 1 ] \
  && jq -e '.estimated_cost_usd == 2.5' "$tmp/ct-misshc/.claude/metrics/costs.jsonl" > /dev/null \
  || fail "cost-tracker dropped the harness cost for a missing transcript: $(cat "$tmp/ct-misshc/.claude/metrics/costs.jsonl" 2>&1)"
sp=$sp_ok
ok "a missing transcript writes no zeroed row, but a fresh harness cost is still recorded"

# A Stop payload over the runner's 1 MiB cap is never echoed cut mid-JSON, and the hook still exits 0.
head -c 1100000 /dev/zero | tr '\0' a > "$tmp/pad"
jq -cn --arg t "$tr_file" --rawfile p "$tmp/pad" '{session_id:"s1319",transcript_path:$t,last_assistant_message:$p}' > "$tmp/bigstop"
sp=$(cat "$tmp/bigstop")
stop_hook runner scripts/hooks/cost-tracker.js "$tmp/ct-big" || fail "cost-tracker exited non-zero on a truncated event"
[ ! -s "$tmp/ct-big.out" ] || fail "cost-tracker echoed a truncated event"
grep -q 'cost-tracker: stdin exceeded 1MB' "$tmp/ct-big.err" || fail "cost-tracker did not note the truncation: $(cat "$tmp/ct-big.err")"
stop_hook runner scripts/hooks/session-end.js "$tmp/se-big" || fail "session-end exited non-zero on a truncated event"
[ ! -s "$tmp/se-big.out" ] || fail "session-end echoed a truncated event"
ok "a truncated Stop event is not echoed and both hooks exit 0"

# A FIFO at transcript_path (or cost-tracker's harness-cost cache) must not block either Stop hook:
# run() is in-process, outside the legacy spawn's timeout.
mkfifo "$tmp/tr/fifo.jsonl"
jq -cn --arg t "$tmp/tr/fifo.jsonl" '{session_id:"s1319",transcript_path:$t,hook_event_name:"Stop"}' > "$tmp/fifostop"
for s in scripts/hooks/session-end.js scripts/hooks/cost-tracker.js; do
  reg=$(stop_reg "$s"); [ -n "$reg" ] || fail "$s is not named by exactly one async Stop registration"
  h="$tmp/ff-${s##*/}"; rm -rf "$h"; mkdir -p "$h/tmp"
  mkfifo "$h/tmp/harness-cost-s1319.json"
  ff_rc=0
  "$nd" -e '
    const { spawnSync } = require("child_process"); const fs = require("fs");
    const [root, home, input, id, script, prof] = process.argv.slice(1);
    const env = { ...process.env, CLAUDE_PLUGIN_ROOT: root, HOME: home, TMPDIR: home + "/tmp", ECC_AGENT_DATA_HOME: home + "/.claude" };
    for (const k of ["ECC_HOOK_PROFILE", "ECC_DRY_RUN", "ECC_DISABLED_HOOKS", "CLAUDE_TRANSCRIPT_PATH"]) delete env[k];
    const r = spawnSync(process.execPath, [root + "/scripts/hooks/run-with-flags.js", id, script, prof],
      { input: fs.readFileSync(input), env, timeout: 5000, killSignal: "SIGKILL" });
    fs.writeFileSync(home + ".out", r.stdout || ""); fs.writeFileSync(home + ".err", r.stderr || "");
    process.exit(r.error && r.error.code === "ETIMEDOUT" ? 142 : r.status === null ? 1 : r.status);
  ' "$repo_root" "$h" "$tmp/fifostop" "${reg% *}" "$s" "${reg#* }" || ff_rc=$?
  [ "$ff_rc" -ne 142 ] || fail "$s blocked on a FIFO at transcript_path"
  [ "$ff_rc" -eq 0 ] || fail "$s exited $ff_rc on a FIFO at transcript_path"
  [ "$(cat "$h.out")" = "$(cat "$tmp/fifostop")" ] || fail "$s did not pass the FIFO event through"
done
# Exit 0 alone would pass a hook that threw and swallowed it: both must still do their work,
# treating the FIFO as an unreadable transcript (cost-tracker by writing no row).
se_h="$tmp/ff-session-end.js"
grep -qi 'error' "$se_h.err" && fail "session-end reported an error on a FIFO: $(cat "$se_h.err")"
set -- "$se_h/.claude/session-data/"*-session.tmp
[ "$#" -eq 1 ] && [ -f "$1" ] || fail "session-end wrote no session file for a FIFO transcript"
grep -q '^## Current State$' "$1" || fail "session-end did not write the no-summary template: $(cat "$1")"
ct_rows="$tmp/ff-cost-tracker.js/.claude/metrics/costs.jsonl"
# Rows are cumulative per session: a zeroed row for an unreadable transcript would erase the session's total.
[ ! -s "$ct_rows" ] || fail "cost-tracker appended a row for an unreadable (FIFO) transcript: $(cat "$ct_rows")"
grep -qi 'error' "$tmp/ff-cost-tracker.js.err" && fail "cost-tracker reported an error on a FIFO: $(cat "$tmp/ff-cost-tracker.js.err")"
ok "neither Stop hook blocks on a FIFO at transcript_path or the harness-cost cache, and each handles it as an unreadable transcript"

echo "$pass passed"
