#!/usr/bin/env bash
# tests/test-codex-broker-teardown.sh — #901: a Codex review shuts down the
# app-server broker IT started, and nothing else.
#
# `codex-companion.mjs task` keeps its app-server in a detached broker registered
# in <state root>/<slug>-<hash>/broker.json; under the review's env -i allowlist the
# state root is /tmp/codex-companion, where the plugin's SessionEnd never looks, so
# every review-started broker leaked. _execute_codex now fingerprints broker.json
# before the first dispatch (`_bd_codex_broker ... snapshot`) and afterwards shuts
# down only a broker whose registration appeared or changed (`... reap <fp>`).
#
# The companion, its broker, and the plugin lib are stubs here (no Codex, no
# network): the stub companion calls ensureBrokerSession exactly like the real one,
# and the stub broker answers broker/shutdown like app-server-broker.mjs. When the
# real openai-codex plugin is installed, every case ALSO runs against its real
# lib/ (only the broker and companion stay stubbed), so drift in the plugin's
# state layout or shutdown protocol fails here instead of leaking brokers again.
#
# Cases, per lib:
#   (a) no broker before the review  -> the review's broker is dead, its
#       broker.json and session dir are gone
#   (b) broker running before        -> reused by the review, left alive, its
#       broker.json untouched
#   (c) broker ignores broker/shutdown -> its group is SIGKILLed on a re-proven
#       identity (a member that ignores SIGTERM goes too); registration gone
#   (d) unprovable registration      -> a broker.json not in the plugin's shape, or
#       in the right shape but naming an impostor process whose command line only
#       ENDS like the broker's, is left alone and its pid never signalled; a FIFO
#       planted as broker.json neither hangs the helper nor is acted on; a
#       malformed fingerprint refuses
#   (e) #903 end to end through _execute_codex's companion arm: hand-off written
#       before the dispatch, companion dispatched, broker reaped and hand-off
#       withdrawn after it. The companion cannot be a stub here: #803 trusts only
#       the one under the password-DB home's plugin cache, so this runs the REAL
#       installed companion over a stub `codex` (no network), and skips without it
#   (f) litmus runner SIGKILLed after the broker started -> the orphan watchdog
#       (run-review-loop.sh _orphan_watch_start, driven in its production order) runs
#       the reap from the hand-off — also when the review child already exited with
#       the hand-off still populated; an EMPTY hand-off (reap already done) is inert
# SC2015: `cond && ok || bad` is safe, ok() always succeeds. SC2310/SC2312: the
# helpers are deliberately called inside conditions; their status IS the assertion.
# shellcheck disable=SC2015,SC2310,SC2312
set -euo pipefail
. "$(dirname "$0")/lib/git-env-isolation.sh" || exit 1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/resolve-cli.sh"
PASS=0
FAIL=0
ok() { echo "  PASS  $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL  $1"; FAIL=$((FAIL + 1)); }

# shellcheck source=/dev/null
source "$LIB" >/dev/null 2>&1
NODE="$(_resolve_trusted_cli_bin node 2>/dev/null || true)"
if [[ -z "$NODE" ]]; then
  echo "SKIP: no trusted node — the broker teardown helper cannot run"
  exit 0
fi

WORK="$(mktemp -d)"
WORK="$(cd "$WORK" && pwd -P)"
PIDS_TO_KILL=()
REPOS=()
SESSION_DIRS=()
cleanup() {
  local p r cmd
  # Most recorded pids are long gone by now (stopped by the very teardown under test), so
  # a number may have been reused: signal one only while its command line still carries
  # this run's private $WORK path, which every process the test starts is given (hold()
  # for plain waits). A live pid owns its group id, so the group kill reaches no one else.
  for p in ${PIDS_TO_KILL[@]+"${PIDS_TO_KILL[@]}"}; do
    cmd="$(ps -ww -o command= -p "$p" 2>/dev/null)" || continue
    case "$cmd" in
      *"$WORK"*) ;;
      *) continue ;;
    esac
    kill -KILL "-$p" 2>/dev/null || kill -KILL "$p" 2>/dev/null || true
  done
  for r in ${REPOS[@]+"${REPOS[@]}"}; do
    rm -rf "/tmp/codex-companion/$(basename "$r")"-* 2>/dev/null || true
    rm -f "$(lockfile "$r")" 2>/dev/null || true
  done
  for r in ${SESSION_DIRS[@]+"${SESSION_DIRS[@]}"}; do rm -rf "$r" 2>/dev/null || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT
# A 300s wait whose command line names this run (cleanup matches on $WORK); $1 overrides
# the marker where $WORK is not in scope. It execs, so call it only in a subshell (`&` or
# `$(...)`), where its pid is then the waiting process itself.
hold() { exec /usr/bin/perl -e 'sleep 300' "${1:-$WORK}"; }

