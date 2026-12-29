#!/usr/bin/env bash
# Run from a Linux shell with VCS on PATH.
set -euo pipefail

usage() {
    echo "Usage: bash verification/${BASH_SOURCE[0]##*/} [smoke|p8bc-p7n|p8bc-p7o|p8d-layer41|p8cd-p7n|p8cd-p7o|p8e-layer41-full|p8e-layer41-block|p8de-p7n|p8f-layer31-full|p8f-layer31-block|p8f-layer31-conv2-8tiles|p8f-layer31-conv2-block|p8g5-layer31-full]"
}
if (( $# > 1 )); then
    usage >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
rtl="$repo/rtl"
tb="$repo/tb"
sources=(
    "$rtl/pkg_accelerator.sv"
    "$rtl/sync_fmap_bram.sv"
    "$rtl/sync_weight_bram.sv"
    "$rtl/conv_activation_bram_shared_p5.sv"
    "$rtl/conv_weight_bram_reader_p5_shared.sv"
    "$rtl/mac_unit.sv"
    "$rtl/systolic_array_p2.sv"
    "$rtl/k_tile_controller_p2.sv"
    "$rtl/output_bram.sv"
    "$rtl/requant_branch_p8b.sv"
)

test_name=${1:-smoke}
case "$test_name" in
    smoke)
        top=tb_fpga_system_top_p8c_layer4_0_conv2_reuse4
        sources+=("$rtl/fpga_system_top_p8c_layer4_0_conv2_reuse4.sv")
        inputs=("+P7G_LAYER40_DATA_DIR=$repo/reference/p7g_layer4_0")
        pass_marker="PASS: reuse4 layer4.0.conv2 single tile:"
        ;;
    p8d-layer41)
        top=tb_fpga_system_top_p8d_layer4_1_tile_perf
        sources+=(
            "$rtl/requant_branch_p7b.sv"
            "$rtl/fpga_system_top_p7g_layer4_0_tile.sv"
            "$rtl/fpga_system_top_p8c_layer4_0_block_tile.sv"
        )
        inputs=("+P7H_LAYER41_DATA_DIR=$repo/reference/p7h_layer4_1")
        pass_marker="PASS: P8-D layer4.1 tile comparison:"
        ;;
    p8g5-layer31-full|p8f-layer31-full|p8f-layer31-block|p8f-layer31-conv2-8tiles|p8f-layer31-conv2-block)
        sources+=(
            "$rtl/fpga_system_top_p8f_layer3_1_position_tile.sv"
            "$rtl/fpga_system_top_p8f_layer3_1_reuse4_tile.sv"
        )
        if [[ $test_name == p8g5-layer31-full ]]; then
            top=tb_p8g5_layer31_conv1_full
            pass_marker="PASS: P8-G5 layer3.1.conv1 full 512-tile 1x4 vs 2x2 comparison"
            sources+=(
                "$rtl/fpga_system_top_p8g1_layer3_1_reuse2x2_tile.sv"
                "$tb/tb_fpga_system_top_p8f_layer3_1_tile_perf.sv"
                "$tb/tb_p8g1_layer31_tile_perf.sv"
            )
            checker="$repo/verification/check_p8g5_layer31_full.py"
            python3 -B "$checker"
        else
            sources+=("$tb/tb_p8f_layer31_8tiles.sv")
            if [[ $test_name == p8f-layer31-block ]]; then
                top=tb_p8f_layer31_block
                pass_marker="PASS: P8-F layer3.1 residual block 1024-tile A/B/C comparison"
            elif [[ $test_name == p8f-layer31-conv2-block ]]; then
                top=tb_p8f_layer31_conv2_block
                pass_marker="PASS: P8-F layer3.1 residual block 1024-tile C/A C/B C/C comparison"
            elif [[ $test_name == p8f-layer31-conv2-8tiles ]]; then
                top=tb_p8f_layer31_conv2_8tiles
                pass_marker="PASS: P8-F layer3.1.conv2 8-tile A/B/C comparison"
            else
                top=tb_p8f_layer31_conv1_full
                pass_marker="PASS: P8-F layer3.1.conv1 full 512-tile A/B/C comparison"
            fi
        fi
        vectors="$repo/reference/p7f_layer3_1"
        inputs=("+P7F_LAYER31_DATA_DIR=$vectors")
        for path in "${sources[@]}" "$tb/$top.sv" "$vectors/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem; do
            if [[ ! -s "$path" ]]; then
                echo "Missing or empty layer3.1 input: $path" >&2
                exit 2
            fi
        done
        ;;
    p8e-layer41-full|p8e-layer41-block)
        sources+=(
            "$rtl/requant_branch_p7b.sv"
            "$rtl/fpga_system_top_p7g_layer4_0_tile.sv"
            "$rtl/fpga_system_top_p8c_layer4_0_block_tile.sv"
            "$rtl/fpga_system_top_p8e_layer4_1_conv1_tile.sv"
            "$tb/tb_fpga_system_top_p8d_layer4_1_conv1_8tiles.sv"
            "$tb/tb_fpga_system_top_p8e_layer4_1_conv1_8tiles.sv"
        )
        if [[ $test_name == p8e-layer41-block ]]; then
            top=tb_fpga_system_top_p8e_layer4_1_block
            sources+=("$tb/tb_fpga_system_top_p8d_layer4_1_block.sv")
            pass_marker="PASS: P8-D/P8-E layer4.1 residual block 512-tile comparison"
        else
            top=tb_fpga_system_top_p8e_layer4_1_conv1_full
            sources+=("$tb/tb_fpga_system_top_p8d_layer4_1_conv1_full.sv")
            pass_marker="PASS: P8-D/P8-E layer4.1.conv1 full 256-tile comparison"
        fi
        vectors="$repo/reference/p7h_layer4_1"
        inputs=("+P7H_LAYER41_DATA_DIR=$vectors")
        for path in "$tb/$top.sv" "${sources[@]}" "$vectors/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem; do
            if [[ ! -s "$path" ]]; then
                echo "Missing or empty P8-E input ($test_name): $path" >&2
                exit 2
            fi
        done
        ;;
    p8bc-p7n|p8bc-p7o|p8cd-p7n|p8cd-p7o|p8de-p7n)
        sources+=(
            "$rtl/requant_branch_p7b.sv"
            "$rtl/fpga_system_top_p7g_layer4_0_tile.sv"
            "$rtl/fpga_system_top_p8c_layer4_0_block_tile.sv"
            "$rtl/fpga_system_top_p7i_classification_head.sv"
            "$tb/tb_fpga_system_top_p7g_layer4_0_block.sv"
            "$tb/tb_fpga_system_top_p8c_layer4_0_block.sv"
            "$tb/tb_fpga_system_top_p7h_layer4_1_block.sv"
            "$tb/tb_fpga_system_top_p7i_classification_head.sv"
        )
        vectors="$repo/reference/p7n_layer4_head"
        inputs=(
            "+P7N_LAYER40_DATA_DIR=$vectors/layer4_0"
            "+P7N_LAYER41_DATA_DIR=$vectors/layer4_1"
            "+P7N_HEAD_DATA_DIR=$vectors/head"
        )
        if [[ $test_name == p8bc-p7n ]]; then
            top=tb_fpga_system_top_p8bc_p7n_layer4_head
            inputs+=("+P7M_LAYER3_CAPTURE=$repo/fpga_ai_accelerator/p7m_layer3_1_dut.txt")
            pass_marker="PASS: P8-B/P8-C P7-N layer4.0 -> layer4.1 -> GAP/FC:"
        elif [[ $test_name == p8cd-p7n || $test_name == p8de-p7n ]]; then
            sources+=(
                "$tb/tb_fpga_system_top_p8bc_p7n_layer4_head.sv"
                "$tb/tb_fpga_system_top_p8d_layer4_1_block.sv"
            )
            capture="$repo/fpga_ai_accelerator/p7m_layer3_1_dut.txt"
            inputs+=("+P7M_LAYER3_CAPTURE=$capture")
            if [[ $test_name == p8de-p7n ]]; then
                top=tb_fpga_system_top_p8de_p7n_layer4_head
                sources+=(
                    "$rtl/fpga_system_top_p8e_layer4_1_conv1_tile.sv"
                    "$tb/tb_fpga_system_top_p8d_layer4_1_conv1_8tiles.sv"
                    "$tb/tb_fpga_system_top_p8e_layer4_1_conv1_8tiles.sv"
                    "$tb/tb_fpga_system_top_p8e_layer4_1_block.sv"
                    "$tb/tb_fpga_system_top_p8cd_p7n_layer4_head.sv"
                )
                pass_marker="PASS: P8-D/P8-E P7-N layer4.0 -> layer4.1 -> GAP/FC:"
            else
                top=tb_fpga_system_top_p8cd_p7n_layer4_head
                pass_marker="PASS: P8-C/P8-D P7-N layer4.0 -> layer4.1 -> GAP/FC:"
            fi
        else
            # Stem uses the P=1 core. Layer1 uses the multi-mode P=2 core.
            sources+=(
                "$rtl/conv_addr_gen.sv"
                "$rtl/conv_bram_reader.sv"
                "$rtl/conv_weight_bram_reader.sv"
                "$rtl/k_tile_controller.sv"
                "$rtl/systolic_array.sv"
                "$rtl/gemm_mn_controller_mem.sv"
                "$rtl/conv_accelerator_top.sv"
                "$rtl/conv_accelerator_top_outmem.sv"
                "$rtl/fpga_system_top.sv"
                "$rtl/fpga_system_top_conv1_7x7_tile_p1.sv"
                "$rtl/requant_residual_p7.sv"
                "$rtl/fpga_system_top_p7j_stem_tile.sv"
                "$rtl/conv_activation_line_buffer_p3.sv"
                "$rtl/conv_bram_reader_p3.sv"
                "$rtl/conv_bram_reader_p4_1x1.sv"
                "$rtl/conv_bram_reader_p4_3x3s2.sv"
                "$rtl/gemm_mn_controller_mem_p2.sv"
                "$rtl/conv_accelerator_top_p5_multimode.sv"
                "$rtl/fpga_system_top_p7_residual_tile.sv"
                "$rtl/fpga_system_top_p7b_downsample_tile.sv"
                "$rtl/fpga_system_top_p7e_layer3_0_tile.sv"
                "$tb/tb_fpga_system_top_p7j_stem.sv"
                "$tb/tb_fpga_system_top_p7c_layer1_chain.sv"
                "$tb/tb_fpga_system_top_p7b_layer2_block.sv"
                "$tb/tb_fpga_system_top_p7d_layer2_1_block.sv"
                "$tb/tb_fpga_system_top_p7e_layer3_0_block.sv"
                "$tb/tb_fpga_system_top_p7f_layer3_1_block.sv"
                "$tb/tb_fpga_system_top_p8bc_p7n_layer4_head.sv"
            )
            inputs+=(
                "+P7J_STEM_DATA_DIR=$repo/reference/p7j_stem"
                "+P7K_LAYER1_DATA_DIR=$repo/reference/p7k_stem_layer1"
                "+P7L_LAYER20_DATA_DIR=$repo/reference/p7l_layer2/layer2_0"
                "+P7L_LAYER21_DATA_DIR=$repo/reference/p7l_layer2/layer2_1"
                "+P7M_LAYER30_DATA_DIR=$repo/reference/p7m_layer3/layer3_0"
                "+P7M_LAYER31_DATA_DIR=$repo/reference/p7m_layer3/layer3_1"
            )
            if [[ $test_name == p8cd-p7o ]]; then
                top=tb_fpga_system_top_p8cd_p7o_full_network
                sources+=(
                    "$tb/tb_fpga_system_top_p8d_layer4_1_block.sv"
                    "$tb/tb_fpga_system_top_p8cd_p7n_layer4_head.sv"
                )
                pass_marker="PASS: P8-C/P8-D P7-O full network:"
            else
                top=tb_fpga_system_top_p8bc_p7o_full_network
                pass_marker="PASS: P8-B/P8-C P7-O full network:"
            fi
        fi

        if [[ $test_name == p8cd-* || $test_name == p8de-p7n ]]; then
            required_inputs=(
                "$vectors/layer4_0/"{input,weight0,weight1,weight2,biases,multipliers,prefix,acc,output,tail}.mem
                "$vectors/layer4_1/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem
                "$vectors/head/"{fmap,pooled,weights64,biases,multipliers,fc_acc,logits,top5}.mem
            )
            if [[ $test_name == p8cd-p7o ]]; then
                ref="$repo/reference"
                required_inputs+=(
                    "$ref/p7j_stem/"{rgb,weights,biases,multipliers,raw,relu,pool,bridge_weights,bridge_biases,bridge_multipliers,bridge_raw,bridge_relu}.mem
                    "$ref/p7k_stem_layer1/"{input,weights,biases,multipliers,acc,output}.mem
                    "$ref/p7l_layer2/layer2_0/"{input,prefix2,weight0,weight1,weight2,bias0,bias1,bias2,mult0,mult1,mult2,acc0,acc1,acc2,output0,output1,output2}.mem
                    "$ref/p7l_layer2/layer2_1/"{input,weights,biases,multipliers,prefix,acc,output}.mem
                    "$ref/p7m_layer3/layer3_0/"{input,weight0,weight1,weight2,biases,multipliers,prefix,acc,output,tail}.mem
                    "$ref/p7m_layer3/layer3_1/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem
                )
            else
                required_inputs+=("$capture")
            fi
            for path in "$tb/$top.sv" "${sources[@]}" "${required_inputs[@]}"; do
                if [[ ! -s "$path" ]]; then
                    echo "Missing or empty regression input ($test_name): $path" >&2
                    exit 2
                fi
            done
        fi
        ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

