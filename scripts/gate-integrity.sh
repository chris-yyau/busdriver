#!/bin/bash
# gate-integrity.sh — content lock over the hook execution surface (#742).
#
# Interpreter is ABSOLUTE (`#!/bin/bash`, not `/usr/bin/env bash`) so PATH cannot
# select a fake bash. `BASH_ENV` executes before line 1 and no line here can undo it,
# so the CI step invokes this through `env -i` — the first hop is the caller's to make
# fail-closed, exactly as ADR 0016 / ADR 0049 settled for the gate registrations.
#
# WHAT THIS CLOSES
# `tests/test-node-hook-containment.sh` pins the two plain-bash launcher
# registrations VERBATIM, which freezes the COMMAND and nothing else. Either
# launcher can grow a node dispatch without its registration changing:
#
#     # appended to hooks/gate-scripts/load-orchestrator.sh
#     node "$CLAUDE_PLUGIN_ROOT/scripts/hooks/blocking.js"
#
# The hook is then named nowhere in hooks.json, so the containment suite's
# wired-check skips it and stays green with an uncontained blocking hook
# running. Three in-suite fixes were built and refuted in #737: extracting the
# dispatched hook (defeated by `node ".../$hook"`), failing closed on any
# `node` mention (defeated by `no""de`), and pinning the launcher plus its
# three direct helpers by digest (correct, but the closure keeps going through
# lib/resolve-repo-dir.sh -> lib/marker_ops.py -> ...). The closure IS the
# directory, so pin the directory — a lockfile, not a heuristic net.
#
# WHAT IT GUARANTEES — AND WHAT IT DOES NOT
# This is VISIBILITY, not prevention, exactly like any dependency lockfile. It
# does not stop a malicious edit; anyone who can edit a gate script can also run
# `--update`. What it makes impossible is landing a gate-area edit WITHOUT a
# lockfile diff: the check compares the CHECKED-OUT TREE, so a regen in a later
# commit on the same branch still verifies at HEAD — what cannot happen is the
# branch reaching CI with the two out of sync. Every content change to the hook
# execution surface therefore arrives in review as an explicit, named line
# rather than as a body change under an unchanged registration.
#
# SCOPE — two whole directories, no extension filter, plus a fixed file list:
#   hooks/gate-scripts/**   every gate script and its lib/ helpers
#   scripts/hooks/**        every node hook AND run-with-flags-shell.sh, whose
#                           registration is likewise shape-pinned while its body
#                           is pinned by nothing — the same #742 gap one
#                           directory over
#   LOCKED_FILES            the scripts/lib modules the node hooks require()
#                           (#1343). A helper edit changes what a hook does as
#                           surely as a hook edit, one hop further out. Files, not
#                           the directory: most of scripts/lib is installer and
#                           session tooling no hook loads. The list is fixed here,
#                           never computed from hook source, so widening it is a
#                           reviewed diff. __tests__/gate-integrity-closure.test.ts
#                           fails when a hook loads a helper the list misses (#1385).
# hooks/hooks.json is deliberately NOT locked: the containment suite's shape
# allowlist already owns it, and double-controlling it is churn with no new
# invariant.
#
# COST, ON THE RECORD: 97 commits touched these two directories in the 90 days
# before this landed (~1/day). The #1343 files added 2 more in the 90 days before
# they joined. Each such change now needs `--update` recorded
# before the branch is reviewed — not necessarily in the same commit, since the
# check compares the checked-out TREE and a regen later on the same branch still
# verifies at HEAD. That deliberate maintenance IS the control.
#
#   ./scripts/gate-integrity.sh            # verify (default); rc 1 on mismatch
#   ./scripts/gate-integrity.sh --update   # regenerate the lock
#   ./scripts/gate-integrity.sh --root DIR # verify a tree other than this repo
#
# `--root` is argv, never an env var: an env-overridable root on integrity
# tooling is repo-injectable via a committed settings.json `env` block.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK_NAME=".gate-integrity.lock"
LOCKED_DIRS=(hooks/gate-scripts scripts/hooks)
LOCKED_FILES=(
    scripts/lib/agent-data-home.js
    scripts/lib/gateguard-consent.js
    scripts/lib/hook-flags.js
    scripts/lib/llm-summary.js
    scripts/lib/observer-sessions.js
    scripts/lib/package-manager.js
    scripts/lib/path-safety.js
    scripts/lib/project-detect.js
    scripts/lib/resolve-formatter.js
    scripts/lib/session-aliases.js
    scripts/lib/session-bridge.js
    scripts/lib/shell-split.js
    scripts/lib/shell-substitution.js
    scripts/lib/transcript-context.js
    scripts/lib/utils.js
)
# The bytecode exemption, as ONE pattern: `lockable_paths` skips exactly what
# `unvalidated_bytecode` classifies, so no future edit can widen one without
# widening the other and leave a file exempt from both.
PYC_EXEMPT_PATH='*/__pycache__/*.pyc'

