#!/usr/bin/env bash
# Tests for no-verify-gate.sh (#1439, #1435): a git command that skips its hooks is blocked where
# block-no-verify.js, which reads the raw text, loses it. Every command below also runs in bash with a
# stand-in git that only logs its words, so the lists say what bash does, not what the gate should do:
#   - A: commands that skip hooks are blocked, most of them missed by the hook alone;
#   - B: commands that do not skip them are allowed;
#   - C: the accepted over-blocks and misses are pinned, so a change to either shows up;
#   - D: the option lists match the hook's, and real git agrees which options skip its hooks;
#   - E: the registered gate blocks, allows, and fails closed, inside its timeout.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }

python3 -I -B - "$ROOT" "$TMP" <<'PY'
import json, os, random, re, shutil, subprocess, sys, time
ROOT, TMP = sys.argv[1:3]
sys.path.insert(0, ROOT + '/hooks/gate-scripts/lib')
import no_verify
PASS = FAIL = 0
NV = '--no' + '-verify'


def check(cond, label, why=''):
    global PASS, FAIL
    PASS, FAIL = PASS + bool(cond), FAIL + (not cond)
    if not cond:
        print('  FAIL  %s :: %s' % (label, why))


# bash's answer: does any git the command runs skip its hooks?
BIN, LOG, WORK = TMP + '/bin', TMP + '/log', TMP + '/work'
os.mkdir(BIN)
with open(BIN + '/git', 'w') as f:
    f.write('#!/bin/bash\nprintf "%%s\\0" "$@" $\'\\1\' >> "%s"\n' % LOG)      # one write: a background git logs too
os.chmod(BIN + '/git', 0o755)


def bash_skips(cmd):
    shutil.rmtree(WORK, ignore_errors=True)
    os.mkdir(WORK)
    open(WORK + '/in', 'w').close()
    open(LOG, 'w').close()
    subprocess.run(['/bin/bash', '--norc', '-c', cmd], cwd=WORK, stdin=subprocess.DEVNULL, capture_output=True,
                   env={'PATH': BIN + ':/usr/bin:/bin', 'HOME': WORK}, timeout=20)
    with open(LOG, errors='replace') as f:
        calls = f.read().split('\1\0')[:-1]
    return any(no_verify._skips_hooks(call.split('\0')[:-1]) for call in calls)


# macOS bash 3.2 cannot parse two of these inside "$( )"; newer bash runs them.
BASH_3 = subprocess.run(['/bin/bash', '-c', 'echo $BASH_VERSINFO'], capture_output=True, text=True).stdout.strip() == '3'


def verdicts(title, commands, bash, gate):
    print('-- ' + title)
    for c in commands:
        c = c.replace('NV', NV)
        if not (BASH_3 and ('"$(cat <<\'EOF\'\nit\'s' in c or '$(case x in x)' in c)):
            check(bash_skips(c) == bash, 'bash %s: %r' % ('skips hooks' if bash else 'does not skip hooks', c))
        check(bool(no_verify.skipped_hooks(c)) == gate, 'the gate %s: %r' % ('blocks' if gate else 'allows', c))


