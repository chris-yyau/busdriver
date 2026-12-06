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

LIMIT. This checks the classifiers in-process, not the hooks. A hook can drop a command
before its classifier runs: `g""it commit` is detected here and allowed by the real
pre-commit hook, whose raw-text pre-filter never calls the classifier (#1255). Until #1255
is fixed, every respelling that splits a gated word would be a pinned miss in a hook check,
so the real-hook check ships with that fix (branch test/gate-hook-arm holds a draft).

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
it is re-pinned), or a broken seed or transform. Exit 0 iff nothing failed (see below).
"""
import hashlib
import itertools
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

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
COVERAGE = "163746:5e13ab0455b0"

# The cases and the bash oracle share one budget; the bypass re-runs get 45s more. Together they
# stay inside the 180s CI cap per test (scripts/ci/run-shell-tests.sh), so a slow run fails
# here with a reason instead of being killed as a bare timeout.
DEADLINE = time.monotonic() + 120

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


def _pair(words, first, second):
    """The words with a on word i and b on word j, or None when that pair is not tried."""
    (i, a), (j, b) = first, second
    ws = list(words)
    if i != j:
        ws[i], ws[j] = a(ws[i]), b(ws[j])
    elif len(ws[i]) >= 3:
        # b goes inside the tail that a left after char 0.
        ws[i] = a(ws[i][0] + b(ws[i][1:]))
    else:
        return None
    return ws


def _pairs(words, idx):
    """Pairs of word transforms: on two different words, or nested in one word. Two words: one
    order (the other yields the same text). One word: both nestings, since a-outside-b and
    b-outside-a differ."""
    out = []
    for i, j, (an, a), (bn, b) in itertools.product(idx, idx, WORD.items(), WORD.items()):
        ws = _pair(words, (i, a), (j, b)) if i <= j else None
        if ws is not None:
            out.append(("%s@%d+%s@%d" % (an, i, bn, j), " ".join(ws)))
    return out


def spellings():
    """Yield (detector, seed, words, [(label, respelling)]) per seed: candidates only."""
    for det, seed in SEEDS:
        words = seed.split(" ")
        idx = [i for i, w in enumerate(words) if _transformable(w)]
        respelled = [("seed", seed)]
        respelled += [("%s@%d" % (tn, i), " ".join(words[:i] + [t(words[i])] + words[i + 1:]))
                      for i in idx for tn, t in WORD.items()]
        yield det, seed, words, respelled + _pairs(words, idx)


def _bt_inner(s):
    """What a backtick substitution hands its shell: a backslash-newline is removed, and a
    backslash before a backslash, a dollar or a backtick is dropped (bash's rule for backticks)."""
    return re.sub(r"\\([\n\\$`])", lambda m: "" if m.group(1) == "\n" else m.group(1), s)


def _backtick_argvs(texts, plain):
    """argv_of for each text as the backtick context's shell reads it. Only texts the backtick
    context changes need a second reading."""
    redo = [k for k, s in enumerate(texts) if BT not in s and _bt_inner(s) != s]
    inner = list(plain)
    for k, argv in zip(redo, argv_of([_bt_inner(texts[k]) for k in redo])):
        inner[k] = argv
    return inner


def _misread(stats, seed, respelled, argv):
    """Record a respelling bash does not read as the seed. A pair can legitimately miss (a quote
    nested in a quote is literal). A single transform cannot: it is a documented rule, so a
    miss is a fixture bug."""
    wl, s = respelled
    if "+" in wl:
        stats["dropped"].append("%s | %s" % (seed, wl))
    else:
        stats["broken"].append("%s | %s :: %r -> %r" % (seed, wl, s, argv))


def _contexts(det, seed, wl, s):
    """The cases for a respelling bash reads as the seed: every context but the backtick one."""
    head = "%s | %s | " % (seed, wl)
    return ([(det, head + cn, c % s) for cn, c in CTX.items() if cn != "backtick"]
            + [(det, head + cn, f(s)) for cn, f in STRING_CTX.items()])


def cases(stats):
    """Yield (detector, label, spelling) for every composition bash agrees is the seed. A
    respelling is kept for a context when bash reads it as the seed's words there: as written
    for every context but the backtick one, which first unescapes it. stats counts the pairs
    bash reads differently (dropped) and lists single transforms it does (broken)."""
    for det, seed, words, respelled in spellings():
        texts = [s for _, s in respelled]
        plain = argv_of(texts)
        for (wl, s), argv, bt_argv in zip(respelled, plain, _backtick_argvs(texts, plain)):
            in_bt = bt_argv == words and BT not in s
            # Every respelling's coverage, kept or not, goes into the pinned digest: a change
            # to which contexts try it is a change in what this suite checks.
            stats["coverage"].append("%s | %s | plain=%d backtick=%d" % (seed, wl, argv == words, in_bt))
            if in_bt:
                yield det, "%s | %s | backtick" % (seed, wl), CTX["backtick"] % s
            if argv != words:
                _misread(stats, seed, (wl, s), argv)
                continue
            yield from _contexts(det, seed, wl, s)


def argv_of(spellings):
    """What bash expands each spelling's words to, in ONE bash process: the words become
    printf's arguments, so the command word is expanded exactly as any other word is."""
    script = "".join("printf '%%s\\0' %s; printf '\\1'\n" % s for s in spellings)
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin")}   # no EMPTY, no positional args
    try:
        r = subprocess.run(["bash", "-s"], input=script, text=True, capture_output=True, env=env,
                           timeout=max(1, DEADLINE - time.monotonic() - 5))   # fires before main()'s alarm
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


def really_runs(words, spelling, timeout=10.0):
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
                           timeout=timeout, capture_output=True, stdin=subprocess.DEVNULL)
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


