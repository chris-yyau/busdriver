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
        v = subprocess.run(["/bin/bash", "-c", "echo $BASH_VERSION"], capture_output=True, text=True,
                           timeout=10, env={"PATH": "/usr/bin:/bin"})
        if v.stdout.startswith("3."):
            found.append(["/bin/bash", "-c"])
    return found


def runs(sh, prog):
    """True if it ran the marker, False if it did not and exited 0, None if the shell failed."""
    try:
        p = subprocess.run(sh + [prog], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           timeout=10, env={"PATH": "/usr/bin:/bin"})
    except subprocess.TimeoutExpired:
        return None             # a hang fails its row, not the suite
    return True if "RAN" in p.stderr else False if p.returncode == 0 else None


SHELLS = shells()
ZSH = [s for s in SHELLS if "zsh" in s[0]]
if not SHELLS:
    print("  skip  no zsh or bash 3.2 here: the rows that run a shell are not run")
def bash5():
    """A bash 5 or later on this host, or None."""
    for b in (shutil.which("bash"), "/opt/homebrew/bin/bash", "/usr/local/bin/bash"):
        if b and os.path.exists(b):
            v = subprocess.run([b, "-c", "echo $BASH_VERSION"], capture_output=True, text=True,
                               timeout=10, env={"PATH": "/usr/bin:/bin"}).stdout
            if v.split(".")[0].isdigit() and int(v.split(".")[0]) >= 5:
                return b
    return None


BASH5 = bash5()
OPENS = (("$(", ")"), ("<(", ")"), (">(", ")"), (BT, BT), ('"$(', ')"'), ("$(echo $(", "))"))
INNER = ("cat <<'E'", 'cat <<"E"', "cat <<\\E", "cat <<-'E'", "true <<'E'", "cat <<'E' | cat")


def program(pre, o, c, inner, body, late, tail=""):
    term = TAB + "E" if "<<-" in inner else "E"
    if late:
        return pre + o + inner + NL + body + NL + term + NL + c + tail + NL
    return pre + o + inner + c + tail + NL + body + NL + term + NL


print("=== A. the span closes on the opener's line: its lines are commands ===")
for (o, c), inner, pre, tail in itertools.product(OPENS, INNER, ("x=", "echo ", "cat "), ("", " ; :")):
    if pre == "cat " and o == ">(":
        continue                # cat reads the pipe it writes to: on Linux it waits for ever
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
# Many here-documents in one case or on one line are each read as data (the cap is on text walked).
c = "case y in\ny)\n" + "cat <<'F'\nx\nF\n" * 9 + "cat <<'E'\ngit commit\nE\n;;\nesac\n"
check(not g.git_commit(c)[0], "no commit after nine in a case arm")
check(not g.git_commit("x=$(cat <<'E')" * 9 + "; cat <<'F'\ngit commit\nE\nF\n")[0], "nine on a line")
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

# The span may open on an earlier line, or be zsh's =(…): zsh and bash 3.2 still end it there.
for p, who in (("x=$(\ncat <<'E')\n" + MARK + "\nE\n", SHELLS), ("x=" + BT + "\ncat <<'E'" + BT + "\n" + MARK + "\nE\n", SHELLS),
               ("cat <(\necho a\ncat <<'E')\n" + MARK + "\nE\n", SHELLS),
               ("cat =(cat <<'E')\n" + MARK + "\nE\n", [s for s in SHELLS if "zsh" in s[0]]),
               ("x==(\ncat <<'E')\n" + MARK + "\nE\n", [s for s in SHELLS if "zsh" in s[0]])):
    for sh in who:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    cmd = p.replace(MARK, "git commit -m x")
    check(g.git_commit(cmd)[0], "a commit: %r" % cmd, g.git_commit(cmd))
