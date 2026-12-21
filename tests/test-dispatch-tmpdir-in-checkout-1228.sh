#!/usr/bin/env bash
# shellcheck disable=SC2312  # assertions intentionally use command substitution
# shellcheck disable=SC2015  # ok always returns 0, so A && ok || bad is a real if-then-else here
# shellcheck disable=SC1091  # the isolation helper is sourced at runtime
# tests/test-dispatch-tmpdir-in-checkout-1228.sh
#
# #1228: dispatch.sh saves every answer under $TMPDIR, and $TMPDIR is
# repo-injectable. Only the agy-prose lane used to refuse a $TMPDIR inside the
# checkout, so a grok, codex or agy answer could be saved in the repository, where
# the next review dispatched there reads it. Every lane now refuses, before the
# CLI runs and before anything is saved.

set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
DISPATCH="$PWD/skills/dispatch-cli/scripts/dispatch.sh"
LIB="$PWD/scripts/lib/resolve-cli.sh"

PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $1"; FAIL=$((FAIL + 1)); }

# A unique state dir keeps the dispatch log out of the operator's ~/.claude.
TEST_STATE="dispatchtest-1228-$$-${RANDOM}"
# The trap goes in before anything is allocated, so a failed setup leaves nothing.
TMP=""; STUB=""
cleanup() {
  [[ -n "$TMP" ]] && rm -rf "$TMP"
  [[ -n "$STUB" ]] && rm -rf "$STUB"
  case "$TEST_STATE" in dispatchtest-1228-*) rm -rf "${HOME:?}/$TEST_STATE" ;; esac
}
trap cleanup EXIT

# Under /tmp, not the inherited $TMPDIR: a $TMPDIR inside the busdriver checkout
# would put the "outside" fixtures inside a checkout too.
TMP="$(/usr/bin/mktemp -d /tmp/dispatch-1228.XXXXXX)" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
_r="$(CDPATH='' cd -P -- "$TMP" && pwd -P)" && [[ -n "$_r" ]] || { echo "FATAL: cannot resolve the fixture directory" >&2; exit 1; }
TMP="$_r"
# The stubs stay under the inherited $TMPDIR: /tmp may be mounted noexec.
STUB="$(mktemp -d)" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
# Absolute: run() changes directory before it puts the stubs on PATH.
_r="$(CDPATH='' cd -P -- "$STUB" && pwd -P)" && [[ -n "$_r" ]] || { echo "FATAL: cannot resolve the stub directory" >&2; exit 1; }
STUB="$_r"
REPO="$TMP/repo"; OUTSIDE="$TMP/outside"; LOOSE="$TMP/loose"
mkdir -p "$REPO/sub" "$REPO/.tmp" "$OUTSIDE" "$LOOSE"
git -C "$REPO" init -q || { echo "FATAL: git init failed" >&2; exit 1; }

for c in codex agy; do
  printf '#!/usr/bin/env bash\necho invoked >> %q\necho ANSWER_OK\n' "$TMP/invoked-$c" > "$STUB/$c" \
    && chmod +x "$STUB/$c" || { echo "FATAL: cannot write the $c stub" >&2; exit 1; }
done

