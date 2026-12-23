#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1532 -- a backslash that is dropped on the way to the next shell hid the
# command after it: env -S "bash -c '\$(git commit)'" and bash <<E with \$(git commit) in its text
# both hand on $(git commit), which runs. The readers kept the backslash and saw only text.
#   A. for each command, the readers find git commit exactly when real bash runs it (git is a
#      stub that only writes a log);
#   B. accepted over-blocks, one merge counted once, and long commands read in time;
#   C. the real gates refuse the commands from the issue, and allow the look-alikes.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
mkdir "$TMP/bin" || { echo "  FAIL  mkdir"; exit 1; }
printf '#!/bin/sh\necho "$*" >>"%s/log"\n' "$TMP" >"$TMP/bin/git" && chmod +x "$TMP/bin/git" \
    && printf '#!/bin/sh\nshift; exec "$@"\n' >"$TMP/bin/timeout" && chmod +x "$TMP/bin/timeout" \
    && git init -q -b main "$TMP/repo" && echo x >"$TMP/repo/a.py" && git -C "$TMP/repo" add a.py \
    || { echo "  FAIL  fixture"; exit 1; }

python3 -I - "$ROOT" "$TMP" <<'EOF'
import json, os, subprocess, sys, time
ROOT, TMP = sys.argv[1:3]
sys.path.insert(0, ROOT + "/hooks/gate-scripts/lib")
import gitcmd_detect as g
PASS = FAIL = 0
LOG = TMP + "/log"
X = r"\$(git commit)"


def check(cond, label, why=""):
    global PASS, FAIL
    PASS, FAIL = PASS + bool(cond), FAIL + (not cond)
    print("  ok    " + label if cond else "  FAIL  %s :: %s" % (label, why))


def runs(cmd):
    """Whether bash runs git commit."""
    if os.path.exists(LOG):
        os.remove(LOG)
    subprocess.run(["bash", "-c", cmd], cwd=TMP, stdin=subprocess.DEVNULL, capture_output=True,
                   env={"PATH": TMP + "/bin:/usr/bin:/bin"}, timeout=30)
    return os.path.exists(LOG) and any(x.startswith("commit") for x in open(LOG))


def doc(opener, text=X, end="\nE"):
    return opener + "\n" + text + end