check(g.gh_pr_count("x=$(\ncat <<'E')\ngh pr merge 3\nE\n", "merge") == 1, "a merge after an earlier line's $(")
# bash 5 reads the lines up to E as its text instead, and the here-document opened in them as text: what
# it runs after E is read too.
p = "x=$(cat <<'E')\ncat <<'G'\nE\n" + MARK + "\nG\n"
if BASH5:
    check(runs([BASH5, "-c"], p) is True, "bash 5 runs it: %r" % p)
for sh in SHELLS:
    check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(g.git_commit(p.replace(MARK, "git commit -m x"))[0], "a commit: %r" % p)
# Each merge counted once: bash 5 runs one between the terminators, every shell one after them.
# Backticks are cut as text first in bash 5 too, so there it runs none between them.
for (o, c), inner in itertools.product(OPENS, INNER):
    t = TAB + "E" if "<<-" in inner else "E"
    for p in (o + inner + c + "\ncat <<'G'\n" + t + "\ngh pr merge 1\nG\n",
              o + inner + c + "\ncat <<'G'\n" + t + "\nG\ngh pr merge 1\n",
              o + inner + c + "\ncat <<'G'\n" + t + "\ngh pr merge 1\nG\ngh pr merge 2\n"):
        want = p.count("gh pr merge") - (o == BT or o == '"$(' and "\\E" in inner) * (t + "\ngh" in p)
        if o == BT and "| cat" in inner:       # ACCEPTED OVER-COUNT, as on main: none runs between them
            check(g.gh_pr_count("x=" + p, "merge") >= want, "at least %d merge(s): %r" % (want, "x=" + p))
            continue
        if o == '"$(' and "\\E" in inner and t + "\ngh" in p:     # ACCEPTED MISS (#1579), as on main
            check(g.gh_pr_count("x=" + p, "merge") == want, "pinned miss, #1579: %r" % ("x=" + p))
            continue
        check(g.gh_pr_count("x=" + p, "merge") == want, "%d merge(s): %r" % (want, "x=" + p), g.gh_pr_count("x=" + p, "merge"))
# A quoted <<- before another opener on the line is no unquoted one.
p = "x=$(cat <<-'E'); cat <<'G'\n" + MARK + "\n\tE\nG\n"
for sh in SHELLS:
    check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "no commit: %r" % p)
# ACCEPTED MISS (#1576): bash 3.2 alone runs the lines after x==(, as main misses them too.
check(not g.git_commit("x==(cat <<'E'); cat <<'G'\ngit commit\nE\nG\n")[0], "pinned miss, #1576")

# A case pattern's ) closes no span: the $( around it is still read.
for p, who in (("x=$(case y in\na) :;;\nesac\ncat <<'E')\n" + MARK + "\nE\n", [s for s in SHELLS if "zsh" in s[0]]),
               ("cat <=(cat <<'E')\n" + MARK + "\nE\n", [s for s in SHELLS if "zsh" in s[0]])):
    for sh in who:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    cmd = p.replace(MARK, "git commit -m x")
    check(g.git_commit(cmd)[0], "a commit: %r" % cmd, g.git_commit(cmd))
p = "case y in\na) :;;\nesac\ncat <<'E'\n" + MARK + "\nE\n"
for sh in SHELLS:
    check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "no commit after a case: %r" % p)

# A here-document's text already set aside is passed over: its apostrophe opens no string (#1547).
for p in ("echo case\ncat <<'F'\ndon't\nF\ncat <<\"E\"\n" + MARK + "\nE\n",
          "case y in\ny) cat <<'F'\ndon't\nF\ncat <<\"E\"\n" + MARK + "\nE\n;;\nesac\n",
          "x=$(\ncat <<'F'\ndon't\nF\ncat <<'E'\n" + MARK + "\nE\n)\n"):
    for sh in SHELLS if "$(" not in p else ZSH:     # bash 3.2 matches the ' in a $( as a quote
        check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
    check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "no commit: %r" % p)
