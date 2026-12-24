#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1467 -- a here-document whose opener line goes on past a newline inside a
# substitution (`cat <<'E' "$(printf x<newline>)" | (`) had its text start at that newline, so the
# rest of the line was lost and a git or gh command after the text was hidden. The contract:
#   - the opener line ends at its first newline outside quotes and substitutions (A), and a
#     comment on it still ends it (B);
#   - the text stays data unless something on the line runs it (C);
#   - accepted over-fire: a backtick span over a newline on the opener line marks the text as run (C);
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
B, D, NL = chr(96), chr(36), chr(10)     # a backtick, a dollar sign, a newline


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


def ref(c):
    return g.git_ref_op(c, True)


YES, NO = (True, "", False, ""), (False, "", False, "")
SUB = D + "(printf x" + NL + ")"                                  # $(printf x<newline>)
OPENERS = ("cat <<'E'", 'cat <<"E"', "cat <<\\E", "cat <<-'E'")
ARGS = ('"' + SUB + '"', SUB, B + "printf x" + NL + B, '"' + D + "{x:-a" + NL + '}"', D + "'a\\'b" + NL + "'")
TAILS = ((" | (", "true)"), (" | if (", "true); then :; fi"), (" | if !(", "false); then :; fi"),
         (" | while !(", "true); do break; done"))


def shapes(body, after, args=ARGS, openers=OPENERS):
    return ["%s %s%s\n%s\nE\n%s\n%s" % (op, arg, opn, body, cls, after)
            for op in openers for arg in args for opn, cls in TAILS]


print("=== A. the opener line goes on past a newline in a substitution: what follows the text is found ===")
for read, after, want in ((commit, "git commit -m x", YES), (merge, "gh pr merge 3", (True, "", "3", "")),
                          (lambda c: ref(c)[:3], "git merge t", ("merge", "", ["t"]))):
    for body in ("body", "it's"):
        cs = shapes(body, after, openers=OPENERS + ("cat <<E",))
        bad = [(c, read(c)) for c in cs if read(c) != want]
        check(not bad, "%d shapes  text %r  then %r" % (len(cs), body, after), bad[:3])

print("=== B. a comment on the opener line still ends it ===")
for c in ("cat <<'OUT' \"" + SUB + "\" # it's\nOUT\ngit commit", "cat <<E | if !(\nit's\nE\nfalse); then :; fi\ngit commit", "cat <<'E' # " + D + "(\nE\ngit commit",
          "cat <<'E' \"" + SUB + "\" | ( # it's\nbody\nE\ntrue)\ngit commit",
          # a subshell that closes on the opener line ends nothing early either
          "(cat <<E \"" + SUB + "\")\nit's\nE\ngit commit", "(cat <<'E' \"" + SUB + "\")\nit's\nE\ngit commit",
          # one opened in the substitution has its text first, at the newline in it
          ": <<'E' \"" + D + "(cat <<I\n(\nI\n)\"\nhello\nE\n# it's ok\ngit commit",
          ": <<E \"" + D + "(cat <<I\n(\nI\n)\"\nit's\nE\ngit commit",
          ": <<E \"" + D + "(cat <<I\n(\nI\n)\" | (\nit's\nE\ntrue)\ngit commit",
          # and inside a substitution, one more in it on the opener line ends nothing early
          "x=" + D + "(: <<'E' \"" + SUB + "\" | (\n(\nE\ntrue))\n# it's ok\ngit commit",
          "x=" + D + "(: <<E \"" + SUB + "\" | (\nit's\nE\ntrue))\ngit commit",
          # nor one opened after a subshell around the `<<` has closed
          "(cat <<E) | cat " + SUB + " | (\nit's\nE\ntrue)\ngit commit"):
    check(commit(c) == YES, "%r" % c, commit(c))

print("=== C. the text stays data unless the line runs it ===")
plain = ARGS[:2] + ARGS[3:]
for read, inside, none in ((commit, "git commit", NO), (merge, "gh pr merge 3", (False, "", "", ""))):
    cs = shapes(inside, "true", plain)
    bad = [(c, read(c)) for c in cs if read(c) != none]
    check(not bad, "%d shapes  text %r" % (len(cs), inside), bad[:3])
