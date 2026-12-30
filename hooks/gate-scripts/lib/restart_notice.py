"""Print a notice when the machine restarted after a resumed session's last response (#1681).

Reads the SessionStart payload on stdin. Claude Code sends seconds_since_last_response only
for a resumed or forked session, and does not count the "No response requested." record it
adds itself after an interruption. A restart ends every session, so one that goes on after a
restart always comes back through SessionStart. Prints nothing when there is nothing to say.
"""
import json
import re
import subprocess
import sys
import time


def boot_time():
    """Epoch seconds of the last boot, or None."""
    try:
        with open('/proc/stat', encoding='ascii', errors='replace') as f:
            for line in f:
                if line.startswith('btime '):
                    return int(line.split()[1])
        return None
    except FileNotFoundError:   # macOS
        try:
            out = subprocess.run(['/usr/sbin/sysctl', '-n', 'kern.boottime'],
                                 capture_output=True, text=True, timeout=2, check=True).stdout
        except (OSError, subprocess.SubprocessError) as e:
            print(f'restart_notice: no boot time: {e}', file=sys.stderr)
            return None
        m = re.search(r'\bsec = (\d+)', out)
        return int(m.group(1)) if m else None


def notice(since, boot, now):
    if type(since) not in (int, float) or boot is None:   # type(): a bool is an int
        return ''
    last = now - since
    if not 0 <= last < boot:   # also false for NaN and infinity, which json.load accepts
        return ''

    def at(t):
        return time.strftime('%Y-%m-%d %H:%M', time.localtime(t))
    return (f"## The machine restarted (SessionStart)\n"
            f"It restarted at {at(boot)}, after this session's last response at {at(last)}. Before the next step, "
            f"check whether your last command caused it, and what it left behind (background tasks, temporary "
            f"files, unfinished git operations). Put what you find first in your next report.")


if __name__ == '__main__':
    now = time.time()   # first: the payload's age counts from when it was sent
    payload = json.load(sys.stdin)
    text = notice(payload.get('seconds_since_last_response'), boot_time(), now)
    if text:
        print(text)
