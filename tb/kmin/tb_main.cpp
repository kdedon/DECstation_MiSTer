// DECstation 5000/1xx (KN02-BA) system bench: kmin_core with a C++ main
// memory on the m_* port, a C++ DDR3 model for the HX, and serial lines.
//
//   +rom=<file>        boot ROM image: the KN02-BA's (256 KB), or the combined
//                      file (KN02-BA, KN02-AA, PMAZ-AA, PMAD-AA, KN01 at
//                      768 KB), loaded through the ROM loader
//   +kn02              the 5000/200 (KN02); the console is DZ line 3
//   +kn01              the 3100 (KN01, +kn01rom needed); the console is DZ
//                      line 3; memory 6 banks of 4 MB (+banks=<n>)
//   +kn02rom=<file> +pmaz=<file> +pmad=<file>  the KN02 ROMs, each read in
//                      place, into the combined image (over +rom's)
//   +kn01rom=<file>    the KN01 ROM (256 KB) at 768 KB of the combined image
//   +warm              KN01: start as after a reset with the power on (the PROM's
//                      warm mark in the LANCE buffer): no power-up delay, and a
//                      failed power-up test is reported, not a halt
//   +rz0=<file>        a disk image at SCSI ID 0, read only (writes are taken
//                      and dropped)
//   +rzrw              rz0 writable: writes are kept in memory, the file is
//                      never changed
//   +rzpatch=<off>:<text>  bytes of rz0 replaced in memory at byte offset off
//                      (decimal), e.g. to change a file for one run
//   +acc=<file>        the accessory file (boot1.rom): its PMAZ-AA and PMAD-AA
//                      into the combined image, its HX and CX ROMs into the
//                      HX's memory
//   +hxrom=<file>      HX option ROM (128 KB), placed in the HX's memory
//   +cx                slot 0 is a CX (PMAG-BA) instead of the HX
//   +cxrom=<file>      CX option ROM (64 KB), in the HX memory's CX ROM bank
//   +preload           put the boot ROM straight into memory (no loader)
//   +clocks=<n>        stop after n clocks (default 4e9)
//   +instrs=<n>        stop after n instructions
//   +stop=<text>       stop when the console has printed text (e.g. ">>")
//   +after=<n>         clocks to run on after +stop matched or +input sent
//   +input=<text>      type text on the console once +stop matched, or at
//                      once without +stop (\r = CR)
//   +ask=<text>        once the console has printed text, type +answer=<text>
//                      (\r = CR), apart from +stop and +input
//   +until=<text>      without +stop: end +after clocks after the console
//                      has printed text
//   +keys=<text>       type text as LK201 key codes on the keyboard line
//                      (digits, lower-case letters, space, /, \r Return) once
//                      +stop matched, or at +keys_at=<clock>
//   +keys_at=<n>       clock to start typing +keys
//   +nokbd             no answer to the keyboard's self-test command (else
//                      an LK201's: 01 00 00 00)
//   +nvr=<file>        the RTC's NVRAM from a dec_nvram file (block 0) at power-up
//   +nvr_out=<file>    the RTC's registers at the end, in that layout
//   +console=<file>    console log (default console.log); also to stdout
//   +lines=<file>      the other serial lines' output, the host's bytes to the
//                      keyboard and mouse included (default lines.log)
//   +trace=<file>      one line per instruction: count pc insn
//   +trace_from=<n>    start the trace at instruction n
//   +iolog=<file>      accesses to physical 0x0C000000 and up: count pc R/W pa data
//   +iolog_from=<n>    start that log at clock n
//   +png=<file>        HX frame buffer with its palette at the end
//   +k1fb=<n>          KN01 frame buffer (HX builds): 0 none (default), 1 mono, 2 colour
//   +vpng=<file>       at the end, one more frame of the video output (the
//                      picture as the scaler gets it, cursor included)
//   +screen=<file>     KN01 colour frame buffer: the PROM's screen console read
//                      as text (its font from the ROM, +font=<offset> in the KN01
//                      ROM, default V7.01's) every 10M clocks; +ask, +stop and
//                      +until also match it, and what they type then goes to
//                      the keyboard as LK201 keys
//   +speed=<num>/<den> CPU clock enable (default 1/3, 33.3 MHz at 100 MHz)
//   +lat=<n>           memory first-word latency in clocks (default 10)
//   +banks=<n> +bank4  memory banks (default 2 of 16 MB; KN02: 1 of 32 MB,
//                      +bank4 8 MB modules)
//   +noslot            slot 0 empty at run time (HX builds)
//   +lofirom=<hex>     a stand-in for the LoFi in slot 1, only as the PROM
//                      sees it: its option ROM (lofi_rom.hex, 2 KB mirrored),
//                      the CSR and the host port's ISR as a stopped card
//   +hxspeed=<n>       HX speed: 0 Authentic, 1 Authentic 25 MHz SFB, 2 Fast
//   +progress=<n>      a status line every n clocks on stderr
//   +save=<file>       checkpoint at the end; +restore=<file> start from one
//   +memsave=<file>    main memory and the aux area at the end, raw;
//                      +memload=<file> puts them back after the ROM load
//                      (works across RTL changes, unlike +restore)
//   +poke=<pa>:<word>[,...]  hex: main memory words written when +ask is answered
//                      (e.g. the KN01 PROM's memory size, 0xFCBC, which a
//                      warm start with bootmode d leaves 0)
//   +ckpt=<n>          also checkpoint every n clocks, to ck<clock>.sav (and
//                      ck<clock>.png with +png)
//   +net=<command>     network: a responder started with sh -c; each frame the
//                      LANCE sends goes to its stdin (2-byte big-endian length,
//                      the frame), and it answers with a 2-byte count and that
//                      many frames, which the LANCE receives (the bench waits
//                      for the answer, so runs repeat)
//   +netlog=<file>     one line per frame each way
#include "Vkmin_core.h"
#include "verilated.h"
#include "verilated_save.h"
#ifdef VCD
#include "verilated_vcd_c.h"
#endif
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <memory>
#include <map>
#include <string>
#include <vector>
#include <unistd.h>
#include <sys/wait.h>

typedef uint64_t u64;
typedef uint32_t u32;

static Vkmin_core *top;
static u64 cyc, instrs;