if ! command -v vcs >/dev/null; then
    echo "Load your server's VCS environment first (vcs is missing from PATH)." >&2
    exit 127
fi
mkdir -p "$repo/verification_results/vcs"
run_dir=$(mktemp -d "$repo/verification_results/vcs/$test_name.XXXXXX")
cd -- "$run_dir"
echo "Run directory: $run_dir"

vcs -full64 -sverilog -top "$top" -o simv -l compile.log "${sources[@]}" "$tb/$top.sv"
TIMEFORMAT='Simulation wall time: %3R s'
time ./simv -l sim.log "${inputs[@]}"
if ! grep -Fq -- "$pass_marker" sim.log; then
    echo "Missing final PASS from $top. See $run_dir/sim.log" >&2
    exit 1
fi

if [[ $test_name == p8g5-layer31-full ]]; then
    python3 -B "$checker" --results "$run_dir" | tee check_results.txt
    echo "P8-G5 results: $run_dir"
elif [[ $test_name == p8f-layer31-full ]]; then
    tiles=p8f_layer31_conv1_full.csv
    cycles=p8f_layer31_conv1_full_cycles.csv
    if [[ ! -s $tiles || ! -s $cycles ]] ||
       ! awk -F, 'NR > 1 && ($1 != NR-2 || NF != 33) { exit 1 } END { if (NR != 513) exit 1 }' "$tiles" ||
       ! awk -F, 'NR == 2 && $1 != "sum_start_to_done" { exit 1 }
                  NR == 3 && $1 != "first_start_to_last_readback" { exit 1 }
                  END { if (NR != 3) exit 1 }' "$cycles"; then
        echo "Incomplete P8-F CSV output in $run_dir" >&2
        exit 1
    fi
