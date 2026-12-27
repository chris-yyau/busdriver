#!/usr/bin/env bash
# Test: sanitized-gate.sh ends before five shell gates only when the gate would provably
# allow (#1314, ADR 0016, docs/specs/2026-12-25-shell-gate-text-skip-design.md).
#
# Launches the real hooks.json registrations against a copy of the plugin tree whose gate
# scripts are shims that record their start and their stdin, so "the gate did not start" is
# observed. Through the launcher the wrapper runs under /bin/bash; the word, size and byte
# cases run again with the wrapper started directly by PATH's bash when that is another one.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATH_BASH="$(command -v bash)" || PATH_BASH=/bin/bash

python3 - "$REPO_ROOT" "$PATH_BASH" <<'PY'
import fcntl, glob, hashlib, itertools, json, os, re, resource, shlex, shutil, subprocess, sys, tempfile, time

REPO, PATH_BASH = sys.argv[1:3]
TMP = os.path.realpath(tempfile.mkdtemp())
LIB = 'hooks/gate-scripts/lib/'
WORDS = {'pre-commit-gate.sh': ('git', 'commit'), 'post-commit-consume-marker.sh': ('git', 'commit'),
         'pre-pr-gate.sh': ('gh', 'pr', 'create'), 'post-pr-consume-marker.sh': ('gh', 'pr', 'create'),
         'pre-merge-gate.sh': ('gh', 'pr', 'merge')}
REVIEW = ('pre-commit-gate.sh', 'pre-pr-gate.sh', 'pre-merge-gate.sh')
CAP = 16384
BS = chr(92)
SPLITS = {"two single quotes": "''", 'two double quotes': '""', 'a backslash': BS, 'a backslash-newline': BS + chr(10)}
count = [0, 0]


def ok(cond, msg):
    count[0 if cond else 1] += 1
    print(('  ok   ' if cond else '  FAIL ') + msg)


def read(path):
    with open(path) as f:
        return f.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        f.write(text)


def one(text, old, new):
    if text.count(old) != 1:
        sys.exit(f'expected exactly one {old!r}, found {text.count(old)}')
    return text.replace(old, new)


# ── The two trees: SHIM (every gate a recorder) and REAL (the shipped gates) ──
LOG, SEEN, STATUS = TMP + '/starts', TMP + '/stdin-seen', TMP + '/status'
SHIM, REAL = TMP + '/shim', TMP + '/real'
for root in (SHIM, REAL):
    shutil.copytree(REPO + '/hooks', root + '/hooks', ignore=shutil.ignore_patterns('__pycache__'))
GATES = sorted(os.path.basename(p) for p in glob.glob(SHIM + '/hooks/gate-scripts/*.sh'))
for g in GATES:
    write(f'{SHIM}/hooks/gate-scripts/{g}', f'''printf '%s %s\n' {g} "$SECONDS" >> {shlex.quote(LOG)}
/bin/cat > {shlex.quote(SEEN)}
exit "$(/bin/cat {shlex.quote(STATUS)})"
'''.replace("%s" + chr(10), "%s" + BS + "n"))
WRAPPER = read(f'{REPO}/{LIB}sanitized-gate.sh')
PATH_LOOP = 'for _d in /usr/local/bin /opt/homebrew/bin /opt/homebrew/sbin /usr/bin /bin /usr/sbin /sbin; do'

REGS = {}
for event, groups in json.load(open(REPO + '/hooks/hooks.json'))['hooks'].items():
    for hook in (h for grp in groups for h in grp['hooks']):
        args = hook.get('args') or []
        if len(args) > 1 and args[-2].endswith('/sanitized-gate.sh'):
            REGS.setdefault(args[-1], []).append((event, hook))


def launch(gate, root=SHIM, bash=None, env=(), status=0, **io):
    """The registration of gate, or the wrapper started by bash when one is given."""
    for p in (LOG, SEEN):
        if os.path.exists(p):
            os.remove(p)
    write(STATUS, str(status))
    if bash:
        argv = ['/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', f'CLAUDE_PLUGIN_ROOT={root}', *env, bash, f'{root}/{LIB}sanitized-gate.sh', gate]
    else:
        hook = REGS[gate][0][1]
        argv = [a.replace('${CLAUDE_PLUGIN_ROOT}', root) for a in (hook['command'], *hook['args'])]
    r = subprocess.run(argv, capture_output=True, timeout=60, cwd=TMP, **io)
    r.starts = read(LOG).splitlines() if os.path.exists(LOG) else []
    return r


def seen():
    with open(SEEN, 'rb') as f:
        return f.read()


def cmd(c, **more):
    return json.dumps({'tool_name': 'Bash', 'tool_input': {'command': c}, **more}).encode()


