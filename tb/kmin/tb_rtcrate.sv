// RTC periodic interrupt through the IOASIC on the 100 MHz clock, CPU
// accesses taken on the Authentic clock enable (1/3): the PF period in
// clocks against real time, and every period seen by a handler that reads
// C a fixed time after the interrupt (+lat_us, default 1000). Rate select
// 1 (256 Hz) and 6 (1024 Hz). A late handler (+lat_us beyond a period)
// merges periods, as the DS1287 does: then the counts are only printed.
//   +periods=<n per rate> +lat_us=<n>
`timescale 1ns/1ps
`default_nettype none
module tb_rtcrate;
  logic clk = 1'b0;
  always #5 clk = ~clk;   // 100 MHz
  logic rst_n = 1'b0;

  logic        req = 1'b0, we = 1'b0, ack, irq, take, take_next;
  logic [21:2] addr = '0;
  logic [31:0] wdata = '0, rdata;

  r3000_throttle u_thr (.clk, .num(8'd1), .den(8'd3), .ce(take), .ce_next(take_next));

  kmin_ioasic dut (
    .clk, .rst_n, .req_i(req), .we_i(we), .addr_i(addr), .be_i(4'hF), .wdata_i(wdata), .take, .ack, .rdata, .irq,
    .timeout_irq(1'b0), .lance_rst_n(1'b0),
    .sb_sel(), .sb_id(), .sb_atn(), .sb_ack(), .sb_dout(), .sb_rst(), .sb_drop(),
    .sb_sel_done(1'b0), .sb_sel_ok(1'b0), .sb_bsy(1'b0), .sb_req(1'b0), .sb_phase(3'd0), .sb_din(8'd0),
    .dbg_asc_cmds(), .dbg_asc_regs(), .dbg_asc_tc(), .dbg_asc_cfg(), .dbg_asc_err(), .dbg_dma_ptr(),
    .dbg_dma_next(), .dbg_csr(), .dbg_sir(), .dbg_simr(), .dbg_dma(), .dbg_scc1_cnt(), .dbg_scc1_last(),
    .dbg_scc_tptr(), .dbg_scc_dcnt(), .dbg_scc0_cnt(), .dbg_rtc(), .dbg_s1int(), .dbg_s1arx(),
    .rtc_h_we(1'b0), .rtc_h_addr(6'd0), .rtc_h_wd(8'd0), .rtc_h_rd(), .rtc_h_seed(1'b0), .rtc_h_time(48'd0),
    .rtc_nv_chg(),
    .dma_req(), .dma_we(), .dma_pa(), .dma_be(), .dma_wdata(), .dma_ack(1'b0), .dma_rdata(32'd0),
    .net_tx_valid(), .net_tx_data(), .net_tx_last(), .net_tx_abort(), .net_tx_ready(1'b1),
    .net_rx_valid(1'b0), .net_rx_data(8'd0), .net_rx_last(1'b0), .net_rx_ready(),
    .scc0_rxd(2'b11), .scc0_txd(), .scc1_rxd(2'b11), .scc1_txd(), .leds()
  );

  longint cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  // PF sets inside the RTC, with the clock of each
  longint n_pf = 0, t_first = 0, t_last = 0, dmin = 0, dmax = 0;
  always @(posedge clk) if (dut.u_rtc.pf_set) begin
    if (n_pf > 0) begin
      longint d = cyc - t_last;
      if (n_pf == 1 || d < dmin) dmin = d;
      if (n_pf == 1 || d > dmax) dmax = d;
    end else t_first = cyc;
    t_last = cyc;
    n_pf++;
  end

  // one access, started on a take clock, ended on the take clock after ack
  task automatic acc(input logic w, input logic [21:2] a, input logic [31:0] d, output logic [31:0] r);
    do @(posedge clk); while (!take);
    req <= 1'b1; we <= w; addr <= a; wdata <= d;
    do @(posedge clk); while (!(ack && take));
    r = rdata;
    req <= 1'b0;
  endtask

  localparam logic [21:2] CSR = 20'((1 << 18 | 32'h100) >> 2), SIMR = 20'((1 << 18 | 32'h120) >> 2);
  function automatic logic [21:2] rtc(input int r); return 20'((8 << 18 | r << 2) >> 2); endfunction

  int errors = 0;
  initial begin
    int periods, lat_us;
    logic [31:0] r;
    if (!$value$plusargs("periods=%d", periods)) periods = 40;
    if (!$value$plusargs("lat_us=%d", lat_us)) lat_us = 1000;
    repeat (20) @(posedge clk);
    rst_n <= 1'b1;
    repeat (100) @(posedge clk);
    acc(1, CSR, 32'h0000_0F00, r);      // device resets released
    acc(1, SIMR, 32'h0000_0020, r);     // RTC
    for (int k = 0; k < 2; k++) begin
      int rs = k == 0 ? 1 : 6;
      longint off, want = rs == 1 ? 390625 : 97656, rate = rs == 1 ? 256 : 1024, n_irq = 0, n_pf0, t0;
      acc(1, rtc(11), 32'h80, r);        // SET while configuring
      acc(1, rtc(10), 32'h20 | rs, r);   // 32.768 kHz, rate
      acc(1, rtc(11), 32'h42, r);        // PIE, binary, 24 hours
      acc(0, rtc(12), 0, r);
      n_pf = 0;
      t0 = cyc;
      while (n_pf < periods) begin
        @(posedge clk);
        if (irq) begin
          repeat (lat_us * 100) @(posedge clk);
          acc(0, rtc(12), 0, r);
          if (r[7]) n_irq++;
        end
      end
      // the last period's read
      repeat (lat_us * 100 + 200) @(posedge clk);
      if (irq) begin acc(0, rtc(12), 0, r); n_irq++; end
      $display("RS %0d: %0d PF sets in %0d clocks, interval %0d..%0d (want %0d, mean %.3f), handler saw %0d (latency %0d us)",
               rs, n_pf, t_last - t_first, dmin, dmax, want, real'(t_last - t_first) / real'(n_pf - 1), n_irq, lat_us);
      // clocks off the real time, times the rate: within a clock
      off = (t_last - t_first) * rate - 100000000 * (n_pf - 1);
      if (dmin < want - 3 || dmax > want + 3 || off > rate || off < -rate) begin
        $display("FAIL RS %0d period", rs); errors++;
      end
      if (lat_us * 100 < want - 2000 && n_irq != n_pf) begin
        $display("FAIL RS %0d: %0d of %0d periods lost", rs, n_pf - n_irq, n_pf); errors++;
      end
    end
    if (errors == 0) $display("PASS RTC periodic rate and delivery");
    $finish;
  end
endmodule
`default_nettype wire