elif [[ $test_name == p8f-layer31-conv2-8tiles ]]; then
    tiles=p8f_layer31_conv2_8tiles.csv
    cycles=p8f_layer31_conv2_8tiles_cycles.csv
    if [[ ! -s $tiles || ! -s $cycles ]] || ! awk -F, '
        function abs(x) { return x < 0 ? -x : x }
        NR == FNR {
            if (NF != 35 || FNR > 9) exit 1
            if (FNR == 1) {
                if ($1 != "tile" || $5 != "a_cycles" || $33 != "c_last_readback" ||
                    $34 != "nonzero_skip" || $35 != "shortcut_changes") exit 1
                next
            }
            t = FNR-2
            y = int(t/4)*12
            x = int(t/2)%2*12
            if ($1 != t || $2 != y || $3 != x || $4 != t%2*248) exit 1
            for (i=1; i<=35; i++) if ($i !~ /^-?[0-9]+$/) exit 1
            valid = (y ? 2 : 4)*(x ? 2 : 4)*8
            pad = (144-(y ? 5 : 11)*(x ? 5 : 11))*256
            joint_pad = (72-(y ? 6 : 11)*(x ? 3 : 5))*256
            if ($8 != $5-$6 || $9 != $6-$7 || $10 != $5-$7 ||
                $11 != 36864 || $12 != 9216 || $13 != 9216 ||
                $14 != 36864 || $15 != 36864 || $16 != 18432 ||
                $17 != pad || $18 != pad || $19 != joint_pad || $20 != pad ||
                $21 != 18432 || $22 != 48 || ($23 > 0) != (valid < 128) ||
                $24 != valid || $25 != 128-valid || $26 != 384 || $27 != 128 ||
                $34 > valid || $35 <= 0 || $35 > $34) exit 1
            for (g=1; g<=3; g++) {
                start = $(26+2*g)
                finish = $(27+2*g)
                duration = $(4+g)
                if (duration <= 0 || finish <= start+duration ||
                    (t == 0 ? start != 0 : start <= last[g])) exit 1
                sum[g] += duration
                last[g] = finish
            }
            skips += $34
            changes += $35
            masked += $23
            rows++
            next
        }
        FNR == 1 {
            if (rows != 8 || skips != 282 || changes != 184 || masked != 5184 ||
                NF != 13 || $1 != "metric" || $13 != "speedup_ac") exit 1
            next
        }
        {
            if (NF != 13 || FNR > 3 ||
                $1 != (FNR == 2 ? "sum_start_to_done" : "first_start_to_last_readback")) exit 1
            for (g=1; g<=3; g++) if ($(g+1) != (FNR == 2 ? sum[g] : last[g])) exit 1
            for (i=1; i<=3; i++) {
                a = i == 2 ? $3 : $2
                b = i == 1 ? $3 : $4
                if ($(4+i) != a-b || abs($(7+i)-100*(a-b)/a) > 0.000051 ||
                    abs($(10+i)-a/b) > 0.000051) exit 1
            }
        }
        END { if (FNR != 3) exit 1 }
    ' "$tiles" "$cycles"; then
        echo "Incomplete or inconsistent P8-F conv2 CSV output in $run_dir" >&2
        exit 1
    fi
    echo "P8-F conv2 CSV verified (8 Tiles, 2 cycle metrics)"