BLOCKED = [
    # After a quoted git command (#1439).
    'echo "git push" && git commit NV', "echo 'git push' ; git -c core.hooksPath=/x commit",
    'echo "git push"; echo `git -c core.hooksPath=/x commit`', 'echo "a \\" git push" && git commit NV',
    'echo "git push" | cat; echo "git merge"; git commit -m x -n', "# it's a note\necho \"git push\" && git commit NV",
    'echo "git push"; x="$(cat <<\'EOF\'\nit\'s\nEOF\n)"; git commit NV', 'echo "git push"; cat <<EOF\n$(git commit NV)\nEOF',
    'echo "git push"; bash -c \'git push && git commit NV\'', 'echo "#1439"; git commit NV',
    'echo "git push"; x="$(case x in (x) git push NV;; esac)"',
    # Next to a parenthesis, a backtick or a quote (#1435).
    'echo $(git commit NV)', '`git commit NV`', '(git push NV) && echo ok', 'echo "$(git commit NV)"', 'cat <(git commit NV)',
    'bash -c "git commit NV" && echo ok', 'git push origin $(git commit NV)', 'git commit -m "$(git push NV)"',
    # Around redirections.
    'git commit NV>/dev/null', 'git commit NV</dev/null', 'git commit</dev/null NV', 'git commit 2>&1 NV', 'git commit 2>\\\n&1 NV',
    'git commit &>/dev/null NV', 'git commit >| a NV', 'git commit 2>& 1 NV', "git commit $'NV'>/dev/null",
    'git commit -m 2&>f NV', 'git commit -m <<<- message NV>/dev/null', 'git commit -m "a > b" NV>f',
    'git commit -m $(printf msg)> -- NV', 'git commit -m $(printf "a b")>f NV', 'git commit -m a$(echo b)$(echo c)2>f NV',
    # A substitution's own quotes, separators and comments.
    'git commit -m "$(echo "a # b")" NV', 'git commit -m "$(echo "x ) y")" NV', 'git commit -m "${x:-"a # b"}" NV',
    'echo "git push"; git commit -m $(echo a; echo b) NV', 'echo "git push"; git commit -m `echo a; echo b` NV',
    'echo "git push"; A=$(echo x y) git commit NV', 'echo "git push"; git commit -m "$(echo $(echo "a # b"))" NV',
    'echo "git push"; git status & >f git commit NV', 'git status & >f git commit a >|f NV', 'echo "git push"; git commit -m x\\\\>&1 NV',
    'echo "git push"; echo $(echo "$(echo ")")"; git commit NV)', 'echo "git push"; echo ${a%%(*}; git commit NV; echo ${a%%)*}',
    'echo "git push"; echo "${x:-$(git commit NV)}"',
    'echo "git push"; echo ${x:-$(echo "$(echo ")")"; git commit NV)}', 'echo $(git commit -m "$(echo "x ) y")" NV)',
    # Options.
    'echo "git push"; git commit -am x -n', 'echo "git push"; git commit -anm x', 'echo "git push"; git --git-dir /d commit NV',
    'echo "git push"; git -ccore.hooksPath=/x push', 'echo "git push"; git --config-env=core.HooksPath=X merge a',
    'echo "git push"; env -u X git commit NV', 'echo "git push"; git commit -- a; git rebase NV',
    'echo "git push"; git merge -m -- NV topic', 'echo "git push"; git push --push-o -- NV', 'git rebase --exec -- NV main', 'git rebase --trailer -- NV main', 'git am -n patch', 'git commit --un NV -m x', 'git commit --inter NV', 'git commit -U -n',
    'echo "git push"; git commit --trailer -- NV -m x', 'echo "git push"; git commit -m x --no-veri',
    'echo "git push"; git commit --trailer -C -nq',
    'echo "git push"; git commit -m `printf -- x` NV',
]
ALLOWED = [
    'git status', 'git commit -m "fix: block NV in git commit"', 'git commit -m "git push; git commit NV is banned"',
    'echo "git push" && git commit -m "a; b" && git push', 'git push origin NV-docs', 'git commit -mn', 'git commit -m -n', 'git commit -uno',
    "git commit -m \"$(cat <<'EOF'\ngit commit NV\nEOF\n)\"", 'git commit -m "$(cat <<EOF\nit\'s git push NV\nEOF\n)"',
    'git push >NV', 'echo "git push" &>f git commit NV', 'echo "git push" && >f echo git commit NV', 'git commit >-n -m ok', 'git commit -m 2>/dev/null NV>/dev/null', 'git commit -m 2>& 1 NV>/dev/null',
    'git push # (NV)', 'git push \\\n# NV)', 'echo "git push" && echo \'git commit NV is banned\'', '(echo "git push NV")',
    '(echo $(git push) NV)', 'git push origin $(true; echo NV >/dev/null; echo main)', 'git merge -m "NV>docs" topic', "git merge -m 'NV)' topic",
    'git merge -m NV\\) topic', 'git merge -m NV`printf docs` topic', 'git merge -m NV<(printf docs) topic',
    'git commit -- NV', 'git commit -m -- -- NV', 'git commit --no-verbose', 'git push --dry-run -- origin NV', 'git push -s -- origin NV', 'git merge -m NV topic', 'git am -p 1 -- -n', 'git commit -q -- -notes.txt', 'git commit --mess NV', 'git push origin -- NV', 'git commit -m $(printf "%s" "(" -n )', 'git commit -m "$(printf "(" -n )"', 'git commit -m "$(echo "git push" "NV")"', 'git commit -m "${x:-it\'s} NV"', 'echo "${x:-example; git commit NV}"', 'git log -n 3', 'git push -n', 'git merge -n topic', 'git -c user.name=core.hooksPath= commit',
    'git -C core.hooksPath=/x commit', 'git push origin a\\>| echo NV',
]
# Text gitcmd_detect reads as a command on purpose, for every gate.
OVER_BLOCKED = ['cat <<EOF\ngit push NV\nEOF', "git commit -m \"$(cat <<$'EOF'\ngit push NV\nEOF\n)\"", "git commit $'-m' NV>/dev/null"]
# A substitution that starts a word is also read as empty, as $(true)NV would be (#1524).
OVER_BLOCKED += ['git merge $(echo a)NV topic', 'git push $(echo "a b")NV']
BLOCKED += ['echo "git push"; cat <<E\nit\'s\nE\ngit commit NV', 'echo "git push"; (cat <<E)\nit\'s\nE\ngit commit NV']
# A command it does not find: a case in a substitution (#1133).
MISSED = ['echo "git push"; x="$(case x in x) git push NV;; esac)"']

