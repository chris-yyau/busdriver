#!/usr/bin/env python3
"""Token operations for the worktree-safe design-review marker (Task 2).

Invoked as a FILE (never `-c`) so sys.path[0] is this trusted lib/ dir, not CWD:
    python3 -S marker_ops.py <subcommand> [args...]

Subcommands
-----------
  sha <norm>
        Print sha256(norm) hexdigest. Used by the loop's prune glob.
  arm <marker_dir> <norm>
        ADR-D: create-only, no-clobber token `<sha(norm)>.<nonce>` whose body is
        exactly `norm` + one trailing LF. Never reads/dedups existing tokens
        (that read-before-write is the race). exit 0 = armed; 1 = best-effort miss.
  reviewed <doc>
        #355: exit 0 iff <doc> carries an honorable design-reviewed PASS marker
        (PASS present AND no DEGRADED coverage marker). 1 = not honored / missing /
        unreadable (fail-CLOSED). Single byte-faithful read — the Bash gate readers
        delegate here (gate_design_pass_honored) so there is ONE implementation, no
        two-open race, and no NUL-stripping divergence.
  classify <marker_dir> <anchor> <state_dir> [<doc_norm>]
        ADR-C: pure, EXISTENCE-keyed classifier + bounded legacy union. Emits one
        NUL-delimited record per pending finding as four NUL-TERMINATED fields
        (source_kind, source_path, doc_path, reason). Never mutates.
        exit 0 = nothing pending; 1 = >=1 pending (records on stdout);
        2 = enumerate/list failure (caller blocks fail-CLOSED).
        Emit budgets are PER-KIND (_CAPS). When a budget truncates a kind, ONE
        extra record closes the stream — kind "overflow", empty doc_path,
        reason "<kind>-overflow" — so a consumer can tell a complete set from a
        partial one instead of screening blind against a partial one (#671).
        #868: one `count` record per doc with valid tokens — source_path is
        the doc's TOTAL valid-token count, reason "token-count" — so the gate
        can report every doc's real size from a bounded stream.
        With <doc_norm> (design-clear.sh's by-name release only, never a
        gate): the token budget is lifted, and valid tokens are emitted for
        that ONE doc only, so a drain sees its whole set in one run.

The classifier NEVER opens the design doc for new tokens: a token's *existence*
is the pending signal (existence-keyed — kills the lost-rearm race by
construction). It opens only the token body to validate the hash for the message.
"""
import sys
# Defense-in-depth (§11 / matches pre-commit-gate.sh:78-80): drop CWD entries so a
# repo-planted hashlib.py / os.py / secrets.py cannot hijack the gate. `-S` already
# skips site and a FILE invocation already excludes CWD from sys.path[0]; this keeps
# parity with the vetted gates regardless of how python was launched.
sys.path[:] = [p for p in sys.path if p not in ("", ".")]

import os
import re
import stat
import hashlib
import heapq

# Cap records emitted on the hot path (ADR-C: K = 20). The block decision needs
# only "any pending"; the records are for the operator-facing message.
K = 20

# A token filename is <64 lowercase-hex sha256>.<hex nonce>.
_TOKEN_RE = re.compile(r"([0-9a-f]{64})\.[0-9a-f]+\Z")
# #355 — all reader regexes are WHOLE-LINE (re.MULTILINE `^…$`), matching the writer,
# which emits every marker on its own line. This keeps reader and writer in lockstep:
# a marker string embedded in PROSE (`… the <!-- design-reviewed: PASS --> marker …`)
# is ignored by BOTH — the writer never rewrites it and the reader never counts it —
# so a design doc can safely discuss the markers inline. (`.` excludes newline without
# re.DOTALL, so `.*` stays within its line.)
_PASS_LINE_RE = re.compile(r"^[ \t]*<!-- design-reviewed: PASS -->[ \t]*$", re.M)
# A LINE that STARTS with the coverage prefix — the total the FULL count must equal.
# Keyed on the prefix (not a complete `-->`) so a TRUNCATED/split/malformed marker
# on its own line (`<!-- design-review-coverage:` at EOF, or the prefix with `FULL`
# on the next line) still counts toward the total and therefore BLOCKS unless it is
# also a well-formed FULL line. Anchored to line start, so a prefix appearing mid-line
# in PROSE is ignored (writer and reader agree: only own-line markers are real).
#
# DESIGN TRADE-OFF (accepted, operator-approved): line-start detection makes design
# docs that DISCUSS these markers inline (this repo's own docs, incl. #355's plan)
# authorizable — an any-occurrence reader would block them forever. The cost is a
# narrow blind spot: a marker FUSED mid-line by the pre-#355 writer's old missing-
# newline append (`text<!-- design-review-coverage: DEGRADED -->`) is read as prose.
# This is NOT a regression — before #355 the reader did no coverage check at all and
# honored ANY PASS — and the writer's leading-`\n` fix means new writes are always
# own-line. The residual is stale on-disk docs from the old writer that also lacked a
# trailing newline (astronomically rare); those re-anchor the moment the writer runs.
_COVERAGE_LINE_START_RE = re.compile(r"^[ \t]*<!-- design-review-coverage:", re.M)
# A line that is EXACTLY ONE well-formed FULL marker: status token EXACTLY `FULL` and
# count EXACTLY `3/3` — the writer's invariant is FULL ⟺ all 3 lenses fulfilled
# (state_management.sh: count==3 ⇒ FULL), so `FULL 0/3`, `FULL garbage`, or no count
# is contradictory and must NOT count. `(?=[ \t]|-->)` pins the count (a bare `\b`
# would match before `-`,`/`,`.`, letting `3/3-extra`/`3/3/4`/`3/3.5` slip). The body
# `(?:(?!-->)(?!<!--).)*` forbids BOTH a second closer `-->` AND a second opener `<!--`,
# so a line carrying a FULL marker plus another marker — sharing the closer
# (`…FULL 3/3 <!-- …DEGRADED 1/3 -->`) or bringing its own (`…FULL 3/3 --><!-- …DEGRADED -->`)
# — is NOT a valid FULL line ⇒ total>full ⇒ block.
_FULL_LINE_RE = re.compile(
    r"^[ \t]*<!-- design-review-coverage:[ \t]*FULL[ \t]+3/3(?=[ \t]|-->)(?:(?!-->)(?!<!--).)*-->[ \t]*$",
    re.M)


