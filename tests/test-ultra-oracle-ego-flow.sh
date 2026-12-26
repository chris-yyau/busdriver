#!/bin/bash
# tests/test-ultra-oracle-ego-flow.sh — every outcome of every step of the ego lite transport, its cutoff,
# acceptance and publication (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md). Teardown, cancels
# and the kept lock are in test-ultra-oracle-ego-teardown.sh. In-process, with a fake ego-browser and clock.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
. "$DIR/tests/lib/uora-test-env.sh"
uora_env; cd "$T" || exit 1
# shellcheck source=/dev/null
source "$DIR/scripts/lib/ultra-oracle.sh"
uora_inproc
uora_fast_clock

# --- a consult that works
export UORA_SECRET=leak
uora_run blocking
chk "a blocking consult -> ok" ok ''
[ "$(uora_calls)" = "ping open j-home upload j-attached j-send j-id j-poll get j-archive close " ] && pass "...in the spec's order" || fail "order: $(uora_calls)"
[ "$(cat "$OUT")" = "$(jq -j .text "$F/answer-ok.json")" ] && [ -z "$SAID$HINT" ] && pass "...publishing the answer and no notice" || fail "answer or notice: $SAID$HINT"
[ "$(cut -d= -f1 "$F/call.1/env" | grep -vxE 'HOME|USER|LOGNAME|TMPDIR|LANG|PATH|PWD|SHLVL|_|__CF_USER_TEXT_ENCODING')" = "" ] && pass "a call's environment holds only the listed names" || fail "environment: $(cat "$F/call.1/env")"
grep -lq 'Critique this design' "$F"/call.*/call.js && fail "the prompt text is in a call" || pass "the prompt text is in no call"
[ "$(rec '[.status, .reason, .phase, .closed, (.steps | length)] | map(tostring) | join(" ")')" = "ok - captured true 11" ] && pass "record.json holds the outcome and the steps" || fail "record: $(rec .)"
uora_run background
chk "a background consult -> .rc 0" rc=0 ''
[ -s "$OUT" ] && pass "...with its answer" || fail "no background answer"
uora_run blocking 'get=@cjk'
chk "a CJK answer -> ok" ok ''
jq -j .text "$F/answer-cjk.json" | cmp -s - "$OUT" && pass "...published unchanged" || fail "CJK bytes changed"

