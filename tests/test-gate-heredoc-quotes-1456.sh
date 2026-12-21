#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1456 and #1498 -- a quote in the text of a here-document (`it's`), or a
# string in a substitution in a string (`"$(echo "it's")"`), hid every later command from the
# gates, such as `git commit` after `cat > f <<EOF`. The contract:
#   - a command reads as it does without that quote (A), and still counts each merge once (B);
#   - text the shell does not run is not newly blocked, and scopes stay what they were (C);
#   - the gates block what they let through (D), and the extra reading runs only when needed (E).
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
import json, random, subprocess, sys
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


def readings(c):
    return (g.git_commit(c, with_untrusted_cd=True), g.gh_pr(c, "merge", with_untrusted_cd=True),
            g.gh_pr_count(c, "merge"), g.gh_pr(c, "create", with_untrusted_cd=True), g.git_ref_op(c, True))


print("=== A. a command reads as it does without the quote ===")
QUOTES = ("cat <<E\nit's\nE\n", "cat > f <<E\nsay \"hi\nE\n", "cat <<-E\n\tit's\n\tE\n", "cat <<A <<B\nit's\nA\nsay \"x\nB\n",
          "(cat <<E)\nit's\nE\n", "x=$(cat <<E\nit's\nE\n)\n", "x=\"$(cat <<E\nit's \"q\"\nE\n)\"\n",
          "x=\"$(cat <<'E'\nsay \"don't\"\nE\n)\"\n", 'echo "$(echo "it\'s")"; ', 'echo "$(echo "$(echo "it\'s")")"; ',
          'echo "it\'s $(basename "it\'s")"\n', 'echo "${x:-"it\'s"}"; ', 'echo "$(printf %s "a b" "c\'d")"; ',
          "bash <<E\necho 'it\"s'\nE\n", "bash -c 'cat <<E\nsay \"hi\nE\n'; ", "# it's\ncat <<E\nit's\nE\n", "cat <<E\nit's\nE\necho \"$(echo \"it's\")\" 2>&1\n")
RUNS = ("git commit -m x", "git add f && git commit -m 'a b'", "git -C /r commit", "cd /r && git commit", "gh pr merge 3",
        "gh pr create --fill", "x=$(git commit)", "bash -c 'git commit'", "git merge x", "git 2>f commit", "g\"\"it commit # x")


def plain(c):
    return c.replace("'s", "s").replace("'d", "d").replace("n't", "nt").replace('say "hi', "say hi").replace('say "x', "say x")


def same(c):
    """Whether what is found in c is what is found without the quote, and any scope it is given
    is the same, or one that every gate blocks on."""
    want, got = readings(plain(c)), readings(c)
    # One merge may read as two, as on main; B has the exact counts.
    ok = (got[2] > 0) == (want[2] > 0) and got[4][0] == want[4][0] and set(want[4][-1]) - {"2>f"} <= set(got[4][-1])
    for a, b in zip(want, got):
        if isinstance(a, tuple) and len(a) == 4:
            ok = ok and a[0] == b[0] and (a == b or b[3] == g._TORN_SCOPE or a[3][:1] in ("-", "?"))
    return ok and any(x[0] or x[-1] for x in (want[0], want[1], want[3], want[4])), "%s, not %s" % (got, want)


for q in QUOTES:
    for r in RUNS:
        for c in (q + r, "x=$( " + q + r + "\n)", 'x="$( ' + q + r + '\n)"'):
            ok, why = same(c)
            check(ok, repr(c), why)

rnd, wrong = random.Random(1456), []
for _ in range(400):
    c = "".join(p if p.endswith(("\n", "; ")) else p + rnd.choice(("; ", "\n", " && "))
                for p in (rnd.choice(QUOTES + RUNS[:-1] + ("echo 'a'", "true")) for _ in range(rnd.randint(2, 4)))) + "true"
    if any(r in c for r in RUNS) and not same(c)[0]:
        wrong.append((c, same(c)[1]))
check(not wrong, "400 random commands", "%d, such as %r" % (len(wrong), wrong[:3]))

