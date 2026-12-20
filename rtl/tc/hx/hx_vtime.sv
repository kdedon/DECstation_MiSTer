// HX timebases on the 100 MHz clock: the TURBOchannel clock (twice TC_NUM /
// TC_DEN with tc_2x) and the video clock (dot clock / 4) as fractional-rate ticks, the SFB's pacing clock
// (TC_NUM / TC_DEN, or twice it with pace_2x), and the video timing of
// the SFB at its real rate, which gives the vertical retrace interrupt
// (72 Hz at 1280x1024 with the 130.808 MHz oscillator) whatever the
// scan-out does.
//
// HSETUP (units of 4 pixels): [8:0] active, then [13:9], sync [20:14],
// [27:21]. VSETUP (lines): [10:0] active, then [15:11], sync [21:16],
// [27:22]. The DEC 3000 SPM calls [13:9] and [15:11] the back porch; the
// HX ROM's tables put the short porch (32 pixels, 3 lines) there, so they
// come first after the active area here. Only the totals and the end of
// the active lines matter: vblank pulses when the last active line ends.
// The counters stop while VIDEO_VALID is clear.
`default_nettype none

module hx_vtime #(
  parameter int TC_NUM  = 25,      // 12.5 MHz TURBOchannel (3MIN) at 100 MHz
  parameter int TC_DEN  = 200,
  parameter int VID_NUM = 16351,   // 130.808 MHz / 4 at 100 MHz
  parameter int VID_DEN = 50000,
  parameter int VID_NUM_CX = 8650  // 69.197 MHz / 4 (the CX) at 100 MHz
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic [27:0] hsetup,
  input  logic [27:0] vsetup,
  input  logic        vvalid,
  input  logic        tc_2x,        // a 25 MHz TURBOchannel (quasi-static)
  input  logic        pace_2x,
  input  logic        cx,           // the CX's video clock (quasi-static)
  output logic        tc_tick,
  output logic        pace_tick,
  output logic        vid_tick,
  output logic        vblank
);

  localparam int TW = $clog2(TC_DEN + TC_NUM + 1);
  localparam int VW = $clog2(VID_DEN + VID_NUM + 1);

  // Justification: (reg-a) phase accumulators and the raster position.
  logic [TW-1:0] tc_acc, p2_acc;
  logic [VW-1:0] vid_acc;
  logic [10:0]   h;
  logic [11:0]   v;

  wire [TW-1:0] tc_nx  = tc_acc + TW'(TC_NUM);
  wire [TW-1:0] p2_nx  = p2_acc + TW'(2 * TC_NUM);
  wire [VW-1:0] vid_nx = vid_acc + (cx ? VW'(VID_NUM_CX) : VW'(VID_NUM));

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tc_acc <= '0; tc_tick <= 1'b0;
      p2_acc <= '0; pace_tick <= 1'b0;
      vid_acc <= '0; vid_tick <= 1'b0;
    end else begin
      tc_tick <= tc_2x ? p2_nx >= TW'(TC_DEN) : tc_nx >= TW'(TC_DEN);
      tc_acc <= tc_nx >= TW'(TC_DEN) ? tc_nx - TW'(TC_DEN) : tc_nx;
      pace_tick <= pace_2x ? p2_nx >= TW'(TC_DEN) : tc_nx >= TW'(TC_DEN);
      p2_acc <= p2_nx >= TW'(TC_DEN) ? p2_nx - TW'(TC_DEN) : p2_nx;
      vid_tick <= vid_nx >= VW'(VID_DEN);
      vid_acc <= vid_nx >= VW'(VID_DEN) ? vid_nx - VW'(VID_DEN) : vid_nx;
    end
  end

  // The totals are registers: setup values, so their age does not matter.
  // Justification: (reg-b) the line and frame totals and the active lines.
  logic [10:0] htot, vact;
  logic [11:0] vtot;
  always_ff @(posedge clk) begin
    vact <= vsetup[10:0];
    htot <= 11'(hsetup[8:0]) + 11'(hsetup[13:9]) + 11'(hsetup[20:14]) + 11'(hsetup[27:21]);
    vtot <= 12'(vsetup[10:0]) + 12'(vsetup[15:11]) + 12'(vsetup[21:16]) + 12'(vsetup[27:22]);
  end
  wire        hend = h + 11'd1 >= htot;
  wire        vend = v + 12'd1 >= vtot;

  always_ff @(posedge clk) begin
    if (!rst_n || !vvalid) begin
      h <= '0; v <= '0; vblank <= 1'b0;
    end else begin
      vblank <= vid_tick && hend && v + 12'd1 == 12'(vact);
      if (vid_tick) begin
        h <= hend ? 11'd0 : h + 11'd1;
        if (hend) v <= vend ? 12'd0 : v + 12'd1;
      end
    end
  end

endmodule

`default_nettype wire
