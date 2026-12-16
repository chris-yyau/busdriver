#!/usr/bin/env bash
# Test: the JS gates skip node only when the hook would provably allow (#1314, ADR 0016).
#
# Launches sanitized-node.sh from a copy of the plugin tree under `env -i`. The copy's only
# node candidate is a shim that logs each start and then runs the real node, and its home is
# a temporary directory, so "node did not start" is observed rather than inferred. Every case
# runs under each distinct bash on this host (/bin/bash and PATH's bash).
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE_BIN="$(node -p process.execPath)" && [[ -x "$NODE_BIN" ]] || { echo "node not found" >&2; exit 1; }
PATH_BASH="$(command -v bash)" || PATH_BASH=/bin/bash

python3 - "$REPO_ROOT" "$NODE_BIN" "$PATH_BASH" <<'PY'
import fcntl, json, os, shlex, shutil, subprocess, sys, tempfile

REPO, NODE, PATH_BASH = sys.argv[1:4]
TMP = os.path.realpath(tempfile.mkdtemp())
NV = ('pre:bash:block-no-verify', 'scripts/hooks/block-no-verify.js', 'standard,strict')
DEV = ('pre:bash:dev-server-block', 'scripts/hooks/pre-bash-dev-server-block.js', 'standard,strict')
CFG = ('pre:config-protection', 'scripts/hooks/config-protection.js', 'standard,strict')
MCP = ('pre:mcp-health-check', 'scripts/hooks/mcp-health-check.js', 'standard,strict')
CFG_WORDS = ('eslint', 'prettier', 'biome.json', 'ruff.toml', '.shellcheckrc', '.stylelintrc', '.markdownlint')
PROTECTED = json.loads(subprocess.run([NODE, '-p', 'JSON.stringify([...require(process.argv[1]).PROTECTED_FILES])',
                                       REPO + '/scripts/hooks/config-protection.js'], capture_output=True, check=True).stdout)
GG = ('--fail-open', 'pre:bash:gateguard-fact-force', 'scripts/hooks/gateguard-fact-force.js', 'minimal,standard,strict')
LOG, SEEN = os.path.join(TMP, 'starts'), os.path.join(TMP, 'stdin-seen')
CAP = 16384
NV_CMD = 'git commit --no' + '-verify -m x'
count = [0, 0]


def ok(cond, msg):
    count[0 if cond else 1] += 1
    print(('  ok   ' if cond else '  FAIL ') + msg)


