#!/bin/bash
# b69_test.sh, 8 Dec 2026, haps-dev: board tests of build 69 (build 68 with sl_ahb_qspi 04c798c). The build 68 script
# with new names; the flash cache part now uses the corrected cacheon.py (no monitor i command) and must pass.
# 1 first boot, 2 regression from the flash, 3 DDR4 and SD tests, 4 RAM mode, then rate_test.sh b69 (12 full-flow SD
# test runs + 60 boots), which ends with the SD loader of loader.env in the flash, the daemon logging and Linux up.
# 10 Dec 2026: part 2 runs uart_tests WITH its software reset part (two passes, MegaSoC-Tech 259a525) in place of the
# October image built with -DSKIP_SWRESET_TEST. The other nine images are unchanged. UART_IMG can be set from outside.
set -u
. ~/sdcon/loader.env || exit 1   # LOADER, LOADER_MD5, LOADER_NAME: the SD loader to put back (10 Dec 2026; was fixed in this script)
UART_IMG=${UART_IMG:-$HOME/fw_259a525/uart_tests_flash.bin}; UART_MD5=dd3df8ac   # uart_tests of MegaSoC-Tech 259a525 on the FPGA tree, no build option
echo $$ > ~/sdcon/b69.pid
OUT=~/haps_captures/b69_tests_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT; echo $OUT > ~/sdcon/b69_dir
ev() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT/run.log; }
fin() { ev "$1"; rm -f ~/sdcon/b69.pid; exit ${2:-0}; }
Q="python3 $HOME/script/haps_qspi.py"
keep='^  [a-z_0-9A-Z]+ +(PASS|FAIL|HANG|NO-BOOT|ERROR|PROG-FAIL)'
stop_daemon() {
  local p; p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 0
  touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop
  kill -0 "$p" 2>/dev/null && return 1; return 0
}
[ "$(md5sum < $LOADER | cut -c1-8)" = $LOADER_MD5 ] || fin "B69-ABORT restore image md5 mismatch, nothing touched" 1
[ "$(md5sum < $UART_IMG | cut -c1-8)" = $UART_MD5 ] || fin "B69-ABORT uart_tests image md5 mismatch, nothing touched" 1
CAP=$(cat ~/sdcon/current)
ev "== 1. first boot after programming, as the running daemon saw it ($CAP)"
tr -d '\r' < $CAP/console.log | grep -a -E "^\[mon\] build|is up after" | tail -4 | cut -c1-150 | tee -a $OUT/run.log
stop_daemon || fin "B69-ABORT daemon did not stop" 1
ev "== 2. regression, 10 images from the flash (CPU caches on): the 9 proven images and uart_tests with its reset part"
cd ~/build56; t0=$(date +%s)
$Q suite --winbond dap_tests_flash.bin gic_tests_flash.bin hello_world_flash.bin low_power_tests_flash.bin mem_tests_flash.bin neon_tests_flash.bin peripheral_test_flash.bin pl011_uart_tests_flash.bin timer_tests_flash.bin $UART_IMG > $OUT/suite10.out 2>&1
ev "suite exit=$? in $(( $(date +%s) - t0 )) s for 10 images"; grep -a -E "$keep" $OUT/suite10.out | tr -s ' ' | tr '\n' ';' | tee -a $OUT/run.log; echo | tee -a $OUT/run.log
d=$(ls -dt ~/haps_captures/suite_* | head -1); ev "banner in a suite log: $(tr -d '\r' < $d/hello_world.log | grep -a -m1 '^\[mon\] build' | cut -c1-90)"
u=$d/$(basename $UART_IMG _flash.bin).log
ev "uart_tests log: starts $(tr -d '\r' < $u | grep -a -c 'MegaSoC CMSDK UART Integration test'), monitor banners $(tr -d '\r' < $u | grep -a -c '^\[mon\] build'), second pass lines $(tr -d '\r' < $u | grep -a -c 'second pass after the restart'), end markers $(grep -a -c $'\x04' $u), TEST PASSED $(tr -d '\r' < $u | grep -a -c 'TEST PASSED')"
tr -d '\r' < $u | grep -a "UART0 at entry\|reset values\|the mark is gone\|Total integration\|ERROR" | cut -c1-150 | sed 's/^/      /' | tee -a $OUT/run.log
ev "== 3. DDR4 test, sdio_tests (unpatched image 390d04de and the 25 Nov image), SD write stress"
for i in ~/abort1/ddr4_fpga_tests_flash.bin ~/abort1/sdio_ticks_flash.bin ~/sd1/sdio_v9t_ready_wait_ticks_flash.bin ~/rebase1/sd_mbw_4bit_10mhz_flash.bin; do
  ( cd $(dirname $i) && $Q suite --winbond --timeout 900 $(basename $i) ) > $OUT/one.out 2>&1
  ev "$(basename $i): $(grep -a -E "$keep" $OUT/one.out | tr -s ' ')"
  d=$(ls -dt ~/haps_captures/suite_* | head -1); tr -d '\r' < $d/$(basename $i _flash.bin).log | grep -a -i -E "Total SDIO errors|Total multi-block|DDR4 total errors|Unexpected abort" | tail -2 | cut -c1-150 | tee -a $OUT/run.log
