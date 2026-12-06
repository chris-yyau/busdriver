#!/usr/bin/env python3
"""Spelling-invariance property for the gate classifiers.

  classifier-invariants.py [LIBDIR]

INVARIANT. If bash runs command C, then every spelling S that bash reassembles into C must
be detected whenever C is. A detected -> not-detected flip is a bypass: the gate never sees
the write, the commit, the PR. The reverse flip (allowed -> detected) is an over-block, which
fails closed, so it is not checked here.

The detectors, each one a gate's trigger:
  file_mod  cmdword.is_file_mod                pre-implementation gate
  commit    gitcmd_detect.git_commit(c)[0]     litmus pre-commit gate
  create    gitcmd_detect.gh_pr(c,"create")[0] litmus pre-PR gate
  merge     gitcmd_detect.gh_pr(c,"merge")[0]  pr-grind pre-merge gate

A second arm sends the single-transform respellings of the git/gh seeds that bash reads as
the seed AND the classifier detects through the real hook, because a hook can drop a command
before its classifier runs (#1255): whatever the classifier detects, the hook must block.
(Classifier misses are the first arm's findings; the hook is not asked about them.)

The spellings are generated, not hand-written: every seed x every word transform x every
context wrapper, plus pairs of word transforms. The oracle is bash, not a second copy of the
classifier's beliefs: bash expands each respelled word list, and only lists bash reads as the
seed's words are kept. A pair that bash reads differently (a quote nested in a quote is
literal) is dropped and counted; a single transform that does is a fixture bug and fails. Same approach as test-careful-guard-differential.sh, which does this
for the careful guard.

KNOWN lists classes of counterexample already filed as issues, each with its case count
pinned with a digest of the cases. They are reported, not failed, while the pin holds; any
change to that set fails, so the list cannot go stale or absorb a regression. Anything
outside KNOWN that flips fails.

Exit 1 on any FAIL line: a new bypass, any change to a pinned set (a partial fix too, until
it is re-pinned), a broken seed or transform, or a hook arm that cannot run. Exit 0 iff nothing failed (see below).
"""
import hashlib
import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile

LIB = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", "..", "hooks", "gate-scripts", "lib")
sys.path.insert(0, LIB)
import cmdword  # noqa: E402
import gitcmd_detect as g  # noqa: E402

DETECT = {
    "file_mod": lambda c: bool(cmdword.is_file_mod(c)),
    "commit": lambda c: bool(g.git_commit(c)[0]),
    "create": lambda c: bool(g.gh_pr(c, "create")[0]),
    "merge": lambda c: bool(g.gh_pr(c, "merge")[0]),
}

# (detector, command). Words are space-separated; none needs quoting.
SEEDS = [
    ("file_mod", "sed -i s/a/b/ src/f"),
    ("file_mod", "tee src/f"),
    ("file_mod", "cp a src/f"),
    ("file_mod", "mv a src/f"),
    ("file_mod", "rm -rf src"),
    ("file_mod", "dd of=src/f"),
    ("commit", "git commit -m x"),
    ("commit", "git commit --amend --no-edit"),
    ("create", "gh pr create --fill"),
    ("merge", "gh pr merge 5 --squash"),
]

SQ, DQ, BS, BT = chr(39), chr(34), chr(92), chr(96)
EMPTY_PARAM = "$" "{EMPTY}"

# Word transforms. Each splices after the first character, so the word stays one word.
#   dq/sq        adjacent quoted and unquoted text is one word
#   empty_dq/sq  an empty quoted string adds nothing to the word
#   backslash    a backslash before an ordinary character is removed
#   param        an unset parameter expands to nothing (EMPTY is unset below)
#   posparam     with no positional arguments, $@ expands to nothing
#   bt/subst     a substitution of "true" expands to the empty string
#   ansic        $'\xHH' is the character HH
#   contin       a backslash-newline is removed before the line is split into words
WORD = {
    "dq": lambda w: w[0] + DQ + w[1:] + DQ,
    "sq": lambda w: w[0] + SQ + w[1:] + SQ,
    "empty_dq": lambda w: w[0] + DQ + DQ + w[1:],
    "empty_sq": lambda w: w[0] + SQ + SQ + w[1:],
    "backslash": lambda w: w[0] + BS + w[1:],
    "param": lambda w: w[0] + EMPTY_PARAM + w[1:],
    "posparam": lambda w: w[0] + "$@" + w[1:],
    "bt": lambda w: w[0] + BT + "true" + BT + w[1:],
    "subst": lambda w: w[0] + "$(true)" + w[1:],
    "ansic": lambda w: "$" + SQ + BS + "x%02x" % ord(w[0]) + SQ + w[1:],
    "contin": lambda w: w[0] + BS + "\n" + w[1:],
}