# ── stub plugin ─────────────────────────────────────────────────────────────
STUB="$WORK/stub/scripts"
mkdir -p "$STUB/lib"
cat > "$STUB/lib/workspace.mjs" <<'JS'
import { spawnSync } from "node:child_process";
export function resolveWorkspaceRoot(cwd) {
  const r = spawnSync("git", ["rev-parse", "--show-toplevel"], { cwd, encoding: "utf8" });
  return r.status === 0 ? r.stdout.trim() : cwd;
}
JS
# Same algorithm as openai-codex 1.0.5 scripts/lib/state.mjs resolveStateDir.
cat > "$STUB/lib/state.mjs" <<'JS'
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { resolveWorkspaceRoot } from "./workspace.mjs";
export function resolveStateDir(cwd) {
  const root = resolveWorkspaceRoot(cwd);
  let canon = root;
  try { canon = fs.realpathSync.native(root); } catch { canon = root; }
  const slug = (path.basename(root) || "workspace").replace(/[^a-zA-Z0-9._-]+/g, "-").replace(/^-+|-+$/g, "") || "workspace";
  const hash = createHash("sha256").update(canon).digest("hex").slice(0, 16);
  const pd = process.env.CLAUDE_PLUGIN_DATA;
  return path.join(pd ? path.join(pd, "state") : path.join(os.tmpdir(), "codex-companion"), `${slug}-${hash}`);
}
JS
# The subset of broker-lifecycle.mjs the companion and the teardown use.
cat > "$STUB/lib/broker-lifecycle.mjs" <<'JS'
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";
import { resolveStateDir } from "./state.mjs";
const file = (cwd) => path.join(resolveStateDir(cwd), "broker.json");
const sock = (ep) => ep.slice("unix:".length);
async function ready(ep, ms) {
  const t = Date.now();
  while (Date.now() - t < ms) {
    const ok = await new Promise((r) => { const s = net.createConnection({ path: sock(ep) }); s.on("connect", () => { s.end(); r(true); }); s.on("error", () => r(false)); });
    if (ok) return true;
    await new Promise((r) => setTimeout(r, 50));
  }
  return false;
}
export async function sendBrokerShutdown(ep) {
  await new Promise((resolve) => {
    const s = net.createConnection({ path: sock(ep) });
    s.setEncoding("utf8");
    s.on("connect", () => s.write(`${JSON.stringify({ id: 1, method: "broker/shutdown", params: {} })}\n`));
    s.on("data", () => { s.end(); resolve(); });
    s.on("error", resolve);
    s.on("close", resolve);
  });
}
export function loadBrokerSession(cwd) {
  try { return JSON.parse(fs.readFileSync(file(cwd), "utf8")); } catch { return null; }
}
export function clearBrokerSession(cwd) { if (fs.existsSync(file(cwd))) fs.unlinkSync(file(cwd)); }
export function teardownBrokerSession({ endpoint = null, pidFile, logFile, sessionDir = null }) {
  for (const f of [pidFile, logFile, endpoint ? sock(endpoint) : null]) if (f && fs.existsSync(f)) fs.unlinkSync(f);
  if (sessionDir && fs.existsSync(sessionDir)) { try { fs.rmdirSync(sessionDir); } catch { /* non-empty */ } }
}
export async function ensureBrokerSession(cwd, options = {}) {
  const existing = loadBrokerSession(cwd);
  if (existing && (await ready(existing.endpoint, 150))) return existing;
  const sessionDir = fs.mkdtempSync(path.join(os.tmpdir(), "cxc-"));
  const endpoint = `unix:${path.join(sessionDir, "broker.sock")}`;
  const pidFile = path.join(sessionDir, "broker.pid");
  const logFile = path.join(sessionDir, "broker.log");
  const fd = fs.openSync(logFile, "a");
  const child = spawn(process.execPath, [options.scriptPath, "serve", "--endpoint", endpoint, "--cwd", cwd, "--pid-file", pidFile], { cwd, env: process.env, detached: true, stdio: ["ignore", fd, fd] });
  child.unref();
  fs.closeSync(fd);
  if (!(await ready(endpoint, 2000))) return null;
  const session = { endpoint, pidFile, logFile, sessionDir, pid: child.pid };
  fs.mkdirSync(resolveStateDir(cwd), { recursive: true });
  fs.writeFileSync(file(cwd), `${JSON.stringify(session, null, 2)}\n`);
  return session;
}
JS
# Stub broker: answers broker/shutdown like app-server-broker.mjs. A `.stub-hang`
# file in its --cwd makes it ignore the request and park a child in its group.
cat > "$STUB/app-server-broker.mjs" <<'JS'
import fs from "node:fs";
import net from "node:net";
import path from "node:path";
import { spawn } from "node:child_process";
const a = process.argv.slice(2);
const get = (k) => a[a.indexOf(k) + 1];
const ep = get("--endpoint").slice("unix:".length);
const pidFile = get("--pid-file");
const cwd = get("--cwd");
const hang = fs.existsSync(path.join(cwd, ".stub-hang"));
fs.writeFileSync(pidFile, `${process.pid}\n`);
if (hang) {
  // A group member that ignores SIGTERM (the disposition survives exec).
  const kid = spawn("/usr/bin/perl", ["-e", "$SIG{TERM} = q(IGNORE); sleep 300", process.cwd()], { stdio: "ignore" });
  fs.writeFileSync(path.join(cwd, ".stub-child"), `${kid.pid}\n`);
}
const srv = net.createServer((s) => {
  s.setEncoding("utf8");
  let buf = "";
  s.on("data", (c) => {
    buf += c;
    let i;
    while ((i = buf.indexOf("\n")) !== -1) {
      const m = JSON.parse(buf.slice(0, i));
      buf = buf.slice(i + 1);
      if (m.method === "broker/shutdown" && !hang) {
        s.write(`${JSON.stringify({ id: m.id, result: {} })}\n`);
        srv.close();
        for (const f of [ep, pidFile]) { try { fs.unlinkSync(f); } catch { /* gone */ } }
        process.exit(0);
      }
    }
  });
});
srv.listen(ep);
JS
# Stub companion: registers/reuses a broker exactly as `task` does.
cat > "$STUB/codex-companion.mjs" <<'JS'
import path from "node:path";
import { fileURLToPath } from "node:url";
import { ensureBrokerSession } from "./lib/broker-lifecycle.mjs";
import { resolveWorkspaceRoot } from "./lib/workspace.mjs";
const here = path.dirname(fileURLToPath(import.meta.url));
const s = await ensureBrokerSession(resolveWorkspaceRoot(process.cwd()), { scriptPath: path.join(here, "app-server-broker.mjs") });
if (!s) { process.stderr.write("stub companion: broker did not start\n"); process.exit(1); }
process.stdout.write(`${s.pid}\n`);
// `linger`: stay running like a companion mid-review, so the broker is still its child.
if (process.argv[2] === "linger") setInterval(() => {}, 1000);
JS

