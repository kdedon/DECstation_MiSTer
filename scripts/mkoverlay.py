#!/usr/bin/env python3
"""Generate the SCSI debug overlay's ROMs (rtl/fit/dbg_overlay.sv):
dbg_font.hex   512 x 8: glyphs for ASCII 0x20-0x5F, 8 lines each (bit 7 left),
               taken from the console font given (default Lat15-VGA8)
dbg_layout.mem 2048 x 10 (binary): two pages (SCSI, CPU) of 16 rows x 64
               cells; bit 9 clear: an ASCII character; set: a hex digit,
               word [8:3], nibble [2:0]
The debug words (kmin_core dbg_scsi 0-23, dbg_cpu 32-63) are named in W;
the pages in ROWS (SCSI) and CROWS (CPU).
"""
import gzip
import os
import sys

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'rtl', 'fit')
FONT = sys.argv[1] if len(sys.argv) > 1 else '/usr/share/consolefonts/Lat15-VGA8.psf.gz'

W = {name: i for i, name in enumerate([
    'cmds', 'regs', 'tc', 'cfg', 'err', 'ptr', 'next', 'csr', 'sir', 'simr', 'dma',
    'bus', 'cdb0', 'cdb1', 'cdb2', 'lba', 'blocks', 'sd', 'sense', 'cnt', 'tape', 'tlen',
    'units', 'tpos'])}
W.update({name: 32 + i for i, name in enumerate([
    'pc', 'pg0', 'pg1', 'pg2', 'pg3', 'pg4', 'pg5', 'pg6', 'pg7', 'epc', 'cause', 'sr', 'bva',
    'exc0', 'exc1', 'exc2', 'exc3', 'ints', 'berr', 'berra', 'mer', 'aer', 'tocfg', 'bootr',
    'rtc', 's1cnt', 's1last', 's1tptr', 's1dcnt', 's0cnt', 'hxsig', 'hxufr'])})
W.update({'kbd': 24, 'hxfl': 25, 'hxn': 26, 'hxv0': 27, 'key': 28, 'keyms': 29, 'lktx': 30,
          's1int': 31})
# words 28-31 on the SCSI page: CD audio (kmin_cdda)
W.update({'cd': 28, 'cdn': 29, 'cdlr': 30, 'cdu': 31})


def f(word, hi, lo=None):
    """hex digits of a word, nibble hi down to lo"""
    return ('F', W[word], hi, hi if lo is None else lo)