mode="check"
root="$REPO_ROOT"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check)  mode="check"; shift ;;
        --update) mode="update"; shift ;;
        # `shift 2` on a trailing bare `--root` fails and leaves $# at 1, which under
        # a `|| true` spins this loop forever — so require the operand first.
        --root)   [[ $# -ge 2 ]] || { printf 'gate-integrity: --root needs a directory\n' >&2; exit 2; }
                  root="$2"; shift 2 ;;
        *) printf 'gate-integrity: unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
done
[[ -n "$root" && -d "$root" ]] || { printf 'gate-integrity: --root is not a directory: %s\n' "$root" >&2; exit 2; }

# Same fallback chain the rest of this repo's hashing uses: sha256sum (Linux),
# shasum (macOS), then python3 — which is already a hard dependency of the gate
# tooling, so this cannot end up with no hasher at all.
#
# The two CLI hashers read STDIN, never a filename operand. Handed a name, both
# GNU `sha256sum` and `shasum` C-ESCAPE it — a backslash in the path prefixes the
# whole output line with `\` (documented in `shasum --help`; `sha256sum --help`
# notes `--zero` is what disables the escaping) — so `${out%% *}` would keep that
# leading `\`, the 64-hex test below would reject a digest that was computed
# perfectly well, and `hooks/gate-scripts/a\b.sh` would be unlockable by BOTH
# `--update` and `--check`. Reading from stdin puts no filename in the output at
# all (`<digest>  -`), so every path the enumerator accepts can actually be
# hashed, and a leading `-` in a name likewise stops being an operand. A file
# this shell cannot open fails the redirect, so the subshell still exits nonzero
# and the `|| return 1` below still fires.
sha256_of() {  # sha256_of <file>
    local out
    if command -v sha256sum >/dev/null 2>&1; then
        out="$(sha256sum < "$1")" || return 1
    elif command -v shasum >/dev/null 2>&1; then
        out="$(shasum -a 256 < "$1")" || return 1
    else
        # `-I`, never bare `python3`: this runs AFTER compute_lock has cd'd INTO the
        # tree being hashed, so a repo-local `hashlib.py` would be importable and
        # could forge every digest — changed files matching the old lock. Isolated
        # mode drops the script directory and PYTHONPATH from sys.path.
        out="$(_GI_FILE="$1" python3 -I -c \
          'import hashlib, os; print(hashlib.sha256(open(os.environ["_GI_FILE"], "rb").read()).hexdigest())')" || return 1
    fi
    out="${out%% *}"
    # An unreadable file must not degrade to an empty digest that both --check and
    # --update agree on — that agreement is a silent pass over a file nobody hashed.
    [[ "$out" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s' "$out"
}

# The enumeration, in one place so the newline count and the digest loop can never
# disagree about what is in scope. Run from inside <root>.
#
# `! -type d`, NOT `-type f`: `-type f` skips symlinks, and a symlink
# `hooks/gate-scripts/evil.sh -> /tmp/evil.sh` is executed by bash exactly like a
# regular file while appearing in neither the lock nor the recomputed listing —
# invisible to a diff of the two. Everything non-directory is enumerated and
# anything that is not a regular file is refused by name below.
#
# The ONE exemption is bytecode INSIDE a `__pycache__` directory. Python writes
# `lib/__pycache__/*.pyc` the first time a gate imports one of the locked
# modules — including while this suite runs — so locking it would make the check
# fail on an otherwise untouched tree.
#
# It is anchored by `-path`, not by `-name`. An unanchored `! -name '*.pyc'`
# matches a basename ANYWHERE in the locked trees, and that exempts the exact
# position that executes arbitrary code inside a blocking gate: four gates do
# `sys.path.insert(0, <lib dir>)` and then `import json, re, os`
# (check-design-document.sh, pre-implementation-gate.sh), and Python 3's
# SourcelessFileLoader imports a bare `.pyc` with NO `.py` beside it — so
# `hooks/gate-scripts/lib/json.pyc` shadows stdlib `json` at sys.path[0] and
# needs no matching mtime or size to do it. `python3 -I` does not help; `-I`
# drops PYTHONPATH and user-site, not an explicit sys.path.insert. Anchoring
# costs nothing: CPython 3 writes bytecode only into `__pycache__` (PEP 3147),
# never beside the source.
#
# The exemption is a FIXED pattern in this script, never a repo-controlled
# ignore list: a `.gitignore` entry removes nothing from this enumeration (so a
# gitignored `hooks/gate-scripts/lib/evil.sh` is still caught, and `git add -f`
# buys nothing), and widening it means editing this file in the reviewed diff.
# The exemption is bounded on BOTH ways a `.pyc` can arrive, because PEP 552
# makes an unvalidated one trivial: an UNCHECKED hash-based `.pyc` (flags bit 0
# set, bit 1 clear) is loaded with NO comparison to its source at all — not
# mtime, not size, not hash — so `lib/__pycache__/marker_ops.cpython-XXX.pyc`
# replaces the locked `marker_ops.py`'s behaviour while both `--check` and
# `--update` omit it. Through a PR: `tracked_bytecode` below refuses it by name.
# Dropped straight onto disk: `unvalidated_bytecode` below refuses it too (#797).
# That asymmetry WAS the gap — editing the locked `.py` is DETECTED, dropping
# the `.pyc` beside it was not, which is strictly the more useful move for the
# local-write attacker this lock exists to make noisy.
#
# Header flags alone are not enough. PEP 552's timestamp and checked-hash modes
# authenticate the SOURCE (mtime/size or a source hash), not the marshaled
# body: splicing a valid header onto malicious bytecode still loads, and
# `--check` would pass. So the classifier also compiles the sibling `.py` and
# requires the cache's body to match — which is exactly what a cache written by
# merely running the gates is, and what a forgery is not. Unchecked-hash is
# still refused by flags even when the body currently matches: CPython never
# writes that mode by default, and it would keep executing after every later
# edit to the locked source.
lockable_paths() {  # lockable_paths [find-args...]
    find "${LOCKED_DIRS[@]}" "${LOCKED_FILES[@]}" ! -type d ! -path "$PYC_EXEMPT_PATH" "$@"
}

# The ONE producer. `--check` and `--update` both call it, so the two can never
# drift into disagreeing about what the lock is supposed to contain.
#
# Enumerated from DISK, not `git ls-files`: the working tree is what executes.
# CLAUDE_PLUGIN_ROOT points at a checkout and the hooks run from those files, so
# an untracked `hooks/gate-scripts/lib/extra.sh` runs exactly like a tracked one
# and must show up as an unlocked file rather than be invisible.
compute_lock() {  # compute_lock <root>
    local base="$1" dir f first
    for dir in "${LOCKED_DIRS[@]}"; do
        [[ -d "$base/$dir" ]] || { printf 'gate-integrity: locked directory missing: %s\n' "$dir" >&2; return 1; }
    done
    # A deleted locked file must not read as "nothing to enumerate", and a DIRECTORY
    # in its place must not either: `! -type d` would drop an empty one from the
    # listing and enumerate a full one's children instead. A symlink passes here so it
    # is enumerated and then refused by name like any other non-regular file.
    for f in "${LOCKED_FILES[@]}"; do
        if [[ ! -L "$base/$f" && ! -f "$base/$f" ]]; then
            printf 'gate-integrity: locked file missing or not a regular file: %s\n' "$f" >&2
            return 1
        fi
    done
    # Node reads a locked .js as CommonJS or as an ES module from the NEAREST
    # package.json "type", so an unlocked one between the locked files and the root
    # changes how every locked byte runs without changing a digest. None exists; refuse
    # one appearing, and refuse a root package.json that turns on "type": "module".
    # Node also resolves the helpers at their PHYSICAL path, so the directories
    # holding them must be real directories, not symlinks to another package scope.
    for f in hooks scripts scripts/lib; do
        if [[ -L "$base/$f" ]]; then
            printf 'gate-integrity: %s is a symlink; the locked helpers would load from elsewhere\n' "$f" >&2
            return 1
        fi
    done
    # `CDPATH= cd -P --`: bare `cd` honours an exported CDPATH, so a relative --root
    # can resolve to a DIFFERENT tree than the one `lock_path` was built from — and cd
    # then ECHOES the path it chose, which would land in the captured listing. `--`
    # also stops a root named `-` being read as the previous-directory operand.
    CDPATH='' cd -P -- "$base" || return 1
    # LOCKED_FILES keep the listing non-empty, so the empty-lock refusal below no
    # longer catches a gate surface emptied out: refuse each empty directory here.
    for dir in "${LOCKED_DIRS[@]}"; do
        first="$(find "$dir" ! -type d ! -path "$PYC_EXEMPT_PATH" -print -quit)" \
            || { printf 'gate-integrity: could not enumerate the locked directories\n' >&2; return 1; }
        [[ -n "$first" ]] || { printf 'gate-integrity: locked directory holds no files: %s\n' "$dir" >&2; return 1; }
    done
    # No package.json between the locked files and the root, nor inside the locked
    # directories: one re-types every hook below it (CommonJS or ES module) without
    # changing a recorded digest. Names are compared NFD-normalized and case-folded,
    # so a spelling a case-insensitive or normalizing volume opens as package.json is
    # caught even on a volume that stores it apart. At the root only the real
    # package.json itself is spared.
    # shellcheck disable=SC2016  # python source, not a shell expansion
    if ! first="$(_GI_LOCKED_FILES="${LOCKED_FILES[*]}" python3 -I -c '
import os, sys, unicodedata
def key(name):
    # Format characters (category Cf) dropped too: HFS+ ignores them in a lookup.
    folded = unicodedata.normalize("NFD", unicodedata.normalize("NFD", name).casefold())
    return "".join(c for c in folded if unicodedata.category(c) != "Cf")
want = key("package.json")
hits = []
for d in (".", "hooks", "scripts", "scripts/lib"):
    # And a lookup by the volume itself, whatever folding it does.
    if d != "." and os.path.lexists(os.path.join(d, "package.json")):
        hits.append(os.path.join(d, "package.json"))
    for name in os.listdir(d):
        if key(name) == want and not (d == "." and name == "package.json"):
            hits.append(os.path.normpath(os.path.join(d, name)))
# Two names that fold to one key (#1387): a case-sensitive volume (CI) keeps them
# apart and certifies one, while a case-insensitive or normalizing checkout may open
# the other. Refused inside the locked directories and, on the way down to the locked
# surface, for any sibling of a path component it passes through.
# keep-simple(UPGRADE: compare disk and index names, testable with git update-index
# --add --cacheinfo, if a collapsed checkout must fail locally too): read from disk
# like the rest of the lock. A case-insensitive checkout holds one spelling, the one
# that runs there; a case-sensitive checkout of the same commit (CI) holds both and fails.
folds = []
def collide(d, names, only=None):
    seen = {}
    for n in sorted(names):
        k = key(n)
        if only is not None and k not in only:
            continue
        if k in seen:
            folds.append(os.path.normpath(os.path.join(d, seen[k])) + " and "
                         + os.path.normpath(os.path.join(d, n)) + " fold to one name on a case-insensitive checkout")
        else:
            seen[k] = n
onway = {}
for p in sys.argv[1:] + os.environ["_GI_LOCKED_FILES"].split():
    parts = p.split("/")
    for i, part in enumerate(parts):
        onway.setdefault("/".join(parts[:i]) or ".", set()).add(key(part))
for d, keys in sorted(onway.items()):
    collide(d, os.listdir(d), keys)
for top in sys.argv[1:]:
    for dirpath, dirnames, filenames in os.walk(top, onerror=lambda e: (_ for _ in ()).throw(e)):
        hits += [os.path.join(dirpath, n) for n in dirnames + filenames if key(n) == want]
        collide(dirpath, dirnames + filenames)
hits = [h + " would change how the locked hooks load" for h in hits]
# The extensionless stem of a locked helper: the hooks require("../lib/hook-flags"),
# and Node tries that name BEFORE adding .js, so a file there (any spelling the
# volume folds to it) is what would load. A directory there is harmless: Node
# tries name.js before directory resolution.
listed = {}
for f in os.environ["_GI_LOCKED_FILES"].split():
    d, b = os.path.split(f)
    d = d or "."  # a root-level entry has no directory part; os.listdir("") fails
    if d not in listed:  # one listing per directory, keyed once
        listed[d] = [(key(n), os.path.join(d, n)) for n in os.listdir(d)]
    stem = os.path.join(d, os.path.splitext(b)[0])
    # A lookup by the volume itself first, then every stored name it may fold.
    cands = [stem] if os.path.lexists(stem) else []
    cands += [p for k, p in listed[d] if k == key(os.path.splitext(b)[0])]
    for p in cands:
        if os.path.islink(p) or not os.path.isdir(p):
            hits.append(p + " would load in place of locked " + f)
            break
hits += folds
print(hits[0] if hits else "")
' "${LOCKED_DIRS[@]}")"; then
        printf 'gate-integrity: could not scan for package.json\n' >&2
        return 1
    fi
    if [[ -n "$first" ]]; then
        printf 'gate-integrity: %s\n' "$first" >&2
        return 1
    fi
    # The root package.json must be present (else Node keeps looking ABOVE the root)
    # and a regular file (a FIFO would hang the open below).
    # One open, then fstat on that descriptor: no window for a swap between the type
    # check and the read. O_NOFOLLOW refuses a symlink; O_NONBLOCK keeps a FIFO from
    # blocking the open, and fstat then refuses it.
    _GI_PKG="./package.json" python3 -I -c '
import json, os, stat, sys
fd = os.open(os.environ["_GI_PKG"], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
if not stat.S_ISREG(os.fstat(fd).st_mode):
    sys.exit(1)
def strict(c):  # NaN/Infinity: Python accepts them, Node refuses the whole manifest
    raise ValueError(c)
with os.fdopen(fd, "rb") as fh:
    raw = fh.read((1 << 20) + 1)  # bounded: a 1 MiB manifest is already absurd
if len(raw) > 1 << 20:
    sys.exit(3)
# Numbers stay strings: only "type" matters, and int() refuses over 4300 digits.
d = json.loads(raw.decode("utf-8-sig"), parse_constant=strict, parse_int=str, parse_float=str)  # Node accepts a BOM
sys.exit(0 if isinstance(d, dict) and d.get("type", "commonjs") == "commonjs" else 1)
' 2>/dev/null
    case $? in
        0) ;;
        3) printf 'gate-integrity: package.json is over 1 MiB, more than this check will parse\n' >&2
           return 1 ;;
        *) printf 'gate-integrity: package.json is missing, not a regular file, unreadable, or not "type": "commonjs"; the locked hooks would not load as recorded\n' >&2
           return 1 ;;
    esac

    # EVERY enumeration is captured and its status checked. `find` can emit a PARTIAL
    # listing and THEN exit nonzero — an unreadable or vanishing subtree does exactly
    # that — and with `pipefail` but no `set -e` a bare pipeline would swallow it:
    # --update would record the partial lock and --check would accept the same partial
    # tree. A listing this function cannot vouch for is not a listing.
    local n_lines n_paths listing
    n_lines="$(lockable_paths | wc -l | tr -d ' ')" \
        || { printf 'gate-integrity: could not enumerate the locked directories\n' >&2; return 1; }
    n_paths="$(lockable_paths -print0 | tr -dc '\0' | wc -c | tr -d ' ')" \
        || { printf 'gate-integrity: could not enumerate the locked directories\n' >&2; return 1; }
    # A path containing a NEWLINE would split one entry into two unhashable lines
    # that --check and --update agree on — a silent pass over a smuggled file. The
    # line count and the NUL-delimited count diverge exactly when one exists, so
    # compare them and fail closed rather than record the garbage.
    if [[ "$n_lines" != "$n_paths" ]]; then
        printf 'gate-integrity: a locked path contains a newline (%s lines vs %s paths)\n' \
            "$n_lines" "$n_paths" >&2
        return 1
    fi
    listing="$(lockable_paths | LC_ALL=C sort)" \
        || { printf 'gate-integrity: could not enumerate the locked directories\n' >&2; return 1; }

    # LF is not the only separator that splits a line. `str.splitlines()` also
    # splits on VT, FF, CR, FS, GS, RS and — decoded — NEL, LS and PS, and the auth
    # binder below parses this listing with it. A name carrying one keeps
    # n_lines == n_paths (the guard above only sees LF), yet
    # `<digest>  hooks/gate-scripts/x<VT><64 hex>  <locked>.py` splits into TWO
    # binder lines, the second a forged `computed` membership for a source the
    # classifier never hashed — which is the one thing that bind exists to refuse.
    # The same split also forges the `--GATE_INTEGRITY_AUTH_BIND--` separator
    # itself, and `.index()` takes the FIRST one. Refuse the NAME here instead:
    # then no parser downstream can be confused by one, and neither the binder
    # nor the classifier has to carry half of the argument.
    #
    # Split on b"\n" only, which is exact BECAUSE the count guard above already
    # proved no path holds an LF — keep that ordering. One pass over the captured
    # listing, not one interpreter per path: at 67 locked files the per-path form
    # cost 1.2s of a 1.6s `--check`. `-I` for the reason sha256_of documents: this
    # runs after the `cd` into the tree being hashed.
    if ! printf '%s' "$listing" | python3 -I -c '
import os, sys
for raw in sys.stdin.buffer.read().split(b"\n"):
    if not raw:
        continue
    p = os.fsdecode(raw)
    if p.splitlines() != [p]:
        sys.stderr.write(
            "gate-integrity: a locked path contains a line-break character: %s\n" % p
        )
        raise SystemExit(1)
'; then
        return 1
    fi

    # Paths stay repo-relative so a lock recorded here verifies in any checkout.
    local digest
    while IFS= read -r f; do
        # `<<<` on an empty listing still yields one empty line — the caller's
        # empty-listing refusal is what reports that, with the right message.
        [[ -z "$f" ]] && continue
        if [[ -L "$f" || ! -f "$f" ]]; then
            printf 'gate-integrity: not a regular file (symlinks and special files are not lockable): %s\n' "$f" >&2
            return 1
        fi
        digest="$(sha256_of "$f")" || {
            printf 'gate-integrity: could not hash: %s\n' "$f" >&2
            return 1
        }
        printf '%s  %s\n' "$digest" "$f"
    done <<< "$listing"
}

# The other half of the `.pyc` exemption: anything the exemption skips must not be
# able to arrive through a PR. Asked of the INDEX, not the worktree — a `.pyc` is a
# build artifact, and a tracked one is a deliberate act, never a side effect of
# running a gate. A non-repo `--root` (the test fixtures) has no index to ask, which
# is why this is a separate check rather than a condition inside the enumeration.
# The tracked-bytecode check is the only cover against a TRACKED .pyc (the untracked
# ones are `unvalidated_bytecode`'s, below), and the digest omits both.
# Four shapes were tried to decide "is there an index to ask", and each INFERRED the
# answer, leaving a hole:
#   - probe-only read EVERY rev-parse failure as "not a repository", so an absent git
#     binary or unreadable metadata silently skipped the check;
#   - marker-only (`[[ -e "$root/.git" ]]`) missed a queryable work tree with no `.git`
#     of its own — a root BELOW the repository top level — and `-e` follows a symlink,
#     so it was also false for the dangling `.git` that IS the broken-metadata case;
#   - probe-then-marker fell through for a root below the top level when git was
#     missing: probe fails, `$root/.git` legitimately absent, else branch disables it;
#   - adding a `git --version` guard only proves git STARTS. For a root below the top
#     level the metadata lives in an ANCESTOR, so corrupt, unreadable or
#     ownership-rejected (`safe.directory`) state fails rev-parse with no `.git` here
#     to notice — indistinguishable, by inference, from a plain non-repository.
# Inference cannot separate "not a repository" from "a repository I could not
# classify", so it is not used: a queryable repository is REQUIRED, and every
# rev-parse failure blocks. The test fixtures `git init` for this reason.
#
# No sentinel on `tracked_pyc` either: `${tracked_pyc+x}` would have trusted INHERITED
# shell state, so an exported `tracked_pyc=""` made a detected repository skip the
# query entirely.
#
# Both queries run through `git_clean`, never bare `git`. A successful `ls-files` is
# only proof of a real index if the environment did not choose the index: with
# `GIT_INDEX_FILE` pointing at a nonexistent path, `rev-parse --git-dir` still
# succeeds and `ls-files` returns EMPTY with exit 0 — a clean bill of health for a
# query that read nothing, and every `__pycache__/*.pyc` then stays exempt. Gate env
# is repo-injectable through a committed settings.json `env` block (#325 / ADR 0016),
# so the location-selecting variables are stripped for these two calls.
git_clean() {  # git_clean <args...> — git with the repo-selecting env stripped
    env -u GIT_INDEX_FILE -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR \
        -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
        -u GIT_CEILING_DIRECTORIES -u GIT_DISCOVERY_ACROSS_FILESYSTEM \
        -u GIT_NAMESPACE -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_SYSTEM \
        -u GIT_LITERAL_PATHSPECS -u GIT_GLOB_PATHSPECS -u GIT_NOGLOB_PATHSPECS \
        -u GIT_ICASE_PATHSPECS \
        git "$@"
}

# Tracked bytecode, from the index AND from HEAD. Both, because each alone is empty in
# a state the other is not: `ls-files` treats a MISSING `.git/index` as an empty index
# and exits 0 (delete it and the check goes vacuous), while a fresh repository has no
# HEAD at all.
#
# Pathspecs are DIRECTORIES, never `*.pyc` — a glob pathspec is read literally under
# GIT_LITERAL_PATHSPECS / GIT_NOGLOB_PATHSPECS, so it would match nothing and exit 0.
# Output is `-z`: git's default listing C-QUOTES a path containing a newline or a
# non-printable byte, so such a name ends in a QUOTE and a `\.pyc$` match on it fails —
# a tracked file slipping past on the strength of its own name. NUL delimiting emits
# the raw bytes and needs no unquoting. The suffix test is case-folded for the same
# reason the containment suite folds: this filesystem is case-insensitive, so `MOD.PYC`
# loads as `mod.pyc`.
tracked_bytecode() {  # tracked_bytecode <root> — prints paths, nonzero on query failure
    local r="$1" tmp f head_ref probe_rc
    # The HEAD half is gated on HEAD RESOLVING, not on the repository having commits
    # SOMEWHERE. `rev-list -n1 --all` answered the second question and was read as the
    # first: on a legitimate orphan branch (`git switch --orphan fresh`) another ref
    # still carries commits while this HEAD is unborn, so `--all` came back nonempty
    # and `ls-tree ... HEAD` died with "Not a valid object name HEAD" — failing both
    # `--check` and `--update` on a perfectly queryable repository.
    #
    # `rev-parse -q --verify HEAD` asks about HEAD itself and still separates the two
    # outcomes the old probe was chosen to separate: exit 1 is "HEAD does not resolve"
    # (nothing to read), and any OTHER nonzero — an unreadable `packed-refs`, a
    # malformed HEAD — is a real failure that must not be swallowed.
    #
    # Deliberately plain `HEAD`, never `HEAD^{commit}`: the peel form ALSO exits 1
    # when the ref resolves but its object is missing, which would turn a corrupt
    # repository into a silent skip. The plain form resolves there (exit 0), reaches
    # `ls-tree`, and fails loudly.
    #
    # Exit 1 is not exclusively "unborn" — an unreadable LOOSE `refs/heads` also
    # yields it. That is not a regression: `rev-list -n1 --all` returned exit 0 with
    # EMPTY output in the same state, so it skipped the HEAD half there too. The
    # index half below still runs, and `rev-parse --git-dir` has already passed.
    head_ref="$(git_clean -C "$r" rev-parse -q --verify HEAD)" || {
        probe_rc=$?
        [[ $probe_rc -eq 1 ]] || return 1
        head_ref=""
    }
    tmp="$(mktemp)" || return 1
    if ! git_clean -C "$r" ls-files -z -- "${LOCKED_DIRS[@]}" > "$tmp"; then
        rm -f "$tmp"; return 1
    fi
    if [[ -n "$head_ref" ]]; then
        if ! git_clean -C "$r" ls-tree -r -z --name-only HEAD -- "${LOCKED_DIRS[@]}" >> "$tmp"; then
            rm -f "$tmp"; return 1
        fi
    fi
    # Captured, not streamed: `rm` and a trailing `return 0` would OVERWRITE the
    # pipeline status, so a decode or sort failure with no output would leave the
    # caller holding an empty result and accepting tracked bytecode — the fail-open
    # this whole function exists to prevent.
    local found
    if ! found="$(while IFS= read -r -d '' f; do
                      # `(pattern)` form: inside `$( )` an unbalanced `)` ends the
                      # substitution, so the case arm must open its own paren.
                      case "$f" in (*.[pP][yY][cC]) printf '%s\n' "$f" ;; esac
                  done < "$tmp" | LC_ALL=C sort -u)"; then
        rm -f "$tmp"; return 1
    fi
    rm -f "$tmp"
    printf '%s' "$found"
}

