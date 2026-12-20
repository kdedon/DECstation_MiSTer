/*
 *  Reference model of the HX (PMAGB-BA) slot: SFB ASIC and Bt459.
 *
 *  The SFB part is derived from GXemul's src/devices/dev_sfb.c (rpajarola
 *  fork, 05353ccd), which carries this notice:
 *
 *  Copyright (C) 2004-2009  Anders Gavare.  All rights reserved.
 *
 *  Redistribution and use in source and binary forms, with or without
 *  modification, are permitted provided that the following conditions are met:
 *
 *  1. Redistributions of source code must retain the above copyright
 *     notice, this list of conditions and the following disclaimer.
 *  2. Redistributions in binary form must reproduce the above copyright
 *     notice, this list of conditions and the following disclaimer in the
 *     documentation and/or other materials provided with the distribution.
 *  3. The name of the author may not be used to endorse or promote products
 *     derived from this software without specific prior written permission.
 *
 *  THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
 *  ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 *  IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 *  ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
 *  FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 *  DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
 *  OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 *  HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
 *  LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
 *  OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
 *  SUCH DAMAGE.
 *
 *  Changes from dev_sfb.c: 4 MB of VRAM with the slot's aliases (the second
 *  2 MB at 0x600000); the BCONT address kept as a VRAM offset; the line
 *  error kept to the register's 18 bits; register writes merge byte
 *  enables; simple-mode START writes the addressed word with the byte
 *  enables; TCCLK/VIDCLK and the interrupt are left to the bench. The
 *  Bt459 part is written from the data sheet.
 */
#pragma once
#include <cstdint>
#include <cstring>
#include <vector>

struct SfbRef {
	static const uint32_t VSIZE = 4u << 20;
	std::vector<uint8_t> vram = std::vector<uint8_t>(VSIZE);
	std::vector<uint8_t> rom;               // option ROM bytes
	uint32_t reg[32] = {};
	uint8_t copybuf[32] = {};
	uint8_t residue[8] = {};
	int copy_to_vram = 0;
	uint32_t next_ofs = 0;
	uint32_t gp[2] = {};

	SfbRef() { reg[11] = 0xffffffff; }

	static uint32_t vofs(uint32_t a) {
		a &= 0xffffff;
		return (a >> 22) ? (a & 0x3fffff) : (a & 0x1fffff);
	}
	static uint32_t bits(int r) {
		switch (r) {
		case 12: return 0x7;
		case 13: case 14: case 20: return 0xf;
		case 24: return 0x3ff;
		case 25: case 26: return 0x0fffffff;
		case 27: return 0x1ff;
		case 29: return 0x1;
		case 30: return 0xff;
		case 31: return 0x3ff;
		}
		return 0xffffffff;
	}

	void put(uint32_t ofs, uint8_t src) {
		int rop = reg[13];
		ofs &= VSIZE - 1;
		uint8_t dst = vram[ofs], pixel = 0;
		uint8_t planes = reg[10] >> (8 * (ofs & 3));
		if (rop & 1) pixel |= src & dst;
		if (rop & 2) pixel |= src & ~dst;
		if (rop & 4) pixel |= ~src & dst;
		if (rop & 8) pixel |= ~src & ~dst;
		vram[ofs] = (pixel & planes) | (dst & ~planes);
	}

	void simple(uint32_t ofs, uint32_t data, int be) {
		ofs &= ~3u;
		for (int i = 0; i < 4; i++)
			if (be & (1 << i)) put(ofs + i, data >> (8 * i));
	}

	void stipple(uint32_t ofs, uint32_t stip, bool opaque) {
		uint32_t pixels = opaque ? reg[11] : stip;
		ofs &= ~3u;
		for (int i = 0; i < 32; i++) {
			if (!(pixels & (1u << i))) continue;
			uint32_t color = (stip & (1u << i)) ? reg[8] : reg[9];
			put(ofs + i, color >> (8 * ((ofs + i) & 3)));
		}
		next_ofs = (ofs + 32) & (VSIZE - 1);
	}

	void line(uint32_t ofs, uint32_t pattern, bool opaque) {
		uint32_t b1 = reg[16], b2 = reg[17];
		int32_t error = (int32_t) reg[18] >> 14;
		int n = reg[18] & 15;
		if (n == 0) n = 16;
		for (int i = 0; i < n; i++) {
			uint32_t color = reg[8];
			bool draw = true;
			if (!(pattern & (1u << i))) {
				if (!opaque) draw = false;
				color = reg[9];
			}
			if (draw) put(ofs, color >> (8 * (ofs & 3)));
			if (error < 0) {
				ofs += (int16_t) (b1 >> 16);
				error += 2 * (b1 & 0xffff);
			} else {
				ofs += (int16_t) (b2 >> 16);
				error -= 2 * (b2 & 0xffff);
			}
			error = (int32_t) ((uint32_t) error << 14) >> 14;   /* 18 bits */
		}
		reg[18] = (uint32_t) error << 14;
		next_ofs = ofs & (VSIZE - 1);
	}

