#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1362 -- a redirection hid the git or gh command after it, or the
# subcommand, from every gate: `env 2>&1 git commit`, `git 2>/dev/null commit`. The contract:
#   - the command is read once more, without its redirections, and that only adds (A, B, E);
#   - ordinary commands with a redirection read as before (C);
#   - the gates block what they let through (D), well inside the hook timeout (F).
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
import importlib, json, os, random, subprocess, sys, time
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


def commit(c):
    return g.git_commit(c, with_untrusted_cd=True)


def merge(c):
    return g.gh_pr(c, "merge", with_untrusted_cd=True)


def merges(c):
    return g.gh_pr_count(c, "merge")


def ref(c):
    return g.git_ref_op(c, True)


def create(c):
    return g.gh_pr(c, "create", with_untrusted_cd=True)


YES, NO = (True, "", False, ""), (False, "", False, "")
REDIRS = ("2>&1", ">&2", ">& f", "2>&-", "<&0", ">|f", ">f", "> f", "2>f", "2> f", ">>f", "<f", "< f",
          "<<<x", "<<< 'a b'", "&>f", "&> f", "&>>f", "{fd}>f", "<>f", ">f 2>&1", ">f>g", "2>&1>g",
          ">'a b'", '>"$L/f"', ">$L", ">${L:-f}", ">$(echo f)", '>$(echo "f")', ">`echo f`", "> >(cat)",
          ">f\\ g", ">$'a\\tb'", ">f#1", "2>\\\n&1", "1\\\n2\\\n>f", "&\\\n>f")

print("=== A. every redirection, in front of the command word and of the subcommand ===")
for read, form, want in (
        (commit, "%s git commit -m x", YES), (commit, "git %s commit -m x", YES),
        (commit, "git -C /r %s commit", (True, "/r", False, "")), (commit, "env %s git commit", YES),
        (commit, "env -u FOO %s git commit", YES),
        # Torn like `x=$(env %s git commit -m x)`: before #1419 the last word read `commit)`.
        (commit, "x=$(env %s git commit)", (True, "", False, g._TORN_SCOPE)),
        (commit, "if git %s commit; then :; fi", YES), (commit, "bash <<E\nenv %s git commit\nE", YES),
        (merge, "%s gh pr merge 3", (True, "", "3", "")), (merge, "gh %s pr merge 3", (True, "", "3", "")),
        (merge, "gh pr %s merge 3", (True, "", "3", "")), (create, "gh pr %s create --fill", (True, "", "", "")),
        (lambda c: ref(c)[0], "%s git merge t", "merge"), (lambda c: ref(c)[:3], "git %s merge t", ("merge", "", ["t"]))):
    bad = [(form % r, read(form % r)) for r in REDIRS if read(form % r) != want]
    check(not bad, "%d forms  %r" % (len(REDIRS), form), bad)
bad = [f % r for f in ("%s gh pr merge 3", "gh %s pr merge 3", "gh pr merge 3 %s") for r in REDIRS
       if "`" not in r and merges(f % r) != 1]     # a backtick at the start counts twice, as before: that only blocks
check(not bad, "one merge counts once, whatever is redirected", bad)

