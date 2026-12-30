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
# the process cap; memory, disk and CPU have no cap. Run heavy load tests on another machine.
#
# Exit: COMMAND's own status (128 + the signal when one killed it), 124 at the time limit,
# 125 when processes could not be counted or killed, 126 or 127 when COMMAND could not run, 2 for bad usage.
set -euo pipefail
usage() { echo "usage: bounded-run.sh SECONDS [--procs N] -- COMMAND [ARG...]" >&2; exit 2; }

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

# COMMAND's PATH may start with wrappers named like the tools used here, so this script's own
# calls use the system PATH. Linux counts threads against the limit, so they are counted there.
sys() { PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/perl -e 'alarm 10; exec @ARGV or exit 127' "$@"; }
list=(ps -U "$(sys id -ru)" -o pid=)
if [ -r /proc/stat ]; then list=(ps -L -U "$(sys id -ru)" -o lwp=); fi
running=$(sys "${list[@]}" | sys wc -l) && [ "$running" -gt 0 ] || { echo "bounded-run: cannot count this user's processes" >&2; exit 125; }
cap=$((running + procs))
now=$(ulimit -u)
if [ "$now" != unlimited ] && [ "$now" -lt "$cap" ]; then cap=$now; fi

# In its own process group COMMAND cannot read the terminal: it would stop until the limit.
if [ -t 0 ]; then exec </dev/null; fi

# shellcheck disable=SC2016  # perl and the inner bash expand these
exec /usr/bin/perl -MPOSIX=:signal_h,:sys_wait_h -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC,sleep -e '
  my ($secs, @cmd) = @ARGV;
  my $set = POSIX::SigSet->new(SIGINT, SIGTERM, SIGHUP);
  sigprocmask(SIG_BLOCK, $set);
  pipe(my $r, my $w) or die "bounded-run: pipe: $!\n";
  # The anchor leads the group. It is never reaped here, so the group number stays ours until exit.
  my $sup = $$;
  my $anchor = fork; defined $anchor or die "bounded-run: fork: $!\n";
  if (!$anchor) {
    close $r;
    my $fail = sub { syswrite $w, pack("i", 126 << 8); POSIX::_exit(126) };
    setpgrp(0, 0) or $fail->();
    $SIG{CHLD} = sub { };   # ends the sleep below
    my $c = fork; defined $c or $fail->();
    if (!$c) {
      sigprocmask(SIG_UNBLOCK, $set);
      exec { $cmd[0] } @cmd;
      POSIX::_exit(127);
    }
    # When the supervisor is killed, or stopped with Ctrl-Z, nothing else enforces the limit, so the
    # group ends itself: at once, or 10 s after the limit.
    $SIG{ALRM} = sub { kill "KILL", -$$ }; alarm $secs + 10;
    open STDIN, "<", "/dev/null";   # only COMMAND holds its input open
    $SIG{PIPE} = "IGNORE";   # it may go before it reads the status
    my $told = 0;
    while (getppid() == $sup) {
      if (!$told && waitpid($c, WNOHANG) == $c) { syswrite $w, pack("i", $?); $told = 1 }
      sleep 0.2;
    }
    kill "KILL", -$$;
  }
  setpgrp($anchor, $anchor);   # the same again, whichever runs first; it may fail when the child was first
  close $w;
  open STDIN, "<", "/dev/null";
  my ($rc, $late);
  $SIG{INT} = sub { $rc = 130 }; $SIG{TERM} = sub { $rc = 143 }; $SIG{HUP} = sub { $rc = 129 };
  sigprocmask(SIG_UNBLOCK, $set);
  my $end = clock_gettime(CLOCK_MONOTONIC) + $secs;
  until (defined $rc) {
    my $left = $end - clock_gettime(CLOCK_MONOTONIC);
    if ($left <= 0) { $rc = 124; $late = 1; last }
    vec(my $v = "", fileno($r), 1) = 1;
    # At most 1 s, so a signal that lands just before select is not left waiting.
    next unless select($v, undef, undef, $left < 1 ? $left : 1) > 0;
    my $n = sysread($r, my $b, 4);
    my $st = defined $n && $n == 4 ? unpack("i", $b) : 9;   # no status: the group was killed
    $rc = $st & 127 ? 128 + ($st & 127) : $st >> 8 unless defined $rc;
  }
  # Kill first and report after: writing to a closed or full stderr must not stop the cleanup.
  $SIG{PIPE} = "IGNORE"; $SIG{ALRM} = sub { POSIX::_exit($rc) };
  my $gone = 0;
  my $stop = clock_gettime(CLOCK_MONOTONIC) + 5;
  until ($gone || clock_gettime(CLOCK_MONOTONIC) > $stop) {
    kill "KILL", -$anchor; sleep 0.02;
    # Zombies are dead already. A ps that fails or hangs (killed after 2 s) proves nothing, so go round again.
    my @ps = `PATH=/usr/bin:/bin /usr/bin/perl -e "alarm 2; exec \@ARGV" ps -axo pgid=,stat=`;
    $gone = 1 if !$? && @ps && !grep { /^\s*$anchor\s+[^Z\s]/ } @ps;
  }
  $rc = 125 unless $gone;
  alarm 2;
  print STDERR "bounded-run: stopped at the $secs s limit\n" if $late;
  print STDERR "bounded-run: processes of group $anchor are still there\n" unless $gone;
  exit $rc;
' "$secs" /bin/bash -c 'ulimit -u "$1" || exit 126; shift; exec -- "$@"' bounded-run "$cap" "$@"
