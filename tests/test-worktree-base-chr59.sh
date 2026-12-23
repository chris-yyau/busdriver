#!/usr/bin/env bash
# CHR-59: the using-git-worktrees skill starts a new worktree from the remote's default branch, so a
# local main that is behind neither ages the worktree nor has to be updated first.
# Runs the skill's own command block, under bash and zsh, in throwaway repositories.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
export GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0 FAIL=0
ok() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "  ok   $1"; else FAIL=$((FAIL + 1)); echo "  FAIL $1: want [$3] got [$2]"; fi; }

awk '/^#### Create the Worktree/ {s = 1} s && /^```$/ {exit} f {print} s && /^```bash$/ {f = 1}' \
  "$ROOT/skills/using-git-worktrees/SKILL.md" > "$TMP/block.sh"
grep -q 'git worktree add' "$TMP/block.sh" || { echo "FAIL: the skill's create block was not found"; exit 1; }

create() { ( cd "$1" && LOCATION="$TMP/wt-$2" BRANCH_NAME="${3:-feat/x}" "$2" "$TMP/block.sh" ) > "$TMP/out" 2>&1; }
commit() { git -C "$1" commit -q --allow-empty -m "$2"; }

for sh in bash zsh; do
  command -v "$sh" > /dev/null || { echo "  skip $sh: not installed"; continue; }
  echo "-- $sh"
  W="$TMP/$sh" WT="$TMP/wt-$sh/feat/x"
  mkdir "$W"

  # The default branch is not called main, and the clone's main-line copy is one commit behind.
  git init -q -b trunk "$W/origin"; commit "$W/origin" one
  git clone -q "$W/origin" "$W/clone"
  old=$(git -C "$W/clone" rev-parse trunk)
  commit "$W/origin" two; tip=$(git -C "$W/origin" rev-parse trunk)
  git -C "$W/clone" switch -q -c other; commit "$W/clone" unrelated
  create "$W/clone" "$sh"; ok "create succeeds" "$?" 0
  ok "the worktree starts at the remote tip" "$(git -C "$WT" rev-parse HEAD 2> /dev/null)" "$tip"
  ok "the local default branch did not move" "$(git -C "$W/clone" rev-parse trunk)" "$old"
  ok "the new branch does not track the default branch" "$(git -C "$W/clone" config branch.feat/x.merge)" ""
  rm -rf "$TMP/wt-$sh"

  # The clone fetches only another branch, so its origin/trunk stays old.
  git -C "$W/clone" config remote.origin.fetch '+refs/heads/side:refs/remotes/origin/side'
  commit "$W/origin" three; tip=$(git -C "$W/origin" rev-parse trunk); git -C "$W/origin" branch side
  create "$W/clone" "$sh" feat/z; ok "create succeeds with a narrowed fetch" "$?" 0
  ok "it starts at the remote tip" "$(git -C "$TMP/wt-$sh/feat/z" rev-parse HEAD 2> /dev/null)" "$tip"
  ok "the remote-tracking branch is current, so later comparisons are right" "$(git -C "$W/clone" rev-parse origin/trunk)" "$tip"
  rm -rf "$TMP/wt-$sh"

  # origin was added by hand, so refs/remotes/origin/HEAD does not exist.
  git init -q -b trunk "$W/manual"; commit "$W/manual" local
  git -C "$W/manual" remote add origin "$W/origin"
  create "$W/manual" "$sh"; ok "create succeeds with no origin/HEAD" "$?" 0
  ok "it still starts at the remote tip" "$(git -C "$WT" rev-parse HEAD 2> /dev/null)" "$tip"
  rm -rf "$TMP/wt-$sh"

  git init -q -b trunk "$W/alone"; commit "$W/alone" one
  create "$W/alone" "$sh"; ok "create succeeds with no remote" "$?" 0
  ok "with no remote it starts at HEAD" "$(git -C "$WT" rev-parse HEAD 2> /dev/null)" "$(git -C "$W/alone" rev-parse HEAD)"
  rm -rf "$TMP/wt-$sh"

  git -C "$W/alone" remote add upstream "$W/origin"
  git clone -q "$W/origin" "$W/alone/origin" # a folder that git would also accept as "origin"
  if create "$W/alone" "$sh" feat/w; then got=created; else got=refused; fi
  ok "a remote that is not called origin is not ignored" "$got" refused
  git -C "$W/alone" remote remove upstream

  mkdir -p "$TMP/wt-$sh/feat/used" && touch "$TMP/wt-$sh/feat/used/other-work"
  if create "$W/alone" "$sh" feat/used; then got=created; else got=refused; fi
  ok "a path that is already in use is refused" "$got" refused
  rm -rf "$TMP/wt-$sh"

  # A remote on a detached HEAD names no default branch, so there is nothing to start from.
  git -C "$W/origin" checkout -q --detach
  if create "$W/clone" "$sh" feat/v; then got=created; else got=refused; fi
  ok "a remote with no default branch is refused" "$got" refused

  # An unreachable remote stops it: a stale start point must not pass unnoticed.
  mv "$W/origin" "$W/gone"
  if create "$W/clone" "$sh" feat/y; then got=created; else got=refused; fi
  ok "an unreachable remote is refused" "$got" refused
  ok "and leaves no branch" "$(git -C "$W/clone" branch --list feat/y)" ""
done

echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
