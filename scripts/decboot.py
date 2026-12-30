#!/usr/bin/env python3
"""Network boot server for the DECstation 5000/1xx core: BOOTP and TFTP (the
KN02-BA ROM's "boot 3/tftp"), with the ARP the ROM needs, and MOP load
("boot 3/mop"), at the Ethernet level, so no address is configured on the
host.

On the MiSTer, after the core is loaded with Network interface = tap0 (Main creates
tap0 at each core load), as root:

    python3 decboot.py --dir /media/fat/games/DECstation5k/boot [--bootfile netbsd.pmax]

In the simulation bench (tb/kmin +net=...) it runs with --pipe: frames on
stdin as a 2-byte big-endian length and the frame; for each, it writes a
2-byte count and that many frames the same way.

The server is SERVER (10.0.9.1) with Ethernet address 02:00:0a:00:09:01;
every BOOTP request gets CLIENT (10.0.9.2) and the file it names, or
--bootfile. TFTP serves files from --dir in 512-byte blocks (read only,
names relative to --dir). The ROM loads ECOFF images ("a.out": OMAGIC,
NMAGIC or ZMAGIC) by TFTP; an ELF kernel needs elf2ecoff first.

MOP: a Request Program (multicast) gets an Assistance Volunteer; the
directed one gets the image in Memory Load messages, each sent when the
ROM asks for it, then Parameter Load with Transfer Address (no parameters;
the ROM rejects Memory Load with Transfer Address). The image is the
named file (or --bootfile): an ECOFF is sent as its text and data at their
addresses with the entry as transfer address, as mopa.out would make it;
anything else is sent raw to --mop-load.
"""
import argparse
import os
import socket
import struct
import sys

SERVER = bytes([10, 0, 9, 1])
CLIENT = bytes([10, 0, 9, 2])
MASK = bytes([255, 255, 255, 0])
SMAC = bytes([0x02, 0x00, 0x0a, 0x00, 0x09, 0x01])
BCAST = b"\xff" * 6
MOP_DL = 0x6001
C_MLD, C_ASV, C_RPR, C_RML, C_PLT = 2, 3, 8, 10, 20
MOP_DATA = 1000


def log(*a):
    print("decboot:", *a, file=sys.stderr, flush=True)


