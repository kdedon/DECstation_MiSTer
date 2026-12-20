# DECstation 5000/1xx (KN02-BA) system bench, top kmin_core (see tb_main.cpp).
#   make              build obj/Vkmin_core (with the HX in slot 0)
#   make nohx         build obj_nohx/Vkmin_core (no option card)
#   make run ARGS=... run with the ROMs unpacked from roms/ds5k133.zip
#   make lint         verilator -Wall on rtl/kmin (vendored channel excepted) and on the
#                     MiSTer-top machine dec5k
#   make hxddr        hx_ddr (HX DDR3 port and ROM loader) against random HX traffic
#   make netring      net_ring and ddr_arb: frames through the DDR3 ring beside random bursts
#   make lance        the LANCE and its IOASIC DMA (kmin_ioasic) against C++ memory and network
#   make smoke5k      dec5k on SDRAM and DDR3 models: both ROMs through ioctl, then the
#                     ROM to its memory test
#                     (ARGS=+pad=327680: a 576 KB boot0.rom, its bytes past 256 KB dropped)
#   make cpureset     dec5k: the CPU reset at random times, also inside memory accesses, some after
#                     a disk-change halt
#   make memt         dec5k: the stand-alone memory test (tests/memt) on each model, and on broken memory
#   make kn01err      dec5k as the 3100: write errors (MEMERR, ERRADR, Int4) and CpCond0
#   make romfiles     dec5k's ROM loads: boot0.rom and boot1.rom, the older files, missing ones (KROM=)
#   make kbdmouse     VSXXX-AA mouse against a host on its line
#   make kbd401       DEC's LK401 (8051 and its ROM, KROM=<23-LK401.BIN>): power-up, ID, LK401 keys, bursts of keys
#   make scsi         53C94, SCSI DMA and targets (disks, CD-ROM, .tap and tar tapes, reads and
#                     writes) driven as the PROM does; CD audio with Main's CD module (MAIN=<Main_MiSTer>)
#   make scsitgt      the target's disks behind the framework's hps_io: random traffic, resets, aborts
#   make cdstutter    CD-DA at 100 MHz with Main's delays and stalls: no ticks without data
#   make scsitape TAP=x.tap   scsi, then an Ultrix install tape read as the PROM and installer do
#   make cdda       kmin_cdda against the release copy: same outputs, samples one clock later
#   make sccfaults  tb_scc with the SCC one PCLK short of its recovery time: must fail
#   make sccint     kmin_scc under the KN02-BA ROM's 3/scc/int accesses on line 0 (sccint.hex)
#   make memddr       r3000_ddr (memory banks 3-7 in DDR3) against a DDR3 model and a reference
#   make nvram        the RTC's NVRAM file and time seed (dec_nvram, kmin_rtc) against an hps_io model
#   make beeper       the keyboard beeper: levels per OSD volume, period, edge rate
#   make dz           the KN02's DC7085 (kmin_dz) against a host on its four lines
#   make vdac         the KN01's VDAC registers (kn01_vdac)
#   make kn01fb       the KN01's frame buffer, plane mask, PCC and VDAC (kn01_fb) with the
#                     HX's VRAM and scan-out: accesses, picture, sprite, VINT, comparators
#   make k2bus        kmin_bus as the KN02 (map, aux area, CSR, ERRADR, CHKSYN) and the KN02-BA
#   make kn02smoke    the 5000/200: KN02-AA PROM banner and DZ tests; kn02prom: to >> (long)
#   make kn01prom     the 3100: the KN01 PROM from a cold start to >> on DZ line 3, then printenv (long)
#   make kn01fbprom   the same with the colour frame buffer: >> and printenv on the screen (long)
#   make rtcrate      RTC periodic interrupt through the IOASIC: period in 100 MHz clocks, none lost
ROOT := $(abspath ../..)
include $(ROOT)/rtl/cpu/sources.mk
include $(ROOT)/rtl/fpu/sources.mk
include $(ROOT)/rtl/tc/hx/sources.mk
include $(ROOT)/rtl/kmin/sources.mk
include $(ROOT)/rtl/tc/lofi/sources.mk
SRCS := $(CPU_SRCS) $(FPU_SV) $(ROOT)/rtl/cpu/r3000_r3010.sv $(HX_SRCS) $(KMIN_SRCS)
VFLAGS := -Wall --x-assign unique --x-initial unique -O3 --top-module kmin_core --savable $(VTHREADS) \
	$(ROOT)/tb/kmin/lint.vlt -CFLAGS "-O2 -std=c++17"

obj/Vkmin_core: $(SRCS) tb_main.cpp lint.vlt
	verilator --cc --exe --build -j 8 $(VFLAGS) --Mdir obj -o Vkmin_core $(SRCS) tb_main.cpp >obj.log 2>&1 || (tail -40 obj.log; false)

obj_nohx/Vkmin_core: $(SRCS) tb_main.cpp lint.vlt
	verilator --cc --exe --build -j 8 $(VFLAGS) -GHX=0 --Mdir obj_nohx -o Vkmin_core $(SRCS) tb_main.cpp >obj_nohx.log 2>&1 || (tail -40 obj_nohx.log; false)

nohx: obj_nohx/Vkmin_core

# The ROMs are unpacked from roms/ds5k133.zip; never commit them.
obj/ds5000-133_005eb.bin obj/pmagb-ba-rom.img:
	mkdir -p obj && unzip -o -q -d obj $(ROOT)/roms/ds5k133.zip $(notdir $@)

roms: obj/ds5000-133_005eb.bin obj/pmagb-ba-rom.img

