// The scan-out pixel clock: vxt_pixclk (a fractional PLL from the 50 MHz
// reference, reprogrammed through pll_cfg_hdmi) with the DECstation's rates.
//   sel 0  69.1968 MHz  the CX's and the 3100's 1280 x 901 at 60 Hz (power-up)
//   sel 1 130.808  MHz  the HX's 1704 x 1064 at 72 Hz
//   sel 2  88.009  MHz  the scaler raster (1376 x 1066 at 60 Hz)
// f = 50 MHz * (M + K / 2^32) / C. sel may come from any clock domain and
// must hold for a few microseconds; locked drops while the PLL relocks.
`default_nettype none

module dec_pixclk (
  input  wire       clk_50,
  input  wire [1:0] sel,
  output wire       clk_pix,
  output wire       locked
);

  vxt_pixclk #(
    .MC0({8'd11, 8'd8}), .K0(32'd307038622),
    .MC1({8'd10, 8'd4}), .K1(32'd1995613604),
    .MC2({8'd10, 8'd6}), .K2(32'd2409799635),
    .MC3({8'd10, 8'd6}), .K3(32'd2409799635),
    .M0I(11), .C0I(8),
    .F0("69.196800 MHz"), .VCO0("553.574400 MHz"), .K0S("307038622")
  ) pixclk (
    .clk_50, .sel, .clk_pix, .locked
  );

endmodule

`default_nettype wire
