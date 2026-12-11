# Source from the Vivado Tcl Console, then launch_simulation -simset sim_p8c_block.
proc setup_p8c_layer4_0_block {repo} {
    set design fpga_system_top_p8c_layer4_0_block_tile
    set bench tb_fpga_system_top_p8c_layer4_0_block
    set sim sim_p8c_block
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set vectors [file join $repo reference p7g_layer4_0]
    set baseline [file join $repo reports P8AB_layer4_full_20261207_152933_27396 tiles_b.csv]
    set rtl [file join $repo rtl $design.sv]
    set tb [file join $repo tb $bench.sv]
    set inputs [list $xpr $rtl $tb $baseline]
    foreach name {input weight0 weight1 weight2 biases multipliers prefix acc output tail} {
        lappend inputs [file join $vectors $name.mem]
    }
    foreach path $inputs {
        if {![file isfile $path]} {error "Missing P8-C block regression input: $path"}
    }

    set project [current_project -quiet]
    if {$project eq ""} {
        open_project $xpr
    } else {
        set open_xpr [file join [get_property DIRECTORY $project] [get_property NAME $project].xpr]
        if {![string equal -nocase [file normalize $open_xpr] [file normalize $xpr]]} {
            error "Open $xpr to run this regression. Current project: $open_xpr"
        }
    }
    catch {close_sim -quiet}
    if {![llength [get_filesets -quiet $sim]]} {create_fileset -simset $sim}
    set fs [get_filesets $sim]
    set_property SOURCE_SET sources_1 $fs
    current_fileset -simset $fs
    foreach {fileset path} [list sources_1 $rtl $sim $tb] {
        if {![llength [get_files -quiet -of_objects [get_filesets $fileset] $path]]} {
            add_files -norecurse -fileset $fileset $path
        }
    }
    set_property top $design [get_filesets sources_1]
    set_property top $bench $fs
    set options [format {-testplusarg "P7G_LAYER40_DATA_DIR=%s" -testplusarg "P8B_TILES_CSV=%s"} $vectors $baseline]
    set_property -dict [list xsim.simulate.xsim.more_options $options] $fs
    update_compile_order -fileset sources_1
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench). Results: p8c_block_tiles.csv and p8c_block_summary.csv in the XSim run directory."
    return $sim
}
setup_p8c_layer4_0_block [file dirname [file dirname [file normalize [info script]]]]
