# Source in the isolated P8-F Vivado project, then launch sim_p8f_layer31_tile.
source [file join [file dirname [file normalize [info script]]] p8f_layer31_sim.tcl]
proc setup_p8f_layer31_tile {repo} {
    return [::p8f_layer31_sim::setup $repo single]
}
setup_p8f_layer31_tile [file dirname [file dirname [file normalize [info script]]]]
