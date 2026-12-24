#!/usr/bin/env bash
# Differential test for the text skip in sanitized-gate.sh (#1314, ADR 0016).
#
# A. Generated payloads go through the wrapper's skip condition and through the text filter
#    of each of the five gates, both cut from the shipped files. Every payload the wrapper
#    skips must be one the filter allows without parsing.
# B. A sample goes through the real registrations twice, with the shipped wrapper and with
#    one that has no skip, in a repository restored in between. Status, output and the state
#    files must be equal.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$REPO_ROOT" <<'PY'
import atexit, collections, json, os, random, re, shlex, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

REPO = sys.argv[1]
TMP = os.path.realpath(tempfile.mkdtemp())
atexit.register(shutil.rmtree, TMP, ignore_errors=True)
WRAP = 'hooks/gate-scripts/lib/sanitized-gate.sh'
WORDS = {'pre-commit-gate.sh': 'git commit', 'post-commit-consume-marker.sh': 'git commit', 'pre-pr-gate.sh': 'gh pr create new',
         'post-pr-consume-marker.sh': 'gh pr create new', 'pre-merge-gate.sh': 'gh pr merge'}
BS, NL = chr(92), chr(10)
count = [0, 0]


def ok(cond, msg):
    count[0 if cond else 1] += 1
    print(('  ok   ' if cond else '  FAIL ') + msg)


def read(path):
    with open(path) as f:
        return f.read()


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as f:
        f.write(data if isinstance(data, bytes) else data.encode())


def cut(text, start, end):
    if text.count(start) != 1 or end not in text[text.index(start):]:
        sys.exit(f'cannot cut from {start!r} to {end!r}')
    return text[text.index(start):text.index(end, text.index(start))]


def payload(c, tool='Bash', **more):
    return json.dumps({'tool_name': tool, 'tool_input': {'command': c}, 'tool_use_id': 't1', **more}, ensure_ascii=False).encode()


WRAPPER = read(f'{REPO}/{WRAP}')

# ── A ─────────────────────────────────────────────────────────────────────
rng = random.Random(1314)
PIECES = ("''", '""', BS, BS + NL, 'n', BS + 'n', "'", '"')


def token(word):
    kind = rng.random()
    if kind < .3:
        return word
    if kind < .45:
        return ''.join(rng.choice((c, c.upper())) for c in word)
    k = rng.randrange(1, len(word))
    if kind < .8:
        return word[:k] + ''.join(rng.choice(PIECES) for _ in range(rng.randint(1, 3))) + word[k:]
    return word[:k] + rng.choice(('x', ' ', '-', '/', '*', '$x')) + word[k:]


def generated():
    words = rng.choice(sorted(set(WORDS.values()))).split()
    parts = [token(w) for w in words if rng.random() < .93]
    parts += [rng.choice(('ls', 'echo hi', '-m x', '&&', ';', '|', "'q'", '"q"', BS, 'é', 'a' + BS + NL + 'b')) for _ in range(rng.randint(0, 3))]
    if rng.random() < .3:
        rng.shuffle(parts)
    if rng.random() < .06:
        parts.append(rng.choice(("$'" + BS + "x67'", '$"g"', '$' + BS + 'g')))
    data = payload(rng.choice((' ', ' ', '  ')).join(parts), rng.choice(('Bash',) * 9 + ('Write',)))
    if rng.random() < .06:
        at = rng.randrange(data.index(b'"command"') + 12, len(data) - 25)
        if 32 < data[at] < 127 and data[at] not in b'"' + BS.encode() and data[at - 1] != ord(BS):
            data = data[:at] + (BS + 'u%04x' % data[at]).encode() + data[at + 1:]
    return data


corpus = [payload('git status'), payload("g''it status")] + [generated() for _ in range(900)]
for i, data in enumerate(corpus):
    write(f'{TMP}/corpus/{i}', data)

SKIP = 'set -euo pipefail\ngate=$1\n' + cut(WRAPPER, '# BEGIN text-skip predicate', '# END text-skip predicate') + r'''
i=0
while [[ -f "$2/$i" ]]; do
    _in=""; _read_rc=0
    LC_ALL=C IFS= read -r -d '' -n 16385 _in < "$2/$i" || _read_rc=$?
    if [[ "$_read_rc" -eq 1 ]] && ! _payload_may_match; then echo skip; else echo start; fi
    i=$((i + 1))
done
'''
RUN = r'''
i=0
while [[ -f "$2/$i" ]]; do
    set +e
    _out=$(set -euo pipefail; filter < "$2/$i" 2>&1); _rc=$?
    set -e
    echo "$_rc:$_out"
    i=$((i + 1))
done
'''
OUTCOME = {'0:': 'allowed', '0:1': 'allowed by the second filter', '0:P': 'parser', '0:1P': 'parser'}


