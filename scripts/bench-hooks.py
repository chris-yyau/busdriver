#!/usr/bin/env python3
"""Replay tool-call hook payloads through two busdriver revisions and compare their cost.

Measurement tool, not a CI gate (spec: docs/specs/2026-12-06-hook-runtime-perf-design.md).

  python3 -I scripts/bench-hooks.py --self-check
  python3 -I scripts/bench-hooks.py --base 618c7a84 --cand HEAD [--pairs 30] [--warmup 3] [--out FILE]
  python3 -I scripts/bench-hooks.py --base 618c7a84 --cand 618c7a84   # A/A sanity run
  python3 -I scripts/bench-hooks.py --smoke HEAD                       # gates still fire

Exit: 0 pass, 1 fail, 2 inconclusive, 3 invalid run (a baseline sample failed validation).
"""
import argparse, hashlib, json, os, pwd, random, re, shlex, shutil, signal, subprocess, sys, tempfile, threading, time

ROOT_VAR = "${CLAUDE_PLUGIN_ROOT}"
DEFAULT_DEADLINE = 60.0          # harness cap where hooks.json sets no timeout
WALL_MARGIN = 0.005              # sync wall may be at most 5 ms worse
MAX_OUTPUT = 1 << 20             # bytes of each hook's stdout/stderr kept for validation
FIXTURE_LINES = ["%04d %s" % (i, "a" * 74) for i in range(500)]   # 79 chars + newline
FIXTURE = "\n".join(FIXTURE_LINES) + "\n"
RUNNER_DIAG = re.compile(r"\[Hook\] (?:Script not found|run\(\) error|run-with-flags error|require\(\) failed|Path traversal rejected)|\[Fact-Forcing Gate\] GateGuard (?:consent could not be resolved|state could not be persisted)|(?i: — failing (?:open|closed))|hook script missing|Cannot find module|Traceback \(most recent call last\)|command not found")
RUN = os.urandom(4).hex()          # keeps snapshot keys unique across concurrent runs
CHILD_ENV_KEEP = ("PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG")


# -- hooks.json ---------------------------------------------------------------

def matches(matcher, tool):
    if matcher in (None, "", "*"):
        return True
    if re.fullmatch(r"[A-Za-z0-9_|]+", matcher):
        return tool in matcher.split("|")
    return re.search(matcher, tool) is not None


def registrations(root, event, tool=None):
    with open(os.path.join(root, "hooks", "hooks.json")) as fh:
        groups = json.load(fh)["hooks"].get(event, [])
    return [h for g in groups if tool is None or matches(g.get("matcher"), tool)
            for h in g["hooks"] if h.get("type", "command") == "command"]


def argv_for(reg, root):
    sub = lambda s: s.replace(ROOT_VAR, root)
    if "args" in reg:                      # exec form (ADR 0049): direct argv spawn
        return [sub(reg["command"])] + [sub(a) for a in reg["args"]]
    # Shell form: the shell expands ${CLAUDE_PLUGIN_ROOT} from the child env, so the path is
    # never spliced into shell source (a $ or ; in it cannot change the command).
    return ["/bin/sh", "-c", reg["command"]]


def label(reg):
    names = re.findall(r"[\w.-]+\.(?:js|sh|py)\b", " ".join([reg["command"]] + reg.get("args", [])))
    return names[-1] if names else reg["command"][:40]


# -- one event ----------------------------------------------------------------

