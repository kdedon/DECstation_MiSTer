// A small MLAB with one write port and an asynchronous read. The word
// written reads undefined for one clock after the write. Contents are 0 at
// power-up.
`default_nettype none

module am79_ram #(
  parameter int AW = 5,
  parameter int W  = 20
) (
  input  logic          clk,
  input  logic          we,
  input  logic [AW-1:0] wa,
  input  logic [W-1:0]  wd,
  input  logic [AW-1:0] ra,
  output logic [W-1:0]  q
);

`ifdef VERILATOR
  logic [W-1:0]  mem [2**AW];
  logic          l_we;
  logic [AW-1:0] l_wa;
  initial begin
    l_we = 1'b0;
    l_wa = '0;
    for (int i = 0; i < 2**AW; i++) mem[i] = '0;
  end
  always_ff @(posedge clk) begin
    if (we) mem[wa] <= wd;
    l_we <= we;
    l_wa <= wa;
  end
  assign q = l_we && l_wa == ra ? ~mem[ra] : mem[ra];
`else
  altdpram #(
    .intended_device_family             ("Cyclone V"),
    .lpm_type                           ("altdpram"),
    .ram_block_type                     ("MLAB"),
    .width                              (W),
    .widthad                            (AW),
    .numwords                           (2**AW),
    .width_byteena                      (1),
    .indata_reg                         ("INCLOCK"),
    .indata_aclr                        ("OFF"),
    .wraddress_reg                      ("INCLOCK"),
    .wraddress_aclr                     ("OFF"),
    .wrcontrol_reg                      ("INCLOCK"),
    .wrcontrol_aclr                     ("OFF"),
    .rdaddress_reg                      ("UNREGISTERED"),
    .rdaddress_aclr                     ("OFF"),
    .rdcontrol_reg                      ("UNREGISTERED"),
    .rdcontrol_aclr                     ("OFF"),
    .outdata_reg                        ("UNREGISTERED"),
    .outdata_aclr                       ("OFF"),
    .read_during_write_mode_mixed_ports ("DONT_CARE")
  ) mem (
    .inclock    (clk),
    .inclocken  (1'b1),
    .wren       (we),
    .wraddress  (wa),
    .data       (wd),
    .rdaddress  (ra),
    .q          (q)
  );
`endif

endmodule

`default_nettype wire
