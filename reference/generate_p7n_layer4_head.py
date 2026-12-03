"""Generate layer4 and classification-head references on the P7-M input chain."""

import argparse
import json
from pathlib import Path

import numpy as np

from generate_p7b_downsample import sha
from generate_p7c_layer2_chain import read_mem
from generate_p7g_layer4_0 import generate as generate_layer40
from generate_p7h_layer4_1 import generate as generate_layer41
from generate_p7i_classification_head import generate as generate_head

INPUT_SHAPE = (14, 14, 256)
OUTPUT_SHAPE = (7, 7, 512)
CLASSES = 1000


def generate(checkpoint, layer31, network_dir, out):
    network_path = network_dir / "manifest.json"
    network = json.loads(network_path.read_text(encoding="utf-8"))
    predecessor = json.loads((layer31 / "manifest.json").read_text(encoding="utf-8"))
    snapshots_path = network_dir / "reference_tensors.npz"
    snapshots_hash = sha(snapshots_path)
    if snapshots_hash != network["reference_tensors_sha256"] or snapshots_hash != predecessor["p7d_snapshots_sha256"]:
        raise ValueError("P7-M and P7-D use different integer references")

    dir40, dir41, head = out / "layer4_0", out / "layer4_1", out / "head"
    generate_layer40(checkpoint, layer31, network_path, dir40)
    generate_layer41(checkpoint, dir40, network_path, dir41)
    generate_head(checkpoint, dir41, network_path, head)
    man40, man41, manhead = (
        json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
        for directory in (dir40, dir41, head)
    )
    source = read_mem(dir40/"input.mem", man40["files"]["input.mem"], 8, INPUT_SHAPE)
    out40 = read_mem(dir40/"output.mem", man40["files"]["output.mem"], 32, (3, *OUTPUT_SHAPE))
    in41 = read_mem(dir41/"input.mem", man41["files"]["input.mem"], 8, OUTPUT_SHAPE)
    out41 = read_mem(dir41/"output.mem", man41["files"]["output.mem"], 32, (2, *OUTPUT_SHAPE))
    frames = read_mem(head/"fmap.mem", manhead["files"]["fmap.mem"], 8, (2, *OUTPUT_SHAPE))
    pooled = read_mem(head/"pooled.mem", manhead["files"]["pooled.mem"], 8, (2, OUTPUT_SHAPE[-1]))
    logits = read_mem(head/"logits.mem", manhead["files"]["logits.mem"], 32, (2, CLASSES))
    top5 = read_mem(head/"top5.mem", manhead["files"]["top5.mem"], 16, (2, 5))
    np.testing.assert_array_equal(in41, out40[2])
    np.testing.assert_array_equal(frames[0], out41[1])
    np.testing.assert_array_equal(top5[0], [item["class_id"] for item in network["integer_top5"]])
    with np.load(snapshots_path) as snapshots:
        for name, tensor in (("layer3.1", source), ("layer4.0.conv1", out40[1]), ("layer4.0", out40[2]),
                             ("layer4.1.conv1", out41[0]), ("layer4.1", out41[1]),
                             ("global_avgpool", pooled[0]), ("logits_int32", logits[0])):
            np.testing.assert_array_equal(tensor, snapshots[name], err_msg=name)

    man40["input_source"] = "P7-M layer3.1 integer output, checked by the P7-M replay"
    man41["input_source"] = "P7-N layer4.0 integer Golden; replay supplies actual DUT values"
    manhead["input_source"] = "P7-N layer4.1 integer Golden plus the P7-I stress frame; replay uses frame 0"
    manhead["frame_order"] = ["P7-D compatible layer4.1", "stress"]
    for directory, metadata in ((dir40, man40), (dir41, man41), (head, manhead)):
        metadata["p7d_snapshots_sha256"] = snapshots_hash
        metadata["chain_generator_sha256"] = sha(__file__)
        (directory / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(f"P7-N P7-D tensor match: {source.size} inputs, {out41[1].size} features, {logits[0].size} logits")
    print("Expected Top-5 class IDs:", top5[0].tolist())


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--layer31", type=Path, default=reference/"p7m_layer3"/"layer3_1")
    parser.add_argument("--network-dir", type=Path, default=reference/"p7d_int8_network")
    parser.add_argument("--out", type=Path, default=reference/"p7n_layer4_head")
    args = parser.parse_args()
    generate(args.checkpoint, args.layer31, args.network_dir, args.out)


if __name__ == "__main__":
    main()
