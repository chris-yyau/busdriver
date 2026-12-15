"""Shell lexer shared by the gate classifiers (#1085).

Moved verbatim from marker_check.py, which imports every name back under the same name, so
its behaviour is unchanged. cmdword.py will import it for the substitution bodies its own
paren-counting extractor misses. One copy, because two classifiers that disagree about where a
substitution ends are a bypass in whichever one is wrong. No I/O, no side effects at import.
"""
import re

_SQ = chr(39)


def _join_continuations(s):
    """Remove `\\<newline>` outside single quotes -- the shell joins the token first.

    Without it a keyword split across the join (`ca\\<newline>se`) reads as an ordinary
    word, so its pattern `)` is mistaken for the `$()` closer.
    """
    if chr(92) + '\n' not in s:
        return s
    out = []
    i, n, q = 0, len(s), ''
    pend = []                    # bodies whose delimiter was QUOTED: literal data
    _ln = None                   # the current line, joined once (see the `<<` branch)
    while i < n:
        c = s[i]
        if c == '\n':
            _ln = None
        if q == "'":
            if c == "'":
                q = ''
            out.append(c)
            i += 1
            continue
        # A QUOTED delimiter makes its body literal, so the `\<newline>` in there is two
        # characters the shell keeps. Joining them forged the terminator out of
        # `E\<newline>OF` and handed the rest of the body to the parser (#802). A double
        # quote is not a barrier to either half of this: `"$(cat <<'E'` is a command.
        if pend and c == '\n':
            _e = _heredoc_body_end(s, i + 1, pend)
            out.append(s[i:_e])
            i = _e
            pend = []
            continue
        if s.startswith('<<<', i):
            # Consume all THREE, as the walker in `_strip_cmd_subst` does. Stepping over
            # the first `<` alone left `<<'X'` starting one character later, read as a
            # QUOTED delimiter whose terminator line never comes -- so the body swallowed
            # the rest of the command and none of its continuations were joined (#802).
            out.append('<<<')
            i += 3
            continue
        if s.startswith('<<', i) and not s.startswith('<<<', i):
            # Read the delimiter from the JOINED line, because the shell joins first:
            # `<<E\<newline>OF` delimits on EOF. Reading it raw took `E` and the body
            # then ran to the end of the command (#802).
            # Scan that line ONCE and reuse it for every `<<` on it. Rebuilding it per
            # operator is quadratic: 16K of them in a 64K command spent 21s in here,
            # four times the whole hook budget -- and a hook killed on the budget emits
            # nothing, which reads as ALLOW. That is #802's own bug, so the fix for it
            # does not get to reintroduce it.
            if _ln is None:
                _buf, _raw, _at = [], [], {}
                _k = i
                while _k < n:
                    if s[_k] == chr(92) and s[_k + 1:_k + 2] == '\n':
                        _k += 2
                        continue
                    if s[_k] == '\n':
                        break
                    _at[_k] = len(_raw)
                    _buf.append(s[_k])
                    _raw.append(_k)
                    _k += 1
                _ln = ("".join(_buf), _raw, _at, _k)
            _line, _raw, _at, _k = _ln
            _p = _at[i]
            _hd = _heredoc_delim(_line, _p)
            if _hd:
                _w0 = _p + 2 + (1 if _line[_p + 2:_p + 3] == '-' else 0)
                while _w0 < len(_line) and _line[_w0] in ' \t':
                    _w0 += 1
                if _line[_w0:_hd[1]] != _hd[0][0]:   # quoting was removed to get it
                    pend.append(_hd[0])
                    out.append(_line[_p:_hd[1]])
                    i = _raw[_hd[1]] if _hd[1] < len(_raw) else _k
                    continue
        if c == chr(92) and i + 1 < n:
            if s[i + 1] == '\n':
                i += 2
                continue
            out.append(c)
            out.append(s[i + 1])
            i += 2
            continue
        if not q and c in ("'", chr(34)):
            q = c
        elif q == chr(34) and c == chr(34):
            q = ''
        out.append(c)
        i += 1
    return "".join(out)


def _ansi_c_span(s, i):
    """Index past the `$'...'` at `s[i]`, or None.

    A backslash escapes the NEXT character inside one, so the `'` in `$'a\\'b'` is DATA.
    Read as an ordinary single quote it closed early and shifted every quote after it,
    turning an ordinary command into a refusal (#802).
    """
    if not s.startswith("$" + _SQ, i):
        return None
    j = i + 2
    while j < len(s):
        if s[j] == chr(92):
            j += 2
            continue
        if s[j] == _SQ:
            return j + 1
        j += 1
    return None


def _backtick_span(s, i):
    """Index past the `` `...` `` at `s[i]`, or None. Its body ends at its OWN
    delimiter, so a `)` or `}` inside closes nothing outer (#802)."""
    j = i + 1
    while j < len(s):
        if s[j] == chr(92):
            j += 2
            continue
        if s[j] == chr(96):
            return j + 1
        j += 1
    return None


_BASH_ESC_RE = re.compile(r"\\(?:([abeEfnrtv\\'\"?])|x([0-9A-Fa-f]{1,2})|u([0-9A-Fa-f]{1,4})"
                          r"|U([0-9A-Fa-f]{1,8})|([0-7]{1,3})|c(\\\\|.)"   # `\c\\` takes both
                          # `\x{…}`: every hex digit, masked to a byte, `}` optional (3.2 and 5.3, #1239)
                          r"|x\{([0-9A-Fa-f]*)\}?)", re.S)
_BASH_SIMPLE_ESC = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n",
                    "r": "\r", "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?"}
_BASH_BYTE_BASE = {5: 8, 7: 16}   # _BASH_ESC_RE groups whose value is masked to a byte


def _bash_ansi_c(body):
    """The body of a `$'...'` as bash decodes it: one left-to-right pass over bash's full
    escape set, an unknown escape kept as written, the string ended at a decoded NUL.
    _decode_escapes covers only what resolving a command word needs; the third reading
    needs `\\n` too, or `bash -c $'echo # x\\nrm -rf src'` reads as one comment (#1085)."""
    def _sub(m):
        if m.group(1):
            return _BASH_SIMPLE_ESC[m.group(1)]
        hexit = m.group(2) or m.group(3) or m.group(4)
        try:
            if hexit:
                return chr(int(hexit, 16))
            if m.lastindex in _BASH_BYTE_BASE:       # octal or `\x{…}`; `\x{}` is 0, a NUL that ends it
                return chr(int(m.group(m.lastindex) or "0", _BASH_BYTE_BASE[m.lastindex]) & 0xFF)
            c = m.group(6)[-1]                       # `\c\\` is control-backslash, 0x1C
            if c == "?":
                return chr(0x7F)
            # bash masks the first BYTE and keeps the rest: `\cĀ` is 04 80, not NUL.
            raw = c.encode("utf-8", "surrogatepass")
            return chr(raw[0] & 0x1F) + raw[1:].decode("latin-1")
        except ValueError:
            # `\U00110000` is past Unicode, but bash still emits bytes for it: deleting it
            # made `\U00110000#` a word-start comment and hid the rest of the line.
            return m.group(0)
    return _BASH_ESC_RE.sub(_sub, body).split(chr(0))[0]
