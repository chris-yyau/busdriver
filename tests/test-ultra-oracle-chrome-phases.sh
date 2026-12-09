#!/bin/bash
# tests/test-ultra-oracle-chrome-phases.sh — spec 2026-11-01 §11 adapter cases: the §2 phase table,
# the §4 containment and audit outcomes, the §7 status mapping, end to end through the real guard.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAIL=0; pass() { echo "OK:   $1"; }; fail() { echo "FAIL: $1"; FAIL=1; }
# shellcheck source=/dev/null
. "$DIR/tests/lib/uora-test-env.sh"
uora_env; cd "$T" || exit 1
# shellcheck source=/dev/null
source "$DIR/scripts/lib/ultra-oracle.sh"
uora_inproc
JQ=/usr/bin/jq
chk() { # <label> <ST> <ERR or -> [<hint substring>] [<launches>]
  local ok=1
  [ "$ST" = "$2" ] || ok=0
  [ "$3" = - ] || [ "$ERR" = "$3" ] || ok=0
  [ -z "${4:-}" ] || [[ "$HINT" == *"$4"* ]] || ok=0
  [ "$(uora_launches)" = "${5:-1}" ] || ok=0
  if [ "$ok" = 1 ]; then pass "$1"; else fail "$1: ST=$ST ERR=$ERR HINT=$HINT launches=$(uora_launches)"; fi
}
last_record() { $JQ -r "$1" "$(ls -t "$HOME/.cache/busdriver/ultra-oracle"/run-*/record.json | head -1)"; }
_UORA_SETTLE_MAX=2   # the never-settling download case would otherwise wait the full 30 s

