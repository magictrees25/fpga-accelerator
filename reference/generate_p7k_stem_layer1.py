"""Build layer1.0 and layer1.1 references for the P7-J integer Stem boundary."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
from torchvision.models import resnet18

from generate_p7b_downsample import emit, sha
from generate_p7c_layer2_chain import read_mem
from generate_p7d_int8_network import conv_params, convolution

SHAPE = (56, 56, 64)


@torch.inference_mode()
def generate(checkpoint, stem_dir, network_dir, out):
    torch.set_num_threads(4)
    stem = json.loads((stem_dir / "manifest.json").read_text(encoding="utf-8"))
    network = json.loads((network_dir / "manifest.json").read_text(encoding="utf-8"))
    snapshots_path = network_dir / "reference_tensors.npz"
    checkpoint_sha = sha(checkpoint)
    if checkpoint_sha != stem["weights_sha256"] or checkpoint_sha != network["weights_sha256"]:
        raise ValueError("Mismatched checkpoint")
    if (stem["image_sha256"] != network["image_sha256"]
            or stem["p7d_snapshots_sha256"] != network["reference_tensors_sha256"]
            or sha(snapshots_path) != network["reference_tensors_sha256"]):
        raise ValueError("Mismatched P7-D network data")
    boundary_scale = network["stage_activation_scales"]["1"]
    if (tuple(stem["pool_hwc"]) != SHAPE or stem["multiplier_shift"] != 24
            or stem["stem_scale"] != boundary_scale):
        raise ValueError("Unexpected P7-J pool tensor or scale")

    source_path = stem_dir / "pool.mem"
    source = read_mem(source_path, stem["files"]["pool.mem"], 8, SHAPE)
    if np.any((source < 0) | (source > 127)):
        raise ValueError("Expected post-ReLU INT8 values")

    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    tensors = {name: [] for name in ("weights", "biases", "multipliers", "acc", "output")}
    stages = []
    activation = source
    with np.load(snapshots_path) as snapshots:
        np.testing.assert_array_equal(source, snapshots["stem"])
        for index, block in enumerate(model.layer1):
            name = f"layer1.{index}"
            if block.downsample is not None or network["layers"][name]["scale"] != boundary_scale:
                raise ValueError(f"Unexpected identity contract for {name}")
            identity = activation
            mid_scale = network["layers"][name + ".conv1"]["scale"]
            stages_in_block = (
                (block.conv1, block.bn1, boundary_scale, mid_scale, name + ".conv1"),
                (block.conv2, block.bn2, mid_scale, boundary_scale, name),
            )
            for stage, (op, bn, scale_in, scale_out, snapshot) in enumerate(stages_in_block):
                weights, bias, multiplier = params = conv_params(op, bn, scale_in, scale_out)
                raw, branch = convolution(activation, params)
                activation = np.clip(branch + identity if stage == 1 else branch, 0, 127)
                np.testing.assert_array_equal(activation, snapshots[snapshot], err_msg=snapshot)
                changed = int(np.count_nonzero(activation != np.clip(branch, 0, 127)))
                if stage == 1 and changed == 0:
                    raise ValueError(f"Fixture does not exercise residual add for {name}")
                for field, values in zip(tensors, (weights, bias, multiplier, raw, activation), strict=True):
                    tensors[field].append(values)
                stages.append({"name": name + f".conv{stage+1}", "scale_in": scale_in, "scale_out": scale_out,
                               "shortcut_changed_outputs": changed})

    out.mkdir(parents=True, exist_ok=True)
    files = {"input.mem": emit(out, "input", source, 8)}
    for name, values in tensors.items():
        files[name + ".mem"] = emit(out, name, np.stack(values), 8 if name in ("weights", "output") else 32)
    metadata = {
        "input_source": "P7-J full integer MaxPool reference",
        "shape_hwc": SHAPE, "stage_order": [stage["name"] for stage in stages],
        "stages": stages, "boundary_scale": boundary_scale, "multiplier_shift": 24,
        "weights_sha256": checkpoint_sha, "image_sha256": stem["image_sha256"],
        "p7j_pool_sha256": sha(source_path), "p7d_snapshots_sha256": sha(snapshots_path),
        "generator_sha256": sha(__file__), "files": files,
    }
    (out / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print("P7-K: 200704 Stem samples, 4 x 200704 raw and INT8 stages, P7-D tensor match")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--stem-dir", type=Path, default=reference/"p7j_stem")
    parser.add_argument("--network-dir", type=Path, default=reference/"p7d_int8_network")
    parser.add_argument("--out", type=Path, default=reference/"p7k_stem_layer1")
    args = parser.parse_args()
    generate(args.checkpoint, args.stem_dir, args.network_dir, args.out)


if __name__ == "__main__":
    main()
