#!/usr/bin/env bash
# Test: the always-on shell gates start no interpreter whose answer is already known (#1314),
# and the text checks that skip one still recognise a JSON-escaped tool name.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
GATES="$ROOT/hooks/gate-scripts"
T="$(mktemp -d)" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064
PASS=0; FAIL=0
eq() { if [[ "$2" == "$3" ]]; then PASS=$((PASS + 1)); echo "  ok   $1"; else FAIL=$((FAIL + 1)); echo "  FAIL $1: got '$2', want '$3'"; fi; }

mkdir -p "$T/shim" "$T/home" "$T/repo/docs/plans"
shim() { printf '#!/bin/bash\necho %s >> "%s"\nexec "%s" "$@"\n' "$1" "$T/log" "$2" > "$T/shim/$1"; }
# The interpreter itself: a version manager's python3 shim runs its own sed and grep.
shim python3 "$(python3 -I -c 'import sys; print(sys.executable)')"
shim sed "$(command -v sed)"
shim grep "$(command -v grep)"
chmod +x "$T/shim/"*
git -C "$T/repo" init -q

payload() { # <event> <tool, as JSON text> <tool_input JSON>
    printf '{"hook_event_name":"%s","session_id":"s","tool_use_id":"u","cwd":"%s","tool_name":"%s","tool_input":%s}' \
        "$1" "$T/repo" "$2" "$3"
}
gate() { # <gate dir> <gate>   < payload
    : > "$T/log"
    (cd "$T/repo" && env -i PATH="$T/shim:$PATH" HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null \
        GIT_CONFIG_SYSTEM=/dev/null bash "$1/$2") 2> "$T/err"
}
starts() { sort "$T/log" | uniq -c | awk '{printf "%s%s=%s", s, $2, $1; s=" "}'; }
tokens() { find "$T/repo/.git/busdriver" -type f 2>/dev/null | wc -l | tr -d ' '; }
snaps() { find "$T/home/.claude/busdriver/design-effect.d" -name '*.json' 2>/dev/null | wc -l | tr -d ' '; }

echo "-- starts for an ordinary command"
LS="$(payload PreToolUse Bash '{"command":"ls -la"}')"
while read -r g want; do
    printf '%s' "$LS" | gate "$GATES" "$g" > /dev/null
    eq "$g" "exit ${PIPESTATUS[1]}, $(starts)" "exit 0, $want"
done <<'EOF'
careful-guard.sh 
check-design-document.sh python3=1
pre-implementation-gate.sh python3=1
ref-ff-gate.sh 
EOF
while IFS='|' read -r tool input; do
    payload PreToolUse "$tool" "$input" | gate "$GATES" pre-implementation-gate.sh > "$T/out"
    eq "pre-implementation-gate.sh: $tool $input" "exit ${PIPESTATUS[1]}, $(starts)|$(cat "$T/out")" "exit 0, python3=1|"
done <<'EOF'
Write|{"file_path":"src/a.js","content":"x"}
Edit|{"file_path":"src/a.js","old_string":"x","new_string":"y"}
Bash|{"command":"echo Edit"}
EOF

echo "-- starts after an ordinary call"
BYPASS=post-merge-confirm-bypass.sh
CLAIM=.claude/.merge-bypass-pending.local
while IFS='|' read -r g tool input want; do
    payload PostToolUse "$tool" "$input" | gate "$GATES" "$g" > /dev/null
    eq "$g: $tool $input" "exit ${PIPESTATUS[1]}, $(starts)" "exit 0, $want"
done <<'EOF'
check-design-document.sh|Bash|{"command":"ls -la"}|python3=1
check-design-document.sh|Edit|{"file_path":"src/a.js","old_string":"x","new_string":"y"}|
post-merge-confirm-bypass.sh|Bash|{"command":"ls -la"}|
post-merge-confirm-bypass.sh|Bash|{"command":"echo 'a b'"}|sed=1
EOF
eq "...and no state directory is left behind" "$(ls -d "$T/repo/.claude" 2>/dev/null)" ""