for c in ("cat <<A\nit's\nA\nbash <<E\ngit commit\nE", "bash <<E\n# it's\ngit commit\nE\necho 'x", "cat <<A | bash\n# it's\ngit commit\nA",
          "echo \"$(echo \"it's\")\"; bash <<E\ngit commit\nE", "echo \"$(echo \"it's\")\" | cat <<A | sh\ngit commit\nA",
          "x=\"$(cat <<E\nit's\nE\n)\"; bash <<E\ngit commit\nE", "echo 'a\nb'; bash <<E\n# it's\ngit commit\nE",
          "(cat <<E) | bash\n# it's\ngit commit\nE", "bash $(true; true) <<E\n# it's\ngit commit\nE", "cat <<E |& (sh)\n# it's\ngit commit\nE",
          *(c % sh for c in ("cat <<A <<'B' | %s\nit's\nA\ngit commit\nB", "%s <<A <<'B'\nit's\nA\ngit commit\nB") for sh in (
              "bash -s x", "bash /dev/stdin", "sudo -u sh bash", "bash -o pipefail", "env -u X bash", "bash -", "$SHELL", "bash --rcfile x",
              "bash 2> x.log", "bash +x", "env -i sh -e", "(bash)", ". /dev/stdin",
              "sh </dev/null", "bash <x.sh")),     # zsh reads the here-documents as well (MULTIOS)
          "cat <<A <<'B' | bash <<'C'\nit's\nA\ngit commit\nB\ntrue\nC", "bash 0<<A <<'B'\nit's\nA\ngit commit\nB", "cat <<A <<'B' 2>&1 | bash\nit's\nA\ngit commit\nB", "cat 3<<A <<'B' | bash\nit's\nA\ngit commit\nB",
          "true; cat <<E | sort | bash; true\n# it's\ngit commit\nE", "cat <<A; bash <<B\nit's\nA\ngit commit\nB",
          "echo a | env -i /bin/bash <<A\n# it's\ngit commit\nA", "\"$sh\" <<A\n# it's\ngit commit\nA", "cat <<E\nsay \"it's $(git commit)\nE",
          "x=$(bash <<A <<'B'\n# it's\nA\ngit commit\nB\n)"):
    check(g.git_commit(c)[0], "text that a shell runs: %r" % c, "missed")

print("=== B. each merge counts once ===")
for c, want in (("cat <<E\nit's $(gh pr merge 1)\nE\n", 1), ("cat <<E\nit's $(gh pr merge 1)\nE\ngh pr merge 1", 2),
                ("x=$(cat <<E\nit's $(gh pr merge 1)\nE\n)", 1), ('echo "$(echo "it\'s"; gh pr merge 1)"', 1),
                ('echo "$(echo "it\'s")"; gh pr merge 1', 1), ('echo "$(echo "it\'s" $(gh pr merge 1))"; gh pr merge 2', 2),
                ('echo "${x:-"it\'s $(gh pr merge 1)"}"; gh pr merge 1', 2)):
    got = g.gh_pr_count(c, "merge")
    check(got == want, "%d: %r" % (want, c), got)

print("=== C. no new block, and the same scope ===")
IDIOMS = ('x="$(cd "$(dirname "$0")/.." && pwd)"; git commit -m "$x"', '{ x="$(cd "$(dirname "$0")" && pwd)"; git commit; }',
          'out=$(cd "$(dirname "$0")" && git commit -m x)', 'cd "$(echo "a;b")" && git commit -m x',
          'cd "$(dirname "$0")" && git commit -m "$(date +"%F %T")"', 'cd /r && git commit -m "$(cat <<E\nfix: "a; b"\nE\n)"')
for c in ("git <&- commit -m x", "git 0<&- commit", "cat <<E\nit's\nE\ngit <&- commit", "cat <<E\nit's\nE\ngit >f commit -m x",
          "cat <<E\nit's\nE\ngit -C /r &>log commit", 'echo "$(echo "it\'s")"; git >f commit'):
    check(g.git_commit(c)[0], "stdin shut: %r" % c, "missed")
