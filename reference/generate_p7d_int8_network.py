"""Run single-image integer ResNet18 and export the layer2.1 RTL reference."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
from PIL import Image
from torchvision.models import ResNet18_Weights, resnet18

from generate_p7b_downsample import conv, emit, fixed, round_away, sha
from generate_p7c_layer2_chain import read_mem

Q24 = 1 << 24
HW_INPUT_SHAPE = (28, 28, 128)


def hwc(tensor):
    return tensor[0].permute(1, 2, 0).numpy().astype(np.float64)


def tensor_scale(values):
    scale = float(np.max(np.abs(values))) / 127
    if not np.isfinite(scale) or scale <= 0:
        raise ValueError("Invalid activation scale")
    return scale


def coefficients(weights, bias, scale_in, scale_out):
    axes = tuple(range(weights.ndim - 1))
    weight_scale = np.abs(weights).max(axis=axes) / 127
    # Near-zero folded channels still need a representable bias and multiplier.
    # Widen the scale only where either integer field would lose its range.
    weight_scale = np.maximum(weight_scale, np.abs(bias) / (scale_in * (1 << 30)))
    weight_scale = np.maximum(weight_scale, scale_out / (scale_in * Q24))
    weights_q = np.clip(round_away(weights / weight_scale), -127, 127)
    bias_q = round_away(bias / (scale_in * weight_scale))
    multiplier = round_away(scale_in * weight_scale / scale_out * Q24)
    if np.any((bias_q < -(1 << 31)) | (bias_q >= 1 << 31)):
        raise ValueError("Bias outside INT32")
    if np.any((multiplier <= 0) | (multiplier >= 1 << 31)):
        raise ValueError("Multiplier outside positive INT32")
    return weights_q, bias_q, multiplier


def conv_params(op, bn, scale_in, scale_out):
    factor = bn.weight.double() / (bn.running_var.double() + bn.eps).sqrt()
    weights = op.weight.double() * factor[:, None, None, None]
    bias = bn.bias.double() - factor * bn.running_mean.double()
    return coefficients(weights.numpy().transpose(2, 3, 1, 0), bias.numpy(), scale_in, scale_out)


def requant(acc, bias, multiplier):
    biased = acc + bias
    if int(np.abs(biased).max()) * int(multiplier.max()) >= 1 << 62:
        raise ValueError("Q24 product exceeds safe INT64 range")
    value = fixed(biased * multiplier)
    if np.any((value < -(1 << 31)) | (value >= 1 << 31)):
        raise ValueError("Requantized branch outside INT32")
    return value


def convolution(x, params, stride=1, padding=1):
    weights, bias, multiplier = params
    acc = conv(x, weights, stride, padding)
    return acc, requant(acc, bias, multiplier)


def max_pool(x):
    height, width, _ = x.shape
    out_h, out_w = (height - 1) // 2 + 1, (width - 1) // 2 + 1
    padded = np.pad(x, ((1, 1), (1, 1), (0, 0)), constant_values=-128)
    windows = [padded[y:y+2*out_h:2, x0:x0+2*out_w:2]
               for y in range(3) for x0 in range(3)]
    return np.maximum.reduce(windows)


def float_targets(model, image):
    stem_conv = model.relu(model.bn1(model.conv1(image)))
    activation = model.maxpool(stem_conv)
    outputs = {"stem_conv": hwc(stem_conv), "stem": hwc(activation)}
    for stage in range(1, 5):
        for index, block in enumerate(getattr(model, f"layer{stage}")):
            name = f"layer{stage}.{index}"
            outputs[name + ".conv1"] = hwc(block.relu(block.bn1(block.conv1(activation))))
            activation = block(activation)
            outputs[name] = hwc(activation)
    logits = model.fc(model.avgpool(activation).flatten(1))[0].numpy().astype(np.float64)
    return outputs, logits


def export_layer21(directory, p7c_path, p7c, scales, params):
    directory.mkdir(parents=True, exist_ok=True)
    p7c_output = p7c_path / "output2.mem"
    source = read_mem(p7c_output, p7c["files"]["output2.mem"], 32, HW_INPUT_SHAPE)
    if np.any((source < 0) | (source > 127)):
        raise ValueError("P7-C layer2.0 output is not a nonnegative INT8 tensor")
    files = {"input.mem": emit(directory, "input", source, 8)}
    tensors = {name: [] for name in ("weights", "biases", "multipliers", "prefix", "acc", "output")}
    activation = source
    for layer, (weights, bias, multiplier) in enumerate(params):
        prefix = conv(activation[:, :, :64], weights[:, :, :64, :], 1, 1)
        acc, branch = convolution(activation, (weights, bias, multiplier))
        output = np.clip(branch + source if layer == 1 else branch, 0, 127)
        for name, value in zip(tensors, (weights, bias, multiplier, prefix, acc, output), strict=True):
            tensors[name].append(value)
        activation = output
    without_skip = np.clip(branch, 0, 127)
    skip_changes = int(np.count_nonzero(activation != without_skip))
    if skip_changes == 0:
        raise ValueError("The input does not exercise the identity shortcut")
    for name, values in tensors.items():
        bits = 8 if name in ("weights", "output") else 32
        files[name + ".mem"] = emit(directory, name, np.stack(values), bits)
    metadata = {"block": "layer2.1", "shape_hwc": HW_INPUT_SHAPE,
                "input_source": "P7-C layer2.0 integer reference, matched by the 3920-Tile XSim regression",
                "p7c_output_sha256": sha(p7c_output), "weights_sha256": p7c["weights_sha256"],
                "image_sha256": p7c["image_sha256"], "block_io_scale": scales[2],
                "multiplier_shift": 24, "output_histogram_last_bucket": int(np.count_nonzero(activation == 127)),
                "skip_changed_outputs": skip_changes, "files": files}
    (directory / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    return metadata


@torch.inference_mode()
def generate(cache, layer1_dir, p7c_dir, output_dir, layer21_dir):
    torch.set_num_threads(4)
    checkpoint, photo = cache / "resnet18-f37072fd.pth", cache / "dog.jpg"
    first = json.loads((layer1_dir / "manifest.json").read_text(encoding="utf-8"))
    p7c = json.loads((p7c_dir / "manifest.json").read_text(encoding="utf-8"))
    for key, source in (("weights_sha256", checkpoint), ("image_sha256", photo)):
        if sha(source) != first[key] or first[key] != p7c[key]:
            raise ValueError(f"Input is incompatible with the P7 checkpoint: {key}")
    if first["boundary_scale"] != p7c["scales"]["input"]:
        raise ValueError("The two P7-C regression manifests disagree on the layer1 boundary scale")
    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    pretrained = ResNet18_Weights.IMAGENET1K_V1
    with Image.open(photo) as image:
        pixels = pretrained.transforms()(image.convert("RGB"))[None]
    floating, float_logits = float_targets(model, pixels)

    scales = {1: first["boundary_scale"], 2: p7c["scales"]["shared_main_shortcut_output"]}
    for stage in (3, 4):
        scales[stage] = max(tensor_scale(floating[f"layer{stage}.{index}"]) for index in range(2))
    normalized = hwc(pixels)
    image_scale = tensor_scale(normalized)
    activation = np.clip(round_away(normalized / image_scale), -127, 127)
    snapshots = {"image_int8": activation.astype(np.int8)}
    layers = {}

    def record(name, x, scale, saturated):
        snapshots[name] = x.astype(np.int8)
        ref = floating[name]
        if x.shape != ref.shape:
            raise ValueError(f"Shape mismatch at {name}")
        layers[name] = {"shape_hwc": list(x.shape), "scale": scale,
                        "clipped_above_127": saturated,
                        "mae_vs_fp32": float(np.mean(np.abs(x * scale - ref)))}

    _, branch = convolution(activation, conv_params(model.conv1, model.bn1, image_scale, scales[1]), 2, 3)
    stem = np.clip(branch, 0, 127)
    record("stem_conv", stem, scales[1], int(np.count_nonzero(branch > 127)))
    activation = max_pool(stem)
    pool_check = torch.nn.functional.max_pool2d(torch.tensor(stem.transpose(2, 0, 1)[None], dtype=torch.float64), 3, 2, 1)
    if not np.array_equal(activation, hwc(pool_check)):
        raise ValueError("Max-pool check failed")
    record("stem", activation, scales[1], 0)

    scale_in = scales[1]
    for stage in range(1, 5):
        scale_out = scales[stage]
        for index, block in enumerate(getattr(model, f"layer{stage}")):
            name = f"layer{stage}.{index}"
            mid_scale = tensor_scale(floating[name + ".conv1"])
            stride = block.conv1.stride[0]
            first_params = conv_params(block.conv1, block.bn1, scale_in, mid_scale)
            second_params = conv_params(block.conv2, block.bn2, mid_scale, scale_out)
            _, mid_branch = convolution(activation, first_params, stride)
            mid = np.clip(mid_branch, 0, 127)
            record(name + ".conv1", mid, mid_scale, int(np.count_nonzero(mid_branch > 127)))
            _, main = convolution(mid, second_params)
            if block.downsample is not None:
                projection = conv_params(block.downsample[0], block.downsample[1], scale_in, scale_out)
                _, skip = convolution(activation, projection, stride, 0)
            else:
                if scale_in != scale_out:
                    raise ValueError(f"Identity scales differ at {name}")
                skip = activation
            summed = main + skip
            activation = np.clip(summed, 0, 127)
            record(name, activation, scale_out, int(np.count_nonzero(summed > 127)))
            scale_in = scale_out
            if name == "layer2.1":
                layer21 = export_layer21(layer21_dir, p7c_dir, p7c, scales, (first_params, second_params))
            print(f"{name}: {activation.shape}, scale={scale_out:.9g}", flush=True)

    # ReLU activations are nonnegative, so adding half the area rounds to nearest.
    area = activation.shape[0] * activation.shape[1]
    pooled = (activation.sum(axis=(0, 1), dtype=np.int64) + area // 2) // area
    logits_scale = max(float(np.max(np.abs(float_logits))) / 32767, np.finfo(float).eps)
    weights, bias, multiplier = coefficients(model.fc.weight.double().numpy().T,
                                             model.fc.bias.double().numpy(), scale_in, logits_scale)
    fc_acc = pooled @ weights
    logits = requant(fc_acc, bias, multiplier)
    snapshots["global_avgpool"] = pooled.astype(np.int8)
    snapshots["logits_int32"] = logits.astype(np.int32)
    snapshots["logits_fp32_reference"] = float_logits.astype(np.float32)

    def top5(scores):
        return [{"class_id": int(i), "label": pretrained.meta["categories"][i], "score": float(scores[i])}
                for i in np.argsort(-scores, kind="stable")[:5]]

    output_dir.mkdir(parents=True, exist_ok=True)
    output_file = output_dir / "reference_tensors.npz"
    np.savez_compressed(output_file, **snapshots)
    manifest = {"model": "ResNet18 IMAGENET1K_V1", "weights_sha256": sha(checkpoint), "image_sha256": sha(photo),
                "image_scale": image_scale, "stage_activation_scales": scales, "layers": layers,
                "logits_scale": logits_scale, "logits_mae_vs_fp32": float(np.mean(np.abs(logits * logits_scale - float_logits))),
                "integer_top5": top5(logits * logits_scale), "pytorch_fp32_top5": top5(float_logits),
                "reference_tensors_sha256": sha(output_file), "layer21_skip_changed_outputs": layer21["skip_changed_outputs"]}
    (output_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("Single-image software results:", manifest["integer_top5"][0], manifest["pytorch_fp32_top5"][0])


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--layer1-vectors", type=Path, default=reference / "p7c_layer1_chain")
    parser.add_argument("--layer2-vectors", type=Path, default=reference / "p7c_layer2_chain")
    parser.add_argument("--out", type=Path, default=reference / "p7d_int8_network")
    parser.add_argument("--layer21-out", type=Path, default=reference / "p7d_layer2_1")
    args = parser.parse_args()
    generate(args.cache, args.layer1_vectors, args.layer2_vectors, args.out, args.layer21_out)


if __name__ == "__main__":
    main()
