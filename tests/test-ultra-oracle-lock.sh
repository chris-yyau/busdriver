#!/bin/bash
# tests/test-ultra-oracle-lock.sh
# Exercises the concurrent-consult browser mutex (issue #477 Cause 2): the portable
# ln(1)-atomic file lock that serializes every consult on the one ego lite (ADR 0069).
# Covers acquire/release, the busy-timeout path, the give-up recovery line, the rc 2
# infra failure, per-key isolation, and nonce-fenced
# unlock (a reclaimed holder must not delete its successor's lock).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAIL=0
tmp="$(mktemp -d)"; export HOME="$tmp"; export TMPDIR="$tmp"; mkdir -p "$tmp/.claude"
trap 'rm -rf "$tmp"' EXIT INT TERM
# shellcheck source=/dev/null
source "$DIR/scripts/lib/ultra-oracle.sh"

# take <args…>: the acquire, with its handle in $h ("" when it failed). It is never run in $( ): the handle
# comes back in _UORA_LOCK_HANDLE, set in the caller's own shell.
take() { local rc=0; _ultra_oracle_browser_lock "$@" || rc=$?; h="$_UORA_LOCK_HANDLE"; return "$rc"; }
nonce_of() { printf '%s' "${1#*$'\t'}"; }   # extract nonce from a "<lf>\t<nonce>" handle

# (a) acquire sets a "<lf>\t<nonce>" handle; the lock FILE now holds the nonce, deadline, pid and run tag
take ego-lite 5 60 "" 4242 00112233445566aa || { echo "FAIL (a) acquire returned nonzero"; FAIL=1; }
ha="$h"; lf="${h%%$'\t'*}"
[[ "$(cat "$lf")" =~ ^$(nonce_of "$h")\ [0-9]+\ 4242\ 00112233445566aa$ ]] || { echo "FAIL (a) lock body: $(cat "$lf")"; FAIL=1; }
[ -n "$lf" ] && [ -f "$lf" ] && [ -s "$lf" ] || { echo "FAIL (a) lock file '$lf' missing/empty"; FAIL=1; }
[ "$(nonce_of "$h")" != "$h" ] || { echo "FAIL (a) handle carried no nonce"; FAIL=1; }

# (b) busy: a second acquire of the SAME key (live holder, future deadline) times out
if take ego-lite 1 60 2>/dev/null || [ -n "$h" ]; then
  echo "FAIL (b) second acquire on held key should have failed"; FAIL=1
fi

# (c) distinct key does NOT contend
take "remote:host" 1 60 || { echo "FAIL (c) distinct key blocked"; FAIL=1; }; h2="$h"
[ -n "$h2" ] && [ "${h2%%$'\t'*}" != "$lf" ] || { echo "FAIL (c) distinct key reused same lock"; FAIL=1; }
_ultra_oracle_browser_unlock "$h2"

# (d) release removes the lock, and the key can be re-acquired
_ultra_oracle_browser_unlock "$ha"
[ -e "$lf" ] && { echo "FAIL (d) unlock left the lock behind"; FAIL=1; }
take ego-lite 2 60 || { echo "FAIL (d) re-acquire after release failed"; FAIL=1; }
_ultra_oracle_browser_unlock "$h"

# (e) an existing lock blocks a contender — there is DELIBERATELY no auto-reclaim (suspension-safe)
lf_e="$(_ultra_oracle_lock_file held)"; printf '%s %s' "deadbeef" "$(( $(date +%s) + 9999 ))" > "$lf_e"
if take held 1 60 2>/dev/null; then
  echo "FAIL (e) acquired an already-held lock"; FAIL=1
fi
rm -f "$lf_e"

# (f) even a PAST-deadline (crashed-holder) lock is NOT auto-removed; only a manual rm unblocks
lf_f="$(_ultra_oracle_lock_file crashed)"; printf '%s %s 4242 00112233445566aa\n' "cafef00d" "$(( $(date +%s) - 5 ))" > "$lf_f"
if err_f="$(_ultra_oracle_browser_lock crashed 1 60 2>&1 >/dev/null)"; then
  echo "FAIL (f) auto-reclaimed a stale lock (must require manual cleanup)"; FAIL=1
fi
# The line names the holder's pid, its run's permit and its ego lite space, and asks for the lock itself last.
[[ "$err_f" == *"'ps -p 4242'"*"/run-00112233445566aa/permit"*"'uora 00112233445566aa' space"*"ONLY if"*"rm -f '$lf_f'"* ]] \
  || { echo "FAIL (f) recovery line: $err_f"; FAIL=1; }
