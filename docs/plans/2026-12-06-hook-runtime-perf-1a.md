# Hook Runtime Performance, Part 1a — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use busdriver:subagent-driven-development (recommended) or busdriver:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete the 14 non-gate hook registrations the spec approves (Bash: 27 → 19 registrations per call; Stop sync hooks 2 → 0), and ship the benchmark and one-shot checks that prove the saving and that no gate changed.

**Architecture:** Two stdlib-Python tools:
- `scripts/bench-hooks.py` replays tool-call payloads through a revision's `hooks/hooks.json` exactly as Claude Code launches them.
- `scripts/ci/check-perf-1a.py` compares two committed revisions against the approved deletion list.

Then one mechanical deletion commit:
- edits `hooks.json`;
- removes the 13 scripts;
- moves their ECC `files[]` records to `rejected[]` (ADR 0062);
- regenerates `.gate-integrity.lock`.

Neither tool runs in CI. The spec makes the benchmark a measurement tool and the structural check a one-shot pre-merge check, so later parts can change wrappers and gates. Their built-in self-tests run as plan steps, and the output goes into the PR as evidence.

**Tech Stack:** Python ≥ 3.9 standard library, git worktrees.

**Spec:** `docs/specs/2026-12-06-hook-runtime-perf-design.md` (commit a3ae87d4, blueprint PASS FULL 3/3).

**Global Constraints:**
- **Allowlisted changes only.** No edit under `hooks/gate-scripts/`, to `run-with-flags.js`, `run-with-flags-shell.sh`, `scripts/lib/`, `scripts/ci/validate-hooks.js`, or any kept hook script. The only changed paths are `ALLOWED` and `ALLOWED_PREFIXES` in `scripts/ci/check-perf-1a.py`, plus the 13 deletions.
- **Python tools** use only the standard library and run as `python3 -I`. They strip inherited `GIT_*` variables and disable git hooks, global config, the excludes file and signing for their own git calls.
- **Where things run.**
  - On UM through `um-run`: the full suites (`npm test`, `scripts/ci/run-shell-tests.sh`).
  - On the Mac: focused checks, the benchmark and the smoke check, because they measure the macOS launch path.
  - The benchmark executes the selected revisions' hook code with the operator's account. That is the same code Claude Code runs on every tool call once this PR merges, and Tasks 4–5 run the structural check before any candidate benchmark.
- **Commits.** Conventional commits with a scope, ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Commit with `git -C /Volumes/Work/Projects/bd-perf commit …` (the pre-commit gate refuses an unresolvable `cd`).
- **Markers.** Never create a `.local` skip or marker file.
- **Evidence** goes to `docs/reviews/hook-runtime-perf-1a/evidence/` (gitignored, survives the session).