def run_event(regs, root, payload, env, cwd, scratch):
    """Dispatch every registration concurrently; one waiter thread per child records its exit."""
    stdin_path = os.path.join(scratch, "stdin.json")
    with open(stdin_path, "w") as fh:            # a file, not a pipe: no write can stall
        json.dump(payload, fh)
    t0 = time.monotonic()
    procs = []

    def waiter(x):
        _, status, ru = os.wait4(x["pid"], 0)    # blocks this thread only
        x["end"] = time.monotonic() - t0
        x["rc"] = os.waitstatus_to_exitcode(status)
        x["cpu"] = ru.ru_utime + ru.ru_stime
        x["p"].returncode = x["rc"]            # so Popen never polls a reaped pid

    try:
        for i, reg in enumerate(regs):
            out = open(os.path.join(scratch, "%d.out" % i), "w+b")   # files, not pipes: an
            err = open(os.path.join(scratch, "%d.err" % i), "w+b")   # orphan cannot hold EOF
            x = {"reg": reg, "label": "#%d" % i, "out": out, "err": err, "sync": reg.get("async") is not True}
            procs.append(x)
            x["start"] = time.monotonic() - t0
            try:                                  # a malformed registration is a failed attempt
                x["label"] = label(reg)
                argv = argv_for(reg, root)
                timeout = reg.get("timeout")
                x["limit"] = DEFAULT_DEADLINE if timeout is None else float(timeout)
                if not 0 < x["limit"] < float("inf"):
                    raise ValueError("timeout %r" % (timeout,))
            except (KeyError, TypeError, ValueError, AttributeError) as e:
                x.update(launch_error="bad registration: %s" % e, rc=127, end=x["start"], cpu=0.0, limit=0.0)
                continue
            try:
                with open(stdin_path, "rb") as stdin:
                    p = subprocess.Popen(argv, stdin=stdin, stdout=out, stderr=err,
                                         cwd=cwd, env=env, start_new_session=True)
            except (OSError, ValueError) as e:    # e.g. a missing executable, an embedded NUL
                x.update(launch_error=str(e), rc=127, end=x["start"], cpu=0.0)
                continue
            x["p"], x["pid"] = p, p.pid           # keep the Popen alive: its __del__ would reap
            x["thread"] = threading.Thread(target=waiter, args=(x,), daemon=True)
            x["thread"].start()
        while any("thread" in x and x["thread"].is_alive() for x in procs):
            now = time.monotonic() - t0
            for x in procs:
                alive = "thread" in x and x["thread"].is_alive()
                # checked even after the hook exits: a writer it left behind shares its files
                if "pid" in x and not x.get("flood") and max(os.fstat(x["out"].fileno()).st_size,
                                                         os.fstat(x["err"].fileno()).st_size) > 4 * MAX_OUTPUT:
                    x["flood"] = True                     # stop a logging loop before it fills the disk
                    try:
                        os.killpg(x["pid"], signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    x["killed"] = True
                    continue
                if alive and now - x["start"] > x["limit"] and not x.get("killed"):
                    try:
                        os.killpg(x["pid"], signal.SIGKILL)   # own session, so own group
                    except ProcessLookupError:
                        pass
                    x["killed"] = True
            time.sleep(0.001)
    finally:
        # Each hook ran in its own session: end whatever it left behind in that group, so a
        # stray writer cannot run on into later samples (an interrupt is covered too).
        for x in procs:
            if "pid" in x:
                try:
                    os.killpg(x["pid"], signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass
            if "thread" in x:
                x["thread"].join(5)
    for x in procs:
        if "end" in x and x["end"] - x["start"] > x["limit"]:
            x["killed"] = True                   # exited, but after its deadline
        for stream in ("out", "err"):             # bounded: a noisy hook cannot exhaust memory
            fh = x[stream]
            fh.seek(0, os.SEEK_END)
            x[stream + "_bytes"] = fh.tell()
            fh.seek(0)
            x["std" + stream] = fh.read(MAX_OUTPUT).decode("utf-8", "replace")
        x["out"].close()
        x["err"].close()
    sync = [x for x in procs if x["sync"]]
    # Spec: sync wall runs from dispatch to the last sync exit, launch time included. Claude Code
    # also launches each registration, so removing registrations is a real launch-time saving.
    last = max(sync, key=lambda x: x["end"]) if sync else None
    return {"wall": last["end"] if last else 0.0, "last_sync": last["label"] if last else None,
            "cpu": sum(x["cpu"] for x in procs), "regs": procs}


def strict_json(text):
    """json.loads without the NaN/Infinity extensions, which are not JSON."""
    def reject(token):
        raise ValueError("non-JSON constant " + token)
    return json.loads(text, parse_constant=reject)


def blocks(value):
    if not isinstance(value, dict):
        return False
    hso = value.get("hookSpecificOutput")
    hso = hso if isinstance(hso, dict) else {}
    return value.get("decision") == "block" or hso.get("permissionDecision") == "deny" or value.get("continue") is False


def reg_failure(x):
    if x.get("flood"):
        return "output flood (killed past %d bytes)" % (4 * MAX_OUTPUT)
    if max(x.get("out_bytes", 0), x.get("err_bytes", 0)) > MAX_OUTPUT:
        return "output over %d bytes, not fully validated" % MAX_OUTPUT
    if x.get("launch_error"):
        return "launch error: " + x["launch_error"]
    if x.get("killed"):
        return "deadline"
    if x["rc"] != 0:
        return "exit %d" % x["rc"]
    out = x["stdout"].strip()
    if out:
        try:
            value = strict_json(out)
        except ValueError:
            return "unparseable stdout"
        if blocks(value):
            return "block/deny decision"
    m = RUNNER_DIAG.search(x["stderr"])
    if m:
        return "runner diagnostic: " + m.group(0)
    return None


def ran_cleanly(x):
    """A registration whose own output is under test (a gate's block, a doc-arm message):
    everything reg_failure checks except the decision itself."""
    return (not x.get("killed") and not x.get("launch_error") and x.get("rc") == 0
            and max(x.get("out_bytes", 0), x.get("err_bytes", 0)) <= MAX_OUTPUT
            and not RUNNER_DIAG.search(x.get("stderr", "")))


def event_failures(ev):
    return ["%s: %s" % (x["label"], f) for x in ev["regs"] for f in [reg_failure(x)] if f]


# -- fixtures -----------------------------------------------------------------

GIT_ENV = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
           "GIT_AUTHOR_NAME": "bench", "GIT_AUTHOR_EMAIL": "bench@invalid",
           "GIT_COMMITTER_NAME": "bench", "GIT_COMMITTER_EMAIL": "bench@invalid"}


def git(*args, cwd=None, check=True):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}   # no inherited GIT_DIR/INDEX
    env.update(GIT_ENV)
    r = subprocess.run(["git", "-c", "core.hooksPath=" + os.devnull, "-c", "commit.gpgsign=false",
                        "-c", "core.excludesFile=" + os.devnull] + list(args),
                       cwd=cwd, env=env, check=check, capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def make_leg(tmp, name, root):
    priv = os.path.join(tmp, name)
    repo = os.path.join(priv, "repo")
    os.makedirs(os.path.join(repo, "src"))
    for d in ("tmp", "agent-data", "homunculus"):
        os.makedirs(os.path.join(priv, d))
    with open(os.path.join(priv, "homunculus", "config.json"), "w") as fh:
        json.dump({"observer": {"enabled": False}}, fh)          # records, never starts the daemon
    with open(os.path.join(repo, "src", "bench-fixture.txt"), "w") as fh:
        fh.write(FIXTURE)
    git("init", "-q", cwd=repo)
    git("add", "-A", cwd=repo)
    git("commit", "-q", "-m", "fixture", cwd=repo)
    env = {k: os.environ[k] for k in CHILD_ENV_KEEP if k in os.environ}
    # No CLAUDE_SESSION_ID: Claude Code sets CLAUDE_CODE_SESSION_ID, not it, so a real launch
    # never takes session-activity-tracker's row-writing path; setting it would measure work
    # production does not do and inflate the saving (plan: "Deviations from the spec").
    env.update(CLAUDE_PLUGIN_ROOT=root, BUSDRIVER_PLUGIN_ROOT=root, CLAUDE_CODE_ENTRYPOINT="cli",
               TMPDIR=os.path.join(priv, "tmp"), ECC_AGENT_DATA_HOME=os.path.join(priv, "agent-data"),
               CLV2_HOMUNCULUS_DIR=os.path.join(priv, "homunculus"))
    return {"name": name, "root": root, "priv": priv, "repo": os.path.realpath(repo), "env": env,
            "transcript": os.path.join(priv, "transcript.jsonl")}


def payload_for(kind, leg, sid, tid):
    f = os.path.join(leg["repo"], "src", "bench-fixture.txt")
    tool, tin, tresp = {
        "bash_ls": ("Bash", {"command": "ls", "description": "list"}, {"stdout": "src\n", "stderr": "", "interrupted": False}),
        "edit": ("Edit", {"file_path": f, "old_string": FIXTURE_LINES[0], "new_string": FIXTURE_LINES[0]}, {"filePath": f}),
        "write": ("Write", {"file_path": f, "content": FIXTURE}, {"filePath": f, "type": "update"}),
        "read_whole": ("Read", {"file_path": f}, {"type": "text"}),
        "read_ranged": ("Read", {"file_path": f, "offset": 1, "limit": 20}, {"type": "text"}),
    }[kind]
    base = {"session_id": sid, "transcript_path": leg["transcript"], "cwd": leg["repo"],
            "permission_mode": "default", "tool_name": tool, "tool_input": tin, "tool_use_id": tid}
    return tool, dict(base, hook_event_name="PreToolUse"), dict(base, hook_event_name="PostToolUse", tool_response=tresp)


def snapshot_path(sid, tid):
    home = pwd.getpwuid(os.getuid()).pw_dir    # contained gates restore the passwd HOME
    digest = hashlib.sha256(sid.encode() + b"\0" + tid.encode()).hexdigest()
    return os.path.join(home, ".claude", "busdriver", "design-effect.d", digest + ".json")


def observations(leg, sid):
    """Observation rows of one call (its session id is unique), parsed only when they match."""
    rows = []
    for d, _, files in os.walk(os.path.join(leg["priv"], "homunculus")):
        if "observations.jsonl" in files:
            with open(os.path.join(d, "observations.jsonl"), errors="replace") as fh:
                for line in fh:
                    if sid not in line:
                        continue
                    try:
                        row = json.loads(line)
                    except ValueError:
                        row = {}
                    rows.append(row if isinstance(row, dict) else {})
    return rows


def observes(regs):
    """Whether a registration list includes observe.sh (part 1d makes it opt-in)."""
    return any(label(r) == "observe.sh" for r in regs)


OBS_MAX_BYTES = 16 << 20


def obs_state(leg):
    """{relative path: fingerprint} of every entry under the leg's private observation
    directory: directories, regular files (by sha256 of at most their size at open) and other
    special files (by mode, never opened). A symlink, a file over OBS_MAX_BYTES, an entry that
    cannot be read, or a root that is not a plain directory gets a value equal to nothing, so
    it never compares as unchanged."""
    root = os.path.join(leg["priv"], "homunculus")
    out = {}
    try:
        top = os.lstat(root).st_mode & 0o170000
    except FileNotFoundError:
        return {".": "absent"}
    except OSError:
        return {".": object()}                          # unknown state equals nothing
    if top != 0o040000:                 # a link or file where the fixture made a directory:
        return {".": object()}          # writes through it are invisible, so never "unchanged"

    def unreadable(err):
        out["!" + str(getattr(err, "filename", "?"))] = object()

    for d, dirs, files in os.walk(root, onerror=unreadable):
        for name in dirs + files:
            p = os.path.join(d, name)
            rel = os.path.relpath(p, root)
            try:
                mode = os.lstat(p).st_mode
                kind = mode & 0o170000
                if kind == 0o120000:                    # writes through a link are invisible here
                    out[rel] = object()
                elif kind == 0o040000:
                    out[rel] = "dir"
                elif kind == 0o100000:
                    # Open without following a link and without blocking, then check what was
                    # opened: a FIFO swapped in after the lstat cannot stall the snapshot.
                    fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0))
                    with os.fdopen(fd, "rb") as fh:
                        st = os.fstat(fh.fileno())
                        if st.st_mode & 0o170000 != 0o100000:
                            out[rel] = "non-regular:%o" % st.st_mode
                            continue
                        if st.st_size > OBS_MAX_BYTES:  # the fixture writes a few KB: fail closed
                            out[rel] = object()
                            continue
                        data = fh.read(st.st_size)      # bounded: a growing file cannot stall this
                        if os.fstat(fh.fileno()).st_size != st.st_size or len(data) != st.st_size:
                            out[rel] = object()         # changed while read: never "unchanged"
                            continue
                    out[rel] = hashlib.sha256(data).hexdigest() + ":%d" % st.st_size
                else:                                   # FIFO, socket, device: never open
                    out[rel] = "non-regular:%o" % mode
            except OSError:
                out[rel] = object()
    return out


