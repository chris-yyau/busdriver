#!/usr/bin/env bash
# Test: careful-guard.sh ends before Python for a command that holds none of its text, and only
# then (#1314, ADR 0071).
#
# The filter is taken from the shipped guard. The spellings whose warning ADR 0071 gives up are
# pinned here as silent, so that a change to them is a decision. Everything after the filter is
# pinned by hash: a new check there never runs for a command that the filter ends.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATH_BASH="$(command -v bash)" || PATH_BASH=/bin/bash

python3 -B - "$REPO_ROOT" "$PATH_BASH" <<'PY'
import atexit, hashlib, json, os, random, re, resource, shutil, subprocess, sys, tempfile

REPO, PATH_BASH = sys.argv[1:3]
GUARD = REPO + '/hooks/gate-scripts/careful-guard.sh'
# Update this ONLY after checking that each check after the filter still has its row in it.
AFTER_FILTER = '797e8081ee70984c37b43c5ace1484b4e6399c21c4bf80b97e90bea24a37c314'

BS, BT, NL = chr(92), chr(96), chr(10)
CONT = BS + NL
count = [0, 0]


def ok(cond, msg):
    count[0 if cond else 1] += 1
    print(('  ok   ' if cond else '  FAIL ') + msg)


text = open(GUARD).read()
filt = re.findall(r'^# BEGIN text filter\n(.*?)^# END text filter\n', text, re.M | re.S)
END = '  INPUT="$INPUT$(cat)"\nfi\n'
if len(filt) != 1 or text.count(END) != 1 or text.count('&& ! _text_may_matter; then\n') != 1:
    sys.exit('the filter is not in careful-guard.sh as expected')
filt = filt[0]
BASHES = ['/bin/bash'] + ([PATH_BASH] if os.path.realpath(PATH_BASH) != os.path.realpath('/bin/bash') else [])


def harness(f):
    return 'set -euf -o pipefail\n' + f + '''while IFS= read -r -d '' INPUT; do
    if _text_may_matter; then echo scan; else echo skip; fi
done
'''


def payload(c, nested=False, **extra):
    inp = {'command': c}
    return json.dumps({'tool_name': 'Bash', 'cwd': '/r', **extra, 'tool_input': json.dumps(inp, ensure_ascii=False) if nested else inp},
                      ensure_ascii=False).encode('utf-8', 'replace')


def filtered(raw, bash='/bin/bash', f=filt, env=None):
    r = subprocess.run([bash, '-c', harness(f)], input=b''.join(p + b'\0' for p in raw), capture_output=True, env=env)
    out = r.stdout.decode().split()
    if r.returncode or len(out) != len(raw):
        sys.exit(f'the filter ended early under {bash}: {r.returncode} {r.stderr[-300:]!r}')
    return out


tmp = tempfile.mkdtemp()
atexit.register(shutil.rmtree, tmp, ignore_errors=True)
STARTS = tmp + '/starts'
for d in ('count', 'broken', 'none'):
    os.mkdir(f'{tmp}/{d}')
REAL = subprocess.run(['python3', '-I', '-c', 'import sys; print(sys.executable)'], capture_output=True, text=True).stdout.strip()
open(tmp + '/count/python3', 'w').write(f'#!/bin/sh\necho x >> "{STARTS}"\nexec "{REAL}" "$@"\n')
open(tmp + '/broken/python3', 'w').write(f'#!/bin/sh\necho x >> "{STARTS}"\nexit 1\n')
for d in ('count', 'broken'):
    os.chmod(f'{tmp}/{d}/python3', 0o755)
for t in ('cat', 'dirname', 'grep', 'head', 'sed', 'tr'):
    os.symlink(shutil.which(t), f'{tmp}/none/{t}')


def guard(raw, bash='/bin/bash', path=None):
    """(answer, python starts). Only exit 0 with exactly {} is an allow."""
    open(STARTS, 'w').close()
    r = subprocess.run([bash, GUARD], input=raw, capture_output=True, cwd=tmp,
                       env={**os.environ, 'PYTHONDONTWRITEBYTECODE': '1', 'PATH': path or f"{tmp}/count:{os.environ['PATH']}"})
    a = 'ask' if b'"permissionDecision":"ask"' in r.stdout else 'allow' if r.stdout == b'{}\n' else f'ERROR {r.stdout!r}'
    return (a if r.returncode == 0 else f'ERROR rc={r.returncode}'), open(STARTS).read().count('x')