_cmdword_on = [False]   # True while cmdword.is_file_mod runs: bash-exact reads marker_check skips
# #1113: _subst_bodies reads arithmetic by span end, not by counting `((` and `))`. Only the
# heredoc-free cut sets it, as a second reading beside the counter's: a cut text can only add
# a block, so this reading's own misreads (quotes are not modelled) cannot loosen main's.
_arith_span = [False]


def _past_cont(s, j):
    """j moved past any line continuations, while cmdword classifies (_cmdword_on). Bash joins
    them before it reads a heredoc operator and its word: `<<\\<nl> EOF` and `<<E\\<nl>OF` both
    delimit on EOF. Read raw, the delimiter never closed and its body swallowed the rest of a
    `bash -c` program (#1085 rounds 7 and 8)."""
    while _cmdword_on[0] and s.startswith(chr(92) + chr(10), j):
        j += 2
    return j


def _heredoc_delim(s, i):
    """The heredoc delimiter at `s[i]` and the index past its introducer, or None.

    Quotes and escapes in the word are syntax the shell removes before comparing
    terminator lines, so `<<'EOF'`, `<<"EOF"` and `<<\\EOF` all delimit on `EOF`. Not
    "drop every quote", though: a backslash makes the NEXT character literal, so
    `<<E\\"OF` delimits on `E"OF` and a bare `EOF` line does not end it. Bash accepts
    the operator attached to the word before it (`cat<<E`, `3<<E`), so no preceding
    character is required. Two `<<`s are not heredocs and the caller consumes both:
    `<<<` is a herestring, and inside `$(( ))` a `<<` is an arithmetic shift.
    """
    k = _past_cont(s, i + 1)           # `<\<nl><E` is `<<E` too while cmdword classifies
    if not s.startswith('<', i) or not s.startswith('<', k) or s.startswith('<', _past_cont(s, k + 1)):
        return None
    j = _past_cont(s, k + 1)
    strip = j < len(s) and s[j] == '-'
    if strip:
        j = _past_cont(s, j + 1)
    while j < len(s) and s[j] in ' \t':
        j = _past_cont(s, j + 1)
    d = []
    dq = ''
    # `<<''` delimits on the EMPTY line: the quotes are removed to get the terminator,
    # and removing them can leave NOTHING -- which is a delimiter, not the absence of
    # one, and reading it as absence scanned the body as live shell text (#802).
    w0 = j
    while j < len(s):
        c = s[j]
        if dq:
            if c == dq:
                dq = ''
            elif dq == chr(34) and _cmdword_on[0] and s.startswith(chr(92) + chr(10), j):
                j += 1                     # `"E\<nl>OF"` is EOF too; inside '…' bash keeps it
            elif dq == chr(34) and c == chr(92) and j + 1 < len(s) \
                    and s[j + 1] in (chr(34), chr(92), '$', chr(96)):
                j += 1
                d.append(s[j])
            else:
                d.append(c)
            j += 1
            continue
        if c == '$' and s[j + 1:j + 2] == chr(34):
            # `$"..."` is a locale TRANSLATION, so the `$` is a quoting prefix and the
            # delimiter is the quoted text -- exactly as `$'...'` is handled just below.
            # Keeping the `$` looked for `$EOF`, never closed the body, and the scan ate
            # the enclosing substitution's `)` (#802).
            j += 1
            continue
        if c == '$' and s[j + 1:j + 2] == chr(39):
            _e = _ansi_c_span(s, j)
            if _e is None:
                return None
            # Bash's whole escape set while cmdword classifies (_cmdword_on). Off for marker_check,
            # whose verdicts this must not change: its give-up on such a body is a block it keeps.
            # shortcut: `\xc3\xa9` decodes to two code points, not the one character bash's bytes
            # spell, as _decode_escapes does; cmdword detects such a delimiter instead (_byte_marks).
            d.append(_bash_ansi_c(s[j + 2:_e - 1]) if _cmdword_on[0] else _decode_escapes(s[j + 2:_e - 1]))
            j = _e
            continue
        if c in ("'", chr(34)):
            dq = c
            j += 1
            continue
        if _cmdword_on[0] and s.startswith(chr(92) + chr(10), j):
            j += 2                         # `<<E\<nl>OF` delimits on EOF (one pair per step: linear)
            continue
        if c == chr(92) and j + 1 < len(s):
            j += 1
            d.append(s[j])
            j += 1
            continue
        if c in ' \t\n;&|<>()':
            break
        d.append(c)
        j += 1
    return (("".join(d), strip), j) if (d or j > w0) else None


def _heredoc_body_end(s, nl, delims):
    """Index just past the bodies for `delims`, the first of which starts at `nl`.

    A body does not start at the introducer -- the rest of THAT line is still command
    text, and several bodies queue on one line -- so the skip happens at the newline,
    in introducer order. Only `<<-` strips leading tabs from the terminator: under a
    plain `<<` a tab-indented delimiter is body DATA, and ending the body there hands
    a later body `)` back as shell text.
    """
    k = nl
    for hd in delims:
        k = _heredoc_terminator(s, k, hd)[1]
    return k


# Set when cmdword's scan of an EXPANDING heredoc body gives up (#1093). The scan goes on
# past that body, and cmdword.is_file_mod blocks on the flag at any depth: bash runs the
# body, so a body the gate could not read is not one it may call clean.
_body_unread = [False]


# Set while cmdword runs when a body line, joined at its `\<nl>`s as bash joins an expanding
# body, is the delimiter while the line as read here is not: bash ends the body there and
# every reader here does not. cmdword.is_file_mod blocks on it; nothing reads a joined end
# (#1093 part 2).
_split_term = [False]


def _is_delim(line, d, strip):
    return (line.lstrip('\t') if strip else line) == d


