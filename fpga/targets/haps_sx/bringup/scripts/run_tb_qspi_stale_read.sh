#!/bin/bash
# run_tb_qspi_stale_read.sh <ahb_qspi_interface.sv> [upstream] [work folder]
# Runs tb_qspi_stale_read.sv on one version of the QSPI controller's AHB front end with the Vivado simulator.
# Give "upstream" for a version that has the SOFT_RESET output (sl_ahb_qspi from 2cb3cb5 on).
# The bench reads the flash window one 32-bit word at a time, as the flash cache in bypass does, with idle cycles at
# chosen positions. Every word must read back as its own address. "0 wrong" on every line is a pass.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
DUT=$(readlink -f "$1"); KIND=${2:-fpga}; W=${3:-$PWD/tb_qspi_stale_read_work}
mkdir -p "$W"; cd "$W"
DEF=""; [ "$KIND" = upstream ] && DEF="-d UPSTREAM"
xvlog -sv $DEF "$DUT" "$HERE/tb_qspi_stale_read.sv" > xvlog.log 2>&1 || { tail -20 xvlog.log; exit 2; }
xelab -timescale 1ns/1ps tb_hpipe -s sim > xelab.log 2>&1 || { tail -20 xelab.log; exit 2; }
xsim sim -R > xsim.log 2>&1 || { tail -20 xsim.log; exit 2; }
echo "$(md5sum < "$DUT" | cut -c1-8)  $(basename "$DUT")  ($KIND)"
grep -E '^[A-GR]  ' xsim.log
