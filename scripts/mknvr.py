#!/usr/bin/env python3
"""Make DECstation.nvr, the DECstation5k core's settings file (RTC NVRAM).

  scripts/mknvr.py [--from OLD] FILE    a blank file, or one with OLD's contents
  scripts/mknvr.py --sd ROOT            set up an SD card (/media/fat on the MiSTer)

1,536 bytes: 512 for each of the 5000/1xx, the 5000/200 and the 3100/2100.

--sd writes games/DECstation5k/DECstation.nvr, and the config file with which
MiSTer mounts it at every start, as if it had been chosen in the OSD. Run it
with another core loaded. An existing DECstation.nvr is never overwritten.
"""
import argparse, os, sys

SIZE = 1536
GAMES = "games/DECstation5k"
NVR = GAMES + "/DECstation.nvr"
CONFIG = "config/DECstation5k.s3"   # the path SC3 mounts, zero-filled to 1,024 bytes


def create(path, old=None):
    data = b""
    if old:
        with open(old, "rb") as f:
            data = f.read(SIZE + 1)
        if len(data) > SIZE or len(data) % 512 or (any(data) and not any(
                data[b:b + 5] == b"DS12\x01" for b in range(0, len(data), 512))):
            raise ValueError(f"{old} is not a DECstation5k NVRAM file")
    with open(path, "xb") as f:
        f.write(data.ljust(SIZE, b"\0"))
    print(f"{path}: {'from ' + old if old else 'blank'}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--from", dest="old", metavar="OLD")
    ap.add_argument("--sd", metavar="ROOT")
    ap.add_argument("file", nargs="?", metavar="FILE")
    a = ap.parse_args()
    if bool(a.sd) == bool(a.file) or (a.sd and a.old):
        ap.error("give FILE or --sd ROOT")
    try:
        if a.file:
            create(a.file, a.old)
            return 0
        nvr, cfg = (os.path.join(a.sd, p) for p in (NVR, CONFIG))
        if not os.path.isdir(os.path.dirname(cfg)):
            raise ValueError(f"{a.sd} has no config directory: not a MiSTer SD card")
        os.makedirs(os.path.dirname(nvr), exist_ok=True)
        if not os.path.exists(nvr):
            create(nvr)
        with open(cfg, "wb") as f:
            f.write(NVR.encode().ljust(1024, b"\0"))
        print(f"{cfg}: mounts {NVR}")
    except (OSError, ValueError) as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