// ---------------------------------------------------------------- args
static const char *arg(const char *name) {
	const char *v = Verilated::commandArgsPlusMatch(name + 1);
	if (!v || !*v) return nullptr;
	const char *e = strchr(v, '=');
	// Verilator returns its own buffer, reused by the next match
	return strdup(e ? e + 1 : v + strlen(v));
}
static u64 argn(const char *name, u64 def) {
	const char *v = arg(name);
	return v && *v ? strtoull(v, nullptr, 0) : def;
}
static bool argb(const char *name) {
	const char *v = Verilated::commandArgsPlusMatch(name + 1);
	return v && *v;
}

// ---------------------------------------------------------------- main memory
// main memory (linear words, m_paddr bit 29 clear) and the aux area (set)
static u32 mem_words = 1u << 25;
static std::vector<u32> mem;
static std::vector<u32> aux(1u << 19);   // the aux area: 1 MB, the KN01 ROM's MB
struct MemT { bool busy = false, we = false; u32 a = 0, wd = 0, be = 0; int left = 0; u64 next = 0; } mt;
static u64 lat = 10;

static void mem_cycle() {
	if (!mt.busy && top->m_req && !top->m_ack) {
		mt.busy = true;
		mt.we = top->m_we;
		mt.a = top->m_paddr;
		{
			static u32 hi_n = 0;   // first accesses above 48 MB (memory banks 3-7)
			if (!(mt.a >> 27) && mt.a >= (48u << 18) && hi_n < 8) {
				hi_n++;
				fprintf(stderr, "[clock %llu memory %c %08x]\n", (unsigned long long) cyc, mt.we ? 'W' : 'R', mt.a << 2);
			}
		}
		mt.wd = top->m_wdata;
		mt.be = top->m_be;
		mt.left = (mt.we || top->m_burst == 0) ? 1 : top->m_burst;
		mt.next = cyc + lat;
	}
	top->m_ack = 0;
	top->m_last = 0;
	if (mt.busy && cyc >= mt.next) {
		bool ax = mt.a >> 27 & 1;
		u32 a = ax ? mt.a & 0x7FFFF : mt.a & (mem_words - 1);
		if (!ax && mt.a >= mem_words) {
			fprintf(stderr, "memory access outside the port: %08x\n", mt.a << 2);
		}
		u32 &w = ax ? aux[a] : mem[a];
		if (mt.we) {
			u32 m = 0;
			for (int i = 0; i < 4; i++) if (mt.be >> i & 1) m |= 0xffu << (8 * i);
			w = (w & ~m) | (mt.wd & m);
		}
		top->m_rdata = w;
		top->m_ack = 1;
		top->m_last = mt.left == 1;
		mt.a++;
		if (--mt.left == 0) mt.busy = false;
		mt.next = cyc + 2;
	}
}

// ---------------------------------------------------------------- HX memory
static std::vector<u64> hxm(1u << 20);
struct RdQ { u64 t, d; };
static std::deque<RdQ> rq;
static u32 hx_wr_left, hx_wr_addr;

static void hx_cycle() {
	top->hx_busy = 0;
	if (top->hx_rd) {
		u64 t = cyc + 12;
		if (!rq.empty() && rq.back().t >= t) t = rq.back().t + 1;
		for (unsigned i = 0; i < top->hx_burst; i++) {
			rq.push_back({t, hxm[(top->hx_addr + i) & 0xfffff]});
			t++;
		}
	}
	if (top->hx_we) {
		if (!hx_wr_left) { hx_wr_left = top->hx_burst; hx_wr_addr = top->hx_addr; }
		u64 &w = hxm[hx_wr_addr & 0xfffff];
		for (int i = 0; i < 8; i++)
			if (top->hx_be >> i & 1)
				w = (w & ~(0xffull << (8 * i))) | (top->hx_din & (0xffull << (8 * i)));
		hx_wr_addr++;
		hx_wr_left--;
	}
	top->hx_dout_ready = !rq.empty() && rq.front().t <= cyc;
	if (top->hx_dout_ready) { top->hx_dout = rq.front().d; rq.pop_front(); }
}

// ---------------------------------------------------------------- serial lines
struct UartRx {
	const char *name; u64 bit; int nbits = 8; int st = 0; u64 t = 0; int n = 0; u32 sh = 0;
	std::string out;
	// returns a character or -1
	int step(bool v) {
		switch (st) {
		case 0: if (!v) { st = 1; t = cyc + bit / 2; } break;
		case 1: if (cyc >= t) { if (v) st = 0; else { st = 2; n = 0; sh = 0; t += bit; } } break;
		case 2: if (cyc >= t) { sh |= (u32) v << n; t += bit; if (++n == nbits) st = 3; } break;
		case 3: if (cyc >= t) { st = 0; return v ? (int) (sh & 0xff) : -1; } break;
		}
		return -1;
	}
};
struct UartTx {
	u64 bit; std::string q; int n = -1; u64 t = 0; bool v = true;
	void step() {
		if (n < 0) { if (q.empty() || cyc < t) return; n = 0; t = cyc; }
		if (cyc < t) return;
		int c = (uint8_t) q[0];
		if (n == 0) v = false;
		else if (n <= 8) v = c >> (n - 1) & 1;
		else v = true;
		t += bit;
		if (++n == 11) { n = -1; q.erase(0, 1); t += bit * 4; }
	}
};

// ---------------------------------------------------------------- network
static FILE *net_in, *net_out, *netlog;     // to and from the responder
static std::vector<uint8_t> ntx;
static std::deque<std::vector<uint8_t>> nrxq;
static size_t nrx_pos;

static void net_start(const char *cmd) {
	int a[2], b[2];
	if (pipe(a) || pipe(b)) { perror("pipe"); exit(1); }
	if (fork() == 0) {
		dup2(a[0], 0); dup2(b[1], 1);
		close(a[0]); close(a[1]); close(b[0]); close(b[1]);
		execl("/bin/sh", "sh", "-c", cmd, (char *) nullptr);
		_exit(127);
	}
	close(a[0]); close(b[1]);
	net_in = fdopen(a[1], "w");
	net_out = fdopen(b[0], "r");
}

