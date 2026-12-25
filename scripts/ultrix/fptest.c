/* fptest: FPU arithmetic check. cc -std -o fptest fptest.c; ./fptest > out
 * Compare out with fptest.ultrix.expected (Ultrix libc spells inf and -0
 * differently). -std is needed: K&R mode does float arithmetic in double,
 * and -float makes unsuffixed constants single precision.
 * fptest.expected was made on an IEEE host (gcc -O0
 * -std=gnu89 -ffp-contract=off). The hex words are exact; the %.17g text
 * depends on the C library's printing.
 * Covers ADD, SUB, MUL, DIV in S and D (also exponents equal or one apart
 * with cancellation), CVT.S.D, CVT.D.S, CVT.W.S, CVT.W.D, CVT.S.W,
 * CVT.D.W, compares, a series and a Newton iteration. Operands stay normal
 * and results finite, so no trap is taken. */
#include <stdio.h>

union du { double d; unsigned int w[2]; };      /* little-endian: w[1] high */
union fu { float f; unsigned int w; };

unsigned int seed = 12345, sum;

unsigned int rnd() { seed = seed * 1103515245 + 12345; return seed; }

mix(w) unsigned int w; { sum = ((sum << 5) | (sum >> 27)) ^ w; }

/* a normal double with exponent 1023 + e, random fraction */
double mkd(e) int e; {
	union du u;
	u.w[0] = rnd(); u.w[1] = (rnd() & 0x800fffff) | ((unsigned)(1023 + e) << 20);
	return u.d;
}

float mkf(e) int e; {
	union fu u;
	u.w = (rnd() & 0x807fffff) | ((unsigned)(127 + e) << 23);
	return u.f;
}

pd(n, x) char *n; double x; {
	union du u; u.d = x;
	printf("%-14s %08x%08x %.17g\n", n, u.w[1], u.w[0], x);
	mix(u.w[0]); mix(u.w[1]);
}

pf(n, x) char *n; float x; {
	union fu u; u.f = x;
	printf("%-14s %08x %.9g\n", n, u.w, (double)x);
	mix(u.w);
}

pi(n, i) char *n; int i; {
	printf("%-14s %08x %d\n", n, (unsigned)i, i);
	mix((unsigned)i);
}

double da[8], db[8];
float fa[8], fb[8];
int iw[8] = { 0, 1, -1, 2147483647, -2147483647 - 1, 16777217, -16777217, 123456789 };

