# Source this file in Vivado, then launch_simulation -simset sim_p8bc_p7n -mode behavioral.
proc setup_p8bc_p7n_layer4_head {repo} {
    set sim sim_p8bc_p7n
    set bench tb_fpga_system_top_p8bc_p7n_layer4_head
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set capture [file join $repo fpga_ai_accelerator p7m_layer3_1_dut.txt]
    set vectors [file join $repo reference p7n_layer4_head]
    set tbs {}
    foreach module [list tb_fpga_system_top_p7g_layer4_0_block tb_fpga_system_top_p8c_layer4_0_block \
                         tb_fpga_system_top_p7h_layer4_1_block tb_fpga_system_top_p7i_classification_head $bench] {
        lappend tbs [file join $repo tb $module.sv]
    }
    set designs {}
    foreach module {fpga_system_top_p7g_layer4_0_tile fpga_system_top_p8c_layer4_0_block_tile
                    fpga_system_top_p7i_classification_head} {
        lappend designs [file join $repo rtl $module.sv]
    }
    set inputs [concat [list $xpr $capture] $designs $tbs]
    foreach {stage names} {
        layer4_0 {input weight0 weight1 weight2 biases multipliers prefix acc output tail}
        layer4_1 {input weights biases multipliers prefix acc output tail}
        head     {fmap pooled weights64 biases multipliers fc_acc logits top5}
    } {
        foreach name $names {lappend inputs [file join $vectors $stage $name.mem]}
    }
    foreach path $inputs {
        if {![file isfile $path]} {error "Missing P8-B/P8-C P7-N input: $path"}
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
    foreach {fileset paths} [list sources_1 $designs $sim $tbs] {
        foreach path $paths {
            if {![llength [get_files -quiet -of_objects [get_filesets $fileset] $path]]} {
                add_files -norecurse -fileset $fileset $path
            }
        }
    }
    set_property top $bench $fs
    set options {}
    foreach {key path} [list P7M_LAYER3_CAPTURE $capture P7N_LAYER40_DATA_DIR [file join $vectors layer4_0] \
                             P7N_LAYER41_DATA_DIR [file join $vectors layer4_1] P7N_HEAD_DATA_DIR [file join $vectors head]] {
        lappend options -testplusarg [format {"%s=%s"} $key $path]
    }
    set_property -dict [list xsim.simulate.xsim.more_options [join $options " "]] $fs
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench). XSim outputs: p8bc_p7n_logits.csv and p8bc_p7n_cycles.csv."
    return $sim
}
setup_p8bc_p7n_layer4_head [file dirname [file dirname [file normalize [info script]]]]