def recorded(rows, event, tool, sid):
    """Exactly one observation of this event for this call's unique session id (rotation-safe)."""
    return sum(1 for r in rows if r.get("session") == sid and r.get("event") == event and r.get("tool") == tool) == 1


def one_call(kind, leg, n):
    """PreToolUse then PostToolUse for one tool call, with its validation."""
    sid, tid = "bench-%s-%s-%d" % (RUN, leg["name"], n), "toolu_bench_%s_%s_%d" % (RUN, leg["name"], n)
    tool, pre, post = payload_for(kind, leg, sid, tid)
    fails = []
    scratch = tempfile.mkdtemp(dir=leg["priv"])
    s_pre, s_post = os.path.join(scratch, "pre"), os.path.join(scratch, "post")   # no shared output files
    os.makedirs(s_pre)
    os.makedirs(s_post)
    r_pre, r_post = registrations(leg["root"], "PreToolUse", tool), registrations(leg["root"], "PostToolUse", tool)
    # Snapshots only for a leg without observe.sh, and outside run_event's timed interval.
    snap = (lambda: None) if observes(r_pre) and observes(r_post) else (lambda: obs_state(leg))
    o0 = snap()
    e_pre = run_event(r_pre, leg["root"], pre, leg["env"], leg["repo"], s_pre)
    fails += event_failures(e_pre)
    o1 = snap()
    if observes(r_pre):
        if not recorded(observations(leg, sid), "tool_start", tool, sid):
            fails.append("observe.sh did not record the PreToolUse")
    elif o1 != o0:
        fails.append("PreToolUse: observation written with no observe.sh registration")
    if tool == "Bash":
        try:
            with open(snapshot_path(sid, tid)) as fh:
                roots = json.load(fh)["roots"]
            if not any(os.path.realpath(r["root"]) == leg["repo"] and r["files"] is not None for r in roots):
                fails.append("design snapshot has no compared record for the scratch root")
        except (OSError, ValueError, KeyError, TypeError):
            fails.append("design snapshot missing after PreToolUse")
    if kind.startswith("read_"):
        ctx = ""
        for x in e_pre["regs"]:
            if x["label"] == "pre-read-size-advisory.js" and x["stdout"].strip():
                try:
                    hso = json.loads(x["stdout"]).get("hookSpecificOutput") or {}
                except (ValueError, AttributeError):
                    hso = {}
                ctx = str(hso.get("additionalContext", "")) if isinstance(hso, dict) else ""
        if kind == "read_whole" and "Narrow with offset/limit" not in ctx:
            fails.append("read advisory missing")
        if kind == "read_ranged" and ctx:
            fails.append("ranged read got additionalContext")
    e_post = run_event(r_post, leg["root"], post, leg["env"], leg["repo"], s_post)
    fails += event_failures(e_post)
    o2 = snap()
    if observes(r_post):
        if not recorded(observations(leg, sid), "tool_complete", tool, sid):
            fails.append("observe.sh did not record the PostToolUse")
    elif o2 != o1:
        fails.append("PostToolUse: observation written with no observe.sh registration")
    if tool == "Bash":
        if os.path.exists(snapshot_path(sid, tid)):
            fails.append("design snapshot not consumed by PostToolUse")
        if any(x["label"] == "check-design-document.sh" and x["stderr"].strip() for x in e_pre["regs"] + e_post["regs"]):
            fails.append("design gate printed a warning")
    shutil.rmtree(scratch, ignore_errors=True)
    return {"kind": kind, "leg": leg["name"], "cpu": e_pre["cpu"] + e_post["cpu"],
            "pre_wall": e_pre["wall"], "post_wall": e_post["wall"],
            "pre_last": e_pre["last_sync"], "post_last": e_post["last_sync"],
            "per_reg": per_reg(e_pre, e_post),
            "fails": fails}


