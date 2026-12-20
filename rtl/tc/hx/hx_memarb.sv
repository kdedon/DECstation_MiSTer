// HX memory port: the scan-out's burst reads and the SFB's bursts onto one
// DDRAM-style port (64-bit words, BURST, BUSY = waitrequest, DOUT_READY per
// beat, read beats in command order). Commands go out one at a time, in
// the order taken; up to RD_MAX reads may be in flight, and a queue of
// {owner, beats} sends each returning beat to its owner. The scan-out wins
// when both ask (its requests are bounded by its FIFO room).
//
// Scan-out: s_req and payload held until s_ack (the clock the port takes
// the read).
// SFB: c_req and payload held until c_ack, which comes when the whole
// command has gone out (a read taken, or the last beat of a write burst
// taken). For a write the client presents beat c_beat in c_wdata/c_be.
// Read beats come with s_rvalid/c_rvalid and rdata, registered: one clock
// after the port's DOUT_READY.
`default_nettype none

module hx_memarb #(
  parameter int RD_MAX = 4            // reads in flight on the port, 1..4
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        s_req,
  input  logic [19:0] s_addr,
  input  logic [7:0]  s_burst,
  output logic        s_ack,
  output logic        s_rvalid,

  input  logic        c_req,
  input  logic        c_we,
  input  logic [19:0] c_addr,
  input  logic [2:0]  c_burst,
  output logic [2:0]  c_beat,
  input  logic [63:0] c_wdata,
  input  logic [7:0]  c_be,
  output logic        c_ack,
  output logic        c_rvalid,

  output logic [63:0] rdata,

  output logic [19:0] m_addr,
  output logic [7:0]  m_burst,
  output logic        m_rd,
  output logic        m_we,
  output logic [63:0] m_din,
  output logic [7:0]  m_be,
  input  logic        m_busy,
  input  logic [63:0] m_dout,
  input  logic        m_dout_ready
);

  // Justification: (reg-a) the command on the port, its owner, the write
  // beats still to go, and the reads in flight (owner, beats left).
  logic       busy_cmd, own_s;
  logic [2:0] wleft;
  logic [3:0] q_own;
  logic [3:0][7:0] q_cnt;
  logic [1:0] q_rp, q_wp;
  logic [2:0] q_n;

  wire taken   = (m_rd || m_we) && !m_busy;
  wire room    = q_n < 3'(RD_MAX);
  wire last    = m_rd || wleft == 3'd1;
  wire done    = busy_cmd && taken && last;
  wire beat    = m_dout_ready && q_n != 3'd0;
  wire pop     = beat && q_cnt[q_rp] == 8'd1;
  wire start_s = !busy_cmd && s_req && room;
  wire start_c = !busy_cmd && !start_s && c_req && (c_we || room);
  wire push    = start_s || (start_c && !c_we);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      busy_cmd <= 1'b0;
      m_rd <= 1'b0;
      m_we <= 1'b0;
      own_s <= 1'b0;
      c_beat <= '0;
      wleft <= '0;
    end else if (start_s) begin
      busy_cmd <= 1'b1;
      own_s <= 1'b1;
      m_rd <= 1'b1;
      m_addr <= s_addr;
      m_burst <= s_burst;
    end else if (start_c) begin
      busy_cmd <= 1'b1;
      own_s <= 1'b0;
      m_rd <= !c_we;
      m_we <= c_we;
      m_addr <= c_addr;
      m_burst <= {5'd0, c_burst};
      m_din <= c_wdata;
      m_be <= c_we ? c_be : 8'hFF;
      wleft <= c_burst;
      c_beat <= 3'd1;
    end else if (busy_cmd && taken) begin
      if (last) begin
        busy_cmd <= 1'b0;
        m_rd <= 1'b0;
        m_we <= 1'b0;
        c_beat <= '0;
      end else begin
        m_din <= c_wdata;
        m_be <= c_be;
        wleft <= wleft - 3'd1;
        c_beat <= c_beat + 3'd1;
      end
    end
  end

  // Reads in flight, oldest first.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      q_rp <= '0; q_wp <= '0; q_n <= '0; q_own <= '0; q_cnt <= '0;
    end else begin
      if (push) begin
        q_own[q_wp] <= start_s;
        q_cnt[q_wp] <= start_s ? s_burst : {5'd0, c_burst};
        q_wp <= q_wp + 2'd1;
      end
      if (beat && !pop) q_cnt[q_rp] <= q_cnt[q_rp] - 8'd1;
      if (pop) q_rp <= q_rp + 2'd1;
      q_n <= q_n + 3'(push) - 3'(pop);
    end
  end

  assign s_ack    = done && own_s;
  assign c_ack    = done && !own_s;

  // Justification: (reg-b) the DDR3 read data and its owner, registered
  // off the HPS bridge before the copy buffer and FIFO write muxes.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      s_rvalid <= 1'b0;
      c_rvalid <= 1'b0;
    end else begin
      s_rvalid <= beat && q_own[q_rp];
      c_rvalid <= beat && !q_own[q_rp];
    end
  end
  always_ff @(posedge clk) rdata <= m_dout;

endmodule

`default_nettype wire
