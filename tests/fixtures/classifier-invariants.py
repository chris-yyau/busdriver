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

Prints one FAIL line per respelling that slips through, then a summary. Exit 0 iff no new flips.
"""
import hashlib
import os
import shutil
import stat
import subprocess
import sys
import tempfile

LIB = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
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
KNOWN_SPEC = [
    # #1251: an expansion in the command or subcommand word.
    ("#1251", "commit", ["ansic"], "5002:4a68ff853d72"), ("#1251", "commit", ["bt"], "4998:9caf5210658f"),
    ("#1251", "commit", ["param"], "5190:231e52587970"), ("#1251", "commit", ["posparam"], "5190:62e6513ffd4c"),
    ("#1251", "commit", ["subst"], "5190:c85f0ce488f3"),
    ("#1251", "create", ["ansic"], "3098:5638512288c2"), ("#1251", "create", ["bt"], "3028:3238ac0ddf6c"),
    ("#1251", "create", ["param"], "3145:13f26aa6a43e"), ("#1251", "create", ["posparam"], "3145:01d9f58b51e5"),
    ("#1251", "create", ["subst"], "3145:f6092179ab66"),
    ("#1251", "merge", ["ansic"], "3098:05a20393b788"), ("#1251", "merge", ["bt"], "3028:6a2a606836bc"),
    ("#1251", "merge", ["param"], "3145:86583f3d30d4"), ("#1251", "merge", ["posparam"], "3145:4d399fc40839"),
    ("#1251", "merge", ["subst"], "3145:26ee3f057125"),
    # #1252: the #1043 misreading, in gitcmd_detect.
    ("#1252", "commit", ["ansic_comment_1043"], "1364:ee3ca456afd5"), ("#1252", "create", ["ansic_comment_1043"], "826:1eefcf473e9d"),
    ("#1252", "merge", ["ansic_comment_1043"], "826:f94b3294a725"),
    # #1253: cmdword, an ANSI-C + continuation command word after an escaped quote in $'...'.
    ("#1253", "file_mod", ["ansic", "contin", "ansic_quote_1043"], "6:bb1a04054c04"),
    ("#1253", "file_mod", ["ansic", "contin", "ansic_comment_1043"], "6:793ac6ab0315"),
    # #1254: cmdword, an expansion inside sed's -i option.
    ("#1254", "file_mod", ["bt"], "756:17088c63c5a7"), ("#1254", "file_mod", ["param"], "788:01ff8307b755"),
    ("#1254", "file_mod", ["posparam"], "788:3e0d36c4a7b9"), ("#1254", "file_mod", ["subst"], "788:16327398471f"),
]
KNOWN = {(d, frozenset(n)): (issue, cases) for issue, d, n, cases in KNOWN_SPEC}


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
        inner = argv_of([_bt_inner(s) for s in texts])
        for (wl, s), argv, bt_argv in zip(respelled, plain, inner):
            if bt_argv == words and BT not in s:
                yield det, "%s | %s | backtick" % (seed, wl), ": " + BT + s + BT
            if argv != words:
                # A pair can legitimately miss (a quote nested in a quote is literal). A
                # single transform cannot: it is a documented rule, so a miss is a fixture bug.
                if "+" in wl:
                    stats["dropped"] += 1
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
    out = subprocess.run(["bash", "-s"], input=script, text=True, capture_output=True, env=env).stdout
    rows = out.split("\x01")[:-1]
    if len(rows) != len(spellings):
        sys.exit("FAIL  the bash oracle answered %d of %d spellings" % (len(rows), len(spellings)))
    return [r.split("\0")[:-1] for r in rows]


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
        subprocess.run(["bash", "-c", spelling + "\nwait"], cwd=d, env={"PATH": d, "STUB_LOG": log}, timeout=10,
                       capture_output=True, stdin=subprocess.DEVNULL)
        runs = open(log).read().split("\x01")[:-1] if os.path.exists(log) else []
        return any([os.path.basename(r.split("\0")[0])] + r.split("\0")[1:-1] == words for r in runs)
    finally:
        shutil.rmtree(d, ignore_errors=True)


def main():
    os.environ.pop("EMPTY", None)
    stats = {"dropped": 0, "broken": []}
    fail = checked = 0
    for det, seed in SEEDS:
        if not DETECT[det](seed):
            fail += 1
            print("FAIL  seed not detected, so nothing built on it is checked: %s %r" % (det, seed))
    seen, bypass = {}, {}
    for det, label, s in cases(stats):
        checked += 1
        if DETECT[det](s):
            continue
        head, _, ctx = label.rpartition(" | ")
        names = {t.split("@")[0] for t in head.rpartition(" | ")[2].split("+")} | {ctx}
        known_as = [k for k in KNOWN if k[0] == det and k[1] <= names]
        if known_as:
            for k in known_as:
                seen.setdefault(k, []).append(label)
            continue
        # One line per respelling: the contexts it slips through, and one example.
        bypass.setdefault((det, head), [s, []])[1].append(ctx)
    for b in stats["broken"]:
        fail += 1
        print("FAIL  a single transform is not what bash reads: " + b)
    for n, ((det, head), (example, ctxs)) in enumerate(sorted(bypass.items())):
        fail += 1
        # Executing is slow (~0.25s); a regression that floods this list is a failure anyway.
        if n < 40 and not really_runs(head.split(" | ")[0].split(" "), example):
            print("FAIL  fixture bug, bash does not run the seed here: %s %s :: %r" % (det, head, example))
            continue
        print("FAIL  bypass %s: %s  [%d contexts: %s] e.g. %r"
              % (det, head, len(ctxs), " ".join(ctxs), example))
    for key, (issue, want) in sorted(KNOWN.items(), key=lambda kv: (kv[1][0], kv[0][0], sorted(kv[0][1]))):
        labels = sorted(seen.get(key, []))
        got = "%d:%s" % (len(labels), hashlib.sha256("\n".join(labels).encode()).hexdigest()[:12])
        name = "%s %s" % (key[0], "+".join(sorted(key[1])))
        if got != want:
            fail += 1
            print("FAIL  KNOWN %s %s: got %s, pinned %s (the set of misses changed: a new miss, or "
                  "a fix -- re-pin, or delete the entry once it reaches 0)" % (issue, name, got, want))
        else:
            print("KNOWN %s  %s: %s" % (issue, name, got))
    print("checked=%d dropped=%d known=%d failed=%d" % (checked, stats["dropped"], len(seen), fail))
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
