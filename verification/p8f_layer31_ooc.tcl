# Launch in a fresh batch working directory. The output directory must be new.
# vivado -mode batch -source <repo>/verification/p8f_layer31_ooc.tcl -tclargs <report-dir>
if {$argc != 1} {error "Expected one report directory"}
set repo [file dirname [file dirname [file normalize [info script]]]]
set out [file normalize [lindex $argv 0]]
set work [pwd]
set part xc7z020clg484-1
if {[file exists $out]} {error "Choose a new report directory: $out"}
if {[current_project -quiet] ne ""} {error "Use a fresh Vivado batch process"}
if {[llength [get_parts -quiet $part]] != 1} {error "Missing device $part"}
file mkdir $out

# Reuse the P8-E flow's runtime-mode, clock, routing and timing checks.
source [file join $repo verification p8bc_layer4_0_block_ooc.tcl]

proc implement_tile {variant} {
    global repo out work part
    set dir [file join $out $variant]
    file mkdir $dir
    set build [file join $work $variant]
    file mkdir $build
    cd $build

    set generics {}
    if {$variant eq "A"} {
        set top fpga_system_top_p8f_layer3_1_position_tile
    } else {
        set top fpga_system_top_p8f_layer3_1_reuse4_tile
        set enabled [expr {$variant eq "C"}]
        set generics [list -generic ACT_REUSE=$enabled -generic MASK_TAIL_CENTERS=$enabled]
    }
    foreach module [list pkg_accelerator mac_unit systolic_array_p2 k_tile_controller_p2 \
                         sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5 \
                         conv_weight_bram_reader_p5_shared output_bram requant_branch_p8b $top] {
        read_verilog -sv [file join $repo rtl $module.sv]
    }
    read_xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]
    set options [list -mode out_of_context -top $top -part $part {*}$generics]
    ::p8bc_ooc::progress $out "$variant synth_design $options"
    synth_design {*}$options
    ::p8bc_ooc::check_clock
    ::p8bc_block_ooc::check_runtime_mode
    foreach input {skip_wr_data skip_wr_addr skip_wr_en} {
        set ports [get_ports -quiet $input*]
        if {![llength $ports] || ![llength [all_fanout -flat -endpoints_only -from $ports]]} {
            error "Missing runtime shortcut input $input"
        }
    }
    report_clocks -file [file join $dir clocks.rpt]
    report_utilization -file [file join $dir synth_utilization.rpt]
    opt_design
    ::p8bc_ooc::progress $out "$variant place_design"
    place_design
    ::p8bc_ooc::progress $out "$variant route_design"
    route_design
    write_checkpoint [file join $build routed.dcp]
    set metrics [::p8bc_ooc::routed_reports $dir]
    set timing [::p8bc_ooc::read_text [file join $dir routed_timing.rpt]]
    if {![regexp {checking unconstrained_internal_endpoints \(([0-9]+)\)} $timing -> missing]} {
        error "Could not verify internal endpoint coverage"
    }
    dict set metrics unconstrained_internal_endpoints $missing
    if {$missing != 0} {dict set metrics result FAIL}
    return $metrics
}

proc write_comparison {results} {
    global out
    set csv [file join $out comparison.csv]
    set f [open $csv w]
    puts $f "metric,A_position,B_reuse4,C_window_reuse4,delta_B_minus_A,delta_C_minus_B,delta_C_minus_A"
    foreach key {result fully_routed unconstrained_internal_endpoints WNS_ns TNS_ns WHS_ns THS_ns LUT FF DSP BRAM_tiles} {
        set row [list $key]
        foreach variant {A B C} {
            set value NA
            if {[dict exists $results $variant $key]} {set value [dict get $results $variant $key]}
            lappend row $value
        }
        lassign $row metric a b c
        foreach pair [list [list $a $b] [list $b $c] [list $a $c]] {
            lassign $pair before after
            set delta ""
            if {$key ni {result fully_routed} && $before ne "NA" && $after ne "NA"} {
                set delta [expr {$after - $before}]
                if {[string match *_ns $key]} {set delta [format %.3f $delta]}
            }
            lappend row $delta
        }
        puts $f [join $row ,]
    }
    close $f
}

::p8bc_ooc::progress $out "Vivado [version -short], part=$part, sys_clk=10 ns, runtime cfg_mode and shortcut"
set results {}
foreach variant {A B C} {
    set failed [catch {implement_tile $variant} metrics detail]
    if {[current_project -quiet] ne ""} {close_project}
    cd $work
    if {$failed} {
        puts stderr [dict get $detail -errorinfo]
        ::p8bc_ooc::progress $out "$variant ERROR: $metrics"
        set metrics [dict create result ERROR]
    } else {
        ::p8bc_ooc::progress $out "$variant [dict get $metrics result] WNS=[dict get $metrics WNS_ns] ns WHS=[dict get $metrics WHS_ns] ns"
    }
    dict set results $variant $metrics
}
write_comparison $results
::p8bc_ooc::progress $out "Finished: [file join $out comparison.csv]"
foreach variant {A B C} {
    if {[dict get $results $variant result] ne "PASS"} {error "$variant failed OOC checks. See $out"}
}
