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
import re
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


def bare(cmds):
    # Assignments hopped over on the way to a nested env lead its payload (#1340).
    return [re.sub(r"^(?:\w+=\S*\s+)+", "", c) for c in cmds]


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
        got = (bare(g._env_split_string_payloads(c)), ref(c)[:3], bool(g.git_commit(c, True)),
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

# A later env's -i or -u takes the hopped-over assignment away again.
for c in ("env GIT_DIR=/o env -i -S 'git merge f'", "env GIT_DIR=/o env -u GIT_DIR -S 'git merge f'",
          "env GIT_DIR=/o env --unset=GIT_DIR -S 'git merge f'", "env GIT_DIR=/o env --un GIT_DIR -S 'git merge f'",
          "env GIT_DIR=/o env -iuX -S 'git merge f'", "env GIT_DIR=/o env -uGIT_DIR -S 'git merge f'", "env GIT_DIR=/o env --ign -S 'git merge f'", "env GIT_DIR=/o env -S '-u GIT_DIR git merge f'",
          "env GIT_DIR=/o env -S '-i git merge f'", "env GIT_DIR=/o env -iS 'git merge f'", "env GIT_DIR=/o env - -S 'git merge f'",
          # an option before any assignment, not one itself (#1372)
          "env GIT_DIR=/o env -S '--unset=GIT_DIR git merge f'", "env GIT_DIR=/o env -S '--un=GIT_DIR git merge f'",
          "env GIT_DIR=/o env -S '--unset GIT_DIR git merge f'"):
    check(g._env_split_string_payloads(c) == ["git merge f"], "scope cleared  " + c, g._env_split_string_payloads(c))
c = "env GIT_DIR=/o env -u X -S 'git merge f'"
check(g._env_split_string_payloads(c) == ["GIT_DIR=/o git merge f"], "other -u keeps the scope", g._env_split_string_payloads(c))
# After an assignment env sets `--unset=GIT_DIR` as one too: GIT_DIR stays.
c = "env GIT_DIR=/o env -S 'A=1 --unset=GIT_DIR git merge f'"
check(any(x.startswith("GIT_DIR=") for x in g._env_split_string_payloads(c)), "--unset= after an assignment",
      g._env_split_string_payloads(c))
# No raws, redirection on the env word itself: its target is not the utility.
c = "env> \"build log\" -S 'git merge t' 2>\"error log\""
check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "env> target is not the utility", ref(c))
c = "env -u 2> \"a b\" NAME -S 'git merge t' 2>\"c d\""
check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "no raws, redirection inside -u's value", ref(c))
c = "env " + " ".join("V%d=1" % n for n in range(3000)) + " env " + " -u X" * 3000 + " -S 'git merge t'"
t = time.time()
got = g._env_split_string_payloads(c)
check(len(got) == 1 and got[0].endswith("git merge t") and time.time() - t < 2, "3000 assignments x 3000 -u stays fast", time.time() - t)
# Only shell-identifier names are carried; a dotted one would become the command word.
c = "env app.mode=dev env -S 'git merge f'"
check(g._env_split_string_payloads(c) == ["git merge f"], "dotted name not carried", g._env_split_string_payloads(c))
for c in ("env GIT_DIR=/o env -S '-u' GIT_DIR git merge f", "env GIT_DIR=/o env -S '-S \"-i\"' git merge f",
          "env GIT_DIR=/o env -S 'env -i git merge f'", "env GIT_DIR=/o env -S 'A=1 env -i git merge f'",
          "env GIT_DIR=/o env -S '-u X -- env -i git merge f'"):
    got = g._env_split_string_payloads(c)
    check(got and not any(x.startswith("GIT_DIR=") for x in got), "payload options read in full  " + c,
          g._env_split_string_payloads(c))
c = "TOOL=/usr/bin/env command env> \"build log\" -S 'git merge t' 2>\"error log\""
check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "fallback skips an assignment spelling env", ref(c))
c = "env -u> \"a b\" NAME -S 'git merge t' 2>\"c d\""
check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "no raws, -u> target NAME", ref(c))
c = "env GIT_DIR=/o env -S 'A=1 -i git merge f'"
check(any(x.startswith("GIT_DIR=") for x in g._env_split_string_payloads(c)), "-i after an assignment is the utility", g._env_split_string_payloads(c))
c = "env -i env> \"a b\" -S 'git merge t' 2>\"c d\""
check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "no raws, nested env> target", ref(c))
for c in ("env nohup env -S 'git merge t' 2>\"c d\"", "env 2>a> \"b c\" -S 'git merge t'"):
    check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "no raws, not missed  " + c, ref(c))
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
# Behind a launcher's options or operands the nested env is followed too (#1372):
# `timeout 5 env -i env -S …` hid its payload from every reader.
for pre in ("timeout 5", "timeout -s KILL 5", "flock /tmp/l", "flock -w 5 /tmp/l", "sudo -u root", "nice -n 5"):
    c = pre + " env -i env -S 'git merge t'"
    check(g._env_split_string_payloads(c) == ["git merge t"] and ref(c)[:3] == ("merge", "", ["t"]),
          "followed  " + c, (g._env_split_string_payloads(c), ref(c)))
    c = pre + " env X=1 env -S 'git commit -m x'"
    check(g.git_commit(c, True)[0], "commit seen  " + c, g.git_commit(c, True))
    c = pre + " env -i env -S 'gh pr merge 1'"
    check(g.gh_pr(c, "merge", True)[0], "merge seen  " + c, g.gh_pr(c, "merge", True))
