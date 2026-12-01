"""Generate layer2.0 Golden tensors from the P7-C integer chain output."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch

from generate_p7b_downsample import conv, emit, fixed, sha

INPUT_SHAPE = (56, 56, 64)
OUTPUT_SHAPE = (28, 28, 128)
PHASES = (
    ("projection", (1, 1, 64, 128), 2, 0),
    ("conv1", (3, 3, 64, 128), 2, 1),
    ("conv2+add", (3, 3, 128, 128), 1, 1),
)


def read_mem(path, record, bits, shape):
    lines = path.read_bytes().splitlines()
    if (record["bits"] != bits or record["elements"] != int(np.prod(shape))
            or len(lines) != record["elements"] or sha(path) != record["sha256"]
            or any(len(line) != bits // 4 for line in lines)):
        raise ValueError(f"Invalid MEM file or manifest: {path}")
    dtype = np.dtype(f"uint{bits}")
    data = np.fromiter((int(line, 16) for line in lines), dtype=dtype)
    return data.view(f"int{bits}").astype(np.int64).reshape(shape)


def generate(layer1_dir, params_dir, out):
    layer1 = json.loads((layer1_dir / "manifest.json").read_text(encoding="utf-8"))
    layer2 = json.loads((params_dir / "manifest.json").read_text(encoding="utf-8"))
    if (layer1["stage_order"][-1] != "layer1.1.conv2"
            or tuple(layer1["shape_hwc"]) != INPUT_SHAPE
            or tuple(layer2["input_hwc"]) != INPUT_SHAPE
            or tuple(layer2["output_hwc"]) != OUTPUT_SHAPE):
        raise ValueError("Unexpected P7-C/P7-B tensor contract")
    for key in ("weights_sha256", "image_sha256"):
        if layer1[key] != layer2[key]:
            raise ValueError(f"Incompatible references: {key}")
    if layer1["boundary_scale"] != layer2["scales"]["input"] or layer1["multiplier_shift"] != 24:
        raise ValueError("Incompatible INT8 scale or multiplier format")

    fmt = (len(layer1["stage_order"]), *INPUT_SHAPE)
    q_input = read_mem(layer1_dir / "output.mem", layer1["files"]["output.mem"], 8, fmt)[-1]
    if q_input.min() < 0:
        raise ValueError("Expected nonnegative INT8 from the second identity block")

    out.mkdir(parents=True, exist_ok=True)
    torch.set_num_threads(4)
    # This vector supplies the short downstream-only test. The full simulation
    # receives the corresponding tensor exclusively from actual DUT readback.
    files = {"input.mem": emit(out, "input", q_input, 8)}
    params_files = {}
    stages = []
    for mode, (name, weight_shape, stride, padding) in enumerate(PHASES):
        tensors = []
        for key, bits, shape in (("weight", 8, weight_shape), ("bias", 32, (128,)), ("mult", 32, (128,))):
            filename = f"{key}{mode}.mem"
            record = layer2["files"][filename]
            tensors.append(read_mem(params_dir / filename, record, bits, shape))
            params_files[filename] = record["sha256"]
        weights, bias, multiplier = tensors
        if multiplier.min() <= 0:
            raise ValueError(f"Nonpositive Q24 multiplier in {name}")

        activation = mid if mode == 2 else q_input
        accumulator = conv(activation, weights, stride, padding)
        biased = accumulator + bias
        if int(np.abs(biased).max()) * int(multiplier.max()) >= 1 << 62:
            raise ValueError(f"INT64 product limit exceeded in {name}")
        branch = fixed(biased * multiplier)
        if mode == 0:
            shortcut = branch
            if shortcut.min() >= 0 or shortcut.max() <= 0:
                raise ValueError("Expected both positive and negative shortcut outputs")
            quantized = shortcut
        elif mode == 1:
            mid = np.clip(branch, 0, 127)
            quantized = mid
        else:
            prefix = conv(mid[:, :, :64], weights[:, :, :64, :], 1, 1)
            files["prefix2.mem"] = emit(out, "prefix2", prefix, 32)
            quantized = np.clip(branch + shortcut, 0, 127)
            wrong = np.clip(branch + np.maximum(shortcut, 0), 0, 127)
            premature_relu_changes = int(np.count_nonzero(quantized != wrong))
            if premature_relu_changes == 0:
                raise ValueError("Input must exercise signed projection addition")
        if int(np.abs(quantized).max()) >= 1 << 31:
            raise ValueError(f"Output outside INT32 in {name}")
        files[f"acc{mode}.mem"] = emit(out, f"acc{mode}", accumulator, 32)
        files[f"output{mode}.mem"] = emit(out, f"output{mode}", quantized, 32)
        stages.append({"name": name, "output_range": [int(quantized.min()), int(quantized.max())],
                       "output_sum": int(quantized.sum())})

    manifest = {
        "chain": ["layer1.0", "layer1.1", "layer2.0"],
        "input_hwc": INPUT_SHAPE, "output_hwc": OUTPUT_SHAPE,
        "scales": layer2["scales"],
        "layer1_output_sha256": layer1["files"]["output.mem"]["sha256"],
        "weights_sha256": layer1["weights_sha256"], "image_sha256": layer1["image_sha256"],
        "p7b_parameter_files": params_files,
        "smoke_tiles": [{"output_origin": [0, 0], "channel_base": 0},
                        {"output_origin": [4, 4], "channel_base": 120}],
        "projection_negative_elements": int(np.count_nonzero(shortcut < 0)),
        "premature_projection_relu_changes": premature_relu_changes,
        "stages": stages, "files": files, "generator_sha256": sha(__file__),
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Layer2.0 reference generated. Final outputs: {quantized.size}; "
          f"premature shortcut ReLU changes {premature_relu_changes} outputs.")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--layer1-vectors", type=Path, default=reference / "p7c_layer1_chain")
    parser.add_argument("--layer2-params", type=Path, default=reference / "p7b_layer2_0")
    parser.add_argument("--out", type=Path, default=reference / "p7c_layer2_chain")
    args = parser.parse_args()
    generate(args.layer1_vectors, args.layer2_params, args.out)


if __name__ == "__main__":
    main()
