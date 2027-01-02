#!/usr/bin/env bash
# test-grok-review-home-1228.sh — a grok review runs in a grok home of its own.
#
# grok's sandbox always lets it read $GROK_HOME, so a review that ran with
# GROK_HOME=~/.grok could read every earlier grok conversation (#1228). This
# drives the real grok-review-home.sh, and execute_review's grok arm with a
# stand-in grok, against a fixture home. That the kernel then denies ~/.grok
# is measured by hand (ADR 0082): CI has no grok.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
CHILD="$ROOT/scripts/lib/grok-review-home.sh"
FAILED=0
pass() { printf 'ok   — %s\n' "$1"; }
fail() { printf 'FAIL — %s\n' "$1"; FAILED=1; }

FX="$(mktemp -d)" && FX="$(cd "$FX" && pwd -P)" && [[ -d "$FX" ]] || exit 1
trap 'chmod -R u+rwX "$FX"; rm -rf "$FX"' EXIT
H="$FX/home"; G="$H/.grok"; B="$G/busdriver-homes"
SID=01a2cd5a-d8c2-7ea2-8d42-f54cd0860b03
SID2=01a2cd5a-d8c2-7ea2-8d42-f54cd0860b04

# The shipped example, edited the way its own notes say for this platform.
if [[ -x /usr/bin/dscl ]]; then
  acct="$(/usr/bin/dscl . -read "/Users/$(id -un)" NFSHomeDirectory | sed -n 's/^NFSHomeDirectory: //p')"
else
  acct="$(getent passwd "$(id -un)" | cut -d: -f6)"
fi
profile() {
  sed "s#/Users/YOU#$acct#g" "$ROOT/docs/examples/grok-sandbox.toml" | if [[ "$(uname -s)" == Linux ]]; then
    awk -v vt="$([[ -d /var/tmp ]] && echo 1)" '
      /^  "\/private\/tmp",/ { print "  \"/tmp\","; if (vt) print "  \"/var/tmp\","; next }
      /^  "\/private\// || /^  ".*\/\*\*",/ { next } { print }'
  else cat; fi
}
reset() {
  rm -rf "$H"; mkdir -p "$G/sessions" "$G/hooks" "$G/skills"; chmod 700 "$G/sessions"
  profile > "$G/sandbox.toml"
  echo 'default = "m"' > "$G/config.toml"
  echo pin > "$G/requirements.toml"; : > "$G/requirements.lock"
  : > "$G/experiments_remote_opt_out"
  echo FIXTURE-LOGIN > "$G/auth.json"; chmod 600 "$G/auth.json"
  echo creds > "$G/mcp_credentials.json"; echo hook > "$G/hooks/h.json"
}
child() { /usr/bin/env -i /bin/bash -p "$CHILD" "$@"; }
# Opens a home into D, or stops: the cases below write into it.
open() { D="$(child open "$H" 0000001200)"; D="${D#DIR=}"; [[ "$D" == "$B"/run.*.?????? && -d "$D" ]] || { fail "could not open a home, got '$D'"; exit 1; }; }
# Closes $D; sets err to what it said, and K to the name a home kept for its transcript has.
shut() { err="$(child close "$H" "$D" 2>&1)"; K="$B/kept.${D#"$B"/run.}"; }
homes() { ls -A "$B" 2>/dev/null | wc -l | tr -d ' '; }
refuses() { # <what>
  local out rc; out="$(child open "$H" 1200 2>/dev/null)"; rc=$?
  if [[ "$out" == WHY=review-home && "$rc" == 1 && "$(homes)" == 0 ]]; then pass "refuses, and leaves nothing: $1"
  else fail "$1 — got '$out' rc=$rc, homes left: $(homes)"; fi
}

reset
open
if [[ -d "$D/sessions" ]] && [[ "$(ls -ld "$D" "$B" | cut -c1-10 | sort -u)" == drwx------ ]]; then
  pass "a private home, mode 700, under ~/.grok/busdriver-homes"
