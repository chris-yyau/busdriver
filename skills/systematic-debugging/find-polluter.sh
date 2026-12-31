#!/usr/bin/env bash
# Bisection script to find which test creates unwanted files/state
# Usage: ./find-polluter.sh <file_or_dir_to_check> <test_pattern>
# Example: ./find-polluter.sh '.git' 'src/**/*.test.ts'

set -e

if [ $# -ne 2 ]; then
  echo "Usage: $0 <file_to_check> <test_pattern>"
  echo "Example: $0 '.git' 'src/**/*.test.ts'"
  exit 1
fi

POLLUTION_CHECK="$1"
TEST_PATTERN="$2"
case "$TEST_PATTERN" in *$'\n'*) echo "The test pattern must be one line" >&2; exit 2 ;; esac

echo "🔍 Searching for test that creates: $POLLUTION_CHECK"
echo "Test pattern: $TEST_PATTERN"
echo ""

# Get list of test files. The glob becomes a regex, because find -path has no **/:
# * and ? stay inside one directory, everything else is literal, and a whole **/ component,
# by then [^/]*[^/]*/, turns into zero or more directories (the loop catches **/**/).
TEST_PATTERN="${TEST_PATTERN#./}"
TEST_REGEX=$(printf '%s' "$TEST_PATTERN" | sed -E -e 's/[].[()+{}^$|\]/\\&/g' -e 's#[?]#[^/]#g' -e 's#[*]#[^/]*#g' \
  -e ':a' -e 's#(^|/|[?])\[\^/\][*]\[\^/\][*]/#\1(.*/)?#' -e 'ta')
TEST_REGEX="^\./$TEST_REGEX\$"
# find narrows by file name. The last entry, "complete", is missing when find or sort failed.
NAME_GLOB=$(printf '%s' "${TEST_PATTERN##*/}" | sed 's/[][\]/\\&/g')
COMPLETE=""
TEST_FILES=()
while IFS= read -r -d '' FILE; do
  if [ "$FILE" = complete ]; then COMPLETE=1; fi
  if [[ "$FILE" =~ $TEST_REGEX ]]; then TEST_FILES+=("$FILE"); fi
done < <(set -o pipefail; find . \( -type f -o -type l \) -name "$NAME_GLOB" -print0 | sort -z && printf 'complete\0')
TOTAL=${#TEST_FILES[@]}
if [ "$TOTAL" -eq 0 ]; then
  echo "No test files match: $TEST_PATTERN" >&2
  if [ -z "$COMPLETE" ]; then echo "Some files could not be listed" >&2; fi
  exit 2
fi

echo "Found $TOTAL test files"
echo ""

COUNT=0
for TEST_FILE in "${TEST_FILES[@]}"; do
  COUNT=$((COUNT + 1))

  # Skip if pollution already exists
  if [ -e "$POLLUTION_CHECK" ]; then
    echo "⚠️  Pollution already exists before test $COUNT/$TOTAL"
    echo "   Skipping: $TEST_FILE"
    continue
  fi

  echo "[$COUNT/$TOTAL] Testing: $TEST_FILE"

  # Run the test
  npm test "$TEST_FILE" > /dev/null 2>&1 || true

  # Check if pollution appeared
  if [ -e "$POLLUTION_CHECK" ]; then
    echo ""
    echo "🎯 FOUND POLLUTER!"
    echo "   Test: $TEST_FILE"
    echo "   Created: $POLLUTION_CHECK"
    echo ""
    echo "Pollution details:"
    ls -la "$POLLUTION_CHECK"
    echo ""
    echo "To investigate:"
    echo "  npm test $TEST_FILE    # Run just this test"
    echo "  cat $TEST_FILE         # Review test code"
    exit 1
  fi
done

echo ""
if [ -z "$COMPLETE" ]; then
  echo "No polluter found, but some files could not be listed" >&2
  exit 2
fi
echo "✅ No polluter found - all tests clean!"
exit 0
