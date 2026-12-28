#!/usr/bin/env bash
# Regression tests for #557 — the pre-implementation gate must fail CLOSED when its
# command classifier cannot produce a verdict, and must never carry that classifier
# as a single argv element again.
#
# History: the gate passed ~2250 lines of python inline as ONE `python3 -I -c`
# argument. At 4d00d13 that argument reached 133043 bytes and crossed the Linux
# MAX_ARG_STRLEN cap of 131072 bytes per argv element (macOS has no per-argument cap,
# so the same bytes worked there). execve returned E2BIG, python never ran, and BOTH
# recovery paths printed `OK|` — which means ALLOW. Every gated command was permitted
# on Linux with no diagnostic on stdout or stderr: ~30 assertions across three suites
# flipped to `expected=block got=allow`, and the cause was invisible because the
# classifier's stderr was discarded.
#
# Two invariants are pinned here:
#   A. the classifier is invoked as a FILE, so no argv limit applies
#   B. a classifier that cannot run BLOCKS rather than allowing
#
# (A) is what actually broke; (B) is what made it a silent bypass instead of a loud
# failure. Both are needed: (A) alone leaves the next crash a bypass, and (B) alone
# turns the overflow into a hard lockout of every command on Linux.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/hooks/gate-scripts/pre-implementation-gate.sh"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064
CLASSIFIER="$ROOT/hooks/gate-scripts/lib/marker_check.py"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }

# Abort if mktemp fails. With only `set -u` an empty WORK is not an error, and the
# setup below would then run `git init` against the current repo and create paths at
# the filesystem root — mutating the working tree instead of failing the test.
WORK="$(mktemp -d)" || { echo "mktemp -d failed"; exit 1; }
if [[ -z "$WORK" || ! -d "$WORK" ]]; then
    echo "mktemp -d produced no usable directory"
    exit 1
fi
trap 'rm -rf "$WORK"' EXIT
git -C "$WORK" init -q
mkdir -p "$WORK/.claude"

verdict() { # <command> <gate-path> -> BLOCK | allow | ERROR
    local out status
    out=$(python3 -c 'import json,sys;print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' \
        "$WORK" "$1" 2>/dev/null | (cd "$WORK" && bash "$2") 2>/dev/null)
    status=$?
    # A block decision always wins, even if the pipeline's exit status is noisy. Absent
    # one, a NON-ZERO exit means the gate invocation itself failed before it could emit a
    # decision -- that must not read as "allow", or Section C's normal-operation
    # assertions can pass while the gate silently never ran.
    if printf '%s' "$out" | grep -q '"block"'; then
        printf 'BLOCK'
    elif [[ "$status" -ne 0 ]]; then
        printf 'ERROR'
    else
        printf 'allow'
    fi
}

# Deliberately if/then/else rather than `cond && ok || no`: with the && || form a
# failure inside ok() would also run no(), reporting both a pass and a fail for one
# assertion (shellcheck SC2015).
assert_verdict() { # <want> <command> <gate-path> <label> <failure-note>
    local got
    got="$(verdict "$2" "$3")"
    if [[ "$got" == "$1" ]]; then ok "$4"; else no "$4" "$5 (want=$1 got=$got)"; fi
}

echo "── A. the classifier is a file, not an argv element ──"
if [[ -f "$CLASSIFIER" ]]; then
    ok "lib/marker_check.py exists"
else
    no "lib/marker_check.py exists" "classifier file missing"
fi

# The durable invariant. An inline `python3 -c` classifier is what created the E2BIG
# ceiling; a file has no argv limit, so the size can never silently reintroduce it.
LAUNCHER="$(awk '/^MARKER_CHECK=/ { p = 1 } p { print } p && /BLOCK_CLASSIFIER_ERROR/ { exit }' "$GATE")"
if [[ "$LAUNCHER" == *"' \"\$_GATE_LIBDIR/marker_check.py\" 2>/dev/null) || MARKER_CHECK="* && "${#LAUNCHER}" -lt 2000 ]]; then
    ok "gate invokes the classifier by file path"
else
    no "gate invokes the classifier by file path" \
        "launcher changed — if it went back inline, the MAX_ARG_STRLEN ceiling is back"
fi

