#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1479 -- zsh's redirection operators that write as `>` does (`>!`, `>>|`,
# `&>!`, `>&|`, `>>&` ...) hid the git or gh command after them, and so did an `&` split from its `>`
# by a line continuation, which zsh reads as two operators. The contract:
#   - the command is read once more with zsh's operators, and that only adds (A, C);
#   - bash's reading stays: `git >! commit` writes to a file named `!` and commits (B);
#   - accepted misses, as on main (#1541): zsh's one-digit descriptors (B);
#   - the gates block what they let through (D), well inside the hook timeout (E);
#   - a command in a redirection target, in the text of an unquoted here-document for a shell,
#     moves out of the target as it does outside one, so the command is seen (F).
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
import no_verify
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
ZSH = (">!", ">>!", ">>|", "&>|", "&>!", ">&|", ">&!", ">>&", "&>>|", "&>>!", ">>&|", ">>&!", "2>!", "2>>|")

print("=== A. every zsh operator, in front of the command word and of the subcommand ===")
for read, form, want in (
        (commit, "git %s commit -m x", YES), (commit, "env git %s commit -m x", YES),
        (commit, "%s git commit -m x", YES), (commit, "git -C /r %s commit", (True, "/r", False, "")),
        (commit, "bash -c 'git %s commit'", YES),
        (merge, "gh %s pr merge 3", (True, "", "3", "")), (merge, "gh pr %s merge 3", (True, "", "3", "")),
        (create, "gh %s pr create --fill", (True, "", "", "")),
        (lambda c: ref(c)[:3], "git %s merge t", ("merge", "", ["t"]))):
    for sep in (" f", "f"):
        bad = [(form % (o + sep), read(form % (o + sep))) for o in ZSH if read(form % (o + sep)) != want]
        check(not bad, "%d operators  %r  target %r" % (len(ZSH), form, sep), bad)
bad = [o for o in ZSH if g.gh_pr_count("gh %s f pr merge 3" % o, "merge") != 1]
check(not bad, "one merge counts once", bad)
for c in ("git >! f commit -" + "n -m x", "env git &>| f commit -" + "n"):
    check(no_verify.skipped_hooks(c) is not None, "the hook-skip reader sees  %s" % c)

print("=== B. bash's reading stays, and other commands read as before ===")
for read, c, want in (
        (commit, "git >! commit", YES), (commit, "git >!f commit", YES), (commit, "git commit >! f", YES),
        (commit, "git status >! f", NO), (commit, "git >! f status", NO), (commit, "git >| f commit", YES),
        (create, "gh >| f pr create", (True, "", "", "")), (commit, "echo '>! f' git commit", NO),
        # spelled in `$'…'`, and beside a quote that the readers need hidden (_masked)
        (commit, "zsh -c $'git \\x3e! /dev/null commit'", YES), (commit, "zsh -c $'git \\x3e\\x21 f commit'", YES),
        (commit, "cat <<E\nit's\nE\ngit >! /dev/null commit", YES), (commit, "cat <<E\nit's\nE\ngit >! commit", YES),
        (commit, "zsh -c 'git >''! /dev/null commit'", YES),
        # one in each shell counts twice
        (lambda c: g.gh_pr_count(c, "merge"), 'gh >! /dev/null pr merge 1; bash -c "gh 12>/dev/null pr merge 1"', 2),
        (lambda c: g.gh_pr_count(c, "merge"), "gh 12>/dev/null pr merge 1; zsh -c 'gh >! /dev/null pr merge 1 --admin'", 2),
        # ACCEPTED MISSES (#1541), as on main: zsh keeps the digits as an argument
        (commit, "git -C 12>>| /dev/null commit", NO), (commit, "git -C 2\\\n>>|/dev/null commit", NO),
        (lambda c: commit(c)[0], "x=\"$(echo \"it's\")\"; git &>| f commit", True)):
    check(read(c) == want, "%r" % c, read(c))

print("=== C. an & and a > split by a line continuation are two operators in zsh ===")
check(commit("cd /r&\\\n>g&& env 2>&1 git commit") == (True, "", False, "/r"),
      "the cd may not have run first: /r is untrusted", commit("cd /r&\\\n>g&& env 2>&1 git commit"))
check(commit("cd /r &>g && git commit") == (True, "", False, "/r"), "as with the space", commit("cd /r &>g && git commit"))

print("=== D. the gates block; on main they let the call through ===")
with open(REPO + "/n.py", "w") as f:
    f.write("x = 1\n")
