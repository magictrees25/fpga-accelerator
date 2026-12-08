# Source this file from the Vivado Tcl Console, then launch sim_p8c_full.
proc setup_p8c_layer4_0_conv2_full {repo} {
    set design fpga_system_top_p8c_layer4_0_conv2_reuse4
    set bench tb_${design}_full
    set sim sim_p8c_full
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set vectors [file join $repo reference p7g_layer4_0]
    set baseline [file join $repo reports P8AB_layer4_full_20261207_152933_27396 tiles_b.csv]
    set rtl_file [file join $repo rtl $design.sv]
    set tb_file [file join $repo tb $bench.sv]
    foreach path [list $xpr $rtl_file $tb_file $baseline [file join $vectors output.mem]] {
        if {![file isfile $path]} {error "Missing full conv2 regression input: $path"}
    }

    set proj [current_project -quiet]
    if {$proj eq ""} {
        open_project $xpr
    } else {
        set open_xpr [file join [get_property DIRECTORY $proj] [get_property NAME $proj].xpr]
        if {![string equal -nocase [file normalize $open_xpr] [file normalize $xpr]]} {
            error "Open $xpr to run this regression. Current project: $open_xpr"
        }
    }
    catch {close_sim -quiet}
    if {![llength [get_filesets -quiet $sim]]} {create_fileset -simset $sim}
    set fs [get_filesets $sim]
    current_fileset -simset $fs
    set_property SOURCE_SET sources_1 $fs
    foreach {fileset path} [list sources_1 $rtl_file $sim $tb_file] {
        if {![llength [get_files -quiet -of_objects [get_filesets $fileset] $path]]} {
            add_files -norecurse -fileset $fileset $path
        }
    }
    set_property top $design [get_filesets sources_1]
    set_property top $bench $fs
    set options [format {-testplusarg "P7G_LAYER40_DATA_DIR=%s" -testplusarg "P8B_TILES_CSV=%s"} $vectors $baseline]
    set_property -dict [list xsim.elaborate.xelab.more_options {} xsim.simulate.xsim.more_options $options] $fs
    update_compile_order -fileset sources_1
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench)"
    return $sim
}
setup_p8c_layer4_0_conv2_full [file dirname [file dirname [file normalize [info script]]]]
