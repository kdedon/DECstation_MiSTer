// LANCE bench: kmin_ioasic (registers through the slot port, the LANCE and
// its DMA mapping) against a C++ main memory and network.
//
// The memory answers dma_* after a random 1-8 clocks; the network side
// takes transmitted bytes with random backpressure and sends frames with
// random gaps. Rings, the initialisation block and buffers are set up in
// memory through an independent model of the IOASIC mapping (single words
// at 2A, buffer bytes in 16-byte bursts from the buffer start at twice
// their LANCE address). Checks: register behaviour, initialisation, internal
// loopback (FCS appended, message count), misaligned and chained buffers on
// both sides, frames to and from the network, the receive filter (PADR,
// broadcast, LADRF multicast, PROM), MISS, BUFF, a bad FCS under DTCR,
// collisions, interrupts through SIR/SIMR, TDMD and the transmit poll, DMA
// disabled (MERR), a frame under way at STOP dropped, short frames padded,
// transmit frames cut by reset, STOP or an underflow dropped, an underflow's
// BUFF, UFLO, ERR and TINT, a cut loopback frame never with a good FCS,
// STOP and reset on every clock of a short frame, the next descriptor read
// before one is handed back, BABL past 1518 bytes, a frame received across
// STOP and INIT never delivered. Prints PASS or FAIL.
#include "Vkmin_ioasic.h"
#include "Vkmin_ioasic___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <random>
#include <string>
#include <vector>

typedef uint32_t u32;
typedef uint16_t u16;
typedef uint8_t u8;

static Vkmin_ioasic *top;
static uint64_t cyc;
static std::mt19937 rng(1);
static int fails;

#define CHECK(c, ...) do { if (!(c)) { printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); fails++; } } while (0)

// ---------------------------------------------------------------- memory
static std::vector<u32> mem(1 << 23);  // 32 MB
static int mem_wait = -1;
static uint64_t mem_words;
static int init_reads;                  // of the first word of the initialisation block
static uint64_t tmd1_w, tmd3_w;         // clock of the last write to TMD1, TMD3 of descriptor 0
static uint64_t tmd1_w0, ntmd1_r;       // the first write to it, the last read of descriptor 1's TMD1
static int tmd1_n;                      // writes to it
static bool rxbuf_w;                    // a write into the receive buffers

static void mem_cycle() {
	top->dma_ack = 0;
	if (mem_wait < 0 && top->dma_req) mem_wait = 1 + rng() % 8;
	if (mem_wait > 0 && --mem_wait == 0) {
		u32 a = top->dma_pa & (mem.size() - 1);
		if (top->dma_we) {
			u32 m = 0;
			for (int i = 0; i < 4; i++) if (top->dma_be >> i & 1) m |= 0xffu << (8 * i);
			mem[a] = (mem[a] & ~m) | (top->dma_wdata & m);
			if (a == (0x00200000 + 2 * 0x202) >> 2) { tmd1_w = cyc; if (!tmd1_n++) tmd1_w0 = cyc; }
			if (a == (0x00200000 + 2 * 0x206) >> 2) tmd3_w = cyc;
			if (a >= (0x00200000 + 0x8000) >> 2 && a < (0x00200000 + 0x10000) >> 2) rxbuf_w = true;
		}
		else if (a == 0x00200000 >> 2) init_reads++;
		else if (a == (0x00200000 + 2 * 0x20A) >> 2) ntmd1_r = cyc;
		top->dma_rdata = mem[a];
		top->dma_ack = 1;
		mem_wait = -1;
		mem_words++;
	}
}

// ---------------------------------------------------------------- network
static std::deque<std::vector<u8>> rxq;      // frames to send to the LANCE
static std::vector<u8> rx_cur;
static size_t rx_pos;
static int rx_gap;
static std::vector<std::vector<u8>> txf;     // frames from the LANCE
static std::vector<u8> tx_cur;
static int tx_bp = 0;                        // backpressure: percent of clocks not ready

static void net_drive() {
	top->net_tx_ready = (int) (rng() % 100) >= tx_bp;
	if (rx_cur.empty() && !rxq.empty() && rx_gap-- <= 0) {
		rx_cur = rxq.front(); rxq.pop_front(); rx_pos = 0;
	}
	top->net_rx_valid = !rx_cur.empty() && rng() % 4 != 0;
	top->net_rx_data = rx_cur.empty() ? 0 : rx_cur[rx_pos];
	top->net_rx_last = !rx_cur.empty() && rx_pos + 1 == rx_cur.size();
}

static void net_sample() {
	if (top->net_tx_valid && top->net_tx_ready) {
		tx_cur.push_back(top->net_tx_data);
		if (top->net_tx_last) { txf.push_back(tx_cur); tx_cur.clear(); }
	}
	if (top->net_tx_abort) tx_cur.clear();      // as the ring drops a frame begun
	if (top->net_rx_valid && top->net_rx_ready) {
		if (++rx_pos == rx_cur.size()) { rx_cur.clear(); rx_gap = rng() % 20; }
	}
}

// ---------------------------------------------------------------- STOP or reset at a clock of a frame
// From the clock the engine leaves idle, wait d clocks, then write STOP or
// pull the LANCE reset. hit[] records, per byte offset, a STOP or the reset's
// first clock landing on the byte's clock, the sink not ready (1) or ready (2).
static int e_idle = -1, e_txo = -1;
static bool slot_busy;
static struct { int kind, d, ph, n; } cut;       // kind 1 STOP, 2 reset; ph 0 off
static int hit[2][2][16];