subprocess.run(["git", "-C", REPO, "add", "n.py"], check=True)
for gate, hidden in (
        ("pre-commit-gate.sh", ("git >! f commit -m x", "env git &>| f commit -m x", "git >>& f commit -m x")),
        ("pre-pr-gate.sh", ("gh >! f pr create --fill", "gh pr &>| f create --fill")),
        ("pre-merge-gate.sh", ("gh >! f pr merge 3", "gh pr >&| f merge 3")),
        ("ref-ff-gate.sh", ("git >! f merge --ff-only feature", "git &>| f merge --ff-only feature"))):
    check(hook(gate, "git status >! f | cat") == "allow", "%s allows  git status >! f | cat" % gate)
    for c in hidden:
        got = hook(gate, c)
        check(got == "block", "%s blocks  %s" % (gate, c), got)

print("=== E. long commands stay far inside the 10 s hook timeout ===")
for pre, unit, post in (("git ", ">! f ", " commit"), ("git ", "&>| f ", " commit"), ("git ", "&\\\n>f ", " commit"),
                        ("gh pr ", ">>! f ", " merge 3")):
    c, t = pre + unit * (20000 // len(unit)) + post, 0
    for readers in ((commit,), (ref,), (merge, lambda c: g.gh_pr_count(c, "merge"),
                                        lambda c: g.gh_pr_repo_override(c, "merge"))):
        importlib.reload(g)     # each gate is its own process: nothing is cached yet
        start = time.process_time()
        for read in readers:
            read(c)
        t = max(t, time.process_time() - start)
    check(t < 5, "%r x %d" % (unit, 20000 // len(unit)), "%.1fs" % t)

print("=== F. a command in a redirection target, in an unquoted here-document for a shell (#1479 item 2) ===")
for c, want in (("bash <<E\nenv git >$(echo f) commit -m x\nE", YES), ("sh <<E\ngit >$(echo f) commit\nE", YES),
                ("bash <<E\ngit >\"$(echo f)\" commit\nE", YES), ("bash <<E\ngit 2>`echo f` commit\nE", YES),
                ("bash <<'E'\ngit >$(echo f) commit\nE", YES), ("bash <<E\ngit status >$(echo f)\nE", NO)):
    check(commit(c) == want, "%r" % c, commit(c))
for c in ("bash <<E\nenv git >$(echo f) merge t\nE", "bash <<E\ngit >$(echo f) merge t\nE"):
    check(ref(c)[:3] == ("merge", "", ["t"]), "%r" % c, ref(c))
c = "bash <<E\nenv gh >$(echo f) pr merge 3\nE"
check(merge(c) == (True, "", "3", ""), "%r" % c, merge(c))
# With text before the here-document, the target moved out is its own, not a piece from the start.
for c, want in (("echo 'aaaaaaaaaaaa'; bash <<E\necho hi >$(git 2>f commit)\nE", YES),
                ("echo 'aaaaaaaaaaaa'; bash <<E\ngit >$(echo f) commit\nE", YES),
                ('echo "run\ngit commit now"\ncat <<E\nlog x >$(date)\nE', NO),
                ("x=1; bash <<A\necho >$(echo a)\nA\nbash <<B\ngit >$(echo f) commit\nB", YES)):
    check(commit(c) == want, "%r" % c, commit(c))
c, t = "echo '" + "a" * 10000 + "'\nbash <<E\n" + ">$(a) " * 1700 + "git status\nE", time.process_time()
got = commit(c)
check(got == NO and time.process_time() - t < 5, "1700 targets after a 10 kB prefix", (got, time.process_time() - t))
# ACCEPTED OVER-BLOCK, as the comment reader already has it: the text of an unquoted
# here-document for `cat` is read as commands too, and `$(…)` there runs in any case.
c = "cat <<E\ngit >$(echo f) commit\nE"
check(commit(c) == YES, "over-block  %r" % c, commit(c))
# Data stays data: a quoted delimiter for `cat` runs nothing.
c = "cat <<'E'\ngit >$(echo f) commit\nE"
check(commit(c) == NO, "%r" % c, commit(c))
for gate, c in (("pre-commit-gate.sh", "bash <<E\nenv git >$(echo f) commit -m x\nE"),
                ("pre-merge-gate.sh", "bash <<E\ngh >$(echo f) pr merge 3\nE"),
                ("ref-ff-gate.sh", "bash <<E\ngit >$(echo f) merge --ff-only feature\nE")):
    got = hook(gate, c)
    check(got == "block", "%s blocks  %r" % (gate, c), got)

print()
print("════ gate-zsh-redirections-1479: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
