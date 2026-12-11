#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1390 -- a launcher between an env and a nested env -S
# (`env timeout 5 env -S 'git merge t'`) hid the split string: the #1340 walk followed
# a nested env only when it was the utility itself, and the fallback for commands with
# no raw spelling stopped at the launcher's operand.
# The contract:
#   - an env -S behind env + launcher reads as the direct env -S does (A);
#   - commands with no env -S behind the launcher read as before (B);
#   - without a raw spelling the launcher's words are read past, and a word that may
#     expand there is refused, never read as data (C).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
REPO_ROOT="$(pwd)"
LIB="$REPO_ROOT/hooks/gate-scripts/lib"
GATE_SCRIPT="$REPO_ROOT/hooks/gate-scripts/ref-ff-gate.sh"

python3 -I - "$LIB" <<'EOF' || exit 1
import re
import sys
sys.path.insert(0, sys.argv[1])
import gitcmd_detect as g
PASS = FAIL = 0
UNRES = ("merge", "", [g.REF_OP_UNRESOLVABLE])


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def read(c):
    payloads = [re.sub(r"^(?:\w+=\S*\s+)+", "", p) for p in g._env_split_string_payloads(c)]
    return (payloads, g.git_ref_op(c, True)[:3], g.git_commit(c, True)[0],
            g.gh_pr(c, "merge", True)[0])


print("=== A. env + launcher + env -S reads as the direct env -S ===")
PAYLOADS = ["'git merge t'", '"git merge --ff-only t"', '"git commit -m x"', '"gh pr merge 1"']
PREFIXES = ["env timeout 5", "env -u Y timeout 5", "env -i timeout -s TERM 5", "env X=1 nice -n 5",
            "env flock /tmp/l", "env -i nohup", "env -i sudo -u root", "ENV TIMEOUT 5",
            "env 2>/dev/null timeout 5", "env timeout 5 X=1", "env -i nice env -i"]
for p in PAYLOADS:
    want = read("env -S " + p)
    for pre in PREFIXES:
        c = pre + " env -S " + p
        check(read(c) == want, "as direct  " + c, (read(c), want))

# A launcher option's own value spelled env is not the env it runs (#1272 tables).
for c in ("env sudo -p env -u root env -S 'git merge t'", "env -i sudo -p env env -S 'git merge t'",
          "env sudo -p -u env -S 'git merge t'", "env nice sudo -p env -g staff env -S 'git merge t'",
          # An option word is no command, whatever its basename.
          "env sudo --prompt=/bin/nice -p env -g staff env -S 'git merge t'",
          "env sudo --prompt=/usr/bin/env -g staff env -S 'git merge t'"):
    check(g.git_ref_op(c, True)[:3] == ("merge", "", ["t"]), "past the option value  " + c,
          g.git_ref_op(c, True)[:3])
# A launcher operand spelled env (a lock file) walks on into the launcher after it.
for c in ("env flock env timeout 5 env -S 'git merge t'", "env flock -w 5 env nice -n 5 env -S 'git merge t'",
          "env flock '$LOCK' env -S 'git merge t'"):
    check(g.git_ref_op(c, True)[:3] == ("merge", "", ["t"]), "lock file  " + c, g.git_ref_op(c, True)[:3])
# Past the hop cap a launcher in the rest of the chain is refused, never missed.
deep = "env " + "nice env " * 8 + "-S 'git merge t'"
check(g.git_ref_op(deep, True)[:3] in (UNRES, ("merge", "", ["t"])), "deep chain  " + deep,
      g.git_ref_op(deep, True)[:3])

# Linear past the hop cap: a long env run ending in a launcher stays cheap.
import time
for n in (200, 800):
    c = "env " * n + "nice true"
    t0 = time.process_time()
    g.git_ref_op(c, True)
    check(time.process_time() - t0 < 5, "linear  %d envs then nice" % n, time.process_time() - t0)

print("=== B. nothing split behind the launcher: read as before ===")
for c, want in (("env timeout 5 git merge t", ("merge", "", ["t"])),
                ("env timeout 5 git status", ("", "", [])),
                ("env -i timeout 5 env -S 'git status'", ("", "", [])),
                ("env --help timeout 5 env -S 'git merge t'", ("", "", [])),
                ("env timeout 5 env git merge t", ("merge", "", ["t"])),
                ('env timeout "$T" env git status', ("", "", [])),
                ("env flock '$LOCK' env git status", ("", "", [])),
                ("env flock lock\\$HOME env git status", ("", "", [])),
                ("env " * 8 + "printf '%s' nice", ("", "", [])),
                ("env " * 8 + "nice git status --short", ("", "", [])),
                ('env -i timeout "$T" env -S "git merge t"', ("merge", "", ["t"])),
                # A default holding @ is one word, not "$@".
                ('env flock "${LOCK:-build@host}" env git status', ("", "", [])),
                ('env -i flock "${L:-a@b}" env -S "git merge t"', ("merge", "", ["t"]))):
    check(g.git_ref_op(c, True)[:3] == want, "ref  " + c, g.git_ref_op(c, True)[:3])