static void net_log(const char *dir, const std::vector<uint8_t> &f) {
	if (!netlog) return;
	fprintf(netlog, "%llu %s %zu", (unsigned long long) cyc, dir, f.size());
	for (size_t i = 0; i < f.size() && i < 64; i++) fprintf(netlog, " %02x", f[i]);
	fprintf(netlog, "\n");
	fflush(netlog);
}

static void net_frame(const std::vector<uint8_t> &f) {
	net_log("tx", f);
	if (!net_in) return;
	uint8_t h[2] = {(uint8_t) (f.size() >> 8), (uint8_t) f.size()};
	fwrite(h, 1, 2, net_in); fwrite(f.data(), 1, f.size(), net_in); fflush(net_in);
	if (fread(h, 1, 2, net_out) != 2) { fprintf(stderr, "network responder gone\n"); net_in = nullptr; return; }
	for (int n = h[0] << 8 | h[1]; n > 0; n--) {
		uint8_t l[2];
		if (fread(l, 1, 2, net_out) != 2) break;
		std::vector<uint8_t> r(l[0] << 8 | l[1]);
		if (fread(r.data(), 1, r.size(), net_out) != r.size()) break;
		net_log("rx", r);
		if (!r.empty()) nrxq.push_back(r);
	}
}

// drive the inputs for this clock, then take what this clock transfers
static void net_drive() {
	top->net_tx_ready = 1;
	top->net_rx_valid = !nrxq.empty();
	top->net_rx_data = nrxq.empty() ? 0 : nrxq.front()[nrx_pos];
	top->net_rx_last = !nrxq.empty() && nrx_pos + 1 == nrxq.front().size();
}
static void net_take() {
	if (top->net_tx_valid && top->net_tx_ready) {
		ntx.push_back(top->net_tx_data);
		if (top->net_tx_last) { net_frame(ntx); ntx.clear(); }
	}
	if (top->net_tx_abort) ntx.clear();
	if (top->net_rx_valid && top->net_rx_ready && ++nrx_pos == nrxq.front().size()) {
		nrxq.pop_front();
		nrx_pos = 0;
	}
}

// ---------------------------------------------------------------- keyboard
// LK201 codes of the characters +keys can type; 0x100 set: with Shift
static int lk_code(char c) {
	static const char *row = "abcdefghijklmnopqrstuvwxyz";
	static const uint8_t az[26] = {0xc2, 0xd9, 0xce, 0xcd, 0xcc, 0xd2, 0xd8, 0xdd, 0xe6, 0xe2, 0xe7, 0xec, 0xe3,
	                               0xde, 0xeb, 0xf0, 0xc1, 0xd1, 0xc7, 0xd7, 0xe1, 0xd3, 0xc6, 0xc8, 0xdc, 0xc3};
	static const uint8_t dg[10] = {0xef, 0xc0, 0xc5, 0xcb, 0xd0, 0xd6, 0xdb, 0xe0, 0xe5, 0xea};
	if (c >= 'a' && c <= 'z') return az[strchr(row, c) - row];
	if (c >= '0' && c <= '9') return dg[c - '0'];
	if (c == ' ') return 0xd4;
	if (c == '\r') return 0xbd;
	if (c == '/') return 0xf3;
	if (c == '-') return 0xf9;
	if (c == ',') return 0xe8;
	if (c == '.') return 0xed;
	if (c == '=') return 0xf5;
	if (c == '(') return 0x100 | 0xea;
	if (c == ')') return 0x100 | 0xef;
	return -1;
}
// a key's code every GAP on the keyboard line (4800 baud), as the LK401
// sends a key in its default (autorepeat, down only) division
struct Typist {
	std::string q; u64 t = 0; UartTx tx{100000000 / 4800};
	static const u64 GAP = 10000000;   // 104 ms
	void step() {
		tx.step();
		if (q.empty() || cyc < t) return;
		int c = lk_code(q[0]);
		// Shift down, the key, then all keys up (0xb3), as the LK201 sends them
		if (c > 0xff) tx.q += std::string{(char) 0xae, (char) c, (char) 0xb3};
		else if (c >= 0) tx.q.push_back((char) c);
		q.erase(0, 1);
		t = cyc + GAP;
	}
};

// ---------------------------------------------------------------- PNG
static u32 crc_tab[256];
static u32 crc32(u32 c, const uint8_t *p, size_t n) {
	if (!crc_tab[1]) for (u32 i = 0; i < 256; i++) { u32 x = i; for (int k = 0; k < 8; k++) x = x & 1 ? 0xedb88320 ^ (x >> 1) : x >> 1; crc_tab[i] = x; }
	c = ~c;
	while (n--) c = crc_tab[(c ^ *p++) & 0xff] ^ (c >> 8);
	return ~c;
}
static void put32(std::vector<uint8_t> &v, u32 x) { for (int i = 3; i >= 0; i--) v.push_back(x >> (8 * i)); }
static void chunk(FILE *f, const char *type, const std::vector<uint8_t> &d) {
	std::vector<uint8_t> b;
	put32(b, d.size());
	b.insert(b.end(), type, type + 4);
	b.insert(b.end(), d.begin(), d.end());
	u32 c = crc32(0, b.data() + 4, b.size() - 4);
	put32(b, c);
	fwrite(b.data(), 1, b.size(), f);
}
static void write_png(const char *fn, unsigned w, unsigned h, const std::vector<u32> &px) {
	FILE *f = fopen(fn, "wb");
	if (!f) { perror(fn); return; }
	static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
	fwrite(sig, 1, 8, f);
	std::vector<uint8_t> ih;
	put32(ih, w); put32(ih, h);
	ih.push_back(8); ih.push_back(2); ih.push_back(0); ih.push_back(0); ih.push_back(0);
	chunk(f, "IHDR", ih);
	std::vector<uint8_t> raw;
	for (unsigned y = 0; y < h; y++) {
		raw.push_back(0);
		for (unsigned x = 0; x < w; x++) { u32 p = px[y * w + x]; raw.push_back(p >> 16); raw.push_back(p >> 8); raw.push_back(p); }
	}
	// zlib stream of stored blocks
	std::vector<uint8_t> z = {0x78, 0x01};
	size_t off = 0;
	u32 a = 1, b = 0;
	for (uint8_t c : raw) { a = (a + c) % 65521; b = (b + a) % 65521; }
	do {
		size_t n = std::min<size_t>(65535, raw.size() - off);
		z.push_back(off + n == raw.size());
		z.push_back(n); z.push_back(n >> 8); z.push_back(~n); z.push_back(~n >> 8);
		z.insert(z.end(), raw.begin() + off, raw.begin() + off + n);
		off += n;
	} while (off < raw.size());
	put32(z, b << 16 | a);
	chunk(f, "IDAT", z);
	chunk(f, "IEND", {});
	fclose(f);
}

