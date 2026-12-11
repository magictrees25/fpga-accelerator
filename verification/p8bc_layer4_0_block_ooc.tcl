# Vivado Tcl Console: source this file, then
#   set block_dir [p8bc_block_ooc::start]
#   p8bc_block_ooc::status $block_dir
namespace eval ::p8bc_block_ooc {
    variable script [file normalize [info script]]
    variable repo [file dirname [file dirname $script]]
    variable part xc7a100tcsg324-1
}

# Reuse the same clock, routed timing, utilization and route-status checks
# as the conv2 experiment. The block worker has its own entry point.
if {![llength [info commands ::p8bc_ooc::routed_reports]]} {
    uplevel #0 [list source [file join $::p8bc_block_ooc::repo verification p8bc_layer4_0_conv2_ooc.tcl]]
}

proc ::p8bc_block_ooc::start {} {
    variable script
    variable repo
    set stamp [clock format [clock seconds] -format {%Y%m%d_%H%M%S}]
    set prefix [file join $repo reports [format "P8BC_layer4_0_block_ooc_%s_%s" $stamp [pid]]]
    set out $prefix
    for {set i 2} {[file exists $out]} {incr i} {set out [format "%s_%d" $prefix $i]}
    file mkdir $out
    ::p8bc_ooc::progress $out "Launching three-mode layer4.0 block OOC in $out"

    set original_dir [pwd]
    cd $out
    set rc [catch {
        set exe [file join $::env(XILINX_VIVADO) bin vivado.bat]
        exec $exe -mode batch -notrace -log vivado.log -journal vivado.jou \
            -source $script -tclargs p8bc_block_worker $out > console.log 2>@1 &
    } child opts]
    cd $original_dir
    if {$rc} {
        ::p8bc_ooc::progress $out "Launch failed: $child"
        return -options $opts $child
    }
    puts "Batch PID $child. Use p8bc_block_ooc::status with the returned directory."
    return $out
}

proc ::p8bc_block_ooc::status {out} {
    ::p8bc_ooc::status $out
}

proc ::p8bc_block_ooc::read_design {variant} {
    variable repo
    variable part
    set files {pkg_accelerator mac_unit systolic_array_p2 k_tile_controller_p2
               sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5
               conv_weight_bram_reader_p5_shared output_bram}
    set generics {}
    switch -- $variant {
        p8b_block {
            set top fpga_system_top_p7g_layer4_0_tile
            set generics [list -generic PIPELINED_POST=1]
            lappend files requant_branch_p7b
        }
        p8c_block {set top fpga_system_top_p8c_layer4_0_block_tile}
        default {error "Unknown block OOC variant $variant"}
    }
    lappend files requant_branch_p8b $top
    foreach module $files {read_verilog -sv [file join $repo rtl $module.sv]}
    read_xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]
    return [list -mode out_of_context -top $top -part $part {*}$generics]
}

proc ::p8bc_block_ooc::check_runtime_mode {} {
    foreach bit {0 1} {
        set name [format {cfg_mode[%d]} $bit]
        set port [get_ports -quiet $name]
        if {[llength $port] != 1 || [get_property DIRECTION $port] ne "IN"} {
            error "Expected runtime input $name on the block Tile"
        }
        if {![llength [all_fanout -flat -endpoints_only -from $port]]} {
            error "Runtime input $name has no internal fanout"
        }
    }
}

proc ::p8bc_block_ooc::implement {variant out} {
    set dir [file join $out $variant]
    file mkdir $dir
    cd $dir
    set options [read_design $variant]
    ::p8bc_ooc::progress $out "$variant synth_design $options"
    synth_design {*}$options
    ::p8bc_ooc::check_clock
    check_runtime_mode
    report_clocks -file [file join $dir clocks.rpt]
    report_utilization -file [file join $dir synth_utilization.rpt]
    write_checkpoint [file join $dir synthesized.dcp]
    opt_design
    ::p8bc_ooc::progress $out "$variant place_design"
    place_design
    ::p8bc_ooc::progress $out "$variant route_design"
    route_design
    write_checkpoint [file join $dir routed.dcp]
    return [::p8bc_ooc::routed_reports $dir]
}

proc ::p8bc_block_ooc::write_comparison {out results} {
    set csv [file join $out comparison.csv]
    set f [open $csv.tmp w]
    puts $f "metric,p8b_block,p8c_block,delta_p8c_minus_p8b"
    set baseline [dict get $results p8b_block]
    set candidate [dict get $results p8c_block]
    foreach key {result fully_routed WNS_ns TNS_ns WHS_ns THS_ns LUT FF DSP BRAM_tiles} {
        set before NA
        set after NA
        if {[dict exists $baseline $key]} {set before [dict get $baseline $key]}
        if {[dict exists $candidate $key]} {set after [dict get $candidate $key]}
        set delta ""
        if {$key ni {result fully_routed} && $before ne "NA" && $after ne "NA"} {
            set delta [expr {$after-$before}]
            if {[string match *_ns $key]} {set delta [format %.3f $delta]}
        }
        puts $f [join [list $key $before $after $delta] ,]
    }
    close $f
    file rename $csv.tmp $csv
}

proc ::p8bc_block_ooc::compare {out} {
    variable part
    if {[current_project -quiet] ne ""} {
        error "This worker needs an empty design context. Use p8bc_block_ooc::start from the open project."
    }
    ::p8bc_ooc::progress $out "Vivado [version -short], part=$part, runtime cfg_mode, internal sys_clk=10 ns"
    set results {}
    foreach variant {p8b_block p8c_block} {
        set rc [catch {implement $variant $out} values opts]
        if {[current_project -quiet] ne ""} {close_project}
        cd $out
        if {$rc} {
            puts stderr [dict get $opts -errorinfo]
            ::p8bc_ooc::progress $out "$variant ERROR: $values"
            set values [dict create result ERROR]
        } else {
            ::p8bc_ooc::progress $out "$variant [dict get $values result]   WNS=[dict get $values WNS_ns] ns   WHS=[dict get $values WHS_ns] ns"
        }
        dict set results $variant $values
    }
    write_comparison $out $results
    ::p8bc_ooc::progress $out "Finished: [file join $out comparison.csv]"
    if {[dict get $results p8b_block result] ne "PASS" || [dict get $results p8c_block result] ne "PASS"} {
        error "Block OOC completed with a failing implementation or timing check. See $out"
    }
}

if {[info exists ::argv] && [llength $::argv] == 2 && [lindex $::argv 0] eq "p8bc_block_worker"} {
    ::p8bc_block_ooc::compare [file normalize [lindex $::argv 1]]
}
