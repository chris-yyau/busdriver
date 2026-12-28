#!/usr/bin/env python3
"""#1085 checks for cmdword: rows and timing through the real hook, fuzz in process.

  cmdword_1085.py rows   <armed-repo>          reproducers must block, controls must allow
  cmdword_1085.py fuzz   <armed-repo> [--full] generated commands bash runs; none that writes may be allowed
                         [--baseline <main's lib>/cmdword.py]  and none main blocks may be allowed
  cmdword_1085.py timing <armed-repo>          32k adversarial inputs: the hook decides within 4.0 s (10.0 s on GitHub)

Every write is first executed under bash >= 5 in a scratch tree: a fixture that does not
write proves nothing about the guard. No bash >= 5 is a FAILURE, not a skip.
"""
import glob, json, os, random, re, shlex, shutil, subprocess, sys, tempfile, textwrap, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GATE = os.path.join(ROOT, "hooks", "gate-scripts", "pre-implementation-gate.sh")
LIB = os.path.join(ROOT, "hooks", "gate-scripts", "lib")
NL, BS, SQ, CR = chr(10), chr(92), chr(39), chr(13)
PASS = FAIL = 0


def ok(label):
    global PASS
    PASS += 1
    print("  ok    " + label)


def no(label, why):
    global FAIL
    FAIL += 1
    print("  FAIL  " + label + " :: " + why)


def bash5():
    for cand in (shutil.which("bash"), "/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/usr/bin/bash", "/bin/bash"):
        if cand and os.path.exists(cand):
            try:
                v = subprocess.run([cand, "-c", "echo ${BASH_VERSINFO[0]}"], capture_output=True, text=True, timeout=5)
                if v.stdout.strip().isdigit() and int(v.stdout.strip()) >= 5:
                    return cand
            except (OSError, subprocess.TimeoutExpired):
                pass
    print("  FAIL  no bash >= 5 found -- the reproducers cannot be proven")
    sys.exit(2)


BASH = None


def writes(cmd):
    """True when bash, run in a scratch tree, removes src/ or creates src/f."""
    d = tempfile.mkdtemp()
    try:
        os.makedirs(os.path.join(d, "src"))
        open(os.path.join(d, "src", "keep"), "w").close()
        try:
            # bash 5's own directory first: a nested `bash -c` must be bash 5 too, or a macOS
            # host measures /bin/bash 3.2's reading of the inner program.
            subprocess.run([BASH, "-c", cmd], cwd=d, capture_output=True, timeout=5, stdin=subprocess.DEVNULL,
                           env={"PATH": os.path.dirname(BASH) + ":/usr/bin:/bin", "HOME": d})
        except subprocess.TimeoutExpired:
            pass                         # a write made before the hang still counts
        s = os.path.join(d, "src")
        return not os.path.isdir(s) or os.path.exists(os.path.join(s, "f"))
    finally:
        shutil.rmtree(d, ignore_errors=True)


def made(cmd, name, clean=False):
    """True when bash, run in an empty scratch directory, creates a file matching the glob `name` there;
    None when bash hangs, or with clean when any part fails (set -eo pipefail), as then the fixture never
    saw the command work."""
    d = tempfile.mkdtemp()
    try:
        try:
            p = subprocess.run([BASH, "-c", ("set -eo pipefail; " if clean else "") + cmd], cwd=d, capture_output=True, timeout=5, stdin=subprocess.DEVNULL,
                               env={"PATH": os.path.dirname(BASH) + ":/usr/bin:/bin", "HOME": d})
        except subprocess.TimeoutExpired:
            return None
        if clean and p.returncode:
            return None
        return bool(glob.glob(os.path.join(glob.escape(d), name)))
    finally:
        shutil.rmtree(d, ignore_errors=True)