# Old files go first; an old run dir only once "open" has seen it, which closes a space whose run dir exists.
old="$HOME/.cache/busdriver/ultra-oracle/run-00000000000000aa"
mkdir -p "$old" "${old%aa}bb"; echo '{}' >"$old/record.json"; echo secret >"${old%aa}bb/uora.txt"; echo new >"${old%aa}bb/new"
mkdir -p "${old%run-*}other"; echo keep >"${old%run-*}other/f"
touch -t 202001010000 "${old%run-*}other/f" "$old/record.json" "${old%aa}bb/uora.txt" "$old"
uora_run blocking 'ping*=+10 @lost'
[ -d "$old" ] && [ -z "$(ls -A "$old")" ] && pass "old files go even when ego lite does not start" || fail "old files kept: $(ls -A "$old")"
touch -t 202001010000 "$old"; uora_run blocking 'open=@lost'
[ -d "$old" ] && pass "an old run dir outlives a consult that could not open" || fail "swept before open"
[ "$(ls -A "${old%aa}bb")" = new ] && pass "...by each file's own age: a touched run dir keeps no old prompt" || fail "bb holds $(ls -A "${old%aa}bb")"
touch -t 202001010000 "$old"; uora_run blocking
[ ! -e "$old" ] && pass "...then removed" || fail "old run dir kept"
[ -f "${old%run-*}other/f" ] && pass "...and nothing outside the run dirs is touched" || fail "swept outside the run dirs"
rm -rf "${old%aa}bb" "${old%run-*}other"
# A consult that still waits for the lock, whatever its cap: its prompt and permit are already on disk.
live="${old%aa}cc"; mkdir -p "$live"; echo '{"deadline":99999999999}' >"$live/record.json"; echo secret >"$live/uora.txt"; : >"$live/permit"
touch -t 202001010000 "$live"/* "$live"; uora_run blocking
[ "$(ls -A "$live" | tr '\n' ' ')" = "permit record.json uora.txt " ] && pass "a run whose deadline has not passed is never swept" || fail "a live run was swept: $(ls -A "$live")"
rm -rf "$live"
mkdir -p "$live"; echo '{' >"$live/record.json"; echo secret >"$live/uora.txt"; touch -t 202001010000 "$live"/*
_uora_sweep files
[ -f "$live/uora.txt" ] && pass "...nor one whose record cannot be read" || fail "swept on an unreadable record"
rm "$live/record.json"; nl="$live/a"$'\n'"$T/outside"; mkdir -p "${nl%/*}"; echo x >"$nl"; echo keep >"$T/outside"; touch -t 202001010000 "$live"/*
mkfifo "$live/record.json"; touch -t 202001010000 "$live/record.json"
uora_run blocking
[ "$ST" = ok ] && [ -z "$(ls -A "$live")" ] && pass "...and a record that is not a file does not block the sweep" || fail "FIFO record: $ST, $(ls -A "$live")"
[ -f "$T/outside" ] && pass "...and a line break in a name reaches nothing else" || fail "swept a path split at a line break"
rm -rf "$live"

# --- starting the browser (step 3)
uora_run_closed() { uora_scenario; : >"$F/closed"; uora_run "$@"; }
uora_run_closed blocking
chk "ego lite closed -> started, then ok" ok ''
[ "$(cat "$F/opens")" = "-g -a ego lite" ] && pass "...in the background, by name" || fail "open: $(cat "$F/opens")"
echo fail >"$F/open-mode"; uora_run_closed blocking
chk "a failing open" skipped:unavailable browser-unavailable 'ego lite is missing' ''
[ "$(uora_count ping)" = 0 ] && pass "...ends the step at once" || fail "pinged after a failed open"
echo hang >"$F/open-mode"; _UORA_RESERVE=117; UORA_CAP=120 uora_run_closed background; _UORA_RESERVE=60
chk "an open that hangs until the cutoff" 'rc=124' timeout
rm -f "$F/open-mode" "$F/closed"
uora_run blocking 'ping=@lost' 'ping=@lost'
chk "ego lite answers the third ping -> ok" ok ''
uora_run blocking 'ping*=+10 @lost'
chk "no ping answered in 45 s" skipped:unavailable browser-unavailable
[ "$(uora_count ping)" -le 5 ] && [ "$(uora_count open)" = 0 ] && pass "...and nothing was opened" || fail "pings: $(uora_calls)"
uora_run background 'ping*=+10 @lost'
chk "...in background mode" rc=3 browser-unavailable

# --- open, J-home, upload (steps 4 to 6): nothing has been sent
t() { uora_run blocking "$2"; chk "$1" "$3" "$4" "${5:-}"; [ "$(uora_count "${6:-j-send}")" = 0 ] || fail "$1: went on to ${6:-j-send}"; }
t "a lost open" 'open=@lost' error child-died '' j-home
t "open without a permit" 'open=STOPPED' error child-died '' j-home
t "an unknown open result is a lost call" 'open=PAGE p2; rm' error child-died '' j-home
for k in j-home upload; do
  n=upload; [ "$k" = j-home ] || n=j-attached
  t "$k: signed out" "$k=ERR signed-out" skipped:unavailable signed-out 'Sign in to ChatGPT in ego lite' $n
  t "$k: Pro not selected" "$k=ERR pro" error pro-unavailable 'select Pro once in ego lite' $n
  t "$k: a draft" "$k=ERR draft" error draft 'holds a draft' $n
  t "$k: not the home page" "$k=ERR not-home" error not-home 'must be in English' $n
  t "$k: another origin" "$k=ERR origin" error origin '' $n
  t "$k: an unknown page" "$k=ERR schema" error schema '' $n
  t "$k: another ERR" "$k=ERR server 500" error child-died '' $n
  t "$k: the operator took control" "$k=HANDED" error handed 'You took control' $n
done
t "a lost J-home" 'j-home=@lost' error child-died '' upload
t "a lost upload" 'upload=@lost' error upload 'could not be uploaded' j-attached
t "no upload input" 'upload=NOREF' error upload 'must be in English' j-attached
t "an upload without a permit" 'upload=STOPPED' error upload '' j-attached

# --- J-attached, J-send (steps 7 and 8)
uora_run blocking 'j-attached=PENDING' 'j-attached=PENDING'
chk "J-attached PENDING, then ATTACHED -> ok" ok ''
t "J-attached PENDING for 60 s" 'j-attached*=+15 PENDING' error upload
t "a J-attached error" 'j-attached=ERR upload' error upload
t "a lost J-attached" 'j-attached=@lost' error upload
t "control taken at J-attached" 'j-attached=HANDED' error handed
t "a J-send that sent nothing" 'j-send=ERR send' error send 'nothing was sent' j-id
t "a J-send without a permit" 'j-send=STOPPED' error send 'nothing was sent' j-id
t "control taken at J-send" 'j-send=HANDED' error handed '' j-id

# --- J-id, the usage notice, the held send (step 9)
t "a lost J-send whose conversation shows up" 'j-send=@lost' ok '' '' none
uora_run blocking 'j-id=NOID' 'j-id=@lost' 'j-id=HELD'
chk "NOID, a lost call and HELD before the id -> ok" ok ''
uora_run blocking 'j-id=NOTICE'
chk "the usage notice is answered -> ok" ok ''
[ "$(uora_count j-press)" = 1 ] && pass "...with one press" || fail "presses: $(uora_count j-press)"
uora_run blocking 'j-id*=+9 NOTICE' 'j-press=NOPRESS'
chk "a notice that stays" error send-held 'record.json records what the page showed'
[ "$(uora_count j-press)" = 1 ] && pass "...is pressed at most once" || fail "presses: $(uora_count j-press)"
[ "$(rec '.held.title')" = 'Some notice' ] && pass "...and J-facts are in record.json" || fail "held: $(rec .held)"
[[ "$HINT" != *'Some notice'* ]] && pass "...but not in the hint" || fail "page text in the hint"
uora_run blocking 'j-id*=+9 NOTICE' 'j-press=@lost'
chk "a lost press never proves a held send" error submit-uncertain 'unarchived consult chat'
[ "$(uora_count j-press)" = 1 ] && pass "...and is not repeated" || fail "presses: $(uora_count j-press)"
uora_run blocking 'j-id=NOTICE' 'j-press=HANDED'
chk "control taken at the notice" error submit-uncertain
[ "$(uora_calls)" = "ping open j-home upload j-attached j-send j-id j-press close " ] && pass "...then only the close" || fail "calls: $(uora_calls)"
uora_run blocking 'j-id=NOTICE' 'j-press=ERR schema' 'j-id*=HELD'
chk "an error from J-press ends the step" error submit-uncertain
[ "$(uora_count j-id)" = 1 ] && pass "...at once" || fail "J-id calls: $(uora_count j-id)"
uora_run blocking 'j-id=+59 NOTICE' 'j-id=NOID'
chk "a press at the end of the 60 s still gets 10 s -> ok" ok ''
uora_run blocking 'j-id*=+9 HELD'
chk "the chip still there after 60 s" error send-held 'appears not to have taken the send'
uora_run blocking 'j-id=+58 HELD' 'j-id=~2 HELD' 'j-id*=+9 HELD'
chk "the last J-id has time to answer" error send-held
# The Mac sleeps right after the press: the notice seen before it proves nothing.
eval "real_$(declare -f _uora_nap)"
_uora_nap() { [ "${pressed:-0}" != 1 ] || echo 200 >"$F/skew"; real__uora_nap "$@"; }
uora_run blocking 'j-id=NOTICE' 'j-press=PRESSED'
eval "$(declare -f real__uora_nap | sed '1s/^real_//')"
chk "no look at the page after the press" error submit-uncertain
uora_run blocking 'j-send=@lost' 'j-id*=+9 HELD'
chk "a lost J-send is never called held" error submit-uncertain
uora_run blocking 'j-id*=+9 NOID'
chk "no id after 60 s" error submit-uncertain 'record.json records the steps'
uora_run blocking 'j-id=ERR origin'
chk "a J-id error ends the step" error submit-uncertain
[ "$(uora_count j-id)" = 1 ] && pass "...at once" || fail "J-id calls: $(uora_count j-id)"
uora_run blocking 'j-id=HANDED'
chk "control taken before the id is known" error submit-uncertain
[ "$(uora_count j-facts)" = 0 ] && pass "...and the page is not inspected" || fail "J-facts on the operator's page"
uora_run blocking 'j-id=ERR origin' 'j-facts={"chips":1,"dialogs":1,"sentence":true,"title":"<b>"}'
[ "$(rec '.held // "none"')" = none ] && pass "J-facts with other characters are dropped" || fail "held: $(rec .held)"

# --- J-poll, get (steps 10 and 11)
uora_run blocking 'j-poll=PENDING' 'j-poll=ERR timeout' 'j-poll=ERR rate 429' 'j-poll=ERR network' 'j-poll=@lost'
chk "a poll survives pending, slow, rate, network and lost -> ok" ok ''
uora_run blocking 'j-poll*=ERR rate 429'
chk "ten rate errors in a row" error rate 'HTTP 429'
[ "$(uora_count j-poll)" = 10 ] && [[ "$HINT" == *'chat 6a1f0c2e-1111-4222-8333-0000000c0de0 was not confirmed archived'* ]] && pass "...exactly ten, and the chat is named" || fail "polls: $(uora_count j-poll) $HINT"
nine=(j-poll=@lost j-poll=@lost j-poll=@lost j-poll=@lost j-poll=@lost j-poll=@lost j-poll=@lost j-poll=@lost j-poll=@lost)
uora_run blocking "${nine[@]}" 'j-poll=PENDING' "${nine[@]}"
chk "PENDING resets the error count -> ok" ok ''
uora_run blocking 'j-poll*=@lost'
chk "ten lost polls" error child-died
for r in 'auth 401|auth|HTTP 401' 'gone|gone|no longer exists' 'binding|binding|did not match' 'schema 418|schema|did not match'; do
  uora_run blocking "j-poll=ERR ${r%%|*}"
  s="${r#*|}"
  chk "J-poll ERR ${r%%|*} ends the run" error "${s%%|*}" "${s#*|}"
  [ "$(uora_count j-poll)" = 1 ] || fail "J-poll repeated after ${r%%|*}"
done
uora_run blocking 'j-poll=HANDED'
chk "control taken while polling" error handed
[ "$(uora_calls)" = "ping open j-home upload j-attached j-send j-id j-poll close " ] && pass "...then only the close" || fail "calls: $(uora_calls)"
uora_run blocking 'get=ERR server 503' 'get=@lost'
chk "the third get succeeds -> ok" ok ''
uora_run blocking 'get*=ERR server 503'
chk "three failed gets" error server 'HTTP 503'
[ "$(uora_count get)" = 3 ] && pass "...and no fourth" || fail "gets: $(uora_count get)"
uora_run blocking 'get*=ERR timeout'; chk "get times out three times" error fetch-timeout 'could not be reached'
uora_run blocking 'get*=@lost'; chk "get is lost three times" error child-died
uora_run blocking 'get=ERR binding'; chk "get on another conversation" error binding
uora_run blocking 'get=HANDED'; chk "control taken at get" error handed

# --- acceptance (step 12)
uora_run blocking 'get=@badsize'
chk "an answer of another size" error hash-mismatch
uora_run blocking 'get=@badhash'
chk "an answer of the right size with another digest" error hash-mismatch
[ ! -e "$OUT" ] && [ ! -e "$OUT.tmp" ] && pass "...publish nothing" || fail "a rejected answer was published"
while IFS='@' read -r m want; do
  uora_scenario; echo "$m" >"$T/mutate"; UORA_MUTATE="$T/mutate" uora_run blocking
  if [ "$want" = ok ]; then chk "accepted: $m" ok ''; else chk "rejected: $m" error "$want"; fi
done <<'EOF'
.tag = "0000000000000000"@binding
.id = "6a1f0c2e-1111-4222-8333-00000000dead"@binding
.attachment = "notes.txt"@binding
.role = "user"@binding
.end_turn = false@binding
.status = "in_progress"@binding
.model = "gpt-6-mini"@binding
.model = "gpt-7-pro" | .effort = ""@ok
.model = "gpt-7-sol" | .effort = "ultra"@ok
.model = "gpt-7-pro\n"@binding
.extra = 1@schema
del(.effort)@schema
.text = 5@schema
.text = "I"@verdict-floor
EOF
echo '.text = "Use a mutex here \ue200cite\ue202turn0search1\ue201 always."' >"$T/mutate"; UORA_MUTATE="$T/mutate" uora_run blocking
[ "$ST $(cat "$OUT")" = "ok Use a mutex here  always." ] && pass "citation markup is cut from the answer" || fail "citation: $ST $(cat "$OUT")"

# --- archiving (step 12): never changes an accepted answer
for r in 'ERR archive 500' '@lost' HANDED STOPPED; do
  uora_run blocking "j-archive=$r"
  chk "J-archive $r -> ok with a notice" ok archive 'could not be archived'
  [ -s "$OUT" ] || fail "no answer after J-archive $r"
done

# --- the cutoff, 60 s into this 120 s consult, gives timeout / 124 at every step that waits
for m in blocking background; do
  w='timeout'; [ "$m" = blocking ] || w='rc=124'
  for r in 'ping=+100 @lost' 'open=+100 PAGE p2' 'j-attached*=+31 PENDING' 'j-poll*=+31 PENDING'; do
    UORA_CAP=120 uora_run "$m" "$r"; chk "$m: the cutoff at $r" "$w" timeout 'No answer within the cap'
  done
  UORA_CAP=120 uora_run "$m" 'j-id=+100 NOID'
  chk "$m: the cutoff before an id" "$w" timeout 'A send may have happened'
  UORA_CAP=120 uora_run "$m" 'j-poll=ERR rate 429' 'j-poll=+100 ERR rate 429'
  chk "$m: a rate error just before the cutoff" "$w" timeout 'chat 6a1f0c2e'
  UORA_CAP=120 uora_run "$m" 'get=+100 ERR server 500'
  chk "$m: a failed get at the cutoff" "$w" timeout 'chat 6a1f0c2e'
done
UORA_CAP=120 uora_run blocking 'ping=+52 PONG' 'open=@hang'; chk "a call the cutoff ends" timeout timeout
UORA_CAP=120 uora_run blocking 'j-attached=+50 ATTACHED' 'j-send=@hang'; chk "a send the cutoff ends" timeout timeout 'A send may have happened'
UORA_CAP=120 uora_run blocking 'j-home=+100 ERR pro'; chk "a step's own error past the cutoff stands" error pro-unavailable
UORA_CAP=120 uora_run blocking 'get=+100 @badhash'; chk "a rejected answer at the cutoff stays rejected" error hash-mismatch
UORA_CAP=120 uora_run blocking 'get=+100 @answer'; chk "an accepted answer at the cutoff stays ok" ok archive
UORA_CAP=119 uora_run blocking; chk "a cap under the floor" error input 'under the transport' ''
[ -z "$(uora_calls)" ] && pass "...makes no call" || fail "called under the floor"

# A render that crosses the cutoff: the call it was for is not made.
eval "real$(declare -f _uora_render)"
_uora_render() { [ "$3" != j-send ] || echo 100 >"$F/skew"; real_uora_render "$@"; }
UORA_CAP=120 uora_run blocking; chk "a render that ends past the cutoff" timeout timeout
[ "$(uora_count j-send)" = 0 ] && pass "...sends nothing" || fail "sent after the cutoff"
_uora_render() { [ "$3" != j-poll ] || return 1; real_uora_render "$@"; }
UORA_CAP=120 uora_run blocking; chk "a poll that cannot be rendered" error child-died
_uora_render() { [ "$3" != j-send ] || return 1; real_uora_render "$@"; }
uora_run blocking; chk "a send that cannot be rendered was not made" error send 'nothing was sent'
[ "$(uora_count j-id)" = 0 ] && pass "...and is not looked for" || fail "looked for a send never made"
eval "$(declare -f real_uora_render | sed '1s/^real//')"

# An answer that cannot be published, after its chat was archived.
mv() { [ "${!#}" != "$OUT" ] || return 1; command mv "$@"; }
rm() { case "$*" in *"$OUT.tmp") [ ! -e "$OUT.tmp" ] || return 1 ;; esac; command rm "$@"; }
uora_run blocking; unset -f rm
[ "$ERR" = internal ] && [ -e "$OUT.tmp" ] && [[ "$HINT" == *"could not be deleted"*"$OUT.tmp"* ]] && pass "an answer copy that can be neither moved nor deleted is named" || fail "stuck copy: $ERR, hint $HINT"
rm -f "$OUT.tmp"
uora_run blocking; unset -f mv
chk "an unpublishable answer" error internal "is in ChatGPT's archive"
[[ "$HINT" != *'not confirmed archived'* ]] || fail "the hint denies the archive"

# A step that cannot be recorded is said out loud, and changes nothing else.
eval "real$(declare -f _uora_record)"
_uora_record() { [ "${3:-} ${4:-}" != "s j-send" ] || return 1; real_uora_record "$@"; }
uora_run blocking; chk "a step missing from record.json -> still ok" ok ''
[[ "$SAID" == *"missing the step j-send SENT"* ]] && pass "...and named on stderr" || fail "said: $SAID"
eval "$(declare -f real_uora_record | sed '1s/^real//')"

# --- publication order: the answer, notices, status, unlock and only then .rc
uora_order_on; uora_run background 'j-archive=ERR archive 500'; got="$(uora_order)"
[[ "$got" == *"OUT OUT.err OUT.hint record unlock OUT.rc " ]] && pass "publication order" || fail "order: $got"

# --- a home whose name is also a pattern keeps its record
d="$T/Work[1]/run-x"; mkdir -p "$d/sub"; touch "$d/record.json" "$d/prompt.txt" "$d/sub/record.json"
_uora_cleanup "$d"
[ "$(ls -A "$d")" = record.json ] && pass "cleanup keeps record.json under a path with brackets" || fail "cleanup left: $(ls -A "$d")"

# --- a call that is still writing while the run dir is emptied
d="$T/run-late"; mkdir -p "$d/c"; touch "$d/record.json" "$d/c/r.1"
# shellcheck disable=SC2329  # _uora_cleanup calls it
( find() { touch "$d/c/answer.9.json" 2>/dev/null && touch "$T/late-write"; command find "$@"; }; _uora_cleanup "$d" )
[ ! -e "$T/late-write" ] && [ "$(ls -A "$d")" = record.json ] && pass "a call that writes during the cleanup leaves nothing" || fail "cleanup left: $(ls -AR "$d")"

# --- a caller whose shell options and IFS would break the core
uora_scenario 'j-id=@lost' 'j-poll=ERR network'
r="$(source "$DIR/scripts/lib/ultra-oracle.sh"; uora_inproc; uora_fast_clock
  set -euo pipefail; set -fC; IFS=$'\n\t'
  _uora_consult --prompt-file "$T/prompt.txt" --out "$T/out/strict.md")"
[ "$r" = ok ] && [ -s "$T/out/strict.md" ] && pass "the core works under set -euo pipefail -f -C and another IFS" || fail "under a strict caller: $r"
uora_only_record && [ -z "$(uora_lock)" ] && pass "...and cleans up" || fail "left behind: $(ls -A "$(uora_rd)")"
r="$(set -f; _uora_consult --prompt x --context "$T/none" --out "$T/out/strict2.md" 2>/dev/null)"
[ "$r" = error ] && [ -z "$(ls -A "$(uora_rd)")" ] && pass "a rejected input leaves an empty run dir, whatever the caller's options" || fail "rejected input: $r, $(ls -A "$(uora_rd)")"
# --- a cancel while the input is being copied, before the core and its traps
set -m
# shellcheck disable=SC2329  # _uora_stage calls it
( cat() { command cat "$@" || return; [ "$1" != -- ] || { : >"$T/staging"; /bin/sleep 30; }; }
  _uora_consult --prompt-file "$T/prompt.txt" --out "$T/out/staging.md" >/dev/null 2>&1 ) & p=$!
set +m
i=0; while [ ! -e "$T/staging" ] && [ "$i" -lt 100 ]; do command sleep 0.1; i=$((i + 1)); done
[ -e "$T/staging" ] && [ -n "$(ls -A "$(uora_rd)")" ] || fail "the consult never reached staging"
kill -TERM -- "-$p"; wait "$p" 2>/dev/null
i=0; while [ -n "$(ls -A "$(uora_rd)")" ] && [ "$i" -lt 50 ]; do command sleep 0.1; i=$((i + 1)); done
[ -z "$(ls -A "$(uora_rd)")" ] && pass "a cancel during staging leaves no prompt behind" || fail "left after a cancel: $(ls -A "$(uora_rd)")"


exit "$FAIL"
