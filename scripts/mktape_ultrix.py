#!/usr/bin/env python3
"""Build an Ultrix RISC TK50 installation tape (SIMH .tap) from the Ultrix
RISC 4.x CD image, laid out as the distribution tapes were:

    file 0  boot: a boot block, then the standalone kernel (CD /vmunix)
            as one contiguous image, 512-byte records, for "boot 3/tzN"
    file 1  SPACE: one 1 KB record of zeros
    file 2  ROOT: dump of the root file system, restored by the
            standalone installer after "mt fsf 2"
    file 3  INSTCTRL: tar of ULT.image, *.comp and each subset's
            .ctrl/.inv/.scp (setld skips 3 files, reads it with b 20)
    file 4+ subsets, MTLOC 1:1, 1:2, ... (setld reads them with bs=10k)

All but the boot file are in 10240-byte records. Each file ends with a
tape mark; the tape ends with a second mark and the end of medium.

The CD is read in place (its UFS parsed here); it is never written.

    mktape_ultrix.py CD.img OUT.tap                 mandatory BASE subsets
    mktape_ultrix.py CD.img OUT.tap --all           every BASE subset, CD order
    mktape_ultrix.py CD.img OUT.tap --subsets UDTBASE450 UDTBIN450 ...
    mktape_ultrix.py CD.img UPG.tap --kit /RISC/BASE_UPGRADE --all
                                                    the BOOT/UPGRADE tape
    mktape_ultrix.py --check OUT.tap                read a tape back

The installer loads the subsets, then asks for the BOOT/UPGRADE tape and
runs setld on it again; with nothing new on it that pass fails and the
installation stops, so the second tape has the BASE_UPGRADE kit.

--check lists the files and their record sizes and checks the layout: an
boot block, a dump, the INSTCTRL tar, and every image's BSD sum
against ULT.image (the sums DEC computed).
"""
import argparse
import struct
import sys

REC = 10240