ROWS = [
    ['SCSI  53C94 / IOASIC DMA / TARGETS'],
    ['CMDS ', f('cmds', 7, 6), ' ', f('cmds', 5, 4), ' ', f('cmds', 3, 2), ' ', f('cmds', 1, 0),
     '  STAT ', f('regs', 7, 6), ' INTR ', f('regs', 5, 4), ' STEP ', f('regs', 2),
     ' FFLG ', f('regs', 1, 0)],
    ['TC ', f('tc', 7, 4), ' START ', f('tc', 3, 0), '  CFG ', f('cfg', 7, 6), ' ', f('cfg', 5, 4),
     ' ', f('cfg', 3, 2), '  DEST ', f('cfg', 0), '  ENG ', f('dma', 1, 0)],
    ['ERR ILL ', f('err', 7, 6), ' SELTO ', f('err', 5, 4), ' GE ', f('err', 3, 2),
     ' PHASE ', f('err', 1, 0)],
    ['DMA PTR ', f('ptr', 7, 0), ' NEXT ', f('next', 7, 0), ' SCR ', f('dma', 3),
     ' FL ', f('dma', 2), ' OVR ', f('dma', 7, 6), ' DIR ', f('dma', 5, 4)],
    ['CSR ', f('csr', 7, 0), ' SIR ', f('sir', 7, 0), ' SIMR ', f('simr', 7, 0)],
    [''],
    ['TGT ', f('bus', 6), ' LUN ', f('bus', 4), ' REQ.PH ', f('bus', 7), ' BSY.ATN.IDFY ',
     f('bus', 5), ' ST ', f('bus', 3), ' TP ', f('bus', 2), ' STATUS ', f('bus', 1, 0)],
    ['CDB ', f('cdb0', 7, 0), ' ', f('cdb1', 7, 0), ' ', f('cdb2', 7, 0)],
    ['SD LBA ', f('lba', 7, 0), ' BLOCKS ', f('blocks', 7, 0), ' REQS ', f('sd', 1, 0)],
    ['SD RO ', f('units', 7, 6), ' RQ ', f('units', 5, 4), ' ACK ', f('units', 3, 2), ' MNT ',
     f('units', 1, 0), ' ST ', f('sd', 3), ' N ', f('sd', 2), '  FETCH ', f('cnt', 0)],
    ['SENSE ID ', f('sense', 7), ' KEY ', f('sense', 6), ' ASC ', f('sense', 5, 4), ' ASCQ ',
     f('sense', 3, 2), ' FL ', f('sense', 1), ' UA ', f('sd', 7, 6)],
    ['CHECKS ', f('cnt', 7, 6), ' UA ', f('cnt', 5, 4), ' BADOP ', f('cnt', 3, 2)],
    ['TAPE FILE ', f('tape', 7, 4), ' REC ', f('tape', 3, 0), ' LEN ', f('tlen', 7, 0),
     ' POS ', f('tpos', 7, 0), ' ST ', f('sd', 5, 4)],
    ['CD PLAY.PAUSE.DATA.RD ', f('cd', 7), ' PORTS ', f('cd', 6), ' PLAY ', f('cd', 5, 4),
     ' AHEAD ', f('cd', 3, 0), ' VOL ', f('cdu', 3, 2), ' ', f('cdu', 1, 0)],
    ['CD SECTORS ', f('cdn', 7, 0), ' NODATA ', f('cdu', 7, 4), ' L ', f('cdlr', 7, 4), ' DRY ',
     f('cdlr', 3, 2), ' MAXWAIT ', f('cdlr', 1, 0)],
]


