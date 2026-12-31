# P8-G12. Source in the Vivado Tcl Console, then call ::p8g12_ooc::start.
# Batch preflight: -tclargs --check. The OOC worker runs in a separate process.
namespace eval ::p8g12_ooc {
    variable repo [file dirname [file dirname [file normalize [info script]]]]
    variable part xc7z020clg484-1
    variable xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]
    variable top fpga_system_top_p8g9_layer31_shape_tile
    # SKIP_EMPTY_GROUP, SKIP_EMPTY_COMPUTE, SKIP_EMPTY_OUTPUT
    variable variants {B 000 C 100 D 110 E 111}
    variable script [file normalize [info script]]
    variable g6b [file join $repo reports p8g6_layer31_ooc_20261229_233551_183 reuse_2x2]
    variable common_rtl {
        pkg_accelerator mac_unit systolic_array_p2 k_tile_controller_p2
        sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5
        conv_weight_bram_reader_p5_shared output_bram requant_branch_p8b
    }
}

source [file join $::p8g12_ooc::repo verification p8bc_layer4_0_block_ooc.tcl]

proc ::p8g12_ooc::sources {} {
    variable repo
    variable top
    variable common_rtl
    set files {}
    foreach module [concat $common_rtl $top] {
        lappend files [file join $repo rtl $module.sv]
    }
    return $files
}

proc ::p8g12_ooc::input_hashes {} {
    variable repo
    variable xdc
    set files [concat [sources] [list $xdc]]
    foreach path $files {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty G12 input: $path"
        }
    }
    # Isolate Python from Vivado's bundled PYTHONHOME and PYTHONPATH.
    return [exec python -I -B -c {
from hashlib import sha256
from pathlib import Path
import sys
root = Path(sys.argv[1])
for name in sys.argv[2:]:
    path = Path(name)
    print(sha256(path.read_bytes()).hexdigest(), "", path.relative_to(root).as_posix())
    } $repo {*}$files]
}

proc ::p8g12_ooc::synth_options {flags} {
    variable top
    variable part
    lassign [split $flags ""] skip_load skip_k skip_output
    return [list -mode out_of_context -top $top -part $part \
        -generic ACT_REUSE=1 -generic MASK_TAIL_CENTERS=1 -generic SQUARE=1 \
        -generic SKIP_EMPTY_GROUP=$skip_load -generic SKIP_EMPTY_COMPUTE=$skip_k \
        -generic SKIP_EMPTY_OUTPUT=$skip_output]
}

proc ::p8g12_ooc::preflight {} {
    variable part
    variable variants
    variable g6b
    if {[current_project -quiet] ne ""} {error "Start a fresh Vivado batch process"}
    if {[version -short] ne "2023.2"} {error "P8-G12 requires Vivado 2023.2"}
    if {[llength [get_parts -quiet $part]] != 1} {error "Missing device $part"}
    set_param general.maxThreads 2
    set hashes [input_hashes]
    # Check the common RTL and XDC against the archived G6b 2x2 run.
    # The G9 top replaces the G6 top and is hashed separately in every variant.
    set reference [file join $g6b SHA256SUMS]
    if {[file isfile $reference]} {
        set old [split [string trim [::p8bc_ooc::read_text $reference]] "\n"]
        set matched 0
        foreach line [split $hashes "\n"] {
            if {[string match *fpga_system_top_p8g9_layer31_shape_tile.sv $line]} {continue}
            if {$line ni $old} {error "G6b common input mismatch: $line"}
            incr matched
        }
        puts "P8-G12: $matched common RTL/XDC hashes match G6b."
    }
    puts "P8-G12 Vivado [version -short] part=$part threads=[get_param general.maxThreads] sys_clk=10.000 ns"
    puts $hashes
    dict for {variant flags} $variants {
        puts "$variant ($flags) synth_design [synth_options $flags]"
    }
    return $hashes
}