def per_reg(e_pre, e_post):
    """CPU per registration, keyed by event and label (governance-capture runs in both)."""
    out = {}
    for prefix, ev in (("pre:", e_pre), ("post:", e_post)):
        for x in ev["regs"]:
            key = prefix + x["label"]
            while key in out:
                key += "+"
            out[key] = round(x["cpu"], 5)
    return out


# -- statistics ---------------------------------------------------------------

def median(xs):
    s = sorted(xs)
    n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


def boot_ci(diffs, seed=1, n=10000):
    rng = random.Random(seed)
    meds = sorted(median([rng.choice(diffs) for _ in diffs]) for _ in range(n))
    return meds[int(0.025 * n)], meds[int(0.975 * n) - 1]


def quantile(xs, q):
    s = sorted(xs)
    rank = max(1, -(-int(q * len(s) * 1000) // 1000))       # nearest rank, ceil(q*n)
    return s[min(len(s), rank) - 1]


# -- comparison run -----------------------------------------------------------

def compare(args):
    repo_root = git("rev-parse", "--show-toplevel")
    tmp = tempfile.mkdtemp(prefix="bench-hooks-")
    trees = {"base": os.path.join(tmp, "tree-base"), "cand": os.path.join(tmp, "tree-cand")}
    report = {"base": args.base, "cand": args.cand, "payloads": {}, "attempts": [], "verdicts": []}
    try:
        for name, rev in (("base", args.base), ("cand", args.cand)):
            git("-C", repo_root, "worktree", "add", "-q", "--detach", trees[name], rev)
        report["structural"] = {}
        for n in trees:
            try:
                counts = {t.lower() + "_registrations": len(registrations(trees[n], "PreToolUse", t)) + len(registrations(trees[n], "PostToolUse", t))
                          for t in ("Bash", "Edit", "Write", "MultiEdit", "Read")}
                counts["stop_sync"] = sum(1 for r in registrations(trees[n], "Stop") if r.get("async") is not True)
                report["structural"][n] = counts
            except (OSError, ValueError, KeyError, TypeError, AttributeError, re.error) as e:
                msg = "%s revision has no readable hooks/hooks.json: %s" % (n, e)
                if n == "base":
                    report["invalid"] = msg
                    return report, 3
                report["verdicts"].append(["*", msg, "fail"])   # a broken candidate is a failure
                return report, 1
        legs = {n: make_leg(tmp, n, trees[n]) for n in trees}
        report["env"] = {n: legs[n]["env"] for n in legs}
        report["resolved"] = {n: git("-C", trees[n], "rev-parse", "HEAD") for n in trees}
        counter = 0
        verdicts = report["verdicts"]
        for kind in ("bash_ls", "edit", "write", "read_whole", "read_ranged"):
            for n in ("base", "cand"):
                for _ in range(args.warmup):
                    counter += 1
                    w = one_call(kind, legs[n], counter)
                    w["warmup"] = True             # timings discarded, failures kept
                    report["attempts"].append(w)
                    if w["fails"] and n == "base":
                        report["invalid"] = "baseline warm-up failure in %s" % kind
                        return report, 3
                    if w["fails"]:
                        report["verdicts"].append([kind, "warmup", "fail"])
            rows = {"base": [], "cand": []}
            for i in range(args.pairs):
                for n in (("base", "cand") if i % 2 == 0 else ("cand", "base")):
                    counter += 1
                    r = one_call(kind, legs[n], counter)
                    report["attempts"].append(r)
                    rows[n].append(r)
            if any(r["fails"] for r in rows["base"]):
                report["invalid"] = "baseline failure in %s" % kind
                return report, 3
            if any(r["fails"] for r in rows["cand"]):
                verdicts.append([kind, "candidate validation", "fail"])
            summary = {}
            saving = [b["cpu"] - c["cpu"] for b, c in zip(rows["base"], rows["cand"])]
            summary["cpu_saving_median_paired"] = median(saving)
            if kind in ("bash_ls", "edit", "write"):
                lo, hi = boot_ci(saving)
                summary["cpu_saving_ci"] = [lo, hi]
                verdicts.append([kind, "cpu", "pass" if lo > 0 else "fail"])
            for w in ("pre_wall", "post_wall"):
                lo, hi = boot_ci([c[w] - b[w] for b, c in zip(rows["base"], rows["cand"])])
                summary[w + "_worse_ci"] = [lo, hi]
                verdicts.append([kind, w, "pass" if hi <= WALL_MARGIN else "fail" if lo > WALL_MARGIN else "inconclusive"])
                for n in rows:
                    summary["%s_%s_p50_p95" % (n, w)] = [quantile([r[w] for r in rows[n]], 0.5), quantile([r[w] for r in rows[n]], 0.95)]
            for n in rows:
                summary[n + "_cpu_median"] = median([r["cpu"] for r in rows[n]])
            deleted = [lbl for lbl in rows["base"][0]["per_reg"] if lbl not in rows["cand"][0]["per_reg"]]
            summary["deleted_regs"] = deleted
            summary["expected_saving_median"] = median([sum(r["per_reg"][l] for l in deleted) for r in rows["base"]])
            report["payloads"][kind] = summary
        outcomes = [v[2] for v in verdicts]
        return report, (1 if "fail" in outcomes else 2 if "inconclusive" in outcomes else 0)
    finally:
        for p in trees.values():
            if os.path.isdir(p) and git("-C", repo_root, "worktree", "remove", "--force", p, check=False) is None:
                print("warning: could not remove worktree %s; run git worktree prune" % p, file=sys.stderr)
        shutil.rmtree(tmp, ignore_errors=True)


# -- self-check ---------------------------------------------------------------

CPU_LOOP = "import time\nt=time.process_time()\nwhile time.process_time()-t<0.2: pass"


def self_check():
    tmp = tempfile.mkdtemp(prefix="bench-selfcheck-")
    try:
        def one(command, timeout=None, payload=None):
            reg = {"type": "command", "command": command}
            if command.startswith("/nonexistent/"):
                reg["args"] = []                  # exec form: Popen itself raises
            if timeout is not None:
                reg["timeout"] = timeout
            scratch = tempfile.mkdtemp(dir=tmp)
            env = {k: os.environ[k] for k in CHILD_ENV_KEEP if k in os.environ}
            t = time.monotonic()
            ev = run_event([reg], tmp, payload or {"hook_event_name": "PreToolUse"}, env, tmp, scratch)
            ev["elapsed"] = time.monotonic() - t
            return ev

        def q(code):
            return "%s -c %s" % (shlex.quote(sys.executable), shlex.quote(code))

        noop = min((one(q("pass")) for _ in range(3)), key=lambda e: e["wall"])   # warm interpreter
        cpu, sleep = one(q(CPU_LOOP)), one(q("import time; time.sleep(0.2)"))
        grand = one(q("import subprocess,sys; subprocess.run([sys.executable,'-c',%r])" % CPU_LOOP))
        orphan = one("sleep 5 & exit 0")

        def span(n):
            """Run n identical concurrent sleeps 5 times; return the shortest span of the child
            that set each event's wall (the last to end). A waiter that reaches its timestamp
            late inflates that span in every event of the leg with more children (the base);
            load jitter only lengthens some. None if any sleep failed or ended early."""
            longest = []
            for _ in range(5):
                scratch = tempfile.mkdtemp(dir=tmp)
                env = {k: os.environ[k] for k in CHILD_ENV_KEEP if k in os.environ}
                ev = run_event([{"type": "command", "command": "sleep 0.3"}] * n, tmp,
                               {"hook_event_name": "PreToolUse"}, env, tmp, scratch)
                spans = [x["end"] - x["start"] for x in ev["regs"]]
                if event_failures(ev) or len(spans) != n or min(spans) < 0.3:
                    return None
                last = max(ev["regs"], key=lambda x: x["end"])
                longest.append(last["end"] - last["start"])
            return min(longest)

        s27, s19 = span(27), span(19)
        checks = [
            ("CPU-bound child moves CPU", 0.15 <= cpu["cpu"] - noop["cpu"] <= 0.25),
            ("sleep moves wall", sleep["wall"] - noop["wall"] >= 0.18),
            ("sleep does not move CPU", sleep["cpu"] - noop["cpu"] < 0.02),
            ("waited grandchild CPU counted", grand["cpu"] - noop["cpu"] >= 0.15),
            ("orphan holding stdout does not stall", orphan["elapsed"] < 2.0),
            ("27 children not timestamped later than 19 by WALL_MARGIN/2",
             s27 is not None and s19 is not None and s27 - s19 < WALL_MARGIN / 2),
            ("clean registration passes", not event_failures(noop)),
            ("observes() sees an observe.sh registration",
             observes([{"command": "node x.js"}, {"command": "bash run.sh pre:observe skills/c/hooks/observe.sh"}])
             and not observes([{"command": "node x.js"}])),
        ]
        oleg = {"priv": os.path.join(tmp, "obsleg")}
        odir = os.path.join(oleg["priv"], "homunculus", "projects", "p")
        os.makedirs(odir)
        with open(os.path.join(odir, "observations.jsonl"), "w") as fh:
            fh.write("{}\n")
        before = obs_state(oleg)
        checks.append(("unchanged observation dir reads as no change", obs_state(oleg) == before))
        with open(os.path.join(odir, "observations.jsonl"), "a") as fh:
            fh.write("{\"event\": \"parse_error\"}\n")     # a session-less row
        grown = obs_state(oleg)
        checks.append(("appended bytes read as a change", grown != before))
        with open(os.path.join(odir, "observations-1.jsonl"), "w") as fh:
            fh.write("")
        added = obs_state(oleg)
        checks.append(("a new file reads as a change", added != grown))
        with open(os.path.join(odir, "observations.jsonl"), "r+") as fh:
            fh.write("[]")                                  # same length, new content
        rewritten = obs_state(oleg)
        checks.append(("a same-length rewrite reads as a change", rewritten != added))
        os.makedirs(os.path.join(oleg["priv"], "homunculus", "projects", "q"))
        withdir = obs_state(oleg)
        checks.append(("a new empty directory reads as a change", withdir != rewritten))
        os.mkfifo(os.path.join(odir, "fifo"))
        withfifo = obs_state(oleg)
        checks.append(("a FIFO is recorded without being opened", withfifo != withdir))
        os.symlink(odir, os.path.join(oleg["priv"], "homunculus", "dirlink"))
        withlink = obs_state(oleg)
        checks.append(("a symlink never compares as unchanged",
                       withlink != withfifo and obs_state(oleg) != obs_state(oleg)))
        os.unlink(os.path.join(oleg["priv"], "homunculus", "dirlink"))   # isolate the next checks
        checks.append(("the tree compares as unchanged again once the link is gone",
                       obs_state(oleg) == obs_state(oleg)))
        hidden = os.path.join(oleg["priv"], "homunculus", "hidden")
        os.makedirs(hidden)
        os.chmod(hidden, 0)
        try:
            checks.append(("an unreadable directory never compares as unchanged",
                           obs_state(oleg) != obs_state(oleg) or os.geteuid() == 0))
        finally:
            os.rmdir(hidden)                            # empty: the parent's permissions suffice
        home = os.path.join(oleg["priv"], "homunculus")
        os.rename(home, home + ".real")
        os.symlink(home + ".real", home)
        checks.append(("a symlinked observation root never compares as unchanged",
                       obs_state(oleg) != obs_state(oleg)))
        cases = (
            ("exit-0 deny", "echo '{\"decision\":\"block\"}'", None, "block/deny decision"),
            ("PreToolUse deny", "echo '{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\"}}'", None, "block/deny decision"),
            ("truncated JSON", "printf '{\"decision\":'", None, "unparseable stdout"),
            ("missing script", "node /nonexistent/bench-missing.js", None, "exit "),
            ("runner's script-not-found", "echo '[Hook] Script not found for x: y' >&2; echo '{}'", None, "runner diagnostic"),
            ("runner's unhandled error", "echo '[Hook] run-with-flags error: boom' >&2", None, "runner diagnostic"),
            ("non-object hookSpecificOutput", "echo '{\"hookSpecificOutput\":[],\"decision\":\"block\"}'", None, "block/deny decision"),
            ("output over the cap", "head -c 1100000 /dev/zero | tr '\\0' ' '", None, "not fully validated"),
            ("output flood", "yes x", 10, "output flood"),
            ("wrapper failing OPEN", "echo 'gateguard — failing OPEN' >&2", None, "runner diagnostic"),
            ("GateGuard consent error", "echo '[Fact-Forcing Gate] GateGuard consent could not be resolved (x); treating this repository as not enrolled.' >&2; echo '{}'", None, "runner diagnostic"),
            ("missing executable", "/nonexistent/bench-missing-binary", None, "launch error"),
            ("non-zero exit", "exit 3", None, "exit 3"),
            ("hang past deadline", "sleep 30", 1, "deadline"),
            ("non-numeric timeout", "true", "NaN", "bad registration"),
            ("zero timeout", "true", 0, "bad registration"),
            ("NaN on stdout", "echo NaN", None, "unparseable stdout"),
        )
        for name, cmd, timeout, reason in cases:
            fails = event_failures(one(cmd, timeout))
            checks.append((name + " fails as '%s'" % reason, any(reason in f for f in fails)))
        big = one("sleep 30", 1, payload={"hook_event_name": "PreToolUse", "pad": "x" * 400000})
        checks.append(("deadline holds with a 400 KB payload", any("deadline" in f for f in event_failures(big)) and big["elapsed"] < 5))
        for name, ok in checks:
            print(("OK:   " if ok else "FAIL: ") + name)
        return 0 if all(ok for _, ok in checks) else 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# -- smoke check (spec Quality bar item 5) ------------------------------------

def smoke(rev):
    """Three live payloads through one revision's hooks: two gates must block, ls must pass."""
    repo_root = git("rev-parse", "--show-toplevel")
    tmp = tempfile.mkdtemp(prefix="bench-smoke-")
    tree = os.path.join(tmp, "tree")
    try:
        git("-C", repo_root, "worktree", "add", "-q", "--detach", tree, rev)
        leg = make_leg(tmp, "smoke", tree)
        repo = leg["repo"]
        n = [0]

        def fire(event, tool, tin):
            n[0] += 1
            p = {"session_id": "bench-smoke-" + RUN, "transcript_path": leg["transcript"], "cwd": repo,
                 "permission_mode": "default", "hook_event_name": event, "tool_name": tool,
                 "tool_input": tin, "tool_use_id": "toolu_smoke_%s_%d" % (RUN, (n[0] + 1) // 2 if tool == "Bash" else n[0])}
            if event == "PostToolUse":
                p["tool_response"] = {"filePath": tin.get("file_path", "")}
            scratch = tempfile.mkdtemp(dir=leg["priv"])
            return run_event(registrations(tree, event, tool), tree, p, leg["env"], repo, scratch)

        def blocked_by(ev, gate, text):
            """Every registration of gate blocked cleanly with its intended reason, and every
            other registration ran cleanly."""
            mine = [x for x in ev["regs"] if x["label"] == gate]
            if not mine or any(reg_failure(x) for x in ev["regs"] if x["label"] != gate):
                return False
            for x in mine:
                try:
                    v = json.loads(x["stdout"].strip() or "null")
                except ValueError:
                    return False
                if not (ran_cleanly(x) and blocks(v) and all(t in str(v.get("reason", "")) for t in text)):
                    return False
            return True

        with open(os.path.join(repo, "src", "staged.txt"), "w") as fh:
            fh.write("staged\n")
        git("add", "src/staged.txt", cwd=repo)
        commit = blocked_by(fire("PreToolUse", "Bash", {"command": "git commit -m smoke"}),
                            "pre-commit-gate.sh", ["Code review required before committing."])
        commit_post = fire("PostToolUse", "Bash", {"command": "git commit -m smoke"})   # consumes its snapshot
        doc = os.path.join(repo, "docs", "plans", "2026-01-01-smoke-design.md")
        os.makedirs(os.path.dirname(doc))
        with open(doc, "w") as fh:
            fh.write("# Smoke design\n")
        arm = fire("PostToolUse", "Write", {"file_path": doc, "content": "# Smoke design\n"})
        write = blocked_by(fire("PreToolUse", "Write", {"file_path": os.path.join(repo, "src", "impl.js"), "content": "x\n"}),
                           "pre-implementation-gate.sh",
                           ["Design review must complete before writing implementation code.", "2026-01-01-smoke-design.md"])
        ls = fire("PreToolUse", "Bash", {"command": "ls"})
        ls_post = fire("PostToolUse", "Bash", {"command": "ls"})
        checks = [("git commit without a litmus pass is blocked by pre-commit-gate.sh with the review reason", commit),
                  ("the commit's PostToolUse ran cleanly", not event_failures(commit_post)),
                  ("the design doc Write armed a review, other hooks clean",
                   all(ran_cleanly(x) and not x["stderr"].strip()
                       and x["stdout"].startswith("Design document written: 2026-01-01-smoke-design.md\n")
                       for x in arm["regs"] if x["label"] == "check-design-document.sh")
                   and any(x["label"] == "check-design-document.sh" for x in arm["regs"])
                   and not [x for x in arm["regs"] if x["label"] != "check-design-document.sh" and reg_failure(x)]),
                  ("Write of code with that review pending is blocked by pre-implementation-gate.sh", write),
                  ("ls is allowed", not event_failures(ls) and not event_failures(ls_post))]
        for name, ok in checks:
            print(("OK:   " if ok else "FAIL: ") + name)
        return 0 if all(ok for _, ok in checks) else 1
    finally:
        if os.path.isdir(tree) and git("-C", repo_root, "worktree", "remove", "--force", tree, check=False) is None:
            print("warning: could not remove worktree %s; run git worktree prune" % tree, file=sys.stderr)
        shutil.rmtree(tmp, ignore_errors=True)


class Parser(argparse.ArgumentParser):
    def error(self, message):                     # 64, so usage errors never read as exit 2 (inconclusive)
        self.print_usage(sys.stderr)
        self.exit(64, "%s: error: %s\n" % (self.prog, message))


def main():
    ap = Parser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--self-check", action="store_true")
    ap.add_argument("--smoke", metavar="REV")
    ap.add_argument("--base")
    ap.add_argument("--cand")
    ap.add_argument("--pairs", type=int, default=30)
    ap.add_argument("--warmup", type=int, default=3)
    ap.add_argument("--out")
    args = ap.parse_args()
    if args.self_check:
        return self_check()
    if args.smoke:
        if git("rev-parse", "--verify", "--quiet", args.smoke + "^{commit}", check=False) is None:
            ap.error("unknown revision: %s" % args.smoke)
        return smoke(args.smoke)
    if not (args.base and args.cand) or args.pairs < 5 or args.warmup < 0:
        ap.error("--base and --cand are required (or --self-check / --smoke); --pairs >= 5, --warmup >= 0")
    for rev in (args.base, args.cand):
        if git("rev-parse", "--verify", "--quiet", rev + "^{commit}", check=False) is None:
            ap.error("unknown revision: %s" % rev)
    if args.out and (os.path.isdir(args.out) or not os.path.isdir(os.path.dirname(os.path.abspath(args.out)))):
        ap.error("--out must be a file path in an existing directory")   # fail before measuring, not after
    report, code = compare(args)
    report["exit"] = code
    if args.out:
        fd, tmp_out = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(args.out)), suffix=".tmp")
        with os.fdopen(fd, "w") as fh:            # O_EXCL: never opens a planted path
            json.dump(report, fh, indent=1, default=str)
        os.replace(tmp_out, args.out)             # never a truncated report
    summary = {k: report.get(k) for k in ("resolved", "structural", "payloads", "verdicts", "invalid", "exit")}
    summary["failed_attempts"] = [{k: a[k] for k in ("kind", "leg", "fails")} for a in report.get("attempts", []) if a["fails"]]
    print(json.dumps(summary, indent=1, default=str))
    return code


if __name__ == "__main__":
    sys.exit(main())
