#!/bin/bash
# run.sh <megasoc_tech checkout> <FPGA megasoc_tech_wrapper.sv> <work folder>    (Vivado xsim)
# Cuts the reset glue out of the wrapper and simulates it with the upstream megasoc_reset_ctrl.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); T=$(cd "$1" && pwd); WSV=$2; mkdir -p "$3"; W=$(cd "$3" && pwd)
XB=${XILINX_BIN:-/apps/Xilinx/Vivado/2024.1/bin}
python3 - "$WSV" "$W/glue_from_wrapper.svh" <<'PY' || exit 2
import sys
s=open(sys.argv[1]).read()
L=s.index('module megasoc_tech_wrapper(', s.index('module megasoc_tech_wrapper(')+10)
a=s.index('wire SYS_HRESETn;\n', L)
e='assign CPU_L2_RESETn    = CPU_L2_RESETn_pc    & SYS_RESETn_int;\n'
b=s.index(e, a)+len(e)
open(sys.argv[2],'w').write('// extracted verbatim from megasoc_tech_wrapper.sv (live module)\n'+s[a:b])
PY
cd "$W" && $XB/xvlog -sv -i "$W" "$T/logical/reset_controller/megasoc_reset_ctrl.sv" "$HERE/tb_reset_glue.sv" > xvlog.out 2>&1 || { tail -20 xvlog.out; exit 1; }
$XB/xelab -timescale 1ns/1ps tb_reset_glue -s tb_reset_glue_sim > xelab.out 2>&1 || { tail -20 xelab.out; exit 1; }
$XB/xsim tb_reset_glue_sim -R > xsim.out 2>&1; grep -v "^#\|^$\|^Vivado Simulator\|^Time resolution\|^run -all\|^exit\|^INFO: \[Common" xsim.out
