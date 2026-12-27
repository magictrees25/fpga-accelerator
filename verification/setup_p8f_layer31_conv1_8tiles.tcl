# Source in the isolated P8-F Vivado project, then launch sim_p8f_layer31_conv1_8tiles.
source [file join [file dirname [file normalize [info script]]] p8f_layer31_sim.tcl]
::p8f_layer31_sim::setup [file dirname [file dirname [file normalize [info script]]]] eight_tiles
