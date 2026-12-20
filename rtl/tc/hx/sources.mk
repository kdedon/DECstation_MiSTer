HX_DIR  := $(dir $(lastword $(MAKEFILE_LIST)))
HX_SRCS := $(addprefix $(HX_DIR), hx_sync.sv hx_xword.sv hx_sfb.sv hx_memarb.sv hx_vtime.sv hx_scan.sv hx_bt459.sv hx_slot.sv)
