#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1428 and #1252 -- a quote in a shell comment (`# it's`) was taken for
# the start of a string, so it hid the next line's git or gh command, or a respelled one on
# its own line, from every gate. The contract:
#   - the command is read again without its comments, and that reading only adds (A, C);
#   - _comments finds what bash takes for a comment, and nothing else (B);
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


def commit(c):
    return g.git_commit(c, with_untrusted_cd=True)


def merge(c):
    return g.gh_pr(c, "merge", with_untrusted_cd=True)


def merges(c):
    return g.gh_pr_count(c, "merge")


def ref(c):
    return g.git_ref_op(c, True)


YES, NO = (True, "", False, ""), (False, "", False, "")
print("=== A. a quote or a last backslash in a comment hides nothing ===")
for read, c, want in (
        (commit, "# it's ready\ngit commit -m x", YES),
        (commit, '# 5" wide\ngit commit -m x', YES),
        (commit, "git status # it's\ngit commit -m x", YES),
        (commit, 'g""it commit -m x # it\'s', YES),
        (commit, "cd /r && git commit --amend # it's", (True, "/r", True, "")),
        (commit, "echo $(date) # it's\ncd /r && git commit", (True, "/r", False, "")),
        (commit, "`true # it's` git commit", YES),
        (commit, "# note \\\ngit commit", YES),
        (commit, "cat <<E\nit's\nE\n# it's\ngit commit", YES),
        (commit, "bash <<E\n# it's\ngit commit\nE", YES),
        (commit, "bash <<'E'\nbash -c '# note \\\ngit commit'\nE", YES),
        (commit, "bash <<'E'\n# note \\\ngit commit\nE", YES),
        (commit, "bash <<E\n# note \\\\\ngit commit\nE", YES),
        (commit, "a=(# it's\nb)\ngit commit", YES),
        (lambda c: commit(c)[0], "bash -c $'# note \\\\\ngit commit'", True),
        (commit, "eval $'# note \\\ngit commit'", YES),
        (commit, "bash -c $'echo \\x5c${x # 5\" wide\\ngit commit'", YES),
        (commit, 'bash -c ": \\`#\'\ntrue\\`\ngit commit #\'"', YES),
        (commit, "bash <<E\na \\$(# it's\ngit commit\n)\nE", YES),
        (commit, "bash -c 'echo \\${x # 5\" wide\ngit commit'", YES),
        (commit, "bash -c 'echo \\`x $\\\n{y} # 5\" wide\ngit commit'", YES),
        (commit, "bash -c 'echo \\${x # 5\" wide\ngit commit\necho }'", YES),
        (commit, "bash -c 'bash -c \"echo \\$(true) # 5\\\\\" wide\ngit commit\"'", YES),
        (commit, "cat <<E\n# it's $(git commit) it's\nE", YES),
        (commit, "cat <<E\n# it's $\\\n(git commit)\nE", YES),
        (commit, "cat <<E\na=(\n# it's $(git commit)\n)\nE", YES),
        (commit, "bash <<'O'\ncat <<'#E'\n# it's\n#E\n# it's\ngit commit\nO", YES),
        (commit, "cat <<E\n# it's `git commit` it's\n$(true # $(x)\ngit commit)\nE", YES),
        (lambda c: commit(c)[3], "# it's\ngit -C '/a\\$b' commit", g._TORN_SCOPE),
        (commit, "bash <<E\necho \\\\\\${x # it's\ngit commit\nE", YES),
        (commit, 'bash -c "echo \\\\\\${x # 5\\" wide\ngit commit"', YES),
        (commit, "v=\"${v%'\"'}\"; v=\"${v#'\"'}\"\n# it's\ngit commit", YES),       # '…' quotes here
        (commit, "echo \"${x:-it's}\" # it's\ngit commit", YES),                    # but not here
        (commit, "bash -c \"echo \\$'it\\\\'s' # 5\\\" wide\ngit commit\"", YES),
        (commit, "echo $\\\n'it\\'s' # it's\ngit commit", YES),
        (commit, "cat <\\\n<E # it's\n\"\nE\n# it's\ngit commit", YES),
        (commit, 'echo "$(\n# )\ngit commit\n)"', YES),      # a `)` in one hides as much
        (commit, "echo $(# a\n: # (\ngit commit\n)", YES),
        (commit, "# it's\ngit -C '/a\\\nb' commit", (True, "/a" + g._KEPT + "b", False, g._TORN_SCOPE)),
        (lambda c: g.git_commit(c), "git -C '/a\\$b' commit # x", g.git_commit("git -C '/a\\$b' commit")),
        (lambda c: g.git_commit(c), "# it's\ngit -C '/a\\$b' commit", (True, "/a\\$b", False)),
        (commit, "'a\\' # it's\ngit commit -m b$", YES),
        # In a program handed to another shell.
        (commit, "bash -c \"# it's ready\ngit commit\"", YES),
        (commit, "bash -c 'echo \"$(eval \"# 5\\\" wide\ngit commit\")\"'", YES),
        (commit, "bash -c '# note \\\ngit commit'", YES),
        (commit, "bash -c $'# it\\x27s\\ngit commit'", YES),
        (commit, "bash -c '# 5\" wide \\\ngit commit'", YES),
        (commit, "bash -c '# it'\\''s \\\ngit commit'", YES),
        (commit, "bash -c $'\\x23 it\\x27s\\ngit commit'", YES),
        (commit, "bash -c 'echo \\${x '$'\\x23 it\\x27s\\ngit commit'", YES),
        (commit, "bash -c 'bash -c \"# x\ngit commit\" # a \\\\\\\ngit commit'", YES),
        (merges, "bash -c \"# it's\ngh pr merge 3\"", 1),
        (merge, "echo a # don't\ngh pr merge 3", (True, "", "3", "")),
        (merges, "# it's\ngh pr merge 3", 1),
        (merges, "gh pr merge 3 # it's", 1),
        (merges, "gh pr merge 3 # it's\ngh pr merge 4", 2),
        (merges, "`# it's` gh pr merge 3", 1),
        (merges, "` # it's ` gh pr merge 3", 1),
        (lambda c: g.gh_pr_auto_merge(c, "merge"), "# it's\ngh pr merge 3 --auto", True),
        (lambda c: g.gh_pr_repo_override(c, "merge"), "# it's\ngh -R o/r pr merge 3", True),
        (lambda c: ref(c)[:3], "# it's\ngit merge t", ("merge", "", ["t"])),
        (lambda c: ref(c)[4], "git merge HEAD # it's\ngit merge t", 2),
        # The second command runs in another repository, which no gate can check.
        (commit, "git commit -m a # it's\ngit -C /b commit -m b", (True, "", False, g._TORN_SCOPE)),
        (merge, "cd /a && gh pr merge 3 # it's\ncd /b && gh pr merge 3", (True, "/a", "3", g._TORN_SCOPE)),
        (commit, "git commit -m a # it's\ngit commit -m b", YES),
        # The comment's quote joined the word to it: 123 is not the PR, `fea""ture` not the ref.
        # A `cd` only one of them has is no conflict: the gate compares its directory.
        (commit, "# don't\ncd /r\n# it's\ngit commit", (True, "", False, "/r")),
        (merge, "# x; cd /r\ngh pr merge 3 # x", (True, "", "3", "/r")),
        (commit, "# (it's\ncd /r && git commit", (True, "", False, "/r")),
        (commit, "git -C /r commit -m x # no --amend", (True, "/r", True, "")),      # as on main
        (lambda c: g.git_commit(c), "git -C /r commit -m x # no --amend", (True, "/r", True)),
        (commit, "git commit -m x # --amend\ngit -C /b commit", (True, "", True, g._TORN_SCOPE)),
        (merge, "gh pr merge # see 12", (True, "", "", g._TORN_SCOPE)),             # on main: PR 12
        (lambda c: g.gh_pr(c, "create", with_untrusted_cd=True), "gh pr create --fill # see 12", YES[:2] + ("", "")),
        (merge, 'gh pr merge 1""2 # it\'s 123', (True, "", "12", g._TORN_SCOPE)),
        (lambda c: ref(c)[2], 'git merge fea""ture # it\'s', [g.REF_OP_UNRESOLVABLE]),
        (lambda c: ref(c)[2], 'git -C /a""b mg # it\'s', [g.REF_OP_UNRESOLVABLE]),
        (ref, "git -C /a mg # it's", ref("git -C /a mg")),
        (ref, "git merge --ff-only t # it's", ref("git merge --ff-only t"))):
    got = read(c)
    check(got == want, repr(c), got)

