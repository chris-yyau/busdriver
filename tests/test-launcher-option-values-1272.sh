#!/usr/bin/env bash
# #1272: a launcher option that takes its value as the next word (`env -u NAME`,
# `sudo -u USER`, ...) does not make that value the command when a target follows.
# `sudo -u git git -C /r clean -fd` lost its write anchor and `sudo -u git git commit`
# was not a commit, because the walk stopped on the user name `git`.
#
# Usage: bash tests/test-launcher-option-values-1272.sh   (exit 0 all pass, 1 any fail)
set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.."
LIB_DIR="${LIB_DIR_1272:-$(pwd)/hooks/gate-scripts/lib}"

PYTHONPATH="$LIB_DIR" python3 - <<'PY'
import time
import gitcmd_detect as g

fails = 0
passes = 0


def check(label, got, exp):
    global fails, passes
    if got == exp:
        passes += 1
        print("  ok    " + label)
    else:
        fails += 1
        print("  FAIL  %s: expected %r, got %r" % (label, exp, got))


def anchors(cmd):
    st = {}
    return sorted(set(g.write_anchors(cmd, status=st))), bool(st.get("incomplete"))


def commit(cmd):
    return bool(g.git_commit(cmd)[0])


# The value of a detached-value option is not the command when the command follows it.
for cmd in ("sudo -u git git -C /r clean -fd", "env -u git -i git -C /r clean -fd",
            "env -u git git -C /r clean -fd", "sudo -n -u git -E git -C /r clean -fd",
            "sudo --user git git -C /r clean -fd", "doas -u git git -C /r clean -fd",
            "SUDO -u git git -C /r clean -fd", "env -u /usr/bin/git git -C /r clean -fd"):
    check("anchor /r: " + cmd, "/r" in anchors(cmd)[0], True)
for cmd in ("sudo -u git git commit", "env -u git -i git commit", "sudo -n -u git -E git commit",
            "doas -u git git commit", "SUDO -u git git commit", "env -u git >/dev/null git commit",
            "sudo -u git -g git git commit", "env -u git -u FOO git commit", "sudo -nu git git commit",
            "env -C git -i git commit", "env -u git >\"build&test.log\" git commit",
            "env -u >/dev/null git git commit", "sudo -u 2>/dev/null git git commit",
            "sudo -u git --preserve-env=PATH git commit", "env -u git >/dev/null git commit -m 'a b'",
            "sudo -u >/dev/null git git commit -m \"x\"", "env -u git >x git commit -m '>x'",
            "env -u git >\"/dev/null\" git commit", "sudo -u root env -u git git commit",
            "env -u git -- git commit", "sudo -u git -- git commit", "sudo -u git env -u FOO git commit",
            "sudo -u git /usr//bin/env -u FOO git commit", "sudo -u git '/opt/my apps/env' -u FOO git commit",
            "doas -u git /opt/r=1/bin/env -u FOO git commit", "sudo -u git /opt/r=1/bin/env -u FOO git commit",
            "sudo -u git -- -tools/env -u FOO git commit", "env A-B=/tmp/env env -u git git commit",
            "env -u git -i -- git commit", "sudo -u git A=1 git commit", "env -u git A=1 git commit",
            "env -u git -i A=1 git commit", "env -u git A-B=/tmp/sudo C-D=1 git commit",
            "sudo --login-class staff -u git git commit", "sudo --auth-type x -u git git commit",
            "sudo -u git A=1 -E git commit", "sudo -u git A=/x/env -u git git commit",
            # #1376: a launcher after a flag that takes no value, an assignment-shaped value,
            # env's `-X=1` after `--`, a quoted file with a space, and sudo's `-h HOST`
            "env -u git -i env git commit", "sudo -u git -p A=B git commit",
            "env -u git -- -X=1 git commit", "env -u git >\"a b\" git commit",
            "sudo -h host -u git git commit", "sudo -h git git commit"):
    check("commit: " + cmd, commit(cmd), True)
for cmd in ("sudo -u gh gh pr merge 1", "env -u gh gh pr merge 1"):
    check("merge: " + cmd, bool(g.gh_pr(cmd, "merge")[0]), True)

# No launcher word follows the value: the old reading stands, fail-closed.
for cmd in ("env -u git commit", "sudo -u git commit", "env -u git -i commit"):
    check("kept: " + cmd, commit(cmd), True)
# Write anchors keep the old reading too: `env -u tee git git -C /r` can run a git alias.
check("anchor kept: env -u tee git git -C /r clean -fd",
      "/r" in anchors("env -u tee git git -C /r clean -fd")[0], True)

