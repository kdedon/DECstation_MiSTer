#!/bin/bash
# Run test ELFs as the DECstation 3100 PROM under MAME's mips1 (snap mame 0.289)
# and report TOHOST plus a debugger trace. Snap confinement: stage under ~/snap/mame/common.
# usage: mame_xcheck.sh test.elf...
set -e
R=$(cd "$(dirname "$0")" && pwd); . "$R/env.sh"
M=~/snap/mame/common/r3ktest; mkdir -p $M/roms/ds3100 $M/roms/lk201 $CACHE/mame
[ -f $M/roms/ds3100/esar.bin ] || head -c 32 /dev/zero > $M/roms/ds3100/esar.bin
[ -f $M/roms/lk201/23-001s9-00.bin ] || head -c 8192 /dev/zero > $M/roms/lk201/23-001s9-00.bin
[ -f $M/roms/lk201/23-004m2.8051h.e1 ] || head -c 4096 /dev/zero > $M/roms/lk201/23-004m2.8051h.e1
for elf in "$@"; do
	t=$(basename $elf .elf)
	mipsel-linux-gnu-objcopy -O binary --only-section=.text $elf $M/t.bin
	python3 -I -c "import sys;d=open(sys.argv[1],'rb').read();open(sys.argv[2],'wb').write(d+b'\xff'*(262144-len(d)))" $M/t.bin $M/roms/ds3100/kn01-aa.v7.01.img
	rm -f $M/error.log $M/$t.mtrace
	cat > $M/t.lua <<LUA
local dbg = manager.machine.debugger
dbg:command('trace $M/$t.mtrace,cpu,noloop')
dbg:command('wpset 0xbff00000,4,w,1,{logerror "TOHOST %x\\\\n",wpdata; quit}')
dbg:command('go')
LUA
	(cd $M && timeout 120 /snap/bin/mame ds3100 -rompath $M/roms -debug -debugger none -autoboot_script $M/t.lua \
		-autoboot_delay 0 -video none -sound none -nothrottle -skip_gameinfo -seconds_to_run 2 -log >/dev/null 2>&1 || true)
	v=$(grep -m1 -o 'TOHOST [0-9a-f]*' $M/error.log | cut -d' ' -f2)
	cp $M/$t.mtrace $CACHE/mame/ 2>/dev/null || true
	if [ "$v" = 1 ]; then echo "MAME PASS $t"; elif [ -n "$v" ]; then echo "MAME FAIL $t code=$((0x$v >> 1))"; else echo "MAME TIMEOUT $t"; fi
done