static void cut_drive() {
	auto *r = top->rootp;
	switch (cut.ph) {
	case 1: if (r->kmin_ioasic__DOT__u_lance__DOT__est != e_idle) { cut.ph = 2; cut.n = 0; rng.seed(7); } break;
	case 2:
		if (cut.n++ < cut.d || slot_busy) break;
		if (cut.kind == 2) { top->lance_rst_n = 0; cut.ph = 5; cut.n = 0; break; }
		top->req_i = 1; top->we_i = 1; top->addr_i = 0x0C0000 >> 2; top->be_i = 0xf; top->wdata_i = 4;   // RAP is 0
		cut.ph = 3;
		break;
	case 3: if (top->ack) cut.ph = 4; break;
	case 4: top->req_i = 0; cut.ph = 6; break;
	case 5: if (++cut.n == 20) { top->lance_rst_n = 1; cut.ph = 6; } break;
	}
}

static void cut_sample(int lp) {
	auto *r = top->rootp;
	if (top->net_tx_valid) e_txo = r->kmin_ioasic__DOT__u_lance__DOT__est;
	if (cut.ph < 2 || r->kmin_ioasic__DOT__u_lance__DOT__est != e_txo) return;
	int k = r->kmin_ioasic__DOT__u_lance__DOT__cnt;
	bool rdy = lp ? r->kmin_ioasic__DOT__u_lance__DOT__lb_ready : top->net_tx_ready;
	bool at = cut.kind == 1 ? r->kmin_ioasic__DOT__u_lance__DOT__stop : !r->kmin_ioasic__DOT__u_lance__DOT__reset_n;
	if (at && k < 16) hit[lp][cut.kind - 1][k] |= rdy ? 2 : 1;
}
static int cut_lp;

// an underflow's descriptor writes cut d clocks in by STOP (kind 1) or the
// LANCE's DMA turned off (kind 2); at: the state when the write lands
// (or, with t0 7, a collision's)
static struct { int kind, d, ph, n, at, t0 = 11; } uf;
static void uf_drive() {
	int e = top->rootp->kmin_ioasic__DOT__u_lance__DOT__est;
	switch (uf.ph) {
	case 1: if (e == uf.t0 || e == uf.t0 + 1) { uf.ph = 2; uf.n = 0; } break;
	case 2:
		if (uf.n++ < uf.d || slot_busy) break;
		top->req_i = 1; top->we_i = 1; top->be_i = 0xf;
		top->addr_i = uf.kind == 1 ? 0x0C0000 >> 2 : (0x040000 + 0x100) >> 2;
		top->wdata_i = uf.kind == 1 ? 4 : 0x00000f00;
		uf.ph = 3;
		break;
	case 3: if (top->ack) { uf.at = e; uf.ph = 4; } break;
	case 4: top->req_i = 0; uf.ph = 5; break;
	}
}

static void tick() {
	cut_drive();
	uf_drive();
	mem_cycle();
	net_drive();
	top->clk = 0; top->eval();
	cut_sample(cut_lp);
	net_sample();
	top->clk = 1; top->eval();
	cyc++;
}

// ---------------------------------------------------------------- slot port
static u32 slot(bool we, u32 off, u32 wd = 0) {
	slot_busy = true;
	top->req_i = 1; top->we_i = we; top->addr_i = off >> 2; top->be_i = 0xf; top->wdata_i = wd;
	int n = 0;
	do { tick(); } while (!top->ack && ++n < 100);
	CHECK(top->ack, "slot no ack %x", off);
	u32 r = top->rdata;
	tick();
	top->req_i = 0;
	tick();
	slot_busy = false;
	return r;
}
static const u32 IOA = 0x040000, LE = 0x0C0000;
static void ioa_w(u32 r, u32 v) { slot(true, IOA + r, v); }
static u32 ioa_r(u32 r) { return slot(false, IOA + r); }
static void csr_w(int n, u16 v) { slot(true, LE + 4, n); slot(true, LE, v); }
static u16 csr_r(int n) { slot(true, LE + 4, n); return slot(false, LE) & 0xffff; }

// ---------------------------------------------------------------- the LANCE's memory, as the IOASIC maps it
static const u32 BASE = 0x00200000;          // physical, 128 KB aligned
static u8 pb(u32 pa) { return mem[pa >> 2] >> (8 * (pa & 3)); }
static void pbw(u32 pa, u8 v) { u32 &w = mem[pa >> 2]; int s = 8 * (pa & 3); w = (w & ~(0xffu << s)) | (u32) v << s; }
static void lw16(u32 a, u16 v) { u32 pa = BASE + 2 * a; pbw(pa, v); pbw(pa + 1, v >> 8); }
static u16 lr16(u32 a) { u32 pa = BASE + 2 * a; return pb(pa) | pb(pa + 1) << 8; }
static u32 bufpa(u32 start, u32 a) { u32 rel = (a - start) & 0xffff; u32 c = (start + (rel & ~15u)) & 0xffff; return BASE + (a & 0xffff) + c; }
static void bufw(u32 start, const std::vector<u8> &d) { for (size_t i = 0; i < d.size(); i++) pbw(bufpa(start, start + i), d[i]); }
static std::vector<u8> bufr(u32 start, size_t n) { std::vector<u8> d; for (size_t i = 0; i < n; i++) d.push_back(pb(bufpa(start, start + i))); return d; }

static u32 crc32(const std::vector<u8> &d, size_t n) {
	u32 c = 0xffffffff;
	for (size_t i = 0; i < n; i++) { c ^= d[i]; for (int k = 0; k < 8; k++) c = c & 1 ? (c >> 1) ^ 0xedb88320 : c >> 1; }
	return c;
}
// a frame from the network under 60 bytes arrives padded with zeros
static std::vector<u8> padded(std::vector<u8> d) { if (d.size() < 60) d.resize(60, 0); return d; }
static std::vector<u8> with_fcs(std::vector<u8> d) { u32 f = ~crc32(d, d.size()); for (int i = 0; i < 4; i++) d.push_back(f >> (8 * i)); return d; }

