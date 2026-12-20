// The HX's memory port onto the framework's DDR3 port (DDRAM_*), with the
// option ROM loader beside it. One clock (DDRAM_CLK = clk).
//
// The HX area is BASE (64-bit word address) up: VRAM words 0-0x7FFFF, the
// ROM image from ROM_WBASE, byte i of the file at byte lane i & 7 of word
// ROM_WBASE + i / 8. The loader gathers the bytes of one word (ld_* from
// ioctl, one byte per ld_wr) and writes it with one single-beat command;
// ld_wait is high while a word waits. A partial last word is written when
// ld_load falls.
//
// The loader takes the port only between the HX's commands: when the HX
// asserts neither RD nor WE and no write burst of its has beats left. While
// the loader owns the port the HX sees BUSY and holds its command; read
// beats still in flight pass to it (commands complete in order).
`default_nettype none

module hx_ddr #(
  parameter logic [28:0] BASE      = 29'h0600_0000,   // byte 0x30000000
  parameter logic [19:0] ROM_WBASE = 20'h80000
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        ld_load,
  input  logic        ld_wr,
  input  logic [17:0] ld_addr,      // the HX ROM at 0, the CX ROM at 128 KB
  input  logic [7:0]  ld_data,
  output logic        ld_wait,

  input  logic [19:0] s_addr,
  input  logic [7:0]  s_burst,
  input  logic        s_rd,
  input  logic        s_we,
  input  logic [63:0] s_din,
  input  logic [7:0]  s_be,
  output logic        s_busy,
  output logic [63:0] s_dout,
  output logic        s_dout_ready,

  input  logic        ddr_busy,
  output logic [7:0]  ddr_burstcnt,
  output logic [28:0] ddr_addr,
  input  logic [63:0] ddr_dout,
  input  logic        ddr_dout_ready,
  output logic        ddr_rd,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be,
  output logic        ddr_we
);

  // Justification: (reg-a) the word being gathered, its lanes and address,
  // the word waiting for the port, the load level for its falling edge, the
  // HX write beats left, and the port owner.
  logic [63:0] w_data;
  logic [7:0]  w_be;
  logic [14:0] w_addr;
  logic        pend, load_q, own;
  logic [7:0]  wleft;

  always_ff @(posedge clk) begin
    if (!rst_n) load_q <= 1'b0;
    else        load_q <= ld_load;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pend <= 1'b0;
      w_be <= 8'd0;
    end else if (own && !ddr_busy) begin
      pend <= 1'b0;
      w_be <= 8'd0;
    end else if (!pend) begin
      if (ld_load && ld_wr) begin
        w_be[ld_addr[2:0]] <= 1'b1;
        if (ld_addr[2:0] == 3'd7) pend <= 1'b1;
      end else if (load_q && !ld_load && w_be != 8'd0) begin
        pend <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!pend && ld_load && ld_wr) begin
      w_data[8 * ld_addr[2:0] +: 8] <= ld_data;
      w_addr <= ld_addr[17:3];
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n)                          wleft <= 8'd0;
    else if (!own && s_we && !ddr_busy)  wleft <= wleft != 8'd0 ? wleft - 8'd1 : s_burst - 8'd1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n)                                               own <= 1'b0;
    else if (own)                                             own <= ddr_busy;
    else if (pend && !s_rd && !s_we && wleft == 8'd0)         own <= 1'b1;
  end

  assign ld_wait      = pend;
  logic [19:0] a20;
  assign a20          = own ? ROM_WBASE + 20'(w_addr) : s_addr;
  assign ddr_addr     = BASE | {9'd0, a20};
  assign ddr_burstcnt = own ? 8'd1 : s_burst;
  assign ddr_rd       = !own && s_rd;
  assign ddr_we       = own || s_we;
  assign ddr_din      = own ? w_data : s_din;
  assign ddr_be       = own ? w_be : s_be;
  assign s_busy       = own || ddr_busy;
  assign s_dout       = ddr_dout;
  assign s_dout_ready = ddr_dout_ready;

endmodule

`default_nettype wire
