// PMAGB-BA "HX" TURBOchannel graphics option: the 16 MB slot.
//
//   +0x000000  option ROM, 128 KB, one byte per word (all four lanes)
//   +0x100000  SFB ASIC registers, repeating every 0x80
//   +0x140000  GP0 (bit 0, oscillator select)   +0x180000  GP1 (bit 0)
//   +0x1C0000  Bt459, ports at +0/4/8/C, data in lane 0
//   +0x200000  VRAM, first 2 MB (on screen)
//   +0x400000  VRAM, 4 MB (the second 2 MB is off screen); +0x800000 again
//
// With cx (quasi-static, changed with clr high) the slot is a PMAG-BA "CX"
// instead, 4 MB repeating:
//   +0x000000  VRAM, 1 MB (1024x864, rows 1024 bytes apart), again at +0x100000
//   +0x200000  Bt459, ports at +0/4/8/C repeating through the MB
//   +0x300000  interrupt clear (any write); reads 0
//   +0x380000  option ROM, 64 KB, one byte per word (all lanes), again at +0x3C0000
// VRAM goes through the SFB held in simple mode (copy, all planes), the ROM
// from its bank 128 KB above the HX's. The raster is the CX's 60 Hz
// timing (clk_pix at 69.1968 MHz); the retrace interrupt is latched at each
// vertical blanking until cleared.
// With kn01 as well (the DECstation 3100's frame buffer, kn01_fb) a write
// at +0x300000 sets the SFB's plane mask instead (data and byte enables as
// the SFB register), and with mono the scan-out takes a bit per pixel
// (hx_scan). The scan-out's pixels before the Bt459 come out on sc_*.
//
// Slot port, on clk, for a TURBOchannel decoder driven from the clock-
// enabled machine:
//   - the requester raises req with we, addr, be and wdata and holds them
//     until a clock with ack and take both high: the transfer clock;
//   - ack (with rdata for reads) rises when the access is done and stays
//     high, rdata stable, until a clock with take; it falls after that clock;
//   - after the transfer clock req is low, or high with the next access.
// So a requester stepped by a clock enable ties take to it; one that runs
// every clock ties take high. ack and rdata are registers that change only
// at the transfer clock and when an access completes; nothing here needs a
// multicycle constraint. Writes are acked once the SFB has taken them
// (it draws afterwards); the next access waits until it is done drawing.
// irq is a level (vertical retrace), for the system's slot interrupt.
// clr is the system reset (TURBOchannel RST): the SFB's registers reset, so
// VIDEO_VALID is clear and the picture black until the ROM sets it; the
// Bt459 has no reset and keeps its state. After power-on and each rising
// edge of clr, once the SFB is idle, VRAM (4 MB) is written with zeros;
// the output is black from clr until that is done and VIDEO_VALID is set,
// and slot accesses wait for the clear.
// authentic = 1 paces drawing to the real card's VRAM timing at the
// TURBOchannel clock (hx_sfb); 0 draws as fast as the memory allows.
// pace_2x paces at twice the TURBOchannel clock (a 25 MHz SFB, as on the
// 5000/200, in a 12.5 MHz 3MIN). TCCLK counts the slot's own clock: 12.5
// MHz, or 25 with tc_2x (quasi-static), from which the option ROM measures
// the oscillator.
//
// Memory port: DDRAM-style, 64-bit word addresses relative to the HX's
// area (VRAM words 0-0x7FFFF, ROM from ROM_WBASE): BURST for reads and
// writes, RD/WE held until BUSY is low (each write beat too), DOUT with
// DOUT_READY per beat, in command order; up to RD_MAX reads in flight.
//
// Video: the scan-out through the Bt459 on clk_pix, a pixel a clock
// (ce_pix, de, hs, vs, r, g, b, and sc_*). With cx, or with native (quasi-
// static), the raster is the video registers' own at clk_pix's rate (the
// CX's 1280 x 901, the HX's 1704 x 1064); otherwise the scaler raster
// (hx_scan). The retrace (the CX's interrupt, and the HX's with native)
// then comes from the raster, VBL_DLY clocks after its vertical blanking
// starts, once the Bt459's signature engine is done; without native the
// HX's comes from its own timing (hx_vtime). fb_*
// describe the VRAM for the framework's direct DDR3 framebuffer path
// (8 bpp with palette) instead; that path has no cursor.
`default_nettype none

module hx_slot #(
  parameter int TC_NUM  = 25,
  parameter int TC_DEN  = 200,
  parameter int VID_NUM = 16351,
  parameter int VID_DEN = 50000,
  parameter int VBL_DLY = 16384,
  parameter int RD_MAX  = 4,
  parameter logic [19:0] ROM_WBASE   = 20'h80000,
  parameter logic [31:0] FB_DDR_BASE = 32'h3000_0000
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clk_pix,
  input  logic        native,
  input  logic        authentic,
  input  logic        tc_2x,
  input  logic        pace_2x,
  input  logic        clr,
  input  logic        cx,
  input  logic        kn01,
  input  logic        mono,

  input  logic        req,
  input  logic        we,
  input  logic [23:2] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,
  output logic        irq,

  output logic [19:0] mem_addr,
  output logic [7:0]  mem_burst,
  output logic        mem_rd,
  output logic        mem_we,
  output logic [63:0] mem_din,
  output logic [7:0]  mem_be,
  input  logic        mem_busy,
  input  logic [63:0] mem_dout,
  input  logic        mem_dout_ready,

  // clk_pix
  output logic        ce_pix,
  output logic        de,
  output logic        hs,
  output logic        vs,
  output logic [7:0]  r,
  output logic [7:0]  g,
  output logic [7:0]  b,
  output logic        sc_ce,
  output logic        sc_act,
  output logic        sc_de,
  output logic        sc_hs,
  output logic        sc_vs,
  output logic [7:0]  sc_pix,
  output logic [11:0] sc_px,
  output logic [11:0] sc_py,
  // clk
  output logic [159:0] dbg,         // Bt459 signature state; test, CR2, signature; frames with underrun

  output logic        fb_en,
  output logic [4:0]  fb_format,
  output logic [11:0] fb_width,
  output logic [11:0] fb_height,
  output logic [31:0] fb_base,
  output logic [13:0] fb_stride,
  output logic        fb_pal_wr,
  output logic [7:0]  fb_pal_addr,
  output logic [23:0] fb_pal_dout
);

  typedef enum logic [1:0] { P_IDLE, P_BUSY, P_ACK } pst_e;
  typedef enum logic [1:0] { U_SFB, U_BT, U_GP, U_IRQ } unit_e;

  // The CX's video timing as HSETUP / VSETUP (hx_vtime): 1024 + 12 + 128
  // + 116 pixels, 864 + 0 + 3 + 34 lines.
  localparam logic [27:0] CX_HSETUP = {7'd29, 7'd32, 5'd3, 9'd256};
  localparam logic [27:0] CX_VSETUP = {6'd34, 6'd3, 5'd0, 11'd864};

  // Justification: (reg-a) the access being served (the SFB takes its own),
  // its target, the GP outputs and the scan-out clock enable delayed to the
  // Bt459's output.
  pst_e        pst;
  unit_e       unit;
  logic        q_we;
  logic        q_gp;                // GP1, else GP0
  logic [1:0]  q_port;              // Bt459 port
  logic        q_be0;
  logic [7:0]  q_wd;
  logic [1:0]  gp;
  // Justification: (reg-b) the SFB's select (P_BUSY with U_SFB) from a register.
  logic        sel_sfb;

  // VRAM clear: requested at power-on and on clr rising, run once the SFB
  // is idle, as 4-word zero bursts on the SFB's memory client port.
  // Justification: (reg-a) clr a clock ago, the clear requested and
  // running, bursts issued, and the output blanked (until VIDEO_VALID).
  logic        clr_q, cl_pend, cl_on, blank;
  logic [16:0] cl_n;
  wire         sfb_idle;
  wire         cl_wait = cl_pend || cl_on;

  wire        sfb_done, bt_done;
  wire [31:0] sfb_rd;
  wire [7:0]  bt_rd;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pst <= P_IDLE;
      sel_sfb <= 1'b0;
      ack <= 1'b0;
      gp <= '0;
      unit <= U_SFB;
    end else begin
      unique case (pst)
        P_IDLE: if (req && !cl_wait) begin
          q_we <= we; q_gp <= addr[19]; q_port <= addr[3:2]; q_be0 <= be[0]; q_wd <= wdata[7:0];
          if (cx) begin
            unit <= !addr[21] || addr[20:19] == 2'b11 || kn01 ? U_SFB : !addr[20] ? U_BT : U_IRQ;
            sel_sfb <= !addr[21] || addr[20:19] == 2'b11 || kn01;
          end else begin
            unit <= addr[23:21] != 3'd0 || !addr[20] || addr[19:18] == 2'd0 ? U_SFB :
                    addr[19:18] == 2'd3 ? U_BT : U_GP;
            sel_sfb <= addr[23:21] != 3'd0 || !addr[20] || addr[19:18] == 2'd0;
          end
          pst <= P_BUSY;
        end
        P_BUSY: begin
          if (unit == U_GP) begin
            if (q_we && q_be0) gp[q_gp] <= q_wd[0];
            rdata <= {31'd0, gp[q_gp]};
          end else if (unit == U_IRQ) begin
            rdata <= 32'd0;
          end else if (unit == U_BT) begin
            rdata <= {24'd0, bt_rd};
          end else begin
            rdata <= sfb_rd;
          end
          if (unit == U_GP || unit == U_IRQ || (unit == U_BT && bt_done) || (unit == U_SFB && sfb_done)) begin
            sel_sfb <= 1'b0;
            ack <= 1'b1;
            pst <= P_ACK;
          end
        end
        P_ACK: if (take) begin
          ack <= 1'b0;
          pst <= P_IDLE;
        end
        default: pst <= P_IDLE;
      endcase
    end
  end

  // SFB and memory.
  wire        mc_req, mc_we, mc_ack, mc_rvalid, f_req, f_ack, f_rvalid;
  wire [19:0] mc_addr;
  wire [18:0] f_addr;
  wire [7:0]  f_burst, mc_be;
  wire [2:0]  mc_burst, mc_beat;
  wire [63:0] mc_wdata, m_rdata;
  wire [27:0] hsetup, vsetup;
  wire [8:0]  vbase;
  wire        vvalid, tc_tick, pace_tick, vid_tick, vblank, vt_vblank, s_vb, vbl_r;

  wire        cl_start = cl_pend && !cl_on && pst == P_IDLE && sfb_idle;
  wire        sfb_req, sfb_we;
  wire [19:0] sfb_addr;
  wire [2:0]  sfb_burst;
  wire [63:0] sfb_wdata;
  wire [7:0]  sfb_be;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      clr_q <= 1'b1;
      cl_pend <= 1'b1;
      cl_on <= 1'b0;
      cl_n <= '0;
      blank <= 1'b1;
    end else begin
      clr_q <= clr;
      if (cl_start) begin
        cl_pend <= 1'b0;
        cl_on <= 1'b1;
        cl_n <= '0;
      end else if (cl_on && mc_ack) begin
        cl_n <= cl_n + 17'd1;
        if (cl_n == '1) cl_on <= 1'b0;
      end
      if (clr && !clr_q) cl_pend <= 1'b1;
      blank <= clr || cl_wait || (blank && !vvalid);
    end
  end

  assign mc_req   = cl_on || sfb_req;
  assign mc_we    = cl_on || sfb_we;
  assign mc_addr  = cl_on ? {1'b0, cl_n, 2'b00} : sfb_addr;
  assign mc_burst = cl_on ? 3'd4 : sfb_burst;
  assign mc_wdata = cl_on ? 64'd0 : sfb_wdata;
  assign mc_be    = cl_on ? 8'hFF : sfb_be;

  wire [27:0] sfb_hsetup, sfb_vsetup;
  wire [8:0]  sfb_vbase;
  wire        sfb_vvalid, sfb_irq;

  // CX: VRAM at the HX's first 2 MB, the ROM at the HX ROM's offsets
  // KN01: the plane mask register (0x28) at +0x300000
  wire [23:2] sfb_a = !cx       ? addr :
                      !addr[21] ? {4'b0010, addr[19:2]} :
                      kn01      ? {4'h1, 13'd0, 5'd10} : {6'd0, addr[17:2]};

  hx_sfb #(.ROM_WBASE(ROM_WBASE)) u_sfb (
    .clk, .rst_n, .authentic, .cx, .clr(clr || cl_start), .idle(sfb_idle),
    .ld(pst == P_IDLE), .sel(sel_sfb),
    .we, .addr(sfb_a), .be, .wdata,
    .done(sfb_done), .rdata(sfb_rd),
    .mc_req(sfb_req), .mc_we(sfb_we), .mc_addr(sfb_addr), .mc_burst(sfb_burst), .mc_beat,
    .mc_wdata(sfb_wdata), .mc_be(sfb_be), .mc_ack(mc_ack && !cl_on), .mc_rvalid, .mc_rdata(m_rdata),
    .tc_tick, .pace_tick, .vid_tick, .vblank,
    .hsetup(sfb_hsetup), .vsetup(sfb_vsetup), .vbase(sfb_vbase), .vvalid(sfb_vvalid), .irq(sfb_irq)
  );

  // The video the scan-out and timing run with: the SFB's, or the CX's
  // fixed raster, always valid.
  assign hsetup = cx ? CX_HSETUP : sfb_hsetup;
  assign vsetup = cx ? CX_VSETUP : sfb_vsetup;
  assign vbase  = cx ? 9'd0 : sfb_vbase;
  assign vvalid = cx || sfb_vvalid;

  // CX retrace interrupt: set in the raster's vertical blanking (cx_vbl),
  // cleared by a write to +0x300000 or the reset.
  // Justification: (reg-a) the interrupt latch.
  logic cx_irq, cx_vbl;
  always_ff @(posedge clk) begin
    if (!rst_n || clr || !cx)                                     cx_irq <= 1'b0;
    else if (pst == P_BUSY && unit == U_IRQ && q_we)              cx_irq <= 1'b0;
    else if (cx_vbl)                                              cx_irq <= 1'b1;
  end
  assign irq = cx ? cx_irq : sfb_irq;

  hx_vtime #(.TC_NUM(TC_NUM), .TC_DEN(TC_DEN), .VID_NUM(VID_NUM), .VID_DEN(VID_DEN)) u_vt (
    .clk, .rst_n, .hsetup, .vsetup, .vvalid, .tc_2x, .pace_2x, .cx, .tc_tick, .pace_tick, .vid_tick,
    .vblank(vt_vblank)
  );
  assign vblank = native && !cx ? vbl_r : vt_vblank;

  hx_memarb #(.RD_MAX(RD_MAX)) u_arb (
    .clk, .rst_n,
    .s_req(f_req), .s_addr({1'b0, f_addr}), .s_burst(f_burst), .s_ack(f_ack), .s_rvalid(f_rvalid),
    .c_req(mc_req), .c_we(mc_we), .c_addr(mc_addr), .c_burst(mc_burst), .c_beat(mc_beat),
    .c_wdata(mc_wdata), .c_be(mc_be),
    .c_ack(mc_ack), .c_rvalid(mc_rvalid), .rdata(m_rdata),
    .m_addr(mem_addr), .m_burst(mem_burst), .m_rd(mem_rd), .m_we(mem_we), .m_din(mem_din),
    .m_be(mem_be), .m_busy(mem_busy), .m_dout(mem_dout), .m_dout_ready(mem_dout_ready)
  );

  // Scan-out and Bt459.
  wire        s_ce, s_act, s_de, s_hs, s_vs;
  wire [7:0]  s_pix;
  wire [11:0] s_px, s_py;

  hx_scan u_scan (
    .clk, .rst_n, .clk_pix, .native(cx || native), .hsetup, .vsetup, .vbase, .vvalid, .mono,
    .f_req, .f_addr, .f_burst, .f_ack, .f_rvalid, .f_rdata(m_rdata), .vb(s_vb), .n_ufr,
    .ce_pix(s_ce), .act(s_act), .de(s_de), .hs(s_hs), .vs(s_vs), .pix(s_pix), .px(s_px), .py(s_py)
  );

  wire [15:0] n_ufr;
  assign {sc_ce, sc_act, sc_de, sc_hs, sc_vs, sc_pix, sc_px, sc_py} =
         {s_ce, s_act, s_de, s_hs, s_vs, s_pix, s_px, s_py};

  // The picture changes: VRAM written, the video registers, or an underrun.
  // Justification: (reg-b) the video registers and underrun count a clock
  // ago, to see them change.
  logic [77:0] vid_q;
  logic        img_chg;
  always_ff @(posedge clk) begin
    vid_q   <= {hsetup, vsetup, vbase, vvalid, n_ufr[11:0]};
    img_chg <= (mc_req && mc_we) || vid_q != {hsetup, vsetup, vbase, vvalid, n_ufr[11:0]};
  end
  wire [39:0] bt_dbg;
  wire [95:0] bt_sig;
  wire        pal_we;
  wire [7:0]  bt_r, bt_g, bt_b;
  wire [7:0]  pal_wa;
  wire [23:0] pal_wd;

  // The raster's retrace: VBL_DLY clocks after its vertical blanking
  // starts (s_vb), late enough for the Bt459's signature engine (up to
  // eight frames of it) and early in the blanking (164 us); in a raster
  // whose frame is shorter, at the next frame's.
  // Justification: (reg-a) the delay count and the retrace pulse.
  logic        dly_on;
  logic [$clog2(VBL_DLY+1)-1:0] dly;
  logic        vbl_q;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      dly_on <= 1'b0; dly <= '0; vbl_q <= 1'b0;
    end else begin
      vbl_q <= 1'b0;
      if (s_vb) begin
        // a raster shorter than the delay: the pending retrace now
        if (dly_on) vbl_q <= 1'b1;
        dly_on <= 1'b1;
        dly    <= '0;
      end else if (dly_on) begin
        dly <= dly + 1'b1;
        if (dly == $bits(dly)'(VBL_DLY - 1)) begin
          dly_on <= 1'b0;
          vbl_q  <= 1'b1;
        end
      end
    end
  end
  assign vbl_r  = vbl_q;
  assign cx_vbl = cx && vbl_q;

  hx_bt459 u_bt (
    .clk, .rst_n, .clk_pix, .cx,
    .sel(pst == P_BUSY && unit == U_BT), .we(q_we), .port(q_port), .wd(q_wd),
    .done(bt_done), .rd(bt_rd),
    .pal_we, .pal_wa, .pal_wd,
    .ce(s_ce), .act(s_act), .de(s_de), .hs(s_hs), .vs(s_vs), .vbl(cx ? cx_vbl : vblank), .img_chg,
    .pix(s_pix), .px(s_px), .py(s_py),
    .r(bt_r), .g(bt_g), .b(bt_b), .de_o(de), .hs_o(hs), .vs_o(vs), .dbg(bt_dbg), .dbg_sig(bt_sig)
  );
  assign dbg = {bt_sig, bt_dbg, 8'd0, n_ufr};
  wire blank_s;
  hx_sync u_s_blank (.clk(clk_pix), .d(blank), .q(blank_s));
  assign {r, g, b} = blank_s ? 24'd0 : {bt_r, bt_g, bt_b};

  always_ff @(posedge clk_pix) ce_pix <= s_ce;

  // Direct framebuffer description (framework MISTER_FB, 8 bpp palette).
  always_ff @(posedge clk) begin
    fb_en       <= vvalid;
    fb_format   <= 5'b00011;
    fb_width    <= {1'b0, hsetup[8:0], 2'b00};
    fb_height   <= {1'b0, vsetup[10:0]};
    fb_base     <= FB_DDR_BASE + {11'd0, vbase, 12'd0};
    fb_stride   <= {3'd0, hsetup[8:0], 2'b00};
    fb_pal_wr   <= pal_we;
    fb_pal_addr <= pal_wa;
    fb_pal_dout <= pal_wd;
  end

endmodule

`default_nettype wire
