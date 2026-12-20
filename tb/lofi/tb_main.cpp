// LoFi bench (top tb_lofi: lofi_slot and its SRAM): the AudioFile server's
// register sequence (driver probe, server init, mailbox, DSP start,
// codec_init for both codecs), then hifi and codec samples through the
// rings, checked at the audio outputs and in the SRAM.
// With LOFI_DSP (top tb_lofi_dsp: lofi_slot_dsp) the server loads its DSP
// firmware (main.lod, path in the LOFI_LOD environment variable) into the
// SRAM as dspld.c does, and the DSP56001 runs it.
// With LOFI_CARD as well (top tb_lofi_card: lofi_card) the same from the
// 100 MHz slot side through the clock crossing, the card at 26.67 MHz (the
// two clocks of one 800 MHz grid, the card's phase from +phase=<0-29>);
// the option ROM is the slot side's, loadable.
#ifdef LOFI_CARD
#include "Vtb_lofi_card.h"
typedef Vtb_lofi_card Vtop;
#elif defined(LOFI_DSP)
#include "Vtb_lofi_dsp.h"
typedef Vtb_lofi_dsp Vtop;
#else
#include "Vtb_lofi.h"
typedef Vtb_lofi Vtop;
#endif
#include "verilated.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <utility>
#include <vector>

static Vtop *top;
static uint64_t cyc;
static int fails;
#ifdef LOFI_CARD
static const double CLK_HZ = 100e6;
#elif defined(LOFI_DSP)
static const double CLK_HZ = 27e6;
#else
static const double CLK_HZ = 4e6;
#endif

struct Smp { uint64_t t; int16_t l, r; };
static std::vector<Smp> outs;     // audio output changes
static bool mack_d;

#ifdef LOFI_CARD
// 800 MHz grid: clk 8 steps a period, clk_card 30.
static uint64_t tu;
static unsigned phase;
static void step_to(uint64_t end) {
	while (tu < end) {
		tu++;
		uint8_t c = (tu % 8) < 4, k = ((tu + phase) % 30) < 15;
		if (c != top->clk || k != top->clk_card) { top->clk = c; top->clk_card = k; top->eval(); }
	}
}
#endif

static void tick() {
#ifdef LOFI_CARD
	step_to((tu / 8 + 1) * 8);           // the rising edge of clk
	cyc++;
	step_to(tu + 4);
#else
	top->clk = 1; top->eval();
	cyc++;
	top->clk = 0; top->eval();
#endif
	int16_t l = (int16_t) top->audio_l, r = (int16_t) top->audio_r;
	if (outs.empty() || outs.back().l != l || outs.back().r != r) outs.push_back({cyc, l, r});
#ifndef LOFI_DSP
	if (mack_d && top->m_req) { fails++; printf("FAIL SRAM request in the clock after ack\n"); }
	mack_d = top->m_ack;
#endif
}

static void wait(uint64_t n) { while (n--) tick(); }
static void wait_us(double us) { wait((uint64_t) (us * CLK_HZ / 1e6)); }

static void check(bool ok, const char *what, uint32_t got, uint32_t exp) {
	if (ok) return;
	if (++fails <= 30) printf("MISMATCH %s: got %08x exp %08x (cycle %llu)\n", what, got, exp,
	                          (unsigned long long) cyc);
}

// ---------------------------------------------------------------- slot port
static uint32_t access(bool we, uint32_t a, uint32_t d) {
	top->req = 1; top->we = we; top->addr = (a & 0xffffff) >> 2; top->be = 15; top->wdata = d;
	top->take = 1;
	uint32_t rd = 0;
	for (unsigned n = 0;; n++) {
		bool xfer = top->ack;
		if (xfer) rd = top->rdata;
		tick();
		if (xfer) break;
		if (n > 10000) { printf("FAIL port timeout @%06x\n", a); exit(1); }
	}
	top->req = 0;
	tick();
	return rd;
}
static void w(uint32_t a, uint32_t d) { access(true, a, d); }
static uint32_t r(uint32_t a) { return access(false, a, 0); }

static const uint32_t CSR = 0xFA000, SRAM = 0x80000;
static void csr_w(uint32_t v) { w(CSR, v); }
static uint32_t csr_r() { return r(CSR); }
static uint32_t isr() { return r(0x41000 + 0x200 * 2) & 0xff; }
static void sram_w(uint32_t i, uint32_t v) { w(SRAM + 4 * i, v << 8); }
static uint32_t sram_r(uint32_t i) {
	uint32_t v = r(SRAM + 4 * i);
	check((v & 0xff) == 0, "SRAM bits 7:0", v, v & ~0xffu);
	return v >> 8;
}

