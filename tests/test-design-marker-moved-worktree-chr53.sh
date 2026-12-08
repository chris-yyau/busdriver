#!/usr/bin/env bash
# CHR-53: the pending-doc note for a design-review token whose recorded path is gone.
#
# A worktree moved with `git worktree move` (or mv + `git worktree repair`) leaves its
# tokens naming the old path while the doc still sits, review pending, at the new one.
# The note used to call every such doc "abandoned". These cases pin the replacement
# (moved / ambiguous / missing / unknown) AND that it is diagnostic only: every write
# below must block exactly as before, with the same reason once the note is removed.
#
# Usage: bash tests/test-design-marker-moved-worktree-chr53.sh   (exit 0 = all pass)

# SC2312: $(...) exit-status masking is intentional. SC2015: ok/no always return 0.
# shellcheck disable=SC2312,SC2015
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
ROOT="$(pwd)"
R="$ROOT/hooks/gate-scripts/lib/resolve-repo-dir.sh"
PREIMPL="$ROOT/hooks/gate-scripts/pre-implementation-gate.sh"
CLEAR="$ROOT/scripts/design-clear.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not available"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not available"; exit 0; }

PASS=0; FAIL=0
ok(){ printf "  PASS  %s\n" "$1"; PASS=$((PASS + 1)); }
no(){ printf "  FAIL  %s :: %s\n" "$1" "${2:-}"; FAIL=$((FAIL + 1)); }
eq(){ [ "$2" = "$3" ] && ok "$1" || no "$1" "want=$3 got=$2"; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "missing [$3] in: $2" ;; esac; }
hasnt(){ case "$2" in *"$3"*) no "$1" "unexpected [$3] in: $2" ;; *) ok "$1" ;; esac; }

TMP0="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP0"' EXIT
TMP="$(cd "$TMP0" && pwd -P)" || { echo "ERROR: fixture tmpdir" >&2; exit 1; }
. "$ROOT/tests/lib/gate-cwd-isolation.sh" || exit 1   # #1064: never the operator's state

M="$TMP/main"
mkdir -p "$M" "$TMP/moved" || exit 1
git init -q "$M" && git -C "$M" config user.email t@t && git -C "$M" config user.name t \
    && git -C "$M" commit -q --allow-empty -m init || { echo "ERROR: fixture repo" >&2; exit 1; }
# The incident's shape: a worktree NESTED under the main checkout, later moved out of it.
W="$M/.claude/worktrees/w"
git -C "$M" worktree add -q -b w "$W" >/dev/null 2>&1 || { echo "ERROR: fixture worktree" >&2; exit 1; }
REL="docs/plans/2026-01-01-x.md"
mkdir -p "$W/docs/plans" && printf '<!-- design-reviewed: PENDING -->\n' >"$W/$REL"
bash "$R" arm "$W/$REL" >/dev/null 2>&1 || { echo "ERROR: fixture arm" >&2; exit 1; }
MD="$(bash "$R" dir "$M")"
mkdir -p "$M/src"

pw(){ jq -cn --arg fp "$1" --arg cwd "$2" '{tool_name:"Write",tool_input:{file_path:$fp,content:"x"},cwd:$cwd}'; }
pb(){ jq -cn --arg c "$1" --arg cwd "$2" '{tool_name:"Bash",tool_input:{command:$c},cwd:$cwd}'; }
gate(){ "$1" "$2" "$M" | bash "$PREIMPL" 2>/dev/null || true; }
dec(){ printf '%s' "$1" | jq -r '(.decision // "none") + "/" + (.hookSpecificOutput.permissionDecision // "none")' 2>/dev/null || echo unparseable; }
reason(){ printf '%s' "$1" | jq -r '.reason // ""' 2>/dev/null; }
# The reason minus the one-line provenance note — what must NOT change.
strip(){ sed -E 's/  \[(in another worktree|recorded path gone|doc path missing)[^]]*\]//g'; }
tokens(){ ls -A "$MD" 2>/dev/null | LC_ALL=C sort; }

