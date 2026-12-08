#!/usr/bin/env python3
"""apply_build69_resetctrl.py <haps_top project folder> <build folder>      (8 December 2026, HAPS-SX build 69)

Ports the upstream reset controller into the FPGA project's own copies of five integration files.
megasoc_reset_ctrl.sv itself is compiled in place from megasoc_tech, unmodified.

What is taken from MegaSoC-Tech (main 65d8aba), by fixed text edits:
  abe858e + 5feda65  megasoc_reset_ctrl in the peripheral subsystem (APB slot 11, 0x4000_B000), watchdog reset request,
                     staged AHB/APB resets and the warm reset SYS_RESETn_int in the top wrapper
  f76c23c (#17)      ROM and SRAM PPU and LPD reset on a warm reset as well
  65d8aba (#36)      DRAM quiesce handshake; no LPDDR4 here, so the acknowledge follows the request (upstream's
                     non-LPDDR4 branch)
FPGA differences: the DDR4 bridge (and the block-RAM alternative) take SYS_RESETn_int, see the note written into the
wrapper. Not taken: the PL031 reset change (#31), the DRAM PPU (#24, no DRAM power domain here).

Every edit asserts the text it replaces. Originals go to <build folder>/src_before, results to <build folder>/src_after.
The script refuses to run on files that already carry the port.
"""
import sys, os, shutil, re
P, B = sys.argv[1], sys.argv[2]
I = os.path.join(P, 'haps_top.srcs/sources_1/imports')
F = {
 'pss':   'megasoc_subsystems/peripheral_subsystem/megasoc_peripheral_subsystem.sv',
 'wrap':  'top_megasoc_tech/megasoc_tech_wrapper.sv',
 'pc':    'megasoc_subsystems/megasoc_power_control/megasoc_power_control.sv',
 'rom':   'power_control/megasoc_ROM_power_control.sv',
 'sram':  'power_control/megasoc_SRAM_power_control.sv',
}
T = {k: open(os.path.join(I, v)).read() for k, v in F.items()}
for k in T:
    assert 'build 69' not in T[k] and 'PPU_RESETn' not in T[k] and 'SYS_RESETn_int' not in T[k], F[k] + ' already carries the port'

def rep(k, a, b, start=0, n=1):
    s = T[k]
    assert s.count(a, start) == n, (F[k], a[:60], s.count(a, start))
    T[k] = s[:start] + s[start:].replace(a, b)

