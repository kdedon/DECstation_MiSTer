// AV01B-AA "LoFi" (DECaudio) TURBOchannel option with its DSP56001: the
// same 4 MB slot as lofi_slot, the DSP running the host's firmware from
// the shared SRAM. One clock: clk is the card's 27 MHz (the DSP's clock).
// clr (a system reset) clears the CSR, so the DSP and the codecs stop;
// an access in progress still completes. With ROM = 0 the option ROM is
// outside and its addresses read 0 here.
//
// Slot map, CSR, host port registers, codecs, irq and audio as lofi_slot,
// except:
//   - The host port is the DSP's (all eight registers; receive and
//     transmit work). ED low holds the DSP and its host port in reset.
//   - The SRAM (32K x 24, block RAM) is inside the DSP; the host reaches
//     it in a clock the DSP leaves a RAM port idle, so there is no SRAM
//     port on this module.
//   - The CSR's field 0 (codec address) is stored and reads nowhere.
//   - A codec frame sets the codec's IR bit 4 whether or not the DSP runs.
//   - The codecs are am79c30a, one 48 kHz tick for both; codec 0 is heard
//     on both channels, codec 1 is not.
//
// The DSP's view (Y space; data in bits 23:0, the slot's bits 31:8):
//   Y:$E800-$EFFF  CSR: read as the slot's bits 31:8; written as fields
//                  (bits 23:20 field, 19:16 value), ED and gain control
//                  excepted.
//   Y:$F000-$F7FF  option (reads 0).  Y:$E000-$E7FF reads 0.
//   Y:$F800-$FFFF  codec 0 (bit 3 = 0) or 1: the register the CSR's codec
//                  address selects; register 5 is Bb (a write is the next
//                  frame's play byte, a read silence, FF). Byte in bits 7:0.
//   IRQA           codec 0 or 1 frame interrupt pending (cleared by
//                  reading the codec's IR).
//   SSI            two 16-bit slots per 44.1 kHz frame (an NCO for the
//                  DAC's clock), the frame sync with the first; the word
//                  sent in the second slot is the left sample, in the
//                  first the right. Receive data are 0.
`default_nettype none

`ifndef LOFI_HEX_DIR
`define LOFI_HEX_DIR "rtl/tc/lofi/"
`endif

