#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1239 -- marker_check.py kept escapes inside `$'...'` undecoded, so a
# command word or a marker name spelled with them (`$'\164ouch' <marker>`) got past the forge
# guard while bash ran `touch`. A third reading now decodes each real `$'...'` span as bash
# does, beside the undecoded second one, so it can only add blocks. Escapes outside a
# `$'...'` span, or inside double quotes, are not decoded: bash does not decode them either.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLASSIFIER="${CLASSIFIER:-$ROOT/hooks/gate-scripts/lib/marker_check.py}"
# shellcheck source=/dev/null
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064

python3 -I - "$CLASSIFIER" <<'EOF'
import json, subprocess, sys
CLASSIFIER = sys.argv[1]
PASS = FAIL = 0


def verdict(cmd):
    p = json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}})
    try:
        r = subprocess.run([sys.executable, "-I", CLASSIFIER], input=p, capture_output=True,
                           text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return "TIMEOUT"
    return r.stdout.strip() if r.returncode == 0 else "ERROR"


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


M = ".claude/skip-litmus.local"
B = chr(92)
U = B + "u"   # kept apart: a literal backslash-u in this file reads as an escape to some tools

print("=== A. escapes in a real $'...' span spell what bash runs ===")
BLOCKED = [
    "$'" + B + "164ouch' " + M,                                  # octal
    "$'" + B + "x74ouch' " + M,                                  # hex
    "$'" + U + "0074ouch' " + M,                                 # unicode
    "$'" + B + "x74" + B + "x6f" + B + "x75" + B + "x63" + B + "x68' " + M,
    "$'" + B + "x72m' " + M,
    "env $'" + B + "x74ouch' " + M,                              # behind a wrapper
    "echo it" + B + "'s; $'" + B + "x74ouch' " + M,              # after an escaped quote
    "rm $'.claude/skip-litmus" + B + "056local'",                # in the marker name
    "echo x > .claude/$'skip-litmus" + B + "x2elocal'",          # in a redirect target
    "$'" + B + "x{74}ouch' " + M,                                # braced hex (3.2 and 5.3)
    "$'" + B + "x{174}ouch' " + M,                               # masked to a byte
    "rm $'.claude/skip-litmus" + B + "x{2e}local'",
    "echo x > .claude/$'skip-litmus" + B + "x{2e'local",          # no closing brace
]
for cmd in BLOCKED:
    v = verdict(cmd)
    check(v.startswith("BLOCK_MARKER"), "blocks %r" % cmd, v)

print("=== B. what bash does not decode, or does not run, stays allowed ===")
ALLOWED = [
    "echo $'" + B + "x74ouch' " + M,                             # an argument, not a command
    "printf '%s' $'" + B + "x74ouch' " + M,
    "grep $'" + B + "x74ouch' " + M,
    '"' + "$'" + B + "x74ouch'" + '" ' + M,                      # inside "...": not ANSI-C
    "ls $'" + B + "163' x",
    "echo $'" + B + "x74ouch'",
]
for cmd in ALLOWED:
    v = verdict(cmd)
    check(v == "OK|", "allows %r" % cmd, v)

print("=== C. the decoder reads \\x{...} as bash does ===")
sys.path.insert(0, CLASSIFIER.rsplit("/", 1)[0])
from shell_lex import _bash_ansi_c
for body, want in [("x{74}", "t"), ("x{174}", "t"), ("x{74", "t"), ("x{74}}", "t}"),
                   ("x{7}4", chr(7) + "4"), ("x{}z", ""), ("x{1F600}z", "")]:
    got = _bash_ansi_c(B + body)
    check(got == want, "decodes %r" % (B + body), repr(got))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
