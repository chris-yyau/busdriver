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
# ADR 0082).
#
# open  prints `DIR=<path>` and exits 0, or prints `WHY=review-home` and exits 1.
#       It never leaves a half-made home behind, and never falls back.
# close moves the transcripts to ~/.grok/sessions and deletes the home. It
#       always exits 0: the review is over, so a failure is only reported. It
#       calls this file with `sweep <home> <dir>`, under bounded-run.sh, to finish
#       that home and then those that killed dispatches left.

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
  [[ "$home" == /?* && "$1" == "$base"/run.* && "${1#"$base"/run.}" =~ ^[1-9][0-9]{9}\.[A-Za-z0-9]{6}$ && -d "$1" && ! -L "$1" && ! -L "$base" && ! -L "$grok" ]]
}

drop_login() {
  local d="$1"
  # Before the checks: they see nothing in a directory that cannot be searched.
  /bin/chmod 700 "$d" 2>/dev/null
  # grok renews an expired login at start-up, before its sandbox applies, and on
  # Linux that replaces the link here instead of the operator's file. The auth
  # check before the dispatch makes this rare; it must not pass unseen.
  if [[ -f "$d/login.inode" && -e "$d/auth.json" && "$(/bin/ls -di -- "$d/auth.json" 2>/dev/null)" != "$(/usr/bin/head -c 4096 "$d/login.inode" 2>/dev/null)" ]]; then
    echo "busdriver: grok renewed its login inside a review's private home, and that new login is not kept. If grok asks you to sign in, run 'grok login'." >&2
  fi
  /bin/rm -f -- "$d/auth.json" 2>/dev/null || echo "busdriver: could not delete $d/auth.json, a link to your grok login; delete it by hand" >&2
}