print("=== B. what is a comment ===")
for c, want in (
        ("a # b\nc", ["# b"]), ("#a", ["#a"]), ("a;#b", ["#b"]), ("(#a\n) #b", ["#a", "#b"]),
        ("a#b $# ${#x} ${x#y}", []), ("$((16#ff)) # a", ["# a"]), ("x(#i) # a", ["# a"]),
        ("a\\ #b", []), ("a\\\n#b", []), ("a \\\n#b", ["#b"]), ("a" + chr(0xA0) + "#b", []),
        ("'# a' \"# b\" $'\\'# c' # d", ["# d"]), ('"\\"# a" # b', ["# b"]), ("it\\'s # a", ["# a"]),
        ('"$(echo "a # b") # c" # d', ["# d"]), ('"$(a # b\n)" # c', ["# b", "# c"]),
        ("$(a)#b <(a)#b", []), ("(a)#b", ["#b"]), ("$(a # b)\n) # c", ["# b)", "# c"]),
        ("${a:-b # c} # d", ["# d"]), ("\"${a:-${b:-it's}}\" # c", ["# c"]),
        ("`a # b` # c", ["# b", "# c"]), ("` 'a ` # b", ["# b"]), ("`a`#b", []),
        ("case a in (a) b;; esac # c", ["# c"]),
        ("cat <<E # a\n5\"\nE\nb # c", ["# a", "# c"]), ("cat <<E\n# a\nE\n# b", ["# a", "# b"]),
        ("cat <<A <<-B\n'\nA\n\"\n\tB\n# c", ["# c"]), ("cat <<<\"# a\" # b", ["# b"]),
        ("cat <<'#E'\n# a\n#E\n# b", ["# a", "# b"]), ("cat <<E\n<<F\n# a\nF\nE", ["# a"]),
        ("$(( ((1 << 2)) ))\n' # a\n' # b", ["# b"]), ("a[$i << 2]=x\n' # a\n' # b", ["# b"])):
    got = [c[a:b] for a, b, _left in g._comments(c)]
    check(got == want, repr(c), got)

