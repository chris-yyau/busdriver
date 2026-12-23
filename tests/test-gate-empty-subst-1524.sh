#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1524 -- an unquoted substitution may expand to nothing, and bash then
# runs the command around it: `$( a ) git commit`, `git \`# n\` commit`, `git $(true)commit` and
# `gh $(true) pr merge 1` commit or merge. The readers split such a body apart where it holds a
# blank or an operator, so _past_comments reads the command once more without those words
# (_unsubstituted); what only that reading finds has a scope no gate resolves. And a backtick
# body is read with the backslashes bash drops in it, for nested escaped backticks.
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
import json, subprocess, sys
ROOT, LIB, REPO = sys.argv[1:4]
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0
TORN = g._TORN_SCOPE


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


print("=== A. a word that may expand to nothing, before the command or its subcommand ===")
# Each of these runs git commit in bash (checked with a stub git).
for c in ("$( a ) git commit", "$( true > f ) git commit", "$( a; b ) git commit", "$( a | b ) git commit",
          "$( a\nb ) git commit", "git `# n` commit", "git $(true) commit", "git `` commit", "git $( true ) commit -m x",
          "x=1; $( a ) git commit", "if true; then $( a ) git commit; fi", "bash -c 'git $(true) commit'",
          "git $(echo -C /x) commit", "bash -c '$( true ) git commit'", 'bash -c "$( a ) git commit"',
          "X=1 $( a ) git commit", "env -i $( a ) git commit", "/usr/bin/git -C /r $( a ) commit",
          "env -u HOME $( true ) git commit", "bash -c '  $( true ) git commit'", "X=/tmp $( true ) git commit",
          ">out $( true ) git commit", "# it's\n$( true ) git commit", "bash -c $'$( a ) git commit'",
          "! $( a ) git commit", "{ $( a ) git commit; }",
          "<<< input $( true ) git commit", "git $( true )\\\ncommit", "git $(true)commit", "gi$(true)t commit",
          "env -u /x/y $( true ) git commit"):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got[0] and got[3] == TORN, "a commit in no directory a gate resolves: %r" % c, got)
for c in ("gh $(true) pr merge 3", "gh pr $(true) merge 3", "$( a ) gh pr merge 3", "gh pr `# n` merge 3"):
    got = g.gh_pr(c, "merge", with_untrusted_cd=True)
    check(got[0] and got[3] == TORN, "a merge in no directory a gate resolves: %r" % c, got)
    check(g.gh_pr_count(c, "merge") == 1, "counted once: %r" % c, g.gh_pr_count(c, "merge"))
check(g.gh_pr_count("gh pr merge 1; gh $(true) pr merge 2", "merge") == 2, "both merges counted")
check(g.gh_pr_count("echo $(gh pr merge 1); gh $(true) pr merge 2", "merge") == 2, "and one in the word")
check(g.gh_pr_count('echo `gh pr merge 1 --body "\\$msg"`', "merge") == 1, "a backtick body counted once")
check(g.gh_pr("gh $(true) pr create --fill", "create")[0], "a create too")
for c in ("git $(true) merge topic", "$( a ) git pull", "git -C /r $(true) merge x"):
    got = g.git_ref_op(c, with_untrusted_cd=True)
    check(got[0] and got[2] == [g.REF_OP_UNRESOLVABLE], "a merge with no operand a gate trusts: %r" % c, got)
# The same word without a blank in it was found before as well; it still is, scope and all.
for a, b in (("$(a) git commit", "$( a ) git commit"), ("`a` git commit", "` a ` git commit")):
    check(g.git_commit(a)[0] and g.git_commit(b)[0], "as without a blank: %r and %r" % (a, b))
# ACCEPTED, as on main: the first reading finds these already, with the session's repository.
for c in ("$(true) git commit", "$(echo env GIT_DIR=/x) git commit", "timeout 5 $( true ) git commit"):
    check(g.git_commit(c, with_untrusted_cd=True) == (True, "", False, ""), "read as before: %r" % c)

# ACCEPTED OVER-BLOCK: what a substitution prints is not known (_unsubstituted).
check(g.git_commit("git $(echo log) commit", with_untrusted_cd=True)[3] == TORN, "read as a commit too")

# Read again only where such a word may be a command word or a subcommand: not after an argument.
for c, want in (("echo it $(date)", False), ('echo "$(date)"', True), ("git log $(x)", True), ("then $(x)", True),
                ("X=1 printf %s $(date)", False), ("X=/tmp $(x)", True), ("env -u HOME $(x)", True),
                ("X='foo bar' $(x)", True), ('X="a b" Y=1 $(x)', True), ("X=${HOME}/tmp $(x)", True),
                ("printf %s $(date) $(date)", False), ("env '-u' HOME $(x)", True), (">out $(x)", True),
                ("2>/dev/null $(x)", True), ("2>&1 $(x)", True), ("&>f $(x)", True), ("# it's\n$(x)", True),
                ("echo x >out $(x)", False), ("echo # $(x)", False), ("! $(x)", True), ("{ $(x)", True),
                ("bash -c $'$(x) git commit'", True), ("bash -c $'\\x24(x) git commit'", True),
                ("echo 'unclosed $(x)", True), ("echo \\>&$(x)", True), ("timeout 5 $(x)", True), ("{fd}>f $(x)", True),
                ("nice -n 5 flock /tmp/l $(x)", True), ("<<< input $(x)", True), ("X=1 printf %s $(x)", False), ("env printf %s $(x)", False),
                ("git $( true )\\\ncommit", True), ("cat <<E\nx\nE\n$(x) git commit", True)):
    check(g._subst_word_hides(c) == want, "%s reading: %r" % ("one more" if want else "no extra", c))

