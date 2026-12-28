"""Token-level file-modification classifier for the pre-implementation gate (#519 item 4).

WHY THIS EXISTS
The gate used to decide "does this Bash command modify files?" by running regexes
(r"\\bmv\\s", r"\\brm\\s", ...) against the RAW command string. `re.search` matches
anywhere, including inside quoted operands, so three read-only commands were blocked
in a single session:

    grep -nE 'rm |mv |truncate' script.sh    # the SEARCH PATTERN contains "rm "/"mv "
    bash -c 'echo "T3 (mv FAILS): ..."'      # an ECHO LABEL contains "mv "
    mv() { ...; }                            # a shell FUNCTION NAME

That matters beyond annoyance: the workaround is to reword until the regex stops
matching, which trains exactly the bypass reflex the gate exists to suppress.

WHAT CHANGES
Segment the command on unquoted control operators, tokenize each segment with shlex,
then compare token BASENAMES for EQUALITY against the verb set. A verb that appears
only inside a quoted string survives tokenization as ONE token (`rm |mv |truncate`),
which equals no verb. A verb in a real argument position is its own token and still
matches — so `sudo rm -rf src`, `env FOO=1 rm x`, and `nohup mv a b` stay blocked.
Scanning ALL tokens rather than a pinned command-word position is deliberate and
mirrors _scan_segment's rm/tee handling in pre-implementation-gate.sh: a wrapper
preamble must not be able to hide the verb.

FAILURE MODE IS TODAY'S BEHAVIOR, NOT MORE BLOCKING
On an unparseable command (unbalanced quote, dangling escape — the common shape is an
apostrophe in heredoc prose, see #365) this falls back to the original regexes. The
regexes are strictly WIDER than the token scan, so the fallback blocks at least as
much as before: fail-CLOSED is preserved, and a parse failure can never make this
change over-block relative to the code it replaces.

NOT SHARED WITH THE MARKER-FORGE DETECTOR
pre-implementation-gate.sh carries its own inline copy of _split_simple_commands for
the anti-forge guard. That detector answers a different question (does any token in
this segment NAME a gate marker), is the ADR 0006 security boundary, and has its own
regression suite. Unifying them would mean a large diff across that boundary to remove
a duplication that currently costs nothing. Unify if they ever need to change together
— not speculatively.
"""

import fnmatch
import io
import re
import shlex
import os
import sys

# shell_lex sits next to this file (#1085). The gate puts lib/ on sys.path before importing
# cmdword, but the self-check `python3 -I cmdword.py` does not: -I leaves the script's own
# directory off the path. Added after the stdlib imports above, so lib/ cannot shadow them.
_LIB_DIR = os.path.dirname(os.path.abspath(__file__))
if _LIB_DIR not in sys.path:
    sys.path.insert(0, _LIB_DIR)
import shell_lex  # noqa: E402

_SQ = chr(39)
_DQ = chr(34)
_BQ = chr(96)

# The original patterns, kept as the unparseable-command fallback.
FILE_MOD_PATTERNS = [
    # `sed` WHOLE, not just the `-i` spelling, for the same reason `git` below is
    # whole: this list stands in for the classifier, so it has to be WIDER than it.
    # The classifier blocks `sed -f -- -i file` (the `--` is -f's script operand, so
    # the `-i` behind it writes in place) and every other arrangement that puts -i
    # somewhere `\bsed\s+-i` cannot see. A narrower fallback is a fail-OPEN on exactly
    # the damaged-installation path this list exists for, and the self-check asserts
    # the superset relation rather than trusting this comment.
    r"\bsed\s",
    r"\btee\s",
    r"\bpatch\s",
    r"\bcp\s",
    r"\bmv\s",
    r"\brm\s",
    r"\bln\s",
    r"\binstall\s",
    # #519 additions must appear here too. This list is the UNPARSEABLE-command
    # fallback, so a verb missing from it fails OPEN on exactly the inputs the token
    # scan cannot judge — e.g. `dd if=/dev/zero of=src/x <<EOF` with an apostrophe in
    # the heredoc body would parse-fail and then classify as read-only.
    r"\btruncate\s",
    r"\bunlink\s",
    r"\brmdir\s",
    r"\bdd\s",
    # `git` WHOLE, not per-subcommand: this list stands in for the token classifier
    # when a command cannot be parsed, so it has to be WIDER than that classifier --
    # which blocks `git clean -fd`, `git restore .` and every unknown subcommand.
    r"\bgit\s",
    # A verb at END OF STRING (`echo hi | xargs rm`) and find -delete. The `\s` in
    # every pattern above requires something to follow the verb, and -delete names
    # no verb at all, so the classifier blocked both while this list allowed them.
    r"\b(?:tee|patch|cp|mv|rm|ln|install|truncate|unlink|rmdir|dd)$",
    r"-delete\b",
]

# Verbs that modify files by themselves. `sed` is absent — it only modifies with -i,
# and is handled separately below so a read-only `sed -n ...` stays allowed.
# truncate/unlink were in NEITHER the old regexes nor the first cut of this module, so
# `truncate -s 0 f` classified as a read. Token equality makes them safe to add: the
# `grep -nE 'rm |mv |truncate'` case from #519 keeps its pattern as ONE token.
_MOD_VERBS = frozenset(("tee", "patch", "cp", "mv", "rm", "ln", "install",
                        "truncate", "unlink", "rmdir", "dd"))

# Commands whose behaviour is decided by a SUBCOMMAND rather than by the command word.
#
# THE LIST IS OF READS, NOT OF WRITES. Listing the writing subcommands was tried and is
# an allowlist in a fail-CLOSED gate: anything unrecognised reads as safe, so a shell
# alias (`git -c alias.nuke="!rm -rf src" nuke`), an external `git-<helper>` on PATH, and
# a redirection token landing where the subcommand was expected all sailed through.
# Inverted, the unknown case blocks, which is the direction this gate exists to fail in.
# The cost is that a genuinely read-only subcommand missing from the list over-blocks --
# visible, and fixed by adding one name.
#
# THE OPTION LISTS ARE OF INERT OPTIONS, FOR THE SAME REASON. Listing the dangerous ones
# was tried too, and every round of review found another: `--output`, then `-c`, then
# `--paginate`, then `--textconv` and `--filters`, then the joined short `-ccore.x=y` that
# no exact match catches. Git's exec surface is config-driven and unbounded -- pager,
# external diff, textconv, clean/smudge filters, aliases, difftool, credential and ssh
# helpers -- so no list of dangerous spellings can ever be finished. Listing what is INERT
# terminates: an unrecognised option means the command is not cleared, and a genuinely
# harmless option missing from the list over-blocks visibly and is fixed by adding a name.
#
# The lists are split by REGION because the same spelling means different things either
# side of the subcommand: `-p` before it is `--paginate` (runs the configured pager),
# after it is `--patch`; `-c` before it injects config, after it is `git grep --count`.
#
# BOUNDARY, accepted deliberately: this judges what the COMMAND does, not what the
# repository is ALREADY configured to do. A clean/smudge filter in .gitattributes, a
# pre-commit hook, an fsmonitor hook or a `core.pager` in .git/config all run programs
# during a nominally read subcommand, and no option inspection sees them. Blocking every
# git command instead would take `git status` and `git diff` away for the whole time a
# review is pending without closing the class -- any program on the line could equally
# be a wrapper for a configured hook. What keeps this a boundary rather than a hole is
# that ARRANGING that configuration is itself a write this gate blocks: `git config` is
# not a read, and writing .gitattributes, .git/config or .git/hooks/* is a file
# modification by redirect or by verb.
#
# `argflags` are the global options taking a SEPARATE operand, so the operand is not
# mistaken for the subcommand (`git -C repo rm x`).
_DISPATCHERS = {
    "git": {
        "reads": frozenset((
            # Inspection.
            "status", "log", "show", "blame", "annotate", "grep", "shortlog",
            "reflog", "whatchanged", "describe", "cherry", "range-diff",
            "diff", "diff-tree", "diff-index",
            "ls-files", "ls-tree", "ls-remote", "cat-file", "for-each-ref",
            "count-objects", "rev-parse", "rev-list", "merge-base", "name-rev",
            "symbolic-ref", "var", "help", "version", "fsck",
            "verify-pack", "verify-commit", "verify-tag",
            "check-ignore", "check-attr", "check-ref-format", "check-mailmap",
            # Ref/index/remote plumbing that does not touch working-tree FILES, which is
            # the only thing this classifier judges.
            "add", "commit", "push", "fetch", "remote", "branch", "tag",
            "gc", "prune", "repack", "maintenance", "notes", "update-ref",
            # NOT `init`: `git init src/generated` creates a directory tree and files
            # under a path it takes as a plain operand.
            # NOT `config`, `bundle` or `archive`: each takes a destination path as a
            # plain operand (`git config --file src/x k v`, `git bundle create src/x`),
            # so they write working-tree files without matching any writeflag. A read
            # subcommand has to be read-only in EVERY mode, not just its common one.
            # NOT `difftool`/`mergetool` either: running a configured external program IS
            # what they are for, so no flag inspection can make them read-only.
        )),
        # Global options that neither name a program nor write a file. NOT `-c`,
        # `--config-env`, `--exec-path`, `-p`/`--paginate`.
        "globalopts": frozenset((
            "-C", "--git-dir", "--work-tree", "--namespace", "--no-pager", "-P",
            "--bare", "--no-replace-objects", "--no-optional-locks",
            "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs",
            "--icase-pathspecs", "--version", "--help",
        )),
        # Subcommand options that only shape or select output. NOT `-o`/`--output`
        # (writes a file), NOT `--ext-diff`/`--textconv`/`--filters`/`--extcmd`/`--tool`/
        # `--exec`/`--upload-pack`/`--receive-pack`/`-O` (each runs a configured program).
        "subopts": frozenset((
            # Shaping.
            "-p", "--patch", "-u", "--stat", "--numstat", "--shortstat", "--dirstat",
            "--summary", "--raw", "--name-only", "--name-status", "--oneline",
            "--graph", "--decorate", "--no-decorate", "--abbrev", "--abbrev-commit",
            "--no-abbrev-commit", "--pretty", "--format", "--date", "--color",
            "--no-color", "--column", "--porcelain", "-s", "--short", "--long",
            "-b", "--branch", "-v", "--verbose", "-q", "--quiet", "-z", "--null",
            "--word-diff", "--unified", "-U", "--no-prefix", "--src-prefix",
            "--dst-prefix", "--show-signature", "--stat-width", "--full-index",
            # Selection.
            "--cached", "--staged", "--merged", "--no-merged", "-a", "--all",
            "--follow", "-n", "--max-count", "--skip", "--since", "--until",
            "--author", "--committer", "--grep", "--reverse", "--first-parent",
            "--merges", "--no-merges", "--diff-filter", "--relative", "-M",
            "--find-renames", "-C", "--find-copies", "-w", "--ignore-all-space",
            "--ignore-space-change", "--ignore-blank-lines", "-R", "--exit-code",
            "-i", "--ignore-case", "-E", "--extended-regexp", "-F", "--fixed-strings",
            "-l", "--list", "--line-number", "--count", "-c", "-h", "-r", "-t",
            "-d", "-D", "--delete", "--contains", "--points-at", "--sort",
            "--show-current", "--show-toplevel", "--git-path", "--abbrev-ref",
            "--verify", "--symbolic", "--symbolic-full-name", "--show-prefix",
            "--is-inside-work-tree", "--is-bare-repository", "--sq", "--default",
            "-e", "--batch", "--batch-check", "--stdin",
            # NEITHER `--no-index` NOR `--no-ext-diff` is listed, deliberately.
            #
            # Both were added during PR #548 to clear a false block on
            # `git diff --no-index a b`, and the attempt walked down three rungs before
            # being abandoned: `--no-index` alone still lets a configured
            # `diff.external` driver run, so it was gated behind a co-required
            # `--no-ext-diff` -- and `--no-ext-diff` disables only EXTERNAL DRIVERS,
            # while git additionally enables TEXTCONV by default for no-index diffs, so
            # repository attributes plus a configured `diff.<driver>.textconv` still
            # execute an external command (builtin/diff.c). Each fix uncovered the next
            # escape hatch in the same feature.
            #
            # A false block on a read costs one lease use and is recoverable; a
            # classifier that calls an arbitrary-command path read-only is not. Whoever
            # revisits this needs to enumerate EVERY git mechanism that can execute a
            # configured program from a diff -- external drivers, textconv, and any
            # future sibling -- not just the one the last report named. Tracked as a
            # follow-up rather than guessed at again here.
            # Ref/index/remote operations that this classifier already calls reads.
            "-m", "--message", "--amend", "--no-edit", "--allow-empty", "--no-verify",
            "-A", "--update", "-f", "--force", "--force-with-lease", "--set-upstream",
            "--tags", "--prune", "--dry-run", "--depth", "--recurse-submodules",
            "--no-ff", "--ff-only", "--track", "--no-track", "-S", "--gpg-sign",
            # Spellings recorded in use (#1630). A joined short is listed WHOLE, and only
            # when every letter in it is listed above: `_all_inert` does not decompose one.
            "--heads", "--is-ancestor", "--is-shallow-repository",
            "--git-common-dir", "--left-right", "--others", "--ignored",
            "--exclude-standard", "--no-renames", "--no-patch",
            "-sb", "-vv", "-nE", "-lE", "-ln", "-niE",
        )),
        "argflags": frozenset((
            "-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path",
            "--super-prefix", "--config-env",
        )),
        # READ-ONLY MODE of a subcommand that is not a read (#962). `worktree` stays out
        # of "reads" because `worktree add/move/remove/prune` write; only `worktree list`
        # is cleared, and only with these exact tokens after it, so a positional, `--`,
        # an expansion or any other option blocks. It may page through `pager.worktree`,
        # exactly as `git log` pages through `core.pager`: the configured-program
        # BOUNDARY at the top of this table, and git pages only when stdout is a
        # terminal, which a gated Bash call's stdout is not.
        # NOT `stash list`/`stash show`: they run `git log`/`git diff` internally, which
        # honour configured programs (log.showSignature, textconv). NOT `config --get`:
        # clearing it means re-implementing git's option parser (operand arity, the
        # first key ending the options, globs and expansions shifting arguments), the
        # same trap as `--no-index` below. Both stay blocked.
        "readmodes": {
            "worktree": ("list", frozenset(("--porcelain", "-z", "-v", "--verbose"))),
        },
    },
}
# Interpreters that EXECUTE a string operand. Tokenizing reduces `bash -c 'rm -rf src'`
# to the single token `rm -rf src`, which equals no verb — so without recursing into the
# operand this classifier would ALLOW a real write that the old regexes caught. That is
# a fail-open, and it is the one direction this change must never move in. The operand
# is real shell source, so it is re-classified as shell source.
#
# Gated on the command word being a SHELL, deliberately: `-c` means "execute this
# string" only for a shell. `grep -c 'rm ' f` is a COUNT flag, and recursing there would
# resurrect exactly the quoted-operand false positive this module exists to remove.
_SHELLS = frozenset(("sh", "bash", "zsh", "dash", "ksh", "mksh", "ash"))
# su/runuser also take `-c <program>` and hand it to a shell, so their operand is
# executable text too. Kept separate from _SHELLS because they are wrappers first.
# flock and script belong here for the SAME reason and were missed when they were added
# as wrappers: a wrapper entry only covers the argv form. util-linux spells the other
# half `flock FILE -c 'rm -rf src'` and `script -c 'rm -rf src' /dev/null`, where the
# whole command is ONE token that equals no verb -- so closing the argv form alone left
# the string form open. Any launcher added to _WRAPPERS must be checked for a -c form.
_DASH_C_RUNNERS = _SHELLS | frozenset(("su", "runuser", "flock", "script"))
# Bound the recursion. Depth is only reached by genuinely nested `bash -c 'bash -c ...'`
# or nested substitutions; the cap stops a hand-crafted bomb from stalling a PreToolUse
# hook. Hitting the cap returns the regex verdict (wider), never "allow".
_MAX_DEPTH = 4

# Bound the WIDTH, the sibling of the depth cap above and for the same reason. The -c scan
# is O(tokens^2) by construction: it refuses the per-flag arity table (that table fails
# OPEN when wrong), so every runner rescans every later c-looking option. Deduping the
# candidates removes the repeated RE-classification but not the rescan, and the residual
# still crosses the hook timeout -- 100KB of `sh -cx` pairs takes ~7s against a 5s
# PreToolUse timeout, and a timeout kills the hook with NO decision on stdout, which the
# harness reads as allow. Budgeting tokens rather than bytes is what keeps a legitimately
# long command safe: a 20KB `python3 -c '<script>'` is THREE tokens, because the script is
# one quoted word; only thousands of SEPARATE words reach this bound. Charged cumulatively
# across every segment and every recursion level, so many small segments cannot sum past
# it the way a per-segment cap allowed.
#
# Exhaustion returns True (BLOCK), and deliberately NOT the regex verdict the depth cap
# returns. The depth cap is reachable by honest nesting, so degrading to a wider verdict
# fits. 4000 separate words in one command is not honest shape, and "wider" is not "safe"
# here: the padding is attacker-chosen, so a payload spelled to miss the regexes and
# padded past the budget would be waved through. Blocking is the only branch that cannot
# be aimed. Worst measured cost at this bound is ~0.35s, a 14x margin under the timeout.
_MAX_SCAN_TOKENS = 4000

# And bound the raw SIZE, because the token budget alone does not terminate the attack --
# it only reprices it. Below the token bound the remaining cost is linear (normalize,
# tokenize, regex), so padding still buys time without ever reaching the token cap. One
# O(1) length test closes that, and it has to come FIRST -- every later bound charges for
# work already done. 64K is ~250x the longest command this repo has ever issued.
#
# CHARACTERS, not bytes, and the name says so. Every cost this bounds is per-character:
# Python strings index by character, so shlex, the regexes and the segment walk all scale
# with len(), and a 4-byte character costs exactly what a 1-byte one costs here. Bytes are
# the right unit only for the pre-parse guard in pre-implementation-gate.sh, whose cost is
# JSON decoding of the raw payload -- it uses wc -c for exactly that reason. Naming this
# one BYTES while comparing len() invited the conclusion that multi-byte padding slips
# past a 4x wider door than intended; worst measured shape at this bound is 0.7s.
_MAX_CMD_CHARS = 65536

# Reset by every _depth == 0 entry, so the public entry point is self-contained; the gate
# runs as a one-shot subprocess and the test suite drives it through is_file_mod().
_scan_budget = [0]

# Per-segment memo for the stdin-reader test inside _piped_shell_producers, cleared beside
# the budget above. The expansion-aware readings re-walk the same stages, and repeating a
# pure text test on identical text is not work worth charging -- see the call site (#553).
_stdin_memo = {}
# Every segment the test above looked up, hit or miss, cleared beside _verdict_memo: a cached
# verdict records all it used, since the heredoc-free pass drops entries it made (#1093).
_stdin_used = []

# _lex_bodies' lexer result per text, cleared by each depth-0 is_file_mod call. shell_lex reads
# only the text and _cmdword_on, which is_file_mod holds fixed, so the three readings and every
# recursive body reuse one scan instead of repeating it (#1085).
_lex_memo = {}

# Set by _defuse_comments when it meets a `#` immediately after a `)` -- see there.
# Read and cleared by is_file_mod, which answers the ambiguity by fail-CLOSED fallback
# rather than by a fourth guess about what the paren was.
_paren_hash_ambiguous = [False]

# A shell function NAME is any word free of the metacharacters that would end it -- bash
# accepts `f-x`, `f.x`, `my:fn`, none of which an identifier charset matches, and all of
# which run. The charset below is stated as the exclusion so it cannot drift behind the
# next punctuation someone puts in a function name; over-matching only ever widens a
# fail-CLOSED test. Quotes and `$` are deliberately left INSIDE it (so `function "f" {`
# and `function $n {` match) and it therefore contains no quote character -- the gate's
# twin lives inside a single-quoted shell block where an apostrophe would end the program.
# Words that OPEN and CLOSE a compound command. A compound command is ONE pipeline stage no
# matter how many separators live inside it, so `printf 'rm -rf src' | if true; then bash; fi`
# and `... | for x in 1; do bash; done` both run the piped program -- verified -- while their
# internal `;` looked like the end of the pipeline. `{`/`}` are the same idea and were the
# first spelling found; braces alone were not the family. Counted as whole WORDS, so
# `"${VAR}"` and a file named `done` are not read as grouping.
_GROUP_OPEN = frozenset(("{", "if", "for", "while", "until", "case", "select"))
_GROUP_CLOSE = frozenset(("}", "fi", "done", "esac"))
# Words that occupy command position without being a command, so the leading-run walk must
# step OVER them to reach a nested opener behind one.
# ...and the PIPELINE PREFIXES, for the same reason: bash allows `time`, `time -p` and `!`
# in front of a compound command, and stopping on one left `time if true; then ...; fi | bash`
# counting no opener while its `fi` still closed.
_GROUP_CONNECT = frozenset(("then", "do", "else", "elif", "time", "-p", "!"))

# COMMAND POSITION, derived from the compound-command keyword sets rather than hand-listed,
# because a hand-listed subset is exactly how `if function f { bash; }; then ...` slipped:
# `then`, `do` and `else` were listed while `if`, `while`, `until`, `!` and `time` were not.
# Anything that can precede a command WITHOUT being one belongs here, and the two sets
# already enumerate that for the depth walk -- so they are the single source, and adding a
# keyword to them extends this too. The trailing repetition covers stacked prefixes
# (`time -p function f { ... }`, `! if ...`).
_CMD_POS_LEAD = (r"(?:\b(?:"
                 + "|".join(sorted(w for w in _GROUP_OPEN | _GROUP_CONNECT if w.isalpha()))
                 + r")\b|!|(?<![\w-])-p\b)")
# ONE prefix, not a repeated group. The `(?:\s*LEAD)*` this used to carry was redundant --
# any single preceding prefix already establishes command position, and `-p` and `!` are
# themselves LEAD alternatives, so `time -p function f` and `! if ...` still match -- and
# it was CATASTROPHIC: 4,000 valid `!` prefixes took 5.4s, past the 5s hook timeout whose
# failure mode is ALLOW. A regex that is correct but too slow is indistinguishable from a
# regex that is wrong, at this boundary.
# A newline is an anchor AND whitespace, so `[\n...]\s*` rescanned a newline run from every
# newline in it -- quadratic (#1095). The newline anchor takes only horizontal whitespace
# after it: the LAST newline of a run still reaches the target, so the same commands match.
# KEEP IN STEP WITH the gate's copy.
_CMD_POS = r"(?:(?:^|[;&|(){}]|" + _CMD_POS_LEAD + r")\s*|\n[^\S\n]*)"
# The same idea for the `name()` form, which cannot sit behind a group CLOSER or a
# pipeline prefix -- `} f(){` and `! f(){` are not definitions, and admitting them cost
# extra over-blocks and closed nothing. Openers, the case-pattern terminator, and reserved
# words only.
# Anchored at the START of a shell word, not `\b` (#825): a reserved word glued inside a
# longer word (`a[then-` repeated) anchored at every repeat and made _FUNC_DEF_RE quadratic,
# a fail-OPEN at the hook timeout. The excluded set is _FUNC_NAME's, so the scan is linear.
# A keyword right after a backtick is read in _has_indirection. KEEP IN STEP WITH the gate's copy.
_CMD_POS_KWS = (r"(?:" + "|".join(sorted(w for w in _GROUP_OPEN | _GROUP_CONNECT if w.isalpha()))
                + r")\b")
_CMD_POS_WORDS = r"(?<![^\s;&|()<>{}])" + _CMD_POS_KWS
# A backtick a reserved word follows -- the anchors `\b` gave it. See _has_indirection.
_BACKTICK_KW_RE = re.compile(chr(96) + r"(?=" + _CMD_POS_KWS + r")")

_FUNC_NAME = r"[^\s;&|()<>{}]+"

# A function-definition header in COMMAND POSITION: `mv() {`, `rm ( ) {`, and the same
# behind a reserved word, a group opener, or a case PATTERN terminator -- the bare `)`
# of `case x in x) f(){ bash; };; esac` puts the next word in command position just as
# `;` does. `if true; then f(){ bash; }; ...` and
# `{ f(){ bash; }; ... }` define one just as a leading `;` would, and anchoring on separators
# alone missed every such spelling. Shares _CMD_POS_WORDS with the keyword form so the two
# cannot drift apart again. Group 1 keeps the
# whole leading prefix, so the `\1` substitution in _normalize still preserves the segment
# structure around the header it strips.
# `PIDS=()` is an empty ARRAY ASSIGNMENT and never a function definition -- bash, sh, zsh,
# dash and ksh all reject `a=b() { ...; }` -- so the header pattern must not read it as one.
# It used to, which fired the indirection branch on ordinary shell and dropped the structured
# scan wholesale (#813). STRICT assignment shape only, and written to fail on quotes so zsh's
# quoted `'a='() { ...; }` -- the one spelling any shell accepts -- is still a header in the
# raw text. KEEP IN STEP WITH the gate's _ASSIGN_NOT_FUNC.
# The subscript body is BOUNDED, not `*`: `[^\]]` does not exclude `;`, so an unterminated
# `[` let the lookahead rescan the whole REST of the command at every separator the prefix
# alternation matches -- quadratic, and this gate fails OPEN on its timeout. Measured on
# this compiled pattern against `"a[;" * n`: unbounded 3.9 -> 15.1 -> 59.1ms as n doubles
# (4x per doubling), 434ms at 65KiB; bounded 0.36 -> 0.72 -> 1.42ms, 4.1ms at 65KiB --
# linear, and level with the pre-#813 pattern. (434ms is well inside the 5s hook budget, so
# the reporter's "exceeds the timeout at sub-65KiB" overstated it; the growth curve is the
# defect, and a longer command rides it up to a fail-OPEN.) 64 is far above any real
# subscript (`@`, `*`, `0`, `$i`, `$((i+1))`), and overrunning it fails the NEGATIVE
# lookahead -- the word stays a header candidate -- so the bound can only ever over-block,
# never open a bypass; 6480 generated inputs differ in 480 verdicts, all that way, none the
# other. KEEP IN STEP WITH the gate's copy.
_ASSIGN_NOT_FUNC = r"(?![A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]{0,64}\])?\+?=\s*\(\s*\))"
# The newline anchor is split out as in _CMD_POS (#1095). sub(r"\1") keeps the prefix verbatim,
# so starting at the run's last newline rather than its first leaves the same text.
_FUNC_DEF_RE = re.compile(r"(^|[;&|{()]\s*|\n[^\S\n]*|" + _CMD_POS_WORDS + r"\s*)"
                          + _ASSIGN_NOT_FUNC + _FUNC_NAME + r"\s*\(\s*\)")
# The third reading (#1085) drops fewer headers: a name holding a backtick, backslash, quote or
# `$` is not a name bash would define, and _FUNC_NAME allowed all of them. In a quoted program
# not yet decoded, ``echo `echo )`\nf() { :; }`` (with `\n` still two characters) let it take
# `` `\nf() `` as a header and delete the closing backtick, unbalancing the rest of the
# program and hiding the write after it. Dropping less leaves more to classify.
_FUNC_DEF_LEX_RE = re.compile(_FUNC_DEF_RE.pattern.replace(_FUNC_NAME, r"[^\s;&|()<>{}`\\'\"$]+"))
if _FUNC_DEF_LEX_RE.pattern == _FUNC_DEF_RE.pattern:
    raise RuntimeError("_FUNC_DEF_LEX_RE: _FUNC_NAME not found in _FUNC_DEF_RE")

# Constructs that let a NAME stand for something other than itself, IN THIS COMMAND.
# `source` is deliberately absent: it costs 162 over-blocks against the 85 the rest of this
# rule costs, and it does not close the family it belongs to -- a function can equally arrive
# from ~/.bashrc or an exported environment function, neither of which any command text
# reveals. A definition made OUTSIDE the command is the ADR 0006 residual, stated not chased.
# The `function` KEYWORD form defines a function without any `()`, so _FUNC_DEF_RE alone
# missed `function f { bash; }`. Matched against the QUOTE-SQUEEZED copies too, because the
# shell concatenates adjacent quoted runs -- `ev"al" ...` runs eval while the raw text holds
# no contiguous `eval`. The keyword branch requires only the KEYWORD and a name, not a `{`:
# a function body is any compound command, so `function f (( ... ))` and `function f [[ ... ]]`
# define one just as `function f { ... }` does, and enumerating the body shapes is the same
# arity guess this module refuses elsewhere. `function` followed by a word is already a
# definition; the body shape adds nothing.
#
# What the branch DOES require is that the keyword sit in COMMAND POSITION, because
# `function` is also an ordinary word: matching it anywhere costs 95 over-blocks against
# a real 34,758-command corpus (`grep function file | ...`), and this anchor brings that
# to 33 while closing every shape above. That is a STRUCTURAL restriction, not a guess
# about the body -- the shell decides command position, and the separators are finite.
# KEEP IN STEP WITH the gate's _INDIRECTION_RE.
# `hash -p PATH NAME` binds NAME to PATH for the rest of the shell, which is the same
# re-pointing `alias` does. NO PREFIX GRAMMAR AND NO OPTION SEARCH -- both were written,
# both were defeated repeatedly, and both were DELETED rather than refined again.
#
# The prefix went first. Anchoring on command position meant modelling everything bash
# allows in front of a builtin -- `FOO=x`, `A+=x`, any number of them, a leading
# redirection, `builtin`, `command`, `command --`, `command -p` -- and three consecutive
# review rounds each closed one and left the next. Removing the anchor measured ZERO
# further over-blocks: the grammar had been buying bypasses and nothing else.
#
# The `-p` search went the same way. Unbounded it backtracked catastrophically -- 7.2s on a
# valid 59KB command against a 5s hook timeout whose failure mode is ALLOW, so the REGEX was
# the fail-open. Bounded to 120 characters it was defeated by 121 spaces, because bash
# ignores horizontal whitespace. Any bound in CHARACTERS is a guess at how far an option may
# sit from its verb. Matching the word alone costs 69 over-blocks (1,509 against 1,440 at the round it was measured,
# measured on the same corpus), has no bound to defeat and nothing to backtrack.
# `\b` keeps `hashlib` out; `git hash-object` is in, and is part of that 69.
_HASH_REMAP = r"\bhash\b"
# `BASH_CMDS` is the hash table itself, exposed as a writable associative array: assigning
# to it binds a NAME to a path exactly as `hash -p` does, without ever naming the builtin.
# Verified executing. The subscript is not parsed -- an assignment to this array at all is
# the signal, and there is no read-only spelling of it worth distinguishing.
# ...and by WORD too (#1068): the whole-array forms (`=(`, `+=(`, `declare -A`) and
# `BASH_ALIASES` re-point a name without that subscript. The old branch stays beside it.
# KEEP IN STEP WITH marker_check._BASH_TABLES_SRC.
_BASH_CMDS_RE = (r"\bBASH_CMDS\s*\["
                 r"|(?<![\w/.-])(?:[-+][A-Za-z]+)?BASH_(?:CMDS|ALIASES)(?![\w/.-])")
# zsh's writable tables do the same job (#1055): `functions`/`dis_functions` hold function
# bodies, `commands` the hash table. The WORD, because every assignment form takes effect
# (`[k]=`, `+=(`, `=(`, `set -A`, `${(AA)name::=...}`); an option letter may be attached
# (`set -Acommands`, `set +Acommands`); a path segment is not the parameter. Mirrored here
# because a re-pointed name can be the pipe receiver this classifier resolves, exactly as with
# BASH_CMDS. KEEP IN STEP WITH marker_check._ZSH_TABLES_RE.
_ZSH_TABLES_RE = r"(?<![\w/.-])(?:[-+][A-Za-z]+)?(?:(?:dis_)?functions|commands)(?![\w/.-])"
_INDIRECTION_RE = re.compile(r"\b(?:eval|alias)\b"
                             r"|" + _CMD_POS + r"function\s+" + _FUNC_NAME
                             + r"|" + _HASH_REMAP
                             + r"|" + _BASH_CMDS_RE
                             + r"|" + _ZSH_TABLES_RE)


# DELIBERATE ASYMMETRY with marker_check (#1052): marker_check lets the NAME() header (and,
# since #1055, the zsh-tables word) read only the introducer line of a `python3|node [-] <<'D'`
# stdin-program command. This copy feeds is_file_mod, which blocks only while a design review
# is pending, and keeps reading the whole command. Revisit if a file-mod over-block of that shape is reported.
def _has_indirection(cmd):
    """Does this command let a NAME stand for something other than itself?"""
    # BOTH the raw text and the NORMALIZED text. The pipeline walk runs on the normalized
    # copy, where a backslash-newline continuation has been rejoined and `${IFS}` restored to
    # whitespace -- so `ha\<newline>sh -p ...` and `hash${IFS}-p${IFS}...` are indirection the
    # walk can see while the raw text spells neither. Asking only the raw text left both
    # open; asking both cannot subtract a match and measured no further cost.
    # _FUNC_DEF_RE also reads a copy where a keyword-led backtick is `;` (#825): a backtick
    # opens a substitution (`` `if f(){ ``) but is also a name character, so the anchor
    # cannot take it without the quadratic. KEEP IN STEP WITH the gate's _header_search.
    return any(_INDIRECTION_RE.search(v) or _FUNC_DEF_RE.search(v)
               or (chr(96) in v and _FUNC_DEF_RE.search(_BACKTICK_KW_RE.sub(";", v)))
               for text in (cmd, _normalize(cmd, strip_headers=False))
               for v in _shell_variants(text))


# NOT CLOSED, deliberately: a producer that ASSEMBLES its payload rather than stating it --
# `P='rm -rf src'; printf '%s' "$P" | bash`, and the split-operand `printf '%s%s' r
# 'm -rf src' | bash` the issue itself calls unrecoverable. A rule keyed on "the producer
# expands a variable this command assigns" was written and measured: it closes the first
# spelling and costs 386 over-blocks (1.1% of a real 34,758-command corpus), while leaving
# the second -- and every runtime-assembled spelling -- open. Closing the CLASS needs an
# interpreter, not a tokenizer. Stated as an ADR 0006 residual instead. See ADR 0032.

# Preambles that RUN the command that follows them. Peeling these finds the real verb
# without scanning every token: scanning all tokens catches `sudo rm -rf src` but also
# misreads `grep dd notes.txt` and `echo rmdir`, where the verb is plain data. Peeling
# gets both right, which pinning the command word alone does not.
# Kept in step with _WRAPPER_CMDS in pre-implementation-gate.sh: a launcher missing
# from ONE of the two lists is a fail-open in that half. `coproc` and `function` are
# handled separately below (they are keywords whose command word cannot be located
# reliably).
# KEEP IN STEP WITH the gate's _WRAPPER_CMDS -- a launcher missing from either list is a
# hole in that half. `watch` was missing from both: `watch --exec rm -rf src` resolved its
# command word to `watch` and read as a plain observation, which the raw regex it replaced
# had caught. `flock` and `script` were missing for a REASON THAT DID NOT HOLD: they were
# recorded as omitted to avoid a false positive, but membership here selects the
# conservative all-token regime (see _runs_mod_verb), which needs no per-flag arity and
# leaves `flock lock npm test` allowed -- while their absence made
# `flock /tmp/x.lock rm -rf src` resolve to `flock` and read as read-only, a write the
# raw regex they replaced had caught. A wrapper omitted on a stated rationale is still an
# allowlist entry, and this is the fourth one in this file to have been a fail-open.
#
# The PRICE of membership, uniform and pre-existing: the wrapped regime scans every
# token, so a verb NAME sitting in a wrapped command's data is read as the verb --
# `flock lock grep rm notes.txt` blocks, exactly as `sudo grep rm notes.txt` and
# `timeout 5 grep rm notes.txt` already did. It is not a flock/script quirk and it is not
# fixable by a narrower regime for these two: locating the command word past a launcher
# preamble needs per-flag arity, and that table fails OPEN (see _runs_mod_verb). The
# over-block is the fail-CLOSED side, it is asserted in the tests so it stays deliberate,
# and it costs one `--` or one shell quote to work around.
#
# RESIDUAL, stated rather than half-chased: this is an enumeration, so a launcher nobody
# has listed still resolves to itself and reads as read-only. The family does not close
# (`taskset`, `prlimit`, `uv run`, `poetry run`, ...), and the
# fail-closed inversion -- treat an UNKNOWN command word as conservative -- is exactly
# the all-token scan #519 removed, because it re-blocks `grep dd notes.txt`. The
# containment is that a launcher only helps an actor who already has Bash, and every
# gated WRITE still needs a lease that is logged. See ADR 0006 for the same call on
# run-time-assembled names.
_WRAPPERS = frozenset(("sudo", "doas", "su", "runuser", "env", "nohup", "timeout",
                       "nice", "ionice", "setsid", "stdbuf", "unbuffer", "command",
                       "builtin", "exec", "xargs", "caffeinate", "chroot", "arch",
                       "torify", "proxychains", "proxychains4", "watch",
                       "flock", "script",
                       "gtimeout", "chronic", "setpriv", "chpst", "eatmydata",
                       "xvfb-run", "dbus-run-session", "systemd-run"))
_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")
# A redirection operator, with or without a leading fd and with or without an attached
# target: `<`, `>`, `2>`, `>>`, `&>`, `</dev/null`.
# Every COMPLETE redirection operator, longest-first so `<<<` is not read as a bare `<`
# (which left the here-string WORD in command position). KEEP IN STEP WITH the gate.
_REDIR_RE = re.compile(r"^(?:[0-9]+|&)?(?:<<<|<<-?|<>|<&|>>|>\||>&|<|>)")

# Raw-text twin of _WRITE_REDIR_RE, for the ONE path that has no tokens to test: the
# depth cap. Matches a WRITE redirection with a target -- `>f`, `>> f`, `2>f`, `&>f`,
# `>|f`, `1<>f` -- and not `>&2` or `2>&1`, which duplicate a descriptor rather than
# naming a file, nor a bare `<` read.
#
# Deliberately NOT anchored to a preceding space or control character. A redirection
# needs no whitespace in front of it: `printf x>src/impl.py` and `printf x 1<>src/impl.py`
# are both ordinary shell, and requiring a leading delimiter let exactly those spellings
# through. `<>` opens the target for READING AND WRITING, so it belongs here despite
# starting with `<`.
#
# Applied only at depth, where there are no exemptions to honor and four nested executed
# strings are already not honest shape -- so the blunt reading is the right one, and an
# incidental `->` inside a payload costing a block is the safe direction.
#
# `>&word` is the trap, and it is why this is spelled as explicit alternatives rather than
# one clever pattern: bash treats `>&` as descriptor duplication ONLY when the target is a
# number or `-`. `printf x >&out` creates a file called out, exactly like `&>out`.
# Excluding every `>&` form as a dup therefore lost three real writes. Verified against
# bash itself -- tests/test-impl-gate-scope-519.sh runs each spelling in a sandbox and
# compares "did a file appear" with this pattern, so the two cannot drift apart silently.
_RAW_WRITE_REDIR_RE = re.compile(
    r"(?:"
    r"[0-9]*>{1,2}\|?(?![&>])\s*[^\s;&|()<>]"          # > f   >> f   >| f   2> f
    r"|&>{1,2}\s*[^\s;&|()<>]"                          # &> f  &>> f
    # `>& f`, but not `>&2` / `>&-`. The "is a descriptor" lookahead must count QUOTE AND
    # BACKSLASH as a boundary, because this pattern runs on the quote-SQUEEZED variants:
    # stripping the quoting from a deeply nested payload leaves `2>&1` butted against the
    # escaping debris, and without these characters in the class the `1` read as the first
    # letter of a filename. Only reachable past the depth cap, so it cost a false BLOCK
    # rather than a miss -- but a rule that reports a descriptor dup as a write is wrong in
    # the direction that erodes trust in the gate.
    r"|[0-9]*>&\s*(?!-?[0-9]*(?:[\s;&|()\\'\"]|$))[^\s;&|()<>]"
    r"|[0-9]*<>\s*[^\s;&|()<>]"                         # <> f  1<> f (opens for WRITING too)
    r")")
# A WRITE redirection, with the target attached or in the next token. The `(?!&)` keeps
# fd duplications (`2>&1`, `>&2`) out: those redirect a stream, they do not open a file.
# `<>` opens for READING AND WRITING and creates the file if absent, so it belongs here
# even though it starts like a read: `exec 3<>src/impl.py; printf PWN >&3` writes through
# a descriptor, and the `>&3` half is indistinguishable from an ordinary fd dup.
_WRITE_REDIR_RE = re.compile(r"^(?:[0-9]*|&)(?:>>|<>|>\|?)(?!&)(.*)$")

# `>&` is the one operator whose meaning depends on its TARGET rather than its spelling:
# bash duplicates a descriptor for `>&2` and `>&-`, and CREATES A FILE for `>&out`. It
# cannot be settled in _WRITE_REDIR_RE because punctuation_chars tokenization splits the
# operator from its target, so `>&2` and `>& out` arrive as the same two-token shape and
# only the second token tells them apart. Handled in _writes_via_redirect instead.
_REDIR_DUP_OP_RE = re.compile(r"^[0-9]*>&$")
_REDIR_DUP_TARGET_RE = re.compile(r"^-?[0-9]*$")
# The joined-numeric option shapes (`-5`, `-n5`, `-U3`, `-M90`). Only these letters are
# decomposed: each takes a numeric argument and names no program.
_NUM_OPT_RE = re.compile(r"^-[nUMC]?[0-9]+$")
_LINE_RANGE_RE = re.compile(r"[0-9]*,[\w./:@+-]*")   # `-L 10,20:src/a.py`, `-L 10,+5`, `-L 10,`
# A bare duration/number operand belonging to a wrapper (`timeout 5 rm x`, `nice 10 mv`).
_NUMERIC_RE = re.compile(r"^[0-9]+(?:\.[0-9]+)?[smhd]?$")
# Shell reserved words and grouping punctuation. These occupy the first token position
# without being the command: `{ rm -rf src; }` and `if true; then rm -rf src; fi` split
# into segments whose first token is `{` or `then`, so stopping there would return a
# non-verb and ALLOW the write behind it.
# Keywords/punctuation that PRECEDE a command — skip them and judge what follows.
_RESERVED = frozenset(("if", "then", "else", "elif", "fi", "do", "done", "esac",
                       "while", "until", "time",
                       "{", "}", "!", ")"))
# coproc takes an OPTIONAL name, so its command word cannot be located reliably — force
# the conservative all-token scan. Anchored on command POSITION so a mention stays a
# mention (`echo coproc rm x` is data).
#
# `function` is deliberately NOT here: its NAME is data but its BODY is code, so an
# all-token scan would block `function mv { echo harmless; }` — one of the three #519
# false positives. It is handled by scanning the tokens AFTER the name instead.
_OPAQUE_INTRO = frozenset(("coproc",))
# Test-expression openers. Everything inside is an OPERAND, never a command, so these
# terminate the search instead of being skipped — skipping `[[` made `[[ rm = value ]]`
# and `[[ -f rm ]]` resolve to `rm` and classify as writes, recreating the very
# false-positive class this parser removes.
_TEST_OPEN = frozenset(("[[", "["))
# Keywords that introduce a NAME or a WORD rather than a command. The token after these
# is data, so skipping only the keyword misreads `function mv { ... }`, `for rm in a b`,
# and `case rm in ...` as invocations of mv/rm. Skip the keyword AND its operand.
_NAME_INTRO = frozenset(("function", "for", "select", "case"))


def _dollar_run_is_even(buf, end=None):
    """Parity of the `$` run ending at `buf[end]` (or at the end of `buf`), BACKWARDS.

    `end` lets a caller ask about a position inside a longer string without slicing it:
    slicing copied the whole growing prefix once per candidate, which is quadratic on a
    line of many `$${` (codex, #553).

    `$$` is the PID, so `$${` is a PID and a literal brace while `$$${` is a PID and a
    real `${`. Joining the whole prefix to measure that made the split quadratic on a
    line of many expansions -- 13k of them took ~1.1s against 0.004s (codex, #553).
    """
    stop = len(buf) if end is None else end
    k = stop
    while k and buf[k - 1] == "$":
        k -= 1
    run = stop - k
    # A `$` the shell was told to take LITERALLY is not part of the run: in `\$$${X}` the
    # first is escaped, so the two that follow are the PID and no expansion opens
    # (codex, #553). Backslashes are counted for parity -- `\\$` is an active `$`.
    b = k
    while b and buf[b - 1] == chr(92):
        b -= 1
    if run and (k - b) % 2:
        run -= 1
    return run % 2 == 0


def _split_with_ops(s):
    """Split into simple-command segments, each paired with the operator run before it.

    Copied from the anti-forge detector in pre-implementation-gate.sh, where the
    reasoning is documented at length: this MUST happen before shlex, because posix
    shlex strips quoting and would make a quoted separator indistinguishable from a
    real one. Returns (pairs, ok); ok is False on an unterminated quote or dangling
    escape so the caller can fall back rather than trust a half-parse.

    The operator is kept as a RUN rather than a single character so `|` can be told from
    `||`: one feeds a segment its stdin, the other feeds it nothing. Consecutive operator
    characters join into one run only when no segment text sits between them, which is
    exactly the difference between `a || b` (run `||`) and `a | ; b`.
    """
    pairs, buf, op = [], [], []
    in_s = in_d = esc = in_b = False
    # Did the PREVIOUS character open a redirect -- an unquoted, unescaped `<` or `>`?
    # Tracked rather than read back off buf[-1], because the buffer cannot tell an
    # OPERATOR `<` from a literal one: bash runs `printf <payload> \<|bash` as a real
    # pipeline, since the escaped `<` is an argument and the `|` that follows is the pipe.
    # The inferred version glued that `|` into the segment and lost the pipeline entirely.
    redir = False
    xglob = 0                             # open EXTGLOB parens -- see the branch below
    for _i, ch in enumerate(s):
        _nxt = s[_i + 1:_i + 2]
        if esc:
            buf.append(ch)
            esc = redir = False
        elif in_s:
            buf.append(ch)
            if ch == _SQ:
                in_s = False
            redir = False
        elif in_b:
            # A BACKTICK SUBSTITUTION is one word of the stage it sits in, however many
            # control operators its body holds: bash runs `printf <payload> | echo `true &&
            # bash`` as a TWO-stage pipeline, and the nested shell inherits the pipe. Read
            # as outer separators, that `&&` ended the pipeline before the receiver was
            # reached and the producer was discarded -- verified executing (#563). Tracked
            # as STATE, exactly like the two quote states above and for the same reason: the
            # buffer cannot say whether a character it already emitted was inside a span.
            # The body still gets classified as code -- `_command_substitutions` extracts it
            # and recurses -- so making it opaque HERE removes no block.
            buf.append(ch)
            if ch == "\\":
                esc = True                # in_b survives the escape: only `esc` is consumed
            elif ch == _BQ:
                # ...and back into the double quotes if that is where the span opened:
                # `in_d` is never cleared by the branch below, so there is no state to
                # restore here.
                in_b = False
            redir = False
        elif in_d:
            buf.append(ch)
            if ch == "\\":
                esc = True
            elif ch == _BQ:
                # A backtick INSIDE double quotes still opens a substitution -- bash runs
                # `echo "`echo "x && cat"; bash`"`, and the quotes inside the body belong to
                # the body's own command, not to the outer string. Checked BEFORE `in_d`
                # above so the inner span wins; `in_d` is deliberately left True, so closing
                # the span returns to the string with no saved-state bookkeeping. Ordered
                # after `in_d` in the first cut of #563, this branch was unreachable from a
                # quoted context: the body's second `"` read as the outer string's CLOSE,
                # the `&&` behind it split the stage, and the producer was discarded again
                # -- verified executing.
                in_b = True
            elif ch == _DQ:
                in_d = False
            redir = False
        elif ch == "\\":
            buf.append(ch)
            esc = True
            redir = False
        elif ch == _BQ:
            buf.append(ch)
            in_b = True
            redir = False
        elif ch == _SQ:
            buf.append(ch)
            in_s = True
            redir = False
        elif ch == _DQ:
            buf.append(ch)
            in_d = True
            redir = False
        elif ch in "|&" and redir:
            # `>|` (clobber), `>&` and `<&` (descriptor duplication). `<&` was missed while
            # its output twin was handled, and it splits the segment mid-redirect: the
            # producer of `printf <payload> <&0 | bash` became the bare `0`. Keyed on the
            # REDIRECT CHARACTER rather than on a list of operators, so the next spelling
            # cannot reintroduce the asymmetry.
            buf.append(ch)
            redir = False
        elif ch == "(" and buf and buf[-1] in "+*?@!":
            # EXTGLOB, not a group: with `shopt -s extglob`, `+(s)`, `*(…)`, `?(…)`, `@(…)`
            # and `!(…)` are pathname patterns, so `/bin/ba+(s)h` expands to `/bin/bash`.
            # Split on the paren, the receiver command word came apart and the shell name
            # vanished. The lead character is what distinguishes them, and it is finite.
            buf.append(ch)
            xglob += 1
            redir = False
        elif xglob and ch in ";|&":
            # INSIDE a pattern, every control character is pattern text: `@(s|z)` holds a
            # real `|` that separates alternatives, not pipeline stages. Keeping the parens
            # while still splitting on that `|` left the receiver in pieces again.
            buf.append(ch)
            redir = False
        elif ch == ")" and xglob:
            # its matching close -- kept with it, or the command word still comes apart on
            # the other half of the pattern.
            buf.append(ch)
            xglob -= 1
            redir = False
        elif ch == "&" and _nxt == ">":
            # `&>` / `&>>` redirect BOTH streams -- the `&` belongs to the redirect, not to
            # the pipeline. Read as a control operator it cuts the segment in two and throws
            # the real producer away. KEEP IN STEP WITH the gate's _split_with_ops, which
            # carried this while this copy did not.
            buf.append(ch)
            redir = False
        elif ch in ";|&()":
            if buf or not op:
                pairs.append(("".join(op), "".join(buf)))
                buf, op = [], [ch]
            else:
                op.append(ch)           # the run continues: ||, &&, |&
            redir = False
        else:
            buf.append(ch)
            redir = ch in "<>"
    pairs.append(("".join(op), "".join(buf)))
    # An unterminated backtick joins the unterminated quote and the dangling escape: the
    # caller falls back to the wider raw scan rather than trusting a half-parse.
    return pairs, not (in_s or in_d or esc or in_b)


def _expansion_joined_pairs(s, close_at=None):
    """The same split, but with every `${...}` treated as ONE opaque word.

    ADDITIVE, and deliberately so. Bash reads `X=${Y:-a;b} cmd` as a single assignment
    followed by `cmd`, while the split above -- HEAD's, unchanged -- cuts at the `;` and
    loses `cmd` entirely. Teaching that split the expansion grammar was tried and
    withdrawn across five review rounds: every correction (a `)` that closes nothing, a
    nested substitution, a quoted or bare brace, a `case` pattern terminator, a here-doc
    body, a line continuation, an `esac` used as an argument) traded a false block for a
    MISS or the reverse, because it also RELAXED HEAD's blanket block on everything
    command-shaped inside an expansion.

    Running both instead keeps that blanket AND closes the miss: the caller classifies
    HEAD's segments and these, and blocks if either does. A defect in this scanner can
    therefore only fail to add a block -- it can never remove one (codex, #553).
    """
    buf, i, n, q, frames, parens = [], 0, len(s), "", 0, 0
    # `close_at` names the `}` that ends the FIRST frame. A stray `}` inside a nested
    # construct otherwise ends it early -- balancing parens covers `$( )` but not a
    # `case` pattern terminator, an argument that is a literal brace, or the next of
    # these somebody thinks of. Rather than chase them, the caller runs one reading per
    # candidate `}` and adds them all: the RIGHT one is always among them, and a wrong
    # one can only fail to add a block.
    while i < n:
        ch = s[i]
        if q:
            buf.append(ch)
            if ch == chr(92) and q == _DQ and i + 1 < n:
                i += 1
                buf.append(s[i])
            elif ch == q:
                q = ""
        elif ch == chr(92) and i + 1 < n:
            buf.append(ch)
            i += 1
            buf.append(s[i])
        elif ch in (_SQ, _DQ):
            q = ch
            buf.append(ch)
        elif (ch == "$" and s[i + 1:i + 2] == "{"
                and _dollar_run_is_even(buf)):   # `$${` is a PID and a literal brace
            frames += 1
            buf.append(ch)
            i += 1
            buf.append(s[i])
        elif frames and ch == "(" and buf and buf[-1] in "$<>":
            parens += 1               # a `}` inside a nested SUBSTITUTION closes nothing;
            buf.pop()                 # a bare `(` is ordinary text and nests nothing
        elif frames and parens and ch == ")":
            parens -= 1
        elif frames and ch == "}" and (i == close_at if (close_at is not None
                                                        and frames == 1)
                                       else not parens):
            frames -= 1
            buf.append(ch)
        elif frames:
            # Everything that could END THE WORD is DROPPED rather than kept or replaced
            # by a space: the one job of this pass is to hand the tokenizer the expansion
            # as a single word so the command word BEHIND it is reached. Its value is
            # data, and this reading is additive, so mangling it costs nothing (#553).
            if not (ch.isspace() or ch in ";|&()"):
                buf.append(ch)
        else:
            buf.append(ch)
        i += 1
    joined = "".join(buf)
    if joined == s:
        return []                     # nothing was rewritten: the caller has this already
    pairs, ok = _split_with_ops(joined)
    return pairs if ok else []

# How many candidate closers to try. Each is one extra linear split, so the count is
# capped -- and EXCEEDING the cap fails CLOSED rather than settling for the readings that
# fit. Any finite cap can be stepped over by writing one more `}` than it allows, and a
# scan that could not finish is the failure case, not the happy path (codex, #553).
_MAX_EXPANSION_READINGS = 64


def _blank_comments(s):
    """Every character of a shell COMMENT replaced by a space, LENGTH PRESERVED.

    For the expansion-aware readings only. A `${` inside a comment opens nothing, but the
    scanners below took the first one they met as the frame opener, so `: # ${` on its own
    line nested the REAL expansion under a phantom frame and the reading that would have
    exposed the command word was never built -- prefixing that comment turned a blocked
    command into an allowed one (codex, #553).

    Length is preserved because the candidate closers are INDICES into this string. Blanking
    rather than deleting for the same reason _defuse_comments does it: the readings are
    additive, and HEAD's split still sees the comment exactly as it always did, so nothing
    a comment contains can lose a block here.

    _normalize has already blanked the separators INSIDE a comment and rewritten the
    newline that ends it to `;`, so in normalized text a comment runs to the next `;`.

    RESIDUAL, deliberate, and at HEAD PARITY -- origin/main misses every one of these too,
    so none is a regression this closes or reopens. A comment that is not blanked can still
    hold a phantom opener: one written AFTER the first real `${` (the scan stops there --
    see the loop), and one opened after a `)` (not word position -- see the loop). Each was
    closed in a review round and each closure opened the next spelling, which is the
    signature _defuse_comments already names for this exact question. The scan therefore
    answers only the part it can answer WITHOUT ever removing a reading, and the rest stays
    parity rather than becoming a fifth guess (codex, #553, four rounds).
    """
    out = list(s)
    i, n, q, word = 0, len(s), "", True
    while i < n:
        ch = s[i]
        if not q and ch == "$" and s[i + 1:i + 2] == "{" and _dollar_run_is_even(s, i):
            # STOP at the first REAL opener. Everything this pass exists to fix happens
            # before it -- a phantom `${` in a comment being taken as the frame opener --
            # and a `#` INSIDE an expansion is literal text to bash, so blanking past here
            # deleted the command word out of `X=${Y:-a;b #x} /bin/rm -rf src` (codex,
            # #553). A comment further right can only add a spurious candidate `}`, which
            # is one more additive reading and costs nothing.
            break
        if q:
            if ch == chr(92) and q == _DQ:
                i += 1
            elif ch == q:
                q = ""
            word = False
        elif ch == chr(92):
            i += 1
            word = False
        elif ch in (_SQ, _DQ):
            q = ch
            word = False
        elif ch == "#" and word:
            # Word position only -- bash reads `a#b` and `sed 's#a#b#'` as ordinary text.
            while i < n and s[i] != ";":
                out[i] = " "
                i += 1
            continue
        else:
            # `)` DOES NOT COUNT, exactly as in _defuse_comments, which refuses to guess
            # whether the paren delimited a command. Counting it was tried: it closed
            # `(true)# ${` and opened `printf ... $(true)# "${Y:-...}" | bash`, where a
            # substitution's `)` leaves the `#` mid-word, so blanking from there DELETED
            # the real expansion and dropped the only reading that exposed the verb. That
            # direction removes blocks, which this pass may never do -- so the guess is
            # not made, and `)#` stays the HEAD-parity residual named above (codex, #553).
            word = ch.isspace() or ch in ";|&("
        i += 1
    return "".join(out)


def _expansion_readings(s):
    """(readings, truncated) -- every expansion-aware reading of `s`, deduplicated.

    A READING is a whole (op, segment) sequence, one per candidate `}` for the first
    frame, plus the balanced default. Additive: the caller classifies these ALONGSIDE the
    ordinary split, so a wrong reading can only fail to add a block. `truncated` says the
    cap cut the candidate list, which the caller must treat as unresolvable (codex, #553).

    Readings are NOT flattened into one sequence -- see the loop below for what each of
    the two flattenings cost.
    """
    out, seen = [], set()
    # Candidates are the UNQUOTED `}` at or after the first `${`. Taking them from the
    # whole string let eight quoted braces in earlier assignment values exhaust the cap
    # before the real closer was reached (codex, #553).
    # Every unquoted `}` at or after the first `${`. Narrowing this to braces "inside a
    # frame" was tried and withdrawn: deciding where the frame ends is the very question
    # these readings exist to answer, and any tracking good enough to scope the candidate
    # list would already have settled it. The cap is what bounds the work instead, and it
    # is set well above the brace count of ordinary shell (codex, #553).
    # The first REAL opener: an escaped `$`, or one closing an odd `$` run, opens nothing,
    # and treating it as an opener let 63 harmless brace groups reach the cap (codex).
    first, _q, _k = -1, "", 0
    while _k < len(s):
        _c = s[_k]
        if _q:
            if _c == chr(92) and _q == _DQ:
                _k += 1
            elif _c == _q:
                _q = ""
        elif _c == chr(92):
            _k += 1
        elif _c == _SQ:
            _q = _c
        elif _c == _DQ:
            _q = _c
        elif (_c == "$" and s[_k + 1:_k + 2] == "{"
                and _dollar_run_is_even(s, _k)):
            first = _k
            break
        _k += 1
    if first < 0:
        return [], False
    cands, q, i, n = [None], "", 0, len(s)
    while i < n and len(cands) <= _MAX_EXPANSION_READINGS + 1:
        ch = s[i]
        if q:
            if ch == chr(92) and q == _DQ:
                i += 1
            elif ch == q:
                q = ""
        elif ch == chr(92):
            i += 1
        elif ch in (_SQ, _DQ):
            q = ch
        elif ch == "}" and i > first >= 0:
            cands.append(i)
        i += 1
    # One entry per READING, kept WHOLE and deduplicated whole -- never flattened here.
    # Flattening with a per-segment dedup was order-dependent and lost blocks: two
    # pipelines whose receivers spell the same
    # (`printf hello | X=${Y:-a;b} bash; printf 'rm -rf src' | X=${Y:-a;b} bash`) collapse
    # to ONE receiver entry, which then sits beside the FIRST producer, so the command
    # blocked when the dangerous half came first and not when it came second. Flattening
    # WITHOUT that dedup fixed the order but multiplied the segment count by the candidate
    # count -- 63 harmless `echo };` commands became 2,144 pairs and exhausted the
    # fail-closed scan budget on a 520-character read (codex, #553, both directions).
    #
    # So the two consumers are separated instead: adjacency is read per reading, and the
    # segment scan takes the union. Neither cost is multiplied.
    for k in cands:
        reading = tuple(_expansion_joined_pairs(s, k))
        if reading and reading not in seen:
            seen.add(reading)
            out.append(reading)
    # `cands` carries the balanced reading as a leading None, which is not a candidate:
    # counting it made exactly _MAX_EXPANSION_READINGS real braces read as truncated and
    # fail closed on a command the scanner had finished (codex, #553).
    return out, len(cands) - 1 > _MAX_EXPANSION_READINGS



def _split_simple_commands(s):
    """The segments alone, for callers that do not care what separated them."""
    pairs, ok = _split_with_ops(s)
    return [seg for _op, seg in pairs], ok


def _is_pipe(op):
    """Does this operator run FEED the segment after it? `|` and bash's `|&` do; `||`,
    `&&`, `;` and grouping do not."""
    # GROUPING punctuation joins the run when no segment text separates it, so a valid
    # `cmd ||(sub)` arrives as `||(` and read as a pipe -- an over-block the spaced
    # `|| (sub)` never had. Parens carry no pipeline meaning here (the depth walk
    # owns them), so they are dropped before the test rather than special-cased.
    bare = op.replace("(", "").replace(")", "")
    return bare in ("|", "|&")


def _lex(text):
    """Tokenize one segment the way this module does everywhere else, or None."""
    try:
        lex = shlex.shlex(text, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        lex.commenters = ""
        return list(lex)
    except ValueError:
        return None


# Shells that run a program fed to them on STDIN. A SUPERSET of _SHELLS, and kept separate
# from it deliberately: _SHELLS answers "does `-c` mean execute-this-string", which is a
# claim about option semantics this module acts on by RECURSING into the operand. This set
# answers only "could this consume stdin as a program", which is a weaker claim with a
# cheaper failure mode -- so csh/tcsh/fish belong here without dragging their -c handling,
# their `<<<` handling, or their wrapper semantics along with them. Verified by running
# each: `printf 'echo X\n' | csh` executes.
# RESIDUAL, stated rather than pretended away: this is an ENUMERATION, so a shell nobody has
# listed still reads as a non-shell. The family does not close (yash, posh, bosh, osh, oil,
# elvish, xonsh, nu are here; the next one will not be). Same call as ADR 0006 -- an unlisted
# name only helps an actor who already has Bash, and every gated write still needs a logged
# lease. Adding a name is free, so add rather than argue when one is found.
# The last six are not shells at all, but they RUN A PROGRAM READ FROM STDIN exactly as a
# shell does -- `printf <program> | python3` runs it, and so do perl, ruby and node --
# and that is the only question this set answers. Kept separate from _SHELLS for the
# reason below: _SHELLS asserts that `-c` means execute-this-string, which is a claim
# this module ACTS on by recursing into the operand, and none of these inherit it.
# Measured at 95 further over-blocks. KEEP IN STEP WITH the gate's _SHELL_NAMES.
# `source` is deliberately ABSENT, unlike the rest of this set. It is handled in COMMAND
# POSITION ONLY, alongside `.` below -- an any-word match here cost a real over-block
# (`printf 'rm -rf src' | grep source` blocked on the bare word `source` appearing as a
# grep PATTERN, not a command). Raised by Codex on #562, verified. `xargs` stays IN this
# set despite Codex raising the same "default command is harmless echo" argument for it:
# `printf 'rm -rf src' | xargs` is PINNED to block by tests/test-impl-gate-scope-519.sh
# ("xargs executes what it reads from stdin") and its 3000-command property fixture, which
# both treat this as the deliberate fail-CLOSED direction this module chooses throughout
# (an unlisted or defaulted receiver blocks rather than reads clean) -- narrowing it here
# would regress a decision the suite already locked in, not fix a bug. KEEP IN STEP WITH
# marker_check._SHELL_NAMES.
# `lldb` alongside `gdb`: when installed, LLDB treats piped stdin as debugger commands and
# its `platform shell` command runs an arbitrary shell command on the current platform
# (its own built-in help: "Run a shell command on the current platform"). Verified against
# a real `lldb` binary (`printf 'platform shell touch <marker>\nquit\n' | lldb` executes
# the marker touch). Raised by Codex on #562. KEEP IN STEP WITH marker_check._SHELL_NAMES.
# `jshell` and `sftp` join the debuggers as programs whose stdin IS a command language:
# `jshell -s -` documents `-` as standard input and runs the Java snippets it reads, and
# `sftp -b -` reads its batch commands from stdin, where `!cmd` runs a LOCAL shell command.
# Both raised by Codex on #562 against real binaries. Bare names, so they are answered
# wherever a receiver is asked -- `sftp` without `-b` still reads stdin as commands when
# stdin is not a tty, so the name rather than the flag is the honest condition.
#
# KNOWN RESIDUAL, PRE-EXISTING and not specific to these two names: the producer scan reads
# the payload as SHELL TEXT. Every non-shell interpreter in this set takes a payload in its
# OWN language, and that language's write idioms are invisible to shell regexes --
# `import os; os.remove(x) | python3`, `require("fs").unlinkSync(x) | node` and
# `new java.io.File(x).delete(); | jshell` all measure False, and measured False identically
# at af82155, before this change. So adding a name here buys the SHELL-payload and
# literal-helper cases, not the language ones. Closing those means treating a stdin-fed
# non-shell interpreter as OPAQUE and failing closed, which would block every
# `printf ... | python3` -- a policy change with a blast radius that deserves its own
# change and its own decision, not a quiet ride-along here.
_STDIN_SHELLS = _SHELLS | frozenset(("csh", "tcsh", "fish", "yash", "posh", "bosh",
                                     "osh", "oil", "elvish", "xonsh", "nu",
                                     "python", "python2", "python3",
                                     "perl", "ruby", "node",
                                     "tclsh", "wish", "lua", "php",
                                     "awk", "gawk", "mawk", "nawk",
                                     "sqlite3", "ed", "ex", "psql", "gdb", "lldb",
                                     "jshell", "sftp",
                                     "xargs", "make"))

# VERSION-QUALIFIED spellings of the interpreters above: `/usr/bin/python3.12` is a real
# executable name (`python3.12 --help` documents stdin as a program source, `[-c cmd |
# -m mod | file | -]`), so `printf 'os.system(...)' | python3.12` runs it, and the exact-name
# set above does not match it. Raised by Codex on #562, verified against a real
# `python3.12` binary. A name this exact-name set already knows, wearing a version suffix,
# not a new interpreter family -- the same scope marker_check.py's sibling `_INTERP_RE`
# already carries (`python[0-9.]*`).
# EXTENDED beyond python: `/usr/bin/perl5.38.2` and `/usr/bin/tclsh8.6` are equally real,
# packaged executable names, and `is_file_mod` returned False for a piped write payload fed
# to either -- verified against real `perl5.38.2` and `tclsh8.6` binaries. Raised by Codex
# on #562 as a fresh case beyond the python fix. Covers the interpreter names above that
# ship version-qualified spellings in practice (python/perl/ruby/node/lua/php/tclsh/wish);
# the shell family (bash/zsh/csh/...) is not extended here because those are not commonly
# packaged with a numeric suffix in PATH. `wish` ships beside `tclsh` from the same Tcl/Tk
# package and is version-qualified the same way (`/usr/bin/wish8.5`), so omitting it left
# exactly the bypass its sibling closes.
# UNANCHORED on purpose: the attached-option-bundle check below asks whether a dash-word
# ENDS WITH an interpreter name (`env -iSpython3.12`), which needs a search rather than a
# whole-string match. Callers wanting the whole-name question use fullmatch.
# ATTACHED versions only (`python3.12`, `python3.13t` -- the free-threaded build wears a
# trailing `t`). This pattern is asked of EVERY WORD in a stage, so it may only accept
# shapes ordinary data never has: an interpreter name glued to digits is one, a
# DASH-separated version is not. `lldb-19` and `gdb-14` are real packaged spellings, but
# `grep lldb-19` is an equally real grep, so they belong to the command-position class
# answered in COMMAND POSITION by `_CMDPOS_INTERP_RE` (#565) -- the bare names `lldb`/`gdb`
# are in the exact-name set and unaffected.
# The numeric requirement is what keeps the rest safe to ask
# of every word: `python3-report` and `python3-report-final-copy` are ordinary hyphenated
# data, and matching them read a word `grep` merely searches for as an interpreter.
#
# A MULTIARCH name (`perl5.36-x86_64-linux-gnu`) is still deliberately NOT matched here --
# its suffix is non-numeric, so any pattern loose enough to accept it also accepts the
# hyphenated data above. It is answered in COMMAND POSITION instead, by
# `_CMDPOS_INTERP_RE` below (#565).
# KEEP IN STEP WITH marker_check._VERSIONED_INTERP_RE.
_VERSIONED_INTERP_RE = re.compile(
    r"(?:python[0-9]+(?:\.[0-9]+)*t?"
    r"|(?:perl|ruby|node|tclsh|wish|lua|php)[0-9]+(?:\.[0-9]+)*)$")

# The same names for the ATTACHED-bundle question -- does a dash-word END WITH an
# interpreter (`env -iSpython3.12`) -- which is a SEARCH, not a whole-name match. The
# dash-separated version is deliberately absent here: `--label=issue-lldb-19` ends with
# one, and searching for it turned an option's DATA into a receiver. A whole name can
# afford the dash because nothing precedes it; a suffix search cannot.
# KEEP IN STEP WITH marker_check._ATTACHED_INTERP_RE.
_ATTACHED_INTERP_RE = re.compile(
    r"(?:python[0-9]+(?:\.[0-9]+)*t?"
    r"|(?:perl|ruby|node|tclsh|wish|lua|php)[0-9]+(?:\.[0-9]+)*)$")

# Receiver spellings that are receivers ONLY in COMMAND POSITION (#565). Both wear a shape
# ordinary data also wears, so neither can join the any-word patterns above:
#   * MULTIARCH -- the platform triplet rides on the versioned name itself
#     (`/usr/bin/perl5.36-x86_64-linux-gnu`, a real Debian spelling). Its suffix is
#     non-numeric, so an any-word pattern admitting it also admits `python3-report-final-copy`,
#     a word `grep` merely searches for. Two-or-more dash components are REQUIRED, which is
#     what keeps `python3-config` -- a real command that does NOT read a program from stdin --
#     out of it.
#   * DASH-VERSIONED DEBUGGERS -- `lldb-19`, `gdb-14` are real packaged names, but
#     `grep lldb-19` is an equally real grep and `--label=lldb-19` an equally real option
#     value. The bare `lldb`/`gdb` stay in the exact-name set and are unaffected.
# Command position is what makes both safe: data never lands there. The walk that decides
# it is `_runs_cmdpos_receiver`, which every receiver site asks.
# ACCEPTED RESIDUALS, both the same trade this module makes throughout -- over-block rather
# than miss -- and both confined to COMMAND POSITION, where the allow controls do not live:
#   * an option's own OPERAND is indistinguishable from a program without an arity table, so
#     `sudo -u lldb-19 grep x` -- a user account named like a packaged debugger -- over-blocks.
#   * the multiarch branch tests the SHAPE, not an arch/os/abi enumeration, which #562 rejected
#     for failing OPEN on every triplet it did not list. So a command literally named
#     `python3-report-final-copy` over-blocks -- while `grep python3-report-final-copy`, the
#     control the issue names, is data position and unaffected.
#   * a SHORT option carrying an attached value is indistinguishable from a bundle of flags:
#     `sudo -uroot grep lldb-19` claims nothing further, but `sudo -nu root <name>` is `-n`
#     plus `-u root` and does. The `--long=value` spelling IS unambiguous and is handled, so
#     only the short form pays. Fail CLOSED: the first over-blocks so the second cannot slip.
# Fully qualified names only, so `perl-5.36-x86_64-linux-gnu` (no attached version) is not
# matched; no such name ships. KEEP IN STEP WITH marker_check._CMDPOS_INTERP_RE.
# OUT OF SCOPE here: the HERE-STRING transport (`<name> <<< '<payload>'`) does not ask this
# predicate, and deliberately so. `<<<` is a redirection rather than a pipeline, and THIS
# file's `<<<` handling recognizes only `_SHELLS` -- verified against HEAD, where `lldb <<<`,
# `gdb <<<`, `python3 <<<` and `perl5.38.2 <<<` all measure False, so the gap covers the
# whole receiver family and predates this change. (The twin does NOT share it: marker_check's
# here-string path asks `_is_shell_name`, so it already answers the bare and version-qualified
# names -- a PRE-EXISTING desync, and one this change neither widens nor narrows. The class
# below is missed by BOTH, consistently.) Closing it means broadening this file to the bare
# `_STDIN_SHELLS` names too, which is a family-wide change rather than a #565 one; covering
# the dash-versioned `lldb-19 <<<` while the bare `lldb <<<` stayed open would be a worse
# inconsistency than the uniform gap. Tracked for its own change, not half-landed here.
_CMDPOS_INTERP_RE = re.compile(
    r"(?:python[0-9]+(?:\.[0-9]+)*t?"
    r"|(?:perl|ruby|node|tclsh|wish|lua|php)[0-9]+(?:\.[0-9]+)*)"
    r"-[0-9A-Za-z_]+(?:-[0-9A-Za-z_]+)+"
    # ...and `gdb-multiarch`, the one non-numeric dash suffix these two ship: a real Debian
    # binary that reads GDB commands from stdin exactly as bare `gdb` does. Named rather
    # than pattern-matched, because a general non-numeric dash suffix is precisely the shape
    # ordinary data wears.
    r"|(?:lldb|gdb)-(?:[0-9]+(?:\.[0-9]+)*|multiarch)")

# WRAPPERS whose first POSITIONAL word is an operand rather than the command they run:
# `flock <file|dir> <cmd>`, `chroot <newroot> <cmd>`, `su`/`runuser <user>`, `script
# <typefile>`. To `_runs_cmdpos_receiver` that operand is the same could-have-been-eaten
# shape a value option's operand has, so the run must survive it -- without this,
# `flock /tmp/l perl5.36-x86_64-linux-gnu` spent its candidate on the LOCK FILE and read
# the interpreter behind it as data. Deliberately SMALL and only these: a wrapper wrongly
# listed here keeps the run alive one word too long and over-blocks, while one MISSING is
# the pre-#565 answer. `timeout <duration>` needs no entry -- its operand is numeric, which
# the walk already steps over -- but `timeout` is listed anyway, because GNU timeout also
# accepts `infinity`, `inf` and `1e9`, which are ordinary words to that test.
# KEEP IN STEP WITH marker_check._OPERAND_WRAPPERS.
_OPERAND_WRAPPERS = frozenset(("flock", "chroot", "su", "runuser", "script",
                               "timeout", "gtimeout"))



# `env` under BOTH its spellings: Homebrew installs GNU coreutils with a `g` prefix, so
# `genv -S` on macOS is the same command with the same re-parsing semantics.
# KEEP IN STEP WITH the twin.
_ENV_NAMES = frozenset(("env", "genv"))


def _env_names_split_string(w):
    """Does this `env` option word carry `-S` / `--split-string`, in ANY spelling?

    CONTENTS are deliberately not examined. env RE-PARSES a split-string operand as a
    fresh argument vector, and that result can be another env option word, to any depth
    (`-S "-i -S '-iSlldb-19'"`). Every attempt to answer "does the operand name a shell"
    had to unwrap one more layer than the last -- across attached bundles, separated
    operands, abbreviated long options, and shell quoting, each of which erases a boundary
    the next layer needs. So the ANSWER is the presence of the option: `env -S` hands the
    rest to execvp with this pipe still on stdin, and what it hands over is not
    reliably knowable from the un-run text. The residual is an over-block on an env -S
    running something inert, which is the direction this module chooses everywhere else.

    Env's SHORT options are still parsed rather than pattern-matched, because `u` and `C`
    take the remainder of the word as their OWN operand -- an `S` inside one is data, and
    matching it read `env -uFOOSlldb-19 grep x`, which merely unsets a variable, as a
    receiver. Long options may be ABBREVIATED to any unambiguous prefix, attached or
    separated. KEEP IN STEP WITH the twin.
    """
    _name = w.partition("=")[0]
    if _name.startswith("--") and len(_name) > 2 and "split-string".startswith(_name[2:]):
        return True
    if w == "-S":
        return True
    if not w.startswith("-") or w.startswith("--"):
        return False
    for c in w[1:]:
        if c == "S":
            return True
        if c in ("u", "C"):
            return False               # the rest is THIS option's operand
        if c not in ("i", "0", "v"):
            return False               # not an env option bundle
    return False





def _is_stdin_shell(name):
    """Does this basename read a program from stdin -- exactly, or version-qualified?"""
    return name in _STDIN_SHELLS or bool(_VERSIONED_INTERP_RE.fullmatch(name))


def _runs_cmdpos_receiver(toks):
    """Does this simple command RUN a command-position-only receiver (#565)?

    The two questions the sites used to ask separately -- "which word runs" and "is that
    word a receiver" -- asked together, so a new receiver class is added to
    `_CMDPOS_INTERP_RE` once instead of site by site.

    A WRAPPER preamble is the whole difficulty, and it is answered WITHOUT an option-arity
    table -- the table this module refuses to keep, because every gap in one fails OPEN.
    A one-guess walk cannot do it: `_effective_command_word("sudo -u root <name>")` stops at
    `root`, the operand of `-u`, while `sudo grep lldb-19` must stop at `grep`. Every
    single-guess rule tried here bought one shape and lost another -- an option's operand
    versus a wrapper's positional, a flag versus a value option, a lock file versus a
    redirection -- because each of those pairs is genuinely indistinguishable in un-run text.

    So this does not guess. It carries the SET of readings the preamble still permits, one
    per way the tokens so far could have been parsed, and asks each of them whether THIS word
    is the program. A word is a receiver if ANY surviving reading says it runs -- ambiguity
    resolves toward blocking, as it does everywhere else in this module. The set is bounded
    by the four flags below, so it can never exceed a handful of entries and the walk stays
    linear.

    What keeps the allow controls intact is that most preambles are NOT ambiguous. `sudo grep
    lldb-19` admits exactly one reading, in which `grep` runs and the debugger name behind it
    is its data. Ambiguity appears only where an arity is genuinely unknown, and there it
    costs precision rather than safety.

    ACCEPTED OVER-BLOCK, the price of refusing to guess: an operand-taking wrapper carrying a
    FLAG (`flock -n /tmp/l grep lldb-19`) reads `-n` as possibly consuming the lock file, so
    the program may be one word further along and `lldb-19` is asked. Blocking a `-n` flock
    whose grep pattern is spelt like a packaged debugger is the direction this module chooses
    throughout.
    KEEP IN STEP WITH marker_check._runs_cmdpos_receiver.
    """
    # Each reading is (skip_next, prev_opt, wrapper_operand, opts_ended, runs):
    #   skip_next        -- a bare redirection operator took the next token as its target
    #   prev_opt         -- an option is outstanding and may still claim an operand
    #   wrapper_operand  -- a NAMED wrapper's own positional is still outstanding
    #   opts_ended       -- a `--` in THIS command turned every later dash-word into data
    #   runs             -- the next plain word could still be the program
    states = {(False, False, False, False, True)}
    for t in toks:
        m = _REDIR_RE.match(t)
        b = _basename(t)
        # A long option whose value is ATTACHED cannot claim a separate operand,
        # so it must not keep command position alive past the real program:
        # `env --unset=FOO grep lldb-19` promoted grep's argument and falsely blocked.
        _attached_value = t.startswith("--") and "=" in t
        _operandish = _ASSIGN_RE.match(t) or _NUMERIC_RE.match(t)
        nxt = set()
        for skip, popt, wop, oend, runs in states:
            if skip:
                nxt.add((False, popt, wop, oend, runs))
                continue
            if wop:
                # A wrapper's outstanding positional absorbs THIS token under every reading,
                # whatever it is spelt like -- a lock file may be called `time`, `-n` or `>`.
                # So the token is never the program here; the only question is what it
                # settles, and each answer that the text permits becomes its own reading.
                if t != "--" or oend:
                    # ...the positional. A `--` can only be it once the options have ALREADY
                    # ended -- while they are still open getopt consumes the `--` itself as
                    # the terminator, before the wrapper's operand is read, so letting it
                    # satisfy the slot made `flock -- lldb-19 grep x` read the LOCK FILE as
                    # the program and falsely block. Past a first `--` the word is ordinary
                    # again, so `flock -- -- lldb-19` locks a file called `--` and runs the
                    # debugger. (When an option is outstanding, `--` can still be ITS
                    # operand -- that reading is added just below.)
                    nxt.add((False, popt, False, oend, runs))
                if popt:
                    nxt.add((False, False, True, oend, runs))      # ...the option's operand
                if m:
                    nxt.add((m.group(0) == t, popt, True, oend, runs))   # ...a redirection
                if t == "--" and not oend:
                    nxt.add((False, False, True, True, runs))      # ...the end of options
                elif t.startswith("-") and not oend:
                    nxt.add((False, not _attached_value, True, oend, runs))   # ...another option
                continue
            if m:                     # a BARE operator takes the next token as its target
                nxt.add((m.group(0) == t, popt, wop, oend, runs))
                if popt:
                    # ...or the OPTION's operand, quoting having been erased by the lexer:
                    # `env -C '>' <name>` changes into a directory called `>` and runs the
                    # interpreter, while the redirection reading alone swallowed it.
                    nxt.add((False, False, wop, oend, runs))
                continue
            if t == "--" and not oend:
                # END OF OPTIONS, for the command that carried it -- and only the FIRST one:
                # once the options have ended a second `--` is an ordinary word, so
                # `flock -- -- lldb-19` locks a file called `--` and runs the debugger.
                # It claims no operand of its own, and a nested command re-opens parsing.
                nxt.add((False, False, wop, True, runs))
                if popt:
                    # ...or the OUTSTANDING OPTION's operand, a variable or file literally
                    # named `--`: `env -u -- -i lldb-19` unsets `--`, reads `-i`, and runs
                    # the debugger. Options are still parsing under that reading.
                    nxt.add((False, False, wop, oend, runs))
                continue
            if t.startswith("-") and not oend:
                nxt.add((False, not _attached_value, wop, oend, runs))
                continue
            if _operandish:           # an assignment prefix, or a bare numeric operand
                nxt.add((False, False, wop, oend, runs))
                continue
            if b in _TEST_OPEN:
                if popt:
                    # ...unless an option is outstanding, in which case this is its OPERAND
                    # and not a test at all: `env -u '[' lldb-19` unsets a variable named
                    # `[` and runs the debugger. Dropping the reading emptied the set here.
                    nxt.add((False, False, wop, oend, runs))
                continue              # otherwise a test expression runs no command
            # PREAMBLE NAMES -- wrappers, reserved words and MULTI-CALL DISPATCHERS, whose
            # applet is the real command (`busybox env <name>` runs the interpreter).
            # `_ENV_NAMES` is asked ALONGSIDE `_WRAPPERS`, which holds `env` but not the
            # Homebrew GNU spelling `genv`: without it `genv lldb-19` spent the run on
            # `genv` as an ordinary program and allowed the piped interpreter behind it.
            # Asked here rather than by widening `_WRAPPERS`, so no other site's reading
            # of that set moves. Raised by Cursor Bugbot on #766.
            if (b in _RESERVED or b in _WRAPPERS or b in _CMD_PREFIX_WORDS
                    or b in _ENV_NAMES):
                # The NESTED-COMMAND reading: this name is the wrapper, reserved word or
                # dispatcher it looks like, and a nested command re-opens option parsing.
                nxt.add((False, False, b in _OPERAND_WRAPPERS, False, runs))
                if not popt:
                    continue          # unambiguous -- nothing outstanding could claim it
                # ...else fall through as well. With an option outstanding the word may be
                # its DATA instead (`env -u timeout <name>`), and the option may equally
                # have been a FLAG that claims nothing (`env -i flock /tmp/l <name>`), so
                # both readings have to survive.
            if not runs:
                continue              # past the program under this reading: it is data
            if _CMDPOS_INTERP_RE.fullmatch(b):
                return True
            # ...not the program, so the program is behind us -- unless an option could have
            # claimed this word, in which case it may still be ahead.
            nxt.add((False, False, wop, oend, popt))
        if not nxt:
            return False              # no reading survives: nothing here runs a receiver
        states = nxt
    return False


def _cmdpos_receiver_in_any_simple_command(text):
    """`_runs_cmdpos_receiver` asked of EVERY simple command in this text.

    An executed operand is a whole PROGRAM, not one command: `flock /tmp/l -c 'true; sudo
    -u root perl5.36-x86_64-linux-gnu'` puts the receiver in the SECOND command, and a walk
    handed the operand's flat token stream stops at `true`. Same split-then-ask shape
    `_launcher_in_any_simple_command` already uses beside it, with the same fail-CLOSED
    exits -- text this cannot split or lex has not been read, and unread blocks.
    KEEP IN STEP WITH marker_check._cmdpos_receiver_in_any_simple_command.
    """
    segs, ok = _split_simple_commands(text)
    if not ok:
        return True
    for s in segs:
        t = _lex(s)
        if t is None:
            return True
        if _runs_cmdpos_receiver(t):
            return True
    return False

# LAUNCHERS that exec a shell when given NO program operand, so a pipe feeds that shell:
# util-linux `script`, and `su` / `runuser` / `chroot` / `unshare` / `nsenter`, all of which
# drop to `$SHELL` absent a command. Raised by Codex on #562 (verified there against
# `script -q /dev/null`; NOT reproducible on macOS, where `script` wants a tty and hangs,
# so the payload survived) and completed by the pre-commit review, which pointed out that
# `runuser` is already modelled beside `su` in `_WRAPPERS`.
#
# Deliberately NOT in `_STDIN_SHELLS`: that set is matched against EVERY word in the stage,
# and these are ordinary English words, so `echo x | grep script` would flip from allow to
# block. This is the same reasoning that keeps `.` out of it -- putting `.` in the any-word
# set cost 100 over-blocks. Tested in COMMAND POSITION only, which is the only position
# where the launcher actually launches anything.
_LAUNCHER_SHELLS = frozenset(("script", "su", "runuser", "chroot", "unshare",
                              "nsenter", "newgrp", "sg", "systemd-run"))
# RESIDUAL, stated rather than pretended away, exactly as for `_STDIN_SHELLS`: this is
# an ENUMERATION and the family does not close. `newgrp`/`sg` were added a round after
# the first six, by a reviewer naming them rather than by any rule deriving them.
# Adding a name is free and costs nothing outside command position, so add rather than
# argue when one is found (`systemd-run -S` starts `$SHELL`). Containment is the same as ADR 0006: an unlisted name only
# helps an actor who already holds Bash, and every gated write still needs a logged lease.
# Words that sit BEFORE the command without being it. An assignment prefix is any
# `NAME=value` token; the rest are keyword prefixes bash allows ahead of a command. They are
# skipped when looking for the launcher, because `FOO=1 unshare` and `time script` both put
# a launcher in command position just as surely as a bare `unshare` does.
# `busybox`/`toybox` are MULTI-CALL DISPATCHERS: the applet name after them is the real
# command, and busybox's own unshare applet execs $SHELL when given no program, so
# `busybox unshare` launches a shell exactly as a bare `unshare` does. Modelled as a
# prefix rather than a launcher, so `busybox grep script` still reads as grep.
_CMD_PREFIX_WORDS = frozenset(("time", "command", "exec", "nohup", "builtin", "!",
                               "busybox", "toybox"))
# A REDIRECTION may sit anywhere in a simple command, including AHEAD of the command word
# (`2>/dev/null unshare` runs unshare), so the walk below steps over both halves of one.
# `_REDIR_RE` above is REUSED rather than re-spelled: a second redirection expression in
# this file would shadow it for every other parser walk, which is exactly the fail-open a
# review round caught here. Note `_lex` runs shlex with punctuation_chars, so an fd number
# is lexed APART from its operator -- `2>/dev/null` arrives as `2`, `>`, `/dev/null`, and
# the bare digit is not a redirection by itself.
# A COMPOUND stage hands the pipe to the command INSIDE it -- `| { unshare; }` and
# `| if unshare; then :; fi` both do -- so the walk has to see past the introducer. The
# reserved words are the same sets the grouping rules already use, and they count in
# COMMAND POSITION ONLY: the rule that keeps `grep -n done log` allowed applies here too,
# so `| grep for script` does not read `script` as a command.
#
# Splitting into simple commands is done by the CALLER, on the raw text, because doing it
# from tokens is quote-blind: shlex erases the difference between a `;` that separates
# commands and one that is an operand, so `| grep \; unshare` read `unshare` as a command
# word and over-blocked.
_COMPOUND_WORDS = _GROUP_OPEN | _GROUP_CLOSE | _GROUP_CONNECT
# An assignment prefix needs a valid IDENTIFIER before the `=`. Testing for a bare `=`
# anywhere read `./foo=bar unshare` as a prefix and then took `unshare` for the command.
_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z_0-9]*(?:\[[^]]*\])?\+?=")
# Compound openers whose next word is a VARIABLE or a SUBJECT rather than a command.
_GROUP_HEADERS = frozenset(("for", "select", "case"))
# `sudo` and `doas` are WRAPPERS, not launchers -- except in their shell modes, where a
# flag and no command operand start a shell that then reads the pipe (`sudo -s`, `sudo -i`,
# `sudo --shell`, `doas -s`). Proving there is no command operand needs the option-arity
# table this module refuses, so the FLAG is what is matched. Only the lowercase letters
# count: `-S` reads the PASSWORD from stdin, which consumes the pipe as data rather than as
# a program, and the uppercase flags carry no shell mode.
_SHELL_MODE_WRAPPERS = frozenset(("sudo", "doas"))
# The flag is matched in the wrapper OWN option run only -- the run ends at the first word
# that is not an option, so `sudo grep -i needle` never offers grep option to this test.
# A BUNDLE counts only when every letter in it is a no-argument flag (`-ns`); a letter that
# takes a VALUE means the rest of the token is that value, and reading `-ualice` as flags
# blocked an ordinary `sudo -ualice grep needle`. That list is short, closed and documented
# in the sudo and doas manuals, and being wrong about a letter costs a MISS on an exotic
# spelling rather than a block on an ordinary one.
#
_SHELL_MODE_LONG = frozenset(("--shell", "--login"))
_SHELL_MODE_NOARG = frozenset("AbEHKknPSsVvilL")


def _has_shell_mode_flag(toks):
    """Is a sudo/doas SHELL-MODE flag among these words?

    No option run, no value skipping, no arity: every word is asked. Scoping it to the
    wrapper own option run needed to know which options take a VALUE -- `sudo -u root -s`
    hid the flag behind an operand, and `sudo --user root --shell` hid it behind a long
    one -- and every attempt to model that was another row of the table this module
    refuses. The whole-stage scan is the same regime a wrapper already selects everywhere
    else here, with the same documented price: a word in the WRAPPED command data reads as
    the flag, so `sudo grep -i needle` blocks exactly as `sudo grep rm notes.txt` already
    did. A BUNDLE counts only when every letter is a no-argument flag, so `-ualice` is
    `-u` with its value attached rather than five flags.
    """
    for t in toks:
        if t.startswith("--"):
            # getopt_long accepts any unambiguous ABBREVIATION, so `--shel` selects
            # `--shell`. Every prefix is matched rather than the full spelling; an
            # abbreviation too short to be unambiguous is rejected by sudo itself, so
            # matching it costs a block on an invocation that would not have run.
            if len(t) > 2 and any(n.startswith(t) for n in _SHELL_MODE_LONG):
                return True
            continue
        if len(t) < 2 or not t.startswith("-"):
            continue
        # A BUNDLE is read left to right and stops at the first flag that takes a VALUE,
        # because the rest of the token is that value. `-su root` is `-s -u root` and
        # counts; `-ualice` is `-u` with its value attached and does not.
        for _n, c in enumerate(t[1:]):
            if c in "si":
                return True
            if c not in _SHELL_MODE_NOARG:
                break
    return False


def _shell_mode_launch(words):
    """A sudo/doas shell mode anywhere in this stage, wrapper-led or nested."""
    return (any(_basename(w) in _SHELL_MODE_WRAPPERS for w in words)
            and _has_shell_mode_flag(words))


def _launcher_in_any_simple_command(text):
    """Does any simple command in this text LEAD with a launcher?

    The split is over the raw text and is quote-aware, so an operand that merely spells a
    separator is not one. Unsplittable or unlexable text fails CLOSED, the same call the
    substitution bodies make.

    Each command is judged against its OWN words, LEXED. Sharing one flattened word list
    across the whole text let a wrapper in one command pair with a launcher-shaped data
    operand in another (`env true ; grep unshare notes`), and lexing matters because a raw
    split leaves the quote characters attached to a quoted name, which no set holds.
    """
    segs, ok = _split_simple_commands(text)
    if not ok:
        return True
    for s in segs:
        t = _lex(s)
        if t is None:
            return True
        if _leads_with_launcher(t, list(_stage_words(t))):
            return True
    return False


def _leads_with_launcher(toks, words):
    """Is a no-command shell LAUNCHER the thing this stage actually runs?

    Command position only, so `grep script` is untouched. Prefixes are stepped over; the
    first real command word decides. When that word is a WRAPPER it can hide the launcher
    among its operands (`env -i script -q /dev/null`), which is the one case that has to
    look at the whole stage -- the same shape `_starts_with_wrapper` is used for elsewhere.

    An OPTION reached in command position is where the arity question the module refuses
    to answer would come back: an unknown option may or may not swallow the word after it,
    so `/usr/bin/time -o timing.out unshare` has NO locatable command word without a table
    saying `-o` takes a value. Skipping the option and reading `timing.out` as the command
    is a fail-OPEN. So an option in command position marks the stage UNRESOLVED and the
    whole stage is asked instead -- the same arity-free move already made for wrappers,
    with the same known cost: `| time -p grep -c su` over-blocks on the English word.
    `-p` itself is exempt because it is already modelled as `time`'s grouping connector.
    """
    i, n = 0, len(toks)
    at_start = True                       # in COMMAND POSITION of some simple command
    unresolved = False
    first_cmd = None                      # index of the first real command word seen
    while i < n:
        t = toks[i]
        b = _basename(t)
        if not at_start:                  # operands of a command already found not to be
            i += 1                        # a launcher -- `grep script` is not `script`
            continue
        if t in _GROUP_HEADERS:
            # A HEADER, not a command: `for script in a`, `select unshare in a`,
            # `case script in`. The word after it is a variable or a subject, and reading
            # it as a command word blocked ordinary loops over launcher-shaped names. The
            # body is its own segment (`do grep x`), so nothing is lost by stopping here.
            return False
        if t in _COMPOUND_WORDS or b in _CMD_PREFIX_WORDS:
            i += 1
            continue
        if _ASSIGN_RE.match(t):
            i += 1                        # assignment prefix: `FOO=1 unshare`
            continue
        j = i + 1 if (t.isdigit() and i + 1 < n and _REDIR_RE.match(toks[i + 1])) else i
        m = _REDIR_RE.match(toks[j])
        if m:                             # `2` `>` `/dev/null`, or a bare `>` `file`
            i = j + 1 + (m.end() == len(toks[j]))
            continue
        if t.startswith("-") and t != "-":
            unresolved = True             # unknown arity: `/usr/bin/time -o FILE unshare`
            i += 1
            continue
        if b in _LAUNCHER_SHELLS:
            return True
        if b in _SHELL_MODE_WRAPPERS and _has_shell_mode_flag(toks[i + 1:]):
            return True
        # An UNRESOLVED command word cannot be ruled out. It matters HERE and not only at
        # the stage level because a prefix hides it from the peeled command word:
        # `busybox "$APPLET"` peels to `busybox`, which is resolved and harmless, while
        # the applet BusyBox actually dispatches is the word this walk is standing on.
        if any(ch in t for ch in _UNRESOLVED_CW_CHARS):
            return True
        if first_cmd is None:
            first_cmd = i
        at_start = False
        i += 1
    if unresolved:
        # An UNRESOLVED word among the candidates cannot be ruled out either -- the
        # command word is already unlocatable here, so `time -o /dev/null "$APPLET"`
        # offers no literal name to test and the expansion is the thing that runs.
        return (any(_basename(w) in _LAUNCHER_SHELLS for w in words)
                or any(ch in w for w in words for ch in _UNRESOLVED_CW_CHARS)
                or _shell_mode_launch(words))
    # The wrapper fallback is asked of the tokens FROM the command word, not from the
    # front: `time env -i script` puts a prefix ahead of the wrapper, and a
    # _starts_with_wrapper that does not model `time` reads `time` and answers no.
    rest = toks if first_cmd is None else toks[first_cmd:]
    return bool(_starts_with_wrapper(rest)) and (
        any(_basename(w) in _LAUNCHER_SHELLS for w in words)
        # ...and a NESTED shell mode: `env -i sudo -s` leads with a wrapper, so the real
        # program is among its operands and the flag is there too.
        or _shell_mode_launch(words))

# Characters that mean a command word is not what it LOOKS like. `$` is expansion
# (`| $SHELL`), the BACKTICK is the older substitution spelling (`| `printf bash``, which
# really does run bash), and the glob characters matter for the same reason they do in the
# helper guard: the shell expands `/bin/[b]ash` onto bash, so a literal-name test reads a
# command word that no set contains and calls it a non-shell.
# An EXTGLOB group, resolved to the text it wraps. shlex splits `/bin/ba+(s)h` into five
# tokens, so the command word reads as `ba+` and no shell name survives -- but bash
# expands it to `/bin/bash` and runs it. Substituting the group away puts the resolved
# spelling in front of the SAME name test, rather than adding a second rule.
#
# `!( )` is NOT in this set, and cannot be: it matches everything EXCEPT its contents,
# so `ba!(x)h` expands to `bash` among others and resolving it to the inner text gives
# `baxh` -- the one spelling that would read as harmless. A negation is unresolvable,
# and unresolvable is the fail-CLOSED case, handled separately below.
_EXTGLOB_RE = re.compile(r"[+@*?]\(([^()]*)\)")
# UNRESOLVABLE extglob: a negation, or an ALTERNATION. `!(x)` matches everything except
# its contents, and `@(s|z)` names two things at once -- resolving either to its inner
# text picks one spelling, and for `ba@(s|z)h` that is `bas|zh`, the harmless-looking
# one. Naming more than one thing is exactly the unresolved case, which fails CLOSED.
# The BODY of a command substitution, either spelling. A substitution is executed by
# definition, so an unresolved command word inside one is an unresolved command word --
# `| echo "$($SHELL)"` runs whatever $SHELL names, on the pipeline stdin, while the stage
# command word is `echo`. The shell-NAME test already saw literal names here; this is the
# same question asked of the spellings that resolve at run time. Costs 52 over-blocks,
# including the nested-substitution fail-closed below.
_SUBST_BODY_RE = re.compile(r"\$\(([^()]*)\)|`([^`]*)`")
_EXTGLOB_NEG_RE = re.compile(r"!\([^()]*\)|[+@*?!]\([^()]*\|[^()]*\)")

_UNRESOLVED_CW_CHARS = "$*?[{(" + chr(96)  # `(` is extglob: `ba+(s)h` expands to `bash`

# UNRESOLVED COMMAND WORD -> file modification (#553). The characters above answer
# "could this word BE a shell"; asked of the word that names the VERB they answer whether
# the command can be read at all. `P=rm;${P}${IFS}-rf${IFS}src` deletes the tree while its
# command word equals no verb, and every runner the gate knows (`sh -c`, `bash -c`,
# `env -S`, `watch`) carried that hole identically. Unresolved fails CLOSED here exactly
# as it does for the shell-NAME tests above.
#
# All three expansions are in scope -- `/b?n/r?` reaches /bin/rm and a brace list reaches
# `rm -rf src`, carrying no `$` at all -- but they are NOT asked the same question, and
# that split is the design. Substitution is unbounded: unreadable outright. Pathname and
# brace expansion resolve against NAMES, so they are asked whether they can reach a name
# this module acts on (_reaches_judged_name). Treating every glob as unreadable instead
# broke a documented contract: 519 asserts a globbed CASE PATTERN stays allowed, and the
# segment splitter hands its alternatives here in command position.
#
# MEASURED COST, differentially against this file at HEAD over 8,514 real shell-history
# commands (2026-08-29, #553): 209 flip from allow to block; 191 are not commands at all
# (continued argument strings and prose a history file recorded as separate lines),
# leaving 18 genuine -- 0.21%. Those are `eval "$(ssh-agent -s)"`-shaped shell-init
# idioms, backtick-quoted lines, and `sudo <cmd> "$VAR"`; 9 come from the wrapped branch.
# The helper guard's twin flips NOTHING on the same corpus, being scoped to segments that
# also NAME a helper. That measurement settled the issue's open question -- "how many real
# commands does this break, which is measurable against shell history rather than
# arguable" -- in favour of failing closed. The cost lands only WHILE a review is pending
# and is recoverable through the skip lease; a verb the gate cannot read is neither.


# Every name whose RECOGNITION changes the verdict of _runs_mod_verb / _segment_is_mod.
# A pattern is judged by whether it can reach one of these, so the set must be what those
# two look at when the word is literal, or the classifier disagrees with itself on the
# same command spelled two ways.
#
# Every name the walk special-cases has to be here, because each changes where the walk
# stops: find and sed are matched by command word rather than through _MOD_VERBS,
# reaching a WRAPPER selects the conservative all-token regime, and reaching a RESERVED
# word or NAME INTRODUCER makes the walk step over the pattern and read on. That last
# group was missing and cost a hole -- `tim? rm -rf src` and `functio? f { rm x; }; f`
# resolved to a word this set had no opinion of, so the literal `rm` behind them was
# never examined (codex, #553). Those, plus `su?o rm -rf src`, `watc? 'rm -rf src'`,
# `fin? . -delete` and `se? -i s/a/b/ f`, are all allowed at HEAD and blocked here.
#
# SHELL names are here too, and getting to that took two passes. They were excluded at
# first because 519's stdin-shell matrix asserted `printf 'hello' | /bin/[b]ash` stays
# allowed. But a pattern yields as many words as it matches, so `ba*` is `bash baz` in a
# directory holding both, and excluding shells let it through while it ran `baz` (codex,
# #553). A globbed shell spelling is an unresolved command word like any other, so the
# matrix now asserts it the same way as `$SHELL` and the exclusion is gone.
_JUDGED_NAMES = (frozenset(_MOD_VERBS) | frozenset(_DISPATCHERS) | _WRAPPERS
                 | _OPAQUE_INTRO | _RESERVED | _NAME_INTRO | _CMD_PREFIX_WORDS
                 | _TEST_OPEN | _SHELLS | _STDIN_SHELLS | _LAUNCHER_SHELLS
                 | _DASH_C_RUNNERS | frozenset(("find", "sed", "xargs")))

# Substitution characters, the half of _UNRESOLVED_CW_CHARS that stands for text this
# module cannot bound. `$` and a backtick can produce ANY string -- `${P}` may be assigned
# from a read -- so there is nothing to test a pattern against and the answer is simply
# "unreadable". The remaining characters are PATHNAME and BRACE expansion, which resolve
# against names, and those get the narrower question below.
_SUBST_CW_CHARS = "$" + chr(96)
_BACKTICK = chr(96)


# Longest command word the bracket scanner will read. Beyond it the word is answered
# "unreadable" rather than scanned -- see _squeeze_brackets.
_MAX_BRACKET_WORD = 1024


def _squeeze_brackets(w):
    """Replace every BRACKET EXPRESSION in `w` with `*`.

    `?` looks like the right stand-in -- a bracket expression matches one character -- and
    is wrong for a COLLATING SYMBOL, which matches one collating ELEMENT and can be
    several characters: under a locale where `ch` is one element, `wat[[.ch.]]` reaches
    `watch` while `wat?` matches nothing (codex, #553). `*` cannot under-match, and the
    only cost of over-matching here is an over-block, so it is the fail-CLOSED choice.

    A scanner rather than a regex, because bash's bracket grammar has three features a
    regex kept getting wrong (codex, #553, three rounds): a POSIX construct closes with
    its own `]` (`[[:alpha:]]`, `[[=m=]]`, `[[.hyphen.]]`), it can be one member among
    others (`[[:alpha:]_]`), and a `]` in FIRST position is a literal member (`[]m]`).
    Each miss left a stray `]` in the squeezed word, so `r[[:alpha:]]` became `r?]` and
    reached no verb.

    An UNTERMINATED `[` is left as a literal, which is what bash does with it too.
    """
    # A command word this long is not honest shape, and the scan below is worst-case
    # quadratic on adversarial bracket soup (`[[:x` repeated, with one `]` at the end):
    # each turn does a suffix-wide search for a terminator that never arrives. Rather
    # than bound the inner searches individually, an over-long word is answered `*` --
    # unreadable, the fail-CLOSED direction -- which also keeps a large Bash payload from
    # stalling a gate that fails open on timeout (codex, #553).
    if len(w) > _MAX_BRACKET_WORD:
        return "*"
    out = []
    i, n = 0, len(w)
    last_close = w.rfind("]")
    while i < n:
        if w[i] != "[":
            out.append(w[i])
            i += 1
            continue
        j = i + 1
        if j < n and w[j] in "!^":
            j += 1
        if j < n and w[j] == "]":         # a literal `]` as the first member
            j += 1
        closed = False
        while j < n:
            if w[j] == "[" and j + 1 < n and w[j + 1] in ":=.":
                k = w.find(w[j + 1] + "]", j + 2)
                if k < 0:
                    break                 # unterminated POSIX construct
                j = k + 2
                continue
            if w[j] == "]":
                closed = True
                j += 1
                break
            j += 1
        if not closed:
            # No `]` remains at all -> no later `[` can close either, so copy the rest
            # verbatim instead of rescanning it once per bracket. `rfind` is computed
            # once above rather than slicing the suffix per turn.
            if i >= last_close:
                out.append(w[i:])
                break
            out.append(w[i])
            i += 1
            continue
        out.append("*")
        i = j
    return "".join(out)


def _reaches_judged_name(w):
    """Can this pattern expand onto a name this module would act on?

    `/b?n/r?` reaches `rm` and must block; `*.md` reaches nothing and must not. Asking
    that rather than "does the word contain a glob character" is what keeps the
    read/mention contract -- 519 asserts a globbed CASE PATTERN stays allowed, and a
    blanket rule blocked it, and `./*.sh` with it.

    BRACE and EXTGLOB are answered "unreadable" without asking fnmatch, which has no
    notion of either grammar: `{rm,-rf}` and `r+(m)` reach a verb by syntax it would read
    as literal text.

    BRACKETS are squeezed by _squeeze_brackets first rather than handed to fnmatch,
    because Python translates `[...]` to a regex class and answers confidently but
    wrongly -- bash implements POSIX classes and Python does not, so `/bin/r[[:alpha:]]`
    reaches /bin/rm while fnmatch reads the literal set `[:alph` (codex, #553). After the
    squeeze `r[[:alpha:]]`, `r[m]` and `[b]ash` all reach a judged name and block; shell
    names are judged too, so the bracketed shell spelling is not an exception.

    The match is CASE-INSENSITIVE: `shopt -s nocaseglob` makes `/bin/R?` reach /bin/rm.
    Folding only widens what a pattern reaches, so it costs over-blocks, never coverage.

    A bracket character SURVIVING the squeeze means the word was not read: an ESCAPED
    delimiter -- a backslash before the closing bracket -- reaches /bin/rm, and that
    backslash is removed by tokenization before this sees it, so the scanner ends the
    expression at the wrong `]` and leaves a stray one (codex, #553). Which `]` was
    escaped cannot be recovered here, so a leftover bracket is answered "unreadable".
    """
    if any(ch in w for ch in "{("):
        return True                       # not fnmatch's grammar -- see the docstring
    squeezed = _squeeze_brackets(w)
    if "[" in squeezed or "]" in squeezed:
        return True                       # unread bracket syntax: fail CLOSED
    return _pattern_reaches(squeezed, _JUDGED_NAMES)


def _cmd_name(tok):
    """The part of `tok` that names the program, or the whole token when nothing can.

    `_basename` splits on the last `/`, which is right for a path and wrong for a token
    whose slash is not a path separator. Three shapes proved that in review (codex, #553):
    `${P:-rm}${Q%/foo}` and `{rm,/tmp/victim}` hide the slash INSIDE the construct, and
    `P='rm -rf src'; ${P}/victim` field-splits BEFORE the suffix attaches -- all three ran
    rm while basenaming to words with no expansion character left to notice.

    So a token that can FIELD-SPLIT -- any substitution, and brace expansion -- is never
    split: no prefix of it is reliably the program name, and returning it whole keeps its
    expansion characters visible, the fail-CLOSED direction. That costs the precision an
    earlier round advertised (`"$HOME/bin/tool"`, `./${dir}/script.sh` now block); unsound
    precision is worth less than the over-block it saves, and two attempts to keep it
    (nesting depth, then last-closer) each shipped a bypass.

    PATHNAME expansion still splits, because `*` and `?` do not match `/`, so the last
    component is the one that names the program. It can still match SEVERAL files, and
    that is handled where it matters rather than here: _unresolved_word answers a glob in
    a directory component, and _segment_is_mod judges the suffix a vanished pattern would
    promote. `/b?n/r?` therefore still resolves to `r?` and is judged against the verbs.
    """
    if any(ch in tok for ch in _SUBST_CW_CHARS) or "{" in tok:
        return tok
    return _basename(tok)


def _pattern_reaches(squeezed, names):
    try:
        pat = re.compile(fnmatch.translate(squeezed), re.IGNORECASE)
    except (re.error, TypeError):
        return True                       # unparseable pattern: fail CLOSED
    return any(pat.match(n) for n in names)


def _unresolved_word(w):
    """True if the shell rewrites this word into something this module cannot read.

    Asked of the RAW token, not a basename. Three things have to be distinguished, and
    each was a bypass when it was not (codex, #553):

      * a token that can FIELD-SPLIT -- any substitution, or a brace list -- is unreadable
        whole, because no prefix of it is reliably the program name. `"$HOME/bin/tool"`
        and `./${dir}/script.sh` are unresolved for this reason; basenaming them to
        `tool` / `script.sh` let `${P}/victim` and `${P:-rm}${Q%/foo}` through.
      * a glob in a DIRECTORY component can also yield several words even when the final
        component is literal: `/tmp/*/bash` can be `/tmp/a/bash /tmp/b/bash`, where the
        first executes the second. Unreadable too.
      * only when the directory part is clean does the last component name the program,
        which is what keeps `/b?n/r?` resolving to `r?` and judged against the verbs.

    TILDE expansion is unreadable when it is the WHOLE word: `~` becomes $HOME, so
    `HOME=/bin/rm; ~ -rf src` runs rm while the word names nothing (codex, #553). With a
    `/` in it the last component still names the program (`~/bin/tool` is `tool`), so only
    the directoryless spelling -- `~`, `~user` -- is unresolved.

    KEEP IN STEP WITH marker_check._unresolved_word, which asks the same question of the
    helper guard -- against the HELPER names there, since that is the list its callers
    act on.
    """
    if not w:
        return False
    if any(ch in w for ch in _SUBST_CW_CHARS) or "{" in w:
        return True
    if w.startswith("~") and "/" not in w:
        return True
    head, sep, tail = w.rpartition("/")
    if sep and any(ch in head for ch in "*?[("):
        return True
    name = tail if sep else w
    if not any(ch in name for ch in _UNRESOLVED_CW_CHARS):
        return False
    return _reaches_judged_name(name)


# Compound-command keyword sets -- see the definitions above _FUNC_NAME.


def _group_delta(words):
    """How much this segment opens or closes, counting only the LEADING run.

    A compound keyword is one only in command position, and segments are already split on
    separators, so the openers/closers of a segment are exactly its leading words -- `{ if
    true` opens twice, `fi` closes once. Counting the keyword ANYWHERE instead was measured
    at 1,161 over-blocks against the 1,105 this shape costs at its own round, because `if`, `for` and `done` are
    ordinary words in ordinary commands (`grep -n done log`) and a stray one opened a depth
    nothing closed. Both figures are against the same corpus, but they are a HISTORICAL
    PAIR -- taken at the round the alternative was measured, not against the final code.
    1,561 was the total at the last round that could be measured; the launcher names added
    afterwards (see `_LAUNCHER_SHELLS`) are explicitly UNMEASURED, so no figure in this file
    describes the shipped classifier exactly. ADR 0032's trajectory table says which round
    produced which number and supersedes anything quoted here.

    CONNECTORS are stepped over rather than ended on. `then`, `do`, `else` and `elif` sit in
    command position without being commands, so stopping at them made the walk asymmetric:
    the inner `if` of `if true; then if true; then ...; fi; fi` went uncounted while its `fi`
    still closed, driving the depth to zero a whole compound early.
    """
    delta = 0
    for w in words:
        if w in _GROUP_CONNECT:
            continue                      # in command position, but not a command
        if w in _GROUP_OPEN:
            delta += 1
        elif w in _GROUP_CLOSE:
            delta -= 1
        else:
            break                         # past the preamble; the rest is this command's data
    return delta


def _carries_no_command(segtext):
    """True for a stage that holds no command at all: empty, or only a comment.

    `_normalize` turns a NEWLINE into `;`, so `printf 'rm -rf src' |` + newline + `bash` --
    one ordinary pipeline, and one bash accepts -- arrives here as a `|` feeding an empty
    stage, then a `;` before the shell. Reading that `;` as the end of the pipeline dropped
    the fed state one stage before the receiver. A comment after the pipe does the same.
    """
    stripped = segtext.strip()
    return stripped == "" or stripped.startswith("#")


def _find_exec_positions(toks):
    """Indices of every -exec/-execdir/-ok/-okdir TOKEN in `toks`. Returned as a set so
    callers get O(1) membership, not another O(n) scan per lookup -- see the O(N^2) note
    where this is walked below.

    DELIBERATELY token presence, not find-expression parsing. `find . -name -exec` does
    pass the literal word `-exec` as -name's filename PATTERN, so counting it as a
    predicate over-blocks -- cubic raised exactly that on #562. Two successive attempts
    to be precise about it BOTH turned the over-block into a fail-OPEN, each found by a
    later reviewer:

      1. "not preceded by a string primary" -- `find . -name -name -exec unshare ';'`,
         where the first -name eats the second and the -exec IS real.
      2. left-to-right consuming each KNOWN string primary's operand -- `find . -printf
         -name -exec unshare ';'`, where the unlisted -printf eats -name, so the walk
         reaches -name as a primary and lets it eat the real -exec.

    (2) is the general shape: any operand-taking primary missing from the table puts a
    listed primary NAME into data position, and the residual flips from over-block to
    bypass. Getting it right needs find's whole primary/arity table across GNU and BSD,
    re-verified as find grows -- an unbounded enumeration guarding a security boundary,
    where every gap is a hole rather than a nuisance.

    And it buys almost nothing, because the caller does not stop here. Below the depth
    cap the payload after each position is EXTRACTED and judged on its own contents, so
    a trailing `-exec` (a pattern, with nothing after it) is allowed for having no
    payload -- no grammar needed. Only AT the cap, where no payload is examined at all,
    does presence decide, and there over-blocking is the whole point. KEEP IT.
    """
    return frozenset(i for i, t in enumerate(toks)
                     if t in ("-exec", "-execdir", "-ok", "-okdir"))


def _may_read_program_from_stdin(segtext, _depth=0):
    """Could this pipeline stage be a shell, running whatever the producer wrote?

    Deliberately WIDE, and free of any option-arity table. Deciding this from the flags
    -- is there a `-c`? does `-s` mean stdin? -- is the arity question this module refuses
    to answer, and it failed OPEN four different ways when tried (`bash --norc` read as
    "-c is present", `bash --rcfile -c` read the option's VALUE as the option). It is not
    needed: the pipeline STRUCTURE already says the stage is being fed, so the only
    remaining question is whether the thing being fed might be a shell.

    So: a shell name anywhere in the stage counts, tokens are re-split on whitespace first
    (`env -S 'bash -s'` arrives as ONE token), and a command word carrying an expansion or a
    glob (`| $SHELL`, `| /bin/[b]ash`) counts too. This only decides whether to ALSO scan the
    producer, so a false positive costs precision on one command while a false negative is a
    fail-OPEN.
    """
    toks = _lex(segtext)
    if toks is None:
        return True                       # unparseable stage: assume the worst
    words = list(_stage_words(toks))
    if any(_is_stdin_shell(_basename(w)) for w in words):
        return True
    # An option BUNDLE with its value attached. `env -iS'bash -s'` lexes to `-iSbash -s`,
    # whose first word is `-iSbash`: peeling ONE option letter leaves `Sbash`, and peeling a
    # fixed number never terminates, because the bundle length is the caller's to choose.
    # Asking whether a dash-word ENDS WITH a shell name is O(names) instead of O(length^2),
    # which matters in a file that has already been bitten twice by quadratic scans.
    # The version-qualified spelling has to be asked here too, not only on the ordinary-word
    # path above: `env -iSpython3.12` bundles the interpreter into a dash-word, and an
    # exact-suffix test alone answers False for it while `env -iSpython3` answers True.
    if any(w.startswith("-")
           and (any(w.endswith(n) for n in _STDIN_SHELLS) or _ATTACHED_INTERP_RE.search(w))
           for w in words):
        return True
    # ...and the same bundle taken APART, for the spelling neither path above reaches.
    # `_stage_words` pre-splits a leading `-S<program>` into its own word, so a bare
    # `-Slldb-19` is already answered -- but not `-iSlldb-19`, where the S sits inside the
    # bundle; and the suffix search is deliberately dash-free, because an option's own data
    # ends with `-lldb-19` too (see `_ATTACHED_INTERP_RE`). So pull the split-string operand
    # out by parsing env's options and ask it the ordinary whole-name question.
    # KEEP IN STEP WITH marker_check.
    # The operand is LEXED, not `str.split()`: `env -S` evaluates quoting, so `-iS\'lldb"-19"\'`
    # runs `lldb-19` while a raw split yields the literal `lldb"-19"` and matches nothing.
    # Unlexable fails CLOSED, as everywhere else here.
    # PRESENCE of the name and of the option, each asked of the whole stage -- deliberately
    # NOT "is env the command word, and is this option its own". That narrowing was tried
    # and withdrawn: locating env's own option run means knowing which env options take a
    # SEPARATE operand (`-u FOO`, `-C DIR`, `--argv0 X`), which wrapper preamble precedes it
    # (`sudo -u root env -S ...` stops at `root`), and how leading redirections shift it --
    # and each gap in that knowledge is a fail-OPEN, three of which review found in one
    # pass. What it bought was the contrived over-block below. Cross-product, and accept it.
    if any(_basename(w) in _ENV_NAMES for w in words) \
       and any(_env_names_split_string(w) for w in words):
        return True
    # A stage can RUN a shell without naming one in command position: `eval "$A"` resolves to
    # bash at run time, and its command word is `eval`. So the operands this stage EXECUTES
    # are asked the same two questions the stage itself was.
    for prog in _executed_operands(toks):
        if any(ch in prog for ch in _UNRESOLVED_CW_CHARS):
            return True
        # LEXED, not split: `env -S "env -i 'bash'"` splits into the word `'bash'`, whose
        # quotes are part of the string, so the name test missed it. The lexer resolves
        # the quoting the shell would; a lex failure falls back to the raw split, which is
        # the wider of the two.
        _pt = _lex(prog)
        _pw = prog.split() if _pt is None else list(_stage_words(_pt))
        if any(_is_stdin_shell(_basename(w)) for w in _pw):
            return True
        # ...and the command-position-only class, which the any-word test above cannot see.
        # An executed operand IS a program, so every simple command in it gets the same walk
        # the stage gets: `env -S 'sudo -u root perl5.36-x86_64-linux-gnu'` runs the
        # interpreter on this pipe, and so does a `-c 'true; <name>'` two commands along.
        if _cmdpos_receiver_in_any_simple_command(prog):
            return True
        # ...and the LAUNCHER question, which the first cut asked only of the stage.
        # `find . -maxdepth 0 -exec unshare \;` does not read stdin itself, so the pipe
        # is still unread when `unshare` execs a shell and that shell runs the payload.
        if _launcher_in_any_simple_command(prog):
            return True
    # No `time` peel here, unlike marker_check: `time` is already in `_RESERVED`, which
    # `_effective_command_word` skips, so `time source /dev/stdin` resolves to `source`
    # on its own. The twin needs an explicit peel only because ITS walk must keep seeing
    # `time` as a write-capable verb for the audit-log check -- see the note there.
    cw = _effective_command_word(toks)
    # `.` and `source` are the two POSIX/bash spellings of the same builtin, and
    # `. /dev/stdin` / `source /dev/stdin` both run the piped text. Both are tested in
    # COMMAND POSITION only, unlike every other name in `_STDIN_SHELLS`: a bare `.` is an
    # ordinary argument (`find . -name x`) and a bare `source` is an ordinary word
    # (`grep source` names it as a PATTERN, not a command) -- putting either in the
    # any-word name set cost 100 over-blocks for `.` and a further over-block for `source`
    # (`printf 'rm -rf src' | grep source`, raised by Codex on #562), for a shape that is
    # always a command word when it means anything.
    if cw and _basename(cw) in (".", "source"):
        return True
    # ...and the same command-position-only rule for the interpreter spellings that wear a
    # data shape (`perl5.36-x86_64-linux-gnu`, `lldb-19`). Asked of the WALK rather than of
    # `cw`, because `cw` lands on a wrapper option's operand -- see `_runs_cmdpos_receiver`.
    if _runs_cmdpos_receiver(toks):
        return True
    # Same command-position-only rule, same reason: a LAUNCHER with no program operand execs
    # a shell that then reads this pipe. `grep script` is unaffected because `script` is not
    # in command position there.
    #
    # It canNOT be asked of the PEELED command word, which is the trap the first cut fell
    # into: `script`, `su`, `runuser` and `chroot` are themselves in `_WRAPPERS`, so peeling
    # steps straight past them and `| su` read as harmless. So ask the LEADING token, plus
    # the whole wrapper run when one leads -- the same shape `_starts_with_wrapper` already
    # uses for unresolved words, and for the same reason: a wrapper hides the real program
    # among its operands. `env -i script -q /dev/null` is why the second half is needed.
    #
    # Testing `toks[0]` alone was the first cut and it was wrong twice over: an ASSIGNMENT
    # prefix (`FOO=1 unshare`) and a `time`/`exec`/`nohup` prefix both push the launcher off
    # the front, and `unshare`/`nsenter` are not in `_WRAPPERS`, so neither branch fired.
    # Walk the command-PREFIX run instead -- assignments and those keywords are prefixes,
    # not commands -- and stop at the first real command word.
    if _launcher_in_any_simple_command(segtext):
        return True
    # find hands `-exec` a command of its OWN to run, and find does not read stdin itself,
    # so the pipe is still unread when that command execs a shell. The payload gets the
    # same receiver questions the stage got -- the any-word shell test already saw
    # `-exec bash ;`, but a LAUNCHER is command-position-only and was invisible there.
    # Gated on `find` being named, exactly as the write-verb walk gates its own -exec
    # extraction, so no other command pays for the scan.
    # Anchored on find being the COMMAND, not merely a word in the stage: `grep -e find
    # -e -exec -e unshare` names all three as PATTERNS and executes none of them. Same
    # anchor the write-verb -exec extraction uses, for the same reason.
    _fcw = _basename(cw) if cw else ""
    _is_find_exec = (_fcw == "find"
                     or (_starts_with_wrapper(toks)
                         and any(_basename(w) == "find" for w in words))
                     # ...and through a MULTI-CALL dispatcher, whose find applet is the
                     # same find: `busybox find . -exec unshare ;`.
                     or (_fcw in ("busybox", "toybox")
                         and any(_basename(w) == "find" for w in words)))
    # `_is_find_exec` says only that the command IS find, not that it carries an execution
    # predicate. Returning True at the cap on that alone turned a benign four-deep
    # `find . -name x` -- which has no payload to examine -- into a block. Require an
    # actual exec predicate, so the fail-closed answer covers only genuinely unexamined
    # payloads.
    #
    # `_find_exec_positions` answers that by TOKEN PRESENCE, not by parsing find's
    # expression grammar -- see its docstring for why the two attempts to be precise
    # about `find . -name -exec` (where `-exec` is a filename pattern, not a predicate)
    # both became fail-OPENs. The residual is an over-block on a file literally named
    # `-exec`, which is the direction this module chooses everywhere else.
    _find_exec_pos = _find_exec_positions(toks) if _is_find_exec else frozenset()
    if _is_find_exec and _depth >= 4 and _find_exec_pos:
        # DEPTH-CAPPED, and not silently skipped. The condition below used to gate on
        # `_depth < 4` alone, so reaching the cap fell through this branch entirely --
        # unlike the substitution recursion further down, which already fails CLOSED
        # at its own cap. A `find -exec` payload nested this deep is UNEXAMINED, not
        # checked-and-clean, so it gets the same fail-closed answer.
        return True
    if _is_find_exec and _depth < 4:
        # INDEX-controlled, so a payload is never rescanned as predicates. Restarting the
        # search from the token after each `-exec` re-read every operand of the payload
        # just collected, so N `-exec`-looking OPERANDS cost O(N^2): a 1,400-operand
        # command measured 6.04s, past the 5s hook timeout -- and a timed-out hook writes
        # no decision, which the harness reads as ALLOW. Advance past the terminator.
        # `_find_exec_pos` membership is a SET lookup, so this stays O(1) per token and
        # does not reopen that cost.
        _fi, _fn = 0, len(toks)
        while _fi < _fn:
            if _fi in _find_exec_pos:
                _payload, _fj = [], _fi + 1
                while _fj < _fn:
                    _ft2 = toks[_fj]
                    if _ft2 == ";" or (_ft2 == "+" and _payload
                                       and _payload[-1] == "{}"):
                        break
                    _payload.append(_ft2)
                    _fj += 1
                # REQUOTED, not space-joined: find execs the payload directly, so its
                # argv boundaries are real and punctuation inside an operand is literal.
                # A bare join turned `-exec grep "foo; unshare" ;` into two commands and
                # blocked on grep data.
                if _payload and _may_read_program_from_stdin(
                        " ".join(shlex.quote(_p) for _p in _payload), _depth + 1):
                    return True
                _fi = _fj + 1
                continue
            _fi += 1
    if cw and any(ch in cw for ch in _UNRESOLVED_CW_CHARS):
        return True
    # A WRAPPER hides the real program among its operands, and peeling it can land on the
    # wrong word: `env -u X /bin/[b]ash` peels to `X` -- the operand of `-u` -- so the
    # globbed receiver behind it was never tested. Asking the whole stage instead is the
    # arity-free answer, and it is scoped to wrapper-led stages because asking it of EVERY
    # stage costs 8.63% (worse than the option the issue rejected) while this costs ZERO:
    # 1,440 either way, measured. A glob in an ordinary argument (`grep foo *.py`) is
    # untouched; a glob in a wrapper's operands is exactly the thing that runs.
    if _starts_with_wrapper(toks) and any(
            any(ch in w for ch in _UNRESOLVED_CW_CHARS) for w in words):
        return True
    # Last: the extglob spelling, resolved. Guarded by the substitution actually changing
    # something, so this cannot recurse -- `_EXTGLOB_RE` only ever shortens the text.
    _flat_dollar = 0
    for _m in _SUBST_BODY_RE.finditer(segtext):
        # Only the `$(` spelling is counted, because only `$(` openers are counted below.
        # A shared counter let an unrelated backtick substitution pay for a `$(` opener --
        # one backtick match plus one `$(` opener reached one-for-one and read as fully
        # resolved, while the nested `$( ( . /dev/stdin ) )` the flat pattern could not
        # cross ran the piped payload.
        _flat_dollar += _m.group(1) is not None
        _body = _m.group(1) or _m.group(2) or ""
        # The body is a COMPOUND command, so it gets the same treatment the outer command
        # got: SPLIT, then every segment asked. Asking the body as one stage reads only its
        # first command word, and `$(true; . /dev/stdin)` hides the `.` behind a harmless
        # `true` -- verified running the piped payload in real bash. The unresolved-character
        # test alone is likewise too weak, because `. /dev/stdin` is a literal name this
        # function knows and the outer stage (`echo`) does not. Recursion terminates because
        # a segment is no longer than the body and the body is strictly shorter than the text
        # it came from (the parens are gone); the depth cap is belt-and-braces, and reaching
        # it means a nest this cannot read, which is the fail-CLOSED case.
        if _depth >= 4:
            return True
        _segs, _split_ok = _split_simple_commands(_body)
        if not _split_ok:
            return True                   # unsplittable body: assume the worst
        if any(_may_read_program_from_stdin(_s, _depth + 1) for _s in _segs):
            return True
        if any(ch in _body for ch in _UNRESOLVED_CW_CHARS):
            return True
    # NESTED, and not guessed at: `$( ($SHELL) )` has inner parens the flat pattern cannot
    # cross, so counting openers against matches is how this notices it cannot read the
    # text. Same exit as nested extglob -- unresolved fails CLOSED. The regex is also blind
    # to QUOTING, so an inert `echo '$($SHELL)'` reads as a receiver; that is an over-block
    # in the safe direction, and making it quote-aware means a second parser here.
    if segtext.count("$(") > _flat_dollar:
        return True
    # UNBALANCED, and not guessed at either. The flat pattern assumes the first `)` closes
    # the substitution, and a `case` PATTERN breaks that assumption without nesting anything:
    # `$(case x in x) $SHELL;; esac)` extracts the body `case x in x` and never sees the
    # `$SHELL` receiver behind it -- verified running the piped payload in real bash. Which
    # `)` bash treats as a close is context-sensitive (a depth counter reads the case pattern
    # as the close too, and lands on the same wrong body), so this is the third construct the
    # module refuses to resolve rather than model: when the parens in a substitution-bearing
    # stage do not balance, the extraction above cannot be trusted and unresolved fails
    # CLOSED. Scoped to stages that actually HOLD a substitution, because an ordinary `case`
    # is not relying on the extraction and pays nothing.
    # Scoped to `$(` alone, NOT backticks: a paren cannot terminate a backtick substitution,
    # so an imbalance says nothing about how a backtick body was extracted, and including
    # them only over-blocked (``| echo "`date` ("`` was read as a receiver for no reason).
    # KNOWN BYPASS, left open deliberately: the count is QUOTE-BLIND, so an inert `(` inside
    # the body re-balances it -- `$(case x in x) echo "("; . /dev/stdin;; esac)` counts equal
    # and is NOT caught. A `case`/`esac` NAME tripwire was tried and reverted: segments are
    # split on `;` before this runs, so `esac` lands in a different segment than the `$(` and
    # the tripwire never fires on the very shape it was written for. Making the count
    # quote-aware means a second parser here. This rule is kept because it costs zero measured
    # over-blocks and does catch the unquoted spelling; the quoted one is recorded with the
    # rest of the residual family in ADR 0032 rather than chased with a fourth refinement.
    if "$(" in segtext and segtext.count("(") != segtext.count(")"):
        return True
    if _EXTGLOB_NEG_RE.search(segtext):
        return True                       # a negated pattern names anything: fail closed
    deglob = _EXTGLOB_RE.sub(r"\1", segtext)
    if _EXTGLOB_RE.search(deglob) or _EXTGLOB_NEG_RE.search(deglob):
        # NESTED, and one substitution pass does not reach it: `ba@(+(s))h` still holds a
        # group after the inner one is resolved. Iterating to a fixed point is just a slower
        # guess at a grammar, so this takes the same exit the negation and the alternation
        # take -- unresolved, and unresolved fails CLOSED.
        return True
    if deglob != segtext:
        toks = _lex(deglob)
        if toks is None:
            return True
        # BOTH name questions, not just the any-word one: `perl5.36-x86_64-linux-@(gnu)`
        # resolves to a command-position receiver, and the unresolved-character test above
        # never fired because shlex left `@` on the command word and `@` is not one.
        return (any(_is_stdin_shell(_basename(w)) for w in _stage_words(toks))
                or _runs_cmdpos_receiver(toks))
    return False


def _stage_words(toks):
    """Every word this stage could resolve to a command NAME.

    Whitespace-splitting each token is not enough, because an option can carry its value
    ATTACHED: BSD/macOS `env -S'bash -s'` lexes to the single token `-Sbash -s`, whose first
    word is `-Sbash` and matches no shell. That is the third attached-operand miss in this
    family, so the peel is general rather than env-specific -- drop the leading dashes and
    one option letter, and take everything past a long option's `=`. Over-generating here
    is free: these words only decide whether to ALSO scan the producer.
    """
    for t in toks:
        forms = [t]
        # A COMMAND SUBSTITUTION inside an argument inherits the pipeline stdin, so
        # `printf <payload> | echo "$(bash)"` runs the payload while the stage command word
        # is `echo`. Splitting the substitution punctuation into whitespace hands the body
        # to the SAME shell-name test the stage itself gets, rather than adding a second
        # rule -- so a substitution counts only when it actually names a shell.
        if "$(" in t or chr(96) in t or "(" in t:
            forms.append(t.replace("$(", " ").replace(chr(96), " ")
                          .replace("(", " ").replace(")", " "))
        if t.startswith("-"):
            forms.append(t.lstrip("-")[1:])       # value glued behind a short option
            forms.append(t.partition("=")[2])     # ...or behind a long one
        for f in forms:
            for w in f.split():
                yield w


def _piped_shell_producers(pairs):
    """Text feeding each pipeline stage that might be a shell.

    A shell given neither `-c` nor a script operand runs whatever stdin produced, so
    `printf 'rm -f src/impl.py' | bash` performs the write even though NO segment holds a
    verb in command position: the payload is quoted DATA to printf, and the bash stage has
    no operand at all. The `<<<` transport was closed by an operand branch a pipe never
    reaches, and the pre-#519 raw regex caught this one -- so leaving it is a REGRESSION of
    this module, not a gap inherited from it.

    What the producer WRITES is not recoverable by parsing (`printf '%s%s' r 'm -rf src'`
    assembles the verb from two individually inert operands), so the answer is not a better
    parse but the older, wider one: hand the producer text to the raw regexes. Scoping the
    scan to the PRODUCER rather than to the whole command is what keeps it cheap --
    measured over 34,758 real commands, scanning the whole command on any shell name
    over-blocked 2,693 of them (7.7%, mostly `bash tests/foo.sh` beside an unrelated `git`)
    while the producer scan over-blocks 1,561 (4.49%). Both figures are against the SAME
    corpus and the SAME code -- the LAST MEASURABLE commit, not the shipped one (see the
    launcher note above and ADR 0032); ADR 0032 carries the full table and the per-rule
    isolation, and any number quoted here must match it.

    RESIDUAL, inherited rather than introduced: the raw scan misses a verb the producer
    assembles from separate operands, and it always did. `bash < payload.sh` carries no
    producer text at all, and the pre-#519 regex could not see that file either.

    GROUPING IS TRANSPARENT, and getting that wrong was a live fail-open in two successive
    cuts of this function. The splitter breaks on `(`, `)` and on every `;`, so the payload
    -- or the shell -- can sit behind what merely LOOKS like a pipeline boundary:
    `(printf 'rm -rf src') | bash`, `{ printf 'rm -rf src'; } | bash`,
    `printf 'rm -rf src' | (bash)`, `printf 'rm -rf src' | { :; bash; }` and its
    parenthesised twin were each measured executing the write while classifying as a read.

    So a GROUP DEPTH is tracked, and inside a group a separator separates nothing that
    matters here: only a `;`/`&`/`&&`/`||` at depth 0 starts a new pipeline. Counting `{`
    and `}` as whole WORDS is what keeps `"${VAR}"` from being read as a group. This
    subsumes the narrower "a segment that is only `}`" rule that closed the producer half
    but left the receiver half open.

    Widening the producer to the whole command prefix would close the same family without
    any of this, and was measured mid-development at 559 over-blocks (1.61%) against 43 for
    the pipeline scope at that same commit, because a multi-line command drags every earlier
    line into the scan. The scope decision is what that comparison settled; the LAST MEASURED
    total for the pipeline scope is 1,561, the rest being the grouping, indirection and newline rules
    afterwards (isolated in ADR 0032).

    ONE producer per pipeline, from its LAST candidate stage. Every earlier candidate's
    producer is a prefix of that one, so the regexes see the same text either way -- and
    building them all is O(stages^2) BYTES, which is how the `watch` scan above reached
    218 MB inside a hook whose timeout reads as allow. Pipelines partition the command, so
    the emitted slices are disjoint and this stays linear.
    

    RESIDUAL, deliberate, and an OVER-block: inside a `case` a `|` separates PATTERN
    ALTERNATIVES rather than pipeline stages, so `case foo in 'rm -rf src'|bash) :;; esac`
    reads as a pipe feeding `bash` and the quoted pattern is raw-scanned. Closing it needs
    case-pattern state -- where the `in` ended, where the `)` closes -- and getting THAT
    wrong in the other direction turns a real pipe into an inert pattern, which is a
    fail-OPEN. An over-block is the safe error and this one is narrow: it needs a pattern
    that BOTH contains a write verb AND names a shell in an alternative, so ordinary
    `case x in a|b)` and `case $x in *.py|*.sh)` are untouched -- both verified. Pinned in
    the suite so the trade stays visible rather than being rediscovered as a bug.
    """
    # TWO depths, each clamped at zero, never one sum. A `case` pattern terminator is a bare
    # `)` with no opener -- `case x in x) printf 'rm -rf src';; esac | bash` -- so a single
    # counter let that `)` cancel the `case` keyword's depth, and the `;;` behind it then
    # discarded the producer. Kept apart, an unmatched `)` clamps its own counter at zero and
    # cannot reach into the keyword one.
    out, start, last, fed, bare = [], 0, None, False, False
    pdepth = kdepth = 0
    # A case pattern's `)` closes no group (#1119) -- see shell_lex._paren_closes.
    _closes = shell_lex._paren_closes(pairs)
    for i, (op, seg) in enumerate(pairs):
        pdepth = max(0, pdepth + op.count("(") - _closes[i])
        depth = pdepth + kdepth
        # A PIPE FEEDS AT ANY DEPTH, and this test has to come first. Folding it into the
        # in-a-group branch meant a pipeline written entirely inside a group --
        # `(printf 'rm -rf src' | bash)`, `{ printf 'rm -rf src' | bash; }` -- had its pipe
        # ignored, so the shell was never seen as fed. Depth suppresses only the SEPARATOR,
        # which is the single thing it is there for.
        if _is_pipe(op):
            fed = True
        elif (op and all(ch in "()" for ch in op)) or depth > 0:
            pass                          # grouping: does not terminate the pipeline
        elif fed and bare:
            pass                          # a normalized newline/comment between | and the shell
        else:                             # `;`, `&`, `&&`, `||` start a new pipeline
            if last is not None:
                out.append(" ; ".join(p[1] for p in pairs[start:last]))
            start, last, fed = i, None, False
        if fed:
            # CHARGE FIRST. _may_read_program_from_stdin walks the operands this stage
            # EXECUTES, which is the same potentially quadratic walk the budget charged at
            # the end of is_file_mod exists to bound -- and this loop reached it once per
            # stage without paying. A 60,004-character command took about 3.8s, and the
            # hook it backs has a 5s timeout after which NO decision is written, which the
            # harness reads as ALLOW. Overrunning leaves the budget negative, so the charge
            # downstream fails CLOSED. The gate copy already charged here.
            #
            # MEMOIZED across the expansion-aware readings, which re-walk the very same
            # stages: charging each reading separately spent a 4,000-token budget on a
            # 663-character read whose one pipeline was simply seen 64 times (codex, #553).
            # Answering from the memo is not work, so it is not charged; a MISS pays in
            # full, which keeps the bound on the walk this budget exists to bound.
            _stdin_used.append(seg)      # what a cached verdict depends on (is_file_mod)
            if seg in _stdin_memo:
                _reads_stdin = _stdin_memo[seg]
            else:
                _scan_budget[0] -= len(seg.split())
                if _scan_budget[0] < 0:
                    break
                _reads_stdin = _may_read_program_from_stdin(seg)
                _stdin_memo[seg] = _reads_stdin
            if _reads_stdin:
                last = i
        bare = _carries_no_command(seg)
        # Counted loosely, and safe BECAUSE of the ordering above. A literal `{` argument
        # (`echo { ; printf ... | bash`) leaves a depth this reader never closes, but with
        # the pipe branch first the only consequence is that a separator stops resetting --
        # which WIDENS the producer. Depth can never hide a pipe, so an over-count costs
        # precision and never opens a hole; the clamp keeps a stray `}` from going negative.
        words = seg.split()
        kdepth = max(0, kdepth + _group_delta(words))
    if last is not None:
        out.append(" ; ".join(p[1] for p in pairs[start:last]))
    return out


def _defuse_comments(s):
    """Blank the SEPARATOR characters inside shell comments, quote-aware, leaving all other
    text -- and the newlines that end the comments -- exactly where they were.

    A comment runs from an unquoted `#` in word position to the end of its LINE, and it can
    contain anything, including `;`. _normalize rewrites newlines to `;` a moment later, so
    a comment reaching the splitter intact arrives as ordinary segments: `printf <payload> |
    # ; ignored` + newline + `bash` split into a comment segment AND a bare `ignored`, which
    read as a real command and ended the pipeline one stage before its shell.

    DEFUSING rather than DELETING is the whole point, and deleting was tried first: it moved
    14 real commands from block to ALLOW, because a comment holding an apostrophe (`# the
    caller's copy`) had been making the whole command unparseable, and unparseable is the
    fail-CLOSED path. Removing the comment removed the apostrophe, the command parsed, and
    the gate honestly allowed it. A change to a fail-closed classifier may only ever ADD
    blocks; blanking in place keeps every byte of length and every scannable word where the
    raw regexes already saw them.

    QUOTES inside the comment are blanked too, and that is the one thing keeping them would
    cost: bash ignores quoting in a comment entirely, so a comment holding an apostrophe
    changes the quote state of everything AFTER it. Two of them balance -- `# '` + newline +
    `rm -rf src` + newline + `# '` -- and the write in between reads as quoted text; one of
    them unbalances, and `# the caller's copy` + newline + `cat > src/impl.py` measured
    ALLOW at the gate for exactly that reason. Both are fail-OPENS, and both close here.

    Word position matters -- bash treats `a#b` and `sed 's#a#b#'` as ordinary text, so a `#`
    only opens a comment after whitespace, a separator, or at the start of the command. It
    is tracked as explicit STATE rather than read back off the previous output character,
    because that character does not say whether it was escaped or quoted, and two spellings
    turn on exactly that: `)` can close a substitution INSIDE the current word, so
    `echo $(true)#x` is one word; and an ESCAPED space is an ordinary character, so
    `echo foo\\ #notcomment` is one word too. Both were read as comments, and both blanked
    the real separator that followed.
    """
    out, in_s, in_d, esc = [], False, False, False
    dq_failed = False                     # an unclosed opener in "…": stop rescanning (#1101)
    word = True                           # a `#` HERE would open a comment
    group = []                            # one bit per open paren: subshell or substitution
    pending = []                          # third reading: heredocs whose bodies start at the next newline
    i, n = 0, len(s)
    while i < n:
        ch = s[i]
        if (_lex_reading[0] and not (esc or in_s or in_d)
                and s.startswith(chr(92) + chr(10), i)):
            # A continuation: joined after this pass, and invisible to word position, so
            # `x \<nl># c` stays a comment and `a\<nl>#b` stays a word.
            out.append(s[i:i + 2])
            i += 2
            continue
        # One delimiter decode per unquoted `<`, for the heredoc branch below.
        hd = (shell_lex._heredoc_delim(s, i)
              if _lex_reading[0] and ch == "<" and not (esc or in_s or in_d) else None)
        if esc:
            out.append(ch)
            esc = False
            word = False
        elif in_s:
            # Third reading: a newline inside quotes may be a newline in a `bash -c` / `eval`
            # program, where it ends a comment. A U+0000 placeholder survives _normalize's
            # newline-to-`;` rewrite and is restored to a newline right after it.
            out.append(chr(0) if _lex_reading[0] and ch == chr(10) else ch)
            if ch == _SQ:
                in_s = False
            word = False
        elif in_d and _lex_reading[0] and ch == chr(92) and s[i + 1:i + 2] == "$":
            # bash drops this backslash inside double quotes and shlex keeps it, so a
            # program's `\$((1<<2))` read as `<<2`, a heredoc that swallowed the rest (#1085).
            # Not `` \` ``: dropping that made read-only `grep "…\`…"` patterns substitute.
            out.append("$")
            i += 2
            word = False
            continue
        elif in_d and _lex_reading[0] and s.startswith("$$", i):
            out.append("$$")              # the PID: its second `$` opens nothing (`"$${"`)
            i += 2
            word = False
            continue
        elif in_d and _lex_reading[0] and not dq_failed and (ch == chr(96) or ch == "$" and (
                _brace_after(s, i + 1) >= 0 or s.startswith("(", i + 1))):
            # `${`, `$(` and a backtick open FRESH quoting inside "…", so a `"` in them closes
            # nothing outside: `"${v:-" #"}"` and `"$(echo " #")"` hold no comment, and reading
            # their inner `"` as the close made the ` #` one and hid the write after it (#1101).
            # Copied whole and unread, as outside quotes; a `$( )` body is read at the next depth.
            j = _dq_nested_end(s, i)
            if j is not None:
                # Newlines as the `elif in_d` arm emits them: a placeholder, except one a
                # backslash escapes, which its `esc` arm keeps for _join_continuations.
                out.append(re.sub(r"\\(.)|\n", lambda m: m.group(0) if m.group(1) is not None else chr(0),
                                  s[i:j], flags=re.S))
                i = j
                word = False
                continue
            # No end found: the raw whole-command scan. Stated over-block (#1101): a line
            # continuation splitting a token the scan reads (`;\<nl>;`, a heredoc terminator,
            # `)\<nl>)`) lands here too, so a quoted `>` elsewhere then blocks a read-only command.
            _paren_hash_ambiguous[0] = True
            dq_failed = True                  # each failed scan runs to the end: once is enough
            out.append(ch)
            word = False
        elif in_d:
            out.append(chr(0) if _lex_reading[0] and ch == chr(10) else ch)
            if ch == chr(92):
                esc = True
            elif ch == _DQ:
                in_d = False
            word = False
        elif ch == chr(92):
            out.append(ch)
            esc = True
            word = False
        elif (_ansi_c_reading[0] and ch == "$" and s.startswith("$" + _SQ, i)
              and not _dollar_run_is_even(s, i + 1) and _ansi_c_span(s, i) is not None):
            # `$'it\'s'` is ONE quote: its `\'` is data. Read as a plain `'` it closed early
            # and opened a phantom quote, so a comment after it was never blanked (#1043).
            # The second reading only -- see _ansi_c_reading.
            j = _ansi_c_span(s, i)
            # Third reading: a literal newline inside `$'…'` gets the same U+0000 placeholder
            # as one inside `'…'`. Rewritten to ` ; ` by _normalize, it turned `\c<newline>` into
            # `\c `, which decodes to NUL and cut the program off before its verb (#1085).
            out.append(s[i:j].replace(chr(10), chr(0)) if _lex_reading[0] else s[i:j])
            i = j
            word = False
            continue
        elif ch == _SQ:
            out.append(ch)
            in_s = True
            word = False
        elif ch == _DQ:
            out.append(ch)
            in_d = True
            word = False
        elif _lex_reading[0] and (ch == "$" and _brace_after(s, i + 1) >= 0 or ch == chr(96)):
            # `${v%<<E #}` and `` `echo # ` `` hold no comment: copied whole, unread. A newline
            # inside gets the U+0000 placeholder: `"echo # x "${v:-'<nl>rm -rf src'}` hands a
            # newline to bash -c, and as ` ; ` it sat inside the program's comment (#1085).
            j = (shell_lex._param_span(s, _brace_after(s, i + 1) - 1) if ch == "$"
                 else shell_lex._backtick_span(s, i))
            if j is None:
                _paren_hash_ambiguous[0] = True   # no end found: the raw whole-command scan
                out.append(ch)
                word = False
            else:
                out.append(s[i:j].replace(chr(10), chr(0)))
                i = j
                word = False
                continue
        elif _lex_reading[0] and ch == chr(10) and pending:
            # The bodies of the heredocs opened on this line, copied whole, so an apostrophe
            # in a body does not flip the defuser's quote state (that is all the copy protects:
            # _normalize still hands the body to shlex). Third reading only. (A write after such
            # a body is classified by the heredoc-free pass and, for a redirect, the gate's
            # heredoc-free redirect check -- #1093.)
            out.append(ch)
            k = i + 1
            for d in pending:
                e = shell_lex._heredoc_body_end(s, k, [d])
                out.append(s[k:e])
                k = e
            i, pending, word = k, [], True
            continue
        elif _lex_reading[0] and ch == "<" and s.startswith("<", shell_lex._past_cont(s, i + 1)) \
                and s.startswith("<", shell_lex._past_cont(s, shell_lex._past_cont(s, i + 1) + 1)):
            # a herestring, not a heredoc: `<<<`, or `<\<nl><<` (as in shell_lex._subst_body_end)
            k = shell_lex._past_cont(s, shell_lex._past_cont(s, i + 1) + 1) + 1
            out.append(s[i:k])
            i = k
            word = True
            continue
        elif hd:   # `<<E`, or `<\<nl><E`: continuations joined, see shell_lex._past_cont
            pending.append(hd[0])
            out.append(s[i:hd[1]])
            i = hd[1]
            word = True
            continue
        elif _lex_reading[0] and s.startswith("$((", i) and shell_lex._arith_closes(s, i):
            e = shell_lex._paren_matches[1][i + 1] + 1   # `$((1<<2))` holds no heredoc
            out.append(s[i:e])
            i, word = e, False
            continue
        elif _lex_reading[0] and word and s.startswith("((", i) and _plain_arith_end(s, i):
            # An arithmetic COMMAND holds no heredoc either: `(( 1 << 2 ))` read `<< 2` as one,
            # and its pending body swallowed the rest of the program (#1101). It is a whole
            # command, so a `#` right after it opens a comment (`((1))# x`).
            e = _plain_arith_end(s, i)
            out.append(s[i:e])
            i, word = e, True
            continue
        elif ch == "#" and out and out[-1] == ")":
            # AMBIGUOUS, and deliberately not guessed at. Whether this `)` delimited a
            # command -- making the `#` a comment -- depends on what its `(` opened, and
            # bash has four answers: a SUBSHELL and a case PATTERN delimit, a SUBSTITUTION
            # and a FUNCTION HEADER do not. Three successive review rounds each closed one
            # spelling and opened another, which is the signature of a question that should
            # not be answered by refinement. So it is not answered: the text is left exactly
            # as it stands, and the command is flagged for the raw whole-command scan, which
            # is the fail-CLOSED reading. One command in a 34,758-command corpus contains
            # this shape at all, so the precision cost is nil.
            _paren_hash_ambiguous[0] = True
            out.append(ch)
            word = False
        elif ch == "#" and word:
            while i < n and s[i] != "\n":
                out.append(" " if s[i] in ";&|()" + _SQ + _DQ
                           + (chr(92) if _lex_reading[0] else "") else s[i])   # `#…\` joins nothing
                i += 1
            continue                      # the newline itself stays: it is the separator
        elif ch == "(":
            out.append(ch)
            # WHICH kind of paren, because their closers differ. A bare `(` in word position
            # opens a SUBSHELL, and its `)` ends a command -- so `(true)# x` really is a
            # comment. A `$(` (or one inside a word) opens a SUBSTITUTION, and its `)` sits
            # mid-word -- so `echo $(true)#x` is not. One bit per paren is enough, and both
            # spellings were fail-opens in successive rounds: first `)` always delimited,
            # then `)` never did.
            group.append(word and not (len(out) > 1 and out[-2] == "$"))
            word = True
        elif ch == ")":
            out.append(ch)
            word = group.pop() if group else False
        else:
            out.append(ch)
            word = ch in " \t\n;&|"
        i += 1
    return "".join(out)


# The #1043 reading of `$'...'`, for a SECOND pass of is_file_mod only. The first reading
# stays as it was because it is what reads a heredoc body as shell, and a heredoc body is
# data to bash, so no quote model of it is right: the corrected one ran a body's `$'it\'s`
# on into the commands after the body. Either reading finding a write is a write, so the
# second can only ADD. A quoted heredoc that only prints `$'it\'s' && rm -rf src # it's`
# now reads as a write, as the same body without the `$'…'` always has -- the heredoc
# over-read, which the misreading had exempted. KEEP IN STEP WITH marker_check._ansi_c_reading.
_ansi_c_reading = [False]
# The bash-faithful THIRD reading (#1085), for is_file_mod only, OR-ed like the second and
# set together with _ansi_c_reading. It runs the comment defuser on UNJOINED text, keeps
# newlines inside quotes, copies `${…}`, backticks, `$((…))` and heredoc bodies whole, drops
# the backslash bash drops from `\$` inside double quotes, decodes `$'…'` with bash's full
# escape set, and drops fewer function headers. See is_file_mod for when it runs.
_lex_reading = [False]
# Longest command the third reading runs on (#1085, Deviation 9). Longer ones that hold a `#`
# or `$` block instead: see is_file_mod. A 38,492-command local corpus peaked at 18,755.
# KEEP IN STEP WITH marker_check._HELPER_SCAN_MAX (#1109).
_LEX_READING_MAX = 32768


def _dq_nested_end(s, i):
    """Index past the `${…}`, `$(…)`, `$((…))` or backtick at s[i] inside double quotes, or
    None when its end is not found. KEEP IN STEP WITH shell_lex._subst_body_end's in_d arm."""
    if s[i] == chr(96):
        return shell_lex._backtick_span(s, i)
    if s.startswith("$((", i) and _plain_arith_end(s, i + 1):
        return _plain_arith_end(s, i + 1)
    if s.startswith("$(", i):
        e = shell_lex._subst_body_end(s, i + 1, continued_words=True)
        return None if e < 0 else e + 1
    return shell_lex._param_span(s, _brace_after(s, i + 1) - 1, True, continued_words=True)


def _plain_arith_end(s, i):
    """Index past the `((…))` at s[i], or None when it is not arithmetic or shell_lex._arith_reliable
    finds a construct its quote-blind match does not model inside: such a span is read as
    before (#1101 reads only what it is sure of), and a `$((` in "…" is left to the quote-aware
    substitution reading."""
    return shell_lex._arith_end(s, i) if shell_lex._arith_reliable(s, i) else None


def _brace_after(s, k):
    """Index of the `{` at s[k] past any line continuations, or -1."""
    while s.startswith(chr(92) + chr(10), k):
        k += 2
    return k if s.startswith("{", k) else -1


def _ansi_c_span(s, i):
    """Index past the `$'...'` at `s[i]`, or None. A backslash escapes the NEXT character
    inside one, so the `'` in `$'a\\'b'` is data. KEEP IN STEP WITH shell_lex."""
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


def _opens_ansi_c(s, i, q):
    """True where bash opens a `$'...'` quote at unquoted `s[i]`. KEEP IN STEP WITH marker_check."""
    if q or not s.startswith("$" + _SQ, i):
        return False
    return not _dollar_run_is_even(s, i + 1) and _ansi_c_span(s, i) is not None


def _is_unquoted_paren(ch, q):
    """True for a `(` or `)` outside quotes. KEEP IN STEP WITH marker_check."""
    return not q and ch in "()"


def _drops_dollar(s, i, q, bq):
    """True for a `$` before a quote that bash and the flat walk do not both read inside the
    same quote, so the second reading drops or respells it. KEEP IN STEP WITH marker_check."""
    if s[i] != "$" or s[i + 1:i + 2] not in (_SQ, _DQ):
        return False
    return not (q and bq[i] == q)


def _respells_escaped_dollar(s, i, q, bq):
    """True for a `\\$` before a quote inside `"..."` that bash also reads double-quoted.
    KEEP IN STEP WITH marker_check."""
    if q != _DQ or s[i + 1:i + 2] != "$":
        return False
    return s[i + 2:i + 3] in (_SQ, _DQ) and bq[i] == _DQ


def _bash_quoted(s):
    """Per index of `s`: the quote BASH reads that character inside -- `'`, `"`, or "".

    Unlike the flat walk shlex does, a `$( … )` body opens its own quoting, so in
    `"$(echo $'x')"` the `$'x'` is an ANSI-C quote, not quoted text, and a backtick body is
    unquoted throughout. A `)` this cannot pair (a `case` arm) closes its body early. KEEP IN STEP WITH marker_check._bash_quoted.
    """
    res, q, subst, i, n = [""] * len(s), "", [], 0, len(s)
    while i < n:
        ch = s[i]
        res[i] = q
        if q == _SQ:
            q = "" if ch == _SQ else q
        elif ch == chr(92):
            if i + 1 < n:
                res[i + 1] = q
            i += 1
        elif _opens_ansi_c(s, i, q):
            # `$'it\'s'` is ONE quote: its `\'` is data (#1043). Read as a plain `'` it
            # closed early and inverted every quote after it (#1051 litmus).
            j = _ansi_c_span(s, i)
            res[i + 1:j] = ["$"] * (j - i - 1)  # ANSI-C: matches neither flat-walk quote
            i = j
            continue
        elif ch == chr(96):
            # A backtick body loses a layer of backslashes before bash parses it, so its raw
            # quotes are not bash's: `"`echo \\'`"` opened a phantom `'` that swallowed the
            # closer. The whole body reads as unquoted, where the `$` drops as on main, and the
            # enclosing state resumes past its closer; unterminated, so does the rest (review).
            j = i + 1
            while j < n and s[j] != chr(96):
                j += 2 if s[j] == chr(92) else 1
            if j >= n:
                break
            i = j
        elif s.startswith("$(", i):
            subst.append([q, 0])
            q = ""
            i += 1
            res[i] = ""
        elif subst and _is_unquoted_paren(ch, q):
            if ch == "(":
                subst[-1][1] += 1
            elif subst[-1][1]:
                subst[-1][1] -= 1
            else:
                q = subst.pop()[0]
        elif q == _DQ:
            q = "" if ch == _DQ else q
        elif ch in (_SQ, _DQ):
            q = ch
        i += 1
    # Text left open at the end is NOT handed back to main's reading: bash runs the complete
    # lines before a syntax error, so that would let a trailing unparseable line switch the
    # fix off for a payload above it. Such text may be refused instead (review fuzz).
    return res


# Lives in shell_lex since Task 1, which decodes heredoc delimiters with it: one copy.
_bash_ansi_c = shell_lex._bash_ansi_c


def _requote_ansi_c(s):
    """`$'...'` respelled as the plain single quote shlex reads, and `$"` as `"`.

    Dropping the `$` alone left the `\\'` inside `$'it\\'s'` reading as its closer, so the
    next stray apostrophe ANYWHERE later -- `echo \\'`, a `# it's` -- closed a phantom quote
    around everything between them, a write included (#1043). The escaped quote becomes
    `'\\''`; other escapes stay undecoded. Where BOTH bash and the flat
    walk shlex read the SAME kind of quote, the `$` is copied through, as bash keeps it there: the
    text may be a `bash -c` program, and dropping its `$` turned `"\\$"` into `"\\"` and
    stripped the opener off `$'it\\'s'`, so the program hid its write (#1051). Where either
    reads it unquoted -- outside quotes, or in a `"$( … )"` body, which bash reads unquoted
    and shlex reads quoted -- or after `$$` or unterminated, the `$` is dropped exactly as
    the blind strip did. Keeping it where bash consumes it misread prints (litmus).
    KEEP IN STEP WITH marker_check.
    """
    out, i, n, q = [], 0, len(s), ""
    bq = _bash_quoted(s) if "$" in s else ()
    while i < n:
        ch = s[i]
        if _drops_dollar(s, i, q, bq):
            j = (_ansi_c_span(s, i) if not q and s[i + 1] == _SQ
                 and not _dollar_run_is_even(s, i + 1) else None)
            if j is None:
                i += 1
                continue
            # Every `'` inside the span follows an odd backslash run, so the backslash
            # right before it is always the one escaping it.
            if _lex_reading[0]:
                # Third reading: decoded in full (#1085), every `'` then respelled `'\''`.
                out.append(_SQ + _bash_ansi_c(s[i + 2:j - 1]).replace(
                    _SQ, _SQ + chr(92) + _SQ + _SQ) + _SQ)
            else:
                out.append(_SQ + s[i + 2:j - 1].replace(chr(92) + _SQ, _SQ + chr(92) + _SQ + _SQ)
                           + _SQ)
            i = j
            continue
        if q == _SQ:
            q = "" if ch == _SQ else q
        elif ch == chr(92):
            if _respells_escaped_dollar(s, i, q, bq):
                # Inside `"…"` bash drops the backslash of `\$` and shlex keeps it, so a
                # double-quoted program's `\$'it\'s'` reached its own scan as an escaped
                # `$` and lost its ANSI-C quote (review). Respelled as the `$` bash passes.
                out.append("$")
                i += 2
                continue
            out.append(s[i:i + 2])
            i += 2
            continue
        elif q == _DQ:
            q = "" if ch == _DQ else q
        elif ch in (_SQ, _DQ):
            q = ch
        out.append(ch)
        i += 1
    return "".join(out)


def _normalize(cmd, strip_headers=True):
    """Apply the same pre-tokenization normalization the anti-forge detector uses, so
    the two agree on what a 'token' is: line continuations rejoined, separators inside
    COMMENTS blanked while the newlines ending them still exist, newlines treated as
    command separators,
    ANSI-C/locale quote prefixes dropped so shlex sees the quote, and ${IFS}
    field-splitting obfuscation restored to real whitespace."""
    # In the third reading CR stays a word character, as in bash: as a newline it made the
    # `#` of `echo <CR>#; rm -rf src` a comment and hid the rm (#1085).
    norm = cmd if _lex_reading[0] else cmd.replace("\r\n", "\n").replace("\r", "\n")
    if _lex_reading[0]:
        # Third reading (#1085): defuse BEFORE joining, because bash ends a comment at the
        # newline even after `#…\`; then the heredoc-aware join. A `$` followed by a
        # continuation defeats _param_span (it sees a nested `${` only when `{` follows `$`
        # directly), so such a command takes the raw whole-command scan instead.
        if "$" + chr(92) + chr(10) in norm:
            _paren_hash_ambiguous[0] = True
        norm = shell_lex._join_continuations(_defuse_comments(norm))
    else:
        norm = norm.replace(chr(92) + chr(10), "")
        norm = _defuse_comments(norm)  # BEFORE newlines become separators -- see the docstring
    norm = norm.replace("\n", " ; ")
    if _lex_reading[0]:
        # chr(0) is the third reading's in-quote newline, restored BEFORE _requote_ansi_c
        # decodes `$'…'`, so a NUL there can only come from an escape. A raw NUL in a command
        # reads as a newline too, in this reading only; bash would end the command there, so
        # this can only reveal text. The first and second readings are untouched.
        norm = norm.replace(chr(0), chr(10))
    norm = (_requote_ansi_c(norm) if _ansi_c_reading[0]
            else norm.replace("$" + _SQ, _SQ).replace("$" + _DQ, _DQ))
    norm = re.sub(r"\$\{IFS\}|\$IFS(?![A-Za-z0-9_])", " ", norm)
    # Drop shell FUNCTION-DEFINITION headers (`mv() {`, `rm ( ) {`). _split_simple_commands
    # splits on parens, so `mv() { echo harmless; }` leaves a bare `mv` segment that reads
    # as an invocation — the third #519 false positive (a probe defining functions named
    # `mv` and `[`), which this module claimed to fix but did not.
    #
    # Not a fail-open: a definition does not RUN the body, and removing only the
    # `name()` header leaves that body in place to be classified anyway. What is dropped
    # is a NAME, never a verb in command position — `rm x` is an invocation and has no
    # parens, so it cannot be laundered into this shape.
    #
    # _has_indirection reads the copy WITH its headers (#1073): normalization is what reveals
    # a header spelled `f${IFS}()`, which zsh defines and runs, so stripping it there hid it.
    if not strip_headers:
        return norm
    _fdr = _FUNC_DEF_LEX_RE if _lex_reading[0] else _FUNC_DEF_RE
    norm = _fdr.sub(r"\1", norm)
    if chr(96) not in norm:
        return norm
    # A header behind a keyword-led backtick (`` x=`if rm(){ `` -- #825): find it in the
    # `;` copy _has_indirection reads, and cut the same span here. The copy swaps one char
    # for one, so offsets agree, and the backtick itself is kept.
    keep, at = [], 0
    for m in _fdr.finditer(_BACKTICK_KW_RE.sub(";", norm)):
        keep.append(norm[at:m.end(1)])
        at = m.end()
    return "".join(keep) + norm[at:]


def _basename(tok):
    # Folded as APFS looks the program up (`RM` runs rm), by the rule the forge guard uses
    # (#1247). An option is not a program name and is matched as written: find's
    # `-DELETE` is no `-delete`, nor is a pattern ending in one (`*/-DELETE`).
    b = tok.rsplit("/", 1)[-1]
    return b if b.startswith("-") else shell_lex._bn(tok)


def _subst_end(s, start):
    """Index of the `)` closing the `$(` whose `(` is at s[start], or -1 if unterminated.

    Parenthesis counting MUST be quote-aware. A naive depth counter is fooled by a paren
    inside a quoted string — `echo "$(printf '('; rm x)"` leaves depth stuck above zero,
    the body is never extracted, and the `rm x` inside it is never classified. A quoted
    `)` ends extraction early with the same effect. Both are fail-opens.
    """
    i, n, depth = start, len(s), 0
    in_s = in_d = False
    while i < n:
        ch = s[i]
        if in_s:
            if ch == _SQ:
                in_s = False
        elif in_d:
            if ch == "\\":
                i += 1
            elif ch == _DQ:
                in_d = False
        elif ch == "\\":
            i += 1
        elif ch == _SQ:
            in_s = True
        elif ch == _DQ:
            in_d = True
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


# `case` as a word, wherever it sits: the trigger for the over-read in _command_substitutions.
# Loose on purpose -- reading too often costs an extra body, missing one hides a write.
_CASE_WORD_RE = re.compile(r"(?<![A-Za-z0-9_-])case(?![A-Za-z0-9_-])")
# Characters the extra `case` bodies in _command_substitutions may hold, per top-level
# command. Each is re-classified and holds every later opener, so `$(case` repeated grew
# without bound; spent, the command BLOCKS, as _MAX_SCAN_TOKENS does and for its reason --
# the padding is attacker-chosen. Reset with the other budgets at depth 0. Worst measured
# cost with it nearly spent is ~0.3s: the re-classified bodies still share _scan_budget.
_case_budget = [0]


def _case_bodies(s, i, j, out):
    """Append to out every longer body of the `$(` at i ending at a `)` after j, when the
    body ending at j holds a `case` (see _command_substitutions). False once _case_budget
    is spent."""
    if not _CASE_WORD_RE.search(s[i + 2:j].replace(chr(92) + chr(10), "")):
        return True
    k = s.find(")", j + 1)
    while k >= 0:
        _case_budget[0] -= k - i
        if _case_budget[0] < 0:
            return False
        out.append(s[i + 2:k])
        k = s.find(")", k + 1)
    return True


def _command_substitutions(s):
    """(bodies, ok) for `$(...)` and backtick substitutions, which execute wherever they
    appear — including inside double quotes, so `echo "$(rm -rf src)"` is a real write.

    Single-quoted regions are skipped: no substitution happens there, and treating them
    as code would re-break `grep -nE 'rm |mv '`. `ok` is False on an unterminated
    substitution so the caller can fall back to the wider regexes instead of guessing.
    """
    out, i, n = [], 0, len(s)
    in_d = False
    while i < n:
        ch = s[i]
        if ch == "\\":
            i += 2
            continue
        # A single quote is LITERAL inside double quotes — it opens no inert region
        # there. Treating it as one made `echo "'$(rm x)'"` skip past a substitution
        # that really executes, so the rm was never classified: a fail-open.
        if ch == _SQ and not in_d:          # inert region — skip to its close
            j = s.find(_SQ, i + 1)
            if j < 0:
                return out, False           # unterminated → let the caller fall back
            i = j + 1
            continue
        if ch == _DQ:
            in_d = not in_d
            i += 1
            continue
        if ch == "$" and i + 1 < n and s[i + 1] == "(":
            j = _subst_end(s, i + 1)
            if j < 0:
                return out, False
            out.append(s[i + 2:j])
            # ...and, when the body holds a `case`, every longer body ending at a later `)`
            # (#1063): an arm's `)` ends this count early, so `"$(case x in x) bash -c '…';;
            # esac)"` left its bash in no body. Finding the real closer means parsing shell --
            # comments, heredocs, continuations, function bodies -- and each partial parser
            # tried here hid a write in one of them, so this reads every candidate instead and
            # the real body is one of them, whole. Reading only the longest was not enough: it
            # carries the closing quote and whatever follows, so it rarely parses, and the
            # verb-only fallback it then gets cannot see a redirect. Extra bodies only; the
            # scan still resumes where it did.
            if not _case_bodies(s, i, j, out):
                return out, None            # spent: the caller BLOCKS
            i = j + 1
            continue
        if ch == "`":
            j = s.find("`", i + 1)
            if j < 0:
                return out, False
            out.append(s[i + 1:j])
            # ...and the body bash parses: it drops the backslash before `$`, `` ` `` and
            # `\`, and inside double quotes before `"`, so a program whose backslashes were
            # doubled for the transport read raw hid its write (#1063).
            bare = re.sub(r"\\([$`\\" + (_DQ if in_d else "") + "])", r"\1", out[-1])
            if bare != out[-1]:
                out.append(bare)
            i = j + 1
            continue
        i += 1
    return out, True


def _process_substitutions(s):
    """(in_bodies, out_bodies, ok) for the `<(...)` and `>(...)` process substitutions in s.

    Split by DIRECTION, because the two run the transport opposite ways and the producer
    scan needs to know which end is which:

      `<(BODY)`  BODY's stdout becomes a file the OUTER command reads -- so BODY is the
                 producer and the outer command may be the receiver.
      `>(BODY)`  the OUTER command writes into BODY's stdin -- so the outer command is the
                 producer and BODY may be the receiver.

    Both were verified executing (#563): `bash < <(printf 'rm -rf src')` and
    `printf 'rm -rf src' > >(bash)` each performed the removal while `is_file_mod`
    answered False, because `_piped_shell_producers` recognises only `|` and `|&` as
    feeding a stage. `bash <(printf ...)` -- the substitution as a script OPERAND rather
    than through a redirect -- runs it too, so this does not ask for a redirect character.

    QUOTING IS NOT MODELLED, and that is deliberate. A process substitution does not happen
    inside quotes, so an earlier cut skipped quoted regions -- and one global double-quote
    state cannot do that, because quoting RESTARTS inside a `$(...)` body: two valid quoted
    substitutions on either side made the scanner skip the real substitution between them
    and still report success, a fail-OPEN verified executing. Tracking it properly needs a
    stack of quoting contexts, which is the parser this module twice refuses to build. So
    the detector OVER-detects: an inert `<(rm -rf q)` inside a string is reported too. That
    costs a whole-command raw scan on a command that ALSO names a shell somewhere, which is
    narrow, rare, and the direction this module chooses everywhere else.

    `ok` is always True. An unterminated `<(` used to return False and hand the caller the
    whole-command scan, and an unterminated one inside an inert quoted operand is ordinary
    text -- `grep -n 'rm -rf src <(' notes.txt` blocked on it. It is recorded as a BODILESS
    entry instead, and the walk STOPS there: that is enough to say a substitution is present,
    so the receiver tests still run, while re-scanning the suffix for every later opener was
    quadratic (12,000 of them measured 5.76s against a 5s hook timeout).
    """
    ins, outs, i, n = [], [], 0, len(s)
    while i < n:
        ch = s[i]
        if ch == chr(92):                 # a backslash escapes the next character
            i += 2
            continue
        # EVERY adjacent `<(`/`>(` counts -- no quote state, and no word-boundary test in
        # front of it. Both guards were written, both for precision, and both opened holes:
        # the word-boundary one skipped `> "">(bash)` and `> $E>(bash)`, which bash feeds by
        # concatenating an empty expansion; the quote one is described in the docstring.
        if ch in "<>" and i + 1 < n and s[i + 1] == "(":
            j = _subst_end(s, i + 1)       # quote-aware paren match, shared with `$(`
            if j < 0:
                # NO BODY, but still a substitution as far as this detector is concerned.
                # Returning `ok = False` here handed the caller the whole-command scan, and
                # an unmatched `<(` inside an inert quoted operand is ordinary text:
                # `grep -n 'rm -rf src <(' notes.txt` went from allow to block. Recording it
                # bodiless keeps the RECEIVER tests running -- so a real substitution whose
                # end this cannot find still blocks when a receiver is named -- while a grep
                # pattern that merely contains the characters does not.
                # ...and STOP. Continuing re-ran `_subst_end` over the remaining suffix for
                # every later opener, which is quadratic: 12,000 `<(` sequences inside one
                # quoted operand measured 5.76s against the hook's 5s timeout, and a
                # timed-out hook writes no decision the harness reads as ALLOW. Nothing is
                # lost by stopping -- the bodies only feed the candidate stage list, which
                # already carries the whole command and its own segments, and one bodiless
                # entry is enough to say a substitution is present.
                (ins if ch == "<" else outs).append("")
                break
            (ins if ch == "<" else outs).append(s[i + 2:j])
            i = j + 1
            continue
        i += 1
    return ins, outs, True


# A SECOND allowance of the same size, NOT a share of `_scan_budget`. The candidate walk
# below covers the whole command, and `is_file_mod`'s own per-segment walk then covers it
# again, so charging both against one counter silently HALVED the documented 4,000-token
# limit for any command holding a `<(`: a benign 2,004-token
# `grep -f <(echo pat) file0.txt ... file1999.txt` flipped from allow to BLOCK, with the
# charge buying nothing (the walk emitted no producer) and the later walk failing closed on
# a budget it had not spent. Two bounded walks are still bounded, and the branch runs only
# when a process substitution is present: a 65KB substitution-heavy command measures 0.33s
# against the hook's 5s timeout.
_psub_budget = [_MAX_SCAN_TOKENS]

# Every `_STDIN_SHELLS` name, for the quote-blind candidate test in `_procsub_producers`.
#
# The boundary is NOT `\b`, which treats a filename suffix as a word: `\bsh\b` matches
# `notes.sh` and `\bbash\b` matches `bash.log`, and this repo is full of `.sh` operands --
# `grep -n 'rm -rf src' notes.sh <(echo pat)` went from allow to block on that alone, which
# is precisely the quoted-operand false positive #519 exists to have removed. A `.` and a
# `-` therefore JOIN the word characters here, while `/` does not, so `/bin/bash` still
# matches and `notes.sh` does not.
#
# Quote-blind on purpose: resolving quoting is what the lexed path already does, and what
# adversarial quoting defeats.
_STDIN_SHELL_RE = re.compile(r"(?<![A-Za-z0-9_.:@=+#-])(?:"
                             + "|".join(sorted(map(re.escape, _STDIN_SHELLS)))
                             + r")(?![A-Za-z0-9_.\-/:@=+#])")

# The VERSION-QUALIFIED interpreter family, for the same scan. `_ATTACHED_INTERP_RE` is
# END-ANCHORED because it is asked of one WORD, so searching it across a whole command
# matched nothing and `/usr/bin/perl5.34` -- a real packaged executable that runs a program
# read from stdin -- walked through. DERIVED from that pattern rather than restated, so the
# two cannot drift: the trailing `$` is dropped and the same boundary the set above uses is
# put around it.
assert _ATTACHED_INTERP_RE.pattern.endswith("$")
_VERSIONED_INTERP_SCAN_RE = re.compile(r"(?<![A-Za-z0-9_.:@=+#-])"
                                       + _ATTACHED_INTERP_RE.pattern[:-1]
                                       + r"(?![A-Za-z0-9_.\-/:@=+#])")


# COMMAND POSITION, spelled STRUCTURALLY rather than by lexing. The word that follows a
# pipeline or grouping operator is the next command word, and that is true of the raw text
# whatever the quoting does to a lexer -- which is the whole point, because adversarial
# quoting is exactly the thing that takes the lexed answer away.
#
# This is what makes the command-position-only receiver classes askable quote-blind. Asked
# as ANY word they are the test this ADR measured at 100 over-blocks for `.` alone and
# rejected; asked HERE they keep the anchor that made them safe: `grep -n 'rm -rf src'
# <(printf source)` puts `printf` in command position, not `source`, and stays allowed.
# `(`, `)`, `{` and `}` are separators here, so a command WORD built by an expansion is torn
# in half -- `ba{s..s}h` into `ba` and `s..s`, `{s..s}ource` into `s..s` and `ource`. That is
# deliberate and answered INSIDE the walk, not here: only the walk knows whether the torn
# word was in command position. See the cut check and the run-tail check below.
_CMDPOS_RUN_RE = re.compile(r"(?:^|[;&|(){}\n])([^;&|(){}\n]*)")
# `>&`, `<&`, `>|` and `&>` -- the spellings whose `&`/`|` belongs to the redirect rather
# than to the pipeline. Folded to a bare operator before the run walk; see the note there.
# ESCAPED redirect characters are NOT folded: a `\>` is a literal argument, so the `|`
# after it is a REAL pipeline operator and folding it away destroyed the boundary --
# `printf <payload> \> | source /dev/stdin` then hid its receiver. Same lesson the
# splitter learned for `printf <payload> \<|bash`.
_REDIR_FOLD_RE = re.compile(r"(?<!\\)([<>])[&|]|(?<!\\)&(?=>)")


def _redir_fold(m):
    return m.group(1) or ""


# A BRACE EXPANSION opening a command word. `ba{s..s}h` is caught by the cut check -- the
# run ends with `ba` glued to the brace -- but a command word that BEGINS with one leaves
# nothing attached for that check to see, and the run regex hands the walk `s..s` and
# `ource` as two ordinary runs holding no receiver name. `{b..b}ash` survives only because
# `bash` is in the quote-blind name scan; `source` is command-position-only and deliberately
# outside it, so behind the quote pads `| {s..s}ource /dev/stdin` was a verified fail-OPEN.
#
# Spelled narrowly on purpose, because `{` also opens a GROUP COMMAND: an expansion has no
# whitespace and carries a `,` or a `..`, so `; { cat file; }` does not match and a
# read-only group is not refused.
# A BRACE EXPANSION is FOLDED OUT of the text before the run walk, exactly as a redirect
# operator is. A command word that BEGINS with one -- `{s..s}ource`, which bash expands to
# `source` -- leaves nothing attached in front of the brace for the cut check to see, and
# the run regex hands the walk `s..s` and `ource`, neither of them a name. `{b..b}ash` hid
# that for a while, because `bash` is in the quote-blind name scan and blocks wherever it
# sits; `source` is command-position-only by design, so behind the quote pads nothing else
# could answer and it was a verified fail-OPEN.
#
# Folding rather than a second command-position test, and that IS the lesson of the round:
# asking "is this empty run a command position?" needed a guard for a closer, then a guard
# for the group-command `{`, then a guard for a closer that ends an expansion inside a
# PREFIX -- four rounds, each fixing the previous one's opposite defect, which is this
# document's own signal to stop refining. An expansion is not a boundary at all; it is part
# of the word around it. Replaced by `*` -- already in `_UNRESOLVED_CW_CHARS` -- the word
# stays ONE word and the ordinary walk decides it: unresolvable in command position, an
# operand anywhere else. `X=$(true) {source,/dev/stdin}` blocks, `grep -n 'rm -rf src'
# {a,b}file <(echo pat)` does not, and neither needed a rule of its own.
# What ENDS a candidate span, unescaped: WHITESPACE, because an expansion is part of one
# word and a word ends there (`| X={a,b source /dev/stdin }` is an assignment prefix and
# then a receiver, and swallowing the spaces ate it); and a RUN SEPARATOR, because folding
# one away deletes a real pipeline boundary -- `printf <payload>{a,|bash>x}` is a pipe into
# a shell, and the redirect makes `bash` a genuine command name rather than `bash}`.
#
# Aborting a span does NOT take back the `*` already written for its opener, and that is
# what lets both halves hold at once. A QUOTED separator (`{s,";"x}ource`) is a stop here --
# telling it from a real one is the lexed question this walk exists because it cannot ask --
# but the word keeps its `*`, stays unresolvable, and blocks in command position anyway.
_BRACE_FOLD_STOP = frozenset(" \t\n\r;&|()")
# The characters that DELIMIT the `{` reserved word, i.e. that make it a GROUP command
# rather than the first character of a word.
_BRACE_FOLD_DELIM = frozenset(" \t\n\r<>;&|()")


def _fold_brace_expansions(text):
    """Replace each brace EXPANSION with `*`, leaving group commands and operators alone.

    ONE left-to-right pass, deliberately: the regex spelling of this -- an opening brace, two
    lazy non-space runs and a closing brace --
    carries two overlapping lazy scans and was measured at 6.29s on a 4.5KB command of
    stacked `({` and `a,` -- past the hook's 5s timeout, which writes no decision and reads
    as ALLOW, so it was a bypass rather than a slowdown. Bounding the scans would have made
    a long expansion the bypass instead.

    A GROUP command is excluded by the same fact bash uses to tell them apart: `{` must be
    delimited to be the reserved word, so whitespace and the operators that delimit it end
    a candidate span. `;`, `&`, `|` and the parens are on that list for a second reason too
    -- they are run separators, and folding across one would erase a pipeline boundary, the
    mistake the redirect fold already learned from an escaped redirect character.

    The OUTERMOST opener pairs with the FIRST close, which is what makes one pass enough for
    a nested word: `{X=,{b..b}ash}` folds to `*ash}`, still one unresolvable word.
    """
    if "{" not in text:
        return text
    out = []
    open_i = open_out = -1                 # source index of the opener, and its slot in `out`
    esc = False
    for i, ch in enumerate(text):
        if esc:
            # A BACKSLASH-ESCAPED character is data, never an operator -- the same fact the
            # redirect fold learned from `\>`. So an escaped space or `;` stays INSIDE the
            # span, and an escaped `}` does not close it.
            esc = False
            out.append(ch)
            continue
        if ch == chr(92):
            esc = True
        elif ch in _BRACE_FOLD_STOP:
            open_i = -1
        elif ch == "{":
            # ...and a GROUP command is left alone. Bash's own rule: `{` is the reserved
            # word only when what follows DELIMITS it, so `{ cat file; }` and `{>&1 x; }`
            # are groups -- real separators the walk must keep seeing as such -- while
            # `{a,b}` is the first character of a WORD.
            #
            # A word-opening `{` is replaced even when no close is ever found. It is not a
            # boundary either way, and the run regex splits on it: `| X={a,b source
            # /dev/stdin }` handed the walk a run STARTING at `a,b`, which it read as the
            # command and stopped there, never reaching the receiver behind it.
            # EVERY word-opening `{` is replaced, not only the one that opens the span.
            # A nested one emitted verbatim survives an ABORTED span as a run separator,
            # and `| X={a{b source /dev/stdin }` -- one brace deeper than the shape above,
            # and live under real bash -- split into `X=*a` and `b source ...`, so the walk
            # read `b` as the command. Inside a span that does fold, the extra `*` is
            # discarded with the rest of it. Do not make this conditional again: it is what
            # keeps an aborted span's word whole, which is the only thing standing behind
            # the quoting shapes this walk cannot lex.
            nxt = text[i + 1:i + 2]
            if nxt and nxt not in _BRACE_FOLD_DELIM:
                if open_i < 0:
                    open_i, open_out = i, len(out)
                out.append("*")
                continue
        elif ch == "}" and open_i >= 0:
            body = text[open_i + 1:i]
            if "," in body or ".." in body:
                del out[open_out:]         # the span was emitted verbatim; take it back
                out.append("*")
                open_i = -1
                continue
            open_i = -1
        out.append(ch)
    return "".join(out)
_CMDPOS_RECEIVERS = frozenset(("source", ".")) | _LAUNCHER_SHELLS

# RESIDUAL over-block, stated: the separator class is quote-blind, so punctuation inside a
# quoted OPERAND reads as a boundary and the word behind it as a command --
# `grep -n "rm -rf src; $file" <(echo pat)` and `grep -n "rm -rf src | source" <(echo pat)`
# both block. Telling a quoted `;` from a real one is the lexed question, and being defeated
# at it is the entire reason this walk exists; a second quote parser here would be defeated
# the same way. The shape needs a write verb inside a quoted pattern, punctuation inside that
# same pattern, AND a process substitution in the command, so it is narrow -- and it is the
# direction this module chooses. Pinned in the grid.


def _cmdpos_receiver_in_raw(text):
    """Does a command-POSITION word in this raw text name a receiver, or resolve at run time?

    Quote-blind and lexer-free, for the shapes where the lexer has been defeated. Three
    questions, all of them ones the lexed path already asks of a stage's first word: is it a
    command-position-only receiver name (`source`, `.`, a launcher), is it a dash-versioned
    interpreter, or is it UNRESOLVABLE -- built by an expansion or a glob, like
    `b$(printf as)h`, `$SHELL` or `/bin/ba[s]h`, where no spelling of the command contains a
    name at all.

    The expansion test is why this is anchored rather than asked of the whole command: a `$`
    ANYWHERE selected the whole-command scan and blocked
    `grep -n "rm -rf src" "$file" "<(x)"`, where the variable is an operand. In command
    position it is the program.

    Command position is a RUN, not the token after the operator -- bash allows assignments,
    redirections, prefix words, wrappers and reserved words in front of the real command --
    so the run is walked and the first word that is none of those is the answer.
    """
    # EXTGLOB first, because the run regex cannot see it: `(` is a separator here, so
    # `/bin/ba+(s)h` -- which bash expands to a real shell before a command word exists --
    # is split before `_UNRESOLVED_CW_CHARS` can be asked of it. The opener is a finite
    # two-character shape, and an ordinary operand carrying one is rare enough that refusing
    # the whole text costs a raw scan on a command that also holds a substitution.
    # A `&` or `|` that BELONGS TO A REDIRECTION is not a command separator. The run regex
    # splits on both characters unconditionally, so `| 2>&1 source /dev/stdin` broke into a
    # run ending `2>` and a run starting `1 source`: the pending target was lost, the walk
    # took `1` for the command word and never reached `source`. `>|` split the same way.
    # Behind the quote pads -- where the lexed candidate path is already defeated and the
    # command-position names are deliberately outside the quote-blind name scan -- that is a
    # fail-OPEN, verified.
    #
    # Normalised rather than parsed: the descriptor-duplication and clobber forms are folded
    # to a bare redirect (`2>&1` -> `2>1`, `>|` -> `>`, `&>` -> `>`), which is all this walk
    # needs -- it only has to recognise the word as a REDIRECTION so the prefix run
    # continues past it. `>>` carries no `&`/`|` and is untouched.
    text = _REDIR_FOLD_RE.sub(_redir_fold, text)
    # ...and a BRACE EXPANSION is not a boundary either -- it is part of the word around it.
    # Folded to `*` so `{s..s}ource` stays ONE unresolvable word; see `_fold_brace_expansions`.
    text = _fold_brace_expansions(text)
    for _m in _CMDPOS_RUN_RE.finditer(text):
        # Does this run end because an EXPANSION character was glued to its last word?
        # `(` and `{` are separators to the run regex, so `ba{s..s}h` and `/bin/ba+(s)h` --
        # which bash expands to a real program before a command word exists -- are cut in
        # half and `_UNRESOLVED_CW_CHARS` never sees them. Asked HERE rather than over the
        # text, because only the walk knows whether the truncated word was in COMMAND
        # POSITION: an anchored regex over the whole command made `grep -n 'rm -rf src'
        # file{1,2} <(echo pat)` a receiver, and an unanchored one made every operand one.
        # TUPLE membership, not `in "({"`: an empty slice is a substring of every string, so
        # a run ending at end-of-text read as `cut` and its last word as a truncated command.
        _cut = (text[_m.end():_m.end() + 1] in ("(", "{")
                and _m.group(1) and not _m.group(1)[-1].isspace())
        _skip_target = _seen_prefix = False
        _words = _m.group(1).split()
        # BY INDEX, not by identity. `w is _last_word` looked right and was not: CPython
        # interns short strings, so a leading `!` and a trailing `!` are the SAME object and
        # the cut check fired on the wrong word -- `! grep -n 'rm -rf src' !{a,b} <(echo pat)`
        # matched on the leading `!` prefix and blocked a read-only grep.
        _last_i = len(_words) - 1
        for _i, w in enumerate(_words):
            # A BACKSLASH counts with the quotes: bash joins `X=foo\ bar` into ONE
            # assignment word, and whitespace-splitting cuts it in two exactly as a quoted
            # value is cut. Same exit, same reason -- knowing where the word really ends is
            # the lexed question this walk exists because it cannot ask.
            _quoted = _DQ in w or _SQ in w or chr(92) in w
            if _skip_target:
                # the operand of a BARE redirection operator, which is a filename and never
                # the command: `| > /dev/null source /dev/stdin` put `/dev/null` where the
                # walk was looking and it stopped there.
                # ...and the target may itself END in another redirect operator, in which
                # case the word after IT is the next target: bash reads
                # `command> /dev/null> /tmp/x source /dev/stdin` as two redirections and
                # then the receiver, while clearing the flag unconditionally left the walk
                # stopping on `/tmp/x`. Same test as the prefix branch, same reason.
                _skip_target = w.endswith(("<", ">", "<<-"))
                if _quoted:
                    return True               # `> "/tmp/a b"` -- see the note below
                continue
            if _REDIR_RE.fullmatch(w):
                # NO CUT CHECK HERE. A process substitution ends its own run in a bare `<`
                # or `>` followed by `(` BY CONSTRUCTION, so testing it here fired on every
                # such command -- `grep -n 'rm -rf src' file{1,2} <(echo pat)` included. A
                # redirect operator is never a truncated command word.
                _skip_target = _seen_prefix = True
                continue
            _bare = re.split(r"[<>]", w, maxsplit=1)[0]        # `command>/dev/null` is a prefix too
            if (_ASSIGN_RE.match(w) or _REDIR_RE.match(w)
                    or _basename(_bare) in _CMD_PREFIX_WORDS
                    or w in _CMD_PREFIX_WORDS
                    # ...and WRAPPERS, which the lexed path peels for the same reason:
                    # `| env source /dev/stdin` puts `env` where a prefix word would be, and
                    # the generated grid caught it.
                    or (_basename(_bare) in _WRAPPERS | _ENV_NAMES
                        # ...but an OPERAND-taking wrapper is not steppable: `flock FILE
                        # CMD` and `chroot ROOT CMD` put a positional operand between the
                        # wrapper and the command, so the walk stopped on the operand and
                        # never reached the receiver. Which wrappers take one, and how many,
                        # is the arity table this module refuses to build -- so the run is
                        # refused instead, the same move made for an option in command
                        # position.
                        and _basename(_bare) not in _OPERAND_WRAPPERS)
                    # ...and the RESERVED words that open or connect a compound command:
                    # `| if true; then source /dev/stdin; fi` splits on the `;`, so the run
                    # holding the receiver begins with `then`. Derived from the keyword sets
                    # rather than hand-listed, so adding a keyword extends both walks.
                    # ...asked of `_bare`, like the prefix test above it. A redirection
                    # needs no whitespace, so `then>/dev/null` is ONE word; asked of `w` it
                    # was an ordinary command and the walk stopped on it, one word before
                    # the receiver.
                    or _bare in _COMPOUND_WORDS):
                # A QUOTE INSIDE THE PREFIX RUN makes it unresolved, and that is the exit
                # rather than a fix: whitespace-splitting cuts a quoted value in two
                # (`X="a b" source /dev/stdin`), and a parity counter over both quote kinds
                # was tried and defeated at once by `X="'a b'"`, whose aggregate parity is
                # even while the value still spans two fragments. Knowing which quote is
                # open is the LEXED question, and being defeated at it is why this walk
                # exists. Scoped to words already identified as PREFIX, because the run
                # regex splits on `(` and leaves quote fragments of ordinary operands
                # behind -- `grep -n 'rm -rf src <(' notes.txt` yields a bare `'` run, and
                # refusing on that blocked a read-only grep.
                if _quoted:
                    return True
                if (_cut and _i == _last_i
                        and not _ASSIGN_RE.match(w) and not _REDIR_RE.match(w)):
                    # ...and the CUT check belongs here too, not only past the branches. A
                    # truncated command word can look like a prefix: `/tmp/only-shell/!(nope)`
                    # is cut to `/tmp/only-shell/!`, whose basename `!` IS a prefix word, so
                    # the walk continued past it and never asked whether the run ended in an
                    # expansion. With extglob on, bash resolves that word to whatever the
                    # directory holds.
                    #
                    # NOT for an ASSIGNMENT or a REDIRECTION, though. Neither is ever the
                    # command word, so an expansion in its value or target says nothing
                    # about what runs: `X=foo{a,b} grep -n 'rm -rf src' <(echo pat)` and
                    # `</tmp/${name} grep -n 'rm -rf src' <(echo pat)` are read-only greps,
                    # and firing here blocked both. A truncated command word never starts
                    # with `<` or `>`, so the exemption cannot hide one. The command is
                    # whatever follows, and the walk goes on to ask about that.
                    return True
                _seen_prefix = True
                # ...and if the word ENDS in a redirect operator, its target is the NEXT
                # word. `command>/dev/null` is one word and needs nothing, but
                # `command> /dev/null source /dev/stdin` put `/dev/null` where the walk was
                # looking and it stopped there -- the same defect the bare-operator branch
                # already answers, reached through a prefix, a reserved word or an
                # assignment instead. `>>`, `<<`, `<<<` and `<>` end in a redirect character
                # too, and a folded `2>1` does not. `<<-` is the ONE spelling that ends in
                # something else, and it takes a separated delimiter word like any other
                # target: `command<<- EOF source <(payload)` runs `command source
                # <(payload)`, and the walk took `EOF` for the program.
                _skip_target = w.endswith(("<", ">", "<<-"))
                continue
            if _basename(re.split(r"[<>]", w, maxsplit=1)[0]) in _OPERAND_WRAPPERS:
                return True               # see the operand-wrapper note above
            if _seen_prefix and w.startswith("-"):
                # AN OPTION IN COMMAND POSITION marks the run unresolved rather than being
                # stepped over. Stepping over it is only sound when it takes no value:
                # `env -u X $SHELL` put `X` -- the operand of `-u` -- where the command word
                # goes, and the walk read it as the program. Deciding which options take a
                # value is the arity table this module refuses to build, and it fails OPEN
                # when wrong; the same move is already made for an option before a launcher.
                return True
            # UNRESOLVABLE, on the same set the lexed path uses rather than a subset of it:
            # `$` and a backtick were asked for, and `/bin/ba[s]h` -- a GLOB that bash
            # expands to a real shell before a command word exists -- was not. `(` cannot
            # reach here, since the run regex treats it as a separator.
            if any(ch in w for ch in _UNRESOLVED_CW_CHARS):
                return True
            # ...with any ATTACHED redirect cut off first. A redirection needs no
            # whitespace, so `source</dev/stdin` and `lldb-19</dev/stdin` arrive as ONE
            # word and the name test saw the redirect glued to the receiver.
            b = _basename(re.split(r"[<>]", w, maxsplit=1)[0])
            if b in _CMDPOS_RECEIVERS or _CMDPOS_INTERP_RE.fullmatch(b):
                return True
            if _cut and _i == _last_i:
                return True               # the command word ran into an expansion
            break
    return False



def _any_reads_program_from_stdin(texts, seen):
    """Might any of these stages run a program it reads from stdin?

    CHARGED before each call, for the reason `_piped_shell_producers` records at its own
    charge site: the walk behind this question is the potentially quadratic one, and a hook
    that overruns its 5s timeout writes NO decision, which the harness reads as ALLOW.
    Exhaustion answers True, so an unfinished scan widens rather than narrows; the caller
    turns an exhausted walk into the whole-command scan, which is the same best-effort exit
    this module already takes for an unreadable command.

    THE CALLER CHARGES, once, for the whole command. Charging per text here double-counted
    twice over -- a substitution body is normally already one of the segments, and the
    segments PARTITION the very command that is also passed as a stage, so a 2,004-token
    command spent about 4,008 against a 4,000 budget. Every text handed here comes out of
    ONE command, so one charge for that command bounds them all; `seen` still keeps the walk
    from repeating on identical text, which is the cost the charge exists to bound.
    """
    for t in texts:
        if t in seen:
            if seen[t]:
                return True
            continue
        seen[t] = _may_read_program_from_stdin(t)
        if seen[t]:
            return True
    return False


def _procsub_producers(pairs, whole, subs):
    """Text feeding a shell across a PROCESS SUBSTITUTION rather than a pipe (#563).

    Same decision as `_piped_shell_producers` and the same fail-closed answer -- hand the
    visible payload to the raw pre-#519 regexes -- for the transport that scan cannot see.
    Nothing here models the language: the receiver question is the one
    `_may_read_program_from_stdin` already answers, and what is yielded goes to the same
    producer loop the pipe path feeds.

    SCOPE, and the over-block it buys. For `<(...)` the candidate test is asked of every
    stage of the command rather than of the stage the substitution is attached to: the
    splitter breaks on `(` and `)`, so a substitution arrives already torn off its own
    stage and binding the two back together means positional bookkeeping the splitter does
    not keep. The cost is that a shell named ANYWHERE in the command puts every `<(...)`
    body under the raw scan -- `sh -c ':' <(printf 'rm -rf src')` blocks. For `>(...)` the
    producer is the WHOLE command, for the same reason and with the same trade, which is
    the shape the indirection rule in `is_file_mod` already takes.

    Process substitutions are RARE, so an ordinary command pays nothing: the candidate walk
    runs only once one is present. `subs` is the caller's already-computed
    `_process_substitutions(whole)`, which it needs anyway for the indirection trigger --
    one walk, not two.
    """
    ins, outs, ok = subs
    if not ok:
        return [whole]                    # unreadable: fail CLOSED, scan it all
    if not (ins or outs):
        # NOTHING to route, so charge nothing and INHERIT nothing. The exhaustion exit below
        # is unconditional otherwise, and `_psub_budget` is reset only at depth 0 -- so once
        # any nested branch exhausted it, every later sibling in the same top-level call was
        # raw-scanned whole for a walk it never ran. Over-blocking only, but it is the same
        # cross-command budget coupling this allowance was split off to remove.
        return []
    # ONE PRODUCER, ONE CANDIDATE, and both are the WHOLE command.
    #
    # The first cut scoped the input direction to the substitution BODIES, which was more
    # precise and depended on `_subst_end` extracting the right body. It does not always: a
    # `case` PATTERN terminator is a bare `)` with no opener, so
    # `bash < <(case x in x) printf 'rm -rf src';; esac)` truncated at `x)` -- verified
    # executing. A paren-balance guard closed that spelling and was re-balanced by an
    # unrelated `(`; scoping the PRODUCER to the whole command fixed the payload half but
    # left the extraction load-bearing for the RECEIVER half, since a truncated body hides
    # the shell inside it from the candidate test.
    #
    # So the extraction is not load-bearing at all now. It answers ONE question -- is there
    # a process substitution here -- where over-reading is free, and both the candidate test
    # and the raw scan are given the whole command, which contains every body whether or not
    # `_subst_end` found its end. The cost is stated plainly: a shell named ANYWHERE in a
    # command carrying a process substitution puts that whole command under the raw scan.
    # That is the trade the indirection rule already makes, it is scoped by rarity (the walk
    # runs only when a substitution is present), and it replaces a guess that was wrong
    # twice in two different halves.
    # THE WHOLE COMMAND *AND* THE BODY STAGES. `whole` is what makes the extraction
    # non-load-bearing -- its any-word shell test sees a receiver the extraction truncated
    # away -- but it cannot answer the COMMAND-POSITION-only names, `.` and `source`, which
    # are only ever asked of a stage's own first word. Handing it alone therefore lost
    # `> >(true; . /dev/stdin)`, where `whole` begins with `printf`. Both, then: the split
    # bodies for the command-position question, `whole` for everything the split may have
    # missed -- and the SPLIT SEGMENTS of the command, which is the third source and the
    # one that does not depend on the extraction at all: the splitter breaks `>(` on the
    # paren, so a receiver inside a body that `_subst_end` truncated away
    # (`> >(case x in x) . /dev/stdin;; esac)`) still arrives here as a segment of its own,
    # in command position, where `.` and `source` are answered. A wrong extraction now costs
    # precision and never soundness.
    # ONE CHARGE, for the whole command, before any of it is walked -- for the reason
    # `_piped_shell_producers` records at its own charge site: the walk behind this question
    # is the potentially quadratic one, and a hook that overruns its 5s timeout writes NO
    # decision, which the harness reads as ALLOW. Everything below is derived from `whole`
    # -- its own partition, and bodies inside it -- so charging per text counted the same
    # bytes two and three times over.
    # STAGES AS WELL AS WORDS. `len(whole.split())` alone is a proxy that ignores shell
    # punctuation, and punctuation is what carries the cost here: a 64KB command of repeated
    # `env;` segments splits into ~16,000 stages, each of which gets the walk -- and it
    # charged FIVE tokens and measured 8.86s against the hook's 5s timeout, which writes no
    # decision and reads as ALLOW. This is the third time in this family that an
    # under-charged scan was a bypass rather than a slowdown; the budget has to track the
    # dimension the work actually grows in.
    # ...and by CHARACTERS, because neither words nor stages bound the LEXER. A 60KB
    # command of repeated `su<a>` fragments is four words and one stage, and it produced
    # ~48,000 tokens and took 14.0s -- past the hook's 5s timeout, which writes no decision
    # and reads as ALLOW. Redirect characters make tokens without making whitespace, so the
    # only measure that tracks all three is the length itself; the divisor is a floor, not a
    # model, chosen so an ordinary 2,000-operand command still fits inside the 4,000 ceiling.
    _psub_budget[0] -= max(len(whole.split()) + len(pairs), len(whole) // 8)
    if _psub_budget[0] < 0:
        return [whole]                    # exhausted: unexamined, not clean
    # A QUOTE-BLIND NAME SCAN, in addition to the lexed stages. Adversarial quoting can
    # make `shlex` pair its quotes differently and swallow the receiver: a matched pair of
    # `: "$(printf '"')"` pads around `cat < <(payload) | bash` left every lexed view of the
    # command without the word `bash`, so both this walk and the pipe scan answered no --
    # verified executing. This test cannot be fooled that way because it never resolves
    # quoting at all; it only ever ADDS a candidate, and it fires only on a command that
    # already carries a process substitution.
    # ...asked of every SHELL VARIANT, not just the text as written. The shell strips
    # quoting and escapes before it resolves a command word, so `b\a\s\h` runs bash while
    # no contiguous `bash` appears -- the same obfuscation `_shell_variants` already exists
    # to answer everywhere else in this module.
    # ...and the VERSION-QUALIFIED spellings, which are a separate set: `_STDIN_SHELLS` is
    # exact names, so `/usr/bin/perl5.34` -- a real packaged executable that runs a program
    # read from stdin -- matched nothing. `_ATTACHED_INTERP_RE` is the same family the lexed
    # path already asks about, and it is unanchored for exactly this kind of search.
    #
    # PROGRAM NAMES ONLY. A quote-blind pass over the COMMAND-POSITION-only classes was
    # written -- `source`, the `. /path` shape, the launchers, the dash-versioned
    # interpreters -- and it closed those receivers behind the pads. It also re-created the
    # any-word test this ADR MEASURED and rejected: those are ordinary English words, and
    # `grep -n 'rm -rf src' <(printf source)`, the `unshare` and `lldb-19` twins, all went
    # from allow to block. The lexed path anchors them to command position for exactly that
    # reason, at a measured cost of 100 over-blocks for `.` alone. `_STDIN_SHELLS` and the
    # version-qualified family are different: the pipe path already matches those as ANY
    # word, so asking them here is consistent rather than a widening.
    # THE SQUEEZED VARIANTS ONLY -- the ones with quoting, escapes and `$` removed, which
    # `_squeezed_variants` names so this does not have to count them. Asked of the RAW text
    # as well, a quote or a backslash acts as a name boundary that the shell will delete
    # before it resolves anything: `bash".log"`, `bash\.log` and `python3".12.log"` are
    # ordinary filenames, and each matched, turning read-only commands into blocks. Squeezed,
    # they are `bash.log` and `python3.12.log`, which the boundary correctly refuses -- while
    # the shapes this scan exists for (`b\a\s\h`, a name behind the quote pads) squeeze down
    # to the bare name and still match.
    # Folded as well as raw: `B"A"SH` is bash on APFS, and the raw text keeps a boundary
    # a fold can erase (U+0345 folds to a word character) (#1247).
    _sq = _squeezed_variants(whole)
    _interp = lambda v: _STDIN_SHELL_RE.search(v) or _VERSIONED_INTERP_SCAN_RE.search(v)
    if any(_interp(v) for v in _sq) or any(_interp(f) for v in _sq for f in shell_lex._folds(v)):
        return [whole]
    # ...and the command-position walk over EVERY variant, squeezed and not. The name half
    # of it wants the squeezed text for the same reason the scan above does; the EXPANSION
    # half wants the raw, because squeezing deletes the `$` that is the whole signal --
    # `b$(printf as)h` squeezes to `b(printf as)h` and names nothing. Both are cheap, so
    # both are asked rather than choosing.
    if any(_cmdpos_receiver_in_raw(v) for v in _shell_variants(whole)):
        return [whole]
    # ADVERSARIAL QUOTING, and how it is answered. A command can be built so `shlex` pairs
    # its quotes differently -- a matched pair of `: "$(printf '"')"` pads is the shape --
    # and every LEXED view then loses the receiver. Two quote-blind answers were written for
    # it and both were withdrawn on measurement, because each asked a command-position
    # question of the WHOLE command:
    #
    #   any `$` or backtick anywhere   ->  blocked `grep -n "rm -rf src" "$file" "<(x)"`
    #   any `source`/launcher anywhere ->  blocked `grep -n 'rm -rf src' <(printf source)`
    #
    # A `$` and the word `source` are ordinary anywhere else in a command; they mean
    # RECEIVER only in command position, which is exactly what the lexer was providing and
    # what the quoting takes away. So the anchor was rebuilt WITHOUT the lexer:
    # `_cmdpos_receiver_in_raw` walks the word after every pipeline and grouping operator --
    # true of the raw text whatever the quoting does to a lexer -- and asks the three
    # questions the lexed path asks of a stage's first word. Both faces close, and every one
    # of those over-blocks stays allowed, because in each the word in question is an operand
    # rather than a command.
    #
    # The rule this keeps re-deriving: when a test is safe only in COMMAND POSITION, do not
    # widen it to any position -- rebuild the position test in whatever terms still work.
    _stages = [whole] + [seg for _op, seg in pairs]
    for _body in ins + outs:
        _bsegs, _bok = _split_simple_commands(_body)
        if not _bok:
            return [whole]                # unsplittable body: fail CLOSED, scan it all
        _stages.extend(_bsegs)
    out, seen = [], {}
    if _any_reads_program_from_stdin(_stages, seen):
        out.append(whole)
    return out


def _executed_operands(toks):
    """Token operands this simple command hands to a shell to EXECUTE.

    The runner must appear in the PREAMBLE — the leading run of assignments, flags,
    wrappers and runners — not anywhere in the token list. Once a real command word is
    reached, everything after it is that command's data: `echo su -c "rm x"` and
    `echo runuser --command="rm x" root` print text, they do not execute it, and an
    any-position scan turned both into blocked writes.
    """
    # Deduped ON INSERT, not at the end. Collecting first and deduping after still
    # MATERIALIZES every duplicate: dropping the break makes each runner rescan every
    # later c-looking option, so N repeated pairs build O(N^2) entries before the set
    # ever sees them -- a 65,008-character, 4,000-token input peaked near 203 MiB even
    # though the token budget bounded the TIME. The membership test is the same test,
    # moved to where it stops the growth instead of tidying up after it.
    out, _seen = [], set()

    def _add(cand):
        if cand not in _seen:
            _seen.add(cand)
            out.append(cand)

    # When the command STARTS with a wrapper, do not stop at the first non-wrapper word:
    # a wrapper flag can take an operand (`sudo -u root bash -c "rm x"`), so breaking at
    # `root` never reaches the `bash -c` behind it, and the conservative token scan does
    # not catch it either because `rm x` is one token. In that regime scan every token —
    # over-blocking a wrapped read is the safe direction. Unwrapped commands keep the
    # strict preamble-only walk, which is what keeps `echo su -c "rm x"` allowed.
    scan_all = _starts_with_wrapper(toks)
    i, n = 0, len(toks)
    skip_next = False
    while i < n:
        t = toks[i]
        if skip_next:
            skip_next = False
            i += 1
            continue
        # A LEADING REDIRECTION is legal shell and sits in the preamble, so it must be
        # stepped over here exactly as _starts_with_wrapper and _effective_command_word
        # step over it. Without this the walk fell through to the `break` below, treating
        # `<` as a real command word and stopping BEFORE the runner behind it:
        # `</dev/null bash -c "rm -rf src"` yielded NO operands at all, so the -c payload
        # was never classified. Nothing downstream caught it either -- a READ redirection
        # does not trip the write-redirect check, and `bash` is a runner rather than a
        # wrapper, so _starts_with_wrapper had already returned False. One leading
        # character disabled the only inspection that reads an executed payload. Same
        # family as the _effective_command_word and _starts_with_wrapper cases: seven
        # spellings leaked, including `2>/dev/null eval ...`, `<<<x sh -c ...` and the
        # numeric-fd form `3</dev/null bash -c ...`.
        #
        # The target skip is suppressed under scan_all: that regime means "inspect every
        # token" precisely because a wrapper flag can take an operand, so consuming a
        # token as a redirection target there could step OVER a runner. Skipping the
        # operator alone is enough, and never narrows the wrapped scan.
        m = _REDIR_RE.match(t)
        if m:
            skip_next = (not scan_all) and m.group(0) == t
            i += 1
            continue
        if _ASSIGN_RE.match(t) or t.startswith("-") or _NUMERIC_RE.match(t):
            i += 1
            continue
        base = _basename(t)
        # Reserved words and grouping occupy the preamble without being the command, so
        # `{ sh -c "rm x"` must not stop at `{` — a function body reaches this shape.
        if base in _RESERVED:
            i += 1
            continue
        if base in _DASH_C_RUNNERS:
            # The program follows the flag bundle CONTAINING `c`, or a long
            # --command form. NOT --rcfile: that names a FILE to source, not inline
            # source, so treating its value as a program was simply wrong.
            for j in range(i + 1, n):
                t2 = toks[j]
                if t2.startswith("--"):
                    # getopt_long accepts any UNAMBIGUOUS ABBREVIATION, so `--com=PROG`
                    # and `--c PROG` run exactly what `--command PROG` runs. Comparing
                    # against the full spelling left every shorter one unread. NOT
                    # --rcfile: that names a FILE to source, not inline source, and
                    # `"command".startswith("rcfile")` is false, so it stays excluded.
                    name, eq, val = t2.partition("=")
                    _LONG_RUN = ("command", "session-command")
                    # su and runuser also execute --session-command, documented as
                    # equivalent to -c, so the abbreviation test covers both spellings.
                    if len(name) > 2 and any(l.startswith(name[2:]) for l in _LONG_RUN):
                        if eq:
                            _add(val)
                        else:
                            k = j + 1
                            # `bash -c -- 'rm -rf src'` consumes a bare `--` as the
                            # getopt end-of-options marker BEFORE the command string,
                            # not as the string itself -- verified against the real
                            # binary (`bash -c -- 'echo x'` runs `echo x`, not `--`).
                            # Adding toks[j+1] unconditionally classified the inert
                            # `--` and never reached the real payload one token later.
                            if k < n and toks[k] == "--":
                                k += 1
                            if k < n:
                                _add(toks[k])
                    continue          # NO break, for the reason given below
                if t2.startswith("-") and not t2.startswith("--") and "c" in t2[1:]:
                    # ATTACHED or separated -- and, unlike the -m walk, NOT decidable
                    # from the spelling. After dequoting, `bash -cl 'rm x'` (bash reads
                    # the tail as MORE FLAGS and takes the next word) and
                    # `sh -c'rm -rf src'` (program attached) are both `-c` plus a tail.
                    # So both candidates are taken: each is re-classified on its own, a
                    # tail that is really a flag letter classifies as nothing, and the
                    # extra candidate can therefore only ever add a block.
                    tail = t2[t2.index("c", 1) + 1:]
                    if tail:
                        _add(tail)
                    k = j + 1
                    # Same `--` end-of-options skip as the long-option form above.
                    if k < n and toks[k] == "--":
                        k += 1
                    if k < n:
                        _add(toks[k])
                    # NO break. Stopping at the first `c` assumed this token IS the -c,
                    # which needs to know whether an EARLIER flag consumed it as an
                    # operand -- `script -O -cfoo -c PROG` hands `-cfoo` to -O as a
                    # filename, and stopping there missed the real PROG behind it. That
                    # arity table is the one this module refuses to keep (it fails OPEN
                    # when wrong), so the question is inverted instead: every token that
                    # COULD be a -c operand becomes a candidate, each is classified on
                    # its own, and one that is really a filename classifies as nothing.
                    continue
                # Stdin-fed shell source: with no -c/--command operand and no script
                # FILE operand, a shell reads its script from STDIN -- so
                # `bash <<< 'rm -rf src'` (here-string) executes the redirected text
                # exactly as -c would. The old raw regexes caught the literal `rm`;
                # tokenizing without this branch classified nothing, because the outer
                # walk's generic redirect-skip treats the operator's target as an inert
                # redirection operand and steps past it.
                #
                # Scoped to `<<<` alone, and to genuine shells (not su/runuser/flock/
                # script, whose stdin behavior under this shape is not verified here).
                # KNOWN RESIDUAL, pinned so it stays visible rather than rediscovered:
                # `bash <<EOF` / `bash << EOF` (real heredoc) is NOT covered by this
                # branch -- the delimiter word sits where the payload would, and the
                # actual heredoc BODY is not this token's target, so re-classifying
                # `toks[j + 1]` here would only ever inspect the delimiter, never the
                # body. Closing that shape needs heredoc-body extraction this module
                # does not attempt.
                if base in _SHELLS and t2 == "<<<":
                    if j + 1 < n:
                        _add(toks[j + 1])
                    continue
            i += 1
            continue
        if base == "eval":
            if i + 1 < n:
                _add(" ".join(toks[i + 1:]))
            i += 1
            continue
        if base == "env":
            # `env -S <program>` splits its operand into an argv and runs it. Both the
            # separated (-S, prog), attached (-Sprog) and long (--split-string=prog)
            # spellings occur.
            for j in range(i + 1, n):
                t2 = toks[j]
                if t2.startswith("--split-string="):
                    _add(t2.split("=", 1)[1])
                    break
                # The two-argument long form is equally valid and was omitted, so the
                # program stayed one token and matched no verb.
                if t2 == "--split-string" and j + 1 < n:
                    _add(toks[j + 1])
                    break
                if t2 == "-S" and j + 1 < n:
                    _add(toks[j + 1])
                    break
                if t2.startswith("-S") and len(t2) > 2:
                    _add(t2[2:])
                    break
            i += 1
            continue
        if base == "watch":
            # `watch COMMAND` joins every remaining non-option argument with a single
            # space and runs the result through `sh -c` (procps-ng behavior, and true
            # of every non-`--exec` invocation, quoted or not) -- so `watch 'rm -f
            # src/file'` executes `rm -f src/file` as SHELL SOURCE, not as one opaque
            # word. The generic scan_all path below only re-checks each TOKEN against
            # _MOD_VERBS, which is exactly right for `watch rm -f src/file` (three
            # tokens, `rm` matches directly) but blind to the quoted-string spelling,
            # where shlex hands back one token (`"rm -f src/file"`) that matches no
            # verb name at all. Recursing through is_file_mod (the same path every
            # other runner in this function uses) re-tokenizes that string and catches
            # the embedded verb either way.
            #
            # `--exec`/`-x` bypasses the shell (execvp on the raw argv), so treating
            # its payload the same way is a deliberate over-read, not an exact model:
            # shell metacharacters in an --exec argument are literal there but would be
            # re-interpreted here. That is the safe direction for this module -- an
            # over-block, never a miss.
            #
            # ONLY multi-word tokens are recursed, and there is deliberately NO
            # option-arity table. Locating the command start means knowing which watch
            # flags take a value, and every approximation of that fails OPEN: the first
            # draft of this branch skipped one token per flag bar -n/--interval, and any
            # OTHER value-taking option (procps keeps adding them -- --equexit and
            # --shotsdir postdate that list) shifts the start, so the payload joined from
            # the wrong index and went unclassified. Whitespace needs no such table. A
            # single-word option value (`-n 5`, `--shotsdir logs`) carries none, so it is
            # inert here, and `watch` is in _WRAPPERS, so the generic all-token scan below
            # judges every bare word anyway -- which is what already caught the unquoted
            # `watch rm -f src/file`. The gap this closes is exactly the quoted spelling,
            # where shlex returns ONE token matching no verb name.
            #
            # Price: `watch grep 'rm -rf' f` over-blocks. watch does not preserve those
            # quotes -- it joins its arguments and re-parses, so what actually runs is a
            # read-only grep -- but judging the fragment alone is the fail-CLOSED
            # direction, and that shape is far rarer than the payload it protects.
            # EVERY argument, unconditionally. Not multi-word ones, not padded ones, not
            # ones bearing shell metacharacters -- every one. watch joins its arguments and
            # runs the result through sh -c, so there is no such thing as an inert argument
            # here, and any test for which tokens are "really" shell source is a detector
            # that fails OPEN on the spelling it has not met yet. Three drafts of this line
            # proved that: a multi-word test missed `watch -- " python3" ...` (one word plus
            # a leading space), and adding a padding test still missed `watch ">src/file"`
            # (one bare word that is a redirect). Recursing everything ends the sequence
            # rather than extending it.
            #
            # The cost is bounded and the direction is safe: each candidate is judged alone,
            # so an option value or a filename simply classifies as nothing, and a bare verb
            # was already caught by the all-token scan below.
            for t2 in toks[i + 1:]:
                _add(t2)
            # ...and the JOIN, because the operator can split one command ACROSS arguments.
            # `watch ">" src/file` is two inert-looking tokens that watch concatenates into
            # a redirect, so neither one classifies alone while the pair truncates the file.
            # Per-argument recursion and the join each catch what the other misses.
            _joined = " ".join(t2.strip() for t2 in toks[i + 1:] if t2.strip())
            if _joined:
                _add(_joined)
            i += 1
            continue
        if base in _WRAPPERS:
            i += 1
            continue
        if scan_all:
            i += 1
            continue
        break          # a real command word: everything after it is data
    # Dedupe, order-preserving. Dropping the break above made every runner rescan every
    # later c-looking option, so a command repeating one option pair N times yields O(N^2)
    # candidates -- but only O(N) DISTINCT ones. Each candidate is classified on its own
    # and the verdicts are OR-ed, so a repeat can never change the answer, only re-derive
    # it: 800 `-O sh -O -cecho` pairs cost 4.9s of pure recopying, past the 5s PreToolUse
    # timeout that kills the hook WITHOUT a decision on stdout -- a fail-OPEN reachable
    # from the command string alone. Same verdict, without the re-derivation.
    return out


def _first_word_index(toks):
    """Index of the first token in COMMAND position, or None. Same preamble walk as
    `_first_word` (assignments, flags, numeric operands, redirections and shell
    reserved words are skipped) but returns WHERE the word sits rather than the word
    itself, so a caller that needs to slice past a preamble it does not control the
    length of (e.g. the NAME after `function`) does not have to assume position 0."""
    skip_next = False
    for idx, t in enumerate(toks):
        if skip_next:
            skip_next = False
            continue
        m = _REDIR_RE.match(t)
        if m:
            skip_next = m.group(0) == t   # a BARE operator takes the next token as target
            continue
        if _ASSIGN_RE.match(t) or t.startswith("-") or _NUMERIC_RE.match(t):
            continue
        b = _basename(t)
        if b in _RESERVED:
            continue
        if b in _TEST_OPEN:
            return None
        return idx
    return None


def _first_word(toks):
    """First token in COMMAND position: assignments, flags, numeric operands and shell
    reserved words are skipped, so `then coproc rm x` and `{ coproc rm x` both report
    `coproc`. coproc/function are NOT in _RESERVED, so they are reported exactly where
    they sit, while a mere mention (`echo coproc rm x`) still reports `echo`.

    A LEADING REDIRECTION is stepped over for the same reason as in the three sibling
    walks: without it `</dev/null coproc rm -rf src` reported `<`, the _OPAQUE_INTRO test
    missed, the conservative all-token regime was never selected, and the write ran. Both
    callers use this only to WIDEN the scan, so an extra name here can only add a block.
    A mention is still safe: the walk returns at the first real command word, so
    `grep -n "<" notes.txt` reports `grep` and never reaches the operand."""
    idx = _first_word_index(toks)
    return _basename(toks[idx]) if idx is not None else ""


def _starts_with_wrapper(toks):
    """Does this simple command BEGIN with a wrapper (after assignments/flags/keywords)?

    Position matters: scanning every token for a wrapper name meant `grep sudo rm` and
    `printf sudo rm` flipped to the conservative all-token scan and blocked, which is the
    same false-positive class #519 exists to remove.
    """
    skip_next = False
    for t in toks:
        if skip_next:
            skip_next = False
            continue
        # A LEADING REDIRECTION is legal shell and must be stepped over here for the same
        # reason _effective_command_word steps over it -- but the consequence of missing
        # it is the opposite and worse. There, resolving the command word to `<` allowed
        # the write behind it. HERE, `<` is simply not a wrapper name, so the answer was
        # False: the conservative all-token regime was never selected, and the launcher
        # was then peeled by _effective_command_word, which stops at the launcher's OWN
        # operand. `</dev/null sudo -u root rm -rf src` resolved to `root` and
        # `</dev/null script -q /dev/null rm -rf src` to `null` -- both read as read-only
        # while executing rm. One leading character disabled the regime that exists
        # precisely because a launcher preamble cannot be peeled without an arity table.
        #
        # Only the two callers of this function decide the REGIME, so an extra True here
        # can only widen the scan, never narrow it -- the fail-CLOSED direction.
        m = _REDIR_RE.match(t)
        if m:
            skip_next = m.group(0) == t   # a BARE operator takes the next token as target
            continue
        if _ASSIGN_RE.match(t) or t.startswith("-") or _NUMERIC_RE.match(t):
            continue
        b = _basename(t)
        if b in _TEST_OPEN:
            return False              # a test expression wraps nothing
        if b in _NAME_INTRO:
            skip_next = True
            continue
        if b in _RESERVED:
            continue
        return b in _WRAPPERS
    return False


def _effective_command_word(toks, raw=False, want_index=False):
    """The verb this simple command RUNS, with the preamble peeled.

    Skips leading assignments, flags, reserved words, grouping punctuation, wrappers and
    bare numeric operands; keywords that introduce a NAME consume their operand too.
    Returns None if nothing executes.

    `raw` returns the TOKEN rather than its resolved name, for the caller that has to see
    the whole spelling -- a name alone cannot show a glob sitting in a DIRECTORY component
    (see _unresolved_word).

    Only consulted for WRAPPER-FREE commands (see _runs_mod_verb): peeling a wrapper
    preamble precisely would mean knowing which of its flags take an operand
    (`sudo -u root rm -rf src` must not stop at `root`), and getting that table wrong
    fails OPEN.
    """
    skip_next = False
    for idx, t in enumerate(toks):
        if skip_next:
            skip_next = False
            continue
        # A LEADING REDIRECTION is legal shell: `</dev/null git clean -fd` runs git.
        # Resolving the command word to `<` classified it as an unknown non-verb and
        # allowed the write behind it. A BARE operator takes the next token as its
        # target; an attached one (`</dev/null`) does not.
        m = _REDIR_RE.match(t)
        if m:
            skip_next = m.group(0) == t
            continue
        if _ASSIGN_RE.match(t) or t.startswith("-") or _NUMERIC_RE.match(t):
            continue
        # _cmd_name, not _basename: a `/` inside expansion SYNTAX is not a path
        # separator, and splitting there produced a word with no expansion character
        # left in it. Identical to _basename for every ordinary token.
        b = _cmd_name(t)
        if b in _TEST_OPEN:
            return None               # a test expression runs no command
        if b in _NAME_INTRO:
            skip_next = True          # the following token is a NAME, not a command
            continue
        if b in _RESERVED or b in _WRAPPERS:
            continue
        if want_index:
            return idx
        return t if raw else b
    return None


def _sed_inplace(toks):
    """`sed -i` edits in place, in the short-bundle spelling (`-i`, `-i.bak`) or the
    GNU long spelling (`--in-place`, `--in-place=SUFFIX`, and any unambiguous
    getopt_long abbreviation such as `--in-pl`). The -i must come AFTER the sed
    token: in `grep -i sed notes.txt` the -i belongs to grep and sed is its search
    string."""
    names = [_basename(t) for t in toks]
    if "sed" not in names:
        return False
    after = toks[names.index("sed") + 1:]
    for t in after:
        # NO `--` terminator handling here, deliberately. Honouring it needs to know
        # whether the `--` is itself the operand of an earlier value-taking option:
        # `sed -f -- -i file` reads its script from a file named `--`, so the `-i`
        # AFTER it is a live in-place write. Stopping the scan at the first `--` reads
        # that as a filename and allows the write, and the option set that would make
        # the distinction (-e, -f, -l, --expression, --file, --line-length, and
        # whatever a BSD or future GNU sed adds) is the arity table this module refuses
        # to keep -- every gap in it fails OPEN. The cost of leaving `--` unhandled is a
        # read-only `sed -n -- --in` over-blocking on a file literally named `--in`.
        # Over-block versus missed write is not a close call.
        if re.match(r"^-[A-Za-z]*i", t):
            return True
        if t.startswith("--"):
            name = t.partition("=")[0][2:]
            # GNU getopt_long accepts ANY non-empty unambiguous prefix of a long
            # option -- there is no minimum-length floor, and no way to disable
            # this in getopt_long itself. `--in-place` has no other GNU sed long
            # option sharing its prefix (verified: --binary, --debug, --expression,
            # --file, --follow-symlinks, --help, --line-length, --posix,
            # --quiet/--silent, --regexp-extended, --separate, --sandbox,
            # --unbuffered, --version, --zero-terminated -- none start with "i"),
            # so `--i` and `--in` are unambiguous and sed itself treats them as
            # --in-place. A `len(name) >= 3` floor excluded exactly those two
            # spellings and classified `sed --i file` as read-only.
            if name and "in-place".startswith(name):
                return True
    return False


def _find_mutates(toks, depth, cw=None, names=None, wrapped=None):
    """True iff this `find` invocation writes -- `-delete`, or a modifying -exec payload.

    Its own function because the NULLGLOB walk judges a promoted remainder through
    _payload_is_mod, which knew only about direct verbs: `no-match-* find . -delete` then
    classified as a read (codex, #553).
    """
    if names is None:
        names = [_basename(t) for t in toks]
    if cw is None:
        cw = _effective_command_word(toks)
    if wrapped is None:
        wrapped = _starts_with_wrapper(toks) or _first_word(toks) in _OPAQUE_INTRO
    if not (cw == "find" or (wrapped and "find" in names)):
        return False
    if "-delete" in names:
        return True
    i, n = 0, len(toks)
    while i < n:
        if toks[i] not in ("-exec", "-execdir", "-ok", "-okdir"):
            i += 1
            continue
        payload, j = [], i + 1
        while j < n:
            t2 = toks[j]
            # `+` terminates only after `{}`; elsewhere it is an operand, and breaking
            # on it truncated the payload (`-o + unshare`).
            if t2 == ";" or (t2 == "+" and payload and payload[-1] == "{}"):
                break
            payload.append(t2)
            j += 1
        if payload and _payload_is_mod(payload, depth):
            return True
        # EVERY -exec-like token is re-examined, including one sitting inside a payload
        # already read -- which is origin/main's scan, restored. Skipping PAST a consumed
        # payload reads what find ACTUALLY executes (`-exec printf %s -exec rm -rf src ;`
        # runs printf, and the inner words are printf's data) and is the more precise
        # parse, but it turns a BLOCK into an ALLOW on a segment naming `rm -rf`, and this
        # classifier does not take a fail-open direction on a precision argument. The cost
        # is the rare false block on that contrived read, which is the trade this module
        # documents everywhere.
        #
        # Re-examining is QUADRATIC, though, and quadratic here is its own fail-open: a
        # hook killed by its 5s timeout writes no decision and the harness reads that as
        # ALLOW. 3,000 `-exec` tokens followed by a verb measured 5.158s, because this
        # branch's `_payload_is_mod` re-enters `is_file_mod` for executed operands and so
        # pays far more per rescan than origin/main did. Charged to the same scan budget
        # every other unbounded walk in this file is charged to, and exhausting it fails
        # CLOSED -- the answer is a BLOCK delivered in time, never a scan that runs past
        # the timeout (codex backstop, #553).
        _scan_budget[0] -= len(payload) + 1
        if _scan_budget[0] < 0:
            return True                   # fail CLOSED -- see _MAX_SCAN_TOKENS
        i += 1
    return False


def _payload_is_mod(toks, depth):
    """Full verdict for a token list that is itself a command — used for the find -exec
    payload and a function body.

    _runs_mod_verb alone checks only DIRECT verbs, so it missed both an executed shell
    operand (`-exec sh -c "rm \"$1\"" _ {} ;`) and the sed -i rule
    (`-exec sudo sed -i "s/a/b/" {} ;`). The old raw regexes caught the embedded `rm `
    and `sed -i`, so leaving those out was a fail-open regression.
    """
    if _runs_mod_verb(toks):
        return True
    if _sed_inplace(toks):
        return True
    for prog in _executed_operands(toks):
        if is_file_mod(prog, depth + 1, _program=True):
            return True
    return False


def _runs_mod_verb(toks):
    """Two-regime verdict for a token list that is itself a command.

    Wrapper (or opaque intro) present -> scan EVERY token, because a wrapper flag can
    take an operand and enumerating which flags do is a table that fails OPEN.
    Otherwise -> the command word alone, so data operands stay data.

    Shared by the segment check, the find -exec payload and the function body.

    """
    names = [_basename(t) for t in toks]
    if _starts_with_wrapper(toks) or _first_word(toks) in _OPAQUE_INTRO:
        if any(n in _MOD_VERBS for n in names):
            return True
        # An UNRESOLVED word anywhere (#553). This regime already scans every token,
        # for exactly the reason that applies here: locating the command word past a
        # wrapper preamble needs per-flag arity, and every approximation of that fails
        # OPEN. `sudo -u root ${P} -rf src` peels to `root`, so asking the effective
        # command word alone -- which is what the unwrapped branch below does -- leaves
        # this branch open on the same input the ticket reports.
        #
        # Assignments and flags are excluded because neither can BE the command word.
        # A flag's OPERAND is NOT excluded, and this is the branch's real cost, stated
        # plainly rather than implied: `sudo -u "$U" ls`, `sudo ls "$f"` and a `sudo grep`
        # whose PATTERN carries a bracket expression all block -- not because any of them
        # runs something unresolved, but because telling a flag operand from a command
        # word is the arity table this module refuses to keep, the same trade that already
        # makes `sudo grep -n rm f` block on the verb name alone. Most of the measured
        # cost of this change lands here rather than in the command-word branch below.
        # Assignments and flags are skipped because neither can BE the command word --
        # UNLESS one carries a substitution, which can field-split and leave only its
        # FIRST field wearing the prefix: with P='x rm -rf src', `env X=${P}` becomes
        # `X=x rm -rf src` and env runs rm, and `sudo -u${P}` does the same (codex, #553).
        # The shape is only a reason to skip when it is the whole word.
        if any(_unresolved_word(t) for t in toks
               if any(ch in t for ch in _SUBST_CW_CHARS)
               or (not _ASSIGN_RE.match(t) and not t.startswith("-"))):
            return True
        # A dispatcher behind a wrapper (`sudo git clean -fd`, `env git stash`) cannot use
        # the positional lookup below, because locating the command word past a wrapper
        # preamble needs per-flag arity and every approximation of that fails OPEN. The
        # wrapped regime is already "scan every token", so the subcommand is matched the
        # same way. This lives HERE and only here -- _segment_is_mod and _payload_is_mod
        # both route through this function, and a second copy is how the two regimes
        # drifted apart before (`find . -exec sudo git clean -fd ;` was allowed).
        # ...and a dispatcher is judged by the SAME positional rule as below. Scanning
        # for a read-subcommand name anywhere was wrong twice over: a pathspec supplies
        # one (`sudo git clean -fd status` looked safe) and writeflags never applied
        # (`sudo git diff --output=src/x`). Locating `git` by basename and reading
        # forward needs no wrapper-flag arity, so it works under a preamble too.
        applies, writes = _dispatcher_verdict(toks, wrapped=True)
        return applies and writes
    word = _effective_command_word(toks)
    # The RAW token, because a resolved name cannot show a glob in a directory component.
    raw_word = _effective_command_word(toks, raw=True)
    # UNRESOLVED COMMAND WORD -> fail CLOSED (#553). `${P}` is not `rm`, so no verb
    # matched and no runner was recognised; the classifier tokenizes but cannot expand.
    # Evaluating the expansion is not available to a static reader -- `${P}` may be
    # assigned from anything, including a read -- so the only honest verdict for a word
    # that names nothing yet is the conservative one.
    if _unresolved_word(raw_word or ""):
        return True
    if word in _MOD_VERBS:
        return True
    # SUBCOMMAND DISPATCHERS. `git rm src/x` and `git mv a b` really do delete and rename
    # working-tree files, but the verb sits one token in, so a command-word test reads it
    # as data and allows it -- a fail-open against the raw regexes this replaced, which
    # matched the literal `rm `. The verb is looked up at its actual POSITION rather than
    # by scanning every token, so `git log --grep rm` and `git diff -- rm.py` stay reads.
    # Gated on the COMMAND WORD being the dispatcher, unlike the wrapped branch: with no
    # wrapper, a `git` token elsewhere is an operand (`echo git clean`), and judging it
    # would resurrect the mention-as-invocation false positive.
    if _basename(word or "") in _DISPATCHERS:
        applies, writes = _dispatcher_verdict(
            toks, wrapped=False, at=_effective_command_word(toks, want_index=True))
        return applies and writes
    return False


# Behind a wrapper every `git` is judged as the program; past this many the command is
# called a write without judging them, so the work stays linear (#1247).
_MAX_DISPATCHER_HITS = 16


def _dispatcher_verdict(toks, wrapped, at=None):
    """(is a dispatcher command, does it write) for the first dispatcher named in toks.

    The subcommand is located POSITIONALLY -- the first operand after the dispatcher that
    is neither a global option nor the operand of one -- so a pathspec that happens to
    share a subcommand name cannot vouch for the command.

    Names fold (#1247), so which hit is the dispatcher needs care; any judged write wins.
    Behind a WRAPPER every hit is judged: a re-cased wrapper OPERAND (`sudo -u GIT ...
    Git checkout .`) can come first, and telling it from the program is the arity table
    this module refuses to keep -- the wrapped regime's stated trade, so `env git grep
    git f` blocks the way `sudo grep -n rm f` does. Unwrapped, every hit up to and including
    the command word (`at`) is judged: the same positions in any spelling, and they hold
    the first exact hit the pre-fold code judged, so no verdict weakens and `< Git git
    status` blocks as `< git git status` does. A hit after the command word is data, so
    the second `git` in `GIT grep git f` is not judged as a dispatcher.
    """
    for name, spec in _DISPATCHERS.items():
        end = len(toks) if wrapped or at is None else at + 1   # unwrapped: up to the word
        hits = (k for k in range(end)
                if not _ASSIGN_RE.match(toks[k]) and _basename(toks[k]) == name)
        first = next(hits, None)
        if first is None:
            continue
        judge = dict.fromkeys([first] if at is None else [at, first])
        if not wrapped and at is None:
            hits = ()               # unwrapped, no command word: the first hit alone
        for k in hits:              # lazily: the first hit past the cap decides
            judge[k] = None
            if len(judge) > _MAX_DISPATCHER_HITS:
                return True, True
        return True, any(_dispatcher_writes(toks, name, spec, i) for i in judge)
    return False, False


def _dispatcher_writes(toks, name, spec, i):
    """Does the dispatcher `name` at `toks[i]` write (see _dispatcher_verdict)."""
    # An ASSIGNMENT PREFIX is a second config channel with the same reach as `-c`:
    # `GIT_EXTERNAL_DIFF="rm -rf src" git diff` runs it. Naming the dangerous
    # variables would be an allowlist of safe ones, so any assignment counts.
    if any(_ASSIGN_RE.match(t) for t in toks[:i]):
        return True
    regions = _dispatch_regions(toks, name, i)   # kept whole: a mode sees `--` unstripped
    sub, gopts, sargs = regions
    # Everything after a bare `--` is a pathspec, however option-shaped it looks.
    if "--" in sargs:
        sargs = sargs[:sargs.index("--")]
    # `-L 10,20` or `-L 10,20:path` (blame, log) is a line range, cleared only when written
    # out literally: git takes ANY next word as the range, a `--` too, and then still acts on an
    # `--output=x` behind it; an expansion or a redirect's `2` can hide the same (#1630).
    sargs = [t for t, value in zip(sargs, sargs[1:] + [""])
             if not (t == "-L" and _LINE_RANGE_RE.fullmatch(value))]
    # Options are cleared in THEIR OWN REGION, and only if they are recognised as
    # inert. One list scanned over every token conflated the global `-c key=val`
    # with the subcommand `git grep -c` and read `git diff -- --tool` as an option.
    if not _all_inert(gopts, spec["globalopts"]):
        return True
    if not sub:
        return False              # bare `git` prints usage
    if sub not in spec["reads"]:
        # unknown/aliased/writing subcommand -> fail closed, unless a read-only mode
        return not _readmode_clears(spec["readmodes"], toks, i, regions)
    return not _all_inert(sargs, spec["subopts"])


def _readmode_clears(readmodes, toks, i, regions):
    """True iff `sub` is a read-only mode invoked with only its own tokens (#962).

    The subcommand token must be the bare name (`tools/worktree` may be an external
    command), and no global operand may expand: `-C $repo` can split into a different
    subcommand in front of this one. Quoting is not visible here, so a quoted `"$repo"`
    is refused too. `--help`/`--version` turn the line into `git help worktree`, which
    runs the configured help viewer. Every guard is a separate early refusal.
    """
    sub, gopts, mode_args = regions
    mode = readmodes.get(sub)
    if not mode or mode_args[:1] != [mode[0]]:
        return False
    at = len(toks) - len(mode_args) - 1
    if toks[at] != sub:
        return False
    if {"--help", "--version"} & {t.split("=", 1)[0] for t in gopts}:
        return False
    if not all(t in mode[1] for t in mode_args[1:]):
        return False
    return not any(ch in t for t in toks[i + 1:at] for ch in "$`*?[{")


def _all_inert(toks, inert):
    """True iff every OPTION-shaped token is recognised as inert.

    An option is cleared in three shapes: bare (`--stat`), attached-value
    (`--pretty=oneline`) and joined-numeric (`-n5`, `-U3`). Any other joined short is
    NOT decomposed, because deciding that `-Orm` is `-O rm` needs per-letter arity that
    git does not expose; unrecognised means not cleared, which is the safe direction.
    A token carrying an expansion never matches, so `git diff --ext${EMPTY}-diff` is not
    cleared either. A token that is WHOLLY an expansion is not option-shaped and is read
    as an operand -- indistinguishable from `git diff "$FILE"`, which must stay a read.
    Documented residual, not an oversight.
    """
    return all(t.split("=", 1)[0] in inert or _NUM_OPT_RE.match(t)
               for t in toks if t.startswith("-"))


def _dispatch_regions(toks, name, i):
    """(subcommand, global option tokens, subcommand tokens), splitting at `toks[i]`.

    The subcommand is located POSITIONALLY -- the first operand after the dispatcher that
    is neither a global option nor the operand of one -- so a pathspec that happens to
    share a subcommand name cannot vouch for the command. Matched on BASENAME, so
    `/usr/bin/git rm x` resolves. Operands of global options are dropped from the
    returned globals: `git -C "$repo" status` must not read as an unresolvable option.
    """
    argflags = _DISPATCHERS[name]["argflags"]
    gopts, skip = [], False
    for j in range(i + 1, len(toks)):
        t = toks[j]
        if skip:
            skip = False              # this token is the operand of the previous flag
            continue
        if t in argflags:
            gopts.append(t)
            skip = True               # separated form: `-C repo`, `--git-dir repo/.git`
            continue
        if t.startswith("-"):
            gopts.append(t)           # a bare switch, or the attached `--git-dir=repo`
            continue
        # The subcommand is matched as written: git looks it up case-sensitively, so
        # `git LOG` is not `git log` and folding it would vouch for a read (#1247).
        return t.rsplit("/", 1)[-1], gopts, list(toks[j + 1:])
    return "", gopts, []


def _dequote_word(word):
    """`word` as the shell resolves its quoting, which is not "delete every quote".

    Inside SINGLE quotes nothing is special, so a backslash is a literal character.
    Inside DOUBLE quotes a backslash escapes only `$`, a backtick, `"`, itself and a
    newline; before anything else it stays. Deleting quotes and backslashes wholesale got
    `'no\\match'-*` wrong -- it produced `nomatch-*`, matched no token, and the caller
    stopped (codex, #553).
    """
    out, q, i, n = [], "", 0, len(word)
    while i < n:
        ch = word[i]
        if q == _SQ:
            if ch == _SQ:
                q = ""
            else:
                out.append(ch)
        elif q == _DQ:
            if ch == chr(92) and i + 1 < n and word[i + 1] in "$" + chr(96) + _DQ + chr(92) + chr(10):
                if word[i + 1] != chr(10):   # a line CONTINUATION drops both characters
                    out.append(word[i + 1])
                i += 1
            elif ch == _DQ:
                q = ""
            else:
                out.append(ch)
        elif ch == chr(92) and i + 1 < n:
            if word[i + 1] != chr(10):      # ...and outside quotes too
                out.append(word[i + 1])
            i += 1
        elif ch in (_SQ, _DQ):
            q = ch
        else:
            out.append(ch)
        i += 1
    return "".join(out)


def _glob_kind(word):
    """("expands", "extglob") for `word` as WRITTEN, quoting honoured.

    Tokenization strips quoting, so by the time the walk below sees a command word it
    cannot tell `no-match-*` from `'no-match-*'` -- and the quoted one is a literal
    program name whose `rm` is an ARGUMENT, not a promoted command (codex, #553). This
    asks the word as written, which still has its quotes.

    Bracket grammar is followed rather than approximated: a `[` opens an expression only
    if the word later CLOSES it, and bash's rule that a `]` in first position (after an
    optional `!`/`^`) is a literal MEMBER is honoured -- so `tool-[`, `[]` and `[!]` are
    ordinary command names, not patterns (codex, three rounds).

    EXTGLOB is reported separately rather than refused by a blanket paren test, because a
    paren INSIDE a bracket expression is an ordinary member: `no-match-[()]` is a plain
    glob, and rejecting every parenthesis skipped it.
    """
    # A LINE CONTINUATION is removed by the shell before it parses anything, so `@\<nl>(x)`
    # is the single word `@(x)` and the operator does introduce an extglob (codex, #553).
    word = word.replace(chr(92) + chr(10), "")
    q = ""
    i, n = 0, len(word)
    expands = extglob = False
    esc_at = -1                           # index of the most recently ESCAPED character
    # The last UNQUOTED `]`, computed once: an unmatched `[` otherwise rescans the whole
    # remaining word for a closer that is not there, which is quadratic on a run of them.
    # Counting a QUOTED `]` reintroduced that, since the inner scan correctly refuses it
    # (codex, #553, twice).
    last_close, _lq, _k = -1, "", 0
    while _k < n:
        _c = word[_k]
        if _lq:
            if _c == chr(92) and _lq == _DQ:
                _k += 1
            elif _c == _lq:
                _lq = ""
        elif _c == chr(92):
            _k += 1
        elif _c in (_SQ, _DQ):
            _lq = _c
        elif _c == "]":
            last_close = _k
        _k += 1
    while i < n:
        ch = word[i]
        if q:
            if ch == chr(92) and q == _DQ:
                i += 1
            elif ch == q:
                q = ""
            i += 1
            continue
        if ch == chr(92):
            i += 2                        # escaped: literal, never a pattern
            esc_at = i - 1                # ...and the operator it escaped cannot INTRODUCE
            continue                      # one either: `\@(x)` is a literal name (codex)
        if ch in (_SQ, _DQ):
            q = ch
            i += 1
            continue
        if ch == "[":
            if i > last_close:            # no `]` remains: this one is literal
                i += 1
                continue
            j = i + 1
            if j < n and word[j] in "!^":
                j += 1
            if j < n and word[j] == "]":  # a `]` here is a literal MEMBER
                j += 1
            # QUOTE-AWARE: a quoted `]` does not close the expression, so `[']'` is the
            # literal command name `[]` rather than a glob (codex, #553).
            bq = ""
            while j < n:
                cj = word[j]
                if bq:
                    if cj == chr(92) and bq == _DQ:
                        j += 1
                    elif cj == bq:
                        bq = ""
                elif cj == chr(92):
                    j += 1
                elif cj in (_SQ, _DQ):
                    bq = cj
                elif cj == "]":
                    break
                j += 1
            if j < n:                     # closed: a real bracket expression
                expands = True
                i = j + 1
                continue
            i += 1                        # unmatched `[`: literal
            continue
        if ch in "*?":
            expands = True
        elif ch == "(" and i and word[i - 1] in "@+*?!" and i - 1 != esc_at:
            extglob = True
        i += 1
    return expands, extglob


def _raw_command_word(segtext, cw, nth=0):
    """`cw` as the segment SPELLS it, or None when that cannot be established.

    The walk below works on tokens, which have lost their quoting; this recovers the
    original spelling by scanning the text for the first word in COMMAND position that
    dequotes to `cw`. Words are cut on operators as well as whitespace, and a redirect's
    operand is skipped, because both otherwise mislead: an attached `>` hides the command
    word inside a longer string, and a here-string operand can spell it first. When no
    word qualifies, the caller does nothing -- a MISS rather than a guess, which is the
    direction this classifier accepts.
    """
    q = ""
    i, n, start = 0, len(segtext), None
    hits = []
    after_redirect = False

    def _emit(word, is_redirect):
        # A redirect's OPERAND is not a command word. `<<< 'no-match-*' no-match-* rm`
        # spells the same word twice, and taking the first match read the here-string
        # operand's quoting as the command word's (codex, #553).
        nonlocal after_redirect
        if (word and not after_redirect and not is_redirect
                and cw in (word, _dequote_word(word))):
            hits.append(word)
        after_redirect = is_redirect

    while i <= n:
        ch = segtext[i] if i < n else " "
        if q:
            if ch == chr(92) and q == _DQ:
                i += 1
            elif ch == q:
                q = ""
        elif ch == chr(92):
            if start is None:
                start = i                 # `\ano-match-*` starts HERE, not after the
            i += 1                        # escape (codex, #553)
        elif ch in (_SQ, _DQ):
            q = ch
            if start is None:
                start = i
        elif ch.isspace() or ch in "<>":
            # Operators END a word as surely as whitespace does, or an ATTACHED redirect
            # (`no-match-*>/dev/null rm`) hides the command word inside a longer string
            # and it is never located at all (codex, #553).
            if start is not None:
                _emit(segtext[start:i], False)
                start = None
            if ch in "<>":
                # The OPERATOR is delimited by _REDIR_RE, not by a run of characters that
                # look like one: `>123` is a redirect to a file named `123`, and eating
                # the digits made the next word look like the target, so the command word
                # behind it was skipped (codex, #553). `2>&1` and `>&-` carry their
                # target INSIDE the operator for the same reason.
                _m = _REDIR_RE.match(segtext[i:])
                i += _m.end() if _m else 1
                # The next word is the TARGET either way -- attached (`>123`, and the
                # `1` of `2>&1` once _REDIR_RE has taken `>&`) or separated
                # (`> /dev/null`). Distinguishing them let an attached operand be read as
                # an ordinary word, where a repeated spelling then misaligned the
                # command-word lookup (codex, #553).
                after_redirect = True
                continue
        elif start is None:
            start = i
        i += 1
    # The Nth occurrence, not always the first: a pattern may appear again as an operand
    # (`no-match-* rm no-match-* -rf src`), and the walk may also consume one occurrence
    # per turn, where the next turn's command word is a DIFFERENTLY QUOTED spelling of
    # the same token (`no-match-* 'no-match-*' rm`). Reusing hits[0] then read the
    # second, quoted word as expandable (codex, #553).
    return hits[nth] if nth < len(hits) else None


# How many leading patterns the nullglob walk will step over. Only reached by a command
# that opens with a long run of them; real ones open with one. Reaching it FAILS CLOSED:
# a cap that simply stopped left the ninth pattern reading as the command word, which was
# the bypass all over again (codex, #553).
_MAX_VANISHING_WORDS = 8


# The only things bash allows in FRONT of a redirect operator: an explicit fd number, or
# the `{name}` of a varredir.
_REDIR_FD_PREFIX_RE = re.compile(r"[0-9]+|[{][A-Za-z_][A-Za-z0-9_]*[}]")


def _raw_pieces(segtext):
    """`segtext` as a stream of ("word"|"redir", text), each keeping its spelling.

    Word-at-a-time scanning was wrong twice over. Quoted whitespace (`X='a b' cmd`) splits
    one word into two, and a redirect need not align with word boundaries at all: it can
    be attached in front (`env>/dev/null cmd`), have its target attached or separated, and
    a single whitespace-delimited word can carry SEVERAL (`</dev/null< /dev/null cmd`).
    Emitting operators as their own pieces settles all of it in one pass (codex, #553).
    """
    pieces, cur, q, i, n, closers = [], [], "", 0, len(segtext), []
    # A LINE CONTINUATION is removed by the shell before it parses anything.
    segtext = segtext.replace(chr(92) + chr(10), "")
    n = len(segtext)

    def flush():
        if cur:
            pieces.append(("word", "".join(cur)))
            del cur[:]

    while i < n:
        ch = segtext[i]
        if q:
            cur.append(ch)
            if ch == chr(92) and q in (_DQ, chr(96)) and i + 1 < n:
                i += 1
                cur.append(segtext[i])
            elif ch == q:
                q = ""
        elif ch == chr(92) and i + 1 < n:
            cur.append(ch)
            i += 1
            cur.append(segtext[i])
        elif ch in (_SQ, _DQ, chr(96)):
            q = ch
            cur.append(ch)
        elif i + 1 < n and ((segtext[i + 1] == "(" and ch in "<>")
                            or (ch == "$" and segtext[i + 1] in "{("
                                and _dollar_run_is_even(cur))):
            # PROCESS substitution is a WORD, not a redirect: `X=<(echo x) cmd` passes a
            # /dev/fd path, and reading its `<` as a redirect operator skipped into the
            # body and lost the command word behind it (codex, #553).
            # A SUBSTITUTION is one word however much whitespace it contains: bash
            # keeps `X=${Y:-a b}` whole, and splitting it slid the command word. The
            # expected closer is STACKED rather than counted, because `)` is an ordinary
            # character inside `${...}` and letting either bracket close either form
            # ended the word early (codex, #553, twice).
            i += 1
            closers.append("}" if segtext[i] == "{" else ")")
            cur.append(ch)
            cur.append(segtext[i])
        elif closers and ch == closers[-1]:
            closers.pop()
            cur.append(ch)
        elif closers:
            cur.append(ch)
        elif ch.isspace():
            flush()
        elif ch in "<>" or (ch == "&" and i + 1 < n and segtext[i + 1] == ">"):
            # An fd number or `{name}` already in the buffer belongs to the OPERATOR.
            # `&>` takes NO fd or `{var}` prefix, so a pending word in front of it is an
            # ordinary word: bash runs `2&>/dev/null cmd` with `2` as the command.
            pending = "".join(cur)
            if ch != "&" and pending and _REDIR_FD_PREFIX_RE.fullmatch(pending):
                del cur[:]
            else:
                pending = ""
                flush()
            if ch == "&":                 # `&>` and `&>>` redirect BOTH streams
                op = "&>>" if segtext[i:i + 3] == "&>>" else "&>"
            else:
                m = _REDIR_RE.match(segtext[i:])
                op = m.group(0) if m else ch
            pieces.append(("redir", pending + op))
            i += len(op) - 1
        else:
            cur.append(ch)
        i += 1
    flush()
    return pieces


def _cmd_pos_index(pieces):
    """(index of the piece in COMMAND position or None, whether a WRAPPER was passed).

    Assignments, redirections with their targets, and wrapper flags are stepped over
    exactly as _effective_command_word steps over their tokens. The wrapper flag is
    reported because a wrapper flag can take an OPERAND, and settling which word is then
    the command needs the per-flag arity table this module refuses to carry -- so the
    caller falls back to the conservative all-word scan instead (codex, #553).
    """
    skip_next = wrapped = False
    for idx, (kind, text) in enumerate(pieces):
        if kind == "redir":
            skip_next = True          # the target is the next word either way
            continue
        if skip_next:
            skip_next = False
            continue
        if _ASSIGN_RE.match(text):
            continue
        # A flag belongs to a WRAPPER. With none seen yet the leading `-` is part of the
        # program's own name, and skipping it walked past `-@(no-match) rm` (codex, #553).
        if wrapped and text.startswith("-"):
            continue
        b = _basename(_dequote_word(text))
        if b in _WRAPPERS or b in _RESERVED or b in _CMD_PREFIX_WORDS:
            wrapped = True
            continue
        return idx, wrapped
    return None, wrapped


def _extglob_in_command_position(segtext):
    """True iff an EXTGLOB can end up in command position in `segtext`.

    The walk matters because a plain glob in front of it may VANISH under nullglob and
    promote it, and the token stream cannot see that: shlex splits `@(a|b)` apart and its
    alternation bar is indistinguishable from a pipe (codex, #553).
    """
    pieces = _raw_pieces(segtext)
    for _ in range(_MAX_VANISHING_WORDS):
        idx, wrapped = _cmd_pos_index(pieces)
        # A vanished glob can promote a WRAPPER into command position, and from there the
        # command word is not recoverable without per-flag arity -- so every remaining
        # word is scanned, as the token-level wrapped regime does (codex, #553).
        if wrapped:
            return any(_glob_kind(t)[1] for k, t in pieces if k == "word")
        if idx is None:
            return False
        expands, extglob = _glob_kind(pieces[idx][1])
        if extglob:
            return True
        if not expands:
            return False
        pieces = pieces[idx + 1:]     # it vanished: the next word is the command
    return True                       # still expanding at the cap -> fail CLOSED


def _segment_is_mod(toks, depth=0, segtext=None):
    """True iff this simple command RUNS a file-modifying verb.

    `segtext` is the segment as written, which the nullglob rule needs because quoting is
    the one thing tokenization has thrown away by the time it runs.
    """
    names = [_basename(t) for t in toks]
    cw = _effective_command_word(toks)
    # `find` is deliberately NOT a conservative trigger: forcing the all-token scan for
    # it made read-only `find . -name rm` and `find . -exec echo rm {} +` classify as
    # writes. It gets its own block below.
    wrapped = _starts_with_wrapper(toks) or _first_word(toks) in _OPAQUE_INTRO
    # An EXTGLOB is judged on the SEGMENT TEXT, because the alternation bar inside
    # `@(a|b)` tokenizes as a pipe and the construct never reaches _unresolved_word whole.
    # It is unreadable either way: enabled it may match anything, and under nullglob it
    # may vanish and promote the next word. _glob_kind is asked rather than a regex so
    # that quoting still decides -- `echo '@(a|b)'` names a literal (codex, #553).
    if segtext is not None:
        # The WRAPPED regime scans every word for the same reason it does at token level:
        # `sudo -u root @(r)m -rf src` peels to `root`, and settling which word is the
        # command would need the per-flag arity table this module refuses to carry.
        # Asked of the RAW pieces alone, never of the token-derived `wrapped`: tokens
        # split a parameter expansion, so `X=${Y:-a env b} ls ...` exposes an `env` that
        # is expansion TEXT, and reading the all-word scan off THAT made an extglob
        # ARGUMENT decide the verdict. _extglob_in_command_position meets any real
        # wrapper itself and widens on its own (codex, #553).
        #
        # That segment still fails closed, one layer down: the same spurious `env` puts
        # _runs_mod_verb in its wrapped regime, where the expansion's own fragments read
        # as unresolved. Narrowing THAT is the precision trade this module refuses; the
        # cost is asserted in tests/test-impl-gate-scope-553.sh, not waived here.
        if _extglob_in_command_position(segtext):
            return True
    # Both regimes live in _runs_mod_verb; this used to re-implement them inline and the
    # copies drifted. _payload_is_mod calls the same function, so a find -exec payload and
    # a top-level command are judged identically.
    if _runs_mod_verb(toks):
        return True
    # NULLGLOB: a pattern matching nothing DISAPPEARS and the next word becomes the
    # command, so `no-match-* rm -rf src` runs rm while the pattern itself names no verb.
    # The promoted remainder is CLASSIFIED rather than scanned for verb NAMES -- a name
    # scan would read `no-match-* grep rm file` as a write, which is the #519
    # false-positive class -- so a verb one layer deeper (`no-match-* sh -c "rm x"`) is
    # caught and a read stays a read.
    #
    # REPEATED, because patterns vanish one after another: `no-a-* no-b-* rm -rf src`
    # promotes rm only once both are gone. Bounded, and the bound only truncates a
    # command that opens with a long run of patterns.
    #
    # An EXTGLOB never reaches this walk: it is judged EARLIER, on the segment text, and
    # refused outright. Deciding what one PROMOTES needs adjacency and quoting that
    # tokenization has discarded, and every formulation that tried FALSE-BLOCKED a read
    # (`@(no-match) echo rm -rf src` promotes echo). Refusing it instead costs that same
    # over-block and closes the spelling that was the ADR 0006 residual at origin/main --
    # see _extglob_in_command_position. A pattern behind a wrapper FLAG stays residual:
    # that one needs the per-flag arity table this module refuses to carry.
    #
    # BRACKETS are not refused: `no-match-[0-9]` is an ordinary pattern, and the shape
    # that made brackets look dangerous -- `[ -f x ] rm -rf src`, where `[` is a literal
    # test command -- never reaches here, because _effective_command_word returns None
    # for a test opener.
    #
    # A pattern that MATCHES does not vanish, and nothing here can know which happens --
    # that is a question about the filesystem at run time. Reading it as vanishing is the
    # fail-CLOSED choice, and its cost is an over-block on a command whose first word is
    # a bare glob followed by a verb.
    #
    # ACCEPTED OVER-BLOCK, and it is one shape wearing three spellings:
    # _effective_command_word steps over flags and reserved words, so a program NAMED
    # like one lets this resolve past it to the pattern behind. `-n no-match-* rm`, a
    # quoted `'if' no-match-* rm` and a `/bin/if no-match-* rm` path all block. Contrived
    # program names against a real promotion -- the direction this module takes
    # everywhere -- and pinned in the suite so the cost is visible.
    _promoted, _turns, _seen_cw = toks, 0, {}
    while True:
        _glob_cw = _effective_command_word(_promoted, raw=True)
        if not _glob_cw:
            break                         # a real command word: nothing left to promote
        # The WORD's own spelling decides, not the segment's: a quoted command word with
        # an unrelated glob later in the line (`'no-match-*' *.txt rm`) is still a literal
        # program name (codex, #553). Unlocatable spelling -> do nothing.
        _nth = _seen_cw.get(_glob_cw, 0)
        _seen_cw[_glob_cw] = _nth + 1
        _raw_cw = (_raw_command_word(segtext, _glob_cw, _nth) if segtext is not None
                   else _glob_cw)
        if _raw_cw is None:
            break
        _expands, _extglob = _glob_kind(_raw_cw)
        # An EXTGLOB word vanishes under nullglob exactly as a plain glob does
        # (`shopt -s extglob nullglob; ?(no-match) rm -rf src` runs rm), so it promotes
        # too. Stopping the walk on it was a hole, not caution (codex, #553).
        if not (_expands or _extglob):
            break
        if _turns >= _MAX_VANISHING_WORDS:
            return True                   # a pattern STILL in command position at the
        # The command word's own POSITION, not the first token that happens to equal it:
        # a here-string operand can carry the same spelling, and slicing there left the
        # real glob in command position (codex, #553).
        _cut = _effective_command_word(_promoted, want_index=True)
        _promoted = _promoted[_cut + 1:]                        # cap: fail CLOSED
        _turns += 1
        if _promoted and (_payload_is_mod(_promoted, depth)
                          or _find_mutates(_promoted, depth)):
            return True
    # `function NAME { body }`: the NAME is data, the BODY is code (it executes when the
    # name is called later). Judged by command word so `function f { echo rm; }` -- which
    # only prints the word -- stays allowed.
    if _first_word(toks) == "function":
        # `toks[2:]` assumed `function` sits at toks[0] and the NAME follows it
        # immediately at toks[1] -- but _first_word tolerates a preamble (leading
        # redirections, assignments, flags, reserved words), so a segment like
        # `if true; then function mv { echo harmless; }; fi` puts `function` deeper
        # in the token list. Slicing from a fixed index then started ON the NAME
        # instead of past it, scanning the name itself as code. Locate the real
        # index instead of assuming position 0.
        fn_idx = _first_word_index(toks)
        after_name = (toks[fn_idx + 2:]
                      if fn_idx is not None and len(toks) > fn_idx + 2 else [])
        if after_name and _payload_is_mod(after_name, depth):
            return True
    # find runs its own commands: -delete writes by itself, -exec/-execdir/-ok take a
    # command. The payload goes through _runs_mod_verb so a WRAPPED payload
    # (`-exec sudo -u root rm {} ;`) is caught and a DATA operand (`-exec echo rm {} +`)
    # is not.
    if _find_mutates(toks, depth, cw, names, wrapped):
        return True
    # sed modifies only in-place, and the -i must come AFTER the sed token: in
    # `grep -i sed notes.txt` the -i belongs to grep and sed is its search string.
    # Anchored on command position so `echo sed -i` is not a write.
    if cw == "sed" or (wrapped and "sed" in names):
        return _sed_inplace(toks)
    return False


def _ansi_c_differs(cmd):
    # Where the first reading's `$`-strip and _requote_ansi_c disagree: an escaped `'`
    # inside `$'...'` (#1043), or an escaped `$` before a quote (#1048). The second reading
    # also keeps a quoted `$` (#1051), so a program nested in quotes is read right -- when
    # this fires. Its spellings are matched as a quoting layer escapes them too; see below.
    # KEEP IN STEP WITH marker_check._ansi_c_differs.
    # ...and as the normalizer JOINS a line continuation, in its order: CR and CRLF become
    # LF first, so `"\$\<CR>"` runs as `"\$"` too, while its raw text spells neither (review).
    _joined = cmd.replace("\r\n", "\n").replace("\r", "\n").replace(chr(92) + "\n", "")
    # Not the spellings themselves, though: an outer layer can split them across adjacent
    # quoted fragments -- `'echo "''\''$"'` hands bash `echo "\$"` -- so neither regex
    # matched while the program bash ran was #1048's (design review, iteration 3). Wherever
    # the program puts a `$` before a quote, the raw text still has one, after only the
    # backslashes or closing quote a layer adds; and the strip can only misread where a
    # backslash escapes something. So any such `$`, with any backslash, fires.
    for text in (cmd, _joined):
        if _DOLLAR_QUOTE_RE.search(text) is not None and chr(92) in text:
            return True
    return False


# A `$` before a quote, also as a quoting layer ESCAPES it: inside a double-quoted
# `bash -c "..."` the program's `\$"` is typed `\\$\"`, which the plain substring test did
# not see, so the second reading never ran and the program hid its payload (#1051 fuzz).
# Backslashes BETWEEN the `$` and the quote are what each layer adds; more only widens.
_DOLLAR_QUOTE_RE = re.compile(r"\$\\*" + "[\"']")


# A `#` at a WORD START. Never `${v#x}` or `$#`.
_WORD_HASH_RE = re.compile(r"(?:^|[\s;&|()<>`])#")


def _comment_cont_copy(c):
    """c with the line-ending backslash of every line that holds a word-start `#` replaced by
    a space, or None when there is none. Line by line, so linear: an unanchored regex retried
    `#[^\\n]*` at every `#` on a line without a continuation, quadratic on `# ` padding."""
    lines = c.split("\n")
    hit = False
    for k in range(len(lines) - 1):
        if lines[k].endswith("\\") and _WORD_HASH_RE.search(lines[k]):
            lines[k] = lines[k][:-1] + " "
            hit = True
    return "\n".join(lines) if hit else None


def _lex_bodies(cmd, seen):
    """(bodies, ok): substitution bodies shell_lex finds in cmd that `seen` lacks (#1085).

    _command_substitutions ends a body at a `)` bash never reads as a closer -- inside `${ }`,
    a comment, a heredoc body or `$'…'` -- and so never reads what follows. shell_lex models
    those. Where a `#…\\<nl>` line is present, it also reads a copy with that backslash
    replaced: the plain run joins the line (right if the `#` is text), the copy ends the
    comment at the newline (right if it is a comment, as bash ends it). A regex cannot tell
    which; one of the two is always right. ok is False when EITHER run gave up. CR is left
    a word character, as bash reads it."""
    c = cmd
    hit = _lex_memo.get(c)
    if hit is None:
        out, ok = shell_lex._subst_bodies(c)
        copy = _comment_cont_copy(c)
        if copy is not None:
            more, ok_copy = shell_lex._subst_bodies(copy)
            out, ok = out + more, ok and ok_copy
        hit = _lex_memo[c] = (out, ok)
    out, ok = hit
    known, res = set(seen), []
    for body in out:
        if body not in known:
            known.add(body)
            res.append(body)
    return res, ok


def is_file_mod(cmd, _depth=0, _program=False):
    """Does this Bash command explicitly modify files? See _is_file_mod.

    A command with an escaped `'` inside `$'...'`, or an escaped `$` before a quote, is
    read twice -- see _ansi_c_reading and _ansi_c_differs."""
    # shell_lex reads as bash does while this runs (`<( )` bodies, `$'…'` heredoc delimiters,
    # continuations in a heredoc word) and as on main otherwise (marker_check). Held for the
    # whole call, so every lexer scan in every reading agrees (#1085, Deviation 11).
    prev, shell_lex._cmdword_on[0] = shell_lex._cmdword_on[0], True
    if _depth == 0:
        _lex_memo.clear()
        _verdict_memo.clear()
        # No newline and no `$` (so no `$'\n'`) anywhere: no program at any depth holds a
        # heredoc body or a `\<nl>` for the base reading to break (#1093 1b).
        _root_flat[0] = chr(10) not in cmd and "$" not in cmd
        # Does the base reading's _normalize respell a program in this root? Each of its
        # rewrites but two can make a program read differently from bash's text: a CR read as
        # a newline; a comment (`#`) defused, then extended by the newline -> ` ; ` rewrite;
        # every `$'`/`$"` losing its `$` and `${IFS}` turned to a space (both need a `$`); a
        # function header `name()` dropped (needs empty parens). With any of them, the base
        # reading is not as written (#1093 1b). The two left: newline -> ` ; ` alone (a body
        # or comment is what it breaks -- clause 3's `<` and `#` tests) and `\<nl>` deletion
        # (an over-block, K11).
        _root_lexed[0] = "$" in cmd or "#" in cmd or chr(13) in cmd or _func_header(cmd)
        del _stdin_used[:]
        shell_lex._body_unread[0] = shell_lex._split_term[0] = False
        _byte_esc[0] = _byte_shape[0] = False
    # #1093: the heredoc-free pass descends into the same nested texts as the first pass.
    # One verdict per (text, depth, reading) per top-level call keeps it linear.
    key = (cmd, _depth, _lex_reading[0], _ansi_c_reading[0], _program, _derived[0])
    try:                         # the lookup inside, so the finally always restores the switch
        esc, shape = _byte_marks(cmd)
        _byte_esc[0], _byte_shape[0] = _byte_esc[0] or esc, _byte_shape[0] or shape
        hit = _verdict_memo.get(key) if _depth else None
        # A hit spends what the first reading spent: the budgets bound how much text a
        # command makes the gate read, and 25 copies of one body are 25 reads on main. A
        # hit that would run a budget out is evaluated instead, so the budget sites decide
        # what exhaustion means, as on main (an exhausted _psub_budget scans, not blocks).
        # The _stdin_memo misses the first reading paid are not in the recorded cost: main
        # re-reads those stages free from that memo, so a hit pays only for ones not there.
        # The record holds every stage the reading used, hits too: the heredoc-free pass
        # drops the entries it made, so one present then may be gone at the hit (PR #1115).
        if hit:
            stdin = {s: v for s, v in hit[2].items() if s not in _stdin_memo}
            cost = list(hit[1])
            cost[0] += sum(len(s.split()) for s in stdin)
        if hit and all(b[0] >= d for b, d in zip(_BUDGETS, cost)):
            for b, d in zip(_BUDGETS, cost):
                b[0] -= d
            _stdin_memo.update(stdin)
            _stdin_used.extend(hit[2])
            return hit[0]
        before, memo, n0 = [b[0] for b in _BUDGETS], set(_stdin_memo), len(_stdin_used)
        r = _is_file_mod_readings(cmd, _depth, _program)
        if _depth:
            stdin = {s: _stdin_memo[s] for s in _stdin_used[n0:] if s in _stdin_memo}
            cost = [x - b[0] for x, b in zip(before, _BUDGETS)]
            cost[0] -= sum(len(s.split()) for s in stdin if s not in memo)
            _verdict_memo[key] = (r, cost, stdin)
            return r
        # Two heredoc bodies bash ends where every reader here does not (#1093 part 2): the
        # readers keep main's ends, and the command blocks instead -- so no reader ever acts on
        # an end it was not built for, and the signal can only add a block.
        return (r or shell_lex._body_unread[0] or shell_lex._split_term[0]
                or (_byte_esc[0] and _byte_shape[0]))
    finally:
        shell_lex._cmdword_on[0] = prev


def _func_header(cmd):
    # Could the base reading's header strip (_FUNC_DEF_RE, in _normalize) drop a `name()` from
    # cmd? Searched on cmd with its continuations joined and its newlines read as ` ; `, as
    # _normalize sees it, and on the keyword-led backtick copy it also cuts from (#1093 1b).
    t = cmd.replace(chr(92) + chr(10), "").replace(chr(10), " ; ")
    return _FUNC_DEF_RE.search(t) is not None or _FUNC_DEF_RE.search(_BACKTICK_KW_RE.sub(";", t)) is not None


_verdict_memo = {}
# True while a DERIVED text is classified -- _ansi_c's respelling, or a body only
# _command_substitutions found -- so no program inside it counts as written (#1093 1b).
_derived = [False]
_root_flat = [False]
_root_lexed = [False]


def _derived_mod(text, depth):
    prev, _derived[0] = _derived[0], True
    try:
        return is_file_mod(text, depth)
    finally:
        _derived[0] = prev


_BUDGETS = (_scan_budget, _psub_budget, _case_budget)


def _heredoc_shaped(cmd):
    # KEEP IN STEP WITH the inline copy in pre-implementation-gate.sh (missing-helper arm).
    # Could cmd hold a heredoc? Every one needs two `<` and a newline, however quoted:
    # `<""<` is `<<` to bash once quotes are removed (#1093, plan Deviation 1).
    return "<<" in cmd or (chr(10) in cmd and cmd.count("<") >= 2)


# A `$'…'` escape for a byte >= 0x80: bash emits that BYTE, so `$'E\xc3\xa9'` is `Eé`, while
# the decoders here map each escape to its own code point (`EÃ©`). Octal is masked to eight
# bits, so `\2nn`, `\3nn`, `\6nn` and `\7nn` are bytes >= 0x80 too (`\703\651` is `é`). A
# braced `\x{HH}` (bash 5.3) is decoded by nothing here, whatever its value (`$'\x{45}OF'` is
# `EOF`). With a heredoc shape beside one, a delimiter or terminator line may be read
# differently from bash (#1093 part 2).
_HIGH_ESC_RE = re.compile(r"\\(?:x\{|x[89A-Fa-f][0-9A-Fa-f]|[2367][0-7]{2})")


# Seen in any text classified during one top-level call, at any depth: a `$'` with such an
# escape, and a heredoc shape. Either may appear only once an outer level is decoded
# (`$'\x5cxff'` is `\xff` one level down; `$'\x3c\x3c'` is `<<`), so each is looked for in
# every text and the two are combined at depth 0 (#1093 part 2b).
_byte_esc = [False]
_byte_shape = [False]


def _byte_marks(cmd):
    # (a `$'` with a high-byte escape, a heredoc shape) in cmd as bash tokenizes it.
    # The escape is looked for anywhere in t, not only inside a `$'…'`: `echo $'ok'` beside a
    # literal `\xff` in a quoted body blocks too. A stated over-block, pinned by K34.
    t = cmd.replace(chr(92) + chr(10), "")   # bash removes each `\<nl>` before it tokenizes
    return "$" + _SQ in t and _HIGH_ESC_RE.search(t) is not None, _heredoc_shaped(t)


def _is_file_mod_readings(cmd, _depth=0, _program=False):
    # The readings is_file_mod ORs, with shell_lex._cmdword_on already on.
    if _is_file_mod(cmd, _depth, _program):
        return True
    if _depth or _ansi_c_reading[0] or _lex_reading[0]:
        return False
    if _ansi_c_differs(cmd):
        _ansi_c_reading[0] = True
        try:
            if _is_file_mod(cmd):
                return True
        finally:
            _ansi_c_reading[0] = False
    # The third reading (#1085). Every narrower trigger was beaten by a spelling that hides
    # its text from the top level -- `$''{`, `\x23`, `"eval \$""'…'"`, `$\<nl>'` -- because
    # the program is reached only at depth >= 1, where no reading starts. None hides the `$`:
    # only `$'…'` makes a `#` or newline out of an escape, and it starts from a `$` as written.
    if "#" not in cmd and "$" not in cmd:
        if not _heredoc_shaped(cmd):
            return False
        # #1093: here only for the programs the command hands a shell, read as written (the
        # base reading turns their newlines into ` ; `). Its top-level heredoc bodies are data,
        # and this reading would read them as commands, so it reads the text without them.
        hf = _heredoc_free(cmd)
        cmd = hf if hf is not None else cmd
    if len(cmd) > _LEX_READING_MAX:
        # Over the cap the third reading does not run and the command blocks. The reading
        # roughly doubles cmdword's time on long commands, and a hook past its 5 s deadline
        # writes no decision, which the harness reads as ALLOW; blocking is fail-closed.
        return True
    _lex_reading[0] = _ansi_c_reading[0] = True
    try:
        return _is_file_mod(cmd)
    finally:
        _lex_reading[0] = _ansi_c_reading[0] = False


def _confirmed_bodies(cmd):
    # The bodies shell_lex found in cmd, plus each one's backtick spelling with a backslash
    # layer dropped (_command_substitutions' `bare`, #1063): bash parses that one, so it is
    # as written too. A body outside this set may be cut short, so it is derived (#1093 1b).
    # Compared with every `\<nl>` removed (_unjoined): shell_lex reads joined text and
    # _command_substitutions the text as written, so one body differs by its continuations.
    out = set()
    for b in _lex_memo.get(cmd, ((), False))[0]:
        for v in (b, re.sub(r"\\([$`\\])", r"\1", b), re.sub(r"\\([$`\\" + _DQ + "])", r"\1", b)):
            out.add(_unjoined(v))
    return out


def _unjoined(text):
    return text.replace(chr(92) + chr(10), "")


def _lexed_heredoc(cmd):
    # Does shell_lex find a heredoc operator in cmd? `_heredoc_shaped` is only a cheap
    # superset: two input redirects on two lines hold no body (#1093 1b).
    spans = []
    shell_lex._subst_bodies(cmd, spans)
    return len(spans) > 1


def _heredoc_free(cmd):
    """cmd with every top-level heredoc operator, word and body cut out, or None when there is
    none or shell_lex cannot read it (#1093). The tokenizer reads a body as commands, so an
    apostrophe in one paired with a later quote and hid every command between them. The
    substitutions an unquoted body runs are not lost: _lex_bodies returns them from the
    original text."""
    spans = []
    _bodies, ok = shell_lex._subst_bodies(cmd, spans)
    if not ok or len(spans) < 2:
        return None
    s, parts, k = spans[0], [], 0
    for a, b in spans[1:]:
        parts.append(s[k:a])
        k = b
    parts.append(s[k:])
    return "".join(parts)


def _heredoc_frees(cmd):
    """The distinct heredoc-free texts that differ from cmd: of cmd itself and, where a
    `#…\\<nl>` line is present, of the copy that ends that comment at the newline. Both,
    as _lex_bodies reads both: a regex cannot tell a comment from text, and one of the two
    is always the one bash runs (#1093). Where a `((` is present, each is also cut under the
    span reading of arithmetic (#1113): the counter takes `((true);` as arithmetic it never
    leaves and a `))` inside `$(( ( (1)) << 2 ))` as its end. Additive, like the copy."""
    out = []
    for c in (cmd, _comment_cont_copy(cmd)):
        # Unjoined: the lexer reads the joined text, where `(\<nl>(` is `((`.
        for span in (False, True) if c is not None and "((" in _unjoined(c) else (False,):
            prev, shell_lex._arith_span[0] = shell_lex._arith_span[0], span
            try:
                hf = _heredoc_free(c) if c is not None else None
            finally:
                shell_lex._arith_span[0] = prev
            if hf is not None and hf != cmd and hf not in out:
                out.append(hf)
    return out


def _redirect_view(cmd):
    """The command as the gate's raw redirect check should read its quotes (#1101).

    The check strips `'…'` with a regex before it looks for `>`. A regex cannot tell a quote
    from an apostrophe inside double quotes, an escaped one or one in a comment, and it
    deletes a quoted TARGET with its quotes. So `echo x > 'src/f'` left a `>` with nothing
    after it, and `echo "a'b"; echo x > src/f; echo "c'd"` or `# it's`, newline,
    `echo x > src/f`, newline, `echo 'y'` paired two apostrophes across the redirect.

    This view turns what bash reads as single-quoted (`'…'`, `$'…'`) into `_`, so a quoted
    `>` is gone while a quoted target is still a target; turns every apostrophe bash reads as
    data (escaped, or in double quotes) into `_` too, so the regex has nothing left to pair;
    and blanks comments. A WORD whose unquoted value is `/dev/null` or empty loses its quotes
    instead, so `> '/dev/null'` keeps its exemption and `> ''` stays the no-target error bash
    gives it; a part-by-part rule let `> '&1'` or `> ' /dev/null'` read as exempt. A `$(…)`,
    `<(…)` or `>(…)` ends where the gate's lexer says (shell_lex._subst_body_end), not at the
    first unmatched `)`, which a `case` pattern supplies (#1101, #1260); the text after one is
    mid-word, so a `[[` there tests nothing. Everything else stays in place.
    The gate checks this IN ADDITION to the raw text, so it can only add a block; where it is
    unsure it leaves the rest as written: after an unclosed quote, or a `$(` in double quotes the
    lexer cannot end (one outside them counts parens: _redirect_view_sub).
    """
    out, stack, ends, word = list(cmd), [["cmd", 0]], [], True
    i, n, plain_to = 0, len(cmd), -1
    # See _redirect_view_sub: double quotes' characters and calls, the rest's characters, a miss.
    budget = [_VIEW_LEX_MAX * n, 4096, _VIEW_SUB_MAX * n + _VIEW_LEX_FLOOR, False]
    case_at, suspect = -1, False          # the last unquoted `case` word's end; see the counted end
    groups, last = [], ""                 # open top-level `(`: True for an extglob's (#1329); last word
    wstart = 0                            # where the current word began, quotes read as bash does
    kw0, cmdpos = 0, True                 # the same, never moved by a mask; at a command word?
    redir_at = -2                         # index of the last unescaped redirect `<` or `>`
    while i < n:
        if ends and i == ends[-1]:        # the lexer's end of a `$(`, `<(` or `>(`
            while stack.pop() != ["sub", i, "end"]:
                pass
            ends.pop()
            # Mid-word: `cat $(true)[[ x > f` and `cat <(true)[[ x > f` test nothing (#1260).
            i, word, cmdpos = i + 1, False, False
            continue
        ch, top = cmd[i], stack[-1]
        kind = top[0]
        if kind == "arith" and top[1] is not None and i >= top[1]:
            stack.pop()                   # past the end the lexer found
            continue
        if kind == "arith" and top[1] is None and ch in "()[]":
            # No lexer end (a quoted operand): count, quote-aware, to its `))` or `]`.
            if ch in "([":
                top[2] += 1
            elif top[2]:
                top[2] -= 1
            elif cmd.startswith(top[3], i):
                stack.pop()
                i, word = i + len(top[3]), False
                continue
            i, word = i + 1, False
            continue
        if ch == chr(92):
            if cmd[i + 1:i + 2] in (_SQ, "<", ">"):
                out[i + 1] = "_"          # escaped: data, not a quote or a redirect (`"'\>x'"`)
            # bash drops a line continuation, keeping the boundary before it: `ok \<nl># x`
            if cmd[i + 1:i + 2] == chr(10) and redir_at == i - 1:
                redir_at = i + 1          # `>\<nl>|` is still one operator
            if cmd[i + 1:i + 2] == chr(10) and kw0 == i and word:   # at a boundary, not mid-word
                kw0 = i + 2               # `if \<nl>[[`; wstart stays, so _quoted_word drops the continuation
            i, word = i + 2, word and cmd[i + 1:i + 2] == chr(10)
            continue
        if kind == "dq":
            if ch == chr(34):
                stack.pop()
            elif ch == _SQ:
                out[i] = "_"              # literal inside double quotes: the regex must not pair it
            elif ch in "<>":
                out[i] = "_"              # data inside double quotes, never a redirect
            else:
                depth, j = len(stack), _redirect_view_open(cmd, i, stack, ends, budget)
                if j is None:
                    break                 # no end found: the rest stays as written
                if j:
                    i, word = j, len(stack) > depth and stack[-1][0] in ("sub", "bt")
                    if word:              # a command starts there; `$$` or `${` stays in the word
                        cmdpos, kw0 = True, j
                    continue
            i, word = i + 1, False
            continue
        if ch == "}" and kind == "param":
            stack.pop()
            i, word = i + 1, False
            continue
        if ch in "<>" and kind == "param" and not (top[1] and top[2]):
            # `${v:-<(echo x > f)}` runs its body, continued opener too; in double quotes a pattern's
            # does (`"${v#<(echo x > f)}"`) but a default's is text (`"${v:-<(x)}"`).
            p = i + 1
            while cmd.startswith(chr(92) + chr(10), p):
                p += 2
            if cmd.startswith("(", p):
                out[i] = "_"
                i, word, cmdpos, kw0 = _redirect_view_sub(cmd, p, stack, ends, budget, True), True, True, p + 1
                continue
        if ch in "<>" and kind in ("param", "cond", "arith"):
            out[i] = "_"                  # `${v#'>'}`, `[[ a > b ]]`, `(( 4 > 3 ))`: never a redirect
            i, word = i + 1, False
            continue
        if cmdpos and kw0 == i and kind in ("cmd", "sub", "bt") and cmd.startswith("((", i) \
                and shell_lex._arith_closes(cmd, i - 1):   # `(( 1 );` is no arithmetic: never masked
            stack.append(["arith", _plain_arith_end(cmd, i), 0, "))"])   # an arithmetic command
            i += 2
            continue
        if kind == "cond" and ch == ";":
            stack.pop()                   # no `;` inside [[ ]]: never mask past one
        if cmdpos and kw0 == i and kind in ("cmd", "sub", "bt") and cmd.startswith("[[", i) \
                and cmd[i + 2:i + 3] in (" ", "\t", chr(10), "("):
            stack.append(["cond"])        # a `[[ … ]]` command: its `<` and `>` compare strings
            i += 2
            continue
        if (word or cmd[i - 1] == ")") and kind == "cond" and cmd.startswith("]]", i) and cmd[i + 2:i + 3] in ("", " ", "\t", chr(10), ";", "&", "|", ")", "<", ">"):
            stack.pop()
            i, word = i + 2, False
            continue
        # A `'` inside `${…}` within double quotes is literal (shell_lex._param_span), as zsh
        # reads it; bash quotes with it, and the dq arm's `>` mask covers what that exposes.
        literal_sq = kind == "param" and top[1]
        if ch == "$" and cmd.startswith("$" + _SQ, i) and not literal_sq:
            j = shell_lex._ansi_c_span(cmd, i)
        elif ch == _SQ and not literal_sq:
            j = cmd.find(_SQ, i + 1)
            j = None if j < 0 else j + 1
        else:
            j = -1
        if literal_sq and ch == _SQ:
            out[i] = "_"
        if j is None:
            break                         # an unclosed quote: the rest stays as written
        if j >= 0:
            if i > plain_to:
                w0, w1, value = _quoted_word(cmd, i, min(wstart, i))
                dup = w0 >= 2 and cmd[w0 - 1] == "&" and cmd[w0 - 2] in "<>"   # `2>&1''`
                if value in ("", "/dev/null") or dup and value is not None and re.fullmatch(r"[0-9]*-?", value):
                    for k in range(w0, w1):
                        if cmd[k] in (_SQ, chr(34), "$") or cmd[k - 1:k + 1] == chr(92) + chr(10) \
                                or cmd[k:k + 2] == chr(92) + chr(10):
                            out[k] = ""   # bash removes the quotes and continuations; the path is left
                    i, word = max(w1, j), False
                    continue
                plain_to = w1             # one look per word, however many quoted parts
                out[w0:i] = "_" * (i - w0)   # `/dev/null'.log'`: no exempt prefix may remain
            out[i:j] = "_" * (j - i)
            i, word, wstart = j, False, max(wstart, j)   # masked up to j: never rescanned (linear)
            continue
        if ch == "#" and word and kind != "param":
            e = cmd.find(chr(10), i)
            e = n if e < 0 else e
            out[i:e] = " " * (e - i)
            i = e
            continue
        if ch == chr(96) and kind == "bt":
            stack.pop()
        elif ch == ")" and kind == "sub" and len(top) == 4:
            if top[1] == 0:               # a counted substitution's end (see _redirect_view_sub)
                stack.pop()
                cmdpos = False            # mid-word, as after a lexer end
                # Only a case pattern's `)` ends a counted body early, and its `case` word is in
                # that body: after one, the substitution's own `)` may follow (`suspect`).
                suspect = suspect or case_at > top[2]
            else:
                top[1] -= 1
        elif ch == "(" and kind == "sub" and len(top) == 4:
            top[1] += 1
        elif ch == "(" and redir_at == i - 1 and kind in ("cmd", "sub", "bt"):
            # `<(`, `>(`: a process substitution ends where the lexer says, as a `$(` does,
            # not at a case pattern's `)` (#1260).
            i, word, cmdpos, kw0 = _redirect_view_sub(cmd, i, stack, ends, budget, True), True, True, i + 1
            continue
        elif ch == chr(34) or (ch == "$" and cmd.startswith("$" + chr(34), i)):
            stack.append(["dq", 0])
            i += 1 if ch == chr(34) else 2
            word = False
            continue
        else:
            depth, j = len(stack), _redirect_view_open(cmd, i, stack, ends, budget, True)
            if j is None:
                break
            if j:
                i, word = j, len(stack) > depth and stack[-1][0] in ("sub", "bt")
                if word:
                    cmdpos, kw0 = True, j
                continue
        word = ch in " \t\n;&|(" and kind != "param"
        if ch in _WORD_BREAK:            # in `${…}` too: the scan below must start in this word
            if kw0 < i:
                last = _unjoined(cmd[kw0:i])   # this word, continuations joined: `i\<nl>f` is `if`
            if ch in "<>":
                cmdpos, redir_at = False, i   # `< [[ echo x > f`, `< if [[`: no keyword after a redirect
            elif ch == ")" and kind == "cmd":
                # A group's, a function's or a case pattern's `)`: a command follows. In a
                # substitution it may close an extglob instead (`<(echo @(a)[[ y > f)` writes), so
                # there it starts nothing (#1260). The substitution's own `)` never reaches here,
                # unless a counted end may have been a case pattern's (`suspect`): then it is mid-word.
                # An extglob's is mid-word too: `echo @(a)[[ y > f` writes (#1329).
                glob = groups.pop() if groups else False
                cmdpos = not suspect and not glob
            elif ch in ";&|\n" and redir_at != i - 1 or ch == "(":   # not `>|`
                if ch == "(" and kind == "cmd":
                    # An extglob's: an operator before it in the same word, continuations skipped
                    # (`@\<nl>(`). `f+() [[ a > b ]]` defines a function only with extglob off;
                    # on, it runs `f+()` and writes b, and the gate cannot tell which: fail closed.
                    # After a `function` keyword too, which the view does not track (stated).
                    j = i - 1
                    while j > wstart and cmd[j - 1:j + 1] == chr(92) + chr(10):
                        j -= 2
                    # An array assignment's too: `arr=(x) [[ y > f` runs `[[` as a plain command.
                    groups.append(wstart <= j < i and cmd[j] in "?*+@!=")
                cmdpos = True
            elif kw0 < i and last not in _KEEP_CMDPOS:
                cmdpos = False            # `echo [[ x > f`: an argument `[[` tests nothing
            if kw0 < i and _unjoined("".join(out[kw0:i])) == "case":   # quoted text is `_` in out
                case_at = i
            kw0 = wstart = i + 1
        i += 1
    return "".join(out)


_VIEW_LEX_MAX = 256   # characters the lexer may scan per view, in command lengths: more raises (blocks)
# ...outside double quotes, where the lexer reads every substitution since #1260, a budget of
# their own: each nested one is read again inside its parent's span, so this bounds the nesting
# a long command may hold (400 levels over 33 KB took 1.35s at 256); the floor lets a short
# command still nest deeply.
_VIEW_SUB_MAX, _VIEW_LEX_FLOOR = 16, 1 << 20
_WORD_BREAK = " \t\n;&|()<>"
_KEEP_CMDPOS = {"if", "elif", "while", "until", "then", "do", "else", "!", "time", "{", "for"}   # a command follows


def _quoted_word(cmd, i, w0):
    """The word holding the quote at cmd[i] and starting at w0 (redirect_view tracks it, since
    a backward scan cannot tell a quoted space from a break): its start, its end, and its value
    with the quotes removed, or None when it holds anything but plain characters, `'…'`,
    `$'…'` without escapes and plain `"…"` (a `$` expansion, a backslash): only a plain path
    can be exempt."""
    k, value = w0, []
    while k < len(cmd) and cmd[k] not in _WORD_BREAK:
        c = cmd[k]
        if c == _SQ or cmd.startswith("$" + _SQ, k):
            # `$'it\'s'`: an escaped apostrophe closes nothing (shell_lex._ansi_c_span)
            e = shell_lex._ansi_c_span(cmd, k) if c == "$" else cmd.find(_SQ, k + 1) + 1 or None
            if e is None:
                return w0, len(cmd), None
            part = cmd[k + 1 + (c == "$"):e - 1]
            if c == "$" and chr(92) in part:
                value = None
            elif value is not None:
                value.append(part)
            k = e
            continue
        if c == chr(34):                  # `"it's"`: its apostrophe opens nothing
            e = _dq_close(cmd, k + 1)
            part = cmd[k + 1:e - 1].replace(chr(92) + chr(10), "")   # `"\<nl>"` is empty
            if any(x in part for x in ("$", chr(92), chr(96))) or not cmd.startswith(chr(34), e - 1):
                value = None
            elif value is not None:
                value.append(part)        # `/dev/null""` is /dev/null
            k = e
            continue
        if c == chr(92):
            if cmd[k + 1:k + 2] != chr(10):   # a continuation is removed; it changes no value
                value = None              # `it\'s`: the escaped apostrophe is data
            k += 2
            continue
        if c in ("$", chr(96)):
            value = None
        elif value is not None:
            value.append(c)
        k += 1
    return w0, k, None if value is None else "".join(value)


def _dq_close(cmd, k):
    """Index past the `"` closing the double quotes whose body starts at cmd[k], or len(cmd)."""
    while k < len(cmd) and cmd[k] != chr(34):
        k += 2 if cmd[k] == chr(92) else 1
    return min(k + 1, len(cmd))


_C = r"(?:\\\n)*"                      # continuations, which bash joins anywhere here
_PARAM_DEFAULT_RE = re.compile("!?" + _C + r"(?:[A-Za-z_](?:" + _C + r"[A-Za-z0-9_])*|[0-9](?:" + _C
                               + r"[0-9])*|[#@*?$!-])" + _C + r"(?:\[[^]]{0,64}\]" + _C + ")?(?::" + _C + ")?[-=+?]")


def _param_default(cmd, start):
    """True when the `${` whose name starts at cmd[start] takes a default, alternate or error word
    (`:-`, `=`, `+`, `?`; `${!ref:-…}` too): in double quotes bash keeps a `<(` there as text.
    Any other spelling is read as a pattern, whose `<(` runs: a nested or 64-character-plus subscript
    (`${a[b[0]]:-…}`) too, which only blocks. Matched once, when a quoted frame opens: linear."""
    return bool(_PARAM_DEFAULT_RE.match(cmd, start))


def _redirect_view_open(cmd, i, stack, ends, budget, count=False):
    """Push the context a `$(`, `${` or backtick at cmd[i] opens; the index after its opener,
    0 when there is none, or None when a `$(` has no end. A `sub` frame holds the index of
    its `)` (also on `ends`), or counts parens where the lexer finds none (_redirect_view_sub); a
    backtick frame ends at the next backtick. A `param` frame records whether it sits in double quotes, where its `'`
    is literal: a fresh `$(` or backtick resets that, a nested `${` inherits it."""
    if cmd[i] == chr(96):
        stack.append(["bt", 0])
        return i + 1
    if cmd[i] != "$":
        return 0
    p = i + 1                            # bash joins continuations: `$\<nl>(` opens one too
    while cmd.startswith(chr(92) + chr(10), p):
        p += 2
    if cmd.startswith("$", p):
        return p + 1                     # the PID: its second `$` opens nothing (`"$${"`)
    if cmd.startswith("((", p) and _plain_arith_end(cmd, p):
        stack.append(["arith", _plain_arith_end(cmd, p), 0, "))"])   # `$(( 4 > 3 ))`
        return p + 2
    if cmd.startswith("[", p):
        stack.append(["arith", None, 0, "]"])   # `$[4 > 3]`, bash's old arithmetic: counted
        return p + 1
    if cmd.startswith("(", p):
        return _redirect_view_sub(cmd, p, stack, ends, budget, count)
    if cmd.startswith("{", p):
        top = stack[-1]
        dq = top[0] == "dq" or (top[0] == "param" and top[1])
        # Only one directly in "…" keeps a default's `<(` as text: a nested one runs (`"${v/x/${u:-<(…)}}"`).
        stack.append(["param", dq, top[0] == "dq" and _param_default(cmd, p + 1)])
        return p + 1
    return 0


def _redirect_view_sub(cmd, p, stack, ends, budget, count=False):
    """Push a `sub` frame for the `$(`, `<(` or `>(` whose `(` is at cmd[p], ending at the `)`
    the lexer finds: counting parens took a case pattern's `)` for the end (#1260). The index
    after the `(`. When the lexer finds no end: None in double quotes (the rest stays as
    written); outside them (`count`, as for `$(echo @(a)#x)`) a frame that counts parens, as before
    #1260, and from there on (budget[3]) every substitution counts. Once a counted body holding a
    `case` word ends, no `)` outside a substitution starts a command: that end may be a case
    pattern's, and the substitution's own `)` then follows, mid-word
    (`$(echo @(a)#x; case x in x) :;; esac)[[ y > f` writes). A miss reads to the command's end: counting the rest keeps it linear."""
    if count and budget[3]:
        stack.append(["sub", 0, p + 1, "count"])
        return p + 1
    e = shell_lex._subst_body_end(cmd, p, continued_words=True)
    # Charged by the span read, so short disjoint spans cost little. In double quotes, as before
    # #1260: a pattern regex may also look past the span (C speed), so the call count is capped
    # too. The gate blocks commands over 65,536 chars first: at most 4,096 calls x 65,536 chars,
    # 0.11s measured.
    spent = (e if e >= 0 else len(cmd)) - p
    if count:
        # Plus a call's fixed cost: its regexes look past the span by a token at most
        # (21,800 flat calls in 65 KB took 0.03s).
        budget[2] -= spent + 64
    else:
        budget[0] -= spent
        budget[1] -= 1
    if min(budget[:3]) < 0:
        raise ValueError("redirect_view: substitutions scanned too much")
    if e < 0:
        if not count:
            return None
        budget[3] = True
        stack.append(["sub", 0, p + 1, "count"])
        return p + 1
    stack.append(["sub", e, "end"])
    ends.append(e)
    return p + 1

def redirect_view(cmd):
    # _redirect_view as cmdword reads it: _dq_nested_end joins continuations only then (#1101).
    prev, shell_lex._cmdword_on[0] = shell_lex._cmdword_on[0], True
    try:
        return _redirect_view(cmd)
    finally:
        shell_lex._cmdword_on[0] = prev


# One piece of a command whose quotes are plain to read: '…', "…" with no substitution in it, an
# escape, a $ or # that opens nothing, or text with none of these. Each starts with its own
# character, so a scan is linear.
_PLAIN_PIECE_RE = re.compile(
    r"""'[^']*'|"(?:[^"\\`$]|\\.|\$\{\w+\}|\$(?!(?:\\\n)*[({[]))*"|\\.|\$(?!(?:\\\n)*['[])"""
    r"""|(?<=[^\s;|&()<>])#|[^'"\\`$#]+""", re.S)


def mask_quoted_gt(cmd):
    """cmd with each > (and <) inside double quotes turned into _, for the gate's redirect check
    (#1631, ADR 0031 item 4). The check drops '…' before it looks for a > but read "…" as code.

    Safe because "…" with no substitution in it is one word of data, as '…' is, and text a shell
    runs (bash -c, eval, a pipe into sh) is is_file_mod's to classify with either quote. Masked,
    not dropped, so a quoted target is still a target. Only for a command that is plain pieces
    from end to end: a comment, a backtick, $'…', a heredoc, "$(…)" or arithmetic (zsh ends it at
    its )) or ] whatever quote is open) may move where a quote starts, so the command is returned as
    it is and a quoted > blocks as before. By intent this over-reads: `$$[1]` and `\\((` count as
    arithmetic too. That only keeps a block the check always gave; do not add shapes to free them."""
    masked, bare, i = [], [], 0
    while i < len(cmd):
        m = _PLAIN_PIECE_RE.match(cmd, i)
        if m is None:
            return cmd
        piece, i = m.group(0), m.end()
        if piece[0] == _DQ:
            piece = piece.replace(">", "_").replace("<", "_")
        elif piece[0] != _SQ and piece != chr(92) + chr(10):
            bare.append(piece)
        masked.append(piece)
    bare = "".join(bare)
    return cmd if any(x in bare for x in ("<<", "((")) else "".join(masked)


def heredoc_frees(cmd):
    # _heredoc_frees as cmdword reads it, for the gate's raw redirect check (#1093).
    prev, shell_lex._cmdword_on[0] = shell_lex._cmdword_on[0], True
    try:
        return _heredoc_frees(cmd)
    finally:
        shell_lex._cmdword_on[0] = prev


def _is_file_mod(cmd, _depth=0, _program=False):
    # _is_file_mod_text, then the same text with its heredocs cut out (#1093). Additive: the
    # cut text is what bash runs as commands, so it can only add a block.
    if _depth == 0 and len(cmd) > _LEX_READING_MAX and _heredoc_shaped(cmd):
        # Checked FIRST, before either pass: a hook past its 5 s deadline writes no
        # decision, which the harness reads as ALLOW. Fail CLOSED (plan Deviation 2).
        return True
    if _is_file_mod_text(cmd, _depth, _program=_program):
        return True
    if not _heredoc_shaped(cmd):         # `<\<nl><` is `<<` to bash, so not a literal test
        return False
    # The second pass re-reads text the first already paid for: it spends what the first
    # left (no depth-0 reset, so the deadline bound holds) and blocks if it runs a budget
    # out, whatever that site does on exhaustion; it leaves the budgets as it found them
    # for later siblings, and _stdin_memo too, whose hits are not charged (a hit left from
    # this pass would let a later sibling skip a charge it pays on main).
    for hf in _heredoc_frees(cmd):
        before, memo = [b[0] for b in _BUDGETS], dict(_stdin_memo)
        try:
            if _is_file_mod_text(hf, _depth, _fresh=False, _program=_program and _lex_reading[0]):
                return True
            if any(b[0] < 0 <= x for b, x in zip(_BUDGETS, before)):
                return True               # fail CLOSED -- see _MAX_SCAN_TOKENS
        finally:
            for b, x in zip(_BUDGETS, before):
                b[0] = x
            _stdin_memo.clear()
            _stdin_memo.update(memo)
    return False


def _is_file_mod_text(cmd, _depth=0, _fresh=True, _program=False):
    """Does this Bash command explicitly modify files?

    Tokenizes when it can and falls back to the original regexes when it cannot, so a
    parse failure degrades to the pre-#519 decision rather than to a new over-block.
    Strings the command hands to a shell — `bash -c`, `eval`, `$(...)`, backticks — are
    re-classified as shell source, because tokenization alone would reduce them to inert
    single tokens and ALLOW writes the old regexes caught.
    """
    if not cmd:
        return False
    if len(cmd) > _MAX_CMD_CHARS:
        return True                       # fail CLOSED -- see _MAX_CMD_CHARS
    if _depth == 0 and _fresh:          # _fresh=False: _is_file_mod's heredoc-free pass
        _scan_budget[0] = _MAX_SCAN_TOKENS
        _psub_budget[0] = _MAX_SCAN_TOKENS
        _case_budget[0] = 4 * _MAX_CMD_CHARS
        _stdin_memo.clear()
    if _depth >= _MAX_DEPTH:
        # _regex_fallback is VERB patterns only, so it cannot see a redirect-only write --
        # and the cap returns before the tokenized pass that would have run
        # _writes_via_redirect. Nesting executed strings past the cap therefore hid
        # `printf x > src/impl.py` behind three `sh -c` layers: the caller strips
        # single-quoted text before its own redirect check (so a literal `jq .x > 0` is
        # not a write), which is exactly where a payload lives, and the depth fallback
        # then found no listed verb. Both halves of the verdict have to survive the cap,
        # not just the verb half.
        #
        # Depth-gated for the same reason as the token-level check below: at depth there
        # are no redirect EXEMPTIONS to honor (the caller owns those, and /dev/null and
        # friends never reach here), so this is deliberately the blunt rule. Reaching it
        # at all means four nested executed strings, which is not honest shape.
        if _regex_fallback(cmd):
            return True
        return any(_RAW_WRITE_REDIR_RE.search(v) for v in _shell_variants(cmd))
    # Bash decodes the escapes in `$'...'` and drops the `$` BEFORE it resolves the
    # command word, so `g$'\x69't clean -fd` runs git. shlex knows nothing of ANSI-C
    # quoting and handed back `g$\x69t`, a token that equals no verb, so the tokenized
    # path allowed it while only the fallback saw it. Classify the resolved spelling as
    # well; it is additive, so it can only add a block.
    resolved = _ansi_c(cmd)
    if resolved != cmd and _derived_mod(resolved, _depth + 1):
        return True
    # Command substitutions execute regardless of where they sit in the command.
    bodies, subst_ok = _command_substitutions(cmd)
    if subst_ok is None:
        return True                       # fail CLOSED -- see _case_budget
    extra, extra_ok = _lex_bodies(cmd, bodies)
    _as_written = _program and not _derived[0] and (
        _lex_reading[0] or (not _ansi_c_reading[0] and not _root_lexed[0]
                            and (cmd.count("<") < 2 or _root_flat[0])))
    if not extra_ok and (_depth == 0 or _as_written):
        # The command AS WRITTEN is unreadable: block. Depth 0 only -- deeper strings are
        # derived (a body _subst_end cut short, _ansi_c's respelling), and the lexer gives up
        # on those for read-only commands: `: "$(echo ${v%)})"` yields `echo ${v%`, and
        # `echo $'it\'s'` is respelled `echo 'it\'s'`. A body found at depth 0 is never cut
        # short, because the lexer found its closer. A `bash -c`/`eval` program is not derived,
        # so a give-up inside one is a stated gap, tracked in #1093.
        return True
    for body in extra:
        if is_file_mod(body, _depth + 1):
            return True
    if not subst_ok and extra_ok:
        # _subst_end found no closer but shell_lex read the command: the stray quote or paren
        # sits where shell_lex placed it, usually in a comment. main's verbs-only verdict is
        # kept as a block, and the command ALSO takes the tokenized reading below, which sees
        # redirects. Not the raw redirect scan withdrawn twice below: this runs only when a
        # comment-aware lexer read the command, and reads it through the comment defuser.
        if _regex_fallback(cmd):
            return True
    elif not subst_ok:
        # RESIDUAL, stated: this is verb patterns only, so a redirect-only write behind an
        # unparseable command (`printf 'echo x > src/impl.py' | bash` with an unterminated
        # backtick) is not seen -- the producer scan that would see it is skipped whenever a
        # parser bails. Adding the redirect half here was tried twice and withdrawn both
        # times: raw, it read an INERT redirect inside a comment as a write (this path runs
        # BEFORE comment defusing, and a comment's stray apostrophe is often what made the
        # command unparseable in the first place); gated on `#` being absent, the gate became
        # a bypass primitive -- append a quoted `#` and the redirect half switches off.
        # Deciding which `#` opens a comment needs the quote state that is by definition
        # broken here. Refusing to guess is the same exit `)#` already takes.
        return _regex_fallback(cmd)
    lexed = _confirmed_bodies(cmd)
    for body in bodies:
        if (is_file_mod if _unjoined(body) in lexed else _derived_mod)(body, _depth + 1):
            return True
    _paren_hash_ambiguous[0] = False
    _norm = _normalize(cmd)
    pairs, ok = _split_with_ops(_norm)
    if not ok:
        if _as_written and not _lexed_heredoc(cmd):
            return True
        return _regex_fallback(cmd)      # same residual as the substitution path above
    # ...and the flag the FIRST split raised is preserved across the extra readings below.
    # `_paren_hash_ambiguous` is written only by _normalize and the _defuse_comments it calls, and
    # cleared only above; _split_with_ops never touches it, so the `_amb` save/restore is a
    # guard against a future reset here rather than a live fix. Do not drop the reset above
    # — without it a `)#` ambiguity recorded by an earlier call leaks into this one, and a
    # fail-CLOSED stall becomes an allow (codex, #553).
    #
    # `_norm` is reused rather than recomputed: _normalize is pure and its one side effect
    # (raising the flag) is idempotent on the same input, so the second pass only re-ran
    # comment defusing and every substitution over the whole command (coderabbit, #553).
    # Gated on the NORMALIZED text: a line continuation between the `$` and the `{` hides
    # the opener from the raw command, and bash removes it before parsing (codex, #553).
    _readings, _base_pairs = [], pairs
    if "${" in _norm.replace(chr(92) + chr(10), ""):   # ...plus the expansion-aware
        _norm = _norm.replace(chr(92) + chr(10), "")   # readings, which only ADD
        _amb = _paren_hash_ambiguous[0]
        _readings, _cut = _expansion_readings(_blank_comments(_norm))
        if _cut:
            return True               # cap exceeded: unresolvable -> fail CLOSED
        # The SEGMENT scan takes the union, because a segment's verdict is a pure function
        # of its text and re-classifying a repeat buys nothing but budget. The PRODUCER
        # scan below reads each reading whole, because that one turns on adjacency.
        _seen_seg = set(_s for _o, _s in pairs)
        pairs = list(pairs)
        for _rd in _readings:
            for _op, _seg in _rd:
                if _seg not in _seen_seg:
                    _seen_seg.add(_seg)
                    pairs.append((_op, _seg))
        _paren_hash_ambiguous[0] = _amb or _paren_hash_ambiguous[0]
    # `)#` -- the comment defuser could not tell whether that paren delimited a command, so
    # it refused to guess and said so. Unresolved is the fail-CLOSED case here exactly as it
    # is for an unparseable command above: fall back to the raw whole-command scan.
    if _paren_hash_ambiguous[0]:
        if _regex_fallback(cmd):
            return True
        if any(_RAW_WRITE_REDIR_RE.search(v) for v in _shell_variants(cmd)):
            return True
    # A shell on the RECEIVING end of a pipe executes what the producer wrote, and this
    # scan can only see that payload as data. Degrade to the pre-#519 raw scan over the
    # producer -- see _piped_shell_producers for why the pipe is not modelled instead.
    #
    # BOTH halves of the verdict, exactly as the depth cap above learned to do: the verb
    # regexes cannot see a redirect-only write, so `printf 'echo x > src/impl.py' | bash`
    # performed the write and classified as a read. The caller's own redirect check does not
    # cover it either -- it strips single-quoted text first, which is where a payload lives.
    #
    # ...and the same verdict for a shell fed across a PROCESS SUBSTITUTION rather than a
    # pipe, which the scan above recognises only `|`/`|&` as (#563).
    #
    # Each reading is walked ON ITS OWN, never as part of the union above: this is the one
    # consumer that turns on adjacency, and a union built by segment dedup pairs a receiver
    # with whichever producer happened to be written first (codex, #553).
    #
    # BOTH transports are asked of every reading. Scoping the process-substitution scan to
    # the base split would have left a receiver that only ONE reading exposes unasked,
    # which is the same miss the readings exist to close -- and `_procsub_producers` is
    # already whole-command in scope (it is handed `_norm`), so the extra readings widen
    # only which STAGES it is asked about, never the text it reads (#553, #563).
    #
    # Charged ONCE per distinct stage, not once per reading -- see the memo at the debit
    # site. Resetting the budget per reading instead was measured at 3.9s on a 64 KiB
    # command, against the 5s hook timeout the budget exists to stay inside (#553).
    _psub = _process_substitutions(_norm)
    _psub_present = any(_psub[:2])
    _seen_prod = set()
    for _seq in [_base_pairs] + _readings:
        for producer in (_piped_shell_producers(_seq)
                         + _procsub_producers(_seq, _norm, _psub)):
            if producer in _seen_prod:
                continue
            _seen_prod.add(producer)
            if _regex_fallback(producer):
                return True
            if any(_RAW_WRITE_REDIR_RE.search(v) for v in _shell_variants(producer)):
                return True
    # INDIRECTION WITHDRAWS THE STAGE CONTRACT, the same way it does in the helper guard.
    # A NAME can stand for either end of the transport: `f(){ bash; }; printf <payload> | f`
    # hides the shell, and `g(){ printf <payload>; }; g | bash` hides the payload -- and the
    # definition sits in a DIFFERENT pipeline from the use, so no producer slice contains it.
    # Rather than resolve functions and aliases (and lose to the next spelling), a command
    # that BOTH introduces indirection AND feeds a candidate stage is scanned whole.
    # Keyed on ANY pipe, not on a candidate stage: the whole point is that the receiver may
    # be a NAME (`... | f`), which no candidate test can recognise as a shell.
    #
    # ...and on any PROCESS SUBSTITUTION for the same reason, which the first cut of #563
    # left out: a substitution is a transport with no `|` in it, so keying this on the pipe
    # alone let indirection hide either end of it. Both spellings were verified executing
    # while `is_file_mod` answered False -- `f(){ printf 'rm -rf src'; }; bash < <(f)` (the
    # producer handed to the regexes is the bare name `f`) and
    # `f(){ bash; }; printf 'rm -rf src' > >(f)` (`f` is not recognised as a shell) -- while
    # their pipe twin `f(){ printf 'rm -rf src'; }; f | bash` already blocked through this
    # very rule. The transport changed; the reason the rule exists did not.
    if (any(_is_pipe(_o) for _o, _ in pairs) or _psub_present) and _has_indirection(cmd):
        if _regex_fallback(cmd):
            return True
        if any(_RAW_WRITE_REDIR_RE.search(v) for v in _shell_variants(cmd)):
            return True
    _blank_seen = set()
    for _op, segtext in pairs:
        # A whitespace-only segment runs nothing and is read below only by its TEXT, charging
        # no tokens, so a repeat decides exactly what the first one did. 32 KiB of bare
        # newlines walked every one and took the hook past its 5 s deadline (#1095).
        # KEEP IN STEP WITH the gate's _helper_invoked. shlex's own whitespace only: str.strip()
        # also eats `\xa0`, which shlex keeps as a charged token.
        if not segtext.strip(" \t\r\n"):
            if segtext in _blank_seen:
                continue
            _blank_seen.add(segtext)
        try:
            lex = shlex.shlex(segtext, posix=True, punctuation_chars=True)
            lex.whitespace_split = True
            # The newline->";" normalization above leaves a "#" with no terminating
            # newline; default comment handling would swallow the rest of the segment
            # and hide a trailing verb.
            lex.commenters = ""
            toks = list(lex)
        except ValueError:
            # This one segment is unparseable. Decide the WHOLE command by the regex
            # fallback rather than silently dropping the segment — dropping it is the
            # only outcome here that could be a fail-OPEN.
            #
            # Same residual as the two paths above: verb patterns only. An as-written
            # program blocks instead, as at the split site above: `_split_with_ops` reads a
            # backtick as opaque and shlex does not, so `echo `echo "hi`` gives up HERE
            # (#1093 1b). With a heredoc the later lines include body lines, which are data,
            # so main's verdict stands. The segments after this one are not read, as on main
            # (O26, O27: reading on cost latency the hook cannot spare -- review round 9).
            if _as_written and not _lexed_heredoc(cmd):
                return True
            return _regex_fallback(cmd)
        # Charge before scanning: the O(tokens^2) walk is what this bounds.
        _scan_budget[0] -= len(toks)
        if _scan_budget[0] < 0:
            return True                   # fail CLOSED -- see _MAX_SCAN_TOKENS
        if _segment_is_mod(toks, _depth, segtext):
            return True
        # NULLGLOB promotion is handled in _segment_is_mod, for the spellings whose
        # expansion can actually be read -- see the walk there and the residual it names.
        # A REDIRECT inside an executed string writes just as surely as a verb does.
        # The caller checks redirects on the raw command, but it strips single-quoted
        # text first (so a literal `jq .x > 0` is not a write), which is exactly the
        # text a payload lives in: `bash -c 'printf x > src/impl.py'` survived both
        # checks. Only applied at depth, because at the top level the caller's own
        # check already runs -- and it carries exemptions this one does not know about.
        if _depth and _writes_via_redirect(toks):
            return True
        progs = _executed_operands(toks)
        for prog in progs:
            if is_file_mod(prog, _depth + 1, _program=True):
                return True
        # #1094: the program a shell receives is the word AFTER the outer shell removes the
        # backslash from `\``, `\$` and `\<newline>` inside double quotes. shlex keeps it, so
        # `bash -c "echo \`rm -rf src\`"` read as an inert escaped backtick. Additive. Read
        # only when an escape can change what runs, so `"\$HOME"` in data costs nothing.
        built = _dq_built(segtext)
        if built is not None:
            btoks = _lex(built)
            if btoks is None:
                return True               # fail CLOSED: unreadable twin of a readable segment
            # Charged like any segment walk; a >2,000-token segment holding such an escape
            # therefore blocks (stated over-block, the fail-CLOSED direction).
            _scan_budget[0] -= len(btoks)
            if _scan_budget[0] < 0:
                return True               # fail CLOSED -- see _MAX_SCAN_TOKENS
            if _segment_is_mod(btoks, _depth, built):
                return True
            seen = set(progs)
            for prog in _executed_operands(btoks):
                if prog not in seen and is_file_mod(prog, _depth + 1, _program=True):
                    return True
    return False


def _dq_escapes(text):
    """Yield the index of each backslash inside double quotes that bash drops (before a
    backtick, `$` or newline), walking shlex's own quote states. Allocates nothing."""
    i, n, q = 0, len(text), None
    while i < n:
        c = text[i]
        if q == "'":
            q = None if c == "'" else q
        elif c == "\\":
            if q == '"' and text[i + 1:i + 2] in ("`", "$", "\n"):
                yield i
            i += 2
            continue
        elif c == '"':
            q = None if q == '"' else '"'
        elif c == "'" and q is None:
            q = "'"
        i += 1


def _dq_next(text, k):
    r"""The next character of the word at `k`, which is INSIDE double quotes, once bash has
    removed the quotes: a closing quote hands over to what follows it, where empty `""`/`''`
    fragments are skipped and a quote yields the first character inside it; `\"` `\\` `\$`
    `\`` yield the escaped character and `\<newline>` is skipped. One loop, no recursion:
    a word may hold any number of empty fragments."""
    n, inside = len(text), True
    while k < n:
        c = text[k]
        if inside:
            if c == '"':
                inside, k = False, k + 1
            elif c == "\\" and text[k + 1:k + 2] == "\n":
                k += 2
            elif c == "\\" and text[k + 1:k + 2] in ('"', "\\", "$", "`"):
                return text[k + 1]
            else:
                return c
        elif c in ('"', "'") and text[k + 1:k + 2] == c:
            k += 2                        # an empty fragment adds nothing
        elif c == '"':
            inside, k = True, k + 1
        else:
            return text[k + 1:k + 2] if c in ("'", "\\") else c
    return ""


def _dq_built(text):
    r"""`text` as the outer shell hands it on, or None when that cannot change what runs.

    Inside double quotes bash drops the backslash of `\``, `\$` and `\<newline>`; shlex
    keeps it. `text` is a NORMALIZED segment -- `_normalize` has already dropped the `$` of
    every `$'…'`, and a real `$'…'` word is read decoded by the `_ansi_c` pass -- so this
    walks shlex's own quote states (comments off), never bash's, and the result lexes into
    the same words. Only a backtick, a joined line, or a `$` whose next character in the
    WORD opens an expansion or a quoting form (`(`, `{`, `[`, `'`, `"`) counts, across
    fragment ends too (`"\$"'(x)'` is `$(x)`, `"a\$""b"` is `a$b`). `$"…"` counts because
    it decodes (`$"-i"` is `-i`); a literal `\$\"` in a long data argument therefore pays a
    second walk (stated over-block, the fail-CLOSED direction). A bare `\$name` does not:
    in command position the program blocks either way (an unresolved command word), and in
    data position it runs nothing. The first pass decides that without allocating; only a
    live segment is copied."""
    if "\\`" not in text and "\\$" not in text and "\\\n" not in text:
        return None                       # the common case: nothing to resolve, no walk
    for i in _dq_escapes(text):
        nxt = text[i + 1]
        if nxt != "$":
            break
        if _dq_next(text, i + 2) in ("(", "{", "[", "'", '"'):
            break
    else:
        return None
    out, start = io.StringIO(), 0         # one buffer, no slice kept per escape
    for i in _dq_escapes(text):
        out.write(text[start:i])
        start = i + 2 if text[i + 1] == "\n" else i + 1
    out.write(text[start:])
    return out.getvalue()


def _writes_via_redirect(toks):
    """True iff a write redirection in this simple command targets a real file.

    `/dev/null` and fd duplications (`2>&1`, `>&2`) are not file writes; everything
    else is, including the clobber form `>|` and the append form `>>`.
    """
    for k, t in enumerate(toks):
        nxt = toks[k + 1] if k + 1 < len(toks) else ""
        # Decided by the TARGET: `>&2` and `>&-` duplicate or close a descriptor, while
        # `>&out` creates a file exactly as `&>out` does. The raw depth-cap twin was
        # corrected for this first; leaving the token path behind would have left the two
        # siblings disagreeing about one spelling at different depths, which is how they
        # drifted apart before. Not a live fail-open when found -- the gate carries its
        # own redirect check and blocked `printf x >&src/impl.py` at the top level either
        # way -- so this is a consistency fix, and it can only add blocks.
        if _REDIR_DUP_OP_RE.match(t):
            if nxt and not _REDIR_DUP_TARGET_RE.match(nxt) and nxt != "/dev/null":
                return True
            continue
        m = _WRITE_REDIR_RE.match(t)
        if not m:
            continue
        target = m.group(1) or nxt
        if target and target != "/dev/null":
            return True
    return False


def _regex_fallback(cmd):
    """The raw patterns, run on the command AND on a quote-squeezed copy of it.

    This path exists for commands that will not tokenize, so the quote structure it is
    handed is by definition broken -- and `g"it" clean -fd` and `g\\it clean -fd` are both
    valid commands whose verb no contiguous pattern matches. Quoting, escaping, the
    ANSI-C `$` prefix and a backslash-newline continuation are all removed by the shell
    before it resolves the command word, so removing them here reproduces what bash will
    run. It can only make more text match, so it adds blocks and never removes one.
    """
    # Every pattern runs on the text as written; the name patterns run on the folded text
    # too, the way the classifier folds program names (`RM` and `inﬆall` run rm and
    # install on APFS), so this list stays the wider of the two. An option pattern is not
    # folded (find's `-DELETE` is no `-delete`), as in _basename. Raw as well as folded,
    # because a fold can erase a boundary (U+0345 folds to a word character) (#1247).
    # ASCII-folded as well: it folds the verb but keeps a boundary casefold() can erase,
    # so U+0345 then `RM` or `inﬆall` matches as U+0345 then `rm` or `install` does.
    # Raw text first, folding only when that misses; ASCII text folds once (both folds agree).
    variants = list(_shell_variants(cmd))
    if any(re.search(p, v) for v in variants for p in FILE_MOD_PATTERNS):
        return True
    names = [p for p in FILE_MOD_PATTERNS if not p.startswith("-")]
    return any(re.search(p, f) for v in variants for f in shell_lex._folds(v) for p in names)


_ESC_RE = re.compile(
    r"\\(?:x([0-9A-Fa-f]{1,2})"      # \xH, \xHH
    r"|u([0-9A-Fa-f]{1,4})"          # \uH .. \uHHHH
    r"|U([0-9A-Fa-f]{1,8})"          # \UH .. \UHHHHHHHH
    r"|0?([0-7]{1,3}))")             # \ooo, \0ooo


def _decode_escapes(text):
    """Decode the ANSI-C escapes bash decodes, at bash's digit widths.

    Python's `unicode_escape` codec is NOT a stand-in: it demands exactly four digits
    after `\\u` and eight after `\\U`, so bash's short forms -- `g$'\\u69't` is `git` --
    survived it unchanged and the fallback never saw the verb. Over-decoding here can
    only make more text match, so it adds blocks and never removes one.
    """
    def _sub(m):
        hexit = m.group(1) or m.group(2) or m.group(3)
        try:
            return chr(int(hexit, 16) if hexit else int(m.group(4), 8))
        except ValueError:
            return ""
    return _ESC_RE.sub(_sub, text)


def _ansi_c(text):
    """`$'...'` as bash resolves it: escapes decoded, the `$` prefix dropped."""
    return _decode_escapes(text).replace("$" + _SQ, _SQ)


def _squeezed_variants(text):
    """Only the variants with quoting, escapes and the `$` prefix DELETED.

    A named half of `_shell_variants` rather than a slice off its end: a caller that
    wants the squeezed set only -- because a quote or a backslash acts as a name
    boundary the shell deletes, so `bash".log"` must not read as `bash` -- says which
    set it means instead of counting how many unsqueezed entries come first.
    """
    out = []
    for base in (text, _decode_escapes(text)):
        squeezed = base.replace(chr(92) + chr(10), "")
        for _ch in (_SQ, _DQ, chr(92), "$"):
            squeezed = squeezed.replace(_ch, "")
        out.append(squeezed)
    return out


def _shell_variants(text):
    """The text as written, and as the shell will have rewritten it before running it.

    Quoting, escaping, the ANSI-C `$` prefix and a backslash-newline continuation are
    all removed by the shell before it resolves the command word; ANSI-C escapes are
    DECODED by it, so `g$'\\x69't` is `git`. Every variant is additive -- matching any of
    them blocks -- so this only ever adds a block.

    Built FROM `_squeezed_variants` so the two cannot drift: adding an unsqueezed base
    here without adding it there is the only way to desynchronize them, and that shows
    up as a missing squeezed twin rather than as a silently wrong slice index.
    """
    return [text, _decode_escapes(text)] + _squeezed_variants(text)


def _demo():
    """Self-check: the #519 false positives must be allowed, real writes still caught.

    Fixture data (the `allowed`/`blocked` command lists) lives in the sibling
    cmdword_demo_fixtures.py, imported HERE rather than at module scope, so the
    production import path (`from cmdword import is_file_mod`) never depends on
    that file's presence -- only running this self-check does. Moved out after
    CodeScene flagged this module's Lines-of-Code health (#548 review): the ~90
    lines of literal fixture strings counted toward the file's LOC threshold
    without being classifier logic, so relocating them (pure data, no behavior
    change) addresses the metric without touching anything the gate evaluates.
    """
    import os
    import sys
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from cmdword_demo_fixtures import DEMO_ALLOWED, DEMO_BLOCKED
    allowed = DEMO_ALLOWED
    blocked = DEMO_BLOCKED
    for c in allowed:
        assert not is_file_mod(c), "should be allowed: " + c
    # The GIT cases are here so the superset assertion below actually exercises the
    # git fallback pattern: without them, deleting it left this self-check passing.
    blocked = blocked + [
        "git clean -fd",
        "git restore .",
        "git switch main",
        "git some-unknown-subcmd",
        "git checkout -- src/x",
    ]
    for c in blocked:
        assert is_file_mod(c), "should be blocked: " + c
        # THE FALLBACK MUST BE WIDER, asserted rather than claimed in prose. It stands in
        # for this classifier whenever a command will not parse -- and, in the gate, when
        # this module will not import at all -- so anything the classifier blocks it must
        # block too. It silently was not: no verb pattern matched `git clean -fd`,
        # `git restore .` or `git switch main`, which made a damaged installation of a
        # fail-CLOSED gate fail OPEN.
        assert _regex_fallback(c), "fallback narrower than the classifier: " + c
    # Unparseable (apostrophe in prose) falls back to the regexes, never to "allow".
    unbalanced = "git commit -m \"the operator's skip file\" && rm x"
    assert is_file_mod(unbalanced), "unparseable + rm must fall back to blocking"
    # ...and a fallback on a command with no verb still allows, matching pre-#519.
    assert not is_file_mod("git commit -m \"the operator's skip file\"")
    print("cmdword self-check OK")


if __name__ == "__main__":
    _demo()