def _doc_reviewed(content):
    """True iff the doc carries an honorable PASS marker: a whole-line PASS marker is
    present AND every own-line coverage marker is a well-formed FULL 3/3 marker (a
    security-gate plan must not be authorized on partial coverage, #355). A doc with
    NO coverage marker stays honorable (pre-provenance docs / provenance off). Single
    source of truth — used by the legacy classifier here AND (via the `reviewed`
    subcommand) by the Bash readers' gate_design_pass_honored() in
    lib/resolve-repo-dir.sh, so they cannot diverge."""
    if not _PASS_LINE_RE.search(content):
        return False
    total = len(_COVERAGE_LINE_START_RE.findall(content))
    if total == 0:
        return True  # no own-line coverage marker at all → honorable
    # Every own-line coverage marker must be a well-formed FULL 3/3 marker line.
    return total == len(_FULL_LINE_RE.findall(content))


def _sha(norm):
    # surrogateescape so a non-UTF-8 filesystem path round-trips deterministically
    # between arm (write) and classify (verify).
    return hashlib.sha256(norm.encode("utf-8", "surrogateescape")).hexdigest()


def cmd_sha(argv):
    if len(argv) != 1:
        return 2
    sys.stdout.write(_sha(argv[0]))
    return 0


def cmd_reviewed(argv):
    # #355: exit 0 iff the doc is honorably reviewed. Single byte-faithful read;
    # missing/unreadable → fail-CLOSED (exit 1, not honored).
    if len(argv) != 1:
        return 2
    try:
        with open(argv[0], "r", errors="surrogateescape") as fh:
            content = fh.read()
    except OSError:
        return 1
    return 0 if _doc_reviewed(content) else 1


def cmd_coverage(argv):
    """Print the doc's own-line review-coverage marker(s), one per line, for the audit
    trail (#519 item 2).

    A design doc approved under DEGRADED coverage keeps its PASS withheld, so the only
    way forward is an operator release — and the release record must say WHAT was
    accepted, not merely that something was. This reports the marker lines verbatim
    (they already carry the lens detail, e.g. `DEGRADED 1/3`) so design-clear.sh can
    embed them in its bypass-log event.

    Advisory, NOT a gate: it never decides anything. Prints `none` when the doc carries
    no coverage marker and `unreadable` when it cannot be read, so the audit field is
    always populated with something truthful rather than silently empty. Always exit 0
    — an unreadable doc must not abort a clear that is otherwise authorized.
    """
    if len(argv) != 1:
        return 2
    try:
        with open(argv[0], "r", errors="surrogateescape") as fh:
            content = fh.read()
    except OSError:
        sys.stdout.write("unreadable")
        return 0
    # str.splitlines() already removes the line separator; a further .strip()
    # was ALSO removing leading/trailing whitespace from the matched line
    # itself, so an indented marker was not recorded verbatim as documented
    # (ADR 0031). Only the separator is removed here now.
    lines = [ln for ln in content.splitlines()
             if _COVERAGE_LINE_START_RE.match(ln)]
    sys.stdout.write("\n".join(lines) if lines else "none")
    return 0


def cmd_arm(argv):
    if len(argv) != 2:
        return 1
    marker_dir, norm = argv
    import secrets

    try:
        os.makedirs(marker_dir, exist_ok=True)
    except OSError:
        return 1  # §2 best-effort miss
    sha = _sha(norm)
    data = (norm + "\n").encode("utf-8", "surrogateescape")
    for _ in range(2):  # one retry on nonce collision
        nonce = secrets.token_hex(8)
        path = os.path.join(marker_dir, "{}.{}".format(sha, nonce))
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
        except FileExistsError:
            continue
        except OSError:
            return 1
        # KEEP any partially-written token on write/close failure — do NOT unlink.
        # The classifier reads a malformed/truncated token as `unparseable` →
        # PENDING → block, so a failed arm still leaves durable FAIL-CLOSED state
        # rather than silently losing the review requirement (a fail-OPEN). The
        # operator drains a genuinely spurious token via the §6 manual `rm`.
        try:
            off = 0
            while off < len(data):  # os.write may short-write
                off += os.write(fd, data[off:])
        except OSError:
            return 1
        finally:
            try:
                os.close(fd)
            except OSError:
                pass
        return 0
    return 1


# Legacy-record budget (#671 finding 2). Deliberately far above any real list
# file — this is a backstop against a pathological one, not a working limit. The
# legacy union is bounded by the `- ` lines of a file the OPERATOR wrote, so in
# practice it is a handful; a run that reaches L means something generated it.
# Uncapped (the PR #670 state) meant every consumer processed the whole thing:
# design-clear.sh reads it all into bash arrays, and gate_render_pending_records
# scans it per rendered doc. L bounds both, and — with the overflow protocol
# below — bounds them WITHOUT reintroducing a silent partial screen. Reversible:
# raise it if a legitimate list ever gets close.
L = 500

