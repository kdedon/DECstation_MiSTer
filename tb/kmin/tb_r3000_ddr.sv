// r3000_ddr against a DDR3 port model (random BUSY, read latency 8-24
// clocks, beats in order): random single-word writes with random byte
// enables and reads of 1-8 words at any word, checked against a reference
// memory; the DDR3 address must be BASE + paddr / 2.
//   +seed=<n> +n=<transactions>
`timescale 1ns/1ps
`default_nettype none
module tb_r3000_ddr;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  localparam logic [28:0] BASE = 29'h0480_0000;

  logic        bus_req = 1'b0, bus_we = 1'b0, bus_ack, bus_last;
  logic [28:2] bus_paddr = '0;
  logic [3:0]  bus_be = '0;
  logic [31:0] bus_wdata = '0, bus_rdata;
  logic [5:0]  bus_burst = '0;
  logic        ddr_busy = 1'b0, ddr_dout_ready = 1'b0, ddr_rd, ddr_we;
  logic [63:0] ddr_dout = '0, ddr_din;
  logic [28:0] ddr_addr;
  logic [7:0]  ddr_burstcnt, ddr_be;

  r3000_ddr #(.BASE(BASE)) dut (.*);

  // ------------------------------------------------------------ DDR3 model
  logic [63:0] ddr [logic [28:0]];
  logic [63:0] rq_d[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          errors = 0;
  always @(posedge clk) begin
    cyc++;
    if (ddr_rd && ddr_we) begin $display("FAIL RD and WE together"); errors++; end
    if (!ddr_busy && ddr_rd) begin
      longint t = cyc + $urandom_range(24, 8);
      if (rq_t.size() != 0 && rq_t[$] >= t) t = rq_t[$] + 1;
      if (ddr_burstcnt == 0 || ddr_burstcnt > 4) begin $display("FAIL burst %0d", ddr_burstcnt); errors++; end
      for (int i = 0; i < int'(ddr_burstcnt); i++) begin
        rq_d.push_back(ddr.exists(ddr_addr + 29'(i)) ? ddr[ddr_addr + 29'(i)] : 64'd0);
        rq_t.push_back(t + i + ($urandom_range(3) == 0 ? 1 : 0));
      end
    end
    if (!ddr_busy && ddr_we) begin
      logic [63:0] w = ddr.exists(ddr_addr) ? ddr[ddr_addr] : 64'd0;
      if (ddr_burstcnt != 1) begin $display("FAIL write burst %0d", ddr_burstcnt); errors++; end
      for (int b = 0; b < 8; b++) if (ddr_be[b]) w[8 * b +: 8] = ddr_din[8 * b +: 8];
      ddr[ddr_addr] = w;
    end
    ddr_busy <= $urandom_range(3) == 0;
    ddr_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      ddr_dout_ready <= 1'b1;
      ddr_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // ------------------------------------------------------------ reference
  logic [31:0] ref_m [logic [26:0]];
  function automatic logic [31:0] ref_rd(input logic [26:0] a);
    return ref_m.exists(a) ? ref_m[a] : 32'd0;
  endfunction

  initial begin
    int seed = 1, n = 20000;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("n=%d", n));
    void'($urandom(seed));
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    @(posedge clk);
    #1;
    for (int t = 0; t < n; t++) begin
      // a small window, so that reads find what was written
      logic [26:0] a = 27'h5C0_0000 + 27'($urandom_range(255));
      bit w = $urandom_range(1) == 1;
      int nb = w ? 1 : $urandom_range(8, 1);
      logic [5:0] bst = w ? 6'(($urandom_range(3) == 0) ? 0 : 4) : (nb == 1 && $urandom_range(1) == 1) ? 6'd0 : 6'(nb);
      bus_req   <= 1'b1;
      bus_we    <= w;
      bus_paddr <= a;
      bus_be    <= w ? 4'($urandom_range(15, 1)) : 4'($urandom);
      bus_wdata <= $urandom;
      bus_burst <= bst;
      for (int k = 0; k < nb; k++) begin
        int to = 0;
        do begin
          @(posedge clk);
          #1;
          to++;
          if (to > 200) begin $display("FAIL no ack, transaction %0d word %0d", t, k); $finish; end
        end while (!bus_ack);
        if (w) begin
          logic [31:0] v = ref_rd(a);
          for (int b = 0; b < 4; b++) if (bus_be[b]) v[8 * b +: 8] = bus_wdata[8 * b +: 8];
          ref_m[a] = v;
        end else if (bus_rdata !== ref_rd(a + 27'(k))) begin
          $display("FAIL read %h word %0d: %h, expected %h", a, k, bus_rdata, ref_rd(a + 27'(k)));
          errors++;
        end
        if (bus_last !== (k == nb - 1)) begin $display("FAIL last at word %0d of %0d", k, nb); errors++; end
      end
      bus_req <= 1'b0;
      if ($urandom_range(1) == 1) begin
        @(posedge clk);
        #1;
        if (bus_ack) begin $display("FAIL ack without a request"); errors++; end
      end
    end
    // the DDR3 word of a RAM word: BASE + paddr[28:3]
    foreach (ref_m[a])
      if (!ddr.exists(BASE + 29'(a[26:1])) ||
          ddr[BASE + 29'(a[26:1])][32 * a[0] +: 32] !== ref_m[a]) begin
        $display("FAIL DDR3 layout at word %h", a);
        errors++;
        break;
      end
    if (errors == 0) $display("PASS r3000_ddr seed %0d, %0d transactions", seed, n);
    $finish;
  end
endmodule
