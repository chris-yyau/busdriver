#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1351 -- the IFS-split check ref-ff-gate.sh runs restarts its env
# walk at every env word, and lexes a launcher's argv again at each one. A long run of
# either outlasted the 10 s hook timeout, and a hook killed there lets the command
# through. The contract:
#   - short commands read exactly as before (A);
#   - the walk's work is bounded, and past the bound it refuses (B);
#   - the gate answers within the hook timeout on a payload near its 64 KiB cap (C).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
REPO_ROOT="$(pwd)"
TMPROOT=$(mktemp -d) || { echo "  FAIL  mktemp -d"; exit 1; }
trap 'rm -rf "$TMPROOT"' EXIT
REPO="$TMPROOT/repo"
export BUSDRIVER_STATE_DIR=".claude-test-1351-$$"
if ! { git init -q -b main "$REPO" >/dev/null 2>&1 \
    && git -C "$REPO" config user.email t@t && git -C "$REPO" config user.name t \
    && git -C "$REPO" config commit.gpgsign false \
    && echo base > "$REPO/f" && git -C "$REPO" add f && git -C "$REPO" commit -qm base \
    && mkdir -p "$REPO/$BUSDRIVER_STATE_DIR"; }; then
    echo "  FAIL  fixture setup"; exit 1
fi

python3 -I - "$REPO_ROOT" "$REPO" <<'EOF'
import json
import subprocess
import sys
ROOT, REPO = sys.argv[1:]
sys.path.insert(0, ROOT + "/hooks/gate-scripts/lib")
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


split = g._any_git_c_may_ifs_split

print("=== A. short commands read exactly as before ===")
for c, want in (
        ("env X=$D git branch", True),
        ("env A=1 git branch", False),
        ("env -u env -u env git log", False),
        ("env -u git X=$D git log", True),
        ("git log -- env X=$D", False),
        ("env git log -- env X=$D", False),
        ("env -u git git log -- env X=$D", False),
        ("X=/git env Y=$D git log", True),
        ("timeout 5 env X=$D git log", True),
        ('env bash -c "git -c $C log"', True),
        ('env bash -c "git log"', False),
        # Nested deeper than one walk follows: found by restarting at the inner env.
        ("env " * 9 + "X=$D git branch", True),
        ("timeout 5 env " * 9 + "X=$D git branch", True),
        ("env -S env " * 9 + "X=$D git branch", True),
        ("env " * 9 + "A=1 git branch", False),
        # Long, but cheap to walk.
        ("env " + "A=1 " * 5000 + "git log", False),
        ("env " + "-u env " * 260 + "git log", False)):
    check(split(c) is want, "%-5s %s" % (want, c[:60]), split(c))

print("=== B. the walk refuses once its budget is spent ===")
real, walked = g._env_argv_may_ifs_split, []


def counting(toks, *a, **k):
    walked.append(sum(map(len, toks)))
    return real(toks, *a, **k)


# Each shape is harmless, so only the budget can refuse it.
SHAPES = (
    ("option pairs", "env " + "-u env " * 8500 + "git status"),
    ("nested env", "env " * 15000 + "git status"),
    ("launchers", "timeout 5 env " * 4200 + "git status"),
    ("padded raws", "env timeout 5 " * 80 + "git log x" + "''" * 28000),
    ("split strings", "env -S env " * 1500 + "git status"),
    ("many segments", ("env " + "-u env " * 400 + "git status; ") * 20),
    ("scripts", "env " + "-u env " * 50 + 'bash -c "' + "env A=1 git log; " * 2400 + '"'),
    ("script words", "env " * 40 + "bash -c x " + "x " * 20000 + "; env git status"),
)
# Read by helpers the budget does not cover, so these have to be linear on their own.
LINEAR = (
    ("interpreters in -S", "env -S '" + "bash " * 11000 + "'; git status"),
    ("env -S in -S", "env -S '" + "env -S " * 5000 + "'; git status"),
)
# A re-cased word adds readings of the same segment, and they share the budget (#1358).
RECASED = tuple((name + ", re-cased", c.replace("env", "ENV").replace("git", "GIT"))
                for name, c in SHAPES)
g._env_argv_may_ifs_split = counting
try:
    for name, c in SHAPES + RECASED:
        del walked[:]
        got = split(c)
        # One call may overshoot by its own argv, never by more than the payload cap.
        check(sum(walked) <= g._ENV_WALK_MAX_CHARS + 2 * 65536, "bounded   " + name,
              sum(walked))
        if not name.startswith("script words"):    # no git runs in the segment that is cut short
            check(got is True, "refused   " + name, got)
finally:
    g._env_argv_may_ifs_split = real
for word in ("env ", "ENV "):
    check(split("printf x " + word * 15000) is False, "no git: not refused past the budget  " + word)

# The gate reads one command in three passes; they share one expansion (#1408).
expand, calls = g._shell_payloads, []
g._shell_payloads = lambda c: calls.append(c) or expand(c)
try:
    c = "env -S 'env -S git log' ; git zz once"
    g._all_chunks(c)
    once = len(calls)
    g.git_ref_op(c, True)
    g._alias_scope_exec_override(g._all_chunks(c))
    split(c)
finally:
    g._shell_payloads = expand
check(once and len(calls) == once, "three passes expand the command once", (once, len(calls)))
for read in (g._tokenize, g._raw_tokens, g._all_chunks):
    read("git log one").append("x")
    check("x" not in read("git log one"), "a caller cannot change the cached " + read.__name__)
check(g._raw_tokens("git 'un") is None, "an unreadable segment stays None")

print("=== C. ref-ff-gate.sh answers inside the hook timeout ===")


# The gate also blocks when its parser raises, so a block counts only with one of these.
REFUSALS = ("names a git word the gate must resolve as a possible merge/pull alias",
            "resolves to neither a git command nor a git alias",
            # Nested past what the walk reads, as `env -S` in `env -S` is (#1508).
            "more than six levels deep")


def gate(cmd):
    """block, allow, or killed: a hook past its timeout decides nothing."""
    payload = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    assert len(payload) < 65536, "past the gate's own payload cap"
    try:
        p = subprocess.run(["/bin/bash", ROOT + "/hooks/gate-scripts/ref-ff-gate.sh"],
                           input=payload, capture_output=True, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        return "killed"
    if p.returncode:
        return "bad"
    if not p.stdout.strip():
        return "allow"
    d = json.loads(p.stdout)
    if d.get("decision") == "block" and not any(r in d["reason"] for r in REFUSALS):
        return "blocked for another reason: " + d["reason"]
    return d.get("decision")


# Only a decision reached after the walk refuses these two: the IFS-split check itself,
# and the lookup of a git word that may be an alias for merge.
check(gate("env A=1 git status") == "allow", "allow  env A=1 git status")
for tail in ("git -c $CFG log", "git zz topic"):
    got = gate(tail)
    check(got == "block", "block  " + tail, got)
    for name, c in SHAPES + LINEAR:
        got = gate(c.rstrip("; ") + "; " + tail)
        check(got == "block", "block  %s, then %s" % (name, tail), got)

print()
print("════ env-walk-budget-1351: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
