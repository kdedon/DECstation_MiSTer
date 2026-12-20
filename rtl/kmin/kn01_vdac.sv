// DECstation 3100 video DAC (Bt478) host registers: the boot ROM's
// power-up test writes and reads back its colour and overlay maps.
// Registers one per word, data in bits 7:0, addr = word offset:
//   0 address (write mode), 3 address (read mode), 4 overlay write
//     address, 7 overlay read address: all one address register; writing
//     it, or reading it, starts at red
//   1 colour map, 256 x RGB: red, green, blue, then the next entry
//     (MAME's order: writing the address does not preload a read)
//   2 pixel read mask
//   5 overlay map, 16 x RGB, at address[3:0]
//   6 reads 0
// An access takes two clocks (rdy on the second): the map is a registered
// read. The address and component step on the second clock.
// For the picture, an entry written whole (red and green held, the write
// of blue completes it, as in the Bt478) comes out on pal_we (colour map)
// or ovl_we (overlay) with its index and {red, green, blue}, a clock after
// the blue write; mask is the read mask.
`default_nettype none

module kn01_vdac (
  input  logic       clk,
  input  logic       rst_n,
  input  logic       sel,        // held until rdy
  input  logic       we,
  input  logic [2:0] addr,
  input  logic [7:0] wd,
  output logic [7:0] rd,
  output logic       rdy,
  output logic        pal_we,
  output logic        ovl_we,
  output logic [7:0]  pal_wa,
  output logic [23:0] pal_wd,
  output logic [7:0]  mask
);

  // Justification: (reg-a) the address register, the component (0 red,
  // 1 green, 2 blue) and the read mask.
  logic [7:0] ar;
  logic [1:0] rgb;

  // one byte per component: the colour map at {component, address}
  // (0-767), the overlay map at 768 + {component, address[3:0]}
  logic [9:0] idx;
  assign idx = addr == 3'd5 ? {4'b1100, rgb, ar[3:0]} : {rgb, ar};

  logic map_reg, done;
  assign map_reg = addr == 3'd1 || addr == 3'd5;
  assign done    = sel && rdy;

  // Justification: (reg-d) the access's second clock.
  always_ff @(posedge clk) begin
    if (!rst_n) rdy <= 1'b0;
    else        rdy <= sel && !rdy;
  end

  (* ramstyle = "M10K" *) logic [7:0] map [1024];
  logic [7:0] q;
  always_ff @(posedge clk) begin
    if (done && we && map_reg) map[idx] <= wd;
    q <= map[idx];
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ar   <= 8'd0;
      rgb  <= 2'd0;
      mask <= 8'd0;
    end else if (done) begin
      unique case (addr)
        3'd1, 3'd5: begin
          rgb <= rgb == 2'd2 ? 2'd0 : rgb + 2'd1;
          if (rgb == 2'd2) ar <= ar + 8'd1;
        end
        3'd2: if (we) mask <= wd;
        3'd6: ;
        default: begin
          rgb <= 2'd0;
          if (we) ar <= wd;
        end
      endcase
    end
  end

  // Justification: (reg-a) red and green of the entry being written.
  logic [7:0] sr, sg;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pal_we <= 1'b0;
      ovl_we <= 1'b0;
    end else begin
      pal_we <= done && we && addr == 3'd1 && rgb == 2'd2;
      ovl_we <= done && we && addr == 3'd5 && rgb == 2'd2;
    end
    if (done && we && map_reg) begin
      if (rgb == 2'd0) sr <= wd;
      if (rgb == 2'd1) sg <= wd;
      pal_wa <= ar;
      pal_wd <= {sr, sg, wd};
    end
  end

  always_comb begin
    unique case (addr)
      3'd1, 3'd5: rd = q;
      3'd2:       rd = mask;
      3'd6:       rd = 8'd0;
      default:    rd = ar;
    endcase
  end

endmodule

`default_nettype wire