	static int cidx(int i, int shift) { return shift < 0 ? 24 - (i & ~7) + (i & 7) : i; }

	void copy(uint32_t ofs, uint32_t mask) {
		int shift = reg[14];
		if (shift & 8) shift -= 16;
		ofs = ((ofs & ~7u) - (shift < 0 ? 24 : 0)) & (VSIZE - 1);
		if (!copy_to_vram) {
			for (int i = 0; i < 32; i++)
				copybuf[cidx(i, shift)] = vram[(ofs + i) & (VSIZE - 1)];
			copy_to_vram = 1;
			return;
		}
		uint8_t pixels[40];
		uint8_t *buf = shift < 0 ? pixels : pixels + 8;
		for (int i = 0; i < 32; i++) buf[i] = copybuf[cidx(i, shift)];
		memcpy(shift < 0 ? pixels + 32 : pixels, residue, 8);
		memcpy(residue, buf + (shift < 0 ? 0 : 24), 8);
		for (int i = 0; i < 32; i++)
			if (mask & (1u << cidx(i, shift))) put(ofs + i, buf[i - shift]);
		copy_to_vram = 0;
		next_ofs = (ofs + (shift < 0 ? -8 : 32)) & (VSIZE - 1);
	}

	void operation(uint32_t ofs, uint32_t data, int be) {
		int mode = reg[12];
		ofs &= VSIZE - 1;
		switch (mode) {
		case 1: case 5: stipple(ofs, data, mode == 1); break;
		case 2: case 6: line(ofs, data, mode == 2); break;
		case 7: copy(ofs, data); break;
		default: simple(ofs, data, be);
		}
		reg[11] = 0xffffffff;
	}

	/* Slot access, addresses as in hx_slot. */
	void write(uint32_t a, uint32_t d, int be) {
		a &= 0xfffffc;
		if (a >= 0x200000) {
			uint32_t ofs = vofs(a);
			if ((reg[12] & 3) == 2) ofs = (ofs & ~3u) | ((d >> 16) & 3);
			operation(ofs, d, be);
			return;
		}
		if (a < 0x100000) return;
		if ((a >> 18) == 5 || (a >> 18) == 6) {
			if (be & 1) gp[(a >> 19) & 1] = d & 1;
			return;
		}
		if ((a >> 18) == 7) return;              /* Bt459: Bt459Ref */
		int r = (a >> 2) & 31;
		uint32_t m = 0;
		for (int i = 0; i < 4; i++) if (be & (1 << i)) m |= 0xffu << (8 * i);
		if (r < 8) {
			uint32_t o = copybuf[4*r] | copybuf[4*r+1] << 8 | copybuf[4*r+2] << 16 | (uint32_t) copybuf[4*r+3] << 24;
			uint32_t v = (o & ~m) | (d & m);
			for (int i = 0; i < 4; i++) copybuf[4*r+i] = v >> (8 * i);
			copy_to_vram = 1;
			return;
		}
		uint32_t v = (reg[r] & ~m) | (d & m);
		if (r == 30 || r == 31) return;          /* timing: the bench */
		reg[r] = v & bits(r);
		switch (r) {
		case 14: copy_to_vram = 0; break;
		case 15: next_ofs = vofs(v); break;
		case 21: operation(vofs(reg[15]), v, be); break;
		case 19: operation(next_ofs, v, be); break;
		}
	}

	uint32_t read(uint32_t a) {
		a &= 0xfffffc;
		if (a >= 0x200000) {
			uint32_t o = vofs(a);
			return vram[o] | vram[o+1] << 8 | vram[o+2] << 16 | (uint32_t) vram[o+3] << 24;
		}
		if (a < 0x100000) {
			uint32_t i = (a >> 2) & 0x1ffff;
			uint32_t b = i < rom.size() ? rom[i] : 0;
			return b * 0x01010101u;
		}
		if ((a >> 18) == 5 || (a >> 18) == 6) return gp[(a >> 19) & 1];
		int r = (a >> 2) & 31;
		if (r < 8) return copybuf[4*r] | copybuf[4*r+1] << 8 | copybuf[4*r+2] << 16 | (uint32_t) copybuf[4*r+3] << 24;
		return reg[r];
	}
};

/* Bt459 per the data sheet, as the HX wires it (byte in lane 0). */
struct Bt459Ref {
	unsigned a = 0, cnt = 0;
	uint8_t rq = 0, gq = 0;
	uint8_t pal[256][3] = {}, aux[32][3] = {};
	uint8_t ctl[16] = {}, crs[16] = {}, cram[1024] = {};
	uint32_t sar = 0;

	Bt459Ref() { ctl[1] = 0x40; ctl[3] = 0xc0; ctl[4] = 0xff; }

	bool rgbr() const { return (a >> 4) == 0x10 || ((a >> 2) == 0x60 && (a & 3)); }
	int auxi() const { return ((a >> 7) & 1) << 4 | (a & 15); }

