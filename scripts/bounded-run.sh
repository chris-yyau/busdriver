#!/usr/bin/env bash
# Run a script you wrote to trace, time or load something, so that it cannot hang this machine.
#
# Usage: bounded-run.sh SECONDS [--procs N] -- COMMAND [ARG...]
#
# At the time limit, on an interrupt, and when COMMAND ends, everything still running in its
# process group is killed, background children included. COMMAND can add at most about N
# processes (default 200): the kernel refuses more, so a script that keeps starting itself
# stays small until the limit. The kernel counts all processes of this user, so the cap is
# their number at the start plus N: other programs that start or end meanwhile use or add to the
# same room. It does not bind root.
#
# Not covered: a child that leaves the group (setsid, set -m) outlives the run, still under
# the process cap; memory, disk and CPU have no cap. In a container whose first process does not
# reap, what COMMAND left behind stays as zombies. A pipe on stderr stays open until the end, because
# the message about the time limit goes there. Run heavy load tests on another machine.
#
# Exit: COMMAND's own status (128 + the signal when one killed it), 124 at the time limit,
# 125 when processes could not be counted, capped, started or killed, 126 or 127 when COMMAND
# could not run, 2 for bad usage or when COMMAND is git or gh.
set -euo pipefail
# A descriptor the caller closed would be reused by a pipe below. The test for 2 goes first and
# has no redirection of its own, which would hide a closed one.
{ : >&2; } || exec 2>/dev/null
{ : <&0; } 2>/dev/null || exec </dev/null
{ : >&1; } 2>/dev/null || exec >/dev/null

# COMMAND's PATH may start with wrappers named like the tools used here, so this script's own
# calls use the system PATH. Linux counts threads against the limit, so they are counted there.
# The caller may have blocked or ignored the alarm that bounds them.
sys() {
  PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/perl -MPOSIX=:signal_h -e '
    $SIG{ALRM} = "DEFAULT"; sigprocmask(SIG_UNBLOCK, POSIX::SigSet->new(SIGALRM));
    alarm 10; exec @ARGV or exit 127' "$@"
}
# quit <status> <message>: bounded too, because stderr can be a pipe nobody reads. This shell's own
# note about the stopped printf must not go there.
quit() { exec 3>&2 2>/dev/null; sys printf 'bounded-run: %s\n' "$2" >&3 || true; exit "$1"; }
usage() { quit 2 "usage: bounded-run.sh SECONDS [--procs N] -- COMMAND [ARG...]"; }

[[ "${1:-}" =~ ^[1-9][0-9]{0,5}$ ]] || usage
secs=$1; shift
procs=200
if [ "${1:-}" = --procs ]; then
  [[ "${2:-}" =~ ^[1-9][0-9]{0,4}$ ]] || usage
  procs=$2; shift 2
fi
[ "${1:-}" = -- ] || usage
shift
[ $# -gt 0 ] || usage
# The commit, PR and merge gates read the typed command and would not see these behind this one.
case "${1##*/}" in
  [Gg][Ii][Tt] | [Gg][Hh]) quit 2 "run ${1##*/} directly, so that the gates see it" ;;
esac

count() {
  local uid
  uid=$(sys id -ru) || return 1
  if [ -r /proc/stat ]; then sys ps -L -U "$uid" -o lwp=; else sys ps -U "$uid" -o pid=; fi | sys wc -l
}
running=$(count 2>/dev/null) && [ "$running" -gt 0 ] || quit 125 "cannot count this user's processes"
cap=$((running + procs))
now=$(ulimit -u)
if [ "$now" != unlimited ] && [ "$now" -lt "$cap" ]; then cap=$now; fi

# In its own process group COMMAND cannot read the terminal: it would stop until the limit.
if [ -t 0 ]; then exec </dev/null; fi

