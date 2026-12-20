// LK401 keyboard as DEC built it: its 8051 running the LK401 ROM (lk201),
// keys from hps_io's PS/2 key events (ps2_lk201), the serial line at 4800
// 8N1, LEDs, and the beeper code (kmin_beeper makes the tone). Adapted from the VXT 2000 core's
// vxt_kbd401 (same author, GPL-3.0-or-later).
//
// The 4 KB ROM (23-LK401) comes from an HPS download (rom_load, bytes on
// ld_*). The 8051 is held in reset until a ROM has been loaded, while one
// loads, and with rst_n low; rom_ok says a ROM is in.
// The 8051 and its matrix (lk201) step on ce, high on every second clock:
// the SDC gives paths among their registers two clocks. A ROM byte is held
// for two clocks so that a ce clock writes it.
//
// The ROM finds keys by scanning the matrix, so a press and release closer
// than a scan are lost. Main sends the keys it has queued back to back after
// a pause: they wait in a FIFO and reach the matrix KEY_CLKS (16 ms) apart.
`default_nettype none

module kmin_kbd401 #(
  parameter int CLK_HZ = 100000000,
  parameter int KEY_CLKS = CLK_HZ / 1000 * 16
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        rom_load,
  input  logic        ld_wr,
  input  logic [26:0] ld_addr,
  input  logic [7:0]  ld_data,
  input  logic [10:0] ps2_key,
  input  logic        rxd,
  output logic        txd,
  output logic [3:0]  leds,         // Wait, Compose, Lock, Hold
  output logic        rom_ok,
  output logic [3:0]  beep          // LK201 beeper code, F silent
);

  // Justification: (reg-a) a ROM has been loaded.
  always_ff @(posedge clk) begin
    if (!rst_n) rom_ok <= 1'b0;
    else if (rom_load) rom_ok <= 1'b1;
  end
  wire run_n = rom_ok && !rom_load && rst_n;

  // Justification: (reg-a) the clock enable, high on every second clock.
  logic ce;
  always_ff @(posedge clk) begin
    if (!rst_n) ce <= 1'b0;
    else ce <= !ce;
  end

  // XTAL 7.3728 MHz: INC / 2^24 of the ce rate, stepped on ce.
  localparam logic [24:0] INC = 25'((64'd7372800 << 25) / 64'(CLK_HZ));
  // Justification: (reg-a) oscillator phase.
  logic [23:0] nco;
  wire  [24:0] sum = {1'b0, nco} + INC;
  always_ff @(posedge clk) begin
    if (!rst_n) nco <= '0;
    else if (ce) nco <= sum[23:0];
  end

  // Justification: (reg-a) a ROM byte held for two clocks.
  logic        r_we, r_we2;
  logic [11:0] r_addr;
  logic [7:0]  r_data;
  always_ff @(posedge clk) begin
    r_we2 <= r_we;
    if (rom_load && ld_wr && ld_addr[26:12] == 15'd0) begin
      r_we <= 1'b1; r_addr <= ld_addr[11:0]; r_data <= ld_data;
    end else if (r_we2) r_we <= 1'b0;
  end

  // Key events, KEY_CLKS apart. The FIFO holds what Linux queues for a
  // keyboard (32); if it still overflows, every key is released after the
  // last event in it, so that a lost release leaves no key down.
  // Justification: (reg-a) the FIFO and its pointers, the last toggle seen,
  // the event at the matrix, the wait after it, an event lost, all keys up.
  (* ramstyle = "MLAB, no_rw_check" *) logic [9:0] kq [32];
  logic [5:0]                  kq_w, kq_r;
  logic                        key_tog, kq_lost, kq_up;
  logic [10:0]                 key_q;
  logic [$clog2(KEY_CLKS)-1:0] key_wait;
  wire  kq_full = kq_w == {~kq_r[5], kq_r[4:0]};
  wire  kq_ev   = ps2_key[10] != key_tog;
  wire  kq_push = kq_ev && !kq_full;
  // the MLAB read of a word written the clock before is untimed: that word
  // comes from a register
  logic       kq_wl;
  logic [4:0] kq_wa;
  logic [9:0] kq_wd;
  always_ff @(posedge clk) begin kq_wl <= kq_push; kq_wa <= kq_w[4:0]; kq_wd <= ps2_key[9:0]; end
  wire [9:0] kq_out = kq_wl && kq_wa == kq_r[4:0] ? kq_wd : kq[kq_r[4:0]];
  always_ff @(posedge clk) if (kq_push) kq[kq_w[4:0]] <= ps2_key[9:0];
  always_ff @(posedge clk) begin
    key_tog <= ps2_key[10];
    if (!run_n) begin
      kq_w     <= '0;
      kq_r     <= '0;
      key_q    <= '0;
      key_wait <= '0;
      kq_lost  <= 1'b0;
      kq_up    <= 1'b0;
    end else begin
      kq_up <= 1'b0;
      if (kq_push) kq_w <= kq_w + 6'd1;
      if (key_wait != '0) begin
        key_wait <= key_wait - 1'b1;
      end else if (kq_w != kq_r) begin
        key_q    <= {!key_q[10], kq_out};
        kq_r     <= kq_r + 6'd1;
        key_wait <= $bits(key_wait)'(KEY_CLKS - 1);
      end else if (kq_lost) begin
        kq_lost <= 1'b0;
        kq_up   <= 1'b1;
      end
      if (kq_ev && kq_full) kq_lost <= 1'b1;
    end
  end

  logic [143:0] matrix;

  ps2_lk201 u_map (
    .clk, .rst_n(run_n), .ps2_key(key_q), .osd_open(kq_up),
    .esc_ctrl3(1'b0), .fn_sel(2'd1), .lk401(1'b1), .matrix
  );

  lk201 u_kbd (
    .clk, .ce, .rst_n(run_n), .osc_ce(sum[24]), .lk401(1'b1),
    .rom_we(r_we), .rom_addr(r_addr), .rom_data(r_data),
    .matrix, .rxd, .txd, .leds, .beep
  );

endmodule

`default_nettype wire
