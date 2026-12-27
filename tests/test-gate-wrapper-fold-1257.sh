#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1257 -- the launcher walk shared by the commit, PR-create,
# PR-merge and design gates matched its wrapper names case-sensitively, but macOS APFS
# runs ENV, SUDO and TIMEOUT as env, sudo and timeout, so a re-cased wrapper hid the
# command behind it. The contract, as in #1247 and #1284:
#   - a re-cased wrapper gets the verdict its lowercase spelling gets (sections A, B);
#   - a bash builtin with no program of that name stays exact: EXEC is not exec (C);
#   - a lowercase command with uppercase text elsewhere reads as before (section D);
#   - when the exact and folded first matches differ, the gates block (section E).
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


def spellings(pre):
    # The re-cased spellings of the launcher word at the start of `pre`.
    word, _, rest = pre.partition(" ")
    rest = " " + rest if rest else ""
    mixed = "".join(c.upper() if i % 2 else c for i, c in enumerate(word))
    return [s + rest for s in (word.upper(), word.title(), mixed, "/usr/bin/" + word.upper())]


def readings(c):
    return (g.git_commit(c, True), g.gh_pr(c, "merge", True), g.gh_pr(c, "create", True),
            g.gh_pr_count(c, "merge"), g.gh_pr_repo_override(c, "merge"),
            g.gh_pr_auto_merge(c, "merge"), list(g.write_anchors(c)))


print("=== A. detectors: a re-cased wrapper reads as the lowercase one ===")
WRAPPERS = ["env", "env -i", "sudo", "sudo -n", "sudo -u u", "doas", "nohup", "nice -n 5",
            "command", "time", "stdbuf -o0", "setsid", "timeout 5", "flock /tmp/l",
            "ionice -c3", "gtimeout 5", "caffeinate -i", "chronic", "unbuffer -p", "arch -arm64",
            "setpriv --nnp", "chpst -v", "eatmydata", "xvfb-run -a", "dbus-run-session --", "systemd-run --user",
            "uv run", "poetry run", "bundle exec", "direnv exec .", "mise exec --", "npx"]
SHAPES = ["{W} git commit -m x", "{W} git -C /r commit --amend -m x", "{W} gh pr merge 1",
          "{W} gh pr create --fill", "{W} gh pr merge 1 -R o/r", "{W} gh pr merge 1 --auto",
          "{W} GH_REPO=o/r gh pr merge 1", "{W} tee /r/f", "{W} printf x > /r/f",
          "{W} git -C /r push", "{W} bash -c 'git commit -m x'",
          "sudo -u u {W} gh pr merge 1", "X=1 {W} git -C /r commit -m x"]
for shape in SHAPES:
    for pre in WRAPPERS:
        if (pre.startswith("ionice") or pre.split()[0] in g._LISTED_WRAPPERS) and shape in ("{W} tee /r/f", "{W} git -C /r push"):
            continue    # the write-anchor walk does not know these in lowercase either
        if pre.split()[0] in g._LISTED_WRAPPERS and "{W} GH_REPO=" in shape:
            continue    # `caffeinate X=1 gh` runs a program named X=1
        low = shape.replace("{W}", pre)
        want = readings(low)
        # The lowercase oracle must itself see something, or two misses compare equal.
        check(want[0][0] or want[1][0] or want[2][0] or want[6], "oracle detects  " + low, want)
        for v in spellings(pre):
            c = shape.replace("{W}", v)
            got = readings(c)
            check(got == want, "same verdict  " + c, (got, want))

print("=== B. gates: a re-cased wrapper gets the lowercase verdict ===")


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


for gate, low, why in (
        ("pre-commit-gate.sh", "git commit -m x", "Code review required before committing"),
        ("pre-pr-gate.sh", "gh pr create --fill", "Code review required before creating a PR"),
        ("pre-merge-gate.sh", "gh pr merge 1 --squash",
         "Pre-merge gate: pr-grind has not declared this PR clean")):
    for pre in ("sudo -n", "env A=1", "timeout 5", "nice -n 5"):
        want = decision(gate, pre + " " + low)
        # timeout's operand leaves the merge's repo unresolvable: a different block.
        # The create gets the same block since #1405.
        check(want.startswith("block: " + why.split(":")[0])
              or (pre == "timeout 5" and want.startswith("block: Pre-PR gate: gh pr create carries")),
              "%s blocks  %s %s" % (gate, pre, low), want)
        for v in spellings(pre):
            got = decision(gate, v + " " + low)
            check(got == want, "%s  %s %s" % (gate, v, low), "%s, lowercase %s" % (got, want))