	void write(int port, uint8_t d) {
		switch (port) {
		case 0: a = (a & 0xf00) | d; cnt = 0; break;
		case 1: a = (a & 0xff) | (d & 15) << 8; cnt = 0; break;
		case 2:
			if (rgbr()) {
				if (cnt == 0) rq = d; else if (cnt == 1) gq = d;
				else { aux[auxi()][0] = rq; aux[auxi()][1] = gq; aux[auxi()][2] = d; }
				if (cnt == 2) { cnt = 0; a = (a + 1) & 0xfff; } else cnt++;
				return;
			}
			if ((a >> 10) == 1) cram[a & 0x3ff] = d;
			else if ((a >> 4) == 0x20 && (a & 15) && !((a & 15) >= 12 && (a & 15) <= 14)) ctl[a & 15] = d;
			else if ((a >> 4) == 0x20 && (a & 15) >= 12 && (a & 15) <= 14) {
				int s = 8 * ((a & 15) - 12);
				sar = (sar & ~(0xffu << s)) | (uint32_t) d << s;
			} else if ((a >> 4) == 0x30) crs[a & 15] = d;
			a = (a + 1) & 0xfff;
			break;
		default:
			if (cnt == 0) rq = d; else if (cnt == 1) gq = d;
			else { pal[a & 255][0] = rq; pal[a & 255][1] = gq; pal[a & 255][2] = d; }
			if (cnt == 2) { cnt = 0; a = (a & 0xf00) | ((a + 1) & 0xff); } else cnt++;
		}
	}

	uint8_t read(int port) {
		uint8_t v = 0;
		switch (port) {
		case 0: cnt = 0; return a & 255;
		case 1: cnt = 0; return a >> 8;
		case 2:
			if (rgbr()) {
				v = aux[auxi()][cnt];
				if (cnt == 2) { cnt = 0; a = (a + 1) & 0xfff; } else cnt++;
				return v;
			}
			if ((a >> 10) == 1) v = cram[a & 0x3ff];
			else if ((a >> 4) == 0x20) {
				int r = a & 15;
				if (r == 0) v = 0x4a;
				else if (r == 8 || r == 9) v = ctl[r] & 15;
				else if (r == 11) v = ctl[11] & 0xf7;   /* comparator bit: the bench */
				else if (r >= 12 && r <= 14) v = sar >> (8 * (r - 12));
				else v = ctl[r];
			} else if (a == 0x220) v = 0xb0;
			else if ((a >> 4) == 0x30) v = crs[a & 15];
			a = (a + 1) & 0xfff;
			return v;
		default:
			v = pal[a & 255][cnt];
			if (cnt == 2) { cnt = 0; a = (a & 0xf00) | ((a + 1) & 0xff); } else cnt++;
			return v;
		}
	}

	/* RGB of active pixel (x, y) with pixel value p; frame counter for blink. */
	uint32_t rgb(int x, int y, uint8_t p, int xbias, int ybias, unsigned fc) const {
		int rate = (ctl[1] >> 2) & 3;
		bool blink_on = rate == 0 ? ((fc >> 4) & 3) == 0 : rate == 1 ? !((fc >> 4) & 1) :
			rate == 2 ? !((fc >> 5) & 1) : !((fc >> 6) & 1);
		uint8_t rmask = ctl[4] & ~(blink_on ? 0 : ctl[6]);
		int cx = (crs[1] | (crs[2] & 15) << 8) - xbias;
		int cyr = crs[3] | (crs[4] & 15) << 8;
		int cy = ((cyr >> 6) == 0x3f ? cyr - 4096 : cyr) - ybias;
		int ccr = crs[0], code = 0;
		int dx = x - cx, dy = y - cy;
		if (dx >= 0 && dx < 64 && dy >= 0 && dy < 64) {
			int c = (cram[dy * 16 + dx / 4] >> (6 - 2 * (dx & 3))) & 3;
			c &= ((ccr >> 7) & 1) << 1 | ((ccr >> 6) & 1);
			if (ctl[3] & 2) c = (c & 2) ? (2 | (c & 1)) : 0;
			code = c;
		}
		int wx = (crs[5] | (crs[6] & 15) << 8) - (xbias + 1);
		int wy = (crs[7] | (crs[8] & 15) << 8) - (ybias + 1);
		int ww = (crs[9] | (crs[10] & 15) << 8) + 8, wh = (crs[11] | (crs[12] & 15) << 8) + 2;
		int th = (ccr >> 1) & 3, xc = cx + 31, yc = cy + 31;
		bool xh = x - wx >= 0 && x - wx < ww && y - wy >= 0 && y - wy < wh &&
			((x - xc >= -th && x - xc <= th) || (y - yc >= -th && y - yc <= th));
		int xcode = xh ? (ccr >> 4) & 3 : 0;
		code = (ccr & 8) ? (code | xcode) : (code ^ xcode);
		if ((ccr & 1) && !blink_on) code = 0;
		const uint8_t *c;
		if (code) c = aux[16 + code];
		else if ((ctl[1] & 0x20) && !(ctl[3] & 4) && !(ctl[10] & 1)) c = aux[0];
		else c = pal[p & rmask];
		return (uint32_t) c[0] << 16 | c[1] << 8 | c[2];
	}
};
