#!/usr/bin/env bash
# #1494 -- the final whole-branch review in subagent-driven-development took its
# base from `git merge-base main HEAD`. With local main behind, a default branch
# with another name, a narrowed fetch refspec, a stacked branch or a base merged
# in later, that base is wrong and the review includes other people's commits.
# scripts/branch-base must return the right commit in each case.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
BB="$ROOT/skills/subagent-driven-development/scripts/branch-base"
SKILL="$ROOT/skills/subagent-driven-development/SKILL.md"
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok()  { echo "OK:   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
c()   { git -C "$1" commit -q --allow-empty -m "$2" && git -C "$1" rev-parse HEAD; }

# remote <dir> <default>: a bare remote with one commit on <default>, plus a pusher clone.
remote() {
  git init -q --bare -b "$2" "$1.git"
  git clone -q "$1.git" "$1.push" 2>/dev/null
  git -C "$1.push" checkout -q -b "$2"
  c "$1.push" root >/dev/null
  git -C "$1.push" push -q origin "$2"
  git clone -q "$1.git" "$1"
}
bb() { (cd "$1" && shift && "$BB" "$@" 2>/dev/null); }

[ -x "$BB" ] || { echo "FAIL: $BB missing or not executable"; exit 1; }

# 1. Default branch is trunk, local trunk is behind, branch made from origin/trunk.
remote "$T/a" trunk
up=$(c "$T/a.push" upstream-1); git -C "$T/a.push" push -q origin trunk
git -C "$T/a" fetch -q origin
git -C "$T/a" checkout -q -b feat origin/trunk
c "$T/a" feat-1 >/dev/null
eq "default branch named trunk, local trunk behind" "$(bb "$T/a")" "$up"
old=$(git -C "$T/a" merge-base trunk HEAD)
if [ "$old" != "$up" ]; then ok "the old local-branch merge-base is wrong here"; else bad "fixture does not reproduce the stale-local case"; fi
c "$T/a.push" upstream-2 >/dev/null; git -C "$T/a.push" push -q origin trunk
eq "remote moved on after the branch started" "$(bb "$T/a")" "$up"

# 2. Narrowed fetch refspec: origin/main never updates, the branch starts from a direct fetch.
remote "$T/b" main
git -C "$T/b" config remote.origin.fetch '+refs/heads/none:refs/remotes/origin/none'
start=$(c "$T/b.push" upstream-1); git -C "$T/b.push" push -q origin main
git -C "$T/b" fetch -q origin main
git -C "$T/b" checkout -q -b feat FETCH_HEAD
c "$T/b" feat-1 >/dev/null
if [ "$(git -C "$T/b" rev-parse origin/main)" != "$start" ]; then ok "origin/main stays old under the narrowed refspec"; else bad "fixture refspec did not narrow"; fi
eq "narrowed refspec uses the remote's real tip" "$(bb "$T/b")" "$start"
n=$(c "$T/b.push" upstream-2); git -C "$T/b.push" push -q origin main
if git -C "$T/b" cat-file -e "$n^{commit}" 2>/dev/null; then bad "fixture already has the new remote tip"; else ok "the new remote tip is not in the checkout yet"; fi
eq "narrowed refspec, remote moved on: the tip is fetched" "$(bb "$T/b")" "$start"
if git -C "$T/b" cat-file -e "$n^{commit}" 2>/dev/null; then ok "branch-base fetched the remote tip"; else bad "branch-base did not fetch the remote tip"; fi

# 3. Stacked branch: the base is the parent branch, named explicitly.
remote "$T/c" main
git -C "$T/c" checkout -q -b parent
p=$(c "$T/c" parent-1)
git -C "$T/c" checkout -q -b child
c "$T/c" child-1 >/dev/null
eq "stacked branch with its parent named" "$(bb "$T/c" parent)" "$p"

# 4. The base branch was merged into the branch later: the base moves to the merged commit.
remote "$T/d" main
git -C "$T/d" checkout -q -b feat origin/main
c "$T/d" feat-1 >/dev/null
m=$(c "$T/d.push" upstream-1); git -C "$T/d.push" push -q origin main
git -C "$T/d" fetch -q origin
git -C "$T/d" merge -q --no-edit origin/main
eq "base merged in later" "$(bb "$T/d")" "$m"
out=$(cd "$T/d" && "$BB" --head 2>&1); rc=$?
eq "--head without a value is a usage error" "$rc" "2"
out=$(cd "$T/d" && "$BB" --head no-such-rev 2>&1); rc=$?
eq "a bad --head exits 1 and names it" "$rc:${out##*no commit }" "1:no-such-rev"
eq "--head computes from the given tip" "$(bb "$T/d" --head HEAD^1)" "$(git -C "$T/d" merge-base origin/main~1 HEAD^1)"
eq "the review range then lists no upstream commit" "$(git -C "$T/d" log --format=%s "$m..HEAD" | grep -c upstream)" "0"

# 5. Unpushed commits on local main stay in the review: the PR against origin/main has them.
remote "$T/e" main
a=$(git -C "$T/e" rev-parse origin/main)
c "$T/e" unpushed >/dev/null
git -C "$T/e" checkout -q -b feat
c "$T/e" feat-1 >/dev/null
eq "unpushed local main commits are reviewed" "$(bb "$T/e")" "$a"
r=$(c "$T/e.push" upstream-1); git -C "$T/e.push" push -q origin main
git -C "$T/e" fetch -q origin
git -C "$T/e" merge -q --no-edit "$r"
eq "local main diverged from origin: the remote's copy decides" "$(bb "$T/e")" "$r"

# 5b. A tag named like the base branch is not a base.
remote "$T/g" main
git -C "$T/g" checkout -q -b feat origin/main
c "$T/g" feat-1 >/dev/null
git -C "$T/g" tag main HEAD
eq "a tag named main is ignored" "$(bb "$T/g")" "$(git -C "$T/g" rev-parse origin/main)"
eq "an explicit commit is accepted as the base" "$(bb "$T/g" --commit "$(git -C "$T/g" rev-parse origin/main)")" "$(git -C "$T/g" rev-parse origin/main)"

# 5c. The remote was rewound: its live tip decides, not the stale origin/main.
remote "$T/h" main
a=$(git -C "$T/h" rev-parse origin/main)
c "$T/h.push" upstream-1 >/dev/null; git -C "$T/h.push" push -q origin main
git -C "$T/h" fetch -q origin
git -C "$T/h" checkout -q -b feat origin/main
c "$T/h" feat-1 >/dev/null
git -C "$T/h.push" push -q -f origin "$a:refs/heads/main"
eq "rewound remote: commits it no longer has are reviewed" "$(bb "$T/h")" "$a"

# 5d. The remote's default branch changed after the clone: the live default decides.
remote "$T/k" main
git -C "$T/k.push" checkout -q -b trunk
t=$(c "$T/k.push" trunk-1); git -C "$T/k.push" push -q origin trunk
git -C "$T/k.git" symbolic-ref HEAD refs/heads/trunk
git -C "$T/k" fetch -q origin
git -C "$T/k" checkout -q -b feat origin/trunk
c "$T/k" feat-1 >/dev/null
eq "changed default branch is read from the remote" "$(bb "$T/k")" "$t"

# 5e. A remote branch whose name ends like the base is not the base.
remote "$T/m" main
git -C "$T/m.push" checkout -q --orphan decoy
git -C "$T/m.push" push -q origin "$(c "$T/m.push" decoy):refs/heads/archive/refs/heads/main"
git -C "$T/m" checkout -q -b feat origin/main
c "$T/m" feat-1 >/dev/null
eq "ls-remote tail matches are ignored" "$(bb "$T/m" main)" "$(git -C "$T/m" rev-parse origin/main)"

# 5f. The parent branch was deleted on the remote: the local parent decides, not origin/parent.
remote "$T/n" main
git -C "$T/n" checkout -q -b parent origin/main
c "$T/n" parent-1 >/dev/null
git -C "$T/n" push -q origin parent
git -C "$T/n" fetch -q origin
git -C "$T/n.push" push -q origin :parent
p2=$(c "$T/n" parent-2)
git -C "$T/n" checkout -q -b child
c "$T/n" child-1 >/dev/null
eq "parent deleted on the remote: the local parent is the base" "$(bb "$T/n" parent)" "$p2"

# 5g. A fork: origin is the fork, upstream gets the pull request. Commits the fork's main has
# that upstream lacks are part of the review.
remote "$T/u" main
git clone -q --bare "$T/u.git" "$T/u-fork.git"
git -C "$T/u" remote rename origin upstream
git -C "$T/u" remote add origin "$T/u-fork.git"
git -C "$T/u" fetch -q origin
git -C "$T/u" checkout -q -b feat origin/main
c "$T/u" fork-only >/dev/null
git -C "$T/u" push -q origin feat:main
c "$T/u" feat-1 >/dev/null
eq "fork: the base is upstream's main" "$(bb "$T/u")" "$(git -C "$T/u" rev-parse upstream/main)"

# 5g2. Fork, stacked: the parent exists only on origin (the fork); its unpushed local commits
# are part of the child's PR against origin/parent and stay in the review.
git -C "$T/u" checkout -q -b parent origin/main
pp=$(c "$T/u" parent-1)
git -C "$T/u" push -q origin parent
c "$T/u" parent-unpushed >/dev/null
git -C "$T/u" checkout -q -b child
c "$T/u" child-1 >/dev/null
eq "fork: a parent only on origin is found there" "$(bb "$T/u" parent)" "$pp"

# 5g2b. Upstream and origin both have parent, on different commits: refuse rather than guess.
git -C "$T/u.push" push -q origin "main:refs/heads/parent"
out=$(bb "$T/u" parent); rc=$?
eq "parent on both remotes, different commits, exits 1" "$rc:$out" "1:"
git -C "$T/u" push -q -f upstream "$pp:refs/heads/parent"
eq "parent on both remotes at the same commit is fine" "$(bb "$T/u" parent)" "$pp"

# 5g3. --commit needs no remote.
git init -q "$T/nr"; nr1=$(c "$T/nr" a); c "$T/nr" b >/dev/null
eq "--commit works without any remote" "$(bb "$T/nr" --commit "$nr1")" "$nr1"

# 5h. The remote answers but has no default branch: refuse rather than use stale refs.
remote "$T/q" main
git -C "$T/q.git" symbolic-ref HEAD refs/heads/gone
git -C "$T/q" checkout -q -b feat origin/main
c "$T/q" feat-1 >/dev/null
out=$(bb "$T/q"); rc=$?
eq "remote with no default branch exits 1" "$rc" "1"
eq "remote with no default branch prints no base" "$out" ""

# 5j. The fetch moves no ref, even with a refspec that maps onto local branches.
remote "$T/v" main
git -C "$T/v" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
git -C "$T/v" checkout -q -b feat origin/main
c "$T/v" feat-1 >/dev/null
git -C "$T/v" checkout -q main
keep=$(c "$T/v" unpushed-on-main)
git -C "$T/v" checkout -q feat
c "$T/v.push" upstream-1 >/dev/null; git -C "$T/v.push" push -q origin main
out=$(bb "$T/v"); rc=$?
eq "the protected fetch succeeds" "$rc" "0"
eq "local main with unpushed work is untouched" "$(git -C "$T/v" rev-parse refs/heads/main)" "$keep"

# 5k. An explicit full SHA is that commit, even if the remote has a branch with that name.
remote "$T/s" main
git -C "$T/s" checkout -q -b feat origin/main
f1=$(c "$T/s" feat-1)
c "$T/s" feat-2 >/dev/null
# The remote has a branch named after f1 that points at its root commit.
git -C "$T/s.push" push -q origin "main:refs/heads/$f1"
root_s=$(git -C "$T/s" rev-parse origin/main)
eq "--commit takes a full SHA" "$(bb "$T/s" --commit "$f1")" "$f1"
eq "a SHA given as a branch is the remote branch of that name" "$(bb "$T/s" "$f1")" "$root_s"
F1=$(printf '%s' "$f1" | tr 'a-f' 'A-F')
eq "--commit takes an uppercase SHA" "$(bb "$T/s" --commit "$F1")" "$f1"
git -C "$T/s" tag refs/heads/nobranch HEAD
out=$(bb "$T/s" nobranch); rc=$?
eq "a tag named refs/heads/<name> is not a local branch" "$rc:$out" "1:"
git -C "$T/s" tag v1.0 "$f1"
eq "--commit takes a tag" "$(bb "$T/s" --commit v1.0)" "$f1"
out=$(bb "$T/s" v1.0); rc=$?
eq "a tag given as a branch is refused" "$rc:$out" "1:"
eq "--commit takes a short SHA" "$(bb "$T/s" --commit "$(git -C "$T/s" rev-parse --short=12 "$f1")")" "$f1"
eq "--commit takes HEAD~1" "$(bb "$T/s" --commit HEAD~1)" "$f1"
out=$(bb "$T/s" HEAD~1); rc=$?
eq "HEAD~1 given as a branch is refused" "$rc:$out" "1:"

# 5l. A local replace ref does not change the ancestry the base is computed from.
remote "$T/y" main
git -C "$T/y" checkout -q -b feat origin/main
y1=$(c "$T/y" feat-1)
c "$T/y" feat-2 >/dev/null
git -C "$T/y" replace --graft "$y1"
git -C "$T/y" merge-base origin/main HEAD >/dev/null 2>&1; mrc=$?
eq "the replace fixture cuts the history for plain git (merge-base finds none)" "$mrc" "1"
eq "refs/replace is ignored" "$(bb "$T/y")" "$(git -C "$T/y" rev-parse origin/main)"

# 5l2. A legacy info/grafts file does not change the ancestry either.
git -C "$T/y" replace -d "$y1" >/dev/null
gf=$(git -C "$T/y" rev-parse --path-format=absolute --git-path info/grafts)
mkdir -p "$(dirname "$gf")" && printf '%s\n' "$y1" > "$gf"
GIT_GRAFT_FILE="$gf" git -C "$T/y" merge-base origin/main HEAD >/dev/null 2>&1; mrc=$?
if [ -s "$gf" ] && [ "$mrc" = 1 ]; then ok "the grafts fixture cuts the history for plain git"
else bad "the grafts fixture has no effect (merge-base rc $mrc)"; fi
eq "info/grafts is ignored" "$(bb "$T/y")" "$(git -C "$T/y" rev-parse origin/main)"

# 5m. A remote HEAD that points at a tag is no default branch.
remote "$T/z" main
git -C "$T/z.push" tag rel; git -C "$T/z.push" push -q origin rel
git -C "$T/z.git" symbolic-ref HEAD refs/tags/rel
git -C "$T/z" fetch -q origin
git -C "$T/z" checkout -q -b feat origin/main
c "$T/z" feat-1 >/dev/null
out=$(bb "$T/z"); rc=$?
eq "a tag as the remote HEAD exits 1" "$rc:$out" "1:"

# 5n. A local branch whose commit is missing, or whose ref is malformed, fails; a tag is not used instead.
remote "$T/bb" main
git -C "$T/bb" checkout -q -b feat origin/main
c "$T/bb" feat-1 >/dev/null
git -C "$T/bb" tag broken
printf '%s\n' 1111111111111111111111111111111111111111 > "$T/bb/.git/refs/heads/broken"
out=$(bb "$T/bb" broken); rc=$?
eq "a broken local branch exits 1" "$rc:$out" "1:"
printf 'not-an-oid\n' > "$T/bb/.git/refs/heads/broken"
out=$(bb "$T/bb" broken); rc=$?
eq "a malformed local branch ref exits 1" "$rc:$out" "1:"

# 5o. A remote branch whose name git allows but --branch rejects (-parent) is still a branch.
git -C "$T/bb.push" push -q origin "HEAD:refs/heads/-parent"
eq "a remote branch named -parent is found" "$(bb "$T/bb" -parent)" "$(git -C "$T/bb" rev-parse origin/main)"

# 5p. A dash-led value is never an option to rev-parse.
out=$(bb "$T/bb" --commit --show-toplevel); rc=$?
eq "--show-toplevel is not run as an option" "$rc:$out" "1:"

# 5q. Empty values are usage errors, never a silent default; -- names a dash-led branch.
for args in '--commit|' '|' '--head||main'; do
  IFS='|' read -r -a av <<<"$args|"
  out=$(bb "$T/bb" "${av[@]}"); rc=$?
  eq "empty value ($args) is a usage error" "$rc:$out" "2:"
done
git -C "$T/bb.push" push -q origin "HEAD:refs/heads/--commit"
eq "-- --commit names a branch called --commit" "$(bb "$T/bb" -- --commit)" "$(git -C "$T/bb" rev-parse origin/main)"

# 6. Remote unreachable: refuse rather than guess from cached refs.
remote "$T/f" main
git -C "$T/f" checkout -q -b feat origin/main
c "$T/f" feat-1 >/dev/null
git -C "$T/f" remote set-url origin "$T/missing.git"
out=$(bb "$T/f"); rc=$?
eq "unreachable remote exits 1" "$rc" "1"
eq "unreachable remote prints no base" "$out" ""

# 6b. No upstream or origin remote: refuse, never treat a directory named origin as the remote.
git init -q "$T/w"; c "$T/w" root >/dev/null
if git clone -q --bare "$T/w" "$T/w/origin" 2>/dev/null && git -C "$T/w/origin" rev-parse --verify -q HEAD >/dev/null; then
  ok "decoy repository named origin exists"
else bad "could not create the decoy origin repository"; fi
out=$(bb "$T/w"); rc=$?
eq "no configured remote exits 1" "$rc:$out" "1:"

# 6c. A shallow checkout is refused rather than given a merge-base from cut-off history.
remote "$T/x" main
git clone -q --depth 1 "file://$T/x.git" "$T/x.shallow" 2>/dev/null
if [ "$(git -C "$T/x.shallow" rev-parse --is-shallow-repository)" = true ]; then ok "shallow fixture is shallow"; else bad "shallow fixture is not shallow"; fi
out=$(bb "$T/x.shallow"); rc=$?
eq "a shallow checkout exits 1" "$rc:$out" "1:"

# 7. The skill sends the final review through the script, not `git merge-base main HEAD`.
if grep -qF 'scripts/branch-base' "$SKILL"; then ok "SKILL.md names scripts/branch-base"; else bad "SKILL.md does not name scripts/branch-base"; fi
if grep -qF 'git merge-base main HEAD' "$SKILL"; then bad "SKILL.md still says git merge-base main HEAD"; else ok "SKILL.md no longer says git merge-base main HEAD"; fi

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
