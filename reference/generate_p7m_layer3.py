"""Generate the layer3 replay references on the P7-L input chain."""

import argparse
import json
from pathlib import Path

import numpy as np

from generate_p7b_downsample import sha
from generate_p7c_layer2_chain import read_mem
from generate_p7e_layer3_0 import generate as generate_layer30
from generate_p7f_layer3_1 import generate as generate_layer31

INPUT_SHAPE = (28, 28, 128)
OUTPUT_SHAPE = (14, 14, 256)


def generate(checkpoint, layer21, network_dir, out):
    network_path = network_dir / "manifest.json"
    network = json.loads(network_path.read_text(encoding="utf-8"))
    predecessor = json.loads((layer21 / "manifest.json").read_text(encoding="utf-8"))
    snapshots_path = network_dir / "reference_tensors.npz"
    snapshots_hash = sha(snapshots_path)
    if snapshots_hash != network["reference_tensors_sha256"] or snapshots_hash != predecessor["p7d_snapshots_sha256"]:
        raise ValueError("P7-L and P7-D use different integer references")

    dir30, dir31 = out / "layer3_0", out / "layer3_1"
    generate_layer30(checkpoint, layer21, network_path, dir30)
    generate_layer31(checkpoint, dir30, network_path, dir31)
    man30 = json.loads((dir30 / "manifest.json").read_text(encoding="utf-8"))
    man31 = json.loads((dir31 / "manifest.json").read_text(encoding="utf-8"))
    source = read_mem(dir30/"input.mem", man30["files"]["input.mem"], 8, INPUT_SHAPE)
    out30 = read_mem(dir30/"output.mem", man30["files"]["output.mem"], 32, (3, *OUTPUT_SHAPE))
    in31 = read_mem(dir31/"input.mem", man31["files"]["input.mem"], 8, OUTPUT_SHAPE)
    out31 = read_mem(dir31/"output.mem", man31["files"]["output.mem"], 32, (2, *OUTPUT_SHAPE))
    np.testing.assert_array_equal(in31, out30[2])
    with np.load(snapshots_path) as snapshots:
        for name, tensor in (("layer2.1", source), ("layer3.0.conv1", out30[1]), ("layer3.0", out30[2]),
                             ("layer3.1.conv1", out31[0]), ("layer3.1", out31[1])):
            np.testing.assert_array_equal(tensor, snapshots[name], err_msg=name)

    man30["input_source"] = "P7-L layer2.1 integer output, checked by the P7-L replay"
    man31["input_source"] = "P7-M layer3.0 integer Golden; replay supplies actual DUT values"
    for directory, metadata in ((dir30, man30), (dir31, man31)):
        metadata["p7d_snapshots_sha256"] = snapshots_hash
        metadata["chain_generator_sha256"] = sha(__file__)
        (directory / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print("P7-M P7-D tensor match: 100352 inputs, 50176 outputs per layer3 block")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--layer21", type=Path, default=reference/"p7l_layer2"/"layer2_1")
    parser.add_argument("--network-dir", type=Path, default=reference/"p7d_int8_network")
    parser.add_argument("--out", type=Path, default=reference/"p7m_layer3")
    args = parser.parse_args()
    generate(args.checkpoint, args.layer21, args.network_dir, args.out)


if __name__ == "__main__":
    main()
