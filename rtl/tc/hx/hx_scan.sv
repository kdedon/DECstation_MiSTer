// HX scan-out: VRAM fetched on clk, the raster and pixels on clk_pix (a
// pixel every clk_pix clock), for the RAMDAC and the scaler.
//
// The active area and base come from the SFB's video registers (width
// HSETUP[8:0] * 4, height VSETUP[10:0], base row VBASE * 4096 bytes).
// Raster:
//   - native: the registers' own timing (hx_vtime's fields: after the
//     active area the short porch, sync, the long porch; HSETUP in units of
//     4 pixels, VSETUP in lines) at clk_pix's rate: the CX's and the 3100's
//     1280 x 901, the HX's 1704 x 1064. Horizontal sync after the short
//     porch; vertical sync from the same point of the line before (the
//     3100's "front porch 12 pixels" after the last active line, with a
//     short porch of 0 lines);
//   - otherwise the scaler raster: a fixed HTOT x VTOT whatever the size
//     (60 Hz at 88.009 MHz), sync 32 pixels from 16 after the active area,
//     2 lines from 2 lines after it.
// With VIDEO_VALID clear, or a size that is not plausible (or too big for
// the raster), the raster keeps the last good (or the default 1280x1024)
// size and is black. The registers cross to clk_pix as one word (held
// until clk_pix has it) and take effect when vertical blanking starts.
//
// The screen's scan lines are packed end to end in VRAM, so the frame is
// one stream of bytes. At the start of vertical blanking (clk_pix) the
// FIFO is flushed: clk_pix empties its side and signals clk, which waits
// for its bursts in flight and for the read pointer, empties its side,
// fetches the frame in bursts while the FIFO has room, and answers eight
// clocks later; clk_pix reads nothing until the answer. The FIFO is a
// dual-clock RAM with Gray pointers, each through two flops into the other
// domain. Each active pixel takes the next byte; the FIFO is read ahead
// into the next word, so a word is ready on the clock after the last pixel
// of the one before. An empty FIFO at an active pixel gives pixel 0 and
// counts the frame in n_ufr.
// With mono (quasi-static) each pixel takes the next bit instead, bit 0 of
// a byte first, as pixel 0x80 (set) or 0.
// vb (clk) pulses once for each start of vertical blanking.
`default_nettype none

module hx_scan #(
  parameter int HTOT   = 1376,
  parameter int VTOT   = 1066,
  parameter int BURST  = 32,
  parameter int FAW    = 8          // FIFO of 2^FAW words
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clk_pix,
  input  logic        native,       // quasi-static
  input  logic [27:0] hsetup,
  input  logic [27:0] vsetup,
  input  logic [8:0]  vbase,
  input  logic        vvalid,
  input  logic        mono,

  output logic        f_req,        // held until f_ack
  output logic [18:0] f_addr,
  output logic [7:0]  f_burst,
  input  logic        f_ack,
  input  logic        f_rvalid,
  input  logic [63:0] f_rdata,
  output logic        vb,           // clk: vertical blanking started
  output logic [15:0] n_ufr,        // clk: frames with an underrun (saturating)

  // clk_pix
  output logic        ce_pix,
  output logic        act,          // pixel valid (BLANK* high)
  output logic        de,
  output logic        hs,
  output logic        vs,
  output logic [7:0]  pix,
  output logic [11:0] px,
  output logic [11:0] py
);

  localparam int PVW = 111;

  // ---------------------------------------------------------------- clk
  // The frame parameters: whether it shows, native, mono, size, raster.
  // Three register stages, each a whole snapshot of the inputs: the
  // fields, their first sums, the word. They are setup values, so their
  // age does not matter.
  // Justification: (reg-b) the parameter arithmetic's pipeline.
  logic        s1_nat, s1_mono, s1_val, s2_nat, s2_mono, s2_ok;
  logic [27:0] s1_h, s1_v;
  logic [11:0] s2_w, s2_hgt, s2_hs0, s2_hsw, s2_vs0, s2_vsw;
  logic [12:0] s2_ht, s2_vt;
  logic [PVW-1:0] pv_d;
  wire [11:0] nw  = {1'b0, s1_h[8:0], 2'b00};
  wire [11:0] nh  = {1'b0, s1_v[10:0]};
  wire [11:0] hfp = {5'd0, s1_h[13:9], 2'b00};
  wire [11:0] hsw = {3'd0, s1_h[20:14], 2'b00};
  wire [11:0] hbp = {3'd0, s1_h[27:21], 2'b00};
  wire [11:0] vfp = {7'd0, s1_v[15:11]};
  wire [11:0] vsw = {6'd0, s1_v[21:16]};
  wire [11:0] vbp = {6'd0, s1_v[27:22]};
  always_ff @(posedge clk) begin
    {s1_nat, s1_mono, s1_val, s1_h, s1_v} <= {native, mono, vvalid, hsetup, vsetup};

    s2_nat  <= s1_nat;
    s2_mono <= s1_mono;
    s2_w    <= nw;
    s2_hgt  <= nh;
    s2_ok   <= s1_val && nw >= 12'd64 && nh >= 12'd64 &&
               (s1_nat ? hsw != 12'd0 && vsw != 12'd0 && hbp != 12'd0 && vbp != 12'd0
                       : nw <= 12'(HTOT - 64) && nh <= 12'(VTOT - 8));
    s2_hs0  <= s1_nat ? nw + hfp : nw + 12'd16;
    s2_hsw  <= s1_nat ? hsw : 12'd32;
    s2_ht   <= 13'(hsw) + 13'(hbp);
    s2_vs0  <= s1_nat ? nh + vfp : nh + 12'd2;
    s2_vsw  <= s1_nat ? vsw : 12'd2;
    s2_vt   <= 13'(vsw) + 13'(vbp);
  end
  wire [12:0] ntot_h = 13'(s2_hs0) + s2_ht;
  wire [12:0] ntot_v = 13'(s2_vs0) + s2_vt;
  // {ok, native, mono, w, h, h - 1, htot - 2, hs0, hs1, vtot - 1, vs0 - 1, vs1 - 1}
  always_ff @(posedge clk)
    pv_d <= {s2_ok && (!s2_nat || (!ntot_h[12] && !ntot_v[12])), s2_nat, s2_mono,
             s2_w, s2_hgt, s2_hgt - 12'd1,
             s2_nat ? ntot_h[11:0] - 12'd2 : 12'(HTOT - 2), s2_hs0, s2_hs0 + s2_hsw,
             s2_nat ? ntot_v[11:0] - 12'd1 : 12'(VTOT - 1), s2_vs0 - 12'd1, s2_vs0 + s2_vsw - 12'd1};

  // Justification: (reg-c) the parameter word held for clk_pix, its toggle
  // and wait, whether a new one differs from it; the vertical blanking toggle's edge detector, the flush
  // answer and its delay, the underrun toggle's edge detector; (reg-a)
  // fetch state, the write pointer in binary and Gray.
  logic [PVW-1:0] pv_q;
  logic           pv_t, pv_busy, pv_ne;
  logic           vb_s_d, fl_t, fl_go, uf_s_d;
  logic [2:0]     fl_n;
  logic [18:0]    fa;
  logic [19:0]    fleft;
  logic [7:0]     infl;
  logic           restart;
  logic [FAW:0]   wp, wp_g;
  wire            pv_a_s, vb_s, uf_s;
  wire  [FAW:0]   rp_g_s;
  // clk_pix registers that clk samples (declared here for the synchronizers)
  logic           pv_a, vb_t, uf_t;
  logic [FAW:0]   rp, rp_g;

  hx_sync u_s_pva (.clk, .d(pv_a), .q(pv_a_s));
  hx_sync u_s_vb  (.clk, .d(vb_t), .q(vb_s));
  hx_sync u_s_uf  (.clk, .d(uf_t), .q(uf_s));
  genvar gi;
  generate for (gi = 0; gi <= FAW; gi++) begin : g_rps
    hx_sync u_s (.clk, .d(rp_g[gi]), .q(rp_g_s[gi]));
  end endgenerate

  // Parameters: a new word once clk_pix has answered the last.
  // pv_ne is a clock behind; pv_busy outlasts that after a send.
  always_ff @(posedge clk) pv_ne <= pv_q != pv_d;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pv_q <= '0; pv_t <= 1'b0; pv_busy <= 1'b0;
    end else if (!pv_busy && pv_ne) begin
      pv_q <= pv_d; pv_t <= !pv_t; pv_busy <= 1'b1;
    end else if (pv_busy && pv_a_s == pv_t) begin
      pv_busy <= 1'b0;
    end
  end

  // Frame size in words, as the parameters last sent.
  wire [23:0] fpix   = 24'(pv_q[107:96]) * 24'(pv_q[95:84]);
  wire [19:0] fwords = !pv_q[110] ? 20'd0 : pv_q[108] ? 20'((fpix + 24'd63) >> 6)
                                                    : 20'((fpix + 24'd7) >> 3);

  // Fetch: at each start of vertical blanking, once no burst is in flight
  // and clk_pix's read pointer is back at 0, empty the FIFO and fetch the
  // frame in bursts while there is room for one; answer eight clocks after
  // the emptying, when clk_pix's copy of the write pointer is the new one.
  // clk_pix's read pointer in binary, registered after its synchronizer.
  // A clock older, it only understates the room; after a flush it stays 0
  // until clk answers.
  // Justification: (reg-b) the Gray decode, off the fetch enables.
  logic [FAW:0] rp_s;
  always_ff @(posedge clk) begin
    if (!rst_n) rp_s <= '0;
    else        rp_s <= g2b(rp_g_s);
  end
  wire [FAW:0] used = wp - rp_s;
  wire         room = used + (FAW+1)'(BURST) <= (FAW+1)'(2 ** FAW);
  wire         vb_rise = vb_s != vb_s_d;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      f_req <= 1'b0; fleft <= '0; infl <= '0; restart <= 1'b0; vb_s_d <= 1'b0;
      fl_t <= 1'b0; fl_go <= 1'b0; fl_n <= '0;
      wp <= '0; wp_g <= '0; vb <= 1'b0; fa <= '0; f_addr <= '0; f_burst <= '0;
    end else begin
      vb_s_d <= vb_s;
      vb <= vb_rise;
      if (vb_rise) restart <= 1'b1;
      if (f_ack) begin
        f_req <= 1'b0;
        fa <= fa + 19'(f_burst);
        fleft <= fleft - 20'(f_burst);
        infl <= f_burst;
      end else if (f_rvalid) begin
        infl <= infl - 8'd1;
      end
      if (fl_go) begin
        fl_n <= fl_n + 3'd1;
        if (fl_n == 3'd7) begin
          fl_go <= 1'b0;
          fl_t <= vb_s_d;
        end
      end
      if (restart && !vb_rise && !f_req && infl == 8'd0 && rp_s == '0) begin
        restart <= 1'b0;
        wp <= '0; wp_g <= '0;
        fl_go <= 1'b1; fl_n <= '0;
        fa <= {1'b0, vbase, 9'd0};
        fleft <= fwords;
      end else begin
        if (f_rvalid) begin
          wp <= wp + 1'b1;
          wp_g <= b2g(wp + 1'b1);
        end
        if (!restart && !f_req && infl == 8'd0 && fleft != 20'd0 && room) begin
          f_req <= 1'b1;
          f_addr <= fa;
          f_burst <= fleft < 20'(BURST) ? fleft[7:0] : 8'(BURST);
        end
      end
    end
  end

  // Dual-clock RAM: clk_pix uses a word only with rp short of its copy of
  // the write pointer (fre), so never one being written; after a flush it
  // uses none until clk has emptied its side and answered.
  logic [63:0] fifo [2 ** FAW];
  always_ff @(posedge clk) if (f_rvalid) fifo[wp[FAW-1:0]] <= f_rdata;

  // Frames with an underrun: clk_pix toggles uf_t for each.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      uf_s_d <= 1'b0; n_ufr <= '0;
    end else begin
      uf_s_d <= uf_s;
      if (uf_s != uf_s_d && n_ufr != 16'hFFFF) n_ufr <= n_ufr + 16'd1;
    end
  end

  // ---------------------------------------------------------------- clk_pix
  // Reset: rst_n (a register) through two clk_pix flops.
  wire p_rst_n;
  hx_sync u_s_rst (.clk(clk_pix), .d(rst_n), .q(p_rst_n));

  // Justification: (reg-a) the next parameters and those in use, the
  // raster, the read pointer, the read-ahead words, the frame's underrun,
  // and the outputs.
  wire          pv_t_s, fl_s;
  wire  [FAW:0] wp_g_s;
  logic [PVW-1:0] pv_n, pv_c;
  logic [11:0]  x0, y0, x, y;
  logic [63:0]  head, nxt, fq;
  logic         head_v, nxt_v, rd_pend, uf;
  logic [2:0]   bi, mb;

  hx_sync u_s_pvt (.clk(clk_pix), .d(pv_t), .q(pv_t_s));
  hx_sync u_s_fl  (.clk(clk_pix), .d(fl_t), .q(fl_s));
  generate for (gi = 0; gi <= FAW; gi++) begin : g_wps
    hx_sync u_s (.clk(clk_pix), .d(wp_g[gi]), .q(wp_g_s[gi]));
  end endgenerate

  wire        c_ok   = pv_c[110];
  wire        c_nat  = pv_c[109];
  wire        c_mono = pv_c[108];
  wire [11:0] w    = pv_c[107:96], hgt  = pv_c[95:84], hm1 = pv_c[83:72];
  wire [11:0] xtm2 = pv_c[71:60], hs0 = pv_c[59:48], hs1 = pv_c[47:36];
  wire [11:0] ytm1 = pv_c[35:24], vs0m1 = pv_c[23:12], vs1m1 = pv_c[11:0];
  wire        n_ok = pv_n[110];

  logic pv_f;                       // pv_n new, not yet looked at
  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      pv_a <= 1'b0; pv_n <= '0;
    end else if (pv_t_s != pv_a) begin
      pv_n <= pv_q;                 // held by clk until the answer
      pv_a <= pv_t_s;
    end
  end
  wire now = pv_f && (!c_ok || !n_ok);

  // Stage 0: the raster counters. Their compares are registers: xlast is
  // the line's last pixel (seen a clock before), yvis and ylast the last
  // active and the last line (a clock after the line starts, used at its
  // end). The parameters change as vertical blanking starts, or at once
  // (vertical blanking starting) from or to an invalid picture.
  logic xlast, yvis, ylast;
  wire  vb_start = xlast && yvis;
  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      x0 <= '0; y0 <= '0; pv_f <= 1'b0;
      xlast <= 1'b0; yvis <= 1'b0; ylast <= 1'b0;
      pv_c <= {3'b000, 12'd1280, 12'd1024, 12'd1023, 12'(HTOT - 2), 12'd1296, 12'd1328,
               12'(VTOT - 1), 12'd1025, 12'd1027};
    end else begin
      x0    <= xlast ? 12'd0 : x0 + 12'd1;
      xlast <= x0 == xtm2;
      yvis  <= y0 == hm1;
      ylast <= y0 == ytm1;
      if (xlast) y0 <= ylast ? 12'd0 : y0 + 12'd1;
      pv_f <= pv_t_s != pv_a || (pv_f && !now && !vb_start);
      if (now || vb_start) begin
        if (n_ok) begin
          pv_c <= pv_n;
          y0   <= pv_n[95:84];
        end else begin
          pv_c[110] <= 1'b0;
        end
      end
      if (now && n_ok) begin
        x0    <= '0;
        xlast <= 1'b0;
      end
    end
  end

  // Stage 1: the position with its compares, and the start of vertical
  // blanking, where the FIFO starts a frame.
  // Justification: (reg-b) the raster position and its decodes.
  logic a_now, a_ok, vb1, hs_r, xs, y0gt, y0eq, y1lt, y1eq;
  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      x <= '0; y <= '0; a_now <= 1'b0; a_ok <= 1'b0; vb1 <= 1'b0; vb_t <= 1'b0;
      {hs_r, xs, y0gt, y0eq, y1lt, y1eq} <= '0;
    end else begin
      x     <= x0;
      y     <= y0;
      a_now <= x0 < w && y0 < hgt && !now;
      a_ok  <= x0 < w && y0 < hgt && !now && c_ok;
      vb1   <= vb_start || (now && n_ok);
      if (vb1) vb_t <= !vb_t;
      hs_r  <= x0 >= hs0 && x0 < hs1;
      xs    <= x0 >= hs0;
      y0gt  <= y0 > vs0m1;
      y0eq  <= y0 == vs0m1;
      y1lt  <= y0 < vs1m1;
      y1eq  <= y0 == vs1m1;
    end
  end
  wire        ready = fl_s == vb_t;           // the FIFO holds this frame
  wire        pop   = a_ok && head_v && bi == 3'd7 && (!c_mono || mb == 3'd7);

  // FIFO read side, read ahead into head and nxt; emptied as vertical
  // blanking starts, read again once clk has answered.
  wire [FAW:0] wp_s = g2b(wp_g_s);
  wire         fre  = ready && !rd_pend && !nxt_v && wp_s != rp;
  always_ff @(posedge clk_pix) fq <= fifo[rp[FAW-1:0]];

  always_ff @(posedge clk_pix) begin
    if (!p_rst_n || vb1) begin
      rp <= '0; rp_g <= '0; head_v <= 1'b0; nxt_v <= 1'b0; rd_pend <= 1'b0; bi <= '0; mb <= '0;
    end else begin
      rd_pend <= fre;
      if (fre) begin
        rp <= rp + 1'b1;
        rp_g <= b2g(rp + 1'b1);
      end
      if (pop) begin
        // the next word, if there is one, becomes the current one
        head   <= nxt_v ? nxt : fq;
        head_v <= nxt_v || rd_pend;
        nxt    <= fq;
        nxt_v  <= nxt_v && rd_pend;
      end else if (rd_pend) begin
        if (!head_v) begin head <= fq; head_v <= 1'b1; end
        else begin nxt <= fq; nxt_v <= 1'b1; end
      end
      if (a_ok && head_v) begin
        if (!c_mono || mb == 3'd7) bi <= bi + 3'd1;
        mb <= c_mono ? mb + 3'd1 : 3'd0;
      end
    end
  end

  // Output, one register stage.
  wire vs_nat = (y0gt || (y0eq && xs)) && (y1lt || (y1eq && !xs));
  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      ce_pix <= 1'b0; act <= 1'b0; de <= 1'b0; hs <= 1'b0; vs <= 1'b0;
      pix <= '0; px <= '0; py <= '0;
    end else begin
      ce_pix <= 1'b1;
      de <= a_now;
      act <= a_ok;
      hs <= hs_r;
      vs <= c_nat ? vs_nat : y0gt && (y1lt || y1eq);
      pix <= !head_v ? 8'd0 : c_mono ? {head[{bi, mb}], 7'd0} : head[8 * bi +: 8];
      px <= x;
      py <= y;
    end
  end

  // Frames with an underrun, as a toggle for clk.
  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      uf <= 1'b0; uf_t <= 1'b0;
    end else if (vb1) begin
      uf <= 1'b0;
      if (uf) uf_t <= !uf_t;
    end else if (a_ok && !head_v) uf <= 1'b1;
  end

  function automatic logic [FAW:0] b2g(input logic [FAW:0] v);
    b2g = v ^ (v >> 1);
  endfunction
  function automatic logic [FAW:0] g2b(input logic [FAW:0] v);
    logic [FAW:0] o;
    o[FAW] = v[FAW];
    for (int i = FAW - 1; i >= 0; i--) o[i] = o[i + 1] ^ v[i];
    g2b = o;
  endfunction

endmodule

`default_nettype wire
