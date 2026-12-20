// LoFi bench top for the card behind its clock crossing: lofi_card, the
// slot side on clk (100 MHz), the card on clk_card.
`default_nettype none

module tb_lofi_card #(
  parameter int CARD_HZ = 26666667
) (
  input  logic        clk,
  input  logic        clk_card,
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
  input  logic        ld_load,
  input  logic        ld_wr,
  input  logic [10:0] ld_addr,
  input  logic [7:0]  ld_data,
  output logic signed [15:0] audio_l,
  output logic signed [15:0] audio_r
);

  lofi_card #(.CARD_HZ(CARD_HZ)) u_card (
    .clk, .clk_card, .rst_n, .fitted(1'b1), .clr(1'b0),
    .req, .we, .addr, .be, .wdata, .take, .ack, .rdata, .irq,
    .ld_load, .ld_wr, .ld_addr, .ld_data, .audio_l, .audio_r
  );

endmodule

`default_nettype wire
