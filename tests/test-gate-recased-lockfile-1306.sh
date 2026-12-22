#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1306 -- #1247 folds interpreter names, but the #641 successor
# check behind a wrapper operand stayed exact. So in `flock eval BASH -c '<s>'` the
# lockfile `eval` looked like the command word, BASH after it was not read as bash, and
# the payload (a commit, a PR create or merge) went unseen; `flock eval bash -c` was caught.
# The contract:
#   - a re-cased lockfile/interpreter pair reads as its lowercase spelling (section A);
#   - the fix is an ADDED reading: every payload main reads is still read, so
#     `timeout 5 BASH EVAL -c` keeps main's verdict, and a call with a second payload
#     reads as its lowercase spelling (section B);
#   - the commit, PR-create and PR-merge gates block the re-cased pair (section C).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1

REPO=""
trap 'rm -rf ${REPO:+"$REPO"}' EXIT
REPO="$(mktemp -d)" || REPO=""
[[ -n "$REPO" && -d "$REPO" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$REPO" init -q || { echo "  FAIL  git init"; exit 1; }
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
    || { echo "  FAIL  initial commit"; exit 1; }
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir .claude"; exit 1; }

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


def reading(c):
    return (g.git_commit(c, True), g.gh_pr(c, "merge", True), g.gh_pr(c, "create", True),
            g.gh_pr_count(c, "merge"))


print("=== A. a re-cased lockfile/interpreter pair reads as its lowercase spelling ===")
PAYLOADS = ["'git commit -m x'", "'git -C /a commit --amend -m x'", "'gh pr merge 1 --squash'",
            "'gh pr create --fill'"]
for wrap in ("flock %s %s -c %s", "flock -w 1 %s %s -c %s", "nice flock %s %s -c %s"):
    for lock in ("eval", "EVAL", "Eval"):
        for interp in ("BASH", "Bash", "SH", "/bin/BASH"):
            for p in PAYLOADS:
                c = wrap % (lock, interp, p)
                low = wrap % (lock.lower(), interp.lower(), p)
                want = reading(low)
                # The lowercase oracle must itself detect, or two misses compare equal.
                check(want[0][0] or want[1][0] or want[2][0], "oracle detects  " + low, want)
                check(reading(c) == want, "as lowercase  " + c, (reading(c), want))

print("=== B. main's readings are kept ===")
# BASH runs the script EVAL here, but main reads a commit and the added reading takes
# nothing away.
c = "timeout 5 BASH EVAL -c 'git commit -m x'"
check(g.git_commit(c, True) == (True, '', False, ''), "main's verdict  " + c, g.git_commit(c, True))
# EVAL is no program (APFS has no /usr/bin/eval), so nothing runs, as main reads it.
for c in ("flock l EVAL 'git commit -m x'", "timeout 5 EVAL 'git commit -m x'"):
    check(not g.git_commit(c)[0], "no commit  " + c, g.git_commit(c))
# A second payload in the same call: the reading is the lowercase spelling's, scope and
# amend flag included (the amend flag only ever allows a lone message-only amend).
for c in ("flock EVAL BASH -c 'git commit -m x'; bash -c 'git commit --amend -m y'",
          "flock EVAL BASH -c 'git commit --amend -m x'; bash -c 'git commit -m y'",
          "flock eval BASH -c 'git -C /a commit'; git -C /b commit",
          "flock EVAL SH -c 'gh pr merge 1'; gh pr merge 2"):
    low = c.replace("EVAL", "eval").replace("BASH", "bash").replace("SH", "sh")
    check(reading(c) == reading(low), "as lowercase  " + c, (reading(c), reading(low)))
c = "flock EVAL SH -c 'gh pr merge 1'; gh pr merge 2"
check(g.gh_pr_count(c, "merge") == 2, "counts both merges  " + c, g.gh_pr_count(c, "merge"))


def decision(gate, cmd):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    try:
        r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, gate)], input=p,
                           cwd=REPO, capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return "error:timeout"
    if r.returncode != 0:
        return "error:exit %d" % r.returncode
    out = r.stdout.strip()
    if not out:
        return "allow"
    try:
        d = json.JSONDecoder().raw_decode(out)[0]
    except ValueError:
        return "error:unparsed"
    return "%s: %s" % (d.get("decision") or "allow", (d.get("reason") or "").split(".")[0])


print("=== C. the gates block the re-cased pair, as they block its lowercase spelling ===")
# A wrapper ahead of gh hides where a repository selector would sit (#1405), so the PR
# gates give that reason for the lowercase spelling too.
for gate, p in (("pre-commit-gate.sh", "'git commit -m x'"),
                ("pre-pr-gate.sh", "'gh pr create --fill'"),
                ("pre-merge-gate.sh", "'gh pr merge 1 --squash'")):
    want = decision(gate, "flock eval bash -c " + p)
    check(want.startswith("block: "), "%s blocks  flock eval bash -c %s" % (gate, p), want)
    for c in ("flock eval BASH -c " + p, "flock EVAL Bash -c " + p):
        got = decision(gate, c)
        check(got == want, "%s  %s" % (gate, c), got)

print()
print("════ gate-recased-lockfile-1306: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