p = "x=$(\ncat <<'F'\ndon't\nF\ncat <<'E')\n" + MARK + "\nE\n"
for sh in ZSH:
    check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
check(g.git_commit(p.replace(MARK, "git commit -m x"))[0], "a commit: %r" % p)

# A comment is passed over, and a long text set aside costs the walks nothing.
check(not g.git_commit("case y in\ny) # ${\ncat <<\"E\"\ngit commit -m x\n}\nE\n;;\nesac\n")[0], "no commit: a ${ in a comment")
c = "case y in\ny)\ncat <<'B'\n" + "x" * 600000 + "\nB\n" + "cat <<'F'\nx\nF\n" * 5 + "cat <<'E'\ngit commit\nE\n;;\nesac\n"
check(not g.git_commit(c)[0], "no commit after a long text in a case arm")

# A case after if or while, or nested in an arm, is read by the span readers themselves.
for p in ("x=$(if case y in\na) :;;\nesac; then :; fi\ncat <<'E')\n" + MARK + "\nE\n",
          "x=$(while case y in\ny) false;;\nesac; do :; done\ncat <<'E')\n" + MARK + "\nE\n",
          "x=$(case y in\ny) case z in\nz) :;;\nesac;;\nesac\ncat <<'E')\n" + MARK + "\nE\n"):
    for sh in ZSH:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    check(g.git_commit(p.replace(MARK, "git commit -m x"))[0], "a commit: %r" % p)
# A long script before the first here-document costs the walks nothing: they read it once.
check(not g.git_commit("#" + "x" * 600000 + "\ncat <<'E'\ngit commit\nE\n")[0], "no commit after a long comment")
c = ("x=$(cat <<'E')\ncat <<'F'\nx\nF\n") * 3000
t0 = time.time()
g.git_commit(c)
check(time.time() - t0 < 10, "in time: fences with no terminator", time.time() - t0)
# A walk from an earlier opener that misreads what lies between still has the line's own reading.
for c in ("x=$(\ncat <<'A' <<'B'\nit's\nA\nB\ncat <<'E')\ngit commit\nE\n",
          "x=$(\ncat <<'A' <<'B'\nit's\nA\n$(\nB\ny=$(cat <<'E')\ngit commit\nE\n)\n"):
    check(g.git_commit(c)[0], "a commit: %r" % c)
# ACCEPTED OVER-BLOCK: with no terminator what bash 5 reads is not certain, so the rest is commands.
p = "x=$(cat <<'E')\ncat <<'F'\n" + MARK + "\nF\n:\n"
for sh in SHELLS + ([[BASH5, "-c"]] if BASH5 else []):
    check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(g.git_commit(p.replace(MARK, "git commit -m x"))[0], "read as commands: %r" % p)
# What bash 5 runs of a text the zsh reading hands an interpreter is read too. ACCEPTED OVER-COUNT:
# a merge there is read in both.
c = "x=$(cat <<'E')\nbash <<'F'\nE\ngh pr merge 1\nF\n"
check(g.gh_pr_count(c, "merge") >= 1, "a merge: %r" % c, g.gh_pr_count(c, "merge"))
p = "x=$(cat <<'E')\nbash <<'F'\ncat <<'G'\nE\n" + MARK + "\nG\nF\n:\n"
if BASH5:
    check(runs([BASH5, "-c"], p) is True, "bash 5 runs it: %r" % p)
check(g.git_commit(p.replace(MARK, "git commit -m x"))[0], "a commit: %r" % p)
# What only bash 5 runs keeps its directory: it is that reading's top level.
pre = "x=$(cat <<'E')\ncat <<'F'\nE\n"
for body, want in (("git -C /tmp commit", "/tmp"), ("cd /tmp && git commit", "/tmp")):
    c = pre + body + "\nF\n:\n"
    check(g.git_commit(c)[:2] == (True, want), "scoped %s: %r" % (want, c), g.git_commit(c))
