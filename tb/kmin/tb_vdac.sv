// kn01_vdac against a model of its registers (and the whole entries it
// gives the picture): colour map, overlay map,
// address and component order, read mask, two clocks per access.
`timescale 1ns/1ps
`default_nettype none

module tb_vdac;
  logic clk = 1'b0, rst_n = 1'b0, sel = 1'b0, we = 1'b0, rdy;
  logic [2:0] addr;
  logic [7:0] wd, rd, pal_wa, mask;
  logic       pal_we, ovl_we;
  logic [23:0] pal_wd;
  int errors = 0, n = 0;

  kn01_vdac dut (.*);

  always #5 clk = ~clk;

  task automatic acc(input logic w, input logic [2:0] a, input logic [7:0] d, output logic [7:0] r);
    int t = 0;
    @(negedge clk); sel = 1'b1; we = w; addr = a; wd = d;
    do begin @(posedge clk); t++; end while (!rdy);
    #1 r = rd;
    if (t != 2) begin $display("FAIL access took %0d clocks", t); errors++; end
    @(negedge clk); sel = 1'b0;
  endtask
  task automatic wr(input logic [2:0] a, input logic [7:0] d);
    logic [7:0] r; acc(1'b1, a, d, r);
  endtask
  task automatic expect_rd(input logic [2:0] a, input logic [7:0] e, input string what);
    logic [7:0] r; acc(1'b0, a, 8'd0, r); n++;
    if (r !== e) begin $display("FAIL %s: reg %0d read %h want %h", what, a, r, e); errors++; end
  endtask

  logic [7:0] cmap [256][3];
  logic [7:0] omap [16][3];

  // the picture's copy: whole entries as written
  logic [23:0] pcopy [256];
  logic [23:0] ocopy [16];
  int          n_pw = 0, n_ow = 0;
  always @(posedge clk) begin
    if (pal_we) begin pcopy[pal_wa] = pal_wd; n_pw++; end
    if (ovl_we) begin ocopy[pal_wa[3:0]] = pal_wd; n_ow++; end
  end

  initial begin
    repeat (3) @(posedge clk); rst_n = 1'b1;
    // the whole colour map, then the overlay map, through the write address
    wr(3'd0, 8'd0);
    for (int i = 0; i < 256; i++) for (int c = 0; c < 3; c++) begin
      cmap[i][c] = 8'(i * 7 + c * 85 + 3); wr(3'd1, cmap[i][c]);
    end
    wr(3'd4, 8'd0);
    for (int i = 0; i < 16; i++) for (int c = 0; c < 3; c++) begin
      omap[i][c] = 8'(i * 13 + c * 51 + 1); wr(3'd5, omap[i][c]);
    end
    wr(3'd2, 8'h5A);
    expect_rd(3'd2, 8'h5A, "read mask");
    if (mask != 8'h5A) begin $display("FAIL mask output %h", mask); errors++; end
    if (n_pw != 256 || n_ow != 16) begin $display("FAIL entries out: %0d, %0d", n_pw, n_ow); errors++; end
    for (int i = 0; i < 256; i++)
      if (pcopy[i] !== {cmap[i][0], cmap[i][1], cmap[i][2]}) begin
        $display("FAIL colour entry %0d out: %h", i, pcopy[i]); errors++;
      end
    for (int i = 0; i < 16; i++)
      if (ocopy[i] !== {omap[i][0], omap[i][1], omap[i][2]}) begin
        $display("FAIL overlay entry %0d out: %h", i, ocopy[i]); errors++;
      end
    // read back through the read address, from an entry in the middle
    wr(3'd3, 8'd200);
    expect_rd(3'd3, 8'd200, "read address");
    for (int i = 200; i < 256; i++) for (int c = 0; c < 3; c++)
      expect_rd(3'd1, cmap[i][c], "colour map");
    expect_rd(3'd0, 8'd0, "address wraps");
    wr(3'd7, 8'd3);
    for (int i = 3; i < 16; i++) for (int c = 0; c < 3; c++)
      expect_rd(3'd5, omap[i][c], "overlay map");
    // writing the address starts at red again
    wr(3'd0, 8'd9); wr(3'd1, 8'hEE);
    wr(3'd3, 8'd9);
    expect_rd(3'd1, 8'hEE, "red after address write");
    expect_rd(3'd1, cmap[9][1], "green kept");
    // reading the address starts at red again
    expect_rd(3'd0, 8'd9, "address mid-entry");
    expect_rd(3'd1, 8'hEE, "red after address read");
    expect_rd(3'd6, 8'd0, "register 6");
    if (errors == 0) $display("PASS kn01_vdac: %0d reads (colour map, overlay, address order, mask, entries out)", n);
    else             $display("FAIL kn01_vdac: %0d errors", errors);
    $finish;
  end
endmodule

`default_nettype wire
