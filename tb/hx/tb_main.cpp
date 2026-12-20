// HX slot bench (top hx_slot): drives the slot port, serves the memory port
// from a DDRAM-like model with random latency and BUSY, and compares every
// read and the whole VRAM with SfbRef (derived from GXemul's dev_sfb.c),
// the Bt459 registers with Bt459Ref, and the scan-out with a rendering
// of VRAM through the reference palette and cursor.
//
//   Vhx_slot [+seed=N] [+ops=N] [+rom=pmagb-ba.bin] [+full] [+ppm=out.ppm] [+perf] [+fast] [+sfb25] [+tc25]
// +fast draws at Fast speed; the default is Authentic (paced to the real
// card at the TURBOchannel clock); +sfb25 paces at 25 MHz (pace_2x) on the
// 12.5 MHz TURBOchannel. The TURBOchannel clock (12.5 MHz, or 25 MHz in
// obj/tc25) is measured with TCCLK, which pace_2x does not change.
#include "Vhx_slot.h"
#include "verilated.h"
#include "sfb_ref.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
#include <string>
#include <vector>

static Vhx_slot *top;
static uint64_t cyc;
static std::mt19937 rng;
static int fails;
static SfbRef ref;
static Bt459Ref bref;
static double tc_mhz = 12.5;        // measured in t_clocks

static unsigned rnd(unsigned n) { return n ? rng() % n : 0; }

// ---------------------------------------------------------------- memory
// DDRAM port model (HPS f2sdram behind the framework's sysmem, 64-bit):
// BUSY is waitrequest (a command or write beat is taken on a clock with
// RD/WE high and BUSY low); several reads may be in flight and their beats
// return in command order, the first beat lat_base + a random tail after
// the command is taken, later beats with random gaps; a write burst takes
// one beat per clock while BUSY is low. BUSY also holds commands back
// while max_cmds reads are in flight.
static const uint32_t ROM_WBASE = 0x80000;
static std::vector<uint64_t> mem(1u << 20);
struct Beat { uint64_t t; uint64_t d; };
static std::deque<Beat> rq;
static std::deque<uint64_t> rd_end;      // last-beat time of each read in flight
static unsigned busy_pct = 25, lat_max = 24, lat_base = 0;
static unsigned tail_pct = 0, tail_max = 0, gap_pct = 25, max_cmds = 8;
static const char *speed_name = "Authentic";
static bool fast;            // requester takes every clock, no idle clocks
static uint64_t mem_reads, mem_writes, mem_rbeats;
static unsigned wr_left; static uint32_t wr_addr;

static void mem_cycle() {
	while (!rd_end.empty() && rd_end.front() < cyc) rd_end.pop_front();
	top->mem_busy = rnd(100) < busy_pct || (top->mem_rd && rd_end.size() >= max_cmds);
	if (top->mem_rd && top->mem_we) { printf("FAIL memory port: RD and WE together\n"); exit(1); }
	if (!top->mem_busy && top->mem_rd) {
		if (wr_left) { printf("FAIL memory port: read inside a write burst\n"); exit(1); }
		uint64_t t = cyc + 2 + lat_base + rnd(lat_max) + (rnd(100) < tail_pct ? rnd(tail_max + 1) : 0);
		t = std::max<uint64_t>(t, rq.empty() ? 0 : rq.back().t + 1);
		for (unsigned i = 0; i < top->mem_burst; i++) {
			rq.push_back({t, mem[(top->mem_addr + i) & 0xfffff]});
			t += 1 + (rnd(100) < gap_pct ? 1 + rnd(3) : 0);
		}
		rd_end.push_back(rq.back().t);
		mem_reads++;
		mem_rbeats += top->mem_burst;
	}
	if (!top->mem_busy && top->mem_we) {
		if (!wr_left) { wr_left = top->mem_burst; wr_addr = top->mem_addr; }
		if (!wr_left) { printf("FAIL memory port: write burst 0\n"); exit(1); }
		uint64_t &w = mem[wr_addr & 0xfffff];
		for (int i = 0; i < 8; i++)
			if (top->mem_be & (1 << i))
				w = (w & ~(0xffull << (8 * i))) | (top->mem_din & (0xffull << (8 * i)));
		wr_addr++; wr_left--;
		mem_writes++;
	}
	top->mem_dout_ready = !rq.empty() && rq.front().t <= cyc;
	if (top->mem_dout_ready) { top->mem_dout = rq.front().d; rq.pop_front(); }
}

static uint8_t vbyte(uint32_t o) { return mem[o >> 3] >> (8 * (o & 7)); }
static void vset(uint32_t o, uint8_t v) {
	uint64_t &w = mem[o >> 3];
	w = (w & ~(0xffull << (8 * (o & 7)))) | (uint64_t) v << (8 * (o & 7));
}

// ---------------------------------------------------------------- video capture
struct Cap {
	bool on = false, armed = false, vs_d = false;
	unsigned w = 0, h = 0, n = 0;
	std::vector<uint32_t> px;
	bool done() const { return n >= w * h; }
} cap;
static uint32_t pal_fb[256];
static uint64_t irq_rise[8];
static uint64_t scan_px;            // active scan-out pixels shown
static uint64_t lit_px;             // shown pixels that are not black
static unsigned irq_n;
static bool irq_d;

// Two clocks: clk at 100 MHz, clk_pix at pix_mhz (+pix=, default 88.009 MHz,
// 130.808 with +native), with its own phase; times in ps.
static double pix_mhz = 88.00896;
static double t_now, t_pix = 1234.5;
static const double CLK_HALF = 1e6 / 100.0 / 2;

// The raster in pixel clocks: line and frame totals, porches, sync widths.
static struct Ras {
	bool on = false, hs_d = false, de_d = false, vs_d = false;
	uint64_t pc = 0, t_def = 0, t_hsr = 0, t_hsf = 0, t_vsr = 0;
	int vs_n = 0;
	long line = -1, hsw = -1, fp = -1, bp = -1, frame = -1, vsw = -1, vfp = -1;
	int bad = 0, n = 0;
} ras;

static void ras_chk(long &v, long got) {
	if (ras.vs_n < 2) return;
	if (v < 0) v = got;
	else if (v != got) ras.bad++;
	ras.n++;
}

static void ras_pix() {
	Ras &r = ras;
	r.pc++;
	bool hs = top->hs, de = top->de, vs = top->vs;
	if (!de && r.de_d) r.t_def = r.pc;
	if (de && !r.de_d && r.t_hsf) ras_chk(r.bp, r.pc - r.t_hsf);
	if (hs && !r.hs_d) {
		if (r.t_hsr) ras_chk(r.line, r.pc - r.t_hsr);
		if (r.t_def && r.pc - r.t_def < r.pc - r.t_hsr) ras_chk(r.fp, r.pc - r.t_def);
		r.t_hsr = r.pc;
	}
	if (!hs && r.hs_d) { ras_chk(r.hsw, r.pc - r.t_hsr); r.t_hsf = r.pc; }
	if (vs && !r.vs_d) {
		if (r.t_vsr) ras_chk(r.frame, r.pc - r.t_vsr);
		ras_chk(r.vfp, r.pc - r.t_def);
		r.t_vsr = r.pc;
		r.vs_n++;
	}
	if (!vs && r.vs_d) ras_chk(r.vsw, r.pc - r.t_vsr);
	r.hs_d = hs; r.de_d = de; r.vs_d = vs;
}

// frames with an underrun, from dbg
static uint32_t n_ufr() { return top->dbg[0] & 0xFFFF; }

static void pix_rise() {
	if (ras.on && top->ce_pix) ras_pix();
	static uint32_t ur_d;
	if (n_ufr() != ur_d) printf("  underrun frame at cycle %llu\n", (unsigned long long) cyc);
	ur_d = n_ufr();
	if (top->ce_pix && top->de) scan_px++;
	if (top->ce_pix && (top->r | top->g | top->b)) lit_px++;
	if (cap.on && top->ce_pix) {
		bool vs = top->vs;
		if (vs && !cap.vs_d) cap.armed = true;
		cap.vs_d = vs;
		if (cap.armed && top->de && !cap.done())
			cap.px[cap.n++] = (uint32_t) top->r << 16 | top->g << 8 | top->b;
	}
}

