// kmin_bus as the KN02 and as the KN02-BA, single-word accesses from the
// CPU side against a memory model on the ram_* port: the KN02 memory map
// (32 MB and 8 MB modules, BNK32M, an 8 MB module repeating in a 32 MB
// bank, banks not fitted), the boot ROM and the option ROMs and buffers
// in the aux area, the CSR (IOINT, IOINTEN, the fixed bits, LEDs), the
// ERRADR on a read and a write timeout, CHKSYN for even and odd words
// (check bits against the PROM's table), the power-up word, the TC slots'
// offsets; then the KN02-BA's ROM and memory as before; then the KN01:
// 4 MB banks aliased every 32 MB, a bank not fitted (a bus error, or all
// ones with PARDIS), the boot ROM and the
// LANCE's and SII's buffers in the aux area's second MB, the DZ and RTC
// at the KN02's system slot addresses, the system-slot devices, the CSR
// (sense bits, stored bits, TXDIS, LEDs), a write error (ERRADR with the
// byte lane, MEMERR, Int4, cleared by a 1 written or by reading ERRADR),
// a read bus error and unfitted banks with PARDIS.
`timescale 1ns/1ps
`default_nettype none
module tb_k2bus;
  import kmin_pkg::*;

  logic clk = 1'b0, en = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  always @(posedge clk) en <= !en;

  logic [3:0]  ram_banks = 4'd2;
  logic        ram_bank16 = 1'b1, kn02 = 1'b1, kn01 = 1'b0;
  logic        dz_txdis, dz_baud38, k1_int4, k1_vint_clr;
  logic [5:0]  k1_fb = 6'b001001;               // no frame buffer: MONO, VRGTRB
  int          n_vclr = 0;
  always @(posedge clk) if (k1_vint_clr) n_vclr++;
  logic [2:0]  io_fitted = 3'b001;
  logic [7:0]  k2_ioint = 8'd0;
  logic        bus_req = 1'b0, bus_we = 1'b0, bus_ack, bus_last, bus_berr;
  logic [31:2] bus_paddr = '0;
  logic [3:0]  bus_be = 4'hF;
  logic [31:0] bus_wdata = '0, bus_rdata;
  logic [5:0]  bus_burst = 6'd0;
  logic        ram_req, ram_we, ram_take, busy, ram_ack = 1'b0, ram_last = 1'b0;
  logic [29:2] ram_addr;
  logic [3:0]  ram_be;
  logic [31:0] ram_wdata, ram_rdata = '0;
  logic [5:0]  ram_burst;
  logic        io_req, io_we, io_ack = 1'b0, io_berr = 1'b0;
  region_e     io_rg;
  logic [31:2] io_addr;
  logic [23:2] io_addr_tc0;
  logic [3:0]  io_be;
  logic [31:0] io_wdata, io_rdata = '0;
  logic        msr16, timeout_irq, k2_irq, k2_err;
  logic [15:0] k2_csr;
  logic [31:0] dbg_mer, dbg_aer, dbg_cnfg, dbg_boot;

  logic        mem_pace = 1'b0;

  kmin_bus #(.BERR_CLKS(16)) dut (.*);

  // memory model: words by port address, answered 3 ce clocks on, or (fast)
  // on the next and held
  logic [31:0] mem [logic [29:2]];
  int          wait_n = 0;
  logic        fast = 1'b0;
  logic [29:2] last_ram;
  always @(posedge clk) if (en) begin
    ram_ack  <= 1'b0;
    ram_last <= 1'b0;
    if (ram_req && (fast || !ram_ack)) begin
      if (wait_n == 3 || fast) begin
        wait_n = 0;
        last_ram = ram_addr;
        if (ram_we) begin
          logic [31:0] v = mem.exists(ram_addr) ? mem[ram_addr] : 32'd0;
          for (int b = 0; b < 4; b++) if (ram_be[b]) v[8 * b +: 8] = ram_wdata[8 * b +: 8];
          mem[ram_addr] = v;
        end
        ram_rdata <= mem.exists(ram_addr) ? mem[ram_addr] : 32'd0;
        ram_ack   <= 1'b1;
        ram_last  <= 1'b1;
      end else wait_n++;
    end
  end

  // slots: answer at once with the address
  logic [31:2] last_io;
  always @(posedge clk) if (en) begin
    io_ack <= 1'b0;
    if (io_req && !io_ack) begin
      io_ack   <= 1'b1;
      io_rdata <= {io_addr, 2'b00};
      last_io  = io_addr;
    end
  end

  int errors = 0;
  always @(posedge clk) if (en && io_req && io_rg == RG_TC0 && io_addr_tc0 != io_addr[23:2]) begin
    $display("FAIL slot 0 address %h, %h", io_addr_tc0, io_addr[23:2]); errors++;
  end

  int acc_n;      // en clocks the last access held the bus
  task automatic acc(input logic we, input logic [31:0] pa, input logic [31:0] wd,
                     output logic [31:0] rd, output logic berr, input logic [3:0] be = 4'hF);
    int n = 0;
    @(posedge clk iff en);
    bus_req <= 1'b1; bus_we <= we; bus_paddr <= pa[31:2]; bus_wdata <= wd; bus_be <= be;
    do begin @(posedge clk iff en); n++; end while (!bus_ack && n < 200);
    if (!bus_ack) begin $display("FAIL no ack at %h", pa); $finish; end
    acc_n = n + 1;
    rd = bus_rdata;
    berr = bus_berr;
    bus_req <= 1'b0;
    repeat (2) @(posedge clk iff en);
  endtask

  task automatic wr(input logic [31:0] pa, input logic [31:0] wd, input logic [3:0] be = 4'hF);
    logic [31:0] r; logic b;
    acc(1'b1, pa, wd, r, b, be);
  endtask
  task automatic rdw(input logic [31:0] pa, output logic [31:0] r, output logic b);
    acc(1'b0, pa, 32'd0, r, b);
  endtask

  // a RAM access holds the bus n clocks with memory that answers at once
  task automatic expect_time(input logic we, input logic [3:0] be, input int n, input string what);
    logic [31:0] r; logic b;
    acc(we, 32'h0000_1000, 32'h1234_5678, r, b, be);
    if (acc_n != n) begin $display("FAIL %s: %0d clocks, want %0d", what, acc_n, n); errors++; end
  endtask
  task automatic expect_times(input int rd, input int wr, input int wrp, input string what);
    expect_time(1'b0, 4'hF, rd, {what, " read"});
    expect_time(1'b1, 4'hF, wr, {what, " write"});
    expect_time(1'b1, 4'h1, wrp, {what, " byte write"});
  endtask

  task automatic expect_ram(input logic [31:0] pa, input logic [29:2] want, input string what);
    logic [31:0] r; logic b;
    rdw(pa, r, b);
    if (b || last_ram !== want) begin
      $display("FAIL %s: %h to port %h (berr %b), want %h", what, pa, {last_ram, 2'b00}, b, {want, 2'b00});
      errors++;
    end
  endtask

  task automatic expect_rd(input logic [31:0] pa, input logic [31:0] want, input logic wberr, input string what);
    logic [31:0] r; logic b;
    rdw(pa, r, b);
    if (b !== wberr || (!wberr && r !== want)) begin
      $display("FAIL %s: read %h = %h berr %b, want %h berr %b", what, pa, r, b, want, wberr);
      errors++;
    end
  endtask

  // the PROM's diagnostic write: the check bits as data, the latch loaded
  // (LEDIAG, DIAGGEN), then the data with DIAGGEN
  task automatic prom_dwr(input logic [31:0] pa, input logic [31:0] d, input logic [6:0] chk);
    logic [31:0] csr; logic b;
    rdw(32'h1FF0_0000, csr, b);
    csr = (csr & 32'h00FF_1F00) | 32'h8D;
    wr(pa, {25'd0, chk});
    wr(32'h1FF0_0000, csr | 32'h5000);
    wr(32'h1FF0_0000, csr | 32'h4000);
    wr(pa, d);
    wr(32'h1FF0_0000, csr);
  endtask

  // the PROM's diagnostic read: data and CHKSYN's check bits with DIAGCHK
  task automatic prom_dvf(input logic [31:0] pa, input logic [31:0] d, input logic [6:0] chk,
                          inout int n_bad);
    logic [31:0] csr, v, c; logic b;
    rdw(32'h1FF0_0000, csr, b);
    csr = (csr & 32'h00FF_1F00) | 32'h8D;
    wr(32'h1FD8_0000, 32'd0);
    wr(32'h1FF0_0000, csr | 32'hC000);
    rdw(pa, v, b);
    rdw(32'h1FD0_0000, c, b);
    wr(32'h1FF0_0000, csr);
    if (v !== d || (pa[2] ? c[30:24] : c[14:8]) !== chk) begin
      if (n_bad == 0) $display("     %h: %h chk %h, want %h chk %h", pa, v, pa[2] ? c[30:24] : c[14:8], d, chk);
      n_bad++;
    end
  endtask

  initial begin
    logic [31:0] r;
    logic        b;
    repeat (4) @(posedge clk iff en);
    rst_n <= 1'b1;
    repeat (2) @(posedge clk iff en);

    // ---------------------------------------------------------- KN02
    // power-up word: a bus error and ERRADR (ECC) with DIAGCHK clear
    expect_rd(32'h0004_0000, 32'd0, 1'b1, "power-up word");
    expect_rd(32'h1FD8_0000, {4'b1101, 1'b0, 27'h10000}, 1'b0, "ERRADR after the power-up word");
    rdw(32'h1FF0_0000, r, b);
    if (!k2_err) begin $display("FAIL Int3 with ERRADR valid"); errors++; end
    wr(32'h1FD8_0000, 32'd0);
    if (k2_err) begin $display("FAIL Int3 after ERRADR write"); errors++; end
    // with DIAGCHK set it reads
    wr(32'h1FF0_0000, 32'h0000_8000);
    expect_ram(32'h0004_0000, {1'b0, 27'h10000}, "power-up word with DIAGCHK");
    wr(32'h1FF0_0000, 32'h0000_0000);
    wr(32'h0004_0000, 32'h1234_5678);
    expect_rd(32'h0004_0000, 32'h1234_5678, 1'b0, "power-up word once written");

    // CSR: 7:0 IOINT, 23:8 stored, fixed bits, LEDs out
    k2_ioint = 8'hA5;
    wr(32'h1FF0_0000, 32'hFFFF_FF3C);
    rdw(32'h1FF0_0000, r, b);
    if (b || (r & ~32'h0200_0000) != 32'h05FF_FFA5) begin $display("FAIL CSR %h", r); errors++; end
    if (k2_csr != 16'hFF3C) begin $display("FAIL CSR out %h", k2_csr); errors++; end
    if (!k2_irq) begin $display("FAIL Int0 with IOINT & IOINTEN"); errors++; end
    wr(32'h1FF0_0000, 32'h005A_0000);
    if (k2_irq) begin $display("FAIL Int0 with IOINTEN clear for the lines"); errors++; end
    begin
      logic [31:0] a, c;
      rdw(32'h1FF0_0000, a, b);
      rdw(32'h1FF0_0000, c, b);
      if (a[25] == c[25] && a[24] && a[26]) ; // REFEVEN may match after two ce
      if (!a[24] || !a[26] || a[27]) begin $display("FAIL CSR fixed bits %h", a); errors++; end
    end
    k2_ioint = 8'h00;

    // memory: 32 MB modules (2 fitted) with BNK32M
    ram_banks = 4'd2; ram_bank16 = 1'b1;
    wr(32'h1FF0_0000, 32'h0000_0400);
    expect_ram(32'h0000_0010, 28'h000_0004, "bank 0 32 MB");
    expect_ram(32'h0180_0010, {1'b0, 27'h060_0004}, "bank 0 offset 24 MB");
    expect_ram(32'h0200_0010, {1'b0, 27'h080_0004}, "bank 1 32 MB");
    expect_rd(32'h0400_0010, 32'd0, 1'b0, "bank 2 not fitted");
    // without BNK32M: 8 MB banks, each the module's first 8 MB
    wr(32'h1FF0_0000, 32'h0000_0000);
    expect_ram(32'h0080_0010, {1'b0, 27'h080_0004}, "8 MB stride, bank 1 of 32 MB modules");
    // 8 MB modules (4 fitted): BNK32M repeats each in its 32 MB bank
    ram_banks = 4'd4; ram_bank16 = 1'b0;
    expect_ram(32'h0180_0010, {1'b0, 27'h060_0004}, "8 MB modules, bank 3");
    expect_rd(32'h0200_0010, 32'd0, 1'b0, "8 MB modules, bank 4 not fitted");
    wr(32'h1FF0_0000, 32'h0000_0400);
    expect_ram(32'h0200_0010, {1'b0, 27'h020_0004}, "8 MB module in 32 MB bank 1");
    expect_ram(32'h0280_0010, {1'b0, 27'h020_0004}, "8 MB module repeating");
    // 15 modules of 32 MB: the last bank
    ram_banks = 4'd15; ram_bank16 = 1'b1;
    expect_ram(32'h1DFF_FFFC, {1'b0, 27'h77F_FFFF}, "bank 14 top");

    // ROMs and buffers in the aux area
    expect_ram(32'h1FC0_0100, {1'b1, 9'd0, 18'h10040}, "KN02 boot ROM");
    expect_ram(32'h1FF8_0100, {1'b1, 9'd0, 18'h10040}, "boot ROM alias");
    expect_ram(32'h1F4C_0010, {1'b1, 9'd0, 18'h20004}, "PMAZ ROM at 0xC0000");
    expect_ram(32'h1F7C_0010, {1'b1, 9'd0, 18'h20004}, "PMAZ ROM at 0x3C0000");
    expect_ram(32'h1FBC_0010, {1'b1, 9'd0, 18'h28004}, "PMAD ROM");
    expect_ram(32'h1F48_0010, {1'b1, 9'd0, 18'h30004}, "PMAZ buffer");
    expect_ram(32'h1F80_0010, {1'b1, 9'd0, 18'h38004}, "PMAD buffer");
    expect_ram(32'h1F8E_0010, {1'b1, 9'd0, 18'h38004}, "PMAD buffer repeating");
    wr(32'h1F80_0020, 32'hCAFE_F00D);
    if (mem[{1'b1, 9'd0, 18'h38008}] !== 32'hCAFE_F00D) begin $display("FAIL PMAD buffer write"); errors++; end
    wr(32'h1FC0_0000, 32'd1);    // a ROM write times out
    expect_rd(32'h1FD8_0000, {4'b1110, 1'b0, 27'h7F0_0000}, 1'b0, "ERRADR after a ROM write");
    wr(32'h1FD8_0000, 32'd0);

    // devices on the io port, slots' offsets
    rdw(32'h1FE0_0008, r, b);
    if (b || io_rg != RG_SYS || last_io != 30'h07F8_0002) begin
      $display("FAIL DZ access: berr %b rg %0d addr %h", b, io_rg, {last_io, 2'b00}); errors++;
    end
    rdw(32'h1F5C_0000, r, b);
    if (!b) begin $display("FAIL slot 5 hole read"); errors++; end
    wr(32'h1FD8_0000, 32'd0);
    rdw(32'h1E00_0104, r, b);
    if (b || io_rg != RG_TC0 || last_io[23:2] != 22'h41) begin
      $display("FAIL slot 0: berr %b rg %0d addr %h", b, io_rg, {last_io, 2'b00}); errors++;
    end
    // empty slot 1: a read timeout
    expect_rd(32'h1E40_03F0, 32'd0, 1'b1, "empty slot 1");
    expect_rd(32'h1FD8_0000, {4'b1100, 1'b0, 27'h790_00FC}, 1'b0, "ERRADR after a read timeout");
    if (!k2_err) begin $display("FAIL Int3 after a timeout"); errors++; end
    // held: a second timeout does not change it
    expect_rd(32'h1EC0_0000, 32'd0, 1'b1, "empty slot 3");
    expect_rd(32'h1FD8_0000, {4'b1100, 1'b0, 27'h790_00FC}, 1'b0, "ERRADR held");
    wr(32'h1FD8_0000, 32'd0);

    // CHKSYN: even and odd words
    wr(32'h1FD0_0000, 32'd0);
    expect_rd(32'h1FD0_0000, 32'd0, 1'b0, "CHKSYN cleared");
    for (int k = 0; k < 32; k++) begin
      logic [31:0] v, c;
      v = 32'd1 << k;
      wr(32'h0010_0000 + 32'(8 * k), v);
      wr(32'h0010_0004 + 32'(8 * k), ~v);
      rdw(32'h0010_0000 + 32'(8 * k), r, b);
      rdw(32'h1FD0_0000, c, b);
      if (c[15:0] != {1'b1, kn02_ecc(v), 8'd0}) begin
        $display("FAIL CHKSYN even %h: %h, want %h", v, c[15:0], {1'b1, kn02_ecc(v), 8'd0}); errors++;
      end
      rdw(32'h0010_0004 + 32'(8 * k), r, b);
      rdw(32'h1FD0_0000, c, b);
      if (c[31:16] != {1'b1, kn02_ecc(~v), 8'd0}) begin
        $display("FAIL CHKSYN odd %h: %h", ~v, c[31:16]); errors++;
      end
    end
    // the PROM's table, checked for a few words
    begin
      // check bits j: parity of the word under the PROM's masks, inverted for 2, 3
      logic [31:0] m [7] = '{32'hB42E4BD1, 32'h15571557, 32'hA699A699, 32'h38E338E3,
                             32'hC0FCC0FC, 32'hFF00FF00, 32'hFF0000FF};
      for (int t = 0; t < 64; t++) begin
        logic [31:0] v = $urandom;
        logic [6:0]  e;
        for (int j = 0; j < 7; j++) e[j] = ^(v & m[j]) ^ (j == 2 || j == 3);
        if (kn02_ecc(v) != e) begin $display("FAIL kn02_ecc(%h) %h, want %h", v, kn02_ecc(v), e); errors++; end
      end
    end
    // the PROM's 7/mem and 7/prcache: words written with chosen check bits
    // (DIAGGEN), read back with DIAGCHK
    begin
      int n_mem = 0;
      for (int k = 0; k < 64; k++) prom_dwr(32'h0020_0000 + 32'(4 * k), 32'h5555_5555, 7'h55);
      for (int k = 0; k < 64; k++) begin
        prom_dvf(32'h0020_0000 + 32'(4 * k), 32'h5555_5555, 7'h55, n_mem);
        prom_dwr(32'h0020_0000 + 32'(4 * k), 32'hAAAA_AAAA, 7'h2A);
      end
      for (int k = 0; k < 64; k++) begin
        prom_dvf(32'h0020_0000 + 32'(4 * k), 32'hAAAA_AAAA, 7'h2A, n_mem);
        wr(32'h0020_0000 + 32'(4 * k), 32'd0);
      end
      if (n_mem != 0) begin $display("FAIL 7/mem: %0d words with wrong check bits", n_mem); errors++; end
      n_mem = 0;
      for (int k = 0; k < 32; k++) begin
        prom_dwr(32'h0020_0104, 32'd1 << k, 7'h00);
        prom_dvf(32'h0020_0104, 32'd1 << k, 7'h00, n_mem);
        prom_dwr(32'h0020_0104, ~(32'd1 << k), 7'h7F);
        prom_dvf(32'h0020_0104, ~(32'd1 << k), 7'h7F, n_mem);
      end
      for (int k = 0; k < 7; k++) begin
        prom_dwr(32'h0020_0104, 32'd0, 7'(1 << k));
        prom_dvf(32'h0020_0104, 32'd0, 7'(1 << k), n_mem);
        prom_dwr(32'h0020_0104, 32'hFFFF_FFFF, ~7'(1 << k));
        prom_dvf(32'h0020_0104, 32'hFFFF_FFFF, ~7'(1 << k), n_mem);
      end
      if (n_mem != 0) begin $display("FAIL 7/prcache: %0d reads with wrong check bits", n_mem); errors++; end
      // normal reads still give the generated check bits
      wr(32'h0020_0000, 32'h1357_9BDF);
      rdw(32'h0020_0000, r, b);
      rdw(32'h1FD0_0000, r, b);
      if (r[15:0] != {1'b1, kn02_ecc(32'h1357_9BDF), 8'd0}) begin
        $display("FAIL CHKSYN after diagnostic writes: %h", r[15:0]); errors++;
      end
    end

    // ---------------------------------------------------------- KN02-BA
    kn02 = 1'b0;
    ram_banks = 4'd2; ram_bank16 = 1'b1;
    repeat (2) @(posedge clk iff en);
    expect_ram(32'h1FC0_0100, {1'b1, 9'd0, 18'h00040}, "KN02-BA boot ROM");
    expect_ram(32'h1FC2_0100, {1'b1, 9'd0, 18'h08040}, "KN02-BA boot ROM upper half");
    expect_ram(32'h0040_0010, {1'b0, 27'h040_0004}, "KN02-BA bank 1 (4 MB stride)");
    expect_rd(32'h1FF0_0000, 32'h1FF0_0000, 1'b0, "KN02-BA 0x1FF00000 is the system slot");
    if (io_rg != RG_SYS) begin $display("FAIL KN02-BA system slot region %0d", io_rg); errors++; end
    expect_rd(32'h0004_0000, 32'h1234_5678, 1'b0, "no power-up word as the KN02-BA");

    // ---------------------------------------------------------- KN01
    kn01 = 1'b1;
    ram_banks = 4'd3; ram_bank16 = 1'b0;
    repeat (2) @(posedge clk iff en);
    expect_ram(32'h0000_0010, {1'b0, 27'h000_0004}, "KN01 bank 0");
    expect_ram(32'h0080_0010, {1'b0, 27'h020_0004}, "KN01 bank 2");
    expect_ram(32'h0280_0010, {1'b0, 27'h020_0004}, "KN01 bank 2 aliased at 32 MB");
    expect_ram(32'h0E80_0010, {1'b0, 27'h020_0004}, "KN01 bank 2 aliased at 224 MB");
    expect_rd(32'h00C0_0000, 32'd0, 1'b1, "KN01 bank 3 not fitted");
    expect_rd(32'h0FC0_0000, 32'h0FC0_0000, 1'b0, "KN01 VRAM to slot 0 +0xC00000");
    if (io_rg != RG_TC0) begin $display("FAIL KN01 VRAM region %0d", io_rg); errors++; end
    expect_rd(32'h0FCF_FFFC, 32'h0FCF_FFFC, 1'b0, "KN01 VRAM end");
    expect_rd(32'h1000_0000, 32'h1000_0000, 1'b0, "KN01 plane mask to slot 0 +0");
    expect_ram(32'h1FC0_0100, {1'b1, 8'd0, 1'b1, 18'h00040}, "KN01 boot ROM");
    expect_ram(32'h1FC3_FFFC, {1'b1, 8'd0, 1'b1, 18'h0FFFF}, "KN01 boot ROM end");
    expect_ram(32'h1B03_FFFC, {1'b1, 8'd0, 1'b1, 18'h1FFFF}, "KN01 SII buffer end");
    expect_ram(32'h1B00_0000, {1'b1, 8'd0, 1'b1, 18'h10000}, "KN01 SII buffer");
    expect_ram(32'h1900_0004, {1'b1, 8'd0, 1'b1, 18'h20001}, "KN01 LANCE buffer");
    expect_ram(32'h1901_FFFC, {1'b1, 8'd0, 1'b1, 18'h27FFF}, "KN01 LANCE buffer end");
    expect_rd(32'h1C00_0018, 32'h1FE0_0018, 1'b0, "KN01 DZ to the KN02's");
    expect_rd(32'h1D00_00FC, 32'h1FE8_00FC, 1'b0, "KN01 RTC to the KN02's");
    expect_rd(32'h1200_0014, 32'h1220_0014, 1'b0, "KN01 VDAC to slot 0 +0x200000");
    expect_rd(32'h1A00_0054, 32'h1F40_0054, 1'b0, "KN01 SII to the 53C94's (slot 5)");
    expect_rd(32'h1800_0004, 32'h1F90_0004, 1'b0, "KN01 LANCE to the KN02's");
    expect_rd(32'h1100_003C, 32'h1110_003C, 1'b0, "KN01 PCC to slot 0 +0x100000");
    expect_rd(32'h1300_0000, 32'd0, 1'b1, "KN01 slot 3");
    expect_rd(32'h2000_0000, 32'd0, 1'b1, "KN01 above 512 MB");
    wr(32'h1E00_0000, 32'h0000_61A5, 4'h3);
    expect_rd(32'h1E00_0000, 32'h0000_E901, 1'b0, "KN01 CSR");
    expect_rd(32'h00C0_0000, 32'hFFFF_FFFF, 1'b0, "KN01 bank 3 not fitted, PARDIS: floats");
    expect_rd(32'h0FC0_0000, 32'h0FC0_0000, 1'b0, "KN01 VRAM, PARDIS");
    if (k2_csr[7:0] != 8'hA5 || !dz_txdis || dz_baud38) begin
      $display("FAIL KN01 LEDs %h, TXDIS %b, BAUD38 %b", k2_csr[7:0], dz_txdis, dz_baud38); errors++;
    end
    wr(32'h1E00_0000, 32'h0000_0000, 4'h3);
    if (k1_int4) begin $display("FAIL KN01 Int4 before an error"); errors++; end
    wr(32'h00C0_1234, 32'h0000_5600, 4'h2);       // bank 3: a write error, lane 1
    if (!k1_int4) begin $display("FAIL KN01 Int4 after a write error"); errors++; end
    expect_rd(32'h1E00_0000, 32'h0000_8C01, 1'b0, "KN01 CSR MEMERR");
    expect_rd(32'h1700_0000, 32'h00C0_1235, 1'b0, "KN01 ERRADR");
    if (k1_int4) begin $display("FAIL KN01 Int4 after reading ERRADR"); errors++; end
    wr(32'h1700_0000, 32'd0);                     // read only: a write error of its own
    if (!k1_int4) begin $display("FAIL KN01 ERRADR write not an error"); errors++; end
    wr(32'h1E00_0000, 32'h0000_0400, 4'h3);
    if (k1_int4) begin $display("FAIL KN01 Int4 after MEMERR cleared"); errors++; end
    expect_rd(32'h1700_0000, 32'h1700_0000, 1'b0, "KN01 ERRADR write");
    wr(32'h1300_0020, 32'h0077_0000, 4'h4);       // slot 3, lanes 2 and 3
    expect_rd(32'h1700_0000, 32'h1300_0022, 1'b0, "KN01 ERRADR lane 2");
    wr(32'h1300_0020, 32'h7700_0000, 4'h8);
    expect_rd(32'h1700_0000, 32'h1300_0023, 1'b0, "KN01 ERRADR lane 3");
    wr(32'h2000_0008, 32'd0);
    expect_rd(32'h1700_0000, 32'h2000_0008, 1'b0, "KN01 ERRADR above 512 MB");
    wr(32'h1FC0_0000, 32'd0);                     // the ROM: a write error
    if (!k1_int4) begin $display("FAIL KN01 ROM write not an error"); errors++; end
    wr(32'h1E00_0000, 32'h0000_0400, 4'h3);
    expect_rd(32'h1E00_0000, 32'h0000_8801, 1'b0, "KN01 CSR cleared");
    if (timeout_irq) begin $display("FAIL KN01 sets the KN02-BA timeout"); errors++; end
    // the frame buffer's CSR bits: colour, comparators, CRSRTST, VINT
    k1_fb = 6'b110110;
    @(posedge clk iff en);
    expect_rd(32'h1E00_0000, 32'h0000_9206, 1'b0, "KN01 CSR frame buffer bits");
    if (!k1_int4) begin $display("FAIL KN01 Int4 with VINT"); errors++; end
    wr(32'h1E00_0000, 32'h0000_0000, 4'h3);
    if (n_vclr != 0) begin $display("FAIL KN01 VINT cleared by a 0"); errors++; end
    wr(32'h1E00_0000, 32'h0000_0200, 4'h3);
    if (n_vclr != 1) begin $display("FAIL KN01 VINT clear pulses %0d", n_vclr); errors++; end
    k1_fb = 6'b001001;

    // the boards' memory times
    fast = 1'b1;
    kn01 = 1'b0; kn02 = 1'b0; ram_banks = 4'd2; ram_bank16 = 1'b1;
    repeat (4) @(posedge clk iff en);
    expect_times(2, 2, 2, "KN02-BA");
    mem_pace = 1'b1;
    expect_times(2, 2, 2, "KN02-BA paced");
    kn02 = 1'b1;
    expect_times(10, 2, 11, "KN02 paced");
    kn02 = 1'b0; kn01 = 1'b1;
    expect_times(5, 6, 6, "KN01 paced");
    mem_pace = 1'b0;
    expect_times(2, 2, 2, "KN01");

    if (errors == 0) $display("PASS KN02 bus (map, aux, CSR, ERRADR, CHKSYN, power-up word), KN02-BA map, KN01 (map, aux, frame buffer slot, CSR, ERRADR, MEMERR, VINT)");
    else             $display("FAIL KN02 bus: %0d errors", errors);
    $finish;
  end

  initial begin
    #20ms $display("FAIL bench timeout");
    $finish;
  end
endmodule
`default_nettype wire
