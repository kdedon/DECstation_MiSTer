// hx_ddr against a DDRAM port model while a random master (the HX side)
// issues read and write bursts and the loader streams a ROM image: the
// loader must never cut into a write burst, every read must return the
// reference data in order, and VRAM and the ROM image must end as written.
//   +seed=<n> +ops=<n>
`timescale 1ns/1ps
`default_nettype none
module tb_hx_ddr;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic        ld_load = 1'b0, ld_wr = 1'b0, ld_wait;
  logic [17:0] ld_addr = '0;
  logic [7:0]  ld_data = '0;
  logic [19:0] s_addr = '0;
  logic [7:0]  s_burst = 8'd1;
  logic        s_rd = 1'b0, s_we = 1'b0, s_busy, s_dout_ready;
  logic [63:0] s_din = '0, s_dout;
  logic [7:0]  s_be = '0;
  logic        ddr_busy = 1'b0, ddr_dout_ready = 1'b0, ddr_rd, ddr_we;
  logic [7:0]  ddr_burstcnt, ddr_be;
  logic [28:0] ddr_addr;
  logic [63:0] ddr_dout = '0, ddr_din;

  hx_ddr dut (.*);

  localparam logic [28:0] BASE = 29'h0600_0000;
  logic [63:0] mem [logic [28:0]];
  logic [63:0] rq_d[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          wleft = 0, errors = 0;
  logic [28:0] waddr;

  function automatic logic [63:0] rd(input logic [28:0] a);
    return mem.exists(a) ? mem[a] : 64'd0;
  endfunction

  // the port: BUSY on 20% of clocks, reads return 6-30 clocks later in order
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if ($test$plusargs("mon") && cyc % 1000 == 0)
      $display("%0d own=%b pend=%b wleft=%0d busy=%b s_rd=%b s_we=%b load=%b", cyc, dut.own, dut.pend,
               dut.wleft, s_busy, s_rd, s_we, ld_load);
    if (ddr_rd && ddr_we) begin $display("FAIL RD and WE together"); errors++; end
    if ($test$plusargs("mon") && !ddr_busy && (ddr_rd || ddr_we))
      $display("%0t %0d %s a=%h n=%0d own=%b wleft=%0d s_rd=%b s_we=%b", $time, cyc, ddr_rd ? "RD" : "WE", ddr_addr,
               ddr_burstcnt, dut.own, wleft, s_rd, s_we);
    if (!ddr_busy && ddr_rd) begin
      longint t = cyc + 6 + longint'($urandom_range(24));
      if (wleft != 0) begin $display("FAIL read inside a write burst"); errors++; end
      if (rq_t.size() != 0 && t <= rq_t[$]) t = rq_t[$] + 1;
      for (int i = 0; i < int'(ddr_burstcnt); i++) begin
        rq_d.push_back(rd(ddr_addr + 29'(i)));
        rq_t.push_back(t + i);
      end
    end
    if (!ddr_busy && ddr_we) begin
      logic [28:0] a;
      logic [63:0] w;
      if (wleft == 0) begin a = ddr_addr; wleft = int'(ddr_burstcnt) - 1; waddr = ddr_addr + 29'd1; end
      else begin
        a = waddr; wleft--; waddr = waddr + 29'd1;
        if (ddr_addr >= BASE + 29'h80000) begin $display("FAIL loader write inside a burst"); errors++; end
      end
      w = rd(a);
      for (int b = 0; b < 8; b++) if (ddr_be[b]) w[8 * b +: 8] = ddr_din[8 * b +: 8];
      mem[a] = w;
    end
    ddr_busy <= $urandom_range(4) == 0;
    ddr_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      ddr_dout_ready <= 1'b1;
      ddr_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // HX side reference and expected read data
  logic [63:0] vref [int];
  logic [63:0] exp_q[$];
  int nreads = 0;
  always @(posedge clk) if (s_dout_ready) begin
    if (exp_q.size() == 0) begin $display("FAIL unexpected read beat"); errors++; end
    else begin
      logic [63:0] e = exp_q.pop_front();
      if (s_dout !== e) begin $display("FAIL read %h, expected %h", s_dout, e); errors++; end
      nreads++;
    end
  end

  // The HX side and the loader are clocked processes (they read the
  // handshake signals as they were before each clock edge).
  int          ops = 3000, ops_left = 0, gap = 0, beat = 0, nbeats = 0;
  logic        go = 1'b0;
  always @(posedge clk) begin
    if (s_rd && !s_busy) begin                       // read taken
      s_rd <= 1'b0;
      gap = int'($urandom_range(3));
    end else if (s_we && !s_busy) begin              // write beat taken
      logic [63:0] v;
      int a = int'(s_addr) + beat;
      v = vref.exists(a) ? vref[a] : 64'd0;
      for (int b = 0; b < 8; b++) if (s_be[b]) v[8 * b +: 8] = s_din[8 * b +: 8];
      vref[a] = v;
      beat++;
      if (beat == nbeats) begin s_we <= 1'b0; gap = int'($urandom_range(3)); end
      else if ($urandom_range(3) == 0) s_we <= 1'b0;  // a gap between beats
      else begin s_din <= {$urandom, $urandom}; s_be <= 8'($urandom); end
    end else if (!s_rd && !s_we && go) begin
      if (beat != nbeats) begin                      // resume a burst after a gap
        s_we <= 1'b1; s_din <= {$urandom, $urandom}; s_be <= 8'($urandom);
      end else if (gap != 0) gap--;
      else if (ops_left != 0) begin
        int a = int'($urandom_range(255));
        int n = 1 + int'($urandom_range(7));
        if (a + n > 256) n = 256 - a;
        ops_left--;
        s_addr <= 20'(a); s_burst <= 8'(n);
        if ($urandom_range(1)) begin
          for (int i = 0; i < n; i++) exp_q.push_back(vref.exists(a + i) ? vref[a + i] : 64'd0);
          s_rd <= 1'b1;
        end else begin
          beat = 0; nbeats = n;
          s_we <= 1'b1; s_din <= {$urandom, $urandom}; s_be <= 8'($urandom);
        end
      end
    end
  end

  logic [7:0] img [0:4095];
  int         idx = 0;
  logic       ld_done = 1'b0;
  always @(posedge clk) begin
    ld_wr <= 1'b0;
    if (go && !ld_done) begin
      if (!ld_load) ld_load <= idx == 0;
      else if (!ld_wr && !ld_wait) begin
        if (idx < 4095) begin                          // odd length: a partial last word
          if ($urandom_range(2) == 0) begin
            ld_wr <= 1'b1; ld_addr <= 18'(idx); ld_data <= img[idx]; idx++;
          end
        end else begin
          ld_load <= 1'b0; ld_done <= 1'b1;
        end
      end
    end
  end

  initial begin #(5ms); $display("FAIL hx_ddr: timeout, %0d HX operations left", exp_q.size()); $finish; end

  initial begin
    int seed = 1, bad = 0;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("ops=%d", ops));
    void'($urandom(seed));
    for (int i = 0; i < 4096; i++) img[i] = 8'($urandom);
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    ops_left = ops;
    go = 1'b1;
    wait (ld_done && ops_left == 0 && !s_rd && !s_we && gap == 0);
    repeat (200) @(posedge clk);
    foreach (vref[a]) if (rd(BASE + 29'(a)) !== vref[a]) bad++;
    for (int i = 0; i < 4095; i++) begin
      logic [63:0] w = rd(BASE + 29'h80000 + 29'(i / 8));
      if (w[8 * (i % 8) +: 8] !== img[i]) bad++;
    end
    begin
      logic [63:0] w = rd(BASE + 29'h80000 + 29'd511);
      if (w[63:56] !== 8'd0) bad++;                               // byte 4095 never loaded
    end
    if (ld_wait || dut.pend) bad++;
    if (errors != 0 || bad != 0 || exp_q.size() != 0)
      $display("FAIL hx_ddr seed %0d: %0d port errors, %0d wrong words or bytes, %0d reads missing",
               seed, errors, bad, exp_q.size());
    else
      $display("PASS hx_ddr seed %0d: %0d HX operations (%0d read beats) with a 4095-byte load",
               seed, ops, nreads);
    $finish;
  end

endmodule

`default_nettype wire
