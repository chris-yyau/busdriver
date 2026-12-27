#!/usr/bin/env bash
# Tests for scripts/pr-grind-check-wait.sh (#1242): pr-grinder Step 1, moved out of
# agents/pr-grinder.md into a script. Stub gh/sleep/timeout on PATH serve fixtures,
# so nothing here touches the network or really waits.
#
# Usage: bash tests/test-pr-grind-check-wait.sh
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/pr-grind-check-wait.sh"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }

T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
# Copies of the script in $T/<dir>/ load the check reader from ../hooks/gate-scripts/lib (#1406).
mkdir -p "$T/hooks/gate-scripts/lib" \
  && cp "$ROOT/hooks/gate-scripts/lib/head-commit-checks.sh" "$T/hooks/gate-scripts/lib/" || exit 1
# gh: "pr view" serves $FX/view (or fails when $FX/view.fail exists); "pr checks --watch"
# prints noise that must stay off stdout. "api graphql" (the commit-pinned check read, #1384)
# answers the n-th call (the last one repeats) with $FX/gql.<n> as written, or else turns
# the <name>\t<bucket> rows of $FX/checks.<n> into CheckRun nodes of the commit asked for;
# with $FX/checks.<n>.rc it prints the rows to stderr and exits with that code. Plain
# "pr checks" (PR-relative, no commit) serves $FX/prchecks, else the same checks.<n> files.
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
pwd -P >> "$FX/pwds"
printf '%s\n' "${GH_REPO-unset}" >> "$FX/ghrepo"
printf '%s\n' "${GH_HOST-unset}" >> "$FX/ghhost"
if [ "${1:-} ${2:-}" = "api graphql" ]; then
  oid="" host=""; prev=""
  for a in "$@"; do
    case "$a" in oid=*) oid="${a#oid=}" ;; esac
    [ "$prev" = --hostname ] && host="$a"; prev="$a"
  done
  printf '%s %s\n' "$host" "$oid" >> "$FX/oids"
  n=$(( $(cat "$FX/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FX/calls"
  while [ "$n" -gt 1 ] && [ ! -e "$FX/checks.$n" ] && [ ! -e "$FX/gql.$n" ]; do n=$((n - 1)); done
  if [ -e "$FX/checks.$n.rc" ]; then cat "$FX/checks.$n" >&2; exit "$(cat "$FX/checks.$n.rc")"; fi
  if [ -e "$FX/gql.$n" ]; then cat "$FX/gql.$n"; exit 0; fi
  jq -Rn --arg oid "$oid" '[inputs | split("\t") | select(length >= 2)
    | {__typename: "CheckRun", id: ("CR" + .[0]), name: .[0], detailsUrl: .[3],
       status: (if .[1] == "pending" then "IN_PROGRESS" else "COMPLETED" end),
       conclusion: ({pass: "SUCCESS", fail: "FAILURE", skipping: "SKIPPED", cancel: "CANCELLED"}[.[1]])}]
    | {data: {repository: {object: {__typename: "Commit", oid: $oid,
        statusCheckRollup: {contexts: {totalCount: length, nodes: ., pageInfo: {hasNextPage: false, endCursor: null}}}}}}}' < "$FX/checks.$n"
  exit 0
fi
case "$*" in
  "repo view --json nameWithOwner,url -q .nameWithOwner + \" \" + .url")
    echo "warning: a diagnostic on stderr" >&2
    r=$(cat "$FX/repo" 2>/dev/null || echo o/r); echo "$r ${GH_URL_HOST:-https://github.com}/$r" ;;
  "pr view 7 -R github.com/o/r --json mergeable,mergeStateStatus,headRefOid")
    echo "warning: a diagnostic on stderr" >&2
    if [ -e "$FX/view.fail" ]; then echo "HTTP 401: Bad credentials" >&2; exit 1; fi
    cat "$FX/view" ;;
  "pr view 7 -R github.com/o/r --json headRefOid -q .headRefOid")
    if [ -e "$FX/head2" ]; then cat "$FX/head2"; else jq -r .headRefOid "$FX/view"; fi ;;
  "pr checks 7 -R github.com/o/r --watch") echo x >> "$FX/watches"; echo "WATCH-NOISE" ;;
  "pr checks 7 -R github.com/o/r")
    echo x >> "$FX/prcalls"
    if [ -e "$FX/prchecks" ]; then cat "$FX/prchecks"; exit 0; fi
    n=$(( $(cat "$FX/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FX/calls"
    while [ "$n" -gt 1 ] && [ ! -e "$FX/checks.$n" ]; do n=$((n - 1)); done
    cat "$FX/checks.$n"
    [ -e "$FX/checks.$n.rc" ] && exit "$(cat "$FX/checks.$n.rc")"
    exit 0 ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
STUB
printf '#!/usr/bin/env bash\necho x >> "$FX/sleeps"\n' > "$T/bin/sleep"
printf '#!/usr/bin/env bash\necho "$1" >> "$FX/timeouts"; shift; exec "$@"\n' > "$T/bin/timeout"
# mktemp as GNU behaves: a relative TMPDIR resolves against the cwd (macOS's falls back silently).
REAL_MKTEMP="$(command -v mktemp)" || exit 1
printf '#!/usr/bin/env bash\ncase "${TMPDIR:-/}" in /*) exec %q "$@" ;; esac\nexit 1\n' "$REAL_MKTEMP" > "$T/bin/mktemp"
chmod +x "$T/bin/gh" "$T/bin/sleep" "$T/bin/timeout" "$T/bin/mktemp"

row() { printf '%s\t%s\t1s\thttps://x\n' "$1" "$2"; }
# fresh <lock-json or ""> <view-json>: new repo dir + fixture dir, exported as REPO/FX.
# The lock is committed, and a view that is one JSON object gets the commit as its
# headRefOid (#1278); a malformed view is served as written.
fresh() {
  REPO="$(mktemp -d "$T/repo.XXXX")" || exit 1
  git init -q "$REPO" || exit 1; FX="$(mktemp -d "$T/fx.XXXX")" || exit 1; export FX
  if [ -n "$1" ]; then mkdir -p "$REPO/.github"; printf '%s' "$1" > "$REPO/.github/required-checks.lock"; fi
  git -C "$REPO" add -A && git -C "$REPO" -c user.name=t -c user.email=t@t -c commit.gpgSign=false commit -q --allow-empty -m init || exit 1
  HEAD_OID="$(git -C "$REPO" rev-parse HEAD)" || exit 1
  if printf '%s' "$2" | jq -e 'type == "object"' >/dev/null 2>&1; then
    printf '%s' "$2" | jq -c --arg h "$HEAD_OID" '. + {headRefOid: $h}' > "$FX/view" || exit 1
  else
    printf '%s' "$2" > "$FX/view"
  fi
}
CLEAN='{"mergeable":"MERGEABLE","mergeStateStatus":"BLOCKED"}'
LOCK='{"required":[{"name":"shellcheck"}]}'
run() { OUT="$(PATH="$T/bin:$PATH" bash "$SCRIPT" "$@" 2>"$T/err")"; RC=$?; }
sleeps() { if [ -e "$FX/sleeps" ]; then wc -l < "$FX/sleeps" | tr -d ' '; else echo 0; fi; }
expect() { # <label> <want-rc> <grep -x pattern>...
  local label="$1" want="$2"; shift 2
  if [ "$RC" -ne "$want" ]; then no "$label" "rc=$RC want $want out=$OUT"; return; fi
  for p in "$@"; do
    if ! printf '%s\n' "$OUT" | grep -qxE "$p"; then no "$label" "missing [$p] in: $OUT"; return; fi
  done
  ok "$label"
}

echo "== arguments"
fresh "$LOCK" "$CLEAN"
run; expect "no PR number" 2
run x o/r "$REPO"; expect "non-numeric PR number" 2
run 7 "o r" "$REPO"; expect "malformed OWNER/REPO" 2
run 7 o/r; expect "REPO_DIR omitted" 2
run 7 o/r ""; expect "an empty REPO_DIR is exit 14 (missing worktree)" 14
run 7 o/r repo; expect "relative REPO_DIR" 2
run 7 o/r "$T/nope"; expect "REPO_DIR not a directory is exit 14" 14
mkdir -p "$T/locked" && chmod 000 "$T/locked" || exit 1
if [ -x "$T/locked" ]; then ok "unsearchable REPO_DIR (skipped: running as root)"
else run 7 o/r "$T/locked"; expect "an unsearchable REPO_DIR is exit 14" 14; fi
chmod 755 "$T/locked"

echo "== gh runs in the checkout"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
run 7 o/r "$REPO"; expect "a green run" 0 'FAILED=0'
if [ "$(sort -u "$FX/pwds")" = "$(cd "$REPO" && pwd -P)" ]; then ok "every gh call ran in the checkout (repo and host come from its remote)"
else no "every gh call ran in the checkout" "$(sort -u "$FX/pwds")"; fi

fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(GH_REPO=evil/repo PATH="$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "an inherited GH_REPO" 0 'FAILED=0'
seen="$(sort -u "$FX/ghrepo" 2>&1)"
if [ "$seen" = unset ]; then ok "gh never sees an inherited GH_REPO"; else no "gh never sees an inherited GH_REPO" "$seen"; fi
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(GH_HOST=evil.example PATH="$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "an inherited GH_HOST" 0 'FAILED=0'
seen="$(sort -u "$FX/ghhost" 2>&1)"
if [ "$seen" = unset ]; then ok "gh never sees an inherited GH_HOST"; else no "gh never sees an inherited GH_HOST" "$seen"; fi
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
mkdir -p "$REPO/relbin" && printf '#!/usr/bin/env bash\ntouch %s\n' "'$T/relshadow'" > "$REPO/relbin/gh" && chmod +x "$REPO/relbin/gh" || exit 1
mkdir -p "$T/relbin" && cp "$REPO/relbin/gh" "$T/relbin/gh" || exit 1
OUT="$(cd "$T" && PATH="relbin:$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a relative PATH entry naming a directory" 0 'FAILED=0'
[ ! -e "$T/relshadow" ] && ok "no gh from a relative PATH entry ran" || no "no gh from a relative PATH entry ran"

fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; OTHER="$(mktemp -d "$T/other.XXXX")" && git init -q "$OTHER" || exit 1
OUT="$(GIT_DIR="$OTHER/.git" GIT_WORK_TREE="$OTHER" GIT_COMMON_DIR="$OTHER/.git" PATH="$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "an inherited GIT_DIR/GIT_WORK_TREE does not redirect the worktree check" 0 'FAILED=0'

echo "== the checkout must hold the PR head and its lock (#1278)"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
jq -c '.headRefOid = "0123456789abcdef0123456789abcdef01234567"' "$FX/view" > "$FX/view.new" && mv "$FX/view.new" "$FX/view" || exit 1
run 7 o/r "$REPO"; expect "a checkout behind the PR head is exit 17" 17
[ ! -e "$FX/calls" ] && ok "no check is counted from a stale checkout" || no "no check is counted from a stale checkout"
fresh "$LOCK" "$CLEAN"; { row shellcheck fail; row other pass; } > "$FX/checks.1"
printf '%s' '{"required":[{"name":"other"}]}' > "$REPO/.github/required-checks.lock" || exit 1
run 7 o/r "$REPO"; expect "a lock edited in the checkout is ignored: the PR head's lock decides" 0 'FAILED=1' 'MODE=required'
fresh "" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
mkdir -p "$REPO/.github" && printf '%s' "$LOCK" > "$REPO/.github/required-checks.lock" || exit 1
run 7 o/r "$REPO"; expect "an untracked lock in the checkout is ignored" 0 'MODE=all'
fresh "" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
mkdir -p "$REPO/.github" && ln -s ../lockdata "$REPO/.github/required-checks.lock" && printf '%s' "$LOCK" > "$REPO/lockdata" || exit 1
git -C "$REPO" add -A && git -C "$REPO" -c user.name=t -c user.email=t@t -c commit.gpgSign=false commit -q -m link || exit 1
jq -c --arg h "$(git -C "$REPO" rev-parse HEAD)" '.headRefOid = $h' "$FX/view" > "$FX/view.new" && mv "$FX/view.new" "$FX/view" || exit 1
run 7 o/r "$REPO"; expect "a committed symlink lock is exit 14" 14
fresh "" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
mkdir -p "$REPO/meta" && printf '%s' "$LOCK" > "$REPO/meta/required-checks.lock" && ln -s meta "$REPO/.github" || exit 1
git -C "$REPO" add -A && git -C "$REPO" -c user.name=t -c user.email=t@t -c commit.gpgSign=false commit -q -m link || exit 1
jq -c --arg h "$(git -C "$REPO" rev-parse HEAD)" '.headRefOid = $h' "$FX/view" > "$FX/view.new" && mv "$FX/view.new" "$FX/view" || exit 1
run 7 o/r "$REPO"; expect "a committed .github symlink is exit 14" 14
fresh "" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
mkdir -p "$REPO/.github" && head -c 70000 /dev/zero | tr '\0' ' ' > "$REPO/.github/required-checks.lock" || exit 1
git -C "$REPO" add -A && git -C "$REPO" -c user.name=t -c user.email=t@t -c commit.gpgSign=false commit -q -m big || exit 1
jq -c --arg h "$(git -C "$REPO" rev-parse HEAD)" '.headRefOid = $h' "$FX/view" > "$FX/view.new" && mv "$FX/view.new" "$FX/view" || exit 1
run 7 o/r "$REPO"; expect "a lock over 64 KiB is exit 14" 14
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(umask 0400; PATH="$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>/dev/null)"; RC=$?
expect "an inherited umask 0400 still leaves the copied lock readable" 0 'MODE=required'
fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"
echo 0123456789abcdef0123456789abcdef01234567 > "$FX/head2"
run 7 o/r "$REPO"; expect "a moved head is exit 17 even while checks are pending" 17
[ "$(sleeps)" = 0 ] && ok "a moved head exits before the first 60s wait" || no "a moved head exits before the first 60s wait" "sleeps=$(sleeps)"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; echo null > "$FX/head2"
run 7 o/r "$REPO"; expect "a re-read head that is not an OID is exit 11, not a move" 11
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
TMPDIR=rel-tmp-$$ run 7 o/r "$REPO"; expect "a relative TMPDIR falls back to /tmp" 0 'FAILED=0'
fresh "$LOCK" "$CLEAN"; { row shellcheck fail; row other pass; } > "$FX/checks.1"
REAL="$(git -C "$REPO" rev-parse HEAD)" || exit 1
printf '%s' '{"required":[{"name":"other"}]}' > "$REPO/.github/required-checks.lock" || exit 1
git -C "$REPO" -c user.name=t -c user.email=t@t -c commit.gpgSign=false commit -qam swap && git -C "$REPO" replace "$REAL" HEAD && git -C "$REPO" reset -q --hard "$REAL" || exit 1
run 7 o/r "$REPO"; expect "a refs/replace swap does not change the PR head's lock" 0 'FAILED=1' 'MODE=required'
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
echo 0123456789abcdef0123456789abcdef01234567 > "$FX/head2"
run 7 o/r "$REPO"; expect "a PR head that moves while the checks are counted is exit 17" 17
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
jq -c 'del(.headRefOid)' "$FX/view" > "$FX/view.new" && mv "$FX/view.new" "$FX/view" || exit 1
run 7 o/r "$REPO"; expect "a view without headRefOid is exit 11" 11

echo "== the checkout must be OWNER/REPO"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; echo fork/r > "$FX/repo"
run 7 o/r "$REPO"; expect "a checkout whose gh default repo differs is exit 14" 14
[ ! -e "$FX/calls" ] && ok "no PR query against the wrong repository" || no "no PR query against the wrong repository"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; echo o/r > "$FX/repo"
OUT="$(GH_URL_HOST=https://ghe.example PATH="$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
if [ "$RC" -eq 11 ] && grep -q "unexpected: pr view 7 -R ghe.example/o/r" "$T/err"; then ok "every PR query is pinned to gh's own host"
else no "every PR query is pinned to gh's own host" "rc=$RC out=$OUT"; fi
OUT="$(GH_URL_HOST=ssh://x PATH="$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a non-https repo URL is exit 11" 11
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; echo O/R > "$FX/repo"
run 7 o/r "$REPO"
if grep -q "unexpected: pr view 7 -R github.com/O/R" "$T/err"; then ok "the repository match ignores case"
else no "the repository match ignores case" "rc=$RC out=$OUT"; fi

fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; mkdir -p "$REPO/sub" || exit 1
run 7 o/r "$REPO/sub"; expect "a subdirectory of the worktree is exit 14" 14
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; rm -rf "$REPO/.git"
run 7 o/r "$REPO"; expect "a directory outside any worktree is exit 14" 14

echo "== Phase 0: merge state"
fresh "$LOCK" "$CLEAN"; : > "$FX/view.fail"
run 7 o/r "$REPO"; expect "gh pr view failure is exit 11" 11
if grep -q "HTTP 401: Bad credentials" "$T/err"; then ok "gh pr view's stderr error is passed through"; else no "gh pr view's stderr error is passed through" "$(cat "$T/err")"; fi
if printf '%s\n' "$OUT" | grep -q "Unable to determine PR #7 merge state"; then ok "the exit-11 diagnostic names the undetermined merge state"; else no "the exit-11 diagnostic names the undetermined merge state" "$OUT"; fi
[ ! -e "$FX/calls" ] && ok "no check query after a view failure" || no "no check query after a view failure"
fresh "$LOCK" '{"mergeable":"CONFLICTING","mergeStateStatus":"BLOCKED"}'
run 7 o/r "$REPO"; expect "mergeable=CONFLICTING is exit 10" 10
fresh "$LOCK" '{"mergeable":"UNKNOWN","mergeStateStatus":"DIRTY"}'
run 7 o/r "$REPO"; expect "mergeStateStatus=DIRTY is exit 10" 10
fresh "$LOCK" 'not json'
run 7 o/r "$REPO"; expect "an unparseable merge state is exit 11" 11
[ ! -e "$FX/calls" ] && ok "no check query after an unparseable merge state" || no "no check query after an unparseable merge state"
fresh "$LOCK" '{"mergeable":"MERGEABLE"}'
run 7 o/r "$REPO"; expect "a missing mergeStateStatus is exit 11" 11
fresh "$LOCK" '{"mergeable":"CONFLICTING","mergeStateStatus":null}'
run 7 o/r "$REPO"; expect "CONFLICTING with a null mergeStateStatus is still exit 10" 10
fresh "$LOCK" '{"mergeable":null,"mergeStateStatus":"DIRTY"}'
run 7 o/r "$REPO"; expect "DIRTY with a null mergeable is still exit 10" 10
fresh "$LOCK" "$CLEAN garbage"
run 7 o/r "$REPO"; expect "a clean object followed by malformed text is exit 11" 11
[ ! -e "$FX/watches" ] && ok "no --watch after trailing malformed text" || no "no --watch after trailing malformed text"
fresh "$LOCK" "$CLEAN$CLEAN"
run 7 o/r "$REPO"; expect "two merge-state objects are exit 11" 11
fresh "$LOCK" '{"mergeable":"unexpected value","mergeStateStatus":"DIRTY"}'
run 7 o/r "$REPO"; expect "DIRTY beside a mergeable with a space is exit 10" 10
fresh "$LOCK" '{"mergeable":"unexpected value","mergeStateStatus":"CLEAN"}'
run 7 o/r "$REPO"; expect "a mergeable that is not an enum token is exit 11" 11
fresh "$LOCK" '{"mergeable":["MERGEABLE"],"mergeStateStatus":"CLEAN"}'
run 7 o/r "$REPO"; expect "a non-string mergeable is exit 11" 11
fresh "$LOCK" '{"mergeable":"CONFLICTING\n","mergeStateStatus":"CLEAN"}'
run 7 o/r "$REPO"; expect "a mergeable with a trailing newline is exit 11" 11
fresh "$LOCK" '{"mergeable":"DIRTY","mergeStateStatus":"CONFLICTING"}'
run 7 o/r "$REPO"; expect "values swapped between the fields are exit 11" 11
fresh "$LOCK" '{"mergeable":"UNKNOWN","mergeStateStatus":"UNKNOWN"}'; row shellcheck pass > "$FX/checks.1"
run 7 o/r "$REPO"; expect "UNKNOWN in both fields proceeds" 0 'FAILED=0'

echo "== Phase 2/2.5: counts"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
run 7 o/r "$REPO"; expect "all required pass" 0 'FAILED=0' 'PENDING=0' 'MODE=required' 'KEPT=1' 'ADVISORY_FAILED=0' 'WATCH_RC=0'
[ "$(wc -l < "$FX/watches" 2>/dev/null | tr -d ' ')" = 1 ] && ok "Phase 1 ran --watch once" || no "Phase 1 ran --watch once"
[ "$(cat "$FX/timeouts" 2>/dev/null)" = 900 ] && ok "the --watch ran under timeout 900" || no "the --watch ran under timeout 900" "$(cat "$FX/timeouts" 2>/dev/null)"
printf '%s\n' "$OUT" | grep -q '^FAILED_ROW=' && no "no FAILED_ROW when green" "$OUT" || ok "no FAILED_ROW when green"
printf '%s\n' "$OUT" | grep -q 'WATCH-NOISE' && no "--watch output stays off stdout" "$OUT" || ok "--watch output stays off stdout"

fresh "$LOCK" "$CLEAN"; row shellcheck fail > "$FX/checks.1"
run 7 o/r "$REPO"; expect "a failing required check" 0 'FAILED=1' 'FAILED_ROW=shellcheck	fail		https://x'

fresh "$LOCK" "$CLEAN"; { row shellcheck pass; row CodeScene fail; } > "$FX/checks.1"
run 7 o/r "$REPO"; expect "CodeScene failing is advisory only" 0 'FAILED=0' 'ADVISORY_FAILED=1'

fresh "" "$CLEAN"; : > "$FX/checks.1"
run 7 o/r "$REPO"; expect "no lock and no rows (KEPT=0) never reads as clean" 0 'FAILED=1' 'KEPT=0'

echo "== Phase 2: pending retries"
fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; row shellcheck pass > "$FX/checks.2"
run 7 o/r "$REPO"; expect "pending then pass" 0 'FAILED=0' 'PENDING=0'
[ "$(sleeps)" = 1 ] && ok "one 60s wait before the pass" || no "one 60s wait before the pass" "sleeps=$(sleeps)"

fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"
run 7 o/r "$REPO"; expect "still pending after 25 retries is exit 13" 13 '❌ 1 required checks still pending after 25 retries. Cannot proceed.'
[ "$(sleeps)" = 25 ] && ok "25 waits before giving up" || no "25 waits before giving up" "sleeps=$(sleeps)"
# #1280: workers copy the Bash timeout that agents/pr-grinder.md documents. It must cover this
# longest run plus 5 minutes for the queries and the grace wait, within the Bash tool's 60-minute limit.
DOC_MS="$(sed -nE 's/^Run as one Bash call \(timeout at least ([0-9]+) ms:.*/\1/p' "$ROOT/agents/pr-grinder.md")"
NEED_MS=$(( ($(cat "$FX/timeouts") + $(sleeps) * 60 + 300) * 1000 ))
if [ "${DOC_MS:-0}" -ge "$NEED_MS" ] && [ "${DOC_MS:-0}" -le 3600000 ]; then ok "the documented Bash timeout covers the longest wait"
else no "the documented Bash timeout covers the longest wait" "documented=${DOC_MS:-none} need=$NEED_MS"; fi

fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; echo 8 > "$FX/checks.1.rc"
run 7 o/r "$REPO"; expect "a check query that exits non-zero is exit 12 even with rows printed" 12

echo "== gh pr checks failure"
fresh "$LOCK" "$CLEAN"; echo "failed to connect to api.github.com" > "$FX/checks.1"; echo 1 > "$FX/checks.1.rc"
run 7 o/r "$REPO"; expect "an error mentioning 'fail' is exit 12, not a check row" 12
[ "$(sleeps)" = 0 ] && ok "no pending retries on a gh failure" || no "no pending retries on a gh failure" "sleeps=$(sleeps)"

fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; echo "rate limited" > "$FX/checks.2"; echo 1 > "$FX/checks.2.rc"
run 7 o/r "$REPO"; expect "a gh failure on a retry query is exit 12" 12

echo "== one snapshot, and a query after the last wait"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"; row shellcheck pending > "$FX/checks.2"
run 7 o/r "$REPO"; expect "counts come from the snapshot that showed nothing pending" 0 'FAILED=0' 'PENDING=0'
[ "$(cat "$FX/calls")" = 1 ] && ok "one check query when nothing is pending" || no "one check query when nothing is pending" "calls=$(cat "$FX/calls")"
fresh "$LOCK" "$CLEAN"; row shellcheck pending > "$FX/checks.1"; row shellcheck pass > "$FX/checks.26"
run 7 o/r "$REPO"; expect "a check that passes during the last wait is seen" 0 'FAILED=0' 'PENDING=0'
[ "$(sleeps)" = 25 ] && ok "25 waits, then the 26th query" || no "25 waits, then the 26th query" "sleeps=$(sleeps)"

echo "== helper missing"
mkdir -p "$T/lone" && cp "$SCRIPT" "$T/lone/" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/lone/pr-grind-check-wait.sh" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a missing relevant-check-status.sh is exit 15" 15

echo "== checkout Python modules"
# The helper parses with python3 -c; run from the checkout, a planted json.py would load.
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
printf 'open(%s, "w").write("x")\nraise SystemExit(3)\n' "'$T/planted'" > "$REPO/json.py"
cp "$REPO/json.py" "$REPO/re.py"
run 7 o/r "$REPO"; expect "a planted json.py/re.py in the checkout does not run" 0 'FAILED=0' 'KEPT=1'
[ ! -e "$T/planted" ] && ok "no planted module executed" || no "no planted module executed"

echo "== relative invocation"
# The checkout carries a decoy helper that reports green; the real one must run.
fresh "$LOCK" "$CLEAN"; row shellcheck fail > "$FX/checks.1"
mkdir -p "$REPO/scripts" && printf '#!/usr/bin/env bash\necho "0 0 required 1"\n' > "$REPO/scripts/relevant-check-status.sh" || exit 1
OUT="$(cd "$ROOT" && PATH="$T/bin:$PATH" bash scripts/pr-grind-check-wait.sh 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a relative call ignores the checkout's own relevant-check-status.sh" 0 'FAILED=1'

echo "== helper's reserved failure line"
mkdir -p "$T/crash" && cp "$SCRIPT" "$T/crash/" || exit 1
printf '#!/usr/bin/env bash\necho "1 0 all 0"\n' > "$T/crash/relevant-check-status.sh" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/crash/pr-grind-check-wait.sh" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "the helper's '1 0 all 0' failure line is exit 15" 15

echo "== malformed helper header"
mkdir -p "$T/bad" && cp "$SCRIPT" "$T/bad/" || exit 1
printf '#!/usr/bin/env bash\necho "0 unknown required 1"\n' > "$T/bad/relevant-check-status.sh" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/bad/pr-grind-check-wait.sh" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a malformed count header is exit 15" 15
printf '#!/usr/bin/env bash\necho "0 999999999999999999999999 all 1"\n' > "$T/bad/relevant-check-status.sh" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/bad/pr-grind-check-wait.sh" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "an oversized count is exit 15" 15
[ ! -e "$FX/sleeps" ] && ok "no wait on a malformed header" || no "no wait on a malformed header"

echo "== helper exits non-zero after a green line"
mkdir -p "$T/liar" && cp "$SCRIPT" "$T/liar/" || exit 1
printf '#!/usr/bin/env bash\necho "0 0 required 1"\nexit 1\n' > "$T/liar/relevant-check-status.sh" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/bin:$PATH" bash "$T/liar/pr-grind-check-wait.sh" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a helper that prints green and then fails is exit 15" 15
printf '%s\n' "$OUT" | grep -q '^FAILED=' && no "no counts from a failing helper" "$OUT" || ok "no counts from a failing helper"

echo "== inherited CDPATH"
mkdir -p "$T/decoy/scripts"
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(cd "$ROOT" && CDPATH="$T/decoy" PATH="$T/bin:$PATH" bash scripts/pr-grind-check-wait.sh 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "CDPATH does not redirect the helper lookup" 0 'FAILED=0' 'KEPT=1'

echo "== PATH and tool lookup"
BASH_BIN="$(command -v bash)" || exit 1
mkdir -p "$T/empty"
OUT="$(PATH="relbin" "$BASH_BIN" "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a PATH with no absolute directory is exit 16" 16 '❌ PATH has no absolute directory'
OUT="$(PATH="$T/empty" "$BASH_BIN" "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "gh missing from PATH is exit 16" 16 '❌ gh not found on PATH'
# A PATH with every tool the run needs except timeout(1): symlinks, not the system dirs.
mkdir -p "$T/nt" && cp "$T/bin/gh" "$T/bin/sleep" "$T/nt/" || exit 1
for t in bash env git python3 jq awk sed grep tail head cat tr dirname sort wc mktemp mkdir rm; do
  p="$(command -v "$t")" || continue
  ln -s "$p" "$T/nt/$t" || exit 1
done
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/nt" "$BASH_BIN" "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "without timeout(1) the skipped wait is reported" 0 'FAILED=0' 'WATCH_RC=skipped'
[ ! -e "$FX/watches" ] && ok "no --watch without timeout(1)" || no "no --watch without timeout(1)"
mkdir -p "$T/t126" && printf '#!/usr/bin/env bash\nexit 126\n' > "$T/t126/timeout" && chmod +x "$T/t126/timeout" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/t126:$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a watch that timeout(1) cannot launch reports its exit" 0 'FAILED=0' 'WATCH_RC=126'
mkdir -p "$T/t137" && printf '#!/usr/bin/env bash\nexit 137\n' > "$T/t137/timeout" && chmod +x "$T/t137/timeout" || exit 1
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
OUT="$(PATH="$T/t137:$T/bin:$PATH" bash "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a killed watch reports its exit" 0 'FAILED=0' 'WATCH_RC=137'

echo "== the checkout is never entered"
# A checkout-local gh reached through a relative PATH entry must not run.
fresh "$LOCK" "$CLEAN"; row shellcheck pass > "$FX/checks.1"
printf '#!/usr/bin/env bash\ntouch %s\n' "'$T/shadowed'" > "$REPO/gh" && chmod +x "$REPO/gh" || exit 1
# A direct call from inside the checkout.
BASH_BIN="$(command -v bash)" || exit 1   # resolved here, outside the checkout
OUT="$(cd "$REPO" && PATH=".:$T/bin:$PATH" "$BASH_BIN" "$SCRIPT" 7 o/r "$REPO" 2>"$T/err")"; RC=$?
expect "a direct call from the checkout with a relative PATH entry" 0 'FAILED=0'
[ ! -e "$T/shadowed" ] && ok "the checkout's gh never ran (direct call)" || no "the checkout's gh never ran (direct call)"
# The worker's documented Step 1 block itself, extracted from agents/pr-grinder.md so its
# heredoc plumbing runs, started from inside a checkout whose path has a space and a quote.
WT="$T/it's a & repo" && git init -q "$WT" && mkdir -p "$WT/.github" && cp "$REPO/.github/required-checks.lock" "$WT/.github/" || exit 1
cp "$REPO/gh" "$WT/gh" || exit 1
git -C "$WT" add .github && git -C "$WT" -c user.name=t -c user.email=t@t -c commit.gpgSign=false commit -q -m init || exit 1
jq -c --arg h "$(git -C "$WT" rev-parse HEAD)" '.headRefOid = $h' "$FX/view" > "$FX/view.new" && mv "$FX/view.new" "$FX/view" || exit 1
BLOCK="$(awk '/^### Step 1 /{s=1} s && /^```bash$/{f=1; next} f && /^```$/{exit} f' "$ROOT/agents/pr-grinder.md")"
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2+: '&' in $WT would expand
BLOCK="${BLOCK//"<WORKTREE_DIR>"/$WT}"; BLOCK="${BLOCK//"<PR_NUMBER>"/7}"
BLOCK="${BLOCK//"<OWNER>"/o}"; BLOCK="${BLOCK//"<REPO>"/r}"
: > "$FX/pwds"
# An exported function that would run inside the script if bash imported it (no -p).
# shellcheck disable=SC2329  # invoked indirectly: exported to the script's bash
command() { case "${BASH_SOURCE[1]:-}" in *pr-grind-check-wait.sh|*relevant-check-status.sh) : > "$IMPORTED" ;; esac; builtin command "$@"; }
IMPORTED="$T/imported"; export IMPORTED; export -f command
# A BASH_ENV startup file that would run inside the script or the classifier it starts. The outer
# bash -c is the worker's session shell, outside this boundary by ADR 0026, so the probe ignores it.
BASHENV_MARKER="$T/bashenv"; export BASHENV_MARKER
printf '%s\n' 'case "$0" in *pr-grind-check-wait.sh|*relevant-check-status.sh) : > "$BASHENV_MARKER" ;; esac' > "$T/startup"
OUT="$(cd "$WT" && BASH_ENV="$T/startup" CLAUDE_PLUGIN_ROOT="$ROOT" PATH=".:$T/bin:$PATH" bash -c "$BLOCK" 2>"$T/err")"; RC=$?
unset -f command
expect "the documented Step 1 block delivers the worktree path intact" 0 'FAILED=0' 'CHECK_WAIT_RC=0'
[ "$(sort -u "$FX/pwds")" = "$(cd "$WT" && pwd -P)" ] && ok "gh ran in the exact worktree path" || no "gh ran in the exact worktree path" "$(sort -u "$FX/pwds")"
[ ! -e "$T/shadowed" ] && ok "the checkout's gh never ran" || no "the checkout's gh never ran"
[ ! -e "$T/imported" ] && ok "no exported function runs in the script or the classifier (bash -p)" || no "no exported function runs in the script or the classifier (bash -p)"
if [ ! -e "$T/bashenv" ]; then ok "no BASH_ENV startup file runs in the script or the classifier"; else no "no BASH_ENV startup file runs in the script or the classifier"; fi

echo "== the checks are read for the PR head commit (#1384)"
# The PR-relative view (gh pr checks) is green, as it would be while the head sits on
# another commit B; the head commit A's own checks fail. Both head reads see A.
fresh "$LOCK" "$CLEAN"; row shellcheck fail > "$FX/checks.1"; row shellcheck pass > "$FX/prchecks"
run 7 o/r "$REPO"; expect "the head commit's own failing check counts, not the PR-relative view" 0 'FAILED=1' 'FAILED_ROW=shellcheck	fail	.*'
[ ! -e "$FX/prcalls" ] && ok "no PR-relative gh pr checks read is counted" || no "no PR-relative gh pr checks read is counted"
if [ "$(sort -u "$FX/oids" 2>/dev/null)" = "github.com $HEAD_OID" ]; then ok "every check read names the head commit on gh's own host"
else no "every check read names the head commit on gh's own host" "$(cat "$FX/oids" 2>/dev/null)"; fi
# gql <file> <oid> <nodes-json> [hasNextPage]: one page of the commit's check contexts.
# [totalCount] defaults to this page's node count.
gql() { jq -cn --arg oid "$2" --argjson n "$3" --argjson more "${4:-false}" --argjson tc "${5:-null}" \
  '{data: {repository: {object: {__typename: "Commit", oid: $oid, statusCheckRollup: {contexts: {totalCount: ($tc // ($n | length)), nodes: $n, pageInfo: {hasNextPage: $more, endCursor: "c1"}}}}}}}' > "$1"; }
# cr <name> <status> <conclusion or ''>: one CheckRun node.
cr() { jq -cn --arg n "$1" --arg s "$2" --arg c "$3" \
  '{__typename: "CheckRun", id: "CR_\($n)_\($s)_\($c)_\(now)", name: $n, status: $s, conclusion: (if $c == "" then null else $c end), detailsUrl: "https://x"}'; }
# The rollup holds only the latest attempt of each job, so two nodes with one name are two
# jobs (a matrix with a constant name, or one workflow run for two events): both count.
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED FAILURE),$(cr shellcheck COMPLETED SUCCESS)]"
run 7 o/r "$REPO"; expect "a passing job does not hide a same-named failing job" 0 'FAILED=1' 'KEPT=2'
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS),$(cr shellcheck QUEUED '')]"
run 7 o/r "$REPO"; expect "a queued same-named job keeps the wait going" 13
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED '')]"
run 7 o/r "$REPO"; expect "a completed run with no conclusion is pending" 13
for s in TIMED_OUT ACTION_REQUIRED STARTUP_FAILURE; do
  fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED $s)]"
  run 7 o/r "$REPO"
  case "$s" in STARTUP_FAILURE) expect "conclusion $s is pending, as gh reads it" 13 ;; *) expect "conclusion $s is a failure" 0 'FAILED=1' ;; esac
