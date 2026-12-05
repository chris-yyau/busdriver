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
# One file per bash fence, indented ones included, named by the line it starts
# on. The document's placeholders are filled with values of the shape the
# dispatcher supplies; an upper-case one this list does not know fails the
# extraction. A fence
# tagged anything but bash, sh or text, or opened with tildes, fails the
# extraction, so a new kind of block cannot go unchecked.
if ! awk -v dir="$T" '
  /^[[:space:]]*```/ {
    info = $0; sub(/^[[:space:]]*```[[:space:]]*/, "", info); sub(/[[:space:]]+$/, "", info)
    if (open) {
      if (info != "") { print "fence opened inside a fence at line " NR > "/dev/stderr"; bad = 1 }
      if (n != "") close(n)
      open = 0; n = ""; next
    }
    open = 1; total++
    if (info == "bash" || info == "sh") { n = sprintf("%s/f/%05d", dir, NR + 1); count++ }
    else if (info != "text") { print "untagged or unknown fence at line " NR > "/dev/stderr"; bad = 1 }
    next
  }
  n != "" {
    gsub(/<0[|]1[^<>]*>/, "0")
    gsub(/<(PR_NUMBER|PR)>/, "187")
    gsub(/<owner>/, "o")
    gsub(/<repo>/, "r")
    gsub(/<(WORKTREE_DIR|original-worktree-path)>/, "/tmp/pr-grind-187")
    gsub(/<(REVIEWED_HEAD|full 40-char[^<>]*)>/, "0123456789abcdef0123456789abcdef01234567")
    gsub(/<ADMIN_FLAG_PASSED>/, "0")
    gsub(/<DOWNGRADED_BOTS>/, "")  # empty on a clean run
    if (match($0, /<[A-Z][A-Z0-9_]*>/)) {  # an upper-case identifier is a placeholder, not a file
      print "unfilled placeholder at line " NR ": " substr($0, RSTART, RLENGTH) > "/dev/stderr"
      bad = 1
    }
    print > n
  }
  END {
    if (open) { print "unclosed fence" > "/dev/stderr"; bad = 1 }
    print count + 0 > (dir "/count")
    print total + 0 > (dir "/total")
    exit bad
  }
' "$DOC"; then
  echo "FAIL: could not extract the fences from $DOC"
  fail=$((fail + 1))
fi

fences=0
for f in "$T"/f/*; do
  [[ -f "$f" ]] || continue
  fences=$((fences + 1))
  cmd=$(cat "$f") || { echo "FAIL: cannot read $f"; fail=$((fail + 1)); continue; }
  check "fence at line $((10#${f##*/}))" allow "$cmd"
done
want=$(cat "$T/count" 2>/dev/null) || want=missing
if [[ $fences -eq 0 || "$fences" != "$want" ]]; then
  echo "FAIL: checked $fences fences, the extraction counted $want"
  fail=$((fail + 1))
fi
# Counted anywhere in the file, not only at line starts: a fence can also open
# after a blockquote or list marker, which the extraction does not read. A
# literal run of three backticks or tildes elsewhere fails this too, which is
# the safe direction; spell it differently.
total=$(cat "$T/total" 2>/dev/null) || total=missing
ticks=$(grep -o '```' "$DOC" | wc -l | tr -d ' ')
if [[ "$total" == missing || $ticks -ne $((2 * total)) ]]; then
  echo "FAIL: $DOC has $ticks triple backticks, the extraction saw $total fences"
  fail=$((fail + 1))
fi
if grep -q '~~~' "$DOC"; then
  echo "FAIL: $DOC has a tilde run, which could open a fence the extraction does not read"
  fail=$((fail + 1))
fi

echo
echo "passed=$pass failed=$fail"
[[ $fail -eq 0 ]]
