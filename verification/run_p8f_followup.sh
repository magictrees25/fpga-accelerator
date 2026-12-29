#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "Usage: bash verification/run_p8f_followup.sh {block-bb|chain-cc|net-aa|net-cc [run_dir]|compare [run_dir]}" >&2
    exit 2
}
case "${1:-}" in
    block-bb|chain-cc|net-aa) [[ $# == 1 ]] || usage ;;
    net-cc|compare) [[ $# -le 2 ]] || usage ;;
    *) usage ;;
esac

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
checker="$repo/verification/check_p8f_followup.py"
if [[ ! -f $checker ]]; then checker="$repo/../check_p8f_followup.py"; fi
reports="$repo/reports/p8f_followup"
if [[ $1 == net-cc || $1 == compare ]]; then
    if [[ $# == 2 ]]; then
        run_dir=$(cd -- "$2" && pwd)
    else
        runs=("$reports"/f3.*/)
        if [[ ${#runs[@]} != 1 || ! -d ${runs[0]} ]]; then
            echo "Select a specific F3 run directory." >&2
            exit 2
        fi
        run_dir=${runs[0]%/}
    fi
    if [[ ! -d $run_dir/net_aa ]]; then
        echo "Missing F_AA results in $run_dir" >&2
        exit 2
    fi
    if [[ $1 == compare ]]; then
        python3 -B "$repo/verification/p8f_f3_report.py" "$repo" "$run_dir" compare
        exit 0
    fi
fi
sources=(
    "$repo/rtl/pkg_accelerator.sv"
    "$repo/rtl/sync_fmap_bram.sv"
    "$repo/rtl/sync_weight_bram.sv"
    "$repo/rtl/conv_activation_bram_shared_p5.sv"
    "$repo/rtl/conv_weight_bram_reader_p5_shared.sv"
    "$repo/rtl/mac_unit.sv"
    "$repo/rtl/systolic_array_p2.sv"
    "$repo/rtl/k_tile_controller_p2.sv"
    "$repo/rtl/output_bram.sv"
    "$repo/rtl/requant_branch_p8b.sv"
    "$repo/rtl/fpga_system_top_p8f_layer3_1_position_tile.sv"
    "$repo/rtl/fpga_system_top_p8f_layer3_1_reuse4_tile.sv"
    "$repo/tb/tb_p8f_layer31_8tiles.sv"
)

case "$1" in
    block-bb)
        stage=f1
        subdir=block
        top=tb_p8f_layer31_bb
        input=P7-F
        schedule=B/B
        vectors="$repo/reference/p7f_layer3_1"
        inputs=("+P7F_LAYER31_DATA_DIR=$vectors")
        required=("$vectors/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem)
        preflight=("$repo" --f1-only)
        marker='PASS: P8-F F1 layer3.1 B/B 1024-tile block'
        verified='PASS: P8-F F1 B/B verified (1024 Tiles, 2 HWC planes, historical A/A and C/C)'
        ;;
    chain-cc)
        stage=f2
        subdir=chain
        top=tb_p8f_layer30_31_40
        input=P7-L/P7-M/P7-N
        schedule=C/C
        sources+=(
            "$repo/rtl/requant_branch_p7b.sv"
            "$repo/rtl/fpga_system_top_p7e_layer3_0_tile.sv"
            "$repo/rtl/fpga_system_top_p8c_layer4_0_block_tile.sv"
            "$repo/tb/tb_fpga_system_top_p7e_layer3_0_block.sv"
            "$repo/tb/tb_fpga_system_top_p8c_layer4_0_block.sv"
        )
        capture="$repo/fpga_ai_accelerator/p7l_layer2_1_dut.txt"
        layer30="$repo/reference/p7m_layer3/layer3_0"
        layer31="$repo/reference/p7m_layer3/layer3_1"
        layer40="$repo/reference/p7n_layer4_head/layer4_0"
        inputs=("+P7L_LAYER2_CAPTURE=$capture" "+P7M_LAYER30_DATA_DIR=$layer30"
                "+P7M_LAYER31_DATA_DIR=$layer31" "+P7N_LAYER40_DATA_DIR=$layer40")
        required=("$capture"
                  "$layer30/"{input,weight0,weight1,weight2,biases,multipliers,prefix,acc,output,tail}.mem
                  "$layer31/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem
                  "$layer40/"{input,weight0,weight1,weight2,biases,multipliers,prefix,acc,output,tail}.mem)
        preflight=("$repo")
        marker='PASS: P8-F F2 layer3.0 -> layer3.1 C/C -> layer4.0 3328-tile chain'
        verified='PASS: P8-F F2 C/C verified (3328 Tiles, 2 live handoffs, 25088 final INT8)'
        ;;
    net-aa|net-cc)
        stage=f3
        input=P7-J/P7-K/P7-L/P7-M/P7-N
        if [[ $1 == net-aa ]]; then
            subdir=net_aa
            schedule=A/A
            label=F_AA
        else
            subdir=net_cc
            schedule=C/C
            label=F_CC
        fi
        top="tb_p8f_p7o_full_network_${subdir#net_}"
        sources+=(
            "$repo/rtl/requant_branch_p7b.sv"
            "$repo/rtl/fpga_system_top_p7g_layer4_0_tile.sv"
            "$repo/rtl/fpga_system_top_p8c_layer4_0_block_tile.sv"
            "$repo/rtl/fpga_system_top_p7i_classification_head.sv"
            "$repo/tb/tb_fpga_system_top_p7g_layer4_0_block.sv"
            "$repo/tb/tb_fpga_system_top_p8c_layer4_0_block.sv"
            "$repo/tb/tb_fpga_system_top_p7h_layer4_1_block.sv"
            "$repo/tb/tb_fpga_system_top_p7i_classification_head.sv"
            "$repo/rtl/conv_addr_gen.sv"
            "$repo/rtl/conv_bram_reader.sv"
            "$repo/rtl/conv_weight_bram_reader.sv"
            "$repo/rtl/k_tile_controller.sv"
            "$repo/rtl/systolic_array.sv"
            "$repo/rtl/gemm_mn_controller_mem.sv"
            "$repo/rtl/conv_accelerator_top.sv"
            "$repo/rtl/conv_accelerator_top_outmem.sv"
            "$repo/rtl/fpga_system_top.sv"
            "$repo/rtl/fpga_system_top_conv1_7x7_tile_p1.sv"
            "$repo/rtl/requant_residual_p7.sv"
            "$repo/rtl/fpga_system_top_p7j_stem_tile.sv"
            "$repo/rtl/conv_activation_line_buffer_p3.sv"
            "$repo/rtl/conv_bram_reader_p3.sv"
            "$repo/rtl/conv_bram_reader_p4_1x1.sv"
            "$repo/rtl/conv_bram_reader_p4_3x3s2.sv"
            "$repo/rtl/gemm_mn_controller_mem_p2.sv"
            "$repo/rtl/conv_accelerator_top_p5_multimode.sv"
            "$repo/rtl/fpga_system_top_p7_residual_tile.sv"
            "$repo/rtl/fpga_system_top_p7b_downsample_tile.sv"
            "$repo/rtl/fpga_system_top_p7e_layer3_0_tile.sv"
            "$repo/tb/tb_fpga_system_top_p7j_stem.sv"
            "$repo/tb/tb_fpga_system_top_p7c_layer1_chain.sv"
            "$repo/tb/tb_fpga_system_top_p7b_layer2_block.sv"
            "$repo/tb/tb_fpga_system_top_p7d_layer2_1_block.sv"
            "$repo/tb/tb_fpga_system_top_p7e_layer3_0_block.sv"
            "$repo/tb/tb_fpga_system_top_p8bc_p7n_layer4_head.sv"
            "$repo/tb/tb_fpga_system_top_p8d_layer4_1_block.sv"
            "$repo/rtl/fpga_system_top_p8e_layer4_1_conv1_tile.sv"
            "$repo/tb/tb_fpga_system_top_p8d_layer4_1_conv1_8tiles.sv"
            "$repo/tb/tb_fpga_system_top_p8e_layer4_1_conv1_8tiles.sv"
            "$repo/tb/tb_fpga_system_top_p8e_layer4_1_block.sv"
            "$repo/tb/tb_fpga_system_top_p8cd_p7n_layer4_head.sv"
            "$repo/tb/tb_fpga_system_top_p8de_p7n_layer4_head.sv"
            "$repo/tb/tb_p8f_p7o_full_network.sv"
        )
        ref="$repo/reference"
        vectors="$ref/p7n_layer4_head"
        inputs=(
            "+P7N_LAYER40_DATA_DIR=$vectors/layer4_0"
            "+P7N_LAYER41_DATA_DIR=$vectors/layer4_1"
            "+P7N_HEAD_DATA_DIR=$vectors/head"
            "+P7J_STEM_DATA_DIR=$ref/p7j_stem"
            "+P7K_LAYER1_DATA_DIR=$ref/p7k_stem_layer1"
            "+P7L_LAYER20_DATA_DIR=$ref/p7l_layer2/layer2_0"
            "+P7L_LAYER21_DATA_DIR=$ref/p7l_layer2/layer2_1"
            "+P7M_LAYER30_DATA_DIR=$ref/p7m_layer3/layer3_0"
            "+P7M_LAYER31_DATA_DIR=$ref/p7m_layer3/layer3_1"
        )
        required=(
            "$vectors/layer4_0/"{input,weight0,weight1,weight2,biases,multipliers,prefix,acc,output,tail}.mem
            "$vectors/layer4_1/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem
            "$vectors/head/"{fmap,pooled,weights64,biases,multipliers,fc_acc,logits,top5}.mem
            "$ref/p7j_stem/"{rgb,weights,biases,multipliers,raw,relu,pool,bridge_weights,bridge_biases,bridge_multipliers,bridge_raw,bridge_relu}.mem
            "$ref/p7k_stem_layer1/"{input,weights,biases,multipliers,acc,output}.mem
            "$ref/p7l_layer2/layer2_0/"{input,prefix2,weight0,weight1,weight2,bias0,bias1,bias2,mult0,mult1,mult2,acc0,acc1,acc2,output0,output1,output2}.mem
            "$ref/p7l_layer2/layer2_1/"{input,weights,biases,multipliers,prefix,acc,output}.mem
            "$ref/p7m_layer3/layer3_0/"{input,weight0,weight1,weight2,biases,multipliers,prefix,acc,output,tail}.mem
            "$ref/p7m_layer3/layer3_1/"{input,weights,biases,multipliers,prefix,acc,output,tail}.mem
        )
        preflight=("$repo" --f3)
        if [[ -d $repo/baselines/p8de-p7o ]]; then
            preflight+=(--p8e-dir "$repo/baselines/p8de-p7o")
        fi
        marker="PASS: P8-F F3 $label full network 10896 Tiles, 8 live handoffs, 1000/1000 INT32 logits"
        verified="PASS: P8-F F3 $label verified (10896 Tiles, 8 live handoffs, 1000 INT32 logits)"
        ;;
esac
if [[ $stage != f3 ]]; then sources+=("$repo/tb/$top.sv"); fi
report="$repo/verification/p8f_${stage}_report.py"
for path in "${sources[@]}" "${required[@]}" "$checker" "$report"; do
    if [[ ! -s $path ]]; then
        echo "Missing $stage input: $path" >&2
        exit 2
    fi
done
if [[ -f "$repo/verification/p8f_revision.txt" ]]; then
    revision=$(cat "$repo/verification/p8f_revision.txt")
else
    revision=$(git -C "$repo" rev-parse --short HEAD)
    if [[ -n $(git -C "$repo" status --porcelain -- rtl tb verification) ]]; then
        revision="$revision+uncommitted"
    fi
fi

mkdir -p "$reports"
if [[ $1 == net-cc ]]; then
    python3 -B "$report" "$repo" "$run_dir" check-aa
else
    run_dir=$(mktemp -d "$reports/$stage.XXXXXX")
fi
mkdir "$run_dir/$subdir"
cd "$run_dir/$subdir"
echo "Run directory: $run_dir"
trap 'printf "%s\n" "$?" > "$run_dir/$subdir/exit_code.txt"' EXIT
python3 -B "$checker" "${preflight[@]}"
if ! command -v vcs >/dev/null; then
    echo "Load the VCS environment first." >&2
    exit 127
fi
compile=(vcs -full64 -sverilog -top "$top" -o simv -l compile.log "${sources[@]}")
simulate=(./simv -l sim.log "${inputs[@]}")
{
    printf 'revision=%s\n' "$revision"
    printf 'top=%s\ninput=%s\nschedule=%s\n' "$top" "$input" "$schedule"
    printf 'compile='
    printf '%q ' "${compile[@]}"
    printf '\nsimulate='
    printf '%q ' "${simulate[@]}"
    printf '\n'
} > run_info.txt
"${compile[@]}"
TIMEFORMAT='Simulation wall time: %3R s'
time "${simulate[@]}"
if ! grep -Fxq "$marker" sim.log ||
   grep -Eiq 'fatal|(^|[[:space:]])(error[-: ]|fail:)' sim.log compile.log; then
    echo "$stage simulation failed. See $run_dir/$subdir/sim.log and compile.log" >&2
    exit 1
fi
if [[ $stage == f3 ]]; then
    python3 -B "$report" "$repo" "$run_dir" "$subdir"
    echo "$verified"
    echo "Results: $run_dir/$subdir"
    exit 0
fi
python3 -B "$report" "$repo" "$run_dir" "$revision"
echo "$verified"
echo "Summary: $run_dir/summary.md"
if [[ $stage == f1 ]]; then
    echo "Comparison: $run_dir/block/comparison.csv"
else
    echo "Boundaries: $run_dir/chain/boundaries.csv"
    echo "Timing: $run_dir/chain/cycles.csv"
fi
