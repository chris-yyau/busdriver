#!/bin/bash
# grok-preflight.sh — the grok sandbox preflight, as a standalone script.
#
# INVOKED ONLY BY resolve-cli.sh's grok_sandbox_preflight, as
# `/usr/bin/env -i /bin/bash -p <this file> [<profile-path-override>]`, so it
# runs with no inherited environment and no inherited shell functions. Nothing
# here may assume anything from the caller.
#
# WHY A SEPARATE FILE. This body used to be a quoted heredoc inside the
# caller's `$( )`. macOS /bin/bash 3.2 mis-parses that construct once the body
# contains enough quoting, and it does so SILENTLY in the worst way: the syntax
# error is reported hundreds of lines later at an unrelated `case` arm, and a
# Homebrew bash 5 running `bash -n` reports nothing at all. That is the #595
# fail-open shape. A plain file has no such parse hazard.
#
# It lives beside resolve-cli.sh under the installed plugin root, so it carries
# exactly the same trust as its caller — NOT the trust of the checkout being
# reviewed, which is the whole point of the checks below.
#
# Contract: prints `HOME=<home>`, `PROFILE=busdriver-grok-review` and
# `PATH=<pinned>`, in that order, and exits 0 when the operator's
# [profiles.busdriver-grok-review] block is present and meets the contract.
# HOME= stays first (the caller's success test is its prefix) and PATH= stays
# last (the caller takes everything after it). Otherwise it prints
# `WHY=<identity|runtime-socket|configdir|containment|binary|profile|
# profile-migrate|profile-grok-review|linux-deny-shape|sessions|cwd-temp>` and
# exits 1.
# The caller turns that reason into a remediation message. `plugin-mismatch`
# is the wrapper's own reason (resolve-cli.sh), never printed here.
#
# $1 overrides the profile path, $2 the runtime-socket path, $3 the platform
# and $4 the ~/.grok/sessions path, and $5 = check-location applies the real
# run's sessions-location check to $4, = check-vartmp its linked-/var/tmp check;
# ALL FIVE exist ONLY for tests, and production callers pass none. The profile NAME is never an argument.

set -u
PATH=/usr/bin:/bin
file="${1:-}"
# Whether this is a REAL run, captured before the branch below reassigns $file
# to the derived profile path. The #785 socket check at the bottom needs to know
# the mode, and by the time it runs `-z "$file"` no longer answers that — which
# is not hypothetical: written that way, the check silently stopped defaulting
# and a live run on the reproducing host exited 0.
realrun=0
[[ -z "$file" ]] && realrun=1

# $3 is a test-only platform override, the same seam as $1/$2. The deny rules
# below split on it: the `/**` companions are required on macOS, where a bare
# directory glob denies only the directory path itself (#704 measurement),
# but refused on Linux, where deny is a bwrap bind-over — the bare directory
# entry already masks the whole tree, and the companion makes grok refuse to
# start whenever the directory has files at launch (#907 measurement).
# Anything that is not Linux keeps the existing rules.
plat="${3:-}"
[[ -z "$plat" ]] && plat="$(/usr/bin/uname -s 2>/dev/null)"
linux=0
[[ "$plat" == "Linux" || "$plat" == "linux" ]] && linux=1

# Is physical path $1 under a temp root the profile denies? Linux: by the
# physical path's prefix, since bwrap masks a root at its own path (a bind
# mount of /tmp elsewhere stays readable, and the same inode must not count).
# macOS: each ancestor compared with each root by identity (-ef), since pwd -P
# keeps a /PRIVATE/TMP spelling on a case-insensitive volume, and on a
# case-sensitive one /private/TMP is a different directory.
under_temp() {
  local p="$1" r t roots
  if [[ "$linux" == 1 ]]; then
    # the root's own spelling and, where the root is a link, its target's
    for r in /tmp /var/tmp; do
      [[ "${p%/}/" == "$r/"* ]] && return 0
      t="$(cd -P -- "$r" 2>/dev/null && pwd -P)" || continue
      [[ -n "$t" && "$t" != / && "${p%/}/" == "${t%/}/"* ]] && return 0
    done
    return 1
  fi
  roots="/private/tmp /private/var/folders /private/var/tmp"
  while [[ -n "$p" && "$p" != / ]]; do
    for r in $roots; do
      [[ "$p" -ef "$r" ]] && return 0
    done
    p="${p%/*}"
  done
  return 1
}

# Every refusal names its CAUSE. One generic "profile is missing" for all of
# them sent operators to copy an example file that cannot fix a symlinked
# ~/.grok, a checkout that contains it, or a grok binary resolving into the
# reviewed tree.
why() {
  printf 'WHY=%s\n' "$1"
  exit 1
}

