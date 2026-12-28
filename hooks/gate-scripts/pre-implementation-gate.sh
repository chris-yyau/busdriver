#!/usr/bin/env bash
# PreToolUse hook: block implementation code when design docs are unreviewed
#
# When a design/plan doc is written, check-design-document.sh flags it in
# $STATE_DIR/design-review-needed.local.md. This hook blocks Write/Edit of
# implementation files AND file-modifying Bash commands until design review
# completes.
#
# Without this hook, Claude writes the plan, ignores the "run /blueprint-review"
# warning, and starts writing implementation code — the design review gate only
# fires at commit time, which is too late.
#
# Fail-CLOSED: errors block writes (user preference: stuck > skipped review)
# Skip: $STATE_DIR/skip-design-review.local

set -euo pipefail
# ── Harness-portable state resolution ──────────────────────────────────
# BUSDRIVER_STATE_DIR: state-dir override, defaults to .claude.
# Constrain to a safe relative name (reject absolute/traversal/unsafe chars) so
# repo-root joins resolve correctly and the value is safe to embed in messages.
STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
# Reject absolute, traversal, bad chars — AND any value os.path.normpath would
# collapse (bare `.`, trailing `/`, `./` prefix, `/.` suffix, `//` or `/./`
# segments). The detector greps STATE_DIR against the RAW path while the
# exemption greps the NORMALIZED path; a normalize-unstable STATE_DIR would arm a
# review the exemption then can't match — deadlocking that doc. Default is stable.
case "$STATE_DIR" in ""|.|/*|*/|./*|*/.|*//*|*/./*|*..*|*[!a-zA-Z0-9._/-]*) STATE_DIR=".claude" ;; esac
# Re-export the sanitized value so downstream consumers (the embedded Python
# rm/mkdir allowlist below, sourced helpers) read the constrained STATE_DIR
# rather than the raw env var — otherwise a traversal value could bypass them.
export BUSDRIVER_STATE_DIR="$STATE_DIR"
# Fail-CLOSED: errors block implementation writes rather than silently approving.
# User preference: "a stuck session is better than a skipped review."
# Escape hatch: $STATE_DIR/skip-design-review.local
trap 'printf "{\"decision\":\"block\",\"reason\":\"Pre-implementation gate error — blocking as precaution. If stuck, create %s/skip-design-review.local in your terminal.\",\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"Pre-implementation gate error — blocking as precaution. If stuck, create %s/skip-design-review.local in your terminal.\"}}\n" "$STATE_DIR" "$STATE_DIR"; exit 0' ERR

# ── Block emission helper (F6 fix) ────────────────────────────────────
# Uses jq when available, then python3, then a lossy last-resort printf.
block_emit() {
    if command -v jq &>/dev/null; then
        jq -n --arg r "$1" '{decision:"block", reason:$r, hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"deny", permissionDecisionReason:$r}}'
    elif command -v python3 &>/dev/null; then
        # json.dumps escapes backslashes, quotes, newlines and control chars
        # that sed alone cannot.
        printf '%s' "$1" | python3 -I -c 'import json,sys; sys.stdout.write((lambda r: json.dumps({"decision":"block","reason":r,"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":r}}))(sys.stdin.read()))'
        printf '\n'
    else
        # Last resort (no jq, no python3 — must still emit a block or the gate
        # fails OPEN). Delete the two JSON-special bytes (" and \\) and turn every
        # control char into a space, so the surviving text needs no escaping at all.
        # Pure bash expansion, no external tool: under set -e a missing tr/sed
        # would abort the gate here with NO output — a silent fail-OPEN.
        local escaped="${1//[\"\\]/}"
        escaped="${escaped//[[:cntrl:]]/ }"
        printf '{"decision":"block","reason":"%s","hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$escaped" "$escaped"
    fi
}

# ── Shared marker helpers (Task 2) ────────────────────────────────────
# Sourced BEFORE the python3 pre-check so its pure-shell fallback is available,
# and before the read-gate below uses gate_marker_pending.
_GATE_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
# shellcheck source=lib/resolve-repo-dir.sh disable=SC1091
source "$_GATE_LIBDIR/resolve-repo-dir.sh"

# #347 item 1 — fail-closed pre-arm. Called just before a Write/Edit/MultiEdit design
# doc is EXEMPTED below. The PostToolUse detector arms the review marker AFTER the
# write but structurally cannot block, so a post-resolution arm failure (marker dir
# resolvable, token write fails) used to silently lose the review requirement — a
# fail-OPEN (design §2/§9, confirmed HIGH in #346). Here, PRE-write, we arm and BLOCK
# when the arm fails while the infra IS resolvable. It returns 0 (proceed to exempt)
# or emits a block decision and returns 1; the caller `exit 0`s either way (an emitted
# block on stdout is what the harness acts on).
#
# It ARMS only for a doc that is neither already honorably-reviewed nor already armed —
# i.e. a genuinely new/unreviewed design doc, the exact initial-arm the residual could
# lose. blueprint-review stamps PASS + prunes via its OWN script (guard-invisible), so
# this never re-arms a doc mid-review. A NEW doc in a NOT-yet-created dir has no norm
# yet → pre-existing §2 best-effort miss (NOT the residual we close) → proceed, and the
# PostToolUse detector best-efforts. Bash-redirect design-doc creation also stays
# PostToolUse best-effort (documented residual — this branch is Write/Edit only).
_design_prearm_or_block() {   # <abspath> <tool>   ; 0 = proceed, 1 = block emitted
    local doc="$1" tool="$2" norm dir sha lib t dcode
    # Mirror the PostToolUse detector's flag logic so the two never disagree on WHETHER a
    # doc needs (re)arming: a Write REWRITES the doc → re-open review even if it currently
    # carries PASS (a rewrite that removes/replaces PASS must not slip through unarmed —
    # #347 round-3 finding); an Edit/MultiEdit is a small change, so a doc that is already
    # honorably reviewed is left alone (blueprint-review's own PASS edits go through its
    # script, not this tool). A NEW doc has no honored PASS under either branch → armed.
    case "$tool" in
        Edit|MultiEdit) gate_design_pass_honored "$doc" && return 0 ;;
    esac
    norm="$(gate_marker_norm_path "$doc")" || return 0   # parent dir absent → §2 best-effort miss
    # Resolve the marker dir. ENOREPO (exit 3) → nothing to arm here (the read gate allows
    # too), proceed. ANY OTHER failure (common-dir unresolvable, exit 1) must NOT proceed:
    # fall through to the arm attempt, which also fails → BLOCK (fail-CLOSED). Proceeding
    # would re-open the exact residual this closes on a transient unreadable common-dir.
    dcode=0; dir="$(gate_marker_dir "$(dirname -- "$norm")")" || dcode=$?
    [ "$dcode" = "3" ] && return 0
    # "Already armed for THIS doc?" is a best-effort spam-avoidance check; only trust it
    # when the dir AND the sha helper both resolved. If either is unavailable, SKIP it and
    # fall through to the arm attempt — never treat an unresolvable helper as "armed".
    if [ "$dcode" = "0" ] && lib="$(_gate_marker_lib_dir)" \
        && sha="$(python3 -S "$lib/marker_ops.py" sha "$norm" 2>/dev/null)"; then
        for t in "$dir/$sha".*; do [ -e "$t" ] && return 0; done   # already armed → skip re-arm
    fi
    gate_marker_arm "$doc" && return 0                   # armed durably → proceed
    # Arm failed while the marker dir was resolvable: THIS is the item-1 residual.
    block_emit "BLOCKED (fail-closed): could not arm the design-review marker for this document, but its marker directory IS resolvable — so allowing the write would silently lose the review requirement (the PostToolUse detector cannot block).

The usual cause is the marker directory under the repo's git dir being unwritable (permissions, a full disk, or a plain file where a directory is expected). Fix that, then re-save the document. Escape hatch: create $STATE_DIR/skip-design-review.local in your terminal."
    return 1
}

# ── python3 pre-check (F5 fix) ────────────────────────────────────────
# python3 is REQUIRED for tool type parsing and command detection. If missing,
# the PARSED variable defaults to "SAFE|" which silently allows ALL writes →
# fail-CLOSED, but only when a review is actually pending. The old probe keyed on
# the CWD-relative marker file (gone post-migration → fail-OPEN); the pure-shell
# probe resolves the SHARED marker dir and blocks if any token OR bounded
# per-worktree-root legacy marker exists (Step 3; test (w)).
if ! command -v python3 &>/dev/null; then
    if ! gate_marker_pending_pureshell "."; then
        block_emit "CRITICAL: python3 not found. Pre-implementation gate cannot parse tool inputs, and a design review is pending. Install python3 to restore enforcement. Escape hatch: $STATE_DIR/skip-design-review.local"
        exit 0
    fi
fi

# ── Read stdin once (shared by marker protection and design review) ───
# BOUNDED. `INPUT=$(cat)` read the whole stream before any ceiling could look at it, and
# then command substitution stripped every trailing newline -- so a small valid object
# followed by an arbitrarily large newline run was READ in full and MEASURED as just the
# object. The ceilings below all sit downstream of that read, which made them guards over
# work already paid for; a large enough suffix re-creates the very timeout fail-open they
# exist to close (a timeout kills this hook with NO decision on stdout, which the harness
# reads as ALLOW). Measured: 256MB of trailing newlines cost 1.92s and reported 63 bytes.
#
# One byte past the HARD cap is all that ever needs reading -- anything longer is refused
# by that cap regardless of tool, so reading further can only cost time. A payload that
# fills the buffer is therefore over the hard cap by construction and blocks below.
#
# `-n`, not `-N`: -N arrived in bash 4.1 and this script runs under `env bash`, which on
# macOS resolves to /bin/bash 3.2 whenever PATH is stripped -- and an unsupported option
# would leave INPUT empty, which the next line turns into exit 0. That is a fail-OPEN in
# the one place that must not have one. `-d ''` makes NUL the delimiter and JSON carries
# no NUL, so -n stops only on the byte count or EOF. Verified identical on 3.2 and 5.3.
# LC_ALL=C so the count is bytes, matching ${#INPUT} below.
INPUT=""
LC_ALL=C IFS= read -r -d '' -n 8388609 INPUT 2>/dev/null || true
[ -z "$INPUT" ] && exit 0

# ── Oversized Bash payload: block without parsing ─────────────────────
# This hook is registered with a 5s timeout, and a timeout kills it with NO decision on
# stdout — which the harness reads as ALLOW. So cost is a correctness property here, not
# just a latency one. The python-side budgets (cmdword._MAX_SCAN_TOKENS / _MAX_CMD_CHARS
# and _HELPER_MAX_TOKENS) bound the O(tokens^2) scans, but the gate decodes this payload
# in several separate python3 blocks, and that per-block JSON cost alone reached ~7s at
# 8MB. One length test before any of them bounds every downstream stage at once.
#
# TOOL-AGNOSTIC, and measured in BYTES. Both properties are deliberate, and the first
# version of this guard got both wrong:
#
#   * It matched two literal spellings of `"tool_name":"Bash"` to scope itself to Bash.
#     But the parsers below accept `d.get("tool_name", d.get("toolName", ""))`, and JSON
#     permits whitespace before the colon and \u escapes in the key -- so `toolName`
#     alone walked past the guard. The defect was not that it matched a spelling -- it is
#     that an UNRECOGNIZED spelling relaxed the guard. The scoping is inverted below: the
#     strict ceiling is the default, and only a recognized Write/Edit raises it. An
#     unknown spelling now gets the STRICT limit, so guessing wrong over-blocks instead of
#     waving through, and a Bash payload dressed as a Write buys nothing -- the Write path
#     is gated on file_path and executes no command.
#   * It compared ${#INPUT}, which counts CHARACTERS under a UTF-8 locale, against a
#     threshold justified by per-byte cost. Four-byte characters make those differ by 4x.
#     LC_ALL=C makes the SAME expansion count bytes.
#
# Counted with builtins only, deliberately. The obvious spelling is `wc -c`, and it was
# tried: it fails-CLOSED-by-accident on the python3-missing path, where the gate runs
# under a deliberately stripped PATH that carries no wc and no tr. The substitution came
# back empty, `[ "" -gt N ]` raised, and the ERR trap turned "nothing pending" into a
# block. printf and ${#} are builtins, so this survives an empty PATH.
#
# TWO ceilings, because the two payload shapes have genuinely different honest sizes. A
# Write/Edit carries file CONTENT and is legitimately megabytes; the gate reads only its
# file_path and never scans the body. Everything else -- a Bash COMMAND above all -- has
# no honest form at 256KB, and the per-command budgets below cannot save it: they
# short-circuit CLASSIFICATION, but the gate still JSON-decodes this payload in several
# separate python3 blocks, and that alone measured 3.9s at 1MB. A single flat 4MB ceiling
# was tried and is what let a 262130-character command sit at 7.8s, past the timeout.
#
# Sizes are of the RAW payload, so the Write ceiling is generous enough to cover JSON
# escaping of the content (ensure_ascii turns one 4-byte character into 12 bytes).
_INPUT_BYTES=$(LC_ALL=C; printf '%s' "${#INPUT}")
# Unmeasurable is the failure case, not the happy path. A `${_INPUT_BYTES:-0}` default
# would SKIP the guard on an empty value, which is a silent fail-open in the one branch
# that exists to stop one. Builtins cannot actually return a non-number here; this is the
# branch being pointed in the correct direction rather than a reachable path.
case "$_INPUT_BYTES" in
    ''|*[!0-9]*)
        block_emit "Pre-implementation gate could not measure its own input size — blocking as precaution. If stuck, create $STATE_DIR/skip-design-review.local in your terminal."
        exit 0
        ;;