// clk_pix's edges up to time t
static void pix_until(double t) {
	while (t_pix < t) {
		t_now = t_pix;
		top->clk_pix = !top->clk_pix;
		top->eval();
		if (top->clk_pix) pix_rise();
		t_pix += 1e6 / pix_mhz / 2;
	}
	t_now = t;
}

static void tick() {
	mem_cycle();
	pix_until(t_now + CLK_HALF);
	top->clk = 1; top->eval();
	cyc++;
	pix_until(t_now + CLK_HALF);
	top->clk = 0; top->eval();
	if (top->fb_pal_wr) pal_fb[top->fb_pal_addr] = top->fb_pal_dout;
	if (top->irq && !irq_d && irq_n < 8) irq_rise[irq_n++] = cyc;
	irq_d = top->irq;
}

static void check(bool ok, const char *what, uint32_t a, uint32_t got, uint32_t exp) {
	if (ok) return;
	if (++fails <= 20)
		printf("MISMATCH %s @%06x: got %08x exp %08x (cycle %llu)\n", what, a, got, exp,
		       (unsigned long long) cyc);
}

// ---------------------------------------------------------------- slot port
static unsigned port_limit = 200000;      // clocks an access may wait
static uint32_t access(bool we, uint32_t a, uint32_t d, int be) {
	top->req = 1; top->we = we; top->addr = (a & 0xffffff) >> 2; top->be = be; top->wdata = d;
	uint32_t rd = 0;
	for (unsigned n = 0;; n++) {
		top->take = fast || rnd(3) != 0;
		bool xfer = top->ack && top->take;
		if (xfer) rd = top->rdata;
		tick();
		if (xfer) break;
		if (n > port_limit) { printf("FAIL port timeout @%06x\n", a); exit(1); }
	}
	top->req = 0;
	if (!fast && rnd(4) == 0) for (unsigned i = rnd(8); i; i--) tick();
	return rd;
}

static bool is_bt(uint32_t a) { return (a & 0xfc0000) == 0x1c0000; }

static void wr(uint32_t a, uint32_t d, int be = 15) {
	access(true, a, d, be);
	if (is_bt(a)) bref.write((a >> 2) & 3, d);
	else ref.write(a, d, be);
}

static uint32_t rd(uint32_t a, uint32_t mask = 0xffffffff) {
	uint32_t got = access(false, a, 0, 15);
	uint32_t exp;
	if (is_bt(a)) {
		exp = bref.read((a >> 2) & 3);
		if (((a >> 2) & 3) == 2 && ((bref.a - 1) & 0xfff) == 0x20b) mask &= ~8u;
	} else exp = ref.read(a);
	check((got & mask) == (exp & mask), "read", a, got, exp);
	return got;
}

static void vram_cmp(const char *tag) {
	int bad = 0;
	for (uint32_t o = 0; o < SfbRef::VSIZE; o++)
		if (vbyte(o) != ref.vram[o]) {
			if (++bad <= 8)
				printf("MISMATCH vram %s +%06x: got %02x exp %02x\n", tag, o, vbyte(o), ref.vram[o]);
		}
	if (bad) { fails++; printf("  %d bytes differ\n", bad); }
}

static void fill_vram(uint32_t seed) {
	std::mt19937 r(seed);
	for (uint32_t o = 0; o < SfbRef::VSIZE; o++) { uint8_t v = r(); vset(o, v); ref.vram[o] = v; }
}

// Register helpers (word writes).
enum { FG = 0x100020, BG = 0x100024, PM = 0x100028, PXM = 0x10002c, MODE = 0x100030,
	ROP = 0x100034, SHIFT = 0x100038, ADDR = 0x10003c, B1 = 0x100040, B2 = 0x100044,
	B3 = 0x100048, BCONT = 0x10004c, DEEP = 0x100050, START = 0x100054, CLEAR = 0x100058,
	REFR = 0x100060, HSET = 0x100064, VSET = 0x100068, VBASE = 0x10006c, VALID = 0x100070,
	INTEN = 0x100074, TCCLK = 0x100078, VIDCLK = 0x10007c, BT = 0x1c0000, VR = 0x200000 };

// Waits for the engine; the VRAM read follows its last write through the port.
static void drain() { rd(MODE); rd(VR); }

static void result(const char *name, int f0) {
	printf("%s %s\n", fails == f0 ? "PASS" : "FAIL", name);
}

// ---------------------------------------------------------------- directed tests
static void t_regs() {
	int f0 = fails;
	for (int r = 8; r < 32; r++) if (r != 30 && r != 31) rd(0x100000 + 4 * r);
	static const int rs[] = { 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 23, 24, 25, 26, 27, 29 };
	for (int r : rs) {
		uint32_t a = 0x100000 + 4 * r + 0x80 * rnd(0x3ff);   // aliases every 0x80
		wr(a, 0xffffffff); rd(a);
		wr(a, 0x5a5aa5a5, 0x5); rd(a);
		wr(a, 0); rd(a);
	}
	wr(PXM, 0xffffffff);
	for (int r = 0; r < 8; r++) { wr(0x100000 + 4 * r, rng(), 1 + rnd(15)); rd(0x100000 + 4 * r); }
	wr(0x140000, 1); rd(0x140000); wr(0x180000, 1); rd(0x180000); rd(0x140000);
	wr(0x180000, 0); rd(0x180000);
	result("registers: reset values, masks, byte enables, aliases, GP", f0);
}

static void t_simple() {
	int f0 = fails;
	wr(MODE, 0);
	for (int rop = 0; rop < 16; rop++)
		for (int k = 0; k < 3; k++) {
			wr(ROP, rop);
			wr(PM, k == 0 ? 0xffffffff : k == 1 ? 0x0f0f0f0f : rng());
			for (int i = 0; i < 24; i++) {
				uint32_t a = (k == 2 ? 0x600000 : VR) + 0x1000 * rop + 4 * rnd(256);
				wr(a, rng(), 1 + rnd(15));
				rd(a);
			}
		}
	drain();
	vram_cmp("simple");
	result("simple mode x 16 ROPs x plane masks x byte enables", f0);
}

static void t_stipple() {
	int f0 = fails;
	for (int m : { 1, 5 })
		for (int rop = 0; rop < 16; rop++) {
			wr(MODE, m); wr(ROP, rop); wr(FG, rng()); wr(BG, rng());
			wr(PM, rnd(2) ? 0xffffffff : rng());
			for (int i = 0; i < 16; i++) {
				if (m == 1 && rnd(2)) wr(PXM, rng());
				uint32_t a = VR + 0x10000 + 0x800 * rop + 4 * rnd(400);
				if (rnd(3) == 0) { wr(ADDR, a + rnd(4)); wr(START, rng()); }
				else if (rnd(3) == 0) wr(BCONT, rng());
				else wr(a, rng());
			}
			rd(PXM);
		}
	// independent check: transparent stipple, copy, all planes, from word 4 mod 8
	wr(MODE, 5); wr(ROP, 3); wr(PM, 0xffffffff); wr(FG, 0x44332211);
	uint32_t o = 0x30004, s = 0x8000f00du;
	std::vector<uint8_t> before(40);
	for (int i = 0; i < 40; i++) before[i] = ref.vram[o + i];
	wr(VR + o, s);
	drain();
	for (int i = 0; i < 40; i++) {
		uint8_t exp = (i < 32 && (s >> i & 1)) ? (0x44332211u >> (8 * ((o + i) & 3))) & 255 : before[i];
		check(vbyte(o + i) == exp, "stipple pixel", o + i, vbyte(o + i), exp);
	}
	vram_cmp("stipple");
	result("opaque/transparent stipple x 16 ROPs x masks, START/BCONT", f0);
}

