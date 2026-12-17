#!/usr/bin/env bash
# #1365 / ADR 0067: in a merge of origin's default branch, commit-mode litmus reviews what git did
# not merge by itself, and falls back to the whole merge whenever it cannot prove that is safe.
#
# Usage: bash tests/test-litmus-merge-review-1365.sh
# Exit: 0 if all pass, 1 if any fail.
set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.."
ROOT=$(pwd)
HELPER="$ROOT/skills/litmus/scripts/lib/merge_review_base.py"
LOOP="$ROOT/skills/litmus/scripts"
unset BUSDRIVER_STATE_DIR GIT_SSH_COMMAND GIT_SSH

if [[ "$(git merge-tree -h 2>&1 || true)" != *--write-tree* ]]; then
    echo "SKIP: this git has no merge-tree --write-tree (needs 2.38)"
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0 FAIL=0 N=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        %s\n' "$1" "${2:-}"; }
NV='--''no-verify'
save() { git add -A && git commit -qm "$1" "$NV"; }

# A bare origin and a clone on branch feat, with a conflict in "shared" and a landed change in
# "mainonly". $1 and $2 are extra commands for main's and feat's commit, $3 for the base commit.
mk() {
    N=$((N + 1)); local d="$TMP/$N"
    mkdir "$d"; git init -q --bare -b main "$d/origin.git"
    git init -q -b main "$d/w"; cd "$d/w"
    git config user.email t@t; git config user.name t; git config commit.gpgsign false
    git remote add origin "$d/origin.git"
    printf 'a\nb\nc\n' > shared; echo x > mainonly; echo y > ours; eval "${3:-:}"
    save base; git branch feat
    printf 'a\nMAIN_FIX\nc\n' > shared; echo LANDED_ONLY >> mainonly; eval "${1:-:}"
    save main; git push -q origin main
    git checkout -q feat
    printf 'a\nFEAT_CHECK\nc\n' > shared; echo feat >> ours; eval "${2:-:}"
    save feat
}
merge_main() { git merge --no-commit --no-ff "${1:-main}" >/dev/null 2>&1 || true; }
resolve()    { printf 'a\nFEAT_CHECK\nMAIN_FIX\nc\n' > shared; git add -A; }
ask()        { python3 -I -B "$HELPER" "$(git rev-parse HEAD)" .claude "$@"; }
narrowed() { # <name> [extended regex the shown diff must match]
    local a t; a=$(ask)
    case "$a" in NARROWED\ *) ;; *) bad "$1" "$a"; return 0 ;; esac
    t=$(git diff --cached "$(echo "$a" | cut -d' ' -f2)")
    if grep -q LANDED_ONLY <<<"$t" && [ "${3:-}" != landed ]; then bad "$1" "main's own change is shown"
    elif ! grep -Eq "${2:-.}" <<<"$t"; then bad "$1" "not shown: $2"
    else ok "$1"; fi
}
full() { # <name> <fixed text the reason must hold> [helper args]
    local a; a=$(ask "${@:3}")
    case "$a" in "FULL "*"$2"*) ok "$1" ;; *) bad "$1" "$a" ;; esac
}

echo "== narrowed"
mk; merge_main; resolve
narrowed "a resolved conflict, with both sides" '^-MAIN_FIX|^ MAIN_FIX'
[ "$(git ls-files -s | wc -l | tr -d ' ')" = 3 ] && [ ! -e .git/FETCH_HEAD ] && ok "nothing else is written" || bad "nothing else is written"
if python3 -c 'import json,sys
r=json.loads(open(".claude/bypass-log.jsonl").read())
sys.exit(not (r["event"]=="merge-review-narrowed" and r["branch"]=="feat" and r["default_branch"]=="main"
              and r["head"]==sys.argv[1] and r["merged_commit"]==r["remote_tip"]==sys.argv[2]))' \
    "$(git rev-parse HEAD)" "$(git rev-parse main)"; then ok "the audit line names the commits"; else bad "the audit line names the commits"; fi

