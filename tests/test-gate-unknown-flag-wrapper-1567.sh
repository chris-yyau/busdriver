#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1567 -- #1562 read an operand wrapper after a launcher flag the
# tables know takes no value as a wrapper, but after a flag they do not know (`sudo -b`,
# `sudo -S`, `sudo -A`) the walk still took `flock`/`timeout` as that flag's value, so the
# lockfile or duration looked like the command and the commit, PR create or merge behind it
# went unseen. The write-anchor walk, which does not pass wrapper_operands, missed even the
# known flags (`sudo -n timeout 5 tee /r/f` anchored nothing). The contract:
#   - after any env/sudo/doas flag not known to take a value, an operand wrapper reads as it
#     does with no prefix (A), in the selector scan too (B);
#   - a value-taking option still takes the wrapper as its value (B);
#   - write anchors see through the same prefixes, and the cd walk is unchanged (C);
#   - the commit, PR-create and PR-merge gates block these shapes (D).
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


print("=== A. after a flag the tables do not know, an operand wrapper reads as bare ===")
# Bare, not ground truth: #641 accepts `timeout 5 echo git commit` reading as a commit
# (fail-closed), and a prefix must not read differently from the command it runs.
for pre in ("sudo -b", "sudo -S", "sudo -A", "sudo -B", "sudo -P", "sudo -bn", "sudo -nb", "sudo -E -b",
            "sudo -i", "sudo --background", "sudo --stdin", "doas -x", "env --debug -v"):
    for wrap in ("flock x", "flock eval", "flock git", "flock -w 1 x", "timeout 5",
                 "timeout -s TERM 5"):
        for cmd in ("git commit -m x", "git -C /a commit", "bash -c 'git commit -m x'",
                    "gh pr merge 2", "bash -c 'gh pr merge 1'", "gh pr create"):
            bare = "%s %s" % (wrap, cmd)
            want = found(bare)
            check(want[0] or want[1] or want[3], "oracle detects  " + bare, want)
            c = "%s %s" % (pre, bare)
            check(found(c) == want, "as bare  " + c, (found(c), want))

print("=== B. value-taking options keep their value; the selector scan reads the same ===")
for c in ("sudo -u flock git commit -m x", "sudo -p timeout git commit -m x",
          "env -u flock git commit -m x", "doas -u timeout gh pr merge 1",
          "sudo -bu flock git commit -m x", "sudo -Sp timeout gh pr merge 1"):
    check(any(found(c)), "detected  " + c, found(c))
# ...in a cluster too, past a letter the tables do not know: -p's prompt is `timeout`.
for c in ("sudo -bp timeout echo git commit -m x", "sudo -bp timeout echo gh pr merge 1",
          "env -vu flock echo git commit -m x",
          # ...and by an abbreviation getopt_long accepts: --uns is --unset
          "env --uns timeout echo git commit -m x", "sudo --pro timeout echo git commit -m x"):
    check(not any(found(c)), "not detected  " + c, found(c))
# ...and a no-command mode runs neither: sudo -l only lists, doas -C checks a config file.
for c in ("sudo -l flock /tmp/lock git commit -m x", "sudo -l -b flock x git commit -m x",
          "doas -C flock echo git commit -m x", "sudo --list timeout 5 gh pr merge 1"):
    check(not any(found(c)), "not detected  " + c, found(c))
# ...nor where a dash word is read as a value, whichever way the launcher reads it:
# -u is -p's prompt, so -l lists. A known no-value flag after it still reads as #1562 does.
for c in ("sudo -p -u -l timeout 5 git commit -m x", "env -u -u -0 timeout 5 git commit -m x",
          "env -u -x -S 'echo /tmp/timeout' 5 git commit -m x",
          "env -u -x -Secho timeout 5 git commit -m x", "env -u -x --split-string=echo timeout 5 git commit -m x"):
    check(not any(found(c)), "not detected  " + c, found(c))
for c in ("env -u -0 -i flock x git commit -m x", "env -u -0 -v timeout 5 gh pr merge 1",
          "env -uSHELL - timeout 5 git commit -m x",
          "sudo -p -x -b timeout 5 git commit -m x", "sudo -u -b timeout 5 gh pr merge 1"):
    check(any(found(c)), "detected  " + c, found(c))
