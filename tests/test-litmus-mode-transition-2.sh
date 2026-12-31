#!/usr/bin/env bash
# One part of tests/lib/litmus-mode-transition.sh: the number in this file's name (#1726).
part="${0##*-}"
exec "$BASH" -p "$(dirname "$0")/lib/litmus-mode-transition.sh" "${part%.sh}"
