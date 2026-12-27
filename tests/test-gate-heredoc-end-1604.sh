#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1604 -- a quoted here-document keeps a backslash at the end of a line as text, but
# the readers joined that line to the next one. When the next one was the end of the text, the text never
# ended for them, and a quote in it hid the git or gh command that follows. The contract:
#   - the command after such a text is seen, with its directory, base, repository and count (A, B);
#   - the text stays data, and an unquoted here-document still joins its lines (C);
#   - the gates block what they let through (D), well inside the hook timeout (E).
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
        && "${g[@]}" checkout -q main; }; then
    echo "  FAIL  fixture repository"; exit 1
fi

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import importlib, json, subprocess, sys, time
ROOT, LIB, REPO = sys.argv[1:4]
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0
BS, D, NL = chr(92), chr(36), chr(10)     # a backslash, a dollar sign, a newline


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def hook(script, cmd, **extra):
    p = json.dumps(dict({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}}, **extra))
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p, cwd=REPO,
                       capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        return "error: exit %d" % r.returncode
    try:      # an allow says nothing; anything but a block decision is no verdict
        return json.loads(r.stdout)["decision"] if r.stdout.strip() else "allow"
    except (ValueError, KeyError, TypeError):
        return "error: " + r.stdout[:200]


A = "don't "


def doc(text, opener="cat <<'EOF'", end="EOF", pre="", post="\n"):
    return pre + opener + NL + text + NL + end + post


print("=== A. the command after the text is seen; bash 5 and zsh run it, main read none ===")
HIDDEN = [doc(A + BS), doc("don't" + NL + "tail " + BS), doc('say "hi ' + BS), doc(A + BS * 3),
          doc(A + BS, 'cat <<"EOF"'), doc(A + BS, "cat <<" + BS + "EOF"), doc(A + BS, "cat <<-'EOF'"),
          doc(A + BS, "cat <<-'EOF'", chr(9) + "EOF"), doc(A + BS, "cat <<''", ""), doc(A + BS, "cat <<E'O'F"), doc(A + NL + "EOF" + BS), doc(A + NL + BS, "cat <<''", ""),
          doc("it's " + BS + NL + '"q" ' + BS * 2, "cat <<E'O'F"),
          doc(A + BS, "cat <<'EOF' | sort"), doc(A + BS, "cat <<'EOF' " + BS + NL + "  -"),
          doc(A + BS, pre="B=" + D + "(", post=NL + ")" + NL), doc(A + BS, pre="cat <(", post=NL + ")" + NL),
          doc(A + BS, pre="{ ", post=NL + "}" + NL), doc(A + BS) + "# it's" + NL,
          "cat <<'A' <<'B'" + NL + "x" + NL + "A" + NL + A + BS + NL + "B" + NL,      # two on one line
          "cat <<'A' <<'B'" + NL + "B" + NL + "A" + NL + A + BS + NL + "B" + NL,
          doc(chr(9) + "EOF" + NL + A + BS), doc("x") + doc(A + BS),
          doc(A + BS, "cat <<'EOF' " + '"x' + NL + "EOF" + NL + '"')]                  # its line in a string first
for c in HIDDEN:
    got = [g.git_commit(c + "git commit -m x")[0], g.gh_pr(c + "gh pr merge 3", "merge")[0],
           g.gh_pr(c + "gh pr create --fill", "create")[0], g.git_ref_op(c + "git merge topic")[0]]
    check(got == [True, True, True, "merge"], "%r" % c, got)
for c in ("bash <<'OUT'" + NL + HIDDEN[0] + "git commit -m x" + NL + "OUT",
          'bash -c "' + doc(A + BS * 2) + 'git commit -m x"', "bash -c '" + doc('say "hi ' + BS, 'cat <<"EOF"') + "git commit -m x'",
          HIDDEN[0] + "git 2>f commit -m x", HIDDEN[0] + "git " + BS + NL + "commit -m x"):
    check(g.git_commit(c)[0], "%r" % c)