echo "── baseline: doc at its recorded path in another worktree ──"
o="$(gate pw "$M/src/a.txt")"; eq "write blocks" "$(dec "$o")" "block/deny"
base_reason="$(reason "$o")"; has "note: other worktree" "$base_reason" "in another worktree"
base_stripped="$(printf '%s' "$base_reason" | strip)"
o="$(gate pb "printf x > $M/src/b.txt")"; eq "bash write blocks" "$(dec "$o")" "block/deny"
base_bash="$(reason "$o" | strip)"
tok_before="$(tokens)"; [ -n "$tok_before" ] && ok "token armed" || no "token armed"

echo "── moved: mv out of main + git worktree repair ──"
mv "$W" "$TMP/moved/w" && git -C "$M" worktree repair "$TMP/moved/w" >/dev/null 2>&1 || { echo "ERROR: move" >&2; exit 1; }
o="$(gate pw "$M/src/a.txt")"; r="$(reason "$o")"
eq "moved: write still blocks" "$(dec "$o")" "block/deny"
has "moved: names the new location" "$r" "possibly moved with its worktree: $TMP/moved/w/$REL"
hasnt "moved: never says abandoned" "$r" "abandoned"
eq "moved: reason unchanged apart from the note" "$(printf '%s' "$r" | strip)" "$base_stripped"
o="$(gate pb "printf x > $M/src/b.txt")"
eq "moved: bash write still blocks" "$(dec "$o")" "block/deny"
eq "moved: bash reason unchanged apart from the note" "$(reason "$o" | strip)" "$base_bash"
l="$(cd "$M" && bash "$CLEAR" 2>&1)"; rc=$?
eq "moved: design-clear listing exits 0" "$rc" "0"
has "moved: design-clear listing names the new location" "$l" "possibly moved with its worktree: $TMP/moved/w/$REL"
hasnt "moved: design-clear listing never says abandoned" "$l" "abandoned"
eq "moved: tokens untouched by gate + listing" "$(tokens)" "$tok_before"

echo "── ambiguous: two worktrees created under the same name could both hold it ──"
# git names the second one "w1"; its creation basename is "w" too.
git -C "$M" worktree add -q -b w-other "$TMP/other/w" >/dev/null 2>&1 || { echo "ERROR: fixture worktree 2" >&2; exit 1; }
mkdir -p "$TMP/other/w/docs/plans" && cp "$TMP/moved/w/$REL" "$TMP/other/w/$REL"
o="$(gate pw "$M/src/a.txt")"; r="$(reason "$o")"
eq "ambiguous: write still blocks" "$(dec "$o")" "block/deny"
has "ambiguous: says unknown" "$r" "2 candidate locations in the worktrees; which one this marker belongs to is unknown"
hasnt "ambiguous: names no single location" "$r" "possibly moved"
eq "ambiguous: reason unchanged apart from the note" "$(printf '%s' "$r" | strip)" "$base_stripped"
rm -f "$TMP/other/w/$REL"

echo "── absent: worktree identified, doc gone from it ──"
# A same-named plan at the main checkout's root must NOT be taken for it.
mkdir -p "$M/docs/plans" && : >"$M/$REL"
rm -f "$TMP/moved/w/$REL"
o="$(gate pw "$M/src/a.txt")"; r="$(reason "$o")"
eq "absent: write still blocks" "$(dec "$o")" "block/deny"
has "absent: says status unknown" "$r" "a worktree matching its path was found but the doc is not there; status unknown"
hasnt "absent: never says abandoned" "$r" "abandoned"
hasnt "absent: does not claim the unrelated root-level plan" "$r" "possibly moved"
eq "absent: reason unchanged apart from the note" "$(printf '%s' "$r" | strip)" "$base_stripped"
eq "absent: tokens untouched" "$(tokens)" "$tok_before"