# Anything the option tables cannot vouch for between the launcher and the command keeps
# the old reading, which here is no commit: unknown or attached options, a launcher or an
# assignment where they cannot say what it is, and modes that run no command (litmus
# findings on #1272).
for cmd in ("doas -L -u git git commit", "env -u git nice -n git git commit",
            "env -i echo -u git git commit", "sudo -l -u git git commit", "sudo -lu git git commit",
            "env -u git -S echo git commit", "env -Su git git commit", "env -S git git commit",
            "env -u git -i echo git commit", "env -u git timeout 5 echo git commit",
            "sudo --help -u git git commit", "env --help -u git git commit", "env --vers -u git git commit",
            "env -0 -u git git commit", "doas -C git git commit", "doas -u git -Cconf git commit",
            "env -u git flock /tmp/git commit -m hi", "env -u git -uFOO echo git commit",
            "env -u git env --ignore-environment=yes git commit", "sudo -u git -p A=B echo git commit",
            "env -u git X=1 -i git commit", "doas -u git A=1 git commit",
            "env -u git -u -u echo git commit", "env -u git --preserve-env=PATH git commit",
            "env -i echo env -u git git commit", "env -u git '>x' git commit",
            "env -u '>x' git git commit", "env -u git - -i git commit",
            "builtin env -u git git commit", "doas -s -u git git commit",
            "sudo -U git git commit", "sudo --other-user git git commit",
            "sudo -i -s -u git git commit", "sudo -is -u git git commit",
            "env -u git '-Sprintf %s /tmp/env' git commit", "env -u git A-B=/tmp/env -u FOO git commit",
            "sudo --login -s -u git git commit", "sudo -A -S -u git git commit",
            "env -u git -i -- -i git commit", "env -u git --unknown=/tmp/env git commit", "sudo -C git git commit",
            "sudo -T git git commit", "sudo --close-from git git commit",
            "sudo -u git -- A=1 git commit", "sudo -u git =value git commit", "env -u git =value git commit"):
    check("not a commit: " + cmd, commit(cmd), False)
# The shell runs `commit` here, with `git` as a file or a here-string. Read without the redirection
# (#1362) it is `env -u git commit`, which stays a commit (fail-closed).
# ACCEPTED OVER-BLOCK (#1376): env refuses to unset `A=1` and runs nothing, but a value is
# read as a value whatever its shape, so the commit after it is reported.
check("over-block, fail-closed: env -u git -u A=1 git commit", commit("env -u git -u A=1 git commit"), True)
for cmd in ("env -u git <<< git commit", "env -u git >out< git commit", "env -u git > out< git commit"):
    check("a commit, fail-closed: " + cmd, commit(cmd), True)

# A target-shaped value reads like an ordinary one when only known options follow.
for w, o in (("env", "-u"), ("env", "-C"), ("sudo", "-u"), ("sudo", "--user"), ("sudo", "-g"), ("doas", "-u")):
    for v in ("git", "/usr/bin/git", "GIT"):
        for tail in ("git commit -m x", ">/dev/null git commit", "-u FOO git commit"):
            plain, shaped = "%s %s FOO %s" % (w, o, tail), "%s %s %s %s" % (w, o, v, tail)
            check("same commit: " + shaped, commit(shaped), commit(plain))
        plain, shaped = "%s %s FOO git -C /r clean -fd" % (w, o), "%s %s %s git -C /r clean -fd" % (w, o, v)
        check("same anchor: " + shaped, "/r" in anchors(shaped)[0], "/r" in anchors(plain)[0])


# A launcher in the value table but missing from the flag table reads its options, not a crash.
_saved = g._NO_VALUE_OPTS.pop("doas")
try:
    check("no flag table: doas -nu", (g._takes_detached_value("doas", "-nu"), g._option_known("doas", "-u"),
                                      g._option_known("doas", "-n")), (False, True, False))
    check("no flag table: commit", commit("doas -u git git commit"), True)
finally:
    g._NO_VALUE_OPTS["doas"] = _saved


# Linear: a run of options and values is walked at most twice, so 8x the options cost about 8x.
def cost(n, unit="-u git "):
    cmd = "sudo " + unit * n + "git commit -m x"
    best = None
    for _ in range(3):
        t = time.process_time()   # CPU time: scheduler noise on a loaded runner does not count
        g.git_commit(cmd)
        d = time.process_time() - t
        best = d if best is None or d < best else best
    return best


small, large = cost(1000), cost(8000)
check("linear: 8x the options cost %.1fx (quadratic is ~64x)" % (large / max(small, 1e-6)),
      large < 24 * small + 0.05, True)
small, large = cost(1000, "-u >/dev/null git "), cost(8000, "-u >/dev/null git ")
check("linear: 8x the redirections cost %.1fx (quadratic is ~64x)" % (large / max(small, 1e-6)),
      large < 24 * small + 0.05, True)

print("\n════ launcher-option-values-1272: %d passed, %d failed ════" % (passes, fails))
raise SystemExit(1 if fails else 0)
PY
