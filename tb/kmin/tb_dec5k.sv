// MiSTer-top machine (dec5k) smoke test: SDRAM models with pad delays, a
// DDR3 port model with BUSY and read latency, one 100 MHz clock. Loads the
// HX option ROM and the KN02-BA ROM through hps_bytes (honouring its
// wait), checks the HX ROM image in the DDR3 model, then runs the ROM
// for +clocks (3 M): it must have written MER and be in its memory test
// (CSR LEDs 0x39), as in the kmin smoke test, with the console line idle,
// and the network ring (Network interface = tap0) declared in the DDR3 model. Fails
// if the machine clock enable is ever high on two clocks in a row or an
// SDRAM model reports an error. Two PS/2 key events during the run must
// reach the overlay's keyboard counters (event count, last key, ms since).
// With +lofi a LoFi card (lofi_card, on its own 26.67 MHz clock) is in
// slot 1, idle (no interrupt, silent), and the run must end as without
// it; +lofiscan (a run long enough for the ROM's option scan) also
// requires the ROM to have read the card's option ROM header. The console's output is printed.
//   +rom=<KN02-BA ROM> +hxrom=<HX ROM> [+clocks=<n>] [+noslot] [+trace] [+mem=<OSD value>] [+lofi [+lofiscan]]
//   [+sdsz=<hps_io sdram_sz[1:0]>] (default 3, 128 MB: memory past 96 MB in DDR3)
// The 5000/200: +kn02 +kn02rom=<KN02-AA> +pmaz=<PMAZ-AA> +pmad=<PMAD-AA> [+k2mem=<OSD 41:40>]
// [+kn01rom=<KN01>: the 1 MB image, the KN01 ROM at 768 KB]
// [+cxrom=<PMAG-BA>: the CX ROM in boot1.rom; it must reach the CX bank of
// the HX area in DDR3, and the HX bank must stay untouched]
// [+pad=<n>: n bytes past the image, which the loader must drop past 1 MB]
// loads boot1.rom (the option ROMs) and boot0.rom (KN02-BA from +rom, if
// given) through ioctl and
// runs at 50 MHz for +clocks; it must have sized the memory into DDR3
// (memory past S read and written there) and printed the KN02-AA banner on
// the UART (DZ line 3).
// The ROM files as Main sends them: +files [+sys=<boot0.rom>]
// [+acc=<boot1.rom>] loads those given, in that order (+accfirst: the
// other), checks the CPU leaves reset, and compares the
// ROM areas in SDRAM and DDR3 and the keyboard's and LoFi's ROMs with the bare
// ROMs given (+rom +kn02rom +pmaz +pmad +kn01rom +hxrom +cxrom +krom +lrom);
// an area whose ROM is not given must be zero or unwritten, its frame buffer
// or keyboard absent.
// CPU resets: +rstrom=<cpureset.S, assembled> [+seed=<n>] [+speed=<OSD>] [+model=<OSD>]
// [+resets=<n>] loads that ROM and resets the CPU n times at random. Every
// memory word the CPU then reads must be the last one it put on the bus,
// each reset must start the ROM again, and after the last one it must
// report three passes; some resets must have hit a read and some a write.
// With +resets=0 the ROM (kn01err.S) only has to report three passes.
// +guard: every fourth reset follows a held disk (the target's hold set by
// the bench): the machine clock enable must stop within a clock and stay
// off for 20000 clocks, and the reset must clear the hold and run it again.
// Memory test: +memt=<memt.S, assembled> [+speed=<OSD>] [+model=<OSD>]
// [+mem=<OSD>] [+k2mem=<OSD>] [+sdsz=<n>] [+fault=<n>, see sdram_model] [+buserr]
// loads that ROM, prints what it prints and passes if it says MEMTEST PASS;
// with a fault it must say MEMTEST FAIL. +buserr: one read of tested
// memory gets a bus error.
// (+lofiscan runs past the memory test: the LEDs are not checked)
// +trace prints the first 20 instructions after the load.
// +pad=<n>: n bytes after the system ROM in its load, each the complement of
// the ROM byte 256 KB earlier (a longer boot0.rom): they go to the KN02-AA,
// option ROM and KN01 areas (576-768 KB and past 1 MB are dropped), the
// KN02-BA area takes exactly the ROM's words, and the run passes as without
// them. Every system ROM load: each loader write must carry the file's word
// to its aux word, in the aux MB (the KN01 ROM's in the MB below).
`timescale 1ns/1ps
`default_nettype none
module tb_dec5k;

  localparam real PAD_DLY = 3.0, RET_DLY = 2.0;

  logic clk = 1'b0, pll_locked = 1'b0, reset = 1'b0;
  always #5 clk = ~clk;   // 100 MHz
  logic clk_lofi = 1'b0;
  always #(18.75) clk_lofi = ~clk_lofi; // 26.67 MHz
  logic clk_pix = 1'b0;
  always #(1e3 / 88.00896 / 2) clk_pix = ~clk_pix; // the HX's scaler raster
  logic cfg_lofi = 1'b0;

  wire         s_clk, s_cke, s_dqml, s_dqmh, s_ncs, s_nras, s_ncas, s_nwe;
  wire  [12:0] s_a;
  wire  [1:0]  s_ba;
  tri   [15:0] s_dq;
  logic        ce_pix, hs, vs, de, cpu_run, disk_halt, uart_txd, ld_wait;
  logic [7:0]  vid_r, vid_g, vid_b, leds;
  logic        sys_load = 1'b0, acc_load = 1'b0, ld_wr, w_wr = 1'b0, w_wait, cfg_hx = 1'b1, cfg_cx = 1'b0, cx_run;
  logic [2:0]  cfg_mem = 3'd0;
  logic [15:0] sdram_sz = 16'h8003;
  logic [1:0]  cfg_model = 2'd0;
  logic [1:0]  cfg_k2mem = 2'd1;
  logic [2:0]  cfg_speed = 3'd0;
  logic [26:0] ld_addr, w_addr = '0;
  logic [7:0]  ld_data;
  logic [15:0] w_data = '0;

  hps_bytes u_hb (
    .clk, .w_wr, .w_addr, .w_data, .w_wait, .b_wr(ld_wr), .b_addr(ld_addr), .b_data(ld_data), .b_wait(ld_wait),
    .sd_ack('0), .sdw_addr('0), .sdw_dout('0), .sdw_wr(1'b0), .sdw_din(), .sd_addr(), .sd_dout(), .sd_wr(), .sd_din('0)
  );
  logic [10:0] ps2_key = '0;

  logic        ddr_busy = 1'b0, ddr_dout_ready = 1'b0, ddr_rd, ddr_we;
  logic [7:0]  ddr_burstcnt, ddr_be;
  logic [28:0] ddr_addr;
  logic [63:0] ddr_dout = '0, ddr_din;
  logic [7:0][31:0] sd_lba;
  logic [7:0][5:0]  sd_blk_cnt;
  logic [7:0][7:0]  sd_buff_din;
  logic [7:0]       sd_rd, sd_wr;

  dec5k #(.LOFI(1'b1)) dut (
    .clk, .clk_lofi, .clk_pix, .hx_native(1'b0), .pll_locked, .reset, .cfg_lofi, .cfg_lofi_vol(2'd0),
    .cfg_speed, .cfg_hx_speed(2'd1), .cfg_model, .cfg_mem, .cfg_k2mem, .cfg_k1mem(3'd0), .cfg_k1_2100(1'b0), .cfg_k1fb(2'd0), .sdram_sz, .cfg_hx, .cfg_cx, .cfg_net(3'd4), .cfg_dbg(2'd0), .cfg_tz(5'd0), .cfg_led_ovl(1'b1), .cfg_beep(2'd0), .cfg_cd_vol(2'd0),
    .sys_load, .acc_load, .ld_wr, .ld_addr, .ld_data, .ld_wait,
    .cfg_id6_tape(1'b0), .cfg_guard(1'b1), .img_mounted(8'd0), .img_readonly(1'b0), .img_size(64'd0), .sd_lba, .sd_blk_cnt, .sd_rd,
    .sd_wr, .sd_ack(8'd0), .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_din,
    .sd_buff_wr(1'b0), .rtc(65'd0),
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq),
    .sdram_dqml(s_dqml), .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras),
    .sdram_ncas(s_ncas), .sdram_nwe(s_nwe),
    .ddr_busy, .ddr_burstcnt, .ddr_addr, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_din,
    .ddr_be, .ddr_we,
    .uart_rxd(1'b1), .uart_txd,
    .ps2_key, .ps2_mouse(25'd0),
    .ce_pix, .hs, .vs, .de, .vid_r, .vid_g, .vid_b, .leds, .kbd_leds(), .cpu_run, .disk_halt, .cx_run
  );

  logic        p_clk = 1'b0, p_cke = 1'b0, p_dqml = 1'b1, p_dqmh = 1'b1;
  logic        p_ncs = 1'b1, p_nras = 1'b1, p_ncas = 1'b1, p_nwe = 1'b1;
  logic [12:0] p_a = '0;
  logic [1:0]  p_ba = '0;
  always @(s_clk) p_clk <= #(PAD_DLY) s_clk;
  always @(s_cke or s_a or s_ba or s_dqml or s_dqmh or s_ncs or s_nras or s_ncas or s_nwe) begin
    p_cke  <= #(PAD_DLY) s_cke;
    p_a    <= #(PAD_DLY) s_a;
    p_ba   <= #(PAD_DLY) s_ba;
    p_dqml <= #(PAD_DLY) s_dqml;
    p_dqmh <= #(PAD_DLY) s_dqmh;
    p_ncs  <= #(PAD_DLY) s_ncs;
    p_nras <= #(PAD_DLY) s_nras;
    p_ncas <= #(PAD_DLY) s_ncas;
    p_nwe  <= #(PAD_DLY) s_nwe;
  end

  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .CHIP(0),
                .T_AC2(6.0 + RET_DLY), .T_AC3(5.4 + RET_DLY), .T_OH(2.5 + RET_DLY)) chip0 (
    .clk(p_clk), .cke(p_cke), .a(p_a), .ba(p_ba), .dq(s_dq), .dqml(p_dqml), .dqmh(p_dqmh),
    .ncs(p_ncs), .nras(p_nras), .ncas(p_ncas), .nwe(p_nwe)
  );
  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .CHIP(1),
                .T_AC2(6.0 + RET_DLY), .T_AC3(5.4 + RET_DLY), .T_OH(2.5 + RET_DLY)) chip1 (
    .clk(p_clk), .cke(p_cke), .a(p_a), .ba(p_ba), .dq(s_dq), .dqml(p_dqml), .dqmh(p_dqmh),
    .ncs(~p_ncs), .nras(p_nras), .ncas(p_ncas), .nwe(p_nwe)
  );

  // ------------------------------------------------------------ DDR3 port
  // BUSY on a random 10% of clocks; a read's beats come 16 clocks after the
  // command, in command order; a write takes one beat per clock.
  logic [63:0] ddr [logic [28:0]];
  logic [63:0] rq_d[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          wleft = 0, errors = 0;
  logic [28:0] waddr;

  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (ddr_rd && ddr_we) begin $display("FAIL DDR3 RD and WE together"); errors++; end
    if (!ddr_busy && ddr_rd) begin
      if (wleft != 0) begin $display("FAIL DDR3 read inside a write burst"); errors++; end
      for (int i = 0; i < int'(ddr_burstcnt); i++) begin
        rq_d.push_back(ddr.exists(ddr_addr + 29'(i)) ? ddr[ddr_addr + 29'(i)] : 64'd0);
        rq_t.push_back(cyc + 16 + i);
      end
    end
    if (!ddr_busy && ddr_we) begin
      logic [28:0] a;
      logic [63:0] w;
      if (wleft == 0) begin a = ddr_addr; wleft = int'(ddr_burstcnt) - 1; waddr = ddr_addr + 29'd1; end
      else begin a = waddr; wleft--; waddr = waddr + 29'd1; end
      w = ddr.exists(a) ? ddr[a] : 64'd0;
      for (int b = 0; b < 8; b++) if (ddr_be[b]) w[8 * b +: 8] = ddr_din[8 * b +: 8];
      ddr[a] = w;
    end
    ddr_busy <= $urandom_range(9) == 0;
    ddr_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      ddr_dout_ready <= 1'b1;
      ddr_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // memory past S in DDR3 (bytes 0x24000000 on, but for the HX, network
  // and CD areas at 0x30000000)
  int n_hi = 0;
  always @(posedge clk)
    if (dut.cpu_ce && cpu_run && dut.tr_valid && (dut.tr_mem_we || dut.tr_mem_re) &&
        dut.tr_mem_addr[28:0] >= 29'h0300_0000 && dut.tr_mem_addr[28:0] < 29'h0800_0000) begin
      if (n_hi < 24) $display("  memory above 48 MB: %h %s %h", dut.tr_mem_addr, dut.tr_mem_we ? "W" : "R",
                              dut.tr_mem_we ? dut.tr_mem_wdata : dut.tr_ld_data);
      n_hi++;
    end
  int n_mrd = 0, n_mwr = 0;
  always @(posedge clk)
    if (!ddr_busy && ddr_addr >= 29'h0480_0000 && (ddr_addr < 29'h0600_0000 || ddr_addr >= 29'h0620_0000)) begin
      if (ddr_rd) n_mrd++;
      if (ddr_we) n_mwr++;
    end

  logic ce_q = 1'b0;
  always @(posedge clk) begin
    ce_q <= dut.u_core.cpu_ce;
    if (dut.u_core.cpu_ce && ce_q) begin
      $display("FAIL cpu_ce on two clocks in a row, %0t", $time);
      $finish;
    end
  end

  // the ROM's first memory setup: MER written with 0x4000
  logic mer_seen = 1'b0;
  always @(posedge clk)
    if (dut.cpu_ce && cpu_run && dut.tr_valid && dut.tr_mem_we && dut.tr_uncached &&
        dut.tr_mem_addr == 32'h0C40_0000 && dut.tr_mem_wdata == 32'h4000)
      mer_seen <= 1'b1;

  int ntr = 0;
  always @(posedge clk)
    if ($test$plusargs("trace") && dut.cpu_ce && cpu_run && dut.tr_valid && ntr < 20) begin
      ntr++;
      $display("  %0t pc %h insn %h", $time, dut.tr_pc, dut.tr_instr);
    end

  // ------------------------------------------------------------ slot 1
  int n_tc1 = 0, n_hdr = 0;
  always @(posedge clk)
    if (dut.cpu_ce && dut.tc1_req && dut.tc1_ack) begin
      if (n_tc1 < 12) $display("  slot 1: %s %06h %08h, %0t", dut.tc1_we ? "W" : "R", {dut.tc1_addr, 2'b00},
                               dut.tc1_we ? dut.tc1_wdata : dut.tc1_rdata, $time);
      n_tc1++;
      if (!dut.tc1_we && {dut.tc1_addr[19:2], 2'b00} >= 20'h003E0 && {dut.tc1_addr[19:2], 2'b00} < 20'h00480) n_hdr++;
    end

  // ------------------------------------------------------------ console
  // SCC1 B at 9600 baud: 10000 clocks a bit
  string con = "", con_all = "";
  initial begin
    forever begin
      logic [7:0] ch;
      @(negedge uart_txd);
      repeat (15000) @(posedge clk);
      for (int i = 0; i < 8; i++) begin ch[i] = uart_txd; repeat (10000) @(posedge clk); end
      if (ch == 8'h0A || con.len() > 100) begin $display("  console: %s", con); con = ""; end
      else if (ch >= 8'h20 && ch < 8'h7F) begin con = {con, string'(ch)}; con_all = {con_all, string'(ch)}; end
    end
  end

  // ------------------------------------------------------------ loads
  // system ROM words written (the loader's own port writes); n_ldrom: those
  // into the KN02-BA area (the aux megabyte's first 256 KB), n_ldk01 into
  // the KN01's; n_ldbad: outside the aux area, or a word or SDRAM MB not the
  // file's; n_ldmark: the write of 0 over the KN01 warm mark each load
  // ends with
  int n_ldw = 0, n_ldrom = 0, n_ldk01 = 0, n_ldbad = 0, n_ldmark = 0;
  logic [7:0] lbuf[$];
  logic        files = 1'b0;
  logic [31:0] auxw [int];                 // aux words as the loader left them
  always @(posedge clk)
    if (files && dut.u_core.ld_own && dut.u_core.m_ack) auxw[int'(dut.u_core.m_paddr[20:2])] = dut.u_core.m_wdata;
  always @(posedge clk)
    if (!files && dut.u_core.ld_own && dut.u_core.m_ack) begin
      automatic logic [29:2] pa = dut.u_core.m_paddr;
      automatic int off;
      automatic logic [31:0] w;
      if (pa == {1'b1, 8'd0, 19'h67FFF} && dut.u_core.m_wdata == 32'd0) n_ldmark++;
      else begin
        n_ldw++;
        if (pa[29:18] == 12'h800) n_ldrom++;
        if (pa[29:18] == 12'h804) n_ldk01++;
        if (pa[20])          off = 32'hC0000 + {pa[17:2], 2'b00};
        else if (pa[19])     off = 32'h80000 + pa[17:2];
        else                 off = {pa[18:2], 2'b00};
        if (pa[19])          w = {4{lbuf[off]}};
        else                 w = {lbuf[off + 3], lbuf[off + 2], lbuf[off + 1], lbuf[off]};
        if (pa[29:21] != 9'h100 || (pa[20] && pa[19:18] != 2'd0) || (pa[19] && pa[18]) ||
            dut.u_core.m_wdata != w || dut.s_paddr[26:20] != dut.aux_mb - 7'(pa[20])) begin
          if (n_ldbad < 4) $display("  loader write %h: %h, file offset %h %h, SDRAM MB %0d", pa, dut.u_core.m_wdata, off, w,
                                    dut.s_paddr[26:20]);
          n_ldbad++;
        end
      end
    end

  // aux words a file of n bytes makes (0x80000-0xBFFFF and past 1 MB dropped)
  function automatic int want_words(input int n);
    return (n < 32'h80000 ? n : 32'h80000) / 4 +
           (n > 32'h100000 ? 32'h10000 : n > 32'hC0000 ? (n - 32'hC0000) / 4 : 0);
  endfunction

  // loads: a clocked streamer (it reads w_wait as it was before each clock
  // edge), one word at a time, never with one still in flight; a zero after
  // an odd last byte
  int         lpos = 0, lbase = 0;
  logic       lgo = 1'b0, lhx = 1'b0, ldone = 1'b0;
  always @(posedge clk) begin
    w_wr <= 1'b0;
    ldone <= 1'b0;
    if (lgo) begin
      if (!sys_load && !acc_load && lpos == 0) begin
        sys_load <= !lhx; acc_load <= lhx;
      end else if (!w_wr && !w_wait) begin
        if (lpos < lbuf.size()) begin
          w_wr <= 1'b1; w_addr <= 27'(lbase + lpos); w_data <= {lpos + 1 < lbuf.size() ? lbuf[lpos + 1] : 8'd0, lbuf[lpos]};
          lpos += 2;
        end else begin
          sys_load <= 1'b0; acc_load <= 1'b0; ldone <= 1'b1;
        end
      end
    end
  end

  function automatic bit has(input string s, input string sub);
    for (int i = 0; i + sub.len() <= s.len(); i++) if (s.substr(i, i + sub.len() - 1) == sub) return 1'b1;
    return 1'b0;
  endfunction

  // the ROM named by +<arg> into lbuf at at
  task automatic put(input string arg, input int at);
    string fn;
    if ($value$plusargs({arg, "=%s"}, fn)) begin
      int f = $fopen(fn, "rb");
      int c, j = 0;
      if (f == 0) begin $display("FAIL cannot open %s", fn); $finish; end
      while ((c = $fgetc(f)) >= 0) begin lbuf[at + j] = 8'(c); j++; end
      $fclose(f);
    end
  endtask

  // boot1.rom: PMAZ-AA, PMAD-AA and the CX (kept in cxb), outside the
  // loader check; then boot0.rom: KN02-BA, KN02-AA (512 KB), and with
  // +kn01rom the KN01 at 768 KB (1 MB)
  logic [7:0] cxb [$];
  task automatic load_k2(output int n);
    int len = $test$plusargs("kn01rom=") ? 32'h100000 : 32'h80000;
    lbuf.delete();
    for (int i = 0; i < 32'h40000; i++) lbuf.push_back(8'd0);
    put("pmaz", 32'h20000);
    put("pmad", 32'h28000);
    put("cxrom", 32'h30000);
    cxb.delete();
    for (int i = 0; i < 32'h10000; i++) cxb.push_back(lbuf[32'h30000 + i]);
    files = 1'b1;
    lpos = 0; lhx = 1'b1;
    @(posedge clk) lgo <= 1'b1;
    @(posedge clk iff ldone) lgo <= 1'b0;
    repeat (64) @(posedge clk);
    files = 1'b0;
    lbuf.delete();
    for (int i = 0; i < len; i++) lbuf.push_back(8'd0);
    put("rom", 0);
    put("kn02rom", 32'h40000);
    put("kn01rom", 32'hC0000);
    // +pad: bytes past the image, each the complement of the byte 1 MB
    // earlier (that it would overwrite if the loader kept it past 1 MB)
    begin int pad = 0; void'($value$plusargs("pad=%d", pad));
      for (int i = len; i < len + pad; i++) lbuf.push_back(i >= 32'h100000 ? ~lbuf[i & 32'hFFFFF] : 8'hA5);
    end
    n = lbuf.size();
    lpos = 0; lhx = 1'b0;
    @(posedge clk) lgo <= 1'b1;
    @(posedge clk iff ldone) lgo <= 1'b0;
    repeat (64) @(posedge clk);      // and the warm mark's clear after it
  endtask

  task automatic load(input string fn, input logic hx, input int pad, output int n);
    int f = $fopen(fn, "rb");
    int c;
    if (f == 0) begin $display("FAIL cannot open %s", fn); $finish; end
    lbuf.delete();
    while ((c = $fgetc(f)) >= 0) lbuf.push_back(8'(c));
    $fclose(f);
    for (int i = 0; i < pad; i++) lbuf.push_back(~lbuf[i % 32'h40000]);
    n = lbuf.size();
    lpos = 0; lhx = hx;
    @(posedge clk) lgo <= 1'b1;
    @(posedge clk iff ldone) lgo <= 1'b0;
    repeat (64) @(posedge clk);      // and the warm mark's clear after it
  endtask

  // ------------------------------------------------------------ CPU resets
  // mem_ref: the ROM and every word the CPU has written, by physical word
  // address, updated as the bus takes the write: a reset must not lose it.
  logic        rst_test = 1'b0;
  logic [31:0] mem_ref [logic [31:2]];
  int          n_pass = 0, n_chk = 0, n_drop_rd = 0, n_drop_wr = 0, rd_i = 0;
  wire         b_start = dut.u_core.u_kmin.u_bus.start && dut.u_core.u_kmin.u_bus.rg == kmin_pkg::RG_RAM;
  wire         b_we    = dut.u_core.u_kmin.u_bus.bus_we;
  wire  [31:2] b_pa    = dut.u_core.u_kmin.u_bus.bus_paddr;
  wire  [3:0]  b_be    = dut.u_core.u_kmin.u_bus.bus_be;
  wire  [31:0] b_wd    = dut.u_core.u_kmin.u_bus.bus_wdata;
  wire         b_act   = dut.u_core.u_kmin.u_bus.act && dut.u_core.u_kmin.u_bus.is_ram;
  wire         b_we_q  = dut.u_core.u_kmin.u_bus.we_q;

  function automatic void rst_fail(input string what);
    errors++;
    if (errors <= 4) $display("FAIL CPU reset: %s, %0t", what, $time);
  endfunction

  always @(posedge clk) if (rst_test && dut.cpu_ce) begin
    if (!cpu_run) n_pass = 0;
    if (b_start && b_we) begin
      logic [31:0] w;
      w = mem_ref.exists(b_pa) ? mem_ref[b_pa] : 32'd0;
      for (int b = 0; b < 4; b++) if (b_be[b]) w[8 * b +: 8] = b_wd[8 * b +: 8];
      mem_ref[b_pa] = w;
      if (b_pa == 30'(32'h000F_F000 >> 2)) begin
        n_pass++;
        if (b_wd != 32'(n_pass)) rst_fail($sformatf("ROM reports %h in pass %0d", b_wd, n_pass));
      end
    end
    if (dut.u_core.u_kmin.u_bus.start) rd_i = 0;
    else if (b_act && !b_we_q && dut.u_core.u_kmin.u_bus.bus_ack) begin
      logic [31:2] a;
      a = dut.u_core.u_kmin.u_bus.beat + 30'(rd_i);
      rd_i++;
      if (mem_ref.exists(a)) begin
        n_chk++;
        if (dut.u_core.u_kmin.u_bus.bus_rdata !== mem_ref[a])
          rst_fail($sformatf("read %h = %h, want %h", {a, 2'b00}, dut.u_core.u_kmin.u_bus.bus_rdata, mem_ref[a]));
      end
    end
    if (b_act && !dut.u_core.u_kmin.u_bus.bus_req && !dut.u_core.u_kmin.u_bus.orphan) begin
      if (b_we_q) n_drop_wr++; else n_drop_rd++;
    end
  end

  // a disk held: the machine stops at once, and stays stopped
  int n_halt = 0;
  task automatic halt_check();
    int n_ce;
    force dut.u_core.u_tgt.held = 7'h01;
    @(posedge clk);
    release dut.u_core.u_tgt.held;
    @(posedge clk);
    if (!disk_halt) rst_fail("no halt for a held disk");
    n_ce = 0;
    repeat (20000) begin @(posedge clk); n_ce += int'(dut.cpu_ce); end
    if (n_ce > 1) rst_fail($sformatf("%0d ce clocks while halted", n_ce));
    if (!disk_halt || !cpu_run) rst_fail("the halt ended without a reset");
    n_halt++;
  endtask

  task automatic cpu_resets(input string rom);
    int n, m, k, resets = 100;
    bit guard;
    int span [3] = '{1500, 10000, 40000};       // the ROM's start, its first read, its loop
    if ($value$plusargs("seed=%d", m)) void'($urandom(m));
    if ($value$plusargs("speed=%d", m)) cfg_speed = 3'(m);
    if ($value$plusargs("model=%d", m)) cfg_model = 2'(m);
    void'($value$plusargs("resets=%d", resets));
    guard = $test$plusargs("guard");
    files = 1'b1;
    lbase = cfg_model == 2'd2 ? 32'hC0000 : cfg_model == 2'd1 ? 32'h40000 : 0;
    #100 pll_locked = 1'b1;
    repeat (16) @(posedge clk);
    load(rom, 1'b0, 0, n);
    for (int i = 0; i + 3 < n; i += 4)
      mem_ref[30'((32'h1FC0_0000 + i) >> 2)] = {lbuf[i + 3], lbuf[i + 2], lbuf[i + 1], lbuf[i]};
    rst_test = 1'b1;
    for (int i = 0; i < resets && errors == 0; i++) begin
      if (i % 4 == 3) begin                       // in or just after a write
        for (k = 0; k < 100000 && !(dut.cpu_ce && b_start && b_we); k++) @(posedge clk);
        repeat (1 + $urandom_range(40)) @(posedge clk);
      end else repeat (1 + $urandom_range(span[i % 4])) @(posedge clk);
      if (guard && i % 4 == 1) halt_check();
      reset <= 1'b1;
      repeat (1 + $urandom_range(63)) @(posedge clk);
      reset <= 1'b0;
      if (guard && i % 4 == 1) begin
        for (k = 0; k < 1000 && cpu_run; k++) @(posedge clk);
        repeat (4) @(posedge clk);
        if (disk_halt) rst_fail("the reset did not clear the halt");
      end
    end
    if (resets != 0) @(posedge clk iff !cpu_run);
    for (k = 0; k < 400000 && n_pass < 3 && errors == 0; k++) @(posedge clk);
    if (errors == 0 && n_pass < 3) rst_fail($sformatf("%0d passes after the last reset", n_pass));
    if (errors == 0 && resets != 0 && (n_drop_rd == 0 || n_drop_wr == 0)) rst_fail("no reset inside a read or inside a write");
    if (chip0.errors + chip1.errors != 0) rst_fail("SDRAM model errors");
    if (guard && errors == 0 && n_halt == 0) rst_fail("no halt");
    $display("%s dec5k CPU resets: %0d (%0d after a halt), %0d inside a read, %0d inside a write; %0d words read back, %0t",
             errors == 0 ? "PASS" : "FAIL", resets, n_halt, n_drop_rd, n_drop_wr, n_chk, $time);
    $finish;
    wait (0);
  endtask

  // ------------------------------------------------------------ memory test
  logic  mt_on = 1'b0, mt_err = 1'b0;
  int    mt_done = 0;
  string mt_line = "", mt_last = "";
  always @(posedge clk)
    if (mt_on && dut.cpu_ce && cpu_run && dut.tr_valid && dut.tr_mem_we && dut.tr_uncached) begin
      if (dut.tr_mem_addr[28:0] == 29'h0000_0FF4) mt_done = int'(dut.tr_mem_wdata);
      if (dut.tr_mem_addr[28:0] == 29'h0000_0FF0) begin
        if (dut.tr_mem_wdata[7:0] != 8'h0A) mt_line = {mt_line, string'(dut.tr_mem_wdata[7:0])};
        else begin
          $display("  %s  [%0.2f ms]", mt_line, $realtime / 1e6);
          if (mt_line.len() > 12 && mt_line.substr(0, 7) == "MEMTEST ") mt_last = mt_line.substr(8, 11);
          mt_line = "";
        end
      end
    end

  // +buserr: the 1000th read to end in the tested memory above 512 KB
  int   n_rd_end = 0;
  logic be_on = 1'b0;
  always @(negedge clk) if (mt_err) begin
    if (dut.u_core.u_kmin.bus_req && dut.u_core.u_kmin.bus_ack && dut.u_core.u_kmin.bus_last && !dut.u_core.u_kmin.bus_we &&
        dut.u_core.u_kmin.bus_paddr >= 30'h2_0000 && dut.u_core.u_kmin.bus_paddr < 30'h40_0000) begin
      if (!be_on) n_rd_end++;
      if (n_rd_end == 1000) force dut.u_core.u_kmin.bus_berr = 1'b1;
      be_on <= 1'b1;
    end else begin
      release dut.u_core.u_kmin.bus_berr;
      be_on <= 1'b0;
    end
  end

  task automatic memt(input string rom);
    int n, m;
    longint k, clocks = 400000000;
    string want;
    if ($value$plusargs("speed=%d", m)) cfg_speed = 3'(m);
    if ($value$plusargs("model=%d", m)) cfg_model = 2'(m);
    if ($value$plusargs("mem=%d", m)) cfg_mem = 3'(m);
    if ($value$plusargs("k2mem=%d", m)) cfg_k2mem = 2'(m);
    if ($value$plusargs("sdsz=%d", m)) sdram_sz = {14'h2000, 2'(m)};
    void'($value$plusargs("clocks=%d", clocks));
    want = ($test$plusargs("fault=") || $test$plusargs("buserr")) ? "FAIL" : "PASS";
    files = 1'b1;
    lbase = cfg_model == 2'd2 ? 32'hC0000 : cfg_model == 2'd1 ? 32'h40000 : 0;
    #100 pll_locked = 1'b1;
    repeat (16) @(posedge clk);
    load(rom, 1'b0, 0, n);
    mt_on = 1'b1;
    mt_err = $test$plusargs("buserr") != 0;
    for (k = 0; k < clocks && mt_done == 0; k++) @(posedge clk);
    if (mt_done == 1 && mt_last == want && chip0.errors + chip1.errors + errors == 0)
      $display("PASS dec5k memory test: it says %s, %0t", mt_last, $time);
    else
      $display("FAIL dec5k memory test: it says '%s', want %s, end %0d, sdram model errors %0d, ddr errors %0d, %0t",
               mt_last, want, mt_done, chip0.errors + chip1.errors, errors, $time);
    $finish;
    wait (0);
  endtask

  // bytes of one ROM area that differ from the ROM given as +<name> (zeros
  // without it); kind: 0 aux words from word at, 1 aux bytes (one a word),
  // 2 the DDR3 from byte at, 3 the LK401's, 4 the LoFi's
  task automatic area(input string name, input int kind, input int at, input int size);
    string fn;
    int f = 0, nb = 0;
    if ($value$plusargs({name, "=%s"}, fn)) begin
      f = $fopen(fn, "rb");
      if (f == 0) begin $display("FAIL cannot open %s", fn); $finish; end
    end
    for (int i = 0; i < size; i++) begin
      logic [7:0]  want, got;
      logic [31:0] w;
      logic [28:0] a;
      want = f != 0 ? 8'($fgetc(f)) : 8'd0;
      w = auxw.exists(at + (kind == 1 ? i : i / 4)) ? auxw[at + (kind == 1 ? i : i / 4)] : 32'd0;
      a = 29'h0600_0000 + 29'((at + i) / 8);
      case (kind)
        0:       got = w[8 * (i % 4) +: 8];
        1:       got = w == {4{w[7:0]}} ? w[7:0] : ~want;
        2:       got = ddr.exists(a) ? ddr[a][8 * (i % 8) +: 8] : 8'd0;
        3:       got = f != 0 ? dut.u_kbd401.u_kbd.u_rom.mem[i] : 8'd0;
        default: got = f != 0 ? dut.g_lofi.u_lofi.rom[i] : 8'd0;
      endcase
      if (got !== want) nb++;
    end
    if (f != 0) $fclose(f);
    if (nb != 0) begin errors++; $display("FAIL ROM area %s: %0d of %0d bytes wrong", name, nb, size); end
    else $display("  %s: %0d bytes %s", name, size, f != 0 ? "as its file" : "absent");
  endtask

  initial begin
    string rom, hxrom;
    longint clocks = 3000000;
    int n, f, c, bad = 0, pad = 0;
    logic hx_ok = 1'b1;
    if ($value$plusargs("rstrom=%s", rom)) cpu_resets(rom);
    if ($value$plusargs("memt=%s", rom)) memt(rom);
    if ($test$plusargs("files")) begin
      files = 1'b1;
      #100 pll_locked = 1'b1;
      repeat (16) @(posedge clk);
      if ($test$plusargs("accfirst") && $value$plusargs("acc=%s", rom)) load(rom, 1'b1, 0, n);
      if ($value$plusargs("sys=%s", rom)) load(rom, 1'b0, 0, n);
      if (!$test$plusargs("accfirst") && $value$plusargs("acc=%s", rom)) load(rom, 1'b1, 0, n);
      repeat (2000) @(posedge clk);
      if (dut.u_core.cpu_req) begin $display("FAIL CPU still in reset after the loads"); errors++; end
      area("rom", 0, 0, 32'h40000);
      area("kn02rom", 0, 32'h10000, 32'h40000);
      area("pmaz", 1, 32'h20000, 32'h8000);
      area("pmad", 1, 32'h28000, 32'h8000);
      area("kn01rom", 0, 32'h40000, 32'h40000);
      area("hxrom", 2, 32'h400000, 32'h20000);
      area("cxrom", 2, 32'h420000, 32'h10000);
      area("krom", 3, 0, 32'h1000);
      area("lrom", 4, 0, 32'h800);
      if (dut.kbd_rom_ok != $test$plusargs("krom=")) begin $display("FAIL keyboard present %b", dut.kbd_rom_ok); errors++; end
      for (int i = 0; i < 2; i++) begin
        logic want;
        want = i != 0 ? $test$plusargs("cxrom=") : $test$plusargs("hxrom=");
        cfg_cx = 1'(i);
        reset = 1'b1; repeat (64) @(posedge clk);
        if (dut.hx_q != want) begin $display("FAIL %s fitted: %b", i != 0 ? "CX" : "HX", dut.hx_q); errors++; end
        reset = 1'b0; repeat (64) @(posedge clk);
      end
      if (errors != 0 || chip0.errors + chip1.errors != 0) $display("FAIL dec5k ROM files: %0d errors", errors);
      else $display("PASS dec5k ROM files");
      $finish;
      wait (0);
    end
    if ($test$plusargs("kn02")) begin
      int m;
      cfg_model = 2'd1;
      cfg_speed = 3'd1;
      if ($value$plusargs("k2mem=%d", m)) cfg_k2mem = 2'(m);
      if ($value$plusargs("sdsz=%d", m)) sdram_sz = {14'h2000, 2'(m)};
      void'($value$plusargs("clocks=%d", clocks));
      cfg_hx = 1'b0;
      #100 pll_locked = 1'b1;
      repeat (16) @(posedge clk);
      load_k2(n);
      $display("  ROM files: boot0.rom %0d bytes loaded, %0d loader writes (%0d KN01), %0t", n, n_ldw, n_ldk01, $time);
      if (n_ldw != want_words(n) || n_ldrom != 32'h10000 || n_ldbad != 0 || n_ldmark != 1) begin
        $display("FAIL ROM load: %0d loader writes (%0d), %0d into KN02-BA (65536), %0d wrong, %0d warm mark clears",
                 n_ldw, want_words(n), n_ldrom, n_ldbad, n_ldmark); errors++;
      end
      if ($test$plusargs("cxrom=")) begin
        int nb = 0, nh = 0;
        for (int i = 0; i < 32'h10000; i++) begin
          logic [28:0] a = 29'h0600_0000 + 29'h84000 + 29'(i / 8);
          if (!ddr.exists(a) || ddr[a][8 * (i % 8) +: 8] != cxb[i]) nb++;
        end
        for (int i = 0; i < 32'h4000; i++) if (ddr.exists(29'h0600_0000 + 29'h80000 + 29'(i))) nh++;
        if (nb != 0 || nh != 0) begin
          $display("FAIL CX ROM: %0d bytes wrong in its bank, %0d HX bank words written", nb, nh); errors++;
        end else $display("  CX ROM in its DDR3 bank (64 KB), HX bank untouched");
      end
      repeat (clocks) @(posedge clk);
      $display("  console: %s%s", con_all, con);
      $display("  memory in DDR3: %0d reads, %0d writes", n_mrd, n_mwr);
      if (errors != 0 || chip0.errors + chip1.errors != 0 || !cpu_run || n_mrd == 0 || n_mwr == 0 ||
          !has(con_all, "KN02-AA V5.3s"))
        $display("FAIL dec5k KN02 smoke: run %b, ddr errors %0d, sdram model errors %0d, %0t",
                 cpu_run, errors, chip0.errors + chip1.errors, $time);
      else
        $display("PASS dec5k KN02 smoke (ROM files through ioctl, memory sized into DDR3, banner on the UART), %0t", $time);
      $finish;
      wait (0);
    end
    if (!$value$plusargs("rom=%s", rom)) begin $display("FAIL need +rom="); $finish; end
    void'($value$plusargs("clocks=%d", clocks));
    cfg_hx = !$test$plusargs("noslot");
    cfg_lofi = $test$plusargs("lofi");
    begin int m; if ($value$plusargs("mem=%d", m)) cfg_mem = 3'(m); end
    begin int m; if ($value$plusargs("sdsz=%d", m)) sdram_sz = {14'h2000, 2'(m)}; end
    #100 pll_locked = 1'b1;
    repeat (16) @(posedge clk);           // the lock reset releases first
    if ($value$plusargs("hxrom=%s", hxrom)) begin
      load(hxrom, 1'b1, 0, n);
      f = $fopen(hxrom, "rb");
      for (int i = 0; (c = $fgetc(f)) >= 0; i++) begin
        logic [28:0] a = 29'h0600_0000 + 29'h80000 + 29'(i / 8);
        if (!ddr.exists(a) || ddr[a][8 * (i % 8) +: 8] != 8'(c)) begin
          if (bad < 4) $display("  HX ROM byte %0d: %h, file %h", i, ddr.exists(a) ? ddr[a][8 * (i % 8) +: 8] : 8'hxx, 8'(c));
          bad++;
        end
      end
      $fclose(f);
      if (bad != 0) begin $display("FAIL HX ROM in DDR3: %0d bytes wrong of %0d", bad, n); hx_ok = 1'b0; end
      else $display("  HX ROM: %0d bytes in DDR3, %0t", n, $time);
    end
    void'($value$plusargs("pad=%d", pad));
    n_ldw = 0; n_ldrom = 0; n_ldk01 = 0; n_ldbad = 0; n_ldmark = 0;
    load(rom, 1'b0, pad, n);
    $display("  system ROM: %0d bytes loaded (%0d past 256 KB), %0d words written, %0d into KN02-BA, %0d KN01, %0t",
             n, pad, n_ldw, n_ldrom, n_ldk01, $time);
    if (n_ldw != want_words(n) || n_ldrom != 32'h10000 || n_ldbad != 0 || n_ldmark != 1) begin
      $display("FAIL ROM load: %0d words written (%0d), %0d into KN02-BA (65536), %0d wrong, %0d warm mark clears",
               n_ldw, want_words(n), n_ldrom, n_ldbad, n_ldmark); errors++;
    end
    repeat (clocks - 1000000) @(posedge clk);
    ps2_key <= {1'b1, 1'b1, 1'b0, 8'h1C};            // A down
    repeat (500000) @(posedge clk);
    ps2_key <= {1'b0, 1'b0, 1'b1, 8'h75};            // E0 75 up
    repeat (500000) @(posedge clk);
    if (dut.n_key != 16'd2 || dut.key_last != 16'h0175 || dut.ms_key < 24'd4 || dut.ms_key > 24'd6) begin
      $display("FAIL overlay key counters: events %0d, last %h, ms %0d", dut.n_key, dut.key_last, dut.ms_key);
      errors++;
    end
    if (!ddr.exists(29'h0610_0007) || ddr[29'h0610_0007] != 64'h3154_454E_5254_534D ||
        !ddr.exists(29'h0610_0006) || ddr[29'h0610_0006][15:0] != 16'hC301) begin
      $display("FAIL network ring not declared");
      errors++;
    end
    if (con.len() != 0) $display("  console: %s", con);
    $display("  slot 1: %0d accesses, %0d in the ROM header", n_tc1, n_hdr);
    if ($test$plusargs("lofiscan") && n_hdr == 0) begin $display("FAIL LoFi option ROM header not read"); errors++; end
    if (cfg_lofi && (dut.tc1_irq || dut.lofi_l != 16'd0 || dut.lofi_r != 16'd0)) begin
      $display("FAIL LoFi idle: irq %b, audio %h %h", dut.tc1_irq, dut.lofi_l, dut.lofi_r); errors++;
    end
    if (!cfg_lofi && n_tc1 != 0) begin $display("FAIL slot 1 accessed while empty"); errors++; end
    if (!hx_ok || errors != 0 || chip0.errors + chip1.errors != 0 ||
        (leds != 8'h39 && !$test$plusargs("lofiscan")) || !uart_txd || !mer_seen || !cpu_run)
      $display("FAIL dec5k smoke: leds %h, run %b, MER write %b, uart %b, ddr errors %0d, sdram model errors %0d, %0t",
               leds, cpu_run, mer_seen, uart_txd, errors, chip0.errors + chip1.errors, $time);
    else
      $display("PASS dec5k smoke (ioctl loads of both ROMs, memory test reached), %0t", $time);
    $display("  memory in DDR3: %0d reads, %0d writes", n_mrd, n_mwr);
    $finish;
  end

endmodule

`default_nettype wire
