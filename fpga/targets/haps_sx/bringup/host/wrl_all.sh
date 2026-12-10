#!/bin/bash
# wrl_all.sh <tag> <image in ~/wrl> [total timeout s], 8 Dec 2026, haps-dev: warm reset under load on build 69.
# Stops the console daemon, runs wrl_run.py, then puts the SD loader back, starts the daemon and boots Linux.
set -u
. ~/sdcon/loader.env || exit 1   # LOADER, LOADER_MD5, LOADER_NAME: the SD loader to put back (10 Dec 2026; was fixed in this script)
TAG=${1:-wrl}; IMG=$2; TMO=${3:-1800}
echo $$ > ~/sdcon/wrl.pid
OUT=~/haps_captures/wrl_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/wrl_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
[ "$(md5sum < $LOADER | cut -c1-8)" = $LOADER_MD5 ] || { ev "WRL-ABORT restore image md5 mismatch"; rm -f ~/sdcon/wrl.pid; exit 1; }
ev "== $IMG ($(md5sum < ~/wrl/$IMG | cut -c1-8)), total timeout $TMO s"
python3 ~/sdcon/wrl_run.py $OUT ~/wrl/$IMG $TMO > $OUT/wrl_run.out 2>&1
grep -a -v "^\(sending\|  block\|erased\|image \)" $OUT/wrl_run.out | tail -n 40 | cut -c1-200 | tee -a $OUT/run.log
ev "== restore: $LOADER_NAME into the flash, daemon, unattended boot"
( cd $(dirname $LOADER) && python3 ~/script/haps_qspi.py program $(basename $LOADER) ) > $OUT/prog_restore.out 2>&1
grep -q "verify via XIP window: OK" $OUT/prog_restore.out && ev "$LOADER_NAME programmed and verified" || ev "WARNING: $LOADER_NAME NOT verified"
cd ~/sdcon
setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "restore: Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "restore: TIMEOUT, no Linux banner"; break; }; sleep 1; done
ev "WRL-ALL-DONE"; rm -f ~/sdcon/wrl.pid