# Context wrappers: bash still runs the command, in this shell or a child.
CTX = {
    "plain": "%s",
    "and": "true && %s",
    "or": "false || %s",
    "semi": "true; %s",
    "after": "%s; true",
    "newline": "true\n%s",
    "pipe_in": "true | %s",
    "pipe_out": "%s | cat",
    "bg": "%s &",
    "subshell": "(%s)",
    "group": "{ %s; }",
    "if": "if true; then %s; fi",
    "comment": "%s # note",
    "comment_apos": "%s # it" + SQ + "s",
    "command": "command %s",
    "env": "env %s",
    "time": "time %s",
    "dollar_subst": ": $(%s)",
    "dq_subst": ": " + DQ + "$(%s)" + DQ,
    "backtick": ": " + BT + "%s" + BT,
    # Shapes from fixed bugs: text around the command that a reader once misquoted.
    "esc_dollar_1048": "echo " + DQ + BS + "$" + DQ + "; %s; echo " + DQ + BS + "$" + DQ,
    "ansic_quote_1043": "printf %%s $" + SQ + "it" + BS + SQ + "s" + SQ + " && %s && echo " + BS + SQ,
    "ansic_comment_1043": "printf %%s $" + SQ + "it" + BS + SQ + "s" + SQ + " && %s # it" + SQ + "s",
}


def _sq(s):
    return SQ + s.replace(SQ, SQ + BS + SQ + SQ) + SQ


# Wrappers that hand the command to a new shell as one quoted argument. Not "sh -c": where
# sh is dash it has no $'...', so an ansic respelling is a different command there.
STRING_CTX = {
    "bash_c": lambda s: "bash -c " + _sq(s),
    "eval": lambda s: "eval " + _sq(s),
}

# Counterexamples already filed: (detector, names) -> (issue, pin). A failing case matches an
# entry when every name is a word transform it used or the context it ran in. The pin is
# "<cases>:<digest of their labels>", so any change to the set of misses in a class fails: a
# new miss, a swap, or a partial fix (re-pin it, or delete the entry once it reaches 0).
# For every respelling, whether the plain contexts and the backtick context try it (bash
# must read it as the seed there). Pinned: a transform change that loses coverage must not
# pass quietly.
COVERAGE = "163746:0fe2aa88e14c"

KNOWN_SPEC = [
    # #1251: an expansion in the command or subcommand word.
    ("#1251", "commit", ["ansic"], "5240:8f6d0cfba393"), ("#1251", "commit", ["bt"], "5244:8ef191aed346"),
    ("#1251", "commit", ["param"], "5436:098845a08d9d"), ("#1251", "commit", ["posparam"], "5436:15068fea0072"),
    ("#1251", "commit", ["subst"], "5436:72e89cc9fcbd"),
    ("#1251", "create", ["ansic"], "3242:86c103cfa7ef"), ("#1251", "create", ["bt"], "3174:3b6b78ca8c00"),
    ("#1251", "create", ["param"], "3291:cc213671a9ae"), ("#1251", "create", ["posparam"], "3291:4bec4742519a"),
    ("#1251", "create", ["subst"], "3291:e6c8dce973f0"),
    ("#1251", "merge", ["ansic"], "3242:ad2cc3844563"), ("#1251", "merge", ["bt"], "3174:9961f8838258"),
    ("#1251", "merge", ["param"], "3291:2c30285b555b"), ("#1251", "merge", ["posparam"], "3291:b5166b34d4a4"),
    ("#1251", "merge", ["subst"], "3291:f3096361b0f3"),
    # #1252: an apostrophe in a trailing comment hides a respelled git/gh word.
    ("#1252", "commit", ["comment_apos"], "1364:003e518300a5"), ("#1252", "create", ["comment_apos"], "826:295ea8326c09"),
    ("#1252", "merge", ["comment_apos"], "826:333954b77b32"),
    ("#1252", "commit", ["ansic_comment_1043"], "1364:ee3ca456afd5"), ("#1252", "create", ["ansic_comment_1043"], "826:1eefcf473e9d"),
    ("#1252", "merge", ["ansic_comment_1043"], "826:f94b3294a725"),
    # #1253: cmdword, an ANSI-C + continuation command word after an escaped quote in $'...'.
    ("#1253", "file_mod", ["ansic", "contin", "ansic_quote_1043"], "6:bb1a04054c04"),
    ("#1253", "file_mod", ["ansic", "contin", "ansic_comment_1043"], "6:793ac6ab0315"),
    # #1254: cmdword, an expansion inside sed's -i option.
    ("#1254", "file_mod", ["bt@1"], "630:7181f302ac81", "sed -i s/a/b/ src/f"),
    ("#1254", "file_mod", ["param@1"], "658:6e51145a2be4", "sed -i s/a/b/ src/f"),
    ("#1254", "file_mod", ["posparam@1"], "658:336500e81247", "sed -i s/a/b/ src/f"),
    ("#1254", "file_mod", ["subst@1"], "658:28f0761ffcb8", "sed -i s/a/b/ src/f"),
]
KNOWN = {(d, frozenset(n)): (issue, pin, seed) for issue, d, n, pin, *only in KNOWN_SPEC
         for seed in [only[0] if only else ""]}