verdicts('A. blocked', BLOCKED, True, True)
check(no_verify.skipped_hooks('echo "git push"; GIT commit ' + NV), 'a re-cased git word, which macOS runs as git')
verdicts('B. allowed', ALLOWED, False, False)
verdicts('C. accepted over-blocks', OVER_BLOCKED, False, True)
verdicts('C. accepted misses', MISSED, True, False)

print('-- C. random commands: what skips hooks in bash is blocked')
PARTS = ['-m', 'msg', '-n', '-q', '--', NV, NV, NV, '"it\'s"', "$'it\\'s'", '\'a "b\'', '"a \\" b"', '\\"', '>f', '> f', '2>f', '&>f', '2>&1', '>|f',
         '</dev/null', '$(echo a)', '$(echo a; echo b)>f', '"$(echo "a # b")"', '"$(echo "x ) y")"', '"$(echo "(" -n)"', '"$(echo ")" -n)"', '"("', '`echo a; echo b`', '"`echo "a #b"`"',
         '"${x:-"a # b"}"', '${x:-a b}', '$((1+2))', '<(true)', '> $(echo f)', '$(echo a)' + NV, '#c']
SHAPES = ['%s', '%s && echo ok', '(%s\n)', 'echo "git push"; %s', 'git status & >f %s', 'A=$(echo x y) %s', "bash -c '' ; %s"]
random.seed(1439)
for _ in range(400):
    words = random.choices(PARTS, k=random.randint(1, 6))
    c = random.choice(SHAPES) % ' '.join(['git', random.choice(['commit', 'push', 'merge']), *words])
    check(no_verify.skipped_hooks(c) or not bash_skips(c), 'blocked: %r' % c)

print("-- D. the options are the hook's")
with open(ROOT + '/scripts/hooks/block-no-verify.js') as f:
    HOOK = f.read()


def js_list(name):
    return set(re.findall(r"'([^']+)'", re.search(r'const %s = (?:new Set\()?\[(.*?)\]' % name, HOOK, re.S).group(1)))


check(js_list('GIT_COMMANDS_WITH_NO_VERIFY') == set(no_verify.VALUE_OPTIONS), 'subcommands')
SHORT, _, LONG = no_verify.VALUE_OPTIONS['commit']
check({o for o in js_list('COMMIT_OPTIONS_WITH_VALUE') if o.startswith('--')} <= LONG, 'long options')
check(js_list('COMMIT_SHORT_OPTIONS_WITH_VALUE') <= set(SHORT), 'short options')

