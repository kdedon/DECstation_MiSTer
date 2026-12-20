derive_pll_clocks
derive_clock_uncertainty

# core specific constraints
# One clock, 100 MHz, for the whole core and the framework side of hps_io.
#
# The machine steps only with kmin_core's cpu_ce, which is never high on
# two clocks in a row (r3000_throttle: by construction, with an assertion
# there; the benches also check it). Its registers:
#   - everything under kmin:u_kmin: CPU, FPU, caches, TLB, write buffer,
#     KN02-BA board bus (MER, MSR, CPU ASIC, bus timer). Every always_ff
#     there opens with "if (en)", en = cpu_ce (tb/cpu/gate.sh checks it).
#   - r3000_bus_ce:u_bce|ce_*: the ce side of the memory port.
#   - kmin_core ce_rst_n and ce_cpu_rst_n: the resets.
# A path between two of them launches and captures on cpu_ce clocks, so it
# has two clocks. So does a path into them from r3000_bus_ce:u_bce|pr_*,
# the word presented to the machine: it loads on any clock except one
# followed by a cpu_ce clock (cpu_ce_next), so it too holds for two clocks
# before each cpu_ce clock.
#
# Why two clocks is safe: a register here loads only at the end of a clock
# with cpu_ce high, so a value launched by one of them is held for at least
# two clocks, and the clock edge in between (cpu_ce low) captures nothing
# new: a hardware clock enable ignores D, and an enable built as a feedback
# mux selects the register's own output. Hold keeps the one-clock check
# (hold 1).
#
# It stays safe only while:
#   - cpu_ce is never high on two clocks in a row, and cpu_ce_next is high
#     exactly on the clock before each cpu_ce clock;
#   - every register matched by ce_regs loads only with cpu_ce, reset
#     included (gate.sh greps the CPU, FPU, kmin.sv and kmin_bus.sv), and
#     pr_* never loads with cpu_ce_next, reset included; no RAM under
#     u_kmin gets read-during-write bypass registers from synthesis (they
#     load on every clock: use no_rw_check);
#   - no register that loads on other clocks is matched, such as a retimed
#     one whose inputs come from outside this set. Retiming is off for
#     these instances (QSF); duplicates keep their original's D and enable,
#     so they may stay;
#   - every path from or to a register outside the set keeps one clock.
#
# Everything else runs every clock and keeps the one-clock check, also on
# paths to or from the registers above: the throttle, the system slot
# (IOASIC, SCC, RTC, 53C94, LANCE) and the HX, which meet the machine only
# through the slot contract (req held until ack with take = cpu_ce), the
# SDRAM port and controller, the HX DDR3 port and ROM loader, the boot ROM
# loader and the CPU reset request, the OSD settings, and the framework.
set ce_regs [get_registers {*|kmin_core:u_core|kmin:u_kmin|* *|kmin_core:u_core|r3000_bus_ce:u_bce|ce_* *|kmin_core:u_core|ce_rst_n* *|kmin_core:u_core|ce_cpu_rst_n*}]
set ce_src  [get_registers {*|kmin_core:u_core|kmin:u_kmin|* *|kmin_core:u_core|r3000_bus_ce:u_bce|ce_* *|kmin_core:u_core|ce_rst_n* *|kmin_core:u_core|ce_cpu_rst_n* *|kmin_core:u_core|r3000_bus_ce:u_bce|pr_*}]
# The block RAMs' ports load with the enable too (ce_ram), but the enable
# pins themselves are looked at on every clock. So are all write pins of the
# MLABs, which ce_lutram drives from registers. scripts/ram_ports.tcl checks
# that these names matched.
set ce_one [get_registers -nowarn {*|kmin:u_kmin|*ram_block*~CLOCK*_ENABLE* *|kmin:u_kmin|*altdpram:*~OBSERVABLE*}]
set ce_dst [remove_from_collection $ce_regs $ce_one]
set_multicycle_path -setup -end 2 -from $ce_src -to $ce_dst
set_multicycle_path -hold  -end 1 -from $ce_src -to $ce_dst

