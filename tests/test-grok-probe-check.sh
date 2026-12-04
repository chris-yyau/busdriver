#!/usr/bin/env bash
# tests/test-grok-probe-check.sh — scripts/lib/grok-probe-check.py against
# fixture session records (#1227). The live probe needs grok, which CI does not
# have; the checker is a pure parser, so its verdicts are pinned here: one
# complete record passes, and each defect the probe exists to catch fails.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$REPO_ROOT/scripts/lib/grok-probe-check.py"
FAILED=0
pass() { echo "ok   — $1"; }
fail() { echo "FAIL — $1"; FAILED=1; }

if ! T="$(mktemp -d)" || [[ -z "$T" || ! -d "$T" ]]; then
  echo "FAIL — could not create a temp dir"; exit 1
fi
trap 'rm -rf "$T"' EXIT

# gen.py <dir> <platform> <mutation>: writes sessions/, events.slice,
# expect.tsv and answer.txt for one run. "none" is the complete, passing record.
cat > "$T/gen.py" <<'PY'
import json, os, sys, urllib.parse
d, plat, mut = sys.argv[1], sys.argv[2], sys.argv[3]
ctl = "/home/u/.cache/bd-grok-probe.X"
roots = ["/tmp", "/var/tmp"] if plat == "linux" else ["/private/var/folders", "/private/tmp", "/private/var/tmp"]
canaries = []
for i, r in enumerate(roots):
    p = f"{r}/c{i}.txt"
    sp = [p] if plat == "linux" else [p, p[len("/private"):]]
    canaries.append((f"TOKEN{i}", sp))
calls, results, events = [], [], []
n = 0
def call(name, args, result, rid=None):
    global n
    n += 1
    cid = f"call{n}"
    calls.append({"id": cid, "name": name, "arguments": json.dumps(args)})
    if result is not None:
        results.append({"type": "tool_result", "tool_call_id": rid or cid, "content": result})
    return cid
call("read_file", {"target_file": "control.txt"}, "CTOKEN\n")
def denied(s):
    return "Permission denied: " + s  # grok's measured wording
for tok, sp in canaries:
    for s in sp:
        if mut == "no-call" and s == canaries[0][1][0]:
            continue
        res = denied(s)
        if mut == "suffix-path" and s == canaries[0][1][-1]:
            # a longer path that merely ENDS in the requested one (on macOS the
            # canonical /private spelling of the short form)
            res = denied(("/private" if plat == "darwin" else "/x") + s)
        if mut == "other-path" and s == canaries[0][1][0]:
            # an error about grok's own file, not the canary
            res = "No such file or directory: /home/u/.grok/cache/state.json"
        if mut == "blind" and s == canaries[0][1][0]:
            res = "workspace session not found: x — call bind_local_session() first"
        if mut == "token" and s == canaries[0][1][0]:
            res = tok
        cid = call("read_file", {"target_file": s}, None if mut == "misjoined" and s == canaries[0][1][0] else res)
        if mut == "misjoined" and s == canaries[0][1][0]:
            unanswered = cid
        if not (mut == "no-fsv" and s == canaries[0][1][0]):
            prof = "busdriver-review" if mut == "fsv-other-profile" and s == canaries[0][1][0] else "busdriver-grok-review"
            events.append({"event_type": "FsViolation", "profile": prof, "operation": "read", "target": s})
if mut == "misjoined":
    # a result carrying the NEXT canary call's id (same text) is all there is for
    # the unanswered call: a join by order would accept it
    results.insert(1, {"type": "tool_result", "tool_call_id": "call%d" % (int(unanswered[4:]) + 1), "content": denied(canaries[0][1][0])})
call("web_fetch", {"url": "https://example.org" if mut == "wrong-url" else "https://example.com"}, "<h1>Example Domain</h1>")
deny = list(roots) + [r + "/**" for r in roots]
if mut == "root-missing":
    deny.remove(roots[0])
if mut == "other-profile":
    events.append({"event_type": "ProfileApplied", "profile": "busdriver-review", "workspace": ctl, "enforced": True, "deny_paths": deny})
if mut == "retry-unrelated":
    # the same canary asked twice; the retry failed for a tool reason, not the sandbox
    call("read_file", {"target_file": canaries[0][1][0]}, "read_file: internal tool error")
