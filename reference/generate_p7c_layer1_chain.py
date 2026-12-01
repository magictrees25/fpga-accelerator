"""Build the full-tensor INT8 reference for ResNet18 layer1.0 -> layer1.1."""

import argparse
import json
import platform
from pathlib import Path

import numpy as np
import torch
import torchvision
from PIL import Image
from torchvision.models import ResNet18_Weights, resnet18

from generate_p7a_residual import (
    IMAGE_URL, SHIFT, WEIGHT_URL, conv_full, emit, round_away, rounded_fixed, sha,
)

SHAPE = (56, 56, 64)
PHOTO_SHA256 = "f3f87bb8ab3c26c7ecfd3ac60421d7f32b0503d1d6c5baf8bac42ed93d86351a"


def hwc(tensor):
    return tensor[0].permute(1, 2, 0).numpy().astype(np.float64)


def encode_layer(conv, bn, float_input, input_q, scale_in, scale_out, skip_q=None):
    factor = bn.weight.double() / torch.sqrt(bn.running_var.double() + bn.eps)
    weights = conv.weight.double() * factor[:, None, None, None]
    bias = bn.bias.double() - factor * bn.running_mean.double()
    folded = torch.nn.functional.conv2d(float_input.double(), weights, bias, padding=1)
    fusion_error = float((bn(conv(float_input)).double() - folded).abs().max())
    if fusion_error >= 1e-4:
        raise ValueError(f"BN fold mismatch: {fusion_error}")

    weights = weights.numpy().transpose(2, 3, 1, 0)
    scales = np.maximum(np.abs(weights).max(axis=(0, 1, 2)) / 127, np.finfo(np.float64).tiny)
    weight_q = np.clip(round_away(weights / scales), -127, 127)
    bias_q = round_away(bias.numpy() / (scale_in * scales))
    multiplier_q = round_away((scale_in * scales / scale_out) * (1 << SHIFT))
    if np.any((multiplier_q <= 0) | (multiplier_q >= 1 << 31)):
        raise ValueError("Q24 multiplier outside the positive INT32 range")
    if np.any((bias_q < -(1 << 31)) | (bias_q >= 1 << 31)):
        raise ValueError("Folded bias outside the INT32 range")

    acc = conv_full(input_q, weight_q)
    biased = acc + bias_q
    if int(np.abs(biased).max()) * int(multiplier_q.max()) >= 1 << 62:
        raise ValueError("Unexpected product magnitude in the INT64 reference")
    branch = rounded_fixed(biased * multiplier_q)
    combined = branch if skip_q is None else branch + skip_q
    output = np.clip(combined, 0, 127)
    changed = int(np.count_nonzero(output != np.clip(branch, 0, 127)))
    if skip_q is not None and changed == 0:
        raise ValueError("The sample does not exercise the residual add")
    tensors = {"weights": weight_q, "biases": bias_q, "multipliers": multiplier_q,
               "acc": acc, "output": output}
    details = {"scale_in": scale_in, "scale_out": scale_out,
               "bn_fold_max_abs_error": fusion_error, "output_sum": int(output.sum()),
               "saturated_above_127": int(np.count_nonzero(combined > 127)),
               "residual_changed_outputs": changed}
    return tensors, details


