#!/usr/bin/env bash
# scripts/pr-grind-update-branch.sh (#1559, ADR 0075): pr-grind brings a clean PR that is only
# behind its base up to date, at most 3 times per PR. Real git repositories, a fake gh.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPDATE="$ROOT/scripts/pr-grind-update-branch.sh"
TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok    $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }
is()  { if [[ "$2" = "$3" ]]; then ok "$1"; else bad "$1 (want '$2', got '$3')"; fi; }
setup() { "$@" || { echo "  FAIL  setup: $*"; exit 1; }; }

mkdir "$TMP/bin"
printf '#!/bin/sh\n' > "$TMP/bin/sleep"
cat > "$TMP/bin/gh" <<'EOF'
#!/bin/bash
# The PR is branch topic of $O into main. $FIX/status overrides the merge state, one line per read.
echo "host=$GH_HOST repo=${GH_REPO-unset} $*" >> "$FIX/calls"
called() { grep -c 'update-branch' "$FIX/calls"; }
head=$(git -C "$O" rev-parse topic)
case "$*" in
  "pr view 7 -R o/r --json "*)
    # The second read is the one just before the update.
    [ ! -e "$FIX/switched" ] || [ "$(grep -c 'pr view' "$FIX/calls")" != 2 ] || git -C "$W" checkout -q -b other
    [ ! -e "$FIX/edited" ] || [ "$(grep -c 'pr view' "$FIX/calls")" != 2 ] || echo edit >> "$W/topic.txt"
    s=$(sed -n 1p "$FIX/status" 2>/dev/null); [ -z "$s" ] || sed -i.bak 1d "$FIX/status"
    if [ -z "$s" ]; then if git -C "$O" merge-base --is-ancestor main topic; then s=CLEAN; else s=BEHIND; fi; fi
    b=$(sed -n 1p "$FIX/base" 2>/dev/null); [ -z "$b" ] || sed -i.bak 1d "$FIX/base"
    # The update shows only on the second read after it, as on GitHub.
    if [ -s "$FIX/late" ]; then head=$(cat "$FIX/late"); rm "$FIX/late"; fi
    if [ -e "$FIX/hollow" ] && [ "$(called)" -gt 0 ]; then head=""; rm "$FIX/hollow"; fi
    printf '{"isCrossRepository":%s,"state":"%s","mergeStateStatus":"%s","headRefOid":"%s","headRefName":"topic","baseRefName":"%s"}\n' \
      "$(cat "$FIX/fork" 2>/dev/null || echo false)" "$(cat "$FIX/state" 2>/dev/null || echo OPEN)" "$s" "$head" "${b:-main}"
    # Someone pushes right after the new head was read.
    if [ -e "$FIX/after" ] && [ "$(git -C "$O" rev-list --merges --count main..topic)" = 1 ] && [ ! -e "$FIX/late" ]; then
      git -C "$O" update-ref refs/heads/topic "$(git -C "$O" commit-tree topic^{tree} -p topic -m later)"; rm "$FIX/after"
    fi ;;
  "api -X PUT repos/o/r/pulls/7/update-branch -f expected_head_sha=$head")
    [ ! -e "$FIX/refuse" ] || { echo "gh: refused (HTTP 422)"; exit 1; }
    [ ! -e "$FIX/stuck" ] || exit 0
    echo "$head" > "$FIX/late"
    tree=$(git -C "$O" merge-tree --write-tree topic main) || exit 1
    new=$(git -C "$O" commit-tree "$tree" -p topic -p main -m "Merge branch main into topic")
    [ ! -e "$FIX/other" ] || new=$(git -C "$O" commit-tree topic^{tree} -p topic -p "$(git -C "$O" commit-tree topic^{tree} -p main~1 -m o)" -m "another branch")
    [ ! -e "$FIX/older" ] || { tree=$(git -C "$O" merge-tree --write-tree topic "$(cat "$FIX/older")"); new=$(git -C "$O" commit-tree "$tree" -p topic -p "$(cat "$FIX/older")" -m "an older main"); }
    [ ! -e "$FIX/extra" ] || new=$(git -C "$O" commit-tree topic^{tree} -p topic -p main -m "a merge with other content")
    [ ! -e "$FIX/raced" ] || new=$(git -C "$O" commit-tree "$tree" -p "$new" -m "someone pushed")
    git -C "$O" update-ref refs/heads/topic "$new"
    [ ! -e "$FIX/env" ] || echo secret > "$W/env.local"
    [ ! -e "$FIX/dirty" ] || echo edit >> "$W/topic.txt"
    [ ! -e "$FIX/closed" ] || echo CLOSED > "$FIX/state" ;;
  "pr comment 7 -R o/r --body @kody review --force") [ ! -e "$FIX/nocomment" ] ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 64 ;;
