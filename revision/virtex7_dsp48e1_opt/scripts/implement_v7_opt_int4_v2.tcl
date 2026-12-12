# Isolated Virtex-7 (XC7VX690T-2) Optimized RTL Build v2: INT4 N=1024
# Includes: AREG/BREG=1 + PREG=1 single-DSP48E1 modmul + FORWARD_OUTPUT_PIPELINE + PRODUCT32_INPUT_PIPELINE + FACT_LOCAL_PREDECODE + 3-stage readout!
# Targets 225.0 MHz (4.444 ns) to avoid massive TNS over-constraint thrashing, then sweeps 250 -> 170 MHz cleanly!

set work_root "./"
set out_dir   "$work_root/impl_int4_v2"
file mkdir $out_dir

cd "$work_root/rom_bundle"

set part "xc7vx690tffg1761-2"
set flist_path "$work_root/rtl/sources_wide_tiled_matrix.f"
set fp [open $flist_path r]
set sv_files {}
while {[gets $fp line] >= 0} {
  set s [string trim $line]
  if {$s ne ""} { lappend sv_files "$work_root/$s" }
}
close $fp

puts "INFO: Reading [llength $sv_files] SystemVerilog files for Virtex-7 optimized INT4 v2..."
foreach f $sv_files {
  read_verilog -sv $f
}

# Target 225.0 MHz (4.444 ns) out-of-context IP mode
set xdc_file "$out_dir/v7_opt_int4_v2.xdc"
set xfp [open $xdc_file w]
puts $xfp "create_clock -name clk -period 4.444 \[get_ports clk\]"
close $xfp
read_xdc -mode out_of_context $xdc_file

set_param general.maxThreads 4

synth_design -top fact_wide_tiled_matrix -part $part -mode out_of_context \
  -generic PRECISION=4 -generic R=512 -generic LANES=16 \
  -fanout_limit 24 -retiming -directive PerformanceOptimized

write_checkpoint -force "$out_dir/v7_opt_int4_v2_synth.dcp"
report_utilization -file "$out_dir/util_synth.rpt"

# Compact congestion-free container (14 ClockRegions X0Y1:X1Y7)
create_pblock pblock_v7_opt4
resize_pblock pblock_v7_opt4 -add {CLOCKREGION_X0Y1:CLOCKREGION_X1Y7}
add_cells_to_pblock pblock_v7_opt4 -top

opt_design -directive ExploreWithRemap
place_design -directive Explore
report_timing_summary -file "$out_dir/timing_post_place.rpt"

phys_opt_design -directive AggressiveFanoutOpt
phys_opt_design -directive AggressiveExplore
phys_opt_design -directive AlternateReplication
phys_opt_design -directive ExploreWithHoldFix
report_timing_summary -file "$out_dir/timing_post_physopt.rpt"

route_design -directive AggressiveExplore
report_timing_summary -file "$out_dir/timing_post_route_raw.rpt"

set_param general.maxThreads 1
catch {phys_opt_design -directive AggressiveExplore} pr_err
puts "INFO: post-route phys_opt: $pr_err"
catch {route_design -tns_cleanup} tns_err
puts "INFO: tns_cleanup: $tns_err"

write_checkpoint -force "$out_dir/v7_opt_int4_v2_routed.dcp"
report_route_status -file "$out_dir/route_status.rpt"
report_utilization -file "$out_dir/utilization.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "$out_dir/utilization_hier.rpt"

set rstat [report_route_status -return_string]
set route_errs 0
if {[regexp {Errors\s*:\s*(\d+)} $rstat -> e]} { set route_errs $e }

set wns_raw [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs_raw [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
set t_min [expr {4.444 - $wns_raw}]
set f_max [expr {1000.0 / $t_min}]
puts [format "V7_OPT_INT4_V2_RAW: WNS=%+.3f ns, WHS=%+.3f ns, T_min=%.3f ns, F_max=%.2f MHz, route_errs=%d" $wns_raw $whs_raw $t_min $f_max $route_errs]
report_timing -max_paths 5 -path_type full -file "$out_dir/top5_paths_raw.rpt"

# Sweep clean round frequencies from 250 MHz down to 160 MHz (require WNS >= +0.050 ns, WHS >= 0, 0 route errors)
set best_mhz 0.0
set best_per 0.0
set best_wns -999.0
set best_whs -999.0
foreach pair {{250.0 4.000} {242.4 4.125} {240.0 4.166} {235.0 4.255} {230.0 4.347} {225.0 4.444} {220.0 4.545} {215.0 4.651} {210.0 4.761} {205.0 4.878} {200.0 5.000} {195.0 5.128} {190.0 5.263} {185.0 5.405} {180.0 5.555} {175.0 5.714} {170.0 5.882} {160.0 6.250}} {
  set mhz [lindex $pair 0]
  set per [lindex $pair 1]
  create_clock -name clk -period $per [get_ports clk]
  set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
  set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
  puts [format "SWEEP_INT4_V2: %.1f MHz (%.3f ns) -> WNS=%+.3f ns, WHS=%+.3f ns" $mhz $per $wns $whs]
  if {$best_mhz == 0.0 && $wns >= 0.050 && $whs >= 0.0 && $route_errs == 0} {
    set best_mhz $mhz
    set best_per $per
    set best_wns $wns
    set best_whs $whs
    report_timing_summary -max_paths 10 -file "$out_dir/timing_best_signoff.rpt"
    report_power -file "$out_dir/power_best_signoff.rpt"
    write_checkpoint -force "$out_dir/v7_opt_int4_v2_best_signoff.dcp"
  }
}

set fp [open "$work_root/v7_opt_int4_v2_summary.json" "w"]
puts $fp "{"
puts $fp [format "  \"t_min_ns\": %.4f," $t_min]
puts $fp [format "  \"f_max_mhz\": %.2f," $f_max]
puts $fp [format "  \"route_errors\": %d," $route_errs]
puts $fp [format "  \"best_clean_mhz\": %.1f," $best_mhz]
puts $fp [format "  \"best_clean_period_ns\": %.3f," $best_per]
puts $fp [format "  \"best_clean_wns_ns\": %.4f," $best_wns]
puts $fp [format "  \"best_clean_whs_ns\": %.4f" $best_whs]
puts $fp "}"
close $fp
puts "DONE_V7_OPT_INT4_V2: best_clean_mhz=$best_mhz (WNS=$best_wns, WHS=$best_whs, T_min=$t_min)"
exit
