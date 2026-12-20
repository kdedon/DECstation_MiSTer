// net_ring and ddr_arb bench: frames from tx_* go through the DDR3 ring,
// a model of Main's generic bridge loops every posted TX frame back into
// the RX ring, and they must come out of rx_* unchanged and in order. Beside
// it, random read and write bursts of another master (the HX's place, m0)
// share the port; each of its read beats must carry what the DDR3 model
// held when the port took the read. The DDR3 model has random BUSY and a
// 16-clock read latency. Random tx gaps and rx_ready. Frames cut by
// tx_abort at any length, between bytes or on the clock a byte is taken,
// must not come out; one whose last byte is taken on that clock comes out
// whole. An abort while a frame is posted must not lose it.
//   +seed=<n> +frames=<n>
`timescale 1ns/1ps
`default_nettype none
module tb_net_ring;

  logic clk = 1'b0, reset = 1'b1;
  always #5 clk = ~clk;

  localparam logic [28:0] BASE = 29'h0610_0000;
  localparam logic [63:0] MAGIC = 64'h3154_454E_5254_534D;
  localparam int          MINLEN_T = 14;

  logic        tx_valid = 1'b0, tx_last = 1'b0, tx_abort, tx_ready, rx_valid, rx_last, rx_ready = 1'b0;
  logic [7:0]  tx_data = '0, rx_data;
  logic        n_busy, n_dout_ready, n_rd, n_we, h_busy, h_dout_ready;
  logic        h_rd = 1'b0, h_we = 1'b0;
  logic [7:0]  n_burst, n_be, h_burst = 8'd1;
  logic [28:0] n_addr, h_addr = '0;
  logic [63:0] n_din, h_din = '0;
  logic        ddr_busy = 1'b0, ddr_dout_ready = 1'b0, ddr_rd, ddr_we;
  logic [7:0]  ddr_burstcnt, ddr_be;
  logic [28:0] ddr_addr;
  logic [63:0] ddr_dout = '0, ddr_din;

  net_ring #(.BASE(BASE), .POLL_CYCLES(500)) dut (
    .clk, .reset, .enable(1'b1), .iface(3'd4), .mac(48'h08002B1770EA),
    .tx_valid, .tx_data, .tx_last, .tx_abort, .tx_ready, .rx_valid, .rx_data, .rx_last, .rx_ready,
    .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout,
    .ddr_dout_ready(n_dout_ready), .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we)
  );

  ddr_arb arb (
    .clk, .rst_n(!reset),
    .m0_rd(h_rd), .m0_we(h_we), .m0_addr(h_addr), .m0_burst(h_burst), .m0_din(h_din),
    .m0_be(8'hFF), .m0_busy(h_busy), .m0_dout_ready(h_dout_ready),
    .m1_rd(n_rd), .m1_we(n_we), .m1_addr(n_addr), .m1_burst(n_burst), .m1_din(n_din),
    .m1_be(n_be), .m1_busy(n_busy), .m1_dout_ready(n_dout_ready),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be
  );

  // ------------------------------------------------------------ DDR3 port
  logic [63:0] ddr [logic [28:0]];
  logic [63:0] rq_d[$], h_exp[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          wleft = 0, errors = 0;
  logic [28:0] waddr;

  function automatic logic [63:0] rd64(input logic [28:0] a);
    return ddr.exists(a) ? ddr[a] : 64'd0;
  endfunction

  // a command the port has not taken stays as it is
  logic        p_held = 1'b0;
  logic [110:0] p_cmd;
  always @(posedge clk) begin
    if (p_held && {ddr_rd, ddr_we, ddr_addr, ddr_burstcnt, ddr_din, ddr_be} != p_cmd) begin
      $display("FAIL command changed while BUSY"); errors++;
    end
    p_held <= (ddr_rd || ddr_we) && ddr_busy;
    p_cmd  <= {ddr_rd, ddr_we, ddr_addr, ddr_burstcnt, ddr_din, ddr_be};
  end

  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (ddr_rd && ddr_we) begin $display("FAIL RD and WE together"); errors++; end
    if (!ddr_busy && ddr_rd) begin
      if (wleft != 0) begin $display("FAIL read inside a write burst"); errors++; end
      for (int i = 0; i < int'(ddr_burstcnt); i++) begin
        rq_d.push_back(rd64(ddr_addr + 29'(i)));
        rq_t.push_back(cyc + 16 + i);
        // m0's reads (below the ring) must return what the port held when it took them
        if (ddr_addr < BASE) h_exp.push_back(rd64(ddr_addr + 29'(i)));
      end
    end
    if (!ddr_busy && ddr_we) begin
      logic [28:0] a;
      logic [63:0] w;
      if (wleft == 0) begin a = ddr_addr; wleft = int'(ddr_burstcnt) - 1; waddr = ddr_addr + 29'd1; end
      else begin a = waddr; wleft--; waddr = waddr + 29'd1; end
      w = rd64(a);
      for (int b = 0; b < 8; b++) if (ddr_be[b]) w[8 * b +: 8] = ddr_din[8 * b +: 8];
      ddr[a] = w;
    end
    ddr_busy <= $urandom_range(5) == 0;
    ddr_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      ddr_dout_ready <= 1'b1;
      ddr_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // ------------------------------------------------------------ m0: random bursts
  logic        h_stop = 1'b0;
  int          h_wbeats = 0, h_reads = 0, h_beats = 0;
  always @(posedge clk) begin
    if (h_dout_ready) begin
      if (h_exp.size() == 0) begin $display("FAIL m0 beat not asked for"); errors++; end
      else begin
        logic [63:0] e = h_exp.pop_front();
        if (ddr_dout != e) begin
          if (errors < 5) $display("FAIL m0 read %h want %h", ddr_dout, e);
          errors++;
        end
        h_beats++;
      end
    end
    if ((h_rd || h_we) && !h_busy) begin
      if (h_rd) begin
        h_rd <= 1'b0;
        h_reads++;
      end else begin
        h_din <= {$urandom, $urandom};
        if (h_wbeats == 1) h_we <= 1'b0;
        h_wbeats <= h_wbeats - 1;
      end
    end else if (!h_rd && !h_we && !reset && !h_stop && $urandom_range(3) == 0) begin
      h_addr  <= 29'h0600_0000 + 29'($urandom_range(255));
      h_burst <= 8'($urandom_range(1, 8));
      if ($urandom_range(1)) h_rd <= 1'b1;
      else begin
        int n = $urandom_range(1, 8);
        h_burst  <= 8'(n);
        h_we     <= 1'b1;
        h_wbeats <= n;
        h_din    <= {$urandom, $urandom};
      end
    end
  end

  // ------------------------------------------------------------ Main's bridge, looping back
  longint m_tx_rd = 0, m_rx_wr = 0;
  always @(posedge clk) begin
    if (!reset && cyc % 300 == 0 && ddr.exists(BASE + 7) && ddr[BASE + 7] == MAGIC) begin
      logic [63:0] w1 = rd64(BASE + 1), w4 = rd64(BASE + 4);
      longint tx_wr = longint'(w1[31:0]);
      longint rx_rd = longint'(w4[31:0]);
      while (m_tx_rd != tx_wr && m_rx_wr - rx_rd < 8) begin
        logic [28:0] ts = BASE + 29'h200 + 29'((m_tx_rd % 8) * 32'h100);
        logic [28:0] rs = BASE + 29'hA00 + 29'((m_rx_wr % 8) * 32'h100);
        logic [63:0] lw = rd64(ts);
        int len = int'(lw[15:0]);
        for (int i = 0; i <= (len + 7) / 8; i++) ddr[rs + 29'(i)] = rd64(ts + 29'(i));
        m_tx_rd++;
        m_rx_wr++;
      end
      ddr[BASE + 2] = 64'(m_tx_rd);
      ddr[BASE + 3] = 64'(m_rx_wr);
    end
  end

  // ------------------------------------------------------------ frames
  logic [7:0] sent[$][$];
  int nframes = 40, got = 0, nexp = 0, n_take = 0, n_post = 0, n_short = 0;
  logic ab_seq = 1'b0, ab_post = 1'b0, post_arm = 1'b0;
  int   post_wait = 0;
  assign tx_abort = ab_seq || ab_post;

  // an abort a few clocks into the post of a frame
  always @(posedge clk) begin
    ab_post <= 1'b0;
    if (post_arm && !tx_ready) begin
      if (post_wait == 0) begin ab_post <= 1'b1; post_arm <= 1'b0; n_post++; end
      else post_wait <= post_wait - 1;
    end
  end
  logic [7:0] cur[$];

  always @(posedge clk) begin
    rx_ready <= $urandom_range(2) != 0;
    if (rx_valid && rx_ready) begin
      cur.push_back(rx_data);
      if (rx_last) begin
        if (sent.size() == 0) begin $display("FAIL frame not sent"); errors++; end
        else begin
          logic [7:0] w[$] = sent.pop_front();
          if (w != cur) begin
            $display("FAIL frame %0d: %0d bytes, sent %0d", got, cur.size(), w.size());
            errors++;
          end
        end
        cur.delete();
        got++;
      end
    end
  end

  initial begin
    int seed = 1;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("frames=%d", nframes));
    void'($urandom(seed));
    repeat (8) @(posedge clk);
    reset <= 1'b0;
    for (int f = 0; f < nframes; f++) begin
      int len = f % 5 == 0 ? 1536 : $urandom_range(14, 300);
      int cut = f % 3 != 1 ? 0 : $urandom_range(1) ? $urandom_range(1, MINLEN_T) : $urandom_range(1, len);
      bit on_take = $urandom_range(1) == 1, ends = $urandom_range(3) == 0;
      logic [7:0] q[$];
      // a frame cut after cut-1 bytes, or on the clock its cut-th is taken
      // (that byte its last if ends), then the whole one
      q.delete();
      for (int i = 0; i < cut; i++) begin
        q.push_back(8'($urandom));
        if (i == cut - 1 && !on_take) begin
          ab_seq <= 1'b1;
          @(posedge clk);
          ab_seq <= 1'b0;
        end else begin
          tx_valid <= 1'b1; tx_data <= q[i]; tx_last <= i == cut - 1 && ends;
          ab_seq <= i == cut - 1;
          @(posedge clk iff tx_ready);
          tx_valid <= 1'b0; ab_seq <= 1'b0;
        end
      end
      if (cut != 0) begin
        n_take += int'(on_take);
        n_short += int'(cut <= MINLEN_T);
        if (on_take && ends && cut >= MINLEN_T) begin sent.push_back(q); nexp++; end
      end
      q.delete();
      for (int i = 0; i < len; i++) q.push_back(8'($urandom));
      sent.push_back(q);
      nexp++;
      if (f % 3 == 2) begin post_wait = $urandom_range(15); post_arm = 1'b1; end
      for (int i = 0; i < len; i++) begin
        tx_valid <= 1'b1; tx_data <= q[i]; tx_last <= i == len - 1;
        @(posedge clk iff tx_ready);
        tx_valid <= 1'b0;
        repeat ($urandom_range(2)) @(posedge clk);
      end
    end
    tx_valid <= 1'b0;
    while (got != nexp && cyc < 6000000) @(posedge clk);
    h_stop = 1'b1;
    repeat (200) @(posedge clk);
    if (got != nexp || errors != 0 || h_exp.size() != 0 || n_take == 0 || n_post == 0 || n_short == 0)
      $display("FAIL net_ring: %0d of %0d frames back, %0d errors, %0d m0 beats pending, aborts %0d on a byte, %0d posting, %0d short",
               got, nexp, errors, h_exp.size(), n_take, n_post, n_short);
    else
      $display("PASS net_ring (seed %0d): %0d frames through the ring, %0d m0 reads (%0d beats) beside, aborts %0d on a byte, %0d posting, %0d short",
               seed, got, h_reads, h_beats, n_take, n_post, n_short);
    $finish;
  end

endmodule
