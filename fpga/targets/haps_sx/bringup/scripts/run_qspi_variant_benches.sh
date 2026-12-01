#!/bin/bash
# run_qspi_variant_benches.sh <sl_ahb_qspi checkout> <variant folder> <work folder>
# 1 December 2026, HAPS-SX build 68 (MBT-69). Runs the benches of SoC-Labs sl_ahb_qspi on the FPGA variant of the
# controller that reclock_qspi.py generates, and the replay of the boot ROM monitor's flash commands.
#
# It copies the checkout's benches and RTL into <work folder>/tree, puts the four variant files over the RTL, and
# wires the two clock enables into the one bench that instantiates the controller directly
# (tb_a1_core.v.fpga.diff, four lines). Nothing is written into the checkout.
#
# Needs: VCS on PATH; ARM_IP_LIBRARY_PATH (Arm CG092 flash cache, used by the 64-test suite); cocotb 1.9.x on PATH
# (64-test suite, monitor replay); COCOTB2_VENV = a Python venv with cocotb 2.0.x (21-test bench);
# verif/VIP/SST26VF064B.v in the checkout (make get_flash_model there).
set -u
[ $# -eq 3 ] || { echo "usage: $0 <sl_ahb_qspi checkout> <variant folder> <work folder>"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
U=$(cd "$1" && pwd) || exit 2
V=$(cd "$2" && pwd) || exit 2
mkdir -p "$3" && W=$(cd "$3" && pwd) || exit 2
H=$W/tree
[ -e "$H" ] && { echo "$H exists already: give an empty work folder"; exit 2; }
[ -n "${ARM_IP_LIBRARY_PATH:-}" ] || { echo "ARM_IP_LIBRARY_PATH is not set"; exit 2; }
[ -f "${COCOTB2_VENV:-/nonexistent}/bin/activate" ] || { echo "COCOTB2_VENV is not a Python venv"; exit 2; }
[ -f "$U/verif/VIP/SST26VF064B.v" ] || { echo "flash model missing: make get_flash_model in $U"; exit 2; }
: "${VERDI_HOME:=/eda/synopsys/2022-23/RHELx86/VERDI_2022.06-SP2}"; export VERDI_HOME
export PYTHONDONTWRITEBYTECODE=1

mkdir -p "$H"
for d in flist flows logical pad_level soctools_flow verif makefile make.cfg; do cp -a "$U/$d" "$H/" || exit 2; done
cp "$V/qspi_controller.sv" "$V/qspi_controller_mux.v" "$V/qspi_clock_div.v" "$H/logical/qspi_controller/logical/" || exit 2
cp "$V/top_ahb_qspi.v" "$H/logical/top_ahb_qspi/logical/" || exit 2
patch -s -d "$H" -p1 < "$HERE/tb_a1_core.v.fpga.diff" || { echo "the bench patch does not apply"; exit 2; }
cp "$HERE/monitor_compat.py" "$H/verif/cocotb/" || exit 2
{
echo "checkout $U at $(git -C "$U" rev-parse --short HEAD 2>/dev/null)"
for f in logical/ahb_qspi_interface/logical/ahb_qspi_interface.sv logical/apb_qspi_regs/logical/apb_qspi_regs.v \
         logical/qspi_controller/logical/qspi_controller.sv logical/qspi_controller/logical/qspi_controller_mux.v \
         logical/qspi_controller/logical/qspi_clock_div.v logical/top_ahb_qspi/logical/top_ahb_qspi.v; do
  echo "$(md5sum < "$H/$f" | cut -c1-32)  $f"
done
} | tee "$W/sources.txt"

echo "== 1. standalone interface bench, 6 cases"
HPIPE_WORK=$W/tb_hpipe bash "$H/verif/hpipe/tb_hpipe/run.sh" "$H" > "$W/tb_hpipe.out" 2>&1
echo "exit $?: $(grep -c ': PASS' "$W/tb_hpipe.out") PASS, $(grep -c ': FAIL' "$W/tb_hpipe.out") FAIL, $(grep 'TB_HPIPE:' "$W/tb_hpipe.out" | tail -1)"

echo "== 2. controller and flash model, 21 tests (cocotb 2.0.x)"
( . "$COCOTB2_VENV/bin/activate" && RTL_DIR=$H bash "$H/verif/hpipe/cocotb_a1/run_a1.sh" "$W/a1" ) > "$W/a1.out" 2>&1
grep -a -o 'TESTS=[0-9]* PASS=[0-9]* FAIL=[0-9]* SKIP=[0-9]*' "$W/a1.out" | tail -1

echo "== 3. full controller with the flash cache, 64 tests (cocotb $(cocotb-config --version))"
( cd "$H" && SOCLABS_AHB_QSPI_DIR=$H SOCLABS_SOCTOOLS_FLOW_DIR=$H/soctools_flow make run_cocotb SIMULATOR=vcs ) > "$W/main.log" 2>&1
grep -a -o 'TESTS=[0-9]* PASS=[0-9]* FAIL=[0-9]* SKIP=[0-9]*' "$W/main.log" | tail -1

for gap in 0 40; do
  echo "== 4. monitor replay, $gap idle cycles between commands"
  ( cd "$H" && MON_GAP=$gap SOCLABS_AHB_QSPI_DIR=$H SOCLABS_SOCTOOLS_FLOW_DIR=$H/soctools_flow make run_cocotb SIMULATOR=vcs MODULE=monitor_compat ) > "$W/monitor_gap$gap.log" 2>&1
  sed 's/\x1b\[[0-9;]*m//g' "$W/monitor_gap$gap.log" | grep -a -o 'MON .*' > "$W/monitor_gap$gap.txt"
  grep -a 'MON RESULT' "$W/monitor_gap$gap.txt"; grep -a -o 'TESTS=[0-9]* PASS=[0-9]* FAIL=[0-9]* SKIP=[0-9]*' "$W/monitor_gap$gap.log" | tail -1
done
echo "== done, logs in $W"