// X-style line setup: classic Bresenham from (x0,y0), len pixels max 16 per write.
static void line_check(int x0, int y0, int x1, int y1, int stride, uint32_t base) {
	int dx = x1 - x0, dy = y1 - y0, adx = abs(dx), ady = abs(dy);
	int sx = dx < 0 ? -1 : 1, sy = dy < 0 ? -stride : stride;
	int major = std::max(adx, ady), minor = std::min(adx, ady);
	int amaj = adx >= ady ? sx : sy, amin = adx >= ady ? sy : sx;
	int e = 2 * minor - major;
	int n = major + 1;
	uint8_t col = 0x80 + rnd(0x7f);
	wr(MODE, 6); wr(ROP, 3); wr(PM, 0xffffffff); wr(FG, col * 0x01010101u);
	wr(B1, (uint32_t) (amaj & 0xffff) << 16 | minor);
	wr(B2, (uint32_t) ((amaj + amin) & 0xffff) << 16 | (major - minor));
	wr(B3, (uint32_t) e << 14 | (n & 15));
	uint32_t a = base + y0 * stride + x0;
	wr(ADDR, VR + a);
	int left = n, first = 1;
	while (left > 0) {
		if (first) wr(START, 0xffff); else wr(BCONT, 0xffff);
		left -= first ? ((n & 15) ? (n & 15) : 16) : 16;
		first = 0;
	}
	drain();
	// classic Bresenham, independent of the model
	int x = x0, y = y0, d = 2 * minor - major;
	for (int i = 0; i < n; i++) {
		uint32_t o = base + y * stride + x;
		check(vbyte(o) == col, "line pixel", o, vbyte(o), col);
		if (d < 0) { if (adx >= ady) x += sx; else y += sy / stride; d += 2 * minor; }
		else { x += sx; y += sy / stride; d += 2 * (minor - major); }
	}
}

static void t_lines() {
	int f0 = fails;
	static const int ends[][2] = { {40, 7}, {7, 40}, {-7, 40}, {-40, 7}, {-40, -7}, {-7, -40},
		{7, -40}, {40, -7}, {40, 0}, {0, 40}, {-40, 0}, {0, -40}, {33, 33}, {-33, 33}, {1, 0}, {16, 3} };
	for (auto &e : ends) line_check(100, 100, 100 + e[0], 100 + e[1], 1280, 0x100000);
	// opaque and transparent dashed lines, all ROPs, through VRAM writes (address bits in data)
	for (int m : { 2, 6 })
		for (int rop = 0; rop < 16; rop++) {
			wr(MODE, m); wr(ROP, rop); wr(FG, rng()); wr(BG, rng());
			wr(PM, rnd(2) ? 0xffffffff : rng());
			int a1 = (int) rnd(5) - 2 + (rnd(2) ? 1280 * ((int) rnd(3) - 1) : 0);
			int a2 = (int) rnd(5) - 2 + 1280 * ((int) rnd(3) - 1);
			wr(B1, (uint32_t) (a1 & 0xffff) << 16 | rnd(0x10000));
			wr(B2, (uint32_t) (a2 & 0xffff) << 16 | rnd(0x10000));
			wr(B3, rng());
			uint32_t a = VR + 0x180000 + 0x1000 * rop + 4 * rnd(200);
			wr(a, rng());
			for (int i = rnd(3); i; i--) wr(BCONT, rng());
			rd(B3);
		}
	drain();
	vram_cmp("lines");
	result("lines: 8 octants (vs Bresenham), opaque/transparent x 16 ROPs, BCONT", f0);
}

// Copy a span with the SFB as an X server would: forward with shifts 0..7,
// backward with -8..-1, priming the residue when the first destination
// pixels need source pixels from the group before.
static void wr_slot(uint32_t a, uint32_t d) { wr(a, d); }
static void copy_span(uint32_t s, uint32_t d, int w, bool back, void (*wr)(uint32_t, uint32_t) = wr_slot) {
	wr(MODE, 7); wr(ROP, 3); wr(PM, 0xffffffff);
	if (!back) {
		int sh = (int) ((d - s) & 7);
		uint32_t Ld = d & ~7u, L = Ld + (s - d) + sh;
		int i0 = d & 7, total = i0 + w;
		wr(SHIFT, sh);
		if (i0 < sh) { wr(VR + L - 32, ~0u); wr(VR + Ld - 32, 0); }
		for (int g = 0; 32 * g < total; g++) {
			int lo = std::max(i0 - 32 * g, 0), hi = std::min(total - 1 - 32 * g, 31);
			uint32_t m = 0;
			for (int j = lo; j <= hi; j++) m |= 1u << j;
			wr(VR + L + 32 * g, ~0u);
			wr(VR + Ld + 32 * g, m);
		}
	} else {
		int as = (int) ((s - d - 1) & 7) + 1;
		uint32_t de = d + w - 1, Ld = (de & ~7u) - 24, L = Ld + (s - d) - as;
		int ie = (int) (de - Ld);
		wr(SHIFT, (-as) & 15);
		if (ie + as >= 32) { wr(VR + L + 32 + 24, ~0u); wr(VR + Ld + 32 + 24, 0); }
		for (int g = 0;; g++) {
			int jl = (int) d - (int) (Ld - 32 * g), jh = (int) de - (int) (Ld - 32 * g);
			int lo = std::max(jl, 0), hi = std::min(jh, 31);
			uint32_t m = 0;
			for (int j = lo; j <= hi; j++) m |= 1u << SfbRef::cidx(j, -1);
			wr(VR + L - 32 * g + 24, ~0u);
			wr(VR + Ld - 32 * g + 24, m);
			if (jl >= 0) break;
		}
	}
}

static void t_copy() {
	int f0 = fails;
	// spans in both directions, every shift, overlapping too (vs memmove)
	int shifts_seen[16] = {};
	for (int k = 0; k < 96; k++) {
		bool back = k & 1;
		uint32_t s = 0x40000 + rnd(0x3000), d;
		int w = 1 + rnd(200);
		if (rnd(3) == 0) d = back ? s + 1 + rnd(48) : s - 1 - rnd(48);   // overlapping
		else d = 0x48000 + rnd(0x3000);
		std::vector<uint8_t> src(ref.vram.begin() + s, ref.vram.begin() + s + w);
		std::vector<uint8_t> pre(ref.vram.begin() + d - 8, ref.vram.begin() + d + w + 8);
		copy_span(s, d, w, back);
		shifts_seen[ref.reg[14] & 15]++;
		drain();
		for (int i = -8; i < w + 8; i++) {
			uint8_t exp = (i >= 0 && i < w) ? src[i] : pre[i + 8];
			check(vbyte(d + i) == exp, back ? "copy backward" : "copy forward", d + i, vbyte(d + i), exp);
		}
	}
	int nsh = 0;
	for (int i = 0; i < 16; i++) nsh += shifts_seen[i] != 0;
	printf("  span copies used %d of 16 shifts\n", nsh);
	// all 16 shifts, all ROPs, masks, CPU buffer writes and reads (model)
	for (int sh = -8; sh < 8; sh++)
		for (int k = 0; k < 4; k++) {
			wr(MODE, 7); wr(SHIFT, sh & 15); wr(ROP, rnd(16)); wr(PM, rnd(2) ? 0xffffffff : rng());
			uint32_t s = 0x50000 + 0x100 * (sh + 8) + 8 * rnd(16), d = 0x58000 + 0x100 * (sh + 8) + 8 * rnd(16);
			for (int g = 0; g < 4; g++) {
				int dir = sh < 0 ? -32 : 32;
				wr(VR + s + dir * g + 4 * rnd(2), 0xffffffff);
				for (int i = 0; i < 8; i++) rd(0x100000 + 4 * i);
				wr(VR + d + dir * g, rng());
			}
			for (int i = 0; i < 8; i++) wr(0x100000 + 4 * i, rng());
			wr(VR + d + 0x80, rng());
			wr(SHIFT, sh & 15);
			wr(VR + s + 0x40, 0);
			wr(BCONT, rng());
		}
	drain();
	vram_cmp("copy");
	result("copy: spans both ways, all shifts, overlapping (vs memmove); shifts x ROPs x masks, buffer I/O", f0);
}

