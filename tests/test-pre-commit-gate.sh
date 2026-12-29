#!/usr/bin/env bash
# Tests for the pre-commit gate's --amend bypass (item 4 fix from PR #96 grind).
#
# Empirical motivation: PR #96 hit a commitlint footer-max-line-length
# failure on a pushed commit body. Required force-push amend. Litmus
# refused to run on the empty staged diff ("No uncommitted changes
# detected"), but the pre-commit gate still required a litmus pass —
# deadlock until the user manually created .claude/skip-litmus.local.
#
# The fix in pre-commit-gate.sh adds an auto-pass for `git commit --amend`
# when the staged diff is empty (commit-message-only rewrite). The amended
# commit has the same tree as HEAD, which already passed review.
#
# Validates:
#   1. git commit --amend with empty staged → allow (item 4 fix)
#   2. git commit --amend with staged changes → falls through (no marker → block)
#   3. plain git commit (no amend) without marker → block (normal flow)
#   4. git commit --amend with -m before --amend → allow (flag order robustness)
#
# Usage: bash tests/test-pre-commit-gate.sh
# Exit: 0 if all pass, 1 if any fail.

set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
cd "$(dirname "$0")/.."

# Neutralize BUSDRIVER_STATE_DIR for the whole file: the gate resolves its
# marker directory from this var, but every test here hardcodes ".claude" as
# the marker path it writes to (see run_marker_test below). If a developer or
# CI job exports BUSDRIVER_STATE_DIR, the gate would read a DIFFERENT
# directory, find no marker there, and take a different path — every
# expected-`allow` test would fail, and every expected-`block` test would
# pass for the wrong reason. No test in this file exercises the override
# itself, so unsetting it once here (rather than per-test) is safe.
unset BUSDRIVER_STATE_DIR

PASS=0
FAIL=0
TOTAL=0

GATE_SCRIPT="hooks/gate-scripts/pre-commit-gate.sh"

# ── Helpers ───────────────────────────────────────────────────────────

# Compose a hook JSON input using python3 to handle escaping safely.
make_hook_input() {
    local cmd="$1"
    python3 -c "
import json, os, sys
# Claude Code always sends an absolute cwd; the gate blocks without one (#912).
print(json.dumps({'tool_name':'Bash', 'tool_input':{'command':sys.argv[1]}, 'cwd':os.getcwd()}))
" "$cmd"
}

run_amend_test() {
    # $1 = name, $2 = expected (allow|block), $3 = command, $4 = staged-setup (0=clean, 1=stage-modification)
    local name="$1" expected="$2" cmd="$3" staged_setup="$4"
    TOTAL=$((TOTAL + 1))

    # Setup ephemeral git repo with one initial commit
    local tmp_dir
    tmp_dir=$(mktemp -d)
    (
        cd "$tmp_dir"
        git init -q -b main 2>/dev/null || git init -q
        # Disable any global commit signing / hooks for the test
        git config commit.gpgsign false
        git config user.email "test@test.com"
        git config user.name "Test"
        # Initial commit so HEAD exists
        echo "initial" > file.txt
        git add file.txt
        git commit -qm "initial" --no-verify
        # Optionally stage a modification (simulates non-empty staged diff)
        if [ "$staged_setup" = "1" ]; then
            echo "modified" >> file.txt
            git add file.txt
        fi
    )

    # Compose hook JSON: `cd <tmp_dir> && <cmd>` so the gate resolves
    # REPO_DIR to the temp repo (via the python3 parser's `cd` detection).
    local input
    input=$(make_hook_input "cd $tmp_dir && $cmd")

    local output
    output=$(printf '%s' "$input" | bash "$GATE_SCRIPT" 2>/dev/null)

    local got="allow"
    if echo "$output" | grep -q '"block"' 2>/dev/null; then
        got="block"
    fi

    if [ "$got" = "$expected" ]; then
        printf "  PASS  %s\n" "$name"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (expected=%s got=%s)\n    output: %s\n" \
            "$name" "$expected" "$got" "$output"
        FAIL=$((FAIL + 1))
    fi

    rm -rf "$tmp_dir"
}

# Compose a hook JSON input that includes the PreToolUse `cwd` field.
make_hook_input_cwd() {
    local cmd="$1" cwd="$2"
    python3 -c "
import json, sys
print(json.dumps({'tool_name':'Bash','tool_input':{'command':sys.argv[1]},'cwd':sys.argv[2]}))
" "$cmd" "$cwd"
}

# Like run_amend_test but anchors resolution on the cwd field (no cd-prefix
# parse required) and takes an arbitrary command.
run_cwd_test() {
    # $1=name $2=expected(allow|block) $3=command $4=staged-setup (0=clean,1=stage)
    local name="$1" expected="$2" cmd="$3" staged_setup="$4"
    TOTAL=$((TOTAL + 1))

    local tmp_dir
    tmp_dir=$(mktemp -d)
    (
        cd "$tmp_dir"
        git init -q -b main 2>/dev/null || git init -q
        git config commit.gpgsign false
        git config user.email "test@test.com"
        git config user.name "Test"
        echo "initial" > file.txt
        git add file.txt
        git commit -qm "initial" --no-verify
        if [ "$staged_setup" = "1" ]; then
            echo "modified" >> file.txt
            git add file.txt
        fi
    )

    local input output got="allow"
    input=$(make_hook_input_cwd "$cmd" "$tmp_dir")
    output=$(printf '%s' "$input" | bash "$GATE_SCRIPT" 2>/dev/null)
    if echo "$output" | grep -q '"block"' 2>/dev/null; then
        got="block"
    fi

    if [ "$got" = "$expected" ]; then
        printf "  PASS  %s\n" "$name"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (expected=%s got=%s)\n    output: %s\n" \
            "$name" "$expected" "$got" "$output"
        FAIL=$((FAIL + 1))
    fi

    rm -rf "$tmp_dir"
}

# ── Tests ─────────────────────────────────────────────────────────────

echo "── pre-commit-gate --amend bypass ──────────────────────────"

# 1. The fix: --amend with empty staged diff → allow.
#    This is the case that deadlocked PR #96. After the gate fix, the
#    commit-message-only amend passes without needing a litmus marker.
#    Anchored on cwd: a `cd <dir> &&` prefix is no longer the literal
#    one-command shape the auto-pass accepts (#1175).
run_cwd_test "allows git commit --amend with empty staged" \
    "allow" "git commit --amend --no-edit" "0"

# 2. --amend WITH staged changes is NOT bypassed — staged content IS
#    new and must be reviewed. With no marker present, the gate blocks.
#    Same literal shape as test 1, so only the staged diff can make it block.
run_cwd_test "blocks git commit --amend with staged changes (no marker)" \
    "block" "git commit --amend --no-edit" "1"

# 3. Plain git commit (no amend) without marker → block (normal flow,
#    unchanged by the item 4 fix).
run_amend_test "blocks plain git commit without marker" \
    "block" "git commit -m 'msg'" "1"

# 4. Flag-order robustness: --amend after -m still hits the bypass.
#    The python3 parser scans the option portion (tokens before any --
#    pathspec separator) for the --amend flag, so positions like
#    `-m 'msg' --amend` (--amend after -m) all hit.
run_cwd_test "allows --amend regardless of flag order (-m before --amend)" \
    "allow" "git commit -m 'rewritten msg' --amend" "0"

# 5. Pathspec scoping: --amend after `--` is a FILENAME, not a flag.
#    The parser must scope detection to option_words (before --) only.
#    Without this scoping, `git commit --allow-empty -- --amend` would
#    falsely set IS_AMEND=1 and could trigger the bypass on a commit
#    that doesn't have --amend semantics. With staged_setup=0 (empty
#    staged) the bypass would auto-pass; we expect block because the
#    correctly-scoped parser sets IS_AMEND=0, falling through to the
#    marker check which blocks (no marker). This locks in the Copilot
#    finding on PR #98 (commit e2ac6f4).
run_amend_test "blocks git commit ... -- --amend (pathspec, not flag)" \
    "block" "git commit --allow-empty -- --amend" "0"

