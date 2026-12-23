#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1547 -- a quoted here-document opened in a $(…), <(…), >(…) or backticks
# that close before its terminator line. zsh and bash 3.2 (macOS /bin/bash) end the here-document
# where the span closes and run the lines after it, so `x=$(cat <<'E')` then `git commit` then `E`
# commits. _split_inert_heredocs set those lines aside as data; _opener_in_closed_span keeps them.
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
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir"; exit 1; }
g=(git -C "$REPO" -c user.email=t@t -c user.name=t)
if ! { git init -q -b main "$REPO" && "${g[@]}" commit -q --allow-empty -m init \
        && "${g[@]}" checkout -q -b feature && "${g[@]}" commit -q --allow-empty -m ahead \
        && echo 'x = 1' > "$REPO/a.py" && "${g[@]}" add a.py; }; then
    echo "  FAIL  fixture repository"; exit 1
fi

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import itertools, json, os, shutil, subprocess, sys, time
ROOT, LIB, REPO = sys.argv[1:4]
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0
BT, NL, TAB = chr(96), chr(10), chr(9)
MARK = "echo RA''N >&2"         # prints RAN only when it runs: as data it reads RA''N


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def hook(script, cmd):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p, cwd=REPO,
                       capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        return "error: exit %d" % r.returncode
    try:      # an allow says nothing; anything but a block decision is no verdict
        return json.loads(r.stdout)["decision"] if r.stdout.strip() else "allow"
    except (ValueError, KeyError, TypeError):
        return "error: " + r.stdout[:200]


def shells():
    """zsh, and a bash 3.2, where this host has them: the shells that run these lines."""
    found = []
    if shutil.which("zsh"):
        found.append([shutil.which("zsh"), "-fc"])
    if os.path.exists("/bin/bash"):
        v = subprocess.run(["/bin/bash", "-c", "echo $BASH_VERSION"], capture_output=True, text=True)
        if v.stdout.startswith("3."):
            found.append(["/bin/bash", "-c"])
    return found


def runs(sh, prog):
    """True if it ran the marker, False if it did not and exited 0, None if the shell failed."""
    p = subprocess.run(sh + [prog], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                       timeout=10, env={"PATH": "/usr/bin:/bin"})
    return True if "RAN" in p.stderr else False if p.returncode == 0 else None


SHELLS = shells()
OPENS = (("$(", ")"), ("<(", ")"), (">(", ")"), (BT, BT), ('"$(', ')"'), ("$(echo $(", "))"))
INNER = ("cat <<'E'", 'cat <<"E"', "cat <<\\E", "cat <<-'E'", "true <<'E'", "cat <<'E' | cat")


def program(pre, o, c, inner, body, late, tail=""):
    term = TAB + "E" if "<<-" in inner else "E"
    if late:
        return pre + o + inner + NL + body + NL + term + NL + c + tail + NL
    return pre + o + inner + c + tail + NL + body + NL + term + NL


print("=== A. the span closes on the opener's line: its lines are commands ===")
for (o, c), inner, pre, tail in itertools.product(OPENS, INNER, ("x=", "echo ", "cat "), ("", " ; :")):
    p = program(pre, o, c, inner, MARK, False, tail)
    for sh in SHELLS:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    cmd = p.replace(MARK, "git commit -m x")
    check(g.git_commit(cmd)[0], "a commit: %r" % cmd, g.git_commit(cmd))
for c in ("x=$(cat <<'E')\ngh pr merge 3\nE\n", "x=$(cat <<'E')\n: `true`\ngh pr merge 3\nE\n"):
    check(g.gh_pr_count(c, "merge") == 1, "a merge: %r" % c, g.gh_pr_count(c, "merge"))
check(g.gh_pr("x=`cat <<'E'`\ngh pr create --fill\nE\n", "create")[0], "a create")
check(g.gh_pr_count("x=$(cat <<'E')\ngh pr merge 1\nE\ngh pr merge 2", "merge") == 2, "both merges counted")
# A here-document opened after it, on its line or the next, takes the lines as its text.
for p in ("x=$(cat <<'E'); cat <<'F'\n" + MARK + "\nE\nF\n", "x=$(cat <<'E')\ncat <<'F'\n" + MARK + "\nE\nF\n"):
    for sh in SHELLS:
        check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
    check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "no commit: %r" % p)
# ACCEPTED OVER-BLOCK: past eight openers on a line, the lines after it are read as commands.
check(g.git_commit("x=$(cat <<'E')" * 9 + "; cat <<'F'\ngit commit\nE\nF\n")[0], "nine on a line")
c = "echo '" + "<<" * 8 + "'; x=$(cat <<'E'); cat <<'F'\ngit commit\nE\nF\n"   # only openers count
check(not g.git_commit(c)[0], "no commit: %r" % c)
# The cd, the merge and the write in those lines count too.
c = "x=$(cat <<'E')\ncd /r\nE\ngit commit"
check(g.git_commit(c, with_untrusted_cd=True) == (True, "", False, "/r"), "its cd: %r" % c)
c = "x=$(cat <<'E')\ncd /r\nE\ngh pr merge 3"
check(g.gh_pr(c, "merge", with_untrusted_cd=True) == (True, "", "3", "/r"), "a merge's cd: %r" % c)
c = "x=$(cat <<'E')\ngit merge topic\nE\n"
check(g.git_ref_op(c, with_untrusted_cd=True)[:3] == ("merge", "", ["topic"]), "a ref merge: %r" % c)
c = "x=$(cat <<'E')\ntee /r/f\nE\n"
check(list(g.write_anchors(c)) == ["/r/f"], "a write: %r" % c, list(g.write_anchors(c)))