static void t_rom(const std::vector<uint8_t> &img) {
	int f0 = fails;
	for (size_t i = 0; i < img.size(); i++)
		mem[ROM_WBASE + i / 8] = (mem[ROM_WBASE + i / 8] & ~(0xffull << (8 * (i & 7)))) | (uint64_t) img[i] << (8 * (i & 7));
	ref.rom = img;
	for (uint32_t i = 0xf8; i < 0x120; i++) rd(4 * i);
	for (int k = 0; k < 64; k++) rd(4 * rnd(0x40000));
	// header as software reads it: byte loads at offset 4i, lane 0
	char name[9] = {};
	for (int i = 0; i < 8; i++) name[i] = access(false, 0x440 + 4 * i, 0, 1) & 0xff;
	printf("  ROM header module name: \"%s\", test pattern %02x %02x %02x %02x\n", name,
	       access(false, 0x3f0, 0, 15) & 0xff, access(false, 0x3f4, 0, 15) & 0xff,
	       access(false, 0x3f8, 0, 15) & 0xff, access(false, 0x3fc, 0, 15) & 0xff);
	result("ROM read path (one byte per word, all lanes, aliases)", f0);
}

static void bt_addr(unsigned a) { wr(BT + 0, a & 255); wr(BT + 4, a >> 8); }

static void t_bt459() {
	int f0 = fails;
	bt_addr(0x200); for (int i = 0; i < 16; i++) rd(BT + 8);           // ID, command regs
	bt_addr(0x220); rd(BT + 8);
	bt_addr(0); for (int i = 0; i < 768; i++) wr(BT + 12, rng());       // colour map
	bt_addr(0); for (int i = 0; i < 768; i++) rd(BT + 12);
	bt_addr(0x37); wr(BT + 12, 1); rd(BT + 0); wr(BT + 12, 2); wr(BT + 12, 3); wr(BT + 12, 4); rd(BT + 0);
	bt_addr(0x100); for (int i = 0; i < 48; i++) wr(BT + 8, rng());     // overlay colours
	bt_addr(0x181); for (int i = 0; i < 9; i++) wr(BT + 8, rng());      // cursor colours
	bt_addr(0x100); for (int i = 0; i < 48; i++) rd(BT + 8);
	bt_addr(0x181); for (int i = 0; i < 9; i++) rd(BT + 8);
	bt_addr(0x400); for (int i = 0; i < 1024; i++) wr(BT + 8, rng());   // cursor RAM
	bt_addr(0x400); for (int i = 0; i < 1024; i++) rd(BT + 8);
	bt_addr(0x300); for (int i = 0; i < 13; i++) wr(BT + 8, rng()); bt_addr(0x300);
	for (int i = 0; i < 13; i++) rd(BT + 8);
	bt_addr(0x20c); wr(BT + 8, 0x12); wr(BT + 8, 0x34); wr(BT + 8, 0x56); bt_addr(0x20c);
	rd(BT + 8); rd(BT + 8); rd(BT + 8);
	for (int k = 0; k < 400; k++) {
		int p = rnd(4);
		if (p < 2) wr(BT + 4 * p, rnd(2) ? rnd(256) : (p ? rnd(8) : rnd(256)));
		else if (rnd(2)) rd(BT + 4 * p);
		else {
			unsigned a = bref.a;
			bool ctl = (a >> 4) == 0x20;
			if (!(p == 2 && ctl && (a & 15) == 1)) wr(BT + 4 * p, rng());   // keep CR0 (multiplexing)
		}
	}
	// command registers back to their initial values (CR0 kept) for the video tests
	bt_addr(0x202); wr(BT + 8, 0); wr(BT + 8, 0xc0); wr(BT + 8, 0xff);
	for (int i = 5; i < 12; i++) wr(BT + 8, 0);
	result("Bt459: ID, command, colour map, overlay/cursor colours, cursor RAM, signature regs, autoincrement", f0);
}

// Video: program a mode, run the scan-out, compare a frame with the reference.
static unsigned vw, vh;
static void set_mode(unsigned w, unsigned h, unsigned base) {
	vw = w; vh = h;
	wr(VALID, 0);
	wr(HSET, (w / 4) | 2 << 9 | 4 << 14 | 4 << 21);
	wr(VSET, h | 2 << 11 | 2 << 16 | 2 << 22);
	wr(VBASE, base);
	wr(VALID, 1);
}

static int grab(std::vector<uint32_t> &f) {
	cap = Cap(); cap.w = vw; cap.h = vh; cap.px.assign(vw * vh, 0); cap.on = true;
	// skip a frame so the new mode and base are in use
	int frames = 0; bool vs_d = false;
	while (!cap.done()) {
		top->take = 1; tick();
		if (top->vs && !vs_d) frames++;
		vs_d = top->vs;
		if (frames < 2) { cap.armed = false; cap.n = 0; }
		if (cyc > 400000000ull) break;
	}
	cap.on = false;
	f = cap.px;
	return frames;
}

static int frame_cmp(const std::vector<uint32_t> &f, unsigned base, const char *tag, bool cursor = true) {
	int bad = 0;
	for (unsigned y = 0; y < vh; y++)
		for (unsigned x = 0; x < vw; x++) {
			uint8_t p = ref.vram[(base * 4096 + y * vw + x) & (SfbRef::VSIZE - 1)];
			uint32_t exp;
			if (cursor) exp = bref.rgb(x, y, p, 368, 38, 0);
			else { uint32_t c = pal_fb[p]; exp = c; }
			if (f[y * vw + x] != exp && ++bad <= 6 && cursor)
				printf("MISMATCH %s (%u,%u): got %06x exp %06x\n", tag, x, y, f[y * vw + x], exp);
		}
	return bad;
}

static void write_ppm(const char *fn, const std::vector<uint32_t> &f) {
	FILE *o = fopen(fn, "wb");
	if (!o) return;
	fprintf(o, "P6\n%u %u\n255\n", vw, vh);
	for (uint32_t c : f) { fputc(c >> 16, o); fputc(c >> 8, o); fputc(c, o); }
	fclose(o);
}