def _odd_run(line):
    # The line ends in an odd backslash run: its last backslash escapes the newline.
    return (len(line) - len(line.rstrip(chr(92)))) % 2 == 1


def _heredoc_terminator(s, k, hd, detect=False):
    # (start of the terminator line, index past it) for the body starting at s[k], whose
    # delimiter is hd = (word, strip); both len(s) when the body never ends. detect: s is
    # _subst_bodies' joined text, so a split terminator still standing is one
    # _join_continuations could not join (#1093 part 2).
    cont = False                  # the previous line ended in an odd backslash run
    while k < len(s):
        e = s.find('\n', k)
        nxt = len(s) if e == -1 else e + 1
        line = s[k:len(s) if e == -1 else e]
        if _is_delim(line, *hd):
            return k, nxt
        odd = e != -1 and _odd_run(line)
        first = odd and not cont  # the first physical line of a joined logical line
        if detect and first:
            _note_split_term(s, k, hd)    # once per logical line, so the scan stays linear
        cont = odd
        k = nxt
    return len(s), len(s)


def _note_split_term(s, k, hd):
    if not _cmdword_on[0] or _split_term[0]:
        return
    j, last = _joined_line(s, k)
    # bash ends the body at the joined line; the readers here end it at its last
    # physical line only if that line is the delimiter itself -- then the ends agree.
    _split_term[0] = _is_delim(j, *hd) and not _is_delim(last, *hd)


def _joined_line(s, k):
    # (the logical line starting at s[k], its last physical line): physical lines joined at
    # each odd backslash run's last backslash, as bash reads an expanding heredoc body (an
    # even run is escaped backslashes and joins nothing).
    parts = []
    while True:
        e = s.find('\n', k)
        line = s[k:len(s) if e == -1 else e]
        if e == -1 or not _odd_run(line):
            parts.append(line)
            return "".join(parts), line
        parts.append(line[:-1])
        k = e + 1


def _plain_word(w):
    # No quote or backslash in a heredoc delimiter word: its body expands.
    return not any(c in w for c in "'" + chr(34) + chr(92))


def _body_joined(b):
    # An unquoted body as bash expands it (#1093): every backslash-newline removed, an
    # escaped backslash kept. The body is already bounded by its terminator line, so
    # joining it cannot move where any heredoc ends.
    return re.sub(r"\\(\\|\n)", lambda m: m.group(0) if m.group(1) == chr(92) else "", b)


def _heredoc_substs(b, out):
    # The `$( )` and backtick bodies in an EXPANDING heredoc body b (#1093). Quotes are text
    # there, and a backslash escapes only `$`, a backtick, a backslash or a newline. False
    # when one does not close inside the body, which bash cannot run either. The caller's
    # _arith_closes cache is kept: evicting it per body made the caller's scan quadratic.
    saved = list(_paren_matches)
    try:
        return _heredoc_substs_scan(b, out)
    finally:
        _paren_matches[0], _paren_matches[1] = saved


def _heredoc_substs_scan(b, out):
    i = 0
    while i < len(b):
        c = b[i]
        if c == chr(92):
            i += 2
        elif b.startswith("$((", i) and _arith_closes(b, i):
            # _arith_closes does not model quotes: `$((echo '))'); rm -rf src)` is a `$( )`
            # holding a subshell, and only bash can tell. A quote in the span gives up.
            if any(q in b[i:_paren_matches[1][i + 2] + 2] for q in "'" + chr(34)):
                return False
            i += 3                       # arithmetic: walked on, a `$( )` inside still runs
        elif c == "$" and b.startswith("{", i + 1):
            # `${v#'$(x '}`: a pattern's `'` quotes here, so the `$(` is text. Which `'` quote
            # is bash's call, so one inside `${…}` gives up; without one the inside is body.
            j = _param_span(b, i, True)
            if j is None or "'" in b[i:j] or not _heredoc_substs(b[i + 2:j - 1], out):
                return False
            i = j
        elif c == "$" and b.startswith("(", i + 1):
            j = _subst_body_end(b, i + 1)
            if j < 0:
                return False
            out.append(b[i + 2:j])
            i = j + 1
        elif c == chr(96):
            j = _backtick_span(b, i)
            if j is None:
                return False
            out.append(re.sub(r"\\([$`\\])", r"\1", b[i + 1:j - 1]))   # bash unescapes these
            i = j
        else:
            i += 1
    return True


# A reserved word at command position. Only `case`/`esac` change the paren reading; the
# rest keep the position a command one (`then case …`, `! case …`).
_CMD_WORDS = ("case", "esac", "then", "do", "else", "elif", "if", "while", "until", "time", "!", "{")
_RESERVED_END_RE = re.compile(r"(?=[\s;&|()<>]|$)")


def _keyword_re(words, join=""):
    tokens = (join.join(map(re.escape, word)) for word in words)
    return re.compile("(" + "|".join(tokens) + ")" + join + _RESERVED_END_RE.pattern)


_RESERVED_AT_CMD_RE = _keyword_re(_CMD_WORDS)
_TOKENS = _CMD_WORDS + ("in", "[[", "]]")
_TOKEN_RE = _keyword_re(_TOKENS)
# Only the raw double-quoted span reader needs joins, and only at keyword positions.
_CONTINUED_TOKEN_RE = _keyword_re(_TOKENS, r"(?:\\\n)*")


_PARAM_PATTERN_OP_RE = re.compile(
    r"!?(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+|[@*#?$!-])(?:\[[^]]*\])?[#%/^,]")


# Nesting the span readers below follow before answering "unreadable": past it the caller
# hands the command to the abandoned-scan probe instead of raising RecursionError, which
# refused a 1000-deep nesting bash runs (and main allowed).
_SPAN_MAX_DEPTH = 200