# The SCCs (kmin_scc) step on their own clock enable, ce, which toggles:
# high on every second clock. Every register of the channels and every
# kmin_scc register named c_* loads only on a ce clock (tb/cpu/gate.sh
# greps their always_ff), and the channels read only c_* registers and
# their own; c_* registers load from the bus and the pins only into the
# ones that are not destinations here (the access as taken, the pins and
# edges). So a path from these registers to the channels, to the chip's
# pointer, vector and WR9 (c_ptr, c_vec, c_wr9, loaded from the access as
# taken or from a write landing in a channel), to the recovery and reset
# hold counters and the /DS rise (c_rec, c_hold, c_dsr) or to the read
# result (c_rdata) launches and captures on ce clocks: two clocks. Retiming is off for the SCCs (QSF). Paths out of the
# SCC (rd, rdy, irq, txd) and into c_* from the bus keep one clock.
set scc_src [get_registers {*|kmin_scc:*|c_* *|kmin_scc:*|z8030_scc_channel:*|*}]
set scc_dst [get_registers {*|kmin_scc:*|z8030_scc_channel:*|* *|kmin_scc:*|c_ptr* *|kmin_scc:*|c_vec* *|kmin_scc:*|c_wr9* *|kmin_scc:*|c_rec* *|kmin_scc:*|c_hold* *|kmin_scc:*|c_dsr* *|kmin_scc:*|c_rdata*}]
set_multicycle_path -setup -end 2 -from $scc_src -to $scc_dst
set_multicycle_path -hold  -end 1 -from $scc_src -to $scc_dst

# The LK401's 8051 and key matrix (lk201 in kmin_kbd401) step on their own
# clock enable, high on every second clock (vendored, every register under
# ce: rtl/vendor/MANIFEST.txt), and their inputs from outside (the ROM byte
# held two clocks, the matrix, rxd, osc_ce from a register stepped on ce)
# keep one clock. Paths among their registers launch and capture on ce
# clocks: two clocks.
set kbd_regs [get_registers {*|kmin_kbd401:*|lk201:u_kbd|*}]
set kbd_dst [remove_from_collection $kbd_regs [get_registers -nowarn {*|lk201:u_kbd|*ram_block*~CLOCK*_ENABLE*}]]
set_multicycle_path -setup -end 2 -from $kbd_regs -to $kbd_dst
set_multicycle_path -hold  -end 1 -from $kbd_regs -to $kbd_dst

# The LoFi card (LOFI_DSP56K, lofi_card) runs on PLL output 1, 26.67 MHz;
# its clock and the core's are asynchronous for the design, and every path
# between them is one of lofi_card's crossings:
#   - levels and handshake toggles into a two-flop synchronizer
#     (lofi_sync, from a register of the other side);
#   - payload (the access, its read data, a sample pair) that holds from
#     the clock its toggle changes until the other side has seen the
#     toggle through two flops and taken it: at least one period of the
#     receiving clock (10 ns at 100 MHz, 37.5 ns at 26.67 MHz).
# The two clocks share a VCO, so the analyser would otherwise time them as
# related with edges 2.5 ns apart. Every path between them is bounded at
# 9.5 ns (under the shortest hold of a payload) and has no hold check.
set lofi_clk [get_clocks -nowarn {*|pll|pll_inst|altera_pll_i|*[1].*|divclk}]
if {[get_collection_size $lofi_clk] > 0} {
	set core_clk [get_clocks {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}]
	set_max_delay -from $core_clk -to $lofi_clk 9.5
	set_max_delay -from $lofi_clk -to $core_clk 9.5
	set_false_path -hold -from $core_clk -to $lofi_clk
	set_false_path -hold -from $lofi_clk -to $core_clk
}

