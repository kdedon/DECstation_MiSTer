# HX (PMAGB-BA) slot bench, top hx_slot, against tb/hx/sfb_ref.h.
#   make            build obj/Vhx_slot
#   make run [ARGS="+seed=2 +ops=50000 +rom=pmagb-ba.bin +full +ppm=f.ppm +perf +fast +sfb25 +tc25"]
#   make run25      the same with a 25 MHz TURBOchannel (5000/200): obj/tc25/Vhx_slot
#   make lint       verilator -Wall on rtl/tc/hx
#   make cx         hx_slot as a CX (PMAG-BA): ROM, VRAM, Bt459, retrace interrupt, picture
#   make gate       lint, twelve seeds (Authentic at 12.5 and 25 MHz, Fast), the option
#                   ROM and a 1280x1024 frame, the throughput table at the three speeds
#                   (scan-out must not underrun)
ROOT := $(abspath ../..)
include $(ROOT)/rtl/tc/hx/sources.mk
VFLAGS := -Wall --x-assign unique --x-initial unique -O3 --top-module hx_slot \
	-CFLAGS "-O2 -std=c++17"

obj/Vhx_slot: $(HX_SRCS) tb_main.cpp sfb_ref.h
	verilator --cc --exe --build -j 4 $(VFLAGS) --Mdir obj -o Vhx_slot $(HX_SRCS) tb_main.cpp >obj.log 2>&1 || (tail -30 obj.log; false)

obj/tc25/Vhx_slot: $(HX_SRCS) tb_main.cpp sfb_ref.h
	mkdir -p obj
	verilator --cc --exe --build -j 4 $(VFLAGS) -GTC_DEN=100 --Mdir obj/tc25 -o Vhx_slot $(HX_SRCS) $(CURDIR)/tb_main.cpp >obj/tc25.log 2>&1 || (tail -30 obj/tc25.log; false)

run: obj/Vhx_slot
	obj/Vhx_slot $(ARGS)

run25: obj/tc25/Vhx_slot
	obj/tc25/Vhx_slot $(ARGS)

lint:
	verilator --lint-only -Wall --top-module hx_slot $(HX_SRCS)

# The option ROM is unpacked from roms/roms.zip when it is there; never commit it.
obj/pmagb-ba.bin:
	mkdir -p obj && unzip -p $(ROOT)/roms/roms.zip pmagb-ba.bin >$@ || rm -f $@

gate: obj/Vhx_slot
	@$(MAKE) -s lint >/dev/null 2>&1 && echo "PASS hx lint" || echo "FAIL hx lint"
	@for s in 1 2 3 4; do obj/Vhx_slot +seed=$$s | tail -1; obj/Vhx_slot +seed=$$((s+4)) +fast | tail -1; \
		obj/Vhx_slot +seed=$$((s+12)) +sfb25 | tail -1; done
	@obj/Vhx_slot +seed=17 +ops=500 +sfb25 +tc25 | tail -1
	@-$(MAKE) -s obj/pmagb-ba.bin >/dev/null 2>&1
	@if [ -s obj/pmagb-ba.bin ]; then obj/Vhx_slot +seed=9 +ops=5000 +full +rom=obj/pmagb-ba.bin | tail -1; \
	else obj/Vhx_slot +seed=9 +ops=5000 +full | tail -1; fi
	@obj/Vhx_slot +seed=10 +ops=500 +perf | tail -1
	@obj/Vhx_slot +seed=11 +ops=500 +perf +fast | tail -1
	@obj/Vhx_slot +seed=12 +ops=500 +perf +sfb25 | tail -1

obj_cx/Vtb_cx: $(HX_SRCS) tb_cx.sv
	verilator --binary -j 4 --timing --timescale 1ns/1ps -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_cx \
		--Mdir obj_cx $(HX_SRCS) tb_cx.sv >obj_cx.log 2>&1 || (tail -30 obj_cx.log; false)
cx: obj_cx/Vtb_cx
	@obj_cx/Vtb_cx $(ARGS) | grep -E "^(PASS|FAIL|note)"

clean:
	rm -rf obj obj.log obj_cx obj_cx.log

.PHONY: run run25 lint gate clean cx