def _param_span(s, i, dq=False, _depth=0, continued_words=False):
    """Index past the `${...}` at `s[i]`, or None. Its parens are DATA -- `${X:-(}`
    prints `(` -- so a body scan counting them lost the body's `)`; quotes, escapes and
    substitutions inside are still syntax, so a quoted `}` closes nothing. Inside double
    quotes a `'` is literal."""
    if _depth > _SPAN_MAX_DEPTH:
        return None
    j, in_d = i + 2, False
    # ...except in a PATTERN (`#` `%` `/` `^` `,` operators), where bash quotes with `'`
    # inside double quotes too: `"${X//'"'/}"` strips a `"`.
    pat_op = _PARAM_PATTERN_OP_RE.match(s, i + 2) is not None
    while j < len(s):
        c = s[j]
        if c == chr(92):
            j += 2
            continue
        q = in_d or (dq and not pat_op)   # a local `"` quotes `'` even in a pattern
        if c == "$" and s.startswith("{", j + 1):
            e = _param_span(s, j, dq or in_d, _depth + 1, continued_words)
        elif s.startswith("$((", j) and _arith_closes(s, j):
            e = _paren_matches[1][j + 1] + 1
        elif c == "$" and s.startswith("(", j + 1):
            e = _subst_body_end(s, j + 1, _depth + 1, continued_words)
            e = None if e < 0 else e + 1
        elif c in "<>" and _cmdword_on[0] and not (in_d or dq) and s.startswith("(", j + 1):
            # `${v:-<(# })}`: a process substitution runs inside `${…}` and its `}` is its own
            # (#1085). Inside double quotes `<(` is plain text, as in _subst_bodies. cmdword
            # only: for marker_check this arm turned a give-up block into OK (Deviation 7).
            e = _subst_body_end(s, j + 1, _depth + 1, continued_words)
            e = None if e < 0 else e + 1
        elif c == chr(96):
            e = _backtick_span(s, j)
        elif c == "$" and s.startswith("'", j + 1) and not q:
            e = _ansi_c_span(s, j)
        elif c == "'" and not q:
            e = s.find("'", j + 1)
            e = None if e < 0 else e + 1
        else:
            if c == chr(34):
                in_d = not in_d
            elif c == "}" and not in_d:
                return j + 1
            j += 1
            continue
        if e is None:
            return None
        j = e
    return None


def _subst_body_end(s, start, _depth=0, continued_words=False):
    # Index of the `)` closing the `$(` whose `(` is at s[start], or -1. KEEP IN STEP WITH
    # cmdword._subst_end for the quote rules -- plus three it lacks, because this body is
    # scanned as a COMMAND and a `)` the shell does not read as the closer ended it early,
    # hiding everything after it: `"$(# )<nl>sh -c '…')"` ran its sh while the body read
    # as `# `. A word-start `#` comments to the newline; a heredoc body is data; and inside
    # `case … esac` a `)` at the case's own paren level ends a pattern list -- `case` only
    # at COMMAND position, where it is a reserved word (`echo case` is an argument). -1 when
    # no closer is found, which the caller treats as unreadable, never as empty.
    if _depth > _SPAN_MAX_DEPTH:
        return -1
    i, n, depth = start, len(s), 0
    in_s = in_d = False
    ws = False
    cmd = False                  # at a command word; s[start] is the `(`, which sets it
    cond = False                 # inside `[[ … ]]`, where no word is a command: `|| case ==`
    # One [paren depth, state] per open `case`. Only a pattern list's FIRST word can be
    # `esac`: the subject is a word (`case esac in`), and so is a pattern after `|` or a
    # leading `(` (`x|esac)`) -- reading either as the end truncated the body.
    # state: subj -> in -> start (a pattern list may begin) -> word -> cmd (its commands)
    heredocs, cases, arith, subs = [], [], 0, []   # subs: the depth each nested `$(`, `<(`, `>(` opened
    opener = -1                  # where the last unescaped `$`, `<` or `>` was read
    while i < n:
        ch = s[i]
        if in_s:
            in_s = ch != "'"
            i += 1
            continue
        if in_d:
            if ch == chr(92):
                i += 1
            elif ch == chr(34):
                in_d = False
            elif ch == "$" and s.startswith("{", i + 1):
                j = _param_span(s, i, True, _depth + 1, continued_words)   # `"${X:-"}"}"`: its inner `"` is no close
                if j is None:
                    return -1
                i = j - 1
            elif ch == chr(96):
                j = _backtick_span(s, i)      # `"`printf '"'`"`: its quotes are its own
                if j is None:
                    return -1
                i = j - 1
            elif ch == "$" and s.startswith("(", i + 1) and not (
                    s.startswith("$((", i) and _arith_closes(s, i)):
                # A nested `$(` opens fresh quoting: `"$(echo '"')"` has no closing `"` at
                # its `'"'`, and running on to it lost this body's end.
                j = _subst_body_end(s, i + 1, _depth + 1, continued_words)
                if j < 0:
                    return -1
                i = j
            i += 1
            continue
        if heredocs and ch == chr(10):
            i = _heredoc_body_end(s, i + 1, heredocs)
            heredocs, ws, cmd = [], True, True
            continue
        if ws and ch == "#" and not arith:
            nl = s.find(chr(10), i)
            if nl < 0:
                return -1
            i = nl
            continue
        if ch == chr(92):
            i += 2
            if s[i - 1:i] != chr(10):     # a line continuation keeps the boundary
                ws = cmd = False
            continue
        if s.startswith("((", i):
            arith += 1
            depth += 2
            i += 2
            ws = True
            continue
        if arith and s.startswith("))", i):
            arith -= 1
            depth -= 2
            if depth == 0 and continued_words:
                return i + 1             # `$((1 + ${v:-2}))`: this `))` closes the `$(` too
            i += 2
            ws = cmd = False
            continue
        if not arith and (s.startswith("<<", i) or continued_words and s.startswith("<", i)
                          and s.startswith("<", _past_cont(s, i + 1))):
            k = _past_cont(s, _past_cont(s, i + 1) + 1)
            if s.startswith("<", k):     # `<<<`, or `<\<nl><<` when continued
                i = k + 1
                ws, cmd = True, False
                continue
            hd = _heredoc_delim(s, i)
            if hd:
                heredocs.append(hd[0])
                i = hd[1]
                ws, cmd = True, False
                continue
        top = cases[-1] if cases and depth == cases[-1][0] else None
        token, end = "", i
        if ws and (cond or not arith and (cmd or top)):
            match = (_CONTINUED_TOKEN_RE if continued_words else _TOKEN_RE).match(s, i)
            if match:
                token, end = match.group().replace(chr(92) + chr(10), ""), match.end()
        if top and top[1] != "cmd" and ws and not arith and ch not in " \t\n":
            if top[1] == "subj":
                top[1] = "in"            # scanned on as an ordinary word
            elif top[1] == "in":
                if token != "in":
                    return -1
                top[1] = "start"
                i = end
                ws = False
                continue
            elif top[1] == "start":
                if token == "esac":
                    cases.pop()
                    i, ws, cmd = end, False, False
                    continue
                top[1] = "word"          # `x|case)`: an alternative, no command
                if ch == "(":
                    i += 1               # a pattern's optional leading paren
                    continue
        elif cond and token == "]]":
            cond = False
            i, ws, cmd = end, False, False
            continue
        elif ws and cmd and not arith:
            if token == "[[":
                cond = True
                i, ws, cmd = end, False, False
                continue
            if token and token not in ("in", "]]"):
                if token == "case":
                    cases.append([depth, "subj"])
                    cmd = False
                elif token == "esac":
                    if cases:
                        cases.pop()
                    cmd = False
                i = end
                ws = False
                continue
        if top and top[1] == "cmd" and s.startswith((";;", ";&"), i):
            i += 3 if s.startswith(";;&", i) else 2
            top[1] = "start"
            ws, cmd = True, False
            continue
        if ch == "$" and s.startswith("{", i + 1):
            e = _param_span(s, i, False, _depth + 1, continued_words)   # `${X:-)}`: its parens are data
            if e is None:
                return -1
            i, ws, cmd = e, False, False
            continue
        if ch == "$" and s.startswith("'", i + 1):
            e = _ansi_c_span(s, i)       # `$'it\'s'`: the escaped `'` closes nothing
            if e is None:
                return -1
            i, ws, cmd = e, False, False
            continue
        if ch == chr(96):
            e = _backtick_span(s, i)     # a backtick body is its own: its `)` closes nothing here
            if e is None:
                return -1
            i, ws, cmd = e, False, False
            continue
        if ch == "'":
            in_s = True
        elif ch == chr(34):
            in_d = True
        elif ch == "(":
            depth += 1
            j = i - 1                    # continuations skipped: `$\<nl>(` opens one too
            while j > opener >= 0 and s[j - 1:j + 1] == chr(92) + chr(10):
                j -= 2
            if opener == j:  # not an extglob's or an escaped one's: `f+()`, `f\$()` name functions
                subs.append(depth)
        elif ch == ")" and top:
            top[1] = "cmd"               # a pattern list ends; its command follows
            cmd = True
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return i
            if subs and subs[-1] == depth + 1:
                subs.pop()               # its `)` ends no word: `$(true)#tag` is one word, and
                i, ws, cmd = i + 1, False, False   # its `#` no comment (#1260)
                continue
        if ch in "$<>":
            opener = i
        ws = ch in " \t\n;&|()"
        if ch in ";&|(\n":               # not `)`: `$(true) case` is an argument
            cmd = not cond
        elif not ws:
            cmd = False
        i += 1
    return -1


