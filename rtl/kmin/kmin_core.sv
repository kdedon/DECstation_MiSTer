// DECstation 5000/1xx (KN02-BA) system, one clock (100 MHz):
//   - the machine (kmin: CPU, FPU, board bus) stepped by the throttle's
//     clock enable at speed_num/speed_den of clk;
//   - main memory and the boot ROM image on the memory port m_* (the SDRAM
//     port's contract, through r3000_bus_ce); m_paddr bit 29 clear: the
//     linear RAM word in 28:2; set: the aux area (ROMs and option
//     buffers, kmin_pkg aux_word) in 19:2, the loader's KN01 ROM with 20;
//   - the system slot (kmin_ioasic) and an HX in TURBOchannel slot 0
//     (hx_slot, its memory on the DDRAM-style hx_* port), every clock.
//
// Boot ROM loading: while rom_load is high the CPU is held in reset and
// each rom_wr byte (rom_addr) is gathered into words written to the aux
// area; rom_wait is high while a byte cannot be taken. The file: the
// KN02-BA ROM (256 KB), the KN02-AA ROM (256 KB), the PMAZ-AA and PMAD-AA
// option ROMs (32 KB each, each byte made a word in every lane), 192 KB
// unused, the KN01 ROM (256 KB, to aux word bit 20: the aux area's second
// MB). rst_n is
// the board reset, synchronous to clk; cpu_reset resets the CPU.
//
// kn02 (quasi-static, changed with the CPU in reset) makes the machine a
// KN02 (5000/200): kmin's KN02 decode and registers, the system slot's
// KN02 devices (kmin_ioasic), the LEDs from the KN02 CSR.
//
// kn01 (quasi-static, kn02 low) makes it a KN01 (DECstation 3100): kmin's
// KN01 decode, registers and CPU settings, the system slot's DZ and RTC
// (the KN02's), the LEDs from the KN01 CSR; ram_banks counts 4 MB banks.
// The slots and the 53C94 are not addressed. Its frame buffer,
// plane mask, PCC and VDAC are kn01_fb on slot 0's port; k1_fbtype
// (quasi-static: none, mono, colour) fits the frame buffer, which uses
// the HX's VRAM, memory port and scan-out (hx_slot in KN01 mode); without
// the HX (HX = 0) there is no frame buffer.
//
// hx_fitted (with HX = 1) puts the HX in slot 0 at run time, or with
// hx_cx a CX (hx_slot's CX mode); with it low
// the slot is empty and times out. tc1_fitted does the same for a card
// outside on the tc1_* port (slot 1): tc1_req held until tc1_ack, taken
// on a cpu_ce clock, as hx_slot's port. hx_speed: 0 Authentic at the 12.5 MHz
// TURBOchannel clock, 1 Authentic with the SFB paced at 25 MHz, 2 Fast.
// Both are quasi-static (OSD), applied with a CPU reset.
//
// sd_* are the SCSI targets' block devices (kmin_scsi_tgt), lane N for
// SCSI ID N: disks 0-3, CD-ROM 4, tape 5, disk or tape (id6_tape) 6. dbg_scsi
// is the SCSI side's state for the debug overlay (registered at the
// source); dbg_cpu the CPU's and the board's. net_* are the LANCE's frames (without FCS) to and from a
// network back end.
//
// Memory port: the CPU side (r3000_bus_ce), the boot ROM loader and the
// IOASIC's DMA (LANCE and SCSI) take turns. A DMA word is granted between CPU transactions
// (never inside one) and wins over a CPU request that arrives on the same
// clock; the LANCE leaves a clock free between its words, so the CPU gets
// in between. A DMA address outside the fitted memory reads 0.
//
// The mouse (kmin_vsxxx) sits on SCC0 A at 4800 baud; it runs from rst_n
// (power-up), not the CPU reset. The keyboard is outside, on scc1_rxd[1].
`default_nettype none

module kmin_core
  import kmin_pkg::*;
#(
  parameter int          BERR_CLKS = 64,
  parameter bit          HX        = 1'b1,
  parameter bit          DISK_DDR  = 1'b0    // the disks' data to Main through DDR3
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        clk_pix,        // the video's pixel clock
  input  logic        hx_native,      // the HX at its own timing (quasi-static)
  input  logic        cpu_reset,
  input  logic [7:0]  speed_num,
  input  logic [7:0]  speed_den,
  input  logic [3:0]  ram_banks,
  input  logic        ram_bank16,     // 16 MB banks (KN02: 32 MB modules)
  input  logic        kn02,
  input  logic        kn01,
  input  logic        mem_pace,       // KN02, KN01: the board's RAM times (else as fast as the SDRAM)
  input  logic        halt,
  input  logic        disk_guard,     // stop the CPU when a used disk (ID 0-3, 6) changes
  input  logic        hx_fitted,
  input  logic        hx_cx,          // slot 0 card is a CX (PMAG-BA), else an HX
  input  logic [1:0]  hx_speed,
  input  logic [1:0]  k1_fbtype,      // KN01 frame buffer: 0 none, 1 mono, 2 colour

  input  logic        rom_load,
  input  logic        rom_wr,
  input  logic [19:0] rom_addr,
  input  logic [7:0]  rom_data,
  output logic        rom_wait,

  input  logic        m_ready,
  output logic        m_req,
  output logic        m_we,
  output logic [29:2] m_paddr,
  output logic [3:0]  m_be,
  output logic [31:0] m_wdata,
  output logic [5:0]  m_burst,
  input  logic        m_ack,
  input  logic        m_last,
  input  logic [31:0] m_rdata,

  output logic [19:0] hx_addr,
  output logic [7:0]  hx_burst,
  output logic        hx_rd,
  output logic        hx_we,
  output logic [63:0] hx_din,
  output logic [7:0]  hx_be,
  input  logic        hx_busy,
  input  logic [63:0] hx_dout,
  input  logic        hx_dout_ready,

  // clk_pix
  output logic        ce_pix,
  output logic        de,
  output logic        hs,
  output logic        vs,
  output logic [7:0]  vid_r,
  output logic [7:0]  vid_g,
  output logic [7:0]  vid_b,
  output logic        fb_en,
  output logic [4:0]  fb_format,
  output logic [11:0] fb_width,
  output logic [11:0] fb_height,
  output logic [31:0] fb_base,
  output logic [13:0] fb_stride,
  output logic        fb_pal_wr,
  output logic [7:0]  fb_pal_addr,
  output logic [23:0] fb_pal_dout,

  // TURBOchannel slot 1 (a card outside): the slot port, take = cpu_ce
  input  logic        tc1_fitted,
  output logic        tc1_req,
  output logic        tc1_we,
  output logic [23:2] tc1_addr,
  output logic [3:0]  tc1_be,
  output logic [31:0] tc1_wdata,
  input  logic        tc1_ack,
  input  logic [31:0] tc1_rdata,
  input  logic        tc1_irq,

  // SCSI block devices (hps_io sd_* contract, 512-byte blocks, byte wide)
  input  logic              id6_tape,
  input  logic [6:0]        img_mounted,
  input  logic              img_readonly,
  input  logic [63:0]       img_size,
  output logic [6:0][31:0]  sd_lba,
  output logic [6:0][5:0]   sd_blk_cnt,
  output logic [6:0]        sd_rd,
  output logic [6:0]        sd_wr,
  input  logic [6:0]        sd_ack,
  input  logic [13:0]       sd_buff_addr,
  input  logic [7:0]        sd_buff_dout,
  output logic [6:0][7:0]   sd_buff_din,
  input  logic              sd_buff_wr,
  // the CD player's ring: 64-bit words, one a command (kmin_cdda cr_*)
  output logic              cd_ring_rd,
  output logic              cd_ring_we,
  output logic [16:0]       cd_ring_addr,
  output logic [63:0]       cd_ring_din,
  input  logic              cd_ring_busy,
  input  logic [63:0]       cd_ring_dout,
  input  logic              cd_ring_dout_ready,
  // the disks' blocks in DDR3 (kmin_scsi_ddr), with DISK_DDR
  output logic              dk_act,
  output logic              dk_rd,
  output logic              dk_we,
  output logic [9:0]        dk_addr,
  output logic [7:0]        dk_burst,
  output logic [63:0]       dk_din,
  input  logic              dk_busy,
  input  logic [63:0]       dk_dout,
  input  logic              dk_dout_ready,
  output logic [15:0]       cd_audio_l,
  output logic [15:0]       cd_audio_r,
  output logic [3:0][31:0]  dbg_cd,           // kmin_cdda's overlay words
  output logic [23:0][31:0] dbg_scsi,
  output logic [31:0][31:0] dbg_cpu,
  output logic [2:0][31:0]  dbg_hx,       // HX signature: kept frames, seed; dirty frames, N; frame count, kept frame
  output logic [31:0]       dbg_s1int,    // SCC1 A, B requests, 0, SCC1 interrupts (live)
  output logic [15:0]       dbg_s1arx,    // SCC1 A Rx requests (live)

  // RTC host side: its battery-backed bytes and the time seed (kmin_rtc)
  input  logic        rtc_h_we,
  input  logic [5:0]  rtc_h_addr,
  input  logic [7:0]  rtc_h_wd,
  output logic [7:0]  rtc_h_rd,
  input  logic        rtc_h_seed,
  input  logic [47:0] rtc_h_time,
  output logic        rtc_nv_chg,

  // network back end: frames as byte streams (valid/ready, last ends a frame)
  output logic        net_tx_valid,
  output logic [7:0]  net_tx_data,
  output logic        net_tx_last,
  output logic        net_tx_abort,
  input  logic        net_tx_ready,
  input  logic        net_rx_valid,
  input  logic [7:0]  net_rx_data,
  input  logic        net_rx_last,
  output logic        net_rx_ready,

  input  logic [1:0]  scc0_rxd,
  output logic [1:0]  scc0_txd,
  input  logic [1:0]  scc1_rxd,
  output logic [1:0]  scc1_txd,
  output logic [7:0]  leds,

  // VSXXX-AA mouse on SCC0 A, from hps_io's PS/2 events; its line is
  // ANDed with scc0_rxd[1]
  input  logic [24:0] ps2_mouse,

  // no memory or DMA word asked or under way
  output logic        mem_idle,

  // trace for benches
  output logic        cpu_ce,
  output logic        cpu_run,
  output logic        disk_halt,      // stopped for a disk change until a CPU reset
  output logic        tr_valid,
  output logic        tr_exc,
  output logic [31:0] tr_pc,
  output logic [31:0] tr_instr,
  output logic [4:0]  tr_exc_code,
  output logic [31:0] tr_cause,
  output logic [31:0] tr_epc,
  output logic [31:0] tr_sr,
  output logic        tr_mem_re,
  output logic        tr_mem_we,
  output logic [31:0] tr_mem_addr,
  output logic [31:0] tr_mem_wdata,
  output logic [31:0] tr_ld_data,
  output logic        tr_uncached,
  output logic        io_valid,       // a slot access completed (every clock)
  output logic        io_we_o,
  output logic [31:2] io_addr_o,
  output logic [31:0] io_data_o
);

  // ------------------------------------------------------------ resets
  // Justification: (reg-a) the CPU reset request held until a ce clock,
  // and the resets as the machine sees them, stepped by ce.
  logic cpu_req, ce_rst_n, ce_cpu_rst_n, cpu_ce_next, bce_ready, mem_up;

  always_ff @(posedge clk) begin
    if (!rst_n || cpu_reset || rom_load || !mem_up) cpu_req <= 1'b1;
    else if (cpu_ce)                                cpu_req <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (cpu_ce) begin
      ce_rst_n     <= rst_n;
      ce_cpu_rst_n <= !cpu_req;
    end
  end

  // A held disk stops ce (the CPU and its bus) between two ce
  // clocks, as a slow speed would; a CPU reset request runs it again.
  logic disk_stop;
  assign disk_stop = disk_halt && !cpu_req;

  r3000_throttle u_thr (
    .clk     (clk),
    .num     (disk_stop ? 8'd0 : speed_num),
    .den     (speed_den),
    .ce      (cpu_ce),
    .ce_next (cpu_ce_next)
  );

  assign cpu_run = ce_cpu_rst_n;

  // ------------------------------------------------------------ machine
  logic        ram_req, ram_we, ram_take, ram_ack, ram_last;
  logic [29:2] ram_addr;
  logic [3:0]  ram_be;
  logic [31:0] ram_wdata, ram_rdata;
  logic [5:0]  ram_burst;
  logic        k_req, k_we, k_busy;
  logic [29:2] k_addr;
  logic [3:0]  k_be;
  logic [31:0] k_wdata;
  logic [5:0]  k_burst;
  logic        io_req, io_we, io_ack, io_berr;
  region_e     io_rg;
  logic [31:2] io_addr;
  logic [23:2] io_addr_tc0;
  logic [3:0]  io_be;
  logic [31:0] io_wdata, io_rdata;
  logic        sys_irq, hx_irq, timeout_irq, msr16, k1_vint_clr;
  logic [5:0]  k1_fb;
  logic        tr_bus_req, tr_bus_berr;
  logic [31:2] tr_bus_paddr;

  logic [7:5]  k2_dev;
  logic [15:0] k2_csr;
  logic        dz_txdis, dz_baud38;
  logic        k2_rtc;
  logic [7:0]  io_leds;

  kmin #(.BERR_CLKS (BERR_CLKS)) u_kmin (
    .clk, .ce(cpu_ce), .rst_n(ce_rst_n), .cpu_rst_n(ce_cpu_rst_n),
    .ram_banks, .ram_bank16,
    .io_fitted ({1'b0, tc1_fitted, (HX && hx_fitted) || kn01}),
    .k1_fb, .k1_vint_clr,
    .kn02, .kn01, .mem_pace, .dz_txdis, .dz_baud38, .k2_ioint ({k2_dev, 2'b00, 1'b0, tc1_irq && tc1_fitted, hx_irq}), .k2_rtc, .k2_csr,
    .ram_req(k_req), .ram_we(k_we), .ram_addr(k_addr), .ram_be(k_be), .ram_wdata(k_wdata),
    .ram_burst(k_burst), .ram_take, .busy(k_busy), .ram_ack,
    .ram_last, .ram_rdata,
    .io_req, .io_rg, .io_we, .io_addr, .io_addr_tc0, .io_be, .io_wdata, .io_ack, .io_rdata, .io_berr,
    .tc_irq ({1'b0, tc1_irq && tc1_fitted, hx_irq}),
    .sys_irq, .halt, .timeout_irq, .msr16,
    .tr_valid, .tr_exc, .tr_pc, .tr_instr, .tr_exc_code, .tr_cause, .tr_epc, .tr_sr,
    .tr_mem_re, .tr_mem_we, .tr_mem_addr, .tr_mem_wdata, .tr_ld_data, .tr_uncached,
    .tr_bus_req, .tr_bus_paddr, .tr_bus_berr,
    .dbg_badvaddr, .dbg_int, .dbg_mer, .dbg_aer, .dbg_cnfg, .dbg_boot
  );

  // ------------------------------------------------------------ CPU debug
  // Sampled from the trace on cpu_ce clocks:
  //   0 PC (last retired)  1-8 the last 8 PC pages (PC[31:12]) entered,
  //   newest first  9 EPC  10 Cause  11 Status  12 BadVAddr
  //   13-16 exception counts by ExcCode (8 bits each): 13 Int Mod TLBL
  //   TLBS, 14 AdEL AdES IBE DBE, 15 Sys Bp RI CpU, 16 Ov, others, last
  //   code, all  17 interrupt inputs (Int5..0 in 29:24), instructions
  //   retired / 65536  18 bus errors, write timeouts (16 bits each)
  //   19 last bus error address  20 MER  21 error address  22 CPU ASIC
  //   timeout configuration (KN02: 20 CSR, 21 ERRADR, 22 CHKSYN)  23 boot register  24 RTC (A, B, C, periodic
  //   flags)  25 SCC1 data accesses (A w, A r, B w, B r)  26 SCC1 last TX
  //   A, B, B RR0 (DMA), DMA state  27 SCC1 TX DMA address  28 SCC1 DMA
  //   characters sent, received  29 SCC0 data accesses
  logic [31:0] dbg_badvaddr, dbg_mer, dbg_aer, dbg_cnfg, dbg_boot;
  logic [5:0]  dbg_int;
  logic [159:0] hx_dbg;             // HX: Bt459 test, CR2, signature; frames with underrun
  logic [31:0] dbg_rtc, dbg_scc1_cnt, dbg_scc1_last, dbg_scc_tptr, dbg_scc_dcnt, dbg_scc0_cnt;

  // Justification: (reg-a) the page history, counters, the last bus error
  // address and edges.
  logic [7:0][19:0] pg_h;
  logic [7:0]  n_exc [14];
  logic [7:0]  n_exc_all, last_code;
  logic [39:0] n_ret;
  logic [15:0] n_berr, n_tmo;
  logic [31:0] berr_a;
  logic        berr_d, tmo_d;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pg_h      <= '0;
      n_exc_all <= 8'd0;
      last_code <= 8'd0;
      n_ret     <= 40'd0;
      n_berr    <= 16'd0;
      n_tmo     <= 16'd0;
      berr_a    <= 32'd0;
      berr_d    <= 1'b0;
      tmo_d     <= 1'b0;
      for (int i = 0; i < 14; i++) n_exc[i] <= 8'd0;
    end else begin
      if (cpu_ce && tr_valid) begin
        n_ret <= n_ret + 40'd1;
        if (tr_pc[31:12] != pg_h[0]) pg_h <= {pg_h[6:0], tr_pc[31:12]};
        if (tr_exc) begin
          n_exc_all <= n_exc_all + 8'd1;
          last_code <= {3'd0, tr_exc_code};
          if (tr_exc_code <= 5'd12) n_exc[tr_exc_code[3:0]] <= n_exc[tr_exc_code[3:0]] + 8'd1;
          else                      n_exc[13] <= n_exc[13] + 8'd1;
        end
      end
      berr_d <= tr_bus_berr;
      tmo_d  <= timeout_irq;
      if (tr_bus_berr && !berr_d) begin
        n_berr <= n_berr + 16'd1;
        berr_a <= {tr_bus_paddr, 2'b00};
      end
      if (timeout_irq && !tmo_d) n_tmo <= n_tmo + 16'd1;
    end
  end

  always_comb begin
    dbg_cpu[0]  = tr_pc;
    for (int i = 0; i < 8; i++) dbg_cpu[1 + i] = {12'd0, pg_h[i]};
    dbg_cpu[9]  = tr_epc;
    dbg_cpu[10] = tr_cause;
    dbg_cpu[11] = tr_sr;
    dbg_cpu[12] = dbg_badvaddr;
    dbg_cpu[13] = {n_exc[0], n_exc[1], n_exc[2], n_exc[3]};
    dbg_cpu[14] = {n_exc[4], n_exc[5], n_exc[6], n_exc[7]};
    dbg_cpu[15] = {n_exc[8], n_exc[9], n_exc[10], n_exc[11]};
    dbg_cpu[16] = {n_exc[12], n_exc[13], last_code, n_exc_all};
    dbg_cpu[17] = {2'd0, dbg_int, n_ret[39:16]};
    dbg_cpu[18] = {n_berr, n_tmo};
    dbg_cpu[19] = berr_a;
    dbg_cpu[20] = dbg_mer;
    dbg_cpu[21] = dbg_aer;
    dbg_cpu[22] = dbg_cnfg;
    dbg_cpu[23] = dbg_boot;
    dbg_cpu[24] = dbg_rtc;
    dbg_cpu[25] = dbg_scc1_cnt;
    dbg_cpu[26] = dbg_scc1_last;
    dbg_cpu[27] = dbg_scc_tptr;
    dbg_cpu[28] = dbg_scc_dcnt;
    dbg_cpu[29] = dbg_scc0_cnt;
    dbg_cpu[30] = {hx_dbg[63:56], hx_dbg[47:24]};
    dbg_cpu[31] = {hx_dbg[55:48], 8'd0, hx_dbg[15:0]};
  end
  assign dbg_hx = hx_dbg[159:64];

  // ------------------------------------------------------------ memory
  // Justification: (reg-a) the word being gathered, its address, the
  // write waiting for the memory port, and the port held for that write.
  logic [23:0] ld_bytes;
  logic [20:2] ld_wa;
  logic [31:0] ld_word;
  logic        ld_req, ld_own, ld_prev, ld_mark;

  logic        b_req, b_we;
  logic [29:2] b_paddr;
  logic [3:0]  b_be;
  logic [31:0] b_wdata;
  logic [5:0]  b_burst;

  // The machine's memory request one clock later: its address decode
  // ends in a register, not in the memory port. The request and payload
  // are held until the last ack, so the copy is too.
  // Justification: (reg-b) the decode of the CPU's address to the SDRAM
  // port and the word buffer.
  always_ff @(posedge clk) begin
    ram_req   <= k_req;
    ram_we    <= k_we;
    ram_addr  <= k_addr;
    ram_be    <= k_be;
    ram_wdata <= k_wdata;
    ram_burst <= k_burst;
  end

  // Justification: (reg-a) a CPU transaction under way (from its first
  // clock to its last ack), the DMA word granted and its payload, an
  // access outside memory answered without one.
  logic        cpu_act, dma_own, dma_nomem;
  logic        dma_req, dma_we, dma_ack;
  logic [31:2] dma_pa;
  logic [3:0]  dma_be;
  logic [31:0] dma_wdata, dma_rdata;
  logic        dma_aux;
  logic [29:2] dm_paddr;
  logic        dm_we;
  logic [3:0]  dm_be;
  logic [31:0] dm_wdata;
  logic        dma_grant;

  r3000_bus_ce #(.PA_HI(29)) u_bce (
    .clk, .ce(cpu_ce), .ce_next(cpu_ce_next), .rst_n(ce_rst_n),
    .s_req   (ram_req),
    .s_take  (ram_take),
    .s_we    (ram_we),
    .s_paddr (ram_addr),
    .s_be    (ram_be),
    .s_wdata (ram_wdata),
    .s_burst (ram_burst),
    .s_ack   (ram_ack),
    .s_last  (ram_last),
    .s_rdata (ram_rdata),
    .m_ready (bce_ready),
    .m_req   (b_req),
    .m_we    (b_we),
    .m_paddr (b_paddr),
    .m_be    (b_be),
    .m_wdata (b_wdata),
    .m_burst (b_burst),
    .m_ack   (m_ack && !ld_own && !dma_own),
    .m_last  (m_last && !ld_own && !dma_own),
    .m_rdata
  );

  // ROM loader: four bytes make a word, written while the CPU is in reset.
  // The write takes the memory port (ld_own) only when no transaction of
  // the CPU side is under way (b_req is held until its last ack): one the
  // CPU started before the load finishes first, with its own acks.

  // A load ends with a write of 0 over the KN01 PROM's warm-start mark
  // (0x1863 in the LANCE buffer's last word), which the memory keeps
  // across core loads: a loaded core powers up cold, a reset stays warm.

  // a byte that completes a word: the last of four, or an option ROM's
  logic ld_last, ld_opt;
  always_ff @(posedge clk) begin
    ld_prev <= rom_load;
    if (!rst_n)                       ld_mark <= 1'b0;
    else if (ld_prev && !rom_load)    ld_mark <= 1'b1;
    else if (!ld_req)                 ld_mark <= 1'b0;
  end
  assign ld_opt  = rom_addr[19:18] == 2'b10;
  assign ld_last = ld_opt ? rom_addr[17:16] == 2'd0 : rom_addr[1:0] == 2'd3;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ld_req <= 1'b0;
    end else if (ld_req) begin
      if (ld_own && m_ack) ld_req <= 1'b0;
    end else if (ld_mark) begin
      ld_req <= 1'b1;
    end else if (rom_load && rom_wr && ld_last) begin
      ld_req <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n)                                        ld_own <= 1'b0;
    else if (ld_own)                                   ld_own <= !m_ack;
    else if (ld_req && !b_req && !cpu_act && !dma_own) ld_own <= 1'b1;
  end

  // DMA (LANCE, SCSI, SCC): one word, its payload held here from the grant
  // to the ack

  assign dma_grant = dma_req && !dma_own && !dma_nomem && !b_req && !cpu_act && !ld_req &&
                     !ld_own && !rom_load && m_ready;

  always_ff @(posedge clk) begin
    if (!rst_n)                                    cpu_act <= 1'b0;
    else if (b_req && m_ack && m_last && !ld_own)  cpu_act <= 1'b0;
    else if (b_req)                                cpu_act <= 1'b1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      dma_own   <= 1'b0;
      dma_nomem <= 1'b0;
    end else begin
      dma_nomem <= 1'b0;
      if (dma_own && m_ack) dma_own <= 1'b0;
      else if (dma_grant) begin
        if (dma_aux || decode(dma_pa[31:18], ram_banks, msr16) == RG_RAM) dma_own <= 1'b1;
        else dma_nomem <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (dma_grant) begin
      dm_paddr <= dma_aux ? {1'b1, 8'd0, kn01, dma_pa[19:2]}
                          : {3'b000, ram_word(dma_pa[26:2], msr16, ram_bank16)};
      dm_we    <= dma_we;
      dm_be    <= dma_be;
      dm_wdata <= dma_wdata;
    end
  end

  // Justification: (reg-b) mem_idle: off the memory paths for the settings.
  always_ff @(posedge clk) mem_idle <= !k_busy && !b_req && !cpu_act && !dma_req && !dma_own && !ld_own;

  assign dma_ack   = (dma_own && m_ack) || dma_nomem;
  assign dma_rdata = dma_nomem ? 32'd0 : m_rdata;

  always_ff @(posedge clk) begin
    if (rom_load && rom_wr && !ld_req) begin
      if (ld_opt) begin
        ld_word <= {4{rom_data}};
        ld_wa   <= {3'b010, rom_addr[15:0]};
      end else begin
        unique case (rom_addr[1:0])
          2'd0: ld_bytes[7:0]   <= rom_data;
          2'd1: ld_bytes[15:8]  <= rom_data;
          2'd2: ld_bytes[23:16] <= rom_data;
          default: begin
            ld_word <= {rom_data, ld_bytes};
            ld_wa   <= rom_addr[19] ? {3'b100, rom_addr[17:2]} : {2'b00, rom_addr[18:2]};
          end
        endcase
      end
    end
    if (ld_mark && !ld_req) begin
      ld_word <= '0;
      ld_wa   <= 19'h67FFF;    // 0xB901FFFC
    end
  end

  assign rom_wait  = ld_req;
  // the memory is up and loaded (else the CPU is held in reset); the CPU
  // side also waits while the LANCE has the port or is about to take it,
  // but a transaction it started runs to its last ack
  assign mem_up    = m_ready && !rom_load && !ld_req && !ld_mark;
  assign bce_ready = (mem_up || (m_ready && cpu_act)) && !dma_own && !(dma_req && !cpu_act);
  assign m_req     = ld_own || dma_own || b_req;
  assign m_we      = ld_own || (dma_own ? dm_we : b_we);
  assign m_paddr   = ld_own ? {1'b1, 8'd0, ld_wa} : dma_own ? dm_paddr : b_paddr;
  assign m_be      = ld_own ? 4'hF : dma_own ? dm_be : b_be;
  assign m_wdata   = ld_own ? ld_word : dma_own ? dm_wdata : b_wdata;
  assign m_burst   = (ld_own || dma_own) ? 6'd1 : b_burst;

  // ------------------------------------------------------------ slots
  logic        sys_req, sys_ack, tc0_req, tc0_ack;
  logic [31:0] sys_rdata, tc0_rdata;

  assign sys_req = io_req && io_rg == RG_SYS;
  assign tc0_req = io_req && io_rg == RG_TC0 && (hx_fitted || kn01);
  assign tc1_req   = io_req && io_rg == RG_TC1 && tc1_fitted;
  assign tc1_we    = io_we;
  assign tc1_addr  = io_addr[23:2];
  assign tc1_be    = io_be;
  assign tc1_wdata = io_wdata;

  // the SCSI bus to the targets, the mouse's line
  logic       sb_sel, sb_atn, sb_ack, sb_rst, sb_drop, sb_sel_done, sb_sel_ok, sb_bsy, sb_req;
  logic [2:0] sb_id, sb_phase;
  logic [7:0] sb_dout, sb_din;
  logic       mouse_txd;

  kmin_ioasic u_io (
    .clk, .rst_n,
    .kn02, .kn01,
    .k2_baud38 (dz_baud38),
    .k2_txdis  (dz_txdis),
    .k2_ioint  (k2_dev),
    .rtc_irq   (k2_rtc),
    .req_i   (sys_req),
    .we_i    (io_we),
    .addr_i  (io_addr[23:2]),
    .be_i    (io_be),
    .wdata_i (io_wdata),
    .take  (cpu_ce),
    .ack   (sys_ack),
    .rdata (sys_rdata),
    .irq   (sys_irq),
    .timeout_irq,
    .lance_rst_n (cpu_run),
    .dma_req, .dma_aux, .dma_we, .dma_pa, .dma_be, .dma_wdata, .dma_ack, .dma_rdata,
    .net_tx_valid, .net_tx_data, .net_tx_last, .net_tx_abort, .net_tx_ready,
    .net_rx_valid, .net_rx_data, .net_rx_last, .net_rx_ready,
    .scc0_rxd ({scc0_rxd[1] && mouse_txd, scc0_rxd[0]}),
    .scc0_txd,
    .scc1_rxd,
    .scc1_txd,
    .leds  (io_leds),
    .sb_sel, .sb_id, .sb_atn, .sb_ack, .sb_dout, .sb_rst, .sb_drop,
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .dbg_asc_cmds (dbg_scsi[0]),
    .dbg_asc_regs (dbg_scsi[1]),
    .dbg_asc_tc   (dbg_scsi[2]),
    .dbg_asc_cfg  (dbg_scsi[3]),
    .dbg_asc_err  (dbg_scsi[4]),
    .dbg_dma_ptr  (dbg_scsi[5]),
    .dbg_dma_next (dbg_scsi[6]),
    .dbg_csr      (dbg_scsi[7]),
    .dbg_sir      (dbg_scsi[8]),
    .dbg_simr     (dbg_scsi[9]),
    .dbg_dma      (dbg_scsi[10]),
    .dbg_scc1_cnt, .dbg_scc1_last, .dbg_scc_tptr, .dbg_scc_dcnt, .dbg_scc0_cnt, .dbg_rtc, .dbg_s1int, .dbg_s1arx,
    .rtc_h_we, .rtc_h_addr, .rtc_h_wd, .rtc_h_rd, .rtc_h_seed, .rtc_h_time, .rtc_nv_chg
  );

  // ------------------------------------------------------------ SCSI targets

  // the CD's device (ID 4) is shared by the target and the CD-DA player
  logic [6:0][31:0] tg_lba;
  logic [6:0][5:0]  tg_blk_cnt;
  logic [6:0]       tg_rd, tg_wr, tg_ack;
  logic             cd_reset, cd_rstd, st_v;
  logic [2:0]       cd_play;
  logic [3:0]       st_i;
  logic [7:0]       st_d;
  logic [19:0]      cd_pos;
  logic [31:0]      cd_vol;
  logic [31:0] cdd_lba;
  logic [5:0]  cdd_blk_cnt;
  logic        cdd_rd, cdd_wr, cdd_tack;

  assign sd_lba     = {tg_lba[6:5], cdd_lba, tg_lba[3:0]};
  assign sd_blk_cnt = {tg_blk_cnt[6:5], cdd_blk_cnt, tg_blk_cnt[3:0]};
  assign sd_rd      = {tg_rd[6:5], cdd_rd, tg_rd[3:0]};
  assign sd_wr      = {tg_wr[6:5], cdd_wr, tg_wr[3:0]};
  assign tg_ack     = {sd_ack[6:5], cdd_tack, sd_ack[3:0]};

  kmin_cdda u_cdda (
    .clk, .rst_n,
    .img_mounted (img_mounted[4]), .cd_reset,
    .st_v, .st_i, .st_d, .cd_play, .cd_pos, .cd_rstd, .cd_vol,
    .t_rd (tg_rd[4]), .t_wr (tg_wr[4]), .t_lba (tg_lba[4]), .t_blk_cnt (tg_blk_cnt[4]), .t_ack (cdd_tack),
    .sd_lba (cdd_lba), .sd_blk_cnt (cdd_blk_cnt), .sd_rd (cdd_rd), .sd_wr (cdd_wr), .sd_ack (sd_ack[4]),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr,
    .cr_rd (cd_ring_rd), .cr_we (cd_ring_we), .cr_addr (cd_ring_addr), .cr_din (cd_ring_din),
    .cr_busy (cd_ring_busy), .cr_dout (cd_ring_dout), .cr_dout_ready (cd_ring_dout_ready),
    .audio_l (cd_audio_l), .audio_r (cd_audio_r), .dbg (dbg_cd)
  );

  kmin_scsi_tgt #(.DISK_DDR(DISK_DDR)) u_tgt (
    .clk, .rst_n, .cpu_rst(!cpu_run), .guard(disk_guard ? 7'b1001111 : 7'd0), .halt(disk_halt),
    .sb_sel, .sb_id, .sb_atn, .sb_ack, .sb_dout, .sb_rst, .sb_drop,
    .sb_sel_done, .sb_sel_ok, .sb_bsy, .sb_req, .sb_phase, .sb_din,
    .id6_tape, .img_mounted, .img_readonly, .img_size,
    .sd_lba (tg_lba), .sd_blk_cnt (tg_blk_cnt), .sd_rd (tg_rd), .sd_wr (tg_wr), .sd_ack (tg_ack),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_din, .sd_buff_wr,
    .dk_act, .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout, .dk_dout_ready,
    .cd_reset, .st_v, .st_i, .st_d, .cd_play, .cd_pos, .cd_rstd, .cd_vol,
    .dbg_bus    (dbg_scsi[11]),
    .dbg_cdb0   (dbg_scsi[12]),
    .dbg_cdb1   (dbg_scsi[13]),
    .dbg_cdb2   (dbg_scsi[14]),
    .dbg_lba    (dbg_scsi[15]),
    .dbg_blocks (dbg_scsi[16]),
    .dbg_sd     (dbg_scsi[17]),
    .dbg_sense  (dbg_scsi[18]),
    .dbg_cnt    (dbg_scsi[19]),
    .dbg_tape   (dbg_scsi[20]),
    .dbg_tlen   (dbg_scsi[21]),
    .dbg_units  (dbg_scsi[22]),
    .dbg_tpos   (dbg_scsi[23])
  );

  // ------------------------------------------------------------ mouse
  kmin_vsxxx u_mouse (
    .clk, .rst_n, .ps2_mouse,
    .rxd (scc0_txd[1]), .txd (mouse_txd)
  );

  logic hx_irq_slot;

  // the KN01's video in front of the HX's slot
  logic        h_req, h_ack, k_ack, kv_req, kv_we;
  logic [23:2] kv_addr;
  logic [3:0]  kv_be;
  logic [31:0] kv_wdata, h_rdata, k_rdata;
  logic        h_ce, h_de, h_hs, h_vs, k_ce, k_de, k_hs, k_vs;
  logic [7:0]  h_r, h_g, h_b, k_r, k_g, k_b;
  logic        sc_ce, sc_act, sc_de, sc_hs, sc_vs;
  logic [7:0]  sc_pix;
  logic [11:0] sc_px, sc_py;

  kn01_fb u_k1fb (
    .clk, .rst_n, .clk_pix,
    .fb    (HX ? k1_fbtype : 2'd0),
    .req   (tc0_req && kn01),
    .we    (io_we),
    .addr  (io_addr_tc0),
    .be    (io_be),
    .wdata (io_wdata),
    .take  (cpu_ce),
    .ack   (k_ack),
    .rdata (k_rdata),
    .v_req (kv_req), .v_we (kv_we), .v_addr (kv_addr), .v_be (kv_be), .v_wdata (kv_wdata),
    .v_ack (h_ack), .v_rdata (h_rdata),
    .sc_ce, .sc_act, .sc_de, .sc_hs, .sc_vs, .sc_pix, .sc_px, .sc_py,
    .ce_pix (k_ce), .de (k_de), .hs (k_hs), .vs (k_vs), .r (k_r), .g (k_g), .b (k_b),
    .csr (k1_fb), .vint_clr (k1_vint_clr)
  );

  assign h_req     = kn01 ? kv_req : tc0_req;
  assign tc0_ack   = kn01 ? k_ack : h_ack;
  assign tc0_rdata = kn01 ? k_rdata : h_rdata;
  assign {ce_pix, de, hs, vs, vid_r, vid_g, vid_b} =
         kn01 ? {k_ce, k_de, k_hs, k_vs, k_r, k_g, k_b} : {h_ce, h_de, h_hs, h_vs, h_r, h_g, h_b};

  generate if (HX) begin : g_hx
    hx_slot u_hx (
      .clk, .rst_n, .clk_pix, .native(hx_native),
      .authentic (hx_speed != 2'd2),
      .tc_2x     (kn02),
      .pace_2x   (hx_speed == 2'd1),
      .clr       (!cpu_run),
      .cx        (hx_cx || kn01),
      .kn01,
      .mono  (k1_fbtype == 2'd1),
      .req   (h_req),
      .we    (kn01 ? kv_we : io_we),
      .addr  (kn01 ? kv_addr : io_addr_tc0),
      .be    (kn01 ? kv_be : io_be),
      .wdata (kn01 ? kv_wdata : io_wdata),
      .take  (cpu_ce),
      .ack   (h_ack),
      .rdata (h_rdata),
      .irq   (hx_irq_slot),
      .mem_addr (hx_addr), .mem_burst (hx_burst), .mem_rd (hx_rd), .mem_we (hx_we),
      .mem_din (hx_din), .mem_be (hx_be), .mem_busy (hx_busy), .mem_dout (hx_dout),
      .mem_dout_ready (hx_dout_ready),
      .sc_ce, .sc_act, .sc_de, .sc_hs, .sc_vs, .sc_pix, .sc_px, .sc_py,
      .ce_pix(h_ce), .de(h_de), .hs(h_hs), .vs(h_vs), .r(h_r), .g(h_g), .b(h_b), .dbg(hx_dbg),
      .fb_en, .fb_format, .fb_width, .fb_height, .fb_base, .fb_stride,
      .fb_pal_wr, .fb_pal_addr, .fb_pal_dout
    );
  end else begin : g_nohx
    assign {h_ack, h_rdata, hx_irq_slot} = '0;
    assign {hx_addr, hx_burst, hx_rd, hx_we, hx_din, hx_be} = '0;
    assign {h_ce, h_de, h_hs, h_vs, h_r, h_g, h_b, hx_dbg} = '0;
    assign {sc_ce, sc_act, sc_de, sc_hs, sc_vs, sc_pix, sc_px, sc_py} = '0;
    assign {fb_en, fb_format, fb_width, fb_height, fb_base, fb_stride} = '0;
    assign {fb_pal_wr, fb_pal_addr, fb_pal_dout} = '0;
    logic unused_k1v;
    assign unused_k1v = ^{kv_req, kv_we, kv_addr, kv_be, kv_wdata, h_req, hx_native};
  end endgenerate

  assign hx_irq = hx_irq_slot && hx_fitted;

  // ------------------------------------------------------------ back ends
  assign io_ack   = io_rg == RG_SYS ? sys_ack : io_rg == RG_TC1 ? tc1_ack : tc0_ack;
  assign io_rdata = io_rg == RG_SYS ? sys_rdata : io_rg == RG_TC1 ? tc1_rdata : tc0_rdata;
  assign io_berr  = 1'b0;

  assign leds      = kn02 || kn01 ? k2_csr[7:0] : io_leds;

  assign io_valid  = io_req && io_ack && cpu_ce;
  assign io_we_o   = io_we;
  assign io_addr_o = io_addr;
  assign io_data_o = io_we ? io_wdata : io_rdata;

  logic unused;
  assign unused = ^{k2_csr[15:8], hx_cx, hx_dbg[23:16], tc0_req, hx_speed, tr_bus_req, tr_bus_paddr, tr_bus_berr, hx_busy, hx_dout,
                    hx_dout_ready};

endmodule
