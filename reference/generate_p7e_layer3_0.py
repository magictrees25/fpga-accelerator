"""Create the layer3.0 vectors using the verified P7-D layer2.1 boundary."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
from torchvision.models import resnet18

from generate_p7b_downsample import conv, emit, sha
from generate_p7c_layer2_chain import read_mem
from generate_p7d_int8_network import conv_params, convolution, requant

INPUT_SHAPE = (28, 28, 128)
OUTPUT_SHAPE = (14, 14, 256)


@torch.inference_mode()
def generate(checkpoint, layer21, network_manifest, out):
    torch.set_num_threads(4)
    preceding = json.loads((layer21 / "manifest.json").read_text(encoding="utf-8"))
    network = json.loads(network_manifest.read_text(encoding="utf-8"))
    if (preceding["block"] != "layer2.1" or tuple(preceding["shape_hwc"]) != INPUT_SHAPE
            or preceding["multiplier_shift"] != 24):
        raise ValueError("Unexpected layer2.1 block contract")
    if sha(checkpoint) != preceding["weights_sha256"]:
        raise ValueError("Checkpoint differs from P7-D")
    for key in ("weights_sha256", "image_sha256"):
        if network[key] != preceding[key]:
            raise ValueError(f"The P7-D references disagree on {key}")
    input_scale = preceding["block_io_scale"]
    stage_scales = network["stage_activation_scales"]
    mid_scale = network["layers"]["layer3.0.conv1"]["scale"]
    output_scale = stage_scales["3"]
    if input_scale != stage_scales["2"] or stage_scales["3"] != network["layers"]["layer3.0"]["scale"]:
        raise ValueError("The P7-D references disagree on a block boundary scale")

    source_path = layer21 / "output.mem"
    source = read_mem(source_path, preceding["files"]["output.mem"], 8, (2, *INPUT_SHAPE))[-1]
    if np.any((source < 0) | (source > 127)):
        raise ValueError("Expected nonnegative INT8 after layer2.1 ReLU")

    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    block = model.layer3[0]
    phases = (
        ("projection", block.downsample[0], block.downsample[1], input_scale, output_scale, 2, 0, 2),
        ("conv1", block.conv1, block.bn1, input_scale, mid_scale, 2, 1, 2),
        ("conv2+add", block.conv2, block.bn2, mid_scale, output_scale, 1, 1, 4),
    )

    out.mkdir(parents=True, exist_ok=True)
    files = {"input.mem": emit(out, "input", source, 8)}
    tensors = {name: [] for name in ("biases", "multipliers", "prefix", "acc", "output", "tail")}
    stats = []
    for mode, (name, op, bn, scale_in, scale_out, stride, padding, chunks) in enumerate(phases):
        params = conv_params(op, bn, scale_in, scale_out)
        weights, bias, multiplier = params
        activation = mid if mode == 2 else source
        if activation.shape[2] != chunks * 64 or weights.shape[2] != chunks * 64:
            raise ValueError(f"Unexpected input channels for {name}")
        acc, branch = convolution(activation, params, stride, padding)
        if acc.shape != OUTPUT_SHAPE:
            raise ValueError(f"Unexpected output shape for {name}")
        prefix_offset = len(tensors["prefix"])
        for ct in range(1, chunks):
            end = ct * 64
            tensors["prefix"].append(conv(activation[:, :, :end], weights[:, :, :end, :], stride, padding))
        if mode == 0:
            skip = branch
            if branch.min() >= 0 or branch.max() <= 0:
                raise ValueError("The sample must exercise a signed projection")
            output = skip
        elif mode == 1:
            mid = np.clip(branch, 0, 127)
            output = mid
        else:
            output = np.clip(branch + skip, 0, 127)
            early_relu_output = np.clip(branch + np.maximum(skip, 0), 0, 127)
            early_relu_changes = int(np.count_nonzero(output != early_relu_output))
            if early_relu_changes == 0:
                raise ValueError("The sample must detect loss of negative shortcut values")

        # Invalid spatial output lanes use all-zero windows and a zero skip.
        # Their raw sums are zero, but a folded BN bias still reaches writeback.
        tail = requant(np.zeros(OUTPUT_SHAPE[2], dtype=np.int64), bias, multiplier)
        if mode != 0:
            tail = np.clip(tail, 0, 127)
        for key, value in (("biases", bias), ("multipliers", multiplier), ("acc", acc),
                           ("output", output), ("tail", tail)):
            tensors[key].append(value)
        files[f"weight{mode}.mem"] = emit(out, f"weight{mode}", weights, 8)
        stats.append({"phase": name, "chunks": chunks, "prefix_offset": prefix_offset,
                      "output_range": [int(output.min()), int(output.max())],
                      "nonzero_tail_channels": int(np.count_nonzero(tail))})

    for key, values in tensors.items():
        files[key + ".mem"] = emit(out, key, np.stack(values), 32)
    manifest = {
        "block": "layer3.0", "input_hwc": INPUT_SHAPE, "output_hwc": OUTPUT_SHAPE,
        "weights_sha256": preceding["weights_sha256"], "image_sha256": preceding["image_sha256"],
        "input_source": "P7-D layer2.1 final integer reference, matched by the full XSim block test",
        "layer2_1_output_sha256": sha(source_path), "generator_sha256": sha(__file__),
        "scales": {"input": input_scale, "conv1_output": mid_scale, "block_output": output_scale},
        "multiplier_shift": 24, "stages": stats, "signed_shortcut_elements": int(np.count_nonzero(skip < 0)),
        "premature_shortcut_relu_changes": early_relu_changes, "files": files,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"layer3.0: {output.size} final INT8 elements, {len(tensors['prefix'])} checked prefixes, "
          f"{early_relu_changes} outputs sensitive to early shortcut ReLU")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--layer21", type=Path, default=reference / "p7d_layer2_1")
    parser.add_argument("--network-manifest", type=Path, default=reference / "p7d_int8_network" / "manifest.json")
    parser.add_argument("--out", type=Path, default=reference / "p7e_layer3_0")
    args = parser.parse_args()
    generate(args.checkpoint, args.layer21, args.network_manifest, args.out)


if __name__ == "__main__":
    main()