#ifdef LOFI_DSP
// dspld.c: _DATA records to the SRAM, the address once less 0x8000 above
// 0x8000, whatever the memory space.
static int load_lod(const char *path) {
	FILE *f = fopen(path, "r");
	if (!f) { printf("FAIL cannot read %s (LOFI_LOD; scripts/get_lofi_lod.sh)\n", path); exit(1); }
	char tok[256];
	int lda = -1, n = 0;
	bool data = false;
	while (fscanf(f, "%255s", tok) == 1) {
		if (tok[0] == '_') {
			data = !strcmp(tok, "_DATA");
			if (data) {
				if (fscanf(f, "%255s", tok) != 1 || fscanf(f, "%x", &lda) != 1) break;
			} else if (!strcmp(tok, "_START") || !strcmp(tok, "_COMMENT")) {
				int c;
				while ((c = fgetc(f)) != EOF && c != '\n') ;
			}
			continue;
		}
		if (!data) continue;
		unsigned v;
		sscanf(tok, "%x", &v);
		if (lda > 0x8000) lda -= 0x8000;
		sram_w(lda, v & 0xFFFFFF);
		lda++; n++;
	}
	fclose(f);
	return n;
}
#endif

// ---------------------------------------------------------------- codec (AF codec.c)
static uint32_t cbase(int ps) { return ps ? 0xFE020 : 0xFE000; }
static uint8_t cr1(int ps, int reg) {
	w(cbase(ps), reg << 8); csr_r();
	return (r(cbase(ps) + 4) >> 8) & 0xff;
}
static void cr2(int ps, int reg, uint8_t *a, uint8_t *b) {
	w(cbase(ps), reg << 8); csr_r();
	*a = (r(cbase(ps) + 4) >> 8) & 0xff; csr_r();
	*b = (r(cbase(ps) + 4) >> 8) & 0xff;
}
static void cw1(int ps, int reg, uint8_t d) {
	w(cbase(ps), reg << 8); csr_r(); w(cbase(ps) + 4, d << 8);
}
static void cw2(int ps, int reg, uint8_t a, uint8_t b) {
	w(cbase(ps), reg << 8); csr_r(); w(cbase(ps) + 4, a << 8); csr_r(); w(cbase(ps) + 4, b << 8);
}

// What the codec should hold, by register code: the bytes written.
static std::map<int, std::vector<uint8_t>> shadow[2];
static void expect_rd(int ps, int reg, uint8_t got, int i) {
	auto it = shadow[ps].find(reg);
	uint8_t exp = it == shadow[ps].end() || i >= (int) it->second.size() ? 0 : it->second[i];
	char what[48]; snprintf(what, sizeof what, "codec%d reg %02x byte %d", ps, reg, i);
	check(got == exp, what, got, exp);
}
static uint8_t c_read1(int ps, int reg) { uint8_t v = cr1(ps, reg); expect_rd(ps, reg, v, 0); return v; }
static void c_read2(int ps, int reg) {
	uint8_t a, b; cr2(ps, reg, &a, &b); expect_rd(ps, reg, a, 0); expect_rd(ps, reg, b, 1);
}
static void c_write1(int ps, int reg, uint8_t d) { cw1(ps, reg, d); shadow[ps][reg] = {d}; }
static void c_write2(int ps, int reg, uint8_t a, uint8_t b) { cw2(ps, reg, a, b); shadow[ps][reg] = {a, b}; }
static void c_gain(int ps, int reg, uint8_t lsb, uint8_t msb, uint8_t mmr1bit) {
	c_read2(ps, reg);
	c_write2(ps, reg, lsb, msb);
	uint8_t d = c_read1(ps, 0x69);
	c_write1(ps, 0x69, d | mmr1bit);
}

static void codec_init(int ps) {
	csr_w(0x21000000);
	c_write1(ps, 0x21, 0x01);
	c_write1(ps, 0x69, 0); c_write1(ps, 0x6A, 0); c_write1(ps, 0x6C, 0);
	uint8_t d = c_read1(ps, 0x6C); c_write1(ps, 0x6C, d & ~0x70);      // preamp 0 dB
	c_gain(ps, 0x63, 0x08, 0x08, 0x02);                                // GX 0 dB
	c_gain(ps, 0x66, 0x08, 0x90, 0x40);                                // STG -70 dB
	c_gain(ps, 0x64, 0x08, 0x08, 0x04);                                // GR 0 dB
	c_gain(ps, 0x65, 0x99, 0x00, 0x08);                                // GER 0 dB
	c_read2(ps, 0x68); c_write2(ps, 0x68, 0x10, 0x10);                  // ATGR 0 dB
	c_write1(ps, 0xC0, ps == 0 ? 0x07 : 0x02);
	c_write1(ps, 0x41, 0); c_write1(ps, 0x42, 0x34); c_write1(ps, 0x43, 0);
	c_write1(ps, 0x44, ps == 0 ? 0x08 : 0x00);
}

