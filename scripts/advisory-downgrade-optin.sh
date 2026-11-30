#!/usr/bin/env bash
# scripts/advisory-downgrade-optin.sh — resolve whether ADR 0012's bounded
# advisory-bot stale-ack timeout downgrade is opted in for THIS repo.
#
# Opt-in is a PER-REPO file: <main-root>/<STATE_DIR>/pr-grind-advisory-downgrade.local.
# To opt in across many repos, the operator drops that file into each with a trusted loop,
# or runs scripts/enable-advisory-downgrade.py (issue #326 — explicit repo paths only;
# writes via openat + O_NOFOLLOW; delegates acceptance back to THIS resolver). There is
# deliberately NO global env-var / global-file
# switch: an env var can be set by a repo's committed .claude/settings.json (Claude Code
# applies its `env` block) and a global marker file is likewise repo-injectable — either
# would let the PR being graded enable its OWN downgrade, violating ADR 0012's "a
# repo-controlled config cannot enable it." A per-repo file the operator places
# (untracked, gitignored) keeps consent operator-owned. See ADR 0012 + the 2026-07-10
# council (unanimous: per-repo file + one-shot helper, no global consent surface).
#
# The marker is accepted as OPERATOR consent only when it is a non-symlink REGULAR file,
# in a non-symlink / non-gitlink state dir, that is NOT repo-controlled (present in
# neither the index nor HEAD's tree). Every git query fails CLOSED (reject) on error — a
# git error is NEVER read as "untracked => enable".
#
# CONTRACT — prints exactly `1` (opted in) or `0` (not) to stdout; always exit 0.
#   FAIL-CLOSED: an unresolvable/unqueryable repo or any git error prints `0`.
#
# Env:
#   BUSDRIVER_STATE_DIR   per-repo state dir name (default `.claude`).
# The main-repo root is derived PURELY from git (CWD) — there is deliberately no env
# override, because a committed `.claude/settings.json` `env` block can set arbitrary
# env vars, and a repo-supplied override must never point the resolver at another
# checkout's marker. Tests exercise it by running from inside a fixture repo.
set -u

# Neutralize repo-supplied git-environment injection: a committed `.claude/settings.json`
# `env` block could set GIT_DIR / GIT_WORK_TREE / GIT_COMMON_DIR / GIT_INDEX_FILE / config
# overrides to redirect our git queries at another checkout and self-enable the downgrade.
# Unset the documented repo-discovery + config vars so every git command below discovers
# the repo purely from CWD (which the SKILL pins to the PR's own worktree).
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
      GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM \
      GIT_NAMESPACE GIT_CONFIG GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT 2>/dev/null || true

STATE_DIR="${BUSDRIVER_STATE_DIR:-.claude}"
FILE="pr-grind-advisory-downgrade.local"

# BUSDRIVER_STATE_DIR is itself repo-injectable (a committed `.claude/settings.json` `env`
# block can set arbitrary env vars). A MULTI-COMPONENT value like `alias/.claude` — with
# `alias` a tracked symlink into a tracked dir — would slip a repo-controlled marker past
# the final-component symlink checks below while the tracked-file check queries the lexical
# path. Require a plain single dir NAME; anything else (traversal / slash / empty) fails
# CLOSED.
case "$STATE_DIR" in ''|.|..|*/*) echo 0; exit 0 ;; esac

# The shared gate helper decides "tracked": it folds case and Unicode normalization as APFS and
# NTFS do, where a case-sensitive copy here accepted a tracked `.Claude/PR-Grind-Advisory-Downgrade.local`
# as consent (#1167). Only its exit 1 proves untracked; a missing helper fails CLOSED.
# PATH is the bulk enroller's allowlist, so a PATH set by a committed settings.json cannot choose the
# git or python3 this decision runs (the writer pins /usr/bin/python3 the same way). Exported shell
# functions are the caller's to refuse, since any command here could be one: SKILL.md runs this under
# /bin/bash -p, which imports none, and the clean-marker writer runs it with them unset.
export PATH=/usr/bin:/bin
# The lib is found beside this file, so a symlink to it would source code beside the link: refuse one.
[[ -L "${BASH_SOURCE[0]}" ]] && { echo 0; exit 0; }
_dir=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || { echo 0; exit 0; }
# shellcheck source=hooks/gate-scripts/lib/resolve-repo-dir.sh
. "$_dir/../hooks/gate-scripts/lib/resolve-repo-dir.sh" 2>/dev/null || { echo 0; exit 0; }

# Resolve the MAIN repo root from CWD's git dir (--git-common-dir's parent is the
# main-repo root in BOTH worktree and plain-clone modes). Must be a queryable repo;
# FAIL-CLOSED otherwise.
# The MAIN work-tree root is where the operator's gitignored `.local` lives. For a linked
# worktree that is NOT this (ephemeral pr-grind) worktree — `git worktree add` does not copy
# gitignored files — so resolve it via `git worktree list`, whose FIRST entry is always the
# main worktree. Robust across linked worktrees and submodules. FAIL-CLOSED: not a repo
# => empty => `0` below.
# Capture git's output AND status first (a mid-stream git failure must fail CLOSED, not
# leave a partial root): `|| WT=""` discards any partial output on a nonzero git exit.
WT=$(git worktree list --porcelain 2>/dev/null) || WT=""
MAIN_ROOT=$(printf '%s\n' "$WT" | awk '/^worktree /{print substr($0, 10); exit}')
# `--separate-git-dir` quirk: for a main worktree created with
# `git init --separate-git-dir`, the porcelain `worktree` line reports the
# SEPARATE GIT DIR, not the checkout — and git stores no reverse pointer
# (core.worktree is empty), so the gitdir path cannot be mapped back to the
# checkout. `--is-inside-work-tree` prints `false` with EXIT 0 on such a gitdir,
# so compare the printed value, not the exit status.
_is_wt=$(git -C "$MAIN_ROOT" rev-parse --is-inside-work-tree 2>/dev/null || true)
if [[ -n "$MAIN_ROOT" && "$_is_wt" != "true" ]]; then
    # Recover the checkout via the current work-tree toplevel ONLY when we ARE the
    # main worktree (in-place run) — i.e. git-dir == git-common-dir. From a LINKED
    # worktree the separate-git-dir main checkout is unreachable, and trusting the
    # linked worktree's toplevel would FAIL OPEN on a marker planted there (the
    # consent must come from the main checkout). So fail CLOSED (empty => `0`) then.
    _gd=$(git rev-parse --path-format=absolute --git-dir 2>/dev/null || true)
    _gcd=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
    if [[ -n "$_gd" && "$_gd" == "$_gcd" ]]; then
        MAIN_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || MAIN_ROOT=""
    else
        MAIN_ROOT=""
    fi
fi
if [[ -n "$MAIN_ROOT" ]]; then
    ppath="${MAIN_ROOT%/}/${STATE_DIR}/${FILE}"
    pdir="${MAIN_ROOT%/}/${STATE_DIR}"
    if [[ -f "$ppath" && ! -L "$ppath" && ! -L "$pdir" ]] \
       && git -C "$MAIN_ROOT" rev-parse --git-dir >/dev/null 2>&1 \
       && { gate_skip_file_repo_controlled "$MAIN_ROOT" "$STATE_DIR/$FILE"; [ $? -eq 1 ]; }; then
        echo 1
        exit 0
    fi
fi

echo 0
exit 0