mk; merge_main; git checkout -q main -- shared; git add -A
narrowed "main's version taken: the branch's dropped change shows" '^-FEAT_CHECK'
mk; merge_main; printf 'a\nFEAT_CHECK\nc\n' > shared; git add -A
narrowed "the branch's version taken: main's dropped change shows" '^-MAIN_FIX'
mk; merge_main; resolve; git checkout -q HEAD -- mainonly
narrowed "main's clean change dropped by hand shows" '^-LANDED_ONLY' landed
mk; merge_main; resolve; echo evil > extra; git add -A
narrowed "a file added by hand shows" '^\+evil'
mk "printf '1\nM1\n3\n4\n5\n6\n7\n8\n9\n10\n11\nM2\n13\n' > two" "printf '1\nF1\n3\n4\n5\n6\n7\n8\n9\n10\n11\nF2\n13\n' > two" "seq 1 13 > two"
merge_main; resolve
python3 - <<'PY'
s = open("two").read(); i = s.index("<<<<<<<"); j = s.index("\n", s.index(">>>>>>>")) + 1
open("two", "w").write(s[:i] + "BOTH1\n" + s[j:])
PY
git add -A
full "one of two conflicts left in a file" "a line of only '='"
mk; git worktree add -q ../lw -b feat2 feat; cd ../lw; merge_main; resolve
narrowed "a linked worktree" '^ FEAT_CHECK'
mk; merge_main; resolve; mkdir .claude; echo release > .claude/ref-ff-protected.local
printf '.claude/\n' >> .git/info/exclude
narrowed "a declaration file that names another branch"
mk; merge_main; resolve
git clone -q ../origin.git ../other 2>/dev/null
( cd ../other; git config user.email t@t; git config user.name t; echo later > later; save later; git push -q origin main )
tip=$(git -C ../other rev-parse HEAD); refs=$(git for-each-ref)
narrowed "an ancestor of a tip that has to be fetched"
if git cat-file -e "$tip" && [ "$refs" = "$(git for-each-ref)" ] && [ ! -e .git/FETCH_HEAD ]; then
    ok "the fetch writes no ref and no FETCH_HEAD"; else bad "the fetch writes no ref and no FETCH_HEAD"; fi
mk; git push -q origin main:refs/heads/HEAD; merge_main; resolve
narrowed "a remote that also has a branch named HEAD"

echo "== full"
mk; git merge --no-ff --no-commit -s ours main feat~1 >/dev/null 2>&1 || true
git rev-parse main feat > .git/MERGE_HEAD
full "an octopus merge" "exactly one commit"
mk; merge_main; resolve; mv .git/MERGE_HEAD .git/real; ln -s real .git/MERGE_HEAD
full "a symlinked MERGE_HEAD" "not a readable regular file"
local_only() { mk; git checkout -q main; echo LOCAL > local; save local; git checkout -q feat; merge_main; resolve; }
local_only; full "a commit origin does not have" "not on origin's default branch"
git update-ref refs/remotes/origin/main main
full "a forged local origin/main" "not on origin's default branch"
# Rewritten locally, origin's tip names the merged commit as a parent.
side() { mk; git checkout -q -b side feat~1; echo LOCAL > local; save side; git checkout -q feat; merge_main main; resolve
    git rev-parse side > .git/MERGE_HEAD; printf 'a\nFEAT_CHECK\nc\nX\n' > shared; git add -A; }
