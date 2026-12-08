#!/bin/bash
# sdput_all.sh check|write, 8 Dec 2026, haps-dev: sdput_run.py, then a loader back into the flash, the console daemon
# and an unattended boot. After a successful write the loader is sdboot v4 (second kernel set with fallback);
# otherwise sdboot v3, which was in the flash before.
set -u
MODE=$1
echo $$ > ~/sdcon/sdput.pid
OUT=~/haps_captures/sdput_${MODE}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/sdput_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
[ "$(md5sum < ~/build56/sdboot_v3_cache_flash.bin | cut -c1-8)" = 8f875ae6 ] || { ev "SDPUT-ABORT sdboot v3 image md5 mismatch"; exit 1; }
ev "== sdput_run.py $MODE"
python3 ~/sdcon/sdput_run.py $OUT $MODE > $OUT/sdput_run.out 2>&1
tr '\r' '\n' < $OUT/sdput_run.out | grep -a -v "checking what is already\|bytes at 8" | cut -c1-200 | tee -a $OUT/run.log
RES=$(cat $OUT/result.txt 2>/dev/null)
if [ "$MODE" = write ] && [ "$RES" = PASS ]; then LOADER=~/linux_reboot/sdboot_v4_flash.bin; LN="sdboot v4"; else LOADER=~/build56/sdboot_v3_cache_flash.bin; LN="sdboot v3"; fi
ev "== $LN into the flash, daemon, unattended boot"
( cd $(dirname $LOADER) && python3 ~/script/haps_qspi.py program $(basename $LOADER) ) > $OUT/prog_loader.out 2>&1
grep -q "verify via XIP window: OK" $OUT/prog_loader.out && ev "$LN programmed and verified ($(md5sum < $LOADER | cut -c1-8))" || ev "WARNING: $LN NOT verified"
cd ~/sdcon
setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "TIMEOUT, no Linux banner"; break; }; sleep 1; done
sleep 2
tr -d '\r' < $CAP/console.log | grep -a "^sdboot v\|second set\|kernel set\|falling back\|is up after\|^type '" | tail -n 6 | cut -c1-140 | tee -a $OUT/run.log
ev "SDPUT-ALL-DONE"; rm -f ~/sdcon/sdput.pid
