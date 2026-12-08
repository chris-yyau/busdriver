#!/usr/bin/env python3
"""Pre-merge structural check for hook-runtime perf part 1a (one-shot; not wired into CI).

  python3 -I scripts/ci/check-perf-1a.py --base 618c7a84 --cand HEAD [--repo DIR]
  python3 -I scripts/ci/check-perf-1a.py --self-test       # seeded mutations must fail

Compares two committed revisions (tracked files, modes and contents), so untracked
files, caches and a linked worktree's .git file never count.
Spec: docs/specs/2026-12-06-hook-runtime-perf-design.md, "Quality bar" items 1-2 and bookkeeping.
"""
import argparse, copy, datetime, json, os, re, shutil, subprocess, sys, tempfile

CONTAINED = "hooks/gate-scripts/lib/contained-launch.sh"
APPROVED = [  # (event, script) — one entry per registration occurrence the spec deletes
    ("PreToolUse", "scripts/hooks/auto-tmux-dev.js"),
    ("PreToolUse", "scripts/hooks/pre-bash-tmux-reminder.js"),
    ("PreToolUse", "scripts/hooks/pre-bash-git-push-reminder.js"),
    ("PreToolUse", "scripts/hooks/doc-file-warning.js"),
    ("PreToolUse", "scripts/hooks/governance-capture.js"),
    ("PostToolUse", "scripts/hooks/post-bash-build-complete.js"),
    ("PostToolUse", "scripts/hooks/quality-gate.js"),
    ("PostToolUse", "scripts/hooks/governance-capture.js"),
    ("PostToolUse", "scripts/hooks/post-edit-accumulator.js"),
    ("PostToolUse", "scripts/hooks/design-quality-check.js"),
    ("PostToolUse", "scripts/hooks/session-activity-tracker.js"),
    ("PostToolUse", "scripts/hooks/post-bash-command-log.js"),
    ("Stop", "scripts/hooks/check-console-log.js"),
    ("Stop", "scripts/hooks/stop-format-typecheck.js"),
]
DELETED = sorted({s for _, s in APPROVED})
# Exact for this PR (spec Quality bar item 1). CHANGELOG.md is written by the release job
# after merge, not by this PR, so it is not listed.
ALLOWED = {"hooks/hooks.json", "hooks/README.md", "skills/orchestrator/references/hooks-reference.md",
           ".upstream-sources.json", ".gate-integrity.lock",
           "scripts/bench-hooks.py", "scripts/ci/check-perf-1a.py",
           "tests/test-bench-hooks.sh", "tests/test-check-perf-1a.sh"}
ALLOWED_PREFIXES = ("docs/",)
GIT_ENV = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
           "GIT_AUTHOR_NAME": "check", "GIT_AUTHOR_EMAIL": "check@invalid",
           "GIT_COMMITTER_NAME": "check", "GIT_COMMITTER_EMAIL": "check@invalid"}


def git(repo, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}   # no inherited GIT_DIR/INDEX
    env.update(GIT_ENV)
    return subprocess.run(["git", "-c", "core.hooksPath=" + os.devnull, "-c", "commit.gpgsign=false",
                           "-c", "core.excludesFile=" + os.devnull, "-C", repo] + list(args),
                          env=env, check=True, capture_output=True).stdout


def tree(repo, rev):
    """{path: (mode, blob)} for every tracked file at rev."""
    out = {}
    for rec in git(repo, "ls-tree", "-r", "-z", "--full-tree", rev).split(b"\0"):
        if rec:
            meta, path = rec.split(b"\t", 1)
            mode, _, blob = meta.split()
            out[path.decode("utf-8", "surrogateescape")] = (mode.decode(), blob.decode())
    return out


def load(repo, rev, rel):
    def reject(token):                            # NaN/Infinity are not JSON
        raise ValueError("non-JSON constant %s in %s:%s" % (token, rev, rel))
    # Decode as strict UTF-8 first: json.loads(bytes) would also accept UTF-16/32.
    return json.loads(git(repo, "show", "%s:%s" % (rev, rel)).decode("utf-8"), parse_constant=reject)


def canon(value):
    return json.dumps(value, sort_keys=True)