print("=== C. no raw spelling: the launcher's words are read past ===")
for c in ("env -u '>x' 2>\"a b\" -u Y timeout 5 env -S 'git merge t'",
          "env 2>\"a b\" timeout 5 env -S 'git merge t'",
          "env 2>\"a b\" nice -$X merge t",
          "env 2>\"a b\" timeout 5 env -u$S merge t",
          "env nice -$X env -S 'git merge t'", "env -i timeout $T env -S 'git merge t'",
          "env nice -n{5,6} env -S 'git merge t'",
          # An unquoted expansion may itself carry the split (T='5 env -S git merge x'):
          # refused even when the env after it reads nothing (fail-closed by design).
          "env timeout $T env git status", 'env nice "$@" env -S "git status"',
          'env nice "${@}" env -S "git status"', 'env nice "${@:1}" env -S "git status"',
          'env nice "${!p@}" env -S "git status"', 'env nice "${!y}" env -S "git status"',
          'env -i flock "${!x}" env -S "git status"',
          'env timeout "${args[@]}" env -S "git status"',
          # A launcher option's value spelled env is read past, as on the raw path.
          "env -u '>x' 2>\"a b\" sudo -p env -g staff env -S 'git merge t'",
          "env -u '>x' 2>\"a b\" sudo --prompt=/bin/nice -p env -g staff env -S 'git merge t'",
          "env -u '>x' 2>\"a b\" sudo --prompt=/usr/bin/env -g staff env -S 'git merge t'"):
    check(g.git_ref_op(c, True)[:3] in (UNRES, ("merge", "", ["t"])), "merge seen  " + c,
          g.git_ref_op(c, True)[:3])
for c in ("env -u '>x' 2>\"a b\" timeout 5 printf ok", "env -i 2>\"a b\" timeout 5 git status",
          "env -u '>x' 2>\"a b\" sudo -p env -g staff git status"):
    check(g.git_ref_op(c, True)[:3] == ("", "", []), "no merge  " + c, g.git_ref_op(c, True)[:3])
# A refused launcher word still leaves the nested payload to the commit and PR scanners.
for pre in ('env flock "${!x}"', "env nice -$X", 'env nice "$@"'):
    c = pre + " env -S 'git commit -m x'"
    check(g.git_commit(c, True)[0], "commit seen  " + c, g.git_commit(c, True))
    c = pre + " env -S 'gh pr merge 1'"
    check(g.gh_pr(c, "merge", True)[0], "pr merge seen  " + c, g.gh_pr(c, "merge", True))

print()
print("════ launcher-nested-env-1390 (detector): %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF

# ── D. the gate itself, end to end: a nested env -S fast-forward is refused as the
#       direct one is, and a nested read-only command is let through.
PASS=0
FAIL=0
ISO_STATE=".claude-test-1390-$$"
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

# Sets V to block, allow, or bad, and R to the block reason. allow is a clean exit with no
# output; block is a JSON object whose decision is "block" and whose reason is not a
# fail-closed error (ERR trap, parser failure: "precaution"); anything else is bad.
verdict() {
    local payload out
    payload=$(python3 -c '
import json, sys
print(json.dumps({"tool_name": "Bash", "cwd": sys.argv[1],
                  "tool_input": {"command": sys.argv[2]}}))' "$REPO" "$1")
    R=
    if ! out=$(cd "$REPO_ROOT" && printf '%s' "$payload" | bash "$GATE_SCRIPT" 2>/dev/null); then
        V=bad; return
    fi
    R=$(printf '%s' "$out" | python3 -c '
import json, sys
try:
    print(json.loads(sys.stdin.read()).get("reason", ""))
except (ValueError, AttributeError):
    pass')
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
    r = d.get("reason") if isinstance(d, dict) else None
    ok = isinstance(d, dict) and d.get("decision") == "block" and isinstance(r, str) and r.strip()
    print("block" if ok and "precaution" not in r.lower() else "bad")')
}

check_gate() {  # <direct command> <nested command> <expected> [<text the block reason holds>]
    local lo re lr
    verdict "$1"; lo=$V; lr=$R
    verdict "$2"; re=$V
    # A nested block must be refused for the reason the direct one is, and that reason
    # must be the merge check's own (not an unrelated configuration block).
    if [[ "$lo" == "$3" && "$re" == "$3" && "$lr" == "$R" && "$R" == *"${4:-}"* ]]; then
        printf "  ok    gate %s  %s\n" "$3" "$2"; PASS=$((PASS + 1))
    else
        printf "  FAIL  gate  %s :: direct=%s nested=%s want=%s\n" "$2" "$lo" "$re" "$3"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== D. ref-ff-gate.sh end to end ==="
check_gate 'env -S "git merge --ff-only feature"' 'env timeout 5 env -S "git merge --ff-only feature"' block 'ALONGSIDE a merge/pull'
check_gate 'env -S "git merge feature"' 'env -u Y nice -n 5 env -S "git merge feature"' block 'ALONGSIDE a merge/pull'
check_gate 'env -S "git status"' 'env timeout 5 env -S "git status"' allow
echo
echo "════ launcher-nested-env-1390 (gate): $PASS passed, $FAIL failed ════"
[[ "$FAIL" -eq 0 ]]