# Real plugin lib (when installed): same stub companion + broker, real lib/.
LIB_DIRS=("$STUB")
REAL_LIB=""
# run-shell-tests.sh gives suites a scratch HOME and passes the caller's here.
for d in "${SHELL_TEST_CALLER_HOME:-$HOME}"/.claude/plugins/cache/openai-codex/codex/*/scripts/lib; do
  [[ -f "$d/broker-lifecycle.mjs" && -f "$d/state.mjs" && -f "$d/workspace.mjs" ]] && REAL_LIB="$d"
done
if [[ -n "$REAL_LIB" ]]; then
  mkdir -p "$WORK/real/scripts"
  cp "$STUB/codex-companion.mjs" "$STUB/app-server-broker.mjs" "$WORK/real/scripts/"
  ln -s "$REAL_LIB" "$WORK/real/scripts/lib"
  LIB_DIRS+=("$WORK/real/scripts")
else
  echo "  NOTE  openai-codex plugin not installed — stub lib only"
fi

# ── helpers ─────────────────────────────────────────────────────────────────
# Sets R (not printed: REPOS must be appended in THIS shell for the cleanup trap).
new_repo() {
  R="$(mktemp -d "$WORK/repo.XXXXXX")"
  git -C "$R" init -q
  REPOS+=("$R")
}
# Run the stub companion in <repo> under the review allowlist (the same env the
# teardown resolves broker.json in). Prints the broker pid.
companion() { (cd "$1" && _bd_codex_broker_env "$PATH" "$NODE" "$2/codex-companion.mjs"); }
snapshot() { (cd "$1" && _bd_codex_broker "$NODE" "$2/codex-companion.mjs" "$PATH" snapshot); }
reap() { (cd "$1" && _bd_codex_broker "$NODE" "$2/codex-companion.mjs" "$PATH" reap "$3"); }
regfile() {
  (cd "$1" && _bd_codex_broker_env "$PATH" "$NODE" --input-type=module -e '
    const { pathToFileURL } = await import("node:url");
    const { resolveStateDir } = await import(pathToFileURL(process.argv[1] + "/state.mjs").href);
    const { resolveWorkspaceRoot } = await import(pathToFileURL(process.argv[1] + "/workspace.mjs").href);
    console.log(resolveStateDir(resolveWorkspaceRoot(process.cwd())) + "/broker.json");' -- "$2/lib")
}
# The per-workspace broker lock the helper launcher takes: keyed by the realpath of
# the repo toplevel (R is already physical, WORK is pwd -P'd), under the operator home.
# Hashed with the same perl module the launcher uses, so the key cannot diverge from it.
lockfile() {
  local h
  # shellcheck disable=SC2016 # perl body is single-quoted on purpose
  h="$(/usr/bin/perl -MDigest::SHA=sha256_hex -e 'print sha256_hex($ARGV[0])' "$1")"
  [[ "$h" =~ ^[0-9a-f]{64}$ ]] || return 1
  _trusted_operator_home >/dev/null 2>&1 || true
  printf '%s/.claude/busdriver-broker-locks/%s.lock' "${_TOH_HOME:-$HOME}" "$h"
}
# Zombie-aware, like the production running(): a killed process its parent has not yet
# reaped (common where PID 1 in a container reaps late) still passes kill -0, so read
# its state and count Z (and gone) as dead.
alive() { case "$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')" in ''|Z*) return 1 ;; *) return 0 ;; esac; }
wait_dead() { local _; for _ in $(seq 1 50); do alive "$1" || return 0; sleep 0.1; done; return 1; }
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }

for L in "${LIB_DIRS[@]}"; do
  tag="$([[ "$L" == "$STUB" ]] && echo stub-lib || echo real-lib)"
  echo "── $tag ($L/lib)"

  # (a) no broker before the review
  new_repo
  pre="$(snapshot "$R" "$L")"
  [[ "$pre" == absent ]] && ok "$tag (a) snapshot of an unregistered workspace is 'absent'" || bad "$tag (a) snapshot: '$pre'"
  pid="$(companion "$R" "$L")"; PIDS_TO_KILL+=("$pid")
  reg="$(regfile "$R" "$L")"
  sd="$(dirname "$(sed -n 's/.*"pidFile": "\(.*\)".*/\1/p' "$reg")")"
  if alive "$pid" && [[ -f "$reg" && "$reg" == /tmp/codex-companion/* ]]; then
    ok "$tag (a) review broker registered under /tmp/codex-companion (env -i state root)"
  else
    bad "$tag (a) broker not registered where expected: pid=$pid reg=$reg"
  fi
  if reap "$R" "$L" "$pre" && wait_dead "$pid"; then ok "$tag (a) reap stopped the broker the review started"; else bad "$tag (a) broker $pid still alive"; fi
  [[ ! -e "$reg" ]] && ok "$tag (a) its broker.json is gone" || bad "$tag (a) broker.json left behind: $reg"
  [[ -n "$sd" && ! -e "$sd" ]] && ok "$tag (a) its session dir is gone" || bad "$tag (a) session dir left behind: $sd"

  # (b) broker running before the review -> reused, untouched
  new_repo
  pid="$(companion "$R" "$L")"; PIDS_TO_KILL+=("$pid")
  reg="$(regfile "$R" "$L")"
  pre="$(snapshot "$R" "$L")"
  before="$(sha "$reg")"
  pid2="$(companion "$R" "$L")"
  [[ "$pid2" == "$pid" ]] && ok "$tag (b) the review reused the pre-existing broker" || bad "$tag (b) review started a new broker ($pid2 != $pid)"
  reap "$R" "$L" "$pre" || true
  sleep 0.3
  alive "$pid" && ok "$tag (b) pre-existing broker left alive" || bad "$tag (b) pre-existing broker $pid was stopped"
  [[ -f "$reg" && "$(sha "$reg")" == "$before" ]] && ok "$tag (b) its broker.json untouched" || bad "$tag (b) broker.json changed or removed"
  reap "$R" "$L" absent >/dev/null 2>&1 || true   # cleanup through the same path

  # (c) broker ignores broker/shutdown -> identity-checked group SIGKILL
  new_repo
  : > "$R/.stub-hang"
  pre="$(snapshot "$R" "$L")"
  pid="$(companion "$R" "$L")"; PIDS_TO_KILL+=("$pid")
  reg="$(regfile "$R" "$L")"
  kid="$(cat "$R/.stub-child" 2>/dev/null || true)"
  [[ -n "$kid" ]] && PIDS_TO_KILL+=("$kid")   # cleanup cannot reach it by group once the broker is gone
  if reap "$R" "$L" "$pre" 2>/dev/null && wait_dead "$pid"; then ok "$tag (c) unresponsive broker stopped after identity check"; else bad "$tag (c) unresponsive broker $pid still alive"; fi
  if [[ -n "$kid" ]] && wait_dead "$kid"; then ok "$tag (c) its SIGTERM-ignoring group member went with it"; else bad "$tag (c) group child ${kid:-?} survived"; fi
  [[ ! -e "$reg" ]] && ok "$tag (c) its broker.json is gone" || bad "$tag (c) broker.json left behind"
done

# (d) unprovable registrations are never acted on
new_repo
reg="$(regfile "$R" "$STUB")"
mkdir -p "$(dirname "$reg")"
hold & victim=$!; PIDS_TO_KILL+=("$victim")
printf '{"endpoint":"unix:/tmp/elsewhere/broker.sock","pidFile":"/tmp/elsewhere/broker.pid","logFile":"/tmp/elsewhere/broker.log","sessionDir":"/tmp/elsewhere","pid":%s}\n' "$victim" > "$reg"
reap "$R" "$STUB" absent 2>/dev/null || true
sleep 0.3
alive "$victim" && ok "(d) a registration not in the plugin's shape never gets its pid signalled" || bad "(d) foreign pid $victim was signalled"
[[ -f "$reg" ]] && ok "(d) and its broker.json is left in place" || bad "(d) foreign broker.json removed"
if reap "$R" "$STUB" "not-a-fingerprint" 2>/dev/null; then bad "(d) malformed fingerprint accepted"; else ok "(d) malformed fingerprint refused"; fi
alive "$victim" && ok "(d) refused reap touched nothing" || bad "(d) refused reap signalled $victim"

# (d) right shape, wrong process: the registration is well-formed and ours, but its
# pid is an impostor whose command line ENDS exactly like the broker's would (a
# suffix or substring identity check accepts it). Nothing may be signalled.
new_repo
reg="$(regfile "$R" "$STUB")"
mkdir -p "$(dirname "$reg")"
top="$(git -C "$R" rev-parse --show-toplevel)"
sd="$(mktemp -d /tmp/cxc-XXXXXX)"; SESSION_DIRS+=("$sd")
node_exec="$("$NODE" -p process.execPath)"
# setpgrp: lead its own group like a detached broker does — otherwise the group
# signal the teardown sends could not reach it and this case would prove nothing.
/usr/bin/perl -e 'setpgrp(0, 0); sleep 300' "$node_exec" "$STUB/app-server-broker.mjs" serve --endpoint "unix:$sd/broker.sock" --cwd "$top" --pid-file "$sd/broker.pid" &
impostor=$!; PIDS_TO_KILL+=("$impostor")
printf '{"endpoint":"unix:%s/broker.sock","pidFile":"%s/broker.pid","logFile":"%s/broker.log","sessionDir":"%s","pid":%s}\n' "$sd" "$sd" "$sd" "$sd" "$impostor" > "$reg"
sleep 0.3
if reap "$R" "$STUB" absent 2>/dev/null; then bad "(d) impostor reap reported success"; else ok "(d) impostor reap reports the broker as not stopped"; fi
alive "$impostor" && ok "(d) impostor whose command line merely ends like a broker's is never signalled" || bad "(d) impostor $impostor was signalled"
[[ -f "$reg" ]] && ok "(d) and the registration naming it is kept" || bad "(d) impostor registration removed"

# (d) right shape, real broker, wrong workspace: a registration copied from another
# workspace's LIVE broker. Even broker/shutdown alone would stop it, so it must not
# be sent — that broker and its own registration stay intact.
new_repo; other="$R"
opid="$(companion "$other" "$STUB")"; PIDS_TO_KILL+=("$opid")
oreg="$(regfile "$other" "$STUB")"
new_repo
reg="$(regfile "$R" "$STUB")"
mkdir -p "$(dirname "$reg")"
cp "$oreg" "$reg"
if reap "$R" "$STUB" absent 2>/dev/null; then bad "(d) cross-workspace reap reported success"; else ok "(d) cross-workspace reap refuses (identity names another workspace)"; fi
sleep 0.3
alive "$opid" && ok "(d) the other workspace's live broker is not shut down" || bad "(d) other workspace's broker $opid was stopped"
[[ -f "$oreg" && -S "$(sed -n 's/.*"endpoint": "unix:\(.*\)".*/\1/p' "$oreg")" ]] && ok "(d) its registration and socket are untouched" || bad "(d) other workspace's registration or socket removed"
reap "$other" "$STUB" absent >/dev/null 2>&1 || true   # cleanup through the same path

# (d) a FIFO planted as broker.json: open must not block, nothing is acted on
new_repo
reg="$(regfile "$R" "$STUB")"
mkdir -p "$(dirname "$reg")"
mkfifo "$reg"
t0=$(date +%s)
if snapshot "$R" "$STUB" >/dev/null 2>&1; then bad "(d) snapshot accepted a FIFO registration"; else ok "(d) snapshot of a FIFO registration fails (no teardown can follow)"; fi
# Unreadable is a failure, not "nothing to do": _execute_codex then keeps the hand-off.
if reap "$R" "$STUB" absent >/dev/null 2>&1; then bad "(d) reap of an unreadable registration reported success"; else ok "(d) reap of an unreadable registration reports failure"; fi
(( $(date +%s) - t0 < 15 )) && ok "(d) FIFO registration did not hang the helper" || bad "(d) FIFO registration stalled the helper"
[[ -p "$reg" ]] && ok "(d) FIFO left in place" || bad "(d) FIFO removed"

# (g) a helper that died between the clear's rename and its unlink left the registration
# under a sidecar name: the next helper puts it back before reading anything, so the
# broker stays registered (and "pre-existing" to the next review) instead of orphaned.
new_repo
pid="$(companion "$R" "$STUB")"; PIDS_TO_KILL+=("$pid")
reg="$(regfile "$R" "$STUB")"
h="$(sha "$reg")"
mv "$reg" "$reg.busdriver-reap-0123456789abcdef01234567"
got="$(snapshot "$R" "$STUB")"
[[ "$got" == "$h" ]] && ok "(g) snapshot sees the registration an interrupted clear left aside" || bad "(g) snapshot after interrupted clear: '$got' (want $h)"
[[ -f "$reg" && "$(sha "$reg")" == "$h" ]] && ok "(g) broker.json restored intact" || bad "(g) broker.json not restored"
compgen -G "$reg.busdriver-reap-*" >/dev/null && bad "(g) sidecar left behind" || ok "(g) sidecar consumed"
alive "$pid" && ok "(g) its broker left running" || bad "(g) broker $pid was stopped"

# (g) helpers in one workspace are serialized: while another holds the workspace lock,
# a helper waits (here until its alarm ends it) instead of reading broker.json.
lf="$(lockfile "$R")"
mkdir -p "$(dirname "$lf")"
# shellcheck disable=SC2016 # perl body is single-quoted on purpose
/usr/bin/perl -e 'use Fcntl qw(:flock); open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die; $| = 1; print "held\n"; sleep 30' "$lf" "$WORK" > "$WORK/held" &
holder=$!; PIDS_TO_KILL+=("$holder")
for _ in $(seq 1 50); do [[ -s "$WORK/held" ]] && break; sleep 0.1; done
t0=$(date +%s)
if got="$(cd "$R" && _BD_CODEX_BROKER_ALARM=2 _bd_codex_broker "$NODE" "$STUB/codex-companion.mjs" "$PATH" snapshot 2>/dev/null)"; then
  bad "(g) snapshot ran while another helper held the workspace lock ('$got')"
else
  ok "(g) a helper waits on the workspace lock"
fi
(( $(date +%s) - t0 < 10 )) && ok "(g) ...bounded by its alarm" || bad "(g) lock wait outlived the alarm"
kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
got="$(snapshot "$R" "$STUB")"
[[ "$got" == "$h" ]] && ok "(g) the lock is released when its holder exits" || bad "(g) snapshot after holder exit: '$got'"
reap "$R" "$STUB" absent >/dev/null 2>&1 || true   # cleanup through the same path

# (g) the bound covers the whole helper, not just node: a lookup that stalls before the
# alarm is armed still ends at the caller's budget, and takes its subprocesses with it.
t0=$(date +%s)
if (
  # shellcheck disable=SC2329 # invoked by _bd_codex_broker_env, which this overrides
  _trusted_operator_home() { hold & printf '%s\n' "$!" > "$WORK/stallpid"; hold; }
  cd "$R" && _BD_CODEX_BROKER_ALARM=2 _bd_codex_broker "$NODE" "$STUB/codex-companion.mjs" "$PATH" snapshot
) >/dev/null 2>&1; then
  bad "(g) a snapshot whose lookup stalled reported success"
else
  ok "(g) a snapshot whose lookup stalls fails (no teardown can follow)"
fi
(( $(date +%s) - t0 < 6 )) && ok "(g) ...within the caller's bound" || bad "(g) stalled lookup outlived the bound ($(( $(date +%s) - t0 ))s)"
st="$(cat "$WORK/stallpid" 2>/dev/null || true)"
[[ -n "$st" ]] && PIDS_TO_KILL+=("$st")
[[ -n "$st" ]] && wait_dead "$st" && ok "(g) ...and its stalled subprocess is killed" || bad "(g) stalled lookup subprocess ${st:-?} survived"

# (e) #903: the production sequence, through _execute_codex itself. Nothing here relaxes
# a #803 pin: the companion is whatever --print-trusted-companion resolves (the real
# installed one), and the `codex` beneath it is a stub that is trusted for the same reason
# any codex is — first on PATH, outside every checkout. Only the stub is faked: it answers
# the app-server calls `task` makes and records what it saw while the dispatch ran.
new_repo
CC="$(cd "$R" && bash "$LIB" --print-trusted-companion 2>/dev/null || true)"
if [[ -z "$CC" ]]; then
  echo "  NOTE  no trusted codex companion installed — (e) end-to-end case skipped"
else
  E2E="$WORK/e2e"
  mkdir -p "$E2E/bin"
  : > "$E2E/handoff"
  cat > "$E2E/app-server.mjs" <<'JS'
import readline from "node:readline";
const send = (m) => process.stdout.write(`${JSON.stringify(m)}\n`);
readline.createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.id === undefined) return;
  if (m.method === "thread/start") return send({ id: m.id, result: { thread: { id: "stub-thread" } } });
  if (m.method === "turn/start") {
    send({ method: "item/completed", params: { threadId: m.params.threadId, turnId: "stub-turn",
      item: { type: "agentMessage", id: "stub-msg", phase: "final_answer", text: '{"status":"PASS","issues":[],"stub":"e2e-903"}' } } });
    return send({ id: m.id, result: { turn: { id: "stub-turn", status: "completed" } } });
  }
  send({ id: m.id, result: {} });
}).on("close", () => process.exit(0));
JS
  # Paths are baked in: the companion runs under the review's env -i allowlist. They go in
  # single-quoted, so a quote, $ or backtick in the temp path stays data (#1012). Not a
  # node shebang, so the dispatch PATH puts this directory first (no needs_node prefix).
  shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
  { printf '#!/bin/sh\nE2E=%s\nNODE=%s\n' "$(shq "$E2E")" "$(shq "$NODE")"; cat <<'SH'; } > "$E2E/bin/codex"
