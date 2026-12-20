// dec_nvram with kmin_rtc, against a model of hps_io's block device and
// RTC: the time seed (1972 calendar, both formats), a new file of zeros
// (not loaded, then written back with the header after a CPU change), a
// power cycle with the file (A, B and NVRAM back, the time seeded in the
// restored format), a read-only file (never written), no file at all; the
// zone taken off (a day back or on, over a month, a year, Feb 29), a change
// of zone seeding again, a clock before 2020 not used. Models: the
// 5000/1xx, then the 5000/200, then the 5000/1xx again on a two-block file,
// each in its own block, the other's never written; a one-block file has
// no 5000/200 NVRAM (cleared, nothing written). On a three-block file the
// 3100's in block 2, blocks 0 and 1 unchanged by it; a two-block file has
// no 3100 NVRAM and keeps working for the other two.
`timescale 1ns/1ps
`default_nettype none

module tb_nvram;
  logic clk = 1'b0;
  always #5 clk = !clk;

  logic        rst_n = 1'b0;
  logic [64:0] rtc = '0;
  logic [4:0]  tz = '0;
  logic        img_mounted = 1'b0, img_readonly = 1'b0;
  logic [63:0] img_size = '0;
  logic [31:0] sd_lba;
  logic [5:0]  sd_blk_cnt;
  logic        sd_rd, sd_wr, sd_ack = 1'b0, sd_buff_wr, w_wr = 1'b0;
  logic [13:0] sd_buff_addr;
  logic [7:0]  sd_buff_dout, sd_buff_din;
  logic [12:0] w_addr = '0;
  logic [15:0] w_dout = '0, w_din;

  hps_bytes u_hb (
    .clk, .w_wr(1'b0), .w_addr('0), .w_data('0), .w_wait(), .b_wr(), .b_addr(), .b_data(), .b_wait(1'b0),
    .sd_ack({4'd0, sd_ack, 3'd0}), .sdw_addr(w_addr), .sdw_dout(w_dout), .sdw_wr(w_wr), .sdw_din(w_din),
    .sd_addr(sd_buff_addr), .sd_dout(sd_buff_dout), .sd_wr(sd_buff_wr), .sd_din({32'd0, sd_buff_din, 24'd0})
  );

  logic        h_we, h_seed, nv_chg, busy, irq;
  logic [1:0]  model = 2'd0;
  logic        nv_busy;
  logic [5:0]  h_addr;
  logic [7:0]  h_wd, h_rd, rd;
  logic [47:0] h_time;
  logic        sel = 1'b0, we = 1'b0;
  logic [5:0]  addr = '0;
  logic [7:0]  wd = '0;

  dec_nvram #(.QUIET(2000)) dut (
    .clk, .rst_n, .rtc, .tz, .model, .busy(nv_busy), .img_mounted, .img_readonly, .img_size, .sd_lba, .sd_blk_cnt,
    .sd_rd, .sd_wr, .sd_ack, .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din,
    .h_we, .h_addr, .h_wd, .h_rd, .h_seed, .h_time, .nv_chg
  );

  kmin_rtc u_rtc (
    .clk, .rst_n, .reset_n(1'b1), .tick(1'b0), .sel, .we, .addr, .wd, .busy, .rd, .irq, .dbg(),
    .h_we, .h_addr, .h_wd, .h_rd, .h_seed, .h_time, .nv_chg
  );

  logic [7:0] file [1536];
  int errors = 0, reads = 0, writes = 0;

  // hps_io: a read or write request is served a few clocks later, one word
  // every 7 clocks, the least hps_bytes takes (the real one is slower)
  always @(posedge clk) begin
    if (sd_rd || sd_wr) begin
      logic w;
      w = sd_wr;
      repeat (5) @(posedge clk);
      if (sd_lba > 2 || sd_blk_cnt != 0 || 64'(sd_lba + 1) * 512 > img_size) begin
        errors++; $display("tb_nvram: block %0d, count %0d, file of %0d bytes", sd_lba, sd_blk_cnt, img_size);
      end
      sd_ack <= 1'b1;
      repeat (6) @(posedge clk);
      for (int i = 0; i < 512; i += 2) begin
        int fa;
        fa = int'(sd_lba) * 512 + i;
        w_addr <= 13'(i / 2);
        if (!w) begin
          w_dout <= {file[fa + 1], file[fa]};
          @(posedge clk) w_wr <= 1'b1;
          @(posedge clk) w_wr <= 1'b0;
          repeat (5) @(posedge clk);
        end else begin
          repeat (7) @(posedge clk);
          {file[fa + 1], file[fa]} = w_din;
        end
      end
      @(posedge clk) sd_ack <= 1'b0;
      if (w) writes++; else reads++;
    end
  end

  task automatic check(input string what, input logic [7:0] got, input logic [7:0] want);
    if (got !== want) begin
      errors++;
      $display("tb_nvram: %s: %02x, expected %02x", what, got, want);
    end
  endtask

  task automatic cpu(input logic w, input logic [5:0] a, input logic [7:0] v, output logic [7:0] q);
    @(negedge clk);
    while (busy) @(negedge clk);
    sel = 1'b1; we = w; addr = a; wd = v;
    #1 q = rd;
    @(negedge clk);
    sel = 1'b0; we = 1'b0;
  endtask

  task automatic power_up();
    rst_n = 1'b0;
    img_mounted = 1'b0;
    rtc[64] = 1'b0;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    repeat (5) @(negedge clk);
  endtask

  function automatic logic [7:0] bcd(input int v);
    return 8'((v / 10) * 16 + v % 10);
  endfunction

  task automatic send_rtc(input int y, input int mo, input int d, input int h, input int m,
                          input int s, input int wday);
    @(negedge clk);
    rtc[63:0] = {8'h40, 8'(wday), bcd(y), bcd(mo), bcd(d), bcd(h), bcd(m), bcd(s)};
    repeat (3) @(negedge clk);
    rtc[64] = !rtc[64];
    repeat (20) @(negedge clk);
  endtask

  task automatic mount(input bit ro, input int size);
    @(negedge clk);
    img_readonly = ro; img_size = 64'(size); img_mounted = 1'b1;
    @(negedge clk);
    img_mounted = 1'b0;
    repeat (20) @(negedge clk);
    wait (!sd_ack && !sd_rd && dut.st == 0);
    repeat (20) @(negedge clk);
  endtask

  task automatic expect_time(input string what, input logic bin, input int mo, input int d,
                             input int h, input int dw);
    logic [7:0] q;
    cpu(1'b0, 6'd8, 8'd0, q); check({what, " month"}, q, bin ? 8'(mo) : bcd(mo));
    cpu(1'b0, 6'd7, 8'd0, q); check({what, " date"}, q, bin ? 8'(d) : bcd(d));
    cpu(1'b0, 6'd4, 8'd0, q); check({what, " hour"}, q, bin ? 8'(h) : bcd(h));
    cpu(1'b0, 6'd6, 8'd0, q); check({what, " day of the week"}, q, 8'(dw));
    cpu(1'b0, 6'd9, 8'd0, q); check({what, " year"}, q, bin ? 8'd72 : 8'h72);
  endtask

  initial begin
    logic [7:0] q;
    int r0, w0;
    for (int i = 0; i < 1536; i++) file[i] = 8'h00;

    // no file: the time from the MiSTer's clock, into 1972
    power_up();
    send_rtc(26, 12, 12, 22, 30, 6, 6);                        // a Saturday, not a leap year
    expect_time("2026-12-12", 1'b1, 12, 11, 22, 7);
    cpu(1'b0, 6'd0, 8'd0, q); check("seconds", q, 8'd6);
    cpu(1'b0, 6'd2, 8'd0, q); check("minutes", q, 8'd30);
    cpu(1'b0, 6'd11, 8'd0, q); check("B", q, 8'h06);
    // a second RTC message does not set the time again
    send_rtc(26, 1, 5, 3, 4, 0, 1);
    expect_time("second message", 1'b1, 12, 11, 22, 7);
    power_up(); send_rtc(25, 3, 1, 0, 0, 0, 6);  expect_time("2025-03-01", 1'b1, 2, 29, 0, 7);
    power_up(); send_rtc(24, 3, 1, 0, 0, 0, 5);  expect_time("2024-03-01", 1'b1, 3, 1, 0, 6);
    power_up(); send_rtc(25, 2, 28, 0, 0, 0, 5); expect_time("2025-02-28", 1'b1, 2, 28, 0, 6);
    power_up(); send_rtc(26, 5, 1, 0, 0, 0, 5);  expect_time("2026-05-01", 1'b1, 4, 30, 0, 6);
    power_up(); send_rtc(26, 1, 1, 0, 0, 0, 4);  expect_time("2026-01-01", 1'b1, 1, 1, 0, 5);
    // the zone: local time to UTC
    tz = 5'd6;                                                  // UTC-6
    power_up(); send_rtc(26, 12, 13, 0, 51, 0, 0);  expect_time("UTC-6 00:51 Sunday", 1'b1, 12, 12, 6, 1);
    power_up(); send_rtc(26, 12, 31, 20, 0, 0, 4); expect_time("UTC-6 Dec 31 20:00", 1'b1, 1, 1, 2, 6);
    power_up(); send_rtc(24, 2, 28, 19, 0, 0, 3);  expect_time("UTC-6 2024-02-28 19:00", 1'b1, 2, 29, 1, 5);
    power_up(); send_rtc(26, 4, 30, 18, 0, 0, 4);  expect_time("UTC-6 2026-04-30 18:00", 1'b1, 4, 30, 0, 6);
    tz = 5'd21;                                                 // UTC+9
    power_up(); send_rtc(25, 1, 1, 5, 0, 0, 3);    expect_time("UTC+9 2025-01-01 05:00", 1'b1, 12, 31, 20, 3);
    power_up(); send_rtc(26, 3, 1, 8, 0, 0, 0);    expect_time("UTC+9 2026-03-01 08:00", 1'b1, 2, 28, 23, 7);
    power_up(); send_rtc(26, 3, 1, 9, 0, 0, 0);    expect_time("UTC+9 2026-03-01 09:00", 1'b1, 2, 29, 0, 1);
    tz = 5'd26;                                                 // UTC+14
    power_up(); send_rtc(26, 6, 15, 13, 0, 0, 1);  expect_time("UTC+14 13:00", 1'b1, 6, 13, 23, 1);
    // a change of zone seeds again
    tz = 5'd0;
    power_up(); send_rtc(26, 12, 13, 0, 51, 0, 0); expect_time("as-is", 1'b1, 12, 12, 0, 1);
    tz = 5'd6; repeat (20) @(negedge clk);           expect_time("zone changed", 1'b1, 12, 12, 6, 1);
    tz = 5'd0;
    // a clock never set (1970): not used, the chip keeps its power-up time
    power_up(); send_rtc(70, 1, 1, 0, 0, 0, 4);
    expect_time("1970 clock: power-up time kept", 1'b1, 1, 1, 0, 1);
    if (reads != 0 || writes != 0) begin errors++; $display("tb_nvram: block I/O with no file"); end

    // a new file of zeros: mounted before the clock arrives, as Main does;
    // not loaded (no header), so A, B and the NVRAM stay as at power-up
    power_up();
    mount(1'b0, 512);
    send_rtc(26, 12, 12, 22, 30, 6, 6);
    if (reads != 1) begin errors++; $display("tb_nvram: %0d reads at the mount", reads); end
    cpu(1'b0, 6'd11, 8'd0, q); check("B from a file of zeros", q, 8'h06);
    cpu(1'b0, 6'd10, 8'd0, q); check("A from a file of zeros", q, 8'h20);
    expect_time("after a file of zeros", 1'b1, 12, 11, 22, 7);
    // the PROM's settings: BCD, NVRAM bytes; written back once, when quiet
    cpu(1'b1, 6'd11, 8'h02, q);
    cpu(1'b1, 6'd20, 8'h42, q);
    cpu(1'b1, 6'd63, 8'h99, q);
    cpu(1'b1, 6'd0, 8'h17, q);                              // the time: no write-back of its own
    repeat (6000) @(negedge clk);
    wait (!sd_ack && !sd_wr);
    if (writes != 1) begin errors++; $display("tb_nvram: %0d writes, expected 1", writes); end
    check("header D", file[0], "D"); check("header S", file[1], "S");
    check("header 1", file[2], "1"); check("header 2", file[3], "2");
    check("header version", file[4], 8'd1);
    check("file A", file[64 + 10], 8'h20);
    check("file B", file[64 + 11], 8'h02);
    check("file byte 20", file[64 + 20], 8'h42);
    check("file byte 63", file[64 + 63], 8'h99);
    check("file byte 128", file[128], 8'h00);
    // an unchanged write: no write-back
    w0 = writes;
    cpu(1'b1, 6'd20, 8'h42, q);
    repeat (6000) @(negedge clk);
    if (writes != w0) begin errors++; $display("tb_nvram: a write-back with no change"); end

    // power cycle with the file: A, B and the NVRAM back, the time in BCD
    file[64 + 0] = 8'h55;                                   // the time in the file is not used
    file[64 + 40] = 8'hA5;
    power_up();
    r0 = reads;
    mount(1'b0, 512);
    send_rtc(26, 12, 12, 22, 30, 6, 6);
    if (reads != r0 + 1) begin errors++; $display("tb_nvram: no read after the power cycle"); end
    cpu(1'b0, 6'd11, 8'd0, q); check("B restored", q, 8'h02);
    cpu(1'b0, 6'd20, 8'd0, q); check("byte 20 restored", q, 8'h42);
    cpu(1'b0, 6'd40, 8'd0, q); check("byte 40 restored", q, 8'hA5);
    cpu(1'b0, 6'd63, 8'd0, q); check("byte 63 restored", q, 8'h99);
    cpu(1'b0, 6'd0, 8'd0, q);  check("seconds seeded, BCD", q, 8'h06);
    expect_time("restored BCD", 1'b0, 12, 11, 22, 7);

    // the clock before the mount: seeded, then again in the file's format
    power_up();
    send_rtc(26, 12, 12, 22, 30, 6, 6);
    expect_time("before the mount", 1'b1, 12, 11, 22, 7);
    mount(1'b0, 512);
    repeat (20) @(negedge clk);
    expect_time("after the mount", 1'b0, 12, 11, 22, 7);

    // read-only: loaded, never written
    power_up();
    w0 = writes;
    mount(1'b1, 512);
    send_rtc(26, 12, 12, 22, 30, 6, 6);
    cpu(1'b0, 6'd20, 8'd0, q); check("byte 20, read-only file", q, 8'h42);
    cpu(1'b1, 6'd20, 8'h43, q);
    repeat (6000) @(negedge clk);
    if (writes != w0) begin errors++; $display("tb_nvram: a read-only file written"); end

    // models on a two-block file: the 5000/1xx's block as left above
    begin
      logic [7:0] blk0 [512];
      power_up();
      for (int i = 512; i < 1024; i++) file[i] = 8'h00;
      model = 2'd0;
      mount(1'b0, 1024);
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/1xx byte 20", q, 8'h42);
      cpu(1'b1, 6'd30, 8'h55, q);
      repeat (6000) @(negedge clk);               // written back to block 0
      for (int i = 0; i < 512; i++) blk0[i] = file[i];
      if (file[64 + 30] != 8'h55) begin errors++; $display("tb_nvram: 5000/1xx byte 30 not in block 0"); end
      // the 5000/200: its block is empty: the chip's bytes 14-63 cleared
      w0 = writes;
      model = 2'd1;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/200 byte 20, new block", q, 8'h00);
      cpu(1'b0, 6'd30, 8'd0, q); check("5000/200 byte 30, new block", q, 8'h00);
      cpu(1'b1, 6'd20, 8'h99, q);
      repeat (6000) @(negedge clk);               // written back to block 1
      if (file[512 + 64 + 20] != 8'h99 || file[512] != 8'h44) begin
        errors++; $display("tb_nvram: 5000/200 NVRAM not in block 1");
      end
      cpu(1'b1, 6'd21, 8'h77, q);                // dirty when the model changes back
      repeat (4) @(negedge clk);
      model = 2'd0;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      if (file[512 + 64 + 21] != 8'h77) begin errors++; $display("tb_nvram: 5000/200 NVRAM not saved at the change"); end
      for (int i = 0; i < 512; i++)
        if (i >= 64 && i < 78) begin end         // the time and A-D are written with any save
        else if (file[i] != blk0[i]) begin
          errors++; $display("tb_nvram: block 0 byte %0d changed by the 5000/200: %02x, was %02x", i, file[i], blk0[i]);
        end
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/1xx byte 20 back", q, 8'h42);
      cpu(1'b0, 6'd30, 8'd0, q); check("5000/1xx byte 30 back", q, 8'h55);
      // and to the 5000/200 again: its own NVRAM back
      model = 2'd1;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/200 byte 20 back", q, 8'h99);
      cpu(1'b0, 6'd21, 8'd0, q); check("5000/200 byte 21 back", q, 8'h77);
      // a one-block file: the 5000/200 has no NVRAM there and writes nothing
      model = 2'd0;
      @(negedge clk);
      wait (!nv_busy);
      power_up();
      w0 = writes;
      for (int i = 0; i < 512; i++) blk0[i] = file[i];
      mount(1'b0, 512);
      model = 2'd1;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/200 byte 20, one-block file", q, 8'h00);
      cpu(1'b1, 6'd20, 8'h11, q);
      repeat (6000) @(negedge clk);
      model = 2'd0;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      if (writes != w0) begin errors++; $display("tb_nvram: a one-block file written by the 5000/200"); end
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/1xx byte 20 after a one-block 5000/200", q, 8'h42);
      for (int i = 0; i < 512; i++)
        if (file[i] != blk0[i]) begin errors++; $display("tb_nvram: block 0 byte %0d changed", i); end
    end

    // the 3100 on a three-block file: block 2, the others unchanged by it
    begin
      logic [7:0] old [1024];
      power_up();
      for (int i = 1024; i < 1536; i++) file[i] = 8'h00;
      model = 2'd0;
      mount(1'b0, 1536);
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/1xx byte 20, three blocks", q, 8'h42);
      for (int i = 0; i < 1024; i++) old[i] = file[i];
      model = 2'd2;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      cpu(1'b0, 6'd20, 8'd0, q); check("3100 byte 20, new block", q, 8'h00);
      cpu(1'b1, 6'd25, 8'h31, q);
      repeat (6000) @(negedge clk);               // written back to block 2
      if (file[1024 + 64 + 25] != 8'h31 || file[1024] != 8'h44) begin
        errors++; $display("tb_nvram: 3100 NVRAM not in block 2");
      end
      cpu(1'b1, 6'd26, 8'h32, q);                 // dirty when the model changes
      repeat (4) @(negedge clk);
      model = 2'd1;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      if (file[1024 + 64 + 26] != 8'h32) begin errors++; $display("tb_nvram: 3100 NVRAM not saved at the change"); end
      for (int i = 0; i < 1024; i++)
        if (file[i] != old[i]) begin errors++; $display("tb_nvram: byte %0d changed by the 3100", i); end
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/200 byte 20 after the 3100", q, 8'h99);
      model = 2'd2;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      cpu(1'b0, 6'd25, 8'd0, q); check("3100 byte 25 back", q, 8'h31);
      cpu(1'b0, 6'd26, 8'd0, q); check("3100 byte 26 back", q, 8'h32);
      // a two-block file: no 3100 NVRAM, nothing written; the 5000/1xx's intact
      model = 2'd0;
      @(negedge clk);
      wait (!nv_busy);
      power_up();
      w0 = writes;
      for (int i = 0; i < 1024; i++) old[i] = file[i];
      mount(1'b0, 1024);
      model = 2'd2;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      cpu(1'b0, 6'd25, 8'd0, q); check("3100 byte 25, two-block file", q, 8'h00);
      cpu(1'b1, 6'd25, 8'h12, q);
      repeat (6000) @(negedge clk);
      model = 2'd0;
      @(negedge clk);
      wait (!nv_busy);
      repeat (20) @(negedge clk);
      if (writes != w0) begin errors++; $display("tb_nvram: a two-block file written by the 3100"); end
      cpu(1'b0, 6'd20, 8'd0, q); check("5000/1xx byte 20 after a two-block 3100", q, 8'h42);
      for (int i = 0; i < 1024; i++)
        if (file[i] != old[i]) begin errors++; $display("tb_nvram: byte %0d changed (two blocks)", i); end
    end

    if (errors == 0)
      $display("PASS tb_nvram: seed in 1972, zero file, write-back, power cycle, read-only, models 1xx/200/1xx/200 and 1xx/3100/200/3100 in their own blocks (%0d reads, %0d writes)",
               reads, writes);
    else
      $display("FAIL tb_nvram: %0d errors", errors);
    $finish;
  end
endmodule
`default_nettype wire
