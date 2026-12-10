#!/bin/bash
# lr_all.sh <tag> <part>..., 8 Dec 2026, haps-dev: Linux reboot through the reset controller (lr_run.py), then the
# console daemon again and an unattended boot from the SD card.
set -u
TAG=$1; shift
echo $$ > ~/sdcon/lr.pid
OUT=~/haps_captures/lr_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/lr_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
ev "== lr_run.py $*"
python3 ~/sdcon/lr_run.py $OUT/parts "$@" > $OUT/lr_run.out 2>&1
tr '\r' '\n' < $OUT/lr_run.out | grep -a -v "checking what is already\|bytes at 8" | tail -n 40 | cut -c1-330 | tee -a $OUT/run.log
ev "== daemon and an unattended boot from the SD card"
cd ~/sdcon
setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "TIMEOUT, no Linux banner"; break; }; sleep 1; done
tr -d '\r' < $CAP/console.log | grep -a "is up after\|type '" | tail -n 2 | cut -c1-120 | tee -a $OUT/run.log
ev "LR-ALL-DONE"; rm -f ~/sdcon/lr.pid