**Deviations from the spec (verified by the spec's iteration-6 arbiter):**
- **No `CLAUDE_SESSION_ID`.** The benchmark does not set it. With it set, the baseline's session-activity-tracker does git and file-append work a normal launch never does (`session-activity-tracker.js:563–572`), which would inflate the measured saving. `TMPDIR` is still private, so the baseline accumulator (named from `sha1(cwd)` when the variable is unset) stays inside the leg.
- **Release-note wording.** The "expected differences" use the corrected wording in Task 4 Step 3.
- **Plain-text stdout.** A PostToolUse hook may legitimately print plain text (check-design-document does for a design doc), but none of the benchmark payloads triggers one. The "empty or one JSON value" stdout rule therefore holds for every benchmark sample; the smoke check validates that output by content.

---

## File Structure

| Path | Action | Responsibility |
|---|---|---|
| `scripts/bench-hooks.py` | Create | Benchmark (`--base/--cand`), self-check (`--self-check`), live smoke check (`--smoke REV`) |
| `scripts/ci/check-perf-1a.py` | Create | One-shot structural check (`--base/--cand` revisions) and its seeded-mutation self-test (`--self-test`) |
| `hooks/hooks.json` | Modify | Remove exactly the 14 approved registration occurrences |
| 13 scripts in `scripts/hooks/` (list below) | Delete | The deleted hooks |
| `.upstream-sources.json` | Modify | 13 `files[]` entries → `rejected[]` |
| `.gate-integrity.lock` | Regenerate | Drop the deleted scripts |
| `hooks/README.md` | Modify | Remove 14 table rows; add "Removed in hook-runtime perf part 1a" with the expected differences |
| `skills/orchestrator/references/hooks-reference.md` | Modify | Drop quality-gate and auto-tmux-dev from the inherited-hooks line |

The 13 scripts:
- `auto-tmux-dev.js`, `check-console-log.js`, `design-quality-check.js`
- `doc-file-warning.js`, `governance-capture.js`, `post-bash-build-complete.js`
- `post-bash-command-log.js`, `post-edit-accumulator.js`, `pre-bash-git-push-reminder.js`
- `pre-bash-tmux-reminder.js`, `quality-gate.js`, `session-activity-tracker.js`, `stop-format-typecheck.js`

No test in `tests/` or `__tests__/` references a deleted hook (`git grep` at 618c7a84), so no test is removed.

---

### Task 1: Benchmark (`scripts/bench-hooks.py`)

**Files:** Create `scripts/bench-hooks.py`.

**Interfaces:**
- Produces: CLI `bench-hooks.py --self-check | --smoke REV | --base REV --cand REV [--pairs N] [--warmup N] [--out FILE]`.
- Exit codes: 0 pass, 1 fail, 2 inconclusive, 3 invalid run (a baseline sample, warm-ups included, failed validation). `--pairs` must be ≥ 5.
- The report JSON holds `resolved` (both SHAs), `structural` (Bash/Edit/Write/MultiEdit/Read registration counts and Stop sync count per leg), `payloads` (per payload: CPU medians, `cpu_saving_median_paired`, `expected_saving_median`, `cpu_saving_ci` for bash_ls/edit/write, `pre_wall_worse_ci`/`post_wall_worse_ci`, and p50/p95 per leg), `verdicts` (`[payload, metric, pass|fail|inconclusive]`), and every attempt with its failures.

- [ ] **Step 1: Create `scripts/bench-hooks.py`** with exactly this content. While this plan was written, it was run against 618c7a84 with these results:
  - self-check: 18/18 OK;
  - smoke: 5/5 OK;
  - a 5-pair A/A run: zero validation failures.

```python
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
FIXTURE_LINES = ["%04d %s" % (i, "a" * 74) for i in range(500)]   # 79 chars + newline
FIXTURE = "\n".join(FIXTURE_LINES) + "\n"
RUNNER_DIAG = re.compile(r"\[Hook\] (?:Script not found|run\(\) error|run-with-flags error|require\(\) failed|Path traversal rejected)|(?i: — failing (?:open|closed))|hook script missing|Cannot find module|Traceback \(most recent call last\)|command not found")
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
            x = {"reg": reg, "label": label(reg), "out": out, "err": err, "sync": not reg.get("async"),
                 "limit": float(reg.get("timeout") or DEFAULT_DEADLINE)}
            procs.append(x)
            x["start"] = time.monotonic() - t0
            try:
                with open(stdin_path, "rb") as stdin:
                    p = subprocess.Popen(argv_for(reg, root), stdin=stdin, stdout=out, stderr=err,
                                         cwd=cwd, env=env, start_new_session=True)
            except OSError as e:                  # e.g. a missing exec-form executable
                x.update(launch_error=str(e), rc=127, end=x["start"], cpu=0.0)
                continue
            x["p"], x["pid"] = p, p.pid           # keep the Popen alive: its __del__ would reap
            x["thread"] = threading.Thread(target=waiter, args=(x,), daemon=True)
            x["thread"].start()
        while any("thread" in x and x["thread"].is_alive() for x in procs):
            now = time.monotonic() - t0
            for x in procs:
                if "thread" in x and x["thread"].is_alive() and now - x["start"] > x["limit"] and not x.get("killed"):
                    try:
                        os.killpg(x["pid"], signal.SIGKILL)   # own session, so own group
                    except ProcessLookupError:
                        pass
                    x["killed"] = True
            time.sleep(0.001)
    finally:                                     # an interrupt must not orphan live hooks
        for x in procs:
            if "thread" in x and x["thread"].is_alive():
                try:
                    os.killpg(x["pid"], signal.SIGKILL)
                except ProcessLookupError:
                    pass
                x["thread"].join(5)
    for x in procs:
        if "end" in x and x["end"] - x["start"] > x["limit"]:
            x["killed"] = True                   # exited, but after its deadline
        x["out"].seek(0)
        x["stdout"] = x["out"].read().decode("utf-8", "replace")
        x["err"].seek(0)
        x["stderr"] = x["err"].read().decode("utf-8", "replace")
        x["out"].close()
        x["err"].close()
    sync = [x for x in procs if x["sync"]]
    last = max(sync, key=lambda x: x["end"]) if sync else None
    return {"wall": last["end"] if last else 0.0, "last_sync": last["label"] if last else None,
            "cpu": sum(x["cpu"] for x in procs), "regs": procs}


def blocks(value):
    if not isinstance(value, dict):
        return False
    hso = value.get("hookSpecificOutput")
    hso = hso if isinstance(hso, dict) else {}
    return value.get("decision") == "block" or hso.get("permissionDecision") == "deny" or value.get("continue") is False


def reg_failure(x):
    if x.get("launch_error"):
        return "launch error: " + x["launch_error"]
    if x.get("killed"):
        return "deadline"
    if x["rc"] != 0:
        return "exit %d" % x["rc"]
    out = x["stdout"].strip()
    if out:
        try:
            value = json.loads(out)
        except ValueError:
            return "unparseable stdout"
        if blocks(value):
            return "block/deny decision"
    m = RUNNER_DIAG.search(x["stderr"])
    if m:
        return "runner diagnostic: " + m.group(0)
    return None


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


def observations(leg):
    rows = []
    for d, _, files in os.walk(os.path.join(leg["priv"], "homunculus")):
        if "observations.jsonl" in files:
            with open(os.path.join(d, "observations.jsonl")) as fh:
                for line in fh:
                    try:
                        rows.append(json.loads(line))
                    except ValueError:
                        rows.append({})
    return rows


def recorded(rows, before, event, tool, sid):
    """Exactly one new observation, and it is this call's (not a parse-error row)."""
    new = rows[before:]
    return len(new) == 1 and new[0].get("event") == event and new[0].get("tool") == tool and new[0].get("session") == sid


def one_call(kind, leg, n):
    """PreToolUse then PostToolUse for one tool call, with its validation."""
    sid, tid = "bench-%s-%s-%d" % (RUN, leg["name"], n), "toolu_bench_%s_%s_%d" % (RUN, leg["name"], n)
    tool, pre, post = payload_for(kind, leg, sid, tid)
    fails = []
    scratch = tempfile.mkdtemp(dir=leg["priv"])
    obs0 = len(observations(leg))
    e_pre = run_event(registrations(leg["root"], "PreToolUse", tool), leg["root"], pre, leg["env"], leg["repo"], scratch)
    fails += event_failures(e_pre)
    if not recorded(observations(leg), obs0, "tool_start", tool, sid):
        fails.append("observe.sh did not record the PreToolUse")
    if tool == "Bash":
        try:
            with open(snapshot_path(sid, tid)) as fh:
                roots = json.load(fh)["roots"]
            if not any(os.path.realpath(r["root"]) == leg["repo"] and r["files"] is not None for r in roots):
                fails.append("design snapshot has no compared record for the scratch root")
        except (OSError, ValueError, KeyError, TypeError):
            fails.append("design snapshot missing after PreToolUse")
    if kind.startswith("read_"):
        advised = False
        for x in e_pre["regs"]:
            if x["label"] == "pre-read-size-advisory.js" and x["stdout"].strip():
                try:
                    hso = json.loads(x["stdout"]).get("hookSpecificOutput") or {}
                except (ValueError, AttributeError):
                    continue
                advised = isinstance(hso, dict) and "Narrow with offset/limit" in str(hso.get("additionalContext", ""))
        if advised != (kind == "read_whole"):
            fails.append("read advisory %s" % ("missing" if kind == "read_whole" else "unexpected"))
    e_post = run_event(registrations(leg["root"], "PostToolUse", tool), leg["root"], post, leg["env"], leg["repo"], scratch)
    fails += event_failures(e_post)
    if not recorded(observations(leg), obs0 + 1, "tool_complete", tool, sid):
        fails.append("observe.sh did not record the PostToolUse")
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
        legs = {n: make_leg(tmp, n, trees[n]) for n in trees}
        report["env"] = {n: legs[n]["env"] for n in legs}
        report["resolved"] = {n: git("-C", trees[n], "rev-parse", "HEAD") for n in trees}
        report["structural"] = {n: dict({t.lower() + "_registrations": len(registrations(trees[n], "PreToolUse", t)) + len(registrations(trees[n], "PostToolUse", t))
                                         for t in ("Bash", "Edit", "Write", "MultiEdit", "Read")},
                                        stop_sync=sum(1 for r in registrations(trees[n], "Stop") if not r.get("async")))
                                for n in trees}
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
            if timeout:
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
        checks = [
            ("CPU-bound child moves CPU", 0.15 <= cpu["cpu"] - noop["cpu"] <= 0.25),
            ("sleep moves wall", sleep["wall"] - noop["wall"] >= 0.18),
            ("sleep does not move CPU", sleep["cpu"] - noop["cpu"] < 0.02),
            ("waited grandchild CPU counted", grand["cpu"] - noop["cpu"] >= 0.15),
            ("orphan holding stdout does not stall", orphan["elapsed"] < 2.0),
            ("clean registration passes", not event_failures(noop)),
        ]
        for name, cmd, timeout in (("exit-0 deny", "echo '{\"decision\":\"block\"}'", None),
                                   ("PreToolUse deny", "echo '{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\"}}'", None),
                                   ("truncated JSON", "printf '{\"decision\":'", None),
                                   ("missing script", "node /nonexistent/bench-missing.js", None),
                                   ("wrapper failing OPEN", "echo 'gateguard — failing OPEN' >&2", None),
                                   ("runner's script-not-found", "echo '[Hook] Script not found for x: y' >&2; echo '{}'", None),
                                   ("runner's unhandled error", "echo '[Hook] run-with-flags error: boom' >&2", None),
                                   ("non-object hookSpecificOutput", "echo '{\"hookSpecificOutput\":[],\"decision\":\"block\"}'", None),
                                   ("missing executable", "/nonexistent/bench-missing-binary", None),
                                   ("non-zero exit", "exit 3", None),
                                   ("hang past deadline", "sleep 30", 1)):
            checks.append((name + " fails validation", bool(event_failures(one(cmd, timeout)))))
        big = one("sleep 30", 1, payload={"hook_event_name": "PreToolUse", "pad": "x" * 400000})
        checks.append(("deadline holds with a 400 KB payload", bool(event_failures(big)) and big["elapsed"] < 5))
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
            """gate blocked with its intended reason, and every other registration ran cleanly."""
            hit = False
            for x in ev["regs"]:
                if x["label"] != gate:
                    if reg_failure(x):
                        return False
                    continue
                try:
                    v = json.loads(x["stdout"].strip() or "null")
                except ValueError:
                    return False
                hit = (x.get("rc") == 0 and not x.get("killed") and blocks(v)
                       and all(t in str(v.get("reason", "")) for t in text))
            return hit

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
                   any(x["label"] == "check-design-document.sh" and x["rc"] == 0 and "Design document written: 2026-01-01-smoke-design.md" in x["stdout"] for x in arm["regs"])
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


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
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
        return smoke(args.smoke)
    if not (args.base and args.cand) or args.pairs < 5 or args.warmup < 0:
        ap.error("--base and --cand are required (or --self-check / --smoke); --pairs >= 5, --warmup >= 0")
    if args.out and not os.path.isdir(os.path.dirname(os.path.abspath(args.out))):
        ap.error("--out directory does not exist")   # fail before measuring, not after
    report, code = compare(args)
    report["exit"] = code
    if args.out:
        fd, tmp_out = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(args.out)), suffix=".tmp")
        with os.fdopen(fd, "w") as fh:            # O_EXCL: never opens a planted path
            json.dump(report, fh, indent=1, default=str)
        os.replace(tmp_out, args.out)             # never a truncated report
    print(json.dumps({k: report.get(k) for k in ("resolved", "structural", "payloads", "verdicts", "invalid", "exit")}, indent=1, default=str))
    return code


if __name__ == "__main__":
    sys.exit(main())
```

- [ ] **Step 2: Self-check passes, and fails when it should.** `mkdir -p docs/reviews/hook-runtime-perf-1a/evidence`, then:
  - Run `set -o pipefail; python3 -I scripts/bench-hooks.py --self-check | tee docs/reviews/hook-runtime-perf-1a/evidence/bench-self-check.txt`. Expected: 18 `OK:` lines, exit 0.
  - Temporarily change `CPU_LOOP`'s `0.2` to `0.02` and rerun. Expected: `FAIL: CPU-bound child moves CPU`, exit 1. Then restore `0.2`.

- [ ] **Step 3: Commit**

```bash
git -C /Volumes/Work/Projects/bd-perf add scripts/bench-hooks.py
git -C /Volumes/Work/Projects/bd-perf commit -m "perf(hooks): add a tool-call hook benchmark with self-check and smoke modes" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git -C /Volumes/Work/Projects/bd-perf rev-parse HEAD > docs/reviews/hook-runtime-perf-1a/evidence/task1.sha
```

### Task 2: Structural check (`scripts/ci/check-perf-1a.py`)

**Files:** Create `scripts/ci/check-perf-1a.py`.

**Interfaces:**
- Produces: CLI `check-perf-1a.py --self-test | --base REV --cand REV [--repo DIR]` (exit 0 pass, 1 problems).
- It compares committed trees (`git ls-tree`: path, mode, blob), so untracked files and a linked worktree's `.git` file never count.
- Module-level names Task 4 imports to apply the deletion:
  - `APPROVED`: 14 `(event, script)` pairs;
  - `DELETED`: 13 sorted paths;
  - `expected_candidate(hooks_json) -> (new_json, removed)`.

- [ ] **Step 1: Create `scripts/ci/check-perf-1a.py`** with exactly this content. While this plan was written: self-test 13/13 OK, and against 618c7a84 its base roster matched `APPROVED` exactly.

```python
#!/usr/bin/env python3
"""Pre-merge structural check for hook-runtime perf part 1a (one-shot; not wired into CI).

  python3 -I scripts/ci/check-perf-1a.py --base 618c7a84 --cand HEAD [--repo DIR]
  python3 -I scripts/ci/check-perf-1a.py --self-test       # seeded mutations must fail

Compares two committed revisions (tracked files, modes and contents), so untracked
files, caches and a linked worktree's .git file never count.
Spec: docs/specs/2026-12-06-hook-runtime-perf-design.md, "Quality bar" items 1-2 and bookkeeping.
"""
import argparse, copy, json, os, re, shutil, subprocess, sys, tempfile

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
ALLOWED = {"hooks/hooks.json", "hooks/README.md", "skills/orchestrator/references/hooks-reference.md",
           ".upstream-sources.json", ".gate-integrity.lock",
           "scripts/bench-hooks.py", "scripts/ci/check-perf-1a.py"}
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
            out[path.decode()] = (mode.decode(), blob.decode())
    return out


def load(repo, rev, rel):
    return json.loads(git(repo, "show", "%s:%s" % (rev, rel)))


def contained_rows(h):
    return [(ev, g.get("matcher"), json.dumps(x, sort_keys=True))
            for ev, gs in h["hooks"].items() for g in gs for x in g["hooks"]
            if CONTAINED in x.get("command", "")]


def expected_candidate(h):
    h = copy.deepcopy(h)
    removed = []
    for ev, gs in h["hooks"].items():
        for g in gs:
            keep = []
            for x in g["hooks"]:
                hit = [s for e, s in APPROVED if e == ev and s in x.get("command", "")]
                (removed.append((ev, hit[0])) if hit else keep.append(x))
            g["hooks"] = keep
        h["hooks"][ev] = [g for g in gs if g["hooks"]]
    return h, removed


def check(repo, base, cand):
    errs = []
    hb, hc = load(repo, base, "hooks/hooks.json"), load(repo, cand, "hooks/hooks.json")
    if contained_rows(hb) != contained_rows(hc):
        errs.append("contained registrations differ between base and candidate")
    want, removed = expected_candidate(hb)
    if sorted(removed) != sorted(APPROVED):
        errs.append("base roster does not hold exactly the approved occurrences: %s" % sorted(set(removed) ^ set(APPROVED)))
    if want != hc:
        errs.append("candidate hooks.json is not base minus exactly the approved occurrences")
    tb, tc = tree(repo, base), tree(repo, cand)
    for rel in sorted(set(tb) | set(tc)):
        if tb.get(rel) == tc.get(rel):
            continue
        if rel in DELETED and rel in tb and rel not in tc:
            continue
        if rel in ALLOWED or rel.startswith(ALLOWED_PREFIXES):
            continue
        errs.append("change outside the allowlist (content or mode): " + rel)
    for rel in DELETED:
        if rel not in tb:
            errs.append("approved file missing from base: " + rel)
        if rel in tc:
            errs.append("deleted file still present: " + rel)
    def lock(rev):
        return [l for l in git(repo, "show", rev + ":.gate-integrity.lock").decode().splitlines()
                if l.strip() and not l.startswith("#")]
    if lock(cand) != [l for l in lock(base) if l.split(None, 1)[1].strip() not in DELETED]:
        errs.append(".gate-integrity.lock is not the base lock minus exactly the deleted files")
    ub, uc = load(repo, base, ".upstream-sources.json"), load(repo, cand, ".upstream-sources.json")
    if {k: v for k, v in ub.items() if k not in ("files", "rejected")} != {k: v for k, v in uc.items() if k not in ("files", "rejected")}:
        errs.append(".upstream-sources.json changed outside files[] and rejected[]")
    keys = sorted((f.get("source"), f.get("upstream_path")) for f in ub["files"] if f["path"] in DELETED)
    if uc["files"] != [f for f in ub["files"] if f["path"] not in DELETED]:
        errs.append("files[] is not base minus exactly the deleted paths")
    if any((f.get("source"), f.get("upstream_path")) in keys for f in uc["files"]):
        errs.append("files[] still maps a deleted upstream path")
    old = ub.get("rejected", [])
    if uc.get("rejected", [])[:len(old)] != old:
        errs.append("existing rejected[] entries changed")
    new = uc.get("rejected", [])[len(old):]
    if sorted((r.get("source"), r.get("upstream_path")) for r in new) != keys:
        errs.append("new rejected[] entries are not exactly the deleted upstream paths")
    if not all(r.get("reason") and re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(r.get("date", ""))) for r in new):
        errs.append("a new rejected[] entry lacks a reason or a YYYY-MM-DD date")
    return errs


# -- self-test ----------------------------------------------------------------

def _write(root, rel, text, mode=0o644):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as fh:
        fh.write(text)
    os.chmod(p, mode)


def _fixture(root):
    gate = {"type": "command", "command": "${CLAUDE_PLUGIN_ROOT}/" + CONTAINED,
            "args": ["closed", "/bin/bash", "sanitized-gate.sh", "careful-guard.sh"], "timeout": 10}
    hooks = {"PreToolUse": [{"matcher": "Bash", "hooks": [gate]}], "PostToolUse": [], "Stop": []}
    for ev, s in APPROVED:
        hooks[ev].append({"matcher": "*", "hooks": [{"type": "command", "command": 'node "' + s + '"'}]})
    hooks["Stop"].append({"matcher": "*", "hooks": [{"type": "command", "command": "node scripts/hooks/session-end.js", "async": True}]})
    _write(root, "hooks/hooks.json", json.dumps({"hooks": hooks}, indent=1))
    _write(root, CONTAINED, "#!/bin/bash\n", 0o755)
    for s in DELETED + ["scripts/hooks/session-end.js", "scripts/lib/hook-flags.js"]:
        _write(root, s, "// " + s + "\n")
    _write(root, ".claude/busdriver.json", "{}\n")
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
        _fixture(tmp)
        git(tmp, "add", "-A")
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
            os.chmod(os.path.join(tmp, CONTAINED), 0o644)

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
            ("deleted file left in lock", lambda: _write(tmp, ".gate-integrity.lock", "%s  %s\n" % ("0" * 64, DELETED[0]))),
            ("lock emptied", lambda: _write(tmp, ".gate-integrity.lock", "")),
            ("upstream coordinates changed", lambda: edit_json(".upstream-sources.json", lambda u: u.__setitem__("upstreams", {"ecc": "other"}))),
        ]
        results = [("correct candidate passes", check(tmp, base, good) == [])]
        for name, fn in mutations:
            git(tmp, "reset", "-q", "--hard", good)
            fn()
            git(tmp, "add", "-A")
            git(tmp, "commit", "-q", "-m", name)
            results.append((name + " fails", bool(check(tmp, base, "HEAD"))))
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
```

- [ ] **Step 2: Self-test passes, and fails when it should.**
  - Run `set -o pipefail; python3 -I scripts/ci/check-perf-1a.py --self-test | tee docs/reviews/hook-runtime-perf-1a/evidence/check-self-test.txt`. Expected: 13 `OK:`, exit 0.
  - Temporarily delete the `if want != hc:` block and rerun. Expected: `FAIL: extra row removed fails`, exit 1. Then restore it.

- [ ] **Step 3: Commit**

```bash
git -C /Volumes/Work/Projects/bd-perf add scripts/ci/check-perf-1a.py
git -C /Volumes/Work/Projects/bd-perf commit -m "test(hooks): add the one-shot part-1a structural check with seeded mutations" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git -C /Volumes/Work/Projects/bd-perf rev-parse HEAD > docs/reviews/hook-runtime-perf-1a/evidence/task2.sha
```

### Task 3: Baseline sanity runs (no commit)

- [ ] **Step 1:** Run `npm ci`. bd-perf has no node_modules, and `npm run validate` needs markdown-it.

- [ ] **Step 2: A/A run on the baseline** (both legs 618c7a84), from the repo root:
  - Run: `python3 -I scripts/bench-hooks.py --base 618c7a84 --cand 618c7a84 --out docs/reviews/hook-runtime-perf-1a/evidence/aa.json`
  - Expected: `"invalid": null`, and no attempt (warm-ups included) has a non-empty `fails` list.
  - The exit code is not the verdict here. An A/A run has no CPU saving, so its `cpu` verdicts read `fail`; read the `verdicts` list instead.
  - If any `pre_wall`/`post_wall` verdict is `fail` (an interval wholly above 5 ms on identical code), the machine is too noisy for the margin. Stop and report rather than tune it.

- [ ] **Step 3: Smoke check on the baseline**
  - Run: `set -o pipefail; python3 -I scripts/bench-hooks.py --smoke 618c7a84 | tee docs/reviews/hook-runtime-perf-1a/evidence/smoke-base.txt`
  - Expected: 5 `OK:` lines, exit 0.

### Task 4: Delete the approved registrations

**Files:** `hooks/hooks.json`, the 13 scripts, `.upstream-sources.json`, `.gate-integrity.lock`, `hooks/README.md`, `skills/orchestrator/references/hooks-reference.md`.

**Interfaces:** Consumes `expected_candidate`, `APPROVED` and `DELETED` from Task 2.

- [ ] **Step 0: Commit this plan** if it is not committed yet (`git -C /Volumes/Work/Projects/bd-perf add docs/plans/2026-12-06-hook-runtime-perf-1a.md` and commit it through litmus as `docs(plan): hook runtime performance part 1a`), so the clean-tree precondition below can hold.

- [ ] **Step 1: Apply the roster and bookkeeping edit** from the repo root (`/Volumes/Work/Projects/bd-perf`).
  - Precondition: `git status --porcelain` prints nothing.
  - Everything is validated before anything is written, each file is replaced atomically, and the shell stops at the first failure.

```bash
set -euo pipefail
st="$(git status --porcelain)"    # set -e stops here if git status itself fails
test -z "$st"
python3 -I - <<'EOF'
import importlib.util, json, os, tempfile
spec = importlib.util.spec_from_file_location("chk", "scripts/ci/check-perf-1a.py")
chk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chk)
with open("hooks/hooks.json") as fh:
    hooks = json.load(fh)
with open(".upstream-sources.json") as fh:
    ups = json.load(fh)
new, removed = chk.expected_candidate(hooks)
assert sorted(removed) == sorted(chk.APPROVED), removed
gone = [f for f in ups["files"] if f["path"] in chk.DELETED]
assert sorted(f["path"] for f in gone) == chk.DELETED, [f["path"] for f in gone]
ups["files"] = [f for f in ups["files"] if f["path"] not in chk.DELETED]
ups["rejected"] += [{"source": f["source"], "upstream_path": f["upstream_path"],
                     "reason": "hook-runtime perf part 1a: non-gate registration deleted (docs/specs/2026-12-06-hook-runtime-perf-design.md)",
                     "date": "2026-12-06"} for f in gone]
for path, text in (("hooks/hooks.json", json.dumps(new, indent=2, ensure_ascii=False) + "\n"),
                   (".upstream-sources.json", json.dumps(ups, indent=2) + "\n")):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".perf-1a-")   # fresh O_EXCL file, no symlink follow
    with os.fdopen(fd, "w") as fh:
        fh.write(text)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
EOF
git rm -q scripts/hooks/auto-tmux-dev.js scripts/hooks/check-console-log.js scripts/hooks/design-quality-check.js \
  scripts/hooks/doc-file-warning.js scripts/hooks/governance-capture.js scripts/hooks/post-bash-build-complete.js \
  scripts/hooks/post-bash-command-log.js scripts/hooks/post-edit-accumulator.js scripts/hooks/pre-bash-git-push-reminder.js \
  scripts/hooks/pre-bash-tmux-reminder.js scripts/hooks/quality-gate.js scripts/hooks/session-activity-tracker.js \
  scripts/hooks/stop-format-typecheck.js
./scripts/gate-integrity.sh --update
```

If the precondition fails, stop: nothing was changed, and the pending edits are someone else's to resolve. If a line **after** the precondition fails, restore exactly the paths this step touches, then retry:
`git checkout HEAD -- hooks/hooks.json .upstream-sources.json .gate-integrity.lock scripts/hooks/auto-tmux-dev.js scripts/hooks/check-console-log.js scripts/hooks/design-quality-check.js scripts/hooks/doc-file-warning.js scripts/hooks/governance-capture.js scripts/hooks/post-bash-build-complete.js scripts/hooks/post-bash-command-log.js scripts/hooks/post-edit-accumulator.js scripts/hooks/pre-bash-git-push-reminder.js scripts/hooks/pre-bash-tmux-reminder.js scripts/hooks/quality-gate.js scripts/hooks/session-activity-tracker.js scripts/hooks/stop-format-typecheck.js && rm -f hooks/.perf-1a-* .perf-1a-*`

Both JSON files round-trip byte-identically through `json.dumps(..., indent=2)` at 618c7a84, so `git diff` shows only the removals and the 13 new `rejected[]` objects.

- [ ] **Step 2: Remove the 14 rows from `hooks/README.md`'s table.** These are the rows whose Script cell is one of the 13 deleted file names; governance-capture.js has two rows. Leave every other row.

- [ ] **Step 3: Append the release notes to `hooks/README.md`.** First check each sentence below against the script at 618c7a84 (`git show 618c7a84:scripts/hooks/<name>.js`). Then append this section:

```markdown
## Removed in hook-runtime perf part 1a

Fourteen non-gate registrations were deleted to cut the per-call cost. A Bash call now launches 19 registrations instead of 27, and no Stop hook runs synchronously. No gate changed. Spec: `docs/specs/2026-12-06-hook-runtime-perf-design.md`.

What an operator can notice:

- **pre-bash-tmux-reminder** (strict profile only): the two reminder lines "[Hook] Consider running in tmux for session persistence" and "[Hook] tmux new -s dev  |  tmux attach -t dev". They appeared outside tmux on non-Windows, before a command containing npm, pnpm or bun install/test, any `yarn ` command, cargo build, make, docker, pytest, vitest or playwright.
- **pre-bash-git-push-reminder** (strict profile only): the reminder before `git push`.
- **auto-tmux-dev**: none. It never emitted `updatedInput`, so it never changed a command.
- **governance-capture**: with `ECC_GOVERNANCE_CAPTURE=1`, the `[governance] {...}` stderr line. It never wrote the governance_events table.
- **session-activity-tracker**: rows in `~/.claude/metrics/tool-usage.jsonl`. It wrote them only when `ECC_SESSION_ID` or `CLAUDE_SESSION_ID` was set in the hook's environment, and nothing in busdriver reads that file.
- **post-bash-command-log**: none. As registered, it wrote neither log.
- **stop-format-typecheck + post-edit-accumulator**: at Stop, the batch formatter `--write` on JS/TS files edited this turn, and `tsc --noEmit` errors on stderr. Edit of JS/TS is still formatted at once by post-edit-format. Write and MultiEdit of JS/TS are no longer formatted, and nothing typechecks at Stop.
- **quality-gate**: depends on two settings.
  - Default: check-only runs whose output printed only with `ECC_QUALITY_GATE_STRICT=true`.
  - With `ECC_QUALITY_GATE_FIX=true`: `--write` on .json/.md (Biome or Prettier) and Prettier `--write` on JS/TS, after Edit, Write or MultiEdit; also `gofmt -w` (go-post-edit still does this) and ruff format on .py.
  - With strict on and fix off: `gofmt -l`, with its "[QualityGate] gofmt check failed for <path>" (or "[QualityGate] gofmt failed for <path>") stderr warning.
- **doc-file-warning**: the `additionalContext` warning on Write of ad-hoc doc names (NOTES, TODO, SCRATCH…).
- **design-quality-check**: the stderr hint after frontend edits.
- **check-console-log**: the Stop-time warning for console.log in tracked .js/.jsx/.ts/.tsx files that differ from HEAD. It skipped tests, config, scripts/, __tests__/ and __mocks__/. post-edit-console-warn still warns after Edit; after Write or MultiEdit nothing warns.
- **post-bash-build-complete**: the stderr notice after build commands.

The ECC upstream paths are recorded in `.upstream-sources.json` `rejected[]` (ADR 0062). The upstream sync still reports each one as a new candidate; that record is the answer to it.
```

If a sentence disagrees with the script, fix the sentence, not the script.

- [ ] **Step 4: Edit `skills/orchestrator/references/hooks-reference.md` line 19.**
  - From: `Inherited hooks (ECC upstream): quality-gate, cost-tracker, session persistence, post-edit format (JS/TS), block-no-verify, auto-tmux-dev, config-protection, mcp-health-check, observe.sh.`
  - To: `Inherited hooks (ECC upstream): cost-tracker, session persistence, post-edit format (JS/TS), block-no-verify, config-protection, mcp-health-check, observe.sh.`

- [ ] **Step 5: Focused checks** (Mac):

```bash
./scripts/gate-integrity.sh --check
npm run validate
bash tests/test-upstream-manifest.sh
```

Expected: `--check` clean, validate green, manifest invariants pass.

- [ ] **Step 6: Commit.** The commit body is the release-note record. Write `docs/reviews/hook-runtime-perf-1a/evidence/delete-msg.txt`:

```text
perf(hooks): delete 14 non-gate hook registrations (part 1a)

A Bash call now launches 19 hook registrations instead of 27, and Stop
no longer waits on any hook. No gate's launch path or logic changed.
Removed: auto-tmux-dev, pre-bash-tmux-reminder, pre-bash-git-push-reminder,
doc-file-warning, governance-capture (Pre and Post), post-bash-build-complete,
quality-gate, post-edit-accumulator, design-quality-check,
session-activity-tracker, post-bash-command-log, check-console-log,
stop-format-typecheck. Expected differences: hooks/README.md,
"Removed in hook-runtime perf part 1a". ECC paths moved to rejected[]
(ADR 0062).

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
```

Then:

```bash
git -C /Volumes/Work/Projects/bd-perf add -A hooks/hooks.json hooks/README.md skills/orchestrator/references/hooks-reference.md .upstream-sources.json .gate-integrity.lock scripts/hooks
git -C /Volumes/Work/Projects/bd-perf commit -F docs/reviews/hook-runtime-perf-1a/evidence/delete-msg.txt
```

- [ ] **Step 7: Structural check of the committed candidate.** It uses the checker as committed in Task 2, so the commit it certifies cannot have changed it.
  - Pin the candidate first: `git -C /Volumes/Work/Projects/bd-perf rev-parse HEAD > docs/reviews/hook-runtime-perf-1a/evidence/cand.sha`. From here on, this step and every step of Task 5 name the candidate by that SHA, never by HEAD, so a commit landing mid-run cannot be measured or smoke-tested without the structural check.
  - Run: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/task2.sha)":scripts/ci/check-perf-1a.py | python3 -I - --base 618c7a84 --cand "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" | tee docs/reviews/hook-runtime-perf-1a/evidence/check-perf-1a.txt`
  - Also run the checker as committed in the candidate, so a checker fix landed after Task 2 is applied too: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)":scripts/ci/check-perf-1a.py | python3 -I - --base 618c7a84 --cand "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" | tee docs/reviews/hook-runtime-perf-1a/evidence/check-perf-1a-cand.txt`
  - Expected: `PASS` from both.
  - On a FAIL: fix the named path, amend this unpushed commit, and rerun.