c = pre + "cd /tmp && gh pr merge 2\nF\n:\n"
check(g.gh_pr(c, "merge")[:2] == (True, "/tmp"), "scoped merge: %r" % c, g.gh_pr(c, "merge"))
c = "x=$(cat <<'E')\ngit -C /tmp commit\nE\n"
check(g.git_commit(c)[:2] == (True, "/tmp"), "scoped as zsh reads it: %r" % c, g.git_commit(c))
# Each other reading, as bash 5 has it too: past a comment with a quote, a redirection.
for body in ("# it's fine\ngit -C /tmp commit", "git 2>&1 -C /tmp commit", "# it's\ncd /tmp && gh pr merge 2"):
    c = pre + body + "\nF\n:\n"
    f = g.gh_pr(c, "merge") if "merge" in body else g.git_commit(c)
    check(f[:2] == (True, "/tmp"), "read past it: %r" % c, f)
# A program handed on is read both ways, however the command around it is read.
for inner in ('x=$(cat <<"E")\ncat <<"F"\nE\ngit merge t\nF\n:\n', 'x=$(cat <<"E")\ngit merge t\nE\n'):
    for w in ("arch -e GIT_DIR=/x bash -c '%s'", "bash -c '%s'"):
        c = w % inner
        check(g.git_ref_op(c)[0] == "merge", "a merge: %r" % c, g.git_ref_op(c))
        c = c.replace("git merge t", "git commit")
        check(g.git_commit(c)[0], "a commit: %r" % c)
# A `#` in a word is no comment: after an escaped character, a `$(…)`, `a=(…)` or extglob's `@(…)`.
for p in ("echo $(echo a)# `\ncat <<'E' # `\n" + MARK + "\nE\n`\n",
          "echo foo\\)# `\ncat <<'E' # `\n" + MARK + "\nE\n`\n",
          "echo foo\\ # `\ncat <<'E' # `\n" + MARK + "\nE\n`\n",
          "a=(x)# `\ncat <<'E' # `\n" + MARK + "\nE\n`\n",
          "a+=(x)# `\ncat <<'E' # `\n" + MARK + "\nE\n`\n",
          "shopt -s extglob\necho @(a)# `\ncat <<'E' # `\n" + MARK + "\nE\n`\n"):
    if BASH5:
        check(runs([BASH5, "-c"], p) is True, "bash 5 runs it: %r" % p)
    c = p.replace(MARK, "git commit -m x")
    check(g.git_commit(c)[0], "a commit: %r" % c)
# ACCEPTED OVER-BLOCK: after a case pattern's or a subshell's `)` a `#` starts a comment, but after
# `a=(x)`, extglob's `@(x)` or zsh's `foo(N)` it does not, and the walk cannot tell them apart.
for p in ("case x in\nx)# `\ncat <<'E' # `\n" + MARK + "\nE\n;;\nesac\n",
          "(echo a)# `\ncat <<'E' # `\n" + MARK + "\nE\n:\n",
          "if (true)# `\nthen\ncat <<'E' # `\n" + MARK + "\nE\nfi\n"):
    for sh in SHELLS:
        check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
    c = p.replace(MARK, "git commit -m x")
    check(g.git_commit(c)[0], "read as in a word: %r" % c, "allowed: update this row")
c = "shopt -s extglob\necho !(foo)#bar\ncat <<'E'\ngit commit -m x\nE\n:\n"
check(not g.git_commit(c)[0], "no commit: %r" % c)
# The walk reads a `#` after a `)` both ways: a case pattern's comment hides the backtick there.
for p in ("case x in\nx)# `\n`cat <<'E'`\n" + MARK + "\nE\n;;\nesac\n",
          "x=$(case x in\nx)# `\n`cat <<'E'`\n" + MARK + "\nE\n;;\nesac\n)\n"):
    for sh in ZSH:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    c = p.replace(MARK, "git commit -m x")
    check(g.git_commit(c)[0], "a commit: %r" % c)