side; mkdir -p .git/info; git rev-parse main feat~1 side | tr '\n' ' ' > .git/info/grafts
git merge-base --is-ancestor side main || bad "the graft fixture" "has no effect"
full "a grafted history" "not on origin's default branch"
side; git replace --graft main feat~1 side
git merge-base --is-ancestor side main || bad "the replacement fixture" "has no effect"
full "a replacement ref" "not on origin's default branch"
mk; merge_main; resolve; git remote set-url origin "$TMP/gone.git"
full "an unreachable remote" "ls-remote failed"
git remote remove origin; git clone -q --bare ../origin.git origin; echo origin >> .git/info/exclude
full "no origin remote, but a repository directory of that name" "no remote named origin"
mk; merge_main; resolve; git -C ../origin.git update-ref --no-deref HEAD main
full "a remote whose HEAD names no branch" "does not name a default branch"
mk; merge_main; resolve; git remote set-url origin ssh://host.invalid/x
sed 's/^DEADLINE_S = 30$/DEADLINE_S = 3/' "$HELPER" > "$TMP/short.py"
printf '#!/bin/sh\necho $$ > "%s/sshpid"\nexec sleep 60\n' "$TMP" > "$TMP/ssh"; chmod +x "$TMP/ssh"
t0=$SECONDS
a=$(GIT_SSH_COMMAND="$TMP/ssh" python3 -I -B "$TMP/short.py" "$(git rev-parse HEAD)" .claude)
if [ $((SECONDS - t0)) -lt 20 ] && grep -q '^FULL git ls-remote ran past' <<<"$a"; then ok "a stalled remote"; else bad "a stalled remote" "$a"; fi
sleep 1
if [ -s "$TMP/sshpid" ] && ! kill -0 "$(cat "$TMP/sshpid")" 2>/dev/null; then ok "the stalled transport is stopped"; else bad "the stalled transport is stopped"; fi
printf '#!/bin/sh\necho "$@" > "%s/sshargs"\n' "$TMP" > "$TMP/ssh"
for with in GIT_SSH_COMMAND=x GIT_SSH=x "GIT_SSH=x GIT_SSH_COMMAND=x"; do
    rm -f "$TMP/sshargs"; a=$(env ${with//=x/="$TMP/ssh"} python3 -I -B "$HELPER" "$(git rev-parse HEAD)" .claude)
    if grep -q 'BatchMode=yes' "$TMP/sshargs" && [ "${a#FULL git ls-remote failed}" != "$a" ]; then ok "ssh cannot prompt, with $with"; else bad "ssh cannot prompt, with $with"; fi
done
mkdir "$TMP/env"
printf '#!/bin/sh\ncase " $* " in *" ls-remote "*) { echo "$*"; env; } > "%s/netenv" ;; esac\nexec "%s" "$@"\n' "$TMP" "$(command -v git)" > "$TMP/env/git"; chmod +x "$TMP/env/git"
GIT_ASKPASS=ask PATH="$TMP/env:$PATH" python3 -I -B "$TMP/short.py" "$(git rev-parse HEAD)" .claude >/dev/null
if grep -q 'credential.interactive=false' "$TMP/netenv" && grep -qx 'GIT_ASKPASS=' "$TMP/netenv"; then ok "no credential prompt"; else bad "no credential prompt"; fi
mkdir "$TMP/hold"; head=$(git rev-parse HEAD)
printf '#!/bin/sh\ncase " $* " in *" ls-remote "*) ;; *) exec "%s" "$@" ;; esac\nexec perl -MPOSIX -e "fork and exit; setsid; sleep 25"\n' "$(command -v git)" > "$TMP/hold/git"; chmod +x "$TMP/hold/git"
t0=$SECONDS; a=$(PATH="$TMP/hold:$PATH" python3 -I -B "$TMP/short.py" "$head" .claude 2>&1 </dev/null)
if [ $((SECONDS - t0)) -lt 15 ] && grep -q '^FULL git ls-remote ran past' <<<"$a"; then ok "a detached helper that keeps the pipe"; else bad "a detached helper that keeps the pipe" "$((SECONDS - t0))s $a"; fi

mk; merge_main; resolve; mkdir -p "$TMP/t/skills/litmus/scripts/lib" "$TMP/t/hooks/gate-scripts/lib"
cp "$TMP/short.py" "$TMP/t/skills/litmus/scripts/lib/helper.py"
for stall in 'def append(*_): time.sleep(25); return True' 'time.sleep(25)'; do
    printf 'import time\n%s\n' "$stall" > "$TMP/t/hooks/gate-scripts/lib/audit_append.py"
    t0=$SECONDS; a=$(python3 -I -B "$TMP/t/skills/litmus/scripts/lib/helper.py" "$(git rev-parse HEAD)" .claude)
    if [ $((SECONDS - t0)) -lt 15 ] && grep -q '^FULL the audit line was not written within' <<<"$a"; then ok "a stalled audit write: $stall"; else bad "a stalled audit write: $stall" "$((SECONDS - t0))s $a"; fi
done

mk; git branch -m main tmp; git branch -m feat main; merge_main tmp; resolve
full "the default branch itself" "protected or default branch"
mk; git branch -m Develop; merge_main; resolve
full "a conventional name in another case" "protected or default branch"
mk; git -C ../origin.git branch -m main prod; git branch -m PROD; merge_main; resolve
full "origin's default branch, whatever its name" "is origin's default branch"
mk; git config init.defaultBranch feat; merge_main; resolve
full "init.defaultBranch" "protected or default branch"
mk; printf '.claude/\n' >> .git/info/exclude; mkdir .claude; printf '#x\r\nfeat' > .claude/ref-ff-protected.local; merge_main; resolve
full "a declared branch (CRLF, no final newline)" "protected or default branch"
mv .claude/ref-ff-protected.local .claude/r; ln -s r .claude/ref-ff-protected.local
full "a symlinked declaration file" "could not be read safely"
mk "" "mkdir .claude; echo other > .claude/ref-ff-protected.local"; merge_main; resolve
full "a tracked declaration file" "is tracked"
mk; git checkout -q --detach; merge_main; resolve
full "a detached HEAD" "not on a local branch"
mk; git remote add upstream ../origin.git; merge_main; resolve
full "an upstream remote" "upstream"
mk; merge_main; resolve; git config merge.x.driver "touch $TMP/ran"; echo 'shared merge=x' > .git/info/attributes
full "a merge driver" "custom merge driver"
[ ! -e "$TMP/ran" ] && ok "the configured driver is not run" || bad "the configured driver is not run"
mk; merge_main; resolve; git config merge.default union
full "merge.default" "custom merge driver"
mk; merge_main; resolve; git config merge.renormalize yes
full "merge.renormalize" "renormalize"
mk "" "git checkout -q HEAD -- shared"; merge_main; full "no conflict and no hand edit" "gh pr update-branch"
mk "echo M > g.lock" "echo F > g.lock" "echo B > g.lock"; git checkout -q main -- shared; save same; merge_main
echo both > g.lock; git add -A
full "only an excluded file was resolved" "only excluded files differ" ':(exclude)*.lock'
mk "echo M > g" "echo F > g" "echo B > g"; merge_main; printf 'a\nX\nc\n' > shared; git add shared
full "an unmerged file beside a resolved one" "unmerged"
for size in 7 3; do
    mk; echo "shared conflict-marker-size=$size" > .git/info/attributes; merge_main
    t=$(git merge-tree --write-tree "$(git rev-parse HEAD)" "$(git rev-parse main)") || true
    git cat-file blob "${t%%$'\n'*}:shared" > shared; echo tail >> shared; git add -A
    full "git's own marker block copied into the index, size $size" "conflict markers"
    grep -v '^==*$' shared > x; mv x shared; git add shared
    full "only its two labelled markers left, size $size" "conflict markers"
done
mk; merge_main; printf 'a\nFEAT_CHECK\n=======\nMAIN_FIX\nc\n' > shared; git add shared
full "only the middle marker left" "a line of only '='"
mk; git config merge.conflictStyle diff3; merge_main
printf 'a\nFEAT_CHECK\n%s\nMAIN_FIX\nc\n' "$(grep '^|||' shared)" > shared; git add shared
narrowed "a diff3 base marker left in the file shows" '^\+\|\|\|'
# Each beside a resolved text conflict, with git's own pick kept.
mk "echo changed > md" "git rm -qf md" "echo base > md"; merge_main; resolve
full "modify/delete kept as git left it" "leaves no markers"
mk "printf 'M\\000' > bin" "printf 'F\\000' > bin" "printf 'B\\000' > bin"; merge_main; git checkout -q --ours bin; resolve
full "a binary conflict kept as git left it" "leaves no markers"
# A git that reports it as a contents conflict: the kept blob itself gives it away.
mkdir "$TMP/oldgit"; real=$(command -v git)
cat > "$TMP/oldgit/git" <<EOF
#!/bin/sh
case " \$* " in *" merge-tree "*) ;; *) exec "$real" "\$@" ;; esac
"$real" "\$@" > "$TMP/oldgit/out"; rc=\$?
perl -pe 's/CONFLICT \(binary\)/CONFLICT (contents)/g' "$TMP/oldgit/out"; exit \$rc
EOF
chmod +x "$TMP/oldgit/git"; PATH="$TMP/oldgit:$PATH"
full "the same, reported as a contents conflict" "the conflict in bin leaves no markers"
PATH=${PATH#"$TMP/oldgit:"}
mk "mkdir -p d; echo new > d/new" "mkdir e f; git mv d/a e/a; git mv d/b f/b" "mkdir d; seq 1 20 > d/a; seq 30 60 > d/b"
merge_main; resolve
full "a directory-rename conflict kept as git left it" "leaves no markers"
# Set after the merge stopped, each of these makes git settle the conflict silently.
mk; merge_main; resolve; echo extra > extra; git add -A
narrowed "before the merge=union attribute" '^\+extra'
mkdir -p .git/info; echo 'shared merge=union' > .git/info/attributes
full "a merge=union attribute" "merge=union"
mk "echo new > d/new" "git mv d e" "mkdir d; seq 1 20 > d/a"; merge_main
mkdir -p d; git mv e/new d/new 2>/dev/null || echo new > d/new; rm -f e/new; resolve; echo extra > extra; git add -A
git config merge.directoryRenames false
full "merge.directoryRenames" "leaves no markers"
two_names() { mk "git mv p p1; echo M >> p1; git mv q q1; echo M >> q1" "git mv p p2; echo F >> p2; git mv q q2; echo F >> q2" \
    "seq 1 30 > p; seq 50 90 > q"; merge_main; git rm -q --cached --ignore-unmatch p q; resolve; echo extra > extra; git add -A; }
two_names; git config merge.renames false
full "merge.renames" "leaves no markers"
two_names; git config merge.renameLimit 1
full "merge.renameLimit" "leaves no markers"
mk; merge_main; resolve; sed 's/^MAX_OUTPUT = .*/MAX_OUTPUT = 100/' "$HELPER" > "$TMP/small.py"
a=$(python3 -I -B "$TMP/small.py" "$(git rev-parse HEAD)" .claude)
case "$a" in "FULL git "*" printed more than 100 bytes") ok "output over the limit" ;; *) bad "output over the limit" "$a" ;; esac
sed 's/^MAX_SHOWN = .*/MAX_SHOWN = 100/' "$HELPER" > "$TMP/small.py"
a=$(python3 -I -B "$TMP/small.py" "$(git rev-parse HEAD)" .claude)
case "$a" in "FULL the diff that shows every conflict whole is over 100 bytes") ok "a narrowed diff over the limit" ;; *) bad "a narrowed diff over the limit" "$a" ;; esac
mkdir "$TMP/yes"; printf '#!/bin/sh\ncase " $* " in *" ls-tree "*) exec yes ;; *) exec "%s" "$@" ;; esac\n' "$real" > "$TMP/yes/git"; chmod +x "$TMP/yes/git"; head=$(git rev-parse HEAD); t0=$SECONDS
a=$(PATH="$TMP/yes:$PATH" python3 -I -B "$HELPER" "$head" .claude)
if [ $((SECONDS - t0)) -lt 20 ] && grep -q '^FULL git ls-tree printed more' <<<"$a"; then ok "endless output is stopped"; else bad "endless output is stopped" "$a"; fi
mk "echo M > s" "echo F > s; chmod 755 s"; merge_main; echo both > s; resolve
full "two files added with different modes" "differ in file mode"
mk "echo M > :s" "echo F > :s" "echo B > :s; echo plain > s"; merge_main; echo both > :s; resolve
narrowed "a conflict in a file whose name git could read as a pattern" '^\+both'
t=$(git merge-tree --write-tree "$(git rev-parse HEAD)" "$(git rev-parse main)") || true
git cat-file blob "$(git ls-tree -r "${t%%$'\n'*}" | sed -n 's/.* blob \([0-9a-f]*\).:s$/\1/p')" > :s; git add -A
full "and git's own markers in it are found" "conflict markers"
mk "cp shared s; echo M >> s" "cp shared s; echo F >> s" "cp shared s; echo B >> s"; merge_main; git show HEAD:s > s; resolve
narrowed "a second text conflict resolved to one side" '^-M$'
mk "seq 1 400 > shared"; merge_main; resolve
full "a conflict too long to show whole" "too long to show whole"
mk; merge_main; resolve; head -c 10485761 /dev/zero | tr '\\0' 'a' >> shared; git add -A
full "a resolution too large to check" "too large"
mk; merge_main; resolve; mkdir .claude; ln -s /dev/null .claude/bypass-log.jsonl; printf '.claude/\n' >> .git/info/exclude
full "an audit line that cannot be written" "audit line"