def filter_script(gate):
    region = cut(read(f'{REPO}/hooks/gate-scripts/{gate}'), 'HOOK_DATA=$(cat', '\n_GATE_LIB=')
    region, sources = re.subn(r'^source .*$', 'printf 1', region[:region.rindex('\nesac') + 5], flags=re.M)
    if sources != (gate == 'post-commit-consume-marker.sh'):
        sys.exit(f'{gate}: unexpected library load inside the filter region')
    return 'set -euo pipefail\nfilter() {\n' + region + '\nprintf P\n}' + RUN


print(f'== A. {len(corpus)} payloads: skipped by the wrapper implies allowed by the filter')
jobs = {}
for g in WORDS:
    for kind, text in (('skip', SKIP), ('filter', filter_script(g))):
        write(f'{TMP}/{kind}-{g}', text)
        jobs[g, kind] = ['/bin/bash', f'{TMP}/{kind}-{g}', g, TMP + '/corpus']
with ThreadPoolExecutor() as pool:
    done = pool.map(lambda a: subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=True, timeout=300), jobs.values())
    out = {k: r.stdout.splitlines() for k, r in zip(jobs, done)}
for g in WORDS:
    skips, outcomes = out[g, 'skip'], [OUTCOME.get(x, 'error') for x in out[g, 'filter']]
    ok(len(skips) == len(outcomes) == len(corpus) and set(skips) == {'skip', 'start'} and 'error' not in outcomes, f'{g}: every payload has an outcome')
    wrong = [corpus[i] for i, (s, o) in enumerate(zip(skips, outcomes)) if s == 'skip' and not o.startswith('allowed')]
    ok(not wrong, f'{g}: no skipped payload reaches the parser {wrong[:3]}')
    n = collections.Counter(outcomes)
    ok(skips.count('skip') >= 100 and n['parser'] >= 100, f"{g}: corpus is not empty: {skips.count('skip')} skipped, {n['parser']} parsed")
    if g.startswith('post-commit'):
        ok(n['allowed'] >= 100 and n['allowed by the second filter'] >= 50 and outcomes[:2] == ['allowed by the second filter'] * 2,
           f"{g}: both filters exercised: {n['allowed']}, {n['allowed by the second filter']}")

# ── B ─────────────────────────────────────────────────────────────────
print('== B. the registrations with and without the skip')
ROOT, WORK, SAVED = TMP + '/root', TMP + '/work', TMP + '/saved'
for d in ('hooks', 'scripts', 'skills'):
    shutil.copytree(f'{REPO}/{d}', f'{ROOT}/{d}', symlinks=True, ignore=shutil.ignore_patterns('__pycache__', 'node_modules'))
write(TMP + '/stub/gh', '#!/bin/bash\nexit 1\n')
os.chmod(TMP + '/stub/gh', 0o755)
loop = 'for _d in /usr/local/bin '
if WRAPPER.count(loop) != 1:
    sys.exit('PATH loop not found')
shipped = WRAPPER.replace(loop, f'for _d in {shlex.quote(TMP + "/stub")} /usr/local/bin ')
# Each run gets an empty temporary directory of its own, at the same path.
tmpdir = 'export TMPDIR="${TMPDIR:-/tmp}"'
if shipped.count(tmpdir) != 1:
    sys.exit('TMPDIR line not found')
shipped = shipped.replace(tmpdir, f'export TMPDIR={shlex.quote(TMP + "/tmp")}')
noskip = shipped[:shipped.index('# ── End here when')] + 'exec bash "$script"\n'
regs = []
for groups in json.load(open(REPO + '/hooks/hooks.json'))['hooks'].values():
    for h in (h for grp in groups for h in grp['hooks']):
        if h.get('args') and h['args'][-1] in WORDS:
            regs.append((h['args'][-1], [a.replace('${CLAUDE_PLUGIN_ROOT}', ROOT) for a in (h['command'], *h['args'])]))
if sorted(g for g, _ in regs) != sorted(WORDS):
    sys.exit(f'each of the five gates must be registered once, found {sorted(g for g, _ in regs)}')

