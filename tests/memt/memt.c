// Stand-alone test of main memory for the DECstation 2100, 3100, 5000/1xx
// and 5000/200, loaded like a kernel at 0x80030000. Below that are the
// exception vectors and the ROM's data, which are not tested.
//
// The first copy tests all the rest of memory but its own area, then starts
// a second copy at COPY2_BASE, which tests that area.
//
// Arguments (after the file name): [<from>-]<to>, the part of memory to
// test, in MB, or KB with a k: "64", "96-128", "512k-768k".
//
// Cached bulk loops start with an empty D-cache, so every word read comes
// from memory, four at a time (one on the 3100).

typedef unsigned int u32;
typedef volatile u32 vu32;

#define K0(pa)  ((vu32 *)((pa) | 0x80000000))
#define K1(pa)  ((vu32 *)((pa) | 0xa0000000))
#define PHYS(p) ((u32)(p) & 0x1fffffff)
#define KB      1024u
#define MB      (1024u * KB)

#define LOW        0x30000u	// the ROM's below this
#define ISC        0x10000u
#define SWC        0x20000u
#define CACHE      (128 * KB)	// the largest
#define ROW        (1 * KB)	// of the SDRAM
#define BANK       (8 * MB)
#define REX_MAGIC  0x30464354u
#define MAX_SHOWN  20

#ifndef PAUSE
#define PAUSE 10		// seconds without an access; 0: a short loop
#endif

enum { KN01 = 1, KN02 = 2, KN02BA = 3 };

struct state {
	u32 second;		// 1 in the second copy
	u32 model, callv, sr;	// the ROM's callback vector and status register
	u32 size, from, to;	// bytes
	u32 tested;
	u32 own_end;		// the first copy's area is LOW to own_end
	u32 errors, start;
	u32 vec[2][4];		// the ROM's exception vectors
};

extern struct state st;
extern u32 exc[3], vec_code[4], _start[], _end[], copy2[], copy2_end[];
extern int catch(void) __attribute__((returns_twice));
extern void flush(u32 sr, u32 from, u32 to);
extern u32 prom(u32 sr, u32 fn, u32 a0, u32 a1);

static u32 pass_errors;

// ------------------------------------------------------------ the ROM

static void vectors(int ours)
{
	for (int v = 0; v < 2; v++)
		for (int i = 0; i < 4; i++)
			K1(0x80 * v)[i] = ours ? vec_code[i] : st.vec[v][i];
	flush(ISC | SWC, 0x80000000, 0x80000100);
}

static u32 rom(u32 rex, u32 kn01, u32 a0, u32 a1)
{
	u32 r;

	vectors(0);
	r = prom(st.sr, st.callv ? K0(PHYS(st.callv))[rex / 4] : kn01, a0, a1);
	vectors(1);
	return r;
}

static char line[128], *lp = line;

static void flushline(void)
{
	*lp = 0;
	rom(0x30, 0xbfc00088, (u32)"%s", (u32)line);
	lp = line;
}

static void str(const char *s)
{
	while (*s)
		*lp++ = *s++;
}

static void hex(u32 v)
{
	for (int i = 28; i >= 0; i -= 4)
		*lp++ = "0123456789abcdef"[v >> i & 15];
}

static void dec(u32 v)
{
	char b[10];
	int n = 0;

	do
		b[n++] = '0' + v % 10;
	while (v /= 10);
	while (n)
		*lp++ = b[--n];
}

// ------------------------------------------------------------ the clock

static u32 rtc_reg(int r)
{
	static const u32 base[] = { 0, 0x1d000000, 0x1fe80000, 0x1c200000 };

	return K1(base[st.model])[r] & 0xff;
}

static u32 rtc_num(int r)
{
	u32 v = rtc_reg(r) & (r == 4 ? 0x7f : 0xff);

	return rtc_reg(11) & 4 ? v : (v >> 4) * 10 + (v & 15);
}