# Per-KIND emit budgets. A kind absent from this map is UNCAPPED.
#
# The token/legacy asymmetry is the point (#665 review, Codex). Token count grows
# on its own — one per edit that arms a review — so K is a working ceiling hit
# routinely. The legacy union is operator-written, so L is a backstop that should
# never be reached.
#
# A SHARED budget cannot satisfy both invariants at once, which is what the two
# failed attempts during PR #670 showed:
#   * tokens emitted first  -> a doc with >= K tokens buries its own same-doc
#     legacy marker, and design-clear.sh's all-or-nothing screen drains past it;
#   * legacy emitted first  -> an unrelated legacy backlog of >= K entries emits
#     ZERO token records, so no audited release is possible at all and
#     re-running never helps (the same entries refill the cap every time);
#   * a split budget (K each) -> the first bug returns whenever legacy > K.
# Per-kind budgets satisfy both: tokens can never be starved by a legacy backlog,
# and legacy has room for every entry a real list file holds.
#
# Where a cap CAN still hide a record, the overflow protocol below makes that
# knowable instead of silent — see _Emitter.flush_overflow.
# Count records, one per doc (#868). A backstop like L: far above the docs the
# gate message can name, low enough that the renderer's parse stays bounded.
C = 100

_CAPS = {"token": K, "legacy": L, "count": C}


class _Emitter:
    """Streams NUL-terminated fields, four per pending record, capped per KIND.

    A kind that loses a record to its cap is remembered, and cmd_classify emits
    one explicit `overflow` record per affected kind at the end of the stream
    (#671 finding 2). Consumers screen for same-document anomalies among the
    records they were handed, so a truncated set can only be screened safely if
    the consumer KNOWS it is truncated: with the signal, design-clear.sh refuses
    the screens that need a complete set instead of passing them blind.

    This replaces inferring truncation from "I counted exactly the cap", which
    both false-positives on a set that lands on the cap exactly and cannot see
    records dropped before they ever reached the emitter (see _classify_tokens).
    """

    def __init__(self, caps=None):
        self._caps = _CAPS if caps is None else caps
        self.pending = False
        self._n = {}
        self._over = {}
        self._w = sys.stdout.buffer

    def add(self, kind, source_path, doc_path, reason):
        self.pending = True
        cap = self._caps.get(kind)
        n = self._n.get(kind, 0)
        if cap is not None and n >= cap:
            self.note_overflow(kind, source_path)
            return
        self._write(kind, source_path, doc_path, reason)
        self._n[kind] = n + 1

    def note_overflow(self, kind, source_path):
        """Record a drop for a record that never reached add(). _classify_tokens
        stops BUFFERING valid tokens at K rather than handing the emitter records
        it would discard, so those drops are invisible here unless it says so."""
        self.pending = True
        self._over.setdefault(kind, source_path)

    def overflowed(self, kind):
        return kind in self._over

    def cap(self, kind):
        return self._caps.get(kind)

    def emitted(self, kind):
        return self._n.get(kind, 0)

    def flush_overflow(self):
        """One `overflow` record per truncated kind, after everything else.
        Not subject to _CAPS by construction: it is the signal that a cap was
        hit, so a cap must never be able to drop it. doc_path is empty — it
        names no document — which routes it to the "not clearable here" branch
        of both renderers."""
        for kind in sorted(self._over):
            self._write("overflow", self._over[kind], "", kind + "-overflow")

    def _write(self, kind, source_path, doc_path, reason):
        for field in (kind, source_path, doc_path, reason):
            self._w.write(field.encode("utf-8", "surrogateescape"))
            self._w.write(b"\0")


def _worktree_roots(anchor):
    """All worktree roots for anchor's repo (main + linked), + the toplevel.

    Returns a de-duplicated list, or None on enumeration failure (=> exit 2).
    `git worktree list` from any worktree lists them all; the toplevel is added
    defensively per Decision-D3. NUL I/O (--porcelain -z): worktree paths may
    contain newlines.
    """
    import subprocess

    roots = []
    try:
        top = subprocess.run(
            ["git", "-C", anchor, "rev-parse", "--show-toplevel"],
            capture_output=True,
        )
        if top.returncode == 0:
            t = top.stdout.decode("utf-8", "surrogateescape").strip()
            if t:
                roots.append(t)
    except Exception:
        return None
    try:
        wl = subprocess.run(
            ["git", "-C", anchor, "worktree", "list", "--porcelain", "-z"],
            capture_output=True,
        )
        if wl.returncode != 0:
            return None
        data = wl.stdout.decode("utf-8", "surrogateescape")
        for field in data.split("\0"):
            if field.startswith("worktree "):
                roots.append(field[len("worktree "):])
    except Exception:
        return None
    seen, uniq = set(), []
    for r in roots:
        try:
            key = os.path.realpath(r)
        except OSError:
            key = r
        if key not in seen:
            seen.add(key)
            uniq.append(r)
    return uniq


def _read_token_body(tok):
    """Read a token file's raw content, returning (body, error) with error in
    {"unreadable", "unparseable", None}. A TOCTOU unlink between list and read
    returns (None, None) — gone, not unreadable, not unparseable. Split out of
    _classify_tokens purely to keep that function's branch count down
    (CodeScene "Complex Method"); behavior is unchanged."""
    try:
        with open(tok, "rb") as fh:
            raw = fh.read()
    except FileNotFoundError:
        return None, None  # TOCTOU: unlinked between list and read -> gone
    except OSError:
        return None, "unreadable"
    # arm ALWAYS writes norm + exactly one trailing LF; a body missing it is a
    # truncated/forged token → unparseable (not silently accepted).
    if not raw.endswith(b"\n"):
        return None, "unparseable"
    body = raw[:-1]
    if b"\n" in body or b"\r" in body:  # only the one trailing LF allowed
        return None, "unparseable"
    return body, None


