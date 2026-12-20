KMIN_DIR  := $(dir $(lastword $(MAKEFILE_LIST)))
KMIN_SRCS := $(addprefix $(KMIN_DIR), kmin_pkg.sv kmin_bus.sv kmin.sv kmin_scc.sv kmin_rtc.sv \
	kmin_asc.sv kmin_cdda.sv kmin_tape.sv kmin_scsi_ddr.sv kmin_scsi_tgt.sv kmin_lance.sv kmin_dz.sv kn01_vdac.sv kn01_fb.sv kn01_sii.sv kmin_ioasic.sv kmin_serline.sv kmin_beeper.sv kmin_vsxxx.sv kmin_core.sv) \
	$(KMIN_DIR)../vendor/k8000/z8030_scc_channel.sv \
	$(KMIN_DIR)../cpu/r3000_throttle.sv $(KMIN_DIR)../mem/r3000_bus_ce.sv
