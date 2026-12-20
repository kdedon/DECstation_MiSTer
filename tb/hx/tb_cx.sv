// hx_slot as a CX (PMAG-BA) against a DDRAM-style memory model: the option
// ROM from its bank at +0x380000 and +0x3C0000, VRAM byte, halfword and
// word accesses at +0 and +0x100000 against a reference, the Bt459 ports
// repeating through +0x200000, the retrace interrupt (60 Hz, held until a
// write to +0x300000) and the 1024x864 picture.
//   +seed=<n> +ops=<n>
`timescale 1ns/1ps
`default_nettype none
module tb_cx;

  // clk at 100 MHz, clk_pix at the CX's 69.1968 MHz
  logic clk = 1'b0, clk_pix = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  always #7.225806 clk_pix = ~clk_pix;

  logic        req = 1'b0, we = 1'b0, ack, irq;
  logic [23:2] addr = '0;
  logic [3:0]  be = '0;
  logic [31:0] wdata = '0, rdata;
  logic [19:0] mem_addr;
  logic [7:0]  mem_burst, mem_be;
  logic        mem_rd, mem_we, mem_busy = 1'b0, mem_dout_ready = 1'b0;
  logic [63:0] mem_din, mem_dout = '0;
  logic        ce_pix, de, hs, vs, fb_en, fb_pal_wr;
  logic [7:0]  r, g, b, fb_pal_addr;
  logic [159:0] dbg;
  logic [4:0]  fb_format;
  logic [11:0] fb_width, fb_height;
  logic [31:0] fb_base;
  logic [13:0] fb_stride;
  logic [23:0] fb_pal_dout;

  hx_slot dut (
    .clk, .rst_n, .clk_pix, .native(1'b0), .authentic(1'b1), .tc_2x(1'b0), .pace_2x(1'b1), .clr(1'b0), .cx(1'b1),
    .kn01(1'b0), .mono(1'b0),
    .req, .we, .addr, .be, .wdata, .take(1'b1), .ack, .rdata, .irq,
    .mem_addr, .mem_burst, .mem_rd, .mem_we, .mem_din, .mem_be, .mem_busy, .mem_dout,
    .mem_dout_ready, .ce_pix, .de, .hs, .vs, .r, .g, .b, .dbg,
    .fb_en, .fb_format, .fb_width, .fb_height, .fb_base, .fb_stride,
    .fb_pal_wr, .fb_pal_addr, .fb_pal_dout
  );

  // memory: 1M words; BUSY on 20% of clocks, reads back 6-20 clocks later in order
  logic [63:0] mem [0:(1 << 20) - 1];
  logic [63:0] rq_d[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          wleft = 0, errors = 0;
  logic [19:0] waddr;

  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (!mem_busy && mem_rd) begin
      longint t = cyc + 6 + longint'($urandom_range(14));
      if (rq_t.size() != 0 && t <= rq_t[$]) t = rq_t[$] + 1;
      for (int i = 0; i < int'(mem_burst); i++) begin
        rq_d.push_back(mem[mem_addr + 20'(i)]);
        rq_t.push_back(t + i);
      end
    end
    if (!mem_busy && mem_we) begin
      logic [19:0] a;
      if (wleft == 0) begin a = mem_addr; wleft = int'(mem_burst) - 1; waddr = mem_addr + 20'd1; end
      else begin a = waddr; wleft--; waddr = waddr + 20'd1; end
      for (int k = 0; k < 8; k++) if (mem_be[k]) mem[a][8 * k +: 8] <= mem_din[8 * k +: 8];
    end
    mem_busy <= $urandom_range(4) == 0;
    mem_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      mem_dout_ready <= 1'b1;
      mem_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  // one slot access (offset in bytes); returns the read data
  task automatic access(input logic w, input logic [23:0] a, input logic [3:0] e,
                        input logic [31:0] d, output logic [31:0] q);
    @(posedge clk);
    req <= 1'b1; we <= w; addr <= a[23:2]; be <= e; wdata <= d;
    do @(posedge clk); while (!ack);
    q = rdata;
    req <= 1'b0;
  endtask

  // Bt459: register (address, data) through ports 0, 1 and 2
  task automatic bt_reg(input logic w, input logic [15:0] ra, input logic [7:0] d, output logic [7:0] v);
    logic [31:0] t;
    access(1'b1, 24'h200000, 4'h1, {24'd0, ra[7:0]}, t);
    access(1'b1, 24'h200004, 4'h1, {24'd0, ra[15:8]}, t);
    access(w, 24'h200008, 4'h1, {24'd0, d}, t);
    v = t[7:0];
  endtask
  task automatic sig_seed;
    logic [7:0] v;
    for (int i = 0; i < 3; i++) bt_reg(1'b1, 16'h020C + 16'(i), 8'h00, v);
  endtask
  task automatic sig_read(output logic [23:0] sg);
    logic [7:0] v;
    for (int i = 0; i < 3; i++) begin bt_reg(1'b0, 16'h020C + 16'(i), 8'h00, v); sg[8 * i +: 8] = v; end
  endtask
  // clear the retrace interrupt and wait for the next
  task automatic next_irq;
    logic [31:0] t;
    access(1'b1, 24'h300000, 4'hF, 32'd0, t);
    do @(posedge clk); while (!irq);
  endtask

  task automatic check(input string what, input logic [31:0] got, input logic [31:0] exp);
    if (got !== exp) begin
      errors++;
      if (errors < 20) $display("FAIL %s: %h, expected %h", what, got, exp);
    end
  endtask

  logic [7:0]  vref [0:(1 << 20) - 1];
  logic [7:0]  rom  [0:65535];
  logic [31:0] q;

  // active pixels since the retrace interrupt came
  logic irq_d = 1'b0, de_since_irq = 1'b0;
  always @(posedge clk) begin
    irq_d <= irq;
    if (irq && !irq_d) de_since_irq <= 1'b0;
    else if (ce_pix && de) de_since_irq <= 1'b1;
  end

  // the picture: active pixels and lines of each frame
  int px_n = 0, ln_n = 0, frames = 0, bad_frames = 0;
  logic de_d = 1'b0, vs_d = 1'b0;
  always @(posedge clk_pix) if (ce_pix) begin
    de_d <= de; vs_d <= vs;
    if (de) px_n++;
    if (de && !de_d) ln_n++;
    if (vs && !vs_d) begin
      if (frames > 0 && (px_n != 1024 * 864 || ln_n != 864)) begin
        bad_frames++;
        $display("FAIL frame %0d: %0d pixels, %0d lines", frames, px_n, ln_n);
      end
      frames++;
      px_n = 0; ln_n = 0;
    end
  end

  // The raster in pixel clocks (the CX's: 1024 + 12 + 128 + 116 pixels,
  // 864 + 0 + 3 + 34 lines, vertical sync 12 pixels after the last active
  // line): checked between the second and the fourth vertical sync.
  longint pc = 0, t_def = 0, t_hsr = 0, t_hsf = 0, t_vsr = 0;
  logic   hs_q = 1'b0, de_q = 1'b0, vs_q = 1'b0;
  int     ras_err = 0, ras_n = 0, vs_seen = 0;
  task automatic ras(input string what, input longint got, input longint exp);
    if (got != exp && vs_seen >= 2 && vs_seen < 4) begin
      ras_err++;
      if (ras_err <= 5) $display("FAIL raster %s: %0d, expected %0d", what, got, exp);
    end else if (vs_seen >= 2 && vs_seen < 4) ras_n++;
  endtask
  always @(posedge clk_pix) if (ce_pix) begin
    pc <= pc + 1;
    hs_q <= hs; de_q <= de; vs_q <= vs;
    if (!de && de_q) t_def <= pc;
    if (de && !de_q && t_hsf != 0) ras("back porch", pc - t_hsf, 116);
    if (hs && !hs_q) begin
      if (t_hsr != 0) ras("line", pc - t_hsr, 1280);
      if (pc - t_def < 1280) ras("front porch", pc - t_def, 12);
      t_hsr <= pc;
    end
    if (!hs && hs_q) begin
      ras("hsync", pc - t_hsr, 128);
      t_hsf <= pc;
    end
    if (vs && !vs_q) begin
      if (t_vsr != 0) ras("frame", pc - t_vsr, 1280 * 901);
      ras("vertical front porch", pc - t_def, 12);
      t_vsr <= pc;
      vs_seen <= vs_seen + 1;
    end
    if (!vs && vs_q) ras("vsync", pc - t_vsr, 3 * 1280);
  end

  initial begin
    int seed, ops;
    longint t0, t1;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("ops=%d", ops)) ops = 4000;
    void'($urandom(seed));
    for (int i = 0; i < (1 << 20); i++) mem[i] = {$urandom, $urandom};
    // the ROM banks: the HX's at word 0x80000, the CX's at 0x84000
    for (int i = 0; i < 65536; i++) begin
      rom[i] = 8'($urandom);
      mem[20'h84000 + i / 8][8 * (i % 8) +: 8] = rom[i];
    end
    for (int i = 0; i < (1 << 20); i++) vref[i] = 8'd0;
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    // the first access waits for the VRAM clear
    access(1'b0, 24'h380000, 4'hF, 32'd0, q);
    check("ROM 0", q, {4{rom[0]}});

    // option ROM at both offsets
    for (int i = 0; i < 300; i++) begin
      int n = (i < 64) ? 32'h3E0 / 4 + i : $urandom_range(65535);
      access(1'b0, 24'h380000 + 24'(4 * n), 4'hF, 32'd0, q);
      check($sformatf("ROM %h at 0x380000", n), q, {4{rom[n]}});
      access(1'b0, 24'h3C0000 + 24'(4 * n), 4'hF, 32'd0, q);
      check($sformatf("ROM %h at 0x3C0000", n), q, {4{rom[n]}});
    end

    // Bt459: address registers back, ID, repeating ports
    access(1'b1, 24'h200000, 4'h1, 32'h00, q);
    access(1'b1, 24'h200004, 4'h1, 32'h02, q);
    access(1'b0, 24'h200008, 4'hF, 32'd0, q);
    check("Bt459 ID", q[7:0], 8'h4A);
    access(1'b1, 24'h2ABCD0, 4'h1, 32'h34, q);
    access(1'b1, 24'h2FFFF4, 4'h1, 32'h03, q);
    access(1'b0, 24'h200000, 4'hF, 32'd0, q);
    check("Bt459 address low", q[7:0], 8'h34);
    access(1'b0, 24'h212344, 4'hF, 32'd0, q);
    check("Bt459 address high", q[7:0], 8'h03);

    // VRAM, at +0 and its copy at +0x100000
    for (int i = 0; i < ops; i++) begin
      logic [19:0] o = 20'($urandom);
      logic [23:0] a = {3'd0, 1'($urandom), o};
      int k = $urandom_range(9);
      if (k < 5) begin
        logic [3:0] e;
        logic [31:0] d = $urandom;
        unique case ($urandom_range(2))
          0: e = 4'b0001 << o[1:0];
          1: e = o[1] ? 4'b1100 : 4'b0011;
          default: e = 4'hF;
        endcase
        access(1'b1, a, e, d, q);
        for (int j = 0; j < 4; j++) if (e[j]) vref[{o[19:2], 2'(j)}] = d[8 * j +: 8];
      end else begin
        access(1'b0, a, 4'hF, 32'd0, q);
        check($sformatf("VRAM read %h", a), q,
              {vref[{o[19:2], 2'd3}], vref[{o[19:2], 2'd2}], vref[{o[19:2], 2'd1}], vref[{o[19:2], 2'd0}]});
      end
    end
    repeat (200) @(posedge clk);
    for (int i = 0; i < (1 << 20); i++)
      if (mem[i / 8][8 * (i % 8) +: 8] !== vref[i]) begin
        errors++;
        if (errors < 20) $display("FAIL VRAM byte %h: %h, expected %h", i, mem[i / 8][8 * (i % 8) +: 8], vref[i]);
      end
    for (int i = 20'h80000; i < 20'h84000; i++)
      if (mem[i][63:0] === 64'd0) begin errors++; $display("FAIL HX ROM bank written at %h", i); break; end

    // retrace interrupt: held until cleared, then again a frame later
    access(1'b1, 24'h300000, 4'hF, 32'd0, q);
    check("interrupt clear", {31'd0, irq}, 32'd0);
    do @(posedge clk); while (!irq);
    t0 = cyc;
    repeat (50000) @(posedge clk);
    check("interrupt held", {31'd0, irq}, 32'd1);
    access(1'b0, 24'h300000, 4'hF, 32'd0, q);
    check("interrupt register read", q, 32'd0);
    check("interrupt held after read", {31'd0, irq}, 32'd1);
    access(1'b1, 24'h37FFFC, 4'h1, 32'd0, q);
    check("interrupt cleared", {31'd0, irq}, 32'd0);
    do @(posedge clk); while (!irq);
    t1 = cyc;
    if (t1 - t0 < 1656000 || t1 - t0 > 1677000) begin
      errors++;
      $display("FAIL retrace period %0d clocks (60 Hz: 1666667)", t1 - t0);
    end
    // signature, as the ROM's tests take it: change the picture and seed in
    // the retrace, read a frame later. The same picture and seed again must
    // give the same value; another picture another.
    begin
      logic [23:0] sa, sb, sc;
      logic [7:0]  v;
      bt_reg(1'b1, 16'h020B, 8'h00, v);              // test register: phase 0
      for (int c = 1; c < 3; c++) begin              // colours 0x11 and 0x22
        access(1'b1, 24'h200000, 4'h1, {24'd0, 8'h11 * 8'(c)}, q);
        access(1'b1, 24'h200004, 4'h1, 32'd0, q);
        for (int k = 0; k < 3; k++) access(1'b1, 24'h20000C, 4'h1, {24'd0, 8'h40 * 8'(c) + 8'(k)}, q);
      end
      next_irq();
      access(1'b1, 24'(100 * 1024 + 50), 4'h1, 32'h11, q);
      sig_seed();
      check("retrace before the active area", {31'd0, de_since_irq}, 32'd0);
      next_irq();
      sig_read(sa);
      sig_seed();
      next_irq();
      sig_read(sb);
      check("signature of an unchanged picture", {8'd0, sb}, {8'd0, sa});
      access(1'b1, 24'(100 * 1024 + 50), 4'h1, 32'h22, q);
      sig_seed();
      next_irq();
      sig_read(sc);
      if (sc == sa) begin errors++; $display("FAIL signature %h unchanged by a new pixel", sc); end
    end
    while (frames < 3) @(posedge clk);
    if (dbg[15:0] != 16'd0) $display("note: underrun seen");

    while (vs_seen < 4) @(posedge clk);
    if (ras_n < 1000) begin errors++; $display("FAIL raster: %0d checks", ras_n); end
    errors += ras_err;
    if (errors == 0 && bad_frames == 0)
      $display("PASS cx seed %0d: %0d VRAM accesses, ROM, Bt459, retrace %0d clocks, %0d frames of 1024x864, raster 1280x901 (%0d checks)",
               seed, ops, t1 - t0, frames, ras_n);
    else
      $display("FAIL cx seed %0d: %0d errors, %0d bad frames", seed, errors, bad_frames);
    $finish;
  end

  initial begin #(500ms); $display("FAIL cx: timeout"); $finish; end

endmodule

`default_nettype wire
