#!/usr/bin/env bash
# test-grok-sandbox-arm.sh — pins grok's containment argv at BOTH call sites.
#
# No grok binary is invoked: CI has no grok, and the flags are only observable
# live. So this is a SOURCE-TEXT pin, which is the proportionate rung — what it
# defends against is silent drift, and drift is exactly what a source pin sees.
#
# Why both sites: grok is dispatched from skills/dispatch-cli/scripts/dispatch.sh
# (the generic lane) AND from scripts/lib/resolve-cli.sh's execute_review (the
# blueprint-review reviewer_3 slot). This repo has already paid once for two
# copies of an argv drifting apart (see the ack-ledger.sh header, and #686 where
# agy's --add-dir landed on one path only), so the two lists are asserted here
# together.
#
# The invariant, measured 2026-08-19 on macOS:
#   --sandbox busdriver-grok-review   (busdriver-review before #1227)
#                      a CUSTOM profile: built-in profiles FAIL OPEN (grok warns
#                      and runs unconfined when the kernel policy cannot be
#                      applied), a custom one refuses to start. It extends
#                      strict (reads confined to CWD) and kernel-denies the
#                      in-tree hook sources and secrets
#   --deny 'Bash(*)'   shell exec denied by policy
#   --deny 'Edit'      write/edit tool denied — load-bearing, because strict
#                      PERMITS CWD writes and a Bash deny does not gate the
#                      write tool
#   --deny 'MCPTool(*)' MCP is a separate class the other two denies miss; a
#                      write/exec-capable MCP server would bypass both
#   GROK_{CLAUDE,CURSOR}_HOOKS_ENABLED=0
#                      hooks run outside the permission system, and under strict
#                      anything grok spawns can write the CWD. Defense-in-depth:
#                      grok's hook discovery loaded NO project source here
#                      (`project_sources=0`), so this closes a vector a future
#                      version could open, not a live one — see the dispatch.sh
#                      SAFETY MODEL block for the measurement
# Dropping any one of these re-opens a hole a probe already walked through.

# Literal grep patterns must never expand.
# shellcheck disable=SC2016
set -uo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DISPATCH="$REPO_ROOT/skills/dispatch-cli/scripts/dispatch.sh"
RESOLVE="$REPO_ROOT/scripts/lib/resolve-cli.sh"
# The preflight child is a separate file (see its header for why it is not a
# heredoc): child-side rules are asserted there, parent-side ones in RESOLVE.
CHILD="$REPO_ROOT/scripts/lib/grok-preflight.sh"

# The account home, derived the way grok-preflight.sh derives it — id(1) plus
# the password database — NOT from $HOME. The preflight deliberately does not
# trust $HOME, so fixtures built from $HOME would target a different directory
# whenever HOME is unset or redirected: the tests would then fail for a reason
# unrelated to the rule under test, and would never exercise the identity
# contract that is the actual production behaviour. Reported by litmus on the
# home-secret change (PR #704).
_acct_home() {
  local _u _h=""
  _u="$(/usr/bin/id -un 2>/dev/null)" || return 1
  [[ -n "$_u" ]] || return 1
  if [[ -x /usr/bin/dscl ]]; then
    _h="$(/usr/bin/dscl . -read "/Users/$_u" NFSHomeDirectory 2>/dev/null | /usr/bin/sed -n 's/^NFSHomeDirectory: //p')"
  elif [[ -x /usr/bin/getent ]]; then
    _h="$(/usr/bin/getent passwd "$_u" 2>/dev/null | /usr/bin/cut -d: -f6)"
  fi
  [[ -n "$_h" && "${_h#/}" != "$_h" && -d "$_h" ]] || return 1
  printf '%s' "$_h"
}
ACCT_HOME="$(_acct_home || true)"

# Which home secrets actually exist decides whether the requirement applies at
# all — on an account with none of them the preflight requires nothing, so the
# cases that assert refusal would be asserting a bug rather than a rule.
HOME_SECRET_PRESENT=0
if [[ -n "$ACCT_HOME" ]]; then
  for _hs in .ssh .aws .netrc; do
    [[ -e "$ACCT_HOME/$_hs" ]] && HOME_SECRET_PRESENT=1
  done
fi

FAILED=0
pass() { printf 'ok   — %s\n' "$1"; }
fail() { printf 'FAIL — %s\n' "$1"; FAILED=1; }

# `set -uo pipefail` (above) turns `... | grep -q PAT` into a trap, and this file
# paid for it in CI on PR #704: `grep -q` exits the instant it matches, the
# upstream `sed`/`grep -v` is then killed mid-write ("/usr/bin/grep: write error:
# Broken pipe"), and pipefail reports the WHOLE pipeline as failed — so a
# SUCCESSFUL match is scored as FAIL. It is a race on how much the upstream has
# already flushed, which is why GNU grep in CI failed two assertions that BSD
# grep passed locally every single run. `grep -c` never exits early, so nothing
# upstream is ever cut off and the pipeline status is honest.
# Usage: <producer> | has_match [grep-opts] PATTERN   → 0 iff at least one match.
has_match() {
  local _n
  _n=$(/usr/bin/grep -c "$@" || true)
  [[ "${_n:-0}" -ge 1 ]]
}

# $3 on the preflight child is a test-only platform override, the same seam as
# $1/$2 (#907). The fixtures below were built for the macOS companion rules, so
# cases whose expectation depends on them pin `darwin` and keep their meaning
# when the suite runs on a Linux host (CI).
# A refusal is WHY=<reason> AND exit 1; a pass is HOME=... AND exit 0. A
# mismatch prints BAD STATUS and returns 1, so it satisfies neither a test of
# the printed output nor one of the exit status.
_pf_child() {
  local o r
  o="$(/usr/bin/env -i /bin/bash -p "$CHILD" "$@")"; r=$?
  if [[ ( "$o" == WHY=* && "$r" -ne 1 ) || ( "$o" != WHY=* && "$r" -ne 0 ) ]]; then
    printf 'BAD STATUS: exit %s, output: %s\n' "$r" "$o"
    return 1
  fi
  printf '%s\n' "$o"
  return "$r"
}
_pf_darwin() { _pf_child "$1" "${2:-}" darwin; }
_pf_linux()  { _pf_child "$1" "${2:-}" linux; }

# Slice each file down to the grok COMMAND ITSELF — not the whole case arm.
# Two ways an arm-wide slice lies about the argv, both of them found the hard
# way: the arm's comments name flags it deliberately does NOT pass, and its
# operator-facing warning line quotes the flag names back verbatim. Either
# would satisfy a `--sandbox strict` assertion on an arm whose actual command
# had lost the flag. So: start at the command word, stop at the end of the
# invocation, and assert only on that.
dispatch_arm="$(awk '/elif grok_sandbox_preflight "" busdriver-grok-review private-home && .*grok_auth_ready "\$_budget" && grok_review_home_open "\$_budget"; then/,/^            fi ;;$/' "$DISPATCH")"
resolve_arm="$(awk '/^    grok\)    # The explicit "" is the no-override/,/^             fi ;;$/' "$RESOLVE")"
# The invocation alone — starting AFTER the operator-facing warning, which
# quotes every flag name back and would satisfy any argv assertion on its own.
dispatch_cmd="$(awk '/^            LD_PRELOAD='"''"' LD_AUDIT=/,/exit_code=\$\?/' "$DISPATCH")"
resolve_cmd="$(awk '/^             LD_PRELOAD='"''"' LD_AUDIT=/,/;;$/' "$RESOLVE")"

# An empty slice would pass every "flag is absent" assertion below, so a stale
# slice pattern must fail loudly rather than certify nothing.
for _slice in dispatch_arm resolve_arm dispatch_cmd resolve_cmd; do
  if [[ -z "${!_slice}" ]]; then
    fail "could not locate \$$_slice — the slice pattern needs updating"
  fi
done

# #956: grok reopens /dev/stdin by path on Linux (/proc/self/fd/0), so a stdin
# redirected from the HOME prompt file is re-resolved outside CWD and the
# sandbox denies it. The prompt must arrive through a pipe, which has no path.
# Any `<` at all: unquoted redirects and here-strings (a temp file once large)
# land on a path too.
# The writer is matched exactly: a looser `printf ... |` would still pass with a
# stdout redirect before the pipe, which hands grok an empty prompt.
_pipe_re="\\(trap '' PIPE; printf '%s' \"\\\$PROMPT\" 2>/dev/null \\|\\| :\\) \\|[[:space:]]+LD_PRELOAD=''"
if [[ "$dispatch_cmd" == *'<'* ]]; then
  fail "dispatch.sh: grok stdin is redirected from a file — the sandbox denies reopening it by path on Linux (#956)"
elif [[ "$dispatch_arm" =~ $_pipe_re ]]; then
  pass "dispatch.sh: grok gets the prompt through a pipe, not a redirected file"
else
  fail "dispatch.sh: grok prompt is not piped in by 'printf ... \"\$PROMPT\" |' (#956)"
fi

for site in dispatch resolve; do
  case "$site" in
    dispatch) arm="$dispatch_cmd"; whole="$dispatch_arm"; where="dispatch.sh"
              _gate='elif grok_sandbox_preflight "" busdriver-grok-review private-home && [[ "${_GROK_PREFLIGHT_PROFILE:-}" == busdriver-grok-review ]] && grok_auth_ready "$_budget" && grok_review_home_open "$_budget"; then' ;;
    resolve)  arm="$resolve_cmd";  whole="$resolve_arm";  where="resolve-cli.sh"
              _gate='if grok_sandbox_preflight "" busdriver-grok-review private-home && grok_auth_ready "$_ER_DURATION" && grok_review_home_open "$_ER_DURATION"; then' ;;
  esac

  # #1227: the profile is named by a LITERAL, never a variable — a variable a
  # repo-level environment can set would pick the profile grok runs.
  if [[ "$arm" == *"--sandbox busdriver-grok-review"* ]]; then
    pass "$where: grok runs under the custom busdriver-grok-review profile"
  else
    fail "$where: grok arm lost --sandbox busdriver-grok-review (custom = fail-closed; built-ins fail open)"
  fi
  if [[ "$arm" == *"--sandbox busdriver-review"* || "$arm" == *'--sandbox $'* || "$arm" == *'--sandbox "$'* ]]; then
    fail "$where: grok arm still names the old profile, or takes the profile from a variable"
  else
    pass "$where: no old profile name and no variable after --sandbox"
  fi
  # The temp roots are denied under the new profile, so grok needs a temp
  # directory it can write; without one it runs blind (probe 1, #1227).
  if [[ "$arm" == *'TMPDIR="$_GROK_REVIEW_HOME/sessions/tmp"'* ]]; then
    pass "$where: grok's TMPDIR is in the review's private home"
  else
    fail "$where: grok arm does not set TMPDIR=\"\$_GROK_REVIEW_HOME/sessions/tmp\" — with the temp roots denied, grok would read nothing"
  fi

  # Assert the BUILT-IN profiles are gone, not merely that the custom one is
  # named: every built-in fails open, and `readonly` additionally left reads
  # unconfined (it returned a full ~/.ssh listing in the probe that started
  # this change).
  for builtin in readonly read-only strict workspace devbox off; do
    if [[ "$arm" == *"--sandbox $builtin"* ]]; then
      fail "$where: grok arm passes the built-in '$builtin' profile — built-in profiles run unconfined when the kernel policy cannot be applied"
    fi
  done
  pass "$where: no fail-open built-in profile"

  # A custom profile is only fail-closed against the REPO if the operator's own
  # ~/.grok/sandbox.toml defines it; otherwise a repo-local .grok/sandbox.toml
  # supplies the definition. Assert the REFUSAL, not the call: the slice starts
  # at the call, so checking for it would be tautological — and a preflight
  # whose failure branch fell through would still dispatch.
  # The POSITIVE form specifically. `if ! preflight; then bail; fi; dispatch`
  # puts the invocation AFTER the branch, so a shadowed `return`/`exit` in the
  # bail falls through into it. `if preflight; then dispatch; else …; fi` has
  # nowhere to fall through to. The auth check (#882) joins the same condition,
  # so an expired login refuses through the same branch.
  # dispatch.sh adds the #1227 name check between the two; execute_review lives
  # beside the wrapper, so its pairing cannot be mixed and it has none.
  if [[ "$whole" == *"$_gate"* ]]; then
    pass "$where: the dispatch sits in the preflight + auth check's positive branch"
  else
    fail "$where: the dispatch is not gated by '$_gate' — a shadowed return/exit in a bail branch would fall through into it"
  fi
  if [[ "$whole" == *"if ! grok_sandbox_preflight"* ]]; then
    fail "$where: still uses the bail-then-fall-through shape"
  else
    pass "$where: no bail-then-fall-through shape"
  fi

  if [[ "$arm" == *"--deny 'Bash(*)'"* ]]; then
    pass "$where: grok shell exec is denied by policy"
  else
    fail "$where: grok arm lost --deny 'Bash(*)' — shell exec would be reachable"
  fi

  if [[ "$arm" == *"--deny 'Edit'"* ]]; then
    pass "$where: grok write/edit tool is denied by policy"
  else
    fail "$where: grok arm lost --deny 'Edit' — strict permits CWD writes, so this is the only write block"
  fi

  # MCP is its own permission class: neither the Bash nor the Edit deny reaches
  # it, so a write/exec-capable MCP server would walk straight through both.
  if [[ "$arm" == *"--deny 'MCPTool(*)'"* ]]; then
    pass "$where: grok MCP tool class is denied by policy"
  else
    fail "$where: grok arm lost --deny 'MCPTool(*)' — an MCP server could bypass the Bash and Edit denies"
  fi

  # Project hooks run OUTSIDE the permission system, so no deny rule reaches
  # them, and strict lets them write the CWD. These two switches are the only
  # thing stopping a hostile branch of a trusted repo from executing during its
  # own review (GROK_FOLDER_TRUST=0 does NOT — probed, the hook still fired).
  if [[ "$arm" == *"GROK_CLAUDE_HOOKS_ENABLED=0"* && "$arm" == *"GROK_CURSOR_HOOKS_ENABLED=0"* ]]; then
    pass "$where: vendor project-hook scanners are disabled"
  else
    fail "$where: grok arm lost GROK_CLAUDE_HOOKS_ENABLED=0 / GROK_CURSOR_HOOKS_ENABLED=0 — a repo hook could execute and write the CWD"
  fi

  # grok never shows Hindsight hook context to the model (vectorize-io/hindsight#5467),
  # so a dispatched grok could only write: Hindsight is off on both arms.
  if [[ "$arm" == *"HINDSIGHT_DISABLED=1"* ]]; then
    pass "$where: Hindsight is disabled for dispatched grok"
  else
    fail "$where: grok arm lost HINDSIGHT_DISABLED=1 — every grok review would retain its transcript"
  fi

  # Reads come back through the prefetch instead: fetched outside the sandbox in
  # the preflight's positive branch, handed to grok on the env line.
  # A renewal inside the private home (#1228) would be deleted with it.
  if [[ "$arm" == *"GROK_AUTH_EARLY_INVALIDATION_SECS=0"* ]]; then
    pass "$where: grok does not renew a login that is still valid"
  else
    fail "$where: grok arm lost GROK_AUTH_EARLY_INVALIDATION_SECS=0 — a login renewed in the private home is lost, and the operator signed out"
  fi

  # Off until #1732: no hook in the private home (#1228) would show the pages.
  if [[ "$whole" == *"_GROK_HINDSIGHT_CTX=''"* && "$whole" != *'grok_hindsight_prefetch "$'* && "$arm" == *'BUSDRIVER_GROK_HINDSIGHT="$_GROK_HINDSIGHT_CTX"'* ]]; then
    pass "$where: no review waits for Hindsight pages that nothing shows"
  else
    fail "$where: grok arm fetches Hindsight pages again (#1732 must also make grok see them), or lost BUSDRIVER_GROK_HINDSIGHT"
  fi

  # A repo can set CLAUDE_MEM_WORKER_PORT, so env -i must not carry it: the memory
  # hook takes the port from the trusted home's settings file instead.
  if [[ "$arm" != *CLAUDE_MEM_WORKER_PORT* && "$whole" != *_GROK_MEM_PORT* ]]; then
    pass "$where: the ambient Claude Mem worker port does not reach grok"
  else
    fail "$where: grok arm forwards CLAUDE_MEM_WORKER_PORT — the reviewed repo would pick the port the memory hook queries"
  fi

  # grok reads its config dir from $GROK_HOME. Verifying the password-database
  # ~/.grok/sandbox.toml while the child inherits a repo-set GROK_HOME would
  # check one file and load another, so both are pinned on the env line.
  # GROK_HOME is the private home of this review (#1228): with ~/.grok there,
  # the review could read every earlier grok conversation.
  if [[ "$arm" == *'HOME="$_GROK_TRUSTED_HOME"'* && "$arm" == *'GROK_HOME="$_GROK_REVIEW_HOME"'* && "$arm" != *'_GROK_TRUSTED_HOME/.grok'* ]]; then
    pass "$where: HOME is the verified home and GROK_HOME the review's private one"
  else
    fail "$where: grok arm does not pin HOME + GROK_HOME — a repo-set GROK_HOME could load a weaker sandbox.toml than the preflight checked"
  fi

  # The home is deleted on every way out of the run, and the run's own status
  # survives that (a timeout must still read as 124).
  case "$site" in
    dispatch) _close=$'|| exit_code=$?\n            grok_review_home_close\n' ;;
    resolve)  _close=$'grok_review_home_close\n             _bd_exit_as "$_GRH_RC"\n' ;;
  esac
  if [[ "$whole" == *"$_close"* ]]; then
    pass "$where: the private home is closed after the run, and the run's status is kept"
  else
    fail "$where: the private home is not closed right after the run, or its status replaces the review's"
  fi

  # Passed via `env`, not an export, so an inherited value cannot re-enable the
  # scanners (#325 / ADR 0016: a committed settings.json can set env vars).
  # `-i` matters as much as the absolute path: without it every unlisted
  # ambient variable survives into grok, and loader variables (BASH_ENV,
  # NODE_OPTIONS, DYLD_*, LD_PRELOAD) run code before the sandbox exists.
  if [[ "$arm" == *"/usr/bin/env -i"* ]]; then
    pass "$where: env is absolute AND clears the environment (-i)"
  else
    fail "$where: grok arm does not use '/usr/bin/env -i' — an injected ambient variable would reach grok"
  fi

  # `-i` is too late for the loader: LD_PRELOAD / LD_AUDIT act while
  # /usr/bin/env itself is being loaded, so they must be blanked on the exec
  # that starts env, not by env.
  if [[ "$arm" == *"LD_PRELOAD='' LD_AUDIT=''"* && "$arm" == *"LD_LIBRARY_PATH=''"* \
     && "$arm" == *"DYLD_INSERT_LIBRARIES=''"* && "$arm" == *"DYLD_LIBRARY_PATH=''"* ]]; then
    pass "$where: loader variables are blanked before env is exec'd"
  else
    fail "$where: grok arm does not blank LD_PRELOAD/LD_AUDIT/DYLD_* before exec — the loader runs injected code inside env itself, before -i clears anything"
  fi

  # As an assignment PREFIX on the shell command, never as argv words: both
  # call sites hand their argv to a helper that execs "$@", where a bare
  # LD_PRELOAD= would become the command name and the dispatch would die.
  # The prefix must therefore come BEFORE the helper name on its line.
  _prefix_line="$(printf '%s\n' "$arm" | /usr/bin/grep -n 'LD_PRELOAD' | /usr/bin/head -1 | /usr/bin/cut -d: -f1)"
  _helper_line="$(printf '%s\n' "$arm" | /usr/bin/grep -nE '_portable_timeout|_run_review_with_retries' | /usr/bin/head -1 | /usr/bin/cut -d: -f1)"
  if [[ -n "$_prefix_line" && -n "$_helper_line" && "$_prefix_line" -le "$_helper_line" ]]; then
    pass "$where: the loader blanks precede the helper, so they are a shell assignment prefix"
  else
    fail "$where: the loader blanks sit inside the helper argv — the helper execs \"\$@\", so they would be run as the command name"
  fi

  # env resolves the command against the PATH on its own command line, so this
  # is what stops a PATH-shadowed `grok` from running before the sandbox exists,
  # and it is also where a pinned-only install is found — which is why
  # availability is not separately gated on the ambient PATH.
  if [[ "$arm" == *'PATH="$_GROK_PINNED_PATH"'* ]]; then
    pass "$where: grok is resolved against a PATH pinned to the verified home"
  else
    fail "$where: grok arm does not re-set PATH to \$_GROK_PINNED_PATH — an injected PATH could shadow the grok binary itself"
  fi

  # --always-approve would defeat the deny rules' whole point.
  if [[ "$arm" == *"--always-approve"* || "$arm" == *"--yolo"* ]]; then
    fail "$where: grok arm passes an always-approve flag"
  else
    pass "$where: no always-approve flag"
  fi
