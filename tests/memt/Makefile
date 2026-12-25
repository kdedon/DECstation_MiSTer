# Stand-alone memory test, an ECOFF file that the ROMs and Ultrix's boot
# program load like a kernel.
#   make                 out/memt
#   make PAUSE=0 O=dir   a short pause, for simulation, into dir
XT     := $(abspath ../../tools/cache/xtools)
export PATH := $(XT)/usr/bin:$(PATH)
export LD_LIBRARY_PATH := $(XT)/usr/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
CROSS  ?= mipsel-linux-gnu-
CC      = $(CROSS)gcc-13
O      ?= out
PAUSE  ?= 10
LOAD   := 0x80030000
COPY2  := 0x80300000
CFLAGS  = -march=r3000 -mabi=32 -mno-abicalls -fno-pic -mfp32 -msoft-float -EL -nostdlib -G0 -O2 -std=gnu11 \
	-Wall -Wextra -ffreestanding -fno-builtin -fno-delete-null-pointer-checks -fno-tree-loop-distribute-patterns \
	-Wl,--build-id=none,--no-warn-rwx-segments -DPAUSE=$(PAUSE) -DCOPY2_BASE=$(COPY2) -T link.ld
SRCS    = start.S memt.c
all: $(O)/memt
# the copy that tests the first one's area is the same program, linked higher
$(O)/copy2.bin: $(SRCS) link.ld Makefile
	@mkdir -p $(O)
	$(CC) $(CFLAGS) -Wl,--defsym=LOAD=$(COPY2) -o $(O)/copy2.elf $(SRCS)
	$(CROSS)objcopy -O binary -j .text $(O)/copy2.elf $@
$(O)/memt: $(O)/copy2.bin ../net/mkecoff.py
	$(CC) $(CFLAGS) -Wl,--defsym=LOAD=$(LOAD) -DCOPY2='"$(O)/copy2.bin"' -o $(O)/memt.elf $(SRCS)
	$(CROSS)objdump -d $(O)/memt.elf > $(O)/memt.dis
	$(CROSS)objcopy -O binary -j .text $(O)/memt.elf $(O)/memt.bin
	python3 -I ../net/mkecoff.py $(O)/memt.bin $(LOAD) $@
clean:
	rm -rf out
.PHONY: all clean
