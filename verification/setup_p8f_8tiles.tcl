# Standalone P8-F layer3.1.conv1 eight-Tile A/B/C project.
proc setup_p8f_8tiles {root} {
    set name p8f_8tiles
    set top tb_p8f_layer31_8tiles
    set project_dir $root
    if {[file exists [file join $root .git]]} {
        set project_dir [file join $root verification_results $name.sim]
    }
    set xpr [file join $project_dir $name.xpr]
    set data [file join $root reference p7f_layer3_1]
    set bench [file join $root tb $top.sv]
    set rtl {}
    foreach module {
        pkg_accelerator sync_fmap_bram sync_weight_bram
        conv_activation_bram_shared_p5 conv_weight_bram_reader_p5_shared
        k_tile_controller_p2 mac_unit systolic_array_p2 output_bram
        requant_branch_p8b fpga_system_top_p8f_layer3_1_position_tile
        fpga_system_top_p8f_layer3_1_reuse4_tile
    } {
        lappend rtl [file join $root rtl $module.sv]
    }
    set required [concat $rtl [list $bench]]
    foreach name_mem {input weights biases multipliers prefix acc output tail} {
        lappend required [file join $data $name_mem.mem]
    }
    foreach path $required {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty P8-F file: $path"
        }
    }
    set project [current_project -quiet]
    if {$project eq ""} {
        if {[file exists $xpr]} {
            open_project $xpr
        } else {
            create_project $name $project_dir -part xc7a100tcsg324-1
            add_files -norecurse -fileset sources_1 $rtl
            add_files -norecurse -fileset sim_1 $bench
            set_property top fpga_system_top_p8f_layer3_1_reuse4_tile [get_filesets sources_1]
        }
    } else {
        set active [file join [get_property DIRECTORY $project] [get_property NAME $project].xpr]
        if {![string equal -nocase [file normalize $active] [file normalize $xpr]]} {
            error "Open a new Vivado window for $xpr. Current project: $active"
        }
    }
    set fs [get_filesets sim_1]
    current_fileset -simset $fs
    set options [format {-testplusarg "P7F_LAYER31_DATA_DIR=%s"} $data]
    set_property -dict [list top $top incremental 0 xsim.elaborate.xelab.more_options {--O0} \
                            xsim.simulate.runtime 0ns xsim.simulate.xsim.more_options $options] $fs
    update_compile_order -fileset sources_1
    update_compile_order -fileset sim_1
    puts "P8-F eight Tiles ready: $xpr ($top)"
    puts "Results: [file join $project_dir $name.sim sim_1 behav xsim]"
}

setup_p8f_8tiles [file dirname [file dirname [file normalize [info script]]]]