_paren_matches = [None, {}]     # (string, {open index: close index}) for the last string


def _arith_closes(s, i):
    # Whether bash reads the `$((` at s[i] as arithmetic: its parens must close as one `))`.
    # shortcut: quotes are not modelled, so a quoted paren reads as unbalanced and the text
    # is scanned as a command -- the stricter reading.
    # The matches are found once per string: a scan from every opener was quadratic, and
    # 5000 nested `$((` outran the hook timeout, which the runner reads as ALLOW.
    if _paren_matches[0] is not s:
        m, stack, k = {}, [], 0
        while k < len(s):
            if s[k] == chr(92):
                k += 2                   # `\)` is no paren to bash either
                continue
            if s[k] == "(":
                stack.append(k)
            elif s[k] == ")" and stack:
                m[stack.pop()] = k
            k += 1
        _paren_matches[0], _paren_matches[1] = s, m
    close = _paren_matches[1].get(i + 2)
    return close is not None and s.startswith(")", close + 1)


def _arith_end(s, j):
    # The index just past the `))` that closes arithmetic opened by the `((` at s[j], else
    # None: bash reads `((` as arithmetic only when the inner `(` closes right before the outer
    # one's `)`; otherwise it is `(` + a subshell (`((true); cat …)`, O3). Quote-blind, like
    # _arith_closes, which is why this is a second reading, never the only one.
    return _paren_matches[1].get(j + 1) + 2 if _arith_closes(s, j - 1) else None


_bad_prefix = [None, []]       # (string, running count of the starts _arith_reliable refuses)
_UNMODELLED = ("'", '"', "`", chr(92), "$(", "${")


def _comment_start(s, k):
    # A `#` that can start a comment: at a word start. `16#f` and `$#` are arithmetic, not one.
    return s.startswith("#", k) and (k == 0 or s[k - 1] in " \t\n;&|()<>")


def _case_word(s, k):
    # `case` as the keyword at s[k]: a word of its own, so a name like `lowercase` is not one.
    return (s.startswith("case", k) and (k == 0 or not (s[k - 1].isalnum() or s[k - 1] == "_"))
            and s[k + 4:k + 5] in (" ", "\t", "\n"))


def _arith_reliable(s, j):
    # Whether the quote-blind match for the `((` at s[j] reads as bash does: nothing it does not
    # model -- a quote, backtick, comment, backslash, `$(`, `${` or `case` -- between its inner `(`
    # and that paren's close (the rest of s when it has none). Where one is, the span reading
    # reads that construct with the counter, as on main, and goes on: a quoted `)` or a case pattern's
    # `)` misread there cut a read-only `(( x = $(: ")") << 2 ))` as a heredoc and exposed a
    # quoted body to the redirect check. A running count keeps it O(1) per `((`.
    if _bad_prefix[0] is not s:
        run, acc = [0], 0
        for k in range(len(s)):
            acc += s.startswith(_UNMODELLED, k) or _comment_start(s, k) or _case_word(s, k)
            run.append(acc)
        _bad_prefix[0], _bad_prefix[1] = s, run
    _arith_closes(s, j - 1)              # builds the match table for s
    c = _paren_matches[1].get(j + 1, len(s))
    return _bad_prefix[1][c] == _bad_prefix[1][j + 1]


def _at_body_start(in_d, i, param_end):
    # Whether a newline starts the pending heredoc bodies: only outside "…" and outside `${…}`
    # -- bash reads a body only after the word ends (#1113). In both modes: marker_check would
    # otherwise skip a `$(…)` later in the `${…}`. Not `arith`: a bare `((true)` sticks it above 0 (O3).
    return not in_d and i >= param_end


def _pid_second(s, i):
    # The index of the `$` that pairs with the `$` at i as `$$` (the PID), else -1. A `\<nl>`
    # the joiner kept still joins, so it is looked past.
    j = i + 1
    while s.startswith(chr(92) + chr(10), j):
        j += 2
    return j if s.startswith("$", j) else -1