# follow a symlink chain without readlink -f (GNU-only); bounded so a loop
# cannot hang
resolve_link() {
  p="$1"; n=0
  while [[ -L "$p" ]] && [[ "$n" -lt 32 ]]; do
    t="$(/usr/bin/readlink "$p")" || return 1
    if [[ "${t#/}" != "$t" ]]; then p="$t"; else p="$(/usr/bin/dirname -- "$p")/$t"; fi
    n=$((n + 1))
  done
  # Still a symlink at the bound means the chain was NOT resolved. Returning the
  # partial answer would hand back a path that looks safe while exec follows the
  # remaining hops to somewhere else entirely.
  [[ -L "$p" ]] && return 1
  printf '%s\n' "$p"
}

home=""
pinned=""

# Identity and home are derived UNCONDITIONALLY, fixture override included.
# They used to sit inside the `-z "$file"` branch below, so under a fixture
# `$home` stayed empty — which was invisible until the profile-BODY rules grew
# a dependency on it: the home-secret deny requirement then tested `/.ssh`,
# found nothing, and skipped itself in exactly the harness that exists to prove
# it fires. A body rule must be checkable by the body harness.
user="$(/usr/bin/id -un 2>/dev/null)" || why identity
[[ -n "$user" ]] || why identity
# no shell metacharacters, and none of bash's `~+` / `~-` / `~+1` directory-
# stack forms, which expand to PWD/OLDPWD instead of an account home
[[ "$user" == *[!A-Za-z0-9._-]* ]] && why identity
[[ "$user" =~ ^[-+]?[0-9]*$ ]] && why identity

# password database directly — no `eval echo ~user`, no interpreter version
# floor: dscl on macOS, getent on Linux, refuse if neither is present
if [[ -x /usr/bin/dscl ]]; then
  home="$(/usr/bin/dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | /usr/bin/sed -n 's/^NFSHomeDirectory: //p')" || why identity
elif [[ -x /usr/bin/getent ]]; then
  home="$(/usr/bin/getent passwd "$user" 2>/dev/null | /usr/bin/cut -d: -f6)" || why identity
else
  why identity
fi
[[ -n "$home" ]] || why identity
[[ "${home#/}" != "$home" ]] || why identity
[[ -d "$home" ]] || why identity