def _check_seeds():
    """Every seed must be detected, or nothing built on it is checked. Returns the failures."""
    missed = [(det, seed) for det, seed in SEEDS if not DETECT[det](seed)]
    for det, seed in missed:
        print("FAIL  seed not detected, so nothing built on it is checked: %s %r" % (det, seed))
    return len(missed)


def _record_miss(case, seen, bypass):
    """File a case its detector missed: under each KNOWN class it falls in, else as a bypass."""
    det, label, s = case
    head, _, ctx = label.rpartition(" | ")
    seed, _, wl = head.partition(" | ")
    used = wl.split("+")
    names = {t.split("@")[0] for t in used} | set(used) | {ctx}
    known_as = [k for k in KNOWN if k[0] == det and k[1] <= names and KNOWN[k][2] in ("", seed)]
    for k in known_as:
        seen.setdefault(k, []).append(label)
    if not known_as:
        # One line per respelling: the contexts it slips through, and one example.
        bypass.setdefault((det, head), [s, []])[1].append(ctx)


def _run_cases(stats):
    """Run every case through its detector. Returns (coverage, rows, seen, bypass)."""
    seen, bypass = {}, {}
    every, rows, checked = hashlib.sha256(), [], 0
    keep_rows = os.environ.get("INVARIANTS_SHOW") == "1"
    for det, label, s in cases(stats):
        checked += 1
        row = "%s | %s | %r" % (det, label, s)
        every.update((row + "\n").encode())
        if keep_rows:
            rows.append(row)
        if not DETECT[det](s):
            _record_miss((det, label, s), seen, bypass)
    # Every case that reached a detector, in generation order, plus each respelling's
    # eligibility: a wrapper that degenerates into another changes this too.
    coverage = "%d:%s" % (checked, hashlib.sha256((every.hexdigest() + pin(stats["coverage"])).encode()).hexdigest()[:12])
    return coverage, rows, seen, bypass


def _report_bypasses(bypass):
    """One FAIL line per bypass group, re-running its example under bash. Returns the failures.
    Executing is slow (~0.25s); a regression that floods this list is a failure anyway. One
    example per group is re-run under bash; the verdict below is that example's. Re-runs stop
    at a total budget well inside the 180s CI deadline; the rest are reported as unverified,
    which fails just the same."""
    verify_until = time.monotonic() + 45
    for n, ((det, head), (example, ctxs)) in enumerate(sorted(bypass.items())):
        left = verify_until - time.monotonic()
        in_budget = n < 40 and left > 0.5
        runs = really_runs(head.split(" | ")[0].split(" "), example, min(10, left)) if in_budget else None
        if runs is not True:
            print("FAIL  unverified (%s), possible bypass %s: %s  [%d contexts: %s] e.g. %r"
                  % ("bash did not run the seed for the example" if runs is False
                     else "not re-run under bash, or it timed out",
                     det, head, len(ctxs), " ".join(ctxs), example))
            continue
        print("FAIL  bypass %s: %s  [%d contexts: %s] bash-verified on %r"
              % (det, head, len(ctxs), " ".join(ctxs), example))
    return len(bypass)


def _report_known(seen):
    """Check each KNOWN class's misses against its pin. Returns the failures."""
    fail = 0
    for key, (issue, want, _) in sorted(KNOWN.items(), key=lambda kv: (kv[1][0], kv[0][0], sorted(kv[0][1]))):
        labels = seen.get(key, [])
        got = pin(labels)
        name = "%s %s" % (key[0], "+".join(sorted(key[1])))
        if got == want:
            print("KNOWN %s  %s: %s" % (issue, name, got))
            continue
        fail += 1
        print("FAIL  KNOWN %s %s: got %s, pinned %s (the set of misses changed: a new miss, or "
              "a fix -- re-pin, or delete the entry once it reaches 0)" % (issue, name, got, want))
        show(labels)
    return fail


def main():
    os.environ.pop("EMPTY", None)
    stats = {"dropped": [], "broken": [], "coverage": []}
    # An alarm, not a check between cases: it also stops a detector that hangs on one input,
    # seeds included. The bypass re-runs after it have their own budget.
    signal.signal(signal.SIGALRM, lambda *_: sys.exit("FAIL  the seed checks and cases ran past their time budget"))
    signal.alarm(max(1, int(DEADLINE - time.monotonic())))
    fail = _check_seeds()
    coverage, rows, seen, bypass = _run_cases(stats)
    signal.alarm(0)
    checked = int(coverage.split(":")[0])
    if coverage != COVERAGE:
        fail += 1
        print("FAIL  which contexts try which respellings: got %s, pinned %s: coverage changed, "
              "check the transforms before re-pinning COVERAGE" % (coverage, COVERAGE))
        show(stats["coverage"] + rows)
    for b in stats["broken"]:
        fail += 1
        print("FAIL  a single transform is not what bash reads: " + b)
    fail += _report_bypasses(bypass)
    fail += _report_known(seen)
    print("checked=%d dropped=%d known=%d failed=%d" % (checked, len(stats["dropped"]), len(seen), fail))
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