# The scan-out pixel clock (dec_pixclk, reprogrammed per display mode) is
# asynchronous to every other clock and timed at each of its rates. It
# powers up at 69.1968 MHz, which Quartus derives. pix_direct is the HX's
# 130.808 MHz rate. It runs only with direct video, when the scaler's
# output is unused, so its paths into the scaler are cut. pix_scaler is the
# HX's 88.009 MHz rate, the fastest the scaler takes.
# Between the pixel clock and the core clock every path is one of the
# crossings (hx_sync, hx_xword, the scan-out FIFO's Gray pointers and its
# dual-clock RAM): bounded at 7 ns, under a pixel clock period, with no
# hold check, as for the LoFi card's clock. Other clocks: asynchronous.
# The bounds include the two clocks' latency difference.
set pix_clk [get_clocks -nowarn {*|pixclk|pll_i|*divclk}]
if {[get_collection_size $pix_clk] > 0} {
	set pix_pin [get_pins -compatibility_mode {*|pixclk|pll_i|*|counter[0].output_counter|divclk}]
	create_clock -add -name pix_direct -period 7.644 $pix_pin
	create_clock -add -name pix_scaler -period 11.362 $pix_pin
	set pix_all [get_clocks {pix_direct pix_scaler *|pixclk|pll_i|*divclk}]
	set core_clk0 [get_clocks {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}]
	set_clock_groups -exclusive -group $pix_clk -group [get_clocks pix_direct] -group [get_clocks pix_scaler]
	set_clock_groups -asynchronous -group $pix_all \
		-group [remove_from_collection [all_clocks] [add_to_collection $pix_all $core_clk0]]
	set_max_delay -from $core_clk0 -to $pix_all 7.0
	set_max_delay -from $pix_all -to $core_clk0 7.0
	# A held word is taken three pixel clocks after its toggle starts
	# across (two flops, then the load), so its data may take two (14 ns).
	# So may single levels and toggles, whose arrival only adds latency. The
	# FIFO's Gray pointers need their bits to arrive within one period of the
	# clock that steps them, so no two steps are in flight at once. The bits
	# share both clocks, so the latency difference in the bound is common to
	# them: g_wps 9.5 ns of the core clock's 10, g_rps the 7 ns above of the
	# pixel clock's 7.6. Only the crossing registers: a synchronizer's
	# first flop, a held word's copy from its holding register.
	set_max_delay -from $core_clk0 -to [get_registers {*|hx_scan:u_scan|pv_n[*] *|hx_sync:u_*|s[0] *|hx_sync:g_lov*|s[0]}] 14.0
	set_max_delay -from [get_registers {*|hx_xword:*|hold[*]}] -to [get_registers {*|hx_xword:*|q[*]}] 14.0
	set_max_delay -from $core_clk0 -to [get_registers {*|hx_scan:u_scan|hx_sync:g_wps*|s*}] 9.5
	set_false_path -hold -from $core_clk0 -to $pix_all
	set_false_path -hold -from $pix_all -to $core_clk0
	set_false_path -from [get_clocks pix_direct] -to [get_keepers {*ascal:ascal|*}]
	# The framework's own crossings into the pixel clock: OSD and HPS
	# settings, steady while a frame is drawn, which it uses unsynchronised
	# (sys_top.sdc exempts the neighbouring ones). Our crossings stay bounded.
	set_false_path -from [get_registers {cfg_done* LFB_EN* LFB_FLT* HDMI_PR* FREESCALE* lowlat* subcarrier}] -to $pix_all
	set_false_path -from [get_registers {*vga_osd|info* *vga_osd|osd_enable* *vga_osd|osd_h[*] *vga_osd|osd_w[*]}] -to $pix_all
	set_false_path -from [get_registers {*|hps_io:hps_io|status[*]}] -to [get_registers {*|video_freak:video_freak|*}]
} else {
	post_message -type error "DECstation5k.sdc: pixel clock not found"
}

# The machine model (dec5k model_q, kn02_q, kn01_q) is latched only while the
# CPU is held in reset (cpu_run low) and no memory word is under way, and
# is constant while it runs: two clocks.
set mdl_src [get_registers {*|dec5k:dec5k|model_q* *|dec5k:dec5k|kn02_q *|dec5k:dec5k|kn01_q}]
set_multicycle_path -setup -end 2 -from $mdl_src
set_multicycle_path -hold  -end 1 -from $mdl_src
# Into the pixel clock it is a setting, steady while a frame is drawn.
if {[get_collection_size $pix_clk] > 0} {
	set_false_path -from $mdl_src -to $pix_all
}
