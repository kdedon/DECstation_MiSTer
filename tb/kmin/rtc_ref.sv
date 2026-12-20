// Reference: the RTC with the time update in one clock; tb_rtc compares.
// DS1287 real-time clock and 50 bytes of NVRAM (MC146818 register set),
// one register per access (addr = register 0-63), rd valid on the sel clock.
//
// tick is the 32.768 kHz time base, one clock per period. A 15-bit divider
// counts it while register A selects the time base (DV = 010); DV = 11x
// holds the divider so that the first update comes half a second after it
// is released; other DV values stop it. Once a second (divider wrap) the
// time advances in binary or BCD (B bit 2), 12 or 24 hours (B bit 1), with
// a leap year every fourth year. UIP (A bit 7) is high from 8 periods
// (244 us) before the update until 65 periods (1984 us) after it, when UF
// and AF (alarm, don't-care bytes C0-FF) are set. SET (B bit 7) stops
// updates and clears UIE. PF follows the rate select (A bits 3:0) from the
// same divider: 2^(RS-1) periods, RS 1 and 2 as 8 and 9. Reading C clears
// the flags; irq is IRQF. D reads 0x80 (battery good). reset_n low (the
// chip's /RESET) clears PIE, AIE, UIE, SQWE and the flags.
// Daylight saving (B bit 0) and the square-wave output are not modelled.
//
// rst_n is power-up: A = 0x20, B = 0x06 (binary, 24 hours), the time
// 00:00:00 on day 1 of month 1 of year 72 (DEC's PROM counts years from
// 1972), NVRAM cleared.
`default_nettype none

module kmin_rtc_ref (
  input  logic       clk,
  input  logic       rst_n,
  input  logic       reset_n,
  input  logic       tick,
  input  logic       sel,
  input  logic       we,
  input  logic [5:0] addr,
  input  logic [7:0] wd,
  output logic [7:0] rd,
  output logic       irq
);

  // Justification: (reg-a) time, alarm and NVRAM bytes, registers A-C, the
  // divider and the update phase.
  logic [7:0]  ram [64];
  logic [6:0]  ra;
  logic [7:0]  rb;
  logic [3:0]  rc;               // PF AF UF, IRQF derived: {pf, af, uf} in 2:0 plus unused 3
  logic [14:0] div;
  logic [6:0]  upd;              // periods since the update, 0..65 while it runs
  logic        uip;

  logic run, hold, wrap;
  assign run  = ra[6:4] == 3'b010;
  assign hold = ra[6:5] == 2'b11;
  assign wrap = run && tick && div == 15'h7FFF;

  // ------------------------------------------------------------ time step
  function automatic logic [7:0] to_fmt(input logic [6:0] b, input logic bcd);
    return bcd ? {1'b0, 3'(b / 7'd10), 4'(b % 7'd10)} : {1'b0, b};
  endfunction

  function automatic logic [6:0] to_bin(input logic [7:0] v, input logic bcd);
    return bcd ? 7'(v[7:4]) * 7'd10 + 7'(v[3:0]) : v[6:0];
  endfunction

  function automatic logic [6:0] fmt7(input logic [6:0] b, input logic bcd);
    return bcd ? {3'(b / 7'd10), 4'(b % 7'd10)} : b;
  endfunction

  // next value of a counter from lo to hi; carry when it wraps
  function automatic logic [8:0] step(input logic [7:0] v, input logic [6:0] lo,
                                      input logic [6:0] hi, input logic bcd);
    logic [6:0] b;
    b = to_bin(v, bcd);
    if (b >= hi) return {1'b1, to_fmt(lo, bcd)};
    return {1'b0, to_fmt(b + 7'd1, bcd)};
  endfunction

  logic       bcd, h24;
  logic [6:0] mon_b, yr_b, mdays, hr_b;
  logic [8:0] s_n, m_n, d_n, mo_n, y_n, dw_n;
  logic [7:0] h_n;
  logic       h_c;

  assign bcd   = !rb[2];
  assign h24   = rb[1];
  assign mon_b = to_bin(ram[8], bcd);
  assign yr_b  = to_bin(ram[9], bcd);
  assign hr_b  = to_bin({1'b0, ram[4][6:0]}, bcd);

  always_comb begin
    case (mon_b)
      7'd2:                      mdays = yr_b[1:0] == 2'd0 ? 7'd29 : 7'd28;
      7'd4, 7'd6, 7'd9, 7'd11:   mdays = 7'd30;
      default:                   mdays = 7'd31;
    endcase
  end

  assign s_n  = step(ram[0], 7'd0, 7'd59, bcd);
  assign m_n  = step(ram[2], 7'd0, 7'd59, bcd);
  assign dw_n = step(ram[6], 7'd1, 7'd7, bcd);
  assign d_n  = step(ram[7], 7'd1, mdays, bcd);
  assign mo_n = step(ram[8], 7'd1, 7'd12, bcd);
  assign y_n  = step(ram[9], 7'd0, 7'd99, bcd);

  // hours: 0-23, or 12, 1-11 with bit 7 PM; 11 PM -> 12 AM carries
  always_comb begin
    h_c = 1'b0;
    if (h24) begin
      {h_c, h_n} = step(ram[4], 7'd0, 7'd23, bcd);
    end else if (hr_b == 7'd12) begin
      h_n = {ram[4][7], fmt7(7'd1, bcd)};
    end else if (hr_b == 7'd11) begin
      h_n = {!ram[4][7], fmt7(7'd12, bcd)};
      h_c = ram[4][7];
    end else begin
      h_n = {ram[4][7], fmt7(hr_b + 7'd1, bcd)};
    end
  end

  logic alarm;
  assign alarm = (ram[1][7:6] == 2'b11 || ram[1] == ram[0]) &&
                 (ram[3][7:6] == 2'b11 || ram[3] == ram[2]) &&
                 (ram[5][7:6] == 2'b11 || ram[5] == ram[4]);

  // ------------------------------------------------------------ periodic
  logic [14:0] pmask;
  always_comb begin
    case (ra[3:0])
      4'd0:    pmask = '1;
      4'd1:    pmask = 15'h007F;
      4'd2:    pmask = 15'h00FF;
      default: pmask = 15'((16'd1 << (ra[3:0] - 4'd1)) - 16'd1);
    endcase
  end

  logic pf_set;
  assign pf_set = run && tick && ra[3:0] != 4'd0 && ((div + 15'd1) & pmask) == 15'd0;

  // ------------------------------------------------------------ registers
  logic       upd_end, rd_c;
  assign upd_end = run && tick && upd == 7'd65;
  assign rd_c    = sel && !we && addr == 6'd12;

  always_ff @(posedge clk) begin
    if (!rst_n || hold) div <= 15'h3FFF;
    else if (run && tick) div <= div + 15'd1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !run || rb[7]) begin
      upd <= 7'd0;
      uip <= 1'b0;
    end else if (tick) begin
      if (div == 15'h7FF7) uip <= 1'b1;
      if (wrap)                           upd <= 7'd1;
      else if (upd != 7'd0 && upd != 7'd65) upd <= upd + 7'd1;
      else if (upd == 7'd65) begin
        upd <= 7'd0;
        uip <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ra <= 7'h20;
      rb <= 8'h06;
      rc <= 4'd0;
      for (int i = 0; i < 64; i++) ram[i] <= 8'h00;
      ram[6] <= 8'd1;
      ram[7] <= 8'd1;
      ram[8] <= 8'd1;
      ram[9] <= 8'd72;
    end else begin
      if (wrap && !rb[7]) begin
        ram[0] <= s_n[7:0];
        if (s_n[8]) ram[2] <= m_n[7:0];
        if (s_n[8] && m_n[8]) ram[4] <= h_n;
        if (s_n[8] && m_n[8] && h_c) begin
          ram[6] <= dw_n[7:0];
          ram[7] <= d_n[7:0];
          if (d_n[8]) ram[8] <= mo_n[7:0];
          if (d_n[8] && mo_n[8]) ram[9] <= y_n[7:0];
        end
      end
      if (rd_c) rc <= 4'd0;
      if (pf_set)               rc[2] <= 1'b1;
      if (upd_end && alarm)     rc[1] <= 1'b1;
      if (upd_end)              rc[0] <= 1'b1;
      if (sel && we) begin
        unique case (addr)
          6'd10:   ra <= wd[6:0];
          6'd11:   rb <= wd[7] ? {wd[7:5], 1'b0, wd[3:0]} : wd;
          6'd12, 6'd13: ;
          default: ram[addr] <= wd;
        endcase
      end
      if (!reset_n) begin
        rb[6:3] <= 4'd0;
        rc      <= 4'd0;
      end
    end
  end

  logic irqf;
  assign irqf = (rc[2] && rb[6]) || (rc[1] && rb[5]) || (rc[0] && rb[4]);
  assign irq  = irqf;

  always_comb begin
    case (addr)
      6'd10:   rd = {uip, ra};
      6'd11:   rd = rb;
      6'd12:   rd = {irqf, rc[2:0], 4'd0};
      6'd13:   rd = 8'h80;
      default: rd = ram[addr];
    endcase
  end

  logic unused;
  assign unused = ^{rc[3], yr_b[6:2], y_n[8], dw_n[8]};

endmodule
