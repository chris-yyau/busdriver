#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1340 -- the env -S extractor walked one env invocation's
# options, so a -S owned by a SECOND env that the first one launches (after its
# options, assignments, `--` or redirections) was never extracted, and the
# fast-forward detector saw no merge in `env -i env -S "git merge topic"`.
# The contract:
#   - a nested env -S reads as the direct `env -S` does, in any case (A);
#   - commands without a nested env -S read as before (B);
#   - the walk stays linear, and past its hop cap a -S is refused, not missed (C).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
REPO_ROOT="$(pwd)"
LIB="$REPO_ROOT/hooks/gate-scripts/lib"
GATE_SCRIPT="$REPO_ROOT/hooks/gate-scripts/ref-ff-gate.sh"

python3 -I - "$LIB" <<'EOF' || exit 1
import sys
import time
sys.path.insert(0, sys.argv[1])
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


def ref(c):
    return g.git_ref_op(c, True)


print("=== A. a nested env -S reads as the direct env -S ===")
PAYLOADS = ['"git merge --ff-only topic"', '"git -C /r pull"', "'git merge topic'",
            '"gh pr merge 1"', '"git commit -m x"']
PREFIXES = ["env -i", "env X=1", "env --", "env -u Y", "env 2>/dev/null", "env -i env",
            "env -u env", "env -i -- X=1", "/usr/bin/env -i", "ENV -i", "env -i ENV",
            "Env X=1 /usr/bin/ENV", "command env -i", "env 2>/dev/null -i", "nohup env X=1",
            "SUDO env -i", "env -u 2>/dev/null Y", "env -i </dev/null", "env 2>\"log\" -i",
            "env 2>& 1 -i", "X=1 command env --", "TOOL=/usr/bin/env command env -i", "env 2>\"build log\" -i", "env -i>log", "env>/dev/null -i", "env -u>log Y", "env <<< input -i", "env -i 2<<< x", "env -"]
for p in PAYLOADS:
    direct = "env -S " + p
    want = (g._env_split_string_payloads(direct), ref(direct)[:3], bool(g.git_commit(direct, True)),
            bool(g.gh_pr(direct, "merge", True)))
    check(want[0], "oracle extracts  " + direct, want)
    for pre in PREFIXES:
        c = pre + " env -S " + p
        got = (g._env_split_string_payloads(c), ref(c)[:3], bool(g.git_commit(c, True)),
               bool(g.gh_pr(c, "merge", True)))
        check(got == want, "as direct  " + c, (got, want))

print("=== B. no nested env -S: read as before ===")
for c, want in (("env -i git merge topic", []), ("env -i env git merge topic", []),
                ("env X=1 printf env -S", []), ("env -S 'git status'", ["git status"]),
                ("env -i env env", []), ("env -i '>x' env -S 'git merge t'", []),
                ("env -S '2>/dev/null git status'", ["'2>/dev/null' git status"])):
    check(g._env_split_string_payloads(c) == want, "payloads  " + c,
          g._env_split_string_payloads(c))
check(ref("env -i env -S 'git status'")[0] == "", "a nested read-only command is no merge",
      ref("env -i env -S 'git status'"))
# Only the env that leads its segment launches the next one, and --help, --version and
# -0 exit without a utility: no payload is invented behind them.
for c in ("env --version env env -S 'git merge t'", "env --help env -S 'git merge t'",
          "env -0 env -S 'git merge t'", "env -i0 env -S 'git merge t'",
          "printf x env env -S 'git merge t'", "env X=1 -u x env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "no phantom  " + c, g._env_split_string_payloads(c))
# A 0 inside a value-taking option's value is that value, not -0.
check(g._env_split_string_payloads("env -u0 env -S 'git merge t'") == ["git merge t"],
      "env -u0 is unset 0", g._env_split_string_payloads("env -u0 env -S 'git merge t'"))

print("=== C. linear, and refused past the hop cap ===")
for w in ("env", "ENV"):
    c = "env " + " ".join(["-u " + w] * 3000) + " env -S 'git merge t'"
    t = time.time()
    got = g._env_split_string_payloads(c)
    check(got == ["git merge t"] and time.time() - t < 2, "3000 -u %s pairs" % w, got)
for tail in (" env -S 'git status'", " env --spl='git status'"):
    deep = " ".join(["env -i"] * 8) + tail
    check(g.REF_OP_UNRESOLVABLE in ref(deep)[2], "past the cap a -S is unresolvable" + tail, ref(deep))
for c in (" ".join(["env"] * 9) + " git status", " ".join(["env -i"] * 8) + " printf '%s' -S",
          " ".join(["env -i"] * 8) + " env -u XS printf x"):
    check(g.REF_OP_UNRESOLVABLE not in ref(c)[2] and not g._env_split_string_payloads(c),
          "past the cap without an env -S nothing is refused  " + c[-24:], ref(c))
# Behind a launcher's options or operands the env's position needs that launcher's
# arity (#1272), so no nested env is followed there, as on main.
for c in ("timeout --foreground 5 printf env env -S 'git merge t'", "sudo -u root env -i env -S 'git merge t'",
          "timeout 5 printf x env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "not followed  " + c, g._env_split_string_payloads(c))
c = " ".join(["env -i"] * 8) + " env -- -S x"
check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "past the cap, -- then -S is the utility", ref(c))
for v in ("--version", "--help", "-0"):
    c = " ".join(["env -i"] * 8) + " env %s env -S 'git merge t'" % v
    check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "past the cap, env %s exits" % v, ref(c))