CROWS = [
    ['KEY ', f('key', 7, 4), ' D ', f('key', 3), ' E ', f('key', 2), ' CODE ', f('key', 1, 0),
     ' MS ', f('keyms', 5, 0), ' LKTX ', f('lktx', 7, 4), ' LAST ', f('keyms', 7, 6), ' ARX ',
     f('lktx', 3, 0)],
    ['PC ', f('pc', 7, 0), '  INT ', f('ints', 7, 6), '  INSTR/64K ', f('ints', 5, 0),
     '  USER FRAMES ', f('s1int', 5, 4)],
    ['PAGES', ' ', f('pg0', 4, 0), ' ', f('pg1', 4, 0), ' ', f('pg2', 4, 0), ' ', f('pg3', 4, 0),
     ' ', f('pg4', 4, 0), ' ', f('pg5', 4, 0), ' ', f('pg6', 4, 0), ' ', f('pg7', 4, 0)],
    ['EPC ', f('epc', 7, 0), ' CAUSE ', f('cause', 7, 0), ' SR ', f('sr', 7, 0)],
    ['BADVA ', f('bva', 7, 0), '  LAST EXC ', f('exc3', 3, 2), '  ALL ', f('exc3', 1, 0)],
    ['INT ', f('exc0', 7, 6), ' MOD ', f('exc0', 5, 4), ' TLBL ', f('exc0', 3, 2), ' TLBS ',
     f('exc0', 1, 0), ' ADEL ', f('exc1', 7, 6), ' ADES ', f('exc1', 5, 4)],
    ['IBE ', f('exc1', 3, 2), ' DBE ', f('exc1', 1, 0), ' SYS ', f('exc2', 7, 6), ' BP ',
     f('exc2', 5, 4), ' RI ', f('exc2', 3, 2), ' CPU ', f('exc2', 1, 0), ' OV ', f('exc3', 7, 6),
     ' OTHER ', f('exc3', 5, 4)],
    ['SIR ', f('sir', 7, 0), ' SIMR ', f('simr', 7, 0), ' CSR ', f('csr', 7, 0)],
    ['RTC A ', f('rtc', 7, 6), ' B ', f('rtc', 5, 4), ' C ', f('rtc', 3, 2), ' PF ', f('rtc', 1, 0),
     '  HX SEED ', f('hxv0', 5, 0), ' FRAME ', f('hxfl', 5, 0), ' SK ', f('hxfl', 6)],
    ['SCC1 AW ', f('s1cnt', 7, 6), ' AR ', f('s1cnt', 5, 4), ' BW ', f('s1cnt', 3, 2), ' BR ',
     f('s1cnt', 1, 0), '  TXA ', f('s1last', 7, 6), ' TXB ', f('s1last', 5, 4)],
    ['SCC1 DMA RR0 ', f('s1last', 3, 2), ' ST ', f('s1last', 1, 0), ' TPTR ', f('s1tptr', 7, 0),
     ' TX ', f('s1dcnt', 7, 4), ' RX ', f('s1dcnt', 3, 0)],
    ['SCC0 AW ', f('s0cnt', 7, 6), ' AR ', f('s0cnt', 5, 4), ' BW ', f('s0cnt', 3, 2), ' BR ',
     f('s0cnt', 1, 0), '  S1IRQ ', f('s1int', 3, 0), ' AINT ', f('s1int', 7), ' BINT ',
     f('s1int', 6)],
    ['BUSERR ', f('berr', 7, 4), ' TIMEOUT ', f('berr', 3, 0), ' LAST ', f('berra', 7, 0)],
    ['MER ', f('mer', 7, 0), ' ERRADR ', f('aer', 7, 0), ' TOCFG ', f('tocfg', 7, 0)],
    ['BOOT ', f('bootr', 7, 0), '  LK401 ', f('kbd', 4), ' LEDS WAIT ', f('kbd', 3), ' CMPS ',
     f('kbd', 2), ' LOCK ', f('kbd', 1), ' HOLD ', f('kbd', 0)],
    ['HX SIG ', f('hxsig', 5, 0), ' TEST ', f('hxsig', 7, 6), ' CR2 ', f('hxufr', 7, 6),
     ' UFR ', f('hxufr', 3, 0), ' N ', f('hxn', 5, 0), ' K ', f('hxv0', 7, 6), ' D ',
     f('hxn', 7, 6)],
]


def page(rows):
    cells = []
    for r in range(16):
        row = []
        for seg in (rows[r] if r < len(rows) else []):
            if isinstance(seg, str):
                row += [ord(c) for c in seg.upper()]
            else:
                _, w, hi, lo = seg
                row += [0x200 | (w << 3) | n for n in range(hi, lo - 1, -1)]
        assert len(row) <= 64, (r, len(row))
        cells += row + [0x20] * (64 - len(row))
    return cells


def layout():
    return page(ROWS) + page(CROWS)


def font():
    with gzip.open(FONT, 'rb') as fh:
        d = fh.read()
    if d[:2] == b'\x36\x04':                       # PSF1
        mode, h = d[2], d[3]
        n = 512 if mode & 1 else 256
        glyphs = [d[4 + i * h:4 + (i + 1) * h] for i in range(n)]
        umap = {}
        if mode & 2:
            p = 4 + n * h
            for g in range(n):
                while True:
                    u = int.from_bytes(d[p:p + 2], 'little')
                    p += 2
                    if u == 0xFFFF:
                        break
                    if u != 0xFFFE:
                        umap.setdefault(u, g)
    else:
        raise SystemExit('PSF1 font expected')
    assert h == 8, 'an 8-line font expected'
    out = []
    for c in range(0x20, 0x60):
        out += list(glyphs[umap.get(c, c)])
    return out


def main():
    with open(os.path.join(OUT, 'dbg_layout.mem'), 'w') as fh:
        fh.write(''.join(format(v, '010b') + '\n' for v in layout()))
    with open(os.path.join(OUT, 'dbg_font.hex'), 'w') as fh:
        fh.write(''.join('%02x\n' % v for v in font()))


if __name__ == '__main__':
    main()