run: obj/Vkmin_core roms
	obj/Vkmin_core +rom=obj/ds5000-133_005eb.bin +hxrom=obj/pmagb-ba-rom.img $(ARGS)

# the MiSTer-top machine: SDRAM controller as Quartus builds it (see tb/sdram)
SDRAM_SIM := $(abspath obj_gen)/sdram.sv
TOP_SRCS := $(ROOT)/rtl/mem/r3000_sdram.sv $(ROOT)/rtl/mem/r3000_ddr.sv $(ROOT)/rtl/mem/hx_ddr.sv $(ROOT)/rtl/fit/net_ring.sv \
	$(ROOT)/rtl/fit/ddr_arb.sv $(ROOT)/rtl/fit/ddr_share.sv $(ROOT)/rtl/fit/dbg_overlay.sv $(ROOT)/rtl/fit/dec_nvram.sv \
	$(addprefix $(ROOT)/rtl/vendor/lk401/, mcs51_tmr.sv mcs51_uart.sv mcs51.sv lk201.sv ps2_lk201.sv lk_led_ovl.sv) \
	$(ROOT)/rtl/kmin/kmin_kbd401.sv $(LOFI_CARD_SRCS) $(ROOT)/rtl/fit/dec5k.sv
LOFI_FLAGS := -I$(DSP56K_DIR) $(DSP56K_DIR)lint.vlt '+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"'
$(SDRAM_SIM): $(ROOT)/rtl/vendor/sdram/sdram.sv $(ROOT)/tb/common/sdram_sim.patch
	mkdir -p $(dir $@)
	patch -s -o $@.tmp $< $(ROOT)/tb/common/sdram_sim.patch
	mv $@.tmp $@

lint: $(SDRAM_SIM)
	verilator --lint-only -Wall --top-module kmin_core $(ROOT)/tb/kmin/lint.vlt \
		$(SRCS)
	for g in 0 1; do for d in "" "+define+DEC_NO_DEBUG"; do \
		echo "lint dec5k LOFI=$$g $$d"; \
		verilator --lint-only -Wall --top-module dec5k -GLOFI="1'b$$g" $$d -I$(ROOT)/rtl/vendor/lk401 $(LOFI_FLAGS) \
			$(ROOT)/tb/kmin/lint.vlt $(SRCS) $(TOP_SRCS) $(SDRAM_SIM) $(ROOT)/tb/common/altddio_out.sv || exit 1; \
	done; done
	verilator --lint-only -Wall $(ROOT)/rtl/fit/hps_bytes.sv

obj_dec5k/Vtb_dec5k: $(SRCS) $(TOP_SRCS) $(ROOT)/rtl/fit/hps_bytes.sv $(SDRAM_SIM) $(ROOT)/tb/common/sdram_model.sv tb_dec5k.sv
	verilator --binary --timing --timescale 1ns/1ps -j 8 -O3 --x-assign unique --x-initial unique \
		-Wno-fatal -Wno-lint -Wno-style --top-module tb_dec5k -I$(ROOT)/rtl/vendor/lk401 --Mdir obj_dec5k lint.vlt $(LOFI_FLAGS) \
		'+define+DBG_HEX_DIR="$(ROOT)/rtl/fit/"' \
		$(SRCS) $(TOP_SRCS) $(ROOT)/rtl/fit/hps_bytes.sv $(SDRAM_SIM) $(ROOT)/tb/common/altddio_out.sv \
		$(ROOT)/tb/common/sdram_model.sv tb_dec5k.sv >obj_dec5k.log 2>&1 || (tail -40 obj_dec5k.log; false)

obj_hxddr/Vtb_hx_ddr: $(ROOT)/rtl/mem/hx_ddr.sv tb_hx_ddr.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 --x-assign unique --x-initial unique \
		-Wno-fatal -Wno-lint -Wno-style --top-module tb_hx_ddr --Mdir obj_hxddr \
		$(ROOT)/rtl/mem/hx_ddr.sv tb_hx_ddr.sv >obj_hxddr.log 2>&1 || (tail -40 obj_hxddr.log; false)

KBD_SRCS := $(addprefix $(ROOT)/rtl/kmin/, kmin_serline.sv kmin_vsxxx.sv)
obj_kbd/Vtb_kbdmouse: $(KBD_SRCS) tb_kbdmouse.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 --x-assign unique --x-initial unique \
		-Wno-fatal -Wno-lint -Wno-style --top-module tb_kbdmouse --Mdir obj_kbd \
		$(KBD_SRCS) tb_kbdmouse.sv >obj_kbd.log 2>&1 || (tail -40 obj_kbd.log; false)

LK401_SRCS := $(addprefix $(ROOT)/rtl/vendor/lk401/, mcs51_tmr.sv mcs51_uart.sv mcs51.sv lk201.sv ps2_lk201.sv lk_led_ovl.sv) \
	$(ROOT)/rtl/cpu/ce_ram.sv $(ROOT)/rtl/kmin/kmin_kbd401.sv
obj_kbd401/Vtb_kbd401: $(LK401_SRCS) tb_kbd401.sv
	verilator --binary -j 4 --timing -O3 -Wno-fatal -Wno-lint -Wno-style --top-module tb_kbd401 \
		-I$(ROOT)/rtl/vendor/lk401 --Mdir obj_kbd401 $(LK401_SRCS) tb_kbd401.sv >obj_kbd401.log 2>&1 || (tail -30 obj_kbd401.log; false)
# DEC's LK401 (8051 and ROM): KROM=<23-LK401.BIN>, about ten minutes
kbd401: obj_kbd401/Vtb_kbd401
	@test -f "$(KROM)" || { echo "set KROM to the LK401 ROM (23-LK401.BIN, 4 KB)"; false; }
	nice -n 15 obj_kbd401/Vtb_kbd401 +rom=$(KROM) +ce_ram_garbage | tee obj_kbd401/run.log
	grep -q '^PASS' obj_kbd401/run.log