print("=== C. a builtin with no program stays exact ===")
# bash runs `exec` and `builtin` only in lowercase; EXEC is an unknown command, so the
# command behind it never runs and main's reading stands.
for c in ("EXEC git commit -m x", "BUILTIN git commit -m x", "Exec gh pr merge 1"):
    check(not g.git_commit(c)[0] and not g.gh_pr(c, "merge")[0], "not a launcher  " + c,
          (g.git_commit(c), g.gh_pr(c, "merge")))

# APFS folds the long s and the st ligature too; a path spelling a builtin is a program.
for low, c in (("sudo git commit -m x", "\u017fudo git commit -m x"),
               ("sudo gh pr merge 1", "\u017fUDO gh pr merge 1"),
               ("stdbuf -o0 tee /r/f", "\ufb05dbuf -o0 tee /r/f"),
               ("/x/exec tee /r/f", "/x/EXEC tee /r/f"),
               ("env -S 'gh pr merge 1'", "ENV -S 'gh pr merge 1'"),
               ("sudo git commit -m sussdo", "\u017fudo git commit -m su\u00dfdo")):
    check(readings(c) == readings(low) and readings(low) != readings("true"),
          "same verdict  " + ascii(c), (readings(c), readings(low)))

# A lowercase option value spelled like the target is #1272 (independent of case);
# no reading may cost `sudo -n tee /r/git` its anchor or invent a payload.
check(list(g.write_anchors("sudo -n tee /r/git")) == ["/r/git"], "anchor  sudo -n tee /r/git",
      list(g.write_anchors("sudo -n tee /r/git")))

# A re-cased option value ahead of the real env does not hide its -S payload.
for c in ("sudo -u ENV env -S 'gh pr merge 1'", "SUDO -u BASH bash -c 'gh pr merge 1'",
          "timeout 5 ENV -S 'gh pr merge 1'", "TIMEOUT 5 ENV -S 'gh pr merge 1'",
          "ENV -u ENV env -S 'gh pr merge 1'", "find . -exec ENV -S 'gh pr merge 1' \\;",
          # An inert ENV -S argument does not hide a later real env (Codex, #1332).
          "find . -maxdepth 0 -exec printf %s ENV -S '-S -S -S -S -S -S' \\; "
          "-exec env -S 'gh pr merge 1' \\;"):
    check(g.gh_pr(c, "merge")[0], "payload  " + c, g.gh_pr(c, "merge"))
# An env -S reached only through another env is a gap in every spelling (#1340): a
# re-cased spelling reads exactly as its lower-case one, no less and no more.
for c in ("sudo -u ENV ENV -S 'gh pr merge 1'", "sudo -u ENV -g ENV ENV -S 'gh pr merge 1'",
          "env -i ENV -S 'gh pr merge 1'", " ".join(["ENV"] * 12) + " -S 'gh pr merge 1'",
          "ENV nice ENV -S 'gh pr merge 1'", "sudo -u ENV -u X ENV -S 'gh pr merge 1'",
          "env X=1 ENV -S 'gh pr merge 1'", "sudo -u ENV -g staff ENV -S 'gh pr merge 1'",
          "env -- X=1 ENV -S 'gh pr merge 1'", "env </dev/null ENV -S 'gh pr merge 1'",
          "env 2>/dev/null ENV -S 'gh pr merge 1'",
          "env -u </dev/null NAME ENV -S 'gh pr merge 1'",
          "sudo -u ENV </dev/null -P ENV -S 'gh pr merge 1'",
          "env -i find . -exec ENV -S 'gh pr merge 1' \\;",
          " ".join(["ENV -S env"] * 6) + " ENV -S 'gh pr merge 1'"):
    low = c.replace("ENV", "env")
    check(readings(c) == readings(low), "as lowercase  " + c, (readings(c), readings(low)))
# A run of re-cased env words: a start inside an earlier -S payload's arguments is read
# with that payload, not again from every start at every level, C(n, 6) (Codex, #1332).
c = "printf '%s' " + "ENV -S echo " * 12 + "; git commit -m x"
k = len(g._all_chunks(c))
check(k <= 12 and g.git_commit(c)[0], "bounded  ENV -S x12", k)
if k <= 12:    # unbounded, a long run would hang the suite instead of failing it
    calls, walk = [0], g._command_argv
    def counted(*a, **kw):
        calls[0] += 1
        return walk(*a, **kw)
    g._command_argv = counted
    work = []
    for n in (20, 400):    # not near 12: that command was expanded above, and six levels of it are cached
        calls[0] = 0
        c = "printf '%s' " + "ENV -S echo " * n + "; git commit -m x"
        check(g.git_commit(c)[0], "bounded  ENV -S x%d" % n)
        work.append(calls[0])
    g._command_argv = walk
    check(work[1] == work[0], "same walks for 20 and 400 starts", work)