if [[ -z "$file" ]]; then
  # the config DIRECTORY must not be a symlink: pointing ~/.grok into the
  # reviewed tree makes the profile AND the bin/grok the PATH pin trusts
  # repo-controlled while every individual file stays a regular file
  [[ -L "$home/.grok" ]] && why configdir
  [[ -d "$home/.grok" ]] || why configdir
  # After the config-directory check, so a host that never set grok up stays
  # silent. grok refuses to START from a working directory under a temp root the
  # profile denies (#1227 probe 4: "Operation not permitted", exit 1), so a
  # checkout or lane cwd there is refused here, with a reason, instead of being
  # routed to grok. pwd -P, so /tmp and /var/folders resolve to /private on macOS.
  cwdreal="$(pwd -P)" || why containment
  under_temp "$cwdreal" && why cwd-temp
  file="$home/.grok/sandbox.toml"
  pinned="$home/.grok/bin:$home/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

  # the checkout ROOT, found by walking up for a `.git` — NOT `git rev-parse`,
  # which honours the injectable GIT_DIR / GIT_WORK_TREE. Run from a
  # subdirectory of a checkout rooted at $HOME, $PWD alone would clear ~/.grok
  # while the branch still owns it.
  # The child's OWN working directory, not a value passed in: $PWD is an
  # ordinary shell variable and can be reassigned without changing directory,
  # so a forged one would have the containment checks compare ~/.grok against
  # the wrong root. The child inherits the real cwd from the process.
  root="$(pwd -P)" || why containment
  [[ -n "$root" ]] || why containment
  walk="$root"
  while [[ -n "$walk" ]] && [[ "$walk" != "/" ]]; do
    if [[ -e "$walk/.git" ]]; then root="$walk"; break; fi
    walk="${walk%/*}"
  done

  # EVERY directory on the pinned PATH must sit outside that tree — not just the
  # two home-derived ones. A checkout rooted at ~/.local would supply
  # .local/bin/grok, and one rooted at /opt/homebrew or /usr/local would supply
  # any interpreter a `#!/usr/bin/env node` grok wrapper resolves through the
  # same PATH. A directory that does not exist is fine; nothing runs from it.
  # The CONFIG DIRECTORY itself, first and unconditionally. The loop below walks
  # the pinned PATH, whose home entries are `$home/.grok/bin` and
  # `$home/.local/bin` — neither of which need exist, and a non-existent one is
  # skipped. That would leave `$home/.grok`, the directory holding the profile
  # this whole check is about, never compared against the checkout: a tree
  # containing the operator home could then supply its own sandbox.toml while a
  # system-installed grok launched happily.
  cfgreal="$(cd -P -- "$home/.grok" 2>/dev/null && pwd -P)" || why containment
  [[ -n "$cfgreal" ]] || why containment
  [[ "${cfgreal%/}/" == "${root%/}/"* ]] && why containment

  pathrest="$pinned:"
  while [[ -n "$pathrest" ]]; do
    d="${pathrest%%:*}"; pathrest="${pathrest#*:}"
    [[ -n "$d" ]] || continue
    [[ -e "$d" ]] || continue
    real="$(cd -P -- "$d" 2>/dev/null && pwd -P)" || why containment
    [[ -n "$real" ]] || why containment
    [[ "${real%/}/" == "${root%/}/"* ]] && why containment
  done

  # a grok EXECUTABLE must exist on the pinned PATH, and must not resolve back
  # into the reviewed tree. Tested as a file, not via `command -v`: that
  # consults shell functions, while /usr/bin/env searches PATH only.
  #
  # Only the FIRST match is considered, and it must be safe. Skipping an unsafe
  # candidate to find a safe one later would validate a binary that never runs:
  # env execs the first grok on the same PATH, so a repo-controlled ~/.grok/bin
  # entry would execute while the check blessed /usr/bin.
  found=""
  rest="$pinned:"
  while [[ -n "$rest" ]]; do
    p="${rest%%:*}"; rest="${rest#*:}"
    [[ -n "$p" ]] || continue
    [[ -x "$p/grok" ]] || continue
    [[ -d "$p/grok" ]] && continue
    target="$(resolve_link "$p/grok")" || why binary
    real="$(cd -P -- "$(/usr/bin/dirname -- "$target")" 2>/dev/null && pwd -P)" || why binary
    [[ -n "$real" ]] || why binary
    [[ "${real%/}/" == "${root%/}/"* ]] && why binary
    # Must be a real BINARY, not merely an executable file, and the magic
    # ALONE does not establish that: a shell payload prefixed with `\x7fELF\n`
    # carries the right first four bytes, gets ENOEXEC from the kernel, and is
    # then handed to /bin/sh by execvp — the wrapper path this check exists to
    # close (Codex, PR #704). So validate the HEADER, not just its first word.
    #
    # Read the bytes rather than asking file(1): `file` is an optional package,
    # absent from a stock Ubuntu 24.04, and depending on it made every valid
    # grok install refuse as `WHY=binary` on such a host. `od` is coreutils.
    #
    # `-f` first: an executable FIFO named grok passes -x and is not a
    # directory, and reading it would block the gate forever.
    [[ -f "$target" ]] || why binary
    # Read then squeeze, rather than piping into `tr`: in a pipeline the
    # substitution reports TR's status, so a failed `od` would arrive as
    # success with an empty string. The length check below would still catch
    # it, but a status that cannot be trusted is not worth keeping around.
    hdr="$(/usr/bin/od -An -tx1 -N20 -- "$target" 2>/dev/null)" || why binary
    hdr="${hdr//[[:space:]]/}"
    [[ ${#hdr} -eq 40 ]] || why binary
    case "${hdr:0:8}" in
      7f454c46)
        # ELF: EI_CLASS in {32,64}, EI_DATA in {LE,BE}, EI_VERSION = 1, and
        # e_type (bytes 16..17, byte order per EI_DATA) is EXEC or DYN. A text
        # payload cannot satisfy all four by accident - every one of those
        # offsets would have to hold a byte that is not printable ASCII.
        #
        # Mind which byte is which; the first version of this got it wrong in
        # two ways at once and refused EVERY real ELF binary. `hdr` is the hex
        # of the first 20 bytes with the spaces stripped, so byte N sits at hex
        # offset 2N: EI_CLASS is byte 4 (:8), EI_DATA byte 5 (:10), EI_VERSION
        # byte 6 (:12), and e_type is bytes 16..17 (:32 and :34). Selecting the
        # byte order from :12 reads EI_VERSION - always 01 - so every image took
        # the little-endian arm; and swapping a two-byte field means exchanging
        # the BYTES (:34 then :32), not the nibbles inside them.
        case "${hdr:8:2}"  in 01|02) : ;; *) why binary ;; esac
        case "${hdr:12:2}" in 01)    : ;; *) why binary ;; esac
        case "${hdr:10:2}" in
          01) etype="${hdr:34:2}${hdr:32:2}" ;;
          02) etype="${hdr:32:2}${hdr:34:2}" ;;
          *)  why binary ;;
        esac
        case "$etype" in 0002|0003) : ;; *) why binary ;; esac ;;
      feedface|feedfacf)
        # Mach-O thin, big-endian on disk: filetype at bytes 12..15 must be
        # MH_EXECUTE (2).
        case "${hdr:24:8}" in 00000002) : ;; *) why binary ;; esac ;;
      cefaedfe|cffaedfe)
        # Mach-O thin, little-endian: same field, byte-swapped.
        case "${hdr:24:8}" in 02000000) : ;; *) why binary ;; esac ;;
      cafebabe|cafebabf)
        # Universal (FAT) header, stored big-endian - `cafebabf` is the 64-bit
        # variant (FAT_MAGIC_64), which differs only in the fat_arch table and
        # not in the two fields read here. The magic is SHARED with Java
        # `.class`, so discriminate on what follows: bytes 8..11 are the first
        # arch's cputype, and the only ones this lane can execute are x86_64
        # (0x01000007) and arm64 (0x0100000c). In a .class those bytes are the
        # constant-pool count and its first tag, which cannot take either value:
        # a count of 0x0100 with tag 0x07/0x0c would mean 256 entries whose
        # first is a CONSTANT_Class/Double, and the byte BEFORE it (the major
        # version's low byte) would have to be 0x00 - no released class-file
        # version is 0.
        case "${hdr:16:8}" in 01000007|0100000c) : ;; *) why binary ;; esac ;;
      bebafeca|bfbafeca)
        # The same two headers byte-swapped (FAT_CIGAM / FAT_CIGAM_64). The swap
        # is not confined to the magic - every u32 in the header is stored in
        # the opposite order, cputype included, so the values to match are the
        # reversed ones. Applying the big-endian encodings here (the first
        # version of this arm did) refuses every valid byte-swapped image.
        case "${hdr:16:8}" in 07000001|0c000001) : ;; *) why binary ;; esac ;;
      *) why binary ;;
    esac
    # RESIDUAL, stated rather than implied: only the kernel decides what loads,
    # so no userspace header check is proof. What this rules out is every
    # ACCIDENT and every casual wrapper; a file crafted to satisfy the header
    # and still be shell-interpretable is out of scope, because placing one on
    # the operator's own pinned PATH already requires write access to their
    # home — the same boundary the sandbox profile itself rests on.
    found=1; break
  done
  [[ -n "$found" ]] || why binary
