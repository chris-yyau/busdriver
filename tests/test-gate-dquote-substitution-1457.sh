#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1457 -- an apostrophe in double quotes hid every later substitution from
# the gates: `echo "it's ready"` before `url=$(gh pr create --fill)`. The contract:
#   - a command reads as it does without the apostrophe (A), and still counts each merge once (B);
#   - what the older reading finds stays, so a stray `"` in a comment cannot hide a command (C);
#   - text the shell does not run is not newly blocked (D);
#   - the gates block what they let through (E), and long input is no slower by a level (F);
#   - a command is found as deep as either reading alone finds it (G, #1502).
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


print("=== A. a command reads as it does without the apostrophe ===")
QUOTES = ('echo "it\'s"', 'x="don\'t"', 'echo "${x:-it\'s}"', 'grep "\'" f', 'echo $"it\'s"',
          'echo "a \\"b\\" it\'s"', 'git status -- "it\'s"')
RUNS = ("x=$(gh pr create --fill)", 'x="$(gh pr create --fill)"', "`git commit`", "cat <(git commit -m x)",
        'echo "$(echo $(git commit))"', "x=$(gh pr merge 3)", 'echo "$(gh pr merge 3)"', "cat =(git commit)",
        "cd /r && x=$(git rev-parse HEAD) && git commit", "bash -c 'x=$(git commit)'", "x=$(git merge x)")


def plain(c):
    return c.replace("'s", "s").replace("'t", "t").replace('"\'"', '"a"')


for q in QUOTES:
    for r in RUNS:
        for c in (q + "; " + r, q + "\n" + r, "x=$(" + q + "; " + r + ")"):
            want, got = readings(plain(c)), readings(c)
            check(got == want and any(x[0] or x[-1] for x in (want[0], want[1], want[3], want[4])),
                  repr(c), "%s, not %s" % (got, want))

rnd, wrong = random.Random(1457), []
for _ in range(600):
    parts = [rnd.choice(QUOTES + RUNS + ("# its\n", "echo 'a'", "echo \\\"", "true")) for _ in range(rnd.randint(2, 5))]
    c = parts[0]
    for part in parts[1:]:
        c += ("" if c.endswith("\n") else rnd.choice(("; ", "\n", " && ", " | "))) + part
    c = rnd.choice((c, c, "x=$(%s\n)" % c))      # not in "…": see test-gate-heredoc-quotes-1456.sh
    if readings(c) != readings(plain(c)):
        wrong.append(c)
check(not wrong, "600 random commands", "%d, such as %r" % (len(wrong), wrong[:3]))

for text in ("it's", 'say "hi', "it's\nsay \"hi\" it's"):
    for c in ("cat <<E\n%s\nE\nx=$(gh pr create --fill)", "cat <<-E >f\n\t%s\n\tE\nx=$(gh pr create --fill)",
              "cat <<E && x=$(gh pr create --fill)\n%s\nE", "x=$(cat <<E\n%s\nE\necho $(gh pr create))",
              "cat <<A <<B\n%s\nA\nit's\nB\nx=$(gh pr create --fill)", "cat <<E\n%s $(gh pr create --fill)\nE"):
        check(g.gh_pr(c % text, "create")[0], "after a here-document: %r" % (c % text), "missed")

for c in ("cat <<'E'\nit's\nE\necho \"it's\" $(git commit)", "cat <<'E'\nhi\nE\necho \"it's\" $(git commit)\ncat <<E\nhi\nE",
          "cat <<'E'\nhi\nE\necho \"it's\" <(git commit)", "cat <<E <<'Q'\nit's\nE\nhi\nQ\nx=$(git commit)",
          "cat <<'A' <<'B'\nhi\nA\nit's\nB\necho \"it's\" $(git commit)"):
    check(g.git_commit(c)[0], "after a quoted here-document: %r" % c, "missed")

