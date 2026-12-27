#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1326 -- the fast-forward detector (git_ref_op, read by
# ref-ff-gate.sh) matched the git word and its launchers case-sensitively, but macOS
# APFS runs GIT, SUDO and ENV as git, sudo and env, so a re-cased spelling moved a
# protected branch unseen. The contract, as in #1284 and #1257:
#   - a re-cased spelling gets the verdict its lowercase spelling gets (A, C);
#   - a lowercase command reads exactly as before (B);
#   - when two readings of one segment both match but disagree, the scope is torn (D).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
REPO_ROOT="$(pwd)"
LIB="$REPO_ROOT/hooks/gate-scripts/lib"
GATE_SCRIPT="$REPO_ROOT/hooks/gate-scripts/ref-ff-gate.sh"

python3 -I - "$LIB" <<'EOF' || exit 1
import sys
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


def spellings(word):
    mixed = "".join(c.upper() if i % 2 else c for i, c in enumerate(word))
    return [word.upper(), word.title(), mixed, "/usr/bin/" + word.upper()]


def ref(c):
    return g.git_ref_op(c, True)


def sees(r):
    return bool(r[0] or g.REF_OP_UNRESOLVABLE in r[2] or r[6])


print("=== A. a re-cased git or launcher reads as the lowercase one ===")
LAUNCHERS = ["env", "env -i", "sudo", "sudo -n", "doas", "nohup", "nice -n 5", "command",
             "time", "stdbuf -o0", "setsid", "timeout 5", "flock /tmp/l", "ionice -c3",
             "gtimeout 5", "caffeinate -i", "chronic", "unbuffer -p", "arch -arm64",
             "setpriv --nnp", "chpst -v", "eatmydata", "xvfb-run -a", "dbus-run-session --", "systemd-run --user",
             "uv run", "poetry run", "bundle exec", "direnv exec .", "mise exec --", "npx"]
SHAPES = ["{L} git merge --ff-only topic", "{L} git -C /r merge topic", "{L} git pull",
          "{L} git -C /r pull origin main", "cd /a && {L} git merge topic",
          "{L} git zz topic", "{L} GIT_DIR=/x git merge topic"]
for shape in SHAPES:
    for pre in LAUNCHERS:
        if pre.split()[0] in g._LISTED_WRAPPERS and "{L} GIT_DIR=" in shape:
            continue    # `caffeinate X=1 git` runs a program named X=1
        low = shape.replace("{L}", pre)
        want = ref(low)
        check(sees(want), "oracle sees  " + low, want)
        word, _, rest = pre.partition(" ")
        for w in spellings(word):
            c = shape.replace("{L}", (w + " " + rest).strip())
            check(ref(c) == want, "as lowercase  " + c, (ref(c), want))
for shape in ("git merge --ff-only topic", "git -C /r merge topic", "git pull origin main",
              "cd /a && git merge topic", "git zz topic", "sudo git merge topic",
              "git merge HEAD && git merge topic"):
    want = ref(shape)
    for w in spellings("git"):
        c = shape.replace("git", w)
        check(ref(c) == want, "as lowercase  " + c, (ref(c), want))

print("=== B. lowercase commands read exactly as before ===")
for c, want in (("git merge --ff-only topic",
                 ("merge", "", ["topic", g.REF_OP_FF_PREFIX + "--ff-only"], "", 1, False, [])),
                ("git status", ("", "", [], "", 0, False, [])),
                ('git commit -m "GIT merge topic"', ("", "", [], "", 0, False, ["commit"])),
                ("echo GIT merge topic", ("", "", [], "", 0, False, []))):
    check(ref(c) == want, "unchanged  " + c, ref(c))
# One reading per segment unless a git or launcher word is re-cased.
for seg, n in (("git merge topic", 1), ("GIT merge topic", 2), ("SUDO git merge topic", 3)):
    check(len(g._case_readings(seg, "git")) == n, "readings %d  %s" % (n, seg))

print("=== C. identity wrappers stay unresolvable in any case ===")
for c in ("sudo git merge topic", "SUDO git merge topic", "SETPRIV --no-new-privs git merge t",
          "Runuser -u u -- git merge t"):
    got = ref(c)
    check(got[0] == "merge" and got[2] == [g.REF_OP_UNRESOLVABLE], "unresolvable  " + c, got)
check(ref("SUDO git commit -m x")[0] == "", "a re-cased sudo commit is no merge",
      ref("SUDO git commit -m x"))
# Any prefix word whose name is an identity wrapper reads as the lowercase one does,
# over-block included (an assignment value or lockfile named sudo).
for c in ("ARTIFACT=/tmp/{} git merge topic", "flock /tmp/{} git merge topic"):
    check(ref(c.format("SUDO")) == ref(c.format("sudo")), "as lowercase  " + c.format("SUDO"),
          (ref(c.format("SUDO")), ref(c.format("sudo"))))