elif [[ $test_name == p8f-layer31-block || $test_name == p8f-layer31-conv2-block ]]; then
    if [[ $test_name == p8f-layer31-conv2-block ]]; then
        conv2_block=1
        tiles=p8f_layer31_conv2_block.csv
        cycles=p8f_layer31_conv2_block_cycles.csv
    else
        conv2_block=0
        tiles=p8f_layer31_block.csv
        cycles=p8f_layer31_block_cycles.csv
    fi
    # Reconstruct every summary metric from the group-relative Tile timestamps.
    if [[ ! -s $tiles || ! -s $cycles ]] || ! awk -F, -v conv2="$conv2_block" '
        function fail(reason) {
            print FILENAME ":" FNR ": " reason > "/dev/stderr"
            exit 1
        }
        function abs(x) { return x < 0 ? -x : x }
        BEGIN {
            split("conv1_sum_start_to_done conv1_first_start_to_last_readback conv2_sum_start_to_done conv2_first_start_to_last_readback conv1_last_readback_to_conv2_first_start block_sum_start_to_done block_first_start_to_last_readback", names, " ")
        }
        NR == FNR {
            if (FNR == 1) {
                header = "group,layer,tile,origin_y,origin_x,oc_base,start_cycle,start_to_done,last_readback_cycle,weight_writes64,activation_writes8,pad_write8,pad_feed8,pair_FEED,empty_acks,masked_nonzero8,prefix_int32,final_int32,sync_reads,valid_reads,tail_reads"
                if (conv2) header = header ",nonzero_skip,shortcut_changes"
                if ($0 != header) fail("invalid Tile header")
                next
            }
            if (NF != (conv2 ? 23 : 21) || FNR > 3073) fail("invalid Tile row")
            for (i=3; i<=NF; i++) if ($i !~ /^[0-9]+$/) fail("invalid Tile field")
            n = FNR-2
            g = int(n/1024)+1
            l = int(n/512)%2+1
            t = n%512
            y = int(t/128)*4
            x = int(t/32)%4*4
            group = (conv2 ? "C/" : "") substr("ABC",g,1)
            if ($1 != group || $2 != "conv" l || $3 != t ||
                $4 != y || $5 != x || $6 != t%32*8) fail("Tile order or coordinates")
            valid = (y == 12 ? 2 : 4)*(x == 12 ? 2 : 4)*8
            # In the new comparison conv1 is fixed at C. In the original conv2 is fixed at A.
            variant = conv2 ? (l == 1 ? 3 : g) : (l == 1 ? g : 1)
            joint = variant == 3
            # In-image 3x3 taps per axis for origins 0, 4, 8, 12.
            taps_y = y == 12 ? 5 : (y == 0 ? 11 : 12)
            taps_x = x == 12 ? 5 : (x == 0 ? 11 : 12)
            pad_feed = (144-taps_y*taps_x)*256
            # C loads a shared 3x6 window, including overlap at invalid centers.
            pad_write = joint ? (72-(taps_y+(y==12))*(x==12 ? 3 : (x==0 ? 5 : 6)))*256 : pad_feed
            if ($10 != (variant > 1 ? 9216 : 36864) || $11 != (joint ? 18432 : 36864) ||
                $12 != pad_write || $13 != pad_feed || $14 != 18432 || $15 != (joint ? 48 : 0) ||
                $16 > $13 || ($16 > 0) != (joint && valid < 128) ||
                $17 != 384 || $18 != 128 || $19 != 128 ||
                $20 != valid || $21 != 128-valid) fail("Tile coverage")
            if (conv2) {
                if (l == 1 && ($22 != 0 || $23 != 0)) fail("conv1 shortcut must be zero")
                if (l == 2) {
                    if ($23 == 0 || $23 > $22 || $22 > valid) fail("conv2 shortcut coverage")
                    skips[g] += $22
                    changes[g] += $23
                    masked[g] += $16
                    if (g == 1) {
                        skip_by_tile[t] = $22
                        change_by_tile[t] = $23
                    } else if ($22 != skip_by_tile[t] || $23 != change_by_tile[t])
                        fail("conv2 shortcut counts differ across groups")
                }
            }
            if ($8 == 0 || $9 <= $7+$8 || (n%1024 == 0 ? $7 != 0 : $7 <= last[g]))
                fail("Tile timing")
            if (t == 0) {
                first[g,l] = $7
                if (l == 2) value[5,g] = $7-last[g]
            }
            last[g] = $9
            value[2*l-1,g] += $8
            value[2*l,g] = $9-first[g,l]
            if (l == (conv2 ? 1 : 2)) {
                if (g == 1) {
                    duration[t] = $8
                    span[t] = $9-$7
                } else if (duration[t] != $8 || span[t] != $9-$7) fail("fixed layer timing mismatch")
            }
            if (t == 511 && l == 2) {
                value[6,g] = value[1,g]+value[3,g]
                value[7,g] = $9
                fixed = conv2 ? 1 : 3
                if (value[fixed,g] != value[fixed,1] || value[fixed+1,g] != value[fixed+1,1])
                    fail("fixed layer totals mismatch")
                if (conv2 && (skips[g] != 22182 || changes[g] != 13728 || masked[g] != (g == 3 ? 187040 : 0)))
                    fail("conv2 shortcut or mask totals mismatch")
                if (conv2 && g == 1 && (value[1,g] != 24232448 || value[2,g] != 24309227 ||
                    value[3,g] != 47825408 || value[4,g] != 47902187 || value[5,g] != 25 || value[7,g] != 72211439))
                    fail("C/A regression against 51015dc")
            }
            rows++
            next
        }
        FNR == 1 {
            if (rows != 3072) fail("expected 3072 Tile rows")
            header = "metric,a_cycles,b_cycles,c_cycles,saved_ab,saved_bc,saved_ac,reduction_ab_pct,reduction_bc_pct,reduction_ac_pct,speedup_ab,speedup_bc,speedup_ac"
            if (conv2) header = "metric,ca_cycles,cb_cycles,cc_cycles,saved_ca_cb,saved_cb_cc,saved_ca_cc,reduction_ca_cb_pct,reduction_cb_cc_pct,reduction_ca_cc_pct,speedup_ca_cb,speedup_cb_cc,speedup_ca_cc"
            if ($0 != header) fail("invalid cycle header")
            next
        }
        {
            m = FNR-1
            if (NF != 13 || m > 7 || $1 != names[m]) fail("cycle metric or field count")
            for (i=2; i<=7; i++) if ($i !~ /^-?[0-9]+$/) fail("invalid cycle count")
            for (i=8; i<=13; i++) if ($i !~ /^-?[0-9]+[.][0-9]+$/) fail("invalid cycle ratio")
            for (g=1; g<=3; g++) if ($(g+1) != value[m,g]) fail("cycle totals differ from Tile data")
            for (i=1; i<=3; i++) {
                a = i == 2 ? $3 : $2
                b = i == 1 ? $3 : $4
                if ($(4+i) != a-b || abs($(7+i)-100*(a-b)/a) > 0.000051 ||
                    abs($(10+i)-a/b) > 0.000051) fail("savings, reduction or speedup mismatch")
            }
        }
        END { if (FNR != 8) fail("expected 7 cycle metrics") }
    ' "$tiles" "$cycles"; then
        echo "Incomplete or inconsistent P8-F block CSV output in $run_dir" >&2
        exit 1
    fi
    if (( conv2_block )); then
        echo "P8-F conv2 block CSV verified (3072 Tiles, 7 cycle metrics)"
    else
        echo "P8-F block CSV verified (3072 Tiles, 7 cycle metrics)"
    fi
fi

if [[ $test_name == p8f-layer31-full || $test_name == p8f-layer31-block ||
      $test_name == p8f-layer31-conv2-8tiles || $test_name == p8f-layer31-conv2-block ]]; then
    echo "Tile report: $run_dir/$tiles"
    echo "Cycle report: $run_dir/$cycles"
fi