esac
# HARD cap first, applied to every payload with no discriminator at all, so the parse
# below is itself bounded: nothing legitimate exceeds the most generous ceiling, and a
# payload that does is refused before anything reads it.
if [ "$_INPUT_BYTES" -gt 8388608 ]; then
    block_emit "Tool input too large to classify ($_INPUT_BYTES bytes, hard limit 8388608). The pre-implementation gate must read this payload to decide whether it modifies files, and one this size cannot be scanned within the hook timeout — so it is refused rather than waved through. Split the command, or write the content to a file in smaller pieces."
    exit 0
fi
# Which tool this is, from the TOP-LEVEL discriminator only. Substring matching over the
# raw payload was tried twice and spoofed twice: `*'"Write"'*` matches the string anywhere,
# so a Bash request carrying tool_input.description="Write" raised its own ceiling from
# 256KB to 8MB and reached the marker and effective-CWD parsers with a megabyte of
# command -- measured at 5.5s, past the timeout. Before that, matching two literal
# `"tool_name":"Bash"` spellings missed the `toolName` alias. There is no glob that
# reliably locates a top-level key in JSON (whitespace, key order, \u escapes), so this
# stops guessing and asks the parser. One decode of an already-capped payload, and it is
# the SAME accessor the classifier blocks below use, so the two cannot disagree.
#
# Anything that is not positively identified as Write/Edit/MultiEdit keeps the strict
# ceiling: unparseable input, a missing python3, an unexpected shape. Each of those is a
# large NON-write being refused, which is the safe direction; the cost is that a large
# legitimate write is refused too while python3 is missing, and in that state the gate is
# already degraded to its pure-shell path.
_INPUT_CEILING=262144
# -I (isolated), like every other stdin parser below. Without it the process CWD lands on
# sys.path, and this gate runs with its CWD inside the repo it is gating -- so a repo-root
# json.py would both execute inside the gate and be free to return tool_name "Write",
# lifting a Bash payload from 256KB to 8MB and restoring the timeout fail-open this ceiling
# exists to close. Pinned by a sentinel test; a convention alone did not hold it.
# Asked only past the strict ceiling: below it the answer changes nothing.
if [ "$_INPUT_BYTES" -gt "$_INPUT_CEILING" ] && command -v python3 >/dev/null 2>&1; then
    _TOOL="$(printf '%s' "$INPUT" | python3 -I -c '
import sys, json
try:
    d = json.load(sys.stdin)
    t = d.get("tool_name", d.get("toolName", "")) if isinstance(d, dict) else ""
except Exception:
    t = ""
sys.stdout.write(t if isinstance(t, str) else "")
' 2>/dev/null || true)"
    case "$_TOOL" in
        Write|Edit|MultiEdit) _INPUT_CEILING=8388608 ;;
    esac
fi
if [ "$_INPUT_BYTES" -gt "$_INPUT_CEILING" ]; then
    block_emit "Tool input too large to classify ($_INPUT_BYTES bytes, limit $_INPUT_CEILING). The pre-implementation gate must read this payload to decide whether it modifies files, and one this size cannot be scanned within the hook timeout — so it is refused rather than waved through. Split the command, or write the content to a file in smaller pieces."
    exit 0
fi

# ── Unconditional gate marker protection ──────────────────────────────
# These files control review gate bypass. Protect them ALWAYS, not just
# when design review is pending. Without this, Claude can forge a review
# pass by writing the marker directly when no design review is active.
#
# Fix: Previously this protection was below the early-exit, so it only
# ran when design review was pending. Moved here to be unconditional.
# See: "skip codex review" bypass incident 2026-04-01.
# shellcheck disable=SC2016  # python3 -c program; $ and quotes are literal code, not shell expansion
# The classifier lives in lib/marker_check.py rather than inline: as a single
# `python3 -c` argument it grew past the Linux 131072-byte MAX_ARG_STRLEN cap and
# execve began failing with E2BIG (#557). A file has no such limit. The fallback
# below fails CLOSED -- a classifier that cannot run has decided nothing.
# Run as __main__ from cached bytecode: `python3 file` compiles the whole file again on every
# call, about half this step's CPU (#1314). Loaded by path, so lib/ is not on sys.path while the
# stdlib is imported. The source is read once. The only cache used is one that carries the hash
# of its source (PEP 552, checked): any other, or none, reads as out of date and is written again.
# The cached code itself is trusted as python trusts every module's: this verdict already rests on
# the cached code of shell_lex.py, which the classifier imports from the same directory. Whoever
# can write there can edit either, and gate-integrity.sh --check compares both with their sources.
MARKER_CHECK=$(printf '%s' "$INPUT" | python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
from importlib.util import MAGIC_NUMBER
__file__ = sys.argv[1]
with open(__file__, "rb") as f:
    src = f.read()
CHECKED = MAGIC_NUMBER + b"\3\0\0\0"
class ByContent(SourceFileLoader):
    damaged = False
    def get_data(self, path):
        if path == __file__:
            return src
        try:
            data = b"" if self.damaged else super().get_data(path)
        except OSError:
            data = b""
        return data if data.startswith(CHECKED) else CHECKED + bytes(8)
loader = ByContent("__main__", __file__)
try:
    code = loader.get_code("__main__")
except Exception:  # the cache has a sound header and a damaged body, or the source is bad
    loader.damaged = True
    code = loader.get_code("__main__")
exec(code, {"__name__": "__main__", "__file__": __file__})  # none of the names above, as from a file
' "$_GATE_LIBDIR/marker_check.py" 2>/dev/null || echo "BLOCK_CLASSIFIER_ERROR|exec")

MARKER_ACTION="${MARKER_CHECK%%|*}"
MARKER_TARGET="${MARKER_CHECK#*|}"

# Which tool is this, for the carve-out below ONLY. `_TOOL` is assigned only
# past the strict ceiling and with python3 present, so on the python3-absent path it is UNSET —
# and unset is not "some other tool", it is "unknown". Treating unknown as non-Bash
# let a genuine Bash call take the carve-out and pass unguarded, and a bare `$_TOOL`
# expansion would instead abort the shell under `set -u` before block_emit ran,
# leaving no decision at all (which the harness reads as ALLOW). So: identify the
# tool from the raw payload text when python3 could not.
#
# A substring match is crude, but it errs toward BLOCK, which is the safe direction
# here: a non-Bash payload that happens to contain this exact JSON fragment is merely
# over-blocked, and only while python3 is missing.
_TOOL_FOR_CARVEOUT="${_TOOL:-}"
if [ -z "$_TOOL_FOR_CARVEOUT" ]; then
    # Whitespace-tolerant: JSON permits `"tool_name" : "Bash"`, and a fixed-string
    # match on the compact spelling alone would let that variant read as "not Bash"
    # and take the carve-out.
    if [[ "$INPUT" =~ \"(tool_name|toolName)\"[[:space:]]*:[[:space:]]*\"Bash\" ]]; then
        _TOOL_FOR_CARVEOUT="Bash"
    fi
fi

# Fail-CLOSED (#557) — the classifier itself could not produce a verdict, so this
# gate knows NOTHING about the command. Both producers of this sentinel used to emit
# OK| (= ALLOW): the python catch-all handler, and the shell fallback for a python
# that never ran. The measured trigger was E2BIG on Linux (the classifier is passed
# as a single python3 -c argument and crossed the 131072-byte MAX_ARG_STRLEN cap),
# which allowed EVERY gated command with no diagnostic on stdout or stderr.
#
# Partial output followed by a failure. `$(cmd || echo fallback)` CONCATENATES the
# classifier's partial stdout with the fallback, so a classifier that printed `OK|`
# and then died yields `OK|BLOCK_CLASSIFIER_ERROR|exec` — and `%%|*` keeps `OK`,
# allowing the command. Checking for a newline is NOT enough: the partial write may
# carry none, and the two then concatenate on one line.
#
# A well-formed verdict is exactly one line containing exactly one pipe. Anything
# else is a fault, which also covers a partial write with no pipe at all (the
# concatenation then fails the allowlist below).
_MC_PIPES="${MARKER_CHECK//[^|]/}"
if [[ "$MARKER_CHECK" == *$'\n'* || "${#_MC_PIPES}" -ne 1 ]]; then
    MARKER_ACTION="BLOCK_CLASSIFIER_ERROR"
    MARKER_TARGET="partial"
fi

# Validate the verdict against an ALLOWLIST rather than checking for the empty case
# alone. The branches below match specific action names, so ANY value outside the
# known set — empty output, a truncated line, partial output followed by a crash,
# stray text on stdout — matches nothing and falls through to ALLOW. Recognising only
# the shapes the classifier can legitimately produce, and failing CLOSED on the rest,
# is the difference between "no marker found" and "no answer", which is the whole
# lesson of this bug. Keep in step with the print() sites in lib/marker_check.py.
case "$MARKER_ACTION" in
    OK | BLOCK_MARKER | BLOCK_MARKER_UNPARSED | BLOCK_MARKER_SCRIPT | BLOCK_UNSCANNABLE | BLOCK_CLASSIFIER_ERROR) ;;
    *)
        # Keep the offending value for the operator, bounded so a runaway classifier
        # cannot push an unbounded string into the block reason.
        MARKER_TARGET="$(printf '%s' "${MARKER_ACTION:-empty}" | head -c 80)"
        MARKER_ACTION="BLOCK_CLASSIFIER_ERROR"
        ;;
esac

if [ "$MARKER_ACTION" = "BLOCK_CLASSIFIER_ERROR" ] \
   && ! { [ "$MARKER_TARGET" = "exec" ] && [ "$_TOOL_FOR_CARVEOUT" != "Bash" ] \
          && ! command -v python3 >/dev/null 2>&1; }; then
    # The one carve-out, deliberately narrow: python3 ENTIRELY ABSENT for a NON-Bash
    # tool. That is an environment fault with an existing policy further up (block
    # only while a review is pending), so a machine without python3 is not bricked
    # for every file write.
    #
    # It does NOT extend to Bash. The classifier is what enforces the UNCONDITIONAL
    # protections — direct helper invocation, writes to the lease ledger and bypass
    # log — which apply whether or not a review is pending. Waving Bash through when
    # the classifier cannot run would leave exactly the marker-forgery hole those
    # guards exist to close.
    #
    # Everything else blocks: the classifier failed to produce a usable verdict (it
    # raised, died mid-output, printed nothing, or printed something unrecognized).
    # That is the shape that silently allowed every gated command on Linux.
    block_emit "BLOCKED (fail-closed): the pre-implementation gate could not run its command classifier ($MARKER_TARGET), so it cannot tell whether this command is permitted.

This is an infrastructure fault in the gate, NOT a judgement about your command.

The classifier is hooks/gate-scripts/lib/marker_check.py. A fault of 'exec' means python could not run it (check the file exists and is readable); 'partial' means it produced no verdict at all (a truncated or damaged copy). Any other value is the exception class it raised — re-run the gate with the '2>/dev/null' removed from that invocation to see the traceback.

Do NOT work around this by creating a skip file: it is a user-only escape hatch, and the gate is currently blind rather than merely strict."
    # Same single-decision contract the sibling fail-closed branch observes: emit ONE
    # verdict and stop. Falling through would continue into normal classification,
    # emit a second JSON decision, and could spend an armed skip-lease use on a
    # command that was already blocked.
    exit 0
fi

# Fail-CLOSED fallback block (#365) — the command could not be PARSED (unbalanced
# quote / dangling escape), so the detector cannot tell a marker WRITE from a mere
# MENTION and blocks on the raw substring. Same decision as BLOCK_MARKER, different
# TRUTH: asserting "you tried to write a marker" here is often simply false, and the
# generic message sent operators hunting for a write that never existed.
#
# The realistic trigger is prose, not a forge: a possessive apostrophe inside a
# heredoc commit message that documents a bypass ("the operator's skip file"). Bash
# does no quote processing in a heredoc BODY, but this gate models the body as shell
# source, so one apostrophe opens a quote that never closes. Deciding data-vs-source
# properly needs a real shell parser (quoted vs unquoted delimiters change expansion;
# wrappers/pipelines/later commands change the consumer), and building one INSIDE the
# forge detector was tried and rejected: every iteration opened a new segment-split
# bypass. Naming the cause precisely costs nothing and stays fail-closed.
if [ "$MARKER_ACTION" = "BLOCK_MARKER_UNPARSED" ]; then
    block_emit "BLOCKED (fail-closed): this command could not be parsed — it has an unbalanced quote or a dangling escape — and its text mentions the gate marker ($MARKER_TARGET).

Nothing was necessarily being written. Because the command is unparseable, the gate cannot distinguish a marker WRITE from a mere MENTION, so it blocks.

If you are only NAMING the marker in text (a commit message, a heredoc, an echo), the usual cause is an apostrophe in prose inside a heredoc body — bash treats a heredoc body as literal text, but this gate parses it as shell source. Any of these clears it:
  - rephrase to avoid the literal filename (say \"the operator-created skip file\")
  - use: git commit -m \"...\" instead of a heredoc (a quoted -m argument parses fine)
  - balance the quotes in the body

If you ARE trying to write a marker: gate markers are written by review infrastructure after a genuine review pass. Writing them manually forges compliance. Run /litmus or /blueprint-review instead.

Note: a block here does NOT consume a skip file — but an earlier gate in the SAME tool call may already have, which is why a retry can fail with a different gate's message. Do NOT create or re-touch a skip file yourself: it is a user-only escape hatch. If the user is bypassing a gate, ask them to re-create it in their terminal before you retry."
    exit 0
fi

if [ "$MARKER_ACTION" = "BLOCK_MARKER" ]; then
    # Breadcrumb back to the legitimate writer. A Claude that went off-script
    # (direct redirect instead of the trusted wrapper) lands here; without a
    # pointer to the real command it tends to reach for the skip file instead.
    WRITER_HINT=""
    case "$MARKER_TARGET" in
        pr-review-passed.local)
            WRITER_HINT="
To write this marker correctly: finish the PR deep review, then run the trusted wrapper (it computes the diff hash and writes the marker — direct writes stay blocked by design):
  /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/run-review-loop.sh\" --write-pr-marker" ;;
        litmus-passed.local)
            WRITER_HINT="