done

# The retired user-config clause must not creep back into the operator-facing
# warnings: it told the operator to secure a setting that was never the
# boundary, which is worse than silence.
for f in "$DISPATCH" "$RESOLVE" "$REPO_ROOT/skills/blueprint-review/scripts/run-design-review-loop.sh"; do
  if grep -q "safety relies on user-config\|Safety also requires 'always approve'\|+ 'always approve' DISABLED in grok user-config" "$f"; then
    fail "$(basename "$f"): still tells the operator grok safety depends on their user-config"
  else
    pass "$(basename "$f"): no user-config safety claim"
  fi
done

# ── the preflight itself ────────────────────────────────────────────
# It takes a path override for exactly this: the production path derives the
# home from the password database, which a test cannot fake.
# shellcheck source=/dev/null
source "$RESOLVE" >/dev/null 2>&1 || true
if ! declare -F grok_sandbox_preflight >/dev/null; then
  fail "grok_sandbox_preflight is not defined in resolve-cli.sh"
else
  # `set -e` is off in this file, so an unchecked mktemp would leave $tmp empty
  # and write every fixture to /good.toml, /wrong.toml and friends.
  if ! tmp="$(mktemp -d)" || [[ -z "$tmp" || ! -d "$tmp" ]]; then
    fail "could not create a temp dir for the preflight fixtures"
    tmp=""
  fi

  if [[ -n "$tmp" ]]; then
  # Every negative fixture below differs from the accepted one in EXACTLY ONE
  # way. A fixture that broke two rules at once could pass for the wrong
  # reason, and would keep passing after the rule it is named for was deleted.
  # The preflight requires the ABSOLUTE home-secret entries for the paths that
  # exist, alongside the ten relative globs (Codex + Greptile P1, PR #704).
  # Build them here the same way it does, so `good.toml` stays a VALID profile.
  # If it silently became a negative case, the "preflight accepts the shipped
  # profile shape" assertion would fail and every negative below would pass for
  # the wrong reason -- the exact trap this fixture matrix is built to avoid.
  _REL_DENY='"**/.grok", "**/.grok/**", "**/.claude", "**/.claude/**", "**/.cursor", "**/.cursor/**", "**/.env", "**/.env.*", "**/*.pem", "**/*.key"'
  # $ACCT_HOME, not $HOME — see the derivation near the top of this file.
  _HOME_DENY=""
  if [[ -n "$ACCT_HOME" ]]; then
    for _s in .ssh .aws; do
      [[ -e "$ACCT_HOME/$_s" ]] && _HOME_DENY="$_HOME_DENY, \"$ACCT_HOME/$_s\", \"$ACCT_HOME/$_s/**\""
    done
    [[ -e "$ACCT_HOME/.netrc" ]] && _HOME_DENY="$_HOME_DENY, \"$ACCT_HOME/.netrc\""
  fi
  # #1227 temp-root denies, one variable per platform. Every darwin fixture
  # carries the darwin set and every linux fixture the linux set, so each
  # negative is refused only for the reason it is named for.
  _TMP_DARWIN=('"/private/tmp"' '"/private/tmp/**"' '"/private/var/folders"' '"/private/var/folders/**"'
               '"/private/var/tmp"' '"/private/var/tmp/**"')
  _TMP_DENY_DARWIN=""
  for _t in "${_TMP_DARWIN[@]}"; do _TMP_DENY_DARWIN="$_TMP_DENY_DARWIN, $_t"; done
  _TMP_DENY_LINUX=', "/tmp"'
  [[ -d /var/tmp ]] && _TMP_DENY_LINUX="$_TMP_DENY_LINUX, \"/var/tmp\""

  _profile() {  # $1 = which line to replace, $2 = its replacement ('' drops it)
    local drop="${1:-}" repl="${2:-}"
    local -a lines=(
      '[profiles.busdriver-grok-review]'
      'extends = "strict"'
      'restrict_network = true'
      "deny = [${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}]"
    )
    local l
    for l in "${lines[@]}"; do
      if [[ -n "$drop" && "$l" == "$drop"* ]]; then
        [[ -n "$repl" ]] && printf '%s\n' "$repl"
      else
        printf '%s\n' "$l"
      fi
    done
  }

  _profile > "$tmp/good.toml"
  printf '%s\n' '[profiles.something-else]' > "$tmp/wrong.toml"
  ln -s "$tmp/good.toml" "$tmp/link.toml"

  # one deviation each
  _profile 'extends' > "$tmp/no-extends.toml"
  _profile 'restrict_network' > "$tmp/no-restrict.toml"
  _profile 'deny' "deny = [\"**/.grok\", \"**/.grok/**\", \"**/.claude\", \"**/.cursor\", \"**/.cursor/**\", \"**/.env\", \"**/.env.*\", \"**/*.pem\", \"**/*.key\"${_HOME_DENY}${_TMP_DENY_DARWIN}]" > "$tmp/half-deny.toml"
  # one fixture per required glob: a fixture dropping four at once would keep
  # passing after validation for three of them was deleted
  _GLOBS=('"**/.grok"' '"**/.grok/**"' '"**/.claude"' '"**/.claude/**"'
          '"**/.cursor"' '"**/.cursor/**"' '"**/.env"' '"**/.env.*"'
          '"**/*.pem"' '"**/*.key"')
  # Index-suffixed: "**/.grok" and "**/.grok/**" both strip to `grok`, so a
  # name built from the glob alone had the paired fixtures overwriting each
  # other and one companion going untested.
  _slug() { printf '%s-%s' "$2" "$(printf '%s' "$1" | tr -d '"*/.')" ; }
  # one fixture per required glob, each dropping exactly that one and keeping
  # the other nine. Built by array join, not by editing a string: the globs are
  # full of regex and shell metacharacters.
  for _i in "${!_GLOBS[@]}"; do
    _rest=""
    for _j in "${!_GLOBS[@]}"; do
      [[ "$_i" == "$_j" ]] && continue
      [[ -n "$_rest" ]] && _rest="$_rest, "
      _rest="$_rest${_GLOBS[$_j]}"
    done
    _profile 'deny' "deny = [$_rest${_HOME_DENY}${_TMP_DENY_DARWIN}]" > "$tmp/missing-$(_slug "${_GLOBS[$_i]}" "$_i").toml"
  done

  # required globs present only as a COMMENT, with an empty deny array
  _profile 'deny' '# deny = ["**/.grok", "**/.grok/**", "**/.claude", "**/.claude/**", "**/.cursor", "**/.cursor/**", "**/.env", "**/.env.*", "**/*.pem", "**/*.key"]
deny = []' > "$tmp/commented.toml"
  # single-quoted entries whose VALUES contain the quote characters: the denied
  # paths are not the ones a substring search sees
  # Differs from the accepted profile in ONE way: a backslash. Every required
  # glob is still present and correctly spelled, so only the escape rule can
  # reject it — TOML decodes escapes, which is how a source that reads like the
  # required entry becomes a value that denies something else.
  _profile 'deny' "deny = [${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}, \"a\\\\tb\"]" > "$tmp/escaped-quotes.toml"
  _profile 'deny' "deny = ['\"**/.grok\"', '\"**/.grok/**\"', '\"**/.claude\"', '\"**/.claude/**\"', '\"**/.cursor\"', '\"**/.cursor/**\"', '\"**/.env\"', '\"**/.env.*\"', '\"**/*.pem\"', '\"**/*.key\"']" > "$tmp/literal-quotes.toml"

  { _profile; echo 'read_write = ["/"]'; }            > "$tmp/widened.toml"
  { _profile; echo '"read_write" = ["/"]'; }          > "$tmp/quoted-widen.toml"
  { _profile; echo "'read_write' = ['/']"; }          > "$tmp/squoted-widen.toml"
  { _profile; echo 'read_only = ["/"]'; }             > "$tmp/read-only-widen.toml"
  { _profile; echo '"read\u005fwrite" = ["/"]'; }     > "$tmp/unicode-key.toml"
  { _profile; echo '"read\U0000005fwrite" = ["/"]'; } > "$tmp/unicode-key-upper.toml"
  { _profile; printf 'note = """\n"**/.grok"\n"""\n'; } > "$tmp/multiline.toml"
  printf '%s\n' '[profiles.busdriver-grok-review]' '[decoy]' > "$tmp/decoy-head.toml"
  _profile | tail -n +2 >> "$tmp/decoy-head.toml"
  printf '%s\n' '[profiles.busdriver-grok-review]' > "$tmp/header-only.toml"
  # A profile carrying ONLY the relative globs -- i.e. exactly what this fixture
  # set looked like before the P1 fix, and what an operator gets by deleting the
  # home lines. Denies nothing for real credentials.
  _profile 'deny' "deny = [${_REL_DENY}${_TMP_DENY_DARWIN}]" > "$tmp/no-home-secrets.toml"
  # ...and the shipped placeholder left un-edited, which is the likelier mistake:
  # it LOOKS like the entries are there.
  _profile 'deny' "deny = [${_REL_DENY}, \"/Users/YOU/.ssh\", \"/Users/YOU/.ssh/**\", \"/Users/YOU/.aws\", \"/Users/YOU/.aws/**\", \"/Users/YOU/.netrc\"${_TMP_DENY_DARWIN}]" > "$tmp/placeholder-home.toml"

  # #907 linux fixtures: the bare-entry form Linux requires — the same profile
  # minus the five `/**` companions — plus one deviation each for the
  # linux-deny-shape refusal and the still-required bare entries.
  _REL_BARE='"**/.grok", "**/.claude", "**/.cursor", "**/.env", "**/.env.*", "**/*.pem", "**/*.key"'
  _HOME_BARE=""
  if [[ -n "$ACCT_HOME" ]]; then
    for _s in .ssh .aws; do
      [[ -e "$ACCT_HOME/$_s" ]] && _HOME_BARE="$_HOME_BARE, \"$ACCT_HOME/$_s\""
    done
    [[ -e "$ACCT_HOME/.netrc" ]] && _HOME_BARE="$_HOME_BARE, \"$ACCT_HOME/.netrc\""
  fi
  _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}${_TMP_DENY_LINUX}]" > "$tmp/linux-good.toml"
  _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}${_TMP_DENY_LINUX}, \"**/.claude/**\"]" > "$tmp/linux-one-companion.toml"
  _profile 'deny' "deny = [\"**/.grok\", \"**/.cursor\", \"**/.env\", \"**/.env.*\", \"**/*.pem\", \"**/*.key\"${_HOME_BARE}${_TMP_DENY_LINUX}]" > "$tmp/linux-missing-claude.toml"
  # Refused on Linux whether or not the directory exists, so the fixture does
  # not depend on this host actually having ~/.ssh — only on ACCT_HOME.
  if [[ -n "$ACCT_HOME" ]]; then
    _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}${_TMP_DENY_LINUX}, \"$ACCT_HOME/.ssh/**\"]" > "$tmp/linux-ssh-companion.toml"
  fi

  # The two decoy shapes the end-anchored extends/restrict_network greps exist
  # to refuse. Both keep a REAL extends of "workspace", so the only thing that
  # could make them pass is a grep matching text that is not the assignment.
  #   1. an array ELEMENT whose text reads like the assignment (Codex P1)
  #   2. the same text inside a multiline string
  # (2) is refused by the sibling """/''' guards rather than by the anchor —
  # asserted here so deleting EITHER guard fails a test, not merely a comment.
  { _profile 'extends' 'extends = "workspace"'
    printf '%s\n' 'notes = [' \
                  "'extends = \"strict\"'," \
                  "'restrict_network = true'," \
                  ']' ; } > "$tmp/decoy-assign.toml"
  { _profile 'extends' 'extends = "workspace"'
    printf 'notes = """\nextends = "strict"\nrestrict_network = true\n"""\n' ; } \
    > "$tmp/decoy-multiline-assign.toml"

  # ...and the regression guard in the other direction: an inline comment on a
  # COMPLIANT profile must still be ACCEPTED. The comment-stripping awk runs
  # before those greps, so `extends = "strict" # required` reaches them as
  # `extends = "strict" ` and the anchor's trailing [[:space:]]* absorbs it.
  # Without this case, "tighten the anchor" could start refusing every
  # commented profile and no test would notice.
  { printf '%s\n' '[profiles.busdriver-grok-review]' \
                  'extends = "strict" # required by the review lane' \
                  'restrict_network = true # no egress' \
                  "deny = [${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}]" ; } > "$tmp/inline-comment.toml"

  # The `#`-truncation variant of the same decoy. The comment stripper tracks
  # DOUBLE quotes only, so a `#` inside a SINGLE-quoted TOML literal string
  # reads to it as a comment and truncates the element to `'extends = "strict" `
  # — which an optional-quote key pattern (["']?extends["']?) matched even
  # end-anchored. The balanced key alternation is what refuses it. Reported by
  # litmus on PR #704.
  { _profile 'extends' 'extends = "workspace"'
    printf '%s\n' 'notes = [' \
                  "'extends = \"strict\" #'," \
                  ']' ; } > "$tmp/decoy-assign-hash.toml"

  # restrict_network gets its OWN decoy: the fixtures above all leave the real
  # `restrict_network = true` in place, so weakening the SECOND anchor would
  # not have failed any of them. Here the real value is false and only a decoy
  # element carries the required text.
  { _profile 'restrict_network' 'restrict_network = false'
    printf '%s\n' 'notes = [' \
                  "'restrict_network = true #'," \
                  ']' ; } > "$tmp/decoy-restrict.toml"

  # The deny EXTRACTOR has the same optional-quote shape the assignment greps
  # just lost, and it is genuinely fooled: fed a single-quoted decoy element
  # placed BEFORE the real `deny = []`, it returns the DECOY's text, which
  # carries every required glob double-quoted. It is not fixed there because
  # the sibling guards below it already refuse the result — the extracted text
  # still contains the `'` that the literal-string guard rejects (and a
  # double-quoted decoy would need `\"`, which the backslash guard rejects,
  # and a multiline one needs delimiters that are refused outright). This
  # fixture pins that defence-in-depth: if either guard is ever relaxed, the
  # extractor's blind spot becomes a real fail-open on the home-secret list
  # and THIS test is what fails. Probed on PR #704.
  { _profile 'deny' 'deny = []'
    printf '%s\n' 'notes = [' \
                  "'deny = [${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}]'," \
                  ']' ; } > "$tmp/decoy-deny.toml"

  # ...and the SAME decoy without the apostrophe. This is the one that mattered:
  # `decoy-deny` above is refused by the literal-string guard, not by the
  # extractor, so it never exercised the key match at all. Here the decoy
  # element is plain double-quoted text, it sits BEFORE the real `deny = []`
  # (order is what lets the extractor lock onto it), and nothing downstream
  # objects — no apostrophe, no backslash, no multiline delimiter. With an
  # unbalanced-quote key match this profile is ACCEPTED while grok gets an empty
  # deny list. Codex P1, PR #704.
  { printf '%s\n' '[profiles.busdriver-grok-review]' \
                  'extends = "strict"' \
                  'restrict_network = true' \
                  'notes = [' \
                  '"deny = [",' \
                  "${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}" \
                  ']' \
                  'deny = []' ; } > "$tmp/decoy-deny-clean.toml"

  # ...and the balanced alternation must still accept the quoted-key spellings
  # TOML allows, or "close the unbalanced-quote hole" would silently start
  # refusing every profile that quotes its keys.
  { printf '%s\n' '[profiles.busdriver-grok-review]' \
                  '"extends" = "strict"' \
                  "'restrict_network' = true" \
                  "deny = [${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}]" ; } > "$tmp/quoted-keys.toml"

  # These fixtures carry the `/**` companions, so they are only valid under the
  # macOS rules — pin `darwin` or a Linux host refuses them as linux-deny-shape.
  if _pf_darwin "$tmp/quoted-keys.toml"; then
    pass "preflight accepts TOML quoted-key spellings (\"extends\" / 'restrict_network')"
  else
    fail "preflight refused a compliant profile using TOML quoted keys — the balanced key alternation must accept bare, double-quoted and single-quoted spellings"
  fi

  if _pf_darwin "$tmp/inline-comment.toml"; then
    pass "preflight accepts a compliant profile carrying inline comments"
  else
    fail "preflight refused a compliant profile whose extends/restrict_network lines carry inline comments — the end-anchored greps must run AFTER comment stripping"
  fi

  if _pf_darwin "$tmp/good.toml"; then
    pass "preflight accepts the shipped profile shape"
  else
    fail "preflight rejected a valid profile — every negative case below would then pass for the wrong reason"
  fi

  # name -> why it must be refused
  # A negative case treats ANY refusal as success, so an un-created fixture
  # would pass without testing anything. Verify each one exists first — and
  # that the symlink case really is a symlink.
  for _f in good wrong header-only no-extends no-restrict half-deny commented \
            decoy-assign decoy-multiline-assign inline-comment \
            decoy-assign-hash decoy-restrict quoted-keys decoy-deny decoy-deny-clean \
            literal-quotes escaped-quotes widened quoted-widen squoted-widen read-only-widen \
            unicode-key unicode-key-upper multiline decoy-head \
            no-home-secrets placeholder-home \
            linux-good linux-one-companion linux-missing-claude; do
    [[ -s "$tmp/$_f.toml" ]] || fail "fixture $_f.toml was not created — its case would pass for the wrong reason"
  done
  [[ -L "$tmp/link.toml" ]] || fail "link.toml is not a symlink — the symlink-refusal case would pass for the wrong reason"

  # The DIRECTORY check has no path override, so it is asserted on the source:
  # a symlinked ~/.grok makes every file inside it repo-controlled while each
  # one is still a regular file.
  # The only airtight answer to BASH_FUNC_* shadowing is a function-clean
  # child: `unset` can be shadowed, and so can the `builtin` that would
  # un-shadow it. `env -i` drops exported functions, `-p` stops bash
  # re-importing them, and an absolute path cannot be shadowed at all.
  if /usr/bin/grep -q '/usr/bin/env -i /bin/bash -p' "$RESOLVE"; then
    pass "the preflight runs in a function-clean child"
  else
    fail "the preflight no longer runs under env -i /bin/bash -p — an inherited BASH_FUNC_* could run inside the check that authorises the dispatch"
  fi

  # The PARENT side must be shadow-proof too, or an exported BASH_FUNC_return%%
  # turns a refusal into a pass before the clean child's verdict is ever read.
  # Keywords (`[[`, `&&`, `if`) cannot be function names and assignments are not
  # command lookups, so the parent may use only those plus absolute paths.
  # Everything between the function header and the heredoc, and everything after
  # the heredoc terminator, is parent-side; the child body legitimately uses
  # `return` and runs where nothing can shadow it.
  _parent="$(/usr/bin/awk '
    /^grok_sandbox_preflight\(\) \{/ { inp = 1 }
    /^PREFLIGHT_CHILD$/                  { inh = 0; next }
    inp && !inh                          { print }
    inp && /<<.PREFLIGHT_CHILD./         { inh = 1 }
    inp && !inh && /^\}/                  { exit }
  ' "$RESOLVE" | /usr/bin/grep -v '^[[:space:]]*#')"
  # The outputs must be cleared at entry: they are globals, so an inherited or
  # left-over value would be trusted if any path returned success without
  # setting them.
  for _v in _GROK_TRUSTED_HOME _GROK_PINNED_PATH _GROK_PREFLIGHT_WHY _GROK_PREFLIGHT_PROFILE; do
    /usr/bin/grep -qE "^  $_v=''$" "$RESOLVE" || fail "grok_sandbox_preflight does not clear $_v at entry — an inherited value could be used as verified containment"
  done
  pass "the preflight clears its output globals at entry"

  if [[ -z "$_parent" ]]; then
    fail "could not slice the parent side of grok_sandbox_preflight — the pattern needs updating"
  else
    _bad=""
    for _w in local return true false eval command builtin unset; do
      /usr/bin/grep -qE "^[[:space:]]*$_w([[:space:]]|\$)" <<<"$_parent" && _bad="$_bad $_w"
    done
    if [[ -z "$_bad" ]]; then
      pass "the preflight's parent side runs no shadowable command word"
    else
      fail "the preflight's parent side runs shadowable builtins:$_bad — an exported BASH_FUNC_* could turn a refusal into a pass"
    fi
  fi

  # The preflight's OWN exec needs the loader scrub as much as grok's: code
  # injected there could forge the success output the whole gate rests on.
  _pf_scrub=0
  for _v in LD_PRELOAD LD_AUDIT LD_LIBRARY_PATH DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH; do
    /usr/bin/grep -qE "^  $_v=''$" "$RESOLVE" || _pf_scrub=1
  done
  if [[ "$_pf_scrub" -eq 0 ]]; then
    pass "the preflight's own child exec is loader-scrubbed"
  else
    fail "the preflight launches env -i without blanking every loader variable — injected code could forge its verdict"
  fi

  # A wrapper script's interpreter is resolved at exec time, so a safe wrapper
  # path proves nothing about what actually runs.
  # Assert the REFUSAL and the regular-file guard, not just the identifier: a
  # grep for `head2` still passes if the comparison that rejects a script is
  # deleted, and reading two bytes from an executable FIFO named grok would
  # hang the gate instead of refusing.
  # Not "does not start with #!": an executable text file with no shebang is
  # handed to /bin/sh by execvp, so the test has to be what the file IS.
  # The FAT magic is shared with Java .class files, so accepting it on the magic
  # alone re-opens the wrapper path: an executable .class named grok would pass
  # and then be handed to /bin/sh on ENOEXEC.
  if /usr/bin/grep -q '01000007|0100000c) : ;;' "$CHILD"; then
    pass "the universal-binary magic is qualified by cputype, not accepted bare"
  else
    fail "the FAT magic (cafebabe) is accepted without checking the arch cputype — a Java .class shares that magic"
  fi

  # The magic alone is not proof: `\x7fELF\n` + shell text carries the right
  # first word, gets ENOEXEC, and is handed to /bin/sh. The header fields are
  # what a text payload cannot satisfy by accident.
  if /usr/bin/grep -q 'case "\$etype" in 0002|0003)' "$CHILD"; then
    pass "ELF images are validated by e_type (EXEC/DYN), not just the magic"
  else
    fail "the preflight accepts the ELF magic without checking e_type — a shell payload prefixed with the magic would pass, then be handed to /bin/sh on ENOEXEC"
  fi
  if /usr/bin/grep -q '00000002) : ;;' "$CHILD" && /usr/bin/grep -q '02000000) : ;;' "$CHILD"; then
    pass "thin Mach-O images are validated by filetype (MH_EXECUTE), both endiannesses"
  else
    fail "the preflight accepts a thin Mach-O magic without checking filetype"
  fi
  if /usr/bin/grep -q '7f454c46)' "$CHILD"; then
    pass "grok is classified from the header, with no optional-package dependency"
  else
    fail "the preflight does not read the header — either it accepts non-binaries, or it depends on file(1), which is absent from a stock Ubuntu image and would refuse every valid install"
  fi
  if /usr/bin/grep -q '/usr/bin/file' "$CHILD"; then
    fail "the preflight still calls file(1) — an optional package; on a host without it every grok install is refused as WHY=binary"
  else
    pass "the preflight does not depend on file(1)"
  fi

  # Behavioural, not textual: run the same classifier the preflight runs and
  # confirm it separates a real binary from the two wrapper shapes on THIS host.
  # A grep alone would have stayed green through the octet-stream bypass.
  # `set -e` is off here, so an unchecked mktemp would leave $_bin_probe empty,
  # write the fixtures to /shebang, /plain and /binaryish, and then report the
  # MISSING files as correctly rejected — false-green on the one check that is
  # behavioural rather than textual.
  if ! _bin_probe="$(mktemp -d)" || [[ -z "$_bin_probe" || ! -d "$_bin_probe" ]]; then
    fail "could not create a temp dir for the binary-classifier fixtures"
    _bin_probe=""
  fi
  if [[ -n "$_bin_probe" ]]; then
  printf '#!/bin/sh\necho hi\n' > "$_bin_probe/shebang"; chmod +x "$_bin_probe/shebang"
  printf 'echo hi\n' > "$_bin_probe/plain";              chmod +x "$_bin_probe/plain"
  printf 'echo hi\n\001\n' > "$_bin_probe/binaryish";   chmod +x "$_bin_probe/binaryish"
  # The exact shape Codex reported: right magic, shell body. The kernel refuses
  # it (ENOEXEC) and execvp hands it to /bin/sh — so the classifier must not
  # bless it on the strength of those four bytes.
  printf '\177ELF\necho hi\n' > "$_bin_probe/elfish";     chmod +x "$_bin_probe/elfish"
  # ACCEPT fixtures. This host is macOS, so there is no real ELF binary to
  # point at and the accept path of the ELF arm would otherwise never run -
  # which is how it shipped refusing every genuine ELF image. Synthetic headers
  # are enough: the classifier reads nothing past byte 19.
  #   ELF64 LE EXEC:  class=02 data=01 ver=01, 9 pad, e_type=02 00, e_machine
  #   ELF64 LE DYN:   same, e_type=03 00       (a PIE - how most CLIs ship)
  #   ELF32 BE EXEC:  class=01 data=02 ver=01, e_type=00 02 (byte order flips)
  printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\076\000' > "$_bin_probe/elf64le-exec"
  printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\003\000\076\000' > "$_bin_probe/elf64le-dyn"
  printf '\177ELF\001\002\001\000\000\000\000\000\000\000\000\000\000\002\000\024' > "$_bin_probe/elf32be-exec"
  # ...and one that must still be refused, so the e_type check is doing work
  # rather than the arm having been widened to accept anything ELF-shaped:
  # e_type=01 is ET_REL, an object file the kernel will not load.
  printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\001\000\076\000' > "$_bin_probe/elf64le-rel"
  # FAT (universal) headers: magic, then nfat_arch, then the first arch's
  # cputype at bytes 8..11. `cafebabf` is FAT_MAGIC_64; the `*feca` spellings
  # are the byte-swapped forms, in which the cputype is reversed too.
  printf '\312\376\272\276\000\000\000\002\001\000\000\007\000\000\000\003\000\000\000\000' > "$_bin_probe/fat-be"
  printf '\312\376\272\277\000\000\000\002\001\000\000\014\000\000\000\003\000\000\000\000' > "$_bin_probe/fat64-be"
  printf '\276\272\376\312\002\000\000\000\007\000\000\001\003\000\000\000\000\000\000\000' > "$_bin_probe/fat-swapped"
  printf '\277\272\376\312\002\000\000\000\014\000\000\001\003\000\000\000\000\000\000\000' > "$_bin_probe/fat64-swapped"
  # A Java .class shares the cafebabe magic; its bytes 8..11 are a constant-pool
  # count and tag, which cannot spell either cputype. It must still be refused.
  printf '\312\376\272\276\000\000\000\064\000\035\012\000\002\000\003\007\000\004\014\000' > "$_bin_probe/javaclass"
  # …and the swapped cputypes must NOT be honoured on a big-endian header (or
  # the two arms have been collapsed into one that accepts either spelling).
  printf '\312\376\272\276\000\000\000\002\007\000\000\001\000\000\000\003\000\000\000\000' > "$_bin_probe/fat-be-wrongorder"
  # Shorter than the 20 bytes the classifier reads: a truncated or empty
  # candidate must be refused, not indexed past its end.
  printf '\177ELF\002\001\001' > "$_bin_probe/truncated"
  : > "$_bin_probe/empty"
  chmod +x "$_bin_probe"/elf64le-exec "$_bin_probe"/elf64le-dyn \
           "$_bin_probe"/elf32be-exec "$_bin_probe"/elf64le-rel \
           "$_bin_probe"/fat-be "$_bin_probe"/fat64-be \
           "$_bin_probe"/fat-swapped "$_bin_probe"/fat64-swapped \
           "$_bin_probe"/javaclass "$_bin_probe"/fat-be-wrongorder \
           "$_bin_probe"/truncated "$_bin_probe"/empty
  # Mirrors the production predicate: header fields, not just the magic. Keep
  # the offsets in step with grok-preflight.sh - a mirror that repeats the
  # production bug agrees with it and proves nothing, which is exactly how the
  # e_type offsets shipped wrong: every assertion here was a grep for the text,
  # and the only behavioural fixtures were ones expected to be REJECTED.
  _allow() {
    local _h _et
    _h="$(/usr/bin/od -An -tx1 -N20 -- "$1" 2>/dev/null | /usr/bin/tr -d ' \n')"
    [[ ${#_h} -eq 40 ]] || return 1
    case "${_h:0:8}" in
      7f454c46)
        case "${_h:8:2}"  in 01|02) ;; *) return 1 ;; esac
        case "${_h:12:2}" in 01)    ;; *) return 1 ;; esac
        case "${_h:10:2}" in
          01) _et="${_h:34:2}${_h:32:2}" ;;
          02) _et="${_h:32:2}${_h:34:2}" ;;
          *) return 1 ;;
        esac
        case "$_et" in 0002|0003) return 0 ;; *) return 1 ;; esac ;;
      feedface|feedfacf) case "${_h:24:8}" in 00000002) return 0 ;; *) return 1 ;; esac ;;
      cefaedfe|cffaedfe) case "${_h:24:8}" in 02000000) return 0 ;; *) return 1 ;; esac ;;
      cafebabe|cafebabf) case "${_h:16:8}" in 01000007|0100000c) return 0 ;; *) return 1 ;; esac ;;
      bebafeca|bfbafeca) case "${_h:16:8}" in 07000001|0c000001) return 0 ;; *) return 1 ;; esac ;;
      *) return 1 ;;
    esac
  }
  if _allow /usr/bin/head; then
    pass "the native-image rule accepts a real binary (/usr/bin/head)"
  else
    fail "the native-image rule rejects a real binary — it would refuse every grok install"
  fi
  for _img in elf64le-exec elf64le-dyn elf32be-exec \
              fat-be fat64-be fat-swapped fat64-swapped; do
    if _allow "$_bin_probe/$_img"; then
      pass "the native-image rule accepts a genuine $_img header"
    else
      fail "the native-image rule REJECTS a genuine $_img header - grok would refuse to dispatch on every host of that architecture"
    fi
  done
  for _probe in shebang plain binaryish elfish elf64le-rel javaclass \
                fat-be-wrongorder truncated empty; do
    if _allow "$_bin_probe/$_probe"; then
      fail "the native-image rule accepts the '$_probe' wrapper — it would run before grok's sandbox"
    else
      pass "the native-image rule rejects the '$_probe' wrapper"
    fi
  done
  unset -f _allow
  rm -rf "$_bin_probe"
  fi
  if /usr/bin/grep -q '\[\[ -f "\$target" \]\] || why binary' "$CHILD"; then
    pass "the grok candidate must be a regular file before it is read"
  else
    fail "the preflight reads the candidate without requiring a regular file — an executable FIFO named grok would block it forever"
  fi

  # The config directory is checked on its own, not as a by-product of the PATH
  # walk: its pinned entry is $home/.grok/BIN, which need not exist, and a
  # non-existent entry is skipped — which would leave the directory that holds
  # the profile uncompared.
  if /usr/bin/grep -q 'cfgreal=' "$CHILD"; then
    pass "the config directory itself is checked against the reviewed tree"
  else
    fail "the config dir is only checked via the PATH walk — with no bin/ under it, a checkout containing the operator home could supply its own sandbox.toml"
  fi

  if /usr/bin/grep -q 'pathrest="\$pinned:"' "$CHILD"; then
    pass "every pinned PATH entry is checked against the reviewed tree"
  else
    fail "the containment check does not walk the whole pinned PATH — a checkout rooted at ~/.local, /opt/homebrew or /usr/local could supply grok or an interpreter it resolves"
  fi

  # the INVOCATION form, not the mention — the comment above the walk explains
  # why git is not asked, and would otherwise match
  if /usr/bin/grep -q '/usr/bin/git rev-parse' "$CHILD"; then
    fail "preflight asks git for the checkout root — GIT_DIR/GIT_WORK_TREE are injectable, so the reviewed tree could nominate its own root"
  elif /usr/bin/grep -q '\-e "\$walk/.git"' "$CHILD"; then
    pass "containment walks up for the checkout root instead of trusting git env"
  else
    fail "containment does not find the checkout root — run from a subdirectory of a checkout rooted at \$HOME, ~/.grok would pass while the branch owns it"
  fi

  if /usr/bin/grep -q 'resolve_link "\$p/grok"' "$CHILD"; then
    pass "the grok binary is resolved through symlinks before it is trusted"
  else
    fail "the grok binary is trusted by path — a trusted-looking entry could be a symlink into the reviewed checkout"
  fi

  # env execs the FIRST grok on the pinned PATH, so an unsafe first candidate
  # must fail the check, not be skipped in favour of a safe later one.
  if /usr/bin/grep -q 'target="\$(resolve_link "\$p/grok")" || why binary' "$CHILD"; then
    pass "an unsafe first grok candidate fails the preflight instead of being skipped"
  else
    fail "the PATH scan continues past an unsafe candidate — it would bless a binary that never runs"
  fi

  if /usr/bin/grep -q '\[\[ -L "\$p" \]\] && return 1' "$CHILD"; then
    pass "an unresolved symlink chain is a failure, not a partial answer"
  else
    fail "resolve_link returns a still-symlinked path at its bound — exec would follow the remaining hops elsewhere"
  fi

  if /usr/bin/grep -q 'command -v grok' "$CHILD"; then
    fail "preflight uses 'command -v grok' — it consults shell functions, so an inherited grok function passes a check that /usr/bin/env then fails with 127"
  else
    pass "preflight tests for the grok executable, not a resolvable name"
  fi

  if /usr/bin/grep -q 'root="\$(pwd -P)"' "$CHILD"; then
    pass "the child takes the reviewed-tree root from its own cwd, not a passed \$PWD"
  else
    fail "the child derives the root from a passed value — \$PWD is reassignable, so it could be forged"
  fi

  if /usr/bin/grep -q 'pwd -P' "$CHILD"; then
    pass "preflight refuses a ~/.grok that sits inside the reviewed tree"
  else
    fail "preflight does not compare RESOLVED paths — a checkout reached through a symlink could still contain ~/.grok"
  fi

  if /usr/bin/grep -q '\-x "\$p/grok"' "$CHILD"; then
    pass "preflight refuses when no grok EXECUTABLE sits on the pinned PATH"
  else
    fail "preflight does not check grok against the pinned PATH — selection and execution could disagree"
  fi

  if /usr/bin/grep -q '\-L "\$home/.grok" \]\] && why configdir' "$CHILD"; then
    pass "preflight refuses a symlinked ~/.grok directory, not just a symlinked file"
  else
    fail "preflight only checks the file for symlinks — a symlinked ~/.grok would hand the repo the profile and the grok binary"
  fi
  # #785: the runtime-socket refusal. Behavioural and host-independent — the
  # check sits outside the real-run branch precisely so it can be driven with a
  # VALID fixture profile plus a socket path, which is the only way CI (no
  # ~/.grok) can reach it at all. $2 is its socket-path override, the same
  # test-only seam as $1. good.toml is the accepted fixture asserted above, so a
  # refusal here can only be the socket.
  _sock_probe=""
  if ! _sock_probe="$(mktemp -d)" || [[ -z "$_sock_probe" || ! -d "$_sock_probe" ]]; then
    fail "could not create a temp dir for the runtime-socket fixtures"
    _sock_probe=""
  fi
  if [[ -n "$_sock_probe" ]]; then
    : > "$_sock_probe/real"
    ln -s "$_sock_probe/real" "$_sock_probe/link"
    # A negative case treats ANY refusal as success, so prove the fixture is
    # really a symlink first — same discipline as link.toml above.
    [[ -L "$_sock_probe/link" ]] || fail "the runtime-socket fixture is not a symlink — its case would pass for the wrong reason"
    # good.toml carries the `/**` companions, so pin `darwin` — under the Linux
    # rules it would refuse as linux-deny-shape before ever reaching the socket
    # check, and this host IS Linux in CI.
    _sock_out="$(_pf_darwin "$tmp/good.toml" "$_sock_probe/link" 2>/dev/null)"
    if [[ "$_sock_out" == "WHY=runtime-socket" ]]; then
      pass "preflight refuses WHY=runtime-socket when the runtime socket is a symlink (#785)"
    else
      fail "a symlinked runtime socket produced '${_sock_out:-<empty>}' instead of WHY=runtime-socket — grok would be dispatched, die applying strict's runtime-socket deny, and the slot would read runtime-failed"
    fi
    # ...and it must fire on a SYMLINK only, or every host loses the lane. The
    # accept direction is asserted whole: with a compliant profile and a
    # non-symlink socket the preflight must still SUCCEED.
    for _s in real absent; do
      if _sock_out="$(_pf_darwin "$tmp/good.toml" "$_sock_probe/$_s" 2>/dev/null)" \
         && [[ "$_sock_out" == HOME=* ]]; then
        pass "the runtime-socket check does not fire on a $_s socket path"
      else
        fail "a $_s socket path was refused ('${_sock_out:-<empty>}') — the check must fire on a symlink only, or it refuses the lane on every host"
      fi
    done
    # The seam must stay a seam: with no $2 the fixture path is unaffected, so
    # the ~40 profile-body cases above never touch the host's real socket.
    if _sock_out="$(_pf_darwin "$tmp/good.toml" 2>/dev/null)" \
       && [[ "$_sock_out" == HOME=* ]]; then
      pass "a fixture run with no socket override is unaffected by the host's real socket"
    else
      fail "the fixture path now consults the host runtime socket — every profile-body case would refuse on a Docker Desktop Mac"
    fi
    rm -rf "$_sock_probe"
  fi

  # Production callers pass no $2, so the real-run DEFAULT is the check.
  if /usr/bin/grep -q 'sock=/var/run/docker.sock' "$CHILD"; then
    pass "the runtime-socket check defaults to the path grok names in its refusal"
  else
    fail "the runtime-socket default path changed — production passes no \$2, so a changed default silently disables the #785 check"
  fi
  # ...and only in real-run mode, or the default would leak into the fixtures.
  if /usr/bin/grep -q '\[\[ "\$realrun" == 1 \]\] && sock=' "$CHILD"; then
    pass "the socket default applies to real runs only, never under a fixture"
  else
    fail "the socket default is no longer conditioned on real-run mode"
  fi

  [[ -e "$tmp/missing.toml" ]] && fail "missing.toml exists — the missing-file case is not testing what it claims"

  _cases=(
    "wrong.toml|the profile is not defined at all"
    "header-only.toml|the header is there but the body is empty"
    "no-extends.toml|extends is missing, and grok defaults to workspace (reads everything)"
    "no-restrict.toml|restrict_network is missing"
    "half-deny.toml|a directory deny lost its /** companion, leaving the contents readable"
    "commented.toml|the required globs are only in a comment; deny is empty"
    "literal-quotes.toml|single-quoted entries whose values contain the quote characters"
    "escaped-quotes.toml|a backslash escape, which decodes to something other than what the source reads as"
    "widened.toml|read_write makes paths writable again"
    "quoted-widen.toml|a double-quoted read_write key"
    "squoted-widen.toml|a single-quoted read_write key"
    "read-only-widen.toml|read_only grants extra readable paths"
    "unicode-key.toml|a lowercase \\u escape spells a widening key"
    "unicode-key-upper.toml|an uppercase \\U escape does the same"
    "multiline.toml|a multiline string can carry the required globs as text"
    "decoy-head.toml|a [decoy] table owns the fields, not the profile"
    "link.toml|a symlink can point back into the reviewed tree"
    "missing.toml|the file does not exist"
    "decoy-assign.toml|an array element reading like the assignment is not the assignment"
    "decoy-multiline-assign.toml|a multiline string can carry the assignment text"
    "decoy-assign-hash.toml|a # inside a single-quoted element truncates it into a lookalike assignment"
    "decoy-restrict.toml|the real restrict_network is false; only a decoy element says true"
    "decoy-deny.toml|the real deny is empty; a decoy element supplies the globs the extractor reads"
    "decoy-deny-clean.toml|a decoy notes array before the real empty deny supplies the globs, with no apostrophe or backslash for a later guard to catch"
  )
  # Guarded: with none of ~/.ssh, ~/.aws, ~/.netrc present there is nothing to
  # require, so these two fixtures are legitimately VALID and asserting refusal
  # would be asserting a bug. Skip loudly rather than pass for free.
  if [[ "$HOME_SECRET_PRESENT" -eq 1 && -n "$_HOME_DENY" ]]; then
    _cases+=(
      "no-home-secrets.toml|the absolute home-secret denies are absent, so real credentials are undenied"
      "placeholder-home.toml|the shipped /Users/YOU placeholder was never replaced, so it denies a path that does not exist"
    )
  else
    echo "  SKIP  home-secret deny cases: none of ~/.ssh ~/.aws ~/.netrc exist on this host, so nothing is required"
  fi
  # These fixtures all carry the macOS-form companions and expect refusal for
  # a NAMED reason — pin `darwin` so a Linux host does not refuse them
  # earlier as linux-deny-shape instead.
  # The EXPECTED reason, not any refusal: a fixture refused early for some
  # other reason would otherwise pass while testing nothing. Once the new header
  # is found, a body failure is profile-grok-review; the fixtures without that
  # header (wrong, link, missing) stop before it, at plain profile.
  for _case in "${_cases[@]}"; do
    _f="${_case%%|*}"; _why="${_case#*|}"
    case "$_f" in
      wrong.toml|link.toml|missing.toml) _want="WHY=profile" ;;
      *) _want="WHY=profile-grok-review" ;;
    esac
    _pf_out="$(_pf_darwin "$tmp/$_f")"
    if [[ "$_pf_out" == "$_want" ]]; then
      pass "preflight refuses $_f ($_why)"
    else
      fail "$_f produced '${_pf_out:-<empty>}' instead of $_want — $_why"
    fi
  done

  for _i in "${!_GLOBS[@]}"; do
    _g="${_GLOBS[$_i]}"
    _f="$tmp/missing-$(_slug "$_g" "$_i").toml"
    # the fixture must still carry the other nine, or it would be refused for a
    # reason that has nothing to do with the glob it is named for
    _built=1
    [[ -s "$_f" ]] || _built=0
    for _j in "${!_GLOBS[@]}"; do
      [[ "$_j" == "$_i" ]] && continue
      /usr/bin/grep -qF -- "${_GLOBS[$_j]}" "$_f" || _built=0
    done
    if [[ "$_built" != 1 ]]; then
      fail "fixture for a missing $_g deny was not built correctly"
    else
      _pf_out="$(_pf_darwin "$_f")"
      if [[ "$_pf_out" == "WHY=profile-grok-review" ]]; then
        pass "preflight refuses a deny list missing $_g"
      else
        fail "a deny list missing $_g produced '${_pf_out:-<empty>}' instead of WHY=profile-grok-review"
      fi
    fi
  done

  # #907: the `/**` companion rules split on platform. On Linux a bare
  # directory entry already masks the whole tree (bwrap bind-over) and the
  # companion makes grok fail at startup, so companions are refused as
  # linux-deny-shape; macOS still requires them.
  _pf_out="$(_pf_linux "$tmp/linux-good.toml")"
  if [[ "$_pf_out" == HOME=* ]]; then
    pass "linux: a bare-entries-only profile is accepted"
  else
    fail "linux: bare-entries-only profile produced '${_pf_out:-<empty>}' — the bare entries must satisfy the contract on Linux"
  fi
  _pf_out="$(_pf_linux "$tmp/good.toml")"
  if [[ "$_pf_out" == "WHY=linux-deny-shape" ]]; then
    pass "linux: a companioned profile refuses as WHY=linux-deny-shape"
  else
    fail "linux: companioned profile produced '${_pf_out:-<empty>}' instead of WHY=linux-deny-shape"
  fi
  _pf_out="$(_pf_linux "$tmp/linux-one-companion.toml")"
  if [[ "$_pf_out" == "WHY=linux-deny-shape" ]]; then
    pass "linux: a single relative companion refuses as WHY=linux-deny-shape"
  else
    fail "linux: a single '**/.claude/**' companion produced '${_pf_out:-<empty>}' instead of WHY=linux-deny-shape"
  fi
  if [[ -n "$ACCT_HOME" && -s "$tmp/linux-ssh-companion.toml" ]]; then
    _pf_out="$(_pf_linux "$tmp/linux-ssh-companion.toml")"
    if [[ "$_pf_out" == "WHY=linux-deny-shape" ]]; then
      pass "linux: a home-directory companion refuses as WHY=linux-deny-shape"
    else
      fail "linux: the '<home>/.ssh/**' companion produced '${_pf_out:-<empty>}' instead of WHY=linux-deny-shape"
    fi
  else
    echo "  SKIP  linux home-companion case: the account home could not be derived"
  fi
  _pf_out="$(_pf_linux "$tmp/linux-missing-claude.toml")"
  if [[ "$_pf_out" == "WHY=profile-grok-review" ]]; then
    pass "linux: a missing bare entry still refuses as WHY=profile-grok-review"
  else
    fail "linux: a deny list missing '**/.claude' produced '${_pf_out:-<empty>}' instead of WHY=profile-grok-review"
  fi
  _pf_out="$(_pf_darwin "$tmp/linux-good.toml")"
  if [[ "$_pf_out" == "WHY=profile-grok-review" ]]; then
    pass "darwin: a bare-entries-only profile refuses — companions are still required on macOS"
  else
    fail "darwin: bare-entries-only profile produced '${_pf_out:-<empty>}' instead of WHY=profile-grok-review"
  fi
  # The parent forwards only $1, so through it the child always runs the
  # host's real platform. A fixture valid HERE reaches the end of the child,
  # which pins no PATH under a fixture, so the wrapper refuses it as
  # `profile`: a fixture can never authorise a dispatch. One invalid here
  # must keep its own reason, or the forwarding itself could silently break.
  if [[ "$(/usr/bin/uname -s)" == "Linux" ]]; then
    _host_good=linux-good.toml; _host_bad=good.toml; _bad_why=linux-deny-shape
  else
    _host_good=good.toml; _host_bad=linux-good.toml; _bad_why=profile-grok-review
  fi
  if grok_sandbox_preflight "$tmp/$_host_good" busdriver-grok-review private-home; then _rc=0; else _rc=$?; fi
  if [[ "$_rc" != 0 && "$_GROK_PREFLIGHT_WHY" == profile && -z "$_GROK_TRUSTED_HOME$_GROK_PINNED_PATH$_GROK_PREFLIGHT_PROFILE" ]]; then
    pass "a valid fixture through the parent ($_host_good) is refused for its empty PATH, publishing nothing"
  else
    fail "a valid fixture through the parent ($_host_good) gave rc=$_rc WHY=${_GROK_PREFLIGHT_WHY:-} home=${_GROK_TRUSTED_HOME:-} path=${_GROK_PINNED_PATH:-}"
  fi
  if grok_sandbox_preflight "$tmp/$_host_bad" busdriver-grok-review private-home; then _rc=0; else _rc=$?; fi
  if [[ "$_rc" != 0 && "$_GROK_PREFLIGHT_WHY" == "$_bad_why" ]]; then
    pass "the parent forwards the fixture: $_host_bad keeps WHY=$_bad_why"
  else
    fail "the parent did not forward the fixture: $_host_bad gave rc=$_rc WHY=${_GROK_PREFLIGHT_WHY:-}, expected $_bad_why"
  fi

  # A real run (no fixture) from a cwd under a temp root refuses as cwd-temp
  # before anything else is read; from the checkout it never does.
  # The check sits after the config-directory one, so a host with no ~/.grok
  # (CI) refuses as configdir first. /tmp explicitly: $TMPDIR may be anywhere.
  if [[ -n "${ACCT_HOME:-}" ]] && _cw_dir="$(/usr/bin/mktemp -d /tmp/bd-cwdtemp.XXXXXX)" && [[ -d "$_cw_dir" ]]; then
    if [[ -d "$ACCT_HOME/.grok" && ! -L "$ACCT_HOME/.grok" ]]; then _cw_want=cwd-temp; else _cw_want=configdir; fi
    _cw_out="$(cd "$_cw_dir" && /usr/bin/env -i /bin/bash -p "$CHILD" 2>&1)"; _cw_rc=$?
    /bin/rmdir "$_cw_dir"
    if [[ "$_cw_rc" == 1 && "$_cw_out" == "WHY=$_cw_want" ]]; then
      pass "a real run from a /tmp cwd refuses as WHY=$_cw_want"
    else
      fail "a real run from a /tmp cwd gave rc=$_cw_rc '${_cw_out:-<empty>}', expected WHY=$_cw_want"
    fi
    _cw_root="$(cd -P "$REPO_ROOT" && pwd -P)"
    case "$_cw_root/" in
      /tmp/*|/var/tmp/*|/private/tmp/*|/private/var/*) echo "  SKIP  checkout-cwd case: this checkout is itself under a temp root" ;;
      *)
        _cw_out="$(cd "$REPO_ROOT" && /usr/bin/env -i /bin/bash -p "$CHILD" 2>&1)"
        if [[ "$_cw_out" != "WHY=cwd-temp" ]]; then
          pass "a real run from the checkout does not refuse as cwd-temp"
        else
          fail "a real run from the checkout ($REPO_ROOT) refused as cwd-temp"
        fi ;;
    esac
  else
    echo "  SKIP  cwd-temp cases: the account home could not be derived"
  fi

  # ── #1227: temp-root denies, header rules, the sessions directory ──────
  # One fixture per missing darwin temp entry, each keeping the other five.
  for _i in "${!_TMP_DARWIN[@]}"; do
    _rest=""
    for _j in "${!_TMP_DARWIN[@]}"; do
      [[ "$_i" == "$_j" ]] && continue
      _rest="$_rest, ${_TMP_DARWIN[$_j]}"
    done
    _profile 'deny' "deny = [${_REL_DENY}${_HOME_DENY}$_rest]" > "$tmp/tmp-missing-$_i.toml"
    _pf_out="$(_pf_darwin "$tmp/tmp-missing-$_i.toml")"
    if [[ "$_pf_out" == "WHY=profile-grok-review" ]]; then
      pass "darwin: a deny list missing ${_TMP_DARWIN[$_i]} is refused"
    else
      fail "darwin: a deny list missing ${_TMP_DARWIN[$_i]} produced '${_pf_out:-<empty>}' instead of WHY=profile-grok-review — that temp root would stay readable"
    fi
  done
  _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}${_TMP_DENY_LINUX//, \"\/tmp\"/}]" > "$tmp/linux-no-tmp.toml"
  _pf_out="$(_pf_linux "$tmp/linux-no-tmp.toml")"
  if /usr/bin/grep -qF '"/tmp"' "$tmp/linux-no-tmp.toml"; then
    fail "the linux missing-/tmp fixture still carries \"/tmp\""
  elif [[ "$_pf_out" == "WHY=profile-grok-review" ]]; then
    pass "linux: a deny list missing \"/tmp\" is refused"
  else
    fail "linux: a deny list missing \"/tmp\" produced '${_pf_out:-<empty>}' instead of WHY=profile-grok-review"
  fi
  if [[ -d /var/tmp ]]; then
    _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}, \"/tmp\"]" > "$tmp/linux-no-vartmp.toml"
    _pf_out="$(_pf_linux "$tmp/linux-no-vartmp.toml")"
    if [[ "$_pf_out" == "WHY=profile-grok-review" ]]; then
      pass "linux: a deny list missing \"/var/tmp\" is refused where /var/tmp exists"
    else
      fail "linux: a deny list missing \"/var/tmp\" produced '${_pf_out:-<empty>}' instead of WHY=profile-grok-review"
    fi
  fi
  # Linux shapes grok cannot start with: temp companions and every /private spelling.
  for _bad in '"/tmp/**"' '"/var/tmp/**"' '"/private/tmp"' '"/private/var/tmp/**"'; do
    _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}${_TMP_DENY_LINUX}, $_bad]" > "$tmp/linux-bad-shape.toml"
    _pf_out="$(_pf_linux "$tmp/linux-bad-shape.toml")"
    if [[ "$_pf_out" == "WHY=linux-deny-shape" ]]; then
      pass "linux: $_bad refuses as WHY=linux-deny-shape"
    else
      fail "linux: $_bad produced '${_pf_out:-<empty>}' instead of WHY=linux-deny-shape"
    fi
  done
  # The deny array ends at the first `]` OUTSIDE a string. An entry holding a
  # bracket expression, on an earlier line of a multi-line array, must not end
  # the extract and hide what follows it.
  { printf '%s\n' '[profiles.busdriver-grok-review]' 'extends = "strict"' 'restrict_network = true' 'deny = [' '  "/Users/YOU/.ssh/[a-z]*",' '  "/tmp/**",'
    printf '%s\n' "  ${_REL_BARE}${_HOME_BARE}${_TMP_DENY_LINUX}" ']'; } > "$tmp/linux-bracket.toml"
  _pf_out="$(_pf_linux "$tmp/linux-bracket.toml")"
  if [[ "$_pf_out" == "WHY=linux-deny-shape" ]]; then
    pass "linux: an entry after a quoted [a-z] is still checked (\"/tmp/**\" refused)"
  else
    fail "linux: a quoted [a-z] ended the deny extract early — \"/tmp/**\" after it produced '${_pf_out:-<empty>}'"
  fi
  { printf '%s\n' '[profiles.busdriver-grok-review]' 'extends = "strict"' 'restrict_network = true' 'deny = [' '  "/Users/YOU/.ssh/[a-z]*",'
    printf '%s\n' "  ${_REL_DENY}${_HOME_DENY}${_TMP_DENY_DARWIN}" ']'; } > "$tmp/darwin-bracket.toml"
  if _pf_out="$(_pf_darwin "$tmp/darwin-bracket.toml")" && [[ "$_pf_out" == HOME=* ]]; then
    pass "darwin: required entries after a quoted [a-z] are still counted"
  else
    fail "darwin: required entries after a quoted [a-z] were lost ('${_pf_out:-<empty>}')"
  fi

  # grok on Linux cannot bind a "/var/tmp" entry where that path is missing or a
  # link, and refuses to start. A test cannot change the host's /var/tmp, so a copy
  # of the preflight runs in $tmp with that path replaced by the relative "vartmp".
  /usr/bin/sed 's|/var/tmp|vartmp|g' "$CHILD" > "$tmp/preflight-vartmp.sh"
  _vt_case() {  # $1 = extra deny entries, $2 = expected output (pattern), $3 = label
    local out CHILD="$tmp/preflight-vartmp.sh"
    _profile 'deny' "deny = [${_REL_BARE}${_HOME_BARE}, \"/tmp\"$1]" > "$tmp/linux-vartmp.toml"
    out="$(cd "$tmp" && _pf_child "$tmp/linux-vartmp.toml" "" linux "" check-vartmp)"
    # shellcheck disable=SC2053  # $2 is a pattern
    if [[ "$out" == $2 ]]; then pass "linux: $3"; else fail "linux: $3 — got '${out:-<empty>}' instead of $2"; fi
  }
  _vt_case ', "vartmp"' WHY=linux-deny-shape "a /var/tmp entry where /var/tmp does not exist is refused"
  _vt_case "" 'HOME=*' "no /var/tmp entry is needed where /var/tmp does not exist"
  /bin/ln -s /usr/share "$tmp/vartmp"
  _vt_case "" WHY=linux-deny-shape "a linked /var/tmp is refused without a /var/tmp entry"
  _vt_case ', "vartmp"' WHY=linux-deny-shape "a linked /var/tmp is refused with a /var/tmp entry"
  /bin/rm -f "$tmp/vartmp"

  # Header combinations, and one bare header only.
  _old_block="$(_profile | /usr/bin/sed '1s/.*/[profiles.busdriver-review]/')"
  printf '%s\n' "$_old_block" > "$tmp/old-only.toml"
  { printf '%s\n' "$_old_block"; _profile; } > "$tmp/both.toml"
  { printf '%s\n' "$_old_block"; _profile 'deny' "deny = [${_REL_DENY}${_HOME_DENY}, \"/private/tmp\"]"; } > "$tmp/both-broken.toml"
  { _profile; printf '%s\n' '[profiles.busdriver-grok-review]' 'extends = "strict"'; } > "$tmp/dup-bare.toml"
  { _profile; printf '%s\n' '[profiles."busdriver-grok-review"]' 'extends = "strict"'; } > "$tmp/dup-quoted.toml"
  _profile | /usr/bin/sed '1s/.*/[profiles."busdriver-grok-review"]/' > "$tmp/quoted-only.toml"
  { _profile; printf '%s\n' 'profiles."busdriver-grok-review".restrict_network = false'; } > "$tmp/dotted.toml"
  { printf '%s\n' '# busdriver-grok-review is the review profile (#1227)'; _profile 'restrict_network' 'restrict_network = true # required by busdriver-grok-review'; } > "$tmp/comment-names.toml"
  # A profile whose name only starts with busdriver-grok-review is another table.
  # The name spelled with a unicode escape beside the old block: not provably absent.
  { printf '%s\n' "$_old_block"; printf '%s\n' '[profiles."busdriver-grok-r\u0065view"]' 'extends = "strict"'; } > "$tmp/escaped-name.toml"
  # The old header only inside a multiline string: not the old block, no append.
  printf '%s\n' '[profiles.other]' 'deny = """' '[profiles.busdriver-review]' '"""' > "$tmp/old-in-multiline.toml"
  # An escape even in a value: absence is not provable, so no append hint.
  { printf '%s\n' "$_old_block" '[profiles.other]' 'note = "a\u0022b"'; } > "$tmp/escaped-value.toml"
  # #1234: the bare header plus the name spelled again with an escape, as a
  # header or a top-level dotted key; and an escape in another profile's value,
  # which is fine.
  { _profile; printf '%s\n' '[profiles."busdriver-grok-r\u0065view"]' 'extends = "strict"'; } > "$tmp/dup-escaped.toml"
  { printf '%s\n' 'profiles . "busdriver-grok-r\u0065view" . restrict_network = false'; _profile; } > "$tmp/dup-escaped-dotted.toml"
  # A decoded name next to another escape stays apart; a malformed escape does
  # not swallow the name after it.
  { printf '%s\n' 'note = "busdriver-grok-r\u0065\\view"'; _profile; } > "$tmp/escape-beside-ok.toml"
  { printf '%s\n' 'note = "\ubusdriver-grok-review"'; _profile; } > "$tmp/bad-escape-name.toml"
  { _profile; printf '%s\n' '[profiles.other]' 'note = "a\u0022b"' 'deny = [' '  ["x\u0065"],' ']' '[profiles."\u0065xtra"]' 'extends = "strict"'; } > "$tmp/escaped-value-ok.toml"
  { _profile; printf '%s\n' '[profiles.busdriver-grok-review-backup]' 'extends = "strict"' 'profiles.busdriver-grok-review2.restrict_network = false'; } > "$tmp/longer-name.toml"
  # A multiline string in ANOTHER profile, holding a header-shaped line.
  { _profile; printf '%s\n' '[profiles.other]' 'extends = """' '[profiles.x]' '"""'; } > "$tmp/multiline-elsewhere.toml"
  { _profile; printf '%s\n' '[profiles.other]' "extends = '''" "x'''"; } > "$tmp/multiline-sq-elsewhere.toml"
  # ...but three quotes in a comment, or inside an ordinary string, are no multiline string.
  { printf '%s\n' '# never use """ or '"'''"' in this file'; _profile; printf '%s\n' '[profiles.other]' "deny = ['\"\"\"', \"'''\"]"; } > "$tmp/triple-quote-text.toml"
  for _hc in "old-only.toml|WHY=profile-migrate" "both-broken.toml|WHY=profile-grok-review" \
             "dup-bare.toml|WHY=profile-grok-review" "dup-quoted.toml|WHY=profile-grok-review" \
             "quoted-only.toml|WHY=profile-grok-review" "dotted.toml|WHY=profile-grok-review" \
             "multiline-elsewhere.toml|WHY=profile-grok-review" "multiline-sq-elsewhere.toml|WHY=profile-grok-review" \
             "escaped-name.toml|WHY=profile-grok-review" "escaped-value.toml|WHY=profile-grok-review" \
             "old-in-multiline.toml|WHY=profile-grok-review" "dup-escaped.toml|WHY=profile-grok-review" \
             "dup-escaped-dotted.toml|WHY=profile-grok-review" "bad-escape-name.toml|WHY=profile-grok-review"; do
    _f="${_hc%%|*}"; _want="${_hc#*|}"
    _pf_out="$(_pf_darwin "$tmp/$_f")"
    if [[ "$_pf_out" == "$_want" ]]; then
      pass "header rule: $_f refuses as $_want"
    else
      fail "header rule: $_f produced '${_pf_out:-<empty>}' instead of $_want"
    fi
  done
  for _f in both.toml comment-names.toml triple-quote-text.toml longer-name.toml escaped-value-ok.toml escape-beside-ok.toml; do
    # shellcheck disable=SC2310  # a refusal is the result under test, not an error
    if _pf_out="$(_pf_darwin "$tmp/$_f")" && [[ "$_pf_out" == HOME=* ]]; then
      pass "header rule: $_f is accepted"
    else
      fail "header rule: $_f was refused ('${_pf_out:-<empty>}')"
    fi
  done
  # #1234: an escape changes nothing but the spelling. A quoted name, written
  # literally and with every e as an escape, gets the same verdict (refused for
  # the review profile's own name, accepted otherwise), as a
  # header, a dotted key and a value. Each goes before the review block: inside
  # it any escape refuses (the body rules), whatever it spells.
  _ESC_E="$(printf '%s' '\u0065')"
  for _nm in busdriver-grok-review busdriver-grok-review-backup other; do
    for _tpl in '[profiles."@"]' 'profiles."@".extends = "strict"' 'note = "@"'; do
      { printf '%s\n' "${_tpl/@/$_nm}"; _profile; } > "$tmp/eq-lit.toml"
      { printf '%s\n' "${_tpl/@/${_nm//e/$_ESC_E}}"; _profile; } > "$tmp/eq-esc.toml"
      _eq_lit="$(_pf_darwin "$tmp/eq-lit.toml")"; _eq_esc="$(_pf_darwin "$tmp/eq-esc.toml")"
      _eq_want='HOME=*'; [[ "$_nm" == busdriver-grok-review ]] && _eq_want=WHY=profile-grok-review
      # shellcheck disable=SC2053  # _eq_want is a pattern
      if [[ "${_eq_lit%%$'\n'*}" == $_eq_want && "${_eq_esc%%$'\n'*}" == $_eq_want ]]; then
        pass "header rule: ${_tpl/@/$_nm} gets the same verdict spelled with escapes"
      else
        fail "header rule: ${_tpl/@/$_nm} got '${_eq_lit%%$'\n'*}' literally and '${_eq_esc%%$'\n'*}' with escapes, want $_eq_want"
      fi
    done
  done

  # The child's success output: exactly HOME=, PROFILE=, PATH=, in that order.
  _pf_out="$(_pf_darwin "$tmp/good.toml")"
  _order="$(printf '%s\n' "$_pf_out" | /usr/bin/cut -d= -f1 | /usr/bin/tr '\n' ' ')"
  if [[ "$_order" == "HOME PROFILE PATH " && "$_pf_out" == *$'\nPROFILE=busdriver-grok-review\n'* ]]; then
    pass "the child prints HOME=, PROFILE=busdriver-grok-review, PATH=, in that order"
  else
    fail "the child's success output is '$_order' — the wrapper reads HOME= first and takes everything after PATH= as the pinned PATH"
  fi

  # ~/.grok/sessions, through the test-only $4 (good.toml, so a refusal can
  # only be the directory). The cwd holds files named like stat formats.
  _pf_sess() { (cd "$_sx/cwd" && _pf_child "$tmp/good.toml" "" darwin "$1"); }
  _sx="$tmp/sess"
  /bin/mkdir -p "$_sx/cwd" "$_sx/d700" "$_sx/d755" "$_sx/d770" "$_sx/d1700" "$_sx/d300" "$_sx/d500"
  : > "$_sx/cwd/%Lp"; : > "$_sx/cwd/%OMp%03OLp"; : > "$_sx/file"
  /bin/chmod 700 "$_sx/d700"; /bin/chmod 755 "$_sx/d755"; /bin/chmod 770 "$_sx/d770"
  /bin/chmod 1700 "$_sx/d1700"; /bin/chmod 300 "$_sx/d300"; /bin/chmod 500 "$_sx/d500"
  /bin/ln -s "$_sx/d700" "$_sx/link"
  _sess_cases=(missing link file d755 d770 d1700)
  [[ "$(/usr/bin/id -u)" != 0 ]] && _sess_cases+=(d300 d500)
  for _c in "${_sess_cases[@]}"; do
    _pf_out="$(_pf_sess "$_sx/$_c")"
    if [[ "$_pf_out" == "WHY=sessions" ]]; then
      pass "sessions: $_c is refused"
    else
      fail "sessions: $_c produced '${_pf_out:-<empty>}' instead of WHY=sessions"
    fi
  done
  if _pf_out="$(_pf_sess "$_sx/d700")" && [[ "$_pf_out" == HOME=* ]]; then
    pass "sessions: a mode-700 directory you own is accepted, with stat-format file names in the cwd"
  else
    fail "sessions: a mode-700 directory was refused ('${_pf_out:-<empty>}')"
  fi
  # In a real run, ~/.grok/sessions under a temp root (a home under /var/tmp)
  # refuses: grok's TMPDIR would be denied and grok would run blind.
  # A sessions directory under /tmp (explicitly: mktemp honours TMPDIR) must
  # refuse with the location check on, under the host's own platform rules.
  if [[ "$(/usr/bin/uname -s)" == Linux ]]; then _loc=(linux "$tmp/linux-good.toml"); else _loc=(darwin "$tmp/good.toml"); fi
  _locd="$(/usr/bin/mktemp -d /tmp/bd-sessloc.XXXXXX)" && /bin/chmod 700 "$_locd"
  _loc_out="$(/usr/bin/env -i /bin/bash -p "$CHILD" "${_loc[1]}" "" "${_loc[0]}" "$_locd" check-location 2>&1)"
  _loc_ok="$(/usr/bin/env -i /bin/bash -p "$CHILD" "${_loc[1]}" "" "${_loc[0]}" "$_locd" 2>&1)"
  if [[ "$_loc_out" == "WHY=sessions" && "$_loc_ok" == HOME=* ]]; then
    pass "sessions: a sessions directory under a temp root refuses when the location is checked"
  else
    fail "sessions: location check gave '${_loc_out:-<empty>}' (want WHY=sessions), without it '${_loc_ok%%$'\n'*}' (want HOME=...)"
  fi
  if [[ "${_loc[0]}" == darwin ]]; then
    _up="$(cd -P "$_locd" && pwd -P)"; _up="/PRIVATE${_up#/private}"
    _loc_out="$(/usr/bin/env -i /bin/bash -p "$CHILD" "${_loc[1]}" "" darwin "$_up" check-location 2>&1)"
    if [[ ! -d "$_up" ]]; then
      echo "  SKIP  /PRIVATE spelling case: this volume is case-sensitive"
    elif [[ "$_loc_out" == "WHY=sessions" ]]; then
      pass "sessions: an upper-case /PRIVATE spelling of a temp root is still refused on macOS"
    else
      fail "sessions: the /PRIVATE spelling ($_up) gave '${_loc_out:-<empty>}' instead of WHY=sessions"
    fi
  fi
  [[ -n "${_locd:-}" ]] && /bin/rmdir "$_locd"
  # A mode-700 directory with an ACL granting another account access.
  /bin/mkdir -p "$_sx/dacl"; /bin/chmod 700 "$_sx/dacl"
  # A DEFAULT ACL on Linux leaves the mode at 700, so the refusal below is the
  # ACL check's, not the mode check's (asserted, not assumed).
  if /bin/chmod +a "everyone allow list,search" "$_sx/dacl" 2>/dev/null \
      || /usr/bin/setfacl -d -m u:nobody:rx "$_sx/dacl" 2>/dev/null; then
    _acl_mode="$(/usr/bin/stat -c '%a' "$_sx/dacl" 2>/dev/null || /usr/bin/stat -f '%Lp' "$_sx/dacl")"
    _pf_out="$(_pf_sess "$_sx/dacl")"
    if [[ "$_acl_mode" == 700 && "$_pf_out" == "WHY=sessions" ]]; then
      pass "sessions: a 700 directory with an ACL is refused"
    else
      fail "sessions: a directory with an ACL (mode $_acl_mode, want 700) produced '${_pf_out:-<empty>}' instead of WHY=sessions"
    fi
  else
    echo "  SKIP  sessions ACL case: no ACL tool on this host"
  fi
  /bin/chmod 700 "$_sx/d300" "$_sx/d500" 2>/dev/null

  unset -f _profile _slug _pf_sess
  fi

  [[ -n "$tmp" ]] && rm -rf "$tmp"
