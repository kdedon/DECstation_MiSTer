# Network boot test image (an ECOFF the KN02-BA ROM loads by TFTP or MOP) and
# run on the tb/kmin bench from a checkpoint at the ROM's ">>" prompt.
#   make            out/hello (ECOFF, load address 0x80700000)
#   make run CKPT=<checkpoint at >>> [BOOT="boot 3/mop/hello"]
#                   boot it through scripts/decboot.py (default boot 3/tftp/hello);
#                   the checkpoint must come from the current tb/kmin obj_nohx
XT     := $(abspath ../../tools/cache/xtools)
export PATH := $(XT)/usr/bin:$(PATH)
export LD_LIBRARY_PATH := $(XT)/usr/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
CROSS  ?= mipsel-linux-gnu-
CC      = $(CROSS)gcc-13
LOAD   := 0x80700000
ASFLAGS = -march=r3000 -mabi=32 -mno-abicalls -fno-pic -mfp32 -EL -nostdlib -G0
BENCH  := ../../tb/kmin
BOOT   ?= boot 3/tftp/hello
all: out/hello
out/hello: hello.S mkecoff.py
	@mkdir -p out
	$(CC) $(ASFLAGS) -Ttext=$(LOAD) -e _start -Wl,--build-id=none -o out/hello.elf hello.S
	$(CROSS)objdump -d out/hello.elf > out/hello.dis
	$(CROSS)objcopy -O binary -j .text out/hello.elf out/hello.bin
	python3 -I mkecoff.py out/hello.bin $(LOAD) $@
run: out/hello
	$(MAKE) -C $(BENCH) nohx roms
	$(BENCH)/obj_nohx/Vkmin_core +rom=$(BENCH)/obj/ds5000-133_005eb.bin +restore=$(CKPT) \
		+input='$(BOOT)\r' +until='hello from the network' +after=3000000 +clocks=300000000 \
		+net='python3 -I $(abspath ../../scripts/decboot.py) --pipe --dir $(abspath out) 2>>out/decboot.log' \
		+netlog=out/net.log +console=out/console.log +lines=out/lines.log >out/run.out 2>&1; tail -3 out/run.out
clean:
	rm -rf out
.PHONY: all run clean