print('== ordinary commands end at the filter')
plain = ['ls -la', 'cat README.md | head -5', 'npm run build && echo done', 'for f in *.py; do wc -l "$f"; done', 'echo "$HOME"',
         "sed -n '1,5p' x", 'git status', 'git commit -m x', 'format -rf x', 'rmdir x', 'farm r m', 'echo {a,b}', 'drop x', 'grep -rn "[a-z]*" src']
for b in BASHES:
    for nested in (False, True):
        got = filtered([payload(c, nested) for c in plain], b)
        ok(got == ['skip'] * len(plain), f'{b}: none of {len(plain)} starts Python {[c for c, g in zip(plain, got) if g != "skip"]}')
    ok(guard(payload('ls -la'), b) == ('allow', 0), f'{b}: the guard prints {{}} and starts nothing')

print('== every row starts Python')
rows = ['truncate -s 0 f', 'TRUNCATE x', 'x-truncate-y', 'rm -rf /etc', 'RM -rf x', "r''m -rf x", 'r""m -rf x', 'r' + BS + 'm -rf x', 'r' + CONT + 'm -rf x',
        'R' + CONT + 'M -rf x', 'tru' + CONT + 'ncate -s 0 f', 'trun' + CONT + 'cate -s 0 f', 'TRU' + CONT + 'NCATE x', 'TRUN' + CONT + 'CATE x',
        'tRu' + CONT + 'Ncate x', "t''r" + BS + 'u""n' + CONT + "c'a'te x", '*' + CONT + 'ncate -s 0 f', '*' + CONT + 'NCATE -s 0 f',
        'ls' + NL + 'rm -rf x', 'ls\t' + 'rm -rf x', '$1rm -rf x', 'env -Srm' + BS + ' -rf' + BS + ' x', 'env -vSrm' + BS + ' -rf' + BS + ' x',
        "env -S 'A=1" + BS + "_rm -rf x'", "env -S 'A=1" + BS + "_r? -rf x'", "env -S 'A=1" + BS + "_tr* -s 0 f'",
        'rm\t-rf x', 'rm>o -rf x', 'rm"" -rf x', '(rm)', '/bin/rm -rf x', 'x=1;rm -rf x',
        'r? -rf x', 'r* -rf x', 'r[m] -rf x', 'r{m,x} -rf x', 'r$@m -rf x', 'r$(x)m -rf x', 'r' + BT + 'x' + BT + 'm -rf x', 'r@(m) -rf x', 'r+(m) -rf x', 'r!(x) -rf x',
        'r' + BT + 'echo m' + BT + ' -rf x',
        "r''? -rf x", '"r"$@m -rf x', 't* -s 0 f', 'tr*cate -s 0 f', 'tru${E}ncate x', 'trunc[a]te x', 'trunca? x', 'truncat[[:alpha:]] x', "t''ru* -s 0 f",
        '?m -rf x', '[r]m -rf x', '{x,r}m -rf x', '$(x)m -rf x', BT + 'x' + BT + 'm -rf x', "?''m -rf x", '*cate -s 0 f', '*""cate x', '[t]runcate x', '?e x',
        '$"r"$"m" -rf x', 'echo $"hi"', "echo $'hi'", "$'" + BS + "x72m' -rf x", 'psql -c "drop table x"', 'psql -c "DROP  DATABASE x"',
        'git push -f', 'git  push origin --force', 'git reset --hard', 'git checkout .', 'git restore .', 'git clean -fd']
for b in BASHES:
    for nested in (False, True):
        got = filtered([payload(c, nested) for c in rows], b)
        ok(got == ['scan'] * len(rows), f'{b}: all of {len(rows)} {[c for c, g in zip(rows, got) if g != "scan"]}')
ok(filtered([payload('rm -rf x').replace(b'rm', BS.encode() + b'u0072m')]) == ['scan'], 'a letter written as a backslash-u escape')
ok(filtered([payload('docs/* x', cwd='/work/truncate')]) == ['scan'], 'the rows read the whole payload, the working directory too')
loc = next((x for x in ('en_US.UTF-8', 'C.UTF-8', 'C.utf8', 'en_US.utf8') if x in subprocess.run(['locale', '-a'], capture_output=True, text=True).stdout.split()), None)
if loc is None:
    print('  note: no UTF-8 locale here, so an invalid byte is only tried in C')
