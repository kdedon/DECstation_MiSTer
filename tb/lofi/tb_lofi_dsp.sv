// LoFi bench top for the DSP56001 version: lofi_slot_dsp alone (its SRAM
// is inside the DSP).
`default_nettype none

module tb_lofi_dsp #(
  parameter int CLK_HZ = 27000000
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        req,
  input  logic        we,
  input  logic [23:2] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,
  output logic        irq,
  output logic signed [15:0] audio_l,
  output logic signed [15:0] audio_r
);

  lofi_slot_dsp #(.CLK_HZ(CLK_HZ)) u_slot (
    .clk, .rst_n, .clr(1'b0), .req, .we, .addr, .be, .wdata, .take, .ack, .rdata, .irq, .audio_l, .audio_r
  );

endmodule

`default_nettype wire
