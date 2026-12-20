// AV01B-AA "LoFi" (DECaudio) TURBOchannel option: the 4 MB slot, with the
// DSP56001 replaced by a fixed-function pump (lofi_pump). The 1 MB map
// repeats through the slot:
//
//   +0x00000  option ROM, 32K x 8 (two copies), byte in bits 7:0
//   +0x40000  DSP host port, byte in bits 7:0: register a<11:9>, written
//             with a<12> = 0, read with a<12> = 1 (other accesses ignored)
//   +0x80000  shared SRAM 32K x 24 in bits 31:8 (bits 7:0 read 0),
//             again from +0xC0000 to +0xF9FFF
//   +0xFA000  CSR (through +0xFBFFF)    +0xFC000 option register (reads 0)
//   +0xFE000  codec 0, +0xFE020 codec 1: register r at +4r, byte in 15:8
//
// CSR write: field 31:28, value 27:24 (0 codec address, 1 HS, 2 EA, 3 ED,
// 4 DM, 5 IE {ET, EF}, 6 gain control). CSR read: 31/30 codec 1/0
// interrupt (low active), 29 EF, 28 ET, 27:20 telephone status (on hook,
// 0), 19 host request (low active), 18 1, 17 DM, 16 EA, 15 HS, 14 ED.
// ED low holds the DSP (pump and host port) in reset, EA low the codecs.
// irq: a codec frame while EF latches until a CSR read; or the host port's
// request (ICR TREQ, the transmitter being always empty).
//
// Host port: ICR, CVR, IVR read back (reset 00, 12, 0F; a host command is
// taken at once, CVR bit 7 reads 0); ISR = HREQ, HF3, HF2, TRDY, TXDE
// (06 in reset, 1E with the pump's host flags); receive registers read 0.
//
// Slot port as hx_slot's: req with we, addr, be, wdata held until the
// clock with ack and take; ack and rdata registers, high until take.
// Byte enables are not used (the card takes whole words).
//
// SRAM port: m_req with m_we, m_addr, m_wdata held until the clock with
// m_ack; m_ack one clock, with m_rdata for reads; m_req is low for at
// least a clock after each m_ack. The pump goes before the host.
//
// Audio: hifi left/right plus codec 0's Bb byte (mu-law, through GR and
// GER as MMR1 enables them, MMR3 mute) on both channels while codec 0 is
// active; clamped.
`default_nettype none

`ifndef LOFI_HEX_DIR
`define LOFI_HEX_DIR "rtl/tc/lofi/"
`endif

