// Text overlay of debug words on the video stream: a page (mode 1 SCSI,
// 2 CPU; 0 off) of 16 rows of 64 cells, 16 x 16 pixels each (an 8 x 8
// font doubled), from pixel (16, 16) of the active picture. A layout ROM
// gives each cell a character or a hex digit of one of the 64 words; both
// ROMs come from scripts/mkoverlay.py.
//
// Everything moves on ce_pix: the picture, de, hs and vs come out LAT
// pixels later whether the overlay is on or not. vs high resets the line
// count. At each vs rise the 64 words are copied, one a clock, into a RAM
// that the page is drawn from, so a frame shows one set. The ROM files are
// read from DBG_HEX_DIR (the project's rtl/fit/ by default).
`default_nettype none
`ifndef DBG_HEX_DIR
`define DBG_HEX_DIR "rtl/fit/"
`endif

module dbg_overlay (
  input  logic        clk,
  input  logic [1:0]  mode,
  input  logic [63:0][31:0] words,

  input  logic        ce_pix,
  input  logic        i_de,
  input  logic        i_hs,
  input  logic        i_vs,
  input  logic [7:0]  i_r,
  input  logic [7:0]  i_g,
  input  logic [7:0]  i_b,
  output logic        o_de,
  output logic        o_hs,
  output logic        o_vs,
  output logic [7:0]  o_r,
  output logic [7:0]  o_g,
  output logic [7:0]  o_b
);

  localparam int LAT  = 6;
  localparam int X0   = 16;
  localparam int Y0   = 16;
  localparam int ROWS = 16;

  // ------------------------------------------------------------ position
  // Justification: (reg-a) pixel and line counts, de a pixel ago.
  logic [11:0] x, y;
  logic        de_d;
  always_ff @(posedge clk) begin
    if (ce_pix) begin
      de_d <= i_de;
      x    <= i_de ? x + 12'd1 : 12'd0;
      if (i_vs)              y <= 12'd0;
      else if (de_d && !i_de) y <= y + 12'd1;
    end
  end

  logic [9:1] xr;
  logic [7:1] yr;
  always_comb begin
    xr = 9'((x - 12'(X0)) >> 1);
    yr = 7'((y - 12'(Y0)) >> 1);
  end

  // ------------------------------------------------------------ word copy
  // Justification: (reg-a) vs a clock ago, the copy's index; (reg-d) the
  // word picked and its index.
  logic        vs_q, cp_on, cp_we;
  logic [5:0]  cp_i, cp_wa;
  logic [31:0] cp_w;
  (* ramstyle = "M10K" *) logic [31:0] wram [64];
  always_ff @(posedge clk) begin
    vs_q  <= i_vs;
    cp_we <= cp_on;
    cp_wa <= cp_i;
    cp_w  <= words[cp_i];
    if (i_vs && !vs_q) begin
      cp_on <= 1'b1;
      cp_i  <= 6'd0;
    end else if (cp_on) begin
      cp_i <= cp_i + 6'd1;
      if (cp_i == 6'd63) cp_on <= 1'b0;
    end
    if (cp_we) wram[cp_wa] <= cp_w;
  end

  // ------------------------------------------------------------ pipeline
  // Justification: (reg-d) stage 1: cell, glyph line and column, in the
  // box; 2: layout entry; 3: the word; 4: the character; 5: glyph row;
  // the glyph column and box flag ride along.
  logic       a1, a2, a3, a4, a5;
  logic [10:0] cell1;
  logic [2:0] gl1, gl2, gl3, gl4;
  logic [2:0] gc1, gc2, gc3, gc4, gc5;
  logic [9:0] lq2;
  logic [31:0] w3;
  logic [2:0] n3;
  logic       fld3;
  logic [5:0] ch3;
  logic [5:0] ch4;
  logic [7:0] fq5;

  (* ramstyle = "M10K" *) logic [9:0] lay [2048];
  (* ramstyle = "M10K" *) logic [7:0] font [512];
  initial $readmemb({`DBG_HEX_DIR, "dbg_layout.mem"}, lay);
  initial $readmemh({`DBG_HEX_DIR, "dbg_font.hex"}, font);

  function automatic logic [5:0] hexch(input logic [3:0] v);
    // glyph index (ASCII - 0x20) of a hex digit
    return v < 4'd10 ? 6'h10 + {2'b00, v} : 6'h21 + {2'b00, v - 4'd10};
  endfunction

  always_ff @(posedge clk) begin
    if (ce_pix) begin
      a1    <= (mode == 2'd1 || mode == 2'd2) && i_de && x >= 12'(X0) && x < 12'(X0 + 1024) &&
               y >= 12'(Y0) && y < 12'(Y0 + 16 * ROWS);
      cell1 <= {mode == 2'd2, yr[7:4], xr[9:4]};
      gl1   <= yr[3:1];
      gc1   <= xr[3:1];

      lq2 <= lay[cell1];
      a2  <= a1;
      gl2 <= gl1;
      gc2 <= gc1;

      w3   <= wram[lq2[8:3]];
      n3   <= lq2[2:0];
      fld3 <= lq2[9];
      ch3  <= lq2[5:0];
      a3   <= a2;
      gl3  <= gl2;
      gc3  <= gc2;

      ch4 <= fld3 ? hexch(w3[4 * n3 +: 4]) : ch3 - 6'h20;
      a4  <= a3;
      gl4 <= gl3;
      gc4 <= gc3;

      fq5 <= font[{ch4, gl4}];
      a5  <= a4;
      gc5 <= gc4;
    end
  end

  // ------------------------------------------------------------ out
  // Justification: (reg-d) the stream's delay to match the pipeline.
  logic [LAT-2:0]       de_p, hs_p, vs_p;
  (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *) logic [LAT-2:0][23:0] rgb_p;
  always_ff @(posedge clk) begin
    if (ce_pix) begin
      de_p  <= {de_p[LAT-3:0], i_de};
      hs_p  <= {hs_p[LAT-3:0], i_hs};
      vs_p  <= {vs_p[LAT-3:0], i_vs};
      rgb_p <= {rgb_p[LAT-3:0], {i_r, i_g, i_b}};
      o_de  <= de_p[LAT-2];
      o_hs  <= hs_p[LAT-2];
      o_vs  <= vs_p[LAT-2];
      if (a5) {o_r, o_g, o_b} <= fq5[3'd7 - gc5] ? 24'hFFFF40 : 24'h000040;
      else    {o_r, o_g, o_b} <= rgb_p[LAT-2];
    end
  end

endmodule