// ---------------------------------------------------------------- main
static u32 pal[256];

static void frame_png(const char *pf) {
	unsigned w = top->fb_width ? top->fb_width : 1280;
	unsigned h = top->fb_height ? top->fb_height : 1024;
	unsigned stride = top->fb_stride ? top->fb_stride : w;
	u32 base = top->fb_en ? top->fb_base - 0x30000000u : 0;
	std::vector<u32> px(w * h);
	for (unsigned y = 0; y < h; y++)
		for (unsigned x = 0; x < w; x++) {
			u32 o = base + y * stride + x;
			uint8_t v = hxm[(o >> 3) & 0xfffff] >> (8 * (o & 7));
			px[y * w + x] = pal[v];
		}
	write_png(pf, w, h, px);
	fprintf(stderr, "frame buffer %ux%u (fb_en %d) in %s\n", w, h, top->fb_en, pf);
}

// The KN01 PROM's screen console as text: colour VRAM, ink where a pixel
// is not 0, read as 8 x 15 cells of the ROM's font (one byte a row, bit 0
// leftmost, from character 0x20) on the grid that matches most cells.
static std::string k1_screen(const uint8_t *font) {
	auto px = [](unsigned x, unsigned y) -> bool {
		u32 o = y * 1024 + x;
		return (hxm[(o >> 3) & 0xfffff] >> (8 * (o & 7))) & 0xff;
	};
	auto cell = [&](unsigned x0, unsigned y0, uint8_t *c) {
		bool any = false;
		for (unsigned r = 0; r < 15; r++) {
			uint8_t b = 0;
			for (unsigned k = 0; k < 8; k++) b |= px(x0 + k, y0 + r) << k;
			c[r] = b; any |= b != 0;
		}
		return any;
	};
	auto glyph = [&](const uint8_t *c) -> int {
		for (int i = 0; i < 95; i++) if (!memcmp(c, font + 15 * i, 15)) return 0x20 + i;
		return -1;
	};
	unsigned bdx = 0, bdy = 0, best = 0;
	uint8_t c[15];
	for (unsigned dy = 0; dy < 15; dy++)
		for (unsigned dx = 0; dx < 8; dx++) {
			unsigned n = 0;
			for (unsigned y = dy; y + 15 <= 864; y += 15)
				for (unsigned x = dx; x + 8 <= 1024; x += 8)
					if (cell(x, y, c) && glyph(c) > 0x20) n++;
			if (n > best) { best = n; bdx = dx; bdy = dy; }
		}
	std::string t;
	for (unsigned y = bdy; y + 15 <= 864; y += 15) {
		std::string l;
		for (unsigned x = bdx; x + 8 <= 1024; x += 8) {
			int g = cell(x, y, c) ? glyph(c) : ' ';
			l += g < 0 ? '?' : (char) g;
		}
		while (!l.empty() && l.back() == ' ') l.pop_back();
		if (!l.empty()) t += l + "\n";
	}
	return t;
}

static void save(const char *sf) {
	VerilatedSave os;
	os.open(sf);
	os << *top;
	os.write(&cyc, sizeof cyc);
	os.write(&instrs, sizeof instrs);
	os.write(mem.data(), mem.size() * 4);
	os.write(aux.data(), aux.size() * 4);
	os.write(hxm.data(), hxm.size() * 8);
	os.write(pal, sizeof pal);
	os.close();
}

