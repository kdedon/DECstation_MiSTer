// kmin_bus into kmin_ioasic, as kmin_core wires them, at CPU clock enables of
// 1, 1/2 and 1/4, back to back with no idle clock between accesses: on the
// KN02-BA, IOASIC registers, an SCC register through its pointer and the RTC's
// RAM, each written and then read by the next access; an interrupt enabled and
// masked through SIMR, the line checked as the write completes; on the KN02
// and KN01 the DZ's TCR and the RTC's RAM. Every bus access must give exactly
// one device access.
`timescale 1ns/1ps
`default_nettype none
module tb_sysio;
  import kmin_pkg::*;

  logic clk = 1'b0, en = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  int div = 1, dc = 0;
  always @(posedge clk) begin
    dc <= dc + 1 >= div ? 0 : dc + 1;
    en <= dc + 1 >= div;
  end

  logic        kn02 = 1'b0, kn01 = 1'b0;
  logic        bus_req = 1'b0, bus_we = 1'b0, bus_ack, bus_berr;
  logic [31:2] bus_paddr = '0;
  logic [31:0] bus_wdata = '0, bus_rdata;
  logic        io_req, io_we, io_ack, irq;
  region_e     io_rg;
  logic [31:2] io_addr;
  logic [3:0]  io_be;
  logic [31:0] io_wdata, io_rdata;

  /* verilator lint_off PINMISSING */
  kmin_bus #(.BERR_CLKS(1024)) u_bus (
    .clk, .en, .rst_n, .ram_banks(4'd2), .ram_bank16(1'b1), .io_fitted(3'b000), .kn02, .kn01, .mem_pace(1'b0),
    .k1_fb(6'b001001), .k2_ioint(8'd0),
    .bus_req, .bus_we, .bus_paddr, .bus_be(4'hF), .bus_wdata, .bus_burst(6'd0),
    .bus_ack, .bus_rdata, .bus_berr, .ram_ack(1'b0), .ram_last(1'b0), .ram_rdata(32'd0),
    .io_req, .io_rg, .io_we, .io_addr, .io_be, .io_wdata, .io_ack, .io_rdata, .io_berr(1'b0)
  );
  kmin_ioasic u_io (
    .clk, .rst_n, .kn02, .kn01, .k2_baud38(1'b0), .k2_txdis(1'b0),
    .req_i(io_req && io_rg == RG_SYS), .we_i(io_we), .addr_i(io_addr[23:2]), .be_i(io_be),
    .wdata_i(io_wdata), .take(en), .ack(io_ack), .rdata(io_rdata), .irq,
    .timeout_irq(1'b0), .lance_rst_n(1'b1),
    .sb_sel_done(1'b0), .sb_sel_ok(1'b0), .sb_bsy(1'b0), .sb_req(1'b0), .sb_phase(3'd0), .sb_din(8'd0),
    .rtc_h_we(1'b0), .rtc_h_addr(6'd0), .rtc_h_wd(8'd0), .rtc_h_seed(1'b0), .rtc_h_time(48'd0),
    .dma_ack(1'b0), .dma_rdata(32'd0), .net_tx_ready(1'b1),
    .net_rx_valid(1'b0), .net_rx_data(8'd0), .net_rx_last(1'b0), .scc0_rxd(2'b11), .scc1_rxd(2'b11)
  );
  /* verilator lint_on PINMISSING */

  int errors = 0, n_bus = 0, n_dev = 0;
  always @(posedge clk) if (rst_n && u_io.acc && !u_io.dev_wait) n_dev++;

  // the next access is presented on the ce clock that ends this one
  task automatic acc(input logic w, input logic [31:0] pa, input logic [31:0] wd, output logic [31:0] rd);
    int n = 0;
    bus_req <= 1'b1; bus_we <= w; bus_paddr <= pa[31:2]; bus_wdata <= wd;
    do begin @(posedge clk iff en); n++; end while (!bus_ack && n < 3000);
    if (!bus_ack || bus_berr) begin $display("FAIL access %h: ack %b berr %b", pa, bus_ack, bus_berr); errors++; end
    rd = bus_rdata;
    bus_req <= 1'b0;
    n_bus++;
  endtask
  task automatic wr(input logic [31:0] pa, input logic [31:0] wd);
    logic [31:0] r;
    acc(1'b1, pa, wd, r);
  endtask
  task automatic ck(input logic [31:0] pa, input logic [31:0] m, input logic [31:0] want, input string what);
    logic [31:0] r;
    acc(1'b0, pa, 32'd0, r);
    if ((r & m) !== want) begin
      $display("FAIL %s (1/%0d): read %h = %h, want %h", what, div, pa, r & m, want);
      errors++;
    end
  endtask
  task automatic ck_irq(input logic want, input string what);
    if (irq !== want) begin $display("FAIL %s (1/%0d): irq %b", what, div, irq); errors++; end
  endtask
  task automatic reset(input logic k2, input logic k1);
    rst_n <= 1'b0; kn02 <= k2; kn01 <= k1;
    repeat (20) @(posedge clk);
    rst_n <= 1'b1;
    repeat (20) @(posedge clk);
    @(posedge clk iff en);
    n_bus = 0; n_dev = 0;
  endtask
  task automatic once(input string what);
    repeat (40) @(posedge clk);
    if (n_bus != n_dev) begin $display("FAIL %s (1/%0d): %0d bus, %0d device accesses", what, div, n_bus, n_dev); errors++; end
    @(posedge clk iff en);
  endtask

  initial begin
    logic [31:0] v;
    for (int s = 0; s < 3; s++) begin
      div = 1 << s;
      reset(1'b0, 1'b0);
      wr(32'h1C04_0100, 32'h0000_0F00);                       // device resets released
      for (int i = 0; i < 40; i++) begin
        v = $urandom;
        wr(32'h1C04_0120, v);             ck(32'h1C04_0120, '1, v, "SIMR");
        wr(32'h1C04_0160, v);             ck(32'h1C04_0160, '1, v, "decode register");
        wr(32'h1C10_0000, 32'h0000_0C00); wr(32'h1C10_0000, {16'd0, v[7:0], 8'd0});     // WR12
        wr(32'h1C10_0000, 32'h0000_0C00); ck(32'h1C10_0000, 32'h0000_FF00, {16'd0, v[7:0], 8'd0}, "SCC0 B WR12");
        wr(32'h1C18_0008, 32'h0000_0C00); wr(32'h1C18_0008, {16'd0, v[15:8], 8'd0});
        wr(32'h1C18_0008, 32'h0000_0C00); ck(32'h1C18_0008, 32'h0000_FF00, {16'd0, v[15:8], 8'd0}, "SCC1 A WR12");
        wr(32'h1C20_0080, {24'd0, v[7:0]}); ck(32'h1C20_0080, 32'h0000_00FF, {24'd0, v[7:0]}, "RTC RAM");
      end
      // the RTC's periodic flag as the interrupt source: PIE, then SIMR bit 5
      wr(32'h1C04_0120, 32'd0);
      wr(32'h1C20_0028, 32'h0000_0026);
      wr(32'h1C20_002C, 32'h0000_0046);
      repeat (200000) @(posedge clk);
      @(posedge clk iff en);
      ck_irq(1'b0, "RTC masked");
      for (int i = 0; i < 4; i++) begin
        wr(32'h1C04_0120, 32'h0000_0020); ck_irq(1'b1, "SIMR enables the RTC");
        wr(32'h1C04_0120, 32'd0);         ck_irq(1'b0, "SIMR masks the RTC");
      end
      once("KN02-BA");
      for (int k = 0; k < 2; k++) begin
        reset(k == 0, k == 1);
        for (int i = 0; i < 40; i++) begin
          v = $urandom;
          wr(k == 0 ? 32'h1FE0_0010 : 32'h1C00_0010, {28'd0, v[3:0]});
          ck(k == 0 ? 32'h1FE0_0010 : 32'h1C00_0010, 32'h0000_000F, {28'd0, v[3:0]}, "DZ TCR");
          wr(k == 0 ? 32'h1FE8_0080 : 32'h1D00_0080, {24'd0, v[7:0]});
          ck(k == 0 ? 32'h1FE8_0080 : 32'h1D00_0080, 32'h0000_00FF, {24'd0, v[7:0]}, "RTC RAM");
        end
        once(k == 0 ? "KN02" : "KN01");
      end
    end
    if (errors == 0) $display("PASS sysio: write then read, interrupt masking, one device access each");
    else $display("FAIL sysio: %0d errors", errors);
    $finish;
  end
endmodule