fi

# a symlinked profile can point back into the reviewed tree
[[ -f "$file" ]] || why profile
[[ -L "$file" ]] && why profile

# #1227: the review profile is [profiles.busdriver-grok-review]; the old
# [profiles.busdriver-review] block is left to older plugins. The matcher knows
# only the BARE header, so every other spelling is refused rather than parsed:
# each line that is not a comment and names the profile is counted, and there
# must be exactly one — the bare header. A second header (quoted or not), a
# dotted-key definition or the name inside another line all refuse. grok itself
# refuses a file that defines the table twice, every profile in it included.
# A longer name (busdriver-grok-review-backup) is another table and does not
# count: the name must not continue into a bare-key character.
# Comments are removed first, quote-aware (a `#` inside a "..." or '...'
# string is not a comment), so a note naming the profile is not a definition.
named="$(/usr/bin/awk '{
  out = ""; dq = 0; sq = 0
  for (i = 1; i <= length($0); i++) {
    c = substr($0, i, 1)
    if (dq && c == "\\") {
      # Decoded, so an escaped spelling of the name is counted (#1234). Any
      # other escape, or a malformed \u, stands as one non-name character and
      # leaves the text after it to be read as it is.
      d = substr($0, i + 1, 1); w = (d == "u") ? 4 : (d == "U") ? 8 : 0
      if (w) e++
      h = substr($0, i + 2, w)
      if (w && length(h) == w && h !~ /[^0-9A-Fa-f]/) {
        v = 0
        for (j = 1; j <= w; j++) v = v * 16 + index("0123456789abcdef", tolower(substr(h, j, 1))) - 1
        out = out ((v > 32 && v < 127) ? sprintf("%c", v) : "?")
        i += 1 + w; continue
      }
      out = out "?"; i++; continue
    }
    if (c == "\"" && !sq) dq = !dq
    else if (c == "\047" && !dq) sq = !sq
    else if (c == "#" && !dq && !sq) break
    out = out c
  }
  if (out ~ /(^|[^A-Za-z0-9_-])busdriver-grok-review([^A-Za-z0-9_-]|$)/) n++
} END { print n + 0, e + 0 }' "$file" 2>/dev/null)"
# A \u or \U escape is decoded before the name is matched, so a second
# header spelled with one counts as a duplicate (#1234); an escape that spells
# anything else, in a key or a value, changes nothing. The append hint below
# still wants no escape anywhere: it is the one refusal that tells the operator
# to edit the file.
esc="${named#* }"; named="${named%% *}"
bare="$(/usr/bin/grep -cE '^[[:space:]]*\[profiles\.busdriver-grok-review\][[:space:]]*$' -- "$file" 2>/dev/null)"
[[ "$named" =~ ^[0-9]+$ && "$esc" =~ ^[0-9]+$ && "$bare" =~ ^[0-9]+$ ]] || why profile
# A multiline string ANYWHERE in the file refuses, not just in the block: the
# line-based count above and the block extraction below cannot tell that a
# header-shaped line sits inside one (in another profile, say), and no key
# grok accepts in this file needs one. Its opening delimiter is outside any
# other string on its line, so a quote-aware scan finds it, while """ in a
# comment or inside an ordinary string does not count. Every other string is
# then single-line, which is what makes resetting the quote state per line
# (here and in the count above) sound.
ml="$(/usr/bin/awk '{
  dq = 0; sq = 0
  for (i = 1; i <= length($0); i++) {
    c = substr($0, i, 1)
    if (dq && c == "\\") { i++; continue }
    if (!dq && !sq && (substr($0, i, 3) == "\"\"\"" || substr($0, i, 3) == "\047\047\047")) { n++; break }
    if (c == "\"" && !sq) dq = !dq
    else if (c == "\047" && !dq) sq = !sq
    else if (c == "#" && !dq && !sq) break
  }
} END { print n + 0 }' "$file" 2>/dev/null)"
[[ "$ml" =~ ^[0-9]+$ ]] || why profile
[[ "$ml" == 0 ]] || why profile-grok-review
if [[ "$named" == 0 ]]; then
  [[ "$esc" == 0 ]] || why profile-grok-review
  # profile-migrate is the one refusal whose hint says append: the new block is
  # provably absent and the old bare header makes profiles a standard table,
  # which an appended [profiles.*] header can extend (an inline one cannot).
  /usr/bin/grep -qE '^[[:space:]]*\[profiles\.busdriver-review\][[:space:]]*$' -- "$file" && why profile-migrate
  why profile