# A git-shaped word after a wrapper option is never skipped as the option's value, in
# any case: `env -u -u GIT merge` runs GIT, since the second -u is the first one's value.
for c in ("env -u {} git status", "env -u -u {} merge topic", "sudo -n {} git status"):
    check(ref(c.format("GIT")) == ref(c.format("git")), "as lowercase  " + c.format("GIT"),
          (ref(c.format("GIT")), ref(c.format("git"))))
check(sees(ref("env -u -u GIT merge topic")), "env -u -u GIT merge is seen",
      ref("env -u -u GIT merge topic"))

print("=== D. the IFS-split refusal reads a re-cased git or launcher as lowercase ===")
for shape in ("{G} -c $CFG log", "{G} --git-dir=$D log", "{G} -C$D log", "{E} GIT_DIR=$D {G} log",
              "{E} -u X GIT_DIR=$D {G} branch", '{E} -S "GIT_DIR=$D {G} log"',
              "timeout 5 {E} X=$D {G} log", 'bash -c "{G} -c $CFG log"', "sudo {G} -c $CFG log"):
    low = shape.format(G="git", E="env")
    check(g._any_git_c_may_ifs_split(low), "oracle refuses  " + low)
    for gw in ["git"] + spellings("git"):
        for ew in ["env"] + spellings("env"):
            c = shape.format(G=gw, E=ew)
            check(g._any_git_c_may_ifs_split(c), "refused  " + c)
for c in ("GIT log -c $CFG", "GIT -c x.y=1 log", 'GIT -c "$CFG" log'):
    check(not g._any_git_c_may_ifs_split(c), "not split  " + c)
# Many env words read as they do in lowercase (#1358): only the walk's budget refuses (#1351).
many = "env " + " ".join(["-u {E}"] * 260) + " {X}{G} log"
for ew, gw in (("env", "git"), ("ENV", "git"), ("env", "GIT"), ("ENV", "GIT")):
    check(not g._any_git_c_may_ifs_split(many.format(E=ew, G=gw, X="")),
          "260 env words, not split  %s %s" % (ew, gw))
    check(g._any_git_c_may_ifs_split(many.format(E=ew, G=gw, X="GIT_DIR=$D ")),
          "260 env words, refused  %s GIT_DIR=$D %s" % (ew, gw))
    text = "printf '%s ' " + gw + (" " + ew) * 257
    check(not g._any_git_c_may_ifs_split(text), "text only  %s, 257 %s" % (gw, ew))

print("=== E. two readings that disagree tear the scope ===")
real = g._ref_op_seg


def fake(seg, op, fold, *a):
    return ("merge", "/a" if fold is False else "/b", ["x"], "", False)


g._ref_op_seg = fake
try:
    got = list(g._iter_ref_op("SUDO git merge x", True))
finally:
    g._ref_op_seg = real
check(got == [("merge", "", [g.REF_OP_UNRESOLVABLE], g._TORN_SCOPE, False)], "torn", got)


def agree(seg, op, fold, *a):
    return ("merge", "/a", ["x"], "", fold is False)


g._ref_op_seg = agree
try:
    got = list(g._iter_ref_op("SUDO git merge x", True))
finally:
    g._ref_op_seg = real
check(got == [("merge", "/a", ["x"], "", False)], "authoritative only if every reading is", got)

print()
print("════ ref-op-fold-1326 (detector): %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF

# ── F. the gate itself, end to end: a re-cased fast-forward is refused as the
#       lowercase one is, and a re-cased read-only command is let through.
PASS=0
FAIL=0
ISO_STATE=".claude-test-1326-$$"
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

check_gate() {  # <lowercase command> <re-cased command> <expected>
    local lo re
    verdict "$1"; lo=$V
    verdict "$2"; re=$V
    if [[ "$lo" == "$3" && "$re" == "$3" ]]; then
        printf "  ok    gate %s  %s\n" "$3" "$2"; PASS=$((PASS + 1))
    else
        printf "  FAIL  gate  %s :: lowercase=%s re-cased=%s want=%s\n" "$2" "$lo" "$re" "$3"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== F. ref-ff-gate.sh end to end ==="
check_gate "git merge --ff-only feature" "GIT merge --ff-only feature" block
check_gate "git merge feature" "Git merge feature" block
check_gate "sudo git merge feature" "SUDO git merge feature" block
check_gate "env git merge feature" "ENV git merge feature" block
check_gate "timeout 5 git merge feature" "TIMEOUT 5 git merge feature" block
check_gate "git status" "GIT status" allow
check_gate "git log --oneline -1" "/usr/bin/GIT log --oneline -1" allow

echo
echo "════ ref-op-fold-1326 (gate): $PASS passed, $FAIL failed ════"
[[ "$FAIL" -eq 0 ]]
