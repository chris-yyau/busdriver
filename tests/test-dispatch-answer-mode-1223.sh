#!/usr/bin/env bash
# shellcheck disable=SC2312  # assertions intentionally use command substitution
# shellcheck disable=SC2015  # `ok` always returns 0, so A && ok || bad is a real if-then-else here
# shellcheck disable=SC2012  # one known file name; ls -l is the portable way to read its mode
# shellcheck disable=SC2016  # the codex stub's $TMPDIR must expand when the stub runs, not here
# tests/test-dispatch-answer-mode-1223.sh
#
# #1223: dispatch.sh saves each answer to
# $TMPDIR/dispatch-XXXXXX/dispatch-<cli>-<stamp>.txt, one mode-0700 directory per run.
# The answer can quote repository code, so it must be owner-only (0600) on every
# path, not just agy-prose, even under the common 022 umask. The ANSI clean-up
# rewrites the file through a .clean copy, so the stub prints an escape to make
# that rewrite run too. Each run writes into its own mode-0700 directory.

set -uo pipefail
# shellcheck disable=SC1091  # sourced at runtime
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
DISPATCH="skills/dispatch-cli/scripts/dispatch.sh"

PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d)" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
STUB="$TMP/stub"; OUT="$TMP/out"; mkdir -p "$STUB" "$OUT"
# A unique state dir keeps the dispatch log out of the operator's ~/.claude.
TEST_STATE="dispatchtest-1223-$$-${RANDOM}"
cleanup() {
  chmod 700 "$OUT" 2>/dev/null
  rm -rf "$TMP"
  case "$TEST_STATE" in dispatchtest-1223-*) rm -rf "${HOME:?}/$TEST_STATE" ;; esac
}
trap cleanup EXIT

# The stub records the answer file's mode while codex is still writing it, before
# the .clean rename replaces the file.
printf '#!/usr/bin/env bash\nprintf "\\033[1mCODEX_OK\\033[0m\\n"\necho invoked > %q\nfor f in "$TMPDIR"/dispatch-*/dispatch-codex-*.txt; do ls -l "$f" | cut -c1-10 > %q; done\n' "$TMP/invoked" "$TMP/midmode" > "$STUB/codex"
chmod +x "$STUB/codex"

run() { ( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$OUT" \
          BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 ); }

echo "── dispatch.sh saved answers are owner-only (#1223) ─────────"

# 1. A successful codex dispatch under umask 022 saves a 0600 answer, ANSI stripped.
out="$(run)"; rc=$?
f="$(find "$OUT" -name 'dispatch-codex-*.txt' -type f | head -1)"
if [[ $rc -eq 0 && -n "$f" ]]; then
  perm="$(ls -l "$f" | cut -c1-10)"
  [[ "$perm" == "-rw-------" ]] && ok "saved answer is -rw------- under umask 022" \
    || bad "saved answer is $perm, want -rw-------"
  [[ "$(cat "$TMP/midmode" 2>/dev/null)" == "-rw-------" ]] && ok "the answer is -rw------- while codex writes it" \
    || bad "while codex wrote it the answer was $(cat "$TMP/midmode" 2>/dev/null || echo unseen), want -rw-------"
  [[ "$(cat "$f")" == "CODEX_OK" ]] && ok "ANSI clean-up still rewrote the answer" \
    || bad "answer not cleaned: $(od -c "$f" | head -2)"
else
  bad "codex dispatch failed or saved nothing (rc=$rc): $out"
fi
[[ -z "$(find "$OUT" -name '*.clean')" ]] && ok "no .clean copy left behind" || bad "a .clean copy was left behind"

# 2. If the private run directory cannot be created, nothing is dispatched and the run fails.
# root ignores the mode-500 directory, so this case cannot be staged there.
if [[ "$(id -u)" -eq 0 ]]; then
  echo "  (skipped: running as root, chmod 500 does not stop root from creating files)"
else
rm -f "$TMP/invoked"; chmod 500 "$OUT"
out="$(run)"; rc=$?
chmod 700 "$OUT"
if [[ $rc -ne 0 && ! -e "$TMP/invoked" && "$out" == *"could not create a private output directory"* ]]; then
  ok "an uncreatable run directory refuses the dispatch before codex runs"
else
  bad "uncreatable answer file: rc=$rc invoked=$([[ -e "$TMP/invoked" ]] && echo yes || echo no): $out"
fi
fi

# 3. The answer sits in a private per-run directory, so in a shared /tmp no one
#    else can read, pre-create or swap anything there.
d="$(dirname "$f")"
dperm="$(ls -ld "$d" | cut -c1-10)"
[[ "$d" == "$OUT"/dispatch-* && "$dperm" == "drwx------" ]] && ok "answer sits in a private run directory ($dperm)" \
  || bad "answer directory is $d ($dperm), want $OUT/dispatch-* at drwx------"

# 4. A $TMPDIR other users can write, with no sticky bit, is refused: they could
#    swap the run directory itself. The validator decides from modes and owners,
#    so these cases hold under root too.
SHARED="$TMP/shared"; mkdir -p "$SHARED"; chmod 777 "$SHARED"; rm -f "$TMP/invoked"
out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$SHARED" \
        BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
if [[ $rc -ne 0 && ! -e "$TMP/invoked" && "$out" == *"must be owned by you or root"* ]]; then
  ok "a world-writable, non-sticky \$TMPDIR is refused before codex runs"
else
  bad "world-writable \$TMPDIR: rc=$rc invoked=$([[ -e "$TMP/invoked" ]] && echo yes || echo no): $out"
fi
# A private $TMPDIR under that shared parent is refused too: the parent's other
# writers can rename the whole subtree.
mkdir -p "$SHARED/private"; chmod 700 "$SHARED/private"; rm -f "$TMP/invoked"
out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$SHARED/private" \
        BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
[[ $rc -ne 0 && ! -e "$TMP/invoked" && "$out" == *"every directory above it"* ]] \
  && ok "a private \$TMPDIR under a world-writable, non-sticky parent is refused" \
  || bad "private \$TMPDIR under a shared parent: rc=$rc invoked=$([[ -e "$TMP/invoked" ]] && echo yes || echo no): $out"
# On macOS an ACL can grant delete_child with the mode bits still 0700.
if [[ "$OSTYPE" == darwin* ]]; then
  ACLD="$TMP/acl"; mkdir -p "$ACLD"; chmod 700 "$ACLD"; rm -f "$TMP/invoked"
  if chmod +a "group:everyone allow delete_child" "$ACLD" 2>/dev/null; then
    out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$ACLD" \
            BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
    [[ $rc -ne 0 && ! -e "$TMP/invoked" ]] && ok "a mode-700 \$TMPDIR whose ACL allows delete_child is refused (macOS)" \
      || bad "delete_child-ACL \$TMPDIR was accepted (rc=$rc): $out"
    # A read-only, non-inheriting grant cannot swap anything or reach the run directory.
    acl_set() { chmod -N "$ACLD" && chmod +a "$1" "$ACLD" || { bad "could not set ACL '$1' on the fixture"; return 1; }; }
    acl_set "group:everyone allow list,search"; rm -f "$TMP/invoked"
    out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$ACLD" \
            BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
    [[ $rc -eq 0 && -e "$TMP/invoked" ]] && ok "a read-only, non-inheriting allow ACL is accepted (macOS)" \
      || bad "read-only ACL \$TMPDIR was refused (rc=$rc): $out"
    # The same read grant made inheritable would reach into the run directory.
    acl_set "group:everyone allow list,search,file_inherit,directory_inherit"; rm -f "$TMP/invoked"
    out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$ACLD" \
            BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
    [[ $rc -ne 0 && ! -e "$TMP/invoked" ]] && ok "an inheritable allow ACL is refused (macOS)" \
      || bad "inheritable-ACL \$TMPDIR was accepted (rc=$rc): $out"
    # One write-type right anywhere in an otherwise read-only list refuses it.
    acl_set "group:everyone allow list,search,readattr,add_file"; rm -f "$TMP/invoked"
    out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$ACLD" \
            BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
    [[ $rc -ne 0 && ! -e "$TMP/invoked" ]] && ok "a write-type right at the end of an allow list is refused (macOS)" \
      || bad "add_file at the end of an allow list was accepted (rc=$rc): $out"
    chmod -N "$ACLD"
  else
    echo "  (skipped: chmod +a failed)"
  fi
fi
chmod 1777 "$SHARED"; rm -f "$TMP/invoked"
out="$( umask 022; PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$SHARED" \
        BUSDRIVER_STATE_DIR="$TEST_STATE" /bin/bash "$DISPATCH" --cli codex --prompt p 2>&1 )"; rc=$?
[[ $rc -eq 0 && -e "$TMP/invoked" ]] && ok "the same directory with the sticky bit (like /tmp) is accepted" \
  || bad "sticky \$TMPDIR was refused (rc=$rc): $out"

echo ""
echo "  $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