fi
[[ "$named" == 1 && "$bare" == 1 ]] || why profile-grok-review

# From here on the header was found, so a body that breaks the contract is
# reported as profile-grok-review (repair the block in place), not as profile.
#
# A working directory under one of the temp roots denied below is refused
# earlier, as cwd-temp, in a real run (see the top of the real-run branch).
block="$(/usr/bin/awk '
  /^[[:space:]]*\[profiles\.busdriver-grok-review\][[:space:]]*$/ { inblk = 1; next }
  /^[[:space:]]*\[/                                                { inblk = 0 }
  inblk
' "$file")" || why profile-grok-review
[[ -n "$block" ]] || why profile-grok-review

# strip comments, but only a `#` that starts outside a double-quoted string —
# otherwise a deny entry of "#" truncates the array and the checks below read
# the leftovers. A backslash escapes the next character inside a string.
block="$(printf '%s\n' "$block" | /usr/bin/awk '{
  out = ""; inq = 0
  for (i = 1; i <= length($0); i++) {
    c = substr($0, i, 1)
    if (inq && c == "\\") { out = out c substr($0, i + 1, 1); i++; continue }
    if (c == "\"") inq = !inq
    else if (c == "#" && !inq) break
    out = out c
  }
  print out
}')" || why profile-grok-review

# keys matched bare, double-quoted and single-quoted: TOML accepts all three.
# End-anchored ($): without it, a decoy array ELEMENT that happens to read
# like the key assignment — e.g. an unrelated array containing the literal
# string 'extends = "strict"' — satisfies the match on its own line while the
# profile's REAL extends key is absent or set to something else ("workspace"),
# because the line-based grep never checks what follows the matched value.
# Anchoring the end forces the line to be nothing BUT the assignment, which a
# quoted decoy element can never be (it always carries a trailing quote/comma
# from its own array). Reported by Codex (P1) on PR #704.
#
# Two things a reader of these two lines ALONE will get wrong — both were
# raised against this change and both are already closed elsewhere in this
# function, so do not "fix" them here:
#
#  1. Inline comments still pass. `extends = "strict" # required` is NOT
#     rejected: the comment-stripping awk above runs FIRST and leaves
#     `extends = "strict" ` (trailing space), which `[[:space:]]*$` absorbs.
#     Verified by probe.
#  2. A TOML multiline string cannot smuggle a standalone `extends = "strict"`
#     line past these greps, because a multiline string needs `"""` or `'''`
#     delimiters and BOTH are refused outright a few lines below. The decoy
#     line does match this grep — and then the profile is refused anyway.
#     Verified by probe. The guards are siblings; neither is redundant.
#
# The key is matched as a BALANCED alternation — bare `extends`, `"extends"`,
# or `'extends'` — never `["']?extends["']?`, which also accepts an
# UNBALANCED opening quote. That was a real bypass, not a style point: a TOML
# literal-string array element `'extends = "strict" #',` is truncated by the
# comment stripper above (it tracks double quotes only, so the `#` inside a
# SINGLE-quoted string reads as a comment) down to `'extends = "strict" `,
# which the optional-quote form matched end-anchored and the balanced form
# does not. Closing it here rather than in the stripper keeps the assignment
# checks correct no matter what the stripper does to the line. Reported by
# litmus on PR #704; verified by probe in both directions.
printf '%s\n' "$block" | /usr/bin/grep -qE "^[[:space:]]*(extends|\"extends\"|'extends')[[:space:]]*=[[:space:]]*\"strict\"[[:space:]]*\$" || why profile-grok-review
printf '%s\n' "$block" | /usr/bin/grep -qE "^[[:space:]]*(restrict_network|\"restrict_network\"|'restrict_network')[[:space:]]*=[[:space:]]*true[[:space:]]*\$" || why profile-grok-review
# read_write grants writable paths; read_only grants extra readable ones —
# `read_only = ["/"]` would defeat the CWD-only confinement
printf '%s\n' "$block" | /usr/bin/grep -qE "^[[:space:]]*[\"']?read_(write|only)[\"']?[[:space:]]*=" && why profile-grok-review
# \uXXXX / \UXXXXXXXX escapes spell a key around any textual matcher, and a
# multiline string can carry the required globs as text while deny = []
printf '%s\n' "$block" | /usr/bin/grep -qi '\\u' && why profile-grok-review
printf '%s\n' "$block" | /usr/bin/grep -qF '"""' && why profile-grok-review
printf '%s\n' "$block" | /usr/bin/grep -qF "'''" && why profile-grok-review

