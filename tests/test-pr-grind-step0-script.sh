#!/usr/bin/env bash
# Tests for scripts/pr-grind-step0.sh, pr-grind's Step 0 moved out of SKILL.md by #1078.
# Covers argument validation (bad input exits 2 with nothing on stdout, before any `gh` call)
# and the one new branch, the identity-call form: the URL reaches pr-head-identity.sh only
# when a second argument was passed — even an empty one, which the helper must refuse.
# `gh` and pr-head-identity.sh are stubs and those runs stop at the identity refusal, before
# any fetch or worktree. The last section (#1670) runs on, in a scratch repository that is its
# own origin with a stub worktree resolver; nothing here talks to GitHub.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }

T="$(mktemp -d -t pr-grind-step0-script.XXXXXX)"
trap 'rm -rf "$T"' EXIT

# A plugin root holding the real script beside a stub identity helper, and a stub gh.
P="$T/plugin"
mkdir -p "$P/scripts" "$T/bin" "$T/cwd"
git init -q "$T/cwd"   # Step 0 looks for an earlier clean marker in the checkout before any gh call
cp "$ROOT/scripts/pr-grind-step0.sh" "$P/scripts/"
cat >"$P/scripts/pr-head-identity.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
[ -z "${IDENT_OK:-}" ] || { echo "PR_HEAD_HOST=github.com"; exit 0; }
for a in "$@"; do printf '[%s]' "$a"; done >"$IDENT_LOG"
echo "pr-head-identity: stub refuses" >&2
exit 1
EOF
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "GH_HOST=${GH_HOST:-} $*" >>"$GH_LOG"
printf '%s\n' '{"baseRefName":"main","headRefName":"feat/x","headRefOid":"0123456789abcdef0123456789abcdef01234567","isCrossRepository":false,"url":"https://github.com/o/r/pull/12"}'
EOF
chmod +x "$P/scripts/"*.sh "$T/bin/gh"
export PATH="$T/bin:$PATH" GH_LOG="$T/gh.log" IDENT_LOG="$T/ident.log"
STEP0="$P/scripts/pr-grind-step0.sh"

run() { # runs the script at the scratch cwd; sets OUT and RC
  OUT=$(cd "$T/cwd" && bash "$STEP0" "$@" 2>/dev/null)
  RC=$?
}

echo "== argument validation exits 2, prints nothing on stdout, and never calls gh"
bad_args() { # <label> <args...>
  local label="$1"
  shift
  rm -f "$GH_LOG"
  run "$@"
  if [ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$GH_LOG" ]; then ok "$label"; else no "$label" "rc=$RC out=$OUT gh=$(cat "$GH_LOG" 2>/dev/null)"; fi
}
bad_args "no arguments"
bad_args "three arguments" 12 https://github.com/o/r/pull/12 extra
bad_args "empty PR" ""
bad_args "non-numeric PR" 12x
bad_args "leading-zero PR" 012
bad_args "zero PR" 0
bad_args "URL containing a single quote" 12 "https://github.com/o/r/pull/12'"

echo "== the identity call takes the URL form only when a second argument was passed"
ident_case() { # <label> <want argv> <args...>
  local label="$1" want="$2"
  shift 2
  rm -f "$GH_LOG" "$IDENT_LOG"
  run "$@"
  local got
  got=$(cat "$IDENT_LOG" 2>/dev/null)
  if [ "$RC" = 1 ] && [ "$got" = "$want" ]; then ok "$label"; else no "$label" "rc=$RC argv=$got"; fi
}
ident_case "PR named by number: --pr-number only" "[--pr-number][12]" 12
ident_case "PR named by URL: the URL verbatim" \
  "[--pr-number][12][--invocation-url][https://github.com/O/R/pull/12/]" 12 "https://github.com/O/R/pull/12/"
ident_case "an empty URL still reaches the helper (it is the only validator)" \
  "[--pr-number][12][--invocation-url][]" 12 ""
case "$OUT" in *"PR_BRANCH=feat/x"*) ok "  ...after printing PR_BRANCH= for the wrapper" ;; *) no "  ...after printing PR_BRANCH= for the wrapper" "$OUT" ;; esac
case "$OUT" in *"PR_BASE_BRANCH=main"*) ok "  ...and PR_BASE_BRANCH= for the branch-currency step" ;; *) no "  ...and PR_BASE_BRANCH= for the branch-currency step" "$OUT" ;; esac
case "$OUT" in *WORKTREE_DIR=*|*BASE_SHA=*) no "  ...and stops before resolving a worktree" "$OUT" ;; *) ok "  ...and stops before resolving a worktree" ;; esac
[ "$(grep -c . "$GH_LOG")" = 1 ] && grep -q '^GH_HOST=github.com pr view 12 --json ' "$GH_LOG" \
  && ok "one gh pr view, pinned to github.com" || no "one gh pr view, pinned to github.com" "$(cat "$GH_LOG" 2>/dev/null)"