# --- setup
uora_run blocking ctx nav 'home=ERR pro' close exit0
chk "J-home ERR pro -> pro-unavailable, no upload" error pro-unavailable "select Pro"
[[ "$HINT" == *"UI in English"* ]] && pass "...and it names the English-UI precondition (#1192)" || fail "pro hint: $HINT"
[ "$(last_record '.steps[2].k')" = "ERR pro" ] && pass "...and the trace keeps k ERR pro" || fail "k pro: $(trace)"
uora_run blocking ctx nav 'home=ERR not-home' close exit0
chk "J-home ERR not-home -> not-home with the English-UI hint" error not-home "UI in English"
[ "$(last_record .phase)" = setup ] && pass "...and the phase stayed setup" || fail "not-home phase"
uora_run blocking ctx nav 'home=ERR draft' close exit0
chk "J-home ERR draft -> draft, no upload (revision 16)" error draft "leave one empty ChatGPT home composer"
uora_run blocking ctx nav home find 'recheck=ERR not-home' close exit0
chk "J-recheck ERR not-home after find -> not-home, no upload (revision 16)" error not-home "UI in English"
[ "$(last_record .phase)" = setup ] && pass "...and the phase stayed setup" || fail "recheck not-home phase"
uora_run blocking ctx nav home find 'recheck=ERR pro' close exit0
chk "J-recheck ERR pro -> pro-unavailable (revision 16)" error pro-unavailable "select Pro"
uora_run blocking ctx nav home find 'recheck=ERR draft' close exit0
chk "J-recheck ERR draft -> draft (revision 16)" error draft "leave one empty ChatGPT home composer"
uora_run blocking ctx nav home find 'recheck=ERR schema' close exit0
chk "J-recheck ERR schema -> schema, not child-died (revision 16)" error schema "did not match this consult"
uora_run blocking ctx nav "{\"batch\":[$(_uora_std home),$(_uora_std find),$(_uora_std recheck),$(_uora_std upload)]}" find recheck upload attached send id poll dl get archive close exit0
chk "J-home, find, J-recheck and file_upload batched: each reissued in order -> ok (revision 16)" ok - ""
uora_run blocking ctx nav home "{\"batch\":[$(_uora_std find),$(_uora_std recheck)]}" recheck upload attached send id poll dl get archive close exit0
chk "find and J-recheck batched: J-recheck not-yet, reissued -> ok (revision 16)" ok - ""
uora_run blocking ctx nav home find "{\"batch\":[$(_uora_std recheck),$(_uora_std upload)]}" upload attached send id poll dl get archive close exit0
chk "J-recheck and file_upload batched: upload not-yet, reissued -> ok (revision 16)" ok - ""
uora_run blocking ctx nav home find exit0
chk "a setup exit matching neither fixture -> child-died" error child-died "re-run the consult"
[[ "$HINT" != *"UI must be in English"* ]] && pass "...with no English-UI hint after a 1-ref find" || fail "1-ref hint: $HINT"
uora_run blocking ctx nav home find=x close exit0
chk "find with no Attach files line, upload skipped -> child-died with the English-UI hint (#1192)" error child-died "UI must be in English"
# --- §2 "Step trace" (revision 18, #1296): closed-set values only, kept on a run that does not end ok
trace() { last_record '[.steps[] | "\(.t)/\(.op)/\(.c)/\(.d)/\(.e)/\(.k)/\(.v)/\(.n)"] | join(" ")'; }
extras() { last_record '[.steps_dropped, .find_count, .child.rc, (.violations | length), .child.subtype, .child.is_error, .child.num_turns] | map(tostring) | join(" ")'; }
leaks() { # the records holding the sentinel, or "unscanned" when no record could be scanned
  set -- "$HOME/.cache/busdriver/ultra-oracle"/run-*/record.json
  [ -f "${1:-}" ] || { echo unscanned; return; }   # nullglob: no argument at all
  grep -il SECRETPAGE "$@"
  [ $? -le 1 ] || echo unscanned
}
uora_run blocking ctx nav home find exit0
want="tabs_context_mcp/null/executed/null/false/null/null/1 navigate/null/executed/null/false/null/null/1"
want="$want javascript_tool/j-home/executed/null/false/READY/null/1 find/null/executed/null/false/null/null/1"
[ "$(trace)" = "$want" ] && pass "a setup child-died keeps a trace naming its last step" || fail "setup trace: $(trace)"
[ "$(extras)" = "0 1 0 0 success false null" ] && pass "...with find_count 1 and the child's result record" || fail "setup extras: $(extras)"
uora_run blocking ctx nav home find=x close exit0
[ "$(last_record .find_count)" = 0 ] && pass "find_count 0 tells a zero-match find from a one-match one" || fail "find_count: $(last_record .find_count)"
uora_run blocking $UORA_HAPPY
[ "$(last_record '.status == "ok" and ([has("steps"), has("steps_dropped"), has("find_count"), has("child"), has("violations")] | any | not)')" = true ] \
  && pass "an ok run keeps no trace keys" || fail "ok trace keys"
uora_run blocking ctx nav home find recheck upload attached send id poll=PENDING poll=PENDING poll=PENDING close exit0
[ "$(last_record '[.steps[] | select(.op == "j-poll") | "\(.k) \(.n)"] | join(",")')" = "PENDING 3" ] \
  && pass "identical consecutive steps fold into one entry with a count" || fail "fold: $(trace)"
printf 'fail\n' > "$F/open-mode"; uora_run blocking $UORA_HAPPY; rm -f "$F/open-mode"
[ "$(last_record '[has("steps"), has("child"), has("violations")] | any')" = false ] \
  && pass "a pre-launch exit writes no trace keys" || fail "pre-launch trace keys"
sv="$_UORA_FACTS_JQ"; _UORA_FACTS_JQ=''; uora_run blocking $UORA_HAPPY; _UORA_FACTS_JQ="$sv"
chk "a classification failure -> audit" error audit
[ "$(last_record '[(.child | keys | join(",")), (.violations | join(",")), (has("steps") | tostring)] | join(" ")')" = "rc classify false" ] \
  && pass "...keeping the child's rc and violations [classify], no steps" || fail "classify trace: $(last_record -c '{child, violations}')"
