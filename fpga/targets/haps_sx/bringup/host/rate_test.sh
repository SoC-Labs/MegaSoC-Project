#!/bin/bash
# rate_test.sh <tag>, 27 Nov 2026, haps-dev. How often does the SD test abort, and how often does it fail, on the
# bitstream that is loaded? Same script for build 66b (baseline) and build 67 (fix).
#   A. full flow (program, boot): uart, dumpA3, dumpA3, ddr4, dumpA3, dumpA3, three times = 12 SD test runs
#   B. dumpA3 booted ${BOOTS:-60} times without reprogramming
# dumpA3 = the image that aborted on 26 Nov + the diagnostic stub behind the exception vectors (prints only on an abort).
set -u
. ~/sdcon/loader.env || exit 1   # LOADER, LOADER_MD5, LOADER_NAME: the SD loader to put back (10 Dec 2026; was fixed in this script)
TAG=${1:-run}
echo $$ > ~/sdcon/rate.pid
OUT=~/haps_captures/rate_${TAG}_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/rate_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
fin() { ev "$1"; rm -f ~/sdcon/rate.pid; exit ${2:-0}; }
Q="python3 $HOME/script/haps_qspi.py"
stop_daemon() {
  local p; p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 0
  touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop
  kill -0 "$p" 2>/dev/null && return 1; return 0
}
start_daemon_boot() {
  cd ~/sdcon && setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null & sleep 2
  CAP=$(cat ~/sdcon/current); ev "daemon pid $(cat ~/sdcon/daemon.pid) capture $CAP"
  sleep 3; touch ~/sdcon/reset; local t0=$(date +%s) el
  while :; do
    el=$(( $(date +%s) - t0 ))
    grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev "$1: Linux banner $el s after the reset request"; break; }
    [ $el -gt 200 ] && { ev "$1: TIMEOUT, no Linux banner"; break; }
    sleep 1
  done
  tr -d '\r' < $CAP/console.log | grep -a -m1 "^\[mon\] build" | cut -c1-60 | tee -a $OUT/run.log
}
RES=""
one() {   # $1 = label, $2 = image
  ( cd ~/abort1 && $Q suite --winbond --timeout 200 $2 ) > $OUT/$1.out 2>&1
  local d n; d=$(ls -dt ~/haps_captures/suite_* | head -1); n=${2%_flash.bin}
  cp $d/$n.log $OUT/$1.log 2>/dev/null
  RES=$(grep -a -E "^  $n +" $OUT/$1.out | tr -s ' ')
  ev "$1: $RES"
  tr -d '\r' < $OUT/$1.log | grep -a -E "^#DUMP v|^#far|^#code|^#T warm, RAM|^#T cold line, RAM|Unexpected abort|Total SDIO errors" | cut -c1-150 | tee -a $OUT/run.log
}
cd ~/abort1 && md5sum -c images.md5 > $OUT/images_md5.out 2>&1 || fin "RATE-ABORT image md5 mismatch, nothing touched" 1
[ "$(md5sum < $LOADER | cut -c1-8)" = $LOADER_MD5 ] || fin "RATE-ABORT $LOADER_NAME restore image md5 mismatch, nothing touched" 1
stop_daemon || fin "RATE-ABORT daemon did not stop" 1
ev "== A. full flow, 12 SD test runs ($TAG)"
runs=0; exc=0; fail=0
for c in 1 2 3; do
  for step in uart sd sd ddr4 sd sd; do
    case $step in
      uart) one a${c}_uart uart_tests_hw_skipswreset_flash.bin;;
      ddr4) one a${c}_ddr4 ddr4_fpga_tests_flash.bin;;
      sd)   runs=$((runs+1)); one a${c}_sd$runs sdio_dumpA3_flash.bin
            case "$RES" in *EXC*) exc=$((exc+1));; *PASS*) ;; *) fail=$((fail+1));; esac;;
    esac
  done
done
ev "A ($TAG): $runs SD test runs, $exc aborted, $fail failed otherwise"
ev "== B. boot loop, ${BOOTS:-60} boots of the image in the flash ($TAG)"
python3 ~/sdcon/bootloop.py bB ${BOOTS:-60} $OUT/boots > $OUT/bootloop.out 2>&1
grep -a -E "EXC|FAIL|HANG|NO-|SUMMARY" $OUT/bootloop.out | cut -c1-200 | tee -a $OUT/run.log
for f in $(grep -a -l "TEST FAILED" $OUT/boots/bB_*.log 2>/dev/null | head -8); do
  ev "failed boot $(basename $f): $(tr -d '\r' < $f | grep -a -E "Total SDIO errors|Unexpected abort|^#far" | tr '\n' ' ' | cut -c1-200)"
  tr -d '\r' < $f | grep -a -m3 -E "^ERROR|^Test[0-9]+.*FAIL|FAILED" | cut -c1-120 | tee -a $OUT/run.log
done
ev "== restore: $LOADER_NAME (md5 $LOADER_MD5) into the flash, daemon, unattended boot"
( cd $(dirname $LOADER) && $Q program $(basename $LOADER) ) > $OUT/prog_restore.out 2>&1
grep -q "verify via XIP window: OK" $OUT/prog_restore.out || ev "WARNING: $LOADER_NAME NOT verified"
start_daemon_boot restore
fin "RATE-DONE $TAG: A $exc of $runs aborted, $fail failed otherwise" 0