static void t_video(bool full, const char *ppm) {
	int f0 = fails;
	// palette, cursor colours, a cursor shape
	bt_addr(0); for (int i = 0; i < 256; i++) { wr(BT + 12, i); wr(BT + 12, 255 - i); wr(BT + 12, i ^ 0x5a); }
	bt_addr(0x181); wr(BT + 8, 255); wr(BT + 8, 0); wr(BT + 8, 0); wr(BT + 8, 0); wr(BT + 8, 255);
	wr(BT + 8, 0); wr(BT + 8, 0); wr(BT + 8, 0); wr(BT + 8, 255);
	bt_addr(0x400);
	for (int y = 0; y < 64; y++)
		for (int x = 0; x < 16; x++)
			wr(BT + 8, y < 32 ? (x < 8 ? 0x55 : 0xaa) : (y & 1 ? 0xff : 0x1b));
	unsigned w = full ? 1280 : 128, h = full ? 1024 : 96, base = 3;
	int cx = full ? 600 : 40, cy = full ? 500 : 20;
	bt_addr(0x300); wr(BT + 8, 0xc0); wr(BT + 8, (368 + cx) & 255); wr(BT + 8, (368 + cx) >> 8);
	wr(BT + 8, (38 + cy) & 255); wr(BT + 8, (38 + cy) >> 8);
	for (int i = 0; i < 8; i++) wr(BT + 8, 0);
	// VRAM pattern behind the port's back (same in the model)
	for (unsigned i = 0; i < w * h; i++) {
		uint32_t o = base * 4096 + i;
		uint8_t v = (i % w) ^ (i / w) * 3;
		vset(o, v); ref.vram[o] = v;
	}
	set_mode(w, h, base);
	std::vector<uint32_t> f;
	uint64_t c0 = cyc;
	grab(f);
	int bad = frame_cmp(f, base, "frame");
	if (bad) { fails++; printf("  %d pixels differ\n", bad); }
	if (n_ufr()) { fails++; printf("FAIL scan-out FIFO underrun\n"); }
	printf("  %ux%u frame: %llu clocks for capture (incl. one skipped frame)\n", w, h,
	       (unsigned long long) (cyc - c0));
	if (ppm) write_ppm(ppm, f);
	// option (a): what the framework's direct framebuffer path would show
	int diff = frame_cmp(f, base, "fbdirect", false);
	printf("  direct-framebuffer view (fb_base %08x, %ux%u, stride %u): %d pixels differ from the\n"
	       "  Bt459 output (the 64x64 cursor; expected 1..4096)\n", top->fb_base, top->fb_width,
	       top->fb_height, top->fb_stride, diff);
	if (top->fb_base != 0x30000000u + base * 4096 || top->fb_width != w || top->fb_height != h ||
	    diff <= 0 || diff > 4096) fails++;
	// cursor moved and cursor off, with the cross hair
	bt_addr(0x301); wr(BT + 8, (368 + cx - 37) & 255); wr(BT + 8, (368 + cx - 37) >> 8);
	bt_addr(0x300); wr(BT + 8, 0x3a);
	bt_addr(0x305); wr(BT + 8, (369) & 255); wr(BT + 8, 369 >> 8); wr(BT + 8, 39); wr(BT + 8, 0);
	wr(BT + 8, (w - 8) & 255); wr(BT + 8, (w - 8) >> 8); wr(BT + 8, (h - 2) & 255); wr(BT + 8, (h - 2) >> 8);
	grab(f);
	bad = frame_cmp(f, base, "cross hair");
	if (bad) { fails++; printf("  %d pixels differ\n", bad); }
	wr(VALID, 0);
	result(full ? "video 1280x1024: scan-out, palette, cursor, cross hair; direct-FB view" :
	       "video 128x96: scan-out, palette, cursor, cross hair; direct-FB view", f0);
}

static void wait_frames(int n) {
	bool vs_d = top->vs;
	for (uint64_t t0 = cyc; n > 0 && cyc - t0 < 2000000u * (unsigned) n + 2000000u;) {
		top->take = 1; tick();
		if (top->vs && !vs_d) n--;
		vs_d = top->vs;
	}
}

// The raster for the ROM's 72 Hz entry (1280/32/160/232, 1024/3/3/34):
// with native, that timing (1704 x 1064); else the scaler raster, 1376 x
// 1066 with sync 16 pixels and 2 lines after the active area.
static void t_raster(bool native) {
	int f0 = fails;
	wr(VALID, 0);
	wr(HSET, 320 | 8 << 9 | 40 << 14 | 58 << 21);
	wr(VSET, 1024 | 3 << 11 | 3 << 16 | 34 << 22);
	wr(VBASE, 0);
	wr(VALID, 1);
	ras = Ras();
	ras.on = true;
	for (uint64_t t0 = cyc; ras.vs_n < 4 && cyc - t0 < 8000000;) { top->take = 1; tick(); }
	ras.on = false;
	const long H = native ? 1704 : 1376, V = native ? 1064 : 1066;
	const long e[7] = { H, native ? 160 : 32, native ? 32 : 16, native ? 232 : H - 1280 - 48,
	                    H * V, (native ? 3 : 2) * H, native ? 3 * H + 32 : 3 * H - 1280 };
	const long g[7] = { ras.line, ras.hsw, ras.fp, ras.bp, ras.frame, ras.vsw, ras.vfp };
	const char *nm[7] = { "line", "hsync", "front porch", "back porch", "frame", "vsync", "vsync after the last active pixel" };
	for (int k = 0; k < 7; k++)
		if (g[k] != e[k]) { fails++; printf("FAIL raster %s: %ld pixel clocks, expected %ld\n", nm[k], g[k], e[k]); }
	if (ras.bad || ras.n < 1000) { fails++; printf("FAIL raster: %d of %d measures differ\n", ras.bad, ras.n); }
	printf("  raster %ldx%ld (%d measures)\n", g[0], g[4] / (g[0] ? g[0] : 1), ras.n);
	wr(VALID, 0);
	result(native ? "raster: the HX's 1704x1064 (totals, porches, sync widths)"
	              : "raster: the scaler's 1376x1066 (totals, porches, sync widths)", f0);
}

// Comparator (command register 2 bit 3): colour 7 = (200, 10, 30) under the
// cursor's left edge, against each other and the reference level, with and
// without pedestal and sync on green.
static void t_sense() {
	int f0 = fails;
	bt_addr(7); wr(BT + 12, 200); wr(BT + 12, 10); wr(BT + 12, 30);
	bt_addr(0x301); wr(BT + 8, (368 + 40) & 255); wr(BT + 8, (368 + 40) >> 8);
	wr(BT + 8, 38 + 20); wr(BT + 8, 0);
	for (unsigned i = 0; i < 128 * 96; i++) { vset(3 * 4096 + i, 7); ref.vram[3 * 4096 + i] = 7; }
	set_mode(128, 96, 3);
	// {command register 2, select, result}: green carries sync with CR27 set
	static const int sel[][3] = { {0x40, 0xa0, 1}, {0x40, 0x60, 0}, {0x40, 0x90, 1}, {0x40, 0x50, 0},
		{0x40, 0x30, 0}, {0x40, 0xc0, 1}, {0x00, 0x90, 1}, {0xc0, 0x60, 1}, {0xc0, 0x50, 1} };
	for (auto &t0 : sel) {
		const int *t = t0 + 1;
		bt_addr(0x203); wr(BT + 8, t0[0]);
		bt_addr(0x20b); wr(BT + 8, t[0]);
		// the registers act from the next vertical sync; sampled in the frame after
		wait_frames(3);
		bt_addr(0x20b);
		uint32_t v = rd(BT + 8);
		if (((v >> 3) & 1) != (uint32_t) t[1]) {
			fails++;
			printf("FAIL comparator CR2 %02x select %02x: %u, expected %d\n", t0[0], t[0], (v >> 3) & 1, t[1]);
		}
	}
	bt_addr(0x20b); wr(BT + 8, 0);
	bt_addr(0x203); wr(BT + 8, 0xc0);
	wr(VALID, 0);
	result("Bt459 comparator: R/G/B against each other and the reference", f0);
}

// Reset (clr) and power-on: VRAM reads zero and the output stays black
// until the CPU sets VIDEO_VALID again; slot accesses wait for the clear.
static int vram_zero() {
	int bad = 0;
	for (uint32_t w = 0; w < ROM_WBASE; w++) if (mem[w]) bad++;
	return bad;
}

static void ref_reset() {
	SfbRef r;
	r.rom = ref.rom;
	r.gp[0] = ref.gp[0]; r.gp[1] = ref.gp[1];
	r.reg[30] = ref.reg[30]; r.reg[31] = ref.reg[31];
	ref = r;
}

// The access after a clear began: clocks until it is served, and VRAM zero.
static uint64_t clear_wait(uint64_t t0, const char *tag) {
	port_limit = 20000000;
	rd(VALID);
	port_limit = 200000;
	uint64_t t = cyc - t0;
	int bad = vram_zero();
	if (bad) { fails++; printf("FAIL %s: %d VRAM words not zero after the clear\n", tag, bad); }
	return t;
}

static void t_poweron(uint64_t t0) {
	int f0 = fails;
	uint64_t lit0 = lit_px;
	uint64_t t = clear_wait(t0, "power-on");
	if (lit_px != lit0) { fails++; printf("FAIL output not black during the power-on clear\n"); }
	printf("  power-on clear: first access served after %llu clocks (%.2f ms at 100 MHz)\n",
	       (unsigned long long) t, t / 100000.0);
	result("power-on: VRAM cleared before the first slot access, output black", f0);
}

