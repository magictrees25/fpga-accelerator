# Single JTAG load. The ARM runs both inputs without reprogramming or resetting PL.
cd [file dirname [file normalize [info script]]]

proc check_ddr {} {
    set addresses {0x01000000 0x01010000 0x01100000 0x01110000}
    set patterns {0x5aa5a55a 0x13579bdf 0x2468ace0 0xf00f0ff0}
    foreach addr $addresses word $patterns {mwr -force $addr $word}
    foreach addr $addresses word $patterns {
        if {([mrd -force -value $addr] & 0xffffffff) != $word} {
            error "DDR readback failed at $addr"
        }
    }
    puts "DDR scratch readback PASS"
    set bytes [file size p9c_input.bin]
    if {$bytes != 87616} {error "Unexpected DDR input length"}
    # XSDB 2023.2 expects an explicit count of 32-bit words in binary mode.
    mwr -force -bin -file p9c_input.bin 0x01000000 [expr {$bytes / 4}]
    mwr -force 0x01100000 0xffffffff 64
}

proc check_report {} {
    set header [mrd -value 0x20000 10]
    if {[llength $header] != 10} {error "Incomplete OCM report"}
    lassign $header state result completed starts dones reads words_a words_b match_a match_b
    puts [format "OCM state=0x%08X result=%d completed=%d starts=%d dones=%d reads=%d" \
        $state $result $completed $starts $dones $reads]
    puts "ARM A: words=$words_a matches=$match_a/128"
    puts "ARM B: words=$words_b matches=$match_b/128"
    if {$completed != 2} {error "ARM stopped before both outputs were written to DDR"}
    set words [mrd -force -value 0x01100000 64]
    if {[llength $words] != 64} {error "Incomplete DDR output"}
    set f [open p9c_expected.csv r]
    set reference [split [string trim [read $f]] "\n"]
    close $f
    if {[llength $reference] != 257} {error "Expected 256 reference rows"}

    set csv [open outputs_p9c.csv w]
    puts $csv "case,y,x,channel,expected_int8,actual_int8,match"
    set matched 0
    set changed 0
    set scores {}
    for {set i 0} {$i < 256} {incr i} {
        set row [lindex $reference [expr {$i+1}]]
        set expected [lindex [split $row ,] 4]
        set value [expr {([lindex $words [expr {$i/4}]] >> (8*($i%4))) & 255}]
        if {$value >= 128} {incr value -256}
        set match [expr {$value == $expected}]
        incr matched $match
        if {$i >= 128 && $value != [lindex $scores [expr {$i-128}]]} {incr changed}
        lappend scores $value
        puts $csv "$row,$value,$match"
    }
    close $csv
    puts "DDR verified=$matched/256 changed=$changed/128"
    if {$state != 0x50415353 || $result != 0 || $starts != 2 || $dones != 2 ||
        $reads != 256 || $words_a != 27776 || $words_b != 27776 ||
        $match_a != 128 || $match_b != 128 || $matched != 256 || $changed == 0} {
        error "P9C result mismatch"
    }
}

proc select_cpu {} {
    targets -set -nocase -filter {name =~ "*Cortex-A9*#0"} -timeout 5
}

proc run {} {
    foreach file {p9c.bit p9c.elf ps7_init.tcl p9c_input.bin p9c_expected.csv} {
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
    fpga -file p9c.bit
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
    dow p9c.elf
    puts [rrd pc]
    if {[mrd -value 0x10000] != 0xf10c00c0} {error "OCM entry instruction mismatch"}
    mwr 0x20000 0
    if {[mrd -value 0x20000] != 0} {error "Cannot initialize the OCM report"}
    check_ddr
    puts "Reading AXI signature at 0x43C0001C"
    set signature [mrd -force -value 0x43c0001c]
    puts [format "P9C signature=0x%08X" $signature]
    if {$signature != 0x50394331} {error "Incorrect PL signature"}
    puts "Starting Cortex-A9"
    con
    after 1000
    if {[catch {stop} why]} {
        puts [targets]
        error "Core did not halt. Power cycle the board before retrying. $why"
    }
    check_report
    puts "P9C HARDWARE PASS"
}

if {[catch {run} message details]} {
    puts stderr [dict get $details -errorinfo]
    catch {disconnect}
    exit 1
}
disconnect
exit 0
