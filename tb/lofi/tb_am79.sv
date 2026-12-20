// Codec bench top: am79c30a with the card's 48 kHz tick.
`default_nettype none

module tb_am79 #(
  parameter int CLK_HZ = 26666667
) (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               rst,
  input  logic               sel,
  input  logic               we,
  input  logic [2:0]         a,
  input  logic [7:0]         d,
  output logic [7:0]         rd,
  output logic               busy,
  output logic               tick48,
  output logic               frame,
  output logic               ev,
  output logic               irq,
  output logic signed [15:0] audio,
  output logic signed [15:0] s8,        // the audio processor's output
  output logic               rest       // its program is done
);

  logic [2:0] ph;
  wire        first = ph == 3'd5;
  lofi_nco #(.CLK_HZ(CLK_HZ), .RATE(48000)) u_nco (.clk, .rst_n, .tick(tick48));
  always_ff @(posedge clk) begin
    if (!rst_n) ph <= 3'd0;
    else if (tick48) ph <= first ? 3'd0 : ph + 3'd1;
  end
  assign frame = tick48 && first;

  am79c30a u_dut (.clk, .rst, .sel, .we, .a, .d, .rd, .busy, .tick48, .first, .ev, .irq, .audio);
  assign s8   = u_dut.s8;
  assign rest = u_dut.u_map.op == 4'd0 && u_dut.u_map.f[4:0] == 5'd0 && !u_dut.fr;

endmodule

`default_nettype wire