# ---------------- peripheral subsystem (upstream abe858e, 5feda65, 65d8aba) ----------------
rep('pss', '    input  wire         RT_CLK, // 32kHz real time clock\n',
'''    input  wire         RT_CLK, // 32kHz real time clock

    // build 69 (8 Dec 2026): reset controller, as upstream megasoc_peripheral_subsystem.sv (MegaSoC-Tech 65d8aba)
    input  wire         FCLK,
    input  wire         PORESETn,
    input  wire         DBGRESETREQ,

    output wire         rst_ahb_ctrl_n_o,
    output wire         rst_apb_ctrl_n_o,
    output wire         rst_dbg_ctrl_n_o,
    output wire         sys_reset_req_o,
    // DRAM quiesce handshake before a warm reset (megasoc_reset_ctrl, MegaSoC-Tech #36)
    output wire         dram_quiesce_req_o,
    input  wire         dram_quiesce_ack_i,
''')
rep('pss', 'wire        PSLVERR_UART_PL011;\n',
'''wire        PSLVERR_UART_PL011;

// Internal APB signals for Reset control (build 69, as upstream)
wire        PSEL_RESETCTRL;
wire        PREADY_RESETCTRL;
wire [31:0] PRDATA_RESETCTRL;
wire        PSLVERR_RESETCTRL;
''')
rep('pss', '    .PORT11_ENABLE(0),', '    .PORT11_ENABLE(1),   // For Reset controller (build 69)')
m = re.search(r"    \.PSEL11\(\),\n    \.PREADY11\(1'b1\),\n    \.PRDATA11\(32'd0\),\n    \.PSLVERR11\(1'b1\),[ \t]*\n", T['pss'])
assert m and len(re.findall(r"\.PSEL11\(\),", T['pss'])) == 1
T['pss'] = T['pss'][:m.start()] + '''    .PSEL11(PSEL_RESETCTRL),
    .PREADY11(PREADY_RESETCTRL),
    .PRDATA11(PRDATA_RESETCTRL),
    .PSLVERR11(PSLVERR_RESETCTRL),
''' + T['pss'][m.end():]
rep('pss', 'cmsdk_apb_watchdog u_apb_watchdog(\n', 'wire wdog_reset_req;   // build 69: watchdog reset request to the reset controller\n\ncmsdk_apb_watchdog u_apb_watchdog(\n')
rep('pss', '    .WDOGINT(wdog_int),\n    .WDOGRES()\n);', '    .WDOGINT(wdog_int),\n    .WDOGRES(wdog_reset_req)    // Output from WDOG (build 69, as upstream)\n);')
rep('pss', 'megasoc_peripheral_debug #(\n',
'''// build 69 (8 Dec 2026): the upstream reset controller, instance text of MegaSoC-Tech 65d8aba
megasoc_reset_ctrl #(.ADDR_WIDTH(12)) u_megasoc_reset_ctrl (
    .PCLK(PCLK),
    .PRESETn(PORESETn),
    .PSEL(PSEL_RESETCTRL),
    .PENABLE(PENABLE),
    .PWRITE(PWRITE),
    .PADDR(PADDR[11:0]),
    .PWDATA(PWDATA),
    .PRDATA(PRDATA_RESETCTRL),
    .PREADY(PREADY_RESETCTRL),
    .PSLVERR(PSLVERR_RESETCTRL),

    .FCLK(FCLK),
    .PORESETn(PORESETn),

    .wdog_reset_req_i (wdog_reset_req),
    .dbg_reset_req_i(DBGRESETREQ),  //from wrapper
    .lockup_reset_req_i(1'b0),         //from wrapper
    .dram_quiesce_ack_i(dram_quiesce_ack_i),
    .dram_quiesce_req_o(dram_quiesce_req_o),

    .rst_ahb_ctrl_n(rst_ahb_ctrl_n_o),
    .rst_apb_ctrl_n(rst_apb_ctrl_n_o),
    .rst_dbg_ctrl_n(rst_dbg_ctrl_n_o),
    .sys_reset_req(sys_reset_req_o)
);

megasoc_peripheral_debug #(
''')

