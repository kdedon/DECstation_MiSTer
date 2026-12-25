# At every corner, the machine's worst two-clock paths and the core clock's
# one-clock paths under 0.5 ns; the worst pixel clock paths, into the
# scaler (at its own rate) and elsewhere; with their logic levels.
#   quartus_sta -t scripts/worst_paths.tcl
project_open DECstation5k
create_timing_netlist
read_sdc
set clk [get_clocks {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}]
set T [get_clock_info -period $clk]

# the machine's registers, as the constraints have them
set f [open DECstation5k.sdc]
foreach l [split [read $f] "\n"] { if {[regexp {^set ce_} $l]} { eval $l } }
close $f

# a path's clocks, launch to latch
proc clocks {p} {
	global T
	return [expr {round(([get_path_info $p -latch_time] - [get_path_info $p -launch_time]) / $T)}]
}

proc show {p} {
	set from [get_node_info -name [get_path_info $p -from]]
	set to [get_node_info -name [get_path_info $p -to]]
	foreach v {from to} { regsub {^.*kmin_core:u_core\|} [set $v] {} $v }
	puts [format "worst_paths:   %7.3f %3d levels  %s -> %s" \
		[get_path_info $p -slack] [get_path_info $p -num_logic_levels] $from $to]
}

foreach_in_collection oc [get_available_operating_conditions] {
	set_operating_conditions $oc
	update_timing_netlist
	set corner [get_operating_conditions_info $oc -display_name]

	puts "worst_paths: two clocks, $corner"
	set n 0
	foreach_in_collection p [get_timing_paths -setup -npaths 1000 -nworst 1 -from $ce_src -to $ce_dst] {
		if {[clocks $p] != 2} { continue }
		show $p
		if {[incr n] == 25} { break }
	}
	if {$n == 0} { puts "worst_paths:   none found" }

	puts "worst_paths: one clock under 0.5 ns, $corner"
	set n 0
	array unset seen
	foreach_in_collection p [get_timing_paths -setup -npaths 5000 -nworst 5 -less_than_slack 0.5 -from_clock $clk -to_clock $clk] {
		set to [get_path_info $p -to]
		if {[clocks $p] != 1 || [info exists seen($to)]} { continue }
		set seen($to) 1
		if {[incr n] <= 100} { show $p }
	}
	puts "worst_paths:   $n endpoints"

	foreach {nm ck} {{pixel clock into the scaler} pix_scaler {pixel clock, scaler} pix_scaler {pixel clock, direct video} pix_direct} {
		puts "worst_paths: $nm, $corner"
		set to [expr {[string match *into* $nm] ? [list -to [get_keepers {*ascal:ascal|*}]] : {}}]
		set n 0
		foreach_in_collection p [get_timing_paths -setup -npaths 25 -nworst 1 -from_clock $ck -to_clock $ck {*}$to] {
			show $p
			incr n
		}
		if {$n == 0} { puts "worst_paths:   none found" }
	}
}
project_close