for c in ("sudo -bp timeout echo tee /r/f", "env --uns timeout echo tee /r/f",
          "sudo --list timeout 5 tee /r/f", "sudo -p -u -l timeout 5 tee /r/f",
          "sudo -l -n timeout 5 tee /r/f", "env -u -x -S 'echo /tmp/timeout' 5 tee /r/f",
          "env -u -x -Secho timeout 5 tee /r/f"):
    check(list(g.write_anchors(c)) == [], "no anchor  " + c)
check(not g.gh_pr_repo_override("sudo -bp timeout gh pr merge 1", "merge"),
      "no override  sudo -bp timeout gh pr merge 1")
for c in ("sudo -b timeout 5 gh pr merge 1", "sudo -S flock x gh pr merge 1",
          "sudo -b timeout 5 env GH_REPO=o/r gh pr merge 1", "doas -x flock x gh pr merge 1",
          "SUDO -b timeout 5 gh pr merge 1", "sudo -p -x -b timeout 5 env GH_REPO=o/r gh pr merge 1"):
    check(g.gh_pr_repo_override(c, "merge"), "unresolvable prefix  " + c)
for c in ("sudo -u timeout gh pr merge 1", "env -u flock gh pr merge 1",
          "sudo -b env -u X gh pr merge 1", "sudo -b nice gh pr merge 1",
          "sudo -l timeout 5 echo ok; gh pr merge 1", "doas -C flock echo ok; gh pr merge 1",
          "sudo -l -b timeout 5 echo ok; gh pr merge 1",
          # -U names the user whose rights -l lists; -T and --close-from take a number
          "sudo -U timeout -l echo ok; gh pr merge 1", "sudo -bU flock -l echo ok; gh pr merge 1",
          "sudo -T timeout echo ok; gh pr merge 1", "sudo --other timeout -l; gh pr merge 1",
          "env -u -x -S 'echo /tmp/timeout' 5 echo ok; gh pr merge 1",
          "env -u -x -Secho timeout 5 echo ok; gh pr merge 1"):
    check(not g.gh_pr_repo_override(c, "merge"), "no override  " + c)

print("=== C. write anchors see through the prefix; the cd walk does not move ===")
for pre in ("", "sudo -n", "sudo -b", "sudo -S", "env -i", "doas -n", "sudo -E -b", "env -uSHELL -v",
            "env -USTEVE", "env -LSTEVE -v"):
    for cmd, want in (("timeout 5 tee /r/f", ["/r/f"]), ("flock /l tee -a /r/f", ["/r/f"]),
                      ("flock -w 1 /l git -C /r commit -m x", ["/r"]),
                      ("timeout -s TERM 5 git -C /r push", ["/r"])):
        c = ("%s %s" % (pre, cmd)).strip()
        got = list(g.write_anchors(c))
        check(got == want, "anchors %s  %s" % (want, c), got)
for pre in ("sudo -n", "sudo -b", "env -i"):
    c = "%s timeout 5 cd /x; git commit" % pre
    got, want = g.effective_cwd(c, "/p"), g.effective_cwd("timeout 5 cd /x; git commit", "/p")
    check(got == want, "cwd as bare  " + c, (got, want))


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


print("=== D. the gates block these shapes, as they block the bare ones ===")
for gate, bare in (("pre-commit-gate.sh", "flock x bash -c 'git commit -m x'"),
                   ("pre-commit-gate.sh", "timeout 5 git commit -m x"),
                   ("pre-pr-gate.sh", "flock x gh pr create --fill"),
                   ("pre-merge-gate.sh", "timeout 5 gh pr merge 1 --squash")):
    want = decision(gate, bare)
    check(want.startswith("block: "), "%s blocks  %s" % (gate, bare), want)
    for pre in ("sudo -b ", "sudo -S ", "sudo -A "):
        got = decision(gate, pre + bare)
        check(got == want, "%s  %s" % (gate, pre + bare), got)

print()
print("════ gate-unknown-flag-wrapper-1567: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
