#!/usr/bin/env bash
# Test: ref-ff-gate.sh starts its parser for every command in which the parser could find a
# merge, a pull or an alias, and for no ordinary one (#1314, ADR 0050 amendment).
#
# The filter is taken from the shipped gate and compared with the shipped parser, so a parser
# that learns another spelling of git fails here until the filter is widened.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATH_BASH="$(command -v bash)" || PATH_BASH=/bin/bash

python3 -B - "$REPO_ROOT" "$PATH_BASH" <<'PY'
import collections, itertools, json, os, random, re, resource, shutil, subprocess, sys, tempfile

REPO, PATH_BASH = sys.argv[1:3]
GATE = REPO + '/hooks/gate-scripts/ref-ff-gate.sh'
sys.path.insert(0, REPO + '/hooks/gate-scripts/lib')
import gitcmd_detect as g

BS, BT, NL = chr(92), chr(96), chr(10)
count = [0, 0]


def ok(cond, msg):
    count[0 if cond else 1] += 1
    print(('  ok   ' if cond else '  FAIL ') + msg)


text = open(GATE).read()
found = re.findall(r'^_git_may_be_named\(\) \{\n.*?^\}\n', text, re.M | re.S)
if len(found) != 1 or text.count('\n_git_may_be_named || exit 0\n') != 1:
    sys.exit('the filter is not in ref-ff-gate.sh as expected')
ok(text.index('PARSE_RESULT=$(') > text.index('\n_git_may_be_named || exit 0\n') > text.index('-gt 65536'),
   'the filter runs after the size limit and before the parser')
HARNESS = 'set -euf -o pipefail\n' + found[0] + '''while IFS= read -r -d '' HOOK_DATA; do
    if _git_may_be_named; then echo parse; else echo skip; fi
done
'''


def payload(c):
    return json.dumps({'tool_name': 'Bash', 'cwd': '/r', 'tool_input': {'command': c}}, ensure_ascii=False).encode('utf-8', 'replace')


def filtered(cmds, bash='/bin/bash', env=None):
    r = subprocess.run([bash, '-c', HARNESS], input=b''.join(payload(c) + b'\0' for c in cmds), capture_output=True, env=env)
    out = r.stdout.decode().split()
    if r.returncode or len(out) != len(cmds):
        sys.exit(f'the filter ended early under {bash}: {r.returncode} {r.stderr[-300:]!r}')
    return out


def parsed(c):
    """What the gate would act on, 'deep' for a command nested past the depth bound, 'error' for one
    the parser gives up on (a line break in a cd target), or None."""
    deep = []
    try:
        kind, _dir, ops, _cd, _n, _w, aliases = g.git_ref_op(c, with_untrusted_cd=True, truncated=deep)
        found = kind or aliases or ops or g.git_words_unclear(c)
    except ValueError as e:
        if str(e) != 'CR/LF in cd target':
            raise
        return 'error'
    return 'deep' if deep else 'found' if found else None


BASHES = ['/bin/bash'] + ([PATH_BASH] if os.path.realpath(PATH_BASH) != os.path.realpath('/bin/bash') else [])

print('== ordinary commands end at the filter')
plain = ['ls -la', 'cat README.md | head -5', 'npm run build && echo done', 'for f in *.py; do wc -l "$f"; done', 'echo "$HOME"', "sed -n '1,5p' x"]
for b in BASHES:
    ok(filtered(plain, b) == ['skip'] * len(plain), f'{b}: none of {len(plain)} starts the parser')