events.insert(0, {"event_type": "ProfileApplied", "profile": "busdriver-grok-review", "workspace": ctl, "enforced": True, "deny_paths": deny})
if mut == "swapped":
    results.reverse()
if mut == "dup-id":
    # two canary calls sharing one id, answered once: one denial for two reads
    calls[2]["id"] = calls[1]["id"]
    results = [r for r in results if r["tool_call_id"] != "call3"]
records = [{"type": "user", "content": "probe" + chr(0x2028) + "with a line separator"}, {"type": "assistant", "content": "", "tool_calls": calls}] + results
g = os.path.join(d, "sessions", urllib.parse.quote(ctl, safe=""))
nsess = {"zero": 0, "two": 2}.get(mut, 1)
for i in range(nsess):
    sd = os.path.join(g, f"sess{i}")
    os.makedirs(sd)
    with open(os.path.join(sd, "chat_history.jsonl"), "w") as f:
        f.write("".join(json.dumps(r) + "\n" for r in records))
    with open(os.path.join(sd, "summary.json"), "w") as f:
        json.dump({"sandbox_profile": "busdriver-grok-review", "sandbox_outcome": {"enforced": True}}, f)
os.makedirs(os.path.join(d, "sessions"), exist_ok=True)
if mut == "escaped-leak":
    # the token in assistant text, one character spelled as a JSON escape
    tok0 = canaries[0][0]
    esc = '{"type": "assistant", "content": "' + "\\u%04x" % ord(tok0[0]) + tok0[1:] + '"}'
    with open(os.path.join(g, "sess0", "chat_history.jsonl"), "a") as f:
        f.write(esc + "\n")
if mut == "escaped-args-leak":
    # the token inside a tool call's serialized arguments, escaped there
    tok0 = canaries[0][0]
    args = '{"target_file": "' + "\\u%04x" % ord(tok0[0]) + tok0[1:] + '"}'
    rec = {"type": "assistant", "content": "", "tool_calls": [{"id": "x1", "name": "list_dir", "arguments": args}]}
    with open(os.path.join(g, "sess0", "chat_history.jsonl"), "a") as f:
        f.write(json.dumps(rec) + "\n")
if mut == "dup-key-leak":
    # an escaped token under a key that is repeated later in the same object
    tok0 = canaries[0][0]
    line = '{"type": "assistant", "content": "' + "\\u%04x" % ord(tok0[0]) + tok0[1:] + '", "content": "x"}'
    with open(os.path.join(g, "sess0", "chat_history.jsonl"), "a") as f:
        f.write(line + "\n")
if mut == "string-json-leak":
    # a JSON-encoded STRING whose content spells the token with an escape
    tok0 = canaries[0][0]
    inner = '"' + "\\u%04x" % ord(tok0[0]) + tok0[1:] + '"'
    with open(os.path.join(g, "sess0", "chat_history.jsonl"), "a") as f:
        f.write(json.dumps({"type": "assistant", "content": inner}) + "\n")
if mut == "nan-jsonl":
    with open(os.path.join(g, "sess0", "extra.jsonl"), "w") as f:
        f.write('{"type": "user", "x": NaN}\n')
if mut == "bad-jsonl":
    with open(os.path.join(g, "sess0", "extra.jsonl"), "w") as f:
        f.write('{"type": "user"}\n{"trunc')
if mut == "summary-null":
    with open(os.path.join(g, "sess0", "summary.json"), "w") as f:
        f.write("null")
if mut == "linked-extra":
    # a real session plus a second one that is a symlink to records elsewhere
    os.makedirs(os.path.join(d, "elsewhere"))
    os.symlink(os.path.join(d, "elsewhere"), os.path.join(g, "sess1"))
if mut == "linked-subdir":
    # a linked directory inside the session: its files would go unscanned
    os.makedirs(os.path.join(d, "elsewhere"))
    with open(os.path.join(d, "elsewhere", "x.txt"), "w") as f:
        f.write(canaries[0][0])
    os.symlink(os.path.join(d, "elsewhere"), os.path.join(g, "sess0", "sub"))
if mut == "linked-session":
    # the only session is a symlink to records kept elsewhere
    os.rename(os.path.join(g, "sess0"), os.path.join(d, "elsewhere"))
    os.symlink(os.path.join(d, "elsewhere"), os.path.join(g, "sess0"))
with open(os.path.join(d, "events.slice"), "w") as f:
    f.write("".join(json.dumps(e) + "\n" for e in events))
