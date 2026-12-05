#!/usr/bin/env bash
# Brainstorming Step 2.6 three-role dispatch (docs/specs/2026-12-02-brainstorming-three-role-dispatch-design.md).
# Static: both fences classify OK with 20 lines of headroom, carry no heredoc or comment, and the
# dispatch fence's gate exemption rests on its literal dispatcher path (mutation included).
# Run: the dispatch fence is EXECUTED from the live SKILL.md under bash and zsh against a stub
# resolver and dispatcher in a fake plugin root. Resolver: the three legacy defaults.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL_MD="$ROOT/skills/brainstorming/SKILL.md"
CLASSIFIER="$ROOT/hooks/gate-scripts/lib/marker_check.py"
LIBDIR="$ROOT/hooks/gate-scripts/lib"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s :: %s\n' "$1" "${2:-}"; }
skip() { printf '  skip  %s\n' "$1"; }

ZSH="$(command -v zsh || true)"
_tmp="$(mktemp -d)" || exit 1
WORK="$(cd "$_tmp" && pwd -P)" || exit 1
ere() { printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g'; }
kill_under() { local p; p="$(ere "$1")" && [[ -n "$p" ]] && pkill -f "$p" 2>/dev/null; }
trap 'kill_under "$WORK/"; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/cwd" || exit 1
have_zsh() {
    if [[ -n "$ZSH" ]]; then return 0; fi
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then no "$1" "zsh not installed in CI (#821)"; else skip "$1 (zsh not installed)"; fi
    return 1
}

# ── Extraction ─────────────────────────────────────────────────────────────────
SEC="$(awk '/^## Step 2\.6/ {f=1; next} f && /^## / {exit} f' "$SKILL_MD")"
fence_n() { printf '%s\n' "$SEC" | awk -v n="$1" '/^```bash$/ {c++; if (c==n) {f=1; next}} f && /^```$/ {exit} f'; }
template() { printf '%s\n' "$SEC" | awk -v h="#### Template: $1" '$0==h {f=1; next} f && /^```text$/ {g=1; next} g && /^```$/ {exit} g'; }
PREP="$(fence_n 1)"
DISP="$(fence_n 2)"
SUFFIX=Ab12Cd
DISP_S="${DISP/brainstorm.SUFFIX/brainstorm.$SUFFIX}"
if [[ -n "$PREP" && -n "$DISP" && "$DISP_S" != "$DISP" && "$PREP" == *mktemp* && "$DISP" == *resolve_role_cli* ]]; then
    ok "extract: prepare and dispatch fences found in Step 2.6"
else
    no "extract" "prep=${#PREP} disp=${#DISP}"
fi

# ── Static ─────────────────────────────────────────────────────────────────────
verdict() {
    local payload
    payload=$(python3 -c 'import json,sys;print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1" 2>/dev/null) || { printf 'ERROR'; return; }
    python3 -I "$CLASSIFIER" <<<"$payload" 2>/dev/null || printf 'ERROR'
}
_pad20="$(printf '# pad padding padding padding padding\n%.0s' {1..20})"$'\n'
_s1=1; _d1=""
for _f in "$PREP" "$DISP_S"; do
    _v1=$(verdict "$_f"); _v2=$(verdict "$_pad20$_f")
    [[ "$_v1" == 'OK|' && "$_v2" == 'OK|' ]] || { _s1=0; _d1+="bare=$_v1 padded=$_v2 "; }
done
[[ $_s1 -eq 1 ]] && ok "static: both fences classify OK, bare and with 20 comment lines" || no "static: classifier budget" "$_d1"

_trap="$(grep -m1 "^trap '" <<<"$DISP")"
if [[ "$_trap" == *'rm -f "$D/prior_art.txt"'* && "$_trap" != *'$r'* ]]; then
    ok "static: EXIT trap removes files by literal name (no variable-built rm target)"
else
    no "static: trap rm targets" "$_trap"
fi
if ! grep -q '<<' <<<"$PREP$DISP" && ! grep -qE '^[[:space:]]*#' <<<"$PREP"$'\n'"$DISP"; then
    ok "static: no heredoc and no comment in either fence"
else
    no "static: heredoc/comment" "a fence carries a heredoc or a comment line"
fi

gatefn() { # <module> <function> <command> -> True/False
    python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
mod = __import__(sys.argv[2])
print(getattr(mod, sys.argv[3])(sys.argv[4]))' "$LIBDIR" "$1" "$2" "$3" 2>/dev/null || printf 'ERROR'
}
_m=$(gatefn cmdword is_file_mod "$DISP_S"); _e=$(gatefn delib_gate is_exempt "$DISP_S"); _p=$(gatefn cmdword is_file_mod "$PREP")
if [[ "$_m" == True && "$_e" == True && "$_p" == False ]]; then
    ok "static: dispatch fence is file-modifying and delib-exempt; prepare fence is not file-modifying"
else
    no "static: gate classification" "disp file_mod=$_m exempt=$_e prep file_mod=$_p"
fi
_mut="${DISP_S//skills\/dispatch-cli\/scripts\//skills/dispatch-cli/bin/}"
_me=$(gatefn delib_gate is_exempt "$_mut")
[[ "$_mut" != "$DISP_S" && "$_me" == False ]] && ok "static/mutation: rewritten dispatcher path loses the exemption" || no "static/mutation" "exempt=$_me"

QS='Query limit: an external search or fetch may contain only public product names, version numbers, published API identifiers and general technical terms. Check repository paths, internal names and other text quoted from this brief locally only; never put them in a search query.'
_q=1
for _r in prior_art in_repo divergent; do
    _t="$(template "$_r")"
    [[ -n "$_t" && "$_t" == *"$QS"* && "$_t" == *'<BRIEF>'* ]] || { _q=0; no "static: template $_r" "missing, or lacks the query sentence or <BRIEF>"; }
done
[[ $_q -eq 1 ]] && ok "static: all three templates carry the query sentence verbatim and a <BRIEF> slot"

SPEC_MD="$ROOT/docs/specs/2026-12-02-brainstorming-three-role-dispatch-design.md"
if [[ -f "$SPEC_MD" ]] && ! grep -q '^```bash' "$SPEC_MD"; then ok "static: the design doc holds no bash fence, so SKILL.md is the only copy"; else no "static: spec fence" "design doc missing or holds a bash fence"; fi

_stop=1
for _n in 'The same stop applies whenever any role is `interrupted` or `killed`, or an agy-routed role'"'"'s `.err` has no `saved:` line or its saved file cannot be Read in full' \
    'The outcome label never waives one of these triggers' \
    'have the user inspect the working tree, `.git` config and hooks included' \
    'The user inspects the whole tree, not only the listed paths' \
    'including the Step 8b commit and the After-the-Design commit' \
    'no council escalation in Step 4, whose resolver runs `git rev-parse`, and no Step 5.6 fence'; do
    grep -qF -- "$_n" "$SKILL_MD" || { _stop=0; no "static: stop-before-git" "missing: $_n"; }
done
[[ $_stop -eq 1 ]] && ok "static: SKILL.md states the stop before git — triggers incl. the saved-file clause, any outcome label, whole-tree and .git inspection, After-the-Design commit, council/Step 5.6 hold-back"
if grep -qF 'STAMP="$(date +%s)-$$"' "$ROOT/skills/dispatch-cli/scripts/dispatch.sh"; then ok "static: dispatch.sh names each saved answer by time and PID, so same-CLI dispatches get distinct files"; else no "static: dispatch.sh saved-file name" "STAMP no longer carries the PID"; fi

if ! grep -q 'marker_check' "$SKILL_MD"; then ok "static: SKILL.md never names the classifier script"; else no "static: classifier named"; fi

# ── Run ────────────────────────────────────────────────────────────────────────
mkplugin() { # <casedir>
    local p="$1/plugin"
    mkdir -p "$p/scripts/lib" "$p/skills/dispatch-cli/scripts"
    cat > "$p/scripts/lib/resolve-cli.sh" <<'EOF'
resolve_role_cli() {
  case "$1" in
    brainstorming.prior_art) printf '%s\n' "${STUB_CLI_prior_art:-grok}" ;;
    brainstorming.in_repo)   [ -z "${STUB_SLOW_RESOLVE:-}" ] || sleep 0.5; printf '%s\n' "${STUB_CLI_in_repo:-codex}" ;;
    brainstorming.divergent) [ -z "${STUB_SLOW_RESOLVE:-}" ] || sleep 0.5; printf '%s\n' "${STUB_CLI_divergent:-agy}" ;;
  esac
}
EOF
    cat > "$p/skills/dispatch-cli/scripts/dispatch.sh" <<'EOF'
