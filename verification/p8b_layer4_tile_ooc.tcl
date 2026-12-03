# Run in a fresh Vivado non-project session.
set repo [file dirname [file dirname [file normalize [info script]]]]
set top fpga_system_top_p7g_layer4_0_tile
set part xc7a100tcsg324-1
set rtl_dir [file join $repo rtl]
set xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]

set rtl_files {
    pkg_accelerator.sv
    mac_unit.sv
    systolic_array_p2.sv
    k_tile_controller_p2.sv
    sync_fmap_bram.sv
    sync_weight_bram.sv
    conv_activation_bram_shared_p5.sv
    conv_weight_bram_reader_p5_shared.sv
    output_bram.sv
    requant_branch_p7b.sv
    requant_branch_p8b.sv
    fpga_system_top_p7g_layer4_0_tile.sv
}
foreach name $rtl_files {
    read_verilog -sv [file join $rtl_dir $name]
}
read_xdc $xdc

set stamp [clock format [clock seconds] -format {%Y%m%d_%H%M%S}]
set out [file join $repo reports P8B_layer4_ooc_${stamp}_[pid]]
file mkdir $out
puts "P8-B reports: $out"

synth_design -mode out_of_context -top $top -part $part -generic {PIPELINED_POST=1}
set clk [get_clocks -quiet sys_clk]
if {[llength $clk] != 1 || abs([get_property PERIOD $clk] - 10.0) > 0.001} {
    error "P8-B expected one 10 ns sys_clk. Check the loaded XDC."
}
report_clocks -file [file join $out clocks.rpt]
report_utilization -file [file join $out synth_utilization.rpt]
write_checkpoint [file join $out synthesized.dcp]

opt_design
place_design
route_design
report_route_status -file [file join $out route_status.rpt]
report_utilization -file [file join $out routed_utilization.rpt]
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $out routed_timing.rpt]
report_timing -delay_type max -max_paths 10 -file [file join $out setup_paths.rpt]
write_checkpoint [file join $out routed.dcp]
puts "P8-B reports ready: $out"