# The UNTRACKED half of the same exemption (#797). Trackedness covers a `.pyc`
# that arrives through a PR; one dropped straight onto disk is neither hashed nor
# refused, so it produces no lock diff at all. Classified from DISK for the same
# reason the digest is: the working tree is what executes.
#
# Two independent refusals, both required:
#   1. PEP 552 flags at bytes 4-8 (little-endian): `flags & 3 == 1` is the
#      UNCHECKED hash-based cache — loaded with no source comparison at all.
#   2. Body match: the bytes after the 16-byte header must equal a
#      compile of the sibling `.py` under an allowlisted co_filename
#      (in-memory SourceFileLoader.source_to_code, compare marshal
#      bodies). Timestamp and checked-hash modes only authenticate the
#      source's metadata/hash, so a spliced header+malicious-body cache
#      would otherwise pass.
#
# Everything else under the exemption is refused too, not skipped: a header this
# cannot read, a file too short to hold one, a missing/unreadable sibling source,
# a body that will not marshal, and a SYMLINK (`compute_lock` refuses those
# everywhere else in the locked trees, and CPython never writes one into
# `__pycache__`). The exempt set is the one place nothing is hashed, so "could
# not prove it is the locked source's bytecode" has to mean refuse.
unvalidated_bytecode() {  # unvalidated_bytecode <root> — prints offenders, nonzero on failure
    # Stream find's NUL listing straight into the classifier — never mktemp and
    # reopen by name (the lock-write path already documents that TOCTOU). A bare
    # pipeline exit would mask compute_lock's enumeration guard as a classifier
    # failure; PIPESTATUS[0] keeps #742's "lists then exits nonzero" message.
    # The Python reader bounds the stream at 8 MiB so a tree of tiny .pyc paths
    # cannot OOM the gate.
    (
        CDPATH='' cd -P -- "$1" || exit 1
        local find_rc py_rc pipe_rc
        # `! -type d` mirrors lockable_paths: a DIRECTORY named `x.pyc` inside
        # `__pycache__` is not lockable and not importable, and opening it would
        # report a false offender.
        # Never marshal.loads attacker .pyc bodies. Authenticate by compiling the
        # trusted sibling bytes in-memory the same way py_compile does
        # (SourceFileLoader.source_to_code) under each allowlisted co_filename,
        # then comparing marshal bodies after the 16-byte header. That covers
        # code, consts (incl. signed zero / sharing), line tables, and
        # co_filename without deserializing the candidate or writing a temp
        # source an adversary could mutate. Optimize level comes from the
        # PEP 3147 name (`.opt-N`), not from this interpreter. Trees using
        # -X no_debug_ranges must clear __pycache__ before --check.
        # shellcheck disable=SC2016  # python source, not a shell expansion
        find "${LOCKED_DIRS[@]}" ! -type d -path "$PYC_EXEMPT_PATH" -print0 \
        | python3 -I -c '
import hashlib, importlib.machinery, importlib.util, os, re, sys, warnings
# source_to_code may emit SyntaxWarning while still succeeding; filtered so a
# passing check stays quiet (stderr is replayed, not part of the verdict).
warnings.filterwarnings("ignore", category=DeprecationWarning)
warnings.filterwarnings("ignore", category=SyntaxWarning)

HEADER = 16
_MAX_PYC_BYTES = 8 * 1024 * 1024
_MAX_SRC_BYTES = _MAX_PYC_BYTES
_MAX_LISTING_BYTES = _MAX_PYC_BYTES
# Listing bytes alone do not bound classifier work: many caches can share one
# large sibling (or many unique siblings). Cap path count, unique compile
# input, and unique inode I/O so a tree inside the listing bound cannot
# exhaust CPU/memory via retags or hardlinks of the same source.
_MAX_PYC_PATHS = 4096
_MAX_TRUSTED_COMPILE_BYTES = 32 * 1024 * 1024
_MAX_IO_BYTES = 64 * 1024 * 1024
_trusted_memo = {}
_trusted_compile_bytes = 0
_inode_bytes = {}
_inode_digest = {}
# Hardlinks make the per-inode I/O budget free to multiply: 4096 aliases of ONE
# valid near-8-MiB cache stay inside the path, I/O and compile bounds while every
# alias re-hashes and re-compares the same bytes. Memoize the classification work
# on the inode too, not just the read, so aliasing cannot stall a blocking gate.
_body_memo = {}
_io_bytes = 0
_pyc_paths = 0
_offenders = []
_auth_recs = []

def read_nofollow(path, max_bytes):
    global _io_bytes
    flags = os.O_RDONLY
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    # O_NONBLOCK: a FIFO/socket planted as *.pyc must not block the gate.
    if hasattr(os, "O_NONBLOCK"):
        flags |= os.O_NONBLOCK
    fd = os.open(path, flags)
    try:
        st = os.fstat(fd)
        import stat as _stat
        if _stat.S_ISLNK(st.st_mode):
            raise OSError(0, "symlink")
        if not _stat.S_ISREG(st.st_mode):
            raise OSError(0, "not a regular file")
        if st.st_size > max_bytes:
            raise OSError(0, "too large")
        key = (st.st_dev, st.st_ino)
        cached = _inode_bytes.get(key)
        if cached is not None:
            if len(cached) > max_bytes:
                raise OSError(0, "too large")
            return cached, _inode_digest[key], key
        chunks = []
        left = st.st_size
        while left > 0:
            chunk = os.read(fd, left)
            if not chunk:
                raise OSError(0, "size changed underfoot")
            chunks.append(chunk)
            left -= len(chunk)
        if os.read(fd, 1):
            raise OSError(0, "size changed underfoot")
        data = b"".join(chunks)
        if _io_bytes + len(data) > _MAX_IO_BYTES:
            sys.stderr.write(
                "gate-integrity: FAIL — classifier I/O exceeds %d-byte bound\n"
                % _MAX_IO_BYTES
            )
            raise SystemExit(1)
        # Charge and memoize by inode so retagged/hardlinked caches cannot
        # re-read or re-hash the same sibling thousands of times.
        _io_bytes += len(data)
        digest = hashlib.sha256(data).digest()
        _inode_bytes[key] = data
        _inode_digest[key] = digest
        return data, digest, key
    finally:
        os.close(fd)

def allowed_filenames(src):
    # Exact lexical allowlist — not realpath-of-anything. That rejects ./ ../
    # spellings, hardlink aliases, and paths reached through a symlinked parent
    # while still accepting the relative source_from_cache name and the
    # absolute / realpath spellings CPython embeds. The macOS /private alias is
    # added only when that spelling exists and resolves to the same source.
    names = {src, os.path.abspath(src), os.path.realpath(src)}
    out = set()
    for n in names:
        n = os.path.normpath(n)
        out.add(n)
        if n.startswith("/private/"):
            alt = "/" + n[len("/private/"):]
            try:
                if os.path.exists(alt) and os.path.realpath(alt) == os.path.realpath(n):
                    out.add(os.path.normpath(alt))
            except OSError:
                pass
        elif n.startswith("/") and not n.startswith("/private/"):
            alt = os.path.normpath("/private" + n)
            try:
                if os.path.exists(alt) and os.path.realpath(alt) == os.path.realpath(n):
                    out.add(alt)
            except OSError:
                pass
    return out

def trusted_bodies(src_bytes, names, optimize):
    # Compile the immutable src_bytes snapshot in-memory — never stage it on a
    # named path a same-UID writer could open and mutate. Serialize with the
    # same helper py_compile uses so marshal FLAG_REF matches on-disk caches.
    import importlib._bootstrap_external as _be
    loader = importlib.machinery.SourceFileLoader("<gate-integrity>", "<memory>")
    # Keep every code object alive until dumps finish; marshal FLAG_REF bits
    # are refcount-sensitive and a single-ref dump can diverge from py_compile.
    codes = [
        loader.source_to_code(src_bytes, name, _optimize=optimize)
        for name in names
    ]
    return [_be._code_to_timestamp_pyc(code)[HEADER:] for code in codes]

def optimize_level(path):
    m = re.search(r"\.opt-(\d+)\.pyc$", path, re.IGNORECASE)
    return int(m.group(1)) if m else 0

def iter_nul_paths(max_bytes):
    pending = b""
    total = 0
    while True:
        chunk = sys.stdin.buffer.read(65536)
        if not chunk:
            break
        total += len(chunk)
        if total > max_bytes or len(pending) + len(chunk) > max_bytes:
            raise OSError(0, "listing too large")
        pending += chunk
        while True:
            i = pending.find(b"\0")
            if i < 0:
                break
            yield pending[:i]
            pending = pending[i + 1:]
    if pending:
        yield pending

try:
    for raw in iter_nul_paths(_MAX_LISTING_BYTES):
        if not raw:
            continue
        _pyc_paths += 1
        if _pyc_paths > _MAX_PYC_PATHS:
            sys.stderr.write(
                "gate-integrity: FAIL — exempt bytecode path count exceeds %d bound\n"
                % _MAX_PYC_PATHS
            )
            raise SystemExit(1)
        p = os.fsdecode(raw)
        # Any splitlines() separator (not only LF/CR) or auth framing token in a
        # path would let an offender forge the stdout auth frame; refuse before
        # classify/print. splitlines() matches the auth parsers below.
        if (p.splitlines() != [p]) or ("###GATE_INTEGRITY_AUTH_V1" in p):
            _offenders.append(
                "<unsafe-exempt-path>  (path contains newline or auth framing token)"
            )
            continue
        try:
            data, pyc_digest, pyc_key = read_nofollow(p, _MAX_PYC_BYTES)
        except OSError as exc:
            import errno as _errno
            msg = exc.strerror or str(exc)
            if "too large" in msg:
                _offenders.append(p + "  (exceeds %d-byte classifier bound)" % _MAX_PYC_BYTES)
            elif "symlink" in msg or getattr(exc, "errno", None) in (_errno.ELOOP, getattr(_errno, "EMLINK", -1)):
                _offenders.append(p + "  (symlink — CPython never writes one into __pycache__)")
            elif "not a regular file" in msg:
                _offenders.append(p + "  (not a regular file — CPython never writes one into __pycache__)")
            else:
                _offenders.append(p + "  (unreadable: %s)" % msg)
            continue
        if len(data) < HEADER:
            _offenders.append(p + "  (too short to hold a PEP 552 header)")
            continue
        flags = int.from_bytes(data[4:8], "little")
        if flags & 3 == 1:
            _offenders.append(p + "  (PEP 552 UNCHECKED hash-based: never validated against its source)")
            continue
        # Foreign-magic caches cannot be authenticated against this interpreter.
        # Skipping them would reopen #797 whenever a gate later resolves a different
        # python3 from PATH that CAN load the planted cache.
        if data[:4] != importlib.util.MAGIC_NUMBER:
            _offenders.append(p + "  (foreign-interpreter cache cannot be authenticated)")
            continue
        try:
            src = importlib.util.source_from_cache(p)
        except ValueError:
            _offenders.append(p + "  (not a PEP 3147 cache name — no sibling source to authenticate against)")
            continue
        if not src:
            _offenders.append(p + "  (no regular sibling source to authenticate against)")
            continue
        try:
            src_bytes, src_digest, _src_key = read_nofollow(src, _MAX_SRC_BYTES)
        except OSError as exc:
            msg = exc.strerror or str(exc)
            if "too large" in msg:
                _offenders.append(p + "  (sibling source exceeds %d-byte classifier bound)" % _MAX_SRC_BYTES)
            else:
                _offenders.append(p + "  (no regular sibling source to authenticate against)")
            continue
        names = allowed_filenames(src)
        optimize = optimize_level(p)
        memo_key = (src_digest, frozenset(names), optimize)
        if memo_key not in _trusted_memo:
            # trusted_bodies compiles once per allowlisted co_filename, so charge
            # source bytes * name count — not a single pass — against the budget.
            compile_charge = len(src_bytes) * max(len(names), 1)
            if _trusted_compile_bytes + compile_charge > _MAX_TRUSTED_COMPILE_BYTES:
                sys.stderr.write(
                    "gate-integrity: FAIL — trusted sibling compile input exceeds %d-byte bound\n"
                    % _MAX_TRUSTED_COMPILE_BYTES
                )
                raise SystemExit(1)
            # Charge and memoize before/through failure so a syntax-error source
            # cannot be recompiled unpaid across thousands of cache paths.
            _trusted_compile_bytes += compile_charge
            try:
                _trusted_memo[memo_key] = ("ok", trusted_bodies(src_bytes, names, optimize))
            except Exception as exc:
                _trusted_memo[memo_key] = ("err", exc.__class__.__name__)
        kind, payload = _trusted_memo[memo_key]
        if kind != "ok":
            _offenders.append(p + "  (trusted sibling source failed to compile: %s)" % payload)
            continue
        # memoryview: a plain `data[HEADER:]` COPIES the body once per alias.
        # The memo covers the compare itself, which is O(size) precisely when it
        # succeeds — the aliased-valid-cache case.
        _body_key = (pyc_key, memo_key)
        _matched = _body_memo.get(_body_key)
        if _matched is None:
            _matched = memoryview(data)[HEADER:] in payload
            _body_memo[_body_key] = _matched
        if not _matched:
            _offenders.append(p + "  (bytecode body does not match a compile of the locked source beside it)")
            continue
        # Record source + cache digests for the shell bind below (stdout-framed
        # after the loop so no named tempfile or cross-process pipe FD is needed).
        # read_nofollow already hashed both, once per inode — re-hashing here is
        # what let aliases multiply the work past the byte budgets.
        _auth_recs.append((src_digest.hex(), src, pyc_digest.hex(), p))

    if _offenders:
        for _line in _offenders:
            print(_line)
    elif _auth_recs:
        # Distinctive framing: offender lines are "path  (reason)" and never use
        # this exact token as the sole line content from the classifier itself.
        print("###GATE_INTEGRITY_AUTH_V1###")
        for _sh, _sp, _ph, _pp in _auth_recs:
            print("%s  %s" % (_sh, _sp))
            print("%s  %s" % (_ph, _pp))
        print("###GATE_INTEGRITY_AUTH_V1_END###")
except OSError as exc:
    msg = exc.strerror or str(exc)
    if "listing too large" in msg:
        sys.stderr.write("gate-integrity: FAIL — exempt bytecode listing exceeds 8 MiB bound\n")
        raise SystemExit(1)
    raise
'
        # Snapshot in one assignment: each ${PIPESTATUS[n]} read is itself a
        # command that resets the array under bash, which would unbound [1]
        # under `set -u`. `local` is also a command — declare pipe_rc above.
        pipe_rc=("${PIPESTATUS[@]}")
        find_rc=${pipe_rc[0]}
        py_rc=${pipe_rc[1]:-1}
        # find 141 (SIGPIPE) is only the classifier closing stdin early when the
        # classifier ALSO failed (e.g. 8 MiB listing bound). A PATH-shimmed find
        # that emits a partial listing and exits 141 while Python reaches EOF
        # successfully must still refuse — otherwise omitted bytecode is trusted.
        if [[ "$find_rc" -ne 0 ]]; then
            if [[ "$find_rc" -eq 141 && "$py_rc" -ne 0 ]]; then
                exit "$py_rc"
            fi
            printf 'gate-integrity: could not enumerate the locked directories\n' >&2
            exit 1
        fi
        exit "$py_rc"
    )
}

