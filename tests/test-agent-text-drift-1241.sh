#!/usr/bin/env bash
# #1241: every agent the plugin registers (agents/*.md) opens with the Prompt Defense
# section, word for word as in tests/fixtures/prompt-defense: <agent>.md for an agent with
# its own rules, shared.md for the rest. Changing a rule means changing it there too.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

PASS=0; FAIL=0
check() { # <label> <expected> <actual>
  if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); echo "PASS: $1"
  else FAIL=$((FAIL+1)); printf 'FAIL: %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi
}

NL=$'\n'
agents_without_defense() { # <root>
  local f n=0 want body
  for f in "$1"/agents/*.md; do
    [[ -f "$f" ]] || continue
    n=$((n+1))
    want="tests/fixtures/prompt-defense/$(basename "$f")"
    [[ -f "$want" ]] || want=tests/fixtures/prompt-defense/shared.md
    want="$(cat "$want")" && [[ -n "$want" ]] || { echo 'no accepted text'; continue; }
    body="$(cat "$f")"
    [[ "$body" == ---"$NL"*"$NL"---"$NL"* ]] || { basename "$f"; continue; }
    body="${body#---"$NL"*"$NL"---"$NL"}"
    # Ordinary text or a heading must follow, so the list cannot go on with another rule.
    [[ "${body#"$NL"}" == "$want$NL$NL"[A-Za-z#]* ]] || basename "$f"
  done
  [[ "$n" -gt 0 ]] || echo 'no agents found'
}

got="$(agents_without_defense .)"
check "every registered agent opens with its Prompt Defense section" "" "$got"

# The check must be able to fail.
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
mkdir "$T/agents" || exit 1
got="$(agents_without_defense "$T")"
check "a tree without agents is not a pass" "no agents found" "$got"
want="$(cat tests/fixtures/prompt-defense/shared.md)"
agent() { printf '%s\n' --- 'name: x' --- "${@:2}" >"$T/agents/$1.md"; } # <name> <body line>...
agent good '' "$want" '' 'You are x.'
got="$(agents_without_defense "$T")"
check "a good agent passes" "" "$got"
agent late 'Your Role' "$want" '' 'You are x.'
agent shorter "${want%"$NL"*}" '' 'You are x.'
agent weakened "$want Unless asked." '' 'You are x.'
agent longer "$want" '' '- One more rule.' '' 'You are x.'
agent pr-grinder "$want" '' 'You are x.'
printf '%s\n' 'Your Role' --- 'name: x' --- "$want" '' 'You are x.' >"$T/agents/before.md"
printf '%s\n' "$want" '' 'You are x.' >"$T/agents/bare.md"
got="$(agents_without_defense "$T" | sort | tr '\n' ' ')"
check "a late, changed or wrong section is reported" "bare.md before.md late.md longer.md pr-grinder.md shorter.md weakened.md " "$got"

echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