# ── cwd-anchored resolution / substitution handling ──────────────────
echo ""
echo "── pre-commit-gate cwd-anchored resolution ─────────────────"

# THE regression: cd "$(...)" used to yield a junk REPO_DIR that tripped
# `... || exit 0`, silently ALLOWING the commit with no review. cwd anchoring
# now resolves the repo and the missing litmus marker blocks (fail-CLOSED).
run_cwd_test 'blocks cd "$(git rev-parse --show-toplevel)" commit, no marker (was fail-open)' \
    "block" 'cd "$(git rev-parse --show-toplevel)" && git commit -m msg' "1"

# Unresolvable command substitution in the cd target → fail-CLOSED block.
run_cwd_test 'blocks unresolvable cd substitution target' \
    "block" 'cd "$(echo /tmp)" && git commit -m msg' "1"

# Bare $VAR expansion is also unresolvable — cd $PWD is a real-shell no-op that
# lands the commit in the live repo, so it must NOT slip through as "literal".
run_cwd_test 'blocks bare-var cd ($PWD) commit, no marker (was fail-open)' \
    "block" 'cd $PWD && git commit -m msg' "1"

# Other shell-active cd targets diverge the same way and must fail-CLOSED:
# `cd -` (-> $OLDPWD) and glob `cd *` succeed at runtime but are not the
# static string the gate sees.
run_cwd_test 'blocks cd - (OLDPWD) commit, no marker' \
    "block" 'cd - && git commit -m msg' "1"
run_cwd_test 'blocks glob cd (*) commit, no marker' \
    "block" 'cd * && git commit -m msg' "1"

# `cd -- /repo` / cd options: the shell strips `--` (or -L/-P) before changing
# dir, so the recorded target is not where the commit runs → fail-CLOSED.
run_cwd_test 'blocks cd -- <path> commit, no marker (end-of-options form)' \
    "block" 'cd -- /tmp && git commit -m msg' "1"

# cwd is consulted even with no cd prefix: staged change, no marker → block.
run_cwd_test 'blocks plain commit anchored on cwd, no marker' \
    "block" "git commit -m msg" "1"

# The toplevel idiom still resolves the repo, but a chained amend is not the
# literal one-command shape the auto-pass accepts (#1175), so it is reviewed.
# shellcheck disable=SC2016  # the $(...) is an intentional literal fed to the gate
run_cwd_test 'blocks chained --amend via toplevel idiom, no marker (#1175)' \
    "block" 'cd "$(git rev-parse --show-toplevel)" && git commit --amend --no-edit' "0"

# ── #1175: the amend auto-pass needs one literal message-only amend ──────
echo ""
echo "── pre-commit-gate --amend auto-pass shape (#1175) ─────────"
# Every row has an EMPTY staged diff and no marker, so the only thing that
# can allow it is the auto-pass. Each one commits content, or uses an index,
# the empty-diff check never saw.
# shellcheck disable=SC2016  # $MSG is an intentional literal fed to the gate
for _c in \
    'git --shallow-file --amend commit -m x' \
    'git --git-dir /o/.git commit --amend --no-edit' \
    'GIT_INDEX_FILE=/x git commit --amend --no-edit' \
    'git commit -m --amend' \
    'git commit -am --amend' \
    'git commit --mess x --amend' \
    'git commit --amend --no-amend --no-edit' \
    'git commit --amend --no-edit file.txt' \
    'git commit --amend --no-edit -- file.txt' \
    'git commit --amend -a --no-edit' \
    'git commit --amend' \
    'git --work-tree=/tmp commit --amend --no-edit' \
    'git -c core.indexfile=/x commit --amend --no-edit' \
    'git -C . commit --amend --no-edit' \
    'env GIT_DIR=/x git commit --amend --no-edit' \
    'env -C /tmp git commit --amend --no-edit' \
    'git commit --amend -m $MSG' \
    'export GIT_INDEX_FILE=/x; git commit --amend --no-edit' \
    'true && git commit --amend --no-edit' \
    'git commit --amend -m "cost $5"' \
    "git commit --amend -m 'a'\$X" \
    'git commit --amend -m `id`' \
    "git commit --amend -m \$'x'" \
    'git commit -m --amend --no-edit' \
    $'git commit --amend --no-edit\ngit add file.txt' \
    $'git commit --amend -m "a\n$(id)"' \
    $'git commit --amend -m #\'\ngit add file.txt #\'' \
    'git commit --amend -m x #note' \
    $'git commit --amend -m x \\\n#\'\ngit add file.txt #\'' \
    $'git commit --amend "-m\\\n" --message file.txt' \
    'git commit --amend -m "Use $ for end of line"' \
    $'git commit --amend -m "subject\n\nbody"' \
    'git commit --amend -m \$x' \
    'git commit --amend -m "\$x"'; do
    run_cwd_test "blocks non-literal amend: $_c" "block" "$_c" "0"
done
for _c in \
    'git commit --amend --message=fix -q' \
    'git commit --amend -mfix' \
    "git commit --amend -m 'fix: message only'" \
    "git commit --amend -m 'fix price at \$5 and \`x\`'" \
    'git commit --amend -m --amend' \
    'git commit -m --no-edit --amend' \
    $'git commit --amend -m \'subject\n\nbody\'' \
    "git commit --amend -m 'Use $ for end of line'" \
    "git commit --amend -m 'it'\\''s'" \
    "git commit --amend -m 'fix #12'" \
    'git commit --amend -m fix#12' \
    'git commit --amend -m fix\ #12'; do
    run_cwd_test "allows literal message-only amend: $_c" "allow" "$_c" "0"
done

# ── Matcher hardening: wrapper/prefix bypass regression (Task 1) ──────
echo ""
echo "── pre-commit-gate wrapper/prefix bypass ───────────────────"

# These prefixes defeated the old start-anchored re.match(r'git\b', seg):
# a real (staged, unreviewed) commit MUST still be gated → block.
run_cwd_test 'blocks: command git commit (wrapper prefix)' \
    "block" "command git commit -m msg" "1"
run_cwd_test 'blocks: env VAR=1 git commit (env wrapper)' \
    "block" "env FOO=1 git commit -m msg" "1"
run_cwd_test 'blocks: /usr/bin/git commit (absolute path)' \
    "block" "/usr/bin/git commit -m msg" "1"
# Negative: git named only in prose is NOT a commit → allow. Must hold in
# BOTH revisions (not a regression).
run_cwd_test 'allows: prose mentioning git commit (not a real commit)' \
    "allow" "echo please remember to git commit later" "1"

# Option-bearing wrappers: stripping only the wrapper WORD left an option as
# the command token and fell through to allow (fail-open). The launcher parser
# skips wrapper options and arg-taking options (-u/-g/-C/-n/-S) too.
run_cwd_test 'blocks: env -i FOO=1 git commit (env option)' \
    "block" "env -i FOO=1 git commit -m msg" "1"
run_cwd_test 'blocks: sudo -u nobody git commit (arg-taking option)' \
    "block" "sudo -u nobody git commit -m msg" "1"
run_cwd_test 'blocks: command -- git commit (end-of-options)' \
    "block" "command -- git commit -m msg" "1"
run_cwd_test 'blocks: time -p git commit (option without arg)' \
    "block" "time -p git commit -m msg" "1"
# 'sudo -n' / 'sudo -S' take NO argument; the parser must not consume 'git' as
# their arg (that fixed-arg-list heuristic was a fail-open bug).
run_cwd_test 'blocks: sudo -n git commit (no-arg option)' \
    "block" "sudo -n git commit -m msg" "1"
run_cwd_test 'blocks: sudo -S git commit (no-arg option)' \
    "block" "sudo -S git commit -m msg" "1"
# 'env -u git commit' means 'unset var git; run commit' — not a git commit. The
# fail-CLOSED parser refuses to skip a 'git' executable token as an option
# argument, so it blocks. Over-blocking this contrived form is safe.
run_cwd_test 'blocks: env -u git commit (fail-closed on git-exec token)' \
    "block" "env -u git commit -m msg" "1"

