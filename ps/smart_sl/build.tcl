# Smart ZYNQ SL v1.2. The ARM images run from OCM.
set root [file normalize [lindex $argv 0]]
set build [pwd]
set stage [lindex $argv 1]
if {$stage eq ""} {set stage p9b}
if {$stage ni {p9b p9c p9d}} {error "Unknown stage $stage"}
set use_ddr [expr {$stage ne "p9b"}]
set full_layer [expr {$stage eq "p9d"}]
set part xc7z020clg484-1
create_project $stage [file join $build vivado] -part $part
set_property target_language Verilog [current_project]
set sv {pkg_accelerator sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5
        conv_weight_bram_reader_p5_shared mac_unit systolic_array_p2 k_tile_controller_p2
        output_bram requant_branch_p8b fpga_system_top_p8c_layer4_0_block_tile p9a_tile_regs}
foreach name $sv {
    add_files -norecurse [file join $root rtl $name.sv]
}
foreach name {p9b_fixture_loader p9b_axi_tile} {
    add_files -norecurse [file join $root ps smart_sl $name.sv]
}
add_files -norecurse [file join $root ps smart_sl p9b_axi_bridge.v]
if {$use_ddr} {
    add_files -norecurse [file join $root ps smart_sl p9c input_buffer.sv]
} else {
    foreach file {p9b_activation.mem p9b_weights.mem p9b_skip.mem} {
        add_files -norecurse [file join $build $file]
    }
}
create_bd_design system
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7
set_property -dict [list CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ {33.333333} \
    CONFIG.PCW_UIPARAM_DDR_ENABLE {0} CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_EN_CLK0_PORT {1} CONFIG.PCW_EN_RST0_PORT {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {50}] [get_bd_cells ps7]
make_bd_intf_pins_external [get_bd_intf_pins ps7/FIXED_IO]
if {$use_ddr} {
    source [file join $root ps smart_sl p9c ddr.tcl]
    make_bd_intf_pins_external [get_bd_intf_pins ps7/DDR]
} elseif {[llength [get_bd_intf_pins -quiet ps7/DDR]]} {
    error "P9B expects DDR to be disabled."
}
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] [get_bd_cells axi]
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 reset
foreach {name value} {high 1 low 0} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 $name
    set_property CONFIG.CONST_VAL $value [get_bd_cells $name]
}
create_bd_cell -type module -reference p9b_axi_bridge tile
if {$use_ddr} {set_property CONFIG.DDR_INPUT 1 [get_bd_cells tile]}
if {$full_layer} {set_property CONFIG.FULL_LAYER 1 [get_bd_cells tile]}
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi/M00_AXI] [get_bd_intf_pins tile/S_AXI]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins ps7/M_AXI_GP0_ACLK] \
    [get_bd_pins axi/ACLK] [get_bd_pins axi/S00_ACLK] [get_bd_pins axi/M00_ACLK] \
    [get_bd_pins reset/slowest_sync_clk] [get_bd_pins tile/aclk]
create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic:2.0 invert
set_property -dict [list CONFIG.C_OPERATION {not} CONFIG.C_SIZE {1}] [get_bd_cells invert]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins invert/Op1]
connect_bd_net [get_bd_pins invert/Res] [get_bd_pins reset/ext_reset_in]
connect_bd_net [get_bd_pins high/dout] [get_bd_pins reset/dcm_locked]
# aux_reset_in is active low. Keep it deasserted alongside dcm_locked.
connect_bd_net [get_bd_pins high/dout] [get_bd_pins reset/aux_reset_in]
connect_bd_net [get_bd_pins low/dout] [get_bd_pins reset/mb_debug_sys_rst]
connect_bd_net [get_bd_pins reset/interconnect_aresetn] [get_bd_pins axi/ARESETN]
connect_bd_net [get_bd_pins reset/peripheral_aresetn] [get_bd_pins axi/S00_ARESETN] \
    [get_bd_pins axi/M00_ARESETN] [get_bd_pins tile/aresetn]
if {[get_property CONFIG.C_EXT_RESET_HIGH [get_bd_cells reset]] != 1} {error "Expected active-high reset input"}

set seg [get_bd_addr_segs -of_objects [get_bd_intf_pins tile/S_AXI]]
if {[llength $seg] != 1} {error "Missing register address segment: $seg"}
assign_bd_address -offset 0x43C00000 -range 64K -target_address_space [get_bd_addr_spaces ps7/Data] $seg
validate_bd_design
if {[get_property CONFIG.C_AUX_RESET_HIGH [get_bd_cells reset]] != 0} {error "Expected active-low auxiliary reset"}
save_bd_design
set bd [get_files system.bd]
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]
set_property top system_wrapper [current_fileset]
update_compile_order -fileset sources_1
if {$use_ddr} {
    foreach {key expected} {PCW_UIPARAM_DDR_BUS_WIDTH {16 Bit} PCW_UIPARAM_DDR_ROW_ADDR_COUNT 15
                            PCW_UIPARAM_DDR_COL_ADDR_COUNT 10 PCW_UIPARAM_DDR_BANK_ADDR_COUNT 3} {
        if {[get_property CONFIG.$key [get_bd_cells ps7]] ne $expected} {error "Unexpected $key"}
    }
    if {[get_property CONFIG.DDR_INPUT [get_bd_cells tile]] != 1} {error "DDR input disabled"}
    if {[get_property CONFIG.FULL_LAYER [get_bd_cells tile]] != $full_layer} {error "Wrong layer mode"}
}
puts "$stage: PS7 OCM, FCLK0=[get_property CONFIG.PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ [get_bd_cells ps7]] MHz"
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Implementation failed"}
open_run impl_1
report_utilization -file [file join $build utilization.rpt]
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $build timing.rpt]
report_route_status -file [file join $build routing.rpt]
if {![report_route_status -boolean_check ROUTED_FULLY] || [report_route_status -boolean_check ERRORS_IN_ROUTES]} {
    error "Routing failed"
}
foreach type {max min} {
    set path [get_timing_paths -delay_type $type -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} {error "Timing failed for $type"}
}
file copy -force [file join [get_property DIRECTORY [get_runs impl_1]] system_wrapper.bit] [file join $build $stage.bit]
write_hw_platform -fixed -include_bit -force -file [file join $build $stage.xsa]
file copy -force [file join $build vivado $stage.gen sources_1 bd system ip system_ps7_0 ps7_init.tcl] \
    [file join $build ps7_init.tcl]
puts "$stage implementation complete"
