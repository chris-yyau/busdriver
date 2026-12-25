#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1529 -- the text of a here-document is a program when a shell reads it, and
# the gates did not see that shell in `{ bash; } <<E`, `cat <<E | if true; then sh; fi`,
# `env -u bash bash <<E`, `bash -c sh <<E` or `bash /dev/fd/3 3<<E`, so a git commit in it went by.
#   A. for each command, the readers find git commit exactly when real bash runs it (git is a
#      stub that only writes a log), with the text in three spellings;
#   B. accepted over-blocks and misses, and long commands read in time;
#   C. the real gates refuse such commands, and allow the look-alikes.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
mkdir "$TMP/bin" || { echo "  FAIL  mkdir"; exit 1; }
if ! { printf '#!/bin/sh\necho "$*" >>"%s/log"\n' "$TMP" >"$TMP/bin/git" && chmod +x "$TMP/bin/git" \
    && printf '#!/bin/sh\nshift; exec "$@"\n' >"$TMP/bin/timeout" && chmod +x "$TMP/bin/timeout" \
    && printf '#!/bin/sh\ncat\n' >"$TMP/bin/gh" && chmod +x "$TMP/bin/gh" \
    && mkdir "$TMP/fd" && echo true >"$TMP/x.sh" && echo true >"$TMP/fd/3" && echo true >"$TMP/{}" \
    && git init -q -b main "$TMP/repo" && echo x >"$TMP/repo/a.py" && git -C "$TMP/repo" add a.py; }; then
    echo "  FAIL  fixture"; exit 1
fi

python3 -I - "$ROOT" "$TMP" <<'EOF'
import json, os, random, re, shlex, signal, subprocess, sys, time
ROOT, TMP = sys.argv[1:3]
sys.path.insert(0, ROOT + "/hooks/gate-scripts/lib")
import gitcmd_detect as g
PASS = FAIL = 0
LOG = TMP + "/log"


def check(cond, label, why=""):
    global PASS, FAIL
    PASS, FAIL = PASS + bool(cond), FAIL + (not cond)
    print("  ok    " + label if cond else "  FAIL  %s :: %s" % (label, why))


def runs(cmd, valid=True):
    """Whether bash runs git commit. Unless not `valid`, a command that bash cannot read, or that
    names a program that is not there, is an error in this test."""
    if os.path.exists(LOG):
        os.remove(LOG)
    with subprocess.Popen(["bash", "-c", cmd], cwd=TMP, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                          env={"PATH": TMP + "/bin:" + os.environ["PATH"], "X": "bash", "Y": "cat"}, start_new_session=True) as p:
        try:
            err = p.communicate(timeout=30)[1]
        finally:        # what it started too: a loop in a pipe would outlive it
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    if valid and re.search(r"syntax error|unexpected|unbound|: (command )?not found|No such file|Bad file", err):
        check(False, "a command that bash reads: %r" % cmd, err)
    return os.path.exists(LOG) and any(x.startswith("commit") for x in open(LOG))


def spelled(form):
    """The command with a here-document at @, or 3@, whose text is after that line: with an escaped
    substitution, in a quoted one below an apostrophe, in a quoted one alone, and, where nothing is after
    it, as the first without its end, which bash only warns of."""
    fd = (re.search(r"\d(?:\d|\\\n)*(?=@)", form) or [""])[0]
    for opener, text in (("%s<<E", "\\$(git commit)\nE"), ("<<A %s<<'B'", "it's\nA\ngit commit\nB"), ("%s<<'E'", "git commit\nE")):
        head, _at, tail = form.partition(fd + "@")
        line, more, rest = tail.partition("\n")
        yield head + opener % fd + line + "\n" + text + more + rest
    if not rest:
        yield head + "%s<<E" % fd + line + "\n\\$(git commit)\ntrue"


