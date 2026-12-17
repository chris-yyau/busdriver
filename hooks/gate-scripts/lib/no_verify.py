"""Find a git command that skips its hooks, for no-verify-gate.sh (#1439, #1435).

A second check beside scripts/hooks/block-no-verify.js, which reads the raw text and loses its place
after a quoted git word. This one takes the git commands gitcmd_detect finds for the other gates, so
where a command, a substitution or a here-document ends is decided there, once for every gate. What
that reader misreads is misread here too; fix it there. It only adds blocks: the hook's verdict stands.

Accepted over-block: gitcmd_detect reads some text as commands on purpose, such as a line of an
unquoted here-document (see _past_comments and _all_chunks there). The flag as another option's value
blocks too, such as `git merge -m --no-verify topic`; only commit's options are read that closely.
Accepted miss: a flag that only an expansion or another program produces, such as `git push $flag`.
"""
import json
import os
import re
import signal
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gitcmd_detect as g  # noqa: E402

# Below the 10 s timeout of the hook: a hook killed at its timeout lets the command through.
DEADLINE_SECONDS = 8

SUBCOMMANDS = {'commit', 'push', 'merge', 'cherry-pick', 'rebase', 'am'}
# The options whose value is the next word, from `git <command> -h` (2.56).
# Those of commit include the ones of block-no-verify.js, which tests/test-no-verify-gate-1439.sh compares.
COMMIT_VALUE_OPTIONS = {
    '--message', '--file', '--reuse-message', '--reedit-message', '--author', '--date', '--template',
    '--fixup', '--squash', '--pathspec-from-file', '--trailer', '--cleanup', '--unified', '--inter-hunk-context'}
COMMIT_SHORT_VALUE_OPTIONS = 'mFCct'
COMMIT_SHORT_INLINE_OPTIONS = 'uS'      # the rest of the cluster is their value
# Those of the other commands together: here they only say that a `--` can be a value.
OTHER_VALUE_OPTIONS = {
    '--message', '--file', '--into-name', '--cleanup', '--strategy', '--strategy-option', '--mainline', '--onto',
    '--trailer', '--exec', '--whitespace', '--empty', '--repo', '--push-option', '--receive-pack', '--directory',
    '--include', '--exclude', '--patch-format', '--quoted-cr', '--resolvemsg'}
OTHER_SHORT_VALUE_OPTION = re.compile(r'-[^-]*[mFsXxoCp]')

_SINGLE = r'''\$'(?:[^'\\]|\\.)*'|'[^']*'|\\.'''
_QUOTED = _SINGLE + r'''|"(?:[^"\\]|\\.)*"'''
_RAW_WORD = re.compile(r'''(?:%s|[^ \t\n'"\\])+''' % _QUOTED, re.S)
# The part of a word before the next unquoted redirection or closing parenthesis.
_HEAD = re.compile(r'''(?:%s|[^'"\\<>)])*''' % _QUOTED, re.S)
_REDIRECTION = re.compile(r'<<<|<<-?|[<>][&|>]?')
# The `&` of `git status & >f git push`, which ends a command; that of `&>f` does not.
_BACKGROUND = re.compile(r'''(%s)|(?<![&<>])&(?=\s+>)''' % _QUOTED, re.S)
# One step of _collapsed, outside and inside double quotes, where a single quote is plain text.
_BACKTICKS = r'''`(?:[^`\\]|\\.)*`'''
_STEP = re.compile(r'''%s|%s|\$\{|[$<>]\(|[^'"\\`$<>(){}]+|.''' % (_SINGLE, _BACKTICKS), re.S)
_STEP_IN_QUOTES = re.compile(r'''\\.|%s|\$[({]|[^"\\`$}]+|.''' % _BACKTICKS, re.S)


