#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression tests for #1284 -- the commit, PR-create and PR-merge gates matched their
# git/gh command word case-sensitively, but macOS APFS runs GIT and GH as git and gh.
# #1196 and #1247 folded the marker check and the file-mod classifier; these gates kept
# a case-sensitive fast pre-filter and detector. The contract, as in #1247:
#   - a re-cased git/gh gets the verdict its lowercase spelling gets (sections A, B);
#   - the pre-commit exemptions stay exact, so a re-cased spelling keeps the block (B);
#   - subcommands stay exact: git and gh match them case-sensitively (section C);
#   - a lowercase command with uppercase text elsewhere reads as before (section D).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/hooks/gate-scripts/lib"
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1

REPO=""
trap 'rm -rf ${REPO:+"$REPO"}' EXIT
REPO="$(mktemp -d)" || REPO=""
[[ -n "$REPO" && -d "$REPO" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
git -C "$REPO" init -q || { echo "  FAIL  git init"; exit 1; }
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
    || { echo "  FAIL  initial commit"; exit 1; }
mkdir -p "$REPO/.claude" || { echo "  FAIL  mkdir .claude"; exit 1; }

python3 -I - "$ROOT" "$LIB" "$REPO" <<'EOF'
import json, shlex, subprocess, sys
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


def spellings(cmd, word):
    # The re-cased spellings of the command word `word` at the start of `cmd`.
    rest = cmd[len(word):]
    return [s + rest for s in (word.upper(), word.title(), "/usr/bin/" + word.upper())]


print("=== A. detectors: a re-cased git/gh reads as the lowercase one ===")
SHAPES = {
    "git": ["git commit -m x", "git -C /r commit --amend -m x", "git commit -m x -- f"],
    "gh": ["gh pr merge 1 --squash", "gh pr create --fill", "gh pr merge 2 -R o/r",
           "gh pr merge 3 --auto"],
}
LAUNCHERS = ["", "sudo -n ", "env A=1 ", "command ", "timeout 5 ", "X=1 "]
for word, cmds in SHAPES.items():
    for base in cmds:
        for pre in LAUNCHERS:
            low = pre + base
            # The lowercase oracle must itself detect, or two misses compare equal.
            if word == "git":
                check(g.git_commit(low)[0], "oracle detects  " + low, g.git_commit(low))
            else:
                sub = base.split()[2]
                check(g.gh_pr(low, sub)[0] and (g.gh_pr_repo_override(low, sub) or "-R" not in base)
                      and (g.gh_pr_auto_merge(low, sub) or "--auto" not in base),
                      "oracle detects  " + low)
            for v in spellings(base, word):
                v = pre + v
                if word == "git":
                    check(g.git_commit(v, True) == g.git_commit(low, True), "git_commit  " + v,
                          (g.git_commit(v, True), g.git_commit(low, True)))
                else:
                    for sub in ("merge", "create"):
                        got = (g.gh_pr(v, sub, True), g.gh_pr_count(v, sub),
                               g.gh_pr_repo_override(v, sub), g.gh_pr_auto_merge(v, sub))
                        want = (g.gh_pr(low, sub, True), g.gh_pr_count(low, sub),
                                g.gh_pr_repo_override(low, sub), g.gh_pr_auto_merge(low, sub))
                        check(got == want, "gh_pr %-6s %s" % (sub, v), (got, want))
# Inside a substitution and an interpreter payload too.
for low, v in (("echo $(git commit -m x)", "echo $(GIT commit -m x)"),
               ("bash -c 'git commit -m x'", "bash -c 'Git commit -m x'")):
    check(g.git_commit(v) == g.git_commit(low) and g.git_commit(low)[0], "git_commit  " + v,
          (g.git_commit(v), g.git_commit(low)))
# A lockfile operand spelled like the executable (#641) is skipped in the folded walk too.
for low, v in (("flock git git commit -m x", "flock git GIT commit -m x"),
               ('g"i"t commit -m x', 'G"I"T commit -m x'),
               ("X=$(printf git commit -- f) git commit --amend -m x",
                "X=$(printf git commit -- f) GIT commit --amend -m x"),
               ("flock git git commit -m x", "flock GIT GIT commit -m x")):
    check(g.git_commit(v) == g.git_commit(low) and g.git_commit(low)[0], "git_commit  " + v,
          (g.git_commit(v), g.git_commit(low)))
for low, v in (("echo $(gh pr merge 1)", "echo $(GH pr merge 1)"),
               ("flock gh gh pr merge 1", "flock gh GH pr merge 1"),
               ("flock gh gh pr merge 1", "flock GH GH pr merge 1"),
               ("g'h' pr merge 1", "G'H' pr merge 1")):
    check(g.gh_pr(v, "merge") == g.gh_pr(low, "merge") and g.gh_pr(low, "merge")[0],
          "gh_pr merge  " + v, (g.gh_pr(v, "merge"), g.gh_pr(low, "merge")))

print("=== B. gates: a re-cased command gets the lowercase verdict ===")


def decision(gate, cmd):
    p = json.dumps({"tool_name": "Bash", "cwd": REPO, "tool_input": {"command": cmd}})
    try:
        r = subprocess.run(["bash", "%s/hooks/gate-scripts/%s" % (ROOT, gate)], input=p,
                           cwd=REPO, capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return "error:timeout"
    if r.returncode != 0:
        return "error:exit %d" % r.returncode
    out = r.stdout.strip()
    if not out:
        return "allow"
    try:
        d = json.JSONDecoder().raw_decode(out)[0]
    except ValueError:
        return "error:unparsed"
    # The first clause of the reason tells WHICH block fired (a missing review, a
    # combined review-and-commit call, ...), so parity covers it, not just the verdict.
    return "%s: %s" % (d.get("decision") or "allow", (d.get("reason") or "").split(".")[0])


# The baseline is the gate's own missing-review block, not a precautionary one.
for gate, low, word, why in (
        ("pre-commit-gate.sh", "git commit -m x", "git", "Code review required before committing"),
        ("pre-pr-gate.sh", "gh pr create --fill", "gh", "Code review required before creating a PR"),
        ("pre-merge-gate.sh", "gh pr merge 1 --squash", "gh",
         "Pre-merge gate: pr-grind has not declared this PR clean")):
    want = decision(gate, low)
    check(want.startswith("block: " + why), "%s blocks  %s" % (gate, low), want)
    for v in spellings(low, word) + ["sudo -n " + low.replace(word, word.upper(), 1)]:
        got = decision(gate, v)
        check(got == want, "%s  %s" % (gate, v), "%s, lowercase %s" % (got, want))

# The pre-commit gate's exemptions stay exact: GIT is not trusted to be git there, so
# a re-cased message-only amend, a quoted-heredoc message and a message naming
# run-review-loop.sh all keep the block (an over-block, never a pass).
# The amend rows: lowercase is exempt, a re-cased spelling gets the missing-review block.
for low in ("git commit --amend --no-edit", "git commit --amend -m x"):
    check(decision("pre-commit-gate.sh", low) == "allow", "exempt  " + low)
    for v in spellings(low, "git"):
        got = decision("pre-commit-gate.sh", v)
        check(got.startswith("block: Code review required"), "exempt-exact  " + v, got)
# The run-review-loop.sh rows: the scan does not stop at GIT, so it sees the name.
for low in ("git commit -m run-review-loop.sh",
            "git commit -F - <<'EOF'\nrun-review-loop.sh\nEOF"):
    for v in spellings(low, "git"):
        got = decision("pre-commit-gate.sh", v)
        check("runs git commit AND run-review-loop" in got, "exempt-exact  " + v, got)

print("=== C. subcommands stay exact ===")
for c in ("git COMMIT -m x", "git Commit -m x", "GIT COMMIT -m x"):
    check(not g.git_commit(c)[0], "not a commit  " + c, g.git_commit(c))
for c in ("gh PR merge 1", "GH pr MERGE 1", "gh pr Create"):
    check(not g.gh_pr(c, "merge")[0] and not g.gh_pr(c, "create")[0], "not a gh pr  " + c)

print("=== D. lowercase commands with uppercase text read as before ===")
for c, sub in (('gh pr merge 1 --subject "Fix GH pr merge 2"', "merge"),
               ('gh pr create --title "GH pr create"', "create")):
    check(g.gh_pr_count(c, sub) == 1, "one invocation  " + c, g.gh_pr_count(c, sub))
check(g.git_commit('git commit -m "GIT commit"')[0], "a commit  git commit -m \"GIT commit\"")
# Only a re-cased git/gh costs a second walk, not any uppercase text.
for seg, name, want in (("git status FOO", "git", 1), ("GH_TOKEN=x ls", "git", 1),
                        ("GIT status", "git", 2), ("gh pr view X", "gh", 1),
                        ('G"I"T commit', "git", 2)):
    check(len(g._case_readings(seg, name)) == want, "readings %d  %s" % (want, seg))

print("=== E. the exact and folded first matches never pick a target on their own ===")
# PR #1295 review. main reads only the lowercase word; the lowercase spelling reads the
# first match. When the two readings' first matches differ the scope is unresolvable, so
# the gates block instead of checking either repo.
# The #1247 interpreter reading keeps main's exact successor, so it adds no payload main
# does not. A re-cased lockfile/interpreter pair, as in `flock EVAL BASH -c`, reads as
# its lowercase spelling through an added reading (#1306), the first commit's amend flag included.
for c, want in (("timeout 5 BASH EVAL -c 'git commit -m x'", (True, '', False, '')),
                ("flock EVAL BASH -c 'git commit -m x'; bash -c 'git commit --amend -m y'",
                 (True, '', False, ''))):
    check(g.git_commit(c, True) == want, "main reading  " + c, g.git_commit(c, True))
for c in ("GIT -C /tmp/nr commit; git -C /repo commit", "GIT -C /a commit || git -C /b commit",
          "GIT -C /tmp/nr commit; bash -c 'git -C /repo commit'"):
    got = g.git_commit(c, with_untrusted_cd=True)
    check(got[0] and got[3] == g._TORN_SCOPE, "unresolvable  " + c, got)
    # The 3-tuple (non-gating) callers keep main's target, not '' (the session cwd).
    low = g.git_commit(c)
    check(low[1] == g._git_commit_reading(g._all_chunks(c), False)[1],
          "main target kept  " + c, low)
check(g.git_commit("GIT -C /tmp/nr commit; git -C /repo commit")[1] == "/repo",
      "torn 3-tuple target is main's /repo", g.git_commit("GIT -C /tmp/nr commit; git -C /repo commit"))
c = "GIT -C /a commit --amend; git -C /a commit"
got = g.git_commit(c, with_untrusted_cd=True)
check(got[2] and got[3] == g._TORN_SCOPE, "amend kept  " + c, got)
for c in ("cd /tmp/nr && GH pr create; cd /repo && gh pr create",
          "cd /a && GH pr create || cd /b && gh pr create"):
    got = g.gh_pr(c, "create", with_untrusted_cd=True)
    check(got[0] and got[3] == g._TORN_SCOPE, "unresolvable  " + c, got)
    check(got[1] == g._gh_reading(g._all_chunks(c), "create", False)[1] != '',
          "main target kept  " + c, got)
# A lowercase first match reads as the lowercase spelling does: two scopes are
# unresolvable in either spelling (#1305).
for c in ("git -C /a commit; GIT -C /b commit", "git -C /a commit; GIT -C /a commit --amend"):
    check(g.git_commit(c, True) == g.git_commit(c.replace("GIT", "git"), True),
          "lowercase spelling  " + c, g.git_commit(c, True))
c = "cd /a && gh pr create; cd /b && GH pr create"
check(g.gh_pr(c, "create", True) == g.gh_pr(c.replace("GH", "gh"), "create", True),
      "lowercase spelling  " + c, g.gh_pr(c, "create", True))
# Uppercase TEXT is not a re-cased command word: main's reading, no extra block.
c = "git -C /a commit -m GIT; git -C /a commit"
check(g.git_commit(c, with_untrusted_cd=True) == (True, '/a', False, ''), "text only  " + c,
      g.git_commit(c, with_untrusted_cd=True))
c = "echo GH; cd /a && gh pr create; cd /a && gh pr create"
check(g.gh_pr(c, "create") == (True, '/a', ''), "text only  " + c, g.gh_pr(c, "create"))
# Both readings agree: no extra block.
for c, want in (("git -C /a commit; GIT -C /a commit", (True, '/a', False, '')),
                ("GIT -C /a commit", (True, '/a', False, ''))):
    check(g.git_commit(c, with_untrusted_cd=True) == want, "agree  " + c,
          g.git_commit(c, with_untrusted_cd=True))
# The gates refuse the unresolvable scope, not just the missing review.
Q = shlex.quote(REPO)
for gate, c in (("pre-commit-gate.sh", "GIT -C %s commit -m x; git -C /tmp commit -m x" % Q),
                ("pre-pr-gate.sh", "cd %s && GH pr create --fill; cd /tmp && gh pr create" % Q)):
    got = decision(gate, c)
    check(got.startswith("block: ") and got.endswith(
        "gate: the command's cd target cannot be resolved statically"), "%s  %s" % (gate, c), got)
# Every-segment readers keep the folded segment: the multi-merge guard counts both,
# whatever PR numbers or -R repositories they name.
for c in ("gh pr merge 1; GH pr merge 2", "gh pr merge 1 -R o/a; GH pr merge 1 -R o/b"):
    check(g.gh_pr_count(c, "merge") == 2, "counts both  " + c, g.gh_pr_count(c, "merge"))
    got = decision("pre-merge-gate.sh", c)
    check(got.startswith("block: Pre-merge gate: command chains 2 `gh pr merge` invocations"),
          "pre-merge-gate.sh  " + c, got)

print()
print("════ gate-cmdword-fold-1284: %d passed, %d failed ════" % (PASS, FAIL))
sys.exit(1 if FAIL else 0)
EOF
