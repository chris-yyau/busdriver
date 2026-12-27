#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1631 -- while a design review is pending, a > inside double quotes was
# read as a file write, so `rg "<em>|<i>" src` was refused. The contract:
#   - a > in double quotes is text when the quotes of the whole command are plain to read (A);
#   - a redirect, a quoted target and text a shell runs still block (B);
#   - where the quotes are not plain to read, the check reads the command as before (C);
#   - whatever bash writes through a redirect still blocks (D), well inside the hook timeout (E).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1
TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
WORK="$TMP/repo"
mkdir -p "$WORK/docs/plans" "$WORK/.claude" "$WORK/src" "$TMP/run" || { echo "  FAIL  mkdir"; exit 1; }
git init -q "$WORK" || { echo "  FAIL  git init"; exit 1; }
printf '# plan\n' >"$WORK/docs/plans/thing.md"
bash "$ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh" arm "$WORK/docs/plans/thing.md" >/dev/null 2>&1

python3 -I - "$ROOT" "$WORK" "$TMP/run" <<'EOF'
import json, os, random, re, shutil, subprocess, sys, time
ROOT, WORK, RUN = sys.argv[1:4]
sys.dont_write_bytecode = True
sys.path.insert(0, ROOT + "/hooks/gate-scripts/lib")
from cmdword import mask_quoted_gt
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def gate(cmd, tool="Bash"):
    inp = {"command": cmd} if tool == "Bash" else {"file_path": cmd}
    r = subprocess.run(["bash", ROOT + "/hooks/gate-scripts/pre-implementation-gate.sh"], cwd=WORK,
                       input=json.dumps({"tool_name": tool, "cwd": WORK, "tool_input": inp}),
                       capture_output=True, text=True, timeout=60)
    # A broken parser says so on stderr and allows. bash's own job-control race on macOS is no such sign.
    noise = [x for x in r.stderr.splitlines() if x.strip() and "child setpgid" not in x]
    if r.returncode != 0 or noise:
        return "error: exit %d %s" % (r.returncode, noise[:3])
    try:      # an allow says nothing; anything but a block decision is no verdict
        return json.loads(r.stdout)["decision"] if r.stdout.strip() else "allow"
    except (ValueError, KeyError, TypeError):
        return "error: " + r.stdout[:200]


got = gate(WORK + "/src/impl.py", "Write")
check(got == "block", "fixture: the pending review blocks a write", got)
if FAIL:
    sys.exit(1)

print("=== A. a > in double quotes is text ===")
for c in ('rg -n "<em>|<i>" src', 'grep -n "useState<string>" src/a.tsx', 'grep -o "class[^>]*" src/a.html',
          'node -e "x.then(m=>console.log(m))"', 'grep -rn "foo\\|<bar>" src | head -5', 'grep -n "a -> b$" src/a',
          'grep -n "<$tag>" src/a', 'grep -n "<\\"b\\">" "${d}/a"', 'cd src && rg "<<<<<<< HEAD|>>>>>>>" .',
          'rg "<em>" src\nrg "<b>" src', 'rg "<em>" \\\n  src', "rg '<i>' src; rg \"<it's>\" src",
          'x=$(rg -c "<em>" src); echo $x', 'grep "<a>" src/a#b', 'rg "<em>" src 2>/dev/null', 'rg "<em>" src 2>&1 | head',
          'git log --grep="a -> b"', 'echo \\$[1] "a>b"'):
    got = gate(c)
    check(got == "allow", "allows  %r" % c, got)

print("=== B. a redirect, a quoted target and text a shell runs still block ===")
for c in ('rg "<em>" src > src/f', 'echo "a > b" > src/f', 'echo x > "src/f"', 'echo x > "src/a>b"', 'echo x >"src/f"',
          'echo "a>b">src/f', 'echo "it\'s > x"; echo x > src/f; echo "that\'s"', 'bash -c "echo x > src/f"',
          'eval "echo x > src/f"', 'bash -c "echo $x > src/f"', 'bash -c "echo \\"x\\" > src/f"',
          'echo "echo x > src/f" | sh', 'bash <<< "echo x > src/f"', 'bash <(echo "echo x > src/f")', 'timeout 5 bash -lc "echo x > src/f"',
          'xargs -I{} sh -c "echo {} > src/f"', 'x="echo x > src/f"; eval "$x"', 'rg "<em>" src | tee src/f'):
    got = gate(c)
    check(got == "block", "blocks  %r" % c, got)

print("=== C. quotes that are not plain to read: as before, so a quoted > blocks ===")
for c in ('echo "$(echo x > src/f)"', 'echo "`echo x > src/f`"', 'echo "${x:-$(echo x > src/f)}"', 'echo `echo "a>b"`',
          "echo $'it\\'s' \"a>b\"", 'echo "a>b" # x', 'cat <<E\n"a>b"\nE', 'echo "$\\\n(echo x > src/f)"',
          # zsh ends arithmetic at its )), whatever quote is open, so this writes src/f there.
          'echo $(( "1 )) ; echo x > src/f ; (( "1 )) ; echo "a"', '(( i > 1 )); rg "<em>" src', 'echo $[1+1] "a>b"',
          'echo "$[a"]"; echo x > src/f; echo ##"', 'echo "$\\\n[a"]"; echo x > src/f; echo ##"'):
    check(mask_quoted_gt(c) == c, "unchanged  %r" % c, mask_quoted_gt(c))
    got = gate(c)
    check(got == "block", "blocks  %r" % c, got)

print("=== D. whatever bash writes through a redirect is still seen ===")
BASH, SEEN = shutil.which("bash"), re.compile(r">{1,2}\s*\S")
PIECES = ["'", '"', "\\", "$", "#", " ", "\n", ">", "<", "a", "f", "\\\n", "(", ")", "{", "}", ";", '"a>f"', "'a>f'", '\\"', "$x", "&"]
rand, bad, wrote, masked = random.Random(1631), [], 0, 0
for _ in range(2500):
    c = "echo " + "".join(rand.choice(PIECES) for _ in range(rand.randint(3, 12)))
    m = mask_quoted_gt(c)
    if m == c:
        continue
    masked += 1
    subprocess.run([BASH, "-c", c], cwd=RUN, stdin=subprocess.DEVNULL, capture_output=True, timeout=20,
                   env={"PATH": "/nonexistent"})
    files = os.listdir(RUN)
    for f in files:
        os.unlink(os.path.join(RUN, f))
    if files:
        wrote += 1
        if not SEEN.search(m):
            bad.append((c, files))
check(not bad, "%d masked commands, %d wrote a file" % (masked, wrote), bad[:5])
check(masked > 100 and wrote > 10, "the sample reaches both", (masked, wrote))

print("=== E. long commands stay far inside the 5 s hook timeout ===")
for unit in ('"a>b" ', '"', "'a' ", "\\>", "$", '"$x>" ', "#", '"\\'):
    c = "echo " + unit * (60000 // len(unit))
    start = time.process_time()
    mask_quoted_gt(c)
    t = time.process_time() - start
    check(t < 1, "%r x %d" % (unit, 60000 // len(unit)), "%.1fs" % t)

print()
print("════ gate-quoted-gt-1631: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
