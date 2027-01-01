#!/usr/bin/env bash
# Run in a Linux VCS environment with Python 3.6+ and GNU coreutils.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repo"
checker="$repo/verification/check_p8g13d_network.py"
if [[ -f SHA256SUMS ]]; then
    sha256sum --quiet -c SHA256SUMS
    echo "P8-G13d input files verified"
fi
if ! command -v vcs >/dev/null; then
    echo "Load the VCS environment first (vcs is missing from PATH)." >&2
    exit 127
fi
sources=()
while IFS= read -r rel || [[ -n $rel ]]; do
    rel=${rel%$'\r'}
    [[ -n $rel ]] || continue
    [[ -s "$repo/$rel" ]] || { echo "Missing source: $rel" >&2; exit 2; }
    sources+=("$repo/$rel")
done < "$repo/verification/p8g13d_network.f"
inputs=(
    "+P7N_LAYER40_DATA_DIR=$repo/reference/p7n_layer4_head/layer4_0"
    "+P7N_LAYER41_DATA_DIR=$repo/reference/p7n_layer4_head/layer4_1"
    "+P7N_HEAD_DATA_DIR=$repo/reference/p7n_layer4_head/head"
    "+P7J_STEM_DATA_DIR=$repo/reference/p7j_stem"
    "+P7K_LAYER1_DATA_DIR=$repo/reference/p7k_stem_layer1"
    "+P7L_LAYER20_DATA_DIR=$repo/reference/p7l_layer2/layer2_0"
    "+P7L_LAYER21_DATA_DIR=$repo/reference/p7l_layer2/layer2_1"
    "+P7M_LAYER30_DATA_DIR=$repo/reference/p7m_layer3/layer3_0"
    "+P7M_LAYER31_DATA_DIR=$repo/reference/p7m_layer3/layer3_1"
)

mkdir -p "$repo/verification_results/vcs"
run_dir=$(mktemp -d "$repo/verification_results/vcs/p8g13d-network.XXXXXX")
echo "P8-G13d run directory: $run_dir"
python3 -B "$checker" 2>&1 | tee "$run_dir/preflight.log"

run_network() {
    local short=$1 schedule=$2 flags=$3
    local dir="$run_dir/net_$short"
    local top="tb_p8g13d_p7o_full_network_$short"
    local -a compile=(vcs -full64 -sverilog -top "$top" -o simv -l compile.log "${sources[@]}")
    local -a simulate=(./simv -l sim.log "${inputs[@]}")
    mkdir "$dir"
    echo "P8-G13d $schedule starting in $dir"
    (
        cd -- "$dir"
        trap 'printf "%s\n" "$?" > exit_code.txt' EXIT
        {
            printf 'revision=878205a+P8G13d\ntop=%s\ninput=P7-J/P7-K/P7-L/P7-M/P7-N\n' "$top"
            printf 'schedule=%s\nflags=%s\n' "$schedule" "$flags"
            printf 'compile='
            printf '%q ' "${compile[@]}"
            printf '\nsimulate='
            printf '%q ' "${simulate[@]}"
            printf '\n'
        } > run_info.txt
        "${compile[@]}"
        TIMEFORMAT='Simulation wall time: %3R s'
        time "${simulate[@]}"
    )
    python3 -B "$checker" --result "$dir" 2>&1 | tee "$dir/check_results.txt"
}

run_network bb B/B 000
run_network ee E/E 111
python3 -B "$checker" --results "$run_dir" --csv "$run_dir/network_comparison.csv" \
    2>&1 | tee "$run_dir/comparison.log"

# Return only the run evidence, with a separate directory for each VCS top.
cd -- "$run_dir/.."
name=${run_dir##*/}
tar -czf "$run_dir.tar.gz" "$name"/{preflight.log,comparison.log,network_comparison.csv} \
    "$name"/net_{bb,ee}/{run_info.txt,exit_code.txt,compile.log,sim.log,check_results.txt,*.csv,*.mem}
echo "P8-G13d results: $run_dir.tar.gz"