tracked_pyc=""
if ! rev_parse_err="$(git_clean -C "$root" rev-parse --git-dir 2>&1)"; then
    printf 'gate-integrity: FAIL — no queryable git repository at %s\n' "$root" >&2
    printf '  %s\n' "$rev_parse_err" >&2
    printf '  Bytecode is exempt from the digest, so the git index is the only cover\n' >&2
    printf '  against a TRACKED one:\n' >&2
    printf '  a missing git, corrupt or unreadable metadata (including in an ANCESTOR),\n' >&2
    printf '  a safe.directory rejection, and a plain non-repository are not\n' >&2
    printf '  distinguishable here, so all of them refuse rather than skip the check.\n' >&2
    exit 1
fi
# stderr captures live in a private `mktemp -d` directory: a bare `mktemp` name
# reopened by `2>` is the race the lock-write path below documents. Pinned to the
# sticky, root-owned /tmp rather than caller-selected TMPDIR: under a parent the
# caller owns, the 0700 dir itself can be renamed away and swapped for one holding
# a symlink that `2>` then truncates through.
_err_dir="$(mktemp -d /tmp/gate-integrity.XXXXXX)" || { printf 'gate-integrity: FAIL — could not create a tempdir\n' >&2; exit 1; }
trap 'rm -rf "$_err_dir"' EXIT
# An UNQUERYABLE index or HEAD fails CLOSED for the same reason.
# stdout only (#865): stdout is exclusively the offender list, so folding stderr in
# made any xtrace line a "tracked" offender. stderr is captured and replayed instead,
# and a git diagnostic on a SUCCESSFUL query still fails closed: git reports some
# degraded state at warning level with exit 0, and the listing is the only cover.
# Positive prefixes, so xtrace (PS4-prefixed) is never mistaken for one; LC_ALL=C
# keeps git's diagnostics untranslated (`avertissement :` would slip past them).
_tlb_rc=0
tracked_pyc="$(LC_ALL=C tracked_bytecode "$root" 2>"$_err_dir/tracked.err")" || _tlb_rc=$?
cat "$_err_dir/tracked.err" >&2
if [[ "$_tlb_rc" -ne 0 ]]; then
    printf 'gate-integrity: FAIL — could not query git for tracked bytecode (git error above)\n' >&2
    exit 1
