#!/usr/bin/env bash
# Run on Linux with VCS and Python 3.6+ on PATH.
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
top=tb_p8g11_layer31_conv1_full
checker="$repo/verification/check_p8g11_layer31_full.py"
vectors="$repo/reference/p7f_layer3_1"
sources=()
while IFS= read -r rel || [[ -n $rel ]]; do
    rel=${rel%$'\r'}
    [[ -n $rel ]] || continue
    if [[ ! -s "$repo/$rel" ]]; then
        echo "Missing or empty source: $rel" >&2
        exit 2
    fi
    sources+=("$repo/$rel")
done < "$repo/verification/p8g11_layer31_full.f"

if ! command -v vcs >/dev/null; then
    echo "Load the VCS environment first (vcs is missing from PATH)." >&2
    exit 127
fi
mkdir -p "$repo/verification_results/vcs"
run_dir=$(mktemp -d "$repo/verification_results/vcs/p8g11-layer31-full.XXXXXX")
cd -- "$run_dir"
echo "P8-G11 run directory: $run_dir"
python3 -B "$checker" 2>&1 | tee preflight.log
vcs -full64 -sverilog -top "$top" -o simv -l compile.log "${sources[@]}"

TIMEFORMAT='Simulation wall time: %3R s'
time ./simv "+P7F_LAYER31_DATA_DIR=$vectors" "+P8G11_RESULT_DIR=$run_dir" 2>&1 | tee sim.log
python3 -B "$checker" --results "$run_dir" 2>&1 | tee check_results.txt

# Return the measured evidence without the VCS build tree.
cd -- "$run_dir/.."
tar -czf "$run_dir.tar.gz" "${run_dir##*/}"/{preflight.log,compile.log,sim.log,check_results.txt,p8g11_*.csv}
echo "P8-G11 results: $run_dir.tar.gz"
