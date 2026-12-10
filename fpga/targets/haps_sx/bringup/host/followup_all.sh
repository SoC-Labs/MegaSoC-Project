#!/bin/bash
# followup_all.sh, 10 Dec 2026, haps-dev, build 69. Control runs of the bench scripts that now take the SD loader from
# ~/sdcon/loader.env, and the board test of the corrected uart_tests (software reset part in two passes).
#   0  the Linux run that is up: uptime and reset cause, before anything is touched
#   1  control: the OLD one_flash.sh with the OLD uart_tests image. Known answers: the test restarts without end
#      (8 Dec: 20 starts in 60 s), and the board ends on sdboot v3 with the old kernel
#   2  the NEW one_flash.sh with the corrected uart_tests, three times. Expected: PASS in two passes, and the board
#      ends on the loader of loader.env (sdboot v4, kernel set 2)
#   3  the NEW one_flash.sh with the corrected uart_tests built with -DSKIP_SWRESET_TEST (the regression image)
#   4  rc_all.sh            known answer 8 Dec: 7 monitor parts and 3 test programs pass
#   5  sdput_all.sh check   known answer 8 Dec: dry run PASS
#   6  wrl_all.sh, 250 resets   known answer 8 Dec: 250 resets, 0 hangs, 0 errors
#   7  b69_test.sh (calls rate_test.sh and boot240_test.sh)   known answers 8 Dec
#   8  lr_all.sh S3: three Linux reboots through the reset controller on what the scripts left in the flash
# After every step: which loader and which kernel the board came up with.
set -u
echo $$ > ~/sdcon/followup.pid
OUT=~/haps_captures/followup_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/followup_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
state() {   # $1 = label
  local CAP; sleep 4; CAP=$(cat ~/sdcon/current)
  ev "[$1] the board came up with ($CAP):"
  tr -d '\r' < $CAP/console.log | grep -a "^sdboot v\|second set\|kernel set\|falling back\|is up after\|^type '" | tail -n 6 | cut -c1-150 | sed 's/^/      /' | tee -a $OUT/run.log
}
uart_lines() {   # $1 = log of one uart_tests run
  ev "    monitor banners $(tr -d '\r' < $1 | grep -a -c '^\[mon\] build'), 'MegaSoC CMSDK UART Integration test' lines $(tr -d '\r' < $1 | grep -a -c 'MegaSoC CMSDK UART Integration test'), end markers $(grep -a -c $'\x04' $1)"
  tr -d '\r' < $1 | grep -a "^Test:\|ERROR\|Error\|WARNING\|UART0 at entry\|cause\|mark\|reset values\|Total integration\|TEST PASSED\|TEST FAILED" | cut -c1-150 | sed 's/^/      /' | tail -n 24 | tee -a $OUT/run.log
}
ev "== 0. the Linux run before the tests"
CAP0=$(cat ~/sdcon/current); echo "cat /proc/uptime; devmem 0x4000B004 32" >> ~/sdcon/input; sleep 5
tr -d '\r' < $CAP0/console.log | tail -n 4 | cut -c1-120 | sed 's/^/      /' | tee -a $OUT/run.log

ev "== 1. control: old one_flash.sh, old uart_tests image (md5 $(md5sum < ~/b69fw/uart_tests_hw_swreset_flash.bin | cut -c1-8))"
bash ~/sdcon/one_flash.sh.pre_loader_env uart_tests_hw_swreset_flash.bin 60 fu_ctl > $OUT/step1.out 2>&1
D=$(cat ~/sdcon/one_dir); grep -a "uart_tests\|banners\|programmed\|WARNING\|restore" $D/run.log | cut -c1-200 | sed 's/^/      /' | tee -a $OUT/run.log
uart_lines $D/uart_tests_hw_swreset.log | tail -n 6
state "after step 1"