print("=== the last word of a text that a shell runs is whole ===")
# In the `eval` one bash 5 and dash run `commit\`, since `$(` drops the last newline; zsh runs the commit.
for opener, post in (("bash <<'EOF'", ""), ("sh <<" + BS + "EOF", ""), ("cat <<'EOF' | bash", ""), ("{ bash; } <<'EOF'", ""),
                     ('eval "' + D + "(cat <<'EOF'", NL + ')"'), ("bash <(cat <<'EOF'", NL + ")")):
    for pre in ("", "# don't" + NL, doc("don't", "cat <<'Q'", "Q"), doc(A + BS, "cat <<'Q'", "Q")):
        got = [g.git_commit(doc(pre + "git commit" + BS, opener, post=post))[0], g.gh_pr(doc(pre + "gh pr merge" + BS, opener, post=post), "merge")[0],
               g.gh_pr(doc(pre + "gh pr create" + BS, opener, post=post), "create")[0], g.git_ref_op(doc(pre + "git merge topic" + BS, opener, post=post))[0],
               g.git_commit(doc(pre + "git commit -m x" + BS * 2, opener, post=post))[0]]
        check(got == [True, True, True, "merge", True], "%r" % doc(pre + "git commit" + BS, opener, post=post), got)
        got = [c for c in (doc(pre + "git commit" + BS * n, opener, post=post) for n in (2, 3)) if g.git_commit(c)[0]]
        check(not got, "%r: a backslash that stays is of the word" % doc(pre + "git commit" + BS * 2, opener, post=post), got)

print("=== B. it is read as after a text without the backslash ===")
plain, hidden = doc("text"), HIDDEN[0]
for label, read, c in (
        ("a base", g.gh_pr_create_branches, "gh pr create --fill --base other"),
        ("a base on the next line", g.gh_pr_create_branches, "gh pr create --fill " + BS + NL + "  --base other"),
        ("a head", g.gh_pr_create_branches, "gh pr create --fill --head other"),
        ("another repository", lambda c: g.gh_pr_repo_override(c, "merge"), "gh pr merge 3 -R o/r"),
        ("two merges", lambda c: g.gh_pr_count(c, "merge"), "gh pr merge 3; gh pr merge 4"),
        ("company", g.gh_pr_create_has_company, "gh pr create --fill; git push"),
        ("a directory", lambda c: g.git_commit(c, True), "git -C /x commit -m x"),
        ("a cd before", lambda c: g.git_commit("cd /x && " + c, True), "git commit -m x"),
        ("a merge", lambda c: g.git_ref_op(c, True), "git merge topic")):
    check(read(hidden + c) == read(plain + c) and read(plain + c), label, read(hidden + c))

print("=== C. what no shell runs stays text ===")
# ACCEPTED OVER-BLOCK, as on main: `git commit \\` as the last line of a text with no quote in it.
for c in (doc(A + BS + NL + "git commit -m x " + BS), doc(A + NL + "git commit -m x " + BS), doc(A + NL + "git commit -m x")):
    check(not g.git_commit(c)[0], "%r" % c)
check(not g.git_commit(doc(A + BS, "cat <<EOF") + "git commit -m x")[0], "an unquoted here-document: the shell joins its lines too")
c = doc(A + NL + "_EOF" + NL + "git commit -m x" + NL + "tail" + BS)
check(not g.git_commit(c)[0], "%r" % c)
print("=== a line continuation elsewhere is joined as before, also above a line that looks like the end ===")
for end in ("-tree", "EOF", "--x", "git commit", "git commit ", "git commit -m x", ""):
    for opener in ("cat <<'%s'", 'cat <<-"%s"', "x=1; cat <<'%s' | sort", "cat <<'%s' >" + '"out"', "# cat <<'%s'" + NL + "cat <<'%s'"):
        texts = ("text", "a" + NL + "b", A, 'say "hi', "a " + BS, A + BS, "git commit" + BS, NL + "x")
        texts = [t for t in texts if (end or NL not in t) and (end or t != "git commit" + BS)]     # the over-block above
        bad = [(t, rest) for t in texts for rest in ("git commit" + BS + NL + "-tree", "git commit" + BS + NL + end + "-tree",
               "echo a" + BS + NL + end + NL + "ls") if g.git_commit(doc(t, opener.replace("%s", end), end) + rest)[0]]
        check(not bad, "%r" % opener.replace("%s", end), bad[:2])

