#!/usr/bin/env bash
# tests/test-validate-text-refs.sh — scripts/ci/validate-text-refs.js (#1241)
# Backticks in the single-quoted fixture lines are literal Markdown, not substitutions.
# shellcheck disable=SC2016,SC1091
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LINT="$ROOT/scripts/ci/validate-text-refs.js"
PASS=0; FAIL=0
TMP="$(mktemp -d)" && [[ -d "$TMP" ]] || { echo "FAIL: mktemp -d"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

ok()  { PASS=$((PASS + 1)); echo "  PASS  $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }

# fixture: a minimal repo with one skill, one agent, one command and a script
mk() {
  rm -rf "$TMP/r"; mkdir -p "$TMP/r/skills/demo/scripts" "$TMP/r/agents" "$TMP/r/commands" "$TMP/r/scripts" "$TMP/r/skills/demo/tests"
  printf '# demo\n' > "$TMP/r/skills/demo/SKILL.md"
  printf '#!/bin/sh\n' > "$TMP/r/skills/demo/scripts/local.sh"
  printf '#!/bin/sh\n' > "$TMP/r/scripts/tool.sh"
  printf '# agent\n' > "$TMP/r/agents/helper.md"
  printf '# cmd\n' > "$TMP/r/commands/go.md"
}
# A failure must be the lint's own report, never a crash.
diagnosed() { [[ "$rc" -eq 0 ]] || printf '%s' "$out" | grep -qE '^ERROR: (dead reference |.* is nested too deeply to check$)'; }
# expect <name> <exit> <line to append to skills/demo/SKILL.md> [stderr substring]
expect() {
  mk; printf '%s\n' "$3" >> "$TMP/r/skills/demo/SKILL.md"
  out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
  if [[ "$rc" -eq "$2" ]] && diagnosed && { [[ -z "${4:-}" ]] || printf '%s' "$out" | grep -qF "$4"; }; then ok "$1"; else bad "$1 (rc=$rc: $out)"; fi
}

expect "repo-root path exists"            0 'Run `scripts/tool.sh` first.'
expect "dead repo-root path"              1 'Run `scripts/gone.sh` first.' 'skills/demo/SKILL.md:2 scripts/gone.sh'
expect "skill-relative path exists"       0 'Run `scripts/local.sh`.'
expect "path/to placeholder is skipped"   0 'Write `tests/path/to/test.py`.'
expect "unbackticked path is out of scope" 0 'See scripts/gone.sh for details.'
expect "path with a space is out of scope" 0 'Run `scripts/gone.sh --flag`.'
expect "skill name resolves"              0 'Invoke busdriver:demo.'
expect "agent name resolves"              0 'Dispatch busdriver:helper.'
expect "command name resolves"            0 'Run busdriver:go.'
expect "unknown name"                     1 'Invoke busdriver:missing.' 'busdriver:missing'
# Markdown is parsed (CommonMark), not matched line by line.
expect "a wrapped span does not hide the next one" 1 $'`first line\nsecond line` then `scripts/gone.sh`' 'SKILL.md:2-3 scripts/gone.sh'
expect "an escaped backslash leaves the span open" 1 'Run \\`scripts/gone.sh`.' 'scripts/gone.sh'
expect "a name in a balanced link destination"    0 '[issue](https://example.org/a(b)?q=busdriver:missing)'
expect "a name in a link label is checked"        1 '[busdriver:missing](https://example.org/)' 'busdriver:missing'
expect "a name in a reference definition"         0 '[issue]: https://example.org/?q=busdriver:missing'
expect "a name in a fenced block is checked"      1 $'```\nbusdriver:missing\n```' 'SKILL.md:3 busdriver:missing'
expect "a paragraph reports its line range"      1 $'Run this\nthen `scripts/gone.sh`.' 'SKILL.md:2-3 scripts/gone.sh'
expect "names split by emphasis are joined"       1 'Invoke busdriver:**missing**.' 'busdriver:missing'
# Raw HTML is plain text: an agent reads the source.
expect "a name in an HTML comment is checked"      1 '<!-- Invoke busdriver:retired. -->' 'busdriver:retired'
expect "a name in an HTML attribute is checked"    1 '<a href="https://example.org/?q=busdriver:missing">issue</a>' 'busdriver:missing'
expect "a path inside HTML tags is checked"        1 $'<CRITICAL>\nRun `scripts/gone.sh`.\n</CRITICAL>' 'SKILL.md:2-4 scripts/gone.sh'
expect "a tag ends a name"                         0 'Run busdriver:go<br>Next step.'
expect "a tag does not hide the next name"         1 'Next<br>busdriver:missing' 'busdriver:missing'
expect "strikethrough is not CommonMark"           0 'Invoke busdriver:~~missing~~.'
expect "a code span in a table row is checked"     1 $'| a | b |\n|---|---|\n| x | `scripts/gone.sh` |' 'scripts/gone.sh'
expect "a code span is checked on its own"         0 '`busdriver:go`s and more'
expect "an image description is its own text"   0 'Run busdriver:go![diagram](diagram.png)'
expect "a name in an image description is checked" 1 'Use![busdriver:missing](diagram.png)' 'busdriver:missing'
expect "path/to/ is a placeholder only as segments" 1 'See `docs/fastpath/to/missing.md`.' 'docs/fastpath/to/missing.md'
expect "a path must match the on-disk case"      1 'See `skills/demo/skill.md`.' 'skills/demo/skill.md'
expect "deep nesting is still read"                1 "$(printf '>%.0s' {1..40}) busdriver:missing" 'busdriver:missing'
DEEP="$(printf '%200000s' '' | tr ' ' '>')"
expect "a file past the stack is reported"        1 "$DEEP busdriver:missing" 'nested too deeply to check'
expect "a dotted name is read whole"               1 'Run busdriver:go.docs now.' 'busdriver:go.docs'
expect "a trailing dot ends a name"                0 'Run busdriver:go.'
expect "trailing dots all end a name"              0 'Run busdriver:go...'
expect "a doubled dot is part of the name"         1 'Run busdriver:go..docs now.' 'busdriver:go..docs'
expect "an ellipsis does not hide a name"          1 'Next...busdriver:missing' 'busdriver:missing'
mk; printf '# c\n' > "$TMP/r/commands/build.docs.md"; printf 'Run busdriver:build.docs.\n' >> "$TMP/r/skills/demo/SKILL.md"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "a registered dotted name resolves"; else bad "a registered dotted name resolves"; fi
mk; printf '# c\n' > "$TMP/r/commands/café.md"; printf 'Run busdriver:café.\n' >> "$TMP/r/skills/demo/SKILL.md"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "a non-ASCII name resolves"; else bad "a non-ASCII name resolves"; fi
# Registration and matching share one alphabet: every name a file can register is
# read whole, trailing dot and all, in prose and in a code span.
for n in go-2 a_b x.y.z café cafe$'\xcc\x81' 漢字 n٣ v1.2; do
  mk; printf '# c\n' > "$TMP/r/commands/$n.md"; printf 'Run busdriver:%s. Or `busdriver:%s`.\n' "$n" "$n" >> "$TMP/r/skills/demo/SKILL.md"
  if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "registered name $n resolves"; else bad "registered name $n resolves"; fi
  mk; printf 'Run busdriver:%s.\n' "$n" >> "$TMP/r/skills/demo/SKILL.md"
  out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
  if [[ "$rc" -eq 1 ]] && printf '%s' "$out" | grep -qF "busdriver:$n"; then ok "unregistered name $n is reported whole"; else bad "unregistered name $n is reported whole ($out)"; fi
done
expect "a link label is its own run of text"      0 '**busdriver:go**[docs](https://example.org/)'
expect "a link label does not hide the next name" 1 '[docs](https://example.org/)busdriver:missing' 'busdriver:missing'
expect "a non-ASCII name is read whole"            1 'Run busdriver:goé now.' 'busdriver:goé'
expect "a placeholder never excuses a .. segment" 1 'See `docs/path/to/../missing.md`.' 'docs/path/to/../missing.md'
expect "prose does not hide a name in a code span" 1 'Use`busdriver:missing`' 'busdriver:missing'
expect "a wrapped HTML comment hides nothing after" 1 $'Text <!-- one\ntwo --> busdriver:missing' 'SKILL.md:2-3 busdriver:missing'

mk; printf 'Run `scripts/gone.sh`.\n' > "$TMP/r/skills/demo/tests/case.md"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "tests/ dirs are skipped"; else bad "tests/ dirs are skipped"; fi

mk; mkdir -p "$TMP/r/skills/tests"; printf '# t\nRun `scripts/gone.sh`.\n' > "$TMP/r/skills/tests/SKILL.md"
out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
if [[ "$rc" -eq 1 ]] && printf '%s' "$out" | grep -qF 'ERROR: dead reference skills/tests/SKILL.md:2 scripts/gone.sh'; then ok "a skill named tests is scanned"; else bad "a skill named tests is scanned ($out)"; fi
mk; mkdir -p "$TMP/r/skills/tests"; printf '# t\n' > "$TMP/r/skills/tests/SKILL.md"; printf 'Invoke busdriver:tests.\n' >> "$TMP/r/skills/demo/SKILL.md"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "a skill named tests is registered"; else bad "a skill named tests is registered"; fi
for d in agents/fixtures agents/tests commands/fixtures skills/demo/fixtures skills/demo/sub/tests; do
  mk; mkdir -p "$TMP/r/$d"; printf 'Run `scripts/gone.sh`.\n' > "$TMP/r/$d/case.md"
  if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "$d is not entered"; else bad "$d is not entered"; fi
done

mk; mkdir -p "$TMP/r/skills/demo/tests/locked" && chmod 000 "$TMP/r/skills/demo/tests/locked"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "tests/ dirs are not entered"; else bad "tests/ dirs are not entered"; fi
chmod 755 "$TMP/r/skills/demo/tests/locked"

mk; printf 'Run `scripts/local.sh`.\n' >> "$TMP/r/skills/demo/SKILL.md"
if ! chmod 000 "$TMP/r/scripts"; then bad "an unreadable spot falls through (chmod failed)"
elif [[ -x "$TMP/r/scripts" ]]; then echo "  SKIP  an unreadable spot falls through (permissions not enforced for this user)"
elif node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "an unreadable spot falls through to the next"; else bad "an unreadable spot falls through to the next"; fi
chmod 755 "$TMP/r/scripts"
mk; mkdir -p "$TMP/r/.claude"; printf 'Run `scripts/gone.sh`.\n' > "$TMP/r/.claude/CLAUDE.md"
if ! chmod 000 "$TMP/r/.claude"; then bad "an unreadable input is an error (chmod failed)"
elif [[ -x "$TMP/r/.claude" ]]; then echo "  SKIP  an unreadable input is an error (permissions not enforced for this user)"
elif ! node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "an unreadable input is an error"; else bad "an unreadable input is an error"; fi
chmod 755 "$TMP/r/.claude"

mk; printf 'Run `scripts/gone.sh`.\n' > "$TMP/outside.md"; ln -s "$TMP/outside.md" "$TMP/r/agents/linked.md"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "symlinked Markdown is not read"; else bad "symlinked Markdown is not read"; fi

# expect_tree <name> <exit> <setup run in the fixture>: what may satisfy `scripts/x.sh` in SKILL.md
expect_tree() {
  mk; printf 'Run `scripts/x.sh`.\n' > "$TMP/r/skills/demo/SKILL.md"
  if ! ( cd "$TMP/r" && eval "$3" ); then bad "$1 (fixture setup failed)"; return; fi
  out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
  if [[ "$rc" -eq "$2" ]] && diagnosed; then ok "$1"; else bad "$1 (rc=$rc: $out)"; fi
}
expect_tree "a directory is not a file"          1 'mkdir -p scripts/x.sh'
expect_tree "a symlinked file is not a file"     1 'printf x > ../x.sh && ln -s ../../x.sh scripts/x.sh && [ -f scripts/x.sh ]'
expect_tree "a file under a symlinked dir is not a file" 1 'mkdir -p ../real && printf x > ../real/x.sh && rm -rf skills/demo/scripts && ln -s ../../../real skills/demo/scripts'
expect_tree "Markdown behind a symlinked scan root is not read" 0 'printf x > scripts/x.sh && mkdir -p ../ext && printf "Run \`scripts/gone.sh\`.\n" > ../ext/a.md && rm -rf agents && ln -s ../ext agents'
expect_tree "a .. segment never resolves" 1 'mkdir -p docs && printf x > scripts/x.sh && printf "See \`scripts/missing/../x.sh\`.\n" >> skills/demo/SKILL.md'
expect_tree "a double-backtick span is one span" 0 'printf x > scripts/x.sh && printf "Example: \`\`see \`scripts/gone.sh\` here\`\`.\n" >> skills/demo/SKILL.md'
expect_tree "a double-backtick span holding a path is checked" 1 'printf x > scripts/x.sh && printf "Run \`\`scripts/gone.sh\`\`.\n" >> skills/demo/SKILL.md'
expect_tree "a mistyped name is not read as its valid prefix" 1 'printf x > scripts/x.sh && printf "Invoke busdriver:demo_old.\n" >> skills/demo/SKILL.md'
expect_tree "an escaped backtick does not open a span" 1 'printf x > scripts/x.sh && printf "Type \\\\\` before \`scripts/gone.sh\`.\n" >> skills/demo/SKILL.md && grep -qF "\\\`" skills/demo/SKILL.md'
expect_tree "a name in a link destination is out of scope" 0 'printf x > scripts/x.sh && printf "[issue](https://example.org/?q=busdriver:missing)\n" >> skills/demo/SKILL.md'
expect_tree "a symlink loop is not a file" 0 'mkdir -p skills/demo/sub/scripts && printf x > skills/demo/sub/scripts/x.sh && mv skills/demo/SKILL.md skills/demo/sub/x.md && printf "# demo\n" > skills/demo/SKILL.md && rm -rf scripts && ln -s scripts scripts'
expect_tree "runtime state is out of scope" 0 'printf x > scripts/x.sh && printf "See \`docs/reviews/.continue.lock\`.\n" >> skills/demo/SKILL.md'
expect_tree "a config extension is checked" 1 'printf x > scripts/x.sh && printf "See \`docs/config.yaml\`.\n" >> skills/demo/SKILL.md'
expect_tree "a path climbing out of the checkout" 1 'printf x > ../x.md && printf "See \`docs/../../x.md\`.\n" >> skills/demo/SKILL.md && printf x > scripts/x.sh'
expect_tree "a symlinked dir inside a skill is not walked" 0 'printf x > scripts/x.sh && mkdir -p ../ext2 && printf "Run \`scripts/gone.sh\`.\n" > ../ext2/a.md && ln -s ../../../ext2 skills/demo/linked'

# Lookup: a reference in skills/demo/sub/x.md resolves at the repo root, beside the
# skill, or beside the Markdown file; any nonempty subset passes, the empty one fails.
SPOTS=(scripts/x.sh skills/demo/scripts/x.sh skills/demo/sub/scripts/x.sh)
for mask in 0 1 2 3 4 5 6 7; do
  mk; mkdir -p "$TMP/r/skills/demo/sub/scripts"; printf 'Run `scripts/x.sh`.\n' > "$TMP/r/skills/demo/sub/x.md"
  for i in 0 1 2; do
    if (( mask & (1 << i) )); then printf x > "$TMP/r/${SPOTS[$i]}"; fi
  done
  node "$LINT" "$TMP/r" >/dev/null 2>&1; rc=$?
  want=0; if (( mask == 0 )); then want=1; fi
  if [[ "$rc" -eq "$want" ]]; then ok "lookup subset $mask"; else bad "lookup subset $mask (rc=$rc)"; fi
done

mk; mkdir -p "$TMP/r/agents/ghost.md"; printf 'Dispatch busdriver:ghost.\n' >> "$TMP/r/skills/demo/SKILL.md"
if ! node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "a directory named like an agent registers no name"; else bad "a directory named like an agent registers no name"; fi

mk; mkdir -p "$TMP/locked-claude"; ln -s "$TMP/locked-claude" "$TMP/r/.claude"
if ! chmod 000 "$TMP/locked-claude"; then bad "a symlinked unreadable .claude is skipped (chmod failed)"
elif [[ -x "$TMP/locked-claude" ]]; then echo "  SKIP  a symlinked unreadable .claude is skipped (permissions not enforced for this user)"
elif node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "a symlinked unreadable .claude is skipped"; else bad "a symlinked unreadable .claude is skipped"; fi
chmod 755 "$TMP/locked-claude"
LONG="$(printf '%300s' '' | tr ' ' 'a')"
expect "an over-long name is a dead reference"     1 "Run \`scripts/$LONG.sh\`." "scripts/$LONG.sh"

mk; mkdir -p "$TMP/real-claude"; printf 'Run `scripts/gone.sh`.\n' > "$TMP/real-claude/CLAUDE.md"; ln -s "$TMP/real-claude" "$TMP/r/.claude"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "CLAUDE.md through a symlinked .claude is not read"; else bad "CLAUDE.md through a symlinked .claude is not read"; fi

mk; mkdir -p "$TMP/r/.claude"; printf 'Run `scripts/gone.sh`.\n' > "$TMP/r/.claude/CLAUDE.md"
out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
if [[ "$rc" -eq 1 ]] && printf '%s' "$out" | grep -qF 'ERROR: dead reference .claude/CLAUDE.md:1 scripts/gone.sh'; then ok ".claude/CLAUDE.md is checked"; else bad ".claude/CLAUDE.md is checked ($out)"; fi

expect "a path with + or @ is checked"            1 'See `docs/C++@v2.md`.' 'docs/C++@v2.md'
expect "a glob is out of scope"                    0 'See `docs/*.md`.'
expect "an extended glob is out of scope"          0 'See `docs/@(guide).md` and `docs/!(x).md`.'
expect "a shell operator is out of scope"          0 'Run `scripts/build.sh&&scripts/test.sh` or `scripts/a.sh;scripts/b.sh`.'
mk; mkdir -p "$TMP/r/docs"; printf x > "$TMP/r/docs/C++@v2.md"; printf 'See `docs/C++@v2.md`.\n' >> "$TMP/r/skills/demo/SKILL.md"
if node "$LINT" "$TMP/r" >/dev/null 2>&1; then ok "an existing path with + or @ resolves"; else bad "an existing path with + or @ resolves"; fi
expect "a variable is out of scope"                0 'See `docs/$X.md`.'
expect "a non-ASCII path is checked"              1 'See `commands/café.md`.' 'commands/café.md'
mkdir -p "$TMP/empty/skills"
for root in "$TMP/nope" "$TMP/r/scripts/tool.sh" "$TMP/r/agents" "$TMP/empty"; do
  mk; out="$(node "$LINT" "$root" 2>&1)"; rc=$?
  if [[ "$rc" -eq 1 ]] && printf '%s' "$out" | grep -q '^ERROR: '; then ok "a root that is not a repository fails ($root)"; else bad "a root that is not a repository fails ($root: rc=$rc $out)"; fi
done
mk; printf 'Run `scripts/gone.sh`.\n' > "$TMP/r/agents/a"$'\n'"::warning::b.md"
out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
if [[ "$rc" -eq 1 ]] && ! printf '%s\n' "$out" | grep -qv '^ERROR: ' && ! printf '%s' "$out" | grep -qF '::'; then ok "a newline in a file name stays on one line"; else bad "a newline in a file name stays on one line ($out)"; fi
mk; printf 'Run `scripts/gone.sh`.\n' > "$TMP/r/agents/x##[warning]y.md"
out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
if [[ "$rc" -eq 1 ]] && ! printf '%s' "$out" | grep -qF '##['; then ok "a ##[ in a file name is escaped"; else bad "a ##[ in a file name is escaped ($out)"; fi
mk; f="$TMP/r/agents/a"$'\n'"::warning::b.md"; printf '# a\n' > "$f"
if ! chmod 000 "$f"; then bad "an unreadable input's name is escaped (chmod failed)"
elif [[ -r "$f" ]]; then echo "  SKIP  an unreadable input's name is escaped (permissions not enforced for this user)"
else
  out="$(node "$LINT" "$TMP/r" 2>&1)"; rc=$?
  if [[ "$rc" -eq 1 ]] && ! printf '%s\n' "$out" | grep -qv '^ERROR: ' && printf '%s' "$out" | grep -qF 'a\x0a:\x3awarning:\x3ab.md'; then ok "an unreadable input's name is escaped"; else bad "an unreadable input's name is escaped ($out)"; fi
fi
chmod 644 "$f"
out="$(node "$LINT" "$TMP/no"$'\n'"::warning::x" 2>&1)"; rc=$?
if [[ "$rc" -eq 1 ]] && ! printf '%s\n' "$out" | grep -qv '^ERROR: '; then ok "a newline in the root stays on one line"; else bad "a newline in the root stays on one line ($out)"; fi

if node "$LINT" >/dev/null 2>&1; then ok "this repository has no dead references"; else bad "this repository has no dead references"; fi

echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