// ---------------------------------------------------------------- G.711
static int ulaw(uint8_t b) {
	uint8_t u = ~b;
	int t = (((u & 15) << 3) + 0x84) << ((u >> 4) & 7);
	return u & 0x80 ? 0x84 - t : t - 0x84;
}
static int16_t sat(int v) { return v > 32767 ? 32767 : v < -32768 ? -32768 : v; }

// The distinct values a channel takes from cycle t0 on.
static std::vector<int> seq(uint64_t t0, bool right) {
	std::vector<int> v;
	size_t i0 = 0;
	while (i0 + 1 < outs.size() && outs[i0 + 1].t <= t0) i0++;
	for (size_t i = i0; i < outs.size(); i++) {
		const Smp &s = outs[i];
		int x = right ? s.r : s.l;
		if (v.empty() || v.back() != x) v.push_back(x);
	}
	return v;
}
static void expect_seq(const char *what, const std::vector<int> &got, const std::vector<int> &exp) {
	bool ok = got == exp;
	if (!ok) {
		fails++;
		printf("MISMATCH %s:\n  got", what);
		for (int x : got) printf(" %d", x);
		printf("\n  exp");
		for (int x : exp) printf(" %d", x);
		printf("\n");
	}
}

// ---------------------------------------------------------------- codec audio
// A gain as the coefficient's four nibbles describe it, with its rounding:
// GR (nested) and GER (in a row).
static int sh(int v, int k) { return k & 8 ? -(v >> (k & 7)) : v >> (k & 7); }
static int gr_of(int x, int c) { int v = x; for (int i = 0; i < 4; i++) v = x + sh(v, c >> 4 * i & 15); return sat(v); }
static int ger_of(int v, int c) { for (int i = 0; i < 4; i++) v += sh(v, c >> 4 * i & 15); return sat(v); }
#ifdef LOFI_DSP
// The output for 8 kHz samples with silence around them: 48 kHz, filtered,
// on top of base; repeated values once, as seq.
static std::vector<int> smooth(const std::vector<int> &in, int base) {
	static std::vector<int> c;
	if (c.empty()) {
		FILE *f = fopen(LOFI_FIR, "r");
		c.resize(96);
		for (int i = 0; i < 48; i++) {
			int v = 0;
			if (!f || fscanf(f, "%x", &v) != 1) { printf("FAIL no filter coefficients\n"); exit(1); }
			c[i] = c[95 - i] = v & 0x4000 ? v - 0x8000 : v;
		}
		fclose(f);
	}
	std::vector<int> o = {base};
	for (int n = 0; n < (int) in.size() + 16; n++) for (int p = 0; p < 6; p++) {
		int64_t s = 8192;
		for (int k = 0; k < 16; k++) if (n - k >= 0 && n - k < (int) in.size()) s += (int64_t) c[6 * k + p] * in[n - k];
		int v = sat(base + sat((int) (s >> 14)));
		if (o.back() != v) o.push_back(v);
	}
	return o;
}
// The amplitude at f of the right channel over ms from now; the left one
// must be the same.
static double amp(double f, double ms) {
	uint64_t t0 = cyc;
	size_t i0 = outs.size() - 1;
	wait_us(ms * 1000);
	double re = 0, im = 0, w = 0;
	for (double t = t0; t < cyc; t += CLK_HZ / 48000) {
		while (i0 + 1 < outs.size() && outs[i0 + 1].t <= t) i0++;
		double h = 1 - cos(2 * M_PI * (t - t0) / (cyc - t0)), x = 2 * M_PI * f * t / CLK_HZ;
		re += h * outs[i0].r * cos(x); im += h * outs[i0].r * sin(x); w += h;
		if (outs[i0].l != outs[i0].r) check(false, "codec on both channels", outs[i0].l, outs[i0].r);
	}
	return 2 * hypot(re, im) / w;
}
static void level(const char *what, double a, double db, double tol = 0.5) {
	double v = a > 0 ? 20 * log10(a / 32124) : -200;
	if (db < -90 ? a > 3 : fabs(v - db) > tol) { fails++; printf("MISMATCH %s: %.1f dB, expected %.1f\n", what, v, db); }
}
// A 1 kHz tone into a codec's play ring, half of full scale, for ms.
static uint8_t ulaw_of(int v) {
	int best = 0, d = 1 << 30;
	for (int b = 0; b < 256; b++) if (abs(ulaw(b) - v) < d) { d = abs(ulaw(b) - v); best = b; }
	return best;
}
static void tone_ring(int ps, bool on, bool alaw = false) {
	for (int i = 0; i < 0x400; i++) {
		uint8_t b = on ? ulaw_of(lround(16062 * sin(2 * M_PI * i / 8))) : 0xFF;
		if (alaw) b = b & 0x80 ? 0xAA : 0x2A;                             // a square wave of the largest code
		sram_w((ps ? 0x1C00 : 0x1400) + i, 0xFFFF00 | b);
	}
}