This marker is written automatically when the /litmus commit review passes — re-run the review loop to completion instead of writing it by hand." ;;
        pr-backstop-verdict.local.json)
            WRITER_HINT="
This is the PR security/bugs backstop artifact. It is written ONLY by --run-backstop, which dispatches the read-only backstop as a captured claude -p subprocess and pipes the result to an internal strict writer (re-derives the diff hash, fails closed on stale/bad input). There is no manual writer subcommand — that would let the verdict be forged by hand (#350):
  /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/run-review-loop.sh\" --run-backstop" ;;
        pr-codex-lead.local.json)
            WRITER_HINT="
This is the PR Codex-lead artifact. It is written ONLY by the litmus PR review, inline on an actual Codex PASS — there is no manual writer subcommand (that would let a PASS be forged without a review). Re-run the PR review to (re)produce it:
  LITMUS_MODE=pr /bin/bash -p \"\${BUSDRIVER_PLUGIN_ROOT:-\${CLAUDE_PLUGIN_ROOT}}/skills/litmus/scripts/run-review-loop.sh\"" ;;
    esac
    # CHR-40 / #1180 — the merge-path files are the user's, not a review's output, so the
    # review wording and the skip-litmus pointer below do not apply. No path is printed:
    # each file's reader resolves its own location (skills/pr-grind/SKILL.md).
    _OPTIN=""
    case "$MARKER_TARGET" in
        skip-pr-grind.local)
            _OPTIN="This is the user's pre-merge escape hatch. Run /pr-grind to clear the merge gate. Only the user creates this file, in their own terminal; it is valid from 30s after creation." ;;
        .merge-bypass-pending.local)
            _OPTIN="This is the pre-merge gate's record of a skip-pr-grind.local use. The pre-merge and post-merge hooks write and consume it; there is nothing to do by hand." ;;
        pr-grind-clean.local)
            _OPTIN="This is pr-grind's clean marker. Only scripts/pr-grind-clean-marker.sh writes it, at the end of /pr-grind, after re-checking the reviewer acks; run /pr-grind. To remove an untracked one, run design-clear.sh --skip pr-grind-clean.local; a tracked one is removed from the repository and from disk, then committed (untracking it leaves a copy the gate honours), never drained." ;;
        skip-baseref-check.local|pr-grind-auto-admin-solo.local)
            _OPTIN="This is the user's per-repo pr-grind opt-in, which is consent only the user gives. Only the user creates or removes it, in their own terminal; skills/pr-grind/SKILL.md says where it lives." ;;
    esac
    if [ -n "$_OPTIN" ]; then
        block_emit "BLOCKED: Cannot create, change or delete $MARKER_TARGET.
$_OPTIN"
        exit 0
    fi
    block_emit "BLOCKED: Cannot write to gate marker file ($MARKER_TARGET) directly.
Gate markers are written by review infrastructure after a genuine review pass.
Writing them manually forges compliance. Run /litmus or /blueprint-review instead.${WRITER_HINT}
If you need to skip review, ask the user to run: touch $(git rev-parse --show-toplevel 2>/dev/null || echo '.')/$STATE_DIR/skip-litmus.local"
    exit 0
fi

if [ "$MARKER_ACTION" = "BLOCK_UNSCANNABLE" ]; then
    block_emit "BLOCKED: this command is too large or too deeply nested for the gate to determine whether it invokes a gate-state helper.
The check that guards those helpers runs on EVERY command, not only while a review is pending, so a scan it could not finish is refused rather than assumed safe.
Split the command into smaller ones, or write long content to a file instead of passing it inline."
    exit 0
fi

if [ "$MARKER_ACTION" = "BLOCK_MARKER_SCRIPT" ]; then
    block_emit "BLOCKED: Cannot call $MARKER_TARGET directly.
This script is internal to the review loop and should only be invoked by run-review-loop.sh after a genuine review pass.
Run /litmus instead."
    exit 0
fi

# ── Design-review pending? (ADR-A/C — replaces the CWD-relative marker check) ──
# Anchor = the target file's dir (resolves the file's OWN worktree common-dir, so
# a Write in a linked worktree sees the shared marker), else the hook cwd. All
# linked worktrees share one common-dir, so any in-repo anchor yields the same set.
#
# #347 item 2b — "Bash-write effective-directory resolution" (was DEFERRED §2/§9):
# a Bash tool call has no file_path, so the anchor was the payload cwd. A command that
# changes directory inline (`cd /other-repo && > src/impl.sh`) then wrote in the WRONG
# repo relative to the checked anchor. The inline python imports the shared best-effort
# effective_cwd() parser (gitcmd_detect.py) and anchors the Bash case on the directory
# the write LANDS in, honoring a leading `cd` when it can resolve one confidently. This
# is BEST-EFFORT accuracy, NOT fail-closed: an unresolvable/ambiguous cd falls back to
# the payload cwd (the pre-existing cd-blind anchor — never worse). Perfect static cd
# resolution is undecidable, so a fail-closed promise here is an unwinnable arms race
# (ADR 0021); item 1's fail-closed is on the ARM, a filesystem fact, not cd parsing.
# shellcheck disable=SC2016  # python3 -c program; $/quotes are literal code
_MK_ANCHOR="$(printf '%s' "$INPUT" | python3 -I -c '
import sys
sys.path[:] = [p for p in sys.path if p not in ("", ".")]
# argv[1] is the TRUSTED gate lib dir (BASH_SOURCE-derived). Prepend it AFTER the
# CWD scrub so a repo-planted gitcmd_detect.py cannot hijack the import; -I already
# ignores PYTHONPATH and site.
sys.path.insert(0, sys.argv[1])
import json, os
try:
    from gitcmd_detect import effective_cwd
except Exception:
    effective_cwd = None
def existing(a):
    a = os.path.abspath(a)
    # The target file (and its parent dirs) may not exist yet — walk up to the
    # deepest EXISTING ancestor so git -C can resolve the repo (§11 / ADR-B). A
    # non-existent anchor would make git fail and the gate fall-OPEN as ENOREPO.
    while a and a != os.path.dirname(a) and not os.path.isdir(a):
        a = os.path.dirname(a)
    return a or "."
def write_extras(cmd):
    # #1081: the repositories a Bash command writes into by ABSOLUTE path, other than
    # the primary one. BEST-EFFORT (ADR 0021), like the cd resolution: a shape
    # it cannot finish inside its bounds contributes nothing more, which is the
    # pre-#1081 verdict, never a block of its own. The bounds stay because this hook
    # has a 5s timeout whose expiry reads as ALLOW, so an over-long scan would lose
    # the primary verdict too. KEEP the size cap IN STEP WITH the BASH_MOD size
    # check further down.
    # Returns (paths, complete): the LEXICAL paths, from the command text alone.
    # Nothing here touches the filesystem: a path on a stalled mount must not hold
    # the hook before the primary verdict is out. The background scan (_mk_scan)
    # resolves them, under its deadline. complete is False whenever a bound or a
    # failure cut the scan short, so the shell knows a destination may have gone
    # unchecked and does not let a skip lease vouch for the command (_MK_PARTIAL).
    if len(cmd) > 65536:
        return [], False
    from gitcmd_detect import write_anchors
    def is_write(seg):
        # git -C anchors only a git invocation that itself modifies files.
        from cmdword import is_file_mod
        return is_file_mod(seg)
    import signal
    class _Deadline(BaseException):
        """Not an Exception, so no `except Exception` inside the parsers can
        swallow it and spend the one-shot timer."""
    def _expired(*_):
        raise _Deadline
    signal.signal(signal.SIGALRM, _expired)
    signal.setitimer(signal.ITIMER_REAL, 1.5)
    out = []
    status = {}
    complete = True
    try:
        seen = set()
        for a in write_anchors(cmd, is_write, status):
            if a in seen:
                continue
            # A path holding a newline cannot travel on the line protocol below.
            if "\n" in a:
                complete = False
                continue
            # The scan checks at most 16 repositories; this bounds what it is
            # handed. Past it the scan is not complete; the first ones still count.
            if len(out) >= 256:
                complete = False
                break
            seen.add(a)
            out.append(a)
    except (Exception, _Deadline):
        complete = False                # keep what was found before the failure
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
    if status.get("incomplete"):
        complete = False
    return out, complete