#!/bin/bash
cli="$2"
role="$(head -n 1)"
role="${role#ROLE=}"
printf 'HD=%s\n' "${HINDSIGHT_DISABLED-unset}" > "$STUB_LOG.$role"
printf '%s\n' "$(pwd -P)" > "$STUB_LOG.cwd.$role"
ls -A > "$STUB_LOG.cwdls.$role"
n=0; for f in "$HOME"/.claude/brainstorm.*/prior_art.cli "$HOME"/.claude/brainstorm.*/in_repo.cli "$HOME"/.claude/brainstorm.*/divergent.cli; do [ -s "$f" ] && n=$((n + 1)); done
printf '%s\n' "$n" > "$STUB_LOG.resolved.$role"
sv="$STUB_LOG.saved.$role"
[ -z "${STUB_SAVE_BY_CLI:-}" ] || sv="$STUB_LOG.saved.$cli.$$"
mv="STUB_MODE_$role"
case "${!mv:-ok}" in
  ok) echo "Dispatching to $cli" >&2; echo "ANSWER-$role-$cli" | tee "$sv"; echo "$cli -> ok (1s) | saved: $sv" >&2; exit 0 ;;
  fail124) echo "ANSWER-partial-$role" | tee "$sv"; echo "$cli -> timeout (300s) | saved: $sv" >&2; exit 124 ;;
  empty) : > "$sv"; echo "$cli -> ok (1s) | saved: $sv" >&2; exit 0 ;;
  sleep) sleep 6; exit 0 ;;
  sig) kill -TERM $$ ;;
  rmcli) rm -f "$HOME"/.claude/brainstorm.*/"$role".cli; echo "$cli -> ok (1s) | saved: $sv" >&2; echo x > "$sv"; exit 0 ;;
