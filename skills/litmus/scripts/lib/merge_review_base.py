#!/usr/bin/env python3
"""Pick the tree a merge-in-progress is reviewed against (ADR 0067, #1365).

Usage: merge_review_base.py <pinned HEAD commit> <state dir> [exclusion pathspec ...]
Run from the repository root, with GIT_INDEX_FILE naming the review's index snapshot.

Prints one line:
  NARROWED <automatic merge tree> <merged commit> <diff context lines> <default branch>
  FULL <reason>
NARROWED means every condition of the ADR held and the audit line was written. Any failure,
timeout or unexpected answer is FULL, which is the review against HEAD.
"""

import json
import os
import re
import select
import signal
import stat
import subprocess
import sys
import tempfile
import time

DEADLINE_S = 30
MAX_BYTES = 1 << 16
MAX_BLOB_BYTES = 10 << 20
MAX_OUTPUT = 32 << 20
MAX_CONFLICT = 400
MAX_SHOWN = 1 << 20
OID = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})\Z")
# The conventional default names hooks/gate-scripts/ref-ff-gate.sh protects; the #1365 test
# fails when the two lists differ.
CONVENTIONAL = ("main", "master", "trunk", "develop", "development", "default")
VISIBLE_STEPS = (b"Auto-merging", b"CONFLICT (contents)")
# git's defaults. Set otherwise since the merge stopped, each can settle a conflict silently.
DEFAULT_MERGE = ("-c", "merge.renames=true", "-c", "merge.renameLimit=7000",
                 "-c", "merge.directoryRenames=conflict", "-c", "merge.conflictStyle=merge")

_END = time.monotonic() + DEADLINE_S
# No replacement refs or grafts (either can forge ancestry), and no fetch started by a local
# command: GIT_ALLOW_PROTOCOL overrides every protocol.* setting, and no protocol is "none".
_LOCAL = dict(os.environ, LC_ALL="C", GIT_NO_REPLACE_OBJECTS="1", GIT_GRAFT_FILE=os.devnull,
              GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="none", GIT_DIFF_OPTS="")
# How run-review-loop.sh takes the diff; the #1365 test fails when the two differ.
REVIEW_DIFF = ("--no-color", "--text", "--no-renames", "--ignore-submodules=none",
               "--submodule=short", "--inter-hunk-context=0")


class Full(Exception):
    """The review stays the full one; the message is the reason."""


def left():
    return max(0.0, _END - time.monotonic())


def stop(proc):
    try:
        os.killpg(proc.pid, signal.SIGKILL)  # the whole group: ssh and remote helpers too
    except OSError:
        pass  # it has already exited; macOS reports that as EPERM


def start(command, env, feed):
    # A new session has no terminal, so nothing (ssh included) can stop to prompt on one, and it
    # is one process group to stop at the deadline.
    with tempfile.TemporaryFile() as given:
        given.write(feed)
        given.seek(0)
        return subprocess.Popen(command, stdin=given, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, env=env, start_new_session=True)


def more(pipe, out, chunk):
    return (chunk != b"" and len(out) <= MAX_OUTPUT and left()
            and select.select([pipe], [], [], left())[0])


def drain(proc):
    """(output, last chunk read); the last chunk is b"" only when the output is complete."""
    out, chunk = bytearray(), None
    # Not a blocking read: a helper in a session of its own can hold the pipe open past the limit.
    with proc.stdout as pipe:
        while more(pipe, out, chunk):
            chunk = os.read(pipe.fileno(), MAX_BYTES)
            out += chunk
    return out, chunk


def finish(proc):
    try:
        proc.wait(left())
    except subprocess.TimeoutExpired:
        stop(proc)
        proc.wait()


def git(*args, env=_LOCAL, ok=(0,), feed=b"", opts=()):
    proc = start(("git",) + opts + args, env, feed)
    out, chunk = drain(proc)
    if chunk != b"":
        stop(proc)
    finish(proc)
    if len(out) > MAX_OUTPUT:
        raise Full("git %s printed more than %d bytes" % (args[0], MAX_OUTPUT))
    if chunk != b"" or not left():
        raise Full("git %s ran past the %d s limit" % (args[0], DEADLINE_S))
    if proc.returncode not in ok:
        raise Full("git %s failed (exit %d)" % (args[0], proc.returncode))
    return proc.returncode, bytes(out)


