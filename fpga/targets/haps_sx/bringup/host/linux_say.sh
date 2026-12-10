#!/bin/bash
# linux_say.sh "<cmd>" ["<cmd>" ...] - type each command into the running Linux console through the daemon's
# input file and print everything the board sent back. Read-only use of the board (no reset, no flash access).
# Without arguments the commands are read from standard input, one per line.
if [ $# -eq 0 ]; then mapfile -t cmds; set -- "${cmds[@]}"; fi
d=$(cat ~/sdcon/current)
log=$d/console.log
off=$(stat -c %s "$log")
quiet() {            # wait until the log stops growing (2 s without a new byte), at most $1 s
  local last=-1 n=0 s
  while [ $n -lt "${1:-30}" ]; do
    s=$(stat -c %s "$log"); [ "$s" = "$last" ] && return; last=$s; sleep 2; n=$((n+2))
  done
}
for c in "$@"; do printf '%s\n' "$c" >> ~/sdcon/input; sleep 1; quiet 30; done
echo "capture=$d offset=$off end=$(stat -c %s "$log")"
tail -c +$((off+1)) "$log"