echo "-- every spelling of a merge still reaches the parser"
while IFS= read -r c; do
    payload PostToolUse Bash "{\"command\":\"$c\"}" | gate "$GATES" "$BYPASS" > /dev/null
    eq "$c" "$(grep -c python3 "$T/log")" 1
done <<'EOF'
gh pr merge 5
GH pr merge 5
gh pr m''erge 5
gh pr m\\erge 5
gh pr \u006derge 5
gh pr $'\\x6derge' 5
EOF

echo "-- a stale claim is still cleaned up, wherever the hook itself runs"
cleaned() { # <label> <repo> <payload>
    mkdir -p "$2/.claude"
    echo merge_pr=5 > "$2/$CLAIM"
    touch -t 202001010000 "$2/$CLAIM"
    printf '%s' "$3" | (cd "$T/home" && bash "$GATES/$BYPASS")
    eq "$1" "$(ls "$2/$CLAIM" 2>/dev/null)" ""
    rm -rf "$2/.claude"
}
mkdir -p "$T/repo/sub"
ln -s "$T/repo/sub" "$T/link"
LS=',"tool_name":"Bash","tool_input":{"command":"ls"}}'
cleaned "from the repository" "$T/repo" "{\"cwd\":\"$T/repo\"$LS"
cleaned "from a subdirectory" "$T/repo" "{\"cwd\": \"$T/repo/sub\"$LS"
cleaned "from a link into it" "$T/repo" "{\"cwd\":\"$T/link\"$LS"
cleaned "beside another field named cwd" "$T/repo" \
    "{\"tool_input\":{\"cwd\":\"/tmp\",\"command\":\"ls\"},\"cwd\" : \"$T/repo\",\"tool_name\":\"Bash\"}"

echo "-- every spelling of a design doc still arms its review"
while IFS= read -r p; do
    rm -rf "$T/repo/.git/busdriver"
    payload PostToolUse Write "{\"file_path\":\"$T/repo/$p\",\"content\":\"x\"}" | gate "$GATES" check-design-document.sh > /dev/null
    eq "$p" "$(tokens)" 1
done <<'EOF'
docs/plans/a.md
PLAN.MD
docs/plans/a\u002emd
docs/plans/a.\u006dd
EOF
rm -rf "$T/repo/.git/busdriver"

echo "-- a match early in a long command is not lost to the writer's SIGPIPE"
TAIL="$(printf 'echo y\\n%.0s' {1..14000})"
payload PreToolUse Bash "{\"command\":\"git push --force origin x\\n$TAIL\"}" | gate "$GATES" careful-guard.sh > "$T/out"
eq "force-push, then 98 KB" "$(grep -c '"ask"' "$T/out")" 1
payload PreToolUse Bash "{\"command\":\"DROP TABLE x\\n$TAIL\"}" | gate "$GATES" careful-guard.sh > "$T/out"
eq "DROP TABLE, then 98 KB" "$(grep -c '"ask"' "$T/out")" 1

echo "-- an escaped tool name is still recognised"
rm -rf "$T/home/.claude"
payload PreToolUse '\u0042ash' '{"command":"ls"}' | gate "$GATES" check-design-document.sh > /dev/null
eq "Bash: the snapshot is taken" "$(snaps)" 1
eq "nothing is pending yet" "$(tokens)" 0
payload PreToolUse '\u0057rite' '{"file_path":"docs/plans/a.md","content":"x"}' | gate "$GATES" pre-implementation-gate.sh > /dev/null
eq "Write of a design doc: the review is armed" "$(tokens)" 1
rm -rf "$T/repo/.git/busdriver"
payload PreToolUse Edit '{"file_path":"docs/plans/a.md","old_string":"x","new_string":"y"}' | gate "$GATES" pre-implementation-gate.sh > /dev/null
eq "Edit of a design doc: the review is armed" "$(tokens)" 1
rm -rf "$T/repo/.git/busdriver"