else fail "open — $(ls -ld "$D" "$B" 2>&1)"; fi
[[ "$(cd "$D" && ls -A | LC_ALL=C sort | tr '\n' ' ')" == "auth.json config.toml experiments_remote_opt_out login.inode requirements.toml sandbox.toml sessions " ]] \
  && pass "it holds the profile, settings, policy and login, and no hooks, skills or MCP credentials" || fail "home holds: $(ls -A "$D")"
cmp -s "$G/sandbox.toml" "$D/sandbox.toml" && [[ "$G/auth.json" -ef "$D/auth.json" ]] \
  && pass "the profile is copied and the login is the operator's own file" || fail "profile copy or login link is wrong"

# Close: the transcript moves, the rest goes, the login stays.
mkdir -p "$D/sessions/%2Fp/$SID" "$D/sessions/%2Fp/$SID2" "$D/sessions/%2Fp/another-name" "$D/sessions/%2Fp/commands" "$D/sessions/.p/.s" "$G/sessions/%2Fp/$SID2" "$FX/outside/$SID"
echo new > "$D/sessions/%2Fp/$SID/chat.jsonl"; echo second > "$D/sessions/%2Fp/$SID2/chat.jsonl"; echo old > "$G/sessions/%2Fp/$SID2/chat.jsonl"
ln -s "$FX/outside" "$D/sessions/%2Flink"
shut
[[ "$(cat "$G/sessions/%2Fp/$SID/chat.jsonl" 2>/dev/null)" == new ]] && pass "close keeps the transcript in ~/.grok/sessions" || fail "the transcript is gone ($err)"
[[ "$(cat "$G/sessions/%2Fp/$SID2/chat.jsonl")" == old && ! -e "$G/sessions/%2Fp/$SID2/$SID2" && "$err" == *"is in $K/sessions."* ]] \
  && [[ "$(cat "$K/sessions/%2Fp/$SID2/chat.jsonl")" == second && ! -e "$D" && "$(ls -A "$K")" == sessions ]] \
  && pass "a transcript that cannot be moved is kept and reported, without the login" || fail "existing transcript: $err ($(ls -A "$B"))"
mv "$K" "$D"; rm -rf "$G/sessions/%2Fp/$SID2"; child close "$H" "$D"; rc=$?
[[ "$rc" == 0 && "$(homes)" == 0 && "$(cat "$G/sessions/%2Fp/$SID2/chat.jsonl")" == second && "$(cat "$G/auth.json")" == FIXTURE-LOGIN ]] \
  && pass "close deletes the home and keeps the login" || fail "close rc=$rc homes=$(homes)"
[[ ! -e "$G/sessions/%2Flink" && ! -e "$G/sessions/%2Fp/commands" && -d "$G/sessions/%2Fp/another-name" && -d "$G/sessions/.p/.s" && -d "$FX/outside/$SID" ]] \
  && pass "close moves a session of any name, but no link and not grok's commands directory" || fail "close moved a link or commands/, or lost a session"
[[ "$err" != *"renewed its login"* ]] && pass "no login warning when the login did not change" || fail "false login warning: $err"

# ~/.grok/sessions replaced by a link while the review ran.
open; mkdir -p "$D/sessions/%2Fv/$SID" "$FX/tree2"; mv "$G/sessions" "$FX/real-sessions"; ln -s "$FX/tree2" "$G/sessions"
shut; rm "$G/sessions"; mv "$FX/real-sessions" "$G/sessions"
[[ "$(ls -A "$FX/tree2")" == "" && -d "$K/sessions/%2Fv/$SID" && "$(ls -A "$K")" == sessions && "$err" == *"is in $K/sessions."* ]] \
  && pass "a transcript is never moved through a linked ~/.grok/sessions" || fail "linked ~/.grok/sessions: $err"
rm -rf "$K"

# On a file system that ignores case, sessions under another spelling is still sessions.
open; mkdir -p "$D/sessions/%2Fp/$SID"; mv "$D/sessions" "$D/Sessions"
if [[ -d "$D/sessions" ]]; then
  shut; [[ -d "$K/sessions/%2Fp/$SID" ]] && pass "a transcript under Sessions is kept too" || fail "Sessions was deleted: $err"
  rm -rf "$K"
