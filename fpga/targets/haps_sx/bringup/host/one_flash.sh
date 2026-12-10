#!/bin/bash
# one_flash.sh <image in ~/b69fw> <timeout s> <tag>, 8 Dec 2026, haps-dev: one flash image through the suite, then the
# SD loader back into the flash, console daemon, Linux up.
set -u
. ~/sdcon/loader.env || exit 1   # LOADER, LOADER_MD5, LOADER_NAME: the SD loader to put back (10 Dec 2026; was fixed in this script)
IMG=$1; TMO=${2:-60}; TAG=${3:-one}
echo $$ > ~/sdcon/one.pid
OUT=~/haps_captures/one_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/one_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
Q="python3 $HOME/script/haps_qspi.py"
keep='^  [a-z_0-9A-Z]+ +(PASS|FAIL|HANG|NO-BOOT|ERROR|PROG-FAIL)'
p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
( cd ~/b69fw && $Q suite --winbond --timeout $TMO $IMG ) > $OUT/suite.out 2>&1
ev "$IMG: $(grep -a -E "$keep" $OUT/suite.out | tr -s ' ')"
d=$(ls -dt ~/haps_captures/suite_* | head -1); cp -p $d/*.log $OUT/ 2>/dev/null
ev "banners in the log: $(tr -d '\r' < $d/${IMG%_flash.bin}.log | grep -a -c 'SoCLabs MegaSoC\*\*\*'), lines 'UART programmed': $(tr -d '\r' < $d/${IMG%_flash.bin}.log | grep -a -c 'UART programmed'), end marker: $(grep -a -c $'\x04' $d/${IMG%_flash.bin}.log)"
( cd $(dirname $LOADER) && $Q program $(basename $LOADER) ) > $OUT/prog_restore.out 2>&1
grep -q "verify via XIP window: OK" $OUT/prog_restore.out && ev "$LOADER_NAME programmed and verified" || ev "WARNING: $LOADER_NAME NOT verified"
cd ~/sdcon
setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "restore: Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "restore: TIMEOUT, no Linux banner"; break; }; sleep 1; done
ev "ONE-DONE"; rm -f ~/sdcon/one.pid
