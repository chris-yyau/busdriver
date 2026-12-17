#!/usr/bin/env bash
# tests/test-ci-zsh-install-1471.sh — the CI step that installs zsh (#1471).
#
# A third-party apt source in the runner image returned 403, so `apt-get update`
# failed and two shards stopped before any test ran. The step must get past a failed
# refresh, and must still fail when zsh does not arrive (#821).
#
# Runs the step's own text from tests.yml with a stub `sudo` as the only PATH entry.

set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMPROOT="$(mktemp -d)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
[[ -n "$TMPROOT" && -d "$TMPROOT" ]] || { echo "FAIL: TMPROOT invalid" >&2; exit 1; }
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
STEP="$TMPROOT/step.sh"
awk '/^      - name: Install zsh/ { on = 1; next }
     on && /^      - / { exit }
     on && body { sub(/^          /, ""); print }
     on && /^        run: \|$/ { body = 1 }' "$REPO_ROOT/.github/workflows/tests.yml" > "$STEP"
grep -q 'apt-get install .*zsh' "$STEP" \
  || { echo "FAIL: the Install zsh step was not found in tests.yml"; exit 1; }

# row <name> <want: ok|fail> <apt-get update rc> <apt-get install rc> <zsh arrives: yes|no>
row() {
  local bin="$TMPROOT/bin" rc got=fail
  rm -rf "$bin"; mkdir "$bin"
  cat > "$bin/sudo" <<EOF
#!/bin/bash
case "\$1 \$2" in
  "apt-get update") exit $3 ;;
  "apt-get install")
    if [ $5 = yes ]; then printf '#!/bin/bash\necho zsh 5.9\n' > "$bin/zsh"; /bin/chmod +x "$bin/zsh"; fi
    exit $4 ;;
esac
exit 99
EOF
  chmod +x "$bin/sudo"
  # GitHub's default shell for a run block is `bash -e`.
  PATH="$bin" /bin/bash -e "$STEP" > "$TMPROOT/out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && got=ok
  if [ "$got" = "$2" ]; then PASS=$((PASS + 1)); echo "  ok    $1"
  else FAIL=$((FAIL + 1)); echo "  FAIL  $1 (rc=$rc, want $2)"; cat "$TMPROOT/out"; fi
}

row "refresh and install work"                ok   0   0   yes
row "refresh fails, install works"            ok   100 0   yes
row "refresh works, install fails"            fail 0   100 no
row "refresh fails, install fails"            fail 100 100 no
row "install reports success without zsh"     fail 0   0   no

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] && [ "$PASS" -eq 5 ]
