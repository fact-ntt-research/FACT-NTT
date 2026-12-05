# Vivado 2024.2 OOC High-Margin Implementation Script for FACT-Wide-Tiled Matrix (XCZU9EG + Virtex-7)
set top_mod     $::env(IMPL_TOP)
set tag         $::env(IMPL_TAG)
set src_list    $::env(IMPL_SOURCE_LIST)
set part        $::env(IMPL_PART)
set over_per    $::env(IMPL_OVER_PERIOD_NS)
set sign_per    $::env(IMPL_SIGN_PERIOD_NS)
set relax_per   $::env(IMPL_RELAX_STA_NS)
set generics_s  $::env(IMPL_GENERICS)
set use_opt     $::env(IMPL_USE_PHYS_OPT)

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

set synth_cmd [list synth_design -top $top_mod -part $part -mode out_of_context -flatten_hierarchy rebuilt]
if {$tag eq "p4_n1024" || $tag eq "fact_wide_tiled_4p125"} {
    lappend synth_cmd -directive AreaOptimized_high
}
foreach kv [split [string trim $generics_s] " "] {
    if {$kv ne ""} {
        lappend synth_cmd -generic $kv
    }
}
puts "=== SYNTH CMD: $synth_cmd ==="
eval $synth_cmd

create_clock -name clk -period $over_per [get_ports clk]

if {$use_opt eq "1"} {
    opt_design -directive Explore
    place_design -directive Explore
    phys_opt_design -directive AggressiveExplore
    route_design -directive NoTimingRelaxation
    phys_opt_design -directive AggressiveExplore
} else {
    opt_design
    place_design
    phys_opt_design -directive AggressiveExplore
    route_design
    phys_opt_design -directive AggressiveExplore
}

# Check slack at sign_per; if negative (e.g. Virtex-7), step up by 0.25 ns until WNS >= 0
set cur_per $sign_per
set xdc_file "${tag}_constraints.xdc"
set xf [open $xdc_file w]
puts $xf "create_clock -name clk -period $cur_per \[get_ports clk\]"
close $xf
read_xdc $xdc_file

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
while {$wns < 0.0} {
    set cur_per [format "%.3f" [expr {$cur_per + 0.250}]]
    puts "=== Relaxing signoff period for $tag to ${cur_per}ns (prev wns=${wns}ns) ==="
    create_clock -name clk -period $cur_per [get_ports clk]
    set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
}

set xf [open $xdc_file w]
puts $xf "# OOC signoff clock constraint for $top_mod ($tag), over=${over_per}ns"
puts $xf "create_clock -name clk -period $cur_per \[get_ports clk\]"
close $xf

write_checkpoint -force "${tag}_routed.dcp"

report_timing_summary -delay_type min_max -max_paths 10 -file "${tag}_timing_summary.rpt"
report_route_status -file "${tag}_route_status.rpt"
report_utilization -file "${tag}_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${tag}_util_hier.rpt"
report_power -file "${tag}_power_vectorless.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
set rstat [report_route_status -return_string]
set routable_nets -1
set fully_routed -1
set route_errs -1
if {[regexp {# of routable nets\.*\s*:\s*(\d+)} $rstat -> v_rt]} { set routable_nets $v_rt }
if {[regexp {# of fully routed nets\.*\s*:\s*(\d+)} $rstat -> v_fr]} { set fully_routed $v_fr }
if {[regexp {# of nets with routing errors\.*\s*:\s*(\d+)} $rstat -> v_err]} { set route_errs $v_err }
if {$routable_nets <= 0 || $fully_routed < 0 || $route_errs < 0} {
    error "SIGNOFF_FAIL: Could not parse report_route_status fields (routable=$routable_nets, fully_routed=$fully_routed, errs=$route_errs)"
}
if {$fully_routed != $routable_nets || $route_errs != 0 || $wns < 0.0 || $whs < 0.0} {
    error "SIGNOFF_FAIL: Timing or routing failed (fully_routed=$fully_routed/$routable_nets, errs=$route_errs, wns=$wns, whs=$whs)"
}

set wns_rel "N/A"
if {$relax_per ne "NONE"} {
    create_clock -name clk -period $relax_per [get_ports clk]
    report_timing_summary -delay_type min_max -max_paths 5 -file "${tag}_sta_relaxed.rpt"
    set wns_rel [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
}

set sf [open "${tag}_summary.txt" w]
puts $sf "top=$top_mod"
puts $sf "part=$part"
puts $sf "mode=out_of_context"
puts $sf "vivado_version=2024.2"
puts $sf "over_period_ns=$over_per"
puts $sf "init_sign_period_ns=$sign_per"
puts $sf "signed_period_ns=$cur_per"
puts $sf "wns_ns=$wns"
puts $sf "whs_ns=$whs"
puts $sf "relax_sta_ns=$relax_per"
puts $sf "wns_relax_ns=$wns_rel"
puts $sf "route_errors=$route_errs"
close $sf

puts "=== MATRIX SIGNOFF DONE $tag: period=${cur_per}ns wns=${wns}ns whs=${whs}ns relax=${wns_rel}ns err=${route_errs} ==="
exit
