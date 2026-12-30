# P8-G10 six points, four G9 variants each. Source this file in a separate Vivado 2023.2 session.
namespace eval ::p8g10_layer31_tile {}

proc ::p8g10_layer31_tile::setup {repo} {
    set name p8g10_layer31_tile
    set sim sim_p8g10_layer31_tile
    set design_top fpga_system_top_p8g9_layer31_shape_tile
    set bench tb_p8g10_layer31_tile_perf
    set project_dir [file normalize [file join $repo verification_results $name.sim]]
    set xpr [file join $project_dir $name.xpr]
    variable run_dir
    variable results
    variable session_log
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
                      [file join $repo tb p8g10_layer31_tile_case.sv] \
                      [file join $repo tb $bench.sv]]
    set inputs [concat $rtl $benches [list [file join $vectors manifest.json]]]
    foreach fixture {input weights biases multipliers prefix acc output tail} {
        lappend inputs [file join $vectors $fixture.mem]
    }
    foreach path $inputs {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty P8-G10 input: $path"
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
            error "Use a separate Vivado session for P8-G10. Current project: $active"
        }
        catch {close_sim -quiet}
    }

    # Write the CSV and VCD straight into a fresh directory, even on a failed run.
    set stamp [clock format [clock seconds] -format %Y%m%d_%H%M%S]
    set results [file join $repo reports p8g10_layer31_tile ${stamp}_[pid]]
    if {[file exists $results]} {error "P8-G10 run directory already exists: $results"}
    file mkdir $results
    foreach path [glob -nocomplain -directory [file dirname $repo] \
                         check_p8g10_tile.py P8-G10_layer3.1.conv1_*_BCDE*.md] {
        file copy $path $results
    }
    set preflight [file join $repo verification_results p8g10_preflight.log]
    if {[file isfile $preflight]} {file copy $preflight $results}
    set session_log ""
    if {[llength [info commands ::rdi::get_log_filename]]} {
        set session_log [::rdi::get_log_filename]
        if {$session_log ne "" && [file pathtype $session_log] eq "relative" && [info exists ::env(_RDI_CWD)]} {
            set session_log [file join $::env(_RDI_CWD) $session_log]
        }
    }
    puts "P8-G10 run directory: $results"
    puts "P8-G10 Vivado [version -short] repo=$repo"
    if {![catch {exec git -C $repo rev-parse --short HEAD} revision]} {
        puts "P8-G10 Git HEAD: $revision"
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
    set options [format {-testplusarg "P7F_LAYER31_DATA_DIR=%s" -testplusarg "P8G10_RESULT_DIR=%s"} $vectors $results]
    set_property -dict [list top $bench xsim.simulate.runtime 0ns \
                            xsim.simulate.xsim.more_options $options] $fs
    update_compile_order -fileset sources_1
    update_compile_order -fileset $sim

    puts "P8-G10 project: $xpr"
    puts "P8-G10 design top: [get_property top $design]"
    puts "P8-G10 simulation: $sim ([get_property top $fs])"
    puts "P8-G10 vectors: $vectors"
    puts "P8-G10 XSim working directory: $run_dir"
    puts "P8-G10 CSV: p8g10_tile_perf.csv p8g10_segments.csv p8g10_groups.csv p8g10_readback.csv p8g10_guard.csv"
    puts "P8-G10 evidence: p8g10_wave.vcd vivado_xsim.log"
    return $sim
}

# Call after launch_simulation and before run all. Limit the VCD to the
# control and datapath needed to align the four cases at the final g0 write.
proc ::p8g10_layer31_tile::trace {} {
    variable results
    set top /tb_p8g10_layer31_tile_perf
    set signals [list $top/clk $top/launch $top/completed $top/origin_y $top/origin_x $top/oc_base]
    foreach instance {baseline skip_load joint full_skip} {
        set path $top/$instance/dut
        foreach name {
            start done busy state mask_q group_id slot_idx chunk_idx m_idx
            group_empty omit_group omit_segment_q bypass_q first_pick run_set next_pick
            load_req load_act_req load_weight_req load_done fmap_wr_en weight_wr_en
            u_kctrl/start clear_acc clear_pipe pair_req_en feed_valid array_enable
            sum_wr_en raw_valid post_valid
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
        if {[llength $found] != 1} {error "P8-G10 missing wave signal: $signal"}
        lappend objects [lindex $found 0]
    }
    set vcd [file join $results p8g10_wave.vcd]
    open_vcd $vcd
    log_vcd $objects
    puts "P8-G10 waveform: $vcd ([llength $objects] signals)"
}

# Call after close_vcd. The GUI session log also contains the XSim transcript
# when simulate.log is empty. Keep only this run if the session was reused.
proc ::p8g10_layer31_tile::archive {} {
    variable results
    variable run_dir
    variable session_log
    foreach name {compile.log elaborate.log simulate.log} {
        set path [file join $run_dir $name]
        if {[file isfile $path]} {file copy $path $results}
    }
    set target [file join $results vivado_xsim.log]
    if {![file isfile $session_log]} {
        puts "P8-G10 save the Tcl Console transcript as $target"
        return $results
    }
    set fd [open $session_log rb]
    set log [read $fd]
    close $fd
    set first [string last "P8-G10 run directory: $results" $log]
    if {$first < 0} {
        puts "P8-G10 save the Tcl Console transcript as $target"
        return $results
    }
    set fd [open $target {WRONLY CREAT EXCL}]
    fconfigure $fd -translation binary
    puts -nonewline $fd [string range $log $first end]
    close $fd
    puts "P8-G10 archived: $results"
    return $results
}

::p8g10_layer31_tile::setup [file dirname [file dirname [file normalize [info script]]]]