// seconds, modulo 12 hours: the same in 12 and 24 hour mode
static u32 now(void)
{
	u32 a, b = ~0u;

	do {
		a = b;
		b = rtc_num(0) + 60 * rtc_num(2) + 3600 * (rtc_num(4) % 12);
	} while (a != b);
	return b;
}

static u32 since(u32 t)
{
	u32 n = now();

	return n >= t ? n - t : n + 43200 - t;
}

// ------------------------------------------------------------ errors

static int show(void)
{
	if (!pass_errors++) {
		str("\n");
		flushline();
	}
	return ++st.errors <= MAX_SHOWN;
}

static void __attribute__((noinline)) bad(u32 pa, u32 want, u32 got)
{
	u32 again = *K1(pa);

	if (!show())
		return;
	str("  ");
	hex(pa);
	str(" wanted ");
	hex(want);
	str(" got ");
	hex(got);
	str(" again ");
	hex(again);
	str("\n");
	flushline();
}

static void exception(void)
{
	if (!show())
		return;
	str("  exception: cause ");
	hex(exc[0]);
	str(" epc ");
	hex(exc[1]);
	str(" badvaddr ");
	hex(exc[2]);
	str("\n");
	flushline();
}

// The board's own error register: a timeout or a memory error that gave no
// exception. Reading or writing it clears it.
static void board_errors(int report)
{
	u32 e = 0, a = 0;

	if (st.model == KN02) {
		e = *K1(0x1fd80000) >> 31;
		a = *K1(0x1fd80000);
		if (e)
			*K1(0x1fd80000) = 0;
	} else if (st.model == KN02BA) {
		e = *K1(0x1c040110) & 0x1000;
		a = *K1(0x0e000004);
		if (e)
			*K1(0x0e00000c) = 0;
	} else {
		e = *K1(0x1e000000) & 0x400;
		if (e)
			a = *K1(0x17000000);
	}
	if (e && report && show()) {
		str("  bus error register ");
		hex(a);
		str("\n");
		flushline();
	}
}

// ------------------------------------------------------------ patterns

// The word at pa is PAT(seq(pa, seed)) ^ inv: random looking, but known for
// any address. The sequence steps by STEP from word to word.
#define MUL  0x9e3779b1u
#define STEP (4 * MUL)
#define PAT(y) ((y) ^ ((y) >> 15))

static inline u32 seq(u32 pa, u32 seed)
{
	return pa * MUL + seed;
}

static inline void empty_d(void)
{
	flush(ISC, 0x80000000, 0x80000000 + CACHE);
}

static void fill(u32 lo, u32 hi, u32 seed, u32 inv)
{
	u32 y = seq(lo, seed);

	for (vu32 *p = K0(lo), *e = K0(hi); p != e; p += 4) {
		p[0] = PAT(y) ^ inv; y += STEP;
		p[1] = PAT(y) ^ inv; y += STEP;
		p[2] = PAT(y) ^ inv; y += STEP;
		p[3] = PAT(y) ^ inv; y += STEP;
	}
}

static void bad4(u32 pa, int dp, u32 y, int dy, u32 inv, const u32 *got)
{
	for (int i = 0; i < 4; i++, pa += dp, y += dy)
		if (got[i] != (PAT(y) ^ inv))
			bad(pa, PAT(y) ^ inv, got[i]);
}

#define BAD4(pa, dp, y, dy, inv) do {				\
	u32 g[4] = { a, b, c, d };				\
	bad4(pa, dp, y, dy, inv, g);				\
} while (0)

