// The codec's audio processor and multiplexer, playback side: a small
// program, run once a frame, on one adder and a shifter of one place a
// clock. Gains are sums of shifted copies of the signal, as their
// coefficients describe them, so no multiplier. scripts/mkam79.py has the
// program and explains the registers.
`default_nettype none

`ifndef LOFI_HEX_DIR
`define LOFI_HEX_DIR "rtl/tc/lofi/"
`endif

module am79_map (
  input  logic               clk,
  input  logic               rst,
  input  logic               start,        // a new frame
  input  logic               hold,         // the bus has the registers
  input  logic               wt,           // the host is between two bytes of a register
  input  logic [5:4]         mcr4,         // reversed bits for Bb, Bc
  output logic [6:0]         ma,           // chip registers
  output logic               mwe,
  output logic [7:0]         md,
  input  logic [7:0]         mq,
  output logic               irq,          // the frame's bytes are taken
  output logic signed [15:0] out
);

  // opcodes and the small instructions as in mkam79.py
  localparam logic [3:0] MSC = 4'd0, LDM = 4'd1, STM = 4'd2, BZ = 4'd3, JMP = 4'd4, SETC = 4'd5, LD = 4'd6, ST = 4'd7,
                         HD = 4'd8, HA = 4'd9, HZ = 4'd10;
  localparam logic [4:0] HLT = 5'd0, SCAN = 5'd1, MASK = 5'd2, REVA = 5'd3, IRQ = 5'd4, NEXT = 5'd5, SAT = 5'd6, ONE = 5'd7,
                         W9 = 5'd8, W13 = 5'd9, OUT = 5'd10, WAIT = 5'd11, LAW = 5'd12, ZERO = 5'd13, S13 = 5'd14, S9 = 5'd15,
                         EXP = 5'd16, ADM = 5'd17, UNSH = 5'd18, SGN = 5'd19;

  (* ramstyle = "logic" *) logic [14:0] prog [256];
  (* ramstyle = "logic" *) logic [14:0] sine [64];
  initial begin
    $readmemh({`LOFI_HEX_DIR, "am79_prog.hex"}, prog);
    $readmemh({`LOFI_HEX_DIR, "am79_sin.hex"}, sine);
  end

  logic [7:0]         pc;
  logic               bub;                 // the clock after a write: the word is not readable yet
  logic               h;                   // shifting for a gain
  logic [7:0]         m;
  logic signed [19:0] a, t;
  logic [2:0]         sh, n, head;
  logic               neg, alaw;
  logic [6:0]         cp;                  // next nibble of a coefficient
  logic [1:0]         sa;                  // what Ba plays: 0 nothing, 2 Bb, 3 Bc

  wire [14:0] ir  = prog[pc];
  wire [3:0]  op  = ir[14:11];
  wire [10:0] f   = ir[10:0];
  wire        x   = !hold && !bub && !h;
  wire        msc = op == MSC;
  wire        hop = op == HD || op == HA || op == HZ;

  // ------------------------------------------------------------ registers
  assign ma  = hop ? {1'b0, cp[6:1]} : {f[6:2], f[1:0] | (f[7] ? sa : 2'd0)};
  assign mwe = x && op == STM;
  assign md  = m;
  assign irq = x && msc && f[4:0] == IRQ;

  // a channel's code: only the program's bytes have anything behind them
  function automatic logic [1:0] src(input logic [3:0] c);
    src = c == 4'd4 ? 2'd2 : c == 4'd5 ? 2'd3 : 2'd0;
  endfunction
  wire       link = m[7:4] != 4'd0 && m[3:0] != 4'd0;
  wire       rev  = sa[1] && (sa[0] ? mcr4[5] : mcr4[4]);
  wire [7:0] mask = alaw ? 8'hD5 : 8'hFF;       // then: sign, segment, step

  // -------------------------------------------------------------- signals
  logic signed [19:0] dq;
  wire [4:0] da = f[4] ? {f[4:3], f[2:0] + n + head} : f[4:0];
  am79_ram #(.AW(5), .W(20)) u_dm (.clk, .we(x && op == ST), .wa(da), .wd(a), .ra(da), .q(dq));

  wire [7:0]  si = f[0] ? a[8:1] : a[12:5];     // S9: odd, S13: even
  wire [5:0]  sq = si[6] ? -si[5:0] : si[5:0];
  wire [14:0] sv = si[6] && si[5:0] == 6'd0 ? 15'd32124 : sine[sq];

  // a gain step: the sign and the shift, and what the shifted copy joins
  wire                e0  = m[6:4] == 3'd0;
  wire                hms = msc && (f[4:0] == ADM || f[4:0] == UNSH || f[4:0] == SGN);
  logic [3:0]         k;
  logic signed [19:0] l;
  always_comb begin
    if (hop) k = f[9] ? f[8:5] : cp[0] ? mq[7:4] : mq[3:0];
    else if (f[4:0] == UNSH) k = {1'b0, alaw && e0 ? 3'd6 : ~m[6:4]};
    else if (f[4:0] == SGN) k = {m[7], 3'd0};
    else k = 4'd0;
    l = 20'sd0;
    if (op == HD) l = dq;
    else if (op == HA || (msc && f[4:0] == ADM)) l = a;
    else if (msc && f[4:0] == UNSH) l = !alaw ? -20'sd132 : e0 ? -20'sd256 : 20'sd0;
  end
  wire signed [19:0] sum = l + (t ^ {20{neg}}) + {19'd0, neg};

  always_ff @(posedge clk) begin
    bub <= 1'b0;
    if (h) begin
      if (sh != 3'd0) begin
        t  <= t >>> 1;
        sh <= sh - 3'd1;
      end else begin
        a  <= sum;
        h  <= 1'b0;
        pc <= pc + 8'd1;
      end
    end else if (x) begin
      pc <= pc + 8'd1;
      case (op)
        LDM:     m <= mq;
        STM, ST: bub <= 1'b1;
        BZ:      if (!m[f[10:8]]) pc <= f[7:0];
        JMP: begin
          if (f[8]) n <= n + 3'd1;
          if (!f[8] || n != 3'd7) pc <= f[7:0];
        end
        SETC:    cp <= f[6:0];
        LD:      a <= dq;
        MSC: case (f[4:0])
          HLT:  if (!start) pc <= pc;
                else begin
                  pc <= 8'd0;
                  sa <= 2'd0;
                end
          SCAN: if (link) begin
                  if (m[7:4] == 4'd3) sa <= src(m[3:0]);
                  else if (m[3:0] == 4'd3) sa <= src(m[7:4]);
                end
          MASK: m <= m ^ mask;
          REVA: if (rev) m <= {m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7]};
          NEXT: head <= head - 3'd1;
          SAT:  if (a[19:15] != {5{a[19]}}) a <= {{5{a[19]}}, {15{!a[19]}}};
          // one generator only
          ONE:  if ((m[4] && m[3]) || (m[4] && m[2]) || (m[3] && m[2])) m[4:2] <= 3'd0;
          W9:   if (m == 8'd0 || a[19:10] != 10'd0 || (a[9] && a[8:0] != 9'd0)) a <= 20'sd0;
          W13:  if (m == 8'd0 || a[19:14] != 6'd0 || (a[13] && a[12:0] != 13'd0)) a <= 20'sd0;
          OUT:  out <= a[15:0];
          WAIT: if (wt) pc <= pc;
          LAW:  alaw <= m[0];
          ZERO: a <= 20'sd0;
          S13, S9: a <= si[7] ? -{5'd0, sv} : {5'd0, sv};
          EXP:  a <= {5'd0, 1'b1, m[3:0], 1'b1, 9'd0};
          default: ;
        endcase
        default: ;
      endcase
      if (hop || hms) begin
        t         <= msc && f[4:0] == ADM ? {12'd0, m} : a;
        {neg, sh} <= k;
        h         <= 1'b1;
        pc        <= pc;
        if (hop && !f[9]) cp <= cp + 7'd1;
      end
    end
    if (rst) begin
      pc   <= 8'd255;
      bub  <= 1'b0;
      h    <= 1'b0;
      out  <= 16'sd0;
      n    <= 3'd0;
      head <= 3'd0;
    end
  end

endmodule

`default_nettype wire