# ---------------- top wrapper: only the live module (the first one in the file is commented out) ----------------
s = T['wrap']
L = s.index('module megasoc_tech_wrapper(', s.index('module megasoc_tech_wrapper(') + 10)
assert s.rfind('endmodule*/', 0, L) > 0, 'the first module is expected to be commented out'
rep('wrap', 'wire CPU_CORE_PORESETn, CPU_CORE_WRMRSTn;\nwire CPU_L2_RESETn;\n',
'''wire CPU_CORE_PORESETn, CPU_CORE_WRMRSTn;
wire CPU_L2_RESETn;

// -------------------------------------------------------------------------
// Build 69 (8 Dec 2026): the upstream reset controller (megasoc_reset_ctrl in the peripheral subsystem, APB
// 0x4000_B000), wired as in megasoc_tech_wrapper.sv of MegaSoC-Tech main 65d8aba.
//   SYS_RESETn      the power-on reset of the SoC = the board reset from haps_reset_ctrl. The QSPI controller, the
//                   reset controller, the power control and the debug taps of this file stay on it.
//   SYS_RESETn_int  SYS_RESETn, and low during a warm reset (software, watchdog or debug request). CPU warm and L2
//                   resets, GIC, NIC-400, SD controller and its bridge, the DRAM port.
//   SYS_HRESETn, SYS_PRESETn   the staged AHB and APB resets of the peripheral subsystem.
// FPGA differences from upstream:
//   - The DDR4 bridge takes SYS_RESETn_int, not the power-on reset. Its two AXI converters and the IP's AXI shim then
//     reset together with the NIC-400, as they do on every board reset. The DDR4 IP itself is reset from PB1 only, so
//     the DRAM keeps its contents over a warm reset.
//   - No LPDDR4: the DRAM quiesce acknowledge follows the request (MegaSoC-Tech #36, the non-LPDDR4 branch).
//   - The power control keeps its names: CPU_CORE_WRMRSTn and CPU_L2_RESETn are what the CPU sees (upstream: _final),
//     the power control drives the _pc wires.
// -------------------------------------------------------------------------
wire SYS_HRESETn;
wire SYS_PRESETn;

wire rst_ahb_ctrl_n_o_from_pss;
wire rst_apb_ctrl_n_o_from_pss;
wire rst_dbg_ctrl_n_o_from_pss;

logic sys_reset_req_from_pss;
wire  dram_quiesce_req;
wire  dram_quiesce_ack;
logic SYS_RESETn_int;
logic sys_reset_req_sync1, sys_reset_req_sync2;
logic [1:0] ahb_ctrl_sync, apb_ctrl_sync;

always_ff @(posedge SYS_CLK or negedge SYS_RESETn) begin
  if (!SYS_RESETn) begin
    ahb_ctrl_sync <= 2'b00;
    apb_ctrl_sync <= 2'b00;
  end else begin
    ahb_ctrl_sync <= {ahb_ctrl_sync[0], rst_ahb_ctrl_n_o_from_pss};
    apb_ctrl_sync <= {apb_ctrl_sync[0], rst_apb_ctrl_n_o_from_pss};
  end
end

assign SYS_HRESETn = ahb_ctrl_sync[1];
assign SYS_PRESETn = apb_ctrl_sync[1];

always_ff @(posedge SYS_CLK or negedge SYS_RESETn) begin
  if (!SYS_RESETn) begin
    sys_reset_req_sync1 <= 1'b0;
    sys_reset_req_sync2 <= 1'b0;
  end else begin
    sys_reset_req_sync1 <= sys_reset_req_from_pss;
    sys_reset_req_sync2 <= sys_reset_req_sync1;
  end
end

assign SYS_RESETn_int = SYS_RESETn & ~sys_reset_req_sync2;

// No LPDDR4: nothing to quiesce before a warm reset
assign dram_quiesce_ack = dram_quiesce_req;

wire CPU_CORE_WRMRSTn_pc, CPU_L2_RESETn_pc;
assign CPU_CORE_WRMRSTn = CPU_CORE_WRMRSTn_pc & SYS_RESETn_int;
assign CPU_L2_RESETn    = CPU_L2_RESETn_pc    & SYS_RESETn_int;
''', start=L)
rep('wrap', 'wire CPU_nPRESETDBG = SYS_RESETn;', 'wire CPU_nPRESETDBG = SYS_RESETn_int;   // build 69, as upstream', start=L)
rep('wrap', '.CPU_CLK(SYS_CLK), .RESETn(SYS_RESETn),', '.CPU_CLK(SYS_CLK), .RESETn(SYS_RESETn_int),', start=L)
rep('wrap', '.ACLK(SYS_CLK), .ARESETn(SYS_RESETn),', '.ACLK(SYS_CLK), .ARESETn(SYS_RESETn_int),   // build 69: with the NIC-400, see the note at SYS_RESETn_int', start=L, n=2)
rep('wrap', '    .PCLK(SYS_CLK), .PRESETn(SYS_RESETn),\n    .HCLK(SYS_CLK), .HRESETn(SYS_RESETn),\n    .RT_CLK(RT_CLK),\n',
'''    .PCLK(SYS_CLK), .PRESETn(SYS_PRESETn),
    .HCLK(SYS_CLK), .HRESETn(SYS_HRESETn),
    .RT_CLK(RT_CLK),
    // build 69: reset controller, as upstream
    .FCLK(SYS_CLK),      //Make sure SYS_CLK is not gated
    .PORESETn(SYS_RESETn),  //here SYS_RESETn is PORESETn
    .DBGRESETREQ(1'b0),
    .rst_ahb_ctrl_n_o(rst_ahb_ctrl_n_o_from_pss),
    .rst_apb_ctrl_n_o(rst_apb_ctrl_n_o_from_pss),
    .rst_dbg_ctrl_n_o(rst_dbg_ctrl_n_o_from_pss),
    .sys_reset_req_o(sys_reset_req_from_pss),
    .dram_quiesce_req_o(dram_quiesce_req),
    .dram_quiesce_ack_i(dram_quiesce_ack),
''', start=L)
rep('wrap', '    .PCLK(SYS_CLK), .PRESETn(SYS_RESETn),\n    .PCK_APB(PCK_APB),\n',
    '    .PCLK(SYS_CLK), .PRESETn(SYS_RESETn),\n    .WARM_RESETn(SYS_RESETn_int),   // build 69 (upstream #17): ROM/SRAM PPUs also reset on SW/WDOG reset\n    .PCK_APB(PCK_APB),\n', start=L)
