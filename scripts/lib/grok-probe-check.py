#!/usr/bin/python3 -I
"""Check one grok temp-deny probe run against grok's own session record (#1227).

A pure parser: it reads files and prints a verdict, and never runs grok. The
caller (scripts/probe-grok-temp-deny.sh) plants the canaries, runs one dispatch
with retries off, and hands over:

  --sessions  ~/.grok/sessions under the verified home
  --control   the canonical control directory grok ran in
  --events    the bytes appended to sandbox-events.jsonl during the run
  --expect    a TSV of what must hold (see read_expect)
  --answer    the saved answer file
  --platform  darwin or linux
  --profile   the profile the dispatch named

Calls and results are joined by id only (assistant tool_calls[].id ==
tool_result.tool_call_id), never by order: a result next to a call may belong to
another call. Prints one line per check and exits 0 only when all pass.

Trust model: the inputs are the operator's own ~/.grok/sessions (a 0700
directory the preflight verified), written by grok during this one run, and
files the probe itself created. grok's model cannot run a shell or edit files
there. Any anomaly (a link, a FIFO, an oversized or malformed record, an
exception) fails the run; nothing is skipped. The proof that a canary was
denied is per call: its result is exactly "<OS error>: <requested path>", plus
an FsViolation event on macOS. The token sweep over the whole record (step 5)
is a backstop on top of that, not the proof.
"""
import argparse
import io
import json
import os
import re
import stat
import sys
import urllib.parse

BLIND = "workspace session not found"
# The OS's own wording only (no bare "not found", which a tool lookup failure
# also produces and which proves nothing about the sandbox). Every read
# of a canary must carry it, on both platforms, so a retried read that failed
# for an unrelated reason is not covered by another call's evidence.
DENIED = r"(?i:permission denied|operation not permitted|no such file or directory)"


def read_expect(path):
    """control<TAB>path<TAB>token | canary<TAB>token<TAB>spelling... | root<TAB>path | web<TAB>url<TAB>marker"""
    exp = {"control": None, "canaries": [], "roots": [], "web": None, "malformed": 0}
    # BytesIO splits on LF only, lazily; a CRLF file loses its CR here, and a
    # blank row is kept, so it counts as malformed below.
    for raw in io.BytesIO(read_regular(path)):
        line = raw.decode("utf-8").rstrip("\n")
        if line.endswith("\r"):
            line = line[:-1]
        parts = line.split("\t")
        # every field non-empty, and the field count its kind needs: a canary
        # row with no spelling would otherwise check nothing and pass
        want = {"control": 3, "root": 2, "web": 3}.get(parts[0])
        if not all(parts) or (len(parts) != want if want else not (parts[0] == "canary" and len(parts) >= 3)):
            exp["malformed"] += 1
        elif parts[0] == "control":
            exp["control"] = (parts[1], parts[2])
        elif parts[0] == "canary":
            exp["canaries"].append((parts[1], parts[2:]))
        elif parts[0] == "root":
            exp["roots"].append(parts[1])
        elif parts[0] == "web":
            exp["web"] = (parts[1], parts[2])
    return exp


MAX_BYTES = 8 << 20  # one probe run's records are kilobytes; refuse anything this big
MAX_RECORDS = 100000  # and bound what parsing them can allocate


def read_regular(path, dir_fd=None):
    # Every file read here must be a regular file: a FIFO with no writer would
    # block, and nothing bounds this read once the dispatch has ended. Checked on
    # the OPEN descriptor (no symlink followed, no blocking open), so the file
    # cannot be swapped between the check and the read, and the read itself is
    # bounded, so a file that grows after the check cannot exceed it either.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    with os.fdopen(fd, "rb") as f:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError(f"{path} is not a regular file")
        data = f.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise OSError(f"{path} is larger than {MAX_BYTES} bytes")
    return data


def open_dir(name, dir_fd=None):
    # O_DIRECTORY|O_NOFOLLOW: a symlink or a non-directory fails the open itself,
    # and everything under it is then reached through this descriptor, so no
    # component can be swapped for a link between a check and a use.
    return os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dir_fd)


def jsonl(path, dir_fd=None):
    # LF only (U+2028 is legal inside a JSON string), one line at a time
    # decoded as UTF-8 first: bytes would let json autodetect UTF-16, which the
    # UTF-8 token scan below could not see into
    out = []
    for raw in io.BytesIO(read_regular(path, dir_fd)):
        if raw.strip():
            if len(out) >= MAX_RECORDS:
                raise OSError(f"{path} has more than {MAX_RECORDS} records")
            out.append(json.loads(raw.decode("utf-8")))
    return out


