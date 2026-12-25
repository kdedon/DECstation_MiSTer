# Dhrystone 2.1 for the CPU bench's SDRAM top (tb/cpu, make sys): the loop
# runs cached from kseg0 with interrupts off, between MARK writes.
#   make UB=dir    dir holds UnixBench/src/dhry_2.c, dhry.h and
#                  UnixBench/portable/t_dhry.c (the tape tar, unpacked)
# strcpy and strcmp are byte loops, as a 1990 C library's.
XT     := $(abspath ../../tools/cache/xtools)
export PATH := $(XT)/usr/bin:$(PATH)
export LD_LIBRARY_PATH := $(XT)/usr/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
CROSS  ?= mipsel-linux-gnu-
CC      = $(CROSS)gcc-13
UB     ?= out/ub
RUNS   ?= 200
CFLAGS  = -march=r3000 -mabi=32 -mno-abicalls -fno-pic -mfp32 -msoft-float -EL -nostdlib -G0 -O2 -std=gnu89 -w \
	-ffreestanding -fno-builtin -fno-inline -fno-tree-loop-distribute-patterns -DTIME -DREG=register \
	-DRUNS=$(RUNS) -Ishim -I$(UB)/UnixBench/portable
LDFLAGS = -Wl,--build-id=none,--no-warn-rwx-segments -T link.ld
all: out/dhry.elf out/user.elf
# stub for mkuser.py, which adds a user program's pages
out/user.elf: ../cpu/crt0.S user.S ../cpu/link.ld
	@mkdir -p out
	$(CC) $(CFLAGS) -I../cpu -Wl,--build-id=none,--no-warn-rwx-segments -T ../cpu/link.ld -o $@ ../cpu/crt0.S user.S
out/dhry.elf: ../cpu/crt0.S start.S main.c link.ld Makefile $(wildcard shim/*.h)
	@mkdir -p out
	$(CC) $(CFLAGS) -I../cpu $(LDFLAGS) -o $@ ../cpu/crt0.S start.S main.c \
	  $(UB)/UnixBench/portable/t_dhry.c $(UB)/UnixBench/src/dhry_2.c
	$(CROSS)objdump -d $@ > out/dhry.dis
clean:
	rm -rf out
.PHONY: all clean
