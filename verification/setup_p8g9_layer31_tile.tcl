# P8-G9 single Tile. Source this file in a separate Vivado 2023.2 session.
namespace eval ::p8g9_layer31_tile {}

proc ::p8g9_layer31_tile::setup {repo} {
    set name p8g9_layer31_tile
    set sim sim_p8g9_layer31_tile
    set design_top fpga_system_top_p8g9_layer31_shape_tile
    set bench tb_p8g9_layer31_tile_perf
    set project_dir [file normalize [file join $repo verification_results $name.sim]]
    set xpr [file join $project_dir $name.xpr]
    variable run_dir
    set run_dir [file join $project_dir $name.sim $sim behav xsim]
    set vectors [file normalize [file join $repo reference p7f_layer3_1]]

    set rtl {}
    foreach module {
        pkg_accelerator sync_fmap_bram sync_weight_bram
        conv_activation_bram_shared_p5 conv_weight_bram_reader_p5_shared
        k_tile_controller_p2 mac_unit systolic_array_p2 output_bram
        requant_branch_p8b fpga_system_top_p8f_layer3_1_position_tile
        fpga_system_top_p8f_layer3_1_reuse4_tile
        fpga_system_top_p8g9_layer31_shape_tile
    } {
        lappend rtl [file join $repo rtl $module.sv]
    }
    # The P8-F TB defines both shared packages. Its legacy design dependencies
    # are parsed above, but the four active DUTs are instances of the G9 top.
    set benches [list [file join $repo tb tb_fpga_system_top_p8f_layer3_1_tile_perf.sv] \
                      [file join $repo tb p8g9_layer31_tile_case.sv] \
                      [file join $repo tb $bench.sv]]
    set inputs [concat $rtl $benches [list [file join $vectors manifest.json]]]
    foreach fixture {input weights biases multipliers prefix acc output tail} {
        lappend inputs [file join $vectors $fixture.mem]
    }
    foreach path $inputs {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty P8-G9 input: $path"
        }
    }

    set project [current_project -quiet]
    if {$project eq ""} {
        if {[file exists $xpr]} {
            open_project $xpr
        } else {
            create_project $name $project_dir -part xc7a100tcsg324-1
        }
    } else {
        set active [file join [get_property DIRECTORY $project] [get_property NAME $project].xpr]
        if {![string equal -nocase [file normalize $active] [file normalize $xpr]]} {
            error "Use a separate Vivado session for P8-G9. Current project: $active"
        }
        catch {close_sim -quiet}
    }

    # Keep the previous P8-G9 evidence if this entry point is used again.
    set previous {}
    foreach file {p8g9_tile_perf.csv p8g9_segments.csv p8g9_groups.csv p8g9_readback.csv p8g9_guard.log p8g9_wave.vcd simulate.log compile.log elaborate.log} {
        set path [file join $run_dir $file]
        if {[file isfile $path] && [file size $path] > 0} {lappend previous $path}
    }
    if {[llength $previous]} {
        set stamp [clock format [clock seconds] -format %Y%m%d_%H%M%S]
        set archive [file join $repo reports p8g9_layer31_tile $stamp]
        if {[file exists $archive]} {error "P8-G9 archive already exists: $archive"}
        file mkdir $archive
        foreach path $previous {file rename $path $archive}
        puts "Previous results: $archive"
    }

    set design [get_filesets sources_1]
    foreach path $rtl {
        if {![llength [get_files -quiet -of_objects $design $path]]} {
            add_files -norecurse -fileset $design $path
        }
    }
    set_property top $design_top $design
    if {![llength [get_filesets -quiet $sim]]} {create_fileset -simset $sim}
    set fs [get_filesets $sim]
    set_property SOURCE_SET sources_1 $fs
    current_fileset -simset $fs
    foreach path $benches {
        if {![llength [get_files -quiet -of_objects $fs $path]]} {
            add_files -norecurse -fileset $fs $path
        }
    }
    set options [format {-testplusarg "P7F_LAYER31_DATA_DIR=%s"} $vectors]
    set_property -dict [list top $bench xsim.simulate.runtime 0ns \
                            xsim.simulate.xsim.more_options $options] $fs
    update_compile_order -fileset sources_1
    update_compile_order -fileset $sim

    puts "P8-G9 project: $xpr"
    puts "P8-G9 design top: [get_property top $design]"
    puts "P8-G9 simulation: $sim ([get_property top $fs])"
    puts "P8-G9 vectors: $vectors"
    puts "Results: $run_dir"
    puts "P8-G9 CSV: p8g9_tile_perf.csv p8g9_segments.csv p8g9_groups.csv p8g9_readback.csv"
    puts "P8-G9 evidence: p8g9_guard.log p8g9_wave.vcd"
    return $sim
}

# Call after launch_simulation and before run all. Limit the VCD to the
# control and datapath needed to align the four cases at the final g0 write.
proc ::p8g9_layer31_tile::trace {} {
    variable run_dir
    set top /tb_p8g9_layer31_tile_perf
    set signals [list $top/clk $top/launch $top/completed]
    foreach instance {baseline skip_load joint full_skip} {
        set path $top/$instance/dut
        foreach name {
            start done busy state mask_q group_id slot_idx chunk_idx m_idx
            group_empty omit_group omit_segment_q bypass_q first_pick next_pick
            load_req load_act_req load_weight_req load_done fmap_wr_en weight_wr_en
            pair_req_en feed_valid array_enable sum_wr_en raw_valid post_valid
            selected_sum post_input post_write u_output/wr_addr u_output/wr_en written_q
            out_rd_en out_rd_addr out_rd_lane_sel rd_accept u_output/rd_en
            out_rd_valid out_rd_lane_valid out_rd_data
        } {
            lappend signals $path/$name
        }
    }
    foreach name {act_pair_mem wgt_pair_mem act_pair_packed wgt_pair_packed} {
        lappend signals $top/skip_load/dut/$name
    }
    lappend signals $top/full_skip/guarding
    set objects {}
    foreach signal $signals {
        set found [get_objects $signal]
        if {[llength $found] != 1} {error "P8-G9 missing wave signal: $signal"}
        lappend objects [lindex $found 0]
    }
    set vcd [file join $run_dir p8g9_wave.vcd]
    open_vcd $vcd
    log_vcd $objects
    puts "P8-G9 waveform: $vcd ([llength $objects] signals)"
}

::p8g9_layer31_tile::setup [file dirname [file dirname [file normalize [info script]]]]