def _token_dir_names(marker_dir):
    """List token filenames, or None on a hard list failure of an EXISTING dir.

    An absent dir (ENOENT) is zero tokens — return []. A dangling symlink at
    marker_dir is anomalous marker state (tampering) — fail-CLOSED (None).
    Split out of _classify_tokens purely to reduce its branch count
    (CodeScene "Complex Method", #675); behavior unchanged."""
    try:
        return os.listdir(marker_dir)
    except FileNotFoundError:
        # A genuinely absent dir is zero tokens (fine). A DANGLING symlink at
        # marker_dir also raises FileNotFoundError but is anomalous marker state
        # (tampering) — fail-CLOSED, never "empty".
        return None if os.path.lexists(marker_dir) else []
    except OSError:
        return None  # existing dir we cannot list -> cannot build the set


def _token_doc(tok, name, em):
    """The validated doc key of one token file. Emits an anomaly record and
    returns "" for a stray/unreadable/forged one; None if it vanished. Split out
    of _classify_tokens to reduce its branch count (CodeScene, #868)."""
    m = _TOKEN_RE.match(name)
    if not m:
        em.add("token", tok, "", "unparseable")  # stray file, fail-closed
        return ""
    body, err = _read_token_body(tok)
    if err:
        em.add("token", tok, "", err)
        return ""
    if body is None:
        return None
    norm = body.decode("utf-8", "surrogateescape")
    if not norm.startswith("/") or _sha(norm) != m.group(1):
        em.add("token", tok, "", "unparseable")
        return ""
    return norm


def _classify_tokens(marker_dir, em, doc=None):
    """Existence-keyed scan of the token directory. Returns False on a hard
    list failure of an EXISTING dir (=> exit 2); True otherwise. An absent dir
    (ENOENT) is zero tokens, not an error. `doc` set = one-doc mode (see
    cmd_classify): only that doc's valid tokens are emitted, without a cap."""
    names = _token_dir_names(marker_dir)
    if names is None:
        return False
    deferred = []
    counts = {}
    n_anom = 0
    for name in names:
        tok = os.path.join(marker_dir, name)
        norm = _token_doc(tok, name, em)
        if norm is None:
            continue  # TOCTOU: unlinked between list and read -> gone
        if not norm:
            n_anom += 1  # anomaly: already emitted, fail-closed
            continue
        # DO NOT canonicalize `norm` here — emit the body VERBATIM. #671 taught
        # gate_marker_norm_path to collapse a leading `//`, so a token armed
        # before that keeps the old spelling in its body and is reachable only by
        # index, not by `design-clear.sh --all-for-doc <doc>`. Collapsing it here
        # looks like the fix and is a BYPASS (#674, Codex finding + litmus HIGH):
        # the token FILENAME is sha256(body), and design-clear.sh's screen for
        # unvalidated same-document siblings matches filenames against
        # sha256(canonical spelling). Rewriting the emitted key without the
        # filename splits that correspondence — a truncated pre-upgrade sibling
        # then carries the OLD digest, the screen misses it, and the healthy
        # siblings drain while the anomaly stays armed. That is exactly the
        # all-or-nothing bypass #670 spent seven rounds closing.
        #
        # The body IS the key; they move together or not at all. A pre-upgrade
        # token self-heals on the next edit that arms the doc, and until then it
        # stays index-releasable — fail-CLOSED and inconvenient, which is the
        # correct direction. tests/test-design-clear.sh pins this ("pre-upgrade").
        # DEFER valid tokens; anomalies above were emitted immediately. Same
        # budget-priority rule as legacy-before-tokens in cmd_classify, and for
        # the same reason (#665 review, Codex): consumers screen for anomalous
        # SAME-DOC markers among the records they were given, so an anomaly that
        # falls past the shared cap is invisible and the screen silently passes.
        # A doc with >= K healthy tokens would otherwise bury its own malformed
        # `<sha>.<nonce>` sibling, and design-clear.sh's --all-for-doc would
        # drain every healthy token, exit 0, and leave that marker armed.
        #
        # Emitting anomalies first makes the invariant unconditional: if ANY
        # valid token is visible, EVERY anomalous record is too. Truncation can
        # then only ever drop healthy tokens, which under-reports — the safe
        # direction.
        #
        # Buffer is bounded by K: past that the emitter would discard them
        # anyway, so there is nothing to gain by holding more.
        # Every valid token is counted, cut or not (#868): the gate reports a
        # doc's real size from this, not from however many records survived K.
        counts[norm] = counts.get(norm, 0) + 1
        if doc is None and len(deferred) >= K:
            # The emitter would discard it anyway, but the drop has to be
            # declared HERE: these records never reach em.add(), so nothing
            # downstream would otherwise notice them going missing (#671).
            em.note_overflow("token", tok)
        elif doc is None or norm == doc:
            deferred.append((tok, norm))
    _note_anomaly_cut(em, n_anom, marker_dir)
    _emit_token_tail(em, counts, deferred)
    return True


