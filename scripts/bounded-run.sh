#!/usr/bin/env bash
# Run a script you wrote to trace, time or load something, so that it cannot hang this machine.
#
# Usage: bounded-run.sh SECONDS [--procs N] -- COMMAND [ARG...]
#
# At the time limit, on an interrupt, and when COMMAND ends, everything still running in its
# process group is killed, background children included. COMMAND can add at most about N
# processes (default 200): the kernel refuses more, so a script that keeps starting itself
# stays small until the limit. The kernel counts all processes of this user, so the cap is
# their number at the start plus N: other programs that start meanwhile use the same room. It
# does not bind root.
#
# Not covered: a process that leaves the group (setsid, set -m) outlives the run, still under
# the process cap; memory, disk and CPU have no cap. In a container whose first process does not
# reap, killed processes stay as zombies. Run heavy load tests on another machine.
#
# Exit: COMMAND's own status (128 + the signal when one killed it), 124 at the time limit,
# 125 when processes could not be counted, started or killed, 126 or 127 when COMMAND
# could not run, 2 for bad usage or when COMMAND is git or gh.
set -euo pipefail
# A descriptor the caller closed would be reused for the pipe below. The test for 2 goes first and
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
running=$(count) && [ "$running" -gt 0 ] || quit 125 "cannot count this user's processes"
cap=$((running + procs))
now=$(ulimit -u)
if [ "$now" != unlimited ] && [ "$now" -lt "$cap" ]; then cap=$now; fi

# In its own process group COMMAND cannot read the terminal: it would stop until the limit.
if [ -t 0 ]; then exec </dev/null; fi

# shellcheck disable=SC2016  # perl and the inner bash expand these
exec /usr/bin/perl -MPOSIX=:signal_h -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC,setitimer,ITIMER_REAL,sleep -e '
  my ($secs, @cmd) = @ARGV;
  my $set = POSIX::SigSet->new(SIGINT, SIGTERM, SIGHUP);
  sigprocmask(SIG_BLOCK, $set);
  sigprocmask(SIG_UNBLOCK, POSIX::SigSet->new(SIGALRM));   # the caller may have blocked it
  my $cannot = sub {
    my $why = "bounded-run: $_[0]: $!\n";
    $SIG{PIPE} = "IGNORE"; $SIG{ALRM} = sub { POSIX::_exit(125) }; alarm 2;
    print STDERR $why; exit 125;
  };
  pipe(my $r, my $w) or $cannot->("pipe");
  # The anchor leads the group. It is reaped last, so the group number stays ours until then.
  $SIG{CHLD} = "DEFAULT";   # an inherited "ignore" would reap the anchor
  my $sup = $$;
  my $end = clock_gettime(CLOCK_MONOTONIC) + $secs;
  my $anchor = fork; defined $anchor or $cannot->("fork");
  if (!$anchor) {
    close $r;
    my $fail = sub { syswrite $w, pack("i", 125 << 8); POSIX::_exit(125) };
    setpgrp(0, 0) or $fail->();
    my $c = fork; defined $c or $fail->();
    if (!$c) {
      sigprocmask(SIG_UNBLOCK, $set);
      exec { $cmd[0] } @cmd;
      POSIX::_exit(127);
    }
    # When the supervisor is killed, or stopped with Ctrl-Z, nothing else enforces the limit, so the
    # group ends itself: within a second, or 10 s after the limit.
    $SIG{ALRM} = sub { kill "KILL", -$$ if getppid() != $sup || clock_gettime(CLOCK_MONOTONIC) > $end + 10 };
    setitimer(ITIMER_REAL, 0.5, 0.5);
    open STDIN, "<", "/dev/null";   # only COMMAND holds its input open
    $SIG{PIPE} = "IGNORE";          # the supervisor may go before it reads the status
    my $got;
    do { $got = waitpid($c, 0) } while $got == -1 && $!{EINTR};   # the timer above interrupts it
    syswrite $w, pack("i", $got == $c ? $? : 125 << 8);
    sleep 60 while 1;
  }
  setpgrp($anchor, $anchor);   # the same again, whichever runs first; it may fail when the child was first
  close $w;
  open STDIN, "<", "/dev/null";
  my ($rc, $late);
  # The first reason to stop decides the status.
  $SIG{INT} = sub { $rc //= 130 }; $SIG{TERM} = sub { $rc //= 143 }; $SIG{HUP} = sub { $rc //= 129 };
  sigprocmask(SIG_UNBLOCK, $set);
  until (defined $rc) {
    my $left = $end - clock_gettime(CLOCK_MONOTONIC);
    if ($left <= 0) { $rc //= 124; $late = $rc == 124; last }
    vec(my $v = "", fileno($r), 1) = 1;
    # At most 1 s, so a signal that lands just before select is not left waiting.
    next unless select($v, undef, undef, $left < 1 ? $left : 1) > 0;
    my $n = sysread($r, my $b, 4);
    my $st = defined $n && $n == 4 ? unpack("i", $b) : 9;   # no status: the group was killed
    $rc //= $st & 127 ? 128 + ($st & 127) : $st >> 8;
  }
  # Kill first and report after: writing to a closed or full stderr must not stop the cleanup.
  $SIG{PIPE} = "IGNORE";
  my $gone = 0;
  $SIG{ALRM} = sub { POSIX::_exit($gone ? $rc : 125) }; alarm 8;   # whatever blocks below
  my $stop = clock_gettime(CLOCK_MONOTONIC) + 5;
  until ($gone || clock_gettime(CLOCK_MONOTONIC) > $stop) {
    kill "KILL", -$anchor; sleep 0.02;
    # Zombies are dead already. A ps that fails or hangs (killed after 2 s) proves nothing, so go round again.
    my @ps = `PATH=/usr/bin:/bin /usr/bin/perl -e "alarm 2; exec \@ARGV" ps -axo pgid=,stat=`;
    $gone = 1 if !$? && @ps && !grep { /^\s*$anchor\s+[^Z\s]/ } @ps;
  }
  waitpid($anchor, 0) if $gone;
  $rc = 125 unless $gone;
  alarm 2;
  print STDERR "bounded-run: stopped at the $secs s limit\n" if $late;
  print STDERR "bounded-run: processes of group $anchor are still there\n" unless $gone;
  exit $rc;
' "$secs" /bin/bash -p -c 'ulimit -u "$1" || exit 126; shift; exec -- "$@"' bounded-run "$cap" "$@"
