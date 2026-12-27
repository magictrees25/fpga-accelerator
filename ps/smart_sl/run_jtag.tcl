# Temporary JTAG run on a single XC7Z020 in JTAG boot mode.
cd [file dirname [file normalize [info script]]]

proc select_cpu {} {
    targets -set -nocase -filter {name =~ "*Cortex-A9*#0"} -timeout 5
}

proc check_report {test} {
    set header [mrd -value 0x20000 16]
    if {[llength $header] != 16} {error "Incomplete OCM header"}
    lassign $header state result starts dones completed reads valid tail
    puts [format "P9B %s state=0x%08X result=%d starts=%d dones=%d completed=%d reads=%d" \
        $test $state $result $starts $dones $completed $reads]
    puts "ARM matched valid=$valid tail=$tail"
    if {$completed < 0 || $completed > 8 || $starts < 0 || $starts > 8} {
        error "Invalid core counters"
    }
    set polls [lrange $header 8 15]
    for {set i 0} {$i < $starts} {incr i} {
        puts "Tile [expr {$i+1}] polls=[lindex $polls $i]"
    }

    # Only completed jobs have valid output. The timeout case exports Tile 1 alone.
    set f [open p9b_expected.csv r]
    set reference [split [string trim [read $f]] "\n"]
    close $f
    if {[llength $reference] != 1025} {error "Expected 1024 reference rows"}
    set actual {}
    for {set tile 0} {$tile < $completed} {incr tile} {
        set words [mrd -value [expr {0x20040 + $tile*512}] 128]
        if {[llength $words] != 128} {error "Incomplete Tile output"}
        lappend actual {*}$words
    }
    set csv [open outputs_$test.csv w]
    puts $csv "tile,y,x,channel,valid,expected_int8,actual_int8,match"
    set matched 0
    set index 0
    foreach word $actual {
        incr index
        set row [lindex $reference $index]
        set expected [lindex [split $row ,] 5]
        set value [expr {($word & 0x7fffffff) - ($word & 0x80000000)}]
        set match [expr {$value == $expected}]
        incr matched $match
        puts $csv "$row,$value,$match"
    }
    close $csv
    puts "JTAG verified=$matched/$index"
    if {$state != 0x50415353 || $matched != $index || $reads != $index ||
        $dones != $completed || $valid + $tail != $index} {
        error "P9B result mismatch"
    }
    if {$test eq "timeout"} {
        if {$result != 1 || $starts != 2 || $completed != 1 || $reads != 128 ||
            [lindex $polls 1] != 32 || $valid != 128 || $tail != 0} {
            error "Unexpected second-Tile timeout report"
        }
        puts "Tile 2 timeout polls=32 reads=0"
    } elseif {$result != 0 || $starts != 8 || $completed != 8 || $reads != 1024 ||
              $valid != 784 || $tail != 240} {
        error "Unexpected eight-Tile report"
    }
}

proc run {test} {
    if {$test ni {normal timeout}} {error "Select normal or timeout"}
    foreach file {p9b.bit p9b.elf ps7_init.tcl p9b_expected.csv} {
        if {![file isfile $file]} {error "Missing $file"}
    }
    connect
    puts [targets]
    targets -set -nocase -filter {name =~ "xc7z020*"} -timeout 5
    targets -set -filter {name == "APU"} -timeout 5
    set version [mrd -force -value 0xf8007080]
    if {!$version} {error "PS registers are inaccessible. Power cycle the board before retrying."}
    puts [format "PS silicon ID=0x%08X" $version]
    set mode [mrd -force -value 0xf800025c]
    if {($mode & 15) != 0} {error "Select JTAG boot mode and power cycle the board"}
    select_cpu
    puts "JTAG boot confirmed. Resetting system."
    rst -system
    after 1000
    select_cpu
    rst -processor
    puts "Programming XC7Z020"
    targets -set -nocase -filter {name =~ "xc7z020*"} -timeout 5
    fpga -file p9b.bit
    select_cpu
    puts "Initializing PS7 and PL clocks"
    uplevel #0 [list source ps7_init.tcl]
    ps7_init
    ps7_post_config
    after 100
    puts [mrd -force 0xf8000910]
    puts [mrd -force 0xf8000240]
    puts [mrd -force 0xf8000900]
    puts [mrd -force 0xf8000170]
    puts "Loading Cortex-A9 program into OCM"
    dow p9b.elf
    puts [rrd pc]
    if {[mrd -value 0x10000] != 0xf10c00c0} {error "OCM entry instruction mismatch"}
    set stall_at [expr {$test eq "timeout" ? 2 : 0}]
    mwr 0x20000 $stall_at
    if {[mrd -value 0x20000] != $stall_at} {error "Cannot initialize the OCM report"}
    puts "Reading AXI signature at 0x43C0001C"
    set signature [mrd -force -value 0x43c0001c]
    puts [format "P9B signature=0x%08X" $signature]
    if {$signature != 0x50394231} {error "Incorrect PL signature"}
    puts "Starting Cortex-A9"
    con
    after 500
    if {[catch {stop} why]} {
        puts [targets]
        error "Core did not halt. Power cycle the board before retrying. $why"
    }
    check_report $test
    puts "P9B $test PASS"
}

if {[catch {run [lindex $argv 0]} message details]} {
    puts stderr [dict get $details -errorinfo]
    catch {disconnect}
    exit 1
}
disconnect
exit 0