# The gate legitimately keeps several SMALL inline `-c` helpers (tool-name
# extraction, design fingerprint). Banning them outright would be wrong; what must
# never recur is an inline block anywhere near the per-argv ceiling. Measure the
# largest one and require real headroom, so growth trips this long before execve does.
BIGGEST=$(python3 - "$GATE" <<'PY'
import sys
lines = open(sys.argv[1]).read().split("\n")
biggest = 0
for i, line in enumerate(lines):
    if line.rstrip().endswith("python3 -I -c '"):
        for j in range(i + 1, len(lines)):
            if lines[j].startswith("'"):
                biggest = max(biggest, len("\n".join(lines[i + 1:j]).encode()))
                break
print(biggest)
PY
)
LIMIT=131072
BUDGET=$((LIMIT / 2))
if [[ "$BIGGEST" -lt "$BUDGET" ]]; then
    ok "largest inline -c block is ${BIGGEST}B, well under the ${LIMIT}B argv cap"
else
    no "an inline -c block is approaching the argv cap" \
        "${BIGGEST}B >= ${BUDGET}B (half of MAX_ARG_STRLEN) — move it to a file before execve starts failing with E2BIG"
fi

# Compile a COPY inside $WORK, not the real file: py_compile can drop a __pycache__
# next to whatever it compiles, and the real lib/ tree sits outside $WORK's EXIT trap.
COMPILE_COPY="$WORK/marker_check_compile_check.py"
cp "$CLASSIFIER" "$COMPILE_COPY"
if python3 -m py_compile "$COMPILE_COPY" 2>/dev/null; then
    ok "classifier compiles"
else
    no "classifier compiles" "syntax error in lib/marker_check.py"
fi

echo "── B. a classifier that cannot run must BLOCK ──"
# Both injections need a self-contained gate-scripts tree: the gate resolves its lib
# via BASH_SOURCE, so a copy without real siblings dies during startup and every case
# would read "allow" — a vacuous pass hiding the regression this file exists to catch.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs"

# B1: python never starts (the measured E2BIG shape).
sed '/^MARKER_CHECK=/s/python3 -I/python3-absent -I/' "$GATE" > "$WORK/gs/g-noexec.sh"
if cmp -s "$GATE" "$WORK/gs/g-noexec.sh"; then no "B1 injection" "the launcher line was not found"; fi
assert_verdict BLOCK "ls -la" "$WORK/gs/g-noexec.sh" \
    "python absent -> BLOCK" "allowed — a classifier that cannot start is a silent bypass"

# B2: the classifier raises, exercising its catch-all handler.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs2"
python3 - "$WORK/gs2/lib/marker_check.py" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
marker = "\ntry:\n"
i = src.index(marker)
open(p, "w").write(src[:i] + "\ntry:\n    raise RuntimeError(chr(88))\n" + src[i + len(marker):])
PY
assert_verdict BLOCK "ls -la" "$WORK/gs2/pre-implementation-gate.sh" \
    "classifier raises -> BLOCK" "allowed — the catch-all handler is a silent bypass"

# B3: the classifier exits 0 but prints NOTHING (truncated or damaged install).
# `${MARKER_CHECK%%|*}` is then empty, which matches no branch and used to fall
# through to ALLOW — the same bypass wearing a different shape.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs3"
printf 'import sys\nsys.exit(0)\n' > "$WORK/gs3/lib/marker_check.py"
assert_verdict BLOCK "ls -la" "$WORK/gs3/pre-implementation-gate.sh" \
    "classifier prints nothing -> BLOCK" "allowed — an empty verdict is not a pass"

# B4: the classifier prints something UNRECOGNIZED. Normalizing only the empty case
# left this falling through to ALLOW — the branches match specific action names, so
# any other value matches nothing.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs4"
printf 'print("garbage")\n' > "$WORK/gs4/lib/marker_check.py"
assert_verdict BLOCK "ls -la" "$WORK/gs4/pre-implementation-gate.sh" \
    "unrecognized verdict -> BLOCK" "allowed — only allowlisted verdicts may pass"

# B5: a valid verdict printed BEFORE a crash. `$(cmd || echo fallback)` concatenates
# partial stdout with the fallback, so `OK|` + failure would win the `%%|*` split.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs5"
printf 'import sys\nprint("OK|")\nsys.stdout.flush()\nsys.exit(3)\n' > "$WORK/gs5/lib/marker_check.py"
assert_verdict BLOCK "ls -la" "$WORK/gs5/pre-implementation-gate.sh" \
    "partial verdict then crash -> BLOCK" "allowed — a valid prefix must not win over the failure"