def executable(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        f.write(text)
    os.chmod(path, 0o755)


# The shim records its arguments and the bytes the runner receives, then runs the real node.
executable(TMP + '/shim/node', f'''#!/bin/bash
printf '%s\\n' "$1" >> {shlex.quote(LOG)}
if [[ "$1" == --check ]]; then exec {shlex.quote(NODE)} "$@"; fi
/usr/bin/tee {shlex.quote(SEEN)} | {shlex.quote(NODE)} "$@"
exit "${{PIPESTATUS[1]}}"
''')
executable(TMP + '/greedy/node', '#!/bin/bash\n/bin/cat >/dev/null\nexit 1\n')
os.makedirs(TMP + '/dirnode/node')
os.makedirs(TMP + '/nonode')
HOME0 = TMP + '/home0'
os.mkdir(HOME0)

ROOT = TMP + '/root'
os.makedirs(ROOT + '/hooks/gate-scripts/lib')
shutil.copytree(REPO + '/scripts', ROOT + '/scripts', ignore=shutil.ignore_patterns('__pycache__'))
SRC = open(REPO + '/hooks/gate-scripts/lib/sanitized-node.sh').read()


def variant(name, home=HOME0, cands=('shim',), edits=()):
    """A wrapper copy with its home, its node candidates and optional one-off edits replaced."""
    text = SRC
    q = shlex.quote(home)
    edits = [('\n    _home=~\n', f'\n    _home={q}\n'), ('|| _tilde=~\n', f'|| _tilde={q}\n'),
             ('_cands=(/opt/homebrew/bin /usr/local/bin /usr/bin /bin)',
              '_cands=(' + ' '.join(shlex.quote(TMP + '/' + c) for c in cands) + ')')] + list(edits)
    for old, new in edits:
        if text.count(old) != 1:
            sys.exit(f'variant {name}: expected exactly one {old!r}, found {text.count(old)}')
        text = text.replace(old, new)
    path = f'{ROOT}/hooks/gate-scripts/lib/{name}.sh'
    with open(path, 'w') as f:
        f.write(text)
    return path


def launch(args, wrapper, root=ROOT, env=(), **io):
    for p in (LOG, SEEN):
        if os.path.exists(p):
            os.remove(p)
    r = subprocess.run(['/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', f'CLAUDE_PLUGIN_ROOT={root}', *env,
                        BASH, wrapper, *args], capture_output=True, timeout=60, **io)
    r.starts = open(LOG).read().split('\n')[:-1] if os.path.exists(LOG) else []
    return r


def seen():
    return open(SEEN, 'rb').read() if os.path.exists(SEEN) else None


def cmd(c, **more):
    return json.dumps({'tool_name': 'Bash', 'tool_input': {'command': c}, **more}).encode()


def padded(size, tail=b''):
    body = cmd('ls -la')
    fill = size - len(body) - len(tail)
    return body[:-1] + b' ' * fill + b'}' + tail


def nonblocking(data):
    """A pipe that holds data, whose writer is still open, so the next read fails."""
    r, w = os.pipe()
    os.write(w, data)
    fcntl.fcntl(r, fcntl.F_SETFL, fcntl.fcntl(r, fcntl.F_GETFL) | os.O_NONBLOCK)
    return r, w


def suite():
    plain = variant('plain')
    skipped = lambda r: r.returncode == 0 and r.stdout == b'' and r.starts == []
    blocked = lambda r: r.returncode == 2

    print('-- required literal absent: allow without node; present: the hook decides')
    for name, hook, bad in (('block-no-verify', NV, NV_CMD), ('dev-server-block', DEV, 'npm run dev')):
        ok(skipped(launch(hook, plain, input=cmd('ls -la'))), f'{name}: harmless command allowed, node never started')
        r = launch(hook, plain, input=cmd(bad))
        direct = subprocess.run([NODE, f'{ROOT}/{hook[1]}'], input=cmd(bad), capture_output=True)
        ok(blocked(r) and r.stderr == direct.stderr != b'' and len(r.starts) == 2 and r.starts[0] == '--check',
           f'{name}: {bad!r} blocked with the hook\'s own message, one check and one run')
        lit = 'git' if hook is NV else 'dev'
        esc = cmd(bad).replace(lit.encode(), ('\\u%04x' % ord(lit[0]) + lit[1:]).encode())
        ok(lit.encode() not in esc and blocked(launch(hook, plain, input=esc)), f'{name}: an escaped letter still blocks')
        ok(launch(hook, plain, input=cmd(lit.upper() + ' x')).starts != [], f'{name}: an upper-case literal goes to the hook')
    # #1415: a re-cased git word runs git on a case-insensitive file system, and the hook blocks it.
    recased = NV_CMD.replace('git', 'GIT')
    for label, data in (('JSON', cmd(recased)), ('plain text', recased.encode()), ('JSON, escaped letter', cmd(recased).replace(b'GIT', b'\\u0047IT'))):
        r = launch(NV, plain, input=data)
        ok(blocked(r) and len(r.starts) == 2, f'block-no-verify: re-cased word as {label}: node starts and blocks')

    print('-- size cap')
    for tail in (b'', b'\n\n\n'):
        ok(skipped(launch(NV, plain, input=padded(CAP, tail))), f'{CAP} bytes, tail {tail!r}: skipped')
        r = launch(NV, plain, input=padded(CAP + 1, tail))
        ok(r.returncode == 0 and r.starts and seen() == padded(CAP + 1, tail), f'{CAP + 1} bytes, tail {tail!r}: node runs on the same bytes')
    ok(blocked(launch(NV, plain, input=padded(1100000))), 'over 1 MiB of text: blocked by the runner')
    ok(blocked(launch(NV, plain, input=cmd('ls') + b'\n' * 1100000)), 'short JSON, over 1 MiB of newlines: blocked by the runner')

    print('-- NUL bytes: the part after one is never ignored')
    nv = NV_CMD.encode()
    for label, data in (('after a NUL in plain text', b'ls \0; ' + nv),
                        ('in a note, NUL last', b'{"tool_input":{"command":"ls"},"note":"' + nv + b' "}\0'),
                        ('first byte NUL', b'\0 ' + nv),
                        ('NUL exactly at the cap', b'x' * CAP + b'\0 ' + nv)):
        ok(blocked(launch(NV, plain, input=data)) and seen() == data, f'bypass flag {label}: blocked, bytes intact')
    ok(launch(NV, plain, input=cmd('ls') + b'\0').starts != [], 'harmless payload with a NUL: node decides')

    print('-- the runner receives the original bytes')
    for label, data in (('quotes, backslashes, percent', cmd('git log --format="%h %%" \\\\ \'a\'')),
                        ('non-ASCII and control bytes', 'git é中😀'.encode() + b'\x01\x7f\xff\xfe'),
                        ('trailing newlines', cmd('git status') + b'\n\n\n'),
                        ('NUL in the middle', b'git a\0b\0\0c\n'),
                        ('64 KB', cmd('git ' + 'x' * 65536))):
        launch(NV, plain, input=data)
        ok(seen() == data, label)

    print('-- a failed replay or an unreadable payload blocks')
    broken = variant('writer', edits=[("{ printf '%s' \"$_in\" && {", "{ printf '%s' \"${_in:0:9}\"; false && {")])
    r = launch(DEV, broken, input=cmd('echo dev'))
    ok(blocked(r) and b'replay-1' in r.stderr, 'writer dies after a prefix: blocked, although the hook allowed the prefix')
    for label, data in (('harmless', cmd('ls')), ('bypass', nv)):
        fd, w = nonblocking(data)
        r = launch(NV, plain, stdin=fd)
        os.close(fd), os.close(w)
        ok(blocked(r), f'read error after a partial {label} payload: blocked')
    ok(blocked(launch(NV, plain, stdin=subprocess.DEVNULL)), 'empty payload: blocked')
    fd = os.open(TMP, os.O_RDONLY)
    ok(blocked(launch(NV, plain, stdin=fd)), 'stdin is a directory: blocked')
    os.close(fd)
    greedy = variant('greedy', cands=('greedy', 'shim'))
    data = cmd('git status')
    ok(launch(NV, greedy, input=data).returncode == 0 and seen() == data, 'a candidate that reads stdin during --check steals nothing')
    launch(MCP, greedy, input=data)
    ok(seen() == data, '...nor from a hook without a skip row')

    print('-- a gate that cannot run still blocks every call')
    for label, cands in (('no node', ('nonode',)), ('a directory named node', ('dirnode',))):
        w = variant('nonode', cands=cands)
        ok(all(blocked(launch(h, w, input=cmd('ls'))) for h in (NV, DEV, CFG)), f'{label}: closed gates block a harmless call')
        r = launch(GG, w, input=cmd('ls'))
        ok(r.returncode == 0 and r.stdout == b'' and b'failing OPEN' in r.stderr, f'{label}: GateGuard stays fail-open and says so')
    for label, gone in (('runner', 'scripts/hooks/run-with-flags.js'), ('hook script', NV[1])):
        os.rename(f'{ROOT}/{gone}', f'{ROOT}/{gone}.gone')
        ok(blocked(launch(NV, plain, input=cmd('ls'))), f'missing {label}: harmless call blocked')
        os.rename(f'{ROOT}/{gone}.gone', f'{ROOT}/{gone}')
    # The accepted change (ADR 0016 amendment): a module that cannot load is reached only with the literal.
    split = ROOT + '/scripts/lib/shell-split.js'
    good = open(split).read()
    open(split, 'w').write('syntax error(')
    ok(skipped(launch(DEV, plain, input=cmd('ls'))) and blocked(launch(DEV, plain, input=cmd('echo dev'))),
       'broken module: a call without the literal is allowed, one with it blocks')
    open(split, 'w').write(good)

    print('-- config-protection: skipped unless a protected name can match')
    cfg = TMP + '/cfg'
    os.makedirs(cfg, exist_ok=True)
    for n in PROTECTED:
        open(f'{cfg}/{n}', 'w').close()
    ok(not any(w in cfg.lower() for w in CFG_WORDS), 'the planted directory holds no literal')

    def edit(field, path):
        return json.dumps({'tool_name': 'Edit', 'cwd': cfg, 'tool_input': {field: path, 'old_string': 'a', 'new_string': 'b'}}).encode()

    ok(skipped(launch(CFG, plain, input=edit('file_path', cfg + '/src/app.js'))), 'an ordinary file: allowed, node never started')
    esc = edit('file_path', cfg + '/.eslintrc.json').replace(b'eslintrc', b'\\u0065slintrc')
    r = launch(CFG, plain, input=esc)
    ok(b'eslint' not in esc and blocked(r) and len(r.starts) == 2, 'a protected name with an escaped letter: node starts and blocks')
    for i, n in enumerate(PROTECTED):
        field = 'file' if i % 2 else 'file_path'
        data = edit(field, f'{cfg}/{n}')
        r = launch(CFG, plain, input=data)
        ok(blocked(r) and len(r.starts) == 2 and seen() == data, f'{n} (tool_input.{field}): node starts on the same bytes and blocks')
    # #1432: on a case-insensitive file system these open the protected file. Each is planted
    # under its own spelling too, so the case holds on a case-sensitive one.
    for n in ('.ESLintrc.json', 'Prettier.config.js', 'BIOME.JSON', 'Ruff.toml', '.ShellCheckrc', '.StyleLintrc', '.MarkdownLint.json',
              f'.e{chr(0x17f)}lintrc.json', f'b{chr(0x131)}ome.json', f'ru{chr(0xfb00)}.toml', f'.shellchec{chr(0x212a)}rc',
              f'.{chr(0xfb05)}ylelintrc', f'.{chr(0xfb06)}ylelintrc'):
        open(f'{cfg}/{n}', 'w').close()
        data = json.dumps({'tool_name': 'Edit', 'cwd': cfg, 'tool_input': {'file_path': f'{cfg}/{n}'}}, ensure_ascii=False).encode()
        r = launch(CFG, plain, input=data)
        ok(blocked(r) and len(r.starts) == 2, f'{ascii(n)}: node starts and blocks')
    row = SRC[SRC.index('_need=(', SRC.index('scripts/hooks/config-protection.js)')):]
    empty_row = variant('emptyrow', edits=[(row[:row.index(')') + 1], "_need=('')")])
    r = launch(CFG, empty_row, input=edit('file_path', cfg + '/src/app.js'))
    ok(r.returncode == 0 and len(r.starts) == 2, "a row of ('') sends an ordinary file to node")
    data = edit('file_path', cfg + '/.eslintrc.json')
    r = launch(CFG, empty_row, input=data)
    ok(blocked(r) and seen() == data, "a row of ('') still replays the payload it read and blocks")

    print('-- GateGuard: node is skipped only when the host has no enrolment')
    homes = TMP + '/homes-' + str(count[0])

    def home(name, *dirs, links=()):
        h = f'{homes}/{name}'
        for d in ('', *dirs):
            os.makedirs(f'{h}/{d}', exist_ok=True)
        for link, target in links:
            os.symlink(target, f'{h}/{link}')
        return h

    def gg(h, **kw):
        return launch(GG, variant('gg', home=h), input=cmd('ls', cwd=TMP), **kw)

    bare, rooted = home('bare'), home('rooted', '.gateguard')
    ok(skipped(gg(bare)), 'no ~/.gateguard: skipped')
    ok(skipped(gg(rooted)), '~/.gateguard without enabled/: skipped')
    # Written by hand: subprocess's own input= hides a broken pipe.
    p = subprocess.Popen(['/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', f'CLAUDE_PLUGIN_ROOT={ROOT}', BASH,
                          variant('gg', home=bare), *GG], stdin=subprocess.PIPE)
    try:
        p.stdin.write(b'x' * 1000000)
        p.stdin.close()
        drained = True
    except BrokenPipeError:
        drained = False
    ok(p.wait(60) == 0 and drained, 'a skipped launch drains a large payload')
    nested = home('outer', 'elsewhere/in', '.gateguard/enabled', links=[('link', 'elsewhere/in')])
    for label, h in (('enabled/ exists', home('enrolled', '.gateguard/enabled')),
                     ('enabled is a dangling link', home('dangling', '.gateguard', links=[('.gateguard/enabled', '/nonexistent')])),
                     ('root is a link', home('rootlink', links=[('.gateguard', rooted)])),
                     ('root is a dangling link', home('rootdangling', links=[('.gateguard', '/nonexistent')])),
                     ('home has a .. segment', nested + '/link/..')):
        ok(gg(h).starts != [], f'{label}: node decides')
    ok(gg(bare, env=(f'HOME={bare}',)).starts != [], 'HOME present on entry (legacy lookup): node decides')
    if os.geteuid() == 0:
        print('  NOTE unsearchable-directory cases not run: root can search every directory')
    else:
        for label, h, locked in (('root', home('lockedroot', '.gateguard'), '/.gateguard'), ('home', home('lockedhome'), '')):
            os.chmod(h + locked, 0o600)
            ok(gg(h).starts != [], f'unsearchable {label}: node decides')
            os.chmod(h + locked, 0o700)


try:
    bashes = ['/bin/bash']
    if os.path.realpath(PATH_BASH) != os.path.realpath('/bin/bash'):
        bashes.append(PATH_BASH)
    for BASH in bashes:
        print('== ' + subprocess.run([BASH, '-c', 'echo "$BASH $BASH_VERSION"'], capture_output=True, text=True).stdout.strip())
        suite()
finally:
    shutil.rmtree(TMP, ignore_errors=True)
print(f'RESULT: {count[0]} passed, {count[1]} failed')
sys.exit(1 if count[1] or not count[0] else 0)
PY
