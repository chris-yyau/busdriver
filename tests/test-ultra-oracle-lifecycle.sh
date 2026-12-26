#!/bin/bash
# tests/test-ultra-oracle-lifecycle.sh — the ego lite transport's seams, probe, resolver, call environment
# and clock (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md, Sequence step 1).
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Canonical: the resolver prints /private/var, not the /var symlink mktemp returns on macOS.
T="$(mktemp -d)" && [ -n "$T" ] && T="$(cd "$T" && pwd -P)" && [ -n "$T" ] || { echo "FAIL: mktemp"; exit 1; }   # never let the rm -rf trap see the checkout
export HOME="$T/home"; mkdir -p "$HOME" "$T/bin"; cd "$T" || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
FAIL=0; pass() { echo "OK:   $1"; }; fail() { echo "FAIL: $1"; FAIL=1; }
export _ULTRA_ORACLE_PLATFORM=Hacked _ULTRA_ORACLE_EGO_BIN=/tmp/evil _UORA_POLL_SECS=1   # exported values must change nothing
# shellcheck source=/dev/null
source "$DIR/scripts/lib/ultra-oracle.sh"
[ "$_ULTRA_ORACLE_PLATFORM" = "$(uname -s)" ] && pass "an exported _ULTRA_ORACLE_PLATFORM changes nothing" || fail "platform taken from env"
[ -z "$_ULTRA_ORACLE_EGO_BIN" ] && pass "an exported _ULTRA_ORACLE_EGO_BIN changes nothing" || fail "ego-browser taken from env"
[ "$_UORA_POLL_SECS $_UORA_RATE_SECS" = "15 60" ] && pass "the poll pace is 15 s, and 60 s after a rate error" || fail "pace: $_UORA_POLL_SECS $_UORA_RATE_SECS"
[ "${_ULTRA_ORACLE_OPEN_CMD[*]}" = "open -g -a ego lite" ] && [ "${#_ULTRA_ORACLE_OPEN_CMD[@]}" = 4 ] && pass "default open command" || fail "open cmd"
[ "${_ULTRA_ORACLE_PGREP_CMD[*]}" = "pgrep -x ego lite" ] && pass "default process check" || fail "pgrep cmd"
unset _ULTRA_ORACLE_PLATFORM _ULTRA_ORACLE_EGO_BIN

