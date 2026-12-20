LOFI_DIR  := $(dir $(lastword $(MAKEFILE_LIST)))
LOFI_SRCS := $(addprefix $(LOFI_DIR), lofi_dsc.sv lofi_mix.sv lofi_nco.sv lofi_pump.sv lofi_slot.sv)
DSP56K_DIR := $(abspath $(LOFI_DIR)../../vendor/dsp56k)/
DSP56K_SRCS := $(addprefix $(DSP56K_DIR), dsp56k_core.sv dsp56k_alu.sv dsp56k_dec.sv dsp56k_rom.sv dsp_periph.sv dsp_ram.sv)
AM79_SRCS := $(addprefix $(LOFI_DIR), am79c30a.sv am79_map.sv am79_fir.sv am79_ram.sv)
LOFI_DSP_SRCS := $(AM79_SRCS) $(addprefix $(LOFI_DIR), lofi_nco.sv lofi_slot_dsp.sv) $(DSP56K_SRCS)
LOFI_CARD_SRCS := $(addprefix $(LOFI_DIR), lofi_sync.sv lofi_card.sv) $(LOFI_DSP_SRCS)
