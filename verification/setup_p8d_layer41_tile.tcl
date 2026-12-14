# Source in the Vivado Tcl Console, then launch sim_p8d_layer41_tile.
proc setup_p8d_layer41_tile {repo} {
    set sim sim_p8d_layer41_tile
    set bench tb_fpga_system_top_p8d_layer4_1_tile_perf
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set tb [file join $repo tb $bench.sv]
    set vectors [file join $repo reference p7h_layer4_1]
    set inputs [list $xpr $tb]
    foreach name {input weights biases multipliers prefix acc output} {
        lappend inputs [file join $vectors $name.mem]
    }
    foreach path $inputs {
        if {![file isfile $path]} {error "Missing P8-D input: $path"}
    }
    set project [current_project -quiet]
    if {$project eq ""} {
        open_project $xpr
    } else {
        set active [file join [get_property DIRECTORY $project] [get_property NAME $project].xpr]
        if {![string equal -nocase [file normalize $active] [file normalize $xpr]]} {
            error "P8-D requires $xpr; current project is $active"
        }
    }
    # Both checked-in Tile designs and dependencies already belong to sources_1.
    catch {close_sim -quiet}
    if {![llength [get_filesets -quiet $sim]]} {create_fileset -simset $sim}
    set fs [get_filesets $sim]
    set_property SOURCE_SET sources_1 $fs
    current_fileset -simset $fs
    if {![llength [get_files -quiet -of_objects $fs $tb]]} {
        add_files -norecurse -fileset $fs $tb
    }
    set_property top $bench $fs
    set options [format {-testplusarg "P7H_LAYER41_DATA_DIR=%s"} $vectors]
    set_property -dict [list xsim.simulate.xsim.more_options $options] $fs
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench), output p8d_layer41_tile_perf.csv in the XSim run directory."
    return $sim
}
setup_p8d_layer41_tile [file dirname [file dirname [file normalize [info script]]]]