for c in ("bash -t <<A <<'B'\nit's\nA\ngit commit\nB", "cat <<A <<'B' | bash -et\nit's\nA\ngit commit\nB",
          "cat - <<A <<'B' | bash\nit's\nA\ngit commit\nB", "tee out.log <<A <<'B' | bash\nit's\nA\ngit commit\nB",
          "/bin/cat -u <<A <<'B' |/bin/cat|sh\nit's\nA\ngit commit\nB",
          "/\"bin\"/cat <<A <<'B' | bash\nit's\nA\ngit commit\nB", "'/usr/bin'/'cat' <<A <<'B' | bash\nit's\nA\ngit commit\nB", "\\cat <<A <<'B' | bash\nit's\nA\ngit commit\nB",
          "bash \"-s\" name <<A <<'B'\nit's\nA\ngit commit\nB", "(bash -s) <<A <<'B'\nit's\nA\ngit commit\nB", "\"/bin/cat\" <<A <<'B' | bash\nit's\nA\ngit commit\nB",
          "X=1|X=1|cat <<A <<'B' |X=1|sh\nit's\nA\ngit commit\nB", "cat -<<A <<'B' | bash\nit's\nA\ngit commit\nB", "bash -so pipefail name <<A <<'B'\nit's\nA\ngit commit\nB",
          "cat <<A <<'B' $(true; true) | bash\nit's\nA\ngit commit\nB", "cat <<A <<'B' \"$(true | true)\" | bash\nit's\nA\ngit commit\nB",
          "x=$(cat <<A <<'B' | bash\nit's\nA\ngit commit\nB\n)", "cat <<A <<'B' \"it's\" '$(' | bash\nit's\nA\ngit commit\nB", "cat <<A <<'B' '`' | bash\nit's\nA\ngit commit\nB",
          "grep x <<E | sh\nit's $(git commit)\nE", "sed s/a/b/ <<E | sh\nit's $(git commit)\nE", "bash <<E\nit's `git commit`\nE",
          # these run nothing of it: accepted over-blocks, as any command piped to a shell counts as passing it on
          "cat /dev/null <<A <<'B' | sh\nit's\nA\ngit commit\nB", "true <<A <<'B' | sh\nit's\nA\ngit commit\nB",
          "head -n 0 <<A <<'B' | sh\nit's\nA\ngit commit\nB", "grep -q x <<A <<'B' | sh\nit's\nA\ngit commit\nB",
          "cat <<A <<'B' | grep -q x | sh\nit's\nA\ngit commit\nB", "bash -n <<A <<'B' | sh\nit's\nA\ngit commit\nB",
          "cat <<A <<'B' $(true; echo true | sh)\nit's\nA\ngit commit\nB"):
    check(g.git_commit(c)[0], "passed on to a shell: %r" % c, "missed")
for c in IDIOMS:
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got[0] and got[3] != g._TORN_SCOPE, "not torn: %r" % c, got)
for c in ("cat > f <<E\nit's\ngit commit\nE\n", "cat <<'E'\nit's\ngit commit\nE\necho 'git commit'",
          'echo "$(echo "it\'s; git commit")"', 'echo "$(echo "it\'s")"; echo "; git commit"',
          "cat <<A <<'B'\nit's\nA\n$(git commit)\nB\n", "cat <<A <<'B'\nit's\nA\nsay \"$(git commit)\nB\n",
          "cat <<A <<B\nit's\nA\ngit commit\nB\n", "cat <<A\nit's\nA\ncat <<B\ngit commit\nB\n",
          "cat <<'A' <<B\n\"$(git commit)\nA\n\"\nB\necho '$(git commit)'",
          "cat <<E\nit's\nE\necho \"<(git commit)\"", "x[0]=1; cat <<E\nit's\nE\necho \"<(git commit)\"",
          'echo "${x#\'$(git commit)\'}"', "cat <<A <<'B' | grep bash\nit's\nA\ngit commit\nB\n",
          *(c % sh for c in ("cat <<A <<'B' | %s\nit's\nA\ngit commit\nB", "%s <<A <<'B'\nit's\nA\ngit commit\nB") for sh in (   # each is given what it runs
              "bash -c true", "sudo bash -lc 'make test'", "(bash -c true)", "bash x.sh a", "/bin/bash ./x.sh 2>/dev/null", ". ./x.sh",
              "bash -e -c true", "bash -eo pipefail -c true", "bash -n", "bash --version", "bash -e -- x.sh", "bash - x.sh", "bash +x x.sh",
              "bash -c -- true", "bash --rcfile y x.sh", "bash 2> x.log x.sh", "bash -c 'printf %s ok'", "bash -c true bash",
              "bash -c 'ls *.txt | sort; echo $x'", "bash -s -c true", "$SHELL -c true", "bash -no pipefail", "bash -nO extglob", "bash -o noexec", "bash -eo noexec", "bash --dump-strings", "bash --pretty-print", "bash -D", "bash --posix x.sh", "bash --restricted x.sh", "bash -- -x", "bash - -x", "bash -e -- -c", "bash /proc/123/fd/0", "bash '>build.sh'", "bash \"<x.sh\"", "bash \"(-s)\"", "bash /dev/fd/3 3<x.sh")),
          "bash -c true; cat <<A <<'B'\nit's\nA\ngit commit\nB\n",
          "cat <<A <<'B' " + "$(true | echo " * 6 + "ok" + ")" * 6 + "\nit's\nA\ngit commit\nB",
          "cat <<A <<'B' `echo | sh` x\nit's\nA\ngit commit\nB", "bash -c true | cat <<A <<'B'\nit's\nA\ngit commit\nB\n",
          "cat <<A <<'B' | grep 'foo(bash bar)'\nit's\nA\ngit commit\nB\n", "cat <<A <<'B' && bash -c true\nit's\nA\ngit commit\nB\n",
          "cat <<E\nsay \" $(echo \"don't; git commit; foo\")\nE\n", "bash 3<<A 4<<'B' </dev/null\nit's\nA\ngit commit\nB", "bash -o \"noexec\" <<A <<'B'\nit's\nA\ngit commit\nB", "echo m²<<E\nit's\nE\n", "echo " + "1" * 5000 + "<<E\nit's\nE\n",
          "echo \"${a[0]}\" | cat <<E\nit's\nE\ncat <<E | grep sh\nit's ${x#'$(git commit)'}\nE",
          "x[0]=1\nx[1<<y[0]]=1\necho 'a `git commit` b'\necho \"$(echo \"x\")\"",
          "x[1<<true]=1; echo $((1<<2)); cat <<E\nit's\nE\necho \"<(git commit)\"",
          "cat <<E\nit's\nE\necho \"# it's\"\ngrep '<(git commit)' f", "cat <<E\nit's\nE\ncat <<'Q'\ngit commit isn't run\nQ",
          "x[1<<y[0]]=1\necho '$(git commit)'\ncat <<E\nsay \"hi\nE"):      # no here-document there
    check(not g.git_commit(c)[0], repr(c), "flagged")