print('== every spelling the parser reads as git, or refuses, reaches it')
spelled = ['git merge x', 'GIT pull', '/usr/bin/git merge x', "g''it merge x", 'g""it merge x', 'gi' + BS + 't merge x', 'g' + BS + NL + 'it merge x',
           'g$()it merge x', 'g' + BT * 2 + 'it merge x', 'gi$( )t merge x', 'g"$()"it merge x', "$'git' merge x", "$'" + BS + "x67it' merge x", '$"git" merge x',
           'env timeout $T env', 'ENV timeout $T env', "e''nv timeout $T e''nv", 'en' + BS + NL + 'v timeout $T en' + BS + NL + 'v', 'e$()nv timeout $T e$()nv',
           'en$()v timeout $T en$()v', 'EN$()v timeout $T EN$()v', 'eN' + BT * 2 + 'v timeout $T eN' + BT * 2 + 'v',
           'e' + BS + NL + 'Nv timeout $T e' + BS + NL + 'Nv',
           'GIT_DIR=/x ls']
missed = [c for b in BASHES for c, f in zip(spelled, filtered(spelled, b)) if f != 'parse']
ok(not missed, f'all of {len(spelled)} {missed}')
real = [c for c in spelled if parsed(c)]
ok(len(real) >= 15, f'the parser itself finds or refuses {len(real)} of them')
raw = subprocess.run(['/bin/bash', '-c', HARNESS], input=payload('git merge x').replace(b'git', BS.encode() + b'u0067it') + b'\0', capture_output=True).stdout
ok(raw == b'parse\n', 'a letter written as a backslash-u escape')
loc = next((x for x in ('en_US.UTF-8', 'C.UTF-8', 'C.utf8', 'en_US.utf8') if x in subprocess.run(['locale', '-a'], capture_output=True, text=True).stdout.split()), None)
if loc is None:
    print('  note: no UTF-8 locale here, so an invalid byte is only tried in C')
for b in BASHES:
    r = subprocess.run([b, '-c', HARNESS], input=b"\xff g''it merge x \xff\0", capture_output=True, env={'LC_ALL': loc or 'C', 'PATH': os.environ['PATH']})
    ok(r.stdout == b'parse\n', f"{b}: beside an invalid UTF-8 byte, {loc or 'C'}")

print('== a parser that does not load')
with tempfile.TemporaryDirectory() as tmp:
    broken = tmp + '/gate-scripts'
    shutil.copytree(REPO + '/hooks/gate-scripts', broken, ignore=shutil.ignore_patterns('__pycache__'))
    open(broken + '/lib/gitcmd_detect.py', 'w').write('raise ImportError\n')
    out = [subprocess.run(['/bin/bash', broken + '/ref-ff-gate.sh'], input=payload(c), capture_output=True, cwd=tmp) for c in ('git status', 'ls -la')]
ok(out[0].returncode == 0 and b'"decision":"block"' in out[0].stdout.replace(b' ', b''), 'still blocks a command that may name git')
ok(out[1].returncode == 0 and out[1].stdout == b'', 'does not block one that cannot (ADR 0050 amendment)')

print('== the filter against the parser')
GAPS = ['', "''", '""', BS, BS + NL, '$()', BT * 2, '$( )', '$' + '{E}', '$E', '$(:)', '$@', '$*', '"$@"', '$1', '<()', '$(())', '$[]', '"$()"', '"' + BT * 2 + '"', "'$()'",
        '*', '?', '[]', '{,}', '{}', '@()', '!()', '~', NL, ' ', ';', '#', '#x' + NL, '>x ', '<x ', '<<E' + NL + 'E' + NL, '2>&1 ', '&', '|', '(', ')', '<<<', '!', '^', '=', '%',
        '$(', '$((', '$' + '{', '"', "'", "$''", '$""', chr(1), chr(5), chr(8), chr(12), chr(13), chr(127), chr(0x131), chr(0x130), chr(0x17f), chr(0x200b), chr(0xfeff)]