class UFS:
    """Read-only 4.3BSD FFS, little-endian."""

    def __init__(self, path):
        self.f = open(path, 'rb')
        sb = self.rd(8192, 2048)
        g = lambda o: struct.unpack_from('<i', sb, o)[0]
        if g(1372) != 0x011954:
            sys.exit('%s: no UFS superblock at 8192' % path)
        self.iblkno, self.cgoffset, self.cgmask = g(16), g(24), g(28)
        self.bsize, self.fsize, self.frag = g(48), g(52), g(56)
        self.nindir, self.inopb, self.ipg, self.fpg = g(116), g(120), g(184), g(188)

    def rd(self, off, n):
        self.f.seek(off)
        return self.f.read(n)

    def inode(self, i):
        cg = i // self.ipg
        fr = (self.fpg * cg + self.cgoffset * (cg & ~self.cgmask) + self.iblkno
              + (i % self.ipg) // self.inopb * self.frag)
        d = self.rd(fr * self.fsize + (i % self.inopb) * 128, 128)
        mode, _, uid, gid = struct.unpack_from('<HHHH', d, 0)
        return dict(mode=mode, uid=uid, gid=gid,
                    size=struct.unpack_from('<Q', d, 8)[0],
                    mtime=struct.unpack_from('<i', d, 24)[0],
                    db=list(struct.unpack_from('<12i', d, 40)),
                    ib=list(struct.unpack_from('<3i', d, 88)))

    def _ind(self, b, lvl):
        if b == 0:
            return [0] * self.nindir ** (lvl + 1)
        a = struct.unpack('<%di' % self.nindir, self.rd(b * self.fsize, self.bsize))
        if lvl == 0:
            return list(a)
        return [x for y in a for x in self._ind(y, lvl - 1)]

    def read(self, ino):
        need = (ino['size'] + self.bsize - 1) // self.bsize
        blks = list(ino['db'])
        for lvl, b in enumerate(ino['ib']):
            if len(blks) >= need:
                break
            blks += self._ind(b, lvl)
        out = bytearray()
        for b in blks[:need]:
            n = min(self.bsize, ino['size'] - len(out))
            out += self.rd(b * self.fsize, n) if b else bytes(n)
        return bytes(out)

    def lookup(self, path):
        i = 2
        for c in [x for x in path.split('/') if x]:
            d, p, ents = self.read(self.inode(i)), 0, {}
            while p < len(d):
                ino, reclen, namlen = struct.unpack_from('<IHH', d, p)
                if reclen == 0:
                    break
                if ino:
                    ents[d[p + 8:p + 8 + namlen].decode('latin1')] = ino
                p += reclen
            if c not in ents:
                sys.exit('not on the CD: ' + path)
            i = ents[c]
        return self.inode(i)

    def file(self, path):
        ino = self.lookup(path)
        return ino, self.read(ino)


def tar_v7(members):
    """V7 tar (readable by Ultrix tar), padded to whole 10240-byte records."""
    out = bytearray()
    for name, ino, data in members:
        h = bytearray(512)
        h[0:len(name)] = name.encode()
        for off, w, v in ((100, 8, ino['mode'] & 0o7777), (108, 8, ino['uid']),
                          (116, 8, ino['gid']), (124, 12, len(data)),
                          (136, 12, ino['mtime'])):
            h[off:off + w] = b'%0*o\0' % (w - 1, v)
        h[156] = ord('0')
        h[148:156] = b' ' * 8
        h[148:156] = b'%06o\0 ' % sum(h)
        out += h + data + bytes(-len(data) % 512)
    out += bytes(1024)
    return bytes(out + bytes(-len(out) % REC))


def boot_file(ecoff):
    """The PROM reads a tape like a disk: record 0 is a boot block (magic
    0x0002757A, contiguous mode, load address, entry, block count), the
    next records are loaded there. The kernel's text, data and zeroed bss
    make the image."""
    nscns = struct.unpack_from('<H', ecoff, 2)[0]
    _, vstamp, tsize, dsize, bsize, entry, tstart = struct.unpack_from('<hhiiiII', ecoff, 20)
    off = 20 + 56 + 40 * nscns
    off = (off + 15) & ~15 if vstamp >= 23 else (off + 7) & ~7
    img = ecoff[off:off + tsize + dsize] + bytes(bsize)
    img += bytes(-len(img) % 512)
    bb = bytearray(512)
    struct.pack_into('<IIIIII', bb, 8, 0x0002757A, 0, tstart, entry, len(img) // 512, 1)
    return bytes(bb) + img


def ctrl_fields(text):
    f = {}
    for line in text.splitlines():
        if '=' in line:
            k, v = line.split('=', 1)
            f[k] = v
    return f


def bsd_sum(data):
    s = 0
    for b in data:
        s = ((s >> 1) | ((s & 1) << 15)) + b & 0xFFFF
    return s


def check(path):
    import io
    import tarfile
    d = open(path, 'rb').read()
    files, cur, p = [], [], 0
    while True:
        n, = struct.unpack_from('<I', d, p)
        p += 4
        if n == 0xFFFFFFFF:
            break
        if n == 0:
            if not cur:
                break
            files.append(cur)
            cur = []
            continue
        cur.append(d[p:p + n])
        p += n + (n & 1)
        if struct.unpack_from('<I', d, p)[0] != n:
            sys.exit('bad trailing length at %d' % p)
        p += 4
    bad = 0

    def ok(what, cond):
        nonlocal bad
        if not cond:
            print('FAIL', what)
            bad += 1

    data = [b''.join(f) for f in files]
    ok('at least 5 files', len(files) >= 5)
    ok('boot block', struct.unpack_from('<I', data[0], 8)[0] == 0x0002757A)
    ok('boot records 512', all(len(r) == 512 for r in files[0][:-1]))
    ok('ROOT dump magic', struct.unpack_from('<i', data[2], 24)[0] == 60012)
    tf = tarfile.open(fileobj=io.BytesIO(data[3]))
    names = tf.getnames()
    image = tf.extractfile('ULT.image').read().decode().split('\n')
    sums = {l.split()[2]: (int(l.split()[0]), int(l.split()[1])) for l in image if l.strip()}
    subs = [n[:-5] for n in names if n.endswith('.ctrl')]
    ok('subset count', len(subs) == len(files) - 4)
    for i, s in enumerate(subs, 1):
        f = ctrl_fields(tf.extractfile(s + '.ctrl').read().decode('latin1'))
        ok(s + ' MTLOC', f.get('MTLOC') == '1:%d' % i)
    for nm, blob in zip(['ROOT'] + subs, [data[2]] + data[4:]):
        if nm not in sums:
            continue
        ok(nm + ' sum', sums.get(nm) == (bsd_sum(blob), (len(blob) + 1023) // 1024))
        ok(nm + ' records', all(len(r) == REC for r in files[data.index(blob)]))
    for i, f in enumerate(files):
        print('file %2d  %-16s %9d bytes, %5d records' %
              (i, (['boot', 'SPACE', 'ROOT', 'INSTCTRL'] + subs)[i], len(data[i]), len(f)))
    print('FAIL' if bad else 'PASS', path)
    return 1 if bad else 0


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--check':
        sys.exit(check(sys.argv[2]))
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('cd')
    ap.add_argument('out')
    ap.add_argument('--kit', default='/RISC/BASE', help='kit directory on the CD')
    ap.add_argument('--boot', default='/vmunix', help='standalone kernel on the CD')
    ap.add_argument('--root', default='/RISC/BASE/ROOT', help='root dump on the CD')
    g = ap.add_mutually_exclusive_group()
    g.add_argument('--all', action='store_true', help='every subset of the kit')
    g.add_argument('--subsets', nargs='+', metavar='SUBSET')
    a = ap.parse_args()

    cd = UFS(a.cd)
    ic = a.kit + '/instctrl/'
    _, image = cd.file(ic + 'ULT.image')
    order = [l.split()[2] for l in image.decode().splitlines() if l.split() and l.split()[2] != 'ROOT']
    ctrl = {s: cd.file(ic + s + '.ctrl') for s in order}

    if a.all:
        subs = list(order)
    elif a.subsets:
        bad = [s for s in a.subsets if s not in ctrl]
        if bad:
            sys.exit('not in the kit: ' + ' '.join(bad))
        subs = [s for s in order if s in a.subsets]
    else:
        # mandatory: FLAGS a plain number with the optional bit (2) clear
        subs = []
        for s in order:
            fl = ctrl_fields(ctrl[s][1].decode('latin1')).get('FLAGS', '')
            if fl.isdigit() and not int(fl) & 2:
                subs.append(s)

    # INSTCTRL: the image list, the compression markers, then per subset
    # its control files with MTLOC set to its place on this tape
    keep = set(subs) | {'ROOT'}
    ino, _ = cd.file(ic + 'ULT.image')
    lines = [l for l in image.decode().splitlines() if l.split() and l.split()[2] in keep]
    members = [('ULT.image', ino, ('\n'.join(lines) + '\n').encode())]
    for p in sorted({s[:3] + s[-3:] for s in subs}):
        try:
            ino, data = cd.file(ic + p + '.comp')
            members.append((p + '.comp', ino, data))
        except SystemExit:
            pass
    for n, s in enumerate(subs, 1):
        ino, text = ctrl[s]
        text = b''.join(b'MTLOC=1:%d\n' % n if l.startswith(b'MTLOC=') else l
                        for l in text.splitlines(True))
        members.append((s + '.ctrl', ino, text))
        for ext in ('inv', 'scp'):
            ino, data = cd.file(ic + s + '.' + ext)
            members.append((s + '.' + ext, ino, data))

    files = [(boot_file(cd.file(a.boot)[1]), 512), (bytes(1024), REC),
             (cd.file(a.root)[1], REC), (tar_v7(members), REC)]
    files += [(cd.file(a.kit + '/' + s)[1], REC) for s in subs]

    with open(a.out, 'wb') as o:
        for data, rs in files:
            for p in range(0, len(data), rs):
                r = data[p:p + rs]
                n = struct.pack('<I', len(r))
                o.write(n + r + bytes(len(r) & 1) + n)
            o.write(bytes(4))
        o.write(bytes(4) + b'\xff\xff\xff\xff')
        size = o.tell()

    names = ['boot', 'SPACE', 'ROOT', 'INSTCTRL'] + subs
    for i, ((data, rs), nm) in enumerate(zip(files, names)):
        print('file %2d  %-16s %9d bytes, %5d records of %d' %
              (i, nm, len(data), (len(data) + rs - 1) // rs, rs))
    print('%s: %d bytes (%.1f MB)' % (a.out, size, size / 2**20))


if __name__ == '__main__':
    main()