// The pixel clock beside the 100 MHz clk, in ps; the frame capture (+vpng)
// samples the video output at its rising edges.
static double pix_mhz = 88.00896, pix_t, pix_next = 1234.5;
struct VCap {
	std::vector<u32> px;
	unsigned w = 0, x = 0, lines = 0;
	bool vs_d = false, de_d = false, on = false, armed = false, done = false;
};
static VCap vcap;
static void pix_until(double t) {
	while (pix_next < t) {
		top->clk_pix = !top->clk_pix;
		top->eval();
		if (top->clk_pix && vcap.armed && !vcap.done && top->ce_pix) {
			bool vs_r = top->vs && !vcap.vs_d;
			vcap.vs_d = top->vs;
			if (vs_r) { if (vcap.on) vcap.done = true; vcap.on = true; }
			else {
				if (vcap.on && top->de)
					vcap.px.push_back((u32) top->vid_r << 16 | top->vid_g << 8 | top->vid_b), vcap.x++;
				if (vcap.on && !top->de && vcap.de_d) { if (!vcap.w) vcap.w = vcap.x; vcap.x = 0; vcap.lines++; }
				vcap.de_d = top->de;
			}
		}
		pix_next += 1e6 / pix_mhz / 2;
	}
	pix_t = t;
}

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	top = new Vkmin_core;

	bool kn02 = argb("+kn02");
	// +kn01 exactly (+kn01rom= starts the same)
	bool kn01 = false;
	for (int i = 1; i < argc; i++) if (!strcmp(argv[i], "+kn01")) kn01 = true;
	const char *romf = arg("+rom=");
	if (!romf && !arg("+kn02rom=") && !arg("+kn01rom=")) { fprintf(stderr, "need +rom=<boot ROM>\n"); return 1; }
	std::vector<uint8_t> rom(1 << 18);
	auto rd_into = [&](const char *fn, size_t at, size_t max) -> bool {
		FILE *f = fopen(fn, "rb");
		if (!f) { perror(fn); return false; }
		if (rom.size() < at + max) rom.resize(at + max);
		size_t n = fread(rom.data() + at, 1, max, f);
		fclose(f);
		if (n != max) fprintf(stderr, "%s is %zu bytes\n", fn, n);
		return true;
	};
	if (romf) {
		// 256 KB: the KN02-BA's only; else the combined file
		FILE *f = fopen(romf, "rb");
		if (!f) { perror(romf); return 1; }
		fseek(f, 0, SEEK_END);
		long sz = ftell(f);
		fclose(f);
		if (!rd_into(romf, 0, sz > (1 << 18) ? (sz > 0xC0000 ? 0x100000 : 0x90000) : 1 << 18)) return 1;
	}
	if (const char *k = arg("+kn02rom=")) if (!rd_into(k, 0x40000, 0x40000)) return 1;
	if (const char *k = arg("+pmaz=")) if (!rd_into(k, 0x80000, 0x8000)) return 1;
	if (const char *k = arg("+pmad=")) if (!rd_into(k, 0x88000, 0x8000)) return 1;
	if (const char *k = arg("+kn01rom=")) if (!rd_into(k, 0xC0000, 0x40000)) return 1;
	{
		u32 banks = argn("+banks=", kn01 ? 6 : kn02 ? 1 : 2);
		u32 bw = kn01 ? 1u << 20 : kn02 ? (argb("+bank4") ? 1u << 21 : 1u << 23) : 1u << 22;
		mem_words = 1u << 25;
		while (mem_words < banks * bw) mem_words <<= 1;
		mem.assign(mem_words, 0);
	}
	if (const char *af = arg("+acc=")) {
		FILE *f = fopen(af, "rb");
		if (!f) { perror(af); return 1; }
		std::vector<uint8_t> b(0x40000);
		size_t n = fread(b.data(), 1, b.size(), f);
		fclose(f);
		if (n > 0x20000) {
			if (rom.size() < 0x90000) rom.resize(0x90000);
			std::copy(b.begin() + 0x20000, b.begin() + 0x30000, rom.begin() + 0x80000);
		}
		for (u32 i = 0; i < n; i++)
			if (i < 0x20000 || i >= 0x30000)
				hxm[(i < 0x20000 ? 0x80000 : 0x84000 - 0x6000) + i / 8] |= (u64) b[i] << (8 * (i & 7));
	}
	if (const char *hf = arg("+hxrom=")) {
		FILE *f = fopen(hf, "rb");
		if (!f) { perror(hf); return 1; }
		std::vector<uint8_t> b(1 << 17);
		size_t n = fread(b.data(), 1, b.size(), f);
		fclose(f);
		for (size_t i = 0; i < n; i++) hxm[0x80000 + i / 8] |= (u64) b[i] << (8 * (i & 7));
	}
	if (const char *cf = arg("+cxrom=")) {
		FILE *f = fopen(cf, "rb");
		if (!f) { perror(cf); return 1; }
		std::vector<uint8_t> b(1 << 16);
		size_t n = fread(b.data(), 1, b.size(), f);
		fclose(f);
		for (size_t i = 0; i < n; i++) hxm[0x84000 + i / 8] |= (u64) b[i] << (8 * (i & 7));
	}

	u64 max_clocks = argn("+clocks=", 4000000000ull);
	u64 max_instrs = argn("+instrs=", ~0ull);
	u64 after = argn("+after=", 2000000);
	u64 progress = argn("+progress=", 0);
	u64 ckpt = argn("+ckpt=", 0);
	u64 trace_from = argn("+trace_from=", 0);
	u64 iolog_from = argn("+iolog_from=", 0);
	lat = argn("+lat=", 10);
	const char *stop = arg("+stop=");
	std::string input = arg("+input=") ? arg("+input=") : "";
	for (size_t p; (p = input.find("\\r")) != std::string::npos;) input.replace(p, 2, "\r");
	const char *ask = arg("+ask=");
	std::string answer = arg("+answer=") ? arg("+answer=") : "";
	for (size_t p; (p = answer.find("\\r")) != std::string::npos;) answer.replace(p, 2, "\r");
	bool asked = false;
	FILE *con = fopen(arg("+console=") ? arg("+console=") : "console.log", "w");
	FILE *lines = fopen(arg("+lines=") ? arg("+lines=") : "lines.log", "w");
	FILE *tf = arg("+trace=") ? fopen(arg("+trace="), "w") : nullptr;
	FILE *iof = arg("+iolog=") ? fopen(arg("+iolog="), "w") : nullptr;
	if (const char *nl = arg("+netlog=")) netlog = fopen(nl, "w");
	if (const char *nc = arg("+net=")) net_start(nc);
	unsigned snum = 1, sden = 3;
	if (const char *s = arg("+speed=")) sscanf(s, "%u/%u", &snum, &sden);

	top->speed_num = snum;
	top->speed_den = sden;
	top->ram_banks = argn("+banks=", kn01 ? 6 : kn02 ? 1 : 2);
	top->ram_bank16 = !argb("+bank4");
	top->kn02 = kn02;
	top->kn01 = kn01;
	top->halt = 0;
	top->disk_guard = 1;
	top->hx_fitted = !argb("+noslot");
	top->hx_cx = argb("+cx");
	top->hx_speed = argn("+hxspeed=", 0);
	top->k1_fbtype = argn("+k1fb=", 0);
	// the pixel clock: the CX's and the 3100's 69.1968 MHz, the HX's own
	// 130.808 MHz (+hxnative) or its scaler raster's 88.009 MHz
	top->hx_native = argb("+hxnative");
	pix_mhz = kn01 || top->hx_cx ? 69.1968 : top->hx_native ? 130.808 : 88.00896;
	top->clk_pix = 0;
	top->m_ready = 1;
	top->scc0_rxd = 3;
	top->scc1_rxd = 3;
	top->ps2_mouse = 0;
	top->cpu_reset = 0;
	top->rst_n = 0;
	top->rom_load = 0;
	top->rom_wr = 0;

	// serial: SCC1 B console, SCC0 B comm, SCC0 A mouse (odd parity), SCC1 A keyboard
	u64 hz = 100000000;
	UartRx rx_con{"console", hz / argn("+baud=", 9600)};
	UartRx rx_comm{"comm", hz / 9600}, rx_mouse{"mouse", hz / 4800, 9}, rx_kbd{"kbd", hz / 4800};
	UartTx tx_con{hz / argn("+baud=", 9600)};
	Typist typist;
	std::string keys = arg("+keys=") ? arg("+keys=") : "";
	for (size_t p; (p = keys.find("\\r")) != std::string::npos;) keys.replace(p, 2, "\r");
	u64 keys_at = argn("+keys_at=", ~0ull);

