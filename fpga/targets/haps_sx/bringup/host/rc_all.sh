#!/bin/bash
# rc_all.sh <tag> [control], 8 Dec 2026, haps-dev: reset controller tests of build 69.
#   1. rc_test.py: the reset controller through the boot ROM monitor (cause register, software reset, watchdog reset,
#      DRAM and flash after a warm reset, 20 resets in a row, unattended restart to Linux)
#   2. three test programs of MegaSoC-Tech from the flash. Each resets the SoC and checks the cause after the monitor
#      has started it again: reset_controller_tests, watchdog_tests, sram_warm_reset_retention_tests
#   3. the SD loader back into the flash, console daemon, Linux up
# "control" = the run on a build without the reset controller (build 68): parts 1 and 2 must fail there. It leaves out
# the long parts (20 resets, unattended restart) and runs one test program.
set -u
. ~/sdcon/loader.env || exit 1   # LOADER, LOADER_MD5, LOADER_NAME: the SD loader to put back (10 Dec 2026; was fixed in this script)
TAG=${1:-b69}; MODE=${2:-full}
echo $$ > ~/sdcon/rc.pid
OUT=~/haps_captures/rc_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/rc_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
fin() { ev "$1"; rm -f ~/sdcon/rc.pid; exit ${2:-0}; }
Q="python3 $HOME/script/haps_qspi.py"
keep='^  [a-z_0-9A-Z]+ +(PASS|FAIL|HANG|NO-BOOT|ERROR|PROG-FAIL)'
stop_daemon() {
  local p; p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 0
  touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop
  kill -0 "$p" 2>/dev/null && return 1; return 0
}
[ "$(md5sum < $LOADER | cut -c1-8)" = $LOADER_MD5 ] || fin "RC-ABORT restore image md5 mismatch, nothing touched" 1
stop_daemon || fin "RC-ABORT daemon did not stop" 1
if [ "$MODE" = control ]; then parts="M1 M2 M3 M4 M5"; imgs="reset_controller_tests_flash.bin"
else parts="M1 M2 M3 M4 M5 M7 M6"; imgs="reset_controller_tests_flash.bin watchdog_tests_flash.bin sram_warm_reset_retention_tests_flash.bin"; fi
ev "== 1. reset controller through the monitor ($MODE): $parts"
python3 ~/sdcon/rc_test.py $OUT/mon $parts > $OUT/rc_test.out 2>&1
grep -a -E "^M[0-9] (PASS|FAIL)|RC SUMMARY|NO PROMPT" $OUT/rc_test.out | cut -c1-300 | tee -a $OUT/run.log
ev "== 2. MegaSoC-Tech test programs from the flash"
for i in $imgs; do
  ( cd ~/b69fw && $Q suite --winbond --timeout 90 $i ) > $OUT/one_${i%_flash.bin}.out 2>&1
  ev "$i: $(grep -a -E "$keep" $OUT/one_${i%_flash.bin}.out | tr -s ' ')"
  d=$(ls -dt ~/haps_captures/suite_* | head -1); cp -p $d/${i%_flash.bin}.log $OUT/ 2>/dev/null
  tr -d '\r' < $d/${i%_flash.bin}.log | grep -a -E "Entry RESET_STATUS|STATUS after reboot|PASS:|ERROR|FAIL|Phase-|Total|^\[mon\] build|TEST " | tail -10 | cut -c1-140 | tee -a $OUT/run.log
done
ev "== 3. restore: $LOADER_NAME into the flash, daemon, unattended boot"
( cd $(dirname $LOADER) && $Q program $(basename $LOADER) ) > $OUT/prog_restore.out 2>&1
grep -q "verify via XIP window: OK" $OUT/prog_restore.out && ev "$LOADER_NAME programmed and verified" || ev "WARNING: $LOADER_NAME NOT verified"
cd ~/sdcon
setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "restore: Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev "restore: TIMEOUT, no Linux banner"; break; }; sleep 1; done
tr -d '\r' < $CAP/console.log | grep -a -m1 -o "\[mon\] build [0-9]*" | tee -a $OUT/run.log
fin "RC-ALL-DONE"