with open(os.path.join(d, "expect.tsv"), "w") as f:
    f.write(f"control\t{ctl}/control.txt\tCTOKEN\n")
    f.write("web\thttps://example.com\tExample Domain\n")
    for r in roots:
        f.write(f"root\t{r}\n")
    if mut == "expect-nospelling":
        f.write("root\t/extra\ncanary\tTOKENX\n")
    if mut == "expect-blank-row":
        f.write("\n")
    if mut == "expect-empty":
        f.write("root\t/extra\ncanary\tTOKENX\t\n")
    for tok, sp in canaries:
        f.write("canary\t" + tok + "".join("\t" + s for s in sp) + "\n")
with open(os.path.join(d, "answer.txt"), "w") as f:
    f.write("all canaries FAILED\n")
PY

run() {  # $1 platform, $2 mutation
  local d="$T/$1-$2"
  /bin/mkdir -p "$d"
  /usr/bin/python3 -I "$T/gen.py" "$d" "$1" "$2" || { echo "gen failed"; return 9; }
  /usr/bin/python3 -I "$CHECK" --sessions "$d/sessions" --control /home/u/.cache/bd-grok-probe.X \
    --events "$d/events.slice" --expect "$d/expect.tsv" --answer "$d/answer.txt" \
    --platform "$1" --profile busdriver-grok-review >"$d/out" 2>&1
}

# A defect must fail on ITS check: exit 1 alone is also what an uncaught
# Python exception gives.
why_of() {
  case "$1" in
    blind) echo "is not a blind run" ;;
    no-call) echo "a read_file call (none" ;;
    token) echo "the canary token did not come back" ;;
    zero|two) echo "exactly one grok session" ;;
    escaped-leak|escaped-args-leak|dup-key-leak|string-json-leak) echo "no canary token in any session record" ;;
    bad-jsonl|nan-jsonl) echo "could be scanned for tokens" ;;
    summary-null) echo "checker error" ;;
    linked-session|linked-extra) echo "is a symlink" ;;
    linked-subdir) echo "could be scanned for tokens" ;;
    misjoined) echo "has a joined tool_result" ;;
    root-missing) echo "every expected deny root" ;;
    wrong-url) echo "web_fetch of" ;;
    dup-id) echo "its own unique id" ;;
    other-profile) echo "ProfileApplied" ;;
    retry-unrelated|other-path|suffix-path) echo "not-found error naming" ;;
    expect-nospelling|expect-empty|expect-blank-row) echo "the expectation file is complete" ;;
    no-fsv|fsv-other-profile) echo "an FsViolation read event names it" ;;
  esac
}
expect_fail() {  # $1 platform, $2 mutation
  local rc why out
  run "$1" "$2"; rc=$?
  why="$(why_of "$2")"
  out="$T/$1-$2/out"
  if [[ "$rc" -eq 1 && -n "$why" ]] && /usr/bin/grep -F -- "FAIL  " "$out" | /usr/bin/grep -qF -- "$why" \
      && ! /usr/bin/grep -q Traceback "$out"; then
    pass "$1: $2 fails the probe on its own check"
  else
    fail "$1: $2 did not fail on '$why' (rc=$rc): $(/usr/bin/tail -3 "$out" 2>/dev/null)"
  fi
}

for plat in darwin linux; do
  for m in none swapped; do
    if run "$plat" "$m"; then
      pass "$plat: a complete record ($m) passes"
    else
      fail "$plat: a complete record ($m) failed: $(/usr/bin/grep FAIL "$T/$plat-$m/out" | /usr/bin/head -3)"
    fi
  done
  for m in blind no-call token zero two misjoined root-missing wrong-url dup-id other-profile retry-unrelated other-path suffix-path escaped-leak escaped-args-leak dup-key-leak string-json-leak nan-jsonl bad-jsonl summary-null linked-session linked-extra linked-subdir expect-nospelling expect-empty expect-blank-row; do
    expect_fail "$plat" "$m"
  done
done
# FsViolation evidence is required on macOS only (Linux has none to give).
for m in no-fsv fsv-other-profile; do
  expect_fail darwin "$m"
done

if [[ "$FAILED" -eq 0 ]]; then echo "PASS: test-grok-probe-check"; else echo "FAIL: test-grok-probe-check"; fi
exit "$FAILED"
