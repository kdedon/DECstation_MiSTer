// kmin_scc with ASYNC_ONLY = 0 (the vendored channel whole) against
// ASYNC_ONLY = 1 under the same asynchronous traffic: both must agree on
// every read, rdy and output at every clock. Register writes keep WR4 in
// an asynchronous mode, the clocks off the DPLL and the DPLL out of
// search; everything else is random. Each pass reads RR0-RR15 (through
// the pointer, read images included) on both channels; a directed part
// sends characters through Local Loopback and reads them back.
//   +seed=<n> +accesses=<n>
`timescale 1ns/1ps
`default_nettype none

module tb_scc_async;
  logic clk = 1'b0;
  always #5 clk = !clk;

  logic       hw_reset, pclk_rise, sel, we, ch, dat;
  logic [7:0] wd;
  logic       rdy [2], irq [2];
  logic [7:0] rd [2];
  logic [1:0] txd [2], rts_n [2], dtr_n [2];
  logic [1:0] rxd_r, cts_n, dcd_n, rxc_rise, rxc_fall, rxc_lvl;
  logic       ext_loop;   // RxD from the channel's own TxD, else rxd_r

  // u[0] the full channel, u[1] the asynchronous one
  for (genvar i = 0; i < 2; i++) begin : u
    kmin_scc #(.ASYNC_ONLY(i)) dut (
      .clk, .hw_reset, .pclk_rise, .sel, .we, .ch, .dat, .wd, .rdy(rdy[i]), .rd(rd[i]), .irq(irq[i]),
      .dsel(1'b0), .dwe(1'b0), .ddat(1'b0), .dwd(8'd0), .drdy(),
      .rxd(ext_loop ? txd[i] : rxd_r), .cts_n, .dcd_n, .dsr_n(2'b11), .rxc_rise, .rxc_fall,
      .txd(txd[i]), .rts_n(rts_n[i]), .dtr_n(dtr_n[i])
    );
  end

  int unsigned seed, n_acc, errors, reads, edges, irqs, rx_chars;
  int unsigned rr_reads [16];
  int unsigned pnum, pden, pacc;
  longint unsigned cyc;
  logic [1:0] txd_q;
  logic       irq_q;

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("accesses=%d", n_acc)) n_acc = 20000;
    void'($urandom(seed));
  end

  // PCLK at most one edge in three clocks; slow random modem lines and
  // RTxC; random RxD
  always_ff @(posedge clk) begin
    cyc <= cyc + 1;
    if (pacc + pnum >= pden) begin pacc <= pacc + pnum - pden; pclk_rise <= 1'b1; end
    else begin pacc <= pacc + pnum; pclk_rise <= 1'b0; end
    if ($urandom_range(15) == 0) rxd_r <= 2'($urandom);
    if ($urandom_range(2047) == 0) cts_n <= 2'($urandom);
    if ($urandom_range(2047) == 0) dcd_n <= 2'($urandom);
    rxc_rise <= 2'b00; rxc_fall <= 2'b00;
    if ($urandom_range(7) == 0) begin
      automatic logic [1:0] f = 2'($urandom);
      rxc_rise <= f & ~rxc_lvl;
      rxc_fall <= f & rxc_lvl;
      rxc_lvl  <= rxc_lvl ^ f;
    end
  end

  always_ff @(posedge clk) begin
    txd_q <= txd[0];
    irq_q <= irq[0];
    if (txd[0] != txd_q) edges <= edges + 1;
    if (irq[0] && !irq_q) irqs <= irqs + 1;
    if (cyc > 30 && {rdy[0], txd[0], rts_n[0], dtr_n[0], irq[0]} !== {rdy[1], txd[1], rts_n[1], dtr_n[1], irq[1]}) begin
      errors <= errors + 1;
      if (errors < 10) $display("tb_scc_async: cycle %0d rdy %b txd %b rts %b dtr %b irq %b, async %b %b %b %b %b", cyc,
                                rdy[0], txd[0], rts_n[0], dtr_n[0], irq[0], rdy[1], txd[1], rts_n[1], dtr_n[1], irq[1]);
    end
  end

  task automatic access(input logic w, input logic c, input logic d, input logic [7:0] v,
                        output logic [7:0] r);
    @(negedge clk);
    sel = 1'b1; we = w; ch = c; dat = d; wd = v;
    do @(negedge clk); while (!rdy[0]);
    r = rd[0];
    if (!w) begin
      reads++;
      if (rd[0] !== rd[1]) begin
        errors++;
        if (errors < 10) $display("tb_scc_async: cycle %0d read ch %0d dat %0d ptr %0d: %02x, async %02x",
                                  cyc, c, d, u[0].dut.c_reg, rd[0], rd[1]);
      end
    end
    sel = 1'b0;
    repeat ($urandom_range(3) == 0 ? $urandom_range(40) : 0) @(negedge clk);
  endtask

  task automatic wreg(input logic c, input int r, input logic [7:0] v);
    logic [7:0] x;
    if (r != 0) access(1'b1, c, 1'b0, {2'b00, r >= 8, 3'(r)}, x);
    access(1'b1, c, 1'b0, v, x);
  endtask

  task automatic rreg(input logic c, input int r, output logic [7:0] v);
    logic [7:0] x;
    if (r != 0) access(1'b1, c, 1'b0, {2'b00, r >= 8, 3'(r)}, x);
    access(1'b0, c, 1'b0, 8'h00, v);
    rr_reads[r]++;
  endtask

  task automatic sweep();
    logic [7:0] x;
    for (int c = 0; c < 2; c++)
      for (int r = 0; r < 16; r++) rreg(1'(c), r, x);
  endtask

  // a register value for asynchronous use, biased towards something that runs
  function automatic logic [7:0] val(input int r);
    logic [7:0] v;
    v = 8'($urandom);
    case (r)
      4:  while (v[3:2] == 2'b00) v[3:2] = 2'($urandom);   // stop bits: asynchronous
      11: begin
            if ($urandom_range(1)) v = 8'h56;               // Rx and Tx from the BRG
            if (v[6:5] == 2'b11) v[6:5] = 2'b10;            // not the DPLL
            if (v[4:3] == 2'b11) v[4:3] = 2'b10;
          end
      12: v = 8'($urandom_range(3));
      13: v = 8'h00;
      14: begin
            if ($urandom_range(1)) v = {3'b000, 1'($urandom), 2'b00, 2'b11}; // BRG on PCLK
            if (v[7:5] == 3'd1) v[7:5] = 3'd3;              // no Enter Search
          end
      9:  if ($urandom_range(7) != 0) v[7:6] = 2'b00;     // resets now and then
      default: ;
    endcase
    return v;
  endfunction

  // Local Loopback on one channel: x16, 8 bits, BRG on PCLK; send three
  // characters, then sweep and drain
  task automatic loopback(input logic c);
    logic [7:0] x;
    wreg(c, 9, c ? 8'h80 : 8'h40);
    wreg(c, 4, 8'h44);
    wreg(c, 3, 8'hC1);
    wreg(c, 5, 8'h6A);
    wreg(c, 11, 8'h56);
    wreg(c, 12, 8'h01);
    wreg(c, 13, 8'h00);
    wreg(c, 14, 8'h13);
    wreg(c, 1, 8'h13);
    wreg(c, 15, 8'h42);
    for (int k = 0; k < 3; k++) begin
      do rreg(c, 0, x); while (!x[2]);
      access(1'b1, c, 1'b1, 8'($urandom), x);
    end
    repeat (20000) @(negedge clk);
    sweep();
    for (int k = 0; k < 4; k++) begin
      rreg(c, 0, x);
      if (x[0]) begin access(1'b0, c, 1'b1, 8'h00, x); rx_chars++; end
    end
  endtask

  initial begin
    int r;
    logic c;
    logic [7:0] x;
    sel = 1'b0; we = 1'b0; ch = 1'b0; dat = 1'b0; wd = 8'h00;
    rxd_r = 2'b11; cts_n = 2'b11; dcd_n = 2'b11; rxc_rise = 2'b00; rxc_fall = 2'b00; rxc_lvl = 2'b00;
    ext_loop = 1'b0;
    hw_reset = 1'b1; pacc = 0; cyc = 0; errors = 0; edges = 0; irqs = 0; reads = 0; rx_chars = 0;
    pnum = 1; pden = 3;
    repeat (10) @(negedge clk);
    hw_reset = 1'b0;
    repeat (10) @(negedge clk);
    sweep();
    loopback(1'b1);
    loopback(1'b0);
    for (int i = 0; i < int'(n_acc); i++) begin
      if (i % 2000 == 0) begin
        pden = 3 + $urandom_range(10); pnum = 1;
        ext_loop = $urandom_range(3) == 0;
        sweep();
      end
      c = 1'($urandom);
      r = $urandom_range(15);
      unique case ($urandom_range(9))
        0, 1: access(1'b1, c, 1'b1, 8'($urandom), x);              // data
        2:    access(1'b0, c, 1'b1, 8'h00, x);
        3:    begin                                                // WR0 commands, pointer left at 0
                x = 8'($urandom) & 8'hF8;
                if (x[5:3] == 3'd1) x[5:3] = 3'd0;
                access(1'b1, c, 1'b0, x, x);
              end
        4, 5, 6: if (r != 0 && r != 8) wreg(c, r, val(r));
        default: rreg(c, r, x);
      endcase
      if ($urandom_range(4999) == 0) begin
        repeat (8) @(negedge clk);
        hw_reset = 1'b1;
        repeat (8) @(negedge clk);
        hw_reset = 1'b0;
        repeat (8) @(negedge clk);
      end
    end
    sweep();
    repeat (20) @(negedge clk);
    if (errors == 0 && rx_chars != 0) begin
      $display("PASS tb_scc_async seed %0d: %0d accesses, %0d reads, %0d looped characters, %0d TxD edges, %0d interrupts",
               seed, n_acc, reads, rx_chars, edges, irqs);
      $write("PASS tb_scc_async seed %0d: reads per RR", seed);
      for (int k = 0; k < 16; k++) $write(" %0d", rr_reads[k]);
      $write("\n");
    end else
      $display("FAIL tb_scc_async seed %0d: %0d mismatches, %0d looped characters", seed, errors, rx_chars);
    $finish;
  end
endmodule
`default_nettype wire