print("=== A. the readers find the commit exactly when bash runs it ===")
READ = (
    "{ true; bash; }\\\n @", "if true; then bash; fi\\\n @", "while true; do bash; break; done\\\n\\\n@", "{ case x in x) bash;; esac\\\n ; } @", "for done in x; do bash; done @", "{\nbash\nfor x in a; { true; }\n} @", "{ bash; for ((i=0;i<1;i++)) { true; }; } @", "{ bash; for x in a; { if true; then true; fi; }; true; } @", "for x in 1; do bash; for i in 1; { true; }; done @", "while bash; for i in 1; { false; }; do true; done @", "while { true; }; do bash; break; done @", "if true; then bash; elif true; then true; fi @", "for x in 1 # c\ndo # d\nbash\ndone @", "for x in 1; do\\\n true; bash; done @", "for x in 1; do bash; do\\\nne @", "{ i\\\nf true; then bash; f\\\ni; } @", "{ for\\\ndone 2>/dev/null; bash; } @",
    "{\n" + " " * 61 + "2>/dev/null case x in\n(bash)\n} @", "{\n>'/dev/null' 2>\"/dev/null\" case x in\n(bash)\n} @", "{\n>/dev/null " + "2>/dev/null " * 9 + "case x in\n(bash)\n} @",
    # the shell is not the first word named like one
    "env -u bash bash @", "env -u X bash @", "(env -u bash bash) @", "(timeout 5 bash) @",
    # it is in a compound command that the text is for
    "{ bash; } @", "( bash ) @", "(bash) @", "{ true; bash; } @", "(true; bash) @", "{ { bash; }; } @", "( { bash; } ) @",
    "{ (true); bash; } @", "{ bash; ( true ) } @", "{ bash; [[ -n x ]] } @", "{ bash; { true; } } @", "{ bash; echo done; } @",
    "{ if true; then { true; }; fi; bash; } @", "{ case x in x) { true; } ;; esac; bash; } @", "{ bash x.sh; bash; } @",
    "if true; then bash; fi @", "if bash; then true; fi @", "while true; do bash; break; done @", "until bash; do break; done @",
    "for i in 1; do bash; done @", "for ((i=0;i<1;i++)); do bash; done @", "case x in x) bash;; esac @", "case x in x) { bash; } ;; esac @",
    "{\nbash\n} @", "(\nbash\n) @", "{\ntrue\nbash\n} @", "{ bash\n} @", "if true\nthen bash\nfi @", "{ bash # it's\n} @", "# it's\n{ true\nbash\n} @",
    "true && { bash; } @", "true; { bash; } @; true", "true | { bash; } @", "! { bash; } @", "time { bash; } @", "f() { bash; } @\nf",
    "{ bash; } 2>&1 @", "{ bash; } @ 2>/dev/null | cat", "x=$({ bash; } @\n)", "{ \"$X\"; } @", "{ cat | sh; } @", "{ timeout 5 bash; } @",
    # or in one that it is piped to
    "cat @ | if true; then sh; fi", "cat @ | { true; sh; }", "cat @ | (true; sh)", "cat @ | while true; do sh; break; done",
    "cat @ | cat | { true && sh; }", "cat @ | { cat | sh; }", "cat @ | { echo done; sh; }", "cat @ |& { true; sh; }",
    "cat @ | { if true; then { true; }; fi; sh; }", "( cat @ | { true; sh; } )", "cat @ |\nsh", "cat @ | # it's\nsh", "cat @ |\n{ true\nsh\n}", "cat @ |\n\n # a\n\nsh",
    # or what the compound one prints is
    "{ cat; } @ | sh", "{ cat @; } | sh", "{ cat @\n} | sh", "( cat @; true ) | sh", "( cat @\n) | { true; sh; }", "if true; then cat; fi @ | sh",
    "while true; do cat @\nbreak; done | sh", "{ { cat @; } | sh; }", "{ cat @ | tr a a; } | sh",
    # it is in the program that a shell or eval is given
    "bash -c sh @", "cat @ | bash -c sh", "bash -c 'true; sh' @", "bash -c 'true;\\\n sh' @", "bash -c 'cat | sh' @", "bash -ec sh @", "bash -c -e sh @", "bash -co pipefail sh @",
    "bash -c 'if true; then sh; fi' @", "bash -c 'tr'\"ue; sh\" @", "bash -c 'bash -c sh' @", "sh -c 'exec bash' @", "{ bash -c sh; } @",
    "bash -c '. /dev/stdin' @", "eval bash @", "eval 'true; bash' @", "(eval bash) @", "{ (eval true \\; bash); } @", "eval eval bash @", "bash -s a'b c' @",
    # the text is on another descriptor, which is its program
    "bash /dev/fd/3 3@", ". /dev/fd/3 3@", "{ true; bash /dev/fd/3; } 3@", "bash -c 'sh /dev/fd/3' 3@", "bash -e /dev/fd/3 3@",
    # beside a command that only names one, or a pattern that does
    "{ command -v bash; bash; } @", "{ command -p bash; } @", "{ x=$(bash); } @", "{ x=\"$(true; bash)\"; } @", "{ echo `bash`; } @", "{ x=(a $(bash)); } @", "{ case $(bash) in x) ;; esac; } @", "{ (true; (bash)); } @", "( (bash) | cat ) @",
    "case x in x) (bash);; esac @", "{\ncase x in x)\n(bash)\nesac\n} @", "if (bash) then cat; fi @", "( echo \"$(bash)\" ) @", "cat @ | echo \"$(sh)\"", "cat @ | echo $(sh)", "( echo $(sh) ) @", "{ true <(sh); sleep .1; } @", "cat @ | echo `sh`", "if(bash) then cat; fi @", "{\necho case x in\n(bash)\n} @", "{\ntrue # ;;\n(bash)\n} @", "{\ntrue \\;;\n(bash)\n} @", "{\necho ';;'\n(bash)\n} @", "{\ncase x in x)\n\n(bash)\nesac\n} @", "{\n[[ x =~ (a|x) ]]\n(bash)\n} @", "{\n[[ x =~ x ]] && (bash)\n} @", "{\necho [[ ; bash\n} @", "{ [[ x == x ]]; bash; } @", "[[ x == x ]]\\\n; bash @", "[[ x == x ]]\\\n&& bash @", "{ [[ x == x ]\\\n]; bash; } @", "{ [\\\n[ x == x ]]; (bash); } @", "{\n[[ x == x ]]>f\nbash\n} @", "[[ -n x ]]<f; bash @",
    "{ [[ -e <(bash; sleep .1) ]]; sleep .2; } @", "{ x=(<(bash)); sleep .2; } @", "{ x=(\\\\<(bash)); sleep .2; } @", "{ x=(<\\\n(bash)); sleep .2; } @", "tee >(sh) @; sleep .3", "{ tee >(true; sh); sleep .3; } @", "{ [[ -n $([[ x ]]; bash) ]]; } @", "{ [[ ( -n `(bash)` ) ]]; } @", '{ [[ ( -n "`(bash)`" ) ]]; } @', "{ [[ ( ( -n $( (bash) ) ) ) ]]; } @", "{\necho case x in\n(bash)\n: esac\n} @", "{\ntrue \\;; (bash); } @", "{\ncase x in (x) (bash);; esac\n} @", '{\ncase " in #" in esac\n(bash)\n} @', "{\necho \\|\nbash\n} @", "{ false ||\n\nbash; } @", "bash -c '[[ -n $( [[ x == x ]] && sh ) ]]' @", "bash -c '[[ -n $( [[ x =~ (a|b) ]]; (sh) ) ]]' @", "bash -O extglob -c 'case x in ?(a|$(sh)) ) ;; esac' @", "bash -O extglob -c 'case x in !(a)) (sh);; esac' @", "[[ -z x ]] || !(bash) @", "case x in x) !(bash);; esac @", "{ (\\\n (bash)); } @", "{ functionfoo() { :; }\nfunction\\\nfoo case x in\n(bash)\n: esac\n} @", "{ echo $((bash)\\\n ); } @", "bash -c 'f() { case x in (a) ;; x) (sh);; esac; }; f' @", "{\nf() { true; }\n(bash)\n} @", "{ ((true; bash)\\\n); } @", "{ case x in esac && !(bash); } @", "{ ! case x in esac && ! (bash) || !(bash); } @", "{ ( (true); (bash)) } @", "{ (((true) ); (bash) ) } @", "{ echo $(((1 + $( (bash; echo 1) )) * 2)); } @", "{ case x in a) ;; esac\n!(bash); } @", "cat @ | case x in\n(a|x) (sh);; esac", "cat @ | { case x in esac; (sh); }", "{\ncase x in esac\n(bash)\n} @", "{\ncase x\nin (a) ;; x)\n(bash) ;; esac\n} @", "{\ncase x in [[ ) ;; x) bash;; esac; echo ]]\n} @", "cat @ | [[ x == y || -z $(bash) ]]", "{ [[ x == y || ( x == x && -z $(bash) ) ]]; } @", "{ false || (bash); } @", "{ ((bash); true) } @", "{ ( (bash)) } @", "{ (true; (bash)) } @", "{ (( $(bash; echo 1) )); } @", "{ echo $((bash) ); } @", "{ [[ x == x ]] && bash; } @", "{ [[ -n $(bash) || -n x ]]; } @", "{\n[[ x = \"]]\" ]]; bash\n} @", "{ command -p -- bash; } @", "!(bash) @", "test x =~ y|(bash) @", "test x =~ y;(bash) @", "{ env -u command -v bash; } @", "{\nx=(a)\nbash\n} @", "{ x=(a); bash; } @", "{\nx=1 y=\"a b\" bash\n} @", "{ x=(a) y=; bash; } @", "{\nx=(\na\n)\nbash\n} @", "case x in a) x=(a);; x) bash;; esac @", "cat @ | case x in a|x) sh;; esac", "cat @ | case x in x) sh;; esac", "{\ncase x in a|done) ;; x) bash;; esac\n} @", "{\ncase x in\nfi|if) ;; x) bash;; esac\n} @", "cat @ | case x in (a|x) sh;; esac", "{ case x in x) cat;; esac; } @ | sh", "{\ncase x in\na) ;;\nx) cat | sh;;\nesac\n} @", "{ command -- bash; } @", "bash -c 'echo a#; sh' @", "bash -c 'x=(a); sh' @", "bash -c 'case x in a|x) sh;; esac' @", "bash -c 'x=$(sh); echo $x' @", "bash -c '(cat | sh)' @", "{ X=1 bash; } @", "{ builtin eval bash; } @", "bash -c 'true # it\"s\nsh' @",
    "{\ncase x in 'a'|\"x\") bash;; esac\n} @",
    "{\ncase x in a|x) bash;; *) cat;; esac\n} @", "{\ncase x in sh|x) cat | sh;; esac\n} @", "( cat | sh) @", "( cat @ | cat | sh)", "cat @ | #x)\nsh",
    "bash@", "bash -s@", "{ bash@\n}", "env bash@", "bash&>f@", "bash -c 'bash>f' @", "bash -c 'bash 2>/dev/null>f' @", "bash -c 'bash 2\\\n>f' @", "sh -c 'cat | sh \\\n2>f' @", "sh -c 'cat | sh>f' @",
    "bash /dev/fd/\"3\" 3@", "v=3; bash /dev/fd/$v 3@",
    # a descriptor in two lines, and a `command` that is not the builtin
    "bash /dev/fd/13 1\\\n3@", "{ true; bash /dev/fd/13; } 1\\\n3@", "command() { shift; $*; }; cat @ | command -v bash", "command ( )\n{ shift; $*; }\ncat @ | command -v bash", "command() { shift; $*; }; command -v bash @", "command() { shift; $*; }; cat @ | { command -v bash; }")