def _subst_bodies(s, spans=None):
    # (bodies, ok) for the `$(...)` and backtick substitutions in s, which run wherever
    # they appear -- inside double quotes too. Single-quoted regions are skipped (nothing
    # substitutes there), but a `'` inside double quotes is literal and opens nothing.
    # ok is False when a body's end cannot be found. KEEP IN STEP WITH
    # cmdword._command_substitutions -- which has no comment or heredoc model; this copy
    # needs one because a body found here is scanned as a COMMAND, and a `$( )` the shell
    # never runs (after a word-start `#`, or in a heredoc body) would be refused for text
    # that is only data. A body is data, and a `$( )` in it runs only when its delimiter is
    # unquoted: cmdword (_cmdword_on) reads those with heredoc rules (#1093); marker_check
    # skips every body, as on main. spans: the joined text, then each top-level heredoc
    # operator and body as (start, end).
    s = _join_continuations(s)   # `ca\<nl>se` is `case`: unjoined, its pattern `)` closed the body
    if spans is not None:
        spans.append(s)          # spans[0]: the joined text the spans after it index into
    out, i, n = [], 0, len(s)
    in_d = False
    ws = True                    # at a shell WORD start, where an unquoted `#` comments
    heredocs, expands, joined = [], [], []
    arith = 0                    # inside `(( ))`, where `<<` is a shift, not a heredoc
    span = _arith_span[0]        # #1113: arithmetic is everything before arith_end instead
    arith_end = 0
    carith = 0                   # a `((` the span reading cannot read: the counter's, for it alone
    param_end = 0                # inside `${…}` before this index: its `<<` and `#` are data
    pid_at = -1                  # the second `$` of a `$$` (the PID): `$${` opens no `${…}`
    while i < n:
        ch = s[i]
        if ch == "$" and i != pid_at:
            pid_at = _pid_second(s, i)
            if i >= param_end and s.startswith("{", i + 1):
                # Not skipped -- a `$( )` inside it still runs -- only marked: `${X:-<<E}`
                # registered a heredoc that swallowed every later body. Marked inside double
                # quotes too: a local `"` flips in_d, and `"${X:-" #$(…)"}"` commented out its body.
                e = _param_span(s, i, in_d)
                if e is None:
                    return out, False
                param_end = e
        if span:
            arith = carith > 0 or i < arith_end
        if heredocs and ch == chr(10) and _at_body_start(in_d, i, param_end) and not (span and i < arith_end):
            k = i + 1
            for delim, exp, joins in zip(heredocs, expands, joined):
                body_end, nxt = _heredoc_terminator(s, k, delim, detect=joins)
                if spans is not None:
                    spans.append((k, nxt))
                if exp and _cmdword_on[0] and not _heredoc_substs(_body_joined(s[k:body_end]), out):
                    _body_unread[0] = True
                k = nxt
            i = k
            heredocs, expands, joined = [], [], []
            ws = True
            continue
        if not in_d and ws and ch == "#" and not arith and i >= param_end:
            nl = s.find(chr(10), i)
            i = n if nl < 0 else nl
            continue
        if not in_d and s.startswith("((", i) and (not span or carith):
            if span:
                carith += 1
            else:
                arith += 1
            i += 2
            ws = True
            continue
        if span and not in_d and not arith and i >= param_end and s.startswith("((", i):
            # Outside `${…}` only: a `((` in `${v:-((}` is text, and its span hid a body (#1113).
            if not _arith_reliable(s, i):
                carith = 1               # read as on main, and the scan goes on (#1113)
                i += 2
                ws = True
                continue
            e = _arith_end(s, i)
            if e is not None:            # otherwise `(` + a subshell: read on as one `(`
                arith_end = e
                i += 2
                ws = True
                continue
        if span and i < arith_end and s.startswith("))", i):
            i += 2                       # inside the span: its `))` ends nothing early (O4)
            ws = False
            continue
        if arith and s.startswith("))", i):
            if span:
                carith -= 1
            else:
                arith -= 1
            i += 2
            ws = False                   # `$((1))#$(…)` is one word: its `#` comments nothing
            continue
        if not in_d and not arith and i >= param_end:
            if s.startswith("<<<", i):
                i += 3
                ws = True
                continue
            hd = _heredoc_delim(s, i)
            if hd:
                heredocs.append(hd[0])
                # Any quote or backslash in the word quotes it, and the body stays literal.
                expands.append(_plain_word(s[i + 2:hd[1]]))
                # Bash joins this body's lines when its word, with each unescaped `\<nl>` removed
                # (bash removes them before reading the word), holds no quote or backslash. The
                # test above sees `<<E\<nl>OF` as quoted when _join_continuations could not join
                # it (an apostrophe earlier); `<<'E'\<nl>OF` stays quoted (#1093 part 2).
                w = re.sub(r"(?<!\\)((?:\\\\)*)\\\n", r"\1", s[i + 2:hd[1]])
                joined.append(_plain_word(w))
                if spans is not None:
                    spans.append((i, hd[1]))
                i = hd[1]
                ws = True
                continue
        if ch == chr(92) and s.startswith(chr(10), i + 1):
            i += 2                   # a line continuation is removed, so the word boundary
            continue                 # before it still holds: `ok \<nl># $(…)` is a comment
        ws = not in_d and ch in " \t\n;&|()<>"
        if ch == chr(92):
            i += 2
            continue
        if ch == "$" and not in_d and s.startswith("'", i + 1):
            j = _ansi_c_span(s, i)
            if j is None:
                return out, False
            i = j
            continue
        if ch == "'" and not in_d:
            j = s.find("'", i + 1)
            if j < 0:
                return out, False
            i = j + 1
            continue
        if ch == chr(34):
            in_d = not in_d
            i += 1
            continue
        if s.startswith("$((", i) and _arith_closes(s, i):
            # Arithmetic, not a command: walked on, so a `$( )` nested in it is still found.
            if not span:
                arith += 1
            elif carith or (i >= arith_end and not _arith_reliable(s, i + 1)):
                carith += 1              # read as on main, and the scan goes on (#1113)
            elif i >= arith_end:
                arith_end = _arith_end(s, i + 1)
            i += 3
            continue
        # Otherwise bash falls back to `$(` + a subshell, which RUNS: `"$((( 1 < 2 )) &&
        # sh -c '…')"` ran its sh while this read it as arithmetic.
        if ch == "$" and i + 1 < n and s[i + 1] == "(":
            j = _subst_body_end(s, i + 1)
            if j < 0:
                return out, False
            out.append(s[i + 2:j])
            i = j + 1
            continue
        if ch in "<>" and _cmdword_on[0] and not in_d and s.startswith("(", i + 1):
            # cmdword only (_cmdword_on, Step 2): marker_check reads `<(` as text, as on main.
            # Process substitution: bash runs `<( )` and `>( )` bodies like `$( )`, and
            # finds their `)` the same way. Neither extractor returned them, so a body
            # behind `${v%)}` was cut short here too (#1085). Outside double quotes only,
            # where bash expands them. Read inside `(( ))` too: a bare `((` counts as
            # arithmetic even when bash runs it as two subshells (`((true); cat <(…))`),
            # and in real arithmetic the "body" is an expression, which can only add a block.
            # Inside `${…}` it still runs (`echo ${v:-<(rm -rf src)}` writes), so param_end
            # is not checked.
            j = _subst_body_end(s, i + 1)
            if j < 0:
                return out, False
            out.append(s[i + 2:j])
            i = j + 1
            ws = False           # `<(true)#$(…)` is one word: its `#` comments nothing
            continue
        if ch == chr(96):
            j = _backtick_span(s, i)     # `\`` inside one is escaped, not its end
            if j is None:
                return out, False
            out.append(s[i + 1:j - 1])
            i = j
            continue
        i += 1
    return out, True