# A finished home: keep its transcripts where grok's own sessions live, then
# delete it. A session is a directory below its project's one; grok's own
# commands/ and prompt history sit there too, and go. grok could write under
# sessions/, so no link in place of a directory is followed. A session moves by
# rename(2), which refuses to replace a file, a link or a directory with anything
# in it, and never copies as mv does between file systems. Whatever the reason,
# a session still here after that, or a tree that cannot be searched for one,
# keeps sessions/, in a home renamed to kept.*; the rest goes. A home that still
# has its run.* name was not finished, and sweep finishes it: doing this again
# loses nothing.
finish() {
  local d="$1" cwd s dest left f kept
  shopt -s dotglob
  # First, so that an interrupted clean-up never leaves the login behind.
  drop_login "$d"
  # grok's TMPDIR: scratch, not transcripts.
  [[ -L "$d/sessions" ]] || /bin/rm -rf -- "$d/sessions/tmp" 2>/dev/null
  for cwd in "$d"/sessions/*/; do
    cwd="${cwd%/}"
    [[ "${cwd##*/}" != tmp && -d "$cwd" && ! -L "$cwd" && ! -L "$d/sessions" && ! -L "$grok/sessions" ]] || continue
    dest="$grok/sessions/${cwd##*/}"
    for s in "$cwd"/*/; do
      s="${s%/}"
      [[ "${s##*/}" != commands && -d "$s" && ! -L "$s" ]] || continue
      [[ -d "$dest" ]] || /bin/mkdir -- "$dest" 2>/dev/null
      [[ -d "$dest" && ! -L "$dest" ]] || continue
      # For a long path grok names $cwd by a hash and keeps the path in .cwd. A link
      # first, so that a transcript has it wherever it ends up.
      if [[ -e "$cwd/.cwd" || -L "$cwd/.cwd" ]]; then
        [[ -f "$cwd/.cwd" && ! -L "$cwd/.cwd" ]] || continue
        [[ -e "$dest/.cwd" || -L "$dest/.cwd" ]] || /bin/ln -- "$cwd/.cwd" "$dest/.cwd" 2>/dev/null
        [[ -f "$dest/.cwd" && ! -L "$dest/.cwd" ]] || continue
        /usr/bin/cmp -s -- "$cwd/.cwd" "$dest/.cwd" || continue
      fi
      /usr/bin/perl -e 'rename $ARGV[0], $ARGV[1] or exit 1' -- "$s" "$dest/${s##*/}" 2>/dev/null
    done
  done
  # From inside, because -path would read a [ in the home's own path as a pattern.
  left="$(cd -P -- "$d" 2>/dev/null && /usr/bin/find sessions -mindepth 2 -maxdepth 2 -type d ! -name commands ! -path 'sessions/tmp/*' -print -quit 2>/dev/null)" || left="unreadable"
  if [[ -n "$left" && -e "$d/sessions" ]]; then
    for f in "$d"/*; do
      # -ef: the name may have changed case, on a file system that ignores it.
      [[ "$f" -ef "$d/sessions" ]] || /bin/rm -rf -- "$f" 2>/dev/null || { left="more"; echo "busdriver: could not delete $f; delete it by hand" >&2; }
    done
    kept="$base/kept.${d#"$base"/run.}"
    [[ "$left" != more && ! -e "$kept" && ! -L "$kept" ]] || kept="$d"
    # Before the rename: no later review looks at a kept.* home, so none would say it.
    echo "busdriver: could not move every grok review transcript to ~/.grok/sessions; the rest is in $kept/sessions. Delete it when you no longer need it." >&2
    [[ "$kept" == "$d" ]] || /bin/mv -- "$d" "$kept" 2>/dev/null || echo "busdriver: could not rename it; it is still in $d/sessions" >&2
  else
    /bin/rm -rf -- "$d" 2>/dev/null || echo "busdriver: could not delete the private grok home $d; delete it by hand" >&2
  fi
}

# Homes left by dispatches that were killed. The name of a home carries a
# deadline: the time budget and a day of slack, since the review's own clock
# starts after open. One past it is finished like any other, so no transcript is
# lost. There are usually none. The caller stops this after 10 seconds, and may
# need a few more to see everything it started gone. Being stopped half-way loses
# nothing, and the random start keeps some that cannot be finished from holding
# the others up. No release made homes with any other name.
sweep() {
  local all h now until i at=$(( (RANDOM << 15) | RANDOM ))
  now="$(/bin/date +%s)"
  [[ "$now" =~ ^[0-9]{10}$ ]] || return 0
  all=("$base"/run.*)
  for (( i = 0; i < ${#all[@]}; i++ )); do
    h="${all[(at + i) % ${#all[@]}]}"
    is_home "$h" || continue
    until="${h#"$base"/run.}"
    (( ${until%.*} <= now )) && finish "$h"
  done
}

# Before any other check: close's stdout is the review's, so it prints nothing there.
if [[ "$mode" == close ]]; then
  if is_home "${3:-}"; then
    # Here, and not only in finish, so that it goes even when the runner does not start.
    drop_login "$3"
    # The slash: bounded-run refuses an argument whose last part is git or gh.
    /bin/bash -p "${BASH_SOURCE[0]%/*}/../bounded-run.sh" 10 -- /bin/bash -p "${BASH_SOURCE[0]}" sweep "$home/" "$3" || :
    ! is_home "$3" || echo "busdriver: the private grok home $3 is not cleaned up yet; a review from a day after this one's time budget does it" >&2
  else
    echo "busdriver: not a private grok home, left alone: ${3:-}" >&2
  fi
  exit 0
fi
if [[ "$mode" == sweep ]]; then
  # Without that slash, so that login.inode, which holds the path too, still matches.
  grok="${home%/}/.grok" base="${home%/}/.grok/busdriver-homes"
  ! is_home "${3:-}" || finish "$3"
  sweep
  exit 0
fi
[[ "$mode" == open && "$home" == /?* && -d "$grok" && -r "$grok" && ! -L "$grok" ]] || why

/bin/mkdir -m 700 -- "$base" 2>/dev/null || :
[[ -d "$base" && ! -L "$base" && -O "$base" ]] || why
/bin/chmod 700 "$base" 2>/dev/null || why

now="$(/bin/date +%s)"
[[ "$now" =~ ^[0-9]{10}$ && "${3:-}" =~ ^0*([0-9]{1,9})$ ]] || why
until=$((now + 10#${BASH_REMATCH[1]} + 86400))
dir="$(/usr/bin/mktemp -d "$base/run.$until.XXXXXX" 2>/dev/null)" || { dir=""; why; }
is_home "$dir" || { dir=""; why; }
/bin/mkdir -- "$dir/sessions" "$dir/sessions/tmp" 2>/dev/null || why

# grok takes the profile from $GROK_HOME/sandbox.toml, and from the reviewed
# tree when that file does not define it. So the copy is what gets validated
# here: the file checked is the file loaded.
[[ -f "$grok/sandbox.toml" && ! -L "$grok/sandbox.toml" ]] || why
/bin/cp -- "$grok/sandbox.toml" "$dir/sandbox.toml" 2>/dev/null || why
/usr/bin/env -i /bin/bash -p "${BASH_SOURCE[0]%/*}/grok-preflight.sh" "$dir/sandbox.toml" >/dev/null 2>&1 || why

# The operator's settings and policy, so the review keeps its model, its
# compatibility switches and any managed pin. Not copied: hooks, skills,
# plugins, rules/, MCP credentials and folder trust, which a review does not need. That
# includes the optional memory hook, which has delivered nothing since grok
# 1.0.116 (it cannot write its marker under this sandbox): #1732 replaces it, and
# the prefetched pages it would show, with something that works.
# Any case: on macOS grok would open Requirements.toml as requirements.toml.
shopt -s nocaseglob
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
  /bin/ls -di -- "$dir/auth.json" 2>/dev/null > "$dir/login.inode" || why
fi

printf 'DIR=%s\n' "$dir"
exit 0
