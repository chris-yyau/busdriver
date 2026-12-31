#!/bin/bash
# grok-review-home.sh — the private grok home one review runs in (#1228).
#
# INVOKED ONLY BY resolve-cli.sh, as
# `/usr/bin/env -i /bin/bash -p <this file> open <home> <budget-seconds>` and
# `... close <home> <dir>`, where <home> is the home grok_sandbox_preflight
# derived. Nothing else is inherited.
#
# WHY. grok's sandbox always lets it read its own $GROK_HOME, and no deny entry
# can take that back without breaking grok. With GROK_HOME=~/.grok a review
# could read ~/.grok/sessions: every earlier grok conversation, for every
# project. So each review gets a home of its own under ~/.grok/busdriver-homes,
# and the kernel then denies the rest of ~/.grok (measured on macOS and Linux,
# ADR 0081).
#
# open  prints `DIR=<path>` and exits 0, or prints `WHY=review-home` and exits 1.
#       It never leaves a half-made home behind, and never falls back.
# close moves the transcripts to ~/.grok/sessions and deletes the home. It
#       always exits 0: the review is over, so a failure is only reported.

set -u
umask 077
PATH=/usr/bin:/bin
mode="${1:-}"
home="${2:-}"
grok="$home/.grok"
base="$grok/busdriver-homes"
dir=""

why() {
  if [[ -n "$dir" ]] && ! /bin/rm -rf -- "$dir" 2>/dev/null; then
    echo "busdriver: could not delete the unfinished private grok home $dir (it may hold a link to your grok login); delete it by hand" >&2
  fi
  printf 'WHY=review-home\n'
  exit 1
}

# Only a home this script made: the name mktemp gave it, directly under $base.
is_home() {
  [[ "$home" == /?* && "$1" == "$base"/run.* && "${1#"$base"/run.}" =~ ^[A-Za-z0-9]{6}$ && -d "$1" && ! -L "$1" && ! -L "$base" && ! -L "$grok" ]]
}

# A finished home: keep its transcripts where grok's own sessions live, then
# delete it. A session is a directory below its project's one; grok's own
# commands/ sits there too. grok could write under sessions/, so no link is
# moved or followed, and nothing already there is replaced. Whatever the reason,
# a session still here after that, or a tree that cannot be searched for one,
# keeps sessions/; only the rest, the login included, goes.
finish() {
  local d="$1" cwd s dest left
  shopt -s dotglob
  # grok renews an expired login at start-up, before its sandbox applies, and on
  # Linux that replaces the link here instead of the operator's file. The auth
  # check before the dispatch makes this rare; it must not pass unseen.
  if [[ -f "$d/login.inode" && "$(/bin/ls -i -- "$d/auth.json" 2>/dev/null)" != "$(/usr/bin/head -c 4096 "$d/login.inode" 2>/dev/null)" ]]; then
    echo "busdriver: grok renewed its login inside a review's private home, which is now deleted. If grok asks you to sign in, run 'grok login'." >&2
  fi
  for cwd in "$d"/sessions/*/; do
    cwd="${cwd%/}"
    [[ -d "$cwd" && ! -L "$cwd" && ! -L "$d/sessions" ]] || continue
    dest="$grok/sessions/${cwd##*/}"
    for s in "$cwd"/*/; do
      s="${s%/}"
      [[ "${s##*/}" != commands && -d "$s" && ! -L "$s" ]] || continue
      [[ -d "$dest" ]] || /bin/mkdir -- "$dest" 2>/dev/null
      [[ -L "$dest" || ! -d "$dest" || -e "$dest/${s##*/}" ]] || /bin/mv -n -- "$s" "$dest/" 2>/dev/null
    done
  done
  left="$(/usr/bin/find "$d/sessions" -mindepth 2 -maxdepth 2 -type d ! -name commands -print -quit 2>/dev/null)" || left="unreadable"
  if [[ -n "$left" && -e "$d/sessions" ]]; then
    echo "busdriver: could not move every grok review transcript to ~/.grok/sessions; the rest is in $d/sessions" >&2
    /usr/bin/find "$d" -mindepth 1 -maxdepth 1 ! -name sessions -exec /bin/rm -rf -- {} + 2>/dev/null
    [[ "$(/bin/ls -A -- "$d" 2>/dev/null)" == sessions ]]
  else
    /bin/rm -rf -- "$d" 2>/dev/null
  fi || echo "busdriver: could not delete the private grok home $d (it holds a link to your grok login); delete it by hand" >&2
}

