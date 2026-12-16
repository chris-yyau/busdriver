#!/bin/bash -p
# scripts/pr-grind-clean-marker.sh — the ONLY writer of .claude/pr-grind-clean.local (#1167).
#
# The pre-merge gate accepts that marker as proof that pr-grind's Completion ran, and re-checks
# only CI, the PR number and the head. So the marker must not be writable without the checks
# Completion runs: this script re-derives them and writes nothing unless they pass. The name is
# forge-guarded (hooks/gate-scripts/lib/marker_check.py), so a typed write is blocked; a script
# body is not a typed command, so this file is how the marker gets written.
# Issue: #1167.
#
# Usage (from the checkout the operator merges from; Completion runs it at the session cwd):
#   /bin/bash -p pr-grind-clean-marker.sh <PR> <OWNER> <REPO> <WORKTREE_DIR> <REVIEWED_HEAD> <DOWNGRADED_BOTS>
#   DOWNGRADED_BOTS is required and may be "" (ADR 0012 released logins, comma-separated).
# Steps: bind both checkouts to OWNER/REPO and one clone; drain any existing marker through
# design-clear.sh; completion-ack-requery.sh must pass at REVIEWED_HEAD; the ADR 0064 waiver
# when the requery asks for it; the live PR head must still be REVIEWED_HEAD; then publish.
# Exit 0: written; stdout is exactly "kody: ack" or "kody: waived".
# Exit 1: refused; exactly one stderr line "pr-grind-clean-marker: <check>: <reason>",
#         check one of repo, drain, acks, waiver, head, write, env. No marker is written.
# Exit 2: bad arguments.
#
# It trusts the caller's environment the way Completion's own steps do (an accepted residual: a
# PATH, HOME or git config that resolves helpers inside the checkout is the caller's to keep sane); it
# only unsets GH_REPO and the GIT_* variables that move a repository (for itself and its children),
# and pins GH_HOST to github.com, as the waiver and Shipping scripts do.
# It does NOT check human review threads, by design (the design's check table, row 4): the worker
# legitimately leaves an answered human thread open, so no code predicate matches "actionable";
# Kody and Codex threads are covered by the ack re-query.
# Freshness (the design's Residuals): the marker binds the PR and the head and certifies a moment.
# The gate honours it for 7200 s; a thread opened later, or the PR retargeted to another base, does
# not invalidate it (the waiver's docs-only answer is about the base it read).
# Accepted residual (single-operator repo): a second local actor changing the checkout or the
# marker between two steps (another pr-grind run in this clone, a moved worktree, a symlink swapped
# in) is not defended against, here or between Completion's Bash calls. Each such race either leaves
# the gate refusing or leaves a marker for a head whose acks this writer re-checked.
# It does NOT re-run Shipping routing (scripts/needs-shipping.py), by design: Completion runs it
# before calling this, routing is not a review the marker attests, and a marker for a PR Shipping
# should land still needs fresh acks and green CI, so it changes the route, never skips a review.

NAME=pr-grind-clean.local
STATE=.claude

usage() {
  echo "usage: pr-grind-clean-marker.sh <PR> <OWNER> <REPO> <WORKTREE_DIR> <REVIEWED_HEAD> <DOWNGRADED_BOTS>" >&2
  exit 2
}
refuse() {   # <check> <reason>
  printf 'pr-grind-clean-marker: %s: %s\n' "$1" "$2" | tr -d '\r' | head -n 1 >&2
  exit 1
}

[ "$#" -eq 6 ] || usage
PR=$1; OWNER=$2; REPO=$3; WORKTREE_DIR=$4; REVIEWED_HEAD=$5; DOWNGRADED_BOTS=$6
[[ $PR =~ ^[1-9][0-9]*$ ]] || usage
for _v in "$OWNER" "$REPO"; do
  [[ $_v =~ ^[A-Za-z0-9._-]+$ ]] && [ "$_v" != . ] && [ "$_v" != .. ] || usage