fi
_diag_rc=0
grep -qE '^(warning|error|fatal):' "$_err_dir/tracked.err" || _diag_rc=$?
if [[ "$_diag_rc" -eq 0 ]]; then
    printf 'gate-integrity: FAIL — git reported a diagnostic while listing tracked bytecode (above);\n' >&2
    printf '  a degraded listing can omit a tracked .pyc, so this refuses rather than trusts it.\n' >&2
    exit 1
elif [[ "$_diag_rc" -ne 1 ]]; then
    # grep exit 2+ (unreadable capture, I/O error) is "unknown", not "no diagnostic".
    printf 'gate-integrity: FAIL — could not scan the tracked-bytecode stderr capture\n' >&2
    exit 1
fi
if [[ -n "$tracked_pyc" ]]; then
    printf 'gate-integrity: FAIL — bytecode is TRACKED under a locked directory:\n' >&2
    # Quoted, line-wise: an unquoted expansion would GLOB a path containing `*`.
    while IFS= read -r _pyc; do printf '  %s\n' "$_pyc" >&2; done <<< "$tracked_pyc"
    printf '  A .pyc is exempt from the digest, so a tracked one executes unlocked —\n' >&2
    printf '  PEP 552 unchecked hash-based bytecode is not validated against its source\n' >&2
    printf '  at all. Remove it from the index (git rm --cached) and keep it ignored.\n' >&2
    exit 1