for c, want in (('git -C "$(dirname "it\'s")" commit', '$(dirname "it\'s")'), ('git commit -m "$(echo "it\'s")"', ''),
                ("git -C /r commit -m \"$(cat <<'E'\nsay \"don't\" $(git commit)\nE\n)\"", '/r')):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got[0] and got[1] == want and got[3] != g._TORN_SCOPE, "scope of %r" % c, got)
for c in ('git -C /a commit -m "$(echo "it\'s")"; git -C /b commit', 'cd "$(a "x")" && git commit; git -C "$(b "y")" commit',
          'cd "$(a "x")" && git commit -m "$(echo "it\'s")"; cd /b && git commit', 'cd "$(a "x")" && git commit; git commit',
          'echo "$(echo "it\'s")"; cd "$(a "x")" && git commit; git -C /b commit'):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got[0] and got[3] == g._TORN_SCOPE, "two repositories are no single scope: %r" % c, got)
for c in ('X="$(echo "a;b")" git commit', 'X="$(echo ab)" git commit'):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got == (True, "", False, g._TORN_SCOPE), "as without the inner quotes: %r" % c, got)
for c in ("bash <<A <<'B' <&-\nit's\nA\ngit commit\nB", "cat <<A <<'B' >/dev/null | sh\nit's\nA\ngit commit\nB",
          "cat <<E\ngit commit isn't run\nE\necho done", "cat <<E\nit's\nE\necho '$(git commit)'",
          'x="$(cat <<\'E\'\nsay "don\'t"; git commit\nE\n)"'):
    check(g.git_commit(c)[0], "accepted over-block, as before: %r" % c, "allowed: update this row")
c = 'x="$((cat <<E)\nit\'s\nE\ngit commit)"'
check(g.git_commit(c)[0], "found once merged with main: %r" % c, "missed")
for c in ('$( a ) git commit', '$( true > f ) git commit', 'git `# n` commit', 'echo `echo \\`git commit\\``'):
    check(not g.git_commit(c)[0], "accepted miss, listed in #1456, tracked in #1524: %r" % c, "found: update this row")