# B6: Bash is NOT covered by the python3-absent carve-out. The classifier enforces
# unconditional protections for Bash, so a missing interpreter must block there even
# though a non-Bash tool with nothing pending is allowed through.
# A PATH holding ONLY bash is not a valid probe: the gate needs dirname, git, sed and
# friends during startup, so it dies in the ERR trap and "blocks" for the wrong
# reason — passing vacuously while missing the real defect (an unset _TOOL aborting
# the shell under set -u before any decision is emitted). Mirror the real PATH minus
# python3 so the gate reaches the branch under test.
mkdir -p "$WORK/nopy"
for d in /bin /usr/bin /usr/local/bin /opt/homebrew/bin; do
    [[ -d "$d" ]] || continue
    for f in "$d"/*; do
        b="$(basename "$f")"
        case "$b" in python | python3*) continue ;; esac
        [[ -e "$WORK/nopy/$b" ]] || ln -s "$f" "$WORK/nopy/$b" 2>/dev/null
    done
done
if PATH="$WORK/nopy" command -v python3 >/dev/null 2>&1; then
    no "python3 absent + Bash -> BLOCK" "probe setup failed: python3 still on PATH"
else
    OUT=$(printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":"ls -la"}}' "$WORK" \
        | PATH="$WORK/nopy" bash "$GATE" 2>/dev/null || true)
    if printf '%s' "$OUT" | grep -q '"block"'; then
        ok "python3 absent + Bash -> BLOCK"
    else
        no "python3 absent + Bash -> BLOCK" \
            "got=${OUT:-<no decision>} — marker forgery via Bash is unguarded"
    fi
fi

# B7: the same Bash call spelled with JSON whitespace. A fixed-string match on the
# compact form alone would read this as "not Bash" and take the carve-out.
if PATH="$WORK/nopy" command -v python3 >/dev/null 2>&1; then
    no "python3 absent + spaced Bash JSON -> BLOCK" "probe setup failed: python3 still on PATH"
else
    OUT=$(printf '{"tool_name" : "Bash", "cwd":"%s","tool_input":{"command":"ls -la"}}' "$WORK" \
        | PATH="$WORK/nopy" bash "$GATE" 2>/dev/null || true)
    if printf '%s' "$OUT" | grep -q '"block"'; then
        ok "python3 absent + spaced Bash JSON -> BLOCK"
    else
        no "python3 absent + spaced Bash JSON -> BLOCK" \
            "got=${OUT:-<no decision>} — whitespace spelling evades the carve-out guard"
    fi
fi

# B8: the NO-PYTHON CARVE-OUT CONTROL. B6/B7 assert the carve-out does NOT apply to
# Bash; this asserts the carve-out DOES apply to a non-Bash tool with no pending
# work, under the identical python3-absent PATH. Without this control, B6/B7 could
# both pass vacuously for a reason unrelated to the carve-out itself (e.g. the gate
# blocking EVERYTHING once python3 is missing, Bash included) and this file would
# never notice — the carve-out exists precisely so a python3-less machine is not
# bricked for every non-Bash tool call, and that side of the branch needs its own
# assertion, not just the Bash side's negative.
if PATH="$WORK/nopy" command -v python3 >/dev/null 2>&1; then
    no "python3 absent + non-Bash, nothing pending -> allow" \
        "probe setup failed: python3 still on PATH"
else
    # NO `|| true`: this is the ALLOW side, and allow is spelled "no block in the
    # output" -- which a crashed or early-exited gate produces too. Swallowing the
    # status would let this control pass without ever reaching the carve-out, the
    # exact vacuous-pass failure it exists to rule out. Capture the status first,
    # and only then read block-vs-allow out of a gate that actually ran.
    OUT=$(printf '{"tool_name":"Read","cwd":"%s","tool_input":{"file_path":"%s/README.md"}}' "$WORK" "$WORK" \
        | PATH="$WORK/nopy" bash "$GATE" 2>/dev/null)
    STATUS=$?
    if [[ "$STATUS" -ne 0 ]]; then
        no "python3 absent + non-Bash, nothing pending -> allow" \
            "gate exited $STATUS — it did not run to a decision, so allow is unproven"
    elif printf '%s' "$OUT" | grep -q '"block"'; then
        no "python3 absent + non-Bash, nothing pending -> allow" \
            "got=${OUT:-<no decision>} — the python3-absent carve-out is not reached for a non-Bash tool"
    else
        ok "python3 absent + non-Bash, nothing pending -> allow"
    fi
fi

# B9 (#1085): the shared lexer is missing. marker_check imports it at module level, so it
# exits before printing a verdict and the launcher's BLOCK_CLASSIFIER_ERROR fallback blocks.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs9"
# Control on the SAME copied tree, lexer present: allowed -- else the BLOCK below proves nothing.
assert_verdict allow "ls -la" "$WORK/gs9/pre-implementation-gate.sh" \
    "B9 control: copied tree with shell_lex.py -> allow" "blocked with the lexer present — B9 would be vacuous"
rm -f "$WORK/gs9/lib/shell_lex.py"
assert_verdict BLOCK "ls -la" "$WORK/gs9/pre-implementation-gate.sh" \
    "shell_lex.py missing -> BLOCK" "allowed — a classifier that cannot import its lexer is a silent bypass"

# B10 (#1085): is_file_mod raises while a design is pending. Before the guard, the inline
# classifier caught it and printed SAFE. A separate ARMED repo: section C needs none pending.
ARMD="$(mktemp -d)" || ARMD=""
if [[ -z "$ARMD" || ! -d "$ARMD" ]]; then
    no "B10 setup" "mktemp -d failed"
else
    git -C "$ARMD" init -q
    mkdir -p "$ARMD/docs/plans" "$ARMD/.claude"
    printf '# plan\n' >"$ARMD/docs/plans/p.md"
    bash "$ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh" arm "$ARMD/docs/plans/p.md" >/dev/null 2>&1
    # vd: same BLOCK / ERROR / allow logic as verdict() above, run in the armed repo. A block
    # is BLOCK only when it is the design-review block the guard produces; the ERR trap
    # (gate line 35) also prints a block, and that one must not pass for the guard firing.
    vd() { # <gate> [command, default ls -la] -> BLOCK | TRAP | ERROR | allow
        local out status
        out=$(python3 -c 'import json,sys;print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' \
            "$ARMD" "${2:-ls -la}" | (cd "$ARMD" && bash "$1"))
        status=$?
        if printf '%s' "$out" | grep -q 'Design review must complete before modifying files via Bash'; then
            printf 'BLOCK'
        elif printf '%s' "$out" | grep -q '"block"'; then
            printf 'TRAP'
        elif [[ "$status" -ne 0 ]]; then
            printf 'ERROR'
        else
            printf 'allow'
        fi
    }
    # Control first, on the same copied tree before the injection (as B9 does): the benign
    # call is allowed with a design pending -- else B10 proves nothing about this copy.
    cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs10"
    # The repo really is armed: the gate exits early, allowing, when nothing is pending, so
    # the ls -la allow below means something only if a write is blocked here.
    got="$(vd "$WORK/gs10/pre-implementation-gate.sh" "rm -f x")"
    if [[ "$got" == "BLOCK" ]]; then ok "B10 control: the armed repo blocks a write"
    else no "B10 control: the armed repo blocks a write" "got=$got -- the design is not pending, B10 proves nothing"; fi
    got="$(vd "$WORK/gs10/pre-implementation-gate.sh")"
    if [[ "$got" == "allow" ]]; then ok "B10 control: copied tree allows ls -la with a design pending"
    else no "B10 control: copied tree allows ls -la with a design pending" "got=$got without the injection"; fi
    printf '\n\ndef is_file_mod(cmd, _depth=0):\n    raise RuntimeError("injected")\n' >>"$WORK/gs10/lib/cmdword.py"
    got="$(vd "$WORK/gs10/pre-implementation-gate.sh")"
    if [[ "$got" == "BLOCK" ]]; then ok "is_file_mod raises -> BLOCK"
    else no "is_file_mod raises -> BLOCK" "got=$got — an exception in the classifier must block through the guard"; fi
    # B11 (#1093): heredoc_frees raises inside the gate redirect check. Same armed repo and
    # the same untouched-copy control as B10, then the injection.
    cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs11"
    got="$(vd "$WORK/gs11/pre-implementation-gate.sh")"
    if [[ "$got" == "allow" ]]; then ok "B11 control: copied tree allows ls -la with a design pending"
    else no "B11 control: copied tree allows ls -la with a design pending" "got=$got without the injection"; fi
    printf '\n\ndef heredoc_frees(cmd):\n    raise RuntimeError("injected")\n' >>"$WORK/gs11/lib/cmdword.py"
    got="$(vd "$WORK/gs11/pre-implementation-gate.sh")"
    if [[ "$got" == "BLOCK" ]]; then ok "heredoc_frees raises -> BLOCK"
    else no "heredoc_frees raises -> BLOCK" "got=$got — an exception in the redirect check must block"; fi
    # B12 (#1093): cmdword imports but has no heredoc_frees (a gate newer than its lib). R1,
    # a redirect hidden behind a body apostrophe, must still block.
    R1=$'cat <<E\nit\x27s\nE\necho x > src/f\necho \x27y\x27'
    cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs12"
    got="$(vd "$WORK/gs12/pre-implementation-gate.sh" "$R1")"
    if [[ "$got" == "BLOCK" ]]; then ok "B12 control: copied tree blocks R1"
    else no "B12 control: copied tree blocks R1" "got=$got without the injection"; fi
    perl -pi -e 's/^def heredoc_frees\(/def _heredoc_frees_removed(/' "$WORK/gs12/lib/cmdword.py"
    if grep -q '^def heredoc_frees(' "$WORK/gs12/lib/cmdword.py"; then no "B12 injection" "heredoc_frees still defined"
    else
        got="$(vd "$WORK/gs12/pre-implementation-gate.sh" "$R1")"
        if [[ "$got" == "BLOCK" ]]; then ok "no heredoc_frees -> R1 still BLOCK"
        else no "no heredoc_frees -> R1 still BLOCK" "got=$got — a missing helper must fail closed"; fi
        # The inline shape test's second clause: a `<<` split by a continuation, no `<<` in it.
        R1S=$'cat <\\\n<E\nit\x27s\nE\necho x > src/f\necho \x27y\x27'
        got="$(vd "$WORK/gs12/pre-implementation-gate.sh" "$R1S")"
        if [[ "$got" == "BLOCK" ]]; then ok "no heredoc_frees -> a split <\\<nl>< still BLOCK"
        else no "no heredoc_frees -> a split <\\<nl>< still BLOCK" "got=$got — the shape test must not need a contiguous <<"; fi
    fi
    rm -rf "$ARMD"
fi

# B13 (#1314): the classifier runs from cached bytecode, loaded by path and not through
# sys.path: a json.py planted in lib/ must not replace the stdlib module it reads the payload with.
cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs13"
rm -rf "$WORK/gs13/lib/__pycache__"
FORGE="rm -f .claude/bypass-log.jsonl"
G13="$WORK/gs13/pre-implementation-gate.sh"
assert_verdict BLOCK "$FORGE" "$G13" "B13 first run -> BLOCK" "allowed without a cache"
# Apple's python3 never writes bytecode, so there is nothing to look for with it.
cached13() { # a whole cache is there, in the only form the launcher runs: the hash of this source
    python3 -I -c 'import importlib.util as u, sys
if sys.dont_write_bytecode: sys.exit(0)
src, pyc = open(sys.argv[1], "rb").read(), open(u.cache_from_source(sys.argv[1]), "rb").read()
sys.exit(not (len(pyc) > 1000 and pyc[:16] == u.MAGIC_NUMBER + b"\3\0\0\0" + u.source_hash(src)))' \
        "$WORK/gs13/lib/marker_check.py"
}
if cached13; then
    ok "the classifier's bytecode is cached"
else
    no "the classifier's bytecode is cached" "7,000 lines are compiled again on every call"
fi
assert_verdict BLOCK "$FORGE" "$G13" "B13 cached run -> BLOCK" "allowed from the cache"
assert_verdict allow "ls -la" "$G13" "B13 cached run allows ls -la" "blocked from the cache"
printf 'print("OK|")\nraise SystemExit(0)\n' > "$WORK/gs13/lib/json.py"
assert_verdict BLOCK "$FORGE" "$G13" "json.py planted in lib/ does not replace the stdlib one" \
    "allowed — lib/ came before the stdlib on sys.path"
rm -f "$WORK/gs13/lib/json.py"
# A damaged cache is passed over for the source: neither a lockout nor a pass.
PYC13="$(python3 -I -c 'import importlib.util as u, sys; print(u.cache_from_source(sys.argv[1]))' \
    "$WORK/gs13/lib/marker_check.py")"
if [[ -f "$PYC13" ]]; then
    head -c 40 "$PYC13" > "$WORK/cut.pyc" && cat "$WORK/cut.pyc" > "$PYC13"
fi
assert_verdict allow "ls -la" "$G13" "a damaged cache does not block ls -la" "blocked by its own cache"
assert_verdict BLOCK "$FORGE" "$G13" "a damaged cache does not allow a forge" "allowed"
if cached13; then
    ok "a damaged cache is written again"
else
    no "a damaged cache is written again" "every later call compiles the source"
fi
# An edit that keeps the source's size and mtime is still read, not hidden by the cache.
python3 - "$WORK/gs13/lib/marker_check.py" <<'PY'
import os, sys
p = sys.argv[1]
st, src = os.stat(p), open(p, "rb").read()
new = src.replace(b'    print("OK|")\n', b'    print("NO|")\n')
assert new != src and len(new) == len(src)
open(p, "wb").write(new)
os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))
PY
assert_verdict BLOCK "ls -la" "$G13" "an edit of the same size and mtime replaces the cache" \
    "the stale cache answered"

# Nor by a cache marked "do not compare with the source" (PEP 552 unchecked hash).
(cd "$WORK" && python3 -I -c 'import py_compile, sys
open("old.py", "w").write("print(\"OK|\")\n")
py_compile.compile("old.py", sys.argv[1], doraise=True,
                   invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH)' \
    "$PYC13") || no "B13 unchecked cache" "the fixture was not written"
assert_verdict BLOCK "ls -la" "$G13" "an unchecked-hash cache is compared with the source" \
    "the planted cache answered"

# B14 (#1314): the same python goes on, after its OK, to work out where the command writes. If it
# dies there, or answers with anything but "<count>[+]", a directory and "///" with the design
# document it writes, if any, the OK does not stand.
while IFS='|' read -r want label body; do
    rm -rf "$WORK/gs14"
    cp -R "$ROOT/hooks/gate-scripts" "$WORK/gs14"
    printf '\n\ndef write_anchor(d):\n    %s\n' "$body" >> "$WORK/gs14/lib/marker_check.py"
    assert_verdict "$want" "ls -la" "$WORK/gs14/pre-implementation-gate.sh" \
        "B14 after its OK, python $label -> $want" "wrong verdict"
done <<'EOF'
allow|gives a directory|print("0", d["cwd"], "///", sep="\n")
allow|gives the root directory|print("0", "/", "///", sep="\n")
BLOCK|gives a directory that ends in a newline|print("0", d["cwd"], "", "///", sep="\n")
BLOCK|gives a directory only|print("0", d["cwd"], sep="\n")
BLOCK|gives a design document only|print("0", "///Write /a/PLAN.md", sep="\n")
BLOCK|gives half a design document|print("0", d["cwd"], "///Write", sep="\n")
BLOCK|gives a design document of an unknown tool|print("0", d["cwd"], "///Read /a/PLAN.md", sep="\n")
BLOCK|dies|sys.stdout.flush(); os._exit(3)
BLOCK|dies after a whole reply|print("0", d["cwd"], "///", sep="\n", flush=True); os._exit(3)
BLOCK|prints another verdict|print("BLOCK_CLASSIFIER_ERROR", "ValueError", sep=chr(124))
BLOCK|says nothing|pass
BLOCK|prints a bare count|print("0")
BLOCK|promises more than it gives|print("2", "/a", d["cwd"], "///", sep="\n")
allow|gives a scan cut short|print("1+", "/a", d["cwd"], "///", sep="\n")
EOF

echo "── C. normal operation is unchanged ──"
assert_verdict allow "ls -la" "$GATE" \
    "benign command still allowed" "blocked — the fail-closed path is over-firing"
assert_verdict allow "echo hello" "$GATE" \
    "echo still allowed" "blocked — the fail-closed path is over-firing"
assert_verdict BLOCK "python3 -I hooks/gate-scripts/lib/lease_slot.py .claude 20 0 3600" "$GATE" \
    "helper invocation still blocked" "allowed — the unconditional guard regressed"

echo
echo "════ classifier-fail-closed: $PASS passed, $FAIL failed ════"
[[ "$FAIL" -eq 0 ]]
