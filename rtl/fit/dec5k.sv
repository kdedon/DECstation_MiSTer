// DECstation 5000/1xx (KN02-BA), 5000/200 (KN02) or 3100/2100 (KN01; cfg_model) behind the
// MiSTer shell, one 100 MHz clock: kmin_core (CPU, board, system slot, HX
// in slot 0) with the first S MB of memory in SDRAM (r3000_sdram) and the
// rest in DDR3 (r3000_ddr: 0x24000000-0x2FFFFFFF, then from 0x31000000),
// the ROMs and option buffers in the aux area at the top of the SDRAM
// module (aux word bit 20, the KN01 ROM, the MB below); S by the module hps_io reports (sdram_sz): 96 MB on 128 MB, 48 on
// 64 MB (and when unknown), 16 on 32 MB. The HX's VRAM and option ROM
// in DDR3 (hx_ddr), the console (SCC1 B) on the UART, the LANCE's frames
// through Main's DEC support (net_ring, a frame ring in DDR3 at
// NET_BASE beside the HX area), the disks' blocks at DISK_BASE, the CD
// player's ring at CD_BASE; ddr_arb shares the port: the HX first, then
// memory, then the network ring, then the CD's with the disks' blocks).
// Keyboard and mouse from hps_io's PS/2 events. SCSI targets on the
// block devices; the RTC's NVRAM on one more (dec_nvram), its time from
// hps_io's RTC; cfg_dbg puts a debug overlay page (dbg_overlay: SCSI or
// CPU) on the picture, unless DEC_NO_DEBUG leaves the overlay out.
// The picture and the overlays are on clk_pix (vid_*, ce_pix): the CX's
// and the 3100's raster at 69.1968 MHz, the HX's own at 130.808 MHz
// (hx_native) or its scaler raster at 88.009 MHz.
//
// With LOFI, a LoFi audio card (lofi_card: the DSP56001 running the
// host's firmware) in TURBOchannel slot 1, on its own clock clk_lofi
// (LOFI_HZ); cfg_lofi fits it (at the next reset), its output joins the
// mix at cfg_lofi_vol.
//
// Loads (ioctl, bytes), holding the CPU in reset:
//   sys_load   the system ROMs (kmin_core): 0x00000 KN02-BA, 0x40000 KN02-AA,
//              0xC0000 KN01; 0x80000-0xBFFFF and bytes past 1 MB dropped
//   acc_load   the accessory ROMs: 0x00000 HX (a file may end there), 0x20000
//              PMAZ-AA, 0x28000 PMAD-AA, 0x30000 CX, 0x40000 LK401 (4 KB),
//              0x41000 LoFi (2 KB)
// A slot 0 card whose ROM is missing or all zero is not fitted. cfg_* are OSD
// settings, quasi-static; memory size and slot 0 are taken while the CPU
// is in reset, so they take effect at the next reset.
//
// Registers stepped by the machine clock enable are inside kmin_core (see
// there and the SDC); everything here runs every clock.
`default_nettype none

module dec5k #(
  parameter logic [28:0] NET_BASE = 29'h0610_0000,    // byte 0x30800000
  parameter logic [28:0] DISK_BASE = 29'h0614_0000,   // byte 0x30A00000: the disks' blocks, 8 KB
  parameter logic [28:0] CD_BASE  = 29'h0618_0000,    // byte 0x30C00000: the CD player's ring, 1 MB
  parameter logic [28:0] RAM_BASE = 29'h0480_0000,    // byte 0x24000000: memory past S in DDR3
  parameter logic [47:0] MAC      = 48'h08002B1770EA, // the station address ROM's
  parameter bit          LOFI     = 1'b0,
  parameter int          LOFI_HZ  = 26666667
) (
  input  logic        clk,          // 100 MHz
  input  logic        clk_lofi,     // the LoFi card's clock (LOFI_HZ), asynchronous to clk
  input  logic        clk_pix,      // the video's pixel clock, asynchronous to clk
  input  logic        hx_native,    // the HX at its own timing (quasi-static)
  input  logic        pll_locked,
  input  logic        reset,        // CPU reset request, synchronous to clk

  input  logic [2:0]  cfg_speed,    // CPU: the model's own (33.3 or 25), 50, 20, 25, 33.3 MHz
  input  logic [1:0]  cfg_hx_speed, // Auto (25 MHz on the 5000/200), 12.5 MHz, 25 MHz, Fast
  input  logic [1:0]  cfg_model,    // 5000/1xx (KN02-BA), 5000/200 (KN02), 3100 (KN01)
  input  logic [2:0]  cfg_mem,      // KN02-BA: 32, 48, 64, 96, 128, 8, 16, 112 MB
  input  logic [1:0]  cfg_k2mem,    // KN02: SDRAM only (S), 128, 256, 480 MB
  input  logic [2:0]  cfg_k1mem,    // KN01: 24, 4, 8, 12, 16, 20 MB (4 MB banks)
  input  logic        cfg_k1_2100,  // KN01: a 2100 (12.5 MHz Authentic), else a 3100
  input  logic [1:0]  cfg_k1fb,     // KN01 frame buffer: colour, mono, none
  input  logic [15:0] sdram_sz,     // hps_io: 15 valid, 14 not a size, 1:0 3 128 MB, 2 64, 1 32
  input  logic        cfg_hx,       // a frame buffer in slot 0
  input  logic        cfg_cx,       // that frame buffer is a CX (PMAG-BA), else an HX
  input  logic [2:0]  cfg_net,      // network: off, eth0, eth1, wlan0, tap0, macvlan
  input  logic [1:0]  cfg_dbg,      // debug overlay: off, SCSI, CPU
  input  logic [4:0]  cfg_tz,       // local zone: 0 as-is, 1-12 UTC-1..-12, 13-26 UTC+1..+14
  input  logic        cfg_id6_tape, // SCSI ID 6: a tape (else a disk)
  input  logic        cfg_guard,    // stop the CPU when a used disk changes, until a reset
  input  logic        cfg_led_ovl,  // the four LK401 lights drawn bottom right
  input  logic [1:0]  cfg_beep,     // beeper volume: Normal, Low, Off, High
  input  logic [1:0]  cfg_cd_vol,   // CD audio: -12, -6, 0, -18 dB
  input  logic        cfg_lofi,     // LoFi in slot 1
  input  logic [1:0]  cfg_lofi_vol, // LoFi output: -6, 0, -12, -18 dB

  input  logic        sys_load,
  input  logic        acc_load,     // the accessory ROMs
  input  logic        ld_wr,
  input  logic [26:0] ld_addr,
  input  logic [7:0]  ld_data,
  output logic        ld_wait,

  // block devices: SCSI disks 0, 1, 5, 6 (IDs 0-3), CD-ROM 2 (ID 4), the
  // RTC's NVRAM 3, tape 4 (ID 5), disk or tape 7 (ID 6)
  input  logic [7:0]        img_mounted,
  input  logic              img_readonly,
  input  logic [63:0]       img_size,
  output logic [7:0][31:0]  sd_lba,
  output logic [7:0][5:0]   sd_blk_cnt,
  output logic [7:0]        sd_rd,
  output logic [7:0]        sd_wr,
  input  logic [7:0]        sd_ack,
  input  logic [13:0]       sd_buff_addr,
  input  logic [7:0]        sd_buff_dout,
  output logic [7:0][7:0]   sd_buff_din,
  input  logic              sd_buff_wr,
  input  logic [64:0]       rtc,          // hps_io RTC

  output logic        sdram_clk,
  output logic        sdram_cke,
  output logic [12:0] sdram_a,
  output logic [1:0]  sdram_ba,
  inout  wire  [15:0] sdram_dq,
  output logic        sdram_dqml,
  output logic        sdram_dqmh,
  output logic        sdram_ncs,
  output logic        sdram_nras,
  output logic        sdram_ncas,
  output logic        sdram_nwe,

  input  logic        ddr_busy,
  output logic [7:0]  ddr_burstcnt,
  output logic [28:0] ddr_addr,
  input  logic [63:0] ddr_dout,
  input  logic        ddr_dout_ready,
  output logic        ddr_rd,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be,
  output logic        ddr_we,

  input  logic        uart_rxd,
  output logic        uart_txd,

  input  logic [10:0] ps2_key,      // hps_io: LK401 keyboard
  input  logic [24:0] ps2_mouse,    // hps_io: VSXXX-AA mouse

  // clk_pix
  output logic        ce_pix,
  output logic        hs,
  output logic        vs,
  output logic        de,
  output logic [7:0]  vid_r,
  output logic [7:0]  vid_g,
  output logic [7:0]  vid_b,
  // clk
  output logic [15:0] audio_l,      // CD audio, the keyboard beeper and the LoFi
  output logic [15:0] audio_r,
  output logic [7:0]  leds,         // CSR LEDs
  output logic [3:0]  kbd_leds,     // LK401 Hold Screen, Lock, Compose, Wait (3:0 as the LED command)
  output logic        cpu_run,
  output logic        disk_halt,    // stopped by cfg_guard
  output logic        cx_run        // a 1024x864 picture: a CX in slot 0, or the 3100's frame buffer
);

  // ---------------------------------------------------------------- reset
  // Justification: (reg-c) PLL lock release synchronizer.
  logic [2:0] lock_s;
  always_ff @(posedge clk or negedge pll_locked) begin
    if (!pll_locked) lock_s <= 3'b000;
    else             lock_s <= {lock_s[1:0], 1'b1};
  end
  wire rst_n = lock_s[2];

  // ---------------------------------------------------------------- ROM loads
  // the accessory file's 64 KB parts 0-3, the LK401 and LoFi ROMs after them
  wire       acc_lo   = acc_load && ld_addr[26:18] == 9'd0;
  wire       acc_opt  = acc_lo && ld_addr[17:16] == 2'd2;      // PMAZ-AA, PMAD-AA
  wire       sys_mb   = sys_load && ld_addr[26:20] == 7'd0 && ld_addr[19:18] != 2'b10;
  // Justification: (reg-a) an HX and a CX ROM are in. (reg-b) the LK401
  // and LoFi loads, the strobe with them; ld_addr and ld_data hold past
  // ld_wr; the accessory load's start.
  logic      hx_in, cx_in, kbd_ld_q, lofi_ld_q, ld_wr_q, acc_ld_q;
  // the HX and CX ROMs of the accessory file
  logic        hl_wr;
  logic [17:0] hl_addr;
  assign hl_wr   = ld_wr && acc_lo && !acc_opt;
  assign hl_addr = {ld_addr[17] ? 2'b10 : {1'b0, ld_addr[16]}, ld_addr[15:0]};
  always_ff @(posedge clk) begin
    acc_ld_q <= acc_load;
    if (!rst_n) begin
      {hx_in, cx_in, kbd_ld_q, lofi_ld_q, ld_wr_q} <= '0;
    end else begin
      if (acc_load && !acc_ld_q) begin
        {hx_in, cx_in} <= '0;
      end else begin
        if (hl_wr && ld_data != 8'd0 && !hl_addr[17]) hx_in  <= 1'b1;
        if (hl_wr && ld_data != 8'd0 && hl_addr[17])  cx_in  <= 1'b1;
      end
      ld_wr_q   <= ld_wr;
      kbd_ld_q  <= acc_load && ld_addr[26:12] == 15'h40;
      lofi_ld_q <= acc_load && ld_addr[26:11] == 16'h82;
    end
  end

  // ---------------------------------------------------------------- settings
  // the model, memory size, SDRAM split and slot 0 are taken while the
  // CPU is held in reset and no memory word is under way, so a change
  // applies at the next reset and never under a running access; the CPU
  // stays in reset until they have been taken once (cfg_tk). What the
  // memory map derives from them (banks, bank size, the SDRAM's share) is
  // computed before the register, so the address decode sees only flops.
  logic [1:0] sdsz;
  assign sdsz = sdram_sz[15] && !sdram_sz[14] && sdram_sz[1:0] != 2'd0 ? sdram_sz[1:0] : 2'd2;

  // S in 16 MB units, the aux area's MB in the SDRAM (odd: the KN01 ROM in
  // the MB below)
  logic [4:0] s16_d;
  logic [6:0] aux_mb_d;
  always_comb begin
    unique case (sdsz)
      2'd3:    {s16_d, aux_mb_d} = {5'd6, 7'd127};
      2'd1:    {s16_d, aux_mb_d} = {5'd1, 7'd31};
      default: {s16_d, aux_mb_d} = {5'd3, 7'd63};
    endcase
  end

  logic [3:0] b1_banks, b2_banks;
  logic       b1_bank16, b2_bank16;
  // KN02: modules of 32 MB, or 8 MB for S; 480 MB needs S of 48 MB or more
  always_comb begin
    unique case (cfg_k2mem)
      2'd0:    {b2_banks, b2_bank16} = sdsz == 2'd3 ? {4'd3, 1'b1} : sdsz == 2'd1 ? {4'd2, 1'b0}
                                                                   : {4'd6, 1'b0};
      2'd1:    {b2_banks, b2_bank16} = {4'd4, 1'b1};
      2'd2:    {b2_banks, b2_bank16} = {4'd8, 1'b1};
      default: {b2_banks, b2_bank16} = {sdsz == 2'd1 ? 4'd14 : 4'd15, 1'b1};
    endcase
  end
  always_comb begin
    unique case (cfg_mem)
      3'd0:    {b1_banks, b1_bank16} = {4'd2, 1'b1};    // 32 MB
      3'd1:    {b1_banks, b1_bank16} = {4'd3, 1'b1};    // 48 MB
      3'd2:    {b1_banks, b1_bank16} = {4'd4, 1'b1};    // 64 MB
      3'd3:    {b1_banks, b1_bank16} = {4'd6, 1'b1};    // 96 MB
      3'd4:    {b1_banks, b1_bank16} = {4'd8, 1'b1};    // 128 MB
      3'd5:    {b1_banks, b1_bank16} = {4'd2, 1'b0};    // 8 MB: 2 x 4 MB
      3'd6:    {b1_banks, b1_bank16} = {4'd1, 1'b1};    // 16 MB
      default: {b1_banks, b1_bank16} = {4'd7, 1'b1};    // 112 MB
    endcase
  end

  // Justification: (reg-a) the settings the machine runs with, and the
  // memory map they give.
  logic       hx_q, cx_q, lofi_q, kn02_q, kn01_q, k1_2100_q;
  logic [1:0] k1fb_q;
  logic [1:0] model_q;
  logic [3:0] ram_banks;
  logic       ram_bank16;
  logic [4:0] s16;
  logic [6:0] aux_mb;
  logic cfg_take, mem_idle;
  assign cfg_take = !cpu_run && mem_idle;
  always_ff @(posedge clk) begin
    if (cfg_take) begin
      model_q    <= cfg_model == 2'd3 ? 2'd0 : cfg_model;
      kn02_q     <= cfg_model == 2'd1;
      kn01_q     <= cfg_model == 2'd2;
      k1_2100_q  <= cfg_k1_2100;
      k1fb_q     <= cfg_k1fb == 2'd0 ? 2'd2 : cfg_k1fb == 2'd1 ? 2'd1 : 2'd0;
      // the 3100 has no TURBOchannel
      hx_q       <= cfg_hx && cfg_model != 2'd2 && (cfg_cx ? cx_in : hx_in);
      cx_q       <= cfg_cx;
      lofi_q     <= cfg_lofi && LOFI && cfg_model != 2'd2;
      unique case (cfg_model)
        2'd1:    {ram_banks, ram_bank16} <= {b2_banks, b2_bank16};
        2'd2:    {ram_banks, ram_bank16} <= {cfg_k1mem == 3'd0 || cfg_k1mem > 3'd5 ? 4'd6 : {1'b0, cfg_k1mem}, 1'b0};
        default: {ram_banks, ram_bank16} <= {b1_banks, b1_bank16};
      endcase
      {s16, aux_mb}           <= {s16_d, aux_mb_d};
    end
  end

  assign cx_run = (hx_q && cx_q) || (kn01_q && k1fb_q != 2'd0);

  // CPU speed; Authentic is the model's own
  logic [7:0] speed_num, speed_den;
  always_comb begin
    unique case (cfg_speed)
      3'd0:    {speed_num, speed_den} = kn01_q ? (k1_2100_q ? {8'd1, 8'd8}       // 12.5 MHz
                                                             : {8'd1, 8'd6}) :   // 16.67 MHz
                                        kn02_q ? {8'd1, 8'd4} : {8'd1, 8'd3};
      3'd1:    {speed_num, speed_den} = {8'd1, 8'd2};
      3'd2:    {speed_num, speed_den} = {8'd1, 8'd5};
      3'd3:    {speed_num, speed_den} = {8'd1, 8'd4};
      default: {speed_num, speed_den} = {8'd1, 8'd3};
    endcase
  end

  // ---------------------------------------------------------------- system
  logic        m_ready, m_req, m_we, m_ack, m_last;
  logic [29:2] m_paddr;
  logic [3:0]  m_be;
  logic [31:0] m_wdata, m_rdata;
  logic [5:0]  m_burst;
  logic [19:0] hx_addr;
  logic [7:0]  hx_burst, hx_be;
  logic        hx_rd, hx_we, hx_busy, hx_dout_ready;
  logic [63:0] hx_din, hx_dout;
  logic        sys_wait, hx_wait;
  logic [1:0]  scc1_txd, scc0_txd;
  // outputs not used here (frame buffer description, back end, trace)
  logic        fb_en, fb_pal_wr, cpu_ce;
  logic [4:0]  fb_format;
  logic [11:0] fb_width, fb_height;
  logic [31:0] fb_base;
  logic [13:0] fb_stride;
  logic [7:0]  fb_pal_addr;
  logic        net_tx_valid, net_tx_last, net_tx_abort, net_tx_ready, net_rx_valid, net_rx_last, net_rx_ready;
  logic [7:0]  net_tx_data, net_rx_data;
  logic [23:0] fb_pal_dout;
  logic        tr_valid, tr_exc, tr_mem_re, tr_mem_we, tr_uncached, io_valid, io_we_o;
  logic [31:0] tr_pc, tr_instr, tr_cause, tr_epc, tr_sr, tr_mem_addr, tr_mem_wdata, tr_ld_data;
  logic [31:0] io_data_o;
  logic [4:0]  tr_exc_code;
  logic [31:2] io_addr_o;

  logic                c_de, c_hs, c_vs;
  logic [7:0]          c_r, c_g, c_b;
  logic [23:0][31:0]   dbg_scsi;
  logic [31:0][31:0]   dbg_cpu;
  logic [2:0][31:0]    dbg_hx;
  logic [31:0]         dbg_s1int;
  logic [15:0]         dbg_s1arx;

  // SCSI ID to hps_io slot: 0 0, 1 1, 2 5, 3 6, 4 2, 5 4, 6 7; slot 3 is the NVRAM
  logic [6:0]       t_mounted, t_rd, t_wr, t_ack;
  logic [6:0][31:0] t_lba;
  logic [6:0][5:0]  t_blk_cnt;
  logic [6:0][7:0]  t_din;
  // img_size and img_readonly hold past the pulse, so a cycle's delay is safe
  logic [7:0] mounted = '0;
  logic       mnt_ro = 1'b0;
  always_ff @(posedge clk) begin
    mounted <= kmin_pkg::hps_mnt(img_mounted);
    mnt_ro  <= kmin_pkg::hps_mnt_ro(img_mounted[6:0], img_readonly);
  end
  assign t_mounted = kmin_pkg::hps_to_id(mounted);
  assign t_ack     = {sd_ack[7], sd_ack[4], sd_ack[2], sd_ack[6:5], sd_ack[1:0]};
  // the NVRAM file's slot
  logic        v_rd, v_wr;
  logic [31:0] v_lba;
  logic [5:0]  v_blk_cnt;
  logic [7:0]  v_din;
  // the requests through a flop: hps_io muxes them into its SPI reply, and
  // Main polls them far slower than a clock
  always_ff @(posedge clk) begin
    sd_rd <= {t_rd[6], t_rd[3:2], t_rd[5], v_rd, t_rd[4], t_rd[1:0]};
    sd_wr <= {t_wr[6], t_wr[3:2], t_wr[5], v_wr, t_wr[4], t_wr[1:0]};
  end
  assign sd_lba      = {t_lba[6], t_lba[3:2], t_lba[5], v_lba, t_lba[4], t_lba[1:0]};
  assign sd_blk_cnt  = {t_blk_cnt[6], t_blk_cnt[3:2], t_blk_cnt[5], v_blk_cnt, t_blk_cnt[4], t_blk_cnt[1:0]};
  assign sd_buff_din = {t_din[6], t_din[3:2], t_din[5], v_din, t_din[4], t_din[1:0]};

  logic [15:0] cd_l, cd_r, beep_a;
  // CD audio on the SCSI page, words 28-31
  logic [3:0][31:0] dbg_cd;

  logic        nv_busy;
  logic        rtc_h_we, rtc_h_seed, rtc_nv_chg;
  logic [5:0]  rtc_h_addr;
  logic [7:0]  rtc_h_wd, rtc_h_rd;
  logic [47:0] rtc_h_time;

  dec_nvram u_nvram (
    .clk, .rst_n, .rtc, .tz(cfg_tz), .model(model_q), .busy(nv_busy),
    .img_mounted(mounted[3]), .img_readonly(mnt_ro), .img_size,
    .sd_lba(v_lba), .sd_blk_cnt(v_blk_cnt), .sd_rd(v_rd), .sd_wr(v_wr), .sd_ack(sd_ack[3]),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din(v_din),
    .h_we(rtc_h_we), .h_addr(rtc_h_addr), .h_wd(rtc_h_wd), .h_rd(rtc_h_rd),
    .h_seed(rtc_h_seed), .h_time(rtc_h_time), .nv_chg(rtc_nv_chg)
  );

  logic        cd_ring_rd, cd_ring_we, cd_ring_busy, cd_ring_dout_ready;
  logic [16:0] cd_ring_addr;
  logic [63:0] cd_ring_din;

  logic        dk_act, dk_rd, dk_we, dk_busy, dk_dout_ready;
  logic [9:0]  dk_addr;
  logic [7:0]  dk_burst;
  logic [63:0] dk_din;

  // Justification: (reg-a) the settings were taken since the CPU reset
  // was last asked.
  logic cpu_rq, cfg_tk;
  assign cpu_rq = reset || acc_load || nv_busy;
  always_ff @(posedge clk) begin
    if (!rst_n)        cfg_tk <= 1'b0;
    else if (cfg_take) cfg_tk <= 1'b1;
    else if (cpu_rq)   cfg_tk <= 1'b0;
  end

  logic        kbd_txd;

  kmin_core #(.HX(1'b1), .DISK_DDR(1'b1)) u_core (
    .clk, .rst_n, .clk_pix, .hx_native,
    .cpu_reset  (cpu_rq || !cfg_tk),
    .speed_num, .speed_den, .ram_banks, .ram_bank16, .kn02(kn02_q), .kn01(kn01_q), .mem_pace(cfg_speed != 3'd1),
    .halt       (1'b0),
    .disk_guard (cfg_guard),
    .hx_fitted  (hx_q),
    .hx_cx      (cx_q),
    .hx_speed   (cfg_hx_speed == 2'd0 ? {1'b0, kn02_q} : cfg_hx_speed - 2'd1),
    .k1_fbtype  (k1fb_q),
    .rom_load   (sys_load || acc_load),
    .rom_wr     (ld_wr && (acc_opt || sys_mb)),
    .rom_addr   ({acc_load ? 4'h8 : ld_addr[19:16], ld_addr[15:0]}),
    .rom_data   (ld_data),
    .rom_wait   (sys_wait),
    .m_ready, .m_req, .m_we, .m_paddr, .m_be, .m_wdata, .m_burst, .m_ack, .m_last, .m_rdata,
    .hx_addr, .hx_burst, .hx_rd, .hx_we, .hx_din, .hx_be, .hx_busy, .hx_dout, .hx_dout_ready,
    .ce_pix, .de(c_de), .hs(c_hs), .vs(c_vs), .vid_r(c_r), .vid_g(c_g), .vid_b(c_b),
    .fb_en, .fb_format, .fb_width, .fb_height, .fb_base, .fb_stride,
    .fb_pal_wr, .fb_pal_addr, .fb_pal_dout,
    .tc1_fitted (lofi_q), .tc1_req, .tc1_we, .tc1_addr, .tc1_be, .tc1_wdata,
    .tc1_ack, .tc1_rdata, .tc1_irq,
    .id6_tape(cfg_id6_tape), .img_mounted(t_mounted), .img_readonly(mnt_ro), .img_size, .sd_lba(t_lba), .sd_blk_cnt(t_blk_cnt),
    .sd_rd(t_rd), .sd_wr(t_wr), .sd_ack(t_ack),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_din(t_din), .sd_buff_wr,
    .cd_ring_rd, .cd_ring_we, .cd_ring_addr, .cd_ring_din, .cd_ring_busy,
    .cd_ring_dout(ddr_dout), .cd_ring_dout_ready,
    .dk_act, .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout(ddr_dout), .dk_dout_ready,
    .cd_audio_l(cd_l), .cd_audio_r(cd_r), .dbg_cd, .dbg_scsi, .dbg_cpu, .dbg_hx, .dbg_s1int, .dbg_s1arx,
    .rtc_h_we, .rtc_h_addr, .rtc_h_wd, .rtc_h_rd, .rtc_h_seed, .rtc_h_time, .rtc_nv_chg,
    .net_tx_valid, .net_tx_data, .net_tx_last, .net_tx_abort, .net_tx_ready,
    .net_rx_valid, .net_rx_data, .net_rx_last, .net_rx_ready,
    .scc0_rxd   (2'b11),
    .scc0_txd,
    .scc1_rxd   ({kbd_txd, uart_rxd}),   // A: keyboard, B: console
    .scc1_txd,
    .leds,
    .ps2_mouse,
    .cpu_ce, .cpu_run, .disk_halt, .mem_idle,
    .tr_valid, .tr_exc, .tr_pc, .tr_instr, .tr_exc_code, .tr_cause, .tr_epc, .tr_sr,
    .tr_mem_re, .tr_mem_we, .tr_mem_addr, .tr_mem_wdata, .tr_ld_data, .tr_uncached,
    .io_valid, .io_we_o, .io_addr_o, .io_data_o
  );

  assign uart_txd = scc1_txd[0];

  // LK401: DEC's own, its 8051 and ROM; without the ROM it is held in
  // reset and its line idles high.
  logic        kbd_rom_ok;
  logic [3:0]  kbd_beep;
  kmin_kbd401 u_kbd401 (
    .clk, .rst_n, .rom_load(kbd_ld_q), .ld_wr(ld_wr_q), .ld_addr({15'd0, ld_addr[11:0]}), .ld_data, .ps2_key,
    .rxd(scc1_txd[1]), .txd(kbd_txd), .leds(kbd_leds), .rom_ok(kbd_rom_ok), .beep(kbd_beep)
  );
  kmin_beeper u_beep (.clk, .rst_n, .beep(kbd_beep), .vol(cfg_beep), .audio(beep_a));

  // ---------------------------------------------------------------- slot 1
  logic        tc1_req, tc1_we, tc1_ack, tc1_irq;
  logic [23:2] tc1_addr;
  logic [3:0]  tc1_be;
  logic [31:0] tc1_wdata, tc1_rdata;
  logic [15:0] lofi_l, lofi_r;

  generate if (LOFI) begin : g_lofi
    lofi_card #(.CARD_HZ(LOFI_HZ)) u_lofi (
      .clk, .clk_card(clk_lofi), .rst_n,
      .fitted (lofi_q),
      .clr    (!cpu_run),
      .req(tc1_req), .we(tc1_we), .addr(tc1_addr), .be(tc1_be), .wdata(tc1_wdata),
      .take(cpu_ce), .ack(tc1_ack), .rdata(tc1_rdata), .irq(tc1_irq),
      .ld_load(lofi_ld_q), .ld_wr(ld_wr_q), .ld_addr(ld_addr[10:0]), .ld_data,
      .audio_l(lofi_l), .audio_r(lofi_r)
    );
  end else begin : g_nolofi
    assign {tc1_ack, tc1_rdata, tc1_irq, lofi_l, lofi_r} = '0;
    logic unused_lofi;
    assign unused_lofi = ^{clk_lofi, tc1_req, tc1_we, tc1_addr, tc1_be, tc1_wdata, lofi_ld_q, cfg_lofi_vol};
  end endgenerate

  // CD audio and the LoFi at the OSD's levels (6 dB a step), plus the
  // beeper, clamped
  function automatic logic [15:0] mix(input logic [15:0] a, input logic [15:0] b);
    logic [16:0] t;
    t = {a[15], a} + {b[15], b};
    return t[16] == t[15] ? t[15:0] : {t[16], {15{!t[16]}}};
  endfunction
  logic [1:0] cd_sh;
  always_comb begin
    unique case (cfg_cd_vol)
      2'd0:    cd_sh = 2'd2;
      2'd1:    cd_sh = 2'd1;
      2'd2:    cd_sh = 2'd0;
      default: cd_sh = 2'd3;
    endcase
  end
  logic [1:0] lofi_sh;
  always_comb begin
    unique case (cfg_lofi_vol)
      2'd0:    lofi_sh = 2'd1;
      2'd1:    lofi_sh = 2'd0;
      2'd2:    lofi_sh = 2'd2;
      default: lofi_sh = 2'd3;
    endcase
  end
  // Justification: (reg-b) the CD and LoFi samples at the OSD levels, the
  // CD and beeper sums, then the output samples.
  logic [15:0] cd_lv, cd_rv, lf_lv, lf_rv, cb_l, cb_r;
  always_ff @(posedge clk) begin
    cd_lv   <= $signed(cd_l) >>> cd_sh;
    cd_rv   <= $signed(cd_r) >>> cd_sh;
    lf_lv   <= $signed(lofi_l) >>> lofi_sh;
    lf_rv   <= $signed(lofi_r) >>> lofi_sh;
    cb_l    <= mix(cd_lv, beep_a);
    cb_r    <= mix(cd_rv, beep_a);
    audio_l <= mix(cb_l, lf_lv);
    audio_r <= mix(cb_r, lf_rv);
  end

  // Overlay word 24: nibbles 4:0 the keyboard ROM loaded and the Wait,
  // Compose, Lock, Hold Screen LEDs.
  wire [31:0] dbg_kbd = {15'd0, kbd_rom_ok, 3'd0, kbd_leds[0], 3'd0, kbd_leds[1],
                         3'd0, kbd_leds[2], 3'd0, kbd_leds[3]};

  logic       o_de, o_hs, o_vs, l_hb, l_vb;
  logic [7:0] o_r, o_g, o_b;
`ifdef DEC_NO_DEBUG
  assign {o_de, o_hs, o_vs, o_r, o_g, o_b} = {c_de, c_hs, c_vs, c_r, c_g, c_b};
  logic unused_dbg;
  assign unused_dbg = ^{cfg_dbg, dbg_cpu, dbg_hx, dbg_kbd, dbg_scsi, dbg_cd, dbg_s1int, dbg_s1arx};