// What AudioFile does with the codecs besides samples, heard at the output.
static void codec_sounds() {
	c_gain(0, 0x64, 0x08, 0x08, 0x04);                                    // GR back to 0 dB
	tone_ring(1, true); wait_us(2000);
	level("codec 1 is not heard", amp(1000, 10), -100);
	tone_ring(0, true); wait_us(2000);
	level("1 kHz", amp(1000, 10), -6);
	c_gain(0, 0x65, 0xDD, 0x40, 0x08); tone_ring(0, true); wait_us(2000);
	level("GER +6 dB", amp(1000, 10), 0);
	c_gain(0, 0x65, 0x99, 0x00, 0x08);
	// input mute leaves the output alone
	c_write1(0, 0x6C, 0x08); tone_ring(0, true); wait_us(2000);
	level("input muted", amp(1000, 10), -6);
	c_write1(0, 0x6C, 0x00);
	// R filter: h[0] about 1/4, the others nearly 0
	w(cbase(0), 0x62 << 8);
	for (int i = 0; i < 16; i++) w(cbase(0) + 4, (i == 1 ? 0x20 : i & 1 ? 0x70 : 0x08) << 8);
	c_write1(0, 0x69, 0x4E | 0x20); tone_ring(0, true); wait_us(3000);
	double fl = amp(1000, 10);
	double re = 0, im = 0;                                                // sum of h[k] at 1 kHz
	for (int k = 0; k < 8; k++) {
		int v0 = 1 << 15, v = v0, hh = k ? 0x7008 : 0x2008;
		for (int i = 0; i < 3; i++) v = v0 + sh(v, hh >> 4 * i & 15);
		double g = sh(v, hh >> 12) / 32768.;
		re += g * cos(2 * M_PI * k / 8); im += g * sin(2 * M_PI * k / 8);
	}
	level("R filter", fl, -6.02 + 20 * log10(hypot(re, im)));
	c_write1(0, 0x69, 0x4E);
	// A-law
	tone_ring(0, true, true); c_write1(0, 0x69, 0x4F); wait_us(2000);
	int pk = 0; size_t i0 = outs.size(); wait_us(5000);
	for (size_t i = i0; i < outs.size(); i++) pk = std::max<int>(pk, outs[i].r);
	check(pk >= 32256, "A-law full scale", pk, 32256);
	c_write1(0, 0x69, 0x4E); tone_ring(0, false); wait_us(3000);
	// codec_tone: the tone generator at 1 kHz, 0 and -18 dB, then the ringer
	c_write2(0, 0x67, 0x40, 0x40); c_write2(0, 0x68, 0x10, 0x10);
	c_write1(0, 0x6A, 0x08); wait_us(3000); double f = 8000. / (512 / 0x40 + 1); level("tone generator", amp(f, 10), 0, 1);
	c_write2(0, 0x68, 0x37, 0x37); wait_us(3000); level("tone generator -18 dB", amp(f, 10), -18, 1);
	c_write2(0, 0x68, 0x10, 0x10); c_write1(0, 0x6A, 0x10); wait_us(3000); level("ringer", amp(f, 10), 0, 1);
	// codec_dtmf: digit 5 through the side tone, GR off
	c_write1(0, 0x6A, 0x00); c_write2(0, 0x67, 0x63, 0xAB); c_write2(0, 0x68, 0x20, 0x20);
	c_gain(0, 0x66, 0x08, 0x08, 0x40); c_gain(0, 0x64, 0x08, 0x90, 0x04);
	c_write1(0, 0x6A, 0x04); wait_us(3000);
	level("DTMF 770 Hz", amp(64000. / (8192 / 0x63 + 1), 20), -6);
	level("DTMF 1336 Hz", amp(64000. / (8192 / 0xAB + 1), 20), -6);
	c_write1(0, 0x6A, 0x00); c_gain(0, 0x66, 0x08, 0x90, 0x40); c_gain(0, 0x64, 0x08, 0x08, 0x04);
	// codec_sringer: 1 kHz, a square wave of 0 dB
	c_write1(0, 0x6D, 0xF0); c_write1(0, 0x6E, 0x03); c_write1(0, 0x6C, 0x01); wait_us(3000);
	level("second ringer", amp(1000, 10), 20 * log10(4 / M_PI));
	c_write1(0, 0x6C, 0x00);
	// the multiplexer: nothing connected, then Bb again
	tone_ring(0, true); c_write1(0, 0x42, 0x00); wait_us(3000); level("MUX open", amp(1000, 10), -100);
	c_write1(0, 0x42, 0x34); tone_ring(0, true); wait_us(3000); level("MUX closed", amp(1000, 10), -6);
	// A host busy with both codecs in the frame interrupt: no byte is lost
	tone_ring(0, true);
	uint32_t c0 = sram_r(0x201);
	uint64_t t0 = cyc;
	while (cyc - t0 < CLK_HZ / 100) { c_read1(0, 0x44); c_read1(1, 0x44); c_read1(0, 0x69); }
	uint32_t d = sram_r(0x201) - c0;
	check(d >= 79 && d <= 82, "codec frames under host load", d, 80);
	tone_ring(0, true); t0 = cyc; size_t i1 = outs.size();
	while (cyc - t0 < CLK_HZ / 100) c_read1(0, 0x44);
	int hi = 0;
	for (size_t i = i1; i < outs.size(); i++) hi = std::max<int>(hi, outs[i].r);
	check(hi > 15500 && hi < 16700, "1 kHz peak under host load", hi, 16062);
	tone_ring(0, false); tone_ring(1, false); wait_us(3000);
}
#endif

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	top = new Vtop;
#ifdef LOFI_CARD
	for (int i = 1; i < argc; i++) if (!strncmp(argv[i], "+phase=", 7)) phase = atoi(argv[i] + 7) % 30;
	printf("card clock phase %u/30\n", phase);
	top->rst_n = 0; wait(32); top->rst_n = 1; wait(32);
	// The ROM loader: a byte past the image, read back through the slot.
	top->ld_load = 1; top->ld_addr = 0x700; top->ld_data = 0x5A; top->ld_wr = 1; tick();
	top->ld_wr = 0; top->ld_load = 0; tick();
	check(r(0x1C00) == 0x5A, "loaded ROM byte", r(0x1C00), 0x5A);
	check(r(0x21C00) == 0x5A, "loaded ROM byte, second copy", r(0x21C00), 0x5A);