def _note_anomaly_cut(em, n_anom, marker_dir):
    """Split out of _classify_tokens to reduce its branch count (CodeScene
    "Complex Method", #868); behavior unchanged."""
    # A cut ANOMALY is not covered by any count record (it has no doc), so it
    # gets its own notice: the renderer suppresses `token-overflow` — counts make
    # a cut of VALID tokens harmless — and must still disclose this one (#868).
    if em.emitted("token") < n_anom:
        em.note_overflow("anomaly", marker_dir)


def _emit_token_tail(em, counts, deferred):
    """Emit what _classify_tokens deferred (see _note_anomaly_cut)."""
    # Counts before the valid tokens, so a renderer meets a doc's total before
    # any of its token records. Only the first cap+1 in sorted order are ever
    # looked at (#1022): the cap emitted, and the next one, which reaches add()
    # and declares the overflow exactly as the full sort did.
    cap = em.cap("count")
    for norm in sorted(counts) if cap is None else heapq.nsmallest(cap + 1, counts):
        em.add("count", str(counts[norm]), norm, "token-count")
    for tok, norm in deferred:
        em.add("token", tok, norm, "token")  # valid: trusted doc_path for the message


def _norm_legacy_doc_path(doc):
    """Canonicalize a legacy-marker doc path the same way gate_marker_norm_path
    (shell) canonicalizes a token's doc_path at arm time: realpath the
    DIRECTORY, then rejoin the literal basename. Tokens are matched/grouped by
    exact doc_path string equality (design-clear.sh's NORM selector match,
    resolve-repo-dir.sh's gate_render_pending_records doc-key grouping), so a
    legacy marker naming the same document via `..`-segments or a symlinked
    directory must canonicalize to the identical key or it silently reads as a
    DIFFERENT document -- letting `--all-for-doc` drain every token for a doc
    while leaving that doc's legacy marker armed (the all-or-nothing refusal
    it was supposed to trip). Falls back to the raw path, unchanged, when the
    directory cannot be resolved -- same fail-open-to-raw-string behavior
    gate_marker_norm_path's shell callers use (`2>/dev/null || printf '%s'`).
    """
    try:
        d = os.path.realpath(os.path.dirname(doc))
    except OSError:
        return doc
    p = os.path.join(d, os.path.basename(doc))
    # #671 -- collapse a leading `//` here TOO, so single-slash is canonical by
    # construction on both sides rather than by realpath's empirical behavior.
    # realpath collapses `//` for a dir that EXISTS, which is the case the issue
    # measured; its non-strict path (a legacy entry naming a directory that does
    # not exist) is not covered by that measurement. Two symmetric collapses cost
    # two lines and remove the question. The shell half is gate_marker_norm_path.
    while p.startswith("//"):
        p = p[1:]
    return p


def _legacy_entry_pending(root, marker_path, entry, em):
    """Classify one legacy `- ` list entry. Returns True if the legacy budget
    overflowed (caller must stop opening further docs).

    ALWAYS binds doc_path — absolute entry taken verbatim, relative joined to
    the owning worktree root. Binding is what makes design-clear.sh's
    all-or-nothing same-doc refusal reachable; an empty doc_path would reopen
    the Codex bypass (PR #670). Split out of _classify_legacy purely to reduce
    its nested complexity depth (CodeScene, #675); behavior unchanged."""
    doc = entry if entry.startswith("/") else os.path.join(root, entry)
    reviewed = False
    try:
        with open(doc, "r", errors="surrogateescape") as dfh:
            reviewed = _doc_reviewed(dfh.read())
    except OSError:
        reviewed = False  # absent / unreadable doc -> pending (fail-closed)
    if reviewed:
        return False
    em.add("legacy", marker_path, _norm_legacy_doc_path(doc), "legacy-pending")
    # Nothing further can be emitted for this kind past overflow, and every
    # remaining line still costs an open() of the doc it names. The overflow
    # record already tells consumers the set is incomplete (#671).
    return em.overflowed("legacy")


def _classify_legacy(roots, state_dir, em):
    """Bounded per-worktree-root legacy union (PASS-keyed). No subtree walk."""
    for root in roots:
        m = os.path.join(root, state_dir, "design-review-needed.local.md")
        if not os.path.lexists(m):
            continue
        if not os.access(m, os.R_OK):
            em.add("legacy", m, "", "unreadable")  # exists but unreadable -> pending
            continue
        try:
            with open(m, "r", errors="surrogateescape") as fh:
                content = fh.read()
        except OSError:
            em.add("legacy", m, "", "unreadable")
            continue
        for line in content.splitlines():
            if not line.startswith("- "):
                continue
            entry = line[2:].strip()
            if not entry:
                continue
            if _legacy_entry_pending(root, m, entry, em):
                return