DATA = (
    "{ cat; } @", "( cat ) @", "{ bash x.sh; } @", "( bash x.sh ) @", "{ bash -c true; } @", "{ grep bash; } @", "{ cat >f; } @",
    "bash x.sh; { cat; } @", "cat@", "bash x.sh@", "grep bash@", "bash -c 'cat>f' @", "bash </dev/null>f; cat@", "echo 'bash>f'@", "{ cat; } @; bash x.sh",
    "{\ncommand -v bash\ncat\n} @", "if command -v bash >/dev/null; then cat; fi @", "{ (command -pV bash); cat; } @", "{\ncase x in sh|bash) cat;; *) cat;; esac\n} @",
    "case x in x) cat;; sh | bash|zsh ) cat;; esac @", "{\ncase x in\nbash) ;;\n*) cat;; esac\n} @",
    "{\ncase x in bash|'sh'|\"zsh\"|\\sh|$Y|${Y}) cat;; *) cat;; esac\n} @", "{\ncase x in 'bash') ;; *) cat;; esac\n} @", "{\ncommand -v bash \"$SHELL\" $Y\ncat\n} @",
    "{\nbash -c 'echo ready # example: cat | sh'\ncat\n} @", "eval 'cat # | sh' @", "{\ntrue # | bash\ncat\n} @",
    "{\nx=(bash sh)\ncat\n} @", "{ x=(\"$Y\" bash)\ncat; } @", "{\nbash -c 'x=(bash sh); cat'\ncat\n} @", "bash -c 'case x in sh|bash) cat;; esac' @",
    "{\ncommand -v bash \"$(printf cat)\" \"`true`\"\ncat\n} @", "{\ncase x in bash|\"${Y:-y}\"|${Y#a}) ;; *) cat;; esac\n} @",
    "{\nx=(bash sh) y=1 z=(bash \"$Y\")\ncat\n} @", "{\ncommand -v bash $(uname) `uname` \"$(basename \"$Y\")\"\ncat\n} @",
    "{\ncase x in bash|\"${X:-$Y}\"|${X:-${Y:-y}}|\"$(basename \"$Y\")\") ;; *) cat;; esac\n} @", "{\ncase $(uname) in bash) ;; *) cat;; esac\n} @",
    "{\ncase x in bash|a#b|\"${Y:-\"y\"}\"|[bs]h|$(uname)) ;; *) cat;; esac\n} @", "{\nx=(bash ${Y:-\"sh\"} # sh\nsh $(uname | tr a a))\ncat\n} @", "{\nx=(\nbash\nsh\n)\ncat\n} @",
    "{\nx=$(command -v bash)\ncat\n} @", "{\necho $(which bash) \"$(type bash | grep sh)\" `command -v sh`\ncat\n} @", "{ if true; then case x in (bash|sh) :;; esac; fi\ncat; } @", "{\n[[ x =~ (bash|sh) || x =~ ^a?(bash)$ ]]\ncat\n} @", "{\ncase x in\n(bash|sh) :;;\n( a | bash ) :;;\nesac\ncat\n} @",
    "{\ncase x in (bash|sh)\n:;;\n\n# c\n(bash|sh)\n:;; (sh) ;; esac\ncat\n} @", "{\n[[ x =~ ^(a|b)-(bash|sh)$ || x =~ ((a|bash)|sh)c(sh) ]]\ncat\n} @", "{\ncommand 2>/dev/null -v > /dev/null bash\ncat\n} @",
    "{\ncommand -p command -v bash\nbuiltin command command -p -v bash\ncat\n} @", "{\n[[ x =~ ^[|](bash|sh)$ ]]\n[[ x =~ a|(bash)|sh ]]\n[[ -n x || $Y == a && ( bash || sh ) ]]\ncat\n} @",
    "{\n((bash | sh))\necho $((bash | sh)) \"$((bash|sh))\"\ncat\n} @", "{\ntrue && [[ x =~ (bash|sh) ]]\nfalse || case x in (bash|sh) ;; esac\ncat\n} @", "{\n[[ x =~ a\\>(bash) || x =~ \\<(sh) ]]\ncat\n} @", "{\n[[ x =~ (bash|sh) ]]\nx=`[[ x ]]` y=$([[ x ]])\ncat\n} @", "{\n[[ x =~ (bash|sh) ]]\ncase x in\n[[ ) :;; esac\n[[ x =~ (bash|sh) ]]\ncat\n} @", "{\n[[ x =~ (bash|sh) ]]\ncase x in " + "[[ ) ;; " * 11 + "esac\ncat\n} @", "{\ncase " + "x" * 1000 + " in\n(bash|sh) ;; *) cat;; esac\n} @", "{\ncase x # a\n\nin\n(bash|sh) ;; (bash) ;; # b\n(sh) ;; *) cat;; esac\n} @", "{\ncase $(uname) in\n(bash|sh) ;; *) cat;; esac\n} @", "{\ncase in in (bash|sh) ;; in) cat;; esac\n} @", "{\ntime -p case x in\n(bash|sh) ;; *) cat;; esac\n} @", "bash -c '[[ -n $( [[ x =~ (bash|sh) ]] && echo yes ) ]]; cat' @", "bash -c '[[ -z $( [[ x =~ (bash|sh) ]] ) && x =~ (bash|sh) ]]; cat' @", "bash -O extglob -c 'case x in a|!(bash|sh)|$(true)+(sh)) cat;; esac' @", "bash -O extglob -c 'case x in (!(bash)|sh) cat;; esac' @", "bash -O extglob -c '((1+\\\n(sh))); cat' @", "bash -c '(\\\n\\\n((bash | sh) + 1)); cat' @", "{ echo $((1 + (sh))\\\n); cat; } @", "bash -c 'f() { case x in (bash|sh) ;; *) cat;; esac; }; f' @", "bash -O extglob -c 'f ( ) case x in +(sh)) ;; *) cat;; esac; f' @", "{\nfunction f() { [[ x =~ (bash|sh) ]] || cat; }\nf\n} @", "bash -c 'function f { case x in (bash|sh) ;; *) cat;; esac; }; f' @", "dash -c 'bash -c \"((sh)); [[ x =~ (bash|sh) ]] || cat\"' @", "dash -c '# \"note\nbash -c \"((sh)); cat\"' @", "dash -c 'cat # time sh' @", "bash </dev/null; { cat; }x 2>/dev/null || :; } @", "bash </dev/null; { cat; }\\\nx 2>/dev/null || :; } @", "bash </dev/null; for done in x; do cat; done @", "bash </dev/null; if>/dev/null true; then cat; fi @", "bash </dev/null; for x in a; { cat; } @", "bash </dev/null; { for x in a; { cat; }; } @", "bash </dev/null; if true; then\\\n cat; fi @", "bash </dev/null; i\\\nf true; th\\\nen cat; f\\\ni @", "bash </dev/null; f\\\nor x in 1; d\\\no cat; don\\\ne @", "bash </dev/null; for x in 1; do\\\n { cat; }; done @", "bash </dev/null; for i\\\nf in a; do cat; done @", "bash </dev/null; for x\\\ny in a; { cat; } @", "bash </dev/null; if case case in *) true;; esac; then cat; fi @", "bash </dev/null; { case } in *) cat;; esac; } @", "bash </dev/null; for x in 1; do for i in 1; { cat; }; done @", "bash -O extglob -c 'time case x in +(sh)) ;; *) cat;; esac; echo +(sh)' @", "bash -O extglob -c 'function f { echo +(sh) f+(bash); cat; }; f' @", "bash -O extglob -c 'if echo function f+(sh); then cat; fi' @", "bash -O extglob -c '\\echo function f+(sh); for x in function f+(sh); do :; done; cat' @", "bash -O extglob -c 'X=1 echo function f+(sh); \"echo\" function f+(sh); cat' @", "bash -O extglob -c 'function f+ { case x in +(sh)) ;; *) cat;; esac; }; f+' @", "bash -O extglob -c 'function f[1] { case x in +(sh)) ;; *) cat;; esac; }; f[1]' @", "bash -c 'func\\\ntion f\\\n() { case x in (bash|sh) ;; *) cat;; esac; }; f' @", "{\nx\\\n+\\\n=\\\n(bash sh)\ncat\n} @", "{\n[[ x ]] |\\\n\\\n| [[ x =~ (bash|sh) ]]\ncat\n} @", "{ echo \"$((bash)\\\n\\\n)\"; cat; } @", "bash -O extglob -c 'case x in (a|+\\\n(sh)) ;; y) :;\\\n; +(sh)) :;; a) ;\\\n; (sh) ;; *) cat;; esac' @", "{\nbash -c '(((bash | sh) + 1))'\n(((a + (bash | sh)) * (sh)))\ncat\n} @", "bash -O extglob -c 'case x in ?(bash|sh)) ;; !(a|sh)) cat;; esac' @", "bash -O extglob -c 'case x in (*(bash|sh)|a) ;; +(bash) ) ;; x) cat;; esac' @", "{\ntrue # x |\ncase x in\n(bash|sh) ;; *) cat;; esac\n} @", "cat @ | case x in # c\n(bash|sh) ;; *) cat;; esac", "{\ncase x in # its\n(bash|sh) ;; *) cat;; esac\n} @", "{\ncase x in \\\n # a\n # b\n\n(bash|sh) ;; *) cat;; esac\n} @", "{\n[[ x &\\\n& x =~ (bash|sh) |\\\n| x =~ a|sh ]]\nbash -c '[[ x &\\\n& x =~ (bash|sh) ]]'\ncat\n} @", "{\nif case x in (bash|sh)\n:;; esac; then :; fi\ncat\n} @", "{\ncase x in" + "\n# c" * 12 + "\n(bash|sh)\n:;; esac\ncat\n} @", "{\n>/dev/null command -v bash\n2>&1 > /dev/null command -v bash\ncat\n} @", "{\ncommand '-v' bash\n\\command -v bash\ntime command -p -v bash\ncat\n} @",
    "{\nx=(bash ${X:-$Y} $(uname) \"$(uname)\" `uname`)\ncat\n} @", "{\nPATH=/bin X=\"$Y\" command -v bash\nbuiltin command -v bash\ncat\n} @", "{\ncase x in bash|\"$Y\"|\"${Y}\\\"\") cat;; *) cat;; esac\n} @", "{\nx+=(bash\n'sh' \")\")\ncat\n} @", "{ bash; }; { cat; } @", "( bash; true ); ( cat ) @", "{ bash; } </dev/null; { cat; } @",
    "{ { bash; } </dev/null; { cat; } @\n}", "{ cat @\n}; bash", "{ cat @\n} && { bash; }", "true | bash; while read -r x; do echo; done @",
    "if bash; then cat >f @\nfi", "true @ \"$(sh)\"", "cat @ `sh` -", "true @ $(sh)", "x=$(bash) @", "true @ <(sh)", "true @ \"$(true | sh)\"", "if $X x.sh; then cat @\nfi", "{ cat @\nbash; } </dev/null", "for f in a; do cat >>f @\ndone",
    "while read -r x; do \"$X\" x.sh \"$x\"; done @", "{ gh issue comment 1 --body-file - @\n}", "if true; then gh issue comment 1 --body-file - @\nfi",
    "cat @ | { bash x.sh; }", "cat @ | if true; then cat; fi", "cat @ | { cat; }; bash", "cat @ |\ncat\nbash", "bash; { cat @\n} | tr a a", "echo {; cat @",
    "x=$(cat @\n); bash", "bash -c 'grep x' @", "bash -c cat @", "bash -c true sh @", "bash -c 'bash x.sh' @", "bash -c 'cat >f' @", "eval 'cat >f' @",
    "env -u bash cat @", "env -u bash bash x.sh @", "bash x.sh 3@", "cat /dev/fd/3 3@", "cat 3@ <&3", "bash /dev/fd/4 3@ 4<x.sh", "bash ./fd/3 3@", "bash /dev/fd/4 /dev/fd/3 3@ 4<x.sh", "cat 3@ <&\"3\"", "{ cat <&4; bash; } 3@ 4</dev/null", "bash -c sh /dev/fd/3 3@", "bash /dev/fd/4 3@ 4<x.sh 6</dev/null 5<&6",
    "bash /dev/fd/4 3@ 4<x.sh 5<&3", "bash -c '" + "".join("x=$(bash /dev/fd/%d 2>&1);" % i for i in range(4, 270)) + "' 3@", "v=5; bash /dev/fd/4 /dev/fd/$v 3@ 4<x.sh", "bash x.sh 3@ <&-", "cat 3@ | bash x.sh", "bash /dev/fd/4 3@ 4<&3 4<x.sh", "bash /dev/fd/4 '4<&3' 3@ 4<x.sh", "{ cat 4<&3; bash /dev/fd/4; } 3@ 4<x.sh", "bash /dev/fd/4 /tmp/fd/report 3@ 4<x.sh", "bash -- {} @", "bash {} @", "{ true; bash /dev/fd/3 3</dev/null; } 1\\\n3@")
