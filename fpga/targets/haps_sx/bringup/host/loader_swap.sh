#!/bin/bash
# loader_swap.sh <tag> <loader image>..., 8 Dec 2026, haps-dev: for each loader image in turn: program it into the
# flash, start the console daemon, reset the board and report which kernel set the loader used and which Linux came up.
# The last image stays in the flash with Linux running.
set -u
TAG=$1; shift
echo $$ > ~/sdcon/swap.pid
OUT=~/haps_captures/swap_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/swap_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
stop_daemon() {
  local p; p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
}
for LOADER in "$@"; do
  stop_daemon
  ev "== $(basename $LOADER) ($(md5sum < $LOADER | cut -c1-8))"
  ( cd $(dirname $LOADER) && python3 ~/script/haps_qspi.py program $(basename $LOADER) ) > $OUT/prog_$(basename $LOADER).out 2>&1
  grep -q "verify via XIP window: OK" $OUT/prog_$(basename $LOADER).out && ev "programmed and verified" || ev "WARNING: NOT verified"
  cd ~/sdcon
  setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
  sleep 2
  CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
  while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "TIMEOUT, no Linux banner"; break; }; sleep 1; done
  sleep 2
  tr -d '\r' < $CAP/console.log | grep -a "^sdboot v\|second set\|kernel set\|falling back\|is up after\|^type '" | tail -n 6 | cut -c1-140 | tee -a $OUT/run.log
done
ev "SWAP-ALL-DONE"; rm -f ~/sdcon/swap.pid
