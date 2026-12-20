// R3000 memory port (r3000_sdram's bus_* contract) onto a DDRAM-style
// 64-bit port (Avalon: a command is held while busy, read beats return in
// order on ddr_dout_ready).
//
// The word at bus_paddr is byte BASE + 4 * bus_paddr of the DDR3, so the
// 64-bit word address is BASE / 8 + bus_paddr[28:3].
//
// Reads: a burst of N words (0 counts as 1) is read in chunks of at most
// four beats; each chunk's beats are kept and given out one word per
// clock, the first from the upper half when bus_paddr[2] is set. The next
// chunk is asked for once the last word of this one has gone. Writes are
// one word: one beat with the word in both halves and the byte enables in
// the half bus_paddr[2] selects, acked (bus_last) the clock after the port
// takes it.
`default_nettype none

module r3000_ddr #(
  parameter logic [28:0] BASE = 29'h0480_0000    // byte 0x24000000
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        bus_req,     // held until the last ack
  input  logic        bus_we,
  input  logic [28:2] bus_paddr,
  input  logic [3:0]  bus_be,
  input  logic [31:0] bus_wdata,
  input  logic [5:0]  bus_burst,
  output logic        bus_ack,
  output logic        bus_last,
  output logic [31:0] bus_rdata,

  input  logic        ddr_busy,
  input  logic        ddr_dout_ready,
  input  logic [63:0] ddr_dout,
  output logic        ddr_rd,
  output logic        ddr_we,
  output logic [28:0] ddr_addr,
  output logic [7:0]  ddr_burstcnt,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be
);

  typedef enum logic [2:0] {M_IDLE, M_RCMD, M_RDATA, M_WCMD, M_WACK} st_e;

  // Justification: (reg-a) the transaction (state, next word, words left),
  // the chunk (beats asked, beats in, the next word's half index) and its
  // beats and the word given out; the port's command.
  st_e         st;
  logic [28:2] wa;
  logic [5:0]  left;
  logic [2:0]  nbeat, rcv;
  logic [2:0]  pos;
  (* ramstyle = "logic" *) logic [63:0] beat [4];   // flops: read the clock after a write

  // beats for the chunk starting at wa with left words: at most 4
  logic [6:0] need;
  logic [2:0] chunk;
  assign need  = (7'(wa[2]) + 7'(left) + 7'd1) >> 1;
  assign chunk = need > 7'd4 ? 3'd4 : need[2:0];

  logic give;
  assign give      = st == M_RDATA && {1'b0, pos[2:1]} < rcv;
  assign bus_ack   = give || st == M_WACK;
  assign bus_last  = st == M_WACK || left == 6'd1;

  // a read beat a clock after the port gives it: the port's flops reach
  // only this register (hold against the HPS clock's skew)
  // Justification: (reg-a) the beat and its valid.
  logic [63:0] dq;
  logic        dq_v;
  always_ff @(posedge clk) begin
    dq   <= ddr_dout;
    dq_v <= rst_n && ddr_dout_ready;
  end

  // the word at pos, from a flop: picked a clock ahead from the position
  // and the beats as they will be after this clock
  logic [2:0]  npos;
  logic        b_wr;
  logic [63:0] nb;
  assign npos = st == M_RCMD ? {2'b00, wa[2]} : give ? pos + 3'd1 : pos;
  assign b_wr = dq_v && st == M_RDATA;
  assign nb   = b_wr && rcv[1:0] == npos[2:1] ? dq : beat[npos[2:1]];
  always_ff @(posedge clk) bus_rdata <= npos[0] ? nb[63:32] : nb[31:0];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st     <= M_IDLE;
      ddr_rd <= 1'b0;
      ddr_we <= 1'b0;
    end else begin
      unique case (st)
        M_IDLE: if (bus_req) begin
          wa   <= bus_paddr;
          left <= bus_we || bus_burst == 6'd0 ? 6'd1 : bus_burst;
          if (bus_we) begin
            ddr_we       <= 1'b1;
            ddr_addr     <= BASE + 29'(bus_paddr[28:3]);
            ddr_burstcnt <= 8'd1;
            ddr_din      <= {bus_wdata, bus_wdata};
            ddr_be       <= bus_paddr[2] ? {bus_be, 4'h0} : {4'h0, bus_be};
            st           <= M_WCMD;
          end else begin
            st <= M_RCMD;
          end
        end
        M_RCMD: begin
          ddr_rd       <= 1'b1;
          ddr_addr     <= BASE + 29'(wa[28:3]);
          ddr_burstcnt <= 8'(chunk);
          nbeat        <= chunk;
          pos          <= {2'b00, wa[2]};
          st           <= M_RDATA;
        end
        M_RDATA: begin
          if (ddr_rd && !ddr_busy) ddr_rd <= 1'b0;
          if (give) begin
            wa   <= wa + 27'd1;
            left <= left - 6'd1;
            pos  <= pos + 3'd1;
            if (left == 6'd1)                       st <= M_IDLE;
            else if ({1'b0, pos[2:1]} == nbeat - 3'd1 && pos[0]) st <= M_RCMD;
          end
        end
        M_WCMD: if (!ddr_busy) begin
          ddr_we <= 1'b0;
          st     <= M_WACK;
        end
        M_WACK: st <= M_IDLE;
        default: st <= M_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (st == M_RCMD) rcv <= 3'd0;
    else if (b_wr) begin
      beat[rcv[1:0]] <= dq;
      rcv            <= rcv + 3'd1;
    end
  end

endmodule

`default_nettype wire