git = lambda *a: subprocess.run(['git', '-C', WORK, '-c', 'user.email=t@t', '-c', 'user.name=t', *a], check=True, capture_output=True)
os.makedirs(WORK + '/.claude')
git('init', '-q')
write(WORK + '/a.py', 'x = 1\n')
git('add', 'a.py')
git('commit', '-qm', 'init')
write(WORK + '/a.py', 'x = 2\n')
git('add', 'a.py')
shutil.copytree(WORK, SAVED, symlinks=True)

def state():
    files = {}
    for base, _, names in os.walk(WORK + '/.claude'):
        for n in names:
            p = os.path.join(base, n)
            text = open(p, 'rb').read().decode('utf-8', 'replace')
            text = re.sub(r'("ts": *)("[^"]*"|\d+)', r'\1T', re.sub(r'claimed_at=\S+', 'claimed_at=T', text))
            files[os.path.relpath(p, WORK)] = text
    return files

def run(wrapper, data, seeds):
    """Every registration in turn, PostToolUse first, on a repository restored from the snapshot."""
    shutil.rmtree(WORK)
    shutil.copytree(SAVED, WORK, symlinks=True)
    shutil.rmtree(TMP + '/tmp', ignore_errors=True)
    os.mkdir(TMP + '/tmp')
    for name in seeds:
        write(f'{WORK}/.claude/{name}', 'PASS\n')
        os.utime(f'{WORK}/.claude/{name}', (START - 60, START - 60))
    write(f'{ROOT}/{WRAP}', wrapper)
    res = {}
    for g, argv in sorted(regs):
        r = subprocess.run(argv, input=data, capture_output=True, cwd=WORK, timeout=60)
        res[g] = (r.returncode, r.stdout, r.stderr, state())
    return res

START = int(time.time())
LITMUS, PRMARK = 'litmus-passed.local', 'pr-review-passed.local'
here = lambda c, out='', **kw: payload(c, cwd=WORK, tool_output={'output': out}, tool_response={'stdout': out}, **kw)
done, url = '[main abc1234] x', 'https://github.com/o/r/pull/7'
FIX = [('plain', here('ls'), ()), ('commit, not reviewed', here('git commit -m x'), ()), ('split commit', here("g''it commit -m x"), ()),
       ('commit with an operator skip', here('git commit -m x'), ('skip-litmus.local',)),
       ('merge', here('gh pr merge 1 --squash'), ()), ('merge with an operator skip', here('gh pr merge 1 --squash'), ('skip-pr-grind.local',)),
       ('create', here('gh pr create --fill'), ()), ('new', here('gh pr new --fill'), ()),
       ('commit landed', here('git commit -m x', done), (LITMUS,)), ('commit failed', here('git commit -m x', 'nothing to commit, working tree clean'), (LITMUS,)),
       ('commit landed, over 16 KB', here('git commit -m x', done + NL + 'y' * 20000), (LITMUS,)),
       ('pull request created', here('gh pr create --fill', url), (PRMARK,)),
       ('pull request failed', here('gh pr create --fill', 'a pull request already exists: ' + url), (PRMARK,))]
FIX += [(f'generated {i}', here(json.loads(corpus[i])['tool_input']['command']), (LITMUS, PRMARK)) for i in range(2, 14)]
base = {}
for label, data, seeds in FIX:
    a, b = run(noskip, data, seeds), run(shipped, data, seeds)
    base[label] = a
    ok(a == b, f'{label}: same status, output and state')
    if a != b:
        print('       ', a, NL, '       ', b)
out_of = lambda label, g: base[label][g][1].decode()
# What the sample must hold, or the comparison above proves little.
ok(WORK in out_of('commit, not reviewed', 'pre-commit-gate.sh') and '"block"' in out_of('commit, not reviewed', 'pre-commit-gate.sh'), 'a denial that names the repository')
ok('.claude/.merge-bypass-pending.local' in base['merge with an operator skip']['pre-merge-gate.sh'][3] and '"block"' not in out_of('merge with an operator skip', 'pre-merge-gate.sh'), 'an accepted skip claim')
for label, marker, kept in (('commit landed', LITMUS, False), ('commit landed, over 16 KB', LITMUS, False), ('commit failed', LITMUS, True),
                            ('pull request created', PRMARK, False), ('pull request failed', PRMARK, True)):
    after = base[label]['post-commit-consume-marker.sh' if marker == LITMUS else 'post-pr-consume-marker.sh'][3]
    ok((f'.claude/{marker}' in after) == kept, f'{label}: marker ' + ('kept' if kept else 'consumed'))
print(f'RESULT: {count[0]} passed, {count[1]} failed')
sys.exit(1 if count[1] or not count[0] else 0)
PY