#else
	top->rst_n = 0; wait(8); top->rst_n = 1; wait(4);
#endif

	// Option ROM header.
	static const uint8_t hdr[4] = {1, 4, 4, 1}, pat[4] = {0x55, 0, 0xAA, 0xFF};
	for (int i = 0; i < 4; i++) {
		check((r(0x3E0 + 4 * i) & 0xff) == hdr[i], "ROM header", r(0x3E0 + 4 * i), hdr[i]);
		check(r(0x3F0 + 4 * i) == pat[i], "ROM pattern", r(0x3F0 + 4 * i), pat[i]);
	}
	char name[9] = {0}, type[5] = {0};
	for (int i = 0; i < 8; i++) name[i] = r(0x440 + 4 * i) & 0xff;
	for (int i = 0; i < 4; i++) type[i] = r(0x20460 + 4 * i) & 0xff;    // second copy
	if (std::string(name) != "AV01B-AA" || std::string(type) != "TCF0") {
		fails++; printf("MISMATCH ROM name '%s' type '%s'\n", name, type);
	}
	check(r(0x300440) == 'A', "ROM in the slot's fourth MB", r(0x300440), 'A');

	// Driver probe.
	csr_w(0x30000000); csr_w(0x20000000); csr_w(0x10000000); csr_w(0x50000000);
	check(csr_r() == 0xC00C0000, "CSR after probe", csr_r(), 0xC00C0000);
	check(isr() == 0x06, "ISR in reset", isr(), 0x06);
	check(top->irq == 0, "irq", top->irq, 0);

	// Server init: CSR, DSP image (plain SRAM writes), mailbox.
	csr_w(0x10000000); csr_w(0x20000000); csr_w(0x30000000); csr_w(0x61000000);
