// Am79C30A telephone codec: registers, the 8 kHz frame with its interrupt
// and the playback side of the audio. am79_map.sv has the audio processor,
// am79_fir.sv the way to 48 kHz; the second tone ringer is here.
//
//   Bb, Bc --MUX--> decode > GR --+--> GER > R > 48 kHz --+--> audio
//   DTMF > X > STG (side tone) ---+    tone, ringer       +-- 2nd ringer
//
// An access (sel) takes one clock; rd is valid in that clock. busy: a reset
// goes through the registers; an access then may be lost.
//
// A program moves every sample: at the interrupt it writes the byte of the
// next frame. A byte not replaced is sent again. Nothing is recorded: Bb and
// Bc read FF. Registers of the parts left out (ISDN line, D channel, serial
// port, transmitter) hold what is written; their status stays as after a
// reset.
`default_nettype none

module am79c30a (
  input  logic               clk,
  input  logic               rst,         // the chip's, a level

  input  logic               sel,
  input  logic               we,
  input  logic [2:0]         a,
  input  logic [7:0]         d,
  output logic [7:0]         rd,
  output logic               busy,

  input  logic               tick48,      // 48 kHz
  input  logic               first,       // with tick48: a frame starts
  output logic               ev,          // a frame interrupt comes, one clock
  output logic               irq,         // it is pending, until IR is read
  output logic signed [15:0] audio
);

  // --------------------------------------------------- register file
  // 128 bytes, in words of two. Mode registers, coefficients, the bytes of
  // the channels and what never changes. After a reset a counter goes
  // through it.
  localparam logic [6:0] MMR3 = 7'd46, STRA = 7'd47, STRF = 7'd48, INIT = 7'd49, INIT2 = 7'd50, MCR4 = 7'd55,
                         LPR = 7'd56, MF = 7'd59, PPCR2 = 7'd88, NONE = 7'd113;
  logic       walk, rst_q;
  logic [6:0] wi;
  wire  [6:0] wk = {wi[5:0], wi[6]};      // every word's low byte first
  logic [7:0] wd;                         // values after a reset
  always_comb begin
    unique case (wk)
      7'd78:   wd = 8'hFE;                // FRAR4, SRAR4
      7'd79:   wd = 8'hFF;
      7'd80:   wd = 8'h03;                // DMR3
      7'd86:   wd = 8'h01;                // PPCR1
      7'd87:   wd = 8'h80;                // PPIER
      PPCR2:   wd = 8'h20;                // revision E
      7'd90:   wd = 8'h40;                // MFSB
      7'd94:   wd = 8'h02;                // PPSR
      7'd119:  wd = 8'h10;                // DSR2
      default: wd = {8{wk[6:3] == 4'hF}}; // the channels: no signal
    endcase
  end
  // of the coefficients only the tone frequencies are cleared
  wire wkeep = wk < 7'd40 || wk == 7'd42 || wk == 7'd43;

  // ------------------------------------------------------- bus
  logic [6:0] p;                          // the register DR is at
  logic [5:0] n;                          // bytes left
  logic       ro, mid, arm;
  wire        dr  = a == 3'd1;
  wire        bch = a == 3'd5 || a == 3'd6;
  wire  [6:0] ca  = dr ? p : bch ? {4'hF, !we, 1'b1, a[1]} : {4'hE, a};
  wire        wr  = sel && we && !rst;
  wire        cwe = wr && (bch || (dr && n != 6'd0 && !ro && (p != INIT2 || arm)));
  logic [7:0] cd;
  always_comb begin
    cd = d;
    if (dr && p == LPR) cd = {4'd0, d[3:0]};
    if (dr && p == MF) cd = {3'd0, d[4:0]};
    if (dr && p == PPCR2) cd = {7'h10, d[0]};
  end

  // the registers behind a command: first, bytes, read only
  logic [13:0] dec;
  always_comb begin
    unique case (d)
      8'h20: dec = {INIT2, 6'd1, 1'b0};    8'h21: dec = {INIT, 6'd1, 1'b0};
      8'h41: dec = {7'd52, 6'd1, 1'b0};    8'h42: dec = {7'd53, 6'd1, 1'b0};
      8'h43: dec = {7'd54, 6'd1, 1'b0};    8'h44: dec = {MCR4, 6'd1, 1'b0};
      8'h45: dec = {7'd52, 6'd4, 1'b0};
      8'h61: dec = {7'd0, 6'd16, 1'b0};    8'h62: dec = {7'd16, 6'd16, 1'b0};
      8'h63: dec = {7'd32, 6'd2, 1'b0};    8'h64: dec = {7'd34, 6'd2, 1'b0};
      8'h65: dec = {7'd36, 6'd2, 1'b0};    8'h66: dec = {7'd38, 6'd2, 1'b0};
      8'h67: dec = {7'd40, 6'd2, 1'b0};    8'h68: dec = {7'd42, 6'd2, 1'b0};
      8'h69: dec = {7'd44, 6'd1, 1'b0};    8'h6A: dec = {7'd45, 6'd1, 1'b0};
      8'h6B: dec = {7'd0, 6'd46, 1'b0};    8'h6C: dec = {MMR3, 6'd1, 1'b0};
      8'h6D: dec = {STRA, 6'd1, 1'b0};     8'h6E: dec = {STRF, 6'd1, 1'b0};
      8'h81: dec = {7'd64, 6'd3, 1'b0};    8'h82: dec = {7'd67, 6'd3, 1'b0};
      8'h83: dec = {7'd70, 6'd2, 1'b0};    8'h84: dec = {7'd72, 6'd2, 1'b0};
      8'h85: dec = {7'd74, 6'd2, 1'b0};    8'h86: dec = {7'd76, 6'd1, 1'b0};
      8'h87: dec = {7'd77, 6'd1, 1'b0};    8'h88: dec = {7'd64, 6'd14, 1'b0};
      8'h89: dec = {7'd92, 6'd2, 1'b1};    8'h8A: dec = {7'd83, 6'd1, 1'b0};
      8'h8B: dec = {7'd84, 6'd1, 1'b0};    8'h8C: dec = {7'd78, 6'd1, 1'b0};
      8'h8D: dec = {7'd79, 6'd1, 1'b0};    8'h8E: dec = {7'd80, 6'd1, 1'b0};
      8'h8F: dec = {7'd81, 6'd1, 1'b0};    8'h90: dec = {7'd78, 6'd4, 1'b0};
      8'h91: dec = {7'd91, 6'd1, 1'b1};    8'h92: dec = {7'd82, 6'd1, 1'b0};
      8'hA1: dec = {7'd89, 6'd1, 1'b1};    8'hA2: dec = {LPR, 6'd1, 1'b0};
      8'hA3: dec = {7'd57, 6'd1, 1'b0};    8'hA4: dec = {7'd58, 6'd1, 1'b0};
      8'hA5: dec = {LPR, 6'd3, 1'b0};      8'hA6: dec = {MF, 6'd1, 1'b0};
      8'hA7: dec = {7'd90, 6'd1, 1'b1};
      8'hC0: dec = {7'd86, 6'd1, 1'b0};    8'hC1: dec = {7'd94, 6'd1, 1'b1};
      8'hC2: dec = {7'd87, 6'd1, 1'b0};    8'hC3: dec = {7'd95, 6'd1, 1'b1};
      8'hC4: dec = {7'd96, 6'd1, 1'b1};    8'hC5: dec = {7'd97, 6'd1, 1'b1};
      8'hC8: dec = {PPCR2, 6'd1, 1'b0};
      default: dec = {NONE, 6'd0, 1'b1};
    endcase
  end

  // The bus goes first, then the counter, then the audio processor. A word
  // written is taken from lq in the next clock: the RAM does not have it yet.
  logic [6:0]  ea;
  logic        ewe, fin;
  logic [7:0]  ed;
  wire  [6:0]  ma  = sel ? ca : walk ? wk : ea;
  wire         mwe = sel ? cwe : walk ? !wkeep : ewe;
  wire  [7:0]  mwd = sel ? cd : walk ? wd : ed;
  logic        l_we;
  logic [6:1]  la;
  logic [15:0] lq, mr;
  wire  [15:0] mw  = l_we && la == ma[6:1] ? lq : mr;
  wire  [15:0] mn  = ma[0] ? {mwd, mw[7:0]} : {mw[15:8], mwd};
  wire  [7:0]  mq  = ma[0] ? mw[15:8] : mw[7:0];
  am79_ram #(.AW(6), .W(16)) u_rf (.clk, .we(mwe), .wa(ma[6:1]), .wd(mn), .ra(ma[6:1]), .q(mr));
  always_ff @(posedge clk) begin
    l_we <= mwe;
    la   <= ma[6:1];
    lq   <= mn;
  end

  logic [1:0] pms;                        // copies of what is needed at once
  logic       nint, ie, ston, ir4;
  logic [1:0] swp;
  logic [3:0] samp;
  logic [7:0] sfrq;
  wire        act = pms[0] != pms[1];

  assign rd   = a == 3'd0 ? {3'd0, ir4, 4'd0} : mq;
  assign busy = walk;
  assign irq  = ir4 && !nint;
  assign ev   = fin && ie && act && !nint;

  initial begin
    rst_q = 1'b0;
    walk  = 1'b1;
    wi    = 7'd0;
  end
  always_ff @(posedge clk) begin
    rst_q <= rst;
    if (rst && !rst_q) begin
      walk <= 1'b1;
      wi   <= 7'd0;
    end else if (walk && !sel) begin
      wi <= wi + 7'd1;
      if (wi == 7'd127) walk <= 1'b0;
    end
  end

  always_ff @(posedge clk) begin
    if (sel && !we && a == 3'd0) ir4 <= 1'b0;
    if (fin && ie && act) ir4 <= 1'b1;
    if (wr && a == 3'd0) begin
      {p, n, ro} <= dec;
      mid <= 1'b0;
      if (d != 8'h20) arm <= 1'b0;
    end
    if (sel && dr && n != 6'd0) begin
      n <= n - 6'd1;
      if (n != 6'd1) p <= p + 7'd1;
      mid <= we && n != 6'd1 && p < STRF;     // the audio processor's
      arm <= we && p == INIT2 && !arm;        // INIT2 takes the second write
    end
    if (cwe && dr) begin
      unique case (p)
        INIT: {nint, pms} <= d[2:0];
        MCR4: {swp, ie} <= d[5:3];
        MMR3: ston <= d[0];
        STRA: samp <= d[7:4];
        STRF: sfrq <= d;
        default: ;
      endcase
    end
    if (rst) begin
      p    <= NONE;
      n    <= 6'd0;
      ro   <= 1'b1;
      {mid, arm, ir4, nint, ie, ston} <= '0;
      pms  <= 2'd0;
      swp  <= 2'd0;
      samp <= 4'd0;
      sfrq <= 8'd0;
    end
  end

  // ------------------------------------------------------------ audio
  // The frame starts once the bus lets go. It waits for the second half of
  // a coefficient, but no longer than to the next 48 kHz tick: the rest of
  // the frame is needed for the audio.
  logic signed [15:0] s8, s48;
  logic               fr, early;
  wire                hold = sel || walk;
  always_ff @(posedge clk) begin
    fr <= (tick48 && first) || (fr && hold);
    if (tick48) early <= first;
  end
  am79_map u_map (
    .clk, .rst, .start(fr), .hold, .wt(mid && early), .mcr4(swp),
    .ma(ea), .mwe(ewe), .md(ed), .mq, .irq(fin), .out(s8)
  );
  am79_fir u_fir (.clk, .rst, .tick(tick48), .first, .d(s8), .q(s48));

  // The second ringer: a square wave. Its half period is counted at 96 kHz
  // by a shift register, from STRF back to 7F; 00 is not in its sequence.
  // The level is the mean of the two halves of a 48 kHz sample.
  logic [7:0] sr;
  logic       sq, sv, t2;
  logic [1:0] sn;
  wire        str = ston && act;
  wire [14:0] lev = (samp[0] ? 15'd32124 : 15'd22715) >> ~samp[3:1];
  logic signed [16:0] sadd;
  always_comb begin
    if (!str || samp == 4'd0 || sn[0] != sn[1]) sadd = 17'sd0;
    else sadd = sn[0] ? {2'd0, lev} : -{2'd0, lev};
  end
  wire signed [16:0] mix = 17'(s48) + sadd;
  always_ff @(posedge clk) begin
    t2 <= tick48;
    if (tick48 || t2) begin
      if (sr == 8'h7F || sr == 8'h00) begin
        sr <= sfrq;
        sq <= !sq;
      end else sr <= {sr[6:0], sr[7] ^ sr[1] ^ sr[2] ^ sr[3]};
      sv <= sq;
    end
    if (!str) begin
      sr <= sfrq;
      sq <= 1'b0;
    end
    if (tick48) begin
      sn    <= {sq, sv};
      audio <= mix[16] == mix[15] ? mix[15:0] : {mix[16], {15{!mix[16]}}};
    end
    if (rst) begin
      sr    <= 8'h7F;
      sq    <= 1'b0;
      sn    <= 2'd0;
      audio <= 16'sd0;
    end
  end

endmodule

`default_nettype wire