module lofi_slot #(
  parameter int CLK_HZ = 100000000,
  parameter int HF_US  = 200
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        req,
  input  logic        we,
  input  logic [23:2] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,
  output logic        irq,

  output logic        m_req,
  output logic        m_we,
  output logic [14:0] m_addr,
  output logic [23:0] m_wdata,
  input  logic        m_ack,
  input  logic [23:0] m_rdata,

  output logic signed [15:0] audio_l,
  output logic signed [15:0] audio_r
);

  typedef enum logic [1:0] { P_IDLE, P_BUSY, P_MEM, P_ACK } pst_e;
  typedef enum logic [2:0] { U_ROM, U_HOST, U_SRAM, U_CSR, U_OPT, U_COD } unit_e;

  // ---------------------------------------------------------------- decode
  function automatic unit_e dec(input logic [19:13] a);
    if (a[19:18] == 2'b00) dec = U_ROM;
    else if (a[19:18] == 2'b01) dec = U_HOST;
    else if (a[19:13] == 7'h7D) dec = U_CSR;
    else if (a[19:13] == 7'h7E) dec = U_OPT;
    else if (a[19:13] == 7'h7F) dec = U_COD;
    else dec = U_SRAM;
  endfunction

  // Justification: (reg-a) the access being served and its target.
  pst_e        pst;
  unit_e       unit;
  logic        q_we;
  logic [16:2] q_a;
  logic [31:0] q_wd;
  logic        h_req;

  // ---------------------------------------------------------------- ROM
  // Justification: (reg-b) the ROM's registered read, and whether the
  // address is past the image.
  (* ramstyle = "M10K" *) logic [7:0] rom [512];
  initial $readmemh({`LOFI_HEX_DIR, "lofi_rom.hex"}, rom);
  logic [7:0] rom_q;
  logic       rom_hi;
  always_ff @(posedge clk) begin
    rom_q  <= rom[addr[10:2]];
    rom_hi <= addr[16:11] != 6'd0;
  end

  // ---------------------------------------------------------------- CSR
  // Justification: (reg-a) the CSR's stored fields and the latched
  // frame interrupt.
  logic hs, ea, ed, dm, ef, et, irq_l;

  wire busy    = pst == P_BUSY;
  wire csr_w   = busy && unit == U_CSR && q_we;
  wire csr_r   = busy && unit == U_CSR && !q_we;
  wire host_w  = busy && unit == U_HOST && q_we && !q_a[12];
  wire [2:0] hreg = q_a[11:9];

  wire frame0, frame1, pend0, pend1, act0, act1, hf, tick8k;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      {hs, ea, ed, dm, ef, et} <= 6'd0;
    end else if (csr_w) begin
      unique case (q_wd[31:28])
        4'd1: hs <= q_wd[24];
        4'd2: ea <= q_wd[24];
        4'd3: ed <= q_wd[24];
        4'd4: dm <= q_wd[24];
        4'd5: {et, ef} <= q_wd[25:24];
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) irq_l <= 1'b0;
    else if (ef && (frame0 || frame1)) irq_l <= 1'b1;
    else if (csr_r) irq_l <= 1'b0;
  end

  // ---------------------------------------------------------------- host port
  // Justification: (reg-a) ICR, the host vector and the interrupt vector.
  logic [7:0] icr, ivr;
  logic [4:0] hv;
  always_ff @(posedge clk) begin
    if (!rst_n || !ed) begin
      icr <= 8'h00;
      hv  <= 5'h12;
      ivr <= 8'h0F;
    end else if (host_w) begin
      unique case (hreg)
        3'd0: icr <= q_wd[7:0];
        3'd1: hv  <= q_wd[4:0];
        3'd3: ivr <= q_wd[7:0];
        default: ;
      endcase
    end
  end
  wire hreq = icr[1];
  wire [7:0] isr = {hreq, 2'b00, hf, hf, 3'b110};

  logic [7:0] host_rd;
  always_comb begin
    host_rd = 8'h00;
    if (q_a[12]) begin
      unique case (hreg)
        3'd0: host_rd = icr;
        3'd1: host_rd = {3'b000, hv};
        3'd2: host_rd = isr;
        3'd3: host_rd = ivr;
        default: ;
      endcase
    end
  end

  wire [31:0] csr_rd = {~pend1, ~pend0, ef, et, 8'h00, ~hreq, 1'b1, dm, ea, hs, ed, 14'd0};

  // ---------------------------------------------------------------- codecs
  wire [7:0]  c_rd0, c_rd1, bb0, bb_wd, mmr1_0, mmr1_1, mmr3_0, mmr3_1;
  wire [15:0] gr0, gr1, ger0, ger1;
  wire        bb0_we, bb1_we;
  wire        c_sel = busy && unit == U_COD;

  lofi_dsc u_dsc0 (
    .clk, .rst_n, .ea, .ed,
    .sel(c_sel && !q_a[5]), .we(q_we), .rsel(q_a[4:2]), .wd(q_wd[15:8]), .rd(c_rd0),
    .tick(tick8k), .frame(frame0), .pend(pend0),
    .bb_we(bb0_we), .bb_wd, .bb(bb0), .active(act0), .gr(gr0), .ger(ger0),
    .mmr1(mmr1_0), .mmr3(mmr3_0)
  );

  wire [7:0] unused_bb1;
  lofi_dsc u_dsc1 (
    .clk, .rst_n, .ea, .ed,
    .sel(c_sel && q_a[5]), .we(q_we), .rsel(q_a[4:2]), .wd(q_wd[15:8]), .rd(c_rd1),
    .tick(tick8k), .frame(frame1), .pend(pend1),
    .bb_we(bb1_we), .bb_wd, .bb(unused_bb1), .active(act1), .gr(gr1), .ger(ger1),
    .mmr1(mmr1_1), .mmr3(mmr3_1)
  );

  // ---------------------------------------------------------------- slot FSM
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pst <= P_IDLE;
      ack <= 1'b0;
      h_req <= 1'b0;
    end else begin
      unique case (pst)
        P_IDLE: if (req) begin
          q_we <= we;
          q_a  <= addr[16:2];
          q_wd <= wdata;
          unit <= dec(addr[19:13]);
          if (dec(addr[19:13]) == U_SRAM) begin
            h_req <= 1'b1;
            pst <= P_MEM;
          end else begin
            pst <= P_BUSY;
          end
        end
        P_BUSY: begin
          unique case (unit)
            U_ROM:  rdata <= {24'd0, rom_hi ? 8'h00 : rom_q};
            U_HOST: rdata <= {24'd0, host_rd};
            U_CSR:  rdata <= csr_rd;
            U_COD:  rdata <= {16'd0, q_a[5] ? c_rd1 : c_rd0, 8'd0};
            default: rdata <= 32'd0;
          endcase
          ack <= 1'b1;
          pst <= P_ACK;
        end
        P_MEM: if (h_ack) begin
          h_req <= 1'b0;
          rdata <= {m_rdata, 8'd0};
          ack <= 1'b1;
          pst <= P_ACK;
        end
        P_ACK: if (take) begin
          ack <= 1'b0;
          pst <= P_IDLE;
        end
        default: pst <= P_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) irq <= 1'b0;
    else irq <= irq_l || hreq;
  end

  // ---------------------------------------------------------------- SRAM arbiter
  typedef enum logic [1:0] { O_NONE, O_HOST, O_PUMP } own_e;
  // Justification: (reg-a) who holds the SRAM port until its ack.
  own_e own;

  wire        p_req, p_we, p_ack, h_ack;
  wire [14:0] p_addr;
  wire [23:0] p_wdata;

  always_ff @(posedge clk) begin
    if (!rst_n) own <= O_NONE;
    else if (own == O_NONE) own <= p_req ? O_PUMP : h_req ? O_HOST : O_NONE;
    else if (m_ack) own <= O_NONE;
  end

  wire op = own == O_PUMP;
  assign m_req   = op ? p_req : own == O_HOST && h_req;
  assign m_we    = op ? p_we : q_we;
  assign m_addr  = op ? p_addr : q_a[16:2];
  assign m_wdata = op ? p_wdata : q_wd[31:8];
  assign p_ack   = op && m_ack;
  assign h_ack   = own == O_HOST && m_ack;

  // ---------------------------------------------------------------- pump
  wire signed [15:0] hl, hr;

  lofi_pump #(.CLK_HZ(CLK_HZ), .HF_US(HF_US)) u_pump (
    .clk, .rst_n, .ed, .hf, .tick8k, .frame0,
    .p_req, .p_we, .p_addr, .p_wdata, .p_ack, .p_rdata(m_rdata),
    .left(hl), .right(hr), .bb0_we, .bb1_we, .bb_wd
  );

  // ---------------------------------------------------------------- audio
  lofi_mix u_mix (
    .clk, .act0, .bb0, .mmr1_0, .mmr3_0, .gr0, .ger0, .hl, .hr, .audio_l, .audio_r
  );

  wire unused = ^{addr[23:20], be, act1, gr1, ger1, mmr1_1, mmr3_1, unused_bb1};

endmodule

`default_nettype wire