done
case "$WORKTREE_DIR" in /*) ;; *) usage ;; esac
REVIEWED_HEAD=$(printf '%s' "$REVIEWED_HEAD" | tr 'A-F' 'a-f')
[[ $REVIEWED_HEAD =~ ^[0-9a-f]{40}$ ]] || usage
# A bracket expression that opens with ']': a backslash escapes nothing inside one in ERE.
_bots_re='^[][A-Za-z0-9_.,-]+$'
[ -z "$DOWNGRADED_BOTS" ] || [[ $DOWNGRADED_BOTS =~ $_bots_re ]] || usage

# Siblings by this file's own location, before any cd -- never through PATH or an inherited root.
# Not through a file symlink: its directory, not the installed plugin's, would supply the siblings.
[ ! -L "${BASH_SOURCE[0]}" ] || refuse repo "run the installed writer, not a symlink to it"
ROOT=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 2
# Unset for every child too (drain, gh, re-query), so all of them see the same repository the
# binding below checks; an inherited GIT_DIR/GIT_WORK_TREE would otherwise point the drain at
# another checkout's marker.
unset GH_REPO GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
export GH_HOST=github.com
# Bash startup hooks: this shell runs -p, but its children are ordinary bash, which would
# source BASH_ENV and import exported functions before the installed helpers run. Remove them
# from the environment every helper shell inherits.
unset BASH_ENV ENV
# Children are started through env -u for each exported function (BASH_FUNC_*), since
# unset -f cannot remove a definition this -p shell never imported.
CLEAN_ENV=(env -u BASH_ENV -u ENV -u SHELLOPTS -u BASHOPTS)
# Listed first, so a failure to list refuses instead of leaving some functions in place (C: byte-safe).
_fns=$(set -o pipefail; env | LC_ALL=C sed -n 's/^\(BASH_FUNC_[^=]*\)=.*/\1/p') \
  || { echo "pr-grind-clean-marker: repo: cannot list the exported functions to remove" >&2; exit 1; }
while IFS= read -r _n; do [ -n "$_n" ] && CLEAN_ENV+=(-u "$_n"); done <<<"$_fns"
. "$ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh" 2>/dev/null \
  || refuse repo "cannot load $ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh; reinstall the plugin"   # gate_skip_file_repo_controlled