// Check up (dir 1) or down (dir -1); with turn, write each four words'
// complement behind the read, so that writes wait in the buffer while the
// next refill passes them.
static inline __attribute__((always_inline))
void check_dir(u32 lo, u32 hi, u32 seed, u32 inv, int turn, int dir)
{
	u32 n = (hi - lo) / 16;
	vu32 *p = dir > 0 ? K0(lo) : K0(hi - 16);
	u32 y = seq(PHYS(p), seed);

	empty_d();
	for (; n; n--, p += 4 * dir, y += (u32)(4 * dir) * STEP) {
		u32 a = p[0], b = p[1], c = p[2], d = p[3];
		u32 w0 = PAT(y) ^ inv, w1 = PAT(y + STEP) ^ inv;
		u32 w2 = PAT(y + 2 * STEP) ^ inv, w3 = PAT(y + 3 * STEP) ^ inv;

		if ((a ^ w0) | (b ^ w1) | (c ^ w2) | (d ^ w3))
			BAD4(PHYS(p), 4, y, STEP, inv);
		if (turn) {
			p[0] = ~w0;
			p[1] = ~w1;
			p[2] = ~w2;
			p[3] = ~w3;
		}
	}
}

static void check(u32 lo, u32 hi, u32 seed, u32 inv)
{
	check_dir(lo, hi, seed, inv, 0, 1);
}

static void check_turn(u32 lo, u32 hi, u32 seed, u32 inv)
{
	check_dir(lo, hi, seed, inv, 1, 1);
}

static void check_turn_down(u32 lo, u32 hi, u32 seed, u32 inv)
{
	check_dir(lo, hi, seed, inv, 1, -1);
}

// ------------------------------------------------------------ passes

static void address(u32 lo, u32 hi)
{
	for (u32 inv = 0;; inv = ~0u) {
		u32 pa;

		for (pa = lo; pa != hi; pa += 16) {
			vu32 *p = K0(pa);

			p[0] = pa ^ inv;
			p[1] = (pa + 4) ^ inv;
			p[2] = (pa + 8) ^ inv;
			p[3] = (pa + 12) ^ inv;
		}
		empty_d();
		for (pa = lo; pa != hi; pa += 16) {
			vu32 *p = K0(pa);
			u32 a = p[0], b = p[1], c = p[2], d = p[3];
			u32 w = pa ^ inv;

			if ((a ^ w) | (b ^ w ^ 4) | (c ^ w ^ 8) | (d ^ w ^ 12)) {
				u32 g[4] = { a, b, c, d };

				for (int i = 0; i < 4; i++)
					if (g[i] != (w ^ 4 * i))
						bad(pa + 4 * i, w ^ 4 * i, g[i]);
			}
		}
		if (inv)
			break;
	}
}

static void random_data(u32 lo, u32 hi)
{
	u32 seed = 0x5bd1e995;

	fill(lo, hi, seed, 0);
	check_turn(lo, hi, seed, 0);
	check_turn_down(lo, hi, seed, ~0u);
	check(lo, hi, seed, 0);
}

// Accesses in pairs from both ends of [lo, hi) towards its middle, so that
// every one opens another row than the one before; the rows of a pair are
// complements when lo and hi are aligned. Four accesses run back to back.
// Uncached reads, cached refills of four words (data ^ inv), or writes of
// that data.
enum { READ, REFILL, WRITE };

static inline __attribute__((always_inline))
void hop_seg(u32 lo, u32 hi, u32 seed, u32 inv, int op)
{
	u32 pairs = (hi - lo) / (4 * ROW), by = op == REFILL ? 16 : 4;

	for (u32 col = 0; col < ROW; col += by) {
		u32 pa = lo + col, pb = hi - ROW + col;
		u32 ya = seq(pa, seed), yb = seq(pb, seed);

		for (u32 n = pairs; n; n--) {
			const u32 dy = ROW * MUL;

			if (op == WRITE) {
				u32 a = PAT(ya) ^ inv, b = PAT(yb) ^ inv;
				u32 c = PAT(ya + dy) ^ inv, d = PAT(yb - dy) ^ inv;

				*K1(pa) = a;
				*K1(pb) = b;
				*K1(pa + ROW) = c;
				*K1(pb - ROW) = d;
			} else {
				for (u32 i = 0; i < by; i += 4) {
					vu32 *p = op == READ ? K1(pa) : K0(pa + i);
					vu32 *q = op == READ ? K1(pb) : K0(pb + i);
					u32 a = p[0], b = q[0];
					u32 c = p[ROW / 4], d = q[-(int)(ROW / 4)];
					u32 u = ya + i * MUL, v = yb + i * MUL;

					if ((a ^ PAT(u) ^ inv) | (b ^ PAT(v) ^ inv) |
					    (c ^ PAT(u + dy) ^ inv) | (d ^ PAT(v - dy) ^ inv)) {
						if (a != (PAT(u) ^ inv))
							bad(pa + i, PAT(u) ^ inv, a);
						if (b != (PAT(v) ^ inv))
							bad(pb + i, PAT(v) ^ inv, b);
						if (c != (PAT(u + dy) ^ inv))
							bad(pa + ROW + i, PAT(u + dy) ^ inv, c);
						if (d != (PAT(v - dy) ^ inv))
							bad(pb - ROW + i, PAT(v - dy) ^ inv, d);
					}
				}
			}
			pa += 2 * ROW;
			pb -= 2 * ROW;
			ya += 2 * dy;
			yb -= 2 * dy;
		}
	}
}

