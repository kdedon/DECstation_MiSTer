// kmin_scc under the KN02-BA ROM's 3/scc/int on line 0: the ROM's SCC1
// accesses (sccint.hex, from a bench run's I/O log), spaced as the ROM made
// them. Each line: gap in clocks [47:16], check [15:12], we [10], ch [9],
// dat [8], data [7:0]. Checks, as the ROM's table: after Send Abort RR0 D6
// set (1) and channel A's Ext IP alone with irq (2); after Reset Tx
// Underrun/EOM and WR1 = 0, with no Reset Ext/Status, RR0 D6 clear (3) and
// nothing pending (4).
`timescale 1ns/1ps
`default_nettype none

module tb_sccint;
  logic clk = 1'b0;
  always #5 clk = !clk;

  logic       pclk_rise, sel, we, ch, dat, rdy, irq;
  logic [7:0] wd, rd;
  logic [1:0] txd, rts_n, dtr_n;

  // the board's modem pins: channel B's /CTS, /DCD and /DSR low
  kmin_scc dut (
    .clk, .hw_reset(1'b0), .pclk_rise, .sel, .we, .ch, .dat, .wd, .rdy, .rd, .irq, .dbg_int(),
    .dsel(1'b0), .dwe(1'b0), .ddat(1'b0), .dwd(8'd0), .drdy(),
    .rxd(txd), .cts_n(2'b10), .dcd_n(2'b10), .dsr_n(2'b10), .rxc_rise(2'b00), .rxc_fall(2'b00),
    .txd, .rts_n, .dtr_n
  );

  // PCLK 7.3728 MHz at 100 MHz, as kmin_ioasic
  int unsigned pacc = 0;
  always_ff @(posedge clk) begin
    pclk_rise <= pacc + 1152 >= 15625;
    pacc <= pacc + 1152 >= 15625 ? pacc + 1152 - 15625 : pacc + 1152;
  end

  logic [47:0] vec [512];
  int errors = 0, checks = 0;

  task automatic check(input int tag, input logic [7:0] r);
    logic ok;
    case (tag)
      1: ok = r[6];
      2: ok = r[5:3] == 3'b001 && irq;
      3: ok = !r[6];
      4: ok = r[5:3] == 3'b000 && !irq;
      default: ok = 1'b1;
    endcase
    checks++;
    if (!ok) begin
      errors++;
      $display("tb_sccint: check %0d read %02x irq %0d", tag, r, irq);
    end
  endtask

  initial begin
    for (int i = 0; i < 512; i++) vec[i] = 48'hFFFF_FFFF_FFFF;
    $readmemh("sccint.hex", vec);
    sel = 1'b0; we = 1'b0; ch = 1'b0; dat = 1'b0; wd = 8'h00;
    repeat (100) @(posedge clk);
    for (int i = 0; i < 512 && vec[i] != 48'hFFFF_FFFF_FFFF; i++) begin
      repeat (vec[i][47:16]) @(posedge clk);
      we <= vec[i][10]; ch <= vec[i][9]; dat <= vec[i][8]; wd <= vec[i][7:0]; sel <= 1'b1;
      do @(posedge clk); while (!rdy);
      sel <= 1'b0;
      if (!vec[i][10]) check(int'(vec[i][15:12]), rd);
    end
    if (errors == 0 && checks > 0)
      $display("PASS sccint (KN02-BA ROM 3/scc/int line 0 against kmin_scc)");
    else
      $display("FAIL sccint: %0d of the ROM's checks", errors);
    $finish;
  end
endmodule
