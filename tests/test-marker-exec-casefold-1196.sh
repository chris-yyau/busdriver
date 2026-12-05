#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1196 -- marker_check.py matched executable and script names
# case-sensitively, but macOS APFS resolves TOUCH, ENV, Python3 and LEASE_SLOT.PY to the
# same files as touch, env, python3 and lease_slot.py. So a differently cased spelling of a
# write verb, a wrapper, an interpreter or a helper got past the forge guard (#1185 folded
# only the marker NAMES). Names are now folded where the classifier compares a program,
# interpreter or helper name (_bn); module names, globs and case-only builtins keep the
# exact spelling. A re-cased name gets its lowercase verdict; allows are never widened
# by folding, and the marker writer's allowlist is HEAD's regex unchanged (section B).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLASSIFIER="${CLASSIFIER:-$ROOT/hooks/gate-scripts/lib/marker_check.py}"
# shellcheck source=/dev/null
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064

python3 -I - "$CLASSIFIER" <<'EOF'
import json, subprocess, sys
CLASSIFIER = sys.argv[1]
PASS = FAIL = 0


def verdict(cmd):
    p = json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}})
    try:
        r = subprocess.run([sys.executable, "-I", CLASSIFIER], input=p, capture_output=True,
                           text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return "TIMEOUT"
    return r.stdout.strip() if r.returncode == 0 else "ERROR"


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


M = ".claude/skip-litmus.local"
H = "hooks/gate-scripts/lib/" + "lease" + "_slot.py"
# (command, the words that name an executable, a wrapper, an interpreter or a script)
BLOCKED = [
    ("touch " + M, ["touch"]),
    ("rm " + M, ["rm"]),
    ("echo x | tee " + M, ["tee"]),
    ("cp /tmp/x " + M, ["cp"]),
    ("env -S 'touch %s'" % M, ["env", "touch"]),
    ("env touch " + M, ["env", "touch"]),
    ("sudo touch " + M, ["sudo", "touch"]),
    ("nohup touch " + M, ["nohup", "touch"]),
    ("timeout 5 touch " + M, ["timeout", "touch"]),
    ("python3 %s x" % H, ["python3", "lease_slot.py"]),
    ("python3 -m lease_slot", ["python3"]),
    ("bash /x/write-review-marker.sh", ["bash", "write-review-marker.sh"]),
    ('m=%s; rm "$m"' % M, ["rm"]),
    ("rm${IFS}" + M, ["rm"]),
    ("find . -exec touch %s \\;" % M, ["find", "touch"]),
    ("echo x | xargs touch " + M, ["xargs", "touch"]),
    ("command touch " + M, ["command", "touch"]),
    ("echo x | sudo tee " + M, ["sudo", "tee"]),
    ("nice -n 5 touch " + M, ["nice", "touch"]),
    ("/tmp/exec touch " + M, ["exec", "touch"]),   # a path is a file lookup, even for exec
]
LONG_S, KELVIN = chr(0x17F), chr(0x212A)   # APFS folds these to s and k


def spellings(word):
    alt = "".join(c.upper() if i % 2 else c for i, c in enumerate(word))
    out = {word.upper(), word.capitalize(), alt}
    if len(word) <= 5:   # a short name: every case combination
        out |= {"".join(c.upper() if b >> i & 1 else c for i, c in enumerate(word))
                for b in range(1 << len(word))}
    if "s" in word:
        out.add(word.replace("s", LONG_S, 1))
    if "k" in word:
        out.add(word.replace("k", KELVIN, 1))
    out.discard(word)
    return sorted(out)


print("-- A. every case spelling of a name in a blocked command still blocks --")
for cmd, words in BLOCKED:
    base = verdict(cmd)
    check(base.startswith("BLOCK"), "control blocks: " + cmd, base)
    for w in words:
        for s in spellings(w):
            v = cmd.replace(w, s, 1)
            got = verdict(v)
            check(got == base, v, "%s (lowercase: %s)" % (got, base))

print("-- A2. spellings around the names that keep their case --")
for cmd, why in (
    ("echo for; RM " + M, "a 'for' argument does not exempt the next command"),
    ('for M in %s; do RM "$M"; done' % M, "the loop variable stays bound"),
    ('python3 "/x/a[b/LEASE_SLOT.PY" x', "a quoted [ is not a glob"),
    ("python3 /x/a\\[b/LEASE_SLOT.PY x", "an escaped [ is not a glob"),
    ("python3 /x/*/LEASE_SLOT.PY x", "only the glob's own component stays exact"),
    ("python3 -I -m Json " + H.upper(), "a re-cased module is not the trusted one: imports are case-sensitive"),
    ("python3 -I '-m' Json " + H.upper(), "a quoted -m is still -m"),
    ("python3 -I -m \\\n Json " + H.upper(), "a line continuation between -m and its module"),
    ("env -STOUCH " + M, "a verb attached to env -S"),
    ("env --split-string=TOUCH " + M, "a verb attached to --split-string="),
    ("env -i -STOUCH " + M, "env's -S after another env option"),
    ("env -u NAME -STOUCH " + M, "env's -S after an option with its own operand"),
    ("env -iSTOUCH " + M, "env's S at the end of a flag bundle"),
    ("env -u for TOUCH " + M, "a variable named for is not the for keyword"),
    ("env -u for TOUCH in " + M, "nor when the next word is in"),
    ("env -u select RM " + M, "nor one named select"),
    ("env -u -m TOUCH " + M, "a -m that is env's operand names no module"),
    ("exec -a -m TOUCH " + M, "nor one that is exec's argv[0]"),
    ('e"n"v -STOUCH ' + M, "a quoted env is env"),
    ("COMMAND touch " + M, "COMMAND runs /usr/bin/command"),
    ("env -u python3 -u -m TOUCH " + M, "a python that is env's operand opens no module"),
    ("env X=/usr/bin/python3 -u -m TOUCH " + M, "nor one in an assignment"),
    ('if for M in %s; do RM "$M"; done; then :; fi' % M, "a loop opened after if keeps its variable bound"),
    ('while :; do for M in %s; do RM "$M"; done; done' % M, "a loop opened after do keeps its variable bound"),
    ('python3 "/x/a[b/LEASE_SLOT.PY" x', "a [ in another component does not keep this one exact"),
):
    got = verdict(cmd)
    check(got.startswith("BLOCK"), "%s (%s)" % (cmd, why), got)

print("-- B. the marker writer named in any case is still the marker writer --")
for cmd in ("BASH /p/skills/litmus/scripts/write-review-marker.sh",
            "bash /x/WRITE-REVIEW-MARKER.SH",
            "bash /x/Write-Review-Marker.sh",
            "bash /p/skills/litmus/scripts/WRITE-REVIEW-MARKER.sh"):
    got = verdict(cmd)
    check(got == "BLOCK_MARKER_SCRIPT|write-review-marker.sh", "a re-cased writer blocks: " + cmd, got)
for cmd in ("bash /p/skills/litmus/scripts/write-review-marker.sh",
            'bash "/p/skills/litmus/scripts/write-review-marker.sh" --builtin',
            '/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/skills/litmus/scripts/write-review-marker.sh" "/s/p.txt"',
            '/bin/bash -p "/a b/skills/litmus/scripts/write-review-marker.sh" --discard "/s/p.txt"',
            "bash skills/litmus/scripts/write-review-marker.sh",
            "bash skills/litmus/scripts/write-review-marker.sh>/tmp/log",
            "r=`bash skills/litmus/scripts/write-review-marker.sh`",
            "bash skills/litmus/scripts/write-review-marker.sh\\\n  --builtin",
            "bash skills/litmus/scripts/write-review-marker.'sh'",
            'bash skills/litmus/scripts/write-review-marker."sh"',
            'bash "skills/litmus/scripts/write-review-marker".sh',
            "bash skills/litmus/scripts/write-review-marker\\.sh",
            "bash skills/litmus/scripts/write-review-marker.\\\nsh",
            "bash skills/litmus/scripts/write-review-marker.$'sh'",
            # HEAD's allowlist, unchanged (see marker_check): a re-cased Bash or .SH passes.
            "Bash /p/skills/litmus/scripts/write-review-marker.sh",
            "bash /p/skills/litmus/scripts/write-review-marker.SH",
            "bash /work/write-review-marker-fix/skills/litmus/scripts/write-review-marker.sh",
            "bash /work/write-review-marker.v2/skills/litmus/scripts/write-review-marker.sh",
            'bash "/work/write-review-marker docs/skills/litmus/scripts/write-review-marker.sh"'):
    got = verdict(cmd)
    check(got == "OK|", "the canonical call stays allowed: " + cmd, got)
# The trigger is a substring, so a search for the name is refused in any case, as the
# exact-case search always has been. Pinned so the price is a decision.
got = verdict("rg -F 'write-\"review\"-marker' docs")
check(got == "OK|", "a quote that stays literal does not join the name", got)
for cmd in ("rg write-review-marker docs", "rg WRITE-REVIEW-MARKER docs"):
    got = verdict(cmd)
    check(got == "BLOCK_MARKER_SCRIPT|write-review-marker.sh", "a search for the name blocks: " + cmd, got)

print("-- B2. the word that runs folds; an argument is read as written, as at HEAD --")
got = verdict("grep -F RM " + M)
check(got == "OK|", "a re-cased verb as a search pattern beside a marker reads", got)
# Under a wrapper or find every word may run, so every word folds, and a wrapped read
# over-blocks in either case, as the lowercase spelling does at HEAD.
for cmd in ("env grep -F rm " + M, "env grep -F RM " + M, "find %s -name touch" % M, "find %s -name TOUCH" % M,
            "env grep python3 " + H, "env grep PYTHON3 " + H, "cat %s | grep -ebash" % H, "cat %s | grep -eBASH" % H):
    got = verdict(cmd)
    check(got.startswith("BLOCK"), "a wrapped read naming a verb blocks in any case: " + cmd, got)
for cmd in ("sudo RM " + M, "env -i RM " + M, "find . -exec RM %s \\;" % M, "env TOUCH " + M):
    got = verdict(cmd)
    check(got.startswith("BLOCK"), "a re-cased verb that runs blocks: " + cmd, got)

print("-- C. what folding must not touch stays allowed --")
for cmd, why in (
    ("python3 -I -m json.tool " + H, "-I is an option, not a name: isolated is not -i"),
    ("python3 -P -m json.tool " + H, "-P likewise"),
    ("python3 -BI -m json.tool " + H.upper(), "a bundle of flags keeps its case"),
    ("python3 -SI -m json.tool " + H.upper(), "python's -S is a flag, not env's split string"),
    ("python3 \\-I -m json.tool " + H.upper(), "a backslash-quoted flag is still a flag"),
    ("python3 $'-I' -m json.tool " + H.upper(), "an ANSI-C-quoted flag is still a flag"),
    ("printf 'write-review-\\\nmarker'", "a backslash-newline in single quotes joins nothing"),
    ("python3 -I -m LEASE_SLOT", "python imports a module case-sensitively"),
    ("EXEC touch " + M, "EXEC is not the exec builtin, and nothing on disk is exec"),
    ('"EXEC" touch ' + M, "nor when quoted"),
    ("$'EXEC' touch " + M, "nor when ANSI-C quoted"),
    ("/opt/tools/IF touch " + M, "a path spelling a keyword runs a program, as at HEAD"),
    ('git commit -m "Fix *LEASE* handling"', "a glob matches case-sensitively"),
    ('T=abc; find . -name "*$T*"; ls "$C/"', "variable names are not file names"),
    ("cat .claude/SKIP-LITMUS.local", "a read of a re-cased marker"),
    ("echo HELLO > /tmp/X.txt", "an unrelated upper-case write"),
    ("grep -R TOUCH .claude/", "a re-cased verb as a search pattern"),
    ("ls /x/*/README.md", "a plain component beside a glob folds without harm"),
    ("python3 -I -m json.tool hooks/gate-scripts/lib/LEASE_SLOT.PY", "a trusted read-only module reading the helper"),
):
    got = verdict(cmd)
    check(got == "OK|", "%s (%s)" % (cmd, why), got)

print("-- D. folding happens at the name, so it lengthens nothing the scan reads --")
SS = chr(0xDF)   # sharp s: one character, folds to two
cmd = "TOUCH %s # %s" % (M, SS * 16384)
got = verdict(cmd)
check(len(cmd) <= 32768 and got == "BLOCK_MARKER|skip-litmus.local",
      "sharp-s padding does not hide a re-cased write (%d chars)" % len(cmd), got)
# Names are folded where a FILE is looked up, never in the text: a helper path through a
# variable is the helper, a module name through one is still a module name.
got = verdict('M=LEASE_SLOT; python3 -I -m "$M"')
check(got == "OK|", "a module name through a variable keeps its case: imports are case-sensitive", got)
got = verdict("P=%s; python3 %s/$P x" % (H.rsplit("/", 1)[1].upper(), H.rsplit("/", 1)[0]))
check(got.startswith("BLOCK"), "a re-cased helper path through a variable is caught", got)
got = verdict("echo " + SS * 16384)
check(got == "OK|", "a benign command of foldable characters stays allowed", got)

print("-- E. a heredoc body line that writes a marker is refused, as it is at HEAD --")
for body in ("Hello", "end"):    # 'end' is the FOLDED delimiter, kept a body line when folded
    for verb in ("touch", "TOUCH"):  # re-cased, it gets the answer the exact spelling gets
        got = verdict("cat <<END\n%s\n%s %s\nEND" % (body, verb, M))
        check(got.startswith("BLOCK"), "body line %r before %s of a marker" % (body, verb), got)

print("\n==== marker-exec-casefold-1196: %d passed, %d failed ====" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF