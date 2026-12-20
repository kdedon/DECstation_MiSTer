// Bt459 RAMDAC of the HX: the CPU side on clk, the pixel side on clk_pix
// (a pixel on each ce). Adapted from the VXT 2000 core's vxt_bt459 (same author,
// GPL-3.0-or-later), with the HX's byte lane, the signature registers and the analog
// comparator added.
//
// CPU side: port 0 address low, 1 address high, 2 indirect register,
// 3 colour map; the byte is wd (data lane 0 on the HX). sel is held until
// done (one clock): writes the clock after sel, reads one later.
// Indirect space per the data sheet:
//   $0100-$010F overlay colours, $0181-$0183 cursor colours (R,G,B cycles)
//   $0200 ID ($4A), $0201-$020F command, mask, test and signature registers,
//   $0220 revision ($B0), $0300 cursor command, $0301-$030C cursor and window
//   position and size, $0400-$07FF cursor RAM (64x64x2, four pixels per
//   byte, leftmost in D7:D6)
// The address register auto-increments; colours use an R,G,B counter that
// an access to port 0 or 1 resets.
//
// Pixel side: pix with act (BLANK* high), de/hs/vs and the active-area
// position px/py, on ce; RGB and de/hs/vs come out four ce later. The
// colour map and cursor RAM are dual-clock; the other registers it uses
// (overlay colour 0, cursor colours, command, masks, cursor and window)
// cross as one word and take effect as vertical sync starts. Pixel
// read and blink masks, overlay colour 0 as background (CR05), 64x64
// cursor in normal and X Windows mode, cross hair with window, OR/XOR and
// blink. Overlay inputs are tied low, as the HX wires them; no zoom, pan
// or interleave.
//
// Signature (data sheet figure 16): while act, on every fourth pixel whose
// px[1:0] equals test register D1:D0 (4:1 multiplexing), the 24-bit
// register {B,G,R} takes S[n] = ~D[n] ^ S[n-1], with S[-1] the XOR of
// S2,4,6,8,10,12,14,16,18,20,22,23 (the data complemented: the option
// ROM's expected values need it); with CR20 set it captures D instead.
// The CPU sees it in the frames of the retrace interrupt (below); in data
// strobe mode the CPU writes it only while the pixel side is blanked.
// Each frame's per-phase signatures and sample count cross to clk at its
// end, with whether the picture changed in it (a change on clk reaches
// clk_pix as a request answered there).
// Comparator (test register D7-D4): on each cursor row, the DAC levels of
// the pixel CMP_LEFT to the left of the cursor's left edge, in mV with the
// 7.5 IRE pedestal (CR26) and sync on green (CR27), as GXemul's model.
//
// Cursor placement: cursor (x) = CUR_XBIAS puts cursor column 0 at active
// pixel 0; likewise CUR_YBIAS (NetBSD's sfb values); CX_XBIAS and
// CX_YBIAS with cx (NetBSD's cfb values).
`default_nettype none

module hx_bt459 #(
  parameter int CUR_XBIAS = 368,
  parameter int CUR_YBIAS = 38,
  parameter int CX_XBIAS  = 220,    // the CX's 1024x864 raster
  parameter int CX_YBIAS  = 35,
  parameter int CMP_LEFT  = 16
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clk_pix,
  input  logic        cx,           // cursor placement for the CX (quasi-static)

  input  logic        sel,
  input  logic        we,
  input  logic [1:0]  port,
  input  logic [7:0]  wd,
  output logic        done,
  output logic [7:0]  rd,

  output logic        pal_we,       // colour map entry written
  output logic [7:0]  pal_wa,
  output logic [23:0] pal_wd,

  // clk_pix
  input  logic        ce,
  input  logic        act,
  input  logic        de,
  input  logic        hs,
  input  logic        vs,
  input  logic        vbl,          // clk: vertical retrace (the interrupt's frame)
  input  logic        img_chg,      // clk: the picture changed (VRAM written, video registers)
  input  logic [7:0]  pix,
  input  logic [11:0] px,
  input  logic [11:0] py,
  output logic [7:0]  r,
  output logic [7:0]  g,
  output logic [7:0]  b,
  output logic        de_o,
  output logic        hs_o,
  output logic        vs_o,
  output logic [39:0] dbg,          // clk: test register, command register 2, signature
  output logic [95:0] dbg_sig       // clk: frames kept/dirty since the seed, N, seed, kept frame
);

  // ------------------------------------------------------------------
  // CPU side
  // ------------------------------------------------------------------
  // Justification: (reg-a) address register, colour cycle, staged red and
  // green, control and cursor registers, test result and signature.
  logic [11:0] a;
  logic [1:0]  cnt;
  logic [7:0]  red_q, grn_q;
  logic        rd_pend;
  logic [15:0][7:0] ctl;            // $0200-$020F
  logic [15:0][7:0] crs;            // $0300-$030F
  logic [23:0] sar;
  wire         cmp;                 // the comparator, from clk_pix

  wire is_ovl  = a[11:4] == 8'h10;
  wire is_ccol = a[11:2] == 10'h060 && a[1:0] != 2'd0;
  wire is_rgbr = is_ovl || is_ccol;
  wire is_ctl  = a[11:4] == 8'h20;
  wire is_rev  = a == 12'h220;
  wire is_crs  = a[11:4] == 8'h30;
  wire is_cram = a[11:10] == 2'b01;

  wire acc    = sel && !done;
  wire do_wr  = acc && we;
  wire do_rd  = acc && !we && rd_pend;
  wire fin    = do_wr || do_rd;
  wire last   = cnt == 2'd2;
  wire is_sar = is_ctl && a[3:0] >= 4'hC && a[3:0] <= 4'hE;

  wire pal_wen = do_wr && port == 2'd3 && last;
  wire aux_we  = do_wr && port == 2'd2 && is_rgbr && last;
  wire cur_we  = do_wr && port == 2'd2 && is_cram;
  wire ctl_we  = do_wr && port == 2'd2 && is_ctl;
  wire crs_we  = do_wr && port == 2'd2 && is_crs;

  wire [23:0] rgb_wd  = {red_q, grn_q, wd};
  wire [4:0]  aux_idx = {a[7], a[3:0]};

  // Palette 256x24, overlay and cursor colours 32x24 (0-15 overlay, 17-19
  // cursor colours 1-3), cursor RAM 1024x8; a copy each for CPU reads. The
  // pixel side reads only overlay colour 0 and the cursor colours, so only
  // those four are registers; the CPU reads its copy in MLAB.
  // pal_pix and cur_pix are dual-clock RAMs: a read that meets a write can
  // give a wrong entry for that one read; only the picture and the
  // signature of a frame the write marks changed use it.
  logic [23:0] pal_pix [256];
  logic [23:0] pal_cpu [256];
  (* ramstyle = "MLAB, no_rw_check" *) logic [23:0] aux_cpu [32];
  logic [3:0][23:0] aux_pix;        // [0] overlay colour 0, [3:1] cursor colours 1-3
  logic [7:0]  cur_pix [1024];
  logic [7:0]  cur_cpu [1024];
  logic [23:0] pal_cq;
  logic [7:0]  cur_cq;

  always_ff @(posedge clk) begin
    if (pal_wen) pal_cpu[a[7:0]] <= rgb_wd;
    pal_cq <= pal_cpu[a[7:0]];
  end
  always_ff @(posedge clk) if (pal_wen) pal_pix[a[7:0]] <= rgb_wd;
  always_ff @(posedge clk) if (cur_we) cur_pix[a[9:0]] <= wd;
  always_ff @(posedge clk) if (aux_we) aux_cpu[aux_idx] <= rgb_wd;
  always_ff @(posedge clk) begin
    if (aux_we && aux_idx == 5'd0) aux_pix[0] <= rgb_wd;
    if (aux_we && aux_idx[4] && aux_idx[3:2] == 2'd0 && aux_idx[1:0] != 2'd0)
      aux_pix[aux_idx[1:0]] <= rgb_wd;
  end
  always_ff @(posedge clk) begin
    if (cur_we) cur_cpu[a[9:0]] <= wd;
    cur_cq <= cur_cpu[a[9:0]];
  end

  assign pal_we = pal_wen;
  assign pal_wa = a[7:0];
  assign pal_wd = rgb_wd;

  // Control registers. The Bt459 has no reset; these are the values its
  // data sheet's initialisation writes, so a frame shows before the ROM runs.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ctl <= '0;
      crs <= '0;
      ctl[1] <= 8'h40;              // 4:1 multiplexing
      ctl[3] <= 8'hC0;              // sync on green, pedestal
      ctl[4] <= 8'hFF;              // pixel read mask
    end else begin
      if (ctl_we && a[3:0] != 4'd0 && !is_sar) ctl[a[3:0]] <= wd;
      if (crs_we) crs[a[3:0]] <= wd;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      a <= '0;
      cnt <= '0;
    end else if (fin) begin
      unique case (port)
        2'd0: begin
          if (we) a[7:0] <= wd;
          cnt <= '0;
        end
        2'd1: begin
          if (we) a[11:8] <= wd[3:0];
          cnt <= '0;
        end
        2'd2: begin
          if (!is_rgbr) begin
            a <= a + 12'd1;
          end else if (last) begin
            a <= a + 12'd1;
            cnt <= '0;
          end else begin
            cnt <= cnt + 2'd1;
          end
        end
        default: begin
          if (last) begin
            a[7:0] <= a[7:0] + 8'd1;
            cnt <= '0;
          end else begin
            cnt <= cnt + 2'd1;
          end
        end
      endcase
    end
  end

  // Only colour writes (colour map, overlay and cursor colours) stage red
  // and green.
  wire rgb_wr = do_wr && (port == 2'd3 || (port == 2'd2 && is_rgbr));
  always_ff @(posedge clk) begin
    if (rgb_wr && cnt == 2'd0) red_q <= wd;
    if (rgb_wr && cnt == 2'd1) grn_q <= wd;
  end

  logic [23:0] aux_cq;
  always_ff @(posedge clk) aux_cq <= aux_cpu[aux_idx];

  logic [7:0] rbyte;
  always_comb begin
    rbyte = 8'h00;
    unique case (port)
      2'd0: rbyte = a[7:0];
      2'd1: rbyte = {4'h0, a[11:8]};
      2'd2: begin
        if (is_rgbr)
          rbyte = cnt == 2'd0 ? aux_cq[23:16] : cnt == 2'd1 ? aux_cq[15:8] : aux_cq[7:0];
        else if (is_cram)
          rbyte = cur_cq;
        else if (is_ctl)
          unique case (a[3:0])
            4'h0: rbyte = 8'h4A;
            4'h8, 4'h9: rbyte = {4'h0, ctl[a[3:0]][3:0]};
            4'hB: rbyte = {ctl[11][7:4], ctl[11][7:4] != 4'd0 && cmp, ctl[11][2:0]};
            4'hC: rbyte = sar[7:0];
            4'hD: rbyte = sar[15:8];
            4'hE: rbyte = sar[23:16];
            default: rbyte = ctl[a[3:0]];
          endcase
        else if (is_rev)
          rbyte = 8'hB0;
        else if (is_crs)
          rbyte = crs[a[3:0]];
      end
      default:
        rbyte = cnt == 2'd0 ? pal_cq[23:16] : cnt == 2'd1 ? pal_cq[15:8] : pal_cq[7:0];
    endcase
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      done <= 1'b0;
      rd_pend <= 1'b0;
    end else begin
      done <= fin;
      rd_pend <= acc && !we && !rd_pend;
    end
  end

  always_ff @(posedge clk) if (do_rd) rd <= rbyte;

  // ------------------------------------------------------------------
  // Pixel side (clk_pix)
  // ------------------------------------------------------------------
  // Reset: rst_n (a register) through two clk_pix flops.
  wire p_rst_n;
  hx_sync u_s_rst (.clk(clk_pix), .d(rst_n), .q(p_rst_n));

  // The registers the pixel side uses, as one word: overlay colour 0 and
  // the cursor colours, CR0, CR2, read mask, blink mask, interleave, test,
  // and the cursor registers $0300-$030C.
  localparam int RW = 4 * 24 + 6 * 8 + 13 * 8;
  wire [RW-1:0] reg_d = {aux_pix, ctl[1], ctl[3], ctl[4], ctl[6], ctl[10], ctl[11],
                         crs[12], crs[11], crs[10], crs[9], crs[8], crs[7], crs[6],
                         crs[5], crs[4], crs[3], crs[2], crs[1], crs[0]};
  wire [RW-1:0] reg_n;
  wire          reg_new;
  hx_xword #(.W(RW)) u_xreg (
    .clk_s(clk), .rst_n, .d(reg_d), .send(1'b0), .clk_d(clk_pix), .q(reg_n), .new_q(reg_new)
  );

  // Justification: (reg-a) the registers in use, from vertical sync on.
  logic [RW-1:0] reg_c;
  logic          vs_d;
  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      reg_c <= '0; vs_d <= 1'b0;
    end else if (ce) begin
      vs_d <= vs;
      if (vs && !vs_d) reg_c <= reg_n;
    end
  end

  wire [3:0][23:0] p_aux = reg_c[RW-1 -: 96];
  wire [7:0]  c_cr0  = reg_c[RW-97  -: 8];
  wire [7:0]  c_cr2  = reg_c[RW-105 -: 8];
  wire [7:0]  p_prm  = reg_c[RW-113 -: 8];
  wire [7:0]  p_pbm  = reg_c[RW-121 -: 8];
  wire [7:0]  c_ilv  = reg_c[RW-129 -: 8];
  wire [7:0]  c_tst  = reg_c[RW-137 -: 8];
  wire [12:0][7:0] p_crs = reg_c[103:0];

  wire [1:0]  p_blink = c_cr0[3:2];           // CR03-02 blink rate
  wire        p_ov0en = c_cr0[5];             // CR05 overlay colour 0
  wire        p_sync  = c_cr2[7];             // CR27 sync on green
  wire        p_ped   = c_cr2[6];             // CR26 pedestal
  wire        p_xovl  = c_cr2[2];             // CR22 X Windows overlay
  wire        p_xcur  = c_cr2[1];             // CR21 X Windows cursor
  wire        p_strobe = c_cr2[0];            // CR20 data strobe test
  wire        p_ilv0  = c_ilv[0];
  wire [7:4]  p_csel  = c_tst[7:4];           // comparator inputs
  wire [2:0]  p_phase = c_tst[2:0];           // signature pixel
  wire [7:0]  p_ccr  = p_crs[0];
  wire [11:0] p_cx   = {p_crs[2][3:0], p_crs[1]};
  wire [11:0] p_cy   = {p_crs[4][3:0], p_crs[3]};
  wire [11:0] p_wx   = {p_crs[6][3:0], p_crs[5]};
  wire [11:0] p_wy   = {p_crs[8][3:0], p_crs[7]};
  wire [11:0] p_ww   = {p_crs[10][3:0], p_crs[9]};
  wire [11:0] p_wh   = {p_crs[12][3:0], p_crs[11]};

  // Justification: (reg-a) blink frame counter and the pipeline stages.
  logic [6:0] fc;
  logic       blink_on;
  always_comb begin
    unique case (p_blink)
      2'd0:    blink_on = fc[5:4] == 2'd0;
      2'd1:    blink_on = !fc[4];
      2'd2:    blink_on = !fc[5];
      default: blink_on = !fc[6];
    endcase
  end

  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) fc <= '0;
    else if (ce && vs && !vs_d) fc <= fc + 7'd1;
  end

  // Screen-space cursor geometry.
  logic signed [13:0] cur_x0, cur_y0, xc, yc, wx0, wy0, wwid, whgt;
  logic        [1:0]  th;
  logic        [7:0]  rmask;
  logic               use_ov0;
  // Justification: (reg-c) cx (quasi-static) as a register for its synchronizer.
  logic cx_r;
  wire  p_iscx;
  always_ff @(posedge clk) cx_r <= cx;
  hx_sync u_s_cx (.clk(clk_pix), .d(cx_r), .q(p_iscx));
  wire signed [13:0] xbias = p_iscx ? 14'(CX_XBIAS) : 14'(CUR_XBIAS);
  wire signed [13:0] ybias = p_iscx ? 14'(CX_YBIAS) : 14'(CUR_YBIAS);
  wire signed [13:0] cy_s = p_cy[11:6] == 6'h3F ? {2'b11, p_cy} : {2'b00, p_cy};

  always_ff @(posedge clk_pix) begin
    if (ce) begin
      cur_x0  <= $signed({2'b00, p_cx}) - xbias;
      cur_y0  <= cy_s - ybias;
      xc      <= cur_x0 + 14'sd31;
      yc      <= cur_y0 + 14'sd31;
      wx0     <= $signed({2'b00, p_wx}) - xbias - 14'sd1;
      wy0     <= $signed({2'b00, p_wy}) - ybias - 14'sd1;
      wwid    <= $signed({2'b00, p_ww}) + 14'sd8;
      whgt    <= $signed({2'b00, p_wh}) + 14'sd2;
      th      <= p_ccr[2:1];
      rmask   <= p_prm & ~(blink_on ? 8'h00 : p_pbm);
      use_ov0 <= p_ov0en && !p_xovl && !p_ilv0;
    end
  end

  // Stage 1: inputs and cursor-relative coordinates.
  logic [7:0]  pix1;
  logic [3:0]  syn1;                // act, de, hs, vs
  logic [1:0]  ph1;
  logic signed [13:0] dx1, dy1, dxc1, dyc1, wdx1, wdy1;
  logic        cl1;                 // comparator sample point
  wire signed [13:0] pxs = {2'b00, px};
  wire signed [13:0] pys = {2'b00, py};

  always_ff @(posedge clk_pix) begin
    if (ce) begin
      pix1 <= pix;
      syn1 <= {act, de, hs, vs};
      ph1  <= px[1:0];
      dx1  <= pxs - cur_x0;
      dy1  <= pys - cur_y0;
      dxc1 <= pxs - xc;
      dyc1 <= pys - yc;
      wdx1 <= pxs - wx0;
      wdy1 <= pys - wy0;
      cl1  <= pxs == cur_x0 - 14'(CMP_LEFT) && pys - cur_y0 >= 14'sd0 && pys - cur_y0 < 14'sd64;
    end
  end

  // Stage 2: palette and cursor RAM reads, cursor area tests.
  wire [7:0] pal_ra = pix1 & rmask;
  wire [9:0] cur_ra = {dy1[5:0], dx1[5:2]};
  wire signed [13:0] ths = {12'd0, th};

  logic [23:0] pal_q;
  logic [7:0]  cur_q;
  logic [3:0]  syn2;
  logic [1:0]  sub2, ph2;
  logic        in64_2, xh2, cl2;

  always_ff @(posedge clk_pix) if (ce) pal_q <= pal_pix[pal_ra];
  always_ff @(posedge clk_pix) if (ce) cur_q <= cur_pix[cur_ra];

  always_ff @(posedge clk_pix) begin
    if (ce) begin
      syn2   <= syn1;
      sub2   <= dx1[1:0];
      ph2    <= ph1;
      cl2    <= cl1 && syn1[3];
      in64_2 <= syn1[3] && dx1[13:6] == 8'd0 && dy1[13:6] == 8'd0;
      xh2    <= syn1[3] &&
                wdx1 >= 14'sd0 && wdx1 < wwid &&
                wdy1 >= 14'sd0 && wdy1 < whgt &&
                ((dxc1 >= -ths && dxc1 <= ths) || (dyc1 >= -ths && dyc1 <= ths));
    end
  end

  // Stage 3: cursor code, overlay or cursor colour.
  logic [1:0] cb_raw;
  always_comb begin
    unique case (sub2)
      2'd0:    cb_raw = cur_q[7:6];
      2'd1:    cb_raw = cur_q[5:4];
      2'd2:    cb_raw = cur_q[3:2];
      default: cb_raw = cur_q[1:0];
    endcase
  end

  wire [1:0] cb       = cb_raw & {p_ccr[7], p_ccr[6]} & {2{in64_2}};
  wire [1:0] ram_code = p_xcur ? (cb[1] ? {1'b1, cb[0]} : 2'b00) : cb;
  wire [1:0] xh_code  = {p_ccr[5], p_ccr[4]} & {2{xh2}};
  wire [1:0] mix_code = p_ccr[3] ? (ram_code | xh_code) : (ram_code ^ xh_code);
  wire [1:0] code     = (p_ccr[0] && !blink_on) ? 2'b00 : mix_code;

  logic [23:0] rgb3;                // DAC data: overlay or cursor colour, else palette
  logic [3:0]  syn3;
  logic [1:0]  ph3;
  logic        cl3;

  always_ff @(posedge clk_pix) begin
    if (ce) begin
      rgb3     <= code != 2'b00 || use_ov0 ? p_aux[code] : pal_q;
      syn3     <= syn2;
      ph3      <= ph2;
      cl3      <= cl2;
    end
  end

  // Stage 4: DAC data and outputs.
  logic        act4, cl4;
  // Justification: (reg-b) the comparator levels of the DAC data, with and
  // without pedestal, so that the comparator clock only selects and compares.
  logic [2:0][19:0] lv_p, lv_n;      // [2] R, [1] G, [0] B

  always_ff @(posedge clk_pix) begin
    if (ce) begin
      {de_o, hs_o, vs_o} <= syn3[2:0];
      act4 <= syn3[3];
      cl4  <= cl3;
      for (int i = 0; i < 3; i++) begin
        lv_p[i] <= lvl(rgb3[8 * i +: 8], 1'b1);
        lv_n[i] <= lvl(rgb3[8 * i +: 8], 1'b0);
      end
      {r, g, b} <= syn3[3] ? rgb3 : 24'h000000;
    end
  end

  // Signature. The CPU sees it in the frames of the retrace interrupt
  // (vbl), not of this raster, whose rate differs: each frame's signature
  // from zero is taken per pixel phase (fs), and kept (fl, with its sample
  // count nl) when no change to the picture (img_chg, or a write here other
  // than the test and signature registers) fell in it. An engine on clk
  // works out what the register will hold after the next vbl: the seed V0
  // carried through k+1 frames, each N zero-data steps and then fl. At vbl
  // the register takes it; after 8 frames V0 moves up to it.
  localparam logic [23:0] TAPS = 24'hD55554;   // S2,4,...,22,23
  wire [23:0] dsig = {rgb3[7:0], rgb3[15:8], rgb3[23:16]};   // {B,G,R}

  function automatic logic [23:0] lz(input logic [23:0] x, input int n);
    logic [23:0] y;
    y = x;
    for (int i = 0; i < n; i++) y = {y[22:0], ^(y & TAPS)};
    lz = y;
  endfunction

  // Changes on clk: a request (toggle) once one is pending and the last
  // was answered; clk_pix answers each, a change in its frame.
  wire chg = img_chg || pal_wen || aux_we || cur_we || crs_we ||
             (ctl_we && a[3:0] != 4'hB && !is_sar);
  // Justification: (reg-c) the pending change and the request toggle; in
  // clk_pix the answer.
  logic chg_pend, chg_t, chg_a;
  wire  chg_a_s, chg_t_s;
  hx_sync u_s_cha (.clk, .d(chg_a), .q(chg_a_s));
  hx_sync u_s_cht (.clk(clk_pix), .d(chg_t), .q(chg_t_s));
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      chg_pend <= 1'b0; chg_t <= 1'b0;
    end else if ((chg || chg_pend) && chg_a_s == chg_t) begin
      chg_t <= !chg_t; chg_pend <= 1'b0;
    end else if (chg) begin
      chg_pend <= 1'b1;
    end
  end
  wire p_chg = chg_t_s != chg_a;

  // Justification: (reg-a) per-phase frame signatures, the sample count,
  // the frame's change flag, vertical sync delayed, the data strobe sample.
  logic [3:0][23:0] fs;
  logic [23:0] ncnt;
  logic        fdirty, vs3_d;
  logic [23:0] ssar;
  wire         vs_rise = ce && syn3[0] && !vs3_d;
  wire         p_kept  = !fdirty && !p_chg;

  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      fs <= '0; ncnt <= '0; fdirty <= 1'b1; vs3_d <= 1'b0; chg_a <= 1'b0; ssar <= '0;
    end else begin
      if (ce) vs3_d <= syn3[0];
      if (p_chg) chg_a <= chg_t_s;
      if (ce && syn3[3] && !p_phase[2] && ph3 == p_phase[1:0]) ssar <= dsig;
      if (vs_rise) begin
        fs <= '0;
        ncnt <= '0;
        fdirty <= 1'b0;
      end else begin
        // a change before the frame's first sample leaves it clean
        if (p_chg && ncnt != 24'd0) fdirty <= 1'b1;
        if (ce && syn3[3]) begin
          fs[ph3] <= ~dsig ^ {fs[ph3][22:0], ^(fs[ph3] & TAPS)};
          if (ph3 == 2'd0) ncnt <= ncnt + 24'd1;
        end
      end
    end
  end

  // Each frame's result to clk: kept, its signatures and sample count.
  wire [120:0] frm_q;
  wire         frm_new;
  hx_xword #(.W(121), .ONCHANGE(1'b0)) u_xfrm (
    .clk_s(clk_pix), .rst_n(p_rst_n), .d({p_kept, fs, ncnt}), .send(vs_rise),
    .clk_d(clk), .q(frm_q), .new_q(frm_new)
  );
  // The data strobe sample and blanking, and the comparator, to clk.
  wire [23:0] ssar_q;
  wire        ssar_new;
  hx_xword #(.W(24)) u_xss (
    .clk_s(clk_pix), .rst_n(p_rst_n), .d(ssar), .send(1'b0), .clk_d(clk), .q(ssar_q), .new_q(ssar_new)
  );
  // Justification: (reg-a) the comparator output, in clk_pix.
  logic cmp_p;
  wire  act4_s;
  hx_sync u_s_act (.clk, .d(act4), .q(act4_s));
  hx_sync u_s_cmp (.clk, .d(cmp_p), .q(cmp));

  // clk: the engine.
  // Justification: (reg-a) kept per-phase signatures and sample count, the
  // seed and frame count, and the engine.
  wire        c_strobe = ctl[3][0];
  wire [2:0]  c_phase  = ctl[11][2:0];
  logic [3:0][23:0] fl;
  logic [23:0] nl;
  logic [23:0] v0, sx, snx, rem;
  logic [2:0]  sk, si;
  logic        srun, sgo;

  wire fl_new  = frm_new && frm_q[120];
  wire seed_we = ctl_we && is_sar && !c_strobe;
  wire apply   = vbl && !c_phase[2] && !c_strobe;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      fl <= '0; nl <= '0;
    end else if (fl_new) begin
      fl <= frm_q[119:24];
      nl <= frm_q[23:0];
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sk <= '0; srun <= 1'b0; sgo <= 1'b0; v0 <= '0; snx <= '0;
    end else begin
      sgo <= seed_we || apply || fl_new || (ctl_we && a[3:0] == 4'hB);
      if (c_strobe) begin
        if (ssar_new) sar <= ssar_q;
        else if (ctl_we && is_sar && !act4_s)
          unique case (a[1:0])
            2'd0: sar[7:0] <= wd;
            2'd1: sar[15:8] <= wd;
            default: sar[23:16] <= wd;
          endcase
      end else if (seed_we) begin
        unique case (a[1:0])
          2'd0: begin sar[7:0] <= wd; v0 <= {sar[23:8], wd}; end
          2'd1: begin sar[15:8] <= wd; v0 <= {sar[23:16], wd, sar[7:0]}; end
          default: begin sar[23:16] <= wd; v0 <= {wd, sar[15:0]}; end
        endcase
        sk <= '0;
      end else if (apply) begin
        sar <= snx;
        if (sk == 3'd7) begin
          v0 <= snx;
          sk <= '0;
        end else sk <= sk + 3'd1;
      end
      if (sgo) begin
        sx <= v0; si <= '0; rem <= nl; srun <= 1'b1;
      end else if (srun) begin
        if (rem >= 24'd512) begin
          sx <= lz(sx, 512);
          rem <= rem - 24'd512;
        end else if (rem >= 24'd8) begin
          sx <= lz(sx, 8);
          rem <= rem - 24'd8;
        end else if (rem != 24'd0) begin
          sx <= lz(sx, 1);
          rem <= rem - 24'd1;
        end else begin
          sx <= sx ^ fl[c_phase[1:0]];
          rem <= nl;
          si <= si + 3'd1;
          if (si == sk) begin
            snx <= sx ^ fl[c_phase[1:0]];
            srun <= 1'b0;
          end
        end
      end
    end
  end

  assign dbg = {ctl[11], ctl[3], sar};

  // Justification: (reg-a) debug counts of the frames kept and not kept
  // (dirty) since the CPU last wrote the seed.
  logic [7:0] n_kept, n_dirty;
  always_ff @(posedge clk) begin
    if (!rst_n || seed_we) begin
      n_kept <= '0; n_dirty <= '0;
    end else if (frm_new) begin
      if (fl_new) n_kept <= n_kept + {7'd0, n_kept != 8'hFF};
      else        n_dirty <= n_dirty + {7'd0, n_dirty != 8'hFF};
    end
  end
  assign dbg_sig = {n_kept, v0, n_dirty, nl, 5'd0, sk, fl[c_phase[1:0]]};

  // Comparator, in units of mV * 255: 660 = 512+128+16+4, 714 = 512+128+64+8+2.
  function automatic logic [19:0] lvl(input logic [7:0] v, input logic ped);
    logic [19:0] x;
    x = 20'(v);
    lvl = ped ? 20'd13770 + (x << 9) + (x << 7) + (x << 4) + (x << 2)
              : (x << 9) + (x << 7) + (x << 6) + (x << 3) + (x << 1);
  endfunction
  wire [2:0][19:0] lv = p_ped ? lv_p : lv_n;
  wire [19:0] lp = (p_csel[7] ? lv[2] : lv[1]) +
                   (!p_csel[7] && p_sync ? 20'd72930 : 20'd0);
  wire [19:0] lplus  = p_csel[7] || p_csel[6] ? lp : 20'd0;
  wire [19:0] lminus = p_csel[5] ? lv[0] : p_csel[4] ? 20'd38250 : 20'd0;
  always_ff @(posedge clk_pix) if (ce && cl4 && act4) cmp_p <= lplus > lminus;

  logic unused_p;
  assign unused_p = ^{reg_new, c_cr0[7:6], c_cr0[4], c_cr0[1:0], c_cr2[5:3], c_ilv[7:1], c_tst[3],
                      p_strobe, p_crs[2][7:4], p_crs[4][7:4], p_crs[6][7:4], p_crs[8][7:4],
                      p_crs[10][7:4], p_crs[12][7:4]};

endmodule

`default_nettype wire
