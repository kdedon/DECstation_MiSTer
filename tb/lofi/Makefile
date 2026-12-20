# LoFi (AV01B-AA) slot bench, top tb_lofi (lofi_slot + lofi_sram_bram) at a
# 4 MHz clock.
#   make run     build and run obj/Vtb_lofi
#   make lint    verilator -Wall on rtl/tc/lofi
#   make rom     regenerate rtl/tc/lofi/lofi_rom.hex
# The DSP56001 version, top tb_lofi_dsp (lofi_slot_dsp) at 27 MHz, running
# AudioFile's main.lod (LOFI_LOD; scripts/get_lofi_lod.sh extracts it):
#   make run-dsp   build and run obj_dsp/Vtb_lofi_dsp
#   make lint-dsp  verilator -Wall on lofi_slot_dsp and the core
# The card behind its clock crossing (lofi_card: slot side at 100 MHz, card
# at 26.67 MHz), the same sequence from the slot side, two clock phases:
#   make run-card  build and run obj_card/Vtb_lofi_card
#   make lint-card verilator -Wall on lofi_card
# The codec (am79c30a) against a model, short:
#   make run-am79  registers, gains, tones, interrupts, then random traffic
#   make mutants   planted bugs that run-am79 or run-dsp must find
# The DSP core alone, N and M read the instruction after their write, also
# with the N, M RAMs writing one clock late (nm_late.py):
#   make run-nm
ROOT := $(abspath ../..)
include $(ROOT)/rtl/tc/lofi/sources.mk
SRCS := $(LOFI_SRCS) $(LOFI_DIR)lofi_sram_bram.sv tb_lofi.sv
VFLAGS := -Wall --x-assign unique --x-initial unique -O3 --top-module tb_lofi \
	'+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"' -CFLAGS "-O2 -std=c++17"
FIR_DEF := '-DLOFI_FIR=\"$(LOFI_DIR)am79_fir.hex\"'
LOFI_LOD ?= $(ROOT)/build/lofi/main.lod
DSP_OBJ ?= obj_dsp
DSP_SRCS := $(LOFI_DSP_SRCS) tb_lofi_dsp.sv
DSP_VFLAGS := -Wall --x-assign unique --x-initial unique -O3 --top-module tb_lofi_dsp \
	-I$(DSP56K_DIR) $(DSP56K_DIR)lint.vlt -CFLAGS "-O2 -std=c++17 -DLOFI_DSP $(FIR_DEF)" \
	'+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"'

CARD_SRCS := $(LOFI_CARD_SRCS) tb_lofi_card.sv
CARD_VFLAGS := -Wall --x-assign unique --x-initial unique -O3 --top-module tb_lofi_card \
	-I$(DSP56K_DIR) $(DSP56K_DIR)lint.vlt -CFLAGS "-O2 -std=c++17 -DLOFI_DSP -DLOFI_CARD $(FIR_DEF)" \
	'+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"'

obj/Vtb_lofi: $(SRCS) tb_main.cpp $(LOFI_DIR)lofi_rom.hex
	verilator --cc --exe --build -j 4 $(VFLAGS) --Mdir obj -o Vtb_lofi $(SRCS) tb_main.cpp >obj.log 2>&1 || (tail -30 obj.log; false)

$(DSP_OBJ)/Vtb_lofi_dsp: $(DSP_SRCS) tb_main.cpp $(LOFI_DIR)lofi_rom.hex
	verilator --cc --exe --build -j 4 $(DSP_VFLAGS) --Mdir $(DSP_OBJ) -o Vtb_lofi_dsp $(DSP_SRCS) $(CURDIR)/tb_main.cpp $(EXTRA) >$(DSP_OBJ).log 2>&1 || (tail -30 $(DSP_OBJ).log; false)

obj_card/Vtb_lofi_card: $(CARD_SRCS) tb_main.cpp $(LOFI_DIR)lofi_rom.hex
	verilator --cc --exe --build -j 4 $(CARD_VFLAGS) --Mdir obj_card -o Vtb_lofi_card $(CARD_SRCS) tb_main.cpp >obj_card.log 2>&1 || (tail -30 obj_card.log; false)

run-card: obj_card/Vtb_lofi_card
	LOFI_LOD=$(LOFI_LOD) obj_card/Vtb_lofi_card +phase=0
	LOFI_LOD=$(LOFI_LOD) obj_card/Vtb_lofi_card +phase=23

lint-card:
	verilator --lint-only -Wall --top-module lofi_card -I$(DSP56K_DIR) $(DSP56K_DIR)lint.vlt \
		'+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"' $(LOFI_CARD_SRCS)

