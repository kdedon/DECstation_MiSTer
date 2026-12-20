// kmin_kbd401 at 100 MHz with the LK401 ROM: the download, the power-up
// report (01 00 00 00), FD (power-up again) and AB (ID: 02 00), then one key
// in LK401 mode (E9, then "a"), then keys at typing speed, faster, and back
// to back as Main sends them after a pause. Adapted from the VXT 2000 core's bench.
//   +rom=<23-LK401.BIN>
`default_nettype none
`timescale 1ns/1ps
module tb_kbd401;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic        rst_n = 1'b0, ld = 1'b0, wr = 1'b0;
  logic [26:0] addr = '0;
  logic [7:0]  dout = '0;
  logic [10:0] ps2_key = '0;
  logic        rxd = 1'b1;
  wire         txd, rom_ok;
  wire  [3:0]  leds;
  wire  [3:0]  beep;
  kmin_kbd401 dut (
    .clk, .rst_n, .rom_load(ld), .ld_wr(wr), .ld_addr(addr), .ld_data(dout), .ps2_key,
    .rxd, .txd, .leds, .rom_ok, .beep
  );

  // receiver: 16x tick at 4800 baud from 100 MHz, mid-bit samples
  logic [23:0] acc = '0;
  wire  [24:0] asum = {1'b0, acc} + 25'd12885;
  always_ff @(posedge clk) acc <= asum[23:0];
  wire tick = asum[24];
  int st = 0, tc = 0, ferr = 0;
  logic [7:0] sh;
  logic [7:0] got [$];
  always_ff @(posedge clk) if (tick) begin
    if (st == 0) begin
      if (!txd) begin st <= 1; tc <= 0; end
    end else begin
      tc <= tc + 1;
      if (st == 1 && tc == 7) begin
        if (txd) st <= 0; else begin st <= 2; tc <= 0; end
      end else if (st >= 2 && st <= 9 && tc == 15) begin
        sh <= {txd, sh[7:1]}; st <= st + 1; tc <= 0;
      end else if (st == 10 && tc == 15) begin
        if (!txd) ferr <= ferr + 1;
        got.push_back(sh);
        st <= 0;
      end
    end
  end

  task automatic send(input logic [7:0] b);
    logic [9:0] f;
    f = {1'b1, b, 1'b0};
    for (int i = 0; i < 10; i++) begin
      rxd = f[i];
      repeat (20833) @(posedge clk);
    end
  endtask

  task automatic wait_ms(input int n);
    repeat (n) repeat (100000) @(posedge clk);
  endtask

  function automatic string dump();
    string s = "";
    while (got.size() > 0) s = {s, $sformatf(" %02X", got.pop_front())};
    return s;
  endfunction

  int fails = 0;
  task automatic expect_rx(input string what, input string want);
    string s = dump().toupper();
    $display("%-16s ->%s", what, s);
    if (s != want) begin
      $display("  FAIL: want%s", want);
      fails++;
    end
  endtask

  task automatic key(input logic e0, input logic [7:0] code, input logic dn);
    ps2_key = {~ps2_key[10], dn, e0, code};
    wait_ms(40);
  endtask

  // PS/2 codes, presses (1xx) and releases (0xx)
  logic [8:0] ks [$];
  task automatic stroke(input logic [7:0] c, input logic shift);
    if (shift) ks.push_back(9'h112);
    ks.push_back({1'b1, c});
    ks.push_back({1'b0, c});
    if (shift) ks.push_back(9'h012);
  endtask
  // the keys gap_us apart, but events a to b 100 us apart, as after a pause
  // of Main; then time for the keyboard to catch up
  task automatic typed(input int gap_us, input int a = 0, input int b = 0);
    foreach (ks[i]) begin
      ps2_key = {~ps2_key[10], ks[i][8], 1'b0, ks[i][7:0]};
      repeat ((i >= a && i < b ? 100 : gap_us) * 100) @(posedge clk);
    end
    wait_ms(1000);
  endtask

  initial begin
    string fn, want;
    int f, c, n;
    if (!$value$plusargs("rom=%s", fn)) begin $display("+rom= needed"); $finish; end
    f = $fopen(fn, "rb");
    if (f == 0) begin $display("cannot open the ROM"); $finish; end
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (100) @(posedge clk);
    if (txd !== 1'b1 || rom_ok) begin $display("FAIL: running before the ROM"); fails++; end
    ld = 1'b1;
    n = 0;
    while ((c = $fgetc(f)) != -1) begin
      addr = 27'(n); dout = c[7:0]; wr = 1'b1;
      @(posedge clk); wr = 1'b0; @(posedge clk);
      n++;
    end
    $fclose(f);
    @(posedge clk); ld = 1'b0;
    $display("ROM %0d bytes", n);

    wait_ms(1500);
    expect_rx("power-up", " 01 00 00 00");
    send(8'hAB); wait_ms(30);
    expect_rx("AB (ID)", " 02 00");
    send(8'hE9); wait_ms(30);
    expect_rx("E9", " BA");
    key(1'b0, 8'h1C, 1'b1); key(1'b0, 8'h1C, 1'b0);
    expect_rx("a", " C2");
    key(1'b0, 8'h59, 1'b1); key(1'b0, 8'h59, 1'b0);
    expect_rx("right Shift", " AB B3");
    // "DECstationite": 32 events, as many as Linux queues for a keyboard
    stroke(8'h23, 1); stroke(8'h24, 1); stroke(8'h21, 1);
    stroke(8'h1B, 0); stroke(8'h2C, 0); stroke(8'h1C, 0); stroke(8'h2C, 0);
    stroke(8'h43, 0); stroke(8'h44, 0); stroke(8'h31, 0);
    stroke(8'h43, 0); stroke(8'h2C, 0); stroke(8'h24, 0);
    typed(60000);
    want = dump().toupper();
    $display("keys 60 ms apart ->%s", want);
    if (want.len() != 3 * 19) begin $display("  FAIL: 19 codes expected"); fails++; end
    typed(60000, 14, 22); expect_rx("4 keys at once", want);
    typed(10000); expect_rx("10 ms apart", want);
    typed(10);    expect_rx("10 us apart", want);
    // 34 events, one more than fit: the last release is lost, and the key
    // must not stay down and repeat
    ks.delete();
    want = "";
    repeat (17) begin stroke(8'h1C, 0); want = {want, " C2"}; end
    typed(10);    wait_ms(1000); expect_rx("too many", want);
    if (ferr != 0) begin $display("framing errors %0d", ferr); fails++; end
    if (fails == 0) $display("PASS kbd401");
    else $display("FAIL kbd401 %0d", fails);
    $finish;
  end
endmodule
