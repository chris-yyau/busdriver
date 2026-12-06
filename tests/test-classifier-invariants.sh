#!/usr/bin/env bash
# Spelling-invariance property for the gate classifiers. The generator, the oracle and the
# invariant are documented in tests/fixtures/classifier-invariants.py; this runs it.
set -u
# shellcheck source=/dev/null
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
if python3 -I "$ROOT/tests/fixtures/classifier-invariants.py"; then
    echo "passed=1 failed=0"
else
    echo "passed=0 failed=1"
    exit 1
fi