static void frames(int n) {           // n vertical syncs (a raster frame is 1.6 M clocks)
	bool vs_d = top->vs;
	for (uint64_t t0 = cyc; n > 0 && cyc - t0 < 8000000;) {
		top->take = 1; tick();
		if (top->vs && !vs_d) n--;
		vs_d = top->vs;
	}
}

static void t_reset() {
	int f0 = fails;
	// a lit picture: VRAM pattern, colour 0 not black
	bt_addr(0); for (int i = 0; i < 256; i++) { wr(BT + 12, i); wr(BT + 12, 255 - i); wr(BT + 12, i ^ 0x5a); }
	for (unsigned i = 0; i < 128 * 96; i++) { vset(3 * 4096 + i, i); ref.vram[3 * 4096 + i] = i; }
	wr(INTEN, 1);
	set_mode(128, 96, 3);
	uint64_t lit0 = lit_px;
	frames(3);
	if (lit_px == lit0) { fails++; printf("FAIL no picture before the reset\n"); }
	// operations still running when the reset comes
	wr(MODE, 7); wr(SHIFT, 0); wr(PM, 0xffffffff); wr(ROP, 3);
	for (int k = 0; k < 8; k++) { wr(VR + 0x10000 + 64 * k, 0xffffffff); wr(VR + 0x30000 + 64 * k, 0xffffffff); }
	wr(MODE, 0);
	for (int k = 0; k < 16; k++) wr(VR + 4 * rnd(0x80000), rng());
	top->clr = 1;
	uint64_t t0 = cyc;
	tick(); tick();
	lit0 = lit_px;
	for (unsigned n = 1000 + rnd(200000); n; n--) { top->take = 1; tick(); }
	top->clr = 0;
	if (top->irq) { fails++; printf("FAIL interrupt still pending after the reset\n"); }
	ref_reset();
	uint64_t t = clear_wait(t0, "reset");
	printf("  reset clear: first access served %llu clocks after the reset began (%.2f ms at 100 MHz)\n",
	       (unsigned long long) t, t / 100000.0);
	for (int r = 8; r < 30; r++) rd(0x100000 + 4 * r);
	frames(3);
	if (lit_px != lit0) { fails++; printf("FAIL %llu pixels lit between the reset and VIDEO_VALID\n",
	                                       (unsigned long long) (lit_px - lit0)); }
	result("reset: registers reset, VRAM cleared, output black until VIDEO_VALID", f0);
}

static void t_irq() {
	int f0 = fails;
	wr(HSET, 32 | 2 << 9 | 4 << 14 | 4 << 21);
	wr(VSET, 96 | 2 << 11 | 2 << 16 | 2 << 22);
	wr(INTEN, 1); wr(VALID, 1);
	irq_n = 0;
	// period: 42 * 102 video clocks at 16351/50000 of the clock
	double per = 42.0 * 102 * 50000 / 16351;
	for (int k = 0; k < 4; k++) {
		uint64_t t0 = cyc;
		while (!top->irq && cyc - t0 < 40000) { top->take = 1; tick(); }
		if (!top->irq) {
			fails++; printf("FAIL no retrace interrupt\n");
			if (getenv("IRQDBG")) {
				int e = 0; bool d = top->vs;
				for (int i = 0; i < 40000; i++) { tick(); if (top->vs != d) e++; d = top->vs; }
				printf("  vs edges in 40000 clocks: %d, de %d\n", e, top->de);
			}
			break;
		}
		wr(CLEAR, 0);
		if (top->irq) { fails++; printf("FAIL CLEAR did not drop the interrupt\n"); }
	}
	if (irq_n >= 3) {
		double p = (double) (irq_rise[irq_n - 1] - irq_rise[1]) / (irq_n - 2);
		printf("  retrace period %.1f clocks (expected %.1f)\n", p, per);
		if (p < per - 4 || p > per + 4) fails++;
	}
	while (!top->irq) { top->take = 1; tick(); }
	wr(INTEN, 0);
	if (top->irq) { fails++; printf("FAIL disabling did not drop the interrupt\n"); }
	for (int i = 0; i < 30000; i++) { tick(); if (top->irq) { fails++; printf("FAIL irq while disabled\n"); break; } }
	wr(INTEN, 1); wr(VALID, 0);
	for (int i = 0; i < 30000; i++) { tick(); if (top->irq) { fails++; printf("FAIL irq while video off\n"); break; } }
	wr(INTEN, 0);
	result("retrace interrupt: period, CLEAR, enable, video valid", f0);
}

static void t_clocks() {
	int f0 = fails;
	access(true, TCCLK, 0, 15);
	uint32_t t = access(false, TCCLK, 0, 15);
	if (t != 0) { fails++; printf("FAIL TCCLK reads %x while counting\n", t); }
	uint64_t t0 = cyc;
	while ((t = access(false, TCCLK, 0, 15)) != 0xff && cyc - t0 < 100000) ;
	uint32_t v = access(false, VIDCLK, 0, 15);
	tc_mhz = cyc - t0 < 1500 ? 25.0 : 12.5;
	unsigned ve = tc_mhz > 20 ? 335 : 670;
	printf("  TCCLK done after %llu clocks: %.1f MHz TC; VIDCLK = %u (130.808 MHz dot clock: %u)\n",
	       (unsigned long long) (cyc - t0), tc_mhz, v, ve);
	if (t != 0xff || v + 2 < ve || v > ve + 1) fails++;
	result("TCCLK/VIDCLK counters", f0);
}

// ---------------------------------------------------------------- random
static void t_random(unsigned ops) {
	int f0 = fails;
	static const uint32_t wins[] = { VR + 0x0ff000, VR + 0x1ff000, 0x400000 + 0x3ff000, 0x600000, 0x800000 + 0x123000 };
	for (unsigned k = 0; k < ops; k++) {
		uint32_t win = wins[rnd(5)];
		unsigned c = rnd(100);
		if (c < 30) {
			wr(win + 4 * rnd(0x1000 / 4 + 64), rng(), rnd(3) ? 15 : 1 + rnd(15));
		} else if (c < 37) {
			rd(win + 4 * rnd(0x1000 / 4 + 64));
		} else if (c < 47) {
			static const uint32_t rr[] = { FG, BG, PM, PXM, ROP, SHIFT, B1, B2, B3, DEEP };
			uint32_t v = rng();
			uint32_t a = rr[rnd(10)];
			if (a == PM && rnd(2)) v = 0xffffffff;
			if (a == B1 || a == B2) v = (v & 0xffff) | (uint32_t) (((int) rnd(9) - 4 + 1280 * ((int) rnd(3) - 1)) & 0xffff) << 16;
			wr(a, v);
		} else if (c < 52) {
			static const uint32_t modes[] = { 0, 1, 2, 5, 6, 7, 3, 4 };
			wr(MODE, modes[rnd(8)]);
		} else if (c < 57) {
			wr(ADDR, win + rnd(0x1000));
		} else if (c < 63) {
			wr(START, rng());
		} else if (c < 69) {
			wr(BCONT, rng());
		} else if (c < 75) {
			wr(0x100000 + 4 * rnd(8), rng());
		} else if (c < 85) {
			rd(0x100000 + 4 * rnd(30) + 0x80 * rnd(16));
		} else if (c < 90) {
			wr(SHIFT, rnd(16));
		} else {
			// a copy pair at random places
			wr(win + 8 * rnd(0x200), rng());
			wr(win + 8 * rnd(0x200), rng());
		}
		if (k % 2000 == 1999) { drain(); vram_cmp("random"); }
	}
	drain();
	vram_cmp("random");
	char nm[96];
	snprintf(nm, sizeof nm, "random: %u operations over modes, ROPs, masks, registers (seed-based)", ops);
	result(nm, f0);
}