kbdmouse: obj_kbd/Vtb_kbdmouse
	@obj_kbd/Vtb_kbdmouse | grep -E "^(PASS|FAIL)"

# the HX DDR3 port: loader and random HX traffic, three seeds
obj_netring/Vtb_net_ring: $(ROOT)/rtl/fit/net_ring.sv $(ROOT)/rtl/fit/ddr_arb.sv tb_net_ring.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -Wno-fatal -Wno-lint -Wno-style --top-module tb_net_ring \
		--Mdir obj_netring $(ROOT)/rtl/fit/net_ring.sv $(ROOT)/rtl/fit/ddr_arb.sv tb_net_ring.sv \
		>obj_netring.log 2>&1 || (tail -40 obj_netring.log; false)
netring: obj_netring/Vtb_net_ring
	@for s in 1 2 3; do obj_netring/Vtb_net_ring +seed=$$s | grep -E "^(PASS|FAIL)"; done
hxddr: obj_hxddr/Vtb_hx_ddr
	@for s in 1 2 3; do obj_hxddr/Vtb_hx_ddr +seed=$$s | grep -E "^(PASS|FAIL)"; done

smoke5k: obj_dec5k/Vtb_dec5k
	@if $(MAKE) -s roms >/dev/null 2>&1; then \
		obj_dec5k/Vtb_dec5k +rom=obj/ds5000-133_005eb.bin +hxrom=obj/pmagb-ba-rom.img $(ARGS) \
			>obj_dec5k/smoke.out 2>&1; grep -E "^(PASS|FAIL)" obj_dec5k/smoke.out | head -3; \
	else echo "PASS dec5k smoke skipped (no roms/ds5k133.zip)"; fi

# CPU resets at random times: 5000/133 at 50 and 33.3 MHz, 5000/200 at 25, 3100 at 16.67
XT    := $(ROOT)/tools/cache/xtools/usr
CROSS ?= mipsel-linux-gnu-
obj_dec5k/%.bin: export PATH := $(XT)/bin:$(PATH)
obj_dec5k/%.bin: export LD_LIBRARY_PATH := $(XT)/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
obj_dec5k/%.bin: %.S
	@mkdir -p obj_dec5k
	$(CROSS)gcc-13 -march=r3000 -mabi=32 -mno-abicalls -fno-pic -mfp32 -EL -nostdlib -G0 \
		-Ttext=0xbfc00000 -e _start -Wl,--build-id=none -o obj_dec5k/$*.elf $<
	$(CROSS)objcopy -O binary -j .text obj_dec5k/$*.elf $@
cpureset: obj_dec5k/Vtb_dec5k obj_dec5k/cpureset.bin
	@for a in "+seed=1 +speed=1" "+seed=2 +speed=0" "+seed=3 +speed=0 +model=1" "+seed=4 +speed=0 +model=2"; do \
		obj_dec5k/Vtb_dec5k +rstrom=obj_dec5k/cpureset.bin +guard $$a | grep -E "^(PASS|FAIL)" | sed "s/$$/ [$$a]/"; done
# the 3100 at 16.67 and 50 MHz: a write error's MEMERR, ERRADR and Int4, and CpCond0
kn01err: obj_dec5k/Vtb_dec5k obj_dec5k/kn01err.bin
	@for a in "+speed=0" "+speed=1"; do \
		obj_dec5k/Vtb_dec5k +rstrom=obj_dec5k/kn01err.bin +resets=0 +model=2 $$a | \
			grep -E "^(PASS|FAIL)" | sed "s/dec5k CPU resets: 0.*;/dec5k KN01 write errors:/; s/$$/ [$$a]/"; done
.PHONY: cpureset kn01err

# tests/memt on each model over 16 KB of SDRAM, then across a bank
# boundary, in DDR3 and over its own area, then on broken memory, which it
# must find: five faults of the SDRAM model and a bus error. Four at a time
MEMT_DEPS := memt.S $(addprefix $(ROOT)/tests/memt/, start.S memt.c link.ld Makefile)
obj_dec5k/memt: $(MEMT_DEPS)
	$(MAKE) -s -C $(ROOT)/tests/memt PAUSE=0 O=$(abspath obj_dec5k/memt_out)
	cp obj_dec5k/memt_out/memt.bin $@
obj_dec5k/memt%.bin: export PATH := $(XT)/bin:$(PATH)
obj_dec5k/memt%.bin: export LD_LIBRARY_PATH := $(XT)/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
# the stem: the model and the part of memory to test
obj_dec5k/memt%.bin: obj_dec5k/memt
	$(CROSS)gcc-13 -march=r3000 -mabi=32 -mno-abicalls -fno-pic -mfp32 -EL -nostdlib -G0 -Ttext=0xbfc00000 -e _start \
		-DMODEL=$(firstword $(subst _, ,$*)) '-DARGS="$(lastword $(subst _, ,$*))"' '-DIMAGE="$<"' \
		-Wl,--build-id=none -o obj_dec5k/memt$*.elf memt.S
	$(CROSS)objcopy -O binary -j .text obj_dec5k/memt$*.elf $@
MEMT_RUNS := "1_528k-544k +model=2" "2_528k-544k +model=1" "3_528k-544k +model=0" \
	"2_8184k-8200k +model=1" "2_98304k-98320k +model=1" "2_192k-196k +model=1" \
	$(foreach f,1 2 3 4 5,"2_528k-544k +model=1 +fault=$(f)") "2_528k-544k +model=1 +buserr"
