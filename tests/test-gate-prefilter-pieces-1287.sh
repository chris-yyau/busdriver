#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1287 -- the commit, PR-create and PR-merge gates (and the two
# post-tool marker consumers) skip a Bash call unless the raw hook JSON holds the
# command word as contiguous text. The shell joins a word from pieces the detector
# reads (g''it, "g"it, g\it, a backslash-newline), so those spellings never reached
# the detector and the gate let them through. The contract:
#   - every spelling the detector reads as git commit / gh pr create / gh pr merge
#     reaches the gate's parser and gets the block its plain spelling gets (A);
#   - each marker consumer consumes its marker for such a spelling (B);
#   - a payload with no such command still exits at the pre-filter, and a large
#     quoted payload stays well inside the hook timeout (C).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1

REPO=""
trap 'rm -rf ${REPO:+"$REPO"}' EXIT
REPO="$(mktemp -d)" || REPO=""
[[ -n "$REPO" && -d "$REPO" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$REPO" init -q || { echo "  FAIL  git init"; exit 1; }
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
    || { echo "  FAIL  initial commit"; exit 1; }
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir .claude"; exit 1; }

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import json, os, shlex, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
ROOT, LIB, REPO = sys.argv[1:4]
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def run(gate, cmd, extra=None, trace=False, shell="bash", esc=False):
    p = {"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}}
    p.update(extra or {})
    if p["cwd"] is None:  # a temporary path may itself hold a command word
        del p["cwd"]
    text = json.dumps(p)
    if esc:  # spell the tool name's B and the command's first g as JSON \u escapes
        text = text.replace('"Bash"', '"\\u0042ash"', 1).replace(
            '"command": "g', '"command": "\\u0067', 1)
    env = {k: v for k, v in os.environ.items() if k != "BUSDRIVER_STATE_DIR"}
    try:
        # -p up front: the gates re-exec themselves under -p, which would drop -x.
        r = subprocess.run([shell] + (["-p", "-x"] if trace else []) +
                           ["%s/hooks/gate-scripts/%s" % (ROOT, gate)],
                           input=text, cwd=REPO, capture_output=True, text=True,
                           timeout=60, env=env)
    except subprocess.TimeoutExpired:
        return "error:timeout"
    if trace:
        if r.returncode != 0:
            return "error:exit %d" % r.returncode
        # The parser step is the only one that sets PYTHONPATH: its absence from the
        # trace means the pre-filter ended the hook.
        return "parser" if "PYTHONPATH=" in r.stderr else "prefilter"
    if r.returncode != 0:
        return "error:exit %d" % r.returncode
    out = r.stdout.strip()
    if not out:
        return "allow"
    try:
        d = json.JSONDecoder().raw_decode(out)[0]
    except ValueError:
        return "error:unparsed"
    return "%s: %s" % (d.get("decision") or "allow", (d.get("reason") or "").split(".")[0])


def pieces(word):
    # Spellings of word that bash joins back into word.
    out = ["'%s'" % word, '"%s"' % word]
    for i in range(1, len(word)):
        a, b = word[:i], word[i:]
        out += [a + "''" + b, a + '""' + b, a + "\\" + b, a + "\\\n" + b]
    return out


def mutations(cmd, words):
    seen = []
    for w in words:
        i = cmd.index(w)
        for s in pieces(w):
            v = cmd[:i] + s + cmd[i + len(w):]
            if v not in seen:
                seen.append(v)
    return seen


GATES = {
    "commit": ("pre-commit-gate.sh", "Code review required before committing",
               ["git commit -m x", "git -C . commit -m x", "cd {R} && git commit -m x",
                "GIT commit -m x"], ("git", "GIT", "commit")),
    "create": ("pre-pr-gate.sh", "Code review required before creating a PR",
               ["gh pr create --fill", "cd {R} && gh pr create --fill", "gh pr new --fill"],
               ("gh", "pr", "create", "new")),
    "merge": ("pre-merge-gate.sh", "Pre-merge gate: pr-grind has not declared this PR clean",
              ["gh pr merge 1 --squash", "GH pr merge 1 --squash"], ("gh", "GH", "pr", "merge")),
}


def reads(op, cmd):
    return g.git_commit(cmd)[0] if op == "commit" else g.gh_pr(cmd, op)[0]


print("=== A. every spelling the detector reads reaches the gate ===")
jobs = []
R = shlex.quote(REPO)
for op, (gate, why, bases, words) in GATES.items():
    for tmpl in bases:
        base = tmpl.replace("{R}", R)
        want = run(gate, base)
        check(want.startswith("block: " + why), "%s blocks  %r" % (gate, base), want)
        # Mutate the template, so a word inside the temporary path is never the one split.
        for v in mutations(tmpl, [w for w in words if w in tmpl.split()]):
            v = v.replace("{R}", R)
            if reads(op, v):
                jobs.append((gate, v, want))
with ThreadPoolExecutor(max_workers=8) as ex:
    got = list(ex.map(lambda j: run(j[0], j[1]), jobs))
for (gate, v, want), r in zip(jobs, got):
    check(r == want, "%s  %r" % (gate, v), "%s, plain %s" % (r, want))
# A launcher in front (#1544, #1574) reaches each gate's block too.
for gate, cmd in (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
                  ("pre-merge-gate.sh", "gh pr merge 1 --squash")):
    for pre in ("gtimeout 5", "caffeinate -i", "chronic", "unbuffer", "arch -arm64", "setpriv --no-new-privs", "xvfb-run -a",
                "dbus-run-session --", "chpst -u nobody", "eatmydata", "systemd-run --user", "uv run", "npx", "direnv exec ."):
        r = run(gate, pre + " " + cmd)
        check(r.startswith("block: "), "%s blocks  %r" % (gate, pre + " " + cmd), r)
    r = run(gate, "flock /tmp/l -c '%s'" % cmd)        # a launcher's own shell string (#1584)
    check(r.startswith("block: "), "%s blocks  flock -c %r" % (gate, cmd), r)
# A vacuous pass (the detector read nothing) proves nothing.
check(len(jobs) >= 150, "corpus size %d" % len(jobs))
print("  %d spellings across %d gates" % (len(jobs), len(GATES)))

print("=== B. the marker consumers consume for a split spelling ===")
CLAUDE = os.path.join(REPO, ".claude")
for gate, marker, cmd, out in (
        ("post-commit-consume-marker.sh", "litmus-passed.local", "g''it co\"mm\"it -m x",
         "[master abc1234] x"),
        ("post-commit-consume-marker.sh", "litmus-passed.local", "gi\\\nt commit -m x",
         "[master abc1234] x"),
        ("post-pr-consume-marker.sh", "pr-review-passed.local", "g''h p\\r cr\"\"eate --fill",
         "https://github.com/o/r/pull/7"),
        ("post-pr-consume-marker.sh", "pr-review-passed.local", "gh pr new --fill",
         "https://github.com/o/r/pull/7"),
        ("post-pr-consume-marker.sh", "pr-review-passed.local", "gh pr n\"ew\" --fill",
         "https://github.com/o/r/pull/7")):
    path = os.path.join(CLAUDE, marker)
    with open(path, "w") as f:
        f.write("PASS\n")
    r = run(gate, cmd, {"tool_output": {"output": out}, "tool_response": {"stdout": out}})
    check(r == "allow" and not os.path.exists(path), "%s consumes  %r" % (gate, cmd), r)
    if os.path.exists(path):
        os.remove(path)

print("=== C. other payloads still exit early, and in time ===")
for gate in ("pre-commit-gate.sh", "pre-pr-gate.sh", "pre-merge-gate.sh"):
    for cmd in ("echo 'hello world'", "ls \\\n -la", 'printf "%s" "gi t"'):
        check(run(gate, cmd, {"cwd": None}, trace=True) == "prefilter",
              "%s exits early  %r" % (gate, cmd))
# A JSON \u escape can spell any character, the tool name too, so such a payload reaches
# the parser and gets the plain spelling's block.
for gate, cmd in (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
                  ("pre-merge-gate.sh", "gh pr merge 1 --squash")):
    want, got = run(gate, cmd), run(gate, cmd, esc=True)
    check(want.startswith("block: ") and got == want, "%s escaped  %r" % (gate, cmd),
          "%s, plain %s" % (got, want))
# A backslash-newline written in the long form (\\u000a) splits the command word.
nl = "gi\\\nt commit -m x"
p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": nl}})
p = p.replace("\\n", "\\u000a", 1)
check("u000a" in p and json.loads(p)["tool_input"]["command"] == nl and g.git_commit(nl)[0],
      "long-form newline fixture")
r = subprocess.run(["bash", "%s/hooks/gate-scripts/pre-commit-gate.sh" % ROOT], input=p, cwd=REPO,
                   capture_output=True, text=True, timeout=60)
check('"block"' in r.stdout, "pre-commit-gate.sh blocks a long-form backslash-newline", r.stdout[:80])
# A Write payload naming the command is not a Bash call.
p = json.dumps({"tool_name": "Write", "cwd": REPO,
                "tool_input": {"file_path": "x", "content": "g''it commit -m x"}})
r = subprocess.run(["bash", "%s/hooks/gate-scripts/pre-commit-gate.sh" % ROOT], input=p,
                   cwd=REPO, capture_output=True, text=True, timeout=60)
check(r.returncode == 0 and not r.stdout.strip(), "Write payload allowed", r.stdout)
# 2 MB of quote-heavy text: sed is linear, so this stays far inside the 10 s timeout.
big = "echo " + ("a'b\"c\\d " * 250000)
t = time.time()
r = run("pre-commit-gate.sh", big, shell="/bin/bash" if os.path.exists("/bin/bash") else "bash")
check(r == "allow" and time.time() - t < 5, "2 MB quoted payload  %.2fs" % (time.time() - t), r)
# A marker consumer's payload carries the whole tool output: its two pre-filters strip
# the payload once between them, not once each.
p = json.dumps({"tool_name": "Bash", "tool_input": {"command": "g''it commit -m x"},
                "tool_output": {"output": "a'b " * 1000}})
r = subprocess.run(["bash", "-p", "-x", "%s/hooks/gate-scripts/post-commit-consume-marker.sh" % ROOT],
                   input=p, cwd=REPO, capture_output=True, text=True, timeout=60)
check(r.returncode == 0 and r.stderr.count("sed -e") == 1 and "PYTHONPATH=" in r.stderr,
      "post-commit-consume-marker.sh strips the payload once", r.stderr.count("sed -e"))
# The trace copies the payload several times, so trace a 50 KB slice of it.
check(run("pre-commit-gate.sh", big[:50000], {"cwd": None}, trace=True) == "prefilter",
      "50 KB quoted payload exits early")
# json.dumps writes e-acute as a \u escape, as an ASCII-only serializer does. That cannot
# spell git, so it stays on the fast path.
na = json.dumps({"tool_name": "Bash", "tool_input": {"command": "echo caf\u00e9 'x'"}})
r = subprocess.run(["bash", "-p", "-x", "%s/hooks/gate-scripts/pre-commit-gate.sh" % ROOT], input=na,
                   cwd=REPO, capture_output=True, text=True, timeout=60)
check(r.returncode == 0 and "PYTHONPATH=" not in r.stderr and "u00e9" in na,
      "escaped non-ASCII exits early")
# /bin/bash is 3.2 on macOS, which the hooks must also run on.
if os.path.exists("/bin/bash"):
    for gate, cmd, want in (("pre-commit-gate.sh", "g''it co\\\nmmit -m x", "parser"),
                            ("pre-merge-gate.sh", 'g\\h p""r merge 1', "parser"),
                            ("pre-commit-gate.sh", "echo 'a' \\ b", "prefilter")):
        check(run(gate, cmd, {"cwd": None}, trace=True, shell="/bin/bash") == want,
              "/bin/bash %s  %r" % (gate, cmd))

print("passed %d, failed %d" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
