// The LoFi's DSP56001 running AudioFile's firmware, as fixed function: it
// moves samples between the shared SRAM rings and the hifi DAC and the two
// codecs' Bb channels, and counts frames in the SRAM mailbox.
//
// When ed rises (DSP reset released) it reads the mailbox once: for rings
// 0/1 (codec 0/1) and 2/3 (hifi left/right) start, M and N at 0x202-0x204,
// 0x205-0x207, 0x209-0x20B, 0x20C-0x20E. It then fills the codec play
// rings with mu-law silence (0xFFFFFF; rings with M >= 0x8000 are left),
// and HF_US microseconds later hf (host flags HF2 and HF3) rises; samples
// move from then until ed falls.
// A ring pointer r starts at start and steps modulo M+1 within its block
// (M = 0xFFFF steps linearly); the record slot is r, the play slot r+N.
//
// Hifi frame (44.1 kHz, an NCO on clk): SRAM[r2] = 0; left = SRAM[r2+N2];
// SRAM[r2+N2] = 0; the same for r3 and right; SRAM[0x208] += 1 (24 bits).
// Codec frame (frame0, codec 0's 8 kHz interrupt): Bb of codec 0 and 1
// take bits 7:0 of SRAM[r0+N0], SRAM[r1+N1]; those slots become 0xFFFFFF;
// SRAM[r0] = SRAM[r1] = 0xFF (no microphone); SRAM[0x201] += 1.
// left and right are the play words' bits 23:8.
//
// Memory port: req, we, addr and wdata held until the clock with ack;
// rdata valid with ack.
`default_nettype none

module lofi_pump #(
  parameter int CLK_HZ = 100000000,
  parameter int HF_US  = 200
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        ed,
  output logic        hf,
  output logic        tick8k,
  input  logic        frame0,

  output logic        p_req,
  output logic        p_we,
  output logic [14:0] p_addr,
  output logic [23:0] p_wdata,
  input  logic        p_ack,
  input  logic [23:0] p_rdata,

  output logic signed [15:0] left,
  output logic signed [15:0] right,
  output logic        bb0_we,
  output logic        bb1_we,
  output logic [7:0]  bb_wd
);

  localparam int HF_CYC = CLK_HZ / 1000 * HF_US / 1000;
  localparam int HW     = $clog2(HF_CYC + 2);

  typedef enum logic [2:0] { S_OFF, S_OP, S_WAIT, S_FILL, S_FWAIT, S_HFW, S_IDLE } st_e;
  typedef enum logic [1:0] { J_LOAD, J_HIFI, J_COD } job_e;

  // Justification: (reg-a) state, job and step, the ring registers, the
  // frames waiting, the host-flag delay and the counter being incremented.
  st_e         st;
  job_e        job;
  logic [3:0]  k;
  logic [3:0][14:0] rr, rn;           // pointer, N per ring
  logic [3:0][15:0] rm;               // M per ring
  logic        h_pend, c_pend;
  logic [HW-1:0] hcnt;
  logic [23:0] tmp;
  logic [1:0]  fr;                    // ring being filled
  logic [14:0] fcnt;

  wire h_tick;
  lofi_nco #(.CLK_HZ(CLK_HZ), .RATE(44100)) u_nco_h (.clk, .rst_n, .tick(h_tick));
  lofi_nco #(.CLK_HZ(CLK_HZ), .RATE(8000))  u_nco_c (.clk, .rst_n, .tick(tick8k));

  // Next pointer: modulo M+1 inside the block of the next power of two.
  function automatic logic [14:0] nxt(input logic [14:0] r, input logic [15:0] m);
    logic [14:0] bm;
    bm = m[14:0];
    for (int i = 1; i < 15; i++) bm = bm | (bm >> 1);
    if (m == 16'hFFFF || (r & bm) != m[14:0]) nxt = r + 15'd1;
    else nxt = r & ~bm;
  endfunction

  // The step's access: write, ring, slot (record or play), data, last.
  logic        o_we, o_last, o_play, o_ring;
  logic [1:0]  o_r;
  logic [14:0] o_fix;
  logic [23:0] o_wd;
  always_comb begin
    o_we = 1'b0; o_last = 1'b0; o_play = 1'b0; o_ring = 1'b1; o_r = 2'd0;
    o_fix = 15'h0000; o_wd = 24'h000000;
    unique case (job)
      J_LOAD: begin
        o_ring = 1'b0;
        o_fix = 15'h0202 + {11'd0, k};
        o_last = k == 4'd12;
      end
      J_HIFI: begin
        o_r = k < 4'd3 ? 2'd2 : 2'd3;
        unique case (k)
          4'd0, 4'd3: o_we = 1'b1;
          4'd1, 4'd4: o_play = 1'b1;
          4'd2, 4'd5: begin o_we = 1'b1; o_play = 1'b1; end
          4'd6: begin o_ring = 1'b0; o_fix = 15'h0208; end
          default: begin o_ring = 1'b0; o_fix = 15'h0208; o_we = 1'b1; o_wd = tmp + 24'd1; o_last = 1'b1; end
        endcase
      end
      default: begin
        o_r = {1'b0, k[2] ? k[0] : k[1]};
        unique case (k)
          4'd0, 4'd2: o_play = 1'b1;
          4'd1, 4'd3: begin o_we = 1'b1; o_play = 1'b1; o_wd = 24'hFFFFFF; end
          4'd4, 4'd5: begin o_we = 1'b1; o_wd = 24'h0000FF; end
          4'd6: begin o_ring = 1'b0; o_fix = 15'h0201; end
          default: begin o_ring = 1'b0; o_fix = 15'h0201; o_we = 1'b1; o_wd = tmp + 24'd1; o_last = 1'b1; end
        endcase
      end
    endcase
  end
  wire [14:0] o_addr = o_ring ? rr[o_r] + (o_play ? rn[o_r] : 15'd0) : o_fix;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st <= S_OFF;
      p_req <= 1'b0;
      hf <= 1'b0;
      left <= 16'sd0;
      right <= 16'sd0;
      bb0_we <= 1'b0;
      bb1_we <= 1'b0;
    end else begin
      bb0_we <= 1'b0;
      bb1_we <= 1'b0;
      unique case (st)
        S_OFF: begin
          hf <= 1'b0;
          left <= 16'sd0;
          right <= 16'sd0;
          if (ed) begin job <= J_LOAD; k <= 4'd0; st <= S_OP; end
        end
        S_OP: begin
          p_req <= 1'b1;
          p_we <= o_we;
          p_addr <= o_addr;
          p_wdata <= o_wd;
          st <= S_WAIT;
        end
        S_WAIT: if (p_ack) begin
          p_req <= 1'b0;
          if (!p_we) tmp <= p_rdata;
          unique case (job)
            J_LOAD: unique case (k)
              4'd0:  rr[0] <= p_rdata[14:0];
              4'd1:  rm[0] <= p_rdata[15:0];
              4'd2:  rn[0] <= p_rdata[14:0];
              4'd3:  rr[1] <= p_rdata[14:0];
              4'd4:  rm[1] <= p_rdata[15:0];
              4'd5:  rn[1] <= p_rdata[14:0];
              4'd7:  rr[2] <= p_rdata[14:0];
              4'd8:  rm[2] <= p_rdata[15:0];
              4'd9:  rn[2] <= p_rdata[14:0];
              4'd10: rr[3] <= p_rdata[14:0];
              4'd11: rm[3] <= p_rdata[15:0];
              4'd12: rn[3] <= p_rdata[14:0];
              default: ;
            endcase
            J_HIFI: unique case (k)
              4'd1: left <= p_rdata[23:8];
              4'd4: right <= p_rdata[23:8];
              4'd2: rr[2] <= nxt(rr[2], rm[2]);
              4'd5: rr[3] <= nxt(rr[3], rm[3]);
              default: ;
            endcase
            default: unique case (k)
              4'd0: bb0_we <= 1'b1;
              4'd2: bb1_we <= 1'b1;
              4'd4: rr[0] <= nxt(rr[0], rm[0]);
              4'd5: rr[1] <= nxt(rr[1], rm[1]);
              default: ;
            endcase
          endcase
          k <= k + 4'd1;
          if (!ed) st <= S_OFF;
          else if (!o_last) st <= S_OP;
          else if (job == J_LOAD) begin
            hcnt <= HW'(HF_CYC);
            fr <= 2'd0;
            fcnt <= 15'd0;
            st <= S_FILL;
          end
          else st <= S_IDLE;
        end
        S_FILL: begin
          if (!ed) st <= S_OFF;
          else if (fr[1]) st <= S_HFW;
          else if (rm[fr[0]][15]) fr <= fr + 2'd1;
          else begin
            p_req <= 1'b1;
            p_we <= 1'b1;
            p_addr <= rr[fr[0]] + rn[fr[0]] + fcnt;
            p_wdata <= 24'hFFFFFF;
            st <= S_FWAIT;
          end
        end
        S_FWAIT: if (p_ack) begin
          p_req <= 1'b0;
          if (fcnt == rm[fr[0]][14:0]) begin fcnt <= 15'd0; fr <= fr + 2'd1; end
          else fcnt <= fcnt + 15'd1;
          st <= ed ? S_FILL : S_OFF;
        end
        S_HFW: begin
          hcnt <= hcnt - HW'(1);
          if (!ed) st <= S_OFF;
          else if (hcnt == '0) begin hf <= 1'b1; st <= S_IDLE; end
        end
        S_IDLE: begin
          k <= 4'd0;
          if (!ed) st <= S_OFF;
          else if (h_pend) begin job <= J_HIFI; st <= S_OP; end
          else if (c_pend) begin job <= J_COD; st <= S_OP; end
        end
        default: st <= S_OFF;
      endcase
    end
  end

  assign bb_wd = tmp[7:0];

  // Frames waiting; a frame that comes while one waits is lost.
  wire h_take = st == S_IDLE && ed && h_pend;
  wire c_take = st == S_IDLE && ed && !h_pend && c_pend;
  always_ff @(posedge clk) begin
    if (!rst_n || !hf) begin
      h_pend <= 1'b0;
      c_pend <= 1'b0;
    end else begin
      if (h_tick) h_pend <= 1'b1; else if (h_take) h_pend <= 1'b0;
      if (frame0) c_pend <= 1'b1; else if (c_take) c_pend <= 1'b0;
    end
  end

endmodule

`default_nettype wire
