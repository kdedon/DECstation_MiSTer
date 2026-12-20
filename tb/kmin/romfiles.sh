#!/bin/sh
# romfiles.sh ROOT KROM FILE...: builds the ROM files from the dumps in
# FILE... and checks where dec5k puts them. Three runs at a time.
set -u
root=$1; krom=$2; shift 2
d=obj_dec5k/romfiles
rm -rf $d; mkdir -p $d
mk() { python3 "$root/scripts/mkbootrom.py" "$@" >>$d/mk.log 2>&1; }
head -c 2048 /dev/urandom >$d/lofi.bin
if ! mk -o $d/split --lofi $d/lofi.bin "$krom" "$@"; then
	cat $d/mk.log; echo "FAIL romfiles: ROMs missing"; exit 1
fi
hx=obj/pmagb-ba-rom.img
python3 - $d "$@" <<'P' || exit 1
import sys
d = sys.argv[1]
b, a = (open(f"{d}/{n}", "rb").read() for n in ("split/boot0.rom", "split/boot1.rom"))
for n, r in ("rom", b[:0x40000]), ("kn02rom", b[0x40000:0x80000]), ("kn01rom", b[0xC0000:]), \
            ("pmaz", a[0x20000:0x28000]), ("pmad", a[0x28000:0x30000]), ("cxrom", a[0x30000:0x40000]):
    open(f"{d}/{n}", "wb").write(r)
if any(b[0x80000:0xC0000]):
    sys.exit("FAIL romfiles: boot0.rom's reserved 256 KB not zero")
# the reserved 256 KB filled: the core must drop it
open(f"{d}/filled.rom", "wb").write(b[:0x80000] + bytes(range(256)) * 0x400 + b[0xC0000:])
# each file a byte short: an odd length, its last byte loads as a zero
for n, r, q in (("split/boot0.rom", "kn01rom", "odd"), ("split/boot1.rom", "lofi.bin", "oddl")):
    x = open(f"{d}/{n}", "rb").read()
    y = open(f"{d}/{r}", "rb").read()
    if not x.endswith(y) or len(x) % 2:
        sys.exit(f"FAIL romfiles: {n} does not end with {r}")
    open(f"{d}/{q}.rom", "wb").write(x[:-1])
    open(f"{d}/{q}.ref", "wb").write(y[:-1] + bytes(1))
print("PASS romfiles: the files built")
P
sys="+rom=$d/rom +kn02rom=$d/kn02rom +kn01rom=$d/kn01rom"
sc="+pmaz=$d/pmaz +pmad=$d/pmad"
run() {
	n=$1; shift
	timeout 3600 obj_dec5k/Vtb_dec5k +files "$@" >"$d/$n.out" 2>&1
	if grep -q ^PASS "$d/$n.out" && ! grep -q ^FAIL "$d/$n.out"; then echo "PASS romfiles: $n"
	else echo "FAIL romfiles: $n"; grep ^FAIL "$d/$n.out"; fi
}
run split       +sys=$d/split/boot0.rom +acc=$d/split/boot1.rom $sys $sc +cxrom=$d/cxrom +hxrom=$hx +krom=$krom +lrom=$d/lofi.bin &
run HX-only-boot1 +acc=$hx +sys=$d/split/boot0.rom $sys +hxrom=$hx &
run reserved-filled +sys=$d/filled.rom $sys &
wait
run boot1-reserved-filled +acc=$d/split/boot1.rom +sys=$d/filled.rom $sys $sc +cxrom=$d/cxrom +hxrom=$hx +krom=$krom +lrom=$d/lofi.bin &
run split-acc-first +accfirst +acc=$d/split/boot1.rom +sys=$d/split/boot0.rom $sys $sc +cxrom=$d/cxrom +hxrom=$hx +krom=$krom +lrom=$d/lofi.bin &
run split-boot-alone +sys=$d/split/boot0.rom $sys &
wait
run KN02-BA-alone +sys=$d/rom +rom=$d/rom &
wait
run odd-lengths +acc=$d/oddl.rom +sys=$d/odd.rom +rom=$d/rom +kn02rom=$d/kn02rom +kn01rom=$d/odd.ref $sc +cxrom=$d/cxrom +hxrom=$hx +krom=$krom +lrom=$d/oddl.ref