run: obj/Vtb_lofi
	obj/Vtb_lofi

run-dsp: $(DSP_OBJ)/Vtb_lofi_dsp
	LOFI_LOD=$(LOFI_LOD) $(DSP_OBJ)/Vtb_lofi_dsp

AM79 ?= $(LOFI_DIR:/=)
AM79_OBJ ?= obj_am79
AM79_TB := $(addprefix $(AM79)/,am79c30a.sv am79_map.sv am79_fir.sv am79_ram.sv) $(LOFI_DIR)lofi_nco.sv tb_am79.sv
SEEDS ?= 1 2 3
$(AM79_OBJ)/Vtb_am79: $(AM79_TB) tb_am79.cpp $(addprefix $(AM79)/,am79_prog.hex am79_sin.hex am79_fir.hex)
	mkdir -p $(AM79_OBJ)
	verilator --cc --exe --build -j 2 -Wall --x-assign unique --x-initial unique -O3 --top-module tb_am79 \
		'+define+LOFI_HEX_DIR="$(AM79)/"' -CFLAGS "-O2 -std=c++17 -w" --Mdir $(AM79_OBJ) -o Vtb_am79 \
		$(AM79_TB) $(CURDIR)/tb_am79.cpp $(EXTRA) >$(AM79_OBJ)/log 2>&1 || (tail -30 $(AM79_OBJ)/log; false)

run-am79: $(AM79_OBJ)/Vtb_am79
	$(AM79_OBJ)/Vtb_am79 +coef=$(AM79)/am79_fir.hex
	@for s in $(SEEDS); do $(AM79_OBJ)/Vtb_am79 +coef=$(AM79)/am79_fir.hex +seed=$$s +n=3000 || exit 1; done

NM_OBJ ?= obj_nm
NM_CORE ?= $(DSP56K_DIR)dsp56k_core.sv
NM_SRCS := $(addprefix $(DSP56K_DIR), dsp56k_alu.sv dsp56k_dec.sv dsp56k_rom.sv dsp_periph.sv dsp_ram.sv) tb_dsp_nm.sv
NM_VFLAGS := --binary --timing --timescale 1ns/1ps -Wall -Wno-fatal --top-module tb_dsp_nm -I$(DSP56K_DIR) $(DSP56K_DIR)lint.vlt -CFLAGS "-O1 -w"
$(NM_OBJ)/late.sv: $(NM_CORE) nm_late.py
	mkdir -p $(NM_OBJ)
	python3 nm_late.py $(NM_CORE) $@
$(NM_OBJ)/now/Vtb_dsp_nm: $(NM_CORE) $(NM_SRCS)
	mkdir -p $(NM_OBJ)
	verilator $(NM_VFLAGS) --Mdir $(NM_OBJ)/now $(NM_CORE) $(NM_SRCS) >$(NM_OBJ).now.log 2>&1 || (tail -30 $(NM_OBJ).now.log; false)
$(NM_OBJ)/late/Vtb_dsp_nm: $(NM_OBJ)/late.sv $(NM_SRCS)
	verilator $(NM_VFLAGS) --Mdir $(NM_OBJ)/late $(NM_OBJ)/late.sv $(NM_SRCS) >$(NM_OBJ).late.log 2>&1 || (tail -30 $(NM_OBJ).late.log; false)
run-nm: $(NM_OBJ)/now/Vtb_dsp_nm $(NM_OBJ)/late/Vtb_dsp_nm
	$(NM_OBJ)/now/Vtb_dsp_nm
	$(NM_OBJ)/late/Vtb_dsp_nm

mutants:
	python3 mutants.py

lint:
	verilator --lint-only -Wall --top-module lofi_slot '+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"' $(LOFI_SRCS)
	verilator --lint-only -Wall $(LOFI_DIR)lofi_sram_bram.sv

lint-dsp:
	verilator --lint-only -Wall --top-module lofi_slot_dsp -I$(DSP56K_DIR) $(DSP56K_DIR)lint.vlt \
		'+define+LOFI_HEX_DIR="$(ROOT)/rtl/tc/lofi/"' $(LOFI_DSP_SRCS)

rom:
	python3 $(ROOT)/scripts/mklofirom.py

clean:
	rm -rf obj obj.log obj_dsp obj_dsp.log obj_card obj_card.log obj_am79 obj_mut* obj_nm obj_nm.*.log

.PHONY: run run-dsp run-card run-am79 run-nm mutants lint lint-dsp lint-card rom clean
