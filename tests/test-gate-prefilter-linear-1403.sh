#!/usr/bin/env bash
# Regression test for #1403: the gate pre-filters matched the raw hook JSON with globs of
# two or more stars (*[Gg][Ii][Tt]*commit*), which bash matches by backtracking. A marker
# consumer's payload carries the whole tool output, and on 1 MB of "git ..." text one such
# glob took 26 s on bash 3.2, past the hook timeout, so the marker stayed unconsumed.
# Every hook must exit well inside its timeout on a 1 MB payload, on /bin/bash too.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REPO=""
trap 'rm -rf ${REPO:+"$REPO"}' EXIT
REPO="$(mktemp -d)" || REPO=""
[[ -n "$REPO" && -d "$REPO" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$REPO" init -q || { echo "  FAIL  git init"; exit 1; }
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir .claude"; exit 1; }

python3 -I - "$ROOT" "$REPO" <<'EOF'
import json, os, subprocess, sys, time
ROOT, REPO = sys.argv[1:3]
SHELL = "/bin/bash" if os.path.exists("/bin/bash") else "bash"
LIMIT = 3.0  # seconds; the shortest hook timeout is 5 s
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def run(hook, cmd, out=None, trace=False, path=None):
    p = {"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}}
    if out is not None:
        p["tool_response"] = {"stdout": out}
    env = {k: v for k, v in os.environ.items() if k != "BUSDRIVER_STATE_DIR"}
    env["PR_GRIND_CODEX_RETRIGGER"] = "0"
    if path:
        env["PATH"] = path + os.pathsep + env.get("PATH", "")
    t = time.time()
    try:
        r = subprocess.run([SHELL] + (["-p", "-x"] if trace else []) +
                           ["%s/hooks/gate-scripts/%s" % (ROOT, hook)],
                           input=json.dumps(p), cwd=REPO, capture_output=True, text=True,
                           timeout=60, env=env)
    except subprocess.TimeoutExpired:
        return "timeout", time.time() - t, ""
    return ("exit %d" % r.returncode if r.returncode else r.stdout.strip() or "allow"), \
        time.time() - t, r.stderr


MB = 1 << 20
def fill(unit):
    return unit * (MB // len(unit))


print("=== A. 1 MB payloads finish inside the hook timeout (%s) ===" % SHELL)
for hook, cmd, out in (
        ("pre-commit-gate.sh", "echo " + fill("git status "), None),
        ("pre-pr-gate.sh", "echo " + fill("gh pr list "), None),
        ("pre-merge-gate.sh", "echo " + fill("gh pr list "), None),
        ("codex-nudge-premerge.sh", "echo " + fill("pr view "), None),
        ("post-commit-consume-marker.sh", "git status", fill("git status ")),
        ("post-commit-consume-marker.sh", "git log", fill("commit abc git log ")),
        # In-order words, so the rebase/amend scan itself runs on the whole payload.
        ("post-commit-consume-marker.sh", "git log", fill("git status ") + "rebase"),
        ("post-commit-consume-marker.sh", "git log", fill("git commit ") + "--amend"),
        ("post-pr-consume-marker.sh", "gh pr list", fill("gh pr view ")),
        ("codex-nudge-precreate.sh", "gh pr list", fill("pr view "))):
    r, dt, _ = run(hook, cmd, out)
    check(r == "allow" and dt < LIMIT, "%s  %r... %.2fs" % (hook, (out or cmd)[:20], dt), r)

print("=== B. the words still reach the parser in either order ===")
for hook, cmd in (("pre-commit-gate.sh", "echo commit; git status"),
                  ("pre-pr-gate.sh", "echo create; gh pr list"),
                  ("pre-merge-gate.sh", "echo merge; gh pr list")):
    r, _, err = run(hook, cmd, trace=True)
    check(r == "allow" and "PYTHONPATH=" in err, "%s reaches the parser  %r" % (hook, cmd), r)
for hook, cmd in (("pre-commit-gate.sh", "echo git status"), ("pre-pr-gate.sh", "echo gh pr list"),
                  ("pre-merge-gate.sh", "echo gh pr list")):
    r, _, err = run(hook, cmd, trace=True)
    check(r == "allow" and "PYTHONPATH=" not in err, "%s exits early  %r" % (hook, cmd), r)
# The rebase/amend scan still needs the words in order.
stamp = os.path.join(REPO, ".claude", "reviewed-commits.local")
for cmd, out, gone in (("git log", "x", False), ("git log", "rebase", True),
                       ("echo rebase && git status", "x", False),
                       ("git commit --amend --no-edit", "x", True),
                       ("echo --amend; git log", "commit", False),
                       ("git log", "x\ncommit\n--amend", True),
                       ("git log", "x\n" * 50000 + "rebase", True)):
    with open(stamp, "w") as f:
        f.write("main:abc\n")
    r, _, _ = run("post-commit-consume-marker.sh", cmd, out)
    check(r == "allow" and os.path.exists(stamp) != gone,
          "reviewed-commits.local %s  %r %r" % ("removed" if gone else "kept", cmd, out), r)

# A failed awk scan keeps the order on a small payload, and deletes on a large one.
BAD = os.path.join(REPO, "badawk")
os.mkdir(BAD)
with open(os.path.join(BAD, "awk"), "w") as f:
    f.write("#!/bin/sh\nexit 2\n")
os.chmod(os.path.join(BAD, "awk"), 0o755)
for cmd, out, gone in (("echo rebase && git status", "x", False),
                       ("git rebase main", "x", True),
                       ("echo rebase && git status", "x" * 70000, True)):
    with open(stamp, "w") as f:
        f.write("main:abc\n")
    r, _, _ = run("post-commit-consume-marker.sh", cmd, out, path=BAD)
    check(r == "allow" and os.path.exists(stamp) != gone,
          "awk fails: reviewed-commits.local %s  %r %d B" % ("removed" if gone else "kept", cmd, len(out)), r)

print("passed %d, failed %d" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
