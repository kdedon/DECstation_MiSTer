// A level into the clk domain: two flops, nothing between them. d must
// come from a register of the other domain.
`default_nettype none

module lofi_sync (
  input  logic clk,
  input  logic d,
  output logic q
);
  // Justification: (reg-c) the synchronizer.
  (* useioff = 0 *) (* preserve *)
  (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
  logic [1:0] s = 2'b00;
  always_ff @(posedge clk) s <= {s[0], d};
  assign q = s[1];
endmodule

`default_nettype wire