extras = []
complete = True
try:
    d = json.load(sys.stdin)
    tool = d.get("tool_name", d.get("toolName", ""))
    inp = d.get("tool_input", d.get("toolInput", {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    cwd = d.get("cwd") or "."
    cmd = ""
    if tool == "Bash":
        cmd = inp.get("command", "") if isinstance(inp, dict) else ""
        # Best-effort: honor a resolvable leading `cd`, else the payload cwd. A missing
        # parser just means the pre-existing cd-blind anchor — no worse than before.
        eff = effective_cwd(cmd, cwd)[0] if effective_cwd is not None else cwd
        anchor = eff or cwd
    else:
        fp = inp.get("file_path", inp.get("filePath", "")) if isinstance(inp, dict) else ""
        # Resolve a RELATIVE file_path against the PAYLOAD cwd (where the write lands),
        # NOT the gate process CWD — otherwise a write with cwd=/other/repo and a
        # relative path would inspect the wrong repo and fast-allow despite that repo
        # having pending markers (litmus HIGH).
        if fp:
            target = fp if os.path.isabs(fp) else os.path.join(cwd, fp)
            anchor = os.path.dirname(target)
        else:
            anchor = cwd
    anchor = existing(anchor)
    # The primary anchor is settled above exactly as before #1081, so nothing the
    # extra scan does, or fails to do, can move it.
    if cmd:
        try:
            extras, complete = write_extras(cmd)
        except BaseException:
            extras, complete = [], False
    # Output: the extra-anchor count ("+" after it when the scan was cut short), one
    # extra per line, then the primary anchor, which may hold any byte.
    sys.stdout.write("%d%s\n%s%s" % (len(extras), "" if complete else "+",
                                     "".join(a + "\n" for a in extras), anchor))
except Exception:
    sys.stdout.write("0+\n.")
' "$_GATE_LIBDIR" 2>/dev/null || printf '0+\n.')"
# Split "<N>[+]\n<extra>\n...<primary>". "+" (or a python failure, or a malformed
# reply) means the scan is incomplete: _MK_PARTIAL, so no skip lease vouches for the
# command. A malformed reply also carries no extras and falls back to the "." anchor,
# as a python failure always has.
_MK_EXTRA=""
_MK_PARTIAL=0
_MK_N="${_MK_ANCHOR%%$'\n'*}"
case "$_MK_N" in
    *+) _MK_PARTIAL=1; _MK_N="${_MK_N%+}" ;;
esac
case "$_MK_N" in
    ''|*[!0-9]*) _MK_ANCHOR="."; _MK_PARTIAL=1 ;;
    *)  _MK_ANCHOR="${_MK_ANCHOR#*$'\n'}"
        while [ "$_MK_N" -gt 0 ]; do
            case "$_MK_ANCHOR" in *$'\n'*) ;; *) _MK_ANCHOR="."; _MK_EXTRA=""; _MK_PARTIAL=1; break ;; esac
            _MK_EXTRA="$_MK_EXTRA${_MK_ANCHOR%%$'\n'*}"$'\n'
            _MK_ANCHOR="${_MK_ANCHOR#*$'\n'}"
            _MK_N=$((_MK_N - 1))
        done ;;
esac
[ -n "$_MK_ANCHOR" ] || _MK_ANCHOR="."

# #347 item 1 — fail-closed PRE-ARM, BEFORE the pending fast-reject. A NEW design doc
# is written into a repo where nothing is pending yet, so the "nothing pending → exit 0"
# fast-reject below would allow it WITHOUT arming (the arm would fall to the PostToolUse
# detector, which cannot block — the residual we close). So detect a Write/Edit/MultiEdit
# design-doc target here and arm-or-block it up front. The doc's own write is always
# exempt from the impl-block, so this branch exits after arming either way. The grammar
# mirrors the detector (check-design-document.sh) VERBATIM — a mismatch would deadlock a
# review on the doc it waits for. Bash-redirect design-doc creation is NOT handled here
# (stays PostToolUse best-effort — documented residual).
_DESIGN_FP=""
# A JSON "Write", "Edit" or "MultiEdit" is spelled out or holds a backslash-u escape.
if [[ "$INPUT" == *Write* || "$INPUT" == *Edit* || "$INPUT" == *'\u'* ]]; then
# shellcheck disable=SC2016  # python3 -c program; $ and quotes are literal code
_DESIGN_FP="$(printf '%s' "$INPUT" | python3 -I -c '
import sys
sys.path[:] = [p for p in sys.path if p not in ("", ".")]
import json, os, re
try:
    d = json.load(sys.stdin)
    tool = d.get("tool_name", d.get("toolName", ""))
    if tool not in ("Write", "Edit", "MultiEdit"):
        raise SystemExit
    inp = d.get("tool_input", d.get("toolInput", {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    if not isinstance(inp, dict):
        raise SystemExit
    fp = inp.get("file_path", inp.get("filePath", ""))
    if not fp and tool == "MultiEdit":
        eds = inp.get("edits", [])
        if isinstance(eds, list) and eds and isinstance(eds[0], dict):
            fp = eds[0].get("file_path", eds[0].get("filePath", ""))
    if not fp:
        raise SystemExit
    cwd = d.get("cwd") or "."
    norm = os.path.normpath(fp if os.path.isabs(fp) else os.path.join(cwd, fp))
    sd = os.environ.get("BUSDRIVER_STATE_DIR", ".claude")
    if (re.search(r"(^|/)(PLAN|DESIGN|ARCHITECTURE)[^/]*\.md$", norm, re.I)
            or re.search(r"(^|/)(" + re.escape(sd) + r"|docs)/([^/]+/)*(plans|specs)/.*\.md$", norm)):
        # Emit "<tool> <abspath>". The abspath is the payload-cwd-resolved `norm` (NOT the
        # raw fp): _design_prearm_or_block re-resolves via gate_marker_norm_path (cd+pwd -P),
        # which for a RELATIVE fp would use the gate PROCESS cwd — a possibly different repo.
        # The tool lets the pre-arm mirror the detector: a Write RE-ARMS even a reviewed doc
        # (a rewrite re-opens review), while an Edit/MultiEdit of a reviewed doc is left alone.
        sys.stdout.write(tool + " " + norm)
except Exception:
    pass
' 2>/dev/null || true)"
fi
if [ -n "$_DESIGN_FP" ]; then
    # "<tool> <abspath>" — tool is the first word, abspath the rest (may contain spaces).
    _DF="${_DESIGN_FP#* }"; _DT="${_DESIGN_FP%% *}"
    # Only PRE-ARM a path that is a design doc BOTH lexically AND physically — a symlinked
    # `docs/plans -> src` parent must not let `docs/plans/impl.md` (physically src/impl.md)
    # be armed/exempted. If it's a real design doc, arm-or-block, then FALL THROUGH: the
    # WRITE_EDIT exemption below uses the SAME gate_design_doc_exempt check to make the
    # exit-0 decision (one physical grammar, no duplication). A symlink-escape write is not
    # pre-armed here and falls through to the normal gate → blocked if a review is pending.
    # `|| _DDE=$?` (not `; _DDE=$?`): a bare non-zero return would trip `set -e` (the ERR
    # trap) before the assignment; the OR-list form suppresses that and captures the code.
    _DDE=0; gate_design_doc_exempt "$_DF" "$STATE_DIR" || _DDE=$?
    if [ "$_DDE" = "0" ]; then
        _design_prearm_or_block "$_DF" "$_DT" || exit 0   # arm-failure block on stdout
    elif [ "$_DDE" = "2" ]; then
        # Cannot verify design-doc-ness (marker helper unavailable) AND cannot arm →
        # fail-CLOSED: block rather than silently lose the review requirement.
        block_emit "BLOCKED (fail-closed): the design-review marker helper is unavailable, so this write to a possible design document can be neither verified nor armed. Restore hooks/gate-scripts/lib/marker_ops.py and python3, then retry. If the user wants to bypass: create $STATE_DIR/skip-design-review.local in their terminal."
        exit 0
    fi
    # _DDE=1 (not a design doc) → fall through to the normal gate.
fi

# One anchor's verdict into _MK_CODE (0 none / 1 pending / 2 enumerate-or-list failure).
_MK_RECS=""
_MK_RECS_MADE=0
_mk_recs_init() {
    if [ "$_MK_RECS_MADE" = "0" ]; then
        _MK_RECS_MADE=1
        _MK_RECS="$(mktemp 2>/dev/null)" || _MK_RECS=""
        [ -z "$_MK_RECS" ] || trap 'rm -f "$_MK_RECS" 2>/dev/null || true' EXIT
    fi
}
_mk_classify() {
    _MK_CODE=0
    _MK_WROTE=0
    # Hot-path fast reject: a pure-shell probe (no python3 fork) approves the common
    # "nothing pending" case immediately, keeping benign edits cheap on the 5s budget.
    if gate_marker_pending_pureshell "$1"; then
        return 0
    fi
    # Maybe pending → the authoritative classifier builds the NUL records + exact code.
    # A bash var cannot hold NUL, so STREAM the records via a temp file and capture the
    # exit separately (ADR-C).
    _mk_recs_init
    if [ -n "$_MK_RECS" ]; then
        _MK_WROTE=1
        gate_marker_pending "$1" >"$_MK_RECS" 2>/dev/null || _MK_CODE=$?
    else
        # mktemp failed — NEVER fall back to a predictable path (a pre-placed symlink
        # there would be truncated/clobbered). Take the decision without records; the
        # block message degrades to a generic line.
        gate_marker_pending "$1" >/dev/null 2>&1 || _MK_CODE=$?
    fi
}
_mk_classify "$_MK_ANCHOR"
# #1081 — other repositories, and whose lease.
#
# A skip lease is read from the hook's OWN working directory ($STATE_DIR is relative),
# so it was armed for the pending review of THAT repository (L) and covers a gated
# write only into it, or into a linked worktree sharing its markers (one git common
# dir, one marker set). A command whose write lands under ANOTHER repository's pending
# review -- through a leading cd (the primary anchor) or an absolute path (the extras
# listed above) -- is not what it was armed for: _MK_CROSS then refuses the lease, and
# that repository becomes the anchor the block reports on. Every pending repository
# the command reaches is weighed, so a pending L among them cannot vouch for another.
# Any doubt counts as another repository: an unreadable marker dir, a hook cwd outside
# any repository, or a scan that did not finish.
#
# The scan runs in a background subshell under a HARD deadline. Its git and marker
# probes cannot be interrupted from inside, and this hook has a 5s timeout whose expiry
# emits nothing -- read by the harness as ALLOW -- so a stalled probe must never stand
# between the primary verdict, already known here, and its emission. Past the deadline
# the subshell is killed and the scan counts as cut: the extras go unchecked (the
# pre-#1081 verdict, best-effort like the scan that listed them) and no lease is used.
# `probed` is 1 when the records file may no longer hold the repository the block
# will report on, so the foreground empties it rather than show another repo's list.
_mk_scan() {   # <private dir>: writes <dir>/r -- done cross hitcode probed partial hit, one per line
    local ldir pdir adir a k s dup unsure=0 cross=0 hit="" hitcode=0 probed=0 partial=0
    local -a seen=()
    # Published atomically (rename inside the private dir) at every finding as well as
    # at the end, so a scan killed at the deadline still reports the pending repository
    # it had found. Only the final publication says done=1: an earlier snapshot never
    # passes for a scan that covered every destination.
    _mk_pub() {   # <dir> <done>
        printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$2" "$cross" "$hitcode" "$probed" "$partial" "$hit" >"$1/t" \
            && mv -f "$1/t" "$1/r"
    }
    ldir="$(gate_marker_dir "$PWD" 2>/dev/null)" || ldir=""
    pdir="$(gate_marker_dir "$_MK_ANCHOR" 2>/dev/null)" || pdir=""
    if [ "$_MK_PCODE" != "0" ] && { [ -z "$ldir" ] || [ "$pdir" != "$ldir" ]; }; then
        cross=1                 # the primary pending review is another repository's
    fi
    # The lexical paths to repository roots: through symlinks (a link, as the file
    # written or as a directory on the way, anchors on the worktree it reaches), up to
    # the deepest existing directory, to the directory git discovery would stop at --
    # without forking git.
    # Collapsed, so each repository is probed once; a path outside every repository
    # has no markers to check and is dropped, like the ENOREPO allow. The primary
    # repository is NOT pre-seeded: which one its probe reaches through a symlinked
    # cwd is up to that probe. The 16 others are counted below by marker directory,
    # as probed, so a linked worktree takes no slot beside the repository it shares
    # markers with; a 17th makes the scan incomplete. The resolver's own bound (64
    # roots) only caps the marker-directory lookups.
    # Streamed, one `r<root>` line as each resolves and `e1` (or `e0`, cut short) at the
    # end, so a lookup that stalls on a later path cannot take an earlier pending
    # repository with it: that one is classified, and published, first.
    if [ "$cross" = "0" ] && [ -n "$_MK_EXTRA" ]; then
        partial=1               # until the resolver says it finished
        # shellcheck disable=SC2016  # python3 -c program; $ and quotes are literal code
        while IFS= read -r a; do
            case "$a" in
                e1) partial=$unsure; continue ;;
                r?*) a="${a#r}" ;;
                *) continue ;;
            esac
            # The resolver found a .git here, so a lookup that fails -- even one that
            # says "not a work tree" -- leaves its markers unread: the scan is uncertain.
            adir="$(gate_marker_dir "$a" 2>/dev/null)" || { unsure=1; adir=""; }
            # The primary repository was classified already.
            if [ -n "$adir" ] && [ "$adir" = "$pdir" ]; then
                continue
            fi
            # A linked worktree of a repository already probed shares its markers: one
            # slot, one probe. Keys are compared whole and exactly ([ = ], no pattern),
            # and a marker directory never equals a bare root (the d/r prefix).
            if [ -n "$adir" ]; then k="d$adir"; else k="r$a"; fi
            dup=0
            for s in "${seen[@]+"${seen[@]}"}"; do
                if [ "$s" = "$k" ]; then dup=1; break; fi
            done
            [ "$dup" = "0" ] || continue
            # A 17th repository is left unchecked: partial stays 1.
            [ "${#seen[@]}" -lt 16 ] || break
            seen+=("$k")
            _mk_classify "$a"
            [ "$_MK_WROTE" = "0" ] || probed=1  # the records file now holds this repo's
            [ "$_MK_CODE" != "0" ] || continue
            if [ -z "$ldir" ] || [ "$adir" != "$ldir" ]; then
                cross=1         # another repository: decisive, and its records are fresh
                hit="$a"
                hitcode="$_MK_CODE"
                rm -f "$1/u"            # an earlier hit's list must not pair with this one
                _mk_pub "$1" 0
                # Its block message is rendered HERE, inside the deadline: the renderer
                # runs git in that repository, which must not stall the foreground.
                if [ "$_MK_WROTE" = "1" ] && [ -n "$_MK_RECS" ] && [ -s "$_MK_RECS" ]; then
                    gate_render_pending_records "$_MK_RECS" "$a" >"$1/v" 2>/dev/null \
                        && mv -f "$1/v" "$1/u"
                fi
                break
            fi
            if [ -z "$hit" ]; then
                hit="$a"        # L itself, by absolute path: keep looking for others
                hitcode="$_MK_CODE"
                _mk_pub "$1" 0
                if [ "$_MK_WROTE" = "1" ] && [ -n "$_MK_RECS" ] && [ -s "$_MK_RECS" ]; then
                    gate_render_pending_records "$_MK_RECS" "$a" >"$1/v" 2>/dev/null \
                        && mv -f "$1/v" "$1/u"
                fi
            fi
        done < <(printf '%s' "$_MK_EXTRA" | python3 -I -c '
import os, stat, sys
def look(p):
    # (its stat or None when it does not exist, sure). Any other failure (a
    # directory this hook may not search, where a privileged writer can) leaves the
    # destination unplaced: not sure, and read as absent so the walk still climbs to
    # the repository around it. realpath, isdir and exists would each read such a
    # failure as plainly absent.
    try:
        return os.stat(p), True
    except (FileNotFoundError, NotADirectoryError):
        return None, True
    except OSError:
        return None, False
def root(a):
    # (repository root or None, sure). The deepest existing directory is found on
    # the path AS WRITTEN, by the kernel resolution (stat); realpath, run first,
    # would resolve a link target `x/..` lexically even where x cannot be searched.
    # Only what the kernel just traversed is then resolved. A dangling link on the
    # way is followed (a write creates its target): its text is joined unnormalized,
    # so the kernel, not a lexical `..`, reads it, at most 40 links deep.
    sure, a, hops = True, os.path.abspath(a), 0
    while True:
        s, ok = look(a)
        sure = sure and ok
        # A link is followed even when its target cannot be searched (lstat reads
        # the link itself): the repository around the target is the one to find.
        if s is None and os.path.islink(a) and hops < 40:
            hops += 1
            a = os.path.join(os.path.dirname(a), os.readlink(a))
            continue
        if s is None and hops >= 40:
            sure = False
        if s is not None:
            # The kernel traversed all of it, so realpath reads it exactly: an
            # existing file (or a link to one) lives in its resolved directory.
            a = os.path.realpath(a)
            if not stat.S_ISDIR(s.st_mode):
                a = os.path.dirname(a)
            break
        if a == os.path.dirname(a):
            return None, sure
        a = os.path.dirname(a)
    while True:
        g, ok = look(os.path.join(a, ".git"))
        sure = sure and ok
        if g is not None:
            return a, sure
        if a == os.path.dirname(a):
            return None, sure
        a = os.path.dirname(a)
# The primary repository was classified already: it is not counted against the 64
# others (it is still emitted; the shell side skips it by its marker directory).
try:
    proot = root(sys.argv[1])[0] if len(sys.argv) > 1 and sys.argv[1] else None
except Exception:
    proot = None
n, seen, complete = 0, set(), True
for line in sys.stdin.read().split("\n"):
    if not line:
        continue
    try:
        r, sure = root(line)
    except Exception:
        complete = False
        continue
    complete = complete and sure
    if r is None or r in seen:
        continue
    if "\n" in r or (n >= 64 and r != proot):
        complete = False
        if "\n" in r:
            continue
        break
    seen.add(r)
    n += r != proot
    sys.stdout.write("r" + r + "\n")
    sys.stdout.flush()
sys.stdout.write("e1\n" if complete else "e0\n")
' "$_MK_ANCHOR" 2>/dev/null)
    fi
    _mk_pub "$1" 1
}
_MK_CROSS=0
_MK_CUT=0
_MK_HIT=""
_MK_HITCODE=0
_MK_PROBED=0
_MK_SPARTIAL=0
_MK_PCODE="$_MK_CODE"
_MK_PANCHOR="$_MK_ANCHOR"
_MK_URENDER=""
_MK_FROM_SCAN=0
if [ "$_MK_PCODE" != "0" ] || [ -n "$_MK_EXTRA" ]; then
    _MK_CUT=1
    _mk_recs_init
    # A private directory (mktemp -d, mode 0700) for the scan's files: nothing in it
    # can be pre-placed by another user of the shared temp dir.
    _MK_SCAN="$(mktemp -d 2>/dev/null)" || _MK_SCAN=""
    # SECONDS counts whole seconds from hook start, so the scan ends before ~3s of
    # the 5s have passed, leaving the rest for the verdict. Bash imports SECONDS from
    # the environment, which the registration's `env -i` empties (a test may preset
    # it); a non-count is reset rather than trusted, before the guard compares it.
    case "$SECONDS" in ''|*[!0-9]*) SECONDS=0 ;; esac
    if [ -n "$_MK_SCAN" ] && [ "$SECONDS" -lt 2 ]; then
        # Its own process group (set -m, for this one spawn), so the kill below takes
        # the git and marker probes it started with it rather than orphaning them.
        # stdout/stderr to /dev/null: nothing it leaves may hold this hook's stdout.
        set -m
        ( _mk_scan "$_MK_SCAN" ) >/dev/null 2>&1 &
        _MK_PID=$!
        set +m
        while kill -0 "$_MK_PID" 2>/dev/null && [ "$SECONDS" -lt 2 ]; do
            sleep 0.05
        done
        if kill -0 "$_MK_PID" 2>/dev/null; then
            # KILL, not TERM: the wait below must not depend on the scan agreeing to exit.
            kill -KILL -- "-$_MK_PID" 2>/dev/null || kill -KILL "$_MK_PID" 2>/dev/null || true
        else
            _MK_CUT=0
            # The scan can finish (a decisive hit breaks its read loop) while the
            # resolver it started is still blocked in a lookup: the rest of its group
            # goes too. No bare-pid fallback here, as that pid may have been reused.
            kill -KILL -- "-$_MK_PID" 2>/dev/null || true
        fi
        # A process blocked in an uninterruptible lookup (a hung disk) takes SIGKILL
        # only when that lookup returns, so it is waited for a bounded half second at
        # most: an unbounded wait could outlast the hook's timeout, which reads as
        # ALLOW even for the primary repository's own pending review. Nothing is lost
        # by going on: the scan publishes by rename, and a killed one writes nothing.
        _MK_W=0
        while kill -0 "$_MK_PID" 2>/dev/null && [ "$_MK_W" -lt 10 ]; do
            sleep 0.05
            _MK_W=$((_MK_W + 1))
        done
        kill -0 "$_MK_PID" 2>/dev/null || wait "$_MK_PID" 2>/dev/null || true
        # Read what the scan published, finished or not: a pending repository it found
        # before the deadline still counts. It is complete only if it says done.
        _MK_DONE=0
        if [ -s "$_MK_SCAN/r" ] && { IFS= read -r _MK_DONE && IFS= read -r _MK_CROSS \
                && IFS= read -r _MK_HITCODE && IFS= read -r _MK_PROBED \
                && IFS= read -r _MK_SPARTIAL && IFS= read -r _MK_HIT; } <"$_MK_SCAN/r"; then
            case "$_MK_DONE$_MK_CROSS$_MK_HITCODE$_MK_PROBED$_MK_SPARTIAL" in
                *[!0-9]*|'') _MK_DONE=0; _MK_CROSS=0; _MK_HIT="" ;;
            esac
        else
            _MK_DONE=0
            _MK_CROSS=0
            _MK_HIT=""
        fi
        [ "$_MK_DONE" = "1" ] || _MK_CUT=1
        [ "$_MK_SPARTIAL" != "1" ] || _MK_PARTIAL=1
        if [ -f "$_MK_SCAN/u" ]; then
            _MK_URENDER="$(cat "$_MK_SCAN/u" 2>/dev/null)" || _MK_URENDER=""
        fi
    fi
    [ -z "$_MK_SCAN" ] || rm -rf "$_MK_SCAN" 2>/dev/null || true
    if [ "$_MK_CUT" = "1" ]; then
        _MK_PROBED=1            # the records file may hold a killed probe's output
    fi