print('-- D. real git agrees which options skip its hooks')
REPO, RAN = TMP + '/repo', TMP + '/ran'
GIT_ENV = {'PATH': os.environ['PATH'], 'HOME': TMP, 'GIT_CONFIG_GLOBAL': '/dev/null', 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_EDITOR': 'true',
           **{'GIT_%s_%s' % (who, what): 't' for who in ('AUTHOR', 'COMMITTER') for what in ('NAME', 'EMAIL')}}


def git(*args, must=True):
    return subprocess.run(['git', '-C', REPO, *args], capture_output=True, text=True, stdin=subprocess.DEVNULL, env=GIT_ENV, timeout=60, check=must).stdout


os.mkdir(REPO)
git('init', '-q')
for name in (NV, '-notes.txt', 'msg'):
    with open(REPO + '/' + name, 'w') as f:
        f.write('text')
git('add', '-A')
git('commit', '-qm', 'base')
BASE = git('rev-parse', 'HEAD').strip()
git('branch', 'topic')
git('checkout', '-q', 'topic')
git('commit', '-q', '--allow-empty', '-m', 'topic')
git('checkout', '-q', '-')
for hook in ('pre-commit', 'pre-merge-commit'):
    with open(REPO + '/.git/hooks/' + hook, 'w') as f:
        f.write('#!/bin/sh\necho ran >> "%s"\n' % RAN)
    os.chmod(REPO + '/.git/hooks/' + hook, 0o755)
for line in ('-m x NV', '-m x', '-nm x', '-mn', '-m -n', '-m -- NV', '-m x -- NV', '-q -m x -- -notes.txt', '-m x --no-veri', '-m x --no-verbose',
             '--mess NV', '--mess x NV', '--trailer -- NV -m x', '--trailer -C -nq -m x', '-uno -m x', '-am x -n', '-anm x', '-F msg -n', '-C HEAD NV',
             '--fixup HEAD -n', '--author NV<a@b> -m x', 'merge --no-ff -m -- NV topic', 'merge --no-ff -m x topic', 'merge --no-ff -m NV topic', 'merge --no-ff --into-name -- NV topic', 'merge --no-ff -n topic'):
    words = line.replace('NV', NV).split()
    words = words if words[0] == 'merge' else ['commit', '--allow-empty', *words]
    git('reset', '-q', '--hard', BASE)
    open(RAN, 'w').close()
    git(*words, must=False)
    check(git('rev-parse', 'HEAD').strip() != BASE, 'git ran: %r' % line)
    check((os.path.getsize(RAN) == 0) == bool(no_verify._skips_hooks(words)), 'git agrees: %r' % line)

print('-- E. the registered gate')
with open(ROOT + '/hooks/hooks.json') as f:
    ENTRIES = [h for b in json.load(f)['hooks']['PreToolUse'] for h in b['hooks'] if 'no-verify-gate.sh' in h.get('args', [])]
check(len(ENTRIES) == 1, 'registered once', len(ENTRIES))
# Launched from a copy: the launcher's PATH can pick another python3 than the default one, whose
# cache in the checkout then fails gate-integrity --check (#1652).
PLUGIN = TMP + '/plugin'
shutil.copytree(ROOT + '/hooks', PLUGIN + '/hooks')
GATE = PLUGIN + '/hooks/gate-scripts/no-verify-gate.sh'


def payload(cmd):
    return json.dumps({'tool_name': 'Bash', 'cwd': TMP, 'tool_input': {'command': cmd}})


def launch(argv, data, **env):
    r = subprocess.run(argv, input=data, capture_output=True, text=True, timeout=60, env={'PATH': os.environ['PATH'], **env})
    try:
        out = json.loads(r.stdout)['hookSpecificOutput']['permissionDecision'] if r.stdout else 'allow'
    except (ValueError, KeyError):
        out = 'bad output: ' + r.stdout[:80]
    return out if r.returncode == 0 else 'exit %d' % r.returncode