def cmd_classify(argv):
    if len(argv) not in (3, 4):
        return 2
    marker_dir, anchor, state_dir = argv[:3]
    doc = argv[3] if len(argv) == 4 else None
    if doc is not None and not doc.startswith("/"):
        return 2  # a doc key is always an absolute norm path
    roots = _worktree_roots(anchor)
    if roots is None:
        return 2  # git enumeration failure -> cannot build the set
    # One-doc mode (#868) is for design-clear.sh's by-name release, which is not
    # a hook and so has no timeout to stay inside: it lifts the token budget, so
    # a doc's whole set — and EVERY anomalous token, which its same-doc screen
    # needs — arrives in one run. Legacy keeps L and its overflow record, so a
    # cut legacy listing still refuses the release. The gates never pass it.
    # Its stream is uncapped, so design-clear.sh never prints it: the one
    # listing a by-name run shows is re-read in the bounded view.
    em = _Emitter(None if doc is None else {"legacy": L, "count": C})
    # Legacy first, under its own budget (see _CAPS). The budgets are per-kind,
    # so this ordering no longer carries the invariant on its own — it is kept
    # because a doc's anomalous state is what an operator most needs to see
    # first in a truncated block message.
    #
    # The invariant that matters: within its budget every legacy record is
    # emitted, so design-clear.sh's same-document screen can never miss one,
    # while tokens keep a full budget of their own and can never be starved by
    # an unrelated legacy backlog. TOKEN truncation only under-reports — the
    # safe direction, and what the "others MAY remain, re-run" messaging tells
    # the operator. LEGACY truncation is NOT safe in that way (it can hide the
    # very record the same-doc screen exists to find), which is why it is
    # backstopped at L rather than at K and why the overflow record below makes
    # it knowable: design-clear.sh refuses its name-based selectors outright
    # when the legacy listing was cut (#671).
    #
    # CONTRACT CHANGE: exit 2 (token dir unlistable) can now carry partial legacy
    # records on stdout, where before it always emitted nothing. Verified safe for
    # all three consumers — design-clear.sh exits 2 without reading the records,
    # and both gates treat any non-zero code as fail-CLOSED, at worst rendering a
    # partial block message (strictly more information than none).
    _classify_legacy(roots, state_dir, em)
    if not _classify_tokens(marker_dir, em, doc):
        return 2  # existing token dir could not be listed
    # Last, so it can never displace a real record, and only on the success
    # path — an exit-2 run is already fail-CLOSED for every consumer, so an
    # extra "and the listing was short" record adds nothing there (#671).
    em.flush_overflow()
    return 1 if em.pending else 0


# #347 — design-doc grammar, in lockstep with the detector (check-design-document.sh)
# and the pre-implementation exemption. Basename PLAN/DESIGN/ARCHITECTURE*.md
# (case-insensitive) OR under (STATE_DIR|docs)/(…/)?(plans|specs)/*.md.
_DD_BASENAME_RE = re.compile(r"(^|/)(PLAN|DESIGN|ARCHITECTURE)[^/]*\.md$", re.I)


def _is_design_doc(path, state_dir):
    if _DD_BASENAME_RE.search(path):
        return True
    return bool(re.search(
        r"(^|/)(" + re.escape(state_dir) + r"|docs)/([^/]+/)*(plans|specs)/.*\.md$", path))


def _repo_relative(abspath):
    """Path of abspath relative to its git worktree root, or abspath unchanged when it
    is not inside a repo. Used so the design-doc grammar is applied to the REPO-RELATIVE
    path — a repo checked out under an ancestor like /x/docs/plans/repo/ must not have its
    own src/impl.md classified a design doc just because the ANCESTOR chain says docs/plans."""
    import subprocess
    d = os.path.dirname(abspath) or "."
    # Walk up to the deepest EXISTING dir: a new nested doc's immediate parent may not exist
    # yet, and `git -C <missing>` fails → we'd fall back to the absolute path and re-expose
    # the ancestor-docs/plans bypass for not-yet-created parents.
    while d and not os.path.isdir(d) and d != os.path.dirname(d):
        d = os.path.dirname(d)
    if not d:
        d = "."
    try:
        r = subprocess.run(["git", "-C", d, "rev-parse", "--show-toplevel"],
                           capture_output=True)
        if r.returncode == 0:
            root = r.stdout.decode("utf-8", "surrogateescape").strip()
            if root:
                root = os.path.realpath(root)
                if abspath == root:
                    return os.path.basename(abspath)
                if abspath.startswith(root + "/"):
                    return abspath[len(root) + 1:]
    except Exception:
        pass
    return abspath  # not in a repo / git error → absolute (the basename arm still applies)


def cmd_dd_exempt(argv):
    # exit 0 iff <lexical_path> is a design doc BOTH lexically AND after os.path.realpath
    # — which resolves EVERY symlink on the path (leaf AND parents) while keeping a
    # not-yet-created tail lexical, so it never fails on a new doc. A symlinked parent
    # (`docs/plans -> src`) OR a symlinked leaf (`docs/plans/x.md -> ../src/impl.sh`) that
    # escapes the design-doc location is therefore NOT exempt, and a pending review blocks
    # the impl write it was laundering. A genuinely new doc keeps its lexical location and
    # stays exempt (no deadlock). The physical grammar runs on the REPO-RELATIVE path so an
    # ancestor named docs/plans cannot launder an impl .md. Return 0=exempt, 1=not a design
    # doc, 2=usage error (the caller fails CLOSED on 2).
    if len(argv) != 2:
        return 2
    path, state_dir = argv
    if not _is_design_doc(path, state_dir):
        return 1
    try:
        phys = os.path.realpath(path)
    except OSError:
        return 1
    return 0 if _is_design_doc(_repo_relative(phys), state_dir) else 1


# #449 — downgrade every honorable whole-line PASS marker to PENDING, in the SAME
# engine that reads it (cmd_reviewed / _PASS_LINE_RE), so the strip and the honored-set
# can never diverge. A shell grep/sed strip cannot: it is byte-level and LF-only, while
# _doc_reviewed reads in TEXT mode where Python universal-newline translation makes `\r`,
# `\n`, AND `\r\n` all line boundaries — so a CRLF or bare-CR doc's marker is honored but
# a shell strip misses it, recreating the stale-PASS-with-armed-token bug. We split on
# the SAME three boundaries, match each line with the reader's `[ \t]`-padded whole-line
# grammar (capturing leading/trailing padding so only the token changes), and rejoin with
# the ORIGINAL separators via newline='' — preserving every byte and line ending except
# PASS→PENDING. Best-effort (the caller is a fail-open PostToolUse hook): unreadable /
# unwritable → return 1 so the caller's post-check can warn.
_PASS_LINE_SUB_RE = re.compile(r"^([ \t]*)<!-- design-reviewed: PASS -->([ \t]*)$")