def text(*args, **kw):
    return os.fsdecode(git(*args, **kw)[1]).strip()


def config(key):
    return text("config", "--get", key, ok=(0, 1))


def read_regular(fd):
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise Full("not a regular file")
        with open(fd, "rb", closefd=False) as whole:
            data = whole.read(MAX_BYTES + 1)
    finally:
        os.close(fd)
    if len(data) > MAX_BYTES or b"\0" in data:
        raise Full("too large, or not text")
    return os.fsdecode(data)


def merged_commit():
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        body = read_regular(os.open(text("rev-parse", "--git-path", "MERGE_HEAD"), flags))
    except (OSError, Full):
        raise Full("MERGE_HEAD is not a readable regular file") from None
    oid = body[:-1] if body.endswith("\n") else body
    if not OID.match(oid):
        raise Full("MERGE_HEAD does not hold exactly one commit (an octopus merge?)")
    if text("cat-file", "-t", oid) != "commit":
        raise Full("MERGE_HEAD does not name a commit")
    return oid


def state_parts(state_dir):
    parts = [p for p in state_dir.split("/") if p not in ("", ".")]
    if state_dir.startswith("/") or ".." in parts:
        raise Full("the state directory is not inside the repository")
    return parts


def filled_lines(body):
    return [line for line in (raw.rstrip("\r") for raw in body.split("\n")) if line]


def declared_branches(state_dir):
    """Names in <state dir>/ref-ff-protected.local; none when the file is absent."""
    name = "ref-ff-protected.local"
    parts = state_parts(state_dir)
    here = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in parts:
            below = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=here)
            os.close(here)
            here = below
        body = read_regular(os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                    dir_fd=here))
    except FileNotFoundError:
        return []
    except (OSError, Full):
        raise Full("%s/%s could not be read safely" % (state_dir, name)) from None
    finally:
        os.close(here)
    if git("ls-files", "-z", "--", ":(top,icase)" + "/".join(parts + [name]))[1]:
        raise Full("%s/%s is tracked by the repository" % (state_dir, name))
    return filled_lines(body)


def checked_out_branch(head):
    rc, out = git("symbolic-ref", "-q", "HEAD", ok=(0, 1))
    ref = os.fsdecode(out).strip()
    if rc or not ref.startswith("refs/heads/"):
        raise Full("HEAD is not on a local branch")
    if text("rev-parse", "--verify", ref) != head:
        raise Full("the branch moved during the review")
    return ref[len("refs/heads/"):]


def refuse_guarded(branch, state_dir):
    # casefold: on a case-insensitive filesystem Main and main are one branch.
    guarded = {n.casefold() for n in CONVENTIONAL}
    guarded.update(n.casefold() for n in
                   declared_branches(state_dir) + [config("init.defaultBranch")])
    if branch.casefold() in guarded:
        raise Full("'%s' is a protected or default branch" % branch)


def check_remotes():
    remotes = text("remote").split("\n")
    if "origin" not in remotes:  # git would take the name for a local path
        raise Full("there is no remote named origin")
    if "upstream" in remotes:
        raise Full("a remote named upstream exists, so origin may be a fork")


def receiving_branch(head, state_dir):
    branch = checked_out_branch(head)
    refuse_guarded(branch, state_dir)
    check_remotes()
    return branch


def listing(out, oid_field):
    """{path: object id} from NUL-terminated '<fields> TAB <path>' records."""
    rows = (record.split(b"\t", 1) for record in out.split(b"\0")[:-1])
    return {path: info.split(b" ")[oid_field] for info, path in rows}


def contents(oids):
    ask = b"\n".join(oids) + b"\n"
    sizes = git("cat-file", "--batch-check=%(objectsize)", feed=ask)[1].split()
    if sum(map(int, sizes)) > MAX_BLOB_BYTES:
        raise Full("the conflicted files are too large to check for conflict markers")
    return git("cat-file", "--batch", feed=ask)[1]


def longest_conflict(body, head, merged):
    longest, start = 0, None
    for mark in re.finditer(("^(?:<+ %s|>+ %s)" % (head, merged)).encode(), body, re.M):
        if mark[0][:1] == b"<":
            start = mark.start()
        elif start is not None:
            longest, start = max(longest, body.count(b"\n", start, mark.start())), None
    return longest