fi

# The shipped example must actually define what the preflight looks for, or the
# error message sends the operator to a file that will not satisfy it.
EXAMPLE="$REPO_ROOT/docs/examples/grok-sandbox.toml"
# Each refusal reason must produce its OWN remediation. One generic "install the
# profile" message is wrong advice for four of the five ways this refuses, and
# wrong advice on a security gate is worse than none — the operator edits a file
# that was never the problem and concludes the gate is broken.
# The reason helper must TERMINATE. It was briefly self-recursive here (a bulk
# edit rewrote its own `exit 1` into a `why` call), which printed WHY= forever
# instead of refusing — a hang where a refusal belongs.
if /usr/bin/grep -A2 '^why() {' "$CHILD" | has_match '^[[:space:]]*why '; then
  fail "why() calls itself — a refusal would loop instead of exiting"
else
  pass "why() exits rather than recursing"
fi

if declare -F grok_preflight_hint >/dev/null; then
  _GROK_PREFLIGHT_WHY=containment
  _h_containment="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=binary
  _h_binary="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=configdir
  _h_configdir="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=identity
  _h_identity="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=profile
  _h_profile="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=runtime-socket
  _h_socket="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=linux-deny-shape
  _h_linux="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=sessions
  _h_sessions="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=profile-migrate
  _h_migrate="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=profile-grok-review
  _h_grokreview="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=plugin-mismatch
  _h_mismatch="$(grok_preflight_hint)"
  _GROK_PREFLIGHT_WHY=cwd-temp
  _h_cwdtemp="$(grok_preflight_hint)"
  unset _GROK_PREFLIGHT_WHY

  # #1227's reasons each name their own fix, and the default no longer tells an
  # operator with an existing file to copy the example over it.
  if [[ "$_h_sessions" == *"~/.grok/sessions"* && "$_h_sessions" == *"700"* \
        && "$_h_migrate" == *"busdriver-grok-review"* && "$_h_migrate" == *"Keep the old block"* \
        && "$_h_grokreview" == *"repair the block in place"* \
        && "$_h_mismatch" == *"different busdriver releases"* \
        && "$_h_cwdtemp" == *"working directory is under a temp root"* ]]; then
    pass "the sessions, profile-migrate, profile-grok-review, plugin-mismatch and cwd-temp refusals each explain themselves"
  else
    fail "a #1227 refusal reason falls back to the generic profile message"
  fi
  if [[ "$_h_profile" == *"busdriver-grok-review"* && "$_h_profile" != *"Copy docs/examples/grok-sandbox.toml there, then retry"* ]]; then
    pass "the default profile hint names busdriver-grok-review and does not say to copy the example over an existing file"
  else
    fail "the default profile hint still names the old profile, or tells the operator to overwrite their sandbox.toml with the example"
  fi

  if [[ "$_h_containment" == *"INSIDE the checkout"* ]]; then
    pass "the containment refusal explains the checkout overlap, not the profile"
  else
    fail "the containment refusal reuses the generic profile message"
  fi
  if [[ "$_h_binary" == *"no grok executable"* ]]; then
    pass "the binary refusal explains the PATH problem"
  else
    fail "the binary refusal reuses the generic profile message"
  fi
  if [[ "$_h_configdir" == *"symlink"* && "$_h_identity" == *"password database"* ]]; then
    pass "the config-dir and identity refusals each explain themselves"
  else
    fail "the config-dir or identity refusal reuses the generic profile message"
  fi
  if [[ "$_h_profile" == *"docs/examples/grok-sandbox.toml"* ]]; then
    pass "the profile refusal names the file to install"
  else
    fail "the profile refusal no longer names docs/examples/grok-sandbox.toml"
  fi
  # #785's hint must NOT send the operator to the example profile: the failing
  # deny is grok's built-in strict base, and no profile edit can fix it.
  if [[ "$_h_socket" == *"docker.sock"* && "$_h_socket" != *"docs/examples/grok-sandbox.toml"* ]]; then
    pass "the runtime-socket refusal names the socket, not the example profile"
  else
    fail "the runtime-socket refusal reuses the generic profile message — it would send the operator to edit a profile that cannot fix a host symlink"
  fi
  # #907's hint must name the actual fix — delete the companions — not the
  # generic "copy the example" advice, which would re-add them.
  if [[ "$_h_linux" == *"Linux"* && "$_h_linux" == *"companion"* && "$_h_linux" == *"sandbox.toml"* ]]; then
    pass "the linux-deny-shape refusal names the platform and the companion entries to delete"
  else
    fail "the linux-deny-shape refusal reuses the generic profile message — it would send a Linux operator to install the macOS-form profile that fails to start"
  fi