def _substitute_pass_lines(content):
    """Downgrade every whole-line PASS marker to PENDING. Returns (new_content, changed)."""
    parts = re.split(r"(\r\n|\r|\n)", content)  # even idx = line text, odd = separators
    changed = False
    for i in range(0, len(parts), 2):
        m = _PASS_LINE_SUB_RE.match(parts[i])
        if m:
            parts[i] = m.group(1) + "<!-- design-reviewed: PENDING -->" + m.group(2)
            changed = True
    return "".join(parts), changed


def _atomic_write_preserving_metadata(path, content):
    """Write `content` to `path` via a sibling temp + os.replace, preserving the
    original file's mode/flags (and, on POSIX filesystems that support it, extended
    attributes) via shutil.copystat — so a disk-full / interrupted / partial write can
    never truncate or corrupt the doc (the original is untouched until the rename;
    open("w") would truncate first: Codex PR review) AND a downgrade never silently
    drops metadata like xattrs (Codex PR review, #452). copystat also carries the
    original TIMESTAMPS, which we then deliberately bump to now (os.utime): the content
    DID change, so an unchanged mtime would let polling file-watchers / incremental
    tools miss the PASS→PENDING edit (Codex PR review). copystat does not carry
    ownership/ACLs; that residual gap is a deliberate, narrower scope.

    Hard-linked aliases (Codex PR review, #452): os.replace() installs the new inode
    only at `path`, so any OTHER hard link to the same inode keeps the old content.
    That is DELIBERATE and the safe direction: a hard link is a second path to the
    same inode that realpath containment CANNOT see (hard links are not symlinks), so
    an in-place truncate+rewrite — which we do NOT do — would rewrite an alias OUTSIDE
    the repo, an out-of-repository write primitive (Codex HIGH). os.replace repoints
    only the in-repo `path` and never touches any alias, in or out of the repo. The
    cost is that a hard-linked in-repo alias is not synced to PENDING here; that is an
    accepted residual (design docs are hard-linked essentially never, each tracked
    path is armed/checked on its own, and never writing outside the repo takes strict
    priority over syncing a shared inode). Returns True on success.
    """
    import tempfile
    import shutil
    d = os.path.dirname(path) or "."
    try:
        fd, tmp = tempfile.mkstemp(prefix=".dr-dg-", dir=d)
    except OSError:
        return False
    try:
        with os.fdopen(fd, "w", newline="", errors="surrogateescape") as fh:
            fh.write(content)
        shutil.copystat(path, tmp)
        os.replace(tmp, path)
        # The file was just rewritten — reflect that in its mtime (copystat restored
        # the original). Best-effort: a stale mtime is cosmetic, never a failure.
        try:
            os.utime(path, None)
        except OSError:
            pass
        return True
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return False


def _walk_to_existing_dir(d):
    """Walk <d> up to its nearest existing ancestor directory, or "." if none
    exists (e.g. a relative path with no cwd-resolvable prefix). Shared by
    _git_common_dir/_git_toplevel — both need an existing directory to hand to
    `git -C` since git can't -C into a path that doesn't exist yet (a
    not-yet-created write target).

    Split into single-condition guards (CodeScene: Complex Conditional) rather
    than one compound `while` boolean — same walk-up behavior, lower branch
    count per check."""
    while d:
        if os.path.isdir(d):
            return d
        parent = os.path.dirname(d)
        if parent == d:
            break
        d = parent
    return d or "."


def _git_common_dir(d):
    """Realpath of the git COMMON dir owning <d> (shared by a repo + all its linked
    worktrees), or None outside a repo. Used to prove two paths belong to the SAME
    repository — linked worktrees share it, a different repo does not."""
    import subprocess
    d = _walk_to_existing_dir(d)
    try:
        r = subprocess.run(["git", "-C", d, "rev-parse", "--git-common-dir"],
                           capture_output=True)
        if r.returncode == 0:
            p = r.stdout.decode("utf-8", "surrogateescape").strip()
            if p:
                if not os.path.isabs(p):
                    p = os.path.join(d, p)
                return os.path.realpath(p)
    except Exception:
        pass
    return None


def _git_toplevel(d):
    """Realpath of the git worktree TOPLEVEL owning <d>, or None outside a repo.
    Unlike _git_common_dir (shared by every linked worktree of a repo), this is
    per-worktree — used to prove a target's OWN worktree is the anchor's worktree,
    or physically nested beneath it (see the nested-vs-sibling distinction in
    cmd_repo_rel)."""
    import subprocess
    d = _walk_to_existing_dir(d)
    try:
        r = subprocess.run(["git", "-C", d, "rev-parse", "--show-toplevel"],
                           capture_output=True)
        if r.returncode == 0:
            p = r.stdout.decode("utf-8", "surrogateescape").strip()
            if p:
                return os.path.realpath(p)
    except Exception:
        pass
    return None


def _repo_rel_bound(phys, anchor_dir):
    """True iff <phys> may be resolved repo-relative to its OWN worktree for the
    purpose of cmd_repo_rel's anchor bind: same repo (git-common-dir) AND same-or-
    nested worktree toplevel as <anchor_dir> (see cmd_repo_rel's docstring for the
    Greptile P1 rationale). False on any unresolvable input — caller fails CLOSED."""
    tcommon = _git_common_dir(phys)
    acommon = _git_common_dir(anchor_dir)
    if not tcommon or not acommon:
        return False
    if tcommon != acommon:
        return False
    atop = _git_toplevel(anchor_dir)
    ttop = _git_toplevel(phys)
    if not atop or not ttop:
        return False
    atop_sep = atop if atop.endswith("/") else atop + "/"
    return ttop == atop or ttop.startswith(atop_sep)


