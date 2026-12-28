"""Shared git/gh command detection for busdriver enforcement gates.

Single source of truth for the command-word detection that was previously
mirrored (and drifting) across pre-commit / pre-pr / post-commit / post-pr /
post-merge-confirm gate scripts. Each gate's `python3 -c` block imports this
module via PYTHONPATH instead of re-implementing the parser.

Design invariants:
  * FAIL-CLOSED — when the command word is ambiguous the detectors err toward
    RECOGNIZING a git/gh invocation (so a gate blocks) rather than missing one
    (which would fail open and skip review).
  * Wrapper-aware — 'command', 'env', 'sudo', absolute-path wrappers
    (/usr/bin/env), wrapper options (env -i, sudo -u nobody, sudo -n) are all
    stripped to reach the real command word, WITHOUT per-wrapper option grammar
    and without ever skipping the git/gh executable token itself.
  * Quote-aware — top-level operator splitting and tokenization honor single/
    double quotes and backslash escapes, so `printf 'x; gh pr create URL'` is a
    single printf (not a synthetic create) and `'git' commit` / "/usr/bin/git"
    are recognized.

Stdlib only (re, os, shlex) so it is importable from a bare `python3 -c`.

KNOWN LIMITATIONS (a static command-string parser is a speed-bump against
casual/accidental bypass, NOT a sandbox — a determined actor with shell access
can always evade it, e.g. a script file or `python -c "subprocess.run(...)"`).
Deliberately NOT handled (tracked as a scoped follow-up):
  * Multiple protected operations in ONE command that target DIFFERENT repos
    (`cd /a && git commit; cd /b && git commit`) — the first match is returned,
    so only the first repo's marker is checked. Full coverage needs the GATE to
    validate every operation's repo, not just the detector.
  * cwd of a command-substitution / interpreter payload after a preceding `cd`
    (`cd /other && echo "$(git commit)"`) — nested chunks report target_dir=''
    (the process cwd), missing the `/other` scope.
  * Process substitution `<(...)` / `>(...)`, here-strings, a command piped into a shell
    (`echo '...' | bash`), and dispatchers like `xargs` / `find -exec` / `parallel` /
    `watch` / `script` are not traced (#1544).
These are fail-OPEN residuals accepted for the current threat model (stopping the
agent from ROUTINE unreviewed commits). Revisit if the gate must resist a
deliberate evader.

A miss that needs a spelling no ordinary command uses is a known limit too, not a
defect: ADR 0068 says when this reader is extended.
"""
import collections
import os
import re
import fnmatch
import functools
import itertools
import shlex

# Command wrappers that transparently precede the real command. Basename-matched
# so absolute-path forms (/usr/bin/env, /usr/bin/sudo) count too.
_WRAPPERS = frozenset((
    'command', 'env', 'sudo', 'doas', 'nohup', 'nice', 'time',
    'builtin', 'exec', 'stdbuf', 'setsid',
))

# Wrappers that take a non-option OPERAND before the command word: a duration
# (`timeout 5 CMD`) or a lockfile (`flock /tmp/l CMD`). `ionice` is NOT one of
# these -- it is option-only (`-c3`, `-c 3`) and needs no operand rule, so it
# lives in `_SCOPED_WRAPPERS` below instead. See its own note there for why
# latching the operand rule for it produced a verified false detection.
#
# `xargs` is DELIBERATELY ABSENT although #641 names it, and NO xargs spelling is
# modelled -- not the stdin-assembled one, and not the literal `xargs -0 git
# commit` either. It is not a lexical wrapper at all: it BUILDS the command line,
# taking argv from stdin and re-running the result zero or many times. Modelling
# it as one produced answers that were wrong rather than merely incomplete --
# `printf '%s\n' --repo other/repo | xargs gh pr merge 1` reported merge=True
# with override=False, so the gate would validate the CURRENT repo while gh
# merged another, and `xargs -n1 gh pr merge` reported gh_pr_count=1 for a
# command that can perform several, which is the number the pre-merge gate reads
# to refuse a multi-PR merge. Detecting only the spelling that happens to name
# `git` statically, while `printf commit | xargs git` sails past, buys coverage
# of one shape at the price of a confident wrong answer on others. Left as a
# documented miss and pinned in tests/test-gitcmd-detect.sh instead.
#
# This is a MEMBERSHIP set, deliberately NOT an arity table -- it carries no
# counts, offsets, or per-flag knowledge, which is the ladder #587/#593 exist to
# stop climbing (#593 non-goal 4) and which ADR 0032:368 already declines for
# `unshare -- CMD` / `chroot -- NEWROOT CMD` / `script -c CMD`. The rule it
# enables is uniform: inside one of these wrappers, a bare word that is NOT the
# target does not end the walk. `timeout -s TERM 5 git commit` therefore
# resolves without anyone teaching the walk what `-s` means.
#
# `xargs` is out of scope entirely -- see its own note above, and the known-miss
# rows in tests/test-gitcmd-detect.sh. So is `flock`'s own `-c` option, which
# hands a string to a shell without naming an interpreter, and a run-time
# ASSEMBLED command name (`printf git | xargs -I{} {} commit -m x`, where the
# command word is `{}` and the executable arrives on stdin -- verified to really
# run `git commit`), which is the residual ADR 0006 accepts and cmdword restates
# at its own _WRAPPERS note.
#
# DELIBERATELY NOT MEMBERS OF `_WRAPPERS`, and recognised only when the caller
# passes `wrapper_operands=True`. `_WRAPPERS` is read by the cd/pushd/popd walk
# and by two other scans, so widening it leaked straight out of this change's
# stated git/gh-only scope: with these names in it,
# `ionice -c3 echo cd /other; git commit` and
# `printf x | xargs -0 echo cd /other; git commit` began reporting `/other` as
# untrusted_cd (measured against main, which reports ''), a NEW false stall for
# a subprocess that cannot change the parent shell's directory. A separate set
# consulted only on the git/gh path keeps the blast radius where the scope says
# it is. (`timeout` did not show the same leak — its numeric operand stops that
# walk — which is exactly why membership, not observation, has to be the rule.)
#
# Scoped to the git/gh detection call sites via `wrapper_operands=True`, never to
# the cd/pushd/popd caller: walking past a bare word there would report a `cd`
# that a subprocess wrapper never performed in this shell, and a MIS-SCOPED
# detection is strictly worse than the miss it replaces (#593 bar 1).
_OPERAND_WRAPPERS = frozenset(('timeout', 'flock'))

# Recognised as wrappers on the same call sites, but they take NO bare operand
# before the command word -- everything they accept is an option (`ionice -c3`,
# `ionice -c 3`). They therefore must NOT latch the operand rule: doing so let
# the walk step over an ordinary command word and land on an ARGUMENT, so
# `ionice -c3 echo git commit` -- which only prints -- read as a commit
# (verified). Unlike the `timeout 5 echo git commit` over-block, which is a real
# ambiguity between an operand and a command word, this one was purely the wrong
# grammar: there is no operand to be ambiguous with.
#
# Kept out of `_WRAPPERS` for the same reason as `_OPERAND_WRAPPERS` -- that set
# is read by the cd/pushd/popd walk, where a subprocess wrapper must not
# manufacture a directory change.
_SCOPED_WRAPPERS = frozenset(('ionice',))

# Every launcher name the walks know. A re-cased one in a segment turns on the folded
# reading (#1257); see _case_readings.
_ANY_WRAPPERS = _WRAPPERS | _OPERAND_WRAPPERS | _SCOPED_WRAPPERS


# Launchers read only by their option tables, on the git/gh walk alone (#1544, #1574): Homebrew's
# gtimeout, macOS caffeinate and arch, moreutils chronic, expect's unbuffer, util-linux setpriv,
# runit's chpst, eatmydata, xvfb-run, dbus-run-session, systemd-run. Where the tables
# do not lead to a target, the command keeps the reading it had without these names. One
# over-block is accepted, a redirection where an option wants its value (see _listed_command).
# Out of the sets above for that reason: other scans read those.
_LISTED_WRAPPERS = frozenset(('gtimeout', 'caffeinate', 'chronic', 'unbuffer', 'arch', 'setpriv', 'chpst',
                               'eatmydata', 'xvfb-run', 'dbus-run-session', 'systemd-run',
                               'uv', 'poetry', 'bundle', 'direnv', 'mise', 'npx'))
# Of these, the runners of a project's own tools (#1584): (subcommands that run the command, letters and
# long names of the options that take a value). Any other option counts as a flag, so `uv run -m git
# commit`, which runs Python, is blocked too. npx runs a git it finds in npm's global bin directory. pipx is
# not here: it downloads what it runs, never the one on PATH. What this directory's .envrc or mise.toml
# sets is not read, as it is not when their shell hooks load it: refusing `direnv exec . gh …` would stop
# ordinary use. Another directory's .envrc is refused (see _may_move).
_RUNNERS = {
    'uv': (('run',), 'wifPpC', (
        '--extra', '--no-extra', '--group', '--no-group', '--only-group', '--no-editable-package', '--env-file', '--with',
        '--with-editable', '--with-requirements', '--package', '--python-platform', '--index', '--default-index',
        '--index-url', '--extra-index-url', '--find-links', '--index-strategy', '--keyring-provider',
        '--upgrade-package', '--upgrade-group', '--resolution', '--prerelease', '--prerelease-package', '--fork-strategy',
        '--exclude-newer', '--exclude-newer-package', '--no-sources-package', '--reinstall-package', '--link-mode',
        '--config-setting', '--config-settings-package', '--no-build-isolation-package', '--no-build-package',
        '--no-binary-package', '--cache-dir', '--refresh-package', '--python', '--color', '--allow-insecure-host',
        '--directory', '--project', '--config-file')),
    'poetry': (('run',), 'CP', ('--directory', '--project')),
    'bundle': (('exec',), 'r', ('--gemfile', '--retry')),
    'direnv': (('exec',), '', ()),          # then a directory, whose .envrc it loads
    'mise': (('exec', 'x'), 'CEPjc', ('--cd', '--env', '--profile', '--jobs', '--log-level', '--command')),   # then tools, then `--`
    'npx': ((), 'pwcCL', (                  # npm's own options that take a value, bar those of its other commands
        '--package', '--workspace', '--call', '--allow-scripts', '--allow-directory', '--allow-file', '--allow-git',
        '--allow-remote', '--cache', '--registry', '--reg', '--replace-registry-host', '--prefix', '--userconfig',
        '--globalconfig', '--location', '--loglevel', '--logs-dir', '--logs-max', '--script-shell', '--shell', '--node-options',
        '--node-gyp', '--before', '--enjoy-by', '--min-release-age', '--min-release-age-exclude', '--tag', '--omit',
        '--include', '--only', '--also', '--install-strategy', '--audit-level', '--os', '--cpu', '--libc', '--git',
        '--umask', '--user-agent', '--heading', '--scope', '--otp', '--auth-type', '--ca', '--cafile', '--cert', '--key',
        '--proxy', '--https-proxy', '--noproxy', '--local-address', '--maxsockets', '--fetch-retries',
        '--fetch-retry-factor', '--fetch-retry-maxtimeout', '--fetch-retry-mintimeout', '--fetch-timeout')),
}
# Options whose value a runner hands to a shell. flock's comes after its lock file: see _listed_command.
_SHELL_STRING_OPTS = {'mise': ('-c', '--command'), 'npx': ('-c', '--call')}
# Of these, the ones that may run the command in another directory or environment, by options
# (`chpst -C /x -e dir`, `setpriv --reset-env`) or by default (systemd-run: the service manager's),
# as the variables they then count as setting. By name: what the gate reads from the caller's
# directory or git config is then never taken for the command's (#1574). No shell word holds a NUL,
# so none of these is a word of the command.
_ELSEWHERE_SETS = {'chpst': ('GIT_DIR=\0', 'GH_REPO=\0'), 'systemd-run': ('GIT_DIR=\0', 'GH_REPO=\0'),
                   'setpriv': ('HOME=\0',)}
_ALL_LAUNCHERS = _ANY_WRAPPERS | _LISTED_WRAPPERS
_LAUNCHER_LETTERS = frozenset(w.replace('-', '') for w in _ALL_LAUNCHERS)     # for _case_readings


# #1272: launcher options whose value is the NEXT word (short letters, long words). A
# target-shaped value of one (`sudo -u git git commit`) is read as that value only when every
# word up to the command is something these tables know; see _command_argv.
_DETACHED_VALUE_OPTS = {
    'env': (frozenset('uCPa'), frozenset(('--unset', '--chdir', '--argv0'))),
    'sudo': (frozenset('acDghpRrtu'), frozenset((        # not -U: list mode only; not -C/-T:
        '--auth-type', '--chdir', '--group', '--host',          # their value is a number, so
        '--login-class', '--prompt', '--chroot', '--role', '--type', '--user'))),   # `-C git` runs nothing
    'doas': (frozenset('au'), frozenset()),
}
# ...options known to take no value (`env -i`, `sudo -n`).
_NO_VALUE_OPTS = {
    'env': (frozenset('iv'), frozenset(('--ignore-environment', '--debug'))),   # not `-`: it ends options
    # sudo: only flags that combine with any other (`-A -S`, `-i -s` are refused together)
    'sudo': (frozenset('EHkn'), frozenset((
        '--non-interactive', '--preserve-env', '--reset-timestamp', '--set-home'))),
    'doas': (frozenset('n'), frozenset()),
}
_NO_OPTS = (frozenset(), frozenset())   # a launcher missing from _NO_VALUE_OPTS knows no flags
# ...and options that make the launcher run no command at all: `sudo -l -u git git commit`
# only asks, `doas -C conf` checks a config, `env -0` refuses a command.
_RUNS_NOTHING_OPTS = {
    'env': ('0', frozenset(('--null',))),
    'sudo': ('lVvKeh', frozenset(('--list', '--validate', '--remove-timestamp', '--edit'))),
    'doas': ('CLs', frozenset()),   # `doas -s` runs a shell and refuses a command
}


def _takes_detached_value(wrapper, opt):
    """True when option word `opt` of launcher `wrapper` takes the next word as its value."""
    spec = _DETACHED_VALUE_OPTS.get(wrapper)
    if spec is None or opt in ('-', '--'):
        return False
    if not opt.startswith('-'):
        return False
    if opt.startswith('--'):
        return opt in spec[1]
    nov = _NO_VALUE_OPTS.get(wrapper, _NO_OPTS)
    for k, ch in enumerate(opt[1:], 1):     # a cluster: the first value letter takes the rest
        if ch in spec[0]:
            return k == len(opt) - 1
        if ch not in nov[0]:
            return False                    # unknown (`env -S`): no claim
    return False


# Value options _DETACHED_VALUE_OPTS leaves out on purpose (a number, or list mode only),
# which still take the next word: _may_take_value reads them as main does (#1567).
_OMITTED_VALUE_OPTS = {
    'env': (frozenset('LU'), frozenset()),   # BSD env's user
    'sudo': (frozenset('CTU'), frozenset(('--close-from', '--command-timeout', '--other-user'))),
}


def _murky_opt(wrapper, opt, host=False):
    """True when option word `opt` may leave `wrapper` running no command (`sudo -l`, under
    any reading), or holding its command in the option itself (`env -Secho`): the words after
    it are then no wrapper's (#1567)."""
    split = wrapper == 'env' and opt.startswith('--s')
    if wrapper == 'env' and opt[:2] != '--':
        stops = frozenset('S') | _DETACHED_VALUE_OPTS['env'][0] | _OMITTED_VALUE_OPTS['env'][0]
        for ch in opt[1:]:                  # a letter of the option, not of a value (`-uSHELL`)
            if ch in stops:
                split = ch == 'S'
                break
    return split or (_runs_nothing(wrapper, opt) and not host)


def _may_take_value(wrapper, opt):
    """True when option word `opt` of `wrapper` may take the next word as its value: read
    past cluster letters the tables do not know (`sudo -bp X`), and a long option by any
    abbreviation getopt_long accepts (`env --uns X`) (#1567)."""
    spec = _DETACHED_VALUE_OPTS.get(wrapper)
    if spec is None or opt == '--':
        return False
    if not opt.startswith('-'):
        return False
    more = _OMITTED_VALUE_OPTS.get(wrapper, _NO_OPTS)
    if opt.startswith('--'):
        return '=' not in opt and any(f.startswith(opt) for f in spec[1] | more[1])
    for k, ch in enumerate(opt[1:], 1):
        if ch in spec[0] or ch in more[0]:
            return k == len(opt) - 1
    return False


def _launcher_assignment(wrapper, word, opts_done=False):
    """True when launcher `wrapper` reads `word` as NAME=VALUE, not as its command: env any
    word with `=`, sudo one whose name has no `/` (`/opt/r=1/bin/env` is a path), doas none."""
    name = word.split('=', 1)[0]
    if '=' not in word or not name:
        return False
    if wrapper == 'doas':
        return False
    if word[:1] == '-':                     # env reads `-X=1` after `--` as one (#1376)
        return wrapper == 'env' and opts_done
    if wrapper == 'env':
        return True
    return wrapper == 'sudo' and not opts_done and '/' not in name   # sudo: `--` ends them


def _option_known(wrapper, opt):
    """True when the tables know option word `opt` of `wrapper` exactly: a value taker, a
    flag, or a value attached (`-uFOO`, `--user=x`)."""
    spec, nov = _DETACHED_VALUE_OPTS.get(wrapper), _NO_VALUE_OPTS.get(wrapper, _NO_OPTS)
    if spec is None or opt == '--':
        return False
    if not opt.startswith('-'):
        return False
    if opt == '-' or opt.startswith('--'):
        name = opt.split('=', 1)[0]
        return (opt in spec[1] or opt in nov[1]
                or ('=' in opt and (name in spec[1]
                                    or (wrapper == 'sudo' and name == '--preserve-env'))))
    for k, ch in enumerate(opt[1:], 1):
        if ch in spec[0]:
            return True                     # detached (last) or attached (the rest)
        if ch not in nov[0]:
            return False
    return True


def _runs_nothing(wrapper, opt):
    """True when option word `opt` puts launcher `wrapper` in a mode that runs no command.
    Any prefix of --help/--version counts (GNU takes abbreviations); erring here only keeps
    the old reading."""
    if not opt.startswith('-') or opt in ('-', '--'):
        return False
    name = opt.split('=', 1)[0]
    spec = _RUNS_NOTHING_OPTS.get(wrapper, ('', frozenset()))
    if opt.startswith('--'):
        return len(name) > 2 and any(f.startswith(name) for f in spec[1] | {'--help', '--version'})
    vals = _DETACHED_VALUE_OPTS.get(wrapper, (frozenset(),))[0]
    for ch in opt[1:]:
        if ch in spec[0]:
            return True
        if ch in vals:
            return False                    # the rest of the word is a value
    return False


def _wrapper_base(t, fold):
    """The launcher name of token `t`; with `fold`, as APFS looks it up, so `SUDO`
    is sudo (#1257). shell_lex._bn keeps a builtin with no program (`EXEC`) exact."""
    if not fold:
        return t.rsplit('/', 1)[-1]
    import shell_lex
    return shell_lex._bn(t)

# Compound-command keywords that can precede a real command inside one segment
# (`then git commit`, `do gh pr merge 1`). Stripped so the command word behind
# them is still reached. 'in' is deliberately ABSENT: in `for x in 1` the word
# after it is a list item, not a command.
_SHELL_KEYWORDS = frozenset((
    'if', 'then', 'elif', 'else', 'fi', 'while', 'until', 'for', 'do', 'done',
    'case', 'esac', 'select', 'function',
    # `coproc git commit` launches the command (asynchronously) — the keyword is
    # not the executable.
    'coproc',
))


def _is_ansi_c_dollar(cmd, i):
    r"""True if the quote at cmd[i] opens an ANSI-C string `$'...'`.

    Requires a '$' immediately before it that is not itself ESCAPED: in
    `printf %s \$'x\'` the dollar is a literal, so this is an ordinary quote in
    which `\'` does NOT escape — treating it as ANSI-C kept the string open past
    its real end and swallowed the next line's live command (fail-OPEN,
    verified). An odd number of preceding backslashes means the '$' is escaped.
    """
    if i == 0 or cmd[i - 1] != '$':
        return False
    j = i - 2
    backslashes = 0
    while j >= 0 and cmd[j] == '\\':
        backslashes += 1
        j -= 1
    return backslashes % 2 == 0


def _ansi_c_text(body, v3=False):
    r"""A `$'…'` body as the text bash makes of it. An escape such as `\xc3` is a BYTE,
    so escapes and the literal text around them are read back as UTF-8 together
    (`\xc3\xa9` is é, not two characters); a decoded NUL ends the string. v3: as bash 3.2
    (macOS /bin/bash) reads it, which keeps `\u0067` as written and makes `\c?` 0x1f; bash
    4.2+ decodes the first and makes the second 0x7f. Callers read both and compare."""
    import shell_lex
    out, pos = bytearray(), 0
    for m in shell_lex._BASH_ESC_RE.finditer(body):
        out += body[pos:m.start()].encode('utf-8', 'surrogateescape')
        pos = m.end()
        if m.group(6) == '?':
            out.append(0x1f if v3 else 0x7f)
            continue
        if v3 and (m.group(3) or m.group(4)):
            out += m.group(0).encode('ascii')
            continue
        if m.group(3) or m.group(4):
            # As bash 5.3 in a UTF-8 locale: the original UTF-8 scheme of up to 6 bytes, so
            # surrogates and values past U+10FFFF too; nothing from 0x80000000 up.
            # shortcut: another locale gives other bytes for a non-ASCII one, which differ from
            # the 3.2 reading wherever these do, so the comparison still finds the tear.
            cp = int(m.group(0)[2:], 16)
            if not cp:
                break                                    # a NUL: bash ends the string here
            if cp < 0x80000000:
                out += _utf8_long(cp)
            continue
        t = shell_lex._bash_ansi_c(m.group(0))
        if not t:
            break                                        # a NUL: bash ends the string here
        if t == m.group(0):                              # kept as written: text
            out += t.encode('utf-8', 'surrogatepass')
        else:
            out += t.encode('latin-1')
    else:
        tail = body[pos:]
        if v3 and tail.endswith('\\c'):
            tail = tail[:-1]                             # 3.2 drops the c of a final, unpaired \c
        out += tail.encode('utf-8', 'surrogateescape')
    text = bytes(out).decode('utf-8', 'surrogateescape')
    if _drop[0]:
        return _hold(text)
    if '\\\n' in text:
        # Re-quoted, a backslash-newline would be joined away by the readers downstream
        # (strip_continuations), naming a different path than the one bash passes on.
        raise UnicodeError('backslash-newline')
    return text


def _utf8_long(cp):
    """cp in the original UTF-8 scheme (RFC 2279), which reaches 31 bits in up to 6 bytes."""
    if cp < 0x80:
        return bytes([cp])
    n = 2 if cp < 0x800 else 3 if cp < 0x10000 else 4 if cp < 0x200000 else 5 if cp < 0x4000000 else 6
    tail = []
    for _ in range(n - 1):
        tail.insert(0, 0x80 | cp & 0x3f)
        cp >>= 6
    return bytes([(0xff << (8 - n)) & 0xff | cp] + tail)


@functools.lru_cache(maxsize=64)
def _body_end(s, at):
    """shell_lex._subst_body_end(s, at), kept: every walk of a command asks for the same few."""
    import shell_lex
    return shell_lex._subst_body_end(s, at)


def _ansi_c_decoded(s, nested=False, v3=False, amb=None, shifts=False, bodies=None):
    """s with every live `$'…'` rewritten as the single-quoted literal bash makes of it,
    and every live `$"…"` as `"…"` (no message catalog), so `$'git' commit` and
    `$'\x67it' commit` read as `git commit` (#1400). Expansions (`$(…)`, `${…}`,
    backticks) and here-document bodies are copied as written: _all_chunks decodes each
    program it extracts at that program's own level, and a body is data here. A backslash
    right before `$'` or `$"` may be one an outer shell removes (`bash -c "\\$'git' …"` hands
    the child `$'git'`, while the extracted payload keeps the backslash), so the quote is
    decoded anyway in a program handed to another shell (nested): that only adds a reading.
    Over-block kept: a backslash the parent passed literally (`bash -c '\\$"git" commit'`, a
    program named `$git`) is dropped too. amb collects a `<<` inside a `((` read as
    subshells (a dollar quote comes before its `))`), a here-document here; shifts reads
    each such one as an arithmetic shift instead. bodies collects each unquoted
    here-document body: a shell may read it as a program (`bash <<EOF`).
    At the top level `\\$'git'` is a program named `$git`, so it is left as written. When a quote or expansion never closes, the text
    from there on is kept as written: bash runs the complete commands before it.
    shortcut: `$"…"` is read as its source text; a message catalog named by TEXTDOMAIN, which
    the hook cannot see, could translate it (as it could on main) -- revisit if one ships."""
    import shell_lex
    out, i, n, dq, pend, sep, arith_to = [], 0, len(s), False, [], True, 0
    # Positions for the arithmetic test, found once: per-`((` slicing was quadratic.
    closes = [m.start() for m in re.finditer(r'(?=\)\))', s)] if '((' in s else []
    quotes = [m.start() for m in re.finditer(r'[\'"]', s)] if closes else []
    while i < n:
        c, e = s[i], i + 1
        if sep and not dq and closes and s.startswith('((', i):
            arith_to = _arith_close(closes, i)   # up to here a `<<` may be a shift
        if c == '\\' and nested and not dq and s.startswith(("$'", '$"'), i + 1):
            i += 1
            continue
        if c == '\\':
            e = i + 2
        elif c == "'" and not dq:
            e = s.find("'", i + 1) + 1 or None
        elif c == '$' and not dq and s.startswith("'", i + 1):
            e = shell_lex._ansi_c_span(s, i)
            if e is None:
                break
            try:
                t = _ansi_c_text(s[i + 2:e - 1], v3)
            except UnicodeError:
                out.append(s[i:e])      # this word stays as written; the rest is still decoded
                i, sep = e, False
                continue
            # Always quoted: shlex.quote leaves `FOO=bar` bare, which would read as an
            # assignment where bash runs a program of that name.
            out.append("'" + t.replace("'", "'\"'\"'") + "'")
            i, sep = e, False
            continue
        elif c == '$' and not dq and s.startswith('"', i + 1):
            i += 1
            continue
        elif c == '$' and s.startswith('(', i + 1):
            e = _body_end(s, i + 1) + 1 or None
        elif c == '$' and s.startswith('{', i + 1):
            e = shell_lex._param_span(s, i, dq)
        elif c == '`':
            e = shell_lex._backtick_span(s, i)
        elif c == '"':
            dq = not dq
        elif dq:
            pass
        elif s.startswith('<<<', i):
            e = i + 3
        elif sep and s.startswith('((', i) and _arith_end(closes, quotes, i):
            e = _arith_end(closes, quotes, i)   # arithmetic: its `<<` is a shift, not a here-document
        elif s.startswith('<<', i) and i < arith_to and shifts:
            e = i + 2                   # read as a shift: what follows is read, not set aside
        elif s.startswith('<<', i):
            if i < arith_to and amb is not None:
                amb.append(i)
            hd = shell_lex._heredoc_delim(s, i)
            e = hd[1] if hd else i + 2
            w = s[i + 2:e]
            w = (w[1:] if w.startswith('-') else w).lstrip(' \t')   # `<<-` takes one hyphen
            # A quoted delimiter's body was split off already, unless an unquoted `<<` came
            # first on its line: _split_inert_heredocs keeps the whole line's bodies then.
            if hd and (w == hd[0][0] or re.search(r'(?<!<)<<-?[ \t]*[^\s\'"\\<]', s[s.rfind('\n', 0, i) + 1:i])):
                pend.append((hd[0], w != hd[0][0]))
        elif c == '\n' and pend:
            e = i + 1
            for hd, quoted in pend:     # one program per body, in introducer order
                t = shell_lex._heredoc_terminator(s, e, hd)
                if bodies is not None:
                    b = re.sub(r'(?m)^\t+', '', s[e:t[0]]) if hd[1] else s[e:t[0]]   # `<<-`
                    # As the shell hands an unquoted one on: \\, \$, \` and \<newline> lose the
                    # backslash.
                    bodies.append(b if quoted else re.sub(
                        r'\\([\\$`\n])', lambda m: '' if m.group(1) == '\n' else m.group(1), b))
                e = t[1]
            pend = []
        elif c == '#' and sep:
            e = s.find('\n', i)
            e = n if e < 0 else e       # a comment: decoding a \n in it would end it early
        if e is None:
            break
        out.append(s[i:e])
        # A word starts after an unquoted, unescaped blank or operator (`a\ #x` is one word),
        # and on the line after a here-document body.
        sep = not dq and (c == '\n' or (e == i + 1 and c in ' \t;&|()<>'))
        i = e
    return ''.join(out) + s[i:]


def _arith_close(closes, i):
    # Index past the first `))` after the `((` at i, or 0.
    import bisect
    k = bisect.bisect_left(closes, i + 2)
    return closes[k] + 2 if k < len(closes) else 0


def _arith_end(closes, quotes, i):
    # Index past the `))` ending the arithmetic command at s[i], or 0 when `((` there is not
    # read as one: no `))` follows, or a quote comes first (adjacent subshells, which bash
    # also accepts, may hold a command word, and `((echo '))'); …)` is two of them).
    import bisect
    k = bisect.bisect_left(closes, i + 2)
    if k == len(closes):
        return 0
    q = bisect.bisect_left(quotes, i)
    return 0 if q < len(quotes) and quotes[q] < closes[k] else closes[k] + 2


def _dollar_quoted(cmd):
    # A `$'` or `$"` may be live in cmd or in a program it hands on, once continuations are
    # joined (`$\<nl>'git'`) and another shell has removed backslashes (`bash -c "\$\"gh\" …"`).
    return '$' in cmd and re.search(r'\$\\*[\'"]', strip_continuations(cmd)) is not None


def _merge_decoded(exact, decoded, third):
    """Combine the exact and the decoded reading (#1400). Either alone: that one. The same
    scope: the decoded one, with `third` (amend, PR number), since it is how bash reads
    the words. Different scopes: the unresolvable scope every gate blocks on."""
    if not exact or not decoded:
        return exact or decoded
    # Over-block kept: `git -C $'/repo' commit` is torn too, since the exact reading takes
    # `$/repo`, and the two readings may have found different invocations.
    if (exact[1], exact[3]) == (decoded[1], decoded[3]):
        return (decoded[0], decoded[1], third, decoded[3])
    return (True, exact[1], third, _TORN_SCOPE)


_NL = r'(?:\\\n)*'              # line continuations, which join what is around them
# The word `case` and the start of another one.
_CASE_RE = re.compile(_NL.join('case') + _NL + r'[ \t](?:[ \t]|\\\n)*(?![\s#;&|()]|\\\n)')
_IN_RE = re.compile(r'(?:\s|\\\n|#[^\n]*\n)*' + _NL.join('in') + _NL + r'(?=[\s(])')
_ESAC_RE = re.compile(r'(?<=[\s;&)])' + _NL.join('esac') + _NL + r'(?=[\s;&|()<>`\\]|$)')
# An array index or `$[...]`, where `<<` shifts. Short: each word start looks for one.
_INDEX_RE = re.compile(r'''(?:\$\[|(?:[A-Za-z_]\w*)?\[(?=[^]]{0,99}\]\+?=))(?:[^]\n"'`#]|\$\{#){0,99}\]''')
# `"${x%'"'}"`: after a pattern operator single quotes quote; `"${x:-it's}"` has none.
_PATTERN_RE = re.compile(r'\{!?(?:\w+|[*@])(?:\[[^]\n]{0,99}\])?[#%/^,]')
_FLAGS_RE = re.compile(r'''\(#[^\s()'"`]*\)''')
_BACKSLASHES_RE = re.compile(r'\\+')
# To the end of a comment; inside backticks, whose lines a shell joins first; in other text where
# one has; and there outside a substitution, where a `$(` or a backtick in it runs all the same.
_COMMENT_RE = [re.compile(p) for p in (r'[^\n]*', r'(?:[^`\\\n]|\\[\s\S]?)*', r'(?:[^\\\n]|\\[\s\S]?)*',
                                       r'(?:[^`$\\\n]|\\[\s\S]?|\$(?!(?:\\\n)*\())*')]
_JOINED_RE = re.compile(_NL)
# A redirection's operator but a here-document's, at the start of a word (with a descriptor) and in
# one; and what runs a command in a target.
_REDIRECT_RE = [re.compile((r'(?:' + fd + r'(?:>~>|>~\||>~&|<~>|<~<~<|<~&|>|<(?!~<))|&~>(?:~>)?)'
                            r'(?!~\()(?:[ \t]|\\\n)*').replace('~', _NL))
                for fd in (r'(?:(?:(?:[0-9]~)+|\{[A-Za-z_]\w*\}~))?', '')]
# What zsh may take for a redirection as well as what bash does (#1479), for _drop 4 and 5: `>!`,
# `>>|`, `&>!`, `>&|`, `>>&` and the like, where bash takes the `!` for the target or refuses the
# line; and an `&` and a `>` split by a line continuation, which zsh reads as two operators.
# ACCEPTED MISS (#1541): zsh takes no descriptor of two digits, or one split by a line continuation,
# so `git -C 12>>| f commit` runs in `12`; this reading takes the digits, as bash's does.
_ZSH_REDIRECT_RE = [re.compile((r'(?:' + fd + r'(?:(?:>~>~&|>~>|>~&|>)(?:~[|!])?|<~>|<~<~<|<~&|<(?!~<))|&>(?:~>)?(?:~[|!])?)'
                                r'(?!~\()(?:[ \t]|\\\n)*').replace('~', _NL))
                    for fd in (r'(?:(?:(?:[0-9]~)+|\{[A-Za-z_]\w*\}~))?', '')]
_PSUB_RE, _RUNS_RE = (re.compile(p.replace('~', _NL)) for p in (r'[<>]~\(', r'[$<>]~\(|`'))
_CLOSE_RE = re.compile(r'\s*\)')
_ARRAY_RE = re.compile(r'[\w+\]](?:\\\n)*=')
# Function headers, then the words that a command goes on after, one way only to read each: `function f`, `function f ()`, `f ()`.
# Not `coproc`, `time --` or a `time` after another or `!`, which bash 3 does not know.
_LEADS = (r'(?:(?:\\\n)*[&|])?(?:\s|\\\n|' + _NL.join('function') + r'~[^\s;&|()<>\\\'"`$]+(?:@\(@\)|(?=~))|(?!function~)[\w.:-]+@\(@\)'
          r'|(?:\{|if|then|elif|else|while|until|do|(?:!|time(?:~-p)?)(?!~time))(?=~))*'     # `~` a blank, and not a line continuation alone
          ).replace('~', _NL + r'\s@').replace('@', r'(?:\s|\\\n)*')
_LEADS_RE = re.compile(_LEADS)
_KEYWORD_RE = re.compile(r'(?:[ \t]|\\\n)*(?=[^\s;&|\\])' + _LEADS + r'(?:case|\[\[|function)(?=[\s\\])')
# What dash has not: `[[`, `function`, `time` and `((`; and quoted text, which may be a program for bash.
_NOT_SH_RE = re.compile(r'(?s:\'[^\']*\'|"(?:\\.|[^"\\])*"|\\.)|\[(?=~\[)|(?<!\$)\((?=~\()|\bf(?=~u~n~c~t~i~o~n)|\bt(?=~i~m~e)|\beval(?=\s)'.replace('~', _NL))
_PATTERN_AT_RE = re.compile(r'(?:\s|\\\n|#[^\n]*\n)*')       # what may be before the first pattern of a `case`, or the next
_NO_PATTERN_RE = re.compile(_PATTERN_AT_RE.pattern + _NL.join('esac') + _NL + r'(?:[\s;&|)<>]|$)')
_GLOBS = '@?*+!'
_FIRST_RE = re.compile(r'[$<=]\(')      # ACCEPTED OVER-BLOCK, as before: `cat <<E $(true; sh)`, where one later in it counts
_GROUP_RE = re.compile(r'(?:\s|\\\n)*\(')
_JOINS_RE = re.compile(r'[|})]|\b(?:fi|done|esac)\b')      # what a command that goes on past its line has
_BLANK_RE = re.compile(r'&?\s*(?:#[^\n]*)?')
_NESTED_RE = re.compile(r'\$[({\\]|`')
_OPERATOR_RE = re.compile(r'[<>]|\\(?:x3[ce]|0?7[46]|u0*3[ce])', re.I)     # or as `$'…'` spells one


class _CaseInside(Exception):
    """A `case WORD in` in a substitution or a subshell, with an `esac` after it. The `)` of its
    pattern would be taken for the end of those, and telling the statement from three arguments
    takes the whole grammar (#1133)."""


# Lines joined to the next, unless there is nothing on them but the line continuations.
_CONTINUED_RE = re.compile(r'(?:[^\\\n](?:\\\\)*|^(?:\\\\)+)\\\n(?:\\\n)*\Z', re.M)


def _text_end(cmd, i, delim, own):
    # Where the here-document text at i ends, and the index past its last line.
    import shell_lex
    end, past = shell_lex._heredoc_terminator(cmd, i, delim)
    while own == 'bare' and end < past:
        text = re.sub(r'(?m)^\t+', '', cmd[i:end]) if delim[1] else cmd[i:end]      # `<<-` drops the tabs
        if not _CONTINUED_RE.search(text):
            break
        i, (end, past) = past, shell_lex._heredoc_terminator(cmd, past, delim)      # joined to the line above: no end
    return end, past


def _comment_texts(cmd, i, texts, kind, depth, data=False, nested=None, by=(), last=None):
    """What _comments finds in the here-documents that start at `i`, and where they end. With
    `last`, where each line is last, one without an end is a shift in an index, not text."""
    found, quoted = [], []
    for n, (delim, own) in enumerate(texts):        # its last line may look like a comment: `<<'#E'`
        if data and cmd.startswith(_GONE, i):       # its text was taken out, and its last line
            i = min(i + len(_GONE) + 1, len(cmd))
            continue
        if last is not None and last.get(delim, -1) < i:
            continue
        at, (end, i) = i, _text_end(cmd, i, delim, own)
        if nested is not None:
            nested.append((at, end, own, by[n]))
        if data:
            quoted += [(at + 1, i - 1)] if own == 'quoted' else []
            continue
        held, of = [], own if own == 'bare' or kind not in ('bare', 'joined') else kind
        found += [(at + a, at + b, (at + left[0], left[1]) if isinstance(left, tuple) else left)     # a target moved out (#1479)
                  for a, b, left in _comments(cmd[at:end], of, held, of != 'quoted', depth + 1)]
        if of == 'quoted':
            quoted += [(at + a, at + b, *how) for a, b, *how in held]
            # Every reader joins a line that ends in a backslash to the next, here the end (#1604). Without it
            # the text is read as any other; _NOTE, since what is left of that line may look like an end, and
            # a blank below one backslash, since a shell this is fed to drops it; of more, some stay in the word.
            if end < i and cmd.endswith('\\\n', at, end):
                cut = at + len(cmd[at:end - 1].rstrip('\\'))
                found.append((cut, end, ' ' * (end - cut == 2) + _NOTE + '\n'))
    return found, quoted, i


def _delim_at(cmd, i):
    # As bash reads it: `<\<nl><E` too. With whether its text is `quoted` or `bare`.
    import shell_lex
    was, shell_lex._cmdword_on[0] = shell_lex._cmdword_on[0], True
    try:
        got = shell_lex._heredoc_delim(cmd, i)
    finally:
        shell_lex._cmdword_on[0] = was
    raw = got and cmd[i:got[1]].replace('\\\n', '')
    return got and ((got[0], 'quoted' if re.search(r'[\'"\\]', raw) else 'bare'), got[1])


# A single-quoted string but its last quote, without and with the `$`; then inside backticks,
# where the next one ends it too.
_SQ_RE = [re.compile(p, re.S) for p in (r"'[^']*", r"'(?:[^'\\]|\\.)*",
                                        r"'(?:[^'\\`]|\\[\\`$]|\\)*", r"'(?:[^'\\`]|\\.)*")]


def _comments(cmd, text_of='', quoted=None, handed=False, depth=0, psubs=None, nested=None, ends=None):
    """The (start, end, what to leave for it) of each comment, and of each _HELD; of each redirection
    too while _drop is 2 or 3. One pass with a
    stack of what is open: `"`, a backtick, `}` for `${` (`}"` in a string), `)` for `$(`, `<(`
    and `>(`, `(` for a plain one. A closing backtick ends a comment. A here-document's text is
    read by itself, as commands, since a shell it is fed to does, three deep. `text_of` is that
    text's delimiter: if `bare`, not `quoted`, a shell has joined the lines first, as it has in
    backticks (`joined`). `quoted` collects the (start, end, `$'` or not, in backticks or not)
    of what is in single quotes. With `psubs`, for _both_readings, so is a quoted delimiter, and
    what _split_inert_heredocs left of the text of a quoted here-document: it is data; and
    `psubs` collects where a `<(`, `>(` or `=(` is live. `nested` collects, for _masked, the
    (start, end, '', None) of what is in backticks and each substitution in a string, and of the text
    of each here-document the (start, end, `quoted` or `bare`, (how many of `ends` are before the end
    of the command that opens it, how deep in `stack` it is, its descriptor or '' for its input)).
    `ends`: where each command ends, if it is at a `|` or, as None, where its `(` or backtick
    closes, or as '' at the `)` of a pattern of a `case`, how deep in `stack` it is, and where it
    starts. With them, `nested` has the (start, end, None, None) of what is in each `(` too.
    In a program `handed` on, a \\` or \\$ is read as live, since the text of `bash <<E` loses the
    backslash; one it keeps is _HELD."""
    found, stack, texts = [], [], []
    texts_at = 0                        # how deep in `stack` the open here-documents' `<<` are
    outer = []                          # (texts, by, texts_at) of ones whose line goes on in a `$(` with its own
    subs = []                           # how deep in `stack` each open `$(` is
    tick = subst = shift = None         # where in `stack` the open backtick, and the outermost `$(` and `((`, are
    opened = []                         # how deep in `stack` what is in each open `(` is, where it starts, if no command does (`x=(`), which of `ends` are of its own commands, if one of _GLOBS is before it, and if it is the second of a `((`
    angle = -2                          # where the last `<` or `>` that no backslash escapes is
    test = None                         # the same of an open `[[`, where its command starts, which of `ends` are in it, and the one that this is in
    cases = []                          # how deep in `stack` a `case` is, and the words ended since
    choice = None                       # with `ends`, where the pattern of a `case` in no `(` may start, from its `in` or `;;` until a `)` ends it
    targets = []                        # where an open redirection and its target start, and how deep in `stack`
    i, word, n = 0, False, len(cmd)
    if '#' not in cmd and _drop[0] < 2 and psubs is None and (quoted is None or '\\' not in cmd and _HELD not in cmd):
        return []
    esac = max((m.end() for m in _ESAC_RE.finditer(cmd)), default=0)
    dollar = oper = -2          # where a `$` is whose backslash a shell drops, and the last `&` or `|` that starts an operator
    joined = text_of in ('bare', 'joined')
    starts, was, by = {0: 0}, 0, []     # where the command at each depth of `stack` starts, and the ones that open `texts`
    leads, led = {0: 0}, {}             # for _blank_for, and for _led
    last = None
    inner = None                # where a substitution in a string, or backticks, start, and how deep in `stack`
    while i < n:
        c, top = cmd[i], stack[-1] if stack else ''
        if inner and len(stack) <= inner[1]:
            nested.append((inner[0], i - 1, '', None))
            inner = None
        if nested is not None and not inner and (stack[-2:-1] == ['"'] or top == '`'):
            inner = (i, len(stack) - 1)
        if len(stack) > was:
            starts[len(stack)] = leads[len(stack)] = i
        elif texts and len(stack) < texts_at:      # what opens after this is on their line too (#1467)
            texts_at = len(stack)
        was = len(stack)
        if targets and (c in ' \t\n;&|()<>' or c == '`') and _target_ends(cmd, i, targets, len(stack), tick):
            found += _redirection(cmd, targets.pop(), i, text_of, top, leads)
            word = False
        if c == '\\':                       # a line continuation neither starts nor ends a word
            end = _BACKSLASHES_RE.match(cmd, i).end()
            k, live = end - i, cmd[end:end + 1] in ('`', '$')
            if tick is not None and cmd[end:end + 1] != '`':       # in pairs: what is left is read again
                k = k // 2 + (k % 2 and not live)
            elif joined:                    # in pairs, and what an even run leaves live runs first
                k = 0 if live and k % 2 == 0 else k // 2 + (k % 2 and not live)
            elif handed:
                k -= live
            word = word or k > 1 or k == 1 and cmd[end:end + 1] != '\n'
            i = end + k % 2
            dollar = end if live and i == end else dollar
            continue
        if cmd.startswith(_HELD, i):        # a shell that joined this text's lines drops it
            end = i + len(_HELD) + 1
            found.append((i, end, '\\' + ('$' if cmd[end - 1] == 'd' else '`')))
            i, word = end, True
            continue
        if top == '#' or c == '#' and not word and top not in ('"', '}', '}"'):
            if top == '#':                  # the rest of one, after a substitution in it
                stack.pop()
            runs = text_of == 'bare' and tick is None and subst is None
            end = _COMMENT_RE[3 if runs else 1 if tick is not None else 2 * joined].match(cmd, i).end()
            found.append((i, end, _NOTE if text_of else ''))
            if runs and cmd[end:end + 1] in ('`', '$'):
                stack.append('#')
            i = end
            if i == n or cmd[i] == '\n' or not runs:
                continue
            c, top = cmd[i], '#'
        after, before = i + 1, i
        angle = i if c in '<>' else angle
        if c in '$<':
            after = _JOINED_RE.match(cmd, after).end()
        while c in '\'(&|;' and cmd[before - 2:before] == '\\\n':
            before -= 2
        if c == '`':
            word = tick is not None
            if word:
                if ends is not None:
                    ends.append((i, None, tick + 1, starts.get(tick + 1, i)))
                del stack[tick:]
                while subs and subs[-1] >= tick:
                    subs.pop()
                tick = None
                while opened and opened[-1][0] > len(stack):
                    opened.pop()
                while test and test[0] > len(stack):
                    test = test[4]
                while cases and cases[-1][0] > len(stack):
                    cases.pop()
                shift = shift if shift is not None and shift < len(stack) else None
                subst = subst if subst is not None and subst < len(stack) else None
            else:
                tick = len(stack)
                stack.append(c)
        elif c == '$' and cmd[after:after + 1] in ('(', '{'):
            i = after
            word = cmd[i] == '{'
            subst = len(stack) if subst is None and not word else subst
            subs += [] if word else [len(stack)]
            opened += [] if word or ends is None else [(len(stack) + 1, i + 1, False, [], False, False)]
            stack.append(')' if not word else '}"' if top in ('"', '}"') and not _PATTERN_RE.match(cmd, i) else '}')
        elif c == '"':
            word = True
            if top == c:
                stack.pop()
            else:
                stack.append(c)
        elif top == '"':
            pass
        elif c == "'" and top != '}"':      # literal in "${x:-it's}"
            word = True
            ansi = _is_ansi_c_dollar(cmd, before) or cmd[before - 1] == '$' and dollar == before - 1
            at, i = i + 1, _SQ_RE[ansi + 2 * (tick is not None)].match(cmd, i).end()
            if quoted is not None:
                quoted.append((at, i, ansi, tick is not None))
            i -= cmd[i:i + 1] == '`' and tick is not None
        elif top[:1] == '}':
            if c == '}':
                stack.pop()
        elif c == ')':
            word = top == c
            if not stack:
                leads[0] = i + 1                # the pattern of a `case`
            if ends is not None and not stack:
                ends.append((i, '', 0, starts[0]))
                starts[0], test, choice = i + 1, None, None     # the pattern `[[ )`
            if top in ('(', ')'):
                if ends is not None:
                    _deep, at, array, own, glob, second = opened.pop()
                    while test and test[0] >= len(stack):
                        test = test[4]
                    pattern = top == '(' and len(stack) == 1 and not array and choice is not None and _PATTERN_AT_RE.fullmatch(cmd, choice, at - 1)
                    choice = choice if len(stack) > 1 or top != '(' else None      # one `(` opens it, if any
                    if subs and subs[-1] == len(stack) - 2:     # `))` in two lines ends `$((`, but not `((`, which then runs commands
                        after = _JOINED_RE.match(cmd, after).end()
                    if pattern or second and cmd[after:after + 1] == c and not (test and own is test[3]):     # or `((a | b))`: no commands
                        array = True
                        for each in own:
                            ends[each] = ends[each][0], '', *ends[each][2:]
                    if pattern:                 # `(a|b) …`
                        ends.append((i, '', 0, starts[0]))
                        starts[0] = i + 1
                    else:
                        own += [len(ends)] if test and own is test[3] and not array else []
                        if not array and (top == '(' or glob) and opened and opened[-1][0] == len(stack) - 1 and not (
                                test and test[3] in (own, opened[-1][3])):     # `(((a | b) + 1))`: that one's too
                            own.append(len(ends))
                            less, more = sorted((opened[-1][3], own), key=len)
                            opened[-1] = *opened[-1][:3], more, *opened[-1][4:]
                            more += less
                        ends += [] if array else [(i, None, len(stack), starts.get(len(stack), i))]
                        nested.append((at, i, None, None))
                stack.pop()
                if subs and subs[-1] == len(stack):
                    subs.pop()
                while cases and cases[-1][0] > len(stack):
                    cases.pop()
                shift = None if shift == len(stack) else shift
                subst = None if subst == len(stack) else subst
        else:
            at_case = cases and cases[-1][0] == len(stack)
            if at_case and word and c in ' \t\n':
                cases[-1][1] += 1
                into = (cases[-1][1] == 2 or not stack) and i < esac and _IN_RE.match(cmd, i)      # one word on in `case  in`, whose `$(…)` _unsubstituted took
                if into and not stack:
                    choice = _pattern_at(cmd, into.end())
                elif into:
                    if _drop[0] >= 2 and psubs is None:       # what comes before it is read without its redirections
                        return found + [(i, n, _released(cmd[i:]))]
                    raise _CaseInside
                if cases[-1][1] == 2:
                    cases.pop()
            redirect = _drop[0] >= 2 and c in '&<>{0123456789' and (_ZSH_REDIRECT_RE if _drop[0] in (4, 5) else _REDIRECT_RE)[word].match(cmd, i)
            if redirect and not (c == '&' and oper == before - 1):     # `&&>f` is `&&` and `>f`
                targets.append((i, redirect.end(), len(stack)))
                i, word = redirect.end(), True      # the 1 in `2>&1>f` is no descriptor
                continue
            pair = _JOINED_RE.match(cmd, i + 1).end() if c in '[]' and not word and ends is not None else n
            if cmd.startswith(c, pair):
                pair = _JOINED_RE.match(cmd, pair + 1).end()
                if c == '[' and not (test and test[0] == len(stack)) and cmd[pair:pair + 1].isspace() and _led(cmd, starts.get(len(stack), 0), i, led):
                    test = len(stack), pair, starts.get(len(stack), 0), [], test
                elif c == ']' and test and test[0] == len(stack) and not cmd[pair:pair + 1].strip(' \t\n;&|()<>' + '`' * (tick is not None)):
                    nested.append((test[1], i, None, None))
                    for each in test[3]:        # no commands, and in that one
                        ends[each] = ends[each][0], '', len(stack) + 1, ends[each][3]
                    starts[len(stack)], test = test[2], test[4]
            if ends is not None and c in ';&|\n' and (c == '\n' or cmd[before - 1:before] not in ('|', '<', '>')) and not (    # not `2>&1`
                    opened and opened[-1][0] == len(stack) and opened[-1][2]):
                twice = cmd.startswith(c, _JOINED_RE.match(cmd, i + 1).end())
                if not stack and c in ';&':
                    choice = _pattern_at(cmd, i + 1) if ends and ends[-1][0] == before - 1 and cmd[before - 1] == ';' else None
                elif not stack and c == '\n' and choice is not None and choice <= i:     # not the one before the `in`
                    choice = i + 1 if _PATTERN_AT_RE.fullmatch(cmd, choice, i + 1) else None
                if not (c == '\n' and ends and ends[-1][1] and _BLANK_RE.fullmatch(cmd, starts.get(len(stack), 0), i)):     # `a |<newline>b`
                    if opened and opened[-1][0] == len(stack):
                        opened[-1][3].append(len(ends))
                    if test and test[0] == len(stack):
                        test[3].append(len(ends))
                        test = test[4] if c == ';' or c == '&' and c != cmd[before - 1:before] and not twice else test
                    ends.append((i, c == '|' and not twice, len(stack), starts.get(len(stack), 0)))
                starts[len(stack)] = i + 1
            if c in ';&|\n':
                leads[len(stack)] = i + 1
            if c in '&|':                   # `&&`, `||` and `|&` are whole: `&&&>f` is `&&` and `&>f`
                oper = -2 if oper == before - 1 else i
            if c == '(':                    # zsh's `x(#i)` holds no comment, `if(# a` does
                if cmd[before - 1:before] == c and shift is None:
                    shift = len(stack)
                if psubs is not None and before:
                    psubs.append(before - 1)
                word = word and cmd[before - 1:before] != '=' and bool(_FLAGS_RE.match(cmd, i))
                if ends is not None:
                    live = angle == before - 1      # `x=(<(bash))`
                    inert = opened and opened[-1][0] == len(stack) and opened[-1][2] and not live
                    in_test = test and not live and (test[0] == len(stack) or opened and opened[-1][0] == len(stack) and opened[-1][3] is test[3])
                    glob = before > 0 and cmd[before - 1] in _GLOBS
                    equals = before - 1
                    while cmd[equals - 2:equals] == '\\\n':
                        equals -= 2
                    # ACCEPTED MISS, as before: `function f+(b)` runs it. `!(b)` runs nothing only in `case x in a|!(b))`.
                    choices = glob and (cmd[before - 1] != '!' or not stack and choice is not None)
                    opened.append((len(stack) + 1, i + 1, bool(inert or choices or _ARRAY_RE.match(cmd, max(equals - 1, 0), before)),
                                   test[3] if in_test else [], glob, bool(opened) and opened[-1][1] == before))
                stack.append(')' if before and cmd[before - 1] in '<>=@?*+!' else c)       # `<(a)#b`, `@(a)#b`: one word
            elif c == '<' and cmd[after:after + 1] == c:
                text = _delim_at(cmd, i) if shift is None and depth < 3 else None
                if text and psubs is not None and text[0][1] == 'quoted':
                    quoted.append((i + 1, text[1] - 1))
                if text:
                    if texts and not _texts_start(texts, subs, tick, texts_at):
                        outer.append((texts, by, texts_at))     # one in a `$(` on their line: its text comes first
                        texts, by = [], []
                    texts_at = texts_at if texts else len(stack)
                    texts.append(text[0])
                    fd = i
                    while fd and cmd[fd - 1] in '0123456789' or cmd[max(fd - 2, 0):fd] == '\\\n' and cmd[fd - 3:fd - 2] != '\\':
                        fd -= 1 if cmd[fd - 1] != '\n' else 2
                    fd = cmd[fd:i].replace('\\\n', '').lstrip('0') if cmd[fd - 1:fd] in ('', ' ', '\t', '\n', ';', '&', '|', '(', ')') else ''
                    by.append((len(ends or ()), len(stack), fd))     # `3<<E` is not its input
                    i, word = text[1], True
                    continue
                i = _JOINED_RE.match(cmd, after + 1).end()      # a here-string's operator whole
                i -= cmd[i:i + 1] != c
            elif c == '\n' and _texts_start(texts, subs, tick, texts_at):     # not in a `$(` on its line (#1467)
                i, word = i + 1, False
                if _drop[0] in (3, 5) and psubs is not None and last is None:
                    last, k = {}, 0
                    for own in cmd.split('\n'):
                        last[own, False] = last[own.lstrip('\t'), True] = k
                        k += len(own) + 1
                while True:     # then the texts of the line's own ones, if their line ends here too
                    cuts, held, i = _comment_texts(
                        cmd, i, texts, 'joined' if tick is not None and text_of != 'bare' else text_of, depth,
                        psubs is not None, None if inner else nested, by, last)
                    starts[len(stack)] = leads[len(stack)] = i
                    choice = None if choice is None else _pattern_at(cmd, i)
                    found += cuts
                    if quoted is not None:
                        quoted += held
                    texts, by = [], []
                    if not outer:
                        break
                    texts, by, at = outer.pop()
                    texts_at = min(at, texts_at)    # the lowest the stack has been since it was put aside
                    if not _texts_start(texts, subs, tick, texts_at):
                        break
                continue
            elif c == 'c' and not word and (stack or ends is not None) and i < esac and _CASE_RE.match(cmd, i):
                if not at_case and (stack or _led(cmd, starts[0], i, led)):
                    cases.append([len(stack), 0])
            elif c in ';&|' and at_case:
                cases.pop()
            elif c in '$[' or not word:
                index = _INDEX_RE.match(cmd, i)
                if index:
                    i, word = index.end(), True
                    continue
            word = c not in ' \t\n;&|<>' and (word or c != '(')
        i += 1
    if targets and targets[-1][2] == len(stack):
        found += _redirection(cmd, targets[-1], n, text_of, '', leads)
    if ends is not None:
        nested += [(group[1], n, None, None) for group in opened]
        ends += [(n, None if at else False, at, starts[at]) for at in range(len(stack), -1, -1) if at in starts]
    return found


def _led(cmd, start, i, led):
    """Whether only words like `then` are before i in the command that starts at `start`. `led`: for each
    such start, how far they went, so that a word after them does not read them again."""
    led[start] = _LEADS_RE.match(cmd, led.get(start, start), i).end()
    return led[start] == i


def _pattern_at(cmd, i):
    """i, or None if the `case` ends there: `case x in esac`."""
    return None if _NO_PATTERN_RE.match(cmd, i) else i


def _target_ends(cmd, i, targets, depth, tick):
    """Whether the operator or blank at `i` ends the target of the last open redirection. One whose
    substitution a backtick closed early is no longer open."""
    while targets and targets[-1][2] > depth:
        targets.pop()
    if not targets or targets[-1][2] < depth or cmd[i] == '`' and tick is None:
        return False
    if cmd[i] == '(':                       # `> >(tee f)`, `>f>(x)` and `>@(f)` have one target
        return i == targets[-1][1]
    return not _PSUB_RE.match(cmd, i)


def _blank_for(cmd, start, end, depth, leads):
    """What to leave for a redirection: a word too where it starts a command and a keyword is next,
    which is none there: `>f case x in`. Not in `git -C >f case commit`, where it would be the operand.
    `leads`: for each depth, up to where nothing but redirections and words like `then` lead the
    command, or None behind another word."""
    at = leads.get(depth)
    first = at is not None and _LEADS_RE.fullmatch(cmd[at:start] + ' ')
    leads[depth] = end if first else None
    return " '' " if first and _KEYWORD_RE.match(cmd, end) else ' '


def _redirection(cmd, target, end, text_of, top, leads):
    """What _comments finds for a redirection: where its target starts, when that runs a command, and _blank_for it.
    In the text of an unquoted here-document a command in the target runs whoever reads the text,
    since the shell expands `$(…)` before handing it on, so it moves out there too (#1479)."""
    start, to, depth = target
    blank = _blank_for(cmd, start, end, depth, leads)
    runs = _RUNS_RE.search(cmd, to, end)
    if end == to:
        return []
    kept = runs and text_of != 'bare'       # only the text of an unquoted here-document moves a command out
    if text_of and (kept or '\n' in cmd[to:end]):     # text may be for `cat` only: `> it's`
        return []
    # A `)` stays off the word before, as the `&` in `(git merge x 2>&1)` has it; two `&` stay apart in `cd /r&2>g&`.
    return [(start, end, (to, blank) if runs else ';' if top == '(' and _CLOSE_RE.match(cmd, end) else blank)]


# In a command read without its comments, random so that no input holds either:
# - the backslash and newline that single quotes hold: strip_continuations would join the lines
#   there too, and a program in the quotes may have a comment that ends with one;
# - the backslash they hold before a `$` (with `d`) or a backtick (`t`), which double quotes drop;
# - what a comment in a here-document leaves, or its line could become the delimiter.
_KEPT, _HELD, _NOTE = os.urandom(8).hex(), os.urandom(8).hex(), '#' + os.urandom(8).hex()
_DASH_EVAL = 'eval' + os.urandom(8).hex()       # the `eval` of a program for dash
# The line _consume_heredoc leaves for a text it takes out: random too, but blanks, which no reader minds.
_GONE = format(int(os.urandom(8).hex(), 16), '064b').replace('0', ' ').replace('1', '\t')


def _hold(text):
    return text.replace('\\\n', _KEPT).replace('\\$', _HELD + 'd').replace('\\`', _HELD + 't')


def _released(text):
    return text.replace(_KEPT, '\\\n').replace(_HELD + 'd', '\\$').replace(_HELD + 't', '\\`')


# Before what _masked hid, in hex and with its kind after it, one word for every reader. The text of
# a here-document: `r` if a shell may run it, `q` if nothing in it is live, or `u`. `x`: the others.
# No hex digit, which with a letter of what comes after it would be read as more hex.
_HID = os.urandom(8).hex()
_HID_RE = re.compile(_HID + '([0-9a-f]*)([rqux])')
_FED_RE = re.compile(r'\\[\\$`]|\$\(|`')
_QUOTE_RE = re.compile(r'''\\[\s\S]?|\$?'|"''')


def _quote_at_end(text):
    """The quote that is open after `text` for split_segments and the other readers that know one
    level of quotes."""
    at, quote = 0, None
    while at >= 0:
        if quote == "'":
            at = text.find("'", at) + 1
            if not at:
                break
            quote = None
        m = _QUOTE_RE.search(text, at)
        if not m:
            break
        at, new = m.end(), m.group()
        if new[0] != '\\':
            quote = new if quote is None else None if new[-1] == quote[-1] else quote
    return quote


def _as_fed(text):
    r"""The text of an unquoted here-document as the shell that reads it gets it: the one that opened
    it drops the backslash of `\$`, `\\` and a backtick's, but not in a substitution it runs (#1532).
    A line continuation stays: every reader joins it.
    ACCEPTED OVER-BLOCK: the text stays where it is, and in a here-document `'` quotes nothing, so
    `echo '\$(git commit)'` in one for a shell counts.
    ACCEPTED MISS: a reader _Flow does not see (a function, `> >(sh)`, `find -exec`), and, as before, one
    in a `case` inside `$(…)` (_CaseInside)."""
    import shell_lex
    out, at, odd = [], 0, False         # an odd run of backslashes that `\\` pairs left ends `out`
    for m in iter(lambda: _FED_RE.search(text, at), None):
        out.append(text[at:m.start()])
        odd = odd and m.start() == at
        at, c = m.end(), m.group()
        if c[0] == '\\':
            out.append(c[1])
            odd = c[1] == '\\' and not odd
            continue
        out.append('\\' * odd)          # `\\$(…)`: a live one still reads as live
        odd = False
        end = shell_lex._backtick_span(text, m.start()) if c == '`' else _body_end(text, at - 1) + 1
        at = end or len(text)               # one that never closes: the rest as written
        out.append(text[m.start():at])
    return ''.join(out) + text[at:]


# What may lead the words of a command: what closes a compound one, what opens one, or neither. zsh closes two at `}}`.
_LEAD_RE = re.compile(re.sub(r'\b(?:fi|done|esac|if|while|until|case|for|select|then|do|else|elif|time|coproc|function)\b', lambda m: _NL.join(m[0]), r'''(?:[\s&]|\\\n)*(?:((?:\}|fi|done|esac)(?=(?:\\\n)*(?:[\s<>()}]|$)))|((?:\{|if|while|until|(?:case|for|select)(?:(?:\\\n)*\s(?:\s|\\\n)*[\w{}!]+(?:(?:\\\n)+[\w{}!]+)*)?)(?=(?:\\\n)*(?:[\s(<>]|$)))|(?:
    (then|do)|else|elif|!|time(?:\s+-p)?|coproc|function\s+[^\s()]+|\[\[\s.*?\s\]\]|\(?[^\s()'"]*\)|[^\s()'"]+\s*\(\s*\))(?=(?:\\\n)*(?:[\s({}<>]|$)))'''), re.X)


class _Flow:
    """Whether the text of a here-document in `cmd` may get to a shell that runs it. `ends`,
    `nested` and `found` are what _comments finds. The commands of one list, all in the same `(` or none, are
    nested further by `{ …; }`, `if`, `case` and loops; how is told from the words that lead each.
    Where one closes more than was opened, it closes all from the start of the list: that only finds more.
    ACCEPTED OVER-BLOCK: a function counts where it is defined, called or not: `{ f() { bash; }; cat; } <<E`."""

    def __init__(self, cmd, nested, ends, found, deep=0):
        self.cmd, self.ends, self.deep = cmd, ends, deep
        self.places = [x[0] for x in ends]
        self.cases = [m.span() for m in _CASE_RE.finditer(cmd)]
        self.nested = sorted([(a, b, False) for a, b, *_own in nested] + [(a, b, True) for a, b, _new in found if cmd[a] == '#'])
        self.runs, self.words, self.prints, self.told = {}, {}, {}, {}      # runs: by descriptor, which commands do
        n = len(ends)
        self.unread = list(range(n + 1))
        self.after, self.below = [n - 1] * n, [n - 1] * n       # the next end as deep or less, and the next one less deep
        self.first, self.holder, self.opens = list(range(n)), [None] * n, [None] * n
        self.groups = []                # the last command of each compound one, and its list
        le, lt = [], []
        for j in range(n - 1, -1, -1):
            while le and ends[le[-1]][2] > ends[j][2]:
                le.pop()
            while lt and ends[lt[-1]][2] >= ends[j][2]:
                lt.pop()
            self.after[j], self.below[j] = le[-1] if le else n - 1, lt[-1] if lt else n - 1
            le.append(j)
            lt.append(j)
        for j in range(n - 1, -1, -1):  # `case x in sh|bash) …` pipes nothing, and runs neither
            end, how, depth, at = ends[j]
            to = ends[self.after[j]]
            if how and to[1:3] == ('', depth) and not self._has_case(to[3], to[0]):     # not `cat | case x in x)`
                ends[j] = end, '', depth, at
        open_lists = []                 # (how deep, the list, its open compound commands)
        for j, (_end, how, depth, _start) in enumerate(ends):
            while open_lists and open_lists[-1][0] > depth:
                open_lists.pop()
            if not open_lists or open_lists[-1][0] < depth:
                open_lists.append((depth, [[], -1], [], {}))    # own: the ends in the list, and the last that closes too much
            _depth, own, stack, left = open_lists[-1]           # left: how many of each kind are open
            own[0].append(j)
            for closes, kind in self._lead(j):
                if closes is None:          # a `do` or `then`: only now does a `done` or `fi` close it
                    if stack and stack[-1][1] in kind:
                        left[stack[-1][1]] -= 1
                        stack[-1] = stack[-1][0], kind[0]
                        left[kind[0]] = left.get(kind[0], 0) + 1
                elif closes and left.get(kind):
                    self._close(j, kind, stack, left)
                    if kind == '}' and stack and stack[-1][1] == 'for':     # `for x in a; { …; }`
                        self._close(j, 'for', stack, left)
                elif closes:
                    self.first[j], own[1] = own[0][0], j
                else:
                    stack.append((len(self.groups), kind))
                    left[kind] = left.get(kind, 0) + 1
                    self.groups.append([None, own, j])
                    self.opens[j] = stack[-1][0] if self.opens[j] is None else self.opens[j]
            self.holder[j] = stack[-1][0] if stack else None
            if how is None:
                open_lists.pop()

    def _close(self, j, kind, stack, left):
        """Closes the last open one of its kind, and what is open in that: zsh's `if (a) b` has no end."""
        was = None
        while was != kind:
            group, was = stack.pop()
            left[was] -= 1
            self.first[j], self.groups[group][0] = self.groups[group][2], j

    def _has_case(self, start, end):
        import bisect
        at = bisect.bisect_left(self.cases, (start,))
        return at < len(self.cases) and self.cases[at][1] <= end

    def _lead(self, j):
        """For each word of a compound command that leads this one: whether it closes one, or None for `do`
        and `then`, and what kind: `}`, `esac`, or `done` and `fi`, which before the `do` or `then` is
        `for`, `while` or `if`. For `do` and `then`, what kind it makes of which."""
        cmd, (end, _how, depth, at) = self.cmd, self.ends[j]
        if _how == '' and not self._has_case(at, end):       # the pattern `done)`
            return
        closed = self.ends[j - 1] if j and self.ends[j - 1][1] is None and self.ends[j - 1][2] == depth + 1 else (-1,)
        while at < end:
            m = _LEAD_RE.match(cmd, at, end)
            if m:
                at = m.end()
                if m[1] or m[2]:
                    yield bool(m[1]), m[1].replace('\\\n', '') if m[1] else {'{': '}', 'i': 'if', 'c': 'esac', 'f': 'for', 's': 'for'}.get(m[2][0], 'while')
                elif m[3]:
                    yield None, ('fi', 'if') if m[3][0] == 't' else ('done', 'for', 'while')
            elif closed[0] >= at and _GROUP_RE.match(cmd, at, end):
                at = closed[0] + 1      # `{ bash; ( true ) }`
            else:
                return

    def _end_of(self, group):
        last, own, _first = self.groups[group]
        return max(own[0][-1] if last is None else last, own[1])

    def _start(self, j):
        """The first of `ends` that is in the command that ends at `ends`[j]: they are all in a row."""
        import bisect
        return bisect.bisect_right(self.places, self.ends[j][3], 0, j)

    def own(self, j):
        """_runs_text of the command that ends at `ends`[j], without what is in its `(` and backticks."""
        import bisect
        end, how, _depth, start = self.ends[j]
        parts, hidden = [], 0
        while how != '':                # no pattern
            hidden = bisect.bisect_left(self.nested, (start,), hidden)
            if hidden == len(self.nested) or self.nested[hidden][0] >= end:
                return _runs_text(''.join(parts) + self.cmd[start:end], False, self.deep)
            at, to, comment = self.nested[hidden]
            if to < end or comment or to == len(self.cmd) and at > self.ends[j][3]:     # not what holds it, nor a `(` left open
                parts.append(self.cmd[start:at])
                start = to
            hidden += 1
        return set()

    def _unread(self, j):
        """The first of `ends` from j on that `runs` has not got yet."""
        to = j
        while self.unread[to] != to:
            to = self.unread[to]
        while self.unread[j] != to:
            self.unread[j], j = to, self.unread[j]
        return to

    def _any(self, first, last, fd=''):
        """Whether one of those commands, or one in them, runs what is on `fd`, or may."""
        import bisect
        first = self._start(first)
        j = self._unread(first)
        while j <= last:
            for on in self.own(j):
                bisect.insort(self.runs.setdefault(on, []), j)
            self.unread[j] = j + 1
            j = self._unread(j)
        return any(bisect.bisect_left(at, first) < bisect.bisect_right(at, last)
                   for at in (self.runs.get(fd, ()), self.runs.get('any', ())))

    def _named(self, j, fd=''):
        """Whether that one is `command -v bash`: ACCEPTED OVER-BLOCK, as before, when it is by itself
        or first after the pipe, since `command` may be a function."""
        import bisect
        at = self.runs.get('names', ())
        return not fd and bisect.bisect_left(at, j) < bisect.bisect_right(at, j)

    def _alone(self, j, fd):
        """The same of one command, without the words of it that a shell reads before it opens the
        here-document: `cat <<E "$(sh)"`."""
        import bisect
        first = self._start(j)
        if not self._any(j, j, fd):
            return False
        if j not in self.words:         # the commands right in it, and if each is in a word
            self.words[j], at = [], j - 1
            while at >= first:
                self.words[j].append((at, self.ends[at][2] > self.ends[j][2] + 1 or self.cmd.startswith('`', self.places[at])
                                      or bool(_FIRST_RE.match(self.cmd, max(self.ends[at][3] - 2, 0)))))
                at = self._start(at) - 1
            self.words[j].reverse()
        words = self.words[j]
        for on in ('any', fd):
            if (j, on) not in self.told:
                ends = self.runs.get(on, [])
                self.told[j, on] = any(at == j or not words[bisect.bisect_left(words, (at,))][1]
                                       for at in ends[bisect.bisect_left(ends, first):bisect.bisect_right(ends, j)])
        return self.told[j, 'any'] or self.told[j, fd]

    def to_shell(self, by):
        """Whether a shell gets the text of the here-document that `by` opens: a command that reads
        it runs it, one in the compound command it is for does, or in what either is piped to."""
        if by not in self.told:
            self.told[by] = self._gets_there(*by)
        return self.told[by]

    def _gets_there(self, j, depth, fd):
        while j < len(self.ends) - 1 and self.ends[j][2] > depth:   # not the end of one in a later `$(…)`
            j = self.below[j]
        first = self.first[j]
        runs = self._any(first, j, fd) if first < j else self._alone(j, fd) or self._named(j, fd)
        if runs or fd:                  # ACCEPTED MISS: a `3<<E` that is read by `<&3`, or printed, and a `{v}<<E`
            return runs
        passed, found = [], False       # each goes on to one other, so what holds for the last does for all
        while j not in self.prints and not found:
            passed.append(j)
            self.prints[j] = False
            if self.ends[j][1]:         # what it is piped to; what that prints goes the same way
                to = self.after[j]
                j = to if self.opens[to] is None else self._end_of(self.opens[to])
                found = self._any(to, j) or self._named(to)
            elif self.holder[j] is not None and self._end_of(self.holder[j]) > j:
                j = self._end_of(self.holder[j])
            else:
                j = self.below[j]       # `echo $(cat <<'E'…) | sh`; ACCEPTED OVER-BLOCK: `x=$(cat <<'E'…) | sh` prints nothing
        found = found or self.prints[j]
        self.prints.update(dict.fromkeys(passed, found))
        return found


@functools.lru_cache(maxsize=64)
def _texts(cmd, _mode, inner=False, ended=False):
    """What _comments collects as `nested` in cmd, and for the here-documents there {where the text
    starts: what opens it} and _Flow.to_shell.
    `ended`: only of those whose text ends, as _drop 3 has it: no search to the end for each other one.
    And none if no command there goes on past its line."""
    nested, ends, found = [], [], []
    if _JOINS_RE.search(cmd) if ended else '<<' in cmd or '"' in cmd:
        was, _drop[0] = _drop[0], 3 if ended else _mode
        try:
            found = _comments(cmd, quoted=[], handed=inner, psubs=[], nested=nested, ends=ends)
        finally:
            _drop[0] = was
    opened = {start: by for start, _end, own, by in nested if own}
    to_shell = _Flow(cmd, nested, ends, found).to_shell if opened else None
    return [x for x in nested if x[2] is not None], opened, to_shell


def _text_to_shell(cmd, at):
    """Whether a shell gets the text of the here-document that starts at `at`, when the line that opens
    it does not tell: `{<newline>bash<newline>} <<'E'` (#1529)."""
    try:
        _nested, opened, to_shell = _texts(cmd, _drop[0], ended=True)
    except _CaseInside:                 # as before: the line alone tells
        return False
    return at in opened and to_shell(opened[at])


@functools.lru_cache(maxsize=64)
def _masked(cmd, inner=False, fed=0):
    """`cmd` with what is nested in it as one word for those readers: backticks or a substitution in
    a string with quotes of their own (`"$(echo "it's")"`, #1498), and the text of here-documents,
    where one of these or a text that leaves a string open (`it's`, #1456) would mislead them.
    `inner`: `cmd` is the text of a substitution, where `\\$(` is taken as live, since backticks
    drop the backslash. `fed`: hide nothing, but put the text of each unquoted here-document that a
    shell may run as that shell gets it (_as_fed), and so for one in it: `fed` counts how deep, and
    past six, as _all_chunks, every escaped substitution is read as live, which only finds more."""
    import bisect
    try:
        nested, _opened, to_shell = _texts(cmd, _drop[0], inner)
    except _CaseInside:
        return cmd
    if not nested:
        return cmd
    hide, misled = [], False
    if fed:
        out, at = [], 0
        spans = _both_readings(cmd) if nested else []       # each is read, and so put, by itself
        starts, reach = [k for k, _ in spans], [0]
        for k, x in spans:
            reach.append(max(reach[-1], k + len(x)))
        for a, b, own, by in nested:
            if own == 'bare' and reach[bisect.bisect_left(starts, a)] < a and _NESTED_RE.search(cmd, a, b) and to_shell(by):
                out += [cmd[at:a], _masked(_as_fed(cmd[a:b]), fed=fed + 1) if fed <= 6 else re.sub(
                    r'\\+(\$\(|`)?', lambda slashes: slashes[1] or slashes[0], cmd[a:b])]
                at = b
        return ''.join(out) + cmd[at:]
    for a, b, own, by in nested:
        if own:
            hide.append((a, b - 1, 'r' if to_shell(by) else 'q' if own == 'quoted' else 'u'))      # its last newline stays
            misled = misled or _quote_at_end(cmd[a:b])
        elif "'" in cmd[a:b] or '"' in cmd[a:b]:
            hide.append((a, b, 'x'))
            misled = True
    if not misled:
        return cmd
    out, at = [], 0
    for a, b, kind in hide:
        if b > a:
            out += [cmd[at:a], _HID, cmd[a:b].encode('utf-8', 'surrogatepass').hex(), kind]
            at = b
    return ''.join(out) + cmd[at:]


def _shown(found):
    """`found`, a text or what a reader returns, with what _masked hid in it."""
    if isinstance(found, str):
        return _HID_RE.sub(lambda m: bytes.fromhex(m.group(1)).decode('utf-8', 'surrogatepass'), found)
    return type(found)(map(_shown, found)) if isinstance(found, (tuple, list)) else found


def _as_before(new, got):
    """`new`, what a reader returns with something hidden, but with the scope of `got` where both
    are a directory that only the shell knows: the readers spell `"$(dirname "$0")"` without its
    inner quotes, or cut it at a `;`. Were they of two commands, `new` would be torn or ambiguous
    by itself, since it has read both."""
    if isinstance(new, tuple) and len(new) > 3 and all(
            any(_NESTED_RE.search(x) or x == AMBIGUOUS_CD and r is got for x in r[1:4:2]) for r in (new, got)) \
            and not any(x[:1] in ('-', '?') for x in new[1:4:2]):
        return (new[0], got[1], new[2], got[3], *new[4:])
    return new


def _held(result):
    return _KEPT in str(result) or _HELD in str(result)


def _uncommented(cmd, handed=False):
    """`cmd` without its comments (and redirections, while _drop is 2 or 3), and with _KEPT and _HELD.
    Backticks that held nothing else are left as
    two in a row, which _shell_payloads takes for a command word that runs nothing. A target that
    runs a command, as in `>$(git commit)`, goes to the end: for a command in a substitution every
    `cd` counts, before it or after (_nested_cds), so its place changes no reading."""
    cmd = _shown(cmd).replace(_KEPT, '\\\n')
    out, at, quoted, moved, runs = [], 0, [], [], []
    try:
        cuts = _comments(cmd, quoted=quoted, handed=handed)
    except _CaseInside:         # read as written, as before: `# it's` still hides the next line there
        cmd = _released(cmd)
        return _unsubstituted(cmd) if _drop[0] == 6 else cmd
    for a, b, ansi, tick in quoted:     # in `$'…'` as the escape for it: _ansi_c_text holds what it decodes
        for m in _BACKSLASHES_RE.finditer(cmd, a, b):
            end = m.end()
            odd, c = (end - m.start()) % 2, cmd[end:end + 1] if end < b else ''
            if c == '\n' and (not tick if odd else not ansi) or c and c in '`$' and not ansi:
                cuts.append((end - 1, end + 1, r'\\\x0a' if ansi else _hold('\\' + c)))
    for a, b, new in sorted(cuts, key=lambda cut: (cut[0], -cut[1])) + [(len(cmd), len(cmd), '')]:
        while runs and runs[-1][0] <= a:        # the end of a target that runs a command
            end, before = runs.pop()
            moved.append('\n: ' + ''.join(out) + cmd[at:end])
            out, at = before, end
        if a < at:
            continue
        out.append(cmd[at:a])
        if isinstance(new, tuple):
            out.append(new[1] * (cmd[b:b + 1] != '`'))     # keeps `cd /r&2>$(x)&` apart as well
            runs.append((b, out))
            out, at = [], new[0]
            continue
        at = b
        if cmd[b:b + 1] == '`' and out[-1].rstrip(' \t\n')[-1:] == '`':
            out[-1] = out[-1].rstrip(' \t\n')
        out.append(new)
    cmd = ''.join(out + moved)
    if _drop[0] == 6:
        cmd = _unsubstituted(cmd)
    return _masked(cmd) if _drop[0] in (3, 5) else cmd


_SUBST_OPEN_RE = re.compile(r'\$\((?!\()|`')
_ASSIGN_NAME_RE = re.compile(r'\w+(?:\[[^]]*\])?\+?=')

def _prefix_word(words, k):
    """Whether words[k] may come before a command word: a keyword, a launcher, an assignment, an
    option, or the word after one (`env -u HOME`)."""
    w = re.sub(r'''['"\\]''', '', words[k])
    n = w.rsplit('/', 1)[-1].casefold()
    return (n in _SHELL_KEYWORDS or n in _ANY_WRAPPERS or n in ('!', '{') or '=' in w or w[:1] in ('', '-')
            or k > 0 and re.sub(r'''['"\\]''', '', words[k - 1])[:1] == '-')


def _subst_word_hides(cmd):
    """Whether _past_comments reads `cmd` again without its unquoted substitutions (#1524).
    Not for every one: another full reading of a long command with many of them took a 60 KB one
    to 2.7 times as long. See _unsubstituted."""
    return ('$(' in cmd or '`' in cmd or "$'" in cmd) and _unsubstituted(cmd, probe=True)


def _unsubstituted(s, probe=False):
    r"""`s` without each unquoted `$(…)` or backtick substitution, as bash has it once that
    expands to nothing: `$( a ) git commit`, `git \`# n\` commit`, `gh $(true) pr merge 1` and
    `git $(true)commit` run the command (#1524). The readers split a body with an operator or a
    blank at its start apart, so the command after it was never in command position, and a word
    with one in it is not the word it leaves. Each word goes to the end as a command of its own (`: $(…)`), so what it runs is
    still read (where, changes no reading: for a command in a substitution every `cd` counts,
    before it or after, _nested_cds), and counted once: `echo $(gh pr merge 1); gh $(true) pr
    merge 2` is two merges. Where a quote or expansion never closes, the rest is kept as written,
    and the words moved after it are text there: the reading as written reads them. The text of a
    here-document is kept as written, as data (`gh issue comment 1 --body-file - <<'EOF'` with
    \`git commit\` in it).
    `probe`: only whether there is one where it may hide a command: in a word after nothing in
    its simple command but words that may come before a command word (_prefix_word), or after a
    git or gh word, or one in a quoted string, where a program handed on may hold it (`bash -c
    '$( a ) git commit'`). The same one pass, so it stays linear.
    ACCEPTED MISS: such a word inside another substitution, or in the text of a here-document a
    shell reads (`bash <<EOF`).
    ACCEPTED OVER-BLOCK: what a substitution prints is not known here, so `git $(echo log)
    commit` reads as a commit too, in no directory a gate resolves, as `$(echo echo) git
    commit` and `$X git commit` already did before this."""
    import shell_lex
    s = strip_continuations(s)      # `git $( a )\<newline>commit`: joined, as the readers join it
    out, runs, pend, words = [], [], [], []
    i, n, dq, sep, start = 0, len(s), False, True, None
    named, lead = False, True       # a git or gh word, and only _prefix_word words, so far
    redir = False                   # a redirection operator before the next word: its target
    op = ''                         # the unquoted, unescaped `<` or `>` just before, if any
    spare = 0                       # operands the last launcher may still take (`timeout 5`)
    aw, asg = None, False           # the word the assignment check last read, and its answer
    dec = []                        # the probe's decoded ANSI-C spans in this word: (start, end, text)
    while i < n:
        c, e = s[i], i + 1
        if sep and start is None and c not in ' \t\n;&|()<>':
            start = i                   # a word starts
        if c == '\\':
            e = i + 2
        elif c == "'" and not dq:
            e = s.find("'", i + 1) + 1 or None
            if probe and e and _SUBST_OPEN_RE.search(s, i, e):
                return True
        elif c == '$' and not dq and s.startswith("'", i + 1):
            e = shell_lex._ansi_c_span(s, i)
            if probe and e:
                dec.append((i, e, shell_lex._bash_ansi_c(s[i + 2:e - 1])))
                if _SUBST_OPEN_RE.search(dec[-1][2]):
                    return True     # a program handed on, as bash decodes it: `\x24(` spells `$(`
        elif c == '$' and s.startswith('(', i + 1):
            e = _body_end(s, i + 1) + 1 or None
        elif c == '$' and s.startswith('{', i + 1):
            e = shell_lex._param_span(s, i, dq)
        elif c == '`':
            e = shell_lex._backtick_span(s, i)
        elif c == '"':
            dq = not dq
        elif dq:
            pass
        elif c == '#' and start == i:   # a comment, to the end of its line
            e, start = (s.find('\n', i) + 1 or n + 1) - 1, None
        elif s.startswith('<<<', i):
            e, redir = i + 3, True      # a here-string: its word is no command word either
        elif s.startswith('<<', i):
            hd = shell_lex._heredoc_delim(s, i)
            e = hd[1] if hd else i + 2
            pend += [hd[0]] if hd else []
        elif c == '\n' and pend:
            for hd in pend:         # the text of each here-document opened on this line, as written
                e = shell_lex._heredoc_terminator(s, e, hd)[1]
            pend = []
        if e is None:
            if probe:           # a quote or expansion that never closes: read again if one may follow
                return bool(_SUBST_OPEN_RE.search(s, i))
            break
        word = c == '`' or s.startswith('$(', i) and not s.startswith('$((', i)   # not arithmetic
        live = word and not dq          # expanding to nothing, it leaves the rest of its word
        if live and start is not None:
            if aw != start:             # once a word, so many substitutions in one stay linear
                aw, asg = start, bool(_ASSIGN_NAME_RE.match(s, start, i))
            live = not asg              # an assignment's value: emptied, GIT_COMMON_DIR=$(…) reads as an override
        if probe and (word and dq or live and (named or lead)):
            return True
        if live and not probe:
            runs.append('\n: ' + s[i:e])
        elif not probe:
            out.append(s[i:e])
        sep = not dq and (c == '\n' or (e == i + 1 and c in ' \t;&|()<>'))
        if sep and start is not None:
            p, parts = start, []    # its ANSI-C spans decoded, as bash runs `$'git'` (#1524)
            for a, b, d in dec:
                parts += [s[p:a], d]
                p = b
            words.append(''.join(parts) + s[p:i])
            dec = []
            start = None
            if probe:
                w = re.sub(r'''['"\\]''', '', words[-1])
                named = named or w.rsplit('/', 1)[-1].casefold() in ('git', 'gh')
                fd = c in '<>' and re.fullmatch(r'\d+|\{[A-Za-z_]\w*\}', w)   # `2>f`, `{fd}>f`
                ok = redir or fd or _prefix_word(words, len(words) - 1)
                if not ok and spare:    # the one operand a launcher takes: `timeout 5`, `flock /tmp/l`
                    ok, spare = True, spare - 1
                lead = lead and ok
                spare = 1 if w.rsplit('/', 1)[-1].casefold() in _ANY_WRAPPERS else spare
            redir = False
        if not dq and e == i + 1 and c in '<>':
            redir = True
        if not dq and (c == '\n' or e == i + 1 and c in ';&|()' and not (
                c in '&|' and op or c == '&' and s[i + 1:i + 2] == '>')):
            words, named, lead, redir, spare = [], False, True, False, 0    # a new simple command
        op = c if not dq and e == i + 1 and c in '<>' else ''
        i = e
    if probe:
        return False
    return ''.join(out) + s[i:] + ''.join(runs)


# Set while _past_comments reads a command again: _all_chunks then drops the comments of each
# program it finds, as `bash -c "# it's\ngit commit"` hands one over with its own. 2: its
# redirections as well. 3: what _masked hides too. 6: as 2, and without each unquoted substitution
# outside an assignment's value (_unsubstituted, #1524). 7: as 2, and with what a shell or `env -S`
# hands on as the next one gets it, without the backslash dropped on the way (#1532).
_drop = [0]
# #1547: which reading of a here-document that zsh ends at a span around its opener _all_chunks
# takes of the command a _past_comments reader reads (the second item), where a command keeps its
# directory: 'z' zsh's and bash 3.2's, '5' bash 5's. Of any other program, and outside such a
# reader (None): zsh's, with what only bash 5 runs as programs of their own.
_b5 = [None, None]


def _b5_mode(text):
    """The reading _all_chunks takes of text's here-documents at its top level (see _b5)."""
    # Without a `<<` the readings agree, so one walk serves them all (#1408, #1508); with one that
    # strip_continuations joins, None's reading holds both.
    return _b5[0] if _b5[0] and text == _b5[1] and '<<' in text else None
# The last walk that _memo_list did not cache, since it told whether it was cut short:
# (text, _drop, the _b5 reading of its here-documents), chunks.
_walked = [None, None]


def _ref_found(r):
    """Whether a git_ref_op reading names an operation, a directory change or an operand."""
    return r[0] or r[2] or any(r[6:])


def _past_comments(pick, found=lambda r: r[0] if isinstance(r, tuple) else r, torn=None):
    """Decorator: read a command with a redirection again without it: the readers cut
    `env 2>&1 git commit` at its `&`, and take the `2>f` in `git 2>f commit` for the subcommand (#1362).
    And read a command with a comment again without it. The readers take a quote in
    one for the start of a string, so `# it's` hid the next line's command and a respelled
    `g""it commit # it's`, a backslash that ends it for a line continuation (#1428, #1252), and
    a `)` for the end of a `$(`. Where zsh's `>!`, `&>|` and the like may be, without redirections as
    zsh may take for one too (_drop 4, and 5 with what _masked hides; #1479): `>!`, `&>|` and the like. `pick` gets the result as written and a function for the other
    one. It only adds: what the first reading finds stays, since a `#` can be misread too.
    Last, where a quote in the text of a here-document or in a string in a substitution in a
    string would mislead the readers, read it again with those hidden (_masked, #1456, #1498).
    The target is the ordinary comment, not evasion (see THREAT MODEL below); a shape misread here
    is left as the first reading has it.
    ACCEPTED MISS, as before this: with a `case … in … esac` inside `$(…)`, backticks or `(…)`, or
    arguments there that look like one, it is read as written only (_CaseInside, #1133), so
    `# it's` still hides the next command, and a redirection after the `case` the one it is in.
    ACCEPTED OVER-BLOCK, as without the quote: `git commit` on a line of an unquoted
    here-document for `cat` counts below `# it's` as well.
    A first reading that raises, as `cd /r # it's` does when the string runs on into the
    `cd` target (#1461), is replaced by the one without comments only when that one reads, finds
    the command (`found`) and holds nothing _hold took out; otherwise the error stands.
    And last, read it without each unquoted substitution, a whole word or part of one, which may
    expand to nothing (_unsubstituted, #1524). Where that reading finds something, `torn`, when given, takes
    both instead of `pick`: what only it finds names no directory, since the word may as well
    expand to `-C /x` or `env GIT_DIR=/x`."""
    def wrap(fn):
        @functools.wraps(fn)
        def reader(cmd, *rest, **kw):
            def bash5():        # #1547: a here-document zsh ends early, every reading as bash 5 has it
                _b5[0] = '5'
                return readings(cmd, *rest, **kw)
            was = _b5[:]
            _b5[0] = 'z'
            try:
                got = readings(cmd, *rest, **kw)
                if '<<' in cmd and any(_heredoc_readings(strip_continuations(x))[1] for x in {cmd, _uncommented(cmd)}):
                    got = pick(got, bash5)
                return got
            finally:
                _b5[:] = was

        def top(text, *rest, **kw):     # fn, with text the program _all_chunks reads one way at a time
            was, _b5[1] = _b5[1], text
            try:
                return fn(text, *rest, **kw)
            finally:
                _b5[1] = was

        def readings(cmd, *rest, **kw):
            def read(drop):
                was, _drop[0] = _drop[0], drop
                try:
                    text = _uncommented(cmd)
                    new = top(_masked(text, fed=1) if drop == 7 else text, *rest, **kw)
                    return _as_before(_shown(new), got) if drop in (3, 5) else new
                finally:
                    _drop[0] = was

            def hides():        # something, in any program that the last reading found, or may once decoded
                if _dollar_quoted(cmd):
                    return True
                was, _drop[0], read_was = _drop[0], last, _b5[1]
                try:
                    text = _uncommented(cmd) if last else cmd
                    _b5[1] = text           # the reading top() made of it, from the cache or not
                    chunks = _walked[1] if _walked[0] == (text, last, _b5_mode(text)) else _all_chunks(text)
                    _drop[0] = 3
                    return any(_HID in _masked(x) for x in chunks)
                finally:
                    _drop[0], _b5[1] = was, read_was
            commented = '#' in cmd or _dollar_quoted(cmd)       # `$'\x23'` is a `#` too
            again, last = commented or '<<' in cmd and '\\\n' in cmd, 0       # _comment_texts cuts there too
            try:
                got = top(cmd, *rest, **kw)
            except ValueError as err:
                if not commented:
                    raise
                try:
                    got = read(1)
                except ValueError:
                    raise err from None
                if _held(got) or not found(got):
                    raise err from None
                again, last = False, 1  # `got` is already the reading without comments
            # Not in one: a `>$(git commit)` that is dropped is seen only once `# it's` alone is gone.
            redirects, masks = _OPERATOR_RE.search(cmd), '<<' in cmd or '"' in cmd and _NESTED_RE.search(cmd)
            # zsh's operators too wherever there is one: quotes can spell `>!` in a program handed on
            handed = ('\\$' in cmd or '\\`' in cmd) and (       # `e"n"v` and `$'\x65nv'` are env too
                '<<' in cmd or _dollar_quoted(cmd) or 'env' in re.sub(r'''['"\\\n]''', '', cmd).casefold())
            for drop, has in ((1, again), (2, redirects), (4, redirects), (3, masks), (5, redirects and masks), (7, handed)):
                if has and (drop not in (3, 5) or hides()):
                    got, last = pick(got, functools.partial(read, drop)), drop
            if not _subst_word_hides(cmd):
                return got
            if torn:
                new = read(6)
                return torn(got, new) if found(new) else pick(got, lambda: new)
            return pick(got, functools.partial(read, 6))    # as lazily as `pick` asks for it
            return got
        return reader
    return wrap


def _agreed(got, other):
    """The reading that found something; where both did and differ, the unresolvable scope every
    gate blocks on: `git commit # it's` before `git -C /b commit`, `gh pr merge 1""2 # it's 3`.
    So too a name with a backslash _hold took out. Not a directory that only one of them has, or
    trusts: as an untrusted `cd`, the gates let it be the session's repository only."""
    new = other()
    if _held(new):
        if not new[3:]:         # for the hooks that run after the command
            return got if got[0] else tuple(_released(x) if isinstance(x, str) else x for x in new)
    else:
        if not got[0] or not new[0] or got == new:
            return got if got[0] else new
        if isinstance(got[2], bool):    # an `--amend` in a comment is no other repository
            got, new = [(*x[:2], got[2] or new[2], *x[3:]) for x in (got, new)]
        places = {x for r in (got, new) for x in r[1::2] if x}
        if got == new or new[3:] and got[2] == new[2] and len(places) == 1:
            return new if got == new else (True, '', new[2], *places)
    return new[:3] + (_TORN_SCOPE,) if new[3:] else new


def _torn_scope(got, new):
    """_past_comments' `torn` for git_commit and gh_pr: what only the reading without substitution
    words finds has the scope no gate resolves."""
    if got[0]:
        return _agreed(got, lambda: new)
    return (new[0], '', new[2], _TORN_SCOPE) if new[3:] else new


def _ref_op_torn(got, new):
    """_torn_scope for git_ref_op."""
    if got[0] or not new[0]:
        return _agreed_ref_op(got, lambda: new)
    return _ref_torn(got, new, len(got) > 3)


def _agreed_ref_op(got, other):
    """_agreed for git_ref_op. Two readings that name different repositories or operands are
    _ref_torn: refused for a merge, and for an alias once the gate knows the word is no builtin."""
    new = other()
    if _held(new):
        return _ref_torn(got, new, len(got) > 3)
    if got == new or not _ref_found(new):
        return got
    if not _ref_found(got):
        return new
    if got[1::2][:2] != new[1::2][:2] or (
            (got[0], got[2]) != (new[0], new[2]) and (got[0] and new[0] or got[2] and new[2])):
        return _ref_torn(got, new, len(got) > 3)
    both = (got[0] or new[0], got[1], got[2] or new[2])
    return both if len(got) == 3 else (*both, got[3], max(got[4], new[4]), got[5] or new[5],
                                       sorted(set(got[6]) | set(new[6])))


_V3 = '3.2'


def _decodings(cmd):
    """The _all_chunks `_decode` readings cmd needs besides the exact one (#1400): bash 4.2+
    and bash 3.2. Both always: decoding one word can spell an escape the two versions read
    differently into a program handed to another shell (`$'…\x5cu0067…'`).
    These pick the version of the top-level shell; _all_chunks reads each program it hands on
    with such an escape both ways, since its shell may be the other version."""
    return [True, _V3] if _dollar_quoted(cmd) else []


def _ansi_c_continuation(cmd):
    """cmd with each backslash-newline inside a `$'…'` word spelled `\x5c\x01`, or None when
    there is none. Bash keeps that pair, while every reader here (strip_continuations) joins
    it first; reading cmd this way too, a scope the pair is in differs, and is torn."""
    if '\\\n' not in cmd:
        return None
    import shell_lex
    out, last = [], 0
    for m in re.finditer(r"\$'", cmd):
        e = m.start() >= last and shell_lex._ansi_c_span(cmd, m.start())
        if e:
            body = cmd[m.start() + 2:e - 1]
            new = re.sub(r'(?<!\\)((?:\\\\)*)\\\n', r'\1\\x5c\\x01', body)
            if new != body:
                out.append(cmd[last:m.start() + 2] + new)
                last = e - 1
    return ''.join(out) + cmd[last:] if out else None


def _ansi_c_unreadable(cmd):
    """Whether a `$'…'` word decodes to a backslash-newline, which _ansi_c_decoded leaves as
    written (re-quoted, the readers would join it away): no reading of it can be trusted."""
    import shell_lex
    for m in re.finditer(r"\$'", cmd):
        e = shell_lex._ansi_c_span(cmd, m.start())
        for v3 in (False, True):
            try:
                e and _ansi_c_text(cmd[m.start() + 2:e - 1], v3)
            except UnicodeError:
                return True
    return False


def _decoded_chunks(cmd, chunks, truncated=None):
    """(chunks, chunks_3_2): cmd read as bash decodes its `$'…'` words (#1400), and as bash 3.2
    does when that differs (else None); (None, None) when both are the exact reading.
    `truncated`, when a list, gets a marker if any of these readings, the exact one included,
    stopped at the depth bound with more left to read: a command may be below it (#1508)."""
    if truncated is not None and _all_chunks.walk(cmd)[1]:
        truncated.append(True)
    d = [_all_chunks(cmd, 0, truncated, x) for x in _decodings(cmd)] + [None, None]
    kept = d[0] is not None and _ansi_c_continuation(cmd)
    if kept:
        d[1] = _all_chunks(kept, 0, truncated, _V3)
    if d[1] == d[0]:
        d[1] = None
    if d[0] is not None and '\\' in cmd and _ansi_c_unreadable(kept or cmd):   # a kept pair is read above
        return d[0], ['']               # a reading that finds nothing: what d finds is torn
    return (None, None) if d[0] in (None, chunks) and d[1] in (None, chunks) else (d[0], d[1])


def _versions(f, g):
    """Two bash versions' readings of one command (#1400): the same, that one; different
    (a command or scope only one of them sees), the unresolvable scope every gate blocks on."""
    if f == g:
        return f
    x = f or g
    return (True, '', x[2], _TORN_SCOPE)



@functools.lru_cache(maxsize=64)
def strip_continuations(cmd):
    r"""Remove backslash-newline line continuations, as bash does when lexing.

    bash deletes backslash-newline BEFORE any parsing, so every downstream reader
    — command substitution, interpreter payloads, segment splitting — must see the
    joined text or it reads a different command than the shell runs. Verified
    against real bash: `git \<newline>commit -m x` commits, and `echo $\<newline>(git
    commit)` commits (the continuation splits the `$(` token itself, which is why
    stripping inside the segment splitter alone was not enough).

    We strip UNCONDITIONALLY — no quote or heredoc tracking — except that a
    doubled backslash is an escaped backslash followed by a REAL newline command
    separator, so its newline is kept (verified). This deliberately over-strips
    the two contexts where bash keeps backslash-newline literal — single-quoted
    spans and quoted heredoc bodies (`<<'EOF'`) — but that text is DATA bash never
    executes, so mis-joining it makes the detector OVER-fire on inert text
    (a fail-CLOSED false positive). It can also join the line that ENDS such a body to
    the one before, which hides what comes after: _comment_texts cuts that backslash (#1604). An earlier
    quote-state machine that tried to honor those exemptions instead mis-tracked
    the quoting reset inside `$(...)` and let real nested-substitution evasions
    through (fail-OPEN) — strictly worse for a gate. So: bias to stripping, and
    stay fail-closed. Consuming two chars after any non-newline backslash also
    makes odd/even backslash runs (`\\\<newline>` = literal `\` then a real
    continuation) fall out correctly.
    """
    out = []
    i = 0
    n = len(cmd)
    while i < n:
        c = cmd[i]
        if c == '\\' and i + 1 < n:
            if cmd[i + 1] == '\n':
                i += 2          # line continuation — bash removes both chars
                continue
            out.append(c)
            out.append(cmd[i + 1])
            i += 2              # consume the escaped char so \\ cannot continue
            continue
        out.append(c)
        i += 1
    return ''.join(out)


def _memo_list(fn):
    """Cache a pure text -> list (or None) reader: the passes over one command re-read
    the same few strings many times, which on a long command used up the hook's 10 s
    timeout (#1408). Each caller gets its own copy. A call with more arguments than the
    text is not cached."""
    cached = functools.lru_cache(maxsize=64)(lambda text, _mode: fn(text))

    @functools.wraps(fn)
    def reader(*args, **kw):
        if len(args) != 1 or kw:
            return fn(*args, **kw)
        got = cached(args[0], _drop[0])
        return None if got is None else list(got)
    return reader


def _memo_walk(fn):
    """_memo_list for _all_chunks that keeps, as well, whether the walk stopped at its depth
    bound with more left to read. A gate learns that from the walk its detector already made,
    not from a second one: a slow hook is a killed one (#1508). reader.walk(text) gives both."""
    @functools.lru_cache(maxsize=64)
    def walk(text, _mode):
        flag = []
        return tuple(fn(text, 0, flag)), bool(flag)

    @functools.wraps(fn)
    def reader(*args, **kw):
        if len(args) != 1 or kw:
            return fn(*args, **kw)
        return list(walk(args[0], (_drop[0], _b5_mode(args[0])))[0])
    reader.walk = lambda text: walk(text, (_drop[0], _b5_mode(text)))
    return reader


def _trimmed(text):
    r"""`text` without the blanks around it. A blank after a backslash is part of the word (`x\ `),
    and the shell keeps a backslash that ends the text: spelled `\\` here. Either way a lone one
    would end the segment, and no reader could split its words (#1598)."""
    end = len(text.rstrip(' \t\n'))
    if (end - len(text[:end].rstrip('\\'))) % 2:
        return text[:end].lstrip(' \t\n') + (text[end:end + 1] or '\\')
    return text[:end].lstrip(' \t\n')


@_memo_list
def split_segments(cmd):
    """Split a command line into (operator_before, segment) pairs. Splits on
    top-level &&, ||, ;, |, &, and newline, honoring quotes/escapes so an
    operator inside quotes is not a separator. operator_before is the shell
    operator that precedes each segment ('' for the first) — callers use it to
    tell whether a `cd` actually gated the following command (only '&&' does).
    A lone '&' is the background operator; both '&&' and '&' terminate the
    current top-level command so `true & git commit` does not hide the commit.
    Line continuations are stripped first (see strip_continuations), so
    `git \\<newline>commit` is seen as the `git commit` it runs as."""
    cmd = strip_continuations(cmd)
    out = []
    buf = []
    op = ''
    quote = None
    ansi_c = False
    i = 0
    n = len(cmd)

    def flush(next_op):
        out.append((op, _trimmed(''.join(buf))))
        return next_op

    while i < n:
        c = cmd[i]
        if quote is not None:
            buf.append(c)
            # Backslash escapes apply inside "..." and inside ANSI-C $'...',
            # where \' is a LITERAL quote. Without the ansi_c case the scanner
            # ends the string one quote early and then re-opens on the closing
            # quote, so everything after it — including a live command on the
            # next line — is swallowed as quoted text (fail-OPEN, verified).
            if c == '\\' and (quote == '"' or ansi_c) and i + 1 < n:
                buf.append(cmd[i + 1])
                i += 2
                continue
            if c == quote:
                quote = None
                ansi_c = False
            i += 1
            continue
        if c in ('"', "'"):
            quote = c
            ansi_c = c == "'" and _is_ansi_c_dollar(cmd, i)
            buf.append(c)
            i += 1
            continue
        if c == '\\' and i + 1 < n:
            buf.append(c)
            buf.append(cmd[i + 1])
            i += 2
            continue
        if c in (';', '\n'):
            op = flush(';')
            buf = []
            i += 1
            continue
        if c == '|':
            double = i + 1 < n and cmd[i + 1] == '|'
            op = flush('||' if double else '|')
            buf = []
            i += 2 if double else 1
            continue
        if c == '&':
            double = i + 1 < n and cmd[i + 1] == '&'
            op = flush('&&' if double else '&')
            buf = []
            i += 2 if double else 1
            continue
        buf.append(c)
        i += 1
    out.append((op, _trimmed(''.join(buf))))
    return out


@_memo_list
def _tokenize(seg):
    """Tokenize a segment honoring quotes, with surrounding quotes stripped from
    each token. Falls back to a quote-stripping whitespace split when the
    segment cannot be lexed (e.g. unbalanced quotes) — fail-closed toward still
    finding the command word.

    Excludes CR from shlex's whitespace set (coderabbit #511). shlex's default
    whitespace is ' \\t\\r\\n', so `shlex.split` silently treats an UNQUOTED raw
    CR the same as a space: `git -C /repo<CR> commit` tokenizes to `-C /repo`
    with the CR simply dropped as a separator, instead of `-C` `/repo<CR>` --
    hiding it from every caller that validates the RETURNED token (e.g.
    `_reject_crlf` on a `git -C` operand at the top of this file) even though
    bash's own IFS does not include CR, so bash keeps `/repo<CR>` as ONE word
    and scopes git to a directory the gate never saw. An unquoted LF never
    reaches this function -- `split_segments` above already treats a bare `\\n`
    as a segment terminator -- so only `\\r` needs excluding here; a QUOTED
    CR/LF (`"/repo<CR>sub"`) was already preserved correctly by shlex, since
    whitespace only splits OUTSIDE quotes."""
    try:
        lex = shlex.shlex(seg, posix=True)
        lex.whitespace = ' \t\n'
        lex.whitespace_split = True
        lex.commenters = ''
        return list(lex)
    except ValueError:
        return [t.strip('\047\042') for t in seg.split()]


# The launcher-only reading (#1257): launcher names fold, target names stay exact, so a
# username spelled GIT stays sudo's value in `SUDO -u GIT git commit`.
_LAUNCHERS = 'launchers'
_FOLD_NEXT = 'next'   # a folded reading whose #641 successor folds too: `flock EVAL BASH -c` (#1306)


def _is_exe(tok, name, fold=False):
    """True if tok is the executable `name` or an absolute/relative path to it; with
    `fold` True, in any case, as APFS resolves it (#1284)."""
    if fold is True:
        tok = tok.rsplit('/', 1)[-1].casefold()
    return tok == name or tok.endswith('/' + name)


@functools.lru_cache(maxsize=32768)
def _case_readings(seg, name):
    # (False,), (False, True) or (False, _LAUNCHERS, True): the folded readings of a
    # segment are tried only after the exact one finds nothing, and only when a word's
    # letters spell `name` or a launcher (`SUDO`, #1257) in another case; a launcher
    # adds the launcher-only reading first. Letters only: the tokenizer joins
    # G"I"T into GIT (#1284). Casefolded too: APFS runs \u017fUDO (long s) as sudo. Per
    # word, so text elsewhere in the segment cannot cancel a match. A launcher must be
    # the word's whole basename (/usr/bin/SUDO), so prose like ENVIRONMENT adds no pass.
    if seg.isascii() and not re.search(r'[A-Z]', seg):
        return (False,)       # nothing re-cased: the common case, kept cheap
    found = set()
    for word in re.split(r'[\s;&|()<>]+', seg):
        if word.isascii() and word.lower() == word:
            continue          # no upper-case letter: cannot spell anything re-cased
        exact = re.sub(r'[^A-Za-z]', '', word)
        if any(name in low for low in
               {exact.lower(), re.sub(r'[^a-z]', '', word.casefold())} - {exact}):
            found.add(name)
        base = word.rsplit('/', 1)[-1]
        bexact = re.sub(r'[^A-Za-z]', '', base)
        found.update(({bexact.lower(), re.sub(r'[^a-z]', '', base.casefold())}
                      - {bexact}) & _LAUNCHER_LETTERS)
    if found - {name}:
        return (False, _LAUNCHERS, True)
    return (False, True) if found else (False,)


def _next_is_target(toks, i, targets, fold):
    # #641: the token after toks[i] names a target too. Folded only on the git/gh reading
    # (#1284); the #1247 interpreter reading keeps main's exact successor, so it adds no
    # payload main does not (`timeout 5 BASH EVAL -c` keeps BASH as main does); _FOLD_NEXT is
    # the added reading that folds it as well, for `flock EVAL BASH -c` (#1306).
    if i + 1 >= len(toks):
        return False
    word = toks[i + 1].rsplit('/', 1)[-1]
    git_fold = fold is True and set(targets) <= {'git', 'gh'}
    if git_fold or fold == _FOLD_NEXT:
        word = word.casefold()
    return _is_target_word(word, targets)


def _is_target_word(word, targets):
    """True iff basename `word` names one of the protected `targets`.

    Also matches the ANSI-C spelling of a protected BUILTIN: `$'pushd'` / `$'cd'`
    survive tokenization as `$pushd` / `$cd`, and bash still runs the builtin. Without
    stripping, the guard did not recognise them as the target, so
    `command -p $'pushd' /other` consumed the command word as the wrapper option's
    argument and reported no cd -- fail-OPEN.

    `$'pushd'` and a VARIABLE named `pushd` are byte-identical after tokenization, so
    this necessarily also matches `pushd=echo; $pushd /other`, where nothing moves.
    That direction is chosen deliberately: matching over-blocks (a visible, rewordable
    stall), while not matching lets a real ANSI-C-spelled builtin through unrecorded.
    Fail-CLOSED, consistent with the `$'cd'` handling `_cd_target_loose` has always
    had. A variable whose NAME is not a target (`$cmd`) still does not match, and
    _ANSIC_BUILTINS deliberately excludes `git`/`gh` (see its comment).

    Extracted from _command_argv -- which spelled this twice, once inline and once
    expanded inside the declared-name guard -- purely to reduce its branch count
    (CodeScene "Complex Method", #510); behavior unchanged."""
    stripped = word.lstrip('$')
    return word in targets or (stripped in targets
                               and stripped in _ANSIC_BUILTINS)


def _is_case_label(t, is_target, toks, i, case_state):
    """True iff `t` is a `case` branch PATTERN LABEL -- `x)` in
    `case x in x) git commit;;`.

    It heads its own segment for EVERY branch (';;' splits), not just the first, so
    matching the label shape covers them all without tracking case-statement state. An
    unquoted command word can never end in ')', so this cannot swallow a real command.
    A label may legally CONTAIN a paren once quoted or escaped (`a\\(b)`), so only a
    LEADING '(' is excluded -- that form is a group, handled by the grouping arm.

    Extracted from _command_argv as a named predicate purely to reduce its branch
    count (CodeScene "Complex Conditional", #510); behavior unchanged."""
    return (t.endswith(')') and not t.startswith('(') and not is_target
            and len(toks) > i + 1 and case_state != 'subject')


def _skips_declared_name(toks, i, base, targets):
    """True iff `toks[i]` is a DECLARED NAME to skip past rather than the command word
    -- `function f { git commit; }`, `coproc NAME { git commit; }`, or the loop
    variable of `for NAME in ...` / `select NAME in ...`.

    The name follows the keyword and would otherwise be read as the command word,
    hiding the body (verified: `function f { gh pr merge 1; }; f` runs the merge but
    counted 0). The POSIX form `f() { … }` is already covered: `f()` matches the
    label-shape rule. Skipping the body's commands is fail-CLOSED -- a
    declared-but-never-called function only over-fires.

    `coproc` takes a NAME only in the form `coproc NAME <compound>`; in
    `coproc bash -c '…'` the very next token IS the command, so an unconditional skip
    hid it (fail-OPEN regression). Require the name-then-compound shape, whose
    compound may open with '{' / '(' OR with a KEYWORD (`coproc JOB if git commit;
    then :; fi`) -- both shapes are accepted.

    `for`/`select` bind their loop variable in the SAME position, and a variable
    named after a wrapper (`for timeout in git commit; do echo "$timeout"; done`)
    was walked as if it OPENED that wrapper, landing on the loop's word LIST and
    reporting a commit that never runs -- the words are just strings the loop
    assigns to `$timeout` one at a time (a FALSE POSITIVE, i.e. fail-CLOSED: the
    gate stalls a command that performs no commit. Still worth fixing, but it is
    the safe direction, not the fail-OPEN this walk mostly guards against;
    verified; Codex finding, PR #650). Guarded by the identifier shape so the C-style `for (( i=0; ...))` form,
    whose next token is `((` and not a name, is left to the normal walk instead of
    being skipped on a guess.

    Never skips the target executable itself, so a program legitimately named e.g.
    `f` cannot hide one. Split out of _command_argv purely to reduce its complexity
    (#510); behavior unchanged (the conjuncts are all pure, so hoisting the bounds and
    target guards ahead of the shape test only short-circuits earlier).

    The `coproc` shape test is further split into `_is_coproc_declared_name`,
    purely to keep this function's own complexity under CodeScene's threshold
    after the `for`/`select` branch was added (PR #650); behavior unchanged."""
    if i >= len(toks) or _is_target_word(toks[i].rsplit('/', 1)[-1], targets):
        return False
    if base == 'function':
        return True
    if base in ('for', 'select'):
        return bool(re.match(r'^[A-Za-z_]\w*$', toks[i]))
    return base == 'coproc' and _is_coproc_declared_name(toks, i)


def _is_coproc_declared_name(toks, i):
    """True iff `toks[i]` is a `coproc NAME <compound>` declared name -- see
    `_skips_declared_name`'s docstring for the shape this guards against.

    Extracted purely to reduce `_skips_declared_name`'s cyclomatic complexity
    (CodeScene "Complex Method", PR #650); behavior unchanged."""
    return bool(i + 1 < len(toks)
                and re.match(r'^[A-Za-z_]\w*$', toks[i])
                and (toks[i + 1][:1] in ('{', '(')
                     or toks[i + 1].rsplit('/', 1)[-1] in _SHELL_KEYWORDS))


def _next_case_state(case_state, base, t):
    """The case-statement state after consuming token `t`.

    The case SUBJECT and first pattern label share a segment with the branch body:
    `case <subject> in <label>) git commit;;`. Later branches head their own segment
    (';;' splits) and are caught by the label-shape rule; only the first needs state.

    The two phases must be distinguished by the `in` keyword, not by "first token
    ending in ')'": a subject can itself end in ')' (`case "$(printf x)" in x) …`),
    which ended subject-tracking early and left `in` as the detected command word --
    fail-OPEN (verified).

    Split out of _command_argv purely to reduce its complexity (#510); behavior
    unchanged."""
    if case_state == 'subject':
        return 'label' if base == 'in' else 'subject'
    return None if t.endswith(')') else case_state


_REDIR_RE = re.compile(r'^(\d*[<>]{1,2}|&>{1,2})')
_QUOTED_RE = re.compile(r"'[^']*'|\"(?:[^\"\\]|\\.)*\"|\\.")   # quoted spans, escapes (#1272)
_REDIR_BARE_RE = re.compile(r'^(\d*[<>]{1,2}|&>{1,2})$')


def _redirection_span(t, toks, i):
    """How many tokens a redirection at `toks[i]` occupies: 2 when `t` is a BARE
    operator ('>', '2>') that consumes the target FILENAME after it, else 1 (a fused
    token like '>file' / '2>&1' is self-contained).

    Split out of _command_argv purely to reduce its complexity (#510); behavior
    unchanged."""
    return 2 if _REDIR_BARE_RE.match(t) and i + 1 < len(toks) else 1


def _strip_leading_groups(toks, raw_toks):
    """Strip leading subshell '(' / brace-group '{' punctuation from the segment's
    FIRST token, so grouped commands like `(git commit)` or `{ git commit; }` expose
    their command word. Returns the new (toks, raw_toks).

    Split out of _command_argv purely to reduce its complexity (#510); behavior
    unchanged."""
    while toks:
        head = toks[0].lstrip('({')
        if head == toks[0]:
            break
        if head:
            return [head] + toks[1:], raw_toks   # content edit -- position preserved
        toks = toks[1:]
        if raw_toks is not None:
            raw_toks = raw_toks[1:]
    return toks, raw_toks


def _strip_group_punct(toks, raw_toks, i):
    """Strip grouping punctuation from `toks[i]`, returning the new (toks, raw_toks).

    Grouping reached AFTER a keyword was skipped: `if (git commit); then` /
    `if { git commit; }; then`. The pre-loop strip only sees the segment's FIRST
    token, so a group opened behind a keyword kept the command word hidden --
    fail-OPEN (verified). The caller re-examines the same position.

    Split out of _command_argv purely to reduce its complexity (#510); behavior
    unchanged -- including that a content-only edit preserves the position (so
    raw_toks stays aligned untouched), while a whole-token deletion must drop the
    matching raw entry too."""
    stripped = toks[i].lstrip('({')
    if stripped:
        return toks[:i] + [stripped] + toks[i + 1:], raw_toks   # position preserved
    toks = toks[:i] + toks[i + 1:]
    if raw_toks is not None:
        raw_toks = raw_toks[:i] + raw_toks[i + 1:]
    return toks, raw_toks


def _command_argv(seg, target, with_raw=False, wrapper_operands=False, fold=False, arity=True, sets=None):
    """_command_argv_walk, reading a target-shaped value of a known value-taking launcher
    option (`sudo -u git`, `env -u git`, #1272) as that value -- but only when every word
    from the launcher to the command word is an option or value _DETACHED_VALUE_OPTS and
    _NO_VALUE_OPTS know, or a redirection, and none of them is a no-command mode
    (_RUNS_NOTHING_OPTS). Anything else, or a walk that does not then land on a target, keeps
    the reading from before #1272: `env -u git commit` stays a commit (fail-closed), and no
    command reads differently from before unless that strict condition holds. `arity`
    False keeps only the older reading. `sets` collects the NAME=VALUE words of a chain read by
    _listed_command."""
    if sets is not None:
        return _command_argv_read(seg, target, with_raw, wrapper_operands, fold, arity, sets)
    out = _command_argv_cached(_drop[0], seg, target, with_raw, wrapper_operands, fold, arity)
    if with_raw:        # each caller gets its own lists
        return list(out[0]), None if out[1] is None else list(out[1])
    return list(out)


def _command_argv_read(seg, target, with_raw, wrapper_operands, fold, arity, sets=None):
    out, took, strict_bad = _command_argv_walk(seg, target, with_raw, wrapper_operands, fold, arity, sets)
    if took:
        argv = out[0] if with_raw else out
        cw = argv[0].rsplit('/', 1)[-1] if argv else ''
        targets = (target,) if isinstance(target, str) else tuple(target)
        if strict_bad or not _is_target_word(cw.casefold() if fold in (True, _FOLD_NEXT) else cw, targets):
            out = _command_argv_walk(seg, target, with_raw, wrapper_operands, fold, False)[0]
    return out


# The body of an unclosed `$(` is the rest of the command, so each level of the walk reads the
# same segments again (#1594). Keyed by the reading too, as _memo_list is.
_command_argv_cached = functools.lru_cache(maxsize=32768)(lambda _mode, *args: _command_argv_read(*args))


def _command_argv_walk(seg, target, with_raw, wrapper_operands, fold, arity, sets=None):
    """Return the argv beginning at the command word, after stripping a leading
    run of launcher tokens: env-assignments, wrapper words (basename-matched),
    wrapper dash-options, and a SINGLE option-argument after a dash-option — but
    NEVER the `target` executable token (fail-closed: a no-arg option like
    `sudo -n` must not swallow the real command). `target` is the executable
    basename we must not skip (e.g. 'git' or 'gh'), or a TUPLE of them when a
    caller recognises several command words -- `_cd_target_loose` protects
    cd/pushd/popd, since protecting only 'cd' let `command -p pushd /other`
    consume `pushd` as the option's argument and report no directory change."""
    targets = (target,) if isinstance(target, str) else tuple(target)
    # NOTE: no `command -v NAME` shortcut here, deliberately. Such a query only
    # PRINTS a resolution, so recognising it would avoid one false block --
    # `command -v pushd; git commit`, which now reports an unknowable cd and stalls.
    # But `command` is not reliably the builtin: a shell function
    # (`command() { shift; "$@"; }`) or an executable (`./command`) can override it,
    # and both really do run their arguments. Any shortcut that returns "nothing
    # executed" therefore HIDES a real commit or merge from the gate -- trading a
    # visible, rewordable stall for a silent bypass, which is backwards here. The
    # over-block is the accepted cost; see the gate_classify_target boundary.
    toks = _tokenize(seg)
    n0 = len(toks)
    # Original per-token spellings, carried alongside and mutated IN LOCKSTEP with
    # `toks`. An INDEX into `toks` cannot be handed to a caller: the branches below
    # DELETE tokens, so a position in the returned argv no longer names the same
    # token in the untouched stream -- and the deletions happen mid-stream, so no
    # single offset can correct for them. Carrying the spellings keeps `raw_argv[j]`
    # the spelling of `argv[j]` by construction. None when the raw stream cannot be
    # aligned at all (see _raw_tokens); callers then fail CLOSED.
    # Only when the caller asked: _raw_tokens re-lexes the segment, so computing
    # it unconditionally made every ordinary _command_argv call ~2x slower.
    #
    # It is deliberately NOT consulted for an assignment VALUE. An earlier draft
    # did exactly that -- raw tokens carry quote provenance, so `X=$((1` (a real
    # tear) could be told from `X="("` (a paren that is data) by BALANCING
    # delimiters on the raw spelling. That scanner was reverted: it has to be
    # context-SENSITIVE where bash is, and two review rounds produced five
    # verified bypasses in it, more than the single bug it fixed. The span is
    # not rejoined at all now; a torn value merely SIGNALS that the walk may be
    # lost, and the any-position scans that follow need no span. See
    # _torn_assignment, plus its two consumers: _shell_payloads for the nested
    # route and _torn_direct_hits for the direct one.
    raw_toks = _raw_tokens(seg) if with_raw else None
    toks, raw_toks = _strip_leading_groups(toks, raw_toks)
    i = 0
    saw_wrap = False
    saw_env = False
    saw_operand_wrap = False
    opts_done = False
    prev_dash = False
    case_state = None
    cur_wrap = last_opt = ''              # #1272: the launcher and option a value belongs to
    took = False                          # a target-shaped word was read as an option value
    strict_bad = False                    # ...and a word the tables cannot vouch for was walked
    run_bad = False                       # such a word since the first launcher
    held = False                          # a redirection sits between an option and its value
    raw_tried = with_raw
    asg_seen = False                      # a NAME=VALUE the launcher took
    murky = False                         # see _murky_opt
    listed = wrapper_operands             # the first launcher is still to be read by table
    while i < len(toks):
        t = toks[i]
        took_prev, ok_step, wrap_step, sw_prev = took, False, False, saw_wrap
        held_prev, held = held, False
        # #1272: `--` after a known flag (`env -i --`) ends options rather than being its value
        dd = (arity and t == '--' and saw_wrap and prev_dash and not opts_done
              and _option_known(cur_wrap, last_opt) and not _takes_detached_value(cur_wrap, last_opt))
        base = t.rsplit('/', 1)[-1]
        wbase = _wrapper_base(t, True) if fold else base   # wbase: `SUDO` is sudo (#1257)
        is_target = _is_target_word(base.casefold() if fold in (True, _FOLD_NEXT) else base, targets)   # fold: APFS (#1247)
        # Covers the APPEND (`A+=1`) and INDEXED (`A[0]=1`, `A[0]+=1`) forms as well
        # as plain `A=1`. Bash runs `A+=1 git commit` and `A[0]+=1 git commit` exactly
        # like `A=1 git commit`; with the old `^\w+=` the assignment stayed in argv,
        # argv[0] was not the target executable, and the whole command went undetected
        # — a fail-OPEN in every gate sharing this detector (pre-commit, pre-pr,
        # pre-merge). Found via #505.
        if _ASSIGN_TOK_RE.match(t):
            # ONE token, and that is the whole of it. A VALUE can tear across
            # tokens -- shlex splits at whitespace with no idea a substitution is
            # open, so `X=$((1 + 2)) bash -c "rm -rf /etc"` arrives as `X=$((1` /
            # `+` / `2))` / `bash` / ... and advancing by one leaves `+` in the
            # command slot, where the walk breaks. This branch does NOT try to
            # rejoin that span: an earlier draft consumed it by BALANCING
            # delimiters on the raw token, and that scanner was reverted after
            # producing five verified bypasses of its own (see the raw_toks note
            # above). The tear is handled downstream instead -- `_torn_assignment`
            # notices the walk may be lost, and two scans that need no span at
            # all pick it up: `_shell_payloads` for a payload an interpreter runs,
            # `_torn_direct_hits` for a `git`/`gh` the walk lost outright (#593).
            # #1272: env and sudo take NAME=VALUE before their command, and no option may follow
            # one (`env X=1 -i` runs `-i`). Where a value is due it is that value
            # (`sudo -p A=B`, #1376), vouched as one, not as an assignment.
            due = prev_dash and _takes_detached_value(cur_wrap, last_opt)
            asg_seen = arity and sw_prev and _launcher_assignment(cur_wrap, t, opts_done) and not due
            ok_step = asg_seen or (arity and sw_prev and due)
            i += 1
            prev_dash = False
        elif t == '!':
            # pipeline negation — the command still runs
            i += 1
            prev_dash = False
        elif _is_case_label(t, is_target, toks, i, case_state):
            # Consuming the label ENDS the subject run: without this the
            # subject-skipping branch below keeps eating the branch BODY. The
            # detection paths pass a target and are saved by its `not is_target`
            # guard, but the target='' path (interpreter/eval discovery) is not
            # — it returned [] for `case x in x) bash -c …`, hiding the payload.
            case_state = None
            i += 1
            prev_dash = False
        elif base in _SHELL_KEYWORDS and not is_target:
            # Compound-command keyword introducing a real command in the SAME
            # segment: `if git commit`, `then gh pr merge 1`, `do git commit`.
            # Segment splitting cuts on ';' and newline, so the keyword lands at
            # the head of the segment and would otherwise BE read as the command
            # word — a fail-OPEN miss for every gate (verified: all of
            # `if true; then gh pr merge 1; fi`, `if gh pr merge 1; then :; fi`
            # and `for x in 1; do gh pr merge "$x"; done` really do run the
            # merge). Never skipped when the token IS the target executable, so
            # a program legitimately named e.g. `do` cannot hide one.
            if base == 'case':
                case_state = 'subject'
            i += 1
            prev_dash = False
            if _skips_declared_name(toks, i, base, targets):
                i += 1
        elif case_state and not is_target:
            case_state = _next_case_state(case_state, base, t)
            i += 1
            prev_dash = False
        elif re.match(r'^[A-Za-z_]\w*\(\)\{?$', t) and len(toks) > i + 1:
            # POSIX function definition whose name, parens and brace fused into
            # one token: `f(){ git commit; }` (no space) tokenizes as `f(){`, so
            # the label-shape rule (which needs a trailing ')') missed it and the
            # token was read as the executable, hiding the body (fail-OPEN).
            i += 1
            prev_dash = False
        elif t[:1] in ('(', '{'):
            # Strip it and re-examine the SAME position — see _strip_group_punct.
            toks, raw_toks = _strip_group_punct(toks, raw_toks, i)
            prev_dash = False
        elif _REDIR_RE.match(t):
            # redirection prefix (>, >>, 2>, &>, N<, >file, 2>/dev/null, ...)
            # #1272: a quote can make a word LOOK like one (`env -u git '>x' git commit` runs
            # `>x`), and the tokens have lost their quoting: vouch only for a bare operator.
            # The spellings are read once, and only while still aligned (deletions only).
            if arity and saw_wrap and not raw_tried:
                raw_tried = True
                r = _raw_tokens(seg)
                if r is not None and len(r) == len(toks) == n0:
                    raw_toks = r
            # Only plain file redirections the walk spans whole: not `<<<` (its word is data).
            m = arity and saw_wrap and raw_toks is not None and _WA_REDIR_RE.match(raw_toks[i])
            span = _redirection_span(t, toks, i)
            # ...and one operator in all it spans: not `>out<`, nor `> out<` (its file word too).
            # A quoted file with a space (`>"a b"`) fails the alignment and keeps main's reading.
            ok_step = (bool(m) and m.group(2) in ('>', '>>', '<', '&>', '&>>')
                       and m.group(0) == _REDIR_RE.match(t).group(0) == _WA_REDIR_RE.match(t).group(0)
                       and not any(re.search(r'[<>&|]', _QUOTED_RE.sub('', w)) for w in
                                   [raw_toks[i][m.end():]] + raw_toks[i + 1:i + span]))
            i += span
            # #1272: `env -u >x git git commit` -- the shell removes the redirection, so the
            # option still takes the next word. Only on the arity reading, and any value read
            # across it counts as `took`: the strict check then decides, else main's reading.
            held = prev_dash = ok_step and prev_dash and _takes_detached_value(cur_wrap, last_opt)
        elif (saw_wrap and prev_dash and not dd
                and (not is_target or (arity and _takes_detached_value(cur_wrap, last_opt)))
                and (t == '--' or not t.startswith('-'))
                # #1376: a launcher after a flag the tables know takes no value (`env -i env`),
                # and an operand wrapper there too (`sudo -n flock x`, #1562) -- for every caller,
                # so write anchors peel it as well (#1567)...
                and not (arity and ((wbase in _DETACHED_VALUE_OPTS or wbase in _OPERAND_WRAPPERS
                                     and (wrapper_operands or not murky))   # main's on the gates
                                    and _option_known(cur_wrap, last_opt)
                                    and not _takes_detached_value(cur_wrap, last_opt)
                                    # ...and an operand wrapper after an env/sudo/doas flag the
                                    # tables do not know (`sudo -b flock x`, #1567): none of theirs
                                    # takes a duration or lockfile word. Only while every option
                                    # read so far is plain (no _murky_opt word, `sudo -l` or
                                    # `env -S`, even as another's value); else main's reading.
                                    # A dash word that is really a value only moves the command
                                    # word, which still runs (`sudo -p -x -b`). Parity with the bare
                                    # form, #641's accepted fail-closed over-block included
                                    # (`timeout 5 echo git commit` reads as a commit, as bare).
                                    or wbase in _OPERAND_WRAPPERS and cur_wrap in _DETACHED_VALUE_OPTS
                                    and not murky and not _may_take_value(cur_wrap, last_opt)))):
            # BEFORE the wrapper branch: this token is the ARGUMENT of the
            # preceding wrapper option, whatever it is named. Letting the
            # wrapper branch claim it first cleared `saw_env`, so
            # `env -u command A-B=1 git commit` read `A-B=1` as argv[0] and the
            # git commit behind it never reached the gate (verified: it runs).
            # `not is_target` still protects the executable we must never
            # swallow, so a real `git`/`gh` cannot be eaten as an option value.
            #
            # ...and an OPTION is not an option's argument, with `--` the one
            # exception. Without the exclusion, STACKED options collapsed:
            # `env -i -u FOO bash -c '<s>'` read `-u` as the value of `-i`, so
            # both readings stopped on the readable word `FOO`, the any-position
            # fallback stayed gated off, and the payload was missed -- a
            # fail-OPEN this branch INTRODUCED, since the pre-change walk
            # detected that command (verified against main).
            # `--` is exempt because it is a legitimate operand: `env -u -- -i
            # bash -c '<s>'` really does run the child (verified), and reading
            # its `--` as the option TERMINATOR instead left `-i` looking like
            # the command word and missed the payload -- the same fail-OPEN, one
            # spelling over. Reading 1 still loses `bash` to `-i` there; the
            # PROTECTED second reading is what recovers it, which is exactly the
            # union this ambiguity is handled by everywhere else in this walk.
            #
            # A wrapper-NAMED token here stays the option's argument, and
            # `ionice -c3 timeout 5 git commit` is therefore a MISS. Excluding
            # wrapper names from this branch was tried in review (PR #650) and
            # reverted: it rests on "a scoped wrapper takes options only, so
            # nothing after its dash-option can be a detached VALUE", which is
            # false -- `ionice -c 3` takes exactly that. The exclusion turned
            # `ionice -c timeout echo git commit`, where `timeout` IS `-c`'s
            # value and only `echo` runs, into a reported commit: a wrong ANSWER
            # traded for a miss. Separating the two needs ionice's option arity,
            # which is the ladder #587/#593 exist to stop climbing, so the miss
            # stays and is pinned in tests/test-gitcmd-detect.sh.
            ok_step = _takes_detached_value(cur_wrap, last_opt)   # a value the tables vouch for
            if is_target or held_prev:
                took = True
                strict_bad = strict_bad or run_bad
            i += 1
            prev_dash = False
        elif (arity and saw_wrap and cur_wrap in _DETACHED_VALUE_OPTS
                and _launcher_assignment(cur_wrap, t, opts_done)
                and not (prev_dash and _takes_detached_value(cur_wrap, last_opt))):
            # #1272: `env A-B=/tmp/env env …` -- an assignment to the launcher, whatever its value
            # names; the older reading takes it for a launcher, so this reading is vetted (took).
            took, strict_bad = True, strict_bad or run_bad
            ok_step = asg_seen = True
            i += 1
            prev_dash = False
        elif listed and _is_launcher(wbase):
            listed, put = False, []
            words = toks[:i] + _spellings(seg, toks[i:])
            ran = None if _time_option(words, i) else _listed_command(toks, i, put, words)
            if ran is not None and _lands_on_target(toks[ran], targets, fold, sets is not None):
                if sets is not None:
                    sets += put
                i = ran
                break
            continue                      # read this word again, by the rules below
        elif (wbase in _WRAPPERS
                or (wrapper_operands
                    and (wbase in _OPERAND_WRAPPERS or wbase in _SCOPED_WRAPPERS))):
            saw_wrap = True
            # Only env(1) itself takes `name=value` OPERANDS. Tracked separately
            # from saw_wrap so the loose assignment rule below cannot fire after
            # an unrelated wrapper: bash does NOT run `command A-B=1 bash -c
            # '<s>'` (it tries to execute `A-B=1` and exits 127, verified), so
            # treating that operand as an assignment and walking on to the child
            # payload over-warns on a command that never runs one.
            # Set unconditionally, not only on the way UP: the rule belongs to
            # the wrapper currently being parsed, so consuming a NEW wrapper as
            # env's utility must also END env's operand run. Leaving it latched
            # let `env command A-B=1 bash -c '<s>'` read `A-B=1` as an
            # assignment and walk on to the payload, although `command` exits
            # 127 there and the child never runs (verified).
            saw_env = wbase == 'env'
            # a launcher the tables know runs this one; `builtin env` does not (#1272)
            # ...by a word that is a launcher path, not an option or assignment ending in one
            # (`'-S… /tmp/env'`, `A-B=/tmp/env`)
            cur_wrap, wrap_step = wbase, (cur_wrap in _DETACHED_VALUE_OPTS
                                          and wbase in _DETACHED_VALUE_OPTS
                                          and (t[:1] != '-' or opts_done))   # after `--`, a path
            asg_seen = False
            # Latched, not reset per wrapper: the operand run belongs to the
            # OUTERMOST operand-taking wrapper still open, and `timeout 5 nice
            # -n 5 git commit` stacks a plain wrapper inside one. Clearing it on
            # the inner `nice` would put `5` back in command position, which is
            # the miss this whole change removes.
            saw_operand_wrap = saw_operand_wrap or wbase in _OPERAND_WRAPPERS
            # Belongs to the CURRENT (innermost) wrapper, like saw_env -- reset
            # on every new wrapper token, not latched. A `_SCOPED_WRAPPERS`
            # member opens no operand run, but it can take a detached option
            # value (`ionice -c 3`) -- keep option-argument handling
            # conservative. A nested wrapper restarts its own option parsing,
            # so a new wrapper OPENED INSIDE a scoped one (`ionice -c3 sudo
            # timeout 5 git commit`) must end the outer wrapper's option run.
            opts_done = murky = False   # a new wrapper restarts option parsing
            i += 1
            prev_dash = False
        elif saw_wrap and not opts_done and t.startswith('-'):
            i += 1
            # `--` ENDS the wrapper's option processing, so everything after it
            # is an OPERAND. Two ways that mattered, and clearing only the first
            # left the second: the option-ARGUMENT branch above swallowed the
            # real utility (`env -- printf A-B=1 bash -c '<s>'` read `printf` as
            # `--`'s value, so argv[0] became `bash` and a payload came out of a
            # command that only PRINTS), and this branch kept reading later
            # dash-prefixed operands as options (`env -- -i bash -c '<s>'`, where
            # env tries to EXECUTE `-i` and exits 127, so nothing runs). Both are
            # false positives in three fail-CLOSED gates. Operand parsing itself
            # continues, so a `name=value` after `--` is still an assignment.
            # ...and a dash-shaped word where a value is due (`env -u -u echo`) is that value
            # to the launcher; the tables cannot say which, so main's reading.
            # sudo reads `-h WORD` as --host WORD, and a bare `-h` as help (#1376)
            host = cur_wrap == 'sudo' and t == '-h' and i < len(toks) and toks[i][:1] != '-'
            murky = murky or _murky_opt(cur_wrap, t, host)
            strict_bad = (strict_bad or (_runs_nothing(cur_wrap, t) and not host)
                          or (prev_dash and _takes_detached_value(cur_wrap, last_opt)))
            strict_bad = strict_bad or (asg_seen and cur_wrap == 'env')   # sudo reads on; env runs it
            ok_step = t == '--' or _option_known(cur_wrap, t)   # `--` ends options: the command follows
            if dd:
                took, strict_bad = True, strict_bad or run_bad   # read differently from main: vet it
            if t == '--':
                opts_done, prev_dash = True, False
            else:
                prev_dash, last_opt = True, t
        elif saw_env and not is_target and _ENV_ASSIGN_TOK_RE.match(t):
            # An environment assignment by env(1) rules rather than bash ones.
            # `_ASSIGN_TOK_RE` above requires a valid shell identifier, which is
            # right for a bash assignment PREFIX but too strict for a wrapper
            # operand: env(1) adds any `name=value` operand to the environment
            # and treats the FIRST operand without an `=` as the utility, with
            # no identifier rule on `name`. Bash itself exports functions under
            # names that are not identifiers -- `BASH_FUNC_mktemp%%=() { ... }`
            # -- so `env "BASH_FUNC_mktemp%%=() { echo /etc; }" bash -c '<s>'`
            # left that operand looking like the command word, argv[0] was not
            # an interpreter, and the `-c` payload was never extracted: the same
            # fail-OPEN class as the ambiguous-arity one, reached by a different
            # route. Ground truth: that command really does make `mktemp -d`
            # return /etc inside the child. Found while grinding PR #555.
            # Scoped to `saw_wrap` and guarded by `not is_target`, so a bash
            # assignment prefix keeps the stricter identifier rule and a target
            # executable can never be consumed as an assignment.
            #
            # Consumed the SAME way as a bash assignment prefix -- one token, no
            # span. An env(1) operand can carry a whitespace-bearing expansion
            # too, and `env A-B=$((1 + 2)) bash -c '<s>'` really does run the
            # child (verified), so advancing one token leaves `+` in the command
            # slot and the walk breaks there. As above, that tear is not rejoined
            # here: `_torn_assignment` matches this looser spelling as well, so
            # the fallbacks recover without one -- _shell_payloads the payload,
            # _torn_direct_hits a directly-torn `git`/`gh` (#593).
            ok_step = asg_seen = arity and _launcher_assignment(cur_wrap, t, opts_done)   # see the first branch
            i += 1
            prev_dash = False
        elif (wrapper_operands and saw_operand_wrap and is_target
                and _next_is_target(toks, i, targets, fold)):
            # #641, second round. A wrapper OPERAND can itself be target-SHAPED,
            # and the `not is_target` guard below then stops the walk on it:
            # `flock /tmp/git git commit -m x` returned argv
            # ['/tmp/git', 'git', 'commit', …], so argv[1] read as the subcommand
            # was `git`, not `commit`, and the commit ran unseen. `flock git git
            # commit` and `xargs -E git git commit` are the same shape (the `-E`
            # EOF-marker operand is protected from the option-argument branch by
            # its own `not is_target` guard, so it lands here too).
            #
            # NOT a regression -- main misses all of these as well, since it does
            # not know these wrappers at all -- but it is the fix's own blind
            # spot, and an operand an attacker names is a poor place to have one.
            #
            # The rule is local and needs no arity: while an operand wrapper is
            # open, a target-shaped token IMMEDIATELY FOLLOWED by another
            # target-shaped token is the operand, not the executable. It is the
            # lesson `_torn_direct_hits` records one route over -- the first
            # match is not necessarily the real one -- in the cheapest form that
            # covers this route, because a run of target-shaped tokens is exactly
            # what "operand that looks like the executable" produces.
            #
            # It cannot swallow a real command word: the token is skipped ONLY
            # when another target-shaped token follows it, and that successor is
            # then what the walk lands on. `timeout 5 git commit -m git` is
            # untouched (its second `git` does not follow the first), and outside
            # an operand wrapper nothing changes at all.
            i += 1
            prev_dash = False
        elif wrapper_operands and saw_operand_wrap and not is_target:
            # #641. Inside timeout/flock (the only `_OPERAND_WRAPPERS` members)
            # a bare word is the WRAPPER'S OPERAND -- a duration, a lockfile --
            # not the command word, so it must not end the walk. Skipping
            # forward to the target instead of counting how many operands to
            # drop is what keeps this free of an arity table: `timeout -s TERM
            # 5 git commit` resolves without the walk knowing that `-s` takes a
            # value. (`ionice` takes no bare operand at all -- see
            # `_SCOPED_WRAPPERS` -- and `xargs` is not modelled as a wrapper;
            # neither reaches `saw_operand_wrap`, so neither reaches this arm.)
            #
            # `not is_target` is the fail-CLOSED guard: the executable we are
            # hunting can never be consumed as an operand, so this branch can
            # only ever move the walk TOWARD a detection, never past one.
            #
            # When the segment holds no target at all the walk runs to the end
            # and returns [], which is the same verdict as today (the old walk
            # stopped on the operand, and argv[0] was not `git`/`gh` either) --
            # so this cannot turn a current detection into a miss.
            #
            # Accepted cost, fail-CLOSED direction: `timeout 5 echo git commit`
            # now reads as a commit. Priced at zero on a 31,381-command corpus
            # (see the PR body); the shape is rare enough not to appear at all.
            i += 1
            prev_dash = False
        else:
            break
        if took_prev and not (ok_step or wrap_step):
            strict_bad = True
        if sw_prev and not (ok_step or wrap_step):
            run_bad = True                # it may be the command (`env -i echo env -u git git`)
    if with_raw:
        return (toks[i:], (raw_toks[i:] if raw_toks is not None else None)), took, strict_bad
    return toks[i:], took, strict_bad


def _reject_crlf(target, what):
    """Fail CLOSED on a CR/LF-bearing directory target.

    Every gate emits `target_dir` through a positional, newline-delimited
    protocol, so a value carrying a CR or LF SHIFTS the fields after it and lands
    a different flag on the wrong line. Both derivations of that value -- a `cd`
    argument and `git -C` -- route through here, and the gates each wrap their
    parse in `except Exception` → fail-CLOSED block, so raising blocks in ALL of
    them. Validating in one caller is the special-case that leaves the siblings
    exposed. No legitimate directory target contains a newline.
    """
    if re.search(r'[\r\n]', target):
        raise ValueError('CR/LF in %s' % what)
    return target


def _may_be_substitution(operand):
    """True iff `operand` carries a character that could OPEN a live substitution.

    Extracted from _mask_literal_substitution as a named predicate purely to reduce
    that function's branch count (CodeScene "Complex Conditional", #510); behavior
    unchanged (this is the De Morgan complement of its former early-return test)."""
    return bool(operand) and ('$' in operand or '`' in operand)


def _glob_expands(active):
    """True iff `active` holds pathname expansion bash will actually perform.

    The metacharacter alone is not the expansion. Bash leaves an UNMATCHED `[`
    literal, and `(` opens an extglob group only behind one of `?*+@!` — so
    `--message [` and `--message (` are ordinary one-word arguments, and flagging
    every occurrence blocked them. `*` and `?` need no partner and always match.
    """
    if '*' in active or '?' in active:
        return True
    # The LAST closer is found once. Searching the remainder per opening character
    # is quadratic on a word full of unmatched brackets, and this runs inside a
    # 10s budget.
    # The last closer of each kind, found ONCE. A `[` needs some `]` after it and
    # an extglob `(` needs some `)`; searching the remainder per opening character
    # is quadratic on a word of nothing but openers, inside a 10s budget.
    #
    # For brackets that IS the whole rule. Narrower ones were tried — requiring a
    # non-empty class, rejecting a reversed range — on the reasoning that `[]`,
    # `[!]` and `[z-a]` match nothing. MEASURED on bash 3.2 with `shopt -s
    # nullglob`, all three expand to ZERO words, exactly like `*` and `?`:
    #     []  argc=0     [!]  argc=0     [z-a]  argc=0
    #     [   argc=1     (    argc=1     {a..}  argc=1
    # "Matches nothing" is not "is not a glob": an unmatched pattern REMOVES its
    # word, changing the operand count as surely as an extra match would. Only a
    # `[` with no `]` after it is literal.
    last_bracket = active.rfind(']')
    last_paren = active.rfind(')')
    for i, c in enumerate(active):
        if c == '[' and last_bracket > i:
            return True
        if c == '(' and i and active[i - 1] in '?*+@!' and last_paren > i:
            return True
    return False


_INT_RE = re.compile(r'[+-]?[0-9]+')


def _is_brace_sequence(body):
    """True iff `body` is a bash brace SEQUENCE: `{1..5}`, `{a..z}`, `{1..9..2}`.

    Bash expands only integer-to-integer and single-ASCII-letter ranges, with an
    optional integer increment. `{ab..cd}`, `{1..x}`, `{1..3..x}`, `{--1..2}` and
    `{é..ê}` all stay literal — measured, argc=1 each — and accepting any `..`
    between non-empty endpoints refused every one of them.
    """
    parts = body.split('..')
    if len(parts) not in (2, 3):
        return False
    lo, hi = parts[0], parts[1]

    # ASCII, at most ONE sign: `lstrip('-+')` accepted `--1`, which bash leaves
    # literal, and `isdigit()` accepts non-ASCII digits bash does not.
    def _int(v):
        return bool(_INT_RE.fullmatch(v))

    if len(parts) == 3 and not _int(parts[2]):
        return False
    if _int(lo) and _int(hi):
        return True
    return (len(lo) == 1 and len(hi) == 1 and lo.isascii() and hi.isascii()
            and lo.isalpha() and hi.isalpha())


def _brace_expands(active):
    """True iff `active` contains a brace EXPANSION rather than literal braces.

    The rule, not a pattern: a `{...}` group expands when its OWN nesting depth
    holds a `,` or a `..`. Two flat regexes were tried and each missed the next
    nesting — `{note,{B}}` and `{{A},B}` both expand, and neither matches a
    pattern written for `{[^{}]*,[^{}]*}`. Depth-tracking ends that class instead
    of extending it, and it keeps `@{upstream}` literal, which no ref-name test
    could afford to lose.
    """
    open_at = []                       # per open brace: (index, comma?, `..` index)
    i, n = 0, len(active)
    while i < n:
        c = active[i]
        if c == '{':
            if open_at:
                open_at[-1][3] = True  # the parent now holds a nested brace
            open_at.append([i, False, None, False])
        elif c == '}':
            if open_at:
                start, comma, dots, nested = open_at.pop()
                if comma:
                    return True
                # A sequence has single-token endpoints, so a frame containing a
                # nested brace is never one. Skipping it also keeps this linear:
                # slicing and splitting every frame's body made a word like
                # `{..{..{..x}}}` quadratic inside a bounded budget.
                if nested:
                    pass               # NOT `continue`: the index advances below
                # A SEQUENCE needs valid endpoints: bash leaves `{a..}`, `{..b}`
                # and `{ab..cd}` literal, and accepting any closed group with a
                # `..` blocked them. `{,a}` by contrast really does expand, so the
                # comma form above takes no such check.
                elif dots is not None and _is_brace_sequence(active[start + 1:i]):
                    return True
        elif open_at:
            if c == ',':
                open_at[-1][1] = True
            elif c == '.' and i + 1 < n and active[i + 1] == '.':
                open_at[-1][2] = i
                i += 1
        i += 1
    return False


def _quoted_multiword(raw, i):
    """True iff the expansion at `raw[i]` yields MORE THAN ONE word even inside
    double quotes.

    The `@` forms do: `"$@"`, `"${@}"`, `"${@:2}"`, `"${arr[@]}"`. So does EVERY
    `${!...}` indirection, including the plain-looking `"${!name}"` — its target
    is chosen at run time, and `name='arr[@]'` makes it an array expansion. The
    gate cannot see that value, so it does not guess: `"$*"` joins on IFS and
    scalar forms are one word, but an indirection is treated as plural.

    `[@]` counts ONLY as the parameter's own subscript. A pattern that looked for
    it anywhere flagged `"${MSG:-note[@]}"`, which is one word whatever MSG holds.

    Indexed rather than sliced: this runs at every `$` inside a quoted token, and
    slicing the remainder each time made a token full of dollar signs quadratic —
    a 64 KiB word is bounded, but copying it thousands of times is not free, and
    the gate has a 10s budget to answer in.
    """
    n = len(raw)
    if raw.startswith('$@', i):
        return True
    if not raw.startswith('${', i):
        return False
    j = i + 2
    # `${!}` is the braced spelling of `$!`, the last background PID — a special
    # parameter, not an indirection, and always one word.
    if raw.startswith('${!}', i):
        return False
    if j < n and raw[j] == '!':
        # `${!P*}` and `${!arr[*]}` join on IFS inside double quotes — one word,
        # like `"$*"`. Every other indirection is plural or picks its target at
        # run time (`name='arr[@]'` makes `"${!name}"` an array), so it is not.
        j += 1
        # `${!#}` indirects through `$#`, a count — always exactly one positional
        # parameter, so one word.
        if raw.startswith('#}', j):
            return False
        name = j
        while j < n and (raw[j].isalnum() or raw[j] == '_'):
            j += 1
        if j > name and (raw.startswith('[*]', j) or raw.startswith('*}', j)):
            return False
        return True
    if j < n and raw[j] == '@':
        return True                    # ${@}, ${@:2}
    name = j
    while j < n and (raw[j].isalnum() or raw[j] == '_'):
        j += 1
    return j > name and raw.startswith('[@]', j)   # ${arr[@]}


# Stands in for material bash will NOT expand — a quoted run, or an escaped
# character — so that what surrounded it does not become adjacent. Deleting it
# outright turned the literal `{a."".b}` into `{a..b}` and reported a sequence.
# Any character outside every grammar this module inspects will do.
_INERT = '\x01'


def _active_spelling(raw):
    """(active, splits_inside_quotes, command_substitution) for a RAW spelling.

    `active` is the part bash will still expand: unquoted and unescaped. Neither
    "raw == token" nor _quoted_literal answers that. The first calls a PARTIALLY
    quoted word safe — `{--ff-only,--no-edit}""` differs from its token while bash
    expands the bare braces in front of the empty quotes. The second calls
    anything short of one enclosing pair unsafe, which flags the ordinary
    `--message "*"` and `--message \\*`.

    `splits_inside_quotes` is the exception to "quoted means one word" — see
    _quoted_multiword.

    `$'...'` and `$"..."` are QUOTE OPENERS, not substitutions; reading their `$`
    as active flagged the perfectly ordinary `--message $'note'`.

    `command_substitution` is `$(...)` or a backtick reached OUTSIDE single quotes,
    where bash runs it — `'$(echo note)'` is a literal message and must not be
    confused with one.

    `None` raw (stream unavailable or unaligned -- see _raw_tokens) yields
    (None, False, False), and callers read that as "assume active", the
    fail-CLOSED direction.
    """
    if raw is None:
        return None, False, False
    out = []
    multi = False
    cmdsub = False
    i, n, quote = 0, len(raw), None
    while i < n:
        c = raw[i]
        # Inside ordinary single quotes a backslash is literal; everywhere else —
        # unquoted, double-quoted, and inside $'...' — it escapes the next
        # character. Treating $'...' as plain single quoting closed it at the
        # ESCAPED quote in `$'a\\''$MODE`, then opened a fictitious quote at the
        # real one, hiding an unquoted $MODE behind what looked like a quoted tail.
        if quote != "'" and c == '\\':
            if quote is None:
                out.append(_INERT)
            i += 2
            continue
        if quote is None and c == '$' and i + 1 < n and raw[i + 1] in '\'"':
            # $'...' is ANSI-C quoting, its own state. $"..." is locale
            # translation, which then behaves exactly like double quotes — so it
            # keeps the double-quote state, expansions and all.
            quote = "$'" if raw[i + 1] == "'" else '"'
            i += 2
            continue
        if quote is None and c in '\'"':
            quote = c
            i += 1
            continue
        if quote is not None and c == quote[-1]:
            quote = None
            out.append(_INERT)
            i += 1
            continue
        # BOTH single-quote states: bash runs no substitution inside `'...'` or
        # inside `$'...'` either, so `$'`x`'` is a literal message.
        if quote not in ("'", "$'"):
            # `$((1+2))` is arithmetic expansion: one word, and it runs nothing.
            # Matching the `$(` prefix refused it along with the real thing.
            if raw.startswith('$((', i):
                # Arithmetic: one numeric word, and it runs nothing. Masked out
                # entirely — leaving its `$` in `active` made the generic
                # substitution branch call the unquoted `$((1+2))` a split.
                # Parentheses inside a nested parameter expansion are TEXT:
                # `$((${X:-"("}))` opens nothing and `${Y:+")"}` closes nothing.
                # Counting raw characters let a quoted `)` satisfy an outstanding
                # depth and skip past the real end of the expansion, swallowing a
                # trailing unquoted `$MSG` with it. Only unquoted parens count.
                depth, k, q2 = 0, i + 1, None
                while k < n:
                    ck = raw[k]
                    if q2 != "'" and ck == '\\':
                        k += 2
                        continue
                    if q2 is None and ck in '\'"':
                        q2 = ck
                    elif q2 is not None and ck == q2:
                        q2 = None
                    elif q2 is None:
                        if ck == '(':
                            depth += 1
                        elif ck == ')':
                            depth -= 1
                            if depth == 0:
                                break
                    k += 1
                if k >= n:
                    # Never balanced. Parentheses inside a nested parameter
                    # expansion — `$((${X:-"("}))` — are text, not arithmetic
                    # syntax, so the count can run past the end; skipping to it
                    # swallowed a trailing unquoted `$MSG` with it. Unreadable is
                    # not one word.
                    cmdsub = True
                    break
                # QUOTED arithmetic is one word; UNQUOTED is not. Its result is
                # a field like any other and undergoes IFS splitting, so with
                # `IFS=1` the innocuous `$((212))` becomes the two words `2` and
                # `2` — a second merge head. Masking both alike made the unquoted
                # form look inert. `$` here re-enters the splitting branch below;
                # inside quotes nothing is emitted, which is the one-word answer.
                if quote is None:
                    out.append('$')
                i = k + 1
                continue
            if c == '`' or (c == '$' and raw.startswith('$(', i)):
                cmdsub = True
        if quote == '"' and c == '$' and _quoted_multiword(raw, i):
            multi = True
        if quote is None:
            out.append(c)
        i += 1
    return ''.join(out), multi, cmdsub


def _word_may_split(token, raw=None):
    """True iff `token` could expand into a different NUMBER of words.

    Every operand of a merge is a head, so a token the parser discards — or reads
    as ONE operand — must be one word, or the operand COUNT it thought it saw is
    wrong, and a marker minted for the head it saw authorizes the commit it did
    not. All of these produce extra heads with `MSG='note B'`, a matching
    directory entry, or two positional parameters: `--message $MSG`,
    `--message=$MSG`, `--message {note,B}`, `--message {A..B}`, `--message *`,
    `--message @(x)` under extglob, and `--message "$@"`.

    This is a WORD-COUNT question, not the value question `_may_be_substitution`
    answers, and the two differ on quoting. `"$MSG"` hides its value but is always
    one word; `{a,b}` splits while carrying no substitution character at all. So
    an operand needs both tests and a discarded option token needs only this one.
    """
    # A COMMAND SUBSTITUTION ends the analysis, wherever it sits. Its body is a
    # complete shell command, quotes included, so a scanner with one quote state
    # cannot find where it ends: in
    # `--message="$(x='"')"$MSG"$(y='"')"` the inner quotes close the outer one and
    # the scanner reads the trailing `$MSG` as quoted, reporting a one-word value
    # for a word bash expands into several. Tracking nested substitution contexts
    # would mean writing a bash parser here; refusing the construct costs a merge
    # option nobody spells this way.
    active, multi, cmdsub = _active_spelling(raw)
    if multi or cmdsub:
        return True
    if active is None:
        active = token or ''
    if not active:
        return False
    if '$' in active or '`' in active:
        return True                    # unquoted: splits on IFS
    return _brace_expands(active) or _glob_expands(active)


def _spelled_live(operand, raw_spelling):
    """True iff `raw_spelling` is a spelling bash actually RUNS the substitution for
    -- the bare operand, or its exactly-double-quoted form.

    Extracted from _mask_literal_substitution as a named predicate purely to reduce
    that function's branch count (#510); behavior unchanged. Every literal spelling
    (single quotes, adjacent-quote concatenation, backslash escapes) differs from
    both, and an unavailable spelling (None) proves nothing -- fail CLOSED."""
    return (raw_spelling is not None
            and raw_spelling in (operand, '"' + operand + '"'))


def _mask_literal_substitution(operand, raw_spelling):
    """Re-quote an operand that was SINGLE-quoted in `seg`, so a LITERAL path is
    never mistaken downstream for a live command substitution.

    Tokenization discards quoting, so `cd "$(git rev-parse --show-toplevel)"` (the
    substitution RUNS, yielding the cwd's own repo root -- the idiom
    gate_classify_target recognises and exempts) and `cd '$(git rev-parse
    --show-toplevel)'` (bash enters a LITERAL directory of that name, which may be a
    symlink into another repo) arrive downstream as the SAME string. Only the first
    may be treated as the idiom. Restoring the quotes makes the second fail the
    anchored idiom regex and fall to the '$'-is-unresolvable arm, i.e. BLOCK.

    Two shapes were tried and rejected before this one:

    * A filesystem check for whether the literal directory exists. The gated command
      can create it itself (`ln -s /other '$(...)'; git -C '$(...)' commit`), so it
      scoped the gate by state the gated party controls.
    * A substring search for "'<operand>'" in the raw text. It recognised exactly one
      spelling, and shell has many: `'$('"'"'git rev-parse --show-toplevel)'` and
      `\\$\\(git\\ rev-parse\\ --show-toplevel\\)` both tokenize to the bare idiom
      while containing no such substring. Enumerating quotings is the whack-a-mole
      the loose-cd parser already learned to avoid.

    Instead ask the tokenizer. shlex(posix=False) preserves each token's ORIGINAL
    spelling, so the operand is a live substitution only if it appears there either
    double-quoted as one token, or unquoted as a contiguous run of plain tokens.
    Every literal spelling -- single quotes, adjacent-quote concatenation, backslash
    escapes -- fails both tests, because posix=False keeps the very characters that
    made it a literal. Fail-CLOSED: unbalanced quoting cannot be tokenized at all, so
    it too is treated as not-live."""
    if not _may_be_substitution(operand):
        return operand
    # `raw_spelling` is the ORIGINAL text of THIS argument. Bash runs the
    # substitution only for the bare or exactly-double-quoted spelling; every literal
    # spelling (single quotes, adjacent-quote concatenation, backslash escapes)
    # differs from both, and an unavailable spelling proves nothing. Fail CLOSED.
    if _spelled_live(operand, raw_spelling):
        return operand
    return "'" + operand + "'"


@_memo_list
def _raw_tokens(seg):
    """Original per-token spellings, aligned 1:1 with `_tokenize(seg)`, or None when
    they cannot be aligned.

    shlex(posix=False) keeps the characters that made a token a literal, which is the
    only reliable way to tell `"$(...)"` (bash runs it) from `'$(...)'` (a literal
    directory of that name) after posix tokenization has erased the difference. A
    differing token count means adjacent-quote concatenation or escaping restructured
    the segment, so positions no longer correspond -- callers must fail CLOSED."""
    try:
        raw = shlex.split(seg, posix=False)
    except ValueError:
        return None
    return raw if len(raw) == len(_tokenize(seg)) else None


def _cd_target(seg):
    """If seg is `cd <dir>`, return the quote-stripped, ~-expanded target; else
    None. The raw segment (not the tokenized form) is used so command-
    substitution idioms like cd "$(git rev-parse --show-toplevel)" survive for
    the downstream repo resolver.

    Raises ValueError when the target carries a CR or LF.

    Both halves are load-bearing. Without DOTALL, `(.*)` stopped at the first
    newline, so `cd "/safe<LF>other" && gh pr merge 31` produced the TRUNCATED
    target `/safe`: the gate then resolved markers against `/safe` while bash ran
    the merge from the distinct `/safe<LF>other` repo. But merely capturing the
    rest is worse on its own — every gate prints `target_dir` through a positional,
    newline-delimited protocol, so a CR/LF-bearing value SHIFTS the fields after it
    and lands a different flag on the wrong line.

    Rejecting here, in the shared detector, is what makes that safe for all of
    them at once: pre-commit, pre-pr and pre-merge each wrap their parse in
    `except Exception` → fail-CLOSED block, so this raise blocks in every gate
    rather than only the one that remembered to check. (Validating in a single
    caller is the special-case that leaves its siblings exposed.) No legitimate
    target contains a newline, so no valid input reaches this path."""
    m = re.match(r'cd\s+(.*)', seg.lstrip('({ \t'), re.S)
    if not m:
        return None
    # Validate CR/LF on the RAW captured group, before any whitespace
    # normalization. str.strip() treats \r as whitespace and silently
    # removes a trailing CR, which would make _reject_crlf() see a clean
    # value even though bash still executes `cd /repo<CR>` against a
    # DIFFERENT (CR-suffixed) directory than the one the gate just
    # approved the marker for. Checking pre-strip closes that gap.
    raw = m.group(1)
    _reject_crlf(raw, 'cd target')
    raw_arg = raw.strip()
    return _mask_literal_substitution(
        os.path.expanduser(raw_arg.strip('\047\042')), raw_arg)


# Builtins whose ANSI-C spelling (`$'cd'` -> `$cd`) must still be recognised as
# the command word. Deliberately NOT `git`/`gh`: those are external executables
# reached through wrappers, and treating a wrapper ARGUMENT named `$git` as the
# protected target stopped it being consumed -- `env -u $git git commit` then
# started argv at `$git`, matched no executable, and went UNDETECTED (fail-OPEN).
_ANSIC_BUILTINS = ('cd', 'pushd', 'popd')

_CD_LEAD_WORDS = ('if', 'then', 'else', 'elif', 'while', 'until', 'do', '!', 'time')

# The directory-stack builtins. Unlike `cd` they accept `-n` (change the stack
# without changing the directory), and `popd`'s destination is a stack entry.
_CD_STACK_BUILTINS = ('pushd', 'popd')


def _raw_spelling(raw_argv, idx):
    """The ORIGINAL spelling of `argv[idx]`, or None when the raw stream is
    unavailable or too short -- callers then fail CLOSED (see _raw_tokens).

    raw_argv is aligned with argv by construction, so this is THIS operand's own
    spelling. Position matters: a segment-wide search was satisfied by a decoy copy
    elsewhere (a comment, another argument) while the real operand stayed quoted --
    and an offset into the argv could not survive the token deletions _command_argv
    performs.

    Extracted from _cd_target_loose and _scan_commit -- which carried identical
    inline copies -- purely to reduce their branch counts (#510); behavior
    unchanged."""
    if raw_argv is None or idx >= len(raw_argv):
        return None
    return raw_argv[idx]


def _is_cd_option(a, opts_done):
    """True iff argv word `a` is an OPTION of a cd/pushd/popd invocation rather than
    its operand: before any `--`, dash-prefixed, and not the bare `-` (which IS the
    OLDPWD operand).

    Extracted from _cd_target_loose as a named predicate purely to reduce its branch
    count (CodeScene "Complex Conditional", #510); behavior unchanged."""
    return not opts_done and a.startswith('-') and len(a) > 1 and a != '-'


def _cd_operand_index(argv, cmd0):
    """(index of the first OPERAND in `argv`, no_chdir) for a cd/pushd/popd argv; the
    index is None when there is no operand at all.

    `-n` suppresses the directory change for BOTH stack builtins (`pushd -n /other`
    only pushes onto the stack; `popd -n` only drops an entry), so recording them
    would block a commit whose cwd never moved. It counts ONLY in option position: a
    scan of the whole argv also matched it as an OPERAND or a redirection target
    (`pushd -- -n`, `pushd /other > -n`) and reported "no cd" while the shell really
    moved -- fail-OPEN. So this walk stops treating tokens as options at `--` or at
    the first operand, and `-n` is honoured only before that point. `cd` has no `-n`,
    hence the cmd0 guard.

    Split out of _cd_target_loose purely to reduce its complexity (CodeScene "Complex
    Method" / "Bumpy Road Ahead", #510); behavior unchanged."""
    no_chdir = False
    opts_done = False
    for j, a in enumerate(argv[1:], start=1):
        if not opts_done and a == '--':
            opts_done = True
            continue
        if _is_cd_option(a, opts_done):
            if a == '-n' and cmd0 in _CD_STACK_BUILTINS:
                no_chdir = True
            continue            # cd options (-L/-P/-e/-@); '-' IS the OLDPWD operand
        return j, no_chdir
    return None, no_chdir


def _loose_cd_destination(cmd0, operand, raw_spelling):
    """The recorded destination for `cmd0`'s first operand, or AMBIGUOUS_CD when it
    is not statically knowable.

    Split out of _cd_target_loose purely to reduce its complexity (#510); behavior
    unchanged."""
    if cmd0 == 'popd':
        return AMBIGUOUS_CD   # destination is a stack entry, not this operand
    if operand.startswith('~'):
        # `cd ~` expands to $HOME but `cd "~"` / `cd \~` is a LITERAL directory
        # named '~'. Tokenization has already discarded which one this was, so
        # the destination is genuinely unknown -> fail CLOSED rather than guess
        # (the strict detector's expanduser only feeds the pre-existing trusted
        # path and is left alone).
        return AMBIGUOUS_CD
    return _mask_literal_substitution(operand, raw_spelling)


def _cd_target_loose(seg):
    """The operand of a `cd` that changes the CURRENT shell's directory, else None.

    Delegates command-word resolution to _command_argv — the SAME tokenizer that
    finds `git`/`gh` — so it inherits, rather than re-implements, that function's
    handling of env assignments, `builtin`/`command`/`time` wrappers and their
    options, `--` end-of-options, leading redirections, reserved words
    (`if cd /x; then …`), `case` branch labels, and quoted command words. An earlier
    hand-rolled prefix-stripper here leaked a new shape on every review round; this
    has one source of truth.

    Used ONLY to accumulate operands for the untrusted channel, never for
    _trusted_cd: a keyword- or case-guarded cd may be CONDITIONAL, so it must never
    be TRUSTED as the repo scope — but it may well have RUN, so it must be SEEN.
    The strict _cd_target is untouched, so the trusted path is byte-identical.

    A `cd` with no usable operand (bare `cd`, `cd --`) goes to $HOME, a destination
    this parser cannot know, so it reports AMBIGUOUS_CD and the caller fails CLOSED.

    `pushd`/`popd` ARE recognised (see below) — they move the current shell just as
    `cd` does.

    RESIDUAL, deliberately — a DYNAMIC command word. `cmd=cd; $cmd /other-repo` really
    does change the directory, and no static parser can know what `$cmd` holds. Closing
    it means treating EVERY `$VAR <operand>` as a possible cd, which blocks the ordinary
    `$EDITOR file; git commit` and `$PYTHON x.py; git commit` — an unacceptable
    false-block rate to buy an exotic bypass. Behaviour here is identical to the
    pre-`untrusted_cd` parser (verified against origin/main), so this is a gap the
    channel does not close, not one it opens. Pinned by a test so the decision is
    explicit rather than accidental.

    Also RESIDUAL: forms only an executing shell can see — a `cd` inside a FUNCTION
    body invoked later, `(cd x)` subshells — and DECODED
    obfuscation of the command word, e.g. `$'\\x63\\x64' /other` or `$'c\\144'`.
    The literal `$'cd'` spelling is caught above; decoding arbitrary ANSI-C escapes
    (and variable indirection behind them) is the same "truly exotic obfuscation"
    that ADR 0024 already places out of scope for the merge gate's override
    detection, and it is the boundary gate_classify_target states as well: close the
    common and accidental skips, do not reimplement a shell. None of these shapes is
    more exposed than before this function existed — each one already defeated the
    strict detector that has always fed the trusted path.
    """
    # Launcher names fold (`SUDO cd /x`, #1257): this channel only adds an untrusted cd.
    argv, raw_argv = _command_argv(seg, ('cd', 'pushd', 'popd'), with_raw=True,
                                   fold=_LAUNCHERS)
    # `$'cd'` (ANSI-C quoting) survives tokenization as `$cd`; bash still runs the
    # builtin. Strip ONE leading '$' so that spelling is seen, while a genuine
    # variable command word (`$cmd`) still does not match.
    if not argv:
        return None
    cmd0 = argv[0].lstrip('$')
    # `pushd DIR` changes the CURRENT shell's directory exactly like `cd DIR`, and
    # `popd` returns to a stack entry this parser cannot know. Both reported '' --
    # the same value as "no cd at all" -- so `pushd /other-repo; git commit` landed
    # the commit in /other-repo while the gate validated the SESSION repo's marker.
    # They are recorded here (seen, never trusted) like every other loose cd; popd
    # and a bare pushd (which SWAPS the top two stack entries) have no statically
    # knowable destination, so they report AMBIGUOUS_CD and the caller fails CLOSED.
    if cmd0 not in ('cd',) + _CD_STACK_BUILTINS:
        return None
    j, no_chdir = _cd_operand_index(argv, cmd0)
    # `-n` means nothing moved -- with or without an operand.
    if no_chdir:
        return None
    # No operand: bare `cd` goes to $HOME, bare `pushd` SWAPS the top two stack
    # entries, bare `popd` pops one -- none of them statically knowable.
    if j is None:
        return AMBIGUOUS_CD
    # Decided here, where `-n` has been seen if and only if it was a real option.
    return _loose_cd_destination(cmd0, argv[j], _raw_spelling(raw_argv, j))


def _trusted_cd(pending_cd, op):
    """A pending cd is the repo scope ONLY if it was the segment immediately
    before this command AND joined by '&&' (so it ran and its success gated the
    command). Behind any other operator, or after an intervening command, the cd
    may not have executed (e.g. `false && cd /x; git commit`) — fall back to ''
    (process CWD) rather than trust a marker in the wrong repository."""
    return pending_cd if (pending_cd is not None and op == '&&') else ''


AMBIGUOUS_CD = '-ambiguous-cd-operands'

# Operators under which a `cd` segment is guaranteed to be REACHED. Bash groups
# '&&'/'||' left-to-right at equal precedence, so in `A || cd /x && commit` the shell
# runs (A || cd) && commit -- the commit can execute with the cd SKIPPED. An adjacent
# '&&' is therefore proof only when the cd was itself unconditional or '&&'-gated.
_CD_REACHED_OPS = ('', ';', '&&')


def _cd_authoritative(target_dir, pending_cd_op, cds):
    """True iff `target_dir` fixes the repo on its own, so an unconfirmed cd need not
    be reported alongside it.

    All three conjuncts are load-bearing. The target must be ABSOLUTE -- `cd /other;
    cd sub && commit` runs in /other/sub, and a RELATIVE target is resolved by
    git/bash against the RUNTIME cwd but by the gate against the payload cwd, so the
    two would silently disagree. The cd must have been REACHED (_CD_REACHED_OPS), so
    an adjacent '&&' really is proof it ran. And the strict regex's value must AGREE
    with the TOKENIZED operand: `cd "~" && commit` enters a LITERAL '~' dir though the
    regex expands it to $HOME, and `cd /other >/dev/null && commit` leaves the
    redirection inside the raw value. In each mismatch the raw value is the
    untrustworthy one.

    Extracted from _iter_gh and _scan_commit -- which spelled the same predicate two
    different ways -- purely to reduce their branch counts (CodeScene "Complex
    Conditional", #510). Behavior is unchanged in both: _scan_commit's former
    `trusted_cd = base if pending_cd_op in _CD_REACHED_OPS else ''` followed by
    `trusted_cd.startswith('/')` is exactly this conjunction, since '' is never
    absolute."""
    return (target_dir.startswith('/') and pending_cd_op in _CD_REACHED_OPS
            and bool(cds) and cds[-1] == target_dir)


def _record_cds(seg, cds):
    """Record `seg`'s LOOSE cd operand in `cds` (the untrusted channel) and return its
    STRICT cd target, or None when `seg` is not a plain `cd`.

    The untrusted channel always records the TOKENIZED operand: the strict regex keeps
    everything after `cd `, so `cd /x >/dev/null` would otherwise be compared as the
    literal path `/x >/dev/null` -- a string an attacker can create as a symlink into
    the session repo while bash strips the redirection and moves somewhere else
    entirely. The strict form alone feeds the TRUSTED path.

    Extracted from _scan_commit and _iter_gh -- which carried identical copies -- purely
    to reduce their branch counts (CodeScene "Complex Method", #510); behavior
    unchanged in both."""
    loose_cd = _cd_target_loose(seg)
    if loose_cd is not None:
        # Seen but never trusted -- _cd_target_loose. Only the last cd and whether any
        # other differs are ever read, so keep two: every match re-reads this list, and
        # 3,000 cds before 3,000 commits made that quadratic (#1305).
        rest = [c for c in cds if c != loose_cd]
        cds[:] = ([_MOVED] if _MOVED in rest else rest[-1:]) + [loose_cd]
    elif _moves_heredoc_shell(seg):
        # The body of `env -C /r sh <<E` stays in this chunk, as the segments after it (#1381).
        # What follows the body cannot be told from it, so it blocks too: over-block accepted.
        cds[:] = [c for c in cds if c != _MOVED][-1:] + [_MOVED]
    return _cd_target(seg)


def _untrusted_cd(cds):
    """The cd destination that may be in effect when the command runs, else ''.

    Reported OUT OF BAND — deliberately NOT folded into target_dir. target_dir is
    a PATH field, so encoding "unconfirmed" into it via a sentinel prefix is
    in-band signalling: a real directory can be named to imitate the sentinel, and
    since any target containing '$' is classified unresolvable (→ BLOCK),
    overloading the field silently DOWNGRADED `cd '$untrusted-cd:x' && git commit`
    from block to proceed. A separate field cannot be forged by a path.

    Why callers need it at all: '' alone conflates "no cd" with "a cd whose
    execution I could not confirm", and both readings are wrong in a reachable
    case —

      * trust it  -> `false && cd /x; git commit` runs in the ORIGINAL cwd while
                     the gate would check /x's markers.
      * ignore it -> `cd /x`<newline>`git commit` — the cd succeeds, which is the
                     common shape — runs in /x while the gate checks cwd. Marker
                     existence is the sole check, and both the marker and the skip
                     file are $REPO_DIR-scoped, so a fresh marker or a live
                     skip-*.local in the SESSION repo authorizes an UNREVIEWED
                     commit in /x. A gate bypass, not a mis-addressed message.

    So the operand is surfaced verbatim and each MARKER-SCOPED gate decides: it
    proceeds only when the cd provably cannot leave the cwd repo, and blocks
    otherwise. Non-gating consumers keep unpacking 3-tuples and see no change.

    ADJACENCY IS THE WRONG RULE HERE. _trusted_cd requires the cd to be the
    IMMEDIATELY preceding segment, because only then does '&&' prove it ran. The
    untrusted channel asks the opposite question — "might the cwd have moved?" — and
    an intervening command does NOT undo a cd, so `cd /other; :; git commit` still
    runs in /other. Callers therefore pass EVERY cd operand seen before the command.

    Nor is the operator a shortcut: in `cd /other; : && git commit` the '&&' joins
    the NO-OP to the commit and says nothing about the cd, so keying off `op` here
    would wrongly report "no cd". Suppression is decided by the caller instead, and
    only for an ABSOLUTE resolved target — which fixes the repo by itself.

    AND THE LAST cd IS NOT NECESSARILY THE ONE THAT RAN. Conditionals break lexical
    order: in `cd /other || cd /session; git commit` the second cd executes only if
    the first FAILED, so the command may run in either. When the operands are not
    all identical we cannot say which took effect, so we return AMBIGUOUS_CD — a
    leading-dash token that gate_classify_target rules unresolvable, making the
    resolver fail CLOSED. It is never a valid absolute path, so it cannot be
    mistaken for one."""
    if not cds:
        return ''
    return cds[-1] if len(set(cds)) == 1 else AMBIGUOUS_CD


def _all_cds(chunk):
    """Every `cd` operand in `chunk`, in order — keyword-prefixed ones included
    (_cd_target_loose), since this feeds the untrusted channel only."""
    return [c for _op, seg in split_segments(chunk)
            for c in (_cd_target_loose(seg),) if c is not None]


def _nested_cds(chunks):
    """The cd operands that can be in effect for a match found INSIDE a nested chunk
    (`bash -c '...'`, `$(...)`).

    ORDER IS DELIBERATELY NOT MODELLED HERE. Inside the main chunk, segments are a
    flat ordered list, so the scanner can say exactly which cds precede the command.
    Across interpreter payloads it cannot: locating the payload inside its parent by
    substring picks inert text just as happily as the segment that runs it
    (`echo 'git commit'; cd /x; bash -c 'git commit'`), and payloads nest
    arbitrarily deep. Ordering them faithfully means reimplementing the shell, which
    this module deliberately does not do.

    So we take EVERY cd in the whole command and let the caller's "all operands
    identical" rule decide. That is order-INDEPENDENT and therefore sound: if every
    cd names the same directory, the command runs there whichever ones executed and
    in whatever order; if they differ, the destination is genuinely unknown and the
    caller fails CLOSED.

    The accepted cost is a false block on a nested command whose only cd runs AFTER
    it (`bash -c 'git commit; cd /other'`). That is the fail-CLOSED direction, the
    shape is rare, and `&&` or `git -C` clears it.

    A `-C` inside a payload (`bash -c 'git -C /other commit'`) is still not honoured
    for SCOPING — the walk resolves targets only under allow_cd, and teaching it to
    resolve them inside payloads would change how nested operations are scoped, a
    wider change than this fix. But silence there was NOT the fail-CLOSED direction it
    was once described as: an unresolved nested `-C` returned the same ('', '') as "no
    cd at all", so the gate anchored on the session cwd while git committed in the -C
    target. _scan_commit now raises a '-nested-c-operand' token for it, so the case
    BLOCKS instead of proceeding; `cd /repo && git commit` clears it.

    At most two are returned, always different: _untrusted_cd asks only whether all are
    the same, and it reads this list again for every match (#1305)."""
    return list({c for chunk in chunks for c in _all_cds(chunk)})[:2]


def _is_sub_opener(cmd, i, n):
    """True iff an EXECUTING substitution opener begins at cmd[i] — all require an
    immediate '(':
        $(       command substitution
        <(  >(   process substitution
        =(       zsh process substitution — but ONLY at a word boundary;
                 `name=(...)` / `name+=(...)` / `arr[i]=(...)` is an array
                 assignment whose contents do NOT execute (verified).
    Detection is UNCONDITIONAL with respect to double quotes: bash/zsh DO suppress
    <()/>()/=() inside "...", so scanning them there only ever OVER-fires on inert
    text (fail-CLOSED). Tracking a double-quote state to honor that suppression
    instead gets poisoned by an unbalanced quote in a comment/heredoc and MISSES a
    live process sub (fail-OPEN, verified) — strictly worse for a gate (mirrors the
    strip_continuations tradeoff). The immediate '(' also separates a process sub
    from a plain '>'/'<' redirect (a redirect is followed by a filename or space).
    Split out of _command_substitutions purely to reduce its branch count.

    `$((` is DELIBERATELY read as a substitution opener too, though it is usually
    arithmetic. The two are genuinely ambiguous in this position: `$( (cmd) )` is a
    command substitution wrapping a subshell and is spelled `$((cmd))` when written
    without the space, so a rule that skipped every `$((` would stop scanning a
    real command body. Counting arithmetic as a substitution only ever OVER-counts,
    and this module's standing tradeoff applies -- an over-count BLOCKS, an
    under-count is a bypass. The visible cost is that arithmetic inside a merge
    option value reads as a companion command and is refused; `--message` has no
    effect on a fast-forward in the first place, so nothing real is lost.
    """
    if not (i + 1 < n and cmd[i + 1] == '('):
        return False
    c = cmd[i]
    if c in ('$', '<', '>'):
        return True
    if c == '=':
        prev = cmd[i - 1] if i > 0 else ''
        # zsh =() process sub UNLESS prev could continue an assignment target: an
        # identifier char, '+' (name+=), or ']' (arr[i]=). Everything else
        # (whitespace, ';', '|', start, a control operator, ...) is a word boundary
        # ⇒ process sub. Stated as the skip-set so the allow-set need not enumerate
        # every operator. NB: tuple membership, not `in '_+]'` — `'' in '_+]'` is
        # True in Python (empty substring), which would wrongly skip a
        # start-of-string `=(...)`.
        return not (prev.isalnum() or prev in ('_', '+', ']'))
    return False


def _scan_balanced_sub(cmd, i, n):
    """Given a substitution opener at cmd[i] (with '(' at cmd[i+1]), scan to the
    matching ')' — honoring inner quotes so a quoted paren cannot mis-balance the
    depth counter — and return (inner, next_i). Split out of _command_substitutions
    to bound its complexity; behavior unchanged."""
    depth = 1
    j = i + 2
    start = j
    iq = None  # quote state INSIDE the substitution, so a quoted ')' or
    #            '(' does not mis-balance the depth counter.
    iq_ansi = False
    while j < n and depth > 0:
        cj = cmd[j]
        if iq is not None:
            # ANSI-C $'...' escapes apply here too — closing this state
            # at an escaped quote mis-balanced the depth counter and
            # truncated the extracted substitution, dropping a live
            # command that followed inside it (fail-OPEN, verified).
            if cj == '\\' and (iq == '"' or iq_ansi) and j + 1 < n:
                j += 2
                continue
            if cj == iq:
                iq = None
                iq_ansi = False
            j += 1
            continue
        if cj in ('"', "'"):
            iq = cj
            iq_ansi = cj == "'" and _is_ansi_c_dollar(cmd, j)
        elif cj == '(':
            depth += 1
        elif cj == ')':
            depth -= 1
        j += 1
    inner = cmd[start:j - 1] if depth == 0 else cmd[start:]
    return inner, j


def _substitution_spans(cmd, skip=None, psubs=()):
    """One reading for _command_substitutions: {where a substitution starts: its inner text}.
    With `skip`, {start: end} of each single-quoted string and the like, any other `'` is plain text,
    and only the process substitutions at `psubs` count."""
    subs = {}
    i = 0
    n = len(cmd)
    sq = False   # inside single quotes: all substitution suppressed
    sq_ansi = False   # ...and that span is an ANSI-C $'...', where \' is literal
    while i < n:
        c = cmd[i]
        if sq:
            # Honor ANSI-C escapes here too. Without this the extractor ends the
            # string one quote early, re-opens on the real closing quote, and
            # then suppresses a LATER genuine substitution as if it were quoted
            # — `printf %s $'a\'b'; echo "$(gh pr merge 1)"` counted 0
            # (fail-OPEN, verified). split_segments and _split_inert_heredocs
            # already track this; this extractor was the remaining gap.
            if c == '\\' and sq_ansi and i + 1 < n:
                i += 2
                continue
            if c == "'":
                sq = False
                sq_ansi = False
            i += 1
            continue
        if skip and i in skip:
            i = skip[i]
            continue
        if c == "'" and skip is None:
            sq = True
            sq_ansi = _is_ansi_c_dollar(cmd, i)
            i += 1
            continue
        if c == '\\' and i + 1 < n:
            i += 2
            continue
        start = i
        if (c == '$' or skip is None or i in psubs) and _is_sub_opener(cmd, i, n):
            # NOTE: deliberately NOT recursing here. `_all_chunks` — the sole
            # caller — already re-extracts each returned chunk, so recursing too
            # yielded every nested substitution TWICE. That made
            # `echo $(echo $(gh pr merge 1))` count 2 and the pre-merge gate
            # reject one real merge as a chained multi-merge (verified). Note a
            # plain de-dupe would be WRONG in the other direction: two sibling
            # `$(gh pr merge 1)` substitutions are two REAL merges with
            # identical text and must still count 2.
            subs[start], i = _scan_balanced_sub(cmd, i, n)
            continue
        if c == '`':
            j = i + 1
            while j < n and cmd[j] != '`':
                if cmd[j] == '\\' and j + 1 < n:
                    j += 2
                    continue
                j += 1
            subs[start] = cmd[start + 1:j]
            i = j + 1
            continue
        i += 1
    return subs


def _command_substitutions(cmd, skip=()):
    """Return the inner command strings of every EXECUTING substitution —
    $(...), backticks, and process substitutions <(...) / >(...) / =(...) —
    including nested ones. Process substitutions run their body just like $(...)
    (verified: `cat <(git commit)` commits, `cat <(rm -rf x)` deletes, and zsh
    `cat =(git commit)` commits), so a body-scanning gate must see them or they
    read as inert.

    Single quotes suppress every substitution (their contents are skipped).
    The text is read twice and nothing either reading finds is dropped. One reading
    ignores double quotes, so a stray one cannot poison it; but there the apostrophe
    in `echo "it's"; x=$(gh pr create)` opens a string and hides the substitution
    after it (fail-OPEN, #1457). The other takes from _comments what is in single quotes.
    ACCEPTED OVER-BLOCK: below a shape that either reading misreads, a literal
    `'$(git commit)'` counts though the shell runs none; for the first, `echo "it's"`
    is enough. A misread can only add a find here, never drop one.
    The first reading detects process substitutions inside double quotes too: the shells
    suppress them there, so over-scanning inert text only ever fails CLOSED. The other
    does not, so `echo "don't use <(git commit)"` stays allowed. `name=(...)` is an
    array assignment, not a process substitution, so =( counts only at a word boundary.
    Each comes with the `skip` for its own text: what is returned here and found there again."""
    subs, skip = dict(_both_readings(cmd)), collections.Counter(skip)
    # Where one reading finds a substitution and the other only one inside it, both are returned,
    # and the inner one is skipped in the outer one's text: read in both it was twice the work at
    # each level, and one merge read as two. Read there only, it was a level deeper than the one
    # reading had it, and past the depth bound of `_all_chunks` (fail-OPEN, #1502).
    found, end = [], 0
    for at in subs:
        text, inside, twice = subs[at], [], False
        if at >= end:
            outer, again, held = text, None, inside
            start = at + (1 if cmd[at] == '`' else 2)
            end = start + len(outer)
            gone = skip[outer]
        else:
            again = dict(_both_readings(outer)) if again is None else again
            twice = again.get(at - start) == text
        if twice and gone:          # the caller reads `outer`, and this in it
            continue
        if twice:
            held.append(text)
        if skip[text]:
            skip[text] -= 1
            continue
        if cmd[at] == '`' and '\\' in text:
            # In backticks bash drops the backslash before a backslash, `$` or backtick first,
            # so `echo \`git commit\`` there runs git commit (#1524): read the text it runs.
            text = re.sub(r'\\([\\$`])', r'\1', text)
        found.append((text, inside))
    return found


def _text_substitutions(text):
    """_command_substitutions for the text of a here-document: as in a string, but a `"` is text too,
    outside of a substitution."""
    out, at = [], 0
    for start, inner in _substitution_spans(text, {}).items():
        end = start + len(inner) + 2
        out += [text[at:start].replace('"', "'"), text[start:end]]
        at = end
    return _command_substitutions('"%s"' % (''.join(out) + text[at:].replace('"', "'")))


def _exact_substitution_spans(cmd):
    """_substitution_spans with what is in quotes taken from _comments, or None where it cannot say."""
    quoted, psubs = [], []
    try:
        _comments(cmd, quoted=quoted, psubs=psubs)
    except _CaseInside:
        return None
    return _substitution_spans(cmd, {at - 1: end + 1 for at, end, *_ in quoted}, set(psubs))


@_memo_list
def _both_readings(cmd):
    """The (start, inner text) of each substitution that a reading finds, in order."""
    subs = _substitution_spans(cmd)
    # Without a `'` in a string or a here-document the two differ in `"<(x)"` only. With a `#`, _past_comments
    # reads the command again without its comments, so that no quote in one counts. Read once, as
    # before, where a `<<` below an index may be a shift in it: `x[1<<true + y[0]]=1`.
    if _drop[0] in (3, 5) or "'" in cmd and ('"' in cmd or '<<' in cmd) and ('#' not in cmd or _drop[0]) and not any(
            re.search(r'[\w$]\[', line[:line.rfind('<<') + 1]) for line in cmd.split('\n')):
        exact = _exact_substitution_spans(cmd)
        if exact is None:           # read once, as before
            return sorted(subs.items())
        subs = exact if _drop[0] in (3, 5) else {**subs, **exact}        # 3: the other one counted before
    return sorted(subs.items())


_INTERPRETERS = frozenset(('sh', 'bash', 'zsh', 'dash', 'ksh', 'ash'))
_INTERPRETER_ORDER = sorted(_INTERPRETERS, key=lambda s: (s != 'sh', s))

# Commands that EXECUTE a heredoc body rather than consuming it as data. The
# `source` / `.` builtins run `/dev/stdin`, so `source /dev/stdin <<'EOF'` really
# executes the body (verified) — treating it as inert was fail-OPEN.
# `eval` is deliberately ABSENT: it evaluates its ARGUMENTS and does not read
# commands from stdin, so `eval <<'EOF'` runs nothing (verified) and counting its
# body was a false-positive block. eval's arguments are still scanned, via
# _shell_payloads. `source` / `.` DO stay: they run /dev/stdin (verified).
_BODY_EXECUTORS = _INTERPRETERS | {'source', '.'}

# `<<` or `<<-` followed by a QUOTED delimiter: <<'EOF', <<"EOF", <<\EOF.
#
# `(?<!<)` rejects the third `<` of a HERE-STRING (`cat <<<'EOF'`), which is a
# one-line construct with no terminator: treating it as a heredoc made the
# scanner swallow the entire rest of the command hunting a terminator that never
# comes, discarding any live command after it — fail-OPEN (verified).
#
# The trailing lookahead requires the delimiter token to END here. bash allows
# delimiters assembled from several quoting runs (`<<'EO'F`, `<<\EOF-X`), where
# a partial match infers the WRONG terminator and again swallows live text. Not
# matching leaves the region in the scanned command string — fail-CLOSED, at
# worst an over-fire on inert prose.
_HEREDOC_QUOTED = re.compile(
    r'(?<!<)<<-?[ \t]*(?:\'([^\']*)\'|"([^"]*)"|\\(\w+))(?=[\s;|&<>)]|$)')


def _texts_start(texts, subs, tick, texts_at):
    """Whether a newline here starts the open here-documents' texts: there are some, and no `$(`
    or backtick opened on their line is still open (#1467)."""
    return bool(texts) and all(at < texts_at for at in subs[-1:] + [tick] if at is not None)


def _paren_end(cmd, j, depth=0):
    """The `)` closing the `$(`, `<(` or `>(` at cmd[j], or below 0. Arithmetic is read first: the
    command reader fails on `$((1))` only at the end of the line, and asking it at every `$((`
    was quadratic on a long one. -2 past shell_lex's nesting bound: no reader is asked again."""
    import shell_lex
    if depth > shell_lex._SPAN_MAX_DEPTH:
        return -2
    end = _arith_paren_end(cmd, j, depth) if cmd.startswith('$((', j) else -1
    return end if end != -1 else shell_lex._subst_body_end(cmd, j + 1, depth)


def _arith_paren_end(cmd, j, depth):
    """The last `)` of the `$((…))` at cmd[j], read past quotes and expansions, or -1 when its
    parens do not close as one `))`: then bash reads a `$(` holding a subshell, which the
    command reader takes."""
    import shell_lex
    k, n, dq, parens, inner = j + 1, len(cmd), False, 0, -1
    while k < n:
        c = cmd[k]
        if c == '\\':
            k += 2
            continue
        if c == '$' and cmd[k + 1:k + 2] == '(':
            k = _paren_end(cmd, k, depth + 1)
            if k == -2:
                return -2
        elif c == '$' and cmd[k + 1:k + 2] == '{':
            k = (shell_lex._param_span(cmd, k, dq, depth + 1) or 0) - 1
        elif c == '`':
            k = (shell_lex._backtick_span(cmd, k) or 0) - 1
        elif c == '"':
            dq = not dq
        elif dq:
            pass
        elif c == "'":
            k = -1 if cmd[k - 1] == '$' else cmd.find("'", k + 1)     # `$'…'`: left to the command reader
        elif c in '()':
            parens += 1 if c == '(' else -1
            inner = k if parens == 1 and c == ')' else inner
            if parens == 0:
                return k if inner == k - 1 else -1
        if k < 0:
            return -1
        k += 1
    return -1


def _heredoc_line_end(cmd, i):
    """The newline that ends the line a here-document's opener is on, from `i`: the first one
    outside a quote, a substitution, backticks or `${…}`, as bash starts the text there (#1467):
    `cat <<'E' "$(printf x<newline>)" | (` has one inside its substitution first. -1 if there is
    none, or a quote or span never closes: then nothing is taken for the text, and the rest is
    read as commands."""
    import shell_lex
    j, n, dq, word = i, len(cmd), False, True      # word: a `#` here would be in one, not start a comment
    while j < n:
        c = cmd[j]
        if c == '\\':
            word = word or cmd[j + 1:j + 2] != '\n'       # a line continuation leaves it as it was
            j += 2
            continue
        if cmd[j + 1:j + 2] == '(' and c in ('$' if dq else '$<>'):
            end = _paren_end(cmd, j)
            j = end + 1 if end >= 0 else -1
        elif c == '$' and cmd[j + 1:j + 2] == '{':
            j = shell_lex._param_span(cmd, j, dq) or -1
        elif c == '`':
            j = shell_lex._backtick_span(cmd, j) or -1
        elif c == '"':
            dq, j = not dq, j + 1
        elif dq:
            j += 1
        elif c == "'":
            end = shell_lex._ansi_c_span(cmd, j - 1) if _is_ansi_c_dollar(cmd, j) else cmd.find("'", j + 1) + 1
            j = end or -1
        elif c == '#' and not word:
            return cmd.find('\n', j)
        elif c == '\n':
            return j
        else:
            word = c not in ' \t;|&()<>'
            j += 1
            continue
        word = True
        if j < 0:
            return -1
    return -1


_WALK_BUDGET = 500000      # characters _split_inert_heredocs walks from one `top`, over every opener (#1547)


def _opener_in_closed_span(cmd, line_start, i, stop, skips=()):
    """1 if the here-document opener at cmd[i] is inside a `$(`, `<(`, `>(`, `${…}` or backticks that
    close before `stop`, its terminator line (#1547). zsh and bash 3.2 end the here-document where the
    span closes and run the lines after it as commands: `x=$(cat <<'E')` on its line, or a backtick in
    the text that ends the backticks around it. The line is walked as _heredoc_line_end walks it, and
    nothing past `stop` is read; the callers bound how often. A span its reader gives up on counts.
    Else 0 when no span is open at cmd[i], so a later walk may start there, and -1 when one is.
    `skips`: the (start, end) of each here-document's text set aside since `line_start`, passed over.
    A `#` right after a `)` starts a comment after a case pattern or a subshell, but not after
    `a=(x)`, extglob's `@(x)` or zsh's `foo(N)`, and the walk cannot tell them apart: where there is
    one, it walks both ways, and 1 if either finds the span (ACCEPTED OVER-BLOCK)."""
    seen = set()
    r = _span_walk(cmd, line_start, i, stop, skips, False, seen)
    if r != 1 and len(seen) > 1:
        return 1     # ACCEPTED OVER-BLOCK: two such, read one way each, are not both ways for each
    if r != 1 and seen:
        r2 = _span_walk(cmd, line_start, i, stop, skips, True, seen)
        r = 1 if r2 == 1 or len(seen) > 1 else -1 if -1 in (r, r2) else 0   # as many as the second one met
    return r


def _opens_span(s, j, dq):
    """Whether a span _span_walk follows opens at s[j]: `$(`, `${` or backticks, and outside double
    quotes `<(`, `>(` or zsh's `=(…)`, which starts a word, a value or a redirection's."""
    two = s[j:j + 2]
    if s[j] == '`' or two in ('$(', '${'):
        return True
    if dq:
        return False
    if two in ('<(', '>('):
        return True
    starts = not j or s[j - 1] in ' \t\n;|&(=<>'
    return two == '=(' and starts


def _span_comment_at(s, j, dq, after, paren, seen):
    """Whether the `#` at s[j] starts a comment for _span_walk (see its `paren`); `seen` gets its place
    when it is right after a `)`."""
    if dq or j == after:
        return False
    if j and s[j - 1] == ')':
        seen.add(j)
    if not j:
        return True
    return s[j - 1] in (' \t\n;|&()' if paren else ' \t\n;|&(')


def _span_walk(cmd, line_start, i, stop, skips, paren, seen):
    """_opener_in_closed_span's walk: with `paren`, a `#` right after a `)` starts a comment; `seen`
    gets the place of each."""

    import shell_lex
    s, i = cmd[line_start:stop], i - line_start
    j, dq, opened, after = 0, False, 0, -1
    sk = [(a - line_start, b - line_start) for a, b in skips]
    k = 0
    while j < i:
        while k < len(sk) and sk[k][1] <= j:
            k += 1
        if k < len(sk) and sk[k][0] <= j:
            j = sk[k][1]
            continue
        c = s[j]
        if c == '\\':
            j = after = j + 2         # an escaped character is part of its word
            continue
        if c in '`$<>=' and _opens_span(s, j, dq):
            if c == '`':
                end = (shell_lex._backtick_span(s, j) or 0) - 1
            elif s[j + 1] == '{':
                end = (shell_lex._param_span(s, j, dq) or 0) - 1
            else:
                end = _paren_end(s, j)
            if end > i or end == -2:
                return 1             # around the opener, and closed before its terminator
            if j < end:
                j = end + 1             # closed before the opener
            elif opened == 4:
                return 1             # ACCEPTED OVER-BLOCK: each open one is read to the end
            else:
                j, dq, opened = j + (1 if c == '`' else 2), False, opened + 1   # open past it: into it
            continue
        if c == '#' and _span_comment_at(s, j, dq, after, paren, seen):
            j = s.find('\n', j)        # a comment: nothing in it opens or closes a span
            if j < 0:
                return -1
            continue
        if c == '"':
            dq = not dq
        elif c == "'" and not dq:
            end = shell_lex._ansi_c_span(s, j - 1) if _is_ansi_c_dollar(s, j) else s.find("'", j + 1) + 1
            if not end:
                return 1             # a quote the scan did not see: read the text as commands
            j = end
            continue
        j += 1
    return 0 if not opened and not dq else -1


def _span_ends_it(cmd, top, line_start, i, stop, skips):
    """_opener_in_closed_span read from `top`, and 1 too when read from the line's own start finds the
    span: a misread from `top` must not let the line's own span go (#1547)."""
    r = _opener_in_closed_span(cmd, top, i, stop, skips)
    if r == 1 or top >= line_start:
        return r
    return 1 if _opener_in_closed_span(cmd, line_start, i, stop) == 1 else r


def _outside(cmd, start, end, spans):
    """The pieces of cmd[start:end] outside the sorted, disjoint `spans` (#1547)."""
    import bisect
    k, pieces = max(0, bisect.bisect_right(spans, (start, len(cmd) + 1)) - 1), []
    for k in range(k, len(spans)):
        a, b = spans[k]
        if a >= end:
            break
        if b > start:
            if a > start:
                pieces.append(cmd[start:a])
            start = max(start, b)
    if start < end:
        pieces.append(cmd[start:end])
    return pieces


def _consume_heredoc(cmd, i, m, line_start, top=None, room=True, skips=None, zsh=True, inert=None, runs5=None):
    """Consume ONE quoted-delimiter heredoc whose opener matched at cmd[i:] (m).

    Returns (chunks, payload, next_i, settled, ended): `chunks` are text pieces to append to the
    scanned output, `payload` is a live body to keep as an extra chunk (or None
    when the body is inert / no terminator), and `next_i` is where the caller
    resumes. Split out of _split_inert_heredocs to bound that function's complexity.

    #1547: with `zsh`, read as zsh and bash 3.2 do, which end a here-document where a span around
    its opener closes before its terminator (`ended`); `settled`: no span is open at the opener,
    so a later walk may start there. Without, read as bash 5 does, as this did before. `inert`: the
    (start, end) of each text the bash 5 reading sets aside; of a text this one sets aside, each piece
    outside them goes to `runs5`, a program of its own, so both readings are scanned. ACCEPTED
    OVER-COUNT: a piece of a text an interpreter here runs is read twice."""
    chunks = []
    # Pick the group that MATCHED, not the first truthy one: `<<''` is a
    # valid empty delimiter (terminated by the first blank line), and
    # or-chaining turned that matched '' into None, so the terminator was
    # never found and everything after it — including a live merge — was
    # discarded as body. Fail-OPEN (verified).
    delim = next(gr for gr in m.groups() if gr is not None)
    strip_tabs = cmd[i:i + 3].startswith('<<-')
    chunks.append(m.group(0))
    # Body starts after the rest of the current line; the line's remainder
    # (other redirections, further args) stays in the scanned text.
    nl = _heredoc_line_end(cmd, m.end())
    if nl == -1:
        # The line never ends, so nothing after it is a body: keep it all as text, and scan it once,
        # not again from every later opener (quadratic, #1467).
        chunks.append(cmd[m.end():])
        return chunks, None, len(cmd), False, False
    # ACCEPTED OVER-FIRE: only the FIRST opener on a line is consumed, so a
    # second quoted heredoc's body (`cat <<'A' <<'B'`) is still scanned as
    # commands and can produce a false-positive block. Consuming the extra
    # openers was tried and REVERTED — matching them needs quote- and
    # comment-awareness this scanner does not have, and getting it wrong
    # loses live text: a fake opener in a comment (`cat <<'A' # <<'B'`) and
    # an UNQUOTED opener earlier on the line both made the scanner discard a
    # body bash really executes (fail-OPEN, verified). An over-fire only
    # blocks; discarding live text is a bypass.
    top = line_start if top is None else top
    if zsh and not room:
        # ACCEPTED OVER-BLOCK (#1547): past _WALK_BUDGET of text walked from one `top`, the rest is read
        # as commands, for each opener is a walk from there.
        chunks.append(cmd[m.end():])
        return chunks, None, len(cmd), False, False
    r = _span_ends_it(cmd, top, line_start, i, nl, skips or ()) if zsh else -1
    if r == 1:
        # zsh and bash 3.2 end it on its line, with no text (#1547): read on from its end, for another
        # opener on the line. bash 5 reads on as before, and `inert` keeps what it runs.
        return chunks, None, m.end(), False, True
    chunks.append(cmd[m.end():nl + 1])
    body_start = nl + 1
    end = None
    term_end = None
    j = body_start
    while j <= len(cmd):
        eol = cmd.find('\n', j)
        line = cmd[j:] if eol == -1 else cmd[j:eol]
        if (line.lstrip('\t') if strip_tabs else line) == delim:
            end = j
            term_end = len(cmd) if eol == -1 else eol
            break
        if eol == -1:
            break
        j = eol + 1
    if end is None:
        # NO terminator line — so this was never a real heredoc. Something
        # that merely LOOKS like an opener (inside a comment, inside an
        # ANSI-C `$'...'` string, a construct this scanner mis-lexes) would
        # otherwise swallow the entire rest of the command as "body",
        # discarding any live command after it — the one genuinely new
        # fail-OPEN surface heredoc stripping introduces (verified).
        # Emitting the text unchanged keeps it in the scanned string, so an
        # unrecognized opener costs at most an over-fire on inert prose.
        chunks.append(cmd[body_start:])
        return chunks, None, len(cmd), False, False
    if zsh and _span_ends_it(cmd, top, line_start, i, end, skips or ()) == 1:
        # Backticks that close in its text: zsh and bash 3.2 run the rest as commands (#1547).
        # ACCEPTED OVER-BLOCK: all of it is taken as one piece, so a here-document opened in it is
        # read as commands too. Read line by line, a search for a terminator from every line was
        # quadratic.
        return chunks + [cmd[body_start:term_end]], None, term_end, False, True
    # ACCEPTED OVER-FIRE: the line now runs past a newline in quotes, so a word named like a shell
    # in a quoted argument there keeps the text as commands, as `'bash'` on one line already does.
    payload = cmd[body_start:end] if _runs_text(cmd[line_start:nl]) or _text_to_shell(cmd, body_start) else None
    if inert is not None and runs5 is not None:
        runs5 += _outside(cmd, body_start, term_end, inert)     # what bash 5 runs of it (#1547)
    # The terminator line is shell SYNTAX, not a command — dropping it (rather
    # than emitting it back into the scanned text) stops a delimiter that happens
    # to be named like a gated command (`cat <<'gh pr merge 1'`) registering as a
    # real invocation, a false-positive block. Quoted delimiters may legally
    # contain spaces.
    chunks.append(_GONE)
    if skips is not None:
        skips.append((body_start, term_end))   # set aside: a later walk from `top` passes over it (#1547)
    return chunks, payload, term_end, r == 0, False


# A word as written: `_raw_tokens` cannot tell those of `bash -c '>'"'"'a'"'"' x'`.
_WORD_RE = re.compile(r'''(?s:[^ \t\n\\'"]|\\.|'[^']*'|"(?:\\.|[^"\\])*")+''')
# A word, and whether a redirection is glued to it: _tokenize takes `bash<<E` for one word. The `3` of `3<<E` is its descriptor.
_GLUED_RE = re.compile(r'''((?s:[^\s\\'"<>&|;()]|\\.|'[^']*'|"(?:\\.|[^"\\])*")+)((?=[<>]|&>))?''')
# An option word of a shell that only changes how it runs, or its `-c`.
_SHELL_FLAGS_RE = re.compile(r'[-+][abcefhiklmprstuvxBCEHPT]*')


def _read_by(program, dash, deep):
    """_program_runs of it, and where `dash` may read it, of it with what dash has not as plain words."""
    program = other = program.replace(_KEPT, '\\\n')
    if dash:
        try:                            # without its comments, whose quotes are none
            notes = sorted(x[:2] for x in _comments(program) if program[x[0]] == '#')
            other = ''.join(program[b:a] for (_a, b), (a, _b) in zip([(0, 0)] + notes, notes + [(None, None)]))
        except _CaseInside:
            pass
        other = _NOT_SH_RE.sub(lambda m: {'[': '.', '(': '( ', 'f': 'F', 't': 'T', 'eval': _DASH_EVAL}.get(m[0], m[0]), other)
    return _program_runs(program, deep, _drop[0]) | (_program_runs(other, deep, _drop[0]) if other != program else set())


def _reads_program(argv, raw, deep=0):
    """The descriptors, '' for its input, that `argv` runs the text of, with `any` for one that is not
    told: a shell does that is given no program, and only options that change how it runs. Not
    `bash x.sh` or `bash --pretty-print`, `bash /dev/fd/3` that one, and `bash -c …` or `eval …`
    what the commands in that program do. `raw`: its words as written, or None.
    ACCEPTED OVER-BLOCK: a shell's name that is not told from a command counts as one, as in
    `timeout 5 ls bash`.
    ACCEPTED OVER-BLOCK, as for the commands themselves (`true <<E | sh`, #1456): whatever is piped to
    a shell, or to a `>(sh)`, counts as passing the text on, so `bash -c 'printf true | sh' <<E` and `{ true | sh; } <<E` do.
    So does a name that cannot be told, as in `"$X" <<E`: `{ "$X"; } <<E` may well run bash.
    `| sh </dev/null` does: zsh reads the pipe and the file (MULTIOS), and as many here-documents
    as there are. ACCEPTED OVER-BLOCK: so do `bash -c 'sh </dev/null' <<E` and `{ sh </dev/null; } <<E`,
    where the file replaces it, since `zsh -c 'cat | sh </dev/null' <<E` runs the text."""
    name = argv[0].strip('(){}')
    if '$' in name or '`' in name:
        name = 'sh'
    name = re.sub(r'[\\"\']', '', name).rsplit('/', 1)[-1]
    dash = name in ('sh', 'dash', 'ash', _DASH_EVAL)
    name = 'eval' if name == _DASH_EVAL else name
    if name != 'eval' and name not in _BODY_EXECUTORS:
        return set()
    words = [w.strip('(){}') for w in argv]
    raw = words if raw is None else [w.strip('(){}') for w in raw]
    given, reads, program, done = iter(zip(raw[1:], words[1:], argv[1:])), False, False, name == 'eval'
    for arg, plain, whole in given:
        if re.fullmatch(r'\d*[<>]+[&|]?|&>>?', arg):
            next(given, None)           # takes the next word
            continue
        if not whole.strip(')}') and not arg or re.match(r'\d*[<>]|&>', arg):    # the `)` of `( bash )`, or a redirection
            continue
        arg = whole if re.search(r'[\'"\\]', arg) else plain    # as bash reads it: `"-s"` is `-s`, `"(-s)"` and `'>x.sh'` scripts
        if name == 'eval':
            return _read_by(' '.join([arg] + [w for r, _plain, w in given if r or w.strip(')}')]), dash, deep + 1)
        if done or arg[:1] not in ('-', '+'):     # its first operand: a script, or the arguments of `-s`
            if program:
                return _read_by(arg, dash, deep + 1)
            named = re.fullmatch(r'/(?:dev|proc/self)/fd/(.+)', arg)
            return {''} if reads or arg == '/dev/stdin' else {
                named[1].lstrip('0') if named[1].isdigit() else 'any'} if named else set()
        if arg in ('-', '--'):
            done = True
            continue
        takes = arg in ('--rcfile', '--init-file') or arg[-1] in 'oO' and arg[:2] != '--'
        flags = arg[:-1] if takes and arg[:2] != '--' else arg
        if takes and next(given, (None, None, None))[1] == 'noexec' and arg[0] == '-' and arg[-1] == 'o':    # `-o noexec` is `-n`
            return set()
        if arg[:2] == '--':
            if not takes and not re.fullmatch(r'--(login|norc|noprofile|posix|restricted|verbose|noediting)', arg):
                return set()            # not only how it runs: `--pretty-print`
        elif not _SHELL_FLAGS_RE.fullmatch(flags):      # nor `-n`
            return set()
        elif arg[0] == '-':
            reads, program = reads or 's' in flags, program or 'c' in flags     # `-so pipefail`
    return set() if program or name == 'eval' else {''}


def _only_names(seg):
    """Whether the command is `command -v bash`, which only tells where that is."""
    words, given = [], iter(_tokenize(seg))
    for w in given:
        redirection = re.match(r'(?:\d*|&)[<>]+[&|]?', w)
        if not redirection:
            words.append(w)
        elif redirection.end() == len(w):
            next(given, None)           # takes the next word
    was = ''
    for w in words:
        w = w.lstrip('({')
        if was == 'command' and re.fullmatch('-[pvV]*[vV][pvV]*', w):
            return True
        if w not in ('', '!', 'if', 'then', 'elif', 'else', 'while', 'until', 'do', 'time', '-p', 'coproc', 'builtin', 'command', '--') and not _ASSIGN_TOK_RE.match(w):
            return False
        was = w if w != '-p' else was
    return False


@functools.lru_cache(maxsize=64)        # `env -u eval eval …` is read two ways, and each program in it
def _program_runs(text, deep, _mode):
    """What the commands of a program run, as _reads_program has it. `deep`: in how many programs
    it is; past six it counts as reading any."""
    if deep > 6:
        return {'', 'any'}
    nested, ends, text = [], [], text.replace(_KEPT, '\\\n')
    try:
        found = _comments(text, quoted=[], psubs=[], nested=nested, ends=ends)
    except _CaseInside:
        return _runs_text(text, False, deep) - {'names'}
    flow = _Flow(text, nested, ends, found, deep)
    return set().union(*map(flow.own, range(len(ends)))) - {'names'}


def _runs_text(line_text, loose=True, deep=0):
    """Whether something on the line that opens a here-document may run its text. Not `loose`: a
    command does, and no argument that is only named like one (`| grep bash`): then the descriptors
    that _reads_program tells. `deep`: in how many programs it is. And `names` for one that only names a shell."""
    # A body an interpreter will run is NOT inert — keep it as a live chunk.
    # Test EVERY command on the logical line, not just the one owning the
    # redirection: the consumer can sit before it (`true; bash <<'EOF'`) or
    # AFTER it, downstream of a pipe (`cat <<'EOF' | bash`), which really
    # does execute the body (verified). Any interpreter on the line ⇒ keep
    # the body — fail-CLOSED, since an unnecessary extra chunk can only
    # over-fire on inert text, while missing one lets a merge through.
    # Deliberately a LOOSE word scan rather than command-word parsing. The
    # consumer can hide behind an assignment and a substitution opener
    # (`x=$(bash <<'EOF'`), where _command_argv sees only the assignment and
    # reported no interpreter, dropping a body bash really runs (fail-OPEN,
    # verified). Splitting the opener line on shell punctuation and matching
    # ANY word covers those shapes without parsing a truncated construct.
    # Over-matching (a mere FILENAME called `bash`) only keeps an inert body
    # as an extra chunk — an over-fire, the safe direction. Note this reads
    # the OPENER line only, never the body, so heredoc PROSE is unaffected.
    words = re.split(r'[\s;|&()`$=<>]+', line_text)
    # Strip shell quoting from each word before matching: `'bash'`,
    # `"bash"`, `\bash` and `/bin/"bash"` are all the bash executable, and a
    # raw comparison recognized none of them, discarding a body bash really
    # runs (fail-OPEN, verified).
    # Keep the body when the consumer CANNOT BE RESOLVED statically — a
    # command word built from a variable or substitution (`runner=bash;
    # "$runner" <<'EOF'`) really does execute it (verified: two merges ran,
    # counted 0). Dropping an unresolved consumer's body is the discard this
    # change introduces, and it reaches `careful-guard.sh` too, which reuses
    # _all_chunks — a destructive command behind `$runner` would have gone
    # unseen. Unresolvable ⇒ keep ⇒ fail-CLOSED. Prose openers name a literal
    # command (`gh issue comment … --body-file - <<'EOF'`) and are unaffected.
    # Look at the COMMAND WORD of each segment on the opener line, not the
    # split words: '$' is one of the split delimiters above, so a `$` never
    # survives into `words` and this check silently never fired. Testing the
    # command word (rather than the whole line) keeps a prose opener that
    # merely has a variable ARGUMENT — `gh issue comment "$NUM"
    # --body-file - <<'EOF'` — correctly inert, which is the #426 case.
    def _consumers(seg):
        # The words from two candidate command words for the opener segment, differing only
        # in how a WRAPPER OPTION's arity is guessed. Arity is genuinely
        # ambiguous statically — `env -i "$runner"` (no-arg -i) and
        # `env -u FOO "$runner"` (value-taking -u) put the real command word
        # in different places, and either single guess MISSES one (fail-OPEN,
        # both verified against bash + the old substring guard). Checking
        # BOTH is fail-CLOSED: one guess always lands on the real consumer, so
        # a dynamic one is never missed. When there is no wrapper the two
        # agree on the command word, so an ARGUMENT like `$NUM` in
        # `gh issue comment "$NUM" …` does not falsely mark an inert body
        # live (the #426 case). Tokenizing (not whitespace-split) also skips
        # redirections and quoted assignment values that otherwise posed as
        # the command word.
        toks, found = _tokenize(seg), []
        for at, t in enumerate(toks):   # A: wrapper options treated as no-arg
            if (_ASSIGN_TOK_RE.match(t) or t.startswith('-')   # append/indexed forms
                    or re.match(r'^(\d*[<>]{1,2}|&>{1,2})', t)
                    or t.rsplit('/', 1)[-1] in _WRAPPERS):
                continue
            found.append(toks[at:])
            break
        found.append(_command_argv(seg, ''))    # B: wrapper option treated as arg-taking
        # C: a shell behind a launcher's operand, `timeout 5 bash <<E` (#1532). ACCEPTED OVER-BLOCK:
        # which words are its operands is not known, so `timeout 5 grep bash <<E` counts too.
        found.append(_command_argv(seg, tuple(_BODY_EXECUTORS), wrapper_operands=True))
        return {len(argv): argv for argv in found if argv}.values()     # each is an end of `toks`

    if not loose:
        line_text = _GLUED_RE.sub(lambda m: m[0] if m[2] is None or re.fullmatch(r'(?:\d|\\\n)+|\{(?:\w|\\\n)+\}', m[1]) else m[1] + ' ', line_text)
        segs = [seg for _op, seg in split_segments(line_text)]
        return {'names' if _only_names(seg) else on for seg in segs for raw in [_WORD_RE.findall(seg)] for argv in _consumers(seg)
                for on in _reads_program(argv, raw[-len(argv):] if len(raw) == len(_tokenize(seg)) else None, deep)}
    dynamic = any('$' in argv[0] or '`' in argv[0] for _op, seg in split_segments(line_text) for argv in _consumers(seg))
    return dynamic or any(w.replace('\\', '').replace('"', '').replace("'", '')
                          .rsplit('/', 1)[-1] in _BODY_EXECUTORS
                          for w in words if w)


@_memo_list
def _split_inert_heredocs(cmd):
    r"""Separate QUOTED-delimiter heredoc bodies from the command text.

    bash performs NO expansion inside a quoted-delimiter heredoc (<<'EOF',
    <<"EOF", <<\EOF), so the body is pure DATA — prose that quotes a gated
    command there must not trip the gate (issue #426: writing an issue comment
    ABOUT the merge gate blocked on the merge gate). An UNQUOTED `<<EOF` body
    does expand `$(...)`, so it is left in the text and scanned as before.

    Returns (cmd_without_inert_bodies, [bodies an interpreter will execute]).
    `bash <<'EOF'` / `eval` DO run their quoted body, so those bodies are handed
    back as extra chunks rather than dropped — dropping them would fail OPEN.

    The `<<` opener is only honored outside quotes, so `echo "<<'EOF'"` cannot
    be used to make the scanner discard live text that follows.
    """
    # #1547: read as zsh and bash 3.2 do; where they end a here-document at a span around its opener,
    # bash 5 reads on as before, so what that reading runs of the texts set aside is kept as well.
    (text, payloads, _), bash5 = _heredoc_readings(cmd)
    if bash5:
        text, more = _heredoc_pass(cmd, inert=bash5[2])[:2]
        have = set(more)
        payloads = more + [x for x in bash5[1] if x not in have]
    return text, list(payloads)


@_memo_list
def _heredoc_readings(cmd):
    """#1547: [zsh's and bash 3.2's reading of cmd's here-documents, bash 5's where it differs or
    else None], each (text, payloads, the (start, end) of each text set aside)."""
    z = _heredoc_pass(cmd)
    return [z[:3], _heredoc_pass(cmd, zsh=False)[:3] if z[3] else None]


def _heredoc_pass(cmd, zsh=True, inert=None):
    """One reading for _split_inert_heredocs: (text, payloads, the (start, end) of each text set aside,
    whether an opener was ended at a span around it). See _consume_heredoc for `zsh` and `inert`."""
    out = []
    payloads = []
    i = 0
    n = len(cmd)
    quote = None
    ansi_c = False
    # top: an opener no span was open at, where _consume_heredoc's walks start; walked: the text they
    # read again from it (seen: how far they have read); skips: the texts set aside since, aside their
    # length; every: all the texts set aside; ended: an opener the zsh reading ended at its span (#1547).
    line_start = top = walked = aside = seen = 0
    skips, every, ended = [], [], False
    while i < n:
        c = cmd[i]
        if quote is not None:
            out.append(c)
            # ANSI-C $'...' honors \' as a literal quote — see split_segments.
            if c == '\\' and (quote == '"' or ansi_c) and i + 1 < n:
                out.append(cmd[i + 1])
                i += 2
                continue
            if c == quote:
                quote = None
                ansi_c = False
            i += 1
            continue
        if c in ('"', "'"):
            quote = c
            ansi_c = c == "'" and _is_ansi_c_dollar(cmd, i)
            out.append(c)
            i += 1
            continue
        if c == '\\' and i + 1 < n:
            out.append(c)
            out.append(cmd[i + 1])
            i += 2
            continue
        if c == '\n':
            out.append(c)
            i += 1
            line_start = i
            continue
        if c == '#' and (i == 0 or cmd[i - 1] in ' \t\n;|&('):
            # A shell COMMENT runs to end of line and opens no heredoc. Without
            # this, `: # <<'EOF'` was read as a real opener and — when some later
            # line happened to match the delimiter — the live commands between
            # them were removed as inert body (fail-OPEN, verified). The comment
            # text itself is copied through: it is inert, so at worst it
            # over-fires, which is the safe direction.
            eol = cmd.find('\n', i)
            if eol == -1:
                out.append(cmd[i:])
                break
            out.append(cmd[i:eol])
            i = eol
            continue
        m = _HEREDOC_QUOTED.match(cmd, i) if c == '<' else None
        if m and re.search(r'(?<!<)<<(?:-|(?!-))[ \t]*[^\s\'"\\<]', cmd[line_start:i]):
            # An UNQUOTED heredoc opened earlier on this line. Its body comes
            # FIRST, so the text after the line is not this heredoc's body and
            # the delimiters cannot be associated by position alone. Consuming it
            # anyway discarded a live command out of the unquoted body — which
            # bash DOES expand and execute (fail-OPEN, verified). Leave the whole
            # region in the scanned text instead.
            m = None
        if not m:
            out.append(c)
            i += 1
            continue
        # What a walk from `top` reads again, past `skips`, and a little for copying those.
        walked += max(0, min(i, seen) - top - aside) + len(skips) + aside // 64
        seen = max(seen, i)
        at, held = i, len(skips)
        chunks, payload, i, settled, end = _consume_heredoc(cmd, i, m, line_start, top, walked < _WALK_BUDGET,
                                                            skips, zsh, inert, payloads)
        ended = ended or end
        every += skips[held:]
        if settled:                     # walks from here on start at this opener
            top, walked, skips, aside = at, 0, skips[held:], 0
        if len(skips) > held or settled and skips:
            aside += skips[-1][1] - skips[-1][0]
        if i == m.end():                # read on along the line: the next opener reads the rest of it too
            e = cmd.find('\n', i)
            walked += (n if e < 0 else e) - i
        out.extend(chunks)
        if payload is not None:
            payloads.append(payload)
    return ''.join(out), payloads, every, ended



def _interpreter_payloads(argv):
    """Strings an interpreter argv may execute (`bash -c '<s>'`), fail-CLOSED.

    Find the first sign-prefixed token containing `c`, then return EVERY later
    argv as a candidate. Behaviors verified against real bash/sh/zsh:

      -c / -lc / -ec / -xc / -cl / -ce   all execute the payload — `c` may sit
          anywhere in the cluster, so match on membership, not position.
      +c / +lc                           bash accepts '+' as an option sign and
          ignores the sign when matching `c`.
      -Oc extglob / -cO extglob          an option in the SAME cluster can eat a
          value, shifting the command string further along.
      --rcfile -custom -c "<s>"          an option VALUE can itself look like a
          clustered `-c`.
      zsh -cO "<s>" placeholder          zsh's `-O` takes NO value, unlike
          bash's — option arity is PER-SHELL.

    Returning the whole tail rather than one computed index is deliberate. To
    pick a single index you must model option arity, and arity differs per
    interpreter (bash `-O` consumes a value; zsh `-O` does not), so a
    bash-shaped model MISSES on zsh — fail-OPEN. The tail also covers every way
    a command string can reach its own arguments without enumerating them:
    `$0`, `$1`, `$@`, `${!#}`, `$BASH_ARGV`, `$argv[1]` — all verified to
    execute the trailing argument. Scanning an extra inert token is the
    fail-CLOSED direction; missing a real one is not.

    ACCEPTED RESIDUALS (deliberate — see the module docstring):

    1. False positive on a script's OWN arguments. `bash script.sh -lc "git
       commit"` passes `-lc` to script.sh and executes nothing, but `-lc` is
       matched here anyway, so the gate fires on a command that never commits.
       Suppressing it requires the per-shell arity model above, whose failure
       mode is fail-OPEN. An over-firing gate is the safe direction for a
       warn/block gate; the operator can still proceed.
    2. Dynamically constructed payloads are UNDECIDABLE and NOT covered.
       `bash -c "$(printf '...' | base64 -d)"` is verified to execute, and no
       static scan can decide it. This gate stops CARELESS commits, not a
       determined operator — who already has `--no-verify` and the skip file.
       Do not try to close this class; it cannot be closed.
    """
    for k in range(1, len(argv)):
        if _is_c_option(argv[k]):
            return argv[k + 1:]
    return []


def _is_c_option(tok):
    """True iff `tok` is a sign-prefixed short-option cluster containing `c`
    (e.g. `-c`, `-lc`, `+c`) rather than a long option (`--foo`, `++foo`).

    Extracted from `_interpreter_payloads` as a named predicate purely to
    reduce that function's branch count (CodeScene "Complex Conditional");
    behavior is unchanged."""
    return (tok[:1] in ('-', '+') and not tok.startswith(('--', '++'))
            and 'c' in tok[1:])


# env(1) options that take a value (next token, or attached remainder). Shared
# by `_env_split_string_payloads` and `_env_argv_may_ifs_split`. Without this
# the walk mistook that value for the utility / stopped the assignment scan
# early (`env -u FOO -S …`, `env -iu X GIT_DIR=$D …`). -P is macOS search-path.
# -S is split-string: first value-taking letter owns the rest of the cluster
# (`-S"git merge topicu"` must not scan trailing `u` as `-u`; `-u"S…"` must
# not treat owned data as `-S`).
_ENV_VALUE_LONG = frozenset(('--unset', '--chdir', '--argv0'))
_ENV_VALUE_SHORT = frozenset(('-u', '-C', '-P', '-a', '-S'))
# Every GNU env(1) long option. getopt_long accepts any UNAMBIGUOUS prefix
# (`--spl=…` is `--split-string=…`, `--chd=$D` is `--chdir=$D`), so exact
# membership tests missed abbreviated spellings (#858 cubic/Codex P1).
_ENV_LONG_OPTS = ('--ignore-environment', '--null', '--unset', '--chdir',
                  '--split-string', '--block-signal', '--default-signal',
                  '--ignore-signal', '--list-signal-handling', '--debug',
                  '--argv0', '--help', '--version')


def _env_canon_long(tok):
    """`tok` with an unambiguous GNU env long-option abbreviation expanded to
    its full name (value, if attached with `=`, preserved); else unchanged."""
    if not tok.startswith('--') or tok == '--':
        return tok
    name, eq, val = tok.partition('=')
    if name in _ENV_LONG_OPTS:
        return tok
    hits = [o for o in _ENV_LONG_OPTS if o.startswith(name)]
    return hits[0] + eq + val if len(hits) == 1 else tok


def _env_first_value_opt_index(tok):
    """Body index of the first value-taking short letter in `tok`, or None.

    Shared ownership walk for `_env_opt_takes_separate_value` and
    `_env_S_payload`: the first match owns every later character as its
    attached payload (or, when last, the next argv word)."""
    if not tok.startswith('-') or tok.startswith('--') or len(tok) < 2:
        return None
    for idx, ch in enumerate(tok[1:]):
        if '-' + ch in _ENV_VALUE_SHORT:
            return idx
    return None


def _env_opt_takes_separate_value(tok):
    """True when an env(1) option token consumes the NEXT argv word as its value.

    Left-to-right, same as `_takes_separate_value`: the first value-taking
    letter owns the rest. Last in the cluster → next token (`-iu NAME`,
    `-iS cmd`). Else the remainder is attached payload (`-uNAME`, `-Scmd`)
    and must not be scanned as further option letters. Long `--opt=val`
    never consumes separately."""
    if tok.startswith('--'):
        if '=' in tok:
            return False
        return tok in _ENV_VALUE_LONG
    idx = _env_first_value_opt_index(tok)
    if idx is None:
        return False
    return idx == len(tok) - 2


def _env_opt_exits(a):
    """--help, --version and a null-terminated listing (-0 / --null) exit without the utility."""
    if a in ('--help', '--version', '--null'):
        return True
    if a.startswith('--'):
        return False
    idx = _env_first_value_opt_index(a)
    return '0' in a[1:None if idx is None else idx + 1]


def _env_chain_has_split(toks, i):
    """True when a -S sits in the options of the env chain that starts at toks[i]."""
    while i < len(toks):
        a = _env_canon_long(toks[i])
        if a in ('--', '-'):   # `-` ends the options as well (and empties the environment)
            # Options end: what follows the assignments is the utility, even `-S`.
            i += 1
            while i < len(toks) and _ENV_ASSIGN_TOK_RE.match(toks[i]):
                i += 1
            if i >= len(toks) or _wrapper_base(toks[i], True) != 'env':
                return False
            i += 1
        elif a.startswith('-') and a != '-':
            if _env_opt_exits(a):
                return False    # env exits without its utility
            if a.startswith('--split') or _env_S_payload(a, toks, i) is not None:
                return True
            i += 2 if _env_opt_takes_separate_value(a) else 1
        elif _ENV_ASSIGN_TOK_RE.match(a):
            # Assignments end the options too: the next other word is the utility,
            # even one spelling env in its value (`TOOL=/usr/bin/env`).
            while i < len(toks) and _ENV_ASSIGN_TOK_RE.match(toks[i]):
                i += 1
            if i >= len(toks) or _wrapper_base(toks[i], True) != 'env':
                return False
            i += 1
        elif _wrapper_base(a, True) == 'env':
            i += 1
        else:
            return False
    return False


def _env_scope_after(a, nxt, scope):
    """Apply env option `a` (next word `nxt`) to `scope`, the carried assignments
    (name -> token index), in place: -i empties it, -u NAME drops NAME."""
    if a.startswith('--'):
        opt = a.split('=', 1)[0]     # long options abbreviate (`--ign`, `--un=X`)
        if len(opt) > 2 and '--ignore-environment'.startswith(opt):
            scope.clear()
        elif len(opt) > 2 and '--unset'.startswith(opt):
            scope.pop(a.split('=', 1)[1] if '=' in a else nxt, None)
        return
    idx = _env_first_value_opt_index(a)    # into a[1:]
    if 'i' in a[1:None if idx is None else idx + 1]:
        scope.clear()
    elif idx is not None and a[1 + idx] == 'u':
        scope.pop(a[2 + idx:] or nxt, None)


def _env_fallback_has_split(toks, e):
    """A split-shaped option where the env at toks[e] may still read options, with no raw
    spelling to place redirections. Option values, redirection targets, assignments and
    further envs are read past; only a plain utility word ends the scan
    (`env git log -Sneedle 2>"a b"` is git's -S, not env's). A word holding `<`/`>`
    may have been quoted, so it is read both ways; the states (pending redirection
    target, pending option value, the launcher read past and its owed value) stay few."""
    def split_shaped(t):
        p = t.split('=', 1)[0]
        if len(p) > 2 and '--split-string'.startswith(p):
            return True
        if re.search(r'\$[A-Za-z_0-9{(@*]|`', t):    # not $$ $? $# $! $-: no spaces
            return True                 # `-u$S` with S='X -Sgit' becomes `-uX -Sgit`
        if _word_may_split(t):
            # Brace/glob words keep their literal prefix: one that already owns the
            # rest as a value (`-u{A,B}`, `--unset=*`) cannot grow a new option.
            pre = re.split(r'[{*?\[(]', t, 1)[0]     # `(`: extglob @(..) !(..) +(..)
            if not (pre.startswith('--') and '=' in pre) and _env_first_value_opt_index(pre) is None:
                return True
        # The cluster's first value letter owns the rest: the S in -uSSH_AUTH_SOCK is data.
        idx = _env_first_value_opt_index(t)
        return idx is not None and t[1 + idx] == 'S'

    def word(t, redir, value, launched):
        # Next states after the plain word `t`; None when it is a split option.
        if redir:
            return [(False, value, launched)]   # the target of a bare operator
        if value:
            return [(False, False, False)]  # `-u -Sneedle`: the value, whatever it looks like
        if launched:
            # After a launcher its options and operands are read past up to the env it
            # runs (`timeout 5 env`, #1390); a word that may expand could be that env.
            # shortcut: the launcher's own utility is not identified, so a later `$X` in
            # its arguments is refused too; that only over-blocks (tracked in #1372).
            # `launched` names the launcher; a leading ! marks its option's value as owed.
            if re.search(r'\$[A-Za-z_0-9{(@*]|`', t) or _word_may_split(t):
                return None
            if launched[0] == '!':
                return [(False, False, launched[1:])]   # `sudo -p env`: the prompt, not an env
            # An option word (`--prompt=/bin/nice`) or assignment is no command, whatever its basename.
            named = t[:1] != '-' and not _ASSIGN_TOK_RE.match(t)
            if named and _wrapper_base(t, True) == 'env':
                return [(False, False, False)]
            if named and _wrapper_base(t, True) in _ANY_WRAPPERS:
                return [(False, False, _wrapper_base(t, True))]
            return [(False, False, '!' + launched if _takes_detached_value(launched, t) else launched)]
        a = _env_canon_long(t)
        if a.startswith('-') and a not in ('-', '--'):
            return None if split_shaped(t) else [(False, _env_opt_takes_separate_value(a), False)]
        if a in ('-', '--') or _ENV_ASSIGN_TOK_RE.match(t) or _wrapper_base(t, True) == 'env':
            return [(False, False, False)]
        if _wrapper_base(t, True) in _ANY_WRAPPERS:
            return [(False, False, _wrapper_base(t, True))]   # a launcher (`nohup`) may start another env
        return []                       # the utility: env's options end here

    states = {(bool(re.search(r'[<>]$', toks[e])), False, False)}
    for t in toks[e + 1:]:
        nxt = set()
        for redir, value, launched in states:
            readings = [word(t, redir, value, launched)]
            if '<' in t or '>' in t:
                # As a redirection: the word before it is read on, and only a bare
                # operator takes the next word as its target.
                pre, op = re.match(r'([^<>]*)(.*)', t, re.S).groups()
                # The last operator decides (`2>a>` leaves its target to the next word).
                bare = bool(re.search(r'(?:[<>]|[<>]&|>\||<<-)$', op))
                if re.fullmatch(r'\d*|\{\w+\}', pre):
                    readings.append([(redir or bare, value, launched)])
                else:
                    r = word(pre, redir, value, launched)
                    readings.append(None if r is None else [(s or bare, v, l) for s, v, l in r])
            for r in readings:
                if r is None:
                    return True
                nxt.update(r)
        states = nxt
        if not states:
            return False
    return False

def _env_lead(toks, raws=None, listed=False, strings=None):
    """Index of the env that leads `toks`, past assignments and launchers (`command env`,
    `timeout 5 env`, `sudo -u root env`). None when anything else comes first: the word a
    launcher runs is read past its options (#1372), so `timeout 5 env -i env -S …` is
    followed and `timeout 5 printf env …` is not. `listed`: the env whose -S string a chain with a
    _LISTED_WRAPPERS launcher runs (#1544), or None. `strings`: see _listed_command."""
    launcher, i = False, 0
    while i < len(toks):
        t = toks[i]
        # A value, even one naming env (`TOOL=/usr/bin/env`); after a launcher it is
        # that launcher's utility (`nohup X=1 env` runs `X=1`).
        if _ASSIGN_TOK_RE.match(t):
            if launcher:
                return None
            i += 1
            continue
        # A quoted `'if'` is a command name, not a keyword (told only when spelled).
        if not launcher and (raws is None or raws[i] == t) and (t in _CD_LEAD_WORDS or t == '{'
                             or (i and toks[i - 1] in ('time', '-p') and t in ('-p', '--'))):
            i += 1
            continue        # `if env -i env -S …`: a keyword ahead of the command word
        base = _wrapper_base(t, True)
        if listed:
            ran = _listed_command(toks, i, [], raws or toks, strings)
            return ran if ran is not None and _wrapper_base(toks[ran], True) == 'env' else None
        if base == 'env':
            return i
        if base not in _ANY_WRAPPERS:
            return None
        launcher, i = True, _launched_at(toks, i, base)
    return None


# Options of the launchers _DETACHED_VALUE_OPTS leaves out, as the env lead walk reads them:
# (value letters, flag letters, value long names, flag long names). From GNU coreutils
# timeout/nice/stdbuf/time --help, util-linux flock/setsid/ionice(1), BSD/macOS time(1), bash.
_LAUNCHER_OPTS = {
    'timeout': ('sk', 'vfpq', ('--signal', '--kill-after'),
                ('--verbose', '--foreground', '--preserve-status', '--quiet')),
    'flock': ('wE', 'sxeunoF', ('--wait', '--timeout', '--conflict-exit-code', '--start', '--length', '--fd'),
              ('--shared', '--exclusive', '--unlock', '--nb', '--nonblock', '--nonblocking', '--close',
               '--no-fork', '--fcntl', '--verbose')),
    'command': ('', 'p', (), ()),
    'nice': ('n', '+0123456789', ('--adjustment',), ()),   # -N, -+N: the old adjustment
    'stdbuf': ('ioe', '', ('--input', '--output', '--error'), ()),
    # time: GNU, and BSD/macOS -h -l
    'time': ('fo', 'apqvhl', ('--format', '--output'), ('--append', '--portability', '--quiet', '--verbose')),
    'exec': ('a', 'cl', (), ()),
    'setsid': ('', 'cfw', (), ('--ctty', '--fork', '--wait')),
    'ionice': ('cn', 't', ('--class', '--classdata'), ('--ignore',)),
}
# The same for _LISTED_WRAPPERS, which reads gtimeout as timeout. From caffeinate(8), chronic(1),
# unbuffer(1), dbus-run-session(1) and the getopt tables of setpriv, chpst, xvfb-run and systemd-run.
# An option that runs no command (`setpriv --dump`, `systemd-run --shell`) is left out, as unknown.
# eatmydata has none. A table holds the options of every version, so a prefix of several still
# counts: `xvfb-run --auto git commit` is an error on Arch and a commit on Debian, whose only match
# is --auto-servernum. What this version would refuse is an accepted over-block (it runs nothing);
# reading it as no command would hide a commit from the gate on another version.
_LISTED_OPTS = {
    'caffeinate': ('tw', 'dimsu', (), ()),
    'chronic': ('', 'ev', (), ()),
    'unbuffer': ('', 'p', (), ()),
    'setpriv': ('', '', ('--inh-caps', '--ambient-caps', '--bounding-set', '--ruid', '--euid', '--reuid', '--rgid',
                         '--egid', '--regid', '--groups', '--securebits', '--pdeathsig', '--ptracer', '--selinux-label',
                         '--apparmor-profile', '--landlock-access', '--landlock-rule', '--seccomp-filter'),
                ('--nnp', '--no-new-privs', '--clear-groups', '--keep-groups', '--init-groups', '--reset-env')),
    'chpst': ('uUbemdopfcrt/CnlL', 'vVP012', (), ()),
    'xvfb-run': ('efnpsw', 'adl', ('--error-file', '--auth-file', '--server-num', '--xauth-protocol', '--server-args',
                                   '--wait'), ('--auto-servernum', '--auto-display', '--listen-tcp')),
    'dbus-run-session': ('', '', ('--config-file', '--dbus-daemon'), ()),
    'systemd-run': ('HMCupE', 'rdRtTPqvG',
                    ('--host', '--machine', '--capsule', '--unit', '--property', '--description', '--slice',
                     '--expand-environment', '--service-type', '--uid', '--gid', '--nice', '--working-directory',
                     '--root-directory', '--setenv', '--output', '--json', '--job-mode', '--background',
                     '--path-property', '--socket-property', '--timer-property', '--on-active', '--on-boot',
                     '--on-startup', '--on-unit-active', '--on-unit-inactive', '--on-calendar'),
                    ('--no-ask-password', '--user', '--system', '--scope', '--slice-inherit', '--no-block',
                     '--remain-after-exit', '--wait', '--send-sighup', '--same-dir', '--same-root-dir', '--pty', '--tty',
                     '--pty-late', '--pipe', '--quiet', '--verbose', '--collect', '--ignore-failure', '--no-pager',
                     '--on-timezone-change', '--on-clock-change')),
}
# arch(1), macOS: each option is one word (`-arm64` is no cluster). True: takes the next word.
_ARCH_OPTS = dict.fromkeys(('-arch', '-d', '-e'), True)
_ARCH_OPTS.update(dict.fromkeys(('-32', '-64', '-c', '-i386', '-x86_64', '-x86_64h', '-arm64', '-arm64e'), False))
# ...and their options that run no command: `command -v` looks one up, `ionice -p` takes
# process IDs, -h and -V print help or a version.
_LAUNCHER_NO_RUN = {
    'command': ('vV', ()),
    'flock': ('hV', ()),
    'setsid': ('hV', ()),
    'ionice': ('hVpPu', ('--pid', '--pgid', '--uid')),
    'time': ('V', ()),                      # GNU time -V
}


def _launcher_runs_nothing(base, o):
    """True when option word o puts launcher base in a mode that runs no command."""
    letters, longs = _LAUNCHER_NO_RUN.get(base, ('', ()))
    if o.startswith('--'):
        name = o.split('=', 1)[0]
        return len(name) > 2 and any(n.startswith(name) for n in longs)
    vshort = _LAUNCHER_OPTS.get(base, ('',))[0]
    for ch in o[1:]:
        if ch in letters:
            return True
        if ch in vshort:
            return False                    # the rest of the word is a value
    return False


def _launcher_opt_takes(base, o):
    """True when option word o of launcher base takes the next word as its value, False when
    it does not, None when the tables do not know it. A long name may be a unique prefix, as
    getopt_long reads it (#1372)."""
    if base == 'arch':
        return _ARCH_OPTS.get(o)
    if base in _DETACHED_VALUE_OPTS:
        spec, nov = _DETACHED_VALUE_OPTS[base], _NO_VALUE_OPTS.get(base, _NO_OPTS)
        vshort, fshort, vlong, flong = spec[0], nov[0], tuple(spec[1]), tuple(nov[1])
        if base == 'sudo':  # the rest of sudo's options, which the command walk leaves out
            vshort, fshort = vshort | set('CTU'), fshort | set('ABbiNPSs')
            vlong += ('--close-from', '--command-timeout', '--other-user')
            flong += ('--askpass', '--background', '--bell', '--login', '--shell', '--stdin',
                      '--preserve-groups', '--no-update')
    else:
        vshort, fshort, vlong, flong = _LAUNCHER_OPTS.get(base) or _LISTED_OPTS.get(base, ('', '', (), ()))
    if o.startswith('--'):
        if base == 'nice' and o[2:].isdigit():
            return False                # `nice --5`: the old negative adjustment
        name = o.split('=', 1)[0]
        hits = [name] if name in vlong + flong else [n for n in vlong + flong if n.startswith(name)]
        if not hits or len({n in vlong for n in hits}) != 1:
            return None     # no match, or matches that disagree (aliases agree: --nonb)
        return hits[0] in vlong and '=' not in o
    for k, ch in enumerate(o[1:], 1):   # a cluster: its first value letter takes the rest
        if ch in vshort:
            return k == len(o) - 1
        if ch not in fshort:
            return None
    return False


def _launched_at(toks, i, base):
    """Index of the word the launcher `base` at toks[i] runs: past its options, their
    values, and timeout's or flock's operand (#1372). len(toks) when it runs nothing."""
    j, fd = i + 1, False
    while j < len(toks) and _is_option_word(toks[j]):
        o = toks[j]
        if o == '--':
            j += 1
            break
        if _runs_nothing(base, o) or _launcher_runs_nothing(base, o):
            return len(toks)    # `command -v env`, `sudo -l env`: env is looked up, not run
        takes = _launcher_opt_takes(base, o)
        if takes is None:
            return _read_on_to_launcher(toks, j)
        fd = fd or (base == 'flock' and o.split('=', 1)[0] == '--fd')
        j += 2 if takes else 1
    if base in _OPERAND_WRAPPERS and not fd:
        j += 1                          # the duration or the lock file (none with flock --fd)
        if j < len(toks) and toks[j] in ('-c', '--command'):
            return _read_on_to_launcher(toks, j)    # flock runs a shell string
    return j


_SPELLING_RE = re.compile(r"""(?:\\.|'[^']*'|"(?:\\.|[^"\\])*"|[^ \t\n'"\\])+""", re.S)


def _spellings(seg, rest):
    """`rest`, the last words of `seg` as _tokenize gives them, as spelled: with their quotes.
    `rest` itself for a segment with an open quote."""
    words = _SPELLING_RE.findall(seg)
    return words[-len(rest):] if len(words) == len(_tokenize(seg)) else rest


def _time_option(words, i):
    """Whether bash's own `time` at words[i] would run an option as a command (`time -o f
    chronic`): it reads one `-p`, then one `--`, then maybe another `time`. Quoted, or after A=b,
    it is the program, which has options. `time` before A=b, `!` or a group stays a miss (#1544)."""
    if i and _ASSIGN_TOK_RE.match(words[i - 1]):
        return False
    words, i = [words[i].lstrip('({')] + words[i + 1:], 0
    while words[i:i + 1] == ['time']:
        i += 1
        for own in ('-p', '--'):
            i += words[i:i + 1] == [own]
    return ''.join(words[i:i + 1]).lstrip('\'"\\').startswith('-')


def _is_launcher(base):
    return base in _ALL_LAUNCHERS


def _lands_on_target(word, targets, fold, env_too):
    """True when `word`, the command a launcher chain runs, is a target, or env with `env_too`."""
    cw = word.rsplit('/', 1)[-1]
    if _is_target_word(cw.casefold() if fold is True else cw, targets):
        return True
    return env_too and _wrapper_base(cw, True) == 'env'


def _is_launcher_option(base, t):
    if t == '-':
        return base == 'env'
    return bool(base) and _is_option_word(t)


def _listed_opt_takes(base, o):
    """_launcher_opt_takes, but None too for an option _listed_command refuses."""
    if _runs_nothing(base, o) or _launcher_runs_nothing(base, o):
        return None
    if o.startswith('--fd'):
        return None
    if base in _RUNNERS:
        if o == '-h' and base in ('uv', 'npx', 'bundle'):       # help, seen by running each. In a cluster
            return None                                         # it may be a value (`uv run -ph`)
        _subs, vshort, vlong = _RUNNERS[base]
        if o.startswith('--'):
            return o in vlong
        first = next((k for k, ch in enumerate(o) if ch in vshort), 0)
        return first == len(o) - 1          # else the rest of the word is the value, or there is none
    if o.startswith('--') and '=' in o:
        known = _option_known(base, o) or _launcher_opt_takes(base, o.split('=', 1)[0])
        if not known:
            return None                 # a value on a flag (`--verbose=yes`)
    return _launcher_opt_takes(base, o)


_BRACE_ATOM_RE = re.compile(r"""\\.|'[^']*'|"(?:\\.|[^"\\])*"|\$\{[^{}]*\}|.""", re.S)


def _brace_range(body):
    """The words of a `{1..9..2}` or `{a..e}`. Zeros that pad a number are dropped."""
    lo, hi, *step = body.split('..')
    number = bool(_INT_RE.fullmatch(lo))
    a, b = (int(lo), int(hi)) if number else (ord(lo), ord(hi))
    by = abs(int(step[0])) or 1 if step else 1
    if abs(b - a) // by >= 100:
        raise ValueError
    return [str(n) if number else chr(n) for n in (range(a, b + 1, by) if a <= b else range(a, b - 1, -by))]


def _brace_words(atoms):
    """The words bash's brace expansion makes of one word, given and returned as spelled.
    ValueError past 100 words: a hook that times out blocks nothing."""
    for i, a in enumerate(atoms):
        if a != '{':
            continue
        depth, cuts = 1, [i]
        for j in range(i + 1, len(atoms)):
            depth += (atoms[j] == '{') - (atoms[j] == '}')
            if not depth or depth == 1 and atoms[j] == ',':
                cuts.append(j)
            if not depth:
                break
        inner = ''.join(atoms[i + 1:cuts[-1]])
        if depth or len(cuts) == 2 and not _is_brace_sequence(inner):
            continue                        # a literal brace
        made = (_brace_range(inner) if len(cuts) == 2 else
                [w for a, b in zip(cuts, cuts[1:]) for w in _brace_words(atoms[a + 1:b])])
        after = _brace_words(atoms[cuts[-1] + 1:])
        if len(made) * len(after) > 100:
            raise ValueError
        return [''.join(atoms[:i]) + m + w for m in made for w in after]
    return [''.join(atoms)]


def _unbraced(toks, words, i):
    """(index, word, whether a brace made it) for toks[i] and on. Once braces make over 100
    words, that word and the later ones count as one word each, as spelled: over-block kept."""
    room = 100
    for i in range(i, len(toks)):
        made = None
        if room and _brace_expands(_active_spelling(words[i])[0].replace('${', '$')):
            atoms = _BRACE_ATOM_RE.findall(words[i])
            try:
                made = _brace_words(atoms) if len(atoms) < 1000 and atoms.count('{') < 50 else None
            except ValueError:
                pass
            if made is None or len(made) > room:
                made, room = None, 0
            else:
                room -= len(made)
        if made is None:
            yield i, toks[i], False
            continue
        for w in filter(None, made):        # an empty one is no word
            yield i, ''.join(_tokenize(w)) if re.search(r'[\'"\\]', w) else w, True


def _asks_help(base, o, value):
    """`systemd-run --job-mode=help` prints the modes and runs nothing. No other value is checked."""
    return base == 'systemd-run' and value == 'help' and any(
        n.startswith(o) for n in ('--job-mode', '--output', '--json'))


def _listed_command(toks, i, sets, words, strings=None):
    """Index of the command that the launcher at toks[i], and every launcher it runs, ends up
    running, when a _LISTED_WRAPPERS one is among them. Each word counts as one, `$T` included.
    None when there is no such command or launcher, at an option in no table, at a launcher
    or command that a brace made (`gtimeout {5,echo} git commit` runs echo), and at a redirection that is no option's value (a quoted `'>x'` looks the same; real ones
    are dropped in another reading). `arch -d >log git commit` so counts as a commit, as `env -u
    >log git commit` always has: over-block kept, to see `arch -d '>x' git commit`. For `env -S`,
    whose string is the command, the index of env. `sets` collects the NAME=VALUE words the
    launchers put in the environment. `words`: `toks` as spelled. `strings`, a list, collects the one
    that a launcher hands to a shell (`flock /l -c 'git commit'`, #1584), and then there is no command."""
    base, at, seen, value, operand, ended = '', i, False, False, False, False
    last, subs, tools = '', (), False       # a runner's subcommand, then mise's tools up to `--`
    strings = [] if strings is None else strings
    for i, t, made in _unbraced(toks, words, i):
        before, last = last, t
        if _REDIR_RE.match(t) and not value:
            return None
        if value:
            value = False
            if _asks_help(base, before, t):
                return None
            if base == 'arch' and before == '-e':
                sets.append(t)
            opt = before if before.startswith('--') else '-' + before[-1:]      # `npx -yc '…'`
            if opt in _SHELL_STRING_OPTS.get(base, ()):
                strings.append(t)
                return None
        elif not ended and _is_launcher_option(base, t):
            if base == 'env' and (seen or made) and _env_S_payload(t, toks, i) is not None:
                return None if made else at
            ended = t in ('-', '--')
            value = not ended and _listed_opt_takes(base, t)
            if value is None or _asks_help(base, *t.partition('=')[::2]):
                return None
            name, eq, string = t.partition('=')
            if eq and name in _SHELL_STRING_OPTS.get(base, ()):
                strings.append(string)
                return None
        elif subs:
            if made or t not in subs:
                return None                 # `uv add git`
            subs, operand, tools = (), base == 'direnv', base == 'mise'
        elif tools and not ended:
            continue                        # `node@24`
        elif operand:
            operand, ended = False, True    # the duration, the lock file or direnv's directory
            if base == 'flock' and toks[i + 1:i + 2] in (['-c'], ['--command']):
                strings += toks[i + 2:i + 3]
                return None
        elif base and _launcher_assignment(base, t, ended):
            sets.append(t)
            ended = ended or base == 'env'
        else:
            base = _wrapper_base(t, True)
            if made or not _is_launcher(base):
                return i if seen and not made else None
            at, seen = i, seen or base in _LISTED_WRAPPERS
            sets += _ELSEWHERE_SETS.get(base, ())
            base = 'timeout' if base == 'gtimeout' else base
            operand, ended = base in _OPERAND_WRAPPERS, False
            subs, tools = _RUNNERS.get(base, ((),))[0], False
    return None


def _launcher_strings(seg):
    """The strings that a launcher leading `seg` hands to a shell itself: `flock /l -c 'git commit'`,
    `npx -c '…'`, `mise exec -c '…'` (#1584)."""
    if not re.search('flock|npx|mise', seg, re.I):
        return []
    strings, toks = [], _tokenize(seg)
    raws = _raw_tokens(seg)
    toks, raws = _strip_leading_groups(toks, raws if raws is not None and len(raws) == len(toks) else None)
    _env_lead(toks, raws, True, strings)
    return strings


def _is_option_word(w):
    return w.startswith('-') and w != '-'     # a lone `-` is an operand


def _read_on_to_launcher(toks, j):
    # shortcut: an option no table knows (`sudo --bogus 3`) leaves the word the launcher runs
    # unknown, so the words are read on to the next launcher or env: the gate fails closed.
    while j < len(toks) and _wrapper_base(toks[j], True) not in _ANY_WRAPPERS:
        j += 1
    return j


def _env_split_string_payloads(seg):
    r"""Commands packed into an `env -S` / `env --split-string=` argument.

    `env -S "gh pr merge 1"` puts a WHOLE command in one argument, which env then
    splits and executes (verified). Must be read from the RAW tokens: the generic
    wrapper walk in `_command_argv` strips `env`, then consumes the packed string
    as an ordinary option-argument, so the command word inside was never seen at
    all — the argv came back empty and the segment was skipped (fail-OPEN).

    Nested `-S` is real (`env -S '-Sprintf ok'` → ok): the -S string is re-split
    and walked as env argv again, and after -S the remaining words are the
    utility's arguments (`env -Sgit merge topic` → `git merge topic`). The same
    ownership walk drives both the outer scan and that insertion.
    """
    toks = _tokenize(seg)
    raws = _raw_tokens(seg)
    # The shell takes its unquoted redirections out of argv before env sees it, so
    # `env 2>/dev/null -i env -S …` walks as `env -i env -S …` (#1340). The raw
    # spelling tells `'>x'` (an argument) from `>x` and `2>"log"`; -S payloads are
    # never touched. Without a raw spelling (`2>"a b"` splits apart in raw mode) a
    # quoted `'>x'` cannot be told from a redirection: both readings are walked.
    have_raws = raws is not None and len(raws) == len(toks)
    spell = raws if have_raws else toks
    def span(op):
        # A bare operator (`>`, `2>&`, `<<<`) takes the next word as its target; the
        # last operator in a word decides (`2>a>` leaves the next word as its target);
        # an escaped one is part of the target (`>build\>`, #1372).
        # Without a raw spelling the backslashes are already halved: parity says nothing.
        esc = r'(?<!\\)(?:\\\\)*' if have_raws else ''
        bare = re.search(esc + r'(?:[<>]|[<>]&|>\||<<-)$', op)
        return 2 if bare and i + 1 < len(toks) else 1
    kt, kr, i = [], [], 0
    while i < len(toks):
        if _REDIR_RE.match(spell[i]):    # the operator itself unquoted
            i += span(spell[i])         # `2>'&'` is a file named &, not a dup
            continue
        # One attached to a word (`-i>log`, `env>log`) leaves the word. An all-digit
        # or {name} prefix makes the whole word a redirection.
        # A quoted part may come first (`e"nv">log` leaves `env`).
        m = re.match(r'((?:[^<>\'"\\$`]|\'[^\']*\'|"[^"\\$`]*")+)([<>].*)$',
                     raws[i]) if have_raws else None
        if m:
            if not re.match(r'(\d+|\{\w+\})$', m.group(1)):
                kt.append(re.sub(r'\'([^\']*)\'|"([^"]*)"', lambda q: q.group(1) or q.group(2) or '',
                                 m.group(1)))
                kr.append(m.group(1))
            i += span(m.group(2))
            continue
        kt.append(toks[i])
        kr.append(raws[i] if have_raws else None)
        i += 1
    readings = [(kt, kr if have_raws else None)]
    if not have_raws and kt != toks:
        readings.append((toks, None))
    out = []
    for toks, raws in readings:
        # `env` need not be token zero: `command env -S …`, `X=1 env -S …`,
        # `/usr/bin/env -S …` all reach it behind launcher prefixes, and anchoring on
        # token zero missed every one of them (fail-OPEN, verified). Scan from the
        # first `env` token instead; a stray later `env` argument only over-scans.
        # The first exact `env` as before, plus the first one in any case: the one the
        # lower-case spelling reads (ENV is env, #1257). Every re-cased env as a start
        # over-read beyond that, and each start's payload held the later ones, so the
        # work grew as C(n, 6) and a long run outlasted the hook timeout (Codex, #1332).
        first = next((k for k, t in enumerate(toks) if t.rsplit('/', 1)[-1] == 'env'), None)
        first_any = next((k for k, t in enumerate(toks) if _wrapper_base(t, True) == 'env'), None)
        # The env that leads the segment is the one launched; only its walk follows a
        # nested env (#1340). A later env token may be an operand, and following it
        # would invent a payload (`env --version env env -S`). It is a start too: an
        # earlier assignment value can spell env (`TOOL=/usr/bin/env command env -S …`).
        lead = _env_lead(toks, raws)
        visited = set()
        starts = {k for k in (first, first_any, lead) if k is not None}
        for start in sorted(starts):
            # A start whose first word an earlier walk already read as a new item would
            # repeat that walk exactly: skipped, so a run of `-u ENV` pairs stays linear.
            if start + 1 in visited:
                continue
            out += [c for c in _env_commands_from_opt_argv(toks, _depth=0, raws=raws,
                                                           start=start + 1, visited=visited,
                                                           follow=start == lead)
                    if c not in out]
    # Neither reading is exact when a quoted redirection-like word and a redirection
    # both lose their spelling: a split option either reading misses is refused.
    if not have_raws and not out and any(c in t for t in toks for c in '<>'):
        # The command word must be env or a launcher (`printf x env ...` passes env as
        # data); after a launcher its operands are skipped up to the env it runs.
        # shortcut: the launcher's own utility is not identified, so `timeout 5 printf x env
        # --format=$FMT` is refused too; that only over-blocks (tracked in #1372).
        e, target, launched = None, False, False
        for k, t in enumerate(toks):
            pre, op = re.match(r'([^<>]*)(.*)', t, re.S).groups()
            b = _wrapper_base(pre, True)
            if launched:
                if b == 'env' and not _ASSIGN_TOK_RE.match(t):
                    e = k
                    break
                continue
            if target:
                target = False
                if b == 'env':
                    e = k               # `X='>' env` may have been a quoted value
                    break
                continue
            if op and (re.fullmatch(r'\d*|\{\w+\}', pre) or _ASSIGN_TOK_RE.match(pre)):
                target = bool(re.search(r'(?:[<>]|[<>]&|>\||<<-)$', op))
                continue                # a redirection (or assignment) ahead of the command
            if (_ASSIGN_TOK_RE.match(t) or t in _CD_LEAD_WORDS or t in ('{', '(')
                    or (k and toks[k - 1] in ('time', '-p') and t in ('-p', '--'))):
                continue                # `if env ...`: a keyword ahead of the command word
            if b == 'env':
                e = k
                break
            if b not in _ANY_WRAPPERS:
                break
            launched = True
        if e is not None and _env_fallback_has_split(toks, e):
            out.extend(_env_commands_from_S_insertion(['git', 'merge', REF_OP_UNRESOLVABLE], 0))
    for toks, raws in readings:         # after the refusal above, which #1544 must not lift
        lead = _env_lead(toks, raws, True)
        if lead is not None:
            out += [c for c in _env_commands_from_opt_argv(toks, _depth=0, raws=raws, start=lead + 1,
                                                           visited=set(), follow=True) if c not in out]
    return out


# Chars that would re-split / re-parse a rejoined -S argv word. Empty and
# IFS whitespace (SP/TAB/LF plus CR/FF/VT from env -S escapes) keep
# multi-word `-c` scripts and escape-restored operands as one token
# (#838 CR-rejoin HIGH); `;|&<>` keep separator-bearing values intact;
# `"\'\\` keep literal quotes/backslashes from becoming shell syntax on
# the next parse (#838 quote-char HIGH); `*?[]{}` keep literal glob/brace
# values from looking like expansions on the next parse (#838 glob-brace
# HIGH). `$` / `` ` `` are intentionally absent — those expansions must
# stay visible for the IFS refuse path (#838 PR / metachar HIGH);
# `${` / `$(` / `$*` may contain `{}`/`*` from this set, so
# `_env_S_token_needs_quote` carves those out.
_ENV_S_REJOIN_QUOTE_CHARS = frozenset(' \t\n\r\f\v;|&<>"\'\\*?[]{}')
# When a token already carries `$` / backtick, glob/brace chars may be part
# of the expansion spelling (`${CFG}`, `$*`) and must stay bare.
_ENV_S_REJOIN_EXPANSION_OK_CHARS = frozenset('*?[]{}')


# env(1) -S IFS whitespace escapes (man env). OUTSIDE single quotes, other
# escapes stay as `\` + follower pairs for `_tokenize` so `\'` cannot open
# quote state (#838). INSIDE single quotes env recognizes only `\'` and `\\`
# — "the sequences for <single-quote> and backslash are the only sequences
# which are recognized inside of a single-quoted string" (man env) — and both
# yield a LITERAL character, so they go through `_ENV_S_EMBED_SQ` instead
# (#838 sq-escape HIGH).
_ENV_S_IFS_ESC = {
    'f': '\f', 'n': '\n', 'r': '\r', 't': '\t', 'v': '\v',
}
# Unquoted escape-produced IFS whitespace must stay inside the argv word
# (env embeds the character; only literal input whitespace splits). shlex
# would re-split a real tab, so map through PUA placeholders absent from the
# payload and restore only those inserted this pass (#838 env-S tab / PUA).
_ENV_S_EMBED_ESC = {
    'f': '\uf000', 'n': '\uf001', 'r': '\uf002', 't': '\uf003', 'v': '\uf004',
}
# `\'` / `\\` inside an env -S single-quoted string decode to a literal `'` /
# `\`. Emitting them verbatim is what let `env -S "git -c 'x.y=\' branch '
# merge feature -m \'"` hide a merge: the pre-pass closed quote state on the
# escaped apostrophe, so shlex tokenized `x.y=\` + `branch` instead of env's
# real `x.y=' branch ` + `merge`. Route both through the same collision-free
# placeholder allocator so the literal survives tokenization without ever
# being quote syntax (#838 sq-escape HIGH).
_ENV_S_EMBED_SQ = {"'": '\uf005', '\\': '\uf006'}


def _env_S_embed_placeholder_map(payload):
    """Map each escape to a placeholder absent from `payload`.

    Keyed by IFS-escape letter (`f`/`n`/`r`/`t`/`v`) and, for the two escapes
    env honours inside single quotes, by the literal character itself
    (`'` / `\\`; #838 sq-escape HIGH).

    Preferred U+F000–U+F004 are used when free; otherwise the next free code
    point from BMP Private Use (U+E000–U+F8FF) then a Supplementary Private
    Use Area-A window. Never reuse an occupied preferred — that would rewrite
    literal user PUAs on restore (#838 exhausted-PUA HIGH). Returns ``None``
    when no free placeholder remains (callers fail closed).
    """
    occupied = set(payload)
    embed = {}
    # Overflow scan after preferred miss: full BMP PUA, then SPUA-A sample.
    overflow = (
        (0xE000, 0xF8FF),
        (0xF0000, 0xF00FF),
    )
    range_i = 0
    next_cp = overflow[0][0]

    def _take_free(preferred):
        nonlocal range_i, next_cp
        if preferred not in occupied:
            return preferred
        while range_i < len(overflow):
            lo, hi = overflow[range_i]
            if next_cp < lo:
                next_cp = lo
            while next_cp <= hi:
                ch = chr(next_cp)
                next_cp += 1
                if ch not in occupied:
                    return ch
            range_i += 1
            if range_i < len(overflow):
                next_cp = overflow[range_i][0]
        return None

    for esc in ('f', 'n', 'r', 't', 'v'):
        ph = _take_free(_ENV_S_EMBED_ESC[esc])
        if ph is None:
            return None
        embed[esc] = ph
        occupied.add(ph)
    for esc in ("'", '\\'):
        ph = _take_free(_ENV_S_EMBED_SQ[esc])
        if ph is None:
            return None
        embed[esc] = ph
        occupied.add(ph)
    return embed


def _env_S_restore_embedded_ws(tok, inserted_restore):
    """Restore only placeholders this expand pass inserted — never literal PUAs."""
    for ph, ch in inserted_restore.items():
        if ph in tok:
            tok = tok.replace(ph, ch)
    return tok


def _env_S_expand_underscore_seps(payload):
    """Apply env(1) -S backslash escapes before shell tokenization.

    Unquoted `\\_` is a word separator; inside double quotes it is a blank.
    Inside single quotes env recognizes only `\\'` and `\\\\` (man env); both
    decode to a LITERAL character that must NOT close quote state or reach
    shlex as syntax, so they route through collision-free placeholders and are
    restored after tokenization (#838 sq-escape HIGH). Every other byte inside
    single quotes is copied unchanged. An odd run of
    backslashes ending in `_` consumes one `\\_` as the separator/blank and
    leaves the remaining backslashes for `_tokenize` — do not pre-halve pairs
    (that double-decodes with shlex). An even run leaves every `\\` and the
    literal `_` for tokenize.

    IFS whitespace escapes (`\\t`, `\\n`, …) decode the same odd/even way.
    Inside double quotes the real character is emitted (quotes keep it in the
    word). Unquoted IFS whitespace escapes use placeholders so tokenize does
    not treat them as separators — env embeds them (#838 env-S tab HIGH).
    Placeholders are chosen absent from `payload`; only those inserted this
    pass are restored (#838 literal PUA HIGH). Exhaustion never reuses an
    occupied preferred — callers see ``(None, None)`` and fail closed
    (#838 exhausted-PUA HIGH).
    A non-IFS backslash outside single quotes still consumes the next
    character as a pair so `\\'` cannot open single-quote state and hide a
    later `\\_` (#838 env-sep commit FAIL).

    Returns ``(expanded, inserted_restore)`` where ``inserted_restore`` maps
    each placeholder character actually appended to its real IFS character,
    or ``(None, None)`` when no collision-free placeholder map exists.
    """
    embed_esc = _env_S_embed_placeholder_map(payload)
    if embed_esc is None:
        return None, None
    inserted_restore = {}
    out = []
    i, n = 0, len(payload)
    quote = None
    while i < n:
        c = payload[i]
        if quote == "'":
            # env honours only `\'` and `\\` here (man env). Both produce a
            # literal character: emitting the pair verbatim let the `'` close
            # quote state and re-tokenize the rest of the payload, hiding a
            # merge. Placeholder now, restored after tokenize (#838 sq-escape).
            if c == '\\' and i + 1 < n and payload[i + 1] in ("'", '\\'):
                real = payload[i + 1]
                ph = embed_esc[real]
                out.append(ph)
                inserted_restore[ph] = real
                i += 2
                continue
            out.append(c)
            if c == "'":
                quote = None
            i += 1
            continue
        if quote is None and c == "'":
            quote = "'"
            out.append(c)
            i += 1
            continue
        if c == '"':
            quote = None if quote == '"' else '"'
            out.append(c)
            i += 1
            continue
        if c == '\\':
            j = i
            while j < n and payload[j] == '\\':
                j += 1
            if j < n and payload[j] == '_':
                bs = j - i
                if bs % 2 == 1:
                    out.append('\\' * (bs - 1))
                    out.append(' ')
                else:
                    out.append('\\' * bs)
                    out.append('_')
                i = j + 1
                continue
            if j < n and payload[j] == 'c' and quote is None:
                # `\c` — ignore the rest of the string (not valid inside dq).
                bs = j - i
                if bs % 2 == 1:
                    out.append('\\' * (bs - 1))
                    break
                out.append('\\' * bs)
                out.append('c')
                i = j + 1
                continue
            if j < n and payload[j] in _ENV_S_IFS_ESC:
                bs = j - i
                esc = payload[j]
                if bs % 2 == 1:
                    out.append('\\' * (bs - 1))
                    if quote is None:
                        ph = embed_esc[esc]
                        out.append(ph)
                        inserted_restore[ph] = _ENV_S_IFS_ESC[esc]
                    else:
                        out.append(_ENV_S_IFS_ESC[esc])
                else:
                    out.append('\\' * bs)
                    out.append(esc)
                i = j + 1
                continue
            # Non-IFS escape: keep `\` + follower for tokenize; advance as a
            # pair so the follower is not re-read as quote punctuation.
            out.append('\\')
            if i + 1 < n:
                out.append(payload[i + 1])
                i += 2
            else:
                i += 1
            continue
        out.append(c)
        i += 1
    return ''.join(out), inserted_restore


def _env_S_tokenize(payload):
    """Tokenize an `env -S` payload the way env(1) splits it (#838 env-sep).

    Returns ``None`` when placeholders cannot be allocated without colliding
    with the payload — callers must fail closed (#838 exhausted-PUA HIGH).
    """
    if _drop[0] == 7:           # env drops the backslash of a `\$` in double quotes too (#1532)
        payload = _dollar_escapes_dropped(_released(payload))
    expanded, inserted = _env_S_expand_underscore_seps(payload)
    if expanded is None:
        return None
    toks = _tokenize(expanded)
    return [_env_S_restore_embedded_ws(t, inserted) for t in toks]


def _raw_has_expandable_dollar(raw):
    """True when bash expands `$` / `` ` `` in `raw` (unquoted or double-quoted).

    Distinct from `_active_spelling`'s `active` string, which only emits unquoted
    characters — so `"$CFG"` looks inert there while the shell still expands it.
    Single-quoted / ANSI-C / escaped dollars stay False (#838 PR outer-quote).
    """
    if raw is None:
        return True
    i, n, quote = 0, len(raw), None
    while i < n:
        c = raw[i]
        if quote != "'" and c == '\\':
            i += 2
            continue
        if quote is None and c == '$' and i + 1 < n and raw[i + 1] in '\'"':
            quote = "$'" if raw[i + 1] == "'" else '"'
            i += 2
            continue
        if quote is None and c in '\'"':
            quote = c
            i += 1
            continue
        if quote is not None and c == quote[-1]:
            quote = None
            i += 1
            continue
        if quote not in ("'", "$'") and c in '`$':
            return True
        i += 1
    return False


def _env_S_operand_raw(a, k, raws):
    """Outer-shell raw spelling of the -S / --split-string operand at index `k`."""
    if raws is None:
        return None
    if a.startswith('--split-string='):
        return raws[k] if k < len(raws) else None
    if a == '--split-string' or _env_opt_takes_separate_value(a):
        return raws[k + 1] if k + 1 < len(raws) else None
    return raws[k] if k < len(raws) else None


def _outer_value_expand_flags(raw):
    """Decode an outer-shell argv spelling into `(value_text, expand_flags)`.

    `expand_flags[i]` is True when `value_text[i]` is a `$` / backtick the outer
    shell would still expand. Opening/closing quotes are omitted from the value
    the same way bash builds the argv word; a `'` inside `"…"` is literal data
    and does not protect `$`. Escaped `$` / `` ` `` stay False
    (#838 ws-live / live-outer).

    Inside double quotes bash only consumes `\\` before `$` `` ` `` `"` `\\` or
    newline; a backslash before an ordinary character is preserved (`\\a` stays
    `\\a`). Dropping those ordinary backslashes breaks attached `-S` payload
    alignment (`text.endswith(payload)`), shifting live flags off `$CFG`
    (#838 timeout-bs / dq-backslash HIGH).
    """
    if raw is None:
        return None, None
    chars, flags = [], []
    i, n, quote = 0, len(raw), None
    while i < n:
        c = raw[i]
        if c == '\\' and quote != "'":
            if i + 1 >= n:
                break
            nxt = raw[i + 1]
            # Double-quoted: only $ ` " \ newline are special escapes.
            if quote == '"' and nxt not in '$`"\\\n':
                chars.append('\\')
                flags.append(False)
                chars.append(nxt)
                flags.append(False)
                i += 2
                continue
            if quote == '"' and nxt == '\n':
                # Line continuation — both characters disappear.
                i += 2
                continue
            chars.append(nxt)
            flags.append(False)
            i += 2
            continue
        if quote is None and c == '$' and i + 1 < n and raw[i + 1] in '\'"':
            quote = "$'" if raw[i + 1] == "'" else '"'
            i += 2
            continue
        if quote is None and c in '\'"':
            quote = c
            i += 1
            continue
        if quote == '"' and c == '"':
            quote = None
            i += 1
            continue
        if quote == "'" and c == "'":
            quote = None
            i += 1
            continue
        if quote == "$'" and c == "'":
            quote = None
            i += 1
            continue
        # Inside `"…"`, `'` is literal — `$` after it remains expandable.
        live = quote not in ("'", "$'") and c in '`$'
        chars.append(c)
        flags.append(live)
        i += 1
    return ''.join(chars), flags


def _outer_token_live_flags(outer_raw, payload=None):
    """Per-token live `$` / backtick flags for a decoded outer-shell argv spelling.

    Decode + tokenize once so callers can reuse by index. Payload-wide
    `live_outer` is wrong: an unrelated later `$TAIL` must not make a
    quoted-literal `$CFG` look live (#838 live-outer HIGH). Matching by token
    index keeps `\\$CFG` vs `$CFG` aligned. Built once per `_env_S_ins_raws`
    so re-decode/re-tokenize is not O(n²) (#838 outer-live-quad MEDIUM).

    When `payload` is the extracted -S / --split-string body (including a
    leading-whitespace attached form like `-S git …`), strip the attached
    option prefix from decoded text+flags first so flag indices match the
    insertion argv — not an outer tokenisation that still contains `-S`
    (#838 S-ws-nested / attached whitespace HIGH).
    """
    if outer_raw is None:
        return None
    text, flags = _outer_value_expand_flags(outer_raw)
    if not text or not flags:
        return None
    if payload is not None and text.endswith(payload):
        start = len(text) - len(payload)
        if start:
            text = text[start:]
            flags = flags[start:]
    dec_toks = _tokenize(text)
    if not dec_toks:
        return None
    dec_raws = _raw_tokens(text)
    out = []
    pos = 0
    for ti, dt in enumerate(dec_toks):
        while pos < len(text) and text[pos] in ' \t\n':
            pos += 1
        span = None
        if dec_raws is not None and ti < len(dec_raws):
            cand = dec_raws[ti]
            if text.startswith(cand, pos):
                span = cand
        if span is None:
            if text.startswith(dt, pos):
                span = dt
            else:
                found = text.find(dt, pos)
                if found < 0:
                    # Truncate: remaining tokens treated non-live.
                    out.extend([False] * (len(dec_toks) - ti))
                    return out
                pos = found
                span = dt
        end = pos + len(span)
        live = False
        for i in range(pos, min(end, len(flags))):
            if flags[i] and text[i] in '`$':
                live = True
                break
        out.append(live)
        pos = end
    return out


def _env_S_token_outer_live(outer_raw, payload, tok, local_raw, index, toks, local,
                            outer_live_flags=None):
    """True when THIS token's `$` / backtick is live in `outer_raw` or local raw.

    Prefer a precomputed `outer_live_flags` list from `_outer_token_live_flags`
    (one decode/tokenize per -S operand). Falls back to building that list when
    called standalone.
    """
    if local_raw is not None and _raw_has_expandable_dollar(local_raw):
        return True
    if outer_raw is None or ('$' not in tok and '`' not in tok):
        return False
    flags = outer_live_flags
    if flags is None:
        flags = _outer_token_live_flags(outer_raw, payload)
    if not flags or index >= len(flags):
        return False
    return flags[index]


def _env_tok_is_pure_expansion_seq(tok):
    """True when decoded `tok` is only `$` / `${}` / `$(` / backtick expansions."""
    if not tok:
        return True
    n = len(tok)
    i = 0
    while i < n:
        c = tok[i]
        if c == '`':
            j = i + 1
            while j < n and tok[j] != '`':
                j += 1
            if j >= n or '`' in tok[i + 1:j]:
                return False
            i = j + 1
            continue
        if c != '$' or i + 1 >= n:
            return False
        # ${...}
        if tok[i + 1] == '{':
            depth, j = 1, i + 2
            while j < n and depth:
                ch = tok[j]
                if ch == '{':
                    depth += 1
                elif ch == '}':
                    depth -= 1
                j += 1
            if depth != 0:
                return False
            i = j
            continue
        # $(...)
        if tok[i + 1] == '(':
            depth, j = 1, i + 2
            while j < n and depth:
                ch = tok[j]
                if ch == '(':
                    depth += 1
                elif ch == ')':
                    depth -= 1
                j += 1
            if depth != 0:
                return False
            i = j
            continue
        # $Name / $1 / $*, $@, $#, ...
        if tok[i + 1].isalpha() or tok[i + 1] == '_':
            j = i + 2
            while j < n and (tok[j].isalnum() or tok[j] == '_'):
                j += 1
            i = j
            continue
        # Explicit digits: `in '...0-9...'` is membership, not a range, so $1..$8 were missed.
        if tok[i + 1] in '*@#?$!-0123456789':
            i += 2
            continue
        return False
    return True


def _env_raw_keeps_word_if_expansions_empty(raw):
    """True when quote/literal residue keeps an argv word after expansions empty.

    Bare `${DIR}` is removed from argv; `${DIR}""` / `""${DIR}` leave an empty
    directory operand because the empty quotes keep the word (#838 empty-quote
    provenance MEDIUM). Any quote character or unquoted literal has the same
    keep effect as a non-empty prefix/suffix.
    """
    if not raw:
        return False
    if '"' in raw or "'" in raw:
        return True
    # No quotes — any non-expansion literal keeps the word (x${DIR}, ${DIR}x).
    return not _env_tok_is_pure_expansion_seq(raw)


def _env_expansion_may_vanish(tok, raw=None):
    """True when `tok` is solely expansion(s) env may delete if empty/unset.

    Bare `${DIR}` / `$DIR` disappears from argv; adjacent `${DIR}${OTHER}`
    (or `$DIR$OTHER`) also vanishes when every piece is empty/unset.
    `x.y=${CFG}` / `x${DIR}` keep a literal and stay one word under env -S
    (#838 empty-DIR / adjacent-vanishing vs env-expand). Empty quotes in the
    raw spelling (`${DIR}""`, `""${DIR}`) also keep the word — consult `raw`
    so decoded-token collapse does not lose that provenance (#838 empty-quote).
    """
    if not _env_tok_is_pure_expansion_seq(tok):
        return False
    if raw is not None and _env_raw_keeps_word_if_expansions_empty(raw):
        return False
    return True


def _env_S_decode_raw_piece(piece):
    """Decode one posix=False piece to a single word (possibly ''); None if not."""
    dec = _tokenize(piece)
    if dec is None or len(dec) != 1:
        return None
    return dec[0]


def _env_S_local_raws(payload, toks):
    """posix=False spellings aligned 1:1 with `toks`, merging empty-quote joins.

    Leading `\"\"${DIR}` is two posix=False tokens but one posix word; merge
    adjacent raw pieces until each matches a decoded tok so empty-quote
    provenance reaches the vanishing check (#838 empty-quote MEDIUM).

    Alignment walks each raw piece at most once and never re-tokenizes a
    growing accumulator — mismatch fails closed in linear time (#838
    quadratic-raws MEDIUM).
    """
    if toks is None:
        return None
    local = _raw_tokens(payload)
    if local is not None and len(local) == len(toks):
        return local
    try:
        raw = shlex.split(payload, posix=False)
    except ValueError:
        return None
    if not toks:
        return [] if not raw else None
    out = []
    ri = 0
    nr = len(raw)
    for t in toks:
        if ri >= nr:
            return None
        acc_raw = raw[ri]
        acc_dec = _env_S_decode_raw_piece(raw[ri])
        if acc_dec is None:
            return None
        ri += 1
        # Merge while the decoded join is a proper prefix of `t` (empty
        # quotes contribute ''). Any non-prefix mismatch fails immediately
        # — do not keep appending/re-tokenizing the rest of `raw`.
        while acc_dec != t:
            if not t.startswith(acc_dec):
                return None
            if ri >= nr:
                return None
            nxt = _env_S_decode_raw_piece(raw[ri])
            if nxt is None:
                return None
            acc_raw += raw[ri]
            acc_dec += nxt
            ri += 1
        out.append(acc_raw)
    if ri != nr:
        return None
    return out


def _env_S_live_ifs_raw(tok, local_raw=None):
    """Spelling that keeps a live -S `$` / backtick visible to IFS refuse.

    Decoded tokens from `"x.y='$CFG'"` still contain quote characters that were
    literal data inside a double-quoted region; `_c_operand_may_ifs_split` then
    treats the dollar as protected while outer/env still expands it into the
    -S string (#838 env-quote-dash / quote-protection HIGH).
    """
    if _c_operand_may_ifs_split(tok):
        return tok
    if local_raw is not None and _c_operand_may_ifs_split(local_raw):
        return local_raw
    if '$' in tok or '`' in tok:
        return tok.replace("'", '').replace('"', '')
    return tok


def _env_S_reparse_payload_indexes(toks):
    """Indexes of argv words another env -S will re-tokenize (not final argv).

    Env expands `${VAR}` atomically only at the final utility argv boundary.
    A payload string consumed by a nested `-S` is re-split after that expansion
    (`CFG='ok merge'` → `env -S 'env -S "git -c x.y=${CFG} branch"'`; #838
    nested-S / env-expand HIGH). Wrappers between outer and inner `-S` may take
    several options/operands (`timeout -s TERM 5`); find nested `env` in the
    prefix before any git *command* word — same before-git rule as
    `_env_argv_may_ifs_split` / env-operand / `_nonassign_git_idx` — rather
    than skipping one token (#838 timeout-wrapper-S HIGH). A git-shaped value
    of `-u`/`-C`/… is an operand, not the command (`env -u git …`; #838
    env-u-git-operand HIGH). Shell `-c` / `bash -c` script bodies are also
    re-parsed after env expands into them — mark those indexes too so
    quoting does not hide the inner git command (#838 shell-c / PR HIGH).
    Reuses `_env_S_payload` / `_interpreter_name` / `_is_c_option`.
    """
    idxs = set()
    if not toks:
        return idxs

    seen = set()    # option positions already scanned: again would mark the same words

    def scan_env_opts(start):
        k = start
        skip_value = False
        while k < len(toks):
            a = _env_canon_long(toks[k])
            if skip_value:
                skip_value = False
                k += 1
                continue
            if k in seen:
                return k
            seen.add(k)
            if a == '--':
                return k + 1
            if a == '-':
                k += 1
                continue
            if not a.startswith('-'):
                return k
            payload = _env_S_payload(a, toks, k)
            if payload is not None:
                if a == '--split-string' or _env_opt_takes_separate_value(a):
                    if k + 1 < len(toks):
                        idxs.add(k + 1)
                    k += 2
                else:
                    # Attached `-S…` / `--split-string=…` — payload in token k.
                    idxs.add(k)
                    k += 1
                continue
            if _env_opt_takes_separate_value(a):
                skip_value = True
            k += 1
        return len(toks)

    k = 0
    if toks[0].startswith('-') and toks[0] not in ('-', '--'):
        k = scan_env_opts(0)
    # Nested env may sit behind wrapper options/operands (`timeout -s TERM 5
    # env -S …`) or env value operands (`env -u git env -S …`). Scan every env
    # launcher before a real git command word; skip env option values so
    # `-u git` does not truncate the scan (#838 env-u-git-operand); do not
    # treat `git … -- env …` path operands as launchers (#838 env-operand).
    i = k
    skip_value = False
    while i < len(toks):
        t = toks[i]
        if skip_value:
            skip_value = False
            i += 1
            continue
        if _ASSIGN_TOK_RE.match(t) or _ENV_ASSIGN_TOK_RE.match(t):
            i += 1
            continue
        if _is_exe(t, 'git'):
            break
        if _is_exe(t, 'env'):
            scan_env_opts(i + 1)
            # Advance past this env's options (same ownership as
            # `_nonassign_git_idx`) so `-u git` is not a command word.
            i += 1
            while i < len(toks):
                a = _env_canon_long(toks[i])
                if skip_value:
                    skip_value = False
                    i += 1
                    continue
                if a == '--':
                    i += 1
                    break
                if a == '-':
                    i += 1
                    continue
                if a.startswith('-') and a not in ('-', '--'):
                    if _env_S_payload(a, toks, i) is not None:
                        if (a == '--split-string'
                                or _env_opt_takes_separate_value(a)):
                            i += 2
                        else:
                            i += 1
                        break
                    if _env_opt_takes_separate_value(a):
                        skip_value = True
                    i += 1
                    continue
                break
            continue
        i += 1
    # `bash -c '<script>'` / `sh -c …`: the script argv is re-parsed by the
    # interpreter after env's `${VAR}` substitution into that word (#838
    # shell-c HIGH). Same non-final boundary as nested `-S`.
    for i, t in enumerate(toks):
        if _interpreter_name(t) is None:
            continue
        for j in range(i + 1, len(toks)):
            if _is_c_option(toks[j]):
                idxs.update(range(j + 1, len(toks)))
                break
        break    # a later interpreter's script starts no earlier than this one's
    return idxs


def _env_S_ins_raws(payload, outer_raw=None):
    """Per-token raws for a -S-inserted argv, preserving outer-shell expansions.

    Re-lexing only the decoded `payload` drops enclosing double quotes, so
    `env -S "git -c 'x.y=$CFG' branch"` looks single-quote-literal while the
    outer shell still expands `$CFG` into the string env -S parses (#838 PR
    outer-quote HIGH). Double-quoted payload tokens (`\"x.y=$CFG\"`) still have
    expandable `$` in their local raw, but `_active_spelling` omits
    double-quoted dollars from `active`, so rejoin would re-hide them — expose
    those bare too (#838 dq-S HIGH). Track outer expandability PER TOKEN so an
    unrelated later `$TAIL` cannot strip literal provenance from `$CFG`
    (#838 live-outer HIGH). Outer decode/tokenize runs once for the operand
    (#838 outer-live-quad MEDIUM), aligned to the extracted payload so an
    attached `-S …` prefix (including leading whitespace) cannot shift flag
    indices (#838 S-ws-nested HIGH).     Proven-inert outer (wholly single-quoted)
    means env itself expands `${VAR}` at the *final* argv boundary — keep
    double-quoted expansions quote-protected (one word, including empty) so
    shell-IFS refuse does not false-block (#838 env-expand / quoted-empty),
    but leave unquoted expansions live so a vanishing empty `${DIR}` on a
    Git-global operand cannot hide a merge (#838 empty-DIR HIGH). Tokens that
    are themselves a nested `-S` payload are re-parsed after that expansion,
    so keep `$` visible through the nested walk (#838 nested-S HIGH). Shell
    `-c` script indexes are marked the same way (#838 shell-c HIGH).
    Split-string tokenization uses `_env_S_tokenize` so unquoted `\\_` remains
    a separator (#838 env-sep).
    """
    toks = _env_S_tokenize(payload)
    if toks is None:
        return None
    local = _env_S_local_raws(payload, toks)
    # Proven inert outer (e.g. wholly single-quoted -S operand) → keep local
    # when aligned; if payload raws cannot be rebuilt (space-in-quotes debris),
    # synthesize quoted spellings so nested assignment `$` stays literal
    # (#838 S-ws-nested nested-env allow). Double-quoted env expansions at the
    # final argv boundary stay one word (including empty) — preserve that
    # quoting so shell-IFS refuse does not false-block (#838 env-expand /
    # quoted-empty). Unquoted `$` / `${}` on a final Git-global or wrapper
    # operand can vanish when unset/empty (`env -S 'git -C ${DIR} …'` →
    # `git -C branch …`); leave those live so the operand scan fails closed
    # (#838 empty-DIR HIGH). Empty quotes adjacent to that expansion
    # (`${DIR}""`, `""${DIR}`) keep the word — vanishing consults raw
    # provenance (#838 empty-quote MEDIUM). Nested `-S` payload words are
    # not final — leave their expansions visible (#838 nested-S HIGH).
    if outer_raw is not None and not _raw_has_expandable_dollar(outer_raw):
        reparse = _env_S_reparse_payload_indexes(toks)
        if local is not None:
            out = []
            for i, (t, r) in enumerate(zip(toks, local)):
                if ('$' in t or '`' in t) and (
                        _raw_has_expandable_dollar(r) or r == t):
                    if (i in reparse
                            or (_c_operand_may_ifs_split(r)
                                and _env_expansion_may_vanish(t, r))
                            or _attached_global_value_may_vanish(t, r)):
                        # Nested reparse, or unquoted whole-word expansion
                        # that may vanish as a valued operand (#838 empty-DIR),
                        # or an ATTACHED value that may vanish and hand the
                        # next word to `-C` (#838 attached-empty HIGH). The
                        # last test sits outside the IFS conjunction on
                        # purpose: `-C"${DIR}"` cannot word-split, so an OR
                        # nested inside would never be reached.
                        out.append(_env_S_live_ifs_raw(t, r))
                    else:
                        # Double-quoted / mixed literal+expand / empty-quote
                        # keepers — quote so rejoin keeps one argv word
                        # (#838 env-expand / quoted-empty / empty-quote).
                        out.append(shlex.quote(t))
                else:
                    out.append(r)
            return out
        if not toks:
            return None
        out = []
        for i, t in enumerate(toks):
            if ('$' in t or '`' in t) and (
                    i in reparse or _env_expansion_may_vanish(t)
                    or _attached_global_value_may_vanish(t)):
                # No aligned local raws — cannot prove quote protection for
                # a vanishing whole-word or attached value; fail closed.
                out.append(_env_S_live_ifs_raw(t))
            else:
                out.append(shlex.quote(t))
        return out
    if local is None:
        return None
    outer_live = (_outer_token_live_flags(outer_raw, payload)
                  if outer_raw is not None else None)
    out = []
    for i, (t, r) in enumerate(zip(toks, local)):
        if '$' not in t and '`' not in t:
            out.append(r)
            continue
        if _env_S_token_outer_live(outer_raw, payload, t, r, i, toks, local,
                                   outer_live_flags=outer_live):
            out.append(_env_S_live_ifs_raw(t, r))
        else:
            out.append(r)
    return out


def _env_S_token_has_live_expansion(tok, raw=None):
    """True when rejoin must keep `$` / backtick visible for the IFS refuse path."""
    if '$' not in tok and '`' not in tok:
        return False
    if raw is None:
        return True
    if _raw_has_expandable_dollar(raw):
        return True
    active, _multi, _cmdsub = _active_spelling(raw)
    if active is not None and ('$' in active or '`' in active):
        return True
    # Bare inserted spelling (ins_raws exposed the decoded token).
    return raw == tok


def _env_S_dq_keep_expand(tok):
    """Double-quote a token for boundaries without single-quote-hiding `$` / `` ` ``.

    `shlex.quote` uses single quotes and clears expansion provenance on the
    rejoined string (#838 ws-live HIGH). Escape only `\\` and `"` so the
    wrapper stays intact; leave `$` / backticks expandable. The IFS refuse
    path also consults pre-rejoin raws via `_git_pre_subcmd_may_ifs_split`.
    """
    return '"' + tok.replace('\\', '\\\\').replace('"', '\\"') + '"'


def _env_S_token_needs_quote(tok, raw=None):
    """True when a tokenized -S argv word must be re-quoted on rejoin.

    `raw` is the posix=False spelling aligned with `tok` when available. A
    quoted literal `$` / backtick (`'x.y=$CFG'`) must be re-quoted; a truly
    active `$CFG` / `${CFG}` must stay bare for the IFS refuse path
    (#838 quoted-dollar HIGH). Whitespace-bearing live expansions still need
    boundary quoting — via `_env_S_dq_keep_expand`, not `shlex.quote`
    (#838 ws-live HIGH).
    """
    if tok == '':
        return True
    if '$' in tok or '`' in tok:
        if _env_S_token_has_live_expansion(tok, raw):
            dangerous = (_ENV_S_REJOIN_QUOTE_CHARS
                         - _ENV_S_REJOIN_EXPANSION_OK_CHARS)
            return any(c in tok for c in dangerous)
        active, _multi, _cmdsub = _active_spelling(raw)
        # Quoted literal expansion chars → active spelling has none.
        # No raw → assume active (leave bare; fail toward IFS refuse).
        if (active is not None
                and '$' not in active
                and '`' not in active):
            return True
        dangerous = _ENV_S_REJOIN_QUOTE_CHARS - _ENV_S_REJOIN_EXPANSION_OK_CHARS
        return any(c in tok for c in dangerous)
    if not any(c in tok for c in _ENV_S_REJOIN_QUOTE_CHARS):
        return False
    return True


def _env_S_rejoin(toks, raws=None):
    """Rejoin tokenized env -S argv for downstream scans.

    Quote empty / IFS-whitespace / separator / quote / backslash / glob /
    brace tokens so `bash -c 'git merge topic'`, `git -c 'x.y=;' merge`,
    `X='"' … merge`, and literal `x.y=*` / `x.y={a,b}` keep their
    boundaries. Requote tokens whose `$` / backtick was quoted in the
    original -S payload (`'x.y=$CFG'`). Leave truly unquoted `$CFG` /
    `${CFG}` bare so the IFS refuse still sees them. Live expansions that
    still need boundary quoting use double quotes so the expansion flag is
    not cleared (#838 ws-live). Do not use `shlex.join` (quotes `$CFG`) or
    bare space-join (drops `-c` script quotes); #838 cycle-E / PR / metachar
    / quote-char / glob-brace / quoted-dollar / ws-live.
    """
    if _drop[0] == 7:           # env's words are literal: what the shell expands is read as written
        return ' '.join(map(shlex.quote, toks))
    parts = []
    for i, t in enumerate(toks):
        raw = raws[i] if raws is not None and i < len(raws) else None
        if not _env_S_token_needs_quote(t, raw):
            parts.append(t)
        elif _env_S_token_has_live_expansion(t, raw):
            # Prefer expansion-visible raw when `_env_S_ins_raws` stripped
            # quotes that env already pierced inside a -S word (shell `-c`
            # script bodies / nested `-S`; #838 shell-c HIGH).
            body = t
            if (raw is not None
                    and ('$' in raw or '`' in raw)
                    and _env_S_token_has_live_expansion(raw)):
                body = raw
            parts.append(_env_S_dq_keep_expand(body))
        else:
            parts.append(shlex.quote(t))
    return ' '.join(parts)


def _env_commands_from_opt_argv(toks, _depth=0, raws=None, start=0, visited=None,
                                follow=False):
    """Walk tokens as env(1) options; return command strings produced by -S.

    Depth-bounded to match `_all_chunks`. After a -S value is consumed, env
    treats the rest of argv as that command's arguments (verified), so this
    walk returns rather than continuing to scan later tokens as env options.
    Non-S options (`-u`, `-i`, …) are skipped with the shared ownership walk;
    a trailing utility after those options is still the -S-inserted command
    (`env -S '-u X git merge topic'`). `raws` carries quote provenance for
    `_env_S_rejoin` when aligned with `toks`.

    With `follow`, a nested env launched as the utility walks on (#1340); the
    caller sets it only for the env that leads its segment.
    """
    if _depth >= 6 or not toks:
        return []
    out = []
    skip_value = False
    k = start    # toks and raws stay whole; `start` is where the options begin (#1257)
    scope = {}   # assignments hopped over on the way to a nested env, name -> index (#1340)
    for _hop in range(7):
        runs_utility = True
        while k < len(toks):
            a = _env_canon_long(toks[k])
            if skip_value:
                skip_value = False
                k += 1
                continue
            if visited is not None:
                visited.add(k)      # read as a new item: a walk starting here is this one
            if a == '--':
                k += 1
                break
            # Standalone `-` clears the environment; keep scanning options /
            # assignments after it (`env -S '- GIT_DIR=$D git …'`; #838 env-dash).
            if a == '-':
                scope.clear()
                k += 1
                continue
            if not a.startswith('-'):
                break
            # Attached / separate / long -S all share one insertion path: extract the
            # payload string via `_env_S_payload`, then split-string tokenize it the
            # same way env(1) does before walking nested options (`-S"-u X git …"`
            # must match `-S "-u X git …"`). Never insert the raw attached blob as a
            # single argv word — that skipped ownership and missed the utility.
            if scope:
                # A later env's -i / -u takes the hopped-over assignments away again.
                _env_scope_after(a, toks[k + 1] if k + 1 < len(toks) else None, scope)
            payload = _env_S_payload(a, toks, k)
            if payload is not None:
                if a == '--split-string' or _env_opt_takes_separate_value(a):
                    rest = list(toks[k + 2:])
                    rest_raws = (list(raws[k + 2:])
                                 if raws is not None else None)
                else:
                    rest = list(toks[k + 1:])
                    rest_raws = (list(raws[k + 1:])
                                 if raws is not None else None)
                inserted_base = _env_S_tokenize(payload)
                if inserted_base is None:
                    # No collision-free embed placeholders — refuse rather than
                    # rewrite literal PUAs (#838 exhausted-PUA HIGH).
                    out.extend(_env_commands_from_S_insertion(
                        ['git', 'merge', REF_OP_UNRESOLVABLE], _depth))
                    return out
                inserted = inserted_base + rest
                # Outer-shell spelling of the -S operand carries quote context that
                # `_raw_tokens(payload)` alone drops (#838 PR outer-quote HIGH).
                ins_raws = _env_S_ins_raws(payload, _env_S_operand_raw(a, k, raws))
                if ins_raws is not None and rest_raws is not None:
                    combined_raws = list(ins_raws) + rest_raws
                elif ins_raws is not None and not rest:
                    combined_raws = list(ins_raws)
                else:
                    combined_raws = None
                cmds = _env_commands_from_S_insertion(inserted, _depth, raws=combined_raws)
                # So do the payload's own leading options (`-S '-u GIT_DIR git …'`), the
                # words after it (`-S '-u' GIT_DIR`) and a -S nested in it.
                opts, p, nest = list(inserted), 0, 0
                while scope and p < len(opts) and (
                        opts[p].startswith('-') or _wrapper_base(opts[p], True) == 'env'
                        or _ENV_ASSIGN_TOK_RE.match(opts[p])):
                    if not opts[p].startswith('-') and _ENV_ASSIGN_TOK_RE.match(opts[p]):
                        # Assignments end the options; read on only into an env after them.
                        # Options come first: `--unset=GIT_DIR` is one, not an assignment (#1372).
                        q = p
                        while q < len(opts) and _ENV_ASSIGN_TOK_RE.match(opts[q]):
                            q += 1
                        if q >= len(opts) or _wrapper_base(opts[q], True) != 'env':
                            break
                        p = q
                    t = _env_canon_long(opts[p])
                    if t == '--':
                        # Options end; read on only into an env after the assignments.
                        q = p + 1
                        while q < len(opts) and _ENV_ASSIGN_TOK_RE.match(opts[q]):
                            q += 1
                        if q >= len(opts) or _wrapper_base(opts[q], True) != 'env':
                            break
                        p = q
                        continue
                    if not t.startswith('-'):     # an env the payload launches reads on
                        p += 1
                        continue
                    if t == '-':
                        scope.clear()
                        p += 1
                        continue
                    _env_scope_after(t, opts[p + 1] if p + 1 < len(opts) else None, scope)
                    step = 2 if t == '--split-string' or _env_opt_takes_separate_value(t) else 1
                    sub = _env_S_payload(t, opts, p)
                    if sub is not None and nest < 6:
                        opts, p, nest = (_env_S_tokenize(sub) or []) + opts[p + step:], 0, nest + 1
                        continue
                    p += step
                if scope:
                    # They still apply to the payload (`env GIT_DIR=… env -S 'git merge'`).
                    idx = sorted(scope.values())
                    pre = _env_S_rejoin([toks[x] for x in idx],
                                        [raws[x] for x in idx] if raws is not None else None)
                    cmds = [pre + ' ' + c for c in cmds]
                out.extend(cmds)
                return out
            if a == '--split-string':
                # Operand missing: nothing to insert.
                return out
            if _env_opt_exits(a):
                runs_utility = False
            if _env_opt_takes_separate_value(a):
                skip_value = True
                k += 1
                continue
            k += 1
        # A nested env launched as this one's utility walks its own options, so
        # `env -i env -S …` reads as `env -S …` does (#1340). Its assignments come
        # first. One pass over the tokens, 6 hops at most.
        j = k
        while j < len(toks) and _ENV_ASSIGN_TOK_RE.match(toks[j]):
            j += 1
        e = j
        if j < len(toks) and _wrapper_base(toks[j], True) in _ANY_WRAPPERS - {'env'}:
            # A launcher between them (`env timeout 5 env -S …`) runs the next env (#1390).
            # shortcut: its options and operands are skipped up to that env without its
            # arity, so `env timeout 5 printf x env -S …` reads printf's data as launched;
            # that only over-blocks. Model each launcher's operands if it proves common.
            # A launcher option's own value (`sudo -p env`, `sudo -p -u env`) is not the
            # env it runs (#1272 tables).
            lb, e, owed = _wrapper_base(toks[j], True), len(toks), False
            for x in range(j + 1, len(toks)):
                if owed:
                    owed = False
                elif toks[x][:1] != '-' and _wrapper_base(toks[x], True) == 'env' and not _ASSIGN_TOK_RE.match(toks[x]):
                    e = x
                    break
                else:
                    if toks[x][:1] != '-' and not _ASSIGN_TOK_RE.match(toks[x]) and _wrapper_base(toks[x], True) in _ANY_WRAPPERS:
                        lb = _wrapper_base(toks[x], True)   # each launcher reads its own options
                    owed = _takes_detached_value(lb, toks[x])
        if not (follow and runs_utility) or e >= len(toks) or _wrapper_base(toks[e], True) != 'env':
            break
        def _bare(x):
            # The unquoted, unescaped part of a word (`lock\$HOME`, `"$T"` keep none); a
            # quoted `"$@"`, `"${@}"`, `"${a[@]}"` or any indirect `"${!x}"` (x may name @)
            # is still several words (`"${L:-a@b}"` is one).
            if raws is None or re.search(r'\$@|\$\{(?:@|!|[A-Za-z_]\w*\[@\])', raws[x]):
                return toks[x] if raws is None else '$@'
            return _QUOTED_RE.sub('', raws[x])
        if any(re.search(r'\$[A-Za-z_0-9{(@*]|`', _bare(x)) or _word_may_split(_bare(x))
               for x in range(j + 1, e)):
            # A word that may expand ahead of that env can change what it reads
            # (`nice -$X env -S …`): refused, never read as the launcher's data. The env's
            # own payload is still read on, so the commit and PR scanners see it too.
            out.extend(_env_commands_from_S_insertion(['git', 'merge', REF_OP_UNRESOLVABLE], _depth))
        if _hop == 6:
            # Deeper than the walk follows: a -S in a later env's options is refused,
            # never missed. The utility's own arguments are not env's.
            # A launcher further on can hide another env from the chain check (#1390):
            # any later env whose own options split is refused too (data only over-blocks).
            # One linear pass: a launcher there plus any split-shaped word is refused.
            rest = toks[e:]
            if _env_chain_has_split(toks, e) or (
                    any(_wrapper_base(t, True) in _ANY_WRAPPERS - {'env'} for t in rest)
                    and any(re.match(r'-[^-=]*S', t) or (len(t.split('=', 1)[0]) > 2 and
                            '--split-string'.startswith(t.split('=', 1)[0])) for t in rest)):
                out.extend(_env_commands_from_S_insertion(
                    ['git', 'merge', REF_OP_UNRESOLVABLE], _depth))
            return out
        # Only names the shell reads as an assignment are carried: env also takes
        # `app.mode=dev`, which prefixed to the payload would become its command word.
        scope.update((toks[x].split('=', 1)[0], x) for x in range(k, j)
                     if re.match(r'[A-Za-z_][A-Za-z0-9_]*=', toks[x]))
        k = e + 1
        skip_value = False
    # Trailing utility belongs to an -S insertion (`env -S '-u X git merge'`),
    # not to the outer `env` argv (`env git merge` must stay a non-S miss).
    if _depth > 0 and k < len(toks):
        sub_raws = raws[k:] if raws is not None else None
        out.append(_env_S_rejoin(toks[k:], sub_raws))
    return out


def _env_commands_from_S_insertion(toks, _depth, raws=None):
    """Process argv inserted by env -S (may begin with further env options)."""
    if not toks:
        return []
    if toks[0].startswith('-') and toks[0] not in ('-', '--'):
        return _env_commands_from_opt_argv(toks, _depth + 1, raws=raws)
    # Shared `_env_S_rejoin`: keep multi-word `-c` scripts quoted, leave
    # unquoted `$CFG` visible for the expansion/IFS refuse (#838 cycle-E/PR).
    return [_env_S_rejoin(toks, raws)]


def _env_S_payload(a, toks, k):
    """The command string packed into an `env` split-string option `a` at index
    `k`, or None when `a` is not such an option (or its payload is absent). Forms:
    `--split-string=<cmd>`, a short cluster whose first value-taking letter is S
    (`-S<cmd>` / `-iS<cmd>` attached, or `-S` / `-iS` with the next token), and
    `--split-string <cmd>`. Uses the same ownership walk as
    `_env_opt_takes_separate_value` — an earlier `-u`/`-C`/… owns later letters
    as data, so `-u"S…"` is not split-string.

    Callers that need full env -S argv insertion (nested -S, trailing utility
    args) must use `_env_commands_from_opt_argv` / `_env_split_string_payloads`.
    """
    if a.startswith('--split-string='):
        return a.split('=', 1)[1]
    idx = _env_first_value_opt_index(a)
    if idx is not None and a[1 + idx] == 'S':
        attached = a[2 + idx:]
        if attached:
            return attached
        return toks[k + 1] if k + 1 < len(toks) else None
    if a == '--split-string' and k + 1 < len(toks):
        return toks[k + 1]
    return None


def _norm_cmd_word(tok):
    """The command word reduced to a basename, with a leading `$` dropped."""
    return tok.lstrip('$').rsplit('/', 1)[-1]


def _interpreter_name(tok):
    """The interpreter this token may name, or None. Canonical, never the token.

    Canonical because the caller puts the result in argv[0] and the payload
    reader re-tests membership literally, so the token's own spelling would fail
    the very test that selected it.

    THREE ways to qualify, and the third is the one that terminates:

      bash                 named outright
      /bin/ba?h            a GLOB reaching the real binary - the literal names
                           are matched against the token read as a pattern
      b$'a'sh, $'ba\\u0073h'  UNREADABLE - shlex hands back `b$ash` and
                           `$ba\\u0073h`, and bash runs both as bash

    The third case is deliberately NOT decoded. Decoding means enumerating how a
    name can be spelled - `$'...'` concatenation, `\\x`, `\\0`, `\\u`, `\\U`, the
    next one after that - which is the ladder this file exists to stop climbing.
    So a command word this scan cannot READ is treated as possibly-an-interpreter
    instead, the same inversion careful-guard applies at command position: an
    unreadable command word is refused rather than guessed.

    The stand-in name is `sh` because _interpreter_payloads is shell-AGNOSTIC -
    it returns the whole tail after the first `c`-cluster precisely so it never
    has to model per-shell option arity - so which shell it is does not change
    what gets scanned.
    """
    name = _norm_cmd_word(tok)
    if name in _INTERPRETERS:
        return name
    if any(ch in name for ch in '*?['):
        # A `[` after the last `]` never closes, so it is literal and no interpreter
        # matches. fnmatch would look for its `]` again from every `[` (#1493).
        try:
            # In a fixed order, as set order follows the hash seed (#1491); `sh` first, the
            # stricter reading, when the glob can name it.
            for i in _INTERPRETER_ORDER if name.rfind('[') <= name.rfind(']') else ():
                if fnmatch.fnmatchcase(i, name):
                    return i
        except re.error:
            # Python < 3.12 rejects a reversed range like `[i-5]`; it matches
            # nothing, so fall through to the refusal below (#1512).
            pass
        # fnmatch is not bash: it has no POSIX bracket CLASSES, so
        # `/bin/ba[[:alpha:]]h` expands to /bin/bash for the shell and to
        # nothing here. Teaching it the class grammar is the ladder one more
        # time, so an unresolved GLOB is refused exactly like an unreadable
        # word - it might name a shell, and this scan cannot say it does not.
        return 'sh'
    if _unreadable_word(tok):
        return 'sh'                     # unreadable - refuse, do not decode
    return None


def _unreadable_word(tok):
    """True iff this command word cannot be resolved statically.

    Brace expansion belongs here with the substitutions and globs: bash expands
    `ba{s..s}h` to `bash` and runs it (verified), and no reading of the literal
    token says so. Left out of the first cut, which is exactly the shape the
    refusal exists to cover -- a name this scan cannot READ is refused, not
    guessed. Deciding whether a brace really expands (a `,` or `..` inside, and
    unquoted -- provenance shlex has already dropped) is the grammar this file
    stopped enumerating, so PRESENCE of a brace is enough.

    Parens are here for extglob, whose `+(`/`@(`/`!(` prefixes carry neither `*`
    nor `?`: with the option set, `/bin/@(ba)sh` expands to /bin/bash and runs
    (verified under `bash -O extglob`). Listing the five prefixes would be the
    ladder again -- and whether extglob is even ENABLED is runtime state this
    scan cannot see -- so the paren itself is the signal.

    OPENERS only, which is why `]` was never in this set either. A lone CLOSER
    is what a tear LEAVES: shlex splits `X=${foo:-a b}` into `X=${foo:-a` / `b}`
    and `X=$(printf x y)` into `X=$(printf` / `x` / `y)`, so reading `b}`/`y)`
    as unreadable command words made the debris its own stand-in shell and any
    later `-c` its option -- `X=$(printf x y) echo -c 'git commit'` then blocked
    a commit bash never runs. An expansion that really names a command carries
    its opener; debris carries only the tail.
    """
    return '$' in tok or '`' in tok or any(c in tok for c in '*?[{(')


def _torn_assignment(toks, upto=None):
    """True iff a token read as an assignment opens something it does not close.

    ONE token, no span. `X=$(printf` carries an opener with no closer, so the
    walk that consumed it as a complete assignment cannot have found the real
    command word - whatever it landed on next is debris. Deliberately blind to
    WHERE the value ends: computing that is the delimiter grammar this file
    stopped enumerating, and the answer here only decides whether to look again.

    `upto` bounds the scan to the PREFIX the walk actually crossed. Scanning the
    whole segment read ARGUMENTS as assignments, so
    `printf '%s\n' 'X=$(x)' bash -c 'git commit'` tripped the fallback and the
    gate blocked a commit that printf only PRINTS (verified: it prints). Over-
    firing is the safe direction for an advisory warning but NOT here - these
    payloads also feed three fail-CLOSED gates, where a false positive is a
    stalled session. Debris can only appear at or before the token the walk
    stopped on, so bounding there loses no real tear.
    """
    for tok in toks[:upto]:
        if not _ASSIGN_TOK_RE.match(tok) and not _ENV_ASSIGN_TOK_RE.match(tok):
            continue
        value = tok.partition('=')[2]
        # PRESENCE, not balance. Counting delimiters was the last piece of
        # grammar left in here and it failed the same way everything else did:
        # shlex removes quote provenance, so a QUOTED literal closer cancels a
        # live opener and the counts balance on a token that is still torn.
        # `X=$(printf")" x y) bash -c ...` arrives as `X=$(printf)` - balanced,
        # apparently complete, and bash runs the payload behind it (verified).
        #
        # So the question is weakened until it cannot be wrong: does this value
        # contain substitution syntax AT ALL? If it does, the walk may have been
        # torn, and looking again is cheap. This can only over-fire, and
        # over-firing costs one extra scan of a segment.
        # Process substitution belongs with the rest: `X=<(printf x y)` tears the
        # same way and bash runs the command behind it (verified). It carries no
        # `$`, so the substitution list had to name it.
        if any(o in value for o in ('$(', '${', '$[', '`', '<(', '>(')):
            return True
    return False


# The scope value the DIRECT-route torn recovery reports instead of a derived
# directory. Non-empty and non-absolute, which is what resolve-repo-dir.sh needs
# to reach `block-unresolvable`; the leading `?` also fails gate_classify_target
# outright, so both of that resolver's rejection paths agree. It is deliberately
# NOT a directory: recovery knows a command is hidden, never where it would run,
# and an empty value here would ANCHOR the cwd repo and approve it (verified) --
# the one way this recovery could fail OPEN.
_TORN_SCOPE = '?torn-assignment'


def _torn_direct_hits(seg, target, argv, fold=False):
    """Yield every `target` token in a segment whose walk hit a torn assignment.

    The DIRECT-route companion to the fallback in _shell_payloads: same trigger
    (`_torn_assignment`), same any-position scan, same refusal to rebuild the
    span. Yields `(toks, index)` per candidate for the caller to read a
    subcommand from, and simply stops iterating when there is no tear -- so an
    untorn segment costs one `_torn_assignment` scan and nothing else.

    `argv` is the caller's ALREADY-COMPUTED `_command_argv(seg, target)`. It is
    a parameter rather than a second call because both callers have it in hand
    and this runs on every git/gh segment, the overwhelming majority of which
    are untorn: recomputing it duplicated the command-word walk on the hot path.

    What makes this safe to add where the pinned note below once said it was
    not: it never derives scope. The blocker was that closing the direct route
    means synthesizing an argv for a scanner that reads `target_dir`, `-C`
    authority and cd trust from argv POSITION -- positions the debris does not
    have. So recovery reports `_TORN_SCOPE` instead of guessing, and the three
    fail-CLOSED gates stall on an unresolvable repo rather than acting on a
    fabricated one.

    Gated more narrowly than the nested route's three disjuncts: ONLY a real
    tear recovers here. A walk that merely landed on some other readable name is
    an ordinary different command, not debris, and recovering there would read
    every argument as a command word.

    EVERY occurrence is yielded, and the caller must try them all. Stopping at
    the first was a verified fail-OPEN: in `X=$(printf git x) git commit -m x`
    the torn VALUE contributes its own `git` token ahead of the real one, so the
    first hit reads `x)` as the subcommand and the scan gives up while bash goes
    on to run the commit (verified: the commit lands). The same shape hides
    `gh pr merge` behind `X=$(printf gh x)`.
    """
    toks = toks_once(seg)
    # By ARITHMETIC, for the reason spelled out at the _shell_payloads gate: argv
    # is a SUFFIX of this same list, so the difference is the command word's
    # index even when the walk dropped leading group punctuation. Searching by
    # value instead matched an earlier equal token and scanned a prefix too short
    # to contain the tear -- the fail-OPEN that bound exists to avoid.
    upto = (len(toks) - len(argv) + 1) if argv else None
    if not _torn_assignment(toks, upto):
        return
    # Basename-matched via _is_exe, so `/usr/bin/git commit` behind a tear is not
    # a hole. Position is irrelevant to the SCAN by design: the debris destroyed
    # argv positions, so it asks only whether the executable appears at all and
    # lets the caller read the subcommand.
    cands = [k for k, tok in enumerate(toks) if _is_exe(tok, target, fold)]
    # NO EXEMPTION HERE, and the attempt to build one is worth recording so it is
    # not retried. #634 review flagged that `_torn_assignment` is presence-based,
    # so an INTACT `TAG=$(git describe) git commit` trips it and stalls. The fix
    # tried was: if every occurrence of the target is the index the walk stopped
    # at, the tear hid nothing, so trust the walk. Its premise -- "the walk's
    # landing IS the executed command word" -- is false exactly when the landing
    # is itself inside the substitution, and four separate shapes were verified
    # to defeat it, each reporting the cd's scope for a commit that runs
    # elsewhere:
    #     X=$(printf git commit x) $G -C /x commit        (dynamic command word)
    #     X=$(printf git commit x) bash -c "git -C /x …"  (interpreter payload)
    #     X=$(printf git commit x) true; git -C /x commit (real command later)
    #     X=$(printf")" git commit x) true                (forged in-token close)
    # Guarding each -- staticness, then _shell_payloads, then in-token balance --
    # closed them one at a time while the next kept arriving, which is the
    # per-case table #587 exists to stop building. Deciding whether the landing
    # sits inside the substitution IS the boundary problem, and the boundary is
    # forgeable through a quoted closer (this file reverted that scanner after
    # five verified bypasses). So the rule stays uniform: a tear means the scope
    # is unknowable, full stop.
    #
    # That is correct, and it is a safety GAIN rather than an over-block: the
    # whole `VAR=$(<multi-word git/gh cmd>) git commit` family was a silent
    # fail-OPEN on main (verified against the pre-#593 path -- every one of
    # `$(git describe --tags)`, `$(git rev-parse HEAD)`, `$(git config
    # user.name)`, `<(git rev-parse HEAD)`, `$( git describe )` and even
    # `$( date )` returned NOT-DETECTED, so the commit ran unseen by all three
    # gates). This is the #593 bug itself, not collateral damage from fixing it.
    # It now reports DETECTED with an unresolvable scope, so the gate stalls.
    #
    # Escapes for the stall, verified clean: SPLIT the segment
    # (`H=$(git rev-parse HEAD); git commit`) so the assignment is its own
    # statement. Quoting alone does NOT help -- `H="$(git rev-parse HEAD)"`
    # collapses to one token but still carries `$(`, which is all
    # `_torn_assignment` looks at.
    for k in cands:
        yield toks, k


def toks_once(seg, _cache={}):  # noqa: B006 - deliberate per-scan memo, see below
    """_tokenize(seg) memoised for the length of one scan.

    The any-position walk below asks for the same token list repeatedly; the
    quadratic suffix-rebuild it replaces measured 4.58s on a 2,400-token
    segment, past the guard 3s alarm, and re-lexing per token would restore it.
    """
    got = _cache.get(seg)
    if got is None:
        if len(_cache) > 256:
            _cache.clear()
        try:
            got = _tokenize(seg)
        except Exception:               # noqa: BLE001 - fail CLOSED, never []
            # An empty list would gate the any-position scan OFF for this
            # segment, hiding a payload behind it. _tokenize already handles
            # ValueError internally; this only covers an unexpected failure,
            # so degrade to the same quote-stripping split _tokenize itself
            # falls back to rather than silently disabling the scan.
            got = [t.strip('\047\042') for t in seg.split()]
        _cache[seg] = got
    return got

def _quoted_literal(raw):
    """True iff this RAW spelling wraps the whole token in one pair of quotes.

    Both quote styles count: bash performs pathname expansion on neither, so the
    glob characters inside are literal filename characters either way. `None`
    (raw stream unavailable or unaligned -- see _raw_tokens) is False, which is
    the fail-CLOSED answer.
    """
    return (raw is not None and len(raw) > 1
            and raw[0] == raw[-1] and raw[0] in '\047\042'
            and raw[0] not in raw[1:-1])


def _fallback_interpreter_name(tok, raw=None):
    """`_interpreter_name` for the any-position scan, with ONE narrowing: a
    glob-shaped word that did NOT resolve to a real interpreter is not the `sh`
    stand-in (#589).

    That is the whole of #589. `_interpreter_name` fnmatches a glob-shaped token
    against `_INTERPRETERS` first, so `/bin/ba?h` and `'./b*sh'` still resolve to
    `bash` and stay fail-CLOSED; only the fall-through — a word that matches no
    interpreter at all, like `'*.py'` — stops being promoted.

    QUOTED ONLY, which is the load-bearing half and why `raw` is threaded in.
    shlex strips quotes, so `tok` alone cannot tell `'*.py'` (data: bash performs
    no pathname expansion inside quotes, so it can only name a file literally
    called `*.py`) from `./*.py` (a real glob, which expands to whatever is on
    disk). Narrowing on `tok` alone therefore suppressed the UNQUOTED form too —
    and `X=$(printf x y) ./*.py -c 'git commit -m x'` runs bash whenever the
    glob catches a shell, e.g. a `shell.py` symlink. That is a bypass, not the
    documented literal-file exclusion. `_raw_tokens` carries the spelling
    verbatim; an unavailable or unaligned raw stream makes `_quoted_literal`
    False, so the narrowing simply does not apply — fail CLOSED.

    The test is RESOLUTION, not the returned name. `name == 'sh'` cannot express
    it: `_interpreter_name` answers `sh` both for the stand-in it invents when a
    glob reaches nothing AND for a glob that genuinely resolves to the real
    `sh` -- `/bin/?h` fnmatches `sh`, so comparing names suppressed a shell that
    actually runs, and `/bin/?h -c 'git commit -m x'` went undetected. Asking
    whether the returned interpreter itself still matches the pattern separates
    them: a resolved glob matches (`bash` vs `ba?h`, `sh` vs `?h`), the stand-in
    does not (`sh` vs `*.py`).

    The whole rule rests on "fnmatch found nothing, so bash finds nothing", and
    that premise holds for ONLY `*` and `?` on a plain word. Every construct
    where the two disagree is excluded rather than modelled, because modelling
    them is the ladder this file exists to stop climbing:

      [        no POSIX bracket CLASSES in fnmatch, so `/bin/ba[[:alpha:]]h`
               expands to /bin/bash for the shell and to nothing here
      $ `      an expansion resolves BEFORE globbing; `b$a*sh` may reach bash
      { (      brace expansion and extglob, per _unreadable_word
      \\        an escape fnmatch does not honour the way the shell does

    Case is handled rather than excluded: the resolution test lowercases both
    sides, because `bash -O nocaseglob` expands `/bin/B?SH` to /bin/bash while
    `fnmatchcase` refuses it — suppressing on that non-match was a bypass. Any
    interpreter the pattern could reach in ANY case blocks the narrowing, which
    is the fail-CLOSED direction. This honours the `return 'sh'` refusal
    `_interpreter_name` documents instead of undoing it.

    Narrowed to words whose ONLY unreadable feature is the glob. `_unreadable_word`
    is true for `$`, a backtick, a brace and a paren as well, so gating on it
    wholesale would have disabled this rule entirely -- every glob is unreadable
    by that test. Requiring the absence of the others keeps `b$a*sh` a
    fail-CLOSED stand-in: the shell expands `$a` before globbing and may well
    reach `bash`, so it is not an unresolved glob literal. #589 is about glob
    literals; it does not re-open the unreadable-word hole.
    """
    name = _interpreter_name(tok)
    if name is None and tok != tok.casefold():
        import shell_lex
        tok = shell_lex._fold(tok)   # APFS runs BASH as bash (#1247)
        name = _interpreter_name(tok)
    word = _norm_cmd_word(tok)
    if name is None:
        return name
    if not _quoted_literal(raw):
        # Unquoted `./*.py` really globs and reaches a shell when expansion catches one.
        return name
    if word in _INTERPRETERS:
        # A literal interpreter name is not a glob.
        return name
    if not re.search(r'[*?]', word):
        # Only `*` and `?` are where fnmatch and bash agree.
        return name
    if re.search(r'[\[$`{(\\]', tok):
        # fnmatch has no POSIX bracket classes; `$`, backtick, brace, paren, and
        # backslash all resolve before globbing.
        return name
    if any(fnmatch.fnmatchcase(i.lower(), word.lower()) for i in _INTERPRETERS):
        # A resolving glob still names a shell; `bash -O nocaseglob` expands `/bin/B?SH`.
        return name
    return None


def _dollar_escapes_dropped(seg):
    r"""seg without the backslash bash drops before a `$` or a backtick in double quotes. shlex keeps
    it, so the program of `bash -c "\$(git commit)"` read as text that runs nothing (#1523)."""
    if '\\$' not in seg and '\\`' not in seg:
        return seg
    return _QUOTED_RE.sub(lambda quoted: quoted[0] if quoted[0][0] != '"' else re.sub(
        r'\\(.)', lambda pair: pair[1] if pair[1] in '$`' else pair[0], quoted[0]), seg)


@_memo_list
def _shell_payloads(cmd):
    """Strings an interpreter/eval will itself execute — `bash -c '<s>'`,
    `sh -c '<s>'`, `eval '<s>' '<t>'`, etc. — for recursive scanning."""
    import shell_lex
    out = []
    for _op, seg in split_segments(cmd):
        out.extend(_env_split_string_payloads(_dollar_escapes_dropped(seg) if _drop[0] == 7 else seg))
        seg = _dollar_escapes_dropped(seg)
        out.extend(_launcher_strings(seg))
        # TWO readings of the launcher run, for the reason _consumer_words
        # spells out above: wrapper-option arity is genuinely ambiguous
        # statically. `env -i bash -c '<s>'` has a NO-ARG option, while
        # `env -u FOO bash -c '<s>'` has a value-taking one, and a single
        # reading must guess. The '' reading guesses "takes a value", so on
        # `env -i bash -c ...` it consumed `bash` as the argument of `-i`,
        # argv[0] became `-c`, no interpreter was recognised, and the payload
        # was never extracted at all -- so `env -i bash -c 'rm -rf /etc'`
        # scanned as if it contained no rm. That is fail-OPEN, and it is what
        # the `target` parameter of _command_argv exists to prevent: naming the
        # interpreters protects them from being swallowed by a preceding
        # option. Read BOTH ways and union the results, which is fail-CLOSED:
        # one reading always lands on the real interpreter.
        # Duplicates are possible when the two readings agree; they are deduped
        # only to avoid rescanning the same string, never for correctness --
        # _all_chunks already documents that an over-count merely blocks while
        # an under-count is a bypass.
        seen = set()
        _first_reading = _command_argv(seg, '')
        readings = [_first_reading,
                    # #641: the operand walk belongs on THIS reading too, or a
                    # wrapper sitting OUTSIDE the interpreter hides the payload:
                    # `timeout 5 bash -c "git commit"` stopped the walk on `5`,
                    # argv[0] was not an interpreter, and the `-c` string was
                    # never extracted (verified: the command runs). Note the
                    # asymmetry that made this easy to miss -- `xargs -0 bash -c
                    # …` was already detected, because `-0` is an OPTION and
                    # leaves `bash` in command position; only the operand-bearing
                    # spellings broke.
                    #
                    # Safe here and NOT on `_first_reading` above, which passes
                    # target='': with no target to protect, the operand branch
                    # would step over every bare word to the end of the segment
                    # and return [], losing discovery entirely. This reading
                    # names real targets, so `not is_target` stops it on the
                    # interpreter.
                    _command_argv(seg, tuple(_INTERPRETERS) + ('eval',),
                                  wrapper_operands=True)]
        if seg != seg.casefold():
            # APFS runs BASH as bash: a reading that matches the names in any case,
            # ADDED so the launcher walk does not consume them as operands (#1247).
            # The launcher-only one too: `SUDO -u BASH bash -c` (#1257), only when a
            # launcher is re-cased, since otherwise it is the exact walk.
            # And one whose lockfile-shaped successor folds too, added beside the others so
            # each payload they read is still read: `flock EVAL BASH -c` (#1306).
            for f in (True, _LAUNCHERS, _FOLD_NEXT):
                if f is not _LAUNCHERS or _LAUNCHERS in _case_readings(seg, 'eval'):
                    readings.append(_command_argv(seg, tuple(_INTERPRETERS) + ('eval',),
                                                  wrapper_operands=True, fold=f))
        # ...plus a GRAMMAR-FREE reading: every interpreter token, wherever it
        # sits. This is the terminating move (PR #555, 2026-08-06 council).
        #
        # Locating the command word means deciding where an assignment VALUE
        # ends, and shlex tears `X=$((1 + 2))` into `X=$((1` / `+` / `2))`
        # without knowing a substitution is open. Rebuilding that span by
        # counting delimiters was tried and abandoned: it has to be
        # context-SENSITIVE where bash is, so `(` is structure in `$((`, data in
        # `${x:-(}`, and there is always one more context (`$[1 + 2]`,
        # `${x[(e)]}`). Two review rounds produced five verified bypasses in
        # that scanner alone - more defects than the single bug it fixed.
        #
        # So the position question is not answered, it is DROPPED. An
        # interpreter names itself; scanning for the name needs no grammar and
        # has no next case to enumerate. The residual failure surface moves down
        # to shlex tokenization itself, which no span heuristic could reach.
        #
        # SCOPE: this recovery covers the NESTED route (a payload an interpreter
        # runs). The DIRECT route was missed here - `X=$(printf x y) git commit`
        # really does run - and that hole is now CLOSED by `_torn_direct_hits`,
        # which #593 tracked separately.
        #
        # The blocker recorded here was real and is why the fix took the shape it
        # did: closing the direct route looked like it meant synthesizing an argv
        # for a scanner that derives `target_dir`, `-C` authority and cd trust
        # from argv POSITION - positions the debris does not have. The way out
        # was to stop trying to derive scope at all. Recovery reports `True` with
        # `_TORN_SCOPE`, and the three fail-CLOSED gates stall on an unresolvable
        # repo instead of acting on a fabricated one, so none of the marker-
        # scoping logic is asked a question the debris cannot answer.
        #
        # The target FUSED into the assignment token - `X=$(git commit -m x) ls`
        # - needs nothing from the scan: `_all_chunks` already lifts substitution
        # bodies out as their own chunks and scans them (verified detected, both
        # `$(...)` and backtick spellings, git and gh). It is listed here only
        # because it looks like the same hole and is not.
        #
        # ACCEPTED COST, measured the way #587 measured its own: against 29,277
        # recorded agent commands, the direct recovery newly detects exactly ONE,
        # and that one is a probe typed while investigating #593 -
        # `bash -c 'X=$(printf x y) echo git commit'`, which PRINTS `git commit`
        # (verified) rather than running it. So the class is real: after a tear,
        # an `echo`/`printf` ARGUMENT is indistinguishable from a command word,
        # because the debris is exactly what destroyed argv position. It costs a
        # visible stall, never a bypass. Telling the two apart means reading
        # command position back out of the debris - the span rebuild that was
        # reverted for producing five verified bypasses of its own - so the
        # over-block stays. On real workflow commands the delta is ZERO.
        #
        # WHAT THAT CORPUS DOES NOT PROVE, recorded because trusting it too far
        # already cost one round: it is one operator's recorded history, so a
        # command shape absent from it is NOT thereby rare in bash. The #634
        # review caught exactly that -- an over-fire on `TAG=$(git describe) git
        # commit`, an entirely ordinary form, which the sweep scored as zero
        # regressions because that history simply never used it. A zero here
        # means "no observed regression in this sample", never "no such class".
        # Reason about the class as well as counting the sample.
        #
        # MEASURED COST, because "over-extraction is the safe direction" is
        # true only for the advisory guard - these payloads also feed three
        # FAIL-CLOSED gates, where a false positive is a stalled session. Run
        # against 29,563 recorded agent commands, diffed against the previous
        # implementation: 361 commands (1.22%) yield an extra payload, the
        # number that would NEWLY trip a fail-closed gate is ZERO, and - the
        # measurement that actually prices this for the operator - the advisory
        # guard\x27s prompt rate is UNCHANGED: 27 of 1,200 sampled commands
        # before and after. The extra payloads are inert; they get scanned and
        # contain nothing worth warning about.
        # (Ungated it was 61; the gate below halves the over-read as well as
        # closing the echo/printf false positives.)
        # Quoted runs stay single shlex tokens, so a `bash -c "git commit"`
        # sitting inside an argument never fires; only a real, separate-token
        # interpreter run does, which is what keeps that population narrow.
        #
        # GATED, so it is a fallback and not a second opinion. It runs when the
        # conservative walk cannot have read the command word: either it landed
        # on nothing, or on a token no command is named (`+`, `2))` - the debris
        # shlex leaves when it tears an assignment), or the walk CONSUMED an
        # assignment whose own token opens a substitution that does not close in
        # it. That last signal is what a shape test alone could not give:
        # `X=$(printf x y) bash -c "git commit"` leaves the perfectly
        # name-shaped `x` in the command slot, and bash runs the commit.
        #
        # Note it is a ONE-TOKEN openness test, not a span: it asks only whether
        # this token starts something it does not finish, never where the value
        # ends. Over-firing is the safe direction, so `X=${x:-(}` (balanced in
        # bash, unbalanced to a paren count) merely scans twice.
        # The tear can only lie in the prefix the walk crossed, so the scan stops
        # at the token it stopped on - see _torn_assignment. By ARITHMETIC, not
        # by locating argv[0]'s value: _command_argv returns a SUFFIX of this
        # same token list, so `len(toks) - len(argv)` is the command word's
        # index even when the walk dropped leading group punctuation (both strip
        # helpers only delete tokens ahead of it or edit one in place, and a
        # deletion shifts both lengths together). Searching by value picked the
        # FIRST equal token instead of the occurrence the walk used, so
        # `env -u x X=$(printf x y) bash -c '<s>'` matched the earlier option
        # ARGUMENT `x`, scanned a prefix too short to contain the tear, and the
        # payload was missed - the fail-OPEN this bound exists to avoid.
        upto = (len(toks_once(seg)) - len(_first_reading) + 1
                if _first_reading else None)
        torn = _torn_assignment(toks_once(seg), upto)
        if not _first_reading or not _READABLE_NAME.match(_first_reading[0]) \
                or torn:
            toks = toks_once(seg)
            # NO POSITIONAL NARROWING HERE, and the attempt is recorded so it is
            # not retried. #589's review round asked for exactly that: once the
            # walk returns a suffix, `len(toks) - len(argv)` is the command
            # word's index, so "only that index may name an interpreter" reads
            # like a free precision win. It is not. The index is trustworthy
            # only when the walk READ a command word, and this branch is
            # reached precisely when it did not -- the walk landed on nothing,
            # on debris no command is named, or the segment TORE. Narrowing to
            # that index is therefore narrowing to a token the tear already
            # invalidated, and it is fail-OPEN twice over:
            #
            #   * Gated on the index alone, these six all stop being detected,
            #     and every one is verified to run the commit in the child
            #     (they are the `torn-nested+` rows in tests/):
            #         X=$((1 + 2)) bash -c "git commit -m x"
            #         X=${foo:-a b} bash -c "git commit -m x"
            #         X=$(printf x y) bash -c "git commit -m x"
            #         X=<(printf x y) bash -c "git commit -m x"
            #         env A-B=$((1 + 2)) bash -c "git commit -m x"
            #         env -u x X=$(printf x y) bash -c "git commit -m x"
            #     Measured: 10 of 1,808 spec checks fail, the six above plus the
            #     two `(accepted)` rows and two `eval` rows.
            #   * Gated on the index only when the segment is NOT torn, it still
            #     suppressed a later interpreter behind an unreadable command
            #     word: `./+ bash -c 'git commit -m x'` went DETECTED -> not
            #     detected against main (`./+` may be a dispatcher running
            #     `exec "$@"`). That spelling shipped briefly on this branch and
            #     is what this comment exists to stop coming back.
            #
            # The reviewer's own reproducer -- `X=$(printf x y) printf '%s' bash
            # -c 'git commit -m x'`, where `bash` is a printf ARGUMENT -- stays
            # DETECTED, deliberately. Telling it apart from the third row above
            # means knowing where `$(` closes, which is the span rebuild this
            # file reverted after five verified bypasses (a quoted closer,
            # `X=$(printf ")" x) bash -c '<s>'`, forges the boundary). It is the
            # same accepted echo/printf-argument-after-tear cost the block above
            # already prices, it is pre-existing on main rather than new here,
            # and it costs a visible stall, never a bypass. Pinned as
            # `torn-nested~ (accepted-current)` in tests/test-gitcmd-detect.sh
            # with the condition under which it may be retired; see
            # docs/adr/0045-torn-assignment-any-position-recovery.md.
            # Quote provenance for the #589 narrowing, aligned 1:1 with `toks`.
            # Unavailable or unaligned -> None, and _quoted_literal then refuses
            # to narrow anything (fail CLOSED). The length re-check covers the
            # case where toks_once fell back to its own split on a _tokenize
            # failure, which _raw_tokens cannot know about.
            try:
                _raws = _raw_tokens(seg)
            except Exception:           # noqa: BLE001 - fail CLOSED, never narrow
                _raws = None
            if _raws is not None and len(_raws) != len(toks):
                _raws = None
            first_interp = first_eval = -1
            canon = {}
            for k, tok in enumerate(toks):
                # An assignment is never a command word, so it is never the
                # interpreter. Without this the torn token that TRIPPED the gate
                # was itself read as the stand-in shell -- it contains a `$`, so
                # `_interpreter_name` refused it -- and any later `-c` became its
                # option: `X=$(printf x y) echo -c 'git commit'` extracted a
                # payload and a fail-CLOSED gate blocked a commit bash never
                # runs (verified: it prints `-c git commit`). Both spellings,
                # because an env(1) operand is an assignment by env's rules and
                # is equally not a command word.
                # The env(1) spelling is the LOOSE one (`^[^=]+=`, no identifier
                # rule), so it also matches an EXPANSION that merely contains an
                # `=`: `${X:=bash} -c '<s>'` runs bash when X is unset
                # (verified), and skipping it hid the payload. Only skip a loose
                # match this scan can READ -- an unreadable token stays a
                # candidate, which is the fail-CLOSED direction. The strict bash
                # form needs no such guard: `^\w+=` cannot match `${...}`.
                if _ASSIGN_TOK_RE.match(tok) or (
                        _ENV_ASSIGN_TOK_RE.match(tok) and not _unreadable_word(tok)):
                    continue
                name = _fallback_interpreter_name(
                    tok, _raws[k] if _raws is not None else None)
                if name is not None and first_interp < 0:
                    first_interp, canon[k] = k, name
                # BOTH, not elif. An unreadable word resolves to the `sh`
                # stand-in, which used to consume the token and leave the eval
                # branch unreachable - so `$'eval' "git commit"` produced no
                # payload while bash ran the commit (verified). Unreadable means
                # unreadable: it may be a shell OR eval, and the two are read
                # differently (eval executes its ARGUMENTS, a shell its `-c`
                # payload), so both readings are offered.
                if first_eval < 0 and (_norm_cmd_word(tok) == 'eval'
                                       or name == 'sh' and _unreadable_word(tok)):
                    first_eval = k
                # KNOWN LIMIT, deliberately not closed here. The subset argument
                # below does not hold for eval - an eval reading joins every
                # following token into one payload, so an earlier SPECULATIVE
                # candidate PREPENDS debris rather than containing a later real
                # `eval`. With `foo` unset,
                # `X=$(printf %s $foo bar baz) eval "git commit"` therefore runs
                # the commit unseen. Promoting the first LITERAL `eval` as a
                # second candidate was tried and reverted: `eval` is a perfectly
                # ordinary ARGUMENT, so `X=$(...) printf %s eval "git commit"`
                # then reported a commit that printf only PRINTS (verified).
                # Telling those apart is the command-word position question this
                # scan exists to avoid answering. The miss is pre-existing on
                # main; the false block would have been new, and a new false
                # block in three fail-CLOSED gates is the worse of the two.
                if first_interp >= 0 and first_eval >= 0:
                    break
            # ONLY the earliest of each, which is exact rather than a cap FOR AN
            # INTERPRETER: _interpreter_payloads returns every token after the
            # first `c`-cluster at or past its start, so a later candidate's
            # payloads are a SUBSET of the earliest one's. Taking all of them
            # re-scanned overlapping tails and measured 5.37s on 9,600 `bash x`
            # pairs, past the guard 3s alarm.
            for k, canon_default in ((first_interp, None),
                                     (first_eval, 'eval')):
                if k >= 0:
                    head = canon[k] if canon_default is None else canon_default
                    readings.append([head] + toks[k + 1:])
        for argv in readings:
            if not argv:
                continue
            base = argv[0].rsplit('/', 1)[-1]
            if base in _INTERPRETERS or shell_lex._bn(base) in _INTERPRETERS:   # BASH: #1247
                found = _interpreter_payloads(argv)
            elif base == 'eval':
                found = [' '.join(argv[1:])]
            else:
                continue
            for payload in found:
                if payload not in seen:
                    seen.add(payload)
                    out.append(payload)
    return out


@_memo_walk
def _all_chunks(cmd, _depth=0, _truncated=None, _decode=False, _handed=False, _leaf=False, _skip=()):
    """cmd plus every string the shell will additionally execute — command
    substitutions and interpreter/eval payloads — recursively (depth-bounded).

    Continuations are stripped BEFORE extraction: a continuation can split the
    `$(` of a substitution, and an extractor reading the raw text would miss the
    substitution entirely (verified — `echo $\\<newline>(git commit)` commits).

    `_truncated`, when a list is passed, collects a marker if recursion stops at
    the depth bound with extras STILL unexpanded (#377). It is reported from
    inside this traversal on purpose: a parallel re-implementation of the walk
    silently drifts from the real depth accounting, which is exactly how the
    first two attempts at this signal went wrong."""
    # _handed is None for a substitution's text, which lost its comments with the text around it.
    given = cmd
    if _drop[0]:
        cmd = _uncommented(cmd, _handed is True) if _handed is not None else _masked(cmd, True) if _drop[0] in (3, 5) else cmd
    if _drop[0] == 7 and _depth:            # the command itself came so from _past_comments
        cmd = _masked(cmd, _handed is None, 1)
    cmd = strip_continuations(cmd)
    mode = None if _depth else _b5_mode(given)
    if mode is None:
        cmd, heredoc_payloads = _split_inert_heredocs(cmd)
    else:
        z, b5 = _heredoc_readings(cmd)
        cmd, heredoc_payloads = (b5[0], list(b5[1])) if mode == '5' and b5 else (z[0], list(z[1]))
    texts, bodies = [cmd], []
    bodies_of = [bodies]          # the unquoted here-document bodies each reading found
    if _decode is not False:      # True: as bash 4.2+ decodes; _V3: as bash 3.2 does
        # #1400: this program as bash decodes its `$'…'` words. The programs extracted
        # below are decoded at their own level, where their quoting starts afresh.
        amb = []
        texts = [_ansi_c_decoded(cmd, _handed, _decode == _V3, amb, bodies=bodies)]
        if amb:
            # A `<<` that is a shift or a here-document depending on where an arithmetic
            # `((` ends: read it both ways, each one more reading.
            more = []
            alt = _ansi_c_decoded(cmd, _handed, _decode == _V3, shifts=True, bodies=more)
            # Bodies this reading has beyond the other's, as many times as it has them.
            more = list((collections.Counter(more) - collections.Counter(bodies)).elements())
            if alt != texts[0]:
                texts.append(alt)
                bodies_of.append(more)
            else:
                bodies.extend(more)     # the same text, but the bodies split where a shift reads them
    chunks = list(texts)
    if _depth < 6:
        # ACCEPTED OVER-COUNT: a substitution the parent shell expands is counted
        # both as its own chunk and again inside the interpreter payload, so
        # `bash -c "echo $(gh pr merge 1)"` counts 2 though bash runs it once.
        # Removing the parent-extracted spans from the payload was tried and
        # REVERTED: identical substitution text in an independently
        # single-quoted payload then got erased too, so
        # `bash -c 'echo $(gh pr merge 1)'; echo "$(gh pr merge 1)"` — two REAL
        # merges — counted 1 and slipped past the multi-merge guard (verified).
        # An over-count only BLOCKS; an under-count is a bypass. Keep the
        # over-count.
        for text, found in zip(texts, bodies_of):
            subst, payloads, fed = _command_substitutions(text, _skip), _shell_payloads(text), []
            if _HID in text:            # what is hidden outside those may hold more
                hid = [collections.Counter(m.group() for m in _HID_RE.finditer(t))
                       for t in (text, '\n'.join(x for x, _ in subst))]
                for x in (hid[0] - hid[1]).elements():
                    hidden = strip_continuations(_shown(x))
                    if x[-1] == 'r':
                        fed.append(hidden)
                    elif x[-1] == 'x':
                        subst += _command_substitutions('"${%s}"' % hidden)
                    elif x[-1] == 'u':
                        subst += _text_substitutions(hidden)
                subst = _shown(subst)
            # A `bash -c`/`eval` argument, or an unquoted here-document body, may have lost a
            # backslash its text keeps (`dropped`: _shell_payloads took those before a `$` or a
            # backtick out); a substitution body or a quoted here-document reaches
            # its shell as written. Over-block kept: a body fed to `cat` is read as a program
            # too, in the decoded reading only.
            extras = [] if _leaf else [(x, None, False, skip) for x, skip in subst]
            extras += [(x, 'dropped', False, ()) for x in payloads] + [(x, True, False, ()) for x in fed]
            if text is texts[0]:
                extras += [(x, False, _leaf, ()) for x in heredoc_payloads if not _leaf or _dollar_quoted(x)]
            # A body without a dollar quote is read in this text already, as it was on main.
            # ACCEPTED OVER-COUNT, as above: a body with a dollar quote stays in this text too
            # (its substitutions are read here, as written), so a plain merge beside an
            # unrelated `$'x'` in it counts twice, as does a body both arithmetic readings find.
            extras += [(x, True, _depth > 0, ()) for x in found if _dollar_quoted(x)]
            # Below the top level a body is read as a leaf: decoded, its own bodies read the
            # same way and its payloads in full (decoding can reveal them), but its
            # substitutions not extracted again, since they stay in the parent text and are
            # read there; reading them in full at every level doubled the work per level (a
            # slow hook is a killed one).
            for extra, handed, leaf, skip in extras:
                if extra:
                    # The shell this program runs in may be another bash version than this
                    # one's (macOS /bin/bash 3.2 starting a newer bash): read it both ways.
                    # shortcut: at the first hand-off only, since each one doubles the work
                    # (a slow hook is a killed one); deeper programs keep their parent's version.
                    modes = [_decode]
                    if _decode is not False and not _depth and re.search(r'\\(?:[uU]|c)', extra):
                        modes = [True, _V3]
                    subs = []
                    for mode in modes:
                        sub = _all_chunks(extra, _depth + 1, _truncated, mode, handed, leaf, skip)
                        if sub not in subs:
                            subs.append(sub)
                            chunks.extend(sub)
    elif _truncated == [] and (heredoc_payloads or any(bodies_of) or any(
            _command_substitutions(t, _skip) or _shell_payloads(t) for t in texts)):
        # Depth cap reached with more to expand — record it so counters can fail
        # closed rather than silently report "nothing here".
        _truncated.append(True)
    if _truncated is not None and not _depth and _decode is False:
        _walked[:] = (given, _drop[0], _b5_mode(given)), chunks
    return chunks


def chunks_and_truncation(cmd):
    """(chunks, truncated) from ONE traversal — the honest "could not fully
    analyze" signal (#377), for callers that must not clear what they could not
    read. `truncated` is True exactly when `_all_chunks` hit its depth bound
    with payloads left unexpanded, so it cannot disagree with what was scanned.

    One walk, not two — but not free: passing the collector makes `_all_chunks`
    run its extractors at each depth-boundary node (to see whether anything was
    left unexpanded), until the first one finds something. The
    common case is fast — `unsafe()` short-circuits the moment truncation is seen
    (measured 0.07s even at 30 levels). Only a payload crafted to sit JUST under
    the boundary pushes the probe into `_all_chunks`' exponential over-count
    (#426's, not new here) — ~3s at 24 levels, measured before the probe stopped at
    the first find. Since #1508 every cached walk of a command is this one, so the
    detectors pay the probe too, and a gate that asks after its detector ran pays
    nothing more; careful-guard still WALL-TIME-BOUNDS its scan with a 3s SIGALRM that
    turns a slow scan into a warn (the safe direction) rather than a hung PreToolUse hook."""
    chunks, truncated = _all_chunks.walk(cmd)
    return list(chunks), truncated


def extraction_truncated(cmd):
    """Truncation alone, for callers that do not need the chunks."""
    return chunks_and_truncation(cmd)[1]


# git GLOBAL options that take a SEPARATE value token. The value must be skipped, or
# it is mistaken for the subcommand (`git --git-dir /d --work-tree /r commit`).
_GIT_VALUE_OPTS = ('-C', '-c', '--git-dir', '--work-tree', '--namespace',
                   '--super-prefix', '--config-env', '--attr-source',
                   '--shallow-file')


def _git_subcommand(argv):
    """(subcommand, its index) for a `git` argv -- the first non-flag token after
    `git`, with each global option's SEPARATE value skipped. (None, len(argv)) when
    there is no subcommand at all.

    Split out of _scan_commit purely to reduce its complexity (CodeScene "Complex
    Method", #510); behavior unchanged."""
    skip = False
    for i, a in enumerate(argv[1:], start=1):
        if skip:
            skip = False
            continue
        if a in _GIT_VALUE_OPTS:
            skip = True
            continue
        if a.startswith('-'):
            continue
        return a, i
    return None, len(argv)


def _lexed(text):
    """`text` split as bash words (quotes removed), or None when it does not lex."""
    try:
        lex = shlex.shlex(text, posix=True)
        lex.whitespace, lex.whitespace_split, lex.commenters = ' \t\n', True, ''
        return list(lex)
    except ValueError:
        return None


def _unparen(word, raw=None):
    """`word` without the `)` that close a subshell around it: `(git commit) >log` keeps
    them in the token (#1419). Only an unquoted, unescaped `)` goes, judged on the raw
    spelling: `git 'commit)'` stays as typed. With no raw spelling (a torn or unaligned
    segment, an alias name, which cannot hold `)`) every one goes, toward the gated name."""
    if not word or not word.endswith(')'):
        return word
    n = len(word) - len(word.rstrip(')'))
    if raw is not None and _lexed(raw) != [word]:
        raw = None                  # paired by count only: not provably this word's spelling
    if raw is not None:
        t = raw.rstrip(')')
        if _lexed(t) is None:       # the last `)` before the run is quoted or escaped
            return word
        n = min(n, len(raw) - len(t))
    return word[:-n] if n else word


def _resolve_c_operand(raw, base, authoritative, tilde_c):
    """Fold ONE global `git -C <raw>` into (base, authoritative, tilde_c).

    EVERY tilde form invalidates authority, not just the ones expanduser resolves.
    '~'/'~user' come back absolute and are handled by the isabs arm, but the
    shell-only '~+' and '~-' (bash: $PWD / $OLDPWD) stay RELATIVE here, so they fell
    through to the join and left an earlier trusted cd's authority intact -- `cd /repo
    && git -C ~+ commit` scoped the gate to a nonexistent /repo/~+ with an EMPTY
    untrusted_cd while bash committed in /repo. Bash resolves all of these from
    runtime state we do not have, so none of them may be authoritative.

    An absolute `-C` fixes the repo on its own, whatever any preceding cd did -- but
    only when it really is absolute. Tokenization has discarded the tilde's quoting,
    so `git -C "~"` is a LITERAL RELATIVE dir that git resolves against the runtime
    cwd (`/other/~`) even though expanduser turned it into an absolute $HOME here. A
    later tilde operand must also INVALIDATE authority an earlier absolute `-C`
    established (`-C /session -C "~"` resolves against /session at runtime, not
    $HOME).

    Split out of _scan_commit purely to reduce its complexity (#510); behavior
    unchanged."""
    v = os.path.expanduser(raw)
    if raw.startswith('~'):
        tilde_c = True
        authoritative = False
    if os.path.isabs(v):
        return v, not raw.startswith('~'), tilde_c
    if base:
        return os.path.join(base, v), authoritative, tilde_c
    return v, authoritative, tilde_c


def _apply_global_c(argv, raw_argv, sub_idx, base, authoritative, allow_cd):
    """Resolve every PRE-SUBCOMMAND global `git -C`, returning
    (base, authoritative, tilde_c, nested_c).

    git applies every global `-C` in order; a relative value resolves from the
    directory established so far (the cd base, then each preceding `-C`). Only
    pre-subcommand `-C` changes directory -- `git commit -C <ref>` (AFTER the
    subcommand) is the reuse-message flag, not a cd -- so the walk is bounded by
    `sub_idx` or it mis-scopes the marker check to the wrong repo.

    `tilde_c` is set by any tilde operand and `nested_c` by a `-C` seen in a NESTED
    chunk; the caller turns each into an out-of-band blocking token (see
    _commit_untrusted).

    Split out of _scan_commit purely to reduce its complexity (CodeScene "Complex
    Method" / "Bumpy Road Ahead", #510); behavior unchanged."""
    tilde_c = False
    nested_c = False
    k = 0
    while k < sub_idx:
        # Another value option's operand is not a `-C` (`git --git-dir -C -C /r`).
        if argv[k] in _GIT_VALUE_OPTS and argv[k] != '-C':
            k += 2
            continue
        if argv[k] != '-C' or k + 1 >= sub_idx:
            k += 1
            continue
        # raw_argv is aligned with argv, so this is THIS operand's own spelling --
        # not a lookalike elsewhere in the segment. Tokenized once per segment
        # (inside _command_argv), so N `-C` operands stay linear rather than
        # re-lexing the segment N times.
        #
        # Same fail-CLOSED rule as _cd_target: `git -C` is the OTHER way a
        # target_dir is derived, and every gate prints it through a positional
        # newline-delimited protocol (#511). Validate the RAW operand, before
        # _mask_literal_substitution's re-quoting, so a CR/LF cannot hide behind
        # either the quoted or the masked spelling.
        rk = k + 1
        _reject_crlf(argv[rk], 'git -C target')
        raw = _mask_literal_substitution(argv[rk], _raw_spelling(raw_argv, rk))
        if allow_cd:
            base, authoritative, tilde_c = _resolve_c_operand(
                raw, base, authoritative, tilde_c)
        else:
            # Nested chunk: this scanner deliberately does NOT honour `-C` for
            # SCOPING (that would change how nested operations resolve -- out of
            # scope here). But staying silent is not neutral: it returned the same
            # ('', '') as "no cd at all", so the gate anchored on the session cwd
            # while git committed in the `-C` target. Record its presence so the
            # caller can BLOCK.
            nested_c = True
        k += 2
    return base, authoritative, tilde_c, nested_c


def _commit_untrusted(cds, allow_cd, authoritative, tilde_c, nested_c):
    """The unconfirmed-cd field for a `git commit` match.

    Report the unconfirmed cd unless the target is AUTHORITATIVE: either an
    adjacent-and-reachable '&&' proved the cd ran, or an absolute `git -C` fixed the
    repo regardless. An absolute target_dir alone is NOT enough -- it may itself have
    come from an unproven cd (`cd /a || cd /b && commit`).

    A tilde `-C` makes target_dir itself a LIE, with or without any cd to report:
    tokenization has already discarded the quoting, so we cannot tell `git -C ~` (git
    really does get $HOME) from `git -C "~"` (git gets a LITERAL relative '~',
    resolved against the runtime cwd). expanduser commits to the first reading, so the
    gate would validate $HOME's marker while the commit lands in <cwd>/~. Since the
    two are indistinguishable here, emit a leading-dash token: gate_classify_target()
    rules any '-*' operand unresolvable, so the resolver BLOCKS. Fail-CLOSED, and
    never a real absolute path that could be mistaken for one. `nested_c` gets the
    same out-of-band blocking token, for a `-C` this scanner saw but did not resolve.

    Split out of _scan_commit purely to reduce its complexity (#510); behavior
    unchanged."""
    if _MOVED in cds:                       # another root, perhaps: an absolute path does not settle it
        return _MOVED
    if authoritative:
        return ''
    if tilde_c:
        return '-tilde-c-operand'
    if nested_c:
        return '-nested-c-operand'
    return _untrusted_cd(cds) if allow_cd else ''


# How env (-C), sudo (-D, -R, -i) and the runners spell an option that may run the command in another
# directory (#1381, #1584), clusters and abbreviations included. chpst and systemd-run count by name, as
# _ELSEWHERE_SETS marks them.
_MOVING_OPTS = {
    'env': re.compile(r'-(?:[^uaPS-]*C|-c)'),
    'sudo': re.compile(r'-(?:[^acghprtuCTU-]*[DRi]|-ch|-login$)'),
    'uv': re.compile('--directory|--env-file'),              # the file may set GH_REPO or GIT_DIR
    'poetry': re.compile('-(?:[^P-]*C|-directory)'),
    'mise': re.compile('-(?:[^EPjc-]*C|-cd)'),
    'npx': re.compile('(?!--?w(?:orkspace)?s=false$)-(?:[^pcCL-]*w|-workspace|-ws)'),     # npm runs it in the workspace
}
_UV_MOVING_ENV = re.compile(r'UV_(?:WORKING_DIR(?:ECTORY)?|ENV_FILE)\+?=')     # uv reads these as --directory and --env-file
# OVER-BLOCK KEPT, a known limit under ADR 0068: with one of them set, any word `uv` ahead of the command counts as uv
# running (`UV_ENV_FILE=f mise x uv -- git commit`), also when a launcher drops the variable first (`env -u UV_ENV_FILE`).
# One that an earlier command exports is not read, a known limit too.
_MOVED = '-launcher-chdir'      # no path starts with a dash, so gate_classify_target refuses it
_RUN_BY_LAUNCHER = frozenset(('git', 'gh', *_INTERPRETERS))


def _may_move(seg, left):
    """True when a launcher ahead of the last `left` words of `seg` may run them in another
    directory. Where that is stays unread: a misread directory would have the gate check the
    wrong repository, so every gate blocks instead, on an absolute `git -C` too (`sudo -R`
    gives it another root)."""
    toks = toks_once(seg)
    if _ELSEWHERE_SETS['chpst'][0] in _listed_env(seg, toks, 'git', 'gh', 'env'):
        return True
    words = toks[:max(0, len(toks) - left)][::-1]       # a stack: the next word is the last
    base, opt, seen, uv_moves = '', '', set(), False
    room = full_room = 8 * len(seg)         # split strings inside split strings, read again each time
    while words:
        t = words.pop().lstrip('({')
        if _takes_detached_value(base, opt):
            opt = ''                        # a value, whatever it spells: `env -u sudo`
            continue
        # An option the tables know is its own launcher's (`sudo env -i`), any other may be
        # that of every launcher so far. OVER-BLOCK KEPT (ADR 0068): a runner's own is too, so `env uv run
        # --color never git commit` is refused, as `--c…` may be env's --chdir. Whose it is cannot be told
        # where the runner's name may be a value (`sudo -bp uv -i`: uv is a prompt, -i is sudo's).
        names = (base,) if _option_known(base, t) else seen
        uv_moves = uv_moves or bool(_UV_MOVING_ENV.match(t))
        if any(n in _MOVING_OPTS and _MOVING_OPTS[n].match(t) for n in names):
            return True
        if (base, t) == ('direnv', 'exec') and not re.fullmatch(r'(?:(?:\.|\$PWD)/*)?', ''.join(words[-1:])):
            return True                     # another directory's .envrc (#1584)
        full = _env_canon_long(t)
        split = _env_S_payload(full, (full, *words[-1:]), 0) if 'env' in names else None
        if split is not None:               # its words take the place of the option
            if base in _RUNNERS:
                return True                 # or it is the runner's: `env --uns uv npx -pSgit --workspace app`
            room -= len(split) + 1
            inner = _env_S_tokenize(split) if room > 0 else None
            if inner is None:
                return True                 # unreadable, or too much to read in the hook's time
            if _env_S_payload(full, (), 0) is None:
                words.pop()                 # the string was the next word
            words += reversed(inner)
        name, opt = _wrapper_base(t, True), t
        if room < full_room and name in _RUN_BY_LAUNCHER:
            return False                    # the command itself: what follows is its own
        if uv_moves and name == 'uv':
            return True
        if _is_launcher(name):
            base = name
            seen.add(name)
    return False


def _moves_shell(seg):
    """True when `seg` runs a shell or an `env -S` string behind a launcher that may move it."""
    if not any(_is_launcher(_wrapper_base(t.lstrip('({'), True)) for t in toks_once(seg)):
        return False
    argv = _command_argv(seg, tuple(_INTERPRETERS), wrapper_operands=True, fold=True)
    if argv and _interpreter_name(argv[0].lower()):
        return _may_move(seg, len(argv))
    # An `env -S`, whose command is an option, or a word that may be anything: every word counts.
    return bool(_shell_payloads(seg)) and _may_move(seg, 0)


def _moves_heredoc_shell(seg):
    """True when `seg` opens a here-document for a shell a launcher may move."""
    return ('<<' in seg and bool(re.search('(?<!<)<<(?!<)', _QUOTED_RE.sub('', seg)))
            and _moves_shell(seg))


def _moved_shells(chunks):
    """[_MOVED] when a launcher anywhere in the command may move a shell, else []. For a match in
    a NESTED chunk, whose shell it may be (`env -C /r bash -c 'git commit'`).

    ACCEPTED OVER-BLOCK: which shell runs which text is not modelled, for the reasons _nested_cds
    gives, so `env -C /r bash -c true; bash -c 'git commit'` blocks. A wrong guess there would
    check the wrong repository; no recorded command has the shape."""
    return [_MOVED] if any(_moves_shell(seg) for chunk in chunks for _op, seg in split_segments(chunk)) else []


def _commit_seg(seg, op, fold, pending_cd, pending_cd_op, cds, allow_cd):
    """_scan_commit's reading of one segment: its result tuple, or None. `fold` matches
    the git command word in any case, as APFS runs it (#1284)."""
    argv, raw_argv = _command_argv(seg, 'git', with_raw=True,
                                   wrapper_operands=True, fold=fold)
    # #593. A tear anywhere in the prefix makes EVERY argv position in this
    # segment untrustworthy -- including a walk that appears to have
    # succeeded -- so recovery runs FIRST and its unresolvable scope wins.
    # Two verified fail-opens forced that ordering, both of which a
    # "only when the walk found nothing" gate let through:
    #   `X=$(printf git x) git commit`            - the torn VALUE supplies a
    #     `git` ahead of the real one, so the walk lands on it, reads `x)` as
    #     the subcommand, and the commit behind it runs unseen.
    #   `X=$(printf git commit x) git -C /tmp commit`
    #                                             - the debris spells a whole
    #     `git commit`, so the walk "matches" and reports the CWD scope while
    #     bash commits in /tmp (verified: the commit lands in /tmp, and the
    #     cwd repo gets nothing). The gate would have validated the wrong
    #     repo's marker.
    # _torn_direct_hits yields nothing when there is no tear, so an untorn
    # command keeps the ordinary walk and its real, resolvable scope.
    # Collected rather than short-circuited so amend-ness can be read across
    # EVERY candidate window (see below); the first match still decides that
    # a commit is present.
    _hits = list(_torn_direct_hits(seg, 'git', argv, fold))
    # LINEAR, not quadratic (#634). Reading each candidate's subcommand from
    # its full suffix copied the tail once per candidate, and the amend pass
    # then re-scanned every start per hit: a 12k-candidate segment measured
    # ~2.25s against this file's 3s guard alarm, which a large Bash command
    # could ride into a stalled hook. Each candidate is bounded by the NEXT
    # one instead, so the slices partition the segment rather than stacking.
    _all = _hits[0][0] if _hits else ()
    _starts = [_k for _t, _k in _hits]
    _commit_starts = []
    for _i, _k in enumerate(_starts):
        _end = _starts[_i + 1] if _i + 1 < len(_starts) else len(_all)
        if _unparen(_git_subcommand(_all[_k:_end])[0]) == 'commit':
            _commit_starts.append(_k)
    if _commit_starts:
        # Amend-ness reads the OPTION portion only, matching the normal
        # path's `opt_words` split below (#634 cubic review): a `--amend`
        # after the `--` pathspec separator is a literal pathspec token, not
        # the flag, so a torn `... -- --amend` must not report an amendment.
        #
        # Each candidate is bounded by the NEXT candidate rather than
        # running to end-of-segment, and the result is OR-ed across all of
        # them. Taking the first candidate's whole suffix under-reported
        # (#634): in `X=$(printf git commit -- x) git commit --amend` the
        # `--` inside the DEBRIS truncated the scan, so the real outer
        # amendment read as False. Bounding each window at the next
        # candidate keeps one invocation's options from being read through
        # another's debris, without locating where any argv actually ENDS --
        # that is the span rebuild this file abandoned. OR-ing is the
        # fail-safe direction for the residual ambiguity: over-reporting an
        # amendment costs a stricter check, under-reporting hides one.
        # Bounded at the next COMMIT start, not the next target token: an
        # ordinary argument VALUE can be the word `git` (`git commit -m git
        # --amend`), and cutting there truncated the window before the real
        # `--amend` (#634). Only a candidate that actually reads as a commit
        # can begin another invocation.
        _amend = False
        for _i, _k in enumerate(_commit_starts):
            _end = (_commit_starts[_i + 1]
                    if _i + 1 < len(_commit_starts) else len(_all))
            _window = _all[_k:_end]
            _opt_words = (_window[:_window.index('--')]
                          if '--' in _window else _window)
            if '--amend' in _opt_words:
                _amend = True
        return (True, '', _amend, _TORN_SCOPE, False)
    if not argv or not _is_exe(argv[0], 'git', fold):
        return None
    sub, sub_idx = _git_subcommand(argv)
    sub = _unparen(sub, raw_argv[sub_idx] if raw_argv and sub_idx < len(raw_argv) else None)
    if sub != 'commit':
        return None
    base = _trusted_cd(pending_cd, op) if allow_cd else ''
    base, authoritative, tilde_c, nested_c = _apply_global_c(
        argv, raw_argv, sub_idx, base,
        _cd_authoritative(base, pending_cd_op, cds), allow_cd)
    opt_words = argv[:argv.index('--')] if '--' in argv else argv
    if _may_move(seg, len(argv)):
        return (True, base, '--amend' in opt_words, _MOVED, False)
    # `authoritative` is surfaced as a 5th element for git_commit's nested-payload
    # suppression, which must NOT re-derive it from target_dir (see there). This
    # scanner is private and both call sites re-pack a 4-tuple, so no caller sees it.
    return (True, base, '--amend' in opt_words,
            _commit_untrusted(cds, allow_cd, authoritative, tilde_c, nested_c),
            authoritative)



def _scan_commit(chunk, allow_cd, fold=True):
    """Yield one result tuple per real `git commit` in one command chunk.
    allow_cd=False for substitution bodies (subshell cwd is untrusted).
    fold=False reads the git command word exactly, as main does (#1284)."""
    pending_cd = None
    pending_cd_op = ''
    # EVERY cd seen, never reset by intervening commands — see _untrusted_cd.
    cds = []
    for op, seg in split_segments(chunk):
        cd = _record_cds(seg, cds)
        if cd is not None:
            pending_cd = cd           # strict form only: feeds the TRUSTED path
            pending_cd_op = op
            continue
        r = None
        for f_fold in _case_readings(seg, 'git'):
            if f_fold and not fold and not (r and r[3] == _TORN_SCOPE):
                break   # exact-only pass: the folded reading may only add a torn --amend
            f = _commit_seg(seg, op, f_fold, pending_cd, pending_cd_op, cds, allow_cd)
            if not r:
                r = f
            elif f and f[3] == _TORN_SCOPE:
                # A torn segment reads amend-ness across every candidate (#634), so
                # across both readings too: the exact one can miss a GIT --amend (#1284).
                r = r[:2] + (r[2] or f[2],) + r[3:]
            if r and r[3] != _TORN_SCOPE:
                break
        if r:
            yield r
        pending_cd = None


def _one_scope(matches):
    """The first of `matches`, or None. A gate checks one repository per call, so when a
    later match names another scope (`git -C /a commit; git -C /b commit`) the first one
    is reported with the unresolvable scope every gate blocks on (#1305). The scopes are
    compared as text: `cd /a && git commit; git commit` differs too, because the second
    commit is not proved to run in /a."""
    matches = iter(matches)
    first = next(matches, None)
    if first and any((r[1], r[3]) != (first[1], first[3]) for r in matches):
        # target_dir stays the first match's for the 3-tuple callers, as in _merge_readings.
        return first[:3] + (_TORN_SCOPE,)
    return first


def _git_commit_reading(chunks, fold):
    """git_commit's scan of every chunk under one reading of the command word, or None.
    Split out of git_commit for the exact-first scan (#1284)."""
    return _one_scope(_commit_matches(chunks, fold))


def _commit_matches(chunks, fold):
    """Yield the 4-tuple of every `git commit` in every chunk, main chunk first. The
    payload cds are read once, not per match: 3,000 commits made that minutes long."""
    payload_cds = None
    for r in _scan_commit(chunks[0], True, fold):
        # A CURRENT-SHELL payload (`eval 'cd /other'`, `source`) changes the cwd of
        # the very chunk we matched in, so its cds count for a main-chunk match too.
        # We cannot tell those apart from a subshell `bash -c` payload here, so all
        # nested chunks are folded in: over-blocking a subshell cd is fail-CLOSED,
        # missing an eval cd is not.
        # An AUTHORITATIVE target (an absolute `git -C` whose quoting survived, or an
        # '&&'-proved absolute cd) fixes the repo no matter what any payload did, so
        # it is never overridden. Testing `target_dir.startswith('/')` instead is NOT
        # equivalent and was fooled by `eval 'cd /other'; git -C "~" commit`:
        # expanduser makes the operand look absolute here, while bash treats the
        # quoted tilde as a LITERAL relative dir resolved against the payload's cwd
        # (/other/~). That discarded the nested cd AND left untrusted_cd blank, so the
        # gate inspected $HOME while the commit landed elsewhere. _scan_commit already
        # computes the honest flag; use it rather than re-deriving a weaker one.
        if payload_cds is None and not r[4]:
            payload_cds = _nested_cds(chunks[1:])
        nested = [] if r[4] else payload_cds
        # Re-pack to the 4-tuple contract unconditionally — r is 5 long here.
        yield (r[0], r[1], r[2],
               _untrusted_cd(([r[3]] if r[3] else []) + nested) if nested else r[3])
    every_cd = None
    for chunk in chunks[1:]:
        for r in _scan_commit(chunk, False, fold):
            if every_cd is None:
                every_cd = _nested_cds(chunks) + _moved_shells(chunks)
            # Every cd in the whole command, order-independent -- _nested_cds.
            # r[3] carries any blocking token the nested scan raised (an
            # unresolved `-C`); fold it in rather than overwrite it.
            yield (r[0], r[1], r[2],
                   _untrusted_cd(([r[3]] if r[3] else []) + every_cd))


def _merge_readings(exact, folded, third):
    """Combine the first match of the exact and the folded scans (#1284). Equal, or only
    one found: that one. Different (an earlier GIT -C /a and a later git -C /b): the gate
    cannot tell which to check, so report the unresolvable scope every gate blocks on,
    with `third` as the third field. Each reading has already compared its own matches
    with each other (_one_scope, #1305)."""
    if not exact or not folded or exact[1:] == folded[1:]:
        return exact or folded
    # Keep main's target_dir for the 3-tuple callers (marker consumption, PR lookup);
    # the gates block on the 4th element.
    return (True, exact[1], third, _TORN_SCOPE)


@_past_comments(_agreed, torn=_torn_scope)
def git_commit(cmd, with_untrusted_cd=False, truncated=None):
    """Detect a real `git commit` invocation via command-word analysis.

    Returns (is_commit: bool, target_dir: str, is_amend: bool), plus a 4th element
    (untrusted_cd: str) when with_untrusted_cd=True — the cd operand that did NOT
    '&&'-gate the commit, for the marker-scoped gates to prove confinement (see
    _untrusted_cd). Default stays a 3-tuple so every existing caller is unaffected.
    target_dir is
    the cd/`git -C` target that scopes the repo (cd trusted only when it '&&'-
    gates the commit — see _trusted_cd); is_amend is True only when --amend
    appears in the option portion (before any `--` pathspec separator). Command
    substitutions ($(...), backticks) are scanned too — they EXECUTE their inner
    command — but their subshell cwd makes target_dir untrusted (returned '').
    `truncated`: see _decoded_chunks."""
    chunks = _all_chunks(cmd)
    r = _git_commit_chunks(chunks)
    d, d3 = _decoded_chunks(cmd, chunks, truncated)
    if d:
        # `$'git' commit` read again as bash decodes it (#1400).
        f = _git_commit_chunks(d)
        if d3 is not None:
            f = _versions(f, _git_commit_chunks(d3))
        r = _merge_decoded(r, f, bool((r and r[2]) or (f and f[2])))
    if not r:
        r = (False, '', False, '')
    return r if with_untrusted_cd else r[:3]


def _git_commit_chunks(chunks):
    # Exact first, as main reads it (#1284); see _merge_readings for the folded one.
    r = _git_commit_reading(chunks, False)
    if any(len(_case_readings(c, 'git')) > 1 for c in chunks):
        f = _git_commit_reading(chunks, True)
        r = _merge_readings(r, f, bool((r and r[2]) or (f and f[2])))
    return r


# ── Ref-moving git subcommands that create NO commit object (#779) ───────────
# A fast-forward moves a branch ref without producing a commit, so nothing in the
# commit-oriented gates ever sees it. These two subcommands are the shapes that
# reach it from an agent's Bash call.
_REF_OP_SUBS = frozenset(('merge', 'pull'))

# `git merge` / `git pull` options that consume a SEPARATE value token, which
# would otherwise be read as the first operand. The list is a FALSE-POSITIVE
# reducer, never a boundary: an option missing from it leaves its value in the
# operand list, where it either fails to resolve as a commit (merge), fails the
# remote-provenance test (pull), or trips the operand-count refusal — all of which
# BLOCK. Erring by omission is therefore fail-CLOSED.
#
# MEASURED, not recalled: this is the set `git merge -h` and `git pull -h` show
# taking a SEPARATE value (git 2.55.0). Options whose value is attached-optional
# (`--log[=<n>]`, `-S[<key-id>]`, `--signoff[=…]`, `--recurse-submodules[=…]`)
# are correctly absent — they are a single `-`-leading token the operand scan
# already skips. `-j/--jobs[=<n>]` is in that group and was WRONGLY listed here
# once: `git pull --jobs 4 origin` makes git read `4` as the remote and `origin`
# as the refspec, while skipping `4` made the gate validate `origin`'s provenance
# for a pull from somewhere else. Attached-optional options belong nowhere near
# this set.
# Attached-value forms (`--strategy=ours`, `-S<keyid>`) need no entry: they are a
# single `-`-leading token the operand scan already skips.
_REF_OP_VALUE_OPTS = frozenset((
    '-m', '--message', '-F', '--file', '-s', '--strategy',
    '-X', '--strategy-option', '--into-name', '--cleanup',
    '--upload-pack', '-o', '--server-option', '--depth', '--deepen',
    '--shallow-since', '--shallow-exclude', '--negotiation-tip',
    '--negotiation-restrict', '--negotiation-include', '--filter',
    '--refmap', '--submodule-prefix',
))

# `git merge` forms that move no branch ref BY FAST-FORWARD, so they fall outside
# #779's class and this detector reports nothing for them:
#   --abort/--continue/--quit  in-progress-merge controls, no new merge started
#   --squash                   stages a tree, ref untouched — the `git commit`
#                              that must follow is pre-commit-gate's to gate
#   --no-ff                    forces a MERGE COMMIT; a commit object exists, which
#                              is the separate class filed as #622 / #782
_MERGE_CONTROL_OPTS = frozenset(('--abort', '--continue', '--quit'))
# git's parse-options generates a `--no-` form for each of these, and it really
# does cancel them: `git merge --abort --no-abort --ff-only feature` reaches the
# merge (verified, git 2.55.0 — it fails on "No remote for the current branch",
# i.e. past option parsing). So the controls are LAST-WINS per flag like the ff
# and squash families, not one-way exits. There is no `--no-ff-only`.
_MERGE_CONTROL_NEG = frozenset('--no-' + o[2:] for o in _MERGE_CONTROL_OPTS)

# The two families that decide whether a merge can fast-forward at all. Both are
# LAST-WINS in git, so neither may be read as a one-way exit: `git merge --no-ff
# --ff-only x` fast-forwards, and `git merge --squash --no-squash x` is an
# ordinary merge again. Reading only the first occurrence reported "no operation"
# for both and waved them straight past the gate.
_MERGE_FF_OPTS = frozenset(('--ff', '--no-ff', '--ff-only'))
_MERGE_SQUASH_OPTS = frozenset(('--squash', '--no-squash'))

# PRE-SUBCOMMAND git global options that move the repo, the work tree, or the
# CONFIG the gate reads — everything in _GIT_VALUE_OPTS except `-C`, which
# _apply_global_c resolves properly. The gate evaluates the CWD repo's refs and
# `branch.<protected>.merge`, so any of these makes its answer describe a
# different repository than the one git will operate on:
#   git --git-dir=/other/.git --work-tree=/other merge feature
#   git -c branch.main.merge=refs/heads/feature pull origin
# Neither is resolvable from the command string, so both fail CLOSED.
_GIT_SCOPE_OPTS = frozenset(o for o in _GIT_VALUE_OPTS if o != '-C')

# Git subcommands that CANNOT write a ref or rewrite config. Everything else is
# treated as a potential writer — a DENYLIST of safe names rather than an
# allowlist of dangerous ones, because the dangerous set has no closed
# enumeration: an allowlist that named branch/checkout/reset/update-ref still
# missed `fast-import`, and would have missed the next one too. Inverting it
# makes the omission direction fail-CLOSED.
#
# Why this matters: the gate resolves its merge target at PreToolUse time, so any
# command that moves that target before the merge runs defeats the check
# (`git branch -f topic <unreviewed> && git merge topic`;
# `git config branch.main.merge … && git pull origin`). `fetch` is a writer too —
# it moves FETCH_HEAD and the remote-tracking refs — so the honest advice is to
# run the fetch and the merge as SEPARATE commands, which is what the gate says.
#
# `symbolic-ref` is deliberately NOT here: with a value it writes. Neither is
# `difftool`, which exists to run a CONFIGURED external command and can therefore
# write anything. The remaining members can still reach `core.pager`, which is
# configurable too — but only with a TTY, which a Bash tool call does not have,
# and setting it needs a `git config` this gate already refuses in the same
# command. That residual is named in ref-ff-gate.sh's header.
# A ref written WITHOUT a git subcommand at all (`echo <sha> > .git/refs/…`, a
# python script) is outside any command-word parser — the standing residual this
# module's docstring names, not something a bigger list could close.
_REF_SAFE_SUBS = frozenset((
    'blame', 'cat-file', 'check-ignore', 'check-mailmap', 'cherry',
    'count-objects', 'describe', 'diff', 'diff-files', 'diff-index',
    'diff-tree', 'for-each-ref', 'grep', 'help', 'log',
    'ls-files', 'ls-remote', 'ls-tree', 'merge-base', 'name-rev', 'rev-list',
    'rev-parse', 'shortlog', 'show', 'show-branch', 'show-ref', 'status',
    'var', 'verify-commit', 'verify-pack', 'verify-tag', 'version', 'whatchanged',
))

# Environment assignments that redirect the repo, the work tree, or the config
# git reads. `_command_argv` STRIPS assignment prefixes to reach the command word,
# so without this they were invisible and the gate validated the cwd repo while
# git operated elsewhere — and GIT_CONFIG_KEY_0=alias.m defines an alias the same
# way `-c` does. Unlike _REF_SAFE_SUBS this IS an enumeration, because git's
# scope/config environment is a closed documented set: matching every GIT_* would
# drag in GIT_AUTHOR_NAME and refuse ordinary commands for nothing.
_GIT_SCOPE_ENV_RE = re.compile(
    r'^(?:GIT_DIR|GIT_WORK_TREE|GIT_COMMON_DIR|GIT_NAMESPACE|GIT_INDEX_FILE'
    r'|GIT_OBJECT_DIRECTORY|GIT_ALTERNATE_OBJECT_DIRECTORIES'
    r'|GIT_CEILING_DIRECTORIES|GIT_DISCOVERY_ACROSS_FILESYSTEM'
    r'|GIT_CONFIG|GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM'
    r'|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_[0-9]+|GIT_CONFIG_VALUE_[0-9]+'
    r'|GIT_CONFIG_PARAMETERS'
    # Object-graph and ancestry semantics: replace refs and grafts change
    # WHICH commits are reachable, so the gate's is-ancestor answer and
    # git's can differ on the same two oids.
    r'|GIT_NO_REPLACE_OBJECTS|GIT_REPLACE_REF_BASE|GIT_SHALLOW_FILE'
    r'|GIT_GRAFT_FILE'
    # What git EXECUTES: the transport helper decides which objects a pull
    # actually brings back, and PATH/GIT_EXEC_PATH decide which git runs.
    r'|GIT_EXEC_PATH|GIT_SSH|GIT_SSH_COMMAND|GIT_PROXY_COMMAND'
    r'|GIT_ASKPASS|GIT_EXTERNAL_DIFF|PATH'
    # The transport's trust boundary: a proxy or a disabled certificate check
    # decides which server actually answers for `origin`, which is the whole
    # basis of the pull path's provenance rule.
    r'|GIT_SSL_[A-Z_]+|HTTPS?_PROXY|ALL_PROXY|NO_PROXY'
    r'|https?_proxy|all_proxy|no_proxy'
    # CDPATH changes where a RELATIVE `cd` lands, and a cd is what establishes
    # the repo the gate then inspects: `CDPATH=/other cd repo && git merge x`
    # enters /other/repo while the resolver reads `repo` from the cwd.
    r'|CDPATH'
    # HOME and XDG_CONFIG_HOME select which config FILES git reads, so they can
    # supply branch.<n>.merge or an alias just as GIT_CONFIG_* can.
    r'|HOME|XDG_CONFIG_HOME)\+?=')

# _command_argv walks PAST wrappers to reach the command word, discarding their
# options — so `env -C /other git merge topic` arrived looking like an ordinary
# merge in the caller's repo, and `env -u HOME git pull origin` like an ordinary
# pull while git read a different global config than the gate did. Resolving them
# would mean re-implementing each wrapper's grammar, so an unaccounted wrapper
# option makes the operation unresolvable instead — fail CLOSED. See
# _is_wrapper_chdir_opt for why that test is an inversion rather than a list.
# Wrappers that run git as ANOTHER USER, which changes HOME and therefore which
# global config, aliases and credentials git reads — a different answer from the
# one the gate computed, with no option needed to trigger it (`sudo git merge`).
# Basename-matched, like _WRAPPERS.
_IDENTITY_WRAPPERS = frozenset(('sudo', 'doas', 'su', 'runuser', 'setpriv'))

# Debris `split_segments` leaves when it splits a redirection on its operators:
# `git merge x 2>&1` yields a second segment of just `1`. Counting that as a
# companion command blocked an ordinary redirected merge.
_REDIR_ARTIFACT_RE = re.compile(r'^(?:\d+|[<>&|]+|\d*[<>]{1,2}&?\d*)$')

# At most this many unrecognized subcommands are reported for alias resolution.
# A command naming more than a handful is not a shape the gate needs to serve
# precisely, and an unbounded list would be an unbounded number of `git config`
# lookups inside a hook budget.
REF_OP_MAX_ALIAS_CANDIDATES = 5


def _is_git_scope_opt(tok):
    """True for a PRE-SUBCOMMAND git global option the gate cannot account for.

    Any of them, not an enumeration. Naming the ones that redirect the repo or
    the config (`--git-dir`, `-c`) left the ones that change git's SEMANTICS —
    `--no-replace-objects` alters which commits are reachable, so the gate's
    ancestry answer and git's can differ — and every attached spelling
    (`-c<key>=<value>`, `-C<path>`) had to be spelled out separately. Inverting it
    makes the omission direction fail-CLOSED and needs no list at all.

    A bare `-C` is the sole exemption: _apply_global_c resolves that one properly,
    and its VALUE is skipped by the caller's pairing, not by this predicate."""
    return tok.startswith('-') and tok != '-C' and tok != '-'

# Emitted in place of an operand the gate must not resolve. Leading-dash so that
# any caller which routes it through gate_classify_target() also rules it
# unresolvable rather than treating it as a ref name.
REF_OP_UNRESOLVABLE = '-unresolvable-ref-operand'

# Appended to a pull's operands as `-ff-mode=<--ff|--no-ff|--ff-only>`, carrying
# which fast-forward mode the command asked for. Leading-dash for the same reason
# as REF_OP_UNRESOLVABLE — no ref resolver will mistake it for a name. The gate
# needs both ends: `--no-ff` means the result is a merge COMMIT, and `--ff-only`
# is what lets it authorize a pull whose post-fetch oid it cannot see.
REF_OP_FF_PREFIX = '-ff-mode='


_REF_OP_VALUE_LONG = tuple(o for o in _REF_OP_VALUE_OPTS if o.startswith('--'))
_REF_OP_VALUE_SHORT = frozenset(
    o for o in _REF_OP_VALUE_OPTS if len(o) == 2 and not o.startswith('--'))

# Every long state option, for the same prefix matching. Git abbreviates these as
# freely as it does the value-taking ones, and an exact-match test left a latched
# flag in place: `git merge --squash --no-sq feature` is `--no-squash`, i.e. an
# ordinary merge, but read as an unrecognized flag it stayed "out of scope" and
# was allowed. The negated control forms are included because git generates them.
_MERGE_STATE_LONG = tuple(sorted(
    set(_MERGE_FF_OPTS) | set(_MERGE_SQUASH_OPTS)
    | set(_MERGE_CONTROL_OPTS) | set(_MERGE_CONTROL_NEG)))


def _resolve_state_opt(tok):
    """The state option `tok` names, following unambiguous abbreviation, or ''."""
    if tok in _MERGE_STATE_LONG:
        return tok
    if not tok.startswith('--') or '=' in tok:
        return ''
    hits = [o for o in _MERGE_STATE_LONG if o.startswith(tok)]
    return hits[0] if len(hits) == 1 else ''


# Short options whose argument is OPTIONAL and, when present, ATTACHED. In a
# cluster they make the remainder unreadable: everything after the letter is its
# value, or none of it is, and the command string does not say which.
_REF_OP_OPTARG_SHORT = frozenset(('-S', '-r'))


def _ambiguous_short_cluster(tok):
    """True for a short-option cluster whose reading is not decidable here."""
    if not tok.startswith('-') or tok.startswith('--') or len(tok) <= 2:
        return False
    return any('-' + ch in _REF_OP_OPTARG_SHORT for ch in tok[1:])


def _takes_separate_value(tok):
    """True when `tok` consumes the NEXT token as its value.

    Git accepts any unambiguous ABBREVIATION of a long option, so an exact-token
    set is evadable: `git merge --into reviewed-name feature` is `--into-name`,
    and reading `reviewed-name` as an operand turned a one-head merge into what
    looked like an octopus. A `--`-prefixed token that uniquely prefixes one
    value-taking long option is treated as that option.

    Abbreviations of the OUT-OF-SCOPE families (`--sq` for `--squash`, `--no-f`
    for `--no-ff`) deliberately get no such treatment: unrecognized, they leave
    the invocation IN scope, so the gate evaluates it instead of dismissing it —
    the fail-closed direction."""
    if tok in _REF_OP_VALUE_OPTS:
        return True
    if tok.startswith('--'):
        if '=' in tok:
            return False
        return len([o for o in _REF_OP_VALUE_LONG if o.startswith(tok)]) == 1
    # A CLUSTER of short options: git reads `-vm reviewed` as `-v -m reviewed`,
    # so the cluster consumes the next token whenever a value-taking letter is
    # LAST. Anywhere else the rest of the cluster is that option's attached value
    # (`-mfoo`), and nothing separate is consumed.
    if tok.startswith('-') and len(tok) > 2:
        body = tok[1:]
        for idx, ch in enumerate(body):
            if '-' + ch in _REF_OP_VALUE_SHORT:
                return idx == len(body) - 1
    return False


def _git_argvs(chunks):
    """Every git argv in the chunks, under each reading of its segment: exact, plus the
    folded ones when a git or launcher word is re-cased, as APFS runs it (#1326). A
    union, so a re-cased spelling is read at least as its lower-case one is."""
    segs = (seg for chunk in chunks for _op, seg in split_segments(chunk))
    for seg in segs:
        for fold in _case_readings(seg, 'git'):
            argv = _command_argv(seg, 'git', wrapper_operands=True, fold=fold)
            if argv and _is_exe(argv[0], 'git', fold):
                yield argv


def _alias_candidates(chunks):
    """Subcommand names in the command that could be config-defined aliases.

    A parser cannot see an alias that lives in a config FILE (`git config
    alias.m merge`, then `git m topic`), but the GATE can: it has the repo and can
    ask `git config --get alias.<name>`. So the detector reports every subcommand
    it does not recognize as read-only or as a merge/pull, and the gate resolves
    them. Real subcommands land here too (`commit`, `push`); they simply have no
    alias entry, so they cost one lookup and nothing else — which is why no list
    of git's own subcommands has to be maintained.

    Names are word-shaped by construction; any carrying whitespace or CR/LF is
    dropped rather than risking the gate's line-delimited protocol. Sorted for a
    stable emission, and capped — see REF_OP_MAX_ALIAS_CANDIDATES."""
    out = set()
    for argv in _git_argvs(chunks):
        sub = _unparen(_git_subcommand(argv)[0])     # an alias name cannot hold `)`
        if sub is None or sub in _REF_SAFE_SUBS or sub in _REF_OP_SUBS:
            continue
        if re.search(r'\s', sub):
            continue
        out.add(sub)
    return sorted(out)[:REF_OP_MAX_ALIAS_CANDIDATES + 1]


# Commands whose OPERANDS are environment names or assignments, so the whole
# segment has to be read rather than just its leading prefix.
# Verbs whose effect OUTLIVES their own segment — `export GIT_DIR=… && git merge`
# reaches the merge. Split from the PREFIX forms (`env X=1 cmd`, `X=1 cmd`), whose
# assignment applies to that one command only: treating both as whole-command
# blocked `HOME=/tmp git status && git merge topic`, where HOME never reaches the
# merge at all.
_ENV_PERSIST_VERBS = frozenset(('export', 'unset', 'declare', 'typeset',
                                'local', 'readonly', 'setenv', 'set'))



def _env_assignment_toks(seg):
    """The tokens of `seg` that are genuinely environment assignments.

    Reading EVERY token was wrong in the other direction: `git merge PATH=reviewed`
    merges a ref legitimately named `PATH=reviewed`, and matching it as an
    assignment blocked that merge outright. A bash assignment prefix is the
    LEADING run of assignment-shaped words; only for the env verbs does the rest
    of the segment carry them too."""
    toks = toks_once(seg)
    out = []
    i = 0
    while i < len(toks):
        t = toks[i]
        if _ASSIGN_TOK_RE.match(t) or _ENV_ASSIGN_TOK_RE.match(t):
            out.append(t)
            i += 1
            continue
        base = _bn_tok(t)
        if base in _ENV_PERSIST_VERBS:
            # `export`/`unset` take NAMES or assignments as operands, so the whole
            # segment is environment. `env` deliberately does NOT: its operands
            # after the utility name belong to that utility, and reading them all
            # made `env git merge PATH=reviewed` treat a legitimate ref as an
            # assignment. It falls through to the wrapper branch instead.
            return toks
        # A wrapper in any case (`ENV GIT_DIR=… git`): APFS runs it (#1326). The
        # persist verbs above are shell builtins, which bash matches exactly.
        wbase = _wrapper_base(t, True)
        if wbase in _WRAPPERS or wbase in _OPERAND_WRAPPERS or t.startswith('-'):
            # A wrapper or one of its options — `command env GIT_DIR=… git merge`
            # is still an assignment prefix, and stopping at `command` hid it.
            i += 1
            continue
        break      # the command word: anything after it is an operand
    return out


def _seg_env_scope(seg):
    """True when THIS segment's own command carries a scope/config assignment
    prefix (`GIT_DIR=… git merge x`, `env -i git merge x`)."""
    return any(_GIT_SCOPE_ENV_RE.match(t) for t in
               (*_env_assignment_toks(seg), *_listed_env(seg, toks_once(seg), 'git')))


def _c_operand_may_ifs_split(raw):
    """True iff a valued git-global operand's raw spelling may expand to >1 argv word.

    Distinct from `_word_may_split`: that treats every command substitution as
    unstable (value uncertainty for merge operands). A double-quoted
    `"$(pwd)"` / `"$DIR"` is always one word after expansion, so it cannot
    smuggle a `merge` subcommand into git's `-C <path> <command>` / `-c key=val
    <command>` grammar the way an unquoted `$SOMEDIR='/repo merge'` or
    `$CFG='k=1 merge'` can. Scope opacity is already reported via
    REF_OP_UNRESOLVABLE; this predicate is only about argv-count injection."""
    if raw is None:
        return True
    active, multi, _cmdsub = _active_spelling(raw)
    if multi:
        return True
    if active is None:
        return True
    if not active:
        return False
    if '$' in active or '`' in active:
        return True
    return _brace_expands(active) or _glob_expands(active)


def _decoded_operand_may_expand(op):
    """True when a decoded git-global operand may still expand without raws.

    Adjacent-quote debris can leave a literal `'` inside the decoded value
    (`x.y='$CFG`), so `_c_operand_may_ifs_split` treats `$CFG` as quoted while
    the real shell still expands it. Any `$` / backtick in the decoded operand
    therefore fails closed when raw provenance is missing (#838 dq-raws-skip).
    Fully literal values (`x.y=foo`) stay False so missing raws do not
    over-block (#838 literal-align HIGH).
    """
    if op is None:
        return True
    if '$' in op or '`' in op:
        return True
    return _c_operand_may_ifs_split(op)


def _attached_global_value_may_vanish(tok, raw=None):
    """True when an attached short valued git global's VALUE may expand to empty.

    `git -CVAL cmd` is attached-value form, but an empty VALUE collapses the
    word to a bare `-C`, which then OWNS the next word as its value and
    promotes the word after it to the subcommand:
    `git "-C$DIR" branch merge feature` → `git -C branch merge feature`.
    Quoting does NOT prevent that — a double-quoted `"$DIR"` still expands to
    nothing — so this is independent of IFS splitting, which is exactly why
    `_c_operand_may_ifs_split` alone missed it (#838 attached-empty HIGH).

    `raw` is the pre-rejoin spelling when available: a single-quoted `$DIR`
    never expands, so it cannot vanish and stays allowed. Without raws there is
    no provenance to clear it, so fail closed.
    """
    if not (len(tok) > 2 and tok[0] == '-' and not tok.startswith('--')
            and tok[:2] in _GIT_VALUE_OPTS):
        return False
    if not _env_tok_is_pure_expansion_seq(tok[2:]):
        return False
    if raw is None:
        return True
    return _raw_has_expandable_dollar(raw)


def _git_pre_subcmd_may_ifs_split(argv, raw_argv, fold=False):
    """True when a git argv's pre-subcommand valued globals may IFS-split.

    Shared by the direct `_any_git_c_may_ifs_split` walk and by the env -S
    insertion path, which must consult pre-rejoin raws so a whitespace-bearing
    live `$CFG` is not cleared by boundary quoting (#838 ws-live HIGH).

    When `raw_argv` is None, fail closed only if the decoded operand may still
    expand — not for fully literal globals whose adjacent quotes merely break
    raw alignment (#838 literal-align HIGH / dq-raws-skip).

    An attached valued global whose VALUE may expand to empty also fails
    closed: that flips `-CVAL` into separate-value `-C` and hands it the next
    word, with no word-splitting involved (#838 attached-empty HIGH).
    """
    if not argv or not _is_exe(argv[0], 'git', fold):
        return False
    _sub, sub_idx = _git_subcommand(argv)
    if sub_idx is None:
        sub_idx = len(argv)
    k = 1
    while k < sub_idx:
        tok = argv[k]
        if tok in _GIT_VALUE_OPTS:
            if k + 1 >= sub_idx:
                return True
            if raw_argv is None:
                if _decoded_operand_may_expand(argv[k + 1]):
                    return True
            elif _c_operand_may_ifs_split(_raw_spelling(raw_argv, k + 1)):
                return True
            k += 2
            continue
        # Attached short valued globals: -cVAL and -CVAL alike (#838 attached -C).
        if (len(tok) > 2 and tok[0] == '-' and not tok.startswith('--')
                and tok[:2] in _GIT_VALUE_OPTS):
            raw_tok = None if raw_argv is None else _raw_spelling(raw_argv, k)
            if raw_argv is None:
                if _decoded_operand_may_expand(tok[2:]):
                    return True
            elif _c_operand_may_ifs_split(raw_tok):
                return True
            # A vanishing attached value flips `-CVAL` into separate-value
            # `-C`, which then owns the next word (#838 attached-empty HIGH).
            if _attached_global_value_may_vanish(tok, raw_tok):
                return True
            k += 1
            continue
        if tok.startswith('--') and '=' in tok:
            name, _, val = tok.partition('=')
            if name in _GIT_VALUE_OPTS:
                if raw_argv is None:
                    if _decoded_operand_may_expand(val):
                        return True
                elif _c_operand_may_ifs_split(_raw_spelling(raw_argv, k)):
                    return True
                k += 1
                continue
        # Any OTHER pre-subcommand option token: a live expansion glued to a
        # valueless global (`git --no-pager$X branch`, X=' merge') splits into
        # a new subcommand, and even a quoted one can turn the flag into a
        # valued global (`"-$X"`, X=C) that swallows the next word (#858 Codex).
        if _pre_subcmd_flag_may_expand(
                tok, None if raw_argv is None else _raw_spelling(raw_argv, k)):
            return True
        k += 1
    return False


def _pre_subcmd_flag_may_expand(tok, raw):
    """True when a non-valued pre-subcommand git option token may expand.

    Without raws, fall back to the decoded token (fully literal flags stay
    False). With raws, any unquoted or double-quoted `$`/backtick, or an
    unquoted glob/brace, fails closed."""
    if raw is None:
        return _decoded_operand_may_expand(tok)
    return _raw_has_expandable_dollar(raw) or _c_operand_may_ifs_split(raw)



def _assignment_value_may_ifs_split(raw):
    """True iff an env-utility `NAME=val` ARG may IFS-split into >1 argv words.

    Analyze the COMPLETE raw assignment token so quote context spans '=' —
    `"GIT_DIR=$D"` is one word, but `"GIT_DIR=$@"` / `"GIT_DIR=${a[@]}"` still
    multi-word inside double quotes (#858 Codex). Bare shell assignment
    prefixes are NOT checked here — bash does not word-split those values."""
    if raw is None or '=' not in raw:
        return True
    return _c_operand_may_ifs_split(raw)


# Characters the env walk below may read for one command. It restarts at every env
# word, and a launcher's argv is lexed again at each one, so a long run of either is
# quadratic and could outlast the 10 s hook timeout, which lets the command through
# (#1351). Past this it refuses instead.
_ENV_WALK_MAX_CHARS = 1 << 20


def _env_argv_may_ifs_split(toks, raws=None, _depth=0, trust_git_raws=None, fold=False,
                            *, work):
    """True when env(1) option/assignment argv may IFS-split an assignment value.

    Same ownership walk as `_env_commands_from_opt_argv`: `-S` / `--split-string`
    payloads are split-string tokenized and scanned (attached `-SGIT_DIR=$D …`
    must not be mistaken for an `ENV_ASSIGN` name), nested `-S` recurses, and
    non-S value options (`-u`, `-iu`, `-C`, …) still check their operand for
    expansion before skipping so `env -C $D git branch` cannot hide a merge
    (#838 PR HIGH).

    When the parent walk had aligned outer-shell raws, the utility remainder is
    also scanned for git valued globals using pre-rejoin insertion raws so a
    whitespace-bearing live `$CFG` cannot hide behind boundary quoting
    (#838 ws-live HIGH). Nested `env` utilities recurse with those same
    pre-rejoin tokens/raws before the Git-global check (#838 S-ws-nested HIGH).
    Non-env wrappers (`timeout`, …) peel to `git` via `_command_argv`, then
    scan for a nested `env` only in the wrapper prefix before that command
    word — never Git operands after `log --` (#838 timeout-bs / env-operand).
    If those insertion raws cannot be aligned, still call
    `_git_pre_subcmd_may_ifs_split` with `None` so valued globals fail closed
    instead of skipping (#838 raws-failclosed HIGH). Untrusted walks that still
    carry aligned raws (`trust_git_raws=False` and `raws is not None`) skip that
    pass — tokenize debris must not false-trigger on intentional quote nesting
    — except when payload-local raws show a real shell-quoted live `$` that
    `_env_S_live_ifs_raw` exposes (#838 env-quote-dash HIGH). Unaligned raws
    (`raws is None`) must still be scanned even when `trust_git_raws=False`:
    `_env_S_dq_keep_expand` can hide `$` from the post-rejoin operand check
    (#838 dq-raws-skip HIGH). That scan fails closed only when the decoded
    operand may expand — fully literal adjacent-quote debris must not
    over-block (#838 literal-align HIGH). Standalone env `-` (clear-environ)
    is skipped so following assignments are still scanned (#838 env-dash HIGH).
    """
    if _depth >= 6 or not toks:
        return False
    # [characters read so far], shared by the whole command. Raw spellings count too:
    # quotes can make one far longer than the word it decodes to.
    work[0] += (len(toks) + sum(map(len, toks))
                + sum(map(len, filter(None, raws or ()))))
    if work[0] > _ENV_WALK_MAX_CHARS:
        return True
    if trust_git_raws is None:
        trust_git_raws = raws is not None
    skip_value = False
    k = 0
    while k < len(toks):
        a = _env_canon_long(toks[k])
        if skip_value:
            raw = raws[k] if raws is not None and k < len(raws) else a
            if _c_operand_may_ifs_split(raw):
                return True
            skip_value = False
            k += 1
            continue
        if a == '--':
            k += 1
            continue
        # Standalone `-` is env(1) clear-environ, not the utility — keep
        # scanning assignments (`env - GIT_DIR=$D git branch`; #838 env-dash).
        if a == '-':
            k += 1
            continue
        if a.startswith('-') and a not in ('-', '--'):
            # Before ENV_ASSIGN: `-SGIT_DIR=$D…` matches ^[^=]+= but is -S.
            payload = _env_S_payload(a, toks, k)
            if payload is not None:
                if a == '--split-string' or _env_opt_takes_separate_value(a):
                    rest = list(toks[k + 2:])
                    rest_raws = (list(raws[k + 2:])
                                 if raws is not None else None)
                else:
                    rest = list(toks[k + 1:])
                    rest_raws = (list(raws[k + 1:])
                                 if raws is not None else None)
                inserted_base = _env_S_tokenize(payload)
                if inserted_base is None:
                    # Cannot embed without colliding — fail closed
                    # (#838 exhausted-PUA HIGH).
                    return True
                inserted = inserted_base + rest
                ins_raws = _env_S_ins_raws(
                    payload, _env_S_operand_raw(a, k, raws))
                if raws is None:
                    # Unaligned OUTER raws: payload-local raws aligning says
                    # nothing about an outer `$CFG` that expanded into the -S
                    # operand, so do not let them stand in for provenance —
                    # None keeps the child's valued-global scan fail-closed
                    # (#858 cubic P1).
                    combined_raws = None
                elif ins_raws is not None and rest_raws is not None:
                    combined_raws = list(ins_raws) + rest_raws
                elif ins_raws is not None and not rest:
                    combined_raws = list(ins_raws)
                else:
                    combined_raws = None
                # Only trust git-global raws from -S when THIS walk had aligned
                # outer-shell spellings; otherwise quote-nesting debris can look
                # like a live `$CFG` (#838 quoted-literal allow). Missing
                # insertion raws still fail closed under that trust bit.
                # Promote trust when payload-local raws are a real shell-quoted
                # spelling with a live `$` that `_env_S_live_ifs_raw` exposes —
                # parent outer alignment may be absent for nested dq while the
                # dollar is still live (#838 env-quote-dash / quote-protection).
                child_trust = bool(trust_git_raws and raws is not None)
                if (not child_trust and ins_raws is not None):
                    local = _raw_tokens(payload)
                    if (local is not None
                            and len(local) == len(ins_raws)):
                        for lr, ir in zip(local, ins_raws):
                            if (lr and lr[0] in '"\''
                                    and _raw_has_expandable_dollar(lr)
                                    and _c_operand_may_ifs_split(ir)):
                                child_trust = True
                                break
                return _env_argv_may_ifs_split(
                    inserted, combined_raws, _depth + 1,
                    trust_git_raws=child_trust, fold=fold, work=work)
            if a.startswith('--') or not (
                    _ASSIGN_TOK_RE.match(a) or _ENV_ASSIGN_TOK_RE.match(a)):
                # Shared with `_env_split_string_payloads`: clustered `-iu X`
                # consumes X so the following GIT_DIR=$D assignment is still
                # scanned (#858 / #838 combined-option bypass).
                if _env_opt_takes_separate_value(a):
                    skip_value = True
                else:
                    # Attached value (`-C$D`, `--chdir=$D`) is not skip_value,
                    # but the operand still needs the expansion check. Pass the
                    # complete raw token — slicing by decoded offsets corrupts
                    # quote context (`-"C"$D` vs `"-C$D"`; #838 raw-token HIGH).
                    raw = (raws[k] if raws is not None and k < len(raws)
                           else a)
                    has_attached = False
                    if a.startswith('--') and '=' in a:
                        # ANY attached long value, not only the required-value
                        # ones: `--block-signal[=SIG]` & co. take an OPTIONAL
                        # attached value that splits just as well (#858 Codex).
                        has_attached = True
                    else:
                        idx = _env_first_value_opt_index(a)
                        if idx is not None and idx < len(a) - 2:
                            has_attached = True
                    if has_attached and _c_operand_may_ifs_split(raw):
                        return True
                k += 1
                continue
        if _ASSIGN_TOK_RE.match(a) or _ENV_ASSIGN_TOK_RE.match(a):
            # ANY env assignment can inject words — not only GIT_* scope.
            raw = raws[k] if raws is not None and k < len(raws) else a
            if _assignment_value_may_ifs_split(raw):
                return True
            k += 1
            continue
        break
    # Utility argv after env options — including -S insertions. Nested env
    # wrappers must recurse with pre-rejoin tokens/raws before the Git-global
    # check, or `env -S "env GIT_DIR='$D ' git branch"` stops at `env` and
    # drops expansion provenance (#838 S-ws-nested HIGH). Non-env wrappers
    # (`timeout`, `nice`, …) must reach those same checks: peel to `git` via
    # `_command_argv` first so `env -S "timeout 5 git -c 'x.y=$CFG ' branch"`
    # no longer stops at `timeout` (#838 timeout-bs HIGH), then scan for a
    # nested `env` only in the wrapper PREFIX before that git command word.
    # A full-util scan would treat `git log -- env X=$D` as a launcher and
    # false-block a read-only command (#838 env-operand HIGH). Cannot use
    # `_command_argv(..., 'env')` for the nested-env stop — `env` is itself a
    # `_WRAPPERS` member and an outer operand-wrap latch would consume the git
    # words. Then consult pre-rejoin raws so whitespace-bearing live `$CFG` is
    # not cleared by boundary quoting on rejoin (#838 ws-live HIGH). When
    # insertion raws cannot be aligned, pass None so valued globals fail closed
    # rather than skipping (#838 raws-failclosed HIGH / commit FAIL of
    # 790311ca). Unaligned raws also fail closed when trust_git_raws is False
    # — dq boundary quoting must not skip this check (#838 dq-raws-skip HIGH).
    if k < len(toks):
        util = toks[k:]
        util_raws = raws[k:] if raws is not None else None
        if _wrapper_base(util[0], fold) == 'env':
            nested_raws = (util_raws[1:] if util_raws is not None else None)
            if _env_argv_may_ifs_split(
                    util[1:], nested_raws, _depth + 1,
                    trust_git_raws=trust_git_raws, fold=fold, work=work):
                return True
        else:
            base0 = _wrapper_base(util[0], fold)
            if ((base0 in _WRAPPERS and base0 != 'env')
                    or base0 in _OPERAND_WRAPPERS
                    or base0 in _SCOPED_WRAPPERS):
                peel_seg = (' '.join(util_raws) if util_raws is not None
                            else ' '.join(util))
                to_git = _command_argv(
                    peel_seg, 'git', with_raw=True, wrapper_operands=True,
                    fold=fold)
                # Nested env only in the peel prefix — never Git operands after
                # the command word (`git log -- env X=$D`; #838 env-operand).
                git_idx = None
                if to_git[0]:
                    for i, t in enumerate(util):
                        if (_is_exe(t, 'git', fold)
                                and _is_exe(to_git[0][0], 'git', fold)):
                            git_idx = i
                            break
                prefix = util if git_idx is None else util[:git_idx]
                for i, t in enumerate(prefix):
                    if _wrapper_base(t, fold) == 'env':
                        nested_raws = (util_raws[i + 1:]
                                       if util_raws is not None else None)
                        if _env_argv_may_ifs_split(
                                util[i + 1:], nested_raws, _depth + 1,
                                trust_git_raws=trust_git_raws, fold=fold, work=work):
                            return True
                        break
                if to_git[0]:
                    util = to_git[0]
                    # Keep fail-closed None when the parent walk had no raws;
                    # re-lexed peel raws are only trusted from real util_raws.
                    util_raws = (to_git[1] if util_raws is not None
                                 else None)
        # `bash -c '<script>'`: scan the script body, not the atomic argv word.
        # Env may expand `${VAR}` into that word before the interpreter re-parses
        # it; treating the script as opaque missed quote-breaking CFG (#838
        # shell-c / PR HIGH). Prefer pre-rejoin raws when present.
        if util and _interpreter_name(util[0]) is not None:
            for j in range(1, len(util)):
                if not _is_c_option(util[j]):
                    continue
                for pi in range(j + 1, len(util)):
                    script = util[pi]
                    if (util_raws is not None and pi < len(util_raws)
                            and util_raws[pi] is not None):
                        script = util_raws[pi]
                    # A whole parse costs several times a walk over the same text.
                    work[0] += 256 + 8 * len(script)
                    if (work[0] > _ENV_WALK_MAX_CHARS
                            or _any_git_c_may_ifs_split(script, work)):
                        return True
                break
        if trust_git_raws or raws is None:
            if _git_pre_subcmd_may_ifs_split(util, util_raws, fold):
                return True
    return False


def _scope_env_may_ifs_split(seg, fold, work):
    """True when an `env` utility assignment ARG may IFS-split a merge in.

    Bare `GIT_DIR=$D git …` is a shell assignment prefix — no word-split — so
    it is out of scope. `env GIT_DIR=$D git branch`, `env -u X GIT_DIR=$D git
    branch`, `env -- GIT_DIR=$D git branch`, nested `env env …`, ordinary
    `env X=$D git branch`, and packed `env -S …` / `env -S"…"` insertions ARE
    argv words — an unquoted value with IFS whitespace injects merge
    (#858 Codex / #838).

    Only an `env` that appears BEFORE any non-assignment git-shaped token
    counts: `git log -- env GIT_DIR=$D` places `env` after the executable as a
    path operand. Assignment values ending in `/git` (`X=/git`) are not
    executables. `_any_git_c_may_ifs_split` still requires the segment to run
    git (directly or via `-S` packing) before treating this as a refuse."""
    toks = toks_once(seg)
    raws = _raw_tokens(seg)

    def _nonassign_git_idx():
        """Index of the first real git executable in toks, or len(toks).

        Value-taking env option operands (`env -u git …`) are not executables
        (#838 PR unset-git HIGH). One pass per segment, not one per env word (#1351).
        """
        skip_value = False
        i = 0
        while i < len(toks):
            t = toks[i]
            if skip_value:
                skip_value = False
                i += 1
                continue
            if _ASSIGN_TOK_RE.match(t) or _ENV_ASSIGN_TOK_RE.match(t):
                i += 1
                continue
            if _is_exe(t, 'git', fold):
                return i
            if _wrapper_base(t, fold) == 'env':
                # Walk this env's options so `-u git` is not a git command.
                i += 1
                while i < len(toks):
                    a = _env_canon_long(toks[i])
                    if skip_value:
                        skip_value = False
                        i += 1
                        continue
                    if a == '--':
                        i += 1
                        break
                    if a == '-':
                        i += 1
                        continue
                    if a.startswith('-') and a not in ('-', '--'):
                        if _env_S_payload(a, toks, i) is not None:
                            if (a == '--split-string'
                                    or _env_opt_takes_separate_value(a)):
                                i += 2
                            else:
                                i += 1
                            break
                        if _env_opt_takes_separate_value(a):
                            skip_value = True
                        i += 1
                        continue
                    break
                continue
            i += 1
        return len(toks)

    for start, tok in enumerate(toks[:_nonassign_git_idx() + 1]):
        # Same assignment-first order as `_env_assignment_toks`: basename of
        # `X=/env` is `env`, but a shell assignment is not the env(1) wrapper
        # (#858 Codex false-positive over-block on `X=/env GIT_DIR=$D git log`).
        if _ASSIGN_TOK_RE.match(tok) or _ENV_ASSIGN_TOK_RE.match(tok):
            continue
        if _wrapper_base(tok, fold) != 'env':
            continue
        sub_raws = raws[start + 1:] if raws is not None else None
        if _env_argv_may_ifs_split(toks[start + 1:], sub_raws, _depth=0, fold=fold,
                                   work=work):
            return True
    return False


def _env_split_packs_git(seg, fold=False):
    """True when an `env -S` insertion resolves to a git utility argv."""
    for packed in _env_split_string_payloads(seg):
        argv, _raw = _command_argv(packed, 'git', with_raw=True,
                                   wrapper_operands=True, fold=fold)
        if argv and _is_exe(argv[0], 'git', fold):
            return True
    return False


def _any_git_c_may_ifs_split(cmd, work=None):
    """True when any pre-subcommand valued git-global may IFS-split.

    Name kept for the gate's import. Covers every `_GIT_VALUE_OPTS` spelling
    (`-C`/`-c`/`--git-dir`/…, attached `-c<val>`/`-C<val>`, attached `--git-dir=$D`):
    unquoted `--git-dir=$D` with D='.git merge' becomes `--git-dir=.git merge`
    the same way unquoted `-c $CFG` injects merge (#858 Codex). Also covers
    outer `env -S` packing where `_command_argv` is empty but the insertion
    runs git with an IFS-splitting assignment (#838). `work` carries the caller's
    walk budget into a nested `bash -c` script (#1351)."""
    if work is None:
        work = [0]
    for chunk in _all_chunks(cmd):
        # Every reading the ref-op walk takes, so a re-cased git or launcher is
        # refused as its lowercase spelling is (#1326).
        for seg, fold in ((s, f) for _op, s in split_segments(chunk)
                          for f in _case_readings(s, 'git')):
            argv, raw_argv = _command_argv(seg, 'git', with_raw=True,
                                           wrapper_operands=True, fold=fold)
            runs_git = bool(argv) and _is_exe(argv[0], 'git', fold)
            if not runs_git:
                # Packed `env -S "GIT_DIR=$D git …"`: utility is inside -S.
                if (_scope_env_may_ifs_split(seg, fold, work)
                        and _env_split_packs_git(seg, fold)):
                    return True
                continue
            if _scope_env_may_ifs_split(seg, fold, work):
                return True
            if _git_pre_subcmd_may_ifs_split(argv, raw_argv, fold):
                return True
    return False


def _literal_c_target(argv, raw_argv, sub_idx):
    """The pre-subcommand `git -C` operand when it is an absolute plain literal,
    '' when the invocation has none, or None when it cannot be trusted.

    Rejects a chained `-C` (git applies them in order, and only the first is
    absolute by construction), a dangling one, and — via `_abs_cd_target` — any
    relative, `..`-bearing, tilde, glob, whitespace or CR/LF operand, plus a live
    or literal `$(...)`, which `_mask_literal_substitution` re-quotes so both
    spellings still carry the `$` that predicate refuses."""
    seen = ''
    k = 1
    while k < sub_idx:
        if argv[k] != '-C':
            k += 1
            continue
        if seen:            # a chained `-C`; only the first is absolute
            return None
        if k + 1 >= sub_idx:  # dangling `-C` with no operand before the subcommand
            return None
        if raw_argv is None:  # no raw spelling to check the operand against
            return None
        seen = _abs_cd_target(_mask_literal_substitution(
            argv[k + 1], _raw_spelling(raw_argv, k + 1)))
        if not seen:
            return None
        k += 2
    return seen


def _lead_cd_target(chunks):
    """The ABSOLUTE literal target of the command's ONLY `cd` when that cd is the
    FIRST segment of the main chunk, else '' (no exemption).

    That one shape — `cd /repo && git … && git merge …` — is the one the literal
    merge/pull scan already accounts for: it precedes every git word, so it is the
    cd the scan folds into the match's own target_dir. Every other placement is
    not accounted for anywhere. `git merge HEAD && cd /other && git zz feature`
    is the case that matters: the scan matches the merge BEFORE reaching the cd,
    so the cd lands in neither target_dir NOR untrusted_cd (verified — both come
    back empty), and only the companion refusal catches it, which sits AFTER the
    consent exits. With a skip file armed it would have been waved through while
    `zz` resolved in /other.

    The TARGET, not just a yes/no, because the exemption has to survive the
    agreement test: under a leading `cd /repo`, an invocation with no `-C` runs in
    /repo, so reading it as '' made `cd /repo && git merge HEAD && git -C /repo zz
    feature` look like two disagreeing scopes and refused a command that resolves
    statically to one directory. Absolute literals only (_abs_cd_target), for the
    reasons that predicate documents — a relative operand is subject to CDPATH,
    so it cannot be compared against a `-C` faithfully."""
    if sum(len(_all_cds(c)) for c in chunks) != 1:
        return ''
    segs = list(split_segments(chunks[0]))
    # '&&'-joined, like every other trusted cd in this module. A `cd /x` reached
    # through '|' runs in a pipeline SUBSHELL and one behind '||'/'&' may not run
    # at all, so neither moves the shell for what follows — the ambiguous forms
    # effective_cwd documents. Reporting /x as the scope for those would be a
    # guess, and here a wrong scope makes two invocations AGREE that should not.
    if len(segs) < 2 or segs[1][0] != '&&':
        return ''
    # Only a segment that literally starts with the word `cd`. A grouped cd —
    # `( cd /x ) && git zz` runs in a SUBSHELL, so the git after it still runs in
    # the session repo; reporting /x would resolve the alias in the wrong
    # repository (#858 Codex P1). An allowlist, not a `(`/`{` blacklist: leading
    # negation (`! ! ( cd /x )`) and every other prefix form get no exemption
    # either — cheaper than modelling which forms persist the cwd.
    if not re.match(r'cd[ \t]', segs[0][1].lstrip()):
        return ''
    target = _cd_target_loose(segs[0][1])
    return _abs_cd_target(target) if target is not None else ''


def _static_alias_scope(chunks, cd_poisons=True):
    """The ONE directory the gate may resolve alias names in, or None to refuse.

    _alias_candidates reports NAMES only, with no scope attached, and the gate
    resolves them against a single repository — so `cd /other && git m topic`
    would have it read `alias.m` from the wrong config. A LITERAL absolute
    `git -C` is the one scope change it can follow: that is exactly the
    repository git will use, and `_has_unaccounted_global` already exempts the
    same token on the merge path for the same reason (#812). Returned as the
    target_dir, which `gate_resolve_repo_dir` already anchors on.

    Refused: a relative or mid-command `cd`, a `-C` in a NESTED chunk (`_apply_global_c` does not
    honour that one for scoping either), an operand `_literal_c_target` will not
    vouch for, and — as much as opacity — invocations that DISAGREE about the
    target. `git -C /other worktree list && git m feature` runs `m` in the cwd
    repo, so anchoring on /other would hide the cwd's own `alias.m = merge`.
    A leading absolute `cd /repo &&` is NOT refused when `cd_poisons` is False:
    `_lead_cd_target` already accounts for that one shape (#838).

    `cd_poisons` is False on the LITERAL-merge path, where the caller already has
    its own cd handling: the scan folds a trusted `&&`-joined `cd` into the
    match's target_dir, and reports an unproven one separately for
    gate_resolve_repo_dir to refuse. Re-refusing it here bought nothing and cost
    two things — `cd /repo && git fetch origin && git merge feature` flipped from
    the empty-declaration exit to a block, and where it still blocked it did so
    with the merge-operand message instead of the companion one, whose own text
    reads "A leading cd is fine — it only scopes the command". Explaining the
    wrong thing is the class #812 was filed about. The `-C` disagreement, which
    the caller does NOT handle, still refuses on both paths. It buys exactly the
    LEADING cd (_lead_cd_only) and nothing else: disabling the cd test wholesale
    let a mid-command `cd` move scope for a later alias word invisibly."""
    lead = _lead_cd_target(chunks) if not cd_poisons else ''
    scope = None
    for depth, chunk in enumerate(chunks):
        if _all_cds(chunk) and not lead:
            return None
        for _op, seg, fold in ((o, s, f) for o, s in split_segments(chunk)
                               for f in _case_readings(s, 'git')):
            # Every reading of a re-cased git or launcher word, as APFS runs it (#1326).
            argv, raw_argv = _command_argv(seg, 'git', with_raw=True,
                                           wrapper_operands=True, fold=fold)
            if not argv or not _is_exe(argv[0], 'git', fold):
                continue
            sub, sub_idx = _git_subcommand(argv)
            # The same three tests the MERGE path applies to this exemption
            # (_scan_ref_op), for the same reason: a `-C` says where git RUNS, and
            # `--git-dir=`/`-c`/an env assignment says which CONFIG it reads, so
            # anchoring the alias lookup on the `-C` alone would resolve
            # `alias.zz` from a config the command will not use. Every shape is
            # already refused upstream — an unrecognized subcommand carrying one
            # yields REF_OP_UNRESOLVABLE before this arm is reached, verified —
            # so this is defense in depth, and it keeps the exemption's safety
            # margin equal on both paths rather than leaving one to a distant
            # caller.
            # Carrying the upstream arm's qualifier too, not just its tests. Without
            # `sub not in _REF_SAFE_SUBS` a global on a READ-SAFE subcommand poisoned
            # the whole command whenever any alias candidate appeared elsewhere:
            # `git --no-pager diff && git add -A` blocked, with the merge-operand
            # message, where it used to exit 0. It buys nothing either — all three
            # tests are per-invocation, so a prefix on `git diff` cannot change where
            # `add` resolves.
            if (sub is not None and sub not in _REF_SAFE_SUBS
                    and (_has_unaccounted_global(argv, sub_idx)
                         or _wrapper_chdir_in_prefix(seg, argv)
                         or _seg_env_scope(seg))):
                return None
            here = _literal_c_target(argv, raw_argv, sub_idx)
            if here is None or (here and depth):
                return None
            # Under an exempted leading `cd`, an invocation with no `-C` runs in
            # that directory — not in the session cwd — so it must be compared as
            # such or it reads as disagreeing with an equivalent absolute `-C`.
            # MAIN chunk only. A nested chunk's ordering relative to the cd is not
            # decidable here, and the redirection forms attached to a `cd` run
            # BEFORE the directory changes: in `cd /other > >(git merge feature)`
            # the nested merge runs in the SESSION repo while this would attribute
            # it to /other, and both words being recognised subcommands leaves
            # UNKNOWN_CANDIDATES empty, so /other's skip file could authorize a
            # move of the session repo's protected ref. Refuse instead.
            if lead and depth:
                return None
            here = here or lead
            if scope is not None and scope != here:
                return None
            scope = here
    return scope or ''


def _alias_scope_exec_override(chunks):
    """True when an alias-candidate git invocation carries a prefix that can
    change WHICH git runs, or inject words ahead of it — not merely which repo.

    The gate's deferred empty-kind arm clears builtin-only candidates because a
    builtin cannot be an alias. That holds only when the builtin runs in the
    git the parser saw, with the argv the parser saw. Two prefix shapes defeat
    it (#858 Codex P1), and both were refused before the #838 relaxation:
    a PATH assignment (`PATH=/tmp git branch` runs /tmp/git), and a wrapper
    prefix word whose unquoted expansion can word-split
    (`timeout --signal=$D 5 git branch` with D='TERM 5 /usr/bin/git merge').
    Quoted operands (`env -C "$D" git branch`) and plain scope assignments stay
    on the deferred path, as the #838 fix intends. No read-safe exemption: the
    visible subcommand proves nothing once the prefix can replace the whole
    command (`timeout --signal=$D 5 git log` with D='TERM 5 bash -c git${IFS}merge
    ${IFS}feature'), the same reason the gate's IFS-split arm ignores
    UNRESOLVABLE for `git -c $CFG log`."""
    def names_path(t):
        # `(PATH=/tmp git …)` fuses the group opener onto the assignment
        # (#858 cubic P1); strip it before reading the name.
        u = t.lstrip('({')
        return '=' in u and u.partition('=')[0].rstrip('+') == 'PATH'

    # ponytail: per-segment only. A PATH set by an EARLIER statement
    # (`PATH=/tmp; git status`) is a pre-existing gap on main too; modelling
    # which statements persist PATH needs subshell-scope tracking — see the
    # follow-up issue linked from #858.
    for chunk in chunks:
        for _op, seg, fold in ((o, s, f) for o, s in split_segments(chunk)
                               for f in _case_readings(s, 'git')):
            argv = _command_argv(seg, 'git', wrapper_operands=True, fold=fold)
            if not argv or not _is_exe(argv[0], 'git', fold):
                continue
            toks = toks_once(seg)
            raws = _raw_tokens(seg)
            gidx = max(0, len(toks) - len(argv))
            # Any prefix word, not just leading assignments: `env -u X
            # PATH=/tmp git` and `timeout 5 env PATH=/tmp git` set PATH after
            # a wrapper operand, where _env_assignment_toks has stopped.
            # `PATH+=/tmp` (bash append) names PATH too.
            path_set = (any(names_path(t) for t in _env_assignment_toks(seg))
                        or any(names_path(t) for t in toks[:gidx]))
            # Exempt only `PATH=/x /abs/git`: nothing is looked up on PATH. A
            # wrapper in the prefix is itself looked up (`PATH=/tmp timeout 5
            # /usr/bin/git` runs /tmp/timeout), so that stays refused.
            # Same `(`/`{` normalisation as names_path, so
            # `(PATH=/tmp /usr/bin/git …)` keeps the exemption.
            if path_set and not ('/' in argv[0] and all(
                    _ASSIGN_TOK_RE.match(t.lstrip('({')) or not t.lstrip('({')
                    for t in toks[:gidx])):
                return True
            if raws is None or len(raws) != len(toks):
                if gidx:
                    return True   # prefix present, spelling unknown: fail closed
                continue
            k = 0
            while k < gidx and _ASSIGN_TOK_RE.match(toks[k]):
                k += 1            # shell prefix assignments are not word-split
            if any(_c_operand_may_ifs_split(r) for r in raws[k:gidx]):
                return True
    return False


@_past_comments(lambda got, other: got or other())
def git_words_unclear(cmd):
    """Whether a prefix or an unquoted operand can change which git command runs, so that the
    word the gate sees as a builtin proves nothing."""
    return _alias_scope_exec_override(_all_chunks(cmd)) or _any_git_c_may_ifs_split(cmd)


def _has_git_scope_env(chunks):
    """True when a scope/config assignment OUTLIVES its own segment.

    Only the persisting forms: `export GIT_DIR=/other/.git && git merge topic`
    reaches the merge, and so does a bare `GIT_DIR=/x` statement. A PREFIX
    assignment binds one command, so it is checked per-segment by _seg_env_scope
    instead — reading it whole-command blocked `HOME=/tmp git status && git merge
    topic`, where HOME never reaches the merge."""
    for chunk in chunks:
        for _op, seg in split_segments(chunk):
            toks = toks_once(seg)
            if not toks:
                continue
            persists = (_bn_tok(toks[0]) in _ENV_PERSIST_VERBS
                        or all(_ASSIGN_TOK_RE.match(t) for t in toks))
            if persists and _seg_env_scope(seg):
                return True
    return False


def _launched_payloads(seg):
    """The strings `seg` has a shell or `env -S` run, each `$(…)` the outer shell expands read as
    one word."""
    own, at = '', 0
    for k, x in sorted((_exact_substitution_spans(seg) or {}).items()):
        own += seg[at:k] + '_'
        at = k + len(x) + (2 if seg[k] == '`' else 3)
    return _shell_payloads(own + seg[at:])


def _listed_shell_reads(chunks):
    """(merges or pulls, aliases) as git_ref_op reads the strings that a _LISTED_WRAPPERS launcher
    setting a scope or config variable has a shell or `env -S` run (#1544): `arch -e GIT_DIR=/x
    bash -c 'git merge t'`. Not what is in a `$(…)` the outer shell expands, which runs before
    the variable is set."""
    merges = aliases = False
    for chunk in chunks:
        for _op, seg in split_segments(chunk):
            if not any(_GIT_SCOPE_ENV_RE.match(w) for w in _listed_env(seg, toks_once(seg))):
                continue
            for p in _launched_payloads(seg):
                r = _git_ref_op_chunks(_all_chunks(p), True, False)     # `chunks` has any deeper one
                merges, aliases = merges or bool(r[0]), aliases or bool(r[6])
    return merges, aliases


def _has_ref_op_candidate(chunks):
    """True when the command carries a git invocation that IS, or could be aliased
    to, a merge or a pull.

    Anything not provably read-only counts, because an alias can put a merge
    behind any name. Paired with _has_git_scope_env this is what keeps the
    fail-closed refusal off ordinary inspection: `GIT_DIR=/other git log` stays
    allowed, `GIT_CONFIG_KEY_0=alias.m … git m topic` does not."""
    return any(_git_subcommand(argv)[0] not in _REF_SAFE_SUBS
               for argv in _git_argvs(chunks))


def _has_unaccounted_global(argv, sub_idx):
    """True when the pre-subcommand globals contain anything but a bare `-C`.

    Walks the option region pairing `-C` with its value so the path operand is
    not itself read as an option — `git -C /repo merge x` must stay resolvable,
    which is the whole point of the exemption."""
    k = 1
    while k < sub_idx:
        if argv[k] == '-C':
            k += 2
            continue
        if _is_git_scope_opt(argv[k]):
            return True
        k += 1
    return False


def _bn_tok(tok):
    """Basename of a possibly-path-spelled command word (/usr/bin/sudo -> sudo)."""
    return tok.rsplit('/', 1)[-1]


def _is_wrapper_chdir_opt(tok):
    """True for anything in a wrapper prefix the gate cannot account for.

    ANY option, not an enumeration — the same inversion as
    _has_unaccounted_global, and for the same reason. Naming the dangerous ones
    (`env -C`, `env -u`, `env -i`, `sudo -H`, `command -p`) meant also naming
    every spelling of each: attached (`-C/other`), long (`--chdir=/other`), and
    GNU's unambiguous ABBREVIATIONS (`--chd=/other`, `--igno`, `--uns=HOME`).
    Each round closed one and left the next. A wrapper option this gate has not
    reasoned about is unresolvable, full stop; the cost is an over-strict block on
    a harmless `nice -n 5`, which does not appear before a protected-branch merge.

    Identity wrappers are matched by NAME too: `sudo git merge` needs no option to
    give git a different HOME, and therefore different config and aliases."""
    if _wrapper_base(tok, True) in _IDENTITY_WRAPPERS:   # SUDO is sudo on APFS (#1326)
        return True
    return tok.startswith('-') and tok != '-'


def _wrapper_chdir_in_prefix(seg, argv):
    """True when a chdir-ing wrapper option precedes the git command word.

    argv is a SUFFIX of the segment's tokens, so the difference in length is the
    command word's index — the same arithmetic _torn_direct_hits relies on. Erring
    by one token includes a neighbour, which is the fail-CLOSED direction."""
    if not argv:
        return False
    toks = toks_once(seg)
    return _may_move(seg, len(argv)) or any(_is_wrapper_chdir_opt(t)
                                            for t in toks[:max(0, len(toks) - len(argv))])


def _ref_op_operands(argv, raw_argv, sub_idx, sub):
    """(operands, in_scope) for the argv of a `git merge` / `git pull`.

    in_scope is False for a merge form that cannot fast-forward a ref: an
    in-progress-merge control (_MERGE_CONTROL_OPTS), a squash, or a forced merge
    commit. The ff and squash families are read LAST-WINS, exactly as git applies
    them, so a later flag can put an invocation back in scope — see
    _MERGE_FF_OPTS. Operands are the non-flag words after the subcommand, with
    each known separate-value option's value skipped.

    An operand that could OPEN a live substitution is replaced by
    REF_OP_UNRESOLVABLE. Unlike the `cd`/`-C` targets, no literal-vs-live
    distinction is drawn here: a ref genuinely named `$(x)` does not occur, so
    treating BOTH spellings as unresolvable costs nothing and removes the
    quote-reconstruction surface entirely. CR/LF is rejected outright for the same
    positional-protocol reason as _reject_crlf's other callers — the gate prints
    these operands as lines."""
    ops = []
    skip = False
    ff = ''
    squash = False
    controls = set()
    unknown_long = False
    end_of_opts = False
    for i in range(sub_idx + 1, len(argv)):
        a = argv[i]
        _raw_i = _raw_spelling(raw_argv, i)
        # BEFORE any option handling, because every branch below that recognizes
        # an option ends in `continue` — and a discarded token that can become
        # more than one word takes the operand COUNT with it. The separate-value
        # form is not the only one: `--message=$MSG` and `-m$MSG` carry the value
        # attached, and `--message {note,B}` splits through brace expansion with
        # no substitution character at all. Each turns a one-head merge into two
        # heads git reduces, so a marker minted for the head the parser saw
        # authorizes the commit it did not.
        # A redirection is removed by the SHELL before git sees the command, so it
        # is checked BEFORE the pending-value skip. `git merge -m >/dev/null x`
        # gives git `-m x`, not `-m >/dev/null`; consuming the redirection as the
        # value made `x` look like the merge head while git merged @{upstream}.
        # Which token is the value is not readable here, so neither is assumed.
        if skip and _raw_i is not None and _raw_i == a and _REDIR_RE.match(a):
            ops.append(REF_OP_UNRESOLVABLE)
            skip = False
            continue
        if skip:
            skip = False
            # A value that may be a substitution is not one word. Skipped
            # silently, `git merge --ff-only --message $MSG A` looked like a
            # one-head merge of A, while `MSG='note B'` makes git see the heads
            # B and A, reduce them to B, and fast-forward there — spending a
            # marker minted for A on a commit nobody authorized. Poison the
            # invocation instead: the operand list is no longer knowable.
            if _word_may_split(a, _raw_i):
                ops.append(REF_OP_UNRESOLVABLE)
            continue
        # AFTER the pending-value branch above, which consumes an option's value
        # whatever it is spelled like. Running first, this read the literal value
        # `-$MSG` of `--message` as an option NAME and poisoned an out-of-scope
        # merge that was never in question.
        # `_word_may_split` asks whether the word COUNT can change. An option has a
        # second way to betray the parser: `--"$MODE"` and `--$'ff-only'` stay one
        # word while becoming a DIFFERENT OPTION — with MODE=ff-only bash hands git
        # a later `--ff-only`, and the merge this parser reported out of scope
        # fast-forwards. Only the name matters, so the test stops at the first
        # `=`: `--message=$MSG` names `--message` whatever the value expands to.
        # The NAME stops where the value starts, in both spellings. Splitting
        # only on `=` left a short option's ATTACHED value inside the name, so
        # `-m"$MSG"` — a static `-m` with a quoted one-word value — read as a
        # dynamic option and blocked an ordinary non-fast-forward merge. The
        # attached form is recognised only for the short options this parser
        # knows TAKE a value; anything else keeps the whole token as its name,
        # so `-v$X`, where the expansion could add option letters, still counts.
        _optname = a.split('=', 1)[0]
        if len(a) > 2 and a[1] != '-' and a[:2] in _REF_OP_VALUE_SHORT:
            _optname = a[:2]
        if not end_of_opts and a.startswith('-') and a != '-' \
           and (_word_may_split(a, _raw_i) or _may_be_substitution(_optname)):
            ops.append(REF_OP_UNRESOLVABLE)
            skip = False
            continue
        # Shell syntax vs. a ref that merely LOOKS like it. Tokenization has
        # erased quoting, so `git merge '#topic'` and `git merge '>topic'` arrive
        # identical to a comment and a redirection — and dropping them left NO
        # operand, which makes the gate resolve @{upstream} instead of the ref git
        # will actually merge. Ask the raw spelling: quoted means it is a ref.
        _raw = _raw_i
        if _raw is None:
            # Spellings could not be aligned, so quoted and bare are
            # indistinguishable here. Neither reading may be assumed.
            ops.append(REF_OP_UNRESOLVABLE)
            continue
        if _raw == a:
            if a.startswith('#'):
                break      # the rest of the segment is a comment, not operands
            if _REDIR_RE.match(a):
                # A redirection, plus its target when that is a separate token.
                skip = bool(_REDIR_BARE_RE.match(a))
                continue
        if end_of_opts:
            # Past `--` every word is a ref, whatever it is spelled like: a
            # lightweight tag really can be named `--no-ff`, and reading it as
            # the OPTION reported the merge out of scope.
            _reject_crlf(a, 'git ref operand')
            # A ref may legally be spelled like the fast-forward METADATA the
            # emitter appends to this same list, and after `--` git accepts it.
            # `git merge -- -ff-mode=--ff-only` then had its only operand stripped
            # as metadata and read as a bare merge of @{upstream}. Sharing a
            # namespace is the bug; refusing the collision is the fix, and a ref
            # actually named that is pathological.
            ops.append(REF_OP_UNRESOLVABLE
                       if (_may_be_substitution(a) or _word_may_split(a, _raw_i)
                           or a.startswith(REF_OP_FF_PREFIX))
                       else a)
            continue
        if a == '--':
            end_of_opts = True
            continue
        if _ambiguous_short_cluster(a):
            # A cluster carrying an option whose argument is OPTIONAL and
            # attached: `git merge -Sm reviewed` is `-S` signing with key `m`,
            # leaving `reviewed` as the head — but read letter-by-letter the
            # trailing `m` is `-m` and swallows it. The two readings disagree
            # about the merge target, so neither is used.
            ops.append(REF_OP_UNRESOLVABLE)
            continue
        if _takes_separate_value(a):
            skip = True
            continue
        state = _resolve_state_opt(a)
        if state in _MERGE_CONTROL_OPTS:
            controls.add(state)
            continue
        if state in _MERGE_CONTROL_NEG:
            controls.discard('--' + state[len('--no-'):])
            continue
        if state in _MERGE_FF_OPTS:
            ff = state
            continue
        if state in _MERGE_SQUASH_OPTS:
            squash = (state == '--squash')
            continue
        if a.startswith('-') and a != '-':
            # An AMBIGUOUS abbreviation of a state option — a `--` token with no
            # attached value that prefixes more than one of them, which
            # _resolve_state_opt therefore refused to resolve. The latch it might
            # have set can no longer be trusted, so drop it and let the gate
            # evaluate the merge: an over-strict block rather than a missed one.
            # Scoped to that case on purpose. Setting it for EVERY unrecognized
            # long option cancelled correct state on ordinary commands —
            # `git merge --squash --no-commit x` and `--no-ff --strategy=ours x`
            # are not fast-forwards and must stay out of scope.
            if a.startswith('--') and '=' not in a \
               and any(o.startswith(a) for o in _MERGE_STATE_LONG):
                unknown_long = True
            continue
        _reject_crlf(a, 'git ref operand')
        ops.append(REF_OP_UNRESOLVABLE
                   if (_may_be_substitution(a) or _word_may_split(a, _raw_i)
                       or a.startswith(REF_OP_FF_PREFIX))
                   else a)
    # MERGE only. A `pull` with --squash or --no-ff still FETCHES, so it still
    # moves FETCH_HEAD and the remote-tracking refs — dropping it from the
    # operation set let `git pull --squash origin feature && git merge
    # origin/feature` authorize the merge against the value the pull was about to
    # replace. Those flags change what a pull does with the content it fetched,
    # never whether it fetches.
    # ...and only when every operand was readable. The out-of-scope exit reports
    # NO operation, which discards the unresolvable sentinel with it: `git merge
    # --no-ff $MODE feature` looked like a plain merge-commit shape, while an
    # ambient `MODE=--ff-only` is applied LAST by git and fast-forwards the
    # protected branch. An option this parser could not read may be the one that
    # decides the shape, so the shape is not decided here.
    if sub == 'merge' and REF_OP_UNRESOLVABLE not in ops and not unknown_long \
       and (controls or squash or ff == '--no-ff'):
        return [], False
    # A PULL stays in scope whatever its ff mode (it still fetches, see above),
    # but the gate has to KNOW that mode: `--no-ff` makes the result a merge
    # commit, and `--ff-only` is the only form whose outcome the gate can vouch
    # for without seeing the post-fetch oid.
    return ops, ((REF_OP_FF_PREFIX + ff) if ff else True)


# ── THREAT MODEL for the ref-op detector (#779) ──────────────────────────────
# The SAME boundary this module's docstring sets for git_commit and gh_pr, restated
# here because the ref-op surface invites the question repeatedly.
#
# IN SCOPE — the routine or accidental bypass. An agent (or a person) reaches for
# `git merge feature` / `git pull` on the protected branch because it is the
# obvious next command, not to defeat anything. Everything the detector and gate
# do is aimed here, and the bar is that no ordinary spelling of that operation
# slips past: option abbreviations, negated flags, `--`, quote-splitting, `-C`,
# a companion command, a config-file alias.
#
# OUT OF SCOPE — the deliberate evader with shell access, who can always win
# against a command-string parser and does not need any of these shapes to do it:
# an interpreter payload (`bash -c`, `python3 -c subprocess.run`), a script file,
# a dispatcher (`xargs`, `find -exec`), process substitution, or repo/global
# config planted by an EARLIER, separately-gated command. Closing individual
# members of that class buys nothing — the next member is always one line away —
# so they are ACCEPTED RESIDUALS, identically to the ones the module docstring
# already lists. What the gate provides against such an actor is a record, not a
# barrier: every authorization it grants is logged.
#
# The practical rule when a new finding arrives: reachable by a command someone
# would type WITHOUT meaning to bypass the gate → fix it. Requires deliberate
# evasion → it is answered by this boundary, not by more code. And prefer a fix
# that REMOVES an enumeration (as _has_companion_command replaced a denylist of
# ref-writing subcommands) over one that extends a list — only the former shrinks
# the surface the next reader has to check.
# ─────────────────────────────────────────────────────────────────────────────


def _iter_ref_op(chunk, allow_cd):
    """Yield one result tuple per `git merge` / `git pull` command word in `chunk`.
    allow_cd=False for substitution bodies (subshell cwd untrusted).

    A near-mirror of _scan_commit — read the reasoning for cd trust, torn-assignment
    recovery and global `-C` resolution there; the only differences are the
    subcommand set and that operands are collected instead of amend-ness.

    EVERY match is yielded, not just the first, because unlike `git commit` the
    operations in one command are not interchangeable: `git merge HEAD && git merge
    feature` opens with a NO-OP that the gate rightly allows, and stopping there
    let the second one fast-forward the protected branch unseen. The gate counts
    what this yields and refuses a command carrying more than one (see
    git_ref_op's n_ops); the first match still supplies the scope and operands."""
    pending_cd = None
    pending_cd_op = ''
    # EVERY cd seen, never reset by intervening commands — see _untrusted_cd.
    cds = []
    for op, seg in split_segments(chunk):
        cd = _record_cds(seg, cds)
        if cd is not None:
            pending_cd = cd           # strict form only: feeds the TRUSTED path
            pending_cd_op = op
            continue
        r = None
        for fold in _case_readings(seg, 'git'):
            # Exact first, as main reads it; a re-cased git or launcher adds the folded
            # readings APFS runs (#1326). Readings that both match but disagree leave the
            # gate unable to tell which merge runs, so the scope is torn (#1284).
            f = _ref_op_seg(seg, op, fold, pending_cd, pending_cd_op, cds, allow_cd)
            if r is None:
                r = f
            elif f and f[:4] != r[:4]:
                r = (r[0], '', [REF_OP_UNRESOLVABLE], _TORN_SCOPE, False)
                break
            elif f:
                r = r[:4] + (r[4] and f[4],)   # authoritative only if every reading is
        if r:
            yield r
        pending_cd = None


def _git_behind_identity_launcher(seg, argv, fold):
    """True iff `seg` runs git behind su, runuser or setpriv. `argv` is _ref_op_seg's."""
    if not argv:
        return False
    if _is_exe(argv[0], 'git', fold):
        if not any(_wrapper_base(t.lstrip('({'), True) == 'setpriv' for t in toks_once(seg)):
            return False
        put = []
        _command_argv(seg, 'git', wrapper_operands=True, fold=fold, sets=put)
        return _ELSEWHERE_SETS['setpriv'][0] in put
    # Folded only where the older readings do not walk past the name (su, runuser, setpriv): a
    # re-cased SUDO is walked by the folded reading, which then sees its git (#1326).
    if _bn_tok(argv[0]) not in _IDENTITY_WRAPPERS \
       and _wrapper_base(argv[0], True) not in _IDENTITY_WRAPPERS - _ANY_WRAPPERS:
        return False
    return any(_is_exe(t, 'git', fold) for t in argv[1:])


def _ref_op_seg(seg, op, fold, pending_cd, pending_cd_op, cds, allow_cd):
    """_iter_ref_op's reading of one segment: its result tuple, or None. `fold` reads
    the git and launcher words in any case, as APFS runs them (#1326)."""
    argv, raw_argv = _command_argv(seg, 'git', with_raw=True,
                                   wrapper_operands=True, fold=fold)
    # Recovery FIRST, with the same ordering, windowing and rationale as
    # _scan_commit: a tear anywhere in the prefix makes every argv POSITION
    # untrustworthy, so neither the repo scope nor the operands can be read.
    # Report _TORN_SCOPE and an unresolvable operand; the gate then stalls
    # rather than acting on a fabricated repo or ref.
    _hits = list(_torn_direct_hits(seg, 'git', argv, fold))
    _all = _hits[0][0] if _hits else ()
    _starts = [_k for _t, _k in _hits]
    for _i, _k in enumerate(_starts):
        _end = _starts[_i + 1] if _i + 1 < len(_starts) else len(_all)
        _sub = _unparen(_git_subcommand(_all[_k:_end])[0])
        if _sub in _REF_OP_SUBS:
            return (_sub, '', [REF_OP_UNRESOLVABLE], _TORN_SCOPE, False)
    if _git_behind_identity_launcher(seg, argv, fold):
        # `_command_argv` walks past the wrappers IT knows; runuser and su are
        # not among them, so `runuser -u u git merge topic` never reached the
        # prefix check and produced NO operation at all — a fail-OPEN, not an
        # over-block. Their grammars are not re-implemented here, so a git command
        # behind one is unresolvable. So is one behind setpriv, whose options
        # are read (#1574): git may run with another HOME, and so another config.
        return ('merge', '', [REF_OP_UNRESOLVABLE], '', False)
    if not argv or not _is_exe(argv[0], 'git', fold):
        return None
    sub, sub_idx = _git_subcommand(argv)
    sub = _unparen(sub, raw_argv[sub_idx] if raw_argv and sub_idx < len(raw_argv) else None)
    if sub not in _REF_OP_SUBS:
        # Do NOT fabricate kind=merge here. `-c` / `--git-dir` on a
        # non-merge/pull word used to yield merge+UNRESOLVABLE so the gate
        # took the merge-operand arm for `git -c "$CFG" branch` — a builtin
        # git will not alias-shadow (#838 / #858). Unknown words still fail
        # via empty kind + alias-scope; unquoted `-C`/`-c` via argv IFS-split.
        # A real merge/pull carrying those globals is handled below.
        return None
    ops, in_scope = _ref_op_operands(argv, raw_argv, sub_idx, sub)
    if not in_scope:
        return None
    if isinstance(in_scope, str) and in_scope.startswith(REF_OP_FF_PREFIX):
        ops = list(ops) + [in_scope]
    # A pre-subcommand global — or a GIT_* environment assignment — that
    # redirects the repo or rewrites the config the gate is about to read
    # makes every answer it computes describe the WRONG repository. Report it
    # as unresolvable rather than resolving the cwd's refs and calling that an
    # authorization. Both option spellings are checked (`--git-dir /d` and
    # `--git-dir=/d`), and the env form is read from the raw segment because
    # _command_argv has already stripped it out of argv.
    if _has_unaccounted_global(argv, sub_idx) \
       or _wrapper_chdir_in_prefix(seg, argv) or _seg_env_scope(seg):
        ops = [REF_OP_UNRESOLVABLE]
    base = _trusted_cd(pending_cd, op) if allow_cd else ''
    base, authoritative, tilde_c, nested_c = _apply_global_c(
        argv, raw_argv, sub_idx, base,
        _cd_authoritative(base, pending_cd_op, cds), allow_cd)
    # 5th element is git_ref_op's nested-payload suppression flag, exactly as
    # in _scan_commit; no caller outside this module sees it.
    return (sub, base, ops,
            _commit_untrusted(cds, allow_cd, authoritative, tilde_c, nested_c),
            authoritative)


def _scan_ref_op(chunk, allow_cd):
    """First `git merge` / `git pull` in `chunk`, or None."""
    return next(_iter_ref_op(chunk, allow_cd), None)


def _count_ref_ops(chunks):
    """How many `git merge` / `git pull` operations the whole command carries.

    Counted over the same chunks and with the same allow_cd split as the scan, so
    a command whose only match sits in a substitution body is counted once, not
    twice. The gate refuses anything above 1 — see _iter_ref_op."""
    return (len(list(_iter_ref_op(chunks[0], True)))
            + sum(len(list(_iter_ref_op(c, False))) for c in chunks[1:]))


def _has_companion_command(chunks):
    """True when the command runs anything BESIDES the merge/pull and `cd`.

    Replaces an enumeration of ref-writing subcommands, which could not be
    completed: `git branch -f`, `git config`, `git fast-import`, `git difftool`,
    `git grep --open-files-in-pager=<cmd>`, `unset HOME`, a shell script, a
    python one-liner — each arrived as a fresh instance of ONE fact. The gate
    resolves its merge target and reads git config at PreToolUse time, so ANY
    other command in the same invocation can replace what it checked before the
    merge runs. Asking "is there another command at all" answers the class, and
    is both smaller and complete where a denylist was neither.

    `cd` is the sole exemption: it only scopes the command that follows, and the
    resolver already accounts for it. Nested chunks count too — a substitution
    body executes.

    The cost is that `git status && git merge origin/main` must be split into two
    calls ON THE PROTECTED BRANCH. That is the same advice the gate already gives
    for fetch-then-merge, and it applies nowhere else."""
    n = 0
    for chunk in chunks:
        for _op, seg in split_segments(chunk):
            if not seg.strip():
                continue
            if _record_cds(seg, []) is not None and not _seg_env_scope(seg):
                # A plain `cd` only scopes the command that follows. One carrying
                # a scope assignment (CDPATH) does more than that, so it does not
                # get the exemption.
                continue
            _t = toks_once(seg)
            if not _t or all(_REDIR_ARTIFACT_RE.match(x) for x in _t):
                continue   # redirection debris, not a command
            n += 1
            if n > 1:
                return True
    return False


@_past_comments(_agreed_ref_op, _ref_found, _ref_op_torn)
def git_ref_op(cmd, with_untrusted_cd=False, truncated=None):
    """Detect a `git merge` / `git pull` that can FAST-FORWARD a branch ref (#779).

    Returns (kind, target_dir, operands), plus (untrusted_cd, n_ops, ref_writer)
    when with_untrusted_cd=True — the same contract and the same chunk folding as
    git_commit, extended by the two whole-command facts the gate needs. kind is
    'merge', 'pull', or '' when neither is present.

    n_ops is how many merge/pull operations the WHOLE command carries, and the
    gate blocks above 1. git_commit's "first match wins" residual is tolerable
    because every match there is still a `git commit` the marker check covers;
    here the first operation can be a deliberate no-op (`git merge HEAD`) that
    the gate allows, which would wave the real one through behind it.

    ref_writer is True when the command also carries a ref-writing or
    config-rewriting git subcommand (anything outside _REF_SAFE_SUBS); the gate
    blocks on it, because what it resolves at PreToolUse time would be replaced
    before the merge runs.

    aliases lists the subcommand names the parser did not recognize, for the gate
    to resolve against `git config --get alias.<name>` — the one part of the
    alias problem a command-string parser cannot answer on its own. It is
    populated even when kind is '', which is precisely the config-file-alias
    case.

    A fast-forward creates no commit object, so no commit-oriented gate observes
    it; this is what lets ref-ff-gate.sh see the ref move before it happens.
    `truncated`: see _decoded_chunks."""
    chunks = _all_chunks(cmd)
    r = _git_ref_op_chunks(chunks, with_untrusted_cd)
    d, d3 = _decoded_chunks(cmd, chunks, truncated)
    if not d:
        return r
    # `$'git' merge t` read again as bash decodes it (#1400). A reading that finds nothing
    # leaves the other; two that differ are one the gate cannot resolve, and it refuses.
    # Two bash versions that differ (d3) are the same: neither is a misreading.
    found = lambda x: bool(x[0] or x[2] or (len(x) > 3 and x[6]))
    f = _git_ref_op_chunks(d, with_untrusted_cd)
    if d3 is not None:
        g = _git_ref_op_chunks(d3, with_untrusted_cd)
        if g != f and (found(f) or found(g)):
            f = _ref_torn(f, g, with_untrusted_cd)
    if f == r or not found(f):
        return r
    if not found(r):
        return f
    return _ref_torn(r, f, with_untrusted_cd)


def _ref_torn(r, f, with_untrusted_cd):
    kind = 'merge' if r[0] or f[0] else ''
    if not with_untrusted_cd:
        return (kind, '', [REF_OP_UNRESOLVABLE])
    return (kind, '', [REF_OP_UNRESOLVABLE], '', max(r[4], f[4], 1 if kind else 0),
            r[5] or f[5], sorted(set(r[6]) | set(f[6])))


def _git_ref_op_chunks(chunks, with_untrusted_cd, listed=True):
    # A git scope/config override in the environment makes every repo-derived
    # answer describe the wrong repository — and GIT_CONFIG_KEY_0=alias.m puts a
    # merge behind a name no parser can recognize, so the subcommand word cannot
    # be trusted either. Decided over the WHOLE command (an `export` in an earlier
    # segment reaches the merge) and before the scan, because the scan's own
    # recognition is what the override defeats.
    if with_untrusted_cd and _has_git_scope_env(chunks) \
       and _has_ref_op_candidate(chunks):
        return ('merge', '', [REF_OP_UNRESOLVABLE], '', 1, False, [])
    merges, scoped = _listed_shell_reads(chunks) if with_untrusted_cd and listed else (False, False)
    if merges:
        return ('merge', '', [REF_OP_UNRESOLVABLE], '', 1, False, [])
    r = _scan_ref_op(chunks[0], True)
    if r:
        # See git_commit: a CURRENT-SHELL payload changes the cwd of the very chunk
        # we matched in, and an AUTHORITATIVE target is never overridden.
        nested = [] if r[4] else [c for chunk in chunks[1:] for c in _all_cds(chunk)]
        r = (r[0], r[1], r[2],
             _untrusted_cd(([r[3]] if r[3] else []) + nested) if nested else r[3])
    if not r:
        for chunk in chunks[1:]:
            r = _scan_ref_op(chunk, False)
            if r:
                r = (r[0], r[1], r[2],
                     _untrusted_cd(([r[3]] if r[3] else []) + _nested_cds(chunks) + _moved_shells(chunks)))
                break
    if not r:
        r = ('', '', [], '')
    if not with_untrusted_cd:
        return r[:3]
    # Alias candidates are reported even when no literal merge/pull was found:
    # that is exactly the case a config-file alias produces.
    aliases = _alias_candidates(chunks)
    # Decided for EVERY command carrying alias candidates, not only the ones with
    # no literal merge/pull. Scoping it to `not r[0]` left the same divergence one
    # step away: in `git merge HEAD && git -C /x zz feature` the scan matches the
    # no-op merge first, so target_dir is empty and the gate anchors on the cwd —
    # spending the cwd repo's consent while `zz` resolves, and possibly acts, in
    # /x. The alias question is about the whole command, so it is asked of the
    # whole command.
    # cd_poisons=False on BOTH paths: a leading absolute `cd /repo &&` is the
    # same statically-known directory `_lead_cd_target` already accounts for on
    # the literal-merge path, and poisoning it here for alias-only commands was
    # what made `cd /repo && git worktree list` fabricate a merge (#838). Mid-
    # command and relative cds still return None — the lead helper rejects them.
    scope = _static_alias_scope(chunks, cd_poisons=False) if aliases else ''
    if scoped:
        scope = None
    if scope is None:
        # The gate resolves alias names against ONE repository, and this command
        # moves it somewhere the parser cannot follow. Keep refusing — but when
        # there is no literal merge/pull, do NOT fabricate kind=merge with an
        # unresolvable operand: that misroutes the gate onto the merge-operand
        # message for a command that has neither (#838 / #812 wrong-explanation
        # class). Empty kind + the sentinel is what the gate's alias-scope arm
        # keys on; a real merge/pull keeps the merge-shaped refusal so existing
        # companion/mid-cd pins stay put.
        if r[0]:
            return ('merge', '', [REF_OP_UNRESOLVABLE], '', 1, False, aliases)
        return ('', '', [REF_OP_UNRESOLVABLE], '', 0, False, aliases)
    if not r[0]:
        if scope:
            # A literal absolute `git -C` or leading `cd /repo &&`: the repository
            # git will use is known, so hand it over as the target_dir and let
            # the gate resolve the aliases THERE rather than refuse a read-only
            # command (#812 / #838).
            return ('', scope, [], '', 0,
                    _has_companion_command(chunks), aliases)
        # The companion fact matters even with no literal merge/pull: `git config
        # alias.m merge && git m feature` has none at parse time, and the gate's
        # alias lookup finds nothing because the command has not created the
        # alias yet. Reporting the companion is what lets the gate refuse it.
        return r + (0, _has_companion_command(chunks), aliases)
    return r + (_count_ref_ops(chunks), _has_companion_command(chunks), aliases)


def _gh_flag_pending(a):
    """What a gh flag word leaves for the next word: None when it carries its own value
    (`--repo=o/r`, `-Ro/r`), 'value' for -R/--repo, which always take one, and 'maybe'
    for a flag this reader does not know."""
    if '=' in a:
        return None
    if a.startswith('-R') and len(a) > 2:
        return None
    return 'value' if a in ('-R', '--repo') else 'maybe'


# gh's own aliases of a `gh pr` subcommand (#1544). `gh pr merge` has none.
_GH_PR_ALIASES = {'create': ('create', 'new')}


def _gh_find_pr_sub(rest, subcommand, raws=None):
    """Index in `rest` (argv after `gh`) of `subcommand` in a `gh pr <subcommand>`
    invocation, or None. gh takes flags on both sides of `pr` (`gh pr -R o/r merge`, #1419),
    and an unknown flag may or may not take the next word, so every reading is followed --
    at most six states, so the walk stays linear -- and any reading that reaches the
    subcommand is a hit: `gh -R pr pr merge` is a merge in a repository named pr. `raws`,
    the raw spellings beside `rest`, keep a quoted `'merge)'` from reading as merge."""
    names = _GH_PR_ALIASES.get(subcommand, (subcommand,))
    states = {(False, None)}            # (seen `pr`, what the last flag leaves pending)
    for j, a in enumerate(rest):
        raw = raws[j] if j < len(raws or ()) else None
        nxt = set()
        for seen, pending in states:
            if pending == 'value':
                nxt.add((seen, None))
                continue
            if pending == 'maybe':
                nxt.add((seen, None))   # the word was that flag's value
            if seen and _unparen(a, raw) in names:
                return j
            if a.startswith('-'):
                nxt.add((seen, _gh_flag_pending(a)))
            elif a == 'pr' and not seen:
                nxt.add((True, None))
        if not nxt:
            return None
        states = nxt
    return None


def _gh_pr_number(tokens):
    """The PR number of a `gh pr <subcommand>` invocation: the first bare integer
    in `tokens` that is NOT a value-taking flag's value, or ''. Skip flags; for the
    gh-pr-merge value-taking flags also skip their separate value, so
    `gh pr merge --subject 123 5` resolves 5 (not the subject), while
    `gh pr merge --squash 5` (boolean flag) still resolves 5. Split out of _iter_gh
    purely to reduce its complexity; behavior unchanged."""
    value_flags = {'-b', '--body', '-F', '--body-file', '-t', '--subject',
                   '-R', '--repo', '--match-head-commit', '--author-email'}
    skip_val = False
    for x in tokens:
        if skip_val:
            skip_val = False
            continue
        if x.startswith('-'):
            if '=' not in x and x in value_flags:
                skip_val = True
            continue
        if re.match(r'^\d+$', x):
            return x
    return ''


def _gh_cd_fields(pending_cd, op, pending_cd_op, cds, allow_cd):
    """(target_dir, untrusted_cd) for one `gh pr` match.

    As in _scan_commit: an adjacent '&&' proves the cd ran (target_dir IS that cd
    here -- gh has no `-C`), and an authoritative target fixes the repo alone, so
    there is no unconfirmed cd left to report. allow_cd=False is a substitution body,
    whose subshell cwd is untrusted -- both fields are then empty.

    Split out of _iter_gh purely to reduce its complexity (CodeScene "Complex Method"
    / "Complex Conditional", #510); behavior unchanged (with allow_cd False the old
    code reached _cd_authoritative with target_dir '', which is never absolute)."""
    if not allow_cd:
        return '', ''
    target_dir = _trusted_cd(pending_cd, op)
    if _MOVED in cds:                       # as in _commit_untrusted
        return target_dir, _MOVED
    if _cd_authoritative(target_dir, pending_cd_op, cds):
        return target_dir, ''
    return target_dir, _untrusted_cd(cds)


def _gh_torn_recovery(seg, argv, subcommand, fold=False):
    """The recovered PR number for a torn `gh pr <subcommand>` in `seg`, or None
    if no torn `gh` recovers one. '' is a valid recovered number (no digit
    argument, e.g. current-branch `gh pr merge`); only Python None means "no
    recovery" -- callers must check `is not None`, not truthiness.

    Split out of _iter_gh purely to reduce its complexity (CodeScene "Complex
    Method", #634); behavior unchanged. Same torn-assignment recovery as
    _scan_commit, in the same FIRST position and for the same verified reasons
    (#593) -- both `X=$(printf gh x) gh pr merge 1` and
    `X=$(printf gh pr merge x) env GH_REPO=other/repo gh pr merge 1` put a `gh`
    from inside the torn value where the walk reads it. The two-word
    subcommand is matched by the same _gh_find_pr_sub the normal path uses, so
    no second spelling of `pr <sub>` enters the file.

    LINEAR, not quadratic (#634), same shape as _scan_commit above: each
    candidate window is bounded by the NEXT candidate's start rather than
    running to end-of-segment, so slices partition the segment instead of
    stacking.

    AT MOST ONE result per segment. A segment IS one command -- `;`, `&&` and
    friends are what split_segments splits on -- so two executed
    `gh pr merge` invocations can never share one. Every candidate past the
    first is therefore debris (tear content, or an argument VALUE as in
    `gh pr merge 1 --body "gh pr merge 2"`), and returning it would inflate
    gh_pr_count, which the pre-merge gate reads to refuse multi-PR merges.
    Verified: yielding all candidates reported 2 for both of those
    single-merge shapes."""
    _gh_hits = list(_torn_direct_hits(seg, 'gh', argv, fold))
    _gh_all = _gh_hits[0][0] if _gh_hits else ()
    _gh_starts = [_k for _t, _k in _gh_hits]
    for _i, _k in enumerate(_gh_starts):
        _end = (_gh_starts[_i + 1]
                if _i + 1 < len(_gh_starts) else len(_gh_all))
        _rest = _gh_all[_k + 1:_end]
        _j = _gh_find_pr_sub(_rest, subcommand)
        if _j is not None:
            return _gh_pr_number(_rest[_j + 1:])
    return None


def _gh_seg(seg, subcommand, fold):
    """One reading of `seg` for _iter_gh: ('torn', number), ('pr', rest, j) or None.
    `fold` matches the gh command word in any case, as APFS runs it (#1284)."""
    argv, raw = _command_argv(seg, 'gh', with_raw=True, wrapper_operands=True, fold=fold)
    # Recovery first, same as _scan_commit -- see _gh_torn_recovery for the
    # tear-detection and single-result rationale. Falling through to the
    # ordinary walk after recovering would yield the SAME invocation twice.
    number = _gh_torn_recovery(seg, argv, subcommand, fold)
    if number is not None:
        return ('torn', number)
    if not argv or not _is_exe(argv[0], 'gh', fold):
        return None
    rest = argv[1:]
    j = _gh_find_pr_sub(rest, subcommand, raw[1:] if raw else None)
    return None if j is None else ('pr', rest, j)


def _iter_gh(chunk, subcommand, allow_cd, fold=True):
    """Yield one result tuple per `gh pr <subcommand>` command word in `chunk`.
    allow_cd=False for substitution bodies (subshell cwd untrusted). fold=False reads
    the gh command word exactly, as main does (#1284)."""
    pending_cd = None
    pending_cd_op = ''
    cds = []            # every cd seen, never reset -- see _untrusted_cd
    for op, seg in split_segments(chunk):
        cd = _record_cds(seg, cds)
        if cd is not None:
            pending_cd = cd           # strict form only: feeds the TRUSTED path
            pending_cd_op = op
            continue
        readings = _case_readings(seg, 'gh') if fold else (False,)
        hit = next((h for h in (_gh_seg(seg, subcommand, f_fold)
                                 for f_fold in readings) if h), None)
        if hit is None:
            pending_cd = None
            continue
        if hit[0] == 'torn':
            yield True, '', hit[1], _TORN_SCOPE
            pending_cd = None
            continue
        _, rest, j = hit
        target_dir, untrusted = _gh_cd_fields(
            pending_cd, op, pending_cd_op, cds, allow_cd)
        if _may_move(seg, len(rest) + 1):
            untrusted = _MOVED
        yield True, target_dir, _gh_pr_number(rest[j + 1:]), untrusted
        pending_cd = None


# Matched against a TOKEN, not raw text, so it is anchored: shlex has already
# dequoted and joined continuations, so `env GH_RE"PO"=o/r` and `env GH_RE\PO=o/r`
# both arrive here as the single token `GH_REPO=o/r`. `\+?=` matches the append form,
# which EXPORTS the selector when the variable is unset (`GH_REPO+=o/r`).
_GH_ENV_ASSIGN_RE = re.compile(r'^(?:GH_REPO|GH_HOST)\+?=')

# A token that is an assignment WORD (`A=1`, `A+=1`, `A[0]+=1`) rather than a command.
# The subscript is `.*` (greedy), not `[^]]*`: a subscript may itself contain brackets
# (`A[foo[0]]=1`), and stopping at the first `]` left that token in argv, so the
# command after it went undetected by every gate using _command_argv.
_ASSIGN_TOK_RE = re.compile(r'^\w+(?:\[.*\])?\+?=')


# A token that could be the NAME of a command - a bare word or a path. Used only
# to ask whether the conservative walk landed on a command word at all: `+` and
# `2))` (the debris shlex leaves when it tears `X=$((1 + 2))`) are not names, and
# neither is a `NAME=value` operand. Deliberately not a validity check on the
# command - a name this rejects means the walk got lost, nothing more.
# `:` and `[` are real command NAMES (the no-op builtin and test), not debris, so
# rejecting them said "the walk got lost" about a walk that read its command word
# perfectly -- `: git commit` then recovered a commit that only the no-op runs.
# `+` is in the class but a token made ONLY of punctuation is still refused: `c++`
# and `g++` are real executables, while a bare `+` is the debris shlex leaves when
# it tears `X=$((1 + 2))`. The lookahead is what separates them -- a name must
# carry at least one word character -- so widening the class for real compiler
# names cannot also bless the tear debris this gate depends on rejecting. `:`,
# `[` and `.` are spelled out because they are real command names with no word
# character -- `.` is the `source` builtin, and rejecting it as unreadable sent
# `. /dev/null bash -c 'git commit'` (a no-op source; bash/-c/git/commit are
# just $1..$4 the sourced empty script never runs) into the any-position
# fallback scan, which then extracted `bash -c 'git commit'` as a live payload
# and blocked a commit that never happens (verified; cubic-dev-ai #587).
_READABLE_NAME = re.compile(r'^:$|^\[$|^\.$|^(?=.*\w)/?[\w.@:+-]+(?:/[\w.@:+-]+)*$')

# An env(1) `name=value` OPERAND, which carries no shell-identifier rule -- see
# the branch in _command_argv that uses it. Deliberately separate from
# _ASSIGN_TOK_RE: a bash assignment PREFIX must keep the stricter identifier
# form, and only a token following a WRAPPER is read by these looser rules.
# `name` here is any non-empty run of characters up to the first `=`, INCLUDING
# whitespace: env(1) reads its operand after the shell has already removed the
# quotes, so `env 'A B=x' bash -c '<s>'` really does set a variable named `A B`
# and really does run the child (verified). An earlier `[^\s=]+` spelling
# excluded whitespace and therefore stopped the launcher walk at that operand,
# so the payload was never extracted -- the same fail-OPEN one layer down.
_ENV_ASSIGN_TOK_RE = re.compile(r'^[^=]+=')


def _wrapper_after_noarg_flag(t, wrapper, opt, murky):
    """True iff `t` is a wrapper `wrapper` runs after `opt`, as _command_argv_walk reads it: a
    launcher or operand wrapper when the tables know `opt` takes no value, and an operand
    wrapper after an unknown flag too while the options are not murky (#1567)."""
    nb = _wrapper_base(t, True)
    if _option_known(wrapper, opt) and not _takes_detached_value(wrapper, opt):
        return nb in _DETACHED_VALUE_OPTS or nb in _OPERAND_WRAPPERS
    return (nb in _OPERAND_WRAPPERS and wrapper in _DETACHED_VALUE_OPTS and not murky
            and not _may_take_value(wrapper, opt))


def _listed_env(seg, toks, *names):
    """The NAME=VALUE words that a _LISTED_WRAPPERS launcher in `seg`, and the launchers
    around it, put in the environment of the interpreter or `names` they run (#1544)."""
    sets = []
    if any(_wrapper_base(t.lstrip('({'), True) in _LISTED_WRAPPERS for t in toks):
        _command_argv(seg, (*names, *_INTERPRETERS), wrapper_operands=True, fold=True, sets=sets)
    return sets


def _env_selector_in_prefix(seg):
    """True when `seg` carries a `GH_REPO=` / `GH_HOST=` assignment in its PREFIX,
    OR when an operand-taking wrapper makes that prefix unresolvable (fail-CLOSED;
    see the `#641` note in the body below). Callers must read True as "a selector
    may be present", never as a confirmed assignment.

    Two opposed review findings settle the design between them:

    * Reach must be command-WIDE, not "same segment as the merge". Bash preserves a
      variable's export attribute across re-assignment, so if the caller's shell had
      already exported GH_REPO, then `GH_REPO=o/r; gh pr merge 31` really does
      retarget a merge in a LATER segment — and whether it did is ambient state no
      parse can observe. The caller therefore ORs this across every segment.
    * Position must still be the assignment PREFIX. Scanning every token instead made
      ordinary operands look like selectors (`--body 'GH_REPO=o/r'`, `printf %s
      GH_HOST=x`), false-blocking legitimate merges.

    So: scan only the leading run of assignment words, wrappers, options and option
    arguments — the one place the shell accepts an environment assignment — and stop
    at the first real command word. Prefix position, command-wide reach.

    Matching is on TOKENS and rejects any with whitespace, so prose never matches:
    `--body 'Document GH_REPO=owner/repo'` is one argument token, not a prefix.
    """
    # #641. An operand-taking wrapper makes this prefix UNRESOLVABLE, and that is
    # reported rather than guessed. The walk that finds the command word can step
    # over `timeout 5` / `flock /tmp/l`; this scan cannot, because it has no
    # target to stop on -- and once the walk started detecting commands behind
    # those wrappers, a scan that quietly halted on `5` produced the worst
    # possible pair: `timeout 5 env GH_REPO=other/repo gh pr merge 1` read as a
    # merge with NO override, so the gate would validate the CURRENT repo while
    # gh merged another. That is the mis-scoping #593 bar 1 forbids, introduced
    # by detecting a command whose selector scan had not kept up.
    #
    # Three drafts tried to keep up by DERIVING a bound from `_command_argv`, and
    # each was defeated one spelling at a time -- a target-shaped lockfile that
    # stopped the bound early, a segment with no `gh` at all whose bound ran to
    # end-of-segment and read a merely PRINTED assignment, then a nested
    # `bash -c "gh pr merge 1"` whose outer segment has no `gh` token to bound
    # with. That is the same position question the command-word walk itself
    # declined to answer, and the same ladder #587/#593 exist to stop climbing.
    #
    # So: unresolvable prefix -> fail CLOSED. Cost is an over-report (the gate
    # stalls on a command it could have scoped), which is the direction this repo
    # chooses everywhere; the alternative is a silent wrong-repo validation.
    prev_dash = murky = False       # murky: as _command_argv_walk keeps it (#1567)
    cur_wrap = last_opt = ''        # #1562: the launcher and option a value would belong to
    toks = list(_tokenize(seg))
    j = 0
    # Or the merge found there would pass as this repo's. These count as `env GH_REPO=o/r`
    # does: for the whole command (see above), and whatever unsets them later.
    # A marker of _ELSEWHERE_SETS reaches no other command: gh_pr_repo_override reads those.
    if any(_GH_ENV_ASSIGN_RE.match(w) and '\0' not in w for w in _listed_env(seg, toks, 'gh')):
        return True
    while j < len(toks):
        t = toks[j]
        # Strip subshell / brace-group punctuation, as _command_argv does, so
        # `(GH_REPO=o/r gh …)` and `{ GH_REPO=o/r gh …; }` expose the assignment.
        t = t.lstrip('({')
        if not t:
            j += 1
            continue
        if _REDIR_RE.match(t):
            # A redirection-shaped token in the prefix is UNRESOLVABLE, so it is
            # reported rather than classified -- the same move the operand-wrapper
            # arm below already makes, for the same reason.
            #
            # `_tokenize` drops quote provenance, so after tokenization a quoted
            # `>` handed to an option and a real redirection operator are the SAME
            # token. Both orderings were built and both mis-scoped a real merge:
            #
            #   redirection-first    `env -u ">" GH_REPO=other/repo gh pr merge 1`
            #                        reads the QUOTED `>` as an operator and
            #                        swallows the assignment as its filename.
            #   option-argument-first `env -i > /dev/null env GH_REPO=other/repo
            #                        gh pr merge 1` reads a REAL detached
            #                        redirection as `-i`'s value, then hits
            #                        `/dev/null` and returns False.
            #
            # Each reports "no override" for a merge that really does retarget
            # another repo -- the wrong-repo validation of #593 bar 1, which is
            # strictly worse than a stall. The position question has no answer at
            # this layer, so it is not asked (verified; Codex findings, PR #650).
            #
            # PRICED, not assumed. Two-way diff against origin/main over 32,617
            # recorded agent commands: 4 changed, all of them this branch. The
            # ordinary trailing form (`gh pr merge 1 >/dev/null`) is untouched --
            # it returns False on `gh` long before reaching any redirection --
            # so the flips are NOT live redirections in front of a real command.
            # Every one traced back to text that is not a live redirection at all:
            #   * a heredoc OPENER (`<<PROMPT`) left in a continuation-split
            #     segment whose real command word was split off, and
            #   * literal PROSE inside a heredoc PR body (`cd <path> && <cmd>`),
            #     where `<cmd>` reads as `<` redirecting into a file named `cmd`.
            # That is the #639 family (prose inside an unparseable heredoc), which
            # this branch WIDENS rather than introduces. Measured live cost: one
            # `gh pr create` over 257 recorded, which stalls VISIBLY. The
            # alternative is a silent wrong-repo validation, so the direction is
            # the one this repo takes everywhere -- but the residue is real and
            # belongs with #639, not with a cleverer reading of this position.
            return True
        if _GH_ENV_ASSIGN_RE.match(t) and not _WS_RE.search(t):
            return True
        if _ASSIGN_TOK_RE.match(t):
            prev_dash = False
            j += 1
            continue
        if t.startswith('-'):
            # `--` is an option TERMINATOR, not an option whose value follows --
            # `_command_argv`'s own wrapper-option branch makes the same call
            # (`if t == '--': opts_done, prev_dash = True, False`). Treating it
            # as an ordinary dash option let the NEXT token be swallowed as
            # `--`'s "argument": `env -- timeout 5 env GH_REPO=other/repo gh pr
            # merge 1` then never reached the operand-wrapper fail-closed arm
            # below, and the scan fell through to `return False` on `5` --
            # reporting NO override for a merge that really does retarget
            # `other/repo`, the exact mis-scope this function exists to
            # prevent (verified; Codex finding, PR #650).
            host = cur_wrap == 'sudo' and t == '-h' and j + 1 < len(toks) and toks[j + 1][:1] != '-'
            murky = murky or _murky_opt(cur_wrap, t, host)
            prev_dash, last_opt = t != '--', t
            j += 1
            continue
        if prev_dash:
            prev_dash = False       # a wrapper option's ARGUMENT (`env -u FOO …`)...
            # ...unless the flag takes none and a launcher or operand wrapper follows, which
            # the command-word walk reads as one too (#1376, #1562): `sudo -n env -i timeout 5`.
            if not _wrapper_after_noarg_flag(t, cur_wrap, last_opt, murky):
                j += 1
                continue
        # `!` is pipeline negation — the command still runs, so it is not the
        # command word. _command_argv skips it too; diverging here fails OPEN.
        # Folded (#1257): `SUDO GH_REPO=o/r gh` runs as sudo does. A folded name can
        # only move the scan past a word that used to end it with False.
        wb = _wrapper_base(t, True)
        if (t == '!' or t in _SHELL_KEYWORDS
                or wb in _WRAPPERS
                # A scoped wrapper takes no bare operand, so it leaves the prefix
                # RESOLVABLE -- step over it like any other wrapper rather than
                # failing closed. `ionice -c3 env GH_REPO=o/r gh pr merge 1` must
                # still find the selector.
                or wb in _SCOPED_WRAPPERS):
            cur_wrap, murky = wb, False
            j += 1
            continue
        if wb in _OPERAND_WRAPPERS:
            # Unresolvable from here on -- see the note above. Fail CLOSED.
            return True
        return False        # a real command word — the assignment prefix is over
    return False


# Words that can put a variable in the CHILD's environment. `local -x` exports too
# (inside a function), as do declare/typeset.
_EXPORT_WORDS = frozenset(('export', 'declare', 'typeset', 'local'))


def _names_gh_selector(tok):
    """True iff `tok` names GH_REPO/GH_HOST -- either as an assignment word
    (`GH_REPO=o/r`, `GH_REPO+=o/r`) or as the bare NAME (`export GH_REPO`, which
    exports a value assigned a step earlier).

    Extracted from _exports_selector as a named predicate purely to reduce that
    function's branch count (CodeScene "Complex Conditional", #513); behavior
    unchanged."""
    return bool(_GH_ENV_ASSIGN_RE.match(tok)) or tok in ('GH_REPO', 'GH_HOST')


def _exports_selector(seg):
    """True iff `seg` is an `export`/`declare -x`/`typeset -x` of GH_REPO/GH_HOST.

    Distinct from a bare assignment PREFIX, and the distinction is the shell's, not
    ours: `GH_REPO=o/r; gh pr merge 31` sets a shell variable the child never sees,
    while `export GH_REPO=o/r; gh pr merge 31` puts it in the child's environment.
    Only the exported form reaches a merge in a LATER segment.

    DELIBERATELY COARSE, and it is the end of a line of hardening rather than a step
    in it. Any export-family word plus any mention of the selector counts -- the word
    need not lead the segment (`if export GH_REPO=o/r; then …`), and the name may be
    exported a step apart from its assignment (`GH_REPO=o/r; export GH_REPO; …`).
    Modelling those precisely means tracking shell variable state, which is
    interpreting a command this hook never runs. So the residue is spent on the SAFE
    side: `declare GH_REPO=o/r` and `export -n GH_REPO=o/r` do NOT export, yet both
    return True here and produce a FALSE BLOCK. That is fail-CLOSED and the operator
    can reword; the opposite error authorizes a cross-repo merge. See ADR 0030.
    """
    toks = [t.lstrip('({') for t in _tokenize(seg)]
    toks = [t for t in toks if t]
    if not any(t.rsplit('/', 1)[-1] in _EXPORT_WORDS for t in toks):
        return False
    return any(_names_gh_selector(t) for t in toks)

# Shorthands on `gh pr merge` that CONSUME a value: -R/--repo, -b/--body,
# -F/--body-file, -t/--subject. Under pflag, the rest of a cluster after one of
# these is that flag's VALUE, not more shorthands -- so `-tRelease` is subject
# "Release", NOT a repo selector. Scanning past them would false-block on any
# attached value containing an R.
_GH_VALUE_SHORTHANDS = frozenset('bFtA')

# gh pr create's value-taking flags. Its argv is read with these, not merge's, or a
# value such as `-BRelease` (base "Release") reads as -R (#1405).
_GH_CREATE_VALUE_FLAGS = frozenset({
    '-t', '--title', '-b', '--body', '-F', '--body-file', '-B', '--base', '-H', '--head',
    '-l', '--label', '-a', '--assignee', '-r', '--reviewer', '-m', '--milestone',
    '-p', '--project', '-T', '--template', '--recover', '--attach',
})
_GH_CREATE_VALUE_SHORTHANDS = frozenset('tbFBHlarmpT')

# A PR argument given as a URL rather than a number — it carries its own owner/repo.
_GH_PR_URL_RE = re.compile(r'^(?:https?://|git@|ssh://)', re.I)

_WS_RE = re.compile(r'\s')

# The same flags in the forms that take their value as the NEXT token. Their operand
# must be skipped, or `gh pr merge 31 --subject -R` reads the subject VALUE `-R` as a
# repo selector and false-blocks a legitimate merge.
_GH_VALUE_FLAGS = frozenset({
    '-b', '--body', '-F', '--body-file', '-t', '--subject',
    '-A', '--author-email', '--match-head-commit',
})


def _is_shorthand_cluster(tok):
    """True iff `tok` is a SINGLE-dash pflag shorthand cluster with a body (`-sR`,
    `-R`) rather than a long option (`--repo`), a bare `-`, or a non-option word.

    Extracted from _cluster_scan as a named predicate purely to reduce that
    function's branch count (CodeScene "Complex Conditional", #513); behavior
    unchanged."""
    return tok.startswith('-') and not tok.startswith('--') and len(tok) >= 2


def _cluster_scan(tok, value_shorthands=_GH_VALUE_SHORTHANDS):
    """Classify a single-dash pflag shorthand cluster.

    Returns 'repo' if it really carries `-R`, 'value' if it ENDS in a value-taking
    shorthand with no attached value (so the NEXT token is that value and must be
    consumed -- `-st -R` is subject "-R", not a repo selector), else None.

    gh uses spf13/pflag, which accepts clustered shorthands: `gh pr merge 31
    -sRother/repo` and `-sR other/repo` both set --repo. Matching only `-R` or
    `tok.startswith('-R')` missed every cluster where R was not first. pflag scans a
    cluster left to right and stops at the first value-taking shorthand, so this does
    the same -- anything after one of those, in the same token, is a value.
    """
    if not _is_shorthand_cluster(tok):
        return None
    body = tok[1:]
    for idx, ch in enumerate(body):
        if ch == 'R':
            return 'repo'
        if ch in value_shorthands:
            # Last char => the value is the next TOKEN; otherwise it is attached here.
            return 'value' if idx == len(body) - 1 else None
    return None


def _gh_scan_tokens(rest, value_flags=_GH_VALUE_FLAGS, value_shorthands=_GH_VALUE_SHORTHANDS):
    """Yield each word of a `gh pr` argv that is NOT consumed as a preceding flag's
    VALUE.

    `gh pr merge 31 --subject -R` must read `-R` as the subject's VALUE, not a repo
    selector, or a legitimate merge false-blocks; likewise `-st -R`, a cluster ENDING
    in a value-taking shorthand. Both shapes -- a `_GH_VALUE_FLAGS` word and a
    `_cluster_scan` 'value' cluster -- are skipped here.

    Extracted from gh_pr_repo_override and gh_pr_auto_merge, which carried identical
    skip loops, purely to reduce their complexity and nesting depth (CodeScene
    "Complex Method" / "Bumpy Road Ahead" / "Deep Nested Complexity", #513). Behavior
    is unchanged in both: the value-taking words are now YIELDED before being marked
    (rather than `continue`d past), which is inert because no `_GH_VALUE_FLAGS` word
    matches any selector test either caller applies -- none is `-R`/`--repo`, none
    matches _GH_PR_URL_RE, none is `--auto`, and each single-dash one classifies as
    'value', never 'repo'."""
    skip_value = False
    for tok in rest:
        if skip_value:
            skip_value = False
            continue        # this token is the previous flag's VALUE
        yield tok
        if tok in value_flags or _cluster_scan(tok, value_shorthands) == 'value':
            skip_value = True


def _argv_selects_other_repo(rest, create=False):
    """True iff a `gh pr` argv (the words after `gh`) carries a repo/host selector.

    Split out of gh_pr_repo_override purely to reduce its complexity and nesting
    depth (#513); behavior unchanged. `create` reads the argv with gh pr create's
    value flags and skips the URL test: create takes no positional (#1405)."""
    shorts = _GH_CREATE_VALUE_SHORTHANDS if create else _GH_VALUE_SHORTHANDS
    flags = _GH_CREATE_VALUE_FLAGS if create else _GH_VALUE_FLAGS
    for tok in _gh_scan_tokens(rest, flags, shorts):
        if tok in ('-R', '--repo') or tok.startswith('--repo='):
            return True
        if not create and _GH_PR_URL_RE.match(tok):
            # `gh pr merge https://github.com/other/repo/pull/31` selects the
            # repo positionally — same effect as -R, no flag involved. A URL
            # for THIS repo is over-blocked; that is fail-CLOSED and rare
            # (the normal form is a bare PR number).
            return True
        if _cluster_scan(tok, shorts) == 'repo':
            return True
    return False


def _iter_segments(cmd, _decode=False):
    """Yield every segment of `cmd` and of every string the shell will ADDITIONALLY
    execute (substitutions, interpreter payloads).

    Extracted purely to flatten the chunk-by-segment nesting in gh_pr_repo_override /
    gh_pr_auto_merge (CodeScene "Deep Nested Complexity", #513); behavior unchanged.
    The segment OPERATOR is dropped because neither caller consults it."""
    for chunk in _all_chunks(cmd, _decode=_decode):
        for _op, seg in split_segments(chunk):
            yield seg


def _gh_pr_argv(seg, subcommand):
    """The argv AFTER `gh` for a real `gh pr <subcommand>` invocation in `seg`, else
    None.

    Split out of gh_pr_repo_override / gh_pr_auto_merge purely to reduce their branch
    count and nesting depth (#513); behavior unchanged."""
    for fold in _case_readings(seg, 'gh'):   # APFS runs GH as gh (#1284)
        argv, raw = _command_argv(seg, 'gh', with_raw=True, wrapper_operands=True, fold=fold)
        if not argv or not _is_exe(argv[0], 'gh', fold):
            continue
        if _gh_find_pr_sub(argv[1:], subcommand, raw[1:] if raw else None) is not None:
            return argv[1:]
    return None


def _gh_pr_elsewhere(seg, subcommand, rest):
    """True iff `seg` runs its `gh pr <subcommand>` where the repository is unknown (#1574).
    `rest` is _gh_pr_argv's."""
    if _ELSEWHERE_SETS['chpst'][1] not in _listed_env(seg, toks_once(seg), 'gh'):
        return False
    return rest is not None or any(gh_pr(p, subcommand)[0] for p in _launched_payloads(seg))


@_past_comments(lambda got, other: got or other())
def gh_pr_repo_override(cmd, subcommand, _decode=None):
    """True iff a command containing a real `gh pr <subcommand>` invocation steers it
    at another repo/host, in either reading of a `$'…'` spelling (#1400). The two
    selector forms get DIFFERENT scopes, because they have different reach:

    * **Flag form** (`-R` / `-Rowner/repo` / `--repo` / `--repo=...`) -- scoped to the
      matching invocation's OWN argv, gh global flags before `pr` included (since
      `gh -R x pr merge 5` really does retarget). It cannot reach a sibling command,
      so a wider scope would only produce false blocks. ADR 0024's coarse
      whole-command substring test is right for its non-gating advisory but wrong as
      a gate: pr-grind's own auto-admin merge runs `gh -R "$OWNER/$REPO" pr view` and
      `gh pr merge --admin` inside ONE Bash call, so a whole-command test rejects the
      entire call and the merge never runs (reproduced in-tree before this was added).

    * **Env form** (`GH_REPO=` / `GH_HOST=`) -- scoped to the WHOLE command. An
      assignment is ambient: it survives quoting (`env "GH_REPO=o/r" gh …`), grouping
      (`(GH_REPO=o/r gh …)`), and interpreter wrapping (`GH_REPO=o/r bash -c 'gh pr
      merge 31'`, where the merge lands in a nested chunk the assignment's segment
      never contains). Segment-scoping it missed all three. Widening is safe for the
      pr-grind case above, which uses the flag form -- no in-tree command shape puts a
      literal `GH_REPO=`/`GH_HOST=` in a merge-bearing call.

    Detection is incomplete by nature -- a GH_REPO exported by an EARLIER Bash call,
    or a selector assembled by shell expansion (`sel=R; gh pr merge 31 -"$sel" o/r`),
    is invisible to a hook that never runs the command. That is acceptable HERE, and
    only here, because the direction of failure is safe: a miss returns to the
    pre-existing behaviour (the gate validates REPO_DIR's PR, as it always did), while
    a hit blocks. Defense-in-depth against the literal form -- never a boundary.
    Contrast the head-pin requirement, which was reverted precisely because a miss
    there would have failed OPEN.
    """
    if _decode is None:
        return any(gh_pr_repo_override.__wrapped__(cmd, subcommand, x) for x in [False] + _decodings(cmd))
    found = False
    env_selector = False
    for seg in _iter_segments(cmd, _decode):
        # Command-wide, not segment-scoped: see _env_selector_in_prefix. An
        # assignment anywhere may reach a merge anywhere, and which one it
        # reaches depends on ambient export state the hook cannot observe.
        if _env_selector_in_prefix(seg) or _exports_selector(seg):
            env_selector = True
        rest = _gh_pr_argv(seg, subcommand)
        if _gh_pr_elsewhere(seg, subcommand, rest):
            return True
        if rest is None:
            continue
        found = True
        if _argv_selects_other_repo(rest, subcommand == 'create'):
            return True
    # Env form last, and only once we know there IS such an invocation to steer --
    # otherwise a bare `GH_REPO=o/r gh pr view 5` would report a merge override.
    #
    # Both forms are token-based: tokenization has already dequoted and joined line
    # continuations, so every literal spelling the shell reassembles -- `env
    # GH_RE"PO"=o/r`, `env GH_RE\PO=o/r`, `GH_RE\<newline>PO=o/r` -- reaches the
    # matcher as one `GH_REPO=o/r` token, without a text-normalization pass that
    # would also match inert prose.
    return found and env_selector


# pflag's ParseBool FALSE spellings. `--auto=false` genuinely disables auto-merge, so
# blocking it would be a pure false block; anything NOT here fails CLOSED (gh rejects
# an unrecognized value outright, so treating it as auto costs nothing, while guessing
# the other way would hand over a bypass primitive).
_PFLAG_FALSE = ('0', 'f', 'F', 'false', 'FALSE', 'False')


def _is_auto_flag(tok):
    """True iff `tok` turns auto-merge ON -- bare `--auto`, or `--auto=<true-ish>`.

    Extracted from gh_pr_auto_merge as a named predicate purely to reduce its branch
    count and nesting depth (#513); behavior unchanged. `--disable-auto` is a
    DIFFERENT flag name under pflag (full-name match, not prefix), so it is left
    alone."""
    if tok == '--auto':
        return True
    return (tok.startswith('--auto=')
            and tok[len('--auto='):] not in _PFLAG_FALSE)


_GH_HEAD_UNREAD = '$(a word the shell expands)'
_NO_VALUE = r'(?!-)[^ \t\n\0%s]*' % ''.join(sorted(_GH_CREATE_VALUE_SHORTHANDS))   # short flags that take no value
_GH_BRANCH_ATTACHED_RE = re.compile(r'(?:--(head|base)=|-[^-=%s]*([HB])=?)(.*)' % ''.join(sorted(_GH_CREATE_VALUE_SHORTHANDS)), re.S)
# An expansion that may write a flag: at the start of a word, or in a flag's name.
_EXPANDED_FLAG_RE = re.compile(r'(?:--[^=]*|-' + _NO_VALUE + r')?[$`]', re.S)
# gh pr create's long flags that take no value. Any other long flag may take the next word.
_GH_CREATE_BOOL_FLAGS = frozenset({
    '--draft', '--dry-run', '--editor', '--fill', '--fill-first', '--fill-verbose',
    '--no-maintainer-edit', '--web', '--help',
})
_SHORT_VALUE_RE = re.compile(r'-' + _NO_VALUE + r'[%s]' % ''.join(sorted(_GH_CREATE_VALUE_SHORTHANDS)))
# A word that starts with an expansion, chr(5) here: once the shell may have moved it, a flag.
_BLANKED_FLAG_RE = re.compile(r'(?:--[^=]*|-' + _NO_VALUE + r')?' + chr(5))


def _may_be_empty(value):
    """Whether an attached value may expand to nothing. The rule is written, not read: a value
    with no text of its own (only expansions, chr(5), and patterns, chr(2)) may, as may one with
    a splitting brace (chr(4)) before its first text, so `-t"${T:-fix}"` counts. `--title "$T"`
    never moves the next word."""
    for ch in value:
        if ch == chr(4):
            return True
        if ch not in (chr(2), chr(5)):
            return False
    return True


# `${!}` is one PID; zsh splits `"${(@s:,:)x}"` too.
# Inside quotes only a plain `${name…}`, `${#name}` or a one-character special is one word: zsh's
# `${=x}`, `${(f)x}`, `${^x}` and any `[@]`, as in `${a[1,-1][@]}`, make many.
_MANY_WORDS_RE = re.compile(r'\$(?:@|[=~^]|\{(?!#?\w|[$?#!-]\}))|(?<!\$\{#)(?:\b[A-Za-z_]\w*|\])\[@\]')   # and zsh `$=x`; not the count ${#a[@]}
_ZSH_ARRAY_RE = re.compile(r'\$(?:\w+\[@\]|[=~^])')    # zsh `"$a[@]"`, `"$=x"`
# Where a pattern or a brace can make a flag: at the start of a word, in a flag's name or after a quoted part.
_FLAG_PLACE = r'(?<![^ \t\n])(?:--[^ \t\n\0=]*|-' + _NO_VALUE + r')?(?:\0[^ \t\n]*)?'
_MAY_SPLIT_RE = re.compile(r'\$[^ \t\n\'"\0]|`|[*?@+!]\(|' + _FLAG_PLACE + r'[*?]')   # `$!` may be no word
_FLAG_BRACE_RE = re.compile(_FLAG_PLACE + r'[{][^ \t\n]*')
_ASSIGN_PREFIX_RE = re.compile(r'[ \t\n]*(?:[A-Za-z_][0-9A-Za-z_]*=[^ \t\n`()]*[ \t\n]+)*')   # bash splits no assignment
_SINGLE_QUOTED_RE = re.compile(r"\$'(?:[^'\\]|\\.)*'|'[^']*'", re.S)



_SIMPLE_PARAM_RE = re.compile(r'\$(?:[0-9]|\w+|[@*!"-])')
_NONEMPTY_PARAM_RE = re.compile(r'\$(?:[$?#]|\{[$?#]\})')   # a PID, a status, a count: never empty, so text


def _expansions_blanked(seg):
    """`seg` with chr(5) for each character of an expansion the shell runs, quoted or not, so a
    word's own text shows; None when one cannot be read."""
    import shell_lex
    out, i, in_d = list(seg), 0, False
    while i < len(seg):
        c, end = seg[i], i + 1
        if c == '\\':
            i += 2
            continue
        if c == "'" and not in_d:
            i = seg.find("'", i + 1) % (len(seg) + 1) + 1
            continue
        if seg.startswith("$'", i) and not in_d:   # ANSI-C quoting: text
            j = i + 2
            while j < len(seg) and seg[j] != "'":
                j += 2 if seg[j] == '\\' else 1
            i = j + 1
            continue
        if c == '"':
            in_d = not in_d
        elif c == '`':
            end = shell_lex._backtick_span(seg, i)
        elif _NONEMPTY_PARAM_RE.match(seg, i):
            i = _NONEMPTY_PARAM_RE.match(seg, i).end()
            continue
        elif seg.startswith('$(', i):
            end = shell_lex._subst_body_end(seg, i + 1) + 1
        elif seg.startswith('${', i):
            end = shell_lex._param_span(seg, i, in_d)
        elif _SIMPLE_PARAM_RE.match(seg, i):
            end = _SIMPLE_PARAM_RE.match(seg, i).end() - seg.startswith('$"', i)
        if _runs_expansion(seg, i, end):
            if not end or end <= i:
                return None
            out[i:end] = chr(5) * (end - i)
        i = end
    return ''.join(out)


def _runs_expansion(seg, i, end):
    """Whether seg[i:end], as _expansions_blanked reads it, is an expansion the shell runs."""
    return seg[i] in '$`' and end != i + 1 or seg[i] == '$' and _SIMPLE_PARAM_RE.match(seg, i)


def _opens_subst(s, i):
    """Whether s[i] starts a `$(…)` that is no `$((…))` arithmetic."""
    import shell_lex
    return s.startswith('$(', i) and not (s.startswith('$((', i) and shell_lex._arith_closes(s, i))


def _comment_at(s, i, out):
    """Whether the `#` at s[i] starts a comment, `out` being what is read before it."""
    return s[i] == '#' and (not out or out[-1] in ' \t\n')


def _bracket_at_flag_place(unquoted):
    """A `[…]` pattern where _FLAG_PLACE stands, read word by word: a regex retried at each `[`
    of `--[[[…` takes quadratic time."""
    for w in re.split(r'[ \t\n]+', unquoted):
        i = w.find('[')
        if i < 0 or w.find(']', i + 1) < 0:
            continue
        place = re.match(r'--[^\0=]*|-' + _NO_VALUE, w)
        end = place.end() if place else 0
        if i <= end or w[end:end + 1] == '\0':
            return True
    return False


_REDIRECTION_RE = re.compile(
    r'(?:(?<![^ \t\n])[0-9]+)?(?:[<>]&[ \t]*-|(?:&>>?|<<<|<>|>>|>\||[<>]&?)(?!\()[ \t]*[^ \t\n<>|&;()]*)')


def _outside_quotes(s):
    """`s` with a NUL for each quoted character, as no expansion there makes a second word, and a
    space for each character of a comment. `"$@"` and `"${a[@]}"` make many: each keeps a `$@`,
    as does a quoted part whose end cannot be read. A quoted `${X:=v}` starts with chr(1)."""
    import shell_lex
    out, i, in_d = '', 0, False
    while i < len(s):
        step, kept = i + 1, ''
        single = None if in_d else _SINGLE_QUOTED_RE.match(s, i)
        if s[i] == '\\':
            step = i + 2
        elif single:
            step = single.end()
        elif in_d and _opens_subst(s, i):
            step = shell_lex._subst_body_end(s, i + 1) + 1
        elif in_d and s[i] == '`':
            step = shell_lex._backtick_span(s, i)
        elif in_d and s.startswith('${', i):
            step = shell_lex._param_span(s, i, True)
            kept = '$@' if step and _many_words(s, i, step) else chr(1) if step and _SETS_RE.search(s, i, step) else ''
        elif s[i] == '"':
            in_d = not in_d
        elif not in_d and _comment_at(s, i, out):
            step = (s + '\n').index('\n', i)
            kept = ' ' * (step - i)
        elif not in_d:
            kept = s[i]
        elif s.startswith('$$', i):
            step = i + 2                          # the PID: `$$@host` has no `$@`
        elif s.startswith('$@', i):
            step, kept = i + 2, '$@'
        elif _ZSH_ARRAY_RE.match(s, i):           # zsh: `"$a[@]"` is a word per element
            step, kept = _ZSH_ARRAY_RE.match(s, i).end(), '$@'
        if not step:
            break
        out += kept.ljust(min(step, len(s)) - i, chr(0))
        i = step
    return out if i >= len(s) and not in_d else '$@'.ljust(len(s), chr(0))


def _many_words(s, i, end):
    """Whether the quoted `${…}` in s[i:end] makes many words, read past its escapes and past the
    command substitutions in it, whose words stay inside them."""
    import shell_lex
    text, j = '', i
    while j < end:
        if s[j] == '\\':
            j += 2
        elif s.startswith('$$', j):
            j += 2                                # the PID: `$$@host` has no `$@`
        elif _opens_subst(s, j):
            stop = shell_lex._subst_body_end(s, j + 1) + 1
            if stop <= j:
                return True
            j = stop
        elif s[j] == '`':
            stop = shell_lex._backtick_span(s, j)
            if not stop or stop <= j:
                return True
            j = stop
        else:
            text += s[j]
            j += 1
    return bool(_MANY_WORDS_RE.search(text))


def _argv_branches(seg):
    """The branches a `gh pr create` in `seg` names, as ('H', name) for -H or --head and ('B', name) for
    -B or --base, in every spelling pflag takes, and _GH_HEAD_UNREAD as a head when the shell may add a
    flag that is not written out: an expansion outside quotes splits into words, and one where a flag may
    stand can be --head or --base."""
    if _gh_pr_argv(seg, 'create') is None:
        return set()
    # Cut comments, redirections and a `)` first: in `(… --head topic)>log` the branch is `topic`.
    raw = seg
    unquoted = _REDIRECTION_RE.sub(lambda m: ' ' * len(m[0]), _outside_quotes(seg).replace(chr(1), chr(0)))
    seg = ''.join(' ' if u in ' )' else c for u, c in zip(unquoted, seg))
    # The same words with chr(2) for each pattern character, as they may match no file, and chr(4)
    # for each splitting brace.
    closed, shut = [], False                     # a `[` with a `]` after it in its word, else literal
    for u in reversed(unquoted):
        shut = u == ']' or shut and u not in ' \t\n'
        closed.append(shut)
    braces = set()                               # each `{` of a word that brace expansion splits
    for m in re.finditer(r'[^ \t\n]+', unquoted):
        if '{' in m[0] and _brace_expands(m[0]):
            braces.update(m.start() + i for i, u in enumerate(m[0]) if u == '{')
    blank = _expansions_blanked(raw) or raw
    marked = ''.join(chr(5) if b == chr(5) else chr(2) if u in '*?' or u == '[' and s else chr(4) if i in braces else c
                     for i, (u, c, s, b) in enumerate(zip(unquoted, seg, reversed(closed), blank)))
    unquoted = _ASSIGN_PREFIX_RE.sub('', unquoted, count=1)
    unread = ('H', _GH_HEAD_UNREAD)
    found = {unread} if _may_add_flag(unquoted) else set()
    toks = _gh_pr_argv(seg, 'create') or ['$']
    marks = _gh_pr_argv(marked, 'create') or []
    # A value with a pattern or a brace may make no word or two: then a value may be a flag.
    flag, shifts = '', len(marks) != len(toks) or _expansions_blanked(raw) is None
    for tok, mark in zip(toks, marks if len(marks) == len(toks) else toks):
        if flag:
            if _names_branch(flag):
                found.add((_names_branch(flag), tok))
            if _value_may_be_branch(tok, mark, shifts):
                found.add(unread)
            shifts = shifts or chr(2) in mark or chr(4) in mark
            flag = ''
        elif _EXPANDED_FLAG_RE.match(tok):
            found.add(unread)
        elif tok in _GH_CREATE_VALUE_FLAGS or _cluster_scan(tok, _GH_CREATE_VALUE_SHORTHANDS) == 'value':
            flag = tok
        else:
            # `-t"$T"` takes the next word if $T is empty, and a flag gh adds later may take one.
            short = _SHORT_VALUE_RE.match(mark)
            shifts = shifts or bool(short and _may_be_empty(mark[short.end():])) or (
                tok[:2] == '--' and '=' not in tok and tok not in _GH_CREATE_BOOL_FLAGS)
            attached = _GH_BRANCH_ATTACHED_RE.fullmatch(tok)
            if attached:
                found.add(((attached[1] or attached[2])[0].upper(), attached[3]))
    return found - {('H', ''), ('B', '')}


def _may_add_flag(unquoted):
    """Whether the unquoted words of a create may make a flag that is not written out."""
    return _MAY_SPLIT_RE.search(unquoted) or _bracket_at_flag_place(unquoted) or any(
        _brace_expands(m[0]) for m in _FLAG_BRACE_RE.finditer(unquoted))


def _names_branch(flag):
    """'H' if `flag`, a create flag that takes a value, is --head or a cluster that ends in -H, 'B' if it
    is --base or one that ends in -B, else ''."""
    letter = {'--head': 'H', '--base': 'B'}.get(flag, '') if flag[:2] == '--' else flag[-1]
    return letter if letter in 'HB' else ''


def _value_may_be_branch(tok, mark, shifts):
    """Whether the value `tok` of a flag (`mark` as _argv_branches marks it) may be a --head or --base flag."""
    # A value here, a flag once a word before it may be gone or a pattern here makes two;
    # then `$B` may be `--head=x` too, so `-t"$T" --body "$B"` blocks. A space inside the
    # value of `-H Authorization: x` names no branch (git refuses one; a no-break space it takes).
    attached = _GH_BRANCH_ATTACHED_RE.fullmatch(tok)
    spelled = _GH_BRANCH_ATTACHED_RE.fullmatch(mark)     # a space an expansion holds is gone after it
    return (shifts or chr(2) in mark or chr(4) in mark) and (tok in ('--head', '--base') or _BLANKED_FLAG_RE.match(mark) or (
        attached and not (spelled and re.search(r'[ \t\n]', spelled[3].strip(' \t\n')))))


@_past_comments(lambda got, other: got | other())
def gh_pr_create_branches(cmd, _decode=None):
    """Each branch that a `gh pr create` in `cmd` names, as written: ('H', name) for the one it opens its PR
    for (#1525), ('B', name) for the one it opens it against (#1535). The caller must refuse what the shell
    would expand. ACCEPTED OVER-BLOCK: a `-B` that a body in "$(…)" holds between quotes of its own."""
    if _decode is None:
        return set().union(*(gh_pr_create_branches.__wrapped__(cmd, x) for x in [False] + _decodings(cmd)))
    found = set()
    for chunk in _all_chunks(cmd, _decode=_decode):
        for whole, segs, _op in _commands(chunk):
            found |= set().union(*map(_argv_branches, segs), _argv_branches(whole) if len(segs) > 1 else ())
    return found


def _commands(chunk):
    """The commands of split_segments(chunk) as (text, segments, operator before): that cuts `2>&1 --head x` at its
    `&` and `>|log` at its `|`, which end no command."""
    out, last = [], ''
    for op, seg in split_segments(chunk):
        if last in ('<', '>') and op in ('&', '|'):
            out[-1][0] += [op, seg]
            out[-1][1].append(seg)
        else:
            out.append([[seg], [seg], op])
        last = _outside_quotes(seg)[-1:]   # not an escaped `\>`
    return [(''.join(parts), segs, op) for parts, segs, op in out]


# Commands that only print, or end the shell: none changes a branch or a repository.
# Not sleep or wait: a branch may move while they hold the create back, as may a read of a FIFO,
# so the readers stand only in the create's pipeline.
_PRINTERS = frozenset((':', '[', 'cat', 'cut', 'echo', 'exit', 'grep', 'head', 'jq', 'ls', 'printf', 'pwd',
                       'tail', 'test', 'tr', 'true', 'wc'))
_READERS = frozenset(('cat', 'cut', 'grep', 'head', 'jq', 'tail', 'tr', 'wc'))
# The redirections that write no file.
_SETS_RE = re.compile(r'\$\{\w+(?:\[[^]]*\])?(?::?=|@P)')   # `${X:=v}` sets X, and `${X@P}` runs what X holds
_HARMLESS_REDIRECTION_RE = re.compile(r'[0-9]?(?:>(?:>?[ \t]*/dev/null|&[ \t]*(?:[0-9]+|-))|<[ \t]*/dev/null)(?![^ \t\n)])')


# `--body "$(cat <<'EOF' … EOF)"`: its text runs nothing, but has quotes and backticks the readers trip
# over. Every word up to it must be plain, so that the `"` does start a string, and the first line that
# starts with the delimiter must be the last. ACCEPTED MISS: bash 3.2 ends a `$(…)` at a `)` in the text.
_PLAIN_ARGS = r'''(?:(?:[ \t]|\\\n)+(?:[\w./:@=,+-]|'[^']*'|"[^"\\$`]*")+)'''
_BODY_TEXT_RE = re.compile(
    r'([ \t\n]*(?:cd' + _PLAIN_ARGS + r'[ \t]*&&\s*)?gh' + _PLAIN_ARGS + r'*(?:[ \t]|\\\n)+)'
    r'"\$\(cat <<[ \t]*(?:([\'"])(\w+)\2\n(?![ \t]*\3)(?:(?!\n[ \t]*\3).)*\n\3'
    r'|(\w+)\n(?![ \t]*\4)(?:(?!\n[ \t]*\4)(?:\\.|[^\\$`]))*\n\4)\n[ \t]*\)"', re.S)

# A printf whose first word is written out and is no option: `printf "$x"` may be `printf -v GH_REPO`.
_PRINTF_LITERAL_RE = re.compile(r'[ \t\n(]*printf[ \t]+(?:\'[^\'-][^\']*\'|"[^"$`\\-][^"$`\\]*"|[^ \t\n$`\'"\\-][^ \t\n$`\'"\\]*)(?:[ \t]|$)')


def _is_company(seg, piped=False, plain=False):
    """True iff `seg` is anything but a `gh pr create`, a `cd`, one of _PRINTERS or a git command that
    only prints, all written out (`"$o"` may be `--output=x`), or if it sets a variable or writes a file."""
    shape, toks = _outside_quotes(seg), toks_once(seg)
    rest = _HARMLESS_REDIRECTION_RE.sub('', shape)
    if re.fullmatch(r'[ \t\n]*[0-9]*-?[ \t\n)]*', rest):
        return False            # nothing, a comment, or the end of `2>&1` or `2>&-`
    # A `<` opens its file first, and a FIFO holds the create back until someone writes to it.
    if _writes_or_sets(seg, shape, rest):
        return True
    if _gh_pr_argv(seg, 'create') is not None:      # `timeout 60 gh` runs the same gh, `env -C /x gh` elsewhere
        lead = itertools.takewhile(lambda t: t.lstrip('(').rsplit('/', 1)[-1].casefold() != 'gh', toks)
        if _create_reads_file(_gh_pr_argv(seg, 'create'), '<<' in shape, plain):
            return True
        return any(t[:1] == '-' or '=' in t and not re.match(r'(?:GH|GITHUB)_TOKEN=', t) for t in lead)
    return '(' in rest or not (_record_cds(seg, []) is not None
                               or toks[0] in _PRINTERS and (piped or toks[0] not in _READERS)
                               and not (toks[0] == 'printf' and not _PRINTF_LITERAL_RE.match(seg))
                               or toks[0] == 'set' and re.fullmatch(r'(?:-[eux]*(?:o pipefail)? ?)+', ' '.join(toks[1:]))
                               or toks[0] == 'git' and toks[1:2] == ['rev-parse']   # status/diff/log/show can run programs a repo config names
                               and not any(t[:5] == '--out' or t == '--no-index' for t in toks)
                               and not re.search(r'[$`*?[{]', seg))


def _writes_or_sets(seg, shape, rest):
    """Whether `seg` writes a file, reads one with `<`, or sets a variable: `shape` is its
    _outside_quotes, `rest` that without the redirections that write no file."""
    return '>' in rest or re.search(r'(?<!<)<(?!<)', rest) or _seg_env_scope(seg) or chr(1) in shape or _SETS_RE.search(shape)


_GH_CREATE_FILE_FLAGS = ('--body-file', '--template', '--recover', '--attach')


def _create_reads_file(argv, heredoc, plain):
    """True iff the create reads a file, which may be a FIFO that holds it back past the check
    (#1525): -F/--body-file, -T/--template, --recover, --attach, but for a _prompt_body."""
    it = iter(argv)
    for t in it:
        if t == '--':
            return False
        name, eq, val = t.partition('=')
        if name in _GH_CREATE_FILE_FLAGS:
            v = val if eq else next(it, '')
            if not _prompt_body(name, v, heredoc, plain):
                return True
        elif t[:2] == '--':
            if not eq and name in _GH_CREATE_VALUE_FLAGS:
                next(it, '')
        elif t[:1] == '-' and len(t) > 1:
            if _cluster_reads_file(t, it, heredoc, plain):
                return True
    return False


def _cluster_reads_file(t, it, heredoc, plain):
    """_create_reads_file for the short flags of `t`, whose value, if none is glued on, is next in `it`."""
    for i, ch in enumerate(t[1:], 1):
        if ch in _GH_CREATE_VALUE_SHORTHANDS:
            v = t[i + 1:].removeprefix('=') or next(it, '')     # pflag reads `-F=-` as `-F -`
            return ch in 'FT' and not _prompt_body(ch, v, heredoc, plain)
    return False


# A command written out in full: plain words, escaped characters, quoted text with nothing in it to expand,
# and operators. No comment, variable, substitution or here-document, so every shell splits it where shlex does. ACCEPTED OVER-BLOCK: other
# unquoted characters that happen to be literal, as in `--title a^b`. Quoted they are taken, and to list
# more of them is how the gate came to guess. Nor a backslash and newline in single quotes, which the
# shell keeps and strip_continuations drops.
_PLAIN_RE = re.compile(r'''(?:[\w./:@=,+% \t\n&|;>-]|(?<=[\w./:@=,+%-])#|\\.|'(?:[^'\\]|\\(?!\n))*'|"(?:[^"\\$`]|\\.)*")*''', re.S)
# A whole path with nothing in it that a shell would expand, and no `..`. Not under /dev, /proc or /sys:
# such a file may be another one for gh than for the gate, or hold a reader back.
_WHOLE_PATH_RE = re.compile(r'(?!/(?:dev|proc|sys)/)(?:/(?!\.\.?(?:/|$))[\w.@:+,=-]+)+', re.ASCII)
_FIND = '/usr/bin/find'


@functools.lru_cache(maxsize=None)
def _is_small_file(path):
    """Whether `path` is a regular file under 1 MiB (GitHub takes a body of 64 KB), looked at and not opened.
    False after 1 s: a look at a network mount that hangs cannot be interrupted, and a hook killed at its
    timeout lets the command through. So a child looks. One that hangs is killed, but not waited for beyond a
    moment, as it may end only when the mount answers. Several slow looks in one command run into the
    deadline pre-pr-gate.sh sets for the whole parse (4 s, #1513), which blocks."""
    import subprocess
    try:
        child = subprocess.Popen([_FIND, '-L', path, '-maxdepth', '0', '-type', 'f', '-size', '-1048576c'],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    except OSError:
        return False
    try:
        return child.communicate(timeout=1)[0] == os.fsencode(path) + b'\n'
    except subprocess.TimeoutExpired:
        return False
    finally:                # also where the gate's own deadline ends the wait
        if child.poll() is None:
            child.kill()
            try:
                child.wait(timeout=0.1)
            except subprocess.TimeoutExpired:
                pass        # stuck in the kernel; it blocks as any other timeout does


def _prompt_body(flag, v, heredoc, plain):
    """Whether -F/--body-file `v` holds nothing back: `-` beside a heredoc reads no file, and a small
    regular file, unlike a FIFO, is read at once (#1552). Only in a `plain` command (_PLAIN_RE): in any other
    `v` may be a guess, and gh opens another file. ACCEPTED OVER-BLOCK: a relative path, as the cd before it
    decides which file that is. ACCEPTED MISSES: a FIFO put there after this look, by a job an earlier command
    left running, and a network mount that stalls between the look and the read. The first could push by
    itself, and no command can arrange the second."""
    return flag in ('--body-file', 'F') and (
        v == '-' and heredoc or plain and bool(_WHOLE_PATH_RE.fullmatch(v)) and _is_small_file(v))


def gh_pr_create_has_company(cmd):
    """True iff `cmd` runs anything beside a `gh pr create` that could move the branch or the
    repository a gate asked GitHub about (#1525): _has_companion_command's rule for a merge, with
    the commands that only print let through, as `--body "$(cat b.md)"` and `| tail -1` are common.
    ACCEPTED OVER-BLOCK, as there: what the shell runs after the create blocks too. To tell the order
    from the text takes a shell: each try at it let another `git push` through."""
    plain = bool(_PLAIN_RE.fullmatch(cmd))
    return _has_company(_BODY_TEXT_RE.sub(lambda m: m[1] + '""', cmd, count=1) if _BODY_TEXT_RE.match(cmd) else cmd, plain)


@_past_comments(lambda got, other: got or other())
def _has_company(cmd, plain):
    for mode in [False] + _decodings(cmd):
        chunks = _all_chunks(cmd, _decode=mode)
        # An escaped backtick inside backticks opens a command, which no chunk shows.
        if any('\\`' in chunk for chunk in chunks[1:]) or any(_pipeline_has_company(c, plain) for c in chunks):
            return True
    return False


def _pipeline_has_company(chunk, plain):
    """_is_company over each pipeline of `chunk`: a command that reads a file holds back only what
    runs after it, so it may stand in the create's own pipeline, as `| tail -1` does."""
    pipelines = []
    for whole, _segs, op in _commands(chunk):
        if op != '|' or not pipelines:
            pipelines.append([])
        pipelines[-1].append(whole)
    for wholes in pipelines:
        piped = any(_gh_pr_argv(w, 'create') is not None for w in wholes)
        if any(_is_company(w, piped, plain) for w in wholes):
            return True
    return False


@_past_comments(lambda got, other: got or other())
def gh_pr_auto_merge(cmd, subcommand, _decode=None):
    """True iff a real `gh pr <subcommand>` invocation carries `--auto`, in either
    reading of a `$'…'` spelling (#1400).

    `--auto` is a boolean flag with no short form, but pflag DOES accept the
    `--auto=<bool>` assignment form for booleans, so an exact-token match alone
    missed `gh pr merge 31 --auto=true` and let the queued merge through. Both
    spellings are matched. `--auto=false` (and pflag's other false spellings)
    genuinely disables auto-merge and is NOT matched -- blocking it would be a
    pure false block. An UNRECOGNIZED value fails CLOSED: gh rejects it
    outright, so treating it as auto costs nothing, while guessing the other
    way would hand over a bypass primitive. `--disable-auto` is a DIFFERENT
    flag name under pflag (full-name match, not prefix), so it is left alone.

    Scoped to the matching invocation's OWN argv, same as the flag form of
    `gh_pr_repo_override` above and for the same reason: `--auto` cannot
    reach a sibling command in the same Bash call, so a wider scope would
    only produce false blocks (e.g. a `gh pr view` earlier in the call whose
    unrelated text happens to contain the substring).

    Detection is incomplete by nature -- an evasion invisible to this
    tokenizer (shell expansion building the flag, a wrapper script) is not
    caught. That is acceptable here, and asymmetric with the reverted
    `--match-head-commit`-presence requirement in a load-bearing way: a miss
    on a REQUIRED flag fails OPEN (the merge proceeds unpinned, looking
    identical to a compliant one); a miss on a flag we REJECT fails safe (the
    merge proceeds exactly as it would have before this guard existed --
    never worse than the pre-existing behavior). See ADR 0030 Residual risk.
    """
    if _decode is None:
        return any(gh_pr_auto_merge.__wrapped__(cmd, subcommand, x) for x in [False] + _decodings(cmd))
    for seg in _iter_segments(cmd, _decode):
        rest = _gh_pr_argv(seg, subcommand)
        if rest is None:
            continue
        # NOTE: no `#`-comment skip here, deliberately. _tokenize retains
        # comments, so `gh pr merge 31 --squash # do not use --auto`
        # false-BLOCKS. Stopping the scan at a `#` token was tried and
        # REVERTED: shlex has already removed quoting, so a legitimate
        # hash-prefixed ARGUMENT is indistinguishable from a comment --
        # `gh pr merge '#feature' --auto` would stop the scan and hide a
        # live `--auto`, turning a false block into a fail-OPEN bypass.
        # Unknowable ⇒ keep the false block: it is visible and the
        # operator can reword; the bypass would not be.
        if any(_is_auto_flag(tok) for tok in _gh_scan_tokens(rest)):
            return True
    return False


@_past_comments(lambda got, other: max(got, other()))
def gh_pr_count(cmd, subcommand, _decode=None):
    """Count every `gh pr <subcommand>` COMMAND WORD the shell would run,
    across the command plus every substitution / interpreter payload.
    A `$'gh'` spelling counts as it reads decoded (#1400): the larger count wins.

    Used by the pre-merge gate's multi-merge guard. Counting command words
    rather than substring occurrences is what keeps prose that merely QUOTES
    the merge command — an issue comment, a --body, a test fixture's input
    string — from reading as N chained merges (issue #426), while still
    catching `bash -c "gh pr merge 1 && gh pr merge 2"` (the payload is a
    scanned chunk, and its merges are real command words)."""
    if _decode is None:
        return max(gh_pr_count.__wrapped__(cmd, subcommand, x) for x in [False] + _decodings(cmd))
    truncated = []
    chunks = _all_chunks(cmd, 0, truncated, _decode)
    count = sum(len(list(_iter_gh(c, subcommand, False))) for c in chunks)
    if truncated:
        # Recursion hit the depth cap, so a merge nested deeper than it expands
        # would score 0 — and the substring guard this replaced DID block those.
        # Restore that floor for this corner only: a raw occurrence count. Prose
        # never sits seven interpreter payloads deep, so the #426 false positive
        # does not come back, and the gate stays fail-CLOSED on what it cannot
        # fully parse.
        # Strip shell quoting first: the shell normalizes `g"h" p"r" merge` to a
        # real invocation, and a literal-only regex found nothing there — leaving
        # the fallback reporting 0 on exactly the input it exists to catch.
        # Drop the `$` of an ANSI-C `$'...'` too, or the normalization leaves
        # `$gh $pr merge` and the fallback reports 0 on the very input it is for.
        flat = re.sub(r'\$(?=[\'"])', '', cmd)
        flat = re.sub(r'[\'"\\]', '', flat)
        count = max(count, len(re.findall(
            r'\bgh\s+pr\s+' + re.escape(subcommand) + r'\b', flat)))
    return count


def _gh_fold_main(matches, chunks):
    """Yield the MAIN-chunk `gh pr` matches with every nested chunk's cds folded in.

    Split out of gh_pr purely to reduce its complexity (CodeScene "Complex Method" /
    "Bumpy Road Ahead", #510)."""
    nested = None   # read once -- see _commit_matches
    for r in matches:
        # An ABSOLUTE target (an absolute `git -C`, or an '&&'-proved absolute cd) fixes
        # the repo no matter what any payload did, so it is never overridden.
        if r[1].startswith('/'):
            yield r
            continue
        # Current-shell payload cds count for a main-chunk match too -- see git_commit.
        if nested is None:
            nested = _nested_cds(chunks[1:])
        yield (r[0], r[1], r[2],
               _untrusted_cd(([r[3]] if r[3] else []) + nested) if nested else r[3])


def _gh_scan_nested(chunks, subcommand, fold):
    """Yield every `gh pr <subcommand>` found in a NESTED chunk.

    Split out of gh_pr purely to reduce its complexity (#510)."""
    every_cd = None   # read once -- see _commit_matches
    for chunk in chunks[1:]:
        for r in _iter_gh(chunk, subcommand, False, fold):
            if every_cd is None:
                every_cd = _nested_cds(chunks) + _moved_shells(chunks)
            # Every cd in the whole command, order-independent -- _nested_cds.
            # `r[3]` is CARRIED, not discarded: rebuilding this field purely from
            # _nested_cds dropped the scanner's own verdict, which since #593 can
            # be `_TORN_SCOPE` -- so `bash -c 'X=$(printf x y) gh pr merge 1'`
            # came back with an EMPTY untrusted scope and the gate anchored the
            # cwd repo (verified) while the nested merge targeted another. The
            # git sibling at _fold_main already folds `r[3]` in exactly this way;
            # this makes the two agree rather than special-casing one.
            yield (r[0], r[1], r[2],
                   _untrusted_cd(([r[3]] if r[3] else []) + every_cd))


def _gh_matches(chunks, subcommand, fold):
    """Yield the 4-tuple of every `gh pr <subcommand>` in every chunk, main chunk first."""
    yield from _gh_fold_main(_iter_gh(chunks[0], subcommand, True, fold), chunks)
    yield from _gh_scan_nested(chunks, subcommand, fold)


def _gh_reading(chunks, subcommand, fold):
    """gh_pr's scan of every chunk under one reading of the gh command word, or None."""
    return _one_scope(_gh_matches(chunks, subcommand, fold))


@_past_comments(_agreed, torn=_torn_scope)
def gh_pr(cmd, subcommand, with_untrusted_cd=False, truncated=None):
    """Detect a real `gh pr <subcommand>` (create/merge) via command-word
    analysis. Returns (present: bool, target_dir: str, pr_num: str), plus a 4th
    element (untrusted_cd: str) when with_untrusted_cd=True — see _untrusted_cd and
    git_commit. Default stays a 3-tuple so every existing caller is unaffected. gh global
    flags before the subcommand (gh --repo owner/repo pr create, gh --hostname h
    pr merge 5) are skipped, including a single value token after each flag. cd
    trust is operator-aware; command substitutions ($(...), backticks) are
    scanned (subshell cwd → target_dir ''). `truncated`: see _decoded_chunks."""
    chunks = _all_chunks(cmd)
    r = _gh_chunks(chunks, subcommand)
    d, d3 = _decoded_chunks(cmd, chunks, truncated)
    if d:
        f = _gh_chunks(d, subcommand)      # as git_commit (#1400)
        if d3 is not None:
            f = _versions(f, _gh_chunks(d3, subcommand))
        r = _merge_decoded(r, f, f[2] if f else '')
    if not r:
        r = (False, '', '', '')
    if subcommand == 'create':      # no number yet: the one found is another argument's or a comment's
        r = (*r[:2], '', r[3])
    return r if with_untrusted_cd else r[:3]


def _gh_chunks(chunks, subcommand):
    # Exact first, then the folded reading, as git_commit does (#1284).
    r = _gh_reading(chunks, subcommand, False)
    if any(len(_case_readings(c, 'gh')) > 1 for c in chunks):
        f = _gh_reading(chunks, subcommand, True)
        r = _merge_readings(r, f, (r or f)[2] if (r or f) else '')   # main's PR number
    return r


# ── Effective cwd of a file-write in a Bash command (#347 item 2) ──────────────
# The design-review marker gates must anchor on the directory a write LANDS in, not
# the payload cwd, when the command changes directory inline (`cd /repo && > f`).
# The prior gates were cd-blind: the read gate anchored on the payload cwd and the
# detector armed against the process cwd, so `cd /pending-repo && > src/impl.sh`
# checked/armed the WRONG repo (design §2/§9, confirmed HIGH in #346).
#
# effective_cwd() resolves a leading single ABSOLUTE PLAIN-LITERAL `cd` and is BEST-EFFORT
# (the second tuple element is always True): a shape it cannot resolve falls back to the
# payload cwd — the pre-existing cd-blind anchor — so the result is never WORSE than before,
# only better in the confident case (see the effective_cwd docstring and ADR 0021). It is NOT
# a fail-closed contract. The constraints mirror ADR 0018's standalone-cd rule (the
# merge-time nudge parser): an absolute, `..`-free literal resolves identically under bash's
# default logical `cd` and the downstream `git -C`, while a relative operand is subject to
# CDPATH and a `..` diverges through symlinks.
_CD_UNSAFE_RE = re.compile(r'[$`*?\[\]{}~\s]')
_ASSIGN_LEAD_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*\+?=')


def _abs_cd_target(target):
    """Return an ABSOLUTE plain-literal `cd` operand we can trust, else ''. Only
    absolute literals are resolved: a RELATIVE operand is subject to CDPATH (which can
    send `cd sub` outside the payload cwd), so it is left to the best-effort payload
    anchor instead. Rejects '..' (diverges through symlinks under logical vs physical
    cd) and any shell-expansion/glob/whitespace metachar."""
    if (target and target.startswith('/')
            and '..' not in target.split('/')
            and not _CD_UNSAFE_RE.search(target)):
        return target
    return ''


def effective_cwd(cmd, payload_cwd):
    """Return (cwd, ok) — the directory a file-write in `cmd` runs in, given the
    shell starts in `payload_cwd`. The anchor only needs to identify the WRITE's
    REPOSITORY (the gate keys markers on the git-common-dir), not the exact subdir.

    BEST-EFFORT (not fail-closed): the second tuple element is always True — a caller
    never blocks on this. When the write's cwd cannot be resolved confidently, it returns
    the PAYLOAD cwd, i.e. the pre-existing cd-blind anchor, so the result is never WORSE
    than before this parser existed. It only IMPROVES the confident case:

      * No `cd` → payload_cwd (behavior unchanged).
      * A single builtin `cd` (optionally `builtin`/`command`-wrapped) to an ABSOLUTE
        plain literal, reached before any real command word via ''/';'/newline/'&&' → the
        target, but ONLY when it is a searchable DIRECTORY (`isdir` AND `os.access` X_OK —
        both, since X_OK alone passes an executable file like `cd /bin/ls`): a `cd` into a
        missing, non-searchable, or non-directory target fails, leaving the
        write in the prior cwd (`;`) or short-circuiting it (`&&`), so the prior cwd is
        kept. Absolute-only is deliberate — a RELATIVE operand is subject to CDPATH
        (`cd sub` can land outside the payload cwd), so it is left to the payload anchor
        rather than mis-resolved.
      * ANY ambiguous shape — relative/opaque target, >1 cd, a cd AFTER a real command, a
        cd behind '||'/'|'/'&', a subshell-grouped cd, or a stray `cd` token inside
        `if`/`while`/a group → falls back to payload_cwd.

    Statically resolving every shell cd is undecidable (a `cd` in a function/alias, an
    interpreter one-liner, `xargs`, ambient CDPATH…); those stay the ADR 0006
    hostile-dispatcher residual. The design-review gate is cooperative-mis-fire
    protection, so a best-effort accuracy bump is the right posture — see ADR 0021."""
    cwd = payload_cwd
    seen_cd = False
    seen_cmd = False
    for op, seg in split_segments(cmd):
        done, cwd, seen_cd, seen_cmd = _cwd_step(
            op, seg, cwd, payload_cwd, seen_cd, seen_cmd)
        if done is not None:
            return done
    return cwd, True


def _cwd_step(op, seg, cwd, payload_cwd, seen_cd, seen_cmd):
    """One segment of effective_cwd's scan. Returns
    (done, cwd, seen_cd, seen_cmd): `done` is a resolved (cwd, True) tuple to
    return IMMEDIATELY (best-effort give-up or final), or None to keep scanning
    with the (possibly updated) cwd/seen_* state. Split out of effective_cwd purely
    to bound its complexity; the semantics are unchanged (see that docstring)."""
    # '&' is NOT like '||'/'|': it BACKGROUNDS the preceding list in a subshell, so its
    # `cd` never moved the FOREGROUND shell — the write after '&' runs in payload_cwd
    # regardless of seen_cmd (`cd /x && true & > f` writes in payload, not /x). Give up
    # unconditionally, else we'd anchor to the wrong repo (a real fail-open).
    if seen_cd and op == '&':
        return (payload_cwd, True), cwd, seen_cd, seen_cmd
    # '||'/'|' after a cd need care. If a command has ALREADY run in the cd's target
    # (seen_cmd), the cd stuck (it moved this same shell) and this branch runs there
    # too — `cd /x && false || w` leaves the write in /x — so keep the resolved cwd. If
    # the operator is DIRECTLY after the cd (no intervening command), the cd's own
    # success gates it — `cd /x || w` runs the write only if the cd FAILED, i.e. in
    # payload — so payload.
    if seen_cd and op in ('||', '|'):
        return ((cwd if seen_cmd else payload_cwd), True), cwd, seen_cd, seen_cmd
    if not seg:
        return None, cwd, seen_cd, seen_cmd
    toks = _tokenize(seg)
    if not toks:
        return None, cwd, seen_cd, seen_cmd
    # A bare '(' / ')' token is real subshell grouping (substitutions keep their
    # paren inside one token), so this flags only true grouping.
    subshell = any(t in ('(', ')') for t in toks)
    i = 0
    while i < len(toks) and _ASSIGN_LEAD_RE.match(toks[i]):
        i += 1  # skip leading NAME=val / NAME+=val assignments to the command word
    # `builtin cd /x` / `command cd /x` are the only wrappers that still move the
    # PARENT shell's cwd (env/sudo/nice/… fork a child). Strip a run of them (EXACT
    # tokens — a path-qualified `/x/command` is an external program, not the builtin)
    # so the real `cd` is reached — else `builtin cd /pending && <write>` fast-allows.
    while i < len(toks) and toks[i] in ('builtin', 'command'):
        i += 1
    cw = toks[i] if i < len(toks) else ''
    # The cd command word must be EXACTLY `cd` — a path-qualified `/tmp/cd` is an
    # EXTERNAL executable that runs in a child process and CANNOT change the parent
    # shell's cwd, so trusting its operand would anchor the gate on a dir the write
    # never entered (`/tmp/cd /clean && sed` writes in payload_cwd). Not-exactly-`cd`
    # paths fall through to the stray-`cd`-token check below (endswith('/cd')).
    is_cd = (cw == 'cd')
    # A `cd` that is NOT the clean command word we handle below — inside a conditional
    # (`if cd /x; then …`), a loop, a group, or a path-qualified external — changes (or
    # fails to change) the cwd in a way we cannot attribute. Detect ANY stray `cd`-ish
    # token and give up. (`cd` as a mere argument, e.g. `grep cd f`, only reaches a
    # FILE-MODIFYING block for the rare command that both file-mods and carries a bare
    # `cd` word; accepted conservative over-block.)
    handled_cd_idx = i if is_cd else -1
    for k, t in enumerate(toks):
        if k == handled_cd_idx:
            continue
        if t == 'cd' or t.endswith('/cd'):
            return (payload_cwd, True), cwd, seen_cd, seen_cmd   # give up → cd-blind anchor
    if is_cd:
        if seen_cd or seen_cmd or subshell or op not in ('', '&&', ';'):
            return (payload_cwd, True), cwd, seen_cd, seen_cmd   # give up → cd-blind anchor
        # Require EXACTLY one operand — `cd /a b` / bare `cd` are ambiguous.
        rest = toks[i + 1:]
        if len(rest) != 1:
            return (payload_cwd, True), cwd, seen_cd, seen_cmd   # give up → cd-blind anchor
        target = _abs_cd_target(rest[0])
        if not target:
            return (payload_cwd, True), cwd, seen_cd, seen_cmd   # relative/opaque → payload
        # Trust the absolute target only if bash could actually ENTER it: it must be a
        # DIRECTORY (isdir) AND searchable (os.access X_OK). Both are needed — isdir
        # alone passes an unsearchable dir (cd fails), and X_OK alone passes an
        # executable regular file like `cd /bin/ls` (cd fails, "not a directory"). A
        # `cd` that fails leaves the write in the PRIOR cwd (`;`/newline) or
        # short-circuits it (`&&`), so keeping the prior cwd is correct either way —
        # closing `cd /missing ; write`, `cd /unsearchable ; write`, and `cd /file ; write`.
        cwd = target if (os.path.isdir(target) and os.access(target, os.X_OK)) else cwd
        seen_cd = True
    elif cw == '':
        return None, cwd, seen_cd, seen_cmd  # pure assignment / empty segment — no cwd change
    else:
        seen_cmd = True  # a real command word; a LATER cd can no longer compose
    return None, cwd, seen_cd, seen_cmd


def _literal_abs(path):
    """`path` when it is an absolute literal the gate can resolve, else ''.

    Unlike _abs_cd_target this allows whitespace: these values come out of the
    tokenizer with their quotes removed, so a space was quoted in the command. It
    still refuses anything bash would expand or that names no fixed directory: a
    `$` or backtick (quote provenance is gone, so even a single-quoted one is
    refused), glob and brace-expansion characters (even quoted, for the same reason),
    a `..` component and a CR/LF."""
    if not path.startswith('/') or '..' in path.split('/'):
        return ''
    return '' if re.search(r'[$`*?\[{\r\n\0]', path) else path


# Redirection operators, longest first, with an optional fd number in front. Only the
# write-opening ones name a destination; `<>` opens read-write and creates the file.
_WA_REDIR_RE = re.compile(r'(\d*)(&>>|&>|>>|>\||>&|<>|<<<|<<-|<<|<&|>|<)')
_WA_WRITE_OPS = frozenset(('>', '>>', '>|', '&>', '&>>', '<>'))


def _shell_commands(text, cut=None):
    """The simple commands of `text`, each a list of tokens, yielded as each one ends.
    Raises ValueError where the text cannot be read; the commands before that point
    have been yielded already, so a caller keeps them.

    One pass, with the quoting of every word known by construction: a token is
    ('w', value, quoted) for a word -- its text with quotes and escapes removed, and
    whether any part of it was quoted, escaped or expanded -- or ('r', op) for a
    redirection operator. A quoted `">"` is therefore a word, never an operator. A
    command ends at an unquoted newline, `;`, `&`, `|` or paren (`&>` is a redirection,
    not a separator); a word-start `#` comments to the end of its line. Inside
    `[[ ... ]]` and `(( ... ))` a `<` or `>` compares and is part of a word. Where a
    `$(...)`, `${...}`, backtick or `$'...'` ends is shell_lex's answer -- the one the
    gate classifiers share, because two readers that disagree about a substitution's
    end are a bypass in whichever is wrong. Their contents stay inside the word (the
    caller scans substitution bodies as chunks of their own), and such a word is never
    a literal path.

    Heredoc bodies are expected to be cut out already (cmdword.heredoc_frees); an
    operator left in is read as a redirection whose target word is skipped. Bash
    removes a line continuation before it reads operators, this after: where one
    splits an operator (`>\\<newline>|` is `>|`), its span is appended to `cut` (when
    a list), for _wa_commands to remove and read the text again."""
    import shell_lex
    ready, cur, word = [], [], []
    quoted = in_word = in_test = False
    i, n = 0, len(text)

    def end_word():
        nonlocal word, quoted, in_word, in_test
        if in_word:
            w = ''.join(word)
            if not quoted and w == '[[' and all(
                    t[0] == 'w' and not t[2] and t[1] in _WA_RESERVED for t in cur):
                in_test = True              # a conditional: `<`/`>` compare in here
            elif not quoted and in_test and w == ']]':
                in_test = False
            cur.append(('w', w, quoted))
        word, quoted, in_word = [], False, False

    def end_cmd():
        nonlocal cur, in_test
        end_word()
        if cur:
            ready.append(cur)
        cur, in_test = [], False

    def span_end(j, dq=False):
        # Index past the expansion or quote starting at text[j], or None if there is
        # none there; ValueError if it starts one that never ends. Inside double
        # quotes (dq) `$'` is literal text, not an ANSI-C quote.
        if text.startswith("$'", j) and not dq:
            e = shell_lex._ansi_c_span(text, j)
        elif text.startswith('$((', j) and shell_lex._arith_closes(text, j):
            e = shell_lex._paren_matches[1][j + 1] + 1
        elif text.startswith('$(', j) or (text[j] in '<>' and text.startswith('(', j + 1)):
            e = shell_lex._subst_body_end(text, j + 1)
            e = None if e < 0 else e + 1
        elif text.startswith('${', j):
            e = shell_lex._param_span(text, j, dq)
        elif text[j] == '`':
            e = shell_lex._backtick_span(text, j)
        else:
            return None
        if e is None:
            raise ValueError('unterminated expansion')
        return e

    prev, shell_lex._cmdword_on[0] = shell_lex._cmdword_on[0], True   # bash-exact reads
    try:
        while i < n:
            if ready:
                yield from ready
                ready.clear()
            c = text[i]
            if not in_word:
                # Once per run of continuations (at its first), so a long run is
                # walked once, not once per continuation in it.
                if (cut is not None and text.startswith('\\\n', i)
                        and (i < 2 or text[i - 2:i] != '\\\n') and _wa_op_split_at(text, i)):
                    j = i
                    while text.startswith('\\\n', j):
                        j += 2
                    cut.append((i, j))
                if c in ' \t' or text.startswith('\\\n', i):
                    i += 2 if c == '\\' else 1    # blank, or a line continuation
                    continue
                if c == '#':
                    nl = text.find('\n', i)
                    i = n if nl < 0 else nl
                    continue
                # An arithmetic command, `(( ... ))`, at command start: one word.
                if not cur and text.startswith('((', i):
                    shell_lex._arith_closes(text, 0)    # fills the paren matches for text
                    close = shell_lex._paren_matches[1].get(i + 1)
                    if close is not None and text.startswith(')', close + 1):
                        cur.append(('w', text[i:close + 2], True))
                        i = close + 2
                        continue
                if not in_test and not (c in '<>' and text.startswith('(', i + 1)):
                    m = _WA_REDIR_RE.match(text, i)
                    if m:
                        cur.append(('r', m.group(2)))
                        i = m.end()
                        continue
            if c in ' \t':
                end_word()
                i += 1
                continue
            if c == '&' and text.startswith('>', i + 1) and not in_test:
                end_word()                          # `a&>f`: a redirection follows
                continue
            if c in '<>' and not in_test and not text.startswith('(', i + 1):
                end_word()                          # `a>b`: the operator follows
                continue
            if in_test and c in '&|\n':
                end_word()                  # `&&`, `||`, newline inside `[[ ]]` join tests
                i += 1
                continue
            if c in '\n;&|()' and not (in_test and c in '()'):
                end_cmd()
                i += 1
                continue
            in_word = True
            if c == '\\':
                if text.startswith('\n', i + 1):
                    i += 2          # a line continuation: bash removes it, so it quotes nothing
                    continue
                if i + 1 < n:
                    word.append(text[i + 1])
                quoted = True
                i += 2
                continue
            if c == "'":
                e = text.find("'", i + 1)
                if e < 0:
                    raise ValueError('unterminated quote')
                word.append(text[i + 1:e])
                quoted, i = True, e + 1
                continue
            if c == '"':
                j = i + 1
                while j < n and text[j] != '"':
                    if text[j] == '\\':
                        j += 2
                    elif text[j] in '$`':
                        e = span_end(j, dq=True)
                        j = j + 1 if e is None else e
                    else:
                        j += 1
                if j >= n:
                    raise ValueError('unterminated quote')
                word.append(re.sub(r'\\(\n)|\\([$`"\\])',
                                   lambda m: m.group(2) or '', text[i + 1:j]))
                quoted, i = True, j + 1
                continue
            e = span_end(i) if c in '$`<>' else None
            if e is None:
                word.append(c)
                i += 1
                continue
            if text.startswith("$'", i):
                # $'/plain/path' is that literal; with escapes it is a value this does
                # not decode: NUL (which no bash word holds) marks the word unreadable.
                body = text[i + 2:e - 1]
                word.append('\0' if '\\' in body else body)
            else:
                word.append(text[i:e])
            quoted, i = True, e
        end_cmd()
        yield from ready
    finally:
        shell_lex._cmdword_on[0] = prev


# A run of operator characters, line continuations, and another run: where a split
# operator can be (quoted text matches too; _shell_commands decides).
_WA_OP_CAND = re.compile(r'[<>&|;](?:\\\n)+[<>&|;]')


def _wa_commands(text):
    """_shell_commands, with every line continuation that splits an operator removed
    as bash removes it (joining operator characters changes no quoting, so the spans
    one pass finds stand; a heredoc a join makes, `<\\<newline><EOF`,
    cmdword.heredoc_frees has already set aside, reading continuations as bash does).

    Where no split can be (_WA_OP_CAND), one pass streams the commands as read. Where
    one can, a first pass only finds the splits and the joined text is then read
    once, streamed: every destination comes out in the order bash writes it, so the
    caller's caps and deadline take the later ones first, never an early one."""
    if not _WA_OP_CAND.search(text):
        yield from _shell_commands(text)
        return
    cut = []
    try:
        for _ in _shell_commands(text, cut):
            pass
    except ValueError:
        pass                    # the read below stops at the same place, and says so
    if cut:
        parts, prev = [], 0
        for i, j in cut:
            parts.append(text[prev:i])
            prev = j
        parts.append(text[prev:])
        text = ''.join(parts)
    yield from _shell_commands(text)


_WA_RESERVED = frozenset(('if', 'then', 'elif', 'else', 'do', 'while', 'until', '!', '{',
                          'time', 'coproc'))


# A `#` that may start a comment (over-approximate: one in a quoted string matches too).
_WA_HASH = re.compile(r'(?:^|[\s;&|(){\'"`])#')


# Bash's multi-character operators, longest first.
_WA_OPS = ('&>>', ';;&', '<<<', '>>', '>|', '>&', '<<', '<>', '<&', '&>', '&&', '||',
           '|&', ';;', ';&')


def _wa_ops(run):
    """`run`, a string of operator characters, split as bash reads it (greedy)."""
    out, i = [], 0
    while i < len(run):
        op = next((o for o in _WA_OPS if run.startswith(o, i)), run[i])
        out.append(op)
        i += len(op)
    return out


def _wa_op_split_at(text, i):
    """True when the unquoted line continuation(s) at text[i] split an operator: the
    operator characters on its two sides read differently joined. Unquoted, as
    _shell_commands only reaches here outside quotes; an operator character escaped
    by an odd run of backslashes ends the left side (bash reads it as a word
    character; an even run is escaped backslashes, and the operator stands)."""
    h = i
    while h > 0 and text[h - 1] in '<>&|;':
        b = h - 1
        while b > 0 and text[b - 1] == '\\':
            b -= 1
        if (h - 1 - b) % 2:
            break
        h -= 1
    if h == i:
        return False
    j = i
    while text.startswith('\\\n', j):
        j += 2
    k = j
    while k < len(text) and text[k] in '<>&|;':
        k += 1
    left, right = text[h:i], text[j:k]
    return bool(right) and _wa_ops(left + right) != _wa_ops(left) + _wa_ops(right)


def _wa_uncont_comments(cmd):
    """`cmd` with the line continuation dropped from each line _wa_comment_cont flags."""
    lines = cmd.split('\n')
    return '\n'.join(line[:-1] if k < len(lines) - 1 and line.endswith('\\')
                     and _WA_HASH.search(line) else line for k, line in enumerate(lines))


def _wa_comment_cont(cmd):
    """True when a line followed by a newline may be a comment ending in a backslash.
    Line by line, so it stays linear: one regex spanning `#` to the line end rescans
    the rest of the line from every `#`."""
    return any(line.endswith('\\') and _WA_HASH.search(line)
               for line in cmd.split('\n')[:-1])


def _wa_unsure(path):
    """True when `path`, a write target, is neither a plain absolute literal (an
    anchor), a relative one (the payload-cwd anchor's) nor a `$`/backtick expansion
    (the documented residual): a spelling this does not model, so the scan cannot
    call itself complete -- braces, globs, `..`, an ANSI-C quote with escapes (NUL,
    see _shell_commands), a CR or LF left in the word."""
    if _literal_abs(path):
        return False
    if re.search(r'[\r\n\0]', path):
        return True
    return path.startswith('/') and not re.search(r'[$`]', path)


def _cmd_write_anchors(tokens, is_write=None, status=None):
    """Absolute paths one simple command writes or runs git in, yielded in order: each
    write-redirection target and `tee` operand (a file; its repository is the one its
    parent, or a symlink it names, lies in), and the directory a `git -C` chain lands
    in. `tokens` is one command from _shell_commands. A target spelled in a shape
    this does not model (_wa_unsure) sets status['incomplete'] when `status` is a
    dict.

    `/dev/null` and `>&2`-style duplications open nothing; `>&file` does. The `git -C`
    directory counts only when `is_write` (if given) calls the git invocation itself,
    redirections removed, file-modifying: `git -C /r status > /x/log` writes into /x,
    not /r. Paths are lexical: this touches no filesystem, so a stalled mount named
    in a command cannot hold the caller (the gate resolves symlinks later, under its
    deadline). The command word is found through launcher
    words (`command`, `sudo -u u`, `env A=1`, `timeout 5`, ...) by the same _command_argv
    the commit and merge detectors use."""
    seen = set()
    # APFS runs GIT and TEE as git and tee, but the launcher walk protected only the
    # exact names, so `sudo -n GIT -C /r` lost its anchor. A walk that matches the names
    # case-insensitively is ADDED to the exact one, never put in its place: only the
    # exact walk anchors /r in `sudo -u GIT git -C /r` (#1247). No word is rewritten, and
    # the folded walk runs only when a re-cased git or tee is present. It reads such a
    # word as the command wherever the exact walk reads the lowercase one, so it shares
    # that walk's over-blocks: `env -u TEE cp /a /b` anchors /a as `env -u tee` does.
    # It is skipped when no word is a re-cased git or tee (narrowing that by position is
    # not safe: the walk drops redirection operands and assignments, so a word's place
    # is not its role), and its anchors are not re-derived when it finds the same argv.
    # The whole word to _wrapper_base: a path spelling a builtin (/x/EXEC) is a program.
    recased_target = recased_launcher = False
    for t in tokens:
        b = t[1].rsplit('/', 1)[-1] if t[0] == 'w' else ''
        if b == b.casefold():
            continue
        recased_target = recased_target or b.casefold() in ('tee', 'git')
        recased_launcher = recased_launcher or _wrapper_base(t[1], True) in _ANY_WRAPPERS
        if recased_target and recased_launcher:
            break
    files, argv = _wa_argv(tokens, status, False)
    for a in _wa_emit(list(files), argv, is_write, status):
        seen.add(a)
        yield a
    # The launcher-only reading too (#1257): `SUDO -u TEE tee /r/f` keeps TEE as the value.
    # Each pass only when it can differ: with no re-cased launcher _LAUNCHERS is the exact
    # walk, and with no re-cased tee/git the full fold is the _LAUNCHERS walk.
    # A launcher option's value read as the command, as before #1272, is kept as well:
    # `env -u tee git git -C /r` runs `git git`, which a git alias can turn into `git -C /r`.
    folds = (False,) + ((_LAUNCHERS,) if recased_launcher else ()) + ((True,) if recased_target else ())
    valued = any(t[0] == 'w' and _wrapper_base(t[1], True) in _DETACHED_VALUE_OPTS for t in tokens)
    argvs = [argv]
    for fold, arity in [(f, a) for f in folds for a in ((True, False) if valued else (True,))][1:]:
        files, fargv = _wa_argv(tokens, status, fold, arity)
        if fargv in argvs:
            continue
        argvs.append(fargv)
        for a in _wa_emit(files, fargv, is_write, status):
            if a not in seen:
                seen.add(a)
                yield a


def _wa_argv(tokens, status, fold, arity=True):
    # (redirection targets, argv from the command word) of one command; `fold` matches
    # git and tee case-insensitively; `arity` False reads a launcher option's value as
    # the command when it is a target (the reading before #1272).
    files, rest = _wa_split_redirs(tokens)
    cmd_argv = _command_argv(shlex.join(rest), ('tee', 'git'), fold=fold, arity=arity) if rest else []
    # `timeout 5 tee /x` and `flock /l git -C /r ...`: the walk stops on the wrapper,
    # which is peeled here by its own arguments, not by searching for a target name
    # (that skipped the real `tee` in `timeout 5 tee /B/git`, and took `tee` for the
    # command in `timeout 5 echo tee /x`). An argument not modelled is not complete.
    for _ in range(8):
        if not cmd_argv or _wrapper_base(cmd_argv[0], fold) not in _OPERAND_WRAPPERS:
            break
        peeled = _wa_peel_operand_wrapper(cmd_argv, fold)
        if peeled is None:
            break
        cmd_argv = _command_argv(shlex.join(peeled), ('tee', 'git'), fold=fold, arity=arity)
    if cmd_argv and _wrapper_base(cmd_argv[0], fold) in _OPERAND_WRAPPERS:
        if status is not None:
            status['incomplete'] = True
        cmd_argv = []
    return files, cmd_argv


def _wa_emit(files, cmd_argv, is_write, status):
    # The anchors of one command from _wa_argv's redirection targets and argv.
    cw = cmd_argv[0] if cmd_argv else ''
    # Folded: APFS runs TEE and GIT as tee and git, which the classifier now calls writes
    # (#1247), so their destinations are anchored too.
    cwf = cw.rsplit('/', 1)[-1].casefold()
    if cwf == 'tee':
        files.extend(_wa_tee_operands(cmd_argv))
    # Only /dev/null itself is skipped, to spare the gate a walk on the commonest
    # target. Other device paths need no filter: no repository contains them, so the
    # gate drops them with every path outside a repository (a worktree under /dev/shm
    # is a repository, and is checked).
    for f in files:
        if f != '/dev/null' and _literal_abs(f):
            yield os.path.normpath(f)
        elif status is not None and _wa_unsure(f):
            status['incomplete'] = True
    if cwf == 'git':
        yield from _wa_git_anchor(cmd_argv, is_write, status)


_WA_WRAPPER_ARGS = {
    # name: (options taking a separate value, options taking none)
    'timeout': (frozenset(('-s', '--signal', '-k', '--kill-after')),
                frozenset(('-v', '--verbose', '-f', '--foreground', '-p',
                           '--preserve-status'))),
    'flock': (frozenset(('-w', '--wait', '--timeout', '-E', '--conflict-exit-code')),
              frozenset(('-s', '--shared', '-x', '-e', '--exclusive', '-u', '--unlock',
                         '-n', '--nb', '--nonblock', '-o', '--close', '-F', '--no-fork',
                         '--verbose'))),
}


def _wa_peel_operand_wrapper(argv, fold=False):
    """The argv of the command timeout(1) or flock(1) runs, after the wrapper's
    options and its one operand (a duration, a lock file). None for an argument this
    does not model -- a joined (`-k5`) or unknown option, flock's `-c` shell string --
    or for no command after the operand."""
    args = _WA_WRAPPER_ARGS.get(_wrapper_base(argv[0], fold))
    if args is None:                  # an _OPERAND_WRAPPERS member not modelled here
        return None
    vals, flags = args
    i = 1
    while i < len(argv) and argv[i].startswith('-') and argv[i] != '-':
        a = argv[i]
        if a == '--':
            i += 1
            break
        if a in vals:
            i += 2
        elif a in flags or (a.startswith('--') and a.split('=', 1)[0] in vals):
            i += 1
        else:
            return None
    if i + 1 >= len(argv) or argv[i + 1] in ('-c', '--command'):
        return None
    return argv[i + 1:]


def _wa_opens_file(op, target):
    """True when redirection `op` with word `target` opens a file to write: `>&2`
    and `>&-` duplicate or close a descriptor, `>&file` opens one."""
    if op in _WA_WRITE_OPS:
        return True
    if op != '>&':
        return False
    return not (target.isdigit() or target == '-')


def _wa_starts_cmd(word):
    """True when `word`, the first word of a command, is its command word: quoted,
    or not a reserved word."""
    return word[2] or word[1] not in _WA_RESERVED


def _wa_split_redirs(tokens):
    """(write targets, remaining words) of one _shell_commands command. A leading
    reserved word (`if tee ...`) is not the command, so it is dropped."""
    files, rest, k = [], [], 0
    while k < len(tokens):
        t = tokens[k]
        nxt = tokens[k + 1] if k + 1 < len(tokens) else None
        if t[0] != 'r':
            if rest or _wa_starts_cmd(t):
                rest.append(t[1])
        elif nxt is not None and nxt[0] == 'w':
            k += 1
            if _wa_opens_file(t[1], nxt[1]):
                files.append(nxt[1])
        k += 1
    return files, rest


def _wa_tee_operands(cmd_argv):
    """The file operands of a `tee` argv: every non-option word, and all after `--`."""
    out, opts_done = [], False
    for a in cmd_argv[1:]:
        if not opts_done and a == '--':
            opts_done = True
        elif opts_done or not a.startswith('-'):
            out.append(a)
    return out


def _wa_git_dir(cmd_argv):
    """The directory a `git` argv's -C chain lands in, '' when it has none. git
    applies each -C in turn: an absolute one replaces the directory, a relative one
    descends from it. Only the final directory is where git runs."""
    d, k = '', 1
    while k < len(cmd_argv) and cmd_argv[k].startswith('-'):
        if cmd_argv[k] not in _GIT_VALUE_OPTS or k + 1 >= len(cmd_argv):
            k += 1
            continue
        if cmd_argv[k] == '-C':
            op = cmd_argv[k + 1]
            d = op if op.startswith('/') or not d else os.path.join(d, op)
        k += 2
    return d


def _wa_git_anchor(cmd_argv, is_write, status):
    """The `git -C` anchor of a `git` argv (see _cmd_write_anchors), or
    status['incomplete'] where the directory is a shape _wa_unsure flags."""
    d = _wa_git_dir(cmd_argv)
    sure = _literal_abs(d)
    if not sure and status is None:
        return
    if not sure and not _wa_unsure(d):
        return
    # A failing classifier keeps the anchor: an extra anchor only adds a block.
    # A caller's deadline is a BaseException and passes through.
    try:
        writes = is_write is None or is_write(shlex.join(cmd_argv))
    except Exception:           # noqa: BLE001 - fail toward the stricter check
        writes = True
    if not writes:
        return
    if sure:
        yield os.path.normpath(d)
    else:
        status['incomplete'] = True


def write_anchors(cmd, is_write=None, status=None):
    """Extra paths a Bash command writes, or runs git in, by ABSOLUTE path (#1081).

    effective_cwd() names the one directory a relative write lands in. A command can
    also write somewhere else outright -- `printf x > /other/repo/f`, `| tee /other/f`,
    `git -C /other/repo ...` -- and the gate must check THAT repository's markers too.

    Contract: STRICTER-ONLY and BEST-EFFORT (ADR 0021). The gate blocks when ANY
    anchor has pending markers, so an extra anchor can only add a block, never lift
    one; a target this cannot see adds nothing, which is the pre-#1081 verdict. Only
    statically visible absolute literals are anchors (_literal_abs). ACCEPTED
    RESIDUALS, left to the payload-cwd anchor exactly as before #1081 (pinned in
    test-design-marker-cd-prearm.sh): `$VAR`/`~`/`{a,b}`/relative/`..` targets, `git
    --git-dir`/`--work-tree`, `cp`/`mv`/`sed -i` and other verb operands, and
    interpreter bodies that open a file themselves (ADR 0006 / #862), which is how
    the #1081 incident wrote.

    A generator, deduplicated, in order of appearance, uncapped: the gate keeps
    whatever it has read when its deadline fires, collapses the anchors to repository
    roots and bounds how many it checks. The top-level command is read first, then
    the substitution and `bash -c` payloads _all_chunks extracts. `status`, when a
    dict is given, gets 'incomplete' set when some text went unread: a payload past
    _all_chunks' depth bound, or text _shell_commands cannot tokenize. Not set is a
    claim about the TEXT (all of it was read), never that every destination was
    found: a target spelled in a shape this does not model (the residuals above) is
    missed either way, and a skip lease then carries the write as it did before #1081. `is_write`
    is the gate's file-mod classifier, used for `git -C` (see _cmd_write_anchors).

    ACCEPTED OVER-BLOCK: the nested payloads come from the commit detectors' shared
    extractor, which over-reads on purpose (fail-closed there), e.g. the inside of a
    `[[ ... ]]` as a possible eval payload. So `[[ $a > /other/repo/x ]]` anchors
    /other/repo even though _shell_commands reads it as a comparison. Stricter-only:
    it can block a write, only when that path's repository has a pending review."""
    # Every anchor is a literal absolute path, which needs a `/` in the command text
    # whatever quoting spells it, so a command without one has nothing to add -- bar
    # an ANSI-C quote, whose escapes can spell one (and then make the scan incomplete).
    if not cmd:
        return
    if '/' not in cmd and "$'" not in cmd:
        return
    seen = set()

    def scan(chunk):
        return _wa_unseen(_wa_chunk_anchors(chunk, is_write, status), seen)

    # The top-level command first, as written: _shell_commands reads its line
    # continuations itself, so a backslash that ends a COMMENT stays comment text and
    # the next line is read as the command bash runs (joining continuations first
    # would fold that line into the comment). Its anchors are yielded before the
    # nested extraction runs, so a caller's deadline spent on deep payloads still
    # leaves the plainly visible targets checked. _all_chunks' first chunk is this
    # same top level, normalized, so only the payloads after it are scanned again. It
    # joins continuations before extracting them, which folds the line after a
    # comment ending in a backslash into that comment: where a line may be one, a
    # nested payload may be misread or missed outright, and the scan is then not
    # complete -- when the payloads extracted with those backslashes removed reach a
    # destination the ones extracted as written did not (a literal `# ... \\` in
    # data, a heredoc body bash only reads, reaches none).
    yield from scan(_split_inert_heredocs(cmd)[0])     # quoted-delimiter bodies set aside
    nested, truncated = _wa_payloads(cmd)
    if status is not None and truncated:
        status['incomplete'] = True
    for chunk in nested:
        yield from scan(chunk)
    if _wa_comment_cont(cmd):
        yield from _wa_alt_anchors(cmd, nested, scan, status)


def _wa_chunk_anchors(chunk, is_write, status):
    """The anchors of one chunk write_anchors scans, duplicates included. Heredoc
    bodies are cut out first: a body is input, not commands (the substitutions an
    unquoted body runs are chunks of their own)."""
    import cmdword
    for text in cmdword.heredoc_frees(chunk) or [chunk]:
        yield from _wa_text_anchors(text, is_write, status)


def _wa_text_anchors(text, is_write, status):
    """The anchors of the commands of `text`, in order."""
    try:
        for tokens in _wa_commands(text):
            yield from _cmd_write_anchors(tokens, is_write, status)
    except ValueError:
        # Unreadable from here on; what was read before it has been yielded.
        if status is not None:
            status['incomplete'] = True


def _wa_unseen(anchors, seen):
    """`anchors` without those in `seen`, each added to `seen` as it is yielded."""
    for a in anchors:
        if a not in seen:
            seen.add(a)
            yield a


def _wa_payloads(text):
    """(nested payloads, truncated) of `text`: _all_chunks' chunks without the
    first when that is the top level itself (write_anchors scans it as written)."""
    chunks, truncated = chunks_and_truncation(text)
    first = _split_inert_heredocs(strip_continuations(text))[0]
    return (chunks[1:] if chunks and chunks[0] == first else chunks), truncated


def _wa_alt_anchors(cmd, nested, scan, status):
    """Anchors of the reading of `cmd` with comment-ending backslashes removed that
    the reading as written (`nested`) missed; each sets status['incomplete']."""
    alt, alt_cut = _wa_payloads(_wa_uncont_comments(cmd))
    # A cut-short alternate reading may hide one past the cut, even when what it
    # did read matches the reading above.
    if alt_cut and status is not None:
        status['incomplete'] = True
    if alt == nested:
        return
    # scan() yields only anchors not seen yet: any here is one the reading above
    # missed, and is an anchor too (an extra anchor only adds a block).
    for chunk in alt:
        for a in scan(chunk):
            if status is not None:
                status['incomplete'] = True
            yield a


if __name__ == '__main__':
    # Debug/test CLI (the gate consumers import effective_cwd directly). Reads the
    # command from stdin; prints the best-effort resolved cwd (never fails — the
    # second tuple element is always True). exit 0 always, 2 = bad usage.
    import sys as _sys
    if _sys.argv[1:2] == ['effective-cwd']:
        _sys.stdout.write(effective_cwd(_sys.stdin.read(),
                                        _sys.argv[2] if len(_sys.argv) > 2 else '')[0])
        _sys.exit(0)
    if _sys.argv[1:2] == ['write-anchors']:
        _sys.stdout.write(''.join(a + '\n' for a in write_anchors(_sys.stdin.read())))
        _sys.exit(0)
    _sys.exit(2)