print("=== A. the readers find the commit exactly when bash runs it ===")
for want, cmds in ((True, (
        r"""env -S "bash -c '\$(git commit)'" """,
        r"""env -S "bash -c '\~git commit\~'" """,
        r"""env -S 'bash -c "\$(git commit)"' """,
        r"""env -S "bash -c \"\\\$(git commit)\"" """,
        r"""env -S"bash -c '\$(git commit)'" """,
        r"""env -S "sh -c" "\$(git commit)" """,
        r"""env -S "timeout 5 bash -c '\$(git commit)'" """,
        r"""bash -c "env -S \"bash -c '\\\$(git commit)'\"" """,
        r"""e"n"v -S "bash -c '\$(git commit)'" """, r"""e\nv -S "bash -c '\$(git commit)'" """,
        r"""$'\x65nv' -S "bash -c '\$(git commit)'" """,
        doc("bash <<E"), doc("bash <<E", r"\~git commit\~"), doc("bash <<E", 'echo "%s"' % X),
        doc("bash <<-E", "\t" + X, "\n\tE"), doc("bash -s <<E", r"X=\$(git commit -m x); echo \$X"),
        doc("bash <<E", r"\\$(git commit)"), doc("bash <<E", r"echo \${x:-\$(git commit)}"),
        doc("bash <<E", "echo $(echo a) ~echo b~ " + X), doc("bash <<E", "# it's\n" + X),
        doc("bash <<E", 'echo "it\'s"; ' + X), doc("bash <<E", "bash <<F\n\\\\" + X + "\nF"),
        doc("bash <<E", r"""env -S "bash -c '\\\$(git commit)'" """),
        doc("cat <<E | bash"), doc("cat <<E | timeout 5 sh"), doc("timeout 5 bash <<E"),
        doc("env FOO=1 bash 2>&1 <<E && true"), doc("S=bash; $S <<E"), doc(". /dev/stdin <<E"),
        doc("if true; then bash <<E", end="\nE\nfi"), doc("bash -c 'bash <<E", end="\nE'"),
        doc("x=$(bash <<E", end="\nE\n)"), doc('echo "$(bash <<E', end='\nE\n)"'))), (False, (
        r"""env -S 'bash -c '\''\$(git commit)'\''' """,
        r"""env -S "bash -c '\\\$(git commit)'" """,
        r"""env -S "git -c 'x.y=\$(git commit)' log" """,
        r"""env -S "echo '\$(git commit)'" """,
        doc("cat <<E"), doc("grep bash <<E"), doc("timeout 5 cat <<E"), doc("bash <<'E'"),
        doc("bash x.sh <<E"), doc("bash <<E", "\\\\" + X), doc("x=$(bash <<E", "\\\\" + X, "\nE\n)"),
        doc("bash <<E", "cat <<F\n\\\\" + X + "\nF"), doc("bash <<E", "# " + X), doc("bash <<E", r'echo "\$5 for git commit"'),
        doc("bash <<E", "cat <<'F'\n" + X + "\nF"),
        doc("cat <<A; bash <<B", X + "\nA\ntrue \\$x", "\nB"),
        doc("bash <<B; cat <<A", "true \\$x\nB\n" + X, "\nA")))):
    for cmd in cmds:
        cmd = cmd.replace("~", chr(96)).strip(" ")
        ran, found = runs(cmd), g.git_commit(cmd)[0]
        check(ran == found == want, "%s %r" % ("finds " if want else "leaves", cmd),
              "bash ran it: %s, found: %s" % (ran, found))

print("=== B. accepted over-blocks, counts, and time ===")
for cmd in (doc("bash <<E", "echo '%s'" % X), doc("timeout 5 grep bash <<E")):
    check(g.git_commit(cmd)[0] and not runs(cmd), "accepted over-block %r" % cmd)
for cmd in (doc("bash <<E", r'gh pr merge 5 --body "\$X"'), doc("bash <<E", r"a=\$(date); gh pr merge 5"),
            r"""env -S "bash -c 'gh pr merge 5 --body \$X'" """, doc("bash <<E", r"\$(gh pr merge 5)")):
    check(g.gh_pr_count(cmd, "merge") == 1, "one merge counts once %r" % cmd, g.gh_pr_count(cmd, "merge"))
got = g.git_commit(doc("cd /r && bash <<E", r'git commit -m "\$5"'), with_untrusted_cd=True)
check(got == g.git_commit(doc("cd /r && bash <<E", 'git commit -m "5"'), with_untrusted_cd=True),
      "the commit keeps its directory", got)


def nest(levels, slashes):
    """That many here-documents for bash, each in the one before."""
    return ("".join("bash <<E%d\n" % i for i in range(levels)) + "\\" * slashes + "$(git commit)\n"
            + "".join("E%d\n" % i for i in reversed(range(levels))))


for n in (2, 4, 8):
    cmd = nest(n, 2 ** n - 1)
    check(runs(cmd) and g.git_commit(cmd)[0], "finds the commit %d here-documents deep" % n)
cmd = nest(6, 127).replace("$(git commit)", '$(git commit)"').replace("\\", 'echo "\\', 1)
for cmd in (cmd, cmd.replace("\nE5", "\ncat <<'F'\ntext\nF\nE5")):
    check(not runs(cmd) and not g.git_commit(cmd)[0], "leaves an escaped one 6 here-documents deep")
