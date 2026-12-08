# Vivado Tcl Console:
#   source <repo>/verification/p8bc_layer4_0_conv2_ooc.tcl
#   set ooc_dir [p8bc_ooc::start]
#   p8bc_ooc::status $ooc_dir
namespace eval p8bc_ooc {
    variable script [file normalize [info script]]
    variable repo [file dirname [file dirname $script]]
    variable part xc7a100tcsg324-1
}

proc p8bc_ooc::read_text {path} {
    set f [open $path r]
    set text [read $f]
    close $f
    return $text
}

proc p8bc_ooc::progress {out message} {
    set f [open [file join $out progress.log] a]
    puts $f $message
    close $f
    puts $message
}

# All implementation work runs in a child batch process. Its CWD, journal,
# design context and checkpoints are independent of the interactive project.
proc p8bc_ooc::start {} {
    variable script
    variable repo
    set exe [file join $::env(XILINX_VIVADO) bin vivado.bat]
    set stamp [clock format [clock seconds] -format {%Y%m%d_%H%M%S}]
    set out [file join $repo reports P8BC_conv2_ooc_${stamp}_[pid]]
    if {[file exists $out]} {append out _ [clock clicks]}
    file mkdir $out
    progress $out "Launching Vivado OOC comparison in $out"
    set old_dir [pwd]
    cd $out
    set rc [catch {
        exec $exe -mode batch -notrace -log vivado.log -journal vivado.jou \
            -source $script -tclargs p8bc_worker $out > console.log 2>@1 &
    } child opts]
    cd $old_dir
    if {$rc} {
        progress $out "Launch failed: $child"
        return -options $opts $child
    }
    puts "Batch PID $child. Use p8bc_ooc::status with the returned directory."
    return $out
}

proc p8bc_ooc::status {out} {
    puts [string trimright [read_text [file join $out progress.log]]]
    set csv [file join $out comparison.csv]
    if {[file isfile $csv]} {puts [string trimright [read_text $csv]]}
    puts "Vivado output: [file join $out console.log]"
}

proc p8bc_ooc::read_design {variant} {
    variable repo
    set rtl [file join $repo rtl]
    foreach mod {pkg_accelerator mac_unit systolic_array_p2 k_tile_controller_p2
                 sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5
                 conv_weight_bram_reader_p5_shared output_bram requant_branch_p8b} {
        read_verilog -sv [file join $rtl $mod.sv]
    }
    switch -- $variant {
        p8b_conv2 {
            set top p8b_layer4_0_conv2_ooc_top
            read_verilog -sv [file join $rtl requant_branch_p7b.sv]
            read_verilog -sv [file join $rtl fpga_system_top_p7g_layer4_0_tile.sv]
            read_verilog -sv [file join $repo verification $top.sv]
        }
        reuse4 {
            set top fpga_system_top_p8c_layer4_0_conv2_reuse4
            read_verilog -sv [file join $rtl $top.sv]
        }
        default {error "Unknown OOC variant $variant"}
    }
    read_xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]
    return $top
}

proc p8bc_ooc::check_clock {} {
    set clk [get_clocks -quiet sys_clk]
    if {[llength $clk] != 1 || abs([get_property PERIOD $clk] - 10.0) > 0.001} {
        error "Expected a 10 ns sys_clk on the tile"
    }
}

# Vivado 2023.2 Artix-7 utilization table, column 'Used'.
proc p8bc_ooc::used {table label} {
    foreach line [split $table "\n"] {
        set cells [split $line |]
        if {[string trim [lindex $cells 1]] eq $label} {
            set value [string trim [lindex $cells 2]]
            if {[string is double -strict $value]} {return $value}
        }
    }
    error "Missing utilization value for $label"
}

