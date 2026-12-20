#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1523 and #1526 -- in double quotes bash drops the backslash before a
# dollar sign or a backtick, so bash -c "\$(git commit)" hands the inner shell $(git commit),
# which runs. The readers kept the backslash and saw only text, so the gates allowed it.
#   A. for each command, the readers find git commit exactly when real bash runs it (git is a
#      stub that only writes a log);
#   B. the real gates refuse the commands from both issues.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
mkdir "$TMP/bin" || { echo "  FAIL  mkdir"; exit 1; }
printf '#!/bin/sh\necho "$*" >>"%s/log"\n' "$TMP" >"$TMP/bin/git" && chmod +x "$TMP/bin/git" \
    && git init -q -b main "$TMP/repo" && echo x >"$TMP/repo/a.py" && git -C "$TMP/repo" add a.py \
    || { echo "  FAIL  fixture"; exit 1; }

python3 -I - "$ROOT" "$TMP" <<'EOF'
import json, os, subprocess, sys
ROOT, TMP = sys.argv[1:3]
sys.path.insert(0, ROOT + "/hooks/gate-scripts/lib")
import gitcmd_detect as g
PASS = FAIL = 0
LOG = TMP + "/log"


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
    return os.path.exists(LOG) and "commit" in open(LOG).read()


print("=== A. the readers find the commit exactly when bash runs it ===")
for want, cmds in ((True, (
        r'bash -c "\$(git commit)"',
        r'bash -c "\`git commit\`"',
        r"""bash -c "echo \"it's\"; \$(git commit)" """,
        r'bash -c "X=\$(git commit -m x); echo \$X"',
        r'sh -c "bash -c \"\\\$(git commit)\""',
        r'eval "\$(git commit)"',
        r'env -u X bash -c "\$(git commit)"',
        r'bash -c "echo \\\${x # 5\" wide' + '\ngit commit"',
        "# it's\n" + r'bash -c "\$(git commit)"',
        r'bash -c "$(git commit)"')), (False, (
        r"bash -c '\$(git commit)'",
        r"bash -c '\`git commit\`'",
        r'bash -c "\\\$(git commit)"',
        r"""bash -c "echo '\$(git commit)'" """,
        r'echo "\$(git commit)"'))):
    for cmd in cmds:
        ran, found = runs(cmd), g.git_commit(cmd)[0]
        check(ran == found == want, "%s %r" % ("finds " if want else "leaves", cmd),
              "bash ran it: %s, found: %s" % (ran, found))
check(g.gh_pr_count(r'bash -c "gh pr merge 5 --body \$X"', "merge") == 1, "one merge counts once")

print("=== B. the real gates ===")
for script, want, cmd in (
        ("pre-commit-gate.sh", True, r'bash -c "\$(git commit -m x)"'),
        ("pre-pr-gate.sh", True, r'bash -c "\$(gh pr create --fill)"'),
        ("pre-merge-gate.sh", True, r'bash -c "\$(gh pr merge 5)"'),
        ("no-verify-gate.sh", True, r'bash -c "\$(git commit --no-verify)"'),
        ("ref-ff-gate.sh", True, r'bash -c "git -C \$D branch"'),
        ("ref-ff-gate.sh", True, r'bash -c "git -c \$CFG log"'),
        ("ref-ff-gate.sh", True, r'bash -c "timeout --signal=\$D 5 git branch"'),
        ("pre-commit-gate.sh", False, r"bash -c '\$(git commit -m x)'"),
        ("ref-ff-gate.sh", False, r'bash -c "git -C \"\$D\" branch"'),
        ("ref-ff-gate.sh", False, r'bash -c "git log; echo \$D"')):
    p = json.dumps({"tool_name": "Bash", "cwd": TMP + "/repo", "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p,
                       cwd=TMP + "/repo", capture_output=True, text=True, timeout=60)
    got = json.loads(r.stdout).get("decision") if r.stdout.strip() else None
    check(r.returncode == 0 and got == ("block" if want else None) and "failed to parse" not in r.stdout,
          "%s %s %r" % (script, "blocks" if want else "allows", cmd), "rc %d: %s" % (r.returncode, r.stdout[:200]))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
