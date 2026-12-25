#!/usr/bin/env python3
"""Wrap a flat binary as a MIPS little-endian ECOFF OMAGIC executable, the
"a.out" the KN02-BA ROM loads by TFTP: file header, a.out header, one
.text section header, the text at offset 128. The file is padded to full
512-byte TFTP blocks, at least two: the ROM skips from the headers to the
text only while more blocks are to come, so in a one-block file it would
load the text from the end of the headers, and it gives an error when the
text ends in a short last block.
usage: mkecoff.py <text.bin> <load address> <out>"""
import struct
import sys

text = open(sys.argv[1], "rb").read()
text += bytes(-len(text) % 16)
base = int(sys.argv[2], 0)
off = 128
fh = struct.pack("<HHIIIHH", 0x0162, 1, 0, 0, 0, 56, 0x0207)
ah = struct.pack("<HHIIIIIII" + "I" * 6, 0o407, 0x020b, len(text), 0, 0, base, base,
                 base + len(text), base + len(text), 0, 0, 0, 0, 0, 0)
sh = struct.pack("<8sIIIIIIHHI", b".text", base, base, len(text), off, 0, 0, 0, 0, 0x20)
hdr = fh + ah + sh
assert len(fh) == 20 and len(ah) == 56 and len(sh) == 40
img = hdr + bytes(off - len(hdr)) + text
open(sys.argv[3], "wb").write(img + bytes(max(1024 - len(img), -len(img) % 512)))