sv="$(declare -f _uora_classify)"; eval "_uora_classify_real${sv#_uora_classify}"
_uora_classify() { _uora_classify_real "$@"; return 1; }
uora_run blocking $UORA_HAPPY; eval "$sv"
chk "a classifier that prints facts but exits non-zero -> audit" error audit
[ "$(last_record '.violations | join(",")')" = classify ] && pass "...recorded as classify" || fail "classify rc: $(last_record -c .violations)"
_uora_classify() { printf '{"audit":"clean"}\n'; _uora_classify_real "$@"; }
uora_run blocking $UORA_HAPPY; eval "$sv"
chk "a classifier that prints two objects -> audit" error audit
# Refused calls never reach the guard, so the 202 calls cost the fake only (two tools alternate so nothing folds).
long=(); for _ in $(seq 101); do long+=('{"tool":"read_page","input":{"tabId":101},"result":"x","refuse":true}' '{"tool":"navigate","input":{"url":"https://chatgpt.com/","tabId":101},"result":"x","refuse":true}'); done
uora_run blocking ctx nav home find recheck upload attached send id "${long[@]}" close exit0
[ "$(last_record '[(.steps | length), .steps_dropped, .steps[-1].t] | map(tostring) | join(" ")')" = "200 12 tabs_close_mcp" ] \
  && pass "over 200 entries: the last 200 are kept and steps_dropped counts the rest" || fail "cap: $(last_record -c '[(.steps | length), .steps_dropped, .steps[-1].t]')"
# Hostile stream values never reach record.json: only closed-set words, booleans and integers do.
uora_run blocking ctx nav "$(_uora_std home 'READY SECRETPAGE' | $JQ -c '. + {error: true}')" close exit0
[ "$(last_record '.steps[2] | "\(.e)/\(.k)"')" = "true/null" ] && pass "an is_error result records e true and no grammar word" || fail "is_error: $(trace)"
uora_run blocking ctx nav 'home=READY SECRETPAGE' close exit0
[ "$(last_record '.steps[2] | "\(.k)/\(.v)"')" = "null/nongrammar" ] && pass "a non-grammar result records v nongrammar, not its text" || fail "nongrammar: $(trace)"
uora_run blocking ctx nav 'home=ERR bogus' close exit0
[ "$(last_record '.steps[2].k')" = "ERR other" ] && pass "an unknown ERR code records k ERR other" || fail "k bogus: $(trace)"
uora_run blocking ctx nav 'home=ERR server 500' close exit0
[ "$(last_record '.steps[2].k')" = "ERR server 500" ] && pass "an ERR code with a status records both" || fail "k server: $(trace)"
uora_run blocking ctx nav "{\"batch\":[$(_uora_std home | $JQ -c '. + {error: true}')]}" close exit0
[ "$(last_record '.steps[2].e')" = true ] && pass "a batched is_error result records e true" || fail "batch is_error: $(trace)"
rd="$T/finish-two"; mkdir -m 700 "$rd"
_uora_finish blocking "$T/finish-two.md" "$rd" error schema '{"tab":"9","child":{"rc":0}}{"tab":"8"}' 2>/dev/null
[ "$($JQ -r '[.status == "error", .tab, has("child")] | tojson' "$rd/record.json")" = '[true,null,false]' ] \
  && pass "facts holding two objects record neither and status error" || fail "two facts: $($JQ -c . "$rd/record.json")"
uora_run blocking ctx nav home find '{"tool":"javascript_tool","input":{"action":"javascript_exec","text":"alert(SECRETPAGE)","tabId":101},"result":"SECRETPAGE"}' close exit0
[ "$(last_record '.steps[4] | "\(.op)/\(.c)/\(.d)"')" = "other/deny/forbidden" ] && pass "an off-list snippet records op other" || fail "off-list: $(trace)"
for raw in 5 null false; do
  uora_run blocking ctx nav home "{\"tool\":\"find\",\"rawname\":$raw,\"input\":{},\"result\":\"x\",\"refuse\":true}" close exit0
  [ "$(last_record '[.steps[].t] | join(",")')" = "tabs_context_mcp,navigate,javascript_tool,other,tabs_close_mcp" ] \
    && pass "a $raw tool name records t other and keeps the steps around it" || fail "rawname $raw: $(trace)"