_ESC_RE = re.compile(
    r"\\(?:x([0-9A-Fa-f]{1,2})"      # \xH, \xHH
    r"|u([0-9A-Fa-f]{1,4})"          # \uH .. \uHHHH
    r"|U([0-9A-Fa-f]{1,8})"          # \UH .. \UHHHHHHHH
    r"|0?([0-7]{1,3}))")             # \ooo, \0ooo


def _decode_escapes(text):
    # Decode the ANSI-C escapes bash decodes, at bash digit widths. Python
    # `unicode_escape` codec is NOT a stand-in: it demands exactly four digits after
    # \u and eight after \U, so bash short forms survived it unchanged and a module
    # name spelled lease_$-quoted-\u73-lot read as an unrelated string. Over-decoding
    # can only make more text match, so it adds blocks and never removes one.
    def _sub(m):
        hexit = m.group(1) or m.group(2) or m.group(3)
        try:
            return chr(int(hexit, 16) if hexit else int(m.group(4), 8))
        except ValueError:
            return ""
    return _ESC_RE.sub(_sub, text)


# marker_check's flatten pass spells a `)` it cannot pair this way. It splits like any
# operator run, reads as the end of a case pattern list, and nets zero depth -- and bash
# rejects `)()` everywhere, so no command bash runs can carry it. `)(` alone was used
# before #1119, but `a)(:)` is a valid arm, so _paren_closes could not tell them apart.
_UNPAIRED_CLOSE = ")()("


def _paren_closes(pairs):
    # How many `)` in each operator close a GROUP, for the piped-shell producers of both
    # cmdword and marker_check (#1119). A `case` pattern list ends at a `)` with no `(`, so
    # counting it as a closer cancelled an enclosing subshell: in
    # `printf P | ( case x in a) :;; esac; sh )` the `;` before `sh` then read as a
    # top-level separator, the pipeline reset, and `sh` was never seen as fed.
    # SAFE BY DIRECTION: this only ever returns FEWER closers than op.count(")"), so a
    # group stays open longer, which widens a producer and can never hide a pipe. A shape
    # the walk does not place falls back to op.count(")"), today's reading, and never to
    # "nothing closes from here on": that leaked one pipeline's producer into every later
    # one (`echo case; (printf ... | cat); printf hi | bash`, litmus, #1119).
    # A `case` with no `in` in its own segment (`case $(x) in`, a newline before `in`) waits
    # for the next segment holding `in`. Only a `case` at command position opens one: an
    # argument (`echo case a in b`) bound a frame and discounted its own group's `)`.
    # _UNPAIRED_CLOSE already nets zero, so it ends a pattern list without the discount.
    if not any("case" in seg for _, seg in pairs):
        return [op.count(")") for op, _ in pairs]    # no frame can open: one substring scan
    # The walk reads operators and their neighbours, never a word count: a segment's words
    # are split on blanks with no regard for quoting or comments, so no reading of them is
    # sound. Every #1133 rule only keeps a frame open longer than the walk before it, so it
    # returns no more closers.
    # st: one [in_pattern, paren_opened, inner_parens, list_empty] per open case
    out, st, pend, last = [], [], False, " "
    for op, seg in pairs:
        out.append(_case_op_closes(st, op, last))
        pend = _case_seg_step(st, op, seg, pend)
        last = seg[-1:] or op[-1:] or last
    return out


def _case_op_closes(st, op, last):
    # _paren_closes, one operator: its group closers, advancing the innermost case's state.
    # `last` is the character before the operator.
    n = op.count(")")
    if not st:
        return n
    top, unpaired = st[-1], op.startswith(_UNPAIRED_CLOSE)
    for k, ch in enumerate(op):
        if top[0] and ch in "()":
            n -= _case_pat_paren(top, ch, unpaired, op[k - 1] if k else last)
        elif not top[0] and op.startswith((";;", ";&"), k):
            top[:] = [True, False, 0, True]    # an arm end reopens the pattern list
    return n


def _case_pat_paren(top, ch, unpaired, before):
    # _case_op_closes, one paren in a pattern list: 1 when it ends the list closing no group.
    # A `(` opens the list (`(a)`) when nothing precedes it in the list (`in(a)`, `;&(a)`)
    # or after a blank or an arm end; one glued to a word -- `$(`, `$((`, `@(` -- nests, and
    # its `)` is a real closer, not the terminator (Kody, PR #1130). A list `(` misread as
    # nested keeps the frame open: it can only over-block.
    if ch == "(":
        if _pat_paren_nests(top, before):
            top[2] += 1
        else:
            top[1] = True
        return 0
    if top[2]:
        top[2] -= 1
        return 0
    discount = not top[1] and not unpaired    # the terminator, unless `(pat)` opened it
    top[:] = [False, False, 0, False]
    return discount


def _pat_paren_nests(top, before):
    # _case_pat_paren: a `(` nests unless it opens the list -- first in it, or after a blank
    # or an arm end -- and the list has no `(pat)` opener or nested group yet.
    return top[1] or top[2] or not (top[3] or before in " \t\n;&")


