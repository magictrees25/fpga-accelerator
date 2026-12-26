# Temporary JTAG run on a single XC7Z020 in JTAG boot mode.
cd [file dirname [file normalize [info script]]]

proc select_cpu {} {
    targets -set -nocase -filter {name =~ "*Cortex-A9*#0"} -timeout 5
}

proc check_report {} {
    set header [mrd -value 0x20000 8]
    if {[llength $header] != 8} {error "Incomplete report"}
    lassign $header state result matches polls reads timeout_result timeout_polls timeout_reads
    puts [format "OCM state=0x%08X result=%d matches=%d/128 polls=%d reads=%d" \
        $state $result $matches $polls $reads]
    puts "Timeout result=$timeout_result polls=$timeout_polls reads=$timeout_reads"
    if {$result != 0 || $reads != 128 || $polls < 1} {
        puts [rrd]
        error "Tile did not return 128 results"
    }
    set actual [mrd -value 0x20020 128]
    set f [open p9a_expected.mem r]
    set expected [split [string trim [read $f]] "\n"]
    close $f
    if {[llength $actual] != 128 || [llength $expected] != 128} {error "Wrong output length"}
    set f [open outputs.csv w]
    puts $f "row,column,channel,expected,actual,match"
    set index 0
    set verified 0
    foreach value $actual hex $expected {
        set reference [scan $hex %x]
        if {$reference >= 128} {incr reference -256}
        set value [expr {($value & 0x7fffffff) - ($value & 0x80000000)}]
        set match [expr {$value == $reference}]
        incr verified $match
        puts $f "[expr {$index / 32}],[expr {($index / 8) % 4}],[expr {$index % 8}],$reference,$value,$match"
        incr index
    }
    close $f
    puts "JTAG verified=$verified/128"
    if {$state != 0x50415353 || $matches != 128 || $verified != 128 ||
        $timeout_result != 1 || $timeout_polls != 32 || $timeout_reads != 0} {
        error "P9A check failed"
    }
}

proc run {} {
    foreach file {p9a.bit p9a.elf ps7_init.tcl p9a_expected.mem} {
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
    fpga -file p9a.bit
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
    dow p9a.elf
    puts [rrd pc]
    if {[mrd -value 0x10000] != 0xf10c00c0} {error "OCM entry instruction mismatch"}
    mwr 0x20000 0
    if {[mrd -value 0x20000] != 0} {error "Cannot initialize the OCM report"}
    puts "Reading AXI signature at 0x43C0001C"
    set signature [mrd -force -value 0x43c0001c]
    puts [format "P9A signature=0x%08X" $signature]
    if {$signature != 0x50394131} {error "Incorrect PL signature"}
    puts "Starting Cortex-A9"
    con
    after 500
    if {[catch {stop} why]} {
        puts [targets]
        error "Core did not halt. Power cycle the board before retrying. $why"
    }
    check_report
    puts "P9A HARDWARE PASS"
}

if {[catch {run} message details]} {
    puts stderr [dict get $details -errorinfo]
    catch {disconnect}
    exit 1
}
disconnect
exit 0