fi
_MK_REREAD=0
if [ "$_MK_CROSS" = "1" ] && [ -n "$_MK_HIT" ]; then
    _MK_ANCHOR="$_MK_HIT"
    _MK_CODE="$_MK_HITCODE"
    _MK_FROM_SCAN=1             # its message was rendered by the scan, or not at all
elif [ "$_MK_PCODE" != "0" ]; then
    _MK_ANCHOR="$_MK_PANCHOR"
    _MK_CODE="$_MK_PCODE"
    _MK_REREAD="$_MK_PROBED"
elif [ -n "$_MK_HIT" ]; then
    _MK_ANCHOR="$_MK_HIT"
    _MK_CODE="$_MK_HITCODE"
    _MK_FROM_SCAN=1             # rendered by the scan when it found it, or not at all
else
    _MK_CODE=0
fi
# A later probe may have overwritten the chosen anchor's records. Reading them again
# would be one more unbounded probe, so they are emptied and the block message falls
# back to its generic pending line.
if [ "$_MK_REREAD" = "1" ] && [ -n "$_MK_RECS" ]; then
    : >"$_MK_RECS"
fi
# A scan cut short -- by the deadline here or by a bound in the python scan above --
# may have missed another repository: no lease then.
_MK_DOUBT=0
if { [ "$_MK_CUT" = "1" ] || [ "$_MK_PARTIAL" = "1" ]; } && [ "$_MK_CODE" != "0" ]; then
    [ "$_MK_CROSS" = "1" ] || _MK_DOUBT=1
    _MK_CROSS=1
fi
if [ "$_MK_CODE" = "0" ]; then
    rm -f "$STATE_DIR/.impl-gate-block-count.local" 2>/dev/null || true
    exit 0
fi

# ── F10 staleness auto-expiry REMOVED (F11) ───────────────────────────
# Design review state now persists across sessions unconditionally.
# Previously, state older than DESIGN_REVIEW_STALE_HOURS was auto-expired
# here, creating a session-boundary gap where reviews silently disappeared.
# SessionStart (load-orchestrator.sh) still warns about stale state for UX.
# Escape hatch: $STATE_DIR/skip-design-review.local (user-created only).

