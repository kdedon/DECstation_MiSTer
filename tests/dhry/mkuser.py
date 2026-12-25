#!/usr/bin/env python3
"""Make a bench ELF from a static MIPSEL ECOFF program (an Ultrix a.out).

usage: mkuser.py prog stub.elf out.elf [--seed N] [--heap PAGES] [--stack PAGES]

Each page of the program gets a physical frame chosen at random (seed), as
a running system would give it; the stub (user.S, linked with page_tab and
user_sp as its last words) maps them and starts the program in user mode.
Prints the page table and the address of every jal in the text.
"""
import random
import struct
import sys

args = sys.argv[1:]
opt = {"--seed": 1, "--heap": 4, "--stack": 2}
while len(args) > 3:
    opt[args[-2]] = int(args[-1], 0)
    args = args[:-2]
prog, stub, out = args
b = open(prog, "rb").read()
magic, nscns, _, _, _, opthdr, _ = struct.unpack_from("<HHIIIHH", b, 0)
if magic != 0x0162:
    sys.exit("not a little-endian MIPS ECOFF file")
entry = struct.unpack_from("<I", b, 20 + 16)[0]
pages = {}                      # vpn -> bytearray


def page(va):
    return pages.setdefault(va >> 12, bytearray(4096))


end = 0
for i in range(nscns):
    name, _, va, size, ptr = struct.unpack_from("<8sIIII", b, 20 + opthdr + 40 * i)
    if va < 0x1000:             # .comment and the like
        continue
    for k in range(size):
        p = page(va + k)
        if ptr:
            p[(va + k) & 0xfff] = b[ptr + k]
    if va >= 0x10000000:
        end = max(end, va + size)
for k in range(opt["--heap"]):
    page(((end + 0xfff) & ~0xfff) + 4096 * k)
STACK_TOP = 0x7fff8000
for k in range(opt["--stack"]):
    page(STACK_TOP - 4096 * (k + 1))
sp = STACK_TOP - 64
st = page(sp)
struct.pack_into("<IIIII", st, sp & 0xfff, 2, sp + 32, sp + 36, 0, 0)   # argc, argv, end, envp end
st[(sp + 32) & 0xfff:(sp + 39) & 0xfff] = b"d\0\0\0" + b"10\0"

rng = random.Random(opt["--seed"])
frames = rng.sample(range(0x400, 0x1f00), len(pages))          # 4 MB .. 31 MB
tab = []
for vpn, pfn in zip(sorted(pages), frames):
    wr = vpn >= 0x10000
    tab.append((vpn, pfn, wr))
    print("page %05x -> %05x colour %02x%s" % (vpn, pfn, pfn & 0x1f, " w" if wr else ""))
if len(tab) > 63:
    sys.exit("more than 63 pages")

# stub ELF: keep its loaded segments, patch page_tab and user_sp
e = bytearray(open(stub, "rb").read())
phoff, shoff = struct.unpack_from("<II", e, 28)
phentsize, phnum, shentsize, shnum, shstrndx = struct.unpack_from("<HHHHH", e, 42)
segs = []
for i in range(phnum):
    t, off, va, pa, fsz, msz = struct.unpack_from("<IIIIII", e, phoff + 32 * i)
    if t == 1:
        segs.append([va, pa, bytearray(e[off:off + fsz]) + bytearray(msz - fsz)])
# symbols
syms = {}
for i in range(shnum):
    stype, _, _, soff, ssize, link = struct.unpack_from("<IIIIII", e, shoff + shentsize * i + 4)
    if stype == 2:
        stroff = struct.unpack_from("<I", e, shoff + shentsize * link + 16)[0]
        for k in range(ssize // 16):
            nm, val = struct.unpack_from("<II", e, soff + 16 * k)
            s = e[stroff + nm:e.index(b"\0", stroff + nm)].decode()
            syms[s] = val


def poke(addr, data):
    for va, _, d in segs:
        if va <= addr < va + len(d):
            d[addr - va:addr - va + len(data)] = data
            return
    sys.exit("symbol outside the stub")


t = b"".join(struct.pack("<II", v << 12, p << 12 | (0x400 if w else 0) | 0x200) for v, p, w in tab)
poke(syms["page_tab"], t + bytes(8))
poke(syms["user_sp"], struct.pack("<II", sp, entry))
for (vpn, pfn, _) in tab:
    segs.append([vpn << 12, pfn << 12, pages[vpn]])

# ELF32 little-endian MIPS executable: header, program headers, data
hdr = 52 + 32 * len(segs)
o = bytearray(struct.pack("<16sHHIIIIIHHHHHH", b"\x7fELF\1\1\1" + bytes(9), 2, 8, 1,
                          struct.unpack_from("<I", e, 24)[0], 52, 0, 0x1000, 52, 32, len(segs), 40, 0, 0))
pos = hdr
body = bytearray()
for va, pa, d in segs:
    o += struct.pack("<IIIIIIII", 1, pos, va, pa, len(d), len(d), 7, 4)
    body += d
    pos += len(d)
open(out, "wb").write(o + body)

text = sorted(v for v in pages if v < 0x10000)
for vpn in text:
    d = pages[vpn]
    for k in range(0, 4096, 4):
        w = struct.unpack_from("<I", d, k)[0]
        if w >> 26 == 3:
            print("jal %08x -> %08x" % ((vpn << 12) + k, ((vpn << 12) & 0xf0000000) | (w & 0x3ffffff) << 2))
