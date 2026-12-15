#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1247 -- the design gate's classifier (cmdword) compared program
# names case-sensitively, but macOS APFS resolves RM, SUDO and Cp to rm, sudo and cp. So
# a re-cased write verb, wrapper or dispatcher was read as an unknown word and the write
# went through while a design was pending. cmdword._basename now uses the rule the forge
# guard got in #1196 (shell_lex._bn, one copy for both). The contract:
#   - a re-cased program name gets the verdict its lowercase spelling gets (section B),
#     that spelling's over-blocks included (section E);
#   - a bash builtin or keyword with no program of that name keeps its spelling: EXEC and
#     EVAL are unknown commands, not exec and eval; a git subcommand is matched as written
#     (git LOG is not git log), and an option is never folded (find -DELETE is no -delete);
#   - folding never widens an allow: no command main blocks is allowed (section C);
#   - the regex fallback for unparseable commands folds the same way, so it stays wider
#     than the classifier (section D).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/hooks/gate-scripts/pre-implementation-gate.sh"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064

ARMED=""
trap 'rm -rf ${ARMED:+"$ARMED"}' EXIT
ARMED="$(mktemp -d)" || ARMED=""
[[ -n "$ARMED" && -d "$ARMED" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$ARMED" init -q
mkdir -p "$ARMED/docs/plans" "$ARMED/.claude" "$ARMED/src"
printf '# plan\n' >"$ARMED/docs/plans/thing.md"
bash "$ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh" arm "$ARMED/docs/plans/thing.md" >/dev/null 2>&1

# The baseline is lib/ at the merge base with origin/main, as in the #1085 suite: a missing
# ref or merge base FAILS rather than skips the no-widening check. On main itself it is the
# first parent, unless lib/ has uncommitted changes, which HEAD is then the baseline for.
BASE="$ARMED/baseline"
BASE_LIB=""
head_sha="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)" || head_sha=""
# git diff --quiet exits 1 for changes and above 1 on error, which leaves BASE_LIB empty.
# shellcheck disable=SC2312  # every step's status is tested by the && chain
if base_sha="$(git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null)" && [[ -n "$base_sha" ]] \
   && { [[ "$base_sha" != "$head_sha" ]] \
        || { git -C "$ROOT" diff --quiet HEAD -- hooks/gate-scripts/lib; lib_rc=$?
             [[ "$lib_rc" -eq 1 ]] \
             || { [[ "$lib_rc" -eq 0 ]] && base_sha="$(git -C "$ROOT" rev-parse -q --verify 'HEAD^1^{commit}')"; }; }; } \
   && mkdir "$BASE" && git -C "$ROOT" archive -o "$BASE.tar" "$base_sha" hooks/gate-scripts/lib \
   && tar -x -f "$BASE.tar" -C "$BASE" \
   && [[ -f "$BASE/hooks/gate-scripts/lib/cmdword.py" ]]; then
    BASE_LIB="$BASE/hooks/gate-scripts/lib"
fi

python3 -I - "$GATE" "$LIB" "$ARMED" "$BASE_LIB" "$ROOT" <<'EOF'
import ast, json, subprocess, sys
GATE, LIB, ARMED, BASE_LIB, ROOT = sys.argv[1:6]
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def hook(cmd, cwd=None):
    cwd = cwd or ARMED
    p = json.dumps({"tool_name": "Bash", "cwd": cwd, "tool_input": {"command": cmd}})
    try:
        r = subprocess.run(["bash", GATE], input=p, cwd=cwd, capture_output=True, text=True,
                           timeout=30)
    except subprocess.TimeoutExpired:
        return "error:timeout"
    if r.returncode != 0:
        return "error:exit %d" % r.returncode
    if "Pre-implementation gate error" in r.stdout:
        return "error:gate ERR trap"
    out = r.stdout.strip()
    if not out:
        return "allow"
    try:
        decision = json.loads(out).get("decision")
    except (ValueError, AttributeError):
        return "error:output %r" % out[:80]
    return "block" if decision == "block" else "error:decision %r" % (decision,)


# One process per lib/, so the baseline's cmdword never imports this tree's shell_lex.
VERDICTS = r'''
import json, sys
sys.path.insert(0, sys.argv[1])
import cmdword
out = []
for c in json.load(sys.stdin):
    try:
        out.append(int(bool(cmdword.is_file_mod(c))))
    except Exception as e:
        out.append("E:" + type(e).__name__)
json.dump(out, sys.stdout)
'''


def verdicts(lib, cmds, strict=True):
    """1/0 per command. An exception fails the suite for this tree (strict); the baseline's
    reads as the write the gate makes of it."""
    r = subprocess.run([sys.executable, "-I", "-c", VERDICTS, lib], input=json.dumps(cmds),
                       capture_output=True, text=True, timeout=600)
    out = json.loads(r.stdout) if r.returncode == 0 else []
    if len(out) != len(cmds):     # a short or failed worker must not shrink the comparison
        check(False, "verdict worker answered every input (%s)" % lib,
              "exit %d, %d of %d" % (r.returncode, len(out), len(cmds)))
        out = (out + ["E:missing"] * len(cmds))[:len(cmds)]
    errs = [(c, v) for c, v in zip(cmds, out) if not isinstance(v, int)]
    if strict:
        check(not errs, "no classifier exception over %d inputs (%s)" % (len(cmds), lib),
              "%d raised, e.g. %r" % (len(errs), errs[:3]))
    return [v if isinstance(v, int) else 1 for v in out]


print("=== A. through the hook, with a design pending ===")
check(hook("rm -rf src") == "block", "fixture: a design is pending in the armed repo")
BLOCKED = ["RM src/x.py", "Rm -rf src", "SUDO rm src/x.py", "Sudo rm src/x.py", "ENV rm src/x",
           "NOHUP rm src/x", "TIME rm src/x", "TIMEOUT 5 rm src/x", "echo x | XARGS rm",
           "echo x | TEE src/f", "CP a src/x", "MV src/a src/b", "BASH -c 'rm src/x'",
           "Zsh -c 'rm src/x'", "GIT rm src/x", "Git clean -fd", "/BIN/RM src/x",
           "/bin/Rm src/x", "SED -i s/a/b/ src/x", "FIND src -delete",
           "sudo -u GIT -p status git checkout .", "SUDO -u GIT status Git checkout .",
           "sudo -u git status git checkout .",
           "GIT checkout -- git", "B\"A\"SH <(printf 'rm -rf src')",
           "cat <(printf 'rm -rf src') | B\"A\"SH", "INﬆALL a src/x"]
ALLOWED = ["ls src", "echo RM src/x", "grep -nE 'RM |MV ' src/x", "EXEC rm src/x",
           "EVAL 'rm src/x'", "for RM in a b; do echo $RM; done", "cat src/x | GREP rm",
           "find src -DELETE", "find src -name -DELETE", "find src -path '*/-DELETE'",
           "git grep git src/x", "git diff -- git src/x", "GIT grep git src/x", "< src/x GIT status",
           "printf '%s' 'find . -name -DELETE' | bash"]
# A fold must never erase a match: U+0345 folds to a word character, U+017F to s (#1247).
BLOCKED += ["printf '%s' 'echo \u0345rm sample' | bash", "grep 'rm sample' \u017fbash <(echo example)",
            "printf '%s' 'echo \u0345RM sample' | bash",
            "printf '%s' 'echo \u0345in\ufb06all a src/x' | bash"]
# Stated over-block: behind a wrapper every `git` is judged as the program (cmdword
# _dispatcher_verdict), the wrapped regime's trade, as `sudo grep -n rm f` blocks.
# Unwrapped, the first `git` is judged as main judges it, so a redirect operand spelled git
# blocks in any case, as main blocks `< git git status` (parity, over-block included).
STATED_OVER_BLOCK = ["env git grep git src/x", "< GIT git status", "< Git git status"]
for c in BLOCKED:
    v = hook(c)
    check(v == "block", "blocks  " + c, v)
for c in ALLOWED:
    v = hook(c)
    check(v == "allow", "allows  " + c, v)
for c in STATED_OVER_BLOCK:
    v = hook(c)
    check(v == "block", "stated over-block  " + c, v)

# Run from a repository with nothing pending, writing into the armed one: the gate finds
# the destination by the program name (gitcmd_detect write anchors), folded too.
import tempfile as _tf
import shlex as _sx
with _tf.TemporaryDirectory() as CLEAN:
    subprocess.run(["git", "-C", CLEAN, "init", "-q"], check=True)
    _A, _AS = _sx.quote(ARMED), _sx.quote(ARMED + "/src")
    _C = _sx.quote(CLEAN)   # same shapes into the clean repo allow: the destination decides
    for c, want in (("echo x | tee %s/f" % _AS, "block"), ("echo x | TEE %s/f" % _AS, "block"),
                    ("GIT -C %s clean -fd" % _A, "block"), ("ls %s" % _AS, "allow"),
                    # A launcher option must not swallow the re-cased word, and the exact
                    # walk still counts: `-u GIT` is sudo's user there.
                    ("sudo -n GIT -C %s clean -fd" % _A, "block"),
                    ("sudo -u GIT git -C %s clean -fd" % _A, "block"),
                    ("echo x | TEE %s/f" % _C, "allow"), ("GIT -C %s clean -fd" % _C, "allow")):
        v = hook(c, CLEAN)
        check(v == want, "from a clean repo: %s  %s" % (want, c.replace(_AS, "<armed>/src").replace(_A, "<armed>").replace(_C, "<clean>")), v)

sys.path.insert(0, LIB)
import cmdword, shell_lex

print("=== B. a re-cased program gets its lowercase verdict ===")
names = sorted(cmdword._MOD_VERBS | cmdword._WRAPPERS | set(cmdword._DISPATCHERS)
               | {"bash", "sh", "zsh", "sed", "find", "python3"})
rows = []
for w in names:
    for tail in (" src/x", " rm src/x", " -c 'rm src/x'"):
        rows.append((w + tail, [w.upper() + tail, w.title() + tail]))
flat = [c for low, vs in rows for c in [low] + vs]
got = dict(zip(flat, verdicts(LIB, flat)))
for low, vs in rows:
    w = low.split(" ", 1)[0]
    if shell_lex._fold(w) in shell_lex._CASE_ONLY_WORDS:
        for v in vs:      # EXEC is no program on APFS: re-cased, it runs nothing
            check(got[v] == 0, "case-only  " + v, "blocked")
        continue
    bad = [v for v in vs if got[v] != got[low]]
    check(not bad, "parity  " + low, "%s differ from %d" % (bad, got[low]))
import gitcmd_detect
for _c, _want in (("sudo -n GIT -C /w -C TEE clean -fd", ["/w/TEE"]),
                  ("git -C /w -C TEE clean -fd", ["/w/TEE"]),
                  ("sudo -n /usr/bin/GIT -C /w clean -fd", ["/w"])):
    _st = {}
    _wa = list(gitcmd_detect.write_anchors(_c, lambda c: True, _st))
    check(_wa == _want and not _st.get("incomplete"), "write anchors keep operand case: " + _c, (_wa, _st))
for _l in ("", "sudo -n ", "env -i ", "command "):
    for _g in ("git", "GIT", "Git", "/usr/bin/GIT"):
        for _o in ("TEE", "tee", "Git"):
            _c = "%s%s -C /w -C %s clean -fd" % (_l, _g, _o)
            _wa = list(gitcmd_detect.write_anchors(_c, lambda c: True))
            check(_wa == ["/w/" + _o], "write anchor of " + _c, _wa)
for _c in ("< git GIT -C /w clean -fd", "X=a/git GIT -C /w clean -fd"):
    _wa = list(gitcmd_detect.write_anchors(_c, lambda c: True))
    check(_wa == ["/w"], "write anchor of " + _c, _wa)
for _c, _want in (("BASH -c 'git -C /w clean -fd'", ["/w"]), ("/bin/Sh -c 'tee /w/f'", ["/w/f"]),
                  ("env -i BASH -c 'tee /w/f'", ["/w/f"]), ("sudo -n Sh -c 'git -C /w clean -fd'", ["/w"]),
                  ("X=$((1 + 2)) BASH -c 'tee /w/f'", ["/w/f"])):
    _wa = list(gitcmd_detect.write_anchors(_c, lambda c: True))
    check(_wa == _want, "re-cased shell payload anchored: " + _c, _wa)
for _c in ("git -C /w clean -fd -- tee", "git -C /w clean -fd -- TEE"):
    _calls = []
    list(gitcmd_detect.write_anchors(_c, lambda c: _calls.append(c) or True))
    check(len(_calls) == 1, "one classification for " + _c, _calls)
_st = {}
_wa = list(gitcmd_detect.write_anchors("git -C /w clean -fd -- " + " ".join(["TEE"] * 9), lambda c: True, _st))
check(_wa == ["/w"] and not _st.get("incomplete"), "re-cased pathspecs are data", (_wa, _st))
check(cmdword.is_file_mod("git LOG -1") and cmdword.is_file_mod("git FROB -1"),
      "a git subcommand is matched as written: an unknown one is a write", "git LOG read as git log")
_cap = cmdword._MAX_DISPATCHER_HITS
check(not cmdword.is_file_mod("sudo " + " ".join(["git status"] * _cap)),
      "at the hit cap every hit is judged", "blocked")
check(cmdword.is_file_mod("sudo " + " ".join(["git status"] * (_cap + 1))),
      "past the hit cap a wrapped command is called a write")
# Classifier-level rows from review: bash would run `<dir/status` here, so these pin
# is_file_mod (main blocks the first; every `git` up to the command word is judged in any
# spelling), not a git invocation.
for c in ("< GIT '<dir/status' < git git status", "< git '<dir/status' < git git status",
          "< GIT '<dir/status' < git Git status"):
    check(cmdword.is_file_mod(c), "classifier blocks  " + c)

# Unwrapped, the cap counts judged positions once each, the command word included. A unit
# check on tokens: a read hit before the command word is not a shape real commands take.
def _unwrapped(n):
    toks = ["<", "git", "status"] * n + ["git", "status"]
    return cmdword._dispatcher_verdict(toks, wrapped=False, at=len(toks) - 2)
check(_unwrapped(_cap - 1) == (True, False), "unwrapped: at the hit cap every hit is judged",
      _unwrapped(_cap - 1))
check(_unwrapped(_cap) == (True, True), "unwrapped: past the hit cap the command is a write",
      _unwrapped(_cap))

print("=== C. folding never widens an allow ===")
corpus = set()
for rel in ("hooks/gate-scripts/lib/cmdword_demo_fixtures.py", "tests/fixtures/cmdword_1085.py",
            "tests/fixtures/heredoc_1093.py", "tests/fixtures/psub-grid.py"):
    for n in ast.walk(ast.parse(open(ROOT + "/" + rel).read())):
        if isinstance(n, ast.Constant) and isinstance(n.value, str) and 2 < len(n.value) < 1500:
            corpus.add(n.value)
inputs = set(corpus) | set(flat)
for c in corpus:
    toks = c.split(" ")
    inputs.add(c.upper())
    for i, t in enumerate(toks[:4]):
        for f in (t.upper(), t.title()):
            inputs.add(" ".join(toks[:i] + [f] + toks[i + 1:]))
inputs = sorted(inputs)
if not BASE_LIB:
    check(False, "baseline lib/ extracted", "no origin/main or merge base")
else:
    here, base = verdicts(LIB, inputs), verdicts(BASE_LIB, inputs, strict=False)
    # Fixtures #1260 moves from block to allow on purpose: main's lexer found no end after a
    # nested substitution (`$(echo $(true)#tag)`) and blocked what it could not read. Each is
    # read-only. A re-cased spelling is exempt only with its lowercase verdict, so folding still
    # never widens. Remove once #1260 is in the baseline.
    LEXER_FIXED = {": $(echo $(true)#tag)", ": $(echo $(true)#tag); ", ": $(echo case $(true)#tag); ",
                   ": $(echo $(true)#tag); cat <(case x in x) true;; esac)[[ y",
                   "cat <(echo <(true)#x; ls)", "echo $(echo $(true)#tag)"}
    hv = dict(zip(inputs, here))
    widened = [c for c, h, b in zip(inputs, here, base)
               if b and not h and not (c.lower() in LEXER_FIXED and hv.get(c.lower()) == h)]
    check(not widened, "no allow widened over %d inputs" % len(inputs),
          "%d widened, e.g. %r" % (len(widened), widened[:5]))
    # A fixture that re-cases a program name (`RM src/x.py`) is meant to change verdict:
    # list it here, by hand, when one is added. None is today.
    RECASED_FIXTURES = set()
    # A fixture another fix moves from allow to block against the baseline, on purpose: #1101's
    # continued heredoc in a bash -c program writes src/f, and main reads past it. Remove it once
    # that fix is in the baseline. "No allow widened" above still covers it.
    VERDICT_FIXED = {"bash -c 'cat <<A\nit'\\''s\nA\ncat <\\\n<B\nhi\nB\necho x > src/f\necho \"'",
                     "bash -c $'echo x \\x{3e} src/f'"}   # #1239: bash decodes \x{…}
    lower = [c for c, h, b in zip(inputs, here, base)
             if c in corpus and c not in RECASED_FIXTURES | VERDICT_FIXED | LEXER_FIXED and h != b]
    check(not lower, "every fixture command keeps its verdict",
          "%d changed, e.g. %r" % (len(lower), lower[:5]))

print("=== E. stated over-blocks: the lowercase spelling's own ===")
# A word is folded wherever the classifier compares a name, data included (a redirect
# target, program text piped into a shell), so a re-cased spelling blocks exactly where
# its lowercase spelling already blocks on main. Accepted: lowercase parity (#1196, #1247).
PARITY = [("< SED < -i sed -n p", "< sed < -i sed -n p"),
          ("printf '%s' 'echo RM example' | bash", "printf '%s' 'echo rm example' | bash")]
if BASE_LIB:
    flat_p = [c for pair in PARITY for c in pair]
    here_p, base_p = verdicts(LIB, flat_p), verdicts(BASE_LIB, flat_p, strict=False)
    v = dict(zip(flat_p, here_p))
    b = dict(zip(flat_p, base_p))
    for up, low in PARITY:
        check(v[up] == v[low] == b[low] == 1, "parity over-block  " + up,
              "here %d (lowercase %d), main's lowercase %d" % (v[up], v[low], b[low]))

print("=== D. the regex fallback folds too ===")
for c in ("RM src/x", "Git clean -fd", "echo x | XARGS RM", "inﬆall a b"):
    check(cmdword._regex_fallback(c), "fallback blocks  " + c)
check(not cmdword._regex_fallback("find . -name -DELETE"), "fallback keeps options as written")
# The gate's own fallback, for an installation missing cmdword.py: a copy of hooks/ without it.
import os, shutil, tempfile
tmp = tempfile.mkdtemp()
try:
    shutil.copytree(os.path.join(ROOT, "hooks"), os.path.join(tmp, "hooks"),
                    ignore=shutil.ignore_patterns("__pycache__"))
    os.remove(os.path.join(tmp, "hooks", "gate-scripts", "lib", "cmdword.py"))
    GATE = os.path.join(tmp, "hooks", "gate-scripts", "pre-implementation-gate.sh")
    for c, want in (("RM src/x", "block"), ("inﬆall a src/x", "block"), ("ls src", "allow"),
                    ("find src -name -DELETE", "allow")):
        v = hook(c)
        check(v == want, "no cmdword.py: %s  %s" % (want, c), v)
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print("\n════ cmdword-casefold-1247: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
