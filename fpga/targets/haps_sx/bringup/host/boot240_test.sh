#!/bin/bash
# boot240_test.sh <tag>, 27 Nov 2026, haps-dev: dumpA3 programmed once (one full-flow run), then booted 240 times.
set -u
. ~/sdcon/loader.env || exit 1   # LOADER, LOADER_MD5, LOADER_NAME: the SD loader to put back (10 Dec 2026; was fixed in this script)
TAG=${1:-run}
echo $$ > ~/sdcon/boot240.pid
OUT=~/haps_captures/boot240_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/boot240_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
Q="python3 $HOME/script/haps_qspi.py"
p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
( cd ~/abort1 && $Q suite --winbond --timeout 200 sdio_dumpA3_flash.bin ) > $OUT/first.out 2>&1
ev "full-flow run ($TAG): $(grep -a -E '^  sdio_dumpA3 +' $OUT/first.out | tr -s ' ')"
t0=$(date +%s)
python3 ~/sdcon/bootloop.py bC ${BOOTS:-240} $OUT/boots > $OUT/bootloop.out 2>&1
ev "boot loop ($TAG): $(tail -1 $OUT/bootloop.out) in $(( $(date +%s) - t0 )) s"
grep -a -E "EXC|FAIL|HANG|NO-" $OUT/bootloop.out | head -12 | cut -c1-160 | tee -a $OUT/run.log
d=$(ls -dt ~/haps_captures/suite_* | head -1); ev "banner: $(tr -d '\r' < $OUT/boots/bC_001.log | grep -a -m1 -o 'build [0-9]*' )"
( cd $(dirname $LOADER) && $Q program $(basename $LOADER) ) > $OUT/prog_restore.out 2>&1
grep -q "verify via XIP window: OK" $OUT/prog_restore.out || ev "WARNING: $LOADER_NAME NOT verified"
cd ~/sdcon && setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null & sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "restore: Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "restore: TIMEOUT, no Linux banner"; break; }; sleep 1; done
ev "BOOT240-DONE $TAG"; rm -f ~/sdcon/boot240.pid