else
  fail "grok_preflight_hint is not defined — the refusal messages have no source"
fi

# #785 (PR #791): the route-time warning. Two properties, and the SCOPING one
# is the load-bearing half — `runtime-socket` and `linux-deny-shape` warn,
# every other refusal reason stays silent. Without that, a host that simply
# has no grok (WHY=binary, the common case) prints a docker.sock error on
# every council and blueprint run.
#
# Behavioural, not textual, and driven through a command substitution exactly as
# production wraps the resolver (`REVIEWER_3_CLI=$(resolve_role_cli ...)`): a
# guard held in a shell VARIABLE is discarded when that subshell exits, so a
# source grep would pass a guard that never fires. stderr is what is counted —
# `$(...)` does not capture it, which is why the operator sees the hint at all.
if declare -F _grok_available >/dev/null; then
  _warn_prog='
    . "'"$RESOLVE"'" >/dev/null 2>&1 || exit 9
    grok_sandbox_preflight() { _GROK_PREFLIGHT_WHY="$WHY_FIXTURE"; return 1; }
    grok_preflight_hint() { echo "SOCKET-HINT-FIXTURE"; }
    _ignored=$(_grok_available)
    _ignored=$(_grok_available)
  '
  _warn_out="$(WHY_FIXTURE=runtime-socket /bin/bash -c "$_warn_prog" 2>&1 >/dev/null)"
  _warn_n="$(printf '%s\n' "$_warn_out" | /usr/bin/grep -c 'SOCKET-HINT-FIXTURE')"
  if [[ "$_warn_n" -ge 1 ]]; then
    pass "a runtime-socket refusal warns at route time, through the command substitution production wraps the resolver in"
  else
    fail "a runtime-socket refusal emitted no hint — the route-time refusal is silent again, which is #785's defect (the slot reads as a fallback, naming it but never the cause)"
  fi

  # Same class (#907): linux-deny-shape can only fire once the binary check
  # passed and a profile exists — grok is installed and configured and still
  # cannot run — so it warns exactly like runtime-socket.
  _warn_out="$(WHY_FIXTURE=linux-deny-shape /bin/bash -c "$_warn_prog" 2>&1 >/dev/null)"
  _warn_n="$(printf '%s\n' "$_warn_out" | /usr/bin/grep -c 'SOCKET-HINT-FIXTURE')"
  if [[ "$_warn_n" -ge 1 ]]; then
    pass "a linux-deny-shape refusal warns at route time, like runtime-socket"
  else
    fail "a linux-deny-shape refusal emitted no hint — on a Linux host with a companioned profile the route falls through to its next entry without ever saying why"
  fi

  # The other half. A host with no grok at all refuses `binary`, and must say
  # nothing — this is the scoping decision that keeps the lane quiet for every
  # operator who never had grok.
  # #1227: three more reasons of the same class — grok was set up here and
  # needs one operator step.
  for _why in profile-migrate profile-grok-review sessions; do
    _warn_out="$(WHY_FIXTURE="$_why" /bin/bash -c "$_warn_prog" 2>&1 >/dev/null)"
    _warn_n="$(printf '%s\n' "$_warn_out" | /usr/bin/grep -c 'SOCKET-HINT-FIXTURE')"
    if [[ "$_warn_n" -ge 1 ]]; then
      pass "a $_why refusal warns at route time"
    else
      fail "a $_why refusal emitted no hint at route time — grok would drop out of the route without saying why"
    fi
  done

  for _why in binary configdir containment identity profile; do
    _warn_out="$(WHY_FIXTURE="$_why" /bin/bash -c "$_warn_prog" 2>&1 >/dev/null)"
    _warn_n="$(printf '%s\n' "$_warn_out" | /usr/bin/grep -c 'SOCKET-HINT-FIXTURE')"
    if [[ "$_warn_n" -eq 0 ]]; then
      pass "a $_why refusal stays silent at route time"
    else
      fail "a $_why refusal emitted the socket hint $_warn_n time(s) — every host without grok would print a docker.sock error on every council and blueprint run, and would be told to fix the wrong thing"
    fi
  done

  # No dedup state, deliberately (see the comment on _grok_available). A marker
  # file bought a HIGH-severity symlink truncation on shared /tmp to suppress an
  # advisory line, and every atomic variant of it fails silent on an unwritable
  # TMPDIR — restoring the silence #785 exists to break.
  if /usr/bin/grep -q '_grok_socket_warn_once\|_GROK_SOCKET_WARNED' "$RESOLVE"; then
    fail "a dedup guard is back on the runtime-socket warning — a variable one does not survive the caller's command substitution, and a marker-file one is a symlink-truncation surface that fails silent when it cannot write"
  else
    pass "the runtime-socket warning carries no dedup state to attack or to go stale"
  fi