echo "== an earlier clean marker for this PR is withdrawn before the first round (#1670)"
cp "$ROOT/scripts/design-clear.sh" "$P/scripts/"
mkdir -p "$P/hooks/gate-scripts"
cp -R "$ROOT/hooks/gate-scripts/lib" "$P/hooks/gate-scripts/"
cat >"$P/scripts/resolve-pr-worktree.sh" <<'EOF'
#!/usr/bin/env bash
echo "WORKTREE_DIR=$GRIND_WT"
EOF
R="$T/repo"
MK="$R/.claude/pr-grind-clean.local"
SHA=0123456789abcdef0123456789abcdef01234567
git init -q -b main "$R"
echo '.claude/' >"$R/.gitignore"
git -C "$R" add .gitignore
git -C "$R" -c user.name=t -c user.email=t@example.com commit -q -m base
git -C "$R" remote add origin "$R"
git -C "$R" worktree add -q -b feat/x "$T/wt"
mkdir -p "$R/.claude" "$R/sub"
grind() { # <cwd>: a full Step 0 from that directory; sets OUT and RC
  OUT=$(cd "$1" && IDENT_OK=1 GRIND_WT="$T/wt" bash "$STEP0" 12 2>&1)
  RC=$?
}
verdict() { # <label> <want rc> <want marker, or "gone">
  local have=gone
  if [ -e "$MK" ] || [ -L "$MK" ]; then have=$(cat "$MK" 2>/dev/null); fi
  if [ "$RC" = "$2" ] && [ "$have" = "$3" ]; then ok "$1"; else no "$1" "rc=$RC marker=$have out=$OUT"; fi
}
grind "$R"
verdict "no marker: Step 0 proceeds" 0 gone
case "$OUT" in *BASE_SHA=*) ok "  ...through to its last record" ;; *) no "  ...through to its last record" "$OUT" ;; esac
echo "12 $SHA" >"$MK"
grind "$R/sub"
verdict "this PR's marker is withdrawn and Step 0 proceeds" 0 gone
grep -q '"skip-marker-cleared"' "$R/.claude/bypass-log.jsonl" 2>/dev/null \
  && ok "  ...through the audited drain" || no "  ...through the audited drain" "no skip-marker-cleared event"