done
ev "== 4. RAM mode from the DDR4 (monitor 'g'): 7 tests + ddr4_fpga_tests"
cd ~/rebase1; t0=$(date +%s)
$Q suite --timeout 200 hello_world_dram.bin mem_tests_dram.bin gic_tests_dram.bin timer_tests_dram.bin neon_tests_dram.bin peripheral_test_dram.bin pl011_uart_tests_dram.bin ddr4_fpga_tests_dram.bin > $OUT/ram8.out 2>&1
ev "suite exit=$? in $(( $(date +%s) - t0 )) s for 8 images"; grep -a -E "$keep" $OUT/ram8.out | tr -s ' ' | tr '\n' ';' | tee -a $OUT/run.log; echo | tee -a $OUT/run.log
ev "B69 part 1 done; handing over to rate_test.sh b69"
rm -f ~/sdcon/b69.pid
~/sdcon/rate_test.sh b69
# ---- after the rate test (which leaves Linux up): 240 more boots, then the flash cache switched on ----
[ "$(md5sum < ~/sdcon/cacheon.py | cut -c1-8)" = 4824731b ] || echo "WARNING: cacheon.py is not the corrected script of 1 Dec" | tee -a $OUT/run.log
OUT2=~/haps_captures/b69_more_$(date +%Y%m%d_%H%M%S); mkdir -p $OUT2; echo $OUT2 > ~/sdcon/b69_more_dir
ev2() { echo "$(date +%H:%M:%S) $*" | tee -a $OUT2/run.log; }
BOOTS=240 ~/sdcon/boot240_test.sh b69 > $OUT2/boot240.out 2>&1
ev2 "boot240: $(grep -a -E 'boot loop|full-flow run' $(cat ~/sdcon/boot240_dir)/run.log | cut -c10- | tr '\n' ' ' | cut -c1-200)"
p=$(cat ~/sdcon/daemon.pid 2>/dev/null)
if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then touch ~/sdcon/stop; for i in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; rm -f ~/sdcon/stop; fi
ev2 "== flash cache ON: hello_world, mem_tests, sdio_ticks (programmed, then 'n 6 0' and 'g'; corrected script)"
python3 ~/sdcon/cacheon.py c $OUT2/cacheon prog ~/rebase1/hello_world_flash.bin ~/rebase1/mem_tests_flash.bin ~/abort1/sdio_ticks_flash.bin > $OUT2/cacheon.out 2>&1
grep -a -E "^c [0-9]+ |SUMMARY" $OUT2/cacheon.out | cut -c1-150 | tee -a $OUT2/run.log
f=$(ls $OUT2/cacheon/c_001_hello_world.log 2>/dev/null); [ -n "$f" ] && tr -d '\r' < $f | grep -a -E "sync exception|TEST|Hello" | tail -3 | cut -c1-150 | tee -a $OUT2/run.log
ev2 "== restore: $LOADER_NAME into the flash, daemon, unattended boot"
( cd $(dirname $LOADER) && python3 ~/script/haps_qspi.py program $(basename $LOADER) ) > $OUT2/prog_restore.out 2>&1
grep -q "verify via XIP window: OK" $OUT2/prog_restore.out || ev2 "WARNING: $LOADER_NAME NOT verified"
cd ~/sdcon
setsid nohup python3 -u sdconsole.py --keepalive 60 > daemon64.out 2>&1 < /dev/null &
sleep 2
CAP=$(cat ~/sdcon/current); sleep 3; touch ~/sdcon/reset; t0=$(date +%s)
while :; do el=$(( $(date +%s) - t0 )); grep -aq "is up after" $CAP/console.log 2>/dev/null && { ev2 "restore: Linux banner $el s after the reset request ($CAP)"; break; }; [ $el -gt 200 ] && { ev2 "restore: TIMEOUT, no Linux banner"; break; }; sleep 1; done
tr -d '\r' < $CAP/console.log | grep -a -m1 -o "\[mon\] build [0-9]*" | tee -a $OUT2/run.log
ev2 "B69-ALL-DONE"