# The deny key is matched BALANCED for the same reason the two assignment
# anchors above are, and closing it here is what makes those siblings load-
# bearing rather than decorative. The old `["\x27]?deny["\x27]?` accepted an
# UNBALANCED opening quote, so a TOML array ELEMENT reading `"deny = [",`
# satisfied it — placed before the real `deny = []`, the extractor locked onto
# the DECOY array and read the ten required globs out of it while grok received
# an empty deny list and the documented hook + home-secret paths stayed
# readable. The pre-existing `decoy-deny` fixture did not catch this: its decoy
# is single-quoted, so the `\x27` guard below refused the extracted text for an
# unrelated reason. Codex's variant quotes nothing but the elements themselves —
# no apostrophe, no backslash, no multiline delimiter — so every later guard
# passed it. Reported by Codex (P1) on PR #704; pinned as `decoy-deny-clean`.
# The array ends at the first `]` OUTSIDE a double-quoted string, not at the
# first line holding one: an entry such as "/Users/YOU/.ssh/[a-z]*" would
# otherwise end the extract early and hide every entry after it — including a
# Linux-forbidden one — from the checks below (#1227).
deny="$(printf '%s\n' "$block" | /usr/bin/awk '
  /^[[:space:]]*(deny|"deny"|[\x27]deny[\x27])[[:space:]]*=/ { indeny = 1 }
  indeny {
    out = ""
    for (i = 1; i <= length($0); i++) {
      c = substr($0, i, 1)
      if (inq && c == "\\") { out = out c substr($0, i + 1, 1); i++; continue }
      if (c == "\"") inq = !inq
      else if (c == "]" && !inq) { print out c; exit }
      out = out c
    }
    print out
  }
')" || why profile-grok-review
[[ -n "$deny" ]] || why profile-grok-review
# double-quoted entries only: a TOML literal string can carry the quote
# characters INSIDE the value, so `deny = ['"**/.grok"']` denies a path whose
# name contains quotes while satisfying a search for `"**/.grok"`
printf '%s\n' "$deny" | /usr/bin/grep -q "'" && why profile-grok-review
# and no backslash: TOML basic strings decode escapes, so `"\"**/.grok\""`
# is a glob whose value CONTAINS quote characters — it denies nothing while its
# source still reads like the required entry. Refusing the escape character
# outright kills that whole encoding class; the shipped profile has none.
[[ "$deny" == *\\* ]] && why profile-grok-review

# The `/**` companion rule splits on platform (#907). On macOS each directory
# needs its companion or only the directory path itself is denied. On Linux
# the bare directory entry is a bwrap bind-over that already masks the whole
# tree, and the companion makes grok fail at startup (bwrap cannot create the
# per-file mount points under a read-only mount), so companions are REFUSED
# there — as a named reason, not an opaque runtime-failed.
#
# The temp roots (#1227) are denied too: saved dispatch answers and Claude
# Code's per-user scratch tree live there. macOS needs both the bare directory
# and its companion for each of the three /private roots. Linux takes bare
# "/tmp", plus "/var/tmp" when that directory exists (a deny on a missing path
# makes grok refuse to start), and refuses every /private spelling — those
# paths do not exist there, so grok would not start.
#
# On Linux EVERY shape refusal runs before ANY required-entry check, so a
# macOS-shaped profile copied to Linux is refused with the reason that names
# the fix instead of a generic one.
if [[ "$linux" == 1 ]]; then
  for comp in '"**/.grok/**"' '"**/.claude/**"' '"**/.cursor/**"' '"/tmp/**"' '"/var/tmp/**"' \
              "\"$home/.ssh/**\"" "\"$home/.aws/**\""; do
    printf '%s\n' "$deny" | /usr/bin/grep -qF "$comp" && why linux-deny-shape
  done
  printf '%s\n' "$deny" | /usr/bin/grep -qE '"/private/(tmp|var/folders|var/tmp)(/\*\*)?"' && why linux-deny-shape
  # grok cannot bind a deny on a linked /var/tmp and refuses to start, and without
  # that deny the target stays readable, so a linked /var/tmp is refused outright.
  # Real runs only, so the fixtures do not depend on the host's /var/tmp.
  if [[ -L /var/tmp && ( "$realrun" == 1 || "${5:-}" == check-vartmp ) ]]; then
    why linux-deny-shape
  fi
  # a deny path grok cannot bind makes it refuse to start: "/var/tmp" only
  # where that directory exists
  if [[ ! -d /var/tmp ]]; then
    printf '%s\n' "$deny" | /usr/bin/grep -qF '"/var/tmp"' && why linux-deny-shape
  fi
  for req in '"**/.grok"' '"**/.claude"' '"**/.cursor"' \
             '"**/.env"' '"**/.env.*"' '"**/*.pem"' '"**/*.key"' '"/tmp"'; do
    printf '%s\n' "$deny" | /usr/bin/grep -qF "$req" || why profile-grok-review
  done
  if [[ -d /var/tmp ]]; then
    printf '%s\n' "$deny" | /usr/bin/grep -qF '"/var/tmp"' || why profile-grok-review
  fi
