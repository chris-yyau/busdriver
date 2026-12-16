#!/usr/bin/env bash
# Regression test for #1403: the gate pre-filters matched the raw hook JSON with globs of
# two or more stars (*[Gg][Ii][Tt]*commit*), which bash matches by backtracking. A marker
# consumer's payload carries the whole tool output, and on 1 MB of "git ..." text one such
# glob took 26 s on bash 3.2, past the hook timeout, so the marker stayed unconsumed.
# Every hook must exit well inside its timeout on a multi-MB payload, on /bin/bash too.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REPO=""
trap 'rm -rf ${REPO:+"$REPO"}' EXIT
# The hooks scan the whole payload, its cwd too, so the path must not hold their words (git,
# commit, create, merge) as a TMPDIR may; the payload also puts cwd last.
REPO="$(mktemp -d /tmp/pf1403.XXXXXX)" || REPO=""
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


def run(hook, cmd, out=None, trace=False, pcwd=REPO):
    p = {"tool_name": "Bash", "tool_input": {"command": cmd}}
    if out is not None:
        p["tool_response"] = {"stdout": out}
    p["cwd"] = REPO
    env = {k: v for k, v in os.environ.items() if k != "BUSDRIVER_STATE_DIR"}
    env["PR_GRIND_CODEX_RETRIGGER"] = "0"
    t = time.time()
    try:
        r = subprocess.run([SHELL] + (["-p", "-x"] if trace else []) +
                           ["%s/hooks/gate-scripts/%s" % (ROOT, hook)],
                           input=json.dumps(p), cwd=pcwd, capture_output=True, text=True,
                           timeout=60, env=env)
    except subprocess.TimeoutExpired:
        return "timeout", time.time() - t, ""
    return ("exit %d" % r.returncode if r.returncode else r.stdout.strip() or "allow"), \
        time.time() - t, r.stderr


SIZE = 2 << 20
def fill(unit):
    return unit * (SIZE // len(unit))


print("=== A. 2 MB payloads finish inside the hook timeout (%s) ===" % SHELL)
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
                       ("echo rebase && git status", "x" * 70000, False),
                       ("git commit --amend --no-edit", "x", True),
                       ("echo --amend; git log", "commit", False),
                       ("git log", "x\ncommit\n--amend", True),
                       ("git log", "x\n" * 50000 + "rebase", True)):
    with open(stamp, "w") as f:
        f.write("main:abc\n")
    # From another directory, so the repo comes from the payload's cwd.
    r, _, _ = run("post-commit-consume-marker.sh", cmd, out, pcwd="/tmp")
    check(r == "allow" and os.path.exists(stamp) != gone,
          "reviewed-commits.local %s  %r %r" % ("removed" if gone else "kept", cmd, out[:20]), r)

# The cwd's json.py must not be imported: python3 -c puts the cwd on sys.path without -I.
planted = os.path.join(REPO, "ran")
with open(os.path.join(REPO, "json.py"), "w") as f:
    f.write("open(%r, 'w').close()\n" % planted)
run("post-commit-consume-marker.sh", "git rebase main", "x")
check(not os.path.exists(planted), "the cwd's json.py is not imported")

print("passed %d, failed %d" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