esac
EOF
    chmod +x "$p/skills/dispatch-cli/scripts/dispatch.sh"
}
newcase() { local d="$WORK/$1"; mkdir -p "$d/home/.claude/brainstorm.$SUFFIX" "$d/tmp"; mkplugin "$d"
    local r; for r in prior_art in_repo divergent; do printf 'ROLE=%s\nbrief\n' "$r" > "$d/home/.claude/brainstorm.$SUFFIX/$r.txt"; done
    printf '%s' "$d"; }
mkcmd() { # <shell> <casedir> [preamble...]
    local shell=$1 d=$2; shift 2
    {
        if [[ "$shell" == *zsh ]]; then printf 'setopt errexit pipefail\n'; else printf 'set -euo pipefail\n'; fi
        printf 'printf "%%s\\n" "$$" > %q\n' "$d/pid"
        printf 'unset CLAUDE_PLUGIN_ROOT\nexport BUSDRIVER_PLUGIN_ROOT=%q STUB_LOG=%q HINDSIGHT_DISABLED=0 TMPDIR=%q\n' "$d/plugin" "$d/log" "$d/tmp"
        local e; for e in "$@"; do printf 'export %s=%q\n' "${e%%=*}" "${e#*=}"; done
        printf '%s\n' "$DISP_S"
    } > "$d/cmd"
}
run_case() { # <shell> <casedir> [preamble...] -> rc; out/err in casedir; cwd is $RUN_CWD (default: $WORK/cwd, outside both the fake plugin and any checkout)
    local shell=$1 d=$2; shift 2
    mkcmd "$shell" "$d" "$@"
    (cd "${RUN_CWD:-$WORK/cwd}" && HOME="$d/home" perl -e 'alarm shift; exec @ARGV' 30 "$shell" "$d/cmd" > "$d/out" 2> "$d/err")
}
gone() { [[ ! -e "$1/home/.claude/brainstorm.$SUFFIX" ]]; }

