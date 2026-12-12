#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1400 -- bash runs `$'git' commit`, `$'\x67it' commit`,
# `$"gh" pr merge 1` and `bash -c $'git commit'` as the plain spelling, but the commit,
# PR and merge detectors read the ANSI-C (or locale) quoted word as written and found
# nothing. The contract:
#   - a quoted spelling reads as the plain one (A);
#   - a quoted word that is data, or that bash does not decode, reads as before (B);
#   - two readings that disagree refuse (C);
#   - the gates refuse a quoted merge or commit as they refuse the plain one (D).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
REPO_ROOT="$(pwd)"
LIB="$REPO_ROOT/hooks/gate-scripts/lib"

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


def read(c):
    # The ref-op companion flag is left out: an undecoded word sets it, which only refuses.
    r = g.git_ref_op(c, True)
    return (g.git_commit(c, True), g.gh_pr(c, "merge", True), g.gh_pr(c, "create", True),
            r[:5] + r[6:])


print("=== A. a quoted spelling reads as the plain one ===")
for plain, quoted in (
        ("git commit -m x", "$'git' commit -m x"),
        ("git commit -m x", "$'\\x67it' commit -m x"),
        ("git commit -m x", "$'\\147it' commit -m x"),
        ("git commit -m x", "g$'it' commit -m x"),
        ("git commit -m x", '$"git" commit -m x'),
        ("git commit --amend", "$'git' commit $'--amend'"),
        ("git -C /r commit -m x", "$'git' -C $'/r' commit -m x"),
        ("env git commit -m x", "env $'git' commit -m x"),
        ("gh pr merge 1", "$'gh' pr merge 1"),
        ("gh pr merge 1", '$"gh" pr $\'merge\' 1'),
        ("gh pr create", "$'gh' pr create"),
        ("git merge t", "$'git' merge t"),
        ("git pull", "$'git' $'pull'"),
        ("bash -c 'git commit -m x'", "bash -c $'git commit -m x'"),
        ("echo \"$(git commit -m x)\"", "echo \"$($'git' commit -m x)\""),
        ("echo `git commit -m x`", "echo `$'git' commit -m x`")):
    check(read(quoted) == read(plain), "as plain  " + quoted, (read(quoted), read(plain)))

print("=== B. data, and words bash does not decode, read as before ===")
NONE = ((False, "", False, ""), (False, "", "", ""), (False, "", "", ""), ("", "", [], "", 0, []))
for c in ("echo $'git commit -m x'", "printf '%s' $'gh pr merge 1'", "$'git commit' -m x",
          "echo \"$'git' commit\"", "\"$'git'\" commit -m x", "echo '$'\"'\"'git commit'",
          "$'git' status", "git log --grep=$'commit'", "# $'\\ngit commit -m x'",
          "echo \\$'git' commit"):
    check(read(c) == NONE, "unchanged  " + c, read(c))

# Escapes are bytes: \xc3\xa9 is one character, so the scope names the directory git uses.
r = g.git_commit("$'git' -C $'/r/\\xc3\\xa9' commit -m x", True)
check(r[:2] == (True, "/r/" + chr(0xe9)), "bytes  -C $'/r/\\xc3\\xa9'", r)
# Here-document bodies are data: an apostrophe in one does not change how the command after
# it reads (main misses the plain spelling after an unquoted body too; that is not this test's).
for body in ("cat <<EOF\nit's\nEOF\n", "cat <<'EOF'\nit's\nEOF\n", "cat <<-EOF\n\tit's\n\tEOF\n",
             "cat <<\"E F\"\nit's\nE F\n"):
    q, p = body + "$'git' commit -m x", body + "git commit -m x"
    check(read(q) == read(p), "heredoc  " + q.replace("\n", "\\n"), (read(q), read(p)))