def csum(b):
    if len(b) & 1:
        b += b"\0"
    s = sum(struct.unpack("!%dH" % (len(b) // 2), b))
    while s >> 16:
        s = (s & 0xffff) + (s >> 16)
    return ~s & 0xffff


def ether(dst, etype, payload):
    f = dst + SMAC + struct.pack("!H", etype) + payload
    return f + b"\0" * max(0, 60 - len(f))


def udp(dst_mac, dst_ip, sport, dport, data):
    u = struct.pack("!HHHH", sport, dport, 8 + len(data), 0) + data
    ph = SERVER + dst_ip + struct.pack("!BBH", 0, 17, len(u))
    c = csum(ph + u) or 0xffff
    u = u[:6] + struct.pack("!H", c) + u[8:]
    ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(u), 0, 0, 64, 17, 0, SERVER, dst_ip)
    ip = ip[:10] + struct.pack("!H", csum(ip)) + ip[12:]
    return ether(dst_mac, 0x0800, ip + u)


class Server:
    def __init__(self, root, bootfile, mop_load=0x80700000):
        self.root, self.bootfile, self.mop_load = root, bootfile, mop_load
        self.mop = {}        # client MAC -> [image, load, transfer, count, offset, done]
        self.xfer = {}       # (client port) -> [data, last block sent, server port]
        self.next_port = 2000

    def path(self, name):
        name = name.lstrip("/")
        p = os.path.realpath(os.path.join(self.root, name))
        r = os.path.realpath(self.root)
        if p != r and p.startswith(r + os.sep) and os.path.isfile(p):
            return p
        return None

    def frame(self, f):
        """Replies to one received frame."""
        if len(f) < 14:
            return []
        etype = struct.unpack("!H", f[12:14])[0]
        if etype == 0x0806:
            return self.arp(f)
        if etype == 0x0800:
            return self.ip(f)
        if etype == MOP_DL:
            return self.mopdl(f)
        return []

    def image(self, p):
        """(bytes, load address, transfer address) of a boot file for MOP."""
        d = open(p, "rb").read()
        if len(d) >= 76 and struct.unpack_from("<H", d, 0)[0] == 0x162:
            nscns, opthdr = struct.unpack_from("<H", d, 2)[0], struct.unpack_from("<H", d, 16)[0]
            magic, vstamp, ts, ds, bs, entry, tstart, dstart = struct.unpack_from("<HHIIIIII", d, 20)
            if magic in (0o413, 0o443):
                off = 0
            elif vstamp < 23:
                off = (20 + opthdr + nscns * 40 + 7) & ~7
            else:
                off = (20 + opthdr + nscns * 40 + 15) & ~15
            body = d[off:off + ts] + bytes(dstart - tstart - ts) + d[off + ts:off + ts + ds]
            return body, tstart, entry
        return d, self.mop_load, self.mop_load

    def mopmsg(self, cmac, ld):
        img, base, xfer, n, off, _ = ld
        k = min(MOP_DATA, len(img) - off)
        if k > 0:
            m = bytes([C_MLD, n & 0xff]) + struct.pack("<I", base + off) + img[off:off + k]
        else:
            ld[5] = True
            m = bytes([C_PLT, n & 0xff, 0]) + struct.pack("<I", xfer)
        return ether(cmac, MOP_DL, struct.pack("<H", len(m)) + m)

    def mopdl(self, f):
        n = struct.unpack_from("<H", f, 14)[0] if len(f) >= 16 else 0
        m, dst, cmac = f[16:16 + n], f[0:6], f[6:12]
        if not m:
            return []
        if m[0] == C_RPR and len(m) >= 5:
            ln = 0 if m[4] == 0xff else m[4]
            name = m[5:5 + ln].decode("ascii", "replace") or self.bootfile
            p = self.path(name)
            log("MOP request program %r from %s (%s) -> %s" % (
                name, cmac.hex(":"), "multicast" if dst[0] & 1 else "directed",
                "found" if p else "not found"))
            if p is None:
                return []
            if dst[0] & 1:
                m = bytes([C_ASV])
                return [ether(cmac, MOP_DL, struct.pack("<H", len(m)) + m)]
            img, base, xfer = self.image(p)
            log("MOP load %d bytes at 0x%x, transfer 0x%x" % (len(img), base, xfer))
            ld = [img, base, xfer, 0, 0, False]
            self.mop[cmac] = ld
            return [self.mopmsg(cmac, ld)]
        if m[0] == C_RML and len(m) >= 2 and cmac in self.mop:
            ld = self.mop[cmac]
            if m[1] == (ld[3] + 1) & 0xff:
                if ld[5]:
                    log("MOP load done")
                    del self.mop[cmac]
                    return []
                ld[4] += min(MOP_DATA, len(ld[0]) - ld[4])
                ld[3] += 1
            elif m[1] != ld[3] & 0xff:
                return []
            return [self.mopmsg(cmac, ld)]
        log("MOP code %d from %s ignored" % (m[0], cmac.hex(":")))
        return []

    def arp(self, f):
        a = f[14:42]
        if len(a) < 28 or a[6:8] != b"\0\1" or a[24:28] != SERVER:
            return []
        sha, spa = a[8:14], a[14:18]
        log("ARP who-has %s from %s" % (socket.inet_ntoa(SERVER), sha.hex(":")))
        r = b"\0\1\x08\0\6\4\0\2" + SMAC + SERVER + sha + spa
        return [ether(sha, 0x0806, r)]

    def ip(self, f):
        p = f[14:]
        ihl = (p[0] & 15) * 4
        if p[0] >> 4 != 4 or p[9] != 17 or len(p) < ihl + 8:
            return []
        src_ip, dst_ip = p[12:16], p[16:20]
        sport, dport, ulen = struct.unpack("!HHH", p[ihl:ihl + 6])
        data = p[ihl + 8:ihl + ulen]
        smac = f[6:12]
        if dport == 67:
            return self.bootp(data, smac)
        if dst_ip != SERVER:
            return []
        if dport == 69:
            return self.rrq(data, smac, src_ip, sport)
        x = self.xfer.get(sport)
        if x and dport == x[2]:
            return self.ack(data, smac, src_ip, sport, x)
        return []

    def bootp(self, m, cmac):
        if len(m) < 236 or m[0] != 1:
            return []
        want = m[108:236].split(b"\0")[0].decode("ascii", "replace")
        name = want or self.bootfile
        ok = self.path(name) is not None
        log("BOOTP from %s, file %r -> %s" % (m[28:34].hex(":"), want, name if ok else "not found"))
        r = bytearray(300)
        r[0:4] = b"\2\1\6\0"
        r[4:8] = m[4:8]
        r[16:20] = CLIENT
        r[20:24] = SERVER
        r[28:44] = m[28:44]
        r[44:44 + 6] = b"mister"
        fn = name.encode()[:127] if ok else b""
        r[108:108 + len(fn)] = fn
        r[236:240] = b"\x63\x82\x53\x63"
        opt = b"\x01\x04" + MASK + b"\xff"
        r[240:240 + len(opt)] = opt
        return [udp(cmac, b"\xff" * 4, 67, 68, bytes(r))]

    def rrq(self, m, cmac, cip, cport):
        if len(m) < 4 or struct.unpack("!H", m[:2])[0] != 1:
            return [udp(cmac, cip, 69, cport, struct.pack("!HH", 5, 4) + b"read only\0")]
        parts = m[2:].split(b"\0")
        name = parts[0].decode("ascii", "replace")
        p = self.path(name) or self.path(self.bootfile if not name else name)
        port = self.next_port
        self.next_port = 2000 + (self.next_port - 1999) % 30000
        if p is None:
            log("TFTP %r not found" % name)
            return [udp(cmac, cip, port, cport, struct.pack("!HH", 5, 1) + b"file not found\0")]
        data = open(p, "rb").read()
        log("TFTP %r: %d bytes" % (name, len(data)))
        x = [data, 1, port]
        self.xfer[cport] = x
        return [self.block(cmac, cip, cport, x)]

    def block(self, cmac, cip, cport, x):
        n = x[1]
        d = x[0][(n - 1) * 512:n * 512]
        return udp(cmac, cip, x[2], cport, struct.pack("!HH", 3, n & 0xffff) + d)

    def ack(self, m, cmac, cip, cport, x):
        if len(m) < 4 or struct.unpack("!H", m[:2])[0] != 4:
            return []
        b = struct.unpack("!H", m[2:4])[0]
        if b == x[1] & 0xffff:
            if (x[1] - 1) * 512 + 512 > len(x[0]):
                log("TFTP done, %d blocks" % x[1])
                del self.xfer[cport]
                return []
            x[1] += 1
        return [self.block(cmac, cip, cport, x)]


def pipe_loop(srv):
    i, o = sys.stdin.buffer, sys.stdout.buffer
    while True:
        h = i.read(2)
        if len(h) < 2:
            return
        f = i.read(struct.unpack("!H", h)[0])
        out = srv.frame(f)
        o.write(struct.pack("!H", len(out)))
        for r in out:
            o.write(struct.pack("!H", len(r)) + r)
        o.flush()


def raw_loop(srv, iface):
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0003))
    s.bind((iface, 0))
    log("serving on", iface)
    while True:
        f, addr = s.recvfrom(2048)
        if addr[2] == 4:         # PACKET_OUTGOING: our own
            continue
        for r in srv.frame(f):
            s.send(r)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--dir", default=".", help="boot file directory")
    ap.add_argument("--bootfile", default="boot", help="file for a request naming none")
    ap.add_argument("--mop-load", type=lambda x: int(x, 0), default=0x80700000,
                    help="MOP load and transfer address of a file that is not ECOFF")
    ap.add_argument("--if", dest="iface", default="tap0")
    ap.add_argument("--pipe", action="store_true", help="frames on stdin/stdout (simulation)")
    a = ap.parse_args()
    srv = Server(a.dir, a.bootfile, a.mop_load)
    try:
        if a.pipe:
            pipe_loop(srv)
        else:
            raw_loop(srv, a.iface)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