g() { git "$@"; }
lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
common_dir() {   # <dir> -> the physical path of its clone's common dir
  local c
  c=$(g -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  case "$c" in /*) ;; *) return 1 ;; esac
  (cd -P "$c" 2>/dev/null && pwd -P)
}

# ── 1. Bind both checkouts to OWNER/REPO and to one clone ───────────────────────────────
DEST=$(g rev-parse --show-toplevel 2>/dev/null) || DEST=""
[ -n "$DEST" ] && [ "$(g -C "$DEST" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] \
  || refuse repo "the current directory is not inside a git work tree"
[ -d "$WORKTREE_DIR" ] && [ "$(g -C "$WORKTREE_DIR" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] \
  || refuse repo "WORKTREE_DIR '$WORKTREE_DIR' is not a git work tree"
_want=$(lc "https://github.com/$OWNER/$REPO")
# An empty fold (tr failed) would match an empty fold of the lookup: refuse it outright.
[ -n "$_want" ] || refuse repo "cannot fold the expected repository URL to lower case"
for _d in "$DEST" "$WORKTREE_DIR"; do
  # No repository operand: gh resolves it from this checkout, which is what is being checked.
  # The URL, not nameWithOwner: it names the host too, so a same-named mirror elsewhere refuses.
  _got=$(cd "$_d" && gh repo view --json url -q .url 2>/dev/null) || _got=""
  [ -n "$_got" ] && [ "$(lc "$_got")" = "$_want" ] || refuse repo "'$_d' resolves to '${_got:-<none>}', not '$OWNER/$REPO'"
done
_c1=$(common_dir "$DEST") || _c1=""
_c2=$(common_dir "$WORKTREE_DIR") || _c2=""
[ -n "$_c1" ] && [ "$_c1" = "$_c2" ] \
  || refuse repo "'$DEST' and WORKTREE_DIR '$WORKTREE_DIR' are not worktrees of one clone"

# A marker the repository carries is not this writer's to drain or replace: the gate refuses
# one anyway, and the drain would delete tracked contents. This is the gate's own helper for the
# skip file (#325), kept identical on purpose: it also refuses when ANY gitlink sits under the
# state dir, which over-blocks a repo with a submodule inside .claude/. That fails closed, and
# narrowing it would loosen the skip-file check it shares; see the design's Residuals.
if { gate_skip_file_repo_controlled "$DEST" "$STATE/$NAME"; [ $? -ne 1 ]; }; then   # only exit 1 proves untracked
  refuse repo "$STATE/$NAME is tracked by the repository in '$DEST', a submodule sits under $STATE, or git could not tell; a tracked marker is removed from the repository and from disk, then committed (untracking it leaves a copy the gate honours), a submodule moved out of $STATE"
fi

# ── 2. Drain this PR's existing marker, so a refusal below never leaves one standing ─────
# Another PR's marker (its own --no-merge run) is drained only at step 5b, once this run has
# earned its replacement: a refusal must not revoke a different PR's authorization.
F="$DEST/$STATE/$NAME"
# An unsearchable state dir hides the marker from every probe below: refuse, never read absence.
if [ -e "$DEST/$STATE" ] && [ ! -x "$DEST/$STATE" ]; then
  refuse drain "'$DEST/$STATE' cannot be searched, so an existing marker cannot be seen; restore its permissions"
fi
if [ -L "$F" ] || { [ -e "$F" ] && [ ! -f "$F" ]; }; then
  # design-clear.sh refuses to unlink a non-regular entry by design; the gate refuses it too.
  refuse drain "$F is not a regular file; remove it by hand after inspecting it"
fi
drain_marker() {
  ( cd "$DEST" && "${CLEAN_ENV[@]}" bash "$ROOT/scripts/design-clear.sh" --skip "$NAME" --yes >/dev/null 2>&1 ) \
    || refuse drain "design-clear.sh --skip $NAME failed in '$DEST'"
  if [ -e "$F" ] || [ -L "$F" ]; then
    refuse drain "$F is still present after the drain"
  fi
}
OTHER_PR=""
# An unreadable marker names no PR: refuse rather than drain it as this PR's (it may be another's).
if [ -e "$F" ]; then
  # The gate's own parse of the PR field: every CR removed first, then field 1 of line 1.
  _mpr=$(set -o pipefail; head -c 4097 "$F" 2>/dev/null | tr -d '\r' | awk 'NR == 1 {print $1}') \
    || refuse drain "$F cannot be read; restore its permissions"
  if [ -n "$_mpr" ] && [ "$_mpr" != "$PR" ]; then OTHER_PR=$_mpr; else drain_marker; fi
fi

# ── 2b. ADR 0012 consent, when bots were released ────────────────────────────────────────
# advisory-stale-downgrade.sh logs a release from caller-asserted env alone, so only the operator's
# per-repo opt-in makes DOWNGRADED_BOTS consent. The resolver finds the clone from its CWD. The
# opt-in, the release log and the marker are all read under .claude here, so a release recorded
# under another BUSDRIVER_STATE_DIR is refused by name rather than half-read.
if [ -n "$DOWNGRADED_BOTS" ]; then
  [ "${BUSDRIVER_STATE_DIR:-$STATE}" = "$STATE" ] \
    || refuse acks "downgraded bots need their ADR 0012 state under $STATE, where this writer reads it, not BUSDRIVER_STATE_DIR '${BUSDRIVER_STATE_DIR}'"
  _optin=$(cd "$WORKTREE_DIR" && "${CLEAN_ENV[@]}" BUSDRIVER_STATE_DIR="$STATE" /bin/bash -p "$ROOT/scripts/advisory-downgrade-optin.sh" 2>/dev/null) \
    || _optin=""   # a resolver that failed after printing gives no consent
  [ "$_optin" = 1 ] || refuse acks "downgraded bots given but ADR 0012 is not opted in here"
fi

# ── 3. The ack ledger, at the reviewed head ──────────────────────────────────────────────
# The installed ack-ledger classifies, not a copy in the checkout under review.
requery_acks() {
  _OUT=$(cd "$WORKTREE_DIR" && BUSDRIVER_DISABLE_ACK_SELF_RESOLVE=1 \
    "${CLEAN_ENV[@]}" BUSDRIVER_STATE_DIR="$STATE" bash "$ROOT/scripts/completion-ack-requery.sh" "$PR" "$OWNER" "$REPO" "$WORKTREE_DIR" "$DOWNGRADED_BOTS" 2>&1)
  _rc=$?
  if [ "$_rc" -ne 0 ]; then
    _why=$(printf '%s\n' "$_OUT" | grep -E 'BLOCKED|completion-ack-requery:' | tail -n 1)
    # Only its stale-ack block is the re-query's verdict. It exits 1 for its own failures too (a
    # repository or HEAD lookup, the verdict pipeline), and those, like any other status, are env.
    # Anchored at line start, and never beside its own lookup block, whose interpolated error text
    # could carry the phrase.
    if [ "$_rc" -eq 1 ] && printf '%s\n' "$_OUT" | grep -q '^❌ BLOCKED: AI reviewer(s) with stale ack at merge time' \
       && ! printf '%s\n' "$_OUT" | grep -qE '^(completion-ack-requery:|❌ BLOCKED: cannot)'; then
      refuse acks "completion-ack-requery.sh exit $_rc: ${_why:-no reason printed}"
    fi
    refuse env "completion-ack-requery.sh did not reach a verdict (exit $_rc): ${_why:-no reason printed}"
  fi
  # An exit 0 that does not end in a verdict and a head is a broken contract, not a review
  # outcome: env. Only a well-formed verdict for ANOTHER head sends the loop round again (#1209).
  _last=$(printf '%s\n' "$_OUT" | tail -n 1)
  [[ $_last =~ ^HEAD_FULL_SHA=[0-9a-f]{40}$ ]] \
    || refuse env "completion-ack-requery.sh exited 0 without a HEAD_FULL_SHA line"
  _prev=$(printf '%s\n' "$_OUT" | tail -n 2 | head -n 1)
  [ "$_prev" = "ACK_VERDICT=clean" ] \
    || refuse env "completion-ack-requery.sh exited 0 without an ACK_VERDICT=clean line before its HEAD_FULL_SHA"
  [ "$_last" = "HEAD_FULL_SHA=$REVIEWED_HEAD" ] \
    || refuse acks "the re-query classified '${_last#HEAD_FULL_SHA=}', not the reviewed head $REVIEWED_HEAD"
}
requery_acks

# ── 4. The ADR 0064 waiver, when the re-query asks for it ────────────────────────────────
KODY=ack
_grc=0
printf '%s\n' "$_OUT" | grep -q '^ADR 0064:' || _grc=$?
[ "$_grc" -le 1 ] || refuse waiver "error: cannot search the re-query output (grep exit $_grc)"
# The live base tip (refs/heads/<base>), as the waiver reads it: the PR's cached baseRefOid can
# stay put while the base advances.
base_ref() {
  local name enc sha
  name=$(gh pr view "$PR" -R "$OWNER/$REPO" --json baseRefName -q .baseRefName 2>/dev/null) && [ -n "$name" ] || return 1
  # Percent-encoded for the URL path (`release#2` is a valid ref; `#` would start a fragment).
  enc=$(/usr/bin/python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe="/"))' "$name" 2>/dev/null) \
    && [ -n "$enc" ] || return 1
  sha=$(gh api "repos/$OWNER/$REPO/git/ref/heads/$enc" -q .object.sha 2>/dev/null) && [ -n "$sha" ] || return 1
  printf '%s %s\n' "$name" "$sha"
}
if [ "$_grc" -eq 0 ]; then
  # The waiver depends on the base too (it decides the changed files): pin it across the walk.
  _B0=$(base_ref) || _B0=""
  [ -n "$_B0" ] || refuse waiver "error: cannot read the PR base before the waiver"
  # The trailing "." keeps the helper's own newlines, which $( ) would strip: its answer is one line.
  # It is the installed plugin's kody-waiver.py (ADR 0006 trust), which prints a fixed token and no
  # NUL, so $( ) dropping NULs loses nothing.
  _W=$(cd "$WORKTREE_DIR" && /usr/bin/python3 -I "$ROOT/scripts/kody-waiver.py" "$OWNER/$REPO" "$PR" "$REVIEWED_HEAD" 2>/dev/null; r=$?; printf .; exit "$r")
  _wrc=$?
  _W=${_W%.}
  printf -v _NL '\n'
  case "$_W" in *"$_NL") _W=${_W%"$_NL"} ;; *) _W="$_W<no newline>" ;; esac
  if [ "$_wrc" -eq 0 ] && [ "$_W" = waived ]; then
    KODY=waived
    # The waiver walk can take most of half an hour: acks classified before it are re-derived
    # after it, so a finding posted meanwhile on the same head still refuses.
    requery_acks
    # Report what the fresh verdict says: Kody may have reviewed the head during the walk.
    _grc=0; printf '%s\n' "$_OUT" | grep -q '^ADR 0064:' || _grc=$?
    [ "$_grc" -le 1 ] || refuse waiver "error: cannot search the re-query output (grep exit $_grc)"
    [ "$_grc" -eq 0 ] || KODY=ack
    # The base pin guards the waiver's answer; a head Kody acked meanwhile no longer rests on it.
    if [ "$KODY" = waived ]; then
      _B1=$(base_ref) || _B1=""
      [ "$_B1" = "$_B0" ] || refuse waiver "error: the PR base moved during the checks ('$_B0' -> '${_B1:-unreadable}')"
    fi
  elif [ "$_wrc" -eq 10 ] && { [ "$_W" = not-docs-only ] || [ "$_W" = incomplete ]; }; then
    refuse waiver "$_W"
  else
    refuse waiver "error: kody-waiver.py exit $_wrc${_W:+: $(printf '%s' "$_W" | tr '\n' ' ' | cut -c1-200)}"
  fi
fi

# ── 5. The live head, last before the write ──────────────────────────────────────────────
_LIVE=$(gh pr view "$PR" -R "$OWNER/$REPO" --json headRefOid -q .headRefOid 2>/dev/null) || _LIVE=""
_LIVE=$(printf '%s' "$_LIVE" | tr 'A-F' 'a-f')
[[ $_LIVE =~ ^[0-9a-f]{40}$ ]] || refuse env "cannot read the live head of PR #$PR"
[ "$_LIVE" = "$REVIEWED_HEAD" ] || refuse head "PR #$PR is now at $_LIVE, not the reviewed $REVIEWED_HEAD"

# ── 5b. Another PR's marker gives way only now that this run has earned its own ─────────
# Re-checked here, not trusted from step 2: a long wait can change what holds the path.
# Giving way is final: if publication then fails, neither marker is left, and the other PR
# re-runs pr-grind (fail-closed). Only a refusal before this point keeps the other PR's marker.
if [ -n "$OTHER_PR" ]; then
  if { gate_skip_file_repo_controlled "$DEST" "$STATE/$NAME"; [ $? -ne 1 ]; }; then   # only exit 1 proves untracked
    refuse repo "$STATE/$NAME became tracked by the repository in '$DEST' during the checks; it is removed from the repository and from disk, then committed (untracking it leaves a copy the gate honours)"
  fi
  if [ -L "$F" ] || { [ -e "$F" ] && [ ! -f "$F" ]; }; then
    refuse drain "$F is not a regular file; remove it by hand after inspecting it"
  fi
  _mpr=""
  if [ -e "$F" ]; then
    _mpr=$(set -o pipefail; head -c 4097 "$F" 2>/dev/null | tr -d '\r' | awk 'NR == 1 {print $1}') || refuse drain "$F cannot be read"
  fi
  # Still another PR's marker (or gone): give way. Now this PR's: a concurrent run wrote it; refuse.
  if [ "$_mpr" = "$PR" ]; then refuse write "a marker for PR #$PR appeared during the checks"; fi
  [ ! -e "$F" ] || drain_marker
fi

# ── 6. Publish: temp file + rename inside a descriptor-contained state dir ───────────────
_err=$(cd "$DEST" && LIB="$ROOT/hooks/gate-scripts/lib" CONTENT="$PR $REVIEWED_HEAD" \
  STATE="$STATE" NAME="$NAME" /usr/bin/python3 -I -c '
import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["LIB"])
import audit_append
state, name = os.environ["STATE"], os.environ["NAME"]
dfd = audit_append.open_state_dir(state)
if dfd is None:
    sys.exit("cannot open the state dir without following a symlink")
tmp = ".%s.%d.tmp" % (name, os.getpid())
published = False
ino = None
try:
    # Outside the cleanup scope: an entry that already holds this name is not ours to unlink.
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
except OSError as e:
    sys.exit("cannot create the temp entry: %s" % e)
try:
    try:
        data = (os.environ["CONTENT"] + "\n").encode()
        while data:  # os.write may write less than asked; a partial record must never be published
            n = os.write(fd, data)
            if n <= 0:
                raise OSError("the temp entry took no bytes")
            data = data[n:]
        ino = os.fstat(fd).st_ino
    finally:
        os.close(fd)
    if not audit_append.state_dir_unchanged(dfd, state):
        raise OSError("the state dir changed before the publish")
    # link, not replace: a marker that appeared while the checks ran must not be overwritten
    # (FileExistsError refuses and leaves it for the cleanup route of the caller).
    os.link(tmp, name, src_dir_fd=dfd, dst_dir_fd=dfd, follow_symlinks=False)
    published = True
    pub_ino = os.stat(name, dir_fd=dfd, follow_symlinks=False).st_ino
    if pub_ino != ino:
        # The temp entry was swapped after the write: what got linked is not the content this run wrote.
        raise OSError("the published entry is not the one this run wrote")
    os.unlink(tmp, dir_fd=dfd)
    if not audit_append.state_dir_unchanged(dfd, state):
        raise OSError("the state dir changed during the publish; the marker was withdrawn")
except OSError as e:
    if published:
        # A refusal must leave no marker of ours: withdraw the name only while it is still a link
        # this run made, to its own inode or to the temp entry it linked (a temp swapped before the
        # link). A replacement that took the name after the link is neither, and is left alone.
        try:
            mine = {ino}
            try:
                mine.add(os.stat(tmp, dir_fd=dfd, follow_symlinks=False).st_ino)
            except OSError:
                pass
            if os.stat(name, dir_fd=dfd, follow_symlinks=False).st_ino in mine:
                os.unlink(name, dir_fd=dfd)
        except OSError:
            pass
    try:
        os.unlink(tmp, dir_fd=dfd)   # ours: created above with O_EXCL
    except OSError:
        pass
    sys.exit(str(e))
' 2>&1) || refuse write "${_err:-publish failed}"

echo "kody: $KODY"