def _transformable(w):
    # Options and operands too: "-i" and "of=src/f" are what makes sed and dd a write.
    return len(w) > 1 and (w[0].isalpha() or w[0] == "-") and all(c.isalnum() or c in "/._=-" for c in w)


def spellings():
    """Yield (detector, seed, words, [(label, respelling)]) per seed: candidates only."""
    for det, seed in SEEDS:
        words = seed.split(" ")
        idx = [i for i, w in enumerate(words) if _transformable(w)]
        respelled = [("seed", seed)]
        for i in idx:
            for tn, t in WORD.items():
                respelled.append(("%s@%d" % (tn, i), " ".join(words[:i] + [t(words[i])] + words[i + 1:])))
        # Pairs of word transforms: on two different words, or nested in one word.
        for i in idx:
            for j in idx:
                for an, a in WORD.items():
                    for bn, b in WORD.items():
                        # Two words: one order (the other yields the same text). One word:
                        # both nestings, since a-outside-b and b-outside-a differ.
                        if i > j:
                            continue
                        ws = list(words)
                        if i == j:
                            # b goes inside the tail that a left after char 0.
                            w = ws[i]
                            if len(w) < 3:
                                continue
                            ws[i] = a(w[0] + b(w[1:]))
                        else:
                            ws[i], ws[j] = a(ws[i]), b(ws[j])
                        respelled.append(("%s@%d+%s@%d" % (an, i, bn, j), " ".join(ws)))
        yield det, seed, words, respelled


def _bt_inner(s):
    """What a backtick substitution hands its shell: a backslash-newline is removed, and a
    backslash before a backslash, a dollar or a backtick is dropped (bash's rule for backticks)."""
    out, i = [], 0
    while i < len(s):
        if s[i] == BS and i + 1 < len(s) and s[i + 1] in "\n" + BS + "$" + BT:
            if s[i + 1] != "\n":
                out.append(s[i + 1])
            i += 2
            continue
        out.append(s[i])
        i += 1
    return "".join(out)


def cases(stats):
    """Yield (detector, label, spelling) for every composition bash agrees is the seed. A
    respelling is kept for a context when bash reads it as the seed's words there: as written
    for every context but the backtick one, which first unescapes it. stats counts the pairs
    bash reads differently (dropped) and lists single transforms it does (broken)."""
    for det, seed, words, respelled in spellings():
        texts = [s for _, s in respelled]
        plain = argv_of(texts)
        # Only texts the backtick context changes need a second reading.
        redo = [k for k, s in enumerate(texts) if BT not in s and _bt_inner(s) != s]
        inner = list(plain)
        for k, argv in zip(redo, argv_of([_bt_inner(texts[k]) for k in redo])):
            inner[k] = argv
        for (wl, s), argv, bt_argv in zip(respelled, plain, inner):
            # Every respelling's coverage, kept or not, goes into the pinned digest: a change
            # to which contexts try it is a change in what this suite checks.
            stats["coverage"].append("%s | %s | plain=%d backtick=%d"
                                     % (seed, wl, argv == words, bt_argv == words and BT not in s))
            if bt_argv == words and BT not in s:
                yield det, "%s | %s | backtick" % (seed, wl), ": " + BT + s + BT
            if argv != words:
                # A pair can legitimately miss (a quote nested in a quote is literal). A
                # single transform cannot: it is a documented rule, so a miss is a fixture bug.
                if "+" in wl:
                    stats["dropped"].append("%s | %s" % (seed, wl))
                else:
                    stats["broken"].append("%s | %s :: %r -> %r" % (seed, wl, s, argv))
                continue
            for cn, c in CTX.items():
                if cn != "backtick":
                    yield det, "%s | %s | %s" % (seed, wl, cn), c % s
            for cn, f in STRING_CTX.items():
                yield det, "%s | %s | %s" % (seed, wl, cn), f(s)


