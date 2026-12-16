# Source in the Vivado Tcl Console, then launch the new simulation set.
proc setup_p8d_layer41_conv1_8tiles {repo} {
    set sim sim_p8d_layer41_conv1_8tiles
    set bench tb_fpga_system_top_p8d_layer4_1_conv1_8tiles
    set xpr [file join $repo fpga_ai_accelerator fpga_ai_accelerator.xpr]
    set tb [file join $repo tb $bench.sv]
    set vectors [file join $repo reference p7h_layer4_1]

    set inputs [list $xpr $tb]
    foreach name {input weights biases multipliers prefix acc output tail} {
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

    set sources [get_filesets sources_1]
    foreach design {fpga_system_top_p7g_layer4_0_tile fpga_system_top_p8c_layer4_0_block_tile} {
        set rtl [file join $repo rtl $design.sv]
        if {![llength [get_files -quiet -of_objects $sources $rtl]]} {
            error "P8-D requires $rtl in sources_1"
        }
    }

    if {![llength [get_filesets -quiet $sim]]} {create_fileset -simset $sim}
    set fs [get_filesets $sim]
    if {![llength [get_files -quiet -of_objects $fs $tb]]} {
        add_files -norecurse -fileset $fs $tb
    }
    set options [format {-testplusarg "P7H_LAYER41_DATA_DIR=%s"} $vectors]
    set_property -dict [list SOURCE_SET sources_1 TOP $bench \
        xsim.simulate.xsim.more_options $options xsim.simulate.runtime 0ns] $fs
    current_fileset -simset $fs
    update_compile_order -fileset $sim
    puts "Ready: $sim ($bench), design top: [get_property TOP $sources]"
    return $sim
}
setup_p8d_layer41_conv1_8tiles [file dirname [file dirname [file normalize [info script]]]]