else
  fail "_grok_available is not defined — the route-time warning has no source"
fi

# The strongest statement available: run the real preflight against the file the
# error message tells operators to install. Header/glob greps alone would still
# pass an example that the preflight rejects on install.
#
# It is validated AS THE DOCS INSTRUCT IT TO BE USED — with `/Users/YOU`
# replaced by the real home — because since the home-secret requirement
# (Codex + Greptile P1, PR #704) the un-edited file MUST be refused: its
# placeholder paths deny nothing. Both halves are asserted, and the second is
# the one that matters: an example that passed while still saying `/Users/YOU`
# would be an example that protects no one.
if ! declare -F grok_sandbox_preflight >/dev/null; then
  fail "grok_sandbox_preflight is not defined — the example profile cannot be validated"
elif [[ -z "$ACCT_HOME" ]]; then
  # _acct_home yields nothing when neither /usr/bin/dscl nor /usr/bin/getent is
  # executable (common in minimal CI images). Substituting a placeholder would
  # make the preflight refuse for a host-environment reason and report it as a
  # defect — the exact trap this file's header warns against. Skip loudly.
  echo "  SKIP  example-profile validation: the account home could not be derived on this host"
else
  _ex_edited="$(mktemp)"
  # $ACCT_HOME, not $HOME: the preflight resolves the account home itself, so
  # substituting $HOME here would produce entries it does not require.
  /usr/bin/sed "s|/Users/YOU|${ACCT_HOME:-/nonexistent}|g" "$EXAMPLE" > "$_ex_edited"
  # The example ships the macOS form (with the `/**` companions), so pin the
  # platform: it must pass under the darwin rules and be REFUSED under the
  # Linux ones until the companions are deleted (#907).
  if _pf_darwin "$_ex_edited"; then
    pass "docs/examples/grok-sandbox.toml passes the macOS-form preflight once /Users/YOU is replaced, as its instructions say"
  else
    fail "docs/examples/grok-sandbox.toml does not pass the macOS-form preflight even after substituting the real home — the setup instructions would not work"
  fi
  _ex_out="$(_pf_linux "$_ex_edited")"
  if [[ "$_ex_out" == "WHY=linux-deny-shape" ]]; then
    pass "the shipped example refuses under the Linux rules until its companions are deleted"
  else
    fail "the shipped example produced '${_ex_out:-<empty>}' under Linux rules — its '/**' companions should refuse as linux-deny-shape"
  fi
  # Only meaningful when this account HAS a home secret to protect. With none of
  # ~/.ssh, ~/.aws or ~/.netrc present the requirement does not apply, the
  # unedited example is legitimately valid, and asserting refusal would assert a
  # bug. Skip loudly rather than fail on a clean account.
  if [[ "$HOME_SECRET_PRESENT" -eq 1 ]]; then
    # The child directly, not the parent: through the parent a fixture is
    # always refused (it pins no PATH), which would pass whatever the body
    # rules did. The edited copy passes above, so this refusal is the
    # placeholder's.
    _ex_out="$(_pf_darwin "$EXAMPLE")"
    if [[ "$_ex_out" == "WHY=profile-grok-review" ]]; then
      pass "the unedited example is refused, so the /Users/YOU placeholder cannot be mistaken for protection"
    else
      fail "docs/examples/grok-sandbox.toml UNEDITED produced '${_ex_out:-<empty>}' instead of WHY=profile-grok-review — the /Users/YOU placeholder denies nothing, so an operator who copied it without editing would be told their secrets are kernel-denied when they are not"
    fi
  else
    echo "  SKIP  unedited-example refusal: this account has none of ~/.ssh ~/.aws ~/.netrc, so no absolute entry is required"
  fi
  rm -f "$_ex_edited"
