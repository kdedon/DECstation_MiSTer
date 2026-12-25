#!/usr/bin/env python3
"""Build the DECstation5k ROM files: boot0.rom (system) and boot1.rom (accessories).

  scripts/mkbootrom.py [-o DIR] [--lofi FILE] FILE...

FILE: ROM dumps, zips of them, directories, or the core's own files, in any
order. Each ROM is found by its md5. A ROM that is not found is left zero, and the core runs
without it. Files already in DIR are never overwritten.

boot0.rom, 1 MB (0x80000-0xBFFFF reserved, zero):
  0x00000  256 KB  KN02-BA  (5000/1xx)
  0x40000  256 KB  KN02-AA  (5000/200)
  0xC0000  256 KB  KN01     (3100, 2100)
boot1.rom, ending after its last ROM:
  0x00000  128 KB  PMAGB-BA (HX)
  0x20000   32 KB  PMAZ-AA  (5000/200 SCSI)
  0x28000   32 KB  PMAD-AA  (5000/200 Ethernet)
  0x30000   64 KB  PMAG-BA  (CX)
  0x40000    4 KB  LK401    (keyboard)
  0x41000    2 KB  LoFi     (--lofi only; the core has one built in)
"""
import argparse, hashlib, os, sys, zipfile

# name: size, md5, what lacks without it
PARTS = {
    "KN02-BA":  (0x40000, "e75a8d800bd5bac2d59195fbfb231991", "no 5000/1xx"),
    "KN02-AA":  (0x40000, "732533e9859cf9055878d5238caf69c8", "no 5000/200"),
    "KN01":     (0x40000, "926cb7191a512fd0372b084223f06744", "no 3100 or 2100"),
    "PMAGB-BA": (0x20000, "1fc0ccc837f34fa2ba96821652344088", "no HX"),
    "PMAZ-AA":  (0x08000, "f1b96a84b63c5086173f68dab9ba49a3", "no SCSI on the 5000/200"),
    "PMAD-AA":  (0x08000, "91b77c5402c691c59b1233800bbccd57", "no Ethernet on the 5000/200"),
    "PMAG-BA":  (0x10000, "aee5e8d09357caeb04f5b1e048959761", "no CX"),
    "LK401":    (0x01000, "01f5bf3cf0935957ffb73fe5458f911a", "no keyboard"),
}
SYSTEM = {"KN02-BA": 0x00000, "KN02-AA": 0x40000, "KN01": 0xC0000}
ACCESSORY = {"PMAGB-BA": 0x00000, "PMAZ-AA": 0x20000, "PMAD-AA": 0x28000, "PMAG-BA": 0x30000, "LK401": 0x40000}
LOFI = (0x41000, 0x800)


def contents(path):
    """(name, bytes) of each file in path."""
    if os.path.isdir(path):
        for n in sorted(os.listdir(path)):
            f = os.path.join(path, n)
            if os.path.isfile(f) and os.path.getsize(f) <= 0x200000:
                yield from contents(f)
    elif zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as z:
            for i in z.infolist():
                if not i.is_dir() and i.file_size <= 0x200000:
                    yield f"{path}:{i.filename}", z.read(i)
    else:
        with open(path, "rb") as f:
            yield path, f.read()


def find(data):
    """The ROMs in data: {name: bytes}, whole or at the offsets of the core's files."""
    found = {}
    for name, (size, md5, _) in PARTS.items():
        for off in {m[name] for m in (SYSTEM, ACCESSORY) if name in m} | {0}:
            part = data[off:off + size]
            if hashlib.md5(part).hexdigest() == md5:
                found[name] = part
    return found


def build(layout, roms, size=0):
    img = bytearray(size)
    for name, off in layout.items():
        if name in roms:
            img.extend(bytes(max(0, off + len(roms[name]) - len(img))))
            img[off:off + len(roms[name])] = roms[name]
    return bytes(img)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-o", "--out", default=".", metavar="DIR")
    ap.add_argument("--lofi", metavar="FILE", help="a LoFi option ROM; its first 2 KB are used")
    ap.add_argument("files", nargs="+", metavar="FILE")
    a = ap.parse_args()

    roms, unknown = {}, False
    try:
        for path in a.files:
            for src, data in contents(path):
                got = find(data)
                for name, part in got.items():
                    if name not in roms:
                        print(f"{name:9s}{len(part) // 1024:4d} KB  {src}")
                    roms[name] = part
                if not got and not os.path.isdir(path):
                    print(f"not a known ROM: {src}, {len(data)} bytes, md5 {hashlib.md5(data).hexdigest()}", file=sys.stderr)
                    unknown = True
        lofi = b""
        if a.lofi:
            with open(a.lofi, "rb") as f:
                lofi = f.read(LOFI[1])
    except (OSError, zipfile.BadZipFile) as e:
        print(e, file=sys.stderr)
        return 1

    acc = build(ACCESSORY, roms)
    if lofi:
        acc = acc.ljust(LOFI[0], b"\0") + lofi
    out = {"boot0.rom": build(SYSTEM, roms, 0x100000) if any(n in roms for n in SYSTEM) else b"", "boot1.rom": acc}
    wanted = {**SYSTEM, **ACCESSORY}
    for name in wanted:
        if name not in roms:
            print(f"{name:9s}missing: {PARTS[name][2]}")
    if unknown or not any(out.values()):
        print("nothing written", file=sys.stderr)
        return 1
    out = {os.path.join(a.out, n): d for n, d in out.items() if d}
    there = [p for p in out if os.path.exists(p)]
    if there:
        print(f"already there, nothing written: {', '.join(there)}", file=sys.stderr)
        return 1
    os.makedirs(a.out, exist_ok=True)
    for path, data in out.items():
        with open(path, "wb") as f:
            f.write(data)
        print(f"{path}: {len(data)} bytes, md5 {hashlib.md5(data).hexdigest()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