# shellcheck disable=SC2016  # perl and the inner bash expand these
exec /usr/bin/perl -MPOSIX=:signal_h,:sys_wait_h -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC,setitimer,ITIMER_REAL,sleep -e '
  my ($secs, @cmd) = @ARGV;
  my $set = POSIX::SigSet->new(SIGINT, SIGTERM, SIGHUP);
  sigprocmask(SIG_BLOCK, $set);
  sigprocmask(SIG_UNBLOCK, POSIX::SigSet->new(SIGALRM));   # the caller may have blocked it
  my $anchor;
  my $cannot = sub {
    my $why = "bounded-run: $_[0]: $!\n";
    $SIG{PIPE} = "IGNORE"; $SIG{ALRM} = sub { POSIX::_exit(125) }; alarm 2;
    if ($anchor) { kill "KILL", $anchor; waitpid($anchor, 0) }
    print STDERR $why; exit 125;
  };
  my $shut = sub { opendir my $d, "/dev/fd"; my @fd = grep { /^\d+$/ && $_ > 2 } readdir $d; closedir $d; POSIX::close($_) for @fd };
  my $now = sub { clock_gettime(CLOCK_MONOTONIC) };
  my $end = $now->() + $secs;
  my $sup = $$;
  $SIG{CHLD} = "DEFAULT";   # an inherited "ignore" would reap both children
  # The anchor leads the group. It is reaped last, so the group number stays ours until then. When the
  # supervisor is killed, or stopped with Ctrl-Z, nothing else enforces the limit, so the anchor ends
  # the group: within a second, or 10 s after the limit.
  $anchor = fork; defined $anchor or $cannot->("fork");
  if (!$anchor) {
    open $_, "+<", "/dev/null" for *STDIN, *STDOUT, *STDERR;
    $shut->();
    sleep 0.5 while getppid() == $sup && $now->() <= $end + 10;
    kill "KILL", -getpgrp() if getpgrp() == $$;
    POSIX::_exit(125);
  }
  setpgrp($anchor, $anchor) or $cannot->("setpgrp");
  my $c = fork; defined $c or $cannot->("fork");
  if (!$c) {
    setpgrp(0, $anchor) or POSIX::_exit(125);
    sigprocmask(SIG_UNBLOCK, $set);
    exec { $cmd[0] } @cmd;
    POSIX::_exit(127);
  }
  setpgrp($c, $anchor);   # the same again, whichever runs first; it may fail when the child was first
  # A pipe must close when COMMAND closes it. Stderr stays, for the message below.
  open STDIN, "<", "/dev/null"; open STDOUT, ">", "/dev/null"; $shut->();
  my ($rc, $late);
  # The first reason to stop decides the status. The die ends waitpid, which perl would restart.
  my $stop = sub { my $s = shift; sub { return if defined $rc; $rc = $s; die "stop\n" } };
  eval {
    $SIG{INT} = $stop->(130); $SIG{TERM} = $stop->(143); $SIG{HUP} = $stop->(129);
    $SIG{ALRM} = sub { return if defined $rc; $late = 1; $rc = 124; die "stop\n" };
    sigprocmask(SIG_UNBLOCK, $set);
    my $left = $end - $now->();
    setitimer(ITIMER_REAL, $left > 0.001 ? $left : 0.001);
    $SIG{ALRM}->() if $now->() >= $end;   # this process may have been stopped since $left
    my $got = waitpid($c, 0);
    if ($now->() >= $end) { $late = 1 unless defined $rc; $rc //= 124 }
    $rc //= $got != $c ? 125 : $? & 127 ? 128 + ($? & 127) : $? >> 8;
  };
  setitimer(ITIMER_REAL, 0);   # before the handler below, which must not run for the time limit
  my $alive = waitpid($c, WNOHANG) == 0;   # COMMAND itself may have left the group
  my $kill = sub { kill "KILL", -$anchor, $alive ? $c : () };
  $kill->();
  # Report after the cleanup: writing to a closed or full stderr must not stop the cleanup.
  $SIG{PIPE} = "IGNORE";
  my ($gone, $status) = (0, 125);   # 125 until the group is gone and both children are reaped
  $SIG{ALRM} = sub { waitpid($_, WNOHANG) for $c, $anchor; POSIX::_exit($status) }; alarm 8;   # whatever blocks below
  my $until = $now->() + 5;
  until ($gone || $now->() > $until) {
    $kill->(); sleep 0.02;
    # Zombies are dead already. A ps that fails or hangs (killed after 2 s) proves nothing, so go round again.
    my @ps = `PATH=/usr/bin:/bin /usr/bin/perl -e "alarm 2; exec \@ARGV" ps -axo pgid=,stat=`;
    $gone = 1 if !$? && @ps && !grep { /^\s*$anchor\s+[^Z\s]/ } @ps;
  }
  waitpid($_, 0) for $c, $anchor;
  $status = $rc if $gone;
  alarm 2;
  print STDERR "bounded-run: stopped at the $secs s limit\n" if $late;
  print STDERR "bounded-run: processes of group $anchor are still there\n" unless $gone;
  exit $status;
' "$secs" /bin/bash -p -c 'ulimit -u "$1" || exit 125; shift; exec -- "$@"' bounded-run "$cap" "$@"