print("=== B. each merge counts once ===")
for c, want in (
        ('echo "it\'s" "$(gh pr merge 1)"', 1), ('"it\'s $(echo $(gh pr merge 1))"', 1),
        ('echo "it\'s $(gh pr merge 1) $(gh pr merge 1)"', 2),
        # The older reading finds only the inner one, between two apostrophes.
        ('echo "it\'s" $(echo "don\'t" $(gh pr merge 1))', 1),
        ('echo "it\'s" `echo "don\'t" $(gh pr merge 1)`', 1),
        # It finds one that runs on past the outer one, so both stay: a count too high only blocks.
        ('echo "it\'s" $(echo "don\'t" $(echo ")" ; gh pr merge 1))', None)):
    got = g.gh_pr_count(c, "merge")
    check(got == want if want else got >= 1, "%s: %r" % (want or "1 or more", c), got)

print("=== C. a quote that opens nothing hides nothing the older reading finds ===")
for c in ('# say "hi\necho \'a\' $(git commit)', 'cat <<E\nsay "hi\nE\necho \'a\' $(git commit)',
          '# say "hi\necho \'a\' <(git commit)', '# say "hi\necho \'a $( b\'; $(git commit)',
          'echo "<(git commit)"'):
    check(g.git_commit(c)[0], repr(c), "missed")

print("=== D. what the shell does not run stays allowed ===")
for c in ('echo "don\'t use <(git commit)"', 'echo \'$(git commit)\' "it\'s"', 'echo "it\'s \\$(git commit)"',
          'echo "it\'s =(git commit)"', "echo '\"' '$(git commit)'", 'echo "it\'s $(date)"'):
    check(not g.git_commit(c)[0], repr(c), "flagged")
for c in ('# say "hi\necho \'$(git commit)\'', 'cat <<E\n"\nE\necho \'$(git commit)\'',
          "cat <<-E\n\tsay \"hi\n\tE\necho '$(git commit)'",
          "((x=1<<true))\necho '$(git commit)'\ntrue", "((x[0]<<true))\necho '$(git commit)'\ntrue",
          "x[1<<true ]=ok\necho '$(git commit)'\ntrue", "cat <<E <<'Q'\nhi\nE\n\"\nQ\necho '$(git commit)'",
          "cat <<E <<'Q'\nhi\nE\n'$(git commit)'\nQ", "cat <<E <<'Q'\nhi\nE\n\"'$(git commit)'\"\nQ",
          "cat <<E\n\"\nE\ncat <<'Q'\n\"\nQ\necho '$(git commit)'",
          "cat <<'A' <<'B'\nhi\nA\n\"\nB\necho '$(git commit)'",
          "cat <<E'O'F\n\n\"\nEOF\necho '$(git commit)'", "cat <<E\n\"\nE\ncat <<'Q'\n\n\"\nQ\necho '$(git commit)'",
          "cat <<'$(git commit)'\nfoo\n$(git commit)",
          "cat <<'E'\nsay \"hi\nE\necho '$(git commit)'", "cat <<'E'\nhi\nE\necho '\"' '$(git commit)'", "echo [\ncat <<E\n\"\nE\necho '$(git commit)'",
          "cat <<E\nit's <(git commit)\nE",
          "x[1<<true + y[0]]=ok\necho '$(git commit)'\ntrue", "x[y[z[0]]<<true]=ok\necho '$(git commit)'\ntrue",
          "x[1<<true + \"0\"]=ok\necho '$(git commit)'\ntrue", "echo $[1<<true + y[0]]\necho '$(git commit)'\ntrue"):
    check(not g.git_commit(c)[0], "a stray quote makes nothing live: %r" % c, "flagged")

