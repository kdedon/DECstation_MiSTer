// SCSI targets on the 53C94's bus, backed by the MiSTer's block devices
// (hps_io sd_*, 512-byte blocks), one device per ID (sd lane = ID):
//   ID 0-3   disks
//   ID 4     CD-ROM, read only, 512- or 2048-byte blocks
//   ID 5     tape (kmin_tape unit 0)
//   ID 6     disk, or tape (kmin_tape unit 1) with id6_tape
// One engine serves them all: only one target is connected at a time. The
// tape commands (all but INQUIRY and REQUEST SENSE) run in kmin_tape,
// which moves their data through the engine a byte at a time.
//
// Bus side (see kmin_asc): selection by sb_sel, then the target drives
// sb_bsy, sb_phase and sb_req, a byte per sb_ack, with REQ_GAP clocks
// from an ack to the next REQ. No disconnect, no reselection, no
// synchronous transfer. ATN is checked after the CDB and before every REQ
// after it: with it up the target takes messages out, then goes on.
//
// Image bytes come through two 4 KB buffers (one RAM), each holding up to
// 8 blocks in a row of one slot. A byte outside the current one fetches
// the 8 blocks from its own on (at most to the end of the transfer).
// A disk read sends each block as soon as it is in the buffer, and fetches
// the next 8 into the other buffer meanwhile; a write
// fills one buffer from the bus while the other goes to the image, and
// gives its status when both are written out:
//
//   bus    | chunk 0 | chunk 1 | chunk 2 |
//   image  chunk 0 | chunk 1 | chunk 2 |        (read)
//
// An sd request always runs its handshake to the end: after a reset, an
// abort or a new image its data is dropped, and the next one waits. One
// not yet taken by Main is withdrawn at a new image instead. A new
// image ends its device's command with UNIT ATTENTION; a request of the
// command not yet raised is dropped. A disk given a new image (or none)
// after a command that read or wrote its medium (READ, WRITE, VERIFY,
// FORMAT UNIT) since the CPU's reset is held: it answers INQUIRY and
// REQUEST SENSE, everything else with NOT READY, 3A, until that reset,
// and halt is up meanwhile, for the CPU to be stopped. Only IDs with
// their guard bit set are held; only the reset lets a held one go.
//
// CD audio: Main runs the audio commands, and what else needs the disc's
// tracks. T_AUD writes the CDB, the player's state (kmin_cdda) and a
// parameter list as block CD_CMD of the CD's slot, reads Main's reply from
// CD_REPLY through the byte fetch and passes its play state to kmin_cdda:
//
//   CDB (, data out) | CD_CMD written | CD_REPLY read | data in, status
//
// A Main without this answers with zeros: see au_none.
`default_nettype none

module kmin_scsi_tgt #(
  parameter int REQ_GAP  = 8,       // 3 or more: w_free lags w_buf by a clock
  parameter bit DISK_DDR = 1'b0     // the disks' data through DDR3 (kmin_scsi_ddr)
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        cpu_rst,       // the CPU in reset: held disks released
  input  logic [6:0]  guard,         // per ID: hold a used disk given a new image
  output logic        halt,          // a guarded disk is held

  input  logic        sb_sel,
  input  logic [2:0]  sb_id,
  input  logic        sb_atn,
  input  logic        sb_ack,
  input  logic [7:0]  sb_dout,
  input  logic        sb_rst,
  input  logic        sb_drop,
  output logic        sb_sel_done,
  output logic        sb_sel_ok,
  output logic        sb_bsy,
  output logic        sb_req,
  output logic [2:0]  sb_phase,
  output logic [7:0]  sb_din,

  input  logic              id6_tape,    // ID 6 is a tape (else a disk)
  input  logic [6:0]        img_mounted,
  input  logic              img_readonly,
  input  logic [63:0]       img_size,
  output logic [6:0][31:0]  sd_lba,
  output logic [6:0][5:0]   sd_blk_cnt,
  output logic [6:0]        sd_rd,
  output logic [6:0]        sd_wr,
  input  logic [6:0]        sd_ack,
  input  logic [13:0]       sd_buff_addr,
  input  logic [7:0]        sd_buff_dout,
  output logic [6:0][7:0]   sd_buff_din,
  input  logic              sd_buff_wr,

  // the disks' blocks in DDR3
  output logic        dk_act,
  output logic        dk_rd,
  output logic        dk_we,
  output logic [9:0]  dk_addr,
  output logic [7:0]  dk_burst,
  output logic [63:0] dk_din,
  input  logic        dk_busy,
  input  logic [63:0] dk_dout,
  input  logic        dk_dout_ready,

  // CD audio (kmin_cdda): a byte of Main's reply, the play
  output logic        cd_reset,
  output logic        st_v,
  output logic [3:0]  st_i,
  output logic [7:0]  st_d,
  input  logic [2:0]  cd_play,
  input  logic [19:0] cd_pos,
  input  logic        cd_rstd,
  input  logic [31:0] cd_vol,

  // debug: see the end of the module
  output logic [31:0] dbg_bus,
  output logic [31:0] dbg_cdb0,
  output logic [31:0] dbg_cdb1,
  output logic [31:0] dbg_cdb2,
  output logic [31:0] dbg_lba,
  output logic [31:0] dbg_blocks,
  output logic [31:0] dbg_sd,
  output logic [31:0] dbg_sense,
  output logic [31:0] dbg_cnt,
  output logic [31:0] dbg_tape,
  output logic [31:0] dbg_tlen,
  output logic [31:0] dbg_units,
  output logic [31:0] dbg_tpos
);

  localparam logic [2:0] PH_DOUT = 3'd0, PH_DIN = 3'd1, PH_CMD = 3'd2, PH_STAT = 3'd3,
                         PH_MOUT = 3'd6, PH_MIN = 3'd7;
  localparam logic [2:0] S_CD = 3'd4;
  localparam logic [23:0] CD_CMD = 24'hFFFF00, CD_REPLY = 24'hFFFF10;

  // sense keys
  localparam logic [3:0] K_NONE = 4'h0, K_NREADY = 4'h2, K_MEDIUM = 4'h3, K_ILLEGAL = 4'h5, K_UA = 4'h6, K_PROTECT = 4'h7;

  // ------------------------------------------------------------ images
  // Justification: (reg-a) per ID: mounted, read only, unit attention
  // pending, and from a BUS DEVICE RESET; the size in blocks (8 GB at
  // most).
  logic [6:0]  mnt, ro, ua, ua_bdr;
  logic [23:0] nblk [8];
  logic [2:0]  mnt_slot;
  logic        mnt_ev;

  // cleared with mnt; the reset also keeps it out of a RAM, whose write
  // path misses timing
  always_ff @(posedge clk)
    if (!rst_n)      nblk <= '{default: '0};
    else if (mnt_ev) nblk[mnt_slot] <= img_size[63:33] != 31'd0 ? 24'hFFFFFF : img_size[32:9];

  always_comb begin
    mnt_ev   = img_mounted != 7'd0;
    mnt_slot = 3'd0;
    for (int i = 1; i < 7; i++) if (img_mounted[i]) mnt_slot = 3'(i);
  end

  // ------------------------------------------------------------ sd requests
  // Justification: (reg-a) the request: slot, direction, block, count,
  // the level to hps_io, its state, the buffer; a request waiting for it
  // (sd_go, held until sd_take), sd_orph: the one running has no user, the
  // blocks a read has brought, whether words came and how many. A disk's
  // request goes through kmin_scsi_ddr before hps_io (SD_PRE) and, if Main
  // sent no words, after it (SD_POST). One that ends with only some of its
  // words (Main restarted) runs again; blocks a read already has are kept.
  typedef enum logic [2:0] {SD_IDLE, SD_PRE, SD_REQ, SD_ACT, SD_POST} sd_e;
  sd_e         sd_st;
  logic [2:0]  sd_slot;
  logic        sd_wr_op, sd_lvl, sd_done;
  logic [31:0] sd_lba_q;
  logic [3:0]  sd_n, rx_n;
  logic        sd_buf, sd_orph, sd_take, sd_cxl;
  logic        m_hit;     // a new image in the connected device's slot
  logic        sd_words, sd_all, dd_words, dd_use, dd_done, dd_again, dd_on, dd_we;
  logic [12:0] sd_wn;
  logic [1:0]  sd_set;      // clocks since sd_ack fell: the last byte lands
  logic [11:0] dd_addr;
  logic [7:0]  dd_d;
  logic        sd_go, sd_go_wr, sd_go_fl, sd_go_buf;
  logic        sd_fl, dd_err;   // a flush, Main's E5h reply to it
  logic [31:0] sd_go_lba;
  logic [3:0]  sd_go_n;
  logic [2:0]  slot;

  assign sd_take = sd_st == SD_IDLE && sd_go && !m_hit;
  assign sd_all  = sd_wr_op || sd_fl ? sd_wn == {1'b0, sd_n, 8'd0} : rx_n == sd_n;
  assign dd_use  = DISK_DDR && sd_slot != S_CD;

  // the buffer's hps_io side, from hps_io or from DDR3
  // Justification: (reg-b) off the paths into the buffer.
  logic        x_we;
  logic [11:0] x_addr;
  logic [7:0]  x_d;
  always_ff @(posedge clk) begin
    x_we   <= (sd_st == SD_POST ? dd_we && {1'b0, dd_addr[11:9]} >= rx_n :
               sd_st == SD_ACT && !sd_wr_op && sd_ack[sd_slot] && sd_buff_wr && !sd_fl &&
               {1'b0, sd_buff_addr[11:9]} >= rx_n);
    x_addr <= sd_st == SD_PRE || sd_st == SD_POST ? dd_addr : sd_buff_addr[11:0];
    x_d    <= sd_st == SD_POST ? dd_d : sd_buff_dout;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sd_st   <= SD_IDLE;
      sd_lvl  <= 1'b0;
      sd_done <= 1'b0;
      sd_cxl  <= 1'b0;
      dd_words <= 1'b0;
    end else begin
      sd_done <= 1'b0;
      dd_words <= 1'b0;
      if (mnt_ev && mnt_slot == sd_slot) sd_cxl <= 1'b1;
      unique case (sd_st)
        SD_IDLE: if (sd_take) begin
          sd_cxl   <= 1'b0;
          sd_slot  <= slot;
          sd_wr_op <= sd_go_wr;
          sd_fl    <= sd_go_fl;
          sd_lba_q <= sd_go_lba;
          sd_n     <= sd_go_n;
          sd_buf   <= sd_go_buf;
          rx_n     <= 4'd0;
          sd_lvl   <= !(DISK_DDR && slot != S_CD);
          sd_st    <= DISK_DDR && slot != S_CD ? SD_PRE : SD_REQ;
        end
        // not raised if the image changed meanwhile
        SD_PRE: if (dd_done) begin
          sd_lvl <= !sd_cxl && !(mnt_ev && mnt_slot == sd_slot);
          sd_st  <= sd_cxl || (mnt_ev && mnt_slot == sd_slot) ? SD_IDLE : SD_REQ;
        end
        // withdrawn if the image changes before Main takes it
        SD_REQ: if (sd_ack[sd_slot]) begin
          sd_lvl   <= 1'b0;
          sd_words <= 1'b0;
          sd_wn    <= 13'd0;
          sd_set   <= 2'd0;
          sd_st    <= SD_ACT;
        end else if (sd_cxl || (mnt_ev && mnt_slot == sd_slot)) begin
          sd_lvl <= 1'b0;
          sd_st  <= SD_IDLE;
        end
        // the address is 0 until the first word has gone by
        SD_ACT: begin
          // the address comes a clock behind hps_io's
          if (sd_set == 2'd0) begin
            if (sd_buff_addr[13:1] != 13'd0) sd_words <= 1'b1;
            sd_wn <= sd_buff_addr[13:1];
          end
          if (sd_ack[sd_slot]) sd_set <= 2'd0;
          else if (sd_set != 2'd3) begin
            sd_set <= sd_set + 2'd1;
          end else if (sd_words && sd_all) begin
            sd_done  <= 1'b1;
            dd_words <= dd_use && !sd_fl;
            sd_st    <= SD_IDLE;
          end else if (sd_words || !dd_use) begin
            dd_words <= dd_use && sd_words;
            sd_lvl   <= !dd_use;
            sd_st    <= dd_use ? SD_PRE : SD_REQ;
          end else begin
            sd_st <= SD_POST;
          end
        end
        SD_POST: if (dd_done) begin
          sd_done <= 1'b1;
          sd_st   <= SD_IDLE;
        end else if (dd_again) begin
          sd_st <= SD_PRE;
        end
        default: sd_st <= SD_IDLE;
      endcase
      if (x_we && x_addr[8:0] == 9'd511) rx_n <= rx_n + 4'd1;
    end
  end

  generate if (DISK_DDR) begin : g_ddr
    kmin_scsi_ddr u_ddr (
      .clk, .rst_n,
      .pre (sd_st == SD_PRE), .post (sd_st == SD_POST), .words (dd_words),
      .done (dd_done), .again (dd_again), .on (dd_on),
      .wr (sd_wr_op), .fl (sd_fl), .err (dd_err), .slot (kmin_pkg::id_to_hps(sd_slot)), .lba (sd_lba_q), .n (sd_n),
      .x_addr (dd_addr), .x_we (dd_we), .x_d (dd_d), .x_q (b_q),
      .dk_act, .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout, .dk_dout_ready
    );
  end else begin : g_noddr
    assign {dd_done, dd_again, dd_on, dd_we, dd_addr, dd_d, dd_err} = '0;
    assign {dk_act, dk_rd, dk_we, dk_addr, dk_burst, dk_din} = '0;
    logic unused_dk;
    assign unused_dk = ^{dk_busy, dk_dout, dk_dout_ready, dd_words};
  end endgenerate

  // the disks' and CD's lanes; the tapes' come from kmin_tape
  logic [1:0][31:0] tp_lba;
  logic [1:0][5:0]  tp_blk_cnt;
  logic [1:0]       tp_rd, tp_wr;
  logic [7:0]       tp_din;
  always_comb begin
    for (int i = 0; i < 7; i++) begin
      sd_lba[i]     = sd_lba_q;
      sd_blk_cnt[i] = {2'b00, sd_n - 4'd1};
      sd_rd[i]      = sd_lvl && !sd_wr_op && sd_slot == 3'(i);
      sd_wr[i]      = sd_lvl && sd_wr_op && sd_slot == 3'(i);
    end
    {sd_lba[5], sd_blk_cnt[5], sd_rd[5], sd_wr[5]} = {tp_lba[0], tp_blk_cnt[0], tp_rd[0], tp_wr[0]};
    if (id6_tape)
      {sd_lba[6], sd_blk_cnt[6], sd_rd[6], sd_wr[6]} = {tp_lba[1], tp_blk_cnt[1], tp_rd[1], tp_wr[1]};
  end

  // ------------------------------------------------------------ buffer
  // 2 x 4 KB: hps_io writes sd_buf (reads from the image) or reads it
  // (writes to the image) at sd_buff_addr; the engine reads image bytes
  // from one buffer and writes data out bytes into one. When both write,
  // hps_io's data is a dropped request's.
  logic        t_we;
  logic [12:0] t_waddr, t_raddr;
  logic [7:0]  t_wdata;
  logic        b_we;
  logic [12:0] b_waddr, b_raddr;
  logic [7:0]  b_wdata, b_q;
  logic        hps_reading;

  assign hps_reading = sd_st != SD_IDLE && sd_wr_op;
  assign b_we    = x_we || t_we;
  assign b_waddr = t_we ? t_waddr : {sd_buf, x_addr};
  assign b_wdata = t_we ? t_wdata : x_d;
  assign b_raddr = hps_reading ? {sd_buf, x_addr} : t_raddr;

  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] buff [8192];
  always_ff @(posedge clk) begin
    if (b_we) buff[b_waddr] <= b_wdata;
    b_q <= buff[b_raddr];
  end

  always_comb begin
    for (int i = 0; i < 7; i++) sd_buff_din[i] = b_q;
    sd_buff_din[5] = tp_din;
    if (id6_tape) sd_buff_din[6] = tp_din;
  end

  // ------------------------------------------------------------ byte fetch
  // A byte of the image at (f_blk, f_off) through the window: the current
  // buffer, w_cur. f_end is the first block not to fetch (the end of the
  // transfer or the image). On a disk the window's successor is asked for
  // as soon as the window is (n_want, then n_v) and replaces it at its
  // first byte.
  typedef enum logic [2:0] {F_IDLE, F_DIFF, F_HIT, F_MISS, F_RD1, F_RD2} fs_e;
  // Justification: (reg-a) fetch state, the window (slot, first block,
  // blocks), its successor, which buffers are full, the byte asked for and
  // its result; (reg-b) the window offset, the blocks left and the
  // window's blocks in the buffer, a clock ahead of the hit test.
  fs_e         fs;
  logic        w_valid, w_cur, n_want, n_v;
  logic [1:0]  full;
  logic [2:0]  w_slot;
  logic [23:0] w_blk, f_blk, f_end, f_diff, f_lim;
  logic [3:0]  w_n, n_n, f_n, f_nn, w_have;
  logic [8:0]  f_off;
  logic        f_go, f_done;
  logic [7:0]  f_q;
  logic [23:0] fq_blk, fq_end;
  logic [8:0]  fq_off;
  logic        w_inval, kill, flush, mnt_fl, f_next;
  logic        w_store, w_flush, w_buf;
  logic [23:0] w_blk2;
  logic [3:0]  w_cn;
  logic        f_more, w_same;

  assign w_same = w_valid && w_slot == slot;
  // blocks to fetch at fq_blk, and after those 8
  assign f_n    = f_lim >= 24'd8 ? 4'd8 : f_lim == 24'd0 ? 4'd1 : f_lim[3:0];
  assign f_nn   = f_lim[23:4] != 20'd0 ? 4'd8 : {1'b0, f_lim[2:0]};
  // the window goes, and what is being read for it
  assign flush  = kill || m_hit || w_inval || mnt_fl;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      fs      <= F_IDLE;
      w_valid <= 1'b0;
      w_cur   <= 1'b0;
      n_want  <= 1'b0;
      n_v     <= 1'b0;
      full    <= 2'b00;
      f_done  <= 1'b0;
      sd_go   <= 1'b0;
      sd_orph <= 1'b0;
      mnt_fl  <= 1'b0;
    end else begin
      f_done <= 1'b0;
      mnt_fl <= mnt_ev && mnt_slot == w_slot;
      w_have <= full[w_cur] ? 4'd8 :
                !is_cd && sd_st != SD_IDLE && sd_buf == w_cur && !sd_orph ? rx_n : 4'd0;
      if (sd_take) {sd_go, sd_orph} <= 2'b00;
      if (sd_done && !sd_orph && !sd_fl) full[sd_buf] <= 1'b1;
      if (w_store || w_flush) begin
        sd_go     <= 1'b1;
        sd_go_wr  <= !w_flush;
        sd_go_fl  <= w_flush;
        sd_go_lba <= w_flush ? 32'd0 : 32'(w_blk2);
        sd_go_n   <= w_flush ? 4'd1 : w_cn;
        sd_go_buf <= w_buf;
      end else if (n_want && !sd_go) begin
        n_want       <= 1'b0;
        n_v          <= 1'b1;
        full[~w_cur] <= 1'b0;
        sd_go        <= 1'b1;
        sd_go_wr     <= 1'b0;
        sd_go_fl     <= 1'b0;
        sd_go_lba    <= {8'd0, w_blk + 24'd8};
        sd_go_n      <= n_n;
        sd_go_buf    <= ~w_cur;
      end
      unique case (fs)
        F_IDLE: if (f_go) begin
          fq_blk <= f_blk;
          fq_off <= f_off;
          fq_end <= f_end;
          fs     <= F_DIFF;
        end
        F_DIFF: begin
          f_diff <= fq_blk - w_blk;
          f_lim  <= fq_end - fq_blk;
          fs     <= F_HIT;
        end
        F_HIT: begin
          if (w_same && f_diff < {20'd0, w_n}) begin
            if ({1'b0, f_diff[2:0]} < w_have) fs <= F_RD1;
          end else begin
            f_next <= w_same && f_diff == 24'd8;
            fs     <= F_MISS;
          end
        end
        // the successor's first byte, or a new window
        F_MISS: begin
          if (f_next && n_v) begin
            w_cur  <= ~w_cur;
            w_blk  <= fq_blk;
            w_n    <= n_n;
            n_v    <= 1'b0;
            n_want <= f_more;
            n_n    <= f_nn;
            fs     <= F_DIFF;
          end else if (!sd_go) begin
            w_valid     <= 1'b1;
            w_slot      <= slot;
            w_blk       <= fq_blk;
            w_n         <= f_n;
            n_v         <= 1'b0;
            n_want      <= f_more;
            n_n         <= f_nn;
            full[w_cur] <= 1'b0;
            sd_go       <= 1'b1;
            sd_go_wr    <= 1'b0;
            sd_go_fl    <= 1'b0;
            sd_go_lba   <= 32'(fq_blk);
            sd_go_n     <= f_n;
            sd_go_buf   <= w_cur;
            if (sd_st != SD_IDLE) sd_orph <= 1'b1;
            fs          <= F_DIFF;
          end
        end
        F_RD1: fs <= F_RD2;
        F_RD2: begin
          f_q    <= b_q;
          f_done <= 1'b1;
          fs     <= F_IDLE;
        end
        default: fs <= F_IDLE;
      endcase
      if (flush) begin
        w_valid <= 1'b0;
        n_want  <= 1'b0;
        n_v     <= 1'b0;
        if (kill || m_hit || !(sd_go_wr || sd_go_fl || w_store || w_flush)) begin
          sd_go <= 1'b0;
          if (sd_take || sd_st != SD_IDLE) sd_orph <= 1'b1;
        end
      end
      if (kill || m_hit) begin
        fs     <= F_IDLE;
        f_done <= 1'b0;
      end
    end
  end

  // ------------------------------------------------------------ engine
  typedef enum logic [3:0] {
    T_FREE, T_SEL, T_MOUT, T_CMD, T_EXEC, T_EXEC2, T_EXEC3, T_DIN, T_DOUT, T_WRSD,
    T_TAPE, T_STAT, T_MIN, T_AUD, T_RANGE
  } ts_e;
  typedef enum logic [1:0] {G_INQ, G_SENSE, G_CAP, G_MS} gk_e;
  typedef enum logic [1:0] {U_FILL, U_SEND, U_READ} us_e;

  // Justification: (reg-a) bus signals, engine state, the state after
  // message out, the connection (ID, slot, LUN), the CDB, the command's
  // decode, the data stream (source, position, count), sense data, modes,
  // tape position, debug.
  ts_e         ts, mo_ret;
  logic [2:0]  t_id;
  logic [2:0]  lun;
  logic        idfy, t_idv;
  logic [7:0]  cdb [12];
  logic [3:0]  ci, clen;
  logic [7:0]  status;
  logic [4:0]  gap;
  logic        bsel;                 // byte in hand (in phases)
  logic        x_chg;                // the image changed under the command
  logic        fl_want, fl_sent;     // a flush after the writes, sent
  logic [1:0]  bwait;                // generator latency

  // data in: from the generator or the image
  logic        din_img;
  gk_e         g_kind;
  logic [7:0]  g_idx;
  us_e         us;                   // a command for Main: state, byte
  logic [4:0]  u_idx;
  logic        u_ok;                 // the reply is ours so far
  logic        ms_pg;                // a MODE SELECT list has page 0E
  logic [7:0]  u_seq = 8'd0;         // kept through a reset
  logic [7:0]  g_q;
  logic [23:0] s_blk, s_end;
  logic [31:0] s_cnt;
  logic [8:0]  s_off;

  // command decode
  logic [7:0]  op;
  logic [2:0]  e_lun;
  logic [31:0] x_lba, x_cnt, x_endb;
  logic [23:0] x_nb, x_nbw;
  logic        x_rbad, x_wbad, x_big, x_wprot, x_nodata;
  logic [7:0]  x_sc;                      // the data-in length of a short command

  // writes and parameter lists
  logic        dout_param;
  logic [15:0] p_len, p_idx;
  logic [7:0]  p_bdl;
  logic [23:0] p_blen;
  logic [23:0] w_left;
  logic [12:0] w_idx;
  logic        w_free;               // the buffer to fill is

  // sense
  logic [2:0]  s_slot;
  logic [3:0]  s_key;
  logic [7:0]  s_asc, s_ascq;
  logic        s_fm, s_eom, s_ili, s_iv;
  logic [31:0] s_info;

  // modes
  logic        bs2k;

  // tape: the command handed over, the byte moved, its end seen while a
  // REQ was up
  logic        tp_go, tp_sent, tp_stop, tp_in_take, tp_out_v, tp_fin;
  logic [7:0]  tp_out_d;

  // debug counters
  logic [31:0] n_blocks;
  logic [7:0]  n_sdreq, n_chk, n_ua, n_badop;

  logic [7:0] alloc6;
  assign alloc6 = cdb[4];

  // the device for an ID: the ID itself; 7 is the initiator's
  logic       id_v;
  logic [2:0] id_slot;
  assign id_v    = sb_id != 3'd7;
  assign id_slot = sb_id;

  // command length by group; the vendor groups 6 and 7 (the RRD's C0-C9)
  // are 10 bytes, as Ultrix sends them
  logic [3:0] grp_len;
  always_comb begin
    unique case (sb_dout[7:5])
      3'd1, 3'd2, 3'd6, 3'd7: grp_len = 4'd10;
      3'd5:       grp_len = 4'd12;
      default:    grp_len = 4'd6;
    endcase
  end

  logic is_tape, is_cd, wprot;
  assign is_tape = slot == 3'd5 || (slot == 3'd6 && id6_tape);
  assign is_cd   = slot == S_CD;
  assign f_more  = !is_cd && (f_lim[23:4] != 20'd0 || f_lim[3:0] > 4'd8);
  assign wprot   = is_cd || is_tape || ro[slot];

  // MODE SENSE(6) length: header, block descriptor unless DBD, pages:
  // disk 1 (12), 3 (24), 4 (24), 3F (60); CD 1 (12), 0E (16), 3F (28)
  logic [7:0]  ms_total;
  logic [5:0]  pg;
  logic        dbd, ms_bad;
  always_comb begin
    pg  = cdb[2][5:0];
    dbd = cdb[1][3];
    ms_bad = !(pg == 6'h00 || pg == 6'h01 || pg == 6'h3F ||
               (is_cd ? pg == 6'h0E : pg == 6'h03 || pg == 6'h04));
    if (is_cd) ms_total = 8'(12 - (dbd ? 8 : 0)) + (pg == 6'h01 ? 8'd12 : pg == 6'h0E ? 8'd16 :
                          pg == 6'h3F ? 8'd28 : 8'd0);
    else       ms_total = 8'(12 - (dbd ? 8 : 0)) + (pg == 6'h01 ? 8'd12 : pg == 6'h03 ? 8'd24 :
                          pg == 6'h04 ? 8'd24 : pg == 6'h3F ? 8'd60 : 8'd0);
  end


  logic [23:0] nb, cap_blocks;
  logic        cd_nodata;            // a disc with no data: 512 bytes
  assign nb         = nblk[slot];
  assign cap_blocks = bs2k && is_cd ? {2'b00, nb[23:2]} : nb;
  assign cd_nodata  = is_cd && nb[23:2] == 22'd0;

  // the CD audio commands (aud_op registered with op)
  function automatic logic is_aud(input logic [7:0] o);
    unique case (o)
      8'h1B, 8'h42, 8'h43, 8'h44, 8'h45, 8'h47, 8'h48, 8'h49, 8'h4B, 8'hA5, 8'hA9,
      8'hC0, 8'hC4, 8'hC6, 8'hC7, 8'hC8, 8'hC9: return 1'b1;
      default: return 1'b0;
    endcase
  endfunction
  logic aud_op;
  assign cd_reset = sb_rst;
  // Justification: (reg-b) the reply byte to kmin_cdda, registered: its
  // stop and start reach a RAM write enable there.
  always_ff @(posedge clk) begin
    st_v <= ts == T_AUD && us == U_READ && f_done && u_ok;
    st_i <= u_idx[3:0];
    st_d <= f_q;
  end

  // byte u_idx of the command, and of a reply's head
  logic [7:0] u_cmd, u_sig;
  always_comb begin
    unique case (u_idx)
      5'd12:   u_cmd = u_seq;
      5'd13:   u_cmd = {6'd0, bs2k, cd_rstd};
      5'd14:   u_cmd = {5'd0, cd_play};
      5'd15, 5'd16: u_cmd = 8'd0;
      5'd17:   u_cmd = {4'd0, cd_pos[19:16]};
      5'd18:   u_cmd = cd_pos[15:8];
      5'd19:   u_cmd = cd_pos[7:0];
      default: u_cmd = cdb[u_idx[3:0]];
    endcase
    unique case (u_idx[2:0])
      3'd0, 3'd2: u_sig = "D";
      3'd1:       u_sig = "C";
      3'd3:       u_sig = "A";
      default:    u_sig = u_seq;
    endcase
  end

  // No reply: START STOP UNIT and MODE SELECT are good, a READ was out of
  // range, the rest is not known here.
  logic au_read, au_none;
  assign au_read = op == 8'h08 || op == 8'h28;
  assign au_none = !u_ok && op != 8'h1B && op != 8'h15;

  logic byte_in_done;   // an in byte was taken
  assign byte_in_done = sb_req && sb_ack;

  logic tape_on;        // kmin_tape has the command
  assign tape_on = ts == T_TAPE || (ts == T_MOUT && mo_ret == T_TAPE);
  assign m_hit   = mnt_ev && mnt_slot == slot && ts != T_FREE && !is_tape;

  // the image changed: no more of the command's data
  logic chg;
  assign chg = x_chg || m_hit;
  assign fl_want = dd_on && !is_cd && !is_tape && (op == 8'h35 || (op == 8'h2A && cdb[1][3]));

  // Justification: (reg-a) per disk: a command that reads or writes the
  // medium since the CPU's reset; a mount after one, held until that reset.
  logic [6:0] used, held;
  logic       use_ev, med_op;
  always_comb begin
    unique case (op)
      8'h04, 8'h08, 8'h0A, 8'h28, 8'h2A, 8'h2F: med_op = 1'b1;
      default:                                  med_op = 1'b0;
    endcase
  end
  assign use_ev = ts == T_EXEC3 && !is_tape && !is_cd && med_op;
  always_ff @(posedge clk) begin
    if (!rst_n || cpu_rst) begin
      used <= 7'd0;
      held <= 7'd0;
    end else begin
      if (use_ev)                                     used[slot]     <= 1'b1;
      if (mnt_ev && used[mnt_slot] && guard[mnt_slot] && !(mnt_slot == 3'd6 && id6_tape))
        held[mnt_slot] <= 1'b1;
    end
  end
  assign halt = held != 7'd0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ts          <= T_FREE;
      sb_bsy      <= 1'b0;
      sb_req      <= 1'b0;
      sb_phase    <= 3'd0;
      sb_sel_done <= 1'b0;
      sb_sel_ok   <= 1'b0;
      mnt         <= 7'd0;
      ro          <= 7'd0;
      ua          <= 7'd0;
      ua_bdr      <= 7'd0;
      bs2k        <= 1'b0;
      tp_go       <= 1'b0;
      tp_stop     <= 1'b0;
      tp_in_take  <= 1'b0;
      tp_out_v    <= 1'b0;
      tp_fin      <= 1'b0;
      s_key       <= K_NONE;
      s_fm        <= 1'b0;
      s_eom       <= 1'b0;
      s_ili       <= 1'b0;
      s_iv        <= 1'b0;
      s_asc       <= 8'd0;
      s_ascq      <= 8'd0;
      s_info      <= 32'd0;
      s_slot      <= 3'd0;
      f_go        <= 1'b0;
      t_we        <= 1'b0;
      w_inval     <= 1'b0;
      kill        <= 1'b0;
      x_chg       <= 1'b0;
      w_store     <= 1'b0;
      w_flush     <= 1'b0;
      w_buf       <= 1'b0;
      w_free      <= 1'b0;
      gap         <= 5'd0;
      n_blocks    <= 32'd0;
      n_sdreq     <= 8'd0;
      n_chk       <= 8'd0;
      n_ua        <= 8'd0;
      n_badop     <= 8'd0;
    end else begin
      sb_sel_done <= 1'b0;
      f_go        <= 1'b0;
      t_we        <= 1'b0;
      w_inval     <= 1'b0;
      kill        <= 1'b0;
      w_store     <= 1'b0;
      w_flush     <= 1'b0;
      w_free      <= !sd_go && !(sd_st != SD_IDLE && sd_buf == w_buf);
      tp_go       <= 1'b0;
      tp_stop     <= 1'b0;
      tp_in_take  <= 1'b0;
      tp_out_v    <= 1'b0;
      if (gap != 5'd0) gap <= gap - 5'd1;
      if (sd_take) n_sdreq <= n_sdreq + 8'd1;

      // a full buffer handed over: the next chunk in the other one
      if (w_store) begin
        n_blocks <= n_blocks + {28'd0, w_cn};
        w_blk2   <= w_blk2 + {20'd0, w_cn};
        w_left   <= w_left - {20'd0, w_cn};
        w_cn     <= w_left - {20'd0, w_cn} >= 24'd8 ? 4'd8 : 4'(w_left - {20'd0, w_cn});
        w_idx    <= 13'd0;
        w_buf    <= ~w_buf;
      end

      // a mount: size and read-only taken; removable media report it
      if (mnt_ev) begin
        // a CD below 2048 bytes is a disc without data
        mnt[mnt_slot]  <= mnt_slot == S_CD ? img_size != 64'd0 : img_size[63:9] != 55'd0;
        ro[mnt_slot]   <= img_readonly;
        if (mnt_slot == S_CD || mnt_slot == 3'd5 || (mnt_slot == 3'd6 && id6_tape))
          {ua[mnt_slot], ua_bdr[mnt_slot]} <= {img_size != 64'd0, 1'b0};
        if (mnt_slot == S_CD) bs2k <= 1'b0;
      end

      if (m_hit) x_chg <= 1'b1;

      if (sb_rst || sb_drop) begin
        tp_stop  <= tape_on;
        tp_fin   <= 1'b0;
        kill     <= 1'b1;
        ts       <= T_FREE;
        sb_bsy   <= 1'b0;
        sb_req   <= 1'b0;
        if (sb_rst) bs2k <= 1'b0;
      end else begin
        unique case (ts)
          T_FREE: begin
            sb_bsy <= 1'b0;
            sb_req <= 1'b0;
            if (sb_sel) begin
              x_chg <= 1'b0;
              t_id <= sb_id;
              t_idv <= id_v;
              slot <= id_slot;
              ts   <= T_SEL;
            end
          end

          T_SEL: begin
            sb_sel_done <= 1'b1;
            // a tape drive answers with no tape in it
            sb_sel_ok   <= t_idv && (mnt[slot] || is_tape || held[slot]);
            idfy        <= 1'b0;
            mo_ret      <= T_CMD;
            ci          <= 4'd0;
            clen        <= 4'd6;
            if (t_idv && (mnt[slot] || is_tape || held[slot])) begin
              sb_bsy   <= 1'b1;
              sb_phase <= sb_atn ? PH_MOUT : PH_CMD;
              ts       <= sb_atn ? T_MOUT : T_CMD;
            end else begin
              ts <= T_FREE;
            end
          end

          // message out while ATN; then mo_ret, or bus free after ABORT
          // or BUS DEVICE RESET
          T_MOUT: begin
            sb_phase <= PH_MOUT;
            if (!sb_req && gap == 5'd0) sb_req <= 1'b1;
            if (sb_req && sb_ack) begin
              sb_req <= 1'b0;
              gap    <= 5'(REQ_GAP);
              if (sb_dout[7] && mo_ret == T_CMD) begin
                idfy <= 1'b1;
                lun  <= sb_dout[2:0];
              end
              if (sb_dout == 8'h06 || sb_dout == 8'h0C) begin
                ts      <= T_FREE;
                kill    <= 1'b1;
                tp_stop <= tape_on;
                if (sb_dout == 8'h0C) {ua[slot], ua_bdr[slot]} <= 2'b11;
              end else if (!sb_atn) begin
                ts <= mo_ret;
              end
            end
          end

          T_CMD: begin
            sb_phase <= PH_CMD;
            if (!sb_req && gap == 5'd0) sb_req <= 1'b1;
            if (sb_req && sb_ack) begin
              sb_req  <= 1'b0;
              gap     <= 5'(REQ_GAP);
              cdb[ci] <= sb_dout;
              ci      <= ci + 4'd1;
              if (ci == 4'd0) clen <= grp_len;
              if ((ci == 4'd0 ? grp_len : clen) == ci + 4'd1) begin
                mo_ret <= T_EXEC;
                ts     <= sb_atn ? T_MOUT : T_EXEC;
              end
            end
          end

          // decode
          T_EXEC: begin
            op     <= cdb[0];
            aud_op <= is_aud(cdb[0]);
            e_lun  <= idfy ? lun : cdb[1][7:5];
            if (cdb[0][7:5] == 3'd0) begin
              x_lba <= {11'd0, cdb[1][4:0], cdb[2], cdb[3]};
              x_cnt <= {23'd0, cdb[4] == 8'd0, cdb[4]};
            end else begin
              x_lba <= {cdb[2], cdb[3], cdb[4], cdb[5]};
              x_cnt <= {16'd0, cdb[7], cdb[8]};
            end
            ts <= T_EXEC2;
          end

          // blocks in 512-byte units, the end of the transfer
          T_EXEC2: begin
            // 2048-byte blocks: an LBA too big for 512-byte units is out of range
            x_big <= is_cd && bs2k && x_lba[31:30] != 2'd0;
            if (is_cd && bs2k) begin
              x_lba <= {x_lba[29:0], 2'b00};
              x_cnt <= {x_cnt[29:0], 2'b00};
              x_endb <= {x_lba[29:0], 2'b00} + {x_cnt[29:0], 2'b00};
            end else begin
              x_endb <= x_lba + x_cnt;
            end
            if (op == 8'h12)      x_sc <= alloc6 > 8'd36 ? 8'd36 : alloc6;
            else if (op == 8'h03) x_sc <= alloc6 == 8'd0 ? 8'd4 : alloc6 > 8'd18 ? 8'd18 : alloc6;
            else                  x_sc <= op == 8'h25 ? 8'd8 : alloc6 > ms_total ? ms_total : alloc6;
            x_nb  <= nb;
            x_nbw <= nblk[slot];
            x_nodata <= cd_nodata;
            ts    <= T_RANGE;
          end

          // the transfer against the medium's size, a clock of its own
          T_RANGE: begin
            x_rbad  <= x_endb > 32'(x_nb) || x_endb < x_lba || x_big || x_nodata;
            x_wbad  <= x_endb > 32'(x_nbw) || x_endb < x_lba || x_big;
            x_wprot <= wprot;
            ts      <= T_EXEC3;
          end

          T_EXEC3: begin
            status <= 8'h00;
            // sense is kept only for a REQUEST SENSE
            if (op != 8'h03) begin
              s_key <= K_NONE;
              s_asc <= 8'h00;
              s_ascq <= 8'h00;
              s_fm  <= 1'b0;
              s_eom <= 1'b0;
              s_ili <= 1'b0;
              s_iv  <= 1'b0;
            end
            s_slot <= slot;
            ts     <= T_STAT;
            din_img  <= 1'b0;
            tp_sent  <= 1'b0;
            g_idx    <= 8'd0;
            us       <= U_FILL;
            fl_sent  <= 1'b0;
            u_idx    <= 5'd0;
            ms_pg    <= 1'b0;
            bwait    <= 2'd0;
            bsel     <= 1'b0;
            if (op == 8'h12) begin
              g_kind <= G_INQ;
              s_cnt  <= {24'd0, x_sc};
              ts     <= alloc6 == 8'd0 ? T_STAT : T_DIN;
            end else if (op == 8'h03) begin
              g_kind <= G_SENSE;
              s_cnt  <= {24'd0, x_sc};
              ts     <= T_DIN;
              if (e_lun != 3'd0) begin
                s_key <= K_ILLEGAL;
                s_asc <= 8'h25;
              end else if (s_slot != slot) begin
                s_key <= K_NONE;
                s_asc <= 8'h00;
                s_ascq <= 8'h00;
                s_fm  <= 1'b0;
                s_eom <= 1'b0;
                s_ili <= 1'b0;
                s_iv  <= 1'b0;
              end
            end else if (e_lun != 3'd0) begin
              status <= 8'h02;
              s_key  <= K_ILLEGAL;
              s_asc  <= 8'h25;
            end else if (ua[slot] || x_chg) begin
              {ua[slot], ua_bdr[slot]} <= 2'b00;
              status   <= 8'h02;
              s_key    <= K_UA;
              s_asc    <= ua_bdr[slot] && !x_chg ? 8'h29 : 8'h28;
              n_ua     <= n_ua + 8'd1;
            end else if (held[slot] || (is_tape && !mnt[slot])) begin
              status <= 8'h02;
              s_key  <= K_NREADY;
              s_asc  <= 8'h3A;
            end else if (is_tape) begin
              ts <= T_TAPE;
            end else if (is_cd && (aud_op || (op == 8'h25 && x_nodata) || (au_read && x_rbad))) begin
              w_inval <= 1'b1;
              ts      <= T_AUD;
              if (op == 8'hC9 && {cdb[7], cdb[8]} != 16'd0) begin
                dout_param <= 1'b1;
                p_len      <= {cdb[7], cdb[8]};
                p_idx      <= 16'd0;
                p_bdl      <= 8'd0;
                p_blen     <= 24'd0;
                ts         <= T_DOUT;
              end
            end else begin
              // disk, CD-ROM
              unique case (op)
                8'h00, 8'h01, 8'h04, 8'h0B, 8'h16, 8'h17, 8'h1B, 8'h1E, 8'h2B: ;
                8'h35: ts <= T_WRSD;
                // VERIFY: no byte compare
                8'h2F: if (cdb[1][1] || x_rbad) begin
                  status <= 8'h02;
                  s_key  <= K_ILLEGAL;
                  s_asc  <= cdb[1][1] ? 8'h24 : 8'h21;
                end
                8'h1D: begin
                  // SEND DIAGNOSTIC: a parameter list is taken and dropped
                  dout_param <= 1'b1;
                  p_len      <= {cdb[3], cdb[4]};
                  w_inval    <= is_cd;
                  p_idx      <= 16'd0;
                  p_bdl      <= 8'd0;
                  p_blen     <= 24'd0;
                  ts         <= {cdb[3], cdb[4]} == 16'd0 ? T_STAT : T_DOUT;
                end
                8'h15: begin
                  dout_param <= 1'b1;
                  p_len      <= {8'd0, alloc6};
                  w_inval    <= is_cd;
                  p_idx      <= 16'd0;
                  p_bdl      <= 8'd0;
                  p_blen     <= 24'd0;
                  ts         <= alloc6 == 8'd0 ? T_STAT : T_DOUT;
                end
                8'h25: begin
                  g_kind <= G_CAP;
                  s_cnt  <= {24'd0, x_sc};
                  ts     <= T_DIN;
                end
                8'h1A: if (ms_bad) begin
                  status <= 8'h02;
                  s_key  <= K_ILLEGAL;
                  s_asc  <= 8'h24;
                end else begin
                  g_kind <= G_MS;
                  s_cnt  <= {24'd0, x_sc};
                  ts     <= alloc6 == 8'd0 ? T_STAT : T_DIN;
                end
                8'h08, 8'h28: begin
                  if (x_rbad) begin
                    status <= 8'h02;
                    s_key  <= K_ILLEGAL;
                    s_asc  <= 8'h21;
                  end else if (x_cnt != 32'd0) begin
                    din_img <= 1'b1;
                    s_blk   <= x_lba[23:0];
                    s_off   <= 9'd0;
                    s_end   <= x_endb[23:0];
                    s_cnt   <= {x_cnt[22:0], 9'd0};
                    ts      <= T_DIN;
                  end
                end
                8'h0A, 8'h2A: begin
                  if (x_wprot) begin
                    status <= 8'h02;
                    s_key  <= K_PROTECT;
                    s_asc  <= 8'h27;
                  end else if (x_wbad) begin
                    status <= 8'h02;
                    s_key  <= K_ILLEGAL;
                    s_asc  <= 8'h21;
                  end else if (x_cnt != 32'd0) begin
                    dout_param <= 1'b0;
                    w_blk2     <= x_lba[23:0];
                    w_left     <= x_cnt[23:0];
                    w_cn       <= x_cnt >= 32'd8 ? 4'd8 : x_cnt[3:0];
                    w_idx      <= 13'd0;
                    w_inval    <= 1'b1;
                    ts         <= T_DOUT;
                  end
                end
                default: begin
                  status  <= 8'h02;
                  s_key   <= K_ILLEGAL;
                  s_asc   <= 8'h20;
                  n_badop <= n_badop + 8'd1;
                end
              endcase
            end
          end

          // data in: a byte from the generator or the image, then REQ
          T_DIN: begin
            sb_phase <= PH_DIN;
            if (din_img && chg && !sb_req) begin
              ts <= T_WRSD;
            end else if (s_cnt == 32'd0 && !bsel && !sb_req) begin
              if (op == 8'h03) begin
                s_key <= K_NONE;
                s_asc <= 8'h00;
                s_ascq <= 8'h00;
                s_fm  <= 1'b0;
                s_eom <= 1'b0;
                s_ili <= 1'b0;
                s_iv  <= 1'b0;
              end
              ts <= T_STAT;
            end else if (!bsel && !sb_req) begin
              if (din_img) begin
                if (fs == F_IDLE && !f_go && bwait == 2'd0) begin
                  f_go  <= 1'b1;
                  f_blk <= s_blk;
                  f_off <= s_off;
                  f_end <= s_end;
                  bwait <= 2'd1;
                end
                if (f_done) begin
                  sb_din <= f_q;
                  bsel   <= 1'b1;
                  bwait  <= 2'd0;
                end
              end else begin
                // the generator's byte is ready two clocks after its index
                bwait <= bwait + 2'd1;
                if (bwait == 2'd2) begin
                  sb_din <= g_q;
                  bsel   <= 1'b1;
                  bwait  <= 2'd0;
                end
              end
            end else if (bsel && !sb_req) begin
              if (gap == 5'd0) begin
                if (sb_atn) begin ts <= T_MOUT; mo_ret <= T_DIN; end
                else        sb_req <= 1'b1;
              end
            end else if (byte_in_done) begin
              sb_req <= 1'b0;
              bsel   <= 1'b0;
              gap    <= 5'(REQ_GAP);
              s_cnt  <= s_cnt - 32'd1;
              g_idx  <= g_idx + 8'd1;
              s_off  <= s_off + 9'd1;
              if (s_off == 9'd511) begin
                s_blk    <= s_blk + 24'd1;
                n_blocks <= n_blocks + 32'd1;
              end
            end
          end

          // data out: written data into the buffer, or a parameter list
          T_DOUT: begin
            sb_phase <= PH_DOUT;
            if (!dout_param && chg && !sb_req) begin
              ts <= T_WRSD;
            end else if (!sb_req && gap == 5'd0) begin
              if (sb_atn) begin ts <= T_MOUT; mo_ret <= T_DOUT; end
              // a CD's list goes to Main: into a buffer nothing else fills
              else if (w_free || (dout_param ? !is_cd || p_idx != 16'd0 : w_idx != 13'd0)) sb_req <= 1'b1;
            end
            if (sb_req && sb_ack) begin
              sb_req <= 1'b0;
              gap    <= 5'(REQ_GAP);
              if (dout_param) begin
                t_we    <= is_cd && p_idx < 16'd448;
                t_waddr <= {w_buf, 3'd0, p_idx[8:6] + 3'd1, p_idx[5:0]};
                t_wdata <= sb_dout;
                if (op == 8'h15 && p_idx == 16'd4 + {8'd0, p_bdl}) ms_pg <= sb_dout[5:0] == 6'h0E;
                p_idx <= p_idx + 16'd1;
                if (p_idx == 16'd3) p_bdl <= sb_dout;
                if (p_bdl >= 8'd8 && p_idx == 16'd9)  p_blen[23:16] <= sb_dout;
                if (p_bdl >= 8'd8 && p_idx == 16'd10) p_blen[15:8]  <= sb_dout;
                if (p_bdl >= 8'd8 && p_idx == 16'd11) begin
                  p_blen[7:0] <= sb_dout;
                  if (op == 8'h15) begin
                    if (is_cd && {p_blen[23:8], sb_dout} == 24'd2048) bs2k <= 1'b1;
                    if (is_cd && {p_blen[23:8], sb_dout} == 24'd512)  bs2k <= 1'b0;
                  end
                end
                if (p_idx + 16'd1 == p_len) ts <= is_cd && (aud_op || ms_pg) ? T_AUD : T_STAT;
              end else begin
                t_we    <= 1'b1;
                t_waddr <= {w_buf, w_idx[11:0]};
                t_wdata <= sb_dout;
                w_idx   <= w_idx + 13'd1;
                if (w_idx + 13'd1 == {w_cn, 9'd0}) begin
                  w_store <= !chg;
                  if (w_left == {20'd0, w_cn}) ts <= T_WRSD;
                end
              end
            end
          end

          // until the last chunk is in the image, then for SYNCHRONIZE
          // CACHE and FUA a flush if Main has DDR3; a new image ends the
          // command here
          T_WRSD: if (x_chg) begin
            {ua[slot], ua_bdr[slot]} <= 2'b00;
            status <= 8'h02;
            s_key  <= K_UA;
            s_asc  <= 8'h28;
            n_ua   <= n_ua + 8'd1;
            ts     <= T_STAT;
          end else if (!w_store && !w_flush && !sd_go && sd_st == SD_IDLE) begin
            if (fl_want && !fl_sent) begin
              w_flush <= 1'b1;
              fl_sent <= 1'b1;
            end else begin
              ts <= T_STAT;
              if (fl_sent && dd_err) begin
                status <= 8'h02;
                s_key  <= K_MEDIUM;
                s_asc  <= 8'h0C;
              end
            end
          end

          // tape: the command to kmin_tape once it is free, then its bytes
          // on the bus until it is done
          T_TAPE: begin
            if (!tp_sent) begin
              if (!tp_busy && !tp_go) begin
                tp_go   <= 1'b1;
                tp_sent <= 1'b1;
                tp_fin  <= 1'b0;
              end
            end else if ((tp_done || tp_fin) && !sb_req) begin
              tp_fin <= 1'b0;
              status <= tp_status;
              s_key  <= tp_key;
              s_asc  <= tp_asc;
              s_ascq <= tp_ascq;
              s_fm   <= tp_fm;
              s_eom  <= tp_eom;
              s_ili  <= tp_ili;
              s_iv   <= tp_iv;
              s_info <= tp_info;
              ts     <= T_STAT;
              // the change reported: not again
              if (tp_key == K_UA && !(mnt_ev && mnt_slot == slot)) begin
                {ua[slot], ua_bdr[slot]} <= 2'b00;
                n_ua <= n_ua + 8'd1;
              end
            end else if (sb_req) begin
              // the REQ is finished first
              if (tp_done) tp_fin <= 1'b1;
              if (sb_ack) begin
                sb_req <= 1'b0;
                gap    <= 5'(REQ_GAP);
                if (sb_phase == PH_DIN) begin
                  tp_in_take <= 1'b1;
                  if (s_off == 9'd511) n_blocks <= n_blocks + 32'd1;
                  s_off <= s_off + 9'd1;
                end else begin
                  tp_out_v <= 1'b1;
                  tp_out_d <= sb_dout;
                end
              end
            end else if (gap == 5'd0 && !tp_in_take && !tp_out_v) begin
              if (sb_atn) begin
                if (tp_in_v || tp_out_rq) begin ts <= T_MOUT; mo_ret <= T_TAPE; end
              end else if (tp_in_v) begin
                sb_phase <= PH_DIN;
                sb_din   <= tp_in_d;
                sb_req   <= 1'b1;
              end else if (tp_out_rq) begin
                sb_phase <= PH_DOUT;
                sb_req   <= 1'b1;
              end
            end
          end

          // a command for Main
          T_AUD: if (chg) begin
            ts <= T_WRSD;
          end else begin
            unique case (us)
              U_FILL: begin
                w_blk2 <= CD_CMD;
                w_cn   <= 4'd1;
                if (u_idx == 5'd20) begin
                  w_store <= 1'b1;
                  us      <= U_SEND;
                end else if (u_idx != 5'd0 || w_free) begin
                  t_we    <= 1'b1;
                  t_waddr <= {w_buf, 7'd0, u_idx};
                  t_wdata <= u_cmd;
                  u_idx   <= u_idx + 5'd1;
                  if (u_idx == 5'd0) u_seq <= u_seq == 8'hFF ? 8'd1 : u_seq + 8'd1;
                end
              end
              U_SEND: if (!w_store && !sd_go && sd_st == SD_IDLE) begin
                us    <= U_READ;
                u_idx <= 5'd0;
                u_ok  <= 1'b1;
                bwait <= 2'd0;
              end
              default: begin
                if (fs == F_IDLE && !f_go && bwait == 2'd0 && u_idx != 5'd16) begin
                  f_go  <= 1'b1;
                  f_blk <= CD_REPLY;
                  f_off <= {4'd0, u_idx};
                  f_end <= CD_REPLY + 24'd2;
                  bwait <= 2'd1;
                end
                if (f_done) begin
                  bwait <= 2'd0;
                  u_idx <= u_idx + 5'd1;
                  if (u_idx < 5'd5 && f_q != u_sig) u_ok <= 1'b0;
                  if (u_ok) begin
                    if (u_idx == 5'd5) s_key <= f_q[3:0];
                    if (u_idx == 5'd6) s_asc <= f_q;
                    if (u_idx == 5'd7) s_ascq <= f_q;
                    if (u_idx == 5'd8) s_cnt <= {22'd0, f_q[1:0], 8'd0};
                    if (u_idx == 5'd9) s_cnt[7:0] <= f_q;
                  end
                end
                if (u_idx == 5'd16) begin
                  din_img <= 1'b1;
                  s_blk   <= CD_REPLY;
                  s_off   <= 9'd16;
                  s_end   <= CD_REPLY + 24'd2;
                  ts      <= T_DIN;
                  if (au_none || s_key != K_NONE || au_read) begin
                    status <= 8'h02;
                    ts     <= T_STAT;
                    if (au_none || s_key == K_NONE) begin
                      s_key  <= K_ILLEGAL;
                      s_asc  <= au_read ? 8'h21 : 8'h20;
                      s_ascq <= 8'h00;
                    end
                  end else if (!u_ok) begin
                    ts <= T_STAT;
                  end
                end
              end
            endcase
          end

          T_STAT: begin
            sb_phase <= PH_STAT;
            sb_din   <= status;
            if (!sb_req && gap == 5'd0) begin
              if (sb_atn) begin ts <= T_MOUT; mo_ret <= T_STAT; end
              else        sb_req <= 1'b1;
            end
            if (byte_in_done) begin
              sb_req <= 1'b0;
              gap    <= 5'(REQ_GAP);
              if (status != 8'h00) n_chk <= n_chk + 8'd1;
              ts     <= T_MIN;
            end
          end

          // command complete; with ATN the initiator has a message
          T_MIN: begin
            sb_phase <= PH_MIN;
            sb_din   <= 8'h00;
            if (!sb_req && gap == 5'd0) begin
              if (sb_atn) begin ts <= T_MOUT; mo_ret <= T_MIN; end
              else        sb_req <= 1'b1;
            end
            if (byte_in_done) begin
              sb_req <= 1'b0;
              gap    <= 5'(REQ_GAP);
              if (sb_atn) begin
                mo_ret   <= T_FREE;
                ts       <= T_MOUT;
              end else begin
                sb_bsy <= 1'b0;
                ts     <= T_FREE;
              end
            end
          end

          default: ts <= T_FREE;
        endcase
      end
    end
  end

  assign t_raddr = {w_cur, f_diff[2:0], fq_off};

  // ------------------------------------------------------------ tapes
  logic        tp_busy, tp_in_v, tp_out_rq, tp_done, tp_fm, tp_eom, tp_ili, tp_iv;
  logic [7:0]  tp_in_d, tp_status, tp_asc, tp_ascq;
  logic [3:0]  tp_key;
  logic [31:0] tp_info, tp_dbg_tape, tp_dbg_tlen, tp_dbg_pos;
  logic [4:0]  tp_dbg_st;

  kmin_tape u_tape (
    .clk, .rst_n,
    .mnt_ev ({img_mounted[6] && id6_tape, img_mounted[5]}),
    .img_readonly, .img_size,
    .go (tp_go), .stop (tp_stop), .unit (slot == 3'd6),
    .c0 (cdb[0]), .c1 (cdb[1]), .c2 (cdb[2]), .c3 (cdb[3]), .c4 (cdb[4]),
    .busy (tp_busy), .in_v (tp_in_v), .in_d (tp_in_d), .in_take (tp_in_take),
    .out_rq (tp_out_rq), .out_v (tp_out_v), .out_d (tp_out_d),
    .done (tp_done), .status (tp_status), .key (tp_key), .asc (tp_asc), .ascq (tp_ascq),
    .fm (tp_fm), .eom (tp_eom), .ili (tp_ili), .iv (tp_iv), .info (tp_info),
    .sd_lba (tp_lba), .sd_blk_cnt (tp_blk_cnt), .sd_rd (tp_rd), .sd_wr (tp_wr),
    .sd_ack ({sd_ack[6] && id6_tape, sd_ack[5]}),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din (tp_din),
    .dbg_tape (tp_dbg_tape), .dbg_tlen (tp_dbg_tlen), .dbg_pos (tp_dbg_pos), .dbg_st (tp_dbg_st)
  );

  // ------------------------------------------------------------ generator
  // INQUIRY, REQUEST SENSE, READ CAPACITY, MODE SENSE(6): the byte at
  // g_idx, two clocks later.
  // Justification: (reg-b) the generator's index offsets and its result.
  logic [7:0] g_u;           // offset in the page area (1 at 0, 3 at 12, 4 at 36)
  logic [7:0] g_i;
  logic       g_pages;
  logic [7:0] g_ms_tot;
  always_ff @(posedge clk) begin
    g_i      <= g_idx;
    g_ms_tot <= ms_total;
    g_pages  <= g_idx >= (dbd ? 8'd4 : 8'd12);
    // a CD's page 0E (CD audio control) at 64
    g_u      <= (g_idx - (dbd ? 8'd4 : 8'd12)) +
                (is_cd ? (pg == 6'h0E ? 8'd64 : g_idx - (dbd ? 8'd4 : 8'd12) >= 8'd12 ? 8'd52 : 8'd0) :
                 pg == 6'h03 ? 8'd12 : pg == 6'h04 ? 8'd36 : 8'd0);
  end

  // INQUIRY strings, bytes 8-35
  function automatic logic [7:0] inq_str(input logic tape, input logic cd, input logic [7:0] i);
    logic [8*28-1:0] str;
    if (tape)    str = "DEC     TZK30    (C) DEC0115";
    else if (cd) str = "DEC     RRD42   (C) DEC 4.5d";
    else         str = "DEC     RZ58     (C) DEC2000";
    return str[8*(27 - (i - 8'd8)) +: 8];
  endfunction

  logic [31:0] cap_last;
  logic [15:0] cyl;
  // Justification: (reg-b) sums of the size, which holds through a command.
  always_ff @(posedge clk) begin
    cap_last <= 32'(cap_blocks) - 32'd1;
    cyl      <= nblk[slot][23:10] == 14'd0 ? 16'd1 : {2'd0, nblk[slot][23:10]};
  end

  always_ff @(posedge clk) begin
    g_q <= 8'h00;
    unique case (g_kind)
      G_INQ: begin
        if (g_i == 8'd0)       g_q <= e_lun != 3'd0 ? 8'h7F : is_tape ? 8'h01 : is_cd ? 8'h05 : 8'h00;
        else if (g_i == 8'd1)  g_q <= is_tape || is_cd ? 8'h80 : 8'h00;
        else if (g_i == 8'd2)  g_q <= 8'h02;
        else if (g_i == 8'd3)  g_q <= 8'h02;
        else if (g_i == 8'd4)  g_q <= 8'd31;
        else if (g_i >= 8'd8 && g_i < 8'd36) g_q <= inq_str(is_tape, is_cd, g_i);
      end
      G_SENSE: begin
        unique case (g_i)
          8'd0:    g_q <= s_iv ? 8'hF0 : 8'h70;
          8'd2:    g_q <= {s_fm, s_eom, s_ili, 1'b0, s_key};
          8'd3:    g_q <= s_info[31:24];
          8'd4:    g_q <= s_info[23:16];
          8'd5:    g_q <= s_info[15:8];
          8'd6:    g_q <= s_info[7:0];
          8'd7:    g_q <= 8'd10;
          8'd12:   g_q <= s_asc;
          8'd13:   g_q <= s_ascq;
          default: g_q <= 8'h00;
        endcase
      end
      G_CAP: begin
        unique case (g_i)
          8'd0:    g_q <= cap_last[31:24];
          8'd1:    g_q <= cap_last[23:16];
          8'd2:    g_q <= cap_last[15:8];
          8'd3:    g_q <= cap_last[7:0];
          8'd6:    g_q <= bs2k && is_cd ? 8'h08 : 8'h02;
          default: g_q <= 8'h00;
        endcase
      end
      G_MS: begin
        if (g_i == 8'd0)      g_q <= g_ms_tot - 8'd1;
        else if (g_i == 8'd2) g_q <= {wprot, 7'd0};
        else if (g_i == 8'd3) g_q <= dbd ? 8'd0 : 8'd8;
        else if (!g_pages) begin
          // block descriptor: density 0, all blocks, the block length
          unique case (g_i)
            8'd10:   g_q <= bs2k && is_cd ? 8'h08 : 8'h02;
            default: g_q <= 8'h00;
          endcase
        end else begin
          unique case (g_u)
            8'd0:    g_q <= 8'h01;
            8'd1:    g_q <= 8'd10;
            8'd2:    g_q <= 8'h24;
            8'd12:   g_q <= 8'h03;
            8'd13:   g_q <= 8'd22;
            8'd15:   g_q <= 8'd1;
            8'd23:   g_q <= 8'd64;      // sectors per track
            8'd24:   g_q <= 8'h02;      // bytes per sector
            8'd36:   g_q <= 8'h04;
            8'd37:   g_q <= 8'd22;
            8'd39:   g_q <= cyl[15:8];
            8'd40:   g_q <= cyl[7:0];
            8'd41:   g_q <= 8'd16;      // heads
            8'd56:   g_q <= 8'h0E;      // 3600 rpm
            8'd57:   g_q <= 8'h10;
            8'd64:   g_q <= 8'h0E;
            8'd65:   g_q <= 8'd14;
            8'd66:   g_q <= 8'h04;      // immediate
            8'd72:   g_q <= cd_vol[31:24];
            8'd73:   g_q <= cd_vol[23:16];
            8'd74:   g_q <= cd_vol[15:8];
            8'd75:   g_q <= cd_vol[7:0];
            default: g_q <= 8'h00;
          endcase
        end
      end
      default: g_q <= 8'h00;
    endcase
  end

  // ------------------------------------------------------------ debug
  always_ff @(posedge clk) begin
    dbg_bus    <= {sb_req, sb_phase, 1'b0, t_id, sb_bsy, sb_atn, idfy, 1'b0, 1'b0, lun,
                   4'(ts), {tp_busy, tp_in_v, tp_out_rq, tp_done}, status};
    dbg_cdb0   <= {cdb[0], cdb[1], cdb[2], cdb[3]};
    dbg_cdb1   <= {cdb[4], cdb[5], cdb[6], cdb[7]};
    dbg_cdb2   <= {cdb[8], cdb[9], cdb[10], cdb[11]};
    dbg_lba    <= sd_lba_q;
    dbg_blocks <= n_blocks;
    dbg_sd     <= {dd_on, ua, 3'd0, tp_dbg_st, bs2k, sd_st, 4'(sd_n), n_sdreq};
    dbg_units  <= {1'b0, ro, 1'b0, sd_rd | sd_wr, 1'b0, sd_ack, 1'b0, mnt};
    dbg_sense  <= {1'b0, t_id, s_key, s_asc, s_ascq, s_fm, s_eom, s_ili, s_iv, 4'd0};
    dbg_cnt    <= {n_chk, n_ua, n_badop, 5'd0, 3'(fs)};
    dbg_tape   <= tp_dbg_tape;
    dbg_tlen   <= tp_dbg_tlen;
    dbg_tpos   <= tp_dbg_pos;
  end

  logic unused;
  assign unused = ^p_blen[7:0];

endmodule
