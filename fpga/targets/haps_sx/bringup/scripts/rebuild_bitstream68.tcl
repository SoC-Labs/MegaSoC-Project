# Contributed copy, 1 December 2026. Build 68 was made in two runs: the script as first written stopped after the
# synthesis at a guard that compared clock net names per hierarchy level, and rebuild_bitstream68_resume.tcl went on
# from the finished synthesis with the guard corrected. This copy is the first script with the post-synthesis QSPI
# checks of the resume script (the timing-clock guard and the two log checks for the old copies). Those checks ran
# as written here. The script as one piece has not been run.
# Build 68 = build 67 with the upstream QSPI controller in place of the old copy (MBT-69, 30 Nov 2026):
#   1. sl_ahb_qspi 6d3cab5, the commit MegaSoC-Tech pins. ahb_qspi_interface.sv and apb_qspi_regs.v are used unmodified
#      and in place. qspi_controller.sv, qspi_controller_mux.v and top_ahb_qspi.v are the generated FPGA variant
#      (reclock_qspi.py: SCLK is a level, two HCLK enables replace its edges), with the FPGA clock divider. The variant
#      passes the upstream benches like upstream itself: 6 of 6, 21 of 21, 64 of 64, and the monitor replay.
#      The local read fix of build 67 goes with the old copy; upstream has its own (2cb3cb5).
#   2. boot ROM = monitor v6.0 with the banner "build 68" (one word of bootrom.v).
#   Everything else (sdio-controller in place, guards, 62c implementation recipe, reset controller) is the build-67 script.
set P /home/ad1u25/megasoc_project/FPGA_Tasos/haps_top
set OUT $P/bitstreams/build68_qspi_upstream_20261130
set REPO_RTL $P/../../megasoc_tech/logical/sdspi/rtl
set IMP_RTL $P/haps_top.srcs/sources_1/imports/sdspi/rtl
set SWAP {afifo sdaxil sdax_mm2s sdax_s2mm sdckgen sdcmd sddma_mm2s sddma_rxgears sddma_s2mm sddma_txgears sddma sdfifo sdfrontend sdio sdrxframe sdskid sdtxframe sdwb}
set GATE_FILTER {NAME =~ *u_GIC400/u_gic_clk/u_inter_clkgate* && (REF_NAME == BUFGCE || ORIG_REF_NAME == BUFGCE)}
set GP {u_soc/u_megasoc_system/u_megasoc_tech_wrapper/u_megasoc_cpu_ss/u_GIC400/u_gic_clk/u_inter_clkgate_p/g_bufgce.u_bufgce}
set GPRI {u_soc/u_megasoc_system/u_megasoc_tech_wrapper/u_megasoc_cpu_ss/u_GIC400/u_gic_clk/u_inter_clkgate_pri/g_bufgce.u_bufgce}
set BITNAME haps_top_build68_qspi_upstream_[clock format [clock seconds] -format %Y%m%d].bit
proc gate_report {tag} {
  global GATE_FILTER
  set g [get_cells -hier -quiet -filter $GATE_FILTER]
  puts "===GATE=== $tag: [llength $g] GIC clock-gate BUFGCE(s)"
  foreach c $g {
    set o [get_nets -quiet -of [get_pins -quiet $c/O]]
    puts "===GATE=== $tag:   $c LOC=[get_property -quiet LOC $c] CLOCK_ROOT=[get_property -quiet CLOCK_ROOT $o] USER_CLOCK_ROOT=[get_property -quiet USER_CLOCK_ROOT $o] loads=[llength [get_pins -quiet -leaf -of $o -filter {DIRECTION==IN}]]"
  }
  return [llength $g]
}
proc sd_ports_report {tag} {
  set ps [get_ports -quiet {SDIO_CLK SDIO_CMD SDIO_DAT[*]}]
  puts "===SD=== $tag: [llength $ps] SD ports"
  foreach p $ps { puts "===SD=== $tag:   $p dir=[get_property DIRECTION $p] LOC=[get_property -quiet PACKAGE_PIN $p] IOSTD=[get_property -quiet IOSTANDARD $p] PULL=[get_property -quiet PULLTYPE $p]" }
  return [llength $ps]
}
proc rst_report {tag} {
  # the new reset controller must survive every stage: its state flops carry the policy
  set c [get_cells -hier -quiet -filter {NAME =~ u_rst_ctrl/* && (PRIMITIVE_TYPE =~ REGISTER.* || REF_NAME =~ FD*)}]
  puts "===RST=== $tag: [llength $c] flops under u_rst_ctrl; UART_RX PULLTYPE=[get_property -quiet PULLTYPE [get_ports UART_RX]]"
  return [llength $c]
}
proc tsum {tag} {
  set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -nworst 1]]
  set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -nworst 1]]
  set nh [llength [get_timing_paths -delay_type min -max_paths 2000 -nworst 1 -slack_lesser_than 0]]
  puts "===B68=== $tag: WNS=$wns WHS=$whs neg-hold-endpoints(first 2000)=$nh"
  return $whs
}

# ================= Part A: project mode, source swap, full synthesis, opt_design =================
open_project $P/haps_top.xpr
set_property top haps_top [current_fileset]
set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs synth_1]
set_property INCREMENTAL_CHECKPOINT {} [get_runs synth_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED false [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.TCL.PRE {} [get_runs impl_1]
set_property verilog_define {FPGA_BUILD SDFRONTEND_SPLIT_TRISTATE SDIO_AXI} [current_fileset]
puts "===B68=== verilog_define: [get_property verilog_define [current_fileset]]"
# ---- build 64 sources: the reset controller must be in sources_1; the top and the XDC must carry the build-64 text ----
set rc $P/haps_top.srcs/sources_1/new/haps_reset_ctrl.sv
if {![file exists $rc]} { puts "===BUILD=== FAILED: $rc missing (apply_build64.sh not run)"; exit 1 }
set rcf [get_files -quiet -of_objects [get_filesets sources_1] $rc]
if {[llength $rcf] == 0} { add_files -norecurse -fileset sources_1 $rc; set rcf [get_files -of_objects [get_filesets sources_1] $rc]; puts "===B68=== added $rc" }
set_property file_type SystemVerilog $rcf
set_property used_in {synthesis implementation simulation} $rcf
set fh [open $P/haps_top.srcs/sources_1/new/haps_top.sv r]; set tsrc [read $fh]; close $fh
if {![string match "*haps_reset_ctrl u_rst_ctrl*" $tsrc] || [string match "*auto_rst_period_cnt*" $tsrc]} { puts "===BUILD=== FAILED: haps_top.sv is not the build-64 version (reset controller instance)"; exit 1 }
set fh [open $P/haps_top.srcs/constrs_1/new/haps_top.xdc r]; set xsrc [read $fh]; close $fh
# (string match would read the [..] as a character class: use string first)
set pat_pullup "set_property PULLUP true \[get_ports UART_RX\]"
if {[string first $pat_pullup $xsrc] < 0} { puts "===BUILD=== FAILED: haps_top.xdc has no PULLUP on UART_RX"; exit 1 }
set fh [open $REPO_RTL/sdaxil.v r]; set asrc [read $fh]; close $fh
set pat_txswap "next_tx_mem\[7:0\], next_tx_mem\[15:8\]"
set pat_sd2s "r_sd2s_data <= (OPT_LITTLE_ENDIAN)"
if {[string first $pat_txswap $asrc] < 0 || [string first $pat_sd2s $asrc] >= 0} { puts "===BUILD=== FAILED: $REPO_RTL/sdaxil.v is not the MBT-74 version (TX swap present, sd2s swap removed)"; exit 1 }
set fh [open $REPO_RTL/sdfrontend.v r]; set fsrc [read $fh]; close $fh
if {[string first "tx_token_wait" $fsrc] < 0 || [string first "GEN_TOKEN_WAIT" $fsrc] < 0} { puts "===BUILD=== FAILED: $REPO_RTL/sdfrontend.v is not the build-68 version (no tx_token_wait)"; exit 1 }
if {[string first "r_busy_counter <= 16;" $asrc] < 0} { puts "===BUILD=== FAILED: $REPO_RTL/sdaxil.v is not the SoC-Labs main version (busy window table expected)"; exit 1 }
set romv $P/haps_top.srcs/sources_1/imports/verilog/bootrom.v
set rommd5 [lindex [exec md5sum $romv] 0]
if {$rommd5 ne "812bef37ff392a8892bc2c979eb5b490"} { puts "===BUILD=== FAILED: $romv is not the monitor v6.0 ROM with the build 68 banner (md5 $rommd5)"; exit 1 }
# ---- build 68 (MBT-69): the upstream QSPI controller replaces the old imports copy ----
#   in place from the submodule, unmodified:  ahb_qspi_interface.sv, apb_qspi_regs.v
#   generated FPGA variant (reclock_qspi.py): qspi_controller.sv, qspi_controller_mux.v, top_ahb_qspi.v, qspi_clock_div.v
#   unchanged imports copies, identical to upstream: cache_subsystem.v, cache_ram.v
set QREPO $P/../../megasoc_tech/logical/sl_ahb_qspi
set QIMP  $P/haps_top.srcs/sources_1/imports/logical/sl_ahb_qspi/logical
set QGEN  $P/haps_top.srcs/sources_1/new/qspi_fpga
set qrev [string trim [exec git -C $QREPO rev-parse --short HEAD]]
if {$qrev ne "6d3cab5"} { puts "===BUILD=== FAILED: sl_ahb_qspi is at $qrev, the generated files were made from 6d3cab5 (rerun reclock_qspi.py and the benches)"; exit 1 }
array set QMD5 {qspi_controller.sv 767f93360631fd689b13322baba64828 qspi_controller_mux.v 8c5ecc09b52220679721ce4fcc912c0c top_ahb_qspi.v 84745c909b6db7fe840db7217cb677d8 qspi_clock_div.v ea96dde8353220d71d002baa84b6caa3}
foreach f [array names QMD5] { set m [lindex [exec md5sum $QGEN/$f] 0]; if {$m ne $QMD5($f)} { puts "===BUILD=== FAILED: $QGEN/$f md5 $m is not the simulated file"; exit 1 } }
foreach f {ahb_qspi_interface/logical/ahb_qspi_interface.sv apb_qspi_regs/logical/apb_qspi_regs.v qspi_controller/logical/qspi_controller.sv qspi_controller/logical/qspi_controller_mux.v qspi_controller/logical/qspi_clock_div.v top_ahb_qspi/logical/top_ahb_qspi.v} {
  set imp [get_files -quiet -of_objects [get_filesets sources_1] $QIMP/$f]
  if {[llength $imp]} { set_property IS_ENABLED 0 $imp } else { puts "===B68=== note: $QIMP/$f not in sources_1" }
}
set qnew [list [file normalize $QREPO/logical/ahb_qspi_interface/logical/ahb_qspi_interface.sv] [file normalize $QREPO/logical/apb_qspi_regs/logical/apb_qspi_regs.v] $QGEN/qspi_controller.sv $QGEN/qspi_controller_mux.v $QGEN/top_ahb_qspi.v $QGEN/qspi_clock_div.v]
foreach f $qnew {
  if {![file exists $f]} { puts "===BUILD=== FAILED: $f missing"; exit 1 }
  set h [get_files -quiet -of_objects [get_filesets sources_1] $f]
  if {[llength $h] == 0} { add_files -norecurse -fileset sources_1 $f; set h [get_files -of_objects [get_filesets sources_1] $f]; puts "===B68=== added $f" }
  set_property IS_ENABLED 1 $h
  set_property used_in {synthesis implementation simulation} $h
  if {[string match *.sv $f]} { set_property file_type SystemVerilog $h }
}
foreach f {cache_subsytem/logical/cache_subsystem.v cache_models/generic/cache_ram.v} {
  if {[lindex [exec md5sum $QIMP/$f] 0] ne [lindex [exec md5sum $QREPO/logical/$f] 0]} { puts "===BUILD=== FAILED: imports $f differs from upstream"; exit 1 }
}
puts "===B68=== QSPI controller: upstream sl_ahb_qspi $qrev, 2 files in place, 4 generated FPGA variant files, old imports copies disabled"
puts "===B68=== sdfrontend has tx_token_wait, sdaxil is the main version, boot ROM is monitor v6.0"
puts "===B68=== build-68 source texts OK"
# ---- swap the sdio-controller sources (idempotent, as in build 63) ----
foreach m $SWAP {
  set imp [get_files -quiet -of_objects [get_filesets sources_1] $IMP_RTL/$m.v]
  if {[llength $imp]} { set_property IS_ENABLED 0 $imp } else { puts "===B68=== note: $IMP_RTL/$m.v not in sources_1" }
  set rp [file normalize $REPO_RTL/$m.v]
  if {![file exists $rp]} { puts "===BUILD=== FAILED: $rp missing"; exit 1 }
  set rf [get_files -quiet -of_objects [get_filesets sources_1] $rp]
  if {[llength $rf] == 0} { add_files -norecurse -fileset sources_1 $rp; set rf [get_files -of_objects [get_filesets sources_1] $rp]; puts "===B68=== added $rp" }
  set_property IS_ENABLED 1 $rf
  set_property used_in {synthesis implementation simulation} $rf
  set_property file_type SystemVerilog $rf
}
update_compile_order -fileset sources_1
set qco [get_files -compile_order sources -used_in synthesis -of_objects [get_filesets sources_1] -filter {NAME =~ *qspi* || NAME =~ *ahb_qspi*}]
foreach f $qco { puts "===B68=== QSPI in compile order: $f" }
foreach f $qco { if {[string match */imports/logical/sl_ahb_qspi/logical/ahb_qspi_interface/* $f] || [string match */imports/logical/sl_ahb_qspi/logical/apb_qspi_regs/* $f] || [string match */imports/logical/sl_ahb_qspi/logical/qspi_controller/* $f] || [string match */imports/logical/sl_ahb_qspi/logical/top_ahb_qspi/* $f]} { puts "===BUILD=== FAILED: old QSPI imports copy still compiled: $f"; exit 1 } }
set nq 0; foreach f $qnew { if {[lsearch -exact $qco $f] >= 0} { incr nq } }
if {$nq != 6} { puts "===BUILD=== FAILED: only $nq of the 6 new QSPI files are in the compile order"; exit 1 }
# ---- guards on the compile order (build 63) ----
set n_data 0; set n_tag 0; set n_gate 0; set n_repo 0; set n_imp 0; set n_rst 0
foreach f [get_files -compile_order sources -used_in synthesis -of_objects [get_filesets sources_1]] {
  if {[string match *ca53_l2_datarams.v $f]} { incr n_data }
  if {[string match *ca53_l2_tagrams.v $f]}  { incr n_tag }
  if {[string match *gic400_inter_clkgate.v $f]} { incr n_gate }
  if {[string match *haps_reset_ctrl.sv $f]} { incr n_rst }
  if {[string match */megasoc_tech/logical/sdspi/rtl/*.v $f]} { incr n_repo }
  if {[string match */imports/sdspi/rtl/*.v $f]} { incr n_imp; puts "===B68=== still in compile order: $f" }
}
puts "===B68=== compile order: data=$n_data tag=$n_tag gate=$n_gate rst=$n_rst repo-sdspi=$n_repo imports-sdspi=$n_imp"
if {$n_data != 1 || $n_tag != 1 || $n_gate != 1 || $n_rst != 1} { puts "===BUILD=== FAILED: compile order (data=$n_data tag=$n_tag gate=$n_gate rst=$n_rst), expected 1/1/1/1"; exit 1 }
foreach m $SWAP { if {[llength [get_files -quiet -compile_order sources -used_in synthesis -of_objects [get_filesets sources_1] -filter "NAME =~ *imports/sdspi/rtl/$m.v"]]} { puts "===BUILD=== FAILED: imports copy of $m.v still compiled"; exit 1 } }
foreach m {sdax_mm2s sdax_s2mm sdaxil sddma sdio sdfrontend sdcmd sdckgen sdrxframe sdtxframe} { if {[llength [get_files -quiet -compile_order sources -used_in synthesis -of_objects [get_filesets sources_1] -filter "NAME =~ */megasoc_tech/logical/sdspi/rtl/$m.v"]] == 0} { puts "===BUILD=== FAILED: repository $m.v not in the synthesis compile order"; exit 1 } }
set gf [lindex [get_files -compile_order sources -used_in synthesis -of_objects [get_filesets sources_1] -filter {NAME =~ *gic400_inter_clkgate.v}] 0]
set fh [open $gf r]; set gsrc [read $fh]; close $fh
if {![string match *BUFGCE* $gsrc] || ![string match *DONT_TOUCH* $gsrc]} { puts "===BUILD=== FAILED: $gf is not the DONT_TOUCH BUFGCE version"; exit 1 }
set wf $P/haps_top.srcs/sources_1/imports/top_megasoc_tech/megasoc_tech_wrapper.sv
set fh [open $wf r]; set wsrc [read $fh]; close $fh
if {![regexp {OPT_EMMC\(1'b0\), \.OPT_1P8V\(1'b0\)} $wsrc]} { puts "===BUILD=== FAILED: wrapper live sdio instance does not have OPT_1P8V(1'b0)"; exit 1 }
puts "===B68=== source guards OK"
# ---- IPs ----
set ooc_runs {}
foreach n {ddr4_0 axi_cc_dram axi_dw_dram} {
  if {[llength [get_ips -quiet $n]] == 0} { puts "===BUILD=== FAILED: IP $n missing"; exit 1 }
  if {[llength [get_runs -quiet ${n}_synth_1]] == 0} { create_ip_run [get_files $P/haps_top.srcs/sources_1/ip/$n/$n.xci] }
  set r [get_runs ${n}_synth_1]
  if {[get_property PROGRESS $r] != "100%" || [get_property NEEDS_REFRESH $r]} { lappend ooc_runs $r }
}
puts "===B68=== OOC synthesis runs to do: $ooc_runs"
if {[llength $ooc_runs]} { launch_runs $ooc_runs -jobs 3; foreach r $ooc_runs { wait_on_run $r; if {[get_property PROGRESS $r] != "100%"} { puts "===BUILD=== OOC run $r FAILED"; exit 1 } } }
# ---- elaboration: 2 gates, 6 SD ports, reset controller present ----
if {[catch {synth_design -rtl -name rtl68 -top haps_top -part xcvu19p-fsva3824-2-e} err]} { puts "===ELAB=== FAILED: [string range $err 0 800]"; exit 1 }
puts "===ELAB=== OK"
set ok 1
if {[gate_report ELAB] != 2} { puts "===BUILD=== FAILED: elaboration does not show 2 GIC BUFGCEs"; set ok 0 }
if {[sd_ports_report ELAB] != 6} { puts "===BUILD=== FAILED: expected 6 SD ports"; set ok 0 }
if {[llength [get_cells -quiet u_rst_ctrl]] != 1} { puts "===BUILD=== FAILED: u_rst_ctrl not in the elaborated design"; set ok 0 }
close_design
if {!$ok} { exit 1 }
# ---- synthesis ----
reset_run synth_1
puts "===BUILD=== launching synth_1"
launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} { puts "===BUILD=== synth_1 FAILED"; exit 1 }
puts "===BUILD=== synth_1 complete"
set fh [open $P/haps_top.runs/synth_1/runme.log r]; set lg [read $fh]; close $fh
foreach line [split $lg "\n"] { if {[regexp {Designutils 20-1307|Vivado 12-4739|Constraints 18-540} $line]} { puts "===BUILD=== MUSTMATCH FAIL: $line"; set ok 0 } }
if {[regexp {Incremental synthesis run: yes|read_checkpoint -auto_incremental} $lg]} { puts "===BUILD=== FAILED: synth_1 ran incrementally"; set ok 0 }
set n1p8 [regexp -all {Parameter OPT_1P8V bound to: 1'b1} $lg]; set n0p8 [regexp -all {Parameter OPT_1P8V bound to: 1'b0} $lg]
puts "===B68=== synth log: OPT_1P8V bound 1'b1 x$n1p8, 1'b0 x$n0p8"
if {$n1p8 != 0} { puts "===BUILD=== FAILED: OPT_1P8V still bound to 1 somewhere"; set ok 0 }
set srcs [regexp -all -inline {synthesizing module 'sd[a-z_0-9]*' \[[^\]]*\]} $lg]
foreach s0 [lsort -unique $srcs] { puts "===B68=== $s0" }
if {[regexp {synthesizing module 'sd[a-z_0-9]*' \[[^\]]*imports/sdspi} $lg]} { puts "===BUILD=== FAILED: an sd* module was synthesised from the imports copy"; set ok 0 }
if {![regexp {synthesizing module 'haps_reset_ctrl'} $lg]} { puts "===BUILD=== FAILED: haps_reset_ctrl was not synthesised"; set ok 0 }
foreach line [split $lg "\n"] { if {[regexp {Parameter (AUTO_RST_PERIOD|BOOT_DETECT_MIN|RESET_REQ_MIN_LOW|RX_HOLDOFF_LOAD|RST_LEN_LOG2) bound to} $line]} { puts "===RST=== $line" } }
# (the log names a source file only where it has a message for it, so only the absence of the old copies is checked here;
#  that the upstream controller is in the netlist is checked on the netlist below)
foreach f {imports/logical/sl_ahb_qspi/logical/ahb_qspi_interface/logical/ahb_qspi_interface.sv imports/logical/sl_ahb_qspi/logical/apb_qspi_regs/logical/apb_qspi_regs.v imports/logical/sl_ahb_qspi/logical/top_ahb_qspi/logical/top_ahb_qspi.v} { if {[string first $f $lg] >= 0} { puts "===BUILD=== FAILED: the synthesis log mentions the old copy $f"; set ok 0 } }
if {[string first "imports/logical/sl_ahb_qspi/logical/qspi_controller/logical/qspi_controller.sv" $lg] >= 0} { puts "===BUILD=== FAILED: the synthesis log mentions the old controller copy"; set ok 0 }
open_run synth_1 -name synth_guard
if {[llength [get_clocks -quiet HAPS_CLK]] == 0} { puts "===BUILD=== MUSTMATCH FAIL: clock HAPS_CLK missing"; set ok 0 }
if {[gate_report SYNTH] != 2} { puts "===BUILD=== FAILED: synthesis did not keep the 2 GIC BUFGCEs"; set ok 0 }
if {[sd_ports_report SYNTH] != 6} { puts "===BUILD=== FAILED: SD ports missing after synthesis"; set ok 0 }
if {[rst_report SYNTH] < 100} { puts "===BUILD=== FAILED: reset controller flops missing after synthesis (expected ~150: 28+2+1+20+1+32+28+1+2+16)"; set ok 0 }
set tw [get_cells -hier -quiet -filter {NAME =~ *GEN_TOKEN_WAIT*r_token_wait_reg* || NAME =~ *GEN_TOKEN_WAIT*r_token_count_reg*}]
puts "===SD=== SYNTH: [llength $tw] token-wait flops: $tw"
if {[llength $tw] < 2} { puts "===BUILD=== WARNING: token-wait flops of sdfrontend not found by name after synthesis (check the netlist)" }
if {[get_property -quiet PULLTYPE [get_ports UART_RX]] != "PULLUP"} { puts "===BUILD=== FAILED: UART_RX has no PULLUP after synthesis"; set ok 0 }
puts "===SD=== SYNTH: [llength [get_cells -hier -quiet -filter {NAME =~ *SDIO_* && (REF_NAME =~ IOBUF* || REF_NAME =~ OBUF* || REF_NAME =~ IBUF*)}]] SD pad buffers"
puts "===BUILD=== synth BRAM: [llength [get_cells -hier -quiet -filter {PRIMITIVE_TYPE =~ BLOCKRAM.*}]] block RAM primitives"
set QH u_soc/u_megasoc_system/u_megasoc_tech_wrapper/u_sl_ahb_qspi
set q_armed [get_cells -hier -quiet -filter "NAME =~ $QH/u_qspi_controller/armed_reg*"]
set q_wd    [get_cells -hier -quiet -filter "NAME =~ $QH/u_ahb_qspi_interface/*atchdog* || NAME =~ $QH/u_ahb_qspi_interface/SOFT_RESET_reg*"]
set q_regs  [get_cells -hier -quiet -filter "NAME =~ $QH/u_qspi_controller/* && PRIMITIVE_TYPE =~ REGISTER.*"]
set q_cpins [get_pins -quiet -of [get_cells -hier -quiet -filter "NAME =~ $QH/* && PRIMITIVE_TYPE =~ REGISTER.*"] -filter {REF_PIN_NAME == C}]
set q_clk [lsort -unique [get_clocks -quiet -of_objects $q_cpins]]
set q_noclk 0
foreach p $q_cpins { if {[llength [get_clocks -quiet -of_objects $p]] == 0} { incr q_noclk } }
puts "===B68=== SYNTH: upstream controller marks: armed [llength $q_armed], watchdog/soft reset flops [llength $q_wd], controller registers [llength $q_regs]"
puts "===B68=== SYNTH: [llength $q_cpins] QSPI register clock pins, timing clocks: $q_clk, pins without a clock: $q_noclk"
if {[llength $q_armed] < 1 || [llength $q_wd] < 1} { puts "===BUILD=== FAILED: the netlist does not hold the upstream QSPI controller"; set ok 0 }
if {[llength $q_clk] != 1 || $q_noclk != 0} { puts "===BUILD=== FAILED: the QSPI registers are not all on one timing clock"; set ok 0 }
puts "===B68=== SYNTH: latches in the design: [llength [get_cells -hier -quiet -filter {PRIMITIVE_SUBGROUP == LATCH || REF_NAME =~ LD*}]]"
close_design
if {!$ok} { puts "===BUILD=== synth_1 FAILED guard"; exit 1 }
# ---- impl_1 to opt_design ----
reset_run impl_1
puts "===BUILD=== launching impl_1 to opt_design"
launch_runs impl_1 -to_step opt_design -jobs 8
wait_on_run impl_1
set optdcp $P/haps_top.runs/impl_1/haps_top_opt.dcp
if {![file exists $optdcp] || [string match -nocase *error* [get_property STATUS [get_runs impl_1]]]} { puts "===BUILD=== impl_1 opt_design FAILED: [get_property STATUS [get_runs impl_1]]"; exit 1 }
close_project
puts "===BUILD=== opt_design complete, switching to the non-project recipe"

# ================= Part B: non-project, the 62c recipe from the opt checkpoint (unchanged from build 63) =================
set_param general.maxThreads 8
set_param route.enableHoldExpnBailout 0
open_checkpoint $optdcp
if {[gate_report OPT] != 2} { puts "===BUILD=== FAILED: opt_design removed the GIC BUFGCEs"; exit 1 }
if {[llength [get_cells -quiet $GP]] != 1 || [llength [get_cells -quiet $GPRI]] != 1} { puts "===BUILD=== FAILED: gate BUFGCE names changed"; exit 1 }
rst_report OPT
set_property LOC BUFGCE_X0Y34 [get_cells $GP]
set_property LOC BUFGCE_X0Y35 [get_cells $GPRI]
set_property USER_CLOCK_ROOT X4Y8 [get_nets -of [get_pins $GP/O]]
set_property USER_CLOCK_ROOT X4Y8 [get_nets -of [get_pins $GPRI/O]]
gate_report CONSTRAINED
place_design
puts "===B68=== place_design done; main clk CLOCK_ROOT=[get_property -quiet CLOCK_ROOT [get_nets clk]]"
gate_report PLACED
tsum PLACED
phys_opt_design
tsum PHYSOPT
write_checkpoint -force $OUT/haps_top_physopt68.dcp
route_design
puts "===B68=== route_design done"
set whs [tsum ROUTED]
gate_report ROUTED
write_checkpoint -force $OUT/haps_top_routed68.dcp
set attempt 0
while {$whs < 0 && $attempt < 3} {
  incr attempt
  set paths [get_timing_paths -delay_type min -max_paths 200 -nworst 1 -slack_lesser_than 0]
  set nets {}
  foreach p $paths { set n [get_nets -quiet -of [get_pins [get_property ENDPOINT_PIN $p]]]; if {[llength $n] && [lsearch $nets $n] < 0} { lappend nets $n } }
  puts "===B68=== hold attempt $attempt: [llength $paths] failing endpoints, [llength $nets] nets"
  if {[llength $paths] > 200} { puts "===B68=== too many hold violators for the net re-route recipe; trying phys_opt_design -hold_fix once"; phys_opt_design -hold_fix; set whs [tsum PHYSOPT_HOLD]; break }
  set margin [expr {0.150 * $attempt}]
  set_clock_uncertainty -hold $margin [get_clocks HAPS_CLK]
  route_design -unroute -nets $nets
  route_design -preserve
  set_clock_uncertainty -hold 0.0 [get_clocks HAPS_CLK]
  set whs [tsum "HOLDFIX_$attempt"]
}
puts "===SD=== ROUTED: [sd_ports_report ROUTED] SD ports; sdio_clk_pad clocks: [llength [get_clocks -quiet sdio_clk_pad]]"
rst_report ROUTED
report_timing_summary -delay_type min_max -file $OUT/timing_summary68.rpt -quiet
report_timing -to [get_ports {SDIO_CMD SDIO_DAT[*] SDIO_CLK}] -max_paths 6 -file $OUT/sd_out_timing68.rpt -quiet
report_timing -from [get_ports {SDIO_CMD SDIO_DAT[*]}] -max_paths 6 -file $OUT/sd_in_timing68.rpt -quiet
report_drc -file $OUT/drc68.rpt -quiet
report_clock_utilization -file $OUT/clock_utilization68_routed.rpt -quiet
report_utilization -slr -file $OUT/util_slr68.rpt -quiet
puts "===B68=== latches: [llength [get_cells -hier -filter {PRIMITIVE_SUBGROUP == LATCH || REF_NAME =~ LD*}]]"
write_checkpoint -force $OUT/haps_top_routed68_final.dcp
if {$whs < 0} { puts "===BUILD=== FAILED: hold not closed (WHS=$whs); no bitstream written"; exit 1 }
write_bitstream -force $OUT/$BITNAME
puts "===B68=== bitstream written: $OUT/$BITNAME"
puts "===BUILD=== DONE==="