else rm -rf "$D"; fi

# A login renewed inside the home (measured on Linux: a new file, not the link).
open
rm "$D/auth.json"; echo RENEWED > "$D/auth.json"
err="$(child close "$H" "$D" 2>&1)"
[[ "$err" == *"renewed its login"* && "$(cat "$G/auth.json")" == FIXTURE-LOGIN && "$err" != *RENEWED* ]] && pass "a login renewed inside the home is reported, never copied back" || fail "renewed login: $err"

if [[ "$(id -u)" != 0 ]]; then
  open; rm "$D/auth.json"; echo RENEWED > "$D/auth.json"; chmod 000 "$D"; shut
  [[ "$err" == *"renewed its login"* && ! -e "$D" ]] && pass "a renewed login is reported in a home that lost its mode too" || fail "renewed login, mode 000: $err"
fi

# A clean-up cut short after the login went is taken up again without that warning.
open; rm "$D/auth.json"; err="$(child close "$H" "$D" 2>&1)"; [[ -z "$err" && ! -e "$D" ]] && pass "an interrupted clean-up is finished without a false warning" || fail "resumed clean-up: $err"
# The operator's own grok renewed it meanwhile: nothing was lost, so no warning.
open; rm "$G/auth.json"; echo OUTSIDE > "$G/auth.json"
err="$(child close "$H" "$D" 2>&1)"; [[ -z "$err" && "$(cat "$G/auth.json")" == OUTSIDE ]] && pass "a login renewed outside gives no warning" || fail "outside renewal: $err"

# Nor does the mode that close calls.
open; mkdir "$B/other"; echo mine > "$B/other/auth.json"; child sweep "$H/" "$B/other"; [[ "$(cat "$B/other/auth.json")" == mine ]] && pass "sweep leaves a directory that is not a home alone" || fail "sweep cleaned another directory"
rm -r "$B/other"; child close "$H" "$D"
# Close touches only a home this script made.
mkdir -p "$B/run.1600000000.abcdef/x" "$B/keep"; ln -s "$G/sessions" "$B/run.1600000000.zzzzzz"
for bad in "$G" "$B/keep" "$B/run.1600000000.zzzzzz" "$B/run.1600000000.abcdef/x" "$B/run.1600000000.abcdef/../../sessions" ""; do
  child close "$H" "$bad" 2>/dev/null || fail "close exits non-zero for '$bad'"
done
[[ -d "$G/sessions" && -d "$B/keep" && -L "$B/run.1600000000.zzzzzz" && -d "$B/run.1600000000.abcdef/x" ]] && pass "close leaves every other path alone" || fail "close removed something else: $(ls -A "$G" "$B")"
rm "$B/run.1600000000.zzzzzz"

rm -rf "$B/run.1600000000.abcdef/x"; mkdir -p "$FX/tree/%2Fz/$SID"; ln -s "$FX/tree" "$B/run.1600000000.abcdef/sessions"; child close "$H" "$B/run.1600000000.abcdef"
[[ -d "$FX/tree/%2Fz/$SID" && ! -e "$G/sessions/%2Fz" && ! -e "$B/run.1600000000.abcdef" ]] && pass "a linked sessions directory is not followed" || fail "close followed a linked sessions directory"

[[ -z "$(child close "$FX/nowhere" "$B/run.1600000000.abcdef" 2>/dev/null)" ]] && child close "$FX/nowhere" "" 2>/dev/null && pass "close prints nothing on stdout, even with ~/.grok gone" || fail "close wrote into the review's output"

mkdir -p "$FX/linked" "$B/run.1600000000.abcdef"; ln -s "$G" "$FX/linked/.grok"; child close "$FX/linked" "$FX/linked/.grok/busdriver-homes/run.1600000000.abcdef" 2>/dev/null
(cd "$H" && child close . ./.grok/busdriver-homes/run.1600000000.abcdef 2>/dev/null)
[[ -d "$B/run.1600000000.abcdef" ]] && pass "close deletes nothing through a linked ~/.grok or a relative home" || fail "close followed a linked ~/.grok or a relative home"
rm -rf "$B/run.1600000000.abcdef"