# Before any other check: close's stdout is the review's, so it prints nothing there.
if [[ "$mode" == close ]]; then
  if is_home "${3:-}"; then finish "$3"; else echo "busdriver: not a private grok home, left alone: ${3:-}" >&2; fi
  exit 0
fi
[[ "$mode" == open && "$home" == /?* && -d "$grok" && -r "$grok" && ! -L "$grok" ]] || why

/bin/mkdir -m 700 -- "$base" 2>/dev/null || :
[[ -d "$base" && ! -L "$base" && -O "$base" ]] || why
/bin/chmod 700 "$base" 2>/dev/null || why

# Homes a killed dispatch left behind: a day old, and past the time budget the
# dispatch wrote down, since a caller may ask for a very long review.
now="$(/bin/date +%s)"
[[ "$now" =~ ^[0-9]+$ && "${3:-}" =~ ^0*([0-9]{1,9})$ ]] || why
# A day of slack: the review's own clock starts later, after this set-up.
until=$((now + 10#${BASH_REMATCH[1]} + 86400))
stale="$(/usr/bin/find "$base" -mindepth 1 -maxdepth 1 -type d -name 'run.*' -mmin +1440 2>/dev/null)" \
  || echo "busdriver: could not look for old private grok homes in $base; some may be left there" >&2
while IFS= read -r old; do
  is_home "$old" || continue
  # No such file: the dispatch died before it was written, or finish kept only
  # transcripts. One that is there but cannot be read as past is left alone.
  if [[ -e "$old/expires" ]]; then
    [[ -f "$old/expires" ]] || continue
    exp="$(/usr/bin/head -c 20 "$old/expires" 2>/dev/null)"
    [[ "$exp" =~ ^[0-9]{1,12}$ ]] || continue
    (( 10#$exp <= now )) || continue
  fi
  finish "$old"
done <<< "$stale"

dir="$(/usr/bin/mktemp -d "$base/run.XXXXXX" 2>/dev/null)" || { dir=""; why; }
is_home "$dir" || { dir=""; why; }
printf '%s\n' "$until" 2>/dev/null > "$dir/expires" || why
/bin/mkdir -- "$dir/sessions" 2>/dev/null || why

# grok takes the profile from $GROK_HOME/sandbox.toml, and from the reviewed
# tree when that file does not define it. So the copy is what gets validated
# here: the file checked is the file loaded.
[[ -f "$grok/sandbox.toml" && ! -L "$grok/sandbox.toml" ]] || why
/bin/cp -- "$grok/sandbox.toml" "$dir/sandbox.toml" 2>/dev/null || why
/usr/bin/env -i /bin/bash -p "${BASH_SOURCE[0]%/*}/grok-preflight.sh" "$dir/sandbox.toml" >/dev/null 2>&1 || why

# The operator's settings and policy, so the review keeps its model, its
# compatibility switches and any managed pin. Not copied: hooks, skills,
# plugins, MCP credentials and folder trust, which a review does not need. That
# includes the optional memory hook, which has delivered nothing since grok
# 1.0.116 (it cannot write its marker under this sandbox): #1732 replaces it, and
# the prefetched pages it would show, with something that works.
for f in "$grok"/config.toml "$grok"/AGENTS.md "$grok"/agent_id "$grok"/disabled-hooks \
         "$grok"/experiments_remote_opt_out "$grok"/managed_config.* "$grok"/requirements.* "$grok"/team_hooks.*; do
  [[ ( -e "$f" || -L "$f" ) && "$f" != *.lock ]] || continue
  [[ -f "$f" ]] || why
  /bin/cp -- "$f" "$dir/" 2>/dev/null || why
done

# A hard link, so there is one login and not a second copy of it. grok refuses
# a login outside $GROK_HOME under this sandbox. No auth.json is fine: a model
# with its own API key needs none (#970), and grok itself refuses otherwise.
if [[ -e "$grok/auth.json" || -L "$grok/auth.json" ]]; then
  [[ -f "$grok/auth.json" && ! -L "$grok/auth.json" ]] || why
  /bin/ln -- "$grok/auth.json" "$dir/auth.json" 2>/dev/null || why
  # finish compares this, to tell a login grok replaced here from the link.
  /bin/ls -i -- "$dir/auth.json" 2>/dev/null > "$dir/login.inode" || why
fi

printf 'DIR=%s\n' "$dir"
exit 0
