// kmin_scc (the chip on a clock enable, accesses held until rdy) against
// kmin_scc_ref (every clock, one access per sel clock). The reference sees
// each access, PCLK edge and pin sample on the clock the chip takes it, so
// both must agree on every read and on every output at every clock.
// Random register traffic in every mode, fast PCLK, small time constants;
// then WR7' and extended read on channel A.
//   +seed=<n> +accesses=<n>
`timescale 1ns/1ps
`default_nettype none

module tb_scc #(parameter bit ASYNC_ONLY = 1'b1);
  logic clk = 1'b0;
  always #5 clk = !clk;

  logic       hw_reset, pclk_rise, sel, we, ch, dat, rdy, irq, r_irq;
  logic [7:0] wd, rd, r_rd;
  logic [1:0] rxd, txd, rts_n, dtr_n, r_txd, r_rts_n, r_dtr_n;

  kmin_scc #(.ASYNC_ONLY(ASYNC_ONLY)) dut (
    .clk, .hw_reset, .pclk_rise, .sel, .we, .ch, .dat, .wd, .rdy, .rd, .irq,
    .dsel(1'b0), .dwe(1'b0), .ddat(1'b0), .dwd(8'd0), .drdy(),
    .rxd, .cts_n(2'b11), .dcd_n(2'b11), .dsr_n(2'b11), .rxc_rise(2'b00), .rxc_fall(2'b00),
    .txd, .rts_n, .dtr_n
  );

  // the reference, on the clocks the chip steps with something to do
  logic r_sel;
  assign r_sel = dut.ce && dut.c_go;
  kmin_scc_ref #(.ASYNC_ONLY(ASYNC_ONLY)) ref_scc (
    .clk, .hw_reset(dut.ce && dut.c_hw), .pclk_rise(dut.ce && dut.c_pclk), .ds_rise(dut.ce && dut.c_dsr), .step(dut.ce),
    .sel(r_sel), .we, .ch, .dat, .wd, .rd(r_rd), .irq(r_irq),
    .rxd(dut.c_rxd), .cts_n(2'b11), .dcd_n(2'b11), .rxc_rise(2'b00), .rxc_fall(2'b00),
    .txd(r_txd), .rts_n(r_rts_n), .dtr_n(r_dtr_n)
  );

  int unsigned seed, n_acc, errors, reads, lat_min, lat_max, edges, irqs;
  logic [1:0] txd_q;
  longint unsigned p_in, p_taken;   // PCLK edges given, taken by the chip
  logic irq_q;
  int unsigned pnum, pden, pacc;
  longint unsigned cyc;
  logic [7:0] want [$];

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("accesses=%d", n_acc)) n_acc = 20000;
    void'($urandom(seed));
  end

  // PCLK: at most one edge in three clocks
  always_ff @(posedge clk) begin
    cyc <= cyc + 1;
    if (pacc + pnum >= pden) begin pacc <= pacc + pnum - pden; pclk_rise <= 1'b1; end
    else begin pacc <= pacc + pnum; pclk_rise <= 1'b0; end
    if ($urandom_range(15) == 0) rxd <= 2'($urandom);
  end

  // the reference's read on the clock it takes the access; the chip's at rdy
  always_ff @(posedge clk) begin
    if (r_sel && !we) want.push_back(r_rd);
    if (pclk_rise) p_in <= p_in + 1;
    if (dut.ce && dut.c_pclk) p_taken <= p_taken + 1;
    txd_q <= txd;
    irq_q <= irq;
    if (txd != txd_q) edges <= edges + 1;
    if (irq && !irq_q) irqs <= irqs + 1;
    if (rdy && !we) begin
      reads <= reads + 1;
      if (want.size() == 0) begin $display("FAIL tb_scc: read with no reference"); $finish; end
      if (rd !== want[0]) begin
        errors <= errors + 1;
        if (errors < 10) $display("tb_scc: cycle %0d read ch %0d dat %0d: %02x, reference %02x",
                                  cyc, ch, dat, rd, want[0]);
      end
      void'(want.pop_front());
    end
    if (cyc > 30 && {txd, rts_n, dtr_n, irq} !== {r_txd, r_rts_n, r_dtr_n, r_irq}) begin
      errors <= errors + 1;
      if (errors < 10) $display("tb_scc: cycle %0d outputs %b %b %b %b, reference %b %b %b %b",
                                cyc, txd, rts_n, dtr_n, irq, r_txd, r_rts_n, r_dtr_n, r_irq);
    end
  end

  // TrC: /DS falls at least 7 PCLK after it rose, so eight rises from one
  // access to the next, reads included
  int unsigned gap = 99, short_gaps = 0, rr = 0;
  logic last_rd = 1'b0;
  always_ff @(posedge clk) if (dut.ce) begin
    if (dut.c_hw) gap <= 99;
    else if (dut.c_go) begin
      if (gap + 1 < 8) begin
        short_gaps <= short_gaps + 1;
        if (short_gaps < 5) $display("tb_scc: access %0d PCLK rises after the last", gap + 1);
      end
      if (!dut.c_we && last_rd) rr <= rr + 1;
      last_rd <= !dut.c_we;
      gap <= 0;
    end else if (dut.c_pclk && gap < 99) gap <= gap + 1;
  end

  task automatic access(input logic w, input logic c, input logic d, input logic [7:0] v);
    int unsigned n;
    @(negedge clk);
    sel = 1'b1; we = w; ch = c; dat = d; wd = v;
    n = 0;
    do begin @(negedge clk); n++; end while (!rdy);
    if (n < lat_min) lat_min = n;
    if (n > lat_max) lat_max = n;
    sel = 1'b0;
    repeat ($urandom_range(3) == 0 ? $urandom_range(40) : 0) @(negedge clk);
  endtask

  task automatic wreg(input int r, input logic [7:0] v);
    access(1'b1, 1'b1, 1'b0, {2'b00, r >= 8, 3'(r)});
    access(1'b1, 1'b1, 1'b0, v);
  endtask

  // channel A register r with extended read on
  task automatic ext_chk(input int r, input logic [7:0] v);
    access(1'b1, 1'b1, 1'b0, {2'b00, r >= 8, 3'(r)});
    access(1'b0, 1'b1, 1'b0, 8'h00);
    if (rd !== v) begin errors++; $display("tb_scc: extended RR%0d %02x, want %02x", r, rd, v); end
  endtask

  // a register value biased towards something that runs
  function automatic logic [7:0] val(input int r);
    logic [7:0] v;
    v = 8'($urandom);
    case (r)
      4:  if ($urandom_range(1)) v[3:2] = 2'b01;          // often asynchronous
      11: if ($urandom_range(1)) v = 8'h56;               // Rx and Tx from the BRG
      12: v = 8'($urandom_range(3));
      13: v = 8'h00;
      14: if ($urandom_range(1)) v = {3'b000, 1'($urandom), 2'b00, 2'b11}; // BRG on PCLK
      9:  if ($urandom_range(7) != 0) v[7:6] = 2'b00;     // resets now and then
      default: ;
    endcase
    return v;
  endfunction

  initial begin
    int r;
    logic c;
    sel = 1'b0; we = 1'b0; ch = 1'b0; dat = 1'b0; wd = 8'h00; rxd = 2'b11;
    hw_reset = 1'b1; pacc = 0; cyc = 0; p_in = 0; p_taken = 0; errors = 0; edges = 0; irqs = 0; reads = 0; lat_min = 99; lat_max = 0;
    pnum = 1; pden = 3;
    repeat (10) @(negedge clk);
    hw_reset = 1'b0;
    repeat (10) @(negedge clk);
    for (int i = 0; i < int'(n_acc); i++) begin
      if (i % 2000 == 0) begin pden = 3 + $urandom_range(10); pnum = 1; end
      c = 1'($urandom);
      r = $urandom_range(15);
      unique case ($urandom_range(9))
        0, 1: access(1'b1, c, 1'b1, 8'($urandom));                 // data
        2:    access(1'b0, c, 1'b1, 8'h00);
        3:    access(1'b1, c, 1'b0, 8'($urandom));                 // WR0 at random
        4, 5, 6: begin                                             // a register
          access(1'b1, c, 1'b0, {2'b00, r >= 8, 3'(r)});
          access(1'b1, c, 1'b0, val(r));
        end
        default: begin
          access(1'b1, c, 1'b0, {2'b00, r >= 8, 3'(r)});
          access(1'b0, c, 1'b0, 8'h00);
        end
      endcase
      // now and then a hardware reset, with the bus quiet around it
      if ($urandom_range(4999) == 0) begin
        repeat (8) @(negedge clk);
        hw_reset = 1'b1;
        repeat (8) @(negedge clk);
        hw_reset = 1'b0;
        repeat (8) @(negedge clk);
      end
    end
    // WR7' on channel A: extended read, and WR7 itself untouched
    repeat (8) @(negedge clk);
    hw_reset = 1'b1;
    repeat (8) @(negedge clk);
    hw_reset = 1'b0;
    repeat (8) @(negedge clk);
    begin
      logic [7:0] f7;
      f7 = dut.u_cha.wr[7];
      wreg(15, 8'h01);
      wreg(7, 8'hFF);
      repeat (200) @(negedge clk);   // past the write's landing
      ext_chk(14, 8'h57);
      wreg(4, 8'h48);  ext_chk(4, 8'h48);
      wreg(3, 8'hC0);  ext_chk(9, 8'hC0);
      wreg(10, 8'h80); ext_chk(11, 8'h80);
      wreg(5, 8'h60);  ext_chk(5, 8'h60);
      if (dut.u_cha.wr[7] !== f7) begin errors++; $display("tb_scc: WR7' write reached WR7"); end
      wreg(15, 8'h00);
      wreg(7, 8'h7E);
      repeat (200) @(negedge clk);
      if (dut.u_cha.wr[7] !== 8'h7E) begin errors++; $display("tb_scc: WR7 not written"); end
      ext_chk(14, 8'h57);
      wreg(15, 8'h01);
      wreg(7, 8'h00);
      access(1'b1, 1'b1, 1'b0, 8'h04);
      access(1'b0, 1'b1, 1'b0, 8'h00);
      if (rd[3]) begin errors++; $display("tb_scc: RR4 %02x is not RR0 with extended read off", rd); end
    end

    repeat (20) @(negedge clk);
    if (p_in - p_taken > 2) begin   // two may still be on their way
      errors++;
      $display("tb_scc: %0d PCLK edges, %0d taken", p_in, p_taken);
    end
    if (short_gaps != 0 || rr == 0) begin
      errors++;
      $display("tb_scc: %0d accesses inside TrC, %0d reads after a read", short_gaps, rr);
    end
    if (errors == 0 && want.size() == 0)
      $display("PASS tb_scc ASYNC_ONLY=%0d seed %0d: %0d accesses, %0d reads, %0d TxD edges, %0d interrupts, latency %0d-%0d clocks",
               ASYNC_ONLY, seed, n_acc, reads, edges, irqs, lat_min, lat_max);
    else
      $display("FAIL tb_scc ASYNC_ONLY=%0d seed %0d: %0d mismatches", ASYNC_ONLY, seed, errors);
    $finish;
  end
endmodule
`default_nettype wire