# Homes killed dispatches left: past the deadline in the name they are finished,
# with a login or without. One still in time stays, as do kept transcripts and a
# directory that is not a home.
mkdir -p "$B/run.1600000000.abcdef/sessions/%2Fq/$SID" "$B/run.1600000001.abcdef/sessions/%2Fq/$SID2" "$B/run.9000000000.abcdef" "$B/kept.1500000000.abcdef" "$B/run.abcdef"
ln "$G/auth.json" "$B/run.1600000000.abcdef/auth.json"; ls -i -- "$B/run.1600000000.abcdef/auth.json" > "$B/run.1600000000.abcdef/login.inode"
open; shut
[[ "$(cd "$B" && printf '%s ' *)" == "keep kept.1500000000.abcdef run.9000000000.abcdef run.abcdef " && -d "$G/sessions/%2Fq/$SID" && -d "$G/sessions/%2Fq/$SID2" && -s "$G/auth.json" && -z "$err" ]] \
  && pass "closing a review finishes homes past their deadline, transcripts kept, and nothing else" || fail "left-over homes: $err $(ls -A "$B")"
# That is given 10 seconds, however many there are, and nothing of it runs on after.
reset; open; (cd "$B" && awk 'BEGIN { for (i = 0; i < 12000; i++) printf "run.%d.abcdef\n", 1600000000 + i }' | xargs mkdir)
SECONDS=0; child close "$H" "$D" 2>/dev/null; took=$SECONDS; left="$(homes)"; sleep 1
[[ "$took" -le 25 && "$left" -gt 0 && "$left" -lt 12000 && "$(homes)" == "$left" ]] && ! pgrep -f "sweep $H/" >/dev/null \
  && pass "finishing left-over homes stops at its time limit, whole" || fail "time limit: took ${took}s, left $left, then $(homes)"
