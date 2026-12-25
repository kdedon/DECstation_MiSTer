#!/usr/bin/env python3
"""Generate the LoFi (AV01B-AA) option ROM image, rtl/tc/lofi/lofi_rom.hex:
512 bytes, one per line, of the card's 32K x 8 ROM (the rest reads 0).

The ROM is one byte wide at a stride of 4 (byte n at slot offset 4n), so
the TURBOchannel header at slot offset 0x3E0 is byte 0xF8:
  0x3E0 ROM width 1, 0x3E4 stride 4, 0x3E8 size 4 (x 8 KB), 0x3EC slot
  size 1 (x 4 MB), 0x3F0-0x3FC test pattern 55 00 AA FF,
  0x400 firmware version, 0x420 vendor, 0x440 module, 8 characters each,
  0x460 firmware type "TCF0".
Ultrix's tc_option table matches the module name "AV01B-AA".

Open: whether the 5000/1xx PROM accepts a TCF0 ROM with no objects after
the header (power-up self-test, cnfg); it may want a self-test or init
object.
"""
import os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'rtl', 'tc', 'lofi',
                   'lofi_rom.hex')
SIZE = 512

rom = bytearray(SIZE)


def put(ofs, data):
    """bytes at slot offset ofs, one per word"""
    for i, b in enumerate(data):
        rom[ofs // 4 + i] = b


put(0x3E0, [1, 4, 32 // 8, 1])
put(0x3F0, [0x55, 0x00, 0xAA, 0xFF])
put(0x400, b'T1.0a   ')
put(0x420, b'DEC     ')
put(0x440, b'AV01B-AA')
put(0x460, b'TCF0')

with open(OUT, 'w') as fh:
    fh.write(''.join('%02x\n' % b for b in rom))