for b in BASHES:
    got = filtered([b"\xff " + c + b" \xff" for c in (b"r''m -rf x", b'psql drop table x', b'git push -f', b"tr''uncate")], b, env={'LC_ALL': loc or 'C', 'PATH': os.environ['PATH']})
    ok(got == ['scan'] * 4, f"{b}: beside an invalid UTF-8 byte, {loc or 'C'}")
    bad = filt.replace('  [[ "$INPUT" =~ $_re ]]', "  _re='['\n" + '  [[ "$INPUT" =~ $_re ]]')
    ok(bad != filt and filtered([payload('ls')], b, bad) == ['scan'], f'{b}: a pattern that bash rejects starts Python')

print('== a name split at any place, in any case')
r = random.Random(1314)
CUTS = ["''", '""', CONT, BS, 'quote', '$""', "$''", '']
PRE = ['', 'ls; ', 'ls' + NL, 'sudo ', '(', 'env -S', 'x=1 ', '$1', 'ls |\t', '/bin/', 'find . -exec ', "env -S 'FOO=1" + BS + '_']
mixed = lambda w: ''.join(r.choice((c, c.upper())) for c in w)


def split(w):
    out = ''
    for i, c in enumerate(mixed(w)):
        cut = r.choice(CUTS) if i and r.random() < .5 else ''
        out += '"' + c + '"' if cut == 'quote' else cut + c
    return out


MAKE = [lambda: r.choice(PRE) + split('rm') + r.choice([' -rf /etc', '\t-rf x', '>o -r x', "'' -rf x", CONT + ' -rf x']),
        lambda: r.choice(PRE) + split('truncate') + ' -s 0 f',
        lambda: 'psql -c "' + split('truncate') + ' users"',
        lambda: 'psql -c "' + mixed('drop') + r.choice([' ', NL, '\t', '  ']) + mixed(r.choice(['table', 'database'])) + ' x"',
        lambda: 'git' + r.choice([' ', '\t', '  ']) + r.choice(['push -f', 'push origin --force', 'reset --hard', 'checkout .', 'restore .', 'clean -fd'])]
cmds = [r.choice(MAKE)() for _ in range(24000)]
for b in BASHES:
    got = filtered([payload(c, i % 5 == 0) for i, c in enumerate(cmds)], b)
    lost = [c for c, g in zip(cmds, got) if g != 'scan']
    ok(not lost, f'{b}: none of {len(cmds)} is skipped {[repr(c) for c in lost[:5]]}')
asks = sum(guard(payload(c, permission_mode='bypassPermissions'))[0] == 'ask' for c in cmds[:60])
ok(asks >= 40, f'the guard itself asks for {asks} of the first 60, so these are real spellings')

print('== the warnings ADR 0071 gives up: silent, and no Python start')
def deep(n):
    return 'echo $(' * n + 'echo hi' + ')' * n


given_up = {
    'no letters at all': ['/bin/* -rf /etc', 'echo hi | docs/*', 'case "$f" in' + NL + '  docs/*|*.md|LICENSE) ;;' + NL + 'esac'],
    'letters only inside brackets': ['/usr/bin/[t][r][u][n][c][a][t][e] -s 0 f'],
    'a construct at both ends': ['/usr/bin/?runcat? -s 0 f', 'psql -c "?RUNCAT? users"'],
    'both halves inside constructs': ['{r,x}{m,y} -rf /etc', '[r]$@m -rf /etc'],
    'find supplies the program': [c + ' -exec {} -s 0 f ' + BS + ';' for c in (
        'find /usr/bin -type f', 'env find /usr/bin -type f', 'find /usr/bin -exec echo -name ' + BS + ';',
        'find /usr/bin -name "*.log" -o -regex ".*/x"', 'find /usr/bin -name "*.log" , -type f',
        'find /usr/bin -name echo -${EMPTY}o -type f')],
    'nested more than six deep': [deep(7), deep(12)],
    'an extended glob with no letter beside it': ['!(foo) -rf /etc'],
    'a word joined to a substitution': ['log-$(basename x)'],
    'a launcher under another name': ['hash -p /usr/bin/env e; e echo hi', 'eval "sudo ls"'],
}
unfiltered = tmp + '/unfiltered'
shutil.copytree(REPO + '/hooks/gate-scripts', unfiltered, ignore=shutil.ignore_patterns('__pycache__'))
open(unfiltered + '/careful-guard.sh', 'w').write(text.replace('&& ! _text_may_matter; then\n', '&& false; then\n'))
for why, examples in given_up.items():
    for c in examples:
        p = payload(c, permission_mode='bypassPermissions')
        was = subprocess.run(['/bin/bash', unfiltered + '/careful-guard.sh'], input=p, capture_output=True, cwd=tmp).stdout
        got = [guard(p, b) for b in BASHES]
        ok(b'"ask"' in was and all(g == ('allow', 0) for g in got), f'{why}: {c[:60]!r} {got if b"ask" in was else "no longer warns without the filter"}')

