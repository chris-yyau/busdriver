# shellcheck shell=bash disable=SC2034   # sourced library: ERR and HINT are read by the suites
# tests/lib/uora-test-env.sh — shared setup for the ego lite transport suites
# (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md, "Tests"). Source it after setting DIR to the
# checkout root. In-process suites call uora_inproc after sourcing the adapter; out-of-process suites rely on
# the PATH shims alone, since the seams are never read from the environment.
UORA_JQ=/usr/bin/jq
UORA_N=0
FAIL=0
pass() { echo "OK:   $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

uora_env() {
  T="$(mktemp -d)" && [ -n "$T" ] || { echo "FAIL: mktemp" >&2; exit 1; }   # never let the trap see "/"
  T="$(cd "$T" && pwd -P)" && [ -n "$T" ] || { echo "FAIL: mktemp" >&2; exit 1; }
  export HOME="$T/home"
  mkdir -p "$HOME/.claude" "$T/bin" "$T/out"
  uora_fake_home
  uora_shims "$T/bin"
  printf 'Critique this design.\n' > "$T/prompt.txt"
  trap 'pkill -f "$T/" 2>/dev/null; rm -rf "$T"' EXIT INT TERM
}

# uora_fake_home: the fake's data dir under the current $HOME (the fake sees only HOME).
uora_fake_home() {
  F="$HOME/.uora-fake"
  mkdir -p "$F"
  cp "$DIR/tests/fixtures/ultra-oracle/answer-ok.json" "$DIR/tests/fixtures/ultra-oracle/answer-cjk.json" "$F/"
  : > "$F/scenario"
}

# uora_shims <bindir>: uname (Darwin), open, pgrep, sleep and ego-browser, put first on PATH. A suite that
# reached the operator's real ego-browser would send a real consult, so this aborts unless the fake is the one
# that resolves. The trusted resolver refuses a binary inside the caller's checkout and fails closed when the
# caller's directory is in no git repo, so an out-of-process suite runs its wrappers from a git repo that does
# not contain <bindir>.
uora_shims() {
  local d
  d="$(cd "$1" && pwd -P)" || exit 1
  printf '#!/bin/sh\ncase "$1" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$d/uname"
  # Only the adapter's own question is answered here; the suites use the real pgrep too.
  printf '#!/bin/sh\n[ "$*" = "-x ego lite" ] || exec /usr/bin/pgrep "$@"\n[ ! -e "$HOME/.uora-fake/closed" ]\n' > "$d/pgrep"
  # The first J-poll waits 15 s; out-of-process suites cannot reassign that, so the shim shortens just it.
  printf '#!/bin/sh\n[ "$1" = 15 ] && set -- 0.2\nexec /bin/sleep "$@"\n' > "$d/sleep"
  cat > "$d/open" <<'EOF'
#!/bin/sh
echo "$*" >> "$HOME/.uora-fake/opens"
case "$(cat "$HOME/.uora-fake/open-mode" 2>/dev/null)" in
  fail) exit 1 ;;
  hang) while :; do /bin/sleep 1; done ;;
esac
rm -f "$HOME/.uora-fake/closed"
exit 0
EOF
  cp "$DIR/tests/lib/fake-ego-browser.sh" "$d/ego-browser"
  chmod +x "$d/uname" "$d/pgrep" "$d/sleep" "$d/open" "$d/ego-browser"
  PATH="$d:$(uora_path_without_ego "$d")" || exit 1; export PATH
  uora_assert_fake "$d/ego-browser"
}

