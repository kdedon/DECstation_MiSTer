// Ticks at RATE per second of a CLK_HZ clock.
`default_nettype none

module lofi_nco #(
  parameter int CLK_HZ = 100000000,
  parameter int RATE   = 44100
) (
  input  logic clk,
  input  logic rst_n,
  output logic tick
);
  localparam int W = $clog2(CLK_HZ) + 1;
  // Justification: (reg-a) the phase and the tick.
  logic [W-1:0] acc;
  wire  [W-1:0] nx = acc + W'(RATE);
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      acc <= '0;
      tick <= 1'b0;
    end else begin
      tick <= nx >= W'(CLK_HZ);
      acc <= nx >= W'(CLK_HZ) ? nx - W'(CLK_HZ) : nx;
    end
  end
endmodule

`default_nettype wire