print("=== E. the real gates ===")
PR, COMMIT, MERGE = "pre-pr-gate.sh", "pre-commit-gate.sh", "pre-merge-gate.sh"
for script, c, want in (
        (PR, 'echo "it\'s ready"\nurl=$(gh pr create --fill)', "block"),
        (PR, 'echo "it\'s ready"; url="$(gh pr create --fill)"', "block"),
        (PR, 'git log --grep "it\'s done" && url=$(gh pr create --fill)', "block"),
        (COMMIT, 'echo "it\'s"\nout=$(git commit -m x)', "block"),
        (MERGE, 'echo "it\'s"; out=$(gh pr merge 3 --squash)', "block"),
        (PR, 'echo "it\'s ready"; url=$(gh pr view --json url)', "allow"),
        (COMMIT, 'echo "don\'t use <(git commit)"', "allow")):
    got = hook(script, c)
    check(got == want, "%s %s: %r" % (want, script, c), got)

print("=== F. the two readings do not double the work at each level ===")
# Counted, not timed: 448 and 127 with every nested find kept, 127 and 7 as before the fix. 190
# and 13 are the texts of both: what each reading alone reaches at the depth bound (#1502).
for unit, most in (('"\'" <(', 200), ('"\'"=(', 20)):
    got = len(g._all_chunks(unit * 1500))
    check(got <= most, "at most %d texts for %r" % (most, unit), got)
import shell_lex
real, calls = shell_lex._heredoc_terminator, []
shell_lex._heredoc_terminator = lambda *a: calls.append(1) or real(*a)
g._all_chunks('echo "it\'s"\n' + "".join("cat <<'a%d'\nx\na%d\n" % (n, n) for n in range(50)))
shell_lex._heredoc_terminator = real
check(not calls, "no search for the end of a here-document whose text was taken out", "%d" % len(calls))

print("=== G. a command is found as deep as either reading alone finds it (#1502) ===")
BOTH = 'echo "it\'s" $(echo "don\'t" $(%s))'


def nest(c, n):
    return "echo $(" * n + c + ")" * n


for run in ("git commit -m x", "gh pr create --fill", "gh pr merge 3", "git merge x"):
    for n in range(6):
        for c in (nest(BOTH % run, n), BOTH % nest(run, n)):
            got = readings(c)
            check(got == readings("echo $(%s)" % run), "%d levels: %r" % (n, c), got)
for c in (BOTH % "gh pr merge 1" + " $(gh pr merge 1)", BOTH % "gh pr merge 1) $(gh pr merge 1"):
    for n in (0, 3):
        check(g.gh_pr_count(nest(c, n), "merge") == 2, "two merges of one text: %r" % nest(c, n),
              g.gh_pr_count(nest(c, n), "merge"))
for script, run in ((COMMIT, "git commit -m x"), (PR, "gh pr create --fill"), (MERGE, "gh pr merge 3 --squash"),
                    ("ref-ff-gate.sh", "git merge main")):
    for want, c in (("block", nest(BOTH % run, 5)), ("block", BOTH % nest(run, 5)), ("allow", nest(BOTH % "date", 5))):
        got = hook(script, c)
        check(got == want, "%s %s: %r" % (want, script, c), got)

# Reading to that depth took 15 s of the hook's 10 s on 60 KB until each pass read a text once.
# split_segments: 20 texts in each of three readings (_past_comments), however deep.
SLOW = {"strip_continuations": 30, "split_segments": 60, "_split_inert_heredocs": 35, "_subst_body_end": 20}
passes = dict.fromkeys(SLOW, 0)


def count(frame, event, _):
    if event == "call" and frame.f_code.co_name in passes:
        passes[frame.f_code.co_name] += 1


deep = "git commit"
for _ in range(40):
    deep = "echo $'\\x41' " + BOTH % deep
sys.setprofile(count)
g.gh_pr(deep, "merge", with_untrusted_cd=True), g.gh_pr_count(deep, "merge")
sys.setprofile(None)
check(g.split_segments(cmd="a; b") == g.split_segments("a; b"), "a kept reader still takes its text by name")
for name, most in SLOW.items():
    check(0 < passes[name] <= most, "%s reads each text once" % name, "%d calls" % passes[name])

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