echo "12 $SHA" >"$MK"
OUT=$(cd "$R" && bash "$STEP0" 12 2>&1); RC=$?
verdict "a Step 0 that is refused later (identity) has already withdrawn the marker" 1 gone
WMK="$T/wt/.claude/pr-grind-clean.local"
mkdir -p "$T/wt/.claude"
echo "12 $SHA" >"$WMK"
grind "$R"
if [ "$RC" = 0 ] && [ ! -e "$WMK" ]; then ok "a marker in another worktree of the clone is withdrawn"; else no "a marker in another worktree of the clone is withdrawn" "rc=$RC out=$OUT"; fi
echo "41 $SHA" >"$WMK"
grind "$R"
if [ "$RC" = 0 ] && [ "$(cat "$WMK")" = "41 $SHA" ]; then ok "  ...but another PR's marker there is left alone"; else no "  ...but another PR's marker there is left alone" "rc=$RC out=$OUT"; fi
rm -f "$WMK"
mkfifo "$WMK"
echo "12 $SHA" >"$MK"
grind "$R"
verdict "  ...an uninspectable one there stops Step 0, after this checkout's is withdrawn" 1 gone
case "$OUT" in *"$T/wt"*) ok "  ...and the message names that worktree" ;; *) no "  ...and the message names that worktree" "$OUT" ;; esac
rm -rf "$T/wt/.claude"
mkdir "$T/shared"
echo "12 $SHA" >"$T/shared/pr-grind-clean.local"
ln -s "$T/shared" "$T/wt/.claude"
grind "$R"
if [ "$RC" = 0 ] && [ -e "$T/shared/pr-grind-clean.local" ]; then ok "  ...a symlinked state dir there, which the gate refuses, is skipped"; else no "  ...a symlinked state dir there, which the gate refuses, is skipped" "rc=$RC out=$OUT"; fi
rm -f "$T/wt/.claude"
mkdir "$T/holder"
git -C "$R" worktree add -q -b gone "$T/holder/gone"
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$T/holder"
  grind "$R"
  chmod 700 "$T/holder"
  verdict "  ...a worktree that cannot be reached stops Step 0" 1 gone