print("=== C. what only looks like a command still reads as before ===")
for read, c, want in (
        (commit, "echo 'a # b' \"# it's\" a#it\\'s; echo git commit", NO),
        (commit, 'echo hi # 5" wide; git commit', NO),
        (commit, "echo a\\ #'b\ngit commit\n'", NO),
        (commit, "echo ${x:-a #'b\ngit commit\n'}", NO),
        (commit, "echo $(true)#'b\ngit commit\n'", NO),
        (commit, "a=(b)#'c\ngit commit\n'", NO),
        (commit, "echo \"$(ca\\\nse a in a) echo \"b # it's\ngit commit\n\";; es\\\nac)\"", NO),
        (commit, "echo \"it's #1\" '\\$(git commit)' '\\`git commit\\`'", NO),
        (commit, "cat <<E\n# it's \\$(git commit)\nE", NO),
        (commit, "cat <<'E'\n# it's $(git commit)\nE", NO),
        (commit, "bash <<'O'\ncat <<'#E'\n# it's\ngit commit\n#E\nO", NO),
        (commit, "a <<<\\\n'b' c#'d\ngit commit\n' # it's", NO),
        (commit, "echo \"$(echo \"a #'b\ngit commit\n'\")\"", NO),
        (commit, 'cat <<E\n5"\nE\necho "text # it\'s\ngit commit\n"', NO),
        (commit, "echo \"$(case a in a) echo \"b # it's\ngit commit\n\";; esac)\"", NO),
        (commit, "cat <<'E'\n# it's\ngit commit\nE", NO),
        (commit, "cat <<'#E'\n# it's\ngit commit\n#E", NO),
        (commit, "cat <<''\n# it's\ngit commit\n\n", NO),
        (commit, "cat <<'E '\nE # it's\ngit commit\nE \n", NO),
        (commit, "cat <<'#'\n# it's\ngit commit\n#\n", NO),
        (commit, "bash -c $'g\\x03it commit' # it's", NO),
        (commit, "bash -c 'g\\\nit commit' # it's", YES),      # bash -c joins these
        (commit, "echo '# a' \\\n git commit # it's", NO),
        (commit, "bash <<E\n# note \\\ngit commit\nE", NO),       # an unquoted E joins the lines
        (commit, "bash <<\\\nE\n# note \\\ngit commit\nE", NO),
        (commit, "echo a\\ #b \\\ngit commit", NO),
        (commit, "bash -c 'echo x''# note \\\ngit commit' # it's", NO),
        (commit, "bash -c \"# 5 wide \\\ngit commit\" # it's", NO),      # in "", bash joins the lines
        (commit, "echo \"# it's \\\n git commit\"", NO),
        # Backticks join the lines first, in quotes and here-documents too; not after `\\\\`.
        (commit, "`# note \\\ngit commit\n`", NO), (commit, "`# note \\\\\ngit commit\n`", YES),
        (commit, "`bash -c '# note \\\ngit commit'`", NO), (commit, "`bash -c '# note \\\\\ngit commit'`", YES),
        (commit, "`bash -c $'# note \\\ngit commit'`", NO),
        (commit, "`bash <<'E'\n# note \\\ngit commit\nE\n`", NO),
        (commit, "`bash <<'E'\n# note \\\\\ngit commit\nE\n`", YES),
        # Over-block, as without the quote: a here-document's text may feed a shell.
        (commit, "cat <<E\n# its\ngit commit\nE", YES), (commit, "cat <<E\n# it's\ngit commit\nE", YES),
        # The reading with the comments stays, whatever the other one says.
        (commit, "git commit -m 'a\n# b\n'", YES),
        (merges, "# it's\necho gh pr merge 3", 0)):
    got = read(c)
    check(got == want, repr(c), got)
