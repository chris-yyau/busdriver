#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1419 -- two command spellings slipped past the gates, one word
# position each:
#   - `gh pr -R o/r merge 3`: gh takes -R/--repo after `pr`, but the merge reader wanted the
#     subcommand straight after `pr`;
#   - `(git commit)`: the last word keeps the `)` that ends the subshell, so it read `commit)`.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
REPO="$TMP/repo"
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir"; exit 1; }
g=(git -C "$REPO" -c user.email=t@t -c user.name=t)
if ! { git init -q -b main "$REPO" && "${g[@]}" commit -q --allow-empty -m init \
        && "${g[@]}" checkout -q -b feature && "${g[@]}" commit -q --allow-empty -m ahead \
        && "${g[@]}" checkout -q main; }; then
    echo "  FAIL  fixture repository"; exit 1
fi

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import importlib, json, subprocess, sys, time
ROOT, LIB, REPO = sys.argv[1:4]
sys.path.insert(0, LIB)
import gitcmd_detect as g
PASS = FAIL = 0


def check(cond, label, why=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print("  ok    " + label)
    else:
        FAIL += 1
        print("  FAIL  %s :: %s" % (label, why))


def hook(script, cmd):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, script)], input=p, cwd=REPO,
                       capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        return "error: exit %d" % r.returncode
    try:      # an allow says nothing; anything but a block decision is no verdict
        return json.loads(r.stdout)["decision"] if r.stdout.strip() else "allow"
    except (ValueError, KeyError, TypeError):
        return "error: " + r.stdout[:200]


def commit(c):
    return g.git_commit(c, with_untrusted_cd=True)

print("=== A. the gh merge reader finds the subcommand past flags after pr ===")
for c, n in (("gh pr -R o/r merge 3", "3"), ("gh pr --repo o/r merge 4", "4"), ("gh pr --repo=o/r merge 5", "5"),
             ("gh -R o/r pr -R o/r merge 6", "6"), ("(gh pr merge 7)", ""), ("gh pr merge '7)'", ""), ("(gh pr merge) >log", ""), ("(gh pr merge)", ""),
             ("gh pr merge 8", "8"), ("gh -R o/r pr merge 9", "9"), ("gh pr -Ro/r merge 10", "10"),
             ("gh --repo=o/r pr --repo=o/r merge 11", "11"), ("gh pr -R o/r merge --subject 12 13", "13")):
    got = g.gh_pr(c, "merge")
    check(got[0] is True and got[2] == n, "merge  %r" % c, got)
for a in ("", "-R o/r ", "--repo o/r ", "--repo=o/r ", "-Ro/r "):     # every placement, bare and in a subshell
    for b in ("", "-R o/r ", "--repo=o/r "):
        for c in ("gh %spr %smerge 5" % (a, b), "(gh %spr %smerge 5)" % (a, b), "(cd x && gh %spr %smerge 5)" % (a, b)):
            got = g.gh_pr(c, "merge")
            want = "" if c.startswith("(") else "5"      # `5)` is no number: the gate asks for one
            check(got[0] is True and got[2] == want, "merge %r  %r" % (want, c), got)
            check(g.gh_pr_repo_override(c, "merge") is bool(a or b), "override %s  %r" % (bool(a or b), c))
for c in ("gh pr -R o/r merge 3", "gh pr --repo o/r merge 4", "gh pr -Ro/r merge 5", "gh pr --repo=o/r merge 6"):
    check(g.gh_pr_repo_override(c, "merge") is True, "repo override  %r" % c)
    check(g.gh_pr_count(c, "merge") == 1, "one merge  %r" % c)
for c in ("gh pr view 3", "gh pr -R o/r view merge", "gh pr -R o/r view 3", "echo pr merge", "gh pr list merge",
          "gh pr --repo=o/r view merge", "gh pr -Ro/r view merge", "gh --repo=o/r pr view merge"):
    check(g.gh_pr(c, "merge")[0] is False, "no merge  %r" % c, g.gh_pr(c, "merge"))