done
printf '%s\n' '{"type":"result","subtype":"error_secretpage","is_error":"yes","num_turns":"7","result":"SECRETPAGE"}' > "$F/hostile-result.jsonl"
uora_run blocking ctx nav home '{"record":"hostile-result.jsonl"}'
[ "$(last_record '.child | "\(.subtype) \(.is_error) \(.num_turns) \(.rc)"')" = "other null null 1" ] \
  && pass "an unknown lowercase subtype and mistyped is_error and num_turns are recorded as other and null" || fail "child: $(last_record -c .child)"
[ -z "$(leaks)" ] && pass "...and no record.json holds any stream text" || fail "leak: $(leaks)"
# §4 log-read (revision 18): an oob/ log the parent cannot read in full never replays as a clean, shorter one.
uora_run blocking ctx nav home find recheck upload '{"oob":"empty"}' close exit0
chk "an empty oob/ line file -> audit" error audit
[ "$(last_record '.violations | index("log-read") != null')" = true ] && pass "...recorded as log-read" || fail "empty oob: $(last_record -c .violations)"
uora_run blocking ctx nav home find recheck upload '{"oob":"gone"}' close exit0
chk "a missing oob/ dir -> audit" error audit
[ "$(last_record '.violations | index("log-read") != null')" = true ] && pass "...recorded as log-read" || fail "gone oob: $(last_record -c .violations)"
if [ "$(id -u)" != 0 ]; then
  for m in unreadable locked; do
    uora_run blocking ctx nav home find recheck upload "{\"oob\":\"$m\"}" close exit0
    chmod -R u+rwx "$HOME/.cache/busdriver/ultra-oracle" 2>/dev/null
    chk "oob/ $m -> audit" error audit
    [ "$(last_record '.violations | index("log-read") != null')" = true ] && pass "...recorded as log-read" || fail "$m oob: $(last_record -c .violations)"
  done
fi
uora_run blocking @disc
chk "disconnect at setup, blocking -> skipped:unavailable" skipped:unavailable extension-not-connected "reconnect Claude in Chrome"
[[ "$HINT" == *'"Show on startup"'* ]] && pass "...and it names Chrome's profile picker (#1192)" || fail "picker hint: $HINT"
uora_run background @disc
chk "disconnect at setup, background -> .rc 3 + reconnect hint" rc=3 extension-not-connected "reconnect Claude in Chrome"
uora_run blocking @auth
chk "signed-out child, blocking -> skipped:unavailable" skipped:unavailable claude-unavailable "not signed in"
uora_run background @auth
chk "signed-out child after dispatch -> .rc 3, claude-unavailable" rc=3 claude-unavailable "not signed in"
uora_run blocking ctx @tabgroup close exit0
chk "tab-group error on navigate, blocking -> skipped:unavailable (E28, revision 19)" skipped:unavailable tab-group "Google Chrome only"
[[ "$HINT" != *"could not be closed"* ]] && pass "...and a tab that closed adds no tab-cleanup notice" || fail "tab-group closed hint: $HINT"
uora_run background ctx @tabgroup close exit0
chk "tab-group error on navigate, background -> .rc 3 + browser hint" rc=3 tab-group "Google Chrome only"
uora_run blocking ctx @tabgroup @tgclose exit0
chk "tab-group error, then a failed close -> tab-group plus the tab-cleanup notice" skipped:unavailable tab-group "could not be closed"
uora_run blocking ctx nav home find=x @tgclose exit0
chk "zero-match find, then only the close hits tab-group -> child-died with the English-UI hint" error child-died "UI must be in English"
uora_run blocking ctx nav home find recheck "$(_uora_std upload "$UORA_TG_TEXT" | $JQ -c '. + {error: true}')" close exit0
chk "file_upload returning the tab-group error -> upload: the guard latched submitting" error upload ""
printf 'fail\n' > "$F/open-mode"; uora_run blocking $UORA_HAPPY; rm -f "$F/open-mode"
chk "a failing reopen -> extension-not-connected, no child" skipped:unavailable extension-not-connected "" 0
printf 'fail\n' > "$F/open-mode"; uora_run background $UORA_HAPPY; rm -f "$F/open-mode"
chk "a failing reopen, background -> .rc 3, no child" rc=3 extension-not-connected "" 0