memt: obj_dec5k/Vtb_dec5k $(addprefix obj_dec5k/memt, $(addsuffix .bin, 1_528k-544k 2_528k-544k 3_528k-544k \
		2_8184k-8200k 2_98304k-98320k 2_192k-196k))
	@printf '%s\n' $(MEMT_RUNS) | xargs -P 4 -I{} sh -c 'set -- {}; b=$$1; shift; \
		obj_dec5k/Vtb_dec5k +memt=obj_dec5k/memt$$b.bin +speed=1 $$* >"obj_dec5k/memt$$b$$2.log"; \
		grep -hE "^(PASS|FAIL)" "obj_dec5k/memt$$b$$2.log" | sed "s/$$/ [$$b $$*]/"'
.PHONY: memt

# The ROM files as Main sends them at start (boot0.rom, boot1.rom): both,
# an HX-only boot1.rom, a boot0.rom with its reserved 256 KB filled, odd
# lengths and missing files. ROMS: files with every ROM (scripts/mkbootrom.py), KROM the LK401's
ROMS ?= $(ROOT)/roms/ds5k133.zip $(ROOT)/roms/kit $(ROOT)/roms/cx $(ROOT)/roms/kn01
KROM ?= $(ROOT)/roms/23-LK401.BIN
romfiles: obj_dec5k/Vtb_dec5k roms
	@sh romfiles.sh "$(ROOT)" "$(KROM)" $(ROMS)

obj_lance/Vkmin_ioasic: $(KMIN_SRCS) tb_lance.cpp tb_lance.vlt
	verilator --cc --exe --build -j 8 -Wall --x-assign unique --x-initial unique -O2 \
		--top-module kmin_ioasic --Mdir obj_lance lint.vlt tb_lance.vlt $(KMIN_SRCS) tb_lance.cpp \
		>obj_lance.log 2>&1 || (tail -40 obj_lance.log; false)

# The CD audio tests run Main's own CD module: MAIN=<Main_MiSTer with
# support/dec/dec_cd.cpp>. Without it only a Main that lacks it is tested.
MAIN ?= $(ROOT)/../Main_MiSTer
CD_MAIN := $(abspath $(wildcard $(MAIN)/support/dec/dec_cd.cpp $(MAIN)/support/dec/dec_cd_play.cpp))
CD_FLAGS := $(if $(CD_MAIN),+define+CD_MAIN cd_main.cpp $(CD_MAIN) \
	-CFLAGS "-I$(abspath $(MAIN)) -I$(abspath $(MAIN))/lib/libchdr/include -D_LARGEFILE64_SOURCE")
obj_scsi/Vtb_scsi: $(KMIN_SRCS) $(ROOT)/rtl/fit/hps_bytes.sv tb_scsi.sv cd_main.cpp $(CD_MAIN)
	verilator --binary --timing --timescale 1ns/1ps -j 8 -O2 --x-assign unique --x-initial unique \
		-Wno-fatal -Wno-lint -Wno-style --top-module tb_scsi --Mdir obj_scsi lint.vlt \
		$(KMIN_SRCS) $(ROOT)/rtl/fit/hps_bytes.sv tb_scsi.sv $(CD_FLAGS) >obj_scsi.log 2>&1 || (tail -40 obj_scsi.log; false)

scsi: obj_scsi/Vtb_scsi cdstutter
	@$(if $(CD_MAIN),,echo "CD audio not tested: no MAIN")
	@obj_scsi/Vtb_scsi | grep -E "^(PASS|FAIL)"
	@obj_scsi/Vtb_scsi +kn01 | grep -E "^(PASS|FAIL)"

# the target behind the framework's hps_io and a model of Main: random
# traffic with resets, aborts and image changes; +perf: the rates
TGT_SRCS := $(addprefix $(ROOT)/rtl/kmin/, kmin_pkg.sv kmin_tape.sv kmin_scsi_ddr.sv kmin_scsi_tgt.sv) \
	$(ROOT)/rtl/fit/hps_bytes.sv $(ROOT)/rtl/fit/ddr_share.sv
obj_scsitgt/Vtb_scsitgt: $(TGT_SRCS) $(ROOT)/sys/hps_io.sv tb_scsitgt.sv
	mkdir -p obj_scsitgt
	sed '/^\t\+reg /s/ = 0\([;,]\)/\1/g' $(ROOT)/sys/hps_io.sv >obj_scsitgt/hps_io.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O3 --x-assign unique --x-initial unique \
		-Wno-fatal -Wno-lint -Wno-style -Wno-PROCASSWIRE --top-module tb_scsitgt --Mdir obj_scsitgt \
		$(TGT_SRCS) obj_scsitgt/hps_io.sv tb_scsitgt.sv >obj_scsitgt.log 2>&1 || (tail -40 obj_scsitgt.log; false)
scsitgt: obj_scsitgt/Vtb_scsitgt
	@for m in 1 0 2; do for s in 1 2 3 4; do \
		obj_scsitgt/Vtb_scsitgt +seed=$$s +main=$$m | grep -E "^(PASS|FAIL)"; done; done

# CD-DA with Main's timing (the core's clock scaled to 25 MHz, every time
# in us) and a DDR3 model for the ring: random delays, then Main blocked
# 150 ms, 400 ms and 1 s; steady NODATA must be 0 in all; then Main
# blocked 400 ms from 20 ms into the play: the ring runs dry and the
# output must fade, not step. +load: the two masters ahead of the player
# on the DDR3 port start a command on that many % of their idle clocks, and
# the disks' blocks share the player's port. +data: data reads in between
obj_cdstutter/Vtb_cdstutter: $(ROOT)/rtl/kmin/kmin_cdda.sv $(ROOT)/rtl/fit/ddr_arb.sv $(ROOT)/rtl/fit/ddr_share.sv tb_cdstutter.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O3 -Wno-fatal -Wno-lint -Wno-style -GCLK_HZ=25000000 \
		--top-module tb_cdstutter --Mdir obj_cdstutter $^ >obj_cdstutter.log 2>&1 || (tail -40 obj_cdstutter.log; false)