# Two starts a segment, the exact env and the first in any case: alternating spellings
# stay bounded as well (at most two readings a level, six levels).
for n in (10, 80):    # 80 only once 10 is bounded, so a regression fails, not hangs
    k = len(g._all_chunks("printf x " + "ENV -S echo env -S echo " * n + "; gh pr merge 1"))
    check(k <= 64, "bounded  alternating x%d" % n, k)
    if k > 64:
        break
# A utility's ENV argument is not a launcher, as a lowercase one is not.
for c in ("env -i printf ENV -S 'gh pr merge 1'", "env printf x env -S 'gh pr merge 1'",
          "env " + "-u ENV " * 50 + "printf x",
          "ENV --split-string='printf %s' env env -S 'gh pr merge 1'",
          "ENV --version env env -S 'gh pr merge 1'", "ENV --help env env -S 'gh pr merge 1'",
          "ENV X=1 -u x env env -S 'gh pr merge 1'", "ENV -0 env env -S 'gh pr merge 1'"):
    check(not g.gh_pr(c, "merge")[0], "no phantom  " + c, g.gh_pr(c, "merge"))
check(g.git_commit("sudo -n GIT commit -m x")[0], "still the command  sudo -n GIT commit -m x")
# Only the launcher re-cased: the launcher-only reading keeps a username spelled GIT or
# TEE as sudo's value, as the lowercase launcher does.
for c in ("SUDO -u GIT git commit -m x", "SUDO -u GIT git -C /r commit -m x",
          "SUDO -u TEE tee /r/f", "SUDO -u GH gh pr merge 1", "ENV -u GIT git commit -m x"):
    low = c.split(" ", 1)[0].lower() + " " + c.split(" ", 1)[1]
    check(readings(c) == readings(low) and readings(low) != readings("true"),
          "same verdict  " + c, (readings(c), readings(low)))
for c in ("sudo -n TEE /r/git",):
    low = c.replace("TEE", "tee")
    check(readings(c)[1:] == readings(low)[1:] and readings(c)[6] == readings(low)[6],
          "no phantom, no lost anchor  " + c, (readings(c), readings(low)))

# A wrapped cd is seen on the untrusted channel as its lowercase spelling is.
for c in ("SUDO cd /x; git commit -m x", "ENV cd /x; gh pr merge 1"):
    low = c.split(" ", 1)[0].lower() + " " + c.split(" ", 1)[1]
    check(g.git_commit(c, True) == g.git_commit(low, True)
          and g.gh_pr(c, "merge", True) == g.gh_pr(low, "merge", True), "untrusted cd  " + c,
          (g.git_commit(c, True), g.git_commit(low, True)))

print("=== D. lowercase commands with uppercase text read as before ===")
for c, want in (('git -C /a commit -m "Env Sudo"; git -C /a commit', (True, '/a', False, '')),
                ('git commit -m "Timeout Nice"', (True, '', False, ''))):
    check(g.git_commit(c, True) == want, "text only  " + c, g.git_commit(c, True))
check(g.gh_pr_count('gh pr merge 1 --body "SUDO gh pr merge 2"', "merge") == 1,
      "one invocation  body text")
# A re-cased launcher turns on the folded reading; lowercase text does not.
for seg, want in (("git status", 1), ("SUDO git commit", 3), ('S"UDO" git commit', 3),
                  ("env git commit", 1), ("\u017fudo git commit", 3), ("\ufb05dbuf git commit", 3),
                  ("GIT commit", 2), ("/usr/bin/SUDO git commit", 3),
                  ('git commit -m "ENVIRONMENT SUDOERS"', 1)):
    check(len(g._case_readings(seg, "git")) == want, "readings %d  %s" % (want, seg))

print("=== E. the exact and folded first matches never pick a target on their own ===")
for c in ("SUDO git -C /a commit; git -C /b commit", "ENV git -C /a commit || git -C /b commit"):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got[0] and got[3] == g._TORN_SCOPE, "unresolvable  " + c, got)
c = "cd /a && SUDO gh pr merge 2 && gh pr merge 3"
got = g.gh_pr(c, "merge", with_untrusted_cd=True)
check(got[0] and got[3] == g._TORN_SCOPE, "unresolvable  " + c, got)

print()
print("════ gate-wrapper-fold-1257: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF