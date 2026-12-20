// SCSI path smoke test: kmin_ioasic (53C94, SCSI DMA) with kmin_scsi_tgt,
// a memory on the DMA port and a model of hps_io's sd_* side. The CPU is
// played by tasks that drive the 53C94 the way the KN02-BA PROM does
// (select without ATN with the CDB in the FIFO, DMA Transfer Information
// in 4 KB chunks, ICCS, Message Accepted). Disks at IDs 0 and 3, CD at
// ID 4 (2048-byte mode by MODE SELECT), tape at ID 5 from a built-in .tap
// image (records, tape marks, end of medium), then a tar image at ID 5
// (read, written, read back) and .tap writes at ID 6 as a tape.
// CD audio: first against a Main without it (refused, the image reads and
// stays as it is), then with Main's own CD module behind slot 4 (CD_MAIN):
// a BIN with a cue sheet: the TOC, data from 2352-byte sectors (not from
// audio ones), play, sub-channel, pause, track/index, volume; long reads
// beside a play, bus resets, a late reply, eject and a new disc under a
// play; then an all-audio disc of known samples played with Main slow to
// answer (the samples in order, at 44.1 kHz).
// Half of the disks' requests are served through DDR3, the rest with words.
// +tarsrc=IN +tarout=OUT: a host tar written through the target to a blank
// image, saved to OUT for the host's tar.
// +cd: only the CD audio tests.
// +kn01: the KN01's SII in place of the 53C94, driven as a driver does
// (select with ATN, DMA and programmed I/O, disconnect) against disks,
// then the PROM's loopback tests 72 and 73 (DSSI target and initiator).
`timescale 1ns/1ps
`default_nettype none

