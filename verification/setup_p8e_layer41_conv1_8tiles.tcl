# Source in the isolated P8-E project, then launch sim_p8e_layer41_conv1_8tiles.
source [file join [file dirname [file normalize [info script]]] p8e_layer41_sim.tcl]
::p8e_layer41_sim::setup [file dirname [file dirname [file normalize [info script]]]] eight_tiles
