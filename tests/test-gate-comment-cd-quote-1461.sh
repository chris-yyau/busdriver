#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1461 -- a quote in a comment on the cd line (cd /repo # it's) ran on
# as a string into the cd target, so git_commit, gh_pr and git_ref_op raised "CR/LF in cd
# target" and every gate refused the command with "failed to parse". The contract:
#   A. each reader reads its own command as it does without the quote (# its);
#   B. the error still stands when the reading without comments raises too (a real newline
#      in a quoted cd target) or finds nothing;
#   C. each gate gives the same verdict with the quote as without it.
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
g=(git -C "$REPO" -c user.email=t@t -c user.name=t)
if ! { git init -q -b main "$REPO" && "${g[@]}" commit -q --allow-empty -m init \
        && "${g[@]}" checkout -q -b feature && "${g[@]}" commit -q --allow-empty -m ahead \
        && "${g[@]}" checkout -q main && echo x >"$REPO/a.py" && "${g[@]}" add a.py; }; then
    echo "  FAIL  fixture repository"; exit 1
fi

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import json, subprocess, sys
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


def read(fn, cmd):
    try:
        return fn(cmd)
    except ValueError as e:
        return "raised: %s" % e


READERS = {
    "git commit -m 'fix'": lambda c: g.git_commit(c, with_untrusted_cd=True),
    "gh pr create --fill": lambda c: g.gh_pr(c, "create", with_untrusted_cd=True),
    "gh pr merge 5": lambda c: g.gh_pr(c, "merge", with_untrusted_cd=True),
    "git merge --ff-only feature": lambda c: g.git_ref_op(c, with_untrusted_cd=True),
}

print("=== A. each reader reads its command as it does without the quote ===")
for line, fn in READERS.items():
    want = read(fn, "cd %s # its\n%s" % (REPO, line))
    got = read(fn, "cd %s # it's\n%s" % (REPO, line))
    check(got == want and not str(want).startswith("raised"), line, "%r != %r" % (got, want))

print("=== B. the error stands when the reading without comments cannot help ===")
for label, cmd in (("newline in a quoted cd target", 'cd "%s\nx" # it\'s\ngit commit -m y' % REPO),
                   ("nothing for this reader", "cd %s # it's\nls" % REPO)):
    got = read(READERS["git commit -m 'fix'"], cmd)
    check(str(got).startswith("raised"), label, repr(got))

print("=== C. each gate gives the same verdict with the quote ===")
for script, line in (("pre-commit-gate.sh", "git commit -m 'fix'"),
                     ("pre-pr-gate.sh", "gh pr create --fill"),
                     ("pre-merge-gate.sh", "gh pr merge 5"),
                     ("ref-ff-gate.sh", "git merge --ff-only feature")):
    out = []
    for comment in ("# its", "# it's"):
        p = json.dumps({"tool_name": "Bash", "cwd": REPO,
                        "tool_input": {"command": "cd %s %s\n%s" % (REPO, comment, line)}})
        r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p,
                           cwd=REPO, capture_output=True, text=True, timeout=60)
        out.append((r.returncode, r.stdout))
    # Every command here needs something the fixture lacks, so each reading must be a block:
    # a crash (no decision) on both sides would otherwise compare equal.
    decided = all(rc == 0 and '"block"' in so for rc, so in out)
    check(decided and out[0] == out[1] and "failed to parse" not in out[1][1], script,
          "without: %r / with: %r" % (out[0][1][:160], out[1][1][:160]))
    if script == "ref-ff-gate.sh":       # a fast-forward of main is still refused
        check("FAST-FORWARD" in out[1][1], script + " blocks it",
              out[1][1][:200])

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