esac
EOF
# origin is a github.com address; this ssh serves it from $O.
# shellcheck disable=SC2016
printf '#!/bin/sh\nexec git upload-pack "$O"\n' > "$TMP/bin/ssh"
chmod +x "$TMP/bin/gh" "$TMP/bin/sleep" "$TMP/bin/ssh"
# Never the real gh: it would act on github.com.
[[ "$(PATH="$TMP/bin:$PATH" command -v gh)" = "$TMP/bin/gh" ]] || { echo "  FAIL  the fake gh is not first on PATH"; exit 1; }
export GIT_SSH_COMMAND="$TMP/bin/ssh" GIT_SSH_VARIANT=simple

on_main() { { [[ "$(git -C "$S" symbolic-ref --short HEAD)" = main ]] || git -C "$S" checkout -q main; } && echo "$1" >> "$S/main.txt" && git -C "$S" add main.txt \
  && git -C "$S" commit -qm "main $1" -m "${2:-body}" && git -C "$S" push -q "$O" main; }
# A PR (topic) that is one commit behind main. O is GitHub, S another clone, W the grind's worktree.
fresh() {
    FIX="$(mktemp -d "$TMP/case.XXXXXX")" || { echo "  FAIL  mktemp"; exit 1; }
    O="$FIX/o.git" S="$FIX/s" W="$FIX/w"; export FIX O W; : > "$FIX/calls"
    { git init -q "$S" && git -C "$S" symbolic-ref HEAD refs/heads/main && git init -q --bare "$O" \
      && on_main 1 && git -C "$S" checkout -q -b topic && echo t > "$S/topic.txt" && git -C "$S" add topic.txt \
      && git -C "$S" commit -qm topic && git -C "$S" push -q "$O" topic && git clone -q -b topic git@github.com:O/r.git "$W" \
      && on_main 2 "${1:-body}"; } 2>/dev/null || { echo "  FAIL  fixture"; exit 1; }
    OLD=$(git -C "$W" rev-parse HEAD)
}
run() { OUT=$(PATH="$TMP/bin:$PATH" GH_HOST=evil.example GH_REPO=x/y HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home" /bin/bash -p "$UPDATE" 7 o/r "$W" "$OLD" "${BASE:-main}" 2>/dev/null); RC=$?; }
called() { grep -c -- "$1" "$FIX/calls"; }
untouched() { is "$1: exit code" "$2" "$RC"; is "$1: branch and worktree unchanged" "$OLD $OLD" \
  "$(git -C "$O" rev-parse topic) $(git -C "$W" rev-parse HEAD)"; is "$1: no comment" 0 "$(called 'pr comment')"; }

echo "── a branch that is behind ──"
fresh 'Grind-PR: 7'
run
NEW=$(git -C "$O" rev-parse topic) MAIN=$(git -C "$O" rev-parse main)
is "exit 0" 0 "$RC"
is "prints the new head, the new base and the count" "updated: head=$NEW base=$MAIN updates=1/3" "$OUT"
is "the update is a merge into the reviewed head" "$OLD $MAIN" "$(git -C "$O" log -1 --format=%P topic)"
is "the worktree is on the branch at the new head" "topic $NEW" "$(git -C "$W" symbolic-ref --short HEAD) $(git -C "$W" rev-parse HEAD)"
is "Kody is asked once" 1 "$(called 'pr comment 7 -R o/r --body @kody review --force')"
is "every gh call goes to github.com with no inherited repository" "$(wc -l < "$FIX/calls" | tr -d ' ')" "$(called '^host=github.com repo=unset ')"
# main's own commit names this PR in a Grind-PR line, as a squash commit can (ADR 0036).
grind() { bash "$ROOT/scripts/grind-pr-commits.sh" -C "$W" 7 "$1" "$NEW" | wc -l | tr -d ' '; }
is "the printed base keeps main's commits out of the PR's range" 0 "$(grind "$MAIN")"
is "...which the old base does not" 1 "$(grind "$(git -C "$S" rev-parse main~1)")"

echo "── the limit holds across runs ──"
for n in 2 3; do
    setup on_main "x$n" 2>/dev/null; OLD=$(git -C "$W" rev-parse HEAD); run
    is "update $n" "0 updates=$n/3" "$RC ${OUT##* }"
done
setup on_main x4 2>/dev/null; OLD=$(git -C "$W" rev-parse HEAD); : > "$FIX/calls"; run
untouched "a fourth update" 4
is "a fourth update: says why" "limit: 3 merge commits on the PR" "$OUT"
is "a fourth update: not requested" 0 "$(called update-branch)"

echo "── nothing to do ──"
for s in CLEAN BLOCKED DIRTY DRAFT HAS_HOOKS UNSTABLE; do
    fresh; echo "$s" > "$FIX/status"; run; untouched "$s" 3; is "$s: printed" "not behind: $s" "$OUT"
done
fresh; printf 'UNKNOWN\nUNKNOWN\n' > "$FIX/status"; run; is "UNKNOWN is read again" 0 "$RC"
fresh; printf 'UNKNOWN\nUNKNOWN\nUNKNOWN\nUNKNOWN\n' > "$FIX/status"; run; untouched "a state GitHub does not compute" 1

fresh; echo SOMETHING_NEW > "$FIX/status"; run; untouched "a state this script does not know" 1

echo "── still updated ──"
# A repository's committed settings can set any variable (ADR 0016): none may add git config, such as a hook.
mkdir "$TMP/hooks"; printf '#!/bin/sh\n: > "$FIX/hooked"\n' > "$TMP/hooks/post-merge"; chmod +x "$TMP/hooks/post-merge"
printf '[core]\n\thooksPath = %s\n' "$TMP/hooks" > "$TMP/config"
# shellcheck disable=SC2163  # the arguments are the assignments
inherited() { fresh; OUT=$(export "$@"; run; echo "$RC"); is "inherited ${1%%=*} is ignored" "0 no" "$OUT $([ -e "$FIX/hooked" ] && echo yes || echo no)"; }
inherited GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath "GIT_CONFIG_VALUE_0=$TMP/hooks"
inherited "GIT_CONFIG_PARAMETERS='core.hooksPath'='$TMP/hooks'"
inherited "GIT_CONFIG_GLOBAL=$TMP/config"
inherited "GIT_CONFIG_SYSTEM=$TMP/config" GIT_CONFIG_NOSYSTEM=0
# Without -p, and by the bash that exports it: /bin/bash 3.2 does not import a newer bash's functions.
fresh; OUT=$(git() { return 1; }; export -f git; PATH="$TMP/bin:$PATH" HOME="$TMP/home" "$BASH" "$UPDATE" 7 o/r "$W" "$OLD" main 2>/dev/null)
is "an exported function does not replace git" "updated:" "${OUT%% *}"
fresh; : > "$FIX/hollow"; run; is "an answer without a head is read again" 0 "$RC"
fresh; setup git -C "$W" tag topic; run; is "a tag with the branch's name" 0 "$RC"
fresh; setup git -C "$O" update-ref refs/tags/refs/heads/main topic; run; is "a tag whose name ends in refs/heads/main" 0 "$RC"

shim() { mkdir "$FIX/bin"; printf '#!/bin/bash\n%s\nexec "%s" "$@"\n' "$1" "$(command -v git)" > "$FIX/bin/git"; chmod +x "$FIX/bin/git"; }

fresh; setup git -C "$W" config log.showSignature true; shim 'case "$*" in "ls-remote "*) echo "$OLD" > "$W/.git/FETCH_HEAD" ;; esac'
OLD=$OLD PATH="$FIX/bin:$PATH" run; is "FETCH_HEAD is not used" "0 $OLD" "$RC $(cat "$W/.git/FETCH_HEAD")"
fresh; for h in post-merge reference-transaction; do printf '#!/bin/sh\necho hook\n' > "$W/.git/hooks/$h"; chmod +x "$W/.git/hooks/$h"; done
run; is "a hook that prints does not change the output" "0 1" "$RC $(grep -c . <<<"$OUT")"
fresh; setup git -C "$W" config branch.topic.mergeOptions '--squash --no-ff --no-commit --verify-signatures'; run; is "merge options set for the branch are ignored" 0 "$RC"

echo "── refusals ──"
# Someone checks main out just before the worktree moves.
fresh; setup git -C "$W" branch -q main origin/main
shim "case \"\$*\" in *' merge --ff-only '*) '$(command -v git)' checkout -q main ;; esac"
PATH="$FIX/bin:$PATH" run; is "main checked out meanwhile" 1 "$RC"; is "main checked out meanwhile: the PR branch keeps its commit" "$OLD" "$(git -C "$W" rev-parse topic)"; is "main checked out meanwhile: no comment" 0 "$(called 'pr comment')"
case "$OUT" in *"; it is on main at "*) ok "...and the message names it" ;; *) bad "...and the message names it ($OUT)" ;; esac
# shellcheck disable=SC2016  # the shim's own arguments
fresh; shim 'case "$1 $2" in "merge-tree --write-tree") exit 129 ;; esac'
PATH="$FIX/bin:$PATH" run; untouched "an old git" 1; is "an old git: no update" 0 "$(called update-branch)"
fresh; echo MERGED > "$FIX/state"; run; untouched "a merged PR" 1
fresh; echo true > "$FIX/fork"; run; untouched "a PR from a fork" 1
is "a PR from a fork: no update" 0 "$(called update-branch)"
for r in 'exit 0' 'exit 1' 'echo x; exit 0'; do
    fresh; shim "case \"\$*\" in 'rev-list --merges '*) $r ;; esac"
    PATH="$FIX/bin:$PATH" run; untouched "a merge count that is no number ($r)" 1
    is "a merge count that is no number ($r): no update" 0 "$(called update-branch)"