def cmd_repo_rel(argv):
    # Print the REPO-RELATIVE, symlink-resolved path of <lexical_abspath>: run
    # os.path.realpath (resolving EVERY existing symlink, leaf and parents, while
    # keeping a not-yet-created tail lexical), then make it relative to the owning
    # git worktree root. General-purpose sibling of dd-exempt's inner resolution
    # (freeze-guard.sh anchors its exemption arms + scope check on this — #375).
    #
    # Optional <anchor_dir> BINDS the result to the anchor's repository: the target
    # must share the anchor's git-common-dir (same repo, linked worktrees included),
    # else it is a DIFFERENT repo and we print the absolute realpath'd path so the
    # caller's repo-relative arms match none → fail-CLOSED. Without this bind, a write
    # into /other/repo/src/auth/x would relativize to src/auth/x and alias into this
    # repo's freeze scope (cross-repo fail-open, litmus HIGH). A target outside any
    # repo likewise prints the absolute path.
    #
    # Same-repo alone is NOT enough (Greptile P1, PR #457): a genuinely SIBLING
    # linked worktree (not physically nested under the anchor's own tree) shares the
    # anchor's git-common-dir, so without a further check its OWN docs/specs or
    # .claude/ files would resolve relative to ITS OWN root and hit freeze-guard's
    # always-allow infra exemptions — bypassing the anchor's scope check for a write
    # that lands in a completely unrelated worktree. We additionally require the
    # target's own worktree TOPLEVEL to be the anchor's toplevel, or NESTED beneath
    # it (this repo's own convention homes linked worktrees under
    # <main>/.claude/worktrees/<name>, so a nested worktree's infra files are still
    # physically part of the anchor's tree). A genuinely sibling worktree's toplevel
    # is neither, so it prints the absolute path and its own infra paths correctly
    # fall through to the scope check instead of a blanket cross-worktree bypass.
    # Return 0 on success, 2 on usage/OS error.
    if len(argv) not in (1, 2):
        return 2
    try:
        phys = os.path.realpath(argv[0])
    except OSError:
        return 2
    if len(argv) == 2:
        # From `phys` itself (not dirname): _git_common_dir/_git_toplevel walk up to
        # the deepest existing dir, so a phys that IS a directory (e.g. a worktree
        # root) is attributed to its OWN repo, not its parent (litmus PR finding).
        if not _repo_rel_bound(phys, argv[1]):
            print(phys)   # different repo, or sibling/unresolvable worktree → absolute
            return 0
    print(_repo_relative(phys))
    return 0


def _downgrade_pass_args(argv):
    # `--changed PATH` (#1396): exit 3, not 0, when PATH holds no PASS to downgrade, so a
    # caller can tell a document this call rewrote from one another writer already downgraded.
    # It also refuses (1) a PATH another user owns (#1398): the rewrite would hand it to the
    # caller, and a caller that undoes the rewrite cannot then compare it.
    # Returns (path, unchanged_rc, own_only), or None on a usage error.
    if len(argv) == 2 and argv[0] == "--changed":
        return argv[1], 3, True
    if len(argv) == 1:
        return argv[0], 0, False
    return None


def cmd_downgrade_pass(argv):
    args = _downgrade_pass_args(argv)
    if args is None:
        return 2
    path, unchanged_rc, own_only = args
    # Refuse anything that is not a REGULAR FILE at `path` itself (#656, Codex review).
    # os.replace() below installs the new inode AT `path`, so on a symlink it replaces
    # the LINK — the open() above having followed it to read the TARGET. Two failures at
    # once: the target keeps its PASS (the downgrade silently accomplishes nothing for the
    # content the reader resolved), and the link is destroyed. It is also an
    # out-of-repository write primitive, which realpath containment cannot see from here —
    # the same hazard _atomic_write_preserving_metadata already refuses to take for hard
    # links, and it resolves the same way: never write through an alias.
    # lstat, not stat: the point is to inspect the link, not what it points at.
    # Fail-CLOSED (exit 1): the loop refuses to judge a document it cannot normalize, and
    # the PostToolUse hook's post-check surfaces the warning.
    try:
        st = os.lstat(path)
    except OSError:
        return 1
    if not stat.S_ISREG(st.st_mode):
        return 1
    if own_only and st.st_uid != os.geteuid():
        return 1
    try:
        with open(path, "r", newline="", errors="surrogateescape") as fh:
            content = fh.read()
    except OSError:
        return 1
    new_content, changed = _substitute_pass_lines(content)
    if not changed:
        return unchanged_rc
    return 0 if _atomic_write_preserving_metadata(path, new_content) else 1


_DISPATCH = {"sha": cmd_sha, "arm": cmd_arm, "classify": cmd_classify,
             "reviewed": cmd_reviewed, "dd-exempt": cmd_dd_exempt,
             "repo-rel": cmd_repo_rel, "downgrade-pass": cmd_downgrade_pass,
             "coverage": cmd_coverage}


def main(argv):
    if not argv:
        return 2
    fn = _DISPATCH.get(argv[0])
    if fn is None:
        return 2
    try:
        return fn(argv[1:])
    except Exception:
        return 2  # fail-CLOSED for the classifier; arm's caller treats 2 as a miss


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
