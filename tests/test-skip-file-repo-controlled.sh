#!/usr/bin/env bash
# Test: gate_skip_file_repo_controlled (issue #325, ADR 0016).
#
# A gitignored `.claude/*.local` skip file is only real operator consent when it
# is UNtracked. `.gitignore` blocks an accidental `git add`, not `git add -f`, so
# a malicious PR could commit a skip file and bypass the gate after checkout. The
# helper must REJECT (return 0) any skip file tracked in the index or HEAD, and
# HONOR (return 1) only a genuinely untracked one. FAIL-CLOSED on git errors.
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$REPO_ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064
# shellcheck source=../hooks/gate-scripts/lib/resolve-repo-dir.sh disable=SC1091
source "$REPO_ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh"

PASS=0; FAIL=0
assert() { if [[ "$1" -eq 0 ]]; then PASS=$((PASS+1)); printf '  ok   %s\n' "$2"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$2"; fi; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
G="git -C $TMP -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=main"
$G init -q .
mkdir -p "$TMP/.claude"
printf 'skip\n' > "$TMP/.claude/skip-litmus.local"
printf '.claude/*.local\n' > "$TMP/.gitignore"
$G add .gitignore && $G commit -qm init

REL=".claude/skip-litmus.local"

# 1. Untracked (real operator consent) → honor (return 1).
! gate_skip_file_repo_controlled "$TMP" "$REL"; assert $? "untracked skip file is honored (not repo-controlled)"

# 2. Force-added to the index → repo-controlled → reject (return 0).
$G add -f "$REL"
gate_skip_file_repo_controlled "$TMP" "$REL"; assert $? "index-staged (git add -f) skip file is rejected"

# 3. Committed into HEAD → repo-controlled → reject (return 0).
$G commit -qm "sneak skip file"
gate_skip_file_repo_controlled "$TMP" "$REL"; assert $? "committed (in HEAD) skip file is rejected"

# 4. Empty repo root → fail-closed → reject (return 0).
gate_skip_file_repo_controlled "" "$REL"; assert $? "empty root fails closed (rejected)"

# 5. Non-repo dir → git errors → fail-closed → reject (return 0).
gate_skip_file_repo_controlled "$TMP/nope" "$REL"; assert $? "unqueryable root fails closed (rejected)"

# 6. Parent `.claude` committed as a SYMLINK (mode 120000) → git resolves the skip
#    file behind it, leaf-path checks miss it → must reject (return 0).
TMP2="$(mktemp -d)"
G2="git -C $TMP2 -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=main"
$G2 init -q .
mkdir -p "$TMP2/real"
printf 'skip\n' > "$TMP2/real/skip-litmus.local"
$G2 add -f real/skip-litmus.local
ln -s real "$TMP2/.claude"          # .claude -> real (tracked as a symlink)
$G2 add "$TMP2/.claude"
$G2 commit -qm "sneak via .claude symlink"
gate_skip_file_repo_controlled "$TMP2" "$REL"; assert $? "committed .claude symlink is rejected"
rm -rf "$TMP2"

# 7. root="." from the repo root (the shape pre-implementation-gate uses): a committed
#    skip file must still be detected. ($TMP still has $REL committed from case 3.)
( cd "$TMP" && gate_skip_file_repo_controlled "." "$REL" ); assert $? "root=. detects committed skip file (pre-impl call shape)"

# 8. In HEAD but removed from the index (git rm --cached): the index check misses it,
#    so the HEAD:./<rel> check must catch it — this is exactly the root=. vs repo-root
#    anchoring bug the `HEAD:./` form fixes.
$G rm --cached -q "$REL"
( cd "$TMP" && gate_skip_file_repo_controlled "." "$REL" ); assert $? "root=. detects HEAD-only skip file via HEAD:./ check"

# 9. UNBORN repo (git init, no commits): an untracked skip file is genuine operator
#    consent — HEAD does not resolve, but this is legitimate, so HONOR (return 1).
TMP3="$(mktemp -d)"
G3="git -C $TMP3 -c user.email=t@t -c user.name=t -c init.defaultBranch=main"
$G3 init -q .
mkdir -p "$TMP3/.claude"; printf 'skip\n' > "$TMP3/.claude/skip-litmus.local"
! gate_skip_file_repo_controlled "$TMP3" "$REL"; assert $? "unborn repo honors untracked skip file (HEAD unresolved is not an error)"

# 10. CORRUPT HEAD (ref points at a missing, non-null object): git resolves the sha
#     syntactically (rev-parse --verify HEAD == 0) but HEAD's tree is unreadable — a git
#     error that must FAIL CLOSED (return 0), NOT be mistaken for the unborn case.
printf 'ref: refs/heads/main\n' > "$TMP3/.git/HEAD"
printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$TMP3/.git/refs/heads/main"
gate_skip_file_repo_controlled "$TMP3" "$REL"; assert $? "corrupt HEAD (missing object) fails closed (rejected)"
rm -rf "$TMP3"

# 11. CORRUPT NESTED SUBTREE: HEAD and its ROOT tree are intact, but the `.claude/`
#     subtree object needed to resolve the skip-file path is missing. `cat-file -e` /
#     `HEAD^{tree}` would pass the root-tree check and fail open; ls-tree errors → reject.
TMP4="$(mktemp -d)"
G4="git -C $TMP4 -c user.email=t@t -c user.name=t -c init.defaultBranch=main -c commit.gpgsign=false"
$G4 init -q .
mkdir -p "$TMP4/.claude"; printf 'skip\n' > "$TMP4/.claude/skip-litmus.local"
$G4 add -A; $G4 commit -qm c
SUBTREE=$($G4 rev-parse 'HEAD:.claude')
rm -f "$TMP4/.git/objects/${SUBTREE:0:2}/${SUBTREE:2}"    # delete the .claude subtree object
gate_skip_file_repo_controlled "$TMP4" "$REL"; assert $? "corrupt nested .claude subtree fails closed (root tree intact)"
rm -rf "$TMP4"

# 12. CASE VARIANTS: a case-insensitive checkout (APFS, NTFS) opens a tracked
#     `.Claude/Skip-Litmus.local` under the lowercase name, so the index, HEAD and a
#     case-variant `.Claude` symlink must all match regardless of case. Index entries are
#     written with update-index, so the case runs the same on case-sensitive filesystems.
TMP5="$(mktemp -d)"
G5="git -C $TMP5 -c user.email=t@t -c user.name=t -c init.defaultBranch=main -c commit.gpgsign=false"
$G5 init -q .
mkdir -p "$TMP5/.claude"; printf 'skip\n' > "$TMP5/.claude/skip-litmus.local"
$G5 commit -q --allow-empty -m init
BLOB=$(printf 'skip\n' | $G5 hash-object -w --stdin)
$G5 update-index --add --cacheinfo "100644,$BLOB,.Claude/Skip-Litmus.local"
gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "case-variant skip file in the index is rejected"
$G5 commit -qm variant; $G5 update-index --force-remove .Claude/Skip-Litmus.local
gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "case-variant skip file in HEAD only is rejected"
$G5 reset -q --hard HEAD~1
LINK=$(printf 'real' | $G5 hash-object -w --stdin)
$G5 update-index --add --cacheinfo "120000,$LINK,.CLAUDE"
gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "case-variant .claude symlink in the index is rejected"
$G5 update-index --force-remove .CLAUDE
! gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "untracked skip file still honored after the variants are gone"
# A case-variant symlinked .claude that only HEAD still holds (removed from the index).
$G5 update-index --add --cacheinfo "120000,$LINK,.CLAUDE"; $G5 commit -qm link; $G5 update-index --force-remove .CLAUDE
gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "case-variant .claude symlink in HEAD only is rejected"
$G5 reset -q --hard HEAD~1
# APFS also folds non-ASCII letters: U+017F (long s) opens as s.
$G5 update-index --add --cacheinfo "100644,$BLOB,.claude/$(printf '\305\277')kip-litmus.local"
gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "a long-s variant of the skip file in the index is rejected"
$G5 update-index --force-remove ".claude/$(printf '\305\277')kip-litmus.local"
! gate_skip_file_repo_controlled "$TMP5" "$REL"; assert $? "honored again once the long-s entry is gone"
# No python3 (or any failure to run the check) is not an honor.
# shellcheck disable=SC2123  # emptying the search path IS the case under test
( PATH=/var/empty; gate_skip_file_repo_controlled "$TMP5" "$REL" ); assert $? "a missing python3 fails closed (rejected)"
# Spellings the gates accept for the same file, and a root inside a subdirectory.
$G5 add -f "$REL"; $G5 commit -qm tracked; $G5 rm -q --cached "$REL"
gate_skip_file_repo_controlled "$TMP5" "./$REL"; assert $? "a ./-prefixed spelling of a HEAD-only skip file is rejected"
gate_skip_file_repo_controlled "$TMP5" ".claude//skip-litmus.local"; assert $? "a doubled-slash spelling is rejected"
mkdir -p "$TMP5/sub"
( cd "$TMP5/sub" && gate_skip_file_repo_controlled "." "../$REL" ); assert $? "an upward (..) path fails closed"
$G5 reset -q --hard HEAD~1
mkdir -p "$TMP5/sub/.claude"; printf 'skip\n' > "$TMP5/sub/$REL"; $G5 add -f "sub/$REL"; $G5 commit -qm sub; $G5 rm -q --cached "sub/$REL"
( cd "$TMP5/sub" && gate_skip_file_repo_controlled "." "$REL" ); assert $? "root=. in a subdirectory finds a HEAD-only skip file below it"
$G5 reset -q --hard HEAD~1
( cd "$TMP5/sub" && ! gate_skip_file_repo_controlled "." "$REL" ); assert $? "root=. in a subdirectory honors an untracked one"
# A subdirectory whose name holds a newline, and one stored decomposed (NFD) in the index.
NLD="$TMP5/a
b"; mkdir -p "$NLD/.claude"; printf 'skip\n' > "$NLD/$REL"
$G5 update-index --add --cacheinfo "100644,$BLOB,a
b/$REL"
( cd "$NLD" && gate_skip_file_repo_controlled "." "$REL" ); assert $? "root=. under a newline-named subdirectory finds the tracked file"
$G5 update-index --force-remove "a
b/$REL"
NFDN="$(printf 'cafe\314\201')"; NFCN="$(printf 'caf\303\251')"
mkdir -p "$TMP5/$NFCN/.claude"; printf 'skip\n' > "$TMP5/$NFCN/$REL"
$G5 update-index --add --cacheinfo "100644,$BLOB,$NFDN/$REL"
( cd "$TMP5/$NFCN" && gate_skip_file_repo_controlled "." "$REL" ); assert $? "an index path stored decomposed matches the composed spelling"
$G5 update-index --force-remove "$NFDN/$REL"
# A first component that needs the full listing (holds s) still finds the tracked file.
$G5 update-index --add --cacheinfo "100644,$BLOB,SDIR/x.local"
gate_skip_file_repo_controlled "$TMP5" "sdir/x.local"; assert $? "full-listing path (first component with s) rejects a case variant"
$G5 update-index --force-remove SDIR/x.local
! gate_skip_file_repo_controlled "$TMP5" "sdir/x.local"; assert $? "full-listing path honors an untracked file"
# A top-level marker (state dir ".") is rejected by a gitlink anywhere, as before the rewrite.
$G5 update-index --add --cacheinfo "160000,$($G5 rev-parse HEAD),vendor/sub"
gate_skip_file_repo_controlled "$TMP5" "pr-grind-clean.local"; assert $? "a top-level marker with a gitlink elsewhere is rejected"
$G5 update-index --force-remove vendor/sub
! gate_skip_file_repo_controlled "$TMP5" "pr-grind-clean.local"; assert $? "a top-level marker without gitlinks is honored"
rm -rf "$TMP5"

echo ""
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL SKIP-FILE-GUARD ASSERTIONS PASSED"