run_suite() { # <shell> <label>
    local sh=$1 L=$2 d rc
    d=$(newcase "$L-ok"); [[ ! -e "$d/home/.cache" ]] || no "$L run: setup" "test HOME already has .cache"
    run_case "$sh" "$d" STUB_SLOW_RESOLVE=1; rc=$?
    if [[ $rc -eq 0 ]] && grep -qxF '=== prior_art (grok, exit=0) ===' "$d/out" && grep -qxF '=== in_repo (codex, exit=0) ===' "$d/out" \
        && grep -qxF '=== divergent (agy, exit=0) ===' "$d/out" && grep -qF "saved: $d/log.saved.in_repo" "$d/out" \
        && ! grep -q 'ANSWER-' "$d/out" && gone "$d"; then
        ok "$L run: all ok — three headers, saved lines, no inline answers, dir removed"
    else no "$L run: all ok" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi
    if [[ "$(cat "$d/log.resolved.prior_art" "$d/log.resolved.in_repo" "$d/log.resolved.divergent" 2>/dev/null | tr -d '\n')" == 333 ]]; then
        ok "$L run: all three roles are resolved before the first dispatch starts"
    else no "$L run: resolve order" "$(cat "$d"/log.resolved.* 2>/dev/null | tr '\n' ' ')"; fi
    if [[ "$(cat "$d/log.prior_art" 2>/dev/null)" == 'HD=1' && "$(cat "$d/log.in_repo" 2>/dev/null)" == 'HD=0' && "$(cat "$d/log.divergent" 2>/dev/null)" == 'HD=0' ]]; then
        ok "$L run: HINDSIGHT_DISABLED=1 reaches prior_art only; others keep the caller's value"
    else no "$L run: hindsight" "pa=$(cat "$d/log.prior_art" 2>/dev/null) ir=$(cat "$d/log.in_repo" 2>/dev/null)"; fi
    local pcwd; pcwd="$(cat "$d/log.cwd.prior_art" 2>/dev/null)"
    if [[ "$pcwd" == "$(cd "$d/home/.cache" && pwd -P)/brainstorm-cwd."* && -e "$d/log.cwdls.prior_art" && ! -s "$d/log.cwdls.prior_art" && ! -e "$pcwd" ]] \
        && [[ "$(cat "$d/log.cwd.in_repo" 2>/dev/null)" == "$(cd "$WORK/cwd" && pwd -P)" && "$(cat "$d/log.cwd.divergent" 2>/dev/null)" == "$(cd "$WORK/cwd" && pwd -P)" ]] \
        && [[ -z "$(ls -A "$d/home/.cache")" && -z "$(ls -A "$d/tmp")" ]]; then
        ok "$L run: prior_art on grok runs in an empty brainstorm-cwd.* dir under \$HOME/.cache (made, then removed); the others keep the caller's cwd"
    else no "$L run: prior_art cwd" "pa=$pcwd ls=$(cat "$d/log.cwdls.prior_art" 2>/dev/null) ir=$(cat "$d/log.cwd.in_repo" 2>/dev/null) cache=$(ls -A "$d/home/.cache" 2>&1)"; fi

    d=$(newcase "$L-124"); run_case "$sh" "$d" STUB_MODE_in_repo=fail124; rc=$?
    if [[ $rc -eq 0 ]] && grep -qxF '=== in_repo (codex, exit=124) ===' "$d/out" && grep -qxF '=== prior_art (grok, exit=0) ===' "$d/out" \
        && grep -qxF '=== divergent (agy, exit=0) ===' "$d/out" && gone "$d"; then
        ok "$L run: one role exits 124 — every header still prints"
    else no "$L run: exit 124" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-none"); run_case "$sh" "$d" STUB_CLI_divergent=none; rc=$?
    if [[ $rc -eq 0 ]] && grep -qxF '=== divergent (none) ===' "$d/out" && grep -qxF '(not dispatched: none)' "$d/out" && [[ ! -e "$d/log.divergent" ]]; then
        ok "$L run: unresolved role prints not dispatched and is never launched"
    else no "$L run: none" "rc=$rc out=$(cat "$d/out")"; fi

    d=$(newcase "$L-empty"); run_case "$sh" "$d" STUB_MODE_prior_art=empty; rc=$?
    if [[ $rc -eq 0 ]] && grep -A1 -xF '=== prior_art (grok, exit=0) ===' "$d/out" | grep -qxF '(no output)'; then
        ok "$L run: empty answer prints (no output)"
    else no "$L run: empty" "rc=$rc out=$(cat "$d/out")"; fi

    d=$(newcase "$L-same"); run_case "$sh" "$d" STUB_CLI_prior_art=codex STUB_CLI_divergent=codex STUB_SAVE_BY_CLI=1; rc=$?
    local psv isv dsv
    psv="$(awk '/^=== /{r=$2} r=="prior_art" && /saved: /{sub(/.*saved: /,""); print}' "$d/out")"
    isv="$(awk '/^=== /{r=$2} r=="in_repo" && /saved: /{sub(/.*saved: /,""); print}' "$d/out")"
    dsv="$(awk '/^=== /{r=$2} r=="divergent" && /saved: /{sub(/.*saved: /,""); print}' "$d/out")"
    if [[ $rc -eq 0 ]] && grep -qxF '=== prior_art (codex, exit=0) ===' "$d/out" && grep -qxF '=== divergent (codex, exit=0) ===' "$d/out" \
        && [[ -n "$psv" && -n "$isv" && -n "$dsv" && "$psv" != "$isv" && "$psv" != "$dsv" && "$isv" != "$dsv" ]] \
        && [[ "$(cat "$psv")" == ANSWER-prior_art-codex && "$(cat "$isv")" == ANSWER-in_repo-codex && "$(cat "$dsv")" == ANSWER-divergent-codex ]]; then
        ok "$L run: roles routed to one CLI stay keyed by role"
        [[ "$(cat "$d/log.cwd.prior_art" 2>/dev/null)" == "$(cd "$WORK/cwd" && pwd -P)" && ! -e "$d/home/.cache" ]] && ok "$L run: prior_art on codex keeps the caller's cwd and makes no ~/.cache dir" || no "$L run: prior_art on codex cwd" "$(cat "$d/log.cwd.prior_art" 2>/dev/null)"
    else no "$L run: same cli" "rc=$rc out=$(cat "$d/out")"; fi

    d=$(newcase "$L-noprompt"); rm -f "$d/home/.claude/brainstorm.$SUFFIX/in_repo.txt"; run_case "$sh" "$d"; rc=$?
    if [[ $rc -ne 0 ]] && grep -qF 'brainstorming: prompt file missing or empty' "$d/err" && ! grep -q '^===' "$d/out" \
        && [[ ! -e "$d/log.prior_art" && ! -e "$d/log.divergent" ]] && gone "$d"; then
        ok "$L run: a missing prompt file stops the fence before any role launches"
    else no "$L run: missing prompt" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-noresolver"); rm -f "$d/plugin/scripts/lib/resolve-cli.sh"; run_case "$sh" "$d"; rc=$?
    if [[ $rc -ne 0 ]] && grep -qF 'brainstorming: cannot load the resolver' "$d/err" && ! grep -q '^===' "$d/out" && [[ ! -e "$d/log.prior_art" ]] && gone "$d"; then
        ok "$L run: a missing resolver is a pre-launch error and nothing launches"
    else no "$L run: missing resolver" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi
    d=$(newcase "$L-emptyresolver"); : > "$d/plugin/scripts/lib/resolve-cli.sh"; run_case "$sh" "$d"; rc=$?
    if [[ $rc -ne 0 ]] && grep -qF 'defines no resolve_role_cli' "$d/err" && ! grep -q '^===' "$d/out" && [[ ! -e "$d/log.prior_art" ]] && gone "$d"; then
        ok "$L run: a resolver without resolve_role_cli is a pre-launch error and nothing launches"
    else no "$L run: empty resolver" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-pathresolver"); : > "$d/plugin/scripts/lib/resolve-cli.sh"; mkdir -p "$d/bin"; printf '#!/bin/sh\necho codex\n' > "$d/bin/resolve_role_cli"; chmod +x "$d/bin/resolve_role_cli"
    run_case "$sh" "$d" "PATH=$d/bin:$PATH"; rc=$?
    if [[ $rc -ne 0 ]] && grep -qF 'defines no resolve_role_cli' "$d/err" && [[ ! -e "$d/log.prior_art" ]] && gone "$d"; then
        ok "$L run: an executable named resolve_role_cli on PATH does not stand in for the resolver"
    else no "$L run: PATH resolver" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-roresolver"); : > "$d/plugin/scripts/lib/resolve-cli.sh"
    if [[ "$sh" == bash ]]; then
        mkcmd "$sh" "$d"; { printf 'resolve_role_cli() { echo codex; }\nreadonly -f resolve_role_cli\n'; cat "$d/cmd"; } > "$d/cmd2"
        (cd "$WORK/cwd" && HOME="$d/home" perl -e 'alarm shift; exec @ARGV' 30 bash "$d/cmd2" > "$d/out" 2> "$d/err"); rc=$?
        if [[ $rc -ne 0 ]] && grep -qF 'cannot clear an inherited resolve_role_cli' "$d/err" && [[ ! -e "$d/log.prior_art" ]] && gone "$d"; then
            ok "$L run: a readonly inherited resolve_role_cli is a pre-launch error"
        else no "$L run: readonly resolver" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi
    fi

    d=$(newcase "$L-nocache"); : > "$d/home/.cache"; run_case "$sh" "$d"; rc=$?
    if [[ $rc -eq 0 ]] && grep -A2 -xF '=== prior_art (grok, exit=1) ===' "$d/out" | grep -qF "cannot create an empty working directory under $d/home/.cache" \
        && [[ ! -e "$d/log.prior_art" && -e "$d/log.in_repo" && -e "$d/log.divergent" ]] && ! grep -q 'brainstorming:' "$d/out" "$d/err" && gone "$d"; then
        ok "$L run: no ~/.cache dir for prior_art fails that role alone; grok never starts, the others run"
    else no "$L run: no ~/.cache" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-sig"); run_case "$sh" "$d" STUB_MODE_in_repo=sig; rc=$?
    if [[ $rc -eq 0 ]] && grep -A1 -xF '=== in_repo (codex, exit=killed) ===' "$d/out" | grep -qxF '(dispatcher exit 143)' && grep -qxF '=== prior_art (grok, exit=0) ===' "$d/out" \
        && grep -qF "(a role was killed: logs are kept in $d/home/.claude/brainstorm.$SUFFIX, empty working dir: $d/home/.cache/brainstorm-cwd." "$d/out" && ! gone "$d" && [[ -e "$d/home/.claude/brainstorm.$SUFFIX/in_repo.err" ]]; then
        ok "$L run: a dispatcher killed by a signal shows exit=killed and the fence keeps its logs"
    else no "$L run: signal" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-rmcli"); run_case "$sh" "$d" STUB_MODE_divergent=rmcli; rc=$?
    if [[ $rc -eq 0 ]] && grep -qxF '=== divergent (unknown, exit=killed) ===' "$d/out" && grep -qF "(a role was killed: logs are kept in $d/home/.claude/brainstorm.$SUFFIX" "$d/out" && ! gone "$d"; then
        ok "$L run: a launched role whose CLI cannot be read back is reported killed, so the stop before git applies"
    else no "$L run: unreadable .cli" "rc=$rc out=$(cat "$d/out") err=$(cat "$d/err")"; fi

    d=$(newcase "$L-relroot"); RUN_CWD="$d" run_case "$sh" "$d" BUSDRIVER_PLUGIN_ROOT=plugin; rc=$?; unset RUN_CWD
    if [[ $rc -ne 0 ]] && grep -qF 'plugin root must be an absolute path' "$d/err" && [[ ! -e "$d/log.prior_art" ]] && gone "$d"; then
        ok "$L run: a relative plugin root is refused before anything launches"
    else no "$L run: relative root" "rc=$rc err=$(cat "$d/err")"; fi

    d=$(newcase "$L-term"); mkcmd "$sh" "$d" STUB_MODE_prior_art=sleep STUB_MODE_in_repo=sleep STUB_MODE_divergent=sleep
    local t0 p i
    # Capture through a pipe, as the harness does: a stub holding the fence's stdout would keep it open.
    (cd "$WORK/cwd" && HOME="$d/home" perl -e 'alarm shift; exec @ARGV' 30 "$sh" "$d/cmd" 2> "$d/err"; echo "rc=$?" >&2) 2> "$d/rcfile" | cat > "$d/out" &
    p=$!
    i=0
    until [[ -e "$d/log.prior_art" && -e "$d/log.in_repo" && -e "$d/log.divergent" && -s "$d/pid" ]] || (( i++ >= 50 )); do sleep 0.1; done
    t0=$SECONDS
    kill -TERM "$(cat "$d/pid")" 2>/dev/null
    wait "$p"
    rc=$(sed -n 's/^rc=//p' "$d/rcfile")
    if [[ -e "$d/log.prior_art" && -e "$d/log.in_repo" && -e "$d/log.divergent" && -n "$rc" && "$rc" != 0 ]] && (( SECONDS - t0 < 4 )) && ! grep -q '^===' "$d/out" \
        && ! gone "$d" && grep -qF "logs are kept in $d/home/.claude/brainstorm.$SUFFIX (empty working dir: $d/home/.cache/brainstorm-cwd." "$d/err" \
        && _e="$(sed -n 's/.*(empty working dir: \(.*\))$/\1/p' "$d/err")" && [[ "$_e" == "$d/home/.cache/brainstorm-cwd."* && -d "$_e" ]]; then
        ok "$L run: SIGTERM after all stubs started exits non-zero at once, prints no headers, keeps both dirs and names them"
    else no "$L run: SIGTERM" "rc=$rc t=$((SECONDS - t0)) out=$(cat "$d/out") err=$(cat "$d/err")"; fi
    kill_under "$d/plugin" || :
}
run_suite bash bash
if have_zsh "zsh run suite"; then run_suite "$ZSH" zsh; fi

