#!/bin/bash
# after_merge_all.sh, 10 Dec 2026, haps-dev, build 69. Control run of the changed b69_test.sh: its regression part now
# runs uart_tests with the software reset part (two passes, MegaSoC-Tech 259a525) in place of the October image built
# with -DSKIP_SWRESET_TEST.
#   0  the Linux run that is up: uptime and reset cause, before anything is touched
#   1  the new image check of b69_test.sh, wrong case: UART_IMG set to the October image. Known answer: the script stops
#      with "nothing touched", the console daemon keeps running and Linux stays up
#   2  b69_test.sh. Known answers: the run of this morning (same board, same images but for uart_tests) and the three
#      runs of the corrected uart_tests of this morning (two starts, one end marker, 0 issues)
#   3  the board at the end: loader, kernel, uptime, reset cause
set -u
echo $$ > ~/sdcon/aftermerge.pid
OUT=~/haps_captures/aftermerge_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/aftermerge_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
linux_state() {   # uptime and reset cause from the Linux shell, through the console daemon
  local CAP; CAP=$(cat ~/sdcon/current); echo "cat /proc/uptime; devmem 0x4000B004 32" >> ~/sdcon/input; sleep 5
  tr -d '\r' < $CAP/console.log | tail -n 4 | cut -c1-120 | sed 's/^/      /' | tee -a $OUT/run.log
}
ev "== 0. the Linux run before the tests ($(cat ~/sdcon/current))"
linux_state

ev "== 1. image check, wrong case: UART_IMG = the October image (md5 $(md5sum < ~/build56/uart_tests_hw_flash.bin | cut -c1-8))"
p0=$(cat ~/sdcon/daemon.pid)
UART_IMG=$HOME/build56/uart_tests_hw_flash.bin ~/sdcon/b69_test.sh > $OUT/step1.out 2>&1; rc=$?
ev "exit code $rc; run.log of that start: $(cut -c1-140 $(cat ~/sdcon/b69_dir)/run.log | tr '\n' ' ')"
kill -0 $p0 2>/dev/null && ev "console daemon $p0 still running" || ev "WARNING: console daemon $p0 is gone"
linux_state

ev "== 2. b69_test.sh, uart image md5 $(md5sum < ~/fw_259a525/uart_tests_flash.bin | cut -c1-8)"
~/sdcon/b69_test.sh > $OUT/step2.out 2>&1
grep -a -v "^$" $(cat ~/sdcon/b69_dir)/run.log | cut -c1-300 | sed 's/^/      /' | tee -a $OUT/run.log
grep -a "RATE-\|aborted\|WARNING" $(ls -dt ~/haps_captures/rate_b69_* | head -1)/run.log | cut -c1-200 | sed 's/^/      /' | tail -n 6 | tee -a $OUT/run.log
grep -a -v "^$" $(cat ~/sdcon/b69_more_dir)/run.log | cut -c1-260 | sed 's/^/      /' | tee -a $OUT/run.log

sleep 4; CAP=$(cat ~/sdcon/current)
ev "== 3. the board at the end ($CAP)"
tr -d '\r' < $CAP/console.log | grep -a "^sdboot v\|second set\|kernel set\|falling back\|is up after\|^type '" | tail -n 6 | cut -c1-150 | sed 's/^/      /' | tee -a $OUT/run.log
linux_state
ev "AFTERMERGE-DONE"; rm -f ~/sdcon/aftermerge.pid