done
fresh '{"required":[{"name":"ci/ext"}]}' "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"StatusContext","id":"N1","context":"ci/ext","state":"ERROR","targetUrl":"https://x"}]'
run 7 o/r "$REPO"; expect "a commit status in ERROR is a failure" 0 'FAILED=1' 'FAILED_ROW=ci/ext	fail	.*'
fresh '{"required":[{"name":"ci/ext"}]}' "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"StatusContext","id":"N1","context":"ci/ext","state":"EXPECTED","targetUrl":"https://x"}]'
run 7 o/r "$REPO"; expect "an EXPECTED commit status is pending" 13
fresh '{"required":[{"name":"shellcheck"},{"name":"other"}]}' "$CLEAN"
gql "$T/p1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]" true 2
gql "$T/p2" "$HEAD_OID" "[$(cr other COMPLETED FAILURE)]" false 2
cat "$T/p1" "$T/p2" > "$FX/gql.1"
run 7 o/r "$REPO"; expect "rows from every page are counted" 0 'FAILED=1' 'KEPT=2' 'FAILED_ROW=other	fail	.*'
fresh "$LOCK" "$CLEAN"
gql "$T/p1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]" true 3
gql "$T/p2" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]" false 3
cat "$T/p1" "$T/p2" > "$FX/gql.1"
run 7 o/r "$REPO"; expect "pages whose nodes fall short of totalCount are exit 12" 12
[ "$(cat "$FX/calls")" = 2 ] && ok "a failed check read is retried once, not more" || no "a failed check read is retried once, not more" "$(cat "$FX/calls")"
gql "$FX/gql.2" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]"; rm -f "$FX/calls"
run 7 o/r "$REPO"; expect "a rollup that changed between pages is read again, not exit 12" 0 'FAILED=0' 'KEPT=1'
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" "[$(cr "$(printf 'shellcheck\033[2K')" COMPLETED FAILURE)]"
run 7 o/r "$REPO"; expect "an escape sequence in a name does not reach FAILED_ROW" 13
if grep -q "$(printf '\033')" <<<"$OUT"; then no "no raw escape character in the output" "$OUT"; else ok "no raw escape character in the output"; fi
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" "[$(cr "$(printf 'x\nshellcheck\tpass')" COMPLETED FAILURE)]"
run 7 o/r "$REPO"; expect "a newline or tab in a check name cannot forge a row" 13
fresh '{"required":[{"name":"unit test"}]}' "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" "[$(cr "$(printf 'unit\ttest')" COMPLETED SUCCESS)]"
run 7 o/r "$REPO"; expect "a passing name with a tab cannot stand in for a required name" 0 'FAILED=1'
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"CheckRun","id":"N1","name":"shellcheck","status":"SUCCESS","conclusion":"FAILURE","state":"SUCCESS"}]'
run 7 o/r "$REPO"; expect "an unfinished CheckRun is pending whatever its status or stray state says" 13
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"CheckRun","id":"N1","name":"shellcheck","status":"COMPLETED","conclusion":"FAILURE","state":"SUCCESS"}]'
run 7 o/r "$REPO"; expect "a stray state does not override a CheckRun's conclusion" 0 'FAILED=1'
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"StatusContext","id":"N1","context":"ci/ext","state":"SUCCESS","name":"shellcheck"}]'
run 7 o/r "$REPO"; expect "a StatusContext counts under its context, not a stray name" 13
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"StatusContext","id":"N1","context":"shellcheck","state":"SKIPPED"}]'
run 7 o/r "$REPO"; expect "a StatusContext state outside its own values is pending" 13
fresh "$LOCK" "$CLEAN"
gql "$T/p1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS | jq -c '.id = "A"')]" true 2
cp "$T/p1" "$T/p2" && jq -c '.data.repository.object.statusCheckRollup.contexts.pageInfo.hasNextPage = false' "$T/p1" > "$T/p2" || exit 1
cat "$T/p1" "$T/p2" > "$FX/gql.1"
run 7 o/r "$REPO"; expect "one node served on two pages is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS | jq -c 'del(.id)')]"
run 7 o/r "$REPO"; expect "a node without an id is exit 12" 12
for bad in null '{"__typename":"CheckRun","status":"COMPLETED"}' '{"__typename":"StatusContext","context":"ci/ext"}' \
    '{"__typename":"Other","name":"x","status":"COMPLETED"}' '{"__typename":"CheckRun","name":"","status":"COMPLETED","conclusion":"FAILURE"}' \
    '{"__typename":"StatusContext","context":"","state":"FAILURE"}' '{"__typename":"CheckRun","name":"x","status":"COMPLETED","conclusion":{}}' \
    '{"__typename":"CheckRun","name":"x","status":"COMPLETED"}'; do
  fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS),$bad]"
  run 7 o/r "$REPO"; expect "a malformed check node is exit 12: $bad" 12
