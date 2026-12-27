# Both suites use the same isolated P8-F project and separate simulation sets.
namespace eval ::p8f_layer31_sim {}

proc ::p8f_layer31_sim::setup {repo suite} {
    set fixtures {input weights biases multipliers prefix acc output}
    set baseline tb_fpga_system_top_p8f_layer3_1_tile_perf
    switch -- $suite {
        single {
            set sim sim_p8f_layer31_tile
            set bench $baseline
        }
        eight_tiles {
            set sim sim_p8f_layer31_conv1_8tiles
            set bench tb_fpga_system_top_p8f_layer3_1_conv1_8tiles
            lappend fixtures tail
        }
        default {error "Unknown P8-F suite: $suite"}
    }
    set name p8f_layer31_tile
    # Keep the scratch project and its outputs under the ignored *.sim directory.
    set project_dir [file join $repo verification_results $name.sim]
    set project_dir [file normalize $project_dir]
    set xpr [file join $project_dir $name.xpr]
    set vectors [file join $repo reference p7f_layer3_1]

    set rtl {}
    foreach module {
        pkg_accelerator sync_fmap_bram sync_weight_bram
        conv_activation_bram_shared_p5 conv_weight_bram_reader_p5_shared
        k_tile_controller_p2 mac_unit systolic_array_p2 output_bram
        requant_branch_p8b fpga_system_top_p8f_layer3_1_position_tile
        fpga_system_top_p8f_layer3_1_reuse4_tile
    } {
        lappend rtl [file join $repo rtl $module.sv]
    }
    set benches [list [file join $repo tb $baseline.sv]]
    if {$suite eq "eight_tiles"} {
        lappend benches [file join $repo tb $bench.sv]
    }
    set inputs [concat $rtl $benches]
    foreach fixture $fixtures {
        lappend inputs [file join $vectors $fixture.mem]
    }
    foreach path $inputs {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty P8-F input: $path"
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
            error "Open a separate Vivado session for P8-F. The current project stays open: $active"
        }
    }

    # Close a previous XSim session only after verifying the project identity.
    catch {close_sim -quiet}
    set design [get_filesets sources_1]
    foreach path $rtl {
        if {![llength [get_files -quiet -of_objects $design $path]]} {
            add_files -norecurse -fileset $design $path
        }
    }
    set_property top fpga_system_top_p8f_layer3_1_reuse4_tile $design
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

    set run_dir [file join $project_dir $name.sim $sim behav xsim]
    puts "Ready: $sim ($bench)"
    puts "Results: $run_dir"
    return $sim
}
