// Fixed-rate asynchronous serial line of a keyboard or mouse: 8 data bits,
// an odd parity bit with ODD, one stop bit, CLKS clocks per bit.
//
// tx_start is taken when tx_busy is low. The receiver samples each bit in
// its middle, drops a character with a bad stop bit, and does not check
// parity; rx_valid is high for one clock per character. rxd comes from
// logic on clk (the SCC's TxD), so it is not synchronized.
`default_nettype none

module kmin_serline #(
  parameter int CLKS = 20833,
  parameter bit ODD  = 1'b0
) (
  input  logic       clk,
  input  logic       rst_n,

  input  logic [7:0] tx_data,
  input  logic       tx_start,
  output logic       tx_busy,
  output logic       txd,

  input  logic       rxd,
  output logic [7:0] rx_data,
  output logic       rx_valid
);

  localparam int CW    = $clog2(CLKS);
  localparam int NBITS = ODD ? 11 : 10;          // start, 8 data, parity, stop
  localparam logic [CW-1:0] FULL = CW'(CLKS - 1);
  localparam logic [CW-1:0] HALF = CW'(CLKS / 2 - 1);
  localparam logic [3:0]    LAST = 4'(NBITS - 1);

  // ------------------------------------------------------------ transmit
  // Justification: (reg-a) bit timer, bit count and the frame shifting out.
  logic [CW-1:0] t_cnt;
  logic [3:0]    t_bit;
  logic [10:0]   t_sh;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tx_busy <= 1'b0;
      txd     <= 1'b1;
      t_cnt   <= '0;
      t_bit   <= 4'd0;
      t_sh    <= '1;
    end else if (!tx_busy) begin
      txd <= 1'b1;
      if (tx_start) begin
        tx_busy <= 1'b1;
        t_cnt   <= '0;
        t_bit   <= 4'd0;
        t_sh    <= ODD ? {1'b1, ~^tx_data, tx_data, 1'b0} : {2'b11, tx_data, 1'b0};
      end
    end else begin
      txd <= t_sh[0];
      if (t_cnt == FULL) begin
        t_cnt <= '0;
        t_sh  <= {1'b1, t_sh[10:1]};
        t_bit <= t_bit + 4'd1;
        if (t_bit == LAST) tx_busy <= 1'b0;
      end else begin
        t_cnt <= t_cnt + 1'b1;
      end
    end
  end

  // ------------------------------------------------------------- receive
  // Justification: (reg-a) receiver busy, bit timer, bit count, the bits in.
  logic          r_on;
  logic [CW-1:0] r_cnt;
  logic [3:0]    r_bit;
  logic [8:0]    r_sh;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      r_on     <= 1'b0;
      r_cnt    <= '0;
      r_bit    <= 4'd0;
      r_sh     <= '0;
      rx_data  <= 8'd0;
      rx_valid <= 1'b0;
    end else begin
      rx_valid <= 1'b0;
      if (!r_on) begin
        if (!rxd) begin
          r_on  <= 1'b1;
          r_cnt <= '0;
          r_bit <= 4'd0;
        end
      end else if (r_cnt == (r_bit == 4'd0 ? HALF : FULL)) begin
        r_cnt <= '0;
        r_bit <= r_bit + 4'd1;
        if (r_bit == 4'd0) begin
          if (rxd) r_on <= 1'b0;                  // a glitch, not a start bit
        end else if (r_bit == LAST) begin
          r_on <= 1'b0;
          if (rxd) begin
            rx_data  <= ODD ? r_sh[7:0] : r_sh[8:1];
            rx_valid <= 1'b1;
          end
        end else begin
          r_sh <= {rxd, r_sh[8:1]};
        end
      end else begin
        r_cnt <= r_cnt + 1'b1;
      end
    end
  end

endmodule

`default_nettype wire
