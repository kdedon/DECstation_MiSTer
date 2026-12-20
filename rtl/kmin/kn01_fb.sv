// DECstation 3100 (KN01) video: the VFB01 (mono) or VFB02 (colour) frame
// buffer, the colour plane mask, the DC503 programmable cursor chip (PCC)
// and the Bt478 VDAC (kn01_vdac), on the board's slot 0 port (as
// hx_slot's: req held until a clock with ack and take; ack and rdata
// held until that clock). Offsets:
//   0x000000  plane mask, a byte in lane 0 (write only)
//   0x100000  PCC, 16-bit registers one per word (write only, read 0)
//   0x200000  VDAC (kn01_vdac), lane 0
//   0xC00000  VRAM: colour 1 MB (1024 x 1024, 4 pixels a word, byte 0
//             leftmost), mono 256 KB (2048 x 1024, 32 pixels a word, bit 0
//             leftmost), repeating
// fb (quasi-static): 0 none, 1 mono, 2 colour. VRAM and the plane mask go
// to hx_slot in KN01 mode (v_*: its slot port), whose SFB applies the
// plane mask and whose scan-out reads VRAM; mono VRAM is stored with each
// line's displayed 128 bytes packed first, byte {a[7], a[17:8], a[6:0]},
// so the shown lines are one stream for the scan-out. Without a frame
// buffer VRAM reads 0 and writes are dropped (the PROM's probe).
//
// Picture, on clk_pix: the scan-out's pixels (sc_*: the 3100's raster,
// 1024 x 864 in 1280 x 901 at 69.1968 MHz), the read mask and colour map,
// the cursor planes over it through overlay entries 4 (B), 8 (A) and 12
// (both). PCC coordinates are raster positions with the active area at
// (212, 34), the 3100's sync and blanking. A register written while the
// raster passes may show for a pixel or two partly applied. The PCC:
// 16 x 16 two-plane sprite or cross hair, two region detectors (X to 4
// pixels; a maximum equal to the minimum gives one line or 4 pixels, as
// the PROM and the specification's video interrupt set it), the test flip-flop (CRSRTST), VINT on region 2's rising edge
// (cleared by vint_clr), the VDAC comparators sampled from the output
// colour while region 1 is on.
//
// csr: CRSRTST, VINT, MONO, VBGTRG, VRGTRG, VRGTRB for the CSR; without a
// frame buffer MONO and VRGTRB read 1 (MAME's "none" sense).
`default_nettype none

module kn01_fb (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clk_pix,
  input  logic [1:0]  fb,

  input  logic        req,
  input  logic        we,
  input  logic [23:2] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,

  output logic        v_req,
  output logic        v_we,
  output logic [23:2] v_addr,
  output logic [3:0]  v_be,
  output logic [31:0] v_wdata,
  input  logic        v_ack,
  input  logic [31:0] v_rdata,

  // clk_pix
  input  logic        sc_ce,
  input  logic        sc_act,
  input  logic        sc_de,
  input  logic        sc_hs,
  input  logic        sc_vs,
  input  logic [7:0]  sc_pix,
  input  logic [11:0] sc_px,
  input  logic [11:0] sc_py,

  output logic        ce_pix,
  output logic        de,
  output logic        hs,
  output logic        vs,
  output logic [7:0]  r,
  output logic [7:0]  g,
  output logic [7:0]  b,

  // clk
  output logic [5:0]  csr,
  input  logic        vint_clr
);

  wire mono = fb == 2'd1;
  wire none = fb == 2'd0 || fb == 2'd3;

  // ---------------------------------------------------------------- host
  wire is_pm   = addr[23:20] == 4'h0;
  wire is_pcc  = addr[23:20] == 4'h1;
  wire is_vdac = addr[23:20] == 4'h2;
  wire fwd    = !none && (is_pm || !(is_pcc || is_vdac));

  assign v_req   = req && fwd;
  assign v_we    = we;
  assign v_addr  = is_pm ? {4'h3, 18'd0}
                 : mono ? {4'h0, 2'b00, addr[7], addr[17:8], addr[6:2]} : {4'h0, addr[19:2]};
  assign v_be    = is_pm ? 4'hF : be;
  assign v_wdata = is_pm ? {4{wdata[7:0]}} : wdata;

  // Justification: (reg-a) the local access's ack and read data.
  logic        l_ack;
  logic [31:0] l_rd;
  logic        vd_rdy, pal_we, ovl_we;
  logic [7:0]  vd_rd, pal_wa, mask;
  logic [23:0] pal_wd;
  wire         loc = req && !fwd && !l_ack;

  kn01_vdac u_vdac (
    .clk, .rst_n,
    .sel(loc && is_vdac), .we, .addr(addr[4:2]), .wd(wdata[7:0]), .rd(vd_rd), .rdy(vd_rdy),
    .pal_we, .ovl_we, .pal_wa, .pal_wd, .mask
  );

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      l_ack <= 1'b0;
    end else if (l_ack) begin
      if (take) l_ack <= 1'b0;
    end else if (loc && (!is_vdac || vd_rdy)) begin
      l_ack <= 1'b1;
      l_rd  <= is_vdac ? {24'd0, vd_rd} : 32'd0;
    end
  end

  assign ack   = fwd ? v_ack : l_ack;
  assign rdata = fwd ? v_rdata : l_rd;

  // ---------------------------------------------------------------- PCC
  // Justification: (reg-a) the PCC's registers, its sprite address
  // counter, and the sprite arrays.
  logic [15:0] cmdr;
  logic [10:0] xpos, ypos, ymin1, ymax1, ymin2, ymax2;
  logic [10:2] xmin1, xmax1, xmin2, xmax2;      // to 4 pixels
  logic [4:0]  scnt;
  logic [15:0] spr_a [16];
  logic [15:0] spr_b [16];
  wire         pw  = loc && is_pcc && we && be[1:0] != 2'b00;
  wire [10:0]  pwd = wdata[10:0];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cmdr <= '0;
      scnt <= '0;
    end else if (pw) begin
      unique case (addr[5:2])
        4'd0: begin
          cmdr <= wdata[15:0];
          if (cmdr[12] && !wdata[12]) scnt <= '0;
        end
        4'd15: if (cmdr[12]) scnt <= scnt + 5'd1;
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (pw) begin
      unique case (addr[5:2])
        4'd1:  xpos  <= pwd;
        4'd2:  ypos  <= pwd;
        4'd3:  xmin1 <= pwd[10:2];
        4'd4:  xmax1 <= pwd[10:2];
        4'd5:  ymin1 <= pwd;
        4'd6:  ymax1 <= pwd;
        4'd11: xmin2 <= pwd[10:2];
        4'd12: xmax2 <= pwd[10:2];
        4'd13: ymin2 <= pwd;
        4'd14: ymax2 <= pwd;
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (pw && addr[5:2] == 4'd15 && cmdr[12]) begin
      if (!scnt[4]) spr_a[scnt[3:0]] <= wdata[15:0];
      else          spr_b[scnt[3:0]] <= wdata[15:0];
    end
  end

  // ---------------------------------------------------------------- picture
  // On clk_pix. The PCC's registers, the cursor's overlay entries, the
  // read mask, mono and none cross as one word (in use as soon as it arrives);
  // the colour map and sprite arrays are dual-clock RAMs.
  localparam int PW = 16 + 6 * 11 + 4 * 9 + 3 * 24 + 8 + 2;
  // Justification: (reg-a) overlay entries 4, 8 and 12 (the cursor's).
  logic [23:0] ov4, ov8, ov12;
  always_ff @(posedge clk) begin
    if (ovl_we && pal_wa[3:0] == 4'd4)  ov4  <= pal_wd;
    if (ovl_we && pal_wa[3:0] == 4'd8)  ov8  <= pal_wd;
    if (ovl_we && pal_wa[3:0] == 4'd12) ov12 <= pal_wd;
  end
  wire [PW-1:0] pr_d = {cmdr, xpos, ypos, ymin1, ymax1, ymin2, ymax2, xmin1, xmax1, xmin2, xmax2,
                        ov4, ov8, ov12, mask, mono, none};
  wire [PW-1:0] pr;
  wire          pr_new;
  hx_xword #(.W(PW)) u_xpr (
    .clk_s(clk), .rst_n, .d(pr_d), .send(1'b0), .clk_d(clk_pix), .q(pr), .new_q(pr_new)
  );
  wire [15:0] p_cmdr;
  wire [10:0] p_xpos, p_ypos, p_ymin1, p_ymax1, p_ymin2, p_ymax2;
  wire [10:2] p_xmin1, p_xmax1, p_xmin2, p_xmax2;
  wire [23:0] p_ov4, p_ov8, p_ov12;
  wire [7:0]  p_mask;
  wire        p_mono, p_none;
  assign {p_cmdr, p_xpos, p_ypos, p_ymin1, p_ymax1, p_ymin2, p_ymax2, p_xmin1, p_xmax1, p_xmin2,
          p_xmax2, p_ov4, p_ov8, p_ov12, p_mask, p_mono, p_none} = pr;

  // Reset: rst_n (a register) through two clk_pix flops.
  wire p_rst_n;
  hx_sync u_s_rst (.clk(clk_pix), .d(rst_n), .q(p_rst_n));

  // Stage 1: PCC coordinates (the raster is 1280 x 901 with the active
  // area at PCC (212, 34)).
  // Justification: (reg-b) the raster position in PCC coordinates and the
  // pixel, with its sync and enables.
  logic [10:0] x1, y1;
  logic [7:0]  pix1;
  logic        act1, de1, hs1, vs1;
  always_ff @(posedge clk_pix) begin
    if (sc_ce) begin
      x1   <= sc_px < 12'd1068 ? 11'(sc_px + 12'd212) : 11'(sc_px - 12'd1068);
      y1   <= sc_py < 12'd867 ? 11'(sc_py + 12'd34) : 11'(sc_py - 12'd867);
      pix1 <= sc_pix;
      act1 <= sc_act;
      de1  <= sc_de;
      hs1  <= sc_hs;
      vs1  <= sc_vs;
    end
  end

  // Stage 2: comparisons, the sprite rows and the colour map.
  wire [10:0] dx = x1 - p_xpos;
  wire [10:0] dy = y1 - p_ypos;
  // Justification: (reg-b) the comparisons and lookups of stage 1's
  // position, with the pixel's sync and enables.
  logic        in_spr, on_x, on_y, rg1, rg2, act2, de2, hs2, vs2;
  logic [3:0]  dx2;
  logic [15:0] row_a, row_b;
  always_ff @(posedge clk_pix) begin
    if (sc_ce) begin
      in_spr <= dx < 11'd16 && dy < 11'd16;
      dx2    <= dx[3:0];
      on_x   <= dx == 11'd0 || (p_cmdr[7] && dx == 11'd1);
      on_y   <= dy == 11'd0 || (p_cmdr[7] && dy == 11'd1);
      rg1    <= x1[10:2] >= p_xmin1 && (x1[10:2] < p_xmax1 || x1[10:2] == p_xmin1) &&
                y1 >= p_ymin1 && (y1 < p_ymax1 || y1 == p_ymin1);
      rg2    <= x1[10:2] >= p_xmin2 && (x1[10:2] < p_xmax2 || x1[10:2] == p_xmin2) &&
                y1 >= p_ymin2 && (y1 < p_ymax2 || y1 == p_ymin2);
      act2   <= act1;
      de2    <= de1;
      hs2    <= hs1;
      vs2    <= vs1;
    end
  end
  always_ff @(posedge clk_pix) if (sc_ce) row_a <= spr_a[dy[3:0]];
  always_ff @(posedge clk_pix) if (sc_ce) row_b <= spr_b[dy[3:0]];

  // cmap, spr_a and spr_b are dual-clock RAMs: a read that meets a write
  // can give one wrong pixel of the picture (cmap) or one row of a sprite
  // plane (not shown while loading: command bit 12).
  (* ramstyle = "M10K" *) logic [23:0] cmap [256];
  logic [23:0] col2;
  always_ff @(posedge clk) if (pal_we) cmap[pal_wa] <= pal_wd;
  always_ff @(posedge clk_pix) if (sc_ce) col2 <= cmap[pix1 & p_mask];

  // Stage 2b: the RAMs' reads registered (their output registers), the
  // rest of stage 2 delayed with them.
  // Justification: (reg-b) the RAMs' clock-to-out off the paths to stage 3.
  logic        in_spr3, on_x3, on_y3, rg1_3, rg2_3, act3, de3, hs3, vs3;
  logic [3:0]  dx3;
  logic [15:0] row_a3, row_b3;
  logic [23:0] col3;
  always_ff @(posedge clk_pix) begin
    if (sc_ce) begin
      {in_spr3, on_x3, on_y3, rg1_3, rg2_3, act3, de3, hs3, vs3} <=
        {in_spr, on_x, on_y, rg1, rg2, act2, de2, hs2, vs2};
      dx3    <= dx2;
      row_a3 <= row_a;
      row_b3 <= row_b;
      col3   <= col2;
    end
  end

  // the cursor planes and region detector outputs
  wire xh    = (on_x3 || on_y3) && (!p_cmdr[5] || (p_cmdr[6] ? rg1_3 : rg2_3));
  wire pl_a  = p_cmdr[1] || (p_cmdr[0] && (p_cmdr[4] ? xh : in_spr3 && !p_cmdr[12] && row_a3[dx3]));
  wire pl_b  = p_cmdr[3] || (p_cmdr[2] && (p_cmdr[4] ? xh : in_spr3 && !p_cmdr[12] && row_b3[dx3]));
  wire out1  = p_cmdr[9] || (p_cmdr[8] && rg1_3);
  wire out2  = p_cmdr[11] || (p_cmdr[10] && rg2_3);

  // Stage 3: the output.
  // Justification: (reg-b) the output pixel and sync, region 1 and 2 with
  // it; reg-a: the test flip-flop, the comparators, the VINT toggle.
  logic       o1, o2_d, crs_p, vint_t;
  logic [2:0] cmp_p;
  logic [23:0] rgb;
  always_ff @(posedge clk_pix) begin
    if (sc_ce) begin
      unique case ({pl_a, pl_b})
        2'b01:   rgb <= p_ov4;
        2'b10:   rgb <= p_ov8;
        2'b11:   rgb <= p_ov12;
        default: rgb <= col3;
      endcase
      if (p_none || !act3) rgb <= 24'd0;
      de <= de3;
      hs <= hs3;
      vs <= vs3;
      o1 <= out1;
    end
  end
  // a mono monitor is driven by green alone
  assign {r, g, b} = p_mono ? {3{rgb[15:8]}} : rgb;

  always_ff @(posedge clk_pix) begin
    if (!p_rst_n) begin
      ce_pix <= 1'b0;
      o2_d   <= 1'b0;
      vint_t <= 1'b0;
      crs_p  <= 1'b0;
      cmp_p  <= 3'd0;
    end else begin
      ce_pix <= sc_ce;
      if (sc_ce) begin
        o2_d <= out2;
        if (o1) cmp_p <= {rgb[7:0] > rgb[15:8], rgb[23:16] > rgb[15:8], rgb[23:16] > rgb[7:0]};
        if (p_cmdr[15])                         crs_p <= 1'b0;
        else if (pl_a || pl_b || out1 || out2)  crs_p <= 1'b1;
        if (out2 && !o2_d)                      vint_t <= !vint_t;
      end
    end
  end

  // Back on clk: VINT set at each toggle until vint_clr; the test flip-flop
  // and the comparators as levels.
  wire       vint_s, crs;
  wire [2:0] cmp;
  wire       cmp_new;
  hx_sync u_s_vint (.clk, .d(vint_t), .q(vint_s));
  hx_sync u_s_crs  (.clk, .d(crs_p),  .q(crs));
  hx_xword #(.W(3)) u_xcmp (
    .clk_s(clk_pix), .rst_n(p_rst_n), .d(cmp_p), .send(1'b0), .clk_d(clk), .q(cmp), .new_q(cmp_new)
  );
  // Justification: (reg-a) VINT and the toggle last seen.
  logic vint, vint_d;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      vint <= 1'b0; vint_d <= 1'b0;
    end else begin
      vint_d <= vint_s;
      if (vint_s != vint_d) vint <= 1'b1;
      else if (vint_clr)    vint <= 1'b0;
    end
  end

  assign csr = {crs, vint, mono || none, none ? 3'b001 : cmp};

  logic unused;
  assign unused = ^{addr[21:20], wdata[31:16], p_cmdr[14:13], pr_new, cmp_new};

endmodule

`default_nettype wire