static void hop(u32 lo, u32 hi, u32 seg, u32 seed, u32 inv, int op)
{
	if (op == REFILL)
		empty_d();
	for (u32 a = lo, b; a < hi; a = b) {
		b = seg ? (a / seg + 1) * seg : hi;
		if (b > hi)
			b = hi;
		if (op == READ)
			hop_seg(a, b, seed, inv, READ);
		else if (op == REFILL)
			hop_seg(a, b, seed, inv, REFILL);
		else
			hop_seg(a, b, seed, inv, WRITE);
	}
}

// Read, turn into the complement and refill. The next call goes on with what
// this one left, unless an exception ended it.
static void rows(u32 lo, u32 hi, u32 seg)
{
	static u32 inv;
	static int ready;
	u32 seed = 0x2545f491;

	if (!ready) {
		inv = 0;
		fill(lo, hi, seed, 0);
	}
	ready = 0;
	hop(lo, hi, seg, seed, inv, READ);
	inv = ~inv;
	hop(lo, hi, seg, seed, inv, WRITE);
	hop(lo, hi, seg, seed, inv, REFILL);
	ready = 1;
}

static void rows_bank(u32 lo, u32 hi)
{
	rows(lo, hi, BANK);
}

static void rows_banks(u32 lo, u32 hi)
{
	rows(lo, hi, 2 * BANK);
}

static void rows_ends(u32 lo, u32 hi)
{
	rows(lo, hi, 0);
}

// Each 32-byte block is turned into its complement by words, half-words and
// bytes, half of it through the cache and half not, between reads of the
// block mirrored in [lo, hi). Stores are still in the buffer when the reads
// start. A block's cached and uncached halves are never mixed.
#define WORD(y, k)  PAT((y) + (k) * STEP)
#define OLD(p, k)   do {					\
	u32 got = (p)[k], want = WORD(y, k);			\
	if (got != want)					\
		bad(pa + 4 * (k), want, got);			\
} while (0)
#define OTHER(p, k) do {					\
	u32 got = (p)[k], want = WORD(z, k) ^ minv;		\
	if (got != want)					\
		bad(pm + 4 * (k), want, got);			\
} while (0)