# No raws: the walk follows it as well, rather than leaving it to the refusal.
c = "timeout 5 env -i 2>\"a b\" env -S 'git merge t'"
check(g._raw_tokens(c) is None and g._env_split_string_payloads(c) == ["git merge t"],
      "no raws, followed  " + c, g._env_split_string_payloads(c))
# The word a launcher runs ends the walk: an env that is only its argument is not followed.
for c in ("nohup printf x env env -S 'git merge t'", "nice echo env env -S 'git merge t'",
          "sudo printf env env -S 'git merge t'", "timeout --foreground 5 printf env env -S 'git merge t'",
          "timeout 5 printf x env env -S 'git merge t'", "stdbuf -oL echo env env -S 'git merge t'",
          "sudo -E echo env env -S 'git merge t'", "nice -5 echo env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "not followed  " + c, g._env_split_string_payloads(c))
# Launchers inside launchers, and option values the tables or the short form give.
for c in ("timeout 5 nice -n 5 env -i env -S 'git merge t'", "stdbuf -o L env -i env -S 'git merge t'",
          "sudo -u root -E timeout -s KILL 5 env -i env -S 'git merge t'", "nice --adjustment 5 env -i env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == ["git merge t"], "followed  " + c, g._env_split_string_payloads(c))
# A launcher's flags take no value: `command -p env` runs env.
for pre in ("command -p", "time -p", "setsid -f", "exec -a x", "exec -la x", "exec -cl", "ionice -c 2", "stdbuf -oL", "nice -5", "nice -n5", "sudo -E"):
    c = pre + " env -i env -S 'git merge t'"
    check(g._env_split_string_payloads(c) == ["git merge t"], "followed  " + c, g._env_split_string_payloads(c))
# Any two launcher prefixes in a row keep the nested payload followed.
pres = ("timeout 5", "timeout -s KILL 5", "flock -w 5 /tmp/l", "sudo -u root -E", "nice -n 5", "stdbuf -o L",
        "command -p", "nohup", "time -p", "setsid -f", "exec -a x", "ionice -c 2", "env -i", "doas -u root")
bad = [a + " " + b for a in pres for b in pres
       if g._env_split_string_payloads(a + " " + b + " env -i env -S 'git merge t'") != ["git merge t"]]
check(not bad, "every launcher pair followed", bad[:5])
# Every spelling the tables allow, in random runs: a value detached, attached or after a
# flag in a cluster, a long name whole, abbreviated or with =. The launcher still runs env,
# and with printf in env's place the words after it stay data. The words come from the
# tables, so this checks the reader against them; the tables come from the man pages.
import random
rnd = random.Random(1372)
def spell(vs, fs, vl, fl):
    pick = rnd.randrange(6)
    if pick == 0 and vs: return "-%s 7" % rnd.choice(vs)
    if pick == 1 and vs: return "-%s7" % rnd.choice(vs)
    if pick == 2 and vs and fs: return "-%s%s 7" % (rnd.choice(fs), rnd.choice(vs))
    if pick == 3 and vl:
        n = rnd.choice(vl)
        known = vl + fl + ("--help", "--version") + g._LAUNCHER_NO_RUN.get(base, ("", ()))[1]
        n = next((n[:k] for k in range(3, len(n)) if [m for m in known if m.startswith(n[:k])] == [n]), n)
        return rnd.choice(("%s 7", "%s=7")) % n
    if pick == 4 and fl: return rnd.choice(fl)
    if fs: return "-" + rnd.choice(fs)
    return ""
gen_bad = []
for base, (vs, fs, vl, fl) in sorted(g._LAUNCHER_OPTS.items()):
    fs = fs.replace("0123456789", "")
    for _ in range(60):
        opts = " ".join(o for o in (spell(vs, fs, vl, fl) for _ in range(rnd.randrange(1, 4))) if o)
        oper = "" if base == "flock" and "--fd" in opts else " /tmp/l" if base == "flock" else " 3" if base == "timeout" else ""
        pre = ("/usr/bin/time" if base == "time" else base) + (" " + opts if opts else "") + oper
        if g._env_split_string_payloads(pre + " env -i env -S 'git merge t'") != ["git merge t"]:
            gen_bad.append(pre + " env")
        if g._env_split_string_payloads(pre + " printf x env env -S 'git merge t'"):
            gen_bad.append(pre + " printf")
check(not gen_bad, "generated launcher spellings keep the utility boundary", gen_bad[:5])
# ...and with printf as the word they run, its arguments are data. (An env ahead of them is
# read by the env chain walk, which over-reads this on main as well.)
bad = [a + " " + b for a in pres for b in pres if "env" not in a + b
       and g._env_split_string_payloads(a + " " + b + " printf x env env -S 'git merge t'")]
check(not bad, "no launcher pair reads past printf", bad[:5])
for c in ("timeout --kill-a 5 3 printf env env -S 'git merge t'", "nice --5 printf env env -S 'git merge t'",
          "timeout --sig KILL 3 printf env env -S 'git merge t'", "flock --fcntl /tmp/l printf env env -S 'git merge t'",
          "nice -+5 printf env env -S 'git merge t'", "flock --fd 3 printf env env -S 'git merge t'",
          "ionice -p 5 env env -S 'git merge t'", "setsid -V env env -S 'git merge t'",
          "flock --nonblocking /tmp/l printf env env -S 'git merge t'", "flock --nonb /tmp/l printf env env -S 'git merge t'",
          "timeout -qk5 5 printf env env -S 'git merge t'", "timeout --qui 5 printf env env -S 'git merge t'",
          "/usr/bin/time -pV printf env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "not followed  " + c, g._env_split_string_payloads(c))
t = time.time()
c = " ".join(["timeout 5"] * 20000) + " env -i env -S 'git merge t'"
got = g._env_split_string_payloads(c)
check(got == ["git merge t"] and time.time() - t < 2, "20000 timeout prefixes read in linear time", (got, time.time() - t))
# A value joined to its option is one word; `command -v` runs nothing.
for c in ("timeout -k5 3 printf env env -S 'git merge t'", "flock -w5 /tmp/l printf env env -S 'git merge t'",
          "command -v env env -S 'git merge t'", "command -pV env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "not followed  " + c, g._env_split_string_payloads(c))
c = "timeout -k5 3 env -i env -S 'git merge t'"
check(g._env_split_string_payloads(c) == ["git merge t"], "followed  " + c, g._env_split_string_payloads(c))
# A long option may be abbreviated; an option the tables do not know reads on to the env.
for pre in ("nice --adj 5", "sudo --us root", "stdbuf --out L", "ionice --class 2", "ionice --classd 4",
            "sudo -C 3", "sudo -T 5 -u root", "/usr/bin/time --form x"):
    c = pre + " env -i env -S 'git merge t'"
    check(g._env_split_string_payloads(c) == ["git merge t"], "followed  " + c, g._env_split_string_payloads(c))
for c in ("nice --adj 5 printf env env -S 'git merge t'", "sudo -l env env -S 'git merge t'",
          "/usr/bin/time -l printf env env -S 'git merge t'",
          "sudo --us root printf env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "not followed  " + c, g._env_split_string_payloads(c))
for c in ("sudo -C 3 printf env env -S 'git merge t'", "sudo -bT 5 printf env env -S 'git merge t'",
          "timeout -vk5 3 printf env env -S 'git merge t'", "timeout -vk 5 3 printf env env -S 'git merge t'",
          "flock -nw5 /l printf env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == [], "not followed  " + c, g._env_split_string_payloads(c))
c = "timeout -vk 5 3 env -i env -S 'git merge t'"
check(g._env_split_string_payloads(c) == ["git merge t"], "followed  " + c, g._env_split_string_payloads(c))
# ACCEPTED OVER-READ: an option no table knows leaves the word the launcher runs unknown,
# so the words are read on to an env and the gate fails closed.
for c in ("timeout --bogus 3 printf env env -S 'git merge t'", "sudo --bogus 3 printf env env -S 'git merge t'"):
    check(g._env_split_string_payloads(c) == ["git merge t"], "over-read  " + c, g._env_split_string_payloads(c))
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
          'git log --grep=environment -Sneedle 2>"build log"', 'env git>log log -Sneedle 2>"build log"', 'env -u -Sneedle git log 2>"build log"',
          'env -uSSH_AUTH_SOCK git status 2>"build log"', 'env -CSrc git log 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "no raws, nothing split-shaped: not refused  " + c, ref(c))
# An S in an attached -u/-C value is data; an S that the cluster's first value letter is still splits.
for c in ('env -iS"git merge t" 2>"build log"', 'env -uX -iS "git merge t" 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE in ref(c)[2] or g._env_split_string_payloads(c), "no raws, a real -S: not missed  " + c, ref(c))
# An option word that may split can carry its own -S (`-u$S` with S='X -Sgit').
for c in ('env -u$S merge feature 2>"build log"', 'env --unset=$S merge feature 2>"build log"', 'env -{u,S}git merge feature 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE in ref(c)[2], "no raws, a splitting option word is refused  " + c, ref(c))
# A brace whose prefix already owns the value keeps it; env passed as data is not a start.
for c in ('env -u{HTTP_PROXY,HTTPS_PROXY} git status 2>"build log"', 'env --unset={A,S} git status 2>"build log"',
          'printf x env --format=$FMT 2>"build log"', 'printf>out env --format=$FMT 2>"build log"',
          'env -uPRICE$ git status 2>"build log"', 'env -uPID$$ git status 2>"build log"', 'env -uERROR$? git status 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "no raws, nothing can split into -S: not refused  " + c, ref(c))
c = "'if' env -i env -S 'git merge t'"
check(g._env_split_string_payloads(c) == [], "a quoted 'if' is a command name, not a keyword", g._env_split_string_payloads(c))
for c in ('> "build log" env -u$S merge feature 2>"error log"', '2> "build log" X=1 env -u$S merge feature 2>"error log"',
          'X=1> "build log" env -u$S merge feature 2>"error log"', 'timeout 5 env -u$S merge feature 2>"build log"',
          "X='>' env -u$S merge feature 2>\"build log\"", '( env -u$S merge feature 2>"build log" )',
          'time -p env -u$S merge feature 2>"build log"', 'time -p -- env -u$S merge feature 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE in ref(c)[2], "no raws, a leading redirection does not hide env  " + c, ref(c))
c = " ".join(["env -i"] * 8) + " env X=1 -S x"
check(g.REF_OP_UNRESOLVABLE not in ref(c)[2], "past the cap, X=1 then -S is the utility", ref(c))
# No raw spelling (an attached redirection with a quoted space): a quoted '>x' may be
# -u's value, so the reading that keeps it is walked as well.
c = "env -u '>x' 2>\"a b\" env -S 'git merge t'"
check(g._raw_tokens(c) is None and g._env_split_string_payloads(c) == ["git merge t"],
      "no raws, '>x' as -u's value", g._env_split_string_payloads(c))
# Assignments before a nested env still scope its payload: GIT_DIR is not dropped.
for c in ("env GIT_DIR=/o/.git env -S 'git merge f'", "env -i GIT_DIR=/o env -S 'git merge f'",
          "env GIT_DIR=/o env -S '-u Y git merge f'", "env A=1 env GIT_DIR=/o env -S 'git merge f'"):
    check(g.REF_OP_UNRESOLVABLE in ref(c)[2], "GIT_DIR kept  " + c, (g._env_split_string_payloads(c), ref(c)))
# A partly quoted nested env with an attached redirection is still followed.
c = "env -i e\"nv\">log -S 'git merge t'"
check(g._env_split_string_payloads(c) == ["git merge t"], "e\"nv\">log is env", g._env_split_string_payloads(c))
# The no-raws refusal reads only env's option positions: a utility's own -S is not env's.
for c in ('env git log -Sneedle 2>"build log"', 'env -i git log -Sneedle 2>"build log"'):
    check(g.REF_OP_UNRESOLVABLE not in ref(c)[2] and not g._env_split_string_payloads(c),
          "no raws, git's -S is not env's  " + c, ref(c))

# An escaped < or > ending a redirection's word is part of its target, not a bare
# operator: the next word stays an argument (Codex, #1372).
for c in (r"env -S 'bash -c' >build\> 'git commit -m x'", r"env -S 'bash -c' 2>build\> 'git commit -m x'"):
    check(g._env_split_string_payloads(c) == ["bash -c 'git commit -m x'"], "escaped > is the target  " + c,
          g._env_split_string_payloads(c))
c = r"env -S 'bash -c' >build\\> 'git commit -m x'"
check(g._env_split_string_payloads(c) == ["bash -c"], "an escaped backslash leaves > bare", g._env_split_string_payloads(c))
# A command-introducing keyword (if, while, !, {) does not hide the env it introduces.
for kw in ("if", "while", "until", "!", "{", "if command"):
    c = kw + " env -i env -S 'git merge t'"
    check(g._env_split_string_payloads(c) == ["git merge t"], "keyword lead  " + c, g._env_split_string_payloads(c))
    c = kw + " env -u '>x' 2>\"a b\" -u Y env -S 'git merge t'"
    check(g.REF_OP_UNRESOLVABLE in ref(c)[2], "no raws, keyword lead refused  " + c, ref(c))

print()
print("════ env-split-nested-1340 (detector): %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF

# ── D. the gate itself, end to end: a nested env -S fast-forward is refused as the
#       direct one is, and a nested read-only command is let through.
PASS=0
FAIL=0
ISO_STATE=".claude-test-1340-$$"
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