// layout: init block at 0, rx ring at 0x100 (8 entries), tx ring at 0x200 (8)
static const u32 IB = 0x0000, RDR = 0x100, TDR = 0x200;
static const u8 MAC[6] = {0x08, 0x00, 0x2b, 0x17, 0x70, 0xea};
static u16 ladrf[4];

static void set_init(u16 mode, int rlog = 3, int tlog = 3) {
	lw16(IB + 0, mode);
	for (int i = 0; i < 3; i++) lw16(IB + 2 + 2 * i, MAC[2 * i] | MAC[2 * i + 1] << 8);
	for (int i = 0; i < 4; i++) lw16(IB + 8 + 2 * i, ladrf[i]);
	lw16(IB + 16, RDR); lw16(IB + 18, rlog << 13);
	lw16(IB + 20, TDR); lw16(IB + 22, tlog << 13);
}
static void rmd(int i, u32 buf, int len, bool own) {
	u32 d = RDR + 8 * i;
	lw16(d, buf & 0xffff); lw16(d + 2, (own ? 0x8000 : 0) | (buf >> 16 & 0xff));
	lw16(d + 4, 0xf000 | ((-len) & 0xfff)); lw16(d + 6, 0);
}
static void tmd(int i, u32 buf, int len, bool stp, bool enp, bool own = true) {
	u32 d = TDR + 8 * i;
	lw16(d, buf & 0xffff); lw16(d + 4, 0xf000 | ((-len) & 0xfff)); lw16(d + 6, 0);
	lw16(d + 2, (own ? 0x8000 : 0) | (stp ? 0x200 : 0) | (enp ? 0x100 : 0) | (buf >> 16 & 0xff));
}

static bool wait_csr0(u16 bits, int clocks = 200000) {
	for (int n = 0; n < clocks; n += 200) {
		if ((csr_r(0) & bits) == bits) return true;
		for (int i = 0; i < 200; i++) tick();
	}
	return false;
}

static std::vector<u8> pattern(size_t n, int seed, const u8 *dst = MAC) {
	std::vector<u8> d(n);
	for (size_t i = 0; i < n; i++) d[i] = (u8) (i * 7 + seed * 13 + (i >> 3));
	for (int i = 0; i < 6 && i < (int) n; i++) d[i] = dst[i];
	for (int i = 6; i < 12 && i < (int) n; i++) d[i] = MAC[i - 6];
	return d;
}