echo "-- the effect check dies before it reads the payload"
cp -R "$GATES" "$T/gates"
echo 'raise SystemExit(4)' > "$T/gates/lib/design_effect.py"
REDIR='{"command":"echo x > docs/plans/b.md"}'
OUT="$(payload PreToolUse Bash "$REDIR" | gate "$T/gates" check-design-document.sh)"; rc=$?
eq "before the call: silent, exit 0, nothing armed" "$rc|$OUT|$(tokens)" "0||0"
eq "...and it warns" "$(grep -c 'rc=4' "$T/err")" 1
REDIR='{"command":"echo PreToolUse > docs/plans/b.md"}'
payload PostToolUse Bash "$REDIR" | gate "$T/gates" check-design-document.sh > /dev/null
eq "after the call: the redirect parser still arms" "$(tokens)" 1
printf '{"tool_name":"Bash",' | gate "$GATES" check-design-document.sh > /dev/null
eq "a payload that does not parse is named" "$(grep -c 'effect check failed' "$T/err")" 1
printf '["Bash"]' | gate "$GATES" check-design-document.sh > /dev/null
eq "...and so is one that is not an object, without a traceback" \
    "$(grep -c 'unparseable hook payload' "$T/err")|$(grep -c Traceback "$T/err")" "1|0"

echo "-- the redirect parser starts only for a command that can name a document to write"
# No snapshot was taken, so only the parser can arm here; the output names a document.
while IFS='|' read -r want c; do
    rm -rf "$T/repo/.git/busdriver"
    payload PostToolUse Bash "{\"command\":\"$c\"},\"tool_response\":{\"stdout\":\"docs/plans/a.md\"}" \
        | gate "$GATES" check-design-document.sh > /dev/null
    n="$(grep -c python3 "$T/log")"
    eq "$c" "$([[ "$n" -eq 1 ]] && echo skipped || echo ran) $(tokens)" "$want"
done <<'EOF'
skipped 0|ls docs/plans
skipped 0|cat docs/plans/a.md
skipped 0|ls 2>/dev/null
skipped 0|cp a.txt b.txt
ran 0|cat docs/plans/a.md 2>/dev/null
ran 1|echo x > docs/plans/b.md
ran 1|echo x >>docs/plans/b.md
ran 1|echo x >'docs/plans/b.md'
ran 1|echo x >\nPLAN.MD
ran 1|echo x \u003e docs/plans/b\u002emd
ran 1|tee docs/plans/b.md
ran 1|tee\t-a docs/plans/b.md
ran 1|cp a.txt docs/plans/b.md
ran 1|/bin/cp a.txt\ndocs/plans/b.md
ran 1|mv\na.txt docs/plans/b.md
EOF
rm -rf "$T/repo/.git/busdriver"

echo "-- the effect check runs from python's cache, and without it when the cache is bad"
effect_arms() { # <label> <gate dir>: a doc that a call wrote is armed, and nothing warns
    rm -rf "$T/home/.claude" "$T/repo/.git/busdriver" "$T/repo/docs/plans/c.md"
    payload PreToolUse Bash '{"command":"./gen"}' | gate "$2" check-design-document.sh > /dev/null
    local pre; pre="$(cat "$T/err")"
    echo x > "$T/repo/docs/plans/c.md"
    payload PostToolUse Bash '{"command":"./gen"}' | gate "$2" check-design-document.sh > /dev/null
    eq "$1" "$(tokens)|$pre$(grep -v '^Design document' "$T/err")" "1|"
    rm -rf "$T/home/.claude" "$T/repo/.git/busdriver" "$T/repo/docs/plans/c.md"
}
git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
cp -R "$GATES" "$T/cached"
rm -rf "$T/cached/lib/__pycache__"
effect_arms "no cache yet" "$T/cached"
PYC="$(find "$T/cached/lib/__pycache__" -name 'design_effect.*.pyc' 2>/dev/null)"
# Apple's python3 never writes bytecode, so there is nothing to look for with it.
if [[ -z "$PYC" ]] && python3 -I -c 'import sys; sys.exit(not (sys.dont_write_bytecode or sys.pycache_prefix))'; then
    echo "  skip python writes no cache beside the source"