print("=== B. no space before it, inside backticks and payloads, beside a comment ===")
for read, c, want in (
        (commit, "git>f commit", YES), (commit, "(2>f git commit -m x)", YES),
        (commit, "`git 2>f commit` `x`", YES), (commit, "bash -c 'git 2>&1 commit'", YES),
        (commit, 'bash -c "env 2>&1 git commit"', YES), (commit, "bash 2>&1 -c 'git commit'", YES),
        (commit, "2>&1 bash <<< 'git commit'", NO),         # accepted miss: the here-string goes too
        (commit, "((git 2>f commit -m x); true)", YES), (commit, "x=$((env 2>&1 git commit -m x); true)", (True, "", False, g._TORN_SCOPE)),
        (commit, "if (( 2 > 1 )); then git 2>f commit; fi", YES), (commit, "(( x = 1 << 2 > 3 )) && git 2>f commit", YES),
        (commit, "git >f commit; (case x in x) :;; esac)", YES),
        (commit, "git >f commit; cat <<E\n$(case x in x) :;; esac)\nE", YES),
        (commit, "(case x in x) :;; esac); git >f commit", NO),     # accepted miss, as with a comment (#1133)
        (commit, "git 2>&1 commit # it's", YES), (commit, "# it's\ngit 2>&1 commit", YES),
        # What a redirection holds is still read beside a comment, so the two readings are not one.
        (commit, "# it's\nls >$(git commit)", YES),
        # Refused, as the two readings differ: without the second one, a gate checks the wrong PR or repository.
        (merge, "gh pr merge 2>&1 3", (True, "", "3", g._TORN_SCOPE)),
        (commit, "git commit; git -C /b 2>&1 commit", (True, "", False, g._TORN_SCOPE)),
        (ref, "git merge 2>&1 t", ("merge", "", [g.REF_OP_UNRESOLVABLE], "", 1, True, [])),
        (commit, "git 2>$(echo f | cat) commit", YES), (commit, "git 2>${L:-\"$H/f\"} commit", YES),
        (commit, "git 2>${L:-${H}/f} commit", YES), (commit, 'git > "$(echo "$(echo f)")" commit', YES),
        (commit, "git > >(tee $(echo f) >&2) commit", YES), (commit, 'git >"">(cat) commit', YES),
        (commit, "bash -O extglob -c 'git 2>/dev/@(null|f) commit'", YES),
        (commit, "bash -c $'git 2\\x3e/dev/null commit'", YES),
        (commit, "bash -c $'git 2\\76f commit'", YES),
        (commit, "git >f>\\\n(cat) commit", YES), (commit, "echo >$\\\n(git 2>f commit)", YES),
        # A command in a target is read without its own redirections too, and once.
        (commit, "echo >$(git 2>f commit)", YES), (commit, "echo > >(git 2>f commit) x", YES),
        (commit, "echo >`git 2>f commit`", YES), (commit, "echo >$(echo >$(git 2>f commit))", YES),
        # Such a command counts every `cd`, as it does without `2>f`: it is read at the end of the text.
        (commit, "echo >$(git 2>f commit; echo log); cd /other && echo done", (True, "", False, "/other")),
        (commit, "cd /r && echo >$(git 2>f commit)", (True, "", False, "/r")),
        (commit, "cd /r; echo >$(git 2>f commit); cd /s", commit("cd /r; echo >$(git commit); cd /s")),
        (merges, "echo 2>&1 >$(gh 2>f pr merge 3)", 1), (commit, "cat <<'E'\n>$(git 2>f commit)\nE", NO),
        (merge, "gh 2>f pr merge 42&>f", (True, "", "42", "")),       # the 42 is no descriptor
        (merge, "gh 2>f pr merge 42\\\n>f", (True, "", "", ""))):     # and here it is
    check(read(c) == want, repr(c), read(c))

print("=== C. what is ordinary, or no redirection, reads as before ===")
BODY = "$(cat <<'EOF'\nfix: a <b> it's 2>&1 > c\n\n> quoted\nCo-Authored-By: A B <a@b.c>\nEOF\n)"
for read, c, want in (
        (commit, 'git add -A 2>/dev/null && git commit -m "%s" 2>&1 | tail -3' % BODY, YES),
        (commit, "git commit -F - <<'EOF' 2>&1\na <b>\nEOF", YES), (commit, "git log 2>&1 | grep commit", NO),
        (create, 'gh pr create --title "a <b>" --body "%s" 2>&1 | tail' % BODY, (True, "", "", "")),
        (merge, "cd /r && gh pr merge 3 --squash --match-head-commit abc 2>&1", (True, "/r", "3", "")),
        (merge, "gh pr view 3 2>/dev/null; gh pr merge 3 >log", (True, "", "3", "")),
        (commit, "cd /r 2>&1 && git commit", (True, "", False, "/r")),
        (commit, "cd /r && git commit 2>&1", (True, "/r", False, "")),
        (commit, "cd /r &&>log git commit", (True, "/r", False, "")), (commit, "true |&>f git commit", YES),
        (commit, "cd /r &\\\n\\\n&>log git commit", (True, "/r", False, "")),
        (commit, "cd /r &\\\n\\\n\\\n&>log git commit", (True, "/r", False, "")),
        (commit, "git -C /r\\&&>log commit", (True, "/r&", False, "")), (commit, "git -C /r'|'&>log commit", (True, "/r|", False, "")),
        (commit, "git -C /r\\&\\\n\\\n&>log commit", (True, "/r&", False, "")),
        (commit, "cd /r&2>g&2>&1 git commit", (True, "", False, "/r")), (commit, "cd /r &2>g& env 2>&1 git commit", (True, "", False, "/r")),
        (commit, "cd /r&2>$(echo g)& env 2>&1 git commit", (True, "", False, "/r")), (commit, "cd /r&2>`echo g`&2>&1 git commit", (True, "", False, "/r")),
        (commit, "cd /r &&&>log 2>&1 git commit", (True, "/r", False, "")), (commit, "cd /r &\\\n&\\\n&>log 2>&1 git commit", (True, "/r", False, "")),
        (commit, "cd /r &\\\n&>log git commit", (True, "/r", False, "")),
        (ref, "git merge --ff-only origin/main 2>&1 | tail",
         ("merge", "", ["origin/main", "-ff-mode=--ff-only"], "", 1, True, [])),
        (ref, "(cd /r && git pull --ff-only 2>&1)", ("pull", "/r", ["-ff-mode=--ff-only"], "", 1, True, [])),
        (ref, "( cd /r && git pull --ff-only >/dev/null 2>&1 )", ("pull", "/r", ["-ff-mode=--ff-only"], "", 1, True, [])),
        (commit, "echo 2>&1 git commit", NO), (commit, "echo > git commit", NO), (commit, "> git commit", NO),
        (commit, "echo 'x 2>&1' git commit", NO), (commit, "echo \\> git commit", NO),
        (commit, "(( 2 > 1 )) && echo git commit", NO), (commit, "[[ a < b ]] || echo git commit", NO),
        (commit, "cat > f <<'E'\ngit 2>&1 commit\nE", NO), (commit, "cat <<'E'\n> it's\ngit commit\nE", NO),
        (ref, "git push <<'E'\nx <y> it's\nE", ("", "", [], "", 0, False, ["push"])), (commit, "true & git commit", YES),
        (commit, 'git -C ">x" commit', (True, ">x", False, ""))):
    check(read(c) == want, repr(c), read(c))