print('== what the filter must not end')
size = lambda n, c: payload(c + ' ' + 'x' * (n - len(payload(c + ' '))))
nopy = tmp + '/none'
for b in BASHES:
    ok(guard(size(16384, 'ls'), b) == ('allow', 0), f'{b}: 16,384 bytes without the words end at the filter')
    ok(guard(size(16384, 'rm -rf /etc'), b) == ('ask', 1), f'{b}: 16,384 bytes with them do not')
    ok(guard(size(16385, 'ls'), b) == ('allow', 1), f'{b}: 16,385 bytes go on unfiltered')
    ok(guard(size(40000, 'rm -rf /etc'), b) == ('ask', 1), f'{b}: 40,000 bytes are read whole')
    ok(guard(payload('ls; rm -rf /etc').replace(b'ls;', b'ls\0;'), b)[0] == 'ask', f'{b}: a raw NUL before the words')
    ok(guard(b'', b) == ('allow', 1), f'{b}: empty input goes on unfiltered and is allowed')
    ok(guard(payload('confirm -rf x'), b, nopy) == ('ask', 0), f'{b}: with no python3 the grep fallback still sees every command')
    ok(guard(payload('rm -rf x'), b, f"{tmp}/broken:{os.environ['PATH']}")[0] == 'ask', f'{b}: a python3 that cannot start: rm still warns')
    ok(guard(payload('confirm -rf x'), b, f"{tmp}/broken:{os.environ['PATH']}") == ('allow', 0), f'{b}: a python3 that cannot start: a word that contains rm is given up')

print('== the checks after the filter are the ones it was written for')


def pin(t):
    body = t[t.index(END) + len(END):]
    return hashlib.sha256(NL.join(x for x in body.split(NL) if x.strip() and not x.lstrip().startswith('#')).encode()).hexdigest()


ok(pin(text) == AFTER_FILTER, f'unchanged. If you changed a check, see that the filter has its row, then pin {pin(text)}')
for old, new in (("'rm[^|;&]{0,20}(-[a-z]*r|--r)'", "'(rm|shred)[^|;&]{0,20}(-[a-z]*r|--r)'"), ('WARN=""\n', 'WARN=""\n[[ "$CMD" == *mkfs* ]] && WARN=x\n'),
                 ('RM_SET', 'RM_SETS')):
    ok(old in text[text.index(END):] and pin(text[:text.index(END)] + text[text.index(END):].replace(old, new, 1)) != AFTER_FILTER, f'a changed {old.strip()[:30]!r} does not pass')

print('== CPU time at the 16 KB limit, each under 1 s')
UNITS = ['r', 't', 'n', 'N', BS, '"', "'", '*', ')', '$', 'rt', 'tr', 'tru', 'trun', 'truncat', ' truncat', ' r', ' t', '*"', ")u'n", 'r"', "t'r'u'", 'r' + 'n' * 200, 'tru' + 'n' * 60,
         'tru' + 'n' * 2000, 'tru' + 'N' * 16000, 'u' + BS * 2000, '*' + 'n' * 2000, '*' + 'N' * 16000, '*' + BS * 16000, ' t' + 'n' * 16000, ' tr' + BS * 16000, ' r' + '"' * 16000,
         '*run' + 'n' * 200, 'S', 'Sr', BS + '_t', '$1t']
for b in BASHES:
    worst = (0, '')
    for unit in UNITS:
        data = (unit * (16384 // len(unit) + 1)).encode()[:16384]
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        try:
            out = subprocess.run([b, '-c', harness(filt)], input=data + b'\0', capture_output=True, timeout=30).stdout
        except subprocess.TimeoutExpired:
            out = b''
        z = resource.getrusage(resource.RUSAGE_CHILDREN)
        worst = max(worst, (z.ru_utime + z.ru_stime - a.ru_utime - a.ru_stime if out in (b'skip\n', b'scan\n') else 99, unit[:8]))
    ok(worst[0] < 1, f'{b}: worst {worst[0]:.3f} s ({worst[1]!r})')

print(f'RESULT: {count[0]} passed, {count[1]} failed')
sys.exit(1 if count[1] or not count[0] else 0)
PY
