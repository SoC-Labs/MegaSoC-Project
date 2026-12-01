// tb_hpipe.sv, 27 Nov 2026. The AHB side of ahb_qspi_interface (DATA_W = 128) as the flash cache in bypass drives it:
// one transfer per 32-bit word, the word taken from the 128-bit line by address bits [3:2]. The flash is modelled so
// that every word reads back as its own address. A read that returns anything else is reported with the address the
// data really belongs to.
`timescale 1ns/1ps
module tb_hpipe;
  reg HCLK = 0, HRESETn = 0;
  always #25 HCLK = ~HCLK;                       // 20 MHz
  reg  [31:0]  HADDR = 0; reg [1:0] HTRANS = 0; reg HWRITE = 0;
  wire [127:0] HRDATA; wire HREADYOUT, HRESP;
  wire         EN; wire [21:0] QADDR; reg ACK = 0, BUSY = 0; reg [127:0] RDATA = 0;
`ifdef UPSTREAM
  wire SOFT_RESET;
`endif
  ahb_qspi_interface #(.ADDR_W(32), .DATA_W(128)) dut (
    .HCLK(HCLK), .HRESETn(HRESETn), .HADDR(HADDR), .HTRANS(HTRANS), .HWRITE(HWRITE), .HSIZE(3'd2), .HBURST(3'd0),
    .HPROT(4'd0), .HWDATA(128'd0), .HSELx(1'b1), .HRDATA(HRDATA), .HREADY(HREADYOUT), .HREADYOUT(HREADYOUT), .HRESP(HRESP),
    .XIP_ACTIVE(1'b1), .AHB_QSPI_ENABLE(EN), .AHB_QSPI_READ(), .AHB_QSPI_WRITE(), .AHB_QSPI_ADDR_EN(), .AHB_QSPI_N_RW_BYTES(),
    .AHB_QSPI_ADDR(QADDR), .AHB_QSPI_WDATA(), .AHB_QSPI_ENABLE_ACK(ACK), .AHB_QSPI_BUSY(BUSY), .AHB_QSPI_RDATA(RDATA)
`ifdef UPSTREAM
    , .SOFT_RESET(SOFT_RESET)