print("=== D. the gates block; on main they let the call through ===")
with open(REPO + "/n.py", "w") as f:
    f.write("x = 1\n")
subprocess.run(["git", "-C", REPO, "add", "n.py"], check=True)
for gate, plain, hidden in (
        ("pre-commit-gate.sh", "git commit -m x",
         ("env 2>&1 git commit", "env -u FOO 2>&1 git commit", "git 2>/dev/null commit -m x", "git &>f commit -m x")),
        ("pre-pr-gate.sh", "gh pr create --fill", ("2>&1 gh pr create --fill", "gh pr >f create --fill")),
        ("pre-merge-gate.sh", "gh pr merge 3", ("2>&1 gh pr merge 3", "gh pr 2>/dev/null merge 3")),
        ("ref-ff-gate.sh", "git merge --ff-only feature", ("2>&1 git merge --ff-only feature", "git 2>f merge --ff-only feature"))):
    check(hook(gate, "git status 2>&1 | cat") == "allow", "%s allows  git status 2>&1 | cat" % gate)
    for c in (plain,) + hidden:
        got = hook(gate, c)
        check(got == "block", "%s blocks  %s" % (gate, c), got)
# The hook that runs after a commit reads it the same way, so a used review is spent.
MARK = REPO + "/.claude/litmus-passed.local"
for c, spent in (("git commit -m x", True), ("git 2>&1 commit -m x", True), ("git status 2>&1", False)):
    open(MARK, "w").close()
    got = hook("post-commit-consume-marker.sh", c, tool_output={"output": "[main abc1234] x"})
    check(got == "allow" and os.path.exists(MARK) != spent, "%s the review  %s" % ("spends" if spent else "keeps", c), got)

print("=== E. redirections anywhere hide nothing and name no other repository or PR ===")
rand, bad = random.Random(1362), []
for _ in range(600):
    read, words = rand.choice((
        (commit, "git commit -m x"), (commit, "git -C /r commit --amend"), (commit, "env -u X git commit"),
        (commit, "true && git commit -m x"), (commit, "if git commit -m x ; then :; fi"), (commit, "timeout 5 git commit -m x"),
        (merge, "gh pr merge 3 --squash"), (merge, "gh -R o/r pr merge 3"), (create, "gh pr create --fill"),
        (lambda c: (True, g.gh_pr_repo_override(c, "merge"), "", merge(c)[3]), "gh pr merge 3 --repo=o/r")))
    words, plain = words.split(), read(words)
    for _ in range(rand.choice((1, 1, 2, 3))):
        words.insert(rand.randint(0, len(words)), rand.choice(REDIRS))
    got = read(" ".join(words))
    if got != plain and not (got[0] and got[3] == g._TORN_SCOPE):       # refused, where two readings differ
        bad.append(" ".join(words))
check(not bad, "600 random placements", bad[:5])

print("=== F. long commands stay far inside the 10 s hook timeout ===")
for pre, unit, post in (("git ", "2>&1 ", " commit"), ("git ", ">& ", " commit"), ("git ", "&>f ", " commit"), ("git ", "a>", ""),
                        ("git commit ", ">$(x ", ""), ("git commit ", ">(a ", ""), ("git commit ", ">`x ", ""),
                        ("git commit ", ">\"", ""), ("git commit ", ">a", "("), ("git commit ", ">$(\"", ""), ("git commit ", "`>f`", ""),
                        ("git commit ", "1", ">f"), ("git commit ", "{a", "}>f"), ("sudo ", "-u 2>&1 ", " git commit"),
                        ("", "cat <<E >f\nit's\nE\n", "git commit"), ("", "gh pr merge 3 2>&1\n", "")):
    c, t = pre + unit * (20000 // len(unit)) + post, 0      # the slowest gate's readers; CPU time, as the machine may be busy
    for readers in ((commit,), (ref,), (merge, merges, lambda c: g.gh_pr_repo_override(c, "merge"),
                                        lambda c: g.gh_pr_auto_merge(c, "merge"))):
        importlib.reload(g)     # each gate is its own process: nothing is cached yet
        start = time.process_time()
        for read in readers:
            read(c)
        t = max(t, time.process_time() - start)
    check(t < 5, "%r x %d" % (unit, 20000 // len(unit)), "%.1fs" % t)

print()
print("════ gate-redirect-words-1362: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