#ifdef LOFI_DSP
	const char *lod = getenv("LOFI_LOD");
	int nw = load_lod(lod ? lod : "main.lod");
	printf("main.lod: %d words\n", nw);
	uint32_t lod_e000 = sram_r(0x6000);
#else
	for (int i = 0; i < 2; i++) sram_w(i, 0x0AF000 + i);
	for (int i = 0x08; i <= 0x7D; i++) sram_w(i, 0x0C0000 + i);
	for (int i = 0x6000; i <= 0x6016; i++) sram_w(i, 0x0D0000 + i);
#endif
	static const std::pair<int, uint32_t> mbx[] = {
		{0x208, 0}, {0x201, 0}, {0x20F, 4}, {0x210, 0x4100}, {0x211, 0x7B1F},
		{0x202, 0x1000}, {0x203, 0x3FF}, {0x204, 0x400}, {0x205, 0x1800}, {0x206, 0x3FF}, {0x207, 0x400},
		{0x209, 0x2000}, {0x20A, 0xFFF}, {0x20B, 0x1000}, {0x20C, 0x4000}, {0x20D, 0xFFF}, {0x20E, 0x1000}};
	for (auto &m : mbx) sram_w(m.first, m.second);
	for (auto &m : mbx) check(sram_r(m.first) == m.second, "mailbox", sram_r(m.first), m.second);
#ifdef LOFI_DSP
	check(lod_e000 == 0x0501BB, "P:E000 at SRAM 6000", lod_e000, 0x0501BB);
	check(sram_r(0x8008) == 0x0D0064, "P:0008 through SRAM 8008", sram_r(0x8008), 0x0D0064);
#else
	check(sram_r(0x6010) == 0x0D6010, "DSP image word", sram_r(0x6010), 0x0D6010);
#endif

#ifdef LOFI_DSP
	// The firmware plays whatever is in the codec rings: silence there, as
	// the server's buffer updates would write (the pump fills them itself).
	for (int i = 0; i < 0x400; i++) { sram_w(0x1400 + i, 0xFFFFFF); sram_w(0x1C00 + i, 0xFFFFFF); }
#endif
	// DSP start: EA, ED, wait for HF2.
	csr_w(0x21000000);
	csr_w(0x31000000);
	uint64_t t0 = cyc;
	while (!(isr() & 0x08)) if (cyc - t0 > (uint64_t) (0.025 * CLK_HZ)) { printf("FAIL no HF2\n"); return 1; }
	printf("HF2 after %.0f us\n", (cyc - t0) * 1e6 / CLK_HZ);
	check(isr() == 0x1E, "ISR running", isr(), 0x1E);
	uint32_t h0 = sram_r(0x208);
	wait_us(10000);
	uint32_t h1 = sram_r(0x208);
	int dh = (int) ((h1 - h0) & 0xFFFFFF);
	printf("hifi_time %u -> %u (%d frames in 10 ms)\n", h0, h1, dh);
	check(dh >= 439 && dh <= 443, "hifi frames in 10 ms", dh, 441);
	csr_r();
	csr_w(0x52000000);
#ifndef LOFI_DSP
	// (the pump's start-up fill; AudioFile's firmware leaves the rings)
	check(sram_r(0x1000 + 0x400 + 5) == 0xFFFFFF, "codec 0 play ring filled", sram_r(0x1400 + 5), 0xFFFFFF);
	check(sram_r(0x1800 + 0x400 + 0x3FF) == 0xFFFFFF, "codec 1 play ring filled", sram_r(0x1BFF), 0xFFFFFF);
	check(sram_r(0x1800 + 0x800) == 0, "past codec 1 play ring", sram_r(0x2000), 0);