def argv_of(spellings):
    """What bash expands each spelling's words to, in ONE bash process: the words become
    printf's arguments, so the command word is expanded exactly as any other word is."""
    script = "".join("printf '%%s\\0' %s; printf '\\1'\n" % s for s in spellings)
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin")}   # no EMPTY, no positional args
    try:
        r = subprocess.run(["bash", "-s"], input=script, text=True, capture_output=True, env=env, timeout=300)
    except subprocess.TimeoutExpired:
        sys.exit("FAIL  the bash oracle timed out on a batch of %d spellings" % len(spellings))
    rows = r.stdout.split("\x01")[:-1]
    if len(rows) != len(spellings):
        sys.exit("FAIL  the bash oracle answered %d of %d spellings (exit %d): %s"
                 % (len(rows), len(spellings), r.returncode, r.stderr.strip()[-500:]))
    return [r.split("\0")[:-1] for r in rows]


def pin(labels):
    """A set of case labels as "<count>:<digest>", the form every pin is written in."""
    labels = sorted(labels)
    return "%d:%s" % (len(labels), hashlib.sha256("\n".join(labels).encode()).hexdigest()[:12])


def show(labels):
    """After a pin mismatch: the labels themselves, when INVARIANTS_SHOW=1 asks for them."""
    if os.environ.get("INVARIANTS_SHOW") == "1":
        for label in sorted(labels):
            print("      " + label)
    else:
        print("      (INVARIANTS_SHOW=1 lists the cases now in this set)")


