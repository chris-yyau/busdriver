#!/usr/bin/env bash
# Part 1d (#1315): observe.sh is opt-in. The plugin must not register it, and the
# settings.json snippet in continuous-learning-v2/SKILL.md must capture both phases
# exactly as written. Every hook command runs under env -i with an allowlisted env.
set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"
# "${with_deadline[@]}" SECONDS CMD...: run CMD in its own process group (10 s, the snippet's
# timeout, so a hook Claude Code would kill cannot pass); on timeout, and
# after it exits, kill the whole group so no hook descendant outlives the test.
# shellcheck disable=SC2016  # perl source: $vars are perl's, not the shell's
with_deadline=(perl -e '
  my $t = shift; my $pid = fork; die "fork: $!" unless defined $pid;
  if (!$pid) { setpgrp(0, 0); exec @ARGV or die "exec: $!" }
  $SIG{ALRM} = sub { kill "KILL", -$pid; exit 142 };
  alarm $t; waitpid($pid, 0); my $st = $?; alarm 0; kill "KILL", -$pid;
  exit($st & 127 ? 128 + ($st & 127) : $st >> 8);
')
fail() { echo "FAIL: $*"; if [[ -s "${tmp:-}/err" ]]; then sed 's/^/  stderr: /' "$tmp/err"; fi; exit 1; }
tmp=$(mktemp -d)
proj=""
trap 'rm -rf "$tmp" ${proj:+"$proj"}' EXIT
py=$(command -v python3) || fail "python3 not on PATH"
nd=$(command -v node) || fail "node not on PATH"
# Exactly the discovered interpreters, ahead of the system ones, without bringing their
# directories' other executables along.
mkdir "$tmp/bin"
ln -s "$py" "$tmp/bin/python3"
ln -s "$nd" "$tmp/bin/node"
SAFE_PATH="$tmp/bin:/usr/bin:/bin"

# 1. No registration of observe.sh, in any event.
python3 -I - hooks/hooks.json <<'EOF' || fail "hooks/hooks.json still registers observe.sh"
import json, sys
h = json.load(open(sys.argv[1]))
hits = [ev for ev, gs in h["hooks"].items() for g in gs for x in g["hooks"]
        if "observe.sh" in " ".join([str(x.get("command", ""))] + [str(a) for a in x.get("args", [])])]
sys.exit(1 if hits else 0)
EOF
echo "OK: hooks/hooks.json does not register observe.sh"

# 2. Exactly one marked snippet, with the registration shape the plugin used.
python3 -I - skills/continuous-learning-v2/SKILL.md "$tmp/cmd" <<'EOF' || fail "SKILL.md opt-in snippet is missing or malformed"
import json, re, sys
t = open(sys.argv[1]).read()
begin = "<!-- observe-opt-in:begin -->"
blocks = re.findall(r"<!-- observe-opt-in:begin -->\n```json\n(.*?)\n```\n<!-- observe-opt-in:end -->", t, re.S)
if t.count(begin) != 1 or len(blocks) != 1:
    sys.exit("want exactly one marked json block")
h = json.loads(blocks[0])["hooks"]
if set(h) != {"PreToolUse", "PostToolUse"}:
    sys.exit("want exactly PreToolUse and PostToolUse")
for ev, phase in (("PreToolUse", "pre"), ("PostToolUse", "post")):
    gs = h[ev]
    if len(gs) != 1 or gs[0].get("matcher") != "*" or len(gs[0].get("hooks", [])) != 1:
        sys.exit(ev + ": want one '*' group holding one hook")
    x = gs[0]["hooks"][0]
    if set(x) != {"type", "command", "async", "timeout"} or x["type"] != "command" \
            or x["async"] is not True or type(x["timeout"]) is not int or x["timeout"] != 10 \
            or not isinstance(x["command"], str) or "\n" in x["command"]:
        sys.exit(ev + ": want type command, async true, timeout 10, one-line command, no args")
    open(sys.argv[2] + "." + phase, "w").write(x["command"])
EOF
echo "OK: SKILL.md holds one well-formed opt-in snippet"

home="$tmp/home"
data="$tmp/data"
mkdir -p "$home/.claude/plugins/marketplaces" "$data"
ln -s "$repo_root" "$home/.claude/plugins/marketplaces/busdriver"
printf '{"observer": {"enabled": false}}\n' > "$tmp/config.json"
# The payload cwd is a scratch repo, not the checkout: observe.sh skips cwds that contain
# observer-sessions or .claude-mem, and a checkout path is not under the test's control.
# Under /tmp, not $TMPDIR, so no inherited parent path can contain a skipped substring.
proj=$(mktemp -d /tmp/observe-opt-in-proj.XXXXXX)
git -C "$proj" init -q || fail "cannot init the scratch repo"

payload() {  # $1 = session id, $2 = hook event name -> payload file path (JSON-encoded, so any cwd is safe)
  python3 -I -c 'import json, sys
p = {"session_id": sys.argv[1], "hook_event_name": sys.argv[2], "cwd": sys.argv[3],
     "tool_name": "Bash", "tool_input": {"command": "ls"}}
if sys.argv[2] == "PostToolUse":
    p["tool_response"] = {"stdout": "ok"}    # a PreToolUse payload has no response yet
json.dump(p, open(sys.argv[4], "w"))' "$1" "$2" "$proj" "$tmp/payload.json"
}
run_doc() {  # $1 = phase, $2 = session id, $3 = data dir, $4... = NAME=VALUE for the environment (at least one)
  local phase="$1" sid="$2" dir="$3" ev=PreToolUse rc=0 cmd
  shift 3
  if [[ "$phase" = post ]]; then ev=PostToolUse; fi
  payload "$sid" "$ev"
  cmd=$(cat "$tmp/cmd.$phase")
  # Run from the user's project, as Claude Code does, not from the plugin checkout.
  (cd "$proj" && "${with_deadline[@]}" 10 env -i PATH="$SAFE_PATH" HOME="$home" CLV2_HOMUNCULUS_DIR="$dir" \
    CLV2_CONFIG="$tmp/config.json" "$@" /bin/sh -c "$cmd" <"$tmp/payload.json" >/dev/null 2>"$tmp/err") || rc=$?
  # A hook that crashes must not pass as "recorded nothing".
  [[ "$rc" -eq 0 ]] || fail "documented $phase command exited $rc"
}
count() {  # $1 = session id, $2 = event -> rows recorded; any row of that session must name Bash
  python3 -I - "$data" "$1" "$2" <<'EOF'
import json, os, stat, sys
n = 0
if not os.path.lexists(sys.argv[1]):   # a command that wrote nothing never created the dir: zero rows
    print(0); sys.exit()
for _, _, files, directory in os.fwalk(sys.argv[1]):
    for f in files:
        if not (f.startswith("observations") and f.endswith(".jsonl")):
            continue
        # Open once, check the opened descriptor, read that descriptor: no check-then-open.
        fd = os.open(f, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=directory)
        with os.fdopen(fd, "rb") as fh:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                sys.exit("not a regular file: " + f)
            raw = fh.read(1 << 20)             # bounded, in bytes: the fixture writes a few KB
            if fh.read(1):
                sys.exit("observation file over 1 MiB: " + f)
            if raw and not raw.endswith(b"\n"):
                sys.exit("unterminated observation record in " + f)
            lines = raw.split(b"\n")         # JSONL records end at \n only
            if lines and lines[-1] == b"":
                lines.pop()                    # the final record's terminator; any other blank is corrupt
            for line in lines:
                try:
                    r = json.loads(line)
                except ValueError:
                    sys.exit("corrupt observation record in " + f)
                if not isinstance(r, dict):
                    sys.exit("non-object observation record in " + f)
                if sys.argv[2] == "*":             # every row in the data dir, of any kind
                    n += 1
                    continue
                if r.get("session") != sys.argv[2]:
                    continue
                if r.get("tool") != "Bash":
                    sys.exit("row for %s names tool %r, not Bash" % (sys.argv[2], r.get("tool")))
                if r.get("event") == sys.argv[3]:
                    n += 1
print(n)
EOF
}
expect() {  # $1 = label, $2 = session, $3 = event, $4 = want
  local got
  got=$(count "$2" "$3")
  [[ "$got" = "$4" ]] || fail "$1: $3 rows for $2 = $got, want $4"
}

# 3. The documented commands record their own phase, as written.
# One tool call: both phases share a session id, as in Claude Code. A fresh data dir, so
# the total row count shows each phase added exactly its one row and nothing else.
call="$tmp/data-call"
run_doc pre s-call "$call" OPT_IN_TEST=1
data="$call" expect "documented pre" "*" any 1
data="$call" expect "documented pre" s-call tool_start 1
run_doc post s-call "$call" OPT_IN_TEST=1
data="$call" expect "documented post" "*" any 2
data="$call" expect "documented post" s-call tool_complete 1
data="$call" expect "documented post" s-call tool_start 1
echo "OK: documented commands record tool_start and tool_complete"

# 4. The pinned BUSDRIVER_PLUGIN_ROOT wins over inherited plugin-root variables.
run_doc pre s-pin-pre "$data" CLAUDE_PLUGIN_ROOT=/nonexistent/plugin BUSDRIVER_PLUGIN_ROOT=/nonexistent/plugin
expect "pinned root, pre" s-pin-pre tool_start 1
run_doc post s-pin-post "$data" CLAUDE_PLUGIN_ROOT=/nonexistent/plugin BUSDRIVER_PLUGIN_ROOT=/nonexistent/plugin
expect "pinned root, post" s-pin-post tool_complete 1
echo "OK: the pinned plugin root wins over inherited CLAUDE_PLUGIN_ROOT / BUSDRIVER_PLUGIN_ROOT"

# 5. ECC_DISABLED_HOOKS still disables one phase by hook ID.
# The disabled run gets a data dir that does not exist yet: observe.sh creates it on any
# capture, so its absence afterwards means nothing was written. Nothing is read or walked.
fresh="$tmp/data-disabled"
run_doc pre s-dis-pre "$fresh" ECC_DISABLED_HOOKS=pre:observe
if [[ -e "$fresh" || -L "$fresh" ]]; then fail "disabled pre: observe.sh created its data dir"; fi
run_doc post s-dis-post "$data" ECC_DISABLED_HOOKS=pre:observe
expect "post while pre disabled" s-dis-post tool_complete 1
fresh_post="$tmp/data-disabled-post"
run_doc post s-dis-post2 "$fresh_post" ECC_DISABLED_HOOKS=post:observe
if [[ -e "$fresh_post" || -L "$fresh_post" ]]; then fail "disabled post: observe.sh created its data dir"; fi
run_doc pre s-dis-pre2 "$data" ECC_DISABLED_HOOKS=post:observe
expect "pre while post disabled" s-dis-pre2 tool_start 1
echo "OK: ECC_DISABLED_HOOKS suppresses only the named phase, pre or post"
fresh_min="$tmp/data-minimal"
run_doc pre s-min-pre "$fresh_min" ECC_HOOK_PROFILE=minimal
run_doc post s-min-post "$fresh_min" ECC_HOOK_PROFILE=minimal
if [[ -e "$fresh_min" || -L "$fresh_min" ]]; then fail "ECC_HOOK_PROFILE=minimal: observe.sh created its data dir"; fi
echo "OK: ECC_HOOK_PROFILE=minimal suppresses both phases"
run_doc pre s-strict "$data" ECC_HOOK_PROFILE=strict
expect "strict profile, pre" s-strict tool_start 1
expect "strict profile, pre" s-strict tool_complete 0
run_doc post s-strict "$data" ECC_HOOK_PROFILE=strict
expect "strict profile, post" s-strict tool_complete 1
expect "strict profile, post" s-strict tool_start 1
echo "OK: ECC_HOOK_PROFILE=strict captures both phases"

# 6. Negative control: without the phase argument (and no CLAUDE_HOOK_EVENT_NAME),
#    observe.sh records a PreToolUse as tool_complete, so check 3 can fail.
payload s-nophase PreToolUse
rc=0
(cd "$proj" && "${with_deadline[@]}" 10 env -i PATH="$SAFE_PATH" HOME="$home" CLV2_HOMUNCULUS_DIR="$data" \
  CLV2_CONFIG="$tmp/config.json" bash "$repo_root/skills/continuous-learning-v2/hooks/observe.sh" \
  <"$tmp/payload.json" >/dev/null 2>"$tmp/err") || rc=$?
[[ "$rc" -eq 0 ]] || fail "observe.sh without a phase exited $rc"
expect "no phase argument" s-nophase tool_complete 1
expect "no phase argument" s-nophase tool_start 0
echo "OK: negative control records tool_complete without a phase"
echo "PASS"