def padded(size, tail=b''):
    body = cmd('ls -la')
    return body[:-1] + b' ' * (size - len(body) - len(tail)) + b'}' + tail


skipped = lambda r: r.returncode == 0 and r.stdout == r.stderr == b'' and r.starts == []
started = lambda r: r.returncode == 0 and len(r.starts) == 1


def nonblocking(data):
    """A pipe that holds data, whose writer is still open, so the next read fails."""
    r, w = os.pipe()
    os.write(w, data)
    fcntl.fcntl(r, fcntl.F_SETFL, fcntl.fcntl(r, fcntl.F_GETFL) | os.O_NONBLOCK)
    return r, w


def matching(bash):
    """Cases 2 to 6: which payloads start the gate, and with which bytes."""
    run = lambda g, data, **kw: launch(g, bash=bash, input=data, **kw)
    for g, words in WORDS.items():
        print(f'-- {g}')
        rows = [words] + ([(*words[:2], 'new')] if 'create' in words else [])
        for row in rows:
            ok(all(started(run(g, cmd(' '.join(o)))) for o in (row, row[::-1])), f'{" ".join(row)}: one start in either order')
        for i, w in enumerate(words):
            rest = ' '.join(words[:i] + words[i + 1:])
            ok(skipped(run(g, cmd(rest + ' x'))), f'without {w}: skipped')
        if 'create' in words:
            ok(started(run(g, cmd('gh pr create new'))), 'create and new together: one start')
        for row in rows:
            for i, w in enumerate(row):
                bad = [f'{w[:k]}|{w[k:]} by {name}' for name, s in SPLITS.items() for k in range(1, len(w))
                       if not started(run(g, cmd(' '.join((*row[:i], w[:k] + s + w[k:], *row[i + 1:])))))]
                ok(not bad, f'{w} split at every position still starts the gate {bad}')
        if g.startswith('post-commit'):
            for w in ('merge', 'pull', 'cherry-pick', 'revert'):
                ok(started(run(g, cmd('git ' + w))) and skipped(run(g, cmd(w))), f'git {w}: one start, {w} without git: skipped')
        for w in ('GIT', 'Git', 'gIt') if 'git' in words else ('GH', 'Gh', 'gH'):
            ok(started(run(g, cmd(' '.join((w, *words[1:]))))), f'{w}: one start')
        esc = [cmd('x ' + ' '.join(words)).replace(b'x ' + words[0].encode(), b'x ' + (BS + 'u%04x' % ord(words[0][0]) + words[0][1:]).encode())]
        esc += [cmd("$'" + BS + "x67x' y"), cmd('$"g" y')]
        ok(words[0].encode() not in esc[0] and all(started(run(g, e)) for e in esc),
           "a letter as a backslash-u escape, a $'…' word, a $\"…\" word: one start each")
        ok(skipped(run(g, padded(CAP))) and started(run(g, padded(CAP + 1))) and seen() == padded(CAP + 1), f'{CAP} bytes skip, {CAP + 1} start')
        ok(started(run(g, cmd('ls') + b'\0')) and started(run(g, b'\0' + cmd('ls'))), 'a NUL starts the gate')
        ok(skipped(run(g, json.dumps(json.loads(cmd('ls')), indent=2).encode() + b'\n\n')), 'a pretty-printed payload with trailing newlines skips')
        full = ' '.join(words)
        for label, data in (('quotes, backslashes, percent', cmd(full + ' "%h %%" ' + BS * 2 + " 'a'")),
                            ('non-ASCII and control bytes', cmd(full) + 'é中'.encode() + b'\x01\x7f\xff\xfe'),
                            ('trailing newlines', cmd(full) + b'\n\n\n'),
                            ('NUL in the middle', full.encode() + b' a\0b\0\0c\n'),
                            ('NUL exactly at the cap', b'x' * CAP + b'\0 ' + full.encode()),
                            ('64 KB', cmd(full + ' ' + 'x' * 65536))):
            ok(started(run(g, data)) and seen() == data, f'{label}: the gate reads the same bytes')