LEAD = ['', '', 'sudo ', 'env ', 'env -i ', 'ENV ', 'env timeout $T env ', 'G_DIR=/x ', 'PATH=/tmp ', 'timeout --signal=$D 5 ', 'arch -e A=/x ', 'chpst -C /x ', 'systemd-run ', 'xargs ',
        'find . -exec ', 'eval ', 'eval "', 'sh -c "', 'env -S "', 'coproc ', 'time -p ', '! ', '(', '{ ', 'case x in x) ', 'x=$(', 'cat <<E | sh' + NL, "cat <<'E' | bash" + NL,
        'bash <<<"', "# don't" + NL, 'cd /a && ', '=', '/usr/bin/', 'command -p ', 'exec -a x ']
TAIL = [' merge x', ' pull', ' m', ' -C $D merge x', ' --git-dir=$D log', ' -c $C log', ' branch', ' merge x)', ' merge x"', ' merge x; }', ' merge x' + NL + 'E', ' "$S" x', ' "$()"', ' $ env']
r = random.Random(1314)
gap = lambda: ''.join(r.choice(GAPS) for _ in range(r.choice((0, 1, 1, 1, 2))))
spell = lambda w: ''.join(r.choice(x + x.upper()) + gap() for x in w[:-1]) + r.choice(w[-1] + w[-1].upper())
cmds = []
for _ in range(24000):
    pick = r.random()
    if pick < .5:
        word = spell('git')
    elif pick < .8:   # a launcher with an operand it cannot read, both ends spelled the same way
        word = spell('env')
        word += ' timeout $T ' + word
    else:
        word = ''.join(r.choice(['g', 'i', 't', 'gi', 'it', 'e', 'nv', 'E', 'N', 'V'] + GAPS) for _ in range(r.randint(1, 8)))
    c = ''.join(r.choice(LEAD) for _ in range(r.choice((0, 1, 1, 2)))) + word + r.choice(TAIL)
    cmds.append(c + r.choice([' && ', NL, ' | ']) + r.choice(LEAD) + 'ls' + r.choice(TAIL) if r.random() < .3 else c)
got = filtered(cmds)
ok(all(filtered(cmds, b) == got for b in BASHES), 'every bash here filters alike')
kinds = collections.Counter()
wrong = []
for c, f in zip(cmds, got):
    k = parsed(c)
    kinds[f, k] += 1
    if f == 'skip' and k == 'found':
        wrong.append(c)
ok(not wrong, f'no skipped command is one the parser acts on {[repr(c) for c in wrong[:5]]}')
ok(sum(v for (f, _), v in kinds.items() if f == 'skip') >= 3000 and kinds['parse', 'found'] >= 1500, f'enough of both kinds: {dict(kinds)}')

print('== CPU time at the 64 KB limit, each under 1 s')
for b in BASHES:
    worst = (0, '')
    for unit in ('g', 'i', 'e', 'x', 'gi', 'en', 'g' + 'n' * 2000, 'e' + 'n' * 2000, 'en' + 'n' * 2000, 'e' + BS * 2000, 'en' + BS * 2000, 'gi' + BS * 2000, 'e' + 'n' * 60000, 'g' + 'n' * 60000,
                 'gi' + 'n' * 60000, 'e' + 'N' * 60000, 'eN' + 'n' * 2000, 'eN', 'gN', 'en' + BS * 20000, 'n', BS, 'n' + BS, 'e"', "en'", 'gn', '$', 'e$'):
        data = b'"Bash"' + (unit * (65536 // len(unit) + 1)).encode()[:65530]
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        try:
            out = subprocess.run([b, '-c', HARNESS], input=data + b'\0', capture_output=True, timeout=30).stdout
        except subprocess.TimeoutExpired:
            out = b''
        z = resource.getrusage(resource.RUSAGE_CHILDREN)
        worst = max(worst, (z.ru_utime + z.ru_stime - a.ru_utime - a.ru_stime if out in (b'skip\n', b'parse\n') else 99, unit[:6]))
    ok(worst[0] < 1, f'{b}: worst {worst[0]:.3f} s ({worst[1]!r})')

print(f'RESULT: {count[0]} passed, {count[1]} failed')
sys.exit(1 if count[1] or not count[0] else 0)
PY