fi

# Same refusal, for the bytecode no index can see. Placed AFTER the tracked check so
# a tracked offender still reports as TRACKED, and BEFORE the mode dispatch so
# `--update` cannot record a lock over a tree holding one.
# Auth digests are framed on the classifier's stdout (no named tempfile / no
# cross-process pipe FD). Offenders and auth framing are mutually exclusive.
_auth_blob=""
# stderr kept OUT of the verdict for the reason the tracked query is (#865): folded
# in, an xtrace line read as an offender.
_cls_err="$_err_dir/classifier.err"
if ! _cls_out="$(unvalidated_bytecode "$root" 2>"$_cls_err")"; then
    _cls_out+="$(<"$_cls_err")"
    # Enumeration failures already carry compute_lock's message; pass them
    # through so #797 cannot rename the #742 find-status guard.
    if [[ "$_cls_out" == *"could not enumerate the locked directories"* ]]; then
        printf '%s\n' "$_cls_out" >&2
    else
        printf 'gate-integrity: FAIL — could not classify the exempt bytecode:\n' >&2
        printf '  %s\n' "$_cls_out" >&2
    fi
    exit 1
fi
cat "$_cls_err" >&2
_auth_start="###GATE_INTEGRITY_AUTH_V1###"
_auth_end="###GATE_INTEGRITY_AUTH_V1_END###"
if [[ -n "$_cls_out" && "$_cls_out" == "$_auth_start"$'\n'* && "$_cls_out" == *$'\n'"$_auth_end" ]]; then
    # Byte-length bound (wc -c), not ${#var} character count.
    _cls_bytes="$(printf '%s' "$_cls_out" | wc -c | tr -d ' ')"
    if [[ "$_cls_bytes" -gt $((8 * 1024 * 1024)) ]]; then
        printf 'gate-integrity: FAIL — bytecode auth digest record exceeds 8 MiB bound\n' >&2
        exit 1
    fi
    _auth_blob="$(printf '%s\n' "$_cls_out" | AUTH_START="$_auth_start" AUTH_END="$_auth_end" python3 -I -c '
