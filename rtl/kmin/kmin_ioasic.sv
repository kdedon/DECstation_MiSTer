// KN02-BA system slot (IOASIC and its devices) behind the slot port: one
// access per req, done on the second clock (ack and rdata registered, held
// until take), or when the device is ready: the SCCs after 5 or 6 clocks,
// the 53C94 after 4 (a FIFO read during Initiator Command Complete waits
// for it), the RTC after its time update if one is under way. addr is the
// offset in the 4 MB system slot; sub-slots of 256 KB by addr[21:18]:
//   1 IOASIC registers, 16 bytes apart: DMA pointers (0x00-0xB0), DMA
//     buffers (0xC0-0xF0), CSR 0x100, SIR 0x110, SIMR 0x120, SCSI DMA
//     address 0x130, decode 0x160-0x190, SCSI DMA control and data
//     0x1B0-0x1D0, and the rest of 0x000-0x1F0 store as written; SCSI
//     DMAPTR 0x000, NEXTPTR 0x010, SCR 0x1B0, SDR0/1 0x1C0/0x1D0 are the
//     SCSI DMA's (below)
//   2 station address ROM, 32 bytes one per word in every lane
//   3 LANCE: RDP +0, RAP +4 (16 bits)
//   4, 6 SCC0, SCC1: +0 control B, +4 data B, +8 control A, +C data A,
//     data in bits 15:8
//   8 RTC, one register per word in lane 0
//   12 53C94, one register per word in lane 0; on the KN01 the SII
//      (kn01_sii), 16 bits, its DMA on the SCSI DMA's share of the port
// other sub-slots read 0 and ignore writes (sub-slot 0, the boot ROM, is
// the board's).
//
// CSR bits 11:8 are the active-low resets of SCC, RTC, 53C94 and LANCE
// (all held at power-up); 13 and 14 hold the SCC0 and SCC1 transmit lines
// idle; bits 7:0 drive the diagnostic LEDs (on when 0).
// SIR: bits 15:0 are the devices' lines (12 bus timeout, 9 53C94, 8 LANCE,
// 7 SCC1, 6 SCC0, 5 RTC); bits 31:16 are DMA events, cleared by writing 0
// to them: 19 SCSI pointer loaded, 18 SCSI overrun. irq is any SIR bit
// enabled in SIMR.
//
// SCSI DMA (CSR bit 17): bytes between the 53C94 and memory from the
// pointer in SCSI_DMAPTR (same format as the LANCE's) to the end of its
// 4 KB page, then on at NEXTPTR (SIR bit 19; NEXTPTR becomes all ones).
// At a page end with NEXTPTR all ones a byte waits, with SIR bit 18, until
// NEXTPTR is written. To memory, bytes are gathered into words with byte
// enables and a partial word is written when the transfer ends, so every
// byte is in memory and SCR stays 0 (the ROM copies SDR halfwords only
// when SCR says so). A transfer starting with SCR & 3 begins that many
// halfwords on; one from memory with SCR bit 2 sends the SDR bytes from
// (SCR & 3) * 2 first. The direction is the bus phase's; CSR bit 18 is
// only compared (debug). The LANCE's and the SCSI's words share the DMA
// port; the owner changes only between words.
//
// SCC DMA, channel B of each SCC (SCC0 T1/R1, SCC1 T2/R2; SCC1 B is the
// console): one character per word, bits 15:8. Transmit (CSR bit 31 / 29)
// from the pointer at 0x030 / 0x050: a word is fetched, its character
// written to WR8 when RR0 shows the transmit buffer empty, and so on to the
// end of the pointer's 4 KB page, which sets SIR bit 31 / 27 and stops
// until the pointer is written again. Receive (CSR bit 30 / 28) to the
// pointer at 0x040 / 0x060: each character in RR8 (RR0 bit 0) is stored,
// SIR bit 29 / 25 when the pointer reaches the middle of its page, 28 / 24
// at its end, where it stops until the pointer is written. One engine
// serves both SCCs through their DMA access ports.
//
// LANCE DMA: with CSR bit 16 (DMAEN_LANCE) set, the LANCE's accesses go to
// main memory (dma_*, one word, held until dma_ack) in the 128 KB at the
// LANCE DMA pointer (0x020; physical address ((p >> 3) & 0x1FFFFFFC) |
// ((p & 7) << 29)). The LANCE sees 64 KB: a single 16-bit word at LANCE
// address A is in the low half of the word at 2A; buffer data moves in
// 16-byte bursts from the start S of the buffer, each at twice the LANCE
// address of its start, so byte A is at A + S + 16 * ((A - S) / 16)
// (16 bytes of data, then 16 of gap, when S is 16-byte aligned). With bit
// 16 clear an access fails at once (the LANCE's memory error). lance_rst_n
// low also resets the LANCE (a CPU reset).
//
// SCC PCLK is clk * PCLK_NUM / PCLK_DEN (7.3728 MHz), the RTC time base
// clk * RTC_NUM / RTC_DEN (32.768 kHz).
//
// KN02 (kn02): the same devices as the KN02's, addr the offset in slots
// 5-7 (bits 23:22 1-3): slot 5 the 53C94 (+0) and the PMAZ-AA's DMA
// address register (+0x40000: bits 16:0 the buffer offset, stored as
// written); slot 6 the LANCE (+0x100000) and the station address ROM
// (+0x180000, +0x1C0000); slot 7 the DZ (kmin_dz, +0x200000) and the RTC
// (+0x280000). The DZ's and LANCE's resets follow the CPU's, LANCE DMA is on and
// SCSI DMA ready; both go to the option's buffer in the aux area (dma_aux;
// dma_pa then the aux byte address): the LANCE's address A at A in the
// PMAD-AA's buffer, the 53C94's bytes from the PMAZ-AA's DMA address on,
// wrapping in the buffer. The DZ's lines: 0 the keyboard (scc1 A), 1 the
// mouse (scc0 A), 3 the console (scc1 B); 2 idles. k2_ioint are the
// interrupts of the CSR's IOINT (DZ, LANCE, 53C94 in 7:5), rtc_irq the
// RTC's.
//
// KN01 (kn01, kn02 low): the board bus sends the KN01's DZ and RTC at the
// KN02's addresses; they and the DZ's lines are as the KN02's. A read of
// the RTC also gives the station address ROM's byte (register number mod
// 32) in byte lane 1. Its LANCE is at the KN02's address, its DMA always
// on, to the KN01's LANCE buffer in the aux area's second MB (dma_aux;
// dma_pa then 0x80000 + the offset): the LANCE's address A at offset 2A
// (each 16-bit word in the low half of its own 32-bit word, no gaps). The
// other devices stay in reset and are not addressed.
`default_nettype none

module kmin_ioasic #(
  parameter int          PCLK_NUM = 1152,
  parameter int          PCLK_DEN = 15625,
  parameter int          RTC_NUM  = 128,
  parameter int          RTC_DEN  = 390625,
  parameter logic [47:0] MAC      = 48'h08002B1770EA   // first byte first
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        kn02,
  input  logic        kn01,
  input  logic        k2_baud38,      // KN02 CSR BAUD38, TXDIS
  input  logic        k2_txdis,
  output logic [7:5]  k2_ioint,
  output logic        rtc_irq,

  input  logic        req_i,
  input  logic        we_i,
  input  logic [23:2] addr_i,
  input  logic [3:0]  be_i,
  input  logic [31:0] wdata_i,
  input  logic        take,
  output logic        ack,
  output logic [31:0] rdata,
  output logic        irq,

  input  logic        timeout_irq,
  input  logic        lance_rst_n,

  // SCSI bus to the targets (kmin_asc)
  output logic        sb_sel,
  output logic [2:0]  sb_id,
  output logic        sb_atn,
  output logic        sb_ack,
  output logic [7:0]  sb_dout,
  output logic        sb_rst,
  output logic        sb_drop,
  input  logic        sb_sel_done,
  input  logic        sb_sel_ok,
  input  logic        sb_bsy,
  input  logic        sb_req,
  input  logic [2:0]  sb_phase,
  input  logic [7:0]  sb_din,

  // debug words for the overlay
  output logic [31:0] dbg_asc_cmds,
  output logic [31:0] dbg_asc_regs,
  output logic [31:0] dbg_asc_tc,
  output logic [31:0] dbg_asc_cfg,
  output logic [31:0] dbg_asc_err,
  output logic [31:0] dbg_dma_ptr,
  output logic [31:0] dbg_dma_next,
  output logic [31:0] dbg_csr,
  output logic [31:0] dbg_sir,
  output logic [31:0] dbg_simr,
  output logic [31:0] dbg_dma,
  output logic [31:0] dbg_scc1_cnt,   // SCC1 A writes, A reads, B writes, B reads (data, CPU);
                                      // KN02: DZ line 3 characters, framing errors, parity errors, last
  output logic [31:0] dbg_scc1_last,  // last TX A, last TX B, SCC1 B RR0 (DMA poll), DMA state;
                                      // KN02: DZ line 3's last four characters
  output logic [31:0] dbg_scc_tptr,   // SCC1 transmit DMA byte address
  output logic [31:0] dbg_scc_dcnt,   // SCC1 DMA characters sent, received
  output logic [31:0] dbg_scc0_cnt,   // SCC0 as dbg_scc1_cnt
  output logic [31:0] dbg_rtc,        // RTC A, B, C (as last read), periodic flags set
  output logic [31:0] dbg_s1int,      // SCC1 A, B requests (dbg_int), 0, SCC1 interrupts
  output logic [15:0] dbg_s1arx,      // SCC1 A Rx requests

  // RTC host side: its battery-backed bytes and the time seed (kmin_rtc)
  input  logic        rtc_h_we,
  input  logic [5:0]  rtc_h_addr,
  input  logic [7:0]  rtc_h_wd,
  output logic [7:0]  rtc_h_rd,
  input  logic        rtc_h_seed,
  input  logic [47:0] rtc_h_time,
  output logic        rtc_nv_chg,

  // LANCE DMA to main memory: physical word address
  output logic        dma_req,
  output logic        dma_aux,
  output logic        dma_we,
  output logic [31:2] dma_pa,
  output logic [3:0]  dma_be,
  output logic [31:0] dma_wdata,
  input  logic        dma_ack,
  input  logic [31:0] dma_rdata,

  // LANCE network side: frames without FCS
  output logic        net_tx_valid,
  output logic [7:0]  net_tx_data,
  output logic        net_tx_last,
  output logic        net_tx_abort,
  input  logic        net_tx_ready,
  input  logic        net_rx_valid,
  input  logic [7:0]  net_rx_data,
  input  logic        net_rx_last,
  output logic        net_rx_ready,

  // serial lines, [1] channel A, [0] channel B
  input  logic [1:0]  scc0_rxd,
  output logic [1:0]  scc0_txd,
  input  logic [1:0]  scc1_rxd,
  output logic [1:0]  scc1_txd,

  output logic [7:0]  leds
);

  // ------------------------------------------------------------ time bases
  localparam int PW = $clog2(PCLK_DEN + 1);
  localparam int RW = $clog2(RTC_DEN + 1);

  // Justification: (reg-a) fractional dividers for PCLK and the RTC.
  logic [PW-1:0] pacc;
  logic [RW-1:0] racc;
  logic          pclk_rise, rtc_tick;

  assign pclk_rise = pacc >= PW'(PCLK_DEN - PCLK_NUM);
  assign rtc_tick  = racc >= RW'(RTC_DEN - RTC_NUM);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pacc <= '0;
      racc <= '0;
    end else begin
      pacc <= pclk_rise ? pacc - PW'(PCLK_DEN - PCLK_NUM) : pacc + PW'(PCLK_NUM);
      racc <= rtc_tick  ? racc - RW'(RTC_DEN - RTC_NUM)   : racc + RW'(RTC_NUM);
    end
  end

  // ------------------------------------------------------------ access
  // Justification: (reg-b) the slot request, registered whole: the bus's
  // region decode ends here. req falls with ack, so a word the bus has taken
  // is not accessed twice.
  logic        req, we;
  logic [23:2] addr;
  logic [3:0]  be;
  logic [31:0] wdata;
  always_ff @(posedge clk) begin
    req   <= rst_n && req_i && !ack;
    we    <= we_i;
    addr  <= addr_i;
    be    <= be_i;
    wdata <= wdata_i;
  end

  logic       acc, wr, dev_wait, scc0_rdy, scc1_rdy, rtc_busy, asc_rdy;
  logic [3:0] ss;
  assign acc = req && !ack;

  // the pointer register's format to a byte address (word aligned)
  /* verilator lint_off UNUSEDSIGNAL */
  function automatic logic [31:0] ptr_dec(input logic [31:0] p);
    return {p[2:0], p[31:5], 2'b00};
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  // SCC DMA (below)
  typedef enum logic [2:0] {Q_PICK, Q_FETCH, Q_POLL, Q_TX, Q_RXR, Q_RXW, Q_REST} qs_e;
  // Justification: (reg-a) engine state, the SCC served, the pointers (byte
  // addresses), done flags, the fetched character, the received one, the
  // last RR0, the SCC and memory requests, a rest between idle polls,
  // counters for the overlay; a pointer written while its character was
  // under way (q_tw, q_rw), which drops that character's step.
  qs_e         qs;
  logic        qk;
  logic [31:0] q_tptr [2];
  logic [31:0] q_rptr [2];
  logic [1:0]  q_tdone, q_rdone, q_thave, q_tw, q_rw;
  logic [7:0]  q_tb [2];
  logic [7:0]  q_rr0;
  logic [1:0]  q_sel, q_rdy;
  logic        q_we, q_dat, q_req, q_mwe, q_gack;
  logic [7:0]  q_wd;
  logic [31:2] q_pa;
  logic [31:0] q_mwd;
  logic [5:0]  q_rest;
  logic [15:0] q_sir_set;
  logic [15:0] n_qtx, n_qrx;

  assign wr  = acc && we;
  // the KN02's DZ and RTC, on the KN02 or the KN01
  logic dzm;
  assign dzm = kn02 || kn01;
  // the KN02's devices at the KN02-BA's sub-slots, the DZ at 5 and the
  // PMAZ-AA's DMA address at 13
  always_comb begin
    ss = addr[21:18];
    if (dzm) begin
      unique case (addr[23:22])
        2'd1:    ss = addr[21:18] == 4'd0 ? 4'd12 : addr[21:18] == 4'd1 ? 4'd13 : 4'd0;
        2'd2:    ss = addr[21:18] == 4'd4 ? 4'd3 : addr[21:19] == 3'd3 ? 4'd2 : 4'd0;
        2'd3:    ss = addr[21:19] == 3'd4 ? 4'd5 : addr[21:19] == 3'd5 ? 4'd8 : 4'd0;
        default: ss = 4'd0;
      endcase
    end
  end
  // the addressed device has not finished the access
  assign dev_wait = (ss == 4'd4 && !scc0_rdy) || (ss == 4'd6 && !scc1_rdy) ||
                    (ss == 4'd8 && rtc_busy) || (ss == 4'd12 && !asc_rdy && !kn01);

  // Justification: (reg-a) IOASIC registers: the stored ones, CSR, the
  // DMA event half of SIR and SIMR, the LANCE DMA pointer.
  logic [31:0] regs [32];
  logic [31:0] csr, simr, lptr;
  logic [15:0] sir_hi;
  logic [15:0] sir_lo;
  logic [31:0] sir;

  logic        asc_irq, lance_irq, scc0_irq, scc1_irq, dz_irq;
  logic [7:0]  scc0_rd, scc1_rd, rtc_rd, asc_rd, scc0_int, scc1_int;
  logic [15:0] lance_rd;

  assign sir_lo = {3'b000, timeout_irq, 2'b00, asc_irq, lance_irq,
                   scc1_irq, scc0_irq, rtc_irq, 5'd0};
  assign sir    = {sir_hi, sir_lo};

  logic [4:0] ri;
  assign ri = addr[8:4];

  logic [15:0] sir_set;
  logic        rwr;
  assign rwr = wr && ss == 4'd1 && addr[3:2] == 2'd0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      csr    <= 32'd0;
      simr   <= 32'd0;
      sir_hi <= 16'd0;
    end else begin
      if (rwr && ri == 5'h10) csr <= wdata;
      if (rwr && ri == 5'h12) simr <= wdata;
      sir_hi <= (rwr && ri == 5'h11 ? sir_hi & wdata[31:16] : sir_hi) | sir_set | q_sir_set;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n)                                                lptr <= 32'd0;
    else if (wr && ss == 4'd1 && addr[3:2] == 2'd0 && ri == 5'h02) lptr <= wdata;
  end

  always_ff @(posedge clk) begin
    if (wr && ss == 4'd1 && addr[3:2] == 2'd0) regs[ri] <= wdata;
  end

  // ------------------------------------------------------------ devices
  logic [7:0] esar [32];
  logic [15:0] cks;
  always_comb begin
    logic [16:0] s;
    s = 17'd0;
    for (int i = 0; i < 3; i++) begin
      s = s << 1;
      if (s > 17'h0FFFF) s = s - 17'h0FFFF;
      s = s + {1'b0, MAC[47 - 16*i -: 16]};
      if (s > 17'h0FFFF) s = s - 17'h0FFFF;
    end
    cks = s[15:0];
    for (int i = 0; i < 6; i++) esar[i] = MAC[47 - 8*i -: 8];
    esar[6] = cks[15:8];
    esar[7] = cks[7:0];
    for (int i = 0; i < 8; i++) begin
      esar[15 - i] = esar[i];
      esar[16 + i] = esar[i];
    end
    esar[24] = 8'hFF; esar[25] = 8'h00; esar[26] = 8'h55; esar[27] = 8'hAA;
    esar[28] = 8'hFF; esar[29] = 8'h00; esar[30] = 8'h55; esar[31] = 8'hAA;
  end

  // the receive lines, from outside, through two flops
  // Justification: (reg-c) synchronizers for the serial inputs.
  logic [1:0] rx0_s1, rx0_s2, rx1_s1, rx1_s2;
  always_ff @(posedge clk) begin
    rx0_s1 <= scc0_rxd;
    rx0_s2 <= rx0_s1;
    rx1_s1 <= scc1_rxd;
    rx1_s2 <= rx1_s1;
  end

  // channel B, a line with no modem behind it: CTS, carrier and DSR on
  logic [1:0] scc_cts_n, scc_dcd_n, scc_dsr_n, scc_rxc;
  assign scc_cts_n = 2'b10;
  assign scc_dcd_n = 2'b10;
  assign scc_dsr_n = 2'b10;
  assign scc_rxc   = 2'b00;
  // CSR bits 13 and 14 (TXDIS) hold the SCC0 and SCC1 transmit lines idle
  logic [1:0] scc0_tx, scc1_tx;
  logic [3:0] dz_txd;
  logic [15:0] dz_rd;
  assign scc0_txd = dzm ? {dz_txd[1], 1'b1} : csr[13] ? 2'b11 : scc0_tx;
  assign scc1_txd = dzm ? {dz_txd[0], dz_txd[3]} : csr[14] ? 2'b11 : scc1_tx;

  // Justification: (reg-b) the DZ's reset, the board's and the CPU's.
  logic dz_rst_n;
  always_ff @(posedge clk) dz_rst_n <= rst_n && lance_rst_n && dzm;

  logic        dz_rx_ev;
  logic [11:0] dz_rx_evd;

  kmin_dz u_dz (
    .clk, .rst_n(dz_rst_n),
    .sel(acc && ss == 4'd5 && dzm), .we, .addr(addr[4:3]), .be(be[1:0]), .wd(wdata[15:0]),
    .rd(dz_rd), .irq(dz_irq),
    .baud38(k2_baud38), .txdis(k2_txdis),
    .rxd({scc1_rxd[0], 1'b1, scc0_rxd[1], scc1_rxd[1]}), .txd(dz_txd),
    .rx_ev(dz_rx_ev), .rx_evd(dz_rx_evd)
  );

  assign k2_ioint = {dz_irq, lance_irq, asc_irq};
  logic [1:0] scc0_rts_n, scc0_dtr_n, scc1_rts_n, scc1_dtr_n;

  kmin_scc u_scc0 (
    .clk, .hw_reset(!csr[11]), .pclk_rise,
    .sel(acc && ss == 4'd4), .we, .ch(addr[3]), .dat(addr[2]), .wd(wdata[15:8]),
    .rdy(scc0_rdy), .rd(scc0_rd), .irq(scc0_irq), .dbg_int(scc0_int),
    .dsel(q_sel[0]), .dwe(q_we), .ddat(q_dat), .dwd(q_wd), .drdy(q_rdy[0]),
    .rxd(rx0_s2), .cts_n(scc_cts_n), .dcd_n(scc_dcd_n), .dsr_n(scc_dsr_n),
    .rxc_rise(scc_rxc), .rxc_fall(scc_rxc),
    .txd(scc0_tx), .rts_n(scc0_rts_n), .dtr_n(scc0_dtr_n)
  );

  kmin_scc u_scc1 (
    .clk, .hw_reset(!csr[11]), .pclk_rise,
    .sel(acc && ss == 4'd6), .we, .ch(addr[3]), .dat(addr[2]), .wd(wdata[15:8]),
    .rdy(scc1_rdy), .rd(scc1_rd), .irq(scc1_irq), .dbg_int(scc1_int),
    .dsel(q_sel[1]), .dwe(q_we), .ddat(q_dat), .dwd(q_wd), .drdy(q_rdy[1]),
    .rxd(rx1_s2), .cts_n(scc_cts_n), .dcd_n(scc_dcd_n), .dsr_n(scc_dsr_n),
    .rxc_rise(scc_rxc), .rxc_fall(scc_rxc),
    .txd(scc1_tx), .rts_n(scc1_rts_n), .dtr_n(scc1_dtr_n)
  );

  kmin_rtc u_rtc (
    .clk, .rst_n, .reset_n(csr[10] || dzm), .tick(rtc_tick),
    .sel(acc && ss == 4'd8 && !rtc_busy), .we, .addr(addr[7:2]), .wd(wdata[7:0]),
    .busy(rtc_busy), .rd(rtc_rd), .irq(rtc_irq), .dbg(dbg_rtc),
    .h_we(rtc_h_we), .h_addr(rtc_h_addr), .h_wd(rtc_h_wd), .h_rd(rtc_h_rd),
    .h_seed(rtc_h_seed), .h_time(rtc_h_time), .nv_chg(rtc_nv_chg)
  );

  logic       a_dma_go, a_dma_tomem, a_dma_end, a_dw_push, a_dw_ready, a_dw_idle, a_dr_req,
              a_dr_valid;
  logic [7:0] a_dw_data, a_dr_data, a_state;

  // the 53C94, or on the KN01 the SII, on the targets' bus
  logic       a_irq, a_sb_sel, a_sb_atn, a_sb_ack, a_sb_rst, a_sb_drop;
  logic       i_irq, i_sb_sel, i_sb_atn, i_sb_ack, i_sb_rst, i_sb_drop;
  logic [2:0] a_sb_id, i_sb_id;
  logic [7:0] a_sb_dout, i_sb_dout;
  logic       i_req, i_we, i_gack;
  logic [31:2] i_pa;
  logic [3:0] i_be;
  logic [31:0] i_wdata;
  logic [15:0] sii_rd;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] dbg_sii;
  /* verilator lint_on UNUSEDSIGNAL */
  assign asc_irq = kn01 ? i_irq : a_irq;
  assign sb_sel  = kn01 ? i_sb_sel  : a_sb_sel;
  assign sb_id   = kn01 ? i_sb_id   : a_sb_id;
  assign sb_atn  = kn01 ? i_sb_atn  : a_sb_atn;
  assign sb_ack  = kn01 ? i_sb_ack  : a_sb_ack;
  assign sb_dout = kn01 ? i_sb_dout : a_sb_dout;
  assign sb_rst  = kn01 ? i_sb_rst  : a_sb_rst;
  assign sb_drop = kn01 ? i_sb_drop : a_sb_drop;

  kn01_sii u_sii (
    .clk, .rst_n(rst_n && kn01),
    .sel(acc && ss == 4'd12 && kn01), .we, .addr(addr[6:2]), .wd(wdata[15:0]),
    .rd(sii_rd), .irq(i_irq),
    .sb_sel(i_sb_sel), .sb_id(i_sb_id), .sb_atn(i_sb_atn), .sb_ack(i_sb_ack),
    .sb_dout(i_sb_dout), .sb_rst(i_sb_rst), .sb_drop(i_sb_drop),
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .m_req(i_req), .m_we(i_we), .m_pa(i_pa), .m_be(i_be), .m_wdata(i_wdata),
    .m_ack(i_gack), .m_rdata(dma_rdata), .dbg(dbg_sii)
  );

  kmin_asc u_asc (
    .clk, .rst_n, .reset_n(csr[9] || kn02),
    .sel(acc && ss == 4'd12 && !kn01), .we, .addr(addr[5:2]), .wd(wdata[7:0]),
    .rdy(asc_rdy), .rd(asc_rd), .irq(a_irq),
    .sb_sel(a_sb_sel), .sb_id(a_sb_id), .sb_atn(a_sb_atn), .sb_ack(a_sb_ack),
    .sb_dout(a_sb_dout), .sb_rst(a_sb_rst), .sb_drop(a_sb_drop),
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .dma_go(a_dma_go), .dma_tomem(a_dma_tomem), .dma_end(a_dma_end),
    .dw_push(a_dw_push), .dw_data(a_dw_data), .dw_ready(a_dw_ready), .dw_idle(a_dw_idle),
    .dr_req(a_dr_req), .dr_valid(a_dr_valid), .dr_data(a_dr_data),
    .dbg_cmds(dbg_asc_cmds), .dbg_regs(dbg_asc_regs), .dbg_tc(dbg_asc_tc),
    .dbg_cfg(dbg_asc_cfg), .dbg_state(a_state), .dbg_err(dbg_asc_err)
  );

  logic        l_req, l_we, l_buf, l_ack, l_err;
  logic [23:0] l_addr, l_bstart;
  logic [15:0] l_wdata, l_rdata;

  // the LANCE's reset, registered: CPU reset, IOASIC reset, CSR bit 8
  // Justification: (reg-b) the AND of three resets off the LANCE's
  // sync-reset and enable cones.
  logic l_rst_n;
  always_ff @(posedge clk) l_rst_n <= rst_n && lance_rst_n && (csr[8] || kn02 || kn01);

  kmin_lance u_lance (
    .clk, .reset_n(l_rst_n),
    .sel(acc && ss == 4'd3), .we, .rap_sel(addr[2]), .wd(wdata[15:0]),
    .rd(lance_rd), .irq(lance_irq),
    .dma_req(l_req), .dma_we(l_we), .dma_buf(l_buf), .dma_addr(l_addr),
    .dma_bstart(l_bstart), .dma_wdata(l_wdata), .dma_ack(l_ack), .dma_err(l_err),
    .dma_rdata(l_rdata),
    .tx_valid(net_tx_valid), .tx_data(net_tx_data), .tx_last(net_tx_last), .tx_abort(net_tx_abort),
    .tx_ready(net_tx_ready),
    .rx_valid(net_rx_valid), .rx_data(net_rx_data), .rx_last(net_rx_last),
    .rx_ready(net_rx_ready)
  );

  // ------------------------------------------------------------ LANCE DMA
  // The access goes to memory two clocks after the LANCE asks: its offset
  // in the DMA area is registered (l_off_q), then its physical address,
  // lanes and data (d_*); the answer comes back registered (d_ack,
  // d_rdata). The LANCE holds its request and payload until the ack and
  // drops the request for a clock after it, so d_* are current once the
  // request has been up for two clocks (l_req_q).
  //
  // Buffer byte offset: A + S + 16 * ((A - S) / 16) (16 bits for the
  // chunk start) is 2A - r below 64 KB, r = (A - S) mod 16, which needs
  // only A's and S's low four bits before the add.
  logic [3:0]  l_r;
  logic [15:0] l_chunk;
  logic [16:0] l_off, l_off_q;
  logic [31:0] l_base, l_pa;
  assign l_r     = l_addr[3:0] - l_bstart[3:0];
  assign l_chunk = l_addr[15:0] - {12'd0, l_r};
  assign l_off   = kn02  ? l_addr[16:0]
                 : l_buf && !kn01 ? {1'b0, l_addr[15:0]} + {1'b0, l_chunk}
                         : {l_addr[15:1], 1'b0, l_addr[0]};
  assign l_base  = kn02 ? 32'h000E0000 : kn01 ? 32'h00080000 : {lptr[2:0], lptr[31:5], 2'b00};
  assign l_pa    = l_base + {15'd0, l_off_q};

  // Justification: (reg-b) the offset and address sums and the lane
  // decode off the path into the memory port's arbiter, and the read data
  // off the path into the LANCE; (reg-a) the request to memory and its
  // answer, the failed access's ack.
  logic        d_req, d_ack, d_buf, l_fail, l_gack, s_gack, ldma;
  assign ldma = csr[16] || kn02 || kn01;
  logic [1:0]  l_req_q;
  logic [31:2] d_pa;
  logic [1:0]  d_lane;
  logic [3:0]  d_be;
  logic [31:0] d_wdata, d_rdata;
  // the SCSI DMA's memory request (its engine below)
  logic        s_req, s_we;
  logic [31:2] s_pa;
  logic [3:0]  s_be;
  logic [31:0] s_wdata;

  always_ff @(posedge clk) begin
    l_req_q <= {l_req_q[0], l_req};
    l_off_q <= l_off;
    d_pa    <= l_pa[31:2];
    d_lane  <= l_pa[1:0];
    d_buf   <= l_buf;
    d_be    <= l_buf ? 4'b0001 << l_pa[1:0] : (l_pa[1] ? 4'b1100 : 4'b0011);
    d_wdata <= l_buf ? {4{l_wdata[7:0]}} : {2{l_wdata}};
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      d_req <= 1'b0;
      d_ack <= 1'b0;
    end else begin
      d_ack <= l_gack;
      if (l_gack)                                       d_req <= 1'b0;
      else if (l_req && &l_req_q && ldma && !d_ack)     d_req <= 1'b1;
    end
  end

  always_ff @(posedge clk) if (l_gack) d_rdata <= dma_rdata;

  // with DMA disabled an access fails on the next clock
  always_ff @(posedge clk) begin
    if (!rst_n) l_fail <= 1'b0;
    else        l_fail <= l_req && !ldma && !d_req && !d_ack && !l_fail;
  end

  // the port's owner: LANCE (0), SCSI (1) or SCC (2), changed only
  // between words
  // Justification: (reg-a) the DMA port's owner.
  logic [1:0] asel;
  logic       own_req, sc_req;
  assign sc_req = kn01 ? i_req : s_req;
  always_comb begin
    unique case (asel)
      2'd1:    own_req = sc_req;
      2'd2:    own_req = q_req;
      default: own_req = d_req;
    endcase
  end
  always_ff @(posedge clk) begin
    if (!rst_n)        asel <= 2'd0;
    else if (!own_req) asel <= d_req ? 2'd0 : sc_req ? 2'd1 : q_req ? 2'd2 : asel;
  end
  assign l_gack = d_req && dma_ack && asel == 2'd0;
  assign s_gack = !kn01 && s_req && dma_ack && asel == 2'd1;
  assign i_gack = kn01 && i_req && dma_ack && asel == 2'd1;
  assign q_gack = q_req && dma_ack && asel == 2'd2;

  always_comb begin
    unique case (asel)
      2'd1: begin
        if (kn01) begin
          dma_req = i_req; dma_we = i_we; dma_pa = i_pa; dma_be = i_be; dma_wdata = i_wdata;
        end else begin
          dma_req = s_req; dma_we = s_we; dma_pa = s_pa; dma_be = s_be; dma_wdata = s_wdata;
        end
      end
      2'd2: begin
        dma_req = q_req; dma_we = q_mwe; dma_pa = q_pa; dma_be = 4'hF; dma_wdata = q_mwd;
      end
      default: begin
        dma_req = d_req; dma_we = l_we; dma_pa = d_pa; dma_be = d_be; dma_wdata = d_wdata;
      end
    endcase
  end

  // ------------------------------------------------------------ SCC DMA
  logic [1:0] q_ten, q_ren;
  assign q_ten = {csr[29], csr[31]};
  assign q_ren = {csr[28], csr[30]};

  logic [7:0] q_rd;
  assign q_rd = qk ? scc1_rd : scc0_rd;

  logic [31:0] q_tn, q_rn;
  assign q_tn = q_tptr[qk] + 32'd4;
  assign q_rn = q_rptr[qk] + 32'd4;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      qs        <= Q_PICK;
      qk        <= 1'b0;
      q_tdone   <= 2'b11;
      q_rdone   <= 2'b11;
      q_thave   <= 2'b00;
      q_tw      <= 2'b00;
      q_rw      <= 2'b00;
      q_sel     <= 2'b00;
      q_req     <= 1'b0;
      q_sir_set <= 16'd0;
      q_rest    <= 6'd0;
      n_qtx     <= 16'd0;
      n_qrx     <= 16'd0;
      q_rr0     <= 8'd0;
    end else begin
      q_sir_set <= 16'd0;
      if (q_gack) q_req <= 1'b0;
      if (q_rdy[qk]) q_sel <= 2'b00;
      unique case (qs)
        Q_PICK: begin
          if (q_ten[qk] && !q_tdone[qk] && !q_thave[qk]) begin
            q_req <= 1'b1;
            q_mwe <= 1'b0;
            q_pa  <= q_tptr[qk][31:2];
            q_tw[qk] <= 1'b0;
            qs    <= Q_FETCH;
          end else if ((q_ten[qk] && q_thave[qk]) || (q_ren[qk] && !q_rdone[qk])) begin
            q_sel[qk] <= 1'b1;
            q_we      <= 1'b0;
            q_dat     <= 1'b0;
            qs        <= Q_POLL;
          end else begin
            qk <= !qk;
          end
        end
        Q_FETCH: if (q_gack) begin
          q_tb[qk]    <= dma_rdata[15:8];
          q_thave[qk] <= !q_tw[qk];
          qs          <= Q_PICK;
        end
        Q_POLL: if (q_rdy[qk]) begin
          q_rr0 <= q_rd;
          if (q_ten[qk] && q_thave[qk] && q_rd[2]) begin
            q_sel[qk] <= 1'b1;
            q_we      <= 1'b1;
            q_dat     <= 1'b1;
            q_wd      <= q_tb[qk];
            q_tw[qk]  <= 1'b0;
            qs        <= Q_TX;
          end else if (q_ren[qk] && !q_rdone[qk] && q_rd[0]) begin
            q_sel[qk] <= 1'b1;
            q_we      <= 1'b0;
            q_dat     <= 1'b1;
            qs        <= Q_RXR;
          end else begin
            q_rest <= 6'd63;
            qs     <= Q_REST;
          end
        end
        Q_TX: if (q_rdy[qk]) begin
          q_thave[qk] <= 1'b0;
          if (!q_tw[qk]) q_tptr[qk] <= q_tn;
          if (qk) n_qtx <= n_qtx + 16'd1;
          if (q_tn[11:0] == 12'd0 && !q_tw[qk]) begin
            q_tdone[qk] <= 1'b1;
            q_sir_set[qk ? 11 : 15] <= 1'b1;
          end
          qk <= !qk;
          qs <= Q_PICK;
        end
        Q_RXR: if (q_rdy[qk]) begin
          q_req <= 1'b1;
          q_mwe <= 1'b1;
          q_pa  <= q_rptr[qk][31:2];
          q_mwd <= {16'd0, q_rd, 8'd0};
          q_rw[qk] <= 1'b0;
          qs    <= Q_RXW;
        end
        Q_RXW: if (q_gack) begin
          if (!q_rw[qk]) q_rptr[qk] <= q_rn;
          if (qk) n_qrx <= n_qrx + 16'd1;
          if (q_rn[11:0] == 12'h800 && !q_rw[qk]) q_sir_set[qk ? 9 : 13] <= 1'b1;
          if (q_rn[11:0] == 12'd0 && !q_rw[qk]) begin
            q_rdone[qk] <= 1'b1;
            q_sir_set[qk ? 8 : 12] <= 1'b1;
          end
          qk <= !qk;
          qs <= Q_PICK;
        end
        Q_REST: begin
          q_rest <= q_rest - 6'd1;
          if (q_rest == 6'd0) begin
            qk <= !qk;
            qs <= Q_PICK;
          end
        end
        default: qs <= Q_PICK;
      endcase
      // pointer writes (ri 3 T1, 4 R1, 5 T2, 6 R2)
      if (rwr && ri == 5'h03) begin q_tptr[0] <= ptr_dec(wdata); q_tdone[0] <= 1'b0; q_thave[0] <= 1'b0; q_tw[0] <= 1'b1; end
      if (rwr && ri == 5'h04) begin q_rptr[0] <= ptr_dec(wdata); q_rdone[0] <= 1'b0; q_rw[0] <= 1'b1; end
      if (rwr && ri == 5'h05) begin q_tptr[1] <= ptr_dec(wdata); q_tdone[1] <= 1'b0; q_thave[1] <= 1'b0; q_tw[1] <= 1'b1; end
      if (rwr && ri == 5'h06) begin q_rptr[1] <= ptr_dec(wdata); q_rdone[1] <= 1'b0; q_rw[1] <= 1'b1; end
    end
  end

  // CPU data accesses to the SCCs, for the overlay
  // Justification: (reg-a) counters and last bytes for the overlay.
  logic [7:0] n_s1aw, n_s1ar, n_s1bw, n_s1br, n_s0aw, n_s0ar, n_s0bw, n_s0br, s1_lta, s1_ltb;
  logic       sacc;
  assign sacc = acc && !dev_wait && addr[2];
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      {n_s1aw, n_s1ar, n_s1bw, n_s1br, n_s0aw, n_s0ar, n_s0bw, n_s0br} <= '0;
      s1_lta <= 8'd0;
      s1_ltb <= 8'd0;
    end else if (sacc && ss == 4'd6) begin
      if (we && addr[3])   begin n_s1aw <= n_s1aw + 8'd1; s1_lta <= wdata[15:8]; end
      if (we && !addr[3])  begin n_s1bw <= n_s1bw + 8'd1; s1_ltb <= wdata[15:8]; end
      if (!we && addr[3])  n_s1ar <= n_s1ar + 8'd1;
      if (!we && !addr[3]) n_s1br <= n_s1br + 8'd1;
    end else if (sacc && ss == 4'd4) begin
      if (we && addr[3])   n_s0aw <= n_s0aw + 8'd1;
      if (we && !addr[3])  n_s0bw <= n_s0bw + 8'd1;
      if (!we && addr[3])  n_s0ar <= n_s0ar + 8'd1;
      if (!we && !addr[3]) n_s0br <= n_s0br + 8'd1;
    end
  end

  // SCC1 interrupts and channel A Rx requests (rising edges), for the overlay
  logic [15:0] n_s1irq, n_s1arx;
// the DZ console line's receiver (KN02): characters, framing and parity
// errors, the last four characters
  logic [7:0]  n_dzrx, n_dzfe, n_dzpe;
  logic [31:0] dz_last;
`ifdef DEC_NO_DEBUG
  assign {n_s1irq, n_s1arx} = '0;
  assign {n_dzrx, n_dzfe, n_dzpe, dz_last} = '0;
  wire _unused_dzrx = &{1'b0, dz_rx_ev, dz_rx_evd};
`else
  // Justification: (reg-a) debug counters.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      {n_dzrx, n_dzfe, n_dzpe} <= '0;
      dz_last <= '0;
    end else if (dz_rx_ev && dz_rx_evd[9:8] == 2'd3) begin
      n_dzrx  <= n_dzrx + 8'd1;
      n_dzfe  <= n_dzfe + 8'(dz_rx_evd[11]);
      n_dzpe  <= n_dzpe + 8'(dz_rx_evd[10]);
      dz_last <= {dz_last[23:0], dz_rx_evd[7:0]};
    end
  end

  // Justification: (reg-a) counters and the levels a clock ago.
  logic        s1irq_d, s1arx_d;
  always_ff @(posedge clk) begin
    s1irq_d <= scc1_irq;
    s1arx_d <= scc1_int[7];
    if (!rst_n) begin
      n_s1irq <= 16'd0;
      n_s1arx <= 16'd0;
    end else begin
      if (scc1_irq && !s1irq_d)    n_s1irq <= n_s1irq + 16'd1;
      if (scc1_int[7] && !s1arx_d) n_s1arx <= n_s1arx + 16'd1;
    end
  end
`endif

  always_ff @(posedge clk) begin
    dbg_s1int     <= {scc1_int, 8'd0, n_s1irq};
    dbg_s1arx     <= n_s1arx;
    dbg_scc1_cnt  <= dzm ? {n_dzrx, n_dzfe, n_dzpe, dz_last[7:0]} : {n_s1aw, n_s1ar, n_s1bw, n_s1br};
    dbg_scc1_last <= dzm ? dz_last : {s1_lta, s1_ltb, q_rr0, q_thave, q_tdone, q_rdone, 2'(qs)};
    dbg_scc_tptr  <= q_tptr[1];
    dbg_scc_dcnt  <= {n_qtx, n_qrx};
    dbg_scc0_cnt  <= {n_s0aw, n_s0ar, n_s0bw, n_s0br};
  end

  // ------------------------------------------------------------ SCSI DMA

  // Justification: (reg-a) the byte address, NEXTPTR, SCR and SDR, the
  // page-end flag, the memory request, the word being gathered and its
  // lanes, the end of a transfer to memory, a byte held at an overrun, the
  // word read from memory, a byte asked for, the SDR prefix, counters.
  logic [31:0] sa, snext, sdr0, sdr1;
  logic [2:0]  scr;
  logic        s_cross;
  logic [3:0]  wbe;
  logic [31:0] wbuf;
  logic        w_endp, hold_v, ovr_seen;
  logic [7:0]  hold_b;
  logic        rb_v;
  logic [31:2] rb_wa;
  logic [31:0] rb;
  logic        r_pend, pfx_v;
  logic [2:0]  pfx_i;
  logic [7:0]  n_ovr, n_dir;

  logic        next_ok, dmaen, pb_v, dmar_wr;
  // Justification: (reg-a) the PMAZ-AA's DMA address register.
  logic [31:0] dmar;
  assign dmar_wr = wr && ss == 4'd13 && kn02;
  always_ff @(posedge clk) begin
    if (!rst_n)       dmar <= 32'd0;
    else if (dmar_wr) dmar <= wdata;
  end
  logic [7:0]  pb;
  logic [31:0] ea, ea1, nwbuf;
  logic [3:0]  nwbe;
  logic [63:0] sdr;
  assign next_ok = snext != 32'hFFFFFFFF;
  assign dmaen   = csr[17] || kn02;
  // a byte to memory: pushed, or held until NEXTPTR came
  assign pb_v    = a_dw_push || (hold_v && next_ok);
  assign pb      = hold_v ? hold_b : a_dw_data;
  assign ea      = s_cross ? ptr_dec(snext) : sa;
  assign ea1     = ea + 32'd1;
  assign sdr     = {sdr1, sdr0};
  always_comb begin
    nwbuf = wbuf;
    nwbuf[8 * ea[1:0] +: 8] = pb;
    nwbe  = wbe | (4'b0001 << ea[1:0]);
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sa       <= 32'd0;
      snext    <= 32'hFFFFFFFF;
      scr      <= 3'd0;
      s_cross  <= 1'b0;
      s_req    <= 1'b0;
      wbe      <= 4'd0;
      w_endp   <= 1'b0;
      hold_v   <= 1'b0;
      ovr_seen <= 1'b0;
      rb_v     <= 1'b0;
      r_pend   <= 1'b0;
      pfx_v    <= 1'b0;
      sir_set  <= 16'd0;
      a_dr_valid <= 1'b0;
      n_ovr    <= 8'd0;
      n_dir    <= 8'd0;
    end else begin
      sir_set    <= 16'd0;
      a_dr_valid <= 1'b0;

      if (s_gack) begin
        s_req <= 1'b0;
        if (!s_we) begin
          rb    <= dma_rdata;
          rb_wa <= s_pa;
          rb_v  <= 1'b1;
        end
      end

      // a transfer starts: SCR's offset or prefix
      if (a_dma_go) begin
        rb_v <= 1'b0;
        scr  <= 3'd0;
        if (csr[18] != a_dma_tomem) n_dir <= n_dir + 8'd1;
        if (a_dma_tomem) begin
          if (scr[1:0] != 2'd0) sa <= sa + {29'd0, scr[1:0], 1'b0};
        end else begin
          pfx_v <= scr[2];
          pfx_i <= {scr[1:0], 1'b0};
        end
      end

      // to memory: a byte into the word, written when the word is full
      if (pb_v) begin
        rb_v <= 1'b0;
        if (s_cross && !next_ok) begin
          hold_v <= 1'b1;
          hold_b <= a_dw_data;
          if (!ovr_seen) begin
            sir_set[2] <= 1'b1;
            n_ovr      <= n_ovr + 8'd1;
          end
          ovr_seen <= 1'b1;
        end else begin
          hold_v <= 1'b0;
          if (s_cross) begin
            snext      <= 32'hFFFFFFFF;
            sir_set[3] <= 1'b1;
          end
          s_cross <= ea1[11:0] == 12'd0 && !kn02;
          sa      <= kn02 ? {sa[31:17], ea1[16:0]} : ea1;
          if (ea[1:0] == 2'd3) begin
            s_req   <= 1'b1;
            s_we    <= 1'b1;
            s_pa    <= ea[31:2];
            s_be    <= nwbe;
            s_wdata <= nwbuf;
            wbe     <= 4'd0;
          end else begin
            wbuf <= nwbuf;
            wbe  <= nwbe;
          end
        end
      end

      // the end of a transfer to memory: the partial word
      if (a_dma_end) w_endp <= 1'b1;
      if (w_endp && !s_req && !pb_v) begin
        w_endp <= 1'b0;
        if (wbe != 4'd0) begin
          s_req   <= 1'b1;
          s_we    <= 1'b1;
          s_pa    <= sa[31:2];
          s_be    <= wbe;
          s_wdata <= wbuf;
          wbe     <= 4'd0;
        end
      end

      // from memory: a byte asked for
      if (a_dr_req) r_pend <= 1'b1;
      if (r_pend && !a_dr_valid) begin
        if (pfx_v) begin
          a_dr_valid <= 1'b1;
          a_dr_data  <= sdr[8 * pfx_i +: 8];
          pfx_i      <= pfx_i + 3'd1;
          if (pfx_i == 3'd7) pfx_v <= 1'b0;
          r_pend     <= 1'b0;
        end else if (!dmaen || s_req) begin
          // wait
        end else if (s_cross) begin
          if (next_ok) begin
            sa         <= ptr_dec(snext);
            snext      <= 32'hFFFFFFFF;
            sir_set[3] <= 1'b1;
            s_cross    <= 1'b0;
          end else if (!ovr_seen) begin
            sir_set[2] <= 1'b1;
            n_ovr      <= n_ovr + 8'd1;
            ovr_seen   <= 1'b1;
          end
        end else if (rb_v && rb_wa == sa[31:2]) begin
          a_dr_valid <= 1'b1;
          a_dr_data  <= rb[8 * sa[1:0] +: 8];
          sa         <= kn02 ? {sa[31:17], sa[16:0] + 17'd1} : sa + 32'd1;
          s_cross    <= sa[11:0] == 12'hFFF && !kn02;
          r_pend     <= 1'b0;
        end else begin
          s_req <= 1'b1;
          s_we  <= 1'b0;
          s_pa  <= sa[31:2];
          s_be  <= 4'hF;
        end
      end

      // the CPU's writes (with the engine idle)
      if (dmar_wr) begin
        sa      <= {12'd0, 3'd6, wdata[16:0]};
        s_cross <= 1'b0;
        rb_v    <= 1'b0;
        wbe     <= 4'd0;
      end
      if (rwr && ri == 5'h00) begin
        sa      <= ptr_dec(wdata);
        s_cross <= 1'b0;
        rb_v    <= 1'b0;
        wbe     <= 4'd0;
      end
      if (rwr && ri == 5'h01) begin
        snext    <= wdata;
        ovr_seen <= 1'b0;
      end
      if (rwr && ri == 5'h1B) scr  <= wdata[2:0];
      if (rwr && ri == 5'h1C) sdr0 <= wdata;
      if (rwr && ri == 5'h1D) sdr1 <= wdata;
    end
  end

  assign a_dw_ready = dmaen && !s_req && !hold_v && !w_endp && !pb_v;
  assign a_dw_idle  = !s_req && !hold_v && !w_endp && wbe == 4'd0;

  always_ff @(posedge clk) begin
    dbg_dma_ptr  <= sa;
    dbg_dma_next <= snext;
    dbg_csr      <= csr;
    dbg_sir      <= sir;
    dbg_simr     <= simr;
    dbg_dma      <= {n_ovr, n_dir, 1'b0, scr, s_cross, hold_v, s_req, r_pend, a_state};
  end
  assign l_ack     = d_ack || l_fail;
  assign l_err     = l_fail;
  assign l_rdata   = d_buf ? {8'd0, d_rdata[8 * d_lane +: 8]}
                           : (d_lane[1] ? d_rdata[31:16] : d_rdata[15:0]);

  // ------------------------------------------------------------ read
  logic [31:0] rmux;
  always_comb begin
    rmux = 32'd0;
    unique case (ss)
      4'd1: if (addr[3:2] == 2'd0) begin
              unique case (ri)
                5'h00:   rmux = {sa[28:2], 2'b00, sa[31:29]};
                5'h01:   rmux = snext;
                5'h03:   rmux = {q_tptr[0][28:2], 2'b00, q_tptr[0][31:29]};
                5'h04:   rmux = {q_rptr[0][28:2], 2'b00, q_rptr[0][31:29]};
                5'h05:   rmux = {q_tptr[1][28:2], 2'b00, q_tptr[1][31:29]};
                5'h06:   rmux = {q_rptr[1][28:2], 2'b00, q_rptr[1][31:29]};
                5'h10:   rmux = csr;
                5'h11:   rmux = sir;
                5'h12:   rmux = simr;
                5'h1B:   rmux = {29'd0, scr};
                5'h1C:   rmux = sdr0;
                5'h1D:   rmux = sdr1;
                default: rmux = regs[ri];
              endcase
            end
      4'd2:  rmux = {4{esar[addr[6:2]]}};
      4'd3:  rmux = {16'd0, lance_rd};
      4'd5:  rmux = dzm ? {16'd0, dz_rd} : 32'd0;
      4'd13: rmux = kn02 ? dmar : 32'd0;
      4'd4:  rmux = {16'd0, scc0_rd, 8'd0};
      4'd6:  rmux = {16'd0, scc1_rd, 8'd0};
      4'd8:  rmux = {16'd0, kn01 ? esar[addr[6:2]] : 8'd0, rtc_rd};
      4'd12: rmux = kn01 ? {16'd0, sii_rd} : {24'd0, asc_rd};
      default: ;
    endcase
  end

  always_ff @(posedge clk) begin
    if (!rst_n)          ack <= 1'b0;
    else if (ack && take) ack <= 1'b0;
    else if (acc && !dev_wait) ack <= 1'b1;
  end

  always_ff @(posedge clk) if (acc && !dev_wait) rdata <= rmux;

  assign irq     = |(sir & simr);
  assign dma_aux = kn02 || kn01;
  assign leds = csr[7:0];

  logic unused;
  assign unused = ^{be[3:2], addr[17:9], dz_txd[2], scc0_int, scc0_rts_n, scc0_dtr_n, scc1_rts_n, scc1_dtr_n, csr[31:17],
                    csr[15:12], l_addr[23:16], l_bstart[23:4], lptr[4:3]};

endmodule
