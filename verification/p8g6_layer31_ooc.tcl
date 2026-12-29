# P8-G6b. Invoke from a fresh Vivado batch directory with one new report path.
# -tclargs --check validates the inputs and prints the synthesis commands only.
namespace eval ::p8g6_ooc {
    variable repo [file dirname [file dirname [file normalize [info script]]]]
    variable part xc7z020clg484-1
    variable xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]
    variable top fpga_system_top_p8g6_layer31_shape_tile
    variable shapes {reuse_1x4 0 reuse_2x2 1}
    variable common_rtl {
        pkg_accelerator mac_unit systolic_array_p2 k_tile_controller_p2
        sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5
        conv_weight_bram_reader_p5_shared output_bram requant_branch_p8b
    }
}

source [file join $::p8g6_ooc::repo verification p8bc_layer4_0_block_ooc.tcl]

proc ::p8g6_ooc::sources {} {
    variable repo
    variable top
    variable common_rtl
    set files {}
    foreach module [concat $common_rtl $top] {
        lappend files [file join $repo rtl $module.sv]
    }
    return $files
}

proc ::p8g6_ooc::input_hashes {} {
    variable repo
    variable xdc
    set files [concat [sources] [list $xdc]]
    foreach path $files {
        if {![file isfile $path] || [file size $path] == 0} {
            error "Missing or empty G6b input: $path"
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

proc ::p8g6_ooc::synth_options {square} {
    variable top
    variable part
    return [list -mode out_of_context -top $top -part $part \
        -generic ACT_REUSE=1 -generic MASK_TAIL_CENTERS=1 -generic SQUARE=$square]
}

proc ::p8g6_ooc::save_text {path contents} {
    set fd [open $path w]
    puts $fd $contents
    close $fd
}

proc ::p8g6_ooc::check_ports {dir} {
    ::p8bc_block_ooc::check_runtime_mode
    set ports {}
    foreach port [lsort -dictionary [get_ports -quiet *]] {
        lappend ports "$port,[get_property DIRECTION $port]"
    }
    save_text [file join $dir ports.csv] "port,direction\n[join $ports \n]"

    # Preserve the runtime mask, shortcut and quantization inputs in both netlists.
    foreach {name width} {
        cfg_valid_positions 16 skip_wr_data 256 skip_wr_addr 4 skip_wr_en 1
        channel_bias 256 channel_multiplier 256
    } {
        set inputs [get_ports -quiet ${name}*]
        if {[llength $inputs] != $width || ![llength [all_fanout -flat -endpoints_only -from $inputs]]} {
            error "$name: expected $width input bits and internal fanout"
        }
    }
    return $ports
}

proc ::p8g6_ooc::check_routed {dir} {
    set metrics [::p8bc_ooc::routed_reports $dir]
    set timing [::p8bc_ooc::read_text [file join $dir routed_timing.rpt]]
    if {![regexp {checking unconstrained_internal_endpoints \(([0-9]+)\)} $timing -> missing]} {
        error "Missing unconstrained internal endpoint count in $dir"
    }
    dict set metrics unconstrained_internal_endpoints $missing

    # The shared checker covers setup and hold. Also require a constrained pulse-width check.
    set pattern {^[ \t]*WNS\(ns\)[ \t]+TNS\(ns\)[^\n]*WPWS\(ns\)[^\n]*\n[ \t-]+\n([^\n]+)}
    if {![regexp -line $pattern $timing -> row]} {
        error "Missing design timing summary in $dir"
    }
    lassign [lrange [regexp -all -inline {\S+} $row] 8 11] wpws tpws bad_pw total_pw
    foreach value [list $wpws $tpws $bad_pw $total_pw] {
        if {![string is double -strict $value]} {error "Incomplete pulse-width checks: $row"}
    }
    if {$missing != 0 || $wpws < 0 || $tpws != 0 || $bad_pw != 0 || $total_pw <= 0} {
        dict set metrics result FAIL
    }
    return $metrics
}

proc ::p8g6_ooc::implement {out variant square hashes} {
    variable xdc
    set dir [file join $out $variant]
    file mkdir $dir
    cd $dir
    set inputs [input_hashes]
    if {$inputs ne $hashes} {error "$variant: the RTL or XDC changed during the comparison"}
    save_text [file join $dir SHA256SUMS] $inputs

    set options [synth_options $square]
    set command [list synth_design {*}$options]
    save_text [file join $dir build.txt] "[version]\ngeneral.maxThreads=[get_param general.maxThreads]\nXDC=$xdc\n$command\nopt_design\nplace_design\nroute_design"
    ::p8bc_ooc::progress $out "$variant $command"
    foreach path [sources] {read_verilog -sv $path}
    read_xdc $xdc
    synth_design {*}$options
    ::p8bc_ooc::check_clock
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

proc ::p8g6_ooc::write_comparison {out results} {
    set csv [file join $out comparison.csv]
    set f [open $csv.tmp w]
    puts $f "metric,reuse_1x4,reuse_2x2,delta_2x2_minus_1x4"
    foreach key {result fully_routed unconstrained_internal_endpoints WNS_ns TNS_ns WHS_ns THS_ns LUT FF DSP BRAM_tiles} {
        set row [list $key]
        foreach variant {reuse_1x4 reuse_2x2} {
            set value NA
            if {[dict exists $results $variant $key]} {set value [dict get $results $variant $key]}
            lappend row $value
        }
        lassign $row metric before after
        set delta ""
        if {$key ni {result fully_routed} && $before ne "NA" && $after ne "NA"} {
            set delta [expr {$after - $before}]
            if {[string match *_ns $key]} {set delta [format %.3f $delta]}
        }
        puts $f [join [list $metric $before $after $delta] ,]
    }
    close $f
    file rename $csv.tmp $csv
}

proc ::p8g6_ooc::run {report_dir} {
    variable part
    variable shapes
    if {[current_project -quiet] ne ""} {error "Start a fresh Vivado batch process"}
    if {[version -short] ne "2023.2"} {error "P8-G6b requires Vivado 2023.2"}
    if {[llength [get_parts -quiet $part]] != 1} {error "Missing device $part"}
    set hashes [input_hashes]
    if {$report_dir eq "--check"} {
        puts "P8-G6b preflight: Vivado [version -short], part=$part, threads=[get_param general.maxThreads]"
        puts $hashes
        dict for {variant square} $shapes {
            puts "$variant synth_design [synth_options $square]"
        }
        return
    }

    set out [file normalize $report_dir]
    set work [pwd]
    if {[file exists $out]} {error "Choose a new report directory: $out"}
    file mkdir $out
    ::p8bc_ooc::progress $out "P8-G6b Vivado [version -short], part=$part, sys_clk=10 ns"
    set results {}
    dict for {variant square} $shapes {
        set failed [catch {implement $out $variant $square $hashes} metrics detail]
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

    # Compare the synthesized interfaces, regardless of whether timing passed.
    if {[dict exists $results reuse_1x4 ports] && [dict exists $results reuse_2x2 ports]} {
        if {[dict get $results reuse_1x4 ports] ne [dict get $results reuse_2x2 ports]} {
            ::p8bc_ooc::progress $out "FAIL: synthesized port lists differ"
            dict set results reuse_1x4 result FAIL
            dict set results reuse_2x2 result FAIL
        } else {
            ::p8bc_ooc::progress $out "Both synthesized port lists match."
        }
    }
    write_comparison $out $results
    ::p8bc_ooc::progress $out "Finished: [file join $out comparison.csv]"
    dict for {variant metrics} $results {
        if {[dict get $metrics result] ne "PASS"} {error "$variant failed OOC checks. See $out"}
    }
}

if {$argc != 1} {error "Expected one new report directory or --check"}
::p8g6_ooc::run [lindex $argv 0]
