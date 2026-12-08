"""CHR-53 diagnostic: where did a pending design doc whose recorded path is gone go?

Called by resolve-repo-dir.sh's _gate_marker_missing_note. Prints ONE bracketed note
and nothing else. It never decides anything -- the gate's allow/deny and every marker
are untouched by it -- and every doubt prints an "unknown" note instead of a guess.

Usage: python3 -I moved_doc_note.py <recorded_doc_abspath> <git_common_dir>

A linked worktree has <common>/worktrees/<id>/gitdir naming its CURRENT .git file, and
<id> is the basename it was created under (git appends digits on a collision). Wherever
<id> (or <id> minus that suffix) is a component of the recorded path, the rest of the
path is a candidate location in that worktree -- if the checkout's own .git file points
back at the same admin dir. One existing candidate is reported as "possibly moved"
(a name match is evidence, not proof); anything else is reported as unknown.
"""
import itertools
import os
import stat
import sys

MAX_RECORD = 4096   # bytes in a gitdir / .git record, newline excluded
MAX_WORKTREES = 200
DASH = "—"
PREFIX = "  [recorded path gone " + DASH + " "
UNREADABLE = "a worktree record that could hold it is unreadable; status unknown]"


def read_record(path):
    """The single line of a regular file of at most MAX_RECORD bytes (newline optional,
    no NUL), or None. One open, O_NONBLOCK|O_NOFOLLOW, then fstat: a FIFO, device,
    symlink or oversized file is refused without blocking or reading it whole."""
    flags = os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(path, flags)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_RECORD + 1:
            return None
        data = os.read(fd, MAX_RECORD + 2)
    except OSError:
        return None
    finally:
        os.close(fd)
    if data.endswith(b"\n"):
        data = data[:-1]
    if not data or len(data) > MAX_RECORD or b"\n" in data or b"\0" in data:
        return None
    return data.decode("utf-8", "surrogateescape")


def nested_checkout(path, root):
    """True if a directory strictly between root and path holds its own .git (the file
    then belongs to a nested repository or worktree, not to the checkout at root), None
    if that cannot be established, else False."""
    d = os.path.dirname(path)
    while d != root and d.startswith(root + os.sep):
        try:
            os.lstat(os.path.join(d, ".git"))
            return True
        except (FileNotFoundError, NotADirectoryError):
            pass
        except OSError:
            return None
        d = os.path.dirname(d)
    return False


def name_matches(comp, wid):
    if not comp:
        return False
    if comp == wid:
        return True
    sfx = wid[len(comp):] if wid.startswith(comp) else ""
    return bool(sfx) and sfx.isascii() and sfx.isdigit()


def candidates(doc, wid):
    comps = doc.split("/")
    rels = []
    for i, comp in enumerate(comps[:-1]):
        if name_matches(comp, wid):
            rel = "/".join(comps[i + 1:])
            if rel:
                rels.append(rel)
    return rels


