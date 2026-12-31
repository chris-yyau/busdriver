#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1475 -- before it clears a builtin, the ref-ff gate checks whether a
# prefix or an unquoted operand can change which git command runs (PATH=/tmp git branch,
# git -C $D branch). Both checks read the command as written only, so an apostrophe in a
# comment above it, or a redirection inside it, hid it and the gate allowed it.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
REPO="$TMP/repo"
git init -q -b main "$REPO" || { echo "  FAIL  fixture repository"; exit 1; }

python3 -I - "$ROOT" "$REPO" <<'EOF'
import json, subprocess, sys
ROOT, REPO = sys.argv[1:3]
PASS = FAIL = 0


def gate(cmd):
    """'block' with its reason, 'allow', or what went wrong."""
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", ROOT + "/hooks/gate-scripts/ref-ff-gate.sh"], input=p,
                       cwd=REPO, capture_output=True, text=True, timeout=60)
    if r.returncode:
        return "rc %d: %s" % (r.returncode, r.stderr[:200])
    if not r.stdout.strip():
        return "allow"
    d = json.loads(r.stdout)
    return "%s: %s" % (d.get("decision"), d.get("reason", ""))


def check(want, cmd):
    global PASS, FAIL
    got = gate(cmd)
    # The refusal under test, not a parse error or the 4 s deadline.
    ok = got == "allow" if want == "allow" else (
        got.startswith("block: ") and "cannot be resolved statically" in got)
    PASS, FAIL = PASS + ok, FAIL + (not ok)
    print("  %s  %s %r%s" % ("ok  " if ok else "FAIL", want, cmd, "" if ok else " :: " + got[:200]))


print("=== a comment or a redirection does not hide the command ===")
for line in ("PATH=/tmp git branch", "git -C $D branch", "git -c $CFG log",
             "timeout --signal=$D 5 git branch"):
    for pre in ("", "# its ready\n", "# it's ready\n", "ls # it's ready\n"):
        check("block", pre + line)
    check("block", line + " # it's ready")
    check("block", "bash <<'E'\n# it's ready\n%s\nE" % line)
for cmd in ("git 2>f -C $D status", "2>&1 PATH=/tmp git branch", "PATH=/tmp 2>&1 git branch",
            "# it's ready\ngit 2>f -C $D status"):
    check("block", cmd)

print("=== ordinary commands stay allowed ===")
for cmd in ("git branch", 'git -C "$D" branch', "git status 2>&1", "git log 2>$F", "echo $D"):
    for pre in ("", "# it's ready\n"):
        check("allow", pre + cmd)
check("allow", "git branch # it's not PATH=/tmp git branch")

print("=== a quote inside a later word does not refuse a read in a loop (#1709) ===")
# The raw spelling cannot be lined up with the words then, so the prefix is judged decoded.
READ = "git log --format='%h %s'"
for cmd in ("for c in a b; do %s $c; done", "if %s; then :; fi", "if :; then %s; fi", "{ %s; }",
            "! %s", "time %s", "timeout 5 %s", "FOO=1 %s", "FOO=$D %s"):
    check("allow", cmd % READ)
check("allow", "for f in a b; do git show \"HEAD\":$f > '/tmp/x'/$f; done")
# A word before git that can expand, or a PATH set there, still decides which git runs.
for cmd in ("timeout --signal=$D 5 %s", "timeout `echo 5` %s", "timeout {5,6} %s", "timeout ? %s",
            "timeout \\'{5,6}\\' %s", 'timeout "$D" %s', "for c in a; do PATH=/tmp %s; done"):
    check("block", cmd % READ)
check("block", "for c in a; do git -C $D log --format='%h %s'; done")

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