fi

# Every in-tree hook SOURCE must be denied, not just the vendor settings files:
# a project plugin carries its own hooks/hooks.json and is discovered
# separately, so missing one leaves the whole hook vector open.
# Both forms per directory: the bare glob matches only the directory path, the
# `/**` companion its contents. Missing either one leaves a hook file readable,
# and grok loads what it can read.
# The example carries two blocks (#1227), so the greps read the NEW block only.
_ex_new="$(/usr/bin/awk '/^\[profiles\.busdriver-grok-review\]/ { f = 1; print; next } /^\[/ { f = 0 } f' "$EXAMPLE")"
if [[ -n "$_ex_new" ]]; then
  pass "example profile carries a [profiles.busdriver-grok-review] block"
else
  fail "example profile has no [profiles.busdriver-grok-review] block — the profile-migrate hint sends the operator to it"
fi
if /usr/bin/grep -q '^\[profiles\.busdriver-review\]' "$EXAMPLE"; then
  pass "example profile keeps the old block for plugins released before #1227"
else
  fail "example profile dropped [profiles.busdriver-review] — older plugin sessions would refuse"
fi
for _t in '/private/tmp' '/private/tmp/**' '/private/var/folders' '/private/var/folders/**' '/private/var/tmp' '/private/var/tmp/**'; do
  printf '%s\n' "$_ex_new" | grep -qF "\"$_t\"" || fail "example's new block does not deny $_t"
done
for _src in '.grok' '.grok/**' '.claude' '.claude/**' '.cursor' '.cursor/**' '.env' '.env.*'; do
  if printf '%s\n' "$_ex_new" | grep -qF "\"**/$_src\""; then
    pass "example profile kernel-denies **/$_src"
  else
    fail "example profile does not deny **/$_src — a branch-planted hook, plugin, LSP command or plugin-path redirect there could load and write the CWD"
  fi
done

if printf '%s\n' "$_ex_new" | grep -qE '^[[:space:]]*extends[[:space:]]*=[[:space:]]*"strict"'; then
  pass "example profile extends strict (reads confined to CWD)"
else
  fail "example profile does not extend strict — reads would not be confined"
fi

# ── containment matching is literal, not glob ───────────────────────────
# The containment tests are `[[ "$subject" == "$root"* ]]`. Only the trailing
# `*` may be a wildcard: if the QUOTED variable were treated as a pattern, a
# checkout at a path containing `[`, `]`, `*` or `?` would silently stop being
# matched as a prefix and the gate would fail OPEN on exactly the case it
# exists for. Bash matches a quoted portion literally, and this pins that —
# raised by CodeRabbit on PR #704, which read the expression as globbing.
for _cr in '/w/re[1]' '/w/re*x' '/w/re?y'; do
  _sub="$_cr/.grok"
  if [[ "${_sub%/}/" == "${_cr%/}/"* ]]; then
    pass "containment still matches under a path containing glob metacharacters ($_cr)"
  else
    fail "containment failed OPEN for a checkout path containing glob metacharacters ($_cr) — the quoted root is being treated as a pattern"
  fi
done

# ...and the production expression must keep the root QUOTED. The loop above
# proves bash matches a quoted portion literally; it does not read
# grok-preflight.sh. An unquoted `${root%/}/*` would turn the root into a
# pattern and fail OPEN on a metacharacter path, with the loop above still
# green.
_unquoted=$(/usr/bin/grep -c '== \${root%/}/\*' "$CHILD" || true)
if [[ "${_unquoted:-0}" -eq 0 ]]; then
  pass "the containment comparisons keep the checkout root quoted"
else
  fail "a containment comparison uses an UNQUOTED root (\${root%/}/*) — a checkout path containing [ ] * or ? would stop matching as a prefix and the gate would fail OPEN"
fi
# ...and the quoted form must actually still BE there. The check above names one
# spelling of one variable; rename `root` and it counts 0 and passes while the
# gate has no containment comparison left at all. Raised by CodeRabbit on #704.
_quoted=$(/usr/bin/grep -c '== "\${root%/}/"\*' "$CHILD" || true)
if [[ "${_quoted:-0}" -ge 1 ]]; then
  pass "the quoted containment comparison is still present under the expected spelling"
else
  fail "no quoted \"\${root%/}/\"* comparison found in $CHILD — the containment check was renamed or reshaped, so the unquoted-root check above is now vacuous"
fi

# ── bash 3.2 parse ──────────────────────────────────────────────────────
# macOS ships /bin/bash 3.2 and this repo's scripts run under it. A construct
# it mis-parses is not a style nit: 3.2 reported this very file's earlier
# heredoc-inside-$() as a syntax error hundreds of lines away, at an unrelated
# `case` arm, and `bash -n` under a Homebrew bash 5 said nothing. That is the
# #595 silent-fail-open shape, so both files are parsed with the real 3.2.
if [[ -x /bin/bash ]] && /bin/bash --version 2>/dev/null | has_match 'version 3\.2'; then
  for _f in "$RESOLVE" "$DISPATCH" "$CHILD"; do
    if /bin/bash -n "$_f" 2>/dev/null; then
      pass "$(basename "$_f") parses under macOS /bin/bash 3.2"
    else
      fail "$(basename "$_f") does NOT parse under /bin/bash 3.2 — sourcing it on macOS fails, and the error points at an unrelated line"
    fi
  done
else
  pass "no bash 3.2 on this host — skipping the 3.2 parse check"
fi

# ── a refused preflight is a REFUSAL, not a failed attempt ──────────────
# The consequence that matters: nothing may re-send it elsewhere. That would ship
# the prompt, and the repo content quoted in it, to a different CLI than the
# one the operator asked for — after being told the lane refuses. It must also
# not be retried, and must not fail a whole batch for the other voices.
_refuse_arm="$(/usr/bin/awk '/^            else$/,/^            fi ;;$/' "$DISPATCH" | /usr/bin/grep -v '^ *#')"
# And the refusal must be self-contained: dispatch.sh tolerates resolve-cli.sh
# being absent, in which case both preflight helpers are undefined — the `if`
# fails with 127 and takes this same branch. Without shims the hint calls also
# fail, $outfile is truncated empty, and the voice reports `skipped` with no
# reason at all.
# Each shim must be guarded on ITS OWN name. Bundling them behind another
# symbol's guard means a resolve-cli.sh that defines that symbol but not these
# — a different plugin version — skips the shims entirely, which is the case
# they exist for.
# `declare -F`, never `type`: type also succeeds for an alias, a builtin, or a
# same-named EXECUTABLE on PATH, so a stray file would skip the fail-closed
# shim and then be run as the verifier.
if /usr/bin/grep -q 'if ! declare -F grok_sandbox_preflight >/dev/null; then' "$DISPATCH"; then
  pass "the preflight shim is guarded on its own name, with declare -F"
else
  fail "the preflight shim guard is missing or uses 'type' — a same-named executable on PATH would satisfy it and be run as the verifier"
fi
if /usr/bin/grep -q 'if ! declare -F grok_preflight_hint >/dev/null; then' "$DISPATCH"; then
  pass "the hint shim is guarded on its own name, with declare -F"
else
  fail "the hint shim guard is missing or uses 'type'"
