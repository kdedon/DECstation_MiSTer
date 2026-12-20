// CD-DA under Main's real timing: kmin_cdda alone at 100 MHz and a model of
// Main and hps_io answering its requests, a sector of audio each: a random
// delay per request (+lat_min/+lat_max, us), bytes at hps_io's pace (a
// write pulse, the address a little later), and optionally Main blocked
// +stall_ms every +stall_period_ms from +stall_at_ms (a request seen in a
// stall waits for its end). A play runs +secs seconds. CLK_HZ below 100 MHz
// scales every time (delays in us, bytes at the same rate).
//
// Counted per 44.1 kHz tick while playing, as the overlay does: samples,
// ticks with no data (NODATA) before the first sample (start) and after it
// (steady), dry spells, the longest request; the ring's fill every 2 s
// (the overlay's FILL). Every sample played is checked against the disc, in
// order. +expect0: steady NODATA must be 0. +fade: there must be dry
// spells, and the output may move by no more than the fade's step (a
// held sample / 256, so 128) on a tick without data. +data: the target
// reads 4 KB of data after 4 KB; none of its requests may wait for more
// than one sector of audio.
`timescale 1ns/1ps
`default_nettype none

module tb_cdstutter #(
  parameter int CLK_HZ = 100000000      // the core's 100 MHz; lower runs faster
);
  localparam int US = CLK_HZ / 1000000;
  localparam realtime HALF = 500.0 / US;

  logic clk = 1'b0;
  always #HALF clk = !clk;
  logic rst_n = 1'b0;

  logic        st_v = 1'b0;
  logic [3:0]  st_i = '0;
  logic [7:0]  st_d = '0;
  logic        t_rd = 1'b0;
  logic [31:0] t_lba = '0;
  logic        t_ack, sd_rd_c, sd_ack = 1'b0, sd_buff_wr = 1'b0;
  logic [31:0] sd_lba;
  logic [5:0]  sd_blk_cnt;
  logic [13:0] sd_buff_addr = '0;
  logic [7:0]  sd_buff_dout = '0;
  logic [15:0] audio_l, audio_r;
  logic [3:0][31:0] dbg;

  kmin_cdda #(.CLK_HZ(CLK_HZ)) u (
    .clk, .rst_n, .img_mounted(1'b0), .cd_reset(1'b0),
    .st_v, .st_i, .st_d, .cd_play(), .cd_pos(), .cd_rstd(), .cd_vol(),
    .t_rd, .t_wr(1'b0), .t_lba, .t_blk_cnt(6'd7), .t_ack,
    .sd_lba, .sd_blk_cnt, .sd_rd(sd_rd_c), .sd_wr(), .sd_ack, .sd_buff_addr, .sd_buff_dout, .sd_buff_wr,
    .cr_rd, .cr_we, .cr_addr, .cr_din, .cr_busy, .cr_dout, .cr_dout_ready,
    .audio_l, .audio_r, .dbg
  );

  // ------------------------------------------------------------ the ring's DDR3
  // As in dec5k: the player is the last of three masters behind the HX's
  // arbiter (ddr_arb x2 here: a master like the network ring ahead of it,
  // then one like the HX and memory ahead of both). +load=N: each of the
  // two other masters starts a command on N% of its idle clocks (reads of
  // 1-32 words, writes of 1-8); the disks' blocks, beside the player in
  // ddr_share, then write and read back 16 words all the time. The port: BUSY one clock in four, a read's
  // beats from 16 clocks after its command, in order.
  // The player's command may not change while BUSY holds it.
  localparam logic [28:0] CD_BASE = 29'h0618_0000;
  logic        cr_rd, cr_we, cr_busy, cr_dout_ready;
  logic [16:0] cr_addr;
  logic [63:0] cr_din, cr_dout;
  int          load = 0, n_crerr = 0;
  logic        h_v = 1'b0, h_rd = 1'b0, h_we = 1'b0;
  logic [16:0] h_addr = '0;
  logic [63:0] h_din = '0;
  always @(posedge clk) begin
    if (cr_rd && cr_we) begin $display("FAIL ring RD and WE together"); n_crerr++; end
    if (h_v && {cr_rd, cr_we, cr_addr} !== {h_rd, h_we, h_addr}) begin
      $display("FAIL ring command changed under BUSY, %0t", $time); n_crerr++;
    end
    if (h_v && h_we && cr_din !== h_din) begin $display("FAIL ring data changed under BUSY"); n_crerr++; end
    h_v <= (cr_rd || cr_we) && cr_busy;
    {h_rd, h_we, h_addr, h_din} <= {cr_rd, cr_we, cr_addr, cr_din};
  end

  // the other masters: g[0] beside the player, g[1] ahead of both
  logic        g_rd [2] = '{2{1'b0}}, g_we [2] = '{2{1'b0}};
  logic        g_busy [2], g_dr [2];
  logic [28:0] g_addr [2] = '{2{29'd0}};
  logic [7:0]  g_burst [2] = '{2{8'd1}};
  int          g_left [2] = '{2{0}};
  longint      g_asked [2] = '{2{0}}, g_got [2] = '{2{0}}, g_cmds [2] = '{2{0}};
  for (genvar gi = 0; gi < 2; gi++) begin : g_gen
    always @(posedge clk) begin
      if (g_dr[gi]) g_got[gi] <= g_got[gi] + 1;
      if (g_rd[gi]) begin
        if (!g_busy[gi]) begin g_rd[gi] <= 1'b0; g_asked[gi] <= g_asked[gi] + longint'(g_burst[gi]); end
      end else if (g_we[gi]) begin
        if (!g_busy[gi]) begin
          g_left[gi] <= g_left[gi] - 1;
          if (g_left[gi] == 1) g_we[gi] <= 1'b0;
        end
      end else if (rst_n && int'($urandom_range(99)) < load) begin
        g_cmds[gi] <= g_cmds[gi] + 1;
        g_addr[gi] <= 29'h0600_0000 + 29'($urandom_range(32'hFFFF));
        if ($urandom_range(1) == 0) begin
          g_rd[gi] <= 1'b1; g_burst[gi] <= 8'(1 + $urandom_range(31));
        end else begin
          int n = 1 + $urandom_range(7);
          g_we[gi] <= 1'b1; g_burst[gi] <= 8'(n); g_left[gi] <= n;
        end
      end
    end
  end

  logic        j_busy, j_dout_ready, j_rd, j_we, ddr_busy = 1'b0, ddr_dout_ready = 1'b0, ddr_rd, ddr_we;
  logic [7:0]  j_burst, j_be, ddr_burstcnt, ddr_be;
  logic [28:0] j_addr, ddr_addr;
  logic [63:0] j_din, ddr_din, ddr_dout = '0;
  assign cr_dout = ddr_dout;
  // the disks' blocks
  logic        k_act, k_busy, k_dr, k_rd = 1'b0, k_we = 1'b0, e_busy, e_dr, e_rd, e_we;
  logic        k_wt = 1'b0;
  logic [28:0] k_addr = '0, e_addr;
  logic [7:0]  e_burst;
  logic [63:0] e_din, k_key = '0;
  int          k_n = 0, k_gap = 0;
  longint      k_got = 0;
  assign k_act = k_rd || k_we || k_wt;
  always @(posedge clk) begin
    if (k_we) begin
      if (!k_busy) begin
        k_n <= k_n + 1;
        if (k_n == 15) begin k_we <= 1'b0; k_rd <= 1'b1; k_n <= 0; end
      end
    end else if (k_rd) begin
      if (!k_busy) begin k_rd <= 1'b0; k_wt <= 1'b1; end
    end else if (k_wt) begin
      if (k_dr) begin
        if (ddr_dout !== k_key + 64'(k_n)) begin $display("FAIL the disks' word %0d, %0t", k_n, $time); n_crerr++; end
        k_n   <= k_n + 1;
        k_got <= k_got + 1;
        if (k_n == 15) begin k_wt <= 1'b0; k_n <= 0; k_gap <= $urandom_range(130); end
      end
    end else if (k_gap != 0) k_gap <= k_gap - 1;
    else if (rst_n && load != 0) begin
      k_we   <= 1'b1;
      k_addr <= 29'h0614_0200 + 29'(16 * $urandom_range(31));
      k_key  <= {$urandom, $urandom};
    end
  end
  ddr_share u_share (
    .clk, .rst_n,
    .a_rd(cr_rd), .a_we(cr_we), .a_addr(CD_BASE | {12'd0, cr_addr}), .a_din(cr_din), .a_busy(cr_busy),
    .a_dout_ready(cr_dout_ready),
    .b_act(k_act), .b_rd(k_rd), .b_we(k_we), .b_addr(k_addr), .b_burst(8'd16), .b_din(k_key + 64'(k_n)),
    .b_busy(k_busy), .b_dout_ready(k_dr),
    .busy(e_busy), .dout_ready(e_dr), .rd(e_rd), .we(e_we), .addr(e_addr), .burst(e_burst), .din(e_din)
  );
  ddr_arb u_arb_cd (
    .clk, .rst_n,
    .m0_rd(g_rd[0]), .m0_we(g_we[0]), .m0_addr(g_addr[0]), .m0_burst(g_burst[0]), .m0_din(64'd0),
    .m0_be(8'hFF), .m0_busy(g_busy[0]), .m0_dout_ready(g_dr[0]),
    .m1_rd(e_rd), .m1_we(e_we), .m1_addr(e_addr), .m1_burst(e_burst),
    .m1_din(e_din), .m1_be(8'hFF), .m1_busy(e_busy), .m1_dout_ready(e_dr),
    .ddr_busy(j_busy), .ddr_dout_ready(j_dout_ready), .ddr_rd(j_rd), .ddr_we(j_we),
    .ddr_addr(j_addr), .ddr_burstcnt(j_burst), .ddr_din(j_din), .ddr_be(j_be)
  );
  ddr_arb u_arb (
    .clk, .rst_n,
    .m0_rd(g_rd[1]), .m0_we(g_we[1]), .m0_addr(g_addr[1]), .m0_burst(g_burst[1]), .m0_din(64'd0),
    .m0_be(8'hFF), .m0_busy(g_busy[1]), .m0_dout_ready(g_dr[1]),
    .m1_rd(j_rd), .m1_we(j_we), .m1_addr(j_addr), .m1_burst(j_burst), .m1_din(j_din),
    .m1_be(j_be), .m1_busy(j_busy), .m1_dout_ready(j_dout_ready),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be
  );

  logic [63:0] ddr [logic [28:0]];
  logic [63:0] rq_d[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          wleft = 0;
  logic [28:0] waddr;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (ddr_rd && ddr_we) begin $display("FAIL DDR3 RD and WE together"); n_crerr++; end
    if (!ddr_busy && ddr_rd) begin
      if (wleft != 0) begin $display("FAIL DDR3 read inside a write burst"); n_crerr++; end
      for (int i = 0; i < int'(ddr_burstcnt); i++) begin
        rq_d.push_back(ddr.exists(ddr_addr + 29'(i)) ? ddr[ddr_addr + 29'(i)] : 64'd0);
        rq_t.push_back((rq_t.size() != 0 && rq_t[$] >= cyc + 16 ? rq_t[$] + 1 : cyc + 16));
      end
    end
    if (!ddr_busy && ddr_we) begin
      logic [28:0] a;
      if (wleft == 0) begin a = ddr_addr; wleft = int'(ddr_burstcnt) - 1; waddr = ddr_addr + 29'd1; end
      else begin a = waddr; wleft--; waddr = waddr + 29'd1; end
      if (a >= CD_BASE && a < CD_BASE + 29'h2_0000 || a[28:10] == 19'(29'h0614_0000 >> 10)) ddr[a] = ddr_din;
    end
    ddr_busy <= $urandom_range(3) == 0;
    ddr_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      ddr_dout_ready <= 1'b1;
      ddr_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // the play: sample k (byte 4k) left 37k + 11, right -(53k + 5)
  function automatic logic [15:0] wave_l(input int k); return 16'(k * 37 + 11); endfunction
  function automatic logic [15:0] wave_r(input int k); return 16'(-(k * 53 + 5)); endfunction
  function automatic logic [7:0] wave_byte(input longint a);
    logic [31:0] w;
    w = {wave_r(int'(a >> 2)), wave_l(int'(a >> 2))};
    return w[8 * (a & 3) +: 8];
  endfunction
  // block lba's byte i as Main sends it: audio sector n of play 1
  function automatic logic [7:0] main_byte(input int lba, input int i);
    if (lba < 32'h800000) return 8'(lba + i);
    if (lba >> 20 != 8 + 1) return 8'h00;
    return i < 2352 ? wave_byte(longint'(lba & 32'hFFFFF) * 2352 + i) : i == 2352 ? 8'h5A : 8'h00;
  endfunction

  // ------------------------------------------------------------ Main and hps_io
  int lat_min = 50, lat_max = 4000;          // us, request to first byte
  int stall_ms = 0, stall_period_ms = 1000;  // Main blocked stall_ms every period,
  int stall_at_ms = 500;                     // the first at this time
  int byte_min = 8 * US / 100 + 1, byte_max = 20 * US / 100 + 1;   // clocks per byte on the HPS bus
  longint clks = 0;
  always @(posedge clk) clks <= clks + 1;

  function automatic bit in_stall(input longint t);
    longint p = longint'(stall_period_ms) * 1000 * US;
    longint a = longint'(stall_at_ms) * 1000 * US;
    if (stall_ms == 0 || t < a) return 1'b0;
    return ((t - a) % p) < longint'(stall_ms) * 1000 * US;
  endfunction

  // the request through a flop, as dec5k registers sd_rd
  logic sd_rd = 1'b0;
  always @(posedge clk) sd_rd <= sd_rd_c;

  typedef enum logic [2:0] {H_IDLE, H_STALL, H_WAIT, H_BYTE, H_GAP, H_END} hs_e;
  hs_e    hs = H_IDLE;
  longint hw = 0;
  int     hn = 0, hi = 0, hlba = 0;
  logic [2:0] b_wr = '0;
  always @(posedge clk) begin
    // hps_io: the byte, its write pulse a clock on, the address two later
    sd_buff_wr <= b_wr[0];
    if (b_wr[2]) sd_buff_addr <= sd_buff_addr + 14'd1;
    b_wr <= {b_wr[1:0], 1'b0};
    unique case (hs)
      H_IDLE: if (sd_rd) begin
        hlba <= sd_lba;
        hn   <= (sd_blk_cnt + 1) * 512;
        hs   <= H_STALL;
      end
      H_STALL: if (!in_stall(clks)) begin
        hw <= longint'(lat_min + $urandom_range(lat_max - lat_min)) * US;
        hs <= H_WAIT;
      end
      H_WAIT: begin
        if (hw <= 1) begin
          sd_ack <= 1'b1; sd_buff_addr <= '0; hi <= 0; hs <= H_BYTE;
        end
        hw <= hw - 1;
      end
      H_BYTE: begin
        sd_buff_dout <= main_byte(hlba, hi);
        b_wr[0] <= 1'b1;
        hi <= hi + 1;
        hw <= byte_min + $urandom_range(byte_max - byte_min);
        hs <= H_GAP;
      end
      H_GAP: begin
        if (hw <= 1) hs <= hi == hn ? H_END : H_BYTE;
        hw <= hw - 1;
      end
      H_END: if (b_wr == 3'd0 && !sd_buff_wr) begin sd_ack <= 1'b0; hs <= H_IDLE; end
      default: hs <= H_IDLE;
    endcase
  end

  // ------------------------------------------------------------ fade
  // a tick without a sample while playing; the output it sets is
  // registered on the second clock after it
  localparam int FADE_STEP = 128;
  logic [1:0]  nd = 2'b00;
  logic [15:0] al_q = '0, ar_q = '0;
  longint      n_fade = 0, n_fbad = 0;
  int          f_max = 0;
  always @(posedge clk) begin
    int dl, dr;
    nd   <= {nd[0], playing && started && u.tick && !u.smp_v};
    al_q <= audio_l;
    ar_q <= audio_r;
    dl = int'($signed(audio_l)) - int'($signed(al_q));
    dr = int'($signed(audio_r)) - int'($signed(ar_q));
    if (dl < 0) dl = -dl;
    if (dr < 0) dr = -dr;
    if (nd[1]) begin
      n_fade <= n_fade + 1;
      if (dl > f_max || dr > f_max) f_max <= dl > dr ? dl : dr;
      if (dl > FADE_STEP || dr > FADE_STEP) begin
        if (n_fbad < 4) $display("FAIL fade step %0d / %0d at a tick without data, %0t", dl, dr, $time);
        n_fbad <= n_fbad + 1;
      end
    end
  end

  // ------------------------------------------------------------ measures
  int     k0 = 0;
  bit     playing = 1'b0, started = 1'b0, dry = 1'b0;
  longint n_smp = 0, n_start = 0, n_und = 0, n_dry = 0, n_bad = 0, n_rd = 0;
  int     run = 0, run_max = 0;
  longint t_req = 0, w_max = 0;
  logic   plr_q = 1'b0;
  always @(posedge clk) begin
    // the overlay's count: a tick while playing and not reading
    if (playing && u.tick && u.on && !u.pause) begin
      if (u.w0_v) begin
        n_smp <= n_smp + 1; started <= 1'b1; dry <= 1'b0; run <= 0;
      end else if (!started) n_start <= n_start + 1;
      else begin
        n_und <= n_und + 1;
        run   <= run + 1;
        if (run + 1 > run_max) run_max <= run + 1;
        if (!dry) n_dry <= n_dry + 1;
        dry <= 1'b1;
      end
    end
    // every sample read, in order
    if (playing && u.tick && u.smp_v) begin
      if (u.smp !== {wave_r(k0 + int'(n_rd)), wave_l(k0 + int'(n_rd))}) begin
        if (n_bad < 4) $display("FAIL sample %0d: got %08h, expected %04h%04h", n_rd, u.smp,
                                wave_r(k0 + int'(n_rd)), wave_l(k0 + int'(n_rd)));
        n_bad <= n_bad + 1;
      end
      n_rd <= n_rd + 1;
    end
    // a request's time, the player's slot taken to its end
    plr_q <= u.ao == 2'd2;
    if (u.ao == 2'd2 && !plr_q) t_req <= clks;
    if (u.ao != 2'd2 && plr_q && clks - t_req > w_max) w_max <= clks - t_req;
  end

  // the target reading data all the time
  bit     data = 1'b0;
  longint t_ask = 0, t_max = 0, n_data = 0;
  always @(posedge clk) begin
    if (t_rd && t_ack) begin
      t_rd <= 1'b0;
      if (clks - t_ask > t_max) t_max <= clks - t_ask;
    end else if (data && playing && !t_rd && !t_ack) begin
      t_rd <= 1'b1; t_lba <= 32'($urandom_range(32'h7FFFF)); t_ask <= clks; n_data <= n_data + 1;
    end
  end

  task automatic status(input logic [3:0] i, input logic [7:0] d);
    @(posedge clk) begin st_v <= 1'b1; st_i <= i; st_d <= d; end
    @(posedge clk) st_v <= 1'b0;
  endtask

  initial begin
    int secs = 4, fill_min, fill_max = 0;
    bit expect0, fade;
    longint t0, t_lim;
    void'($value$plusargs("lat_min=%d", lat_min));
    void'($value$plusargs("lat_max=%d", lat_max));
    void'($value$plusargs("stall_ms=%d", stall_ms));
    void'($value$plusargs("stall_period_ms=%d", stall_period_ms));
    void'($value$plusargs("stall_at_ms=%d", stall_at_ms));
    void'($value$plusargs("secs=%d", secs));
    void'($value$plusargs("load=%d", load));
    expect0 = $test$plusargs("expect0");
    fade = $test$plusargs("fade");
    data = $test$plusargs("data");

    repeat (8) @(posedge clk);
    rst_n <= 1'b1;
    repeat (8) @(posedge clk);
    status(4'd12, 8'd1); status(4'd13, 8'hFF); status(4'd14, 8'd2); status(4'd15, 8'hFF);
    status(4'd10, 8'h81);
    playing = 1'b1;
    fill_min = 1 << 30;
    for (int s = 0; s < secs * 10; s++) begin
      t0 = clks;
      while (clks - t0 < longint'(CLK_HZ) / 10) begin
        @(posedge clk);
        if (started && int'(u.f_n - u.p_n) < fill_min) fill_min = int'(u.f_n - u.p_n);
        if (int'(u.f_n - u.p_n) > fill_max) fill_max = int'(u.f_n - u.p_n);
      end
      if (s % 20 == 19)
        $display("  t %0d s: SAMPLES %0d NODATA %0d FILL %0d sectors", (s + 1) / 10, n_smp, n_und,
                 u.f_n - u.p_n);
    end
    playing = 1'b0;
    // two delays, a sector and the data before it, bytes at the slowest pace
    t_lim = longint'(2 * lat_max + 100 + stall_ms * 1000) * US + longint'(2560 + 512) * (byte_max + 2);

    $display("cdstutter: lat %0d-%0d us, stall %0d ms every %0d ms, %0d s",
             lat_min, lat_max, stall_ms, stall_period_ms, secs);
    $display("  samples %0d, start ticks %0d, steady NODATA %0d (%0d/s), dry spells %0d, longest %0d ticks",
             n_smp, n_start, n_und, n_und / secs, n_dry, run_max);
    $display("  lowest fill %0d sectors, highest %0d, longest request %0d us", fill_min, fill_max, w_max / US);
    $display("  ticks without data checked %0d, largest output step there %0d", n_fade, f_max);
    if (load != 0) $display("  other masters at %0d%%: %0d and %0d commands", load, g_cmds[0], g_cmds[1]);
    if (n_bad != 0) $display("FAIL cdstutter: %0d samples out of order", n_bad);
    else if (n_crerr != 0) $display("FAIL cdstutter: %0d ring port errors", n_crerr);
    else if (load != 0 && (g_cmds[0] < 1000 || g_cmds[1] < 1000 || g_asked[0] - g_got[0] > 160 ||
                           g_asked[1] - g_got[1] > 160))
      $display("FAIL cdstutter: other masters %0d and %0d commands, read beats %0d of %0d and %0d of %0d",
               g_cmds[0], g_cmds[1], g_got[0], g_asked[0], g_got[1], g_asked[1]);
    else if (fill_max > 256) $display("FAIL cdstutter: %0d sectors in the ring", fill_max);
    else if (n_smp < longint'(secs) * 44100 * 9 / 10 && !(stall_ms > 0 && !expect0))
      $display("FAIL cdstutter: %0d samples in %0d s", n_smp, secs);
    else if (expect0 && n_und != 0) $display("FAIL cdstutter: steady NODATA %0d", n_und);
    else if (data && (n_data < longint'(secs) * 50 || t_max > t_lim))
      $display("FAIL cdstutter: %0d data reads, one waited %0d us", n_data, t_max / US);
    else if (fade && (n_dry == 0 || n_fade == 0)) $display("FAIL cdstutter: no dry spell to check the fade");
    else if (n_fbad != 0) $display("FAIL cdstutter: %0d steps over %0d without data", n_fbad, FADE_STEP);
    else $display("PASS cdstutter");
    $finish;
  end
endmodule

`default_nettype wire