forms = [doc(opener, text % "%s$(git commit)", {"x": "\nE\n)", "e": '\nE\n)"'}.get(opener[0], "\nE")) for opener in ("bash <<E", "cat <<E | sh", "timeout 5 bash <<E", "x=$(bash <<E", 'echo "$(bash <<E')
         for text in ("%s", 'echo "%s"', "echo '%s'", "bash -c '%s'", 'bash -c "%s"', "bash <<F\n%s\nF")]
forms += [quote % (text % "%s$(git commit)") for quote in ('env -S "%s"', "env -S '%s'", 'bash -c "env -S \\"%s\\""')
          for text in ("bash -c '%s'", 'bash -c \\"%s\\"', "timeout 5 sh -c '%s'") if (quote[-1] == "'") + ("'" in text) < 2]
missed = [cmd for form in forms for cmd in [form % ("\\" * k) for k in range(8)] if runs(cmd) and not g.git_commit(cmd)[0]]
check(len(forms) > 20 and not missed, "%d forms with 0 to 7 backslashes: none that bash runs is missed" % len(forms), missed)
for label, cmd in (("nested here-documents", nest(1500, 1)),
                   ("backslashes", nest(8, 100000).replace("$(", "x$(")), ("escapes", doc("bash <<E", "echo \\$(date) \\$x\n" * 3500)),
                   ("here-documents", (doc("bash <<E", "echo \\$x") + "\n") * 2000),
                   ("env -S", "env -S \"bash -c '" + "echo \\$x; " * 5000 + "'\"")):
    t = time.time()
    g.git_commit(cmd)
    check(time.time() - t < 5, "%d bytes of %s in time" % (len(cmd), label), time.time() - t)

print("=== C. the real gates ===")
PROSE = r"run \~git commit\~, \~gh pr create\~ and \~gh pr merge 5\~, \$(git commit)"
for script, want, cmd in (
        ("pre-commit-gate.sh", True, r"""env -S "bash -c '\$(git commit -m x)'" """),
        ("pre-commit-gate.sh", True, doc("bash <<E", r"\$(git commit -m x)")),
        ("pre-pr-gate.sh", True, r"""env -S "bash -c '\$(gh pr create --fill)'" """),
        ("pre-pr-gate.sh", True, doc("bash <<E", r"\$(gh pr create --fill)")),
        ("pre-merge-gate.sh", True, r"""env -S "bash -c '\$(gh pr merge 5)'" """),
        ("pre-merge-gate.sh", True, doc("bash <<E", r"\$(gh pr merge 5)")),
        ("ref-ff-gate.sh", True, doc("bash <<E", r"\$(git merge topic)")),
        ("ref-ff-gate.sh", False, r"""env -S "git -c 'x.y=\$CFG' log $TAIL" """),
        ("ref-ff-gate.sh", False, r"""env -S "git -c 'x.y=\$(git commit)' log" """),
        ("ref-ff-gate.sh", False, r"""env -S "git -c 'x.y=\$(foo)' log" """),
        ("ref-ff-gate.sh", False, r"""env -S 'git -c "x.y=\$CFG" log $TAIL' """),
        ("ref-ff-gate.sh", False, doc("bash <<E", r"git log; echo \$?")),
        *((s, False, c) for s in ("pre-commit-gate.sh", "pre-pr-gate.sh", "pre-merge-gate.sh") for c in (
            doc("gh issue comment 1 --body-file - <<E", PROSE),
            doc('gh issue comment 1 --body "$(cat <<E', PROSE, '\nE\n)"')))):
    cmd = cmd.replace("~", chr(96)).strip(" ")
    p = json.dumps({"tool_name": "Bash", "cwd": TMP + "/repo", "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p,
                       cwd=TMP + "/repo", capture_output=True, text=True, timeout=60)
    got = json.loads(r.stdout).get("decision") if r.stdout.strip() else None
    check(r.returncode == 0 and got == ("block" if want else None) and "failed to parse" not in r.stdout,
          "%s %s %r" % (script, "blocks" if want else "allows", cmd), "rc %d: %s" % (r.returncode, r.stdout[:200]))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