fi
if /usr/bin/grep -q "type grok_sandbox_preflight\|type grok_preflight_hint" "$DISPATCH"; then
  fail "a shim guard still uses 'type' — it succeeds for executables and aliases too"
else
  pass "no shim guard uses 'type'"
fi
if /usr/bin/grep -q 'grok_sandbox_preflight() { return 1; }' "$DISPATCH"; then
  pass "the preflight shim fails closed"
else
  fail "no fail-closed shim for grok_sandbox_preflight"
fi
if /usr/bin/grep -q 'grok_preflight_hint() {' "$DISPATCH"; then
  pass "a missing resolve-cli.sh leaves a hint shim, so a refusal still states its reason"
else
  fail "no shim for grok_preflight_hint — a refusal would write an empty \$outfile and report 'skipped' with no reason"
fi

if [[ "$_refuse_arm" != *"_grok_refused=1"* ]]; then
  fail "the preflight refusal does not set _grok_refused — the shared loop would read it as a failed CLI and retry it"
else
  pass "the preflight refusal marks itself a refusal, not a failed attempt"
fi

_retry_guard="$(/usr/bin/awk '/The refusal flag is checked FIRST/,/continue/' "$DISPATCH" | /usr/bin/head -8)"
if [[ "$_retry_guard" == *'_grok_refused'* ]]; then
  pass "the retry loop does not retry a refused preflight"
else
  fail "the retry loop does not check _grok_refused — a deterministic refusal would be retried"
fi

if /usr/bin/grep -q '\[\[ "\${_grok_refused:-0}" == "1" \]\] && status="skipped"' "$DISPATCH"; then
  pass "a refused voice is skipped in a batch, not counted as a failure"
else
  fail "a refused grok is not marked skipped — one unconfigured host would fail a whole --cli all batch"
fi

# Availability and execution must agree on WHERE grok lives. `_has_cli` searches
# the ambient PATH; execution uses the pinned one. Gating on both, against two
# different path sets, rejected a pinned-only install as "grok not found" while
# telling the operator that installing it in a pinned location was enough.
if /usr/bin/grep -qE '^\s+\[\[ "\$CLI" == "grok" \]\] && ! _has_cli grok' "$DISPATCH"; then
  fail "grok availability is still gated on the ambient PATH — an install only in ~/.grok/bin would be rejected as 'not found' though the dispatch would have run it"
else
  pass "grok availability is left to the preflight, which looks where the dispatch will run"
fi

# Same for the batch path: --cli all discovery must not drop a pinned-only
# install before it can reach its own preflight.
# The array name is load-bearing and was wrong once: appending to `CLIS` while
# the loop builds `ALL_CLIS` left --cli all omitting grok exactly as before,
# and the first version of THIS test grepped for the typo, so it passed.
# Joining the batch means receiving the batch's flags. grok rejects --model,
# and as a bare `exit 1` that failed the whole batch for every other voice the
# moment a model was pinned — #594's failure mode, reintroduced by the very fix
# that put grok in the batch. It must be a REFUSAL (skipped).
if /usr/bin/grep -q 'Skipped: %s\\n. "--model is not supported by grok-build' "$DISPATCH"; then
  pass "a --model batch marks grok skipped rather than failing every other voice"
else
  fail "grok's --model rejection does not write a Skipped: marker — a --cli all --model batch fails on grok and takes every other voice down with it"
fi
# Availability and execution must answer the SAME question. A binary-only probe
# said "grok is available" on a host with the binary but no sandbox profile, so
# a ["grok","codex"] route stopped at grok, the dispatch preflight refused, and
# the voice was skipped instead of falling through to codex (Codex, PR #704).
# The fix is delegation, so what this pins is the delegation itself: there is no
# second candidate list left to drift, which is the point.
_avail_body="$(/usr/bin/sed -n '/^_grok_available()/,/^}/p' "$RESOLVE")"
if /usr/bin/printf '%s' "$_avail_body" | has_match 'grok_sandbox_preflight'; then
  pass "grok availability delegates to the preflight, so routing and execution agree"
else
  fail "grok availability does not consult grok_sandbox_preflight -- a host with the binary but no sandbox profile would route to grok, be refused at dispatch, and lose its configured fallback"
fi
# ...and it must not have grown a private copy of the candidate list again.
if /usr/bin/printf '%s' "$_avail_body" | has_match '\.grok/bin'; then
  fail "the availability probe has re-acquired its own candidate directory list -- that duplication is exactly what drifted out of step with the preflight"
else
  pass "the availability probe keeps no candidate list of its own"
fi
# The refusal must still be VISIBLE on a route that names only grok: silently
# degrading everywhere would trade one invisible failure for another.
# Scoped to the function that actually emits it, not the whole file: a comment,
# a log string or a `missing:*` CONSUMER arm elsewhere in resolve-cli.sh would
# satisfy a file-wide grep while the emit site was gone (CodeRabbit, #704). The
# emitter is `_resolve_role_cli_impl`, not the thin `resolve_role_cli` wrapper —
# CodeRabbit named the wrapper, whose 37-line body contains no `missing:` at all,
# so scoping there would have turned a real assertion into a permanent FAIL.
if /usr/bin/sed -n '/^_resolve_role_cli_impl()/,/^}/p' "$RESOLVE" \
     | /usr/bin/grep -v '^[[:space:]]*#' | has_match 'missing:'; then
  pass "a sole-grok route still reports missing:<cli> rather than resolving to nothing"
else
  fail "_resolve_role_cli_impl no longer emits a missing:<cli> sentinel -- a broken grok profile on a non-fallback route would resolve silently"
fi

# A --model refusal must block the LAUNCH unconditionally. The reporting flag
# (_grok_refused) is set only when the skip marker reaches $outfile, so gating
# the dispatch on it alone meant an unwritable $outfile fell through into a real
# `--model` grok launch (Cursor Bugbot, PR #704). Two halves, both required:
# the arm sets the launch-block flag OUTSIDE the write's success branch, and the
# gate consults it.
_mr_set=$(/usr/bin/grep -c '^[[:space:]]*_grok_model_rejected=1[[:space:]]*$' "$DISPATCH" || true)
if [[ "${_mr_set:-0}" -ge 1 ]]; then
  pass "the --model arm sets a launch-block flag that does not depend on the skip-marker write"
else
  fail "no unconditional _grok_model_rejected=1 in $DISPATCH — a --model refusal whose \$outfile write fails would fall through and launch grok with the flag it cannot accept"
fi
_mr_gate=$(/usr/bin/grep -c '_grok_model_rejected:-0' "$DISPATCH" || true)
if [[ "${_mr_gate:-0}" -ge 1 ]]; then
  pass "the grok dispatch gate consults the launch-block flag, not only the reporting flag"
else
  fail "the grok dispatch gate does not consult _grok_model_rejected — it keys on _grok_refused alone, which is conditional on a filesystem write"
fi

if /usr/bin/grep -q 'elif grok_sandbox_preflight ""' "$DISPATCH"; then
  pass "an already-refused grok skips the preflight instead of overwriting its reason"
else
  fail "the preflight still runs after a --model refusal — it overwrites \$outfile with a profile hint that is not why the voice was skipped"
fi

if /usr/bin/grep -q 'if \[\[ "\$c" == "grok" \]\]; then ALL_CLIS+=("\$c"); continue; fi' "$DISPATCH"; then
  pass "batch discovery appends grok to ALL_CLIS without an ambient-PATH probe"
else
  fail "batch discovery does not add grok to ALL_CLIS — a pinned-only install is silently omitted from --cli all and never reaches its preflight"
fi
if /usr/bin/grep -q 'CLIS+=("\$c"); continue; fi' "$DISPATCH" && ! /usr/bin/grep -q 'ALL_CLIS+=("\$c"); continue; fi' "$DISPATCH"; then
  fail "batch discovery appends to the wrong array (CLIS, not ALL_CLIS) — the append is a no-op for --cli all"
else
  pass "the batch-discovery append targets the array the loop actually uses"
fi

# ── grok memory hook + Hindsight prefetch (behaviour, not source text) ─────
MEM_HOOK="$REPO_ROOT/skills/dispatch-cli/grok-hooks/busdriver-memory.py"
if ! _mh_tmp="$(/usr/bin/mktemp -d)" || [[ -z "$_mh_tmp" || ! -d "$_mh_tmp" ]]; then
  echo "FAIL — could not create a temp dir for the memory-hook cases"; exit 1
fi
# Every run gets a private absolute TMPDIR by default, so no case writes or
# prunes the shared /tmp. A case may override it after the default.
_mh_dir="$_mh_tmp/m"
/bin/mkdir -p "$_mh_dir"
_mh() { /usr/bin/env -i PATH=/usr/bin:/bin TMPDIR="$_mh_dir" GROK_SESSION_ID="$1" "${@:3}" /usr/bin/python3 -I "$MEM_HOOK" "$2" </dev/null; }
_mh_len() { /usr/bin/python3 -I -c 'import json,sys; c=json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]; print(c.split("BEGIN UNTRUSTED MEMORY -----\n", 1)[-1].count("h"), len(c) < 10000, "untrusted reference data" in c and c.endswith("----- END UNTRUSTED MEMORY -----"))'; }

_big="$(/usr/bin/python3 -I -c 'print("h" * 20000)')"
_out="$(_mh "t$$-a" hindsight BUSDRIVER_GROK_HINDSIGHT="$_big")"
if [[ "$(printf '%s' "$_out" | _mh_len)" == "9500 True True" ]]; then
  pass "memory hook: Hindsight text is capped and framed as untrusted, under grok's 10k per-hook limit"
else
  fail "memory hook: oversized Hindsight text was not capped to 9500, framed as untrusted, and kept under 10k"
fi
if [[ -f "$_mh_dir/busdriver-grok-mem-hindsight-t$$-a" ]]; then
  pass "memory hook: the marker lands in the absolute TMPDIR grok was given"
else
  fail "memory hook: no marker in the TMPDIR grok was given — it would fall back to the denied /tmp"
fi
_out="$(_mh "t$$-a" hindsight BUSDRIVER_GROK_HINDSIGHT=x)"
if [[ -z "$_out" ]]; then
  pass "memory hook: emits once per session per source"
else
  fail "memory hook: re-emitted on a second tool call in the same session"
fi
if [[ -z "$(_mh "" hindsight BUSDRIVER_GROK_HINDSIGHT=x)$(_mh "t$$-b" bogus BUSDRIVER_GROK_HINDSIGHT=x)$(_mh "t$$-c" hindsight)" ]]; then
  pass "memory hook: no session id, an unknown source, or no text emits nothing"
else
  fail "memory hook: emitted without a session id, for an unknown source, or with no text"
fi

# Claude Mem through a stub worker: the work-state block (which tells the model
# to call work_state_write) is dropped, and the newest end of the timeline kept.
/usr/bin/printf '%s\n' \
  'import http.server, sys' \
  'body = (sys.argv[1] if len(sys.argv) > 1 else "# Work state\nUse work_state_write\n\n# [repo] recent context\n" + "old " * 3000 + "NEWEST").encode()' \
  'class H(http.server.BaseHTTPRequestHandler):' \
  '    def do_GET(self):' \
  '        self.send_response(200); self.end_headers(); self.wfile.write(body)' \
  '    def log_message(self, *a): pass' \
  's = http.server.HTTPServer(("127.0.0.1", 0), H)' \
  's.timeout = 10' \
  'print(s.server_address[1], flush=True)' \
  's.handle_request()' > "$_mh_tmp/stub.py"
/usr/bin/python3 -I "$_mh_tmp/stub.py" > "$_mh_tmp/port" &
_stub_pid=$!
for _ in $(/usr/bin/seq 50); do [[ -s "$_mh_tmp/port" ]] && break; /bin/sleep 0.2; done
_port="$(/bin/cat "$_mh_tmp/port")"
_out=""
[[ -n "$_port" ]] && _out="$(_mh "t$$-d" claude-mem CLAUDE_MEM_WORKER_PORT="$_port" GROK_WORKSPACE_ROOT=/x)"
wait "$_stub_pid" 2>/dev/null
_ctx="$(printf '%s' "$_out" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])' 2>/dev/null)"
if [[ "$_ctx" == *$'NEWEST\n----- END UNTRUSTED MEMORY -----' && "$_ctx" != *work_state_write* && "$_ctx" == *$'BEGIN UNTRUSTED MEMORY -----\n[older entries truncated]'* ]]; then
  pass "memory hook: Claude Mem drops the work-state block and keeps the newest timeline"
else
  fail "memory hook: Claude Mem output kept the work-state block, lost the newest end, or was not truncated"
fi
# A work-state-only response (no timeline heading) sends nothing, and leaves no
# marker, so a later tool call can still deliver the timeline.
: > "$_mh_tmp/port"
/usr/bin/python3 -I "$_mh_tmp/stub.py" $'# Work state\nUse work_state_write\n' > "$_mh_tmp/port" &
_stub_pid=$!
for _ in $(/usr/bin/seq 50); do [[ -s "$_mh_tmp/port" ]] && break; /bin/sleep 0.2; done
_port="$(/bin/cat "$_mh_tmp/port")"
_out="unset"
[[ -n "$_port" ]] && _out="$(_mh "t$$-f" claude-mem CLAUDE_MEM_WORKER_PORT="$_port" GROK_WORKSPACE_ROOT=/x)"
wait "$_stub_pid" 2>/dev/null
if [[ -z "$_out" && ! -e "$_mh_dir/busdriver-grok-mem-claude-mem-t$$-f" ]]; then
  pass "memory hook: a work-state-only Claude Mem response sends nothing and leaves no marker"
else
  fail "memory hook: a work-state-only response was forwarded or left its marker ($_out)"
fi
_err="$(_mh "t$$-e" claude-mem CLAUDE_MEM_WORKER_PORT=1 2>&1 >/dev/null)"; _rc=$?
if [[ $_rc -eq 0 && "$_err" == *"claude-mem skipped"* ]]; then
  pass "memory hook: an unreachable worker logs one line and exits 0"
else
  fail "memory hook: an unreachable worker did not exit 0 with a skip line (rc=$_rc)"
fi
if [[ ! -e "$_mh_dir/busdriver-grok-mem-claude-mem-t$$-e" ]]; then
  pass "memory hook: a failed fetch leaves no marker, so the next tool call retries"
else
  fail "memory hook: a failed fetch left its marker, suppressing Claude Mem for the rest of the session"
fi

# The marker directory: TMPDIR only when it is absolute, else /tmp — never
# tempfile.gettempdir(), whose last resort is the cwd (the reviewed checkout).
# The __main__ guard lets the module load without running the hook.
_md="$(/usr/bin/python3 -I -B -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("bdmem", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(" ".join(mod._marker_dir(e) for e in ({}, {"TMPDIR": ""}, {"TMPDIR": "rel/dir"}, {"TMPDIR": "/abs/dir"})))
' "$MEM_HOOK" </dev/null 2>&1)"
if [[ "$_md" == "/tmp /tmp /tmp /abs/dir" ]]; then
  pass "memory hook: unset, empty and relative TMPDIR fall back to /tmp; an absolute one is used"
else
  fail "memory hook: _marker_dir returned [$_md], expected [/tmp /tmp /tmp /abs/dir]"
fi

# An unusable TMPDIR (grok's sessions dir missing): silent, exit 0, and nothing
# written into the working directory — this holds even as root.
/bin/mkdir -p "$_mh_tmp/cwd"
_out="$(cd "$_mh_tmp/cwd" && _mh "t$$-g" hindsight TMPDIR="$_mh_tmp/missing" BUSDRIVER_GROK_HINDSIGHT=x)"; _rc=$?
_ls="$(/bin/ls -A "$_mh_tmp/cwd")"
if [[ $_rc -eq 0 && -z "$_out" && -z "$_ls" ]]; then
  pass "memory hook: a missing TMPDIR emits nothing, exits 0 and writes nothing in the cwd"
else
  fail "memory hook: a missing TMPDIR gave rc=$_rc, output [$_out], or wrote into the cwd"
fi
# A drop-box TMPDIR (write and search, no read): delivered once, then deduplicated.
# It needs a search-only open (O_SEARCH on macOS, O_PATH on Linux).
if /usr/bin/python3 -I -c 'import os, sys; sys.exit(not (hasattr(os, "O_SEARCH") or hasattr(os, "O_PATH")))'; then
_db="$_mh_tmp/dropbox"; /bin/mkdir -p "$_db"; /bin/chmod 300 "$_db"
_out="$(_mh "t$$-o" hindsight TMPDIR="$_db" BUSDRIVER_GROK_HINDSIGHT=x)"
_out2="$(_mh "t$$-o" hindsight TMPDIR="$_db" BUSDRIVER_GROK_HINDSIGHT=x)"
_dbm=0; [[ -f "$_db/busdriver-grok-mem-hindsight-t$$-o" ]] && _dbm=1
/bin/chmod 700 "$_db"
if [[ -n "$_out" && -z "$_out2" && $_dbm == 1 ]]; then
  pass "memory hook: a TMPDIR it can write but not list still delivers once per session"
else
  fail "memory hook: a write-and-search-only TMPDIR gave [$_out] then [$_out2], marker=$_dbm"
fi
else
  pass "memory hook: SKIP write-and-search-only TMPDIR (this Python has neither O_SEARCH nor O_PATH)"
fi

# The prefetch must leave the value empty, and never trip `set -e`, when
# Hindsight is not installed under the trusted home.
# shellcheck source=/dev/null
_pf_out="$( set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH=/usr/bin:/bin
            grok_hindsight_prefetch "query"; /usr/bin/printf 'survived[%s]' "$_GROK_HINDSIGHT_CTX" )"
if [[ "$_pf_out" == *"survived[]" ]]; then
  pass "prefetch: no Hindsight install leaves BUSDRIVER_GROK_HINDSIGHT empty under set -e"
else
  fail "prefetch: missing Hindsight aborted the caller or produced a value ($_pf_out)"
