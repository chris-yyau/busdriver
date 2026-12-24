#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1598 -- the blank after a backslash is part of the word (x\ ), but the
# segment reader stripped it. The lone backslash left at the end could not be read, and the crude
# split used instead never undid \gh or X="a b" gh, so the gates let the command through.
#   - every detector finds the command, whatever follows the escaped blank (A);
#   - the words are the shell's own (B); what only prints stays data (C);
#   - the three gates block it (D), and careful-guard asks (E).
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
if ! { git init -q -b main "$REPO" && "${g[@]}" commit -q --allow-empty -m init; }; then
    echo "  FAIL  fixture repository"; exit 1
fi

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import json, subprocess, sys
ROOT, LIB, REPO = sys.argv[1:4]
sys.dont_write_bytecode = True
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0
B = chr(92)     # a backslash


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def gate(script, cmd):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p, cwd=REPO,
                       capture_output=True, text=True, timeout=60)
    try:      # an allow says nothing; anything but a block decision is no verdict
        return json.loads(r.stdout)["decision"] if r.stdout.strip() else "allow"
    except (ValueError, KeyError, TypeError):
        return "error: " + r.stdout[:200]


KINDS = (
    ("commit", "git commit -m x", lambda c: g.git_commit(c)[0], "pre-commit-gate.sh"),
    ("merge", "gh pr merge 1 --body x", lambda c: g.gh_pr_count(c, "merge") == 1, "pre-merge-gate.sh"),
    ("create", "gh pr create --title x", lambda c: g.gh_pr(c, "create")[0], "pre-pr-gate.sh"),
    ("ref merge", "git merge x", lambda c: g.git_ref_op(c)[0], None),
)
HEADS = (B, 'X="a b" ')
TAILS = (B + " ", B + chr(9), B + "  ", " " + B + " ", B * 3 + " ", B + " ; true", B + " && true", B + " | cat", B)

print("A. every detector finds the command")
for kind, cmd, found, _ in KINDS:
    for head in HEADS:
        for tail in TAILS:
            c = head + cmd + tail
            check(found(c), "%s %r" % (kind, c))
    c = "bash -c '" + B + cmd + B + " '"
    check(found(c), "%s %r" % (kind, c))

print("B. the words are the shell's")
for text, words in (("a x" + B + " ", ["a", "x "]), ("a " + B + " ", ["a", " "]), ("a x" + B * 2 + " ", ["a", "x" + B]),
                    ("a x" + B, ["a", "x" + B]), (" a x  ", ["a", "x"]), (" ", [])):
    got = [g._tokenize(seg) for _op, seg in g.split_segments(text)]
    check(got == [words], repr(text), got)

print("C. what only prints stays data")
for kind, cmd, found, _ in KINDS:
    c = "echo " + B + cmd + B + " "
    check(not found(c), "%s %r" % (kind, c))

print("D. the gates block it")
for kind, cmd, _, script in KINDS[:3]:
    for tail in (B + " ", B + " && true"):
        c = B + cmd + tail
        got = gate(script, c)
        check(got == "block", "%s %r" % (script, c), got)

print("E. careful-guard warns about it")
for tail in (B + " ", B):
    c = B + "rm -rf /etc/x" + tail
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": c}})
    r = subprocess.run(["bash", ROOT + "/hooks/gate-scripts/careful-guard.sh"], input=p, cwd=REPO,
                       capture_output=True, text=True, timeout=60)
    check('"ask"' in r.stdout, "careful-guard.sh %r" % c, r.stdout[:200])

print("%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
