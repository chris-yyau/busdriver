#!/usr/bin/env bash
# find-polluter.sh finds the tests its documented pattern names, and never calls an empty match clean.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/skills/systematic-debugging/find-polluter.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

mkdir -p "$tmp/src/deep/er"; cd "$tmp"
printf '%s\n' '{"name":"fixture","version":"1.0.0","scripts":{"test":"sh"}}' > package.json   # npm test FILE runs the file
echo : > src/a.test.ts
echo : > src/deep/b.test.ts
echo 'echo x > polluted' > src/deep/er/c.test.ts
mkdir src/notdeep 'src/[id]' src/i
echo 'echo x > polluted' > 'src/i/sp ace.spec.ts'
echo 'echo x > polluted' > src/notdeep/abc.spec.ts
echo 'echo x > polluted' > 'src/[id]/d+.spec.ts'

for pattern in 'src/**/*.test.ts' './src/**/*.test.ts'; do
  rm -f polluted
  rc=0; out="$(bash "$script" polluted "$pattern" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "$pattern: exit $rc, not 1: $out"
  case "$out" in *"Found 3 test files"*"Test: ./src/deep/er/c.test.ts"*) ;; *) fail "$pattern: $out" ;; esac
done

# Zero directories for one **/ and one for the other; brackets and + are literal.
for pattern in 'src/**/deep/**/c.test.ts' 'src/**/[id]/d+.spec.ts' '**/**/abc.spec.ts' 'src/i/sp ace.spec.ts'; do
  rm -f polluted
  rc=0; out="$(bash "$script" polluted "$pattern" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "$pattern: exit $rc, not 1: $out"
done
# A symlinked test counts too.
mkdir links; ln -s ../src/deep/er/c.test.ts links/l.test.ts; rm -f polluted
rc=0; out="$(bash "$script" polluted 'links/*.test.ts' 2>&1)" || rc=$?
[ "$rc" -eq 1 ] || fail "symlink: exit $rc, not 1: $out"
case "$out" in *"Found 1 test files"*) ;; *) fail "symlink: $out" ;; esac
: > $'links/new\nline.test.ts'   # one file, not two lines
out="$(bash "$script" none 'links/*.test.ts' 2>&1)"
case "$out" in *"Found 2 test files"*) ;; *) fail "newline in a name: $out" ;; esac
# Never a neighbour: notdeep is not deep, abc.spec.ts is not c.spec.ts, * stays in one directory.
for pattern in 'src/**/deep/**/*.spec.ts' 'src/**/c.spec.ts' 'src/*.spec.ts' 'src/not**/deep/abc.spec.ts'; do
  rm -f polluted
  rc=0; out="$(bash "$script" polluted "$pattern" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] || fail "$pattern: exit $rc, not 2: $out"
done

# A failed sort leaves the list in doubt, whatever it printed.
# shellcheck disable=SC2317,SC2329  # the script calls this sort
for body in cat false; do
  rc=0; out="$(sort() { $body; return 1; }; export -f sort; export body; bash "$script" none 'src/a.test.ts' 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] || fail "failed sort ($body): exit $rc, not 2: $out"
  case "$out" in *"could not be listed"*) ;; *) fail "failed sort ($body): $out" ;; esac
done

# A directory find cannot read: the tests it did list still run, but the result is not "clean".
if [ "$(id -u)" -ne 0 ]; then
  mkdir locked; chmod 000 locked; rm -f polluted
  rc=0; out="$(bash "$script" none 'src/a.test.ts' 2>&1)" || rc=$?
  rc2=0; bash "$script" polluted 'src/**/*.test.ts' > /dev/null 2>&1 || rc2=$?
  chmod 700 locked
  [ "$rc" -eq 2 ] || fail "unreadable directory: exit $rc, not 2: $out"
  case "$out" in *"Testing: ./src/a.test.ts"*"could not be listed"*) ;; *) fail "unreadable directory: $out" ;; esac
  [ "$rc2" -eq 1 ] || fail "unreadable directory: a polluter gave exit $rc2, not 1"
fi

rm -f polluted
rc=0; out="$(bash "$script" polluted 'lib/**/*.test.ts' 2>&1)" || rc=$?
[ "$rc" -eq 2 ] || fail "no match: exit $rc, not 2: $out"
case "$out" in *"all tests clean"*) fail "no match was reported as clean" ;; esac
echo "PASS: find-polluter"
