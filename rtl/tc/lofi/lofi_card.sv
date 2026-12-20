// The LoFi card (lofi_slot_dsp) in a TURBOchannel slot of the clk domain,
// the card itself on its own clock, clk_card (CARD_HZ, the DSP's clock).
//
// Slot side (clk): the slot port (req held until ack, ack held until
// take), the option ROM, the crossing. The ROM (2 KB, byte lane 0 at
// stride 4, repeated every 128 KB of the ROM's 256 KB) is here, in block
// RAM: lofi_rom.hex unless an image is loaded (ld_load, ld_wr bytes at
// ld_addr); it is answered without crossing.
//
// Crossings, all asynchronous (the SDC bounds the data paths, see there):
//   - an access: the slot side holds the access in s_* and toggles rq_t;
//     the card side sees the toggle through two flops, presents the
//     access to the card, keeps its read data in c_rd and toggles ak_t
//     when the card acks; the slot side sees ak_t through two flops and
//     acks from c_rd. s_* and c_rd hold until the other side has taken
//     them (the next toggle comes only after).
//   - audio: the card side holds a sample pair in a_hold and toggles
//     a_rq_t; the slot side takes it into audio_l/r and toggles a_ak_t
//     back; the card side then holds the next pair.
//   - levels through two flops: rst_n and clr (from registers here) to
//     the card, the card's irq (a register there) back.
// fitted low keeps the card reset (clr) and its irq and audio at 0; the
// slot sends no access then.
`default_nettype none

`ifndef LOFI_HEX_DIR
`define LOFI_HEX_DIR "rtl/tc/lofi/"
`endif

