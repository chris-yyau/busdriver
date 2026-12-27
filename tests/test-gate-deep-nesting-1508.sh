#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1508 -- a git or gh command nested more than six levels deep was past what
# the gates read, and pre-commit, pre-PR and ref-ff let it through. The contract:
#   - each of the three gates blocks a command whose reading stopped at the depth bound, with its
#     own message, however the levels are made: $(...), bash -c, eval, or only once decoded (A);
#   - six levels block as before, and a shallow command is allowed as before (B);
#   - the detectors report the stop only to a caller that asks, from the walk they made (C).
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
import json, shlex, subprocess, sys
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
        d = json.loads(r.stdout) if r.stdout.strip() else {"decision": "allow"}
        return d["decision"] + (" #1508" if "#1508" in d.get("reason", "") else "")
    except (ValueError, KeyError, TypeError):
        return "error: " + r.stdout[:200]


def subst(c, n):
    return "echo $(" * n + c + ")" * n


def bash_c(c, n):
    for _ in range(n):
        c = "bash -c " + shlex.quote(c)
    return c


def evals(c, n):
    for _ in range(n):
        c = "eval " + shlex.quote(c)
    return c


def decoded(c, n):
    # Plain text until bash decodes the $'...' word: each level is a \x24( there.
    return "bash -c $'" + "echo \\x24(" * n + c + ")" * n + "'"


GATES = (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
         ("ref-ff-gate.sh", "git merge main"))

print("=== A. a command past the depth bound is blocked, with its own message ===")
for script, run in GATES:
    for make, depths in ((subst, (7, 8, 12)), (decoded, (7, 8, 12)), (bash_c, (7, 8)), (evals, (7, 8))):
        for n in depths:
            c = make(run, n)
            got = hook(script, c)
            check(got == "block #1508", "%s %s %d levels" % (script, make.__name__, n), got)
    # Deeper than the bound beside a shallow command: the shallow one is no proof of the rest.
    c = "echo $(echo ok); " + subst(run, 9)
    check(hook(script, c) == "block #1508", "%s: beside a shallow command" % script, hook(script, c))

print("=== B. what was read before is read as before ===")
for script, run in GATES:
    got = hook(script, subst(run, 6))
    check(got == "block", "%s 6 levels blocks for its old reason" % script, got)
    for c in ("echo $(date)", "git status", subst("date", 5)):
        got = hook(script, c)
        check(got == "allow", "%s allows %r" % (script, c), got)
# Each gate reads only a command that names what it looks for, so deep text without it stays
# allowed: ref-ff-gate.sh looks for git (#1314).
for script in ("pre-commit-gate.sh", "pre-pr-gate.sh", "ref-ff-gate.sh"):
    got = hook(script, subst("date", 9))
    check(got == "allow", "%s: deep text naming no command of its own" % script, got)
# ref-ff refuses any git command it cannot read to the end: an alias may be a merge.
got = hook("ref-ff-gate.sh", subst("git status", 9))
check(got == "block #1508", "ref-ff-gate.sh: deep text naming git, with no merge", got)

print("=== C. the detectors report the stop only when asked, from the walk they made ===")
# What must hold at every depth: the command is found, or the stop is reported. A $'...' payload is
# also read one level deeper than it sits, so the decoded chain reports the stop two levels sooner.
DETECT = (("git_commit", "git commit -m x", lambda c, t: g.git_commit(c, True, truncated=t)),
          ("gh_pr create", "gh pr create --fill", lambda c, t: g.gh_pr(c, "create", True, truncated=t)),
          ("git_ref_op", "git merge main", lambda c, t: g.git_ref_op(c, True, truncated=t)))
for name, run, fn in DETECT:
    for n in range(10):
        for make in (subst, decoded):
            t = []
            try:
                got = fn(make(run, n), t)
            except TypeError as e:
                got, t = e, None
            found = t is not None and bool(got[0])
            check(t is not None and (found or t), "%s %s %d levels: found or reported" % (name, make.__name__, n), t)
            if make is subst or n < 5:
                check(t is not None and bool(t) == (n > 6), "%s %s %d levels: stop reported only past the bound"
                      % (name, make.__name__, n), t)
            check(t is None or got == fn(make(run, n), None),
                  "%s %s %d levels: the same answer as without asking" % (name, make.__name__, n), got)

real, calls = g._split_inert_heredocs, []


def counted(*a, **k):
    calls.append(1)
    return real(*a, **k)


g._split_inert_heredocs = counted
LONG = "\n".join(subst("git commit -m x %d" % i, 7) for i in range(40))
g.git_commit(LONG, True)
alone = len(calls)
del calls[:]
try:
    g.git_commit(LONG + " ", True, truncated=[])
    g.extraction_truncated(LONG + " ")
except TypeError as e:
    calls = None
g._split_inert_heredocs = real
check(calls is not None and 0 < len(calls) <= alone, "asking costs no second walk",
      "detectors do not take a collector" if calls is None else "%d calls, %d without asking" % (len(calls), alone))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
