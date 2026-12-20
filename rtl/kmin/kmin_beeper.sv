// LK201/LK401 beeper: a 2 kHz square wave (the keyboard's 555) while the
// beeper code is 0-7, silent at F. Level 0 is loudest; each level is about
// 3 dB below the one before. The OSD volume sets level 0: Normal -9 dBFS
// (level 7 -30), Low -18 dBFS, High -3 dBFS, or Off. A one-pole low-pass
// (about 7.8 kHz at 100 MHz) rounds the edges.
`default_nettype none

module kmin_beeper #(
  parameter int CLK_HZ = 100000000
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic [3:0]  beep,         // LK201 code: 0-7 level, bit 3 set silent
  input  logic [1:0]  vol,          // Normal, Low, Off, High
  output logic [15:0] audio
);

  localparam int HALF = CLK_HZ / 4000;
  localparam int LP   = 11;         // low-pass: y += (x - y) / 2^LP a clock

  // 3 dB steps from -3 dBFS
  function automatic logic [14:0] amp_of(input logic [3:0] n);
    unique case (n)
      4'd0:    return 15'd23170;
      4'd1:    return 15'd16403;
      4'd2:    return 15'd11613;
      4'd3:    return 15'd8221;
      4'd4:    return 15'd5820;
      4'd5:    return 15'd4120;
      4'd6:    return 15'd2917;
      4'd7:    return 15'd2065;
      4'd8:    return 15'd1462;
      4'd9:    return 15'd1035;
      4'd10:   return 15'd733;
      4'd11:   return 15'd519;
      default: return 15'd367;
    endcase
  endfunction

  // Justification: (reg-a) tone divider and phase, the square wave's
  // level, the low-pass state.
  logic [15:0]           cnt;
  logic                  tone;
  logic [14:0]           amp;
  logic signed [15:0]    x;
  logic signed [LP+15:0] acc;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cnt <= '0; tone <= 1'b0; amp <= '0; x <= '0; acc <= '0;
    end else begin
      if (cnt == 16'(HALF - 1)) begin
        cnt <= '0;
        tone <= !tone;
      end else cnt <= cnt + 16'd1;
      amp <= amp_of({1'b0, beep[2:0]} + (vol == 2'd3 ? 4'd0 : vol == 2'd1 ? 4'd5 : 4'd2));
      x   <= beep[3] || vol == 2'd2 ? 16'sd0 : tone ? $signed({1'b0, amp}) : -$signed({1'b0, amp});
      acc <= acc + (LP+16)'(x) - (acc >>> LP);
    end
  end
  assign audio = acc[LP+15:LP];

endmodule

`default_nettype wire