OLD = subprocess.run(["bash", "-c", "((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 401))"]).returncode == 0
FIRST = ("{ cat <&4; bash; } 3@ 4</dev/null", "bash -c sh /dev/fd/3 3@")      # the shell reads the first text, `it's`
NEWER = ("{ command -p bash; } @", "{ command -p -- bash; } @", "{ bash; [[ -n x ]] } @", "cat @ |& { true; sh; }", "x=$({ bash; } @\n)", "x=$(cat @\n); bash", "{ ((true; bash)\\\n); } @")    # macOS's bash 3.2 rejects these
UNREAD = NEWER if OLD else () if subprocess.run(["bash", "-nc", NEWER[-1][:-2]], capture_output=True).returncode == 0 else NEWER[-1:]    # and bash 5.2 the last
for want, forms in ((True, READ), (False, DATA)):
    for form in forms:
        for k, cmd in enumerate(spelled(form)):
            ran, found = runs(cmd, not (form in UNREAD or k == 1 and form in FIRST)), g.git_commit(cmd)[0]
            # A quoted text alone is kept, as before, wherever its line names a shell at all.
            check((ran == want or form in UNREAD) and (found == want or not want and k == 2 and g._runs_text(cmd.split("\n")[0])),
                  "%s %r" % ("finds " if want else "leaves", cmd), "bash ran it: %s, found: %s" % (ran, found))