else
  for req in '"**/.grok"' '"**/.grok/**"' '"**/.claude"' '"**/.claude/**"' \
             '"**/.cursor"' '"**/.cursor/**"' \
             '"**/.env"' '"**/.env.*"' '"**/*.pem"' '"**/*.key"' \
             '"/private/tmp"' '"/private/tmp/**"' '"/private/var/folders"' '"/private/var/folders/**"' \
             '"/private/var/tmp"' '"/private/var/tmp/**"'; do
    printf '%s\n' "$deny" | /usr/bin/grep -qF "$req" || why profile-grok-review
  done
fi

# Those ten are WORKSPACE-anchored. The home-secret entries are not, and until
# now NOTHING validated them: a profile that kept the shipped `/Users/YOU/.ssh`
# placeholder, or dropped those lines while editing, passed this gate having
# denied nothing for the operator's real credentials -- while the profile's own
# header and this repo's docs claimed home secrets were kernel-denied. And the
# relative globs do not cover the gap: `id_rsa` and `credentials` match neither
# `**/*.pem` nor `**/*.key`. Reported independently by Codex and Greptile
# (both P1) on PR #704.
#
# Two details make this correct rather than merely stricter:
#
#   * `$home` is the IDENTITY-VERIFIED home derived above, NOT $HOME, so the
#     required entry cannot be relocated by exporting HOME -- the same reason
#     the rest of this script never trusts $HOME.
#
#   * a path is required only when it EXISTS. The shipped example instructs
#     operators to delete absolute entries for paths they do not have, because
#     on Linux a deny path that cannot be bound makes grok refuse to start;
#     demanding an entry for an absent directory would fail closed for no
#     protective gain. EXTRA entries are always allowed -- only the applicable
#     ones are required.
#
# The `/**` companion split applies to the home directories the same way
# (#907): required on macOS, refused on Linux, where the bare entry already
# masks the tree and the companion breaks startup. On Linux the companion is
# refused whether or not the directory exists — an entry for an absent path
# is a dead glob on macOS but a launch failure the moment the directory
# appears on Linux.
for secret in .ssh .aws; do
  if [[ "$linux" == 1 ]]; then
    # (its companion was refused above, with the other shape checks)
    if [[ -e "$home/$secret" ]]; then
      printf '%s\n' "$deny" | /usr/bin/grep -qF "\"$home/$secret\"" || why profile-grok-review
    fi
  else
    if [[ -e "$home/$secret" ]]; then
      printf '%s\n' "$deny" | /usr/bin/grep -qF "\"$home/$secret\"" || why profile-grok-review
      printf '%s\n' "$deny" | /usr/bin/grep -qF "\"$home/$secret/**\"" || why profile-grok-review
    fi
  fi
done
if [[ -e "$home/.netrc" ]]; then
  printf '%s\n' "$deny" | /usr/bin/grep -qF "\"$home/.netrc\"" || why profile-grok-review
fi

