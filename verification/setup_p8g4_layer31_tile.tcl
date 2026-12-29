# P8-G4 single Tile. Source this file in a separate Vivado 2023.2 session.
namespace eval ::p8g4_layer31_tile {}

proc ::p8g4_layer31_tile::setup {repo} {
    set name p8g4_layer31_tile
    set sim sim_p8g4_layer31_tile
    set design_top fpga_system_top_p8g1_layer3_1_reuse2x2_tile
    set bench tb_p8g4_layer31_tile_perf
    set project_dir [file normalize [file join $repo verification_results $name.sim]]
    set xpr [file join $project_dir $name.xpr]
    set run_dir [file join $project_dir $name.sim $sim behav xsim]
    set vectors [file normalize [file join $repo reference p7f_layer3_1]]

    set rtl {}
    foreach module {
        pkg_accelerator sync_fmap_bram sync_weight_bram
        conv_activation_bram_shared_p5 conv_weight_bram_reader_p5_shared
        k_tile_controller_p2 mac_unit systolic_array_p2 output_bram
        requant_branch_p8b fpga_system_top_p8f_layer3_1_position_tile
        fpga_system_top_p8f_layer3_1_reuse4_tile
        fpga_system_top_p8g1_layer3_1_reuse2x2_tile
    } {
        lappend rtl [file join $repo rtl $module.sv]
    }
    # P8-F supplies the fixture, G1 the clocked case driver and G2 the comparison logic.
    set benches [list [file join $repo tb tb_fpga_system_top_p8f_layer3_1_tile_perf.sv] \
                      [file join $repo tb tb_p8g1_layer31_tile_perf.sv] \
                      [file join $repo tb tb_p8g2_layer31_tile_perf.sv] \
                      [file join $repo tb $bench.sv]]
    set inputs [concat $rtl $benches]
    foreach fixture {input weights biases multipliers prefix acc output tail} {
        lappend inputs [file join $vectors $fixture.mem]
    }
    foreach path $inputs {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty P8-G4 input: $path"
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
            error "Use a separate Vivado session for P8-G4. Current project: $active"
        }
        catch {close_sim -quiet}
    }

    # Keep the previous P8-G4 evidence if this entry point is used again.
    set previous {}
    foreach file {p8g4_tile_perf.csv p8g4_segments.csv p8g4_readback.csv simulate.log} {
        set path [file join $run_dir $file]
        if {[file isfile $path] && [file size $path] > 0} {lappend previous $path}
    }
    if {[llength $previous]} {
        set stamp [clock format [clock seconds] -format %Y%m%d_%H%M%S]
        set archive [file join $repo reports p8g4_layer31_tile $stamp]
        if {[file exists $archive]} {error "P8-G4 archive already exists: $archive"}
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

    puts "P8-G4 project: $xpr"
    puts "P8-G4 design top: [get_property top $design]"
    puts "P8-G4 simulation: $sim ([get_property top $fs])"
    puts "P8-G4 vectors: $vectors"
    puts "Results: $run_dir"
    return $sim
}

::p8g4_layer31_tile::setup [file dirname [file dirname [file normalize [info script]]]]
