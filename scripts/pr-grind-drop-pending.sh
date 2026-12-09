#!/usr/bin/env bash
# pr-grind-drop-pending.sh <repo-root>
# Removes <repo-root>/.claude/pr-pending-grind.local, but only when git proves the checkout does
# not track it (#1167): rm would otherwise delete repository contents. It is a script rather than
# fence text because Claude Code refuses a Bash call that runs rm on a path it cannot resolve,
# which stalls an unattended merge at a prompt nobody answers (CHR-48).
# Exit 0: absent or removed. 1: left in place, with the reason on stdout. 2: usage.
set -u
# Git must check the checkout at <repo-root>, not one an inherited variable points at.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
      GIT_NAMESPACE GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM \
      GIT_EXEC_PATH GIT_CONFIG GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT \
      GIT_CONFIG_PARAMETERS
if [[ $# -ne 1 || -z "$1" ]]; then
  echo "usage: pr-grind-drop-pending.sh <repo-root>" >&2
  exit 2
fi
root=$1
p="$root/.claude/pr-pending-grind.local"
# An unsearchable checkout or state dir hides the marker from the tests below: say so rather
# than report none.
if [[ ! -d "$root" || ! -x "$root" || ( -d "$root/.claude" && ! -x "$root/.claude" ) ]]; then
  echo "⚠️  cannot search $root or its .claude, so $p may remain; restore the permissions and inspect it"
  exit 1
fi
# Git checks the path as written; rm would follow a symlinked .claude to wherever it points, and a
# link into an unsearchable directory would hide the marker. Checked before the absence test.
# A regular .claude file cannot hold the marker, so the absence test below reads it as none.
if [[ -L "$root/.claude" ]]; then
  echo "⚠️  left $p in place if it exists: $root/.claude is a symlink; inspect it before removing anything"
  exit 1
fi
[[ -e "$p" || -L "$p" ]] || exit 0
lib="$(CDPATH='' cd "$(dirname "$0")/.." && pwd -P)/hooks/gate-scripts/lib/resolve-repo-dir.sh"
# A helper that cannot be loaded counts as tracked: never remove on doubt.
# shellcheck disable=SC1090  # the gate lib sits in this script's own plugin tree
if ( . "$lib" && { gate_skip_file_repo_controlled "$root" .claude/pr-pending-grind.local; [[ $? -eq 1 ]]; } ); then
  rm -f "$p" && exit 0
  echo "⚠️  could not remove $p; remove it by hand after inspecting it"
  exit 1
fi
echo "⚠️  left $p in place: the repository tracks it, its state dir holds a submodule, or git could not tell; inspect it with git status before removing anything, since local edits there are not backed up"
exit 1
