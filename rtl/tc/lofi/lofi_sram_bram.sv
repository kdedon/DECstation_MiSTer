// The LoFi's shared SRAM (32K x 24) in block RAM: 96 M10K.
//
// Port: req with we, addr and wdata held until the clock with ack; ack is
// one clock, with rdata for reads. A write lands at the clock req is first
// seen. Contents start at 0.
`default_nettype none

module lofi_sram_bram (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        req,
  input  logic        we,
  input  logic [14:0] addr,
  input  logic [23:0] wdata,
  output logic        ack,
  output logic [23:0] rdata
);

  // Justification: (reg-a) the RAM, its registered read and the ack.
  (* ramstyle = "M10K" *) logic [23:0] mem [32768];
  initial for (int i = 0; i < 32768; i++) mem[i] = 24'h000000;

  wire go = req && !ack;
  always_ff @(posedge clk) begin
    if (go && we) mem[addr] <= wdata;
    rdata <= mem[addr];
  end
  always_ff @(posedge clk) begin
    if (!rst_n) ack <= 1'b0;
    else ack <= go;
  end

endmodule

`default_nettype wire
