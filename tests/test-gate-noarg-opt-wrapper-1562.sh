#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1562 -- the walk took the word after a launcher option as that
# option's value even when the tables know the option takes none, unless that word was
# env, sudo or doas (#1376). So in `sudo -n flock x bash -c '<s>'` the lockfile wrapper
# became -n's value, its operand `x` looked like the command word, and the commit, PR
# create or merge behind it went unseen. `env -i timeout 5 …` was the same. The contract:
#   - after a no-value option, an operand wrapper reads as it does with no prefix (A);
#   - a value-taking option still takes the wrapper as its value, as main reads it (B);
#   - the commit, PR-create and PR-merge gates block these shapes (C).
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
import json, subprocess, sys
ROOT, LIB, REPO = sys.argv[1:4]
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


def found(c):
    # What each gate's detector finds: a commit, a merge (and how many), a PR create.
    return (g.git_commit(c)[0], g.gh_pr(c, "merge")[0], g.gh_pr_count(c, "merge"),
            g.gh_pr(c, "create")[0])


print("=== A. after a no-value option, an operand wrapper reads as with no prefix ===")
for pre in ("sudo -n", "sudo -E", "sudo -n -E", "sudo --non-interactive", "env -i", "env -iv",
            "doas -n"):
    for wrap in ("flock x", "flock eval", "flock git", "flock -w 1 x", "timeout 5",
                 "timeout -s TERM 5"):
        for cmd in ("git commit -m x", "git -C /a commit", "bash -c 'git commit -m x'",
                    "gh pr merge 2", "bash -c 'gh pr merge 1'", "gh pr create"):
            bare = "%s %s" % (wrap, cmd)
            want = found(bare)
            # The bare oracle must itself detect, or two misses compare equal.
            check(want[0] or want[1] or want[3], "oracle detects  " + bare, want)
            c = "%s %s" % (pre, bare)
            check(found(c) == want, "as bare  " + c, (found(c), want))

print("=== B. a value-taking option still takes the wrapper as its value ===")
# -u takes a value, so flock is the user and git the command, as main reads it.
for c in ("sudo -u flock git commit -m x", "env -u flock git commit -m x",
          "sudo -u timeout gh pr merge 1"):
    check(any(found(c)), "detected  " + c, found(c))
# The selector scan reads the same tables: an operand wrapper after a flag taking none
# leaves the prefix unresolvable, as `timeout 5 gh …` does; one that is a value does not.
for c in ("sudo -n timeout 5 gh pr merge 1", "env -i flock x gh pr merge 1",
          "SUDO -n timeout 5 gh pr merge 1",
          "sudo -n env -i timeout 5 env GH_REPO=o/r gh pr merge 1",
          "sudo -n env -i GH_REPO=o/r gh pr merge 1"):
    check(g.gh_pr_repo_override(c, "merge"), "unresolvable prefix  " + c)
for c in ("env -u timeout gh pr merge 1", "sudo -u flock gh pr merge 1", "sudo -n nice gh pr merge 1",
          "sudo -n env -u X gh pr merge 1"):
    check(not g.gh_pr_repo_override(c, "merge"), "no override  " + c)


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


print("=== C. the gates block these shapes, as they block the bare ones ===")
for gate, bare in (("pre-commit-gate.sh", "flock x bash -c 'git commit -m x'"),
                   ("pre-commit-gate.sh", "timeout 5 git commit -m x"),
                   ("pre-pr-gate.sh", "flock x gh pr create --fill"),
                   ("pre-merge-gate.sh", "timeout 5 gh pr merge 1 --squash")):
    want = decision(gate, bare)
    check(want.startswith("block: "), "%s blocks  %s" % (gate, bare), want)
    for pre in ("sudo -n ", "env -i "):
        got = decision(gate, pre + bare)
        check(got == want, "%s  %s" % (gate, pre + bare), got)

print()
print("════ gate-noarg-opt-wrapper-1562: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
