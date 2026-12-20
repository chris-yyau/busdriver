#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1491 -- _interpreter_name returned the first member of a frozenset
# that a glob command word matched, and set order follows the hash seed, so `* a` read as
# `sh` (and `a` as a program it runs) under some seeds and as another shell under the
# rest. The contract: the answer is the same under every seed, and is `sh` whenever the
# glob can name it, the stricter reading.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }

python3 -I - "$LIB" "$TMP" <<'EOF'
import os, subprocess, sys
LIB, TMP = sys.argv[1:3]
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


# Not -I: it ignores PYTHONHASHSEED. -B and a scratch cwd keep the child from writing
# bytecode next to the locked sources or importing from where it runs.
PROBE = ("import sys; sys.path.insert(0, sys.argv[1]); import gitcmd_detect as g; "
         "print([g._interpreter_name(t) for t in ('*', '*sh', '?ash', '/bin/ba?h')], "
         "g.git_ref_op('* a', True)[5])")
seen = {}
for seed in range(16):
    env = dict(os.environ, PYTHONHASHSEED=str(seed))
    r = subprocess.run([sys.executable, "-B", "-c", PROBE, LIB], cwd=TMP, env=env,
                       capture_output=True, text=True, timeout=60)
    seen.setdefault((r.returncode, r.stdout.strip(), r.stderr.strip()[-200:]), []).append(seed)

check(len(seen) == 1, "the same answer under hash seeds 0 to 15", seen)
want = "['sh', 'sh', 'bash', 'bash'] True"
for (rc, out, err), seeds in seen.items():
    check(rc == 0 and out == want, "seeds %s: %s" % (seeds, want), "rc=%d out=%r err=%r" % (rc, out, err))

print("\n%d passed, %d failed" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