// ---------------------------------------------------------------- throughput
// Each case is a list of slot writes (after a register setup). Run three ways:
//  - engine: requester never waits;
//  - CPU: the writes come from the CPU's store stream through a 4-deep write
//    buffer, one store every `issue` CPU clocks, the CPU clock an enable on
//    num/den of the 100 MHz clocks (1/3 = 33.3 MHz, the 5000/133; 1/2 =
//    50 MHz, Fast). The board raises req on a CPU clock and transfers on a
//    CPU clock with ack (take = the CPU clock enable). With tc set, a write
//    also occupies the 12.5 MHz TURBOchannel for at least 4 TC clocks
//    (320 ns, the 5000/1xx's 12.5 MB/s I/O write rate, TC System
//    Parameters EK-TCAAB-SP), or at 25 MHz 3 TC clocks (120 ns, WRL 93/1,
//    the 5000/200); a card that has not acked stretches it.
struct Wr { uint32_t a, d; };
struct Case { const char *name; unsigned bytes, issue;   // bytes drawn per write, CPU clocks per store
	 void (*setup)(); std::vector<Wr> w; double total = 0; };   // total: units drawn, if not bytes

static void cpu_run(const std::vector<Wr> &w, unsigned num, unsigned den, unsigned issue, bool tc) {
	const double TCW = (tc_mhz > 20 ? 3.0 : 4.0) * 100.0 / tc_mhz;   // clocks per TC write
	unsigned acc = 0, ce_n = 0;
	size_t issued = 0, done_n = 0;
	std::deque<size_t> wb;
	bool req = false;
	double t_next = 0;
	for (uint64_t guard = 0; done_n < w.size(); guard++) {
		acc += num;
		bool ce = acc >= den;
		if (ce) acc -= den;
		top->take = ce;
		bool xfer = req && top->ack && ce;
		tick();
		if (!ce) continue;
		// CPU clock: transfer, store issue, next request from the buffer
		if (xfer) { top->req = 0; req = false; wb.pop_front(); done_n++; }
		if (++ce_n >= issue && issued < w.size() && wb.size() < 4) {
			ce_n = 0;
			const Wr &x = w[issued++];
			ref.write(x.a, x.d, 15);
			wb.push_back(issued - 1);
		}
		if (!req && !wb.empty() && (!tc || (double) cyc >= t_next)) {
			const Wr &x = w[wb.front()];
			top->req = 1; top->we = 1; top->addr = (x.a & 0xffffff) >> 2; top->be = 15; top->wdata = x.d;
			req = true;
			t_next = (double) cyc + TCW;
		}
		if (guard > 100000000ull) { printf("FAIL cpu_run timeout\n"); exit(1); }
	}
	top->take = 1;
}

static double run_case(const Case &c, int mode, unsigned num = 0, unsigned den = 0, bool tc = false) {
	c.setup();
	drain();
	uint64_t c0 = cyc;
	if (mode == 0) for (const Wr &x : c.w) wr(x.a, x.d);
	else cpu_run(c.w, num, den, c.issue, tc);
	drain();
	return (c.total ? c.total : (double) c.w.size() * c.bytes) / ((double) (cyc - c0) / 100.0);
}

static std::vector<Case> cases() {
	std::vector<Case> v;
	const int N = 1024;
	Case s{"simple word writes, copy ROP", 4, 3, [] { wr(MODE, 0); wr(ROP, 3); wr(PM, ~0u); }, {}};
	for (int i = 0; i < 4 * N; i++) s.w.push_back({(uint32_t) (VR + 4 * i), (uint32_t) i});
	v.push_back(s);
	Case f{"transparent stipple 32 px, copy ROP (fill)", 32, 2, [] { wr(MODE, 5); wr(ROP, 3); wr(PM, ~0u); }, {}};
	for (int i = 0; i < N; i++) f.w.push_back({(uint32_t) (VR + 32 * i), ~0u});
	v.push_back(f);
	Case x{"opaque stipple 32 px, XOR (read-modify-write)", 32, 2, [] { wr(MODE, 1); wr(ROP, 6); wr(PM, ~0u); }, {}};
	for (int i = 0; i < N; i++) x.w.push_back({(uint32_t) (VR + 32 * i), 0x5555aaaa});
	v.push_back(x);
	Case p{"copy 32 px, forward, shift 3, 1280-px lines", 16, 2, [] { wr(MODE, 7); wr(ROP, 3); wr(PM, ~0u); wr(SHIFT, 3); }, {}};
	for (int i = 0; i < N; i++) {
		uint32_t row = i / 40, col = i % 40;
		p.w.push_back({(uint32_t) (VR + 0x100000 + 1280 * row + 32 * col), ~0u});
		p.w.push_back({(uint32_t) (VR + 1280 * row + 32 * col + 8), ~0u});
	}
	v.push_back(p);
	Case b{"copy 32 px, backward, shift -3, 1280-px lines", 16, 2, [] { wr(MODE, 7); wr(ROP, 3); wr(PM, ~0u); wr(SHIFT, 13); }, {}};
	for (int i = 0; i < N; i++) {
		uint32_t row = i / 40, col = 39 - i % 40;
		b.w.push_back({(uint32_t) (VR + 0x100000 + 1280 * row + 32 * col), ~0u});
		b.w.push_back({(uint32_t) (VR + 1280 * row + 32 * col + 16), ~0u});
	}
	v.push_back(b);
	Case r{"copy 32 px, forward, XOR (read-modify-write)", 16, 2, [] { wr(MODE, 7); wr(ROP, 6); wr(PM, ~0u); wr(SHIFT, 0); }, {}};
	for (int i = 0; i < N; i++) {
		uint32_t row = i / 40, col = i % 40;
		r.w.push_back({(uint32_t) (VR + 0x100000 + 1280 * row + 32 * col), ~0u});
		r.w.push_back({(uint32_t) (VR + 0x40000 + 1280 * row + 32 * col), ~0u});
	}
	v.push_back(r);
	Case l{"line 16 px, horizontal", 16, 2, [] { wr(MODE, 6); wr(ROP, 3); wr(PM, ~0u); wr(B1, 1u << 16); wr(B2, 1u << 16); wr(B3, 0); wr(ADDR, VR); }, {}};
	for (int i = 0; i < N; i++) l.w.push_back({BCONT, 0xffff});
	v.push_back(l);
	// x11perf -copywinwin500 style: 500-pixel rows (here 64 of them), source
	// and destination unaligned to each other, as copy_span does it.
	static std::vector<Wr> *rec;
	Case cw{"copy 500 px rows, unaligned (x11perf copy)", 0, 2, [] {}, {}};
	rec = &cw.w;
	for (int row = 0; row < 64; row++)
		copy_span(0x100000 + 1280 * row + 13, 1280 * (row + 100) + 702, 500, false,
		          [](uint32_t a, uint32_t d) { rec->push_back({a, d}); });
	cw.total = 64 * 500;
	v.push_back(cw);
	// x11perf -seg10 style: unconnected 10-pixel lines in 8 directions, each
	// BRES1-3, the address and START; the figure is thousands of lines/s.
	Case sg{"10-px lines, 8 directions (K lines/s)", 0, 2, [] { wr(MODE, 6); wr(ROP, 3); wr(PM, ~0u); }, {}};
	static const int dir[8][2] = { {9, 2}, {2, 9}, {-2, 9}, {-9, 2}, {-9, -2}, {-2, -9}, {2, -9}, {9, -2} };
	for (int i = 0; i < 512; i++) {
		int dx = dir[i & 7][0], dy = dir[i & 7][1], adx = abs(dx), ady = abs(dy);
		int sx = dx < 0 ? -1 : 1, sy = dy < 0 ? -1280 : 1280;
		int major = std::max(adx, ady), minor = std::min(adx, ady);
		int amaj = adx >= ady ? sx : sy, amin = adx >= ady ? sy : sx;
		uint32_t a = VR + 1280 * (20 + 24 * ((i / 8) % 40)) + 20 + 24 * (i / 320) + 3 * (i & 7);
		sg.w.push_back({B1, (uint32_t) (amaj & 0xffff) << 16 | minor});
		sg.w.push_back({B2, (uint32_t) ((amaj + amin) & 0xffff) << 16 | (major - minor)});
		sg.w.push_back({B3, (uint32_t) (2 * minor - major) << 14 | 10});
		sg.w.push_back({ADDR, a});
		sg.w.push_back({START, 0xffff});
	}
	sg.total = 512 * 1000.0;
	v.push_back(sg);
	return v;
}

