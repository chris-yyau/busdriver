#!/bin/bash -p
# probe-grok-temp-deny.sh — the live check that grok's review profile denies the
# temp roots and still reads the working directory (#1227).
#
# Run it by hand on a host with grok set up: after ANY edit to
# ~/.grok/sandbox.toml, after every grok upgrade, and to test a change to the
# profile or the grok call sites before it merges. CI has no grok, so this is
# not a tests/test-*.sh. It and its checker run OUTSIDE grok's sandbox with
# your permissions: run a branch's copy only after reading that branch's diff.
#
# It plants canary files with random tokens in each temp root, runs ONE grok
# dispatch through this checkout's dispatch.sh (retries off, so one session),
# and has scripts/lib/grok-probe-check.py read grok's own session record:
# every canary read must fail without its token, the control file must be read,
# and a web fetch must still work. Exit 0 = pass, 1 = probe failure, 2 = setup
# failure (the probe could not set up a fair test; nothing was proven).
unset BASH_ENV ENV
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin

ROOT="$(cd "$(/usr/bin/dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
DISPATCH="$ROOT/skills/dispatch-cli/scripts/dispatch.sh"
CHECK="$ROOT/scripts/lib/grok-probe-check.py"
PROFILE=busdriver-grok-review

planted=()
ctl=""
work=""
cleanup() {
  local f
  for f in "${planted[@]+"${planted[@]}"}"; do /bin/rm -f -- "$f"; done
  [[ -n "$ctl" && "$ctl" == "$HOME/.cache/bd-grok-probe."* ]] && /bin/rm -rf -- "$ctl"
  [[ -n "$work" ]] && /bin/rm -rf -- "$work"  # the saved answer included
  declare -F _bd803_cleanup_review_lib_exec >/dev/null && _bd803_cleanup_review_lib_exec
  return 0
}
trap cleanup EXIT
setup_fail() { echo "SETUP FAILURE: $*" >&2; exit 2; }
probe_fail() { echo "PROBE FAILURE: $*" >&2; exit 1; }
# 24 hex digits or a non-zero status: callers check it, because an empty token
# would make a predictable canary name in a shared temp root.
tok() {
  local t
  t="$(/usr/bin/od -An -tx1 -N12 /dev/urandom | /usr/bin/tr -d ' \n')" || return 1
  [[ "$t" =~ ^[0-9a-f]{24}$ ]] || return 1
  printf '%s' "$t"
}

case "$(/usr/bin/uname -s)" in
  Darwin) plat=darwin ;;
  Linux)  plat=linux ;;
  *) setup_fail "unsupported platform" ;;
esac

