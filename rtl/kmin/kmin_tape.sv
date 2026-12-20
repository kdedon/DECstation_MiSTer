// Tape drives on the 53C94's bus (unit 0 at ID 5, unit 1 at ID 6), each
// backed by an hps_io block device (512-byte blocks). Two image formats,
// told apart by the image's first block at the first command after a mount:
//   SIMH .tap  records: a 32-bit little-endian length, the data (padded to
//              even), the length again; 0 is a tape mark, all ones the end
//              of the medium (also a blank .tap: one end-of-medium marker);
//              any other marker (bits 31:28 set, such as an erase gap or a
//              bad record) reads as the end of the medium too.
//   tar        a first block whose tar header checksum holds, or one of
//              zeros (a blank tape): a single file of RECLEN-byte records
//              (blocking factor 20) up to the end of data, then a tape mark.
// The engine (kmin_scsi_tgt) hands over a command (go, CDB bytes 0-4) and
// moves its data a byte at a time: in_v/in_d until in_take towards the
// initiator, out_rq until out_v/out_d from it. done ends the command with
// a status and the sense data. stop (bus reset or drop) ends a command
// waiting on the bus without done. A new image ends a command on its unit
// with UNIT ATTENTION: no more data, nothing to the new image.
//
// Image bytes go through a window of WB blocks of one unit's image (one
// RAM). A write marks its blocks dirty; every writing command ends by
// writing the dirty blocks back, so the window is clean between commands.
// The image never grows (hps_io writes only inside the file): a write that
// does not fit ends with VOLUME OVERFLOW and nothing written. After a write
// a .tap gets an end-of-medium marker at the position, so older records
// beyond it are gone; a tar's end of data moves to the position.
`default_nettype none

module kmin_tape #(
  parameter int WB     = 8,       // window blocks, a power of two up to 32
  parameter int RECLEN = 10240    // tar record length
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic [1:0]  mnt_ev,          // a mount, per unit (one clock)
  input  logic        img_readonly,
  input  logic [63:0] img_size,

  input  logic        go,
  input  logic        stop,
  input  logic        unit,
  input  logic [7:0]  c0, c1, c2, c3, c4,
  output logic        busy,
  output logic        in_v,
  output logic [7:0]  in_d,
  input  logic        in_take,
  output logic        out_rq,
  input  logic        out_v,
  input  logic [7:0]  out_d,
  output logic        done,
  output logic [7:0]  status,
  output logic [3:0]  key,
  output logic [7:0]  asc,
  output logic [7:0]  ascq,
  output logic        fm,
  output logic        eom,
  output logic        ili,
  output logic        iv,
  output logic [31:0] info,

  output logic [1:0][31:0]  sd_lba,
  output logic [1:0][5:0]   sd_blk_cnt,
  output logic [1:0]        sd_rd,
  output logic [1:0]        sd_wr,
  input  logic [1:0]        sd_ack,
  input  logic [13:0]       sd_buff_addr,
  input  logic [7:0]        sd_buff_dout,
  input  logic              sd_buff_wr,
  output logic [7:0]        sd_buff_din,

  output logic [31:0] dbg_tape,        // file, record
  output logic [31:0] dbg_tlen,        // the last record's length
  output logic [31:0] dbg_pos,         // byte position
  output logic [4:0]  dbg_st           // unit, tar, window dirty, window valid, busy
);

  localparam int WBW = $clog2(WB);
  localparam logic [3:0] K_NONE = 4'h0, K_ILLEGAL = 4'h5, K_UA = 4'h6, K_PROTECT = 4'h7, K_BLANK = 4'h8,
                         K_OVERFLOW = 4'hD;
  localparam logic [31:0] REC = 32'(RECLEN);

  // ------------------------------------------------------------ sd requests
  // Justification: (reg-a) the request: unit, direction, block, count, the
  // level to hps_io, its state.
  typedef enum logic [1:0] {SD_IDLE, SD_REQ, SD_ACT} sd_e;
  sd_e         sd_st;
  logic        sd_u, sd_wop, sd_lvl, sd_done;
  logic [31:0] sd_lba_q;
  logic [5:0]  sd_n;
  logic        sd_go, sd_go_wr, sd_go_u;
  logic [31:0] sd_go_lba;
  logic [5:0]  sd_go_n;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sd_st   <= SD_IDLE;
      sd_lvl  <= 1'b0;
      sd_done <= 1'b0;
    end else begin
      sd_done <= 1'b0;
      unique case (sd_st)
        // dropped if the unit's image changes before hps_io takes it
        SD_IDLE: if (sd_go && mnt_ev[sd_go_u]) begin
          sd_done <= 1'b1;
        end else if (sd_go) begin
          sd_u     <= sd_go_u;
          sd_wop   <= sd_go_wr;
          sd_lba_q <= sd_go_lba;
          sd_n     <= sd_go_n;
          sd_lvl   <= 1'b1;
          sd_st    <= SD_REQ;
        end
        SD_REQ: if (sd_ack[sd_u]) begin
          sd_lvl <= 1'b0;
          sd_st  <= SD_ACT;
        end else if (mnt_ev[sd_u]) begin
          sd_lvl  <= 1'b0;
          sd_done <= 1'b1;
          sd_st   <= SD_IDLE;
        end
        SD_ACT: if (!sd_ack[sd_u]) begin
          sd_done <= 1'b1;
          sd_st   <= SD_IDLE;
        end
        default: sd_st <= SD_IDLE;
      endcase
    end
  end

  always_comb begin
    for (int i = 0; i < 2; i++) begin
      sd_lba[i]     = sd_lba_q;
      sd_blk_cnt[i] = sd_n - 6'd1;
      sd_rd[i]      = sd_lvl && !sd_wop && sd_u == 1'(i);
      sd_wr[i]      = sd_lvl && sd_wop && sd_u == 1'(i);
    end
  end

  // ------------------------------------------------------------ window
  // Justification: (reg-a) the window (unit, first block, blocks, valid,
  // dirty range), the access in hand and its result; (reg-b) the block
  // offset of the access, a clock ahead of the hit test.
  typedef enum logic [3:0] {W_IDLE, W_DIFF, W_HIT, W_FL, W_FLW, W_LD, W_LDW, W_RD1, W_RD2} ws_e;
  ws_e            ws;
  logic           w_valid, w_u, w_dirty, fl_only, w_cxl;
  logic [31:0]    w_blk, diff, nb;
  logic [5:0]     w_n;
  logic [WBW-1:0] d_lo, d_hi;
  wire  [WBW-1:0] d_n = d_hi - d_lo;
  logic           a_go, a_we, a_done, fl_go, fl_done;
  logic [31:0]    a_addr, qa;
  logic [7:0]     a_wd, qwd, a_q;
  logic           qwe;
  logic           cu;                  // the command's unit
  logic           chg;                 // its image changed: the access is dropped

  // the buffer: hps_io fills it on a read and empties it on a write (from
  // the first dirty block); the window side reads and writes single bytes
  localparam int BW = WBW + 9;
  logic          b_we, hps_rd, e_we;
  logic [BW-1:0] b_waddr, b_raddr, e_addr;
  logic [7:0]    b_wdata, b_q;
  logic [31:0]   lim;

  assign hps_rd  = sd_st != SD_IDLE && sd_wop;
  assign e_addr  = {diff[WBW-1:0], qa[8:0]};
  assign e_we    = ws == W_HIT && qwe && w_valid && w_u == cu && diff < {26'd0, w_n};
  assign b_we    = (sd_st != SD_IDLE && !sd_wop && sd_ack[sd_u] && sd_buff_wr) || e_we;
  assign b_waddr = e_we ? e_addr : sd_buff_addr[BW-1:0];
  assign b_wdata = e_we ? qwd : sd_buff_dout;
  assign b_raddr = hps_rd ? {d_lo + sd_buff_addr[BW-1:9], sd_buff_addr[8:0]} : e_addr;
  assign lim     = nb - {9'd0, qa[31:9]};

  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] buff [WB * 512];
  always_ff @(posedge clk) begin
    if (b_we) buff[b_waddr] <= b_wdata;
    b_q <= buff[b_raddr];
  end
  assign sd_buff_din = b_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ws      <= W_IDLE;
      w_valid <= 1'b0;
      w_dirty <= 1'b0;
      a_done  <= 1'b0;
      fl_done <= 1'b0;
      sd_go   <= 1'b0;
    end else begin
      a_done  <= 1'b0;
      fl_done <= 1'b0;
      sd_go   <= 1'b0;
      unique case (ws)
        W_IDLE: begin
          if (a_go) begin
            qa  <= a_addr;
            qwe <= a_we;
            qwd <= a_wd;
            ws  <= W_DIFF;
          end else if (fl_go) begin
            if (w_valid && w_dirty) begin
              fl_only <= 1'b1;
              ws      <= W_FL;
            end else begin
              fl_done <= 1'b1;
            end
          end
        end
        W_DIFF: begin
          diff <= {9'd0, qa[31:9]} - w_blk;
          ws   <= W_HIT;
        end
        W_HIT: begin
          if (w_valid && w_u == cu && diff < {26'd0, w_n}) begin
            if (qwe) begin
              w_dirty <= 1'b1;
              if (!w_dirty || diff[WBW-1:0] < d_lo) d_lo <= diff[WBW-1:0];
              if (!w_dirty || diff[WBW-1:0] > d_hi) d_hi <= diff[WBW-1:0];
              a_done  <= 1'b1;
              ws      <= W_IDLE;
            end else begin
              ws <= W_RD1;
            end
          end else if (w_valid && w_dirty) begin
            fl_only <= 1'b0;
            ws      <= W_FL;
          end else begin
            ws <= W_LD;
          end
        end
        // the dirty blocks back to the image
        W_FL: if (!w_dirty || mnt_ev[w_u]) begin
          fl_done <= fl_only;
          ws      <= fl_only ? W_IDLE : W_LD;
        end else if (sd_st == SD_IDLE && !sd_go) begin
          sd_go     <= 1'b1;
          sd_go_wr  <= 1'b1;
          sd_go_u   <= w_u;
          sd_go_lba <= w_blk + {{(32 - WBW){1'b0}}, d_lo};
          sd_go_n   <= 6'(d_n) + 6'd1;
          ws        <= W_FLW;
        end
        W_FLW: if (sd_done) begin
          w_dirty <= 1'b0;
          if (fl_only) begin
            fl_done <= 1'b1;
            ws      <= W_IDLE;
          end else begin
            ws <= W_LD;
          end
        end
        // the window from the access's block, up to the end of the image
        W_LD: if (chg) begin
          a_done <= 1'b1;
          ws     <= W_IDLE;
        end else if (sd_st == SD_IDLE && !sd_go) begin
          w_valid   <= 1'b0;
          w_cxl     <= 1'b0;
          w_u       <= cu;
          w_blk     <= {9'd0, qa[31:9]};
          w_n       <= lim >= 32'(WB) ? 6'(WB) : lim == 32'd0 ? 6'd1 : lim[5:0];
          sd_go     <= 1'b1;
          sd_go_wr  <= 1'b0;
          sd_go_u   <= cu;
          sd_go_lba <= {9'd0, qa[31:9]};
          sd_go_n   <= lim >= 32'(WB) ? 6'(WB) : lim == 32'd0 ? 6'd1 : lim[5:0];
          ws        <= W_LDW;
        end
        W_LDW: if (sd_done) begin
          w_valid <= !w_cxl;
          ws      <= W_DIFF;
        end
        W_RD1: ws <= W_RD2;
        W_RD2: begin
          a_q    <= b_q;
          a_done <= 1'b1;
          ws     <= W_IDLE;
        end
        default: ws <= W_IDLE;
      endcase
      // a new image in the window's unit: the window is stale
      if (mnt_ev[w_u]) begin
        w_valid <= 1'b0;
        w_dirty <= 1'b0;
        w_cxl   <= 1'b1;
      end
    end
  end

  // ------------------------------------------------------------ units
  // Justification: (reg-a) per unit: image size, read only, format, format
  // not yet looked at, position, end of data (tar), file, record, block
  // length (MODE SELECT, 0 variable).
  logic [31:0] u_sz [2], u_pos [2], u_eod [2];
  logic [15:0] u_file [2], u_rec [2];
  logic [23:0] u_blen [2];
  logic [1:0]  u_ro, u_tar, u_snf;

  // ------------------------------------------------------------ commands
  typedef enum logic [5:0] {
    C_IDLE, C_START, C_SNIFF, C_SNEND, C_DISP, C_GEN, C_GEN2, C_MSEL,
    C_RREC, C_RREC2, C_RHDR, C_RDGO, C_RDATA, C_RDATA2, C_RNEXT,
    C_WREC, C_WREC1, C_WREC1B, C_WREC2, C_WDGO, C_WDATA, C_WDATA2, C_WTRL, C_WTRL2, C_WNEXT, C_WEND,
    C_WFM, C_WFM2, C_WFM3, C_ZLIM, C_ZLIM2, C_ZERO, C_SPF, C_SPFH, C_SPR, C_SPRH, C_TSP,
    C_WORD, C_FLUSH, C_FLUSH2, C_CHG, C_END, C_SETTLE
  } cs_e;

  // Justification: (reg-a) the command FSM and its return point, the
  // command (op, CDB byte 1, count, allocation), the unit's working copy
  // (size, position, end of data, file, record, block length, format,
  // write protect), the transfer (bytes or blocks left, the record length,
  // the bytes to move and moved, data address), the word access, the
  // format check, the outputs; (reg-b) a write record's room and end, the zeros' count.
  cs_e         cs, ret, nxt;

  logic [7:0]  op, cb1, alloc;
  // the command's class, decoded from op in C_START for C_DISP and the
  // generator (op does not reach p's mux)
  logic        d_nop, d_rew, d_rbl, d_ms, d_msel, d_rd, d_wr, d_wfm, d_ers, d_spc;
  logic [23:0] cnt, tcnt;
  logic        neg, fmk, eodm, fixed, sili, ab, rm, a_pend, fl_pend;
  logic [31:0] sz, p, e;
  logic [15:0] fl, rc;
  logic [23:0] bl, pb;
  logic        tar, wp;
  logic [23:0] left, xfer, n, k;   // a CDB's count or block length at most
  logic [31:0] L, dpos, rem;
  logic [31:0] wd_val, wd_addr;
  logic [1:0]  wd_i;
  logic        wd_we;
  logic [10:0] zi, zn;
  logic [32:0] zroom;        // the image left after the end of data
  logic [7:0]  g_len, pbd;
  logic [16:0] sn_sum;
  logic [23:0] sn_chk;
  logic        sn_zero, sn_ff, sn_seen, sn_end;
  logic [31:0] last_len;

  assign chg = rm || mnt_ev[cu];

  // the position against the end of data and the image, a clock behind p,
  // e and sz: a state that uses them is entered through C_SETTLE when the
  // clock before it moved p or e
  logic        f_ge_e, f_ge_sz, f_room4, f_room8, f_e_rec, f_ge_rec;
  always_ff @(posedge clk) begin
    f_ge_e   <= p >= e;
    f_ge_sz  <= p >= sz;
    f_room4  <= {1'b0, p} + 33'd4 <= {1'b0, sz};
    f_room8  <= {1'b0, p} + 33'd8 <= {1'b0, sz};
    f_e_rec  <= e - p < REC;
    f_ge_rec <= p >= REC;
  end

  // the byte in hand is the last, a clock behind k: C_GEN and C_RDATA sit
  // between a step of k and its use in C_GEN2 and C_RDATA2
  logic        k_gend, k_rend;
  always_ff @(posedge clk) begin
    k_gend <= k + 24'd1 == {16'd0, g_len};
    k_rend <= k + 24'd1 == n;
  end

  // the generator: READ BLOCK LIMITS (maximum 0xFFFF, minimum 1), MODE
  // SENSE(6): header (write protect, buffered), block descriptor unless DBD
  logic        dbd;
  logic [7:0]  ms_tot, gen_b;
  assign dbd    = cb1[3];
  assign ms_tot = dbd ? 8'd4 : 8'd12;
  always_comb begin
    gen_b = 8'h00;
    if (d_rbl) begin
      unique case (k[3:0])
        4'd2, 4'd3: gen_b = 8'hFF;
        4'd5:       gen_b = 8'h01;
        default:    gen_b = 8'h00;
      endcase
    end else begin
      unique case (k[3:0])
        4'd0:    gen_b = ms_tot - 8'd1;
        4'd2:    gen_b = {wp, 3'b001, 4'd0};
        4'd3:    gen_b = dbd ? 8'd0 : 8'd8;
        4'd9:    gen_b = bl[23:16];
        4'd10:   gen_b = bl[15:8];
        4'd11:   gen_b = bl[7:0];
        default: gen_b = 8'h00;
      endcase
    end
  end

  // a .tap word that ends the medium going forward
  logic        w_eom;
  assign w_eom = wd_val[31:28] != 4'd0;

  logic [31:0] pad_l, pad_w;   // a .tap record's size on the tape (header, data, trailer)
  assign pad_l = 32'd8 + {L[31:1], 1'b0} + {30'd0, L[0], 1'b0};
  assign pad_w = 32'd8 + {wd_val[30:1], 1'b0} + {30'd0, wd_val[0], 1'b0};
  logic [32:0] w_need;         // the room a write record needs from p
  assign w_need = tar ? 33'(xfer) : 33'({xfer[23:1], 1'b0}) + {31'd0, xfer[0], 1'b0} + 33'd12;
  // w_need, p + w_need and whether that is past the image, a clock each
  logic [32:0] w_nd, w_end;
  logic        w_over;
  always_ff @(posedge clk) w_over <= w_end > {1'b0, sz};

  assign busy = cs != C_IDLE;


  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cs      <= C_IDLE;
      in_v    <= 1'b0;
      out_rq  <= 1'b0;
      done    <= 1'b0;
      a_go    <= 1'b0;
      fl_go   <= 1'b0;
      a_pend  <= 1'b0;
      fl_pend <= 1'b0;
      ab      <= 1'b0;
      rm      <= 1'b0;
      cu      <= 1'b0;
      u_ro    <= 2'b00;
      u_tar   <= 2'b00;
      u_snf   <= 2'b00;
      for (int i = 0; i < 2; i++) begin
        u_sz[i]   <= 32'd0;
        u_pos[i]  <= 32'd0;
        u_eod[i]  <= 32'd0;
        u_file[i] <= 16'd0;
        u_rec[i]  <= 16'd0;
        u_blen[i] <= 24'd0;
      end
      last_len <= 32'd0;
    end else begin
      done  <= 1'b0;
      a_go  <= 1'b0;
      fl_go <= 1'b0;
      if (a_done)  a_pend  <= 1'b0;
      if (fl_done) fl_pend <= 1'b0;
      if (stop && busy) ab <= 1'b1;
      if (busy && mnt_ev[cu]) rm <= 1'b1;

      unique case (cs)
        C_IDLE: if (go) begin
          cu     <= unit;
          op     <= c0;
          cb1    <= c1;
          alloc  <= c4;
          cnt    <= {c2, c3, c4};
          sz     <= u_sz[unit];
          p      <= u_pos[unit];
          e      <= u_eod[unit];
          fl     <= u_file[unit];
          rc     <= u_rec[unit];
          bl     <= u_blen[unit];
          tar    <= u_tar[unit];
          wp     <= u_ro[unit];
          status <= 8'h00;
          key    <= K_NONE;
          asc    <= 8'h00;
          ascq   <= 8'h00;
          fm     <= 1'b0;
          eom    <= 1'b0;
          ili    <= 1'b0;
          iv     <= 1'b0;
          info   <= 32'd0;
          ab     <= 1'b0;
          rm     <= mnt_ev[unit];
          k      <= 24'd0;
          sn_sum  <= 17'd0;
          sn_chk  <= 24'd0;
          sn_zero <= 1'b1;
          sn_ff   <= 1'b1;
          sn_seen <= 1'b0;
          sn_end  <= 1'b0;
          cs     <= C_START;
        end

        C_START: begin
          d_nop  <= op == 8'h00 || op == 8'h16 || op == 8'h17 || op == 8'h1E;
          d_rew  <= op == 8'h01 || op == 8'h1B;
          d_rbl  <= op == 8'h05;
          d_ms   <= op == 8'h1A;
          d_msel <= op == 8'h15;
          d_rd   <= op == 8'h08;
          d_wr   <= op == 8'h0A;
          d_wfm  <= op == 8'h10;
          d_ers  <= op == 8'h19;
          d_spc  <= op == 8'h11;
          nb <= {9'd0, sz[31:9]} + {31'd0, sz[8:0] != 9'd0};
          cs <= u_snf[cu] ? C_SNIFF : C_DISP;
        end

        // the format from block 0: an end-of-medium marker first (.tap), all
        // zeros (blank tar), a tar header checksum that holds; else .tap
        C_SNIFF: begin
          if (!a_pend && !a_done) begin
            a_go   <= 1'b1;
            a_pend <= 1'b1;
            a_we   <= 1'b0;
            a_addr <= 32'(k);
          end
          if (a_done) begin
            sn_sum <= sn_sum + {9'd0, k >= 24'd148 && k < 24'd156 ? 8'h20 : a_q};
            if (a_q != 8'h00) sn_zero <= 1'b0;
            if (k < 24'd4 && a_q != 8'hFF) sn_ff <= 1'b0;
            if (k >= 24'd148 && k < 24'd156) begin
              if (a_q >= "0" && a_q <= "7" && !sn_end) begin
                sn_chk  <= {sn_chk[20:0], a_q[2:0]};
                sn_seen <= 1'b1;
              end else if (sn_seen) begin
                sn_end <= 1'b1;
              end
            end
            k <= k + 24'd1;
            if (k == 24'd511) cs <= C_SNEND;
          end
        end
        C_SNEND: begin
          tar <= !sn_ff && (sn_zero || (sn_seen && sn_chk == {7'd0, sn_sum}));
          e   <= sn_zero ? 32'd0 : sz;
          k   <= 24'd0;
          cs  <= C_DISP;
        end

        C_DISP: begin
          cs <= C_END;
          unique case (1'b1)
            d_nop: ;
            d_rew: begin
              p  <= 32'd0;
              fl <= 16'd0;
              rc <= 16'd0;
            end
            d_rbl: begin
              g_len <= 8'd6;
              cs    <= C_GEN;
            end
            d_ms: begin
              g_len <= alloc > ms_tot ? ms_tot : alloc;
              // a TZ30 has no mode pages: page 0 and all pages (3F) list none
              if (cnt[21:16] != 6'h00 && cnt[21:16] != 6'h3F) begin
                status <= 8'h02;
                key    <= K_ILLEGAL;
                asc    <= 8'h24;
              end else if (alloc != 8'd0) cs <= C_GEN;
            end
            d_msel: begin
              g_len <= alloc;
              pbd   <= 8'd0;
              pb    <= bl;
              if (alloc != 8'd0) cs <= C_MSEL;
            end
            d_rd: begin
              fixed <= cb1[0];
              sili  <= cb1[1];
              left  <= cnt;
              if (cb1[0] && bl == 24'd0) begin status <= 8'h02; key <= K_ILLEGAL; asc <= 8'h24; end
              else if (cnt != 24'd0)     cs <= C_RREC;
            end
            d_wr: begin
              fixed <= cb1[0];
              left  <= cnt;
              if (wp)                            begin status <= 8'h02; key <= K_PROTECT; asc <= 8'h27; end
              else if (cb1[0] && bl == 24'd0)    begin status <= 8'h02; key <= K_ILLEGAL; asc <= 8'h24; end
              else if (cnt != 24'd0)             cs <= C_WREC;
            end
            d_wfm: begin
              tcnt <= cnt;
              if (wp)                cs <= C_END;
              else if (cnt == 24'd0) cs <= C_FLUSH;
              else                   begin cs <= C_SETTLE; nxt <= C_WFM; end
              if (wp) begin status <= 8'h02; key <= K_PROTECT; asc <= 8'h27; end
            end
            d_ers: begin
              // ERASE: long erases to the end; a short erase does nothing
              if (wp) begin status <= 8'h02; key <= K_PROTECT; asc <= 8'h27; end
              else if (cb1[0]) begin
                if (tar) begin
                  if (fl == 16'd0) e <= p;
                end else if (f_room4) begin
                  wd_we   <= 1'b1;
                  wd_addr <= p;
                  wd_val  <= 32'hFFFFFFFF;
                  wd_i    <= 2'd0;
                  ret     <= C_FLUSH;
                  cs      <= C_WORD;
                end
              end
            end
            d_spc: begin
              neg  <= cnt[23];
              tcnt <= cnt[23] ? 24'd0 - cnt : cnt;
              fmk  <= cb1[2:0] == 3'd1;
              eodm <= cb1[2:0] == 3'd3;
              if (cb1[2:0] == 3'd3) begin
                if (tar) begin
                  p  <= e;
                  fl <= e != 32'd0 ? 16'd1 : 16'd0;
                end else begin
                  tcnt <= 24'd1;
                  neg  <= 1'b0;
                  cs   <= C_SETTLE;
                  nxt  <= C_SPF;
                end
              end else if (cb1[2:1] != 2'd0) begin
                begin status <= 8'h02; key <= K_ILLEGAL; asc <= 8'h24; end
              end else if (cnt != 24'd0) begin
                cs  <= C_SETTLE;
                nxt <= tar ? C_TSP : cnt[23] ? C_SPR : C_SPF;
              end
            end
            default: begin status <= 8'h02; key <= K_ILLEGAL; asc <= 8'h20; end
          endcase
        end

        // generated data in
        C_GEN: begin
          in_v <= 1'b1;
          in_d <= gen_b;
          cs   <= C_GEN2;
        end
        C_GEN2: begin
          if (in_take) begin
            in_v <= 1'b0;
            k    <= k + 24'd1;
            cs   <= k_gend ? C_END : C_GEN;
          end else if (ab) begin
            in_v <= 1'b0;
            cs   <= C_END;
          end
        end

        // MODE SELECT(6): the block descriptor's block length
        C_MSEL: begin
          out_rq <= 1'b1;
          if (out_v) begin
            out_rq <= 1'b0;
            k      <= k + 24'd1;
            if (k == 24'd3) pbd <= out_d;
            if (pbd >= 8'd8 && k == 24'd9)  pb[23:16] <= out_d;
            if (pbd >= 8'd8 && k == 24'd10) pb[15:8]  <= out_d;
            if (pbd >= 8'd8 && k == 24'd11) pb[7:0]   <= out_d;
            if (k + 24'd1 == {16'd0, g_len}) begin
              bl <= pbd >= 8'd8 && k == 24'd11 ? {pb[23:8], out_d} : pb;
              cs <= C_END;
            end
          end else if (ab) begin
            out_rq <= 1'b0;
            cs     <= C_END;
          end
        end

        // ---------------------------------------------------- READ
        C_RREC: begin
          xfer <= fixed ? bl : left;
          rem  <= e - p;
          cs   <= C_RREC2;
        end
        C_RREC2: begin
          if (tar) begin
            if (f_ge_e) begin
              if (e != 32'd0 && fl == 16'd0) begin
                fl <= 16'd1;
                rc <= 16'd0;
                begin status <= 8'h02; key <= K_NONE; fm <= 1'b1; ascq <= 8'h01; iv <= 1'b1; info <= 32'(left); end
              end else begin
                begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= 32'(left); end
              end
              cs <= C_END;
            end else begin
              L    <= (32'(xfer) <= REC ? 32'(xfer) : REC) < rem ? (32'(xfer) <= REC ? 32'(xfer) : REC) : rem;
              dpos <= p;
              cs   <= C_RDGO;
            end
          end else if (f_ge_sz) begin
            begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= 32'(left); end
            cs <= C_END;
          end else begin
            wd_we   <= 1'b0;
            wd_addr <= p;
            wd_i    <= 2'd0;
            ret     <= C_RHDR;
            cs      <= C_WORD;
          end
        end
        C_RHDR: begin
          if (wd_val == 32'd0) begin
            p  <= p + 32'd4;
            fl <= fl + 16'd1;
            rc <= 16'd0;
            begin status <= 8'h02; key <= K_NONE; fm <= 1'b1; ascq <= 8'h01; iv <= 1'b1; info <= 32'(left); end
            cs <= C_END;
          end else if (w_eom) begin
            begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= 32'(left); end
            cs <= C_END;
          end else begin
            L    <= {1'b0, wd_val[30:0]};
            dpos <= p + 32'd4;
            cs   <= C_RDGO;
          end
        end
        C_RDGO: begin
          n        <= L < 32'(xfer) ? L[23:0] : xfer;
          k        <= 24'd0;
          last_len <= L;
          cs       <= L == 32'd0 || xfer == 24'd0 ? C_RNEXT : C_RDATA;
        end
        C_RDATA: begin
          if (!a_pend && !a_done) begin
            a_go   <= 1'b1;
            a_pend <= 1'b1;
            a_we   <= 1'b0;
            a_addr <= dpos + 32'(k);
          end
          if (a_done) begin
            in_d <= a_q;
            in_v <= 1'b1;
            cs   <= C_RDATA2;
          end
        end
        C_RDATA2: begin
          if (in_take) begin
            in_v <= 1'b0;
            k    <= k + 24'd1;
            cs   <= k_rend ? C_RNEXT : C_RDATA;
          end else if (ab) begin
            in_v <= 1'b0;
            cs   <= C_END;
          end
        end
        C_RNEXT: begin
          p  <= p + (tar ? L : pad_l);
          rc <= rc + 16'd1;
          cs <= C_END;
          if (fixed) begin
            left <= left - 24'd1;
            if (L != 32'(xfer)) begin
              status <= 8'h02;
              ili    <= 1'b1;
              iv     <= 1'b1;
              info   <= {8'd0, left - 24'd1};
            end else if (left != 24'd1) begin
              cs <= C_RREC;
            end
          end else if (L != 32'(xfer) && !(sili && L < 32'(xfer))) begin
            status <= 8'h02;
            ili    <= 1'b1;
            iv     <= 1'b1;
            info   <= 32'(xfer) - L;
          end
        end

        // ---------------------------------------------------- WRITE
        C_WREC: begin
          xfer <= fixed ? bl : left;
          cs   <= C_WREC1;
        end
        C_WREC1: begin
          w_nd <= w_need;
          cs   <= C_WREC1B;
        end
        C_WREC1B: begin
          w_end <= {1'b0, p} + w_nd;
          cs    <= C_SETTLE;
          nxt   <= C_WREC2;
        end
        C_WREC2: begin
          if ((tar && fl != 16'd0) || w_over) begin
            status <= 8'h02;
            key    <= K_OVERFLOW;
            eom    <= 1'b1;
            iv     <= 1'b1;
            info   <= 32'(left);
            cs     <= C_SETTLE;
            nxt    <= C_WEND;
          end else begin
            L        <= 32'(xfer);
            last_len <= 32'(xfer);
            dpos     <= tar ? p : p + 32'd4;
            if (tar) begin
              cs <= C_WDGO;
            end else begin
              wd_we   <= 1'b1;
              wd_addr <= p;
              wd_val  <= 32'(xfer);
              wd_i    <= 2'd0;
              ret     <= C_WDGO;
              cs      <= C_WORD;
            end
          end
        end
        C_WDGO: begin
          k  <= 24'd0;
          cs <= L == 32'd0 ? C_WTRL : C_WDATA;
        end
        C_WDATA: begin
          out_rq <= 1'b1;
          if (out_v) begin
            out_rq <= 1'b0;
            a_wd   <= out_d;
            cs     <= C_WDATA2;
          end else if (ab) begin
            out_rq <= 1'b0;
            cs     <= C_FLUSH;
          end
        end
        C_WDATA2: begin
          if (!a_pend && !a_done) begin
            a_go   <= 1'b1;
            a_pend <= 1'b1;
            a_we   <= 1'b1;
            a_addr <= dpos + 32'(k);
          end
          if (a_done) begin
            k  <= k + 24'd1;
            cs <= 32'(k) + 32'd1 == L ? C_WTRL : C_WDATA;
          end
        end
        // .tap: the pad byte, the trailing length
        C_WTRL: begin
          if (tar) begin
            cs <= C_WNEXT;
          end else if (L[0]) begin
            if (!a_pend && !a_done) begin
              a_go   <= 1'b1;
              a_pend <= 1'b1;
              a_we   <= 1'b1;
              a_wd   <= 8'h00;
              a_addr <= dpos + L;
            end
            if (a_done) cs <= C_WTRL2;
          end else begin
            cs <= C_WTRL2;
          end
        end
        C_WTRL2: begin
          wd_we   <= 1'b1;
          wd_addr <= dpos + L + {31'd0, L[0]};
          wd_val  <= L;
          wd_i    <= 2'd0;
          ret     <= C_WNEXT;
          cs      <= C_WORD;
        end
        C_WNEXT: begin
          p  <= p + (tar ? L : pad_l);
          if (tar) e <= p + L;
          rc  <= rc + 16'd1;
          cs  <= C_SETTLE;
          nxt <= C_WEND;
          if (fixed) begin
            left <= left - 24'd1;
            if (left != 24'd1) cs <= C_WREC;
          end
        end
        // .tap: the end-of-medium marker after the data
        C_WEND: begin
          if (!tar && f_room4) begin
            wd_we   <= 1'b1;
            wd_addr <= p;
            wd_val  <= 32'hFFFFFFFF;
            wd_i    <= 2'd0;
            ret     <= C_FLUSH;
            cs      <= C_WORD;
          end else begin
            cs <= C_FLUSH;
          end
        end

        // ---------------------------------------------------- WRITE FILEMARKS
        C_WFM: begin
          if (tcnt == 24'd0) begin
            cs  <= tar ? C_FLUSH : C_SETTLE;
            nxt <= C_WEND;
          end else if (tar) begin
            if (fl == 16'd0) begin
              e  <= p;
              zi <= 11'd0;
              cs <= C_ZLIM;
            end else begin
              cs <= C_WFM3;
            end
          end else if (!f_room8) begin
            status <= 8'h02;
            key    <= K_OVERFLOW;
            eom    <= 1'b1;
            iv     <= 1'b1;
            info   <= {8'd0, tcnt};
            cs     <= C_SETTLE;
            nxt    <= C_WEND;
          end else begin
            wd_we   <= 1'b1;
            wd_addr <= p;
            wd_val  <= 32'd0;
            wd_i    <= 2'd0;
            ret     <= C_WFM2;
            cs      <= C_WORD;
          end
        end
        C_WFM2: begin
          p    <= p + 32'd4;
          fl   <= fl + 16'd1;
          rc   <= 16'd0;
          tcnt <= tcnt - 24'd1;
          cs   <= C_SETTLE;
          nxt  <= C_WFM;
        end
        C_WFM3: begin
          fl   <= fl + 16'd1;
          rc   <= 16'd0;
          tcnt <= tcnt - 24'd1;
          cs   <= C_SETTLE;
          nxt  <= C_WFM;
        end
        // tar: two zero blocks after the end of data, so that the archive
        // ends there whatever the image held before
        // the zeros to write: 1024, or less where the image ends
        C_ZLIM: begin
          zroom <= {1'b0, sz} - {1'b0, e};
          cs    <= C_ZLIM2;
        end
        C_ZLIM2: begin
          zn <= zroom >= 33'd1024 ? 11'd1024 : zroom[10:0];
          cs <= C_ZERO;
        end
        C_ZERO: begin
          if (zi == zn) begin
            cs <= C_WFM3;
          end else begin
            if (!a_pend && !a_done) begin
              a_go   <= 1'b1;
              a_pend <= 1'b1;
              a_we   <= 1'b1;
              a_wd   <= 8'h00;
              a_addr <= e + {21'd0, zi};
            end
            if (a_done) zi <= zi + 11'd1;
          end
        end

        // ---------------------------------------------------- SPACE (.tap)
        C_SPF: begin
          if (tcnt == 24'd0) begin
            cs <= C_END;
          end else if (f_ge_sz) begin
            if (!eodm) begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= {8'd0, tcnt}; end
            cs <= C_END;
          end else begin
            wd_we   <= 1'b0;
            wd_addr <= p;
            wd_i    <= 2'd0;
            ret     <= C_SPFH;
            cs      <= C_WORD;
          end
        end
        C_SPFH: begin
          cs  <= C_SETTLE;
          nxt <= C_SPF;
          if (wd_val == 32'd0) begin
            p  <= p + 32'd4;
            fl <= fl + 16'd1;
            rc <= 16'd0;
            if (fmk) begin
              tcnt <= tcnt - 24'd1;
            end else if (!eodm) begin
              begin status <= 8'h02; key <= K_NONE; fm <= 1'b1; ascq <= 8'h01; iv <= 1'b1; info <= {8'd0, tcnt}; end
              cs <= C_END;
            end
          end else if (w_eom) begin
            if (!eodm) begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= {8'd0, tcnt}; end
            cs <= C_END;
          end else begin
            rc <= rc + 16'd1;
            if (!fmk && !eodm) tcnt <= tcnt - 24'd1;
            p  <= p + pad_w;
          end
        end
        C_SPR: begin
          if (tcnt == 24'd0) begin
            cs <= C_END;
          end else if (p < 32'd4) begin
            p  <= 32'd0;
            begin status <= 8'h02; key <= K_NONE; eom <= 1'b1; ascq <= 8'h04; iv <= 1'b1; info <= {8'd0, tcnt}; end
            cs <= C_END;
          end else begin
            wd_we   <= 1'b0;
            wd_addr <= p - 32'd4;
            wd_i    <= 2'd0;
            ret     <= C_SPRH;
            cs      <= C_WORD;
          end
        end
        C_SPRH: begin
          cs  <= C_SETTLE;
          nxt <= C_SPR;
          if (wd_val == 32'd0) begin
            p  <= p - 32'd4;
            fl <= fl - 16'd1;
            rc <= 16'd0;
            if (fmk) begin
              tcnt <= tcnt - 24'd1;
            end else begin
              begin status <= 8'h02; key <= K_NONE; fm <= 1'b1; ascq <= 8'h01; iv <= 1'b1; info <= {8'd0, tcnt}; end
              cs <= C_END;
            end
          end else begin
            if (!fmk) tcnt <= tcnt - 24'd1;
            rc <= rc - 16'd1;
            p  <= p - pad_w;
          end
        end

        // ---------------------------------------------------- SPACE (tar)
        C_TSP: begin
          cs  <= C_SETTLE;
          nxt <= C_TSP;
          if (tcnt == 24'd0) begin
            cs <= C_END;
          end else if (!neg) begin
            if (fmk) begin
              if (fl == 16'd0 && e != 32'd0) begin
                p    <= e;
                fl   <= 16'd1;
                rc   <= 16'd0;
                tcnt <= tcnt - 24'd1;
              end else begin
                begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= {8'd0, tcnt}; end
                cs <= C_END;
              end
            end else if (f_ge_e) begin
              if (e != 32'd0 && fl == 16'd0) begin
                fl <= 16'd1;
                rc <= 16'd0;
                begin status <= 8'h02; key <= K_NONE; fm <= 1'b1; ascq <= 8'h01; iv <= 1'b1; info <= {8'd0, tcnt}; end
              end else begin
                begin status <= 8'h02; key <= K_BLANK; eom <= 1'b1; ascq <= 8'h05; iv <= 1'b1; info <= {8'd0, tcnt}; end
              end
              cs <= C_END;
            end else begin
              p    <= f_e_rec ? e : p + REC;
              rc   <= rc + 16'd1;
              tcnt <= tcnt - 24'd1;
            end
          end else begin
            if (fl != 16'd0) begin
              fl <= 16'd0;
              p  <= e;
              if (fmk) begin
                tcnt <= tcnt - 24'd1;
              end else begin
                begin status <= 8'h02; key <= K_NONE; fm <= 1'b1; ascq <= 8'h01; iv <= 1'b1; info <= {8'd0, tcnt}; end
                cs <= C_END;
              end
            end else if (fmk || p == 32'd0) begin
              p  <= 32'd0;
              rc <= 16'd0;
              begin status <= 8'h02; key <= K_NONE; eom <= 1'b1; ascq <= 8'h04; iv <= 1'b1; info <= {8'd0, tcnt}; end
              cs <= C_END;
            end else begin
              p    <= f_ge_rec ? p - REC : 32'd0;
              rc   <= rc - 16'd1;
              tcnt <= tcnt - 24'd1;
            end
          end
        end

        // ---------------------------------------------------- a 32-bit word
        // little endian at wd_addr, read into or written from wd_val
        C_WORD: begin
          if (!a_pend && !a_done) begin
            a_go   <= 1'b1;
            a_pend <= 1'b1;
            a_we   <= wd_we;
            a_wd   <= wd_val[8 * wd_i +: 8];
            a_addr <= wd_addr + {30'd0, wd_i};
          end
          if (a_done) begin
            if (!wd_we) wd_val[8 * wd_i +: 8] <= a_q;
            wd_i <= wd_i + 2'd1;
            if (wd_i == 2'd3) cs <= ret;
          end
        end

        // the dirty blocks to the image, then the end
        C_FLUSH: begin
          fl_go   <= 1'b1;
          fl_pend <= 1'b1;
          cs      <= C_FLUSH2;
        end
        C_FLUSH2: if (!fl_pend) cs <= C_END;
        // a new image: the access in hand finishes, its result unused; the
        // end waits for the mount to be over, so that it is reported once
        C_CHG: if (!a_pend && !fl_pend && !mnt_ev[cu]) cs <= C_END;
        C_SETTLE: cs <= nxt;

        C_END: begin
          if (!rm && !mnt_ev[cu]) begin
            u_pos[cu]  <= p;
            u_eod[cu]  <= e;
            u_file[cu] <= fl;
            u_rec[cu]  <= rc;
            u_blen[cu] <= bl;
            u_tar[cu]  <= tar;
            u_snf[cu]  <= 1'b0;
          end else begin
            status <= 8'h02;
            key    <= K_UA;
            asc    <= 8'h28;
            ascq   <= 8'h00;
            fm     <= 1'b0;
            eom    <= 1'b0;
            ili    <= 1'b0;
            iv     <= 1'b0;
            info   <= 32'd0;
          end
          done <= !ab;
          cs   <= C_IDLE;
        end

        default: cs <= C_IDLE;
      endcase

      // a new image: no more data, UNIT ATTENTION
      if (busy && chg && cs != C_CHG && cs != C_END) begin
        in_v   <= 1'b0;
        out_rq <= 1'b0;
        cs     <= C_CHG;
      end

      // a mount: the image's size, rewound, format to be looked at
      for (int i = 0; i < 2; i++) begin
        if (mnt_ev[i]) begin
          u_sz[i]   <= img_size[63:32] != 32'd0 ? 32'hFFFFFE00 : img_size[31:0];
          u_ro[i]   <= img_readonly;
          u_pos[i]  <= 32'd0;
          u_eod[i]  <= 32'd0;
          u_file[i] <= 16'd0;
          u_rec[i]  <= 16'd0;
          u_blen[i] <= 24'd0;
          u_tar[i]  <= 1'b0;
          u_snf[i]  <= img_size != 64'd0;
        end
      end
    end
  end

  assign dbg_tape = {fl, rc};
  assign dbg_tlen = last_len;
  assign dbg_pos  = p;
  assign dbg_st   = {cu, tar, w_dirty, w_valid, busy};

  logic unused;
  assign unused = ^{cb1[7:4], sd_buff_addr};

endmodule

`default_nettype wire