check(g.git_commit("cat <<'EOF'\nit's\nEOF\n$'git' commit -m x")[0], "heredoc  quoted body, then a commit")
# A program the shell hands to another shell is decoded at its own level.
for c, f in (("bash -c \"$'git' commit -m x\"", lambda c: g.git_commit(c)[0]),
             ("sh -c \"echo; $'gh' pr merge 1\"", lambda c: g.gh_pr(c, "merge")[0]),
             ("bash -c \"bash -c \\\"$'git' merge t\\\"\"", lambda c: g.git_ref_op(c)[0] == "merge"),
             ("echo \"$($'gh' pr merge 1)\"", lambda c: g.gh_pr(c, "merge")[0])):
    check(f(c), "nested  " + c)

print("=== A2. the merge gate's other questions read the decoded word too ===")
check(g.gh_pr_count("$'gh' pr merge 1", "merge") == 1, "count  $'gh' pr merge 1")
check(g.gh_pr_count("gh pr merge 1; $'\\x67h' pr merge 2", "merge") == 2, "count  two merges")
check(g.gh_pr_auto_merge("$'gh' pr merge 1 $'--auto'", "merge"), "auto  $'--auto'")
check(g.gh_pr_repo_override("$'gh' pr merge 1 $'-R' o/r", "merge"), "override  $'-R'")
check(not g.gh_pr_auto_merge("$'gh' pr merge 1", "merge"), "no auto  $'gh' pr merge 1")

print("=== B2. review round 2 ===")
check(g.git_commit("git commit $'--amend'", True) == (True, "", True, ""), "amend alone  git commit $'--amend'",
      g.git_commit("git commit $'--amend'", True))
# A quoted assignment-shaped word is a program name to bash; it reads as its single-quoted
# spelling does on main (an over-block there, not a new one).
check(g.git_commit("$'FOO=bar' git commit -m x", True) == g.git_commit("'FOO=bar' git commit -m x", True),
      "assignment-shaped  $'FOO=bar' git commit")
check(g.git_commit("echo a\\ #tag; $'git' commit -m x")[0], "escaped blank, then #  echo a\\ #tag; $'git' commit")
check(not g.git_commit("echo a #tag; $'git' commit -m x")[0], "a real comment  echo a #tag; $'git' commit")

# Arithmetic is not a here-document: the command on the next line is still read.
check(g.git_commit("(( v = 1 << 2 ))\n$'git' commit -m x")[0], "arithmetic  (( v = 1 << 2 )) then $'git' commit")