print("=== B. a backtick in the text ends the backticks around it ===")
for inner, pre in itertools.product(INNER, ("x=", "echo ")):
    p = program(pre, BT, BT, inner, ": " + BT + "true" + BT + NL + MARK, True)
    for sh in SHELLS:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    cmd = p.replace(MARK, "git commit -m x")
    check(g.git_commit(cmd)[0], "a commit: %r" % cmd, g.git_commit(cmd))

print("=== C. the span closes after the terminator, or there is none: the text is data ===")
for (o, c), inner, pre in itertools.product(OPENS, INNER, ("x=", "echo ")):
    p = program(pre, o, c, inner, MARK, True)
    for sh in SHELLS:
        check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
    cmd = p.replace(MARK, "git commit -m x")
    if pre == "x=" and o == "$(echo $(":     # ACCEPTED OVER-BLOCK, as on main
        check(g.git_commit(cmd)[0], "read as on main: %r" % cmd, g.git_commit(cmd))
        continue
    check(not g.git_commit(cmd)[0], "no commit: %r" % cmd, g.git_commit(cmd))
for p in ("(cat <<'E')\n" + MARK + "\nE\n", "{ cat <<'E'; }\n" + MARK + "\nE\n",
          "cat <<'E' $(echo /dev/null)\n" + MARK + "\nE\n", "echo $(date) <<'E'\n" + MARK + "\nE\n"):
    for sh in SHELLS:
        check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
    cmd = p.replace(MARK, "git commit -m x")
    check(not g.git_commit(cmd)[0], "no commit: %r" % cmd, g.git_commit(cmd))
# The line is read with its quotes: a ${…} holds a span, a quoted $( does not.
for p, ran in (("x=$'\\'' $(cat <<'E')\n" + MARK + "\nE\n", True), ("x=${y:-$(cat <<'E')}\n" + MARK + "\nE\n", True),
               ('echo "' + BT + "cat <<'E'" + BT + '"\n' + MARK + "\nE\n", True), ("echo '$(' <<'E'\n" + MARK + "\nE\n", False)):
    for sh in SHELLS:
        check(runs(sh, p) is ran, "%s %s it: %r" % (sh[0], "runs" if ran else "does not run", p))
    cmd = p.replace(MARK, "git commit -m x")
    check(bool(g.git_commit(cmd)[0]) == ran, "%s: %r" % ("a commit" if ran else "no commit", cmd), g.git_commit(cmd))
# A ) in the text does not end the $( for zsh or bash 5, nor for the reader: no false block.
p = "x=$(cat <<'E'\n(a)\n" + MARK + "\nE\n)\n"
for sh in SHELLS:
    check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "no commit: %r" % p)
# ACCEPTED MISS (#1576): bash 3.2 ends the $( at an unbalanced ) in the text and runs the rest.
p = "x=$(cat <<'E'\n)\n" + MARK + "\nE\n)\n"
for sh in SHELLS:
    if "zsh" in sh[0]:
        check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "pinned miss, #1576: %r" % p)
c = "gh issue comment 1 --body \"$(cat <<'EOF'\nthen git commit and gh pr merge 1\nEOF\n)\""
check(not g.git_commit(c)[0] and g.gh_pr_count(c, "merge") == 0, "prose in a body: %r" % c)

print("=== D. bounded: one reading per opener line ===")
for c in (("x=$(cat <<'E')" + NL) * 3000 + "E" + NL, "$(:) " * 2000 + " $(cat <<'E')" * 1000 + NL + "E" + NL,
          "x=$(cat <<'E')" * 2000 + NL + "E" + NL, ("echo '$(' <<'E'" + NL + "x" + NL + "E" + NL) * 2000,
          "echo " + "$( " * 3000 + "cat <<'E'" + NL + "x" + NL + "E" + NL):
    t = time.time()
    g.git_commit(c)
    check(time.time() - t < 10, "in time: %d bytes" % len(c), time.time() - t)

# ACCEPTED OVER-BLOCK: past four open spans around an opener its text is read as commands.
check(g.git_commit("echo " + "$(echo " * 5 + "$(cat <<'E'\ngit commit\nE\n" + ")" * 6)[0], "five open")
check(not g.git_commit("echo " + "$(echo " * 3 + "$(cat <<'E'\ngit commit\nE\n" + ")" * 4)[0], "three open")

print("=== E. the real gates ===")
PR, COMMIT, MERGE = "pre-pr-gate.sh", "pre-commit-gate.sh", "pre-merge-gate.sh"
for script, c, want in (
        (COMMIT, "x=$(cat <<'E')\ngit commit -m x\nE", "block"),
        (COMMIT, "x=`cat <<'E'\n: `true`\ngit commit -m x\nE\n`", "block"),
        (MERGE, "x=$(cat <<'E')\ngh pr merge 3 --squash\nE", "block"),
        (PR, "cat <(cat <<'E')\ngh pr create --fill\nE", "block"),
        (COMMIT, "x=$(cat <<'E'\ngit commit -m x\nE\n)", "allow")):
    got = hook(script, c)
    check(got == want, "%s %s: %r" % (want, script, c), got)

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
