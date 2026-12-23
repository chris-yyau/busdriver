"""Find a git command that skips its hooks, for no-verify-gate.sh (#1439, #1435).

A second check beside scripts/hooks/block-no-verify.js, which reads the raw text and loses its place
after a quoted git word. This one takes the git commands gitcmd_detect finds for the other gates, so
where a command, a substitution or a here-document ends is decided there, once for every gate. What
that reader misreads is misread here too; fix it there. It only adds blocks: the hook's verdict stands.

Accepted over-block: gitcmd_detect reads some text as commands on purpose, such as a line of an
unquoted here-document (see _past_comments and _all_chunks there).
Accepted miss: a flag that only an expansion or another program produces, such as `git push $flag`.
"""
import itertools
import json
import os
import re
import signal
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gitcmd_detect as g  # noqa: E402

# Below the 10 s timeout of the hook: a hook killed at its timeout lets the command through.
DEADLINE_SECONDS = 8

# The options whose value is the next word and free text: short ones, short ones whose value is the rest of
# the word, and long ones. A number or a mode is never the flag, and which options take one differs between
# versions of git: `--un` is --unified or --untracked-files. Those of commit include the ones of
# block-no-verify.js, which tests/test-no-verify-gate-1439.sh compares.
VALUE_OPTIONS = {
    'commit': ('mFCct', 'uS', {
        '--message', '--file', '--reuse-message', '--reedit-message', '--author', '--date', '--template',
        '--fixup', '--squash', '--pathspec-from-file', '--trailer'}),
    'push': ('o', '', {'--repo', '--receive-pack', '--exec', '--push-option'}),
    'merge': ('mFsX', 'S', {'--message', '--file', '--into-name', '--strategy', '--strategy-option'}),
    'cherry-pick': ('X', 'S', {'--strategy', '--strategy-option'}),
    'rebase': ('xsX', 'Sr', {'--onto', '--trailer', '--exec', '--strategy', '--strategy-option'}),
    'am': ('', 'S', {'--directory', '--exclude', '--include', '--resolvemsg'}),
}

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


_CLOSERS = {'$(': ')', '<(': ')', '>(': ')', '${': '}', '(': ')'}


def _opens(step, closer, quoted):
    """Whether `step` starts one. A parenthesis is plain text in quotes and in `${...}`."""
    return step in _CLOSERS and not (step == '(' and (quoted or closer == '}'))


def _spans(text):
    """(start, end) of each substitution, `${...}` and group that is closed, an inner one before the outer."""
    spans, at = [], 0
    levels = [[0, None, False, False]]       # start, closer, in double quotes: when opened, now
    while at < len(text):
        start, closer, opened_in, quoted = levels[-1]
        step = (_STEP_IN_QUOTES if quoted else _STEP).match(text, at).group()
        if _opens(step, closer, quoted):
            inside = quoted and step == '${'
            levels.append([at, _CLOSERS[step], inside, inside])
        elif step == '"':
            levels[-1][3] = not quoted
        elif (step, quoted) == (closer, opened_in):
            levels.pop()
            spans.append((start, at + 1))
        elif re.match('`.', step, re.S):
            spans.append((at, at + len(step)))
        at += len(step)
    return spans


def _outermost(spans):
    out = []
    for begin, end in reversed(spans):
        if not out or end <= out[-1][0]:
            out.append((begin, end))
    return out[::-1]


def _collapsed(text):
    """(`text` with each substitution and `${...}` as the plain word `$_`, the text in each substitution).
    Their quotes, separators and comments are not this command's."""
    spans = [span for span in _spans(text) if text[span[0]] != '(']
    out, start = [], 0
    for begin, end in _outermost(spans):
        out += text[start:begin], '$_'
        start = end
    commands = _outermost([span for span in spans if not text.startswith('${', span[0])])
    bodies = [text[begin + (1 if text[begin] == '`' else 2):end - 1] for begin, end in commands]
    return ''.join(out) + text[start:], bodies


def _unquoted(text):
    return (g._tokenize(text) or [''])[0]


