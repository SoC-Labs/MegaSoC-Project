`timescale 1ns/1ps
// tb_reset_glue.sv, 8 Dec 2026, HAPS-SX build 69.
// The upstream megasoc_reset_ctrl (unmodified) with the reset glue of the FPGA top wrapper (glue_from_wrapper.svh is
// cut out of the edited megasoc_tech_wrapper.sv by run.sh, so the bench runs the text that is built).
// Shows the reset timeline after power-on and for each warm reset cause, and checks the cause register.
module tb_reset_glue;
  logic clk = 0; always #25 clk = ~clk;          // 20 MHz, as on the board
  wire  SYS_CLK = clk;
  logic SYS_RESETn = 0;                          // power-on reset = board reset
  logic PSEL = 0, PENABLE = 0, PWRITE = 0; logic [11:0] PADDR = 0; logic [31:0] PWDATA = 0;
  wire [31:0] PRDATA; wire PREADY, PSLVERR;
  logic wdog = 0, dbg = 0;
  wire CPU_CORE_PORESETn = 1'b1;
  wire CPU_CORE_WRMRSTn, CPU_L2_RESETn;

  `include "glue_from_wrapper.svh"
  assign CPU_CORE_WRMRSTn_pc = 1'b1;
  assign CPU_L2_RESETn_pc    = 1'b1;

  megasoc_reset_ctrl #(.ADDR_WIDTH(12)) u_megasoc_reset_ctrl (
    .PCLK(clk), .PRESETn(SYS_RESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE), .PADDR(PADDR), .PWDATA(PWDATA),
    .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .FCLK(clk), .PORESETn(SYS_RESETn),
    .wdog_reset_req_i(wdog), .dbg_reset_req_i(dbg), .lockup_reset_req_i(1'b0),
    .dram_quiesce_ack_i(dram_quiesce_ack), .dram_quiesce_req_o(dram_quiesce_req),
    .rst_ahb_ctrl_n(rst_ahb_ctrl_n_o_from_pss), .rst_apb_ctrl_n(rst_apb_ctrl_n_o_from_pss),
    .rst_dbg_ctrl_n(rst_dbg_ctrl_n_o_from_pss), .sys_reset_req(sys_reset_req_from_pss));

  // the watchdog holds its request until its own reset (WDOGRESn = the APB reset)
  always @(negedge SYS_PRESETn) wdog <= 1'b0;

  integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;
  integer errors = 0, t0 = 0;
  integer n_int_low = 0, n_h_low = 0, n_p_low = 0, len_int = 0, t_int_fall = 0, n_q = 0;
  always @(negedge SYS_RESETn_int) begin n_int_low++; t_int_fall = cyc; $display("  cycle %0d (+%0d): SYS_RESETn_int falls", cyc, cyc - t0); end
  always @(posedge SYS_RESETn_int) begin len_int = cyc - t_int_fall; $display("  cycle %0d (+%0d): SYS_RESETn_int rises (low for %0d cycles)", cyc, cyc - t0, len_int); end
  always @(negedge SYS_HRESETn)    begin n_h_low++; $display("  cycle %0d (+%0d): SYS_HRESETn falls", cyc, cyc - t0); end
  always @(posedge SYS_HRESETn)    $display("  cycle %0d (+%0d): SYS_HRESETn rises", cyc, cyc - t0);
  always @(negedge SYS_PRESETn)    begin n_p_low++; $display("  cycle %0d (+%0d): SYS_PRESETn falls", cyc, cyc - t0); end
  always @(posedge SYS_PRESETn)    $display("  cycle %0d (+%0d): SYS_PRESETn rises", cyc, cyc - t0);
  always @(posedge dram_quiesce_req) begin n_q++; $display("  cycle %0d (+%0d): DRAM quiesce request (acknowledged at once)", cyc, cyc - t0); end
  always @(negedge CPU_CORE_WRMRSTn) $display("  cycle %0d (+%0d): CPU warm reset falls", cyc, cyc - t0);
  always @(posedge CPU_CORE_WRMRSTn) $display("  cycle %0d (+%0d): CPU warm reset rises", cyc, cyc - t0);

  task automatic apb_write(input [11:0] a, input [31:0] d);
    @(posedge clk); #1 PSEL = 1; PWRITE = 1; PADDR = a; PWDATA = d; PENABLE = 0;
    @(posedge clk); #1 PENABLE = 1;
    @(posedge clk); #1 PSEL = 0; PENABLE = 0; PWRITE = 0;
  endtask
  task automatic apb_read(input [11:0] a, output [31:0] d);
    @(posedge clk); #1 PSEL = 1; PWRITE = 0; PADDR = a; PENABLE = 0;
    @(posedge clk); #1 PENABLE = 1;
    @(negedge clk); d = PRDATA;
    @(posedge clk); #1 PSEL = 0; PENABLE = 0;
  endtask
  task automatic expect_status(input [31:0] e, input string what);
    logic [31:0] d; apb_read(12'h004, d);
    if (d !== e) begin errors++; $display("  FAIL %s: RESET_STATUS = %08h, expected %08h", what, d, e); end
    else $display("  ok   %s: RESET_STATUS = %08h", what, d);
  endtask
  task automatic expect_all_released(input string what);
    if (SYS_RESETn_int !== 1 || SYS_HRESETn !== 1 || SYS_PRESETn !== 1 || CPU_CORE_WRMRSTn !== 1 || CPU_L2_RESETn !== 1 || rst_dbg_ctrl_n_o_from_pss !== 1)
      begin errors++; $display("  FAIL %s: a reset is still asserted (int=%b h=%b p=%b cpu=%b l2=%b dbg=%b)", what, SYS_RESETn_int, SYS_HRESETn, SYS_PRESETn, CPU_CORE_WRMRSTn, CPU_L2_RESETn, rst_dbg_ctrl_n_o_from_pss); end
    else $display("  ok   %s: every reset released", what);
  endtask
  task automatic expect_counts(input integer ni, input integer nh, input integer np, input string what);
    if (n_int_low != ni || n_h_low != nh || n_p_low != np) begin errors++; $display("  FAIL %s: reset pulses int/ahb/apb = %0d/%0d/%0d, expected %0d/%0d/%0d", what, n_int_low, n_h_low, n_p_low, ni, nh, np); end
    else $display("  ok   %s: reset pulses int/ahb/apb = %0d/%0d/%0d", what, n_int_low, n_h_low, n_p_low);
    n_int_low = 0; n_h_low = 0; n_p_low = 0;
  endtask
  task automatic mark(input string s); t0 = cyc; $display("== %s (cycle %0d)", s, cyc); endtask

  initial begin
    mark("1. power-on reset released");
    repeat (5) @(posedge clk); #1 SYS_RESETn = 1; t0 = cyc; n_int_low = 0; n_h_low = 0; n_p_low = 0;   // count from the release
    repeat (40) @(posedge clk);
    expect_all_released("after power-on"); expect_status(32'h10, "after power-on (PORESET)");
    expect_counts(1, 0, 0, "power-on: SYS_RESETn_int goes low once more after the release, the AHB and APB resets only rise");
    apb_write(12'h004, 32'h10); repeat (4) @(posedge clk); expect_status(32'h00, "PORESET cleared by writing 1");

    mark("2. software reset, RESET_REQ bit 0");
    apb_write(12'h000, 32'h1); repeat (40) @(posedge clk);
    expect_all_released("after the software reset"); expect_status(32'h01, "SWRESET"); expect_counts(1, 1, 1, "software reset");
    if (n_q != 1) begin errors++; $display("  FAIL: %0d quiesce requests, expected 1", n_q); end
    apb_write(12'h004, 32'h01); repeat (4) @(posedge clk); expect_status(32'h00, "SWRESET cleared");

    mark("3. watchdog reset request (level, held until the APB reset)");
    @(posedge clk); #1 wdog = 1; repeat (40) @(posedge clk);
    expect_all_released("after the watchdog reset"); expect_status(32'h02, "WDOG"); expect_counts(1, 1, 1, "watchdog reset");
    if (wdog !== 0) begin errors++; $display("  FAIL: the watchdog request was not cleared by the APB reset"); end
    apb_write(12'h004, 32'h02); repeat (4) @(posedge clk);

    mark("4. debug reset request held high for 100 cycles");
    @(posedge clk); #1 dbg = 1; repeat (60) @(posedge clk);
    expect_all_released("while the request is still high"); repeat (40) @(posedge clk); #1 dbg = 0; repeat (30) @(posedge clk);
    expect_status(32'h04, "DBG"); expect_counts(1, 1, 1, "held request = one reset");
    apb_write(12'h004, 32'h04); repeat (4) @(posedge clk);

    mark("5. RESET_REQ bits 1 and 2 (register requests for the watchdog and debug causes), bit 3 ignored");
    apb_write(12'h000, 32'h2); repeat (40) @(posedge clk); expect_status(32'h02, "WDOG by register");
    apb_write(12'h000, 32'h4); repeat (40) @(posedge clk); expect_status(32'h06, "DBG by register, WDOG still set");
    apb_write(12'h000, 32'h8); repeat (40) @(posedge clk); expect_status(32'h06, "bit 3 does nothing"); expect_counts(2, 2, 2, "two resets, none for bit 3");
    apb_write(12'h004, 32'h1F); repeat (4) @(posedge clk); expect_status(32'h00, "all causes cleared");

    mark("6. board reset in the middle of a warm reset");
    apb_write(12'h000, 32'h1); repeat (7) @(posedge clk); #7 SYS_RESETn = 0; repeat (3) @(posedge clk); #1 SYS_RESETn = 1; t0 = cyc;
    repeat (40) @(posedge clk);
    expect_all_released("after the board reset"); expect_status(32'h10, "PORESET only");

    $display("== %s: %0d errors", errors ? "TB_RESET_GLUE FAIL" : "TB_RESET_GLUE PASS", errors);
    $finish;
  end
  initial begin #2_000_000; $display("TB_RESET_GLUE FAIL: timeout"); $finish; end
endmodule
