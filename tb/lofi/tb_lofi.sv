// LoFi bench top: lofi_slot with its SRAM in block RAM.
`default_nettype none

module tb_lofi #(
  parameter int CLK_HZ = 4000000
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
  output logic signed [15:0] audio_r,
  output logic        m_req,
  output logic        m_ack
);

  wire        m_we;
  wire [14:0] m_addr;
  wire [23:0] m_wdata, m_rdata;

  lofi_slot #(.CLK_HZ(CLK_HZ)) u_slot (
    .clk, .rst_n, .req, .we, .addr, .be, .wdata, .take, .ack, .rdata, .irq,
    .m_req, .m_we, .m_addr, .m_wdata, .m_ack, .m_rdata, .audio_l, .audio_r
  );

  lofi_sram_bram u_sram (
    .clk, .rst_n, .req(m_req), .we(m_we), .addr(m_addr), .wdata(m_wdata), .ack(m_ack), .rdata(m_rdata)
  );

endmodule

`default_nettype wire