cdstutter: obj_cdstutter/Vtb_cdstutter
	@obj_cdstutter/Vtb_cdstutter +expect0 +secs=2 | grep -E "^(PASS|FAIL)"
	@obj_cdstutter/Vtb_cdstutter +expect0 +secs=2 +stall_ms=150 | grep -E "^(PASS|FAIL)"
	@obj_cdstutter/Vtb_cdstutter +expect0 +secs=2 +stall_ms=400 | grep -E "^(PASS|FAIL)"
	@obj_cdstutter/Vtb_cdstutter +expect0 +secs=3 +stall_ms=1000 +stall_period_ms=2000 | grep -E "^(PASS|FAIL)"
	@obj_cdstutter/Vtb_cdstutter +expect0 +secs=2 +stall_ms=400 +load=50 | grep -E "^(PASS|FAIL)"
	@obj_cdstutter/Vtb_cdstutter +fade +secs=2 +stall_ms=400 +stall_at_ms=20 | grep -E "^(PASS|FAIL)"
	@obj_cdstutter/Vtb_cdstutter +expect0 +data +secs=2 +stall_ms=400 | grep -E "^(PASS|FAIL)"

# the same, then an Ultrix install tape (scripts/mktape_ultrix.py) read as the installer does
TAP ?= $(ROOT)/roms/ultrix45_base.tap
scsitape: obj_scsi/Vtb_scsi
	@obj_scsi/Vtb_scsi +tap=$(TAP) | grep -E "^(PASS|FAIL)"

lance: obj_lance/Vkmin_ioasic
	@obj_lance/Vkmin_ioasic | grep -E "^(PASS|FAIL)"

# kmin_bus as the KN02 (map, aux area, CSR, ERRADR, CHKSYN, power-up word) and the KN02-BA
obj_k2bus/Vtb_k2bus: $(ROOT)/rtl/kmin/kmin_pkg.sv $(ROOT)/rtl/kmin/kmin_bus.sv tb_k2bus.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_k2bus \
		--Mdir obj_k2bus $^ >obj_k2bus.log 2>&1 || (tail -40 obj_k2bus.log; false)
k2bus: obj_k2bus/Vtb_k2bus
	@obj_k2bus/Vtb_k2bus | grep -E "^(PASS|FAIL)"

# The 5000/200: the KN02-AA PROM and the PMAZ-AA, PMAD-AA ROMs, read in place
# (never copied). kn02smoke: the banner and the DZ tests (about 6 minutes);
# kn02prom: the default tests to the >> prompt, none failed, then printenv typed
# as 8N1 frames on the console pin and answered (about 50 minutes).
K2ROMS ?= $(ROOT)/roms/kit
# With the KN01 ROM (roms/kn01) the image is the 1 MB one, KN01 at 768 KB,
# and the loader check covers its aux words.
K1ROM ?= $(ROOT)/roms/kn01/kn01-aa.v7.01.img
K2ARGS := +kn02 +kn02rom=$(K2ROMS)/kn02_aa_5.3s.bin +pmaz=$(K2ROMS)/pmaz_aa_5.3d.bin \
	+pmad=$(K2ROMS)/pmad_aa_5.3a.bin $(if $(wildcard $(K1ROM)),+kn01rom=$(K1ROM)) +speed=1/2 +lat=4
kn02smoke: obj_nohx/Vkmin_core
	@if [ -f $(K2ROMS)/kn02_aa_5.3s.bin ]; then \
		obj_nohx/Vkmin_core $(K2ARGS) +clocks=200000000 +console=obj_nohx/k2smoke.con \
			+lines=obj_nohx/k2smoke.lines >obj_nohx/k2smoke.out 2>&1; \
		if grep -q "KN02-AA V5.3s" obj_nohx/k2smoke.con && grep -q "7/dz/silo-m" obj_nohx/k2smoke.con && \
		   ! grep -q "TFL" obj_nohx/k2smoke.con; then echo "PASS kn02 smoke (KN02-AA banner, DZ tests)"; \
		else echo "FAIL kn02 smoke"; fi; \
	else echo "PASS kn02 smoke skipped (no KN02 ROMs)"; fi
kn02prom: obj_nohx/Vkmin_core
	obj_nohx/Vkmin_core $(K2ARGS) +clocks=2000000000 +stop='>>' +input='printenv\r' +after=60000000 \
		+console=obj_nohx/k2prom.con +lines=obj_nohx/k2prom.lines >obj_nohx/k2prom.out 2>&1
	@if grep -q ">>" obj_nohx/k2prom.con && grep -q "7/mfg/done" obj_nohx/k2prom.con && \
	   ! grep -q "TFL" obj_nohx/k2prom.con && grep -q "osconsole=" obj_nohx/k2prom.con; then \
		echo "PASS kn02 PROM (default tests, >>, printenv typed on the console line)"; \
	else echo "FAIL kn02 PROM"; fi