# Words that leave the next one at command position, where `case` is reserved:
# marker_check._CMD_OPENERS plus `coproc`, which takes a compound command. Not `function`:
# skipping its NAME also fired inside an array literal (`x=(function f case x in a)`) (litmus).
_CASE_OPENERS = ("!", "{", "if", "then", "elif", "else", "do", "while", "until", "time",
                 "coproc")


def _case_cmd_pos(w):
    # _case_in_index: the index of the first word in `w` at command position.
    k = 0
    while w[k:k + 1] and w[k] in _CASE_OPENERS:
        k += 1
        # `time -p case` / `time -- case` and `coproc NAME case` keep `case` reserved too.
        if w[k - 1:k] == ["time"]:
            while w[k:k + 1] and w[k].startswith("-"):
                k += 1
        # `coproc case case in` is read as `coproc NAME case` too, though bash takes it as
        # unnamed: telling the two apart needs to know the words are at command position,
        # which this walk cannot (litmus, #1133: array literals, arguments after `$(...)`).
        if w[k - 1:k] == ["coproc"] and w[k + 1:k + 2] == ["case"]:
            k += 1
    return k


def _case_in_index(w, pend):
    # The `in` that opens a case in words `w`: its index, -1 for a header still waiting for
    # it, None for no case here.
    k = _case_cmd_pos(w)
    if w[k:k + 1] == ["case"]:
        # The FIRST `in` past the subject: a quoted subject (`"$(dirname "$D")"`) is one
        # word to bash but several to a blank split.
        return w.index("in", k + 2) if "in" in w[k + 2:] else -1
    if pend and "in" in w:
        return w.index("in")
    return None


def _in_pattern_list(st):
    # _case_seg_step: the innermost open case is reading its pattern list.
    return bool(st) and st[-1][0]


def _esac_ends_case(st, op):
    # _case_seg_step: an `esac` word after operator `op` closes the innermost open case.
    return bool(st) and not (st[-1][0] and op.endswith(("|", "(")))


def _case_seg_step(st, op, seg, pend):
    # _paren_closes, one segment after operator `op`: opens/closes cases on its words;
    # returns the new `pend`.
    w = [t for t in re.split(r"[ \t\n]+", seg) if t]
    # `esac` right after a pattern list's `|` or `(` is a pattern, not the end: `a|esac|b)`,
    # as in marker_check._case_pattern_pairs (Kody, PR #1130). Read from the operator, so
    # no quote or comment in the words is counted; a missed end only over-blocks.
    if w[:1] == ["esac"] and _esac_ends_case(st, op):
        st.pop()
        w = w[1:]
    if w and _in_pattern_list(st):
        st[-1][3] = False                      # the pattern list has begun
    j = _case_in_index(w, pend)
    if j is None:
        return pend
    if j < 0:
        return True
    st.append([True, False, 0, j == len(w) - 1])
    if w[j + 1:j + 2] == ["esac"]:
        st.pop()
    return False


def _bn(t):
    """The basename as the filesystem looks it up (#1196, #1247). APFS looks names up
    case-insensitively, so `TOUCH`, `ENV` and `Python3` run touch, env and python3, and
    `LEASE_SLOT.PY` is lease_slot.py: the name is folded (_fold) wherever a program,
    interpreter or helper is recognised. Two kinds are NOT looked up on disk, so they
    keep their spelling: a name holding a glob character, which bash matches
    case-sensitively, and a bash builtin or keyword with no program of that name
    (_CASE_ONLY_WORDS: `EXEC` is not `exec`).

    One copy for both classifiers, so the marker forge guard (marker_check) and the
    design gate (cmdword) cannot disagree about which program a word runs. The contract:
    a re-cased program, interpreter or helper name gets the verdict its lowercase
    spelling gets wherever a classifier compares it as one, that spelling's over-blocks
    included, and folding never widens an allow. tests/test-marker-exec-casefold-1196.sh
    and tests/test-cmdword-casefold-1247.sh pin it."""
    b = t.rsplit("/", 1)[-1]
    if any(c in b for c in "*?["):
        return b
    f = _fold(b)
    # A path is looked up on disk even when it spells a builtin (/tmp/EXEC is /tmp/exec), but
    # a path spelling a keyword stays exact: bash never reads /opt/tools/IF as `if`.
    return b if f in _CASE_ONLY_WORDS and ("/" not in t or f in _SHELL_KEYWORDS) else f



# Bash builtins and keywords that macOS has no program for: re-cased, they are an unknown
# command, not the builtin (#1196). `command` and `time` are absent on purpose:
# /usr/bin/command and /usr/bin/time run what the builtins would.
_CASE_ONLY_WORDS = frozenset((
    "if", "then", "else", "elif", "fi", "case", "esac", "for", "select", "while", "until",
    "do", "done", "in", "function", "coproc", "exec", "eval", "builtin", "source", "export",
    "declare", "typeset", "local", "readonly", "set", "shift", "trap", "unset", "let",
    "enable", "shopt", "return", "exit", "break", "continue"))
_SHELL_KEYWORDS = frozenset((
    "if", "then", "else", "elif", "fi", "case", "esac", "for", "select", "while", "until",
    "do", "done", "in", "function", "coproc"))


def _fold_ascii(text):
    # Only the folds that land on ASCII (case, the st/ff/fi ligatures, long s), one
    # character at a time, so a character whose own fold is a letter (U+0345) still
    # bounds a word: a regex scan needs both this and _fold to stay wider (#1247).
    out = []
    for c in text:
        f = c.casefold()
        out.append(f if f.isascii() else c)
    return "".join(out)


def _folds(text):
    # The folded readings of text that differ from it; ASCII text has one, both folds agree.
    folds = {text.lower()} if text.isascii() else {_fold_ascii(text), _fold(text)}
    folds.discard(text)
    return folds


def _fold(text):
    # #1185: macOS APFS looks names up case-insensitively, so .claude/SKIP-LITMUS.local IS
    # skip-litmus.local there. Beyond ASCII case it folds 11 more characters to ASCII,
    # some to two or three letters (long s and Kelvin sign; sharp s to ss; the ff/fi/fl/st
    # ligatures). Measured on APFS over every code point whose case or normal form is
    # ASCII: casefold() maps all 11 and misses none. Markers are lowercase ASCII, so a
    # name is matched against the FOLDED text, folded once per lookup. Folding on every
    # volume is deliberate: on a case-sensitive one it only over-blocks a name no gate
    # reads (the trade the substring match already makes), and probing the volume would
    # read state the gated command itself can change. Fail closed.
    return text.casefold()
