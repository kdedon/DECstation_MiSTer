// kmin_rtc (time update over four clocks, busy meanwhile) against
// kmin_rtc_ref (update in one clock). Both get the same accesses on the
// same clocks, never while the update runs, and never on the clock the
// reference updates (there a write and the update race either way). Times
// near every rollover, both formats, 12 and 24 hours, leap years, values
// out of range. Then, without the reference, the host side: nv_chg on CPU
// writes, host writes of A, B and NVRAM, and the time seed in both formats
// and both hour modes.
//   +seed=<n> +seconds=<n>
`timescale 1ns/1ps
`default_nettype none

module tb_rtc;
  logic clk = 1'b0;
  always #5 clk = !clk;

  logic       rst_n, reset_n, tick, sel, we, busy, irq, r_irq;
  logic [5:0] addr;
  logic [7:0] wd, rd, r_rd;
  logic       h_we = 1'b0, h_seed = 1'b0, nv_chg, cmp_on = 1'b1;
  logic [5:0] h_addr = 6'd0;
  logic [7:0] h_wd = 8'd0, h_rd;
  logic [47:0] h_time = '0;

  kmin_rtc dut (
    .clk, .rst_n, .reset_n, .tick, .sel, .we, .addr, .wd, .busy, .rd, .irq, .dbg(),
    .h_we, .h_addr, .h_wd, .h_rd, .h_seed, .h_time, .nv_chg
  );
  kmin_rtc_ref ref_rtc (
    .clk, .rst_n, .reset_n, .tick, .sel, .we, .addr, .wd, .rd(r_rd), .irq(r_irq)
  );

  int unsigned seed, n_sec, errors, reads, updates, waits;
  longint unsigned cyc;

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("seconds=%d", n_sec)) n_sec = 400;
    void'($urandom(seed));
  end

  always_ff @(posedge clk) begin
    cyc  <= cyc + 1;
    tick <= !tick;
    if (ref_rtc.wrap) updates <= updates + 1;
    if (sel && !we && cmp_on) begin
      reads <= reads + 1;
      if (rd !== r_rd) begin
        errors <= errors + 1;
        if (errors < 10) $display("tb_rtc: cycle %0d register %0d: %02x, reference %02x",
                                  cyc, addr, rd, r_rd);
      end
    end
    if (irq !== r_irq && cmp_on) begin
      errors <= errors + 1;
      if (errors < 10) $display("tb_rtc: cycle %0d irq %b, reference %b", cyc, irq, r_irq);
    end
  end

  // one access, on a clock where the update neither runs nor starts
  task automatic access(input logic w, input logic [5:0] a, input logic [7:0] v);
    @(negedge clk);
    while (busy || ref_rtc.wrap) begin waits++; @(negedge clk); end
    sel = 1'b1; we = w; addr = a; wd = v;
    @(negedge clk);
    sel = 1'b0;
  endtask

  function automatic logic [7:0] fmt(input int v, input logic bin);
    return bin ? 8'(v) : 8'((v / 10) * 16 + v % 10);
  endfunction

  // a time just before a rollover, or anything
  task automatic set_time();
    logic bin, h24;
    logic [7:0] b;
    int hr;
    bin = 1'($urandom);
    h24 = 1'($urandom);
    b = {$urandom_range(7) == 0, 1'($urandom), 1'($urandom), 1'($urandom), 1'b0, bin, h24, 1'b0};
    access(1'b1, 6'd11, b);
    access(1'b1, 6'd0, $urandom_range(7) == 0 ? 8'($urandom) : fmt(55 + $urandom_range(4), bin));
    access(1'b1, 6'd2, $urandom_range(7) == 0 ? 8'($urandom) : fmt($urandom_range(1) ? 59 : $urandom_range(59), bin));
    if (h24) hr = $urandom_range(1) ? 23 : $urandom_range(23);
    else     hr = $urandom_range(1) ? 11 + $urandom_range(1) : 1 + $urandom_range(11);
    access(1'b1, 6'd4, $urandom_range(7) == 0 ? 8'($urandom)
                     : (h24 ? fmt(hr, bin) : {1'($urandom), 7'(fmt(hr, bin))}));
    access(1'b1, 6'd6, $urandom_range(7) == 0 ? 8'($urandom) : fmt(1 + $urandom_range(6), bin));
    access(1'b1, 6'd7, $urandom_range(7) == 0 ? 8'($urandom) : fmt(28 + $urandom_range(3), bin));
    access(1'b1, 6'd8, $urandom_range(7) == 0 ? 8'($urandom) : fmt($urandom_range(1) ? 2 : 1 + $urandom_range(11), bin));
    access(1'b1, 6'd9, $urandom_range(7) == 0 ? 8'($urandom) : fmt($urandom_range(1) ? 99 : $urandom_range(99), bin));
    // alarm now and then
    if ($urandom_range(1)) begin
      access(1'b1, 6'd1, 8'hC0);
      access(1'b1, 6'd3, 8'hC0);
      access(1'b1, 6'd5, 8'hC0);
    end
  endtask

  int unsigned chg;
  always_ff @(posedge clk) if (nv_chg) chg <= chg + 1;

  task automatic check(input string what, input logic [7:0] got, input logic [7:0] want);
    if (got !== want) begin
      errors++;
      $display("tb_rtc: %s: %02x, expected %02x", what, got, want);
    end
  endtask

  task automatic cpu_read(input logic [5:0] a, output logic [7:0] v);
    @(negedge clk);
    while (busy) @(negedge clk);
    sel = 1'b1; we = 1'b0; addr = a;
    #1 v = rd;
    @(negedge clk);
    sel = 1'b0;
  endtask

  task automatic host_wr(input logic [5:0] a, input logic [7:0] v);
    @(negedge clk);
    h_we = 1'b1; h_addr = a; h_wd = v;
    @(negedge clk);
    h_we = 1'b0;
  endtask

  task automatic seed_and_check(input logic [7:0] b, input int h, input logic [7:0] want_h,
                                input logic [7:0] want_d, input logic [7:0] want_y);
    logic [7:0] v;
    host_wr(6'd11, b);
    @(negedge clk);
    h_time = {8'd2, 8'd29, 8'd3, 8'(h), 8'd6, 8'd5};
    h_seed = 1'b1;
    @(negedge clk);
    h_seed = 1'b0;
    cpu_read(6'd4, v); check($sformatf("seeded hour %0d, B %02x", h, b), v, want_h);
    cpu_read(6'd7, v); check($sformatf("seeded date, B %02x", b), v, want_d);
    cpu_read(6'd9, v); check($sformatf("seeded year, B %02x", b), v, want_y);
    cpu_read(6'd6, v); check("seeded day of the week", v, 8'd3);
  endtask

  task automatic host_side();
    logic [7:0] v, m0;
    int unsigned c0;
    cmp_on = 1'b0;
    access(1'b1, 6'd10, 8'h70);            // divider held: no updates from here on
    repeat (10) @(negedge clk);
    // nv_chg: a changed NVRAM byte, A or B; not the same value, not the time
    access(1'b1, 6'd30, 8'h11);
    repeat (3) @(negedge clk);
    c0 = chg;
    access(1'b1, 6'd30, 8'h11);
    access(1'b1, 6'd3, 8'h22);
    access(1'b1, 6'd0, 8'h33);
    repeat (3) @(negedge clk);
    if (chg != c0) begin errors++; $display("tb_rtc: nv_chg on an unchanged or time byte"); end
    access(1'b1, 6'd30, 8'h12);
    access(1'b1, 6'd63, 8'h99);
    access(1'b1, 6'd11, 8'h02);
    repeat (3) @(negedge clk);
    if (chg != c0 + 3) begin errors++; $display("tb_rtc: nv_chg %0d, expected 3", chg - c0); end
    // host writes: A, B (format bits only), NVRAM; the time and C, D untouched
    cpu_read(6'd2, m0);
    host_wr(6'd10, 8'hA6);
    host_wr(6'd11, 8'hFF);
    host_wr(6'd40, 8'h5A);
    host_wr(6'd2, 8'h77);
    h_addr = 6'd10; #1 check("h_rd A", h_rd, 8'h26);
    h_addr = 6'd11; #1 check("h_rd B", h_rd, 8'h07);
    h_addr = 6'd40; #1 check("h_rd byte 40", h_rd, 8'h5A);
    h_addr = 6'd30; #1 check("h_rd byte 30", h_rd, 8'h12);
    cpu_read(6'd40, v); check("byte 40", v, 8'h5A);
    cpu_read(6'd2, v);  check("minutes after a host write to 2", v, m0);
    cpu_read(6'd11, v); check("B", v, 8'h07);
    // seed: binary 24 hours, BCD 24 hours, BCD 12 hours (PM, midnight, noon)
    seed_and_check(8'h06, 13, 8'd13, 8'd29, 8'd72);
    seed_and_check(8'h02, 13, 8'h13, 8'h29, 8'h72);
    seed_and_check(8'h00, 13, 8'h81, 8'h29, 8'h72);
    seed_and_check(8'h00, 0,  8'h12, 8'h29, 8'h72);
    seed_and_check(8'h00, 12, 8'h92, 8'h29, 8'h72);
    seed_and_check(8'h04, 23, 8'h8B, 8'd29, 8'd72);
  endtask

  initial begin
    chg = 0;
    sel = 1'b0; we = 1'b0; addr = 6'd0; wd = 8'h00; tick = 1'b0;
    rst_n = 1'b0; reset_n = 1'b1; cyc = 0; errors = 0; reads = 0; updates = 0; waits = 0;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    access(1'b1, 6'd10, 8'h20 | 8'($urandom_range(15)));   // running, some periodic rate
    set_time();
    while (updates < n_sec) begin
      int k;
      k = $urandom_range(99);
      if (k < 2) set_time();
      else if (k < 4) access(1'b1, 6'd10, {1'b0, 3'b010, 4'($urandom)});
      else if (k < 70) access(1'b0, 6'($urandom_range(13)), 8'h00);
      else if (k < 75) access(1'b0, 6'($urandom), 8'h00);
      else if (k < 78) access(1'b1, 6'd14 + 6'($urandom_range(49)), 8'($urandom));
      else repeat ($urandom_range(2000)) @(negedge clk);
    end
    // every register at the end
    for (int r = 0; r < 64; r++) access(1'b0, 6'(r), 8'h00);
    host_side();
    if (errors == 0)
      $display("PASS tb_rtc seed %0d: %0d updates, %0d reads, %0d accesses held by the update",
               seed, updates, reads, waits);
    else
      $display("FAIL tb_rtc seed %0d: %0d mismatches", seed, errors);
    $finish;
  end
endmodule
`default_nettype wire