printf '%s\n' "$*" >> "$E2E/argv"
if [ "$1" = app-server ]; then
  /bin/cat "$E2E/handoff" > "$E2E/handoff-seen"
  printf '%s\n' "$PPID" > "$E2E/brokerpid"
  /bin/ps -ww -o command= -p "$PPID" > "$E2E/brokercmd"
  /bin/ps -A -ww -o command= | P="task --prompt-file $E2E/prompt" /usr/bin/awk 'index($0, ENVIRON["P"])' > "$E2E/companioncmd"
  exec "$NODE" "$E2E/app-server.mjs"
fi
[ "$1" = exec ] && exit 1
echo "codex-cli 0.0.0-stub"
SH
  chmod +x "$E2E/bin/codex"
  # Same env as the runner: a clean child, the hand-off named by plain assignment AFTER
  # sourcing (the lib resets it at source time). No retries: one dispatch, one reap.
  # A runner-owned prompt file under $E2E (as the litmus runner names one) puts the
  # companion's --prompt-file in its argv, so the leftover sweep below can see the
  # companion without matching a concurrent real review. Not TMPDIR: macOS
  # `mktemp -t` prefers _CS_DARWIN_USER_TEMP_DIR and ignores it.
  : > "$E2E/prompt"
  # shellcheck disable=SC2016 # expanded by the child
  e2e() { env -i HOME="$HOME" PATH="$E2E/bin:$PATH" LITMUS_CODEX_RETRIES=0 bash -c 'cd "$1" || exit 9
    source "$2" >/dev/null 2>&1; _BD_BROKER_HANDOFF="$3"; _BD_CODEX_PROMPT_FILE="$4"; shift 4; "$@"' _ "$R" "$LIB" "$E2E/handoff" "$E2E/prompt" "$@"; }
  disp="$(e2e _review_dispatch_path "$E2E/bin/codex" codex)" || disp=
  # shellcheck disable=SC2016 # expanded by the child
  first="$(e2e bash -c 'PATH="$1" command -v codex' _ "$disp")" || first=
  if [[ "$first" != "$E2E/bin/codex" ]]; then
    bad "(e) the dispatch PATH does not reach the stub codex first ('$first') — not dispatching"
  else
    rc=0
    e2e _execute_codex "review this" 60 > "$E2E/out" 2> "$E2E/err" || rc=$?
    bpid="$(cat "$E2E/brokerpid" 2>/dev/null || true)"
    [[ -n "$bpid" ]] && PIDS_TO_KILL+=("$bpid")
    [[ "$rc" -eq 0 ]] && grep -q 'e2e-903' "$E2E/out" && ok "(e) _execute_codex returned the stub review through the companion" \
      || bad "(e) _execute_codex rc=$rc, out: $(head -c 300 "$E2E/out"), err: $(tail -c 600 "$E2E/err")"
    grep -qE '^app-server( |$)' "$E2E/argv" 2>/dev/null && ! grep -q '^exec' "$E2E/argv" && ok "(e) companion arm taken (app-server spawned, no direct exec)" \
      || bad "(e) wrong arm: stub argv was: $(tr '\n' '|' < "$E2E/argv" 2>/dev/null)"
    grep -qF "$(dirname "$CC")/app-server-broker.mjs serve" "$E2E/brokercmd" 2>/dev/null && ok "(e) the app-server ran under the trusted companion's broker" \
      || bad "(e) app-server parent was not the broker: $(cat "$E2E/brokercmd" 2>/dev/null)"
    [[ -s "$E2E/companioncmd" ]] && ok "(e) the companion's argv names \$E2E, so the leftover sweep can see it" \
      || bad "(e) companion not found by its \$E2E prompt file — the leftover sweep would be blind to it"
    hs="$(cat "$E2E/handoff-seen" 2>/dev/null || true)"
    [[ "$(wc -l <<<"$hs" | tr -d ' ')" -eq 4 && "$(sed -n 1p <<<"$hs")" == "$NODE" && "$(sed -n 2p <<<"$hs")" == "$CC" \
        && -n "$disp" && "$(sed -n 3p <<<"$hs")" == "$disp" && "$(sed -n 4p <<<"$hs")" == absent ]] \
      && ok "(e) hand-off held the reap inputs while the review ran" || bad "(e) hand-off during dispatch: $(tr '\n' '|' < "$E2E/handoff-seen" 2>/dev/null)"
    # The case pre-creates the empty hand-off, so emptiness only proves a withdrawal
    # once the dispatch was seen writing it.
    if [[ ! -s "$E2E/handoff-seen" ]]; then
      bad "(e) hand-off never observed populated during dispatch — withdrawal unproven"
    elif [[ -f "$E2E/handoff" && ! -s "$E2E/handoff" ]]; then
      ok "(e) hand-off withdrawn after the reap"
    else
      bad "(e) hand-off not withdrawn: $(cat "$E2E/handoff" 2>/dev/null)"
    fi
    [[ -n "$bpid" ]] && wait_dead "$bpid" && ok "(e) the broker the review started is stopped" || bad "(e) broker ${bpid:-?} left running"
    reg_e2e="$(regfile "$R" "$(dirname "$CC")" 2>/dev/null || true)"
    [[ -n "$reg_e2e" && ! -e "$reg_e2e" ]] && ok "(e) its broker.json is gone" \
      || bad "(e) broker.json not gone or unresolvable: ${reg_e2e:-<no path resolved>}"
    left=1
    for _ in $(seq 1 50); do ps -A -ww -o pid=,command= > "$E2E/ps"; grep -qF -e "$R" -e "$E2E" "$E2E/ps" || { left=0; break; }; sleep 0.1; done
    [[ "$left" -eq 0 ]] && ok "(e) no process of the review is left running" || bad "(e) left running: $(grep -F -e "$R" -e "$E2E" "$E2E/ps")"
  fi
fi

# (f) the litmus runner is SIGKILLed after its review started a broker. The watchdog
# kills the review subtree, which never reaches the detached broker; it must run the
# reap from the hand-off _execute_codex wrote. $1 = "handed" (inputs present),
# "withdrawn" (emptied, as _execute_codex does after its own reap: must stay inert) or
# "stalled" (a reap that never returns: the watchdog must still collapse the subtree).
RUNNER="$ROOT/skills/litmus/scripts/run-review-loop.sh"
# Up to 25 s for every named path to be gone; the assertions after it decide.
files_gone() {
  local p
  for _ in $(seq 1 250); do
    for p in "$@"; do [[ -n "$p" && -e "$p" ]] && break; p=""; done
    [[ -z "$p" ]] && return 0
    sleep 0.1
  done
  return 0
}
WATCH_KILL() {
  local mode="$1" d
  new_repo
  d="$(mktemp -d "$WORK/watch.XXXXXX")"
  sed -n '/^_orphan_watch_start()/,/^}/p' "$RUNNER" > "$d/funcs.sh"
  grep -q '_orphan_watch_start' "$d/funcs.sh" || return 9
  cat > "$d/parent.sh" <<'P'
# $1 lib  $2 funcs  $3 node  $4 companion  $5 review PATH  $6 mode  $7 out-dir
source "$1" >/dev/null 2>&1
source "$2"
hold() { exec /usr/bin/perl -e 'sleep 300' "$1"; }   # as in the test: a marked wait
hand="$7/handoff"; brk="$7/broker-handoff"; prm="$7/prompt"
: > "$hand"; : > "$brk"; printf 'staged review prompt\n' > "$prm"
if [ "$6" = stalled ]; then
  # Defined before the watchdog forks, so the watchdog's reap is the one that hangs: in
  # the operator-home lookup, before the helper can arm its alarm, with a subprocess.
  stallpid="$7/stallpid"
  _trusted_operator_home() { hold "$stallpid" & printf '%s\n' "$!" > "$stallpid"; hold "$stallpid"; }
  _orphan_watch_start "$hand" "" "$brk" "$prm" || exit 8
  printf '%s\n' "$3" "$4" "$5" absent > "$brk"
else
  _orphan_watch_start "$hand" "" "$brk" "$prm" || exit 8
  pre="$(_bd_codex_broker "$3" "$4" "$5" snapshot)" || exit 7
  printf '%s\n' "$3" "$4" "$5" "$pre" > "$brk"
fi
if [ "$6" = stalled ]; then
  hold "$7" &
  printf '%s\n' "$!" > "$7/childpid"
  printf '%s\n' "$!" > "$hand"
elif [ "$6" = handed ]; then
  # The review: a companion that starts a broker and keeps running, so at the moment the
  # runner dies the detached broker is still ITS child — inside the subtree the watchdog
  # freezes and kills by ppid. The reap has to reach it first, or its files are left.
  _bd_codex_broker_env "$5" "$3" "$4" linger > "$7/brokerpid" &
  printf '%s\n' "$!" > "$7/childpid"
  printf '%s\n' "$!" > "$hand"
  for _ in $(seq 1 100); do [ -s "$7/brokerpid" ] && break; sleep 0.05; done
  ps -ww -o command= -p "$(cat "$7/brokerpid")" | sed -n 's/.*--pid-file \(.*\)\/broker\.pid$/\1/p' > "$7/sessiondir"
elif [ "$6" = exited ]; then
  # The review child has already EXITED (so the watchdog's latch no longer holds, or its
  # STOP fails) but left the hand-off populated — its own reap did not complete — and the
  # runner is killed before _orphan_watch_stop. The broker's companion has exited too
  # (broker reparented). The watchdog must still run the reap: its licence is the broker's
  # identity proof, not ownership of a subtree that is already gone.
  sleep 0.1 &
  printf '%s\n' "$!" > "$7/childpid"
  printf '%s\n' "$!" > "$hand"
  _bd_codex_broker_env "$5" "$3" "$4" > "$7/brokerpid"
  ps -ww -o command= -p "$(cat "$7/brokerpid")" | sed -n 's/.*--pid-file \(.*\)\/broker\.pid$/\1/p' > "$7/sessiondir"
else
  # The broker's companion has exited (broker reparented, outside the subtree) and the
  # review withdrew the hand-off after its own reap: nothing may touch the broker.
  hold "$7" &
  printf '%s\n' "$!" > "$7/childpid"
  printf '%s\n' "$!" > "$hand"
  _bd_codex_broker_env "$5" "$3" "$4" > "$7/brokerpid"
  : > "$brk"
fi
sleep 0.3
kill -9 $$
P
  (cd "$R" && bash "$d/parent.sh" "$LIB" "$d/funcs.sh" "$NODE" "$STUB/codex-companion.mjs" "$PATH" "$mode" "$d") >/dev/null 2>&1 || true
  W_PID="$(cat "$d/brokerpid" 2>/dev/null || true)"
  W_REG="$(regfile "$R" "$STUB")"
  W_SD="$(cat "$d/sessiondir" 2>/dev/null || true)"
  [[ -n "$W_PID" ]] && PIDS_TO_KILL+=("$W_PID")
  local c; c="$(cat "$d/childpid" 2>/dev/null || true)"
  [[ -n "$c" ]] && PIDS_TO_KILL+=("$c")
  W_CHILD="$c"
  W_DIR="$d"
}
WATCH_KILL handed
if [[ -n "$W_PID" ]] && { for _ in $(seq 1 250); do alive "$W_PID" || break; sleep 0.1; done; ! alive "$W_PID"; }; then
  ok "(f) watchdog stops the broker a SIGKILLed runner's review started"
else
  bad "(f) broker ${W_PID:-?} survived its SIGKILLed runner"
fi
# The reap removes the registration and session dir only after the broker is gone, so on a
# busy machine they can outlive it for a moment (#1504): wait for them as for the broker.
files_gone "$W_REG" "$W_SD"
[[ ! -e "$W_REG" ]] && ok "(f) and its registration is gone" || bad "(f) registration left behind: $W_REG"
[[ -n "$W_SD" && ! -e "$W_SD" ]] && ok "(f) and its session dir is gone (reaped, not merely killed by the subtree sweep)" || bad "(f) session dir left behind: ${W_SD:-?}"
# #930: the runner-owned prompt file dies with the watchdog (its EXIT trap), not with
# the runner, which a SIGKILL never lets run anything.
for _ in $(seq 1 50); do [[ -e "$W_DIR/prompt" ]] || break; sleep 0.1; done
[[ ! -e "$W_DIR/prompt" ]] && ok "(f) and the staged prompt file is gone" || bad "(f) staged prompt file left behind: $W_DIR/prompt"
WATCH_KILL exited
if [[ -n "$W_PID" ]] && { for _ in $(seq 1 250); do alive "$W_PID" || break; sleep 0.1; done; ! alive "$W_PID"; }; then
  ok "(f) watchdog reaps a populated hand-off even after the review child exited"
else
  bad "(f) broker ${W_PID:-?} leaked: review child gone, hand-off populated, runner SIGKILLed"
fi
files_gone "$W_REG" "$W_SD"
[[ ! -e "$W_REG" ]] && ok "(f) ...and its registration is gone" || bad "(f) registration left behind after child-exited reap: $W_REG"
[[ -n "$W_SD" && ! -e "$W_SD" ]] && ok "(f) ...and its session dir is gone" || bad "(f) session dir left behind after child-exited reap: ${W_SD:-?}"
reap "$R" "$STUB" absent >/dev/null 2>&1 || true   # cleanup through the same path
WATCH_KILL withdrawn
sleep 8
alive "$W_PID" && ok "(f) an emptied hand-off (reap already done) is inert" || bad "(f) watchdog acted on a withdrawn hand-off"
[[ -f "$W_REG" ]] && ok "(f) ...and leaves the registration alone" || bad "(f) withdrawn hand-off still removed the registration"
reap "$R" "$STUB" absent >/dev/null 2>&1 || true   # cleanup through the same path
WATCH_KILL stalled
if [[ -n "$W_CHILD" ]] && { for _ in $(seq 1 500); do alive "$W_CHILD" || break; sleep 0.1; done; ! alive "$W_CHILD"; }; then
  ok "(f) a reap that never returns does not stop the watchdog collapsing the subtree"
else
  bad "(f) review child ${W_CHILD:-?} survived behind a stalled reap"
fi
# Read only now: the watchdog starts the reap after the runner is gone, not before.
W_STALL="$(cat "$W_DIR/stallpid" 2>/dev/null || true)"
[[ -n "$W_STALL" ]] && PIDS_TO_KILL+=("$W_STALL")
if [[ -n "$W_STALL" ]] && wait_dead "$W_STALL"; then
  ok "(f) ...and the stalled reap's own subprocesses are killed at its bound"
else
  bad "(f) stalled reap subprocess ${W_STALL:-?} survived its bound"
fi

# (h) #930: the normal stop path. The (f) fixture's runner ends in `kill -9`, so
# _orphan_watch_stop never runs there; it must remove the prompt file itself, because a
# watchdog it kills by signal never reaches the EXIT trap above.
STOPD="$(mktemp -d "$WORK/stop.XXXXXX")"
sed -n -e '/^_orphan_watch_start()/,/^}/p' -e '/^_orphan_watch_stop()/,/^}/p' "$RUNNER" > "$STOPD/funcs.sh"
if grep -q '^_orphan_watch_stop()' "$STOPD/funcs.sh"; then
  printf 'staged review prompt\n' > "$STOPD/prompt"
  # shellcheck disable=SC2016 # expanded by the child
  out="$(bash -c 'source "$1"; _BD_CODEX_PROMPT_FILE="$2"; _orphan_watch_stop
    printf "%s|%s" "${_BD_CODEX_PROMPT_FILE-unset}" "$([ -e "$2" ] && echo present || echo gone)"' _ "$STOPD/funcs.sh" "$STOPD/prompt")"
  [[ "$out" == "|gone" ]] && ok "(h) _orphan_watch_stop removes the staged prompt and clears its name" \
    || bad "(h) after _orphan_watch_stop: name|file = $out, want |gone"
else
  bad "(h) could not extract _orphan_watch_stop from $RUNNER"
fi

echo
echo "test-codex-broker-teardown: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