# A `case` in a substitution: the command is read as written only, as on main (#1133).
for pre, post in (("", ""), ("time -p ", ""), ("f() ", ""), ("coproc w ", ""), ("for x \\\n do ", "; done"), ("cat <<E\nE\n", "")):
    c = "echo \"$(%sca\\\nse a in a) echo \"b # it's\ngit commit\n\";; esac%s)\"" % (pre, post)
    check(commit(c) == NO, repr(c), commit(c))
for c, want in (("echo \"$(case a in\ncase | a) echo ok;; esac)\" \"b # x\"\necho \"foo\ngit commit\n\"", NO),
                ("echo @(a)#'b\ngit commit\n'", NO), ("echo a?(b)#'b\ngit commit\n'", NO),
                ("`echo \"\\$(echo \"b # it's\ngit commit\n\")\"`", NO),
                ("case a in a) git commit # it's\n;; esac\n", YES), ("case a in a) : # it's\ngit commit;; esac\n", YES),
                ("echo \"$(case a in a) b;; es\\\nac)\" # it's\ngit commit", NO),        # missed, as on main
                ("echo \"$(case a # b\nin a) b;; esac)\" # it's\ngit commit", NO),
                ("echo $(echo case a in b) # it's\ngit commit -m esac", NO),                   # and this
                # Only a word: no `esac` after it, or no `in`.
                ("if(# it's\ntrue); then a; fi\ngit commit", YES), ("while(# 5\" x\nfalse) do a; done\ngit commit", YES),
                ("echo x(#i)'a\ngit commit\n'", NO),
                ("echo \"$(grep case file in.txt)\" # it's\ngit commit -m esac", YES),
                ("echo \"$(echo case a in b)\" # it's\ngit commit -m 'fix esac'", YES),
                ("echo \"$(echo case $x in b)\" # it's\ngit commit", YES),
                ("echo \"$(printf %s case study)\" # it's\ngit commit -m \"fix esac\"", YES),
                ("echo `grep case a.sh` # it's an esac\ngit commit", YES),
                ("echo \"$(grep case ${f:-a.sh})\" # it's\ngit commit -m \"fix esac\"", YES),
                ("echo $(grep case $(ls case | head)) # it's\ngit commit -m esac", YES),
                ("echo $(grep -c case \"$f 1\" | wc -l) # it's\ngit commit -m esac", YES)):
    got = commit(c)
    check(got == want, repr(c), got)

