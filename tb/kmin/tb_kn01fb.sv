// The DECstation 3100's video (kn01_fb) on hx_slot in KN01 mode, against
// a DDRAM-style memory model: the VDAC's maps written and read back;
// colour VRAM word, halfword and byte accesses with plane masks against a
// reference, aliased through the 4 MB window; the picture (1024x864, the
// colour map through the read mask) against VRAM; the PCC's sprite over
// it in the overlay colours; region 2's video interrupt once a frame,
// cleared from the CSR; the test flip-flop; the VDAC comparators sampled
// in region 1 from overlay 12 with both planes forced; then mono VRAM
// (bit 0 leftmost, the undisplayed half kept) and its picture; then no
// frame buffer: VRAM reads 0, the "none" sense bits.
//   +seed=<n> +ops=<n> +dump=<file>: every shown pixel, and a line at each
//   frame start, to compare builds
`timescale 1ns/1ps
`default_nettype none
module tb_kn01fb;

  // clk at 100 MHz, clk_pix at the 3100's 69.1968 MHz
  logic clk = 1'b0, clk_pix = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  always #7.225806 clk_pix = ~clk_pix;

  logic        req = 1'b0, we = 1'b0, ack, vint_clr = 1'b0, clr = 1'b0;
  logic [1:0]  fb = 2'd2;
  logic [23:2] addr = '0;
  logic [3:0]  be = '0;
  logic [31:0] wdata = '0, rdata;
  logic [5:0]  csr;

  logic        v_req, v_we, v_ack;
  logic [23:2] v_addr;
  logic [3:0]  v_be;
  logic [31:0] v_wdata, v_rdata;
  logic        sc_ce, sc_act, sc_de, sc_hs, sc_vs;
  logic [7:0]  sc_pix;
  logic [11:0] sc_px, sc_py;
  logic        ce_pix, de, hs, vs;
  logic [7:0]  r, g, b;

  logic [19:0] mem_addr;
  logic [7:0]  mem_burst, mem_be;
  logic        mem_rd, mem_we, mem_busy = 1'b0, mem_dout_ready = 1'b0;
  logic [63:0] mem_din, mem_dout = '0;

  kn01_fb dut (
    .clk, .rst_n, .clk_pix, .fb,
    .req, .we, .addr, .be, .wdata, .take(1'b1), .ack, .rdata,
    .v_req, .v_we, .v_addr, .v_be, .v_wdata, .v_ack, .v_rdata,
    .sc_ce, .sc_act, .sc_de, .sc_hs, .sc_vs, .sc_pix, .sc_px, .sc_py,
    .ce_pix, .de, .hs, .vs, .r, .g, .b, .csr, .vint_clr
  );

  /* verilator lint_off PINCONNECTEMPTY */
  hx_slot hx (
    .clk, .rst_n, .clk_pix, .native(1'b0), .authentic(1'b1), .tc_2x(1'b0), .pace_2x(1'b0), .clr, .cx(1'b1), .kn01(1'b1),
    .mono(fb == 2'd1),
    .req(v_req), .we(v_we), .addr(v_addr), .be(v_be), .wdata(v_wdata), .take(1'b1),
    .ack(v_ack), .rdata(v_rdata), .irq(),
    .mem_addr, .mem_burst, .mem_rd, .mem_we, .mem_din, .mem_be, .mem_busy, .mem_dout,
    .mem_dout_ready,
    .sc_ce, .sc_act, .sc_de, .sc_hs, .sc_vs, .sc_pix, .sc_px, .sc_py,
    .ce_pix(), .de(), .hs(), .vs(), .r(), .g(), .b(), .dbg(),
    .fb_en(), .fb_format(), .fb_width(), .fb_height(), .fb_base(), .fb_stride(),
    .fb_pal_wr(), .fb_pal_addr(), .fb_pal_dout()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // memory: 1M words; BUSY on 20% of clocks, reads back 6-20 clocks later in order
  logic [63:0] mem [0:(1 << 20) - 1];
  logic [63:0] rq_d[$];
  longint      rq_t[$];
  longint      cyc = 0;
  int          wleft = 0, errors = 0;
  logic [19:0] waddr;

  // the model's own random stream: the test's data stays the same however
  // the picture's timing moves
  int m_seed = 1;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (!mem_busy && mem_rd) begin
      longint t = cyc + 6 + longint'($unsigned($random(m_seed)) % 15);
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
    mem_busy <= $unsigned($random(m_seed)) % 5 == 0;
    mem_dout_ready <= 1'b0;
    if (rq_t.size() != 0 && rq_t[0] <= cyc) begin
      mem_dout_ready <= 1'b1;
      mem_dout <= rq_d.pop_front();
      void'(rq_t.pop_front());
    end
  end

  task automatic access(input logic w, input logic [23:0] a, input logic [3:0] e,
                        input logic [31:0] d, output logic [31:0] q);
    @(posedge clk);
    req <= 1'b1; we <= w; addr <= a[23:2]; be <= e; wdata <= d;
    do @(posedge clk); while (!ack);
    q = rdata;
    req <= 1'b0;
  endtask
  task automatic wr(input logic [23:0] a, input logic [31:0] d, input logic [3:0] e = 4'hF);
    logic [31:0] t;
    access(1'b1, a, e, d, t);
  endtask
  task automatic rd(input logic [23:0] a, output logic [31:0] q);
    access(1'b0, a, 4'hF, 32'd0, q);
  endtask

  task automatic check(input string what, input logic [31:0] got, input logic [31:0] exp);
    if (got !== exp) begin
      errors++;
      if (errors < 30) $display("FAIL %s: %h, expected %h", what, got, exp);
    end
  endtask

  localparam logic [23:0] PM = 24'h000000, PCC = 24'h100000, VD = 24'h200000, VR = 24'hC00000;

  task automatic pcc(input int n, input logic [15:0] d);
    wr(PCC + 24'(4 * n), {16'd0, d}, 4'h3);
  endtask

  // the reference: colour map, overlay, VRAM bytes
  logic [23:0] pal [256];
  logic [23:0] ovl [16];
  logic [7:0]  vref [0:(1 << 20) - 1];

  task automatic vdac_map(input logic ov, input logic [7:0] i, input logic [23:0] c);
    wr(VD + (ov ? 24'h10 : 24'h0), {24'd0, i}, 4'h1);
    wr(VD + (ov ? 24'h14 : 24'h4), {24'd0, c[23:16]}, 4'h1);
    wr(VD + (ov ? 24'h14 : 24'h4), {24'd0, c[15:8]}, 4'h1);
    wr(VD + (ov ? 24'h14 : 24'h4), {24'd0, c[7:0]}, 4'h1);
    if (ov) ovl[i[3:0]] = c; else pal[i] = c;
  endtask

  // a frame of the picture
  logic [23:0] frame [0:864 * 1024 - 1];
  int          fx, fy, fpx;
  logic        cap = 1'b0, capping = 1'b0, de_d = 1'b0, vs_d = 1'b0;
  always @(posedge clk_pix) if (ce_pix) begin
    de_d <= de; vs_d <= vs;
    if (vs && !vs_d) begin
      if (capping) begin
        capping <= 1'b0;
        cap <= 1'b0;
        if (fpx != 1024 * 864 || fy != 864) begin
          errors++;
          $display("FAIL frame: %0d pixels, %0d lines", fpx, fy);
        end
      end else if (cap) begin
        capping <= 1'b1;
        fx = 0; fy = 0; fpx = 0;
      end
    end else if (capping && de) begin
      if (fy < 864 && fx < 1024) frame[fy * 1024 + fx] = {r, g, b};
      fx++; fpx++;
      if (fx == 1024) begin fx = 0; fy++; end
    end
  end
  int    dump_fd = 0;
  string dump_fn;
  initial if ($value$plusargs("dump=%s", dump_fn)) dump_fd = $fopen(dump_fn, "w");
  always @(posedge clk_pix) if (dump_fd != 0 && ce_pix) begin
    if (vs && !vs_d) $fdisplay(dump_fd, "frame");
    if (de) $fdisplay(dump_fd, "%h", {r, g, b});
  end
  task automatic grab;
    cap = 1'b1;
    do @(posedge clk); while (cap);
  endtask

  // colour expected at a pixel: the frame buffer through mask and map,
  // under the sprite at (sx, sy) (screen coordinates) when on
  logic [15:0] spa [16], spb [16];
  task automatic check_frame(input string what, input logic mono_fb, input logic spr_on,
                             input int sx, input int sy, input logic [7:0] rmask);
    int bad = 0;
    for (int y = 0; y < 864; y++)
      for (int x = 0; x < 1024; x++) begin
        logic [7:0]  p;
        logic [23:0] e;
        logic        pa, pb;
        if (mono_fb) p = {vref[y * 256 + x / 8][x % 8], 7'd0};
        else         p = vref[y * 1024 + x];
        e = pal[p & rmask];
        pa = 1'b0; pb = 1'b0;
        if (spr_on && x >= sx && x < sx + 16 && y >= sy && y < sy + 16) begin
          pa = spa[y - sy][x - sx];
          pb = spb[y - sy][x - sx];
        end
        if (pa || pb) e = ovl[{pa, pb, 2'b00}];
        if (mono_fb) e = {3{e[15:8]}};
        if (frame[y * 1024 + x] !== e) begin
          bad++;
          if (bad < 6) $display("FAIL %s pixel (%0d, %0d): %h, expected %h", what, x, y,
                                frame[y * 1024 + x], e);
        end
      end
    errors += bad;
  endtask

  int vints = 0;
  logic vint_d = 1'b0;
  always @(posedge clk) begin
    vint_d <= csr[4];
    if (csr[4] && !vint_d) vints++;
  end

  logic [31:0] q;
  int          ops;
  initial begin
    if (!$value$plusargs("ops=%d", ops)) ops = 3000;
    begin int s; if ($value$plusargs("seed=%d", s)) void'($urandom(s)); end
    for (int i = 0; i < (1 << 20); i++) mem[i] = {$urandom, $urandom};
    // drawn before the picture runs, so its timing can't move them
    for (int i = 0; i < 16; i++) begin spa[i] = 16'($urandom); spb[i] = 16'($urandom); end
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;

    // ---------------------------------------------------------- VDAC
    for (int i = 0; i < 256; i++)
      vdac_map(1'b0, 8'(i), {8'(i), 8'(255 - i), 8'(i * 7)});
    for (int i = 0; i < 16; i++)
      vdac_map(1'b1, 8'(i), {8'(16 * i), 8'(200 - 8 * i), 8'(33 + i)});
    wr(VD + 24'h8, 32'hFF, 4'h1);
    wr(VD + 24'hC, 32'd200, 4'h1);
    for (int i = 0; i < 3; i++) begin
      rd(VD + 24'h4, q);
      check("VDAC colour map read", {24'd0, q[7:0]}, {24'd0, pal[200][8 * (2 - i) +: 8]});
    end
    wr(VD + 24'h1C, 32'd12, 4'h1);
    for (int i = 0; i < 3; i++) begin
      rd(VD + 24'h14, q);
      check("VDAC overlay read", {24'd0, q[7:0]}, {24'd0, ovl[12][8 * (2 - i) +: 8]});
    end

    // ---------------------------------------------------------- colour VRAM
    // VRAM is cleared after the reset
    for (int i = 0; i < (1 << 20); i++) vref[i] = 8'd0;
    rd(VR + 24'h12344, q); check("VRAM cleared", q, 32'd0);
    begin
      logic [7:0] pmv = 8'hFF;
      for (int n = 0; n < ops; n++) begin
        int k = $urandom_range(9);
        logic [19:0] o = 20'($urandom) & 20'hFFFFC;
        logic [23:0] a = {VR[23:22], 2'($urandom), o};   // the 1 MB repeats in the 4 MB window
        if (k == 0) begin
          pmv = $urandom_range(3) == 0 ? 8'hFF : 8'($urandom);
          wr(PM, {24'($urandom), pmv}, 4'h1);
        end else if (k < 6) begin
          logic [3:0]  e = $urandom_range(1) ? 4'hF : 4'($urandom_range(1, 15));
          logic [31:0] d = $urandom;
          wr(a, d, e);
          for (int j = 0; j < 4; j++)
            if (e[j]) vref[o + 20'(j)] = (vref[o + 20'(j)] & ~pmv) | (d[8 * j +: 8] & pmv);
        end else begin
          rd(a, q);
          check($sformatf("VRAM read %h", o), q, {vref[o + 3], vref[o + 2], vref[o + 1], vref[o]});
        end
      end
      wr(PM, 32'hFF, 4'h1);
    end
    // a pattern over the screen: every 4th line a ramp
    for (int y = 0; y < 864; y += 4)
      for (int x = 0; x < 1024; x += 4) begin
        logic [31:0] d = {8'(x + y + 3), 8'(x + y + 2), 8'(x + y + 1), 8'(x + y)};
        wr(VR + 24'(y * 1024 + x), d);
        for (int j = 0; j < 4; j++) vref[y * 1024 + x + j] = d[8 * j +: 8];
      end
    grab;
    check_frame("colour", 1'b0, 1'b0, 0, 0, 8'hFF);
    wr(VD + 24'h8, 32'h3C, 4'h1);
    grab;
    check_frame("colour, read mask 3C", 1'b0, 1'b0, 0, 0, 8'h3C);
    wr(VD + 24'h8, 32'hFF, 4'h1);

    // ---------------------------------------------------------- PCC sprite
    pcc(0, 16'h1000);                              // LODSA
    for (int i = 0; i < 16; i++) pcc(15, spa[i]);
    for (int i = 0; i < 16; i++) pcc(15, spb[i]);
    pcc(0, 16'h0005);                              // ENPA, ENPB
    pcc(1, 16'(212 + 101));
    pcc(2, 16'(34 + 57));
    grab;
    check_frame("sprite", 1'b0, 1'b1, 101, 57, 8'hFF);
    pcc(1, 16'(212 + 1016));                       // partly off the right edge
    pcc(2, 16'(34 + 856));
    grab;
    check_frame("sprite at the corner", 1'b0, 1'b1, 1016, 856, 8'hFF);
    // the second load starts again at plane A's top row
    pcc(0, 16'h1000);
    for (int i = 0; i < 16; i++) begin spa[i] = 16'h8001; pcc(15, spa[i]); end
    for (int i = 0; i < 16; i++) begin spb[i] = 16'h0000; pcc(15, spb[i]); end
    pcc(0, 16'h0001);                              // ENPA only
    pcc(1, 16'(212 + 3));
    pcc(2, 16'(34 + 0));
    grab;
    for (int i = 0; i < 16; i++) spb[i] = 16'h0000;
    check_frame("sprite plane A", 1'b0, 1'b1, 3, 0, 8'hFF);

    // ---------------------------------------------------------- video interrupt
    pcc(11, 16'(212)); pcc(12, 16'(212 + 1024));
    pcc(13, 16'(34 + 864)); pcc(14, 16'(34 + 864));   // one line, as the PROM sets it
    vints = 0;
    pcc(0, 16'h0400);                              // ENRG2
    repeat (3 * 1600000) begin
      @(posedge clk);
      vint_clr <= csr[4];
    end
    vint_clr <= 1'b0;
    if (vints < 2 || vints > 4) begin errors++; $display("FAIL video interrupts in 3 frames: %0d", vints); end
    pcc(0, 16'h0000);
    @(posedge clk); vint_clr <= 1'b1; @(posedge clk); vint_clr <= 1'b0;
    repeat (1700000) @(posedge clk);
    check("VINT with region 2 off", {31'd0, csr[4]}, 32'd0);

    // ---------------------------------------------------------- test flip-flop
    pcc(0, 16'h8000);
    repeat (40) @(posedge clk);
    check("CRSRTST with TEST", {31'd0, csr[5]}, 32'd0);
    pcc(0, 16'h0000);
    repeat (2000000) @(posedge clk);
    check("CRSRTST with nothing on", {31'd0, csr[5]}, 32'd0);
    pcc(0, 16'h0008);                              // FOPB
    repeat (40) @(posedge clk);
    check("CRSRTST with plane B forced", {31'd0, csr[5]}, 32'd1);

    // ---------------------------------------------------------- comparators
    pcc(3, 16'(212 + 1020)); pcc(4, 16'(212 + 1024));
    pcc(5, 16'(34)); pcc(6, 16'(35));
    vdac_map(1'b1, 8'd12, 24'hC86432);
    pcc(0, 16'h010A);                              // ENRG1, FOPA, FOPB
    repeat (1700000) @(posedge clk);
    check("comparators, overlay 12 c86432", {29'd0, csr[2:0]}, 32'd3);
    vdac_map(1'b1, 8'd12, 24'h0A64C8);
    repeat (1700000) @(posedge clk);
    check("comparators, overlay 12 0a64c8", {29'd0, csr[2:0]}, 32'd4);
    check("MONO with colour", {31'd0, csr[3]}, 32'd0);
    pcc(0, 16'h0000);

    // ---------------------------------------------------------- mono
    fb = 2'd1;
    clr = 1'b1; repeat (4) @(posedge clk); clr = 1'b0;
    for (int i = 0; i < (1 << 18); i++) vref[i] = 8'd0;
    for (int n = 0; n < ops; n++) begin
      logic [17:0] o = 18'($urandom) & 18'h3FFFC;
      logic [23:0] a = {VR[23:20], 2'($urandom), o};
      if ($urandom_range(1)) begin
        logic [31:0] d = $urandom;
        wr(a, d);
        for (int j = 0; j < 4; j++) vref[o + 18'(j)] = d[8 * j +: 8];
      end else begin
        rd(a, q);
        check($sformatf("mono VRAM read %h", o), q, {vref[o + 3], vref[o + 2], vref[o + 1], vref[o]});
      end
    end
    for (int y = 0; y < 864; y += 3)
      for (int x = 0; x < 2048; x += 32) begin
        logic [31:0] d = {$urandom};
        wr(VR + 24'(y * 256 + x / 8), d);
        for (int j = 0; j < 4; j++) vref[y * 256 + x / 8 + j] = d[8 * j +: 8];
      end
    grab;
    check_frame("mono", 1'b1, 1'b0, 0, 0, 8'hFF);
    for (int y = 0; y < 864; y += 97)
      for (int x = 0; x < 2048; x += 32) begin
        rd(VR + 24'(y * 256 + x / 8), q);
        check("mono VRAM after the picture", q, {vref[y * 256 + x / 8 + 3], vref[y * 256 + x / 8 + 2],
                                                 vref[y * 256 + x / 8 + 1], vref[y * 256 + x / 8]});
      end
    check("MONO with mono", {31'd0, csr[3]}, 32'd1);

    // ---------------------------------------------------------- none
    fb = 2'd0;
    wr(VR + 24'h100, 32'h12345678);
    rd(VR + 24'h100, q); check("no frame buffer: VRAM", q, 32'd0);
    check("no frame buffer: sense", {26'd0, csr[3:0]}, 32'h9);
    wr(VD + 24'h8, 32'h5A, 4'h1);                 // the VDAC is still there
    rd(VD + 24'h8, q);
    check("no frame buffer: VDAC", {24'd0, q[7:0]}, 32'h5A);

    if (errors == 0) $display("PASS kn01 frame buffer (VDAC, colour VRAM and plane mask, picture, sprite, VINT, CRSRTST, comparators, mono, none)");
    else             $display("FAIL kn01 frame buffer: %0d errors", errors);
    $finish;
  end

  initial begin
    #2s $display("FAIL bench timeout");
    $finish;
  end
endmodule
`default_nettype wire