static void mixed(u32 lo, u32 hi)
{
	u32 seed = 0x19660d1b, minv = 0;
	u32 pa = lo, pm = hi - 32, y = seq(pa, seed), z = seq(pm, seed);

	fill(lo, hi, seed, 0);
	empty_d();
	for (; pa != hi; pa += 32, pm -= 32, y += 8 * STEP, z -= 8 * STEP) {
		vu32 *p = K0(pa), *q = K1(pa), *pc = K0(pm), *qc = K1(pm);
		volatile unsigned char *pb = (void *)p, *qb = (void *)q;
		volatile unsigned short *ph = (void *)p, *qh = (void *)q;
		u32 v, w;

		if (pa > pm)
			minv = ~0u;		// the mirror is done already
		OLD(p, 0);
		OLD(p, 1);
		OLD(p, 2);
		OLD(p, 3);
		w = ~WORD(y, 2);
		v = ~WORD(y, 3);
		p[0] = ~WORD(y, 0);
		p[1] = ~WORD(y, 1);
		OTHER(qc, 4);
		pb[10] = w >> 16;
		pb[8] = w;
		pb[11] = w >> 24;
		pb[9] = w >> 8;
		OTHER(pc, 0);
		ph[7] = v >> 16;
		ph[6] = v;
		OTHER(pc, 1);
		OTHER(pc, 2);
		OTHER(pc, 3);

		OLD(q, 4);
		q[4] = ~WORD(y, 4);
		OTHER(qc, 5);
		OLD(q, 5);
		OLD(q, 6);
		OLD(q, 7);
		w = ~WORD(y, 6);
		v = ~WORD(y, 7);
		q[5] = ~WORD(y, 5);
		qb[25] = w >> 8;
		qb[27] = w >> 24;
		qb[24] = w;
		OTHER(qc, 6);
		qb[26] = w >> 16;
		qh[14] = v;
		qh[15] = v >> 16;
		OTHER(qc, 7);
	}
	check(lo, hi, seed, ~0u);
}

// Only the instruction cache and the clock chip are used here; the count
// ends it if the clock stands still.
static void pause(void)
{
	u32 s = rtc_reg(0), left = PAUSE;

	empty_d();
#if PAUSE
	for (u32 n = 0; left && n < PAUSE * 10000000u; n++) {
		u32 t = rtc_reg(0);

		if (t != s && !(rtc_reg(10) & 0x80)) {
			s = t;
			left--;
		}
	}
#else
	for (; left < 200000; left++)
		asm volatile ("" : : "r" (s));
#endif
}

static void retention(u32 lo, u32 hi)
{
	u32 seed = 0x10dcd1b7;

	fill(lo, hi, seed, 0);
	pause();
	check_turn(lo, hi, seed, 0);
	pause();
	check(lo, hi, seed, ~0u);
}

static void run(u32 lo, u32 hi)
{
	static const struct {
		const char *name;
		void (*fn)(u32, u32);
	} pass[] = {
		{ "address", address },
		{ "random data", random_data },
		{ "rows, one bank", rows_bank },
		{ "rows, two banks", rows_banks },
		{ "rows, both ends", rows_ends },
		{ "mixed sizes", mixed },
		{ "pause", retention },
	};

	for (u32 i = 0; i < sizeof pass / sizeof *pass; i++) {
		u32 t = now();

		pass_errors = 0;
		str("pass ");
		dec(i + 1);
		str(" ");
		str(pass[i].name);
		str(": ");
		flushline();
		if (!catch())
			pass[i].fn(lo, hi);
		else
			exception();
		board_errors(1);
		t = since(t);
		dec(pass_errors);
		str(" errors, ");
		dec(t);
		str(" s\n");
		flushline();
	}
}

// ------------------------------------------------------------ start

// A bank is there if one of a few words keeps what is written and is not
// another bank's.
static u32 memory_size(void)
{
	static const u32 at[] = { 0x3ffff0, 0x155550, 0x2aaaa0, 0x100ff0 };
	static volatile u32 pa;
	u32 max = st.model == KN01 ? 32 * MB : st.model == KN02 ? 480 * MB : 128 * MB;

	for (pa = 4 * MB; pa < max; pa += 4 * MB) {
		static volatile u32 found;

		found = 0;
		if (!catch())
			for (int i = 0; i < 4; i++) {
				*K1(at[i]) = 0x600dbeef;
				*K1(pa + at[i]) = ~pa;
				*K1(at[i] ^ 8) = 0;	// leaves other data on the bus
				if (*K1(pa + at[i]) == ~pa && *K1(at[i]) == 0x600dbeef)
					found = 1;
			}
		if (!found)
			break;
	}
	board_errors(0);
	return pa;
}