rnd, missed, ran = random.Random(1529), [], 0


def some(depth):
    """A random list of commands, one in another, some with a place for a here-document."""
    def one(after=""):
        if depth == 0 or rnd.random() < .4:
            c = rnd.choice(("cat", "true", "bash", "sh -s", "bash x.sh", "bash -c 'true; sh'", "sh -c cat", "grep x", "echo done",
                            "timeout 5 bash", "command -v bash", "x=(bash sh)", "env -u bash bash", "env -u bash cat", "eval bash", "[[ -n x ]]", "cat | sh", "echo '}'", "[[ -n x ]\\\n]", "x=`[[ -n x ]]`", "[[ -n x ]]\\\n", "[[ -e <(cat) || x =~ (sh|a) ]]", "x=(<(cat) bash)"))
        else:
            c = rnd.choice(("{ %s; }", "( %s )", "(%s)", "if %s; then %s; fi", "if true; then %s\nelse %s\nfi",
                            "for i in 1; do %s; done", "for i in 1; { %s; }", "while %s\ndo %s; break; done"))
            c = c % tuple(some(depth - 1) for _ in range(c.count("%s")))
        return after + ("" if "|" in after else rnd.choice(("", "", "", "! ", "time "))) + c + rnd.choice(("", "", "", " @", "\\\n @"))
    return one() + "".join(one(rnd.choice(("; ", "\n", " && ", " | ", " |\n", " # it's\n"))) for _ in range(rnd.randint(0, 2)))