REGISTERED = [a.replace('${CLAUDE_PLUGIN_ROOT}', PLUGIN) for a in [ENTRIES[0]['command'], *ENTRIES[0]['args']]] if ENTRIES else ['false']
check(not any(ROOT + '/hooks/' in a for a in [*REGISTERED, GATE]), 'the gate does not run from the checkout', [*REGISTERED, GATE])
check(launch(REGISTERED, payload('ls') + ' \r\n') == 'allow', 'white space after the payload')
for cmd, want in ((BLOCKED[0], 'deny'), (BLOCKED[12], 'deny'), (ALLOWED[2], 'allow'), ('ls', 'allow'), ("$'g\\x69t' commit NV", 'deny')):
    got = launch(REGISTERED, payload(cmd.replace('NV', NV)))
    check(got == want, 'as registered: %s %r' % (want, cmd), got)

BASH = ['/bin/bash', GATE]
escaped = payload(BLOCKED[0].replace('NV', NV)).replace('git', '\\' + 'u0067it')
check('git' not in escaped and launch(BASH, escaped) == 'deny', 'an escaped letter still blocks')
for data in (payload(BLOCKED[0].replace('NV', NV)).replace('"Bash"', '"Write"'), '{"tool_name": "Write", "tool_input": {"content": "git"}}',
             '{"tool_name": "Write", "tool_input": {"content": "x"}}', '{}'):
    check(launch(BASH, data) == 'allow', 'nothing to check: ' + data)
for label, data in (('empty payload', ''), ('broken JSON', '{"git}'), ('a payload cut short', '{"tool_name":"Bash",'), ('a payload without its start', '"tool_name":"Bash"}'), ('a command that is not text', payload(['git'])),
                    ('an empty list', payload([]).replace('"cwd": "', '"cwd": "/git'))):
    check(launch(BASH, data) == 'deny', label + ' blocks')
os.mkdir(TMP + '/tools')
for tool in ('cat', 'dirname'):
    os.symlink(shutil.which(tool), TMP + '/tools/' + tool)
check(launch(BASH, payload('git status'), PATH=TMP + '/tools') == 'deny', 'no python3 blocks')

# The deadline is shorter than the hook's timeout, and passing it blocks.
check(no_verify.DEADLINE_SECONDS < (ENTRIES[0]['timeout'] if ENTRIES else 0), "the deadline is below the hook's timeout")
COPY = TMP + '/gates'
shutil.copytree(ROOT + '/hooks/gate-scripts', COPY, ignore=shutil.ignore_patterns('__pycache__'))
with open(COPY + '/lib/no_verify.py') as f:
    SLOW = f.read().replace('DEADLINE_SECONDS = 8', 'DEADLINE_SECONDS = 1').replace('    truncated = []\n', '    while True: pass\n')
with open(COPY + '/lib/no_verify.py', 'w') as f:
    f.write(SLOW)
start = time.time()
check(launch(['/bin/bash', COPY + '/no-verify-gate.sh'], payload('git status')) == 'deny' and 0.9 < time.time() - start < 8, 'past the deadline blocks')

# 60 KB, near the most ref-ff-gate.sh lets through, stays well inside it.
for unit in ('echo "git push" ; ', 'git status commit ', 'echo "$(', 'cat <<$(', "git commit -m 'a' ; ", 'git x>a ', '# it\'s git\n', 'git commit "a b" <(', 'git commit 2>&1 ', '&>git ', '"git $(', '${git ', 'git a\\ '):
    start = time.time()
    got = launch(BASH, payload(unit * (60000 // len(unit))))
    check(got in ('allow', 'deny') and time.time() - start < no_verify.DEADLINE_SECONDS / 2, '60 KB of %r' % unit, '%s in %.1f s' % (got, time.time() - start))

print('RESULT: %d passed, %d failed' % (PASS, FAIL))
sys.exit(1 if FAIL or not PASS else 0)
PY
