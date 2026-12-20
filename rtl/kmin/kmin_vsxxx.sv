// VSXXX-AA mouse on its serial line (4800 baud, 8 bits, odd parity), from
// the MiSTer's PS/2 mouse packets (hps_io ps2_mouse: [24] toggles per
// packet, [23:16] dy (up positive), [15:8] dx, [7:0] status: 5 Y sign, 4 X
// sign, 2 middle, 1 right, 0 left).
//
// Commands: T self-test, R incremental mode, D prompt mode, P one report
// (prompt mode); others are ignored.
// Self-test report, ST_MS after T and after reset: A0 (revision 0), ID
// (device type 2, mouse), 00 (no error), the buttons. It leaves the mouse
// in prompt mode.
// Position report: 80 | X sign 10 (right) | Y sign 08 (up) | L 04 | M 02 |
// R 01, then |dx|, |dy| (0-126 each). In incremental mode a report goes out
// when the line is free and the mouse has moved or a button has changed;
// motion beyond 126 waits for the next report. A button that changes twice
// between reports is sent as two reports.
`default_nettype none

module kmin_vsxxx #(
  parameter int         CLK_HZ = 100_000_000,
  parameter int         BAUD   = 4800,
  parameter int         ST_MS  = 20,
  parameter logic [7:0] ID     = 8'h02
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic [24:0] ps2_mouse,
  input  logic        rxd,                      // from the host (SCC TxD)
  output logic        txd                       // to the host (SCC RxD)
);

  // ------------------------------------------------------------ line
  logic [7:0] rx_data, tx_data;
  logic       rx_valid, tx_busy, tx_start;

  kmin_serline #(.CLKS(CLK_HZ / BAUD), .ODD(1'b1)) u_line (
    .clk, .rst_n, .tx_data, .tx_start, .tx_busy, .txd, .rxd, .rx_data, .rx_valid
  );

  // ------------------------------------------------------------ millisecond
  localparam int MS_CLKS = CLK_HZ / 1000;
  localparam int MSW     = $clog2(MS_CLKS);
  // Justification: (reg-a) millisecond divider and its tick.
  logic [MSW-1:0] ms_div;
  logic           ms;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ms_div <= '0;
      ms     <= 1'b0;
    end else begin
      ms <= ms_div == MSW'(MS_CLKS - 1);
      ms_div <= ms_div == MSW'(MS_CLKS - 1) ? '0 : ms_div + 1'b1;
    end
  end

  // ------------------------------------------------------------ motion
  // Justification: (reg-a) motion not yet reported (right and up positive),
  // the buttons, the buttons last reported, the buttons changed since, and
  // the packet toggle.
  logic signed [11:0] ax, ay;
  logic [2:0]         btn, btn_sent, chg;       // L M R
  logic               m_tog;

  logic               pkt;
  logic signed [11:0] pdx, pdy, rx_mv, ry_mv;
  logic [2:0]         btn_rep, bn;
  logic [6:0]         mag_x, mag_y;

  // a - t + b, held within +-2047
  function automatic logic signed [11:0] sat_add(input logic signed [11:0] a,
                                                 input logic signed [11:0] t,
                                                 input logic signed [11:0] b);
    logic signed [13:0] s;
    s = {{2{a[11]}}, a} - {{2{t[11]}}, t} + {{2{b[11]}}, b};
    if (s > 14'sd2047)       return 12'sd2047;
    else if (s < -14'sd2047) return -12'sd2047;
    else                     return s[11:0];
  endfunction

  function automatic logic signed [11:0] clip126(input logic signed [11:0] a);
    if (a > 12'sd126)       return 12'sd126;
    else if (a < -12'sd126) return -12'sd126;
    else                    return a;
  endfunction

  assign pkt     = ps2_mouse[24] != m_tog;
  assign pdx     = pkt ? {{4{ps2_mouse[4]}}, ps2_mouse[15:8]} : 12'sd0;
  assign pdy     = pkt ? {{4{ps2_mouse[5]}}, ps2_mouse[23:16]} : 12'sd0;
  assign rx_mv   = clip126(ax);
  assign ry_mv   = clip126(ay);
  assign btn_rep = btn_sent ^ chg;              // each changed button's first change
  assign mag_x   = rx_mv[11] ? 7'(-rx_mv) : rx_mv[6:0];
  assign mag_y   = ry_mv[11] ? 7'(-ry_mv) : ry_mv[6:0];
  assign bn      = pkt ? {ps2_mouse[0], ps2_mouse[2], ps2_mouse[1]} : btn;

  // ------------------------------------------------------------ reports
  // Justification: (reg-a) mode, self-test pending and its timer, a
  // prompt request, the bytes of the report still to send.
  logic       incr, st_go, prompt;
  logic [7:0] st_t;
  logic [2:0] n;
  logic [7:0] b1, b2;
  logic       tx_free, rep_go;

  assign tx_free = !tx_busy && !tx_start;
  assign rep_go  = n == 3'd0 && tx_free && !st_go &&
                   (prompt || (incr && (ax != 12'sd0 || ay != 12'sd0 || chg != 3'd0)));

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      incr <= 1'b1; st_go <= 1'b1; st_t <= 8'(ST_MS - 1); prompt <= 1'b0;
      n <= 3'd0; b1 <= 8'd0; b2 <= 8'd0; tx_start <= 1'b0; tx_data <= 8'd0;
      btn_sent <= 3'd0;
    end else begin
      tx_start <= 1'b0;
      if (st_go && ms && st_t != 8'd0) st_t <= st_t - 8'd1;

      if (rx_valid) begin
        case (rx_data)
          8'h54: begin st_go <= 1'b1; st_t <= 8'(ST_MS - 1); end   // T
          8'h52: incr <= 1'b1;                                     // R
          8'h44: incr <= 1'b0;                                     // D
          8'h50: prompt <= 1'b1;                                   // P
          default: ;
        endcase
      end

      if (n == 3'd0) begin
        if (st_go && st_t == 8'd0 && tx_free) begin
          st_go    <= 1'b0;
          incr     <= 1'b0;
          n        <= 3'd3;
          tx_data  <= 8'hA0;
          tx_start <= 1'b1;
          b1       <= ID;
          b2       <= 8'h00;
        end else if (rep_go) begin
          prompt   <= 1'b0;
          n        <= 3'd2;
          tx_data  <= {3'b100, !rx_mv[11], !ry_mv[11], btn_rep};
          tx_start <= 1'b1;
          b1       <= {1'b0, mag_x};
          b2       <= {1'b0, mag_y};
          btn_sent <= btn_rep;
        end
      end else if (tx_free) begin
        n        <= n - 3'd1;
        tx_start <= 1'b1;
        tx_data  <= b1;
        b1       <= b2;
        b2       <= {5'd0, btn};
      end
    end
  end

  // Motion in, less what a report took; the amount taken is registered
  // and leaves the accumulators a clock later, while the report's bytes
  // hold off the next one.
  // Justification: (reg-a) motion taken by the last report.
  logic signed [11:0] tk_x, tk_y;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ax <= 12'sd0; ay <= 12'sd0; tk_x <= 12'sd0; tk_y <= 12'sd0;
      btn <= 3'd0; chg <= 3'd0; m_tog <= ps2_mouse[24];
    end else begin
      m_tog <= ps2_mouse[24];
      chg   <= rep_go ? bn ^ btn_rep : chg | (bn ^ btn);
      btn   <= bn;
      tk_x  <= rep_go ? rx_mv : 12'sd0;
      tk_y  <= rep_go ? ry_mv : 12'sd0;
      ax    <= sat_add(ax, tk_x, pdx);
      ay    <= sat_add(ay, tk_y, pdy);
    end
  end

  logic unused;
  assign unused = ^{ps2_mouse[7:6], ps2_mouse[3]};

endmodule

`default_nettype wire