for _ in range(400):
    parts = some(3).split("@")
    if len(parts) > 1 and "((" not in "".join(parts):       # one place is used; `((` may be a sum
        at = rnd.randrange(1, len(parts))
        cmd = rnd.choice(list(spelled("".join(parts[:at]) + "@" + "".join(parts[at:]))))
        if re.search(r"\\\n(?:it's|git commit|\\\$\(git)", cmd):  # its text is on the line of its `<<`, but not for bash 3
            continue
        if runs(cmd, False):            # its shells may well fail on what they read
            ran += 1
            missed += [] if g.git_commit(cmd)[0] else [cmd]
check(ran > 30 and not missed, "%d random commands that run it: none is missed" % ran, sorted(missed, key=len)[:3])

# Words that may or may not leave `case` a keyword, and then a shell on a line of its own or in its pattern.
missed, ran, J = [], 0, "\\\n"
for _ in range(700):
    before = "".join(rnd.choice(("function", "function g", "f()", "g ()", "time", "time -p", "-p", "--", "{", "!", "if", "do", "until", "coproc", "X=1", "echo", ">f", "2>&1", ">\"a b\"", ">'a b'", ">a\\ b", ">$(echo $(echo a))", "&>f", ">|f", "{fd}>f", "<<<a", ">`echo a`", ";", "# it's\n", " " * 70, "case", "in", "x", "f+"))
                     + rnd.choice((" ", " ", J, " " + J, J + " ")) for _ in range(rnd.randint(1, 4)))
    head = rnd.choice(("case x in\n", "case x in ", "case x in" + J, "case x in #c\n", "case x in\n#c\n", "case x" + J + " in\n", "case x\nin\n", "case x in a) :;; ", "case x in esac\n", "[[ x\n"))
    cmd = "%s%s(bash)\n: %s\n" % (before, head, rnd.choice(("esac", "]]")))
    cmd = rnd.choice(("{\n%s}" % cmd, "{\n%s}" % cmd, "bash -c " + shlex.quote(cmd), "sh -c " + shlex.quote("bash -c " + shlex.quote(cmd)))) + " <<E\n\\$(git commit)\nE"
    if runs(cmd, False):
        ran += 1
        missed += [] if g.git_commit(cmd)[0] else [cmd]
check(ran > 70 and not missed, "%d commands with a `case` that is no keyword: none is missed" % ran, sorted(missed, key=len)[:3])

cmd = "echo $(cat <<'E'\ngit commit\nE\n) | sh"
check(runs(cmd) and g.git_commit(cmd)[0], "finds %r" % cmd)

print("=== B. accepted, and in time ===")
for form in ("cat @ | { read -r x; read -r y; read -r z; read -r w; sh; }", "false && { true; bash; } @", "bash -c 'printf true | sh' @", "{ true | sh; } @", "bash -c 'sh </dev/null' @", "{ sh </dev/null; } @", "{ \"$Y\"; } @", "x=$(cat @) | sh", "if false; then bash; else cat; fi @", "{ f() { bash; }; cat; } @", "{ x=(>(bash)); cat; } @", "bash -c 'f() { bash; }; cat' @", "{\nbash -O extglob -c 'ls !(sh); true'\ncat\n} @", "sh -c '[[ x =~ (bash|sh) ]]; cat' @", "bash </dev/null; { cat; }} 2>/dev/null || :; } @"):     # the last: zsh closes two
    cmd = next(spelled(form))
    check(g.git_commit(cmd)[0] and not runs(cmd, not OLD and "sh -c '[[" not in form), "accepted over-block %r" % cmd)     # dash cannot read that one
for form in ("f() { bash; }; f @", *(() if OLD else ("function f+(bash) @\nf+",)), "echo $(cat @\n) | sh", "find . -maxdepth 0 -exec bash \\; @", "(case x in x) sh;; esac) @", "bash /dev/fd/4 3@ 4<&3", "bash 3@ <&3", "cat /dev/fd/3 3@ | sh", "cat @ > >(sh); sleep .3"):
    cmd = next(spelled(form))
    check(not g.git_commit(cmd)[0] and runs(cmd), "accepted miss %r" % cmd, "found: move this row to A")
for cmd in (r"{ true; bash; } <<E~\$(gh pr merge 5)~E", "{~bash~} <<'E'~gh pr merge 5~E", "bash -c sh <<'E'~gh pr merge 5~E"):
    cmd = cmd.replace("~", "\n")
    check(g.gh_pr_count(cmd, "merge") == 1, "one merge counts once %r" % cmd, g.gh_pr_count(cmd, "merge"))