print("=== D. the real gates ===")
PR, COMMIT, MERGE = "pre-pr-gate.sh", "pre-commit-gate.sh", "pre-merge-gate.sh"
for script, c, want in (
        (COMMIT, "cat > f <<EOF\nit's\nEOF\ngit add f && git commit -m x", "block"),
        (COMMIT, 'echo "$(echo "it\'s")"; git commit -m x', "block"),
        (PR, "git status \"$(cat <<'EOF'\nsay \"don't\"\nEOF\n)\" && gh pr create --fill", "block"),
        (MERGE, 'v="$(grep -c "don\'t" f)"; gh pr merge 3 --squash', "block"),
        (COMMIT, "cat > f <<EOF\nit's\ngit commit\nEOF\ngit add f", "allow"),
        (PR, "cat > body.md <<'EOF'\nit's \"done\ngh pr create\nEOF\ngit status", "allow")):
    got = hook(script, c)
    check(got == want, "%s %s: %r" % (want, script, c), got)

print("=== E. the extra reading runs only where something is hidden ===")
real, modes = g._uncommented, []
g._uncommented = lambda *a, **k: modes.append(g._drop[0]) or real(*a, **k)
for c, want in (('git commit -m "$(date +"%F")"', True), ("cat <<E\nhi\nE\ngit commit", False), ('echo "$(date)" "it\'s"; git commit', False)):
    modes.clear()
    g.git_commit(c)
    check((3 in modes) == want, "%s reading: %r" % ("one more" if want else "no extra", c), modes)
g._uncommented, walk, walks = real, g._all_chunks, []
g._all_chunks = lambda cmd, *a, **k: walks.append((cmd, g._drop[0], a, str(k))) or walk(cmd, *a, **k)
g.git_commit("cat <<E\nhi\nE\ngit commit -m $'hello'")
check(len(walks) == len(set(walks)), "no text is walked twice in one mode", walks)
walks.clear()
g.gh_pr_count('cat <<E\nhi\nE\necho "$(date)"; gh pr merge 1', "merge")
check(len({w[:2] for w in walks}) == len([w for w in walks if w[1] not in (3, 5)]), "nor for a count", walks)
g._all_chunks = walk
# Counted, not timed: one more reading of the same texts, whatever the length.
for unit in ("cat <<E\nit's\nE\n", '"$(echo "it\'s")" ', "$(<<E '\n"):
    sizes = []
    for n in (200, 400):
        real, calls = g._comments, []
        g._comments = lambda cmd, *a, **k: calls.append(len(cmd)) or real(cmd, *a, **k)
        g._masked.cache_clear()
        g.git_commit(unit * n + "git commit")
        g._comments = real
        sizes.append(sum(calls))
    check(sizes[1] < 2.5 * sizes[0], "twice the length, twice the work: %r" % unit, sizes)

real, sizes = g._runs_text, []
for n in (200, 400):
    calls = []
    g._runs_text = lambda t, *a: calls.append(len(t)) or real(t, *a)
    g._masked.cache_clear()
    got = g.git_commit(' '.join('a $(b <<E%d)' % i for i in range(n)) + "\n" + "".join("it's\nE%d\n" % i for i in range(n)) + "git commit")
    g._runs_text = real
    sizes.append(sum(calls))
    check(got[0], "still found after %d texts" % n)
import os, subprocess
try:  # a child with a deadline: exponential backtracking would otherwise hang the suite
    out = subprocess.run([sys.executable, "-I", "-B", "-c", "import sys; sys.path.insert(0, sys.argv[1]); import gitcmd_detect as g; "
                          "print(g.git_commit(sys.argv[2])[0])", os.path.dirname(g.__file__),
                          "cat <<A <<'B' |" + ' cat' + ' <<-E' * 40 + " x\nit's\nB\nA\ngit commit -m x"],
                         capture_output=True, text=True, timeout=10).stdout.strip()
except subprocess.TimeoutExpired:
    out = "timed out"
check(out == "True", "a run of <<-E openers is read in linear time", out)
check(sizes[1] < 2.5 * sizes[0], "a command for each text, each read once", sizes)

import shell_lex
real, calls = shell_lex._heredoc_terminator, []
shell_lex._heredoc_terminator = lambda *a: calls.append(1) or real(*a)
g._drop[0] = 3
g._masked("$(<<E '\n" * 50)
g._drop[0] = 0
shell_lex._heredoc_terminator = real
check(not calls, "no search for the end of a here-document that has none", "%d" % len(calls))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
