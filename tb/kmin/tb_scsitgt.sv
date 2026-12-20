// kmin_scsi_tgt's disks and CD-ROM behind hps_bytes and the framework's own
// hps_io, with Main's side of the block protocol (poll, then serve one
// request at a time) and an initiator on the target's byte bus.
// Default: random reads and writes with random delays, NO OPERATION
// messages, bus resets, chip resets, ABORT and BUS DEVICE RESET at random
// bytes, the next command straight after, and image changes; data against
// a reference image. Between them file downloads of odd and even lengths,
// the receiver waiting at random. +seed=N +n=COMMANDS
// The disks' data goes through a DDR3 model (posted writes, random latency)
// shared with a single-word master. +main=0: Main sends words only; 1
// (default): it uses DDR3, at times acks without a reply, as when it is
// restarted, and the core's own reset comes in the middle of commands; 2: it
// changes between the two.
// First, new images during reads and writes. Main serves a request waiting
// at an image change without the image; +nodrop: from the new one. A disk
// changed after a command that read or wrote it is held (NOT READY,
// nothing to the image, halt up) until the CPU's reset; one changed before
// any, or after commands that leave the medium alone, is not; nor is the
// CD or a tape, nor a disk with its guard bit clear.
// A write's request not yet taken when its disk changes goes at once, even
// with another device's request in front of it.
// A REQ holds its phase and byte until ACK, also when a tape changes while
// the initiator is slow.
// +perf: the rate for 4, 8 and 64 KB transfers.
//   +poll=, +pread=, +pwrite= clocks, +word= clocks per word, +rack= and
//   +wack= clocks from REQ to ACK, +idle= clocks between commands,
//   +pause= clocks the initiator stops after every 4 KB, +blocks= only this
//   transfer size, +lat= clocks for a DDR3 command, +rcopy= and +wcopy= clocks Main takes for 4 KB to and from
//   DDR3
`timescale 1ns/1ps
`default_nettype none

