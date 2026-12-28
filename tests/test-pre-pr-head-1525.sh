#!/usr/bin/env bash
# Regression tests for #1525 -- pre-pr-gate.sh never read --head of a gh pr create. It checked
# that the diff of the checked-out commit was reviewed, and allowed a PR for any other branch.
# GitHub must now say that a branch --head names is at the commit checked out here.
set -u
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/hooks/gate-scripts/pre-pr-gate.sh"
export BUSDRIVER_STATE_DIR=.claude

TMP=""
trap 'rm -rf ${TMP:+"$TMP"}' EXIT
TMP="$(mktemp -d)" || TMP=""
[[ -n "$TMP" && -d "$TMP" ]] || { echo "  FAIL  mktemp -d"; exit 1; }
R="$TMP/repo"
mkdir -p "$R/.claude" || { echo "  FAIL  mkdir"; exit 1; }

# A checkout whose PR review is valid, built as tests/test-pre-pr-gate.sh builds it:
# origin/main at the first commit, one more commit, marker and both artifacts bound
# to the base...HEAD diff hash.
{
    git -C "$R" init -q &&
    printf 'a\n' > "$R/f" && git -C "$R" add f &&
    git -C "$R" -c user.email=t@t -c user.name=t commit -qm init &&
    git -C "$R" update-ref refs/remotes/origin/main HEAD &&
    git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main &&
    printf 'a\nb\n' > "$R/f" && git -C "$R" add f &&
    git -C "$R" -c user.email=t@t -c user.name=t commit -qm change
} || { echo "  FAIL  fixture repo"; exit 1; }
MB=$(git -C "$R" merge-base origin/main HEAD)
TIP=$(git -C "$R" rev-parse --verify HEAD)
H=$(git -C "$R" --no-replace-objects -c color.ui=never -c core.quotePath=false diff --no-ext-diff \
        --no-textconv --full-index --ignore-submodules=none "$MB...$TIP" \
    | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)
NOW=$(date +%s)
printf '%s' "$H" > "$R/.claude/pr-review-passed.local"
printf '{"status":"PASS","model":"codex","diff_hash":"%s","ts":%s}\n' "$H" "$NOW" > "$R/.claude/pr-codex-lead.local.json"
printf '{"status":"PASS","model":"opus","diff_hash":"%s","ts":%s,"issues":[]}\n' "$H" "$NOW" > "$R/.claude/pr-backstop-verdict.local.json"

PASS=0
FAIL=0
SELECTOR="names the branch"