def probe(doc, common):
    """(kind, detail): kind in hit|many|absent|unidentified|unreadable|too_many|records."""
    wtdir = os.path.join(common, "worktrees")
    try:
        with os.scandir(wtdir) as it:                 # bounded: never lists past the cap
            ids = [e.name for e in itertools.islice(it, MAX_WORKTREES + 1)]
    except FileNotFoundError:
        ids = []
    except OSError:
        return "records", None
    if len(ids) > MAX_WORKTREES:
        return "too_many", None
    hits, idhit, unreadable = set(), False, False
    for wid in ids:
        adm = os.path.join(wtdir, wid)
        rels = candidates(doc, wid)
        if not rels:
            continue
        try:                                        # lstat: a symlinked record dir is not a record
            if not stat.S_ISDIR(os.lstat(adm).st_mode):
                continue
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError:                             # listed but not inspectable: cannot rule out
            unreadable = True
            continue
        rec = read_record(os.path.join(adm, "gitdir"))
        if rec is None or not rec.endswith("/.git") or rec == "/.git":
            unreadable = True
            continue
        root = rec[:-len("/.git")]
        if not os.path.isabs(root):                 # worktree.useRelativePaths
            root = os.path.join(adm, root)
        try:
            os.lstat(root)
        except (FileNotFoundError, NotADirectoryError):
            continue                                # moved without a repair: nothing there
        except OSError:                             # a parent it cannot search
            unreadable = True
            continue
        if not os.path.isdir(root) or not os.access(root, os.R_OK | os.X_OK):
            unreadable = True
            continue
        dotgit = os.path.join(root, ".git")
        if os.path.isdir(dotgit) and not os.path.islink(dotgit):
            continue                                # a separate repository, not this worktree
        back = read_record(dotgit)
        if back is None or not back.startswith("gitdir: "):
            unreadable = True
            continue
        back = back[len("gitdir: "):]
        if not os.path.isabs(back):
            back = os.path.join(root, back)
        try:                                        # resolved by the kernel, not normalised
            same = os.path.samestat(os.stat(back), os.stat(adm))
        except (FileNotFoundError, NotADirectoryError):
            same = False                            # points nowhere: not this record's checkout
        except OSError:                             # cannot be resolved: cannot rule it out
            unreadable = True
            continue
        if not same:
            continue                                # the checkout belongs to another record
        idhit = True                                # identified: the link holds both ways
        root = os.path.realpath(root)
        for rel in rels:
            cand = os.path.join(root, rel)
            # Only a file inside the verified checkout counts: a symlinked docs dir (or
            # file) resolving elsewhere is not evidence the doc moved with this worktree.
            real = os.path.realpath(cand)
            if not real.startswith(root + os.sep):
                continue
            # Both the path as written and as resolved: a symlink may cross a nested
            # checkout's boundary in either direction.
            nested = [nested_checkout(p, root) for p in (cand, real)]
            if None in nested:
                unreadable = True
                continue
            if any(nested):
                continue
            try:
                st = os.stat(cand)
            except (FileNotFoundError, NotADirectoryError):
                continue
            except OSError:                         # e.g. a directory it cannot search
                unreadable = True
                continue
            if stat.S_ISREG(st.st_mode):
                hits.add(cand)
    if unreadable:
        return "unreadable", None
    if len(hits) == 1:
        return "hit", next(iter(hits))
    if hits:
        return "many", len(hits)
    return ("absent" if idhit else "unidentified"), None


def showable(path):
    """Printable, no backslash (the gate renders with printf %b), no undecodable byte."""
    return all(ch.isprintable() and ch != "\\" and not (0xDC80 <= ord(ch) <= 0xDCFF) for ch in path)


def note(doc, common):
    kind, detail = probe(doc, common)
    if kind == "hit":
        if showable(detail):
            body = ("possibly moved with its worktree: %s (identity not verified) "
                    + DASH + " treat its review as still pending]") % detail
        else:
            body = ("possibly moved with its worktree (identity not verified; the candidate path "
                    "cannot be shown safely) " + DASH + " treat its review as still pending]")
    elif kind == "many":
        body = ("%d candidate locations in the worktrees; which one this marker belongs to "
                "is unknown]") % detail
    elif kind == "absent":
        body = ("a worktree matching its path was found but the doc is not there; status unknown "
                "(deleted, renamed, or the worktree moved without a repair?)]")
    elif kind == "unidentified":
        body = "its worktree could not be identified; status unknown]"
    elif kind == "too_many":
        body = "too many worktrees to search; status unknown]"
    elif kind == "records":
        body = "could not read the worktree records; status unknown]"
    else:
        body = UNREADABLE
    return PREFIX + body


def main(argv):
    if len(argv) != 3:
        return 2
    sys.stdout.buffer.write(note(argv[1], argv[2]).encode("utf-8", "surrogateescape"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