want=$(sed -n 's/^for _b in \$_CANDIDATES "\$_INIT_DEFAULT" \(.*\); do$/\1/p' "$ROOT/hooks/gate-scripts/ref-ff-gate.sh")
have=$(sed -n 's/^CONVENTIONAL = (\(.*\))$/\1/p' "$HELPER" | tr -d '",')
if [ -n "$want" ] && [ "$want" = "$have" ]; then ok "the default names match ref-ff-gate.sh"; else bad "the default names match ref-ff-gate.sh" "$want / $have"; fi

want=$(sed -n 's/^ *_REVIEW_BASE=(\(--.*\) "\$_merge_tree")$/\1/p' "$LOOP/run-review-loop.sh")
have=$(tr -d '\n' < "$HELPER" | sed 's/.*REVIEW_DIFF = (\([^)]*\)).*/\1/' | tr -d '",' | tr -s ' ')
if [ -n "$want" ] && [ "$want" = "$have" ]; then ok "the helper measures the diff the reviewer gets"; else bad "the helper measures the diff the reviewer gets" "$want / $have"; fi

echo "== through run-review-loop.sh"
mkdir "$TMP/bin"
cat > "$TMP/bin/agy" <<MOCK
#!/usr/bin/env bash
{ printf '%s\n' "\$@"; cat; } > "$TMP/prompt"
printf '%s\n' '{"status":"PASS","issues":[]}'
MOCK
chmod +x "$TMP/bin/agy"
review() { # runs one commit-mode review; leaves $OUT, $RC and $TMP/prompt
    rm -f "$TMP/prompt"; printf '.claude/\n' >> "$(git rev-parse --git-path info/exclude)"
    export PATH="$TMP/bin:$PATH" BUSDRIVER_REVIEW_CLI=agy CLAUDE_PLUGIN_ROOT="$ROOT" LITMUS_SKIP_SAST=1 \
        LITMUS_SKIP_CONTEXT=1 LITMUS_SKIP_MARKDOWN=1 LITMUS_DOCS_CONTEXT=0
    bash -p "$LOOP/init-review-loop.sh" >/dev/null 2>&1
    RC=0; OUT=$(env "$@" bash -p "$LOOP/run-review-loop.sh" 2>&1) || RC=$?
}
has()   { if grep -qF -- "$2" "$TMP/prompt" 2>/dev/null; then ok "$1"; else bad "$1" "rc=$RC $(tail -3 <<<"$OUT")"; fi; }
recorded() { python3 -c 'import json; print(json.loads(open(".claude/review-metrics.jsonl").read())["diff_lines"])'; }
hasnt() { if [ -s "$TMP/prompt" ] && ! grep -qF -- "$2" "$TMP/prompt"; then ok "$1"; else bad "$1" "rc=$RC"; fi; }

