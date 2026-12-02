"""Generate layer2 references for the verified P7-K input chain."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
from torchvision.models import resnet18

from generate_p7b_downsample import conv, emit, sha
from generate_p7c_layer2_chain import read_mem
from generate_p7d_int8_network import conv_params, convolution

INPUT_SHAPE = (56, 56, 64)
OUTPUT_SHAPE = (28, 28, 128)


def projection_block(block, source, input_scale, mid_scale, output_scale, directory):
    directory.mkdir(parents=True, exist_ok=True)
    files = {"input.mem": emit(directory, "input", source, 8)}
    phases = (
        (block.downsample[0], block.downsample[1], input_scale, 2, 0),
        (block.conv1, block.bn1, input_scale, 2, 1),
        (block.conv2, block.bn2, mid_scale, 1, 1),
    )
    for mode, (op, bn, scale, stride, pad) in enumerate(phases):
        params = conv_params(op, bn, scale, mid_scale if mode == 1 else output_scale)
        weight, bias, multiplier = params
        activation = mid if mode == 2 else source
        raw, branch = convolution(activation, params, stride, pad)
        if raw.shape != OUTPUT_SHAPE:
            raise ValueError("Unexpected layer2.0 tensor shape")
        if mode == 0:
            shortcut = branch
            post = branch
        elif mode == 1:
            mid = np.clip(branch, 0, 127)
            post = mid
        else:
            prefix = conv(activation[:, :, :64], weight[:, :, :64, :], stride, pad)
            files["prefix2.mem"] = emit(directory, "prefix2", prefix, 32)
            post = np.clip(branch + shortcut, 0, 127)
            changed = int(np.count_nonzero(post != np.clip(branch + np.maximum(shortcut, 0), 0, 127)))
            if changed == 0:
                raise ValueError("The data must exercise signed shortcut addition")
        for key, tensor, bits in (("weight", weight, 8), ("bias", bias, 32), ("mult", multiplier, 32),
                                  ("acc", raw, 32), ("output", post, 32)):
            name = f"{key}{mode}"
            files[name + ".mem"] = emit(directory, name, tensor, bits)
    return mid, post, changed, files


def identity_block(block, source, mid_scale, scale, directory):
    directory.mkdir(parents=True, exist_ok=True)
    files = {"input.mem": emit(directory, "input", source, 8)}
    tensors = {name: [] for name in ("weights", "biases", "multipliers", "prefix", "acc", "output")}
    params_list = (
        conv_params(block.conv1, block.bn1, scale, mid_scale),
        conv_params(block.conv2, block.bn2, mid_scale, scale),
    )
    activation = source
    for stage, params in enumerate(params_list):
        weight, bias, multiplier = params
        prefix = conv(activation[:, :, :64], weight[:, :, :64, :], 1, 1)
        raw, branch = convolution(activation, params)
        activation = np.clip(branch + source if stage == 1 else branch, 0, 127)
        for key, value in zip(tensors, (weight, bias, multiplier, prefix, raw, activation), strict=True):
            tensors[key].append(value)
    changed = int(np.count_nonzero(activation != np.clip(branch, 0, 127)))
    if changed == 0:
        raise ValueError("The data must exercise the identity shortcut")
    for name, values in tensors.items():
        files[name + ".mem"] = emit(directory, name, np.stack(values), 8 if name in ("weights", "output") else 32)
    return tensors["output"][0], activation, changed, files


@torch.inference_mode()
def generate(checkpoint, layer1_dir, network_dir, out):
    torch.set_num_threads(4)
    layer1 = json.loads((layer1_dir / "manifest.json").read_text(encoding="utf-8"))
    network = json.loads((network_dir / "manifest.json").read_text(encoding="utf-8"))
    snapshots_path = network_dir / "reference_tensors.npz"
    checkpoint_hash, snapshots_hash = sha(checkpoint), sha(snapshots_path)
    if (checkpoint_hash != layer1["weights_sha256"] or checkpoint_hash != network["weights_sha256"]
            or layer1["image_sha256"] != network["image_sha256"]
            or snapshots_hash != layer1["p7d_snapshots_sha256"] or snapshots_hash != network["reference_tensors_sha256"]):
        raise ValueError("P7-K and P7-D checkpoint/image references differ")
    in_scale = network["stage_activation_scales"]["1"]
    out_scale = network["stage_activation_scales"]["2"]
    if (tuple(layer1["shape_hwc"]) != INPUT_SHAPE or layer1["stage_order"][-1] != "layer1.1.conv2"
            or layer1["boundary_scale"] != in_scale or layer1["multiplier_shift"] != 24):
        raise ValueError("Invalid P7-K boundary")
    for block in ("layer2.0", "layer2.1"):
        if network["layers"][block]["scale"] != out_scale:
            raise ValueError(f"Unexpected output scale for {block}")
    src_file = layer1_dir / "output.mem"
    source = read_mem(src_file, layer1["files"]["output.mem"], 8, (4, *INPUT_SHAPE))[-1]
    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    dir20, dir21 = out / "layer2_0", out / "layer2_1"
    mid20, result20, changed20, files20 = projection_block(
        model.layer2[0], source, in_scale, network["layers"]["layer2.0.conv1"]["scale"], out_scale, dir20,
    )
    mid21, result21, changed21, files21 = identity_block(
        model.layer2[1], result20, network["layers"]["layer2.1.conv1"]["scale"], out_scale, dir21,
    )
    with np.load(snapshots_path) as snapshots:
        for name, tensor in (("layer1.1", source), ("layer2.0.conv1", mid20), ("layer2.0", result20),
                             ("layer2.1.conv1", mid21), ("layer2.1", result21)):
            np.testing.assert_array_equal(tensor, snapshots[name], err_msg=name)
    common = {"shape_hwc": OUTPUT_SHAPE, "block_io_scale": out_scale, "multiplier_shift": 24,
              "weights_sha256": checkpoint_hash, "image_sha256": layer1["image_sha256"],
              "p7d_snapshots_sha256": snapshots_hash, "generator_sha256": sha(__file__)}
    manifests = (
        (dir20, dict(common, block="layer2.0", input_hwc=INPUT_SHAPE, input_scale=in_scale,
                     layer1_1_output_sha256=sha(src_file), premature_shortcut_relu_changes=changed20, files=files20)),
        (dir21, dict(common, block="layer2.1", input_hwc=OUTPUT_SHAPE, layer2_0_output_sha256=sha(dir20/"output2.mem"),
                     shortcut_changes_final_outputs=changed21, files=files21)),
    )
    for directory, metadata in manifests:
        (directory / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(f"P7-L Integer tensor match: {source.size} inputs, {result20.size} outputs per layer2 block")
    print(f"Shortcut coverage: early ReLU changes {changed20} outputs, missing identity changes {changed21}")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--layer1-dir", type=Path, default=reference/"p7k_stem_layer1")
    parser.add_argument("--network-dir", type=Path, default=reference/"p7d_int8_network")
    parser.add_argument("--out", type=Path, default=reference/"p7l_layer2")
    args = parser.parse_args()
    generate(args.checkpoint, args.layer1_dir, args.network_dir, args.out)


if __name__ == "__main__":
    main()