def refuse_custom_rules():
    # Before merge-tree, which would run a configured driver.
    if config("merge.default") or text("config", "--name-only", "--get-regexp",
                                       r"^merge\..*\.driver$", ok=(0, 1)):
        raise Full("a custom merge driver (merge.*.driver or merge.default) is configured")
    if text("config", "--type=bool", "--get", "merge.renormalize", ok=(0, 1)) == "true":
        raise Full("merge.renormalize is on")


def conflict_stages(records):
    """{path: [[mode, object id], ...]} from merge-tree's records; every step must be visible."""
    stages, at = {}, 1
    while records[at]:
        info, path = records[at].split(b"\t", 1)
        stages.setdefault(path, []).append(info.split(b" ")[:2])
        at += 1
    at += 1
    while at < len(records) and records[at]:
        at += 1 + int(records[at])
        if records[at] not in VISIBLE_STEPS:
            raise Full("git reports a conflict that leaves no markers: %s" % os.fsdecode(records[at]))
        at += 2
    return stages


def refuse_union(merge):
    # merge-tree takes the attributes of now, not those of when the merge stopped.
    if merge and b"union" in git("check-attr", "-z", "--stdin", "merge",
                                 feed=b"\0".join(merge) + b"\0")[1].split(b"\0")[2::3]:
        raise Full("a merge=union attribute settles conflicts without a marker")


def staged_conflicts(stages, merge, index):
    """The staged blobs of the conflicted paths, each of which must leave markers in the merge."""
    staged = []
    for path, sides in stages.items():
        name = os.fsdecode(path)
        if len({mode for mode, _ in sides}) != 1:  # git picks one mode without a marker
            raise Full("the sides of the conflict in %s differ in file mode" % name)
        if merge.get(path) in [None] + [blob for _, blob in sides]:
            raise Full("the conflict in %s leaves no markers" % name)
        if path in index:
            staged.append(index[path])
    return staged


def refuse_leftover_markers(staged, head, merged):
    # merge-tree labels its markers with the two commit ids, a real merge with HEAD, so only
    # a conflict copied from this tree could sit in the index without showing in the diff.
    # One bracket, because an attribute can set any marker size.
    body = contents(staged)
    # The middle marker has no label, so left alone it would be an unchanged line of the diff.
    if (b"< " + head.encode() in body or b"> " + merged.encode() in body
            or re.search(rb"^=+\r?$", body, re.M)):
        raise Full("a staged file still holds git's own conflict markers, or a line of only '='")


def conflict_length(blobs, head, merged):
    longest = longest_conflict(contents(blobs), head, merged)
    if not longest:
        raise Full("git reports a conflict but its markers were not found")
    if longest > MAX_CONFLICT:  # it sets the context of the whole diff
        raise Full("a conflict of %d lines is too long to show whole" % longest)
    return longest


def automatic_merge(head, merged):
    """(tree, lines in its longest conflict), only when the tree shows every conflict."""
    refuse_custom_rules()
    if git("ls-files", "--unmerged", "-z", "--", ":/")[1]:
        raise Full("the index still has unmerged files")
    rc, out = git("merge-tree", "--write-tree", "-z", "--messages", head, merged, ok=(0, 1),
                  opts=DEFAULT_MERGE)
    records = out.split(b"\0")
    tree = os.fsdecode(records[0])
    if not OID.match(tree):
        raise Full("git merge-tree did not name a tree")
    stages = conflict_stages(records)
    if bool(rc) != bool(stages):
        raise Full("git reports a conflict without naming a path")
    # Whole listings, matched here: git would read a name such as ":x" as a pattern.
    merge = listing(git("ls-tree", "-r", "-z", "--full-tree", tree)[1], 2)
    index = listing(git("ls-files", "-s", "-z", "--full-name", "--", ":/")[1], 1)
    refuse_union(merge)
    staged = staged_conflicts(stages, merge, index)
    if staged:
        refuse_leftover_markers(staged, head, merged)
    if not stages:
        return tree, 0
    return tree, conflict_length([merge[path] for path in stages], head, merged)


