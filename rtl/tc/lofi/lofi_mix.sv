// The LoFi's audio output: hifi left/right plus codec 0's Bb byte (G.711
// mu-law, through GR and GER as MMR1 enables them, MMR3 mute) on both
// channels while codec 0 is active; clamped.
`default_nettype none

module lofi_mix (
  input  logic        clk,
  input  logic        act0,
  input  logic [7:0]  bb0,
  input  logic [7:0]  mmr1_0,
  input  logic [7:0]  mmr3_0,
  input  logic [15:0] gr0,
  input  logic [15:0] ger0,
  input  logic signed [15:0] hl,
  input  logic signed [15:0] hr,
  output logic signed [15:0] audio_l,
  output logic signed [15:0] audio_r
);

  // G.711 mu-law to 16 bits (+-32124), in two steps: the biased magnitude
  // (bit 16 the sign), then the sign.
  function automatic logic [16:0] ulaw_m(input logic [7:0] b);
    logic [7:0]  u;
    logic [15:0] t;
    u = ~b;
    t = {8'd0, 1'b1, u[3:0], 3'b100} << u[6:4];
    ulaw_m = {u[7], t};
  endfunction

  // GR (receive gain) codes AudioFile writes, 0 to -12 dB and mute, as
  // Q15; other codes pass at 0 dB.
  function automatic logic [15:0] grg(input logic [15:0] g);
    unique case (g)
      16'h9008: grg = 16'd10;      // -70 dB
      16'h91F9: grg = 16'd8231;    // -12
      16'h91C5: grg = 16'd8719;
      16'h91B6: grg = 16'd9235;    // -11
      16'h9212: grg = 16'd9783;
      16'h91A4: grg = 16'd10362;   // -10
      16'h9222: grg = 16'd10976;
      16'h9232: grg = 16'd11627;   // -9
      16'h92FB: grg = 16'd12315;
      16'h92AA: grg = 16'd13045;   // -8
      16'h9327: grg = 16'd13818;
      16'h93B3: grg = 16'd14637;   // -7
      16'h94B3: grg = 16'd15504;
      16'h9F91: grg = 16'd16423;   // -6
      16'h9CEA: grg = 16'd17396;
      16'h9BF9: grg = 16'd18427;   // -5
      16'h9AAC: grg = 16'd19519;
      16'h9A4A: grg = 16'd20675;   // -4
      16'hA222: grg = 16'd21900;
      16'hA2A2: grg = 16'd23198;   // -3
      16'hA68D: grg = 16'd24573;
      16'hAAA3: grg = 16'd26029;   // -2
      16'hB242: grg = 16'd27571;
      16'hBB52: grg = 16'd29205;   // -1
      16'hCBB2: grg = 16'd30935;
      default:  grg = 16'd32768;   // 0 dB (08 08) and unknown codes
    endcase
  endfunction

  // GER (output gain) codes AudioFile writes, -10 to +18 dB and mute, as
  // Q12; other codes pass at 0 dB.
  function automatic logic [15:0] gerg(input logic [15:0] g);
    unique case (g)
      16'h0008: gerg = 16'd1;  // -70.0
      16'hAAAA: gerg = 16'd1295;  // -10.0
      16'h9BBB: gerg = 16'd1372;  // -9.5
      16'h79AC: gerg = 16'd1453;  // -9.0
      16'h099A: gerg = 16'd1539;  // -8.5
      16'h4199: gerg = 16'd1631;  // -8.0
      16'h3199: gerg = 16'd1727;  // -7.5
      16'h9CDE: gerg = 16'd1830;  // -7.0
      16'h9DEF: gerg = 16'd1938;  // -6.5
      16'h749C: gerg = 16'd2053;  // -6.0
      16'h549D: gerg = 16'd2175;  // -5.5
      16'h6AAE: gerg = 16'd2303;  // -5.0
      16'hABCD: gerg = 16'd2440;  // -4.5
      16'hABDF: gerg = 16'd2584;  // -4.0
      16'h7429: gerg = 16'd2738;  // -3.5
      16'h64AB: gerg = 16'd2900;  // -3.0
      16'h6AFF: gerg = 16'd3072;  // -2.5
      16'h2ABD: gerg = 16'd3254;  // -2.0
      16'hBEEF: gerg = 16'd3446;  // -1.5
      16'h5CCE: gerg = 16'd3651;  // -1.0
      16'h75CD: gerg = 16'd3867;  // -.5
      16'h0099: gerg = 16'd4096;  // 0.0
      16'h554C: gerg = 16'd4339;  // +0.5
      16'h43DD: gerg = 16'd4596;  // +1.0
      16'h33DD: gerg = 16'd4868;  // +1.5
      16'h52EF: gerg = 16'd5157;  // +2.0
      16'h771B: gerg = 16'd5462;  // +2.5
      16'h5542: gerg = 16'd5786;  // +3.0
      16'h41DD: gerg = 16'd6129;  // +3.5
      16'h31DD: gerg = 16'd6492;  // +4.0
      16'h441F: gerg = 16'd6876;  // +4.5
      16'h431F: gerg = 16'd7284;  // +5.0
      16'h331F: gerg = 16'd7715;  // +5.5
      16'h40DD: gerg = 16'd8173;  // +6.0
      16'h11DD: gerg = 16'd8657;  // +6.5
      16'h440F: gerg = 16'd9170;  // +7.0
      16'h411F: gerg = 16'd9713;  // +7.5
      16'h311F: gerg = 16'd10289;  // +8.0
      16'h5520: gerg = 16'd10898;  // +8.5
      16'h10DD: gerg = 16'd11544;  // +9.0
      16'h4211: gerg = 16'd12228;  // +9.5
      16'h410F: gerg = 16'd12953;  // +10.0
      16'h111F: gerg = 16'd13720;  // +10.5
      16'h600B: gerg = 16'd14533;  // +11.0
      16'h00DD: gerg = 16'd15394;  // +11.5
      16'h4210: gerg = 16'd16306;  // +12.0
      16'h400F: gerg = 16'd17273;  // +12.5
      16'h110F: gerg = 16'd18296;  // +13.0
      16'h2210: gerg = 16'd19158;  // +13.4
      16'h7200: gerg = 16'd20529;  // +14.0
      16'h4200: gerg = 16'd21745;  // +14.5
      16'h2110: gerg = 16'd23034;  // +15.0
      16'h100F: gerg = 16'd24398;  // +15.5
      16'h2200: gerg = 16'd25548;  // +15.9
      16'h1110: gerg = 16'd27692;  // +16.6
      16'h000B: gerg = 16'd28666;  // +16.9
      16'h2100: gerg = 16'd30716;  // +17.5
      16'h000F: gerg = 16'd32536;  // +18.0
      default:  gerg = 16'd4096;
    endcase
  endfunction

  function automatic logic signed [15:0] sat16(input logic signed [20:0] s);
    if (s > 21'sd32767) sat16 = 16'sh7FFF;
    else if (s < -21'sd32768) sat16 = 16'sh8000;
    else sat16 = s[15:0];
  endfunction

  // Justification: (reg-b) the expanded byte (two steps) and the gains, each product
  // (one DSP each) and its scaled result, then the clamped sums.
  logic        [16:0] c_m;
  logic signed [15:0] c_lin, c_q, c_out;
  logic        [15:0] c_g, c_e;
  logic signed [32:0] c_p, c_p2;
  always_ff @(posedge clk) begin
    c_m   <= act0 && !mmr3_0[3] ? ulaw_m(bb0) : 17'h00084;
    c_lin <= c_m[16] ? 16'sh0084 - $signed(c_m[15:0]) : $signed(c_m[15:0]) - 16'sh0084;
    c_g   <= mmr1_0[2] ? grg(gr0) : 16'd32768;
    c_e   <= mmr1_0[3] ? gerg(ger0) : 16'd4096;
    c_p   <= c_lin * $signed({1'b0, c_g});    // expect: 1 DSP
    c_q   <= c_p[30:15];
    c_p2  <= c_q * $signed({1'b0, c_e});      // expect: 1 DSP
    c_out <= sat16(c_p2[32:12]);
  end

  always_ff @(posedge clk) begin
    audio_l <= sat16(21'(hl) + 21'(c_out));
    audio_r <= sat16(21'(hr) + 21'(c_out));
  end

  wire unused = ^{mmr1_0[7:4], mmr1_0[1:0], mmr3_0[7:4], mmr3_0[2:0], c_p[32:31], c_p[14:0], c_p2[11:0]};

endmodule

`default_nettype wire