# A {name} redirection leaves argv too (the ref reader refuses it on its own).
c = "env -i {log}>out env -S 'git merge t'"
check(g._env_split_string_payloads(c) == ["git merge t"], "{log}>out is a redirection", g._env_split_string_payloads(c))
c = "nohup X=1 env -i env -S 'git merge t'"
check(g._env_split_string_payloads(c) == [], "an assignment after a launcher is its utility", g._env_split_string_payloads(c))
c = " ".join(["env -i"] * 8) + " env TOOL=/usr/bin/env -S x"
check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "past the cap, TOOL=/usr/bin/env then -S is the utility", ref(c))
c = "env -u '>x' 2>\"a b\" -u Y env -S 'git merge t'"
check(g.REF_OP_UNRESOLVABLE in ref(c)[2], "no raws and neither reading resolves: refused", ref(c))
c = " ".join(["env -i"] * 8) + " env - -S x"
check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "past the cap, - then -S is the utility", ref(c))
c = "env -i env>\"build log\" -S 'git merge t'"
check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "no raws, env>\"a b\" -S: not missed", ref(c))
c = "env 2>'&' -u Y env -S 'git merge t'"
check(g._env_split_string_payloads(c) == ["git merge t"], "2>'&' is a file, not a dup", g._env_split_string_payloads(c))
for c in ('git log --stat 2>"build log"', 'env X=1 git log --stat 2>"build log"',
          'git log --grep=environment -Sneedle 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "no raws, nothing split-shaped: not refused  " + c, ref(c))
c = " ".join(["env -i"] * 8) + " env X=1 -S x"
check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "past the cap, X=1 then -S is the utility", ref(c))
# No raw spelling (an attached redirection with a quoted space): a quoted '>x' may be
# -u's value, so the reading that keeps it is walked as well.
c = "env -u '>x' 2>\"a b\" env -S 'git merge t'"
check(g._raw_tokens(c) is None and g._env_split_string_payloads(c) == ["git merge t"],
      "no raws, '>x' as -u's value", g._env_split_string_payloads(c))

print()
print("════ env-split-nested-1340 (detector): %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF

# ── D. the gate itself, end to end: a nested env -S fast-forward is refused as the
#       direct one is, and a nested read-only command is let through.
PASS=0
FAIL=0
ISO_STATE=".claude-test-1340-$"
export BUSDRIVER_STATE_DIR="$ISO_STATE"
TMPROOT=$(mktemp -d) || { echo "  FAIL  mktemp -d"; exit 1; }
trap 'rm -rf "$TMPROOT"' EXIT
REPO="$TMPROOT/repo"
# One && chain: any failed step (or a failed cd) stops the setup and fails the suite.
if ! { git init -q -b main "$REPO" >/dev/null 2>&1 \
    && git -C "$REPO" config user.email t@t && git -C "$REPO" config user.name t \
    && git -C "$REPO" config commit.gpgsign false \
    && echo base > "$REPO/f" && git -C "$REPO" add f && git -C "$REPO" commit -qm base \
    && git -C "$REPO" checkout -q -b feature \
    && echo unreviewed >> "$REPO/f" && git -C "$REPO" commit -qam unreviewed \
    && git -C "$REPO" checkout -q main; }; then
    echo "  FAIL  fixture setup"; exit 1
fi
mkdir -p "$REPO/$ISO_STATE"

# Sets V to block, allow, or bad. allow is a clean exit with no output; block is a JSON
# object whose decision is "block"; anything else (a crash, malformed output) is bad.
verdict() {
    local payload out
    payload=$(python3 -c '
import json, sys
print(json.dumps({"tool_name": "Bash", "cwd": sys.argv[1],
                  "tool_input": {"command": sys.argv[2]}}))' "$REPO" "$1")
    if ! out=$(cd "$REPO_ROOT" && printf '%s' "$payload" | bash "$GATE_SCRIPT" 2>/dev/null); then
        V=bad; return
    fi
    V=$(printf '%s' "$out" | python3 -c '
import json, sys
s = sys.stdin.read()
if not s.strip():
    print("allow")
else:
    try:
        d = json.loads(s)
    except ValueError:
        d = None
    print("block" if isinstance(d, dict) and d.get("decision") == "block" else "bad")')
}

check_gate() {  # <direct command> <nested command> <expected>
    local lo re
    verdict "$1"; lo=$V
    verdict "$2"; re=$V
    if [[ "$lo" == "$3" && "$re" == "$3" ]]; then
        printf "  ok    gate %s  %s\n" "$3" "$2"; PASS=$((PASS + 1))
    else
        printf "  FAIL  gate  %s :: direct=%s nested=%s want=%s\n" "$2" "$lo" "$re" "$3"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== D. ref-ff-gate.sh end to end ==="
check_gate 'env -S "git merge --ff-only feature"' 'env -i env -S "git merge --ff-only feature"' block
check_gate 'env -S "git merge feature"' 'env X=1 env -S "git merge feature"' block
check_gate 'env -S "git merge feature"' 'env -- ENV -S "git merge feature"' block
check_gate 'env -S "git status"' 'env -i env -S "git status"' allow
echo
echo "════ env-split-nested-1340 (gate): $PASS passed, $FAIL failed ════"
[[ "$FAIL" -eq 0 ]]