done
fresh; git -C "$W" rev-parse HEAD > "$W/.git/shallow"; run; untouched "a shallow clone" 1; is "a shallow clone: says why" "error: a shallow clone cannot count the merge commits of PR 7" "$OUT"
is "a shallow clone: no update" 0 "$(called update-branch)"
fresh; printf 'main\nrelease\n' > "$FIX/base"; run; untouched "another base before the update" 1
is "another base before the update: no update" 0 "$(called update-branch)"
fresh; printf 'BEHIND\nBLOCKED\n' > "$FIX/status"; run; untouched "no longer behind before the update" 1
is "no longer behind before the update: no update" 0 "$(called update-branch)"
fresh; echo CLEAN > "$FIX/status"; BASE=release run; untouched "a base this grind did not check, not behind" 1
fresh; BASE=release run; untouched "a base this grind did not check" 1
is "a base this grind did not check: no update" 0 "$(called update-branch)"
fresh; : > "$FIX/refuse"; run; untouched "GitHub refuses" 1
case "$OUT" in "error: the branch update request failed, "*"gh: refused (HTTP 422) ") ok "GitHub refuses: its answer is quoted" ;; *) bad "GitHub refuses: its answer is quoted ($OUT)" ;; esac
fresh; : > "$FIX/stuck"; run; untouched "the head never moves" 1
fresh; setup git -C "$W" commit -q --allow-empty -m local; run; is "a worktree at another commit" 1 "$RC"
is "a worktree at another commit: no update" 0 "$(called update-branch)"
for url in git@github.com:x/r.git https://ghe.example/o/r "$O"; do
    fresh; setup git -C "$W" remote set-url origin "$url"; run; untouched "origin is another repository ($url)" 1
    is "origin is another repository ($url): no update" 0 "$(called update-branch)"
