#!/usr/bin/env bash
# #1301, #1302: the Bash tool runs skill fences in zsh on macOS. These fences are lifted from the
# live documents and EXECUTED under bash and zsh, with stub CLIs and a stub gh:
#   - council Step 4, with the real resolve-cli.sh (under zsh it once dropped the Researcher, #914);
#   - pr-grind Completion's checks-green and default-merge fences.
# The other Completion fences that load the gate library run in test-pr-grind-clean-marker.sh,
# repeated here under zsh, and in test-needs-shipping.sh, which runs both shells itself.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
COMP="$ROOT/skills/pr-grind/references/completion.md"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }

T="$(mktemp -d)" && T="$(cd "$T" && pwd -P)" && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
unset BUSDRIVER_REVIEW_CLI BUSDRIVER_STATE_DIR CLAUDE_PLUGIN_ROOT
G() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }

# The one fence of <doc> that holds the line text <needle>; none or several is an error.
fence() { # <doc> <needle>
  awk -v needle="$2" '
    /^[ ]*```/ { if (open) { if (hit) { out = body; n++ } open = 0 } else { open = 1; body = ""; hit = 0 } next }
    open { body = body $0 "\n"; if (index($0, needle)) hit = 1 }
    END { if (n != 1) exit 1; printf "%s", out }' "$1"
}
COUNCIL=$(fence "$ROOT/skills/council/SKILL.md" 'resolve_role_cli "council.researcher"') || no "extract the council fence"
CHECKS=$(fence "$COMP" 'CHECKS_RAW=$(head_commit_checks') || no "extract the checks-green fence"
MERGE=$(fence "$COMP" 'gh pr merge <PR_NUMBER> --squash --delete-branch --match-head-commit') || no "extract the default-merge fence"
[ "$FAIL" = 0 ] || exit 1

SHA=0123456789abcdef0123456789abcdef01234567
mkdir -p "$T/bin" "$T/plugin/scripts" "$T/plugin/skills/dispatch-cli/scripts"
# The real library, its two grok helpers stubbed: the real ones read the operator's own home.
cp -R "$ROOT/scripts/lib" "$T/plugin/scripts/lib"
printf '#!/bin/bash\nprintf "HOME=/nonexistent\\nPROFILE=busdriver-grok-review\\nPATH=/usr/bin:/bin\\n"\n' >"$T/plugin/scripts/lib/grok-preflight.sh"
printf '#!/bin/bash\necho OK\n' >"$T/plugin/scripts/lib/grok-auth-ready.sh"
printf '#!/bin/bash\nprintf "%%s <- %%s\\n" "$*" "$(cat)" >>"$STUB_LOG"\n' >"$T/plugin/skills/dispatch-cli/scripts/dispatch.sh"
for c in agy codex grok sleep; do printf '#!/bin/bash\nexit 0\n' >"$T/bin/$c"; done
cat >"$T/bin/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB_LOG"
case "$*" in
  "api graphql --hostname github.com --paginate -f owner=O -f name=R -f oid=$FAKE_OID -f query="*) jq -cn --arg o "$FAKE_OID" --arg c "$FAKE_CONCLUSION" '{data: {repository: {object: {__typename: "Commit", oid: $o, statusCheckRollup: {contexts: {
    totalCount: 1, nodes: [{__typename: "CheckRun", id: "1", name: "build", status: "COMPLETED", conclusion: $c, detailsUrl: null}],
    pageInfo: {hasNextPage: false, endCursor: null}}}}}}}' ;;
  "pr merge "*) exit 1 ;;   # its exit code must not decide anything
  "pr view "*) echo "$FAKE_STATE" ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$T/bin/"* "$T/plugin/skills/dispatch-cli/scripts/dispatch.sh" "$T/plugin/scripts/lib/"grok-*.sh
REAL_PATH=$PATH
export PATH="$T/bin:$PATH" STUB_LOG="$T/log" FAKE_OID=$SHA
# A stub that failed to install would let a fence reach the real gh or a real reviewer.
for c in agy codex grok sleep gh; do
  [ "$(type -P "$c")" = "$T/bin/$c" ] && [ -s "$T/bin/$c" ] || { echo "FAIL: the $c stub is not first on PATH" >&2; exit 1; }
done
for c in skills/dispatch-cli/scripts/dispatch.sh scripts/lib/grok-preflight.sh scripts/lib/grok-auth-ready.sh; do
  [ -x "$T/plugin/$c" ] && [ "$(wc -l <"$T/plugin/$c")" -eq 2 ] || { echo "FAIL: the $c stub was not written" >&2; exit 1; }
done

# Runs $1 with the shell in SH from $2; sets RC and OUT.
run() { : >"$STUB_LOG"; OUT=$(cd "$2" && "${SH[@]}" -c "$1" 2>&1); RC=$?; }

cases() { # <shell> [args...]
  SH=("$@"); local s=$1 d="$T/$1" r want mk merge view
  mkdir -p "$d/home/.claude/council.Ab12Cd" && G init -q "$d/repo" && G -C "$d/repo" commit -q --allow-empty -m init \
    || { no "$s: create the fixture repository"; return; }

  for r in pragmatist critic researcher; do echo "$r prompt" >"$d/home/.claude/council.Ab12Cd/$r.txt"; done
  HOME="$d/home" BUSDRIVER_PLUGIN_ROOT="$T/plugin" run "${COUNCIL//<SUFFIX>/Ab12Cd}" "$d/repo"
  want=$'--cli agy --timeout 300 <- pragmatist prompt\n--cli codex --timeout 300 <- critic prompt\n--cli grok --timeout 300 <- researcher prompt'
  if [ "$RC" = 0 ] && [ "$(LC_ALL=C sort "$STUB_LOG")" = "$want" ]; then ok "$s: council sends each voice its own prompt, on agy, codex and grok"
  else no "$s: council dispatch" "rc=$RC log=$(cat "$STUB_LOG") out=$OUT"; fi
  [ ! -e "$d/home/.claude/council.Ab12Cd" ] && ok "$s: council removes its prompt files" || no "$s: council removes its prompt files"

  export CLAUDE_PLUGIN_ROOT="$ROOT"
  r=$(printf '%s\n' "$CHECKS" | sed -e "s/<full 40-char HEAD_FULL_SHA from the classification block>/$SHA/" -e 's/<owner>/O/' -e 's/<repo>/R/')
  FAKE_CONCLUSION=SUCCESS run "$r" "$d/repo"
  [ "$RC" = 0 ] && ok "$s: checks-green passes a green head" || no "$s: checks-green passes a green head" "rc=$RC out=$OUT"
  FAKE_CONCLUSION=FAILURE run "$r" "$d/repo"
  [ "$RC" = 1 ] && [[ "$OUT" == *"cannot declare PR clean (failed=1 "* ]] && ok "$s: checks-green refuses a failed check" || no "$s: checks-green refuses a failed check" "rc=$RC out=$OUT"

  r=$(printf '%s\n' "$MERGE" | sed -e 's/^NO_WORKTREE=.*/NO_WORKTREE=0/' -e "s/^REVIEWED_HEAD=.*/REVIEWED_HEAD=$SHA/" -e 's/<PR_NUMBER>/12/g' -e 's/<original-worktree-path>/$ORIG_ROOT/')
  merge="pr merge 12 --squash --delete-branch --match-head-commit $SHA" view="pr view 12 --json state -q .state"
  mk="$d/repo/.claude/pr-grind-clean.local"; mkdir -p "$d/repo/.claude"
  export ORIG_ROOT="$d/repo" WORKTREE_DIR="$d/pr-grind-12"
  G -C "$d/repo" worktree add -q --detach "$WORKTREE_DIR" || { no "$s: create the fixture worktree"; return; }
  echo "12 $SHA" >"$mk"
  FAKE_STATE=OPEN run "$r" "$d/repo"
  if [ "$RC" = 1 ] && [ ! -e "$mk" ] && [ -d "$WORKTREE_DIR" ] && [[ "$OUT" == *"not merged after 3 attempts"* ]] && [ "$(cat "$STUB_LOG")" = "$merge"$'\n'"$view"$'\n'"$view"$'\n'"$view" ]; then ok "$s: an unmerged PR is merged once, read 3 times, exits 1, withdraws the marker, keeps the worktree"
  else no "$s: default merge, PR still open" "rc=$RC out=$OUT"; fi
  echo "12 $SHA" >"$mk"; G -C "$d/repo" add -f .claude/pr-grind-clean.local
  FAKE_STATE=OPEN run "$r" "$d/repo"
  if [ "$RC" = 1 ] && [ -e "$mk" ] && [[ "$OUT" == *"tracked by the repository"* ]]; then ok "$s: a marker the repository tracks is left in place and reported"
  else no "$s: default merge, tracked marker" "rc=$RC out=$OUT"; fi
  G -C "$d/repo" rm -q -f --cached .claude/pr-grind-clean.local; echo "12 $SHA" >"$mk"
  FAKE_STATE=MERGED run "$r" "$d/repo"
  if [ "$RC" = 0 ] && [ ! -e "$mk" ] && [ ! -e "$WORKTREE_DIR" ] && [ "$(cat "$STUB_LOG")" = "$merge"$'\n'"$view" ]; then
    ok "$s: a merged PR spends the marker and removes the worktree, whatever gh pr merge exited"
  else no "$s: default merge, PR merged" "rc=$RC out=$OUT"; fi
  unset CLAUDE_PLUGIN_ROOT WORKTREE_DIR ORIG_ROOT
}

cases bash
if command -v zsh >/dev/null 2>&1; then
  cases zsh -f
  OUT=$(PATH=$REAL_PATH FENCE_SHELL=zsh bash "$ROOT/tests/test-pr-grind-clean-marker.sh" 2>&1); RC=$?
  if [ "$RC" = 0 ] && [[ "$OUT" == *"(fences under zsh)"* ]]; then ok "zsh: every fence case of test-pr-grind-clean-marker.sh"
  else no "zsh: test-pr-grind-clean-marker.sh" "rc=$RC $(grep FAIL <<<"$OUT")"; fi
elif [ "${GITHUB_ACTIONS:-}" = true ]; then no "zsh not installed in CI (#821)"
else printf '  skip  the zsh cases (zsh not installed)\n'; fi

printf '\nskill-fences-zsh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]