rep('wrap', '    .CPU_CORE_WRMRSTn(CPU_CORE_WRMRSTn),\n    .CPU_NEON_q(CPU_NEON_q),\n    .CPU_L2_q(CPU_L2_q), .CPU_L2_RESETn(CPU_L2_RESETn)\n);',
            '    .CPU_CORE_WRMRSTn(CPU_CORE_WRMRSTn_pc),\n    .CPU_NEON_q(CPU_NEON_q),\n    .CPU_L2_q(CPU_L2_q), .CPU_L2_RESETn(CPU_L2_RESETn_pc)\n);', start=L)
rep('wrap', '.CLK(SYS_CLK), .RST_N(SYS_RESETn),', '.CLK(SYS_CLK), .RST_N(SYS_RESETn_int),', start=L)
rep('wrap', '.i_clk(SYS_CLK), .i_reset(~SYS_RESETn),', '.i_clk(SYS_CLK), .i_reset(~SYS_RESETn_int),', start=L)
rep('wrap', '.clk0clk(SYS_CLK), .clk0clken(SYS_CLKEN), .clk0resetn(SYS_RESETn)', '.clk0clk(SYS_CLK), .clk0clken(SYS_CLKEN), .clk0resetn(SYS_RESETn_int)', start=L)

# ---------------- power control (upstream f76c23c, #17) ----------------
rep('pc', 'module megasoc_power_control(\n    input  wire         PCLK,\n    input  wire         PRESETn,\n',
'''module megasoc_power_control(
    input  wire         PCLK,
    input  wire         PRESETn,
    // build 69 (upstream #17): warm reset (SYS_RESETn_int), low on POR and on
    // SW/WDOG resets; released in step with SYS_CLK = PCLK). Resets the ROM
    // and SRAM PPU+LPD so the boot path's memories come back ON after any
    // reset that re-runs the boot ROM. The CPU group stays on PRESETn.
    input  wire         WARM_RESETn,
''')
rep('pc', 'megasoc_ROM_power_control u_megasoc_ROM_power_control(\n    .PCLK(PCLK),\n    .PRESETn(PRESETn),\n',
'''// ROM and SRAM PPU/LPD reset: power-on reset or any warm reset.
wire MEM_PPU_RESETn = PRESETn & WARM_RESETn;

megasoc_ROM_power_control u_megasoc_ROM_power_control(
    .PCLK(PCLK),
    .PRESETn(PRESETn),
    .PPU_RESETn(MEM_PPU_RESETn),
''')
rep('pc', 'megasoc_SRAM_power_control u_megasoc_SRAM_power_control(\n    .PCLK(PCLK),\n    .PRESETn(PRESETn),\n',
          'megasoc_SRAM_power_control u_megasoc_SRAM_power_control(\n    .PCLK(PCLK),\n    .PRESETn(PRESETn),\n    .PPU_RESETn(MEM_PPU_RESETn),\n')
for k, name in (('rom', 'ROM'), ('sram', 'SRAM')):
    rep(k, '    input  wire         PRESETn,\n',
           '    input  wire         PRESETn,      // power-on reset: PCSM (power switches) only\n    input  wire         PPU_RESETn,   // build 69 (upstream #17): power-on reset or a warm reset, for the PPU and the LPD\n')
    s = T[k]
    cut = s.index('pck600_ppu_pcsm_smc_q ')            # the PCSM stays on PRESETn
    head, tail = s[:cut], s[cut:]
    for a, n in (('    .reset_n(PRESETn),', 2), ('    .pwakeup_i(PRESETn),', 1), ('    .ppuclk_qreqn_i(PRESETn),', 1)):
        assert head.count(a) == n, (F[k], a, head.count(a))
        head = head.replace(a, a.replace('PRESETn', 'PPU_RESETn'))
    assert tail.count('    .reset_n(PRESETn),') == 1
    T[k] = head + tail

os.makedirs(os.path.join(B, 'src_before'), exist_ok=True); os.makedirs(os.path.join(B, 'src_after'), exist_ok=True)
for k, v in F.items():
    src = os.path.join(I, v)
    shutil.copy2(src, os.path.join(B, 'src_before', os.path.basename(v)))
    open(src, 'w').write(T[k])
    shutil.copy2(src, os.path.join(B, 'src_after', os.path.basename(v)))
    print('edited', v)
