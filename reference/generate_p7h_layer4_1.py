"""Generate the layer4.1 integer reference from the P7-G block boundary."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
from torchvision.models import resnet18

from generate_p7b_downsample import conv, emit, sha
from generate_p7c_layer2_chain import read_mem
from generate_p7d_int8_network import conv_params, convolution, requant

SHAPE = (7, 7, 512)
PREFIX_CHANNELS = tuple(range(64, SHAPE[2], 64))


@torch.inference_mode()
def generate(checkpoint, layer40_dir, network_manifest, out):
    torch.set_num_threads(4)
    layer40 = json.loads((layer40_dir / "manifest.json").read_text(encoding="utf-8"))
    network = json.loads(network_manifest.read_text(encoding="utf-8"))
    if layer40["block"] != "layer4.0" or tuple(layer40["output_hwc"]) != SHAPE or layer40["multiplier_shift"] != 24:
        raise ValueError("Unexpected layer4.0 integer contract")
    checkpoint_hash = sha(checkpoint)
    if checkpoint_hash != layer40["weights_sha256"] or checkpoint_hash != network["weights_sha256"]:
        raise ValueError("Checkpoint differs from P7-D or P7-G")
    if layer40["image_sha256"] != network["image_sha256"]:
        raise ValueError("Input image differs between P7-D and P7-G")
    boundary_scale = layer40["scales"]["block_output"]
    mid_scale = network["layers"]["layer4.1.conv1"]["scale"]
    if boundary_scale != network["stage_activation_scales"]["4"] or boundary_scale != network["layers"]["layer4.1"]["scale"]:
        raise ValueError("Layer4.1 identity shortcut requires a common scale")

    upstream_file = layer40_dir / "output.mem"
    source = read_mem(upstream_file, layer40["files"]["output.mem"], 32, (3, *SHAPE))[-1]
    if np.any((source < 0) | (source > 127)):
        raise ValueError("Layer4.0 output is outside the ReLU INT8 range")

    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    block = model.layer4[1]
    if block.downsample is not None or any(op.stride != (1, 1) for op in (block.conv1, block.conv2)):
        raise ValueError("Expected a stride-one identity block")
    params = (conv_params(block.conv1, block.bn1, boundary_scale, mid_scale),
              conv_params(block.conv2, block.bn2, mid_scale, boundary_scale))

    outputs, accums, prefixes, tails = [], [], [], []
    activation = source
    for phase, (weight, bias, multiplier) in enumerate(params):
        if weight.shape != (3, 3, SHAPE[2], SHAPE[2]):
            raise ValueError("Expected 512 input/output channels")
        for end in PREFIX_CHANNELS:
            prefixes.append(conv(activation[:, :, :end], weight[:, :, :end, :], 1, 1))
        acc, branch = convolution(activation, (weight, bias, multiplier))
        accums.append(acc)
        if phase == 1:
            combined = branch + source
        else:
            combined = branch
        activation = np.clip(combined, 0, 127)
        outputs.append(activation)
        # Padded output positions receive a zero input window and a zero skip.
        tails.append(np.clip(requant(np.zeros(SHAPE[2], dtype=np.int64), bias, multiplier), 0, 127))

    changed = int(np.count_nonzero(outputs[1] != np.clip(branch, 0, 127)))
    if changed == 0:
        raise ValueError("Layer4.1 test does not exercise the identity addition")
    out.mkdir(parents=True, exist_ok=True)
    tensors = (("input", source, 8), ("weights", np.stack([p[0] for p in params]), 8),
               ("biases", np.stack([p[1] for p in params]), 32),
               ("multipliers", np.stack([p[2] for p in params]), 32),
               ("prefix", np.stack(prefixes), 32), ("acc", np.stack(accums), 32),
               ("output", np.stack(outputs), 32), ("tail", np.stack(tails), 32))
    files = {name + ".mem": emit(out, name, tensor, bits) for name, tensor, bits in tensors}
    manifest = {"block": "layer4.1", "shape_hwc": SHAPE,
                "input_source": "Final layer4.0 values matched by the P7-G full XSim test",
                "layer4_0_output_sha256": sha(upstream_file), "image_sha256": layer40["image_sha256"],
                "weights_sha256": checkpoint_hash, "generator_sha256": sha(__file__),
                "block_io_scale": boundary_scale, "conv1_output_scale": mid_scale,
                "multiplier_shift": 24, "prefix_channels_per_layer": PREFIX_CHANNELS,
                "shortcut_changes_final_outputs": changed, "files": files}
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"layer4.1: {outputs[1].size} final INT8 elements, {len(prefixes)} checked prefixes, "
          f"{changed} outputs sensitive to the identity shortcut")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--layer40", type=Path, default=reference / "p7g_layer4_0")
    parser.add_argument("--network-manifest", type=Path, default=reference / "p7d_int8_network" / "manifest.json")
    parser.add_argument("--out", type=Path, default=reference / "p7h_layer4_1")
    args = parser.parse_args()
    generate(args.checkpoint, args.layer40, args.network_manifest, args.out)


if __name__ == "__main__":
    main()