echo "── unidentified: worktree removed and pruned ──"
git -C "$M" worktree remove --force "$TMP/moved/w" >/dev/null 2>&1
git -C "$M" worktree remove --force "$TMP/other/w" >/dev/null 2>&1; git -C "$M" worktree prune
o="$(gate pw "$M/src/a.txt")"; r="$(reason "$o")"
eq "unidentified: write still blocks" "$(dec "$o")" "block/deny"
has "unidentified: says status unknown" "$r" "its worktree could not be identified; status unknown"
hasnt "unidentified: never says abandoned" "$r" "abandoned"
eq "unidentified: reason unchanged apart from the note" "$(printf '%s' "$r" | strip)" "$base_stripped"
eq "unidentified: tokens untouched" "$(tokens)" "$tok_before"

echo "── occupied: an unrelated checkout now sits at the old worktree path ──"
git -C "$M" worktree add -q -b occ "$TMP/occ" >/dev/null 2>&1 || { echo "ERROR: fixture occ worktree" >&2; exit 1; }
mkdir -p "$TMP/occ/docs/plans" && : >"$TMP/occ/$REL" && bash "$R" arm "$TMP/occ/$REL" >/dev/null 2>&1 || { echo "ERROR: fixture occ arm" >&2; exit 1; }
mv "$TMP/occ" "$TMP/occ-moved" && git -C "$M" worktree repair "$TMP/occ-moved" >/dev/null 2>&1 \
    || { echo "ERROR: fixture occ move" >&2; exit 1; }