module lofi_card #(
  parameter int CARD_HZ = 27000000
) (
  input  logic        clk,
  input  logic        clk_card,
  input  logic        rst_n,        // clk domain
  input  logic        fitted,       // quasi-static
  input  logic        clr,          // system reset: CSR cleared

  input  logic        req,
  input  logic        we,
  input  logic [23:2] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,
  output logic        irq,

  input  logic        ld_load,
  input  logic        ld_wr,
  input  logic [10:0] ld_addr,
  input  logic [7:0]  ld_data,

  output logic signed [15:0] audio_l,
  output logic signed [15:0] audio_r
);

  typedef enum logic [1:0] { S_IDLE, S_ROM, S_WAIT, S_ACK } sst_e;

  // ================================================================ clk
  // ---------------------------------------------------------------- ROM
  // Justification: (reg-b) the ROM's registered read and whether the
  // address is past the image.
  (* ramstyle = "M10K" *) logic [7:0] rom [2048];
  initial $readmemh({`LOFI_HEX_DIR, "lofi_rom.hex"}, rom);
  logic [7:0] rom_q;
  logic       rom_hi;
  always_ff @(posedge clk) begin
    if (ld_load && ld_wr) rom[ld_addr] <= ld_data;
  end
  always_ff @(posedge clk) begin
    rom_q  <= rom[addr[12:2]];
    rom_hi <= addr[16:13] != 4'd0;
  end

  // ---------------------------------------------------------------- slot
  // Justification: (reg-a) the slot FSM; s_* the access held for the
  // card (crossing payload); rq_t and ak_seen the handshake.
  sst_e        sst;
  logic        s_we;
  logic [23:2] s_a;
  logic [3:0]  s_be;
  logic [31:0] s_wd;
  logic        rq_t, ak_seen;
  logic        ak_s;
  logic [31:0] c_rd;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sst     <= S_IDLE;
      ack     <= 1'b0;
      rq_t    <= 1'b0;
      ak_seen <= 1'b0;
    end else begin
      unique case (sst)
        S_IDLE: if (req) begin
          if (addr[19:18] == 2'b00) sst <= S_ROM;
          else begin
            rq_t <= !rq_t;
            sst  <= S_WAIT;
          end
        end
        S_ROM: begin
          ack <= 1'b1;
          sst <= S_ACK;
        end
        S_WAIT: if (ak_s != ak_seen) begin
          ak_seen <= ak_s;
          ack     <= 1'b1;
          sst     <= S_ACK;
        end
        S_ACK: if (take) begin
          ack <= 1'b0;
          sst <= S_IDLE;
        end
        default: sst <= S_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (sst == S_IDLE && req) begin
      s_we <= we;
      s_a  <= addr;
      s_be <= be;
      s_wd <= wdata;
    end
  end

  always_ff @(posedge clk) begin
    if (sst == S_ROM) rdata <= {24'd0, rom_hi || s_we ? 8'h00 : rom_q};
    else if (sst == S_WAIT && ak_s != ak_seen) rdata <= c_rd;
  end

  // Justification: (reg-a) the card's reset and clear as the slot side
  // drives them (crossing sources).
  logic k_rst_n, k_clr;
  always_ff @(posedge clk) begin
    k_rst_n <= rst_n;
    k_clr   <= clr || !fitted;
  end

  // ---------------------------------------------------------------- audio, irq in
  // Justification: (reg-a) the audio handshake's toggle back.
  logic               a_ak_t, a_rq_s, c_irq_s, a_rq_t;
  logic signed [15:0] a_l, a_r;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      a_ak_t  <= 1'b0;
      audio_l <= 16'sd0;
      audio_r <= 16'sd0;
      irq     <= 1'b0;
    end else begin
      if (a_rq_s != a_ak_t) begin
        a_ak_t  <= a_rq_s;
        audio_l <= fitted ? a_l : 16'sd0;
        audio_r <= fitted ? a_r : 16'sd0;
      end
      irq <= c_irq_s && fitted;
    end
  end

  // ================================================================ clk_card
  logic c_rst_n, c_clr, rq_s, a_ak_s;
  lofi_sync u_s_rst (.clk(clk_card), .d(k_rst_n), .q(c_rst_n));
  lofi_sync u_s_clr (.clk(clk_card), .d(k_clr),   .q(c_clr));
  lofi_sync u_s_rq  (.clk(clk_card), .d(rq_t),    .q(rq_s));
  lofi_sync u_s_aak (.clk(clk_card), .d(a_ak_t),  .q(a_ak_s));

  // Justification: (reg-a) the access as presented to the card, the
  // toggle seen, the read data held for the slot side and the ack toggle.
  logic c_req, rq_seen, ak_t;
  wire  c_ack;
  wire [31:0] c_rdata;
  always_ff @(posedge clk_card) begin
    if (!c_rst_n) begin
      c_req   <= 1'b0;
      rq_seen <= 1'b0;
      ak_t    <= 1'b0;
    end else begin
      if (rq_s != rq_seen) begin
        rq_seen <= rq_s;
        c_req   <= 1'b1;
      end else if (c_ack) begin
        c_req <= 1'b0;
        ak_t  <= !ak_t;
      end
    end
  end
  always_ff @(posedge clk_card) if (c_ack) c_rd <= c_rdata;

  wire c_irq;
  wire signed [15:0] c_l, c_r;

  lofi_slot_dsp #(.CLK_HZ(CARD_HZ), .ROM(1'b0)) u_card (
    .clk(clk_card), .rst_n(c_rst_n), .clr(c_clr),
    .req(c_req), .we(s_we), .addr(s_a), .be(s_be), .wdata(s_wd), .take(1'b1),
    .ack(c_ack), .rdata(c_rdata), .irq(c_irq),
    .audio_l(c_l), .audio_r(c_r)
  );

  // Justification: (reg-a) the sample pair held for the slot side and
  // its toggle.
  always_ff @(posedge clk_card) begin
    if (!c_rst_n) begin
      a_rq_t <= 1'b0;
    end else begin
      if (a_ak_s == a_rq_t) begin
        a_l    <= c_l;
        a_r    <= c_r;
        a_rq_t <= !a_rq_t;
      end
    end
  end

  lofi_sync u_s_ak  (.clk(clk), .d(ak_t),    .q(ak_s));
  lofi_sync u_s_arq (.clk(clk), .d(a_rq_t),  .q(a_rq_s));
  lofi_sync u_s_irq (.clk(clk), .d(c_irq),   .q(c_irq_s));

endmodule

`default_nettype wire
