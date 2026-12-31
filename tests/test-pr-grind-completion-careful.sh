#!/usr/bin/env bash
# test-pr-grind-completion-careful.sh
# Every bash fence in skills/pr-grind/references/completion.md runs during an
# unattended merge, so careful-guard must allow each one: an "ask" stops the
# grind at a prompt nobody answers (#1236).
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
_HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
cd "$_HERE/.." || exit 1

# shellcheck disable=SC2034  # read by the sourced harness below
GUARD="hooks/gate-scripts/careful-guard.sh"
DOC="skills/pr-grind/references/completion.md"
pass=0 fail=0
# shellcheck source=tests/lib/careful-guard-harness.sh
# shellcheck disable=SC1091  # the source= path above needs `shellcheck -x`
. "$_HERE/lib/careful-guard-harness.sh" || exit 1

T=$(mktemp -d -t completion-careful.XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir "$T/f" || exit 1
git init -q "$T/repo" || exit 1
# One file per bash fence, named by the line it starts on, its body unindented
# as Markdown unindents it. The document's placeholders are filled with values
# of the shape the dispatcher supplies; an upper-case one this list does not
# know fails the extraction.
# The document is held to a few fence shapes rather than parsed as Markdown: a
# line with three backticks must be a whole fence line indented at most three
# spaces, tagged bash, sh or text (or bare, to close), and an indented fence's
# body may not be indented less than its fence; tildes, control characters and
# byte-order marks may not appear.
# Anything else fails the test, so no block can be skipped unread.
if ! awk -v dir="$T" '
  /~~~/ { print "tildes at line " NR > "/dev/stderr"; bad = 1 }
  /```/ {
    if ($0 !~ /^[ ]?[ ]?[ ]?```[a-z]*[ ]*$/) {
      print "triple backticks outside a whole fence line at line " NR > "/dev/stderr"; bad = 1; next
    }
    info = $0; sub(/^ *```/, "", info); sub(/ +$/, "", info)
    if (open) {
      if (info != "") { print "fence opened inside a fence at line " NR > "/dev/stderr"; bad = 1 }
      if (n != "") close(n)
      open = 0; n = ""; next
    }
    open = 1; ind = match($0, /[^ ]/) - 1
    if (info == "bash" || info == "sh") { n = sprintf("%s/f/%05d", dir, NR + 1); count++; printf "" > n }
    else if (info == "text") texts++
    else { print "untagged or unknown fence at line " NR > "/dev/stderr"; bad = 1 }
    next
  }
  open {
    if (ind > 0 && $0 ~ /[^ ]/ && match($0, /[^ ]/) - 1 < ind) {  # it ends a list item, and the fence with it
      print "line less indented than its fence at line " NR > "/dev/stderr"; bad = 1
    }
    if (n == "") next
    for (k = 0; k < ind && substr($0, 1, 1) == " "; k++) $0 = substr($0, 2)  # as Markdown does
    gsub(/<0[|]1[^<>]*>/, "0")
    gsub(/<(PR_NUMBER|PR)>/, "187")
    gsub(/<owner>/, "o")
    gsub(/<repo>/, "r")
    gsub(/<(WORKTREE_DIR|original-worktree-path)>/, "/tmp/pr-grind-187")
    gsub(/<(REVIEWED_HEAD|full 40-char[^<>]*)>/, "0123456789abcdef0123456789abcdef01234567")
    gsub(/<ADMIN_FLAG_PASSED>/, "0")
    gsub(/<PR_BASE_BRANCH>/, "main")
    if (match($0, /<[A-Z][A-Z0-9_]*>/)) {  # an upper-case identifier is a placeholder, not a file
      print "unfilled placeholder at line " NR ": " substr($0, RSTART, RLENGTH) > "/dev/stderr"
      bad = 1
    }
    print > n
    next
  }
  END {
    if (open) { print "unclosed fence" > "/dev/stderr"; bad = 1 }
    print count + 0 > (dir "/count")
    print texts + 0 > (dir "/texts")
    exit bad
  }
' "$DOC"; then
  echo "FAIL: could not extract the fences from $DOC"
  fail=$((fail + 1))
fi

fences=0 merges=0
: >"$T/calls"
for f in "$T"/f/*; do
  [[ -f "$f" ]] || continue
  fences=$((fences + 1))
  cmd=$(cat "$f" && printf x) || { echo "FAIL: cannot read $f"; fail=$((fail + 1)); continue; }
  cmd=${cmd%x}  # keeps the trailing newline a line continuation needs
  check "fence at line $((10#${f##*/}))" allow "$cmd"
  # The pre-merge gate must read a merge fence through to the missing clean marker: quotes in its
  # comments made the gate see five merges, then an unresolvable cd (#1707).
  if grep -F 'gh pr merge' "$f" >/dev/null; then
    merges=$((merges + 1))
    out=$(jq -Rs --arg cwd "$T/repo" '{tool_name: "Bash", tool_input: {command: .}, cwd: $cwd}' "$f" \
      | bash hooks/gate-scripts/pre-merge-gate.sh) || out="the gate exited non-zero"
    if [[ "$out" != *"pr-grind has not declared this PR clean"* ]]; then
      echo "FAIL: the pre-merge gate refuses the fence at line $((10#${f##*/})) for another reason: ${out:0:300}"
      fail=$((fail + 1))
    fi
  fi
  # Claude Code refuses a Bash call that runs rm on a path it cannot resolve, which stalls the
  # merge just as an "ask" does (CHR-48): a fence removes files only through a script.
  # rm by name or by path (/bin/rm); a quoted mention fails too, which is the safe side.
  # Only whole-line comments are skipped: a # inside a line can be data ("${#a[@]}").
  # Captured, not grep -q: under pipefail an early-exiting reader can SIGPIPE the writer and hide a hit.
  code=$(grep -vE '^[[:space:]]*#' "$f")
  if grep -qE '(^|[;&|({[:space:]])["'"'"']?(/[^[:space:]"'"'"']*/)?rm["'"'"']?([[:space:]]|$)' <<<"$code"; then
    echo "FAIL: fence at line $((10#${f##*/})) runs rm; use scripts/pr-grind-drop-pending.sh"
    fail=$((fail + 1))
  fi
  # shellcheck disable=SC2016  # the literal ${CLAUDE_PLUGIN_ROOT} text is what the fence must carry
  # -p: the child imports no exported function or BASH_ENV that could misread a tracked marker.
  # Each mention is a call that starts its line, so an echo or a commented-out call cannot pass.
  call='^[[:space:]]*/bin/bash -p "[$][{]CLAUDE_PLUGIN_ROOT[}]/scripts/pr-grind-drop-pending[.]sh" "[$][A-Z_]+" [|][|] '
  if grep -F 'pr-grind-drop-pending.sh' <<<"$code" | grep -vE "$call" >/dev/null; then
    echo "FAIL: fence at line $((10#${f##*/})) mentions pr-grind-drop-pending.sh other than as a /bin/bash -p call"
    fail=$((fail + 1))
  fi
  grep -E "$call" "$f" | sed 's/^[[:space:]]*//' >>"$T/calls"
done
# Pinned in document order: the Shipping block, the marker write, then the --no-merge block's
# session-checkout and original-checkout branches. A call dropped, commented out or pointed at
# another checkout changes this list; which branch runs each is tested by running the blocks
# (test-pr-grind-clean-marker.sh, test-needs-shipping.sh).
# shellcheck disable=SC2016  # the literal $-names are what the fences must carry
want_calls=$(printf '/bin/bash -p "${CLAUDE_PLUGIN_ROOT}/scripts/pr-grind-drop-pending.sh" %s\n' \
  '"$R" || CLEAN_FAIL=1' '"$REPO_ROOT" || true' '"$REPO_ROOT" || true' '"$ORIGINAL_REPO_ROOT" || true')
if [[ "$(cat "$T/calls" 2>/dev/null)" != "$want_calls" ]]; then
  echo "FAIL: $DOC calls pr-grind-drop-pending.sh differently from the four pinned calls:"
  cat "$T/calls" 2>/dev/null
  fail=$((fail + 1))
fi
want=$(cat "$T/count" 2>/dev/null) || want=missing
if [[ $fences -eq 0 || "$fences" != "$want" ]]; then
  echo "FAIL: checked $fences fences, the extraction counted $want"
  fail=$((fail + 1))
fi
# The tallies are pinned: the counts above come from one awk run, so a bash
# fence retagged text would drop out of both and still agree. Update these
# when completion.md gains or loses a fence.
texts=$(cat "$T/texts" 2>/dev/null) || texts=missing
if [[ "$want" != 15 || "$texts" != 5 ]]; then
  echo "FAIL: $DOC has $want bash/sh and $texts text fences, expected 15 and 5"
  fail=$((fail + 1))
fi
if [[ "$merges" != 2 ]]; then
  echo "FAIL: $merges fences run the merge, expected 2 (default and auto-admin)"
  fail=$((fail + 1))
fi
# Bytes the line split above does not see or reads differently: any control
# character but the newline (a NUL ends a line for some awks, a carriage return
# ends a Markdown line, a tab shifts indentation) and a byte-order mark.
ctl=$(LC_ALL=C tr -d '\n\040-\176\200-\377' <"$DOC" | wc -c | tr -d ' ') || ctl=error
if [[ "$ctl" != 0 ]]; then
  echo "FAIL: $DOC holds $ctl control bytes, which the extraction does not read"
  fail=$((fail + 1))
fi
bom=$(LC_ALL=C grep -c -- $'\xef\xbb\xbf' "$DOC"); rc=$?
if [[ $rc -ne 1 ]]; then
  echo "FAIL: $DOC holds a byte-order mark (grep rc=$rc, $bom lines)"
  fail=$((fail + 1))
fi

echo
echo "passed=$pass failed=$fail"
[[ $fail -eq 0 ]]
