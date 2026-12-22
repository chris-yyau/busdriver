#!/usr/bin/env bash
# shellcheck source=/dev/null
# Regression test for #1565 -- every shell file the plugin ships must parse in macOS's own bash
# 3.2. completion-ack-requery.sh did not: it had a case pattern with a bare ")" inside $( ), which
# 3.2 takes for the end of the $( ). bash 5 parses that, so the parse check only means something
# where /bin/bash is 3.2 (not in CI); the check of that one line holds everywhere.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }

if grep -qF 'case "$_G" in (/*)' scripts/completion-ack-requery.sh; then
  ok "the re-query's case pattern in \$( ) has its opening parenthesis"
else
  no "the re-query's case pattern in \$( ) has its opening parenthesis"
fi

NAMED=$(git ls-files -- '*.sh' ':!tests/') && [ -n "$NAMED" ] || no "git ls-files found no shell files"
SHEBANG=$(git grep -lIE '^#!(/usr/bin/env |/usr/bin/|/bin/)(ba)?sh' -- ':!tests/' ':!*.md') \
  || no "git grep found no files with a shell shebang"
FILES=$(printf '%s\n%s\n' "$NAMED" "$SHEBANG" | sort -u)
N=$(printf '%s\n' "$FILES" | grep -c .)

case "$(/bin/bash -c 'echo "$BASH_VERSION"')" in
  3.2.*)
    if printf 'x=$(case a in a) echo b ;; esac)\n' | /bin/bash -n 2>/dev/null; then
      no "control: this bash refuses the shape from #1565"
    else
      ok "control: this bash refuses the shape from #1565"
    fi
    BAD=""
    while IFS= read -r f; do
      /bin/bash -n "$f" 2>/dev/null || BAD="$BAD $f"
    done <<EOF
$FILES
EOF
    if [ -z "$BAD" ]; then ok "all $N parse in bash 3.2"; else no "bash 3.2 cannot parse:$BAD"; fi ;;
  *) printf '  skip  /bin/bash is not 3.2 here: parse check not run\n' ;;
esac

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
