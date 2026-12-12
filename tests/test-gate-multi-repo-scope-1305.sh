#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1305 -- the commit, PR-create and PR-merge detectors scoped a Bash
# call to its FIRST matching operation, so a second one in another repository was never
# checked. Two or more matches whose scopes differ now report the unresolvable scope,
# which every gate blocks on; a call whose matches agree reads exactly as before.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
REPO="$TMP/repo"
PLAIN="$TMP/plain"   # outside every repository: a gate scoped here approves
mkdir -p "$REPO/.claude" "$PLAIN" || { echo "  FAIL  mkdir"; exit 1; }
git -C "$REPO" init -q || { echo "  FAIL  git init"; exit 1; }
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
    || { echo "  FAIL  initial commit"; exit 1; }

python3 -I - "$ROOT" "$LIB" "$REPO" "$PLAIN" <<'EOF'
import json, shlex, subprocess, sys, time
ROOT, LIB, REPO, PLAIN = sys.argv[1:5]
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def decision(gate, cmd):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    try:
        r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, gate)], input=p,
                           cwd=REPO, capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return "error:timeout"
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


def commit(c):
    return g.git_commit(c, with_untrusted_cd=True)


def create(c):
    return g.gh_pr(c, "create", with_untrusted_cd=True)


print("=== A. matches in different scopes are unresolvable; the target stays the first's ===")
for read, c, first in (
        (commit, "git -C /a commit -m x; git -C /b commit -m x", "/a"),
        (commit, "git -C /a commit -m x && git add f && git -C /b commit -m x", "/a"),
        (commit, "git commit -m x; git -C /b commit -m x", ""),
        (commit, "git commit -m x\ncd /b\ngit commit -m x", ""),
        (commit, "(cd /a && git commit -m x); git commit -m x", "/a"),
        # Not proved to run in /a: the second commit needs its own '&&'-joined cd.
        (commit, "cd /a && git commit -m x; git commit -m x", "/a"),
        (commit, "git -C /a commit; git -C /a commit; git -C /b commit", "/a"),
        (commit, "git -C /a commit; GIT -C /b commit", "/a"),
        # The second one sits in a string the shell also runs.
        (commit, "git -C /a commit -m x; bash -c 'git commit -m x'", "/a"),
        (commit, "git -C /a commit -m x; bash -c 'git -C /b commit -m x'", "/a"),
        (commit, 'git -C /a commit -m "$(git commit -m x)"', "/a"),
        (commit, "bash -c 'git commit'; eval 'git -C /b commit'", ""),
        (create, "cd /a && gh pr create --fill; cd /b && gh pr create --fill", "/a"),
        (create, "gh pr create --fill; cd /b && gh pr create --fill", ""),
        (create, "cd /a && gh pr create; GH pr create", "/a"),
        (create, "cd /a && gh pr create; bash -c 'gh pr create'", "/a")):
    got = read(c)
    check(got[0] and got[1] == first and got[3] == g._TORN_SCOPE, "unresolvable  " + c, got)

print("=== B. matches in one scope read as the first one does ===")
for read, c, want in (
        (commit, "git commit -m x; git commit -m y", (True, "", False, "")),
        (commit, "git -C /a commit -m x && git -C /a commit --amend", (True, "/a", False, "")),
        (commit, "cd /a && git commit -m x; cd /a && git commit -m y", (True, "/a", False, "")),
        (commit, "cd /a\ngit commit -m x\ngit commit -m y", (True, "", False, "/a")),
        (commit, "git commit -m x; bash -c 'git commit -m y'", (True, "", False, "")),
        # Only commits are compared with commits: other git calls name no scope here.
        (commit, "git -C /b status; git -C /a commit -m x; git -C /b log", (True, "/a", False, "")),
        (commit, "git -C /a commit -m 'git -C /b commit'", (True, "/a", False, "")),
        (commit, "git -C /a commit -F - <<'M'\ngit commit in prose\nM", (True, "/a", False, "")),
        (create, "cd /a && gh pr create; cd /a && gh pr create", (True, "/a", "", "")),
        (create, "cd /a && gh pr create --body 'gh pr create'", (True, "/a", "", ""))):
    check(read(c) == want, "one scope  " + c, read(c))