#endif

	// codec_init, secondary then primary; read everything back.
	codec_init(1);
	codec_init(0);
	for (int ps = 0; ps < 2; ps++) {
		for (auto &e : shadow[ps]) {
			if (e.second.size() == 1) c_read1(ps, e.first);
			else c_read2(ps, e.first);
		}
		uint8_t m[4];
		w(cbase(ps), 0x45 << 8);
		for (int i = 0; i < 4; i++) m[i] = (r(cbase(ps) + 4) >> 8) & 0xff;
		for (int i = 0; i < 4; i++) expect_rd(ps, 0x41 + i, m[i], 0);
	}
	static const uint8_t xf[16] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16};
	w(cbase(0), 0x61 << 8);
	for (int i = 0; i < 16; i++) w(cbase(0) + 4, xf[i] << 8);
	w(cbase(0), 0x6B << 8);                        // X, R, GX, GR, GER, STG, FTGR, ATGR, MMR1, MMR2
	std::vector<uint8_t> seqb;
	for (int i = 0; i < 46; i++) seqb.push_back((r(cbase(0) + 4) >> 8) & 0xff);
	for (int i = 0; i < 16; i++) check(seqb[i] == xf[i], "X via 6B", seqb[i], xf[i]);
	check(seqb[32] == 0x08 && seqb[33] == 0x08, "GX via 6B", seqb[32] << 8 | seqb[33], 0x0808);
	check(seqb[36] == 0x99 && seqb[37] == 0x00, "GER via 6B", seqb[36] << 8 | seqb[37], 0x9900);
	check(seqb[44] == 0x4E, "MMR1 via 6B", seqb[44], 0x4E);
	check((r(cbase(0) + 4) >> 8) == 0, "DR past the sequence", 0, 0);
	uint32_t c = csr_r();
	check(c == 0xD00D4000, "CSR running", c, 0xD00D4000);

	// Codec frames: 8 kHz.
	uint32_t c0 = sram_r(0x201);
	wait_us(10000);
	uint32_t c1 = sram_r(0x201);
	printf("codec_time %u -> %u (%u frames in 10 ms)\n", c0, c1, c1 - c0);
	check(c1 - c0 >= 79 && c1 - c0 <= 81, "codec frames in 10 ms", c1 - c0, 80);

	// Hifi play: ten samples each side, ahead of the pointer.
	uint32_t T = sram_r(0x208);
	uint32_t i0 = (T + 40) & 0xFFF;
	for (int i = 0; i < 10; i++) {
		uint32_t k = (i0 + i) & 0xFFF;
		sram_w(0x2000 + k, 0xABCDEF);                                    // record slot
		sram_w(0x3000 + k, ((1000 * (i + 1)) & 0xFFFF) << 8);
		sram_w(0x5000 + k, ((-500 * (i + 1)) & 0xFFFF) << 8 | 0x5A);
	}
	uint64_t ts = cyc;
	wait_us(3000);
	std::vector<int> el = {0}, er = {0};
	for (int i = 0; i < 10; i++) { el.push_back(1000 * (i + 1)); er.push_back(-500 * (i + 1)); }
	el.push_back(0); er.push_back(0);
	expect_seq("hifi left", seq(ts, false), el);
	expect_seq("hifi right", seq(ts, true), er);
	for (int i = 0; i < 10; i++) {
		uint32_t k = (i0 + i) & 0xFFF;
		check(sram_r(0x3000 + k) == 0, "hifi left slot zeroed", sram_r(0x3000 + k), 0);
		check(sram_r(0x5000 + k) == 0, "hifi right slot zeroed", sram_r(0x5000 + k), 0);
		check(sram_r(0x2000 + k) == 0, "hifi record slot", sram_r(0x2000 + k), 0);
	}

	// Codec play: four mu-law bytes on codec 0, one on codec 1; hifi left
	// at 20000 meanwhile (the sum clamps).
	static const uint8_t ub[4] = {0x80, 0x00, 0xA0, 0x35};
	uint32_t C = sram_r(0x201);
	uint32_t j0 = (C + 6) & 0x3FF;
	T = sram_r(0x208);
	for (int i = 0; i < 400; i++) sram_w(0x3000 + ((T + 20 + i) & 0xFFF), 20000 << 8);
	for (int i = 0; i < 4; i++) {
		sram_w(0x1000 + ((j0 + i) & 0x3FF), 0x123400 | 0);
		sram_w(0x1400 + ((j0 + i) & 0x3FF), 0x00AA00 | ub[i]);
	}
	sram_w(0x1800 + j0, 0x777777);
	sram_w(0x1C00 + j0, 0x000011);
	ts = cyc;
	wait_us(6000);
#ifdef LOFI_DSP
	std::vector<int> cv;
	for (int i = 0; i < 4; i++) cv.push_back(ger_of(gr_of(ulaw(ub[i]), 0x0808), 0x0099));
	std::vector<int> cr = smooth(cv, 0), cl = smooth(cv, 20000);
#else
	std::vector<int> cr = {0}, cl = {20000};
	for (int i = 0; i < 4; i++) { cr.push_back(ulaw(ub[i])); cl.push_back(sat(20000 + ulaw(ub[i]))); }
	cr.push_back(0); cl.push_back(20000);
