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
# The commit options of block-no-verify.js, which tests/test-no-verify-gate-1439.sh compares, and --trailer.
COMMIT_VALUE_OPTIONS = {
    '--message', '--file', '--reuse-message', '--reedit-message', '--author', '--date', '--template',
    '--fixup', '--squash', '--pathspec-from-file', '--trailer'}
COMMIT_SHORT_VALUE_OPTIONS = 'mFCct'
COMMIT_SHORT_INLINE_OPTIONS = 'uS'      # the rest of the cluster is their value

_QUOTED = r'''\$'(?:[^'\\]|\\.)*'|'[^']*'|"(?:[^"\\]|\\.)*"|\\.'''
_RAW_WORD = re.compile(r'''(?:%s|[^ \t\n'"\\])+''' % _QUOTED, re.S)
# The part of a word before the next unquoted redirection or parenthesis.
_HEAD = re.compile(r'''(?:%s|[^'"\\<>()])*''' % _QUOTED, re.S)
# A backtick substitution: _all_chunks reads its text on its own, so here it is one unread word.
_BACKTICKS = re.compile(r'''(%s)|`(?:[^`\\]|\\.)*`''' % _QUOTED, re.S)
_REDIRECTION = re.compile(r'<<<|<<-?|[<>][&|>]?')


def _unquoted(text):
    return (g._tokenize(text) or [''])[0]


def _skip_group(raw, at, depth):
    """(index, depth) after reading raw from `at` inside `depth` open parentheses."""
    while depth and at < len(raw):
        at = _HEAD.match(raw, at).end()
        depth += {'(': 1, ')': -1}.get(raw[at:at + 1], 0)
        at += 1
    return at, depth


def _words(raws):
    """The words the shell passes on: without redirections and their targets, and only up to a
    comment or the parenthesis that closes a group around the command. A word that holds a
    substitution keeps its opening parenthesis, so it equals no flag."""
    words, target, depth = [], False, 0
    for raw in raws:
        at, glued = 0, depth > 0        # glued: the rest of a word already counted
        if glued:
            at, depth = _skip_group(raw, 0, depth)
        elif raw[0] == '#':
            break
        while at < len(raw):
            head = _HEAD.match(raw, at)
            text, at = head.group(), head.end()
            stop = raw[at:at + 1]
            group = stop == '(' or stop in ('<', '>') and raw[at + 1:at + 2] == '('
            if stop in ('<', '>') and not group:
                if text.endswith('&'):                          # `&>file`
                    text = text[:-1]
                elif re.fullmatch(r'\d+|\{[A-Za-z_]\w*\}', text):        # `2>file`, `{fd}>file`
                    text = ''
            if (text or group) and not glued:
                if not target:
                    words.append(_unquoted(text) + ('(' if group else ''))
                target = False
            if stop == ')':
                return words
            if group:
                at, depth = _skip_group(raw, raw.index('(', at) + 1, 1)
                glued = True
            elif stop:
                at = _REDIRECTION.match(raw, at).end()
                target, glued = True, False
    return words


def _segments(chunk):
    """split_segments, with a redirection it cut at its `&` or `|` (`2>&1`, `&>f`, `>|f`) joined again."""
    out = []
    for op, seg in g.split_segments(chunk):
        before = out[-1] if out else ''
        if op in ('&', '|') and (re.search(r'(?<!\\)[<>]$', before) or op == '&' and seg[:1] == '>'):
            out[-1] = before + op + seg
        else:
            out.append(seg)
    return out


def _git_words(seg):
    """The words of each git command `seg` may run, after the git word."""
    seg = _BACKTICKS.sub(lambda m: m.group(1) or '$(_)', seg)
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


def _has_no_verify(command, words):
    words, before = iter(words), ''
    for word in words:
        # After an option of another command `--` may be its value: `git merge -m -- --no-verify`.
        if word == '--' and (command == 'commit' or before[:1] != '-'):
            return False
        if word[:6] == '--no-v' and '--no-verify'.startswith(word):      # git takes a prefix too
            return True
        before = word
        if command != 'commit':
            continue
        short = re.match(r'-([^-].*)', word, re.S)
        cluster = re.match(r'[^n%s%s]*(.?)(.*)' % (COMMIT_SHORT_VALUE_OPTIONS, COMMIT_SHORT_INLINE_OPTIONS),
                           short.group(1), re.S) if short else None
        if cluster and cluster.group(1) == 'n':
            return True
        if word[2:] and any(option.startswith(word) for option in COMMIT_VALUE_OPTIONS) or cluster and not cluster.group(2) \
                and cluster.group(1) and cluster.group(1) in COMMIT_SHORT_VALUE_OPTIONS:
            next(words, None)
    return False


@g._past_comments(lambda got, other: got or other())
def skipped_hooks(cmd):
    """Why `cmd` is refused, or None: in each text that runs, as written and as bash decodes it."""
    truncated = []
    chunks = g._all_chunks(cmd, 0, truncated)
    for reading in (chunks, *g._decoded_chunks(cmd, chunks)):
        for chunk in reading or ():
            for seg in _segments(chunk):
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
    command = tool_input.get('command') or ''
    if not isinstance(command, str):
        raise TypeError('the command is not text')
    reason = skipped_hooks(command)
    if reason:
        reason = 'BLOCKED: %s Git hooks must not be bypassed.' % reason
        print(json.dumps({'decision': 'block', 'reason': reason, 'hookSpecificOutput': {
            'hookEventName': 'PreToolUse', 'permissionDecision': 'deny', 'permissionDecisionReason': reason}}))


if __name__ == '__main__':
    main()
