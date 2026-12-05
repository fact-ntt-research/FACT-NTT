proc required_env {name} {
  if {![info exists ::env($name)] || $::env($name) eq ""} { error "Missing env $name" }
  return $::env($name)
}

set top_mod       [required_env IMPL_TOP]
set tag           [required_env IMPL_TAG]
set source_list   [required_env IMPL_SOURCE_LIST]
set over_period   [required_env IMPL_OVER_PERIOD]
set sign_period   [required_env IMPL_SIGN_PERIOD]
set route_dir     [required_env IMPL_ROUTE_DIR]
set generics      [expr {[info exists ::env(IMPL_GENERICS)] ? $::env(IMPL_GENERICS) : ""}]
set extra_periods [expr {[info exists ::env(IMPL_EXTRA_PERIODS)] ? $::env(IMPL_EXTRA_PERIODS) : ""}]
set part          "xczu9eg-ffvb1156-2-e"

create_project -in_memory -part $part
set_param general.maxThreads 8

set fp [open $source_list r]
while {[gets $fp sfile] >= 0} {
  set sfile [string trim $sfile]
  if {$sfile ne ""} { read_verilog -sv $sfile }
}
close $fp

# Same synthesis directive as archived Table I baseline
set synth_cmd [list synth_design -top $top_mod -part $part -flatten_hierarchy rebuilt -directive AreaOptimized_high]
foreach g $generics {
  lappend synth_cmd -generic $g
}
eval $synth_cmd

# Experimental temporary over-constraint during P&R + fanout/timing physical optimization
create_clock -period $over_period -name clk [get_ports clk]
opt_design -directive Explore
place_design -directive ExtraTimingOpt
phys_opt_design -directive AggressiveFanoutOpt
phys_opt_design -directive AggressiveExplore
route_design -directive $route_dir
phys_opt_design -directive AggressiveExplore

set route_errors [llength [get_nets -hierarchical -filter {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL || ROUTE_STATUS == CONFLICTS}]]
report_route_status -file "${tag}_route_status.rpt"

# Restore exact target signoff clock constraint
reset_timing
create_clock -period $sign_period -name clk [get_ports clk]
update_timing
set sp [get_timing_paths -delay_type max -max_paths 1]
set hp [get_timing_paths -delay_type min -max_paths 1]
set final_wns [expr {[llength $sp] ? [get_property SLACK [lindex $sp 0]] : -999.0}]
set final_whs [expr {[llength $hp] ? [get_property SLACK [lindex $hp 0]] : -999.0}]

report_timing_summary -delay_type min_max -max_paths 25 -file "${tag}_timing_signed.rpt"
report_utilization -file "${tag}_util.rpt"
report_utilization -hierarchical -hierarchical_depth 4 -file "${tag}_util_hier.rpt"
report_power -file "${tag}_power_vectorless.rpt"
write_checkpoint -force "${tag}_routed.dcp"

# Emit relaxed-clock STA reports on the exact same routed netlist
foreach ep $extra_periods {
  reset_timing
  create_clock -period $ep -name clk [get_ports clk]
  update_timing
  set ep_tag [string map {. _} $ep]
  report_timing_summary -delay_type min_max -max_paths 10 -file "${tag}_timing_at_${ep_tag}ns.rpt"
}

set sfp [open "${tag}_summary.txt" w]
puts $sfp "top=$top_mod"
puts $sfp "part=$part"
puts $sfp "vivado_version=[version -short]"
puts $sfp "over_period_ns=$over_period"
puts $sfp "signed_period_ns=$sign_period"
puts $sfp "route_directive=$route_dir"
puts $sfp "route_errors=$route_errors"
puts $sfp "wns_ns=$final_wns"
puts $sfp "whs_ns=$final_whs"
close $sfp

puts "TIMING_OPT_DONE tag=$tag sign_period=$sign_period wns=$final_wns whs=$final_whs route_errors=$route_errors"
exit
