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
mkdir -p "$repo/src" "$repo/empty" || exit 1
printf 'const k = "one\\nsk-%s";\n' "$value" > "$repo/key.ts"
printf 'params.set("api_key", "%s");\n' "$value" > "$repo/argument.js"
printf 'const API_KEY = "%s";\n' "$value" > "$repo/upper.jsx"
printf '// BEGIN RSA PRIVATE KEY %s\n' "$value" > "$repo/pem.tsx"
printf 'console.log("%s");\n' "$value" > "$repo/src/log.ts"
for i in $(seq 25); do printf 'console.log("sk-%s", api_key);\n' "$value" > "$repo/src/many$i.ts"; done
printf 'const c = "nothing to report";\n' > "$repo/clean.ts"

out="$(cd "$repo" && bash -c "$scan" 2>&1)"; rc=$?
empty="$(cd "$repo/empty" && bash -c "$scan" 2>&1)"; empty_rc=$?
(cd "$repo" && bash -c "${scan/grep -rl/grep --no-such-option}" > /dev/null 2>&1); broken_rc=$?
reports() { grep -qxF -- "$1" <<< "$out"; }
omits() { ! grep -qF -- "$1" <<< "$out"; }

check "the scan succeeds" [ "$rc" -eq 0 ]
check "a scan with no match succeeds and prints nothing" [ "$empty_rc:$empty" = "0:" ]
check "a scan that could not run fails the block" [ "$broken_rc" -ne 0 ]
check "a key is reported, even after an escaped newline" reports "./key.ts"
check "an api_key argument is reported" reports "./argument.js"
check "an upper-case API_KEY is reported" reports "./upper.jsx"
check "a private key is reported" reports "./pem.tsx"
check "a console.log is reported" reports "src/log.ts"
check "every match is listed and nothing else" [ "$(wc -l <<< "$out")" -eq 80 ]
check "no matching text is printed" omits "$value"

echo "test-verification-loop-secret-scan: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
