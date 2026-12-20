// Am79C30A codec (DSC), host side of the LoFi: the MPI's indirect
// registers and the frame interrupt; Bb carries one mu-law byte per frame.
//
// Direct registers (rsel): 0 write CR, read IR; 1 DR; the rest read 0 and
// ignore writes. Writing CR selects an indirect register (the same code
// for reads and writes); each DR read or write then moves through its
// bytes, and accesses past the last byte do nothing (reads give 0).
// Stored (byte offset in rf):
//   21 INIT 0; 41-44 MCR1-4 1-4, 45 all four; 61 X 5-20, 62 R 21-36,
//   63 GX 37, 64 GR 39, 65 GER 41, 66 STG 43, 67 FTGR 45, 68 ATGR 47
//   (two bytes each), 69 MMR1 49, 6A MMR2 50, 6B X..MMR2 5-50, 6C MMR3 51,
//   6D STRA 52, 6E STRF 53; C0 PPCR1 54. Other codes select nothing.
// ea low holds the codec in reset (registers 0, Bb silent).
//
// Frame: on tick, with INIT active (power mode 1 or 2), its interrupt
// enabled (INIT bit 2 low) and MCR4 bit 3 set, frame is high for the
// clock; the DSP takes it (ed high) or IR bit 4 is set until the host
// reads IR. sel is a one-clock access; rd is valid in that clock.
`default_nettype none

module lofi_dsc (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        ea,
  input  logic        ed,

  input  logic        sel,
  input  logic        we,
  input  logic [2:0]  rsel,
  input  logic [7:0]  wd,
  output logic [7:0]  rd,

  input  logic        tick,
  output logic        frame,
  output logic        pend,
  input  logic        bb_we,
  input  logic [7:0]  bb_wd,
  output logic [7:0]  bb,
  output logic        active,
  output logic [15:0] gr,           // {second byte, first byte}
  output logic [15:0] ger,
  output logic [7:0]  mmr1,
  output logic [7:0]  mmr3
);

  localparam int NB = 55;

  function automatic logic [11:0] cmap(input logic [7:0] c);   // {start, length}
    unique case (c)
      8'h21: cmap = {6'd0,  6'd1};
      8'h41: cmap = {6'd1,  6'd1};
      8'h42: cmap = {6'd2,  6'd1};
      8'h43: cmap = {6'd3,  6'd1};
      8'h44: cmap = {6'd4,  6'd1};
      8'h45: cmap = {6'd1,  6'd4};
      8'h61: cmap = {6'd5,  6'd16};
      8'h62: cmap = {6'd21, 6'd16};
      8'h63: cmap = {6'd37, 6'd2};
      8'h64: cmap = {6'd39, 6'd2};
      8'h65: cmap = {6'd41, 6'd2};
      8'h66: cmap = {6'd43, 6'd2};
      8'h67: cmap = {6'd45, 6'd2};
      8'h68: cmap = {6'd47, 6'd2};
      8'h69: cmap = {6'd49, 6'd1};
      8'h6A: cmap = {6'd50, 6'd1};
      8'h6B: cmap = {6'd5,  6'd46};
      8'h6C: cmap = {6'd51, 6'd1};
      8'h6D: cmap = {6'd52, 6'd1};
      8'h6E: cmap = {6'd53, 6'd1};
      8'hC0: cmap = {6'd54, 6'd1};
      default: cmap = 12'd0;
    endcase
  endfunction

  // Justification: (reg-a) the indirect registers, the DR pointer and the
  // bytes left, the frame interrupt and the last Bb byte.
  (* ramstyle = "logic" *) logic [7:0] rf [NB];
  logic [5:0] ptr, cnt;

  wire run = rst_n && ea;
  wire cr_w = sel && we && rsel == 3'd0;
  wire dr_a = sel && rsel == 3'd1 && cnt != 6'd0;
  wire ir_r = sel && !we && rsel == 3'd0;
  wire [11:0] cm = cmap(wd);

  always_ff @(posedge clk) begin
    if (!run) begin
      for (int i = 0; i < NB; i++) rf[i] <= 8'h00;
      ptr <= 6'd0;
      cnt <= 6'd0;
    end else if (cr_w) begin
      ptr <= cm[11:6];
      cnt <= cm[5:0];
    end else if (dr_a) begin
      if (we) rf[ptr] <= wd;
      ptr <= ptr + 6'd1;
      cnt <= cnt - 6'd1;
    end
  end

  always_comb begin
    rd = 8'h00;
    if (rsel == 3'd0) rd = {3'b000, pend, 4'b0000};
    else if (rsel == 3'd1 && cnt != 6'd0) rd = rf[ptr];
  end

  assign active = run && (rf[0][1:0] == 2'd1 || rf[0][1:0] == 2'd2);
  assign frame  = tick && active && !rf[0][2] && rf[4][3];
  assign gr     = {rf[40], rf[39]};
  assign ger    = {rf[42], rf[41]};
  assign mmr1   = rf[49];
  assign mmr3   = rf[51];

  always_ff @(posedge clk) begin
    if (!run) pend <= 1'b0;
    else if (frame && !ed) pend <= 1'b1;
    else if (ir_r) pend <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (!run) bb <= 8'hFF;
    else if (bb_we) bb <= bb_wd;
  end

endmodule

`default_nettype wire