#ifdef VCD
	Verilated::traceEverOn(true);
	VerilatedVcdC *vcd = nullptr;
	u64 vcd_from = argn("+vcd_from=", 0), vcd_n = argn("+vcd_clocks=", 2000);
	if (arg("+vcd=")) { vcd = new VerilatedVcdC; top->trace(vcd, 99); vcd->open(arg("+vcd=")); }
#endif
	// slot 1: the LoFi stand-in (+lofirom), acking 8 clocks after a request
	std::vector<uint8_t> lrom(2048, 0);
	bool lofi = false;
	if (const char *lf = arg("+lofirom=")) {
		FILE *f = fopen(lf, "r");
		if (!f) { fprintf(stderr, "cannot read %s\n", lf); return 1; }
		unsigned v, n = 0;
		while (n < lrom.size() && fscanf(f, "%x", &v) == 1) lrom[n++] = v;
		fclose(f);
		lofi = true;
	}
	top->tc1_fitted = lofi;
	top->tc1_ack = 0;
	top->tc1_irq = 0;
	unsigned s1_cnt = 0;
	u64 s1_n = 0;
	auto s1_cycle = [&](bool ce) {
		if (!lofi) return;
		if (top->tc1_ack) {
			if (ce) { top->tc1_ack = 0; s1_cnt = 0; }
		} else if (top->tc1_req && ++s1_cnt >= 8) {
			u32 a = (top->tc1_addr << 2) & 0xFFFFF, d = 0;
			if (a < 0x40000) d = (a & 0x1E000) ? 0 : lrom[(a >> 2) & 0x7FF];
			else if (a >= 0xFA000 && a < 0xFC000) d = 0xC00C0000;
			else if ((a & 0xC0000) == 0x40000 && (a & 0x1000) && ((a >> 9) & 7) == 2) d = 0x06;
			if (top->tc1_we) d = 0;
			if (s1_n++ < 40) fprintf(stderr, "slot 1: %s %05x %08x at clock %llu\n", top->tc1_we ? "W" : "R", a,
			                          top->tc1_we ? top->tc1_wdata : d, (unsigned long long) cyc);
			top->tc1_rdata = d;
			top->tc1_ack = 1;
		}
	};
	// +rz0: hps_io's side of block lane 0, as the bench's hps model does it
	struct {
		FILE *f = nullptr;
		uint64_t size = 0;
		int st = 0, wait = 0;
		uint32_t i = 0, n = 0;
		bool wr = false;
		uint64_t at = 0;
		std::vector<uint8_t> b;
		std::map<uint64_t, std::vector<uint8_t>> ov;   // written sectors
	} rz;
	if (const char *fn = arg("+rz0=")) {
		rz.f = fopen(fn, "rb");
		if (!rz.f) { perror(fn); return 1; }
		fseek(rz.f, 0, SEEK_END);
		rz.size = ftell(rz.f);
		top->img_size = rz.size;
		top->img_readonly = !argb("+rzrw");
		if (const char *pt = arg("+rzpatch=")) {
			unsigned long long off = 0;
			int n = 0;
			if (sscanf(pt, "%llu:%n", &off, &n) == 1 && n) {
				for (const char *c = pt + n; *c; c++, off++) {
					std::vector<uint8_t> &sec = rz.ov[off / 512];
					if (sec.empty()) {
						sec.assign(512, 0);
						fseek(rz.f, off / 512 * 512, SEEK_SET);
						if (fread(sec.data(), 1, 512, rz.f) == 0) {}
					}
					sec[off % 512] = *c;
				}
			}
		}
	}
	auto rz_cycle = [&]() {
		if (!rz.f) return;
		top->img_mounted = cyc == 64 ? 1 : 0;
		top->sd_buff_wr = 0;
		switch (rz.st) {
		case 0:
			if (top->sd_rd & 1 || top->sd_wr & 1) {
				rz.wr = top->sd_wr & 1;
				if (rz.wr && !argb("+rzrw"))
					fprintf(stderr, "rz0: write of %u blocks at %u dropped (clock %llu)\n", (unsigned)
					        ((top->sd_blk_cnt & 0x3F) + 1), (unsigned) top->sd_lba[0], (unsigned long long) cyc);
				rz.n = ((top->sd_blk_cnt & 0x3F) + 1) * 512;
				uint64_t at = (uint64_t) top->sd_lba[0] * 512;
				rz.at = at;
				rz.b.assign(rz.n, 0);
				if (!rz.wr && at < rz.size) {
					fseek(rz.f, at, SEEK_SET);
					if (fread(rz.b.data(), 1, rz.n, rz.f) == 0) {}
					for (uint32_t k = 0; k < rz.n; k += 512) {
						auto o = rz.ov.find(at / 512 + k / 512);
						if (o != rz.ov.end()) memcpy(&rz.b[k], o->second.data(), 512);
					}
				}
				rz.wait = 20;
				rz.st = 1;
			}
			break;
		case 1:
			if (--rz.wait == 0) { top->sd_ack = 1; rz.i = 0; rz.st = 2; }
			break;
		case 2:
			if (rz.i == rz.n) {
				if (rz.wr && argb("+rzrw"))
					for (uint32_t k = 0; k < rz.n; k += 512)
						rz.ov[rz.at / 512 + k / 512].assign(&rz.b[k], &rz.b[k] + 512);
				// as hps_io: one past the last word before the ack ends
				if (top->sd_buff_addr != rz.n) { top->sd_buff_addr = rz.n; break; }
				top->sd_ack = 0; rz.wait = 4; rz.st = 4; break;
			}
			top->sd_buff_addr = rz.i;
			top->sd_buff_dout = rz.b[rz.i];
			top->sd_buff_wr = !rz.wr;
			rz.st = 3;
			break;
		case 3:
			if (rz.wr) rz.b[rz.i] = top->sd_buff_din & 0xff;   // ID 0's byte
			rz.i++;
			rz.st = 2;
			break;
		default:
			if (--rz.wait == 0) rz.st = 0;
		}
	};
	auto tick = [&]() {
#ifdef VCD
		if (vcd && cyc >= vcd_from && cyc < vcd_from + vcd_n) { vcd->dump(2 * cyc); }
		if (vcd && cyc == vcd_from + vcd_n) vcd->flush();
#endif
		mem_cycle();
		hx_cycle();
		rz_cycle();
		tx_con.step();
		typist.step();
		top->scc1_rxd = typist.tx.v << 1 | tx_con.v;
		net_drive();
		net_take();      // the LANCE's net_* outputs depend only on its registers
		bool ce = top->cpu_ce;
		pix_until(pix_t + 1e6 / 100.0 / 2);
		top->clk = 1; top->eval();
		cyc++;
		pix_until(pix_t + 1e6 / 100.0 / 2);
		top->clk = 0; top->eval();
		s1_cycle(ce);
		if (top->fb_pal_wr) pal[top->fb_pal_addr] = top->fb_pal_dout;
		return ce;
	};

	bool restored = false;
	if (const char *rf = arg("+restore=")) {
		VerilatedRestore is;
		is.open(rf);
		is >> *top;
		is.read(&cyc, sizeof cyc);
		is.read(&instrs, sizeof instrs);
		is.read(mem.data(), mem.size() * 4);
		is.read(aux.data(), aux.size() * 4);
		is.read(hxm.data(), hxm.size() * 8);
		is.read(pal, sizeof pal);
		is.close();
		restored = true;
		fprintf(stderr, "restored at clock %llu, instruction %llu\n", (unsigned long long) cyc, (unsigned long long) instrs);
	}

	if (!restored) {
		for (int i = 0; i < 16; i++) tick();
		top->rst_n = 1;
		for (int i = 0; i < 16; i++) tick();
		// the RTC's NVRAM from a file as dec_nvram keeps it (bytes 64-127:
		// registers 0-63; A, B and 14-63 go in), once the chip's clear is done
		if (const char *nf = arg("+nvr=")) {
			std::vector<uint8_t> img(512, 0);
			FILE *f = fopen(nf, "rb");
			if (!f || fread(img.data(), 1, 512, f) != 512) { fprintf(stderr, "cannot read %s\n", nf); return 1; }
			fclose(f);
			for (int i = 0; i < 80; i++) tick();
			for (int a = 10; a < 64; a++) {
				if (a == 12 || a == 13) continue;
				top->rtc_h_we = 1; top->rtc_h_addr = a; top->rtc_h_wd = img[64 + a];
				tick();
			}
			top->rtc_h_we = 0;
			fprintf(stderr, "NVRAM from %s\n", nf);
		}
		// the aux word of a file byte, and the word
		auto aux_of = [&](u32 i, u32 &w) -> u32 {
			if (i >= 0x80000 && i < 0x90000) { w = rom[i] * 0x01010101u; return 0x20000 | (i & 0xFFFF); }
			w = rom[i & ~3u] | rom[(i & ~3u) + 1] << 8 | rom[(i & ~3u) + 2] << 16 | (u32) rom[(i & ~3u) + 3] << 24;
			return i >= 0xC0000 ? 0x40000 | (i & 0x3FFFF) >> 2 : i >> 2;
		};
		// the next file byte that makes an aux word (none in 0x90000-0xBFFFF)
		auto aux_next = [&](u32 i) -> u32 {
			i += i >= 0x80000 && i < 0x90000 ? 1 : 4;
			return i == 0x90000 ? 0xC0000 : i;
		};
		const u32 rom_end = rom.size() < 0x100000 ? rom.size() : 0x100000;
		if (argb("+preload")) {
			for (u32 i = 0; i < rom_end; i = aux_next(i)) {
				u32 w, a = aux_of(i, w);
				aux[a] = w;
			}
		} else {
			// the KN01 warm mark as memory kept from a core run before: the
			// load must clear it
			aux[0x67FFF] = 0x1863;
			top->rom_load = 1;
			for (u32 i = 0; i < rom.size();) {
				if (!top->rom_wait) {
					top->rom_wr = 1; top->rom_addr = i; top->rom_data = rom[i];
					tick();
					top->rom_wr = 0;
					i++;
				} else tick();
			}
			for (int i = 0; i < 64; i++) tick();
			top->rom_load = 0;
			for (int i = 0; i < 64; i++) tick();   // the warm mark's clear
			for (u32 i = 0; i < rom_end; i = aux_next(i)) {
				u32 w, a = aux_of(i, w);
				if (aux[a] != w) { printf("FAIL ROM loader byte %x: aux word %05x %08x want %08x\n", i, a, aux[a], w); return 1; }
			}
			if (aux[0x67FFF] != 0) { printf("FAIL ROM load left the KN01 warm mark: %08x\n", aux[0x67FFF]); return 1; }
			fprintf(stderr, "boot ROM loaded through the loader at clock %llu\n", (unsigned long long) cyc);
		}
		// a KN01 warm restart: the PROM's mark in the LANCE buffer (0x1863 at
		// 0x1901FFFC, aux word 0x67FFF) as a reset with the power on leaves it
		if (argb("+warm")) aux[0x67FFF] = 0x1863;
		if (const char *mf = arg("+memload=")) {
			FILE *f = fopen(mf, "rb");
			if (!f || fread(mem.data(), 4, mem.size(), f) != mem.size() ||
			    fread(aux.data(), 4, aux.size(), f) != aux.size()) { fprintf(stderr, "cannot read %s\n", mf); return 1; }
			fclose(f);
			fprintf(stderr, "memory from %s\n", mf);
		}
	}

	std::string conbuf, scrbuf;
	const char *scrf = arg("+screen=");
	const uint8_t *font = rom.size() >= 0x100000 ? rom.data() + 0xC0000 + argn("+font=", 0x3B010) : nullptr;
	// where a text was seen: 1 the console line, 2 the screen
	auto seen = [&](const char *t) { return conbuf.find(t) != std::string::npos ? 1 : scrbuf.find(t) != std::string::npos ? 2 : 0; };
	u64 stop_at = ~0ull;
	bool matched = false;
	u64 c0 = cyc;
	const char *until = arg("+until=");
	if (!stop && !input.empty()) {
		tx_con.q = input;
		if (!until) stop_at = cyc + after;
	}
	auto feed = [&](UartRx &u, bool v, bool is_con) {
		int c = u.step(v);
		if (c < 0) return;
		if (is_con) {
			fputc(c, con); fflush(con);
			fputc(c, stdout); fflush(stdout);
			conbuf += (char) c;
			if (conbuf.size() > 4096) conbuf.erase(0, 2048);
		} else {
			fprintf(lines, "%llu %s %02x\n", (unsigned long long) instrs, u.name, c);
			fflush(lines);
			// an LK201's answer to the self-test command: ID, hardware, no error
			if (&u == &rx_kbd && c == 0xFD && !argb("+nokbd")) {
				typist.tx.q += std::string("\x01\x00\x00\x00", 4);
			}
		}
	};

	while (cyc - c0 < max_clocks && instrs < max_instrs && cyc < stop_at && !Verilated::gotFinish()) {
		bool ce = tick();
		if (ce && top->cpu_run && top->tr_valid) {
			instrs++;
			if (tf && instrs >= trace_from)
				fprintf(tf, "%llu %08x %08x%s\n", (unsigned long long) instrs, top->tr_pc, top->tr_instr,
				        top->tr_exc ? " EXC" : "");
			if (iof && cyc >= iolog_from && (top->tr_mem_re || top->tr_mem_we)) {
				u32 pa = top->tr_mem_addr;
				if (pa >= 0x0c000000u && top->tr_uncached)
					fprintf(iof, "%llu %08x %c %08x %08x\n", (unsigned long long) instrs, top->tr_pc,
					        top->tr_mem_we ? 'W' : 'R', pa,
					        top->tr_mem_we ? top->tr_mem_wdata : top->tr_ld_data);
			}
		}
		feed(rx_con, top->scc1_txd & 1, true);
		feed(rx_comm, top->scc0_txd & 1, false);
		feed(rx_mouse, top->scc0_txd >> 1 & 1, false);
		feed(rx_kbd, top->scc1_txd >> 1 & 1, false);
		if (scrf && font && cyc % 10000000 == 0) {
			std::string t = k1_screen(font);
			if (t != scrbuf) {
				scrbuf = t;
				if (FILE *f = fopen(scrf, "w")) { fputs(t.c_str(), f); fclose(f); }
			}
		}
		if (ask && !asked && seen(ask)) {
			asked = true;
			fprintf(stderr, "\n[saw \"%s\" at clock %llu, answering]\n", ask, (unsigned long long) cyc);
			if (seen(ask) == 2) { typist.q += answer; typist.t = cyc; }
			else tx_con.q += answer;
			if (const char *pk = arg("+poke=")) {
				unsigned pa, w;
				int n;
				while (sscanf(pk, "%x:%x%n", &pa, &w, &n) == 2) {
					mem[(pa >> 2) & (mem_words - 1)] = w;
					pk += n;
					if (*pk != ',') break;
					pk++;
				}
			}
		}
		if (until && !matched && seen(until)) {
			matched = true;
			fprintf(stderr, "\n[saw \"%s\" at clock %llu, instruction %llu]\n", until,
			        (unsigned long long) cyc, (unsigned long long) instrs);
			stop_at = cyc + after;
		}
		if (stop && !matched && seen(stop)) {
			matched = true;
			fprintf(stderr, "\n[matched \"%s\" at clock %llu, instruction %llu]\n", stop,
			        (unsigned long long) cyc, (unsigned long long) instrs);
			if (!input.empty() && seen(stop) == 2) { typist.q = input; typist.t = cyc; }
			else if (!input.empty()) tx_con.q = input;
			if (!keys.empty() && keys_at == ~0ull) { typist.q = keys; typist.t = cyc; keys.clear(); }
			stop_at = cyc + after;
		}
		if (!keys.empty() && cyc >= keys_at) {
			fprintf(stderr, "\n[typing at clock %llu]\n", (unsigned long long) cyc);
			typist.q = keys;
			typist.t = cyc;
			keys.clear();
		}
		if (ckpt && cyc % ckpt == 0) {
			char fn[64];
			snprintf(fn, sizeof fn, "ck%llu.sav", (unsigned long long) cyc);
			save(fn);
			if (arg("+png=")) {
				snprintf(fn, sizeof fn, "ck%llu.png", (unsigned long long) cyc);
				frame_png(fn);
			}
		}
		if (progress && cyc % progress == 0)
			fprintf(stderr, "[clock %llu instr %llu pc %08x leds %02x]\n", (unsigned long long) cyc,
			        (unsigned long long) instrs, top->tr_pc, top->leds);
	}
	fprintf(stderr, "\n[end: clock %llu, instruction %llu, pc %08x, leds %02x, run %d, m_req %d, rom_wait %d]\n",
	        (unsigned long long) cyc, (unsigned long long) instrs, top->tr_pc, top->leds, top->cpu_run,
	        top->m_req, top->rom_wait);

	if (scrf && font)
		if (FILE *f = fopen(scrf, "w")) { fputs(k1_screen(font).c_str(), f); fclose(f); }
	if (const char *pf = arg("+png=")) frame_png(pf);
	// the next whole frame of the video output, from one vsync to the next
	if (const char *vf = arg("+vpng=")) {
		vcap = VCap{};
		vcap.vs_d = top->vs;
		vcap.armed = true;
		for (u64 n = 0; n < 8000000 && !vcap.done; n++) tick();
		vcap.armed = false;
		unsigned w = vcap.w, lines = vcap.lines;
		if (w && lines) {
			vcap.px.resize((size_t) w * lines);
			write_png(vf, w, lines, vcap.px);
			fprintf(stderr, "video frame %ux%u in %s\n", w, lines, vf);
		} else fprintf(stderr, "no video frame\n");
	}
	if (const char *sf = arg("+save=")) save(sf);
	if (const char *mf = arg("+memsave=")) {
		FILE *f = fopen(mf, "wb");
		if (f) { fwrite(mem.data(), 4, mem.size(), f); fwrite(aux.data(), 4, aux.size(), f); fclose(f); }
	}
	// the RTC's registers in dec_nvram's file layout
	if (const char *nf = arg("+nvr_out=")) {
		std::vector<uint8_t> img(512, 0);
		memcpy(img.data(), "DS12\x01", 5);
		for (int a = 0; a < 64; a++) { top->rtc_h_addr = a; top->eval(); img[64 + a] = top->rtc_h_rd; }
		FILE *f = fopen(nf, "wb");
		if (f) { fwrite(img.data(), 1, 512, f); fclose(f); }
	}
	if (con) fclose(con);
	if (lines) fclose(lines);
	if (tf) fclose(tf);
	if (iof) fclose(iof);
	top->final();
	delete top;
	return 0;
}