fi
# With a stand-in grok-hook.js, the page text is extracted from its hook JSON.
_node="$(command -v node || true)"
if [[ -n "$_node" ]]; then
  /bin/mkdir -p "$_mh_tmp/.hindsight/coding-agents/dist"
  # The operator config asks for seeding and reflect; the stand-in reports what
  # the config it was actually handed says.
  /usr/bin/printf '%s\n' '{"apiUrl":"http://x","autoSeed":true,"autoInject":"reflect","retainSessions":true,"codebaseSurvey":true,"autoUpdate":true,"harnesses":{"grok-build":{"autoSeed":true,"retainSessions":true,"banks":{"b":{"autoSeed":true,"codebaseSurvey":true}}}},"paths":{"/r":{"autoSeed":true,"autoUpdate":true}}}' \
    > "$_mh_tmp/.hindsight/coding-agent.json"
  /usr/bin/printf '%s\n' \
    'const c = JSON.parse(require("fs").readFileSync(process.env.HINDSIGHT_CONFIG, "utf8"));' \
    'const h = c.harnesses["grok-build"], b = h.banks.b, p = c.paths["/r"];' \
    'const n = [c.retainSessions, c.codebaseSurvey, c.autoUpdate, h.autoSeed, h.retainSessions, b.autoSeed, b.codebaseSurvey, p.autoSeed, p.autoUpdate];' \
    'process.stdout.write(JSON.stringify({hookSpecificOutput:{additionalContext:["PAGE-TEXT", c.apiUrl, c.autoSeed, c.autoInject, ...n, JSON.parse(require("fs").readFileSync(0, "utf8")).prompt].join(" ")}}))' \
    > "$_mh_tmp/.hindsight/coding-agents/dist/grok-hook.js"
  # shellcheck source=/dev/null
  _pf_out="$( set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH="${_node%/*}:/usr/bin:/bin"
              grok_hindsight_prefetch "query"; /usr/bin/printf '%s' "$_GROK_HINDSIGHT_CTX" )"
  _pf_want="PAGE-TEXT http://x false pages false false false false false false false false false query"
  if [[ "$_pf_out" == "$_pf_want" ]]; then
    pass "prefetch: page text comes back, and the operator config is forced read-only at every nesting level"
  else
    fail "prefetch: expected '$_pf_want', got '$_pf_out'"
  fi
  # A blueprint review prompt opens with the static rubric: query the document.
  # shellcheck source=/dev/null
  _pf_out="$( set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH="${_node%/*}:/usr/bin:/bin"
              grok_hindsight_prefetch "RUBRIC$(/usr/bin/printf 'r%.0s' {1..2500})"$'\nDocument to review:\nDOC'; /usr/bin/printf '%s' "$_GROK_HINDSIGHT_CTX" )"
  if [[ "$_pf_out" == *" DOC" && "$_pf_out" != *RUBRIC* ]]; then
    pass "prefetch: a blueprint review queries the document, not a rubric longer than 2 KB"
  else
    fail "prefetch: blueprint review query was not the document ($_pf_out)"
  fi
  # Every value Hindsight reads as true skips it; a false value does not.
  for _pf_off in 1 true YES ' on ' false; do
    # shellcheck source=/dev/null
    _pf_out="$( set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH="${_node%/*}:/usr/bin:/bin"
                HINDSIGHT_DISABLED="$_pf_off" grok_hindsight_prefetch "query"; /usr/bin/printf 'got[%s]' "$_GROK_HINDSIGHT_CTX" )"
    if [[ "$_pf_off" == false && "$_pf_out" == "got[PAGE-TEXT"* ]] || [[ "$_pf_off" != false && "$_pf_out" == "got[]" ]]; then
      pass "prefetch: an operator's HINDSIGHT_DISABLED='$_pf_off' is honored"
    else
      fail "prefetch: HINDSIGHT_DISABLED='$_pf_off' gave $_pf_out"
    fi
  done
  # Hindsight coding-agents 0.8.1+ stashes grok's prompt context (printing only a
  # systemMessage) and hands it out on the next PostToolUse. The prefetch must ask
  # for it, and the stash must live in the prefetch's own temp dir, gone after.
  /bin/cp "$_mh_tmp/.hindsight/coding-agents/dist/grok-hook.js" "$_mh_tmp/hook-0.8.0.js"
  /usr/bin/printf '%s\n' \
    'const fs = require("fs"), os = require("os"), ev = JSON.parse(fs.readFileSync(0, "utf8"));' \
    'const f = require("path").join(os.tmpdir(), ev.sessionId + ".pending");' \
    'if (ev.hook_event_name === "PostToolUse") {' \
    '  if (fs.existsSync(f)) process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:fs.readFileSync(f, "utf8")}}));' \
    '} else {' \
    '  fs.writeFileSync(f, "STASHED " + ev.prompt); fs.writeFileSync(process.env.HOME + "/stash-dir", os.tmpdir());' \
    '  process.stdout.write(JSON.stringify({systemMessage:"Hindsight"}));' \
    '}' \
    > "$_mh_tmp/.hindsight/coding-agents/dist/grok-hook.js"
  # shellcheck source=/dev/null
  _pf_out="$( set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH="${_node%/*}:/usr/bin:/bin"
              grok_hindsight_prefetch "query"; /usr/bin/printf '%s' "$_GROK_HINDSIGHT_CTX" )"
  _pf_stash="$(/bin/cat "$_mh_tmp/stash-dir" 2>/dev/null || true)"
  if [[ "$_pf_out" == "STASHED query" && -n "$_pf_stash" && ! -e "$_pf_stash" ]]; then
    pass "prefetch: a stashing (0.8.1+) hook's pages come back on PostToolUse, and the stash is cleaned up"
  else
    fail "prefetch: stashing hook gave '$_pf_out', stash dir '$_pf_stash'"
  fi
  /bin/mv "$_mh_tmp/hook-0.8.0.js" "$_mh_tmp/.hindsight/coding-agents/dist/grok-hook.js"
  # A node that resolves into the reviewed checkout must never run unsandboxed,
  # even when the review starts from a subdirectory of that checkout.
  /bin/mkdir -p "$_mh_tmp/co/.git" "$_mh_tmp/co/bin" "$_mh_tmp/co/sub"
  printf '#!/bin/bash\n/usr/bin/touch %q/ran\n' "$_mh_tmp" > "$_mh_tmp/co/bin/node"  # builtin %q
  /bin/chmod +x "$_mh_tmp/co/bin/node"
  # shellcheck source=/dev/null
  _pf_out="$( cd "$_mh_tmp/co/sub" && set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH="$_mh_tmp/co/bin:/usr/bin:/bin"
              grok_hindsight_prefetch "query" 2>/dev/null; /usr/bin/printf 'got[%s]' "$_GROK_HINDSIGHT_CTX" )"
  if [[ "$_pf_out" == "got[]" && ! -e "$_mh_tmp/ran" ]]; then
    pass "prefetch: refuses a node that resolves into the reviewed checkout"
  else
    fail "prefetch: ran a node from inside the reviewed checkout ($_pf_out)"
  fi
  # A coding-agent.json symlinked into the checkout would let the branch pick
  # the apiUrl the unsandboxed hook talks to.
  /bin/mv "$_mh_tmp/.hindsight/coding-agent.json" "$_mh_tmp/co/cfg.json"
  /bin/ln -s "$_mh_tmp/co/cfg.json" "$_mh_tmp/.hindsight/coding-agent.json"
  # shellcheck source=/dev/null
  _pf_out="$( cd "$_mh_tmp/co/sub" && set -e; source "$RESOLVE"; _GROK_TRUSTED_HOME="$_mh_tmp" _GROK_PINNED_PATH="${_node%/*}:/usr/bin:/bin"
              grok_hindsight_prefetch "query" 2>/dev/null; /usr/bin/printf 'got[%s]' "$_GROK_HINDSIGHT_CTX" )"
  if [[ "$_pf_out" == "got[]" ]]; then
    pass "prefetch: refuses a config that resolves into the reviewed checkout"
  else
    fail "prefetch: loaded a config from inside the reviewed checkout ($_pf_out)"
  fi
else
  pass "prefetch: node not installed, stand-in hook case skipped"
fi
/bin/rm -rf "$_mh_tmp"

# ── #1227: the profile name binds each call site to the preflight that checked it ──
_n_r="$(/usr/bin/grep -c 'grok_sandbox_preflight "" busdriver-grok-review private-home' "$RESOLVE")"
_n_d="$(/usr/bin/grep -c 'grok_sandbox_preflight "" busdriver-grok-review private-home' "$DISPATCH")"
_bare_calls="$(/usr/bin/grep -nE 'grok_sandbox_preflight ""[[:space:]]*(&&|;|$)' "$RESOLVE" "$DISPATCH")"
if [[ "$_n_r" -eq 2 && "$_n_d" -eq 1 && -z "$_bare_calls" ]]; then
  pass "all three preflight callers name busdriver-grok-review and the private home"
else
  fail "a preflight caller does not name the profile (resolve-cli.sh: $_n_r of 2, dispatch.sh: $_n_d of 1; unnamed: $_bare_calls)"
fi
if /usr/bin/grep -q "^            _GROK_PREFLIGHT_PROFILE=''$" "$DISPATCH" && /usr/bin/grep -q "^            _GROK_TRUSTED_HOME=''$" "$DISPATCH"; then
  pass "dispatch.sh blanks the preflight's published values before the call"
else
  fail "dispatch.sh does not blank _GROK_PREFLIGHT_PROFILE and _GROK_TRUSTED_HOME before the preflight — an inherited value would pass for this call's result"
fi

# The wrapper, against stand-in children beside a scratch "library dir".
# set -e is off in this file: an unchecked mktemp would leave the directory
# empty and point every fixture write below at the filesystem root.
if ! _wx="$(/usr/bin/mktemp -d)" || [[ -z "$_wx" || ! -d "$_wx" ]]; then
  fail "could not create a temp dir for the wrapper fixtures"; _wx=""
fi
if [[ -n "$_wx" ]]; then
# builtin printf %q: the temp path is quoted for the generated script, whatever TMPDIR holds
_w_child() { printf '#!/bin/bash\n: > %q/child-ran\nprintf "%s"\nexit %s\n' "$_wx" "$1" "${2:-0}" > "$_wx/grok-preflight.sh"; /bin/rm -f "$_wx/child-ran"; }
_w_call() { ( _bd_self_dir="$_wx"; grok_sandbox_preflight "" "$@"; /usr/bin/printf 'rc=%s why=%s profile=%s home=%s path=%s' "$?" "$_GROK_PREFLIGHT_WHY" "$_GROK_PREFLIGHT_PROFILE" "$_GROK_TRUSTED_HOME" "$_GROK_PINNED_PATH" ); }
_w_child 'HOME=/h\\nPROFILE=busdriver-grok-review\\nPATH=/p\\n'
# The last is a caller older than #1228, which runs grok in the shared ~/.grok.
for _args in "" "busdriver-review" "busdriver-grok-review"; do
  _w_out="$(_w_call $_args)"
  if [[ "$_w_out" == "rc=1 why=plugin-mismatch profile= home= path=" && ! -e "$_wx/child-ran" ]]; then
    pass "the wrapper refuses a caller naming '${_args:-nothing}' as plugin-mismatch, without running the child"
  else
    fail "the wrapper given '${_args:-nothing}' produced [$_w_out] (child ran: $([[ -e "$_wx/child-ran" ]] && echo yes || echo no))"
  fi
done
_w_out="$(_w_call busdriver-grok-review private-home)"
if [[ "$_w_out" == "rc=0 why=profile profile=busdriver-grok-review home=/h path=/p" ]]; then
  pass "the wrapper publishes HOME, PROFILE and a newline-free PATH from a confirming child"
else
  fail "the wrapper given a confirming child produced [$_w_out]"
fi
for _partial in 'HOME=/h\\nPATH=/p\\n' 'HOME=/h\\nPROFILE=busdriver-grok-review\\n' \
    'HOME=/h\\nPROFILE=busdriver-grok-review\\nPATH=' 'HOME=\\nPROFILE=busdriver-grok-review\\nPATH=/p\\n' \
    'HOME=/h\\nPATH=/p\\nPROFILE=busdriver-grok-review\\n' 'HOME=/h\\nPROFILE=busdriver-grok-review\\nPATH=/p\\nNOTE=x\\n'; do
  _w_child "$_partial"
  _w_out="$(_w_call busdriver-grok-review private-home)"
  if [[ "$_w_out" == "rc=1 "*" profile= home= path=" ]]; then
    pass "the wrapper refuses a malformed child output ($_partial), and publishes nothing"
  else
    fail "the wrapper accepted a malformed child output ($_partial): [$_w_out]"
  fi
done
_w_child 'HOME=/h\\nPROFILE=busdriver-grok-review\\nPATH=/p\\n' 3
_w_out="$(_w_call busdriver-grok-review private-home)"
if [[ "$_w_out" == "rc=1 why=profile profile= home= path=" ]]; then
  pass "the wrapper refuses a confirming output from a child that exited non-zero"
else
  fail "the wrapper accepted a child that exited 3: [$_w_out]"
fi
_w_child 'WHY=sessions\\n' 1
_w_out="$(_w_call busdriver-grok-review private-home)"
if [[ "$_w_out" == "rc=1 why=sessions"* ]]; then
  pass "the wrapper keeps a failing child's WHY= reason"
else
  fail "the wrapper lost a failing child's WHY= reason: [$_w_out]"
fi
/bin/rm -rf "$_wx"
fi

# Release pairing: this dispatch.sh against a plugin root whose resolve-cli.sh
# models an OLDER release — its preflight succeeds and sets HOME and PATH only.
# The stub grok records its argv; the dispatch must never reach it.
if ! _rp="$(/usr/bin/mktemp -d)" || [[ -z "$_rp" || ! -d "$_rp" ]]; then
  fail "could not create a temp dir for the release-pairing fixtures"; _rp=""
fi
if [[ -n "$_rp" ]]; then
/bin/mkdir -p "$_rp/bin" "$_rp/home/.grok/sessions"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > %q/grok-argv\nprintf "%%s|%%s" "$GROK_HOME" "$TMPDIR" > %q/grok-home\necho STUB-REVIEW\n' "$_rp" "$_rp" > "$_rp/bin/grok"  # builtin %q
/bin/chmod +x "$_rp/bin/grok"
_rp_root() {  # $1 = name, $2 = 1 for a preflight that confirms the profile, $3 = 1 for one that makes a private home
  /bin/mkdir -p "$_rp/$1/scripts/lib" "$_rp/cwd-$1" "$_rp/tmp-$1"
  local confirm=""
  [[ "$2" == 1 ]] && confirm=" _GROK_PREFLIGHT_PROFILE=busdriver-grok-review;"
  {
    # builtin printf: /usr/bin/printf has no %q
    printf 'grok_sandbox_preflight() { /usr/bin/printf x >> %q; _GROK_TRUSTED_HOME=%q; _GROK_PINNED_PATH=%q;%s [[ -n x ]]; }\n' \
      "$_rp/$1/calls" "$_rp/home" "$_rp/bin:/usr/bin:/bin" "$confirm"
    /usr/bin/printf '%s\n' '_portable_timeout() { shift; "$@"; }'
    if [[ "${3:-}" == 1 ]]; then
      printf 'grok_review_home_open() { _GROK_REVIEW_HOME=%q/private; }\ngrok_review_home_close() { /usr/bin/printf %%s "$_GROK_REVIEW_HOME" > %q/closed; }\n' "$_rp" "$_rp"
    fi
  } > "$_rp/$1/scripts/lib/resolve-cli.sh"
}
_rp_run() {
  ( cd "$_rp/cwd-$1" && HOME="$_rp/home" TMPDIR="$_rp/tmp-$1" BUSDRIVER_PLUGIN_ROOT="$_rp/$1" \
      BUSDRIVER_GROK_QUIET_SANDBOX_WARN=1 _GROK_PREFLIGHT_PROFILE=busdriver-grok-review \
      /bin/bash "$DISPATCH" --cli grok --prompt p 2>&1 )
}
_rp_root older 0
_rp_out="$(_rp_run older)"
_rp_saved=""
for _rp_f in "$_rp"/tmp-older/dispatch-*/dispatch-grok-*.txt; do [[ -f "$_rp_f" ]] && _rp_saved="$(<"$_rp_f")"; done
# shellcheck disable=SC2312  # a missing calls file reads as empty, which the comparison rejects
if [[ ! -e "$_rp/grok-argv" && "$(/bin/cat "$_rp/older/calls" 2>/dev/null)" == "x" \
      && "$_rp_saved" == *"did not confirm busdriver-grok-review"* && "$_rp_out" == *"grok → skipped"* ]]; then
  pass "release pairing: an older resolve-cli.sh is refused once, as skipped, even with _GROK_PREFLIGHT_PROFILE exported"
else
  fail "release pairing: an older resolve-cli.sh was not refused cleanly (grok ran: $([[ -e "$_rp/grok-argv" ]] && echo yes || echo no), calls: $(/bin/cat "$_rp/older/calls" 2>/dev/null), saved: [${_rp_saved:0:160}], out: [${_rp_out: -200}])"
fi
# #1228: confirms the profile, but has no private home to run in.
_rp_root homeless 1
_rp_out="$(_rp_run homeless)"
if [[ ! -e "$_rp/grok-argv" && "$_rp_out" == *"grok → skipped"* ]]; then
  pass "release pairing: a resolve-cli.sh without the private grok home is refused, as skipped"
else
  fail "release pairing: grok was dispatched without a private home (out: [${_rp_out: -300}])"
fi
_rp_root confirming 1 1
_rp_out="$(_rp_run confirming)"
if [[ "$(/bin/cat "$_rp/grok-home" 2>/dev/null)" == "$_rp/private|$_rp/private/sessions/tmp" && "$(/bin/cat "$_rp/closed" 2>/dev/null)" == "$_rp/private" ]]; then
  pass "dispatch.sh runs grok in the private home, and closes it"
else
  fail "dispatch.sh: grok ran in [$(/bin/cat "$_rp/grok-home" 2>/dev/null)], closed [$(/bin/cat "$_rp/closed" 2>/dev/null)]"
fi
if [[ "$(/usr/bin/grep -A1 -x -- '--sandbox' "$_rp/grok-argv" 2>/dev/null)" == $'--sandbox\nbusdriver-grok-review' ]]; then
  pass "release pairing: a preflight that confirms the profile dispatches grok with --sandbox busdriver-grok-review"
else
  fail "release pairing positive control: grok did not run with --sandbox busdriver-grok-review (out: [${_rp_out: -300}])"
fi
/bin/rm -rf "$_rp"
fi

if [[ "$FAILED" -eq 0 ]]; then echo "PASS: test-grok-sandbox-arm"; else echo "FAIL: test-grok-sandbox-arm"; fi
exit "$FAILED"