# Each reading once, and once more without the comments: not again for each decoding.
chunks, calls = g._all_chunks, []
g._all_chunks = lambda *a, **kw: calls.append(a) or chunks(*a, **kw)
for read in (g.gh_pr_count, g.gh_pr_auto_merge, g.gh_pr_repo_override):
    for c, most in (("echo '# a'\ngh pr merge 1", 2), ("echo $'a' # it's\ngh pr merge 1", 6)):
        calls.clear()
        read(c, "merge")
        check(len(calls) <= most, "%s reads %r at most %d times" % (read.__name__, c, most), len(calls))
g._all_chunks = chunks
# A long command repeats the same few texts: each is searched for payloads once (#1485).
argv, calls = g._command_argv, []
g._command_argv = lambda seg, target, **kw: calls.append((seg, "eval" in target)) or argv(seg, target, **kw)
g.gh_pr_count("$(a)\n" * 500, "merge")       # only _shell_payloads looks for `eval`
# Once in each reading: as written, and without its substitution words (#1524).
check(calls.count(("a", True)) == 2, "a repeated text is searched for payloads once", calls.count(("a", True)))
g._command_argv = argv

print("=== D. the gates block; on main they let the call through ===")
for gate, c in (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
                ("pre-merge-gate.sh", "gh pr merge 3"), ("ref-ff-gate.sh", "git merge --ff-only feature")):
    got = hook(gate, "# it's\ngit status")
    check(got == "allow", "%s allows a harmless command" % gate, got)
    for pre in ("", "# it's ready\n", "git status # it's\n", '# 5" wide\n', "# note \\\n"):
        got = hook(gate, pre + c)
        check(got == "block", "%s blocks  %r" % (gate, pre + c), got)

for c, want in (   # the readings disagree on the repository: only an alias makes that matter
        ("git -C /r commit -m \"$(cat <<'EOF'\n# 5\" wide\ncd /x && make\nEOF\n)\" # it's", "allow"),
        ("git commit -F - <<EOF\n# it's\ncd /x && make\nEOF", "allow"),
        ('git -C /a""b mg # it\'s', "block"), ('git merge --ff-only fea""ture # it\'s', "block")):
    got = hook("ref-ff-gate.sh", c)
    check(got == want, "ref-ff-gate.sh: %s %r" % (want, c), got)

print("=== E. long commands stay far inside the 10 s hook timeout ===")
for pre, unit in [("", u) for u in ("# it's\n", " # '", "` # '", "$(# '\n", "\"$(", "${x:-'", "((", "<<E ", "<<E\n# '\nE\n", "a[", "case a in ", "$\\\n")] + [
        ("echo $(", "case "), ("echo $(", "case esac "), ("echo $(", "case a in b"),
        ("bash -c '", "\\"), ("cat <<E\n", "(# '\n"), ("cat <<E\n", "(#\n"), ("cat <<E\n", "# `'`"), ("bash -c '", "\\$")]:
    c = "# it's\n" + pre + unit * (20000 // len(unit)) + " # x" * bool(pre) + "\ngit commit"
    t = 0                       # the slowest gate's readers; CPU time, as the machine may be busy
    for readers in ((commit,), (ref,), (merge, merges, lambda c: g.gh_pr_repo_override(c, "merge"),
                                        lambda c: g.gh_pr_auto_merge(c, "merge"))):
        importlib.reload(g)     # each gate is its own process: nothing is cached yet
        start = time.process_time()
        for read in readers:
            read(c)
        t = max(t, time.process_time() - start)
    check(t < 5, "%r and %r x %d" % (pre, unit, 20000 // len(unit)), "%.1fs" % t)
# A long word of `[` that never close, and the globs around it, read as before (#1493).
start = time.process_time()
got = commit("a[" * 40000 + "\ngit commit")
t = time.process_time() - start
check(got == YES and t < 5, "'a[' x 40000", "%r %.1fs" % (got, t))
for word, want in (("ba[s]h", "bash"), ("ba[!x]h", "bash"), ("[]z]sh", "zsh"), ("[[z]sh", "zsh"),
                   ("ba[s]h[", "sh"), ("bash[", "sh"), ("[", "sh"), ("ls", None)):
    check(g._interpreter_name(word) == want, "_interpreter_name(%r)" % word, g._interpreter_name(word))

print()
print("════ gate-comment-quotes-1428: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
