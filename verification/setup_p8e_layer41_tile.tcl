# Source in the isolated P8-E project, then launch sim_p8e_layer41_tile.
source [file join [file dirname [file normalize [info script]]] p8e_layer41_sim.tcl]
proc setup_p8e_layer41_tile {repo} {
    return [::p8e_layer41_sim::setup $repo single]
}
setup_p8e_layer41_tile [file dirname [file dirname [file normalize [info script]]]]