def _collapsed(text):
    """(`text` with each substitution and `${...}` as the plain word `$_`, the text in each substitution).
    Their quotes, separators and comments are not this command's."""
    out, bodies, at, start, body = [], [], 0, 0, None
    levels = [[False, None, False, 0]]       # in double quotes, closer, in them when opened, open parentheses
    while at < len(text):
        quoted, closer, opened_in, parens = levels[-1]
        step = (_STEP_IN_QUOTES if quoted else _STEP).match(text, at).group()
        if step in ('$(', '${', '<(', '>('):
            if len(levels) == 1:
                out.append(text[start:at])
                start = at
            if step != '${' and body is None:
                body = at + 2, len(levels)
            inside = quoted and step == '${'
            levels.append([inside, '}' if step == '${' else ')', inside, 0])
        elif step == '"':
            levels[-1][0] = not quoted
        elif step == closer and quoted == opened_in and not parens:
            levels.pop()
            if body and body[1] == len(levels):
                bodies.append(text[body[0]:at])
                body = None
            if len(levels) == 1:
                out.append('$_')
                start = at + 1
        elif step in ('(', ')') and closer == ')' and not quoted:
            levels[-1][3] = max(0, parens + (1 if step == '(' else -1))
        elif step[0] == '`' and len(step) > 1 and body is None:
            bodies.append(step[1:-1])
            if len(levels) == 1:
                out += text[start:at], '$_'
                start = at + len(step)
        at += len(step)
    return ''.join(out) + text[start:], bodies


def _unquoted(text):
    return (g._tokenize(text) or [''])[0]


def _words(raws):
    """The words the shell passes on: without redirections and their targets, and only up to a
    comment or the parenthesis that closes a group around the command."""
    words, target = [], False
    for raw in raws:
        if raw[0] == '#':
            break
        at = 0
        while at < len(raw):
            head = _HEAD.match(raw, at)
            text, at = head.group(), head.end()
            stop = raw[at:at + 1]
            if stop in ('<', '>'):
                if text.endswith('&'):                          # `&>file`
                    text = text[:-1]
                elif re.fullmatch(r'\d+|\{[A-Za-z_]\w*\}', text):        # `2>file`, `{fd}>file`
                    text = ''
            if text:
                if not target:
                    words.append(_unquoted(text))
                target = False
            if stop == ')':
                return words
            if stop:
                at = _REDIRECTION.match(raw, at).end()
                target = True
    return words


def _ends_in_redirection(text):
    body = text[:-1]
    return text[-1:] in ('<', '>') and (len(body) - len(body.rstrip('\\'))) % 2 == 0


def _segments(text):
    """split_segments, with a redirection it cut at its `&` or `|` (`2>&1`, `&>f`, `>|f`) joined again."""
    out = []
    for op, seg in g.split_segments(_BACKGROUND.sub(lambda m: m.group(1) or ';', text)):
        if out and (op in ('&', '|') and _ends_in_redirection(out[-1][-1]) or op == '&' and seg[:1] == '>'):
            out[-1] += op, seg
        else:
            out.append([seg])
    return map(''.join, out)


def _git_words(seg):
    """The words of each git command `seg` may run, after the git word."""
    for fold in g._case_readings(seg, 'git'):
        argv = g._command_argv(seg, 'git', wrapper_operands=True, fold=fold)
        if argv and g._is_exe(argv[0], 'git', fold):
            raws = _RAW_WORD.findall(seg)
            if len(raws) == len(g._tokenize(seg)):      # argv is the end of these words
                yield _words(raws[len(raws) - len(argv) + 1:])
            else:                                       # quotes that do not pair up: cut each word short
                yield [re.split(r'[<>()]', word)[0] for word in argv[1:]]


def _overrides_hooks_path(option, value):
    name, _, inline = option.partition('=') if option.startswith('--config-env=') else (option[:2], '', option[2:])
    setting = value if option in ('-c', '--config-env') else inline if name in ('-c', '--config-env') else ''
    return setting.lower().startswith('core.hookspath=')