def valid_date(text):
    if not isinstance(text, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", text):
        return False                              # ASCII YYYY-MM-DD only (no week dates)
    try:
        datetime.datetime.strptime(text, "%Y-%m-%d")
        return True
    except ValueError:
        return False


def contained_rows(h):
    """{event: [(matcher, row)]}: order matters within an event, not between events."""
    return {ev: [(g.get("matcher"), canon(x)) for g in gs for x in g["hooks"] if CONTAINED in x.get("command", "")]
            for ev, gs in h["hooks"].items()}


ROOT_PREFIX = "${CLAUDE_PLUGIN_ROOT}/"
RUNNER = "scripts/hooks/run-with-flags.js"


# The only two shapes an approved registration has; anything else (other quoting, extra
# arguments, a longer name) is not an approved occurrence.
SHAPES = [re.compile(r'node "\$\{CLAUDE_PLUGIN_ROOT\}/(scripts/hooks/[A-Za-z0-9_.-]+)"'),
          re.compile(r'node "\$\{CLAUDE_PLUGIN_ROOT\}/scripts/hooks/run-with-flags\.js" "[a-z:-]+" '
                     r'"(scripts/hooks/[A-Za-z0-9_.-]+)" "[a-z,]+"')]


def script_of(x):
    """The script a shell-form registration runs, if it has one of SHAPES; else None."""
    cmd = None if "args" in x else x.get("command")
    if not isinstance(cmd, str):
        return None
    for shape in SHAPES:
        m = shape.fullmatch(cmd)
        if m:
            return m.group(1)
    return None


def expected_candidate(h):
    h = copy.deepcopy(h)
    removed = []
    for ev, gs in h["hooks"].items():
        for g in gs:
            keep = []
            for x in g["hooks"]:
                hit = [s for e, s in APPROVED if e == ev and script_of(x) == s]
                (removed.append((ev, hit[0])) if hit else keep.append(x))
            g["hooks"] = keep
        h["hooks"][ev] = [g for g in gs if g["hooks"]]
    return h, removed


def check(repo, base, cand):
    errs = []
    # Resolve each revision once, so every read below sees the same two commits.
    try:
        base, cand = (git(repo, "rev-parse", "--verify", r + "^{commit}").decode().strip() for r in (base, cand))
    except subprocess.CalledProcessError as e:
        return ["cannot resolve a revision (shallow clone?): %s" % e.stderr.decode("utf-8", "replace").strip()]
    try:
        hb, hc = load(repo, base, "hooks/hooks.json"), load(repo, cand, "hooks/hooks.json")
        for h in (hb, hc):
            contained_rows(h)                     # shape check: raises on a malformed roster
    except (subprocess.CalledProcessError, ValueError, KeyError, TypeError, AttributeError) as e:
        return ["cannot read hooks/hooks.json in a revision: %s" % e]
    if contained_rows(hb) != contained_rows(hc):
        errs.append("contained registrations differ between base and candidate")
    want, removed = expected_candidate(hb)
    if sorted(removed) != sorted(APPROVED):
        errs.append("base roster does not hold exactly the approved occurrences: %s" % sorted(set(removed) ^ set(APPROVED)))
    if canon(want) != canon(hc):                 # canonical text: true and 1 differ
        errs.append("candidate hooks.json is not base minus exactly the approved occurrences")
    tb, tc = tree(repo, base), tree(repo, cand)
    for rel in sorted(set(tb) | set(tc)):
        if tb.get(rel) == tc.get(rel):
            continue
        if rel in DELETED and rel in tb and rel not in tc:
            continue
        if rel in ALLOWED or rel.startswith(ALLOWED_PREFIXES):
            if rel in tb and rel not in tc:
                errs.append("allowlisted file deleted: " + rel)
            elif tc[rel][0] not in ((tb[rel][0],) if rel in tb else ("100644", "100755")):
                errs.append("allowlisted path changed mode or type: " + rel)
            continue
        errs.append("change outside the allowlist (content or mode): " + rel)
    for rel in DELETED:
        if rel not in tb:
            errs.append("approved file missing from base: " + rel)
        if rel in tc:
            errs.append("deleted file still present: " + rel)
    def lock(rev):
        return git(repo, "show", rev + ":.gate-integrity.lock").decode()

    def drop_deleted(text):                       # byte-exact apart from the deleted entries
        return "".join(l for l in text.splitlines(True)
                       if l.startswith("#") or len(l.split(None, 1)) < 2 or l.split(None, 1)[1].strip() not in DELETED)
    try:
        if lock(cand) != drop_deleted(lock(base)):
            errs.append(".gate-integrity.lock is not the base lock minus exactly the deleted files")
        ub, uc = load(repo, base, ".upstream-sources.json"), load(repo, cand, ".upstream-sources.json")
    except (subprocess.CalledProcessError, ValueError) as e:   # missing or unreadable in a revision
        errs.append("cannot read .gate-integrity.lock or .upstream-sources.json: %s" % e)
        return errs
    if not (isinstance(ub, dict) and isinstance(uc, dict)):
        errs.append(".upstream-sources.json is not a JSON object")
        return errs
    if {k: v for k, v in ub.items() if k not in ("files", "rejected")} != {k: v for k, v in uc.items() if k not in ("files", "rejected")}:
        errs.append(".upstream-sources.json changed outside files[] and rejected[]")
    if not all(isinstance(u.get("files"), list) and isinstance(u.get("rejected"), list)
               and all(isinstance(f, dict) for f in u["files"]) for u in (ub, uc)):
        errs.append("files[] and rejected[] must be lists, and files[] entries objects")
        return errs
    keys = sorted(((f.get("source"), f.get("upstream_path")) for f in ub["files"] if f.get("path") in DELETED), key=repr)
    if canon(uc["files"]) != canon([f for f in ub["files"] if f.get("path") not in DELETED]):
        errs.append("files[] is not base minus exactly the deleted paths")
    if any((f.get("source"), f.get("upstream_path")) in keys for f in uc["files"]):
        errs.append("files[] still maps a deleted upstream path")
    old = ub.get("rejected", [])
    if canon(uc.get("rejected", [])[:len(old)]) != canon(old):
        errs.append("existing rejected[] entries changed")
    new = uc.get("rejected", [])[len(old):]
    if not all(isinstance(r, dict) for r in new):
        errs.append("a new rejected[] entry is not an object")
        return errs
    if sorted(((r.get("source"), r.get("upstream_path")) for r in new), key=repr) != keys:
        errs.append("new rejected[] entries are not exactly the deleted upstream paths")
    if not all(isinstance(r.get("reason"), str) and r["reason"].strip() and valid_date(r.get("date")) for r in new):
        errs.append("a new rejected[] entry lacks a reason or a YYYY-MM-DD date")
    return errs


# -- self-test ----------------------------------------------------------------

def _reencode(root, rel, codec):
    p = os.path.join(root, rel)
    with open(p, encoding="utf-8") as fh:        # read fully before "wb" truncates the file
        data = fh.read().encode(codec)
    with open(p, "wb") as fh:
        fh.write(data)


def _write(root, rel, text):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as fh:
        fh.write(text)


def _fixture(root):
    gate = {"type": "command", "command": "${CLAUDE_PLUGIN_ROOT}/" + CONTAINED,
            "args": ["closed", "/bin/bash", "sanitized-gate.sh", "careful-guard.sh"], "timeout": 10}
    hooks = {"PreToolUse": [{"matcher": "Bash", "hooks": [gate]}], "PostToolUse": [], "Stop": []}
    for ev, s in APPROVED:
        hooks[ev].append({"matcher": "*", "hooks": [{"type": "command", "command": 'node "' + ROOT_PREFIX + s + '"'}]})
    hooks["Stop"].append({"matcher": "*", "hooks": [{"type": "command", "command": "node scripts/hooks/session-end.js", "async": True}]})
    _write(root, "hooks/hooks.json", json.dumps({"hooks": hooks}, indent=1))
    _write(root, CONTAINED, "#!/bin/bash\n")       # made executable in the index by self_test
    for s in DELETED + ["scripts/hooks/session-end.js", "scripts/lib/hook-flags.js"]:
        _write(root, s, "// " + s + "\n")
    _write(root, ".claude/busdriver.json", "{}\n")
    _write(root, "hooks/README.md", "# Hook registrations\n")
    _write(root, ".gate-integrity.lock", "".join("%s  %s\n" % ("0" * 64, s) for s in DELETED + ["scripts/hooks/session-end.js"]))
    files = [{"path": s, "source": "ecc", "status": "sync", "upstream_path": s} for s in DELETED]
    files.append({"path": "scripts/hooks/session-end.js", "source": "ecc", "status": "sync", "upstream_path": "scripts/hooks/session-end.js"})
    old = [{"source": "ecc", "upstream_path": "old/thing.md", "reason": "earlier", "date": "2026-01-01"}]
    _write(root, ".upstream-sources.json", json.dumps({"upstreams": {"ecc": "github.com/x/ecc"}, "files": files, "rejected": old}, indent=1))


def _apply(root):
    with open(os.path.join(root, "hooks/hooks.json")) as fh:
        h = json.load(fh)
    _write(root, "hooks/hooks.json", json.dumps(expected_candidate(h)[0], indent=1))
    for s in DELETED:
        os.unlink(os.path.join(root, s))
    _write(root, ".gate-integrity.lock", "%s  scripts/hooks/session-end.js\n" % ("0" * 64))
    with open(os.path.join(root, ".upstream-sources.json")) as fh:
        u = json.load(fh)
    u["rejected"] += [{"source": "ecc", "upstream_path": s, "reason": "perf part 1a", "date": "2026-12-06"} for s in DELETED]
    u["files"] = [f for f in u["files"] if f["path"] not in DELETED]
    _write(root, ".upstream-sources.json", json.dumps(u, indent=1))


def self_test():
    tmp = tempfile.mkdtemp(prefix="check-perf-1a-")
    try:
        git(tmp, "init", "-q")
        git(tmp, "config", "core.fileMode", "false")   # modes come only from update-index --chmod
        _fixture(tmp)
        git(tmp, "add", "-A")
        git(tmp, "update-index", "--chmod=+x", CONTAINED)
        git(tmp, "commit", "-q", "-m", "base")
        base = git(tmp, "rev-parse", "HEAD").decode().strip()
        _apply(tmp)
        git(tmp, "add", "-A")
        git(tmp, "commit", "-q", "-m", "good")
        good = git(tmp, "rev-parse", "HEAD").decode().strip()

        def edit_json(rel, fn):
            with open(os.path.join(tmp, rel)) as fh:
                d = json.load(fh)
            fn(d)
            _write(tmp, rel, json.dumps(d))

        def args_changed():
            edit_json("hooks/hooks.json", lambda h: h["hooks"]["PreToolUse"][0]["hooks"][0]["args"].__setitem__(-1, "other.sh"))

        def mode_dropped():
            git(tmp, "update-index", "--chmod=-x", CONTAINED)

        mutations = [
            ("contained row args changed", args_changed),
            ("extra row removed", lambda: edit_json("hooks/hooks.json", lambda h: h["hooks"].__setitem__("Stop", []))),
            ("scripts/lib byte changed", lambda: _write(tmp, "scripts/lib/hook-flags.js", "// changed\n")),
            ("contained-launch execute bit dropped", mode_dropped),
            (".claude/busdriver.json changed", lambda: _write(tmp, ".claude/busdriver.json", '{"x":1}\n')),
            ("rejected[] entry missing", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"].pop())),
            ("old rejected[] entry dropped", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"].pop(0))),
            ("unrelated files[] entry dropped", lambda: edit_json(".upstream-sources.json", lambda u: u["files"].pop())),
            ("deleted file left in place", lambda: _write(tmp, DELETED[0], "// still here\n")),
            ("deleted file left in lock", lambda: open(os.path.join(tmp, ".gate-integrity.lock"), "a").write("%s  %s\n" % ("0" * 64, DELETED[0]))),
            ("README made executable", lambda: git(tmp, "update-index", "--chmod=+x", "hooks/README.md")),
            ("hooks.json not JSON", lambda: _write(tmp, "hooks/hooks.json", "{")),
            ("NaN in a new rejected[] entry", lambda: _write(tmp, ".upstream-sources.json", open(os.path.join(tmp, ".upstream-sources.json")).read().replace('"date": "2026-12-06"', '"date": "2026-12-06", "x": NaN', 1))),
            ("hooks.json re-encoded as UTF-16", lambda: _reencode(tmp, "hooks/hooks.json", "utf-16")),
            ("manifest is a list", lambda: _write(tmp, ".upstream-sources.json", "[]")),
            ("lock deleted", lambda: os.unlink(os.path.join(tmp, ".gate-integrity.lock"))),
            ("files[] removed", lambda: edit_json(".upstream-sources.json", lambda u: u.pop("files"))),
            ("kept async flag turned into 1", lambda: edit_json("hooks/hooks.json", lambda h: h["hooks"]["Stop"][0]["hooks"][0].__setitem__("async", 1))),
            ("null reason", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"][-1].update(reason=None))),
            ("week date", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"][-1].update(date="2026-W50-1"))),
            ("new entry without upstream_path", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"][-1].pop("upstream_path"))),
            ("blank reason, impossible date", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"][-1].update(reason=" ", date="2026-02-31"))),
            ("lock gains a blank line", lambda: open(os.path.join(tmp, ".gate-integrity.lock"), "a").write("\n")),
            ("null appended to rejected[]", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"].append(None))),
            ("README replaced by a symlink", lambda: (os.unlink(os.path.join(tmp, "hooks/README.md")), os.symlink("hooks.json", os.path.join(tmp, "hooks/README.md")))),
            ("unicode-digit date", lambda: edit_json(".upstream-sources.json", lambda u: u["rejected"][-1].update(date="".join(chr(0xff10 + int(c)) for c in "2026") + "-12-06"))),
            ("null appended to files[]", lambda: edit_json(".upstream-sources.json", lambda u: u["files"].append(None))),
            ("lock emptied", lambda: _write(tmp, ".gate-integrity.lock", "")),
            ("upstream coordinates changed", lambda: edit_json(".upstream-sources.json", lambda u: u.__setitem__("upstreams", {"ecc": "other"}))),
        ]
        def removed_by(cmd):
            h = {"hooks": {"PostToolUse": [{"matcher": "Edit", "hooks": [{"type": "command", "command": cmd}]}]}}
            return expected_candidate(h)[1]

        qg = "scripts/hooks/quality-gate.js"
        post = [s for e, s in APPROVED if e == "PostToolUse"]

        def direct(s):
            return 'node "%s%s"' % (ROOT_PREFIX, s)

        def wrapped(s):
            return 'node "%s%s" "post:x" "%s" "standard,strict"' % (ROOT_PREFIX, RUNNER, s)

        def variants(s):
            return ["node '%s%s'" % (ROOT_PREFIX, s),                 # single quotes: a literal $
                    "node %s%s" % (ROOT_PREFIX, s),                   # unquoted
                    direct(s) + " extra",                              # extra argument
                    'node "%sx/%s"' % (ROOT_PREFIX, s),               # other directory
                    'node "%s%sx"' % (ROOT_PREFIX, s),                # longer name
                    'node "%s%s" "post:x" \'%s\' "standard"' % (ROOT_PREFIX, RUNNER, s)]
        results = [("correct candidate passes", check(tmp, base, good) == []),
                   ("direct approved hook matched", removed_by('node "${CLAUDE_PLUGIN_ROOT}/%s"' % qg) == [("PostToolUse", qg)]),
                   ("runner-wrapped approved hook matched", removed_by('node "${CLAUDE_PLUGIN_ROOT}/%s" "post:quality-gate" "%s" "standard,strict"' % (RUNNER, qg)) == [("PostToolUse", qg)]),
                   ("approved path as another hook's argument kept", removed_by('node "${CLAUDE_PLUGIN_ROOT}/scripts/hooks/other.js" "%s"' % qg) == []),
                   ("longer filename sharing an approved prefix kept", removed_by('node "${CLAUDE_PLUGIN_ROOT}/%s.bak"' % qg) == []),
                   ("every PostToolUse approved script matched in both shapes",
                    all(removed_by(f(s)) == [("PostToolUse", s)] for s in post for f in (direct, wrapped))),
                   ("no quoting, argument or name variant matched",
                    all(removed_by(v) == [] for s in post for v in variants(s))),
                   ("unknown revision reported, not raised", bool(check(tmp, base, "0" * 40)))]
        for name, fn in mutations:
            git(tmp, "reset", "-q", "--hard", good)
            fn()
            git(tmp, "add", "-A")
            git(tmp, "commit", "-q", "-m", name)
            results.append((name + " fails", bool(check(tmp, base, "HEAD"))))

        def with_pathless(rev):
            git(tmp, "reset", "-q", "--hard", rev)
            edit_json(".upstream-sources.json", lambda u: u["files"].append({"source": "ecc"}))
            git(tmp, "add", "-A")
            git(tmp, "commit", "-q", "-m", "pathless files[] entry")
            return git(tmp, "rev-parse", "HEAD").decode().strip()

        try:                                       # reported or passed, never raised
            ok = check(tmp, with_pathless(base), with_pathless(good)) == []
        except Exception:                          # noqa: BLE001 - a raise is the failure under test
            ok = False
        results.append(("pathless files[] entry in the base handled, not raised", ok))
        for name, ok in results:
            print(("OK:   " if ok else "FAIL: ") + name)
        return 0 if all(ok for _, ok in results) else 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base")
    ap.add_argument("--cand")
    ap.add_argument("--repo", default=".")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if not (a.base and a.cand):
        ap.error("--base and --cand are required (or --self-test)")
    errs = check(a.repo, a.base, a.cand)
    for e in errs:
        print("FAIL: " + e)
    print("PASS" if not errs else "%d problem(s)" % len(errs))
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
