# Non-OOC device-level physical timing signoff for fact_serial_82pin (82-pin wrapper around Wide-Tiled INT4 N=1024)
# Proven over-constrain (3.850 ns) -> exact signoff (4.125 ns / 242.424 MHz) + 5.000 ns (200 MHz) STA.

set top_mod     $::env(IMPL_TOP)
set tag         $::env(IMPL_TAG)
set src_list    $::env(IMPL_SOURCE_LIST)
set over_per    $::env(IMPL_OVER_PERIOD_NS)
set sign_per    $::env(IMPL_PERIOD_NS)
set part        "xczu9eg-ffvb1156-2-e"

set fp [open $src_list r]
set srcs [split [string trim [read $fp]] "\n"]
close $fp

foreach f $srcs {
    set f [string trim $f]
    if {$f eq ""} { continue }
    if {[string match "*.sv" $f]} {
        read_verilog -sv $f
    } else {
        read_verilog $f
    }
}

synth_design -top $top_mod -part $part -flatten_hierarchy rebuilt -directive AreaOptimized_high

# Stage 1: Over-constrain during opt/place/phys_opt/route
create_clock -name clk -period $over_per [get_ports clk]

opt_design -directive Explore
place_design -directive Explore
phys_opt_design -directive AggressiveExplore
route_design -directive NoTimingRelaxation
phys_opt_design -directive AggressiveExplore

# Stage 2: Restore exact signoff constraint (4.125 ns / 242.424 MHz)
set xdc_file "${tag}_constraints.xdc"
set xf [open $xdc_file w]
puts $xf "# Non-OOC device-level signoff clock constraint for $top_mod ($tag)"
puts $xf "create_clock -name clk -period $sign_per \[get_ports clk\]"
close $xf
read_xdc $xdc_file

write_checkpoint -force "${tag}_routed.dcp"

report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -routable_nets -file "${tag}_timing_summary.rpt"
report_timing -delay_type max -max_paths 10 -sort_by slack -input_pins -routable_nets -path_type full_clock_expanded -file "${tag}_timing_top10_setup.rpt"
check_timing -verbose -file "${tag}_check_timing.rpt"
report_route_status -file "${tag}_route_status.rpt"
report_drc -file "${tag}_drc.rpt"
report_io -file "${tag}_io.rpt"
report_utilization -file "${tag}_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${tag}_util_hier.rpt"
report_power -file "${tag}_power_vectorless.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
set rstat [report_route_status -return_string]
set route_errs 0
if {[regexp {Route Errors\s*:\s*(\d+)} $rstat -> re_val]} {
    set route_errs $re_val
}

create_clock -name clk -period 5.000 [get_ports clk]
report_timing_summary -delay_type min_max -max_paths 5 -file "${tag}_sta_5p000.rpt"
set wns_200 [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]

set sf [open "${tag}_summary.txt" w]
puts $sf "top=$top_mod"
puts $sf "part=$part"
puts $sf "mode=non-OOC"
puts $sf "vivado_version=2024.2"
puts $sf "over_period_ns=$over_per"
puts $sf "target_period_ns=$sign_per"
puts $sf "wns_ns=$wns"
puts $sf "whs_ns=$whs"
puts $sf "wns_200mhz_ns=$wns_200"
puts $sf "route_errors=$route_errs"
close $sf

puts "=== WIDE_TILED_SERIAL DONE: period=${sign_per}ns wns=${wns}ns whs=${whs}ns wns_200=${wns_200}ns route_errors=${route_errs} ==="
exit