def _pieces(raw):
    """(text, the redirection or closing parenthesis after it) for each piece of a raw word. The text is
    without the `2`, `{fd}` or `&` of the redirection."""
    at = 0
    while at < len(raw):
        head = _HEAD.match(raw, at)
        text, at = head.group(), head.end()
        redirection = _REDIRECTION.match(raw, at)
        operator = redirection.group() if redirection else raw[at:at + 1]
        yield re.sub(r'^(?:\d+|\{[A-Za-z_]\w*\})\Z|&\Z', '', text) if redirection else text, operator
        at += len(operator)


def _words(raws):
    """The words the shell passes on: without redirections and their targets, and only up to a
    comment or the parenthesis that closes a group around the command."""
    words, target = [], False
    raws = itertools.takewhile(lambda raw: raw[0] != '#', raws)
    for text, operator in itertools.chain.from_iterable(map(_pieces, raws)):
        if text and not target:
            words.append(_unquoted(text))
        if operator == ')':
            break
        target = bool(operator) or target and not text
    return words


def _ends_in_redirection(text):
    body = text[:-1]
    return text[-1:] in ('<', '>') and (len(body) - len(body.rstrip('\\'))) % 2 == 0


def _cut_in_redirection(before, op, seg):
    """Whether split_segments cut a redirection at its `&` or `|`: `2>&1`, `>|f`, `&>f`."""
    return op in ('&', '|') and _ends_in_redirection(before) or op == '&' and seg[:1] == '>'


def _segments(text):
    """split_segments, with each redirection it cut joined again."""
    out = []
    for op, seg in g.split_segments(_BACKGROUND.sub(lambda m: m.group(1) or ';', text)):
        if out and _cut_in_redirection(out[-1][-1], op, seg):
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
    if command not in VALUE_OPTIONS:
        return None
    if override:
        return 'Overriding core.hooksPath is not allowed with git %s.' % command
    if _has_no_verify(command, words[at + 1:]):
        return '--no-verify flag is not allowed with git %s.' % command
    return None


def _names(word, options):
    """Whether `word` is one of the long `options`, or the start of one, which git takes too."""
    return bool(word[2:]) and any(option.startswith(word) for option in options)


def _letters(word, with_value):
    """The options in a cluster such as `-am`, up to the one that takes the rest or the next word."""
    if not re.match('-[^-]', word):
        return ''
    return re.match('[^%s]*.?' % with_value, word[1:], re.S).group()


def _is_no_verify(command, word, letters):
    short_flag = command in ('commit', 'am') and 'n' in letters
    return short_flag or word[:6] == '--no-v' and _names(word, {'--no-verify'})


def _has_no_verify(command, words):
    short, inline, long = VALUE_OPTIONS[command]
    words = iter(words)
    for word in itertools.takewhile(lambda word: word != '--', words):
        letters = _letters(word, short + inline)
        if _is_no_verify(command, word, letters):
            return True
        if _names(word, long) or letters == word[1:] and letters[-1:] in tuple(short):
            next(words, None)
    return False


def _texts(reading, truncated):
    """Each text of a reading, collapsed. _all_chunks has read every substitution, unless it ends one
    elsewhere: that one is read here, so no text goes unread."""
    todo = list(reading or ())
    known = set(todo)
    for chunk in todo:
        text, bodies = _collapsed(chunk)
        for body in set(bodies) - known:
            known.add(body)
            todo += g._all_chunks(body, 0, truncated)
        yield text


@g._past_comments(lambda got, other: got or other())
def skipped_hooks(cmd):
    """Why `cmd` is refused, or None: in each text that runs, as written and as bash decodes it."""
    truncated = []
    chunks = g._all_chunks(cmd, 0, truncated)
    found = (_skips_hooks(words)
             for reading in (chunks, *g._decoded_chunks(cmd, chunks))
             for text in _texts(reading, truncated)
             for seg in _segments(text)
             for words in _git_words(seg))
    reason = next(filter(None, found), None)
    if reason is None and truncated:
        reason = 'It is nested too deeply to check for skipped git hooks; simplify it.'
    return reason


class _Deadline(BaseException):
    """Not an Exception, so a parser fallback that catches Exception cannot swallow it (#1516)."""


def _timed_out(*_):
    raise _Deadline('the check passed its %d s deadline' % DEADLINE_SECONDS)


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