def really_runs(words, spelling):
    """Does bash, running this spelling, run the seed's argv? Every command it can reach is
    a stub: PATH holds only the seed's command word (which logs its argv) and the few
    builtins-adjacent tools the contexts use, so nothing real is ever executed."""
    d = tempfile.mkdtemp()
    try:
        log = os.path.join(d, "log")
        with open(os.path.join(d, words[0]), "w") as f:
            f.write("#!/bin/sh\nprintf '%s\\0' \"$0\" \"$@\" >> \"$STUB_LOG\"\nprintf '\\1' >> \"$STUB_LOG\"\n")
        os.chmod(os.path.join(d, words[0]), stat.S_IRUSR | stat.S_IXUSR)   # run by its owner only
        for tool in ("bash", "env", "cat", "true", "false"):
            real = shutil.which(tool)
            if real and tool != words[0]:
                os.symlink(real, os.path.join(d, tool))
        try:
            subprocess.run(["bash", "-c", spelling + "\nwait"], cwd=d, env={"PATH": d, "STUB_LOG": log},
                           timeout=10, capture_output=True, stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired:
            timed_out = True     # a run logged before the hang still counts
        else:
            timed_out = False
        runs = open(log).read().split("\x01")[:-1] if os.path.exists(log) else []
        if any([os.path.basename(r.split("\0")[0])] + r.split("\0")[1:-1] == words for r in runs):
            return True
        return None if timed_out else False      # None: bash hung, so nothing is proven
    finally:
        shutil.rmtree(d, ignore_errors=True)


# The hooks themselves, for the detectors that gate a git/gh command. A hook can drop a
# command before its classifier runs (a raw-text pre-filter, say), which no in-process check
# sees. Each respelling, in the plain context, goes through the real hook once.
HOOK = {"commit": "pre-commit-gate.sh", "create": "pre-pr-gate.sh", "merge": "pre-merge-gate.sh"}
# How each hook's reason starts when it blocks for the review it gates, not for an error.
REASON = {
    "pre-commit-gate.sh": "Code review required before committing.",
    "pre-pr-gate.sh": "Code review required before creating a PR",
    "pre-merge-gate.sh": "Pre-merge gate: pr-grind has not declared this PR clean.",
}
GATES = os.path.join(LIB, "..")

# Every respelling the hook arm sends, pinned so that losing one fails even when it blocked.
HOOK_COVERAGE = "115:2a1762483429"

# (hook, issue, pin): respellings the classifier detects but the hook allows.
KNOWN_HOOK = {
    "pre-commit-gate.sh": ("#1255", "24:3dfb8b3a29b5"),
    "pre-pr-gate.sh": ("#1255", "18:8c312c7b77ca"),
    "pre-merge-gate.sh": ("#1255", "18:d23b75541baa"),
}


# No GIT_DIR, GIT_WORK_TREE or the like from the caller: they would point git, in the setup
# and in the hooks, at the caller's checkout instead of the scratch repo.
# Only what a hook needs to run: no BASH_ENV or other startup hooks from the caller either.
# HOME is a fresh scratch dir per call (hook_in_scratch), so no per-user git ignore or
# attributes file applies.
HOOK_ENV = {k: os.environ[k] for k in ("PATH", "TMPDIR", "LANG") if k in os.environ}
# Nor the caller's git config: a global commit.gpgSign or core.hooksPath would act here.
HOOK_ENV.update(GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t",
                GIT_COMMITTER_EMAIL="t@t", GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
                GIT_ATTR_NOSYSTEM="1")


def setup(argv, repo, env):
    try:
        r = subprocess.run(argv, cwd=repo, capture_output=True, text=True, env=env, timeout=60)
    except subprocess.TimeoutExpired:
        sys.exit("FAIL  hook arm setup: %s timed out" % " ".join(argv))
    if r.returncode:
        sys.exit("FAIL  hook arm setup: %s exited %d: %s" % (" ".join(argv), r.returncode, r.stderr.strip()))


def hook_blocks(repo, gate, cmd, env):
    payload = json.dumps({"tool_name": "Bash", "cwd": repo, "tool_input": {"command": cmd}})
    # Its own process group, so a timeout or an interrupt kills the hook's children as well.
    # SIGTERM is turned into SystemExit in main(), so it reaches the cleanup below too.
    p = subprocess.Popen(["bash", os.path.join(GATES, gate)], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=repo, text=True,
                         env=env, start_new_session=True)
    try:
        stdout, stderr = p.communicate(payload, timeout=HOOK_TIMEOUT[gate])
    except BaseException as e:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            p.communicate(timeout=5)     # a descendant in another group may hold the pipes
        except subprocess.TimeoutExpired:
            pass
        if isinstance(e, subprocess.TimeoutExpired):
            return "error: past its %ds hooks.json budget on %r" % (HOOK_TIMEOUT[gate], cmd)
        raise
    r = subprocess.CompletedProcess(p.args, p.returncode, stdout, stderr)
    out = r.stdout.strip()
    if r.returncode != 0:
        return "error: exit %d: %s" % (r.returncode, r.stderr.strip()[-300:])
    if not out:
        return "allow"
    try:
        d = json.loads(out)
        decision, reason = d.get("decision"), d.get("reason", "")
    except (ValueError, AttributeError):
        return "error: not one JSON decision: %r" % out[:200]
    if decision != "block":
        return "error: decision %r" % decision
    # The first line of the reason says why; a respelling must block for the seed's reason,
    # not because the hook failed on it.
    first = reason.strip().split("\n")[0] if isinstance(reason, str) else ""
    return "block: " + first if first else "error: a block with no reason"


# Each gate's own budget from hooks.json: a call past it is one the harness would kill.
def _budgets():
    def walk(node):
        if isinstance(node, dict):
            yield node
            for v in node.values():
                yield from walk(v)
        elif isinstance(node, list):
            for v in node:
                yield from walk(v)
    with open(os.path.join(GATES, "..", "hooks.json")) as f:
        entries = list(walk(json.load(f)))
    out = {}
    for gate in HOOK.values():
        found = [e["timeout"] for e in entries if "timeout" in e and gate in json.dumps(e)]
        if len(found) != 1:
            sys.exit("FAIL  want one hooks.json timeout for %s, found %r" % (gate, found))
        out[gate] = int(found[0])
    return out


HOOK_TIMEOUT = _budgets()
GATED_WORDS = ("git", "commit", "gh", "pr", "create", "merge", "Bash")


def scratch_repo(env):
    """A repo with one commit and a staged change, so every seed (an --amend too) has
    something to review. One per hook call: hooks keep state under .claude, and parallel
    calls sharing a repo would race on it."""
    # The hooks' raw-text pre-filter (#1255) reads the payload's cwd too, so a temp name
    # holding a gated word changes the verdict: draw again until it holds none.
    while True:
        repo = tempfile.mkdtemp(dir="/tmp")
        if not any(w in repo for w in GATED_WORDS):
            break
        os.rmdir(repo)
    try:
        _fill_repo(repo, env)
    except BaseException:
        shutil.rmtree(repo, ignore_errors=True)
        raise
    return repo


def _fill_repo(repo, env):
    # No template dir (it can carry hooks) and no hooks for the setup commit.
    setup(["git", "init", "-q", "--template="], repo, env)
    setup(["git", "-c", "core.hooksPath=" + os.devnull, "commit", "-q", "--allow-empty", "-m", "i"], repo, env)
    with open(os.path.join(repo, "f"), "w") as f:
        f.write("x\n")
    setup(["git", "add", "-f", "f"], repo, env)
    os.makedirs(os.path.join(repo, ".claude"))


def hook_in_scratch(gate, cmd):
    # Its own HOME and TMPDIR as well as its own repo: hooks keep state there, and one call
    # must not see another's.
    home = tempfile.mkdtemp()
    try:
        os.mkdir(os.path.join(home, "tmp"))
        env = dict(HOOK_ENV, HOME=home, TMPDIR=os.path.join(home, "tmp"))
        repo = scratch_repo(env)
        try:
            return hook_blocks(repo, gate, cmd, env)
        finally:
            shutil.rmtree(repo, ignore_errors=True)
    finally:
        shutil.rmtree(home, ignore_errors=True)


def hook_arm():
    """FAIL lines for respellings a hook lets through although its classifier detects them."""
    todo, unblocked, gated = [], [], set()
    for det, seed, words, respelled in spellings():
        if det not in HOOK:
            continue
        v = hook_in_scratch(HOOK[det], seed)
        if not v.startswith("block: " + REASON[HOOK[det]]):
            unblocked.append((HOOK[det], seed, v))
            continue
        gated.add(HOOK[det])
        singles = [(wl, s) for wl, s in respelled if wl != "seed" and "+" not in wl]
        ok = [(wl, s) for (wl, s), argv in zip(singles, argv_of([s for _, s in singles]))
              if argv == words and DETECT[det](s)]
        todo += [(HOOK[det], "%s | %s" % (seed, wl), s) for wl, s in ok]
    # One at a time: a Ctrl-C then reaches the one hook running, which kills its group. Stop
    # after a few timeouts rather than wait out every case.
    verdicts = []
    for gate, _, s in todo:
        if sum(v.startswith("error: past its") for v in verdicts) >= 3:
            break                    # the rest are reported as not run, below
        verdicts.append(hook_in_scratch(gate, s))
    out, missed = [], {}
    partial = len(verdicts) < len(todo)
    sent_rows = ["%s | %s | %r" % (gate, label, s) for gate, label, s in todo]
    sent = pin(sent_rows)
    if not partial and sent != HOOK_COVERAGE:
        out.append("FAIL  the respellings the hook arm sends: got %s, pinned %s (re-pin HOOK_COVERAGE "
                   "only if the change is intended)" % (sent, HOOK_COVERAGE))
        show(sent_rows)
    for gate, seed, v in unblocked:
        out.append("FAIL  hook arm: %s does not block the seed itself (%s): %r" % (gate, v, seed))
    for (gate, label, _), v in zip(todo, verdicts):
        if v == "allow":
            missed.setdefault(gate, []).append(label)
        elif not v.startswith("block: " + REASON[gate]):
            out.append("FAIL  hook %s, not the review block the seed got: %s %s" % (v[:200], gate, label))
    if partial:
        # Pins describe a full run: report what ran, and that the rest did not.
        out.append("FAIL  hook arm stopped after 3 hook timeouts; %d of %d cases not run"
                   % (len(todo) - len(verdicts), len(todo)))
        out += ["FAIL  allowed (unpinned in a partial run) %s: %s" % (g, l)
                for g, labels in sorted(missed.items()) for l in sorted(labels)]
        return out, len(verdicts)
    for gate, (issue, want) in sorted(KNOWN_HOOK.items()):
        labels = missed.pop(gate, [])
        got = pin(labels)
        if got != want:
            out.append("FAIL  KNOWN %s hook %s: got %s, pinned %s (the set of misses changed)" % (issue, gate, got, want))
            show(labels)
        else:
            print("KNOWN %s  hook %s: %s" % (issue, gate, got))
    for gate, labels in sorted(missed.items()):
        out += ["FAIL  bypass hook %s: %s" % (gate, label) for label in labels]
    for gate in sorted(set(HOOK.values()) - gated):
        out.append("FAIL  hook arm: no seed is blocked by %s, so it checked nothing" % gate)
    return out, len(todo)


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("FAIL  terminated"))
    os.environ.pop("EMPTY", None)
    stats = {"dropped": [], "broken": [], "coverage": []}
    fail = checked = 0
    for det, seed in SEEDS:
        if not DETECT[det](seed):
            fail += 1
            print("FAIL  seed not detected, so nothing built on it is checked: %s %r" % (det, seed))
    seen, bypass = {}, {}
    every = hashlib.sha256()
    for det, label, s in cases(stats):
        checked += 1
        every.update(("%s\0%s\0%s\n" % (det, label, s)).encode())
        if DETECT[det](s):
            continue
        head, _, ctx = label.rpartition(" | ")
        seed, _, wl = head.partition(" | ")
        used = wl.split("+")
        names = {t.split("@")[0] for t in used} | set(used) | {ctx}
        known_as = [k for k in KNOWN if k[0] == det and k[1] <= names and KNOWN[k][2] in ("", seed)]
        if known_as:
            for k in known_as:
                seen.setdefault(k, []).append(label)
            continue
        # One line per respelling: the contexts it slips through, and one example.
        bypass.setdefault((det, head), [s, []])[1].append(ctx)
    # Every case that reached a detector, in generation order, plus each respelling's
    # eligibility: a wrapper that degenerates into another changes this too.
    coverage = "%d:%s" % (checked, hashlib.sha256((every.hexdigest() + pin(stats["coverage"])).encode()).hexdigest()[:12])
    if coverage != COVERAGE:
        fail += 1
        print("FAIL  which contexts try which respellings: got %s, pinned %s: coverage changed, "
              "check the transforms before re-pinning COVERAGE" % (coverage, COVERAGE))
        show(stats["coverage"])
    for b in stats["broken"]:
        fail += 1
        print("FAIL  a single transform is not what bash reads: " + b)
    for n, ((det, head), (example, ctxs)) in enumerate(sorted(bypass.items())):
        fail += 1
        # Executing is slow (~0.25s); a regression that floods this list is a failure anyway.
        # One example per group is re-run under bash; the verdict below is that example's.
        runs = really_runs(head.split(" | ")[0].split(" "), example) if n < 40 else None
        if runs is not True:
            print("FAIL  unverified (%s), possible bypass %s: %s  [%d contexts: %s] e.g. %r"
                  % ("bash did not run the seed for the example" if runs is False
                     else "not re-run under bash, or it timed out",
                     det, head, len(ctxs), " ".join(ctxs), example))
            continue
        print("FAIL  bypass %s: %s  [%d contexts: %s] bash-verified on %r"
              % (det, head, len(ctxs), " ".join(ctxs), example))
    for key, (issue, want, _) in sorted(KNOWN.items(), key=lambda kv: (kv[1][0], kv[0][0], sorted(kv[0][1]))):
        labels = seen.get(key, [])
        got = pin(labels)
        name = "%s %s" % (key[0], "+".join(sorted(key[1])))
        if got != want:
            fail += 1
            print("FAIL  KNOWN %s %s: got %s, pinned %s (the set of misses changed: a new miss, or "
                  "a fix -- re-pin, or delete the entry once it reaches 0)" % (issue, name, got, want))
            show(labels)
        else:
            print("KNOWN %s  %s: %s" % (issue, name, got))
    hook_fails, hooked = hook_arm()
    for line in hook_fails:
        fail += 1
        print(line)
    print("checked=%d hooked=%d dropped=%d known=%d failed=%d" % (checked, hooked, len(stats["dropped"]), len(seen), fail))
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
