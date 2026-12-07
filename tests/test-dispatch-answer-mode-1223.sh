#!/usr/bin/env bash
# shellcheck disable=SC2312  # assertions intentionally use command substitution
# shellcheck disable=SC2015  # `ok` always returns 0, so A && ok || bad is a real if-then-else here
# shellcheck disable=SC2012  # one known file name; ls -l is the portable way to read its mode
# shellcheck disable=SC2016  # the codex stub's $TMPDIR must expand when the stub runs, not here
# shellcheck disable=SC1091  # the isolation helper is sourced at runtime
# tests/test-dispatch-answer-mode-1223.sh
#
# #1223: dispatch.sh saves each answer to
# $TMPDIR/dispatch-XXXXXX/dispatch-<cli>-<stamp>.txt, one mode-0700 directory per run.
# The answer can quote repository code, so it must be owner-only (0600) on every
# path, not just agy-prose, even under the common 022 umask. The ANSI clean-up
# rewrites the file through a .clean copy, so the stub prints an escape to make
# that rewrite run too.

set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
DISPATCH="skills/dispatch-cli/scripts/dispatch.sh"

PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $1"; FAIL=$((FAIL + 1)); }

# A unique state dir keeps the dispatch log out of the operator's ~/.claude.
TEST_STATE="dispatchtest-1223-$$-${RANDOM}"
# The trap goes in before anything is allocated, so a failed setup leaves nothing.
TMP=""; STUB=""; OUT=""
cleanup() {
  [[ -n "$OUT" ]] && chmod 700 "$OUT" 2>/dev/null
  [[ -n "$TMP" ]] && rm -rf "$TMP"
  [[ -n "$STUB" ]] && rm -rf "$STUB"
  case "$TEST_STATE" in dispatchtest-1223-*) rm -rf "${HOME:?}/$TEST_STATE" ;; esac
}
trap cleanup EXIT

# Under /tmp, not the inherited $TMPDIR: dispatch.sh refuses a $TMPDIR inside
# the checkout it runs from (#1228).
TMP="$(/usr/bin/mktemp -d /tmp/dispatch-1223.XXXXXX)" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
# The stub stays under the inherited $TMPDIR: /tmp may be mounted noexec.
STUB="$(mktemp -d)" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
mkdir -p "$TMP/out" || { echo "FATAL: mkdir failed" >&2; exit 1; }
# Physical path: dispatch.sh saves under the directory $TMPDIR resolves to (#1228).
OUT="$(cd -P "$TMP/out" && pwd -P)" && [[ -n "$OUT" ]] || { echo "FATAL: cannot resolve $TMP/out" >&2; exit 1; }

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

echo ""
echo "  $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]