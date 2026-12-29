#!/usr/bin/env bash
# Test: a commit that git merge, pull, cherry-pick or revert makes on its own is logged and
# told to Claude (#622, ADR 0070), and nothing else is.
#
# Every case runs the real git command in a scratch repo, then sends the PostToolUse payload
# through the post-commit-consume-marker.sh registration in hooks.json.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$REPO_ROOT" <<'PY'
import hashlib, json, os, shutil, subprocess, sys, tempfile, time

ROOT = sys.argv[1]
TMP = os.path.realpath(tempfile.mkdtemp())
OLD = '2020-01-01T00:00:00Z'
ENV = dict(os.environ, GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@example.com', GIT_COMMITTER_NAME='t',
           GIT_COMMITTER_EMAIL='t@example.com', GIT_EDITOR='true')
count = [0, 0]
# The hook runs from a copy: the launcher's PATH can pick another python3 than the default one,
# whose cache in the checkout then fails gate-integrity --check (#1652).
PLUGIN = TMP + '/plugin'
shutil.copytree(ROOT + '/hooks', PLUGIN + '/hooks')
HOOK = next(h for g in json.load(open(ROOT + '/hooks/hooks.json'))['hooks']['PostToolUse'] for h in g['hooks']
            if (h.get('args') or [''])[-1] == 'post-commit-consume-marker.sh')


def ok(cond, msg):
    count[0 if cond else 1] += 1
    print(('  ok   ' if cond else '  FAIL ') + msg)


def sh(repo, command, old=False):
    env = dict(ENV, GIT_COMMITTER_DATE=OLD, GIT_AUTHOR_DATE=OLD) if old else ENV
    return subprocess.run(['/bin/bash', '-c', command], cwd=repo, env=env, capture_output=True, text=True)


def repo(name):
    """main and topic have each moved on from a shared base; clash conflicts with main. All old."""
    r = f'{TMP}/{name}'
    os.makedirs(r)
    sh(r, 'git init -q -b main && echo base > f && git add f && git commit -qm base'
          ' && git checkout -qb topic && echo t > t && git add t && git commit -qm topic'
          ' && git checkout -qb clash main && echo clash > f && git commit -qam clash'
          ' && git checkout -q main && echo main > f && git commit -qam main', old=True)
    return r


def head(r):
    return sh(r, 'git rev-parse HEAD').stdout.strip()


def hook(r, command, cwd=None, home=None, **more):
    payload = {'tool_name': 'Bash', 'tool_use_id': 'toolu_1', 'cwd': cwd or r, 'tool_input': {'command': command},
               'tool_response': {'stdout': '', 'stderr': ''}, 'duration_ms': 500, **more}
    payload = {k: v for k, v in payload.items() if v is not None}
    argv = [a.replace('${CLAUDE_PLUGIN_ROOT}', PLUGIN) for a in (HOOK['command'], *HOOK['args'])]
    env = None
    if home:  # the registration takes HOME from the password database, so run the script itself
        argv, env = ['/bin/bash', PLUGIN + '/hooks/gate-scripts/post-commit-consume-marker.sh'], dict(ENV, HOME=home)
    if any(ROOT + '/hooks/' in a for a in argv):
        ok(False, f'the hook runs from the checkout: {argv}')
    return subprocess.run(argv, input=json.dumps(payload), capture_output=True, text=True, timeout=60, cwd=TMP, env=env)


def marker(r):
    os.makedirs(r + '/.claude')
    open(r + '/.claude/litmus-passed.local', 'w').write('0' * 64)


def claim(r, base):
    """What pre-commit-gate.sh leaves for a reviewed commit: its call, parent and tree."""
    tree = sh(r, 'git rev-parse HEAD^{tree}').stdout.strip()
    key = hashlib.sha256(f'toolu_1\n{base}\n{tree}'.encode()).hexdigest()
    open(f'{r}/.claude/commit-base-claim-{key}.local', 'w').close()


def log(r):
    p = r + '/.claude/bypass-log.jsonl'
    return [json.loads(x) for x in open(p)] if os.path.exists(p) else []


def fires(label, r, command, by, **kw):
    before = head(r)
    sh(r, command)
    h = hook(r, command, **kw)
    out = json.loads(h.stdout)['hookSpecificOutput'] if h.stdout else {}
    rec = log(r)
    ok(head(r) != before and h.returncode == 0 and out.get('hookEventName') == 'PostToolUse'
       and head(r)[:7] in out.get('additionalContext', ''), f'{label}: Claude is told which commit')
    ok([(x['event'], x['sha'], x['by']) for x in rec] == [('unreviewed-commit', head(r), by)], f'{label}: logged once, by {by}')