`endif
  );
  // QSPI controller model: ENABLE -> ACK and BUSY, ACK falls with ENABLE, BUSY for 12 cycles, then the 16-byte line.
  function automatic [31:0] bswap(input [31:0] w); bswap = {w[7:0], w[15:8], w[23:16], w[31:24]}; endfunction
  integer bcnt = 0; reg [21:0] qa = 0; integer fetches = 0;
  always @(posedge HCLK) begin
    if (EN && !ACK && !BUSY) begin ACK <= 1; BUSY <= 1; qa <= QADDR; bcnt <= 12; fetches <= fetches + 1; end
    else begin
      if (!EN) ACK <= 0;
      if (BUSY && !EN) begin
        if (bcnt == 0) begin
          BUSY <= 0;
          RDATA <= {bswap({10'd1, qa[21:4], 4'hC}), bswap({10'd1, qa[21:4], 4'h8}), bswap({10'd1, qa[21:4], 4'h4}), bswap({10'd1, qa[21:4], 4'h0})};
        end else bcnt <= bcnt - 1;
      end
    end
  end
  // AHB master: a list of word reads; gap[i] = idle cycles before transfer i. Transfers without a gap are pipelined.
  reg [31:0] a_q [0:63]; integer g_q [0:63]; integer n_q;
  reg [31:0] dph_addr; reg dph_valid = 0; integer errors = 0, total = 0; string tag;
  integer dph_cycles = 0; string trace = "";
  task automatic run(input string name);
    integer i, g; reg [31:0] got;
    begin
      tag = name; errors = 0; total = 0; fetches = 0; trace = "";
      i = 0;
      while (i < n_q || dph_valid) begin
        // address phase for transfer i (after its idle cycles), data phase of the previous one runs meanwhile
        if (i < n_q && g_q[i] > 0 && !dph_valid) begin HTRANS = 2'b00; @(posedge HCLK); #1; g_q[i] = g_q[i] - 1; end
        else begin
          if (i < n_q && g_q[i] == 0) begin HTRANS = 2'b10; HADDR = a_q[i]; end else begin HTRANS = 2'b00; end
          @(posedge HCLK);
          if (dph_valid) dph_cycles = dph_cycles + 1;
          if (HREADYOUT) begin                    // sampled before the edge's updates
            if (dph_valid) begin
              trace = {trace, (dph_cycles == 1) ? "s" : "F", (dph_addr[3:2] == 3) ? " " : ""}; dph_cycles = 0;
              got = HRDATA[32*dph_addr[3:2] +: 32]; total = total + 1;
              if (got !== {10'd1, dph_addr[21:0]}) begin
                errors = errors + 1;
                $display("  %s: read %06X returned the word of %06X", name, {2'd1, dph_addr[21:0]}, got[23:0]);
              end
            end
            if (HTRANS[1]) begin dph_valid = 1; dph_addr = HADDR; i = i + 1; end else begin dph_valid = 0; if (i < n_q && g_q[i] > 0) g_q[i] = g_q[i] - 1; end
          end
          #1;
        end
      end
      HTRANS = 2'b00;
      $display("%s: %0d word reads, %0d wrong, %0d flash fetches", name, total, errors, fetches);
      if ($test$plusargs("trace")) $display("     per word, F = fetched from the flash, s = answered in one cycle from the old line:  %s", trace);
      repeat (6) @(posedge HCLK);
    end
  endtask
  task automatic quiet_run();
    integer i, g; reg [31:0] got;
    begin
      tag = "R"; errors = 0; total = 0; fetches = 0; trace = "";
      i = 0;
      while (i < n_q || dph_valid) begin
        // address phase for transfer i (after its idle cycles), data phase of the previous one runs meanwhile
        if (i < n_q && g_q[i] > 0 && !dph_valid) begin HTRANS = 2'b00; @(posedge HCLK); #1; g_q[i] = g_q[i] - 1; end
        else begin
          if (i < n_q && g_q[i] == 0) begin HTRANS = 2'b10; HADDR = a_q[i]; end else begin HTRANS = 2'b00; end
          @(posedge HCLK);
          if (dph_valid) dph_cycles = dph_cycles + 1;
          if (HREADYOUT) begin                    // sampled before the edge's updates
            if (dph_valid) begin
              trace = {trace, (dph_cycles == 1) ? "s" : "F", (dph_addr[3:2] == 3) ? " " : ""}; dph_cycles = 0;
              got = HRDATA[32*dph_addr[3:2] +: 32]; total = total + 1;
              if (got !== {10'd1, dph_addr[21:0]}) begin
                errors = errors + 1;
              end
            end
            if (HTRANS[1]) begin dph_valid = 1; dph_addr = HADDR; i = i + 1; end else begin dph_valid = 0; if (i < n_q && g_q[i] > 0) g_q[i] = g_q[i] - 1; end
          end
          #1;
        end
      end
      HTRANS = 2'b00;
      repeat (6) @(posedge HCLK);
    end
  endtask
  task automatic line16(input [31:0] base, input integer start, input integer gap_at);   // 16 words of a 64-byte line
    integer k;
    begin
      for (k = 0; k < 16; k = k + 1) begin a_q[start + k] = base + 4 * k; g_q[start + k] = (k == gap_at) ? 1 : 0; end
    end
  endtask
  task automatic words(input [31:0] base, input integer n, input integer start, input integer gap_at);
    integer k;
    begin
      for (k = 0; k < n; k = k + 1) begin a_q[start + k] = base + 4 * k; g_q[start + k] = (k == gap_at) ? 1 : 0; end
    end
  endtask
  initial begin
    repeat (4) @(posedge HCLK); HRESETn = 1; repeat (4) @(posedge HCLK); #1;
    // A: one CPU cache line = 16 word reads back to back, bus idle before
    n_q = 16; words(32'h0040E680, 16, 0, -1);                                       run("A  one line from an idle bus                  "); #1;
    // B: two lines back to back, no idle cycle anywhere (32 word reads)
    n_q = 32; words(32'h0040E9C0, 16, 0, -1); words(32'h0040E680, 16, 16, -1);      run("B  two lines back to back                     "); #1;
    // C: two lines back to back, ONE idle cycle after the first word of line 1
    n_q = 32; words(32'h0040E9C0, 16, 0, 1);  words(32'h0040E680, 16, 16, -1);      run("C  two lines, 1 idle cycle after word 1       "); #1;
    // D: the same, idle cycle after the second word (even position)
    n_q = 32; words(32'h0040E9C0, 16, 0, 2);  words(32'h0040E680, 16, 16, -1);      run("D  two lines, 1 idle cycle after word 2       "); #1;
    // E: idle cycle after the third word
    n_q = 32; words(32'h0040E9C0, 16, 0, 3);  words(32'h0040E680, 16, 16, -1);      run("E  two lines, 1 idle cycle after word 3       "); #1;
    // F: ONE word read (the last word of the line before), then a line, back to back
    n_q = 17; words(32'h0040E9FC, 1, 0, -1);  words(32'h0040E680, 16, 1, -1);       run("F  one word read, then a line, back to back   "); #1;
    // G: two lines with one idle cycle between them
    n_q = 32; words(32'h0040E9C0, 16, 0, -1); words(32'h0040E680, 16, 16, 0);       run("G  two lines, 1 idle cycle between them       "); #1;
    // R: random word reads (lines in sequence and jumps) with 0 to 2 idle cycles before each read, 40 x 60 reads
    begin : rnd
      integer r, k, seed; reg [31:0] a; integer wrong_all, total_all, quiet;
      seed = 20261127; wrong_all = 0; total_all = 0;
      for (r = 0; r < 40; r = r + 1) begin
        n_q = 60; a = 32'h00400000 + ($urandom(seed) & 32'h000FFFC0);
        for (k = 0; k < 60; k = k + 1) begin
          a_q[k] = a; g_q[k] = ($urandom % 4 == 0) ? ($urandom % 3) : 0;
          a = ($urandom % 9 == 0) ? (32'h00400000 + ($urandom & 32'h000FFFFC)) : a + 4;
        end
        quiet_run(); wrong_all = wrong_all + errors; total_all = total_all + total; #1;
      end
      $display("R  random reads and gaps                      : %0d word reads, %0d wrong", total_all, wrong_all);
    end
    $finish;
  end
  initial begin #400000000; $display("TIMEOUT (bus hung) in %s", tag); $finish; end
endmodule