# The 3100: the KN01 PROM (roms/kn01, read in place) with 4 MB, no frame
# buffer, from a cold start: the power-up tests 7 to 0 and the memory
# test, the banner, the language asked (4, English), the >> prompt on the
# console line (DZ line 3), then printenv typed as 8N1 frames and
# answered (about 80 minutes).
K1ARGS := +kn01 +kn01rom=$(K1ROM) +banks=1 +speed=1/2 +lat=4
kn01prom: obj_nohx/Vkmin_core
	@if [ -f $(K1ROM) ]; then \
		obj_nohx/Vkmin_core $(K1ARGS) +clocks=1500000000 +ask='(1..16): ' +answer='4\r' \
			+stop='>>' +input='printenv\r' +after=60000000 \
			+console=obj_nohx/k1prom.con +lines=obj_nohx/k1prom.lines >obj_nohx/k1prom.out 2>&1; \
		if grep -q "08-00-2b-17-70-ea" obj_nohx/k1prom.con && grep -q ">>" obj_nohx/k1prom.con && \
		   grep -q "osconsole=" obj_nohx/k1prom.con; then \
			echo "PASS kn01 PROM (cold start, power-up tests, banner, >>, printenv typed on the console line)"; \
		else echo "FAIL kn01 PROM"; fi; \
	else echo "PASS kn01 PROM skipped (no KN01 ROM)"; fi

# The 3100 with the colour frame buffer (HX build): as kn01prom, but the
# console is the screen: the language answered and printenv typed on the
# keyboard, the screen read as text (obj/k1fbprom.scr) and its last
# picture (obj/k1fbprom.png). The power-up tests 7 and 6 test the frame
# buffer, the PCC and the VDAC.
kn01fbprom: obj/Vkmin_core
	@if [ -f $(K1ROM) ]; then \
		obj/Vkmin_core $(K1ARGS) +k1fb=2 +clocks=2000000000 +ask='(1..16):' +answer='4\r' \
			+stop='>>' +input='printenv\r' +after=400000000 +screen=obj/k1fbprom.scr +vpng=obj/k1fbprom.png \
			+console=obj/k1fbprom.con +lines=obj/k1fbprom.lines >obj/k1fbprom.out 2>&1; \
		if grep -qx "7\.\.6\.\.5\.\.4\.\.3\.\.2\.\.1\.\.0" obj/k1fbprom.scr && \
		   grep -q ">>" obj/k1fbprom.scr && grep -q "osconsole=" obj/k1fbprom.scr; then \
			echo "PASS kn01 PROM, colour frame buffer (cold start, power-up tests, >> and printenv on the screen)"; \
		else echo "FAIL kn01 PROM, colour frame buffer"; fi; \
	else echo "PASS kn01 PROM, colour frame buffer skipped (no KN01 ROM)"; fi

# the DC7085 (KN02 DZ) against a host on its lines
obj_dz/Vtb_dz: $(ROOT)/rtl/kmin/kmin_dz.sv tb_dz.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_dz \
		--Mdir obj_dz $^ >obj_dz.log 2>&1 || (tail -40 obj_dz.log; false)
dz: obj_dz/Vtb_dz
	@obj_dz/Vtb_dz | grep -E "^(PASS|FAIL)"

# the KN01's VDAC registers (kn01_vdac)
obj_vdac/Vtb_vdac: $(ROOT)/rtl/kmin/kn01_vdac.sv tb_vdac.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_vdac \
		--Mdir obj_vdac $^ >obj_vdac.log 2>&1 || (tail -40 obj_vdac.log; false)
vdac: obj_vdac/Vtb_vdac
	@obj_vdac/Vtb_vdac | grep -E "^(PASS|FAIL)"

# the KN01's frame buffer, PCC and VDAC (kn01_fb) on hx_slot in KN01 mode
obj_kn01fb/Vtb_kn01fb: $(HX_SRCS) $(ROOT)/rtl/kmin/kn01_vdac.sv $(ROOT)/rtl/kmin/kn01_fb.sv tb_kn01fb.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_kn01fb \
		--Mdir obj_kn01fb $^ >obj_kn01fb.log 2>&1 || (tail -40 obj_kn01fb.log; false)
kn01fb: obj_kn01fb/Vtb_kn01fb
	@obj_kn01fb/Vtb_kn01fb $(ARGS) | grep -E "^(PASS|FAIL)"

# the keyboard beeper: levels per OSD volume, period, edge rate
obj_beeper/Vtb_beeper: $(ROOT)/rtl/kmin/kmin_beeper.sv tb_beeper.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_beeper \
		--Mdir obj_beeper $(ROOT)/rtl/kmin/kmin_beeper.sv tb_beeper.sv >obj_beeper.log 2>&1 || (tail -40 obj_beeper.log; false)
beeper: obj_beeper/Vtb_beeper
	@obj_beeper/Vtb_beeper | grep -E "^(PASS|FAIL)"

clean:
	rm -rf obj_lance obj_lance.log obj obj_nohx obj.log obj_nohx.log obj_gen obj_dec5k obj_dec5k.log obj_hxddr obj_hxddr.log obj_netring obj_netring.log obj_scc obj_scc.log obj_scc0 obj_scc0.log obj_scca obj_scca.log obj_sccf obj_sccf.log obj_sccint obj_sccint.log obj_cdda obj_cdda.log obj_cddaf obj_cddaf.log obj_rtc obj_rtc.log obj_kbd obj_kbd.log obj_scsi obj_scsi.log obj_scsitgt obj_scsitgt.log obj_nvram obj_nvram.log obj_kbd401 obj_kbd401.log obj_memddr obj_memddr.log obj_beeper obj_beeper.log obj_cdstutter obj_cdstutter.log obj_dz obj_dz.log obj_k2bus obj_k2bus.log obj_kn01fb obj_kn01fb.log obj_rtcrate obj_rtcrate.log