import os, sys
start, end = os.environ["AUTH_START"], os.environ["AUTH_END"]
lines = sys.stdin.read().splitlines()
if len(lines) < 2 or lines[0] != start or lines[-1] != end:
    raise SystemExit(2)
body = lines[1:-1]
if len(body) % 2 != 0:
    raise SystemExit(2)
sys.stdout.write("\n".join(body))
if body:
    sys.stdout.write("\n")
')" || { printf 'gate-integrity: FAIL — malformed bytecode auth digest record\n' >&2; exit 1; }
    unvalidated_pyc=""
elif [[ -n "$_cls_out" ]]; then
    unvalidated_pyc="$_cls_out"
else
    unvalidated_pyc=""
fi
if [[ -n "$unvalidated_pyc" ]]; then
    printf 'gate-integrity: FAIL — unvalidated bytecode under a locked directory:\n' >&2
    # Quoted, line-wise: an unquoted expansion would GLOB a path containing `*`.
    while IFS= read -r _pyc; do printf '  %s\n' "$_pyc" >&2; done <<< "$unvalidated_pyc"
    printf '  A .pyc is exempt from the digest only while its body matches a compile of\n' >&2
    printf '  the locked source beside it (and is not an unchecked-hash cache), so these\n' >&2
    printf '  execute unlocked. Bytecode is regenerable: delete the files above (the\n' >&2
    printf '  next import rewrites them).\n' >&2
    exit 1
fi

lock_path="$root/$LOCK_NAME"

# The lock is a TRACKED file, so a PR controls what it is — including making it a
# symlink. `>` follows one, which would turn the documented `--update` into an
# arbitrary write against any target the operator can write (`~/.ssh/authorized_keys`,
# a shell rc). Reading through one is the mirror problem: the lock a check verifies
# against would come from outside the tree. Refuse it in both modes; a regular file or
# nothing are the only two states this tool handles.
if [[ -L "$lock_path" ]]; then
    printf 'gate-integrity: %s is a symlink — refusing to read or write through it\n' "$LOCK_NAME" >&2
    exit 1
fi
if [[ -e "$lock_path" && ! -f "$lock_path" ]]; then
    printf 'gate-integrity: %s is not a regular file\n' "$LOCK_NAME" >&2
    exit 1
fi

# Shared content snapshot for --update write and --check compare, and for binding
# bytecode auth digests to the same bytes the lock hashes.
computed="$(compute_lock "$root")" || exit 1
if [[ -z "$computed" ]]; then
    if [[ "$mode" == "update" ]]; then
        printf 'gate-integrity: refusing to record an EMPTY lock (the locked directories hold no files)\n' >&2
    else
        printf 'gate-integrity: FAIL — the locked directories hold no files\n' >&2
    fi
    exit 1
fi
# Every source used to accept a .pyc must still be what compute_lock hashed, and
# every accepted cache must still be the bytes that passed classification.
# One Python pass (not per-record grep) keeps work inside the classifier bounds.
if [[ -n "$_auth_blob" ]]; then
    # Records travel on stdin (not the environment) so an 8 MiB auth blob cannot
    # hit ARG_MAX; one Python pass avoids per-record grep.
    # shellcheck disable=SC2016  # python source, not a shell expansion
    {
        printf '%s\n' "$computed"
        printf '%s\n' '--GATE_INTEGRITY_AUTH_BIND--'
        printf '%s' "$_auth_blob"
        # Ensure the auth section ends with a newline so splitlines keeps the last record.
        [[ "$_auth_blob" == *$'\n' ]] || printf '\n'
    } | ROOT="$root" python3 -I -c '
import hashlib, os, stat, sys

def fail(msg):
    sys.stderr.write(msg + "\n")
    raise SystemExit(1)

