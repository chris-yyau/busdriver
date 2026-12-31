#!/usr/bin/env bash
# tests/test-verification-loop-secret-scan.sh
#
# The verification-loop security scan printed each matching line, so a real key it found was copied
# into the session transcript. Runs the Phase 5 block as the skill gives it and pins that a match is
# reported by file name, with none of its text.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/verification-loop/SKILL.md"
pass=0; fail=0
check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS: $name"; pass=$((pass + 1)); else echo "FAIL: $name"; fail=$((fail + 1)); fi
}

scan="$(awk '/^### Phase 5/ { p = 1 } p && /^```$/ { exit } p && f { print } p && /^```bash$/ { f = 1 }' "$SKILL")"
[ -n "$scan" ] || { echo "FAIL: no Phase 5 bash block in $SKILL"; exit 1; }

repo="$(mktemp -d)" || exit 1
trap 'rm -rf "$repo"' EXIT
# Built at run time, so no key-shaped literal sits in this file.
value="$(printf 'FAKE%.0s' 1 2 3 4 5 6 7 8)"
mkdir -p "$repo/src" || exit 1
printf 'const k = "sk-%s";\n' "$value" > "$repo/key.ts"
printf 'params.set("api_key", "%s");\n' "$value" > "$repo/argument.js"
printf 'const API_KEY = "%s";\n' "$value" > "$repo/upper.jsx"
printf 'console.log("%s");\n' "$value" > "$repo/src/log.ts"
printf 'const c = "task-list-item-with-a-long-class-name";\n' > "$repo/clean.ts"

# Every scan command has a match here, so a failing one prints an extra line.
out="$(cd "$repo" && bash -c "trap 'echo a scan command failed' ERR
$scan" 2>&1)"
reports() { grep -qxF -- "$1" <<< "$out"; }
omits() { ! grep -qF -- "$1" <<< "$out"; }

check "a key is reported by file name" reports "./key.ts"
check "an api_key argument is reported" reports "./argument.js"
check "an upper-case API_KEY is reported" reports "./upper.jsx"
check "a console.log is reported" reports "src/log.ts"
check "nothing else is printed, an error included" [ "$(wc -l <<< "$out")" -eq 4 ]
check "no matching text is printed" omits "$value"

echo "test-verification-loop-secret-scan: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
