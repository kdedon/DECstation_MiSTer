// SFB ASIC of the PMAGB-BA (HX): registers, drawing engine, option ROM and
// VRAM access, TCCLK/VIDCLK counters and the retrace interrupt.
//
// Semantics follow WRL 93/1, the DEC 3000 SPM chapter 6 (the same ASIC as
// the CXTurbo) and GXemul's dev_sfb.c, which runs the HX ROM and Ultrix:
//   simple       bytes as written (byte enables), through ROP and plane mask
//   stipple      32 pixels from the addressed word: 1 = foreground, 0 =
//                background (opaque, only where the pixel mask is set) or
//                unchanged (transparent)
//   line         up to 16 pixels of a Bresenham line; data bit i is pixel i;
//                BRES3[3:0] = count (0 = 16), [31:14] the error (bit 15 is
//                the unit); a VRAM write takes address bits 1:0 from data
//                bits 17:16; afterwards BRES3 = error << 14
//   copy         writes alternate source (32 pixels into the copy buffer)
//                and destination (buffer pixels where the data bit is set),
//                shifted by PIXELSHIFT (-8..7) through an 8-pixel residue
// The pixel mask resets to all ones after every VRAM operation. START
// draws at the address register, BCONT where the last operation ended.
//
// One slot access at a time: while ld is high the access on we, addr, be
// and wdata is taken and decoded on each clock, the last one counting; sel
// follows a clock or more after ld falls and is held until done; ld stays
// low until after done. Writes are posted: done comes at once and the
// operation runs afterwards; the next access waits.
// VRAM is 4 MB of 64-bit words on the memory client port (word 0 is pixels
// 0-7, pixel 0 in bits 7:0); the option ROM is 128 KB at word ROM_WBASE and
// appears one byte per slot word, in all four byte lanes.
// cx (quasi-static, changed in reset) makes it the CX's VRAM port: the
// registers reset to simple mode, copy and all planes, which the CX never
// writes; ROM reads come from the bank 128 KB above the HX's.
//
// An operation works on a batch of 8-pixel words (up to 5 for a stipple, 4
// for a copy, 1 per line pixel or simple write): when the raster op uses
// the destination or the plane mask is not all ones, the words from the
// first to the last one touched are read in one burst; each word is then
// computed, and the touched words are written in bursts of consecutive
// words with one byte enable per pixel. A copy source is read in one
// burst, and the next 32 pixels in the copy's direction are read ahead;
// the read-ahead is dropped when a later write touches its words, and used
// when the next source write names them.
//
// Authentic speed (authentic = 1) paces the engine to the real card's VRAM
// timing (WRL 93/1 section 3), counted in SFB clocks, which are TURBOchannel
// clocks (pace_tick: the TURBOchannel clock, or twice it for the 5000/200's
// 25 MHz SFB; TCCLK always counts tc_tick): a 64-bit VRAM access takes 2 clocks within a 4096-byte
// page and 4 more on a new page; a read-modify-write (raster op using the
// destination) takes 3 more. Each word an operation touches is charged
// when its batch starts, an unpainted line pixel 1 clock, a CPU read of
// VRAM one access. The next slot access, and a read's done, wait until the
// charged time has passed. Pacing only adds wait time; results do not change.
`default_nettype none

module hx_sfb #(
  parameter logic [19:0] ROM_WBASE = 20'h80000
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        authentic,    // pace to the real card's VRAM timing
  input  logic        cx,           // CX mode: copy, all planes; the CX ROM bank
  input  logic        clr,          // card reset: registers and interrupt; drops the read-ahead
  output logic        idle,         // no operation running and no memory command or beat to come

  input  logic        ld,           // take the access on we, addr, be, wdata
  input  logic        sel,          // held until done
  input  logic        we,
  input  logic [23:2] addr,         // slot offset: ROM, registers or VRAM
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  output logic        done,         // one clock, with rdata
  output logic [31:0] rdata,

  output logic        mc_req,       // held until mc_ack
  output logic        mc_we,
  output logic [19:0] mc_addr,
  output logic [2:0]  mc_burst,
  input  logic [2:0]  mc_beat,      // write beat to present
  output logic [63:0] mc_wdata,
  output logic [7:0]  mc_be,
  input  logic        mc_ack,       // command fully issued
  input  logic        mc_rvalid,
  input  logic [63:0] mc_rdata,

  input  logic        tc_tick,      // TURBOchannel clock (TCCLK)
  input  logic        pace_tick,    // SFB clock for the pacing
  input  logic        vid_tick,     // video clock (dot clock / 4)
  input  logic        vblank,       // one clock at the start of vertical blanking

  output logic [27:0] hsetup,
  output logic [27:0] vsetup,
  output logic [8:0]  vbase,
  output logic        vvalid,
  output logic        irq
);

  // Register numbers (offset / 4).
  localparam logic [4:0] R_FG = 5'd8,  R_BG = 5'd9,  R_PM = 5'd10, R_PXM = 5'd11;
  localparam logic [4:0] R_MODE = 5'd12, R_ROP = 5'd13, R_SHIFT = 5'd14, R_ADDR = 5'd15;
  localparam logic [4:0] R_BRES1 = 5'd16, R_BRES2 = 5'd17, R_BRES3 = 5'd18, R_BCONT = 5'd19;
  localparam logic [4:0] R_DEEP = 5'd20, R_START = 5'd21, R_CLEAR = 5'd22, R_RSVD = 5'd23;
  localparam logic [4:0] R_REFRESH = 5'd24, R_HSETUP = 5'd25, R_VSETUP = 5'd26, R_VBASE = 5'd27;
  localparam logic [4:0] R_VALID = 5'd28, R_INTEN = 5'd29, R_TCCLK = 5'd30, R_VIDCLK = 5'd31;

  localparam logic [2:0] M_OSTIP = 3'd1, M_TSTIP = 3'd5, M_OLINE = 3'd2, M_TLINE = 3'd6, M_COPY = 3'd7;

  typedef enum logic [2:0] { J_SIMPLE, J_STIP, J_LINE, J_CSRC, J_CDST } job_e;
  typedef enum logic [3:0] {
    S_IDLE, S_RD, S_RDW, S_PREP, S_BRD, S_CMP, S_BWR, S_CSW, S_PFW, S_PF
  } st_e;

  // VRAM offset of a slot address (WRL 93/1 figure 2, DEC 3000 table 14):
  // 0x200000 is the first 2 MB, 0x400000-0x7FFFFF and 0x800000-0xBFFFFF
  // the 4 MB (the second 2 MB off screen), 0xC00000 up aliases.
  function automatic logic [21:0] vofs(input logic [23:0] a);
    vofs = (a[23:22] != 2'd0) ? a[21:0] : {1'b0, a[20:0]};
  endfunction

  function automatic logic [63:0] rop64(input logic [3:0] op, input logic [63:0] s,
                                        input logic [63:0] d);
    rop64 = ({64{op[0]}} & s & d) | ({64{op[1]}} & s & ~d) |
            ({64{op[2]}} & ~s & d) | ({64{op[3]}} & ~s & ~d);
  endfunction

  // Justification: (reg-a) the ASIC's registers.
  logic [3:0][63:0] cbuf;           // copy buffer, word j = pixels 8j..8j+7
  logic [31:0] fg, bg, pm, pxm, areg, bres1, bres2, bres3;
  logic [31:0] r_bcont, r_start, r_clear, r_rsvd, r_valid;
  logic [2:0]  mode;
  logic [3:0]  rop, pshift, deep;
  logic [9:0]  refresh, vidclk;
  logic [7:0]  tcclk;
  logic        inten;
  logic [63:0] residue;
  logic        copy_dst;            // the next copy-mode write is a destination
  logic [21:0] next_ofs;            // where BCONT continues

  // Justification: (reg-a) the access being served and the running operation.
  st_e         st;
  job_e        jt;
  logic        j1;                  // a line pixel or simple word: one word, computed in S_PREP
  logic [18:0] jq;                  // first word
  logic [2:0]  jn;                  // step within a stipple or copy
  logic [39:0] jmask, jcol;         // stipple: pixel mask and colour bits
  logic [63:0] jdata;               // simple: data
  logic [7:0]  jbe;                 // simple: byte enables
  logic [31:0] jcmask;              // copy destination: data word, bytes in address order
  logic [63:0] jres;                // copy destination: residue before it
  logic [21:0] lofs;                // line: next pixel
  logic signed [17:0] le;           // line: error
  logic [15:0] lpat;
  logic [4:0]  lleft;
  logic        lopq;
  logic        rd_got;              // read beat in, waiting for the pacing

  // Justification: (reg-a) pacing: SFB clocks still owed (at most 16 line
  // pixels of 9 clocks), the open VRAM page and whether one is open, and
  // the number of words a copy source names.
  logic [7:0]  pace;
  logic [5:0]  pend;                // charged last clock, added to pace now
  logic        pz;                  // pace and pend are both zero
  logic [9:0]  pg;
  logic        pg_v;
  logic [2:0]  jsn;

  // Justification: (reg-a) the batch: first word, touched words, the range
  // read, read and write progress, destination words read and words to write.
  logic [18:0] bq;
  logic [4:0]  bact;
  logic [2:0]  blast;
  logic [2:0]  ra_i, rb, wr_s;
  logic [3:0]  room;                // words from bq to the end of VRAM, at most 15
  logic        bsrc;                // batch is a copy source (beats to cbuf)
  logic [4:0][63:0] dbuf, wbuf;
  logic [3:0][63:0] csrc;           // copy destination: shifted source words
  logic [4:0][7:0]  wbe;

  // Justification: (reg-a) copy source read-ahead: words, first word,
  // valid, beats still to come.
  logic [3:0][63:0] pbuf;
  logic [18:0] pf_a;
  logic        pf_v;
  logic        pf_copy;             // the read-ahead goes into the copy buffer now
  logic [2:0]  pf_left;

  // TCCLK count: 256 TURBOchannel clocks, counting video clocks meanwhile.
  logic [7:0]  tc_cnt;
  logic        armed, counting;

  // Justification: (reg-b) the access, decoded when it is taken: register
  // number (one-hot for writes), target, VRAM offset (and the sums a copy
  // or stipple takes from it) and the word to read.
  logic        a_we, a_reg, a_rom, a_vram, a_go, a_start;
  logic [31:0] a_wr;                // register write, by number
  logic [31:0] a_wd;
  logic [3:0]  a_be;
  logic [21:0] a_ofs;
  logic        a_hi;                // a VRAM read of the word's high half
  logic [18:0] a_m3;                // word - 3
  logic [16:0] a_np, a_nm;          // 32-pixel span + 1, - 1
  logic [19:0] a_rdw;
  wire [4:0]  a_rn = a_ofs[6:2];
  // One mask bit per byte, so a merged byte becomes a clock enable and needs
  // no logic of its own.
  wire [31:0] a_m  = {{8{a_be[3]}}, {8{a_be[2]}}, {8{a_be[1]}}, {8{a_be[0]}}};
  wire        c_reg = addr[23:20] == 4'h1 && addr[19:18] == 2'd0;
  wire        c_rom = addr[23:20] == 4'h0;
  wire [21:0] c_ofs = vofs({addr, 2'b00});
  always_ff @(posedge clk) begin
    if (ld) begin
      a_we    <= we;
      a_reg   <= c_reg;
      a_rom   <= c_rom;
      a_vram  <= !c_reg && !c_rom;
      a_wr    <= we && c_reg ? 32'd1 << addr[6:2] : 32'd0;
      a_go    <= we && ((!c_reg && !c_rom) || (c_reg && (addr[6:2] == R_START || addr[6:2] == R_BCONT)));
      a_start <= addr[6:2] == R_START;
      a_wd    <= wdata;
      a_be    <= be;
      a_ofs   <= c_ofs;
      a_hi    <= !c_rom && c_ofs[2];
      a_m3    <= c_ofs[21:3] - 19'd3;
      a_np    <= c_ofs[21:5] + 17'd1;
      a_nm    <= c_ofs[21:5] - 17'd1;
      a_rdw   <= c_rom ? ROM_WBASE + {5'd0, cx, addr[18:5]} : {1'b0, c_ofs[21:3]};
    end
  end

  wire        pace_ok = !authentic || pz;
  // A register write lands the clock after the access (with done), and
  // values derived from the registers a clock later: the next access waits
  // two clocks after done.
  // Justification: (reg-a) done a clock ago.
  logic       done1;
  always_ff @(posedge clk) done1 <= rst_n && done;
  wire        acc    = sel && st == S_IDLE && !done && !done1 && pace_ok;
  wire        neg    = pshift[3];

  // Justification: (reg-b) values derived from registers that change only
  // with an access (or, for next_ofs, at the end of an operation), a clock
  // late: they are current when the next access or the engine reads them.
  // The one exception, next_ofs at the end of a line, is read only by a
  // stipple or copy, which needs a mode write first. Raster op and plane
  // mask decoded, the shift's sign for the address sums, the continuation
  // sums of ADDR and of next_ofs.
  logic        rop_rmw, rmw, cneg;
  logic [21:0] ar_ofs;
  logic [18:0] ar_m3, nx_m3;
  logic [16:0] ar_np, ar_nm, nx_np, nx_nm;
  wire [21:0] ar_v = vofs(areg[23:0]);
  always_ff @(posedge clk) begin
    rop_rmw <= !(rop == 4'h0 || rop == 4'h3 || rop == 4'hC || rop == 4'hF);
    rmw     <= !(rop == 4'h0 || rop == 4'h3 || rop == 4'hC || rop == 4'hF) || pm != 32'hFFFF_FFFF;
    cneg    <= pshift[3];
    ar_ofs  <= ar_v;
    ar_m3   <= ar_v[21:3] - 19'd3;
    ar_np   <= ar_v[21:5] + 17'd1;
    ar_nm   <= ar_v[21:5] - 17'd1;
    nx_m3   <= next_ofs[21:3] - 19'd3;
    nx_np   <= next_ofs[21:5] + 17'd1;
    nx_nm   <= next_ofs[21:5] - 17'd1;
  end

  // A register's value after a CPU write with these byte enables (each
  // register merges with its own value: no read mux on the write path).
  logic [31:0] reg_rd;
  function automatic logic [31:0] mrg(input logic [31:0] old, input logic [31:0] d,
                                      input logic [31:0] m);
    mrg = (old & ~m) | (d & m);
  endfunction

  // A VRAM operation starts on a VRAM write, START or BCONT.
  wire        go      = acc && a_go;
  wire [31:0] gdata   = a_vram ? a_wd : mrg(a_start ? r_start : r_bcont, a_wd, a_m);
  wire [21:0] gofs0   = a_vram ? a_ofs : a_start ? ar_ofs : next_ofs;
  wire        gline   = mode == M_OLINE || mode == M_TLINE;
  wire [21:0] gofs    = (a_vram && gline) ? {a_ofs[21:2], a_wd[17:16]} : gofs0;
  // copy: first word, and the continuation 32 pixels on
  wire [18:0] cofs_m3 = a_vram ? a_m3 : a_start ? ar_m3 : nx_m3;
  wire [18:0] cofs    = cneg ? cofs_m3 : gofs[21:3];
  wire [16:0] cnext_m = a_vram ? a_nm : a_start ? ar_nm : nx_nm;
  wire [16:0] cnext_p = a_vram ? a_np : a_start ? ar_np : nx_np;

  // Copy destination: the buffer in address order with the residue at its
  // left (positive shift) or right end, and the shift as an offset 1..8.
  logic [3:0][63:0] buf_a;          // buffer in address order
  logic [319:0]     pvec;
  // Justification: (reg-b) the shift as an offset, kept with PIXELSHIFT.
  logic [3:0]       koff;
  function automatic logic [3:0] koff_of(input logic [3:0] sh);
    koff_of = sh[3] ? 4'd0 - sh : 4'd8 - sh;
  endfunction
  always_comb begin
    for (int j = 0; j < 4; j++) buf_a[j] = neg ? cbuf[3 - j] : cbuf[j];
    pvec = neg ? {jres, buf_a[3], buf_a[2], buf_a[1], buf_a[0]}
               : {buf_a[3], buf_a[2], buf_a[1], buf_a[0], jres};
  end

  // One word of the operation (jn), and the batch's touched words.
  logic [63:0] nsrc;
  logic [7:0]  nmask;
  logic        nact, nlast;
  logic [31:0] lcol;
  logic [4:0][7:0] amask;           // byte enables of the batch's words
  always_comb begin
    nsrc = jdata;
    nmask = 8'h00;
    nact = 1'b0;
    nlast = 1'b0;
    lcol = lpat[0] ? fg : bg;
    amask = '0;
    unique case (jt)
      J_SIMPLE: begin
        nmask = jbe; nact = 1'b1; nlast = 1'b1;
        amask[0] = jbe;
      end
      J_STIP: begin
        nmask = jmask[8 * jn +: 8];
        for (int k = 0; k < 8; k++)
          nsrc[8 * k +: 8] = jcol[8 * jn + k] ? fg[8 * (k % 4) +: 8] : bg[8 * (k % 4) +: 8];
        nact = nmask != 8'h00;
        amask = jmask;
      end
      J_LINE: begin
        nmask = 8'h01 << lofs[2:0];
        nsrc = {lcol, lcol};
        nact = lpat[0] || lopq;
        nlast = lleft == 5'd1;
        amask[0] = nact ? nmask : 8'h00;
      end
      J_CDST: begin
        nmask = jcmask[8 * jn[1:0] +: 8];
        nsrc = csrc[jn[1:0]];
        nact = nmask != 8'h00;
        for (int k = 0; k < 4; k++) amask[k] = jcmask[8 * k +: 8];
      end
      default: ;
    endcase
  end

  // Touched words of the batch about to start, first and last of them.
  logic [4:0] act_c;
  logic [2:0] first_c, last_c;
  always_comb begin
    for (int k = 0; k < 5; k++) act_c[k] = amask[k] != 8'h00;
    first_c = 3'd0;
    last_c = 3'd0;
    for (int k = 4; k >= 0; k--) if (act_c[k]) first_c = 3'(k);
    for (int k = 0; k < 5; k++) if (act_c[k]) last_c = 3'(k);
  end

  // Words of a burst of n from word bq + k before the end of VRAM (bursts
  // never wrap; an address past the end wraps to the start, which has
  // room). rm: words from bq to the end, at most 15.
  function automatic logic [2:0] cap(input logic [2:0] k, input logic [2:0] n,
                                     input logic [3:0] rm);
    cap = (4'(k) < rm && rm - 4'(k) < 4'(n)) ? 3'(rm - 4'(k)) : n;
  endfunction

  function automatic logic [3:0] room_of(input logic [18:0] w);
    room_of = (&w[18:4] && w[3:0] != 4'd0) ? 4'd0 - w[3:0] : 4'd15;
  endfunction

  // Next read burst of the batch: words ra_i..blast.
  wire [18:0] rd_w   = bq + 19'(ra_i);
  wire [2:0]  rd_n   = cap(ra_i, blast - ra_i + 3'd1, room);

  // A write burst plan: from word w on, the first touched word (s), the
  // touched words after it (n, capped at the end of VRAM), whether there is
  // one (any) and whether it is the batch's last (last). With any clear the
  // rest means nothing.
  typedef struct packed {
    logic [2:0] s;
    logic [2:0] n;
    logic [2:0] nx;                 // where the next plan starts: s + n
    logic       any;
    logic       last;
  } wplan_t;

  // The first run of touched words: its first word, its length, the word
  // after it, and whether more follow.
  function automatic logic [9:0] run_of(input logic [4:0] av);
    unique case (av)
      5'b00001: run_of = {3'd0, 3'd1, 3'd1, 1'b0};
      5'b00010: run_of = {3'd1, 3'd1, 3'd2, 1'b0};
      5'b00011: run_of = {3'd0, 3'd2, 3'd2, 1'b0};
      5'b00100: run_of = {3'd2, 3'd1, 3'd3, 1'b0};
      5'b00101: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b00110: run_of = {3'd1, 3'd2, 3'd3, 1'b0};
      5'b00111: run_of = {3'd0, 3'd3, 3'd3, 1'b0};
      5'b01000: run_of = {3'd3, 3'd1, 3'd4, 1'b0};
      5'b01001: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b01010: run_of = {3'd1, 3'd1, 3'd2, 1'b1};
      5'b01011: run_of = {3'd0, 3'd2, 3'd2, 1'b1};
      5'b01100: run_of = {3'd2, 3'd2, 3'd4, 1'b0};
      5'b01101: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b01110: run_of = {3'd1, 3'd3, 3'd4, 1'b0};
      5'b01111: run_of = {3'd0, 3'd4, 3'd4, 1'b0};
      5'b10000: run_of = {3'd4, 3'd1, 3'd5, 1'b0};
      5'b10001: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b10010: run_of = {3'd1, 3'd1, 3'd2, 1'b1};
      5'b10011: run_of = {3'd0, 3'd2, 3'd2, 1'b1};
      5'b10100: run_of = {3'd2, 3'd1, 3'd3, 1'b1};
      5'b10101: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b10110: run_of = {3'd1, 3'd2, 3'd3, 1'b1};
      5'b10111: run_of = {3'd0, 3'd3, 3'd3, 1'b1};
      5'b11000: run_of = {3'd3, 3'd2, 3'd5, 1'b0};
      5'b11001: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b11010: run_of = {3'd1, 3'd1, 3'd2, 1'b1};
      5'b11011: run_of = {3'd0, 3'd2, 3'd2, 1'b1};
      5'b11100: run_of = {3'd2, 3'd3, 3'd5, 1'b0};
      5'b11101: run_of = {3'd0, 3'd1, 3'd1, 1'b1};
      5'b11110: run_of = {3'd1, 3'd4, 3'd5, 1'b0};
      5'b11111: run_of = {3'd0, 3'd5, 3'd5, 1'b0};
      default:  run_of = 10'd0;
    endcase
  endfunction

  function automatic wplan_t plan(input logic [2:0] w, input logic [4:0] act,
                                  input logic [3:0] rm);
    logic [4:0] av;
    logic [2:0] st0, n0, e;
    logic       more, cut;
    for (int k = 0; k < 5; k++) av[k] = act[k] && 3'(k) >= w;
    {st0, n0, e, more} = run_of(av);
    // the end of VRAM inside the run
    cut = 4'(st0) < rm && 4'(e) > rm;
    plan = '{s: st0, n: cut ? 3'(rm - 4'(st0)) : n0, nx: cut ? rm[2:0] : e, any: av != 5'd0,
             last: !cut && !more};
  endfunction

  // Justification: (reg-b) the next write burst, planned when the batch's
  // words or the write position change, and its first word.
  wplan_t      wp;
  logic [4:0][18:0] bqk;            // bq + k
  logic [18:0] wr_w;
  // A write over read-ahead words drops them.
  wire [18:0] pf_d0  = wr_w - pf_a;
  wire [18:0] pf_d1  = pf_a - wr_w;
  wire        pf_hit_w = pf_d0 < 19'd4 || pf_d1 < 19'(wp.n);

  // Read-ahead: the next source span in the copy's direction, if it stays
  // inside VRAM.
  // Justification: (reg-b) from jq and the shift, which hold during the
  // copy source operation; S_PF comes clocks after they are set.
  logic [18:0] pf_next;
  logic        pf_ok;
  always_ff @(posedge clk) begin
    pf_next <= cneg ? jq - 19'd4 : jq + 19'd4;
    pf_ok   <= cneg ? jq >= 19'd4 : jq <= 19'h7FFF8;
  end
  wire        pf_use  = pf_v && pf_a == jq;

  // Read beats: the read-ahead's first (it was issued before any other).
  wire        pf_beat = mc_rvalid && pf_left != 3'd0;
  wire        my_beat = mc_rvalid && pf_left == 3'd0;
  wire        b_beat  = my_beat && (st == S_BRD || st == S_CMP || st == S_CSW);
  wire [1:0]  cbi     = neg ? ~rb[1:0] : rb[1:0];   // copy buffer word of a source beat

  // Bresenham step.
  wire signed [17:0] e1x2 = {1'b0, bres1[15:0], 1'b0};
  wire signed [17:0] e2x2 = {1'b0, bres2[15:0], 1'b0};
  wire        lneg  = le[17];
  wire signed [17:0] le_n = lneg ? le + e1x2 : le - e2x2;
  wire [21:0] lstep = lneg ? {{6{bres1[31]}}, bres1[31:16]} : {{6{bres2[31]}}, bres2[31:16]};

  wire [63:0] pm64  = {pm, pm};
  wire [63:0] dcur  = dbuf[jn];
  // The word to write. Without rmw the raster op ignores dcur and pm is all
  // ones, so a dbuf word that was not read makes no difference.
  wire [63:0] wmix  = (rop64(rop, nsrc, dcur) & pm64) | (dcur & ~pm64);
  wire        mc_free = !mc_req || mc_ack;
  // The engine has a command for the port. It goes out when mc_free, and
  // until then mc_req is up anyway, so mc_ack stays out of this.
  wire        mc_new = st == S_RD || (st == S_BRD && ra_i <= blast) || (st == S_BWR && wp.any) ||
                       (st == S_PF && pf_ok);
  // the plan after this write burst
  // Justification: (reg-b) the plans from words 1 to 4 on, a clock behind
  // bact and room: S_PREP sets those, and a batch of more than one burst
  // has been through S_CMP by S_BWR.
  wplan_t     wp_k [1:4];
  always_ff @(posedge clk)
    for (int k = 1; k < 5; k++) wp_k[k] <= plan(3'(k), bact, room);
  wplan_t     wp_bwr;
  always_comb begin
    wp_bwr = '0;
    for (int k = 1; k < 5; k++) if (wp.nx == 3'(k)) wp_bwr = wp_k[k];
  end
  wire [2:0]  wbi   = wr_s + mc_beat;
  // A burst's first word is copied at issue, so a one-word batch can
  // compute the next word while the port has yet to take this one.
  logic [63:0] wq;
  logic [7:0]  wqbe;
  assign mc_wdata = mc_beat == 3'd0 ? wq : wbuf[wbi];
  assign mc_be    = mc_beat == 3'd0 ? wqbe : wbe[wbi];

  // The batch is done when its last write burst goes to the port (or
  // there was nothing to write; the next batch's words wait for mc_free).
  wire        bdone = st == S_BWR && mc_free && (!wp.any || wp.last);
  // a line pixel that paints nothing touches no word
  wire        lskip = st == S_PREP && !(lpat[0] || lopq);
  wire        lstep_en = jt == J_LINE && (bdone || lskip);

  // The batch about to start: first word and room to the end of VRAM.
  wire [18:0] bq_n = jt == J_LINE ? lofs[21:3] : jq;
  wire [3:0]  room_n = room_of(bq_n);
  // Justification: (reg-b) the batch's first touched word.
  logic [2:0] bfirst;
  wplan_t     wp_b;
  assign wp_b = plan(3'd0, bact, room);

  // The operation's parameters follow the access while the engine is
  // idle; the clock that takes the access (go) leaves them set.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      jt <= J_SIMPLE;
    end else if (st == S_IDLE) begin
      j1 <= !(mode == M_OSTIP || mode == M_TSTIP || mode == M_COPY);
      if (mode == M_OSTIP || mode == M_TSTIP) begin
        jt <= J_STIP;
        jq <= gofs[21:3];
        jmask <= {8'd0, mode == M_OSTIP ? pxm : gdata} << (gofs[2] ? 6'd4 : 6'd0);
        jcol <= {8'd0, gdata} << (gofs[2] ? 6'd4 : 6'd0);
      end else if (gline) begin
        jt <= J_LINE;
      end else if (mode == M_COPY) begin
        jt <= copy_dst ? J_CDST : J_CSRC;
        jq <= cofs;
        jsn <= 3'(gdata[7:0] != 8'd0) + 3'(gdata[15:8] != 8'd0) +
               3'(gdata[23:16] != 8'd0) + 3'(gdata[31:24] != 8'd0);
        jcmask <= cneg ? {gdata[7:0], gdata[15:8], gdata[23:16], gdata[31:24]} : gdata;
        jres <= residue;
      end else begin
        jt <= J_SIMPLE;
        jq <= gofs[21:3];
        jbe <= gofs[2] ? {a_be, 4'h0} : {4'h0, a_be};
        jdata <= {gdata, gdata};
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st <= S_IDLE;
      done <= 1'b0;
      mc_req <= 1'b0;
      pf_v <= 1'b0;
      pf_copy <= 1'b0;
      pf_left <= '0;
      rd_got <= 1'b0;
    end else begin
      done <= 1'b0;
      mc_req <= mc_new || (mc_req && !mc_ack);
      if (pf_beat) pf_left <= pf_left - 3'd1;
      if (b_beat) rb <= rb + 3'd1;
      if (st == S_BRD || st == S_CMP) begin
        wp <= wp_b;
        for (int k = 0; k < 5; k++) bqk[k] <= bq + 19'(k);
        wr_w <= bq + 19'(bfirst);
      end
      unique case (st)
        S_IDLE: if (acc) begin
          if (!a_we) begin
            if (a_reg) begin
              done <= 1'b1;
            end else begin
              st <= S_RD;
            end
          end else begin
            done <= 1'b1;
            if (go) begin
              jn <= 3'd0;
              st <= S_PREP;
            end
          end
        end
        S_RD: if (mc_free) begin
          mc_we <= 1'b0; mc_burst <= 3'd1;
          mc_addr <= a_rdw;
          st <= S_RDW;
        end
        S_RDW: if (my_beat || rd_got) begin
          rd_got <= !pace_ok;
          if (pace_ok) begin
            done <= 1'b1;
            st <= S_IDLE;
          end
        end
        S_PREP: begin
          bsrc <= jt == J_CSRC;
          room <= room_n;
          for (int k = 0; k < 4; k++) csrc[k] <= pvec[64 * k + 8 * koff +: 64];
          if (jt == J_CSRC) begin
            bq <= jq; blast <= 3'd3; ra_i <= 3'd0; rb <= 3'd0;
            st <= pf_use ? S_PFW : S_BRD;
          end else begin
            bq <= bq_n;
            bact <= act_c; blast <= last_c;
            ra_i <= first_c; rb <= first_c; jn <= first_c; bfirst <= first_c;
            // A line pixel or simple word is computed here, used when it
            // goes straight to S_BWR; otherwise S_CMP rewrites word 0 if the
            // batch touches it, and a burst's later beats never read it.
            if (j1) begin
              wbuf[0] <= wmix;
              wbe[0] <= nmask;
            end
            // A batch that goes straight to S_BWR is one line pixel or
            // simple word: word 0, one word, the last. Others reach S_BWR
            // through S_BRD or S_CMP, which plan from the batch's words.
            wp <= '{s: 3'd0, n: 3'd1, nx: 3'd1, any: 1'b1, last: 1'b1};
            wr_w <= bq_n;
            if (act_c == 5'd0) begin
              st <= jt == J_LINE && !nlast ? S_PREP : S_IDLE;
            end else if (rmw) begin
              st <= S_BRD;
            end else if (j1) begin
              // one word, no read: computed above
              st <= S_BWR;
            end else begin
              st <= S_CMP;
            end
          end
        end
        S_BRD: if (mc_free) begin
          if (ra_i > blast) begin
            st <= bsrc ? S_CSW : S_CMP;
          end else begin
            mc_we <= 1'b0; mc_addr <= {1'b0, rd_w}; mc_burst <= rd_n;
            ra_i <= ra_i + rd_n;
          end
        end
        S_CMP: if (mc_free && (!rmw || rb > jn)) begin
          wbuf[jn] <= wmix;
          wbe[jn] <= nmask;
          jn <= jn + 3'd1;
          if (jn == blast) st <= S_BWR;
        end
        S_BWR: if (mc_free) begin
          if (bdone) st <= jt == J_LINE && !nlast ? S_PREP : S_IDLE;
          if (wp.any) begin
            mc_we <= 1'b1; mc_addr <= {1'b0, wr_w}; mc_burst <= wp.n;
            wr_s <= wp.s;
            wq <= wbuf[wp.s];
            wqbe <= wbe[wp.s];
            wp <= wp_bwr;
            wr_w <= bqk[wp_bwr.s];
            if (pf_hit_w) pf_v <= 1'b0;
          end
        end
        S_CSW: if (rb == 3'd4 && !mc_req) st <= S_PF;
        S_PFW: if (pf_left == 3'd0) begin
          pf_copy <= 1'b1;
          st <= S_PF;
        end
        S_PF: if (mc_free) begin
          pf_copy <= 1'b0;
          pf_v <= pf_ok;
          if (pf_ok) begin
            mc_we <= 1'b0; mc_addr <= {1'b0, pf_next}; mc_burst <= 3'd4;
            pf_a <= pf_next;
            pf_left <= 3'd4;
          end
          st <= S_IDLE;
        end
        default: st <= S_IDLE;
      endcase
      if (clr) pf_v <= 1'b0;
    end
  end

  assign idle = st == S_IDLE && !mc_req && pf_left == 3'd0;

  // Pacing. A batch starts on each S_PREP clock (one per line pixel); a CPU
  // read of VRAM on its accepted clock. Cost in SFB clocks: per word 2, or
  // 5 with a destination raster op (copy source words are reads, 2); 4 for
  // a page other than the open one, 4 more if the batch crosses a page.
  // The cost is charged into pend and added to pace on the next clock;
  // pace + pend is the time owed, so an SFB clock counts down whenever
  // either is nonzero, and pz (both zero) is the time owed being zero.
  // The first and last words' pages are the base word's page, or the next
  // one when the offset carries out of the page. The open page is set a
  // clock after the batch is charged: the next charge comes two clocks
  // after it at the earliest.
  logic [2:0]  pc_n;
  logic [18:0] pc_base;
  logic [2:0]  pc_kf, pc_kl;         // offsets of the first and last word
  logic        pc_cf, pc_cl;         // they are on the next page
  logic [9:0]  pg_m1;
  // Justification: (reg-b) the last charged batch's page and whether its
  // last word is on the next one, for the open page.
  logic        pgs_ld, pgs_cl;
  logic [9:0]  pgs_hi;
  logic [5:0]  pc_cost;
  logic        pc_on, pc_any, pc_miss1, pc_miss2;
  always_comb begin
    pc_n = 3'd0;
    for (int k = 0; k < 5; k++) pc_n = pc_n + 3'(act_c[k]);
    pc_any = act_c != 5'd0;
    pc_base = jt == J_LINE ? lofs[21:3] : jq;
    pc_kf = first_c;
    pc_kl = last_c;
    if (st == S_PREP && jt == J_CSRC) begin
      pc_n = jsn;
      pc_any = jsn != 3'd0;
      pc_base = jq;
      pc_kf = 3'd0;
      pc_kl = 3'd3;
    end
    if (st == S_IDLE) begin          // CPU read of VRAM
      pc_n = 3'd1;
      pc_any = 1'b1;
      pc_base = a_ofs[21:3];
      pc_kf = 3'd0;
      pc_kl = 3'd0;
    end
    pc_on = authentic && (st == S_PREP || (acc && !a_we && a_vram));
    pc_cf = &pc_base[8:3] && 4'(pc_base[2:0]) + 4'(pc_kf) > 4'd7;
    pc_cl = &pc_base[8:3] && 4'(pc_base[2:0]) + 4'(pc_kl) > 4'd7;
    pc_miss1 = !pg_v || (pc_cf ? pc_base[18:9] != pg_m1 : pc_base[18:9] != pg);
    pc_miss2 = pc_cl != pc_cf;
    if (!pc_any)
      pc_cost = (st == S_PREP && jt == J_LINE) ? 6'd1 : 6'd0;
    else
      pc_cost = (st == S_PREP && jt != J_CSRC && rop_rmw ? 6'(pc_n) * 6'd5 : 6'(pc_n) * 6'd2) +
                (pc_miss1 ? 6'd4 : 6'd0) + (pc_miss2 ? 6'd4 : 6'd0);
  end

  wire       pc_zero = !pc_on || (!pc_any && !(st == S_PREP && jt == J_LINE));
  wire       pace_dec = pace_tick && (pace != 8'd0 || pend != 6'd0);
  wire [7:0] pace_n = pace + 8'(pend) - 8'(pace_dec);

  always_ff @(posedge clk) begin
    if (!rst_n || !authentic) begin
      pace <= 8'd0;
      pend <= 6'd0;
      pz <= 1'b1;
      pg_v <= 1'b0;
      pg <= '0;
      pg_m1 <= 10'h3FF;
      pgs_ld <= 1'b0;
    end else begin
      pace <= pace_n;
      pend <= pc_on ? pc_cost : 6'd0;
      pz <= pace_n == 8'd0 && pc_zero;
      pgs_ld <= pc_on && pc_any;
      if (pgs_ld) begin
        pg <= pgs_cl ? pgs_hi + 10'd1 : pgs_hi;
        pg_m1 <= pgs_cl ? pgs_hi : pgs_hi - 10'd1;
        pg_v <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    pgs_cl <= pc_cl;
    pgs_hi <= pc_base[18:9];
  end

  // Read beats into the destination words and the read-ahead buffer.
  always_ff @(posedge clk) begin
    if (b_beat && !bsrc) dbuf[rb] <= mc_rdata;
    if (pf_beat) pbuf[2'(3'd4 - pf_left)] <= mc_rdata;
  end

  // Read data: a register, VRAM word or ROM byte.
  always_comb begin
    unique case (a_rn)
      5'd0, 5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7: reg_rd = cbuf[a_rn[2:1]][32 * a_rn[0] +: 32];
      R_FG: reg_rd = fg;
      R_BG: reg_rd = bg;
      R_PM: reg_rd = pm;
      R_PXM: reg_rd = pxm;
      R_MODE: reg_rd = {29'd0, mode};
      R_ROP: reg_rd = {28'd0, rop};
      R_SHIFT: reg_rd = {28'd0, pshift};
      R_ADDR: reg_rd = areg;
      R_BRES1: reg_rd = bres1;
      R_BRES2: reg_rd = bres2;
      R_BRES3: reg_rd = bres3;
      R_BCONT: reg_rd = r_bcont;
      R_DEEP: reg_rd = {28'd0, deep};
      R_START: reg_rd = r_start;
      R_CLEAR: reg_rd = r_clear;
      R_RSVD: reg_rd = r_rsvd;
      R_REFRESH: reg_rd = {22'd0, refresh};
      R_HSETUP: reg_rd = {4'd0, hsetup};
      R_VSETUP: reg_rd = {4'd0, vsetup};
      R_VBASE: reg_rd = {23'd0, vbase};
      R_VALID: reg_rd = r_valid;
      R_INTEN: reg_rd = {31'd0, inten};
      R_TCCLK: reg_rd = {24'd0, tcclk};
      R_VIDCLK: reg_rd = {22'd0, vidclk};
      default: reg_rd = 32'd0;
    endcase
  end

  // A register read follows the register while the access waits; done
  // comes the clock after it is taken, with the value it had then.
  wire [63:0] rdq = mc_rdata;
  wire [7:0]  rom_b = rdq[8 * a_rn[2:0] +: 8];
  always_ff @(posedge clk) begin
    if (st == S_IDLE && !done && a_reg)
      rdata <= reg_rd;
    if (st == S_RDW && my_beat)
      rdata <= a_rom ? {4{rom_b}} : a_hi ? rdq[63:32] : rdq[31:0];
  end

  // Registers. CPU writes take byte enables, the clock after the access
  // (the counters, the interrupt enable and VALID on it); the operation
  // updates the pixel mask, BRES3, the residue, the copy toggle and the
  // copy buffer.
  wire [31:0] wr = acc ? a_wr : 32'd0;   // register writes, by number
  // Justification: (reg-b) the register write, a clock later.
  logic [31:0] wrd;
  always_ff @(posedge clk) wrd <= rst_n ? wr : 32'd0;
  always_ff @(posedge clk) begin
    if (!rst_n || clr) begin
      cbuf <= '0;
      fg <= '0; bg <= '0; pm <= {32{cx}}; pxm <= 32'hFFFF_FFFF; areg <= '0;
      bres1 <= '0; bres2 <= '0; bres3 <= '0;
      r_bcont <= '0; r_start <= '0; r_clear <= '0; r_rsvd <= '0; r_valid <= '0;
      mode <= '0; rop <= cx ? 4'd3 : 4'd0; pshift <= '0; koff <= 4'd8; deep <= '0;
      refresh <= '0; hsetup <= '0; vsetup <= '0; vbase <= '0; inten <= 1'b0;
      residue <= '0; copy_dst <= 1'b0; next_ofs <= '0;
    end else begin
      for (int k = 0; k < 8; k++)
        if (wrd[k]) begin
          cbuf[k / 2][32 * (k % 2) +: 32] <= mrg(cbuf[k / 2][32 * (k % 2) +: 32], a_wd, a_m);
          copy_dst <= 1'b1;
        end
      if (wrd[R_FG]) fg <= mrg(fg, a_wd, a_m);
      if (wrd[R_BG]) bg <= mrg(bg, a_wd, a_m);
      if (wrd[R_PM]) pm <= mrg(pm, a_wd, a_m);
      if (wrd[R_PXM]) pxm <= mrg(pxm, a_wd, a_m);
      if (wrd[R_MODE] && a_be[0]) mode <= a_wd[2:0];
      if (wrd[R_ROP] && a_be[0]) rop <= a_wd[3:0];
      if (wrd[R_SHIFT]) begin
        pshift <= a_be[0] ? a_wd[3:0] : pshift;
        koff <= koff_of(a_be[0] ? a_wd[3:0] : pshift);
        copy_dst <= 1'b0;
      end
      if (wrd[R_ADDR]) begin
        areg <= mrg(areg, a_wd, a_m);
        next_ofs <= vofs(24'(mrg(areg, a_wd, a_m)));
      end
      if (wrd[R_BRES1]) bres1 <= mrg(bres1, a_wd, a_m);
      if (wrd[R_BRES2]) bres2 <= mrg(bres2, a_wd, a_m);
      if (wrd[R_BRES3]) bres3 <= mrg(bres3, a_wd, a_m);
      if (wrd[R_BCONT]) r_bcont <= mrg(r_bcont, a_wd, a_m);
      if (wrd[R_DEEP] && a_be[0]) deep <= a_wd[3:0];
      if (wrd[R_START]) r_start <= mrg(r_start, a_wd, a_m);
      if (wrd[R_CLEAR]) r_clear <= mrg(r_clear, a_wd, a_m);
      if (wrd[R_RSVD]) r_rsvd <= mrg(r_rsvd, a_wd, a_m);
      if (wrd[R_REFRESH]) refresh <= 10'(mrg({22'd0, refresh}, a_wd, a_m));
      if (wrd[R_HSETUP]) hsetup <= 28'(mrg({4'd0, hsetup}, a_wd, a_m));
      if (wrd[R_VSETUP]) vsetup <= 28'(mrg({4'd0, vsetup}, a_wd, a_m));
      if (wrd[R_VBASE]) vbase <= 9'(mrg({23'd0, vbase}, a_wd, a_m));
      if (wr[R_VALID]) r_valid <= mrg(r_valid, a_wd, a_m);
      if (wr[R_INTEN] && a_be[0]) inten <= a_wd[0];

      // Line setup follows the access while idle, as the job above.
      if (st == S_IDLE && gline) begin
        lofs <= gofs;
        le <= bres3[31:14];
        lpat <= gdata[15:0];
        lleft <= bres3[3:0] == 4'd0 ? 5'd16 : {1'b0, bres3[3:0]};
        lopq <= mode == M_OLINE;
      end

      // Operation start: continuation and copy toggle.
      if (go) begin
        if (mode == M_OSTIP || mode == M_TSTIP) begin
          next_ofs <= {cnext_p, gofs[4:2], 2'd0};
        end else if (mode == M_COPY) begin
          if (copy_dst)
            next_ofs <= {cneg ? cnext_m : cnext_p, gofs[4:3], 3'd0};
          copy_dst <= !copy_dst;
        end
      end
      // The pixel mask and the residue change the clock after (S_PREP, which
      // always follows go); nothing reads them in between.
      if (st == S_PREP) begin
        pxm <= 32'hFFFF_FFFF;
        if (jt == J_CDST)
          residue <= cbuf[3];     // the rightmost (shift >= 0) or leftmost buffer word
      end

      // Line: step after each pixel; BRES3 and the continuation at the end.
      if (lstep_en) begin
        lofs <= lofs + lstep;
        le <= le_n;
        lpat <= {1'b0, lpat[15:1]};
        lleft <= lleft - 5'd1;
        if (nlast) begin
          bres3 <= {le_n, 14'd0};
          next_ofs <= lofs + lstep;
        end
      end

      // Copy source: each word into the buffer (reversed for a negative shift).
      if (b_beat && bsrc)
        cbuf[cbi] <= mc_rdata;
      if (pf_copy)
        for (int k = 0; k < 4; k++) cbuf[neg ? 3 - k : k] <= pbuf[k];
    end
  end

  // TCCLK/VIDCLK: writing TCCLK restarts both counts at the next
  // TURBOchannel clock; TCCLK reads 0 until 256 TURBOchannel clocks have
  // passed, then FF; VIDCLK holds the count.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tcclk <= '0; vidclk <= '0; tc_cnt <= '0; armed <= 1'b0; counting <= 1'b0;
    end else if (wr[R_TCCLK]) begin
      tcclk <= '0; vidclk <= '0; tc_cnt <= '0; armed <= 1'b1; counting <= 1'b0;
    end else begin
      if (wr[R_VIDCLK]) vidclk <= 10'(mrg({22'd0, vidclk}, a_wd, a_m));
      if (armed && tc_tick) begin armed <= 1'b0; counting <= 1'b1; end
      if (counting) begin
        if (vid_tick) vidclk <= vidclk + 10'd1;
        if (tc_tick) begin
          tc_cnt <= tc_cnt + 8'd1;
          if (tc_cnt == 8'hFF) begin
            counting <= 1'b0;
            tcclk <= 8'hFF;
          end
        end
      end
    end
  end

  // Retrace interrupt: set at vertical blanking while the video runs and
  // the interrupt is enabled; CLEAR or disabling it drops it.
  always_ff @(posedge clk) begin
    if (!rst_n || clr) irq <= 1'b0;
    else if (wr[R_CLEAR] || (wr[R_INTEN] && !(a_be[0] ? a_wd[0] : inten))) irq <= 1'b0;
    else if (vblank && r_valid[0] && inten) irq <= 1'b1;
  end

  assign vvalid = r_valid[0];

endmodule

`default_nettype wire