.PHONY: nohx roms run lint clean smoke smoke5k romfiles hxddr sccrtc sccfaults sccint cdda cddafaults lance netring kbdmouse kbd401 scsi scsitgt scsitape nvram beeper cdstutter dz vdac kn01fb k2bus kn02smoke kn02prom kn01prom kn01fbprom

# with waveforms: +vcd=<file> +vcd_from=<clock> +vcd_clocks=<n>
obj_vcd/Vkmin_core: $(SRCS) tb_main.cpp lint.vlt
	verilator --cc --exe --build -j 8 $(VFLAGS) --trace -CFLAGS -DVCD --Mdir obj_vcd -o Vkmin_core $(SRCS) tb_main.cpp >obj_vcd.log 2>&1 || (tail -40 obj_vcd.log; false)

# Smoke test for the gate: the boot ROM through the loader, then its first
# I/O (CSR, DMA pointers, MER) and the memory test under way. Needs the ROM.
smoke: obj_nohx/Vkmin_core
	@if $(MAKE) -s obj/ds5000-133_005eb.bin >/dev/null 2>&1; then \
		obj_nohx/Vkmin_core +rom=obj/ds5000-133_005eb.bin +clocks=3000000 +iolog=obj_nohx/smoke.io \
			+console=obj_nohx/smoke.con +lines=obj_nohx/smoke.lines >obj_nohx/smoke.out 2>&1; \
		if grep -q "^FAIL" obj_nohx/smoke.out; then grep "^FAIL" obj_nohx/smoke.out; \
		elif grep -q " W 0c400000 00004000" obj_nohx/smoke.io && grep -q "leds 39" obj_nohx/smoke.out; \
		then echo "PASS kmin smoke (ROM loader, first I/O, memory test)"; \
		else echo "FAIL kmin smoke"; fi; \
	else echo "PASS kmin smoke skipped (no roms/ds5k133.zip)"; fi

