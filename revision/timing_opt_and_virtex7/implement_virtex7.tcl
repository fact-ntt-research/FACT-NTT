proc required_env {name} {
  if {![info exists ::env($name)] || $::env($name) eq ""} { error "Missing env $name" }
  return $::env($name)
}

set top_mod     [required_env IMPL_TOP]
set tag         [required_env IMPL_TAG]
set source_list [required_env IMPL_SOURCE_LIST]
set init_period [required_env IMPL_INIT_PERIOD]
set part        [required_env IMPL_PART]
set generics    [expr {[info exists ::env(IMPL_GENERICS)] ? $::env(IMPL_GENERICS) : ""}]

create_project -in_memory -part $part
set_param general.maxThreads 8

set fp [open $source_list r]
while {[gets $fp sfile] >= 0} {
  set sfile [string trim $sfile]
  if {$sfile ne ""} { read_verilog -sv $sfile }
}
close $fp

set synth_cmd [list synth_design -top $top_mod -part $part -flatten_hierarchy rebuilt -directive AreaOptimized_high]
foreach g $generics {
  lappend synth_cmd -generic $g
}
eval $synth_cmd

create_clock -period $init_period -name clk [get_ports clk]
opt_design
place_design -directive Explore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore

set route_errors [llength [get_nets -hierarchical -filter {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL || ROUTE_STATUS == CONFLICTS}]]
if {$route_errors != 0} {
  report_route_status -file "${tag}_route_status_err.rpt"
  error "Route errors detected: $route_errors"
}

report_timing_summary -delay_type min_max -max_paths 25 -file "${tag}_timing_initial_${init_period}ns.rpt"

# Step period cleanly on 28nm Virtex-7 to find minimum signed-off clock period
set signed_period $init_period
foreach cand {5.000 5.250 5.500 5.750 6.000 6.250 6.500 6.750 7.000 7.500 8.000 8.500 9.000 10.000} {
  if {$cand < $init_period} { continue }
  reset_timing
  create_clock -period $cand -name clk [get_ports clk]
  update_timing
  set sp [get_timing_paths -delay_type max -max_paths 1]
  set hp [get_timing_paths -delay_type min -max_paths 1]
  set wns [expr {[llength $sp] ? [get_property SLACK [lindex $sp 0]] : -999.0}]
  set whs [expr {[llength $hp] ? [get_property SLACK [lindex $hp 0]] : -999.0}]
  puts "V7_TIMING_PROBE tag=$tag period_ns=$cand wns_ns=$wns whs_ns=$whs"
  if {$wns >= 0.0 && $whs >= 0.0} {
    set signed_period $cand
    break
  }
}

reset_timing
create_clock -period $signed_period -name clk [get_ports clk]
update_timing
set sp [get_timing_paths -delay_type max -max_paths 1]
set hp [get_timing_paths -delay_type min -max_paths 1]
set final_wns [get_property SLACK [lindex $sp 0]]
set final_whs [get_property SLACK [lindex $hp 0]]

report_route_status -file "${tag}_route_status.rpt"
report_timing_summary -delay_type min_max -max_paths 25 -file "${tag}_timing_signed.rpt"
report_utilization -file "${tag}_util.rpt"
report_utilization -hierarchical -hierarchical_depth 4 -file "${tag}_util_hier.rpt"
report_drc -file "${tag}_drc.rpt"
report_power -file "${tag}_power_vectorless.rpt"
write_checkpoint -force "${tag}_routed.dcp"

set sfp [open "${tag}_summary.txt" w]
puts $sfp "top=$top_mod"
puts $sfp "part=$part"
puts $sfp "mode=non-OOC"
puts $sfp "vivado_version=[version -short]"
puts $sfp "init_period_ns=$init_period"
puts $sfp "signed_period_ns=$signed_period"
puts $sfp "route_errors=$route_errors"
puts $sfp "wns_ns=$final_wns"
puts $sfp "whs_ns=$final_whs"
close $sfp

if {$final_wns < 0.0 || $final_whs < 0.0} {
  error "Virtex-7 failed to close timing up to 10.000 ns: WNS=$final_wns WHS=$final_whs"
}
puts "V7_IMPL_DONE tag=$tag signed_period_ns=$signed_period wns=$final_wns whs=$final_whs"
exit