module tb_scsitgt;
  logic clk = 1'b0;
  always #5 clk = !clk;
  logic rst_n = 1'b0;
  logic cpu_rst = 1'b0;
  localparam logic [6:0] GUARD = 7'b1001111;   // the disks
  logic [6:0] guard = GUARD;
  logic       halt;
  logic       id6_tape = 1'b0;

  localparam int NB = 512;                 // blocks in an image
  localparam int SZ = NB * 512;

  int fails = 0;
  task automatic fail(input string s);
    if (fails < 20) $display("FAIL %0t %s", $time, s);
    fails++;
  endtask
  function automatic int rnd(input int lo, input int hi); return $urandom_range(hi, lo); endfunction

  // ------------------------------------------------------------ DUT
  logic       sb_sel = 0, sb_atn = 0, sb_ack = 0, sb_rst = 0, sb_drop = 0;
  logic       sb_sel_done, sb_sel_ok, sb_bsy, sb_req;
  logic [2:0] sb_id = 0, sb_phase;
  logic [7:0] sb_dout = 0, sb_din;

  logic [6:0]       img_mounted;
  logic             img_readonly;
  logic [63:0]      img_size;
  logic [6:0][31:0] sd_lba;
  logic [6:0][5:0]  sd_blk_cnt;
  logic [6:0]       sd_rd, sd_wr, sd_ack;
  logic [13:0]      sd_buff_addr;
  logic [7:0]       sd_buff_dout;
  logic [6:0][7:0]  sd_buff_din;
  logic             sd_buff_wr;

  logic        dk_act, dk_rd, dk_we, dk_busy, dk_dout_ready;
  logic [9:0]  dk_addr;
  logic [7:0]  dk_burst;
  logic [63:0] dk_din, p_dout = '0;

  kmin_scsi_tgt #(.DISK_DDR(1'b1)) u_tgt (
    .clk, .rst_n, .cpu_rst, .guard, .halt, .sb_sel, .sb_id, .sb_atn, .sb_ack, .sb_dout, .sb_rst, .sb_drop,
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .id6_tape, .img_mounted, .img_readonly, .img_size,
    .sd_lba, .sd_blk_cnt, .sd_rd, .sd_wr, .sd_ack, .sd_buff_addr, .sd_buff_dout, .sd_buff_din, .sd_buff_wr,
    .dk_act, .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout(p_dout), .dk_dout_ready,
    .cd_reset(), .st_v(), .st_i(), .st_d(), .cd_play(3'd7), .cd_pos(20'd0), .cd_rstd(1'b1), .cd_vol(32'd0),
    .dbg_bus(), .dbg_cdb0(), .dbg_cdb1(), .dbg_cdb2(), .dbg_lba(), .dbg_blocks(), .dbg_sd(), .dbg_sense(),
    .dbg_cnt(), .dbg_tape(), .dbg_tlen(), .dbg_units(), .dbg_tpos()
  );

  // ------------------------------------------------------------ DDR3
  // Commands are done in order, some time after they are taken. Main reads
  // and writes dmem directly. The other master checks its own words.
  localparam logic [28:0] DBASE = 29'h0614_0000, OBASE = 29'h0618_0000;
  logic [63:0] dmem [1024];
  logic [63:0] omem [256];
  logic        o_rd = 0, o_we = 0, o_busy, o_rdy;
  logic [7:0]  o_a = 0;
  logic [63:0] o_din = 0;
  logic        p_busy = 0, p_rdy = 0, p_rd, p_we;
  logic [28:0] p_addr;
  logic [7:0]  p_burst;
  logic [63:0] p_din;
  ddr_share u_share (
    .clk, .rst_n,
    .a_rd(o_rd), .a_we(o_we), .a_addr(OBASE | 29'(o_a)), .a_din(o_din), .a_busy(o_busy), .a_dout_ready(o_rdy),
    .b_act(dk_act), .b_rd(dk_rd), .b_we(dk_we), .b_addr(DBASE | 29'(dk_addr)), .b_burst(dk_burst), .b_din(dk_din),
    .b_busy(dk_busy), .b_dout_ready(dk_dout_ready),
    .busy(p_busy), .dout_ready(p_rdy), .rd(p_rd), .we(p_we), .addr(p_addr), .burst(p_burst), .din(p_din)
  );
  typedef struct packed {logic w; logic [28:0] a; logic [63:0] d;} dcmd_t;
  dcmd_t       dq [$];
  int          d_wait = 0, d_left = 0, d_lat = 30, n_dbeat = 0;
  bit          d_rand = 1'b0;
  logic [28:0] d_next;
  always @(posedge clk) begin
    if (p_rd && p_we) fail("RD and WE together");
    if (!p_busy && p_rd) begin
      if (d_left != 0) fail("a read inside a write burst");
      for (int i = 0; i < int'(p_burst); i++) dq.push_back({1'b0, 29'(p_addr + 29'(i)), 64'd0});
    end
    if (!p_busy && p_we) begin
      if (d_left == 0) begin d_next = p_addr; d_left = int'(p_burst); end
      dq.push_back({1'b1, d_next, p_din});
      d_next = d_next + 29'd1;
      d_left = d_left - 1;
      n_dbeat++;
    end
    p_busy <= dq.size() > 40 || (d_rand ? rnd(0, 3) == 0 : 1'b0);
    p_rdy  <= 1'b0;
    if (dq.size() == 0) d_wait = d_rand ? rnd(2, rnd(0, 15) == 0 ? 400 : 60) : d_lat;
    else if (d_wait > 0) d_wait = d_wait - 1;
    else if (!d_rand || rnd(0, 7) != 0) begin
      dcmd_t c;
      c = dq.pop_front();
      if (c.a[28:10] == DBASE[28:10]) begin
        if (c.w) begin
          if (c.a[9:0] > 1 && !c.a[9]) fail("a write outside the disks' words");
          if ((sd_rd | sd_wr | (sd_ack & 7'h6F)) != 0) fail("DDR3 written under a request");
          dmem[c.a[9:0]] <= c.d;
        end else p_dout <= dmem[c.a[9:0]];
      end else if (c.a[28:8] == OBASE[28:8]) begin
        if (c.w) omem[c.a[7:0]] <= c.d; else p_dout <= omem[c.a[7:0]];
      end else fail("an address outside both areas");
      p_rdy <= !c.w;
    end
  end
  logic [63:0] om [256];
  bit          ov [256];
  int          o_gap = 10;
  bit          o_wt = 1'b0;
  initial foreach (ov[i]) ov[i] = 1'b0;
  always @(posedge clk) begin
    if (!rst_n) begin
      {o_rd, o_we} <= 2'b00;
      if (o_we) ov[o_a] = 1'b0;
      o_wt = 1'b0;
    end else if (o_rd || o_we) begin
      if (!o_busy) begin
        {o_rd, o_we} <= 2'b00;
        if (o_we) begin om[o_a] = o_din; ov[o_a] = 1'b1; end
        o_wt = o_rd;
      end
    end else if (o_wt) begin
      if (o_rdy) begin
        o_wt = 1'b0;
        if (p_dout !== om[o_a]) fail("the other master's word");
      end
    end else if (o_gap > 0) o_gap = o_gap - 1;
    else if (d_rand) begin
      logic [7:0] x;
      x = 8'(rnd(0, 255));
      o_a   <= x;
      o_din <= {$urandom, $urandom};
      o_rd  <= ov[x] && x[0];
      o_we  <= !(ov[x] && x[0]);
      o_gap = rnd(1, rnd(0, 7) == 0 ? 600 : 20);
    end
  end

  // ------------------------------------------------------------ hps_io
  logic        io_en = 1'b0, io_fp = 1'b0, io_clk = 1'b0, io_ack = 1'b0, io_rack = 1'b0;
  wire         io_stb = !io_rack && io_clk;
  logic [15:0] io_din = '0;
  wire  [45:0] HPS_BUS;
  wire  [35:0] EXT_BUS;
  wire  [21:0] gamma_bus;
  assign HPS_BUS[45:38] = '0;
  assign HPS_BUS[35:33] = {io_fp, io_en, io_stb};
  // the framework's handshake: hps_io's wait holds it
  always @(posedge clk) if (!HPS_BUS[37] || io_stb) begin io_rack <= io_clk; io_ack <= io_rack; end
  assign HPS_BUS[31:16] = io_din;
  assign EXT_BUS[32]    = 1'b0;
  wire [31:0] h_lba [8];
  wire [5:0]  h_cnt [8];
  wire [15:0] h_din [8];
  wire [12:0] w_addr;
  wire [15:0] w_dout, w_din, l_dout;
  wire        w_wr, l_wr, l_wait, l_dl, x_ack, x_mnt;
  wire [26:0] l_addr;
  wire [15:0] l_index;
  for (genvar i = 0; i < 8; i++) begin : g_h
    assign h_lba[i] = i < 7 ? sd_lba[i % 7] : 32'd0;
    assign h_cnt[i] = i < 7 ? sd_blk_cnt[i % 7] : 6'd0;
    assign h_din[i] = w_din;
  end
  hps_io #(.CONF_STR("T;;"), .WIDE(1), .VDNUM(8)) u_hps (
    .clk_sys(clk), .HPS_BUS, .EXT_BUS, .gamma_bus,
    .img_mounted({x_mnt, img_mounted}), .img_readonly, .img_size,
    .sd_lba(h_lba), .sd_blk_cnt(h_cnt), .sd_rd({x_rd, sd_rd}), .sd_wr({1'b0, sd_wr}), .sd_ack({x_ack, sd_ack}),
    .sd_buff_addr(w_addr), .sd_buff_dout(w_dout), .sd_buff_din(h_din), .sd_buff_wr(w_wr),
    .ioctl_download(l_dl), .ioctl_index(l_index), .ioctl_wr(l_wr), .ioctl_addr(l_addr), .ioctl_dout(l_dout),
    .ioctl_wait(l_wait), .status_set(1'b0), .info_req(1'b0), .ioctl_upload_req(1'b0)
  );
  logic        b_wr, b_wait = 1'b0;
  logic [26:0] b_addr;
  logic [7:0]  b_data;
  hps_bytes u_hb (
    .clk, .w_wr(l_wr), .w_addr(l_addr), .w_data(l_dout), .w_wait(l_wait),
    .sd_ack({x_ack, sd_ack}), .sdw_addr(w_addr), .sdw_dout(w_dout), .sdw_wr(w_wr), .sdw_din(w_din),
    .b_wr, .b_addr, .b_data, .b_wait,
    .sd_addr(sd_buff_addr), .sd_dout(sd_buff_dout), .sd_wr(sd_buff_wr), .sd_din({8'd0, sd_buff_din})
  );

  // a download's receiver: after some bytes it waits. The address and the
  // data stay a clock after b_wr.
  byte unsigned lfile [4096];
  int          l_n = 0, l_len = 0, n_load = 0, n_odd = 0, l_stall = 0;
  logic        b_wr_q = 1'b0;
  logic [26:0] b_addr_q;
  logic [7:0]  b_data_q;
  always @(posedge clk) begin
    b_wr_q <= b_wr; b_addr_q <= b_addr; b_data_q <= b_data;
    if (b_wr_q && (b_addr != b_addr_q || b_data != b_data_q)) fail("a byte not held");
    if (l_stall > 0) l_stall = l_stall - 1;
    if (b_wr) begin
      if (b_wait) fail("a byte during the wait");
      if (!l_dl || l_index != 16'h0040) fail("a byte outside its download");
      if (int'(b_addr) != l_n || b_data !== (l_n < l_len ? lfile[l_n] : 8'h00))
        fail($sformatf("download of %0d: byte %0d at %0d is %02h", l_len, l_n, b_addr, b_data));
      l_n++;
      l_stall = rnd(0, 3) == 0 ? rnd(1, 60) : 0;
    end
    b_wait <= l_stall > 0;
  end

  // ------------------------------------------------------------ Main
  byte unsigned img [7][SZ];       // the file
  byte unsigned ref_ [7][SZ];      // what it should hold
  int  word_min = 7;               // +wmin=, clocks: no word from Main comes sooner
  int  t_poll = 50, t_pread = 50, t_pwrite = 50, t_word = 8;
  bit  t_rand = 1'b0;
  int  mmode = 1;                  // +main=
  bit  m_ddr = 1'b1;               // Main uses DDR3 now
  bit  m_nofl = 1'b0;              // Main without flushes
  bit  fl_err [7];                 // a write error Main has for the slot
  int  n_flush = 0, t_flush = 3000;
  int  t_rcopy = 512, t_wcopy = 512;
  bit  m_pause = 1'b0;             // Main stopped (between polls)
  logic x_rd = 1'b0;               // a request of another device, never served
  bit  m_hold = 1'b0;              // a write may be read as words: the core's reset would spoil it
  int  n_ddr = 0, n_words = 0, n_dead = 0, n_cut = 0;
  bit  mnt_keep = 1'b0;            // the same images again
  int  mnt_rq = -1;                // an image change asked for
  int  mnt_in = 0, mnt_id = 0;     // and one to ask for, in clocks
  bit  mnt_new = 1'b0;             // the changed image in place, told to the core
  int  mnt_sz = SZ;                // its size: 0 ejects
  bit  m_drop = 1'b1;              // a request waiting at the change is served without the image
  int  drop_d = -1;
  logic [15:0] drop_c, drop_lo, drop_hi;
  int  n_drop = 0;
  bit  busy = 1'b0;                // serving
  int  m_stall = 0;                // clocks Main holds the next write or flush it takes, before its ack
  bit  m_stalled = 1'b0;
  bit  m_cut = 1'b0;               // ends the hold now
  bit  m_stale = 1'b0;             // the next DDR3 reply is the one to the request before of its kind
  logic [63:0] m_last [2];         // the last reply to a write, to a flush
  int  n_stale = 0;
  task automatic m_hold_on();
    if (m_stall > 0) begin
      m_stalled = 1'b1;
      repeat (m_stall) begin
        if (m_cut) break;
        @(posedge clk);
      end
      m_cut     = 1'b0;
      m_stall   = 0;
      m_stalled = 1'b0;
    end
  endtask
  function automatic logic [63:0] reply(input logic [63:0] h, input bit fl);
    if (!m_stale) begin
      m_last[fl] = h;
      return h;
    end
    m_stale = 1'b0;
    n_stale++;
    return m_last[fl];
  endfunction
  int  n_srv = 0, n_wsrv = 0, n_wddr = 0;

  always @(posedge clk) if (mnt_in > 0) begin
    if (mnt_in == 1) mnt_rq = mnt_id;
    mnt_in = mnt_in - 1;
  end

  function automatic int dly(input int t);
    if (!t_rand) return t;
    return rnd(0, 9) == 0 ? rnd(0, 8 * t) : rnd(0, t);
  endfunction

  task automatic spi(input logic [15:0] w, input int gap, output logic [15:0] r);
    io_din <= w;
    io_clk <= 1'b1;
    repeat (gap / 2) @(posedge clk);
    io_clk <= 1'b0;
    repeat (gap - gap / 2) @(posedge clk);
    r = HPS_BUS[15:0];
  endtask
  // with the acknowledge, as Main sends commands and downloads
  task automatic spi_w(input logic [15:0] w, output logic [15:0] r);
    io_din <= w;
    io_clk <= 1'b1;
    do @(posedge clk); while (!io_ack);
    io_clk <= 1'b0;
    do @(posedge clk); while (io_ack);
    r = HPS_BUS[15:0];
    repeat (8) @(posedge clk);
  endtask
  task automatic fp_end();
    io_fp <= 1'b0;
    repeat (4) @(posedge clk);
  endtask
  task automatic download();
    logic [15:0] x;
    l_len = rnd(0, 9) == 0 ? rnd(0, 3) : rnd(1, 600);
    l_n   = 0;
    for (int i = 0; i < l_len; i++) lfile[i] = 8'(rnd(1, 255));
    io_fp <= 1'b1; spi_w(16'h55, x); spi_w(16'h0040, x); fp_end();
    io_fp <= 1'b1; spi_w(16'h53, x); spi_w(16'h00FF, x); fp_end();
    if (l_len != 0) begin
      io_fp <= 1'b1; spi_w(16'h54, x);
      for (int i = 0; i < l_len; i += 2) spi_w({i + 1 < l_len ? lfile[i + 1] : 8'd0, lfile[i]}, x);
      fp_end();
    end
    io_fp <= 1'b1; spi_w(16'h53, x); spi_w(16'h0000, x); fp_end();
    if (l_dl) fail("the download does not end");
    if (l_n != (l_len + 1) / 2 * 2) fail($sformatf("download of %0d: %0d bytes", l_len, l_n));
    n_load++;
    n_odd += l_len % 2;
  endtask
  task automatic io_end();
    io_en <= 1'b0;
    repeat (4) @(posedge clk);
  endtask

  function automatic byte unsigned pat(input int key, input int i);
    logic [31:0] h;
    h = 32'(key * 32'h9E3779B1) + 32'(i + 1);
    h = (h ^ (h >> 15)) * 32'h85EBCA77;
    h = (h ^ (h >> 13)) * 32'hC2B2AE3D;
    return h[31:24];
  endfunction

  initial begin : main
    logic [15:0] c, x, lo, hi;
    byte unsigned b [4096];
    logic [63:0] h;
    int d, lba, n, hslot, k_cut;
    bit use_d, dropping;
    wait (rst_n);
    forever begin
      repeat (dly(t_poll) + 1) @(posedge clk);
      wait (!m_pause);
      if (mnt_rq >= 0) begin
        d = mnt_rq;
        if (!mnt_keep) for (int i = 0; i < SZ; i++) begin img[d][i] = pat(d + 1000 + n_srv, i); ref_[d][i] = img[d][i]; end
        io_en <= 1'b1;
        spi(16'h1D, 4, x); spi(16'(mnt_sz), 4, x); spi(16'(mnt_sz >> 16), 4, x); spi(0, 4, x); spi(0, 4, x);
        io_end();
        io_en <= 1'b1;
        spi(16'h1C, 4, x); spi(16'(1 << d), 4, x);
        io_end();
        mnt_rq  = -1;
        mnt_new = !mnt_keep;
        if (m_drop) begin
          io_en <= 1'b1;
          spi(16'h16, 6, c); spi(0, 6, x); spi(0, 6, lo); spi(0, 6, hi);
          io_end();
          if (c[1:0] != 2'd0 && int'(c[5:2]) == d) begin drop_d = d; drop_c = c; drop_lo = lo; drop_hi = hi; end
        end
      end
      if (t_rand && rnd(0, 99) == 0) download();
      if (mmode == 2 && rnd(0, 199) == 0) m_ddr = !m_ddr;
      for (int k = 0; k < 4; k++) begin
        m_hold = 1'b1;
        io_en <= 1'b1;
        spi(16'h16, 6, c); spi(0, 6, x); spi(0, 6, lo); spi(0, 6, hi);
        io_end();
        if (c[1:0] == 2'd0) begin m_hold = 1'b0; break; end
        busy = 1'b1;
        if (c[5:2] == 4'd7) begin busy = 1'b0; m_hold = 1'b0; break; end
        dropping = drop_d >= 0 && c == drop_c && lo == drop_lo && hi == drop_hi;
        drop_d   = -1;
        n_drop  += int'(dropping);
        d   = int'(c[5:2]);
        lba = int'({hi, lo});
        n   = (int'(c[14:9]) + 1) * 512;
        if (n > 4096 || d > 6 || !c[15] || (c[0] && c[1])) fail($sformatf("request %04h", c));
        h     = dmem[1];
        hslot = d == 2 ? 5 : d == 3 ? 6 : d == 6 ? 7 : d;
        use_d = m_ddr && d != 4 && d != 5 && h[63:56] == 8'hD5 && h[31:0] == 32'(lba) && h[37:32] == 6'(n / 512 - 1) &&
                h[39:38] == c[1:0] && h[42:40] == 3'(hslot) && (c[0] || h[44]);
        if (c[0] || use_d) m_hold = 1'b0;
        // a flush: the request word alone, raised as a read of block 0
        if (m_ddr && !m_nofl && d != 4 && c[0] && lba == 0 && n == 512 &&
            h == {8'hD5, h[55:48], 5'd0, 3'(hslot), 2'b11, 38'd0}) begin
          repeat (t_flush) @(posedge clk);
          m_hold_on();
          dmem[0] <= reply(fl_err[d] ? {8'hE5, h[55:0]} : h, 1'b1);
          fl_err[d] = 1'b0;
          repeat (2) @(posedge clk);
          io_en <= 1'b1;
          spi_w(16'(d << 8 | 8'h17), x);
          io_end();
          n_flush++;
          n_srv++;
          busy = 1'b0;
          continue;
        end
        // its request is always there, but for the one after a lost reply
        if (d != 4 && d != 5 && rst_n && h[31:0] != 32'(lba)) fail($sformatf("request word %016h for block %0d", h, lba));
        if (m_ddr && d != 4 && rnd(0, 59) == 0 && t_rand && rst_n) begin
          // Main gone between the command and the rest
          if (rnd(0, 1) == 1) for (int i = 0; i < n / 8; i++) dmem[512 + i] <= {$urandom, $urandom};
          io_en <= 1'b1;
          spi_w(16'(d << 8 | (c[0] ? 8'h17 : 8'h18)), x);
          io_end();
          n_dead++;
          m_hold = 1'b0;
        end else if (use_d && c[0]) begin
          repeat (dly(t_pread)) @(posedge clk);
          for (int i = 0; i < n; i += 8) begin
            for (int j = 0; j < 8; j++) dmem[512 + i / 8][8 * j +: 8] <= lba * 512 + i + j < SZ && !dropping ? img[d][lba * 512 + i + j] : 8'h00;
            if (i * t_rcopy / 4096 != (i + 8) * t_rcopy / 4096) repeat ((i + 8) * t_rcopy / 4096 - i * t_rcopy / 4096) @(posedge clk);
          end
          @(posedge clk);
          dmem[0] <= h;
          repeat (2) @(posedge clk);
          io_en <= 1'b1;
          spi_w(16'(d << 8 | 8'h17), x);
          io_end();
          n_ddr++;
        end else if (use_d) begin
          for (int i = 0; i < n; i += 8) begin
            for (int j = 0; j < 8; j++) b[i + j] = dmem[512 + i / 8][8 * j +: 8];
            if (i * t_wcopy / 4096 != (i + 8) * t_wcopy / 4096) repeat ((i + 8) * t_wcopy / 4096 - i * t_wcopy / 4096) @(posedge clk);
          end
          if (dmem[1] === h) begin
            repeat (dly(t_pwrite)) @(posedge clk);
            m_hold_on();
            if (!dropping) for (int i = 0; i < n; i++) if (lba * 512 + i < SZ) img[d][lba * 512 + i] = b[i];
            dmem[0] <= reply(h, 1'b0);
            repeat (2) @(posedge clk);
            io_en <= 1'b1;
            spi_w(16'(d << 8 | 8'h18), x);
            io_end();
            n_wsrv++;
            n_wddr++;
            n_ddr++;
          end
        end else if (t_rand && rst_n && !dropping && rnd(0, 39) == 0) begin
          // Main restarted in the middle of the words: only some of them
          k_cut = rnd(1, n / 2 - 1);
          for (int i = 0; i < n; i++) b[i] = lba * 512 + i < SZ ? img[d][lba * 512 + i] : 8'h00;
          io_en <= 1'b1;
          spi_w(16'(d << 8 | (c[0] ? 8'h17 : 8'h18)), x);
          for (int i = 0; i < 2 * k_cut; i += 2) spi({b[i + 1], b[i]}, t_word, x);
          io_end();
          m_hold = 1'b0;
          n_cut++;
        end else if (c[0]) begin
          n_words += int'(d != 4);
          repeat (dly(t_pread)) @(posedge clk);
          for (int i = 0; i < n; i++) b[i] = lba * 512 + i < SZ && !dropping ? img[d][lba * 512 + i] : 8'h00;
          io_en <= 1'b1;
          spi_w(16'(d << 8 | 8'h17), x);
          for (int i = 0; i < n; i += 2) spi({b[i + 1], b[i]}, t_word, x);
          io_end();
        end else begin
          n_words++;
          m_hold_on();
          io_en <= 1'b1;
          spi_w(16'(d << 8 | 8'h18), x);
          for (int i = 0; i < n; i += 2) begin spi(0, t_word, x); {b[i + 1], b[i]} = x; end
          io_end();
          m_hold = 1'b0;
          repeat (dly(t_pwrite)) @(posedge clk);
          if (!dropping) for (int i = 0; i < n; i++) if (lba * 512 + i < SZ) img[d][lba * 512 + i] = b[i];
          n_wsrv++;
        end
        n_srv++;
        busy = 1'b0;
      end
    end
  end

  task automatic quiet();          // nothing asked for, nothing being served
    int n = 0;
    while (n < 30) begin
      @(posedge clk);
      n = (busy || u_tgt.sd_st != 0 || (sd_rd | sd_wr) != 0 || sd_ack != 0 || mnt_rq >= 0) ? 0 : n + 1;
    end
  endtask

  // a request stays up, unchanged, until its ack or a new image in its
  // slot, and is inside the current command; none starts after a kill
  logic [6:0]  rq_q = '0, ak_q = '0, rq_mnt = '0;
  logic [31:0] lba_q;
  int          rlo = 0, rhi = 0, rid = 0, quiet_n = 0;
  int          plo = 0, phi = 0, pid = 0;       // the command before
  bit          killed = 1'b0;
  logic [6:0]  rq;
  int          rs;
  assign rq = sd_rd | sd_wr;
  always_comb begin rs = 0; for (int i = 0; i < 7; i++) if (rq[i]) rs = i; end
  function automatic bit in_cmd(input int id, input int lo, input int hi);
    return int'(u_tgt.slot) == id && int'(u_tgt.sd_go_lba) >= lo && int'(u_tgt.sd_go_lba) + int'(u_tgt.sd_go_n) <= hi;
  endfunction
  always @(posedge clk) if (!rst_n) rq_q <= '0;
  else begin
    rq_q  <= rq;
    ak_q  <= sd_ack;
    rq_mnt <= (rq_mnt | img_mounted) & rq;
    lba_q <= sd_lba[rs];
    quiet_n <= killed ? quiet_n + 1 : 0;
    if (!$onehot0(rq)) fail("two requests");
    if ((rq_q & ~rq & ~ak_q & ~rq_mnt) != 0) fail("request withdrawn");
    if (rq != 0 && rq == rq_q && sd_lba[rs] != lba_q) fail("request changed");
    if (u_tgt.sd_take && u_tgt.rst_n && !u_tgt.sd_go_fl) begin
      // one sent at the kill comes as the next command starts
      if (!in_cmd(rid, rlo, rhi) && !(killed && in_cmd(pid, plo, phi)))
        fail($sformatf("request outside the command: id %0d block %0d, command id %0d blocks %0d-%0d", u_tgt.slot, u_tgt.sd_go_lba, rid, rlo, rhi));
      if (quiet_n > 6) fail("request after the command was dropped");
    end
  end

  // ------------------------------------------------------------ initiator
  typedef enum {K_NO, K_RST, K_DROP, K_ABORT, K_BDR, K_NOP, K_CHIP} kill_e;
  int rack = 3, wack = 3, pause = 0;
  bit a_rand = 1'b0;
  byte unsigned dbuf [SZ];
  int  got;
  longint mnt_at = -1;             // data bytes taken when the new image was told
  int  sw_at = -1, sw_id = 0;      // a new image asked for at this data byte
  bit  sw_on = 1'b0, sw_seen = 1'b0;
  int  sw_slow = 0;                // after the change, clocks before each ACK

  // REQ: phase and the target's byte hold until ACK
  logic       rq_up = 1'b0;
  logic [2:0] rq_ph;
  logic [7:0] rq_din;
  int         n_unstable = 0;
  always @(posedge clk) begin
    if (rq_up && sb_req && (sb_phase != rq_ph || (sb_phase[0] && sb_din != rq_din))) begin
      if (n_unstable == 0) fail($sformatf("REQ up: phase %0d byte %02h became %0d %02h", rq_ph, rq_din, sb_phase, sb_din));
      n_unstable++;
    end
    rq_up  <= sb_req && !sb_ack;
    rq_ph  <= sb_phase;
    rq_din <= sb_din;
  end
  int  n_late = 0;                 // requests of the command after its image changed
  always @(posedge clk) if (sw_on) begin
    if (sw_seen && sw_id == 5 && (sd_rd[5] || sd_wr[5]) && !rq_q[5]) n_late++;
    if (img_mounted[sw_id]) sw_seen = 1'b1;
    if (sw_seen && u_tgt.sd_take && int'(u_tgt.slot) == sw_id) n_late++;
  end

  // One command. st: the status, -3 no target, -4 dropped by the kill.
  // The kill comes at data byte kat, kdly clocks on.
  bit used_tb [7];                 // a command that read or wrote the medium since the CPU's reset
  task automatic run(input int id, input logic [7:0] cdb [10], input int clen, input kill_e k, input int kat,
                     input int kdly, output int st);
    run_(id, cdb, clen, k, kat, kdly, st);
    if (st >= 0 && cdb[0] inside {8'h04, 8'h08, 8'h0A, 8'h28, 8'h2A, 8'h2F}) used_tb[id] = 1'b1;
  endtask
  task automatic run_(input int id, input logic [7:0] cdb [10], input int clen, input kill_e k, input int kat,
                      input int kdly, output int st);
    int  ci = 0, n, w;
    bit  up = 1'b0;
    got = 0;
    st  = -1;
    sb_id  <= 3'(id);
    sb_sel <= 1'b1;
    @(posedge clk);
    sb_sel <= 1'b0;
    killed = 1'b0;
    do @(posedge clk); while (!sb_sel_done);
    if (!sb_sel_ok) begin st = -3; return; end
    forever begin
      n = 0;
      // wait for REQ; the kill may come first
      while (1) begin
        if (k != K_NO && !up && ci == clen && got == kat && n >= kdly) begin
          up = 1'b1;
          if (k == K_CHIP) begin
            while (m_hold || dk_act || dk_rd || dk_we || o_rd || o_we || o_wt || dq.size() != 0 || p_rdy) @(posedge clk);  // no DDR3 command cut
            rst_n <= 1'b0;
            repeat (rnd(1, 20)) @(posedge clk);
            rst_n <= 1'b1;
            used_tb = '{default: 1'b0};
            killed = 1'b1;
            st = -4;
            @(posedge clk);
            return;
          end
          if (k == K_RST || k == K_DROP) begin
            if (k == K_RST) sb_rst <= 1'b1; else sb_drop <= 1'b1;
            @(posedge clk);
            {sb_rst, sb_drop} <= 2'b00;
            killed = 1'b1;
            st = -4;
            @(posedge clk);
            return;
          end
          sb_atn <= 1'b1;
        end
        if (!sb_bsy && ci != 0) begin
          if (st < 0) begin st = up ? -4 : -2; killed = 1'b1; end
          return;
        end
        if (sb_req && !(k != K_NO && !up && ci == clen && got == kat)) break;
        @(posedge clk);
        n++;
        if (n > 4000000) begin fail("the target hangs"); $finish; end
      end
      w = sb_phase == 3'd0 ? wack : rack;
      if (a_rand) w = rnd(0, 15) == 0 ? rnd(0, 400) : rnd(0, w);
      if (sw_on && sw_at < 0 && sw_slow != 0) w = sw_slow;
      repeat (w) @(posedge clk);
      unique case (sb_phase)
        3'd2: begin sb_dout <= cdb[ci]; ci++; end
        3'd0: begin sb_dout <= dbuf[got]; got++; end
        3'd1: begin dbuf[got] = sb_din; got++; end
        3'd3: st = sb_din;
        3'd6: begin
          sb_dout <= k == K_ABORT ? 8'h06 : k == K_BDR ? 8'h0C : 8'h08;
          sb_atn  <= 1'b0;
        end
        default: ;
      endcase
      sb_ack <= 1'b1;
      @(posedge clk);
      sb_ack <= 1'b0;
      @(posedge clk);
      if (sb_phase[2:1] == 2'd0 && got % 4096 == 0) repeat (pause) @(posedge clk);
      if (mnt_new && mnt_at < 0) mnt_at = got;
      if (sw_at >= 0 && got >= sw_at) begin mnt_id = sw_id; mnt_rq = sw_id; sw_at = -1; end
    end
  endtask

  task automatic rw(input bit w, input int id, input int blk, input int cnt, input kill_e k, input int kat,
                    input int kdly, output int st);
    logic [7:0] c [10];
    bit ten;
    ten = cnt > 256 || rnd(0, 1) == 1;
    pid = rid; plo = rlo; phi = rhi;
    rid = id; rlo = blk; rhi = blk + cnt;
    if (ten) c = '{w ? 8'h2A : 8'h28, 0, 8'(blk >> 24), 8'(blk >> 16), 8'(blk >> 8), 8'(blk), 0, 8'(cnt >> 8), 8'(cnt), 0};
    else     c = '{w ? 8'h0A : 8'h08, 8'(blk >> 16), 8'(blk >> 8), 8'(blk), 8'(cnt), 0, 0, 0, 0, 0};
    run(id, c, ten ? 10 : 6, k, kat, kdly, st);
  endtask
  task automatic tur(input int id, output int st);
    run(id, '{default: 8'h00}, 6, K_NO, 0, 0, st);
  endtask

  task automatic same(input string what);
    for (int d = 0; d < 5; d++) for (int i = 0; i < SZ; i++)
      if (img[d][i] !== ref_[d][i]) begin
        fail($sformatf("%s: id %0d block %0d byte %0d: %02h, expected %02h", what, d, i / 512, i % 512,
                       img[d][i], ref_[d][i]));
        return;
      end
  endtask

  int ids [3] = '{0, 3, 4};
  int n_held = 0;
  int n_chip = 0, n_kill = 0, n_wkill = 0, n_rd = 0, n_wr = 0, n_mnt = 0, n_orph = 0;

  task automatic random_test(input int count);
    int    st, id, blk, cnt, key, kat, pw_id, pw_blk, pw_cnt, pw_key, pw_n, stored;
    bit    w, pw;
    int    n_old, n_new;
    bit    used_n;
    kill_e k;
    a_rand = 1'b1;
    t_rand = 1'b1;
    d_rand = 1'b1;
    pw = 1'b0;
    // past count while a dropped write is still to be checked
    for (int it = 0; (it < count || pw) && fails == 0; it++) begin
      if (it % 16 == 0) begin
        // the bus faster than Main, then slower, and so on
        rack    = it[4] ? 3 : rnd(3, 40);
        wack    = rack;
        t_poll  = rnd(0, 2) == 0 ? 5000 : 100;
        t_pread = rnd(0, 2) == 0 ? 20000 : 200;
        t_pwrite = rnd(0, 2) == 0 ? 20000 : 200;
        t_rcopy = rnd(0, 2) * 1500;
        t_wcopy = rnd(0, 2) * 1500;
        t_word  = rnd(0, 2) == 0 ? word_min : rnd(word_min, 30);
      end
      id  = ids[rnd(0, 2)];
      w   = id != 4 && rnd(0, 1) == 1;
      cnt = rnd(0, 3) == 0 ? rnd(1, 8) : rnd(0, 2) == 0 ? 8 * rnd(1, 5) : rnd(1, 40);
      blk = rnd(0, NB - cnt);
      // often the last command's blocks again
      if (it > 0 && rnd(0, 2) == 0) begin
        id  = rid;
        blk = rlo > NB - cnt ? NB - cnt : rlo;
        w   = w && id != 4;
      end
      // clear of a dropped write still to be checked
      if (pw && w && id == pw_id) blk = pw_blk >= NB / 2 ? rnd(0, NB / 2 - cnt) : rnd(pw_blk + pw_cnt, NB - cnt);
      k   = rnd(0, 2) == 0 ? kill_e'(rnd(1, 5)) : K_NO;
      // a reset of the core itself; with words alone Main can't tell
      if (mmode == 1 && rnd(0, 19) == 0) k = K_CHIP;
      kat = rnd(0, 2) == 0 ? 4096 * rnd(0, (cnt - 1) / 8) + rnd(0, 2) : rnd(0, cnt * 512 - 1);
      if (kat >= cnt * 512) kat = cnt * 512 - 1;
      key = it * 7 + 3;
      if (w) for (int i = 0; i < cnt * 512; i++) dbuf[i] = pat(key, i);
      if (rq != 0 || busy) n_orph++;
      mnt_new = 1'b0;
      mnt_at  = -1;
      if (!w && k == K_NO && !pw && rnd(0, 5) == 0) begin
        for (int i = 0; i < SZ; i++) ref_[6][i] = ref_[id][i];    // the old image
        used_n = used_tb[id];
        mnt_id = id;
        mnt_in = rnd(1, cnt * 20000);
        rw(w, id, blk, cnt, k, kat, 0, st);
        wait (mnt_in == 0 && mnt_rq < 0);
        // all of one image, or ended with UNIT ATTENTION
        if (st == 0) begin
          n_old = 0; n_new = 0;
          for (int i = 0; i < cnt * 512; i++) begin
            n_old += int'(dbuf[i] !== ref_[6][blk * 512 + i]);
            n_new += int'(dbuf[i] !== img[id][blk * 512 + i]);
          end
          if (n_old != 0 && n_new != 0) fail($sformatf("read over an image change, told at %0d", mnt_at));
        end else if (st != 2) fail($sformatf("read over an image change: status %0d", st));
        quiet();
        n_mnt++;
        tur(id, st);
        if (id == 4 && st == 2) tur(id, st);
        if (id != 4 && st == 2) begin
          not_ready(id, "random change");
          n_held++;
          release_();
          tur(id, st);
        end else if (id != 4 && used_n) fail("a used disk not held after a change");
        // and nothing of the old one is left
        rw(w, id, blk, cnt, K_NO, 0, 0, st);
      end else begin
        rw(w, id, blk, cnt, k, kat, rnd(0, 2) == 0 ? rnd(0, 60000) : rnd(0, 30), st);
      end
      if (k == K_CHIP) begin
        // what was mounted is mounted again
        n_chip++;
        mnt_keep = 1'b1;
        foreach (ids[i]) begin mnt_rq = ids[i]; wait (mnt_rq < 0); end
        quiet();
        mnt_keep = 1'b0;
        begin int s2, g; g = got; tur(4, s2); tur(4, s2); got = g; end
        killed = 1'b1;
      end
      // a dropped write: whole chunks, in order, or nothing
      if (pw) begin
        quiet();
        stored = 0;
        for (int c = 0; c * 8 < pw_cnt; c++) begin
          int lo, hi, nnew;
          lo = c * 4096;
          hi = (c * 8 + 8 > pw_cnt ? pw_cnt : c * 8 + 8) * 512;
          nnew = 0;
          for (int i = lo; i < hi; i++) if (img[pw_id][pw_blk * 512 + i] === pat(pw_key, i)) nnew++;
          if (nnew == hi - lo) begin
            if (stored != c) fail("a chunk stored after a gap");
            if (hi > pw_n) fail($sformatf("chunk %0d stored, %0d bytes received", c, pw_n));
            stored = c + 1;
            for (int i = lo; i < hi; i++) ref_[pw_id][pw_blk * 512 + i] = pat(pw_key, i);
          end
        end
        pw = 1'b0;
      end
      if (k != K_NO && k != K_NOP && st == -4) begin
        n_kill++;
        if (w) begin
          n_wkill++;
          pw = 1'b1; pw_id = id; pw_blk = blk; pw_cnt = cnt; pw_key = key; pw_n = got;
        end
        if (k == K_BDR) begin
          int s2;
          tur(id, s2);
          if (s2 != 2) fail($sformatf("no unit attention after the reset: %0d", s2));
          killed = 1'b1;
        end
      end else begin
        if (st != 0) begin fail($sformatf("status %0d (command %0d, kill %0d at %0d)", st, it, k, kat)); continue; end
        if (got != cnt * 512) fail($sformatf("count %0d of %0d", got, cnt * 512));
        if (w) begin
          n_wr++;
          for (int i = 0; i < cnt * 512; i++) ref_[id][blk * 512 + i] = pat(key, i);
          // with the status every chunk has been taken
          if (rq != 0 || sd_ack != 0 || u_tgt.sd_st != 0) fail("a chunk still to be taken after the status");
        end else begin
          n_rd++;
          for (int i = 0; i < cnt * 512; i++) if (dbuf[i] !== img[id][blk * 512 + i]) begin
            fail($sformatf("read id %0d block %0d+%0d byte %0d: %02h, expected %02h", id, blk, cnt, i, dbuf[i],
                           img[id][blk * 512 + i]));
            break;
          end
        end
      end
      if (!pw && (it % 8 == 7 || fails != 0)) begin
        quiet();
        same($sformatf("after command %0d", it));
      end
    end
    quiet();
  endtask

  // A new image in disk 0 at data byte at of a 40-block command: no
  // request of the command after the core is told, nothing of it in the
  // new image, and CHECK CONDITION with UNIT ATTENTION unless the data had
  // all gone by. poll: Main's polling interval meanwhile.
  task automatic swap(input bit w, input int at, input int poll);
    int st, s2, blk, cnt, key, p0;
    bit late_ok;
    blk = 64; cnt = 40; key = 77 + at;
    for (int i = 0; i < SZ; i++) ref_[6][i] = img[0][i];
    if (w) for (int i = 0; i < cnt * 512; i++) dbuf[i] = pat(key, i);
    p0 = t_poll; t_poll = poll;
    sw_id = 0; sw_at = at; sw_seen = 1'b0; n_late = 0; sw_on = 1'b1;
    rw(w, 0, blk, cnt, K_NO, 0, 0, st);
    sw_on = 1'b0;
    sw_at = -1;
    wait (mnt_rq < 0);
    quiet();
    t_poll = p0;
    late_ok = at >= cnt * 512 - 1;
    if (!sw_seen && !late_ok) fail($sformatf("swap %0d at %0d: the image changed after the command", w, at));
    if (n_late != 0)
      fail($sformatf("swap %0d at %0d: %0d requests after the image changed", w, at, n_late));
    same($sformatf("swap %0d at %0d", w, at));
    if (st == 2) begin
      run(0, '{8'h03, 0, 0, 0, 8'd18, 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, s2);
      if (s2 != 0 || dbuf[2][3:0] != 4'h6 || dbuf[12] != 8'h28)
        fail($sformatf("swap %0d at %0d: sense %0d %02h %02h", w, at, s2, dbuf[2], dbuf[12]));
    end else if (st != 0 || !late_ok) begin
      fail($sformatf("swap %0d at %0d: status %0d", w, at, st));
    end else if (!w) begin
      for (int i = 0; i < cnt * 512; i++) if (dbuf[i] !== ref_[6][blk * 512 + i]) begin
        fail($sformatf("swap 0 at %0d: byte %0d not from the old image", at, i));
        break;
      end
    end
    held(0, $sformatf("swap %0d at %0d", w, at));
    release_();
    tur(0, s2);
    if (s2 != 0) fail($sformatf("swap %0d at %0d: TEST UNIT READY %0d after the reset", w, at, s2));
    rd_new(0, $sformatf("swap %0d at %0d", w, at));
    n_mnt++;
  endtask

  // requests taken per ID
  int n_tk [7];
  always @(posedge clk) if (u_tgt.sd_take) n_tk[u_tgt.slot]++;

  // SYNCHRONIZE CACHE and WRITE with FUA: a flush through DDR3, its error
  // as MEDIUM ERROR; none without DDR3; a Main that does not know it sends
  // block 0, and the command is good
  task automatic flushes();
    int st, f0;
    logic [7:0] c [10];
    a_rand = 1'b0;
    t_rand = 1'b0;
    rw(1'b0, 0, 5, 1, K_NO, 0, 0, st);
    for (int e = 0; e < 2; e++) begin
      f0 = n_flush;
      fl_err[0] = e[0];
      run(0, '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, K_NO, 0, 0, st);
      if (st != (m_ddr && e[0] ? 2 : 0) || n_flush - f0 != int'(m_ddr))
        fail($sformatf("SYNCHRONIZE CACHE, error %0d: status %0d, %0d flushes", e, st, n_flush - f0));
      if (st == 2) sense_is(0, 4'h3, 8'h0C, "flush error");
      f0 = n_flush;
      fl_err[0] = e[0];
      for (int i = 0; i < 1024; i++) dbuf[i] = pat(77 + e, i);
      c = '{8'h2A, 8'h08, 0, 0, 0, 8'd30, 0, 0, 8'd2, 0};
      rid = 0; rlo = 30; rhi = 32;
      run(0, c, 10, K_NO, 0, 0, st);
      if (st != (m_ddr && e[0] ? 2 : 0) || n_flush - f0 != int'(m_ddr))
        fail($sformatf("WRITE FUA, error %0d: status %0d, %0d flushes", e, st, n_flush - f0));
      if (st == 2) sense_is(0, 4'h3, 8'h0C, "FUA error");
      for (int i = 0; i < 1024; i++) ref_[0][30 * 512 + i] = pat(77 + e, i);
      quiet();
      same($sformatf("FUA write %0d", e));
    end
    fl_err[0] = 1'b0;
    if (m_ddr) begin
      m_nofl = 1'b1;
      f0 = n_flush;
      run(0, '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, K_NO, 0, 0, st);
      if (st != 0 || n_flush != f0) fail($sformatf("flush to a Main without it: status %0d", st));
      rw(1'b0, 0, 0, 3, K_NO, 0, 0, st);
      if (st != 0 || dbuf[700] !== img[0][700]) fail("read after a flush to a Main without it");
      m_nofl = 1'b0;
    end
  endtask

  // The initiator gives up on a write or a flush that Main holds, and
  // resets the bus, or the CPU is reset. The target answers selection
  // meanwhile; the next command waits for Main's late ack and gets its own
  // data; the write lands whole or not at all. Then, through DDR3, the
  // reply to the same write or flush before: the request goes again.
  task automatic late_acks();
    int st, b, n0, f0, n_new;
    a_rand = 1'b0;
    t_rand = 1'b0;
    d_rand = 1'b0;
    t_poll = 50; t_pread = 50; t_pwrite = 50; t_rcopy = 512; t_wcopy = 512; t_word = word_min;
    rack = 3; wack = 3; pause = 0;
    for (int c = 0; c < 4; c++) begin
      automatic bit fl = c[1], cpu = c[0];
      automatic string what = $sformatf("late ack, %s, %s", fl ? "flush" : "write", cpu ? "CPU reset" : "bus reset");
      if (fl && !m_ddr) continue;
      quiet();
      b = 200 + 8 * c;
      for (int i = 0; i < 4096; i++) dbuf[i] = pat(500 + c, i);
      m_stall = 200000;
      if (fl) run(0, '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, cpu ? K_DROP : K_RST, 0, 20000, st);
      else    rw(1'b1, 0, b, 8, cpu ? K_DROP : K_RST, 4096, 20000, st);
      if (st != -4 || !m_stalled) fail($sformatf("%s: status %0d, Main holding it %0d", what, st, m_stalled));
      if (cpu) release_();
      tur(0, st);
      if (st == 2) begin sense_is(0, 4'h6, 8'h29, what); tur(0, st); end
      if (st != 0 || !m_stalled) fail($sformatf("%s: TEST UNIT READY %0d, Main holding it %0d", what, st, m_stalled));
      rw(1'b0, 0, 300, 8, K_NO, 0, 0, st);
      if (st != 0 || got != 4096) fail($sformatf("%s: read %0d, %0d bytes", what, st, got));
      for (int i = 0; i < 4096; i++) if (dbuf[i] !== img[0][300 * 512 + i]) begin
        fail($sformatf("%s: read byte %0d", what, i));
        break;
      end
      for (int i = 0; i < 4096; i++) dbuf[i] = pat(600 + c, i);
      rw(1'b1, 0, 400 + 8 * c, 8, K_NO, 0, 0, st);
      if (st != 0) fail($sformatf("%s: next write %0d", what, st));
      for (int i = 0; i < 4096; i++) ref_[0][(400 + 8 * c) * 512 + i] = pat(600 + c, i);
      quiet();
      if (!fl) begin
        n_new = 0;
        for (int i = 0; i < 4096; i++) n_new += int'(img[0][b * 512 + i] === pat(500 + c, i));
        if (n_new == 4096) for (int i = 0; i < 4096; i++) ref_[0][b * 512 + i] = pat(500 + c, i);
      end
      same(what);
    end
    if (!m_ddr) return;
    // a stale reply
    for (int i = 0; i < 4096; i++) dbuf[i] = pat(699, i);
    rw(1'b1, 0, 450, 8, K_NO, 0, 0, st);
    quiet();
    n0 = n_wddr;
    m_stale = 1'b1;
    for (int i = 0; i < 4096; i++) dbuf[i] = pat(700, i);
    rw(1'b1, 0, 450, 8, K_NO, 0, 0, st);
    for (int i = 0; i < 4096; i++) ref_[0][450 * 512 + i] = pat(700, i);
    quiet();
    if (st != 0 || n_wddr - n0 != 2 || m_stale) fail($sformatf("stale reply to a write: status %0d, %0d writes through DDR3", st, n_wddr - n0));
    same("stale reply to a write");
    run(0, '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, K_NO, 0, 0, st);
    quiet();
    f0 = n_flush;
    m_stale = 1'b1;
    run(0, '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, K_NO, 0, 0, st);
    quiet();
    if (st != 0 || n_flush - f0 != 2 || m_stale) fail($sformatf("stale reply to a flush: status %0d, %0d flushes", st, n_flush - f0));
  endtask

  // As late_acks, but Main's answer comes once the next command's request
  // waits, or is up: a write of the same blocks or a flush again, a write
  // elsewhere, a read. The old flush fails. Each command's status and data
  // come from its own answer.
  task automatic late_next();
    int st, b, c, f0, k0, n_old, i0, cs;
    logic [7:0] sync [10];
    sync = '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    cs = 0;
    for (int r = 0; r < 2; r++) for (int o = 0; o < 2; o++) for (int v = 0; v < 3; v++) begin
      automatic bit cpu = r[0], fl = o[0];
      automatic string what = $sformatf("late answer to a %s, %s, then %s", fl ? "flush" : "write",
        cpu ? "CPU reset" : "bus reset", v == 0 ? (fl ? "a flush" : "a write of its blocks") : v == 1 ? "a write" : "a read");
      if (fl && !m_ddr) continue;
      quiet();
      cs++;
      b = 100 + 16 * cs;
      c = b + 8;
      for (int i = 0; i < 4096; i++) dbuf[i] = pat(800 + cs, i);
      f0 = n_flush;
      fl_err[0] = fl;
      m_cut = 1'b0;
      m_stall = 1000000;
      if (fl) run(0, sync, 10, cpu ? K_DROP : K_RST, 0, 20000, st);
      else    rw(1'b1, 0, b, 8, cpu ? K_DROP : K_RST, 4096, 20000, st);
      if (st != -4 || !m_stalled) fail($sformatf("%s: status %0d, Main holding it %0d", what, st, m_stalled));
      if (cpu) release_();
      tur(0, st);
      if (st == 2) begin sense_is(0, 4'h6, 8'h29, what); tur(0, st); end
      if (st != 0 || !m_stalled) fail($sformatf("%s: TEST UNIT READY %0d, Main holding it %0d", what, st, m_stalled));
      k0 = n_tk[0];
      for (int i = 0; i < 4096; i++) dbuf[i] = pat(900 + cs, i);
      fork
        if (fl && v == 0) run(0, sync, 10, K_NO, 0, 0, st);
        else              rw(v != 2, 0, v == 0 ? b : c, 8, K_NO, 0, 0, st);
        begin
          i0 = 0;
          // waiting: its request, its buffer, the old one's end
          while (!(u_tgt.sd_go || u_tgt.ts.name() == "T_WRSD" || (u_tgt.ts.name() == "T_DOUT" && !u_tgt.w_free) ||
                   n_tk[0] != k0) && i0 < 400000) begin
            @(posedge clk);
            i0++;
          end
          // a request taken: once it is up
          i0 = 0;
          while (!(n_tk[0] != k0 && u_tgt.sd_st == 3'd2) && i0 < 2000) begin
            @(posedge clk);
            i0++;
          end
          m_cut = 1'b1;
        end
      join
      quiet();
      if (st != 0) fail($sformatf("%s: status %0d", what, st));
      if (n_flush - f0 != int'(fl) + int'(fl && v == 0) || m_stalled)
        fail($sformatf("%s: %0d flushes, Main holding it %0d", what, n_flush - f0, m_stalled));
      if (!fl) begin
        n_old = 0;
        for (int i = 0; i < 4096; i++) n_old += int'(img[0][b * 512 + i] === pat(800 + cs, i));
        if (n_old == 4096) for (int i = 0; i < 4096; i++) ref_[0][b * 512 + i] = pat(800 + cs, i);
      end
      if (v == 2) begin
        for (int i = 0; i < 4096; i++) if (dbuf[i] !== ref_[0][c * 512 + i]) begin
          fail($sformatf("%s: read byte %0d", what, i));
          break;
        end
      end else if (!(fl && v == 0))
        for (int i = 0; i < 4096; i++) ref_[0][(v == 0 ? b : c) * 512 + i] = pat(900 + cs, i);
      same(what);
    end
    fl_err[0] = 1'b0;
  endtask

  task automatic sense_is(input int id, input logic [3:0] key, input logic [7:0] asc, input string what);
    int st;
    run(id, '{8'h03, 0, 0, 0, 8'd18, 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, st);
    if (st != 0 || dbuf[2][3:0] != key || dbuf[12] != asc)
      fail($sformatf("%s: sense %0d %02h %02h, expected %h %02h", what, st, dbuf[2], dbuf[12], key, asc));
  endtask
  task automatic not_ready(input int id, input string what);
    sense_is(id, 4'h2, 8'h3A, what);
  endtask

  // the CPU's reset
  task automatic release_();
    cpu_rst <= 1'b1;
    repeat (rnd(1, 20)) @(posedge clk);
    cpu_rst <= 1'b0;
    used_tb = '{default: 1'b0};
    @(posedge clk);
    if (halt) fail("halt after the CPU's reset");
  endtask

  // a held disk: NOT READY for all but INQUIRY and REQUEST SENSE, and no
  // request to its image
  task automatic held(input int id, input string what);
    int st, n0;
    quiet();
    if (!halt) fail($sformatf("%s: held, no halt", what));
    n0 = n_tk[id];
    tur(id, st);
    if (st != 2) fail($sformatf("%s: held, TEST UNIT READY %0d", what, st));
    not_ready(id, what);
    for (int i = 0; i < 4096; i++) dbuf[i] = 8'(i * 13 + 1);
    rw(1'b0, id, 8, 8, K_NO, 0, 0, st);
    if (st != 2 || got != 0) fail($sformatf("%s: held read %0d, %0d bytes", what, st, got));
    not_ready(id, what);
    for (int i = 0; i < 4096; i++) dbuf[i] = 8'(i * 13 + 1);
    rw(1'b1, id, 8, 8, K_NO, 0, 0, st);
    if (st != 2 || got != 0) fail($sformatf("%s: held write %0d, %0d bytes", what, st, got));
    run(id, '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, K_NO, 0, 0, st);
    if (st != 2) fail($sformatf("%s: held READ CAPACITY %0d", what, st));
    run(id, '{8'h12, 0, 0, 0, 8'd36, 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, st);
    if (st != 0 || got != 36 || dbuf[0] != 8'h00 || dbuf[16] != "R")
      fail($sformatf("%s: held INQUIRY %0d, %0d bytes, %02h %02h", what, st, got, dbuf[0], dbuf[16]));
    quiet();
    if (n_tk[id] != n0) fail($sformatf("%s: %0d requests while held", what, n_tk[id] - n0));
    if (!halt) fail($sformatf("%s: held, halt gone", what));
    same(what);
  endtask

  // 8 blocks of the image in place, no halt
  task automatic free_(input int id, input string what);
    if (halt) fail($sformatf("%s: halt", what));
    rd_new(id, what);
  endtask

  // 8 blocks read from the image in place
  task automatic rd_new(input int id, input string what);
    int st;
    rw(1'b0, id, 100, 8, K_NO, 0, 0, st);
    if (st != 0 || got != 4096) fail($sformatf("%s: read %0d, %0d bytes", what, st, got));
    for (int i = 0; i < 4096; i++) if (dbuf[i] !== img[id][100 * 512 + i]) begin
      fail($sformatf("%s: byte %0d of the image in place", what, i));
      break;
    end
  endtask

  task automatic mount_(input int id, input int sz);
    mnt_sz = sz;
    mnt_rq = id;
    wait (mnt_rq < 0);
    quiet();
    mnt_sz = SZ;
  endtask

  // A change between commands, an eject, a mount into an empty slot, a
  // mount before any command, after commands that leave the medium alone,
  // a CD change, a tape change, the guard off
  task automatic holds();
    int st;
    // between commands
    rw(1'b0, 3, 0, 1, K_NO, 0, 0, st);
    mount_(3, SZ);
    held(3, "change between commands");
    // a mount over the held one waits too
    mount_(3, SZ);
    held(3, "second change");
    release_();
    rd_new(3, "after the reset");
    // ejected after a command: still there, NOT READY; gone after the reset
    mount_(3, 0);
    held(3, "eject");
    release_();
    tur(3, st);
    if (st != -3) fail($sformatf("ejected disk after the reset: %0d", st));
    // into the empty slot, and into one never mounted: at once
    mount_(3, SZ);
    free_(3, "mount into the emptied slot");
    tur(1, st);
    if (st != -3) fail($sformatf("empty slot 1: %0d", st));
    mount_(1, SZ);
    free_(1, "mount into slot 1");
    // after the reset, before any command: at once
    release_();
    mount_(0, SZ);
    free_(0, "mount before a command");
    // after commands that leave the medium alone: at once
    release_();
    tur(0, st);
    run(0, '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 10, K_NO, 0, 0, st);
    if (st != 0) fail($sformatf("READ CAPACITY %0d", st));
    run(0, '{8'h1A, 0, 8'h3F, 0, 8'd255, 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, st);
    if (st != 0) fail($sformatf("MODE SENSE %0d", st));
    run(0, '{8'h1B, 0, 0, 0, 8'h01, 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, st);
    mount_(0, SZ);
    free_(0, "change after TEST UNIT READY, READ CAPACITY, MODE SENSE, START");
    // a tape: never held
    tur(5, st);
    mount_(5, SZ);
    if (halt) fail("halt for a tape change");
    // ID 6 used as a disk, then switched to a tape: a tape mount isn't held
    mount_(6, SZ);
    rd_new(6, "ID 6 disk");
    id6_tape = 1'b1;
    mount_(6, SZ);
    if (halt) fail("halt for a tape on ID 6 after it was a disk");
    id6_tape = 1'b0;
    release_();
    // the guard off: at once; cleared over a held disk, only the reset frees it
    guard = 7'd0;
    rd_new(0, "used");
    mount_(0, SZ);
    free_(0, "change with the guard off");
    guard = GUARD;
    rd_new(0, "used");
    mount_(0, SZ);
    if (!halt) fail("no halt with the guard back on");
    guard = 7'd0;
    repeat (4) @(posedge clk);
    if (!halt) fail("the guard cleared over a held disk let it go");
    release_();
    guard = GUARD & ~7'd1;
    rd_new(0, "used");
    mount_(0, SZ);
    free_(0, "ID 0's guard bit clear");
    guard = GUARD;
    release_();
    // the CD: UNIT ATTENTION once, then the new disc
    rw(1'b0, 4, 0, 8, K_NO, 0, 0, st);
    mount_(4, SZ);
    tur(4, st);
    if (st != 2) fail($sformatf("CD change: %0d", st));
    sense_is(4, 4'h6, 8'h28, "CD change");
    tur(4, st);
    if (st != 0) fail($sformatf("CD after the change: %0d", st));
    free_(4, "CD change");
    // with the CPU in reset, a change of a used disk is at once
    rd_new(0, "used");
    cpu_rst <= 1'b1;
    mount_(0, SZ);
    cpu_rst <= 1'b0;
    used_tb = '{default: 1'b0};
    free_(0, "change in reset");
  endtask

  // A write's request up when its disk changes, with another device's
  // request up too (so Main's check after the mount may see that one): the
  // request must go at once, and nothing of the write reach either image.
  bit st_arm = 1'b0;
  int st_up = 0;
  initial forever begin
    wait (st_arm && sd_wr[0]);
    repeat (rnd(1, 50)) @(posedge clk);
    x_rd    = 1'b1;
    mnt_rq  = 0;
    m_pause = 1'b0;
    @(posedge clk iff img_mounted[0]);
    repeat (2) @(posedge clk);
    while (st_arm) begin
      st_up += int'(sd_wr[0] || sd_ack[0]);
      @(posedge clk);
    end
  end
  task automatic stale(input bit g);
    int st;
    guard = g ? GUARD : 7'd0;
    m_pause = 1'b1;
    quiet();
    for (int i = 0; i < 8 * 512; i++) dbuf[i] = pat(555, i);
    st_up  = 0;
    st_arm = 1'b1;
    rw(1'b1, 0, 200, 8, K_NO, 0, 0, st);
    wait (mnt_rq < 0 && u_tgt.sd_st == 0);
    repeat (20000) @(posedge clk);
    st_arm = 1'b0;
    if (st_up != 0) fail($sformatf("stale write: request up %0d clocks after the change", st_up));
    x_rd = 1'b0;
    quiet();
    same("stale write");
    if (g) release_();
    guard = GUARD;
    n_mnt++;
  endtask

  // A new tape at data byte at of a 20000-byte record written or read: no
  // request after the core is told, nothing in the new image, CHECK
  // CONDITION with UNIT ATTENTION once; then a record at BOT
  task automatic tswap(input bit w, input int at, input int slow = 0);
    int st, s2;
    logic [7:0] c [10];
    localparam int TL = 20000;
    mount_(5, SZ);
    tur(5, st);
    tur(5, st);
    if (st != 0) fail($sformatf("tape swap %0d at %0d: TEST UNIT READY %0d", w, at, st));
    for (int i = 0; i < TL; i++) dbuf[i] = pat(300 + at, i);
    c = '{8'h0A, 0, 8'(TL >> 16), 8'(TL >> 8), 8'(TL), 0, 0, 0, 0, 0};
    if (!w) begin
      run(5, c, 6, K_NO, 0, 0, st);
      run(5, '{8'h01, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, s2);
      if (st != 0 || s2 != 0) fail($sformatf("tape swap 0 at %0d: write %0d, rewind %0d", at, st, s2));
      c[0] = 8'h08;
    end
    sw_id = 5; sw_at = at; sw_seen = 1'b0; n_late = 0; sw_on = 1'b1; sw_slow = slow;
    run(5, c, 6, K_NO, 0, 0, st);
    sw_on = 1'b0; sw_slow = 0;
    sw_at = -1;
    wait (mnt_rq < 0);
    quiet();
    if (!sw_seen) fail($sformatf("tape swap %0d at %0d: the image changed after the command", w, at));
    if (n_late != 0) fail($sformatf("tape swap %0d at %0d: %0d requests after the change", w, at, n_late));
    for (int i = 0; i < SZ; i++) if (img[5][i] !== ref_[5][i]) begin
      fail($sformatf("tape swap %0d at %0d: byte %0d of the new image written", w, at, i));
      break;
    end
    if (st != 2) fail($sformatf("tape swap %0d at %0d: status %0d", w, at, st));
    sense_is(5, 4'h6, 8'h28, $sformatf("tape swap %0d at %0d", w, at));
    tur(5, st);
    if (st != 0) fail($sformatf("tape swap %0d at %0d: TEST UNIT READY %0d after", w, at, st));
    for (int i = 0; i < 600; i++) dbuf[i] = pat(400 + at, i);
    run(5, '{8'h0A, 0, 0, 8'(600 >> 8), 8'(600), 0, 0, 0, 0, 0}, 6, K_NO, 0, 0, st);
    quiet();
    if (st != 0) fail($sformatf("tape swap %0d at %0d: write after %0d", w, at, st));
    for (int i = 0; i < 600; i++) if (img[5][4 + i] !== pat(400 + at, i)) begin
      fail($sformatf("tape swap %0d at %0d: the record after is not at BOT", w, at));
      break;
    end
    n_mnt++;
  endtask

  task automatic swaps();
    int at [4] = '{100, 4096 + 5, 3 * 4096 + 200, 40 * 512 - 1};
    for (int w = 1; w >= 0; w--) foreach (at[i]) swap(w[0], at[i], 50);
    for (int w = 1; w >= 0; w--) for (int i = 0; i < 3; i++) tswap(w[0], at[i]);
    // the change while a data REQ waits for a slow ACK
    for (int w = 1; w >= 0; w--) tswap(w[0], at[0], 30000);
    for (int i = 0; i < 4; i++) stale(i[0]);
    // the request for the first chunk still waiting when the image changes
    swap(1'b1, 4096 + 5, 20000);
    swap(1'b0, 2 * 4096 + 5, 20000);
  endtask

  int n_take = 0, c_pre = 0, c_post = 0;     // clocks before and after hps_io
  always @(posedge clk) begin
    n_take += int'(u_tgt.sd_take);
    c_pre  += int'(u_tgt.sd_st == 3'd1);
    c_post += int'(u_tgt.sd_st == 3'd4);
  end

  task automatic perf();
    int    st, idle = 0, only = 0;
    longint t0, t1;
    int    szs [3] = '{8, 16, 128};
    void'($value$plusargs("poll=%d", t_poll));
    void'($value$plusargs("pread=%d", t_pread));
    void'($value$plusargs("pwrite=%d", t_pwrite));
    void'($value$plusargs("word=%d", t_word));
    void'($value$plusargs("rcopy=%d", t_rcopy));
    void'($value$plusargs("lat=%d", d_lat));
    void'($value$plusargs("wcopy=%d", t_wcopy));
    void'($value$plusargs("rack=%d", rack));
    void'($value$plusargs("wack=%d", wack));
    void'($value$plusargs("idle=%d", idle));
    void'($value$plusargs("pause=%d", pause));
    void'($value$plusargs("blocks=%d", only));
    for (int w = 0; w < 2; w++) foreach (szs[s]) if (only == 0 || only == szs[s]) begin
      int reps;
      reps = s == 2 ? 3 : 12;
      for (int i = 0; i < SZ; i++) dbuf[i] = pat(9, i);
      t0 = $time;
      {n_take, c_pre, c_post} = '0;
      for (int r = 0; r < reps; r++) begin
        rw(w[0], 0, r * szs[s], szs[s], K_NO, 0, 0, st);
        if (st != 0) fail("perf status");
        repeat (idle) @(posedge clk);
      end
      t1 = $time;
      quiet();
      $display("PERF %s %2d KB %.3f MB/s, DDR3 %0d clocks before and %0d after a request", w ? "write" : "read ",
               szs[s] / 2, real'(reps) * szs[s] * 512 * 1000.0 / real'(t1 - t0), c_pre / n_take, c_post / n_take);
    end
  endtask

  initial begin
    int st, n, seed;
    n = 400;
    void'($value$plusargs("wmin=%d", word_min));
    if ($value$plusargs("seed=%d", seed)) void'($urandom(seed));
    void'($value$plusargs("n=%d", n));
    void'($value$plusargs("main=%d", mmode));
    m_ddr = mmode != 0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    foreach (ids[i]) begin mnt_rq = ids[i]; wait (mnt_rq < 0); end
    quiet();
    mnt_new = 1'b0;
    tur(4, st);
    tur(4, st);
    if ($test$plusargs("nodrop")) m_drop = 1'b0;
    if ($test$plusargs("perf")) perf();
    else begin
      holds();
      swaps();
      random_test(n);
      if (mmode != 2) flushes();
      if (mmode != 2) late_acks();
      if (mmode != 2) late_next();
      $display("INFO %0d reads, %0d writes, %0d dropped (%0d writes), %0d image changes, %0d started over a request, %0d downloads (%0d odd)",
               n_rd, n_wr, n_kill, n_wkill, n_mnt, n_orph, n_load, n_odd);
      $display("INFO main=%0d: %0d requests through DDR3, %0d with words, %0d acks without either, %0d core resets",
               mmode, n_ddr, n_words, n_dead, n_chip);
      $display("INFO %0d requests served without the image after a change, %0d disks held after one, %0d cut short, %0d flushes",
               n_drop, n_held, n_cut, n_flush);
      if (n_odd == 0) fail("no odd download");
      if ((mmode != 0) != (n_ddr != 0) || (mmode != 1 && n_words == 0)) fail("the wrong path");
    end
    if (fails == 0) $display("PASS scsitgt, Main %s", mmode == 0 ? "with words" : mmode == 1 ? "through DDR3" : "changing");
    $finish;
  end
endmodule