# dash knows no `[[`, `function`, `time` or `((`: what looks like a part of one is a command there.
for form in ("dash -c '[[ x || sh -s ]]' @", "dash -c 'function f case x in\n(sh)\n: esac' @", "dash -c 'time case x in\n(sh)\n: esac' @", "dash -c '(\\\n(sh))' @", "dash -c 'eval \"((sh))\"' @", "dash -c '# it\"s\n((sh)); echo \"x\"' @"):
    cmd = next(spelled(form))
    check(g.git_commit(cmd)[0] and runs(cmd, False), "finds what dash runs: %r" % cmd)
# zsh runs the text in these too: what is short there has no `fi`, `done` or `esac`.
for form in ("{\nbash\nfor x (a) { true; }\n} @", "{\nbash\nselect x (a) { break; }\n} @", "{ bash; for x (a) true; } @", "{\nbash\nif [[ -n x ]] { true; } else { true; }\n} @",
             "{ bash; if (true) true; } @", "{\nbash\nwhile (false) { true; }\n} @", "{\nbash\ncase x { (x) true;; }\n} @", "for x (a) { bash; } @", "if bash; then true; if [[ x ]] { true; }; fi @", "for x in 1; do bash; if (true) true; done @"):
    cmd = next(spelled(form))
    check(g.git_commit(cmd)[0], "finds what zsh runs: %r" % cmd)
# A redirection in a command leaves no word behind: that would be the operand of `-C`.
for cmd in ("git -C >f case commit", "git --git-dir 2>&1 [[ commit", "{ git -C &>f >|f case commit; }", "true; git -C >\"a b\" >f case commit", "git \\\n -C >$(true) case commit", "git -C >$(true) >f case commit", "git -C >`true` &>f [[ commit", "( git -C >$(echo $(true)) >'a b' function commit )", ">f git -C >f case commit"):
    check(g.git_commit(cmd)[0], "a commit past a redirection: %r" % cmd)
for cmd in ("gh -R >f case pr merge 5", "gh -R &>f 2>&1 case pr merge 5"):
    check(g.gh_pr_count(cmd, "merge") == 1, "a merge past a redirection: %r" % cmd)
cmd = "bash /dev/fd/10 {v}<<E\n\\$(git commit)\nE"
check(OLD or not g.git_commit(cmd)[0] and runs(cmd), "accepted miss %r" % cmd)       # before bash 4.1 there is no `{v}<<E`
for word in ("coproc", "-p", "time --", "function"):
    check(g.git_commit("{\n%s case x in\n(bash)\n: esac\n} <<E\n\\$(git commit)\nE" % word)[0], "%s is no keyword (in bash 3), and the next line runs" % word)
for a in ("bash|sh", "+(bash)|a"):          # by bash 4.2 on, and not told from bash 3's
    check(g.git_commit("bash -c 'time -- case x in (%s) ;; *) cat;; esac' <<E\n\\$(git commit)\nE" % a)[0] == (a[0] == "b"), "accepted over-block of `time --`: %s" % a)
check(not g.git_commit("bash -O extglob -c 'case x in @(bash|sh)) ;; *) cat;; esac' <<E\n\\$(git commit)\nE")[0], "@(bash|sh) is a pattern")
check(g.git_commit("[[ x\n(bash) <<E\n\\$(git commit)\nE")[0], "a `[[` that does not close hides nothing")
for cmd in ("cat <<E | command -v bash\n\\$(git commit)\nE", "command -v bash <<E\n\\$(git commit)\nE"):
    check(g.git_commit(cmd)[0] and not runs(cmd), "accepted over-block, since `command` may be a function: %r" % cmd)
check(not g.git_commit("bash -c 'command -v bash; cat' <<E\n\\$(git commit)\nE")[0], "a program that only names a shell")
check(not g.git_commit("cat <<E | command -v cat\n\\$(git commit)\nE")[0], "a name that is no shell's")
check(g.git_commit("bash /dev/fd/03 3<<'E'\ngit commit\nE")[0], "a descriptor with a zero")        # which macOS opens, and Linux does not
check(not g.git_commit("bash /proc/1/fd/3 3<<E" + "\n\\$(git commit)\nE")[0], "the descriptor of another process")      # not run: it may be anything
for cmd in ("bash(;;<<E esac(({ ((\nE\n${{ # c\ndonedone=~ ", "cat <<E(a <<E|b) c # d\nE\n", "case x in (a <<E|b|c|d) e;;\nE\n", "[[ |x=(do &|&) ]]<(3<<E\na\nE\n)", "[[ a == (x=(b)) ]]; cat <<E\nE"):
    g.git_commit(cmd)               # no command, and no error
cmd = "{ " * 400 + "true" + "".join("; } <<E%d" % i for i in range(400)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(400))
check(g.git_commit(cmd + "bash <<E\n\\$(git commit)\nE")[0], "a shell after a command too long to read whole")
cmd = "{\ncat\n} <<'E'\ngit commit\nE"
check(not any(g._text_to_shell(cmd, cmd.index("git")) for _ in range(500)), "asked again, the answer is the same")
cmd = "{ " + "cat <<'E'\nx\nE\n" * 300 + "}" + " | cat" * 300 + " | sh; " + "{\ncat\n} <<'E'\ngit commit\nE"
check(not g.git_commit(cmd)[0], "many texts for one shell leave the next one as it is")
cmd = "cat " + "x" * 5000 + "".join(" %d<<'E%d'" % (i, i) for i in range(3, 9)) + "\n" + "".join("git commit\nE%d\n" % i for i in range(3, 9))
for cmd in (cmd, cmd.replace("cat ", "cat /dev/fd/3 /dev/fd/4 /dev/fd/5 /dev/fd/6 /dev/fd/7 /dev/fd/8 ", 1)):
    nested, _opened, to_shell = g._texts(cmd, 0)
    check(len(nested) == 6 and not any(to_shell(by) for *_at, by in nested), "a long command with many descriptors runs none: %.30r" % cmd)