# allow | block:head | block:other | crash: the hook's JSON decision, not its text.
decide() {
    local payload out
    payload=$(python3 -I -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2") \
        || { echo crash; return; }
    out=$(printf '%s' "$payload" | (cd "$1" && bash "$GATE" 2>/dev/null)) || { echo crash; return; }
    [[ -z "$out" ]] && { echo allow; return; }
    python3 -I -c '
import json, sys
try:
    d = json.loads(sys.argv[1])
except ValueError:
    print("crash"); sys.exit()
deny = d.get("hookSpecificOutput", {}).get("permissionDecision") == "deny"
if d.get("decision") != "block" or not deny:
    print("crash")
else:
    print("block:head" if sys.argv[2] in d.get("reason", "") else "block:other")
' "$out" "$SELECTOR" || echo crash
}

expect() {   # expect <want> <cwd> <command>
    local got
    got=$(decide "$2" "$3")
    if [[ "$got" = "$1" ]]; then
        PASS=$((PASS + 1)); echo "  ok    $1  $3"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL  want $1, got $got  $3"
    fi
}

# GitHub, as a stub gh: one "<repo> <ref> <commit>" line per branch, "wait" for no answer in
# time. {owner}/{repo} is the repository gh picks by itself. Tracking refs say otherwise on
# purpose: another checkout force-pushed stale, and nobody here fetched it.
mkdir "$TMP/bin" || { echo "  FAIL  mkdir"; exit 1; }
cat > "$TMP/bin/gh" <<STUB
#!/usr/bin/env bash
if [[ "\$*" = "repo set-default --view" ]]; then cat "$TMP/default" 2>/dev/null; exit 0; fi
[[ "\$1" = api && "\$2" = repos/*/compare/*...* && "\$3 \$4" = "--jq .status" ]] || exit 2
repo="\${2#repos/}"; ref="\${repo##*...}"; repo="\${repo%...*}"
base="\${repo##*/compare/}"; repo="\${repo%/compare/*}"
at=\$(awk -v r="\$repo" -v h="\$ref" '\$1 == r && \$2 == h { print \$3 }' "$TMP/branches")
case "\$at" in
    "") echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    wait) exec sleep 30 ;;
    "\$base") echo identical ;;
    *) echo ahead ;;
esac
STUB
chmod +x "$TMP/bin/gh" || { echo "  FAIL  chmod"; exit 1; }
export PATH="$TMP/bin:$PATH"
HEADS="refs%2Fheads%2F"
cat > "$TMP/branches" <<BRANCHES
{owner}/{repo} ${HEADS}topic $TIP
{owner}/{repo} ${HEADS}Feat%2Fx $TIP
{owner}/{repo} ${HEADS}other $MB
{owner}/{repo} ${HEADS}stale $MB
{owner}/{repo} ${HEADS}slow wait
{owner}/{repo} me%3A${HEADS}topic $TIP
{owner}/{repo} them%3A${HEADS}topic $MB
{owner}/{repo} v1 $TIP
{owner}/{repo} ${HEADS}%24B $TIP
{owner}/{repo} ${HEADS}other~1 $TIP
{owner}/{repo} ${HEADS}%2Ftopic $TIP
{owner}/{repo} ${HEADS}%7Btopic%2Cother%7D $TIP
{owner}/{repo} ${HEADS}%24%28git%20branch%20--show-current%29 $TIP
them/repo ${HEADS}only2 $TIP
them/repo ${HEADS}topic $MB
BRANCHES
{
    git -C "$R" update-ref refs/remotes/origin/stale "$TIP" &&
    git -C "$R" update-ref refs/remotes/origin/unpushed "$TIP"
} || { echo "  FAIL  fixture refs"; exit 1; }

echo "=== A. a branch at the reviewed commit, in every spelling gh takes ==="
for c in \
    "gh pr create --fill" \
    "gh pr create --fill --head topic" \
    "gh pr create --fill -H topic" \
    "cd $R && gh pr create --base main --head topic --title 'use --head other' --body b" \
    "gh pr create --fill -mHead" \
    'gh pr create --title="$T" --body "$(cat b.md)"' \
    'gh pr create -t"$(cat t.txt)" --body="$(cat b.md)"' \
    'gh pr create --title "${T:-Fix @mentions}" --body "me@x.y"' \
    'gh pr create --title "${T:-"$U"}" --body "${T:-"a b"} $U"' \
    'GH_TOKEN=$TOKEN gh pr create --fill' \
    "(gh pr create --fill --head topic)" \
    "gh pr create --head topic --title t -F=- <<'EOF'
It's \$X.
EOF" \
    "gh pr create --head topic --title t --body-file - <<'EOF'
It's \$X.
EOF" \
    'gh pr create --title "Fix ${#files[@]} files" --body d --head topic' \
    'gh pr create --title Fix --body "${B:-Contact [@]support}" --head topic' \
    "gh pr create --fill --head topic | grep -v draft" \
    "printf '%s\\n' ok; gh pr create --fill --head topic" \
    "gh pr create --fill --head topic </dev/null" \
    'gh pr create --title normal --body "-tHello"' \
    'gh pr create --title Fix --body "-H Authorization: Bearer x" --label --head' \
    'gh pr create --fill --title --head' \
    'gh pr create --fill --attach -Hphoto.png' \
    'gh pr create -t "$T" --body "$B"' \
    "gh pr create --title={a,b} --body '-H Authorization: Bearer x'" \
    'gh pr create -t"${T}fix" --body "$B"' \
    'gh pr create --title fix --body "PID: ${!}"' \
    'gh pr create -t"fix(api): retry" --body "$B"' \
    'gh pr create -t"${#}" --body "$B"' \
    'gh pr create --title Fix --body "${B:-Build $$@host}"' \
    'gh pr create -t"fix(api): $(git log -1 --format=%s)" --body "$B"' \
    "gh pr create -t\"\$T\" --body '-H Authorization: Bearer x'" \
    'gh pr create --title Fix --body "${B:-$(printf %s "$@")}"' \
    "gh pr create --fill 2>&1 --head topic >&2 | tail -1" \
    "gh pr create --head topic --title t --body 'Example: \${A:=y}'" \
    "gh pr create --head topic --body \"\$(cat <<EOF
git push and \\\`git push\\\`
EOF
)\"" \
    "# one PR
gh pr create --fill --head topic" \
    "set -e; cd $R || exit 1; [ -f b.md ] && git rev-parse -q --verify HEAD; gh pr create --fill --head topic" \
    "gh pr create --title=Fix[123] --body ok" \
    "gh pr create -tFix? --body=a{b,c} --label a{b,c} --head topic" \
    "gh pr create --title Why? --body fix[1]* --head topic" \
    "gh pr create --head topic --title \"\$(git rev-parse --short HEAD 2>/dev/null)\" --body 'a > b'" \
    'gh pr create --title "$(head -1 "$F")" --body "$(sed 1d "$F" | tr -d "*?")"' \
    "gh pr create --head topic --body \"\$(cat <<'EOF'
It's \`git push\` and \$X, \"quoted\".
EOF
)\"" \
    'gh pr create --title "`cat t.txt`" --body "a \`b\` c"' \
    'gh pr create --title "$T" --body "costs $5, a {b,c} *" --body-file "$S/b.md"' \
    "gh pr create --title 'it'\\''s \$T' --body 'a \`b\` \$C'" \
    "gh pr list --head other; gh pr create --fill" \
    "cd \"\$(git rev-parse --show-toplevel)\" && gh pr create --fill --head topic" \
    "git push && gh pr create --fill"; do
    expect allow "$R" "$c"
done

# A body file is read at once unless it is a FIFO, which holds the create back past the check (#1552).
BF="$TMP/body.md"
BSNL=$'\\\n'       # a backslash and a newline, which single quotes keep
{ echo text > "$BF" && mkfifo "$TMP/fifo" "$TMP/body.${BSNL}md" && ln -s "$BF" "$TMP/link.md" && ln -s "$TMP/fifo" "$TMP/fifolink" &&
    dd if=/dev/zero of="$TMP/big.md" bs=1048576 count=1 2>/dev/null &&
    dd if=/dev/zero of="$TMP/fits.md" bs=1048575 count=1 2>/dev/null &&
    echo text > "$TMP/é.md"; } || { echo "  FAIL  body files"; exit 1; }
echo "=== A2. a body file that is there, named by its whole path, is allowed ==="
for c in \
    "gh pr create --base main --head topic --title 'fix: x' --body-file $BF" \
    "cd '$R' && gh pr create --base main --head topic --title 'fix: x' --body-file '$TMP'/body.md 2>&1 | tail -1" \
    "gh pr create --head topic --title t --body-file=\"$BF\" --draft" \
    "gh pr create -H topic -t t -F $BF" \
    "gh pr create -dF$BF -t t -H topic" \
    "gh pr create --head topic --title t --body-file $TMP/fits.md" \
    "gh pr create --head topic --title t --body\"-file\" $BF" \
    "gh pr create --head topic --title t -\"F\" $BF" \
    "gh pr create --head topic --title 100% --body-file $BF" \
    "gh pr create --head topic --title fix#1552 --body-file $BF" \
    "gh pr create --head topic --title fix\\ it --body-file $BF" \
    "gh pr create --head topic --title \"say \\\"hi\\\" for \\\$5\" --body-file $BF" \
    "gh pr create --head topic --title 'it'\\''s \`x\` \$X' --body-file $BF" \
    "gh pr create --head topic --title t \\
  --body-file $BF" \
    "gh pr create --head topic --title t --body-file $TMP/link.md"; do
    expect allow "$R" "$c"
done
# Opening the FIFO would run into the parser's deadline, which is block:other.
echo "=== A3. any other file still blocks, and the gate opens none ==="
# shellcheck disable=SC2016  # the dollar signs are for the gate to read
for c in \
    "gh pr create --head topic --title t --body-file $TMP/fifo" \
    "gh pr create -dF $TMP/fifo -t t -H topic" \
    "gh pr create --head topic --title t --body-file $TMP/fifolink" \
    "gh pr create --head topic --title t --body-file $BF --body-file $TMP/fifo" \
    "gh pr create --head topic --title t --body-file $TMP" \
    "gh pr create --head topic --title t --body-file $TMP/missing.md" \
    "gh pr create --head topic --title t --body-file $BF # don't" \
    "gh pr create --head topic --title t --body-file $BF # note" \
    "gh pr create --head topic --title t --body-file '$TMP/body.${BSNL}md'" \
    "gh pr create --head topic '--titl${BSNL}e' t --body-file $BF" \
    "gh pr create --head topic --title \"\$(echo \"it's\")\" --body-file $BF" \
    "gh pr create --head topic --title \"\$(echo \"it's\")\" -t \"\${E#'}\" --body-file \"'$BF'\" -t \"\${E#'}\"" \
    "gh pr create --head topic --title t --body-file $R/../body.md" \
    "gh pr create --head topic --title t --body-file /proc/self/cwd/f" \
    "gh pr create --head topic --title t --body-file $TMP/é.md" \
    "gh pr create --head topic --title t --body-file \"'$BF'\" # don't" \
    "# don't
gh pr create --head topic --title t --body-file \"'$BF'\"" \
    "gh pr create --head topic --title \"\$(echo case x in esac \"'\")\" --body-file \"'$BF'\"" \
    "echo \"\$(echo case x in esac)\"; gh pr create --head topic --title t --body-file \"'$BF'\" # don't" \
    "gh pr create --head topic --title t --body-file /dev/stdin" \
    "gh pr create --head topic --title t --body-file $TMP/big.md" \
    "gh pr create --head topic --title t --body-file $BF"'"$X"' \
    "gh pr create --head topic --title t --body-file $TMP/bod?.md" \
    'gh pr create --head topic --title t --body-file "$S/body.md"' \
    "gh pr create --head topic --title t --body-file f" \
    "gh pr create --head topic --fill --template $BF" \
    "gh pr create --head topic --title t --body b --attach $BF" \
    "gh pr create --head topic --recover $BF" \
    "gh pr create --head other --title t --body-file $BF" \
    "gh pr create --head topic --title t --body-file $BF; git push -f" \
    "cp $TMP/fifo $BF; gh pr create --head topic --title t --body-file $BF"; do
    expect block:head "$R" "$c"
done
# The rows above cannot tell a path that is refused as written from one with no such file.
# shellcheck disable=SC2016  # the dollar sign is part of a path
if PYTHONPATH="$ROOT/hooks/gate-scripts/lib" python3 -S -c '
import sys
from gitcmd_detect import _WHOLE_PATH_RE as whole
no = ["/dev/shm/b.md", "/proc/self/cwd/b.md", "/sys/b.md", "/a/../b.md", "/a/./b.md", "/a//b.md", "//dev/b.md", "/a/", "b.md", "~/b.md", "/a b.md", "/a/$X"]
yes = ["/b.md", "/tmp/a..b.md", "/tmp/.h/b.md", "/devs/b.md", "/a/dev/b.md"]
sys.exit([p for p in no if whole.fullmatch(p)] + [p for p in yes if not whole.fullmatch(p)] or 0)'; then
    PASS=$((PASS + 1)); echo "  ok    the paths that may name a body file"
else
    FAIL=$((FAIL + 1)); echo "  FAIL  the paths that may name a body file"
fi

# A look at the file that hangs, as on a dead network mount, must block and not outlast the hook. The
# output is captured, as the gate does, so a child that held it open would be waited for.
# The stub leaves its pid, which shows that it ran and lets the test see that it was killed.
# shellcheck disable=SC2016  # the dollar signs are for the stub
if ! { printf '#!/bin/sh\necho $$ > "$0.pid"\nexec sleep 20\n' > "$TMP/hang" && chmod +x "$TMP/hang"; }; then
    echo "  FAIL  hang"; exit 1
fi
SECONDS=0
got=$(PYTHONPATH="$ROOT/hooks/gate-scripts/lib" python3 -S -c '
import sys
import gitcmd_detect as g
g._FIND = sys.argv[1]
print(g.gh_pr_create_has_company("gh pr create --head topic -t t -F " + sys.argv[2]))' "$TMP/hang" "$BF")
HUNG=$(cat "$TMP/hang.pid" 2>/dev/null)
if [[ "$got" = "True" && "$SECONDS" -lt 10 && -n "$HUNG" ]] && ! kill -0 "$HUNG" 2>/dev/null; then
    PASS=$((PASS + 1)); echo "  ok    a look that hangs blocks after ${SECONDS} s, and is killed"
else
    FAIL=$((FAIL + 1)); echo "  FAIL  a look that hangs: got '$got' after ${SECONDS} s, pid '$HUNG'"
fi

SEP=$(printf '\342\200\250')   # U+2028, which git allows in a branch name: not a line break
NBSP=$(printf '\302\240')      # nor is a no-break space a blank
echo "=== B. any other branch blocks (main allowed every one) ==="
# shellcheck disable=SC2016  # the dollar signs are for the gate to read
for c in \
    "gh pr create --fill --head other" \
    "gh pr create -dfHother" \
    "gh --head other pr create --fill" \
    "gh pr create --fill --head topic --head other" \
    "gh pr create --fill --head topic && gh pr create --fill --head other" \
    "gh pr create --fill --head unpushed" \
    "gh pr create --fill --head 'topic>x'" \
    "gh pr create --fill --head stale" \
    "gh pr create --fill --head them:topic" \
    "gh pr create --fill --head v1" \
    "gh pr create --fill --head {owner}:topic" \
    "gh pr create --fill --head x...topic" \
    "gh pr create --fill --head other~1" \
    "gh pr create --fill --head topic$SEP${SEP}topic" \
    "git push origin HEAD~1:topic && gh pr create --fill --head topic" \
    "echo x >.git/config; gh pr create --fill --head topic" \
    "gh pr create --title t --head topic --body-file - <<EOF
\$(git push -f)
EOF" \
    "{ gh pr create --fill --head topic; } <<EOF
\$(git push -f)
EOF" \
    "bash -c 'gh pr create --fill --head topic &'; git push" \
    "gh pr create --fill --head topic 2>\"\$F\"" \
    "printf -vGH_REPO them/repo; gh pr create --fill --head topic" \
    "set -a; : \"\${GH_REPO:=them/repo}\"; gh pr create --fill --head topic" \
    "gh pr create --head topic --title t --body \"\`echo \\\`git push -f\\\`\`\"" \
    "gh pr create --head topic --title t --body \"\$(cat <<'E'
E
git push -f
cat <<'E'
E
)\"" \
    "gh pr create -t{x,} --body --head=other" \
    'gh pr create -t"$T" --body --he"$AD"=other' \
    'gh pr create -t"$T" -b -dHother' \
    'gh pr create --fill --attach -t --head=other' \
    'gh pr create -t* --body --head=other' \
    'gh pr create -t"$T" --body "$B"' \
    'gh pr create -t"$T" --body --head="$(printf other)" -b description' \
    "gh pr create -t\"\$T\" --body '-Hfeature${NBSP}other'" \
    "gh pr create -t\"\$(printf '')\" --body --head=other" \
    'gh pr create --title Fix --body "${B:-$@}" --head topic' \
    'gh pr create --title x{,} --body --head=other' \
    'gh pr create --title "x" --he[a=[d]=other' \
    'gh pr create --fill --attach=a.png --new-flag -t --head=other' \
    "gh pr create --title \"\$(case x in x) echo y;; esac)\" --body b 2>&1 --head other" \
    "gh pr create --fill 2>&\\
--Hother" \
    'set -- t --head other; X=@; gh pr create --body b --title "${!X}"' \
    "shopt -s nullglob; gh pr create --title Fix* --body --head=other" \
    "git -c alias.log='!git push' log; gh pr create --fill --head topic" \
    'git log -1 "$output"; gh pr create --fill --head topic' \
    "sleep 600 && gh pr create --fill --head topic" \
    "gh pr create --fill --head topic; sleep 1 & wait" \
    "head -n 1 fifo && gh pr create --fill --head topic" \
    "true < fifo && gh pr create --fill --head topic" \
    "gh pr create --fill --head topic < fifo" \
    'gh pr create --head topic --body "$(cat fifo)"' \
    'printf "$(echo -v)" GH_REPO them/repo; gh pr create --fill --head topic' \
    'gh pr create --title Fix --body "${(@s:,:):-text,--head,other}"' \
    'gh pr create --title $! --body --head=other -b text' \
    'gh pr create --title Fix --body "${a[1,-1][@]}"' \
    'gh pr create --title Fix --body "${=x:-text --head other}"' \
    'gh pr create --title Fix --body "${a:-$=x}"' \
    'gh pr create --head topic --title Fix --body-file fifo' \
    'git status -s; gh pr create --fill --head topic' \
    'gh pr create --head topic --title "$(git log -1 --format=%s)" --body b' \
    'gh pr create -dF fifo -H topic' \
    "cat fifo | gh pr create --head topic --title 'a << b' --body-file -" \
    "gh repo set-default them/repo && gh pr create --fill --head topic" \
    "GIT_DIR=/tmp/other/.git gh pr create --fill --head topic" \
    "gh pr create --title Fix\\ #123 --body ok --head other" \
    "gh pr create --head topic --body \"\$(cat b.md 2>&1 >.git/config)\"" \
    "gh pr create --fill --head topic &
git push" \
    "gh pr create --fill --head topic |
git push" \
    "until gh pr create --fill --head topic; do git push; done" \
    "gh pr create --fill '--hea'? other" \
    "(gh pr create --fill --head other)" \
    "gh pr create --fill --head topic --title 'a # b' --head other" \
    "gh pr create --fill --head topic#x" \
    "gh pr create --head topic --body \"\$(cat <<EOF
it is \`./push.sh\`
EOF
)\"" \
    "gh pr create --fill --head {topic,other}" \
    'gh pr create --fill $HEAD_ARGS' \
    'gh pr create --he"$AD"=other' \
    "gh pr create --fill --title [a-z]*" \
    'gh pr create --fill "${ARGS[@]}"' \
    'gh pr create --fill --title "${!A@}"' \
    'gh pr create --fill --title "${T:-$@}"' \
    "gh pr create --title \"\$(cat <<'E'
a
E
)\"\$ARGS\"\$(cat <<'E'
b
E
)\"" \
    "gh pr create --fill {--head,other}" \
    "gh pr create --title=x -d?other" \
    "gh pr create --milestone --head=[ot]*" \
    'gh pr create -t"$T" --body --head=other' \
    'gh pr create -t"$T" -t"$T" --body -H other' \
    "gh pr create --title {fix-{id},--head,other} --body ok" \
    'GH_TOKEN=$TOKEN gh pr create --fill $ARGS' \
    'gh pr create --fill --head "$B"' \
    "GH pr create --fill --head other" \
    "bash -c 'gh pr create --fill --head other'" \
    "gh pr create --fill --head $'other'" \
    "{ gh pr create --fill --head topic; } <<< \"\$(git push -f)\"" \
    "bash -c 'echo \"\$(gh pr create --fill --head topic)\" &'; git push -f" \
    "echo '\"\$(cat <<E
'; git push -f; echo '
E
)\"'; gh pr create --fill --head topic" \
    "gh pr create --head topic --title t --body \"\$(cat <<'E'
a
E)\"; git push -f; echo \"
E
)\"" \
    "gh pr create --head topic --title t --body-file - << -EOF
\$(git push -f)
-EOF" \
    "true # it's
gh pr create --fill --head other"; do
    expect block:head "$R" "$c"
done

echo "=== accepted: with --head, anything else that runs blocks too, after the create as well ==="
for c in \
    "gh pr create --fill --head topic && gh pr view" \
    "gh pr create --fill --head topic; git push" \
    "url=\$(gh pr create --fill --head topic)" \
    "bash -c 'gh pr create --fill --head topic'" \
    "gh pr create --fill --head topic >pr.log" \
    'gh pr create -t"${T:-fix}" --body "$B"'; do
    expect block:head "$R" "$c"
done
# A value with a substitution hides the create's words, and an older check blocks that.
expect block:other "$R" "env -C /tmp gh pr create --fill --head topic"   # refused before its head is read (#1381)
expect block:other "$R" "GH_TOKEN=\$(gh auth token) gh pr create --title t --body b --head other"

echo "=== C. the repository gh repo set-default chose is the one asked ==="
echo them/repo > "$TMP/default"
expect allow "$R" "gh pr create --fill --head only2"
expect block:head "$R" "gh pr create --fill --head topic"
echo "ghe.example.com/them/repo" > "$TMP/default"
expect block:head "$R" "gh pr create --fill --head topic"
rm "$TMP/default"
expect block:head "$R" "gh pr create --fill --head only2"

echo "=== D. no answer blocks, inside the 10 s hook timeout ==="
SECONDS=0
expect block:head "$R" "gh pr create --fill --head slow && gh pr create --fill --head topic --head slow"
if [[ "$SECONDS" -ge 5 && "$SECONDS" -lt 10 ]]; then   # it waited for gh, then gave up
    PASS=$((PASS + 1)); echo "  ok    blocked after ${SECONDS} s"
else
    FAIL=$((FAIL + 1)); echo "  FAIL  took ${SECONDS} s"
fi
mv "$TMP/branches" "$TMP/away"
expect block:head "$R" "gh pr create --fill --head topic"
expect allow "$R" "gh pr create --fill"
mv "$TMP/away" "$TMP/branches"

echo "=== E. a checkout that moved on since the push no longer matches ==="
git -C "$R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m more || { echo "  FAIL  commit"; exit 1; }
expect block:head "$R" "gh pr create --fill --head topic"
expect allow "$R" "gh pr create --fill"

echo "=== F. the operator's skip file still applies ==="
SKIP="$R/.claude/skip-litmus.local"
: > "$SKIP"
python3 -I -c 'import os,sys,time; t=time.time()-120; os.utime(sys.argv[1],(t,t))' "$SKIP"
expect allow "$R" "gh pr create --fill --head other"
if [[ -e "$SKIP" ]]; then
    FAIL=$((FAIL + 1)); echo "  FAIL  the skip file was not consumed"
else
    PASS=$((PASS + 1)); echo "  ok    the skip file was consumed"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