static u32 number(const char **s)
{
	u32 n = 0;

	while (**s >= '0' && **s <= '9')
		n = n * 10 + *(*s)++ - '0';
	if (**s == 'k') {
		(*s)++;
		return n * KB;
	}
	return n * MB;
}

static void arguments(int argc, char **argv)
{
	st.from = 0;
	st.to = ~0u;
	if (catch())
		return;
	for (int i = 1; i < argc && i < 8; i++) {
		const char *s = argv[i];
		u32 a, b;

		if (*s < '0' || *s > '9')
			continue;
		a = 0;
		b = number(&s);
		if (*s == '-') {
			s++;
			a = b;
			b = number(&s);
		}
		if (*s == 0 && a < b) {
			st.from = a & -4096;
			st.to = b & -4096;
		}
	}
}

static void range(u32 lo, u32 hi)
{
	if (lo < st.from)
		lo = st.from;
	if (hi > st.to)
		hi = st.to;
	if (lo >= hi)
		return;
	st.tested += hi - lo;
	str("testing ");
	hex(lo);
	str(" to ");
	hex(hi - 1);
	str("\n");
	flushline();
	run(lo, hi);
}

static void __attribute__((noreturn)) finish(void)
{
	u32 t = since(st.start);

	str("MEMTEST ");
	if (st.errors) {
		str("FAIL ");
		dec(st.errors);
		str(" errors\n");
	} else {
		str("PASS ");
		dec((st.tested + MB - 1) / MB);
		str(" MB ");
		dec(t);
		str(" s\n");
	}
	flushline();
	rom(0x9c, 0xbfc00010, 0, 0);
	for (;;)
		;
}

// The LANCE and SCSI may still write to memory after a boot.
static void stop_dma(void)
{
	if (st.model != KN02BA)
		return;
	*K1(0x1c0c0004) = 0;
	*K1(0x1c0c0000) = 4;			// CSR0 STOP
	*K1(0x1c040100) &= ~0x30000u;
}

static void __attribute__((noreturn)) second_copy(void)
{
	u32 n = copy2_end - copy2;
	vu32 *to = K1(PHYS(COPY2_BASE));

	st.second = 1;
	for (u32 i = 0; i < n; i++)
		to[i] = copy2[i];
	for (u32 i = 0; i < sizeof st / 4; i++)
		to[&st.second - _start + i] = (&st.second)[i];
	empty_d();
	flush(ISC | SWC, 0x80000000, 0x80000000 + CACHE);
	((void (*)(void))COPY2_BASE)();
	for (;;)
		;
}

void __attribute__((noreturn)) memt_main(int argc, char **argv, u32 magic, u32 callv, u32 sr)
{
	static const char *const name[] = {
		"", "DECstation 2100/3100", "DECstation 5000/200", "DECstation 5000/1xx"
	};

	if (!st.second) {
		st.sr = sr;
		st.callv = magic == REX_MAGIC ? callv : 0;
		for (int v = 0; v < 2; v++)
			for (int i = 0; i < 4; i++)
				st.vec[v][i] = K1(0x80 * v)[i];
		st.model = st.callv ? rom(0x80, 0, 0, 0) >> 16 & 0xff : KN01;
		if (st.model < KN01 || st.model > KN02BA) {
			str("MEMTEST FAIL unknown model\n");
			flushline();
			rom(0x9c, 0xbfc00010, 0, 0);
		}
	}
	vectors(1);
	if (catch()) {
		exception();
		finish();
	}
	if (!st.second) {
		arguments(argc, argv);
		if (catch()) {
			exception();
			finish();
		}
		stop_dma();
		st.start = now();
		st.size = memory_size();
		st.own_end = (PHYS(_end) + 4095) & -4096;
		str("\nMemory test: ");
		str(name[st.model]);
		str(", ");
		dec(st.size / MB);
		str(" MB\n");
		flushline();
		range(st.own_end, st.size);
		if (st.from < st.own_end && st.to > LOW)
			second_copy();
	} else
		range(LOW, st.own_end);
	finish();
}