# SCC and RTC against their references (the chip on every clock, the time
# update in one clock): every read and output must agree
REF_CHAN := $(abspath obj_gen)/z8030_scc_channel_ref.sv
$(REF_CHAN): $(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv
	mkdir -p $(dir $@)
	sed -e 's/^module z8030_scc_channel #(/module z8030_scc_channel_ref #(/' \
	    -e '/^  input  logic        ce,$$/d' \
	    -e 's/always_ff @(posedge clk) if (ce) begin/always_ff @(posedge clk) begin/' $< >$@.tmp
	mv $@.tmp $@

SCC_SRCS := $(ROOT)/rtl/kmin/kmin_scc.sv $(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv
obj_scc/Vtb_scc: $(SCC_SRCS) scc_ref.sv $(REF_CHAN) tb_scc.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style \
		--top-module tb_scc --Mdir obj_scc $^ >obj_scc.log 2>&1 || (tail -40 obj_scc.log; false)
obj_scc0/Vtb_scc: $(SCC_SRCS) scc_ref.sv $(REF_CHAN) tb_scc.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -GASYNC_ONLY=0 \
		--top-module tb_scc --Mdir obj_scc0 $^ >obj_scc0.log 2>&1 || (tail -40 obj_scc0.log; false)
# the channel whole against ASYNC_ONLY under asynchronous traffic
obj_scca/Vtb_scc_async: $(SCC_SRCS) tb_scc_async.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style \
		--top-module tb_scc_async --Mdir obj_scca $^ >obj_scca.log 2>&1 || (tail -40 obj_scca.log; false)

obj_rtc/Vtb_rtc: $(ROOT)/rtl/kmin/kmin_rtc.sv rtc_ref.sv tb_rtc.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style \
		--top-module tb_rtc --Mdir obj_rtc $^ >obj_rtc.log 2>&1 || (tail -40 obj_rtc.log; false)

obj_nvram/Vtb_nvram: $(ROOT)/rtl/kmin/kmin_rtc.sv $(ROOT)/rtl/fit/dec_nvram.sv $(ROOT)/rtl/fit/hps_bytes.sv tb_nvram.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style \
		--top-module tb_nvram --Mdir obj_nvram $^ >obj_nvram.log 2>&1 || (tail -40 obj_nvram.log; false)

nvram: obj_nvram/Vtb_nvram
	@obj_nvram/Vtb_nvram | grep -E "^(PASS|FAIL|tb_nvram)"

sccrtc: obj_scc/Vtb_scc obj_scc0/Vtb_scc obj_scca/Vtb_scc_async obj_rtc/Vtb_rtc
	@for s in 1 2 3; do obj_scc/Vtb_scc +seed=$$s | grep -E "^(PASS|FAIL)"; done
	@for s in 1 2 3; do obj_scc0/Vtb_scc +seed=$$s | grep -E "^(PASS|FAIL)"; done
	@for s in 1 2 3; do obj_scca/Vtb_scc_async +seed=$$s | grep -E "^(PASS|FAIL)" | head -1; done
	@for s in 1 2 3; do obj_rtc/Vtb_rtc +seed=$$s | grep -E "^(PASS|FAIL)"; done

obj_sccint/Vtb_sccint: $(SCC_SRCS) tb_sccint.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style \
		--top-module tb_sccint --Mdir obj_sccint $^ >obj_sccint.log 2>&1 || (tail -40 obj_sccint.log; false)
sccint: obj_sccint/Vtb_sccint sccint.hex
	@obj_sccint/Vtb_sccint | grep -E "^(PASS|FAIL)"

# kmin_cdda against an earlier copy (CDDA_OLD, a commit): every output the
# same, the samples LATE clocks later. cddafaults: the copy against itself
# with LATE=1 must fail.
CDDA_OLD ?= 98109bc
LATE ?= 1
obj_cdda/Vcdda_tb: $(ROOT)/rtl/kmin/kmin_cdda.sv cdda_tb.sv tb_cdda.cpp
	mkdir -p obj_cdda
	git -C $(ROOT) show $(CDDA_OLD):rtl/kmin/kmin_cdda.sv | sed 's/^module kmin_cdda/module cdda_old/' > obj_cdda/old.sv
	verilator --cc --exe --build -j 2 -O3 -Wno-fatal -Wno-WIDTH -GLATE=$(LATE) --top-module cdda_tb --Mdir obj_cdda \
		cdda_tb.sv obj_cdda/old.sv $(ROOT)/rtl/kmin/kmin_cdda.sv $(abspath tb_cdda.cpp) >obj_cdda.log 2>&1 || (tail -40 obj_cdda.log; false)
cdda: obj_cdda/Vcdda_tb
	@for s in 1 2 3 4; do r=$$(obj_cdda/Vcdda_tb $$s 2000000 2>&1); echo "$$r" | grep -E "^(PASS|FAIL)|cdda:"; echo "$$r" | grep -q "^PASS" || exit 1; done
cddafaults:
	rm -rf obj_cddaf; mkdir -p obj_cddaf
	sed 's/^module kmin_cdda/module cdda_old/' $(ROOT)/rtl/kmin/kmin_cdda.sv > obj_cddaf/old.sv
	verilator --cc --exe --build -j 2 -O3 -Wno-fatal -Wno-WIDTH -GLATE=1 --top-module cdda_tb --Mdir obj_cddaf \
		cdda_tb.sv obj_cddaf/old.sv $(ROOT)/rtl/kmin/kmin_cdda.sv $(abspath tb_cdda.cpp) >obj_cddaf.log 2>&1 || (tail -40 obj_cddaf.log; false)
	@! obj_cddaf/Vcdda_tb 1 2000000 && echo "PASS cddafaults: no shift caught"
	rm -rf obj_cddaf obj_cddaf.log

# one PCLK short of TrC: tb_scc must fail
sccfaults: $(REF_CHAN)
	rm -rf obj_sccf; mkdir -p obj_sccf
	sed "s/c_rec <= 3'd7;/c_rec <= 3'd6;/" $(ROOT)/rtl/kmin/kmin_scc.sv > obj_sccf/kmin_scc.sv
	! cmp -s obj_sccf/kmin_scc.sv $(ROOT)/rtl/kmin/kmin_scc.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_scc \
		--Mdir obj_sccf obj_sccf/kmin_scc.sv $(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv scc_ref.sv $(REF_CHAN) tb_scc.sv \
		>obj_sccf.log 2>&1 || (tail -40 obj_sccf.log; false)
	obj_sccf/Vtb_scc +seed=1 +accesses=2000 > obj_sccf/run.log; grep -m1 "PCLK rises after" obj_sccf/run.log
	@! grep -q "^PASS" obj_sccf/run.log && echo "PASS sccfaults: one PCLK short of TrC caught"
	rm -rf obj_sccf obj_sccf.log

# r3000_ddr (memory banks in DDR3) against a DDR3 port model and a reference memory
obj_memddr/Vtb_r3000_ddr: $(ROOT)/rtl/mem/r3000_ddr.sv tb_r3000_ddr.sv
	verilator --binary --timing --timescale 1ns/1ps -j 8 -Wall -Wno-fatal --top-module tb_r3000_ddr \
		--Mdir obj_memddr lint.vlt $^ >obj_memddr.log 2>&1 || (tail -40 obj_memddr.log; false)

memddr: obj_memddr/Vtb_r3000_ddr
	@for s in 1 2 3; do obj_memddr/Vtb_r3000_ddr +seed=$$s | grep -E "^(PASS|FAIL)" | head -3; done

# the RTC's periodic interrupt through the IOASIC, accesses on the Authentic clock enable
RTCRATE_SRCS := $(addprefix $(ROOT)/rtl/kmin/, kmin_pkg.sv kmin_scc.sv kmin_rtc.sv kmin_asc.sv kmin_lance.sv kmin_dz.sv kn01_vdac.sv kn01_sii.sv kmin_ioasic.sv) \
	$(ROOT)/rtl/vendor/k8000/z8030_scc_channel.sv $(ROOT)/rtl/cpu/r3000_throttle.sv
obj_rtcrate/Vtb_rtcrate: $(RTCRATE_SRCS) tb_rtcrate.sv
	verilator --binary --timing --timescale 1ns/1ps -j 8 -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_rtcrate \
		--Mdir obj_rtcrate lint.vlt $^ >obj_rtcrate.log 2>&1 || (tail -40 obj_rtcrate.log; false)
# the system slot behind kmin_bus, accesses back to back
obj_sysio/Vtb_sysio: $(RTCRATE_SRCS) $(ROOT)/rtl/kmin/kmin_bus.sv tb_sysio.sv
	verilator --binary --timing --timescale 1ns/1ps -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style \
		--top-module tb_sysio --Mdir obj_sysio $^ >obj_sysio.log 2>&1 || (tail -40 obj_sysio.log; false)
sysio: obj_sysio/Vtb_sysio
	@obj_sysio/Vtb_sysio | grep -E "^(PASS|FAIL)"
.PHONY: sysio

rtcrate: obj_rtcrate/Vtb_rtcrate
	@obj_rtcrate/Vtb_rtcrate +lat_us=50 | grep -E "^(PASS|FAIL)"
	@obj_rtcrate/Vtb_rtcrate +lat_us=3800 | grep -E "^(PASS|FAIL)"
.PHONY: rtcrate