# uora_path_without_ego <dir>: PATH with a copy, as links under <dir>, in place of every directory that holds an
# ego-browser, less that one file. The trusted resolver can refuse the fake, and must then have no other
# ego-browser to go on to.
uora_path_without_ego() {
  local IFS=: p out="" n=0
  for p in $PATH; do
    if [ -e "$p/ego-browser" ]; then
      n=$((n + 1)); mkdir -p "$1/path.$n" && ln -s "$p"/* "$1/path.$n/" && rm -f "$1/path.$n/ego-browser" || exit 1
      p="$1/path.$n"
    fi
    out="$out${out:+:}$p"
  done
  printf '%s' "$out"
}

# uora_assert_fake <path>: ends the suite unless <path> is what "ego-browser" resolves to and is the fake.
uora_assert_fake() {
  if [ "$(type -aP ego-browser | sort -u)" != "$1" ] || ! cmp -s "$1" "$DIR/tests/lib/fake-ego-browser.sh"; then
    echo "FAIL: ego-browser resolves to '$(command -v ego-browser)', not to this suite's fake; refusing to run" >&2
    exit 1
  fi
}

uora_inproc() {   # after "source scripts/lib/ultra-oracle.sh"
  uora_assert_fake "$(cd "$T/bin" && pwd -P)/ego-browser"
  _ULTRA_ORACLE_PLATFORM=Darwin
  _ULTRA_ORACLE_EGO_BIN="$(cd "$T/bin" && pwd -P)/ego-browser"
  _UORA_POLL_SECS=0 _UORA_RATE_SECS=0
}

# uora_scenario [<key=VALUE>…]: what the fake answers, on top of a consult that works. key is ping, open,
# upload, get, close or a snippet's name; "key*=VALUE" answers every later call too. See fake-ego-browser.sh.
uora_scenario() {
  rm -rf "$F"/call.* "$F"/used.* "$F/calls" "$F/opens" "$F/skew" "$F/acted" "$F/stopped" "$F/waiting" "$F/outliving" "$F/core.pid" "$F/placeholder" "$F/bad-argv" "$F/mutate"
  [ -z "${UORA_MUTATE:-}" ] || cp "$UORA_MUTATE" "$F/mutate"   # a jq filter the fake applies to its answer
  : > "$F/scenario"
  [ $# = 0 ] || printf '%s\n' "$@" > "$F/scenario"
}

uora_calls() { [ -f "$F/calls" ] && cut -d' ' -f1 "$F/calls" | tr '\n' ' '; }           # the steps made, in order
uora_count() { uora_calls | tr ' ' '\n' | grep -cx -- "$1" || :; }                       # how often one was made
uora_rd() { ls -td "$HOME/.cache/busdriver/ultra-oracle"/run-* 2>/dev/null | head -1; }  # the newest run dir
uora_lock() { ls "$HOME/.cache/busdriver"/ultra-oracle.*.lock 2>/dev/null | head -1; }   # the held lock, if any
# uora_only_record: every run dir holds only record.json.
uora_only_record() {
  local d
  for d in "$HOME/.cache/busdriver/ultra-oracle"/run-*; do
    [ -d "$d" ] || continue
    [ "$(ls -A "$d")" = record.json ] || return 1
  done
}

rec() { $UORA_JQ -r "$1" "$(uora_rd)/record.json"; }

# uora_fast_clock: the fake's "+SECS" moves the adapter's clock, and its 1 s naps pass at once (UORA_REAL_NAPS=1
# makes them real again, for a consult that waits on work the fake does in real time).
uora_fast_clock() {
  _uora_now() { echo $(( $(date +%s) + $(cat "$F/skew" 2>/dev/null || echo 0) )); }
  sleep() {
    if [ "$1" != 1 ] || [ -n "${UORA_REAL_NAPS:-}" ]; then command sleep "$@"; return; fi
    echo $(( $(cat "$F/skew" 2>/dev/null || echo 0) + 1 )) > "$F/skew"
    command sleep 0.02
  }
}

# uora_order_on, uora_order: records the published files, the unlock and the .rc in the order they happen.
uora_order_on() {
  command rm -f "$T/order"
  mv() { command mv "$@" && echo "${!#}" >> "$T/order"; }
  rm() { case "$*" in *.lock) echo unlock >> "$T/order" ;; esac; command rm "$@"; }
}
uora_order() {   # the last consult's order, with $OUT as OUT; ends the recording
  unset -f mv rm
  sed -n -e "s#^$OUT#OUT#p" -e 's#^.*/record.json$#record#p' -e '/^unlock$/p' "$T/order" | uniq | tr '\n' ' '
}

# chk <label> <ST> <first .err line> [<hint substring>] [<kept lock: 1>]: the last consult's outcome. Every
# consult must also release the lock, leave only record.json, and call the CLI as the fake expects.
chk() {
  local bad=""
  [ "$ST" = "$2" ] || bad="$bad status"
  [ "$ERR" = "$3" ] || bad="$bad reason"
  [[ "$HINT" == *"${4:-}"* ]] || bad="$bad hint"
  if [ "${5:-}" = 1 ]; then [ -n "$(uora_lock)" ] || bad="$bad lock-released"; else [ -z "$(uora_lock)" ] || bad="$bad lock-kept"; fi
  uora_only_record || bad="$bad run-dir"
  [ ! -e "$F/placeholder" ] || bad="$bad placeholder"
  [ ! -e "$F/bad-argv" ] || bad="$bad argv"
  [ "${5:-}" = 1 ] || rm -f "$(uora_lock)"   # one failure must not make the next consult wait
  if [ -z "$bad" ]; then pass "$1"; else fail "$1:$bad (ST=$ST ERR=$ERR HINT=$HINT calls=$(uora_calls))"; fi
}

# uora_run <blocking|background> [<key=VALUE>…]: one consult through _uora_consult. Sets OUT, ST (the
# blocking token, or the background .rc), ERR (first .err line), HINT and SAID (the core's stderr).
uora_run() {
  local mode="$1" i=0
  shift
  uora_scenario "$@"
  UORA_N=$((UORA_N + 1)); OUT="$T/out/c$UORA_N.md"
  if [ "$mode" = blocking ]; then
    ST="$(_uora_consult --prompt-file "$T/prompt.txt" --out "$OUT" --mode blocking ${UORA_CAP:+--timeout-cap-seconds "$UORA_CAP"} 2>"$T/said")"
    SAID="$(cat "$T/said")"
  else
    ST="$(_uora_consult --prompt-file "$T/prompt.txt" --out "$OUT" --mode background ${UORA_CAP:+--timeout-cap-seconds "$UORA_CAP"})"
    if [ "$ST" = dispatched ]; then
      while [ ! -f "$OUT.rc" ] && [ "$i" -lt 600 ]; do sleep 0.2; i=$((i + 1)); done
      ST="rc=$(cat "$OUT.rc" 2>/dev/null)"
    fi
    SAID="$(cat "$OUT.dispatch.err" 2>/dev/null)"
  fi
  ERR="$(head -1 "$OUT.err" 2>/dev/null)"
  HINT="$(cat "$OUT.hint" 2>/dev/null)"
}