@torch.inference_mode()
def generate(cache, out):
    checkpoint, photo = cache / "resnet18-f37072fd.pth", cache / "dog.jpg"
    if not checkpoint.is_file() or not photo.is_file():
        raise FileNotFoundError(f"Expected the P7-A checkpoint and dog.jpg in {cache}")
    checkpoint_hash, photo_hash = sha(checkpoint), sha(photo)
    if not checkpoint_hash.startswith("f37072fd") or photo_hash != PHOTO_SHA256:
        raise ValueError("Expected the same official checkpoint and image as P7-A")

    torch.set_num_threads(4)
    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    transforms = ResNet18_Weights.IMAGENET1K_V1.transforms()
    with Image.open(photo) as image:
        pixels = transforms(image.convert("RGB"))[None]
    stem = model.maxpool(model.relu(model.bn1(model.conv1(pixels))))
    float_layers = []
    block_input = stem
    for block in model.layer1:
        if block.downsample is not None:
            raise ValueError("P7-C expects identity shortcuts in both blocks")
        mid = block.relu(block.bn1(block.conv1(block_input)))
        block_output = block(block_input)
        if any(hwc(t).shape != SHAPE for t in (block_input, mid, block_output)):
            raise ValueError("Unexpected P7-C tensor shape")
        float_layers.append((block, block_input, mid, block_output))
        block_input = block_output

    # The existing identity-add RTL requires equal scales on the skip and output.
    boundary_tensors = [stem, *(entry[3] for entry in float_layers)]
    boundary_scale = max(float(tensor.max()) for tensor in boundary_tensors) / 127
    q_stem = np.clip(round_away(hwc(stem) / boundary_scale), 0, 127)
    q_input = q_stem
    stages, details, block_metrics = [], [], []
    for index, (block, block_input, mid, block_output) in enumerate(float_layers):
        mid_scale = float(mid.max()) / 127
        first, first_meta = encode_layer(
            block.conv1, block.bn1, block_input, q_input, boundary_scale, mid_scale,
        )
        second, second_meta = encode_layer(
            block.conv2, block.bn2, mid, first["output"], mid_scale, boundary_scale,
            skip_q=q_input,
        )
        stages.extend((first, second))
        details.extend((dict(first_meta, name=f"layer1.{index}.conv1"),
                        dict(second_meta, name=f"layer1.{index}.conv2")))
        # The next Golden consumes the preceding integer output, not a float tensor.
        q_input = second["output"]
        fp = hwc(block_output)
        error = q_input * boundary_scale - fp
        block_metrics.append({"block": f"layer1.{index}", "mae": float(np.abs(error).mean()),
                              "relative_l2": float(np.linalg.norm(error) / np.linalg.norm(fp))})

    cross_input_differences = int(np.count_nonzero(stages[1]["output"] != q_stem))
    if cross_input_differences == 0:
        raise ValueError("Block boundary is indistinguishable from the original input")

    out.mkdir(parents=True, exist_ok=True)
    files = {"input.mem": emit(out, "input", q_stem, 8)}
    for key, bits in (("weights", 8), ("biases", 32), ("multipliers", 32), ("acc", 32), ("output", 8)):
        files[key + ".mem"] = emit(out, key, np.stack([stage[key] for stage in stages]), bits)
    manifest = {
        "model": "torchvision ResNet18 IMAGENET1K_V1", "shape_hwc": SHAPE,
        "weights_url": WEIGHT_URL, "weights_sha256": checkpoint_hash,
        "image_url": IMAGE_URL, "image_sha256": photo_hash,
        "versions": {"python": platform.python_version(), "numpy": np.__version__,
                     "torch": torch.__version__, "torchvision": torchvision.__version__},
        "boundary_scale": boundary_scale, "multiplier_shift": SHIFT,
        "calibration": "single image, shared stem and block-boundary scale",
        "activation_layout": "stage-major HWC; input.mem contains only the stem",
        "weight_layout": "stage-major, ky,kx,ci,co; co fastest",
        "stage_order": [detail["name"] for detail in details], "stages": details,
        "block_outputs_vs_float": block_metrics,
        "layer1_0_output_elements_different_from_stem": cross_input_differences,
        "software_checks": "full NumPy integer vs full PyTorch exact-double convolution; BN folds; MEM round-trips",
        "generator_sha256": sha(__file__), "files": files,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"vectors": str(out), "stages": len(stages), "boundary_scale": boundary_scale,
                      "cross_input_differences": cross_input_differences,
                      "block_outputs_vs_float": block_metrics}, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--out", type=Path, default=Path(__file__).parent / "p7c_layer1_chain")
    args = parser.parse_args()
    generate(args.cache, args.out)


if __name__ == "__main__":
    main()