proc ::p8g12_ooc::save_text {path contents} {
    set fd [open $path w]
    puts $fd $contents
    close $fd
}

proc ::p8g12_ooc::check_ports {dir} {
    ::p8bc_block_ooc::check_runtime_mode
    set ports {}
    foreach port [lsort -dictionary [get_ports -quiet *]] {
        lappend ports "$port,[get_property DIRECTION $port]"
    }
    save_text [file join $dir ports.csv] "port,direction\n[join $ports \n]"

    # Keep all runtime inputs on the same external interface in all four netlists.
    foreach {name width} {
        cfg_valid_positions 16 skip_wr_data 256 skip_wr_addr 4 skip_wr_en 1
        channel_bias 256 channel_multiplier 256
    } {
        set inputs [get_ports -quiet ${name}*]
        if {[llength $inputs] != $width || ![llength [all_fanout -flat -endpoints_only -from $inputs]]} {
            error "$name: expected $width input bits and internal fanout"
        }
    }
    if {[llength [get_ports -quiet -filter {DIRECTION == IN}]] != 921 ||
        [llength [get_ports -quiet -filter {DIRECTION == OUT}]] != 46} {
        error "Expected the G6b interface of 921 input and 46 output bits"
    }
    return $ports
}

proc ::p8g12_ooc::check_routed {dir} {
    # Reuse the G6b route, setup/hold and total utilization checks.
    set metrics [::p8bc_ooc::routed_reports $dir]
    set timing [::p8bc_ooc::read_text [file join $dir routed_timing.rpt]]
    foreach name {no_clock unconstrained_internal_endpoints no_input_delay no_output_delay} {
        if {![regexp [format {checking %s \(([0-9]+)\)} $name] $timing -> count]} {
            error "Missing timing coverage count: $name"
        }
        dict set metrics $name $count
    }
    set pattern {^[ \t]*WNS\(ns\)[ \t]+TNS\(ns\)[^\n]*WPWS\(ns\)[^\n]*\n[ \t-]+\n([^\n]+)}
    if {![regexp -line $pattern $timing -> row]} {error "Missing design timing summary in $dir"}
    set fields [regexp -all -inline {\S+} $row]
    lassign $fields wns tns bad_s total_s whs ths bad_h total_h wpws tpws bad_pw total_pw
    foreach value [list $wpws $tpws $bad_pw $total_pw] {
        if {![string is double -strict $value]} {error "Incomplete pulse-width checks: $row"}
    }
    foreach {key value} [list WPWS_ns $wpws TPWS_ns $tpws setup_failed $bad_s setup_total $total_s \
                              hold_failed $bad_h hold_total $total_h pulse_failed $bad_pw pulse_total $total_pw] {
        dict set metrics $key $value
    }
    if {[dict get $metrics no_clock] != 0 || [dict get $metrics unconstrained_internal_endpoints] != 0 ||
        $wpws < 0 || $tpws != 0 || $bad_pw != 0 || $total_pw <= 0} {
        dict set metrics result FAIL
    }

    set util [::p8bc_ooc::read_text [file join $dir routed_utilization.rpt]]
    foreach {key label} {LUT_logic {LUT as Logic} LUT_memory {LUT as Memory} \
                         RAMB36E1 {RAMB36E1 only} RAMB18E1 {RAMB18E1 only}} {
        dict set metrics $key [::p8bc_ooc::used $util $label]
    }
    set route [::p8bc_ooc::read_text [file join $dir route_status.rpt]]
    foreach {key label} {routable_nets {routable nets} routed_nets {fully routed nets} \
                         route_errors {nets with routing errors}} {
        if {![regexp [format {# of %s\.*[ \t]*:[ \t]*([0-9]+)} $label] $route -> count]} {
            error "Missing route status count: $label"
        }
        dict set metrics $key $count
    }
    if {[dict get $metrics route_errors] != 0 ||
        [dict get $metrics routable_nets] != [dict get $metrics routed_nets]} {
        dict set metrics result FAIL
    }
    set drc [::p8bc_ooc::read_text [file join $dir routed_drc.rpt]]
    if {![regexp {Violations found:[ \t]*([0-9]+)} $drc -> violations]} {
        error "Missing DRC summary in $dir"
    }
    dict set metrics DRC_violations $violations
    if {[regexp -nocase -line {^\|[^|]*\|[ \t]*(Critical Warning|Error)[ \t]*\|} $drc]} {
        dict set metrics result FAIL
    }
    return $metrics
}

proc ::p8g12_ooc::read_inputs {} {
    variable xdc
    foreach path [sources] {read_verilog -sv $path}
    read_xdc $xdc
}

proc ::p8g12_ooc::implement {out variant flags hashes} {
    variable xdc
    variable part
    set dir [file join $out $variant]
    file mkdir $dir
    cd $dir
    if {[current_project -quiet] ne ""} {error "Previous design context is still open"}
    if {[input_hashes] ne $hashes} {error "$variant: the RTL or XDC changed during the comparison"}
    save_text [file join $dir SHA256SUMS] $hashes
    set options [synth_options $flags]
    set command [list synth_design {*}$options]
    save_text [file join $dir build.txt] "[version]\ngeneral.maxThreads=[get_param general.maxThreads]\nXDC=$xdc\n$command\nopt_design\nplace_design\nroute_design"
    ::p8bc_ooc::progress $out "$variant ($flags) $command"
    read_inputs
    synth_design {*}$options
    ::p8bc_ooc::check_clock
    if {[llength [get_clocks -quiet *]] != 1 || [get_property PART [current_design]] ne $part} {
        error "$variant: unexpected clock count or part"
    }
    set ports [check_ports $dir]
    report_clocks -file [file join $dir clocks.rpt]
    report_utilization -file [file join $dir synth_utilization.rpt]
    report_utilization -hierarchical -file [file join $dir synth_hierarchy.rpt]

    opt_design
    ::p8bc_ooc::progress $out "$variant place_design"
    place_design
    ::p8bc_ooc::progress $out "$variant route_design"
    route_design
    write_checkpoint [file join $dir routed.dcp]
    report_utilization -hierarchical -file [file join $dir routed_hierarchy.rpt]
    report_drc -file [file join $dir routed_drc.rpt]
    set metrics [check_routed $dir]
    dict set metrics ports $ports
    return $metrics
}

proc ::p8g12_ooc::write_comparison {out results} {
    variable variants
    set csv [file join $out comparison.csv]
    set f [open $csv.tmp w]
    puts $f "metric,B,C,D,E,delta_C_minus_B,delta_D_minus_C,delta_E_minus_D,delta_D_minus_B,delta_E_minus_B"
    puts $f "flags,000,100,110,111,,,,,"
    foreach key {result fully_routed no_clock unconstrained_internal_endpoints no_input_delay no_output_delay
                 WNS_ns TNS_ns WHS_ns THS_ns WPWS_ns TPWS_ns setup_failed setup_total hold_failed hold_total
                 pulse_failed pulse_total routable_nets routed_nets route_errors DRC_violations
                 LUT LUT_logic LUT_memory FF DSP BRAM_tiles RAMB36E1 RAMB18E1} {
        set row [list $key]
        foreach v [dict keys $variants] {
            set value NA
            if {[dict exists $results $v $key]} {set value [dict get $results $v $key]}
            lappend row $value
        }
        foreach {before after} {B C C D D E B D B E} {
            set delta ""
            if {$key ni {result fully_routed} && [dict exists $results $before $key] &&
                [dict exists $results $after $key]} {
                set delta [expr {[dict get $results $after $key] - [dict get $results $before $key]}]
                if {[string match *_ns $key]} {set delta [format %.3f $delta]}
            }
            lappend row $delta
        }
        puts $f [join $row ,]
    }
    close $f
    file rename $csv.tmp $csv
}

proc ::p8g12_ooc::run {report_dir} {
    variable part
    variable variants
    set out [file normalize $report_dir]
    set work [pwd]
    if {[file exists $out]} {error "Choose a new report directory: $out"}
    file mkdir $out
    ::p8bc_ooc::progress $out "P8-G12 Vivado [version -short], part=$part, sys_clk=10 ns, work=$work"
    set hashes [preflight]
    set results {}
    dict for {variant flags} $variants {
        set failed [catch {implement $out $variant $flags $hashes} metrics detail]
        if {[current_project -quiet] ne ""} {close_project}
        cd $work
        if {$failed} {
            set trace [dict get $detail -errorinfo]
            puts stderr $trace
            save_text [file join $out ${variant}_error.log] $trace
            ::p8bc_ooc::progress $out "$variant ERROR: $metrics"
            set metrics [dict create result ERROR]
        } else {
            ::p8bc_ooc::progress $out "$variant [dict get $metrics result] WNS=[dict get $metrics WNS_ns] ns WHS=[dict get $metrics WHS_ns] ns"
        }
        dict set results $variant $metrics
    }
    set reference [dict get $results B]
    foreach variant {C D E} {
        if {[dict exists $reference ports] && [dict exists $results $variant ports] &&
            [dict get $reference ports] ne [dict get $results $variant ports]} {
            ::p8bc_ooc::progress $out "FAIL: B and $variant port lists differ"
            dict set results B result FAIL
            dict set results $variant result FAIL
        }
    }
    write_comparison $out $results
    ::p8bc_ooc::progress $out "Finished: [file join $out comparison.csv]"
    set failed {}
    dict for {variant metrics} $results {
        if {[dict get $metrics result] ne "PASS"} {lappend failed $variant}
    }
    if {[llength $failed]} {
        ::p8bc_ooc::progress $out "P8-G12 failed checks: $failed"
        error "P8-G12 failed checks: $failed. See $out"
    }
    ::p8bc_ooc::progress $out "PASS: P8-G12 B/C/D/E OOC internal timing at 100 MHz"
}

# The GUI only starts the worker. All design operations run in an isolated batch session.
proc ::p8g12_ooc::start {} {
    variable script
    variable repo
    set exe [file join $::env(XILINX_VIVADO) bin vivado.bat]
    set stamp [clock format [clock seconds] -format %Y%m%d_%H%M%S]_[pid]
    set work [file join $repo verification_results g12_ooc_batch_$stamp]
    set out [file join $repo reports p8g12_layer31_ooc_$stamp]
    if {[file exists $work] || [file exists $out]} {error "Run directory already exists: $stamp"}
    file mkdir $work
    set old [pwd]
    cd $work
    set rc [catch {
        exec $exe -mode batch -notrace -log vivado.log -journal vivado.jou \
            -source $script -tclargs --worker $out > console.log 2>@1 &
    } child opts]
    cd $old
    if {$rc} {return -options $opts $child}
    puts "P8-G12 batch PID $child. Results: $out"
    puts "Vivado log: [file join $work vivado.log]"
    return $out
}

proc ::p8g12_ooc::status {out} {
    set progress [file join $out progress.log]
    if {[file isfile $progress]} {
        puts [string trimright [::p8bc_ooc::read_text $progress]]
    } else {
        puts "Waiting for P8-G12 batch startup: $out"
    }
    set csv [file join $out comparison.csv]
    if {[file isfile $csv]} {puts [string trimright [::p8bc_ooc::read_text $csv]]}
}

if {[info exists ::argv] && $::argv eq {--check}} {
    ::p8g12_ooc::preflight
} elseif {[info exists ::argv] && [llength $::argv] == 2 && [lindex $::argv 0] eq "--worker"} {
    ::p8g12_ooc::run [lindex $::argv 1]
}