git init -q "$TMP/occ" && mkdir -p "$TMP/occ/docs/plans" || { echo "ERROR: fixture occupant" >&2; exit 1; }
# Precondition: the old directory exists again, so only the occupied-path branch can apply.
[ -d "$TMP/occ/docs/plans" ] && [ ! -e "$TMP/occ/$REL" ] || { echo "ERROR: fixture occupant shape" >&2; exit 1; }
o="$(gate pw "$M/src/a.txt")"; r="$(reason "$o")"
eq "occupied: write still blocks" "$(dec "$o")" "block/deny"
has "occupied: the moved doc is found, not the occupant described" "$r" "possibly moved with its worktree: $TMP/occ-moved/$REL"
# A SIBLING worktree of the same repository now occupies the old path.
git -C "$M" worktree add -q -b sib "$TMP/sib" >/dev/null 2>&1 || { echo "ERROR: fixture sib worktree" >&2; exit 1; }
mkdir -p "$TMP/sib/docs/plans" && : >"$TMP/sib/$REL" && bash "$R" arm "$TMP/sib/$REL" >/dev/null 2>&1 || { echo "ERROR: fixture sib arm" >&2; exit 1; }
git -C "$M" worktree move "$TMP/sib" "$TMP/sib-moved" >/dev/null 2>&1 || { echo "ERROR: fixture sib move" >&2; exit 1; }
git -C "$M" worktree add -q -b sib2 "$TMP/sib" >/dev/null 2>&1 && mkdir -p "$TMP/sib/docs/plans" || { echo "ERROR: fixture sibling occupant" >&2; exit 1; }
[ -d "$TMP/sib/docs/plans" ] && [ ! -e "$TMP/sib/$REL" ] || { echo "ERROR: fixture sibling occupant shape" >&2; exit 1; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$TMP/sib/$REL" "$M" )"
has "sibling occupant: the moved doc is found, not the occupant described" "$n" "possibly moved with its worktree: $TMP/sib-moved/$REL"
# A DIRECTORY named like the doc at the old path is not the doc: the lookup still runs.
mkdir -p "$TMP/sib/$REL" && [ -d "$TMP/sib/$REL" ] || { echo "ERROR: fixture same-named directory" >&2; exit 1; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$TMP/sib/$REL" "$M" )"
rmdir "$TMP/sib/$REL"
has "same-named directory: the moved doc is still found" "$n" "possibly moved with its worktree: $TMP/sib-moved/$REL"
# The worktrees directory listable but not searchable: unknown, not "not identified".
if [ "$(id -u)" -ne 0 ]; then
    wtd="$(git -C "$M" rev-parse --absolute-git-dir)/worktrees"
    case "$wtd" in "$TMP"/*) ;; *) echo "ERROR: fixture worktrees dir" >&2; exit 1 ;; esac
    chmod 444 "$wtd"
    # shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
    n="$( . "$R"; gate_marker_owner_note "$TMP/gone/sib/$REL" "$M" )"
    chmod 755 "$wtd"
    has "unsearchable worktree records: reported unreadable" "$n" "a worktree record that could hold it is unreadable; status unknown"
    hasnt "unsearchable worktree records: no location named" "$n" "possibly moved"
fi
# Same repository, doc simply not written yet (pre-armed): unknown, nothing attributed.
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$M/docs/plans/not-yet.md" "$M" )"
has "doc not written yet: location unknown, no owner named" "$n" "doc not at its recorded path (not written yet, or moved) — its location is unknown"
hasnt "doc not written yet: never says abandoned" "$n" "abandoned"

echo "── note function: monorepo path, unreadable records ──"
# The note function itself, as the gate and design-clear.sh call it.
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
note(){ ( . "$R"; gate_marker_owner_note "$@" ); }
# The admin record of a fixture worktree; refuses anything outside the fixture tree.
admrec(){ local d; d="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 1
    case "$d" in "$TMP"/*/worktrees/*) printf '%s/gitdir' "$d" ;; *) return 1 ;; esac; }
# Bounded call, so a regression to a blocking open fails instead of hanging the suite.
note_t(){ timeout 20 bash -c '. "$1"; gate_marker_owner_note "$2" "$3"' _ "$R" "$@" || printf 'TIMED-OUT-OR-FAILED'; }
git -C "$M" worktree add -q -b mono "$TMP/mono-new" >/dev/null 2>&1 || { echo "ERROR: fixture worktree 3" >&2; exit 1; }
mkdir -p "$TMP/mono-new/packages/api/docs/plans" && : >"$TMP/mono-new/packages/api/$REL"
n="$(note "$TMP/gone/mono-new/packages/api/$REL" "$M")"
has "subdirectory doc: full in-worktree path is used" "$n" "possibly moved with its worktree: $TMP/mono-new/packages/api/$REL"
# The id twice in the recorded path, a file at both candidate locations: ambiguous.
mkdir -p "$TMP/mono-new/mono-new/docs/plans" "$TMP/mono-new/docs/plans" && : >"$TMP/mono-new/mono-new/$REL" && : >"$TMP/mono-new/$REL"
n="$(note "$TMP/gone/mono-new/mono-new/$REL" "$M")"
has "id twice in the path: unknown" "$n" "2 candidate locations in the worktrees"
# git's collision suffix on a name that already ends in digits: bd-53 -> bd-531.
git -C "$M" worktree add -q -b c1 "$TMP/c1/bd-53" >/dev/null 2>&1 && git -C "$M" worktree add -q -b c2 "$TMP/c2/bd-53" >/dev/null 2>&1 \
    || { echo "ERROR: fixture collision worktrees" >&2; exit 1; }
mkdir -p "$TMP/c2/bd-53/docs/plans" && : >"$TMP/c2/bd-53/$REL"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "collision-suffixed id still searched" "$n" "possibly moved with its worktree: $TMP/c2/bd-53/$REL"
mkdir -p "$TMP/c1/bd-53/docs/plans" && : >"$TMP/c1/bd-53/$REL"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "collision: both copies present -> unknown" "$n" "2 candidate locations in the worktrees"
rm -f "$TMP/c1/bd-53/$REL"
if [ "$(id -u)" -ne 0 ]; then
    c1gd="$(admrec "$TMP/c1/bd-53")" || { echo "ERROR: fixture admin record" >&2; exit 1; }
    chmod 000 "$c1gd"
    n="$(note "$TMP/gone/bd-53/$REL" "$M")"
    chmod 644 "$c1gd"
    has "unreadable matching record: unknown" "$n" "a worktree record that could hold it is unreadable; status unknown"
fi
c1gd="$(admrec "$TMP/c1/bd-53")" || { echo "ERROR: fixture admin record" >&2; exit 1; }
mv "$c1gd" "$c1gd.away"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
mv "$c1gd.away" "$c1gd"
has "missing matching record: unknown" "$n" "a worktree record that could hold it is unreadable; status unknown"
# worktree.useRelativePaths: the record is relative to its admin dir.
c2gd="$(admrec "$TMP/c2/bd-53")" || { echo "ERROR: fixture admin record" >&2; exit 1; }
cp "$c2gd" "$c2gd.abs"
python3 -I -c 'import os,sys; g=sys.argv[1]; t=open(g).read().strip(); open(g,"w").write(os.path.relpath(t, os.path.dirname(g))+"\n")' "$c2gd" \
    || { echo "ERROR: fixture relative record" >&2; exit 1; }
case "$(cat "$c2gd")" in /*) echo "ERROR: fixture record is still absolute" >&2; exit 1 ;; esac
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
mv "$c2gd.abs" "$c2gd"
has "relative record path: resolved" "$n" "possibly moved with its worktree: $TMP/c2/bd-53/$REL"
# A back-link that only normalises to the admin dir ("<adm>/missing/..") is not a link.
cp "$TMP/c2/bd-53/.git" "$TMP/c2.git.ok"
printf 'gitdir: %s/missing/..\n' "${c2gd%/gitdir}" >"$TMP/c2/bd-53/.git"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
mv "$TMP/c2.git.ok" "$TMP/c2/bd-53/.git"
hasnt "unresolvable back-link: not identified" "$n" "possibly moved"
# Malformed records are unknown: no /.git suffix, an extra line, a non-regular file.
cp "$c2gd" "$c2gd.ok"
printf '%s\n' "$TMP/c2/bd-53" >"$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "record without /.git: unknown" "$n" "a worktree record that could hold it is unreadable"
printf '%s\n%s\n' "$TMP/c2/bd-53/.git" "trailing" >"$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "record with an extra line: unknown" "$n" "a worktree record that could hold it is unreadable"
printf '%s\n%s' "$TMP/c2/bd-53/.git" "trailing" >"$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "record with an unterminated extra line: unknown" "$n" "a worktree record that could hold it is unreadable"
python3 -I -c 'import sys; open(sys.argv[1],"w").write("/"+"a"*5000+"/.git\n")' "$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "oversized record: unknown" "$n" "a worktree record that could hold it is unreadable"
printf '%s\n\n%s\n' "$TMP/c2/bd-53/.git" "more" >"$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "record with a blank line then content: unknown" "$n" "a worktree record that could hold it is unreadable"
printf '%s\000' "$TMP/c2/bd-53/.git" >"$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "record with a lone trailing NUL: unknown" "$n" "a worktree record that could hold it is unreadable"
printf '%s\000x\n' "$TMP/c2/bd-53/.git" >"$c2gd"
n="$(note "$TMP/gone/bd-53/$REL" "$M")"
has "record with a NUL byte: unknown" "$n" "a worktree record that could hold it is unreadable"
if command -v timeout >/dev/null 2>&1; then
    rm -f "$c2gd"; mkfifo "$c2gd" && [ -p "$c2gd" ] || { echo "ERROR: fixture FIFO" >&2; exit 1; }
    n="$(note_t "$TMP/gone/bd-53/$REL" "$M")"
    has "FIFO record: unknown, no hang" "$n" "a worktree record that could hold it is unreadable"
else
    echo "  SKIP  FIFO record case: no timeout(1) to bound a regression to a blocking open"
fi
rm -f "$c2gd"; mv "$c2gd.ok" "$c2gd"
# A backslash in the new location is withheld, not rendered through printf %b.
git -C "$M" worktree add -q -b bs "$TMP/bs\\cut/bsw" >/dev/null 2>&1 || { echo "ERROR: fixture backslash worktree" >&2; exit 1; }
mkdir -p "$TMP/bs\\cut/bsw/docs/plans" && : >"$TMP/bs\\cut/bsw/$REL"
n="$(note "$TMP/gone/bsw/$REL" "$M")"
has "backslash path: withheld" "$n" "the candidate path cannot be shown safely"
# The checkout side of the link unreadable: unknown, not silently skipped.
if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$TMP/c2/bd-53/.git"
    n="$(note "$TMP/gone/bd-53/$REL" "$M")"
    chmod 644 "$TMP/c2/bd-53/.git"
    has "unreadable checkout .git: unknown" "$n" "a worktree record that could hold it is unreadable"
fi
# A matching checkout the caller cannot search: unknown, not silently skipped.
if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$TMP/c2/bd-53"
    n="$(note "$TMP/gone/bd-53/$REL" "$M")"
    chmod 755 "$TMP/c2/bd-53"
    has "unsearchable checkout: unknown" "$n" "a worktree record that could hold it is unreadable"
fi
# A matching checkout whose docs directory cannot be searched: unknown.
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$TMP/c2/bd-53/docs"; chmod 000 "$TMP/c2/bd-53/docs"
    n="$(note "$TMP/gone/bd-53/$REL" "$M")"
    chmod 755 "$TMP/c2/bd-53/docs"
    has "unsearchable docs dir: unknown" "$n" "a worktree record that could hold it is unreadable"
fi
# A matching checkout under a parent it cannot traverse: unknown.
if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$TMP/c2"
    n="$(note "$TMP/gone/bd-53/$REL" "$M")"
    chmod 755 "$TMP/c2"
    has "untraversable parent: unknown" "$n" "a worktree record that could hold it is unreadable"
fi
# A stale record (worktree moved without repair) whose old root now holds an
# unrelated checkout with the same plan must not be named as the moved worktree.
git -C "$M" worktree add -q -b st "$TMP/st" >/dev/null 2>&1 || { echo "ERROR: fixture stale worktree" >&2; exit 1; }
mv "$TMP/st" "$TMP/st-moved"
git init -q "$TMP/st" && mkdir -p "$TMP/st/docs/plans" && : >"$TMP/st/$REL"
n="$(note "$TMP/gone/st/$REL" "$M")"
hasnt "stale record: unrelated checkout not named" "$n" "possibly moved"
has "stale record: worktree not identified" "$n" "its worktree could not be identified; status unknown"
n="$(note "$TMP/gone/$REL" "$TMP/not-a-repo")"
has "records unreadable: unknown" "$n" "could not read the worktree records; status unknown"
n="$(note "$TMP/gone/$REL" "")"
has "no anchor worktree: unknown" "$n" "could not read the worktree records; status unknown"

echo "── record parser byte boundary ──"
rb="$(python3 -I - "$ROOT/hooks/gate-scripts/lib" "$TMP" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
import moved_doc_note as m
d = sys.argv[2]
def w(name, data):
    p = os.path.join(d, name)
    with open(p, "wb") as f:
        f.write(data)
    return p
out = [
    m.read_record(w("r4096nl", b"a" * 4096 + b"\n")) == "a" * 4096,
    m.read_record(w("r4096", b"a" * 4096)) == "a" * 4096,
    m.read_record(w("r4097", b"a" * 4097)) is None,
    m.read_record(w("r4097nl", b"a" * 4097 + b"\n")) is None,
    m.read_record(w("rempty", b"")) is None,
]
print(" ".join("ok" if x else "bad" for x in out))
PY
)"
eq "read_record: 4096 accepted, 4097 refused, empty refused" "$rb" "ok ok ok ok ok"

echo "── symlinked docs dir resolving outside the checkout ──"
git -C "$M" worktree add -q -b ln "$TMP/ln" >/dev/null 2>&1 || { echo "ERROR: fixture ln worktree" >&2; exit 1; }
mkdir -p "$TMP/shared/plans" && : >"$TMP/shared/plans/2026-01-01-x.md" && ln -s "$TMP/shared" "$TMP/ln/docs" \
    && [ -f "$TMP/ln/$REL" ] || { echo "ERROR: fixture symlinked docs" >&2; exit 1; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$TMP/gone/ln/$REL" "$M" )"
hasnt "symlink out of the checkout: not named as the moved doc" "$n" "possibly moved"
has "symlink out of the checkout: checkout identified, doc reported absent" "$n" "a worktree matching its path was found but the doc is not there; status unknown"

echo "── nested checkout and symlinked record dir ──"
git -C "$M" worktree add -q -b nest "$TMP/nest" >/dev/null 2>&1 || { echo "ERROR: fixture nest worktree" >&2; exit 1; }
git init -q "$TMP/nest/vendor" && mkdir -p "$TMP/nest/vendor/docs/plans" && : >"$TMP/nest/vendor/docs/plans/2026-01-01-x.md" \
    || { echo "ERROR: fixture nested repo" >&2; exit 1; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$TMP/gone/nest/vendor/$REL" "$M" )"
hasnt "nested checkout's copy: not named as the moved doc" "$n" "possibly moved"
has "nested checkout's copy: reported absent" "$n" "a worktree matching its path was found but the doc is not there; status unknown"
# A nested checkout whose docs dir links back OUT into the outer checkout's docs.
rm -rf "$TMP/nest/vendor/docs" && mkdir -p "$TMP/nest/docs/plans" && : >"$TMP/nest/$REL" \
    && ln -s ../docs "$TMP/nest/vendor/docs" && [ -f "$TMP/nest/vendor/$REL" ] || { echo "ERROR: fixture nested link" >&2; exit 1; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$TMP/gone/nest/vendor/$REL" "$M" )"
hasnt "path crossing a nested checkout via symlink: not named" "$n" "possibly moved"
wtd2="$(git -C "$M" rev-parse --absolute-git-dir)/worktrees"
case "$wtd2" in "$TMP"/*) ;; *) echo "ERROR: fixture worktrees dir" >&2; exit 1 ;; esac
# Point the alias at a REAL record whose checkout holds the doc (c2/bd-53), so following
# the link would yield a hit: only the lstat refusal keeps it out.
[ -f "$TMP/c2/bd-53/$REL" ] && [ -d "${c2gd%/gitdir}" ] || { echo "ERROR: fixture alias target" >&2; exit 1; }
ln -s "${c2gd%/gitdir}" "$wtd2/alias" || { echo "ERROR: fixture record symlink" >&2; exit 1; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
n="$( . "$R"; gate_marker_owner_note "$TMP/gone/alias/$REL" "$M" )"
rm -f "$wtd2/alias"
hasnt "symlinked record dir: not trusted as a record" "$n" "possibly moved"
has "symlinked record dir: worktree not identified" "$n" "its worktree could not be identified; status unknown"

echo "── nothing pending: unchanged allow ──"
E="$TMP/empty"; git init -q "$E" || { echo "ERROR: fixture empty repo" >&2; exit 1; }
o="$(pw "$E/src/a.txt" "$E" | bash "$PREIMPL" 2>/dev/null)"; rc=$?
eq "no pending review: gate exits 0" "$rc" "0"
eq "no pending review: no decision emitted" "$o" ""

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