# ── Skip override: a LEASE, not a single use (#519 item 3) ────────────
# Defined here (where the old single-use block lived) but INVOKED far below, only
# once a write is known to be genuinely gated. Two changes from the old block:
#
#   1. LEASED, not consumed-on-first-use. The unit of work is a PLAN, not a write:
#      implementing one approved sub-plan takes ~10 gated writes, so a single-use
#      hatch cost ~10 operator `touch` cycles with a mandatory 30s wait each. That
#      pressure pushed operators toward the WORSE exit — deleting marker tokens,
#      i.e. destroying the gate's own audit trail. An escape hatch too expensive to
#      use correctly is one that gets used incorrectly. One `touch` now authorizes
#      $LEASE_MAX_USES gated writes inside a $LEASE_MAX_AGE window, and EVERY use
#      appends to bypass-log.jsonl — strictly MORE audit signal than before, where
#      the pressure-release valve was an unlogged `rm`.
#
#   2. Bounded in time as well as count. The old file had no maximum age, so a
#      forgotten skip stayed armed indefinitely (the hazard #516 records for the
#      sibling litmus skip). The lease now expires.
#
# UNCHANGED, deliberately: the >=30s anti-self-bypass check and the #325
# repo-controlled rejection. Both are sound; #519 explicitly did not propose
# weakening either, and a lease does not need them relaxed — it re-checks the
# ORIGINAL file's mtime on every use, so an agent cannot extend a lease by
# re-touching (that resets the counter but also resets the 30s clock, which then
# rejects). Only a genuine operator touch, waited out, opens a new lease.
# Consumed by sourced skip_lease_consume.sh (shellcheck cannot see cross-file use).
# shellcheck disable=SC2034
LEASE_MAX_USES=20
# shellcheck disable=SC2034
LEASE_MAX_AGE=3600
# shellcheck disable=SC2034
_SKIP_FILE="$STATE_DIR/skip-design-review.local"
# #681 — WHY a lease was refused, for the generic block to lead with. The three
# structural refusals below all `return 1` (correctly: they fall through to the
# normal block), but that made them indistinguishable from "no skip file at all",
# so the operator was told to run /blueprint-review — which cannot clear any of
# them — and re-touched a lease that was never spent. Behaviour is unchanged;
# only the reporting is. Empty means "no skip file was involved".
# Initialized here, not inside the function: the script runs under `set -u` and an
# ERR trap, so an unset expansion at the block site would emit the trap's own
# generic message — the exact failure this fixes.
_LEASE_REFUSAL=""
# Disambiguates the two causes that share `*)`. lease_slot.py exits 1 for every
# internal error AND the shell sets _CLAIM_RC=1 when the helper cannot be opened,
# so the exit code alone cannot tell "helper missing" from "could not record".
# It rides on the EXISTING discriminator (the `-f` test and the post-exit
# openability probe), inheriting that probe's known race: a helper deleted after a
# genuinely-exhausted run reads as unavailable, and one restored before the probe
# reads as exhausted. Both were already mis-classified before this flag existed —
# it only labels the outcome the gate had already chosen. Narrowing the race means
# having lease_slot.py report its own reason, which is a contract change to the
# helper, not a patch here (see #681).
_LEASE_HELPER_UNAVAILABLE=0
# DISARMING IS NOT DONE HERE. lease_slot.py removes a refused skip file itself, through
# the O_NOFOLLOW component walk, at the dir fd it has already validated. A shell `rm -f`
# resolves the path afresh and follows a symlinked INTERMEDIATE component of the
# repo-influenced state dir, so it could delete outside the repository — and it runs
# BEFORE lease_slot.py validates anything, so the later safe resolution cannot undo it.
# A `--unlink <dir> <name>` subcommand was the first fix and was worse: it took any
# slash-free basename, so anything reaching it could delete the protected audit log.
# Per-use lease slots live as immutable <mtime>.<n> directories in here, never
# as a mutable counter file — see the claim block below for why.
# Referenced only in messages/tests; every real operation on the ledger goes through
# lease_slot.py, which resolves the path with O_NOFOLLOW at each component rather than
# by string join.
# shellcheck disable=SC2034
_LEASE_DIR="$STATE_DIR/.skip-design-review-lease.d"

# Shared consumer — same function the pre-commit Gate 1 path reuses (#852).
# shellcheck source=lib/skip_lease_consume.sh disable=SC1091
source "$_GATE_LIBDIR/skip_lease_consume.sh"

# (env-based SKIP_DESIGN_REVIEW removed — issue #325; use the .local skip file. ADR 0016.)