# split("\n"), never splitlines(): compute_lock frames this on LF alone, and
# splitlines() ALSO breaks on VT/FF/CR/FS/GS/RS/NEL/LS/PS — one such name would
# split its own line into a forged `computed` membership, or forge the separator
# below (`.index()` takes the FIRST). compute_lock refuses those names outright;
# parsing exactly is the second half of that invariant, kept here so the binder
# does not depend on the enumerator to be unambiguous. The trailing "" from the
# final newline never reaches `computed` (it sits after the separator) and is
# filtered out of the record list.
raw = sys.stdin.read().split("\n")
try:
    sep = raw.index("--GATE_INTEGRITY_AUTH_BIND--")
except ValueError:
    fail("gate-integrity: FAIL — malformed bytecode auth digest record")
computed = set(raw[:sep])
lines = [ln for ln in raw[sep + 1:] if ln]
root = os.environ["ROOT"]
# Match the classifier: charge unique-inode re-reads so hardlinked aliases of one
# near-8-MiB cache cannot multiply into multi-GiB bind I/O. Per-file reads stay
# capped at 8 MiB (individual); cumulative unique-inode bytes at 64 MiB.
_MAX_BIND_IO = 64 * 1024 * 1024
_inode_digest = {}
_io_bytes = 0
if len(lines) % 2 != 0:
    fail("gate-integrity: FAIL — truncated bytecode auth digest record")
for i in range(0, len(lines), 2):
    src_line, pyc_line = lines[i], lines[i + 1]
    for line in (src_line, pyc_line):
        if "  " not in line:
            fail("gate-integrity: FAIL — malformed bytecode auth digest record")
        hx, path = line.split("  ", 1)
        if len(hx) != 64 or any(c not in "0123456789abcdef" for c in hx) or not path or hx == path:
            fail("gate-integrity: FAIL — malformed bytecode auth digest record")
        # A record path must be one line by str.splitlines() too, not just by LF:
        # the membership compare below is exact-string, so a path that splits
        # under either rule cannot be reasoned about here.
        if path.splitlines() != [path]:
            fail("gate-integrity: FAIL — unsafe path in bytecode auth digest record")
    sh, sp = src_line.split("  ", 1)
    ph, pp = pyc_line.split("  ", 1)
    if src_line not in computed:
        fail("gate-integrity: FAIL — sibling source changed underfoot during bytecode auth: %s" % sp)
    path = os.path.join(root, pp)
    try:
        flags = os.O_RDONLY
        if hasattr(os, "O_NOFOLLOW"):
            flags |= os.O_NOFOLLOW
        if hasattr(os, "O_NONBLOCK"):
            flags |= os.O_NONBLOCK
        fd = os.open(path, flags)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise OSError("not regular")
            if st.st_size > 8 * 1024 * 1024:
                raise OSError("too large")
            key = (st.st_dev, st.st_ino)
            cached = _inode_digest.get(key)
            if cached is not None:
                data, digest_hex = cached
            else:
                chunks = []
                left = st.st_size
                while left > 0:
                    chunk = os.read(fd, left)
                    if not chunk:
                        raise OSError("size changed")
                    chunks.append(chunk)
                    left -= len(chunk)
                if os.read(fd, 1):
                    raise OSError("size changed")
                data = b"".join(chunks)
                if _io_bytes + len(data) > _MAX_BIND_IO:
                    fail("gate-integrity: FAIL — bytecode auth bind I/O exceeds %d-byte bound" % _MAX_BIND_IO)
                _io_bytes += len(data)
                digest_hex = hashlib.sha256(data).hexdigest()
                _inode_digest[key] = (data, digest_hex)
        finally:
            os.close(fd)
    except OSError:
        fail("gate-integrity: FAIL — accepted bytecode changed underfoot during auth: %s" % pp)
    if digest_hex != ph:
        fail("gate-integrity: FAIL — accepted bytecode changed underfoot during auth: %s" % pp)
' || exit 1
fi

if [[ "$mode" == "update" ]]; then
    # Write-then-rename. `>` follows a symlink, and the refusal above ran BEFORE the
    # whole hashing pass — wide enough for the lock to be swapped for a symlink in
    # between. rename(2) does not follow a symlink destination, so the move replaces
    # the link itself and the target is never written through.
    # The write goes through an OPEN FD and lands via an exact rename(2). Shell has
    # neither primitive, and each substitute leaks the arbitrary write back in:
    #   - `> "$lock_path"` follows a symlink at the destination;
    #   - a predictable `$lock_path.tmp.$$` can be pre-symlinked and followed;
    #   - `mktemp` returns a NAME, and the following `>` REOPENS it — unlink it and
    #     drop a symlink in the gap and the redirect writes through that;
    #   - `mv` is not rename(2): given a destination that is a symlink to a
    #     DIRECTORY, common implementations move the file INTO it.
    # mkstemp creates O_EXCL and hands back the fd, so the path is never reopened,
    # and os.rename replaces a symlink at the destination rather than following it.
    # The temp file is made in the lock's own directory to keep the rename atomic.
    #
    # The chmod 0644 inside is not cosmetic: mkstemp creates 0600, and handing that
    # to a TRACKED, world-readable file makes the lock unreadable to another account
    # in a shared checkout. It is unconditional rather than inherit-the-existing-mode
    # because one run that had already produced a 0600 lock would perpetuate it.
    #
    # `python3 -I`, never bare `python3`: isolated mode drops the script directory
    # and PYTHONPATH from sys.path, so a repo-local `tempfile.py` / `os.py` cannot
    # be imported here to replace mkstemp or monkey-patch rename and defeat the very
    # protection this block adds. Same reason resolve-repo-dir.sh uses `-I`/`-S`.
    if ! printf '%s\n' "$computed" | _GI_LOCK="$lock_path" python3 -I -c '
import os, sys, tempfile
lock = os.environ["_GI_LOCK"]
data = sys.stdin.read()
fd, tmp = tempfile.mkstemp(prefix=os.path.basename(lock) + ".", dir=os.path.dirname(lock) or ".")
try:
    with os.fdopen(fd, "w") as fh:
        fh.write(data)
    os.chmod(tmp, 0o644)
    os.rename(tmp, lock)
except BaseException:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
'; then
        printf 'gate-integrity: could not write %s\n' "$LOCK_NAME" >&2
        exit 1
    fi
    n_written="$(wc -l <<< "$computed")" || n_written="?"
    printf 'gate-integrity: wrote %s (%s files)\n' "$LOCK_NAME" "${n_written// /}"
    exit 0
fi

# Missing, empty or unreadable lock fails CLOSED — an absent lock is the state a
# bypass would leave behind, not a reason to pass.
if [[ ! -f "$lock_path" || ! -s "$lock_path" ]]; then
    printf 'gate-integrity: FAIL — %s is missing or empty\n' "$LOCK_NAME" >&2
    printf '  run: ./scripts/gate-integrity.sh --update\n' >&2
    exit 1
fi

# One diff reports all three failure modes with the offending path named:
# a changed digest, an added (unlocked) file, and a deleted locked file.
if diff_out="$(diff -u "$lock_path" <(printf '%s\n' "$computed") 2>&1)"; then
    n_locked="$(wc -l < "$lock_path")" || n_locked="?"
    printf 'gate-integrity: OK — %s files match %s\n' "${n_locked// /}" "$LOCK_NAME"
    exit 0
fi

printf 'gate-integrity: FAIL — the hook execution surface does not match %s\n' "$LOCK_NAME" >&2
printf '%s\n' "$diff_out" >&2
# shellcheck disable=SC2016 # Intentional: a literal $CLAUDE_PLUGIN_ROOT / backtick, not an expansion
printf '\n  A `-` line is a locked file that changed or was deleted; a `+` line is its\n' >&2
printf '  current content or a new unlocked file. Check every line above. If all of\n' >&2
printf '  them come from your own work on this branch, committed or not, record them\n' >&2
printf '  now; do not leave that to a reviewer. If any is not yours, stop: --update\n' >&2
printf '  records every listed file. The lock diff is how reviewers see the gate edit:\n' >&2
printf '    ./scripts/gate-integrity.sh --update   # then commit the lock alongside it\n' >&2
exit 1
