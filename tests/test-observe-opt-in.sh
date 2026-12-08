#!/usr/bin/env bash
# Part 1d (#1315): observe.sh is opt-in. The plugin must not register it, and the
# settings.json snippet in continuous-learning-v2/SKILL.md must capture both phases
# exactly as written. Every hook command runs under env -i with an allowlisted env.
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"
fail() { echo "FAIL: $*"; if [[ -s "${tmp:-}/err" ]]; then sed 's/^/  stderr: /' "$tmp/err"; fi; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
py=$(command -v python3) || fail "python3 not on PATH"
nd=$(command -v node) || fail "node not on PATH"
SAFE_PATH="/usr/bin:/bin:$(dirname "$py"):$(dirname "$nd")"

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
proj="$tmp/proj"
mkdir -p "$proj"
git -C "$proj" init -q || fail "cannot init the scratch repo"

payload() {  # $1 = session id, $2 = hook event name -> payload file path (JSON-encoded, so any cwd is safe)
  python3 -I -c 'import json, sys
json.dump({"session_id": sys.argv[1], "hook_event_name": sys.argv[2], "cwd": sys.argv[3],
           "tool_name": "Bash", "tool_input": {"command": "ls"}, "tool_response": {"stdout": "ok"}},
          open(sys.argv[4], "w"))' "$1" "$2" "$proj" "$tmp/payload.json"
}
run_doc() {  # $1 = phase, $2 = session id, $3 = one extra NAME=VALUE for the environment
  local ev=PreToolUse rc=0 cmd
  if [[ "$1" = post ]]; then ev=PostToolUse; fi
  payload "$2" "$ev"
  cmd=$(cat "$tmp/cmd.$1")
  env -i PATH="$SAFE_PATH" HOME="$home" CLV2_HOMUNCULUS_DIR="$data" CLV2_CONFIG="$tmp/config.json" "$3" \
    /bin/sh -c "$cmd" <"$tmp/payload.json" >/dev/null 2>"$tmp/err" || rc=$?
  # A hook that crashes must not pass as "recorded nothing".
  [[ "$rc" -eq 0 ]] || fail "documented $1 command exited $rc"
}
count() {  # $1 = session id, $2 = event -> rows recorded
  python3 -I - "$data" "$1" "$2" <<'EOF'
import json, os, sys
if os.path.islink(sys.argv[1]) or not os.path.isdir(sys.argv[1]):
    sys.exit("data dir is not a plain directory")
n = 0
for d, _, files in os.walk(sys.argv[1]):   # nested directory links are not followed
    for f in files:
        if f.startswith("observations") and f.endswith(".jsonl"):
            # Regular files only, never through a link, never blocking on a FIFO.
            fd = os.open(os.path.join(d, f), os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
            fh = os.fdopen(fd, "r", errors="replace")
            if os.fstat(fd).st_mode & 0o170000 != 0o100000:
                sys.exit("not a regular file: " + os.path.join(d, f))
            for line in fh:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if isinstance(r, dict) and r.get("session") == sys.argv[2] and r.get("event") == sys.argv[3]:
                    n += 1
print(n)
EOF
}
digest() {  # fingerprint of every entry under the data dir; never opens a non-regular file
  python3 -I - "$data" <<'EOF'
import hashlib, os, sys
root = sys.argv[1]
if os.path.islink(root) or not os.path.isdir(root):
    sys.exit("data dir is not a plain directory")
h = hashlib.sha256()
def boom(err):
    raise err
for d, dirs, files in os.walk(root, onerror=boom):
    dirs.sort()
    for name in sorted(dirs + files):
        p = os.path.join(d, name)
        mode = os.lstat(p).st_mode
        kind = mode & 0o170000
        if kind == 0o120000:
            sys.exit("symlink in the data dir: " + p)   # writes through it would be invisible
        elif kind == 0o100000:
            fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)   # a swapped-in FIFO cannot block
            with os.fdopen(fd, "rb") as fh:
                st = os.fstat(fh.fileno())
                if st.st_mode & 0o170000 != 0o100000:
                    v = b"mode:%o" % st.st_mode
                elif st.st_size > 16 << 20:
                    sys.exit("oversized file in the data dir: " + p)
                else:
                    data = fh.read(st.st_size)
                    if os.fstat(fh.fileno()).st_size != st.st_size or len(data) != st.st_size:
                        sys.exit("file changed while read: " + p)
                    v = hashlib.sha256(data).hexdigest().encode() + b":%d" % st.st_size
        else:
            v = b"mode:%o" % mode
        h.update(os.path.relpath(p, root).encode() + b"\0" + v + b"\0")
print(h.hexdigest())
EOF
}
expect() {  # $1 = label, $2 = session, $3 = event, $4 = want
  local got
  got=$(count "$2" "$3")
  [[ "$got" = "$4" ]] || fail "$1: $3 rows for $2 = $got, want $4"
}

# 3. The documented commands record their own phase, as written.
run_doc pre s-pre OPT_IN_TEST=1
expect "documented pre" s-pre tool_start 1
expect "documented pre" s-pre tool_complete 0
run_doc post s-post OPT_IN_TEST=1
expect "documented post" s-post tool_complete 1
expect "documented post" s-post tool_start 0
echo "OK: documented commands record tool_start and tool_complete"

# 4. ECC_DISABLED_HOOKS still disables one phase by hook ID.
before=$(digest)
run_doc pre s-dis-pre ECC_DISABLED_HOOKS=pre:observe
after=$(digest)
[[ "$before" = "$after" ]] || fail "disabled pre: the data dir changed (any write counts, not just matching rows)"
run_doc post s-dis-post ECC_DISABLED_HOOKS=pre:observe
expect "post while pre disabled" s-dis-post tool_complete 1
echo "OK: ECC_DISABLED_HOOKS=pre:observe suppresses only the pre phase"

# 5. Negative control: without the phase argument (and no CLAUDE_HOOK_EVENT_NAME),
#    observe.sh records a PreToolUse as tool_complete, so check 3 can fail.
payload s-nophase PreToolUse
rc=0
env -i PATH="$SAFE_PATH" HOME="$home" CLV2_HOMUNCULUS_DIR="$data" CLV2_CONFIG="$tmp/config.json" \
  bash "$repo_root/skills/continuous-learning-v2/hooks/observe.sh" <"$tmp/payload.json" >/dev/null 2>"$tmp/err" || rc=$?
[[ "$rc" -eq 0 ]] || fail "observe.sh without a phase exited $rc"
expect "no phase argument" s-nophase tool_complete 1
expect "no phase argument" s-nophase tool_start 0
echo "OK: negative control records tool_complete without a phase"
echo "PASS"