else
    eq "the first call leaves one cache" "$(grep -c . <<< "$PYC")" 1
    effect_arms "from the cache" "$T/cached"
    for body in '' 'not code'; do
        python3 -I -c 'import sys
h = open(sys.argv[1], "rb").read(16)
open(sys.argv[1], "wb").write(h + sys.argv[2].encode())' "$PYC" "$body"
        eq "fixture: the cache now ends in '$body'" "$?|$(wc -c < "$PYC" | tr -d ' ')" "0|$((16 + ${#body}))"
        effect_arms "a sound header, then '$body'" "$T/cached"
    done
    rm -f "$PYC"
    effect_arms "written again" "$T/cached"
    echo 'raise SystemExit(4)' >> "$T/cached/lib/design_effect.py"
    payload PreToolUse Bash '{"command":"ls"}' | gate "$T/cached" check-design-document.sh > /dev/null
    eq "an edited source is not answered from the old cache" "$(grep -c 'rc=4' "$T/err")" 1
fi

echo "-- the shell helpers are loaded only for a payload that can name a document"
cp -R "$GATES" "$T/nohelp"
rm "$T/nohelp/lib/resolve-repo-dir.sh"
effect_arms "without them, the effect check still arms" "$T/nohelp"
payload PostToolUse Write '{"file_path":"src/a.js","content":"x"}' | gate "$T/nohelp" check-design-document.sh > /dev/null
eq "...a Write of a script needs none" "$(cat "$T/err")" ""
payload PostToolUse Write '{"file_path":"docs/plans/a.md","content":"x"}' | gate "$T/nohelp" check-design-document.sh > /dev/null
eq "...and a Write of a document warns" "$(grep -c 'marker helpers unavailable' "$T/err")" 1
payload PostToolUse Write "{\"file_path\":\"$T/repo/docs/plans/a.md\",\"content\":\"x\"}" \
    | (cd "$GATES" && bash check-design-document.sh > /dev/null)
eq "started by its bare name, the gate finds its library" "$(tokens)" 1
rm -rf "$T/repo/.git/busdriver"

echo "-- git starts of the effect check"
shim git "$(command -v git)"
chmod +x "$T/shim/git"
for r in "$T/repo" "$T/r2"; do
    git init -q "$r"
    git -C "$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
done
rm -rf "$T/home/.claude"
git init -q "$T/unborn"
git init -q "$T/named"
touch "$T/named/HEAD^{commit}"
effect() { # <event> <command, as JSON text> <want>
    payload "$1" Bash "{\"command\":\"$2\"}" | gate "$GATES" check-design-document.sh > /dev/null
    eq "$1: $2" "exit ${PIPESTATUS[1]}, $(starts)" "exit 0, $3"
}
effect PreToolUse "ls" "git=3 python3=1"
effect PostToolUse "ls" "git=2 python3=1"
# The directory moved into adds its own three and the filter-config check.
effect PreToolUse "cd '$T/r2' && ls" "git=7 python3=1"
# No commit yet: only HEAD is looked up again. No repository: nothing is.
while read -r d want; do
    payload PreToolUse Bash '{"command":"ls"}' | command sed "s|$T/repo|$T/$d|" | gate "$GATES" check-design-document.sh > /dev/null
    eq "PreToolUse: ls in $d" "$(starts)" "$want python3=1"
done <<'EOF'
unborn git=4
named git=4
home git=1
EOF

echo "-- every spelling of cd still adds the directory it moves to"
while IFS= read -r c; do
    rm -rf "$T/home/.claude"
    payload PreToolUse Bash "{\"command\":\"$c '$T/r2' && ls\"}" | gate "$GATES" check-design-document.sh > /dev/null
    eq "$c" "$(cat "$T/home/.claude/busdriver/design-effect.d/"*.json | jq -r '.roots[-1].root')" "$T/r2"
done <<'EOF'
cd
builtin cd
'cd'
c''d
c\\d
c\\\nd
\u0063d
EOF

echo "RESULT: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 && "$PASS" -gt 0 ]]