# ── Resolver ───────────────────────────────────────────────────────────────────
res_out="$(
  set -uo pipefail
  repo="$WORK/rrepo"; mkdir -p "$repo/.claude" "$WORK/rhome" && git init -q "$repo" || exit 1
  export HOME="$WORK/rhome"
  unset BUSDRIVER_REVIEW_CLI
  cd "$repo" || exit 1
  # shellcheck source=/dev/null
  source "$ROOT/scripts/lib/resolve-cli.sh"
  AVAIL="grok codex agy"
  # shellcheck disable=SC2329  # invoked by the sourced resolver
  is_trusted_review_cli_available() { [[ " $AVAIL " == *" $1 "* ]]; }
  r() { printf '%s,' "$(resolve_role_cli brainstorming.prior_art)" "$(resolve_role_cli brainstorming.in_repo)" "$(resolve_role_cli brainstorming.divergent)"; echo; }
  r
  AVAIL=""; r
  AVAIL="grok codex agy"; BUSDRIVER_REVIEW_CLI=codex r
  printf '{"version":1,"defaults":{"primary":"agy"}}\n' > "$repo/.claude/busdriver.json"; r
)"
expected=$'grok,codex,agy,\nnone,none,none,\ncodex,codex,codex,\nagy,agy,agy,'
[[ "$res_out" == "$expected" ]] && ok "resolver: defaults grok/codex/agy; none when missing; env override; concrete defaults.primary wins" \
    || no "resolver" "got: $res_out"

printf '\n%s PASS, %s FAIL\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