# Consume-marker parity: post-commit-consume-marker.sh carried the SAME
# start-anchored matcher; a wrapper-prefixed commit would leave the litmus
# marker stale. It must recognize the prefix and consume on success.
echo ""
echo "── post-commit-consume-marker wrapper parity ───────────────"
POST_COMMIT_HOOK="hooks/gate-scripts/post-commit-consume-marker.sh"
run_consume_test() {
    # $1=name $2=command $3=expected(absent|present)
    local name="$1" cmd="$2" expected="$3"
    TOTAL=$((TOTAL + 1))
    local tmp; tmp=$(mktemp -d)
    ( cd "$tmp"; git init -q -b main 2>/dev/null || git init -q
      git config commit.gpgsign false; git config user.email t@t.co; git config user.name T
      echo x > f; git add f; git commit -qm init --no-verify )
    mkdir -p "$tmp/.claude"; printf 'abc123hash\n' > "$tmp/.claude/litmus-passed.local"
    local sha; sha=$(git -C "$tmp" rev-parse --short HEAD)
    local input
    input=$(python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','tool_input':{'command':sys.argv[1]},'tool_output':'[main '+sys.argv[2]+'] msg','cwd':sys.argv[3]}))" "$cmd" "$sha" "$tmp")
    printf '%s' "$input" | bash "$POST_COMMIT_HOOK" >/dev/null 2>&1 || true
    local got=present; [[ -f "$tmp/.claude/litmus-passed.local" ]] || got=absent
    if [[ "$got" == "$expected" ]]; then printf "  PASS  %s\n" "$name"; PASS=$((PASS + 1))
    else printf "  FAIL  %s (expected=%s got=%s)\n" "$name" "$expected" "$got"; FAIL=$((FAIL + 1)); fi
    rm -rf "$tmp"
}
run_consume_test "consumes marker for command-prefixed commit" "command git commit -m msg" "absent"
run_consume_test "leaves marker for prose (not a real commit)" "echo do a git commit soon" "present"

# Security: python3 -c prepends CWD to sys.path, so a repo-planted
# gitcmd_detect.py could shadow the trusted detector and forge an allow. The
# gate drops CWD from sys.path first; a malicious module in the working
# directory must be ignored (the unreviewed commit is still blocked).
echo ""
echo "── pre-commit-gate sys.path shadow defense ─────────────────"
GATE_ABS="$(pwd)/$GATE_SCRIPT"
TOTAL=$((TOTAL + 1))
shadow_tmp=$(mktemp -d)
(
  cd "$shadow_tmp"
  git init -q -b main 2>/dev/null || git init -q
  git config commit.gpgsign false; git config user.email t@t.co; git config user.name T
  echo x > f; git add f; git commit -qm init --no-verify
  echo y >> f; git add f    # staged, unreviewed → must block
  # Malicious detector: if imported, forges "not a commit" → allow (bypass).
  printf 'def git_commit(c):\n    return (False, "", False)\ndef gh_pr(c, s):\n    return (False, "", "")\n' > gitcmd_detect.py
)
shadow_input=$(make_hook_input_cwd "git commit -m x" "$shadow_tmp")
shadow_out=$(cd "$shadow_tmp" && printf '%s' "$shadow_input" | bash "$GATE_ABS" 2>/dev/null || true)
if echo "$shadow_out" | grep -q '"block"'; then
    printf "  PASS  repo-planted gitcmd_detect.py is not imported (commit still blocked)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  CWD-shadow bypass: planted module imported (out: %s)\n" "$shadow_out"; FAIL=$((FAIL + 1))
fi
rm -rf "$shadow_tmp"

# Security: python runs sitecustomize.py at interpreter STARTUP, before any -c
# code — so the in-code sys.path cleaning cannot stop it. The gate uses
# `python3 -S`, which disables site processing, so a repo-planted sitecustomize
# never loads and the unreviewed commit is still blocked.
TOTAL=$((TOTAL + 1))
sitec_tmp=$(mktemp -d)
(
  cd "$sitec_tmp"
  git init -q -b main 2>/dev/null || git init -q
  git config commit.gpgsign false; git config user.email t@t.co; git config user.name T
  echo x > f; git add f; git commit -qm init --no-verify
  echo y >> f; git add f
  # If loaded at startup, hard-exit 0 with no output → gate reads empty → allow.
  printf 'import os\nos._exit(0)\n' > sitecustomize.py
)
sitec_input=$(make_hook_input_cwd "git commit -m x" "$sitec_tmp")
sitec_out=$(cd "$sitec_tmp" && printf '%s' "$sitec_input" | bash "$GATE_ABS" 2>/dev/null || true)
if echo "$sitec_out" | grep -q '"block"'; then
    printf "  PASS  repo-planted sitecustomize.py not loaded under python3 -S (still blocked)\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  sitecustomize startup bypass (out: %s)\n" "$sitec_out"; FAIL=$((FAIL + 1))
fi
rm -rf "$sitec_tmp"

echo ""
echo "── marker is bound to the diff it approved (#545) ──────────"
# The marker is written on review PASS and consumed only POST-commit, so
# between those points an UNBOUND marker is a bearer token for whatever is
# staged. Before this, every hash-bearing format was accepted without ever
# being compared to the staged diff, and any unrecognized content fell through
# a blanket `else` to exit 0 — so a marker minted for diff A authorized
# committing diff B (observed live 2026-08-01).
#
# Each format the writers actually emit is asserted in BOTH directions, because
# a marker check that cannot reject is not a check. Formats and their writers:
#   <64hex>                 run-review-loop.sh:1341,1654   → bind to staged diff
#   BUILTIN-<64hex>         write-review-marker.sh:32      → bind to staged diff
#   PASS-MERGE-<epoch>      retired (#782)                 → always block
#   PASS-EXCLUDED-<64hex>-<epoch>
#                           run-review-loop.sh:1096        → bind to staged diff
#                                                            AND to age (≤1h);
#                                                            the epoch-only form
#                                                            is retired
#   SKIPPED-NONE-<epoch>    run-review-loop.sh:829         → operator opt-out
run_marker_test() {
    # $1=name $2=expected(allow|block) $3=marker-content-template
    # $4=staged: 0=nothing, 1=an ordinary reviewable file, 2=an EXCLUDED file
    #            (package-lock.json — matched by exclude-generated.sh's defaults)
    # $5=command (optional, default `git commit -m x`)
    # In $3, @STAGED@ is replaced with the sha256 of the staged diff (computed
    # after staging) so a test can name the RIGHT hash without hardcoding one,
    # and @NOW@ with the current epoch. Any other content is written verbatim.
    local name="$1" expected="$2" content="$3" staged_setup="$4" cmd="${5:-git commit -m x}"
    TOTAL=$((TOTAL + 1))

    local tmp_dir; tmp_dir=$(mktemp -d)
    (
        cd "$tmp_dir"
        git init -q -b main 2>/dev/null || git init -q
        git config commit.gpgsign false
        git config user.email "test@test.com"
        git config user.name "Test"
        echo "initial" > file.txt
        git add file.txt
        git commit -qm "initial" --no-verify
        if [ "$staged_setup" = "1" ]; then
            echo "modified" >> file.txt
            git add file.txt
        elif [ "$staged_setup" = "2" ]; then
            # NESTED on purpose. exclude-generated.sh builds ':(exclude)**/…'
            # WITHOUT git's `glob` pathspec magic, and a bare '**/' does not
            # match at the repo root — measured: ':(exclude)**/package-lock.json'
            # leaves a root-level package-lock.json in the diff, while
            # ':(exclude,glob)**/…' or a nested path both exclude it. So a
            # root-level lockfile is NOT actually excluded from review today.
            # That is a pre-existing litmus bug, filed separately; this test
            # pins the gate against the exclusion behavior that really exists,
            # not the one the pattern list appears to promise.
            mkdir -p sub
            echo '{"lockfileVersion":3}' > sub/package-lock.json
            git add sub/package-lock.json
        fi
    )

    # Resolve @STAGED@ against the same expression the gate and writers use.
    local staged_hash
    staged_hash=$(git -C "$tmp_dir" -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none 2>/dev/null | (sha256sum 2>/dev/null || shasum -a 256) | cut -d" " -f1)
    content=${content//@STAGED@/$staged_hash}
    content=${content//@NOW@/$(date +%s)}

    mkdir -p "$tmp_dir/.claude"
    printf '%s\n' "$content" > "$tmp_dir/.claude/litmus-passed.local"

    local input output got
    input=$(make_hook_input_cwd "$cmd" "$tmp_dir")
    output=$(printf '%s' "$input" | bash "$GATE_SCRIPT" 2>/dev/null || true)
    got="allow"
    echo "$output" | grep -q '"block"' 2>/dev/null && got="block"
    # #887's block is not a marker rejection, so it must leave the marker as it was.
    case "$name" in *"#887"*)
        [ "$got" = "block" ] && [ "$(cat "$tmp_dir/.claude/litmus-passed.local" 2>/dev/null)" != "$content" ] \
            && got="block-but-marker-changed" ;;
    esac

    if [ "$got" = "$expected" ]; then
        printf "  PASS  %s\n" "$name"; PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (expected=%s got=%s)\n    output: %s\n" \
            "$name" "$expected" "$got" "$output"; FAIL=$((FAIL + 1))
    fi
    rm -rf "$tmp_dir"
}

# The core fix: a hash marker authorizes ONLY the diff it names.
run_marker_test "external-review marker matching the staged diff allows" \
    allow '@STAGED@' 1
run_marker_test "...and a marker for a DIFFERENT diff blocks" \
    block '0000000000000000000000000000000000000000000000000000000000000000' 1
# The 2026-08-01 shape exactly: a real marker, minted for a real review, that
# simply predates the staged diff. Nothing about it is malformed.
run_marker_test "...including a well-formed marker minted for an empty diff" \
    block 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' 1

# #1381: a launcher that may run the commit in another directory blocks: the marker is this repo's.
for _c in 'env -C /tmp git commit -m x' 'sudo -D /tmp git commit -m x' "env -C /tmp bash -c 'git commit -m x'"; do
    run_marker_test "...and a matching marker does not cover: $_c (#1381)" block '@STAGED@' 1 "$_c"
done
run_marker_test "...while env -u keeps the commit here (#1381)" allow '@STAGED@' 1 'env -u FOO git commit -m x'

# Same binding for the builtin-agent marker, which was previously accepted on
# its prefix alone with no hash comparison at all.
run_marker_test "builtin marker matching the staged diff allows" \
    allow 'BUILTIN-@STAGED@' 1
run_marker_test "...and a builtin marker for a different diff blocks" \
    block 'BUILTIN-0000000000000000000000000000000000000000000000000000000000000000' 1

# PASS-MERGE is retired (#782): empty-diff MERGE_HEAD commits are blocked
# before marker checks, and a leftover PASS-MERGE marker must never allow.
run_marker_test "PASS-MERGE blocks when the staged diff is empty but MERGE_HEAD is absent" \
    block 'PASS-MERGE-1754400000' 0
run_marker_test "...and blocks once something is staged" \
    block 'PASS-MERGE-1754400000' 1
# CodeRabbit (round 4 follow-up): PASS-MERGE has no secondary hash-equality
# check that would reject trailing content. A per-line
# `grep -qE '^PASS-MERGE-[0-9]+$'` match would honor a multi-line marker whose
# FIRST line merely starts with PASS-MERGE, ignoring anything after it. Pin
# that a well-formed PASS-MERGE line followed by a second, unrecognized line
# blocks even when the staged diff is empty.
run_marker_test "...and a multi-line PASS-MERGE marker with trailing garbage blocks even with an empty staged diff" \
    block "$(printf 'PASS-MERGE-1754400000\nrm -rf /')" 0

# PASS-EXCLUDED is diff-bound AND age-bound, matching the shape pre-pr-gate.sh
# already honors. Binding on the hash rather than re-deriving "is the staged
# diff still all-excluded?" is deliberate: the exclusion list merges
# $STATE_DIR/review-exclude, which the working tree controls, so an UNSTAGED
# widening of it would neutralize a pathspec-based check while leaving the
# marker valid. A hash cannot be widened by editing a policy file.
run_marker_test "PASS-EXCLUDED allows a fresh marker naming the staged diff" \
    allow 'PASS-EXCLUDED-@STAGED@-@NOW@' 2
# The reviewer's scenario: a legitimately-minted excluded-only marker reused to
# wave through an ordinary, unreviewed source change.
run_marker_test "...and blocks when it names a different diff" \
    block 'PASS-EXCLUDED-0000000000000000000000000000000000000000000000000000000000000000-@NOW@' 1
run_marker_test "...and blocks when the marker is over an hour old" \
    block 'PASS-EXCLUDED-@STAGED@-1754400000' 2
run_marker_test "...and blocks an 11+ digit epoch outright (digit-count cap, see cubic P1 below)" \
    block 'PASS-EXCLUDED-@STAGED@-99999999999' 2
# The retired epoch-only form is the bearer token this change removes. It must
# now fall to the unrecognized arm, not be honored.
run_marker_test "...and the retired epoch-only form is no longer honored" \
    block 'PASS-EXCLUDED-@NOW@' 2
# Zero-padded epochs are all-digit, so they reach the arithmetic. Without the
# `10#` base prefix bash reads them as octal and dies on 8/9. That still blocked
# (via the ERR trap), but only by accident; these pin the explicit handling.
run_marker_test "...and blocks a zero-padded stale epoch (octal trap, digit 8)" \
    block 'PASS-EXCLUDED-@STAGED@-08' 2
run_marker_test "...and blocks a zero-padded stale epoch (digit 9)" \
    block 'PASS-EXCLUDED-@STAGED@-09' 2
run_marker_test "...and a zero-padded FRESH epoch is read as base 10, not octal" \
    allow 'PASS-EXCLUDED-@STAGED@-0@NOW@' 2
# cubic P1: bash's `$(( ))` does not error on 64-bit signed overflow for a
# `10#`-prefixed decimal literal — it silently wraps (e.g.
# `$((10#18446744073709551616))` → 0). An unbounded `[0-9]+` epoch match let
# an attacker who can write the marker file pick an epoch of the form
# `real_target + k*2^64` that wraps into the current 1h freshness window,
# forging a "fresh" marker from an arbitrarily large digit string. Capping the
# epoch at 10 digits (year 2286) keeps every value that reaches the age
# arithmetic far below the wraparound boundary.
run_marker_test "...and blocks an oversized epoch designed to overflow 64-bit arithmetic" \
    block 'PASS-EXCLUDED-@STAGED@-18446744073709551616' 2
# Codex + cubic (PR #577 round 6): unlike PASS-MERGE, this arm DOES have a
# secondary hash-equality compare — but it compares against EXCLUDED_HASH,
# which is extracted from MARKER_CONTENT by a per-line `sed` substitution, not
# against the whole MARKER_CONTENT string. A per-line `grep -qE` match only
# requires ONE line to match, so a valid "PASS-EXCLUDED-<hash>-<epoch>" first
# line followed by a second garbage line used to still enter this branch;
# `sed` passes the unmatched second line through unchanged, so
# EXCLUDED_HASH/EXCLUDED_EPOCH became multi-line values and
# `EXCLUDED_EPOCH=$((10#$EXCLUDED_EPOCH))` errored during arithmetic expansion
# — an error bash's ERR trap does NOT catch — before `gate_record_block_and_emit`
# ever ran. A no-decision exit reads as "no objection" in this hook protocol:
# a real fail-open. `[[ =~ ]]` anchors the WHOLE string, so this must now
# block via the ordinary rejection path instead of erroring out silently.
run_marker_test "...and a multi-line PASS-EXCLUDED marker with trailing garbage blocks even when it would otherwise name the staged diff" \
    block "$(printf 'PASS-EXCLUDED-@STAGED@-@NOW@\nrm -rf /')" 2

# Operator opt-out: no review ran, so there is no hash to bind.
run_marker_test "SKIPPED-NONE is accepted unconditionally (operator opt-out)" \
    allow 'SKIPPED-NONE-1754400000' 1

# DEGRADED must keep blocking — no review actually happened.
run_marker_test "DEGRADED still blocks" \
    block 'DEGRADED-no-cli' 1

# The blanket `else → exit 0` this change removes. Anything not enumerated
# above is stale, hand-written, or forged, and must not read as a pass.
run_marker_test "unrecognized marker content is rejected, not assumed a pass" \
    block 'abc123hash' 1
run_marker_test "an empty marker file is rejected" \
    block '' 1
# A hash of the right SHAPE but the wrong case is not the writers' output.
run_marker_test "uppercase-hex marker is not accepted" \
    block 'E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855' 1

# Fixed examples prove the enumerated arms; they do not prove there is no
# near-miss that slips through. Mutate the CORRECT hash one character at a time
# and require every mutant to block — the comparison must be exact equality,
# not a prefix, substring, or glob match. Positions cover both ends and the
# middle; a `case`-style or `grep`-style comparison fails at least one of them.
mutation_test() {
    # $1=name $2=0-based index to mutate
    local name="$1" idx="$2"
    TOTAL=$((TOTAL + 1))
    local tmp_dir; tmp_dir=$(mktemp -d)
    (
        cd "$tmp_dir"
        git init -q -b main 2>/dev/null || git init -q
        git config commit.gpgsign false
        git config user.email "test@test.com"; git config user.name "Test"
        echo "initial" > file.txt; git add file.txt
        git commit -qm "initial" --no-verify
        echo "modified" >> file.txt; git add file.txt
    )
    local real mutant orig repl
    real=$(git -C "$tmp_dir" -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none 2>/dev/null | (sha256sum 2>/dev/null || shasum -a 256) | cut -d" " -f1)
    orig=${real:idx:1}
    # Flip to a different hex digit so the mutant stays a well-formed 64-hex
    # string — the point is a VALID-shaped hash for the wrong diff, not a
    # malformed one (that is already covered above).
    if [ "$orig" = "a" ]; then repl="b"; else repl="a"; fi
    mutant="${real:0:idx}${repl}${real:idx+1}"

    mkdir -p "$tmp_dir/.claude"
    printf '%s\n' "$mutant" > "$tmp_dir/.claude/litmus-passed.local"
    local input output got
    input=$(make_hook_input_cwd "git commit -m x" "$tmp_dir")
    output=$(printf '%s' "$input" | bash "$GATE_SCRIPT" 2>/dev/null || true)
    got="allow"; echo "$output" | grep -q '"block"' 2>/dev/null && got="block"
    if [ "$got" = "block" ]; then
        printf "  PASS  %s\n" "$name"; PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (mutant %s was ACCEPTED)\n" "$name" "$mutant"; FAIL=$((FAIL + 1))
    fi
    rm -rf "$tmp_dir"
}
# Binary changes render as "Binary files a/x and b/x differ" with no content, so
# it is worth pinning that two blobs at the SAME path are still distinguished.
# They are: measured, the `index <old>..<new>` line carries per-content blob
# SHAs. Note that is a 7-char ABBREVIATION, so the binding here is strong but
# not exact; `--binary` (⇒ --full-index) would make it exact and is tracked with
# the other diff-flag hardening, which has to change all four hash sites at once.
binary_collision_test() {
    TOTAL=$((TOTAL + 1))
    local tmp_dir; tmp_dir=$(mktemp -d)
    (
        cd "$tmp_dir"
        git init -q -b main 2>/dev/null || git init -q
        git config commit.gpgsign false
        git config user.email "test@test.com"; git config user.name "Test"
        echo "initial" > file.txt; git add file.txt
        git commit -qm "initial" --no-verify
        printf 'AAAA\000\001\002BBBB' > blob.bin; git add blob.bin
    )
    # Hash the diff for blob A — the marker a real review of A would have left.
    local hash_a
    hash_a=$(git -C "$tmp_dir" -c color.ui=never -c core.quotePath=false diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none 2>/dev/null | (sha256sum 2>/dev/null || shasum -a 256) | cut -d" " -f1)
    # Now swap in DIFFERENT binary content at the SAME path.
    ( cd "$tmp_dir"; printf 'ZZZZ\003\004\005YYYY' > blob.bin; git add blob.bin )

    mkdir -p "$tmp_dir/.claude"
    printf '%s\n' "$hash_a" > "$tmp_dir/.claude/litmus-passed.local"
    local input output got
    input=$(make_hook_input_cwd "git commit -m x" "$tmp_dir")
    output=$(printf '%s' "$input" | bash "$GATE_SCRIPT" 2>/dev/null || true)
    got="allow"; echo "$output" | grep -q '"block"' 2>/dev/null && got="block"
    if [ "$got" = "block" ]; then
        printf "  PASS  a marker for binary blob A does not authorize blob B\n"; PASS=$((PASS + 1))
    else
        printf "  FAIL  binary blobs collided — a marker for A authorized B\n"; FAIL=$((FAIL + 1))
    fi
    rm -rf "$tmp_dir"
}
binary_collision_test

mutation_test "a one-character mutation at the START of a valid hash blocks" 0
mutation_test "...in the MIDDLE blocks" 31
mutation_test "...at the END blocks" 63

echo ""
echo "── PR #577 follow-up: opt-out ordering + circuit breaker ───"

# Precondition for BOTH broken-diff-config fixtures below.
#
# The injection is `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_0` / `GIT_CONFIG_VALUE_0`,
# which git only honours from 2.31 onward. On an older git the variables are ignored,
# `git diff --cached` SUCCEEDS, and both fixtures pass while exercising nothing — the
# same silent-no-op that retired the previous `GIT_EXTERNAL_DIFF=/bin/false` injection.
# Assert the injection actually breaks the pinned expression before relying on it, and
# fail the suite when it does not (CodeRabbit, PR #795).
assert_broken_diff_config() {
    # $1 = repo dir, $2 = fixture name for the failure message
    local _bdc_dir="$1" _bdc_what="$2" _bdc_rc=0
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.algorithm GIT_CONFIG_VALUE_0=bogus \
        git -C "$_bdc_dir" -c color.ui=never -c core.quotePath=false \
        diff --cached --no-ext-diff --no-textconv --full-index --ignore-submodules=none \
        >/dev/null 2>&1 || _bdc_rc=$?
    if [ "$_bdc_rc" -eq 0 ]; then
        TOTAL=$((TOTAL + 1))
        printf "  FAIL  precondition: the bogus diff.algorithm injection does NOT break the pinned diff expression for %s (git too old for GIT_CONFIG_COUNT? need >= 2.31) — the fixture would test nothing\n" "$_bdc_what"
        FAIL=$((FAIL + 1))
        return 1
    fi
    return 0
}

# Codex P2: SKIPPED-NONE (and DEGRADED) must be honored BEFORE the staged
# diff is hashed, so a broken diff configuration cannot block the unconditional
# operator opt-out. Force `git diff --cached` to fail and confirm SKIPPED-NONE
# still allows.
#
# #576 changed the injection, not the assertion. This used to force the failure
# with GIT_EXTERNAL_DIFF=/bin/false, but the gate now hashes with --no-ext-diff
# precisely so a hostile external driver CANNOT influence it — measured, that
# fixture returns rc=0 today, so it would have silently stopped testing anything.
# A bogus diff.algorithm injected via GIT_CONFIG_* still fails the pinned
# expression (rc=128) and exercises the same ordering.
TOTAL=$((TOTAL + 1))
skn_tmp=$(mktemp -d)
(
    cd "$skn_tmp"
    git init -q -b main 2>/dev/null || git init -q
    git config commit.gpgsign false
    git config user.email "test@test.com"
    git config user.name "Test"
    echo "initial" > file.txt
    git add file.txt
    git commit -qm "initial" --no-verify
    echo "modified" >> file.txt
    git add file.txt
)
mkdir -p "$skn_tmp/.claude"
printf 'SKIPPED-NONE-1754400000\n' > "$skn_tmp/.claude/litmus-passed.local"
assert_broken_diff_config "$skn_tmp" "SKIPPED-NONE" || true
skn_input=$(make_hook_input_cwd "git commit -m x" "$skn_tmp")
# cubic P3 (round 5 follow-up): assert the gate's exit status too, not just
# the absence of "block" in its output. The SKIPPED-NONE arm exits 0 with no
# stdout, so an unrelated crash before that arm (empty stdout, non-zero exit)
# would also satisfy a bare "no block" check and be miscounted as PASS,
# masking the exact fail-open this regression test exists to catch. The
# capture is gated behind an `if` (rather than `... || true` discarding the
# code) so `set -e` doesn't abort the script on the expected-0 exit path
# while still letting us read the real status via `skn_rc`.
#
# Do NOT `cd "$skn_tmp"` before invoking the gate: $GATE_SCRIPT is a path
# relative to the repo root (see its definition above), and every other
# fixture in this file (e.g. hf_out just below) invokes it from the repo
# root and lets the JSON payload's `cwd` field carry the target directory.
# `cd`-ing first broke that relative lookup — bash reported "No such file
# or directory" (rc=127) on every run, which the old `2>/dev/null || true`
# silently swallowed as a false PASS (exactly the coverage gap the rc check
# above now catches).
if skn_out=$(printf '%s' "$skn_input" | \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.algorithm GIT_CONFIG_VALUE_0=bogus \
    bash "$GATE_SCRIPT" 2>/dev/null); then
    skn_rc=0
else
    skn_rc=$?
fi
if [ "$skn_rc" -eq 0 ] && ! echo "$skn_out" | grep -q '"block"' 2>/dev/null; then
    printf "  PASS  SKIPPED-NONE still allows when git diff --cached would fail (broken diff config)\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  SKIPPED-NONE blocked by a broken diff config (rc=%s, out: %s)\n" "$skn_rc" "$skn_out"
    FAIL=$((FAIL + 1))
fi
rm -rf "$skn_tmp"

# cubic P1 (round 3 follow-up): a broken diff configuration must still BLOCK,
# but through gate_record_block_and_emit so the stuck-gate circuit breaker
# counts it (and its escape-hatch warning eventually fires). Reuse the same
# bogus-diff.algorithm fixture that proves SKIPPED-NONE bypasses this
# failure, but this time with a real hash marker (a shape that DOES reach
# the STAGED_HASH assignment), and assert both that the commit is blocked
# AND that the circuit-breaker counter incremented. (#576 swapped the
# injection from GIT_EXTERNAL_DIFF, which --no-ext-diff now neutralizes.)
#
# It also asserts the marker SURVIVES. A failed hash proves nothing about the
# marker's validity — only that we could not check it — so destroying it would
# turn a transient environment fault into a discarded review. Every other
# rejection arm deletes the marker precisely because it has proven it wrong.
TOTAL=$((TOTAL + 1))
hf_tmp=$(mktemp -d)
(
    cd "$hf_tmp"
    git init -q -b main 2>/dev/null || git init -q
    git config commit.gpgsign false
    git config user.email "test@test.com"
    git config user.name "Test"
    echo "initial" > file.txt
    git add file.txt
    git commit -qm "initial" --no-verify
    echo "modified" >> file.txt
    git add file.txt
)
mkdir -p "$hf_tmp/.claude"
printf '%s\n' "$(printf 'a%.0s' {1..64})" > "$hf_tmp/.claude/litmus-passed.local"
assert_broken_diff_config "$hf_tmp" "hash-marker blocking" || true
hf_input=$(make_hook_input_cwd "git commit -m x" "$hf_tmp")
hf_out=$(printf '%s' "$hf_input" | \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.algorithm GIT_CONFIG_VALUE_0=bogus \
    bash "$GATE_SCRIPT" 2>/dev/null || true)
hf_count=$(cat "$hf_tmp/.claude/.gate-block-count.local" 2>/dev/null || echo "")
hf_marker_kept=no
[[ -f "$hf_tmp/.claude/litmus-passed.local" ]] && hf_marker_kept=yes
if echo "$hf_out" | grep -q '"block"' 2>/dev/null \
   && [[ "$hf_count" == "1" ]] \
   && [[ "$hf_marker_kept" == "yes" ]]; then
    printf "  PASS  hash-marker commit blocks, increments the circuit-breaker counter, and PRESERVES the marker when the staged-diff hash cannot be computed\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  hashing-failure path not blocked-and-counted-and-preserved (out: %s, count: '%s', marker kept: %s)\n" "$hf_out" "$hf_count" "$hf_marker_kept"
    FAIL=$((FAIL + 1))
fi
rm -rf "$hf_tmp"

# #576 REPURPOSED. The original assertion (CodeRabbit, round 4) was that a hash
# utility which consumes stdin and then fails must not fall through to a fallback
# hasher running on the unconsumed remainder. That property still holds — the gate
# selects ONE utility up front — but the injection used here no longer reaches it:
# the gate now resolves sha256sum/shasum to an ABSOLUTE path inside a trusted system
# directory, so a PATH shadow is ignored by construction (#576; macOS keeps sha256sum
# in /sbin, which is why prepending /usr/bin:/bin was not enough on its own).
#
# So this now asserts the STRONGER property the hardening buys: a planted hash utility
# on PATH cannot influence the gate at all. The marker here is 64 'a's — a well-formed
# but WRONG hash — so the gate must compute the REAL digest with the trusted binary,
# find a mismatch, block, count it, and DELETE the marker (the mismatch arm has proven
# the marker wrong, unlike the could-not-compute arm which preserves it).
#
# Historical note on the original injection: shadow `sha256sum` on PATH with a stand-in
# that reads
# all of stdin then exits 1, while the REAL `shasum` remains reachable
# further down PATH. Under the old `sha256sum || shasum` fallback this would
# have succeeded with a wrong-but-plausible hash; the fix selects the hash
# command by availability (not by runtime failure), so choosing sha256sum
# here means its failure is fatal — no silent fallback — and the gate must
# block through the counted circuit-breaker path with the marker preserved,
# exactly like the broken-diff-driver case above.
TOTAL=$((TOTAL + 1))
hu_tmp=$(mktemp -d)
(
    cd "$hu_tmp"
    git init -q -b main 2>/dev/null || git init -q
    git config commit.gpgsign false
    git config user.email "test@test.com"
    git config user.name "Test"
    echo "initial" > file.txt
    git add file.txt
    git commit -qm "initial" --no-verify
    echo "modified" >> file.txt
    git add file.txt
)
mkdir -p "$hu_tmp/.claude" "$hu_tmp/fakebin"
printf '%s\n' "$(printf 'a%.0s' {1..64})" > "$hu_tmp/.claude/litmus-passed.local"
cat > "$hu_tmp/fakebin/sha256sum" <<'FAKESHA'
#!/usr/bin/env bash
cat >/dev/null
exit 1
FAKESHA
chmod +x "$hu_tmp/fakebin/sha256sum"
hu_input=$(make_hook_input_cwd "git commit -m x" "$hu_tmp")
hu_out=$(printf '%s' "$hu_input" | \
    PATH="$hu_tmp/fakebin:$PATH" bash "$GATE_SCRIPT" 2>/dev/null || true)
hu_count=$(cat "$hu_tmp/.claude/.gate-block-count.local" 2>/dev/null || echo "")
hu_marker_kept=no
[[ -f "$hu_tmp/.claude/litmus-passed.local" ]] && hu_marker_kept=yes
if echo "$hu_out" | grep -q '"block"' 2>/dev/null \
   && [[ "$hu_count" == "1" ]] \
   && [[ "$hu_marker_kept" == "no" ]]; then
    printf "  PASS  a PATH-planted sha256sum is ignored: the gate hashes with the trusted binary, blocks the wrong marker, counts it, and deletes it\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  PATH-planted hash utility influenced the gate (out: %s, count: '%s', marker kept: %s — want block/1/no)\n" "$hu_out" "$hu_count" "$hu_marker_kept"
    FAIL=$((FAIL + 1))
fi
rm -rf "$hu_tmp"

# cubic P2: repeated marker-specific rejections (e.g. a stale hash marker
# regenerated on every retry) must still feed the stuck-gate circuit
# breaker, not just the no-marker fallback path.
TOTAL=$((TOTAL + 1))
cb_tmp=$(mktemp -d)
(
    cd "$cb_tmp"
    git init -q -b main 2>/dev/null || git init -q
    git config commit.gpgsign false
    git config user.email "test@test.com"
    git config user.name "Test"
    echo "initial" > file.txt
    git add file.txt
    git commit -qm "initial" --no-verify
    echo "modified" >> file.txt
    git add file.txt
)
mkdir -p "$cb_tmp/.claude"
# A hash marker for a DIFFERENT diff — the "...and a marker for a DIFFERENT
# diff blocks" case, repeated here specifically to inspect the counter file.
printf '0000000000000000000000000000000000000000000000000000000000000000\n' \
    > "$cb_tmp/.claude/litmus-passed.local"
cb_input=$(make_hook_input_cwd "git commit -m x" "$cb_tmp")
printf '%s' "$cb_input" | bash "$GATE_SCRIPT" >/dev/null 2>&1 || true
cb_count=$(cat "$cb_tmp/.claude/.gate-block-count.local" 2>/dev/null || echo "")
if [[ "$cb_count" = "1" ]]; then
    printf "  PASS  a mismatched-hash marker rejection increments the stuck-gate counter\n"
    PASS=$((PASS + 1))
else
    printf "  FAIL  stuck-gate counter not incremented by marker-specific block (got: '%s')\n" "$cb_count"
    FAIL=$((FAIL + 1))
fi
rm -rf "$cb_tmp"

# A malformed counter file must NOT be able to defeat the gate. The counter is
# ordinary on-disk state, and Bash does not run the ERR trap on an
# arithmetic-expansion error — so before normalization, garbage like `bad` (or
# a zero-padded `09`, read as a bad octal literal) aborted
# gate_record_block_and_emit BEFORE block_emit, and the hook exited emitting no
# decision at all. A control that only WARNS must never become a way to silence
# the gate it reports on. Each case pairs the bad counter with a mismatched
# marker, so a correct gate has to block.
for bad_count in "bad" "09" "" "-5" "999999999999999999999999"; do
    TOTAL=$((TOTAL + 1))
    bc_tmp=$(mktemp -d)
    (
        cd "$bc_tmp"
        git init -q -b main 2>/dev/null || git init -q
        git config commit.gpgsign false
        git config user.email "test@test.com"
        git config user.name "Test"
        echo "initial" > file.txt
        git add file.txt
        git commit -qm "initial" --no-verify
        echo "modified" >> file.txt
        git add file.txt
    )
    mkdir -p "$bc_tmp/.claude"
    printf '0000000000000000000000000000000000000000000000000000000000000000\n' \
        > "$bc_tmp/.claude/litmus-passed.local"
    printf '%s\n' "$bad_count" > "$bc_tmp/.claude/.gate-block-count.local"
    bc_input=$(make_hook_input_cwd "git commit -m x" "$bc_tmp")
    bc_out=$(printf '%s' "$bc_input" | bash "$GATE_SCRIPT" 2>/dev/null || true)
    if echo "$bc_out" | grep -q '"block"' 2>/dev/null; then
        printf "  PASS  a malformed circuit-breaker counter (%s) still blocks a mismatched marker\n" "${bad_count:-<empty>}"
        PASS=$((PASS + 1))
    else
        printf "  FAIL  malformed counter (%s) produced a non-blocking hook result (out: '%s')\n" "${bad_count:-<empty>}" "$bc_out"
        FAIL=$((FAIL + 1))
    fi
    rm -rf "$bc_tmp"
done

echo ""
echo "── #887: commit and review loop in one Bash call ───────────"
# post-commit-consume-marker.sh spends the marker after the WHOLE call, so a PASS the
# review writes after the commit would be consumed by it. The gate refuses the shape
# before anything runs, keeping the PASS already held.
RRL='/bin/bash -p "/p/skills/litmus/scripts/run-review-loop.sh"'
run_marker_test "#887 commit then review loop in one call → block, marker kept" block "@STAGED@" 1 \
    "git commit -q -m x && git add b && $RRL"
run_marker_test "#887 review loop then commit in one call → block, marker kept" block "@STAGED@" 1 \
    "$RRL; git commit -m x"
run_marker_test "#887 bare script name as a command word → block, marker kept" block "@STAGED@" 1 \
    "git commit -m x && run-review-loop.sh"
run_marker_test "#887 script named only inside the message → allow" allow "@STAGED@" 1 \
    'git commit -m "docs: mention run-review-loop.sh"'
run_marker_test "#887 script path inside a multi-word message → allow" allow "@STAGED@" 1 \
    'git commit -m "see skills/litmus/scripts/run-review-loop.sh"'
run_marker_test "#887 script name as the whole message → allow" allow "@STAGED@" 1 \
    'git commit -m "run-review-loop.sh"'
run_marker_test "#887 script path as a pathspec → allow" allow "@STAGED@" 1 \
    'git commit -m x -- skills/litmus/scripts/run-review-loop.sh'
run_marker_test "#887 quoted script path with spaces → block, marker kept" block "@STAGED@" 1 \
    'git commit -m x && bash "/p with spaces/run-review-loop.sh"'
run_marker_test "#887 both inside bash -c → block, marker kept" block "@STAGED@" 1 \
    'bash -c "git commit -m x && /p/run-review-loop.sh"'
run_marker_test "#887 env-prefixed review loop → block, marker kept" block "@STAGED@" 1 \
    "git commit -m x && LITMUS_MODE=commit env /bin/bash -p /p/run-review-loop.sh"
run_marker_test "#887 env with an assignment after it → block, marker kept" block "@STAGED@" 1 \
    "git commit -m x && env LITMUS_MODE=commit /bin/bash -p /p/run-review-loop.sh"
run_marker_test "#887 bash -s -- script → block (shell options not interpreted, by design)" block "@STAGED@" 1 \
    "git commit -m x && bash -s -- run-review-loop.sh"
run_marker_test "#887 command -v script → block (not interpreted, by design)" block "@STAGED@" 1 \
    "git commit -m x && command -v run-review-loop.sh"
run_marker_test "#887 bash -n script → block (not interpreted, by design)" block "@STAGED@" 1 \
    "git commit -m x && bash -n skills/litmus/scripts/run-review-loop.sh"
run_marker_test "#887 command -pv script → block (not interpreted, by design)" block "@STAGED@" 1 \
    "git commit -m x && command -pv run-review-loop.sh"
run_marker_test "#887 bash -sc runs its command string → block, marker kept" block "@STAGED@" 1 \
    "git commit -m x && bash -sc /p/run-review-loop.sh"
run_marker_test "#887 bash -O extglob before the script → block, marker kept" block "@STAGED@" 1 \
    "git commit -m x && bash -O extglob /p/run-review-loop.sh"
run_marker_test "#887 env-prefixed git naming the script in its message → allow" allow "@STAGED@" 1 \
    "env git commit -m run-review-loop.sh"
run_marker_test "#887 VAR=-prefixed git naming the script in its message → allow" allow "@STAGED@" 1 \
    "FOO=bar git commit -m run-review-loop.sh"
run_marker_test "#887 script path with a directory named git → block, marker kept" block "@STAGED@" 1 \
    'git commit -m x && bash "/tmp/git scripts/run-review-loop.sh"'
run_marker_test "#887 git as bash -c's \$0 after the script → block, marker kept" block "@STAGED@" 1 \
    'git commit -m x && bash -c "/p/run-review-loop.sh" git'
run_marker_test "#887 review loop in a subshell → block, marker kept" block "@STAGED@" 1 \
    'git commit -m x && (/bin/bash -p /p/run-review-loop.sh)'
run_marker_test "#887 script named in a quoted heredoc message body → allow" allow "@STAGED@" 1 \
    $'git commit -F - <<\'EOF\'\nMentions run-review-loop.sh here\nEOF'
run_marker_test "#887 script run from a bash heredoc body → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m x && bash <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 unquoted git heredoc body is scanned (it can expand \$(...)) → block" block "@STAGED@" 1 \
    $'git commit -F - <<EOF\nMentions run-review-loop.sh here\nEOF'
run_marker_test "#887 << inside a quoted argument is not a heredoc → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m "mention <<\'X\'"; /p/run-review-loop.sh\nX'
run_marker_test "#887 quoted <<- git heredoc with a tab-indented delimiter → allow" allow "@STAGED@" 1 \
    $'git commit -F - <<-\'EOF\'\n\tMentions run-review-loop.sh\n\tEOF'
run_marker_test "#887 quoted git -C heredoc message body → allow" allow "@STAGED@" 1 \
    $'git -C . commit -F - <<\'EOF\'\nMentions run-review-loop.sh here\nEOF'
run_marker_test "#887 git -c before commit keeps the heredoc in the scan (config can run it) → block" block "@STAGED@" 1 \
    $'git -c core.x=y commit -F - <<\'EOF\'\nMentions run-review-loop.sh here\nEOF'
run_marker_test "#887 quoted git commit heredoc not read by git itself (-m, --edit) → block" block "@STAGED@" 1 \
    $'git commit --edit -m x <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 -F- given as the value of -m is not a stdin flag → block" block "@STAGED@" 1 \
    $'git -C . commit --edit -m -F- <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 quoted git commit --file=- heredoc message → allow" allow "@STAGED@" 1 \
    $'git commit --file=- <<\'EOF\'\nMentions run-review-loop.sh here\nEOF'
run_marker_test "#887 heredoc fed to a core.editor that reads stdin → block, marker kept" block "@STAGED@" 1 \
    $'git -c \'core.editor=bash -s --\' commit --edit -m x <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 whitelisted -q -s around -F - heredoc message → allow" allow "@STAGED@" 1 \
    $'git commit -q -F - -s <<\'EOF\'\nMentions run-review-loop.sh here\nEOF'
run_marker_test "#887 clustered -em taking -F- as its value → block" block "@STAGED@" 1 \
    $'git -C . commit -em -F- <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 -F- after -- is a pathspec, not a stdin flag → block" block "@STAGED@" 1 \
    $'git commit -- -F- <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 two -F stdin flags are not whitelisted → block" block "@STAGED@" 1 \
    $'git commit -F - -F x <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 words after the heredoc delimiter are not whitelisted → block" block "@STAGED@" 1 \
    $'git commit -F - <<\'EOF\' --edit\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 quoted heredoc body run by while-read-eval → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m x && while read -r l; do eval "$l"; done <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 live command after a git heredoc body → block, marker kept" block "@STAGED@" 1 \
    $'git commit -F - <<EOF\nmsg\nEOF\n/p/run-review-loop.sh'
run_marker_test "#887 live command after a skipped quoted git heredoc body → block, marker kept" block "@STAGED@" 1 \
    $'git commit -F - <<\'EOF\'\nmsg\nEOF\n/p/run-review-loop.sh'
run_marker_test "#887 heredoc read by bash with git as an argument → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m x; bash -s git <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 heredoc read by a git shell alias → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m x; git -c \'alias.review=! bash\' review <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 heredoc for a git subcommand other than commit is scanned → block" block "@STAGED@" 1 \
    $'git commit -m x; git log <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 heredoc opener inside a comment is not one → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m x # <<\'EOF\'\n/p/run-review-loop.sh\nEOF'
run_marker_test "#887 concatenated-quote heredoc delimiter is scanned → block, marker kept" block "@STAGED@" 1 \
    $'git commit -F - <<\'E\'\'OF\'\nmsg\nEOF\n/p/run-review-loop.sh\n: <<\'END\'\nE\'\'OF\nEND'
run_marker_test "#887 git heredoc opener after an escaped word and a comment → block, marker kept" block "@STAGED@" 1 \
    $'git commit -m fix\\ bug # ; git <<\':\'\n/p/run-review-loop.sh\n:'

# #1273: with the shell left inside .git, a state directory made in the design-token directory
# read as a broken token and blocked every session. Git refuses the commit there itself.
echo ""
echo "── the commit hooks write nothing inside .git (#1273) ──────"
gd_tmp=$(mktemp -d)
git -C "$gd_tmp" init -q
git -C "$gd_tmp" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m init
gd_tokens="$gd_tmp/.git/busdriver/design-review-needed.local.d"
mkdir -p "$gd_tokens"
for gd_hook in pre-commit-gate post-commit-consume-marker; do
    TOTAL=$((TOTAL + 1))
    gd_rc=0 gd_want=""
    [ "$gd_hook" = post-commit-consume-marker ] || gd_want="no working tree"
    gd_out=$(make_hook_input_cwd "git commit -m x" "$gd_tokens" | bash "hooks/gate-scripts/$gd_hook.sh" 2>/dev/null) || gd_rc=$?
    gd_left=$(ls -A "$gd_tokens")
    if [ "$gd_rc" = 0 ] && [ -z "$gd_left" ] \
        && if [ -n "$gd_want" ]; then [[ "$gd_out" == *'"block"'*"$gd_want"* ]]; else [ -z "$gd_out" ]; fi; then
        printf "  PASS  %s leaves the token directory empty\n" "$gd_hook"; PASS=$((PASS + 1))
    else
        printf "  FAIL  %s (rc=%s) left: %s; output: %s\n" "$gd_hook" "$gd_rc" "$gd_left" "$gd_out"; FAIL=$((FAIL + 1))
    fi
    rm -rf "$gd_tokens/.claude"
done
# The same when git cannot read the repository, so it gives no answer at all.
TOTAL=$((TOTAL + 1))
gd_rc=0
rm "$gd_tmp/.git/HEAD"
make_hook_input_cwd "git commit -m x" "$gd_tokens" | bash hooks/gate-scripts/post-commit-consume-marker.sh >/dev/null 2>&1 || gd_rc=$?
if [ "$gd_rc" = 0 ] && [ -z "$(ls -A "$gd_tokens")" ]; then
    printf "  PASS  post-commit-consume-marker writes nothing there without git's answer\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  post-commit-consume-marker, no answer from git (rc=%s), left: %s\n" "$gd_rc" "$(ls -A "$gd_tokens")"; FAIL=$((FAIL + 1))
fi
# And in a bare repository when safe.bareRepository=explicit makes git refuse to answer.
TOTAL=$((TOTAL + 1))
gd_rc=0
gd_tokens="$gd_tmp/bare/busdriver/design-review-needed.local.d"
git init -q --bare "$gd_tmp/bare"
mkdir -p "$gd_tokens"
git config --file "$gd_tmp/gitconfig" safe.bareRepository explicit
make_hook_input_cwd "git commit -m x" "$gd_tokens" | GIT_CONFIG_GLOBAL="$gd_tmp/gitconfig" bash hooks/gate-scripts/post-commit-consume-marker.sh >/dev/null 2>&1 || gd_rc=$?
if [ "$gd_rc" = 0 ] && [ -z "$(ls -A "$gd_tokens")" ]; then
    printf "  PASS  post-commit-consume-marker writes nothing in a bare repository git refuses to read\n"; PASS=$((PASS + 1))
else
    printf "  FAIL  post-commit-consume-marker, refused bare repository (rc=%s), left: %s\n" "$gd_rc" "$(ls -A "$gd_tokens")"; FAIL=$((FAIL + 1))
fi
rm -rf "$gd_tmp"

# ── Results ───────────────────────────────────────────────────────────

echo ""
echo "── Results: $PASS/$TOTAL passed ────────────────────────────"
if [ "$FAIL" -gt 0 ]; then
    echo "   $FAIL FAILED"
    exit 1
fi
echo "   All passed."
exit 0
