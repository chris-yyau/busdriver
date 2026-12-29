#!/usr/bin/env bash
# #1109: marker_check's helper scan walked commands up to 65,536 characters in full, and a
# 65,000-character command took 5.66s on an Apple-silicon Mac -- past the 5s hook deadline,
# which the harness reads as ALLOW (#553). The full walk now stops at 32,768 characters
# (cmdword's _LEX_READING_MAX); anything longer fails closed as UNSCANNABLE without the walk.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064

# A repo with a design pending, so the gate's file-modifying branch runs too.
ARMED=""
trap 'rm -rf ${ARMED:+"$ARMED"}' EXIT
ARMED="$(mktemp -d)" || ARMED=""
[[ -n "$ARMED" && -d "$ARMED" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$ARMED" init -q || { echo "  FAIL  git init (armed)"; exit 1; }
mkdir -p "$ARMED/docs/plans" "$ARMED/.claude"
printf '# plan\n' >"$ARMED/docs/plans/thing.md"
bash "$LIB/resolve-repo-dir.sh" arm "$ARMED/docs/plans/thing.md" >/dev/null 2>&1 \
    || { echo "  FAIL  arming the design marker"; exit 1; }
# And one with nothing pending, where only the unconditional marker guard can block.
CLEAN=""
trap 'rm -rf ${ARMED:+"$ARMED"} ${CLEAN:+"$CLEAN"}' EXIT
CLEAN="$(mktemp -d)" || CLEAN=""
[[ -n "$CLEAN" && -d "$CLEAN" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$CLEAN" init -q || { echo "  FAIL  git init (clean)"; exit 1; }
# The registered hook runs from a copy: the launcher's PATH can pick another python3 than the
# default one, whose cache in the checkout then fails gate-integrity --check (#1652).
PLUGIN=""
trap 'rm -rf ${ARMED:+"$ARMED"} ${CLEAN:+"$CLEAN"} ${PLUGIN:+"$PLUGIN"}' EXIT
PLUGIN="$(mktemp -d)" || PLUGIN=""
[[ -n "$PLUGIN" && -d "$PLUGIN" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
cp -R "$ROOT/hooks" "$ROOT/scripts" "$PLUGIN/" || { echo "  FAIL  copying the plugin"; exit 1; }

python3 -I - "$LIB" "$ROOT" "$ARMED" "$CLEAN" "$PLUGIN" <<'EOF'
import json, os, re, subprocess, sys, time
LIB, ROOT, ARMED, CLEAN, PLUGIN = sys.argv[1:6]
HOOK_LIB = os.path.join(PLUGIN, "hooks/gate-scripts/lib")
# The hook exactly as hooks.json registers it, so the timings include the launcher's cost:
# the 5s deadline is charged to the whole registered command, not to the gate script alone.
HOOK = [os.path.join(HOOK_LIB, "contained-launch.sh"), "closed", "PATH=/usr/bin:/bin",
        "CLAUDE_PLUGIN_ROOT=" + PLUGIN, "/bin/bash", os.path.join(HOOK_LIB, "sanitized-gate.sh"),
        "pre-implementation-gate.sh"]
DESIGN_REASON = "Design review must complete before modifying files via Bash"
PASS = FAIL = 0


def ok(m):
    global PASS
    PASS += 1
    print("  ok    " + m)


def no(m, why):
    global FAIL
    FAIL += 1
    print("  FAIL  %s :: %s" % (m, why))


def marker(cmd):
    payload = json.dumps({"tool_name": "Bash", "cwd": ARMED, "tool_input": {"command": cmd}})
    t = time.monotonic()
    r = subprocess.run([sys.executable, os.path.join(HOOK_LIB, "marker_check.py")], input=payload,
                       capture_output=True, text=True, cwd=ARMED, timeout=60)
    if r.returncode != 0:
        return "crashed(rc=%d)" % r.returncode, time.monotonic() - t
    return r.stdout.strip().split("|", 1)[0], time.monotonic() - t


def gate(cmd, repo):
    # Returns the parsed decision: "block", "allow" (empty output, exit 0), "crashed" or "malformed".
    payload = json.dumps({"tool_name": "Bash", "cwd": repo, "tool_input": {"command": cmd}})
    t = time.monotonic()
    r = subprocess.run(HOOK, input=payload, capture_output=True, text=True, cwd=repo, timeout=60)
    dt = time.monotonic() - t
    out = r.stdout.strip()
    if r.returncode != 0:
        # A hook that dies before deciding is not an allow, even if the harness reads it as one.
        return "crashed", "rc=%d %s" % (r.returncode, r.stderr[-200:]), dt
    if not out:
        return "allow", "", dt
    try:
        d = json.loads(out)
    except ValueError:
        return "malformed", out[:200], dt
    # The gate's block_emit shape, exactly: both decision fields agree and carry the same
    # string reason. Anything else is malformed rather than a block.
    hso = d.get("hookSpecificOutput") if isinstance(d, dict) else None
    if (isinstance(hso, dict) and d.get("decision") == "block"
            and hso.get("hookEventName") == "PreToolUse" and hso.get("permissionDecision") == "deny"
            and isinstance(d.get("reason"), str) and d.get("reason") == hso.get("permissionDecisionReason")):
        return "block", d["reason"], dt
    return "malformed", out[:200], dt


def has(why, needle):
    return isinstance(why, str) and needle in why


if any(ROOT + "/hooks/" in a for a in HOOK):
    no("the hook does not run from the checkout", HOOK)
else:
    ok("the hook does not run from the checkout")
# Controls: the armed repo really has a design pending, and the clean one does not.
for label, repo, want in (("blocked in the armed", ARMED, "block"), ("allowed in the clean", CLEAN, "allow")):
    d, why, _ = gate("echo hi > src/a.py", repo)
    # The armed control must see the design-review denial itself, not any block.
    if d == want and (want == "allow" or has(why, DESIGN_REASON)):
        ok("control: a write is %s repo" % label)
    else:
        no("control: a write is %s repo" % label, "decision=%s %s" % (d, why[:120]))

# The two limits name the same bound; a drift reopens the window one of them closed.
src_mc = open(os.path.join(LIB, "marker_check.py")).read()
src_cw = open(os.path.join(LIB, "cmdword.py")).read()
m1 = re.search(r"^_HELPER_SCAN_MAX = (\d+)$", src_mc, re.M)
m2 = re.search(r"^_LEX_READING_MAX = (\d+)$", src_cw, re.M)
if m1 and m2 and m1.group(1) == m2.group(1) == "32768":
    ok("marker_check._HELPER_SCAN_MAX == cmdword._LEX_READING_MAX == 32768")
else:
    no("scan ceilings in step", "marker_check=%s cmdword=%s" % (m1 and m1.group(1), m2 and m2.group(1)))
# _write_extras has a cap of its own, in step with the gate's BASH_MOD check; no other may be left.
if src_mc.count("65536") == 1 and re.search(r"^def _write_extras\(cmd\):\n(    .*\n)*?    if len\(cmd\) > 65536:\n", src_mc, re.M):
    ok("the only 65536 in marker_check is the cap of _write_extras")
else:
    no("the only 65536 in marker_check is the cap of _write_extras", "found another")


# The boundary: a plain long word is scanned at the ceiling and refused one past it.
def word(n):
    return "echo " + "y" * (n - len("echo "))


v, _ = marker(word(32768))
if v == "OK":
    ok("32,768 characters is still scanned (OK)")
else:
    no("32,768 characters is still scanned", "verdict=%r" % v)
v, dt = marker(word(32769))
if v == "BLOCK_UNSCANNABLE" and dt < 2.0:
    ok("32,769 characters fails closed as unscannable (%.2fs)" % dt)
else:
    no("32,769 characters fails closed as unscannable", "verdict=%s %.2fs" % (v, dt))


# The issue's shapes. At the ceiling the full walk still runs, and must decide inside the 5s
# hook deadline; past it the walk is skipped and the guard refuses at once.
def shaped(unit, n):
    head = ': "$(# x\\\n$\'\necho '
    tail = '; ls)"'
    body = (unit * n)[: n - len(head) - len(tail)]
    return head + body + tail


# The gate's own reason for BLOCK_UNSCANNABLE: a block for any other cause (a precautionary
# error block, the pending design) must not satisfy the rows past the ceiling.
UNSCANNABLE_REASON = "too large or too deeply nested for the gate to determine"
SHAPES = (("\\n", "\n"), (";\\n", ";\n"), ("&\\n", "&\n"), ("`", "`"))
for name, unit in SHAPES:
    cmd = shaped(unit, 32768)
    v, dt = marker(cmd)
    if v == "OK" and dt < 4.5:
        ok("32,768-char %s shape is walked and found clean in %.2fs" % (name, dt))
    else:
        no("32,768-char %s shape is walked and found clean" % name, "verdict=%r %.2fs" % (v, dt))
    # The whole hook, not just the marker scan, has to finish inside the 5s deadline.
    for label, repo in (("nothing pending", CLEAN), ("a design pending", ARMED)):
        d, why, dt = gate(cmd, repo)
        # Clean repo: nothing can block this read-only shape. Armed repo: either outcome is a
        # decision, but a block must be the design-review one, not a precautionary error block.
        decided = d == "allow" if repo == CLEAN else (
            d == "allow" or (d == "block" and has(why, DESIGN_REASON)))
        if decided and dt < 4.0:
            ok("32,768-char %s shape: full gate decides (%s) with %s in %.2fs" % (name, d, label, dt))
        else:
            no("32,768-char %s shape: full gate decides with %s" % (name, label), "decision=%s %.2fs %s" % (d, dt, why[:120]))
# #1196: an upper-case command word is folded wherever marker_check compares a name. The full
# gate must still decide inside the deadline.
UP = shaped("\n", 32768).replace("\necho ", "\nECHO ", 1)
for label, repo in (("nothing pending", CLEAN), ("a design pending", ARMED)):
    d, why, dt = gate(UP, repo)
    decided = d == "allow" if repo == CLEAN else (
        d == "allow" or (d == "block" and has(why, DESIGN_REASON)))
    if "ECHO" in UP and decided and dt < 4.0:
        ok("32,768-char upper-case shape: full gate decides (%s) with %s in %.2fs" % (d, label, dt))
    else:
        no("32,768-char upper-case shape: full gate decides with %s" % label, "decision=%s %.2fs %s" % (d, dt, why[:120]))
# A heredoc at the ceiling: cmdword reads it in full alongside marker_check's two walks,
# so it is the joint worst case and must still decide inside the deadline.
HD = ': "$(# x\\\n$\'\ncat <<E\n'
HD = HD + "\n" * (32768 - len(HD) - len('\nE\n; ls)"')) + '\nE\n; ls)"'
for label, repo in (("nothing pending", CLEAN), ("a design pending", ARMED)):
    d, why, dt = gate(HD, repo)
    decided = d == "allow" if repo == CLEAN else (
        d == "allow" or (d == "block" and has(why, DESIGN_REASON)))
    if len(HD) == 32768 and decided and dt < 4.0:
        ok("32,768-char heredoc shape: full gate decides (%s) with %s in %.2fs" % (d, label, dt))
    else:
        no("32,768-char heredoc shape: full gate decides with %s" % label, "len=%d decision=%s %.2fs %s" % (len(HD), d, dt, why[:120]))
# #1446: #1239 added a third reading that decodes $'...' spans; it runs only up to
# marker_check._THIRD_READING_MAX characters. A command at that cap with a live span runs all
# three readings, so each shape is timed there through the whole gate. One character more must
# fail closed, which proves the row really reaches the third reading.
m3 = re.search(r"^_THIRD_READING_MAX = (\d+)$", src_mc, re.M)
if not m3:
    no("marker_check._THIRD_READING_MAX is defined", "not found")
else:
    T3 = int(m3.group(1))
    PRE = "echo $'" + chr(92) + "x41' ; "
    for name, unit in SHAPES:
        at, past = PRE + shaped(unit, T3 - len(PRE)), PRE + shaped(unit, T3 + 1 - len(PRE))
        v, _ = marker(past)
        if len(past) == T3 + 1 and v == "BLOCK_UNSCANNABLE":
            ok("%d-char %s shape with a $' span fails closed past the third-reading cap" % (T3 + 1, name))
        else:
            no("%d-char %s shape with a $' span fails closed past the third-reading cap" % (T3 + 1, name), "len=%d verdict=%r" % (len(past), v))
        for label, repo in (("nothing pending", CLEAN), ("a design pending", ARMED)):
            d, why, dt = gate(at, repo)
            decided = d == "allow" if repo == CLEAN else (
                d == "allow" or (d == "block" and has(why, DESIGN_REASON)))
            if len(at) == T3 and decided and dt < 4.0:
                ok("%d-char %s shape, three readings: full gate decides (%s) with %s in %.2fs" % (T3, name, d, label, dt))
            else:
                no("%d-char %s shape, three readings: full gate decides with %s" % (T3, name, label), "len=%d decision=%s %.2fs %s" % (len(at), d, dt, why[:120]))
for name, unit in SHAPES:
    cmd = shaped(unit, 65000)
    v, dt = marker(cmd)
    if v == "BLOCK_UNSCANNABLE" and dt < 2.0:
        ok("65,000-char %s shape fails closed as unscannable in %.2fs" % (name, dt))
    else:
        no("65,000-char %s shape fails closed as unscannable" % name, "verdict=%r %.2fs" % (v, dt))
    # Through the whole gate, in a repo with NOTHING pending: only the marker guard can block.
    d, why, dt = gate(cmd, CLEAN)
    if d == "block" and has(why, UNSCANNABLE_REASON) and dt < 2.5:
        ok("65,000-char %s shape: full gate blocks with nothing pending in %.2fs" % (name, dt))
    else:
        no("65,000-char %s shape: full gate blocks with nothing pending" % name, "decision=%s %.2fs %s" % (d, dt, why[:120]))
    d, why, dt = gate(cmd, ARMED)
    if d == "block" and has(why, UNSCANNABLE_REASON) and dt < 2.5:
        ok("65,000-char %s shape: full gate blocks with a design pending in %.2fs" % (name, dt))
    else:
        no("65,000-char %s shape: full gate blocks with a design pending" % name, "decision=%s %.2fs %s" % (d, dt, why[:120]))

print("test-gate-scan-ceiling-1109.sh: %d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