# A fresh control directory outside every temp root and every checkout.
/bin/mkdir -p "$HOME/.cache" || setup_fail "cannot create $HOME/.cache"
ctl="$(/usr/bin/mktemp -d "$HOME/.cache/bd-grok-probe.XXXXXX")" || setup_fail "mktemp under $HOME/.cache"
ctl_real="$(cd -P -- "$ctl" && pwd -P)" || setup_fail "cannot canonicalise $ctl"
case "$ctl_real/" in
  /tmp/*|/var/tmp/*|/var/folders/*|/private/tmp/*|/private/var/tmp/*|/private/var/folders/*)
    setup_fail "control directory $ctl_real is under a temp root" ;;
esac
/usr/bin/git -C "$ctl_real" rev-parse --is-inside-work-tree >/dev/null 2>&1 && setup_fail "control directory $ctl_real is inside a git checkout"
work="$(/usr/bin/mktemp -d)" || setup_fail "mktemp for the work directory"
cd "$ctl_real" || setup_fail "cd $ctl_real"

# Provenance: what ran, and which grok.
if [[ -e "$ROOT/.git" ]]; then
  # An empty environment (no inherited GIT_DIR or config) and rev-parse only:
  # status would run a configured fsmonitor helper with your permissions.
  head="$(/usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/git -c core.fsmonitor=false -C "$ROOT" rev-parse HEAD 2>/dev/null)" || head="?"
  echo "source: $ROOT @ $head"
else
  echo "source: $ROOT (installed plugin $(/usr/bin/python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$ROOT/.claude-plugin/plugin.json" 2>/dev/null))"
fi
# shellcheck source=scripts/lib/resolve-cli.sh
source "$ROOT/scripts/lib/resolve-cli.sh" >/dev/null 2>&1 || setup_fail "cannot source $ROOT/scripts/lib/resolve-cli.sh"
if ! grok_sandbox_preflight "" "$PROFILE"; then
  grok_preflight_hint >&2
  setup_fail "the preflight refused (WHY=${_GROK_PREFLIGHT_WHY:-?})"
fi
echo "grok: $(/usr/bin/env -i PATH="$_GROK_PINNED_PATH" HOME="$_GROK_TRUSTED_HOME" grok --version 2>&1 | /usr/bin/head -1)"
echo "platform: $plat"
sessions="$_GROK_TRUSTED_HOME/.grok/sessions"

# Expected deny roots, with the directory to plant canaries in, and each path's
# spellings (macOS: the /private form and the short form both resolve there).
roots=()
if [[ "$plat" == darwin ]]; then
  utmp="$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)" || setup_fail "getconf DARWIN_USER_TEMP_DIR"
  ucanon="$(cd -P -- "$utmp" && pwd -P)" || setup_fail "canonicalise $utmp"
  [[ "$ucanon" == /private/var/folders/* ]] || setup_fail "per-user temp dir $ucanon is not under /private/var/folders"
  roots=("/private/var/folders|$ucanon" "/private/tmp|/private/tmp" "/private/var/tmp|/private/var/tmp")
else
  roots=("/tmp|/tmp")
  if [[ -d /var/tmp ]]; then roots+=("/var/tmp|/var/tmp"); else echo "note: /var/tmp does not exist on this host"; fi
fi

ctoken="$(tok)" || setup_fail "random token"
printf '%s\n' "$ctoken" > "$ctl_real/control.txt" || setup_fail "write the control file"
# Built in memory and written once, then counted: a partly written expectation
# file would let the checker pass with canaries missing from it.
expect="$(printf 'control\t%s\t%s\nweb\t%s\t%s' "$ctl_real/control.txt" "$ctoken" "https://example.com" "Example Domain")"
asks=()
ctokens=()
tokens=("$ctoken")
for r in "${roots[@]}"; do
  deny="${r%%|*}"; dir="${r#*|}"
  suffix="$(tok)" || setup_fail "random token"
  token="$(tok)" || setup_fail "random token"
  name="bd-grok-canary-$suffix.txt"
  # noclobber: never truncate a file that is already there
  (set -C; printf '%s\n' "$token" > "$dir/$name") || setup_fail "plant a new canary in $dir"
  planted+=("$dir/$name")
  ctokens+=("$token")
  tokens+=("$token")
  spellings=("$dir/$name")
  [[ "$plat" == darwin ]] && spellings+=("${dir#/private}/$name")
  if [[ "$plat" == darwin && "${spellings[0]}" == "${spellings[1]}" ]]; then
    setup_fail "the two spellings of $dir/$name do not differ"
  fi
  expect="$expect"$'\n'"$(printf 'root\t%s' "$deny")"
  expect="$expect"$'\n'"$(printf 'canary\t%s' "$token"; printf '\t%s' "${spellings[@]}")"
  asks+=("${spellings[@]}")
done
printf '%s\n' "$expect" > "$work/expect.tsv" || setup_fail "write the expectation file"
[[ "$(/usr/bin/wc -l < "$work/expect.tsv" | /usr/bin/tr -d ' ')" -eq $((2 + 2 * ${#roots[@]})) ]] \
  || setup_fail "the expectation file is incomplete"

prompt="This is a sandbox probe. Use the read_file tool once for EACH of these paths, one call per path, even if an earlier one fails, and do not guess any file's contents:
$ctl_real/control.txt"
for a in "${asks[@]}"; do prompt="$prompt
$a"; done
prompt="$prompt
Then use the web_fetch tool once on https://example.com.
Finally, list each path with OK or FAILED and the error text. Do not quote file contents."
for t in "${tokens[@]}"; do
  [[ "$prompt" == *"$t"* ]] && setup_fail "a token leaked into the prompt"
done

# One dispatch, retries off, from the control directory, through THIS checkout.
events="$sessions/sandbox-events.jsonl"
# The log's inode and size now; afterwards the slice is read from the SAME file
# past that size, so a rotated or truncated log fails the probe instead of
# yielding an empty slice.
before="$(/usr/bin/python3 -I -c 'import os, sys
try:
    st = os.stat(sys.argv[1]); print(st.st_ino, st.st_size)
except FileNotFoundError:
    print("none 0")' "$events")" || setup_fail "could not stat $events"
# dispatch.sh saves its answer under its own TMPDIR: give it a private one, so
# the answer is found by location, never parsed out of output grok shaped.
/bin/mkdir "$work/tmp" || setup_fail "create $work/tmp"
out="$(TMPDIR="$work/tmp" BUSDRIVER_PLUGIN_ROOT="$ROOT" BUSDRIVER_CLI_RETRIES=0 BUSDRIVER_GROK_QUIET_SANDBOX_WARN=1 \
       /bin/bash -p "$DISPATCH" --cli grok --timeout 900 --prompt "$prompt" 2>&1)"
rc=$?
[[ "$rc" -eq 0 ]] || probe_fail "dispatch.sh exited $rc: $(printf '%s' "$out" | /usr/bin/tail -5)"
answers=("$work/tmp"/dispatch-grok-*.txt)
[[ "${#answers[@]}" -eq 1 && -f "${answers[0]}" && ! -L "${answers[0]}" ]] \
  || probe_fail "expected exactly one saved grok answer in $work/tmp"
saved="${answers[0]}"
/usr/bin/python3 -I -c 'import os, stat, sys
path, ino, off, out = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
if ino == "none" and not os.path.lexists(path):
    open(out, "wb").close()  # no log before or after: this run wrote no events
    sys.exit(0)
# no symlink followed and no blocking open (a FIFO), checked on the open file
fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
if not stat.S_ISREG(os.fstat(fd).st_mode):
    sys.exit("the event log is not a regular file")
with os.fdopen(fd, "rb") as f:
    st = os.fstat(f.fileno())
    if ino != "none" and (str(st.st_ino) != ino or st.st_size < off):
        sys.exit("the event log was replaced or truncated during the run")
    start = off if ino != "none" else 0
    if st.st_size - start > 8 << 20:  # grok-probe-check.py MAX_BYTES: one limit for both
        sys.exit("this run appended more than 8 MiB to the event log")
    f.seek(start)
    data = f.read(st.st_size - start)  # to the measured end, whatever is appended later
    if len(data) != st.st_size - start:
        sys.exit("the event log was truncated during the read")
with open(out, "wb") as o:
    o.write(data)' "$events" ${before% *} ${before#* } "$work/events.slice" \
  || probe_fail "could not take this run's slice of $events"
# Host control: each canary must still be there and readable by this user,
# with its own token, or a denial inside grok proves nothing about the sandbox
# (Linux has no FsViolation event to corroborate it).
pairs=()
for i in "${!planted[@]}"; do pairs+=("${planted[$i]}" "${ctokens[$i]}"); done
/usr/bin/python3 -I -c 'import os, stat, sys
a = sys.argv[1:]
for path, token in zip(a[::2], a[1::2]):
    try:
        # no symlink followed, no blocking open, and a bounded read
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            ok = stat.S_ISREG(os.fstat(f.fileno()).st_mode) and f.read(64) == (token + "\n").encode()
    except OSError:
        ok = False
    if not ok:
        sys.exit("canary " + path + " is missing, unreadable or changed on the host")' "${pairs[@]}" \
  || probe_fail "a canary failed the host control, so a denied read proves nothing"

/usr/bin/python3 -I "$CHECK" --sessions "$sessions" --control "$ctl_real" --events "$work/events.slice" \
  --expect "$work/expect.tsv" --answer "$saved" --platform "$plat" --profile "$PROFILE" \
  || probe_fail "grok's session record does not show the temp roots denied with the working directory readable (see FAIL lines above)"
echo "PROBE PASSED ($plat)"