def silent(label, r, command, moved, run=True, old=False, **kw):
    before, had = head(r), log(r)
    if run:
        sh(r, command, old)
    h = hook(r, command, **kw)
    ok((head(r) != before) == moved and h.returncode == 0 and h.stdout == '' and log(r) == had, f'{label}: silent')


try:
    print('== a commit the gate never saw')
    r = repo('merge')
    open(r + '/HEAD', 'w').write('a file git could confuse with the revision')
    fires('conflict-free git merge', r, 'git merge topic', 'merge')
    silent('the same call delivered again', r, 'git merge topic', False, run=False)
    fires('git merge with a redirect stuck to it', repo('redirect'), 'git merge>out topic', 'merge')
    r = repo('wrapped')
    fires('a line continuation right after merge', r, 'git merge\\\n topic', 'merge')
    r = repo('nested')
    sh(r, 'git config branch.main.remote . && git config branch.main.merge refs/heads/topic')
    fires("git merge inside bash -c '…'", r, "bash -c 'git merge'", 'merge')
    fires('merge -s ours', repo('ours'), 'git merge -s ours clash', 'merge')
    fires('cherry-pick', repo('pick'), 'git cherry-pick topic', 'cherry-pick')
    fires('revert', repo('revert'), 'git revert --no-edit HEAD', 'revert')
    r = repo('continue')
    silent('a merge stopped by a conflict', r, 'git merge clash', False)
    sh(r, 'echo both > f && git add f')
    fires('merge --continue', r, 'git merge --continue', 'commit')
    r = repo('two-step')
    fires('merge --no-commit && merge --continue', r, 'git merge --no-commit --no-ff topic && git merge --continue', 'commit')
    r = repo('dir')
    fires('git -C from another directory', r, f'git -C {r} merge topic', 'merge', cwd=TMP)
    r = repo('cd')
    fires('cd && git merge && another command', r, f'cd {r} && git merge topic && git status', 'merge', cwd=TMP)
    r = repo('prose')
    fires('a merge after text that says merge twenty times', r, 'echo "' + 'merge ' * 20 + '" && git merge topic', 'merge')
    r, up = repo('pull'), repo('upstream')
    sh(up, 'git checkout -q topic')
    fires('git pull that merges', r, f'git pull --no-rebase --no-edit {up} topic', 'pull')
    r = repo('slow')
    old = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - 300))
    fires('merge early in a five-minute call', r, f'GIT_COMMITTER_DATE={old} git merge topic && sleep 0', 'merge', duration_ms=310000)

    fires('the same with no duration in the payload', repo('no-duration'), f'GIT_COMMITTER_DATE={old} git merge topic', 'merge', duration_ms=None)
    fires('git merge in ~/.claude', repo('home/.claude'), 'git merge topic', 'merge', home=TMP + '/home')
    r = repo('skip')
    os.makedirs(r + '/.claude')
    now = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
    open(r + '/.claude/bypass-log.jsonl', 'w').write(json.dumps({'ts': now, 'event': 'skip-review-consumed', 'skip': 'litmus'}) + '\n')
    had = log(r)
    hook(r, 'git commit -qm x', tool_use_id=None)
    ok(log(r) == had, 'no tool_use_id, a litmus skip just used: its git commit is not logged')
    sh(r, 'git merge topic')
    ok(head(r)[:7] in hook(r, 'git merge topic', tool_use_id=None).stdout, '... but a merge after it is told')

    print('== nothing to report')
    r = repo('ff')
    sh(r, 'git checkout -qb behind main~1')
    silent('fast-forward to an old commit', r, 'git merge topic~1 && git merge main', True)
    r = repo('ff-new')
    sh(r, 'git checkout -qb ahead && git commit -q --allow-empty -m new && git checkout -q main')
    silent('fast-forward to a commit made just now', r, 'git merge ahead', True)
    r = repo('checkout')
    sh(r, 'git checkout -qb ahead && git commit -q --allow-empty -m new && git checkout -q main && git checkout -q ahead')
    silent('nothing to merge, on a branch just checked out with a new commit', r, 'git merge main', False)
    r = repo('own-commit')
    sh(r, 'git commit -q --allow-empty -m new')
    silent('nothing to merge, right after a git commit made elsewhere', r, 'git merge HEAD', False)
    silent('... with --continue only in the message', r, 'git merge -m "explain git merge --continue" HEAD', False)
    r = repo('pick-ff')
    sh(r, 'git checkout -qb ahead && git commit -q --allow-empty -m new && git checkout -q main')
    silent('cherry-pick --ff to a commit made just now', r, 'git cherry-pick --ff ahead', True)
    r = repo('ff-message')
    sh(r, 'git checkout -qb ahead && git commit -q --allow-empty -m new && git checkout -q main')
    silent('fast-forward that ignores -m', r, 'git merge -m "not used" ahead', True)
    r, up = repo('pull-rebase'), repo('upstream2')
    sh(up, 'git checkout -q topic')
    silent('git pull --rebase (#783)', r, f'git pull --rebase {up} topic', True)
    r = repo('my commit repo')
    sh(r, 'git merge topic')
    silent('the path of another repository is not mistaken for this one', r, 'git -C "my merge repo" merge topic', False, run=False, cwd=TMP)
    silent('... nor when its quotes are joined', r, 'git -C "my merge"" repo" merge topic', False, run=False, cwd=TMP)
    r = repo('future')
    silent('a reflog entry dated tomorrow', r, f'GIT_COMMITTER_DATE="{int(time.time()) + 86400} +0000" git merge topic', True)
    r = repo('uptodate')
    silent('already up to date', r, 'git merge main~1', False)
    silent('--squash', r, 'git merge --squash topic', False)
    for name, quiet in (('reviewed', False), ('reviewed-quiet', True)):
        r = repo(name)
        sh(r, 'git merge --no-commit --no-ff topic')
        marker(r)
        base = head(r)
        sh(r, 'git commit -qm merged')
        if quiet:
            claim(r, base)
        hook(r, 'git commit -m merged', tool_response={'stdout': '' if quiet else f'[main {head(r)[:7]}] merged', 'stderr': ''})
        ok(not os.path.exists(r + '/.claude/litmus-passed.local') and log(r) == [], f'a merge reviewed with --no-commit, {name}: its git commit is not logged')
        silent('... and the next merge call does not blame it', r, 'git merge topic', False)
    r = repo('link')
    os.makedirs(r + '/.claude')
    open(r + '/kept', 'w').write('kept')
    os.symlink(r + '/kept', r + '/.claude/commit-calls.local')
    hook(r, 'git commit -qm x')
    ok(open(r + '/kept').read() == 'kept', 'a link at commit-calls.local is not written through')
    os.remove(r + '/.claude/commit-calls.local')
    os.mkfifo(r + '/.claude/commit-calls.local')
    ok(hook(r, 'git commit -qm x').returncode == 0, 'a pipe at commit-calls.local does not hold up the hook')
    r = repo('overtaken')
    sh(r, 'git commit -q --allow-empty -m mine')
    mine = head(r)
    sh(r, 'git merge topic')
    hook(r, 'git commit --allow-empty -m mine', tool_response={'stdout': f'[main {mine[:7]}] mine', 'stderr': ''})
    ok(open(r + '/.claude/commit-calls.local').read().split() == [mine], 'a merge that overtook the hook is not taken for the commit')
    for other in ('git merge topic', 'git merge --no-commit topic; git merge --continue'):
        r = repo(f'overtaken-quiet{len(other)}')
        marker(r)
        base = head(r)
        sh(r, 'git commit -q --allow-empty -m mine')
        claim(r, base)
        sh(r, other)
        hook(r, 'git commit -q --allow-empty -m mine')
        ok(log(r) == [] and head(r)[:7] in hook(r, 'git merge topic').stdout, f'... nor when git printed nothing, overtaken by {other}')
    r = repo('overtaken-no-id')
    marker(r)
    sh(r, 'git commit -q --allow-empty -m mine && git merge --no-commit topic; git merge --continue')
    hook(r, 'git commit -q --allow-empty -m mine', tool_use_id=None)
    ok(head(r)[:7] in hook(r, 'git merge topic', tool_use_id=None).stdout, '... nor when the payload has no tool_use_id')
    r = repo('marker')
    marker(r)
    fires('git merge while a review marker waits', r, 'git merge topic', 'merge')
    ok(os.path.exists(r + '/.claude/litmus-passed.local'), '... and the marker is kept for its own commit')
    for n, c in enumerate(('git log --merges', 'git merge-base main topic', 'gh pr merge 12 # github', 'echo "git merge topic"', 'git branch -a | grep merge',
                           'gh issue comment 1 --body "run git merge"', 'git log --grep " merge"')):
        r = repo(f'words{n}')
        sh(r, 'git merge topic')  # a fresh unreviewed merge: only the command keeps these silent
        silent(c, r, c, False, run=False)
    r = repo('old')
    sh(r, 'git merge topic', old=True)
    silent('HEAD merged long before this call', r, 'git merge topic', False)
    r = repo('noreflog')
    sh(r, 'git config core.logAllRefUpdates false && rm -rf .git/logs')
    silent('no reflog to read', r, 'git merge topic', True)
finally:
    shutil.rmtree(TMP, ignore_errors=True)
print(f'RESULT: {count[0]} passed, {count[1]} failed')
sys.exit(1 if count[1] or not count[0] else 0)
PY