#endif
	auto gl = seq(ts, false);
	if (!gl.empty() && gl[0] == 0) gl.erase(gl.begin());                 // before the 20000s
	if (!gl.empty() && gl.back() == 0) gl.pop_back();                     // after them
	expect_seq("codec right", seq(ts, true), cr);
	expect_seq("codec + hifi left", gl, cl);
	for (int i = 0; i < 4; i++) {
		uint32_t k = (j0 + i) & 0x3FF;
		check(sram_r(0x1400 + k) == 0xFFFFFF, "codec 0 play slot backfilled", sram_r(0x1400 + k), 0xFFFFFF);
		check(sram_r(0x1000 + k) == 0xFF, "codec 0 record slot", sram_r(0x1000 + k), 0xFF);
	}
	check(sram_r(0x1C00 + j0) == 0xFFFFFF, "codec 1 play slot backfilled", sram_r(0x1C00 + j0), 0xFFFFFF);
	check(sram_r(0x1800 + j0) == 0xFF, "codec 1 record slot", sram_r(0x1800 + j0), 0xFF);

	// GR -6 dB on codec 0 scales the codec term.
	c_gain(0, 0x64, 0x91, 0x9F, 0x04);
	C = sram_r(0x201);
	j0 = (C + 6) & 0x3FF;
	sram_w(0x1400 + j0, 0x80);
	ts = cyc;
	wait_us(4000);
#ifdef LOFI_DSP
	int g6 = gr_of(ulaw(0x80), 0x9F91);
	check(abs(g6 - 16100) < 200, "-6 dB", g6, 16100);
	expect_seq("codec right at -6 dB", seq(ts, true), smooth({ger_of(g6, 0x0099)}, 0));
	codec_sounds();
#else
	int g6 = (int) (((int64_t) ulaw(0x80) * 16423) >> 15);
	expect_seq("codec right at -6 dB", seq(ts, true), {0, g6, 0});
#endif

	// Frame interrupt: EF set, DSP stopped; codec 0's IR and CSR bit 30.
	csr_w(0x51000000);                                                    // IE: EF
	csr_w(0x30000000);                                                    // ED = 0
	check(isr() == 0x06, "ISR after ED=0", isr(), 0x06);
	wait_us(300);
	check(top->irq == 1, "irq with EF", top->irq, 1);
	c = csr_r();
	check((c & 0x40000000) == 0, "CSR codec 0 interrupt", c, c & ~0x40000000u);
	uint32_t ir = (r(cbase(0)) >> 8) & 0xff;
	check(ir == 0x10, "codec 0 IR", ir, 0x10);
	c = csr_r();
	check((c & 0x40000000) != 0, "CSR codec 0 interrupt after IR read", c, c | 0x40000000u);
	uint32_t hs = sram_r(0x208);
	wait_us(1000);
	check(sram_r(0x208) == hs, "hifi_time stopped", sram_r(0x208), hs);
#ifdef LOFI_DSP
	// The server's next open: ED again restarts the firmware.
	csr_w(0x31000000);
	t0 = cyc;
	while (!(isr() & 0x08)) if (cyc - t0 > (uint64_t) (0.025 * CLK_HZ)) { printf("FAIL no HF2 after restart\n"); return 1; }
	hs = sram_r(0x208);
	wait_us(1000);
	dh = (int) ((sram_r(0x208) - hs) & 0xFFFFFF);
	check(dh >= 43 && dh <= 45, "hifi frames in 1 ms after restart", dh, 44);
	csr_w(0x30000000);
#endif
	csr_w(0x50000000);
	csr_w(0x20000000);
#ifdef LOFI_DSP
	// EA low: the codecs' registers as after a reset, the gains kept.
	for (int ps = 0; ps < 2; ps++) {
		check(cr1(ps, 0x21) == 0, "INIT after EA low", cr1(ps, 0x21), 0);
		csr_w(0x21000000);
		check(cr1(ps, 0x44) == 0, "MCR4 after EA low", cr1(ps, 0x44), 0);
		check(cr1(ps, 0xC0) == 1, "PPCR1 after EA low", cr1(ps, 0xC0), 1);
		check(cr1(ps, 0x63) == 8, "GX after EA low", cr1(ps, 0x63), 8);
		csr_w(0x20000000);
	}
#endif
	check(csr_r() == 0xC00C0000, "CSR after close", csr_r(), 0xC00C0000);

	printf("%s lofi bench (%llu cycles, %d mismatches)\n", fails ? "FAIL" : "PASS",
	       (unsigned long long) cyc, fails);
	top->final();
	delete top;
	return fails ? 1 : 0;
}