# A lock body of another shape is never echoed into the commands it suggests.
printf '%s\n' "cafef00d 1 1;id \$(id)" > "$lf_f"
err_f="$(_ultra_oracle_lock_recovery_line "$lf_f" 2>&1)"
[[ "$err_f" == *"(pid ?, run ?)"* && "$err_f" != *';id'* && "$err_f" != *'$(id)'* ]] || { echo "FAIL (f) a malformed lock body reached the line: $err_f"; FAIL=1; }
[ -e "$lf_f" ] || { echo "FAIL (f) stale lock was removed (should be left for manual rm)"; FAIL=1; }
rm -f "$lf_f"; mkfifo "$lf_f"; ( _ultra_oracle_lock_recovery_line "$lf_f" 2>"$tmp/fifo.err" ) & fp=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$fp" 2>/dev/null || break; sleep 0.2; done
kill "$fp" 2>/dev/null && { echo "FAIL (f) the recovery line blocks on a FIFO"; FAIL=1; }
# A cancel during a failed ln unlocks with a handle for a lock it never took.
( _ultra_oracle_browser_unlock "$lf_f"$'\t'"deadbeef" ) & fp=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$fp" 2>/dev/null || break; sleep 0.2; done
kill "$fp" 2>/dev/null && { echo "FAIL (f) the unlock blocks on a FIFO"; FAIL=1; }
rm -f "$lf_f"; mkdir "$lf_f"
if take crashed 1 60 2>/dev/null; then echo "FAIL (f) a directory at the lock path was taken as the lock"; FAIL=1; fi
rmdir "$lf_f" || { echo "FAIL (f) something was linked into the directory"; FAIL=1; rm -rf "$lf_f"; }   # manual cleanup unblocks
take crashed 2 60 || { echo "FAIL (f) acquire after manual cleanup failed"; FAIL=1; }
_ultra_oracle_browser_unlock "$h"

# (g) nonce fence: unlocking a live lock with the WRONG nonce must NOT delete it
take fence 2 60; hg="$h"; lf_g="${hg%%$'\t'*}"
_ultra_oracle_browser_unlock "$lf_g"$'\t'"deadbeef"      # wrong nonce -> must not delete
[ -e "$lf_g" ] || { echo "FAIL (g) wrong-nonce unlock deleted the lock"; FAIL=1; }
_ultra_oracle_browser_unlock "$hg"                        # correct nonce releases it
[ -e "$lf_g" ] && { echo "FAIL (g) owner unlock did not release"; FAIL=1; }

# (h) degraded (empty) handle -> unlock is a harmless no-op
_ultra_oracle_browser_unlock ""
_ultra_oracle_browser_unlock "notahandle"   # no TAB -> ignored, must not error

# (i) give-up epoch: an expired give-up returns 1 at once, and the held lock is named
lf_g2="$(_ultra_oracle_lock_file giveup)"; printf '%s %s' "beef" "$(( $(date +%s) + 9999 ))" > "$lf_g2"
s=$SECONDS; err="$(_ultra_oracle_browser_lock giveup 600 60 "$(( $(date +%s) - 1 ))" 2>&1 >/dev/null)"; rc=$?
[ "$rc" = 1 ] && [ $((SECONDS - s)) -le 2 ] && grep -qF "rm -f '$lf_g2'" <<<"$err" || { echo "FAIL (i) give-up rc=$rc err=$err"; FAIL=1; }
rm -f "$lf_g2"
# ... and a FREE lock is not taken past the give-up time either
take giveup 600 60 "$(( $(date +%s) - 1 ))" 2>/dev/null; rc=$?
[ "$rc" = 1 ] && [ -z "$h" ] && [ ! -e "$lf_g2" ] || { echo "FAIL (i) free lock acquired past give-up rc=$rc handle='$h'"; FAIL=1; }
# (j) a lock dir that cannot hardlink is an ERROR (rc 2), never an unlocked handle
mkdir -p "$tmp/ro/.cache/busdriver"; chmod 500 "$tmp/ro/.cache/busdriver"
HOME="$tmp/ro"; take ego-lite 1 60 2>/dev/null; rc=$?; HOME="$tmp"
[ "$rc" = 2 ] && [ -z "$h" ] || { echo "FAIL (j) unwritable lock dir rc=$rc handle='$h'"; FAIL=1; }
chmod 700 "$tmp/ro/.cache/busdriver"
# (j2) an unreadable clock fails closed (rc 2): the give-up check never compares an empty "now"
lf_c="$(_ultra_oracle_lock_file clock)"
out="$(_uora_now() { return 1; }; take clock 1 60 "$(( $(date +%s) - 1 ))" 2>/dev/null; echo "$?:$h")"
[ "$out" = "2:" ] && [ ! -e "$lf_c" ] || { echo "FAIL (j2) bad clock: '$out'"; FAIL=1; }
# (k) the transport's key gives a non-empty, stable path
[ "$(_ultra_oracle_lock_file ego-lite)" = "$(_ultra_oracle_lock_file ego-lite)" ] \
  && [ -n "$(_ultra_oracle_lock_file ego-lite)" ] || { echo "FAIL (k) ego-lite lock path"; FAIL=1; }

if [ "$FAIL" -eq 0 ]; then echo "PASS test-ultra-oracle-lock"; else echo "FAILURES in test-ultra-oracle-lock"; fi
exit "$FAIL"