mk; merge_main; resolve; review A=1
hasnt "the reviewer is not shown main's landed change" LANDED_ONLY
has "the reviewer is shown the resolution" "-<<<<<<< $(git rev-parse HEAD)"
has "the prompt says what the diff is" "git's own automatic merge"
hasnt "the prompt no longer calls it git diff --cached" "staged changes (git diff --cached)"
canon=$(git --no-replace-objects -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv \
    --full-index --ignore-submodules=none | (sha256sum 2>/dev/null || shasum -a 256) | cut -d' ' -f1)
[ "$(cat .claude/litmus-passed.local 2>/dev/null)" = "$canon" ] && ok "the marker still binds the diff against HEAD" || bad "the marker still binds the diff against HEAD" "$OUT"
gate() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git commit -m x"},"cwd":sys.argv[1]}))' "$PWD" \
    | (cd "$ROOT" && bash hooks/gate-scripts/pre-commit-gate.sh 2>/dev/null); }
cp .claude/litmus-passed.local "$TMP/marker"
if a=$(gate) && [ -z "$a" ]; then ok "the commit gate accepts the marker"; else bad "the commit gate accepts the marker" "$a"; fi
rm -f .claude/litmus-passed.local; a=$(gate) || true
if grep -q '"block"' <<<"$a"; then ok "and blocks without it"; else bad "and blocks without it" "$a"; fi
want=$(git diff --cached --numstat "$(git merge-tree --write-tree "$(git rev-parse HEAD)" "$(git rev-parse main)" | head -1)" | awk '{n+=$1+$2} END {print n}') || true
[ "$(recorded)" = "$want" ] \
    && ok "the recorded size is the reviewed diff's" || bad "the recorded size is the reviewed diff's"

