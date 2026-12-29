# P8-G3 layer3.1.conv1 single-Tile comparison, Vivado 2023.2.
# From a fresh batch working directory:
# vivado -mode batch -notrace -source <repo>/verification/p8g3_layer31_ooc.tcl -tclargs <new-report-dir>
namespace eval ::p8g3_ooc {
    variable repo [file dirname [file dirname [file normalize [info script]]]]
    variable part xc7z020clg484-1
    variable xdc [file join $repo fpga_ai_accelerator fpga_ai_accelerator.srcs constrs_1 new fpga_system_top.xdc]
    variable tops {
        reuse_1x4 fpga_system_top_p8f_layer3_1_reuse4_tile
        reuse_2x2 fpga_system_top_p8g1_layer3_1_reuse2x2_tile
    }
    variable common_rtl {
        pkg_accelerator mac_unit systolic_array_p2 k_tile_controller_p2
        sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5
        conv_weight_bram_reader_p5_shared output_bram requant_branch_p8b
    }
}

proc ::p8g3_ooc::implement {out variant top} {
    variable repo
    variable part
    variable xdc
    variable common_rtl
    set dir [file join $out $variant]
    file mkdir $dir
    cd $dir

    foreach module [concat $common_rtl $top] {
        read_verilog -sv [file join $repo rtl $module.sv]
    }
    read_xdc $xdc
    set options [list -mode out_of_context -top $top -part $part \
                      -generic ACT_REUSE=1 -generic MASK_TAIL_CENTERS=1]
    ::p8bc_ooc::progress $out "$variant synth_design $options"
    synth_design {*}$options
    ::p8bc_ooc::check_clock
    ::p8bc_block_ooc::check_runtime_mode
    foreach input {cfg_valid_positions skip_wr_data skip_wr_addr skip_wr_en} {
        set ports [get_ports -quiet $input*]
        if {![llength $ports] || ![llength [all_fanout -flat -endpoints_only -from $ports]]} {
            error "$variant missing runtime input or internal fanout for $input"
        }
    }
    report_clocks -file [file join $dir clocks.rpt]
    report_utilization -file [file join $dir synth_utilization.rpt]

    opt_design
    ::p8bc_ooc::progress $out "$variant place_design"
    place_design
    ::p8bc_ooc::progress $out "$variant route_design"
    route_design
    write_checkpoint [file join $dir routed.dcp]

    # Use the same post-route checks and reports as P8-F.
    set metrics [::p8bc_ooc::routed_reports $dir]
    set timing [::p8bc_ooc::read_text [file join $dir routed_timing.rpt]]
    if {![regexp {checking unconstrained_internal_endpoints \(([0-9]+)\)} $timing -> missing]} {
        error "$variant missing internal endpoint coverage in routed_timing.rpt"
    }
    dict set metrics unconstrained_internal_endpoints $missing
    if {$missing != 0} {dict set metrics result FAIL}
    return $metrics
}

proc ::p8g3_ooc::write_comparison {out results} {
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

proc ::p8g3_ooc::run {report_dir} {
    variable repo
    variable part
    variable xdc
    variable tops
    variable common_rtl
    set out [file normalize $report_dir]
    set work [pwd]
    if {[file exists $out]} {error "Choose a new report directory: $out"}
    if {[current_project -quiet] ne ""} {error "Use a fresh Vivado batch process"}
    if {[llength [get_parts -quiet $part]] != 1} {error "Missing device $part"}
    if {![file isfile $xdc]} {error "Missing clock constraint: $xdc"}
    foreach module [concat $common_rtl [dict values $tops]] {
        set path [file join $repo rtl $module.sv]
        if {![file isfile $path]} {error "Missing RTL: $path"}
    }

    source [file join $repo verification p8bc_layer4_0_block_ooc.tcl]
    file mkdir $out
    ::p8bc_ooc::progress $out "P8-G3 Vivado [version -short], part=$part, sys_clk=10 ns, XDC=$xdc"
    set results {}
    dict for {variant top} $tops {
        set failed [catch {implement $out $variant $top} metrics detail]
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
    write_comparison $out $results
    ::p8bc_ooc::progress $out "Finished: [file join $out comparison.csv]"
    dict for {variant metrics} $results {
        if {[dict get $metrics result] ne "PASS"} {error "$variant failed OOC checks. See $out"}
    }
}

if {$argc != 1} {error "Expected one new report directory"}
::p8g3_ooc::run [lindex $argv 0]