done
fresh; setup mkdir "$W/sub"; W="$W/sub"; run; untouched "a directory inside the worktree" 1
is "a directory inside the worktree: no update" 0 "$(called update-branch)"
fresh; : > "$FIX/switched"; run; untouched "another branch checked out just before the update" 1
is "another branch checked out just before the update: no update" 0 "$(called update-branch)"
fresh; : > "$FIX/edited"; run; untouched "an edit just before the update" 1
is "an edit just before the update: no update" 0 "$(called update-branch)"
for m in MERGE_HEAD CHERRY_PICK_HEAD; do
    fresh; echo "$OLD" > "$W/.git/$m"; run; untouched "an open $m" 1; is "an open $m: no update" 0 "$(called update-branch)"
done
fresh; echo edit >> "$W/topic.txt"; run; untouched "a worktree with changes" 1
is "a worktree with changes: no update" 0 "$(called update-branch)"
fresh; git -C "$S" rev-parse main > "$FIX/older"; setup on_main 3 2>/dev/null; run
is "someone merged an older main" 1 "$RC"; is "someone merged an older main: no comment" 0 "$(called 'pr comment')"
fresh; setup git -C "$W" checkout -q -b other; run; untouched "another branch at the same commit" 1
is "another branch at the same commit: no update" 0 "$(called update-branch)"
fresh; setup git -C "$S" push -q "$O" main:topic -f 2>/dev/null; run; is "a head someone moved" 1 "$RC"
is "a head someone moved: no update" 0 "$(called update-branch)"
for race in raced after other extra closed dirty; do
    fresh; : > "$FIX/$race"; run; is "a change during the update ($race)" 1 "$RC"
    is "a change during the update ($race): the worktree stays" "$OLD" "$(git -C "$W" rev-parse HEAD)"
    is "a change during the update ($race): no comment" 0 "$(called 'pr comment')"
