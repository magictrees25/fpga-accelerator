# Run one continuous schedule on Smart ZYNQ SL, with one reset per case.
cd [file dirname [file normalize [info script]]]

proc check_ddr {} {
    set addresses {0x01000000 0x01200000 0x01400000 0x01406000}
    set patterns {0x5aa5a55a 0x13579bdf 0x2468ace0 0xf00f0ff0}
    foreach addr $addresses word $patterns {mwr -force $addr $word}
    foreach addr $addresses word $patterns {
        if {([mrd -force -value $addr] & 0xffffffff) != $word} {
            error "DDR readback failed at $addr"
        }
    }
    puts "DDR scratch readback PASS"
    set bytes [file size p9d_input.bin]
    if {$bytes != 2488832 || [file size p9d_expected.bin] != 25088} {
        error "Unexpected DDR tensor size"
    }
    mwr -force -bin -file p9d_input.bin 0x01000000 [expr {$bytes/4}]
    # The sentinel is outside the post-ReLU range. Unselected channels must retain it.
    mwr -force 0x01400000 0x80808080 6272
}

proc wait_for_report {target} {
    set deadline [expr {[clock milliseconds] + 300000}]
    set last -1
    while {1} {
        con
        after 500
        stop
        set header [mrd -value 0x20000 12]
        if {[llength $header] != 12} {error "Incomplete OCM report"}
        lassign $header state result requested completed
        if {$state == 0x50415353 || $state == 0x4641494c} {return $header}
        if {$state != 0x42555359 && $state != $target} {error "Unexpected OCM state $state"}
        if {$completed != $last} {
            puts "Completed $completed/$target Tiles"
            set last $completed
        }
        if {[clock milliseconds] >= $deadline} {error "ARM timed out after $completed/$target Tiles"}
    }
}

proc read_bytes {path} {
    set f [open $path rb]
    set bytes [read $f]
    close $f
    if {[string length $bytes] != 25088} {error "Incomplete tensor in $path"}
    binary scan $bytes c* values
    return $values
}

proc check_report {test target header} {
    lassign $header state result requested completed starts dones reads words valid tail valid_matches tail_matches
    puts [format "P9D %s state=0x%08X result=%d target=%d completed=%d starts=%d dones=%d reads=%d words=%d" \
        $test $state $result $requested $completed $starts $dones $reads $words]
    puts "ARM valid=$valid_matches/$valid tail=$tail_matches/$tail"
    if {$completed != $target} {error "ARM stopped before completing all Tiles"}
    set required [expr {$test eq "smoke" ? 784 : 25088}]
    set output "ddr_$test.bin"
    mrd -force -bin -file $output 0x01400000 6272
    set actual [read_bytes $output]
    set expected [read_bytes p9d_expected.bin]
    set csv [open "outputs_$test.csv" w]
    puts $csv "y,x,channel,expected_int8,actual_int8,match"
    set matched 0
    set untouched 0
    set index 0
    foreach value $actual reference $expected {
        set channel [expr {$index%512}]
        if {$test eq "smoke" && $channel >= 8 && $channel < 504} {
            if {$value == -128} {incr untouched}
        } else {
            set match [expr {$value == $reference}]
            incr matched $match
            puts $csv "[expr {$index/3584}],[expr {($index/512)%7}],$channel,$reference,$value,$match"
        }
        incr index
    }
    close $csv
    puts "DDR verified=$matched/$required untouched=$untouched"
    if {$state != 0x50415353 || $result != 0 || $requested != $target ||
        $starts != $target || $dones != $target || $reads != 128*$target ||
        $words != 27776*$target || $valid != $required || $tail != $reads-$required ||
        $valid_matches != $valid || $tail_matches != $tail || $matched != $required ||
        $untouched != 25088-$required} {
        error "P9D $test result mismatch"
    }
}

proc select_cpu {} {
    targets -set -nocase -filter {name =~ "*Cortex-A9*#0"} -timeout 5
}

proc run {test} {
    if {$test ni {smoke full}} {error "Select smoke or full"}
    set target [expr {$test eq "smoke" ? 8 : 256}]
    foreach file {p9d.bit p9d.elf ps7_init.tcl p9d_input.bin p9d_expected.bin} {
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
    fpga -file p9d.bit
    select_cpu
    puts "Initializing PS7 and PL clocks"
    uplevel #0 [list source ps7_init.tcl]
    # Bound the generated PLL and DDR polls so a failed training run can exit.
    proc ::mask_poll {addr mask} {
        for {set i 0} {$i < 200} {incr i} {
            if {[mrd -force -value $addr] & $mask} {return}
            after 5
        }
        error "PS7 initialization timed out at $addr (mask $mask)"
    }
    ps7_init
    ps7_post_config
    after 100
    puts [mrd -force 0xf8000910]
    puts [mrd -force 0xf8000240]
    puts [mrd -force 0xf8000900]
    puts [mrd -force 0xf8000170]
    puts "Loading Cortex-A9 program into OCM"
    dow p9d.elf
    puts [rrd pc]
    if {[mrd -value 0x10000] != 0xf10c00c0} {error "OCM entry instruction mismatch"}
    mwr 0x20000 0 12
    mwr 0x20000 $target
    if {[mrd -value 0x20000] != $target} {error "Cannot initialize the OCM report"}
    check_ddr
    puts "Reading AXI signature at 0x43C0001C"
    set signature [mrd -force -value 0x43c0001c]
    puts [format "P9D signature=0x%08X" $signature]
    if {$signature != 0x50394431} {error "Incorrect PL signature"}
    puts "Starting Cortex-A9 for $target Tiles"
    set header [wait_for_report $target]
    check_report $test $target $header
    puts "P9D $test PASS"
}
if {[catch {run [lindex $argv 0]} message details]} {
    puts stderr [dict get $details -errorinfo]
    catch {disconnect}
    exit 1
}
disconnect
exit 0