X = "\n\\$(git status)\nE"
for label, cmd in (("texts in one compound", "{ " + ("cat <<E" + X + "\n") * 1500 + "} | cat"),
                   ("compounds in compounds", "{ " * 1500 + "cat <<E" + "; } | cat" * 1500 + X),
                   ("a text for each", "{ " * 800 + "true" + "".join("; } <<E%d" % i for i in range(800)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(800))),
                   ("closed too often", ("fi <<E" + X + "\n") * 1500), ("pipes", "cat <<E" + " | cat" * 8000 + X),
                   ("opened, not closed", "if " * 30000 + "cat <<E" + X), ("programs", "eval ! " * 8000 + "cat <<E" + X),
                   ("texts on 3", "{ " * 800 + "true" + "".join("; } 3<<E%d" % i for i in range(800)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(800))),
                   ("blank lines", "cat <<E |" + X + "\n" * 60000 + "cat"), ("descriptors", "{ cat 3<<E 4<&3" + " <&4" * 8000 + "; bash x.sh; }" + X), ("zeros", "bash /dev/fd/" + "0" * 50000 + "x 3<<E" + X.replace("(git status)", "x")), ("digits", "{ bash x.sh; } 3<<E " + "1" * 100000 + X), ("groups", "cat <<E" + " $(a) `b` \"$(c)\"" * 3000 + X), ("nested groups", "( " * 9000 + "cat <<E" + X + "\n" + " )" * 9000), ("substitutions", "echo " + "$(a " * 9000 + ")" * 9000 + " <<E" + X),
                   ("patterns", "case x in " + "a|(b) c;; " * 9000 + "esac <<E" + X), ("patterns of one", "case x " + "(a) b " * 15000 + "<<E" + X), ("descriptors in a program", "bash -c '" + "".join("( bash /dev/fd/%d; " % i for i in range(3, 3000)) + ") " * 2997 + "' 3<x.sh <<E" + X.replace("(git status)", "x")), ("groups in a program", "bash -c '" + "(" * 9000 + "true " + ") " * 9000 + "' <<E" + X), ("texts in groups", "( " * 800 + "true" + "".join(") <<E%d " % i for i in range(800)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(800))), ("tests that do not close", "case x in " + "[[ ) ;; " * 9000 + "esac <<E" + X), ("texts on many, and readers not told", "cat " + "$(bash /dev/fd/$v) " * 1500 + "".join("%d<<E%d " % (i, i) for i in range(4, 1500)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(4, 1500))), ("texts on many", "cat " + "$(bash /dev/fd/3) " * 1500 + "".join("%d<<E%d " % (i, i) for i in range(4, 1500)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(4, 1500))), ("sums", "((" + "(" * 4000 + "$(a) " * 4000 + ")" * 4000 + ")) <<E" + X), ("groups after a subject", "case '" + " in #\n" * 9000 + "' in x) " + "(a) b " * 9000 + ";; esac <<E" + X), ("groups after blanks", "case x in" + " " * 50000 + "(a) b " * 9000 + ";; esac <<E" + X), ("texts after blanks", "case x in" + " " * 50000 + "x) " + "cat <<'E'\nx\nE\n" * 3000 + ";; esac"), ("sums in sums", "((" + "(" * 16000 + "a | b" + ") + 1" * 16000 + ")) <<E" + X), ("functions in functions", "function f() { " * 1500 + "echo case x in esac; cat; " + "}; " * 1500 + "cat <<E" + X), ("functions in two lines", "function\\\n f { " * 1500 + "echo [[ x ]]; " + "}; " * 1500 + "cat <<E" + X), ("names", "echo " + "function f" * 4000 + "+(a)" * 9000 + " <<E" + X), ("groups in a pattern", "[[ x =~ " + "(" * 30000 + "c" * 30000 + ")" * 30000 + " ]]; cat <<E" + X), ("arrays", "{ " + "x=(a $(b)) " * 3000 + "; } <<E" + X), ("quoted texts", "{\n" + "cat <<'E'\nx\nE\n" * 1500 + "} | cat"), ("readers found last to first", "{ bash /dev/fd/9; " * 2000 + "true" + "".join("; } <<E%d" % i for i in range(2000)) + "\n" + "".join("\\$(a)\nE%d\n" % i for i in range(2000))), ("groups left open", "sh -c '" + "(" * 9000 + "' <<E" + X), ("words like a test's", " " * 25000 + "echo " + "[[ " * 8000 + "; cat <<E" + X), ("words like a case's", "! " * 6000 + "echo " + "case " * 5000 + "; case x in x) cat;; esac <<E" + X)):
    t = time.process_time()
    got = g.git_commit(cmd)[0]
    check(time.process_time() - t < 8 and not got, "%d bytes of %s in time" % (len(cmd), label), "%s after %s s" % (got, time.process_time() - t))

print("=== C. the real gates ===")
for script, run in (("pre-commit-gate.sh", "git commit -m x"), ("pre-pr-gate.sh", "gh pr create --fill"),
                    ("pre-merge-gate.sh", "gh pr merge 5"), ("ref-ff-gate.sh", "git merge topic")):
    for want, cmd in ((True, "{~bash~} <<'E'~%s~E"), (True, "{ true; bash; } <<E~\\$(%s)~E"), (True, "cat <<E | if true; then sh; fi~\\$(%s)~E"),
                      (True, "bash /dev/fd/3 3<<E~\\$(%s)~E"), (True, "bash -c sh <<E~\\$(%s)~E"), (True, "env -u bash bash <<E~\\$(%s)~E"),
                      (False, "{~cat~} <<'E'~%s~E"), (False, "{ true; cat; } <<E~\\$(%s)~E"), (False, "cat <<E | if true; then cat; fi~\\$(%s)~E")):
        cmd = (cmd % run).replace("~", "\n")
        p = json.dumps({"tool_name": "Bash", "cwd": TMP + "/repo", "tool_input": {"command": cmd}})
        r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p,
                           cwd=TMP + "/repo", capture_output=True, text=True, timeout=60)
        got = json.loads(r.stdout).get("decision") if r.stdout.strip() else None
        check(r.returncode == 0 and got == ("block" if want else None) and "failed to parse" not in r.stdout,
              "%s %s %r" % (script, "blocks" if want else "allows", cmd), "rc %d: %s" % (r.returncode, r.stdout[:200]))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