proc p8bc_ooc::routed_reports {dir} {
    check_clock
    report_route_status -file [file join $dir route_status.rpt]
    set complete [report_route_status -boolean_check ROUTED_FULLY]
    set errors [report_route_status -boolean_check ERRORS_IN_ROUTES]
    set util_file [file join $dir routed_utilization.rpt]
    set timing_file [file join $dir routed_timing.rpt]
    report_utilization -file $util_file
    report_timing_summary -delay_type min_max -report_unconstrained -file $timing_file
    report_timing -delay_type max -max_paths 10 -file [file join $dir setup_paths.rpt]
    report_timing -delay_type min -max_paths 10 -file [file join $dir hold_paths.rpt]

    # Match the global Design Timing Summary table, before the clock group tables.
    set pattern {^[ \t]*WNS\(ns\)[ \t]+TNS\(ns\)[^\n]*WHS\(ns\)[^\n]*\n[ \t-]+\n([^\n]+)}
    if {![regexp -line $pattern [read_text $timing_file] -> row]} {
        error "Design Timing Summary not found in $timing_file"
    }
    lassign [regexp -all -inline {\S+} $row] wns tns bad_s n_s whs ths bad_h n_h wpws tpws bad_pw n_pw
    foreach v [list $wns $tns $bad_s $n_s $whs $ths $bad_h $n_h $bad_pw] {
        if {![string is double -strict $v]} {error "Incomplete timing coverage in $timing_file: $row"}
    }
    if {$n_s <= 0 || $n_h <= 0} {error "Missing constrained setup/hold endpoints in $timing_file"}
    set routed [expr {$complete && !$errors}]
    set pass [expr {$routed && $wns >= 0 && $whs >= 0 && $tns == 0 && $ths == 0 &&
                    $bad_s == 0 && $bad_h == 0 && $bad_pw == 0}]
    set util [read_text $util_file]
    return [dict create result [expr {$pass ? "PASS" : "FAIL"}] fully_routed $routed \
        WNS_ns $wns TNS_ns $tns WHS_ns $whs THS_ns $ths LUT [used $util {Slice LUTs}] \
        FF [used $util {Register as Flip Flop}] DSP [used $util DSPs] BRAM_tiles [used $util {Block RAM Tile}]]
}

proc p8bc_ooc::implement {variant out} {
    variable part
    set dir [file join $out $variant]
    file mkdir $dir
    cd $dir
    set top [read_design $variant]
    progress $out "$variant synth_design -mode out_of_context ($top, $part)"
    synth_design -mode out_of_context -top $top -part $part
    check_clock
    report_clocks -file [file join $dir clocks.rpt]
    report_utilization -file [file join $dir synth_utilization.rpt]
    write_checkpoint [file join $dir synthesized.dcp]
    opt_design
    progress $out "$variant place_design"
    place_design
    progress $out "$variant route_design"
    route_design
    write_checkpoint [file join $dir routed.dcp]
    return [routed_reports $dir]
}

proc p8bc_ooc::write_comparison {out a b} {
    set csv [file join $out comparison.csv]
    set f [open $csv.tmp w]
    puts $f "metric,p8b_conv2,reuse4,delta_reuse4_minus_p8b"
    foreach key {result fully_routed WNS_ns TNS_ns WHS_ns THS_ns LUT FF DSP BRAM_tiles} {
        set av "NA"
        set bv "NA"
        if {[dict exists $a $key]} {set av [dict get $a $key]}
        if {[dict exists $b $key]} {set bv [dict get $b $key]}
        set delta ""
        if {$key ni {result fully_routed} && $av ne "NA" && $bv ne "NA"} {
            if {[string match *_ns $key]} {set delta [format %.3f [expr {$bv-$av}]]} else {set delta [expr {$bv-$av}]}
        }
        puts $f [join [list $key $av $bv $delta] ,]
    }
    close $f
    file rename $csv.tmp $csv
}

proc p8bc_ooc::compare {out} {
    variable part
    progress $out "Vivado [version -short], part=$part, internal sys_clk=10 ns"
    foreach variant {p8b_conv2 reuse4} {
        set rc [catch {implement $variant $out} metrics]
        if {[current_project -quiet] ne ""} {close_project}
        cd $out
        if {$rc} {
            progress $out "$variant ERROR: $metrics"
            set metrics [dict create result ERROR]
        } else {
            progress $out "$variant [dict get $metrics result]   WNS=[dict get $metrics WNS_ns] ns   WHS=[dict get $metrics WHS_ns] ns"
        }
        dict set both $variant $metrics
    }
    write_comparison $out [dict get $both p8b_conv2] [dict get $both reuse4]
    progress $out "Finished: [file join $out comparison.csv]"
    if {[dict get $both p8b_conv2 result] ne "PASS" || [dict get $both reuse4 result] ne "PASS"} {
        error "OOC comparison completed with a failing implementation or timing check. See $out"
    }
}

if {[info exists ::argv] && [llength $::argv] == 2 && [lindex $::argv 0] eq "p8bc_worker"} {
    p8bc_ooc::compare [file normalize [lindex $::argv 1]]
}