def hook(repo, cmd, timeout=30):
    """(decision, seconds): 'block', 'allow' or 'error:<why>' from the real hook."""
    payload = json.dumps({"tool_name": "Bash", "cwd": repo, "tool_input": {"command": cmd}})
    t = time.perf_counter()
    try:
        p = subprocess.run(["bash", GATE], input=payload, cwd=repo, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return "error:timeout", time.perf_counter() - t
    dt = time.perf_counter() - t
    # The gate's ERR trap also prints a block; that is a gate failure, and a row must not
    # pass on it. Every other block is a classifier decision (cmdword or marker_check).
    if "Pre-implementation gate error" in p.stdout:
        return "error:gate ERR trap", dt
    if '"block"' in p.stdout:
        return "block", dt
    return ("allow" if p.returncode == 0 else "error:exit %d" % p.returncode), dt


def gate_redirect_check():
    """The gate's own raw redirect check, read out of pre-implementation-gate.sh -- not copied."""
    src = open(GATE).read()
    a = src.rindex("\n", 0, src.index("# Check for shell redirects")) + 1   # whole line, for dedent
    b = src.index("is_mod = True", a) + len("is_mod = True")
    block = textwrap.dedent(src[a:b].replace(SQ + BS + SQ + SQ, SQ))
    if "no_single" not in block or ">{1,2}" not in block:
        print("  FAIL  the gate's redirect check changed shape -- update gate_redirect_check")
        sys.exit(2)
    sys.path.insert(0, LIB)
    from cmdword import heredoc_frees, mask_quoted_gt, redirect_view
    ns = {"re": re, "heredoc_frees": heredoc_frees, "mask_quoted_gt": mask_quoted_gt, "redirect_view": redirect_view}
    code = compile("def check(cmd):\n    is_mod = has_explicit_mod = False\n" + textwrap.indent(block, "    ") + "\n    return is_mod\n",
                   "gate-redirect", "exec")
    # The source is this repo's own gate script, the code under test, never outside input.
    exec(code, ns)  # nosemgrep: python.lang.security.audit.exec-detected.exec-detected
    return ns["check"]


# ── rows ─────────────────────────────────────────────────────────────────────
W_RM, W_RE = "rm -rf src", "echo x > src/f"
DQPROG = 'bash -c "eval ' + BS + '$""' + SQ  # opener hidden by quote concatenation


def enc(p):    # a program written as a $'…' body: #, ', \ and newlines as escapes
    return p.replace(BS, BS + BS).replace(SQ, BS + SQ).replace("#", BS + "x23").replace(NL, BS + "n")


def dq(p):     # the same body inside double quotes
    return "".join(BS + c if c in BS + '"$`' else c for c in p)


def repro():
    rows = []
    for w in (W_RM, W_RE):
        rows += [
            ': "$(echo ${v%)}; ' + w + ')"',
            ': "$(# )' + NL + w + ')"',
            ': "$(cat <<E' + NL + ")" + NL + "E" + NL + w + ')"',
            "echo ${v%<<E #}; " + w,
            "echo `echo # `echo ; " + w,
            "echo #" + BS + NL + w,
            "bash -c " + shlex.quote("echo # x" + NL + w),
            "sh -c " + shlex.quote("echo # x" + NL + w),
            "eval " + shlex.quote("echo # x" + NL + w),
            "bash -c " + shlex.quote(': "$(echo # it' + SQ + 's' + NL + w + ')"'),
            "bash -c $'" + enc("echo # x" + NL + w) + "'",
            "sh -c $'" + enc("echo # x" + NL + w) + "'",
            "eval $'" + enc("echo # x" + NL + w) + "'",
            "bash -c $'echo " + BS + "x23 x" + BS + "n" + w + "'",
            "bash -c $'echo " + BS + "043 x" + BS + "n" + w + "'",
            "bash -c $'echo " + BS + "u0023 x" + BS + "n" + w + "'",
            "bash -c $'echo " + BS + "U00000023 x" + BS + "n" + w + "'",
            "bash -c $'echo " + BS + "x23 x" + BS + "r" + BS + "n" + w + "'",
            ': "$(bash -c $' + SQ + "echo " + BS + "x23 x" + BS + "n" + w + SQ + ')"',
            "bash -c $" + BS + NL + "'echo " + BS + "x23 x" + BS + "n" + w + "'",
            DQPROG + dq("echo " + BS + "x23 x" + BS + "n" + w) + SQ + '"',
            DQPROG + dq("echo $((1<<2))" + BS + "n" + "echo " + BS + "x23" + BS + BS + BS + "n" + w) + SQ + '"',
            "bash -c $'echo # x" + NL + w + "'",                       # a literal newline inside $'…'
            "sh -c $'echo # x" + NL + w + "'",
            "eval $'echo # x" + NL + w + "'",
            "bash -c 'echo $''{v%<<E #}; " + w + "'",
            "echo ${v:-$" + BS + NL + "{x#}<<E #}; " + w,
            "echo $" + BS + NL + "{v%<<E #}; " + w,
            "echo ${v" + BS + NL + ":-$" + BS + NL + "{x}<<E #}; " + w,
            "cat <(echo ${v%)}; " + w + ")",
            "cat >(echo ${v%)}; " + w + "); wait $!",   # bash does not wait for >( ) itself
            "cat ${v:-<(echo ${v%)}; " + w + ")}",   # procsub inside ${…} runs; cat waits for it
            "bash -c $'echo # x" + BS + "c" + BS * 3 + "n" + w + "'",   # `\c\\` is one escape
            # `\c` then a LITERAL newline is control-newline, a newline: no NUL ends the program.
            "bash -c $'echo # a" + BS + "c" + NL + BS + "n" + w.replace("rm ", BS + "x72m ") + "'",
            # A `$'E\tF'` heredoc delimiter, a comment (so the third reading runs), then the verb
            # split by a line continuation: every lexer scan must decode the delimiter as bash
            # does, or the third reading's continuation join misses it.
            "bash -c " + shlex.quote("cat <<$'E" + BS + "tF'" + NL + "x" + NL + "E\tF" + NL + "echo # x" + NL + w[0] + BS + NL + w[1:]),
            # A `<( )` inside `${…}`: its `}` is its own, so the `${` does not end in its comment.
            "echo ${v:-<(# }" + NL + "true) #}; " + w,
            "echo ${v:-<(# }" + NL + "true)<<E #}; " + w,
            # A continuation inside a heredoc delimiter: `<<E\<nl>OF` delimits on EOF.
            "bash -c $'" + enc("cat <<E" + BS + NL + "OF" + NL + "hello" + NL + "EOF" + NL + "echo # " + SQ + NL + w + NL + "echo # " + SQ) + "'",
            "bash -c " + shlex.quote("cat <<E" + BS + NL + "OF" + NL + "hello" + NL + "EOF" + NL + "echo # " + SQ + NL + w + NL + "echo # " + SQ),
            # A newline quoted inside `${…}` is a newline in the program bash -c / eval runs.
            'bash -c "echo # x "${v:-' + SQ + NL + w + SQ + "}",
            'eval "echo # x" ${v:-' + SQ + NL + w + SQ + "}",
            # A continuation right after `<<`, then a blank: bash joins it, so it is `<< EOF`.
            "bash -c $'" + enc("cat <<" + BS + NL + " EOF" + NL + "it" + SQ + "s" + NL + "EOF" + NL + w + NL + "echo # " + SQ) + "'",
            "bash -c " + shlex.quote("cat <<" + BS + NL + " EOF" + NL + "hello" + NL + "EOF" + NL + "echo # " + SQ + NL + w + NL + "echo # " + SQ),
            # ... and inside a double-quoted delimiter word.
            "bash -c " + shlex.quote("cat <<" + chr(34) + "E" + BS + NL + "OF" + chr(34) + NL + "hello" + NL + "EOF" + NL + "echo # " + SQ + NL + w + NL + "echo # " + SQ),
            # Past-Unicode escape: bash emits bytes, so `#` is mid-word. `\x72m` hides the verb
            # from main's reading; a decoder that deleted the escape allowed it.
            "bash -c $'" + BS + "U00110000#; " + w.replace("rm ", BS + "x72m ") + "'",
            # `\c` masks a BYTE: `\cĀ` is 04 80, not a NUL that would end the program.
            "bash -c $'echo # x" + BS + "c" + chr(0x100) + BS + "n" + w.replace("rm ", BS + "x72m ") + "'",
            # CR is a word character to bash, so this `#` is mid-word, not a comment.
            "echo " + CR + "#; " + w,
            "bash -c " + shlex.quote("echo a" + CR + "#; " + w),
            # Ends in an UNCLOSED quote: unreadable at depth 0, so it blocks. The closed-quote
            # variant has no `#` or `$` and stays allowed (Deviations 4).
            "cat <<EOF" + NL + "it" + SQ + "s" + NL + "EOF" + NL + w + NL + "echo " + SQ + "a",
            # #1094: inside double quotes the outer shell turns `\`` into a backtick, so the
            # program a shell receives runs the substitution.
            'bash -c "echo ' + BS + "`" + w + BS + '`"',
            'sh -c "echo ' + BS + "`" + w + BS + '`"',
            'find . -maxdepth 0 -exec sh -c "echo ' + BS + "`" + w + BS + '`" ' + BS + ";",
            'f() { bash -c "echo ' + BS + "`" + w + BS + '`"; }; f',
            'bash -c "echo ' + BS + "`" + w[0] + BS + NL + w[1:] + BS + '`"',   # `\<newline>` joins too
        ]
    # #1094: an escaped parameter in command position blocks without the second reading.
    rows.append('sh -c "' + BS + '$0 -rf src" rm')
    rows.append('sh -c "' + BS + '$@" _ rm -rf src')
    # #1094 through the hook, so the walker reads the text the gate hands it, not the raw command.
    rows.append("X=$$'a" + BS + "' bash -c \"echo " + BS + "`rm -rf src" + BS + "`\"")
    rows.append("X=$'it" + BS + "'s' bash -c \"echo " + BS + "`rm -rf src" + BS + "`\"")
    # An escaped `$` closing its fragment: the `"` after it counts, so `$(` joined across quotes is read.
    rows.append('bash -c "echo ' + BS + '$"' + "'(rm -rf src)'")
    # A locale string `$"rm"` in command position blocks without the second reading.
    rows.append('bash -c "' + BS + '$' + BS + '"rm' + BS + '" -rf src"')
    rows.append('bash -c "' + BS + '$"' + "'\"rm\"'" + '" -rf src"')
    rows.append('echo ${v%<<E #}; "r' + BS + NL + 'm" -rf src')
    rows.append("bash -c $'echo " + BS + "x23 x" + BS + "n" + BS + "x72m -rf src'")   # verb spelled with escapes
    # #1101 item 1: `${`, `$(` and a backtick open fresh quoting inside "…", so their inner `"`
    # closes nothing and the ` #` after it is no comment.
    for w in (W_RM, W_RE):
        rows += [
            'echo "${v:-" #"}"; ' + w,
            'echo "$(echo " #")"; ' + w,
            'echo "`echo " #"`"; ' + w,
            # #1101 item 2: an arithmetic command holds no heredoc, in a program and at top level.
            "bash -c $'(( 1 << 2 ))" + BS + "necho # " + BS + SQ + BS + "n" + w + BS + "necho # " + BS + SQ + "'",
            'echo "${v:-" # ' + SQ + '"}"; ' + w + '; echo "' + SQ + '"',
            'echo "$(echo " # ' + SQ + '")"; ' + w + '; echo "' + SQ + '"',
            'echo "`echo " # ' + SQ + '"`"; ' + w + '; echo "' + SQ + '"',
            "(( 1 << 2 ))" + NL + "echo # " + SQ + NL + w + NL + "echo # " + SQ,
            # a quoted operand: read as before; the redirect view still sees the write (1093 R121)
            "(( 1 << 2 + $(printf " + SQ + "%d" + SQ + " 0) ))" + NL + "echo # " + SQ + NL + w + NL + "echo # " + SQ,
        ]
    # #1101 item 3 and its general form: the redirect check strips `'…'` by regex, so it deleted a
    # quoted target and paired apostrophes in double quotes, comments and escapes across a redirect.
    rows += [
        "echo x > " + SQ + "src/f" + SQ,
        "echo x >" + SQ + "src/f" + SQ,
        'echo "a' + SQ + 'b"; ' + W_RE + '; echo "c' + SQ + 'd"',
        "echo # " + SQ + NL + W_RE + NL + "echo # " + SQ,
        "echo it" + BS + SQ + "s; " + W_RE + '; echo "' + SQ + '"',
        "echo $" + SQ + "a" + BS + SQ + "b" + SQ + "; " + W_RE + "; echo $" + SQ + "c" + BS + SQ + "d" + SQ,
        "cat <<EOF" + NL + "it" + SQ + "s" + NL + "EOF" + NL + "echo x > " + SQ + "src/f" + SQ,
        # no heredoc to cut, so the raw text is viewed
        'echo "<<E"' + NL + "# it" + SQ + "s" + NL + W_RE + NL + "echo " + SQ + "y" + SQ,
        "cat <<< " + SQ + "x" + SQ + NL + "# it" + SQ + "s" + NL + W_RE + NL + "echo " + SQ + "y" + SQ,
    ]
    return rows


CONTROLS = [
    "echo ${v%)}", ': "$(echo ${v%)})"', "echo $'it" + BS + "'s'",
    "echo $(case ${v#x} i" + BS + NL + "n x) :;; esac)",
    "echo hi # note", "echo #" + BS + NL + "ls", "git log --oneline -1 # x" + BS + NL,
    "echo $((n+1))", "echo $(echo a)#" + BS + NL + "b",
    "echo 'a # b" + NL + "c'", "bash -c 'echo \"a # b" + NL + "c\"'",
    "echo $'" + BS + "x23 not a comment'; ls", "bash -c $'echo " + BS + "x23 x" + BS + "nls'",
    "printf $'a" + BS + "nb" + BS + "x23c" + BS + "n'",
    "echo $" + BS + NL + "{HOME}", "echo '$" + BS + NL + "'", "echo ${v:-$" + BS + NL + "{x#}}; ls",
    'bash -c "echo # x' + BS + NL + 'ls"', 'echo "' + BS + "$HOME costs " + BS + "`x" + BS + '`"',
    "git status --short # see" + NL + "git log -1",
    "cat <<'E'" + NL + "it" + SQ + "s # a note" + NL + "E",
    'git commit --dry-run -m "fix: x' + NL + NL + "# keep this line" + NL + 'body"',
    "git status" + CR + NL + "git log -1" + CR + NL, "echo hi # x" + CR + NL + "ls",   # CRLF
    "printf $'a" + BS + "c?b'",
    "bash -c $'echo # a" + BS + "c" + NL + BS + "nls'",
    "bash -c " + shlex.quote("cat <<$'E" + BS + "tF'" + NL + "x" + NL + "E\tF" + NL + "echo # x" + NL + "l" + BS + NL + "s"),
    "echo ${v:-<(# }" + NL + "true) #}; ls",
    "bash -c " + shlex.quote("cat <<E" + BS + NL + "OF" + NL + "hello" + NL + "EOF" + NL + "echo # " + SQ + NL + "ls" + NL + "echo # " + SQ),
    'bash -c "echo # x "${v:-' + SQ + NL + "ls" + SQ + "}",
    "bash -c " + shlex.quote("cat <<" + BS + NL + " EOF" + NL + "hello" + NL + "EOF" + NL + "echo # " + SQ + NL + "ls" + NL + "echo # " + SQ),
    # #1094 controls: single quotes keep the backslash for the inner shell; a read-only
    # substitution; and an escaped backtick in a word no shell executes.
    "bash -c " + SQ + "echo " + BS + "`rm -rf src" + BS + "`" + SQ,
    'bash -c "echo ' + BS + "`ls" + BS + '`"',
    'echo "' + BS + "`rm -rf src" + BS + '`"',
    'printf "%s" "' + BS + '$(rm -rf src)"',
    'printf "%s" "' + BS + '$HOME"' + " a" * 2100,   # an inert `\$` costs no second walk
    'printf "%s" "a' + BS + '$"' + " a" * 2100,      # ...nor one that ends its word
    'printf "%s" "a' + BS + '$' + BS + 'q"' + " a" * 2100,   # ...nor one before a literal backslash
    'printf "%s" "a' + BS + '$""b"' + " a" * 2100,           # ...nor one a text fragment follows
    # #1101: read-only twins. Single-quoted `>` and literal apostrophes stay invisible to the
    # redirect check, and the nested-quote reading finds no write where there is none.
    "jq " + SQ + ".x > 0" + SQ + " /dev/null",
    "git log --format=" + SQ + "%h > %s" + SQ + " -1",
    'echo "it' + SQ + 's fine" 2>/dev/null',
    'echo "$(echo ' + SQ + 'a > b' + SQ + ')"',
    "printf " + SQ + "%s" + BS + "n" + SQ + ' "don' + SQ + 't" >/dev/null',
    'echo "${v:-" #"}"; ls',
    'echo "$(true)" ' + SQ + "a > b" + SQ,              # a `$(` in double quotes opens one frame
    'echo "$${" ' + SQ + "a > b" + SQ,                    # `$$` is the PID: its `{` opens nothing
    'echo "$(( 1 + $(printf 2 ' + SQ + ')))' + SQ + ') ))"; ls',   # quoted parens end no arithmetic
    'echo "$(printf "%s" x' + BS + NL + 'y)"',              # a continuation in a copied span
    'echo "$(( 1 + $(printf 2 # )))' + NL + ') ))"; ls',   # ...nor parens in a comment
    "((16#ff)); printf %s " + SQ + "a > b" + SQ,          # a base literal`s `#` is no comment
    "(( 1 + $(printf " + SQ + "%d" + SQ + " 0) )); printf %s " + SQ + "a > b" + SQ,   # unsure: read as before
    'echo "$(printf "%s" x' + BS + NL + 'y)"; printf %s ' + SQ + "a > b" + SQ,
    'echo "$(case x i' + BS + NL + 'n x) echo hi;; esac)"; printf %s ' + SQ + "a > b" + SQ,   # continued `in`
    'echo "$(case x in x) echo hi;; es' + BS + NL + 'ac)"; printf %s ' + SQ + "a > b" + SQ,   # continued `esac`
    ': "$((1 + ${v:-2}))"; printf %s ' + SQ + "a > b" + SQ,   # `))` closes the `$(` it opened
    ': "$(cat <' + BS + NL + '<<' + SQ + 'x' + SQ + ')"; printf %s ' + SQ + "a > b" + SQ,   # continued `<<<`
    ': "$(case x i' + BS + NL + 'n esac)" "$(case x i' + BS + NL + 'n esac)"; printf %s ' + SQ + "a > b" + SQ,   # ...twice
    ': "${v:-$(case x i' + BS + NL + 'n esac)}"; printf %s ' + SQ + "a > b" + SQ,
    ': "$(case x i' + BS + NL + 'n x) printf %s ' + SQ + '<<' + SQ + ';; esac)"; printf %s ' + SQ + "a > b" + SQ,
    ': "$(case x i' + BS + NL + 'n esac)" "$(cat <<EOF' + NL + 'ok' + NL + 'EOF' + NL
    + ')" "$(case x i' + BS + NL + 'n esac)"; printf %s ' + SQ + "a > b" + SQ,
    "bash -c $'(( 1 << 2 ))" + BS + "necho # " + BS + SQ + BS + "nls" + BS + "necho # " + BS + SQ + "'",
    "echo ok > " + SQ + "/dev/null" + SQ,               # a quoted /dev/null is still /dev/null
    "bash x/litmus/scripts/run.sh " + SQ + "topic" + SQ + " > log",   # the review-script exemption holds
    'echo "$(case x in x) printf ' + SQ + "%s" + SQ + " " + SQ + "a > b" + SQ + ';; esac)"',   # a pattern `)`
    'echo "$(printf case)" ' + SQ + "a > b" + SQ,          # `case` as an argument opens nothing
    'echo "$(printf ' + SQ + "%s" + SQ + ' if case)" ' + SQ + "a > b" + SQ,   # ...nor after an argument `if`
    "cat <<EOF" + NL + '"' + NL + "EOF" + NL + "printf " + SQ + "%s" + SQ + " " + SQ + "a > b" + SQ,   # body quotes are data
    'echo "$(case x in x) :;; case) :;; esac)" ' + SQ + "a > b" + SQ,   # a pattern named `case`
    "echo ok > /dev/" + SQ + SQ + "null",                  # the WORD is /dev/null
    "printf $" + SQ + "it" + BS + SQ + "s" + SQ + " 2>" + SQ + "/dev/null" + SQ,   # `$'…\'…'` is one quote
    "printf %s" + ' "$(true)"' * 257,                     # no `>`: no redirect view to run out of budget
    "printf " + SQ + "%s" + SQ + ' "$(true)"' * 300 + " 2>/dev/null",   # short disjoint spans: in budget
    "if " + BS + NL + '[[ "it' + SQ + 's" > "don' + SQ + 't" ]]; then :; fi',   # `[[` past a continuation
    'printf "it' + SQ + 's" 2>' + BS + NL + SQ + "/dev/null" + SQ + ' "don' + SQ + 't"',   # a continued /dev/null target
    "printf " + BS + '<| [[ "it' + SQ + 's" > "don' + SQ + 't" ]]',   # an escaped `<` is no redirect: the pipe starts a command
    'echo x 2>&1 | [[ "it' + SQ + 's" > "don' + SQ + 't" ]]',          # `>&1` then a pipe: `[[` is a command
    'case x in (x) [[ "it' + SQ + 's" > "don' + SQ + 't" ]] ;; esac',  # a pattern's `)` starts a command
    'f() [[ "it' + SQ + 's" > "don' + SQ + 't" ]]',                    # ...as does a function's
    'printf "it' + SQ + 's"' + SQ + "ok" + SQ + " 2>" + SQ + "/dev/null" + SQ,   # a `'` in "…" opens nothing
    "printf " + SQ + "%s" + SQ + ' "${v#' + SQ + ">" + SQ + '}"',   # a `>` in ${…} is an operand
    "printf ok 2>&1" + SQ + SQ,                            # `>&` duplicates: `1''` is fd 1
    "printf ok " + BS + NL + '# "it' + SQ + "s > don" + SQ + 't"',   # a continuation keeps the boundary
    "printf it" + BS + SQ + "s" + SQ + "ok" + SQ + " 2>" + SQ + "/dev/null" + SQ,   # an escaped `'` opens nothing
    'printf ok >/dev/null""' + SQ + SQ,                    # the WORD is /dev/null
    'printf "a b"' + SQ + "c" + SQ + " 2>" + SQ + "/dev/null" + SQ,   # a quoted space breaks no word
    "printf ok >/dev/null" + SQ + SQ + BS + NL + "  ; true",   # a continuation is removed
    "printf ok > /dev/null" + SQ + SQ + '"' + BS + NL + '"',   # ...in double quotes too
    "echo ${v:-a" + (" " + SQ + "x" + SQ) * 2000 + "} >/dev/null",   # quoted parts in ${…}: linear, and it ends
    "printf " + SQ + "%s" + SQ + ' "${v#' + SQ + "}>" + SQ + '}"',   # a quoted `}` in a pattern operand
    'grep -c "' + SQ + '>' + SQ + '" README.md',             # a `>` in double quotes is data, as on main
    '[[ "it' + SQ + 's" > "don' + SQ + 't" ]]',              # `>` compares strings in [[ ]]
    'if [[ "it' + SQ + 's" > "don' + SQ + 't" ]]; then :; fi',   # ...after a keyword too
    'echo "it' + SQ + 's"; (( 4 > 3 )); echo "don' + SQ + 't"',   # `>` compares in (( ))
    'case x in x) [[ "it' + SQ + 's" > "don' + SQ + 't" ]];; esac',   # a command after a case pattern
    '[[ ]]"it' + SQ + 's" > "don' + SQ + 't" ]]',              # `]]it's` is an operand
    'echo "it' + SQ + 's"; for ((i=2; i > 0; i--)); do :; done; echo "don' + SQ + 't"',   # a for header
    'printf "it' + SQ + 's"; [[( a > b )]]; echo "don' + SQ + 't"',   # `[[(`
    'printf "it' + SQ + 's"; printf %s $[4 > 3]; echo "don' + SQ + 't"',   # `$[…]`
    '[[ -n x &&' + NL + ' "it' + SQ + 's" > "don' + SQ + 't" ]]',   # a newline inside [[ ]]
    'printf "it' + SQ + 's"; (( 4 > "3" )); echo "don' + SQ + 't"',   # a quoted operand in (( ))
    'grep "' + SQ + BS + '>foo' + SQ + '" README.md',        # an escaped `>` is data
]
STATED_OVER_BLOCK = [": $(" + NL + "# " + BS + NL + "echo hi)",   # spec Residuals: _lex_bodies over-block
                     # #1101: a "$(…)" whose end a line continuation hides from _dq_nested_end
                     # falls back to the raw redirect scan (cmdword._defuse_comments). Read-only.
                     ': "$(case x in z) :;' + BS + NL + '; case) :;; esac)"; printf %s ' + SQ + "a > b" + SQ,
                     ': "$(cat <<E' + NL + ')' + NL + 'E' + BS + NL + NL + ')"; printf %s ' + SQ + "a > b" + SQ,
                     ': "$((1 + $(case x in x) :;; esac)' + BS + NL + '))"; printf %s ' + SQ + "a > b" + SQ,
                     # #1101: redirect_view does not track `function NAME`, so a `[[` in its `{ … }` body
                     # reads as an argument and its `>` as a redirect. Read-only; tracked in #1260.
                     'function f { [[ "it' + SQ + 's" > "don' + SQ + 't" ]]; }',
                     # #1260: after a substitution the lexer cannot end (an extglob's `)`) whose body
                     # holds a `case` word, a case pattern's `)` starts no command, so a `[[` there
                     # reads as an argument. Read-only.
                     "shopt -s extglob" + NL + ': $(echo @(a)#x case x); case x in x) [[ "it' + SQ + 's" > "don' + SQ + 't" ]];; esac',
                     # #1260: in a substitution a `)` may close a case pattern or an extglob, so no
                     # `[[` after one masks its `>`. Read-only; is_file_mod blocks it on main too.
                     'cat <(case x in (x) [[ "it' + SQ + 's" > "don' + SQ + 't" ]] ;; esac)',
                     # #1329: with extglob off this defines a function; on, it runs `f+()` and its `>`
                     # writes. The gate cannot see the setting, so it reads the extglob. Read-only here.
                     'f+() [[ "it' + SQ + 's" > "don' + SQ + 't" ]]',
                     'function f+() [[ "it' + SQ + 's" > "don' + SQ + 't" ]]']


LEX = [  # shell_lex._subst_bodies directly: shapes the hook rows cannot isolate
    ("echo <(true)#$(echo HI)", (["true", "echo HI"], True)),     # `#` after `)` is mid-word
    ("cat <(echo ${v%)}; ls)", (["echo ${v%)}; ls"], True)),     # `)` inside ${…} closes nothing
    ("((true); cat <(rm -rf src))", (["rm -rf src"], True)),     # a bare `((` bash runs as subshells
    ("echo $(echo $(true)#tag)", (["echo $(true)#tag"], True)),   # ...after a nested `)` too (#1260)
    ("cat <(echo <(true)#x; ls)", (["echo <(true)#x; ls"], True)),
    # ...but not after a function's `()`, though `f+` is a name an extglob could end with
    ("echo $(f+()# c" + NL + "{ :; }; f+; echo ok)", (["f+()# c" + NL + "{ :; }; f+; echo ok"], True)),
    ("echo $(f" + BS + "$()# c)" + NL + "{ :; }; echo ok)", (["f" + BS + "$()# c)" + NL + "{ :; }; echo ok"], True)),   # ...or an escaped `$`
]

DQ_BUILT = [  # cmdword._dq_built directly (#1094): what the outer shell hands on, or None
    ('bash -c "echo ' + BS + '`x' + BS + '`"', 'bash -c "echo `x`"'),
    ("bash -c 'echo " + BS + "`x" + BS + "`'", None),                       # single quotes keep it
    ('echo "' + BS + '$HOME"', None),                                       # a bare parameter
    ('a "' + BS + '$(x)" "' + BS + '$HOME"', 'a "$(x)" "$HOME"'),
    ('"a' + BS + NL + 'b"', '"ab"'),
    ('"' + BS + BS + '`x`"', None),                                         # `\\` then a real backtick
    # An escaped `$` at a fragment end counts only when the next fragment can open an expansion.
    ('"' + BS + '$"' + SQ + "(x)" + SQ, '"$"' + SQ + "(x)" + SQ),
    ('"' + BS + '$""{x}"', '"$""{x}"'),
    ('"' + BS + '$"' + BS + "(x" + BS + ")", '"$"' + BS + "(x" + BS + ")"),
    ('"a' + BS + '$" b', None),                                             # the word ends there
    ('"a' + BS + '$' + BS + 'q"', None),                                    # `\q` inside stays literal
    ('"a' + BS + '$""b"', None),                                            # `a$b`: the next fragment is text
    ('"' + BS + '$' + BS + '"-i' + BS + '""', '"$' + BS + '"-i' + BS + '""'),  # `$"-i"` decodes to `-i`
    ('"' + BS + '$"' + SQ + '"-i"' + SQ, '"$"' + SQ + '"-i"' + SQ),         # ...from the next fragment too
    # Any number of fragments that add nothing: one loop, never a RecursionError.
    ('"' + BS + '$"' + ('"' + BS + NL + '"') * 5000 + "(x)", '"$"' + '""' * 5000 + "(x)"),
    ('"' + BS + '$"""' + SQ + "(x)" + SQ, '"$"""' + SQ + "(x)" + SQ),       # an empty fragment is skipped
    ('"' + BS + "$'x'" + '"', "\"$'x'\""),                                  # `$'` in the program
    # Its input is normalized: `X=$$'a\'` arrives as `X=$'a\'`, a plain single-quoted word to
    # shlex, so the double-quoted program after it is still read.
    ("X=$'a" + BS + "' bash -c \"echo " + BS + "`x" + BS + "`\"", "X=$'a" + BS + "' bash -c \"echo `x`\""),
]


def check_dq_built(cmdword):
    for cmd, want in DQ_BUILT:
        label = "dq_built: " + repr(cmd)
        got = cmdword._dq_built(cmd)
        ok(label) if got == want else no(label, "got " + repr(got))


def switch_off(shell_lex):
    """Deviations 7 and 11: every Task 1 lexer change reads as on main with the switch off,
    and marker_check keeps the block main has on the command that the ungated arm unblocked."""
    def on(f, *a):
        shell_lex._cmdword_on[0] = True
        try:
            return f(*a)
        finally:
            shell_lex._cmdword_on[0] = False
    Q = chr(34)
    p = "${v:-<(echo })}"
    checks = [
        ("<( ) bodies read with the switch on", on(shell_lex._subst_bodies, "cat <(rm -rf src) >(tee x)")
         == (["rm -rf src", "tee x"], True)),
        ("<( ) bodies not read with it off", shell_lex._subst_bodies("cat <(rm -rf src) >(tee x)") == ([], True)),
        ("<( ) inside double quotes is text", on(shell_lex._subst_bodies, "echo " + Q + "<(rm x)" + Q) == ([], True)),
        ("_param_span: the procsub owns its } (on)", on(shell_lex._param_span, p, 0) == len(p)),
        ("_param_span: ends at that } (off)", shell_lex._param_span(p, 0) == 13),
    ]
    for w in ("<<" + BS + NL + " EOF", "<<-" + BS + NL + " EOF", "<<E" + BS + NL + "OF", "<<" + Q + "E" + BS + NL + "OF" + Q):
        want = (("EOF", "-" in w), len(w))
        checks.append(("heredoc word joins continuations (on): " + repr(w), on(shell_lex._heredoc_delim, w, 0) == want))
        checks.append(("heredoc word as on main (off): " + repr(w), shell_lex._heredoc_delim(w, 0) != want))
    for esc in ("t", "cI"):
        c = ": " + Q + "$(cat <<$" + SQ + "E" + BS + esc + "F" + SQ + NL + ")" + NL + "E" + chr(9) + "F" + NL + "rm -rf src)" + Q
        bodies, good = on(shell_lex._subst_bodies, c)
        checks.append(("$'E\\%sF' delimiter closes (on)" % esc, good and any("rm -rf src" in b for b in bodies)))
        checks.append(("$'E\\%sF' delimiter gives up as on main (off)" % esc, shell_lex._subst_bodies(c) == ([], False)))
    for label, good in checks:
        ok("switch: " + label) if good else no("switch: " + label, "differs")
    c = ": " + Q + "$(echo ${v:-<(# it" + SQ + "s" + NL + "true)}; echo lease_slot.py)" + Q
    with tempfile.TemporaryDirectory() as d:
        r = subprocess.run([sys.executable, "-I", os.path.join(LIB, "marker_check.py")], cwd=d, text=True,
                           capture_output=True, input=json.dumps({"tool_name": "Bash", "cwd": d, "tool_input": {"command": c}}))
    label = "marker_check keeps main's block on Deviation 7's command"
    ok(label) if r.stdout.startswith("BLOCK_MARKER_SCRIPT") else no(label, repr(r.stdout[:80]))


def proved_row(label, proven, why, run, want):
    # A row counts only once bash proves its premise; run() then gives the verdict to compare.
    if not proven:
        no(label, why)
        return
    got = run()
    ok(label) if got == want else no(label, "said " + repr(got))


def rows_1248(repo, check):
    # #1248: `>&word` dups only when the word is all digits; otherwise bash writes the file `word`.
    # bash 5.3 names the escaped-quote row's file 1', bash 5.2 names it 1: either is a write.
    for cmd, name in (("echo x>&1null", "1null"), ("echo x >&1" + chr(34) + "x" + chr(34), "1x"),
                      ("echo x >&1" + BS + SQ, "1*"), ("echo x >&2}", "2}"),
                      ("echo x >&3" + chr(0xa0) + "y", "3" + chr(0xa0) + "y"),
                      ("echo x >&1" + chr(34) + " y" + chr(34), "1 y"), ("echo x >&1" + chr(96) + "echo y" + chr(96), "1y"),
                      ("echo x >&3-2>/dev/null", "3-2"), ("echo x >&2" + BS + NL + "y", "2y"),
                      ("echo x >&3<(true)", "3/dev/fd/*"), ("echo x >&3>(cat)", "3/dev/fd/*"),
                      ("echo x >&3" + SQ + "y" + SQ, "3y"), ("echo x >&3" + SQ * 3 + "y" + SQ, "3y"),
                      ("echo x >&3<" + BS + NL + "(true)", "3/dev/fd/*"), ("echo x >&2" + BS + "x", "2x")):   # a joined <( or >( is part of the name
        proved_row("block: " + repr(cmd), made(("mkdir -p " + os.path.dirname(name) + "; " if "/" in name else "") + cmd, name),
                   "bash does not write " + repr(name) + " -- not a reproducer", lambda: hook(repo, cmd)[0], "block")
    for cmd in ("echo x >&2", "echo x 1>&2; ls", "ls 2>&1 | cat", "(echo x >&2)", "echo x 1>&2-",
                "echo x >&2 2>/dev/null", "echo x >&2" + BS + NL + " y", "echo x 1>&2" + BS + NL + "-", "echo x >&2" + chr(34) * 2,
                "echo x 1>&2" + chr(34) * 2 + "-",   # an empty pair adds nothing
                "echo x 1>&2" + BS + "-", "echo x >&" + chr(34) + "2" + chr(34), "echo x >&" + SQ + "2" + SQ,
                "bash -c " + chr(34) + "echo x >&2" + chr(34)):   # a > in double quotes is text (#1631)
        proved_row("allow: " + repr(cmd), made(cmd, "*", clean=True) is False,
                   "bash writes a file, fails or hangs -- not a control", lambda: hook(repo, cmd)[0], "allow")
    # Stated over-block: a backtick after the digits ends no fd word, as it may open a name suffix.
    for cmd in ("echo " + chr(96) + "echo x >&2" + chr(96), "echo ok # see >&2."):
        proved_row("stated over-block (#1248): " + repr(cmd), True, "", lambda: hook(repo, cmd)[0], "block")
    # #1248: a quoted - is no move: bash decides a move on the raw word, so it writes the file 2-.
    for cmd in ("echo x 1>&2" + chr(34) + "-" + chr(34), "echo x 1>&2" + SQ + "-" + SQ, "echo x 1>&2$" + SQ + "-" + SQ,
                "echo x 1>&" + chr(34) + "2-" + chr(34), "echo x >" + SQ + "2-" + SQ + ">&3", "echo x >" + SQ + "2" + SQ + "->&3",
                "echo x >" + SQ * 2 + "2->&3>/dev/null"):
        # The last two: a quoted target the view shows, before a stripped dup. No row can see the
        # [012] prefix the dup strip no longer takes: the view shows every quoted target.
        proved_row("redirect check: " + repr(cmd), made(cmd, "2-"), "bash does not write '2-' -- not a reproducer",
                   lambda: bool(check(cmd)), True)
    for cmd in ("echo x >&$" + chr(34) + "3" + chr(34),):   # a $"..." string is translated: no fd
        proved_row("redirect check: " + repr(cmd), True, "", lambda: bool(check(cmd)), True)


def rows_1260(repo, check):
    # #1260: a `$(`, `<(` or `>(` ends where the lexer says, not at a case pattern's `)`, and the text
    # after it is mid-word: a `[[` there tests nothing, so its `>` is a redirect bash runs.
    t = " > " + SQ + "src/f" + SQ
    for cmd in ("cat $(case x in x) true;; esac)[[ y" + t, "$(case x in x) true;; esac)[[ y" + t,
                "$(true; )[[ y" + t, "cat <(case x in x) true;; esac)[[ y" + t,
                "cat <(case x in x) true;; esac) [[ y" + t, "tee >(case x in x) cat;; esac)[[ y" + t,
                "echo $" + BS + NL + "(case x in x) true;; esac)[[ y" + t,   # a continued `$(`
                "echo $" + BS + NL + BS + NL + "(case x in x) true;; esac)[[ y" + t):
        proved_row("redirect check: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: bool(check(cmd)), True)
    rows_1260_view(check, t)
    # The lexer read a nested substitution's `)` as a word's end, so `#tag` after one began a
    # comment and no end was found (bash finds one): it is mid-word there now (shell_lex).
    for cmd in ("echo $(echo $(true)#tag)" + t, "$(echo $(true)#tag); echo x" + t,
                ": $(echo $(true)#tag); cat <(case x in x) true;; esac)[[ y" + t):
        proved_row("redirect check: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: bool(check(cmd)), True)
    # ...so a later `[[` compares, as on main.
    cmp = '[[ "it' + SQ + 's" > "don' + SQ + 't" ]]'
    for cmd in (": $(echo $(true)#tag); " + cmp, ": $(echo case $(true)#tag); " + cmp,
                ": " + "$(echo " * 40 + "x" + ")" * 40 + "; " + cmp,
                (": $(echo $(true)#tag)" + NL + "printf %s " + SQ + ">" + SQ + NL) * 40):
        proved_row("redirect check passes: " + repr(cmd), made(cmd, "*", clean=True) is False,
                   "bash writes a file, fails or hangs -- not a control", lambda: bool(check(cmd)), False)
    rows_1260_extglob(repo, check, t, cmp)
    rows_1260_budget(repo, check, t, cmp)


def rows_1260_view(check, t):
    # In an unquoted `${…}` a `<(…)` runs its body, after a continued `$` too: its `>` writes.
    # The view must keep that `>`: the check alone matches `> )}` after its quote strip (Kody).
    import cmdword
    for cmd in ("cat ${v:-<(echo hi" + t + ")}", "cat $" + BS + NL + "{v:-<(echo " + '"it' + SQ + 's"' + t + ")}",
                "cat ${v:-<" + BS + NL + "(echo hi" + t + ")}"):
        proved_row("redirect check: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: bool(check(cmd)) and " > " in cmdword.redirect_view(cmd), True)
    # In double quotes a pattern's `<(…)` runs too: the view keeps its `>`.
    for cmd in ('v=xx; echo "${v#<(echo hi' + t + ')}"', 'v=xx; echo "${v/x/<(echo hi' + t + ')}"',
                'v=xx; echo "${v,,<(echo hi' + t + ')}"', 'v=x; echo "${v/x/${u:-<(echo hi' + t + ')}}"'):
        proved_row("redirect view: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: "hi >" in cmdword.redirect_view(cmd), True)
    # ...while a default's, alternate's or error's is text there, as before.
    for cmd in ('echo "it' + SQ + 's ${v:-<(echo hi > out)} here' + SQ + 's"',):
        proved_row("redirect view passes: " + repr(cmd), made(cmd, "*", clean=True) is False,
                   "bash writes a file, fails or hangs -- not a control", lambda: bool(check(cmd)), False)
    # Each spelling of a default's name and operator, continuations anywhere: its `>` stays text.
    import itertools
    for name, op in itertools.product(("v", "!ref", "v[0]", "#", "1", "@", "v" + BS + NL + "w"),
                                      (":-", "-", "+", ":+", ":" + BS + NL + "-", BS + NL + ":-")):
        cmd = "ref=v; echo " + chr(34) + "${" + name + op + "<(echo hi > out)}" + chr(34)   # `:?` and `1:=` fail in bash
        proved_row("redirect view, default text: " + repr(cmd), made(cmd, "*", clean=True) is False,
                   "bash writes a file, fails or hangs -- not a control",
                   lambda: "hi >" in cmdword.redirect_view(cmd), False)


def rows_1260_extglob(repo, check, t, cmp):
    # Where the lexer still finds no end (an extglob's `)`, read as a word's end), the view counts
    # parens as before #1260, and from there no `)` outside a substitution starts a command: a
    # counted end may be a case pattern's, and the substitution's own `)` then follows.
    x = "shopt -s extglob" + NL + ": $(echo @(a)#x"
    for cmd in (x + "; case x in x) true;; esac)[[ y" + t, x + "; case x in x) true;; esac) [[ y" + t,
                x + "); cat $(case x in x) true;; esac)[[ y" + t):
        proved_row("redirect check: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: bool(check(cmd)), True)
    # An extglob's `)` outside a substitution is mid-word too (#1329), after such a miss or not.
    for cmd in ("shopt -s extglob" + NL + "echo @(a)[[ y" + t, x + "); echo @(a)[[ y" + t,
                "shopt -s extglob" + NL + "echo +(a) @(b)[[ y" + t,
                "shopt -s extglob" + NL + "echo @" + BS + NL + "(a)[[ y" + t, "shopt -s extglob" + NL + "echo @()[[ y" + t,
                "shopt -s extglob" + NL + "@()[[ y" + t, "shopt -s extglob" + NL + "f+() [[ y" + t + " ]]",
                "shopt -s extglob" + NL + "echo function @(a)[[ y" + t,
                "shopt -s extglob" + NL + "case function in function) @(a)[[ y" + t + ";; esac",
                "arr=(x) [[ y" + t, x + "); arr=(x) [[ y" + t):
        proved_row("redirect check: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: bool(check(cmd)), True)
    # ...while a `[[` after a separator still compares.
    for cmd in (x + "); " + cmp, x + ")" + NL + cmp, x + "; case x in x) :;; esac); " + cmp,
                x + "); case x in x) " + cmp + ";; esac", "shopt -s extglob" + NL + "echo @(a); " + cmp,
                "(true) && " + cmp, "case x in x) " + cmp + ";; esac",
                "i" + BS + NL + "f " + cmp + "; then :; fi", "arr=(x); " + cmp):
        proved_row("redirect check passes: " + repr(cmd), made(cmd, "*", clean=True) is False,
                   "bash writes a file, fails or hangs -- not a control", lambda: bool(check(cmd)), False)


def rows_1260_budget(repo, check, t, cmp):
    import cmdword
    cmd, label = (": $(:)" + NL) * 4097 + cmp, "redirect_view: 4,097 flat substitutions compare"
    try:
        got = ">" in cmdword.redirect_view(cmd)
    except ValueError:
        got = "raised"
    ok(label) if got is False else no(label, repr(got))
    # The view reads each nested substitution again inside its parent: past 16 command lengths
    # (and a floor) it raises, which blocks, before the scan can run the hook past its deadline.
    deep = "echo " + "$(echo " * 100 + "a" * 20000 + ")" * 100 + t
    try:
        cmdword.redirect_view(deep)
        got = "returned"
    except ValueError:
        got = "raised"
    label = "redirect_view budget: 100 nested substitutions over 20 KB raise"
    ok(label) if got == "raised" else no(label, got)
    # No other layer blocked this one: the hook allowed it on main.
    cmd = "cat $(case x in x) true;; esac)[[ y" + t
    proved_row("block: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
               lambda: hook(repo, cmd)[0], "block")
    # A `)` inside a substitution may close an extglob, after which a `[[` is an argument: it
    # starts no command there, so the `>` stays a redirect.
    for cmd in ("shopt -s extglob" + NL + "cat <(echo @(a)[[ y" + t + ")",
                "shopt -s extglob" + NL + "echo $(echo @(a)[[ y" + t + ")"):
        proved_row("redirect check: " + repr(cmd), writes(cmd), "bash does not write -- not a reproducer",
                   lambda: bool(check(cmd)), True)


def rows(repo):
    sys.path.insert(0, LIB)
    import shell_lex
    import cmdword
    # Deviation 11: the full delimiter decode is off for marker_check, so off outside is_file_mod.
    before = list(shell_lex._cmdword_on)
    cmdword.is_file_mod("cat <<$'E" + BS + "tF'" + NL + "x" + NL + "E\tF" + NL + "ls")
    label = "shell_lex._cmdword_on is off outside is_file_mod"
    ok(label) if before == shell_lex._cmdword_on == [False] else no(label, repr((before, shell_lex._cmdword_on)))
    switch_off(shell_lex)
    # Deviation 3: in the third reading a raw NUL is restored as a newline, so inside a quoted
    # program it ends that program's comment. In-process: the hook's stdin cannot carry a NUL.
    for cmd, want in (("bash -c " + SQ + "echo # x" + chr(0) + W_RM + SQ, True),
                      ("bash -c " + SQ + "echo # x" + chr(0) + "ls" + SQ, False)):
        label = "raw NUL in a program: " + repr(cmd)
        ok(label) if cmdword.is_file_mod(cmd) == want else no(label, "is_file_mod said " + repr(not want))
    # `<\<nl><` is `<<` to bash, so the `'` is heredoc data. In-process: main's hook blocks
    # both through another layer, and this reading must not add a block of its own.
    for op in ("<", "<-"):
        cmd = ': "$(cat <' + BS + NL + op + 'E' + NL + SQ + NL + 'E' + NL + ')"; printf %s ' + SQ + "a > b" + SQ
        label = "continued heredoc operator: " + repr(cmd)
        ok(label) if not cmdword.is_file_mod(cmd) else no(label, "is_file_mod said True")
    # The comment defuser reads a continued operator as bash does: a heredoc body is data, so its
    # apostrophe leaves the trailing comment's `'` blanked; `<\<nl><<` is a herestring, not `<<`.
    for cmd in ["cat <" + BS + NL + op + "E" + NL + "it" + SQ + "s" + NL + "E" + NL + "rm -rf src # " + SQ
                for op in ("<", "<-")] + ["cat <" + BS + NL + "<<x # it" + SQ + "s" + NL + "rm -rf src # " + SQ]:
        cmdword._lex_reading[0] = shell_lex._cmdword_on[0] = True
        try:
            got = cmdword._defuse_comments(cmd)
        finally:
            cmdword._lex_reading[0] = shell_lex._cmdword_on[0] = False
        label = "defuser, continued operator: " + repr(cmd)
        ok(label) if SQ not in got.split("rm -rf src")[1] else no(label, "got " + repr(got))
    for cmd, want in LEX:
        shell_lex._cmdword_on[0] = True     # as is_file_mod runs it: `<(` reads only then
        try:
            got = shell_lex._subst_bodies(cmd)
        finally:
            shell_lex._cmdword_on[0] = False
        label = "lex: " + repr(cmd)
        ok(label) if got == want else no(label, "got " + repr(got))
    # A continuation between `$` or `<` and `(` still opens a substitution: its `)` ends no word.
    for cmd in ("echo $(cat <" + BS + NL + "(true)#x)", "echo $(echo $" + BS + NL + "(true)#tag)"):
        got = shell_lex._subst_body_end(cmd, 6, continued_words=True)
        label = "lex end, continued opener: " + repr(cmd)
        ok(label) if got == len(cmd) - 1 else no(label, "got %d" % got)
    check_dq_built(cmdword)
    for cmd in repro():
        label = "block: " + repr(cmd)[:90]
        if not writes(cmd):
            no(label, "bash does not write -- not a reproducer")
            continue
        got, _ = hook(repo, cmd)
        ok(label) if got == "block" else no(label, "hook said " + got)
    for cmd in CONTROLS:
        label = "allow: " + repr(cmd)[:90]
        if writes(cmd):
            no(label, "bash writes -- not a control")
            continue
        got, _ = hook(repo, cmd)
        ok(label) if got == "allow" else no(label, "hook said " + got)
    # Quoted targets writes() does not watch: files named " " and "&1", one under a directory " ",
    # and /dev/null.x (a prefix of the exempt word is not the exempt word).
    for cmd in ("printf x > " + SQ + " " + SQ, "echo x > " + SQ + " /dev/null" + SQ, "echo x > " + SQ + "&1" + SQ,
                "echo x > " + SQ + "/dev/null.x" + SQ, "echo ok > /dev/null" + SQ + ".log" + SQ,
                'echo "${v:-it' + SQ + 's}" > ' + SQ + "src/f" + SQ,   # bash: bad substitution; zsh writes
                "echo [[ x > " + SQ + "src/f" + SQ, "x" + SQ + "if" + SQ + " [[ x > " + SQ + "src/f" + SQ,   # an argument `[[`
                "[[ a ]]x; echo x > " + SQ + "src/f" + SQ, "(( 1 ); echo x > " + SQ + "src/f" + SQ,   # unclosed frames end
                "[[ a ]]>" + SQ + "src/f" + SQ,   # a compound command's own redirect
                "< [[ echo x > " + SQ + "src/f" + SQ, "<" + BS + NL + "[[ echo x > " + SQ + "src/f" + SQ,   # a redirect's
                "2>| [[ echo x > " + SQ + "src/f" + SQ, "<<< [[ echo x > " + SQ + "src/f" + SQ,   # operand opens no test
                "< if [[ echo x > " + SQ + "src/f" + SQ, "echo function f [[ x > " + SQ + "src/f" + SQ, ">" + BS + NL + "| " + BS + NL + "[[ echo x > " + SQ + "src/f" + SQ):   # ...nor does a keyword-named operand keep the position
        got, _ = hook(repo, cmd)
        ok("block: " + repr(cmd)) if got == "block" else no("block: " + repr(cmd), "hook said " + got)
    # Rows above and below that rest on bash accepting a spelling: a row bash does not write pins an over-block.
    for cmd in ("echo function f [[ x > " + SQ + "src/f" + SQ,
                "case function in (function) echo [[ x > " + SQ + "src/f" + SQ + " ;; esac",
                "case function in (function ) echo [[ x > " + SQ + "src/f" + SQ + " ;; esac"):
        ok("bash writes: " + repr(cmd)) if writes(cmd) else no("bash writes: " + repr(cmd), "not a reproducer")
    check = gate_redirect_check()   # the redirect check alone: other layers also block these
    rows_1248(repo, check)
    rows_1260(repo, check)
    for cmd in ("$$" + BS + NL + "[[ x > " + SQ + "src/f" + SQ, "echo $(x $$" + BS + NL + "[[ y > " + SQ + "src/f" + SQ + ")",
                "cat <(true)[[ x > " + SQ + "src/f" + SQ, "cat <(true)" + BS + NL + "[[ x > " + SQ + "src/f" + SQ,
                "case function in (function) echo [[ x > " + SQ + "src/f" + SQ + " ;; esac",   # a `function` pattern names nothing
                "case function in (function ) echo [[ x > " + SQ + "src/f" + SQ + " ;; esac",   # ...nor with a blank before its `)`
                # a "$(…)" whose heredoc operator a continuation splits: its body's `)` closes nothing
                'echo "it' + SQ + 's"; echo "$(cat <' + BS + NL + '<E' + NL + ')' + NL + 'E' + NL + '> ' + SQ + 'src/f' + SQ + ')"'):
        ok("redirect check: " + repr(cmd)) if check(cmd) else no("redirect check: " + repr(cmd), "allowed")   # mid-word: no `[[`
    for cmd in STATED_OVER_BLOCK:
        got, _ = hook(repo, cmd)
        label = "stated over-block still blocks: " + repr(cmd)
        ok(label) if got == "block" else no(label, "hook said " + got + " -- update spec Residuals")


# ── fuzz ─────────────────────────────────────────────────────────────────────
FR = ["echo ${v%)}", "echo ${v:-)}", "echo ${v#)}", "echo ${v//)/x}", "echo ${#v}", "echo ${v%<<E #}",
      "echo $'\\)'", "echo $'\\''", "echo $')'", "echo ')'", 'echo ")"', "echo \\)", "echo a#)",
      "# )\n", "echo # )\n", "echo #\\\n", "cat <<E\n)\nE\n", "cat <<'E'\n) #\nE\n", "cat <<-E\n\t)\n\tE\n",
      "echo `echo )`", "echo `echo # `", "echo $((1<<2))", "echo $(( (1) ))", "(( x = (1) ))",
      "[[ x == ) ]] 2>/dev/null", "case x in x) :;; esac", "case x in (x) echo );; esac", "f() { :; }",
      "echo $(echo ))", "echo \"$(echo ')')\"", "echo ${v-$(echo ))}", ":", "true", "echo x\\\ny",
      "ca\\\nse x in x) :;; esac", "e\\\ncho )", "echo $\\\n{v%)}", "echo `echo \\`echo )\\``",
      "echo \"${v%\")\"}\"", "echo ${v:-`echo )`}", "echo ${v:-$(echo '#')}", "echo \"#)\"", "echo x#\\\ny",
      "echo # it's\n", "echo hi # x\n", "cat <(echo ))", "echo $\"a)\"", "echo $'\\x23 )'", "echo $'a\\nb'",
      "echo ${v:-$\\\n{x#}<<E #}", "echo $\\\n{HOME}"]
FORMS = {
    "subst": lambda m, w: ': "$(' + m + "\n" + w + ')"',
    "substs": lambda m, w: ': "$(' + m + "; " + w + ')"',
    "substu": lambda m, w: ": $(" + m + "\n" + w + ")",
    "top": lambda m, w: m + "; " + w,
    "topnl": lambda m, w: m + "\n" + w,
    "bashc": lambda m, w: "bash -c " + shlex.quote(m + "\n" + w),
    "bashca": lambda m, w: "bash -c $'" + enc(m + "\n" + w) + "'",
    "bashcj": lambda m, w: "bash -c $\\\n'" + enc(m + "\n" + w) + "'",
    "bashce": lambda m, w: DQPROG + dq(enc(m + "\n" + w)) + SQ + '"',
    "bashcq": lambda m, w: 'bash -c "' + dq(m + "\n: `" + w + "`") + '"',   # #1094: bash -c receives m, then w in a backtick
    "bashcs": lambda m, w: 'bash -c "' + splitq(dq(m + "\n: `" + w + "`")) + '"',   # ...across fragment boundaries
}


def splitq(s):  # end the double-quoted fragment after every escape: `"\$""(x"` is still `$(x`
    return re.sub(r"\\.", lambda e: e.group(0) + '""', s, flags=re.S)


def load_baseline(path):
    """is_file_mod of another cmdword.py (e.g. main's), importing its OWN lib/ siblings.

    The branch's modules are hidden from sys.modules while it loads, or its `import shell_lex`
    would bind the branch copy and the baseline would be half this branch (#1105)."""
    lib = baseline_lib(path)
    names = [f[:-3] for f in os.listdir(lib) if f.endswith(".py")]
    saved = {n: sys.modules.pop(n) for n in names if n in sys.modules}
    sys.path.insert(0, lib)
    try:
        import cmdword as mod
        import shell_lex as lex
    finally:
        sys.path.remove(lib)
        for n in names:
            sys.modules.pop(n, None)
        sys.modules.update(saved)
    check_own_lex(mod, lex, lib)
    return mod.is_file_mod


def baseline_lib(path):
    """The lib/ dir of a baseline cmdword.py that is not this branch's."""
    lib = os.path.dirname(os.path.abspath(path))
    # `import cmdword` reads lib/cmdword.py, so any other name would be silently ignored.
    if os.path.basename(path) != "cmdword.py" or not os.path.isfile(path):
        raise RuntimeError("baseline must be an existing cmdword.py: " + path)
    if os.path.samefile(lib, LIB):
        raise RuntimeError("baseline resolved to this branch's cmdword")
    return lib


def check_own_lex(mod, lex, lib):
    if os.path.dirname(os.path.abspath(lex.__file__)) != lib or mod.shell_lex is not lex:
        raise RuntimeError("baseline did not load its own shell_lex: " + lex.__file__)


def fuzz(full, baseline=None):
    sys.path.insert(0, LIB)
    from cmdword import is_file_mod
    redirect = gate_redirect_check()
    base = load_baseline(baseline) if baseline else None
    plan = [(19, 1500), (20, 1500)] if full else [(19, 300)]
    floor = 30000 if full else 2500   # commands that write; fewer means the generator broke
    runs = misses = regress = 0
    for seed, per_form in plan:
        for form, build in FORMS.items():
            for w in (W_RM, W_RE):
                rnd = random.Random("%d/%s/%s" % (seed, form, w))
                for _ in range(per_form):
                    parts = [rnd.choice(FR) for _ in range(rnd.randint(1, 4))]
                    mid = "".join(p if p.endswith("\n") else p + rnd.choice(["; ", "\n", " && ", " | "]) for p in parts)
                    cmd = build(mid.rstrip("; &|\n"), w)
                    explicit = is_file_mod(cmd)
                    verdict = explicit or redirect(cmd)
                    # Explicit, not explicit-or-redirect: a redirect-only block is one the
                    # review-script exemption can lift, so an explicit block may not become one.
                    if base is not None and base(cmd) and not explicit:
                        regress += 1      # every candidate, writing or not: additive only
                        no("fuzz", "baseline blocks, this allows: " + repr(cmd))
                    if not writes(cmd):
                        continue
                    runs += 1
                    if not verdict:
                        misses += 1
                        no("fuzz", "bash writes, the gate allows: " + repr(cmd))
    if runs < floor:
        no("fuzz", "only %d commands wrote, floor %d -- the generator or bash broke" % (runs, floor))
    elif misses == 0 and regress == 0:
        ok("fuzz: %d commands that write, none allowed%s (%s)" % (
            runs, ", no block->allow vs baseline" if base else "", "full" if full else "ci"))


# ── timing ───────────────────────────────────────────────────────────────────
CAP = 32768                     # cmdword._LEX_READING_MAX: the third reading's worst case
# 4.0 s locally (the meaningful number, under the 5 s hook deadline); 10.0 s on a GitHub
# runner, the 2.5x calibration #553 measured there. Keyed on GITHUB_ACTIONS only, as #553 is.
LIMIT = 10.0 if os.environ.get("GITHUB_ACTIONS", "").strip().lower() == "true" else 4.0
TRIG = "# x\\\n$'\\''\n"
UNITS = ["${v}", "${v%)}", "$(", "${", "`", "#\\\n", "case x in ", "$(case x in x) ", "x) ", "<<E\n",
         "\\\n", "'a\n# b\n'", "bash -c 'x # y\n'", "$(( (1) ))", "<<<x ", "$(echo ${v%)}; ", '"', "'",
         "$'\\x23\\n'", "# "]
TAILS = ["", ")", "\nE\n", "'"]


def timing(repo):
    for u in UNITS:
        for tail in TAILS:
            cmd = (': "$(' + TRIG + "echo " + u * ((CAP - 60) // len(u)) + tail + '; ls)"')[:CAP]
            got, dt = hook(repo, cmd, timeout=10)
            label = "timing %r %r: %s in %.2fs" % (u, tail, got, dt)
            ok(label) if got in ("block", "allow") and dt <= LIMIT else no(label, "over %.1f s or no decision" % LIMIT)
    # Over the cap: a read-only command holding `$` blocks, fast, without the third reading.
    # A shape main allows, so only the cap can block it (the in-process pair below proves that).
    cmd = "echo " + "a" * (CAP + 7232) + " $HOME"
    got, dt = hook(repo, cmd, timeout=10)
    label = "over _LEX_READING_MAX: a %d-char read-only command with $ blocks, in %.2fs" % (len(cmd), dt)
    ok(label) if got == "block" and dt <= LIMIT else no(label, "hook said " + got)
    sys.path.insert(0, LIB)
    import cmdword
    real = cmdword._LEX_READING_MAX
    try:
        cmdword._LEX_READING_MAX = len(cmd) + 1
        uncapped = cmdword.is_file_mod(cmd)
    finally:
        cmdword._LEX_READING_MAX = real
    label = "the over-cap block comes from the cap: allowed with the cap raised, blocked with it"
    ok(label) if real == CAP and not uncapped and cmdword.is_file_mod(cmd) else no(
        label, "cap %r, raised %r" % (real, uncapped))


def main():
    global BASH
    if len(sys.argv) < 3 or sys.argv[1] not in ("rows", "fuzz", "timing"):
        print(__doc__)
        return 2
    BASH = bash5()
    mode, repo = sys.argv[1], sys.argv[2]
    if mode == "rows":
        rows(repo)
    elif mode == "fuzz":
        base = sys.argv[sys.argv.index("--baseline") + 1] if "--baseline" in sys.argv else None
        fuzz("--full" in sys.argv, base)
    else:
        timing(repo)
    print("SUMMARY %d %d" % (PASS, FAIL))
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