print("=== C. two readings that disagree refuse ===")
r = g.git_commit("$'git' -C /b commit -m x; git -C /a commit -m x", True)
check(r[0] and r[3] == g._TORN_SCOPE, "commit scope torn", r)
r = g.git_ref_op("git merge a; $'git' merge b", True)
check(r[:3] == ("merge", "", [g.REF_OP_UNRESOLVABLE]), "merge refused", r)
# An unclosed quote leaves the exact reading alone, as before.
# An unclosed quote later on keeps what came before: bash runs those commands first.
check(g.git_commit("$'git' commit -m x\necho 'oops")[0], "unclosed later  $'git' commit, then echo 'oops")
# Adjacent subshells are not arithmetic, and a quoted word escaped for an inner shell is found.
check(g.git_commit("((echo ok); echo done)\n$'git' commit -m x")[0], "subshells  ((echo ok); echo done)")
check(g.git_commit("((echo a); ($'git' commit -m x))")[0], "subshells  ((echo a); ($'git' commit))")
check(g.git_commit("bash -c \"\\$'git' commit -m x\"")[0], "inner-shell escape  bash -c \"\\$'git' commit\"")
# At the top level a backslash makes the dollar literal: \$'git' runs a program named $git.
check(not g.git_commit("\\$'git' commit -m x")[0], "top-level escape  \\$'git' commit")
check(not g.git_commit("echo \"$(\\$'git' commit -m x)\"")[0], "substitution escape  $(\\$'git' commit)")
# A word left undecoded does not stop the words after it.
check(g.git_commit("echo $'\u00e9'; $'git' commit -m x")[0], "locale word, then $'git' commit")
check(g.git_commit("echo $'a\\\\\\nb'; $'git' commit -m x")[0], "backslash-newline word, then $'git' commit")
# A quoted here-document reaches bash as written: its \$'git' is a program named $git.
check(not g.git_commit("bash <<'EOF'\n\\$'git' commit -m x\nEOF")[0], "quoted heredoc escape  \\$'git' commit")
# `<<-` takes one hyphen: a body ended by -END is still skipped.
q, p = "cat <<--END\nit's\n-END\n$'git' commit -m x", "cat <<--END\nit's\n-END\ngit commit -m x"
check(read(q) == read(p), "heredoc  <<--END", (read(q), read(p)))
# A non-ASCII \u escape: bash 3.2 keeps it as written, 4.2+ decodes it; a scope through it refuses.
r = g.git_commit("$'git' -C $'/r/\\u00e9' commit -m x", True)
check(r[0] and r[1] != "/r/" + chr(0xe9) and ("$" in r[1] or r[3] != ""), "locale  -C non-ASCII escape", r)
# An ASCII \u escape spells the command on bash 4.2+ but not on 3.2: found, and refused.
r = g.git_commit("$'\\u0067it' commit -m x", True)
check(r[0] and r[3] == g._TORN_SCOPE, "version-dependent  $'\\u0067it' commit", r)
r = g.git_ref_op("$'\\u0067it' merge t", True)
check(r[:3] == ("merge", "", [g.REF_OP_UNRESOLVABLE]), "version-dependent  merge", r)
# The same escape in a commit message changes nothing the gate checks.
check(g.git_commit("git commit -m $'\\u0041'", True) == (True, "", False, ""), "version-dependent message  git commit -m $'\\u0041'")
r = g.git_commit("$'git' -C $'/r\\u0000x' commit -m x", True)
check(r[0] and r[1] != "/r", "version-dependent NUL  -C $'/r\\u0000x'", r)
# Only a command or scope the versions read differently refuses: a message is not one.
check(g.git_commit("$'git' commit -m $'\\u0041'", True) == (True, "", False, ""), "version-dependent message  $'git' commit -m $'\\u0041'")
r = g.gh_pr("gh pr merge $'\\u0031'", "merge", True)
check(r[0] and r[3] == g._TORN_SCOPE, "version-dependent PR number  gh pr merge $'\\u0031'", r)
# A backslash the parent passes literally (single quotes, a decoded word) stays: a program named $git.
# Over-block kept: a backslash the parent passes literally is dropped too (a program named $git).
check(g.git_commit("bash -c '\\$\"git\" commit'")[0], "literal backslash (over-block)  bash -c '\\$\"git\" commit'")
check(g.git_commit("bash -c '\\$'\"'\"'git'\"'\"' commit'")[0], "literal backslash, quote-spliced (over-block)")
check(g.gh_pr("bash -c $'\\\\$\\'gh\\' pr merge 1'", "merge")[0], "literal backslash from a decoded word (over-block)")
check(g.git_commit("printf '%s' \"\\$'x'\"; bash -c '\\$\"git\" commit'")[0], "literal backslash beside an escaped one in double quotes (over-block)")
# A continuation inside $'…' is kept by bash and joined by the readers: no trusted path.
r = g.git_commit("git -C $'/r\\\nx' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "continuation inside $'…' in -C", r)
check(g.git_commit("git commit \\\n -m $'a\\nb'", True) == (True, "", False, ""), "continuation outside $'…'")
check(g.git_commit("git commit -m $'a\\\nb'", True) == (True, "", False, ""), "continuation inside $'…' in a message")
r = g.git_commit("git -C $'/repo' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "git -C $'/repo' commit: torn (over-block kept)", r)
r = g.git_commit("$'git' -C work commit; git -C '$work' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "two invocations, work and $work", r)
# Over-blocks kept: the exact reading marks these operands unresolvable, and that stands.
r = g.git_commit("cd $'/repo' && git commit", True)
check(r[0] and r[3] != "", "cd $'/repo' && git commit: no trusted scope", r)
check(g.git_ref_op("git merge $'feature'", True)[:3] == ("merge", "", [g.REF_OP_UNRESOLVABLE]), "git merge $'feature': unresolvable", g.git_ref_op("git merge $'feature'", True))
check(g.git_ref_op("git -C $'/repo' merge feature", True)[:3] == ("merge", "", [g.REF_OP_UNRESOLVABLE]), "git -C $'/repo' merge feature: unresolvable", g.git_ref_op("git -C $'/repo' merge feature", True))
r = g.git_commit("$'git' -C /work/ab commit; git -C '/work/a$b' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "two invocations, paths alike but for a $", r)
r = g.git_commit("$'git' -C /other commit; git -C '$x' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "two invocations, a literal $ in one path", r)
many = "; ".join(["bash -c 'echo ok'"] * 9)
check(g.git_commit("printf '%s' \"\\$'x'\"; " + many + "; bash -c '\\$\"git\" commit'")[0], "literal backslash, many payloads (over-block)")
r = g.git_commit("$'git' -C $'/r\\\nx' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "continuation inside $'…' in -C, quoted command word", r)
r = g.git_ref_op("$'git' -C $'/r\\\nx' merge t", True)
check(r[:3] == ("merge", "", [g.REF_OP_UNRESOLVABLE]), "continuation inside $'…', merge", r)
# 3.2 keeps only the backslash of a final \c.
r = g.git_commit("git -C $'/r\\c' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "final \\c in -C", r)
# A dollar-quoted operand in arithmetic: its << is a shift, and a later command is still read.
check(g.git_commit("(( n = 1 << 2 + $'1' ))\n$'git' commit -m x")[0], "arithmetic with $'1', then $'git' commit")
# Mixed versions: 3.2 keeps the outer \u0067 as written, a newer child bash decodes it.
check(g.git_commit("bash -c $'$\\'\\x5cu0067it\\' commit; echo \\\u0041'")[0], "mixed versions across a nested bash")
# A word that decodes to a backslash-newline is left as written: its path is not trusted.
r = g.git_commit("git -C $'/r\\\\\\nx' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "decoded backslash-newline in -C", r)
# Probes from review: both run git commit.
check(g.git_commit("echo ''\\$'git' commit; bash -c \"\\$'git' commit\"")[0], "same payload text earlier in single quotes")
check(g.git_commit("((echo $'a'); cat <<EOF\nit's\nEOF\n(echo b))\n$'git' commit -m x")[0], "subshells with a here-document, then $'git' commit")
# An escape spelled by decoding the outer word is read both ways in the program it hands on.
r = g.git_commit("bash -c $'$\\'\\x5cu0067it\\' commit'", True)
check(r[0] and r[1] == "", "spelled version escape  bash -c $'$\\'\\x5cu0067it\\' commit'", r)
r = g.git_commit("bash -c $'git -C $\\'/r\\x5cu00e9\\' commit'", True)
check(r[0] and r[1] == "" and r[3] != "", "spelled version escape in -C: no trusted scope", r)
# Past U+10FFFF, bash 4.2+ still emits bytes; the 3.2 reading keeps the escape: no trusted path.
r = g.git_commit("git -C $'/r/\\U00110000' commit", True)
check(r[0] and r[3] == g._TORN_SCOPE, "out-of-range escape in -C", r)
# A non-ASCII escape later in a payload keeps the conversions before it.
check(g.git_commit("bash -c $'\\x67it commit -m \\u00e9'")[0], "payload  bash -c $'\\x67it commit -m \\u00e9'")
check(g.gh_pr("bash -c \"\\$\\\"gh\\\" pr merge 1\"", "merge")[0], "inner-shell escape  bash -c \"\\$\\\"gh\\\" pr merge 1\"")
# A substitution the parent expands runs before the program it hands on, and first-match
# readers take its target, as on main.
r = g.gh_pr("bash -c 'gh pr merge 1 -R o/a' \"$(gh pr merge 2 -R o/b)\"", "merge", True)
check(r[2] == "2", "substitution read before payload  gh pr merge", r)
r = g.git_ref_op("bash -c 'git -C /a merge --ff-only x' \"$(git -C /b merge --ff-only z)\"", True)
check(r[2][:1] == ["z"], "substitution read before payload  git merge", r)

print("=== G. security review of the pushed commit ===")
# An unquoted here-document body fed to a shell is a program of its own.
check(g.git_commit("bash <<EOF\n$'git' commit -m x\nEOF")[0], "here-document to bash  $'git' commit")
check(g.gh_pr("sh <<EOF\n$'gh' pr merge 1\nEOF", "merge")[0], "here-document to sh  $'gh' pr merge 1")
# The line after a here-document body starts a command: its (( … << … )) is arithmetic.
check(g.git_commit("cat <<EOF\nx\nEOF\n(( x = 1 << 2 ))\n$'git' commit -m x")[0], "here-document, arithmetic, then $'git' commit")
# A quote before the first )) means adjacent subshells, as bash reads them.
check(g.git_commit("((echo '))'); $'git' commit -m x)")[0], "subshells  ((echo '))'); $'git' commit)")
check(g.git_commit("((echo \"))\"); $'git' commit -m x)")[0], "subshells  ((echo \"))\"); $'git' commit)")
# Each body is its own program, read after the shell removes the backslashes it removes.
check(g.git_commit("bash <<A; bash <<B\necho '\nA\n$'git' commit -m x\nB")[0], "two bodies on one line, the first with a lone quote")
check(g.git_commit("bash <<EOF\n$'\\\\x67it' commit -m x\nEOF")[0], "body  $'\\\\x67it' (the shell halves the pair)")
check(g.git_commit("bash <<-EOF\n\tcat <<'X'\n\t'\n\tX\n\t$'git' commit\nEOF")[0], "<<- body: leading tabs stripped")
check(g.git_commit("(( x = \"1\" << 2 )); cat <<END; bash <<EOF\n'\nEND\n$'git' commit\nEOF")[0], "bodies as the shift reading splits them")
check(g.git_commit("cat <<A; cat <<'B'; bash <<C\nx\nA\n'\nB\n$'git' commit\nC")[0], "a quoted body kept after an unquoted opener")
# Bodies are counted as bash runs them: a plain body once, a repeated one each time.
check(g.gh_pr_count("echo $'x'; bash <<EOF\ngh pr merge 1\nEOF", "merge") == 1, "count  a plain body is read once")
check(g.gh_pr_count("bash <<EOF\n$'gh' pr merge 1\nEOF", "merge") == 1, "count  a quoted body")
# A substitution in a body is read where the outer shell runs it, before any backslash removal.
check(g.git_commit("cat <<EOF\n$(echo \"\\\\\"; $'git' commit)\nEOF")[0], "substitution in a body  $(echo \"\\\\\"; $'git' commit)")
check(g.gh_pr_count("(( x = \"1\" << 2 )); cat <<Q; bash <<A; cat <<X; bash <<B\n'\nQ\n$'gh' pr merge 1\nA\n2\nQ\nA\nX\n$'gh' pr merge 1\nB", "merge") >= 2,
      "count  the same body twice in the shift reading")

# A body inside a nested program is read too, as a leaf: decoded, its own bodies read the same way.
check(g.git_commit("x=$(bash <<EOF\n$'git' commit -m x\nEOF\n)")[0], "nested  $(bash <<EOF $'git' commit)")
check(g.git_commit("bash -c \"bash <<EOF\n\\$'git' commit -m x\nEOF\"")[0], "nested  bash -c \"bash <<EOF $'git' commit\"")
check(g.git_commit("x=$(bash <<EOF\nbash <<B\n$'git' commit\nB\nEOF\n)")[0], "nested twice  $(bash <<EOF bash <<B $'git' commit)")
check(g.git_commit("x=$(bash <<EOF\n$'\\x67it' commit\nEOF\n)")[0], "nested  $(bash <<EOF $'\\x67it' commit)")
check(g.gh_pr_count("x=$(bash <<EOF\n$'gh' pr merge 1\nEOF\n)", "merge") == 1, "count  a nested body once")
check(g.gh_pr_count("gh pr merge 1 --body \"$(cat <<'EOF'\nx $'y'\nEOF\n)\"", "merge") == 1, "count  a quoted body in a substitution adds nothing")

# A leaf reads the payloads its decoding reveals, as leaves.
check(g.git_commit("x=$(bash <<EOF\nbash -c $'git commit -m x'\nEOF\n)")[0], "nested  $(bash <<EOF bash -c $'git commit')")
check(g.git_commit("x=$(bash <<EOF\n$'bash' -c $'\\x67it commit'\nEOF\n)")[0], "nested  $(bash <<EOF $'bash' -c $'\\x67it commit')")
check(g.git_commit("bash -c \"bash <<EOF\nbash -c \\$'git commit -m x'\nEOF\"")[0], "nested  bash -c \"bash <<EOF bash -c \\$'git commit'\"")

# A payload a leaf reveals is read in full: its substitutions and quoted bodies run too.
check(g.git_commit("x=$(bash <<EOF\nbash -c $'echo \\x24(git commit)'\nEOF\n)")[0], "nested payload  \\x24(git commit)")
check(g.git_commit("x=$(bash <<EOF\nbash -c $'echo \\x60git commit\\x60'\nEOF\n)")[0], "nested payload  \\x60git commit\\x60")
check(g.git_commit("x=$(bash <<EOF\nbash -c $'bash <<\\x27Q\\x27\\ngit commit\\nQ'\nEOF\n)")[0], "nested payload  quoted body spelled in escapes")

print("=== F. the decoder matches /bin/bash byte for byte ===")
import os
import random
import subprocess
rnd = random.Random(1400)
ATOMS = ["a", "Z", " ", '"', "\\\\", "\\'", '\\"', "\\n", "\\t", "\\e", "\\a", "\\x41", "\\x7", "\\xc3\\xa9",
         "\\101", "\\7", "\\0101", "\\cA", "\\c?", "\\q", chr(0xe9), "%", "\\x", "\\xg",
         "\\u0067", "\\u00e9", "\\u0000", "\\U0001f600",
         "\\uD800", "\\U00110000", "\\U7FFFFFFF", "\\U80000000", "\\u0b", "\\c"]
bodies = ["".join(rnd.choice(ATOMS) for _ in range(rnd.randint(1, 6))) for _ in range(400)]
script = "".join("printf '%%s\\0' $'%s'\n" % b for b in bodies)
def text(b, v3):
    try:
        return g._ansi_c_text(b, v3).encode("utf-8", "surrogateescape")
    except UnicodeError:          # a word the decoder leaves as written on purpose
        return None
# /bin/bash is 3.2 on macOS; a bash 4.2+ beside it checks the other reading.
# A UTF-8 locale for the 4.2+ readings of a non-ASCII escape (C.UTF-8 on Linux, en_US on macOS).
locs = subprocess.run(["locale", "-a"], capture_output=True, text=True).stdout.split()
utf8 = next((l for l in ["C.UTF-8", "C.utf8", "en_US.UTF-8", "en_US.utf8"] if l in locs), None)
for sh in ["/bin/bash", "/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/usr/bin/bash"]:
    if not os.access(sh, os.X_OK) or (sh == "/usr/bin/bash" and os.path.realpath(sh) == "/bin/bash"):
        continue
    v = subprocess.run([sh, "-c", "echo $BASH_VERSION"], capture_output=True, text=True).stdout
    v3 = v.startswith(("3.", "4.0", "4.1"))
    if not v3 and not utf8:
        print("  skip  %s: no UTF-8 locale installed" % v.strip())
        continue
    out = subprocess.run([sh, "-c", script], capture_output=True, env={"LC_ALL": utf8 or "C"}).stdout
    got = out.split(b"\0")[:-1]
    bad = [(b, want, text(b, v3)) for b, want in zip(bodies, got) if text(b, v3) not in (None, want)]
    check(sum(text(b, v3) is not None for b in bodies) > 300, "most random bodies are decoded  " + v.strip())
    check(len(got) == len(bodies) and not bad, "%d random bodies  %s" % (len(bodies), v.strip()), (len(got), bad[:3]))

print()
print("════ ansi-c-command-word-1400 (detector): %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
# ── D. the gates themselves, end to end: a quoted merge or commit is refused as the
#       plain one is, and a quoted read-only command is let through.
PASS=0
FAIL=0
ISO_STATE=".claude-test-1400-$$"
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
    if ! out=$(cd "$REPO_ROOT" && printf '%s' "$payload" | bash "$REPO_ROOT/hooks/gate-scripts/$GATE" 2>/dev/null); then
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

check_gate() {  # <plain command> <quoted command> <expected> [<text the block reason holds>]
    local lo re lr
    verdict "$1"; lo=$V; lr=$R
    verdict "$2"; re=$V
    # A quoted block must be refused for the reason the plain one is, and that reason
    # must be the check's own (not an unrelated configuration block).
    if [[ "$lo" == "$3" && "$re" == "$3" && "$lr" == "$R" && "$R" == *"${4:-}"* ]]; then
        printf "  ok    gate %s  %s\n" "$3" "$2"; PASS=$((PASS + 1))
    else
        printf "  FAIL  gate  %s :: plain=%s quoted=%s want=%s\n" "$2" "$lo" "$re" "$3"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== D. the gates end to end ==="
GATE=ref-ff-gate.sh
check_gate 'git merge feature' "\$'git' merge feature" block 'FAST-FORWARD the protected branch'
check_gate 'git merge --ff-only feature' "\$'\\x67it' merge --ff-only feature" block 'FAST-FORWARD the protected branch'
check_gate 'git status' "\$'git' status" allow
GATE=pre-merge-gate.sh
check_gate 'gh pr merge 1' "\$'\\x67h' pr merge 1" block 'pr-grind has not declared this PR clean'
GATE=pre-pr-gate.sh
check_gate 'gh pr create' "\$'\\x67h' pr create" block 'Code review required before creating a PR'
GATE=pre-commit-gate.sh
check_gate 'git commit -m x' "\$'\\147it' commit -m x" block 'Code review required before committing'
check_gate 'git commit -m x' "\$'git' commit -m x" block 'Code review required before committing'
check_gate 'git commit -m x' "bash -c \$'git commit -m x'" block 'Code review required before committing'

# ── E. the post hooks spend the marker for a quoted commit or PR create as for the plain one.
consumed() {  # <hook> <marker> <command> <tool output>: prints gone or kept
    local payload rc
    printf 'x\n' > "$REPO/$ISO_STATE/$2" && [[ -s "$REPO/$ISO_STATE/$2" ]] || { echo unset; return; }
    payload=$(python3 -c '
import json, sys
print(json.dumps({"tool_name": "Bash", "cwd": sys.argv[1], "tool_input": {"command": sys.argv[2]},
                  "tool_response": {"stdout": sys.argv[3], "exit_code": 0},
                  "tool_output": {"output": sys.argv[3]}}))' "$REPO" "$3" "$4")
    (cd "$REPO_ROOT" && printf '%s' "$payload" | bash "hooks/gate-scripts/$1" >/dev/null 2>&1); rc=$?
    if [[ $rc -ne 0 ]]; then echo "exit$rc"; elif [[ -e "$REPO/$ISO_STATE/$2" ]]; then echo kept; else echo gone; fi
    rm -f "$REPO/$ISO_STATE/$2"
}
check_consumed() {  # <hook> <marker> <plain> <quoted> <tool output>
    local p q
    p=$(consumed "$1" "$2" "$3" "$5"); q=$(consumed "$1" "$2" "$4" "$5")
    if [[ "$p" == gone && "$q" == gone ]]; then
        printf "  ok    consumed  %s\n" "$4"; PASS=$((PASS + 1))
    else
        printf "  FAIL  consumed  %s :: plain=%s quoted=%s\n" "$4" "$p" "$q"; FAIL=$((FAIL + 1))
    fi
}
echo "=== E. the post hooks ==="
check_consumed post-commit-consume-marker.sh litmus-passed.local 'git commit -m x' \
    "\$'\\x67it' commit -m x" '[main 1234abc] x'
check_consumed post-pr-consume-marker.sh pr-review-passed.local 'gh pr create' \
    "\$'\\x67h' pr create" 'https://github.com/o/r/pull/5'
echo
echo "════ ansi-c-command-word-1400 (gate): $PASS passed, $FAIL failed ════"
[[ "$FAIL" -eq 0 ]]