def unclear(heads, refs, tips):
    return len(heads) != 2 or len(refs) != 1 or len(tips) != 1


def default_tip(env, quiet):
    """(ref, commit) of the default branch, as origin names them."""
    rows = [line.split("\t") for line in
            text("ls-remote", "--symref", "origin", "HEAD", env=env, opts=quiet).split("\n")]
    heads = [r[0] for r in rows if r[1:] == ["HEAD"]]
    refs = [h[len("ref: "):] for h in heads if h.startswith("ref: refs/heads/")]
    tips = [h for h in heads if OID.match(h)]
    if unclear(heads, refs, tips):
        raise Full("origin does not name a default branch")
    return refs[0], tips[0]


def prove_landed(merged):
    """Ask origin itself; a local refs/remotes/origin/* can be overwritten by any fetch."""
    # Nothing may ask. git() gives ssh no terminal, and an empty GIT_ASKPASS turns off git's
    # core.askPass and SSH_ASKPASS; the last two are for ssh itself, new and old.
    env = dict(os.environ, LC_ALL="C", GIT_NO_REPLACE_OBJECTS="1", GIT_TERMINAL_PROMPT="0",
               GCM_INTERACTIVE="never", GIT_ASKPASS="", SSH_ASKPASS_REQUIRE="never",
               SSH_ASKPASS="/usr/bin/false")
    quiet = ("-c", "credential.interactive=false")
    ref, tip = default_tip(env, quiet)
    if git("cat-file", "-e", tip + "^{commit}", ok=(0, 1, 128))[0]:
        git("fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--refmap=",
            "--no-recurse-submodules", "--no-auto-maintenance", "origin", tip, env=env,
            opts=quiet)
    if git("merge-base", "--is-ancestor", merged, tip, ok=(0, 1))[0]:
        raise Full("the merged commit is not on origin's default branch")
    return ref[len("refs/heads/"):], tip


def too_late(*_):
    raise Full("the audit line was not written within the %d s limit" % DEADLINE_S)


def record(state_dir, **fields):
    rest = left()
    if not rest:
        too_late()
    signal.signal(signal.SIGALRM, too_late)
    signal.setitimer(signal.ITIMER_REAL, rest)
    lib = os.path.join(os.path.dirname(os.path.realpath(__file__)),
                       "../../../../hooks/gate-scripts/lib")
    sys.path.append(os.path.normpath(lib))
    from audit_append import append
    line = dict(ts=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                event="merge-review-narrowed", gate="pre-commit", **fields)
    written = append(state_dir, json.dumps(line, separators=(",", ":")))
    signal.setitimer(signal.ITIMER_REAL, 0)
    if not written:
        raise Full("the audit line could not be written")


def main(head, state_dir, *excludes):
    merged = merged_commit()
    branch = receiving_branch(head, state_dir)
    tree, longest = automatic_merge(head, merged)
    # Enough context to join the edits at both ends of any conflict, so a side kept whole is shown.
    context = 3 + longest // 2
    shown = len(git("diff", "--cached", "--no-ext-diff", "--no-textconv", "--unified=%d" % context,
                    *REVIEW_DIFF, tree, "--", ":/", *excludes,
                    opts=("-c", "core.quotePath=false"))[1])
    if not shown:
        raise Full("only excluded files differ from git's automatic merge" if longest else
                   "nothing differs from git's automatic merge; without conflicts, "
                   "'gh pr update-branch' updates the branch without a local commit")
    if shown > MAX_SHOWN:
        raise Full("the diff that shows every conflict whole is over %d bytes" % MAX_SHOWN)
    default, tip = prove_landed(merged)
    if branch.casefold() == default.casefold():
        raise Full("'%s' is origin's default branch" % branch)
    record(state_dir, head=head, merged_commit=merged, automatic_merge=tree, remote_tip=tip,
           default_branch=default, branch=branch)
    return "NARROWED %s %s %d %s" % (tree, merged, context, default)


if __name__ == "__main__":
    try:
        answer = main(*sys.argv[1:])
    except Full as why:
        answer = "FULL %s" % why
    except Exception as err:  # an unforeseen failure is also the full review, with its name
        answer = "FULL %s: %s" % (type(err).__name__, err)
    print(answer.replace("\n", " "))