### Task 5: Full verification and measurement

- [ ] **Step 1: Full suites on UM**
  - Run: `um-run test -- bash -lc 'npm ci || exit 1; rc=0; npm run validate || rc=1; npm test || rc=1; bash scripts/ci/run-shell-tests.sh || rc=1; exit $rc'`. Each suite runs whatever the others do.
  - Expected: evidence JSON with `verified: true`, `cleanup_confirmed: true` and exit 0. Save it as `docs/reviews/hook-runtime-perf-1a/evidence/um.json`.
  - If the only failures need a git checkout (UM's snapshot is not one), rerun each such test file locally, not its directory, and record both results. The UM exit then stays non-zero, and the PR's own CI, which runs every suite on a real checkout, is the deciding evidence for those files.

- [ ] **Step 2: Smoke check on the candidate**
  - Run: `set -o pipefail; git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)":scripts/bench-hooks.py | python3 -I - --smoke "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" | tee docs/reviews/hook-runtime-perf-1a/evidence/smoke-cand.txt`. Steps 2 and 3 run the harness as committed in the pinned candidate, never the working tree, so the evidence names the harness that produced it.
  - Expected: 5 `OK:`, exit 0.

- [ ] **Step 3: Comparison run**
  - Run: `git show "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)":scripts/bench-hooks.py | python3 -I - --base 618c7a84 --cand "$(cat docs/reviews/hook-runtime-perf-1a/evidence/cand.sha)" --out docs/reviews/hook-runtime-perf-1a/evidence/ab.json`
  - Expected:
    - `structural` base → cand: Bash 27 → 19, Edit 16 → 10, Write 15 → 8, MultiEdit 14 → 8, Read 4 → 3;
    - `stop_sync` 2 → 0;
    - `"invalid": null`;
    - exit 0.
  - Exit 2 (inconclusive): rerun once with `--pairs 60 --out docs/reviews/hook-runtime-perf-1a/evidence/ab-60.json`, keeping the 30-pair report. A second exit 2 is a fail. The deciding report is the last one run.
  - Exit 1, or a fail after the rerun: report with the per-payload intervals. Do not widen `WALL_MARGIN` or drop a payload.

### Task 6: Pull request

- [ ] **Step 1: File the issue and open the PR.** File the GitHub issue "perf(hooks): part 1a — delete non-gate hook registrations", linking the spec. Then push `perf/hook-runtime` and open the PR through the normal pre-PR litmus gate. The PR body holds:
  - the release-note section;
  - from the deciding report, per payload:
    - CPU median, base → cand;
    - `cpu_saving_median_paired` and `expected_saving_median`;
    - `cpu_saving_ci` for bash_ls, edit and write;
    - `pre_wall_worse_ci` and `post_wall_worse_ci`;
    - sync-wall p50/p95;
    - the `verdicts` list;
  - when Task 5 reran, the 30-pair report's verdicts too;
  - the A/A summary from `aa.json`;
  - both smoke outputs and both self-test outputs;
  - the `check-perf-1a.py` PASS;
  - the UM evidence;
  - `Fixes #<issue>`.

- [ ] **Step 2: Grind, verify the head, then merge.**
  - Run `/pr-grind --no-merge` to green.
  - Compare the PR head SHA with `resolved.cand` in the deciding report.
  - If they differ, rerun these on the new head and update the PR body:
    - Task 4 Step 7, with the checker taken from the Task 2 commit (`task2.sha`);
    - Task 5 Steps 1–3;
    - and, if `scripts/bench-hooks.py` changed, Task 1 Step 2 and Task 3 Steps 2–3 too, so every piece of evidence comes from one harness version.
  - Merge that exact head, never a later one: `gh pr merge <PR> --squash --match-head-commit <resolved.cand>`. The pre-merge gate requires the clean marker that `/pr-grind --no-merge` wrote for that same head. If the grind pushed a fix, that fix is the new head: rerun the evidence above on it first.
  - If the PR has fallen behind main, rebase onto `origin/main` and rerun every step above. Pass `--base $(git merge-base HEAD origin/main)` to Task 4 Step 7 and Task 5 Step 3, and rerun Task 3 Steps 2–3 with that merge base in place of 618c7a84, so the A/A and smoke controls come from the same baseline as the A/B run. The checker still proves that base holds exactly the 14 approved occurrences.

- [ ] **Step 3: File the follow-up issues the spec lists:**
  - parts 1b, 1c, 1d and 2;
  - `onFailure: "block"`;
  - the mcp-health-check failure-handler fix;
  - the kept non-gate hook optimizations;
  - the comment cleanup in kept files;
  - a blueprint-review issue to strip stale PASS markers when a passed doc re-enters review.

<!-- design-review-coverage: DEGRADED 2/3 reviewer_3=runtime-failed -->

<!-- design-reviewed: PENDING -->