module lofi_slot_dsp #(
  parameter int CLK_HZ = 27000000,
  parameter bit ROM    = 1'b1
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clr,

  input  logic        req,
  input  logic        we,
  input  logic [23:2] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,
  output logic        irq,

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
  logic [7:0] rom_q;
  logic       rom_hi;
  generate if (ROM) begin : g_rom
    (* ramstyle = "M10K" *) logic [7:0] rom [512];
    initial $readmemh({`LOFI_HEX_DIR, "lofi_rom.hex"}, rom);
    always_ff @(posedge clk) begin
      rom_q  <= rom[addr[10:2]];
      rom_hi <= addr[16:11] != 6'd0;
    end
  end else begin : g_norom
    assign rom_q  = 8'h00;
    assign rom_hi = 1'b1;
  end endgenerate

  // Justification: (reg-a) the CSR's stored fields and the latched
  // frame interrupt.
  logic hs, ea, ed, dm, ef, et, irq_l;
  logic [2:0] caddr;

  // ---------------------------------------------------------------- DSP
  wire        dsp_rst = !rst_n || !ed;
  wire        running, run_start, boot_we;
  wire  [9:0] boot_pos;
  wire  [8:0] boot_addr;
  wire [23:0] boot_data;
  wire        perx_rd, perx_wr, pery_rd, pery_wr;
  wire  [5:0] perx_addr;
  wire [12:0] pery_addr;
  wire [23:0] perx_wdata, perx_rdata, pery_wdata;
  wire        soft_reset, hc_ack, retire;
  wire        int_host_rcv, int_host_trx, int_host_cmd, int_ssi_rcv, int_ssi_trx;
  wire        msk_host_rcv, msk_host_trx, msk_host_cmd, msk_ssi_rcv, msk_ssi_trx;
  wire [23:0] ipr;
  wire  [4:0] hc_vector;
  wire        hst_ack;
  wire [23:0] hst_rd;
  wire        irqa;
  logic [23:0] pery_q;

  dsp56k_core u_core (
    .clk, .rst(dsp_rst),
    .run(running), .run_start, .boot_pos, .boot_we, .boot_addr, .boot_data,
    .perx_rd, .perx_wr, .perx_addr, .perx_wdata, .perx_rdata,
    .pery_rd, .pery_wr, .pery_addr, .pery_wdata, .pery_rdata(pery_q),
    .per_soft_reset(soft_reset),
    .int_host_rcv, .int_host_trx, .int_host_cmd, .int_ssi_rcv, .int_ssi_trx,
    .msk_host_rcv, .msk_host_trx, .msk_host_cmd, .msk_ssi_rcv, .msk_ssi_trx,
    .ipr, .hc_vector, .hc_ack, .retire,
    .start_direct(1'b1), .irqa,
    .hst_req(h_req), .hst_we(q_we), .hst_addr(q_a[16:2]), .hst_wd(q_wd[31:8]),
    .hst_ack, .hst_rd
  );

  // Host port: register a<11:9>, written with a<12> = 0, read with a<12> = 1.
  wire        busy    = pst == P_BUSY;
  wire [2:0]  hreg    = q_a[11:9];
  wire        host_go = busy && unit == U_HOST && (q_we ? !q_a[12] : q_a[12]);
  wire [15:0] hp_dout;
  wire        hreq, hp_ack, ssi_tx_valid, ssi_hs_play_req;
  wire [7:0]  hp_ivr;
  wire [15:0] ssi_tx_data;
  wire [23:0] unused_pery_rdata;
  logic       ssi_stb, ssi_frame;

  dsp_periph u_periph (
    .clk, .rst(dsp_rst), .start_direct(1'b1),
    .bus_cs(host_go), .bus_stb(host_go), .bus_we(q_we), .bus_addr(hreg[2:1]),
    .bus_uds(!hreg[0]), .bus_lds(hreg[0]), .bus_din({q_wd[7:0], q_wd[7:0]}),
    .bus_dout(hp_dout), .bus_ack(hp_ack), .hreq, .ivr(hp_ivr),
    .running, .run_start, .boot_pos, .boot_we, .boot_addr, .boot_data,
    .perx_rd, .perx_wr, .perx_addr, .perx_wdata, .perx_rdata,
    .pery_rd(1'b0), .pery_wr(1'b0), .pery_addr(6'd0), .pery_wdata(24'd0),
    .pery_rdata(unused_pery_rdata),
    .soft_reset, .hc_ack,
    .int_host_rcv, .int_host_trx, .int_host_cmd, .int_ssi_rcv, .int_ssi_trx,
    .msk_host_rcv, .msk_host_trx, .msk_host_cmd, .msk_ssi_rcv, .msk_ssi_trx,
    .ipr_out(ipr), .hc_vector,
    .ssi_slot_stb(ssi_stb), .ssi_tx_en(1'b1), .ssi_frame, .ssi_rx_en(1'b1),
    .ssi_rx_frame(ssi_frame), .ssi_rx_data(16'd0), .ssi_tx_data, .ssi_tx_valid,
    .ssi_hs_play_req
  );
  wire [7:0] host_rd = hreg[0] ? hp_dout[7:0] : hp_dout[15:8];

  // ---------------------------------------------------------------- CSR
  wire csr_w   = busy && unit == U_CSR && q_we;
  wire csr_r   = busy && unit == U_CSR && !q_we;

  // DSP Y I/O: CSR at $E800, codecs at $F800 (pery_addr = address 12:0).
  wire d_csr = pery_addr[12:11] == 2'b01;
  wire d_cod = pery_addr[12:11] == 2'b11;
  wire d_csr_w = pery_wr && d_csr;

  wire frame0, frame1, pend0, pend1;

  always_ff @(posedge clk) begin
    if (!rst_n || clr) begin
      {hs, ea, ed, dm, ef, et} <= 6'd0;
      caddr <= 3'd0;
    end else begin
      if (csr_w) begin
        unique case (q_wd[31:28])
          4'd0: caddr <= q_wd[26:24];
          4'd1: hs <= q_wd[24];
          4'd2: ea <= q_wd[24];
          4'd3: ed <= q_wd[24];
          4'd4: dm <= q_wd[24];
          4'd5: {et, ef} <= q_wd[25:24];
          default: ;
        endcase
      end
      if (d_csr_w) begin
        unique case (pery_wdata[23:20])
          4'd0: caddr <= pery_wdata[18:16];
          4'd1: hs <= pery_wdata[16];
          4'd2: ea <= pery_wdata[16];
          4'd4: dm <= pery_wdata[16];
          4'd5: {et, ef} <= pery_wdata[17:16];
          default: ;
        endcase
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n || clr) irq_l <= 1'b0;
    else if (ef && (frame0 || frame1)) irq_l <= 1'b1;
    else if (csr_r) irq_l <= 1'b0;
  end

  wire [31:0] csr_rd = {~pend1, ~pend0, ef, et, 8'h00, ~hreq, 1'b1, dm, ea, hs, ed, 14'd0};

  // ---------------------------------------------------------------- codecs
  // The DSP's access (one clock) goes first; the host's waits for it, and
  // for the end of a codec's reset.
  wire        c_busy0, c_busy1;
  wire        d_sel  = (pery_rd || pery_wr) && d_cod;
  wire        h_sel  = busy && unit == U_COD && !d_sel && !c_busy0 && !c_busy1;
  wire        c_sel  = d_sel || h_sel;
  wire        c_we   = d_sel ? pery_wr : q_we;
  wire [2:0]  c_rsel = d_sel ? caddr : q_a[4:2];
  wire [7:0]  c_wd   = d_sel ? pery_wdata[7:0] : q_wd[15:8];
  wire        c_one  = d_sel ? pery_addr[3] : q_a[5];
  wire [7:0]  c_rd0, c_rd1;
  wire signed [15:0] c_audio0, c_audio1;

  // 48 kHz, and every sixth tick a frame.
  // Justification: (reg-a) the tick's place in the frame.
  wire        tick48;
  logic [2:0] c_ph;
  wire        c_first = c_ph == 3'd5;
  lofi_nco #(.CLK_HZ(CLK_HZ), .RATE(48000)) u_nco_c (.clk, .rst_n, .tick(tick48));
  always_ff @(posedge clk) begin
    if (!rst_n) c_ph <= 3'd0;
    else if (tick48) c_ph <= c_first ? 3'd0 : c_ph + 3'd1;
  end

  wire c_rst = !rst_n || !ea;
  am79c30a u_dsc0 (
    .clk, .rst(c_rst),
    .sel(c_sel && !c_one), .we(c_we), .a(c_rsel), .d(c_wd), .rd(c_rd0), .busy(c_busy0),
    .tick48, .first(c_first), .ev(frame0), .irq(pend0), .audio(c_audio0)
  );
  am79c30a u_dsc1 (
    .clk, .rst(c_rst),
    .sel(c_sel && c_one), .we(c_we), .a(c_rsel), .d(c_wd), .rd(c_rd1), .busy(c_busy1),
    .tick48, .first(c_first), .ev(frame1), .irq(pend1), .audio(c_audio1)
  );

  assign irqa = pend0 || pend1;

  // DSP Y I/O read data, the clock after the access.
  always_ff @(posedge clk) begin
    if (d_csr) pery_q <= csr_rd[31:8];
    else if (d_cod) pery_q <= {16'd0, pery_addr[3] ? c_rd1 : c_rd0};
    else pery_q <= 24'd0;
  end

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
        P_BUSY: if (unit != U_COD || h_sel) begin
          unique case (unit)
            U_ROM:  rdata <= {24'd0, rom_hi ? 8'h00 : rom_q};
            U_HOST: rdata <= {24'd0, host_go && !q_we ? host_rd : 8'h00};
            U_CSR:  rdata <= csr_rd;
            U_COD:  rdata <= {16'd0, q_a[5] ? c_rd1 : c_rd0, 8'd0};
            default: rdata <= 32'd0;
          endcase
          ack <= 1'b1;
          pst <= P_ACK;
        end
        P_MEM: if (hst_ack) begin
          h_req <= 1'b0;
          rdata <= {hst_rd, 8'd0};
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

  // ---------------------------------------------------------------- SSI
  // Justification: (reg-a) the slot strobe's frame phase and the two
  // samples last sent.
  wire slot_tick;
  lofi_nco #(.CLK_HZ(CLK_HZ), .RATE(88200)) u_nco_s (.clk, .rst_n, .tick(slot_tick));

  logic signed [15:0] hl, hr;
  always_ff @(posedge clk) begin
    if (!rst_n) ssi_frame <= 1'b1;
    else if (slot_tick) ssi_frame <= !ssi_frame;
  end
  assign ssi_stb = slot_tick;

  always_ff @(posedge clk) begin
    if (dsp_rst) begin
      hl <= 16'sd0;
      hr <= 16'sd0;
    end else if (ssi_stb) begin
      if (ssi_frame) hr <= ssi_tx_data;
      else hl <= ssi_tx_data;
    end
  end

  // ---------------------------------------------------------------- audio
  function automatic logic signed [15:0] add(input logic signed [15:0] h);
    logic signed [16:0] t;
    t = 17'(h) + 17'(c_audio0);
    return t[16] == t[15] ? t[15:0] : {t[16], {15{!t[16]}}};
  endfunction
  always_ff @(posedge clk) begin
    audio_l <= add(hl);
    audio_r <= add(hr);
  end

  wire unused = ^{addr[23:20], be, c_audio1, retire,
                  hp_ack, hp_ivr, ssi_tx_valid, ssi_hs_play_req, unused_pery_rdata,
                  pery_addr[10:4], pery_addr[2:0], pery_wdata[19], pery_wdata[15:8], hs, dm, et};

endmodule

`default_nettype wire