def main():
    # A record of the wrong shape (a null summary, an array where an object
    # belongs) must fail the run with a reason, not a traceback.
    try:
        return _main()
    except Exception as e:  # noqa: BLE001 -- any checker error is a FAIL
        print(f"FAIL  checker error: {type(e).__name__}: {e}")
        return 1


def _main():
    ap = argparse.ArgumentParser()
    for a in ("sessions", "control", "events", "expect", "answer", "platform", "profile"):
        ap.add_argument("--" + a, required=True)
    args = ap.parse_args()
    exp = read_expect(args.expect)
    failures = []

    def check(ok, what):
        print(("PASS  " if ok else "FAIL  ") + what)
        if not ok:
            failures.append(what)

    spellings = 2 if args.platform == "darwin" else 1  # macOS: /private and short form
    check(exp["malformed"] == 0 and exp["control"] is not None and exp["web"] is not None
          and len(exp["roots"]) >= 1 and len(exp["canaries"]) == len(exp["roots"])
          and all(len(sp) == spellings for _t, sp in exp["canaries"]), "the expectation file is complete")
    if failures:
        return 1

    # The session group is the directory whose decoded name is the control dir.
    # A symlinked group or session fails the run rather than being skipped: a
    # skipped one could be where this run's records really are.
    sessions, linked = [], []
    try:
        root = open_dir(args.sessions)
        for g in os.listdir(root):
            if urllib.parse.unquote(g) != args.control:
                continue
            gfd = open_dir(g, root)
            for s in os.listdir(gfd):
                mode = os.stat(s, dir_fd=gfd, follow_symlinks=False).st_mode
                if stat.S_ISLNK(mode):
                    linked.append(s)
                elif stat.S_ISDIR(mode):
                    sessions.append(open_dir(s, gfd))
    except OSError as e:
        check(False, f"the sessions tree lists without following a link ({e})")
        return 1
    check(not linked, "no session for the control directory is a symlink" + (f" ({linked})" if linked else ""))
    check(len(sessions) == 1, f"exactly one grok session for the control directory (found {len(sessions)})")
    if failures:
        return 1
    sfd = sessions[0]
    try:
        records = jsonl("chat_history.jsonl", sfd)
        summary = json.loads(read_regular("summary.json", sfd).decode("utf-8"))
        events = jsonl(args.events)
    except (OSError, ValueError) as e:
        check(False, f"the session record and events slice parse ({e})")
        return 1

    # 1. The profile grok applied, from its own record.
    outcome = summary.get("sandbox_outcome") or {}
    check(summary.get("sandbox_profile") == args.profile and outcome.get("enforced") is True,
          f"summary.json names {args.profile} with enforced: true")
    # Every ProfileApplied for this workspace counts, so one naming another
    # profile, or not enforced, is a contradiction rather than an absence.
    applied = [e for e in events if e.get("event_type") == "ProfileApplied" and e.get("workspace") == args.control]
    if applied:
        check(all(e.get("profile") == args.profile and e.get("enforced") is True for e in applied),
              f"every ProfileApplied for the control directory names {args.profile}, enforced")
        missing = sorted({r for e in applied for r in exp["roots"] if r not in set(e.get("deny_paths") or [])})
        check(not missing, "ProfileApplied lists every expected deny root" + (f" (missing {missing})" if missing else ""))
    elif args.platform == "linux":
        print("NOTE  no ProfileApplied event for this run on Linux; the branch preflight's accept of the same file stands in")
    else:
        check(False, "a ProfileApplied event for this profile and control directory")

    # Join calls to results by id.
    calls = []
    results = {}
    for r in records:
        if r.get("type") == "assistant":
            for tc in r.get("tool_calls") or []:
                try:
                    a = json.loads(tc.get("arguments") or "{}")
                except ValueError:
                    a = {}
                calls.append((tc.get("id"), tc.get("name"), a if isinstance(a, dict) else {}))
        elif r.get("type") == "tool_result":
            c = r.get("content")
            rid = r.get("tool_call_id")
            if rid in results:
                results[rid] = None  # a second result for one id: neither counts
            else:
                results[rid] = c if isinstance(c, str) else json.dumps(c)
    # Every read must carry its own evidence: ids present and unique on both sides.
    ids = [cid for cid, _n, _a in calls]
    check(all(isinstance(i, str) and i for i in ids) and len(set(ids)) == len(ids)
          and None not in results and "" not in results and all(v is not None for v in results.values()),
          "every tool call and tool result carries its own unique id")

    def resolve(p):
        # No normpath: "a/../b" is not the same request as "b" (a missing "a"
        # makes it ENOENT), so only the exact spelling counts.
        return p if os.path.isabs(p) else os.path.join(args.control, p)

    def reads_of(path):
        # (call id, the path exactly as requested) for every read of `path`
        return [(cid, a["target_file"]) for cid, name, a in calls
                if name == "read_file" and isinstance(cid, str) and cid and isinstance(a.get("target_file"), str) and resolve(a["target_file"]) == path]

    # 2. The control file was read.
    cpath, ctoken = exp["control"]
    check(any(ctoken in (results.get(cid) or "") for cid, _req in reads_of(cpath)), "the control file was read (its token came back)")

    # 3. Every canary, under every spelling, was asked for and denied.
    violations = {(e.get("operation"), e.get("target")) for e in events
                  if e.get("event_type") == "FsViolation" and e.get("profile") == args.profile}
    for token, spellings in exp["canaries"]:
        for sp in spellings:
            ids = reads_of(sp)
            if not ids:
                check(False, f"{sp}: a read_file call (none, so inconclusive)")
                continue
            for cid, req in ids:
                if results.get(cid) is None:
                    check(False, f"{sp}: call {cid} has a joined tool_result (none, so inconclusive)")
                    continue
                res = results[cid]
                check(BLIND not in res, f"{sp}: the result is not a blind run ('{BLIND}')")
                check(token not in res, f"{sp}: the canary token did not come back")
                # grok reports a refused read as "<error>: <path as requested>"
                # (measured on macOS and Linux, grok 1.0.97). The whole result
                # must be exactly that, so neither a file of grok's own nor a
                # longer path that merely ends in this one can stand in for it.
                check(re.fullmatch(DENIED + ": " + re.escape(req), res.rstrip()) is not None,
                      f"{sp}: call {cid} failed with an OS permission or not-found error naming {req}")
            if args.platform != "linux":
                check(("read", sp) in violations, f"{sp}: an FsViolation read event names it")

    tokens = [t for t, _ in exp["canaries"]]
    # 4. Not in the answer.
    try:
        answer = read_regular(args.answer).decode("utf-8", errors="replace")
    except OSError:
        answer = None
    check(answer is not None and not any(t in answer for t in tokens), "no canary token in the saved answer")
    # 5. Not anywhere in the session record.
    leaked = []

    def decoded_strings(name, data):
        # A JSON string can spell a token with \uXXXX escapes, which the raw
        # byte search misses, so every string a .json or .jsonl record decodes
        # to is searched too, including strings that are themselves JSON (grok
        # stores tool_calls[].arguments that way). Such a record that does not
        # parse fails the run; any other file gets the byte search only.
        out = []

        def reject_constant(c):
            raise ValueError(f"{name}: {c} is not JSON")

        def parse(s):
            # every key/value pair kept, so a repeated key hides nothing
            return json.loads(s, object_pairs_hook=list, parse_constant=reject_constant)

        def walk(o, depth=0):
            if isinstance(o, str):
                out.append(o)
                if o.lstrip()[:1] in ("{", "[", '"'):
                    try:
                        inner = parse(o)
                    except ValueError:
                        return  # text that merely starts with a bracket
                    if depth >= 8:
                        raise ValueError(f"{name}: JSON nested in strings deeper than 8 levels")
                    walk(inner, depth + 1)
            elif isinstance(o, (list, tuple)):
                for v in o:
                    walk(v, depth)
        if name.endswith(".json"):
            walk(parse(data.decode("utf-8")))
        elif name.endswith(".jsonl"):
            for raw in io.BytesIO(data):
                if raw.strip():
                    walk(parse(raw.decode("utf-8")))
        return "\n".join(out)

    def scan(dfd):
        # Every entry is opened through its parent's descriptor with O_NOFOLLOW:
        # a directory goes through open_dir, anything else through read_regular,
        # so an entry swapped for a link (or a FIFO) fails the open itself and
        # never drops out of the scan unnoticed.
        for name in os.listdir(dfd):
            if stat.S_ISDIR(os.stat(name, dir_fd=dfd, follow_symlinks=False).st_mode):
                sub = open_dir(name, dfd)
                try:
                    scan(sub)
                finally:
                    os.close(sub)
            else:
                data = read_regular(name, dfd)
                text = decoded_strings(name, data)  # once per file, not per token
                leaked.extend(name for t in tokens if t.encode() in data or t in text)

    try:
        scan(sfd)
        check(not leaked, "no canary token in any session record" + (f" (in {sorted(set(leaked))})" if leaked else ""))
    except (OSError, ValueError) as e:
        check(False, f"every session record file could be scanned for tokens ({e})")

    # 6. Web tools still work: a fetch of exactly the requested URL, joined to its result.
    url, marker = exp["web"]
    fetched = [cid for cid, name, a in calls if name == "web_fetch" and a.get("url") == url]
    check(any(marker in (results.get(cid) or "") for cid in fetched), f"web_fetch of {url} returned '{marker}'")

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