import time
t = time.process_time()
g._subst_word_hides("printf %s" + " $(date)" * 20000)
check(time.process_time() - t < 2, "one pass, however many words")
t = time.process_time()
g._unsubstituted("git " + "$(true)" * 20000 + "commit")
check(time.process_time() - t < 2, "one pass, however many substitutions in a word")
# An empty substitution before, at the start or at the end of any word leaves the command.
for base, found in (("git commit -m x", lambda c: g.git_commit(c)[0]),
                    ("gh pr merge 1", lambda c: g.gh_pr(c, "merge")[0])):
    words = base.split()
    for k in range(len(words)):
        for at in ("$(true) " + words[k], "$(true)" + words[k], words[k] + "$(true)", "`true` " + words[k]):
            c = " ".join(words[:k] + [at] + words[k + 1:])
            check(found(c), "found with an empty substitution: %r" % c)
# And one in a command that commits nothing leaves it so; an assignment keeps its value.
for base in ("git log", "echo git commit", "X=1 git log", "git log >f", 'echo "git commit"', "git -C /r status"):
    words = base.split()
    # Glued to echo's own word it makes a command word main reads as unknown, and blocks.
    for k in range(base.startswith("echo"), len(words)):
        for at in ("$(true) " + words[k], "$(true)" + words[k], words[k] + "$(true)"):
            c = " ".join(words[:k] + [at] + words[k + 1:])
            check(not g.git_commit(c)[0], "no commit with an empty substitution: %r" % c)
# An ANSI-C quoted word is read decoded, as bash runs it.
for c, found in (("$'git' $( true ) commit", lambda c: g.git_commit(c)[0]),
                 ("$'\\x67it' $(true) commit", lambda c: g.git_commit(c)[0]),
                 ("$'env' $(true) git commit", lambda c: g.git_commit(c)[0]),
                 ("$'gh' pr $(true) merge 1", lambda c: g.gh_pr(c, "merge")[0])):
    check(found(c), "found past an ANSI-C quoted word: %r" % c)
for c in ('echo "$\'git\'" $(true)', "echo \\$'git' $(true)"):    # no ANSI-C span: not git
    check(not g._subst_word_hides(c), "not read again: %r" % c)
# Read as on main, which already takes the text before `=` for a name: bash runs a command `X=1`,
# and `!` as the negation, where bash runs a command `!`.
for c in ("X$(true)=1 git commit", "$(true)X=1 git commit", "!$(true) git commit"):
    check(g.git_commit(c)[0], "accepted over-block, as on main: %r" % c)

print("=== B. nested escaped backticks ===")
check(g.git_commit("echo `echo \\`git commit\\``")[0], "the inner backticks run")
check(g.gh_pr("echo `echo \\`gh pr merge 1\\``", "merge")[0], "and a merge in them")
check(not g.git_commit("echo `echo \\\\\\`git commit\\\\\\``")[0], "an escaped one in them stays text")

print("=== C. what runs no command, or keeps its scope ===")
for c in ("echo $(date) git commit", "git log $(git rev-parse HEAD)",
          "echo '$(a) git commit'", 'echo "$( a ) git commit"', "printf %s `a` git commit"):
    check(not g.git_commit(c)[0], "no commit: %r" % c)
for c, want in (("git commit -m $(cat msg)", (True, "", False, "")),
                ("git -C /r commit -m $(cat msg)", (True, "/r", False, "")),
                ('git -C /r commit -m "$(cat <<EOF\nit\'s\nEOF\n)"', (True, "/r", False, "")),
                ("cd /r && git commit -m `cat msg`", (True, "/r", False, ""))):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got == want, "a substitution after the subcommand keeps the scope: %r" % c, got)
# A word moved to the end keeps the scope of what it runs: every cd counts in a substitution.
for c, want in (("git log $(git commit -m x); cd /r", (True, "", False, "/r")),
                ("cd /r && git log $(git commit -m x)", (True, "", False, "/r")),
                ("git log $(git -C /a commit -m x); cd /r", (True, "", False, "-ambiguous-cd-operands"))):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got == want, "as before, in a substitution: %r" % c, got)
check(g.gh_pr("cd /r; git log $(gh pr merge 1)", "merge", with_untrusted_cd=True) == (True, "", "1", "/r"),
      "and a merge in one")
c = "git merge topic; git log $(date)"      # read again: a word after git
check(g._subst_word_hides(c), "read again: %r" % c)
got = g.git_ref_op(c, with_untrusted_cd=True)
check(got == ("merge", "", ["topic"], "", 1, True, []), "a merge beside one reads as on main", got)
c = 'git update-ref -d "r"\nGIT_COMMON_DIR=$(git -C "$W" rev-parse --path-format=absolute --git-common-dir)'
got = g.git_ref_op(c, with_untrusted_cd=True)    # an assignment keeps its value: emptied, it reads as a git override
check(got[0] == "" and got[4] == 0, "no merge in an assignment's substitution: %r" % c, got)

print("=== D. the real gates ===")
PR, COMMIT, MERGE = "pre-pr-gate.sh", "pre-commit-gate.sh", "pre-merge-gate.sh"
for script, c, want in (
        (COMMIT, "$( a ) git commit -m x", "block"),
        (COMMIT, "git `# n` commit -m x", "block"),
        (COMMIT, "echo `echo \\`git commit -m x\\``", "block"),
        (MERGE, "gh $(true) pr merge 3 --squash", "block"),
        (PR, "gh pr $(true) create --fill", "block"),
        (COMMIT, "echo $(date) git commit", "allow"),
        (COMMIT, "git log $(git rev-parse HEAD)", "allow")):
    got = hook(script, c)
    check(got == want, "%s %s: %r" % (want, script, c), got)

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
