// KN02-BA board bus: decodes each CPU bus transaction (kmin_pkg) and serves it.
//   memory   to the memory port (r3000_bus_ce contract), from the ce period
//            in which the CPU asks, with the CPU's payload until it is
//            latched; mem_take tells the port when an ack is taken
//   ROM      the boot ROM image in the aux area of the memory port
//            (address bit 29 set; kmin_pkg aux_word); RAM is bit 29 clear,
//            bits 28:2 the linear word (bank * bank size + offset)
//   no bank  a memory bank not fitted reads 0, writes are lost
//   MER, MSR, CPU ASIC registers: here
//   slots    the io_* port (TURBOchannel slots 0-2 and the system slot), one
//            request per word, held until io_ack; io_berr ends it in error
//   timeout  an empty slot or unmapped address after BERR_CLKS ce clocks
//            (the CPU ASIC's timeout): a read gets a bus error, a write sets
//            the timeout interrupt (CPU ASIC +0xC, IOASIC SIR bit 12); both
//            latch the address in the error address register
// A slot whose io_fitted bit is clear times out.
//
// The CPU may be reset at any time. Every transaction runs from the
// payload latched at its start, so one the CPU drops by being reset is
// finished here without acking the CPU (orphan), and the next one waits for
// it. The memory port never sees a request withdrawn; this block and the
// memory port reset only with the board (rst_n).
//
// MER: 16:14 stored, 13 reads MSR bit 13, byte lane errors 11:8 read 0 (no
// parity). MSR: bit 13 (16 MB stride) stored. CPU ASIC: +0 timeout
// configuration and +8 boot register stored as written, +4 error address
// (bits 28:2), +C bit 0 timeout interrupt pending, cleared by any write.
//
// KN02 (kn02 high; kmin_pkg decode_kn02): ram_banks modules of 32 MB
// (ram_bank16) or 8 MB; the option buffers and ROMs of slots 5 and 6 are
// in the aux area too. The KN02 registers are here:
//   CSR     7:0 IOINT (k2_ioint) read, LEDs written; 23:8 stored; 24
//           NRMMOD and 26 PRSVNVR read 1, 25 REFEVEN toggles; k2_irq is
//           IOINT & IOINTEN (23:16)
//   ERRADR  31 valid, 30 CPU, 29 write, 28 ECC error, 26:0 word address;
//           latched by a timeout or the power-up word when not valid,
//           cleared by any write; k2_err while valid
//   CHKSYN  the check bits (kmin_pkg kn02_ecc) of the last memory word read,
//           even words in 15:8 (15 valid), odd in 31:24; held while ERRADR
//           is valid, cleared by any write
// Memory keeps no check bits. A write with CSR DIAGGEN stores the
// diagnostic latch (the low 7 bits of the last write without DIAGGEN) as
// its check bits; this keeps only their difference from the data's low 7
// bits, for all words alike, and a read with DIAGCHK after such a write
// reports the data's low bits with that difference. The PROM's 7/mem and
// 7/prcache read back each word with the latch it was written with.
// KN01 (kn01 high; kmin_pkg decode_kn01): ram_banks banks of 4 MB; the
// DZ and the RTC go to the io_* port at the KN02's addresses (slot 7
// +0x200000, +0x280000), so the system slot serves them as the KN02's;
// the LANCE at the KN02's (slot 6 +0x100000). VRAM, the plane mask, the
// PCC and the VDAC go to slot 0 (kn01_fb): offset 0x000000 plane mask,
// 0x100000 PCC, 0x200000 VDAC, 0xC00000 VRAM (1 MB).
// The boot ROM and the LANCE's and SII's buffers are in the aux area's
// second MB (kmin_pkg aux_word_kn01).
//   CSR     (0x1E000000, 16 bits) 15 MNFMOD from K1_SENSE; 12 CRSRTST,
//           11 MONO, 9 VINT and 2:0 the VDAC comparators from the frame
//           buffer (k1_fb); 14 STATUS, 13 PARDIS, 8 TXDIS stored (k2c
//           15:8); 10 MEMERR set by a write error, cleared by a 1 written
//           or by reading ERRADR; a 1 written to 9 clears VINT
//           (k1_vint_clr); 7:0 LEDs, written only
//   ERRADR  (0x17000000) the address of the last write error, its byte
//           lane in 1:0 (MAME kn01); read only (a write is a write error)
// A write that times out sets MEMERR; MEMERR or VINT is Int4 (k1_int4). A
// read that times out is a bus error.
// The power-up word: until the word at 0x40000 is written after power-up
// (or after running as the 3MIN), reading it with CSR DIAGCHK clear is an
// ECC error (bus error, ERRADR).
`default_nettype none

module kmin_bus
  import kmin_pkg::*;
#(
  parameter int          BERR_CLKS = 64,
  parameter logic [15:0] K1_SENSE  = 16'h8000   // KN01 CSR: MNFMOD (no jumper)
) (
  input  logic            clk,
  input  logic            en,           // clock enable for every register
  input  logic            rst_n,
  input  logic [3:0]      ram_banks,    // banks fitted, 1..8
  input  logic            ram_bank16,   // 16 MB banks (else 4 MB)
  input  logic [2:0]      io_fitted,    // option slots 0-2 with a card
  input  logic            kn02,         // the KN02 (5000/200), else the KN02-BA
  input  logic            kn01,         // the KN01 (3100); kn02 low
  input  logic            mem_pace,     // KN02, KN01: RAM answers no sooner than the board's
  input  logic [7:0]      k2_ioint,     // KN02 CSR IOINT
  input  logic [5:0]      k1_fb,        // KN01 CSR CRSRTST, VINT, MONO, VBGTRG, VRGTRG, VRGTRB

  // CPU
  input  logic            bus_req,
  input  logic            bus_we,
  input  logic [31:2]     bus_paddr,
  input  logic [3:0]      bus_be,
  input  logic [31:0]     bus_wdata,
  input  logic [5:0]      bus_burst,
  output logic            bus_ack,
  output logic            bus_last,
  output logic [31:0]     bus_rdata,
  output logic            bus_berr,

  // memory (r3000_bus_ce contract)
  output logic            ram_req,
  output logic            ram_we,
  output logic [29:2]     ram_addr,       // bit 29: the aux area
  output logic [3:0]      ram_be,
  output logic [31:0]     ram_wdata,
  output logic [5:0]      ram_burst,
  output logic            ram_take,       // ram_ack is taken on this ce clock
  output logic            busy,           // a transaction is under way
  input  logic            ram_ack,
  input  logic            ram_last,
  input  logic [31:0]     ram_rdata,

  // slots
  output logic            io_req,
  output region_e         io_rg,
  output logic            io_we,
  output logic [31:2]     io_addr,
  output logic [23:2]     io_addr_tc0,    // io_addr, good only in slot 0's accesses
  output logic [3:0]      io_be,
  output logic [31:0]     io_wdata,
  input  logic            io_ack,
  input  logic [31:0]     io_rdata,
  input  logic            io_berr,

  output logic            msr16,          // MSR bit 13
  output logic            timeout_irq,    // to IOASIC SIR bit 12
  output logic            k2_irq,         // KN02 Int0: IOINT & IOINTEN
  output logic            k2_err,         // KN02 Int3: ERRADR valid
  output logic [15:0]     k2_csr,         // KN02 CSR 15:8 as stored, LEDs
  output logic            dz_txdis,       // the DZ's transmitters off (CSR TXDIS)
  output logic            dz_baud38,      // KN02 CSR BAUD38
  output logic            k1_int4,        // KN01 Int4: MEMERR or VINT
  output logic            k1_vint_clr,    // KN01 CSR: a 1 written to VINT (one clock)
  // the registers as they read, for the debug overlay
  output logic [31:0]     dbg_mer,
  output logic [31:0]     dbg_aer,
  output logic [31:0]     dbg_cnfg,
  output logic [31:0]     dbg_boot
);

  localparam int TW = $clog2(BERR_CLKS + 1);

  // Justification: (reg-d) the transaction being served: act, its region,
  // word address, words left, write payload, phase and bus timer; orphan
  // marks one the CPU dropped.
  logic          act, orphan, ph, gap;
  region_e       rg_q, rg;
  logic [31:2]   beat;
  logic [5:0]    left;
  logic          we_q;
  logic [3:0]    be_q;
  logic [31:0]   wdata_q;
  logic [TW-1:0] tmr;

  // Justification: (reg-a) MER, MSR and the CPU ASIC registers.
  logic [16:14]  mer;
  logic [31:0]   cnfg, boot;
  logic [28:2]   aer;
  logic          tmo;

  // Justification: (reg-a) the KN02 CSR, ERRADR, CHKSYN, LEDs, the
  // power-up word's flag, REFEVEN and the word of a read burst.
  logic [23:8]   k2c;
  logic [7:0]    k2leds;
  logic [31:0]   erradr, chksyn;
  logic          pw, refev, cw;
  // Justification: (reg-a) the diagnostic latch, the stored difference
  // and whether a DIAGGEN write has set it.
  logic [6:0]    dlat, ddif;
  logic          dgen;
  // Justification: (reg-a) the KN01 CSR's MEMERR.
  logic          k1_memerr;
  logic [15:0]   k1csr;

  logic          start, is_ram, ram_now, wdone, wberr, lack_q, llast_q, lberr_q, reg_wr, err;
  logic [31:0]   wrd, lrdata_q, k2rd;
  logic [28:2]   lin_now;

  assign lin_now = kn01 ? {4'd0, bus_paddr[24:2]}
                 : kn02 ? ram_word_kn02(bus_paddr[28:2], k2c[10], ram_bank16)
                        : {2'b00, ram_word(bus_paddr[26:2], msr16, ram_bank16)};

  // the region by address alone; the cases below change it only to one
  // without a memory request, so the memory address can follow rg_map
  region_e rg_map;
  assign rg_map = kn01 ? decode_kn01(bus_paddr[31:22], ram_banks)
                : kn02 ? decode_kn02(bus_paddr[31:9], ram_banks, k2c[10])
                       : decode(bus_paddr[31:18], ram_banks, msr16);

  // the power-up word (linear word 0x10000) from the address bits, not
  // through lin_now; rg_map RAM is assumed
  logic pw_at, ecc_now;
  assign pw_at   = bus_paddr[22:2] == 21'h10000 &&
                   (k2c[10] ? bus_paddr[28:25] == 4'd0 && (!ram_bank16 || bus_paddr[24:23] == 2'd0)
                            : bus_paddr[26:23] == 4'd0);
  assign ecc_now = kn02 && !bus_we && pw && !k2c[15] && pw_at;

  always_comb begin
    rg = rg_map;
    if (rg == RG_RAM && ecc_now)                 rg = RG_ECCERR;
    if (rg == RG_ROM && bus_we)                  rg = RG_NONE;
    if (rg == RG_K1REG && bus_we && !bus_paddr[27]) rg = RG_NONE;   // KN01 ERRADR
    if (rg == RG_TC0 && !io_fitted[0])           rg = RG_NONE;
    if (rg == RG_TC1 && !io_fitted[1])           rg = RG_NONE;
    if (rg == RG_TC2 && !io_fitted[2])           rg = RG_NONE;
    // KN01: a read of a bank not fitted, parity off (CSR PARDIS), floats
    // (all ones); with parity on it is a parity error (bus error)
    if (kn01 && rg == RG_NONE && bus_paddr[31:28] == 4'd0 && !bus_we && k2c[13])
      rg = RG_NOMEM;
  end

  assign is_ram = rg_q == RG_RAM || rg_q == RG_ROM || rg_q == RG_BUF;

  // The board's memory time: a RAM transaction's first ack comes no sooner
  // than this many en clocks after its request. KN02: a write of part of a
  // word 11, a read 10 (4 words in 13); a word write keeps the SDRAM's time
  // (the board writes runs of words in page mode, through a 6-deep buffer).
  // KN01: a write 6, a read 5.
  // Justification: (reg-a) clocks left of the current transaction's time.
  logic [3:0] hold_q, hold_d;
  logic       mem_ok;
  always_comb begin
    hold_d = 4'd0;
    if (mem_pace && rg_map == RG_RAM) begin
      if (kn01)      hold_d = bus_we ? 4'd6 : 4'd5;
      else if (kn02) hold_d = !bus_we ? 4'd10 : bus_be == 4'hF ? 4'd0 : 4'd11;
    end
  end
  always_ff @(posedge clk) if (en) begin
    if (start)               hold_q <= hold_d;
    else if (hold_q > 4'd2)  hold_q <= hold_q - 4'd1;
  end
  assign mem_ok = hold_q <= 4'd2;
  assign start  = bus_req && !act && !bus_ack && !gap;

  // the word being served completes this cycle
  always_comb begin
    wdone = 1'b0;
    wberr = 1'b0;
    wrd   = 32'd0;
    unique case (rg_q)
      RG_RAM, RG_ROM, RG_BUF: ;
      RG_NOMEM:  begin wdone = ph; wrd = {32{kn01 && beat[27:22] != 6'h3F}}; end
      RG_K2REG:  begin wdone = ph; wrd = k2rd; end
      RG_K1REG:  begin wdone = ph; wrd = beat[27] ? {16'd0, k1csr} : erradr; end
      RG_ECCERR: begin wdone = ph; wberr = 1'b1; end
      RG_MER:    begin wdone = ph; wrd = {15'd0, mer, msr16, 13'd0}; end
      RG_MSR:    begin wdone = ph; wrd = {18'd0, msr16, 13'd0}; end
      RG_CREG:   begin
                   wdone = ph;
                   unique case (beat[3:2])
                     2'd0:    wrd = cnfg;
                     2'd1:    wrd = {3'd0, aer, 2'd0};
                     2'd2:    wrd = boot;
                     default: wrd = {31'd0, tmo};
                   endcase
                 end
      RG_NONE:   begin wdone = ph && tmr == '0; wberr = 1'b1; end
      default:   begin wdone = ph && io_ack; wrd = io_rdata; wberr = io_berr; end
    endcase
    wdone = wdone && act;
  end

  // A transaction the CPU dropped may end with the CPU's next request
  // already waiting; gap keeps the memory request down for a ce period in
  // between, so that the memory port sees them as two.
  logic fin;
  assign fin = act && (is_ram ? ram_ack && ram_last && mem_ok : wdone && (left == 6'd1 || wberr));

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      act    <= 1'b0;
      orphan <= 1'b0;
      gap    <= 1'b0;
    end else if (start) begin
      act    <= 1'b1;
      orphan <= 1'b0;
      gap    <= 1'b0;
    end else begin
      if (fin) act <= 1'b0;
      if (act && !bus_req) orphan <= 1'b1;
      gap <= fin && (orphan || !bus_req);
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (start) begin
      rg_q    <= rg;
      beat    <= bus_paddr;
      left    <= (bus_we || bus_burst == 6'd0) ? 6'd1 : bus_burst;
      we_q    <= bus_we;
      be_q    <= bus_be;
      wdata_q <= bus_wdata;
      ph      <= 1'b0;
      tmr     <= TW'(BERR_CLKS);
    end else begin
      ph <= !wdone;
      if (wdone) begin
        beat <= beat + 30'd1;
        left <= left - 6'd1;
      end
      if (ph && tmr != '0) tmr <= tmr - 1'b1;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) lack_q <= 1'b0;
    else        lack_q <= wdone;
  end

  always_ff @(posedge clk) if (en) begin
    if (wdone) begin
      llast_q  <= left == 6'd1 || wberr;
      lberr_q  <= wberr && !we_q;
      lrdata_q <= wrd;
    end
  end

  assign bus_ack   = !orphan && (is_ram ? act && ram_ack && mem_ok : lack_q);
  assign bus_last  = is_ram ? ram_last : llast_q;
  assign bus_rdata = is_ram ? ram_rdata : lrdata_q;
  assign bus_berr  = !is_ram && lberr_q;

  // memory and ROM: the CPU's payload in the ce period it asks, then the
  // latched one, held until the last ack
  logic [29:2] addr_now, addr_q;
  logic [28:2] lin_q;
  assign lin_q    = kn01 ? {4'd0, beat[24:2]}
                  : kn02 ? ram_word_kn02(beat[28:2], k2c[10], ram_bank16)
                         : {2'b00, ram_word(beat[26:2], msr16, ram_bank16)};
  // the KN01's ROM is in the aux area's second MB (bit 20)
  logic [19:2] aux_now, aux_q;
  assign aux_now  = kn01 ? aux_word_kn01(rg_map == RG_BUF, bus_paddr[25:2])
                         : aux_word(kn02, rg_map == RG_BUF, bus_paddr[23:2]);
  assign aux_q    = kn01 ? aux_word_kn01(rg_q == RG_BUF, beat[25:2])
                         : aux_word(kn02, rg_q == RG_BUF, beat[23:2]);
  assign addr_now = rg_map == RG_RAM ? {1'b0, lin_now} : {1'b1, 8'd0, kn01, aux_now};
  assign addr_q   = rg_q == RG_RAM ? {1'b0, lin_q} : {1'b1, 8'd0, kn01, aux_q};

  // rg is RAM, ROM or BUF, from rg_map
  assign ram_now   = start && ((rg_map == RG_RAM && !ecc_now) || (rg_map == RG_ROM && !bus_we) ||
                               rg_map == RG_BUF);
  assign ram_req   = (act && is_ram) || ram_now;
  assign ram_we    = act ? we_q : bus_we;
  assign ram_addr  = act ? addr_q : addr_now;
  assign ram_be    = act ? be_q : bus_be;
  assign ram_wdata = act ? wdata_q : bus_wdata;
  assign ram_burst = act ? left : (bus_we || bus_burst == 6'd0) ? 6'd1 : bus_burst;
  assign ram_take  = act && mem_ok;
  assign busy      = act;

  assign io_req   = act && ph && (rg_q == RG_SYS || rg_q == RG_TC0 || rg_q == RG_TC1 || rg_q == RG_TC2);
  assign io_rg    = rg_q;
  assign io_we    = we_q;
  // a KN02 option slot's offset as the KN02-BA's (4 MB slots); the KN01's
  // frame buffer in slot 0 (above), its
  // DZ (0x1C) and RTC (0x1D) at the KN02's (slot 7 +0x200000, +0x280000),
  // its LANCE (0x18) at the KN02's
  // (slot 6 +0x100000), its SII (0x1A) at the 53C94's (slot 5)
  assign io_addr_tc0 = kn01 ? {beat[28] ? {2'b00, beat[25:24]} : 4'hC, beat[19:2]}
                     : kn02 ? {2'b00, beat[21:2]} : beat[23:2];
  assign io_addr  = kn01 && rg_q == RG_TC0 ? {beat[31:24], io_addr_tc0}
                  : kn01 ? (beat[27:24] == 4'h8 ? {8'h1F, 2'b10, 4'h4, beat[17:2]}
                          : beat[27:24] == 4'hA ? {8'h1F, 2'b01, 4'h0, beat[17:2]}
                          : {8'h1F, 2'b11, beat[27] ? {2'b10, beat[24]} : 3'b110, beat[18:2]})
                  : kn02 && rg_q != RG_SYS ? {beat[31:24], 2'b00, beat[21:2]} : beat;
  assign io_be    = be_q;
  assign io_wdata = wdata_q;

  // ---------------------------------------------------------------- registers

  assign reg_wr = wdone && we_q && !wberr;
  assign err    = wdone && wberr;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      mer   <= '0;
      msr16 <= 1'b0;
      cnfg  <= '0;
      boot  <= '0;
      tmo   <= 1'b0;
    end else begin
      if (reg_wr && rg_q == RG_MER && be_q[2]) mer[16]    <= wdata_q[16];
      if (reg_wr && rg_q == RG_MER && be_q[1]) mer[15:14] <= wdata_q[15:14];
      if (reg_wr && rg_q == RG_MSR && be_q[1]) msr16 <= wdata_q[13];
      if (reg_wr && rg_q == RG_CREG && beat[3:2] == 2'd0) cnfg <= wdata_q;
      if (reg_wr && rg_q == RG_CREG && beat[3:2] == 2'd2) boot <= wdata_q;
      if (err && we_q && !kn02 && !kn01)                       tmo <= 1'b1;
      else if (reg_wr && rg_q == RG_CREG && beat[3:2] == 2'd3) tmo <= 1'b0;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n)   aer <= '0;
    else if (err) aer <= beat[28:2];
  end

  // ---------------------------------------------------------------- KN02

  always_comb begin
    unique case (beat[21:19])
      3'd2:    k2rd = chksyn;
      3'd3:    k2rd = erradr;
      default: k2rd = {4'd0, 1'b0, 1'b1, refev, 1'b1, k2c, k2_ioint};
    endcase
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      k2c    <= '0;
      k2leds <= '0;
      erradr <= '0;
      chksyn <= '0;
      refev  <= 1'b0;
    end else begin
      refev <= !refev;
      if (reg_wr && ((rg_q == RG_K2REG && beat[21:19] == 3'd6) || (rg_q == RG_K1REG && beat[27]))) begin
        if (be_q[0]) k2leds    <= wdata_q[7:0];
        if (be_q[1]) k2c[15:8]  <= wdata_q[15:8];
        if (be_q[2]) k2c[23:16] <= wdata_q[23:16];
      end
      if (reg_wr && rg_q == RG_K2REG && beat[21:19] == 3'd3) erradr <= '0;
      else if (kn01 && err && we_q)
        erradr <= {beat, be_q[0] ? 2'd0 : be_q[1] ? 2'd1 : be_q[2] ? 2'd2 : 2'd3};
      else if (kn02 && err && !erradr[31])
        erradr <= {1'b1, 1'b1, we_q, rg_q == RG_ECCERR, 1'b0, beat[28:2]};
      if (reg_wr && rg_q == RG_K2REG && beat[21:19] == 3'd2) chksyn <= '0;
      else if (act && rg_q == RG_RAM && !we_q && ram_ack && !erradr[31]) begin
        if (cw) chksyn[31:16] <= {1'b1, chk_rd, 8'd0};
        else    chksyn[15:0]  <= {1'b1, chk_rd, 8'd0};
      end
    end
  end

  logic [6:0] chk_rd;
  assign chk_rd = k2c[15] && dgen ? ram_rdata[6:0] ^ ddif : kn02_ecc(ram_rdata);

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || !kn02)                                    dgen <= 1'b0;
    else if (start && rg_map == RG_RAM && bus_we && bus_be[0]) begin
      if (k2c[14]) begin
        ddif <= dlat ^ bus_wdata[6:0];
        dgen <= 1'b1;
      end else
        dlat <= bus_wdata[6:0];
    end
  end

  // the word of a read: odd or even
  always_ff @(posedge clk) if (en) begin
    if (start)        cw <= bus_paddr[2];
    else if (ram_ack) cw <= !cw;
  end

  // the power-up word
  always_ff @(posedge clk) if (en) begin
    if (!rst_n || !kn02)                                       pw <= 1'b1;
    else if (start && rg_map == RG_RAM && bus_we && pw_at)          pw <= 1'b0;
  end

  // KN01 MEMERR: set by a write error, cleared by a 1 written to CSR bit
  // 10 or by reading ERRADR (Ultrix's write probe reads ERRADR only)
  always_ff @(posedge clk) if (en) begin
    if (!rst_n || !kn01)                                         k1_memerr <= 1'b0;
    else if (err && we_q)                                        k1_memerr <= 1'b1;
    else if (reg_wr && rg_q == RG_K1REG && beat[27] && be_q[1] && wdata_q[10]) k1_memerr <= 1'b0;
    else if (wdone && !we_q && rg_q == RG_K1REG && !beat[27])    k1_memerr <= 1'b0;
  end

  assign k1csr = K1_SENSE | {1'b0, k2c[14:13], k1_fb[5], k1_fb[3], k1_memerr, k1_fb[4], k2c[8],
                             5'd0, k1_fb[2:0]};

  assign k1_int4     = k1_memerr || k1_fb[4];
  assign k1_vint_clr = en && reg_wr && rg_q == RG_K1REG && beat[27] && be_q[1] && wdata_q[9];
  assign dz_txdis  = kn01 ? k2c[8] : k2c[11];
  assign dz_baud38 = !kn01 && k2c[8];
  assign k2_irq  = |(k2_ioint & k2c[23:16]);
  assign k2_err  = erradr[31];
  assign k2_csr  = {k2c[15:8], k2leds};

  assign timeout_irq = tmo;
  // as the KN02: CSR, ERRADR, CHKSYN
  // as the KN01: CSR, ERRADR
  assign dbg_mer     = kn01 ? {16'h0001, k1csr} : kn02 ? {8'h05, k2c, k2_ioint} : {15'd0, mer, msr16, 13'd0};
  assign dbg_aer     = kn01 || kn02 ? erradr : {3'd0, aer, 2'd0};
  assign dbg_cnfg    = kn02 ? chksyn : cnfg;
  assign dbg_boot    = boot;

endmodule
