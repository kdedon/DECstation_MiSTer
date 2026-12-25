# Fails unless the RAM pins named in DECstation5k.sdc exist and are timed at
# one clock, without negative slack, at every corner. An MLAB has a data pin
# and an enable for each bit.
#   quartus_sta -t scripts/ram_ports.tcl
project_open DECstation5k
create_timing_netlist
read_sdc
set T [get_clock_info -period [get_clocks {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}]]
set bad 0
set groups {
	{M10K enable} {*|kmin:u_kmin|*ram_block*~CLOCK*_ENABLE*}
	{LK401 enable} {*|lk201:u_kbd|*ram_block*~CLOCK*_ENABLE*}
}
foreach {nm ram} {
	regfile r3000_regfile:u_rf|ce_lutram:u_mem
	d_col   r3000_cpu:u_cpu|ce_lutram:u_d_col
	wbuf    r3000_wbuf:u_wbuf|ce_lutram:u_q
	{FGR A} r3010_fgr:u_fgr|ce_lutram:u_a
	{FGR B} r3010_fgr:u_fgr|ce_lutram:u_b
	{FGR C} r3010_fgr:u_fgr|ce_lutram:u_c
} {
	foreach {pn pin} {address PORTAADDRESSREGOUT data PORTADATAINREGOUT enable VIRTUALREGOUT} {
		lappend groups "$nm $pn" "*|$ram|*altdpram:*~OBSERVABLE$pin*"
	}
}
# every MLAB below the machine, named above or not
lappend groups {all MLAB pins} {*|kmin:u_kmin|*altdpram:*~OBSERVABLE*}
foreach {nm pat} $groups {
	set pins($nm) [get_collection_size [get_registers -nowarn $pat]]
	puts "ram_ports: $nm: $pins($nm) pins"
	if {$pins($nm) == 0} { set bad 1; puts "ram_ports: FAIL $nm: no pins" }
}
foreach nm {regfile d_col wbuf {FGR A} {FGR B} {FGR C}} {
	foreach k {address data enable} { set n_$k $pins([set x "$nm $k"]) }
	if {$n_data == 0 || $n_data != $n_enable || $n_address % $n_data != 0} {
		set bad 1
		puts "ram_ports: FAIL $nm: pins missing"
	}
}
foreach_in_collection oc [get_available_operating_conditions] {
	set_operating_conditions $oc
	update_timing_netlist
	set corner [get_operating_conditions_info $oc -display_name]
	foreach {nm pat} $groups {
		if {$pins($nm) == 0} { continue }
		set n 0; set slow 0; set worst 999
		foreach_in_collection p [get_timing_paths -setup -npaths 20000 -nworst 1 -to [get_registers $pat]] {
			incr n
			set s [get_path_info $p -slack]
			if {$s < $worst} { set worst $s }
			if {[get_path_info $p -latch_time] - [get_path_info $p -launch_time] > 1.5 * $T} { incr slow }
		}
		set ok [expr {$n > 0 && $slow == 0 && $worst >= 0}]
		if {!$ok} { set bad 1 }
		puts "ram_ports: [expr {$ok ? {OK} : {FAIL}}] $nm, $corner: $n timed, $slow over one clock, worst slack $worst"
	}
}
project_close
puts "ram_ports: [expr {$bad ? {FAILED} : {PASSED}}]"
qexit [expr {$bad ? "-error" : "-success"}]