static void mem_engine(unsigned lat) { busy_pct = 0; lat_max = 0; lat_base = lat - 2; tail_pct = 0; gap_pct = 0; }
// DDR3 shared with the HPS and the scaler: 10% of reads wait up to one more
// latency, 10% of beats after the first come late, BUSY on 5% of clocks.
static void mem_ddr3(unsigned lat) { busy_pct = 5; lat_max = 0; lat_base = lat - 2; tail_pct = 10; tail_max = lat; gap_pct = 10; }

static void t_perf() {
	int f0 = fails;
	std::vector<Case> cs = cases();
	static const unsigned lats[] = { 10, 16, 22, 32 };
	const int NL = 4, NC = 6;
	const bool t25 = tc_mhz > 20;   // 5000/200 TC: CPU at 25 MHz instead of 33.3
	const unsigned cn = 1, cd = t25 ? 4 : 3;
	std::vector<double> r(NL * cs.size() * NC);
	auto at = [&](int l, size_t c, int k) -> double & { return r[(l * cs.size() + c) * NC + k]; };
	fast = true;
	// engine alone: scan-out off, fixed latency
	wr(VALID, 0);
	for (int l = 0; l < NL; l++)
		for (size_t c = 0; c < cs.size(); c++) { mem_engine(lats[l]); at(l, c, 0) = run_case(cs[c], 0); }
	// with the 1280x1024 scan-out (option b) running throughout
	mem_ddr3(22);
	set_mode(1280, 1024, 0);
	for (uint64_t t0 = cyc; !top->de && cyc - t0 < 4000000;) { top->take = 1; tick(); }
	uint64_t c0 = cyc, b0 = scan_px;
	for (int l = 0; l < NL; l++)
		for (size_t c = 0; c < cs.size(); c++) {
			mem_ddr3(lats[l]);
			at(l, c, 1) = run_case(cs[c], 0);
			at(l, c, 2) = run_case(cs[c], 1, cn, cd, false);
			at(l, c, 3) = run_case(cs[c], 1, 1, 2, false);
			at(l, c, 4) = run_case(cs[c], 1, cn, cd, true);
			at(l, c, 5) = run_case(cs[c], 1, 1, 2, true);
		}
	double scan_mbs = (double) (scan_px - b0) / ((double) (cyc - c0) / 100.0);
	wr(VALID, 0);
	printf("perf, %s speed, %.1f MHz TC, MB/s at 100 MHz. engine: requester never waits, fixed\n"
	       "latency, no scan-out. Others: DDR3 model with contention, 1280x1024 scan-out running\n"
	       "(%.1f MB/s of pixels over the run); ddr3: requester never waits; cpuNN: CPU stores at\n"
	       "NN MHz; tc: with the TURBOchannel write time (see cpu_run)\n",
	       speed_name, tc_mhz, scan_mbs);
	for (int l = 0; l < NL; l++) {
		printf("read latency %u clocks:\n", lats[l]);
		printf("  %-46s %7s %7s %7s %7s %8s %8s\n", "", "engine", "ddr3", t25 ? "cpu25" : "cpu33", "cpu50",
		       t25 ? "cpu25tc" : "cpu33tc", "cpu50tc");
		for (size_t c = 0; c < cs.size(); c++)
			printf("  %-46s %7.1f %7.1f %7.1f %7.1f %8.1f %8.1f\n", cs[c].name, at(l, c, 0), at(l, c, 1),
			       at(l, c, 2), at(l, c, 3), at(l, c, 4), at(l, c, 5));
	}
	if (n_ufr()) { fails++; printf("FAIL scan-out FIFO underrun during perf\n"); }
	if (scan_mbs < 20) { fails++; printf("FAIL scan-out not running during perf\n"); }
	fast = false; busy_pct = 25; lat_max = 24; lat_base = 0; tail_pct = 0; gap_pct = 25;
	result("perf: throughput table, scan-out without underrun", f0);
}

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	unsigned seed = 1, ops = 20000;
	std::vector<uint8_t> img;
	const char *ppm = nullptr;
	bool full = false, perf = false, speed_fast = false, sfb25 = false, tc25 = false, native = false;
	for (int i = 1; i < argc; i++) {
		if (!strncmp(argv[i], "+seed=", 6)) seed = atoi(argv[i] + 6);
		else if (!strncmp(argv[i], "+ops=", 5)) ops = atoi(argv[i] + 5);
		else if (!strncmp(argv[i], "+ppm=", 5)) ppm = argv[i] + 5;
		else if (!strcmp(argv[i], "+full")) full = true;
		else if (!strcmp(argv[i], "+perf")) perf = true;
		else if (!strcmp(argv[i], "+fast")) speed_fast = true;
		else if (!strcmp(argv[i], "+sfb25")) sfb25 = true;
		else if (!strcmp(argv[i], "+tc25")) tc25 = true;
		else if (!strcmp(argv[i], "+native")) { native = true; pix_mhz = 130.808; }
		else if (!strncmp(argv[i], "+pix=", 5)) pix_mhz = atof(argv[i] + 5);
		else if (!strncmp(argv[i], "+rom=", 5)) {
			FILE *f = fopen(argv[i] + 5, "rb");
			if (!f) { printf("FAIL cannot open %s\n", argv[i] + 5); return 1; }
			int ch;
			while ((ch = fgetc(f)) != EOF) img.push_back(ch);
			fclose(f);
		}
	}
	if (img.empty()) {         // a stand-in with a header in the same place
		img.resize(0x20000);
		std::mt19937 r(7);
		for (auto &b : img) b = r();
		memcpy(&img[0xf8], "\x01\x04\x10\x01\x55\x00\xaa\xff" "V1.1    DEC     PMAGB-BATCF0", 36);
	}
	rng.seed(seed);
	top = new Vhx_slot;
	top->clk = 0; top->rst_n = 0; top->clr = 0; top->req = 0; top->take = 1; top->authentic = !speed_fast;
	top->pace_2x = sfb25;
	top->tc_2x = tc25;
	top->cx = 0;
	top->native = native;
	top->clk_pix = 0;
	speed_name = speed_fast ? "Fast" : sfb25 ? "Authentic (25 MHz SFB)" : "Authentic";
	top->eval();
	for (int i = 0; i < 8; i++) tick();
	for (uint32_t w = 0; w < ROM_WBASE; w++) mem[w] = (uint64_t) rng() << 32 | rng();
	top->rst_n = 1;
	t_poweron(cyc);
	fill_vram(seed * 77 + 1);
	t_regs();
	t_simple();
	t_stipple();
	t_lines();
	t_copy();
	t_rom(img);
	t_bt459();
	t_clocks();
	if (tc25 && tc_mhz < 20) { fails++; printf("FAIL +tc25: TCCLK counts 12.5 MHz\n"); }
	t_irq();
	t_video(false, nullptr);
	t_raster(native);
	t_sense();
	if (full) t_video(true, ppm);
	t_reset();
	t_video(false, nullptr);
	t_random(ops);
	if (perf) { t_perf(); vram_cmp("perf"); }
	printf("memory: %llu reads (%llu beats), %llu writes in %llu clocks\n",
	       (unsigned long long) mem_reads, (unsigned long long) mem_rbeats,
	       (unsigned long long) mem_writes, (unsigned long long) cyc);
	printf("%s hx bench seed %u, %s, %.1f MHz TC (%d mismatches)\n", fails ? "FAIL" : "PASS", seed,
	       speed_name, tc_mhz, fails);
	delete top;
	return fails ? 1 : 0;
}