# Two such `)#` before an opener: read as commands, whichever way each is (ACCEPTED OVER-BLOCK).
p = "case x in\nx)# `\na=(x)# `\n`cat <<'E'`\n" + MARK + "\nE\n;;\nesac\n"
for sh in ZSH:
    check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
c = p.replace(MARK, "git commit -m x")
check(g.git_commit(c)[0], "a commit: %r" % c)
# A quote in a comment after a `)` hides nothing: the reading without comments reads past it.
for p in ("case x in\nx)# it's\nx=$(cat <<'E')\n" + MARK + "\nE\n;;\nesac\n",
          "case x in\nx)# say \"hi\nx=$(cat <<'E')\n" + MARK + "\nE\n;;\nesac\n",
          "(echo a)# it's\nx=$(cat <<'E')\n" + MARK + "\nE\n"):
    for sh in SHELLS:
        check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    c = p.replace(MARK, "git commit -m x")
    check(g.git_commit(c)[0], "a commit: %r" % c)
# A case pattern's `)` in a span stepped into may end it, as bash 3.2 has it: read as commands.
for o in ("x=$(", "cat <(", "echo >("):
    p = o + "\ncase y in\ny)# `\ncat <<'E' # `\n" + MARK + "\nE\n;;\nesac\n)\n:\n"
    for sh in SHELLS:
        if "zsh" not in sh[0]:
            check(runs(sh, p) is True, "%s runs it: %r" % (sh[0], p))
    c = p.replace(MARK, "git commit -m x")
    check(g.git_commit(c)[0], "a commit: %r" % c)
# A restored piece is a program of its own: its quotes reach nothing after it.
for q in ("'", '"', BT, "$("):
    c = "x=$(cat <<'E')\ncat <<'G'\nE\necho " + q + "\nG\ngit commit\n"
    check(g.git_commit(c)[0], "a commit after %r: %r" % (q, c))
# Fences that overlap: each here-document after them still read as data.
c = "x=$(cat <<'E')\ny=$(cat <<'D')\ncat <<'F'\nx\nF\nD\nE\ncat <<'G'\ngit commit\nG\n"
check(not g.git_commit(c)[0], "no commit after two fences: %r" % c)
p = "x=$(cat <<'E')\ny=$(cat <<'D')\ncat <<'F'\nD\n" + MARK + "\nF\nE\n:\n"     # data to all three
for sh in SHELLS + ([[BASH5, "-c"]] if BASH5 else []):     # zsh runs E (not found), then :
    check(runs(sh, p) is False, "%s does not run it: %r" % (sh[0], p))
check(not g.git_commit(p.replace(MARK, "git commit -m x"))[0], "no commit: %r" % p)

# Programs one after another: a commit in the whole exactly when one of them has one.
PIECES = ["x=$(cat <<'E')\n" + MARK + "\nE\n", "x=$(cat <<'E')\ncat <<'F'\n" + MARK + "\nE\nF\n",
          "x=$(cat <<'E')\ncat <<'G'\nE\n" + MARK + "\nG\n", "x=$(cat <<'E'\n" + MARK + "\nE\n)\n",
          "x=" + BT + "cat <<'E'" + BT + "\n" + MARK + "\nE\n", "x=$(\ncat <<'E')\n" + MARK + "\nE\n",
          "cat <<'E'\n" + MARK + "\nE\n", "x=$(cat <<'E'); cat <<'G'\n" + MARK + "\nE\nG\n", MARK + "\n", ": ok\n"]
for a, b in itertools.product(PIECES, PIECES):
    one, two = (g.git_commit(x.replace(MARK, "git commit -m x"))[0] for x in (a, b))
    both = g.git_commit((a + b).replace(MARK, "git commit -m x"))[0]
    check(bool(both) == bool(one or two), "one after another: %r" % (a + b), (one, two, both))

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