mk "{ echo a; seq 1001 1041; echo c; } > shared"; merge_main; git checkout -q main -- shared; review GIT_DIFF_OPTS=-u0
has "one side of a long conflict kept whole is shown whole" " 1021"
# The gate runs under env -i, so without the variable.
if a=$(gate) && [ -z "$a" ]; then ok "the gate accepts a marker made with GIT_DIFF_OPTS set"; else bad "the gate accepts a marker made with GIT_DIFF_OPTS set" "$a"; fi

mk "seq 1 60 > two; sed -i.b s/^30$/M/ two; rm two.b" "seq 1 60 > two; sed -i.b s/^30$/F/ two; rm two.b" "seq 1 60 > two"
merge_main; resolve; sed -e '/^[<>=]/d' two > moved; git rm -qf two; git add -A; review A=1
has "a conflicted file that was moved is shown whole" "+60"
grep -q 'added: 61, removed: 67' <<<"$OUT" && ok "and counted whole" || bad "and counted whole" "$OUT"
[ "$(recorded)" = 128 ] && ok "and recorded whole" || bad "and recorded whole"

mk; merge_main; resolve; seq 1 50 > big; echo 'big -diff' > .gitattributes; mkdir sub; seq 1 90 > sub/yarn.lock; git add -A; git config diff.interHunkContext 9
git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),mod"; git config diff.ignoreSubmodules all; git config diff.submodule log; review A=1
want=$(git diff --cached --no-renames --text --ignore-submodules=none --submodule=short --unified=0 "$(git merge-tree --write-tree "$(git rev-parse HEAD)" "$(git rev-parse main)" | head -1)" -- . ':!sub' | grep -c '^[-+][^-+]') || true
grep -q 'added: 52, removed: 3,' <<<"$OUT" && ok "a file marked -diff and a submodule count as shown" || bad "a file marked -diff and a submodule count as shown" "$(grep -E 'Diff lines|❌' <<<"$OUT")"
[ "$(recorded)" = "$want" ] && ok "an excluded file is not recorded" || bad "an excluded file is not recorded" "$(recorded) / $want"