# #785. This profile sets `extends = "strict"`, and grok's built-in strict base
# resolves a runtime-socket deny for /var/run/docker.sock. When that path is a
# SYMLINK grok refuses to start at all:
#   warning: sandbox could not be applied: runtime-socket deny resolution
#   failed: could not resolve runtime-socket deny path /var/run/docker.sock:
#   endpoint is a symlink
#   error: could not apply the 'busdriver-review' sandbox profile; ... Refusing
#   to start with its protections missing.
# Docker Desktop on macOS creates exactly that symlink. NOTHING in the operator
# profile can fix it -- the failing deny is grok's, not ours -- so without this
# check the preflight passes, grok is dispatched, exits 1 having produced no
# review JSON, and the slot is recorded `runtime-failed`: indistinguishable from
# a transient failure, which is what had the owner re-running FULL coverage
# against a host condition. Refuse HERE instead, as a named static reason,
# before any prompt -- or the repo content quoted in it -- is committed to grok.
#
# `-L` alone is the whole predicate: grok refuses the symlink itself, so where
# it points does not matter, and a dangling one is refused too. An absent or
# real socket passes. Kept to the ONE path grok named; if another runtime socket
# ever produces this, it will arrive with its own measured stderr.
#
# LAST, deliberately. This is one of the two refusals that mean "grok is fully
# set up here and still cannot run" — the other is linux-deny-shape — and
# `_grok_available` warns on exactly those. Checked before the binary arm it
# would claim the socket on every host
# that has Docker Desktop and no grok at all -- mislabelling a plain
# not-installed as a host defect, and printing that warning on every council and
# blueprint run for operators who never had the lane.
#
# It sits OUTSIDE the real-run branch so the body harness can drive it: with no
# $2 it is skipped under a fixture, so the profile-body fixtures are untouched,
# while a fixture PLUS a socket path exercises both directions on any host --
# including CI, which has no ~/.grok for the real-run branch to walk.
sock="${2:-}"
[[ -z "$sock" ]] && [[ "$realrun" == 1 ]] && sock=/var/run/docker.sock
[[ -n "$sock" ]] && [[ -L "$sock" ]] && why runtime-socket

# #1227, #1228: grok's TMPDIR is in the sessions directory of its private home
# (~/.grok/busdriver-homes/run.*), because the temp roots are denied and grok
# with no reachable temp directory runs BLIND — exit 0, every file read failing.
# ~/.grok/sessions sits on the same tree and receives the transcripts when the
# review ends. So that directory must be a real directory
# this user owns, usable and mode 700. Last, beside the socket check, so a host
# without grok still reports configdir/binary and an old profile
# profile-migrate. $4 is the test seam, mirroring $2: under a fixture with no
# $4 it is skipped.
#
# What this does NOT check, deliberately (a residual accepted in the reviewed
# #1227 design): an extra operator deny entry that covers that private home
# ("~/.grok", "~", "~/.grok/s*/**", ...) blinds grok just as surely. Matching
# grok's glob semantics here was tried during the #1227 design review and
# opened a new hole with each rule, so it is a stated residual instead: the
# example profile ships no such entry and the file is operator-owned. An
# automatic check was not worth building (#1229, #1232).
#
# The mode: GNU stat first (on Linux `stat -f` means "file system" and would
# read the format as a FILE name), then BSD stat with the special bits kept —
# %Lp drops them, so a 1700 directory would read as 700. Compared as a number,
# so GNU's 700 and BSD's 0700 both match and 1700 does not.
sess="${4:-}"
[[ -z "$sess" ]] && [[ "$realrun" == 1 ]] && sess="$home/.grok/sessions"
if [[ -n "$sess" ]]; then
  [[ -L "$sess" ]] && why sessions
  [[ -d "$sess" ]] || why sessions
  [[ -O "$sess" ]] || why sessions
  [[ -r "$sess" && -w "$sess" && -x "$sess" ]] || why sessions
  mode="$(/usr/bin/stat -c '%a' -- "$sess" 2>/dev/null || /usr/bin/stat -f '%OMp%03OLp' -- "$sess" 2>/dev/null)"
  [[ "$mode" =~ ^[0-7]{1,5}$ ]] || why sessions
  [[ $((8#$mode)) -eq 448 ]] || why sessions
  # grok's TMPDIR must not sit under a root the profile denies (a home under
  # /var/tmp, say), or grok runs blind. Real runs only: the test seam's
  # fixtures live in the test's own temp directory.
  # ($5 = check-location applies it to a seam path too, for the tests.)
  if [[ "$realrun" == 1 || "${5:-}" == check-location ]]; then
    sessreal="$(cd -P -- "$sess" 2>/dev/null && pwd -P)" || why sessions
    under_temp "$sessreal" && why sessions
  fi
  # An ACL can grant another account access that the mode bits do not show.
  # By the HOST's platform (not the test-pinned one), and not through ls's
  # display flags, which vary by build (BusyBox, coreutils without ACL support):
  # Linux reads the ACL xattrs from the kernel; macOS's own /bin/ls -e lists
  # ACL entries on lines after the first.
  if [[ "$(/usr/bin/uname -s 2>/dev/null)" == Linux ]]; then
    /usr/bin/python3 -I -c 'import os, sys
names = os.listxattr(sys.argv[1], follow_symlinks=False)
sys.exit(1 if any(n.startswith("system.posix_acl") or n in ("system.nfs4_acl", "system.richacl") for n in names) else 0)' "$sess" 2>/dev/null || why sessions
  else
    acl="$(/bin/ls -lde -- "$sess" 2>/dev/null)" || why sessions
    [[ "$acl" != *$'\n'* ]] || why sessions
  fi
fi

printf 'HOME=%s\n' "$home"
printf 'PROFILE=busdriver-grok-review\n'
printf 'PATH=%s\n' "$pinned"
exit 0