# run <cwd> <tmpdir> <cli>
run() { ( cd "$1" && PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$2" \
          CDPATH="${CDP:-}" BUSDRIVER_STATE_DIR="$TEST_STATE" \
          /bin/bash "$DISPATCH" --cli "$3" --prompt p 2>&1 ); }

# snap <dir>: <dir> and every entry below it, one line each: inode, change time and path.
# A write in place moves the change time even when it puts back the bytes and the
# modification time, and touch cannot set it back (#1292). Newlines in names are escaped.
# shortcut: Perl reads the change time as a double (about 0.25 us at today's dates), and a
# file system that keeps it to the second only misses a write in the same second as the
# snapshot; APFS and ext4 keep nanoseconds, and a dispatch takes milliseconds to start.
snap() {
  local d
  d="$(cd -P -- "$1" && pwd -P && echo x)" || return 1
  d="${d%$'\n'x}"
  perl -Mwarnings -MFile::Find -MTime::HiRes=lstat -e '
    $SIG{__WARN__} = sub { die "snap: @_" };   # File::Find only warns on a directory it cannot read
    my @out;
    find({ no_chdir => 1, follow_fast => 0, wanted => sub {
      my @s = lstat($_) or die "snap: cannot lstat $_: $!\n"; (my $n = $_) =~ s/\n/\\n/g;
      push @out, sprintf("%d %.9f %s", $s[1], $s[10], $n);
    } }, $ARGV[0]);
    print map { "$_\n" } sort @out;' "$d"
}

# refusal_problem <cwd> <tmpdir> <cli>: prints why the dispatch was not a clean refusal, or nothing.
refusal_problem() {
  rm -f "$TMP"/invoked-*
  loc="$2"; [[ "$loc" == /* ]] || loc="$1/$loc"
  # Any new entry at any depth counts, not just the answer and draft names (#1276).
  # -H: a $TMPDIR given as a link is listed through the link.
  before="$(find -H "$loc" -mindepth 1 | LC_ALL=C sort)"; lrc=$?
  # Back-dated, so a change in the same timestamp tick as the run's start still shows.
  find -H "$loc" -type d -exec touch -t 200001010000 {} + && touch -t 200001010001 "$TMP/mark" || lrc=1
  cbefore="$(snap "$loc")" || lrc=1
  out="$(run "$1" "$2" "$3")"; rc=$?
  after="$(find -H "$loc" -mindepth 1 | LC_ALL=C sort)" || lrc=1
  # A file made and removed again during the run still moves its directory's mtime.
  moved="$(find -H "$loc" -type d -newer "$TMP/mark")" || lrc=1
  cafter="$(snap "$loc")" || lrc=1
  touched="$(LC_ALL=C comm -3 <(printf '%s\n' "$cbefore") <(printf '%s\n' "$cafter"))" || lrc=1
  if [[ $lrc -eq 0 ]]; then
    saved="$(LC_ALL=C comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after"))" || saved="(cannot compare the listings of $loc)"
    [[ -z "$moved" ]] || saved="${saved}${saved:+ }(changed during the run: $moved)"
    [[ -z "$touched" ]] || saved="${saved}${saved:+ }(written during the run: $touched)"
  else
    saved="(cannot list $loc)"
  fi
  invoked="$(ls "$TMP"/invoked-* 2>/dev/null)"
  [[ $rc -ne 0 && "$out" == *"inside the repository"* && -z "$invoked" && -z "$saved" ]] && return 0
  printf 'rc=%s saved=%s invoked=%s: %s' "$rc" "${saved:-none}" "${invoked:-none}" "$out"
  return 1
}

refused() { # <label> <cwd> <tmpdir> <cli>
  # Only a status of 0 is a clean refusal: a check that dies before it prints is not one.
  local p
  if p="$(refusal_problem "$2" "$3" "$4")" && [[ -z "$p" ]]; then ok "$1"; else bad "$1 (${p:-the check did not finish})"; fi
}

# The detector itself (#1292): a refusal that rewrites a file already in $TMPDIR, putting
# back its bytes and its times, adds no entry and moves no directory. It must still show.
# Whole-second times, so the probe can put them back exactly through Perl's doubles.
mkdir -p "$TMP/probe/.tmp" && printf 'seed\n' > "$TMP/probe/.tmp/existing" \
  && touch -t 200001010000 "$TMP/probe/.tmp/existing" \
  && git -C "$TMP/probe" init -q || { echo "FATAL: cannot build the probe fixture" >&2; exit 1; }
cat > "$STUB/rewrite-dispatch" <<'SH' || { echo "FATAL: cannot write the probe dispatch" >&2; exit 1; }
#!/bin/bash
perl -MTime::HiRes=stat,utime -e 'my $f = shift; my @s = stat($f) or exit 1;
  open(my $h, "<", $f) or exit 1; my $b = do { local $/; <$h> }; defined $b or exit 1; close $h or exit 1;
  open($h, ">", $f) or exit 1; print $h $b or exit 1; close $h or exit 1;
  open($h, "<", $f) or exit 1; my $a = do { local $/; <$h> }; close $h or exit 1; $a eq $b or exit 1;
  utime($s[8], $s[9], $f) or exit 1; my @t = stat($f) or exit 1; $t[8] == $s[8] && $t[9] == $s[9] or exit 1' "$TMPDIR/existing" || exit 3
: > "$PROBE_DONE" || exit 3
echo "refused: inside the repository"; exit 1
SH
export PROBE_DONE="$TMP/probe-done"
# Where change times are kept to the second, start the rewrite in a later second than the seed.
perl -MTime::HiRes=lstat -e 'my @s = lstat(shift) or exit 1; exit($s[10] == int($s[10]) ? 0 : 1)' \
  "$TMP/probe/.tmp/existing" && sleep 1.1
p="$(DISPATCH="$STUB/rewrite-dispatch" refusal_problem "$TMP/probe" "$TMP/probe/.tmp" codex)"; prc=$?
# The probe must have finished its rewrite and refused; then only the snapshot can report it.
[[ $prc -eq 1 && -e "$PROBE_DONE" && "$p" == "rc=1 saved=(written during the run: "*"/existing) invoked=none: refused: inside the repository" ]] \
  && ok "the check sees a file rewritten in place during a refusal (#1292)" \
  || bad "a file rewritten in place during a refusal went unseen: ${p:-no problem reported}"

echo "── dispatch.sh refuses a \$TMPDIR inside the checkout, on every lane (#1228) ──"

refused "codex: \$TMPDIR inside the repository is refused" "$REPO" "$REPO/.tmp" codex
refused "codex: refused from a subdirectory too" "$REPO/sub" "$REPO/.tmp" codex
refused "codex: \$TMPDIR at the repository root is refused" "$REPO/sub" "$REPO" codex
# grok resolves from a pinned path, not PATH, so no stub can stand in for it.
# It cannot launch here even if this check regresses: the fixture is under
# /tmp, and grok's own preflight refuses a working directory under a temp root
# (#1227). That refusal has its own message, so "inside the repository" still
# proves this check is what refused.
refused "grok: \$TMPDIR inside the repository is refused by this check" "$REPO/sub" "$REPO/.tmp" grok
refused "agy: \$TMPDIR inside the repository is refused" "$REPO/sub" "$REPO/.tmp" agy
refused "agy-prose: refused, and no draft directory is left in the checkout" "$REPO/sub" "$REPO/.tmp" agy-prose
refused "both: refused before either CLI runs" "$REPO" "$REPO/.tmp" both
refused "all: refused before any CLI runs" "$REPO" "$REPO/.tmp" all
refused "outside a repository, \$TMPDIR at the working directory is refused" "$LOOSE" "$LOOSE" codex

# Another spelling of the same directory: on a case-insensitive volume the
# changed-case path names the checkout itself, so it is refused there too.
ALT="$(printf '%s' "$REPO/.tmp" | tr '[:lower:]' '[:upper:]')"
if [[ -d "$ALT" && "$ALT" -ef "$REPO/.tmp" ]]; then
  refused "a changed-case spelling of the checkout is refused" "$REPO" "$ALT" codex
else
  echo "  (skipped: case-sensitive volume, no other spelling of the checkout)"
fi
# link/.. : the kernel follows the link before "..", so this names the checkout.
ln -s "$REPO/sub" "$OUTSIDE/into-repo"
refused "a link/.. path that resolves into the checkout is refused" "$REPO" "$OUTSIDE/into-repo/.." codex

# A relative $TMPDIR is resolved the way mktemp resolves it, from the working
# directory: "-" is not $OLDPWD, and a bare name is not looked up in $CDPATH.
mkdir -p "$REPO/-" "$OUTSIDE/sub"
refused "a relative \$TMPDIR of - inside the checkout is refused" "$REPO" "-" codex
CDP="$OUTSIDE" refused "a relative \$TMPDIR is not looked up in \$CDPATH" "$REPO" "sub" codex
# A dispatch from / holds every directory.
refused "a dispatch from / refuses a \$TMPDIR below it" "/" "$OUTSIDE" codex

# A checkout whose name ends in a newline: $( ) would drop it, and a sibling
# directory of the checkout would then pass as outside it.
NLREPO="$TMP/nl"$'\n'
mkdir -p "$NLREPO/sub" "$NLREPO/sibling"
git -C "$NLREPO" init -q || { echo "FATAL: git init failed" >&2; exit 1; }
refused "a checkout whose name ends in a newline is still the checkout" "$NLREPO/sub" "$NLREPO/sibling" codex

# Equivalent spellings get the same verdict. Every combination of a prefix and a
# suffix that names a directory inside the checkout is refused, from the root and
# from a subdirectory; every spelling of one outside it is accepted from both.
for cwd in "$REPO" "$REPO/sub"; do
  for pre in "$REPO" "$REPO/" "$REPO/." "$REPO/sub/.." "$OUTSIDE/../repo"; do
    for suf in ".tmp" ".tmp/" ".tmp/." "sub/../.tmp"; do
      refused "inside, from ${cwd#"$TMP"/}, spelled ${pre#"$TMP"/}/$suf: refused" "$cwd" "$pre/$suf" codex
    done
  done
done
for cwd in "$REPO" "$REPO/sub"; do
for sp in "$OUTSIDE" "$OUTSIDE/" "$OUTSIDE/." "$OUTSIDE//" "$OUTSIDE/sub/.." "$REPO/../outside"; do
  rm -f "$TMP"/invoked-*; rm -rf "$OUTSIDE"/dispatch-*
  out="$(run "$cwd" "$sp" codex)"; rc=$?
  f="$(find "$OUTSIDE" -maxdepth 2 -name 'dispatch-codex-*.txt' -type f | head -1)"
  [[ $rc -eq 0 && -e "$TMP/invoked-codex" && -n "$f" ]] && ok "outside, spelled $sp: accepted" \
    || bad "outside, spelled $sp: rc=$rc saved=${f:-none}: $out"
done
done
rm -rf "$OUTSIDE"/dispatch-*

# A dangling .git link still marks a checkout: the walk fails closed.
mkdir -p "$TMP/dl/sub" "$TMP/dl/sib" && ln -s "$TMP/dl/missing" "$TMP/dl/.git" \
  || { echo "FATAL: cannot build the dangling-link fixture" >&2; exit 1; }
refused "a dangling .git link marks the checkout" "$TMP/dl/sub" "$TMP/dl/sib" codex

# A checkout inside another checkout: the walk keeps going to the outermost one,
# so the superproject around the working directory is part of it too.
mkdir -p "$TMP/sup/sib" "$TMP/sup/inner/sub" || { echo "FATAL: cannot build the nested fixture" >&2; exit 1; }
git -C "$TMP/sup" init -q && git -C "$TMP/sup/inner" init -q || { echo "FATAL: git init failed" >&2; exit 1; }
refused "a nested checkout refuses a \$TMPDIR in its superproject" "$TMP/sup/inner/sub" "$TMP/sup/sib" codex

# A deleted working directory: pwd fails, and the dispatch must refuse with a
# message, not die silently under set -e or check without the directory.
rm -f "$TMP"/invoked-*; mkdir -p "$TMP/gone" || { echo "FATAL: mkdir failed" >&2; exit 1; }
out="$( cd "$TMP/gone" && rmdir "$TMP/gone" && PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" \
        TMPDIR="$OUTSIDE" BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
[[ $rc -ne 0 && "$out" == *"cannot resolve the working directory"* && ! -e "$TMP/invoked-codex" ]] \
  && ok "a deleted working directory is refused with a message" \
  || bad "deleted working directory: rc=$rc: $out"

# #1276: resolve-cli.sh stages a copy of itself as soon as it is sourced, before
# dispatch.sh reaches the check above. The copy is made under env -i, so mktemp
# never sees the caller's $TMPDIR. Sourced the way dispatch.sh sources it after
# its re-exec: bash -p, the caller's environment. (A trace of dispatch.sh itself
# is not possible: -p ignores SHELLOPTS.) Checked while the library is loaded:
# its EXIT trap removes the copy, so an end-of-run check passes either way.
res="$(cd "$REPO" && TMPDIR="$REPO/.tmp" /bin/bash -p -c 'd=$TMPDIR; . "$1" >/dev/null || exit 1
  # A copy of the library: not a link of either kind.
  s=${_BD803_REVIEW_LIB_STAGED:-}
  e=$(find "$d" -mindepth 1 -print) || exit 3
  [ -z "$e" ] || exit 3
  # No copy staged: nothing to place, so this check cannot run. Reported apart from a misplaced copy.
  [ -n "$s" ] || exit 5
  [ -f "$s" ] && [ ! -L "$s" ] && [ -n "$(find "$s" -links 1)" ] && cmp -s "$s" "$1" || exit 2
  case $s in /*) ;; *) exit 4 ;; esac
  case ${s##*/} in bd803-lib.*) ;; *) exit 4 ;; esac
  # The physical directory, so a link into the checkout does not hide it.
  cd -P "${s%/*}" && pwd -P' _ "$LIB")"; rc=$?
# By identity, as dispatch.sh compares: a case-insensitive volume has other spellings.
in_repo=""; a="$res"
while [[ $rc -eq 0 && "$a" == /* ]]; do
  [[ "$a" -ef "$REPO" ]] && in_repo=1
  [[ "$a" != / ]] || break
  a="${a%/*}"; [[ -n "$a" ]] || a=/
done
if [[ $rc -eq 5 ]]; then
  bad "the library staged no copy, so its placement cannot be checked (\$TMPDIR stayed empty)"
elif [[ $rc -eq 0 && "$res" == /* && -z "$in_repo" ]]; then
  ok "the library's staged copy is not written to a \$TMPDIR inside the checkout"
else
  bad "staged copy (rc=$rc): ${res:-none}"
fi

# Control: the same dispatch with $TMPDIR outside the checkout runs and saves its answer.
rm -f "$TMP"/invoked-*
out="$(run "$REPO/sub" "$OUTSIDE" codex)"; rc=$?
f="$(find "$OUTSIDE" -name 'dispatch-codex-*.txt' -type f | head -1)"
[[ $rc -eq 0 && -e "$TMP/invoked-codex" && -n "$f" && "$(cat "$f")" == "ANSWER_OK" ]] \
  && ok "codex: \$TMPDIR outside the checkout is accepted and the answer is saved there" \
  || bad "codex outside the checkout: rc=$rc saved=${f:-none}: $out"

echo ""
echo "  $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]