for c in ("gh -R pr pr merge 3 -R o/r", "gh --repo pr pr merge 3 --repo o/r", "gh -R pr pr -R o/r merge 3",
          "gh -R pr --repo o/r pr merge 3", "gh pr --foo merge view 3"):   # a repository named `pr`; an unknown flag either way
    check(g.gh_pr(c, "merge")[:3:2] == (True, "3"), "merge 3  %r" % c, g.gh_pr(c, "merge"))
for c in ("gh -R pr pr view merge", "gh pr -R merge view 3 -R o/r", "gh pr --repo merge view 3", "gh pr 'merge)' 3"):
    check(g.gh_pr(c, "merge")[0] is False, "no merge  %r" % c, g.gh_pr(c, "merge"))

print("=== B. the git reader drops the ) that ends a subshell ===")
for c in ("(git commit)", "(cd x && git commit)", "(git -C /r commit)", "(git commit -m x)"):
    check(commit(c)[0] is True, "commit  %r" % c, commit(c))
# `(git 'commit)')`: its raw spelling does not line up with its words, so it fails closed
for c in ("(git 'commit)')", "( git commit )", "( (git commit) )", "(git commit) && true", "x=$(git commit)", "(git commit) >log",
          "(git commit) 2>&1 | cat"):
    check(commit(c)[0] is True, "commit  %r" % c, commit(c))
for c in ("git status)", "(git status)", "echo commit)", "(git log commit)", "git 'commit)'", 'git "commit)"',
          "git commit\\)", "git co'mmit)'", "git 'commit)' >log"):
    check(commit(c)[0] is False, "no commit  %r" % c, commit(c))
for c, kind in (("(git pull)", "pull"), ("(git merge t)", "merge")):
    check((g.git_ref_op(c, True) or ("",))[0] == kind, "ref op %s  %r" % (kind, c), g.git_ref_op(c, True))
for c, want in (("(git co)", ["co"]), ("(git status)", []), ("git 'status)'", []), ("(cd x && git co t)", ["co"])):
    got = g.git_ref_op(c, True)[6]     # git refuses `)` in an alias name, so it never names one
    check(got == want, "alias candidates %r  %r" % (want, c), got)
# A raw spelling is trusted only when it lexes to the word itself; otherwise the `)` goes.
for word, raw, want in (("commit)", "'other)'", "commit"), ("commit)", None, "commit"), ("commit)", "'commit)'", "commit)"),
                        ("commit)", "commit\\)", "commit)"), ("commit)", "commit)", "commit"), ("merge))", '"merge)")', "merge)")):
    check(g._unparen(word, raw) == want, "_unparen(%r, %r) == %r" % (word, raw, want), g._unparen(word, raw))
for c in ("git 'merge)' t", "git 'pull)'", "git 'merge)' >log"):     # a quoted `)` names another program, git-merge)
    check((g.git_ref_op(c, True) or ("",))[0] == "", "no ref op  %r" % c, g.git_ref_op(c, True))

print("=== D. a long run of ) stays fast ===")
for c in ("(" * 2000 + "git commit" + ")" * 2000, "git commit " + ") " * 20000, "x=$(git commit" + ")" * 50000):
    t0 = time.time()
    got = commit(c)[0]
    check(got is True and time.time() - t0 < 2, "commit, in %.2fs  %r" % (time.time() - t0, c[:30]), got)

print("=== C. the gates block what main let through ===")
for gate, c in (("pre-commit-gate.sh", "(git commit)"), ("pre-commit-gate.sh", "(cd . && git commit)"),
                ("pre-merge-gate.sh", "gh pr -R o/r merge 3"), ("pre-merge-gate.sh", "(gh pr merge)")):
    got = hook(gate, c)
    check(got == "block", "%s blocks  %r" % (gate, c), got)
subprocess.run(["git", "-C", REPO, "config", "alias.co", "merge"], check=True)
got = hook("ref-ff-gate.sh", "(git co feature)")
check(got == "block", "ref-ff-gate.sh blocks an aliased merge  '(git co feature)'", got)
for gate in ("pre-commit-gate.sh", "pre-merge-gate.sh", "ref-ff-gate.sh"):
    got = hook(gate, "(git status)")
    check(got == "allow", "%s allows  (git status)" % gate, got)

print("════ gate-subcommand-position-1419: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