for k in 1 2 3; do
  ev "== 2.$k new one_flash.sh, corrected uart_tests (md5 $(md5sum < ~/b69fw/uart_tests_swreset_fix_flash.bin | cut -c1-8))"
  ~/sdcon/one_flash.sh uart_tests_swreset_fix_flash.bin 60 fu_fix$k > $OUT/step2_$k.out 2>&1
  D=$(cat ~/sdcon/one_dir); grep -a "uart_tests\|programmed\|WARNING\|restore" $D/run.log | cut -c1-200 | sed 's/^/      /' | tee -a $OUT/run.log
  uart_lines $D/uart_tests_swreset_fix.log
  state "after step 2.$k"
done

ev "== 3. new one_flash.sh, corrected uart_tests with -DSKIP_SWRESET_TEST (md5 $(md5sum < ~/b69fw/uart_tests_fix_skipswreset_flash.bin | cut -c1-8))"
~/sdcon/one_flash.sh uart_tests_fix_skipswreset_flash.bin 60 fu_skip > $OUT/step3.out 2>&1
D=$(cat ~/sdcon/one_dir); grep -a "uart_tests\|programmed\|WARNING\|restore" $D/run.log | cut -c1-200 | sed 's/^/      /' | tee -a $OUT/run.log
uart_lines $D/uart_tests_fix_skipswreset.log
state "after step 3"

ev "== 4. rc_all.sh"
~/sdcon/rc_all.sh fu > $OUT/step4.out 2>&1
grep -a -E "^M[0-9] (PASS|FAIL)|RC SUMMARY|_flash.bin:|programmed|WARNING|restore|RC-" $(cat ~/sdcon/rc_dir)/run.log | cut -c1-170 | sed 's/^/      /' | tee -a $OUT/run.log
state "after step 4"

ev "== 5. sdput_all.sh check"
~/sdcon/sdput_all.sh check > $OUT/step5.out 2>&1
grep -a -i "result\|PASS\|FAIL\|STOP\|programmed\|WARNING\|SDPUT-" $(cat ~/sdcon/sdput_dir)/run.log | cut -c1-170 | sed 's/^/      /' | tail -n 12 | tee -a $OUT/run.log
state "after step 5"

ev "== 6. wrl_all.sh, 250 resets"
~/sdcon/wrl_all.sh fu250 wrl2_full250_flash.bin > $OUT/step6.out 2>&1
grep -a "WRL SUMMARY\|came back\|WRL   errors\|Total warm\|TEST \|programmed\|WARNING\|restore\|WRL-" $(cat ~/sdcon/wrl_dir)/run.log | cut -c1-170 | sed 's/^/      /' | tee -a $OUT/run.log
state "after step 6"

ev "== 7. b69_test.sh (with rate_test.sh and boot240_test.sh)"
~/sdcon/b69_test.sh > $OUT/step7.out 2>&1
grep -a -v "^$" $(cat ~/sdcon/b69_dir)/run.log | cut -c1-260 | sed 's/^/      /' | tee -a $OUT/run.log
grep -a "RATE-\|aborted\|WARNING" $(ls -dt ~/haps_captures/rate_b69_* | head -1)/run.log | cut -c1-200 | sed 's/^/      /' | tail -n 6 | tee -a $OUT/run.log
grep -a -v "^$" $(cat ~/sdcon/b69_more_dir)/run.log | cut -c1-260 | sed 's/^/      /' | tee -a $OUT/run.log
state "after step 7"

ev "== 8. lr_all.sh S3: Linux reboot through the reset controller"
~/sdcon/lr_all.sh fu S3 > $OUT/step8.out 2>&1
grep -a "PASS\|FAIL\|reboot\|cause\|Linux banner\|TIMEOUT\|LR-" $(cat ~/sdcon/lr_dir)/run.log | cut -c1-220 | sed 's/^/      /' | tail -n 14 | tee -a $OUT/run.log
state "at the end"
ev "FOLLOWUP-DONE"; rm -f ~/sdcon/followup.pid