for c, want in (("cat <<'E' | cat\nbody git commit\nE", NO), ("cat <<'E' \"" + SUB + "\"\ngit commit\nE", NO),
                ("(: <<'E')# " + D + "(\ngit commit\nE\ntrue", NO),
                ("cat <<'E' a\\ #\"first\nsecond\"\ngit commit\nE\ntrue", NO),
                ("cat <<'E' a\\ #\"first\nsecond\"\nE\ngit commit", YES),
                ("cat <<'E' " + D + "(printf x)#\"first\nsecond\"\ngit commit\nE\ntrue", NO),
                ("cat <<'E' \\\n# \"unfinished\ngit commit\nE\ntrue", NO),
                # an arithmetic expansion on the line is no unclosed substitution
                ("cat <<'E' " + D + "((1+1))\ngit commit\nE\ntrue", NO),
                ("cat <<'E' " + D + "((1+1))\nE\ngit commit", YES),
                (": <<\"E\" " + D + "((1 + " + D + "(printf 2 \")))\"\n)))\ngit commit\nE\ntrue", NO),
                ("cat <<'E' " + D + "((\")\")) | (\ngit commit\nE\ntrue)\ntrue", NO),
                # something on the line runs the text, or the substitution never closes: commands
                ("cat - <<'E' \"" + SUB + "\" | bash\ngit commit\nE", YES),
                ("cat <<'E' \"" + D + "(printf x\nE\ngit commit", YES),
                # ACCEPTED OVER-FIRES: a backtick span over the newline marks the text as run, and so does
                # a word named like a shell in quotes over it, as `'bash'` on one line does on main
                (": <<'E' 'a\nbash\nb'\ngit commit\nE\ntrue", YES),
                # and an ANSI-C quote in arithmetic is left to the command reader, which cannot close it
                ("cat <<'E' " + D + "((" + D + "'1'))\ngit commit\nE\ntrue", YES),
                ("cat <<'E' " + B + "printf x\n" + B + " | (\ngit commit\nE\ntrue)\ntrue", YES)):
    check(commit(c) == want, "%r" % c, commit(c))

print("=== D. the gates block; on main they let the call through ===")
with open(REPO + "/n.py", "w") as f:
    f.write("x = 1\n")
subprocess.run(["git", "-C", REPO, "add", "n.py"], check=True)
head = "cat <<'E' \"" + SUB + "\" | (\nit's\nE\ntrue)\n"
for gate, hidden in (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
                     ("pre-merge-gate.sh", "gh pr merge 3"), ("ref-ff-gate.sh", "git merge --ff-only feature")):
    got = hook(gate, "cat <<'E' \"" + SUB + "\" | (\n" + hidden + "\nE\ntrue)\ntrue")
    check(got == "allow", "%s allows it as text" % gate, got)
    got = hook(gate, head + hidden)
    check(got == "block", "%s blocks it after the text" % gate, got)

print("=== E. long commands stay far inside the 10 s hook timeout ===")
import signal
signal.signal(signal.SIGALRM, lambda *_: sys.exit("  FAIL  a reader stalled past 60 s"))
for pre, unit in (("", "cat <<'E' " + D + "(\n"), ("", "<<'E' " + D + "(\n"), ("", "cat <<'E' " + D + "{\n"),
                  ("", "cat <<'E' \"" + SUB + "\" | (\n"), (": <<E " + (D + "(") * 2000, B + "x" + B + " ")):
    c, t, w = pre + unit * (20000 // len(unit)) + "\ngit commit", 0, 0
    for readers in ((commit,), (ref,), (merge, lambda c: g.gh_pr_count(c, "merge"))):
        importlib.reload(g)     # each gate is its own process: nothing is cached yet
        signal.alarm(60)
        start, wall = time.process_time(), time.monotonic()
        for read in readers:
            read(c)
        signal.alarm(0)
        t, w = max(t, time.process_time() - start), max(w, time.monotonic() - wall)
    # under the 10 s hook timeout on a slow CI runner too; the quadratic slips this caught took 13 s here
    check(t < 9 and w < 9, "%r x %d" % (unit, 20000 // len(unit)), "%.1fs cpu, %.1fs wall" % (t, w))
# one $(( after another on an opener line: asking the command reader first at each took 4-5 s here
for unit in ("<<'E' x " + D + "((1)) ", "<<'E' x " + D + "((\"1\")) ", "<<'E' x " + D + "((" + D + "{y})) "):
    c = unit * (20000 // len(unit)) + "\ngit commit"
    importlib.reload(g)
    start = time.process_time()
    commit(c)
    t = time.process_time() - start
    check(t < 2, "%r x %d" % (unit, 20000 // len(unit)), "%.1fs cpu" % t)
# each segment is read once per kind of reading, not again at every level of the walk (#1594)
importlib.reload(g)
walk, walks = g._command_argv_walk, []
def counting(*a):
    walks.append(1)
    return walk(*a)
g._command_argv_walk = counting
ref("".join("<<'E%d' %s(\n" % (i, D) for i in range(200)) + "\ngit commit")
g._command_argv_walk = walk
check(0 < len(walks) < 30 * 200, "200 segments in nested substitutions are not read again at each level", len(walks))
got = g._command_argv("sudo git commit", "git", with_raw=True)
got[0].append("x"), got[1].append("x"), g._command_argv("git commit", "git").append("x")
check(g._command_argv("sudo git commit", "git", with_raw=True) == (["git", "commit"],) * 2
      and g._command_argv("git commit", "git") == ["git", "commit"], "a caller cannot change a cached reading")
for unit in (D + "((", D + "((\""):      # nested past the bound: the strict reading, not a RecursionError
    c = "cat <<'E' x " + unit * 3000 + "\ngit commit"
    check(commit(c) == YES, "%r x 3000" % unit, commit(c))

print()
print("════ gate-heredoc-subst-line-1467: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