print("=== two on one line: the second is read as without the backslash, and an unquoted one ends where the shell ends it ===")
for above in ("a " + BS, "a" + BS + NL + BS, BS * 3, BS * 3 + NL + BS):
    c = "cat <<A <<'B'" + NL + above + NL + "A" + NL + A + BS + NL + "B" + NL + "git commit -m x" + NL + "A" + NL + "B" + NL + "true"
    check(not g.git_commit(c)[0], "%r" % c)
for above in ("a", "a" + BS * 2, BS, BS + NL + BS):       # there it ends, and the commit runs
    c = "cat <<A <<'B'" + NL + above + NL + "A" + NL + A + BS + NL + "B" + NL + "git commit -m x"
    check(g.git_commit(c)[0], "%r" % c)
TAB = chr(9)
for above in (TAB + BS, "a" + NL + TAB * 2 + BS + NL + BS, TAB + BS * 2 + NL + TAB + BS):       # `<<-` drops the tabs, so there it ends
    c = "cat <<-A <<'B'" + NL + above + NL + "A" + NL + A + BS + NL + "B" + NL + "git commit -m x"
    check(g.git_commit(c)[0], "%r" % c)
for opener, above in (("<<-A", "a" + BS + NL + TAB + BS), ("<<-A", TAB + "a" + BS), ("<<-A", TAB + BS * 3), ("<<A", TAB + BS)):
    c = "cat " + opener + " <<'B'" + NL + above + NL + "A" + NL + A + BS + NL + "B" + NL + "git commit -m x" + NL + "A" + NL + "B" + NL + "true"
    check(not g.git_commit(c)[0], "%r" % c)
for rest in ("echo x", "echo r", "ls -r"):       # an unquoted text that never ends, up to a letter that marks what is hidden
    c = "cat <<A <<'B'" + NL + "'" + BS + NL + "A" + NL + "B" + NL + rest
    try:
        got = g.git_commit(c)[0]
    except ValueError as error:
        got = error
    check(got is False, "%r" % c, got)
for one in ("A", "-tree", "git commit"):
    for two in ("B", "E F", "git commit"):
        opener = "cat <<'%s' <<'%s'" % (one, two) + NL
        bad = [(s, t) for s in ("a", A, "git commit") for t in ("b", A, 'say "hi', "git commit -m no") if
               g.git_commit(opener + s + BS + NL + one + NL + t + BS + NL + two + NL + "true")[0]
               and not g.git_commit(opener + s + "#" + NL + one + NL + t + "#" + NL + two + NL + "true")[0]]
        check(not bad, "%r" % opener, bad[:2])

print("=== D. the gates block; on main they let the call through ===")
with open(REPO + "/n.py", "w") as f:
    f.write("x = 1\n")
subprocess.run(["git", "-C", REPO, "add", "n.py"], check=True)
for gate, c in (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
                ("pre-merge-gate.sh", "gh pr merge 3"), ("ref-ff-gate.sh", "git merge --ff-only feature")):
    got = hook(gate, doc(A + NL + c + " " + BS) + "true")
    check(got == "allow", "%s allows it as text" % gate, got)
    got = hook(gate, hidden + c)
    check(got == "block", "%s blocks it after the text" % gate, got)

print("=== E. long commands stay far inside the 10 s hook timeout ===")
for label, c in (("openers", "cat <<'EOF' " * 3000 + NL + A + BS + NL + "EOF" + NL), ("open quotes", 'cat <<"' * 4000 + NL + A + BS + NL),
                 ("texts", hidden * 600), ("no ends", "cat <<EOF" + NL + ("a " + BS + NL + "EOF" + NL) * 6000 + "EOF" + NL), ("lines", "cat <<'EOF'" + NL + ("a " + BS + NL) * 20000 + "EOF" + NL),
                 ("backslashes", "cat <<'EOF'" + NL + (BS * 3 + "x") * 20000 + BS + NL + "EOF" + NL)):
    importlib.reload(g)     # each gate is its own process: nothing is cached yet
    start = time.process_time()
    found = g.git_commit(c + "git commit -m x")[0]
    t = time.process_time() - start
    check(t < 4 and found == (label != "open quotes"), "%s, %d bytes" % (label, len(c)), "%.1fs cpu, %s" % (t, found))

print()
print("════ gate-heredoc-end-1604: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
