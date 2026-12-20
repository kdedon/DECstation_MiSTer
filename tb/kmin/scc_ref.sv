// Reference: the SCC bus side as it was before the chip stepped on a clock
// enable (one access per sel clock, rd on that clock); tb_scc compares.
// Z85C30 SCC: the chip's bus side around two Z8030/Z8530 serial channels
// (z8030_scc_channel). One access per sel clock:
//   ch    1 = channel A, 0 = channel B
//   dat   0 = control (the register selected by the pointer), 1 = data
// A control write with the pointer at 0 is WR0: its low bits (plus 8 with
// Point High) select the register for the next control access, which then
// returns the pointer to 0. Data reads pop the receive FIFO (RR8), data
// writes load the transmit buffer (WR8). rd is valid on the sel clock.
// ds_rise is /DS rising after the access; WR2 and WR9 act where they land
// and a WR9 reset holds through four more PCLK rises, applied on the
// clocks marked step (as the chip samples its other inputs).
//
// Read images (WR15 D2 clear): RR4-7 = RR0-3, RR9 = RR13, RR11 = RR15,
// RR14 = RR10. RR2 is the vector, through channel B modified by the highest
// pending interrupt (status in V3:V1, or V6:V4 with Status High); RR3 (the
// pending bits) exists in channel A only. WR2 and WR9 are the chip's;
// WR9 D7:D6 reset B (01), A (10) or the chip (11).
//
// There is no interrupt acknowledge cycle on this board: IEI is high, no
// IUS bit is ever set, and irq is Master Interrupt Enable and any request.
// hw_reset is the /RD and /WR coincidence (held by the board): a hardware
// reset while high.
`default_nettype none

module kmin_scc_ref #(
  parameter bit ASYNC_ONLY = 1'b1
) (
  input  logic       clk,
  input  logic       hw_reset,
  input  logic       pclk_rise,
  input  logic       ds_rise,
  input  logic       step,
  input  logic       sel,
  input  logic       we,
  input  logic       ch,
  input  logic       dat,
  input  logic [7:0] wd,
  output logic [7:0] rd,
  output logic       irq,

  input  logic [1:0] rxd,          // [1] = A, [0] = B, as ch
  input  logic [1:0] cts_n,
  input  logic [1:0] dcd_n,
  input  logic [1:0] rxc_rise,
  input  logic [1:0] rxc_fall,
  output logic [1:0] txd,
  output logic [1:0] rts_n,
  output logic [1:0] dtr_n
);

  // Justification: (reg-a) the register pointer of each channel, the
  // interrupt vector and WR9 D5:D0.
  logic [3:0] ptr [2];
  logic [7:0] vec;
  logic [5:0] wr9;

  // the register this access reaches
  logic [3:0] reg_n;
  assign reg_n = dat ? 4'd8 : ptr[ch];

  logic [3:0] rd_reg;
  always_comb begin
    case (reg_n)
      4'd4, 4'd5, 4'd6, 4'd7: rd_reg = {2'b00, reg_n[1:0]};
      4'd9:    rd_reg = 4'd13;
      4'd11:   rd_reg = 4'd15;
      4'd14:   rd_reg = 4'd10;
      default: rd_reg = reg_n;
    endcase
  end

  logic       wr_a, wr_b, rd_a, rd_b, wr7p;
  assign wr_a     = sel && we && ch && !wr7p;
  assign wr_b     = sel && we && !ch && !wr7p;
  assign rd_a     = sel && !we && ch;
  assign rd_b     = sel && !we && !ch;

  logic [1:0] land;
  logic [3:0] land_reg [2];
  logic [7:0] land_dat [2];
  logic       l2, l9;
  logic [7:0] d2, d9;
  always_comb begin
    l2 = 1'b0; l9 = 1'b0; d2 = 8'h00; d9 = 8'h00;
    if (land[1] && land_reg[1] == 4'd2) begin l2 = 1'b1; d2 = land_dat[1]; end
    if (land[1] && land_reg[1] == 4'd9) begin l9 = 1'b1; d9 = land_dat[1]; end
    if (land[0] && land_reg[0] == 4'd2) begin l2 = 1'b1; d2 = land_dat[0]; end
    if (land[0] && land_reg[0] == 4'd9) begin l9 = 1'b1; d9 = land_dat[0]; end
  end

  logic       hw9;
  logic [1:0] cmd, ch_reset, ch_reset_hw, hold_hw;
  logic [2:0] hold [2];
  assign hw9 = l9 && d9[7:6] == 2'b11;
  assign cmd = {l9 && d9[7], l9 && d9[6]};
  for (genvar i = 0; i < 2; i++) begin : g_rst
    assign ch_reset[i]    = hw_reset || cmd[i] || (step && hold[i] != 3'd0);
    assign ch_reset_hw[i] = hw_reset || hw9 || (step && hold[i] != 3'd0 && hold_hw[i]);
  end

  always_ff @(posedge clk) begin
    if (hw_reset) begin
      ptr[0] <= 4'd0;
      ptr[1] <= 4'd0;
      wr9    <= wr9 & 6'h03;
    end else begin
      if (sel && !dat) ptr[ch] <= (we && ptr[ch] == 4'd0) ? {wd[5:3] == 3'd1, wd[2:0]} : 4'd0;
      if (l2) vec <= d2;
      if (l9) wr9 <= d9[5:0];
    end
    for (int i = 0; i < 2; i++)
      if (hw_reset)          begin hold[i] <= 3'd0; hold_hw[i] <= 1'b0; end
      else if (cmd[i])       begin hold[i] <= 3'd4; hold_hw[i] <= hw9; end
      else if (pclk_rise && hold[i] != 3'd0) hold[i] <= hold[i] - 3'd1;
  end

  // WR7' (Z85C30): with WR15 D0 a WR7 write goes to it; its D6 makes RR4,
  // RR5, RR9, RR11, RR14 read WR4, WR5, WR3, WR10, WR7'.
  logic [1:0] p7;
  logic [7:0] w7p [2], w3 [2], w4 [2], w5 [2], w10 [2];
  assign wr7p = sel && we && !dat && reg_n == 4'd7 && p7[ch];
  always_ff @(posedge clk) begin
    for (int i = 0; i < 2; i++) begin
      if (ch_reset[i]) begin
        p7[i] <= 1'b0; w7p[i] <= 8'h00;
        w3[i] <= w3[i] & 8'hFE; w4[i] <= w4[i] | 8'h04; w5[i] <= w5[i] & 8'h61;
        w10[i] <= ch_reset_hw[i] ? 8'h00 : w10[i] & 8'h60;
      end
      if (sel && we && !dat && ch == 1'(i)) begin
        if (reg_n == 4'd3)  w3[i] <= wd;
        if (reg_n == 4'd4)  w4[i] <= wd;
        if (reg_n == 4'd5)  w5[i] <= wd;
        if (reg_n == 4'd7 && p7[i]) w7p[i] <= wd & 8'h57;
        if (reg_n == 4'd10) w10[i] <= wd;
        if (reg_n == 4'd15) p7[i] <= wd[0];
      end
    end
  end

  logic [7:0] ch_rd [2];
  logic [2:0] ch_rr3 [2];
  logic [3:0] ch_int [2];
  logic [1:0] ch_trxc, ch_trxc_drive, ch_sync_drive, ch_sync_low, ch_spec;
  logic [1:0] ch_req_tx, ch_req_rx, ch_tbe, ch_rx_any;
  logic [2:0] ch_wreq [2];

  z8030_scc_channel_ref #(.ASYNC_ONLY(ASYNC_ONLY)) u_cha (
    .clk, .pclk_rise, .ds_rise, .ds_up(1'b0), .ds_fall(sel),
    .rxd(rxd[1]), .cts_n(cts_n[1]), .dcd_n(dcd_n[1]),
    .trxc_rise(1'b0), .trxc_fall(1'b0), .rxc_rise(rxc_rise[1]), .rxc_fall(rxc_fall[1]),
    .sync_in(1'b1),
    .txd(txd[1]), .trxc_out_level(ch_trxc[1]),
    .wr_en(wr_a), .rd_en(rd_a), .wr_reg(reg_n), .rd_reg(rd_reg), .wr_data(wd),
    .reset_ch(ch_reset[1]), .reset_hw(ch_reset_hw[1]),
    .rd_data(ch_rd[1]), .ip_cond(ch_rr3[1]), .rx_spec(ch_spec[1]),
    .rts_n(rts_n[1]), .dtr_n(dtr_n[1]), .trxc_drive(ch_trxc_drive[1]),
    .sync_drive_o(ch_sync_drive[1]), .sync_low_o(ch_sync_low[1]),
    .wreq_mode(ch_wreq[1]), .req_tx(ch_req_tx[1]), .req_rx(ch_req_rx[1]),
    .tbe(ch_tbe[1]), .rx_any(ch_rx_any[1]),
    .land_en(land[1]), .land_reg(land_reg[1]), .land_dat(land_dat[1])
  );
  assign ch_int[1] = {ch_rr3[1][2], ch_spec[1], ch_rr3[1][1:0]};

  z8030_scc_channel_ref #(.ASYNC_ONLY(ASYNC_ONLY)) u_chb (
    .clk, .pclk_rise, .ds_rise, .ds_up(1'b0), .ds_fall(sel),
    .rxd(rxd[0]), .cts_n(cts_n[0]), .dcd_n(dcd_n[0]),
    .trxc_rise(1'b0), .trxc_fall(1'b0), .rxc_rise(rxc_rise[0]), .rxc_fall(rxc_fall[0]),
    .sync_in(1'b1),
    .txd(txd[0]), .trxc_out_level(ch_trxc[0]),
    .wr_en(wr_b), .rd_en(rd_b), .wr_reg(reg_n), .rd_reg(rd_reg), .wr_data(wd),
    .reset_ch(ch_reset[0]), .reset_hw(ch_reset_hw[0]),
    .rd_data(ch_rd[0]), .ip_cond(ch_rr3[0]), .rx_spec(ch_spec[0]),
    .rts_n(rts_n[0]), .dtr_n(dtr_n[0]), .trxc_drive(ch_trxc_drive[0]),
    .sync_drive_o(ch_sync_drive[0]), .sync_low_o(ch_sync_low[0]),
    .wreq_mode(ch_wreq[0]), .req_tx(ch_req_tx[0]), .req_rx(ch_req_rx[0]),
    .tbe(ch_tbe[0]), .rx_any(ch_rx_any[0]),
    .land_en(land[0]), .land_reg(land_reg[0]), .land_dat(land_dat[0])
  );
  assign ch_int[0] = {ch_rr3[0][2], ch_spec[0], ch_rr3[0][1:0]};

  // Requests by priority, highest first: A Rx, A Tx, A Ext, B Rx, B Tx, B Ext.
  logic [5:0] lvl_req;
  assign lvl_req = {ch_int[1][3], ch_int[1][1], ch_int[1][0],
                    ch_int[0][3], ch_int[0][1], ch_int[0][0]};

  // Vector status: A Rx 11x, A Tx 100, A Ext 101, B Rx 01x, B Tx 000,
  // B Ext 001 (x = special condition), 011 with none pending.
  logic [2:0] src;
  always_comb begin
    if (lvl_req[5])      src = {2'b11, ch_int[1][2]};
    else if (lvl_req[4]) src = 3'b100;
    else if (lvl_req[3]) src = 3'b101;
    else if (lvl_req[2]) src = {2'b01, ch_int[0][2]};
    else if (lvl_req[1]) src = 3'b000;
    else if (lvl_req[0]) src = 3'b001;
    else                 src = 3'b011;
  end

  logic [7:0] rr2b;
  assign rr2b = wr9[4] ? {vec[7], src[0], src[1], src[2], vec[3:0]}
                       : {vec[7:4], src, vec[0]};

  always_comb begin
    case (rd_reg)
      4'd2:    rd = ch ? vec : rr2b;
      4'd3:    rd = ch ? {2'b00, ch_rr3[1], ch_rr3[0]} : 8'h00;
      default: rd = ch_rd[ch];
    endcase
    if (!dat && w7p[ch][6]) begin
      if (reg_n == 4'd4)  rd = w4[ch];
      if (reg_n == 4'd5)  rd = w5[ch];
      if (reg_n == 4'd9)  rd = w3[ch];
      if (reg_n == 4'd11) rd = w10[ch];
      if (reg_n == 4'd14) rd = w7p[ch];
    end
  end

  assign irq = wr9[3] && lvl_req != 6'd0;

  logic unused;
  assign unused = ^{ch_trxc, ch_trxc_drive, ch_sync_drive, ch_sync_low, wr9[5], wr9[2:0],
                    ch_req_tx, ch_req_rx, ch_tbe, ch_rx_any, ch_wreq[0], ch_wreq[1]};

endmodule