main() {
	double d, x, y; float f, g, h; int i, k, n; union du u; union fu v;
	char nm[32];

	/* fixed cases */
	da[0] = 1.0; db[0] = 1.0 - 1.0 / 4503599627370496.0;      /* 1 - 2^-52 */
	da[1] = 1.5; db[1] = 0.75;
	da[2] = 3.0; db[2] = 1.0 / 3.0;
	da[3] = 1e300; db[3] = 1e-300;
	da[4] = -2.5; db[4] = 2.5;
	da[5] = 1048576.0; db[5] = 1048575.9999999999;
	da[6] = 0.1; db[6] = 0.2;
	u.w[0] = 0; u.w[1] = 0x80000000; da[7] = u.d; db[7] = 0.0;	/* -0 by bits, not a constant */
	for (i = 0; i < 8; i++) {
		fa[i] = da[i] > 1e30 || da[i] < -1e30 ? 1e30 : da[i];
		fb[i] = db[i] < 1e-30 && db[i] > -1e-30 && db[i] != 0.0 ? 1e-30 : db[i];
	}
	for (i = 0; i < 8; i++) {
		sprintf(nm, "add.d %d", i); pd(nm, da[i] + db[i]);
		sprintf(nm, "sub.d %d", i); pd(nm, da[i] - db[i]);
		sprintf(nm, "mul.d %d", i); pd(nm, da[i] * db[i]);
		if (db[i] != 0.0) { sprintf(nm, "div.d %d", i); pd(nm, da[i] / db[i]); }
		sprintf(nm, "add.s %d", i); pf(nm, fa[i] + fb[i]);
		sprintf(nm, "sub.s %d", i); pf(nm, fa[i] - fb[i]);
		sprintf(nm, "mul.s %d", i); pf(nm, fa[i] * fb[i]);
		if (fb[i] != 0.0) { sprintf(nm, "div.s %d", i); pf(nm, fa[i] / fb[i]); }
		sprintf(nm, "cvt.s.d %d", i); f = da[i] > 1e30 ? 1e30 : da[i] < 1e-30 && da[i] > 0.0 ? 1e-30 : da[i]; pf(nm, f);
		sprintf(nm, "cvt.d.s %d", i); d = fb[i]; pd(nm, d);
		sprintf(nm, "cmp.d %d", i);
		pi(nm, (da[i] < db[i]) | (da[i] <= db[i]) << 1 | (da[i] == db[i]) << 2 | (da[i] > db[i]) << 3);
		sprintf(nm, "cmp.s %d", i);
		pi(nm, (fa[i] < fb[i]) | (fa[i] <= fb[i]) << 1 | (fa[i] == fb[i]) << 2 | (fa[i] > fb[i]) << 3);
	}
	for (i = 0; i < 8; i++) {
		sprintf(nm, "cvt.d.w %d", i); d = iw[i]; pd(nm, d);
		sprintf(nm, "cvt.s.w %d", i); f = iw[i]; pf(nm, f);
	}
	d = 2147483647.0; k = d; pi("cvt.w.d max", k);
	d = -2147483648.0; k = d; pi("cvt.w.d min", k);
	d = -2147483647.9; k = d; pi("cvt.w.d -frac", k);
	d = 0.9999999999; k = d; pi("cvt.w.d <1", k);
	f = 2147483520.0; k = f; pi("cvt.w.s big", k);
	f = -2147483648.0; k = f; pi("cvt.w.s min", k);
	f = -16777215.5; k = f; pi("cvt.w.s -frac", k);
	f = 0.4999999; k = f; pi("cvt.w.s <1", k);

	/* series: sum 1/k^2 and 1/k forward and backward, e by its series */
	x = 0.0; f = 0.0;
	for (k = 1; k <= 2000; k++) { x += 1.0 / ((double)k * k); f += (float)1.0 / ((float)k * k); }
	pd("zeta2.d", x); pf("zeta2.s", f);
	x = 0.0; f = 0.0;
	for (k = 2000; k >= 1; k--) { x += 1.0 / k; f += (float)1.0 / k; }
	pd("harm.d", x); pf("harm.s", f);
	x = 1.0; y = 1.0;
	for (k = 1; k < 25; k++) { y = y / k; x = x + y; }
	pd("e.d", x);
	/* Newton: sqrt(2) and 1/3 without SQRT */
	x = 1.0; for (k = 0; k < 8; k++) x = (x + 2.0 / x) * 0.5; pd("sqrt2.d", x);
	f = (float)1.0; for (k = 0; k < 6; k++) f = (f + (float)2.0 / f) * (float)0.5; pf("sqrt2.s", f);
	x = 0.3; for (k = 0; k < 6; k++) x = x * (2.0 - 3.0 * x); pd("third.d", x);

	/* random operands; exponents 0, 1 or up to 60 apart; checksums only */
	for (n = 0; n < 6; n++) {
		sum = 0;
		for (k = 0; k < 20000; k++) {
			int e1 = (int)(rnd() % 41) - 20, de;
			i = rnd() % 8;
			de = i < 3 ? 0 : i < 6 ? (i & 1 ? 1 : -1) : (int)(rnd() % 121) - 60;
			switch (n) {
			case 0:                         /* add.d, sub.d */
				x = mkd(e1); y = mkd(e1 + de);
				u.d = x + y; mix(u.w[0]); mix(u.w[1]);
				u.d = x - y; mix(u.w[0]); mix(u.w[1]);
				mix((x < y) | (x == y) << 1 | (x <= y) << 2);
				break;
			case 1:                         /* near cancellation, d */
				x = mkd(e1); u.d = x; u.w[0] ^= rnd() & 0xff;
				if (de == 1) u.w[1] += 1 << 20;
				y = u.d;
				u.d = x - y; mix(u.w[0]); mix(u.w[1]);
				u.d = y - x; mix(u.w[0]); mix(u.w[1]);
				mix((x < y) | (x == y) << 1);
				break;
			case 2:                         /* add.s, sub.s, cancellation */
				f = mkf(e1); g = de == 0 && (k & 1) ? f : mkf(e1 + de);
				if (de == 0 && (k & 1)) { v.f = g; v.w ^= rnd() & 0xf; g = v.f; }
				h = f + g; v.f = h; mix(v.w);
				h = f - g; v.f = h; mix(v.w);
				mix((f < g) | (f == g) << 1 | (f <= g) << 2);
				break;
			case 3:                         /* mul, div */
				x = mkd(e1 / 2); y = mkd(de / 4);
				u.d = x * y; mix(u.w[0]); mix(u.w[1]);
				u.d = x / y; mix(u.w[0]); mix(u.w[1]);
				f = mkf(e1 / 2); g = mkf(de / 4);
				h = f * g; v.f = h; mix(v.w);
				h = f / g; v.f = h; mix(v.w);
				break;
			case 4:                         /* cvt.s.d, cvt.d.s */
				x = mkd(e1 * 3); f = x; v.f = f; mix(v.w);
				f = mkf(e1 * 3); x = f; u.d = x; mix(u.w[0]); mix(u.w[1]);
				break;
			case 5:                         /* cvt.w.x, cvt.x.w */
				x = mkd((int)(rnd() % 31) - 2); i = x; mix((unsigned)i);
				i = -x; mix((unsigned)i);
				f = mkf((int)(rnd() % 31) - 2); i = f; mix((unsigned)i);
				i = rnd(); x = i; u.d = x; mix(u.w[0]); mix(u.w[1]);
				f = i; v.f = f; mix(v.w);
				i >>= rnd() % 31; f = i; v.f = f; mix(v.w);
				break;
			}
		}
		printf("random %d       %08x\n", n, sum);
	}
	exit(0);
}