done
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" '[]'
jq -c 'del(.data.repository.object.statusCheckRollup)' "$FX/gql.1" > "$T/g" && mv "$T/g" "$FX/gql.1" || exit 1
run 7 o/r "$REPO"; expect "a commit object with no statusCheckRollup field is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]"
jq -c '.data.repository.object.__typename = "Tree"' "$FX/gql.1" > "$T/g" && mv "$T/g" "$FX/gql.1" || exit 1
run 7 o/r "$REPO"; expect "an object that is not a Commit is exit 12" 12
fresh "$LOCK" "$CLEAN"
gql "$FX/gql.1" "$HEAD_OID" '[{"__typename":"CheckRun","id":"","name":"shellcheck","status":"COMPLETED","conclusion":"SUCCESS","detailsUrl":"https://x"}]'
run 7 o/r "$REPO"; expect "a node with an empty id is exit 12" 12
fresh "$LOCK" "$CLEAN"
gql "$T/p1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]" true 1
echo "{\"data\":{\"repository\":{\"object\":{\"__typename\":\"Commit\",\"oid\":\"$HEAD_OID\",\"statusCheckRollup\":null}}}}" > "$T/p2"
cat "$T/p1" "$T/p2" > "$FX/gql.1"
run 7 o/r "$REPO"; expect "a later page with no rollup is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" "[$(cr shellcheck COMPLETED SUCCESS)]" true
run 7 o/r "$REPO"; expect "a last page that says more follow is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" '[]'
jq -c 'del(.data.repository.object.statusCheckRollup.contexts.nodes)' "$FX/gql.1" > "$T/g" && mv "$T/g" "$FX/gql.1" || exit 1
run 7 o/r "$REPO"; expect "a page with no node list is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" 0123456789abcdef0123456789abcdef01234567 "[$(cr shellcheck COMPLETED SUCCESS)]"
run 7 o/r "$REPO"; expect "an answer for another commit is exit 12" 12
fresh "$LOCK" "$CLEAN"; echo '{"data":{"repository":{"object":null}}}' > "$FX/gql.1"
run 7 o/r "$REPO"; expect "an unknown head commit is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" '[]'
jq -c '.data.repository.object.statusCheckRollup = null | .errors = [{"message": "partial"}]' "$FX/gql.1" > "$T/g" && mv "$T/g" "$FX/gql.1" || exit 1
run 7 o/r "$REPO"; expect "an answer with GraphQL errors is exit 12 even when gh exits 0" 12
fresh "$LOCK" "$CLEAN"; echo 'not json' > "$FX/gql.1"
run 7 o/r "$REPO"; expect "an answer that does not parse is exit 12" 12
fresh "$LOCK" "$CLEAN"; gql "$FX/gql.1" "$HEAD_OID" '[]'
jq -c '.data.repository.object.statusCheckRollup = null' "$FX/gql.1" > "$T/g" && mv "$T/g" "$FX/gql.1" || exit 1
run 7 o/r "$REPO"; expect "a commit with no checks at all leaves the required check pending" 13

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