# ── Parse tool type and relevant input ─────────────────────────────────
# Returns: WRITE_EDIT|<file_path>  or  BASH_MOD|<command>  or  SAFE|
# NOTE: Python block uses single-quoted shell string to avoid bash 3.2
# quote-matching issues with $(...)  — all Python strings use double quotes.
# F7 fix: Strip fd-to-fd redirects (2>&1, >&2) before file-redirect detection.
# F8 fix: Allow review infrastructure scripts (blueprint-review, litmus)
# to run even when design docs are unreviewed — prevents circular dependency.
# shellcheck disable=SC2016  # python3 -c string uses '\'' idiom intentionally
PARSED=$(printf '%s' "$INPUT" | python3 -I -c '
import sys
sys.path[:] = [p for p in sys.path if p not in ("", ".")]
# argv[1] is the TRUSTED gate lib dir (BASH_SOURCE-derived; -I already ignores
# PYTHONPATH/site). The deliberation-dispatcher exemption (#484) lives there —
# it recognizes a dispatcher by its literal plugin script path (see delib_gate.py
# for why operand validation is deliberately NOT attempted). Import failure
# leaves is_exempt=None → the dispatcher falls through to BASH_MOD (fail-CLOSED:
# a missing lib blocks, never allows).
sys.path.insert(0, sys.argv[1])
import json, re, os
try:
    from delib_gate import is_exempt
except Exception:
    is_exempt = None
# #519 item 4 — token-level file-mod classification. Import failure leaves it None
# and the raw-string regexes below run instead, i.e. the pre-#519 behaviour, which
# is strictly WIDER (blocks more). A missing lib can therefore never fail-OPEN here.
try:
    from cmdword import is_file_mod
except Exception:
    is_file_mod = None
# #1093: the heredoc-free texts for the redirect check. Missing, it is None, and the
# check then blocks every command that could hold a heredoc.
try:
    from cmdword import heredoc_frees
except Exception:
    heredoc_frees = None
# #1101: the redirect check reads each text again through cmdword.redirect_view. Missing, it
# is None, and the check then blocks every command holding an apostrophe or a hash.
try:
    from cmdword import redirect_view
except Exception:
    redirect_view = None
# #1631: the raw text with a quoted > masked. Missing, a > in double quotes blocks as before.
try:
    from cmdword import mask_quoted_gt
except Exception:
    mask_quoted_gt = lambda c: c
try:
    d = json.load(sys.stdin)
    tool = d.get("tool_name", d.get("toolName", ""))
    inp = d.get("tool_input", d.get("toolInput", {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    if tool in ("Write", "Edit", "MultiEdit"):
        print("WRITE_EDIT|" + inp.get("file_path", inp.get("filePath", "")))
    elif tool == "Bash":
        cmd = inp.get("command", "")
        # KEEP IN STEP WITH cmdword._MAX_CMD_CHARS. Classifying a command costs time
        # linear in its length even after the token budgets bound the quadratic part, and
        # this hook is registered with a 5s timeout whose expiry emits NO decision -- read
        # by the harness as allow. So size is checked FIRST, before any parsing, and an
        # oversized command is called a modification without being read. Fail CLOSED: the
        # padding is attacker-chosen, so anything cleverer here can be aimed.
        if len(cmd) > 65536:
            print("BASH_MOD|" + cmd[:500])
            sys.exit(0)
        # MUST stay in step with cmdword.FILE_MOD_PATTERNS: this list is the
        # import-failure fallback, so a verb missing here fails OPEN on exactly the
        # damaged-installation path the comment below promises is fail-CLOSED.
        FILE_MOD_PATTERNS = [
            # `sed` WHOLE, matching cmdword.FILE_MOD_PATTERNS. The classifier blocks
            # arrangements `\bsed\s+-i` cannot see -- `sed -f -- -i file` writes in
            # place, because the `--` is the script operand of -f -- and this list is
            # the import-failure stand-in, so it has to be the WIDER of the two.
            r"\bsed\s",
            r"\btee\s",
            r"\bpatch\s",
            r"\bcp\s",
            r"\bmv\s",
            r"\brm\s",
            r"\bln\s",
            r"\binstall\s",
            r"\btruncate\s",
            r"\bunlink\s",
            r"\brmdir\s",
            r"\bdd\s",
            # `git` WHOLE, not per-subcommand. This list is the damaged-installation
            # fallback and its one job is to be WIDER than the classifier it stands in
            # for; the classifier blocks `git clean -fd`, `git restore .` and every
            # unknown subcommand, and no verb pattern here matched any of them, so a
            # missing cmdword.py made the fail-CLOSED gate fail OPEN.
            r"\bgit\s",
        # A verb at END OF STRING (`echo hi | xargs rm`) and find -delete. The `\s` in
        # every pattern above requires something to follow the verb, and -delete names
        # no verb at all, so the classifier blocked both while this list allowed them.
        r"\b(?:tee|patch|cp|mv|rm|ln|install|truncate|unlink|rmdir|dd)$",
        r"-delete\b",
        ]
        # #519 item 4: these raw-string regexes match INSIDE quoted operands, so a
        # read-only `grep -nE "rm |mv " f` or `echo "(mv FAILS)"` read as file-modifying
        # and got blocked. cmdword.is_file_mod tokenizes first and compares token
        # basenames for equality — a verb inside a quoted string is one token that
        # equals no verb, while `sudo rm -rf src` still matches. It falls back to these
        # same regexes on an unparseable command, so the failure mode is the old
        # behaviour, never a new over-block. Kept here as the import-failure fallback.
        # SQUEEZED as well as raw, matching cmdword._regex_fallback. Quotes and
        # backslashes are the word-concatenation characters bash removes before it
        # resolves the command word, so `g"it" clean -fd` matched no contiguous pattern
        # while running git -- in the one path that exists for a damaged installation.
        # Escapes are decoded at BASH digit widths, not Python ones: `unicode_escape`
        # demands four digits after \u and eight after \U, so bash short forms passed
        # through it untouched and a hex-spelled verb matched nothing.
        _esc = re.compile(r"\\(?:x([0-9A-Fa-f]{1,2})|u([0-9A-Fa-f]{1,4})"
                          r"|U([0-9A-Fa-f]{1,8})|0?([0-7]{1,3}))")

        def _dec(m):
            hexit = m.group(1) or m.group(2) or m.group(3)
            try:
                return chr(int(hexit, 16) if hexit else int(m.group(4), 8))
            except ValueError:
                return ""

        def _variants(t):
            out = [t, _esc.sub(_dec, t)]
            for base in list(out):
                sq = base.replace(chr(92) + chr(10), "")
                for _ch in (chr(39), chr(34), chr(92), "$"):
                    sq = sq.replace(_ch, "")
                out.append(sq)
            return out
        try:
            if is_file_mod is not None:
                has_explicit_mod = is_file_mod(cmd)
            else:
                # Raw first, then names folded (`RM` runs rm on APFS), as in
                # cmdword._regex_fallback and shell_lex._folds (#1247).
                _vs = _variants(cmd)
                has_explicit_mod = any(re.search(p, v) for v in _vs for p in FILE_MOD_PATTERNS)
                for v in _vs:
                    if has_explicit_mod:
                        break
                    _fs = ({v.lower()} if v.isascii() else
                           {"".join(f if f.isascii() else c
                                    for c, f in ((c, c.casefold()) for c in v)), v.casefold()})
                    has_explicit_mod = any(re.search(p, f) for f in _fs - {v}
                                           for p in FILE_MOD_PATTERNS if not p.startswith("-"))
        except Exception:
            # #1085: an exception inside the classifier is a write, not an allow. The outer
            # handler below still prints SAFE for payload-parsing failures, and a process
            # that dies outright still reaches the shell fallback; both are stated residuals.
            has_explicit_mod = True
        is_mod = has_explicit_mod
        # Check for shell redirects (>, >>) not targeting /dev/null.
        # Strip single-quoted strings first (literal text like jq .x > 0).
        # #1093: also the command with its heredocs cut out. A body is data, and an
        # apostrophe in one paired with a later quote here and hid every redirect between.
        # An exception, or no heredoc_frees for a command that could hold a heredoc,
        # blocks; so does any redirect a cut text shows (Deviation 4): all three set
        # has_explicit_mod. KEEP IN STEP WITH cmdword._heredoc_shaped (the inline test).
        hfs = []
        if not is_mod:
            texts = [cmd]
            try:
                texts = [mask_quoted_gt(cmd)]
                hfs = heredoc_frees(cmd) if heredoc_frees is not None else []
            except Exception:
                hfs, has_explicit_mod, is_mod = [], True, True
            if heredoc_frees is None and ("<<" in cmd or (chr(10) in cmd and cmd.count("<") >= 2)):
                is_mod = has_explicit_mod = True
            texts.extend(hfs)
            # #1101: each text again as bash quotes it. The strip below cannot tell a quote from
            # an apostrophe in double quotes or in a comment, and it deletes a quoted target:
            # echo x > (a single-quoted src/f) showed no redirect. Additive: a failed view blocks.
            # A redirect the view of the RAW text shows is NOT explicit: the review-script
            # exemption below already allows any redirect the raw text shows beside such a
            # script, and that view only reads it more exactly. A view of a cut text is as
            # explicit as the cut text; with cut texts there is no view of the raw one.
            nraw = len(texts)
            if redirect_view is None:
                if chr(39) in cmd or "#" in cmd:
                    is_mod = has_explicit_mod = True
            else:
                try:
                    # A command with a heredoc is viewed only cut: a body is data, and its
                    # quotes would turn the view of the raw text inside out.
                    # Only a text with a `>` and an apostrophe: without one, the strip below misreads nothing.
                    texts.extend([redirect_view(t) for t in (hfs or texts) if ">" in t and chr(39) in t])
                except Exception:
                    is_mod = has_explicit_mod = True
            for n, text in enumerate(texts):
                # Strip fd-to-fd redirects: 2>&1, >&2, 1>&2 (not file writes). Only a word that is all
                # digits once bash removes its quotes, escapes and continuations dups: bash reads >&1null
                # as a write to the file 1null (#1248). A move needs a literal - ending the raw word, as
                # bash decides that before expansion: 1>&2"-" writes the file 2-. The word ends only at
                # an ASCII blank or an operator (a no-break space is part of the name), not at <( or >(,
                # a process substitution joined to it. Any other text in it, an expansion too, leaves
                # the redirect to block: echo `echo x >&2` blocks while a design is pending (stated
                # over-block), as does one in a comment, # see >&2. (the raw text has no comments).
                # Read on the text itself: the single-quote strip ends the word at >&3
                # before a quoted x (the file 3x), and a /dev/null strip eats the 2 of >&3-2>/dev/null.
                # The fd before >& stays: a leftover digit is harmless, and it may end a file name (>a2>&3).
                # A blank replaces the dup, so it cannot join a target to a later /dev/null redirect.
                # A wholly single-quoted target (>"f" in single quotes) the strip below erases is not
                # this pass to catch: the quote-aware view above shows it (#1101), so >&3 after it blocks.
                safe = re.sub(r">&((?:[0-9]|\\[0-9]|\\\n|\x27[0-9]*\x27|\x22(?:[0-9]|\\\n)*\x22)+(?:\\?-(?:\\\n)*)?)(?=$|[ \t\n;|&()]|[<>](?!(?:\\\n)*\())",
                              lambda m: " " if re.fullmatch(r"[0-9]+-?", re.sub(r"\\\n|[\\\x27\x22]", "", m.group(1))) else m.group(0), text)
                no_single = re.sub(r"'\''[^'\'']*'\''", "", safe)
                safe = re.sub(r"[12]>\s*/dev/null", "", no_single)
                safe = re.sub(r"&>\s*/dev/null", "", safe)
                safe = re.sub(r">\s*/dev/null", "", safe)
                if re.search(r">{1,2}\s*\S", safe):
                    # Any redirect a cut text shows: the raw text cannot say which of its
                    # own are real, so one there could hide it (PR #1115 review).
                    has_explicit_mod = has_explicit_mod or n > 0 and (n != nraw or bool(hfs))
                    is_mod = True
        # Allow review infrastructure scripts when flagged only by redirects
        # (not explicit file-mod patterns like rm/cp/mv). This prevents
        # compound command bypass: "bash reviewer.sh && rm -rf src" still
        # blocked because rm triggers has_explicit_mod.
        # #1093: matched on the text bash runs. A path inside a heredoc body is data and
        # exempts nothing, so with heredocs present every heredoc-free text must match, and
        # the raw command too: a cut can join `sh ` to the next line and create a match.
        if is_mod and not has_explicit_mod and all(re.search(r"(?:^|[\s;|&])(?:ba)?sh\s+\S*(?:blueprint-review|litmus)/(?:scripts|config)/", t) for t in [cmd] + hfs):
            print("SAFE|")
        # F10 (#484): deliberation-tool dispatchers (council / ultra-council /
        # ultimate-council, ultraoracle, dispatch-cli) legitimately create and
        # clean up their OWN temp/state files in a single pasted dispatch block
        # (mktemp prompt files, a captured result, $STATE_DIR/ultra-oracle
        # output). Those rm/redirects trip has_explicit_mod, so the F8 exemption
        # (NOT has_explicit_mod) can never cover them, and the council convened
        # to fix a pending design would be blocked BY the design gate. delib_gate
        # (imported above) exempts a command that invokes a recognized dispatcher
        # by its literal plugin script path. It does NOT validate the rest of the
        # command: the dispatch blocks use $(...) and heredocs, so $(mktemp) and
        # $(rm -rf src) are statically indistinguishable — no scan can separate
        # them. This is a COOPERATIVE gate (any session bypasses via python -c),
        # so exempting a dispatcher command wholesale adds no residual the gate
        # did not already carry; an ACCIDENTAL bare `rm -rf src` has no dispatcher
        # path and is still blocked. See delib_gate.py + #484 review history.
        elif is_mod and is_exempt is not None and is_exempt(cmd):
            print("SAFE|")
        elif is_mod:
            # F9 fix: Allow rm/mkdir targeting only $STATE_DIR/ infrastructure.
            # Prevents circular dependency where gate blocks cleanup of its
            # own state files. Conservative: no command chaining allowed,
            # only $STATE_DIR/ relative paths, only rm and mkdir.
            state_dir = os.environ.get("BUSDRIVER_STATE_DIR", ".claude")
            state_pattern = re.escape(state_dir) + "/"
            # (?<!\s): a match can only START where a whitespace run starts, as the leftmost
            # one always does. Without it each position in a run rescanned the rest of it --
            # 30 s on 49 KiB of spaces, past the 5 s deadline, which fails OPEN (#1095).
            clean = re.sub(r"(?<!\s)\s*(?:2>/dev/null\s*)?(?:\|\|\s*(?:true|:)\s*)?$", "", cmd)
            # One chunk per WORD, taken whole: `(?=(\S+))\1` is an atomic `\S+` (possessive
            # quantifiers need Python 3.11, and a re.error here prints SAFE). A plain `\S+` could
            # end at any later state prefix inside the word, so a failing match tried every
            # split -- exponential: ~300 chars of `.claude/a` glued together, then ` src`, ran
            # past the 5 s deadline and fails OPEN (#1095). A word that several chunks match is
            # also matched by one, so the same commands pass.
            if re.match(r"^\s*(?:rm|mkdir)\s+(?:-[a-zA-Z]+\s+)*(?:" + state_pattern
                        + r"(?=(\S+))\1\s*)+$", clean):
                print("SAFE|")
            else:
                print("BASH_MOD|" + cmd[:500])
        else:
            print("SAFE|")
    else:
        print("SAFE|")
except Exception:
    print("SAFE|")
' "$_GATE_LIBDIR" 2>/dev/null || echo "SAFE|")

TOOL_TYPE="${PARSED%%|*}"
TOOL_VALUE="${PARSED#*|}"

# Non-Write/Edit or safe Bash → approve
[ "$TOOL_TYPE" = "SAFE" ] && exit 0

# ── For Write/Edit: apply file-path allowlists ─────────────────────────
if [ "$TOOL_TYPE" = "WRITE_EDIT" ]; then
    FILE_PATH="$TOOL_VALUE"

    # No file path → approve
    [ -z "$FILE_PATH" ] && exit 0

    # Allow writing to these paths (review infrastructure, not implementation):
    #   - Design/plan docs themselves (writing/editing the plan is fine)
    #   - Review output files (blueprint-review generates these)
    #   - $STATE_DIR/ config files
    #   - docs/reviews/ (review artifacts)
    #   - CLAUDE.md, NOTES.md, *.local* files
    # The docs/ arms require `docs` to START a path segment: a bare `*docs/specs/*`
    # also matches `notdocs/specs/impl.sh` — not a docs dir at all.
    #
    # They are deliberately NOT anchored to the repo root. This exemption MUST stay
    # at least as wide as the design-doc DETECTOR it is paired with: check-design-
    # document.sh matches ($STATE_DIR|docs)/([^/]+/)*(plans|specs)/*.md, whose
    # ([^/]+/)* arms a review for nested docs — e.g. packages/foo/docs/specs/x.md.
    # Root-anchoring to `docs/specs/*` would flag that doc as needing review while
    # refusing the write that answers it: the exact deadlock this change fixes,
    # relocated one directory down. Detector and exemption must agree.
    #
    # Ceiling: src/docs/specs/impl.sh stays exempt. Accepted — unlike the $STATE_DIR
    # case below, where worktree homing under <main>/.claude/ made EVERY file match
    # (a true fail-open), nothing homes a repo under docs/, so there is no universal
    # match to exploit; the "bypass" costs the writer their impl file's real location.
    # UPGRADE: if the detector ever root-anchors, anchor these in the same change.
    # Matched against the RESOLVED, normalized write target — a relative file_path
    # joined to the PAYLOAD cwd exactly as the _MK_ANCHOR block above does, then
    # lexically normalized. Both halves are load-bearing:
    #   - Without normalization, `docs/specs/../../src/impl.sh` matches the docs glob
    #     while resolving to `src/impl.sh` — the exemption hands a pending review's
    #     impl write a free pass.
    #   - Without the cwd join, a legitimate `../docs/specs/x-design.md` sent with
    #     cwd=<repo>/src stays relative, trips the `..` arm below, and is refused —
    #     re-deadlocking the very doc the review waits on. Relative file_path IS a
    #     real shape here: the marker code joins it to the payload cwd, and
    #     test-design-marker-worktree.sh's "(anchor)" case exercises it.
    # Lexical, NOT gate_marker_relpath: that resolves physically (cd + pwd -P) and so
    # fails on a not-yet-created docs/specs/ dir — the exact case a new design doc needs.
    # shellcheck disable=SC2016  # python3 -c program; $ and quotes are literal code
    # -I (isolated): ignores PYTHONPATH/PYTHONHOME, skips site, and keeps the cwd off
    # sys.path — a repo-local sitecustomize.py must not get to redefine realpath inside
    # a security gate. The explicit sys.path scrub runs BEFORE json/os are imported and
    # covers pythons predating -I's -P behaviour: importing first and filtering after is
    # too late, since a repo-local json.py would already have executed and could forge an
    # exempt path (demonstrated: a stub json.load returning docs/specs/... exempts an
    # arbitrary impl write). `import sys` alone is safe — it is built in, never from disk.
    _NORM_FP="$(printf '%s' "$INPUT" | python3 -I -c '
import sys
sys.path[:] = [p for p in sys.path if p not in ("", ".")]
import json, os
try:
    d = json.load(sys.stdin)
    inp = d.get("tool_input", d.get("toolInput", {}))
    if isinstance(inp, str):
        inp = json.loads(inp)
    fp = inp.get("file_path", inp.get("filePath", "")) if isinstance(inp, dict) else ""
    if not fp:
        raise ValueError("no file_path")
    cwd = d.get("cwd")
    if os.path.isabs(fp):
        target = fp
    elif cwd and os.path.isabs(cwd):
        target = os.path.join(cwd, fp)
    else:
        # Greptile P1 (#451): a relative fp with a MISSING/empty payload cwd, OR a
        # payload cwd that is itself relative (e.g. a literal "."), must NOT be
        # resolved here. A relative cwd is not an anchor by itself -- "." only means
        # something once resolved against SOME real directory, and the two consumers
        # below (the design-doc exemption arm and the STATE_DIR arm further down) would
        # do that resolution via the GATE PROCESS own cwd (gate_marker_relpath uses
        # git -C / cd), not the payload real effective directory -- reproducing the
        # exact fail-open this ADR closes, just gated on "cwd missing/relative" instead
        # of "cwd present but wrong". Absent an absolute cwd, the target is
        # UNRESOLVABLE; raise so the outer except leaves _NORM_FP empty, so no
        # exemption fires on either arm (fail-CLOSED, matching the documented
        # unparseable-payload contract just below).
        raise ValueError("relative file_path with no absolute payload cwd, cannot resolve safely")
    # LEXICAL join+normpath ON PURPOSE — this is only the INPUT to gate_design_doc_exempt
    # below, which does the physical resolution safely (deepest EXISTING ancestor via pwd -P,
    # new tail reappended). Resolving physically HERE would fail on a not-yet-created
    # docs/specs/ dir and deadlock a new doc; the helper avoids that while still catching a
    # symlinked `docs/plans -> src` parent (#347 — the prior lexical-only residual is now
    # closed, so a symlinked docs/specs no longer laundering an impl write).
    print(os.path.normpath(target))
except Exception:
    pass
' 2>/dev/null || true)"
    # FAIL-CLOSED: an unparseable payload / absent python3 leaves this empty, and the
    # placeholder matches no arm below → no exemption. (python3 is already a hard
    # requirement whenever a review is pending — see the pre-check near the top — so
    # this and the `..` arm are belt-and-braces, not the primary defense.)
    case "${_NORM_FP:-<unresolved>}" in
        # A `..` surviving the join+normalize escapes even the payload cwd, so the real
        # target cannot be proven. Grant no exemption.
        ../*|*/../*|*/..) ;;
        # A newline in the path: the design-doc arm below matches with a LINE-oriented
        # tool, so `src/impl.sh<LF>docs/specs/x.md` would match on its second line and
        # exempt the first. No real design-doc path carries one — refuse outright.
        *$'\n'*) ;;
        docs/reviews/*|*/docs/reviews/*) exit 0 ;;
        *CLAUDE.md|*NOTES.md) exit 0 ;;
        *)
            # Design docs: mirror the DETECTOR's grammar VERBATIM rather than
            # approximate it. check-design-document.sh arms a review via TWO arms —
            # a fixed-depth or case-sensitive glob can express neither, and any
            # mismatch deadlocks the review on the doc it waits for:
            #   1. basename STARTS WITH plan/design/architecture, CASE-INSENSITIVE. The
            #      detector arms lowercase `design.md`, so the earlier case-sensitive
            #      `*DESIGN*.md` glob refused the very write answering its own review.
            #   2. path under ($STATE_DIR|docs)/([^/]+/)*(plans|specs)/*.md, case-
            #      SENSITIVE (matches the detector's plans_re / line-139 grep) — the
            #      detector's ([^/]+/)* admits intermediate dirs (docs/team/specs/…),
            #      and `docs` must START a segment: a bare `docs/` also matched the
            #      suffix of notdocs/specs/x.md. $STATE_DIR is regex-escaped (its
            #      default `.claude` carries a `.` metachar). An earlier
            #      `docs/specs/*|*/docs/specs/*` approximation silently deadlocked
            #      nested, $STATE_DIR/, and lowercase-*-design.md docs (the shape
            #      brainstorming actually emits).
            # Safe despite being wider than the globs: the `.md` requirement means
            # neither arm can launder implementation code. A test pins the lockstep.
            # (#347 item 1 pre-arm runs EARLY — before the pending fast-reject — so a
            # design-doc write reaching here when a review is already pending is simply
            # exempted; it was already armed up top.)
            # #347 — gate_design_doc_exempt applies the detector grammar to BOTH the lexical
            # path AND os.path.realpath (every symlink resolved, leaf and parents) evaluated
            # REPO-RELATIVE, so neither a symlinked `docs/plans -> src` nor an ancestor named
            # docs/plans can launder an impl .md past the gate. A genuinely new doc keeps its
            # lexical location and stays exempt (no deadlock). Single helper — no early-vs-late
            # drift. Exempt ONLY on a clean 0; a 1 (not a design doc) or 2 (helper error) falls
            # through → blocked if a review is pending (fail-CLOSED on error).
            gate_design_doc_exempt "$_NORM_FP" "$STATE_DIR" && exit 0
            ;;
    esac

    # ADR-E: allow $STATE_DIR/ config writes — but ONLY when the path is
    # $STATE_DIR/… RELATIVE TO ITS OWN REPO ROOT. busdriver homes linked worktrees
    # at <main>/.claude/worktrees/<name>/, so a plain `*"$STATE_DIR"/*` substring
    # match vacuously exempts EVERY impl file in a linked worktree — the exact
    # pre-implementation fail-open this PR closes. Fail-CLOSED: if the repo root
    # can't be resolved, do NOT exempt (fall through to the marker check).
    # (The unconditional marker-forge guard at the top already ran, so the marker
    # files themselves stay protected regardless.)
    # #347 item 4 (ADR 0023): resolve this allowlist against the PAYLOAD-cwd-joined,
    # normalized target ($_NORM_FP) — NOT the raw $FILE_PATH. gate_marker_relpath
    # resolves a *relative* path against the GATE PROCESS cwd, so when the payload cwd
    # is a repo SUBDIR (e.g. /repo/src) and the gate cwd is /repo, a relative
    # `.claude/impl.py` resolves gate-cwd-relative to `.claude/impl.py` → EXEMPT, while
    # the write actually lands at /repo/src/.claude/impl.py — an impl file wrongly
    # exempted: a design-review fail-OPEN (Codex litmus HIGH; issue #347's original
    # "fail-closed-safe" read only saw the opposite over-block direction). Feeding the
    # already-payload-cwd-joined $_NORM_FP makes this arm consistent with the sibling
    # design-doc arm above (which resolves $_NORM_FP too) and keys on the write's REAL
    # repo/dir. $_NORM_FP is normpath'd + newline-rejected above, so this carries none
    # of the newline-truncation fail-open that reverted the #346 attempt. FAIL-CLOSED:
    # an empty $_NORM_FP (python failure) or an out-of-repo target makes
    # gate_marker_relpath return non-zero → no exemption → the marker check runs.
    # This includes a MISSING/empty payload cwd on a relative file_path (Greptile P1,
    # PR #451): the $_NORM_FP block above now raises (leaving $_NORM_FP empty) rather
    # than defaulting cwd to "." — a bare "." is a lexical no-op that would otherwise
    # leave the relative path to be resolved against the GATE PROCESS's own cwd right
    # here (gate_marker_relpath's `git -C`), reopening the exact bypass this arm exists
    # to close, just triggered by an absent cwd instead of a present-but-different one.
    _REL="$(gate_marker_relpath "$_NORM_FP" 2>/dev/null || true)"
    case "$_REL" in
        "$STATE_DIR"/*) exit 0 ;;
    esac

    # Allow files with .local suffix ONLY if they match known config patterns
    # (not broad *.local* which catches localStorage-handler.ts etc.)
    case "$FILE_PATH" in
        *.local.md|*.local.json|*.local.yaml|*.local.yml) exit 0 ;;
    esac
fi

# For BASH_MOD: the command was already identified as file-modifying.
# No file-path allowlist needed — Bash command parsing is unreliable for
# extracting target paths, and the patterns (sed -i, tee, patch) are
# unambiguous file-modification operations.

# ── Spend a skip-lease use, if one is armed (#519 item 3) ──────────────
# Invoked HERE, not before the classifier, and that placement is the fix for the
# "any intervening tool call can consume it" sharp edge. The old block ran ahead of
# the tool-type parse and every allowlist, so a read-only `ls`, a `git status`, or a
# write to an already-EXEMPT path (a design doc, docs/reviews/, $STATE_DIR/) burned
# the single use before the operator's intended write ever arrived. By this line the
# operation is known to be genuinely gated — a real implementation write with a real
# pending review — so a use is spent only on the thing the operator armed it for.
# #1081: a lease is read from THIS session's state dir, and it covers this repository's
# pending review. A write into ANOTHER repository with a pending review (found by
# absolute path above) is not something it was armed for, so it is not spent there.
_LEASE_RC=1
[ "$_MK_CROSS" = "1" ] || { _LEASE_RC=0; _skip_lease_consume || _LEASE_RC=$?; }
case "$_LEASE_RC" in
    0) exit 0 ;;   # lease use granted → allow this write
    2) exit 0 ;;   # self-bypass / expired / exhausted — block already on stdout
esac
# 1 = no usable skip file → fall through and block normally.

# ── Render the pending records (ADR-C) into the block message ──────────
# _MK_CODE is 1 (>=1 pending) or 2 (enumerate/list failure) — this write is gated
# either way. Stream the NUL records (a bash var cannot hold NUL); NEVER re-open
# the doc — the block signal is token EXISTENCE, not the doc's PASS comment. The
# readers never mutate (ADR-C removes the old whole-file `rm`, divergence 4).
UNREVIEWED=""
if [ "$_MK_FROM_SCAN" = "1" ] && [ "$_MK_CODE" != "2" ] && [ -n "$_MK_URENDER" ]; then
    # #1081: another repository's review, rendered inside the scan deadline above.
    UNREVIEWED="$_MK_URENDER"
elif [ "$_MK_CODE" = "2" ] || [ -z "$_MK_RECS" ] || [ ! -s "$_MK_RECS" ] \
        || [ "$_MK_FROM_SCAN" = "1" ]; then
    UNREVIEWED="  - (design review pending — run /blueprint-review to see the specific documents)\n"
else
    # Shared renderer (resolve-repo-dir.sh) — annotates each doc with the worktree
    # that armed it when it isn't THIS write's worktree (#356 cross-worktree
    # visibility). _MK_ANCHOR is the write's own worktree anchor.
    UNREVIEWED="$(gate_render_pending_records "$_MK_RECS" "$_MK_ANCHOR")"
fi

# ── Circuit breaker: detect repeated blocking ──────────────────────────
# Mirrors pre-commit-gate.sh: warns after 10 blocks so user knows to
# either run /blueprint-review or create skip-design-review.local manually.
BLOCK_COUNTER="$STATE_DIR/.impl-gate-block-count.local"
BLOCK_COUNT=0
if [ -f "$BLOCK_COUNTER" ]; then
    BLOCK_COUNT=$(cat "$BLOCK_COUNTER" 2>/dev/null || echo "0")
fi
BLOCK_COUNT=$((BLOCK_COUNT + 1))
echo "$BLOCK_COUNT" > "$BLOCK_COUNTER" 2>/dev/null || true

ESCAPE_HINT=""
if [ "$BLOCK_COUNT" -ge 10 ]; then
    # #681 — the stock hint ("create the skip file") is wrong advice when a skip file
    # already exists and was structurally refused: a second one is refused identically.
    # Following it costs another 35s wait plus a fresh 30s self-bypass window, which is
    # the loop this issue exists to break, so the hint has to know about the refusal too.
    if [ -n "$_LEASE_REFUSAL" ]; then
        ESCAPE_HINT="

WARNING: This gate has blocked $BLOCK_COUNT consecutive implementation attempts this session.
A skip file IS already present — it was refused for the structural reason given above, and
creating another one will be refused the same way. Clear that refusal, or run /blueprint-review."
    else
        ESCAPE_HINT="

WARNING: This gate has blocked $BLOCK_COUNT consecutive implementation attempts this session.
If you believe the gate is stuck, the user can create $STATE_DIR/skip-design-review.local in their terminal to bypass."
    fi
fi

# ── Block: unreviewed design docs exist ────────────────────────────────
# #681 — when a skip lease was armed but structurally refused, say so FIRST. The
# standard text below tells the operator to run /blueprint-review and not to create
# the skip file; for a refused lease both sentences are wrong, and following them
# costs another 35s wait plus a fresh 30s self-bypass window. Leading with the
# refusal is what stops that loop. Empty for every other block, so the ordinary
# "you have a pending review" message is byte-identical to before.
_LEASE_NOTE=""
if [ -n "$_LEASE_REFUSAL" ]; then
    _LEASE_NOTE="$_LEASE_REFUSAL

The pending design review below is still real and still blocks this write; the note
above only explains why your skip file did not authorize it.

"
fi
if [ "$_MK_DOUBT" = "1" ]; then
    _LEASE_NOTE="${_LEASE_NOTE}Not every repository this command writes into could be checked in time, so a skip lease in $STATE_DIR here was not used: it covers only this repository, and the command may reach another.

"
elif [ "$_MK_CROSS" = "1" ]; then
    _LEASE_NOTE="${_LEASE_NOTE}The design review this write is held to belongs to $_MK_ANCHOR, not to the repository this hook runs in ($PWD). A skip lease in $STATE_DIR here covers only that repository, so it was not used.

"
fi
if [ "$TOOL_TYPE" = "BASH_MOD" ]; then
    REASON=$(printf "%sDesign review must complete before modifying files via Bash.\n\nDetected file-modifying Bash command while design docs are unreviewed:\n%b\nRun /blueprint-review to review these documents first.\n\nIMPORTANT: Do NOT create $STATE_DIR/skip-design-review.local yourself. That is a user-only escape hatch. You MUST run the blueprint review instead.%s" "$_LEASE_NOTE" "$UNREVIEWED" "$ESCAPE_HINT")
else
    REASON=$(printf "%sDesign review must complete before writing implementation code.\n\nUnreviewed design documents:\n%b\nRun /blueprint-review to review these documents first.\n\nIMPORTANT: Do NOT create $STATE_DIR/skip-design-review.local yourself. That is a user-only escape hatch. You MUST run the blueprint review instead.%s" "$_LEASE_NOTE" "$UNREVIEWED" "$ESCAPE_HINT")
fi
block_emit "$REASON"