done
# main starts to track a file that the worktree holds as an ignored one, such as a .env.
fresh; echo secret > "$W/env.local"; echo env.local >> "$W/.git/info/exclude"
setup git -C "$S" checkout -q main; echo theirs > "$S/env.local"; setup git -C "$S" add -f env.local
setup git -C "$S" commit -qm env; setup git -C "$S" push -q "$O" main; run
is "an ignored file the base starts to track: exit code" 1 "$RC"; is "an ignored file the base starts to track: no update" 0 "$(called update-branch)"
is "an ignored file the base starts to track: kept" secret "$(cat "$W/env.local")"
# $1 is what the worktree holds, $2 what main starts to track; $3 = ignored or untracked.
in_the_way() {
    fresh; case "$1" in */*) mkdir "$W/${1%/*}" ;; esac
    if [ "$1" = link ]; then ln -s nowhere "$W/link"; else echo mine > "$W/$1"; fi
    [ "$3" = untracked ] || echo "/${1%%/*}" >> "$W/.git/info/exclude"
    setup git -C "$S" checkout -q main; mkdir -p "$S/$(dirname "$2")"; echo theirs > "$S/$2"
    setup git -C "$S" add -f "$2"; setup git -C "$S" commit -qm env; setup git -C "$S" push -q "$O" main; run
    untouched "$3 $1 in the way of $2" 1; is "$3 $1 in the way of $2: no update" 0 "$(called update-branch)"
}
for how in untracked ignored; do
    in_the_way env.local env.local "$how"; in_the_way env.local env.local/x "$how"
    in_the_way build/out build "$how"; in_the_way link link/x "$how"
done
# A tracked file whose name differs only in case is no excuse where case matters.
fresh; echo t > "$W/ENV"; setup git -C "$W" add ENV; setup git -C "$W" commit -qm ENV; setup git -C "$W" push -q "$O" topic 2>/dev/null; OLD=$(git -C "$W" rev-parse HEAD)
rm "$W/ENV"; ln -s nowhere "$W/env"; setup git -C "$W" update-index --assume-unchanged ENV; echo /env >> "$W/.git/info/exclude"; setup git -C "$W" config core.ignoreCase false
setup git -C "$S" checkout -q main; echo x > "$S/env"; setup git -C "$S" add env; setup git -C "$S" commit -qm env; setup git -C "$S" push -q "$O" main; run
untouched "an ignored file next to a tracked one in other case" 1; is "an ignored file next to a tracked one in other case: says why" "error: a file in the worktree is in the way of the merge: env" "$OUT"; is "an ignored file next to a tracked one in other case: no update" 0 "$(called update-branch)"
for v in true maybe; do
    fresh; setup git -C "$W" config merge.verifySignatures "$v"; run; untouched "merge.verifySignatures=$v" 1
    is "merge.verifySignatures=$v: no update" 0 "$(called update-branch)"
done
fresh; shim 'case "$1" in diff-tree) exit 1 ;; esac'; PATH="$FIX/bin:$PATH" run; untouched "added files that cannot be listed" 1
is "added files that cannot be listed: no update" 0 "$(called update-branch)"
fresh; setup git -C "$S" checkout -q main; setup git -C "$S" mv main.txt MAIN.txt; setup git -C "$S" commit -qm case; setup git -C "$S" push -q "$O" main; run
is "a rename that only changes case" 0 "$RC"
# The same, but the ignored file appears during the update.
fresh; : > "$FIX/env"; echo env.local >> "$W/.git/info/exclude"; setup git -C "$S" checkout -q main; echo theirs > "$S/env.local"
setup git -C "$S" add -f env.local; setup git -C "$S" commit -qm env; setup git -C "$S" push -q "$O" main; run
is "an ignored file made during the update" "1 secret" "$RC $(cat "$W/env.local")"
# main turns a tracked file into a directory: nothing is in the way.
fresh; setup git -C "$S" checkout -q main; setup git -C "$S" rm -q main.txt; mkdir "$S/main.txt"; echo x > "$S/main.txt/x"
setup git -C "$S" add main.txt; setup git -C "$S" commit -qm dir; setup git -C "$S" push -q "$O" main; run; is "a tracked file that becomes a directory" 0 "$RC"
# main turns a tracked symlink to a directory into a real one: the files seen through the link are not in the way.
fresh; setup git -C "$S" checkout -q main; mkdir "$S/lib"; echo x > "$S/lib/a"; echo x > "$S/lib/b"; ln -s lib "$S/x"
setup git -C "$S" add lib x; setup git -C "$S" commit -qm link; setup git -C "$S" push -q "$O" main
setup git -C "$W" pull -q --no-rebase --no-edit origin main 2>/dev/null; setup git -C "$W" push -q "$O" topic 2>/dev/null; OLD=$(git -C "$W" rev-parse HEAD)
rm "$S/x"; mkdir "$S/x"; echo y > "$S/x/a"; echo y > "$S/x/b"; setup git -C "$S" add x; setup git -C "$S" commit -qm dir; setup git -C "$S" push -q "$O" main; run
is "a tracked link that becomes a directory" "0 y" "$RC $([ -L "$W/x" ] || cat "$W/x/b")"
# Two directories where case matters, one where it does not.
fresh; setup git -C "$W" config core.ignoreCase true; mkdir "$W/Build"; mkdir -p "$W/build"; echo mine > "$W/Build/out"; echo /Build >> "$W/.git/info/exclude"
setup git -C "$S" checkout -q main; echo x > "$S/build"; setup git -C "$S" add build; setup git -C "$S" commit -qm build; setup git -C "$S" push -q "$O" main; run
untouched "an ignored directory in other case" 1; is "an ignored directory in other case: no update" 0 "$(called update-branch)"
fresh; printf 'main\nmain\nmain\nmain\nmain\nrelease\n' > "$FIX/base"; run; is "another base after the worktree moved" 1 "$RC"
is "another base after the worktree moved: no comment" "$(git -C "$O" rev-parse topic) 0" "$(git -C "$W" rev-parse HEAD) $(called 'pr comment')"
fresh; : > "$FIX/nocomment"; run; is "a failed comment is an error" 1 "$RC"
case "$OUT" in "error: the branch update was requested, but the comment"*) ok "...that says the branch was updated" ;; *) bad "...that says the branch was updated ($OUT)" ;; esac
for a in "0 o/r /w $OLD main" "7x o/r /w $OLD main" "7 o /w $OLD main" "7 o/r w $OLD main" "7 o/r /w ${OLD:0:8} main" "7 o/r /w $OLD"; do
    # shellcheck disable=SC2086  # the words are the arguments
    PATH="$TMP/bin:$PATH" bash "$UPDATE" $a >/dev/null 2>&1; is "bad arguments: ${a%% [0-9a-f]*[0-9a-f]}" 2 "$?"
done

echo
echo "PASS: $PASS  FAIL: $FAIL"
[[ "$FAIL" -eq 0 ]]