static void start(u16 mode) {
	csr_w(0, 4);
	set_init(mode);
	csr_w(1, IB & 0xffff); csr_w(2, IB >> 16);
	csr_w(0, 0x0001);
	CHECK(wait_csr0(0x0100), "no IDON, csr0 %04x", csr_r(0));
	csr_w(0, 0x0100 | 0x0002 | 0x0040);   // clear IDON, STRT, INEA
}

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	top = new Vkmin_ioasic;
	top->rst_n = 0; top->take = 1; top->timeout_irq = 0; top->lance_rst_n = 1;
	top->scc0_rxd = 3; top->scc1_rxd = 3;
	for (int i = 0; i < 8; i++) tick();
	top->rst_n = 1;
	tick();
	e_idle = top->rootp->kmin_ioasic__DOT__u_lance__DOT__est;   // held in reset

	// ---------------------------------------------------- registers
	CHECK(csr_r(0) == 0x0004, "csr0 in reset %04x", csr_r(0));   // LANCE held (CSR bit 8)
	ioa_w(0x100, 0x00010f00);                    // resets off, LANCE DMA on
	ioa_w(0x020, BASE << 3);
	ioa_w(0x120, 0x100);                         // SIMR: LANCE
	CHECK(ioa_r(0x020) == BASE << 3, "dma pointer reads %08x", ioa_r(0x020));
	CHECK(csr_r(0) == 0x0004, "csr0 after reset %04x", csr_r(0));
	csr_w(1, 0xfffe); csr_w(2, 0x00ff); csr_w(3, 7);
	CHECK(csr_r(1) == 0xfffe && csr_r(2) == 0x00ff && csr_r(3) == 7, "csr1-3");
	csr_w(3, 0);
	slot(true, LE + 4, 2);
	CHECK((slot(false, LE + 4) & 3) == 2, "rap");

	// ---------------------------------------------------- initialisation
	set_init(0x0004 | 0x0040);                   // internal loopback
	csr_w(1, 0); csr_w(2, 0);
	csr_w(0, 0x0001);
	CHECK(wait_csr0(0x0100), "IDON");
	u16 c0 = csr_r(0);
	CHECK(c0 == 0x0181, "csr0 after INIT %04x", c0);
	CHECK(!top->irq, "irq without INEA");
	csr_w(0, 0x0040);
	for (int i = 0; i < 4; i++) tick();
	CHECK(top->irq && (ioa_r(0x110) & 0x100), "irq with INEA, SIR %08x", ioa_r(0x110));
	csr_w(0, 0x0100);
	for (int i = 0; i < 4; i++) tick();
	CHECK(!top->irq, "irq after IDON cleared");

	// ---------------------------------------------------- INIT and STRT: read 1 until STOP, one initialisation
	{
		auto idle = [](int n) { for (int i = 0; i < n; i++) tick(); };
		auto stop = [&](u16 mode) { csr_w(0, 4); CHECK(csr_r(0) == 4, "STOP %04x", csr_r(0)); set_init(mode); init_reads = 0; };
		stop(0);
		csr_w(0, 0x0043);                        // INIT, STRT and INEA together
		CHECK(wait_csr0(0x0100), "IDON");
		CHECK(csr_r(0) == 0x01f3, "INIT with STRT %04x", csr_r(0));
		csr_w(0, csr_r(0));                      // acknowledge with what was read
		CHECK(csr_r(0) == 0x0073, "acknowledged %04x", csr_r(0));
		idle(400000);                            // two polls of the ring
		CHECK(csr_r(0) == 0x0073 && init_reads == 1, "%d initialisations, csr0 %04x", init_reads, csr_r(0));
		csr_w(0, 0x0041);                        // INIT again, no STOP
		idle(5000);
		CHECK(csr_r(0) == 0x0073 && init_reads == 1, "INIT while set: %d initialisations, csr0 %04x", init_reads, csr_r(0));
		stop(0);
		csr_w(0, 0x0001);                        // INIT, then STRT by itself
		CHECK(wait_csr0(0x0100), "IDON");
		CHECK(csr_r(0) == 0x0181, "INIT alone %04x", csr_r(0));
		csr_w(0, 0x0142);
		idle(5000);
		CHECK(csr_r(0) == 0x0073 && init_reads == 1, "STRT later: %d initialisations, csr0 %04x", init_reads, csr_r(0));
		// STRT at any time around IDON starts once, with the new mode
		for (int d = 0; d < 400; d++) {
			stop(d & 1 ? 0x0002 : 0x0001);
			csr_w(0, 0x0041);
			idle(d);
			csr_w(0, 0x0042);
			CHECK(wait_csr0(0x0100), "IDON, STRT after %d", d);
			CHECK((csr_r(0) & 0x0033) == (d & 1 ? 0x0023 : 0x0013) && init_reads == 1, "STRT after %d: %d initialisations, csr0 %04x",
			      d, init_reads, csr_r(0));
		}
		stop(0x0004 | 0x0040);
		csr_w(0, 0x0001);
		CHECK(wait_csr0(0x0100), "IDON");
		csr_w(0, 0x0100);
	}

	// ---------------------------------------------------- internal loopback, aligned
	{
		auto f = pattern(64, 1);
		bufw(0x1000, f);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
		tmd(0, 0x1000, 64, true, true);
		csr_w(0, 0x0002 | 0x0040);
		CHECK(wait_csr0(0x0600), "loopback TINT RINT, csr0 %04x", csr_r(0));
		CHECK(csr_r(0) == (0x0600 | 0x0080 | 0x0040 | 0x0030 | 0x0003), "csr0 %04x", csr_r(0));
		CHECK(top->irq, "irq on TINT/RINT");
		CHECK(lr16(TDR + 2) == 0x0300, "tmd1 %04x", lr16(TDR + 2));
		CHECK(lr16(RDR + 2) == 0x0300, "rmd1 %04x", lr16(RDR + 2));
		CHECK(lr16(RDR + 6) == 68, "mcnt %d", lr16(RDR + 6));
		auto g = bufr(0x4000, 68);
		CHECK(g == with_fcs(f), "loopback data");
		// the gap16 layout: the second 16 bytes start 32 bytes in
		CHECK(pb(BASE + 2 * 0x4000 + 32) == f[16], "gap16 layout");
		CHECK(txf.empty(), "loopback went to the network");
		csr_w(0, 0x0600 | 0x0040);
	}

	// ---------------------------------------------------- misaligned and chained buffers
	{
		auto f = pattern(7 + 20 + 33, 2);
		std::vector<u8> a(f.begin(), f.begin() + 7), b(f.begin() + 7, f.begin() + 27), c(f.begin() + 27, f.end());
		bufw(0x1203, a); bufw(0x1301, b); bufw(0x140e, c);
		for (int i = 1; i < 8; i++) rmd(i, 0x5003 + 0x20 * i, 16, true);
		tmd(1, 0x1203, 7, true, false); tmd(2, 0x1301, 20, false, false); tmd(3, 0x140e, 33, false, true);
		csr_w(0, 0x0008 | 0x0040);   // TDMD
		CHECK(wait_csr0(0x0600), "chained TINT RINT, csr0 %04x", csr_r(0));
		for (int i = 1; i <= 3; i++) CHECK(!(lr16(TDR + 8 * i + 2) & 0x8000), "tmd %d owned", i);
		auto ff = with_fcs(f);    // 64 bytes over 16-byte buffers: descriptors 1-4
		std::vector<u8> g;
		for (int i = 1; i <= 4; i++) {
			u16 r1 = lr16(RDR + 8 * i + 2);
			u16 want = (i == 1 ? 0x200 : 0) | (i == 4 ? 0x100 : 0);
			CHECK(r1 == want, "rmd1 %d = %04x want %04x", i, r1, want);
			auto p = bufr(0x5003 + 0x20 * i, 16);
			g.insert(g.end(), p.begin(), p.end());
		}
		CHECK(lr16(RDR + 8 * 4 + 6) == 64, "chained mcnt %d", lr16(RDR + 8 * 4 + 6));
		CHECK(g == ff, "chained data");
		CHECK(lr16(RDR + 8 * 5 + 2) & 0x8000, "rmd 5 taken");
		csr_w(0, 0x0600 | 0x0040);
	}

	// ---------------------------------------------------- DTCR: the frame's own FCS checked
	{
		start(0x0004 | 0x0040 | 0x0008);
		auto f = with_fcs(pattern(60, 3));
		auto bad = f; bad[61] ^= 1;
		bufw(0x1000, f); bufw(0x1800, bad);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
		tmd(0, 0x1000, 64, true, true); tmd(1, 0x1800, 64, true, true);
		CHECK(wait_csr0(0x0600), "dtcr TINT RINT");
		for (int n = 0; n < 20000 && (lr16(RDR + 8 + 2) & 0x8000); n++) tick();
		CHECK(lr16(RDR + 2) == 0x0300 && lr16(RDR + 6) == 64, "good fcs: rmd1 %04x mcnt %d", lr16(RDR + 2), lr16(RDR + 6));
		CHECK(lr16(RDR + 8 + 2) == 0x4b00, "bad fcs: rmd1 %04x", lr16(RDR + 8 + 2));
		CHECK(bufr(0x4000, 64) == f, "dtcr data");
	}

	// ---------------------------------------------------- collisions in internal loopback
	{
		start(0x0004 | 0x0040 | 0x0010);
		bufw(0x1000, pattern(64, 4));
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
		tmd(0, 0x1000, 64, true, true);
		CHECK(wait_csr0(0x0200), "coll TINT");
		CHECK(lr16(TDR + 2) == 0x4300 && lr16(TDR + 6) == 0x0400, "coll tmd1 %04x tmd3 %04x", lr16(TDR + 2), lr16(TDR + 6));
		CHECK(tmd3_w < tmd1_w, "coll: TMD1 written before TMD3");
		CHECK(!(csr_r(0) & 0x0400), "coll received");
		csr_w(0, 0x0004);
	}

	// ---------------------------------------------------- STOP in a collision's descriptor writes: never OWN clear without RTRY
	{
		int bad = 0, seen = 0;
		for (int d = 0; d < 24; d++) {
			bufw(0x1000, pattern(64, 4));
			for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
			tmd(0, 0x1000, 64, true, true, false);
			start(0x0004 | 0x0040 | 0x0010);
			uf = {1, d, 1, 0, -1, 7};
			tmd(0, 0x1000, 64, true, true);
			csr_w(0, 0x0008 | 0x0040);
			for (int n = 0; n < 20000 && uf.ph != 5; n++) tick();
			for (int n = 0; n < 300; n++) tick();
			if (uf.ph == 5 && (uf.at == 7 || uf.at == 8)) seen |= 1 << (uf.at - 7);
			uf.ph = 0;
			u16 t1 = lr16(TDR + 2), t3 = lr16(TDR + 6);
			bool ok = (t1 & 0x8000) || (t1 == 0x4300 && t3 == 0x0400);
			if (!ok && !bad) printf("FAIL collision cut by STOP at %d: tmd1 %04x tmd3 %04x\n", d, t1, t3);
			bad += !ok;
			csr_w(0, 0x0004);
		}
		CHECK(!bad && seen == 3, "collision cut by STOP: %d of 24 wrong, states met %d", bad, seen);
	}

	// ---------------------------------------------------- to the network
	{
		start(0x0000);
		tx_bp = 60;
		std::vector<std::vector<u8>> want;
		for (int k = 0; k < 6; k++) {
			auto f = pattern(60 + 211 * k, 10 + k, (const u8 *) "\xff\xff\xff\xff\xff\xff");
			u32 b = 0x2000 + 0x700 * k + k;      // misaligned too
			bufw(b, f);
			tmd(k, b, f.size(), true, true);
			want.push_back(f);
		}
		csr_w(0, 0x0008 | 0x0040);
		for (int n = 0; n < 400000 && txf.size() < 6; n++) tick();
		CHECK(txf == want, "network tx: %zu frames", txf.size());
		CHECK(csr_r(0) & 0x0200, "TINT");
		CHECK(rxq.empty(), "nothing received");
		tx_bp = 0;
		txf.clear();
		csr_w(0, 0x0200 | 0x0040);
	}

	// ---------------------------------------------------- from the network: filter, MISS, BUFF
	{
		ladrf[0] = ladrf[1] = ladrf[2] = ladrf[3] = 0;
		u8 mc[6] = {0x01, 0x00, 0x5e, 0x00, 0x00, 0x01};
		u32 h = crc32(std::vector<u8>(mc, mc + 6), 6) >> 26;
		ladrf[h >> 4] |= 1 << (h & 15);
		start(0x0000);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x601 * i, 1536, true);
		const u8 other[6] = {0x08, 0x00, 0x2b, 0x00, 0x00, 0x01}, bc[6] = {0xff, 0xff, 0xff, 0xff, 0xff, 0xff};
		u8 mc2[6] = {0x01, 0x00, 0x5e, 0x00, 0x00, 0x02};
		std::vector<std::vector<u8>> in = {pattern(60, 20), pattern(100, 21, other), pattern(1514, 22, bc),
		                                    pattern(70, 23, mc), pattern(70, 24, mc2), pattern(42, 25)};
		std::vector<int> taken = {0, 2, 3, 5};
		if ((crc32(std::vector<u8>(mc2, mc2 + 6), 6) >> 26) == h) taken = {0, 2, 3, 4, 5};
		for (auto &f : in) rxq.push_back(f);
		for (int n = 0; n < 600000 && !(rxq.empty() && rx_cur.empty() && (csr_r(0) & 0x400)); n += 1000)
			for (int i = 0; i < 1000; i++) tick();
		for (int n = 0; n < 50000; n++) tick();
		for (size_t k = 0; k < taken.size(); k++) {
			auto f = padded(in[taken[k]]);
			u16 r1 = lr16(RDR + 8 * k + 2);
			CHECK(r1 == 0x0300, "rx %zu rmd1 %04x", k, r1);
			CHECK(lr16(RDR + 8 * k + 6) == f.size() + 4, "rx %zu mcnt %d want %zu", k, lr16(RDR + 8 * k + 6), f.size() + 4);
			CHECK(bufr(0x4000 + 0x601 * k, f.size() + 4) == with_fcs(f), "rx %zu data", k);
		}
		CHECK(lr16(RDR + 8 * taken.size() + 2) & 0x8000, "rx extra frame taken");
		csr_w(0, 0x0400 | 0x0040);

		// PROM takes the other unicast; then no descriptor: MISS
		start(0x8000);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x601 * i, 1536, i == 0);
		rxq.push_back(pattern(80, 30, other));
		rxq.push_back(pattern(80, 31));
		for (int n = 0; n < 100000; n++) tick();
		CHECK(lr16(RDR + 2) == 0x0300 && lr16(RDR + 6) == 84, "prom rmd1 %04x", lr16(RDR + 2));
		CHECK((csr_r(0) & 0x9400) == 0x9400, "MISS, csr0 %04x", csr_r(0));
		csr_w(0, 0x1400 | 0x0040);

		// chain runs out: BUFF
		start(0x0000);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x40 * i, 32, i < 2);
		rxq.push_back(pattern(100, 32));
		for (int n = 0; n < 100000; n++) tick();
		CHECK(lr16(RDR + 2) == 0x0200, "buff rmd1 0 %04x", lr16(RDR + 2));
		CHECK(lr16(RDR + 8 + 2) == 0x4400, "buff rmd1 1 %04x", lr16(RDR + 8 + 2));
		CHECK(csr_r(0) & 0x0400, "BUFF RINT");
		// the next frame goes to descriptor 2 (not owned): MISS
		CHECK(!(csr_r(0) & 0x1000), "MISS early");
	}

	// ---------------------------------------------------- STOP under a frame from the network: dropped
	{
		start(0x0000);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x601 * i, 1536, false);
		rxq.push_back(pattern(1514, 33));
		for (int n = 0; n < 100000 && rx_pos < 200; n++) tick();
		csr_w(0, 0x0004);
		for (int n = 0; n < 100000 && !(rxq.empty() && rx_cur.empty()); n++) tick();
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x601 * i, 1536, true);
		csr_w(0, 0x0002);                        // STRT without INIT
		for (int n = 0; n < 50000; n++) tick();
		CHECK(lr16(RDR + 2) & 0x8000, "frame from before STOP taken, rmd1 %04x", lr16(RDR + 2));
		csr_w(0, 0x0004);
	}

	// ---------------------------------------------------- STOP, INIT and STRT under a frame from the network
	// (k 0) or one being written to the ring (k 1): the next frame is the first delivered
	for (int k = 0; k < 2; k++) {
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x601 * i, 1536, true);
		start(0x0000);
		rxbuf_w = false;
		rxq.push_back(pattern(k ? 600 : 1514, 35 + k));
		for (int n = 0; n < 100000 && (k ? !rxbuf_w : rx_cur.empty() || rx_pos < 100); n++) tick();
		bool under = k ? rxbuf_w && (lr16(RDR + 2) & 0x8000) : !rx_cur.empty();
		start(0x0000);
		auto f = pattern(80, 37 + k);
		rxq.push_back(f);
		CHECK(wait_csr0(0x0400), "STOP %d: no RINT, csr0 %04x", k, csr_r(0));
		for (int n = 0; n < 2000; n++) tick();
		CHECK(under, "STOP %d: no frame under way at STOP", k);
		CHECK(lr16(RDR + 6) == 84 && bufr(0x4000, 80) == f, "STOP %d: the new frame first: %d, expected 84", k, lr16(RDR + 6));
		CHECK(lr16(RDR + 8 + 2) & 0x8000, "STOP %d: a second frame, rmd1 %04x", k, lr16(RDR + 8 + 2));
		csr_w(0, 0x0004);
	}

	// ---------------------------------------------------- BABL past 1518 bytes, the frame still sent whole
	{
		start(0x0000);
		std::vector<std::vector<u8>> want;
		for (int k = 0; k < 2; k++) {
			auto f = pattern(1518 + k, 40 + k);
			bufw(0x2000 + 0x800 * k, f);
			tmd(k, 0x2000 + 0x800 * k, f.size(), true, true);
			want.push_back(f);
			csr_w(0, 0x0008 | 0x0040);
			CHECK(wait_csr0(0x0200), "%d bytes: no TINT", (int) f.size());
			u16 c = csr_r(0);
			CHECK((c & 0x4000) == (k ? 0x4000 : 0), "%d bytes: BABL: %d, expected %d", (int) f.size(), c >> 14 & 1, k);
			if (k) CHECK((c & 0x8080) == 0x8080, "BABL: ERR, INTR: csr0 %04x", c);
			csr_w(0, 0x4000 | 0x0200 | 0x0040);
		}
		for (int n = 0; n < 2000; n++) tick();
		CHECK(txf == want, "BABL: %zu frames, the second %zu bytes", txf.size(), txf.size() > 1 ? txf[1].size() : 0);
		CHECK(!(csr_r(0) & 0x4000), "BABL not cleared");
		txf.clear();
		csr_w(0, 0x0004);
	}

	// ---------------------------------------------------- transmit poll without TDMD
	{
		start(0x0000);
		auto f = pattern(60, 40);
		bufw(0x1000, f);
		for (int n = 0; n < 1000; n++) tick();
		tmd(0, 0x1000, 60, true, true);
		for (int n = 0; n < 100000 && txf.empty(); n++) tick();
		CHECK(txf.empty(), "sent before the poll");
		for (int n = 0; n < 100000 && txf.empty(); n++) tick();
		CHECK(txf.size() == 1 && txf[0] == f, "poll sent %zu", txf.size());
		txf.clear();
	}

	// ---------------------------------------------------- DMA disabled: MERR
	{
		start(0x0000);
		ioa_w(0x100, 0x00000f00);
		tmd(0, 0x1000, 60, true, true);
		csr_w(0, 0x0008 | 0x0040);
		CHECK(wait_csr0(0x0800), "MERR");
		u16 m = csr_r(0);
		CHECK((m & 0x8830) == 0x8800, "MERR csr0 %04x", m);
		ioa_w(0x100, 0x00010f00);
		csr_w(0, 0x0004);
		CHECK(csr_r(0) == 0x0004, "STOP csr0 %04x", csr_r(0));
		CHECK(!top->irq, "irq after STOP");
	}

	// ---------------------------------------------------- transmit cut by reset, then STOP: only whole frames out
	for (int k = 0; k < 2; k++) {
		auto cut = pattern(1500, 50 + k), f = pattern(100, 52 + k);
		bufw(0x1000, cut); bufw(0x2000, f);
		for (int i = 1; i < 8; i++) tmd(i, 0x1000, 1, false, false, false);
		tmd(0, 0x1000, cut.size(), true, true);
		tx_bp = 90;
		start(0x0000);
		csr_w(0, 0x0008 | 0x0040);
		for (int n = 0; n < 400000 && tx_cur.size() < 200; n++) tick();
		CHECK(tx_cur.size() >= 200 && txf.empty(), "cut %d: %zu bytes out", k, tx_cur.size());
		if (k == 0) { ioa_w(0x100, 0x00010e00); ioa_w(0x100, 0x00010f00); }   // CSR bit 8: LANCE reset
		else csr_w(0, 0x0004);
		tx_bp = 0;
		tmd(0, 0x2000, f.size(), true, true);
		start(0x0000);
		csr_w(0, 0x0008 | 0x0040);
		for (int n = 0; n < 100000 && txf.empty(); n++) tick();
		for (int n = 0; n < 2000; n++) tick();
		CHECK(txf.size() == 1 && txf[0] == f && tx_cur.empty(), "after %s: %zu frames, %zu bytes open",
		      k ? "STOP" : "reset", txf.size(), tx_cur.size());
		txf.clear();
	}

	// ---------------------------------------------------- underflow in internal loopback: received without FCS, CRC error
	{
		auto f = pattern(40, 54);
		bufw(0x1000, f);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
		tmd(0, 0x1000, 40, true, false); tmd(1, 0x1100, 40, false, true, false);
		start(0x0004 | 0x0040);
		tmd1_n = 0; ntmd1_r = 0;
		csr_w(0, 0x0008 | 0x0040);
		CHECK(wait_csr0(0x0400), "underflow RINT, csr0 %04x", csr_r(0));
		CHECK(tmd1_n == 1, "underflow: TMD1 written %d times, expected 1", tmd1_n);
		CHECK(ntmd1_r && ntmd1_r < tmd1_w0, "underflow: next TMD1 read at %llu, TMD1 handed back at %llu",
		      (unsigned long long) ntmd1_r, (unsigned long long) tmd1_w0);
		CHECK(lr16(RDR + 2) == 0x4b00 && lr16(RDR + 6) == 41, "underflow rmd1 %04x mcnt %d", lr16(RDR + 2), lr16(RDR + 6));
		CHECK(bufr(0x4000, 40) == f, "underflow data");
		CHECK(txf.empty() && tx_cur.empty(), "underflow went to the network");
		CHECK(lr16(TDR + 2) == 0x4200 && lr16(TDR + 6) == 0xC000, "underflow tmd1 %04x tmd3 %04x", lr16(TDR + 2), lr16(TDR + 6));
		CHECK(lr16(TDR + 8 + 2) == 0x0100 && lr16(TDR + 8 + 6) == 0, "underflow next tmd1 %04x tmd3 %04x", lr16(TDR + 8 + 2), lr16(TDR + 8 + 6));
		CHECK(tmd3_w < tmd1_w, "underflow: TMD1 written before TMD3");
		CHECK((csr_r(0) & 0x0210) == 0x0200, "underflow TINT, TXON off: csr0 %04x", csr_r(0));
		csr_w(0, 0x0004);
	}

	// ---------------------------------------------------- STOP or a memory error in an underflow's writes, then STRT without INIT: the ring goes on at the descriptor after
	for (int kind = 1; kind <= 2; kind++) {
		int bad = 0, seen = 0;
		for (int d = 0; d < 24; d++) {
			auto f = pattern(60, 56 + d);
			bufw(0x1000, pattern(40, 55)); bufw(0x2000, f);
			for (int i = 2; i < 8; i++) tmd(i, 0x1000, 1, false, false, false);
			tmd(0, 0x1000, 40, true, false); tmd(1, 0x1100, 40, false, true, false);
			start(0x0000);
			uf = {kind, d, 1, 0, -1, 11};
			csr_w(0, 0x0008 | 0x0040);
			for (int n = 0; n < 20000 && uf.ph != 5; n++) tick();
			for (int n = 0; n < 300; n++) tick();
			bool landed = uf.ph == 5;
			uf.ph = 0;
			if (landed && (uf.at == 11 || uf.at == 12)) seen |= 1 << (uf.at - 11);
			ioa_w(0x100, 0x00010f00);
			csr_w(0, 0x0004);
			txf.clear(); tx_cur.clear();
			tmd(0, 0x1000, 40, true, true, false);
			tmd(1, 0x2000, f.size(), true, true);
			csr_w(0, 0x0002 | 0x0008 | 0x0040);
			bool ok = wait_csr0(0x0200, 20000);
			for (int n = 0; n < 300; n++) tick();
			ok = ok && txf.size() == 1 && txf[0] == f && !(lr16(TDR + 8 + 2) & 0x8000);
			if (!ok && !bad) printf("FAIL underflow cut by %s at %d: %zu frames, tmd1 %04x\n",
			                        kind == 1 ? "STOP" : "MERR", d, txf.size(), lr16(TDR + 8 + 2));
			bad += !ok;
			csr_w(0, 0x0004);
		}
		CHECK(!bad && seen == 3, "underflow cut by %s: %d of 24 wrong, states met %d", kind == 1 ? "STOP" : "MERR", bad, seen);
		txf.clear();
	}

	// ---------------------------------------------------- the same under DTCR: a cut frame whose bytes end in a good FCS
	{
		std::vector<u8> p, f;
		for (int s = 0; s < 1000; s++) { p = pattern(37, s); f = with_fcs(p); if (f.back() == 0) break; }
		CHECK(f.back() == 0, "no frame for the DTCR underflow");
		f.pop_back();
		bufw(0x1000, f);
		for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
		tmd(0, 0x1000, 40, true, false); tmd(1, 0x1100, 40, false, true, false);
		start(0x0004 | 0x0008 | 0x0040);
		csr_w(0, 0x0008 | 0x0040);
		CHECK(wait_csr0(0x0400), "DTCR underflow RINT, csr0 %04x", csr_r(0));
		CHECK(lr16(RDR + 2) == 0x4b00 && lr16(RDR + 6) == 41, "DTCR underflow rmd1 %04x mcnt %d", lr16(RDR + 2), lr16(RDR + 6));
		CHECK(lr16(TDR + 2) == 0x4200 && lr16(TDR + 6) == 0xC000, "DTCR underflow tmd1 %04x tmd3 %04x", lr16(TDR + 2), lr16(TDR + 6));
		csr_w(0, 0x0004);
	}

	// ---------------------------------------------------- STOP or reset on any clock of a 16-byte frame, then a whole frame
	for (int lp = 0; lp < 2; lp++) for (int kind = 1; kind <= 2; kind++) {
		const char *what = lp ? (kind == 1 ? "loopback STOP" : "loopback reset") : (kind == 1 ? "network STOP" : "network reset");
		auto fc = pattern(16, 60), fw = pattern(16, 61);
		u16 mode = lp ? 0x0004 | 0x0040 : 0;
		bufw(0x1000, fc); bufw(0x2000, fw);
		for (int i = 1; i < 8; i++) tmd(i, 0x1000, 1, false, false, false);
		auto init = [&]() {
			for (int i = 0; i < 8; i++) rmd(i, 0x4000 + 0x600 * i, 1536, true);
			csr_w(0, 4); set_init(mode);
			csr_w(1, IB & 0xffff); csr_w(2, IB >> 16);
			csr_w(0, 0x0001);
			return wait_csr0(0x0100, 6000);
		};
		cut_lp = lp;
		tx_bp = lp ? 0 : 50;
		// each kind of failure is shown once, at its first delay
		int bad = 0, shown = 0;
		auto fail = [&](int t, int d, const char *m) {
			if (!(shown >> t & 1)) printf("FAIL %s at %d: %s\n", what, d, m);
			shown |= 1 << t; bad++;
			ioa_w(0x100, 0x00010e00); ioa_w(0x100, 0x00010f00);   // the LANCE reset frees a stuck engine
		};
		for (int d = 0; d < 260; d++) {
			tmd(0, 0x1000, 16, true, true);
			txf.clear(); tx_cur.clear();
			if (!init()) { fail(0, d, "no IDON before the cut"); continue; }
			cut = {kind, d, 1, 0};
			csr_w(0, 0x0100 | 0x0002 | 0x0008 | 0x0040);
			for (int n = 0; n < 2000 && cut.ph != 6; n++) tick();
			for (int n = 0; n < 300; n++) tick();
			bool cutok = cut.ph == 6;
			cut.ph = 0;
			if (!cutok) { fail(1, d, "never cut"); continue; }
			tmd(0, 0x2000, 16, true, true);
			if (!init()) { fail(2, d, "no IDON after the cut"); continue; }
			csr_w(0, 0x0100 | 0x0002 | 0x0008 | 0x0040);
			if (!wait_csr0(lp ? 0x0600 : 0x0200, 6000)) { fail(3, d, "no TINT on the whole frame"); continue; }
			for (int n = 0; n < 300; n++) tick();
			bool ok = lp ? lr16(RDR + 2) == 0x0300 && lr16(RDR + 6) == 20 && bufr(0x4000, 20) == with_fcs(fw) && txf.empty()
			             : !txf.empty() && txf.back() == fw && (txf.size() == 1 || (txf.size() == 2 && txf[0] == fc)) && tx_cur.empty();
			if (!ok) fail(4, d, lp ? "whole frame not received alone" : "frames joined");
			csr_w(0, 0x0004);
		}
		int miss = 0;
		for (int k = 0; k < 16; k++) miss += !(hit[lp][kind - 1][k] & 2);
		CHECK(!bad && !miss, "%s: %d of 260 trials wrong, %d byte offsets not met", what, bad, miss);
	}
	tx_bp = 0;

	printf("%s LANCE bench (%llu clocks, %llu memory words)\n", fails ? "FAIL" : "PASS",
	       (unsigned long long) cyc, (unsigned long long) mem_words);
	top->final();
	delete top;
	return fails ? 1 : 0;
}
