# Source in Vivado Tcl Console, then launch the P8-C/P8-D P7-N simulation set.
proc setup_p8cd_p7n_layer4_head {repo} {
    set sim sim_p8cd_p7n
    set bench tb_fpga_system_top_p8cd_p7n_layer4_head
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set capture [file join $repo fpga_ai_accelerator p7m_layer3_1_dut.txt]
    set vectors [file join $repo reference p7n_layer4_head]
    set tbs {}
    foreach module [list tb_fpga_system_top_p8c_layer4_0_block tb_fpga_system_top_p7h_layer4_1_block \
                         tb_fpga_system_top_p7i_classification_head tb_fpga_system_top_p8bc_p7n_layer4_head \
                         tb_fpga_system_top_p8d_layer4_1_block $bench] {
        lappend tbs [file join $repo tb $module.sv]
    }

    set inputs [concat [list $xpr $capture] $tbs]
    foreach {stage names} {
        layer4_0 {input weight0 weight1 weight2 biases multipliers prefix acc output tail}
        layer4_1 {input weights biases multipliers prefix acc output tail}
        head     {fmap pooled weights64 biases multipliers fc_acc logits top5}
    } {
        foreach name $names {lappend inputs [file join $vectors $stage $name.mem]}
    }
    foreach path $inputs {
        if {![file isfile $path]} {error "Missing P8-C/P8-D P7-N input: $path"}
    }

    set project [current_project -quiet]
    if {$project eq ""} {
        open_project $xpr
    } else {
        set active [file join [get_property DIRECTORY $project] [get_property NAME $project].xpr]
        if {![string equal -nocase [file normalize $active] [file normalize $xpr]]} {
            error "P8-C/P8-D P7-N requires $xpr; current project is $active"
        }
    }

    set sources [get_filesets sources_1]
    foreach design {fpga_system_top_p7g_layer4_0_tile fpga_system_top_p8c_layer4_0_block_tile \
                    fpga_system_top_p7i_classification_head} {
        set rtl [file join $repo rtl $design.sv]
        if {![llength [get_files -quiet -of_objects $sources $rtl]]} {
            error "P8-C/P8-D P7-N requires $rtl in sources_1"
        }
    }

    if {![llength [get_filesets -quiet $sim]]} {create_fileset -simset $sim}
    set fs [get_filesets $sim]
    foreach tb $tbs {
        if {![llength [get_files -quiet -of_objects $fs $tb]]} {
            add_files -norecurse -fileset $fs $tb
        }
    }
    set options {}
    foreach {key path} [list P7M_LAYER3_CAPTURE $capture P7N_LAYER40_DATA_DIR [file join $vectors layer4_0] \
                            P7N_LAYER41_DATA_DIR [file join $vectors layer4_1] P7N_HEAD_DATA_DIR [file join $vectors head]] {
        lappend options -testplusarg [format {"%s=%s"} $key $path]
    }
    set_property -dict [list SOURCE_SET sources_1 TOP $bench \
        xsim.simulate.xsim.more_options [join $options " "] xsim.simulate.runtime 0ns] $fs
    current_fileset -simset $fs
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench). XSim outputs: p8cd_p7n_logits.csv and p8cd_p7n_cycles.csv."
    return $sim
}
setup_p8cd_p7n_layer4_head [file dirname [file dirname [file normalize [info script]]]]
