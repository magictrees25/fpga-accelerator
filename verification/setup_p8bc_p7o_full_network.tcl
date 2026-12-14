# Source from the Vivado Tcl Console to prepare the P8-B/P8-C full-network comparison.
proc setup_p8bc_p7o_full_network {repo} {
    set sim sim_p8bc_p7o
    set bench tb_fpga_system_top_p8bc_p7o_full_network
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set designs {}
    foreach name {fpga_system_top_p7j_stem_tile fpga_system_top_p7_residual_tile
                  fpga_system_top_p7b_downsample_tile fpga_system_top_p7e_layer3_0_tile
                  fpga_system_top_p7g_layer4_0_tile fpga_system_top_p8c_layer4_0_block_tile
                  fpga_system_top_p7i_classification_head} {
        lappend designs [file join $repo rtl $name.sv]
    }
    set benches {}
    foreach name {p7j_stem p7c_layer1_chain p7b_layer2_block p7d_layer2_1_block
                  p7e_layer3_0_block p7f_layer3_1_block p7g_layer4_0_block p8c_layer4_0_block
                  p7h_layer4_1_block p7i_classification_head p8bc_p7n_layer4_head p8bc_p7o_full_network} {
        lappend benches [file join $repo tb tb_fpga_system_top_$name.sv]
    }
    set inputs [concat [list $xpr] $designs $benches]
    set options {}
    foreach {key folder names} {
        P7J_STEM_DATA_DIR   p7j_stem                  {rgb weights biases multipliers raw relu pool
                                                       bridge_weights bridge_biases bridge_multipliers bridge_raw bridge_relu}
        P7K_LAYER1_DATA_DIR p7k_stem_layer1           {input weights biases multipliers acc output}
        P7L_LAYER20_DATA_DIR p7l_layer2/layer2_0      {input prefix2 weight0 weight1 weight2 bias0 bias1 bias2
                                                       mult0 mult1 mult2 acc0 acc1 acc2 output0 output1 output2}
        P7L_LAYER21_DATA_DIR p7l_layer2/layer2_1      {input weights biases multipliers prefix acc output}
        P7M_LAYER30_DATA_DIR p7m_layer3/layer3_0      {input weight0 weight1 weight2 biases multipliers prefix acc output tail}
        P7M_LAYER31_DATA_DIR p7m_layer3/layer3_1      {input weights biases multipliers prefix acc output tail}
        P7N_LAYER40_DATA_DIR p7n_layer4_head/layer4_0 {input weight0 weight1 weight2 biases multipliers prefix acc output tail}
        P7N_LAYER41_DATA_DIR p7n_layer4_head/layer4_1 {input weights biases multipliers prefix acc output tail}
        P7N_HEAD_DATA_DIR    p7n_layer4_head/head     {fmap pooled weights64 biases multipliers fc_acc logits top5}
    } {
        set dir [file join $repo reference $folder]
        foreach name $names {lappend inputs [file join $dir $name.mem]}
        lappend options -testplusarg [format {"%s=%s"} $key $dir]
    }
    foreach path $inputs {
        if {![file isfile $path]} {error "Missing P8-B/P8-C P7-O regression input: $path"}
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
    foreach {fileset paths} [list sources_1 $designs $sim $benches] {
        foreach path $paths {
            if {![llength [get_files -quiet -of_objects [get_filesets $fileset] $path]]} {
                add_files -norecurse -fileset $fileset $path
            }
        }
    }
    set_property top $bench $fs
    set_property -dict [list xsim.simulate.xsim.more_options [join $options " "]] $fs
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench). In the XSim run directory, see p8bc_p7o_cycles.csv and p8bc_p7o_logits.csv."
    return $sim
}
setup_p8bc_p7o_full_network [file dirname [file dirname [file normalize [info script]]]]