# Without the runner the login goes all the same, and the home is named.
reset; open; mkdir -p "$FX/plug/lib"; cp "$CHILD" "$FX/plug/lib/"; rm "$D/auth.json"; echo RENEWED > "$D/auth.json"; err="$(/usr/bin/env -i /bin/bash -p "$FX/plug/lib/${CHILD##*/}" close "$H" "$D" 2>&1)"; rc=$?
[[ "$rc" == 0 && -d "$D" && ! -e "$D/auth.json" && -s "$G/auth.json" && "$err" == *"renewed its login"*"$D is not cleaned up yet"* ]] && pass "a clean-up that did not run is reported, and leaves no login" || fail "clean-up not run: rc=$rc $err"
# grok's TMPDIR is scratch: a directory in it is no transcript.
reset; open; mkdir -p "$D/sessions/tmp/scratch/x" "$D/sessions/%2Fp/$SID"; echo /long/path > "$D/sessions/%2Fp/.cwd"; child close "$H" "$D"
[[ "$(cat "$G/sessions/%2Fp/.cwd")" == /long/path && -d "$G/sessions/%2Fp/$SID" ]] && pass "the project's path is kept with the transcript" || fail ".cwd is gone"
[[ "$(ls "$G/sessions")" == %2Fp && "$(homes)" == 0 ]] && pass "temporary files are deleted, not kept as a transcript" || fail "temporary files: $(ls "$G/sessions" "$B")"

reset; mv "$G/requirements.toml" "$G/Requirements.toml"; open
[[ "$(cat "$D/Requirements.toml")" == pin ]] && pass "a policy file is copied whatever its case" || fail "Requirements.toml was left out"
reset; rm "$G/auth.json"
open; [[ ! -e "$D/auth.json" ]] && pass "no auth.json is accepted: a model with its own key needs none (#970)" || fail "an auth.json appeared from nowhere"

reset; rm "$G/sandbox.toml"; refuses "no sandbox.toml"
reset; mv "$G/sandbox.toml" "$FX/s.toml"; ln -s "$FX/s.toml" "$G/sandbox.toml"; refuses "a linked sandbox.toml"
reset; ln -s "$FX/gone" "$G/managed_config.toml"; refuses "a policy file that is a dead link"
reset; mv "$G/auth.json" "$FX/a.json"; ln -s "$FX/a.json" "$G/auth.json"; refuses "a linked auth.json"
reset; sed 's/^extends = "strict"/extends = "workspace"/' "$G/sandbox.toml" > "$FX/w.toml"; cp "$FX/w.toml" "$G/sandbox.toml"; refuses "a profile that fails the preflight"
reset; mkdir "$FX/elsewhere"; ln -s "$FX/elsewhere" "$B"; refuses "busdriver-homes is a link"; rm "$B"
reset; : > "$B"; [[ "$(child open "$H" 1200 2>/dev/null)" == WHY=review-home ]] && pass "refuses: busdriver-homes is a file" || fail "busdriver-homes is a file"
if [[ "$(id -u)" != 0 ]]; then
  reset; open; mkdir -p "$D/sessions/%2Fu/$SID"; chmod 300 "$D/sessions/%2Fu"; shut
  [[ "$err" == *"is in $K/sessions."* && ! -e "$K/auth.json" && -d "$K/sessions/%2Fu/$SID" ]] && pass "a session tree that cannot be read is kept, without the login" || fail "unreadable session tree: $err"
  chmod 700 "$K/sessions/%2Fu"
  reset; open; chmod 500 "$D"; child close "$H" "$D"; [[ "$(homes)" == 0 ]] && pass "a home made read-only is deleted too" || fail "read-only home: $(ls -A "$B")"
  if [[ "$(uname -s)" == Darwin ]]; then
    open; chflags uchg "$D"; err="$(child close "$H" "$D" 2>&1)"; chflags nouchg "$D"
    [[ "$err" == *"could not delete $D/auth.json, a link to your grok login"* && -e "$D/auth.json" ]] && pass "a login that cannot be deleted is named, with its home" || fail "undeletable login: $err"
  fi
  reset; mkdir -m 700 "$B"; chmod 300 "$G"; out="$(child open "$H" 1200 2>/dev/null)"; chmod 700 "$G"
  [[ "$out" == WHY=review-home && "$(homes)" == 0 ]] && pass "refuses, and leaves nothing: a ~/.grok whose policy files cannot be listed" || fail "unlistable ~/.grok — got '$out'"
  reset; chmod 000 "$G/requirements.toml"; refuses "a policy file that cannot be copied"
fi
reset
[[ "$(child open "" 1200 2>/dev/null)" == WHY=review-home && "$(child open "$H" 2>/dev/null)" == WHY=review-home && "$(child open "$H" 1h 2>/dev/null)" == WHY=review-home ]] \
  && pass "refuses: no home, or no usable time budget" || fail "a missing argument was accepted"
# Only an empty directory gives way to a transcript: a file or a link there stays.
reset; open; mkdir -p "$D/sessions/%2Fp"/{file,link,empty} "$G/sessions/%2Fp/empty" "$FX/target"; echo keep > "$G/sessions/%2Fp/file"; ln -s "$FX/target" "$G/sessions/%2Fp/link"; : > "$D/sessions/%2Fp/empty/chat"; shut
[[ "$(cat "$G/sessions/%2Fp/file")" == keep && -L "$G/sessions/%2Fp/link" && -f "$G/sessions/%2Fp/empty/chat" && "$(ls "$K/sessions/%2Fp" | tr '\n' ' ')" == "file link " && "$(ls -A "$FX/target")" == "" ]] \
  && pass "a transcript replaces no file and no link" || fail "transcript over a file or a link: $err ($(ls -l "$G/sessions/%2Fp"))"
# A transcript that stays keeps the path too, and none moves without it.
reset; open; mkdir -p "$D/sessions/%2Fp/$SID" "$G/sessions/%2Fp/$SID/x"; echo /long/path > "$D/sessions/%2Fp/.cwd"; shut
[[ -f "$K/sessions/%2Fp/.cwd" && -d "$K/sessions/%2Fp/$SID" && -f "$G/sessions/%2Fp/.cwd" ]] && pass "a transcript that stays keeps its project's path" || fail "kept without .cwd: $err"
reset; open; mkdir -p "$D/sessions/%2Fp/$SID" "$G/sessions/%2Fp/.cwd/x"; echo /long/path > "$D/sessions/%2Fp/.cwd"; shut
[[ -f "$K/sessions/%2Fp/.cwd" && -d "$K/sessions/%2Fp/$SID" ]] && pass "a transcript is not parted from its project's path" || fail "parted from .cwd: $err"
reset; open; mkdir -p "$D/sessions/%2Fp/$SID" "$G/sessions/%2Fp"; echo /long/path > "$D/sessions/%2Fp/.cwd"; echo /other > "$G/sessions/%2Fp/.cwd"; shut
[[ -d "$K/sessions/%2Fp/$SID" && "$(cat "$G/sessions/%2Fp/.cwd")" == /other ]] || fail "wrong .cwd: $err"
reset; open; mkdir -p "$D/sessions/%2Fp/$SID" "$G/sessions/%2Fp"; echo /long/path > "$D/sessions/%2Fp/.cwd"; mkfifo "$G/sessions/%2Fp/.cwd"; shut
[[ -d "$K/sessions/%2Fp/$SID" && "$err" != *"not cleaned up yet"* ]] && pass "a transcript is not filed under another project's path" || fail "wrong .cwd: $err"
reset; open; mkdir -p "$D/sessions/%2Fp/$SID"; ln -s /nowhere "$D/sessions/%2Fp/.cwd"; shut
[[ -d "$K/sessions/%2Fp/$SID" && -L "$K/sessions/%2Fp/.cwd" ]] && pass "a transcript whose path file is a link is kept, not moved" || fail "linked .cwd: $err"
# A second file system cannot be staged without a mount, so its check is pinned.
grep -qF "/usr/bin/perl -e 'rename \$ARGV[0], \$ARGV[1] or exit 1' -- \"\$s\" " "$CHILD" && ! grep -q '/bin/mv.*\$s' "$CHILD" && pass "a transcript moves by rename only, never by a copy" || fail "the move may copy"
# The original and the copy are the same file's text, so which one is checked is pinned.
grep -qF '/grok-preflight.sh" "$dir/sandbox.toml" >' "$CHILD" && pass "the preflight is given the copy of the profile" || fail "the preflight no longer checks the copy"
# A failed link cannot be staged on one filesystem, so its refusal is pinned.
grep -qF '/bin/ln -- "$grok/auth.json" "$dir/auth.json" 2>/dev/null || why' "$CHILD" && pass "a login that cannot be linked refuses" || fail "the ln no longer refuses on failure"

# The clean-up script gone between open and close (a plugin update): say where the home is.
reset; open
err="$(/bin/bash -c 'source "$1/scripts/lib/resolve-cli.sh"; _GRH_CHILD=/nonexistent _GROK_TRUSTED_HOME=$2 _GROK_REVIEW_HOME=$3; grok_review_home_close; echo "rc=$?"' _ "$ROOT" "$H" "$D" 2>&1)"
[[ "$err" == *"could not close the private grok home $D"*"rc=0" ]] && /bin/bash -c 'source "$1/scripts/lib/resolve-cli.sh"; set -e; _GRH_CHILD=/nonexistent _GROK_TRUSTED_HOME=/ _GROK_REVIEW_HOME=/; grok_review_home_close 2>&-; exit 0' _ "$ROOT" 2>/dev/null \
  && pass "a home that could not be closed is named, and the review still succeeds" || fail "lost clean-up script: $err"

# The caller takes only a path of the shape the child makes, in bash and in zsh.
mkdir -p "$FX/lib"; echo 'cat "$2/answer"' > "$FX/lib/grok-review-home.sh"
for sh in /bin/bash /bin/zsh; do
  [[ -x "$sh" ]] || continue
  for c in "0 run.1234567890.aB3dE6" "1 run.1/../../x.abcdef" "1 run.1234567890.aB3dE6/../../x.abcdef" "1 run.1234567890.aB3dE67" "1 run.1234567890.aB3/E6" "1 kept.1234567890.aB3dE6"; do
    want="${c%% *}" name="${c#* }"; printf 'DIR=%s/.grok/busdriver-homes/%s\n' "$FX" "$name" > "$FX/answer"
    got="$("$sh" -c 'source "$1/scripts/lib/resolve-cli.sh"; _bd_self_dir=$2/lib _GROK_TRUSTED_HOME=$2; if grok_review_home_open 60; then echo "0 $_GROK_REVIEW_HOME"; else echo "1 $_GROK_REVIEW_HOME"; fi' _ "$ROOT" "$FX" 2>/dev/null)"
    [[ "$want" == 0 ]] && exp="0 $FX/.grok/busdriver-homes/$name" || exp="1 "
    [[ "$got" == "$exp" ]] && pass "${sh##*/}: the answer $name gives $want" || fail "${sh##*/}: the answer $name gave '$got'"
  done
done

# execute_review's grok arm, end to end, with a stand-in grok.
mkdir -p "$FX/bin"
cat > "$FX/bin/grok" <<EOF
#!/bin/bash
cat >/dev/null
printf '%s|%s|%s' "\$GROK_HOME" "\$TMPDIR" "\$(ls "\$GROK_HOME")" > "$FX/ran"
ls -d "\$TMPDIR" > "$FX/tmpdir"; mkdir -p "\$GROK_HOME/sessions/%2Fr/$SID"; echo t > "\$GROK_HOME/sessions/%2Fr/$SID/chat.jsonl"
echo STUB-REVIEW
exit "\$(cat "$FX/exit")"
EOF
chmod +x "$FX/bin/grok"
review() { # sets OUT, RC
  rm -f "$FX/ran"
  OUT="$(BUSDRIVER_CLI_RETRIES=0 /bin/bash -c '
    source "$1/scripts/lib/resolve-cli.sh" || exit 90
    grok_sandbox_preflight() { _GROK_TRUSTED_HOME=$FXH; _GROK_PINNED_PATH=$FXB:/usr/bin:/bin; }
    grok_auth_ready() { :; }; grok_hindsight_prefetch() { _GROK_HINDSIGHT_CTX=""; }
    FXH=$2 FXB=$3; execute_review grok prompt 60' _ "$ROOT" "$H" "$FX/bin" 2>&1)"; RC=$?
}
for code in 0 7 124; do
  reset; echo "$code" > "$FX/exit"; review
  IFS='|' read -r -d '' gh td _ < <(cat "$FX/ran" 2>/dev/null; printf '\0')
  if [[ "$RC" == "$code" && "$OUT" == *STUB-REVIEW* && "$gh" == "$B"/run.*.?????? && "$td" == "$gh/sessions/tmp" && -s "$FX/tmpdir" && "$(homes)" == 0 && -f "$G/sessions/%2Fr/$SID/chat.jsonl" ]]; then
    pass "execute_review: grok exiting $code ran in a private home, which is gone, its transcript kept, its status passed on"
  else fail "execute_review with grok exit $code — rc=$RC home=$gh tmp=$td homes=$(homes) out=${OUT: -300}"; fi
done
reset; rm "$G/sandbox.toml"; echo 0 > "$FX/exit"; review
[[ "$RC" != 0 && ! -e "$FX/ran" && "$OUT" == *"could not prepare the private grok home"* ]] && pass "execute_review: no private home, no grok, and the reason is given" || fail "a review ran without a private home — rc=$RC out=${OUT: -300}"

[[ "$FAILED" -eq 0 ]] && echo "PASS: test-grok-review-home-1228"
exit "$FAILED"