# --- containment (§4): what the guard denies, and how the run ends
uora_run blocking ctx nav home find=x upload close exit0
chk "zero Attach files lines -> no-ref -> upload (not guard-denied)" error upload "UI must be in English"
two="$($JQ -r '.find' "$F/std-results.json")"$'\n'"$($JQ -r '.find' "$F/std-results.json" | grep 'Attach files' | sed 's/ref_7/ref_9/')"
uora_run blocking ctx nav home "find=$two" upload close exit0
chk "two Attach files lines -> no-ref -> upload" error upload
uora_run blocking ctx nav home find recheck '{"tool":"file_upload","input":{"paths":["/etc/hosts"],"ref":"ref_7","tabId":101},"result":"x"}' close exit0
chk "a foreign upload path -> guard-denied, not submit-uncertain" error guard-denied "outside its fixed steps"
[ "$(last_record .phase)" = setup ] && pass "...and the phase stayed setup" || fail "foreign path phase"
[ "$(last_record '[.steps[] | select(.d == "forbidden") | .t] | join(",")')" = file_upload ] && pass "...and the trace names the forbidden step" || fail "forbidden: $(trace)"
[ "$(last_record '.violations | index("forbidden") != null')" = true ] && pass "...and violations lists forbidden" || fail "forbidden violations: $(last_record '.violations | tojson')"
uora_run blocking ctx nav upload home find recheck upload attached send id poll dl get archive close exit0
chk "file_upload before READY is denied not-yet, then allowed once -> ok" ok - ""
uora_run blocking ctx nav home find '{"tool":"read_page","input":{"tabId":101},"result":"x"}' recheck upload attached send id poll dl get archive close exit0
chk "a read_page call -> forbidden -> guard-denied, never ok" error guard-denied
grep -q '^mcp__claude-in-chrome__javascript_tool SAVED ' "$F/executed" && pass "...although that run's J-get returned SAVED" || fail "read_page run never reached SAVED"
# positive control: the same steps without the read_page call publish ok, so guard-denied above outranks a publishable answer
uora_run blocking ctx nav home find recheck upload attached send id poll dl get archive close exit0
chk "...and the same run without the read_page call -> ok" ok - ""
uora_run blocking ctx nav home find '{"tool":"computer","input":{"action":"screenshot","tabId":101},"result":"x"}' exit0
chk "any computer action -> guard-denied" error guard-denied
uora_run blocking ctx nav home find find recheck upload exit0
chk "a second find -> guard-denied" error guard-denied
uora_run blocking ctx nav "{\"batch\":[$(_uora_std home),$(_uora_std find)]}" find recheck upload attached send id poll dl get archive close exit0
chk "J-home and find batched: find not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home "{\"batch\":[$(_uora_std find),$(_uora_std upload)]}" recheck upload attached send id poll dl get archive close exit0
chk "find and file_upload batched: upload not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload attached "{\"batch\":[$(_uora_std send),$(_uora_std id)]}" id poll dl get archive close exit0
chk "J-send and J-id batched: J-id not-yet, reissued -> ok (#1192)" ok - ""
uora_run blocking ctx nav home find recheck upload attached send id dl "{\"batch\":[$(_uora_std poll),$(_uora_std get)]}" get archive close exit0
chk "J-poll and J-get batched: J-get not-yet until DONE, reissued -> ok (#1192)" ok - ""
uora_run blocking ctx nav home find recheck upload attached send id poll dl "{\"batch\":[$(_uora_std get),$(_uora_std archive)]}" archive close exit0
chk "J-get and J-archive batched: J-archive not-yet until SAVED, reissued -> ok (#1192)" ok - ""
uora_run blocking ctx nav home find recheck upload attached "{\"batch\":[$(_uora_std id),$(_uora_std send)]}" id poll dl get archive close exit0
chk "J-id listed before its batched J-send: not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload attached send id poll dl "{\"batch\":[$(_uora_std archive),$(_uora_std get)]}" archive close exit0
chk "J-archive listed before its batched J-get: not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload attached "{\"batch\":[$(_uora_std send),$(_uora_std poll)]}" id poll dl get archive close exit0
chk "J-send and J-poll batched: J-poll not-yet until UORA_ID, J-id runs first -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload attached send id dl "{\"batch\":[$(_uora_std poll PENDING),$(_uora_std get)]}" poll get archive close exit0
chk "J-poll PENDING batched with J-get: J-get not-yet, back to J-poll -> ok" ok - ""
uora_run blocking ctx nav home find recheck "{\"batch\":[$(_uora_std upload),$(_uora_std attached)]}" attached send id poll dl get archive close exit0
chk "file_upload and J-attached batched: J-attached not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home find recheck "{\"batch\":[$(_uora_std attached),$(_uora_std upload)]}" attached send id poll dl get archive close exit0
chk "J-attached listed before its batched file_upload: not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload "{\"batch\":[$(_uora_std attached PENDING),$(_uora_std send)]}" attached send id poll dl get archive close exit0
chk "J-attached PENDING batched with J-send: J-send not-yet, back to J-attached -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload attached "{\"batch\":[$(_uora_std get),$(_uora_std send)]}" id poll dl get archive close exit0
chk "J-get batched ahead of J-send: not-yet, never forbidden -> ok" ok - ""
uora_run blocking ctx nav home "{\"batch\":[$(_uora_std find),{\"tool\":\"file_upload\",\"input\":{\"paths\":[\"@STAGED@\"],\"ref\":\"ref_9\",\"tabId\":101},\"result\":\"x\"}]}" recheck upload attached send id poll dl get archive close exit0
chk "find batched with a guessed-ref upload: not-yet, reissued with find's ref -> ok" ok - ""
uora_run blocking ctx nav home find recheck '{"tool":"file_upload","input":{"paths":["@STAGED@"],"ref":"ref_9","tabId":101},"result":"x"}' upload attached send id poll dl get archive close exit0
chk "a guessed-ref upload evaluated after find's record: not-yet, reissued -> ok" ok - ""
uora_run blocking ctx nav home find recheck "{\"batch\":[$(_uora_std send),$(_uora_std get),$(_uora_std upload)]}" attached send id poll dl get archive close exit0
chk "J-send and J-get batched ahead of the upload: not-yet, no forbidden -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload "{\"batch\":[$(_uora_std attached 'ERR upload'),$(_uora_std send)]}" close exit0
chk "J-attached ERR upload batched with a denied J-send -> upload, not submit-uncertain" error upload
uora_run blocking ctx nav home find recheck upload 'attached=ERR upload' send!
chk "a J-send denied not-yet with no stream result -> upload, not submit-uncertain" error upload
uora_run blocking ctx nav home find recheck '{"tool":"file_upload","input":{"paths":["@STAGED@"],"ref":"ref_7","tabId":101},"result":"x","refuse":true}' exit0
chk "E16: a timed-out guard on file_upload -> refusal, no upload, never ok" error audit
[ "$(last_record .phase)" = setup ] && pass "...and the phase stayed setup" || fail "E16 phase"
uora_run blocking ctx nav home find recheck "{\"tool\":\"file_upload\",\"input\":{\"paths\":[\"@STAGED@\"],\"ref\":\"ref_7\",\"tabId\":999},\"result\":\"x\",\"die\":true}"
chk "a foreign-tab upload with no result -> forbidden deny -> guard-denied" error guard-denied
uora_run blocking ctx nav home find recheck "{\"tool\":\"file_upload\",\"input\":{\"paths\":[\"@STAGED@\"],\"ref\":\"ref_8\",\"tabId\":101},\"result\":\"x\",\"die\":true}"
chk "a wrong-ref upload with no result -> not-yet, no upload -> child-died (revision 15)" error child-died
[ "$(last_record .phase)" = setup ] && pass "...and the phase stayed setup" || fail "foreign-ref phase"
# A retryable (not-yet) deny on an upload before find, then the child dies: no violation, so the
# phase table decides -> setup, child-died.
uora_run blocking ctx nav home '{"tool":"file_upload","input":{"paths":["@STAGED@"],"ref":"ref_7","tabId":101},"result":"x","die":true}'
chk "an upload before find (not-yet deny) with no result -> setup, child-died" error child-died
[ "$(last_record .phase)" = setup ] && pass "...and the phase stayed setup" || fail "not-yet upload phase"
uora_run blocking ctx nav home '{"strand":true}' find recheck upload exit0
chk "a stranded guard.lock -> busy denials, never ok" error child-died
# A cancelled consult: TERM to the core mid-run kills the child's group, never uploads afterwards,
# releases the mutex and leaves no .rc 0 (the core's INT/TERM/HUP traps, Task 13).
uora_scenario ctx nav home find recheck '{"sleep":6}' upload attached send id poll dl get archive close exit0
UORA_N=$((UORA_N + 1)); OUT="$T/out/c$UORA_N.md"; rm -f "$F/launches"
ST="$(_uora_chrome_consult --prompt-file "$T/prompt.txt" --out "$OUT" --mode background)"
i=0; while [ "$(uora_launches)" = 0 ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
crd="$(ls -td "$HOME/.cache/busdriver/ultra-oracle"/run-* 2>/dev/null | head -1)"
i=0; while [ ! -s "$crd/core.pid" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM "$(cat "$crd/core.pid")"
i=0; while [ ! -f "$OUT.rc" ] && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
sleep 1
[ "$ST" = dispatched ] && ! pgrep -f "$T/bin/claude -p" >/dev/null && pass "TERM to the core kills the child's group" || fail "child survived a cancelled consult"
[ "$(cat "$OUT.rc" 2>/dev/null)" != 0 ] && pass "a cancelled consult never reports .rc 0" || fail "cancelled consult rc=$(cat "$OUT.rc" 2>/dev/null)"
sleep 7    # past the scenario's sleep: a surviving child would reach file_upload by now
[ ! -e "$crd/phase" ] || [ "$(cat "$crd/phase")" = setup ] && [ "$(/usr/bin/jq -r '.phase // "setup"' "$crd/record.json" 2>/dev/null)" = setup ] \
  && pass "nothing uploaded after the cancel (phase stayed setup)" || fail "the cancelled consult reached $(cat "$crd/phase" 2>/dev/null)"
uora_run blocking $UORA_HAPPY
chk "the mutex is free right after a cancelled consult" ok - ""
# a guard that exits 0 with no output decides nothing: nothing is pre-approved for chrome tools (E16)
cp -R "$DIR/scripts/hooks/ultra-oracle-child" "$T/child"; printf '#!/bin/bash\nexit 0\n' > "$T/child/guard.sh"
_UORA_CHILD_DIR_SAVE="$_UORA_CHILD_DIR"; _UORA_CHILD_DIR="$T/child"
uora_run blocking $UORA_HAPPY
_UORA_CHILD_DIR="$_UORA_CHILD_DIR_SAVE"
chk "a silent guard -> every chrome call refused, never ok" error audit
[ -z "$(find "$HOME/Downloads" -name 'uora-*')" ] && pass "...and nothing was downloaded" || fail "silent guard ran a call"

# --- submitting (§2)
uora_run blocking ctx nav home find recheck upload exit0
chk "a stream ending after file_upload -> upload, the hint names the draft" error upload "draft with the attachment"
uora_run blocking ctx nav home find recheck upload 'attached=ERR upload' close exit0
chk "J-attached ERR upload -> upload" error upload
uora_run blocking ctx nav home find recheck upload attached 'send!'
chk "a stream ending right after the J-send tool_use -> submit-uncertain" error submit-uncertain "unarchived consult chat"
uora_run blocking ctx nav home find recheck upload attached 'send=ERR focus' close exit0
chk "J-send ERR focus -> send" error send "draft with the attachment"
uora_run blocking ctx nav home find recheck upload attached 'send=ERR send' close exit0
chk "J-send ERR send -> send" error send
uora_run blocking ctx nav home find recheck upload attached send id=NOID close exit0
chk "SENT then NOID -> submit-uncertain" error submit-uncertain

# --- submitted (§2): the id is named, nothing archived, one child
uora_run blocking ctx nav home find recheck upload attached send id exit0
chk "exit 0 right after UORA_ID -> child-died with the id" error child-died "0f0e0d0c-0b0a-4908-8706-050403020100"
uora_run blocking ctx nav home find recheck upload attached send id poll exit0
chk "exit 0 after DONE -> child-died with the id" error child-died "0f0e0d0c-0b0a-4908-8706-050403020100"
grep -q j-archive "$F/scenario.jsonl" && fail "scenario archived" || pass "...and nothing was archived"
uora_run blocking ctx nav home find recheck upload attached send id 'poll=ERR timeout' close exit0
chk "ERR timeout during PENDING -> fetch-timeout, with the id" error fetch-timeout "0f0e0d0c"
uora_run blocking ctx nav home find recheck upload attached send id 'poll=ERR network' close exit0
chk "ERR network -> network" error network "could not be reached"
uora_run blocking ctx nav home find recheck upload attached send id 'poll=ERR gone 404' close exit0
chk "HTTP 404 -> gone" error gone "no longer exists"
uora_run blocking ctx nav home find recheck upload attached send id 'poll=ERR rate 429' close exit0
chk "HTTP 429 -> rate, naming the code" error rate "HTTP 429"
uora_run blocking ctx nav home find recheck upload attached send id 'poll=ERR zzz' close exit0
chk "an unlisted ERR -> terminal error" error child-died
uora_run blocking ctx nav home find recheck upload attached send id poll 'get=ERR binding' close exit0
chk "a continued existing conversation -> binding, nothing archived" error binding

# --- after SAVED (§4 precedence 1 and 2)
uora_run blocking ctx nav home find recheck upload attached send id poll dl get '{"tool":"read_page","input":{"tabId":101},"result":"x"}' exit0
chk "SAVED then a forbidden deny -> guard-denied" error guard-denied
uora_run blocking ctx nav home find recheck upload attached send id poll dl get 'archive!'
chk "SAVED, then an allowed J-archive with no result -> ok" ok - ""
uora_run blocking ctx nav home find recheck upload attached send id poll '{"download":{"never":true}}' 'get=@SAVED@' '{"exit":1}'
chk "SAVED with the file never settling, then a crash -> error, never ok" error download-missing
[ -z "$(find "$HOME/Downloads" -name 'uora-*')" ] && pass "...and cleanup deleted the .crdownload" || fail "crdownload left"
uora_run blocking ctx nav home find recheck upload attached send id poll dl '{"exit":1}'
chk "a child that dies between the download and SAVED -> the file is never accepted" error child-died
[ -z "$(find "$HOME/Downloads" -name 'uora-*')" ] && pass "...and cleanup deleted it" || fail "unaccepted download left"

[ "$FAIL" = 0 ] && echo "PASS test-ultra-oracle-chrome-phases" || exit 1