# --- the probe
mk() { printf '#!/bin/bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
_uora_env_init
# The real CLI prints its version on stderr, over three lines.
mk ok     '[ "$*" = --version ] || exit 9; { echo "ego-browser 0.6.5.39"; echo "  chromium 158.0.8127.89"; } >&2'
mk newer  'echo "ego-browser 0.10.0" >&2'
mk oldver 'echo "ego-browser 0.6.4.99" >&2'
mk suffix 'echo "ego-browser 0.6.5-invalid" >&2'
mk nover  '{ echo "ego-browser dev"; echo "  chromium 158.0.8127.89"; } >&2'
mk broken 'echo "ego-browser 0.6.5.39" >&2; exit 1'
mk hang   'sleep 60'
_uora_probe "$T/bin/ok" /usr/bin:/bin && pass "probe: the oldest measured version" || fail "probe refused 0.6.5"
_uora_probe "$T/bin/newer" /usr/bin:/bin && pass "probe: a newer version" || fail "probe refused 0.10.0"
for b in oldver suffix nover broken; do
  _uora_probe "$T/bin/$b" /usr/bin:/bin && fail "probe accepted: $b" || pass "probe: $b -> unavailable"
done
_uora_ver_ge 2.10.0 2.9.9 && _uora_ver_ge 2.1.295 2.1.295 && ! _uora_ver_ge 2.1.29 2.1.295 && ! _uora_ver_ge 1.x.0 1.0.0 \
  && pass "_uora_ver_ge is numeric per field and fails closed" || fail "_uora_ver_ge"
s=$SECONDS; _uora_probe "$T/bin/hang" /usr/bin:/bin && fail "hanging --version accepted" || pass "probe: hanging --version -> unavailable"
# 15 s budget + 5 s kill grace for a TERM-deaf child = 20 s, plus slack for a slow shared runner (#1231).
[ $((SECONDS - s)) -le 25 ] && pass "probe bounded at 15 s" || fail "probe took $((SECONDS - s)) s"
# shellcheck disable=SC2016  # expands in the fake
mk envdump 'env > "$HOME/probe-env"; echo 0.6.5 >&2'
UORA_SECRET=1 _uora_probe "$T/bin/envdump" /usr/bin:/bin
[ -s "$HOME/probe-env" ] || fail "the env-dump probe never ran"
grep -q UORA_SECRET "$HOME/probe-env" && fail "caller env leaked into the probe" || pass "probe env is the allowlist"
# timeout and env themselves run with no loader variable (env -i only cleans the child). A stand-in
# _portable_timeout records its own environment, then runs the command.
eval "_orig_$(declare -f _portable_timeout)"
_portable_timeout() { env > "$HOME/pt-env"; shift; "$@"; }
LD_AUDIT=x LD_LIBRARY_PATH=x DYLD_LIBRARY_PATH=x DYLD_FRAMEWORK_PATH=x _uora_probe "$T/bin/ok" /usr/bin:/bin >/dev/null
[ -s "$HOME/pt-env" ] || fail "the stand-in timeout never ran"
grep -qE '^(LD_|DYLD_)' "$HOME/pt-env" && fail "a loader variable reached timeout/env: $(grep -E '^(LD_|DYLD_)' "$HOME/pt-env" | head -1)" \
  || pass "probe: no loader variable reaches timeout or env"
eval "$(declare -f _orig__portable_timeout | sed '1s/^_orig__portable_timeout/_portable_timeout/')"

# --- the resolver: the seam wins only when absolute
_ULTRA_ORACLE_EGO_BIN=relative; _uora_resolve_ego >/dev/null && fail "relative ego-browser accepted" || pass "non-absolute ego-browser -> unavailable"
_ULTRA_ORACLE_EGO_BIN="$T/bin/ok"; [ "$(_uora_resolve_ego)" = "$T/bin/ok"$'\t'"/usr/bin:/bin" ] && pass "seam resolves" || fail "seam"
_ULTRA_ORACLE_EGO_BIN=""
cp "$T/bin/ok" "$T/bin/ego-browser"
# The resolver refuses a binary outside any git repo or inside the caller's checkout, so it runs
# from a throwaway repo that does not contain $T/bin.
mkdir -p "$T/repo/bin" && git -C "$T/repo" init -q
r="$(cd "$T/repo" && PATH="$T/bin:/usr/bin:/bin" _uora_resolve_ego)" && [ "${r%%$'\t'*}" = "$T/bin/ego-browser" ] \
  && pass "the trusted resolver finds an ego-browser on PATH outside the repo" || fail "resolver: '$r'"
cp "$T/bin/ok" "$T/repo/bin/ego-browser"
r="$(cd "$T/repo" && PATH="$T/repo/bin:/usr/bin:/bin" _uora_resolve_ego)" && fail "resolver took the repo's own ego-browser: '$r'" \
  || pass "an ego-browser inside the caller's checkout -> unavailable"

# --- the page files: all present, and no symlink
_uora_page_ok && pass "every page file is present" || fail "a page file is missing"
save="$_UORA_PAGE_DIR"; cp -R "$save" "$T/page"; _UORA_PAGE_DIR="$T/page"
rm "$T/page/j-poll.js"; _uora_page_ok && fail "a missing page file accepted" || pass "a missing page file is refused"
ln -s "$save/j-poll.js" "$T/page/j-poll.js"; _uora_page_ok && fail "a symlinked page file accepted" || pass "a symlinked page file is refused"
_UORA_PAGE_DIR="$save"

# --- a clock that fails or prints garbage is rc 1 from _uora_now, and leaves no time
mkdir -p "$T/badclock"; printf '#!/bin/bash\necho garbage\n' > "$T/badclock/date"; chmod +x "$T/badclock/date"
( PATH="$T/badclock:/usr/bin:/bin"; _uora_now >/dev/null ) && fail "_uora_now accepted a non-numeric clock" || pass "_uora_now: non-numeric clock -> rc 1"
[ "$( PATH="$T/badclock:/usr/bin:/bin"; _uora_until 99999999999 )" = 0 ] && pass "an unreadable clock leaves no time" || fail "time left with a bad clock"

[ "$FAIL" = 0 ] && echo "PASS test-ultra-oracle-lifecycle" || exit 1