try:
    print('== the skip, through every contained registration')
    ok(set(WORDS) <= set(REGS), 'all five gates are registered')
    for g in sorted(REGS):
        r = launch(g, input=cmd('ls'))
        ok(skipped(r) if g in WORDS else started(r), f'{g}: ls ' + ('allowed, gate never started' if g in WORDS else 'starts the gate'))
    ok({g for g in GATES if launch(g, bash='/bin/bash', input=cmd('ls')).starts == []} == set(WORDS), 'the wrapper skips exactly these five gate scripts')
    for g in WORDS:
        ev, hook = REGS[g][0]
        ok(len(REGS[g]) == 1 and hook['args'][0] == 'closed' and (ev == 'PreToolUse') == (g in REVIEW)
           and (hook.get('onFailure') == 'block') == (g in REVIEW), f'{g}: registered once, closed, onFailure block iff PreToolUse')

    print('== words, sizes and bytes, through the launcher')
    matching(None)
    direct = ['/bin/bash']
    if os.path.realpath(PATH_BASH) != os.path.realpath('/bin/bash'):
        direct.append(PATH_BASH)
        print('== the same, wrapper started by PATH bash')
        matching(PATH_BASH)
    for b in direct:
        print('== ' + subprocess.run([b, '-c', 'echo "$BASH $BASH_VERSION"'], capture_output=True, text=True).stdout.strip())
        # In a UTF-8 locale one invalid byte ends a regular expression match with "absent".
        locales = subprocess.run(['locale', '-a'], capture_output=True, text=True).stdout.split()
        utf8 = next((x for x in ('en_US.UTF-8', 'C.UTF-8', 'C.utf8', 'en_US.utf8') if x in locales), None)
        ok(utf8 is not None, 'a UTF-8 locale is installed')
        for g, words in WORDS.items():
            data = b'\xff ' + cmd("''".join((words[0][0], words[0][1:])) + ' ' + ' '.join(words[1:])) + b'\xff'
            ok(started(launch(g, bash=b, env=(f'LANG={utf8}', f'LC_ALL={utf8}'), input=data)), f'{g}: invalid UTF-8 beside a split word, {utf8}: one start')

    print('== status, failed replay, unreadable payload')
    for g, words in WORDS.items():
        full = cmd(' '.join(words))
        ok([launch(g, status=s, input=full).returncode for s in (0, 1, 2)] == [0, 2, 2], f'{g}: gate status 0, 1, 2 becomes 0, 2, 2')
        r = launch(g, stdin=subprocess.DEVNULL)
        ok(r.returncode == 2 and b'empty or unreadable' in r.stderr and r.starts == [], f'{g}: empty stdin: blocked with a reason')
        fd, w = nonblocking(cmd('ls'))
        r = launch(g, stdin=fd)
        os.close(fd), os.close(w)
        ok(r.returncode == 2 and b'empty or unreadable' in r.stderr, f'{g}: read error after a partial payload: blocked')
    dirfd = os.open(TMP, os.O_RDONLY)
    ok(launch('pre-commit-gate.sh', stdin=dirfd).returncode == 2, 'stdin is a directory: blocked')
    os.close(dirfd)
    wrap = f'{SHIM}/{LIB}sanitized-gate.sh'
    write(wrap, one(WRAPPER, "{ printf '%s' \"$_in\" && {", "{ printf '%s' \"${_in:0:9}\"; false && {"))
    r = launch('pre-commit-gate.sh', input=cmd('git commit'))
    ok(r.returncode == 2 and len(r.starts) == 1 and b'writer status 1' in r.stderr, 'writer dies after a prefix: blocked, although the gate allowed')
    write(wrap, WRAPPER)
    p = subprocess.Popen(['/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', f'CLAUDE_PLUGIN_ROOT={SHIM}', '/bin/bash', wrap, 'pre-merge-gate.sh'], stdin=subprocess.PIPE)
    time.sleep(3.2)
    p.communicate(cmd('gh pr merge'), timeout=60)
    ok(int(read(LOG).split()[-1]) >= 2, 'the wait for a slow payload counts in the gate\'s own SECONDS')

    print('== a host or install that is broken')
    tools = TMP + '/tools'
    os.mkdir(tools)
    for t in ('bash', 'cat', 'dirname', 'sed', 'grep', 'tr', 'jq', 'git', 'date', 'stat'):
        if shutil.which(t):
            os.symlink(shutil.which(t), f'{tools}/{t}')
    for root in (SHIM, REAL):
        write(f'{root}/{LIB}sanitized-gate.sh', one(WRAPPER, PATH_LOOP, f'for _d in {shlex.quote(tools)}; do'))
    for g in WORDS:
        ok(started(launch(g, input=cmd('ls'))), f'{g}: no python3: the gate starts')
        r = launch(g, root=REAL, input=cmd('ls'))
        ok(r.returncode == 0 and (json.loads(r.stdout)['decision'] == 'block' and b'python3 not found' in r.stdout if g in REVIEW else r.stdout == b''),
           f'{g}: no python3: ' + ('blocks ls, as before' if g in REVIEW else 'no output, as before'))
    for root in (SHIM, REAL):
        write(f'{root}/{LIB}sanitized-gate.sh', WRAPPER)
    # The accepted change (ADR 0016 amendment): a broken library is reached only with the words.
    write(f'{REAL}/{LIB}resolve-repo-dir.sh', 'false\n')
    for g in REVIEW:
        r = launch(g, root=REAL, input=cmd(' '.join(WORDS[g])))
        ok(skipped(launch(g, root=REAL, input=cmd('ls'))) and b'"block"' in r.stdout, f'{g}: broken library: ls allowed, a call with the words blocks')
    for g in WORDS:
        for label, path in (('gate script', f'{SHIM}/hooks/gate-scripts/{g}'), ('wrapper', wrap)):
            os.rename(path, path + '.gone')
            ok(launch(g, input=cmd('ls')).returncode == 2, f'{g}: missing {label}: ls blocked')
            os.rename(path + '.gone', path)

    print('== CPU time on hostile payloads, each under 1 s')
    def cpu(g, data, bash):
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        r = launch(g, bash=bash, input=data)
        b = resource.getrusage(resource.RUSAGE_CHILDREN)
        # A call that ended in an error measured nothing.
        return b.ru_utime + b.ru_stime - a.ru_utime - a.ru_stime if r.returncode == 0 else 99
    for b in direct:
        for g, words in WORDS.items():
            worst = (0, '')
            for i, w in enumerate(words + (('new',) if 'create' in words else ())):
                other = ' '.join(x for x in words if x != w and (w, x) != ('new', 'create')).encode() + b' '
                for k, tail in itertools.product(range(1, len(w)), ('', 'n', BS, 'n' + BS)):
                    for unit in ({w[:k]} if not tail else {w[:k] + tail, w[:k] + tail * 2000}):
                        data = other + (unit * (CAP // len(unit) + 1)).encode()[:CAP - len(other)]
                        worst = max(worst, (cpu(g, data, b), unit[:12]))
            worst = max(worst, (cpu(g, b'x' * 1000000, b), '1 MB'))
            ok(worst[0] < 1, f'{g} under {b}: worst {worst[0]:.3f} s ({worst[1]!r})')

    print('== the filters this design was proved against')
    # A changed digest means: check that the row in sanitized-gate.sh is still wider than the
    # new filter and that nothing new must run on every call, then replace the digest.
    PIN = {
        'pre-commit-gate.sh': ('153d5e37da1923bc', '2e4e386d6b29b583'),
        'post-commit-consume-marker.sh': ('416d5e8485862e6c', '26f5a7f0890bd60e'),
        'pre-pr-gate.sh': ('f2e7bce4eb8a6894', '6268d6b579f04730'),
        'post-pr-consume-marker.sh': ('416d5e8485862e6c', '9e380358442554ea'),
        'pre-merge-gate.sh': ('8cf3d7e1234fc10b', '8bd06f0222c07aae'),
    }
    for g in WORDS:
        code = [x for x in read(f'{REPO}/hooks/gate-scripts/{g}').splitlines() if x.strip() and not x.lstrip().startswith('#')]
        at = next(i for i, x in enumerate(code) if x.startswith('HOOK_DATA=$('))
        end = next(i for i, x in enumerate(code) if x.startswith('_GATE_LIB='))
        head, inside = [], False
        for x in code[:at]:
            if re.match(r'\w+\(\) *\{', x) and not x.rstrip().endswith('}'):
                inside = True
            if not inside:
                head.append(x)
            if x == '}':
                inside = False
        blocks = sum(x.startswith('case "$HOOK_DATA" in') for x in code[at:end])
        ok(blocks == (2 if g.startswith('post-commit') else 1), f'{g}: {blocks} filter block(s)')
        for part, lines, pin in zip(('statements above the stdin read', 'filter'), (head, code[at:end]), PIN[g]):
            got = hashlib.sha256('\n'.join(lines).encode()).hexdigest()[:16]
            ok(got == pin, f'{g}: {part} unchanged ({got})')

    print('== read and replay are the same code as in sanitized-node.sh')
    node = read(f'{REPO}/{LIB}sanitized-node.sh')
    strip = lambda t: '\n'.join(x.strip() for x in t.splitlines())
    for label, rx in (('cap', r'^_READ_CAP=.*$'), ('initial values', r'^_in="".*$'), ('read', r'^\s*LC_ALL=C IFS= read .*$'),
                      ('unreadable test', r'^\s*if \[\[ "\$_read_rc" -gt 1 .*$'), ('NUL replay', r'^_replay_nul\(\) \{\n(?:.*\n)*?\}$'),
                      ('writer', r"^\s*\{ printf '%s' \"\$_in\" .*$")):
        a, b = (re.findall(rx, t, re.M) for t in (WRAPPER, node))
        ok(len(a) == len(b) == 1 and strip(a[0]) == strip(b[0]), label)
finally:
    shutil.rmtree(TMP, ignore_errors=True)
print(f'RESULT: {count[0]} passed, {count[1]} failed')
sys.exit(1 if count[1] or not count[0] else 0)
PY