print("=== C. the gates block; on main the first scope alone let the call through ===")
Q, N = shlex.quote(REPO), shlex.quote(PLAIN)
UNRESOLVED = "gate: the command's cd target cannot be resolved statically"
for gate, first, second in (
        ("pre-commit-gate.sh", "git -C %s commit -m x" % N, "git -C %s commit -m x" % Q),
        ("pre-pr-gate.sh", "cd %s && gh pr create --fill" % N, "cd %s && gh pr create --fill" % Q)):
    # Baselines: the first operation alone passes, so a block below is the second one's.
    check(decision(gate, first) == "allow", "%s allows  %s" % (gate, first), decision(gate, first))
    got = decision(gate, second)
    check(got.startswith("block: ") and not got.endswith(UNRESOLVED),
          "%s wants a review  %s" % (gate, second), got)
    got = decision(gate, first + "; " + second)
    check(got.startswith("block: ") and got.endswith(UNRESOLVED),
          "%s blocks  %s; %s" % (gate, first, second), got)
    # One scope twice: still the ordinary missing-review block.
    check(decision(gate, second + "; " + second) == decision(gate, second),
          "%s same scope twice  %s" % (gate, second), decision(gate, second + "; " + second))
# Merges keep the multi-merge guard's own message.
got = decision("pre-merge-gate.sh", "cd %s && gh pr merge 1; cd %s && gh pr merge 2" % (N, Q))
check(got.startswith("block: Pre-merge gate: command chains 2 `gh pr merge` invocations"),
      "pre-merge-gate.sh  multi-merge", got)

print("=== D. the cds kept for the untrusted channel stay bounded and keep their verdict ===")
for ops, want in ((["/a"], "/a"), (["/a", "/a"], "/a"), (["/a", "/b"], g.AMBIGUOUS_CD),
                  (["/a", "/b", "/b"], g.AMBIGUOUS_CD), (["/a", "/b", "/a"], g.AMBIGUOUS_CD),
                  (["/a", "/b", "/a", "/a"], g.AMBIGUOUS_CD)):
    cds = []
    for op in ops:
        g._record_cds("cd " + op, cds)
    check(g._untrusted_cd(cds) == want and cds[-1] == ops[-1] and len(cds) <= 2,
          "cds " + " ".join(ops), cds)
got = g._nested_cds(["cd /a; cd /b", "cd /c; cd /a"])
check(len(got) == 2 and g._untrusted_cd(got) == g.AMBIGUOUS_CD, "payload cds, differing", got)
check(g._nested_cds(["cd /a", "cd /a; cd /a"]) == ["/a"], "payload cds, all the same")

print("=== E. reading every match stays well inside the 10 s hook timeout ===")
CDS = "".join("cd /d%d; " % i for i in range(3000))   # all different
for label, read, c in (
        ("same scope", commit, "git -C /a commit -m x; " * 3000),
        ("one unproved cd each", commit, "cd /a; git commit -m x; " * 3000),
        ("many cds, then commits", commit, "cd /a; " * 3000 + "git commit; " * 3000),
        ("many differing cds, then commits", commit, CDS + "git commit; " * 3000),
        ("payload commits", commit, CDS + "bash -c '%s'" % ("git commit; " * 3000)),
        ("payload cds", commit, "eval '%s'; " % CDS + "git commit; " * 3000),
        ("PR creates", create, "cd /a; gh pr create; " * 3000),
        ("payload PR creates", create, CDS + "bash -c '%s'" % ("gh pr create; " * 3000)),
        ("PR creates, payload cds", create, "eval '%s'; " % CDS + "gh pr create; " * 3000)):
    t = time.time()
    got = read(c)
    t = time.time() - t
    check(got[0] and t < 5, "%s (%d KB)" % (label, len(c) // 1024), "%.1fs %s" % (t, got))
    print("        %.2fs" % t)

print()
print("════ gate-multi-repo-scope-1305: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