mk; merge_main; resolve; mkdir -p "$TMP/cut/skills"; cp -R "$ROOT/skills/litmus" "$TMP/cut/skills/"
cp -R "$ROOT/hooks" "$ROOT/scripts" "$TMP/cut/"
echo 'print("NARROWED 4b825dc642cb6eb9a060e54bf8d69288fbee4904")' > "$TMP/cut/skills/litmus/scripts/lib/merge_review_base.py"
LOOP="$TMP/cut/skills/litmus/scripts" review A=1
has "a cut-off answer from the helper means the whole merge" LANDED_ONLY
for opt in --numstat "--no-color --unified=0"; do # the whole merge, then the narrowed one
    sed "s/\(git .*diff --cached .*\)$opt/\1--no-such-option/" "$LOOP/run-review-loop.sh" > "$TMP/cut/skills/litmus/scripts/run-review-loop.sh"
    mk; merge_main; resolve; LOOP="$TMP/cut/skills/litmus/scripts" review A=1
    if [ "$RC" != 0 ] && grep -q 'Could not count the lines' <<<"$OUT"; then ok "a failed count stops the review ($opt)"; else bad "a failed count stops the review ($opt)" "rc=$RC $(tail -3 <<<"$OUT")"; fi
    cp "$HELPER" "$TMP/cut/skills/litmus/scripts/lib/merge_review_base.py"
done

mk; merge_main; resolve; git remote set-url origin "$TMP/gone.git"; review A=1
has "offline, the reviewer is shown the whole merge" LANDED_ONLY
hasnt "offline, the prompt is the ordinary one" "automatic merge"
grep -q 'Reviewing the whole merge: git ls-remote failed' <<<"$OUT" && ok "the reason is printed" || bad "the reason is printed" "$OUT"

# Only prose differs from HEAD, in a few lines: without the merge check this takes the short-circuit.
mk "git checkout -q HEAD -- shared mainonly; echo M > README.md" "git checkout -q HEAD -- shared; echo F > README.md" "echo B > README.md"
merge_main; echo both > README.md; git add -A; review A=1
has "a small prose-only resolution still reaches the reviewer" both

mk; merge_main; resolve; review LITMUS_MAX_TOTAL_LINES=1
if [ "$RC" = 2 ] && grep -q 'a merge cannot be split' <<<"$OUT" && ! grep -qi 'git reset' <<<"$OUT"; then
    ok "an oversized merge is not told to split"; else bad "an oversized merge is not told to split" "rc=$RC $OUT"; fi

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