module tb_scsi;
  logic clk = 1'b0;
  always #5 clk = !clk;
  logic rst_n = 1'b0;

  // ------------------------------------------------------------ DUT
  logic        req = 1'b0, we = 1'b0, take = 1'b0, ack, irq;
  logic [23:2] addr = '0;
  bit          kn01_m = 1'b0;   // +kn01: the KN01's SII in place of the 53C94
  logic [7:5]  k2_ioint;
  logic [31:0] wdata = '0, rdata;
  logic        dma_req, dma_we, dma_ack = 1'b0;
  logic [31:2] dma_pa;
  logic [3:0]  dma_be;
  logic [31:0] dma_wdata, dma_rdata = '0;

  logic       sb_sel, sb_atn, sb_ack, sb_rst, sb_drop, sb_sel_done, sb_sel_ok, sb_bsy, sb_req;
  logic [2:0] sb_id, sb_phase;
  logic [7:0] sb_dout, sb_din;
  logic [23:0][31:0] dbg;

  logic              id6_tape = 1'b0;
  logic              cpu_rst = 1'b0;
  logic [6:0]        img_mounted = '0;
  logic              img_readonly = 1'b0;
  logic [63:0]       img_size = '0;
  logic [6:0][31:0]  sd_lba;
  logic [6:0][5:0]   sd_blk_cnt;
  logic [6:0]        sd_rd, sd_wr;
  logic [6:0]        sd_ack = '0;
  logic [13:0]       sd_buff_addr;
  logic [7:0]        sd_buff_dout;
  logic [6:0][7:0]   sd_buff_din;
  logic              sd_buff_wr;

  logic [1:0] scc0_txd, scc1_txd;
  logic [7:0] leds, net_tx_data;
  logic       net_tx_valid, net_tx_last, net_tx_abort, net_rx_ready;

  kmin_ioasic u_io (
    .kn02(1'b0), .kn01(kn01_m), .k2_baud38(1'b0), .k2_txdis(1'b0), .k2_ioint,
    .clk, .rst_n, .req_i(req), .we_i(we), .addr_i(addr), .be_i(4'hF), .wdata_i(wdata), .take, .ack, .rdata, .irq,
    .timeout_irq(1'b0), .lance_rst_n(1'b1),
    .sb_sel, .sb_id, .sb_atn, .sb_ack, .sb_dout, .sb_rst, .sb_drop,
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .dbg_asc_cmds(dbg[0]), .dbg_asc_regs(dbg[1]), .dbg_asc_tc(dbg[2]), .dbg_asc_cfg(dbg[3]),
    .dbg_asc_err(dbg[4]), .dbg_dma_ptr(dbg[5]), .dbg_dma_next(dbg[6]), .dbg_csr(dbg[7]),
    .dbg_sir(dbg[8]), .dbg_simr(dbg[9]), .dbg_dma(dbg[10]),
    .rtc_h_we(1'b0), .rtc_h_addr(6'd0), .rtc_h_wd(8'd0), .rtc_h_rd(), .rtc_h_seed(1'b0),
    .rtc_h_time(48'd0), .rtc_nv_chg(),
    .dma_req, .dma_we, .dma_pa, .dma_be, .dma_wdata, .dma_ack, .dma_rdata,
    .net_tx_valid, .net_tx_data, .net_tx_last, .net_tx_abort, .net_tx_ready(1'b1),
    .net_rx_valid(1'b0), .net_rx_data(8'd0), .net_rx_last(1'b0), .net_rx_ready,
    .scc0_rxd(2'b11), .scc0_txd, .scc1_rxd(2'b11), .scc1_txd, .leds
  );

  // CD audio, as kmin_core wires it: ID 4's slot shared
  logic [6:0][31:0] tg_lba;
  logic [6:0][5:0]  tg_blk_cnt;
  logic [6:0]       tg_rd, tg_wr, tg_ack;
  logic             cd_reset, cd_rstd, st_v;
  logic [2:0]       cd_play;
  logic [3:0]       st_i;
  logic [7:0]       st_d;
  logic [19:0]      cd_pos;
  logic [31:0]      cd_vol, cdd_lba;
  logic [5:0]       cdd_blk_cnt;
  logic             cdd_rd, cdd_wr, cdd_tack;
  logic [15:0]      cd_l, cd_r;
  assign sd_lba     = {tg_lba[6:5], cdd_lba, tg_lba[3:0]};
  assign sd_blk_cnt = {tg_blk_cnt[6:5], cdd_blk_cnt, tg_blk_cnt[3:0]};
  assign sd_rd      = {tg_rd[6:5], cdd_rd, tg_rd[3:0]};
  assign sd_wr      = {tg_wr[6:5], cdd_wr, tg_wr[3:0]};
  assign tg_ack     = {sd_ack[6:5], cdd_tack, sd_ack[3:0]};

  // the CD player's ring: a DDR3 port, BUSY one clock in four, a read's
  // word 2 to 6 clocks after its command
  logic        cr_rd, cr_we, cr_busy = 1'b0, cr_dout_ready = 1'b0;
  logic [16:0] cr_addr;
  logic [63:0] cr_din, cr_dout = '0, cr_d = '0;
  logic [63:0] cr_mem [1 << 17];
  int          cr_w = 0;
  always @(posedge clk) begin
    cr_busy       <= $urandom_range(3) == 0;
    cr_dout_ready <= 1'b0;
    if (!cr_busy && cr_we) cr_mem[cr_addr] <= cr_din;
    if (!cr_busy && cr_rd) begin cr_d <= cr_mem[cr_addr]; cr_w <= 2 + $urandom_range(4); end
    if (cr_w != 0) begin
      cr_w <= cr_w - 1;
      if (cr_w == 1) begin cr_dout <= cr_d; cr_dout_ready <= 1'b1; end
    end
  end

  kmin_cdda #(.CLK_HZ(2205000)) u_cdda (
    .clk, .rst_n,
    .img_mounted (img_mounted[4]), .cd_reset,
    .st_v, .st_i, .st_d, .cd_play, .cd_pos, .cd_rstd, .cd_vol,
    .t_rd (tg_rd[4]), .t_wr (tg_wr[4]), .t_lba (tg_lba[4]), .t_blk_cnt (tg_blk_cnt[4]), .t_ack (cdd_tack),
    .sd_lba (cdd_lba), .sd_blk_cnt (cdd_blk_cnt), .sd_rd (cdd_rd), .sd_wr (cdd_wr), .sd_ack (sd_ack[4]),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr,
    .cr_rd, .cr_we, .cr_addr, .cr_din, .cr_busy, .cr_dout, .cr_dout_ready,
    .audio_l (cd_l), .audio_r (cd_r), .dbg ()
  );

  // the disks' area in DDR3: BUSY one clock in four, words 2 to 6 clocks
  // after their command, then one a clock
  logic        dk_act, dk_rd, dk_we, dk_busy = 1'b0, dk_dout_ready = 1'b0;
  logic [9:0]  dk_addr, dk_ra = '0, dk_wa = '0;
  logic [7:0]  dk_burst;
  logic [63:0] dk_din, dk_dout = '0;
  logic [63:0] dk_mem [1024];
  int          dk_w = 0, dk_n = 0, dk_left = 0, n_ddr = 0;
  always @(posedge clk) begin
    dk_busy       <= $urandom_range(3) == 0;
    dk_dout_ready <= 1'b0;
    if (!dk_busy && dk_we) begin
      if (dk_left == 0) begin dk_wa = dk_addr; dk_left = int'(dk_burst); end
      dk_mem[dk_wa] = dk_din;
      dk_wa   = dk_wa + 10'd1;
      dk_left = dk_left - 1;
    end
    if (!dk_busy && dk_rd) begin dk_ra = dk_addr; dk_n = int'(dk_burst); dk_w = 2 + $urandom_range(4); end
    if (dk_w != 0) dk_w = dk_w - 1;
    else if (dk_n != 0) begin
      dk_dout       <= dk_mem[dk_ra];
      dk_dout_ready <= 1'b1;
      dk_ra = dk_ra + 10'd1;
      dk_n  = dk_n - 1;
    end
  end

  logic tg_halt;
  kmin_scsi_tgt #(.DISK_DDR(1'b1)) u_tgt (
    .clk, .rst_n, .cpu_rst, .guard(7'h7F), .halt(tg_halt),
    .sb_sel, .sb_id, .sb_atn, .sb_ack, .sb_dout, .sb_rst, .sb_drop,
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .id6_tape, .img_mounted, .img_readonly, .img_size,
    .sd_lba(tg_lba), .sd_blk_cnt(tg_blk_cnt), .sd_rd(tg_rd), .sd_wr(tg_wr), .sd_ack(tg_ack),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_din, .sd_buff_wr,
    .dk_act, .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout, .dk_dout_ready,
    .cd_reset, .st_v, .st_i, .st_d, .cd_play, .cd_pos, .cd_rstd, .cd_vol,
    .dbg_bus(dbg[11]), .dbg_cdb0(dbg[12]), .dbg_cdb1(dbg[13]), .dbg_cdb2(dbg[14]),
    .dbg_lba(dbg[15]), .dbg_blocks(dbg[16]), .dbg_sd(dbg[17]), .dbg_sense(dbg[18]),
    .dbg_cnt(dbg[19]), .dbg_tape(dbg[20]), .dbg_tlen(dbg[21]), .dbg_units(dbg[22]),
    .dbg_tpos(dbg[23])
  );

  // ------------------------------------------------------------ memory
  logic [31:0] mem [16384];      // 64 KB at physical 0
  bit          mem_slow = 1'b0;  // about one ack in 40 clocks
  always @(posedge clk) begin
    dma_ack <= 1'b0;
    if (dma_req && !dma_ack && ($urandom % (mem_slow ? 40 : 3)) == 0) begin
      dma_ack <= 1'b1;
      if (dma_we) begin
        for (int i = 0; i < 4; i++)
          if (dma_be[i]) mem[dma_pa[15:2]][8*i +: 8] <= dma_wdata[8*i +: 8];
      end else begin
        dma_rdata <= mem[dma_pa[15:2]];
      end
    end
  end

  function automatic logic [7:0] mb(input int a);
    return mem[a >> 2][8 * (a & 3) +: 8];
  endfunction

  // ------------------------------------------------------------ images
  byte img [7][262144];
  int  isz [7];
  int  hps_delay = 20;
  bit  lost4 = 1'b0;       // a command for Main is lost
  bit  cdm = 1'b0;         // Main's CD module serves slot 4; else img[4], as an old Main does
  int  ascq4 = -1;         // the ASCQ put into Main's next replies
  int  slow4 = 0;          // extra clocks before slot 4's next request is served
  bit  tight = 1'b0;       // Main as fast as hps_io allows, words only
  int  slow_s = -1, slow_n = 0;   // extra clocks before slot slow_s's next request is served
  int  slow_k = 0;                // after this many of its requests
  bit  slow_on = 1'b0;
  bit  short_ok = 1'b0;    // a command left in its data phase on purpose
  int  fails = 0;

  task automatic check(input string what, input longint got, input longint exp);
    if (got !== exp) begin
      $display("FAIL %s: got %0h, expected %0h", what, got, exp);
      fails++;
    end
  endtask

  // +tap=FILE: the tape is read from FILE (an Ultrix install tape)
  int tapfd = 0;
  bit use_tap = 1'b0;
  longint tapsz = 0, tapnext = -1;
  function automatic logic [7:0] tap_byte(input longint a);
    if (a >= tapsz) return 8'h00;
    if (a != tapnext) void'($fseek(tapfd, a, 0));
    tapnext = a + 1;
    return 8'($fgetc(tapfd));
  endfunction

  // The CD-DA bench's disc: stereo samples, sample k (byte 4k) left
  // 37k + 11, right -(53k + 5), 16-bit little endian, left first
  function automatic logic [15:0] wave_l(input int k); return 16'(k * 37 + 11); endfunction
  function automatic logic [15:0] wave_r(input int k); return 16'(-(k * 53 + 5)); endfunction
  function automatic logic [7:0] wave_byte(input int a);
    logic [31:0] w;
    w = {wave_r(a >> 2), wave_l(a >> 2)};
    return w[8 * (a & 3) +: 8];
  endfunction
  // a sample at volume 255, as the player scales it
  function automatic logic [15:0] vol255(input logic [15:0] v);
    return 16'((32'(signed'(v)) * 255) >>> 8);
  endfunction

`ifdef CD_MAIN
  import "DPI-C" function int  cdm_mount(input string path);
  import "DPI-C" function void cdm_put(input int i, input int v);
  import "DPI-C" function int  cdm_get(input int i);
  import "DPI-C" function void cdm_request(input int op, input int lba, input int sz);
`else
  function automatic int  cdm_mount(input string path); return 0; endfunction
  function automatic void cdm_put(input int i, input int v); endfunction
  function automatic int  cdm_get(input int i); return 0; endfunction
  function automatic void cdm_request(input int op, input int lba, input int sz); endfunction
`endif

  int n_smp = 0;
  always @(posedge clk) if (u_cdda.tick && u_cdda.smp_v) n_smp++;

  // the CD's slot: with both waiting, the target and the player take turns
  int         n_tgt = 0, n_plr = 0, late_t = 0, late_p = 0;
  logic [1:0] ao_q = '0;
  logic       cw_q = 1'b0, tw_q = 1'b0;
  always @(posedge clk) begin
    ao_q <= u_cdda.ao; cw_q <= u_cdda.c_req; tw_q <= u_cdda.t_req;
    if (u_cdda.ao != ao_q && u_cdda.ao == 2'd1) begin n_tgt++; late_t = 0; late_p = cw_q ? late_p + 1 : 0; end
    if (u_cdda.ao != ao_q && u_cdda.ao == 2'd2) begin n_plr++; late_p = 0; late_t = tw_q ? late_t + 1 : 0; end
    if (late_t > 1 || late_p > 1) begin
      $display("FAIL the CD slot's turns, %0t", $time); fails++; late_t = 0; late_p = 0;
    end
  end

  // the player's output, three clocks after each 44.1 kHz tick
  logic [2:0] tick_d = '0;
  int         n_out = 0;
  logic [15:0] out_l [16384];
  logic [15:0] out_r [16384];
  bit         out_v [16384];        // the tick had a sample
  bit         tv_q = 1'b0;
  longint     out_t [16384];
  longint     clks = 0;
  always @(posedge clk) begin
    clks   <= clks + 1;
    tick_d <= {tick_d[1:0], u_cdda.tick};
    if (u_cdda.tick) tv_q <= u_cdda.smp_v;
    if (tick_d[2] && n_out < 16384) begin
      out_l[n_out] <= cd_l; out_r[n_out] <= cd_r; out_t[n_out] <= clks; out_v[n_out] <= tv_q;
      n_out <= n_out + 1;
    end
  end

  task automatic mount(input int s, input int bytes, input bit ro);
    @(posedge clk);
    img_size     <= 64'(bytes);
    img_readonly <= ro;
    img_mounted  <= 7'(1 << s);
    @(posedge clk);
    img_mounted  <= '0;
  endtask

  // a mount as Main sends it: hps_io slot hs, bit 7 set for read-only or
  // eject, decoded as the top level does
  task automatic main_mount(input int hs, input int bytes, input bit ro);
    logic [7:0] m;
    m = 8'((1 << hs) | (ro ? 8'h80 : 8'h00));
    @(posedge clk);
    img_size     <= 64'(bytes);
    img_readonly <= kmin_pkg::hps_mnt_ro(m[6:0], m[7]);
    img_mounted  <= kmin_pkg::hps_to_id(kmin_pkg::hps_mnt(m));
    @(posedge clk);
    img_mounted  <= '0;
  endtask

  // hps_io: a request level is taken, acked, the blocks moved, ack dropped;
  // the model's outputs through flops (the DUT's combinational paths from
  // them settle before the next edge)
  logic [6:0]  sd_ack_m = '0;
  logic        sd_buff_wr_m = 1'b0;
  logic [12:0] sd_buff_addr_m = '0, w_addr = '0;
  logic [15:0] sd_buff_dout_m = '0, w_dout = '0, w_din;
  logic        w_wr = 1'b0;
  always @(posedge clk) begin
    sd_ack <= sd_ack_m; w_wr <= sd_buff_wr_m;
    w_addr <= sd_buff_addr_m; w_dout <= sd_buff_dout_m;
  end
  hps_bytes u_hb (
    .clk, .w_wr(1'b0), .w_addr('0), .w_data('0), .w_wait(), .b_wr(), .b_addr(), .b_data(), .b_wait(1'b0),
    .sd_ack({1'b0, sd_ack}), .sdw_addr(w_addr), .sdw_dout(w_dout), .sdw_wr(w_wr), .sdw_din(w_din),
    .sd_addr(sd_buff_addr), .sd_dout(sd_buff_dout), .sd_wr(sd_buff_wr), .sd_din({8'd0, sd_buff_din})
  );
  // one slot's ack up within two clocks of another's falling
  int         n_b2b = 0, ack_gap = 99;
  logic [6:0] ack_l = '0;
  logic [6:0] ack_q = '0;
  always @(posedge clk) begin
    ack_q <= sd_ack;
    if (sd_ack == '0) ack_gap <= ack_gap + 1;
    else if (ack_q == '0 && ack_gap <= 2 && sd_ack != ack_l) n_b2b++;
    if (sd_ack != '0) begin ack_gap <= 0; ack_l <= sd_ack; end
  end
  function automatic logic [7:0] fbyte(input int s, input longint a);
    return (s == 5 && use_tap) ? tap_byte(a) : (a < isz[s]) ? img[s][a] : 8'h00;
  endfunction
  initial begin
    forever begin
      @(posedge clk);
      for (int s = 0; s < 7; s++) begin
        if (sd_rd[s] || sd_wr[s]) begin
          automatic bit w = sd_wr[s];
          automatic int lba = sd_lba[s];
          automatic int n = (sd_blk_cnt[s] + 1) * 512;
          automatic bit m = s == 4 && cdm;
          automatic longint at = longint'(lba) * 512;
          repeat (hps_delay) @(posedge clk);
          if (s == 4 && slow4 > 0) begin
            repeat (slow4) @(posedge clk);
            slow4 = 0;
          end
          if (s == slow_s && slow_n > 0) begin
            if (slow_k > 0) slow_k--;
            else begin
              slow_on = 1'b1;
              repeat (slow_n) @(posedge clk);
              slow_n  = 0;
              slow_on = 1'b0;
            end
          end
          if ((s < 4 || (s == 6 && !id6_tape)) && (!w || dk_mem[1][44]) && !tight && $urandom_range(1) == 1) begin
            check("the request's block in DDR3", dk_mem[1][31:0], lba);
            for (int i = 0; i < n; i++)
              if (!w) dk_mem[512 + i / 8][8 * (i % 8) +: 8] = fbyte(s, at + i);
              else if (at + i < isz[s]) img[s][at + i] = dk_mem[512 + i / 8][8 * (i % 8) +: 8];
            dk_mem[0] = dk_mem[1];
            n = 0;
            n_ddr++;
          end
          if (m && !w) cdm_request(1, lba, n);
          if (m && !w && ascq4 >= 0 && cdm_get(0) == "D" && cdm_get(3) == "A") cdm_put(7, ascq4);
          sd_buff_addr_m <= '0;
          sd_ack_m[s] <= 1'b1;
          repeat (w ? 12 : 1) @(posedge clk);
          for (int i = 0; i < n; i += 2) begin
            @(posedge clk);
            sd_buff_addr_m <= 13'(i / 2);
            if (!w) begin
              sd_buff_dout_m <= m ? {8'(cdm_get(i + 1)), 8'(cdm_get(i))} :
                                {fbyte(s, at + i + 1), fbyte(s, at + i)};
              sd_buff_wr_m <= 1'b1;
              @(posedge clk);
              sd_buff_wr_m <= 1'b0;
              if (!tight) repeat (2) @(posedge clk);
            end else begin
              repeat (8) @(posedge clk);
              if (m) begin cdm_put(i, int'(w_din[7:0])); cdm_put(i + 1, int'(w_din[15:8])); end
              else if (at + i < isz[s]) {img[s][at + i + 1], img[s][at + i]} = w_din;
            end
          end
          if (m && w && !lost4) cdm_request(2, lba, n);
          // tight: ack down four clocks after the last word's strobe (two
          // GPO writes), the next slot's ack a clock later
          @(posedge clk);
          if (n != 0) sd_buff_addr_m <= 13'(n / 2);    // as hps_io: one past the last word
          repeat (tight ? 1 : 3) @(posedge clk);
          sd_ack_m[s] <= 1'b0;
          repeat (tight ? 1 : 3) @(posedge clk);
        end
      end
    end
  end

  // ------------------------------------------------------------ CPU
  localparam int ASC = 32'h300000 >> 2, IOA = 32'h040000 >> 2;

  // acc and cmd are run by a process each: Verilator copies a task's body
  // to every call
  int          aq_a, aq_n = 0, aq_done = 0;
  bit          aq_w;
  logic [31:0] aq_d, aq_q;
  task automatic acc(input bit w, input int a, input logic [31:0] d, output logic [31:0] q);
    aq_w = w; aq_a = a; aq_d = d;
    aq_n++;
    wait (aq_done == aq_n);
    q = aq_q;
  endtask
  initial forever begin
    wait (aq_done != aq_n);
    acc_run(aq_w, aq_a, aq_d, aq_q);
    aq_done++;
  end

  task automatic acc_run(input bit w, input int a, input logic [31:0] d, output logic [31:0] q);
    @(posedge clk);
    req   <= 1'b1;
    we    <= w;
    addr  <= 22'(a);
    wdata <= d;
    do @(posedge clk); while (!ack);
    q     = rdata;
    take  <= 1'b1;
    req   <= 1'b0;
    @(posedge clk);
    take  <= 1'b0;
    repeat (2) @(posedge clk);
  endtask

  // a write with no idle clocks after it, for a read straight after
  task automatic sw_tight(input int off, input logic [15:0] d);
    @(posedge clk);
    req   <= 1'b1;
    we    <= 1'b1;
    addr  <= 22'(SII + (off >> 2));
    wdata <= {16'd0, d};
    do @(posedge clk); while (!ack);
    take  <= 1'b1;
    req   <= 1'b0;
    @(posedge clk);
    take  <= 1'b0;
  endtask

  logic [31:0] q;
  task automatic aw(input int r, input logic [7:0] d); acc(1, ASC + r, {24'd0, d}, q); endtask
  task automatic ar(input int r, output logic [7:0] d); acc(0, ASC + r, 0, q); d = q[7:0]; endtask
  task automatic iw(input int off, input logic [31:0] d); acc(1, IOA + (off >> 2), d, q); endtask
  task automatic ir(input int off, output logic [31:0] d); acc(0, IOA + (off >> 2), 0, q); d = q; endtask

  logic [31:0] csr = 32'h0000_0F00;
  logic [7:0]  stat, intr, step;

  task automatic wait_int();
    logic [7:0] s;
    int n = 0;
    do begin
      ar(4, s);
      n++;
      if (n > (use_tap ? 50000000 : 200000)) begin
        $display("FAIL no interrupt");
        for (int k = 0; k < 24; k++) $display("  dbg %0d: %08h", k, dbg[k]);
        $finish;
      end
    end while (!s[7]);
    ar(4, stat);
    ar(5, intr);
    ar(6, step);
  endtask

  task automatic init();
    aw(3, 8'h02); aw(3, 8'h00);
    aw(8, 8'h17); aw(11, 8'h08); aw(12, 8'h00); aw(5, 8'h7F); aw(9, 8'h05); aw(7, 8'h00);
    aw(3, 8'h01); aw(3, 8'h44);
  endtask

  localparam int BUF = 32'h8000;

  // one command, as the PROM does it; data in lands at BUF, data out
  // comes from BUF; returns the status byte, or -3 for no target
  int  cq_id, cq_len, cq_st, cq_got, cq_n = 0, cq_done = 0;
  bit  cq_out;
  byte cq_cdb [];
  task automatic cmd(input int id, input byte cdb[], input int len, input bit dout,
                     output int status, output int got);
    cq_id = id; cq_cdb = cdb; cq_len = len; cq_out = dout;
    cq_n++;
    wait (cq_done == cq_n);
    status = cq_st; got = cq_got;
  endtask
  initial forever begin
    wait (cq_done != cq_n);
    cmd_run(cq_id, cq_cdb, cq_len, cq_out, cq_st, cq_got);
    cq_done++;
  end

  task automatic cmd_run(input int id, input byte cdb[], input int len, input bit dout,
                         output int status, output int got);
    int left = len, chunk = 0, done = 0;
    logic [7:0] b;
    got = 0;
    aw(4, 8'(id));
    foreach (cdb[i]) aw(2, cdb[i]);
    aw(3, 8'h41);
    wait_int();
    if (intr[5]) begin
      status = -3;
      aw(3, 8'h01);
      return;
    end
    check("select BS", intr[4], 1);
    forever begin
      if (done) begin
        // the chunk's bytes: all on TC, else the count less what is left
        logic [7:0] l, m;
        ar(0, l);
        ar(1, m);
        got += stat[4] ? chunk : chunk - int'({m, l});
        done = 0;
        csr[17] = 1'b0;
        iw(32'h100, csr);
        if (stat[4]) aw(3, 8'h80);
      end
      if (stat[2:0] <= 3'd1) begin
        left = len - got;
        if (left <= 0) begin
          if (!short_ok) begin
            $display("FAIL target wants more data (phase %0d)", stat[2:0]);
            fails++;
          end
          status = -1;
          return;
        end
        chunk = left > 4096 ? 4096 : left;
        iw(32'h1B0, 0);
        iw(32'h000, (BUF + got) << 3);
        iw(32'h010, (BUF + got + 4096) << 3);
        csr[18] = stat[0];
        csr[17] = 1'b1;
        iw(32'h100, csr);
        aw(0, 8'(chunk));
        aw(1, 8'(chunk >> 8));
        aw(3, 8'h90);
        done = 1;
        wait_int();
      end else if (stat[2:0] == 3'd3) begin
        aw(3, 8'h11);
        ar(2, b);
        status = b;
        wait_int();
        check("iccs intr", intr, 8'h08);
        check("iccs phase", stat[2:0], 7);
        aw(3, 8'h12);
        ar(2, b);
        check("message", b, 0);
        wait_int();
        check("disconnect", intr, 8'h20);
        aw(3, 8'h01);
        return;
      end else begin
        $display("FAIL phase %0d intr %02h", stat[2:0], intr);
        fails++;
        status = -1;
        return;
      end
    end
  endtask

  int ua_ids [3] = '{0, 4, 5};     // a disk, the CD-ROM, the tape

  // One command with select with ATN and stop (a NO OPERATION ends its
  // message out), message msg sent when the target asks for it: ATN goes up in phase at_ph, in a data phase after
  // the first half. Data in goes to abuf, data out is i * 13 + 1. n_out
  // counts the later message outs; status -3: the target freed the bus.
  logic [7:0] abuf [4096];
  task automatic atn_cmd(input int id, input byte cdb[], input int len, input logic [2:0] at_ph,
                         input logic [7:0] msg, output int status, output int got, output int n_out);
    bit         up = 1'b0;
    int         chunk;
    logic [7:0] b, l, m;
    status = -1; got = 0; n_out = 0;
    aw(4, 8'(id));
    aw(3, 8'h01);
    aw(2, 8'h80);
    aw(3, 8'h43);
    wait_int();
    check("atn select", intr, 8'h18);
    for (int n = 0; n < 12; n++) begin
      unique case (stat[2:0])
        3'd2: begin
          if (at_ph == 3'd2 && !up) begin aw(3, 8'h1A); up = 1'b1; end
          foreach (cdb[i]) aw(2, cdb[i]);
          aw(3, 8'h10);
          wait_int();
        end
        3'd0, 3'd1: begin
          chunk = len - got;
          if (at_ph[2:1] == 2'd0 && !up) begin
            if (got == 0) chunk = len / 2;
            else begin aw(3, 8'h1A); up = 1'b1; end
          end
          if (!stat[0])
            for (int i = 0; i < chunk; i++)
              mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'((got + i) * 13 + 1);
          iw(32'h1B0, 0);
          iw(32'h000, BUF << 3);
          iw(32'h010, (BUF + 4096) << 3);
          csr[18] = stat[0];
          csr[17] = 1'b1;
          iw(32'h100, csr);
          aw(0, 8'(chunk));
          aw(1, 8'(chunk >> 8));
          b = {7'd0, stat[0]};
          aw(3, 8'h90);
          wait_int();
          ar(0, l);
          ar(1, m);
          if (!stat[4]) chunk -= int'({m, l});
          if (b[0]) for (int i = 0; i < chunk; i++) abuf[got + i] = mb(BUF + i);
          got += chunk;
          csr[17] = 1'b0;
          iw(32'h100, csr);
        end
        3'd3: begin
          if (at_ph == 3'd3 && !up) begin aw(3, 8'h1A); up = 1'b1; end
          aw(3, 8'h11);
          ar(2, b);
          status = b;
          wait_int();
          if (intr == 8'h08) begin
            ar(2, b);
            check("atn message", b, 0);
            aw(3, 8'h12);
            wait_int();
            check("atn disconnect", intr, 8'h20);
            return;
          end
        end
        3'd6: begin
          if (up) n_out++;
          aw(3, 8'h01);
          aw(2, up ? msg : 8'h08);
          aw(3, 8'h10);
          wait_int();
          if (intr[5]) begin
            status = -3;
            return;
          end
        end
        3'd7: begin
          aw(3, 8'h10);
          wait_int();
          ar(2, b);
          check("atn message in", b, 0);
          aw(3, 8'h12);
          wait_int();
          check("atn disconnect", intr, 8'h20);
          return;
        end
        default: begin
          check("atn phase", stat[2:0], 0);
          return;
        end
      endcase
    end
    check("atn command ends", 0, 1);
  endtask

  // INQUIRY, then UNIT ATTENTION asc reported once
  task automatic ua_check(input int id, input logic [7:0] asc);
    logic [23:0] sns;
    for (int n = 0; n < 4; n++) begin
      byte c [] = '{8'h00, 0, 0, 0, 0, 0};
      if (n == 0) begin c[0] = 8'h12; c[4] = 36; end
      if (n == 2) begin c[0] = 8'h03; c[4] = 18; end
      cmd(id, c, int'(c[4]), 0, st, got);
      sns = {mb(BUF + 2), mb(BUF + 12), mb(BUF + 13)};
      check($sformatf("ua id %0d command %0d", id, n), st, n == 1 ? 2 : 0);
      if (n == 2) check("ua sense", sns, {8'h06, asc, 8'h00});
    end
  endtask

  // ATN at each phase boundary: the target takes a message (NO OPERATION)
  // and goes on, or ABORT and frees the bus; BUS DEVICE RESET leaves a
  // unit attention, which a later mount replaces. The tape holds the tar of
  // reset_tests.
  task automatic atn_tests();
    logic [2:0] ph  [7] = '{3'd2, 3'd1, 3'd3, 3'd1, 3'd1, 3'd1, 3'd0};
    logic [7:0] msg [7] = '{8'h08, 8'h08, 8'h08, 8'h06, 8'h0C, 8'h0C, 8'h08};
    int nm, bad;
    mount(4, isz[4], 1);
    foreach (ua_ids[d]) foreach (ph[i]) begin
      int    id   = ua_ids[d];
      byte   rd []  = '{8'h08, 0, 0, 3, 2, 0};
      byte   rew [] = '{8'h00, 0, 0, 0, 0, 0};
      bit    gone = msg[i] != 8'h08;
      string w    = $sformatf("atn id %0d test %0d", id, i);
      if (i == 5 && id != 4) continue;
      if (i == 6 && id != 0) continue;
      // tape: 1024 bytes of a 10240-byte record
      if (id == 5) begin rd = '{8'h08, 8'h02, 0, 8'h04, 0, 0}; rew[0] = 8'h01; end
      if (i == 6)  rd = '{8'h0A, 0, 0, 40, 2, 0};
      for (int n = 0; n < 3; n++) begin
        cmd(id, rew, 0, 0, st, got);
        if (st == 0 || i != 0) break;
      end
      check({w, " ready"}, st, 0);
      atn_cmd(id, rd, 1024, ph[i], msg[i], st, got, nm);
      check({w, " message out"}, nm, 1);
      check({w, " status"}, st, gone ? -3 : 0);
      check({w, " count"}, got, gone ? 513 : 1024);
      repeat (2000) @(posedge clk);
      bad = 0;
      for (int k = 0; k < got; k++)
        if (i == 6 ? img[0][40 * 512 + k] !== 8'(k * 13 + 1) :
                     abuf[k] !== img[id][(id == 5 ? 0 : 1536) + k]) bad++;
      check({w, " data"}, bad, 0);
      if (i == 5) mount(4, isz[4], 1);
      if (i == 4 || i == 5) ua_check(id, i == 4 ? 8'h29 : 8'h28);
    end
  endtask

  // ------------------------------------------------------------ tape image
  int recs[$];   // record lengths, 0 a tape mark, -1 end of medium, -2 an erase gap

  // ------------------------------------------------------------ KN01 SII
  // The SII at sub-slot 12 as the KN01's board bus sends it (slot 5); its
  // buffer byte B in the low half of word B / 2 (memory at physical 0
  // stands in for the aux area's buffer).
  localparam int SII = 32'h400000 >> 2;
  localparam logic [15:0] CON = 16'h0040;
  task automatic sw(input int off, input logic [15:0] d); acc(1, SII + (off >> 2), {16'd0, d}, q); endtask
  task automatic sr(input int off, output logic [15:0] d); acc(0, SII + (off >> 2), 0, q); d = q[15:0]; endtask
  function automatic logic [7:0] bb(input int b); return mem[b >> 1][8 * (b & 1) +: 8]; endfunction
  task automatic bset(input int b, input logic [7:0] v); mem[b >> 1][8 * (b & 1) +: 8] = v; endtask

  // DSTAT until any of the bits in m, or SCH with CON clear (a disconnect)
  task automatic sii_wait(input logic [15:0] m, output logic [15:0] ds, output bit gone);
    logic [15:0] cs;
    int n = 0;
    gone = 1'b0;
    do begin
      sr(32'h4C, ds);
      sr(32'h48, cs);
      if (cs[7] && !cs[6]) gone = 1'b1;
      n++;
      if (n > 200000) begin
        $display("FAIL sii wait %04h: dstat %04h cstat %04h", m, ds, cs);
        $finish;
      end
    end while (!(ds & m) && !gone);
  endtask

  // ATN raised at phase sa_ph (if armed) and one message sa_msg sent when
  // the target asks for it; sa_n counts those message outs, sa_from is the
  // phase before the last
  bit         sa_arm = 1'b0, sa_on = 1'b0;
  logic [2:0] sa_ph, sa_from, sa_last;
  logic [7:0] sa_msg;
  int         sa_n;

  task automatic sii_xfer_pio(input logic [2:0] ph, input logic [7:0] d, output logic [7:0] r);
    logic [15:0] ds;
    bit gone;
    if (ph[0]) begin
      sii_wait(16'h0400, ds, gone);
      sr(32'h20, ds);
      r = ds[7:0];
    end else begin
      sw(32'h20, {8'd0, d});
    end
    sw(32'h50, 16'h0800 | CON | {12'd0, sa_on, ph});
    sii_wait(16'h2000, ds, gone);
    sw(32'h4C, 16'h2000);
  endtask

  task automatic sii_xfer_dma(input logic [2:0] ph, input int b, input int n, output int left);
    logic [15:0] ds;
    bit gone;
    sw(32'h2C, 16'(b));
    sw(32'h30, 16'(b >> 16));
    sw(32'h28, 16'(n));
    sw(32'h50, 16'h8800 | CON | {12'd0, sa_on, ph});
    sii_wait(16'h2000, ds, gone);
    sw(32'h4C, 16'h2000);
    sr(32'h28, ds);
    left = int'(ds);
  endtask

  localparam int SCB = 32'h100, SDB = 32'h1000;

  // one command, as a driver runs it: select with ATN, IDENTIFY, the CDB
  // and data by DMA (data at SDB), status and message in by programmed
  // I/O, then the target's disconnect; status, or -3 for no target
  task automatic sii_cmd(input int id, input byte cdb[], input int len, output int status,
                         output int got);
    logic [15:0] ds, cs;
    logic [7:0]  r;
    bit          gone, done = 1'b0;
    int          left, n = 0;
    status = -1;
    got = 0;
    sw(32'h14, 16'(id));
    sw(32'h50, 16'h0408);
    do begin sr(32'h48, cs); n++; end while (!cs[7] && n < 200);
    if (!cs[7]) begin
      check("sii sip", cs[2], 1);
      sw(32'h50, 16'h0100);
      sr(32'h48, cs);
      check("sii disconnect sch", cs[7:6], 2'b10);
      check("sii disconnect sip", cs[2], 0);
      sw(32'h48, 16'h0080);
      sw(32'h50, 16'h0000);
      status = -3;
      return;
    end
    check("sii connected", cs[6], 1);
    sw(32'h48, 16'h0080);
    while (!done) begin
      sii_wait(16'h0C10, ds, gone);
      if (gone) begin
        sw(32'h48, 16'h0080);
        done = 1'b1;
      end else begin
        if (sa_arm && ds[2:0] == sa_ph) begin
          sa_arm = 1'b0;
          sa_on  = 1'b1;
        end
        unique case (ds[2:0])
          3'd6: if (sa_on) begin
            sa_on = 1'b0;
            sa_n++;
            sa_from = sa_last;
            sii_xfer_pio(3'd6, sa_msg, r);
          end else begin
            sii_xfer_pio(3'd6, 8'h80, r);
          end
          3'd2: begin
            for (int i = 0; i < cdb.size(); i++) bset(SCB + i, cdb[i]);
            sii_xfer_dma(3'd2, SCB, cdb.size(), left);
            check("sii cdb sent", left, 0);
          end
          3'd1, 3'd0: begin
            sii_xfer_dma(ds[2:0], SDB + got, len - got, left);
            got = len - left;
          end
          3'd3: begin sii_xfer_pio(3'd3, 0, r); status = r; end
          3'd7: begin sii_xfer_pio(3'd7, 0, r); check("sii message in", r, 0); end
          default: begin $display("FAIL sii phase %0d", ds[2:0]); $finish; end
        endcase
        sa_last = ds[2:0];
      end
    end
  endtask

  // BUS DEVICE RESET as Ultrix sends it to a TZ30: IDENTIFY and 0C in one
  // message out, COMM built from DSTAT 3:0 and CSTAT 6:3, so ATN holds
  // between the bytes only if DSTAT shows it. The target then frees the bus.
  task automatic sii_bdr_test(input int id);
    logic [15:0] ds, cs, cm;
    logic [7:0]  msg [2] = '{8'h80, 8'h0C};
    bit          gone;
    sw(32'h14, 16'(id));
    sw(32'h50, 16'h0408);
    sii_wait(16'h0800, ds, gone);
    check("sii bdr atn in dstat", ds[3:0], 4'hE);
    sw(32'h48, 16'h0080);
    foreach (msg[i]) begin
      sii_wait(16'h0800, ds, gone);
      check("sii bdr phase", ds[2:0], 3'd6);
      sr(32'h50, cm);
      sw(32'h50, i == 0 ? cm | 16'h0008 : cm & ~16'h0008);
      sw(32'h20, {8'd0, msg[i]});
      sr(32'h4C, ds);
      check("sii bdr atn", ds[3], i == 0);
      sr(32'h48, cs);
      sw(32'h4C, 16'h2000);
      sw(32'h50, 16'h0800 | (ds & 16'h000F) | (cs & 16'h0078));
      sii_wait(16'h2000, ds, gone);
      sw(32'h4C, 16'h2000);
    end
    repeat (50) @(posedge clk);
    sr(32'h48, cs);
    check("sii bdr bus free", cs[7:6], 2'b10);
    sr(32'h4C, ds);
    check("sii bdr lines", ds[3:0], 4'h0);
    sw(32'h48, 16'h0080);
    if (cs[6]) sw(32'h50, 16'h0100);
    sw(32'h48, 16'h0080);
  endtask

  // ATN at every phase boundary of a read, then UNIT ATTENTION, reported
  // once, after a BUS DEVICE RESET of the disk, CD-ROM and tape
  task automatic sii_atn_tests();
    logic [2:0] ph [4] = '{3'd2, 3'd1, 3'd3, 3'd7};
    int st, got;
    for (int t = 0; t < 4 + 3 * 6; t++) begin
      int  n  = t < 4 ? -1 : (t - 4) % 6;
      int  id = t < 4 ? 0 : ua_ids[(t - 4) / 6];
      byte c [] = '{8'h00, 0, 0, 0, 0, 0};
      int  len = 0;
      if (t < 4) begin c = '{8'h08, 0, 0, 3, 1, 0}; len = 512; end
      if (n == 2) begin sii_bdr_test(id); c[0] = 8'h12; c[4] = 36; len = 36; end
      if (n == 4) begin c[0] = 8'h03; c[4] = 18; len = 18; end
      if (t < 4) begin
        sa_n = 0; sa_ph = ph[t]; sa_msg = 8'h08; sa_arm = 1'b1;
        for (int k = 0; k < 512; k++) bset(SDB + k, 8'h00);
      end
      sii_cmd(id, c, len, st, got);
      if (t < 4) begin
        check($sformatf("sii atn phase %0d status", ph[t]), st, 0);
        check($sformatf("sii atn phase %0d count", ph[t]), got, 512);
        check($sformatf("sii atn phase %0d message out", ph[t]), sa_n, 1);
        check($sformatf("sii atn phase %0d left for it", ph[t]), sa_from, ph[t]);
        check("sii atn data", {bb(SDB), bb(SDB + 1), bb(SDB + 511)},
              {img[0][1536], img[0][1537], img[0][2047]});
        sa_arm = 1'b0; sa_on = 1'b0;
      end else if (n != 0) begin
        check($sformatf("sii reset id %0d command %0d", id, n), st, n == 3 ? 2 : 0);
        if (n == 4) check("sii reset sense", {bb(SDB + 2), bb(SDB + 12), bb(SDB + 13)}, 24'h062900);
      end
    end
  endtask

  // The PROM's power-up tests 72 (SII as DSSI target) and 73 (initiator)
  // in internal loopback, the CPU playing the other device as they do
  function automatic logic [15:0] par(input logic [7:0] b); return {7'd0, ~^b, b}; endfunction
  task automatic sc1_until(input logic [15:0] want, input bit eq, input string what);
    logic [15:0] v;
    int n = 0;
    do begin
      sr(32'h04, v);
      n++;
      if (n > 2000) begin
        $display("FAIL %s: sc1 %04h", what, v);
        fails++;
        return;
      end
    end while ((v == want) != eq);
  endtask
  task automatic sc1_bit(input int bit_n, input bit val, input string what);
    logic [15:0] v;
    int n = 0;
    do begin
      sr(32'h04, v);
      n++;
      if (n > 2000) begin
        $display("FAIL %s: sc1 %04h", what, v);
        fails++;
        return;
      end
    end while (v[bit_n] != val);
  endtask
  task automatic hw_set(input int k, input logic [15:0] v);
    bset(32'h10 + 2 * k, v[7:0]);
    bset(32'h11 + 2 * k, v[15:8]);
  endtask
  function automatic logic [15:0] hw(input int k);
    return {bb(32'h11 + 2 * k), bb(32'h10 + 2 * k)};
  endfunction

  task automatic sii_lpb_tests();
    byte cmd72[7] = '{8'hE1, 8'h00, 8'h07, 8'h00, 8'h0A, 8'h00, 8'hEC};
    byte dat[11]  = '{8'hFF, 8'h00, 8'h55, 8'hAA, 8'h0F, 8'hF0, 8'hA5, 8'h5A, 8'h00, 8'hFF, 8'hFF};
    logic [15:0] v;
    // 72
    hw_set(0, 0); hw_set(1, 0); hw_set(2, 16'h8000);
    sw(32'h38, 4);
    sw(32'h54, 8); sw(32'h0C, 16'h16); sw(32'h10, 16'h8007); sw(32'h44, 16'h80FF);
    sw(32'h00, 16'h181); sw(32'h04, 16'h080);
    sc1_until(16'h102, 1, "72 selected");
    sw(32'h04, 16'h102);
    for (int i = 0; i < 7; i++) begin
      sc1_bit(4, 1, "72 cmd req");
      sw(32'h00, par(cmd72[i])); sw(32'h04, 16'h122);
      sc1_bit(4, 0, "72 cmd req drop");
      sw(32'h04, 16'h102);
    end
    sc1_until(16'h100, 1, "72 data phase");
    sw(32'h04, 16'h100);
    for (int i = 0; i < 11; i++) begin
      sc1_bit(4, 1, "72 data req");
      sw(32'h00, par(dat[i])); sw(32'h04, 16'h120);
      sc1_bit(4, 0, "72 data req drop");
      sw(32'h04, 16'h100);
    end
    sc1_until(16'h103, 1, "72 status phase");
    sw(32'h04, 16'h103);
    sc1_bit(4, 1, "72 status req");
    sr(32'h00, v); check("72 status", v, 16'h061);
    sw(32'h04, 16'h123);
    sc1_bit(4, 0, "72 status req drop");
    sw(32'h04, 16'h103);
    sc1_until(16'h103, 0, "72 release");
    sw(32'h00, 0); sw(32'h04, 0);
    check("72 done", hw(1), 16'h8000);
    check("72 cmd", {hw(3), hw(4), hw(5)}, 48'h00E1_0007_000A);
    check("72 data", {hw(6), hw(7), hw(8), hw(9), hw(10)}, 80'h00FF_AA55_F00F_5AA5_FF00);
    sw(32'h54, 0); sw(32'h44, 0);

    // 73
    hw_set(0, 0); hw_set(1, 0); hw_set(2, 16'h8000);
    hw_set(3, 16'h00E1); hw_set(4, 16'h0700); hw_set(5, 16'h000A);
    hw_set(6, 10); hw_set(7, 8);
    hw_set(8, 16'h00FF); hw_set(9, 16'hAA55); hw_set(10, 16'hF00F); hw_set(11, 16'h5AA5);
    hw_set(12, 16'hFF00);
    sw(32'h40, 4);
    sw(32'h54, 8); sw(32'h0C, 16'h16); sw(32'h10, 16'h8007); sw(32'h00, 16'h080);
    sw(32'h44, 16'hC0FF);
    sc1_until(16'h081, 1, "73 selecting");
    sw(32'h04, 16'h102);
    begin
      logic [15:0] exp_c[7] = '{16'h1E1, 16'h100, 16'h100, 16'h007, 16'h10A, 16'h100, 16'h0EC};
      logic [15:0] exp_d[11] = '{16'h1FF, 16'h100, 16'h155, 16'h1AA, 16'h10F, 16'h1F0, 16'h1A5,
                                 16'h15A, 16'h100, 16'h1FF, 16'h1FF};
      for (int i = 0; i < 7; i++) begin
        sw(32'h04, 16'h112);
        sc1_bit(5, 1, "73 cmd ack");
        sr(32'h00, v); check($sformatf("73 cmd byte %0d", i), v, exp_c[i]);
        sw(32'h04, 16'h122);
        sc1_bit(5, 0, "73 cmd ack drop");
      end
      sw(32'h04, 16'h100);
      for (int i = 0; i < 11; i++) begin
        sw(32'h04, 16'h110);
        sc1_bit(5, 1, "73 data ack");
        sr(32'h00, v); check($sformatf("73 data byte %0d", i), v, exp_d[i]);
        sw(32'h04, 16'h120);
        sc1_bit(5, 0, "73 data ack drop");
      end
    end
    sw(32'h04, 16'h103);
    sw(32'h00, 16'h061); sw(32'h04, 16'h113);
    sc1_bit(5, 1, "73 status ack");
    sw(32'h04, 16'h123); sw(32'h00, 0);
    sc1_bit(5, 0, "73 status ack drop");
    sw(32'h00, 0); sw(32'h04, 0);
    check("73 done", hw(1), 16'h8000);
    sr(32'h48, v); check("73 cstat", v, 16'h8500);
    sw(32'h48, 16'h0100);
    sr(32'h48, v); check("73 cstat after ldn", v, 16'h0400);
    sw(32'h54, 0); sw(32'h44, 0);
  endtask

  // Writes and reads of several buffers with Main slow and fast, on the
  // 53C94 or the SII; on the 53C94 also a bus reset in the middle of one
  // and the next command straight after
  task automatic cpu_reset();
    cpu_rst <= 1'b1;
    repeat (4) @(posedge clk);
    cpu_rst <= 1'b0;
    @(posedge clk);
  endtask

  // a command on the 53C94 or the SII; data at BUF or SDB
  task automatic any_cmd(input int id, input byte cdb[], input int len, input bit dout,
                         output int st, output int got);
    if (kn01_m) sii_cmd(id, cdb, len, st, got);
    else        cmd(id, cdb, len, dout, st, got);
  endtask
  function automatic logic [7:0] dbyte(input int i); return kn01_m ? bb(SDB + i) : mb(BUF + i); endfunction

  // disk 3, used, given a new image: NOT READY but for INQUIRY and REQUEST
  // SENSE, nothing written, until the CPU's reset
  task automatic hold_tests();
    int st, got, bad;
    byte keep [8192];
    for (int i = 0; i < 8192; i++) keep[i] = img[3][i];
    mount(3, isz[3], 0);
    any_cmd(3, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("held tur", st, 2);
    check("held halt", int'(tg_halt), 1);
    any_cmd(3, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("held sense key", dbyte(2) & 8'h0F, 2);
    check("held sense asc", dbyte(12), 8'h3A);
    any_cmd(3, '{8'h08, 0, 0, 0, 4, 0}, 2048, 0, st, got);
    check("held read", st, 2);
    check("held read count", got, 0);
    for (int i = 0; i < 2048; i++)
      if (kn01_m) bset(SDB + i, 8'(i + 5)); else mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i + 5);
    any_cmd(3, '{8'h0A, 0, 0, 0, 4, 0}, 2048, 1, st, got);
    check("held write", st, 2);
    any_cmd(3, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("held inquiry", st, 0);
    check("held inquiry count", got, 36);
    repeat (2000) @(posedge clk);
    bad = 0;
    for (int i = 0; i < 8192; i++) bad += int'(img[3][i] !== keep[i]);
    check("held image untouched", bad, 0);
    cpu_reset();
    check("released halt", int'(tg_halt), 0);
    any_cmd(3, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("released tur", st, 0);
    any_cmd(3, '{8'h08, 0, 0, 0, 4, 0}, 2048, 0, st, got);
    check("released read", st, 0);
    bad = 0;
    for (int i = 0; i < 2048; i++) bad += int'(dbyte(i) !== img[3][i]);
    check("released read data", bad, 0);
  endtask

  task automatic chunk_tests();
    int st, got, n, b, bad;
    int dl [4] = '{0, 60000, 300, 9000};
    mount(0, isz[0], 0);
    mount(3, isz[3], 0);
    cpu_reset();
    foreach (dl[t]) begin
      hps_delay = dl[t];
      n = t == 0 ? 28 : 9 + $urandom_range(19);
      b = 8 + $urandom_range(8);
      for (int i = 0; i < n * 512; i++)
        if (kn01_m) bset(SDB + i, 8'(i * 7 + (i >> 8) + t));
        else        mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i * 7 + (i >> 8) + t);
      if (kn01_m) sii_cmd(3, '{8'h0A, 0, 0, 8'(b), 8'(n), 0}, n * 512, st, got);
      else        cmd(3, '{8'h0A, 0, 0, 8'(b), 8'(n), 0}, n * 512, 1, st, got);
      check("chunks write status", st, 0);
      bad = 0;
      for (int i = 0; i < n * 512; i++) if (img[3][b * 512 + i] !== 8'(i * 7 + (i >> 8) + t)) bad++;
      check("chunks written", bad, 0);
      if (!kn01_m && t != 0) begin
        short_ok = 1'b1;
        cmd(3, '{8'h08, 0, 0, 8'(b), 8'(n), 0}, 512 + 4096 * (t & 1), 0, st, got);
        short_ok = 1'b0;
        aw(3, 8'h03);
        wait_int();
      end
      if (kn01_m) sii_cmd(0, '{8'h08, 0, 0, 8'(b), 8'(n), 0}, n * 512, st, got);
      else        cmd(0, '{8'h08, 0, 0, 8'(b), 8'(n), 0}, n * 512, 0, st, got);
      check("chunks read status", st, 0);
      check("chunks read count", got, n * 512);
      bad = 0;
      for (int i = 0; i < n * 512; i++)
        if ((kn01_m ? bb(SDB + i) : mb(BUF + i)) !== img[0][b * 512 + i]) bad++;
      check("chunks read", bad, 0);
    end
    hps_delay = 20;
  endtask

  // As give_up_tests, on the SII: the driver gives up on a read (its
  // second 4 KB still to come) and a write (all its data sent) while Main
  // holds them, and selects another target with no disconnect, chip or bus
  // reset; then a select left in progress (no target) and one more select.
  localparam int SDB2 = 32'h4000;
  task automatic sii_give_up_tests();
    logic [15:0] ds, cs;
    logic [7:0]  r;
    bit          gone;
    int          st, got, left, bad, n_new, n;
    byte         cdb [10];
    for (int c = 0; c < 2; c++) begin
      automatic string what = c == 0 ? "sii given-up read" : "sii given-up write";
      if (c == 0) cdb = '{8'h28, 0, 0, 0, 0, 8'd48, 0, 0, 8'd16, 0};
      else        cdb = '{8'h2A, 0, 0, 0, 0, 8'd40, 0, 0, 8'd8, 0};
      for (int i = 0; i < 8192; i++) bset(SDB2 + i, c == 1 ? 8'(i * 5 + 3) : 8'hEE);
      slow_s = 0; slow_n = 400000; slow_k = c == 0;
      sw(32'h14, 16'd0);
      sw(32'h50, 16'h0408);
      n = 0;
      do begin sr(32'h48, cs); n++; end while (!cs[7] && n < 200);
      check({what, ": connected"}, cs[6], 1);
      sw(32'h48, 16'h0080);
      // message out and the CDB, then the data by DMA, not waited for
      forever begin
        sii_wait(16'h0C10, ds, gone);
        if (ds[2:0] == 3'd6) begin
          sii_xfer_pio(3'd6, 8'h80, r);
        end else if (ds[2:0] == 3'd2) begin
          for (int i = 0; i < 10; i++) bset(SCB + i, cdb[i]);
          sii_xfer_dma(3'd2, SCB, 10, left);
        end else break;
      end
      check({what, ": data phase"}, ds[2:0], c == 0 ? 1 : 0);
      sw(32'h2C, 16'(SDB2));
      sw(32'h30, 16'd0);
      sw(32'h28, c == 0 ? 16'h2000 : 16'h1000);
      sw(32'h50, 16'h8800 | CON | {13'd0, ds[2:0]});
      // the driver's timeout
      wait (slow_on);
      repeat (30000) @(posedge clk);
      sr(32'h4C, ds);
      if (c == 0) check({what, ": done before the timeout"}, ds[13], 0);
      sii_cmd(3, '{8'h00, 0, 0, 0, 0, 0}, 0, st, got);
      check({what, ": TEST UNIT READY"}, st, 0);
      check({what, ": Main still holding it"}, slow_n != 0 || sd_ack[0], 1);
      sii_cmd(3, '{8'h08, 0, 0, 8'd2, 8'd2, 0}, 1024, st, got);
      check({what, ": read"}, {st, got}, {32'd0, 32'd1024});
      bad = 0;
      for (int i = 0; i < 1024; i++) bad += int'(bb(SDB + i) !== img[3][2 * 512 + i]);
      check({what, ": read data"}, bad, 0);
      // Main's late answer
      wait (slow_n == 0);
      repeat (3000) @(posedge clk);
      wait ((sd_rd | sd_wr | sd_ack) == 0);
      repeat (3000) @(posedge clk);
      sr(32'h48, cs);
      check({what, ": an interrupt from the old command"}, cs[15:14], 0);
      bad = 0;
      for (int i = (c == 0 ? 4096 : 0); i < 8192; i++)
        bad += int'(bb(SDB2 + i) !== (c == 1 ? 8'(i * 5 + 3) : 8'hEE));
      check({what, ": memory after it was given up"}, bad, 0);
      if (c == 1) begin
        n_new = 0;
        for (int i = 0; i < 4096; i++) n_new += int'(img[0][40 * 512 + i] === 8'(i * 5 + 3));
        check({what, ": whole or nothing"}, n_new == 0 || n_new == 4096, 1);
      end
      sii_cmd(0, '{8'h08, 0, 0, 8'd50, 8'd2, 0}, 1024, st, got);
      check({what, ": read after"}, {st, got}, {32'd0, 32'd1024});
      bad = 0;
      for (int i = 0; i < 1024; i++) bad += int'(bb(SDB + i) !== img[0][50 * 512 + i]);
      check({what, ": data after"}, bad, 0);
    end
    // no target at ID 2, SIP left set; then a select of ID 3
    sw(32'h14, 16'd2);
    sw(32'h50, 16'h0408);
    repeat (2000) @(posedge clk);
    sr(32'h48, cs);
    check("sii select in progress", cs[7:6], 2'b00);
    check("sii select in progress sip", cs[2], 1);
    sii_cmd(3, '{8'h00, 0, 0, 0, 0, 0}, 0, st, got);
    check("sii select while one is in progress", st, 0);
  endtask

  task automatic sii_tests();
    logic [15:0] v;
    int st, got;
    // chip reset, then the registers as the drivers set them
    sw(32'h50, 16'h0080);
    sw(32'h54, 16'h0004);
    sw(32'h10, 16'h8007);
    sw(32'h0C, 16'h001F);
    sr(32'h0C, v); check("sii csr", v, 16'h001F);
    sr(32'h10, v); check("sii id", v, 16'h8007);
    sw(32'h28, 16'hFFFF);
    sr(32'h28, v); check("sii dmlotc 14 bits", v, 16'h3FFF);
    sw_tight(32'h28, 16'h1234);
    sr(32'h28, v); check("sii read straight after a write", v, 16'h1234);
    sw(32'h30, 16'h0007);
    sr(32'h30, v); check("sii dmaddrh", v, 16'h0003);
    sr(32'h4C, v); check("sii tcz clear", v[12], 0);
    sw(32'h28, 16'h0000);
    sr(32'h4C, v); check("sii tcz", v[12], 1);
    sw(32'h48, 16'hFFFF);
    sw(32'h4C, 16'hFFFF);
    sr(32'h48, v); check("sii cstat idle", v, 16'h0000);
    check("sii no irq", k2_ioint[5], 0);

    // bus reset: RST, an interrupt
    sw(32'h50, 16'h4000);
    sr(32'h48, v); check("sii rst", v[13], 1); check("sii ci", v[15], 1);
    repeat (4) @(posedge clk);
    check("sii irq", k2_ioint[5], 1);
    sw(32'h48, 16'h2080);
    sr(32'h48, v); check("sii rst cleared", v, 16'h0000);
    repeat (4) @(posedge clk);
    check("sii irq dropped", k2_ioint[5], 0);

    // no target at ID 2
    sii_cmd(2, '{8'h00, 0, 0, 0, 0, 0}, 0, st, got);
    check("sii no target", st, -3);

    // TEST UNIT READY, READ(6) of blocks 3-4, WRITE(6) to block 5 of ID 3
    sii_cmd(0, '{8'h00, 0, 0, 0, 0, 0}, 0, st, got);
    check("sii tur", st, 0);
    sii_cmd(0, '{8'h08, 0, 0, 3, 2, 0}, 1024, st, got);
    check("sii read status", st, 0);
    check("sii read count", got, 1024);
    for (int i = 0; i < 1024; i++)
      if (bb(SDB + i) !== img[0][3 * 512 + i]) begin
        check($sformatf("sii read byte %0d", i), bb(SDB + i), img[0][3 * 512 + i]);
        break;
      end
    for (int i = 0; i < 512; i++) bset(SDB + i, 8'(i * 13 + 1));
    sii_cmd(3, '{8'h0A, 0, 0, 5, 1, 0}, 512, st, got);
    check("sii write status", st, 0);
    check("sii write count", got, 512);
    for (int i = 0; i < 512; i++)
      if (img[3][5 * 512 + i] !== 8'(i * 13 + 1)) begin
        check($sformatf("sii write byte %0d", i), img[3][5 * 512 + i], 8'(i * 13 + 1));
        break;
      end

    // 16 blocks in one DMA (DMLOTC 0x2000), as the PROM's disk test does
    sii_cmd(0, '{8'h08, 0, 0, 8, 16, 0}, 8192, st, got);
    check("sii read 8k status", st, 0);
    check("sii read 8k count", got, 8192);
    for (int i = 0; i < 8192; i++)
      if (bb(SDB + i) !== img[0][8 * 512 + i]) begin
        check($sformatf("sii read 8k byte %0d", i), bb(SDB + i), img[0][8 * 512 + i]);
        break;
      end

    // INQUIRY for 36 bytes with room for 255: the transfer ends at the
    // status phase, with DMLOTC the bytes not moved
    sii_cmd(0, '{8'h12, 0, 0, 0, 36, 0}, 255, st, got);
    check("sii inquiry status", st, 0);
    check("sii inquiry count", got, 36);
    check("sii inquiry type", bb(SDB), 8'h00);

    sii_give_up_tests();
    sii_atn_tests();

    chunk_tests();
    hold_tests();

    sii_lpb_tests();
  endtask

  task automatic build_tap();
    int p = 0;
    recs = '{100, 512, 0, 33, 4096, 0, 0, -2, -1};
    foreach (recs[i]) begin
      int n = recs[i];
      if (n < 0) begin
        {img[5][p+3], img[5][p+2], img[5][p+1], img[5][p]} = n == -2 ? 32'hFFFEFFFF : 32'hFFFFFFFF;
        p += 4;
      end else begin
        {img[5][p+3], img[5][p+2], img[5][p+1], img[5][p]} = 32'(n);
        p += 4;
        if (n > 0) begin
          for (int k = 0; k < n; k++) img[5][p + k] = 8'(i * 16 + k);
          p += n + (n & 1);
          {img[5][p+3], img[5][p+2], img[5][p+1], img[5][p]} = 32'(n);
          p += 4;
        end
      end
    end
    isz[5] = p;
  endtask


  // ------------------------------------------------------------ tar and .tap writes
  task automatic sense(output logic [7:0] b2, output logic [7:0] k);
    cmd(id_s, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    b2 = mb(BUF + 2);
    k  = mb(BUF + 2) & 8'h0F;
  endtask
  int id_s;

  function automatic void put_str(int s, int a, string t);
    for (int i = 0; i < t.len(); i++) img[s][a + i] = t[i];
  endfunction

  // a tar of one file, 20000 bytes, in a 40960-byte image
  task automatic build_tar();
    int sum = 0;
    string c;
    for (int i = 0; i < 131072; i++) img[5][i] = 8'h00;
    put_str(5, 0, "hello.txt");
    put_str(5, 100, "0000644");
    put_str(5, 108, "0000000");
    put_str(5, 116, "0000000");
    put_str(5, 124, $sformatf("%011o", 20000));
    put_str(5, 136, "00000000000");
    img[5][156] = "0";
    for (int i = 148; i < 156; i++) img[5][i] = " ";
    for (int i = 0; i < 512; i++) sum += int'(byte'(img[5][i])) & 255;
    c = $sformatf("%06o", sum);
    put_str(5, 148, c);
    img[5][154] = 8'h00;
    for (int k = 0; k < 20000; k++) img[5][512 + k] = 8'(k * 7 + 3);
    isz[5] = 40960;
  endtask

  // Ultrix's probe at boot, on a freshly mounted blank tar (all zeros):
  // a bus reset, then INQUIRY first, TEST UNIT READY, REQUEST SENSE, MODE
  // SENSE
  // The driver gives up on a command that waits for Main, with no reset of
  // any kind, and selects again: a write (all its data sent), a read (its
  // second 4 KB still to come) and SYNCHRONIZE CACHE. The new commands run
  // at once; nothing of the old read reaches memory, Main's late answer
  // changes nothing, and the old write lands whole or not at all.
  localparam int BUF2 = 32'hC000;
  byte cdb_w [10] = '{8'h2A, 0, 0, 0, 0, 8'd40, 0, 0, 8'd8, 0};
  byte cdb_r [10] = '{8'h28, 0, 0, 0, 0, 8'd48, 0, 0, 8'd16, 0};
  byte cdb_f [10] = '{8'h35, 0, 0, 0, 0, 0, 0, 0, 0, 0};
  task automatic give_up_tests();
    int st, got, bad, n_new;
    logic [7:0] s;
    for (int c = 0; c < 3; c++) begin
      automatic string what = c == 0 ? "given-up write" : c == 1 ? "given-up read" : "given-up flush";
      repeat (200) @(posedge clk);
      for (int i = 0; i < 8192; i++) mem[(BUF2 + i) >> 2][8 * (i & 3) +: 8] = c == 0 ? 8'(i * 5 + 3) : 8'hEE;
      // reads of new blocks until Main answers one through DDR3, before
      // the CDB goes into the FIFO
      if (c == 2) for (int k = 0; k < 40 && !u_tgt.dd_on; k++) cmd(0, '{8'h08, 0, 0, 8'(1 + k), 8'd1, 0}, 512, 0, st, got);
      if (c == 2) check({what, ": through DDR3"}, u_tgt.dd_on, 1);
      aw(3, 8'h01);
      aw(4, 8'd0);
      if (c == 0) foreach (cdb_w[i]) aw(2, cdb_w[i]);
      if (c == 1) foreach (cdb_r[i]) aw(2, cdb_r[i]);
      if (c == 2) foreach (cdb_f[i]) aw(2, cdb_f[i]);
      // Main slow from the second 4 KB of the read on
      slow_s = 0; slow_n = 400000; slow_k = c == 1;
      aw(3, 8'h41);
      if (c != 2) begin
        wait_int();
        check({what, " select"}, {intr[4], stat[2:0]}, {1'b1, 3'(c == 0 ? 0 : 1)});
        iw(32'h1B0, 0);
        iw(32'h000, BUF2 << 3);
        iw(32'h010, (BUF2 + 4096) << 3);
        csr[18] = c == 1;
        csr[17] = 1'b1;
        iw(32'h100, csr);
        aw(0, 8'd0);
        aw(1, c == 0 ? 8'h10 : 8'h20);
        aw(3, 8'h90);
      end
      // the driver's timeout
      wait (slow_on);
      repeat (30000) @(posedge clk);
      ar(4, s);
      check({what, ": an interrupt before the timeout"}, s[7], 0);
      csr[17] = 1'b0;
      iw(32'h100, csr);
      // no reset: the next commands, Main still holding the old one
      cmd(3, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
      check({what, ": TEST UNIT READY"}, st, 0);
      check({what, ": Main still holding it"}, slow_n != 0 || sd_ack[0], 1);
      cmd(3, '{8'h08, 0, 0, 8'd2, 8'd2, 0}, 1024, 0, st, got);
      check({what, ": read"}, {st, got}, {32'd0, 32'd1024});
      bad = 0;
      for (int i = 0; i < 1024; i++) bad += int'(mb(BUF + i) !== img[3][2 * 512 + i]);
      check({what, ": read data"}, bad, 0);
      // Main's late answer
      wait (slow_n == 0);
      repeat (3000) @(posedge clk);
      wait ((sd_rd | sd_wr | sd_ack) == 0);
      repeat (3000) @(posedge clk);
      ar(4, s);
      check({what, ": an interrupt from the old command"}, s[7], 0);
      bad = 0;
      for (int i = (c == 1 ? 4096 : 0); i < 8192; i++)
        bad += int'(mb(BUF2 + i) !== (c == 0 ? 8'(i * 5 + 3) : 8'hEE));
      check({what, ": memory after it was given up"}, bad, 0);
      if (c == 0) begin
        n_new = 0;
        for (int i = 0; i < 4096; i++) n_new += int'(img[0][40 * 512 + i] === 8'(i * 5 + 3));
        check({what, ": whole or nothing"}, n_new == 0 || n_new == 4096, 1);
      end
      cmd(0, '{8'h08, 0, 0, 8'd50, 8'd2, 0}, 1024, 0, st, got);
      check({what, ": read after"}, {st, got}, {32'd0, 32'd1024});
      bad = 0;
      for (int i = 0; i < 1024; i++) bad += int'(mb(BUF + i) !== img[0][50 * 512 + i]);
      check({what, ": data after"}, bad, 0);
    end
  endtask

  // The same, the select landing while the engine is between two waits
  // (an out byte, its DMA fetch, the clock after it, the drain of a
  // transfer to memory), the target stalled after: kind 0 a PIO selection
  // of a read, 1 a DMA write, 2 a DMA read whose count ends first. The
  // select (to ID 2, nobody) must time out before Main answers.
  logic [3:0] es_wr;
  always @(posedge clk) if (u_io.u_asc.cmd_wr) es_wr <= u_io.u_asc.es;

  task automatic race_trial(input int kind, input int d, output logic [3:0] at);
    int st, got, bad;
    logic [7:0] s, it;
    bit seen = 1'b0;
    automatic string what = $sformatf("select in a transient, kind %0d at %0d", kind, d);
    for (int i = 0; i < 8192; i++) mem[(BUF2 + i) >> 2][8 * (i & 3) +: 8] = kind == 1 ? 8'(i * 5 + 3) : 8'hEE;
    aw(3, 8'h01);
    aw(4, 8'd0);
    slow_s = 0; slow_n = 40000; slow_k = kind == 2;
    if (kind == 1) foreach (cdb_w[i]) aw(2, cdb_w[i]);
    else           foreach (cdb_r[i]) aw(2, cdb_r[i]);
    aw(3, 8'h41);
    if (kind == 0) begin
      aw(4, 8'd2);
    end else begin
      wait_int();
      aw(4, 8'd2);
      iw(32'h1B0, 0);
      iw(32'h000, BUF2 << 3);
      iw(32'h010, (BUF2 + 4096) << 3);
      csr[18] = kind == 2;
      csr[17] = 1'b1;
      iw(32'h100, csr);
      aw(0, 8'd0);
      aw(1, 8'h10);
      aw(3, 8'h90);
      wait (u_io.u_asc.tc == 17'(kind == 1 ? 40 : 1));
      mem_slow = kind == 2;
    end
    repeat (d) @(posedge clk);
    aw(3, 8'h41);
    at = es_wr;
    mem_slow = 1'b0;
    for (int n = 0; n < 1500 && !seen; n++) begin
      ar(4, s);
      if (s[7]) begin
        ar(5, it);
        seen = it[5];
      end
    end
    check({what, ": the select ran"}, seen, 1);
    csr[17] = 1'b0;
    iw(32'h100, csr);
    // let go before it asked Main: no late answer
    if (!slow_on) slow_n = 0;
    wait (slow_n == 0);
    repeat (3000) @(posedge clk);
    wait ((sd_rd | sd_wr | sd_ack) == 0);
    repeat (3000) @(posedge clk);
    ar(4, s);
    check({what, ": an interrupt from the old command"}, s[7], 0);
    if (!seen || s[7]) begin
      aw(3, 8'h03);
      repeat (3000) @(posedge clk);
      ar(4, s); ar(5, it);
      init();
    end
    bad = 0;
    for (int i = (kind == 2 ? 4096 : 0); i < 8192; i++)
      bad += int'(mb(BUF2 + i) !== (kind == 1 ? 8'(i * 5 + 3) : 8'hEE));
    check({what, ": memory after it was given up"}, bad, 0);
    cmd(3, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check({what, ": TEST UNIT READY"}, st, 0);
  endtask

  task automatic give_up_race_tests();
    logic [3:0] at;
    bit hit [3][16];
    for (int kind = 0; kind < 3; kind++) begin
      for (int d = 0; d < 40; d++) begin
        race_trial(kind, d, at);
        hit[kind][at] = 1'b1;
        if (kind == 0 && hit[0][6] && hit[0][8]) break;
        if (kind == 1 && hit[1][7] && hit[1][8]) break;
        if (kind == 2 && hit[2][13]) break;
      end
    end
    check("select landed in E_OUT, E_NEXT, E_OGET, E_DRAIN",
          {hit[0][6], hit[0][8], hit[1][7], hit[1][8], hit[2][13]}, 5'b11111);
  endtask

  task automatic probe_tests();
    logic [7:0] b2, k;
    id_s = 5;
    for (int i = 0; i < 65536; i++) img[5][i] = 8'h00;
    isz[5] = 4194304;
    id6_tape = 1'b1;
    for (int i = 0; i < 65536; i++) img[6][i] = 8'h00;
    isz[6] = 112640;
    // no tape in the drive: it answers, NOT READY, medium not present
    mount(5, 0, 0);
    cmd(5, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("empty inquiry", st, 0);
    check("empty inquiry type", mb(BUF), 8'h01);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("empty tur", st, 2);
    sense(b2, k);
    check("empty key", k, 2);
    check("empty asc", mb(BUF + 12), 8'h3A);
    mount(5, isz[5], 0);
    mount(6, isz[6], 0);
    aw(3, 8'h03);
    wait_int();
    repeat (2000) @(posedge clk);
    cmd(5, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("probe inquiry", st, 0);
    check("probe inquiry type", mb(BUF), 8'h01);
    check("probe inquiry len", got, 36);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("probe tur ua", st, 2);
    sense(b2, k);
    check("probe ua key", k, 6);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("probe tur", st, 0);
    cmd(5, '{8'h1A, 0, 0, 0, 12, 0}, 12, 0, st, got);
    check("probe mode sense", st, 0);
    cmd(5, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("probe inquiry 2", st, 0);
    cmd(6, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("probe id6 inquiry", st, 0);
    cmd(6, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("probe id6 tur ua", st, 2);
    id_s = 6;
    sense(b2, k);
    cmd(6, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("probe id6 tur", st, 0);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("probe tur after id6", st, 0);
    id6_tape = 1'b0;
  endtask

  // a bus reset in the middle of tape commands, then the probe again:
  // nothing but a reset may be needed to get the drive back
  task automatic reset_tests();
    logic [7:0] b2, k;
    id_s = 5;
    build_tar();
    mount(5, isz[5], 0);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    sense(b2, k);
    // a READ of a 10240-byte record with room for 512: the target is left
    // in the data phase
    short_ok = 1'b1;
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 512, 0, st, got);
    short_ok = 1'b0;
    aw(3, 8'h03);
    wait_int();
    repeat (2000) @(posedge clk);
    cmd(5, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("reset data inquiry", st, 0);
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("reset data rewind", st, 0);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("reset data read", st, 0);
    check("reset data read len", got, 10240);
    // a fresh mount, then a reset while block 0 is still on its way
    mount(5, isz[5], 0);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    sense(b2, k);
    hps_delay = 200000;
    aw(4, 8'd5);
    aw(2, 8'h00); aw(2, 0); aw(2, 0); aw(2, 0); aw(2, 0); aw(2, 0);
    aw(3, 8'h41);
    repeat (20000) @(posedge clk);
    aw(3, 8'h03);
    repeat (5000) @(posedge clk);
    ar(4, b2); ar(5, k);
    hps_delay = 20;
    repeat (300000) @(posedge clk);
    cmd(5, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("reset sniff inquiry", st, 0);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("reset sniff tur", st, 0);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("reset sniff read", st, 0);
    check("reset sniff read len", got, 10240);
  endtask

  task automatic tar_tests();
    logic [7:0] b2, k;
    id_s = 5;
    build_tar();
    mount(5, isz[5], 0);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("tar ua", st, 2);
    sense(b2, k);
    for (int r = 0; r < 4; r++) begin
      cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
      check($sformatf("tar rec %0d", r), st, 0);
      check($sformatf("tar rec %0d len", r), got, 10240);
      if (r == 0) begin
        check("tar name", {mb(BUF), mb(BUF + 1), mb(BUF + 2)}, "hel");
        check("tar data", mb(BUF + 512 + 1000), 8'(1000 * 7 + 3));
      end
      if (r == 1) check("tar data 2", mb(BUF + 5), 8'((10240 - 512 + 5) * 7 + 3));
    end
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar fm", st, 2);
    sense(b2, k);
    check("tar fm sense", b2, 8'h80);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar blank", st, 2);
    sense(b2, k);
    check("tar blank sense", b2, 8'h48);
    // a short read: as many bytes as asked, no ILI
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h08, 0, 0, 8'h02, 0, 0}, 512, 0, st, got);
    check("tar 512", st, 0);
    check("tar 512 len", got, 512);
    cmd(5, '{8'h08, 0, 0, 8'h02, 0, 0}, 512, 0, st, got);
    check("tar 512 second", mb(BUF + 9), 8'(9 * 7 + 3));
    // mode sense: not write protected
    cmd(5, '{8'h1A, 0, 0, 0, 12, 0}, 12, 0, st, got);
    check("tar msense wp", mb(BUF + 2), 8'h10);
    // write a new archive: two records, two file marks
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    for (int i = 0; i < 20480; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i * 5 + 1);
    cmd(5, '{8'h0A, 0, 0, 8'h28, 0, 0}, 10240, 1, st, got);
    check("tar write 1", st, 0);
    for (int i = 0; i < 10240; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'((i + 10240) * 5 + 1);
    cmd(5, '{8'h0A, 0, 0, 8'h28, 0, 0}, 10240, 1, st, got);
    check("tar write 2", st, 0);
    cmd(5, '{8'h10, 0, 0, 0, 2, 0}, 0, 0, st, got);
    check("tar wfm", st, 0);
    repeat (2000) @(posedge clk);
    for (int i = 0; i < 20480; i++)
      if (img[5][i] !== 8'(i * 5 + 1)) begin
        check($sformatf("tar image byte %0d", i), img[5][i], 8'(i * 5 + 1));
        break;
      end
    for (int i = 20480; i < 21504; i++)
      if (img[5][i] !== 8'h00) begin
        check($sformatf("tar zero byte %0d", i), img[5][i], 0);
        break;
      end
    check("tar old data kept", img[5][21504 + 5], 8'h00);
    // read it back: two records, the mark, blank
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar reread 1", got, 10240);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar reread 2", mb(BUF + 100), {8'((10340) * 5 + 1)});
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar reread fm", st, 2);
    // SPACE over records and the mark
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h11, 0, 0, 0, 1, 0}, 0, 0, st, got);
    check("tar space 1", st, 0);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar space read 2", mb(BUF + 100), {8'((10340) * 5 + 1)});
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h11, 0, 0, 0, 5, 0}, 0, 0, st, got);
    check("tar space past", st, 2);
    sense(b2, k);
    check("tar space past fm", b2, 8'h80);
    cmd(5, '{8'h11, 0, 8'hFF, 8'hFF, 8'hFF, 0}, 0, 0, st, got);
    check("tar space back over mark", st, 2);
    sense(b2, k);
    check("tar space back fm", b2, 8'h80);
    cmd(5, '{8'h11, 0, 8'hFF, 8'hFF, 8'hFF, 0}, 0, 0, st, got);
    check("tar space back 1", st, 0);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar space back read 2", mb(BUF + 100), {8'((10340) * 5 + 1)});
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h11, 8'h01, 0, 0, 1, 0}, 0, 0, st, got);
    check("tar space fm", st, 0);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("tar read after fm", st, 2);
    sense(b2, k);
    check("tar read after fm sense", b2, 8'h48);
    // writing after the mark: the tape is full
    cmd(5, '{8'h0A, 0, 0, 8'h28, 0, 0}, 10240, 1, st, got);
    check("tar write after mark", st, 2);
    sense(b2, k);
    check("tar overflow key", k, 8'h0D);
    // read only
    mount(5, isz[5], 1);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h0A, 0, 0, 8'h28, 0, 0}, 10240, 1, st, got);
    check("tar ro", st, 2);
    sense(b2, k);
    check("tar ro key", k, 8'h07);
  endtask

  // .tap writes on a blank tape (an end-of-medium marker) at ID 6
  task automatic tap_write_tests();
    logic [7:0] b2, k;
    id_s = 6;
    id6_tape = 1'b1;
    for (int i = 0; i < 4096; i++) img[6][i] = i < 4 ? 8'hFF : 8'h00;
    isz[6] = 4096;
    mount(6, 4096, 0);
    cmd(6, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("id6 tape type", mb(BUF), 1);
    cmd(6, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("tap ua", st, 2);
    sense(b2, k);
    cmd(6, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("tap blank", st, 2);
    sense(b2, k);
    check("tap blank sense", b2, 8'h48);
    for (int i = 0; i < 1000; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i * 3 + 7);
    cmd(6, '{8'h0A, 0, 0, 8'h03, 8'hE8, 0}, 1000, 1, st, got);
    check("tap write 1000", st, 0);
    for (int i = 0; i < 333; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i + 100);
    cmd(6, '{8'h0A, 0, 0, 8'h01, 8'h4D, 0}, 333, 1, st, got);
    check("tap write 333", st, 0);
    cmd(6, '{8'h10, 0, 0, 0, 1, 0}, 0, 0, st, got);
    check("tap wfm", st, 0);
    repeat (2000) @(posedge clk);
    check("tap hdr", {img[6][3], img[6][2], img[6][1], img[6][0]}, 1000);
    check("tap data", img[6][4 + 999], 8'(999 * 3 + 7));
    check("tap trl", {img[6][1007], img[6][1006], img[6][1005], img[6][1004]}, 1000);
    check("tap hdr2", {img[6][1011], img[6][1010], img[6][1009], img[6][1008]}, 333);
    check("tap data2", img[6][1012 + 332], 8'(332 + 100));
    check("tap pad", img[6][1345], 0);
    check("tap trl2", {img[6][1349], img[6][1348], img[6][1347], img[6][1346]}, 333);
    check("tap fm", {img[6][1353], img[6][1352], img[6][1351], img[6][1350]}, 0);
    check("tap eom", {img[6][1357], img[6][1356], img[6][1355], img[6][1354]}, 32'hFFFFFFFF);
    cmd(6, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(6, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("tap read 1000", got, 1000);
    check("tap read byte", mb(BUF + 500), {8'(500 * 3 + 7)});
    cmd(6, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("tap read 333", got, 333);
    cmd(6, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("tap read fm", st, 2);
    cmd(6, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("tap read eom", st, 2);
    sense(b2, k);
    check("tap read eom sense", b2, 8'h48);
    // too long for what is left: VOLUME OVERFLOW, nothing written
    cmd(6, '{8'h0A, 0, 0, 8'h0F, 8'hA0, 0}, 4000, 1, st, got);
    check("tap overflow", st, 2);
    sense(b2, k);
    check("tap overflow key", k, 8'h0D);
    check("tap eom kept", {img[6][1357], img[6][1356], img[6][1355], img[6][1354]}, 32'hFFFFFFFF);
    // space back over the mark and a record, read the 333 again
    cmd(6, '{8'h11, 8'h01, 8'hFF, 8'hFF, 8'hFF, 0}, 0, 0, st, got);
    check("tap bsf", st, 0);
    cmd(6, '{8'h11, 0, 8'hFF, 8'hFF, 8'hFF, 0}, 0, 0, st, got);
    check("tap bsr", st, 0);
    cmd(6, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("tap reread 333", got, 333);
    id6_tape = 1'b0;
  endtask


  // ID 6 is hps_io slot 7, whose bit is Main's read-only bit
  task automatic slot7_tests();
    logic [7:0] b2, k;
    id_s = 6;
    id6_tape = 1'b1;
    for (int i = 0; i < 4096; i++) img[6][i] = i < 4 ? 8'hFF : 8'h00;
    isz[6] = 4096;
    main_mount(7, 4096, 0);
    cmd(6, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    sense(b2, k);
    cmd(6, '{8'h1A, 0, 0, 0, 12, 0}, 12, 0, st, got);
    check("s7 msense wp", mb(BUF + 2), 8'h10);
    // another slot's read-only mount and an eject leave ID 6 alone
    for (int i = 0; i < 4096; i++) img[5][i] = 8'h00;
    isz[5] = 4096;
    main_mount(4, 4096, 1);
    main_mount(0, 0, 1);
    cmd(6, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("s7 kept", st, 0);
    cmd(6, '{8'h1A, 0, 0, 0, 12, 0}, 12, 0, st, got);
    check("s7 still writable", mb(BUF + 2), 8'h10);
    for (int i = 0; i < 512; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i + 1);
    cmd(6, '{8'h0A, 0, 0, 8'h02, 0, 0}, 512, 1, st, got);
    check("s7 write", st, 0);
    repeat (2000) @(posedge clk);
    check("s7 written", {img[6][3], img[6][2], img[6][1], img[6][0]}, 512);
    id_s = 5;
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    sense(b2, k);
    cmd(5, '{8'h1A, 0, 0, 0, 12, 0}, 12, 0, st, got);
    check("s4 ro msense wp", mb(BUF + 2), 8'h90);
    cmd(5, '{8'h0A, 0, 0, 8'h02, 0, 0}, 512, 1, st, got);
    check("s4 ro write", st, 2);
    sense(b2, k);
    check("s4 ro key", k, 8'h07);
    id6_tape = 1'b0;
  endtask

  // +tarsrc=IN +tarout=OUT: IN (a tar made on the host) written as Ultrix
  // tar does (10240-byte records, two file marks) to a blank 128 KB tar
  // image at ID 5, read back, and the image saved to OUT for the host's tar
  task automatic tar_roundtrip(string fin, string fout);
    int fd, n, recs;
    byte src [131072];
    fd = $fopen(fin, "rb");
    n = $fread(src, fd);
    $fclose(fd);
    recs = (n + 10239) / 10240;
    for (int i = 0; i < 131072; i++) img[5][i] = 8'h00;
    isz[5] = 131072;
    mount(5, isz[5], 0);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    for (int r = 0; r < recs; r++) begin
      for (int i = 0; i < 10240; i++)
        mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = r * 10240 + i < n ? src[r * 10240 + i] : 8'h00;
      cmd(5, '{8'h0A, 0, 0, 8'h28, 0, 0}, 10240, 1, st, got);
      check("roundtrip write", st, 0);
    end
    cmd(5, '{8'h10, 0, 0, 0, 2, 0}, 0, 0, st, got);
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    for (int r = 0; r < recs; r++) begin
      cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
      for (int i = 0; i < 10240 && r * 10240 + i < n; i++)
        if (mb(BUF + i) !== src[r * 10240 + i]) begin
          check($sformatf("roundtrip read %0d", r * 10240 + i), mb(BUF + i), src[r * 10240 + i]);
          break;
        end
    end
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("roundtrip fm", st, 2);
    repeat (2000) @(posedge clk);
    fd = $fopen(fout, "wb");
    for (int i = 0; i < isz[5]; i++) $fwrite(fd, "%c", img[5][i]);
    $fclose(fd);
  endtask

  // ------------------------------------------------------------ run
  int st, got;
  byte c[];

  task automatic save_disc(input int n, input bit wave, input string cue);
    int fd;
    fd = $fopen("obj_scsi/cd.bin", "wb");
    for (int i = 0; i < n; i++) $fwrite(fd, "%c", wave ? wave_byte(i) : img[4][i]);
    $fclose(fd);
    fd = $fopen("obj_scsi/cd.cue", "wb");
    $fwrite(fd, "%s", cue);
    $fclose(fd);
  endtask

  // the sense's code
  task automatic asc4(input string what, input int exp);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check({what, " asc"}, mb(BUF + 12), exp);
  endtask

  // that disc in Main's CD module, its unit attention taken
  task automatic insert();
    int n;
    cdm = 1'b1;
    n = cdm_mount("obj_scsi/cd.cue");
    check("disc taken", n != 0, 1);
    mount(4, n, 1);
    cmd(4, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("disc ua", st, 2);
    asc4("disc ua", 8'h28);
  endtask

  // the sub-channel's audio status
  task automatic ast(input string what, input int exp);
    cmd(4, '{8'h42, 0, 8'h40, 8'h01, 0, 0, 0, 0, 8'd16, 0}, 16, 0, st, got);
    check({what, " status"}, st, 0);
    check({what, " len"}, got, 16);
    check({what, " audio status"}, mb(BUF + 1), exp);
  endtask

  task automatic plain_image();
    cdm = 1'b0;
    isz[4] = 64 * 2048;
    for (int i = 0; i < isz[4]; i++) img[4][i] = 8'((i >> 9) * 7 + i + 4);
    mount(4, isz[4], 1);
  endtask

  task automatic play(input int lba, input int n);
    cmd(4, '{8'h45, 0, 0, 0, 0, byte'(lba), 0, 0, byte'(n), 0}, 0, 0, st, got);
    check("play", st, 0);
  endtask

  // A raw BIN of 100 sectors: track 1 MODE1/2352 (0-39), track 2 AUDIO
  // (40-69), track 3 AUDIO (70-99) after a 10-frame PREGAP; audio samples
  // are left = frame * 256, right = -left. The cue arrives with CR LF.
  task automatic cd_audio();
    string cue;
    int ff, lo, abs_lba;
    logic [15:0] l;
    for (int f = 0; f < 100; f++)
      for (int k = 0; k < 2352; k++)
        img[4][f * 2352 + k] = f < 40 ? 8'(f * 13 + k * 7) :
                               (k & 1) == 0 ? 8'd0 : (k & 2) == 0 ? 8'(f) : 8'(-f);
    cue = {"FILE \"cd.bin\" BINARY\r\n",
           "  TRACK 01 MODE1/2352\r\n    INDEX 01 00:00:00\r\n",
           "  TRACK 02 AUDIO\r\n    TITLE \"x y\"\r\n    INDEX 00 00:00:30\r\n    INDEX 01 00:00:40\r\n",
           "  TRACK 03 AUDIO\r\n    PREGAP 00:00:10\r\n    INDEX 01 00:00:70"};
    save_disc(100 * 2352, 1'b0, cue);
    insert();
    cmd(4, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("cdda tur", st, 0);

    // TOC, LBA: tracks at 0, 40, 80 (40 + 30 + 10), lead-out 110
    cmd(4, '{8'h43, 0, 0, 0, 0, 0, 0, 0, 8'd64, 0}, 64, 0, st, got);
    check("toc status", st, 0);
    check("toc len", got, 36);
    check("toc hdr", {mb(BUF), mb(BUF + 1), mb(BUF + 2), mb(BUF + 3)}, 32'h00220103);
    check("toc t1", {mb(BUF + 5), mb(BUF + 6), mb(BUF + 8), mb(BUF + 9), mb(BUF + 10), mb(BUF + 11)}, 48'h14_01_00000000);
    check("toc t2", {mb(BUF + 13), mb(BUF + 14), mb(BUF + 16), mb(BUF + 17), mb(BUF + 18), mb(BUF + 19)}, 48'h10_02_00000028);
    check("toc t3", {mb(BUF + 22), mb(BUF + 24), mb(BUF + 25), mb(BUF + 26), mb(BUF + 27)}, 40'h03_00000050);
    check("toc lo", {mb(BUF + 30), mb(BUF + 32), mb(BUF + 33), mb(BUF + 34), mb(BUF + 35)}, 40'hAA_0000006E);
    // MSF from track 2: 40 + 150 = 00:02:40
    cmd(4, '{8'h43, 8'h02, 0, 0, 0, 0, 2, 0, 8'd64, 0}, 64, 0, st, got);
    check("toc msf len", got, 28);
    check("toc msf t2", {mb(BUF + 8), mb(BUF + 9), mb(BUF + 10), mb(BUF + 11)}, 32'h00000228);
    // the header only (Ultrix's CDROM_TOC_HEADER)
    cmd(4, '{8'h43, 0, 0, 0, 0, 0, 0, 0, 8'd4, 0}, 4, 0, st, got);
    check("toc hdr only", got, 4);

    // data: capacity of track 1 (30 sectors to track 2's INDEX 00, 120 blocks), a 512-byte block
    cmd(4, '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8, 0, st, got);
    check("raw cap last", {mb(BUF), mb(BUF + 1), mb(BUF + 2), mb(BUF + 3)}, 119);
    check("raw cap blen", {mb(BUF + 6), mb(BUF + 7)}, 512);
    cmd(4, '{8'h28, 0, 0, 0, 0, 7, 0, 0, 2, 0}, 1024, 0, st, got);
    check("raw read", got, 1024);
    for (int i = 0; i < 1024; i++) begin
      automatic int a = (7 + i / 512) / 4 * 2352 + 16 + ((7 + i / 512) % 4) * 512 + i % 512;
      if (mb(BUF + i) !== img[4][a]) begin
        check($sformatf("raw byte %0d", i), mb(BUF + i), img[4][a]);
        break;
      end
    end

    // a data read of track 2 (audio), across into it, and past the disc
    cmd(4, '{8'h28, 0, 0, 0, 0, 8'd160, 0, 0, 1, 0}, 512, 0, st, got);
    check("raw read audio", st, 2);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("raw read audio asc", mb(BUF + 12), 8'h64);
    ascq4 = 8'h5A;
    cmd(4, '{8'h28, 0, 0, 0, 0, 8'd160, 0, 0, 1, 0}, 512, 0, st, got);
    ascq4 = -1;
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("raw read audio ascq", {mb(BUF + 12), mb(BUF + 13)}, 16'h645A);
    cmd(4, '{8'h08, 0, 0, 8'd118, 4, 0}, 2048, 0, st, got);
    check("raw read into audio", st, 2);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("raw read into audio asc", mb(BUF + 12), 8'h64);
    cmd(4, '{8'h28, 0, 0, 0, 8'h01, 8'hB8, 0, 0, 1, 0}, 512, 0, st, got);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("raw read past the disc asc", mb(BUF + 12), 8'h21);

    // play LBA 68 for 4: two sectors of track 2, then the pregap ends it
    cmd(4, '{8'h45, 0, 0, 0, 0, 68, 0, 0, 4, 0}, 0, 0, st, got);
    check("play status", st, 0);
    cmd(4, '{8'h42, 0, 8'h40, 8'h01, 0, 0, 0, 0, 8'd16, 0}, 16, 0, st, got);
    check("sub status", mb(BUF + 1), 8'h11);
    check("sub pos", {mb(BUF + 4), mb(BUF + 6), mb(BUF + 7), mb(BUF + 11), mb(BUF + 15)}, 40'h01_02_01_44_1C);
    // a data read while it plays: the slot is shared
    cmd(4, '{8'h28, 0, 0, 0, 0, 8'd110, 0, 0, 1, 0}, 512, 0, st, got);
    check("read in play", mb(BUF + 300), $unsigned(img[4][27 * 2352 + 16 + 2 * 512 + 300]));
    // the samples: 68 * 255 then 69 * 255
    lo = 0;
    for (int n = 0; n < 20000 && lo < 2; n++) begin
      repeat (20) @(posedge clk);
      if (cd_l == 16'(68 * 255) && lo == 0) lo = 1;
      if (cd_l == 16'(69 * 255) && lo == 1) lo = 2;
    end
    check("play samples", lo, 2);
    check("play right", cd_r, 16'(-69 * 255) & 16'hFFFF);
    // pause and resume
    cmd(4, '{8'h4B, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(4, '{8'h42, 0, 8'h40, 8'h01, 0, 0, 0, 0, 8'd16, 0}, 16, 0, st, got);
    check("sub paused", mb(BUF + 1), 8'h12);
    cmd(4, '{8'h4B, 0, 0, 0, 0, 0, 0, 0, 1, 0}, 0, 0, st, got);
    repeat (120000) @(posedge clk);
    cmd(4, '{8'h42, 0, 8'h40, 8'h01, 0, 0, 0, 0, 8'd16, 0}, 16, 0, st, got);
    check("sub done", mb(BUF + 1), 8'h13);
    cmd(4, '{8'h42, 0, 8'h40, 8'h01, 0, 0, 0, 0, 8'd16, 0}, 16, 0, st, got);
    check("sub no status", mb(BUF + 1), 8'h15);

    // track/index 3: starts at file frame 70; MSF play on the data track fails
    cmd(4, '{8'h48, 0, 0, 0, 3, 1, 0, 3, 1, 0}, 0, 0, st, got);
    check("play ti", st, 0);
    cmd(4, '{8'h42, 8'h02, 8'h40, 8'h01, 0, 0, 0, 0, 8'd16, 0}, 16, 0, st, got);
    check("sub ti", {mb(BUF + 6), mb(BUF + 9), mb(BUF + 10), mb(BUF + 11)}, 32'h03_00_03_05);
    cmd(4, '{8'h1B, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(4, '{8'h47, 0, 0, 0, 2, 0, 0, 2, 10, 0}, 0, 0, st, got);
    check("play data", st, 2);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("play data asc", mb(BUF + 12), 8'h64);

    // volume: MODE SELECT page 0E, MODE SENSE reads it back
    for (int i = 0; i < 28; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] =
      8'(i == 3 ? 8 : i == 10 ? 2 : i == 12 ? 8'h0E : i == 13 ? 14 : i == 20 ? 1 : i == 21 ? 8'h80 :
         i == 22 ? 2 : i == 23 ? 8'h40 : 0);
    cmd(4, '{8'h15, 8'h10, 0, 0, 28, 0}, 28, 1, st, got);
    check("vol select", st, 0);
    check("vol", cd_vol, 32'h01800240);
    cmd(4, '{8'h1A, 8'h08, 8'h0E, 0, 20, 0}, 20, 0, st, got);
    check("vol sense", {mb(BUF + 4), mb(BUF + 12), mb(BUF + 13), mb(BUF + 14), mb(BUF + 15)}, 40'h0E_01_80_02_40);

    // volume as Ultrix's CDROM_PLAYBACK_CONTROL sends it: C9, a 10-byte
    // CDB (vendor group 6), 18 parameter bytes (selects and volumes at
    // 10-13); after a TOC whose bytes 7-8 asked for 64, twice
    for (int r = 0; r < 2; r++) begin
      automatic logic [7:0] v = r == 0 ? 8'd64 : 8'd255;
      cmd(4, '{8'h43, 8'h02, 0, 0, 0, 0, 0, 0, 8'd64, 0}, 64, 0, st, got);
      for (int i = 0; i < 20; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] =
        8'(i == 10 ? 1 : i == 11 ? v : i == 12 ? 2 : i == 13 ? v : 0);
      cmd(4, '{8'hC9, 0, 0, 0, 0, 0, 0, 0, 8'd18, 0}, 18, 1, st, got);
      check($sformatf("pbc %0d status", r), st, 0);
      check($sformatf("pbc %0d len", r), got, 18);
      check($sformatf("pbc %0d vol", r), cd_vol, {8'd1, v, 8'd2, v});
      // PLAYBACK STATUS (C4) reads them back
      cmd(4, '{8'hC4, 0, 0, 0, 0, 0, 0, 0, 8'd18, 0}, 18, 0, st, got);
      check($sformatf("pbs %0d", r), {mb(BUF + 10), mb(BUF + 11), mb(BUF + 12), mb(BUF + 13)},
            {8'd1, v, 8'd2, v});
    end

    // CDROM_TOC_ENTRYS as cdplay asks: MSF from track 0, header and the
    // entries in the buffer (4 + 8 per entry)
    cmd(4, '{8'h43, 8'h02, 0, 0, 0, 0, 0, 0, 8'd36, 0}, 36, 0, st, got);
    check("toc u len", got, 36);
    for (int i = 0; i < 4; i++) begin
      automatic int lba = i == 0 ? 0 : i == 1 ? 40 : i == 2 ? 80 : 110;
      automatic int a = lba + 150;
      check($sformatf("toc u %0d", i),
            {mb(BUF + 4 + 8 * i + 1), mb(BUF + 4 + 8 * i + 2), mb(BUF + 4 + 8 * i + 5),
             mb(BUF + 4 + 8 * i + 6), mb(BUF + 4 + 8 * i + 7)},
            {i == 0 ? 8'h14 : 8'h10, i == 3 ? 8'hAA : 8'(i + 1), 8'(a / 4500), 8'(a / 75 % 60),
             8'(a % 75)});
    end
  endtask

  // What happens around a play of that disc: data reads, pause, a seek,
  // resets, a late reply, eject, a new disc
  task automatic cd_events();
    int t0, u0;
    // 16 KB reads all the time, 3000 clocks a request
    hps_delay = 3000;
    cmd(4, '{8'h48, 0, 0, 0, 3, 1, 0, 3, 1, 0}, 0, 0, st, got);
    wait (u_cdda.w0_v);
    u0 = int'(u_cdda.n_und);
    t0 = n_tgt;
    for (int k = 0; k < 3; k++) begin
      automatic int b = 8 * k;
      cmd(4, '{8'h28, 0, 0, 0, 0, byte'(b), 0, 0, 32, 0}, 32 * 512, 0, st, got);
      check("long read", got, 32 * 512);
      for (int i = 0; i < 32 * 512; i++) begin
        automatic int a = (b + i / 512) / 4 * 2352 + 16 + ((b + i / 512) % 4) * 512 + i % 512;
        if (mb(BUF + i) !== img[4][a]) begin
          check($sformatf("long read byte %0d", i), mb(BUF + i), img[4][a]);
          break;
        end
      end
    end
    check("reads beside the play", n_tgt - t0 >= 12, 1);
    check("ticks without a sample", int'(u_cdda.n_und), u0);
    check("still playing", u_cdda.on, 1);
    hps_delay = 20;
    play(82, 20);

    // pause holds the position
    cmd(4, '{8'h4B, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 0, 0, st, got);
    ast("pause", 8'h12);
    t0 = mb(BUF + 11);
    repeat (70000) @(posedge clk);
    ast("still paused", 8'h12);
    check("held position", mb(BUF + 11), t0);
    cmd(4, '{8'h4B, 0, 0, 0, 0, 0, 0, 0, 1, 0}, 0, 0, st, got);
    ast("resume", 8'h11);

    // a seek while the ring fills: nothing of the old play
    play(82, 20);
    wait (u_cdda.w0_v);
    play(90, 5);
    wait (u_cdda.w0_v);
    repeat (300) @(posedge clk);
    check("seek sample", cd_l, 16'(80 * 255));

    // SCSI bus reset
    aw(3, 8'h03);
    wait_int();
    check("reset stops", u_cdda.on, 0);
    repeat (2000) @(posedge clk);
    ast("after a reset", 8'h15);

    // Main late with a reply
    slow4 = 200000;
    ast("late", 8'h15);
    // a bus reset with a reply on its way: the next command gets its own
    slow4 = 0;
    hps_delay = 10000;
    aw(4, 8'd4);
    aw(2, 8'h43); aw(2, 0); aw(2, 0); aw(2, 0); aw(2, 0);
    aw(2, 0); aw(2, 0); aw(2, 0); aw(2, 8'd64); aw(2, 0);
    aw(3, 8'h41);
    wait (sd_rd[4] && tg_lba[4] == 32'hFFFF10);
    aw(3, 8'h03);
    repeat (500) @(posedge clk);
    ar(4, stat); ar(5, intr);
    ast("after a dropped reply", 8'h15);
    // and with its command on its way
    aw(4, 8'd4);
    aw(2, 8'h43); aw(2, 0); aw(2, 0); aw(2, 0); aw(2, 0);
    aw(2, 0); aw(2, 0); aw(2, 0); aw(2, 8'd64); aw(2, 0);
    aw(3, 8'h41);
    wait (sd_wr[4]);
    aw(3, 8'h03);
    repeat (500) @(posedge clk);
    ar(4, stat); ar(5, intr);
    ast("after a dropped command", 8'h15);
    hps_delay = 20;

    // Main without the command: its last reply is not taken
    lost4 = 1'b1;
    cmd(4, '{8'h43, 0, 0, 0, 0, 0, 0, 0, 8'd64, 0}, 64, 0, st, got);
    lost4 = 1'b0;
    check("lost command", st, 2);
    asc4("lost command", 8'h20);

    // a play's samples, all of them; its end is told once
    t0 = n_smp;
    play(108, 2);
    wait (!u_cdda.on);
    check("samples of a play", n_smp - t0, 2 * 588);
    ast("end", 8'h13);
    ast("after the end", 8'h15);

    // eject under a play
    play(82, 20);
    wait (u_cdda.w0_v);
    repeat (40000) @(posedge clk);
    void'(cdm_mount(""));
    mount(4, 0, 1);
    repeat (4) @(posedge clk);
    check("eject stops", u_cdda.on, 0);
    repeat (20000) @(posedge clk);
    check("eject is silent", {cd_l, cd_r}, 0);
    cmd(4, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("no disc", st, -3);

    // a new disc under a play, a command on its way
    insert();
    ast("new disc", 8'h15);
    play(82, 20);
    wait (u_cdda.w0_v);
    hps_delay = 20000;
    fork
      cmd(4, '{8'h43, 0, 0, 0, 0, 0, 0, 0, 8'd64, 0}, 64, 0, st, got);
      begin
        wait (tg_wr[4]);
        repeat (50) @(posedge clk);
        mount(4, cdm_mount("obj_scsi/cd.cue"), 1);
      end
    join
    hps_delay = 20;
    check("changed under a command", st, 2);
    asc4("changed under a command", 8'h28);
    check("a new disc stops", u_cdda.on, 0);
    ast("changed", 8'h15);

    // Main started again, the play unknown to it
    play(82, 20);
    void'(cdm_mount("obj_scsi/cd.cue"));
    repeat (20000) @(posedge clk);
    check("no such play", u_cdda.on, 0);
  endtask

  // A Main without the CD module: the image reads, audio is refused
  task automatic old_main();
    byte ops [] = '{8'h42, 8'h43, 8'h44, 8'h45, 8'h47, 8'h48, 8'h4B, 8'hA5, 8'hC4};
    plain_image();
    cmd(4, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("old ua", st, 2);
    asc4("old ua", 8'h28);
    foreach (ops[k]) begin
      if (ops[k] == 8'hA5) cmd(4, '{ops[k], 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0}, 0, 0, st, got);
      else cmd(4, '{ops[k], 0, 8'h40, 1, 0, 1, 0, 0, 16, 0}, 16, 0, st, got);
      check($sformatf("old %02h", ops[k]), st, 2);
      check($sformatf("old %02h len", ops[k]), got, 0);
      cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
      check($sformatf("old %02h sense", ops[k]), {mb(BUF + 2), mb(BUF + 12)}, 16'h0520);
    end
    cmd(4, '{8'h1B, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("old stop", st, 0);
    for (int i = 0; i < 28; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] =
      8'(i == 3 ? 8 : i == 10 ? 2 : i == 12 ? 8'h0E : i == 13 ? 14 : i > 19 ? 8'h55 : 0);
    cmd(4, '{8'h15, 8'h10, 0, 0, 28, 0}, 28, 1, st, got);
    check("old mode select", st, 0);
    cmd(4, '{8'h28, 0, 0, 0, 0, 8'd255, 0, 0, 2, 0}, 1024, 0, st, got);
    check("old range", st, 2);
    asc4("old range", 8'h21);
    cmd(4, '{8'h28, 0, 0, 0, 0, 8'd240, 0, 0, 16, 0}, 8192, 0, st, got);
    check("old read", got, 8192);
    for (int i = 0; i < 8192; i++)
      if (mb(BUF + i) !== 8'((240 + (i >> 9)) * 7 + i + 4)) begin fails++; $display("FAIL old byte %0d", i); break; end
    for (int i = 0; i < isz[4]; i++)
      if (img[4][i] !== 8'((i >> 9) * 7 + i + 4)) begin fails++; $display("FAIL old image byte %0d", i); break; end
    check("old play", u_cdda.on, 0);

    // a cue sheet as the image: nothing to read, every command ends
    for (int i = 0; i < 300; i++) img[4][i] = 8'(i % 26 + 65);
    isz[4] = 300;
    mount(4, 300, 1);
    cmd(4, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    asc4("old cue ua", 8'h28);
    cmd(4, '{8'h28, 0, 0, 0, 0, 0, 0, 0, 1, 0}, 512, 0, st, got);
    check("old cue read", {st, got}, {32'd2, 32'd0});
    asc4("old cue read", 8'h21);
    cmd(4, '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8, 0, st, got);
    check("old cue capacity", {st, got}, {32'd2, 32'd0});
    asc4("old cue capacity", 8'h20);
    cmd(4, '{8'h43, 0, 0, 0, 0, 0, 0, 0, 8'd64, 0}, 64, 0, st, got);
    check("old cue toc", st, 2);
    plain_image();
  endtask

  task automatic cd_tests();
    old_main();
`ifdef CD_MAIN
    cd_audio();
    cd_events();
    cd_wave();
    cd_tight();
`endif
    plain_image();
  endtask

  // the sequence number outlives a reset: Main still has the last reply
  task automatic seq_test();
    logic [7:0] sq;
    sq = u_tgt.u_seq;
    rst_n <= 1'b0;
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    repeat (5) @(posedge clk);
    check("sequence number", sq != 8'd0 && u_tgt.u_seq == sq, 1);
  endtask

  // The player's output from tick 0: silence until the first sample, then
  // the file's from k0 in order, port 0 both channels mixed, port 1 the
  // right, at volume 255; a tick without a sample fades the held one a
  // step (of 255) toward 0, and samples after a gap come back up a step a
  // tick
  task automatic wave_cmp(input int k0, output int first, output int n, output int gaps,
                          output int zeros, output int bad);
    int ov, sl, sr;
    bit frun;
    logic [15:0] el, er;
    first = -1; n = 0; gaps = 0; zeros = 0; bad = 0;
    ov = 255; frun = 1'b0; sl = 0; sr = 0;
    for (int i = 0; i < 16384; i++) begin
      if (first < 0 && !out_v[i]) begin
        if (out_l[i] != 16'd0 || out_r[i] != 16'd0) begin
          if (bad < 4) $display("FAIL wave tick %0d: %04h %04h before the first sample", i, out_l[i], out_r[i]);
          bad++;
        end
        continue;
      end
      if (first < 0) first = i;
      if (out_v[i]) begin
        sr = int'(signed'(wave_r(k0 + n)));
        sl = (int'(signed'(wave_l(k0 + n))) + sr) >>> 1;
        n++;
        if (!frun) ov = 255;
        else begin
          if (ov == 255) frun = 1'b0;
          if (ov < 255) ov++;
        end
      end else begin
        if (out_v[i - 1]) gaps++;
        zeros++;
        if (ov > 0) ov--;
        frun = 1'b1;
      end
      el = 16'((sl * ov) >>> 8); er = 16'((sr * ov) >>> 8);
      if (out_l[i] !== el || out_r[i] !== er) begin
        if (bad < 4)
          $display("FAIL wave tick %0d (sample %0d, volume %0d): got %04h %04h, expected %04h %04h", i, n, ov,
                   out_l[i], out_r[i], el, er);
        bad++;
      end
    end
    if (bad != 0) fails++;
  endtask

  // CD-DA as on the board: an all-audio disc (a rip's cue: CATALOG, a
  // quoted FILE name, INDEX 00 and 01, CR LF) holding a known
  // waveform, PLAY AUDIO TRACK/INDEX of track 1 with Main slow to answer
  // the first read. The output must be the file's samples from track 1's
  // INDEX 01, in order, one per tick (50 clocks at this CLK_HZ); a stall
  // longer than the ring holds is silence, then the next sample.
  task automatic cd_wave();
    string cue;
    int first, n, gaps, zeros, bad;
    cue = {"CATALOG 0000000000000\r\n",
           "FILE \"cd.bin\" BINARY\r\n",
           "  TRACK 01 AUDIO\r\n    INDEX 00 00:00:00\r\n    INDEX 01 00:00:37\r\n",
           "  TRACK 02 AUDIO\r\n    INDEX 00 00:02:10\r\n    INDEX 01 00:02:30\r\n"};
    save_disc(300 * 2352, 1'b1, cue);
    insert();
    cmd(4, '{8'h43, 0, 0, 0, 0, 0, 0, 0, 8'd64, 0}, 64, 0, st, got);
    check("wave toc", {mb(BUF + 2), mb(BUF + 3), mb(BUF + 8), mb(BUF + 9), mb(BUF + 10), mb(BUF + 11),
                       mb(BUF + 16), mb(BUF + 17), mb(BUF + 18), mb(BUF + 19)}, 80'h01_02_00000025_000000B4);
    // no data track: a data read fails
    cmd(4, '{8'h28, 0, 0, 0, 0, 0, 0, 0, 1, 0}, 512, 0, st, got);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("wave read asc", mb(BUF + 12), 8'h64);

    // full volume, port 0 both channels, port 1 right (MODE SELECT page 0E)
    for (int i = 0; i < 28; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] =
      8'(i == 3 ? 8 : i == 10 ? 2 : i == 12 ? 8'h0E : i == 13 ? 14 : i == 20 ? 3 : i == 21 ? 8'hFF :
         i == 22 ? 2 : i == 23 ? 8'hFF : 0);
    cmd(4, '{8'h15, 8'h10, 0, 0, 28, 0}, 28, 1, st, got);
    check("wave vol", cd_vol, 32'h03FF02FF);

    // Main takes 60000 clocks (1200 samples) over the first read
    fork
      begin wait (u_cdda.on); slow4 = 60000; end
      cmd(4, '{8'h48, 0, 0, 0, 1, 1, 0, 1, 1, 0}, 0, 0, st, got);
    join
    check("wave play", st, 0);
    n_out = 0;
    // then a stall of 10000 samples, more than the ring has by then
    wait (n_out >= 2000);
    slow4 = 500000;
    wait (n_out >= 16384);

    wave_cmp(37 * 588, first, n, gaps, zeros, bad);
    check("wave start", first >= 1100 && first < 1400, 1);
    $display("wave: first %0d, samples %0d, gaps %0d, ticks without a sample %0d", first, n, gaps, zeros);
    check("wave stall", gaps == 1 && zeros > 2000, 1);
    check("wave samples", n > 5000, 1);
    check("wave rate", out_t[2999] - out_t[1999], 50 * 1000);
    cmd(4, '{8'h1B, 0, 0, 0, 0, 0}, 0, 0, st, got);
    repeat (200) @(posedge clk);
  endtask

  // Back to back on two slots: disk reads at ID 0 while the play fetches
  // its sectors, Main as fast as hps_io allows and the next slot's ack a
  // clock after the last one's. Neither may take the other's bytes.
  task automatic cd_tight();
    int first, n, gaps, zeros, bad, b, nb;
    tight = 1'b1;
    hps_delay = 0;
    repeat (300 * 50) @(posedge clk);      // the last play faded out
    cmd(4, '{8'h48, 0, 0, 0, 1, 1, 0, 1, 1, 0}, 0, 0, st, got);
    check("tight play", st, 0);
    n_out = 0;
    for (int r = 0; r < 16; r++) begin
      nb = 1 + r % 8;
      b  = (r * 5) % (64 - nb);
      cmd(0, '{8'h08, 0, 0, 8'(b), 8'(nb), 0}, nb * 512, 0, st, got);
      check("tight read", {st, got}, {32'd0, 32'(nb * 512)});
      bad = 0;
      for (int i = 0; i < nb * 512; i++) if (mb(BUF + i) !== img[0][b * 512 + i]) bad++;
      check($sformatf("tight read %0d data", r), bad, 0);
    end
    check("tight turns", n_out < 16384 && u_cdda.on, 1);
    wait (n_out >= 16384);
    wave_cmp(37 * 588, first, n, gaps, zeros, bad);
    $display("tight: first %0d, samples %0d, gaps %0d, back to back %0d", first, n, gaps, n_b2b);
    check("tight samples", n > 15000 && gaps == 0, 1);
    check("tight back to back", n_b2b > 4, 1);
    cmd(4, '{8'h1B, 0, 0, 0, 0, 0}, 0, 0, st, got);
    repeat (200) @(posedge clk);
    tight = 1'b0;
    hps_delay = 20;
  endtask

  // An Ultrix install tape as the PROM and the installer read it: the
  // boot block and kernel in 512-byte records (4096 asked), "mt fsf 2" to the ROOT
  // dump, the INSTCTRL tar and the first subset in 10240-byte records.
  task automatic install_tape();
    mount(5, 0, 1);
    use_tap = 1'b1;
    mount(5, int'(tapsz), 1);
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h03, 0, 0, 0, 19, 0}, 19, 0, st, got);
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("itape rewind", st, 0);
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("itape boot len", got, 512);
    check("itape boot block", {mb(BUF + 10), mb(BUF + 9), mb(BUF + 8)}, 24'h02757A);
    cmd(5, '{8'h11, 8'h01, 0, 0, 2, 0}, 0, 0, st, got);
    check("itape fsf 2", st, 0);
    check("itape file 2", dbg[20][31:16], 2);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("itape root len", got, 10240);
    check("itape dump magic", {mb(BUF + 25), mb(BUF + 24)}, 60012);
    cmd(5, '{8'h11, 8'h01, 0, 0, 1, 0}, 0, 0, st, got);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("itape instctrl len", got, 10240);
    check("itape tar name", {mb(BUF), mb(BUF + 1), mb(BUF + 2)}, "ULT");
    cmd(5, '{8'h11, 8'h01, 0, 0, 1, 0}, 0, 0, st, got);
    cmd(5, '{8'h08, 0, 0, 8'h28, 0, 0}, 10240, 0, st, got);
    check("itape subset len", got, 10240);
    check("itape compress magic", {mb(BUF), mb(BUF + 1)}, 16'h1F9D);
    check("itape file 4", dbg[20][31:16], 4);
  endtask
  initial begin
    for (int s = 0; s < 5; s++) begin
      isz[s] = s == 4 ? 64 * 2048 : 64 * 512;
      for (int i = 0; i < isz[s]; i++) img[s][i] = 8'((i >> 9) * 7 + i + s);
    end
    build_tap();
    kn01_m = $test$plusargs("kn01");
    begin
      string f;
      if ($value$plusargs("tap=%s", f)) begin
        tapfd = $fopen(f, "rb");
        if (tapfd == 0) begin
          $display("FAIL cannot open %s", f);
          $finish;
        end
        void'($fseek(tapfd, 0, 2));
        tapsz = $ftell(tapfd);
      end
    end
    repeat (10) @(posedge clk);
    rst_n <= 1'b1;
    repeat (10) @(posedge clk);
    mount(0, 64 * 512, 0);
    mount(3, 64 * 512, 0);
    mount(4, 64 * 2048, 1);
    mount(5, isz[5], 1);
    if (kn01_m) begin
      sii_tests();
      if (fails == 0) $display("PASS scsi kn01, %0d requests through DDR3", n_ddr);
      $finish;
    end
    csr[9] = 1'b1;
    iw(32'h100, csr);
    iw(32'h110, 0);
    init();
    if ($test$plusargs("cd")) begin
      cd_tests();
      seq_test();
      if (fails == 0) $display("PASS scsi cd");
      $finish;
    end
    // the PROM's 3/scsi/cntl
    begin
      logic [7:0] v;
      byte tur6 [6] = '{8'h00, 0, 0, 0, 0, 0};
      aw(8, 8'h00);
      for (int i = 0; i < 8; i++) begin
        aw(8, 8'(1 << i));
        ar(8, v);
        check("rd cnfg", v, 255 & (1 << i));
      end
      init();
      aw(3, 8'h01);
      for (int n = 1; n < 16; n++) begin
        aw(2, 8'(n));
        ar(7, v);
        check("fifo flg", v[4:0], n);
      end
      aw(3, 8'h01);
      aw(0, 8'h18);
      aw(3, 8'h80);
      ar(0, v);
      check("cnt xfr", v, 8'h18);
      aw(3, 8'h00);
      init();
      aw(3, 8'h20);
      ar(5, v);
      check("illg cmd", v[6], 1);
      init();
      ar(5, v);
      check("int reg", v, 0);
      aw(8, 8'h37);
      ar(8, v);
      check("rd cnfg 2", v, 8'h37);
      init();
      // a bus reset with CNTLREG1 bit 6 set: no interrupt, and nothing of
      // it in the next one
      aw(8, 8'h57);
      aw(3, 8'h03);
      repeat (2000) @(posedge clk);
      ar(4, v);
      check("reset unreported", v[7], 0);
      aw(8, 8'h17);
      aw(4, 8'd0);
      foreach (tur6[i]) aw(2, tur6[i]);
      aw(3, 8'h41);
      wait_int();
      check("intr after an unreported reset", intr, 8'h18);
      aw(3, 8'h03);
      wait_int();
      repeat (2000) @(posedge clk);
      init();
    end

    // INQUIRY at the disk
    cmd(0, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("inquiry status", st, 0);
    check("inquiry len", got, 36);
    check("inquiry type", mb(BUF), 0);
    check("inquiry vid", {mb(BUF + 8), mb(BUF + 9), mb(BUF + 10)}, "DEC");
    check("inquiry pid", {mb(BUF + 16), mb(BUF + 17), mb(BUF + 18), mb(BUF + 19)}, "RZ58");

    // no target at 2
    cmd(2, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("absent", st, -3);

    // TUR, READ CAPACITY
    cmd(0, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("tur", st, 0);
    cmd(0, '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8, 0, st, got);
    check("cap status", st, 0);
    check("cap last", {mb(BUF), mb(BUF + 1), mb(BUF + 2), mb(BUF + 3)}, 63);
    check("cap blen", {mb(BUF + 6), mb(BUF + 7)}, 512);

    // READ(6) 9 blocks from 5: two DMA chunks
    cmd(0, '{8'h08, 0, 0, 5, 9, 0}, 9 * 512, 0, st, got);
    check("read status", st, 0);
    check("read len", got, 9 * 512);
    for (int i = 0; i < 9 * 512; i++)
      if (mb(BUF + i) !== img[0][5 * 512 + i]) begin
        check($sformatf("read byte %0d", i), mb(BUF + i), img[0][5 * 512 + i]);
        break;
      end

    // WRITE(10) 3 blocks at 20
    for (int i = 0; i < 3 * 512; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i * 3 + 1);
    cmd(0, '{8'h2A, 0, 0, 0, 0, 20, 0, 0, 3, 0}, 3 * 512, 1, st, got);
    check("write status", st, 0);
    repeat (2000) @(posedge clk);
    for (int i = 0; i < 3 * 512; i++)
      if (img[0][20 * 512 + i] !== 8'(i * 3 + 1)) begin
        check($sformatf("write byte %0d", i), img[0][20 * 512 + i], 8'(i * 3 + 1));
        break;
      end
    check("write neighbour", img[0][23 * 512], 8'((23 * 512 >> 9) * 7 + 23 * 512));

    // read beyond the end: check condition, sense ILLEGAL 0x21
    cmd(0, '{8'h28, 0, 0, 0, 0, 62, 0, 0, 4, 0}, 4 * 512, 0, st, got);
    check("range status", st, 2);
    cmd(0, '{8'h03, 0, 0, 0, 19, 0}, 19, 0, st, got);
    check("sense len", got, 18);
    check("sense key", mb(BUF + 2), 5);
    check("sense asc", mb(BUF + 12), 8'h21);

    // MODE SENSE: pages 0, 3 and 3F; one the disk lacks is refused
    cmd(0, '{8'h1A, 0, 8'h00, 0, 12, 0}, 12, 0, st, got);
    check("msense page 0", {st, got}, {32'd0, 32'd12});
    cmd(0, '{8'h1A, 0, 8'h03, 0, 36, 0}, 36, 0, st, got);
    check("msense page 3", {st, got, 24'(mb(BUF + 12))}, {32'd0, 32'd36, 24'h03});
    cmd(0, '{8'h1A, 0, 8'h3F, 0, 255, 0}, 255, 0, st, got);
    check("msense page 3F", {st, got}, {32'd0, 32'd72});
    cmd(0, '{8'h1A, 0, 8'h08, 0, 255, 0}, 255, 0, st, got);
    check("msense page 8", {st, got}, {32'd2, 32'd0});
    cmd(0, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("msense page 8 sense", {mb(BUF + 2), mb(BUF + 12), mb(BUF + 13)}, 24'h052400);

    // VERIFY: in range, past the end, with a byte compare
    cmd(0, '{8'h2F, 0, 0, 0, 0, 60, 0, 0, 4, 0}, 0, 0, st, got);
    check("verify", st, 0);
    cmd(0, '{8'h2F, 0, 0, 0, 0, 61, 0, 0, 4, 0}, 0, 0, st, got);
    check("verify past the end", st, 2);
    cmd(0, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("verify past the end sense", {mb(BUF + 2), mb(BUF + 12), mb(BUF + 13)}, 24'h052100);
    cmd(0, '{8'h2F, 8'h02, 0, 0, 0, 0, 0, 0, 1, 0}, 0, 0, st, got);
    check("verify bytchk", st, 2);
    cmd(0, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("verify bytchk sense", {mb(BUF + 2), mb(BUF + 12), mb(BUF + 13)}, 24'h052400);

    // CD-ROM: unit attention first, then a 512-byte read, then 2048
    cmd(4, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("cd ua", st, 2);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("cd ua key", mb(BUF + 2), 6);
    cmd(4, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("cd type", mb(BUF), 5);
    check("cd rmb", mb(BUF + 1), 8'h80);
    cmd(4, '{8'h08, 0, 0, 3, 1, 0}, 512, 0, st, got);
    check("cd read", st, 0);
    check("cd byte", mb(BUF + 100), img[4][3 * 512 + 100]);
    cmd(4, '{8'h0A, 0, 0, 3, 1, 0}, 512, 1, st, got);
    check("cd write protect", st, 2);
    for (int i = 0; i < 12; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i == 3 ? 8 : i == 10 ? 8 : 0);
    cmd(4, '{8'h15, 8'h10, 0, 0, 12, 0}, 12, 1, st, got);
    check("cd mode select", st, 0);
    cmd(4, '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 8, 0, st, got);
    check("cd cap last", {mb(BUF), mb(BUF + 1), mb(BUF + 2), mb(BUF + 3)}, 63);
    check("cd cap blen", {mb(BUF + 6), mb(BUF + 7)}, 2048);
    cmd(4, '{8'h1A, 0, 8'h0E, 0, 255, 0}, 255, 0, st, got);
    check("cd msense page E", {st, got, 24'(mb(BUF + 12))}, {32'd0, 32'd28, 24'h0E});
    cmd(4, '{8'h1A, 0, 8'h03, 0, 255, 0}, 255, 0, st, got);
    check("cd msense page 3", {st, got}, {32'd2, 32'd0});
    asc4("cd msense page 3", 8'h24);
    cmd(4, '{8'h28, 0, 0, 0, 0, 2, 0, 0, 3, 0}, 3 * 2048, 0, st, got);
    check("cd read 2k", got, 6144);
    check("cd 2k byte", mb(BUF + 5000), img[4][2 * 2048 + 5000]);
    // an LBA past 2^30 blocks of 2048 bytes is out of range, not block 0
    cmd(4, '{8'h28, 0, 8'h40, 0, 0, 0, 0, 0, 1, 0}, 2048, 0, st, got);
    check("cd 2k lba 2^30", st, 2);
    cmd(4, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("cd 2k lba 2^30 asc", mb(BUF + 12), 8'h21);

    cd_tests();

    // tape: unit attention, mode sense and select (as the PROM), reads
    cmd(5, '{8'h00, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("tape ua", st, 2);
    cmd(5, '{8'h03, 0, 0, 0, 19, 0}, 19, 0, st, got);
    cmd(5, '{8'h12, 0, 0, 0, 36, 0}, 36, 0, st, got);
    check("tape type", mb(BUF), 1);
    check("tape pid", {mb(BUF + 16), mb(BUF + 17), mb(BUF + 18), mb(BUF + 19), mb(BUF + 20)}, "TZK30");
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    check("rewind", st, 0);
    cmd(5, '{8'h1A, 0, 0, 0, 12, 0}, 12, 0, st, got);
    check("tape msense", {st, got}, {32'd0, 32'd12});
    // no mode pages: all pages lists none, page 10 or 0F is refused
    cmd(5, '{8'h1A, 0, 8'h3F, 0, 255, 0}, 255, 0, st, got);
    check("tape msense page 3F", {st, got}, {32'd0, 32'd12});
    cmd(5, '{8'h1A, 8'h08, 8'h10, 0, 255, 0}, 255, 0, st, got);
    check("tape msense page 10", {st, got}, {32'd2, 32'd0});
    cmd(5, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("tape msense page 10 sense", {mb(BUF + 2), mb(BUF + 12), mb(BUF + 13)}, 24'h052400);
    cmd(5, '{8'h1A, 0, 8'h0F, 0, 255, 0}, 255, 0, st, got);
    check("tape msense page 0F", {st, got}, {32'd2, 32'd0});
    cmd(5, '{8'h03, 0, 0, 0, 18, 0}, 18, 0, st, got);
    check("tape msense page 0F sense", {mb(BUF + 2), mb(BUF + 12), mb(BUF + 13)}, 24'h052400);
    for (int i = 0; i < 12; i++) mem[(BUF + i) >> 2][8 * (i & 3) +: 8] = 8'(i == 3 ? 8 : 0);
    cmd(5, '{8'h15, 0, 0, 0, 12, 0}, 12, 1, st, got);
    check("tape mselect", st, 0);
    cmd(5, '{8'h05, 0, 0, 0, 0, 0}, 6, 0, st, got);
    check("blimits", got, 6);
    // record 0: 100 bytes for 4096 asked: ILI, residue 3996
    cmd(5, '{8'h08, 0, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("rec0 status", st, 2);
    check("rec0 len", got, 100);
    check("rec0 byte", mb(BUF + 99), 8'(0 * 16 + 99));
    cmd(5, '{8'h03, 0, 0, 0, 19, 0}, 19, 0, st, got);
    check("rec0 ili", mb(BUF + 2), 8'h20);
    check("rec0 info", {mb(BUF + 3), mb(BUF + 4), mb(BUF + 5), mb(BUF + 6)}, 3996);
    // record 1: 512 bytes, SILI
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("rec1 status", st, 0);
    check("rec1 len", got, 512);
    check("rec1 byte", mb(BUF + 511), 8'(1 * 16 + 511));
    // tape mark
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("fm status", st, 2);
    cmd(5, '{8'h03, 0, 0, 0, 19, 0}, 19, 0, st, got);
    check("fm sense", mb(BUF + 2), 8'h80);
    check("tape file", dbg[20][31:16], 1);
    // record 3: 33 bytes (odd)
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("rec3 len", got, 33);
    check("rec3 byte", mb(BUF + 32), 8'(3 * 16 + 32));
    // space back 1 record, read it again
    cmd(5, '{8'h11, 0, 8'hFF, 8'hFF, 8'hFF, 0}, 0, 0, st, got);
    check("space back", st, 0);
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("rec3 again", got, 33);
    // space forward one file mark: over record 4 and the mark
    cmd(5, '{8'h11, 8'h01, 0, 0, 1, 0}, 0, 0, st, got);
    check("space fm", st, 0);
    check("tape file 2", dbg[20][31:16], 2);
    // next: the second mark, then an erase gap: end of medium
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("fm2", st, 2);
    cmd(5, '{8'h08, 8'h02, 0, 8'h10, 0, 0}, 4096, 0, st, got);
    check("eom", st, 2);
    cmd(5, '{8'h03, 0, 0, 0, 19, 0}, 19, 0, st, got);
    check("eom sense", mb(BUF + 2), 8'h48);
    // rewind, read record 0 in fixed mode? no: variable, 100 exactly
    cmd(5, '{8'h01, 0, 0, 0, 0, 0}, 0, 0, st, got);
    cmd(5, '{8'h08, 0, 0, 0, 100, 0}, 100, 0, st, got);
    check("rec0 exact", st, 0);
    check("rec0 exact len", got, 100);

    // a second disk at ID 3
    cmd(3, '{8'h08, 0, 0, 2, 1, 0}, 512, 0, st, got);
    check("id3 read", st, 0);
    check("id3 byte", mb(BUF + 77), img[3][2 * 512 + 77]);

    probe_tests();
    give_up_tests();
    give_up_race_tests();
    reset_tests();
    atn_tests();
    tar_tests();
    tap_write_tests();
    slot7_tests();
    chunk_tests();
    hold_tests();
    begin
      string fi, fo;
      if ($value$plusargs("tarsrc=%s", fi) && $value$plusargs("tarout=%s", fo)) tar_roundtrip(fi, fo);
    end

    if (tapfd != 0) install_tape();

    // SCC1 channel B transmit DMA (the console under Ultrix): 4 characters
    // to the end of a page, then the page end interrupt
    begin
      int n = 0;
      logic [31:0] v;
      localparam int SCC1 = 32'h180000 >> 2;
      // WR4 x16 1 stop, WR3 Rx 8 bits on, WR5 Tx 8 bits on, WR11 BRG clocks,
      // WR12/13 time constant 2, WR14 BRG on from PCLK
      acc(1, SCC1, {16'd0, 8'h04, 8'h00}, q); acc(1, SCC1, {16'd0, 8'h44, 8'h00}, q);
      acc(1, SCC1, {16'd0, 8'h03, 8'h00}, q); acc(1, SCC1, {16'd0, 8'hC1, 8'h00}, q);
      acc(1, SCC1, {16'd0, 8'h05, 8'h00}, q); acc(1, SCC1, {16'd0, 8'h68, 8'h00}, q);
      acc(1, SCC1, {16'd0, 8'h0B, 8'h00}, q); acc(1, SCC1, {16'd0, 8'h50, 8'h00}, q);
      acc(1, SCC1, {16'd0, 8'h0C, 8'h00}, q); acc(1, SCC1, {16'd0, 8'h02, 8'h00}, q);
      acc(1, SCC1, {16'd0, 8'h0D, 8'h00}, q); acc(1, SCC1, {16'd0, 8'h00, 8'h00}, q);
      acc(1, SCC1, {16'd0, 8'h0E, 8'h00}, q); acc(1, SCC1, {16'd0, 8'h03, 8'h00}, q);
      for (int i = 0; i < 4; i++) mem[(32'h3FF0 >> 2) + i] = {16'd0, 8'(8'h41 + i), 8'h00};
      iw(32'h050, 32'h3FF0 << 3);
      csr[29] = 1'b1;
      iw(32'h100, csr);
      do begin
        ir(32'h110, v);
        n++;
      end while (!v[27] && n < 20000);
      check("scc dma page end", v[27], 1);
      check("scc dma sent", u_io.n_qtx, 4);
      check("scc last rr0 txbe seen", u_io.q_tdone[1], 1);
      ir(32'h050, v);
      check("scc tptr", v, 32'h4000 << 3);
      csr[29] = 1'b0;
      iw(32'h100, csr);
      iw(32'h110, 32'h0000FFFF);
      // RR0: channel B of each SCC has CTS, carrier and DSR (SYNC) on,
      // channel A, the keyboard and mouse, none
      for (int s = 0; s < 2; s++) begin
        localparam int SCC0 = 32'h100000 >> 2;
        int b = s ? SCC1 : SCC0;
        for (int c = 0; c < 4; c += 2) begin    // asynchronous, x16
          acc(1, b + c, {16'd0, 8'h04, 8'h00}, q); acc(1, b + c, {16'd0, 8'h44, 8'h00}, q);
        end
        acc(0, b, 0, q);
        check($sformatf("scc%0d b rr0 modem", s), q[13:11], 3'b111);
        acc(0, b + 2, 0, q);
        check($sformatf("scc%0d a rr0 modem", s), q[13:11], 3'b000);
      end
    end

    // after all that the SIR must not show DMA errors
    ir(32'h110, q);
    check("sir errors", q[18:17], 0);

    seq_test();
    if (fails == 0) $display("PASS scsi, %0d requests through DDR3", n_ddr);
    $finish;
  end

  initial begin
    #200ms;
    if (tapfd != 0) #2s;
    $display("FAIL timeout");
    $finish;
  end
endmodule
