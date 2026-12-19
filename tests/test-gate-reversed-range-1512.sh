#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1512 -- before Python 3.12, fnmatch raises re.error on a bracket
# word with a reversed range (`[i-5]`), and _interpreter_name let it escape, so a gate
# failed closed on an ordinary command. The contract:
#   A. _interpreter_name never raises on a pattern fnmatch cannot compile, and still
#      refuses it as a possible interpreter (fail closed, like its sibling scanners);
#   B. a glob that does reach an interpreter still resolves to it;
#   C. the gates allow the command from the issue (on Python 3.9 this is the crash).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
REPO="$TMP/repo"
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir"; exit 1; }
if ! { git init -q -b main "$REPO" && git -C "$REPO" -c user.email=t@t -c user.name=t \
        commit -q --allow-empty -m init; }; then
    echo "  FAIL  fixture repository"; exit 1
fi

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import json, re, subprocess, sys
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


print("=== A. an uncompilable pattern is refused, not raised ===")
real = g.fnmatch.fnmatchcase


def old_fnmatch(name, pat):          # what Python < 3.12 does with a reversed range
    raise re.error("bad character range i-5")


g.fnmatch.fnmatchcase = old_fnmatch
for tok in ("print(t[max(0,i-50):i+6000])", "/bin/[i-5]sh"):
    try:
        got = g._interpreter_name(tok)
    except re.error as e:
        got = "raised: %s" % e
    check(got == "sh", "refused: " + tok, repr(got))
g.fnmatch.fnmatchcase = real

print("=== B. a glob that reaches an interpreter still resolves ===")
for tok, want in (("/bin/ba?h", "bash"), ("/usr/bin/[b]ash", "bash")):
    got = g._interpreter_name(tok)
    check(got == want, "%s -> %s" % (tok, want), repr(got))

print("=== C. the gates allow the command from the issue ===")
CMD = ("ls -t .claude/litmus* 2>/dev/null | head; "
       "f=$(ls -t \"${TMPDIR:-/tmp}\"/litmus-raw-output.* 2>/dev/null | head -1); "
       "echo \"raw=$f\"; [ -n \"$f\" ] && python3 - \"$f\" <<'X'\n"
       "import sys,re,json\nt=open(sys.argv[1]).read()\ni=t.find('\"issues\"')\n"
       "print(t[max(0,i-50):i+6000])\nX\n")
# PATH as the hooks run, so /usr/bin/python3 (3.9 on macOS) is the interpreter.
env = {"PATH": "/usr/bin:/bin", "HOME": REPO}
for script, cmd in (("ref-ff-gate.sh", CMD),
                    ("pre-commit-gate.sh", 'echo "git commit"; ' + CMD),
                    ("pre-pr-gate.sh", 'echo "gh pr create"; ' + CMD),
                    ("pre-merge-gate.sh", 'echo "gh pr merge"; ' + CMD)):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p,
                       cwd=REPO, env=env, capture_output=True, text=True, timeout=60)
    # Nothing in the command needs a review, so any block here is the crash's.
    check(r.returncode == 0 and '"block"' not in r.stdout, script + " allows it",
          "rc=%d %s" % (r.returncode, r.stdout[:300]))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