def _skips_hooks(words):
    """What skips the hooks of the git command with these words, or None."""
    at, override = 0, False
    while at < len(words) and words[at].startswith('-'):
        takes_value = words[at] in g._GIT_VALUE_OPTS
        override = override or _overrides_hooks_path(words[at], ''.join(words[at + 1:at + 2]))
        at += 1 + takes_value
    command = ''.join(words[at:at + 1])
    if command not in SUBCOMMANDS:
        return None
    if override:
        return 'Overriding core.hooksPath is not allowed with git %s.' % command
    if _has_no_verify(command, words[at + 1:]):
        return '--no-verify flag is not allowed with git %s.' % command
    return None


def _takes_value(option):
    return OTHER_SHORT_VALUE_OPTION.fullmatch(option) or _names(option, OTHER_VALUE_OPTIONS)


def _names(word, options):
    """Whether `word` is one of the long `options`, or the start of one, which git takes too."""
    return bool(word[2:]) and any(option.startswith(word) for option in options)


def _has_no_verify(command, words):
    words, before = iter(words), ''
    for word in words:
        # Not the end of the options in `git merge -m -- --no-verify`.
        if word == '--' and not (command != 'commit' and _takes_value(before)):
            return False
        if word[:6] == '--no-v' and _names(word, {'--no-verify'}):
            return True
        before = word
        if command != 'commit':
            continue
        short = re.match(r'-([^-].*)', word, re.S)
        cluster = re.match(r'[^n%s%s]*(.?)(.*)' % (COMMIT_SHORT_VALUE_OPTIONS, COMMIT_SHORT_INLINE_OPTIONS),
                           short.group(1), re.S) if short else None
        if cluster and cluster.group(1) == 'n':
            return True
        if _names(word, COMMIT_VALUE_OPTIONS) or cluster and not cluster.group(2) \
                and cluster.group(1) and cluster.group(1) in COMMIT_SHORT_VALUE_OPTIONS:
            next(words, None)
    return False


@g._past_comments(lambda got, other: got or other())
def skipped_hooks(cmd):
    """Why `cmd` is refused, or None: in each text that runs, as written and as bash decodes it."""
    truncated = []
    chunks = g._all_chunks(cmd, 0, truncated)
    for reading in (chunks, *g._decoded_chunks(cmd, chunks)):
        todo = list(reading or ())
        known = set(todo)
        for chunk in todo:
            text, bodies = _collapsed(chunk)
            # _all_chunks has read these, unless it ends one elsewhere: no text goes unread.
            for body in bodies:
                if body not in known:
                    known.add(body)
                    todo += g._all_chunks(body, 0, truncated)
            for seg in _segments(text):
                for words in _git_words(seg):
                    reason = _skips_hooks(words)
                    if reason:
                        return reason
    return 'It is nested too deeply to check for skipped git hooks; simplify it.' if truncated else None


def _timed_out(*_):
    raise TimeoutError('the check passed its %d s deadline' % DEADLINE_SECONDS)


def main():
    signal.signal(signal.SIGALRM, _timed_out)
    signal.alarm(DEADLINE_SECONDS)
    payload = json.load(sys.stdin)
    if payload.get('tool_name', payload.get('toolName', 'Bash')) != 'Bash':
        return
    tool_input = payload.get('tool_input', payload.get('toolInput', {}))
    if isinstance(tool_input, str):
        tool_input = json.loads(tool_input)
    command = tool_input['command']
    if not isinstance(command, str):
        raise TypeError('the command is not text')
    reason = skipped_hooks(command)
    if reason:
        reason = 'BLOCKED: %s Git hooks must not be bypassed.' % reason
        print(json.dumps({'decision': 'block', 'reason': reason, 'hookSpecificOutput': {
            'hookEventName': 'PreToolUse', 'permissionDecision': 'deny', 'permissionDecisionReason': reason}}))


if __name__ == '__main__':
    main()