`else
  // Overlay words 28-31, the keyboard path end to end: 28 PS/2 key events
  // from hps_io, the last one's pressed and E0 flags and code; 29 the last
  // byte the 8051 sent, ms since the last key event (saturating); 30 bytes
  // the 8051 sent, SCC1 A Rx requests; 31 SCC1 A and B requests now, frames
  // with user-mode instructions, SCC1 interrupts.
  // Justification: (reg-a) the ms divider, counters, the last event and
  // byte, vsync a clock ago and a user-mode instruction seen this frame.
  logic [16:0] ms_div;
  logic [23:0] ms_key;
  logic [15:0] n_key, n_lktx;
  logic [15:0] key_last;
  logic [7:0]  lktx_last, lktx_d, n_ufr;
  logic        key_tog, lktx_v, lkmon_busy, lkmon_txd, vs_d, usr_seen;
  wire         c_vs_s;
  hx_sync u_s_vs (.clk, .d(c_vs), .q(c_vs_s));
  always_ff @(posedge clk) begin
    key_tog <= ps2_key[10];
    vs_d    <= c_vs_s;
    if (!rst_n) begin
      ms_div <= '0; ms_key <= '0; n_key <= '0; n_lktx <= '0; key_last <= '0; lktx_last <= '0;
      usr_seen <= 1'b0; n_ufr <= '0;
    end else begin
      ms_div <= ms_div == 17'd99999 ? 17'd0 : ms_div + 17'd1;
      if (ps2_key[10] != key_tog) begin
        n_key    <= n_key + 16'd1;
        key_last <= {3'd0, ps2_key[9], 3'd0, ps2_key[8], ps2_key[7:0]};
        ms_key   <= '0;
      end else if (ms_div == 17'd0 && ms_key != '1) ms_key <= ms_key + 24'd1;
      if (lktx_v) begin
        n_lktx    <= n_lktx + 16'd1;
        lktx_last <= lktx_d;
      end
      // frames in which the CPU retired an instruction in kuseg
      if (c_vs_s && !vs_d) begin
        usr_seen <= 1'b0;
        if (usr_seen) n_ufr <= n_ufr + 8'd1;
      end else if (cpu_ce && tr_valid && !tr_pc[31]) usr_seen <= 1'b1;
    end
  end
  wire [3:0][31:0] dbg_kp = {dbg_s1int[31:24], n_ufr, dbg_s1int[15:0], n_lktx, dbg_s1arx,
                             lktx_last, ms_key, n_key, key_last};

  kmin_serline #(.CLKS(20833)) u_lkmon (
    .clk, .rst_n, .tx_data(8'd0), .tx_start(1'b0), .tx_busy(lkmon_busy), .txd(lkmon_txd),
    .rxd(kbd_txd), .rx_data(lktx_d), .rx_valid(lktx_v)
  );
  logic unused_dbg;
  assign unused_dbg = ^{lkmon_busy, lkmon_txd, dbg_s1int[23:16]};

  // the words are debug counts and states, sampled as they are
  dbg_overlay u_ovl (
    .clk(clk_pix), .mode(cfg_dbg), .words({dbg_cpu, cfg_dbg == 2'd1 ? dbg_cd : dbg_kp, dbg_hx, dbg_kbd, dbg_scsi}),
    .ce_pix, .i_de(c_de), .i_hs(c_hs), .i_vs(c_vs), .i_r(c_r), .i_g(c_g), .i_b(c_b),
    .o_de(o_de), .o_hs(o_hs), .o_vs(o_vs), .o_r(o_r), .o_g(o_g), .o_b(o_b)
  );
`endif

  // The keyboard lights after the debug overlay.
  // Justification: (reg-c) the lights and the setting (independent bits) as
  // registers for their synchronizers.
  logic [4:0] lov_r;
  wire  [4:0] lov_p;
  always_ff @(posedge clk) lov_r <= {cfg_led_ovl, kbd_leds};
  genvar lgi;
  generate for (lgi = 0; lgi < 5; lgi = lgi + 1) begin : g_lov
    hx_sync u_s (.clk(clk_pix), .d(lov_r[lgi]), .q(lov_p[lgi]));
  end endgenerate
  lk_led_ovl u_ledovl (
    .clk(clk_pix), .ce_pix, .en(lov_p[4]), .pc(1'b0), .leds(lov_p[3:0]),
    .r(o_r), .g(o_g), .b(o_b), .hs(o_hs), .vs(o_vs), .hblank(!o_de), .vblank(1'b0),
    .r_o(vid_r), .g_o(vid_g), .b_o(vid_b), .hs_o(hs), .vs_o(vs), .hblank_o(l_hb), .vblank_o(l_vb)
  );
  assign de = !l_hb;

  // memory: the aux area (bit 29) and the first S MB in SDRAM, the rest in
  // DDR3 from RAM_BASE, skipping the 16 MB at 192 MB (the HX, network and
  // CD areas); m_paddr is held through a transaction, so is the choice
  logic        to_ddr;
  logic        s_req, s_ack, s_last, d_req, d_ack, d_last;
  logic [31:0] s_rdata, d_rdata;
  logic [4:0]  d16;
  logic [26:2] s_paddr;
  logic [28:2] d_paddr;
  assign to_ddr  = !m_paddr[29] && m_paddr[28:24] >= s16;
  assign d16     = m_paddr[28:24] - s16;
  assign d_paddr = {d16 >= 5'd12 ? d16 + 5'd1 : d16, m_paddr[23:2]};
  assign s_paddr = m_paddr[29] ? {aux_mb[6:1], !m_paddr[20], m_paddr[19:2]} : m_paddr[26:2];
  assign s_req   = m_req && !to_ddr;
  assign d_req   = m_req && to_ddr;
  // Justification: (reg-b) the choice for the answers, which come a clock or
  // more after the request.
  logic        from_ddr;
  always_ff @(posedge clk) from_ddr <= to_ddr;
  assign m_ack   = from_ddr ? d_ack : s_ack;
  assign m_last  = from_ddr ? d_last : s_last;
  assign m_rdata = from_ddr ? d_rdata : s_rdata;

  // synthesis translate_off
  always_ff @(posedge clk)
    if (rst_n && (s_ack || d_ack) && (!m_req || from_ddr != to_ddr || from_ddr != d_ack))
      $error("dec5k: memory answer from the wrong port");
  // synthesis translate_on

  r3000_sdram u_sdram (
    .clk, .rst_n, .ready(m_ready),
    .bus_req(s_req), .bus_we(m_we), .bus_paddr(s_paddr), .bus_be(m_be), .bus_wdata(m_wdata),
    .bus_burst(m_burst), .bus_ack(s_ack), .bus_last(s_last), .bus_rdata(s_rdata),
    .sdram_clk, .sdram_cke, .sdram_a, .sdram_ba, .sdram_dq, .sdram_dqml, .sdram_dqmh,
    .sdram_ncs, .sdram_nras, .sdram_ncas, .sdram_nwe
  );

  logic        c_busy, c_dout_ready, c_rd, c_we;
  logic [7:0]  c_burst, c_be;
  logic [28:0] c_addr;
  logic [63:0] c_din;

  r3000_ddr #(.BASE(RAM_BASE)) u_mddr (
    .clk, .rst_n,
    .bus_req(d_req), .bus_we(m_we), .bus_paddr(d_paddr), .bus_be(m_be), .bus_wdata(m_wdata),
    .bus_burst(m_burst), .bus_ack(d_ack), .bus_last(d_last), .bus_rdata(d_rdata),
    .ddr_busy(c_busy), .ddr_dout_ready(c_dout_ready), .ddr_dout, .ddr_rd(c_rd), .ddr_we(c_we),
    .ddr_addr(c_addr), .ddr_burstcnt(c_burst), .ddr_din(c_din), .ddr_be(c_be)
  );

  // DDR3: the HX (and its ROM loader) first, the network ring beside it
  logic        h_busy, h_dout_ready, h_rd, h_we, n_busy, n_dout_ready, n_rd, n_we;
  logic [7:0]  h_burst, h_be, n_burst, n_be;
  logic [28:0] h_addr, n_addr;
  logic [63:0] h_din, n_din;

  hx_ddr u_ddr (
    .clk, .rst_n,
    .ld_load (acc_load),
    .ld_wr(hl_wr), .ld_addr(hl_addr), .ld_data, .ld_wait(hx_wait),
    .s_addr(hx_addr), .s_burst(hx_burst), .s_rd(hx_rd), .s_we(hx_we), .s_din(hx_din),
    .s_be(hx_be), .s_busy(hx_busy), .s_dout(hx_dout), .s_dout_ready(hx_dout_ready),
    .ddr_busy(h_busy), .ddr_burstcnt(h_burst), .ddr_addr(h_addr), .ddr_dout,
    .ddr_dout_ready(h_dout_ready), .ddr_rd(h_rd), .ddr_din(h_din), .ddr_be(h_be), .ddr_we(h_we)
  );

  net_ring #(.BASE(NET_BASE)) u_net (
    .clk, .reset(!rst_n || !cpu_run),
    .enable (cfg_net != 3'd0),
    .iface  (cfg_net),
    .mac    (MAC),
    .tx_valid(net_tx_valid), .tx_data(net_tx_data), .tx_last(net_tx_last), .tx_abort(net_tx_abort), .tx_ready(net_tx_ready),
    .rx_valid(net_rx_valid), .rx_data(net_rx_data), .rx_last(net_rx_last), .rx_ready(net_rx_ready),
    .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout,
    .ddr_dout_ready(n_dout_ready), .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we)
  );

  // memory first, behind it the network ring, then the CD player's ring
  // with the disks' blocks; all behind the HX
  logic        i_busy, i_dout_ready, i_rd, i_we;
  logic [7:0]  i_burst, i_be;
  logic [28:0] i_addr;
  logic [63:0] i_din;
  logic        j_busy, j_dout_ready, j_rd, j_we;
  logic [7:0]  j_burst, j_be;
  logic [28:0] j_addr;
  logic [63:0] j_din;

  logic        e_busy, e_dout_ready, e_rd, e_we;
  logic [7:0]  e_burst;
  logic [28:0] e_addr;
  logic [63:0] e_din;

  ddr_share u_share (
    .clk, .rst_n,
    .a_rd(cd_ring_rd), .a_we(cd_ring_we), .a_addr(CD_BASE | {12'd0, cd_ring_addr}), .a_din(cd_ring_din),
    .a_busy(cd_ring_busy), .a_dout_ready(cd_ring_dout_ready),
    .b_act(dk_act), .b_rd(dk_rd), .b_we(dk_we), .b_addr(DISK_BASE | {19'd0, dk_addr}), .b_burst(dk_burst),
    .b_din(dk_din), .b_busy(dk_busy), .b_dout_ready(dk_dout_ready),
    .busy(e_busy), .dout_ready(e_dout_ready), .rd(e_rd), .we(e_we), .addr(e_addr), .burst(e_burst), .din(e_din)
  );

  ddr_arb u_arb_cd (
    .clk, .rst_n,
    .m0_rd(n_rd), .m0_we(n_we), .m0_addr(n_addr), .m0_burst(n_burst), .m0_din(n_din),
    .m0_be(n_be), .m0_busy(n_busy), .m0_dout_ready(n_dout_ready),
    .m1_rd(e_rd), .m1_we(e_we), .m1_addr(e_addr), .m1_burst(e_burst), .m1_din(e_din), .m1_be(8'hFF),
    .m1_busy(e_busy), .m1_dout_ready(e_dout_ready),
    .ddr_busy(j_busy), .ddr_dout_ready(j_dout_ready), .ddr_rd(j_rd), .ddr_we(j_we),
    .ddr_addr(j_addr), .ddr_burstcnt(j_burst), .ddr_din(j_din), .ddr_be(j_be)
  );

  ddr_arb u_arb_mem (
    .clk, .rst_n,
    .m0_rd(c_rd), .m0_we(c_we), .m0_addr(c_addr), .m0_burst(c_burst), .m0_din(c_din),
    .m0_be(c_be), .m0_busy(c_busy), .m0_dout_ready(c_dout_ready),
    .m1_rd(j_rd), .m1_we(j_we), .m1_addr(j_addr), .m1_burst(j_burst), .m1_din(j_din),
    .m1_be(j_be), .m1_busy(j_busy), .m1_dout_ready(j_dout_ready),
    .ddr_busy(i_busy), .ddr_dout_ready(i_dout_ready), .ddr_rd(i_rd), .ddr_we(i_we),
    .ddr_addr(i_addr), .ddr_burstcnt(i_burst), .ddr_din(i_din), .ddr_be(i_be)
  );

  ddr_arb u_arb (
    .clk, .rst_n,
    .m0_rd(h_rd), .m0_we(h_we), .m0_addr(h_addr), .m0_burst(h_burst), .m0_din(h_din),
    .m0_be(h_be), .m0_busy(h_busy), .m0_dout_ready(h_dout_ready),
    .m1_rd(i_rd), .m1_we(i_we), .m1_addr(i_addr), .m1_burst(i_burst), .m1_din(i_din),
    .m1_be(i_be), .m1_busy(i_busy), .m1_dout_ready(i_dout_ready),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be
  );

  assign ld_wait = sys_wait || hx_wait;

  logic unused;
  assign unused = ^{sdram_sz[13:2], aux_mb[0], l_vb, scc0_txd, scc1_txd[1], fb_en, fb_format, fb_width, fb_height,
                    fb_base, fb_stride, fb_pal_wr, fb_pal_addr, fb_pal_dout, cpu_ce, tr_valid, tr_exc, tr_pc,
                    tr_instr, tr_exc_code, tr_cause, tr_epc, tr_sr, tr_mem_re, tr_mem_we,
                    tr_mem_addr, tr_mem_wdata, tr_ld_data, tr_uncached, io_valid, io_we_o,
                    io_addr_o, io_data_o};

  // ---------------------------------------------------------------- checks
  // synthesis translate_off
  // The SDC's two-clock paths from the machine model need it held while the CPU runs.
  logic [3:0] mdl_prev;
  logic       run_prev;
  always_ff @(posedge clk) begin
    mdl_prev <= {model_q, kn02_q, kn01_q};
    run_prev <= cpu_run;
    if (run_prev && {model_q, kn02_q, kn01_q} != mdl_prev)
      $error("dec5k: machine model changed while the CPU runs");
  end
  // synthesis translate_on

endmodule

`default_nettype wire