fi
rm -rf "$T/holder/gone"
grind "$R"
verdict "  ...a worktree whose directory is gone does not stop Step 0" 0 gone
git init -q "$T/holder/gone"
mkdir "$T/holder/gone/.claude"
echo "12 $SHA" >"$T/holder/gone/.claude/pr-grind-clean.local"
grind "$R"
if [ "$RC" = 0 ] && [ -e "$T/holder/gone/.claude/pr-grind-clean.local" ]; then ok "  ...a listed path that now holds another clone keeps its marker"; else no "  ...a listed path that now holds another clone keeps its marker" "rc=$RC out=$OUT"; fi
rm -f "$T/holder/gone/.claude/pr-grind-clean.local"
mkfifo "$T/holder/gone/.claude/pr-grind-clean.local"
grind "$R"
if [ "$RC" = 0 ] && [ -p "$T/holder/gone/.claude/pr-grind-clean.local" ]; then ok "  ...even one that cannot be read, which does not stop Step 0"; else no "  ...even one that cannot be read, which does not stop Step 0" "rc=$RC out=$OUT"; fi
rm -rf "$T/holder"
git -C "$R" worktree add -q -b nested "$R/.claude/nested"
rm -rf "$R/.claude/nested"
mkdir -p "$R/.claude/nested/.claude"
echo "12 $SHA" >"$R/.claude/nested/.claude/pr-grind-clean.local"
echo "41 $SHA" >"$MK"
grind "$R"
verdict "  ...a listed path that is now a plain directory does not cost its parent the marker" 0 "41 $SHA"
rm -rf "$R/.claude/nested" "$MK"
git -C "$R" worktree prune
ln -s "$R/sub" "$T/link"
echo "12 $SHA" >"$MK"
grind "$T/link"
verdict "  ...also from a symlink into the checkout" 0 gone
printf '12 %s\r\n' "$SHA" >"$MK"
grind "$R"
verdict "this PR's marker with a CR line end is withdrawn too" 0 gone
printf '41\r\n' >"$MK"
grind "$R"
verdict "another PR's marker with a CR right after the number is left alone" 0 "$(printf '41\r')"
echo "41 $SHA" >"$MK"
grind "$R"
verdict "another PR's marker is left alone" 0 "41 $SHA"
# The drain fails: once because another run of this grind removed the marker first, once for real.
mv "$P/scripts/design-clear.sh" "$T/design-clear.real"
printf 'rm -f .claude/pr-grind-clean.local\nexit 1\n' >"$P/scripts/design-clear.sh"
echo "12 $SHA" >"$MK"
grind "$R"
verdict "a marker another run removed first does not stop Step 0" 0 gone
echo 'exit 1' >"$P/scripts/design-clear.sh"
echo "12 $SHA" >"$MK"
grind "$R"
verdict "  ...but one that is still there after a failed removal does" 1 "12 $SHA"
printf 'rm -f .claude/pr-grind-clean.local\nexit 2\n' >"$P/scripts/design-clear.sh"
echo "12 $SHA" >"$MK"
grind "$R"
verdict "  ...and so does a failure of the removal or its audit entry, even with the marker gone" 1 gone
mv "$T/design-clear.real" "$P/scripts/design-clear.sh"
rm -f "$MK"
# git before 2.36 has no `worktree list -z`. The stub hands everything else to the real git by path.
cat >"$T/bin/git" <<EOF
#!/usr/bin/env bash
[ "\$1 \$2" != "worktree list" ] || exit 129
exec "$(command -v git)" "\$@"
EOF
chmod +x "$T/bin/git"
grind "$R"
rm -f "$T/bin/git"
hash -r
verdict "a git that cannot list the worktrees stops Step 0" 1 gone
case "$OUT" in *"git 2.36 or newer"*) ok "  ...and the message names the git version it needs" ;; *) no "  ...and the message names the git version it needs" "$OUT" ;; esac
echo "12 $SHA" >"$MK"
git -C "$R" add -f .claude/pr-grind-clean.local
grind "$R"
verdict "a tracked marker stops Step 0 and is not deleted" 1 "12 $SHA"
case "$OUT" in *WORKTREE_DIR=*) no "  ...before a worktree is made" "$OUT" ;; *"could not withdraw"*) ok "  ...before a worktree is made" ;; *) no "  ...before a worktree is made" "$OUT" ;; esac
echo "41 $SHA" >"$MK"
grind "$R"
verdict "another PR's tracked marker is left alone" 0 "41 $SHA"
git -C "$R" rm -q -f --cached .claude/pr-grind-clean.local
[ -z "$(git -C "$R" ls-files .claude)" ] || no "test setup: the marker is untracked again" ""
rm -f "$MK"
ln -s "$T/elsewhere" "$MK"
grind "$R"
if [ "$RC" = 1 ] && [ -L "$MK" ]; then ok "a symlinked marker stops Step 0 and is left for inspection"; else no "a symlinked marker stops Step 0 and is left for inspection" "rc=$RC out=$OUT"; fi
rm -f "$MK"
mv "$R/.claude" "$T/state"
ln -s "$T/state" "$R/.claude"
echo "12 $SHA" >"$MK"
grind "$R"
verdict "a symlinked state dir, which the gate refuses, is skipped and nothing behind it is removed" 0 "12 $SHA"
rm -f "$MK" "$R/.claude"
echo "not a dir" >"$R/.claude"
grind "$R"
verdict "a plain file named .claude holds no marker and does not stop Step 0" 0 gone
rm -f "$R/.claude"
mv "$T/state" "$R/.claude"
mkfifo "$MK"
grind "$R"
if [ "$RC" = 1 ] && [ -p "$MK" ]; then ok "a FIFO marker stops Step 0 without blocking"; else no "a FIFO marker stops Step 0 without blocking" "rc=$RC out=$OUT"; fi
rm -f "$MK"
if [ "$(id -u)" != 0 ]; then
  echo "12 $SHA" >"$MK"
  chmod 000 "$MK"
  grind "$R"
  chmod 600 "$MK"
  verdict "an unreadable marker stops Step 0" 1 "12 $SHA"
  chmod 000 "$R/.claude"
  grind "$R"
  chmod 700 "$R/.claude"
  verdict "an unsearchable state dir stops Step 0" 1 "12 $SHA"
fi

echo "════ pr-grind-step0-script: $PASS passed, $FAIL failed ════"
[ "$FAIL" -eq 0 ]
